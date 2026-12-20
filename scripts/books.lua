-- Blueprint books: export designs as books and import books as designs.
--
-- Mapping:
--   one design      <-> a book holding one blueprint per tier, in tier order (book label = design name)
--   a folder        <-> a book holding a book per folder inside it (first) and per design in it (label = folder name)
--   every design    <-> a book (labelled EXPORT_LABEL) laid out like the top level of the folder tree
-- On import, every book that holds blueprints directly becomes one design (its blueprints become T1, T2, ...
-- in book order). A book that holds only books becomes a folder named after it (reusing a folder of that name
-- if there is one), except an unlabelled or EXPORT_LABEL book at the top, which is just a wrapper. So both
-- shapes above, and plain books from elsewhere, work.

local designs = require("scripts.designs")
local folders = require("scripts.folders")

local M = {}

-- The blueprint book the player is holding (item stack or library record), or nil.
function M.readable_book(player)
  local stack = player.cursor_stack
  if stack and stack.valid_for_read and stack.is_blueprint_book then
    return stack
  end
  local record = player.cursor_record
  if record and record.valid and record.type == "blueprint-book" then
    return record
  end
  return nil
end

-- The set-up blueprints and the nested books directly inside a book, each in book order.
local function children(book)
  local blueprints, books = {}, {}
  if book.object_name == "LuaRecord" then
    for i = 1, book.contents_size do
      local r = book.contents[i]   -- sparse: empty slots are nil
      if r and r.valid then
        if r.type == "blueprint" and r.is_blueprint_setup() then
          blueprints[#blueprints + 1] = r
        elseif r.type == "blueprint-book" then
          books[#books + 1] = r
        end
      end
    end
  else
    local inv = book.get_inventory(defines.inventory.item_main)
    for i = 1, (inv and #inv or 0) do
      local s = inv[i]
      if s.valid_for_read then
        if s.is_blueprint and s.is_blueprint_setup() then
          blueprints[#blueprints + 1] = s
        elseif s.is_blueprint_book then
          books[#books + 1] = s
        end
      end
    end
  end
  return blueprints, books
end

M.EXPORT_LABEL = "Blueprint designs"

-- One { label, blueprints, path } group per book (this one or nested) that holds blueprints directly.
-- `path` is the folder names it sits in, below the folder the import goes into.
local function collect(book, out, path, top)
  local blueprints, books = children(book)
  if #blueprints > 0 then
    out[#out + 1] = { label = book.label, blueprints = blueprints, path = path }
  else
    local label = book.label
    if label and label ~= "" and not (top and label == M.EXPORT_LABEL) then
      local inner = {}
      for i, name in ipairs(path) do inner[i] = name end
      inner[#inner + 1] = label
      path = inner
    end
  end
  for _, b in ipairs(books) do collect(b, out, path, false) end
  return out
end

-- The folder for a group's path inside `base`, created as needed.
local function group_folder(base, path)
  local id = base
  for _, name in ipairs(path) do id = folders.find_or_create(name, id).id end
  return id
end

-- The existing design every blueprint of a group belongs to (e.g. a book exported from this save), or nil.
local function known_design(group)
  local id
  for _, bp in ipairs(group.blueprints) do
    local bid = designs.identify(bp)
    if not (bid and designs.get(bid)) or (id and bid ~= id) then return nil end
    id = bid
  end
  return designs.get(id)
end

local function group_name(group)
  if group.label and group.label ~= "" then return group.label end
  local label = group.blueprints[1].label
  if label and label ~= "" then
    return (label:gsub(" T%d+$", ""))   -- "Smelter T1" (our own tier label) -> "Smelter"
  end
  return nil
end

-- Import a book into folder `base` (nil = top level). Returns the list of designs created and the list of
-- existing designs it matched (those stay where they are).
function M.import(player, book, base)
  local created, known = {}, {}
  for _, group in ipairs(collect(book, {}, {}, true)) do
    local design = known_design(group)
    if design then
      known[#known + 1] = design
    else
      design = designs.import(player, group.blueprints[1], group_name(group))
      for i = 2, #group.blueprints do
        designs.import_tier(player, design, group.blueprints[i])
      end
      for t = 1, designs.max_tier(design) do
        designs.save(design, t, player.force)
      end
      folders.move_design(design, group_folder(base, group.path))
      created[#created + 1] = design
    end
  end
  return created, known
end

-- Turn `stack` (empty or not) into a book of a design's saved tiers, staging each blueprint in `staging`.
-- Returns the number of blueprints put in the book.
local function fill_design_book(stack, staging, design)
  stack.set_stack({ name = "blueprint-book", count = 1 })
  stack.label = design.name
  local inv = stack.get_inventory(defines.inventory.item_main)
  local n = 0
  for t = 1, designs.max_tier(design) do
    local cell = design.tiers[t]
    if cell and cell.export then
      staging.set_stack({ name = "blueprint", count = 1 })
      if staging.import_stack(cell.export) == 0 and inv.insert(staging) > 0 then
        n = n + 1
      end
    end
  end
  staging.clear()
  return n
end

-- Put a book of every saved tier of `design` in the player's cursor.
function M.give_design(player, design)
  if not player.clear_cursor() then return false end
  local cursor = player.cursor_stack
  if not cursor then return false end
  local temp = game.create_inventory(1)
  local n = fill_design_book(cursor, temp[1], design)
  temp.destroy()
  if n == 0 then
    cursor.clear()
    player.print({ "bpd.nothing-saved", design.name })
    return false
  end
  player.print({ "bpd.book-given", design.name, n })
  return true
end

-- Fill `stack` with a book of folder `id` (nil = top level): a book per folder inside it, then a book per
-- design in it. `temp` is a scratch inventory with at least depth + 2 slots, used from slot `depth` on.
-- Returns how many design books went in (at any depth); folders with nothing saved are left out.
local function fill_folder_book(stack, temp, depth, id, label)
  stack.set_stack({ name = "blueprint-book", count = 1 })
  stack.label = label
  local inv = stack.get_inventory(defines.inventory.item_main)
  local fs, ds = folders.children(id)
  local count = 0
  for _, f in ipairs(fs) do
    local n = fill_folder_book(temp[depth + 1], temp, depth + 1, f.id, f.name)
    if n > 0 and inv.insert(temp[depth + 1]) > 0 then count = count + n end
    temp[depth + 1].clear()
  end
  for _, design in ipairs(ds) do
    if fill_design_book(temp[depth + 1], temp[depth + 2], design) > 0 and inv.insert(temp[depth + 1]) > 0 then
      count = count + 1
    end
    temp[depth + 1].clear()
  end
  return count
end

local function folder_depth()
  local n = 0
  for _, f in ipairs(folders.flat()) do
    if f.depth + 1 > n then n = f.depth + 1 end
  end
  return n
end

-- Put a book of folder `id` (nil = every design, as EXPORT_LABEL) in the player's cursor, with the same
-- nesting as the folders.
function M.give_folder(player, id)
  local folder = folders.get(id)
  if id and not folder then return false end
  if not player.clear_cursor() then return false end
  local cursor = player.cursor_stack
  if not cursor then return false end
  local temp = game.create_inventory(folder_depth() + 3)
  local count = fill_folder_book(cursor, temp, 0, folder and folder.id, folder and folder.name or M.EXPORT_LABEL)
  temp.destroy()
  if count == 0 then
    cursor.clear()
    player.print({ "bpd.nothing-to-export" })
    return false
  end
  player.print({ "bpd.books-given", count })
  return true
end

return M
