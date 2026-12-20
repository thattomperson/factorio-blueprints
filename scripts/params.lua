-- Parametrised blueprints.
--
-- A blueprint's parametrisation (Factorio 2.0+) is a list kept next to its entities, in the blueprint string
-- only: the runtime API can neither read nor write it. Each entry is either
--   { type = "id", id = "parameter-<n>", name?, ["quality-condition"]?, ["ingredient-of"]?, parameter? }
--     the entities use the placeholder "parameter-<n>" (an item, fluid, recipe or signal); placing the
--     blueprint asks which real thing it stands for, or ingredient-of works it out from another parameter.
--   { type = "number", number = "<value>", name?, variable?, formula?, dependent?, ["not-parametrised"]? }
--     every use of that number in the entities is replaced when placing.
-- So this module reads and writes the list by decoding the export string itself.
--
-- On the designer the entities keep their placeholders (as they do in the blueprint), and each cell keeps the
-- list (cell.parameters, plus cell.parameter_sets[version]) to write back into every blueprint it saves. A placed
-- copy has the real values the player picked; they are worked out once, just after placing, by comparing the
-- copy with the snapshot (inst.params), and put back in whenever an update builds something at that copy.

local deepcopy = require("scripts.copy")

local M = {}

local PLACEHOLDER = "^parameter%-%d+$"

function M.is_placeholder(v)
  return type(v) == "string" and v:match(PLACEHOLDER) ~= nil
end

---------------------------------------------------------------------------------------------------
-- Blueprint strings

-- The JSON text of a blueprint export string, or nil.
function M.decode(export)
  if not (helpers and type(export) == "string" and export:sub(1, 1) == "0") then return nil end
  local ok, text = pcall(helpers.decode_string, export:sub(2))
  if ok and type(text) == "string" then return text end
  return nil
end

local function encode(text)
  local ok, s = pcall(helpers.encode_string, text)
  if ok and type(s) == "string" then return "0" .. s end
  return nil
end

local function export_of(bp)
  local ok, s = pcall(function()
    if bp.object_name == "LuaRecord" then return bp.export_record() end
    return bp.export_stack()
  end)
  return ok and s or nil
end

