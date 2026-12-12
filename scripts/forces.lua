-- Designer forces: every team designs on its own shadow force, so research can be unlocked for designing
-- without giving the real team anything.
--
-- For each real force F there is one designer force D = "bpd-designer-<F>":
--   * every entity on the designer surface belongs to D (cells, radars, markers, built and pasted things);
--   * a player of F is moved to D while they are on the designer, and back to F when they leave;
--   * D mirrors F's research, or has every technology researched when F's "unlock all research" toggle is
--     on (and the map setting allows it);
--   * D and F are mutual friends with cease fire, and D shares its chart, so nothing fights and F still sees
--     the designer; F's character bonuses (inventory size, reach, health...) are copied onto D, so the
--     player's character, which follows the player onto D, does not change while they design.
--
-- storage.designer_forces[real name] = designer name
-- storage.real_forces[designer name] = real name
-- storage.research_unlocked[real name] = true while that team's toggle is on
--
-- Nothing here depends on how cells are laid out on the designer surfaces.

local M = {}

M.PREFIX = "bpd-designer-"
M.SETTING = "bpd-allow-unlock-research"

-- Force values that are not technologies' business on D: copied from F so the character (which follows
-- the player onto D) keeps the same inventory, reach, health and so on. All are read/write on LuaForce.
local MODIFIERS = {
  "manual_mining_speed_modifier", "manual_crafting_speed_modifier",
  "worker_robots_speed_modifier", "worker_robots_battery_modifier", "worker_robots_storage_bonus",
  "character_trash_slot_count", "maximum_following_robot_count", "following_robots_lifetime_modifier",
  "character_running_speed_modifier", "character_build_distance_bonus", "character_item_drop_distance_bonus",
  "character_reach_distance_bonus", "character_resource_reach_distance_bonus",
  "character_item_pickup_distance_bonus", "character_loot_pickup_distance_bonus",
  "character_inventory_slots_bonus", "character_health_bonus", "character_logistic_requests",
  "vehicle_logistics",
}

function M.init()
  storage.designer_forces = storage.designer_forces or {}
  storage.real_forces = storage.real_forces or {}
  storage.research_unlocked = storage.research_unlocked or {}
end

function M.allowed()
  local s = settings.global[M.SETTING]
  return s == nil or s.value ~= false
end

function M.is_designer(force)
  return force ~= nil and storage.real_forces[force.name] ~= nil
end

-- The real force behind a force (itself for a real force). Falls back to "player" if it was deleted.
function M.real(force)
  local name = storage.real_forces[force.name]
  if not name then return force end
  local real = game.forces[name]
  if real and real.valid then return real end
  return game.forces["player"]
end

-- Is "unlock all research" in effect for this force's team?
function M.unlocked(force)
  return M.allowed() and storage.research_unlocked[M.real(force).name] == true
end

local function existing_designer(real)
  local name = storage.designer_forces[real.name]
  local d = name and game.forces[name]
  if d and d.valid then return d end
  return nil
end

local function copy_modifiers(real, d)
  for _, key in pairs(MODIFIERS) do
    local v = real[key]
    if d[key] ~= v then d[key] = v end
  end
end

-- Bring D's research in line with F (or with everything, when unlocked) and copy F's bonuses.
function M.sync(force)
  local real = M.real(force)
  local d = existing_designer(real)
  if not d then return end
  local all = M.unlocked(real)
  if all then
    -- Only when something is missing: it raises on_research_finished for what it researches.
    for _, tech in pairs(d.technologies) do
      if tech.enabled and not tech.researched then d.research_all_technologies() break end
    end
  else
    for name, tech in pairs(real.technologies) do
      local dt = d.technologies[name]
      if dt then
        if dt.level ~= tech.level then pcall(function() dt.level = tech.level end) end
        if dt.researched ~= tech.researched then dt.researched = tech.researched end
      end
    end
  end
  -- Recipes a script enabled (or disabled) on F; with everything unlocked only ever add.
  for name, recipe in pairs(real.recipes) do
    local dr = d.recipes[name]
    if dr and dr.enabled ~= recipe.enabled and (recipe.enabled or not all) then dr.enabled = recipe.enabled end
  end
  copy_modifiers(real, d)
