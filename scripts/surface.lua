-- Designer surfaces: every (design, tier) cell has a surface of its own.
--
-- A cell's surface is named "bpd-cell-<n>" (n never reused) and shows "<design> - T<tier>" as its localised
-- name, which is what the game displays. The design origin is the surface origin: the marker sits at
-- (0.5, 0.5) and a design can grow in any direction without a size limit, because nothing else shares the
-- surface. Players can never stray into another design or tier while editing.
--
-- storage.cell_surfaces[surface index] = cell   (cell.design_id says which design it belongs to)
--
-- Before 0.2.9 all cells shared one surface, "bpd-designer", in a grid (row = design, column = tier, 256-tile
-- spacing, 224x224 design areas). M.migrate moves those cells onto their own surfaces.

local forces = require("scripts.forces")

local M = {}

M.PREFIX = "bpd-cell-"
M.LEGACY = "bpd-designer"
M.ORIGIN = { x = 0, y = 0 }

-- Radars keep the area around them live in remote view (their nearby scan reaches 6 chunks each way).
-- One sits at the origin; more are added on a grid wherever an editing player looks.
M.RADAR = "bpd-editor-radar"
M.RADAR_GRID = 384   -- 12 chunks, so neighbouring radars' 13-chunk squares overlap

local LAB_A, LAB_B = "lab-dark-1", "lab-dark-2"

-- Legacy grid geometry, only used to migrate old saves.
local LEGACY_CELL, LEGACY_HALF = 256, 112

function M.init()
  storage.cell_surfaces = storage.cell_surfaces or {}
  storage.next_cell_surface = storage.next_cell_surface or 1
end