-- The parametrisation of a blueprint (item stack, record or export string): a list, empty if it has none.
-- nil if it could not be read.
function M.read(bp)
  local export = type(bp) == "string" and bp or export_of(bp)
  local text = M.decode(export)
  if not text then return nil end
  local ok, data = pcall(helpers.json_to_table, text)
  if not (ok and type(data) == "table" and type(data.blueprint) == "table") then return nil end
  local list = {}
  for _, p in ipairs(data.blueprint.parameters or {}) do list[#list + 1] = p end
  return list
end

-- The placeholders a blueprint's JSON text uses, as a set.
function M.used(text)
  local set = {}
  for id in text:gmatch('"(parameter%-%d+)"') do set[id] = true end
  return set
end

local function index_of(id) return tonumber(id:match("(%d+)$")) end

-- The list to save with a blueprint whose entities use the placeholders in `used`: the kept list, without
-- entries for placeholders nothing uses any more, plus a plain entry for every placeholder used but not listed
-- (a placeholder picked straight on the designer). Number entries are always kept.
function M.complete(list, used)
  local out, listed = {}, {}
  for _, p in ipairs(list or {}) do
    if p.type == "id" and M.is_placeholder(p.id) then
      if used[p.id] and not listed[p.id] then
        listed[p.id] = true
        out[#out + 1] = p
      end
    else
      out[#out + 1] = p
    end
  end
  local missing = {}
  for id in pairs(used) do
    if not listed[id] then missing[#missing + 1] = id end
  end
  table.sort(missing, function(a, b) return index_of(a) < index_of(b) end)
  for _, id in ipairs(missing) do out[#out + 1] = { type = "id", id = id } end
  return out
end

-- Write `list` into a freshly captured blueprint held by an item stack (one that has no list yet, as
-- create_blueprint makes them). `patch(text)`, if given, may change the rest of the JSON in the same go.
-- Returns true, or false and why not (for the log).
function M.write(stack, list, patch)
  if M.none(list) and not patch then return true end
  local export = export_of(stack)
  local text = M.decode(export)
  if not text then return false, "could not decode the blueprint" end
  if not M.none(list) then
    local ok, json = pcall(helpers.table_to_json, list)
    if not (ok and type(json) == "string") then return false, "could not encode the list: " .. tostring(json) end
    local n
    text, n = text:gsub('^(%s*{%s*"blueprint"%s*:%s*{)', function(h) return h .. '"parameters":' .. json .. "," end, 1)
    if n ~= 1 then return false, "unexpected blueprint JSON: " .. text:sub(1, 40) end
  end
  if patch then text = patch(text) end
  local new = encode(text)
  if not new then return false, "could not encode the blueprint" end
  local result = stack.import_stack(new)
  if result == 1 or not stack.is_blueprint_setup() then
    stack.import_stack(export)   -- put the blueprint back as it was
    return false, "the game refused the blueprint (" .. tostring(result) .. ")"
  end
  return true
end

-- Does a blueprint's list (as read back) keep every name of `list`?
function M.keeps_names(read_back, list)
  local names = {}
  for _, p in ipairs(read_back or {}) do
    local key = p.type == "number" and ("#" .. tostring(p.number)) or tostring(p.id)
    names[key] = p.name or ""
  end
  for _, p in ipairs(list or {}) do
    local key = p.type == "number" and ("#" .. tostring(p.number)) or tostring(p.id)
    if (p.name or "") ~= "" and names[key] ~= p.name then return false end
  end
  return true
end

-- A short fingerprint of a list, to tell whether a player changed a blueprint's parametrisation since we
-- saved it (the marker carries it as bpd_ph).
function M.digest(list)
  local s = serpent.line(list or {}, { sortkeys = true, comment = false })
  local h = 0
  for i = 1, #s do h = (h * 31 + s:byte(i)) % 2147483647 end
  return h
end

-- Is the list empty (nothing to ask when placing)?
function M.none(list) return list == nil or #list == 0 end

---------------------------------------------------------------------------------------------------
-- Placed copies

-- Fields that are never parametrised numbers.
local STRUCTURAL = {
  position = true, direction = true, entity_number = true, index = true, mirror = true, wires = true,
  x = true, y = true, tags = true, items = true, orientation = true,
}

-- Number entries of a list as { [value] = true }.
local function numbers_of(list)
  local set = {}
  for _, p in ipairs(list or {}) do
    if p.type == "number" and tonumber(p.number) then set[tonumber(p.number)] = true end
  end
  return set
end

-- Learn the real values a copy uses: walk a snapshot entity next to the same entity as built at the copy and
-- record what each placeholder (and parametrised number) became. Adds to `found` = { ids = {}, numbers = {} }.
function M.learn(snap, real, list, found)
  local nums = numbers_of(list)
  local function walk(a, b, key, ids_only)
    if type(a) == "table" then
      if type(b) ~= "table" or key == "position" or key == "wires" or key == "tags" then return end
      for k, v in pairs(a) do walk(v, b[k], k, ids_only or STRUCTURAL[key]) end
    elseif M.is_placeholder(a) then
      if type(b) == "string" and not M.is_placeholder(b) and not found.ids[a] then found.ids[a] = b end
    elseif type(a) == "number" and nums[a] and not ids_only and not STRUCTURAL[key] then
      if type(b) == "number" and found.numbers[a] == nil then found.numbers[a] = b end
    end
  end
  walk(snap, real)
  return found
end

-- Does a snapshot entity use any placeholder?
function M.uses_placeholder(e)
  local hit = false
  local function walk(a)
    if hit then return end
    if type(a) == "table" then
      for _, v in pairs(a) do walk(v) end
    elseif M.is_placeholder(a) then
      hit = true
    end
  end
  walk(e)
  return hit
end

-- A copy of snapshot entity `e` with a copy's values put in. `values` = { ids = {}, numbers = {} } (inst.params).
-- Returns the entity, or nil and the first placeholder the copy has no value for.
function M.resolve(e, values)
  local ids = values and values.ids or {}
  local numbers = values and values.numbers or {}
  local out = deepcopy(e)
  local missing
  local function walk(t, ids_only)
    for k, v in pairs(t) do
      if type(v) == "table" then
        if k ~= "position" and k ~= "wires" and k ~= "tags" then walk(v, ids_only or STRUCTURAL[k]) end
      elseif M.is_placeholder(v) then
        if ids[v] then t[k] = ids[v] else missing = missing or v end
      elseif type(v) == "number" and numbers[v] ~= nil and not ids_only and not STRUCTURAL[k] then
        t[k] = numbers[v]
      end
    end
  end
  walk(out)
  if missing then return nil, missing end
  return out
end

return M
