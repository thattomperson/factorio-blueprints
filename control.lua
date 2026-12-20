local surf = require("scripts.surface")
local books = require("scripts.books")
local designs = require("scripts.designs")
local folders = require("scripts.folders")
local editor = require("scripts.editor")
local instances = require("scripts.instances")
local gui = require("scripts.gui")
local testing = require("scripts.testing")
local forces = require("scripts.forces")
local rates = require("scripts.rates")

local function init()
  forces.init()
  designs.init()
  folders.init()
  editor.init()
  instances.init()
  rates.init()
  surf.migrate()   -- saves from before 0.2.9 kept every cell on one shared surface
end

script.on_init(init)
script.on_configuration_changed(function()
  init()
  -- Saves from before designer forces (and cells just moved by surf.migrate): hand designer surfaces'
  -- contents to the designer forces, pick up technologies added by mods, and send home anyone stuck on a
  -- designer force.
  for _, surface in pairs(game.surfaces) do
    if surf.is_designer(surface) then forces.adopt_surface(surface) end
  end
  forces.sync_all()
  forces.restore_strays(editor.is_editing)
end)

-- Hotkey / shortcut:
--   on the designer  -> save & return
--   holding a blueprint -> edit it on the designer (importing it as a new design if it isn't one yet)
--   holding a book   -> import it (one design per book of blueprints) and show it in the Designs window
--   otherwise        -> toggle the Designs window
local function toggle(player)
  if editor.is_editing(player) then
    editor.leave(player, { save = true })
    return
  end

  local blueprint = designs.readable_blueprint(player)
  if blueprint then
    local id, tier, _, tags = designs.identify(blueprint)
    local design = id and designs.get(id)
    if design and design.tiers[tier] then
      local adopted = designs.adopt_parameters(player, design, tier, blueprint, tags)
      if adopted then player.print({ "bpd.params-" .. adopted, design.name, tier }) end
      editor.enter(player, design, tier)
    else
      design = designs.import(player, blueprint)
      player.print({ "bpd.imported", design.name })
      editor.enter(player, design, 1)
    end
    return
  end

  local book = books.readable_book(player)
  if book then
    gui.import_book(player, book)
    gui.open_window(player)
    return
  end

  if player.gui.screen.bpd_window then
    gui.close_window(player)
  else
    gui.open_window(player)
  end
end

script.on_event("bpd-toggle", function(event)
  toggle(game.get_player(event.player_index))
end)

script.on_event(defines.events.on_lua_shortcut, function(event)
  if event.prototype_name == "bpd-toggle" then
    toggle(game.get_player(event.player_index))
  end
end)

-- Auto-save when the player leaves the designer on their own.
script.on_event(defines.events.on_player_controller_changed, function(event)
  editor.check_left(game.get_player(event.player_index))
end)
script.on_event(defines.events.on_player_changed_surface, function(event)
  editor.check_left(game.get_player(event.player_index))
end)

local function on_built(event)
  local entity = event.entity
  if not (entity and entity.valid) then return end
  if surf.is_designer(entity.surface) then
    editor.on_built(event)
  elseif entity.type == "entity-ghost" and entity.ghost_name == designs.MARKER then
    instances.on_marker_ghost(entity, event.tags, event.player_index)
  elseif testing.is_fixture(entity.type == "entity-ghost" and entity.ghost_name or entity.name) then
    entity.destroy()   -- test fixtures only exist on the designer
  end
end
script.on_event(defines.events.on_built_entity, on_built)
script.on_event(defines.events.script_raised_built, on_built)
script.on_event(defines.events.on_pre_build, instances.on_pre_build)
script.on_event(defines.events.on_entity_cloned, instances.on_entity_cloned)   -- nested copies in a new tier
script.on_event(defines.events.on_object_destroyed, instances.on_object_destroyed)
script.on_event(defines.events.on_player_setup_blueprint, instances.on_player_setup_blueprint)
script.on_event(defines.events.on_player_configured_blueprint, editor.on_parameters_closed)
script.on_event(defines.events.on_marked_for_deconstruction, editor.on_marked_for_deconstruction)
script.on_event(defines.events.on_marked_for_upgrade, editor.on_marked_for_upgrade)
script.on_nth_tick(30, editor.on_nth_tick)

script.on_event(defines.events.on_gui_click, gui.on_click)
script.on_event(defines.events.on_gui_text_changed, gui.on_text_changed)
script.on_event(defines.events.on_gui_closed, function(event)
  editor.on_loader_changed(event)   -- the player may have changed a test loader's lane filters
  editor.on_parameters_closed(event)
  gui.on_closed(event)
end)
script.on_event({ defines.events.on_player_rotated_entity, defines.events.on_player_flipped_entity,
  defines.events.on_entity_settings_pasted }, editor.on_loader_changed)
script.on_event(defines.events.on_gui_checked_state_changed, gui.on_checked_state_changed)
script.on_event(defines.events.on_gui_selection_state_changed, gui.on_selection_state_changed)
script.on_event(defines.events.on_gui_selected_tab_changed, gui.on_selected_tab_changed)
script.on_event(defines.events.on_gui_location_changed, gui.on_location_changed)
script.on_event({ defines.events.on_player_display_resolution_changed, defines.events.on_player_display_scale_changed },
  gui.forget_locations)

script.on_event(defines.events.on_surface_deleted, function(event)
  surf.on_surface_deleted(event)
  rates.on_surface_deleted(event)
  instances.forget_surface(event.surface_index)
end)
script.on_event(defines.events.on_tick, function(event)
  rates.on_tick(event)
  instances.on_tick(event)
end)

script.on_event(defines.events.on_player_removed, function(event)
  storage.editing[event.player_index] = nil
end)

script.on_event({ defines.events.on_research_finished, defines.events.on_research_reversed }, forces.on_research_changed)
script.on_event(defines.events.on_pre_player_crafted_item, forces.on_pre_player_crafted_item)
script.on_event(defines.events.on_player_joined_game, function()
  forces.restore_strays(editor.is_editing)
end)
script.on_event(defines.events.on_runtime_mod_setting_changed, function(event)
  if event.setting ~= forces.SETTING then return end
  forces.sync_all()
  for index in pairs(storage.editing) do
    local p = game.get_player(index)
    if p and p.valid then editor.on_change(p) end
  end
end)
