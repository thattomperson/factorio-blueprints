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
    local id = M.id_name(p)
    if p.type == "id" and M.is_placeholder(id) then
      if used[id] and not listed[id] then
        listed[id] = true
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

-- Where the blueprint's own "parameters" list is in its JSON text: the start and end of the array (the
-- positions of "[" and "]"), or nil. Only the list of the blueprint object itself counts, not an entity's.
local function list_span(text)
  local depth, i, n = 0, 1, #text
  local last_key
  while i <= n do
    local c = text:sub(i, i)
    if c == '"' then
      local j = i + 1
      while j <= n do
        local d = text:sub(j, j)
        if d == "\\" then j = j + 2
        elseif d == '"' then break
        else j = j + 1 end
      end
      last_key = text:sub(i + 1, j - 1)
      i = j + 1
    elseif c == "{" or c == "[" then
      if c == "[" and depth == 2 and last_key == "parameters" then
        -- find the matching "]"
        local level, j = 0, i
        while j <= n do
          local d = text:sub(j, j)
          if d == '"' then
            j = j + 1
            while j <= n and text:sub(j, j) ~= '"' do
              if text:sub(j, j) == "\\" then j = j + 1 end
              j = j + 1
            end
          elseif d == "[" or d == "{" then level = level + 1
          elseif d == "]" or d == "}" then
            level = level - 1
            if level == 0 then return i, j end
          end
          j = j + 1
        end
        return nil
      end
      depth = depth + 1
      last_key = nil
      i = i + 1
    elseif c == "}" or c == "]" then
      depth = depth - 1
      i = i + 1
    elseif c == ":" then
      i = i + 1
    else
      if c == "," then last_key = nil end
      i = i + 1
    end
  end
  return nil
end
M.list_span = list_span

-- What identifies an entry: its id (a placeholder or a real thing) or its number.
function M.key(p)
  if p.type == "number" then return "#" .. tostring(tonumber(p.number) or p.number) end
  local id = p.id
  if type(id) == "table" then return tostring(id.name) end
  return tostring(id)
end

-- The name of the thing an id entry stands for (nil for a number entry).
function M.id_name(p)
  if type(p.id) == "table" then return p.id.name end
  return p.id
end

local SETTINGS = { "name", "parameter", "quality-condition", "ingredient-of", "variable", "formula", "dependent",
  "not-parametrised" }

-- The game's own list for a blueprint with the player's settings from `ours` laid over it. The game keeps only
-- the rows that have something set up (placeholders, at least), so every row of ours that carries a setting is
-- kept even when the game doesn't list it (a number with a variable or formula, say). Rows keep our order; the
-- game's other rows follow in its order. (Rows nothing in the blueprint uses any more: see M.prune.)
function M.merge(game, ours)
  if M.none(game) then return ours or {} end
  local by_key = {}
  for _, p in ipairs(game) do by_key[M.key(p)] = p end
  local out, done = {}, {}
  local function take(base, over)
    local e = deepcopy(base)
    if over then
      for _, f in ipairs(SETTINGS) do e[f] = over[f] end
      if e.parameter == nil and base.parameter ~= nil and over.type == "id" and over.parameter == nil then
        e.parameter = base.parameter
      end
    end
    out[#out + 1] = e
  end
  for _, p in ipairs(ours or {}) do
    local k = M.key(p)
    if not done[k] and (by_key[k] or M.meaningful(p)) then
      done[k] = true
      take(by_key[k] or p, p)
    end
  end
  for _, p in ipairs(game) do
    local k = M.key(p)
    if not done[k] then
      done[k] = true
      take(p)
    end
  end
  return out
end

-- Write `list` into a blueprint held by an item stack, merged into the list the game already keeps in it
-- (M.merge). `patch(text)`, if given, may change the rest of the JSON in the same go.
-- Returns true, or false and why not (for the log).
function M.write(stack, list, patch)
  if M.none(list) and not patch then return true end
  local export = export_of(stack)
  local text = M.decode(export)
  if not text then return false, "could not decode the blueprint" end
  if not M.none(list) then
    local a, b = list_span(text)
    local game
    if a then
      local ok, t = pcall(helpers.json_to_table, text:sub(a, b))
      if ok and type(t) == "table" then game = t end
    end
    local merged = M.merge(game, list)
    local ok, json = pcall(helpers.table_to_json, merged)
    if not (ok and type(json) == "string" and json:sub(1, 1) == "[") then
      return false, "could not encode the list: " .. tostring(json)
    end
    if a then
      text = text:sub(1, a - 1) .. json .. text:sub(b + 1)
    else
      local n
      text, n = text:gsub('^(%s*{%s*"blueprint"%s*:%s*{)', function(h) return h .. '"parameters":' .. json .. "," end, 1)
      if n ~= 1 then return false, "unexpected blueprint JSON: " .. text:sub(1, 40) end
    end
  end
  if patch then text = patch(text) end
  local new = encode(text)
  if not new then return false, "could not encode the blueprint" end
  local result = stack.import_stack(new)
  if result == 1 or not stack.is_blueprint_setup() then
    log("blueprint-designer: the game refused this blueprint JSON: " .. text)
    stack.import_stack(export)   -- put the blueprint back as it was
    return false, "the game refused the blueprint (" .. tostring(result) .. ")"
  end
  return true
end

-- Does a blueprint's list (as read back) keep every row of `list` that has something set up, with its name,
-- variable and formula?
function M.keeps_names(read_back, list)
  local back = {}
  for _, p in ipairs(read_back or {}) do back[M.key(p)] = p end
  for _, p in ipairs(list or {}) do
    local b = back[M.key(p)]
    if M.meaningful(p) and not b then return false end
    if b then
      for _, f in ipairs({ "name", "variable", "formula" }) do
        if (p[f] or "") ~= "" and b[f] ~= p[f] then return false end
      end
    end
  end
  return true
end

---------------------------------------------------------------------------------------------------
-- The rows of the parametrisation window

-- Fields of a blueprint entity that never hold a thing or number a player would parametrise.
local SKIP = {
  position = true, entity_number = true, direction = true, index = true, wires = true, mirror = true,
  orientation = true, tags = true, items = true, color = true, quality = true, comparator = true,
  type = true, version = true, ["recipe_quality"] = true,
}
local SIGNAL_TYPES = { item = true, fluid = true, virtual = true, recipe = true, entity = true }

local function known_thing(name)
  if not prototypes then return true end
  return (prototypes.item and prototypes.item[name]) or (prototypes.fluid and prototypes.fluid[name])
    or (prototypes.recipe and prototypes.recipe[name]) or (prototypes.virtual_signal and prototypes.virtual_signal[name])
    or (prototypes.entity and prototypes.entity[name]) and true or false
end

-- Text for a number the way the game writes it in a parameter row.
function M.number_text(v)
  if v == math.floor(v) and math.abs(v) < 2 ^ 53 then return string.format("%d", v) end
  return tostring(v)
end

-- Fields the game reads before the rest of their table (a train stop's name before its limit; a condition left to
-- right, then its output).
local FIRST = { station = 0, first_signal = 1, first_constant = 2, second_signal = 3, second_constant = 4, constant = 5,
  output_signal = 6 }

local function sorted_keys(t)
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b)
    if type(a) ~= type(b) then return type(a) == "number" end
    local fa, fb = FIRST[a] or 99, FIRST[b] or 99
    if fa ~= fb then return fa < fb end
    return a < b
  end)
  return keys
