-- Design records, importing blueprints into design cells, and capturing cells back into blueprints.
--
-- storage.designs[id] = {
--   id, name,
--   tiers = { [n] = cell },
--   deleted_tiers = { n, ... },   -- tier numbers deleted so far, in order; later tiers moved down each time
-- }
-- Saved blueprints carry bpd_rev = #deleted_tiers at the time they were made, so a blueprint made before a
-- deletion still maps to the right tier (or to none, if its tier was the one deleted).
-- cell = {
--   tier,
--   version,          -- bumped every time a save changes the content
--   export,           -- blueprint export string of the latest saved version
--   snapshot,         -- normalised entity list of the latest version (used by tier diffs / instance updates)
--   snapshots,        -- { [version] = snapshot } for every saved version (old ones are diffed against)
--   tiles,            -- normalised tile list of the latest version: { name, position = tile centre - marker }
--   tile_snapshots,   -- { [version] = tiles } like snapshots (missing for versions saved before 0.2.6)
--   saved_tick,       -- game.tick of the last save that changed the content
--   radar, marker, outline, label   -- runtime objects on the designer surface
-- }

local surf = require("scripts.surface")
local deepcopy = require("scripts.copy")
local testing = require("scripts.testing")

local M = {}

M.MARKER = "bpd-marker"

function M.init()
  storage.designs = storage.designs or {}
  storage.next_design_id = storage.next_design_id or 1
  if not (storage.scratch and storage.scratch.valid) then
    storage.scratch = game.create_inventory(1)
  end
end

function M.scratch_blueprint()
  local stack = storage.scratch[1]
  stack.clear()
  stack.set_stack({ name = "blueprint", count = 1 })
  return stack
end

function M.get(id) return storage.designs[id] end

function M.create(name, force)
  local id = storage.next_design_id
  storage.next_design_id = id + 1
  local design = { id = id, name = name or ("Design " .. id), tiers = {} }
  storage.designs[id] = design
  M.ensure_tier(design, 1, force)
  return design
end

function M.ensure_tier(design, tier, force)
  local cell = design.tiers[tier]
  if not cell then
    cell = { tier = tier, version = 0 }
    design.tiers[tier] = cell
  end
  surf.prepare_cell(cell, design, force)
  return cell
end

function M.max_tier(design)
  local n = 0
  for t in pairs(design.tiers) do if t > n then n = t end end
  return n
end

-- Add the next tier, starting as an exact copy of `from_tier`'s cell. Returns the new tier number.
function M.new_tier(design, from_tier, force)
  local tier = M.max_tier(design) + 1
  local cell = M.ensure_tier(design, tier, force)   -- generates chunks, radar, marker
  local surface = surf.get()
  surface.clone_area({
    source_area = surf.area(design.id, from_tier),
    destination_area = surf.area(design.id, tier),
    destination_surface = surface,
    clone_tiles = true,
    clone_entities = true,
    clone_decoratives = false,
    clear_destination_entities = true,
    expand_map = false,
    create_build_effect_smoke = false,
  })
  surf.prepare_cell(cell, design, force)            -- re-find the cloned marker and radar
  testing.apply(design, tier)                       -- the copy starts stopped, even if the source was running
  return tier
end

-- Map a tier number recorded at revision `rev` (number of deletions back then) to today's numbering.
-- Returns nil if that tier has since been deleted.
function M.resolve_tier(design, tier, rev)
  local deleted = design.deleted_tiers or {}
  for i = (rev or 0) + 1, #deleted do
    local d = deleted[i]
    if tier == d then return nil end
    if tier > d then tier = tier - 1 end
  end
  return tier
end

function M.rev(design)
  return design.deleted_tiers and #design.deleted_tiers or 0
end

-- `origin` (optional) is the design origin's offset from the marker in the blueprint, set when the marker
-- was moved inside the blueprint's contents (see contain_marker). Absent means the marker is the origin.
function M.marker_tags(design, tier, version, origin)
  local tags = { bpd_design = design.id, bpd_tier = tier, bpd_version = version, bpd_rev = M.rev(design) }
  if origin and (origin.x ~= 0 or origin.y ~= 0) then
    tags.bpd_ox, tags.bpd_oy = origin.x, origin.y
  end
  return tags
end

-- The design origin's offset from a marker, read from its tags.
function M.tag_origin(tags)
  return { x = tags and tags.bpd_ox or 0, y = tags and tags.bpd_oy or 0 }
end

