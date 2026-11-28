-- Blueprint books: export designs as books and import books as designs.
--
-- Mapping:
--   one design      <-> a book holding one blueprint per tier, in tier order (book label = design name)
--   several designs <-> a book of such books (one nested book per design)
-- On import, every book that holds blueprints directly becomes one design (its blueprints become T1, T2, ...
-- in book order) and nested books are searched too, so both shapes above, and plain books from elsewhere, work.

local designs = require("scripts.designs")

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

-- One { label, blueprints } group per book (this one or nested) that holds blueprints directly.
local function collect(book, out)
  local blueprints, books = children(book)
  if #blueprints > 0 then
    out[#out + 1] = { label = book.label, blueprints = blueprints }
  end
  for _, b in ipairs(books) do collect(b, out) end
  return out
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

-- Import a book. Returns the list of designs created and the list of existing designs it matched.
function M.import(player, book)
  local created, known = {}, {}
  for _, group in ipairs(collect(book, {})) do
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

-- Put a book holding one book per design (each with its saved tiers) in the player's cursor.
-- `list` is the designs to include, in order.
function M.give_all(player, list)
  if not player.clear_cursor() then return false end
  local cursor = player.cursor_stack
  if not cursor then return false end
  cursor.set_stack({ name = "blueprint-book", count = 1 })
  cursor.label = "Blueprint designs"
  local top = cursor.get_inventory(defines.inventory.item_main)
  local temp = game.create_inventory(2)
  local count = 0
  for _, design in ipairs(list) do
    if fill_design_book(temp[2], temp[1], design) > 0 and top.insert(temp[2]) > 0 then
      count = count + 1
    end
    temp[2].clear()
  end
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