end

-- The designer force for a force's team, created on first use. Returns the force itself if it already is a
-- designer force, or if the game is out of forces (64 max), in which case designing happens on F as before.
function M.designer(force)
  if M.is_designer(force) then return force end
  local d = existing_designer(force)
  if d then return d end

  local name = M.PREFIX .. force.name
  d = game.forces[name]
  if not d then
    local ok, created = pcall(game.create_force, name)
    if not ok or not created then return force end
    d = created
  end
  storage.designer_forces[force.name] = name
  storage.real_forces[name] = force.name

  d.set_friend(force, true)
  force.set_friend(d, true)
  d.set_cease_fire(force, true)
  force.set_cease_fire(d, true)
  d.share_chart = true
  M.sync(force)
  return d
end

---------------------------------------------------------------------------------------------------
-- Moving players

-- Hand-crafting runs on the character, which follows the player onto D: cancel every queued craft the
-- real force could not make (ingredients go back to the inventory). Returns the number of crafts cancelled.
local function cancel_foreign_crafts(player, real)
  local cancelled = 0
  for _ = 1, 100 do
    local queue = player.crafting_queue
    local hit
    if queue then
      for i = #queue, 1, -1 do
        local recipe = real.recipes[queue[i].recipe]
        if not (recipe and recipe.enabled) then hit = queue[i] break end
      end
    end
    if not hit then break end
    player.cancel_crafting({ index = hit.index, count = hit.count })
    cancelled = cancelled + hit.count
  end
  return cancelled
end

-- Move a player onto their team's designer force. Returns the real force's name (to hand back to
-- M.restore), or nil if nothing changed.
function M.join(player)
  local real = player.force
  if M.is_designer(real) then return storage.real_forces[real.name] end
  local d = M.designer(real)
  if d == real then return nil end
  M.sync(real)
  player.force = d
  return real.name
end

-- Move a player back to their real force.
function M.restore(player, real_name)
  local current = player.force
  local real = real_name and game.forces[real_name]
  if not (real and real.valid) then
    if not M.is_designer(current) then return end
    real = M.real(current)
  end
  if current == real then return end
  cancel_foreign_crafts(player, real)
  player.force = real
end

-- Anyone left on a designer force while not editing (crash, mod removed mid-edit, rejoin) goes home.
function M.restore_strays(is_editing)
  for _, player in pairs(game.players) do
    if player.valid and M.is_designer(player.force) and not is_editing(player) then
      M.restore(player, nil)
    end
  end
end

-- Turn the team's toggle on or off. Returns the new state.
function M.set_unlocked(force, on)
  local real = M.real(force)
  storage.research_unlocked[real.name] = on and true or nil
  M.designer(real)
  M.sync(real)
  return M.unlocked(real)
end

-- Everything on the designer surface that belongs to a real force moves to that force's designer force
-- (saves from before designer forces existed, or anything another mod put there).
function M.adopt(entity)
  local force = entity.force
  if not force or M.is_designer(force) then return end
  if force.name == "neutral" or force.name == "enemy" then return end
  local d = M.designer(force)
  if d ~= force then entity.force = d end
end

function M.adopt_surface(surface)
  if not surface then return end
  for _, e in pairs(surface.find_entities_filtered({})) do
    if e.valid then M.adopt(e) end
  end
end

---------------------------------------------------------------------------------------------------
-- Events

function M.on_research_changed(event)
  local force = event.research and event.research.force
  if not force or M.is_designer(force) then return end
  if existing_designer(force) then M.sync(force) end
end

function M.on_pre_player_crafted_item(event)
  local player = game.get_player(event.player_index)
  if not (player and M.is_designer(player.force)) then return end
  if cancel_foreign_crafts(player, M.real(player.force)) > 0 then
    player.print({ "bpd.craft-blocked" })
  end
end

function M.sync_all()
  for real_name in pairs(storage.designer_forces) do
    local real = game.forces[real_name]
    if real and real.valid then M.sync(real) end
  end
end

return M