-- Destroy everything in a cell's area and put the plain lab floor back.
local function wipe_area(surface, area)
  for _, e in pairs(surface.find_entities_filtered({ area = area })) do
    if e.valid and e.type ~= "character" then e.destroy() end
  end
  local tiles = {}
  for x = area.left_top.x, area.right_bottom.x - 1 do
    for y = area.left_top.y, area.right_bottom.y - 1 do
      local pos = { x = x, y = y }
      tiles[#tiles + 1] = { name = surf.lab_tile_at(pos), position = pos }
    end
  end
  surface.set_tiles(tiles, true, false, true, false)
end

local function drop_render(cell)
  if cell.outline and cell.outline.valid then cell.outline.destroy() end
  if cell.label and cell.label.valid then cell.label.destroy() end
  cell.outline, cell.label = nil, nil
end

-- Re-tag a cell's stored export so it names its current tier number (after tiers moved).
local function refresh_export(design, cell)
  if not cell.export then return end
  local stack = M.scratch_blueprint()
  if stack.import_stack(cell.export) ~= 0 or not stack.is_blueprint_setup() then return end
  for i, e in pairs(stack.get_blueprint_entities() or {}) do
    if e.name == M.MARKER then
      stack.set_blueprint_entity_tags(i, M.marker_tags(design, cell.tier, cell.version, M.tag_origin(e.tags)))
      break
    end
  end
  stack.label = design.name .. " T" .. cell.tier
  cell.export = stack.export_stack()
end

-- Delete a tier: its designer cell is cleared and every later tier moves down one (cells, numbers, exports).
-- The caller handles placed copies and players on the designer. Returns false if it is the only tier.
function M.delete_tier(design, tier, force)
  local max = M.max_tier(design)
  if max <= 1 or not design.tiers[tier] then return false end
  local surface = surf.get()

  drop_render(design.tiers[tier])
  for t = tier + 1, max do
    -- Move cell t into column t-1 (overwriting whatever is there, including the deleted tier's contents).
    surface.clone_area({
      source_area = surf.area(design.id, t),
      destination_area = surf.area(design.id, t - 1),
      destination_surface = surface,
      clone_tiles = true,
      clone_entities = true,
      clone_decoratives = false,
      clear_destination_entities = true,
      expand_map = false,
      create_build_effect_smoke = false,
    })
    local cell = design.tiers[t]
    drop_render(cell)
    cell.tier = t - 1
    cell.radar, cell.marker = nil, nil
    design.tiers[t - 1] = cell
  end
  design.tiers[max] = nil
  wipe_area(surface, surf.area(design.id, max))

  design.deleted_tiers = design.deleted_tiers or {}
  design.deleted_tiers[#design.deleted_tiers + 1] = tier

  for t = tier, max - 1 do
    local cell = design.tiers[t]
    surf.prepare_cell(cell, design, force)   -- re-find the moved marker and radar, redraw outline/label
    refresh_export(design, cell)
  end
  return true
end

-- Delete a whole design: every tier's cell is cleared. The caller handles placed copies and editors.
function M.delete(design)
  local surface = surf.get()
  for t, cell in pairs(design.tiers) do
    drop_render(cell)
    wipe_area(surface, surf.area(design.id, t))
  end
  storage.designs[design.id] = nil
end

-- Is this cursor thing a blueprint we can read? Accepts an item stack or a library record.
function M.readable_blueprint(player)
  local stack = player.cursor_stack
  if stack and stack.valid_for_read and stack.is_blueprint and stack.is_blueprint_setup() then
    return stack
  end
  local record = player.cursor_record
  if record and record.valid and record.type == "blueprint" and record.is_blueprint_setup() then
    return record
  end
  return nil
end

-- Returns design_id, tier from the marker inside a blueprint (or nil). tier is nil if it was deleted.
function M.identify(blueprint)
  local entities = blueprint.get_blueprint_entities() or {}
  for _, e in pairs(entities) do
    if e.name == M.MARKER and e.tags and e.tags.bpd_design then
      local id, tier = e.tags.bpd_design, e.tags.bpd_tier or 1
      local design = M.get(id)
      if design then tier = M.resolve_tier(design, tier, e.tags.bpd_rev) end
      return id, tier, e.tags.bpd_version
    end
  end
  return nil
end

local function revive_all(entities)
  for _, ghost in pairs(entities) do
    if ghost.valid and (ghost.type == "entity-ghost" or ghost.type == "tile-ghost") then
      M.instant_revive(ghost)
    end
  end
end

-- Remove the tile under a deconstructible-tile-proxy on the designer, putting the floor back.
function M.remove_tile_at(proxy)
  local surface, pos = proxy.surface, proxy.position
  local x, y = math.floor(pos.x), math.floor(pos.y)
  proxy.destroy()
  local floor = surface.get_hidden_tile({ x, y }) or surf.lab_tile_at({ x = x, y = y })
  surface.set_tiles({ { name = floor, position = { x, y } } }, true, false, true, false)
end

-- Make a designer cell "real": build every ghost left in it (entity and tile ghosts) and carry out every
-- pending deconstruction. Ghosts and proxies can be left over when the game doesn't raise a build/deconstruct
-- event for them (e.g. tile ghosts from build_blueprint), and they are never captured into blueprints.
function M.settle(design, tier)
  local surface = surf.get()
  local area = surf.area(design.id, tier)
  revive_all(surface.find_entities_filtered({ area = area, type = { "entity-ghost", "tile-ghost" } }))
  for _, proxy in pairs(surface.find_entities_filtered({ area = area, type = "deconstructible-tile-proxy" })) do
    if proxy.valid then M.remove_tile_at(proxy) end
  end
  testing.sweep(surface, area)   -- every test loader has its chest, and no chest outlives its loader
end

-- Turn a ghost on the designer surface into a real (inert) entity, filling module requests.
function M.instant_revive(ghost)
  if ghost.type == "entity-ghost" and ghost.ghost_name == M.MARKER then
    -- Only the mod places markers on the designer surface.
    ghost.destroy()
    return nil
  end
  local running = testing.is_running(ghost.position)
  local fixture = testing.restore(ghost)   -- a display panel standing in for a test fixture
  if fixture ~= nil then
    if fixture then
      fixture.disabled_by_script = not running
      if fixture.name == testing.LOADER then testing.sync_loader(fixture) end
    end
    return fixture or nil
  end
  local _, entity, proxy = ghost.silent_revive({ raise_revive = false })
  if proxy and proxy.valid then
    if entity and entity.valid then
      for _, req in pairs(proxy.item_requests) do
        pcall(entity.insert, { name = req.name, quality = req.quality, count = req.count })
      end
    end
    proxy.destroy()
  end
  if entity and entity.valid then
    entity.disabled_by_script = not running
    if entity.name == testing.LOADER then testing.sync_loader(entity) end
  end
  return entity
end

-- Build a blueprint into a design cell that is still empty. Prints a warning if nothing could be built.
local function build_into(player, design, tier, blueprint)
  local cell = design.tiers[tier]
  local surface = surf.get()

  local ghosts = blueprint.build_blueprint({
    surface = surface,
    force = player.force,
    position = surf.center(design.id, tier),
    build_mode = defines.build_mode.forced,
    raise_built = false,
  })
  revive_all(ghosts)
  M.settle(design, tier)   -- tile ghosts are not always among the returned ghosts

  -- An imported blueprint may carry a marker from another save/design; keep only ours.
  for _, m in pairs(surface.find_entities_filtered({ name = M.MARKER, area = surf.area(design.id, tier) })) do
    if m ~= cell.marker then m.destroy() end
  end

  local bp_entities = blueprint.get_blueprint_entities() or {}
  if #bp_entities > 0 and #ghosts == 0 then
    player.print({ "bpd.import-nothing-built" })
  end
end

-- Build a blueprint (item stack or library record) into a fresh design. Returns the design.
-- `name` defaults to the blueprint's label.
function M.import(player, blueprint, name)
  if not name or name == "" then name = blueprint.label end
  local design = M.create((name and name ~= "") and name or nil, player.force)
  build_into(player, design, 1, blueprint)
  return design
end

-- Build a blueprint into a new tier after the design's last one. Returns the tier number.
function M.import_tier(player, design, blueprint)
  local tier = M.max_tier(design) + 1
  M.ensure_tier(design, tier, player.force)
  build_into(player, design, tier, blueprint)
  return tier
end

-- Strip volatile fields so two captures of the same layout compare equal.
local function normalise(entities, marker_index)
  local list = {}
  local origin = entities[marker_index] and entities[marker_index].position or { x = 0, y = 0 }
  for i, e in pairs(entities) do
    if i ~= marker_index then
      local copy = deepcopy(e)
      copy.entity_number = nil
      copy.wires = nil   -- wire references use entity numbers, which shift between captures
      copy.position = { x = e.position.x - origin.x, y = e.position.y - origin.y }
      list[#list + 1] = copy
    end
  end
  table.sort(list, function(a, b)
    if a.position.y ~= b.position.y then return a.position.y < b.position.y end
    if a.position.x ~= b.position.x then return a.position.x < b.position.x end
    return a.name < b.name
  end)
  return list
end

-- Tiles as offsets of the tile centre from the marker (the same space as entity positions), sorted.
local function normalise_tiles(tiles, origin)
  local list = {}
  for _, t in pairs(tiles) do
    list[#list + 1] = {
      name = t.name,
      position = { x = t.position.x + 0.5 - origin.x, y = t.position.y + 0.5 - origin.y },
    }
  end
  table.sort(list, function(a, b)
    if a.position.y ~= b.position.y then return a.position.y < b.position.y end
    return a.position.x < b.position.x
  end)
  return list
end
M.normalise_tiles = normalise_tiles

-- The marker lives at the cell centre, which can be far from the design itself; captured as is it would
-- stretch the blueprint's bounds with apparent empty space. Move it (in the blueprint only) to the tile
-- inside the contents' bounding box nearest to where it was. It has no collision, so it can share a tile
-- with a building. Returns the design origin's offset from the moved marker ({0, 0} if it did not move).
local function contain_marker(stack, entities, marker_index)
  local marker = entities[marker_index]
  if not (marker and marker.name == M.MARKER) then return { x = 0, y = 0 } end
  local x1, y1, x2, y2
  local function grow(x, y)
    if not x1 then x1, y1, x2, y2 = x, y, x, y return end
    if x < x1 then x1 = x elseif x > x2 then x2 = x end
    if y < y1 then y1 = y elseif y > y2 then y2 = y end
  end
  for i, e in pairs(entities) do
    if i ~= marker_index then grow(e.position.x, e.position.y) end
  end
  for _, t in pairs(stack.get_blueprint_tiles() or {}) do grow(t.position.x + 0.5, t.position.y + 0.5) end
  local p = marker.position
  if not x1 then return { x = 0, y = 0 } end
  -- Clamp into the box, then snap to a tile centre: a clamped edge is some entity's centre, and the tile
  -- holding that centre lies within that entity, so the snapped point is still inside the contents.
  local x = math.floor(math.min(math.max(p.x, x1), x2)) + 0.5
  local y = math.floor(math.min(math.max(p.y, y1), y2)) + 0.5
  if x == p.x and y == p.y then return { x = 0, y = 0 } end
  marker.position = { x = x, y = y }
  stack.set_blueprint_entities(entities, false)   -- keep every other position (and the tiles) as they are
  return { x = p.x - x, y = p.y - y }
end
M.contain_marker = contain_marker

-- Capture a design cell into a blueprint. Returns the scratch stack holding it (valid until next call).
function M.save(design, tier, force)
  local cell = design.tiers[tier]
  M.settle(design, tier)
  local stack = M.scratch_blueprint()
  stack.create_blueprint({
    surface = surf.get(),
    force = force,
    area = surf.area(design.id, tier),
    always_include_tiles = true,
    include_entities = true,
    include_modules = true,
    include_station_names = true,
    include_trains = false,
    include_fuel = true,
  })
  if not stack.is_blueprint_setup() then
    return nil
  end
  testing.strip_blueprint(stack)   -- test loaders/chests become display panels, test power is dropped

  local entities = stack.get_blueprint_entities() or {}
  local marker_index
  for i, e in pairs(entities) do
    if e.name == M.MARKER then marker_index = i break end
  end

  local snapshot = normalise(entities, marker_index)
  local origin = marker_index and entities[marker_index].position or { x = 0.5, y = 0.5 }
  local tiles = normalise_tiles(stack.get_blueprint_tiles() or {}, origin)
  local changed = serpent.line(snapshot) ~= serpent.line(cell.snapshot or {})
    or serpent.line(tiles) ~= serpent.line(cell.tiles or {})
  if changed or cell.version == 0 then
    cell.version = cell.version + 1
    cell.snapshot = snapshot
    cell.snapshots = cell.snapshots or {}
    cell.snapshots[cell.version] = snapshot
    cell.tiles = tiles
    cell.tile_snapshots = cell.tile_snapshots or {}
    cell.tile_snapshots[cell.version] = tiles
    cell.saved_tick = game.tick
  end

  if marker_index then
    local origin = contain_marker(stack, entities, marker_index)
    stack.set_blueprint_entity_tags(marker_index, M.marker_tags(design, tier, cell.version, origin))
  end
  stack.label = design.name .. " T" .. tier
  cell.export = stack.export_stack()
  return stack, changed
end

-- Give the player the latest saved blueprint of a design tier in their cursor.
function M.give(player, design, tier)
  local cell = design.tiers[tier]
  if not (cell and cell.export) then
    player.print({ "bpd.nothing-saved", design.name })
    return false
  end
  if not player.clear_cursor() then return false end
  local cursor = player.cursor_stack
  if not cursor then return false end
  cursor.import_stack(cell.export)
  return true
end

return M
