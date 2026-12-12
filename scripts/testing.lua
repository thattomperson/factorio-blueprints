-- Test fixtures and test runs on the designer.
--
-- Fixtures are the mod's own prototypes, placed from the editing bar, so they are never confused with the
-- loaders and chests that are part of a design:
--   bpd-test-loader        1x1 loader with one filter per lane. The mod keeps a hidden bpd-test-loader-chest
--                          (an infinity chest) on its container side: an output loader is a source of whatever
--                          its lane filters name, an input loader is a sink that deletes what it takes in.
--   bpd-test-chest         infinity chest the player configures, for designs fed or emptied by inserters.
--   bpd-test-pipe          infinity pipe the player configures, a source or sink of one fluid.
--   bpd-test-power         electric energy interface.
-- Saved blueprints never contain them (see strip): each test loader, test chest or test pipe becomes a display
-- panel that says what it fed in (per lane) or took out, tagged so that pasting it back on the designer restores the
-- fixture, and test power is dropped.
--
-- A cell only runs while a player has switched its test on (cell.running). Otherwise everything on the
-- designer stays disabled_by_script as before, so designs cost no UPS.

local surf = require("scripts.surface")

local M = {}

M.LOADER = "bpd-test-loader"
M.LOADER_CHEST = "bpd-test-loader-chest"
M.CHEST = "bpd-test-chest"
M.PIPE = "bpd-test-pipe"
M.POWER = "bpd-test-power"
M.PANEL = "display-panel"
M.TOOLS = { M.LOADER, M.CHEST, M.PIPE, M.POWER }

local FIXTURES = { [M.LOADER] = true, [M.LOADER_CHEST] = true, [M.CHEST] = true, [M.PIPE] = true, [M.POWER] = true }

-- Never enabled/disabled or emptied by a test run.
local INFRA = { ["bpd-marker"] = true, ["bpd-editor-radar"] = true }
local SKIP_TYPES = {
  ["entity-ghost"] = true, ["tile-ghost"] = true, ["deconstructible-tile-proxy"] = true, ["item-request-proxy"] = true,
  ["character"] = true, ["item-entity"] = true,
}
local BELT_TYPES = {
  ["transport-belt"] = true, ["underground-belt"] = true, ["splitter"] = true, ["lane-splitter"] = true,
  ["loader"] = true, ["loader-1x1"] = true, ["linked-belt"] = true,
}

function M.is_fixture(name)
  return FIXTURES[name] == true
end

-- Prototype references read from the API can be strings or prototype objects.
local function name_of(v)
  if type(v) == "table" then return v.name end
  return v
end

---------------------------------------------------------------------------------------------------
-- Display panels in saved blueprints

local function item_text(f)
  if f.quality and f.quality ~= "normal" then
    return "[item=" .. f.name .. ",quality=" .. f.quality .. "]"
  end
  return "[item=" .. f.name .. "]"
end

local function same(a, b)
  return a and b and a.name == b.name and (a.quality or "normal") == (b.quality or "normal")
end

