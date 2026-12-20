-- Folders for organising designs, nested any number of levels deep.
--
-- storage.folders[id] = { id, name, parent }   -- parent = folder id, or nil at the top level
-- design.folder = folder id, or nil at the top level
--
-- Folders are shared by everyone, like designs. Which folders a player has open is GUI state (gui.lua).
-- A folder id that no longer exists counts as the top level, so a stale reference is never fatal.

local M = {}

function M.init()
  storage.folders = storage.folders or {}
  storage.next_folder_id = storage.next_folder_id or 1
end

function M.get(id) return id and storage.folders[id] or nil end

-- The folder a design is in (nil at the top level or if its folder is gone).
function M.of_design(design)
  local f = M.get(design.folder)
  return f and f.id or nil
end

-- The folder a folder is in.
local function parent_of(folder)
  local p = M.get(folder.parent)
  return p and p.id or nil
end
M.parent_of = parent_of

function M.create(name, parent)
  local id = storage.next_folder_id
  storage.next_folder_id = id + 1
  local folder = { id = id, name = name or "New folder", parent = M.get(parent) and parent or nil }
  storage.folders[id] = folder
  return folder
end

function M.rename(folder, name)
  folder.name = name
end

-- True if folder `id` is `ancestor` or somewhere inside it.
function M.is_within(id, ancestor)
  local seen = {}
  while id and not seen[id] do
    if id == ancestor then return true end
    seen[id] = true
    local f = M.get(id)
    id = f and parent_of(f)
  end
  return false
end

-- Move a folder into `parent` (nil = top level). Refused (false) if that would put it inside itself.
function M.move(folder, parent)
  parent = M.get(parent) and parent or nil
  if parent and M.is_within(parent, folder.id) then return false end
  folder.parent = parent
  return true
end

function M.move_design(design, folder)
  design.folder = M.get(folder) and folder or nil
end

-- Delete a folder. Nothing in it is lost: its folders and designs move up into its parent.
function M.delete(folder)
  local parent = parent_of(folder)
  for _, f in pairs(storage.folders) do
    if f.parent == folder.id then f.parent = parent end
  end
  for _, d in pairs(storage.designs) do
    if d.folder == folder.id then d.folder = parent end
  end
  storage.folders[folder.id] = nil
end

-- The folder called `name` directly inside `parent`, created if there is none (used by book imports so
-- importing the same export twice doesn't make duplicate folders).
function M.find_or_create(name, parent)
  parent = M.get(parent) and parent or nil
  for _, f in pairs(storage.folders) do
    if parent_of(f) == parent and f.name == name then return f end
  end
  return M.create(name, parent)
end

local function by_name(a, b)
  local x, y = string.lower(a.name), string.lower(b.name)
  if x ~= y then return x < y end
  return a.id < b.id
end

-- What is directly inside `parent` (nil = top level): folders sorted by name, designs in creation order.
function M.children(parent)
  local fs, ds = {}, {}
  for _, f in pairs(storage.folders) do
    if parent_of(f) == parent then fs[#fs + 1] = f end
  end
  for _, d in pairs(storage.designs) do
    if M.of_design(d) == parent then ds[#ds + 1] = d end
  end
  table.sort(fs, by_name)
  table.sort(ds, function(a, b) return a.id < b.id end)
  return fs, ds
end

-- Every folder in tree order as { folder, depth }, leaving out `skip` and everything inside it.
function M.flat(skip)
  local out = {}
  local function walk(parent, depth)
    local fs = M.children(parent)
    for _, f in ipairs(fs) do
      if f.id ~= skip then
        out[#out + 1] = { folder = f, depth = depth }
        walk(f.id, depth + 1)
      end
    end
  end
  walk(nil, 0)
  return out
end

-- The names from the top level down to folder `id`, e.g. { "Train Stuff", "Stations", "Drop Off" }.
function M.path(id)
  local names, seen = {}, {}
  local f = M.get(id)
  while f and not seen[f.id] do
    seen[f.id] = true
    table.insert(names, 1, f.name)
    f = M.get(f.parent)
  end
  return names
end

function M.path_text(id)
  return table.concat(M.path(id), " / ")
end

-- Every design inside folder `id` (nil = everything), at any depth, in tree order.
function M.designs_within(id)
  local out = {}
  local function walk(parent)
    local fs, ds = M.children(parent)
    for _, d in ipairs(ds) do out[#out + 1] = d end
    for _, f in ipairs(fs) do walk(f.id) end
  end
  walk(id)
  return out
end

-- How many folders and designs are inside folder `id`, at any depth.
function M.count_within(id)
  local nf, nd = 0, 0
  local function walk(parent)
    local fs, ds = M.children(parent)
    nf, nd = nf + #fs, nd + #ds
    for _, f in ipairs(fs) do walk(f.id) end
  end
  walk(id)
  return nf, nd
end

return M