function M.is_designer(surface)
  return surface ~= nil and surface.name:sub(1, #M.PREFIX) == M.PREFIX
end

-- The cell record whose surface this is (or nil).
function M.cell_of(surface)
  if not surface then return nil end
  return storage.cell_surfaces[surface.index]
end

-- The surface of a cell, or nil if it has none (yet) or it was deleted.
function M.surface_of(cell)
  local surface = cell and cell.surface_index and game.surfaces[cell.surface_index]
  if surface and surface.valid and storage.cell_surfaces[surface.index] == cell and M.is_designer(surface) then
    return surface
  end
  return nil
end

-- A surface was deleted (by us, or by someone else): forget it, since its index can be reused. A cell that
-- lost its surface this way gets a fresh, empty one the next time it is opened; its saved versions remain.
function M.on_surface_deleted(event)
  local cell = storage.cell_surfaces[event.surface_index]
  if not cell then return end
  storage.cell_surfaces[event.surface_index] = nil
  if cell.surface_index == event.surface_index then
    cell.surface_index, cell.radar, cell.marker = nil, nil, nil
  end
end

function M.display_name(design, tier)
  return { "bpd.surface-name", design.name, tier }
end

local function create_surface(cell, design)
  local name
  repeat
    name = M.PREFIX .. storage.next_cell_surface
    storage.next_cell_surface = storage.next_cell_surface + 1
  until not game.surfaces[name]

  local surface = game.create_surface(name, {
    default_enable_all_autoplace_controls = false,
    autoplace_controls = {},
    autoplace_settings = {
      entity = { treat_missing_as_default = false, settings = {} },
      tile = { treat_missing_as_default = false, settings = {} },
      decorative = { treat_missing_as_default = false, settings = {} },
    },
    cliff_settings = { richness = 0 },
    no_enemies_mode = true,
    peaceful_mode = true,
  })
  surface.generate_with_lab_tiles = true
  surface.always_day = true
  surface.show_clouds = false
  surface.localised_name = M.display_name(design, cell.tier)

  cell.design_id = design.id
  cell.surface_index = surface.index
  cell.radar, cell.marker = nil, nil
  storage.cell_surfaces[surface.index] = cell
  return surface
end

-- The cell's surface, creating it if needed. Returns surface, created.
function M.ensure_surface(cell, design)
  local surface = M.surface_of(cell)
  if surface then return surface, false end
  return create_surface(cell, design), true
end

-- Forget a cell's surface and delete it (the game removes it at the end of the tick).
function M.delete(cell)
  local surface = M.surface_of(cell)
  if cell.surface_index then storage.cell_surfaces[cell.surface_index] = nil end
  cell.surface_index, cell.radar, cell.marker = nil, nil, nil
  if surface then game.delete_surface(surface) end
end

-- Show the current design name and tier number on a cell's surface.
function M.refresh_name(cell, design)
  local surface = M.surface_of(cell)
  if surface then surface.localised_name = M.display_name(design, cell.tier) end
end

function M.lab_tile_at(position)
  local x, y = math.floor(position.x), math.floor(position.y)
  return ((x + y) % 2 == 0) and LAB_A or LAB_B
end

-- The box covering every generated chunk of a surface: nothing can have been built outside it.
function M.bounds(surface)
  local x1, y1, x2, y2
  for chunk in surface.get_chunks() do
    if not x1 then
      x1, y1, x2, y2 = chunk.x, chunk.y, chunk.x, chunk.y
    else
      if chunk.x < x1 then x1 = chunk.x elseif chunk.x > x2 then x2 = chunk.x end
      if chunk.y < y1 then y1 = chunk.y elseif chunk.y > y2 then y2 = chunk.y end
    end
  end
  if not x1 then
    return { left_top = { x = -32, y = -32 }, right_bottom = { x = 32, y = 32 } }
  end
  return {
    left_top = { x = x1 * 32, y = y1 * 32 },
    right_bottom = { x = (x2 + 1) * 32, y = (y2 + 1) * 32 },
  }
end

-- Make sure a radar covers `position` on a designer surface (radars sit on a fixed grid).
function M.ensure_radar(surface, force, position)
  local g = M.RADAR_GRID
  local p = { x = math.floor(position.x / g + 0.5) * g, y = math.floor(position.y / g + 0.5) * g }
  local radar = surface.find_entity(M.RADAR, p)
  if radar then return radar end
  local chunk = { x = math.floor(p.x / 32), y = math.floor(p.y / 32) }
  if not surface.is_chunk_generated(chunk) then
    surface.request_to_generate_chunks(p, 1)
    return nil   -- created on a later pass, once the chunk exists
  end
  radar = surface.create_entity({ name = M.RADAR, position = p, force = force })
  if radar then
    radar.destructible = false
    radar.minable_flag = false
    force.chart(surface, { left_top = { x = p.x - g / 2, y = p.y - g / 2 }, right_bottom = { x = p.x + g / 2, y = p.y + g / 2 } })
  end
  return radar
end

-- Keep the part of a designer surface a player is looking at generated, charted and live.
function M.follow(player)
  local surface = player.surface
  if not M.is_designer(surface) then return end
  surface.request_to_generate_chunks(player.position, 3)
  M.ensure_radar(surface, forces.designer(player.force), player.position)
end

-- Make sure the cell's surface exists with chunks around the origin, a radar and the marker.
-- `cell` is the storage record for (design, tier); fields are filled in here.
function M.prepare_cell(cell, design, force)
  force = forces.designer(force)
  local surface = M.ensure_surface(cell, design)
  surface.localised_name = M.display_name(design, cell.tier)

  surface.request_to_generate_chunks(M.ORIGIN, 4)
  surface.force_generate_chunk_requests()
  force.chart(surface, { left_top = { x = -128, y = -128 }, right_bottom = { x = 128, y = 128 } })

  if not (cell.radar and cell.radar.valid) then
    cell.radar = M.ensure_radar(surface, force, M.ORIGIN)
  end

  if not (cell.marker and cell.marker.valid) then
    -- 1x1 entities sit on tile centres, so the marker lives at origin + 0.5.
    local marker_pos = { x = M.ORIGIN.x + 0.5, y = M.ORIGIN.y + 0.5 }
    -- (A nested copy's marker could share the spot: skip tracked ones.)
    cell.marker = nil
    for _, m in pairs(surface.find_entities_filtered({ name = "bpd-marker", area = {
      { marker_pos.x - 0.1, marker_pos.y - 0.1 }, { marker_pos.x + 0.1, marker_pos.y + 0.1 } } })) do
      if not (storage.instances and storage.instances[m.unit_number]) then cell.marker = m break end
    end
    cell.marker = cell.marker
      or surface.create_entity({ name = "bpd-marker", position = marker_pos, force = force })
  end
  cell.marker.destructible = false
  cell.marker.minable_flag = false
  return surface
end

---------------------------------------------------------------------------------------------------
-- Migration from the shared "bpd-designer" grid (before 0.2.9)

local function legacy_area(design_id, tier)
  local cx, cy = (tier - 1) * LEGACY_CELL, (design_id - 1) * LEGACY_CELL
  return {
    left_top = { x = cx - LEGACY_HALF, y = cy - LEGACY_HALF },
    right_bottom = { x = cx + LEGACY_HALF, y = cy + LEGACY_HALF },
  }
end

local function drop_render(obj)
  if obj and obj.valid then obj.destroy() end
end

-- Move every cell of the old shared surface onto a surface of its own, then delete the old surface.
-- Contents are cloned so that the old cell centre lands on the new origin; stored versions, snapshots, tiles
-- and exports are all relative to the marker and stay as they are. Players editing are moved along.
function M.migrate()
  local legacy = game.surfaces[M.LEGACY]
  if not legacy then return end
  local force = game.forces.player

  local moved = {}   -- [legacy cell key] = cell, to move editors afterwards
  for id, design in pairs(storage.designs or {}) do
    for tier, cell in pairs(design.tiers) do
      if not M.surface_of(cell) then
        drop_render(cell.outline)
        drop_render(cell.label)
        cell.outline, cell.label = nil, nil
        local marker_force = (cell.marker and cell.marker.valid and cell.marker.force) or force
        local surface = create_surface(cell, design)
        local from = legacy_area(id, tier)
        surface.request_to_generate_chunks(M.ORIGIN, math.ceil(LEGACY_HALF / 32) + 1)
        surface.force_generate_chunk_requests()
        legacy.clone_area({
          source_area = from,
          destination_area = {
            left_top = { x = -LEGACY_HALF, y = -LEGACY_HALF },
            right_bottom = { x = LEGACY_HALF, y = LEGACY_HALF },
          },
          destination_surface = surface,
          clone_tiles = true,
          clone_entities = true,
          clone_decoratives = false,
          clear_destination_entities = true,
          expand_map = true,
          create_build_effect_smoke = false,
        })
        M.prepare_cell(cell, design, marker_force)   -- finds the cloned marker and radar
        moved[id .. ":" .. tier] = cell
      end
    end
  end

  for index, ed in pairs(storage.editing or {}) do
    local player = game.get_player(index)
    local cell = moved[ed.design_id .. ":" .. ed.tier]
    if player and player.valid and cell and player.surface.name == M.LEGACY then
      if storage.transitioning then storage.transitioning[index] = true end
      player.set_controller({ type = defines.controllers.remote, surface = M.surface_of(cell), position = M.ORIGIN })
      if storage.transitioning then storage.transitioning[index] = nil end
    end
  end

  game.delete_surface(legacy)
end

return M
