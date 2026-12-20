-- Placed copies of designs, tracked through the design marker in each placed blueprint.
--
-- storage.instances[unit_number] = {
--   id, marker (LuaEntity), design, tier, version,
--   surface_index, position, force, t = { k, f },  -- transform from design space to world
--   origin = { x, y },  -- design origin's offset from the marker, in design space (absent = zero)
--   label (LuaRenderObject, alt-mode only)
--   trail = { { tier, version } ... }  -- earlier states whose construction work may be unfinished
--   params = { ids = { ["parameter-0"] = "iron-plate" ... }, numbers = { [60] = 120 ... } }
--            -- the values picked for the design's blueprint parameters when this copy was placed (params.lua)
-- }

local surf = require("scripts.surface")
local designs = require("scripts.designs")
local testing = require("scripts.testing")
local transform = require("scripts.transform")
local diff = require("scripts.diff")
local params = require("scripts.params")

local M = {}

local MARKER = designs.MARKER

function M.init()
  storage.instances = storage.instances or {}
  storage.pre_build = storage.pre_build or {}
  storage.param_scans = storage.param_scans or {}
end

local function label_text(inst)
  local design = designs.get(inst.design)
  return { "bpd.instance-label", design and design.name or "?", inst.tier, inst.version }
end

local function refresh_label(inst)
  if not (inst.marker and inst.marker.valid) then return end
  if inst.label and inst.label.valid then
    inst.label.text = label_text(inst)
    return
  end
  inst.label = rendering.draw_text({
    text = label_text(inst),
    surface = inst.marker.surface,
    target = { entity = inst.marker, offset = { 0, -0.9 } },
    color = { 0.6, 0.8, 1 },
    scale = 1.2,
    alignment = "center",
    only_in_alt_mode = true,
  })
end