-- "Input: [item=a]" when both lanes carry the same, else "Input: left [item=a], right [item=b]".
function M.lane_text(label, left, right)
  if not left and not right then
    return label == "Input" and "Input: (not set)" or label
  end
  if same(left, right) then
    return label .. ": " .. item_text(left)
  end
  local parts = {}
  if left then parts[#parts + 1] = "left " .. item_text(left) end
  if right then parts[#parts + 1] = "right " .. item_text(right) end
  return label .. ": " .. table.concat(parts, ", ")
end

function M.list_text(label, items)
  if #items == 0 then return label end
  local parts = {}
  for _, f in ipairs(items) do parts[#parts + 1] = item_text(f) end
  return label .. ": " .. table.concat(parts, " ")
end

local function icon_for(f)
  if not f then return nil end
  return { type = "item", name = f.name, quality = f.quality }
end

-- The lane filters of a test loader blueprint entity: { left = {name, quality}, right = {...} }.
local function lanes_of(e)
  local lanes = {}
  for _, f in pairs(e.filters or {}) do
    local name = name_of(f.name)
    if name then
      local lane = { name = name, quality = name_of(f.quality) }
      if f.index == 1 then lanes.left = lane elseif f.index == 2 then lanes.right = lane end
    end
  end
  return lanes
end

-- The infinity filters of a test chest blueprint entity, in filter order.
local function chest_filters(e)
  local settings = e.infinity_settings or {}
  local list = {}
  for _, f in pairs(settings.filters or {}) do
    local name = name_of(f.name)
    if name then
      list[#list + 1] = { name = name, quality = name_of(f.quality), count = f.count, mode = f.mode, index = f.index }
    end
  end
  table.sort(list, function(a, b) return (a.index or 0) < (b.index or 0) end)
  for _, f in ipairs(list) do f.index = nil end
  return list, settings.remove_unfiltered_items == true
end

-- The fluid filter of a test pipe blueprint entity, or nil if no fluid is set.
local function pipe_filter(e)
  local f = e.infinity_settings
  local name = f and name_of(f.name)
  if not name then return nil end
  return { name = name, percentage = f.percentage, temperature = f.temperature, mode = f.mode }
end

-- A pipe that removes fluid ("remove", "at-most", or "exactly" an empty pipe) takes the design's output;
-- anything else fills the pipe, so it is one of the design's inputs.
local function pipe_is_sink(f)
  local mode = f.mode or "at-least"
  return mode == "remove" or mode == "at-most" or (mode == "exactly" and (f.percentage or 0) <= 0)
end

-- "Input: [fluid=steam]", with the temperature when it isn't the fluid's default ("Input: [fluid=steam] 500°C").
function M.pipe_text(f)
  if not f then return "Fluid: (not set)" end
  local text = (pipe_is_sink(f) and "Output" or "Input") .. ": [fluid=" .. f.name .. "]"
  if f.temperature and not pipe_is_sink(f) then
    local proto = prototypes.fluid and prototypes.fluid[f.name]
    if not (proto and proto.default_temperature == f.temperature) then
      text = text .. " " .. string.format("%g", f.temperature) .. "°C"
    end
  end
  return text
end

-- The display panel that stands in for a test fixture in a saved blueprint (nil for others).
function M.panel_for(e)
  local text, icon, tags
  if e.name == M.LOADER then
    local lanes = lanes_of(e)
    local source = e.type == "output"   -- items come out of the loader onto the belt: the design's input
    text = M.lane_text(source and "Input" or "Output", lanes.left, lanes.right)
    icon = icon_for(lanes.left or lanes.right)
    tags = { kind = "loader", type = e.type or "input", direction = e.direction or 0, left = lanes.left, right = lanes.right }
  elseif e.name == M.CHEST then
    local filters, remove = chest_filters(e)
    text = M.list_text(#filters > 0 and "Input" or "Output", filters)
    icon = icon_for(filters[1])
    tags = { kind = "chest", filters = filters, remove = remove }
  elseif e.name == M.PIPE then
    local f = pipe_filter(e)
    text = M.pipe_text(f)
    icon = f and { type = "fluid", name = f.name } or nil
    tags = { kind = "pipe", filter = f }
  else
    return nil
  end
  return {
    name = M.PANEL,
    position = { x = e.position.x, y = e.position.y },
    text = text,
    icon = icon,
    always_show = true,
    tags = { bpd_test = tags },
  }
end

-- Replace test fixtures in a list of blueprint entities: test loaders and chests become display panels,
-- everything else test-only is dropped, entity numbers are made contiguous again and wires that touched a
-- fixture are removed. Returns the new list and whether anything changed (the input list is reused if not).
function M.strip(entities)
  local any = false
  for _, e in pairs(entities) do
    if FIXTURES[e.name] then any = true break end
  end
  if not any then return entities, false end

  local out, keep = {}, {}
  for i = 1, #entities do
    local e = entities[i]
    if FIXTURES[e.name] then
      local panel = M.panel_for(e)
      if panel then
        out[#out + 1] = panel
        panel.entity_number = #out
      end
    else
      out[#out + 1] = e
      keep[e.entity_number] = #out
    end
  end
  for n, e in ipairs(out) do
    if e.wires then
      local wires = {}
      for _, w in ipairs(e.wires) do
        local a, b = keep[w[1]], keep[w[3]]
        if a and b then wires[#wires + 1] = { a, w[2], b, w[4] } end
      end
      e.wires = #wires > 0 and wires or nil
    end
    e.entity_number = n
  end
  return out, true
end

-- Strip the fixtures out of a blueprint (item stack or record) in place. Returns true if it changed.
function M.strip_blueprint(bp)
  local entities = bp.get_blueprint_entities()
  if not entities then return false end
  local stripped, changed = M.strip(entities)
  if changed then bp.set_blueprint_entities(stripped, false) end
  return changed
end

---------------------------------------------------------------------------------------------------
-- Loader companion chests

local function dir_vector(d)
  local D = defines.direction
  if d == D.north then return 0, -1 end
  if d == D.east then return 1, 0 end
  if d == D.south then return 0, 1 end
  return -1, 0
end

-- Where the loader's container goes: items always travel along the loader's direction, so an output loader
-- takes from behind it and an input loader puts in front of it. The other side is the fallback.
local function container_spots(loader)
  local dx, dy = dir_vector(loader.direction)
  local p = loader.position
  local front = { x = p.x + dx, y = p.y + dy }
  local back = { x = p.x - dx, y = p.y - dy }
  if loader.loader_type == "output" then return back, front end
  return front, back
end

local function filter_key(list)
  local parts = {}
  for _, f in ipairs(list) do
    parts[#parts + 1] = name_of(f.name) .. "/" .. (name_of(f.quality) or "normal") .. "/" .. (f.count or 0) .. "/" .. (f.mode or "at-least")
  end
  return table.concat(parts, ";")
end

-- The infinity filters a test loader's chest should hold: one stack of each item its lanes name.
local function wanted_filters(loader)
  local list, seen = {}, {}
  for i = 1, loader.filter_slot_count do
    local f = loader.get_filter(i)
    local name = type(f) == "table" and name_of(f.name) or f
    if type(name) == "string" then
      local quality = type(f) == "table" and name_of(f.quality) or "normal"
      local key = name .. "/" .. quality
      local proto = prototypes.item[name]
      if proto and not seen[key] then
        seen[key] = true
        list[#list + 1] = { name = name, quality = quality, count = proto.stack_size, mode = "at-least", index = #list + 1 }
      end
    end
  end
  return list
end

-- Make sure a test loader has its chest, on the side it actually takes from or puts into, holding what its
-- lane filters name. Returns the chest, or nil if there was no room for it.
function M.sync_loader(loader)
  if not (loader and loader.valid) then return nil end
  local surface, force = loader.surface, loader.force
  local primary, secondary = container_spots(loader)
  local chest = surface.find_entity(M.LOADER_CHEST, primary)
  if not chest then
    local other = surface.find_entity(M.LOADER_CHEST, secondary)
    if other and loader.loader_container == other then chest = other end
  end
  if not chest then
    chest = surface.create_entity({ name = M.LOADER_CHEST, position = primary, force = force, create_build_effect_smoke = false })
    if not (chest and loader.loader_container == chest) then
      -- In case the loader takes from the other side, try there and keep whichever one it picked up.
      local alt = surface.create_entity({ name = M.LOADER_CHEST, position = secondary, force = force, create_build_effect_smoke = false })
      if alt and loader.loader_container == alt then
        if chest then chest.destroy() end
        chest = alt
      elseif alt then
        if chest then alt.destroy() else chest = alt end
      end
    end
    if not chest then return nil end
  end

  local want = wanted_filters(loader)
  if filter_key(chest.infinity_container_filters or {}) ~= filter_key(want) then
    chest.infinity_container_filters = want
  end
  if not chest.remove_unfiltered_items then chest.remove_unfiltered_items = true end
  return chest
end

-- Give every test loader on a cell's surface its chest and remove chests whose loader is gone.
function M.sweep(surface)
  local claimed = {}
  for _, loader in pairs(surface.find_entities_filtered({ name = M.LOADER })) do
    local chest = M.sync_loader(loader)
    if chest then claimed[chest.unit_number] = true end
  end
  for _, chest in pairs(surface.find_entities_filtered({ name = M.LOADER_CHEST })) do
    if chest.valid and not claimed[chest.unit_number] then chest.destroy() end
  end
end

---------------------------------------------------------------------------------------------------
-- Restoring fixtures from their display panels

-- If `ghost` is a display panel ghost that stands in for a fixture (from a saved blueprint pasted or imported
-- on the designer), build the fixture in its place instead. Returns the fixture, or nil if it is not one.
function M.restore(ghost)
  if not (ghost.type == "entity-ghost" and ghost.ghost_name == M.PANEL) then return nil end
  local tags = ghost.tags
  local spec = tags and tags.bpd_test
  if type(spec) ~= "table" then return nil end
  local surface, position, force = ghost.surface, ghost.position, ghost.force
  local entity
  if spec.kind == "loader" then
    ghost.destroy()
    entity = surface.create_entity({ name = M.LOADER, position = position, force = force, direction = spec.direction or 0,
      type = spec.type or "input", create_build_effect_smoke = false })
    if entity then
      if spec.left then entity.set_filter(1, { name = spec.left.name, quality = spec.left.quality }) end
      if spec.right then entity.set_filter(2, { name = spec.right.name, quality = spec.right.quality }) end
    end
  elseif spec.kind == "chest" then
    ghost.destroy()
    entity = surface.create_entity({ name = M.CHEST, position = position, force = force, create_build_effect_smoke = false })
    if entity then
      local filters = {}
      for i, f in ipairs(spec.filters or {}) do
        filters[i] = { name = f.name, quality = f.quality, count = f.count, mode = f.mode, index = i }
      end
      entity.infinity_container_filters = filters
      entity.remove_unfiltered_items = spec.remove == true
    end
  elseif spec.kind == "pipe" then
    ghost.destroy()
    entity = surface.create_entity({ name = M.PIPE, position = position, force = force, create_build_effect_smoke = false })
    local f = spec.filter
    if entity and type(f) == "table" and f.name and prototypes.fluid[f.name] then
      entity.set_infinity_pipe_filter({ name = f.name, percentage = f.percentage, temperature = f.temperature, mode = f.mode })
    end
  else
    return nil
  end
  return entity or false
end

---------------------------------------------------------------------------------------------------
-- Test runs

-- Is the design cell on this surface being test-run?
function M.is_running(surface)
  local cell = surf.cell_of(surface)
  return cell ~= nil and cell.running == true
end

local function runnable(e)
  return e.valid and not INFRA[e.name] and not SKIP_TYPES[e.type] and e.name ~= M.LOADER_CHEST
end

-- Enable (running) or disable everything built in a cell.
function M.apply(design, tier)
  local cell = design.tiers[tier]
  if not cell then return end
  local surface = surf.surface_of(cell)
  if not surface then return end
  local disabled = not cell.running
  for _, e in pairs(surface.find_entities_filtered({})) do
    if runnable(e) then
      -- Not every entity type can be switched off; skip those rather than stop the whole run.
      pcall(function() if e.disabled_by_script ~= disabled then e.disabled_by_script = disabled end end)
    end
  end
end

function M.set_running(design, tier, on)
  local cell = design.tiers[tier]
  if not cell then return end
  cell.running = on and true or nil
  M.apply(design, tier)
end

-- Empty belts, machines and inserter hands in a cell (modules stay), and pick up items lying on the ground.
-- Test chests keep their settings.
function M.clear_items(design, tier)
  local surface = surf.surface_of(design.tiers[tier])
  if not surface then return end
  for _, e in pairs(surface.find_entities_filtered({})) do
    if e.valid and e.type == "item-entity" then
      e.destroy()
    elseif runnable(e) and e.type ~= "infinity-container" then
      pcall(function()   -- an unusual entity type must not stop the rest from being cleared
        if BELT_TYPES[e.type] then
          for i = 1, e.get_max_transport_line_index() do e.get_transport_line(i).clear() end
        end
        local modules = e.get_module_inventory()
        local skip = modules and modules.index
        for i = 1, e.get_max_inventory_index() do
          if i ~= skip then
            local inv = e.get_inventory(i)
            if inv then inv.clear() end
          end
        end
        if e.type == "inserter" then e.held_stack.clear() end
      end)
      pcall(e.clear_fluids)
    end
  end
end

-- Put a test fixture in the player's cursor as a ghost; on the designer it is built at once.
function M.give_tool(player, name)
  if not FIXTURES[name] or name == M.LOADER_CHEST then return false end
  if not player.clear_cursor() then return false end
  player.cursor_ghost = name
  return true
end

return M
