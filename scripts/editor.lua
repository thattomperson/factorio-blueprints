-- Entering and leaving the designer surface, and the "creative" build rules that apply there.
--
-- storage.editing[player_index] = { design_id, tier, real_force }
-- The player views the cell's own designer surface through remote view; their character stays where it was.
-- While editing, the player is on their team's designer force (see scripts/forces.lua); real_force is the
-- force they go back to.

local surf = require("scripts.surface")
local forces = require("scripts.forces")
local designs = require("scripts.designs")
local instances = require("scripts.instances")
local testing = require("scripts.testing")
local rates = require("scripts.rates")
local params = require("scripts.params")

local M = {}

function M.init()
  storage.editing = storage.editing or {}
  storage.transitioning = storage.transitioning or {}
  storage.param_edits = storage.param_edits or {}   -- [player_index] = { design_id, tier, inventory }
end

-- Set by the GUI module; called whenever a player enters or leaves the designer.
function M.on_change(player) end

-- Set by the GUI module; redraws the editing bar of a player who is on the designer.
function M.on_bar_change(player) end

-- Redraw the editing bar of everyone editing a design. The run state, saved version and tier list are
-- shared by every player on the design, so a change made by one of them must show up for all.
local function sync(design_id)
  for index, other in pairs(storage.editing) do
    if other.design_id == design_id then
      local p = game.get_player(index)
      if p and p.valid then M.on_bar_change(p) end
    end
  end
end

-- A copy nested in a design changed and the design was saved: refresh its editors' bars.
instances.on_outer_saved = function(design) sync(design.id) end

