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
--   parameters,       -- the blueprint parametrisation saved with it (see params.lua), nil if none
--   parameter_sets,   -- { [version] = parameters } as last saved with each version
--   saved_tick,       -- game.tick of the last save that changed the content
--   design_id, surface_index,      -- the cell's own designer surface (see surface.lua)
--   radar, marker     -- runtime objects on that surface
-- }

local surf = require("scripts.surface")
local forces = require("scripts.forces")
local deepcopy = require("scripts.copy")
local testing = require("scripts.testing")
local params = require("scripts.params")

local M = {}

M.MARKER = "bpd-marker"

function M.init()
  surf.init()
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
  local source = surf.prepare_cell(design.tiers[from_tier], design, force)
  local cell = M.ensure_tier(design, tier, force)   -- new surface with chunks, radar, marker
  local area = surf.bounds(source)
  source.clone_area({
    source_area = area,
    destination_area = area,
    destination_surface = surf.surface_of(cell),
    clone_tiles = true,
    clone_entities = true,
    clone_decoratives = false,
    clear_destination_entities = true,
    expand_map = true,
    create_build_effect_smoke = false,
  })
  cell.radar, cell.marker = nil, nil
  cell.parameters = deepcopy(design.tiers[from_tier].parameters)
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
-- `ph` (optional) is the digest of the parametrisation saved with it (params.digest).
function M.marker_tags(design, tier, version, origin, ph)
  local tags = { bpd_design = design.id, bpd_tier = tier, bpd_version = version, bpd_rev = M.rev(design) }
  if origin and (origin.x ~= 0 or origin.y ~= 0) then
    tags.bpd_ox, tags.bpd_oy = origin.x, origin.y
  end
  tags.bpd_ph = ph
  return tags
end

-- The design origin's offset from a marker, read from its tags.
function M.tag_origin(tags)
  return { x = tags and tags.bpd_ox or 0, y = tags and tags.bpd_oy or 0 }
end

-- Re-tag a cell's stored export so it names its current tier number (after tiers moved).
local function refresh_export(design, cell)
  if not cell.export then return end
  local stack = M.scratch_blueprint()
  if stack.import_stack(cell.export) ~= 0 or not stack.is_blueprint_setup() then return end
  for i, e in pairs(stack.get_blueprint_entities() or {}) do
    if e.name == M.MARKER and not (e.tags and e.tags.bpd_nested) then
      local ph = e.tags and e.tags.bpd_ph
      stack.set_blueprint_entity_tags(i, M.marker_tags(design, cell.tier, cell.version, M.tag_origin(e.tags), ph))
      break
    end
  end
  stack.label = design.name .. " T" .. cell.tier
  cell.export = stack.export_stack()
end