end

-- Signals that stand for "many signals" rather than one thing; the game doesn't offer them as parameters.
local SPECIAL = { ["signal-each"] = true, ["signal-everything"] = true, ["signal-anything"] = true }
local function special(name)
  if SPECIAL[name] then return true end
  local vs = prototypes and prototypes.virtual_signal and prototypes.virtual_signal[name]
  return vs and vs.special or false
end

-- Rich text tags that name a thing ("[item=iron-plate]" in a train stop's name, say) and their signal type.
local RICH = { item = "item", fluid = "fluid", ["virtual-signal"] = "virtual", recipe = "recipe", entity = "entity" }

-- Every thing (item, fluid, recipe, signal...) and number in a blueprint's entities that the game's
-- parametrisation window offers, once each, in the order the game meets them (entity by entity, field by
-- field), as default rows: things unticked (placeholders ticked), numbers not parametrised.
function M.derive(text)
  if not text then return {} end
  local ok, data = pcall(helpers.json_to_table, text)
  local bp = ok and type(data) == "table" and data.blueprint
  if type(bp) ~= "table" then return {} end
  local entities = {}
  for _, e in pairs(bp.entities or {}) do entities[#entities + 1] = e end
  table.sort(entities, function(a, b) return (a.entity_number or 0) < (b.entity_number or 0) end)

  local rows, seen = {}, {}
  local function add_id(name, signal_type)
    if seen[name] or special(name) or not known_thing(name) then return end
    seen[name] = true
    local row = { type = "id", id = name, parameter = M.is_placeholder(name) }
    if signal_type then row.signal_type = signal_type end
    rows[#rows + 1] = row
  end
  local function add_number(v)
    local text = M.number_text(v)
    if seen["#" .. text] then return end
    seen["#" .. text] = true
    rows[#rows + 1] = { type = "number", number = text, ["not-parametrised"] = true }
  end
  local function walk(t, top)
    -- a signal: { type?, name }
    if not top and type(t.name) == "string" and (t.type == nil or SIGNAL_TYPES[t.type]) then
      add_id(t.name, t.type)
    end
    for _, k in ipairs(sorted_keys(t)) do
      local v = t[k]
      if not SKIP[k] and k ~= "name" then
        if type(v) == "table" then
          walk(v, false)
        elseif type(v) == "number" then
          add_number(v)
        elseif type(v) == "string" and k == "recipe" then
          add_id(v, "recipe")
        elseif type(v) == "string" then
          for kind, name in v:gmatch("%[([%a%-]+)=([^%],]+)") do
            if RICH[kind] then add_id(name, RICH[kind]) end
          end
        end
      end
    end
  end
  for _, e in ipairs(entities) do
    if e.name ~= "bpd-marker" then walk(e, true) end
  end
  return rows
end

-- `list` without the rows for things and numbers the blueprint `text` (JSON) no longer uses.
function M.prune(list, text)
  local derived = M.derive(text)
  if #derived == 0 then return list end
  local keep = {}
  for _, p in ipairs(derived) do keep[M.key(p)] = true end
  for name in pairs(M.used(text) or {}) do keep[name] = true end
  local out = {}
  for _, p in ipairs(list or {}) do
    if keep[M.key(p)] then out[#out + 1] = p end
  end
  return out
end

-- Does a row carry anything beyond the game's defaults (so it has to be saved)?
function M.meaningful(p)
  if (p.name or "") ~= "" or p.variable or p.formula or p.dependent or p["ingredient-of"] then return true end
  if p.type == "number" then return not p["not-parametrised"] end
  if M.is_placeholder(M.id_name(p)) then return p.parameter == false end
  return p.parameter == true
end

-- The window's rows: the saved rows first, in their (evaluation) order, then every other thing and number the
-- blueprint offers, in the order they come up. `derived` from M.derive, `saved` = the tier's list.
function M.rows(derived, saved)
  local out, have = {}, {}
  local by_key = {}
  for _, p in ipairs(derived or {}) do by_key[M.key(p)] = p end
  for _, p in ipairs(saved or {}) do
    local k = M.key(p)
    if not have[k] and (by_key[k] or M.meaningful(p)) then
      have[k] = true
      local row = deepcopy(p)
      if row.type == "id" and row.parameter == nil then row.parameter = true end
      if row.type == "number" and row["not-parametrised"] == nil and not M.meaningful(row) then row["not-parametrised"] = true end
      if by_key[k] and by_key[k].signal_type then row.signal_type = by_key[k].signal_type end
      out[#out + 1] = row
    end
  end
  for _, p in ipairs(derived or {}) do
    local k = M.key(p)
    if not have[k] then
      have[k] = true
      out[#out + 1] = deepcopy(p)
    end
  end
  return out
end

-- The rows worth saving, without the window's own fields.
function M.to_save(rows)
  local out = {}
  for _, p in ipairs(rows or {}) do
    if M.meaningful(p) then
      local e = deepcopy(p)
      e.signal_type = nil
      out[#out + 1] = e
    end
  end
  return out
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
    if p.type == "number" and tonumber(p.number) and not p["not-parametrised"] then set[tonumber(p.number)] = true end
  end
  return set
end

-- Learn the real values a copy uses: walk a snapshot entity next to the same entity as built at the copy and
-- record what each placeholder (and parametrised number) became. Adds to `found` = { ids = {}, numbers = {} }.
function M.learn(snap, real, list, found)
  local nums = numbers_of(list)
  local things = M.parametrised_things(list)
  local function walk(a, b, key, ids_only, top)
    if type(a) == "table" then
      if type(b) ~= "table" or key == "position" or key == "wires" or key == "tags" then return end
      for k, v in pairs(a) do walk(v, b[k], k, ids_only or STRUCTURAL[key], a == snap) end
    elseif M.is_placeholder(a) then
      if type(b) == "string" and not M.is_placeholder(b) and not found.ids[a] then found.ids[a] = b end
    elseif type(a) == "string" and things[a] and not (top and key == "name") then
      if type(b) == "string" and found.ids[a] == nil then found.ids[a] = b end
    elseif type(a) == "number" and nums[a] and not ids_only and not STRUCTURAL[key] then
      if type(b) == "number" and found.numbers[a] == nil then found.numbers[a] = b end
    end
  end
  walk(snap, real)
  return found
end

-- Real things (not placeholders) that a list makes parameters: { [name] = true }.
function M.parametrised_things(list)
  local set = {}
  for _, p in ipairs(list or {}) do
    local id = M.id_name(p)
    if p.type == "id" and p.parameter ~= false and id and not M.is_placeholder(id) then set[id] = true end
  end
  return set
end

-- Does a list ask for anything when placing (beyond placeholders, which uses_placeholder finds)?
function M.asks(list)
  for _, p in ipairs(list or {}) do
    if p.type == "number" and not p["not-parametrised"] then return true end
    if p.type == "id" and p.parameter ~= false then return true end
  end
  return false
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
  local function walk(t, ids_only, top)
    for k, v in pairs(t) do
      if type(v) == "table" then
        if k ~= "position" and k ~= "wires" and k ~= "tags" then walk(v, ids_only or STRUCTURAL[k], false) end
      elseif M.is_placeholder(v) then
        if ids[v] then t[k] = ids[v] else missing = missing or v end
      elseif type(v) == "string" and ids[v] and not (top and k == "name") then
        t[k] = ids[v]
      elseif type(v) == "number" and numbers[v] ~= nil and not ids_only and not STRUCTURAL[k] then
        t[k] = numbers[v]
      end
    end
  end
  walk(out, false, true)
  if missing then return nil, missing end
  return out
end

return M