function M.for_design(design_id)
  local list = {}
  for _, inst in pairs(storage.instances) do
    if inst.design == design_id then list[#list + 1] = inst end
  end
  table.sort(list, function(a, b) return a.id < b.id end)
  return list
end

function M.is_outdated(inst)
  local design = designs.get(inst.design)
  local cell = design and design.tiers[inst.tier]
  return cell ~= nil and inst.version < cell.version
end

---------------------------------------------------------------------------------------------------
-- Registration

function M.on_pre_build(event)
  storage.pre_build[event.player_index] = {
    tick = event.tick,
    t = transform.from_placement(event.direction, event.flip_horizontal or event.mirror, event.flip_vertical),
  }
end

-- A marker ghost was placed outside the designer. Returns true if handled.
function M.on_marker_ghost(ghost, tags, player_index)
  tags = tags or ghost.tags or {}
  local design = tags.bpd_design and designs.get(tags.bpd_design)
  local tier = design and designs.resolve_tier(design, tags.bpd_tier or 1, tags.bpd_rev)
  if not (tier and design.tiers[tier]) then
    ghost.destroy()   -- a marker from another save, an unknown design, or a deleted tier: drop it
    return true
  end

  local placement = transform.IDENTITY
  local pending = player_index and storage.pre_build[player_index]
  if pending and pending.tick == game.tick then placement = pending.t end
  local source = { k = tags.bpd_k or 0, f = tags.bpd_f or false }   -- set when copied from a placed copy
  local t = transform.compose(placement, source)

  local _, marker = ghost.silent_revive({ raise_revive = false })
  if not (marker and marker.valid) then return true end

  local inst = {
    id = marker.unit_number,
    marker = marker,
    design = design.id,
    tier = tier,
    version = tags.bpd_version or 1,
    surface_index = marker.surface.index,
    position = marker.position,
    force = marker.force.name,
    t = t,
  }
  local origin = designs.tag_origin(tags)
  if origin.x ~= 0 or origin.y ~= 0 then inst.origin = origin end
  storage.instances[inst.id] = inst
  script.register_on_object_destroyed(marker)
  refresh_label(inst)
  -- The rest of the placement is built in the same tick, after the marker: read its parameter values then.
  local snap = design.tiers[tier].snapshots and design.tiers[tier].snapshots[inst.version]
  for _, e in pairs(snap or {}) do
    if params.uses_placeholder(e) then
      storage.param_scans[inst.id] = game.tick + 1
      break
    end
  end
  return true
end

function M.on_object_destroyed(event)
  local inst = event.useful_id and storage.instances[event.useful_id]
  if inst then
    if inst.label and inst.label.valid then inst.label.destroy() end
    storage.instances[event.useful_id] = nil
  end
end

local function context(inst, player)
  local surface = game.surfaces[inst.surface_index]
  if not (surface and inst.marker and inst.marker.valid) then return nil end
  return {
    surface = surface,
    force = inst.force,
    origin = M.origin(inst),
    t = inst.t,
    player = player,
    scratch = storage.scratch[1],
    resolve = function(e) return params.resolve(e, inst.params) end,
  }
end

-- Work out the parameter values a copy was placed with: capture its area into a blueprint and compare each
-- entity with the snapshot it was placed from.
local function scan_params(inst)
  local design = designs.get(inst.design)
  local cell = design and design.tiers[inst.tier]
  local snap = cell and cell.snapshots and cell.snapshots[inst.version]
  local ctx = snap and context(inst)
  if not ctx then return end
  local area = diff.footprint(ctx, snap)
  if not area then return end
  local m = inst.marker.position   -- the capture needs the marker too
  area.left_top = { x = math.min(area.left_top.x, m.x - 0.5), y = math.min(area.left_top.y, m.y - 0.5) }
  area.right_bottom = { x = math.max(area.right_bottom.x, m.x + 0.5), y = math.max(area.right_bottom.y, m.y + 0.5) }
  local stack = ctx.scratch
  stack.clear()
  stack.set_stack({ name = "blueprint", count = 1 })
  stack.create_blueprint({ surface = ctx.surface, force = ctx.force, area = area, include_modules = true,
    include_station_names = true, include_trains = false, include_fuel = true })
  local captured = stack.is_blueprint_setup() and stack.get_blueprint_entities() or {}
  stack.clear()
  -- Blueprint positions are relative to the blueprint; the copy's marker ties them to the world.
  local anchor
  for _, e in pairs(captured) do
    if e.name == MARKER and math.abs(e.position.x % 1 - inst.marker.position.x % 1) < 0.01 then
      anchor = anchor or e
      if e.tags and e.tags.bpd_design == inst.design then anchor = e break end
    end
  end
  if not anchor then return end
  local dx, dy = inst.marker.position.x - anchor.position.x, inst.marker.position.y - anchor.position.y
  local at = {}
  for _, e in pairs(captured) do
    at[e.name .. "@" .. string.format("%.1f,%.1f", e.position.x + dx, e.position.y + dy)] = e
  end
  local found = inst.params or { ids = {}, numbers = {} }
  local list = cell.parameter_sets and cell.parameter_sets[inst.version] or cell.parameters
  for _, s in pairs(snap) do
    local w = transform.world(inst.t, ctx.origin, s.position)
    local real = at[s.name .. "@" .. string.format("%.1f,%.1f", w.x, w.y)]
    if real then params.learn(s, real, list, found) end
  end
  inst.params = found
end

function M.on_tick(event)
  if not next(storage.param_scans) then return end
  for id, tick in pairs(storage.param_scans) do
    if event.tick >= tick then
      storage.param_scans[id] = nil
      local inst = storage.instances[id]
      if inst then scan_params(inst) end
    end
  end
end

-- When a player copies/blueprints a placed copy (or a designer cell), tag the marker so the new
-- blueprint is recognised too.
function M.on_player_setup_blueprint(event)
  local bp = event.stack or event.record
  if not bp then return end
  local ok, mapping = pcall(function() return event.mapping.get() end)
  if not ok or not mapping then return end
  local designer_cell
  for index, entity in pairs(mapping) do
    if entity.valid and entity.name == MARKER then
      if surf.is_designer(entity.surface) then
        local cell = surf.cell_of(entity.surface)
        local design = cell and designs.get(cell.design_id)
        local tier = cell and cell.tier
        if design and design.tiers[tier] == cell then
          local origin = designs.contain_marker(bp, bp.get_blueprint_entities() or {}, index)
          bp.set_blueprint_entity_tags(index, designs.marker_tags(design, tier, cell.version, origin))
          designer_cell = { design = design, tier = tier, cell = cell, index = index, origin = origin }
        end
      else
        local inst = storage.instances[entity.unit_number]
        local design = inst and designs.get(inst.design)
        if design then
          local tags = designs.marker_tags(design, inst.tier, inst.version, inst.origin)
          tags.bpd_k, tags.bpd_f = inst.t.k, inst.t.f
          bp.set_blueprint_entity_tags(index, tags)
        end
      end
    end
  end
  -- A blueprint made by hand on the designer gets the same display panels as a saved one. Pasted back on the
  -- designer, the panels turn into the test fixtures again.
  for _, entity in pairs(mapping) do
    if entity.valid then
      if surf.is_designer(entity.surface) then testing.strip_blueprint(bp) end
      break
    end
  end
  -- ...and the tier's parametrisation, when the player blueprinted the whole marker along with it.
  local d = designer_cell
  if d and d.cell.parameters and bp.object_name == "LuaItemStack" then
    local text = params.decode(bp.export_stack())
    local list = text and params.complete(d.cell.parameters, params.used(text))
    if list and #list > 0 and params.write(bp, list) then
      local ph = params.digest(params.read(bp) or list)
      bp.set_blueprint_entity_tags(d.index, designs.marker_tags(d.design, d.tier, d.cell.version, d.origin, ph))
    end
  end
end

-- Stop tracking a copy. Its buildings stay; its marker is removed so nothing points at the old tier.
function M.unlink(inst)
  if inst.label and inst.label.valid then inst.label.destroy() end
  storage.instances[inst.id] = nil
  if inst.marker and inst.marker.valid then inst.marker.destroy() end
end

function M.count_on_tier(design_id, tier)
  local n = 0
  for _, inst in pairs(storage.instances) do
    if inst.design == design_id and inst.tier == tier then n = n + 1 end
  end
  return n
end

-- A tier of a design was deleted: unlink copies on it and renumber copies on later tiers.
-- Returns how many copies were unlinked.
function M.on_tier_deleted(design_id, tier)
  local unlinked = 0
  for _, inst in pairs(M.for_design(design_id)) do
    if inst.tier == tier then
      M.unlink(inst)
      unlinked = unlinked + 1
    else
      if inst.tier > tier then
        inst.tier = inst.tier - 1
        refresh_label(inst)
      end
      local trail = {}
      for _, s in ipairs(inst.trail or {}) do
        if s.tier < tier then trail[#trail + 1] = s
        elseif s.tier > tier then trail[#trail + 1] = { tier = s.tier - 1, version = s.version } end
      end
      inst.trail = trail
    end
  end
  return unlinked
end

---------------------------------------------------------------------------------------------------
-- Updating

-- World position of a copy's design origin (the marker, unless it was moved inside the blueprint).
function M.origin(inst)
  return transform.world(inst.t, inst.marker.position, inst.origin or { x = 0, y = 0 })
end

-- Move a copy to (target_tier, latest version). mode = "safe" | "exact". Returns counts or nil, reason.
function M.apply(inst, player, target_tier, mode)
  local design = designs.get(inst.design)
  if not design then return nil, "bpd.err-no-design" end
  local to_cell = design.tiers[target_tier]
  if not (to_cell and to_cell.snapshot and to_cell.version > 0) then return nil, "bpd.err-tier-unsaved" end
  local ctx = context(inst, player)
  if not ctx then return nil, "bpd.err-gone" end

  local from_cell = design.tiers[inst.tier]
  local old = from_cell and from_cell.snapshots and from_cell.snapshots[inst.version]
  local old_tiles = from_cell and from_cell.tile_snapshots and from_cell.tile_snapshots[inst.version]

  -- Cancel whatever earlier changes left unfinished in this copy's area (old, new and earlier footprints),
  -- so it neither blocks nor fights the new requests.
  local prior, prior_tiles = {}, {}
  local ents, tiles = {}, {}
  local function add_all(dst, list) for _, e in pairs(list or {}) do dst[#dst + 1] = e end end
  for _, s in ipairs(inst.trail or {}) do
    local cell = design.tiers[s.tier]
    local snap = cell and cell.snapshots and cell.snapshots[s.version]
    local tl = cell and cell.tile_snapshots and cell.tile_snapshots[s.version]
    if snap then prior[#prior + 1] = snap add_all(ents, snap) end
    if tl then prior_tiles[#prior_tiles + 1] = tl add_all(tiles, tl) end
  end
  add_all(ents, old) add_all(ents, to_cell.snapshot)
  add_all(tiles, old_tiles) add_all(tiles, to_cell.tiles)
  local pending = diff.cancel_pending(ctx, diff.footprint(ctx, ents, tiles), { [MARKER] = true })
  if pending.count == 0 then prior, prior_tiles = {}, {} end

  local counts
  inst.params = inst.params or { ids = {}, numbers = {} }
  if mode == "exact" then
    counts = diff.force_match(ctx, to_cell.snapshot, { [MARKER] = true }, to_cell.tiles)
  else
    -- Without the old snapshot we can't know what to remove; only add/re-paste.
    local real = diff.effective(ctx, old or {}, prior, pending)
    local real_tiles = diff.effective_tiles(ctx, old_tiles, prior_tiles, pending)
    counts = diff.apply(ctx, diff.plan(real, to_cell.snapshot))
    diff.apply_tiles(ctx, diff.plan_tiles(real_tiles, to_cell.tiles), counts)
  end
  counts.cancelled = pending.count
  counts.unresolved = ctx.unresolved

  -- Remember the states this copy passed through while their work may still be unfinished.
  local trail = {}
  if pending.count > 0 then
    for _, s in ipairs(inst.trail or {}) do trail[#trail + 1] = s end
  end
  trail[#trail + 1] = { tier = inst.tier, version = inst.version }
  while #trail > 8 do table.remove(trail, 1) end
  inst.trail = trail
  inst.tier = target_tier
  inst.version = to_cell.version
  refresh_label(inst)
  return counts
end

function M.update(inst, player, mode) return M.apply(inst, player, inst.tier, mode) end

function M.upgrade(inst, player)
  return M.apply(inst, player, inst.tier + 1, "safe")
end

-- The reverse of upgrade: diff from this copy's current tier/version back to the previous tier's latest.
function M.downgrade(inst, player)
  if inst.tier <= 1 then return nil, "bpd.err-lowest-tier" end
  return M.apply(inst, player, inst.tier - 1, "safe")
end

return M