-- Delete a tier: its surface is deleted and every later tier moves down one (numbers, exports, surface names).
-- The caller handles placed copies and players on the designer. Returns false if it is the only tier.
function M.delete_tier(design, tier, force)
  local max = M.max_tier(design)
  if max <= 1 or not design.tiers[tier] then return false end

  surf.delete(design.tiers[tier])
  for t = tier + 1, max do
    local cell = design.tiers[t]
    cell.tier = t - 1
    design.tiers[t - 1] = cell
  end
  design.tiers[max] = nil

  design.deleted_tiers = design.deleted_tiers or {}
  design.deleted_tiers[#design.deleted_tiers + 1] = tier

  for t = tier, max - 1 do
    local cell = design.tiers[t]
    surf.prepare_cell(cell, design, force)   -- shows the new tier number in the surface name
    refresh_export(design, cell)
  end
  return true
end

-- Rename a design; its surfaces show the new name.
function M.rename(design, name)
  design.name = name
  for _, cell in pairs(design.tiers) do surf.refresh_name(cell, design) end
end

-- Delete a whole design: every tier's surface goes. The caller handles placed copies and editors.
function M.delete(design)
  for _, cell in pairs(design.tiers) do surf.delete(cell) end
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

-- Returns design_id, tier, version, marker tags from the marker inside a blueprint (or nil). tier is nil if
-- it was deleted.
function M.identify(blueprint)
  local entities = blueprint.get_blueprint_entities() or {}
  for _, e in pairs(entities) do
    if e.name == M.MARKER and e.tags and e.tags.bpd_design and not e.tags.bpd_nested then
      local id, tier = e.tags.bpd_design, e.tags.bpd_tier or 1
      local design = M.get(id)
      if design then tier = M.resolve_tier(design, tier, e.tags.bpd_rev) end
      return id, tier, e.tags.bpd_version, e.tags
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
  local surface = surf.surface_of(design.tiers[tier])
  if not surface then return end
  revive_all(surface.find_entities_filtered({ type = { "entity-ghost", "tile-ghost" } }))
  for _, proxy in pairs(surface.find_entities_filtered({ type = "deconstructible-tile-proxy" })) do
    if proxy.valid then M.remove_tile_at(proxy) end
  end
  testing.sweep(surface)   -- every test loader has its chest, and no chest outlives its loader
end

-- Set by instances.lua: a design marker was pasted onto a designer cell (`tags` = its blueprint tags, or nil
-- to read them from the ghost). It may become a nested copy there; otherwise the ghost is destroyed.
-- `import` is true while a blueprint is being imported as a new design (see build_into).
function M.on_marker(ghost, tags, player_index, import) end

-- Turn a ghost on the designer surface into a real (inert) entity, filling module requests.
-- `tags` and `player_index` come from the build event, when there is one.
function M.instant_revive(ghost, tags, player_index)
  if ghost.type == "entity-ghost" and ghost.ghost_name == M.MARKER then
    -- The cell's own marker is placed by the mod; a pasted one is another design placed inside this one.
    M.on_marker(ghost, tags, player_index, false)
    if ghost.valid then ghost.destroy() end
    return nil
  end
  local running = testing.is_running(ghost.surface)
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
  local surface = surf.prepare_cell(cell, design, player.force)

  local ghosts = blueprint.build_blueprint({
    surface = surface,
    force = forces.designer(player.force),
    position = surf.ORIGIN,
    build_mode = defines.build_mode.forced,
    raise_built = false,
  })
  -- The blueprint's own marker (from another save, or a copy of another design) is dropped; markers of
  -- designs nested in it become nested copies in the new design.
  for _, ghost in pairs(ghosts) do
    if ghost.valid and ghost.type == "entity-ghost" and ghost.ghost_name == M.MARKER then
      local tags = ghost.tags or {}
      if tags.bpd_nested then M.on_marker(ghost, tags, nil, true) end
      if ghost.valid then ghost.destroy() end
    end
  end
  revive_all(ghosts)
  M.settle(design, tier)   -- tile ghosts are not always among the returned ghosts

  -- Keep only our own marker and those of nested copies.
  for _, m in pairs(surface.find_entities_filtered({ name = M.MARKER })) do
    if m ~= cell.marker and not storage.instances[m.unit_number] then m.destroy() end
  end

  local bp_entities = blueprint.get_blueprint_entities() or {}
  if #bp_entities > 0 and #ghosts == 0 then
    player.print({ "bpd.import-nothing-built" })
  end

  -- The entities keep their placeholders on the designer; the list that names them is kept with the cell.
  local list = params.read(blueprint)
  if list then cell.parameters = (#list > 0) and list or nil end
end

-- Things on a designer surface that belong to the mod rather than to the design.
local function infrastructure(e)
  return e.name == M.MARKER or e.name == surf.RADAR or e.name == testing.LOADER_CHEST
    or e.name == testing.POWER or e.type == "character"
end

-- Clear a cell (everything but the mod's own things) and build a blueprint into it.
local function rebuild(player, design, tier, blueprint)
  local surface = surf.prepare_cell(design.tiers[tier], design, player.force)
  for _, e in pairs(surface.find_entities_filtered({})) do
    if e.valid and not infrastructure(e) then e.destroy() end
  end
  build_into(player, design, tier, blueprint)
end

-- A player changed the parametrisation of one of this design's blueprints in the game's blueprint window
-- (which also swaps things for placeholders in its entities) and brought it back to the mod. Take the edited
-- blueprint as the new content of its tier. `tags` are its marker's tags.
-- Returns nil (nothing to take: its parametrisation is as saved), "old" (it is of an older version, so taking
-- it would undo later edits; nothing done) or "adopted".
function M.adopt_parameters(player, design, tier, blueprint, tags)
  local cell = design.tiers[tier]
  local held = cell and params.read(blueprint)
  if not held then return nil end
  local ph = tags and tags.bpd_ph
  if not ph or ph == 0 then ph = params.digest({}) end
  if params.digest(held) == ph then return nil end
  if (tags and tags.bpd_version) ~= cell.version then return "old" end

  rebuild(player, design, tier, blueprint)
  cell.parameters = (#held > 0) and held or nil
  M.save(design, tier, player.force)
  return "adopted"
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

-- Strip volatile fields so two captures of the same layout compare equal. Markers are left out: the cell's
-- own is the origin, and nested copies' markers are kept apart from the contents (see tag_markers).
local function normalise(entities, marker_index)
  local list = {}
  local origin = entities[marker_index] and entities[marker_index].position or { x = 0, y = 0 }
  for _, e in pairs(entities) do
    if e.name ~= M.MARKER then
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

-- The marker lives at the surface origin, which can be far from the design itself; captured as is it would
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
  for _, e in pairs(entities) do
    if e.name ~= M.MARKER then grow(e.position.x, e.position.y) end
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

-- Tags for the marker of a copy of another design nested in a design (see instances.lua), in a blueprint of
-- the outer design. Placing that blueprint ignores them (the nested design is part of the outer one);
-- importing it as a new design restores the nested copy. `nested = false` gives the tags of a plain copy.
function M.copy_tags(inst, nested)
  local design = M.get(inst.design)
  if not design then return {} end
  local tags = M.marker_tags(design, inst.tier, inst.version, inst.origin)
  tags.bpd_k, tags.bpd_f = inst.t.k, inst.t.f
  if nested ~= false then tags.bpd_nested = true end
  return tags
end

-- Tag the markers in a blueprint captured from a designer cell, using the capture's index -> entity mapping:
-- nested copies' markers get copy_tags, the cell's own marker gets { bpd_own = true } for the caller to
-- replace, and stray markers get no tags (placing them does nothing). Without a mapping, the first marker
-- is taken as the cell's own. Tags survive testing.strip_blueprint's renumbering, so the caller finds the
-- markers again by their tags. Returns whether the cell's own marker is in the blueprint.
function M.tag_markers(stack, mapping, cell, nested)
  local own = false
  for i, e in pairs(stack.get_blueprint_entities() or {}) do
    if e.name == M.MARKER then
      local real = mapping and mapping[i]
      local inst = real and real.valid and storage.instances[real.unit_number]
      if inst then
        stack.set_blueprint_entity_tags(i, M.copy_tags(inst, nested))
      elseif not own and (real == nil or real == cell.marker) then
        own = true
        stack.set_blueprint_entity_tags(i, { bpd_own = true })
      else
        stack.set_blueprint_entity_tags(i, {})
      end
    end
  end
  return own
end

local function own_marker_index(entities)
  for i, e in pairs(entities) do
    if e.name == M.MARKER and e.tags and e.tags.bpd_own then return i end
  end
  return nil
end
M.own_marker_index = own_marker_index

-- Capture a design cell into a blueprint. Returns the scratch stack holding it (valid until next call).
function M.save(design, tier, force)
  force = forces.designer(force)   -- everything on the designer belongs to the team's designer force
  local cell = design.tiers[tier]
  local surface = surf.prepare_cell(cell, design, force)
  M.settle(design, tier)
  testing.release_pipes(surface)   -- a running test holds the test pipes' filters; blueprints need them
  local stack = M.scratch_blueprint()
  local mapping = stack.create_blueprint({
    surface = surface,
    force = force,
    area = surf.bounds(surface),
    always_include_tiles = true,
    include_entities = true,
    include_modules = true,
    include_station_names = true,
    include_trains = false,
    include_fuel = true,
  })
  if cell.running then testing.hold_pipes(surface) end
  if not stack.is_blueprint_setup() then
    return nil
  end
  M.tag_markers(stack, mapping, cell)
  testing.strip_blueprint(stack)   -- test loaders/chests/pipes become display panels, test power is dropped

  local entities = stack.get_blueprint_entities() or {}
  local marker_index = own_marker_index(entities)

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

  local origin = marker_index and contain_marker(stack, entities, marker_index)
  if marker_index then
    -- bpd_ph = 0 for now: write_parameters fills it in, as the last change made to the blueprint.
    stack.set_blueprint_entity_tags(marker_index, M.marker_tags(design, tier, cell.version, origin, 0))
  end
  stack.label = design.name .. " T" .. tier
  M.write_parameters(stack, cell)
  cell.export = stack.export_stack()
  return stack, changed
end

-- Write a cell's parametrisation into a blueprint just captured from it, after bringing the list up to date
-- with the placeholders the blueprint uses, and put its digest in the marker's bpd_ph tag (which must already
-- be there, as 0). This must be the last change made to the blueprint: changing its entities through the API
-- afterwards could make the game rebuild the list from scratch, without the names.
-- Returns the digest (nil if there is no list).
local warned = {}
-- `partial`: the blueprint holds only part of the cell (made by hand), so the cell's list is left as it is.
function M.write_parameters(stack, cell, partial)
  local text = params.decode(stack.export_stack())
  if not text then return nil end   -- unreadable: keep what we have
  local list = params.prune(params.complete(cell.parameters, params.used(text)), text)

  local function fail(why)
    log("blueprint-designer: could not save the blueprint parameters: " .. why)
    if not warned[why] then
      warned[why] = true
      game.print({ "bpd.params-write-failed", why })
    end
  end
  if #list > 0 then
    local ok, why = params.write(stack, list)
    if not ok then fail(why) return nil end
  end
  -- The list as the blueprint now holds it: the game's own rows with ours laid over them.
  local back = params.read(stack) or list
  if #list > 0 and not params.keeps_names(back, list) then
    fail("the game dropped names, variables or formulas: " .. serpent.line(back, { comment = false }))
  end
  if not partial then
    cell.parameters = (#back > 0) and back or nil
    cell.parameter_sets = cell.parameter_sets or {}
    cell.parameter_sets[cell.version] = cell.parameters
  end
  if #back == 0 then return nil end
  local ph = params.digest(back)
  local ok, why = params.write(stack, nil, function(t) return (t:gsub('"bpd_ph"%s*:%s*0([,}])', '"bpd_ph":' .. ph .. "%1", 1)) end)
  if not ok then fail(why) return nil end
  return ph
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