-- After saving a design: tell the player which designs it is nested in, if their copies are now behind.
local function tell_users(player, design, tier)
  local behind = {}
  for _, use in pairs(instances.used_in(design.id)) do
    for _, inst in pairs(instances.children(use.design.id, use.tier)) do
      if inst.design == design.id and inst.tier == tier and instances.is_outdated(inst) then
        behind[#behind + 1] = { "bpd.design-tier", use.design.name, use.tier }
        break
      end
    end
  end
  if #behind == 0 then return end
  local names = { "" }
  for i, n in ipairs(behind) do
    if i > 1 then names[#names + 1] = ", " end
    if #names > 18 then names[#names + 1] = "..." break end
    names[#names + 1] = n
  end
  player.print({ "bpd.nested-outdated", design.name, names })
end

function M.is_editing(player)
  return storage.editing[player.index] ~= nil
end

-- The cell whose designer surface the player is viewing in remote view (or nil).
local function viewed_cell(player)
  if player.controller_type ~= defines.controllers.remote then return nil end
  return surf.cell_of(player.surface)
end

-- Is the player in remote view on the surface of the cell they are editing?
local function on_designer(player)
  local ed = storage.editing[player.index]
  local cell = viewed_cell(player)
  return ed ~= nil and cell ~= nil and cell.design_id == ed.design_id and cell.tier == ed.tier
end

local function view(player, cell, position)
  storage.transitioning[player.index] = true
  player.set_controller({
    type = defines.controllers.remote,
    surface = surf.surface_of(cell),
    position = position or surf.ORIGIN,
  })
  storage.transitioning[player.index] = nil
end

-- Stop a cell's test run once nobody is editing it any more.
local function release(design_id, tier)
  for _, other in pairs(storage.editing) do
    if other.design_id == design_id and other.tier == tier then return end
  end
  local design = designs.get(design_id)
  if design and design.tiers[tier] and design.tiers[tier].running then
    testing.set_running(design, tier, false)
    rates.on_running(design, tier, false)
  end
end

function M.enter(player, design, tier)
  tier = tier or 1
  local current = storage.editing[player.index]
  if current then
    M.end_parameters(player)
    -- Switching cells while already on the designer: save the current one, stay in remote view.
    local cur_design = designs.get(current.design_id)
    if cur_design then designs.save(cur_design, current.tier, player.force) end
    storage.editing[player.index] = nil
    release(current.design_id, current.tier)
  end
  local real_force = current and current.real_force
  if not current then real_force = forces.join(player) end
  local cell = designs.ensure_tier(design, tier, player.force)

  if not current then player.clear_cursor() end
  view(player, cell)

  storage.editing[player.index] = { design_id = design.id, tier = tier, real_force = real_force }
  if not on_designer(player) then
    storage.editing[player.index] = nil
    forces.restore(player, real_force)
    player.print({ "bpd.enter-failed" })
    return false
  end
  M.on_change(player)
  if current then sync(current.design_id) end
  return true
end

-- opts.save: capture the cell into the design. The blueprint stays in the mod (take it from the Designs window).
-- opts.exit: leave remote view (false when the player already left on their own).
function M.leave(player, opts)
  local ed = storage.editing[player.index]
  if not ed then return end
  M.end_parameters(player)   -- before the save, so a changed parametrisation is in it
  storage.editing[player.index] = nil

  local design = designs.get(ed.design_id)
  local saved, changed
  if design and opts.save then
    saved, changed = designs.save(design, ed.tier, player.force)
  end
  release(ed.design_id, ed.tier)

  if opts.exit ~= false and player.controller_type == defines.controllers.remote then
    storage.transitioning[player.index] = true
    player.exit_remote_view()
    storage.transitioning[player.index] = nil
  end
  forces.restore(player, ed.real_force)

  if design and saved then
    player.print({ changed and "bpd.saved" or "bpd.saved-unchanged", design.name, ed.tier, design.tiers[ed.tier].version })
    if changed then tell_users(player, design, ed.tier) end
  elseif design and opts.save and not saved then
    player.print({ "bpd.saved-empty", design.name })
  end
  M.on_change(player)
  if saved then sync(ed.design_id) end
end

-- Add a tier copied from the one being edited, and move to it.
function M.new_tier(player)
  local ed = storage.editing[player.index]
  local design = ed and designs.get(ed.design_id)
  if not design then return end
  designs.save(design, ed.tier, player.force)
  local tier = designs.new_tier(design, ed.tier, player.force)
  M.enter(player, design, tier)
  sync(design.id)
  player.print({ "bpd.tier-created", design.name, tier, ed.tier })
end

-- Delete the tier being edited (no save). Later tiers move down one; copies placed from the deleted tier
-- are unlinked. Everyone editing this design is moved to the tier now at their old cell's number.
function M.delete_tier(player)
  local ed = storage.editing[player.index]
  local design = ed and designs.get(ed.design_id)
  if not design then return end
  local tier = ed.tier
  if not designs.delete_tier(design, tier, player.force) then
    player.print({ "bpd.tier-delete-last" })
    return
  end
  local unlinked = instances.on_tier_deleted(design.id, tier)

  for index, other in pairs(storage.editing) do
    if other.design_id == design.id then
      if other.tier == tier then
        other.tier = math.max(1, tier - 1)
      elseif other.tier > tier then
        other.tier = other.tier - 1
      end
      local p = game.get_player(index)
      if p and p.valid then
        -- Players on a surviving tier are already on its surface; the deleted tier's viewers move over.
        if not on_designer(p) then view(p, design.tiers[other.tier]) end
        M.on_change(p)
      end
    end
  end
  player.print({ "bpd.tier-deleted", design.name, tier, unlinked })
end

-- Switch the test run of the cell being edited on or off.
function M.toggle_test(player)
  local ed = storage.editing[player.index]
  local design = ed and designs.get(ed.design_id)
  local cell = design and design.tiers[ed.tier]
  if not cell then return end
  designs.settle(design, ed.tier)
  testing.set_running(design, ed.tier, not cell.running)
  rates.on_running(design, ed.tier, cell.running == true)
  sync(design.id)
end

-- Empty the cell being edited of test items.
function M.clear_test_items(player)
  local ed = storage.editing[player.index]
  local design = ed and designs.get(ed.design_id)
  if not (design and design.tiers[ed.tier]) then return end
  testing.clear_items(design, ed.tier)
  rates.reset(design, ed.tier)   -- the rates start again from the cleared state
end

-- Save without leaving.
function M.save_in_place(player)
  local ed = storage.editing[player.index]
  if not ed then return end
  M.check_parameters(player)
  local design = designs.get(ed.design_id)
  if not design then return end
  local saved, changed = designs.save(design, ed.tier, player.force)
  if saved then
    player.print({ changed and "bpd.saved" or "bpd.saved-unchanged", design.name, ed.tier, design.tiers[ed.tier].version })
    if changed then tell_users(player, design, ed.tier) end
    sync(design.id)
  end
end

-- Blueprint parameters: save the tier and open its blueprint in the game's own blueprint window, where the
-- player sets up the parametrisation (names, which things and numbers are parameters, ingredient-of,
-- formulas). When that window closes, the edited blueprint becomes the tier (designs.adopt_parameters).
function M.open_parameters(player)
  local ed = storage.editing[player.index]
  local design = ed and designs.get(ed.design_id)
  if not design then return end
  M.end_parameters(player)
  local saved = designs.save(design, ed.tier, player.force)
  local cell = design.tiers[ed.tier]
  if not (saved and cell.export) then
    player.print({ "bpd.saved-empty", design.name })
    return
  end
  sync(design.id)
  local edit = storage.param_edits[player.index]
  if not (edit and edit.inventory and edit.inventory.valid) then
    edit = { inventory = game.create_inventory(1) }
  end
  edit.design_id, edit.tier, edit.taken = design.id, ed.tier, nil
  storage.param_edits[player.index] = edit
  local stack = edit.inventory[1]
  stack.clear()
  if stack.import_stack(cell.export) ~= 0 then
    stack.clear()
    return
  end
  player.opened = stack
end

-- Take the parametrisation from the blueprint opened by open_parameters, if the player changed it. Runs when
-- any of their windows closes (the parametrisation window is a window of its own, opened over the blueprint's)
-- and before their tier is saved. The blueprint is kept until the next open_parameters or leaving the designer,
-- so it is never emptied while the game's windows still show it.
function M.check_parameters(player)
  local edit = storage.param_edits[player.index]
  if not (edit and edit.design_id and edit.inventory and edit.inventory.valid) then return end
  local stack = edit.inventory[1]
  local design = designs.get(edit.design_id)
  if not (design and design.tiers[edit.tier] and stack.valid_for_read and stack.is_blueprint_setup()) then return end
  local held = params.read(stack)
  local digest = held and params.digest(held)
  if not digest or digest == edit.taken then return end
  local _, _, _, tags = designs.identify(stack)
  local adopted = designs.adopt_parameters(player, design, edit.tier, stack, tags)
  edit.taken = digest
  if adopted then
    player.print({ "bpd.params-" .. adopted, design.name, edit.tier })
    sync(design.id)
  end
end

function M.on_parameters_closed(event)
  local player = game.get_player(event.player_index)
  if player then M.check_parameters(player) end
end

function M.end_parameters(player)
  M.check_parameters(player)
  local edit = storage.param_edits[player.index]
  if edit then
    edit.design_id, edit.tier, edit.taken = nil, nil, nil
    if edit.inventory and edit.inventory.valid then edit.inventory[1].clear() end
  end
end

-- The player left the designer by themselves (Escape, switched surface, map view...): auto-save.
-- Switching (in remote view) to another cell's surface saves the old cell and edits that one instead.
function M.check_left(player)
  if storage.transitioning[player.index] then return end
  local ed = storage.editing[player.index]
  if not ed or on_designer(player) then return end
  M.end_parameters(player)
  local cell = viewed_cell(player)
  local design = cell and designs.get(cell.design_id)
  if design and design.tiers[cell.tier] == cell then
    local old = designs.get(ed.design_id)
    if old and old.tiers[ed.tier] then designs.save(old, ed.tier, player.force) end
    storage.editing[player.index] = { design_id = design.id, tier = cell.tier }
    M.on_change(player)
    sync(ed.design_id)
    return
  end
  M.leave(player, { save = true, exit = false })
end

---------------------------------------------------------------------------------------------------
-- Creative rules on the designer surface

local function is_designer(entity)
  return entity and entity.valid and surf.is_designer(entity.surface)
end

local function reject(entity, player_index)
  local player = player_index and game.get_player(player_index)
  if player then
    player.create_local_flying_text({ text = { "bpd.outside-cell" }, position = entity.position, surface = entity.surface })
  end
  entity.destroy()
end

function M.on_built(event)
  local entity = event.entity
  if not is_designer(entity) then return end
  if not surf.cell_of(entity.surface) then   -- a leftover surface no cell owns any more
    reject(entity, event.player_index)
    return
  end
  forces.adopt(entity)
  if entity.type == "entity-ghost" or entity.type == "tile-ghost" then
    entity = designs.instant_revive(entity, event.tags, event.player_index)
  elseif entity.name ~= designs.MARKER then
    entity.disabled_by_script = not testing.is_running(entity.surface)
  end
  if entity and entity.valid and entity.name == testing.LOADER and not testing.sync_loader(entity) then
    local player = event.player_index and game.get_player(event.player_index)
    if player then
      player.create_local_flying_text({ text = { "bpd.test-loader-blocked" }, position = entity.position, surface = entity.surface })
    end
  end
end

-- A test loader was turned around or re-configured: move or refill its chest at once.
function M.on_loader_changed(event)
  local entity = event.entity or event.destination
  if entity and entity.valid and entity.name == testing.LOADER and is_designer(entity) then
    testing.sync_loader(entity)
  end
end

-- Toggle "unlock all research" for the player's team and refresh everyone of that team on the designer.
function M.toggle_research(player)
  if not (M.is_editing(player) and forces.allowed()) then return end
  local on = forces.set_unlocked(player.force, not forces.unlocked(player.force))
  local real = forces.real(player.force)
  for index, _ in pairs(storage.editing) do
    local p = game.get_player(index)
    if p and p.valid and forces.real(p.force) == real then
      p.print({ on and "bpd.research-unlocked" or "bpd.research-relocked", player.name })
      M.on_change(p)
    end
  end
end

-- Safety net for things the game builds or marks without raising an event we see (tile ghosts from a
-- blueprint paste, tile deconstruction): settle every cell someone is editing a few times a second.
-- Also keeps the part of the surface each editor is looking at generated and live (designs have no size limit).
function M.on_nth_tick()
  local done = {}
  for index, ed in pairs(storage.editing) do
    local player = game.get_player(index)
    if player and player.valid and on_designer(player) then surf.follow(player) end
    local key = ed.design_id .. ":" .. ed.tier
    local design = not done[key] and designs.get(ed.design_id)
    if design and design.tiers[ed.tier] then
      designs.settle(design, ed.tier)
      done[key] = true
    end
  end
end

function M.on_marked_for_deconstruction(event)
  local entity = event.entity
  if not is_designer(entity) then return end
  local cell = surf.cell_of(entity.surface)
  if (entity.name == designs.MARKER and not storage.instances[entity.unit_number])
    or entity.name == "bpd-editor-radar" or (cell and entity == cell.marker) then
    entity.cancel_deconstruction(entity.force)
    return
  end
  if entity.type == "deconstructible-tile-proxy" then
    designs.remove_tile_at(entity)
    return
  end
  entity.destroy()
end

function M.on_marked_for_upgrade(event)
  local entity = event.entity
  if not is_designer(entity) then return end
  local target, quality = event.target, event.quality
  local surface, force = entity.surface, entity.force
  local params = {
    name = target.name,
    quality = quality and quality.name,
    position = entity.position,
    direction = entity.direction,
    force = force,
    fast_replace = true,
    spill = false,
    raise_built = false,
    create_build_effect_smoke = false,
  }
  local new = surface.create_entity(params)
  if new and new.valid then
    new.disabled_by_script = not testing.is_running(new.surface)
  else
    entity.cancel_upgrade(force)
  end
end

return M
