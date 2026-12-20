local BLUEPRINT_ICON = "__base__/graphics/icons/blueprint.png"
local EMPTY = "__core__/graphics/empty.png"

data:extend({
  -- Hotkey: edit the held blueprint, or save & leave the designer, or open the designs window.
  {
    type = "custom-input",
    name = "bpd-toggle",
    key_sequence = "CONTROL + ALT + B",
    consuming = "game-only",
    order = "a",
  },
  {
    type = "shortcut",
    name = "bpd-toggle",
    action = "lua",
    associated_control_input = "bpd-toggle",
    icon = "__base__/graphics/icons/shortcut-toolbar/mip/new-blueprint-x56.png",
    icon_size = 56,
    small_icon = "__base__/graphics/icons/shortcut-toolbar/mip/new-blueprint-x24.png",
    small_icon_size = 24,
    style = "blue",
    order = "b[blueprints]-z[blueprint-designer]",
  },

  -- The design marker. One lives at the centre of every design cell and is captured into
  -- every blueprint the mod saves, carrying tags {bpd_design, bpd_tier, bpd_version}.
  -- When a blueprint is placed in the world the marker identifies that placed copy (part 3).
  -- It has no sprite and no map colour, so it never shows up in the world or in blueprint previews.
  -- It must stay rotatable: Factorio refuses to rotate a blueprint that holds a "not-rotatable"
  -- entity. Its own direction is never read; copies take their rotation from the placement event.
  {
    type = "item",
    name = "bpd-marker",
    icon = BLUEPRINT_ICON,
    icon_size = 64,
    hidden = true,
    flags = { "only-in-cursor" },
    subgroup = "other",
    order = "z[bpd-marker]",
    place_result = "bpd-marker",
    stack_size = 1,
  },
  {
    type = "simple-entity-with-owner",
    name = "bpd-marker",
    icon = BLUEPRINT_ICON,
    icon_size = 64,
    flags = { "placeable-neutral", "player-creation", "not-upgradable", "not-on-map" },
    hidden = true,
    minable = { mining_time = 0.1 },
    max_health = 50,
    collision_box = { { -0.2, -0.2 }, { 0.2, 0.2 } },
    collision_mask = { layers = {} },
    selection_box = { { -0.5, -0.5 }, { 0.5, 0.5 } },
    selection_priority = 1,   -- it sits inside the design, so the building it overlaps wins the hover
    picture = { filename = EMPTY, size = 1 },
    placeable_by = { item = "bpd-marker", count = 1 },
  },

  -- Invisible radar so the designer surface is live-visible in remote view.
  {
    type = "radar",
    name = "bpd-editor-radar",
    icon = BLUEPRINT_ICON,
    icon_size = 64,
    flags = { "not-on-map", "not-blueprintable", "not-deconstructable", "placeable-off-grid", "hide-alt-info" },
    hidden = true,
    max_health = 1,
    collision_box = { { -0.1, -0.1 }, { 0.1, 0.1 } },
    collision_mask = { layers = {} },
    selectable_in_game = false,
    energy_source = { type = "void" },
    energy_usage = "1W",
    energy_per_sector = "1J",
    energy_per_nearby_scan = "1J",
    max_distance_of_sector_revealed = 0,
    max_distance_of_nearby_sector_revealed = 6,
    connects_to_other_radars = false,
    pictures = { filename = EMPTY, size = 1, direction_count = 1 },
  },
})

-- GUI icons for moving placed copies between tiers (vanilla has no up arrow utility sprite).
data:extend({
  { type = "sprite", name = "bpd-arrow-up", filename = "__blueprint-designer__/graphics/arrow-up.png", size = 32, flags = { "gui-icon" } },
  { type = "sprite", name = "bpd-arrow-down", filename = "__blueprint-designer__/graphics/arrow-down.png", size = 32, flags = { "gui-icon" } },
})

-- Test fixtures: sources, sinks and power for trying a design out with real items on the designer.
-- They are the mod's own prototypes, so a loader or chest that is part of a design is never mistaken for one.
-- Saved blueprints never contain them: each test loader, test chest or test pipe becomes a display panel saying
-- what it fed in or took out (scripts/testing.lua), and test power is dropped.
local TINT = { 1, 0.6, 1, 1 }

local function test_item(name, icon, order)
  return {
    type = "item",
    name = name,
    icons = { { icon = icon, icon_size = 64, tint = TINT } },
    hidden = true,
    subgroup = "other",
    order = "z[bpd-test]-" .. order,
    place_result = name,
    stack_size = 50,
  }
end

-- Test loader: a 1x1 loader with one filter per lane. The mod keeps a hidden chest behind it that the script
-- keeps stocked with whatever its lane filters name (output = source) or empties of whatever it takes in
-- (input = sink), counting what goes through for the test rates.
local fastest = 0
for _, belt in pairs(data.raw["transport-belt"]) do
  if belt.speed and belt.speed > fastest then fastest = belt.speed end
end
local loader = table.deepcopy(data.raw["loader-1x1"]["loader-1x1"])
loader.name = "bpd-test-loader"
loader.icon = nil
loader.icons = { { icon = "__base__/graphics/icons/loader.png", icon_size = 64, tint = TINT } }
loader.flags = { "placeable-neutral", "player-creation", "not-upgradable", "not-on-map" }
loader.hidden = true
loader.minable = { mining_time = 0.1 }
loader.placeable_by = { item = "bpd-test-loader", count = 1 }
loader.filter_count = 2
loader.per_lane_filters = true
loader.speed = fastest > 0 and fastest or loader.speed
loader.fast_replaceable_group = nil
loader.next_upgrade = nil

-- A plain chest, not an infinity chest: an infinity chest refills itself inside the engine, so nothing could
-- count what the loader took. Big enough for a few metering intervals at the fastest belt speed.
local loader_chest = table.deepcopy(data.raw["container"]["iron-chest"])
loader_chest.name = "bpd-test-loader-chest"
loader_chest.inventory_size = 400
loader_chest.flags = { "placeable-neutral", "player-creation", "not-blueprintable", "not-deconstructable",
  "not-on-map", "not-upgradable" }
loader_chest.allow_copy_paste = false
loader_chest.hidden = true
loader_chest.minable = nil
loader_chest.placeable_by = nil
loader_chest.selectable_in_game = false
loader_chest.circuit_connector = nil
loader_chest.circuit_wire_max_distance = 0
loader_chest.fast_replaceable_group = nil
loader_chest.next_upgrade = nil

-- Test chest: an infinity chest anyone can configure, for designs fed or emptied by inserters.
local chest = table.deepcopy(data.raw["infinity-container"]["infinity-chest"])
chest.name = "bpd-test-chest"
chest.icon = nil
chest.icons = { { icon = "__base__/graphics/icons/infinity-chest.png", icon_size = 64, tint = TINT } }
chest.flags = { "placeable-neutral", "player-creation", "not-upgradable", "not-on-map" }
chest.hidden = true
chest.minable = { mining_time = 0.1 }
chest.placeable_by = { item = "bpd-test-chest", count = 1 }
chest.gui_mode = "all"
chest.fast_replaceable_group = nil
chest.next_upgrade = nil

-- Test power: an electric energy interface. Connect it to the design's poles.
local power = table.deepcopy(data.raw["electric-energy-interface"]["electric-energy-interface"])
power.name = "bpd-test-power"
power.flags = { "placeable-neutral", "player-creation", "not-upgradable", "not-on-map" }
power.hidden = true
power.minable = { mining_time = 0.1 }
power.placeable_by = { item = "bpd-test-power", count = 1 }
power.gui_mode = "none"
power.fast_replaceable_group = nil
power.next_upgrade = nil

-- Test pipe: an infinity pipe anyone can configure, a source or sink of one fluid for the design's pipes.
local pipe = table.deepcopy(data.raw["infinity-pipe"]["infinity-pipe"])
pipe.name = "bpd-test-pipe"
pipe.icon = nil
pipe.icons = { { icon = "__base__/graphics/icons/pipe.png", icon_size = 64, tint = TINT } }
pipe.flags = { "placeable-neutral", "player-creation", "not-upgradable", "not-on-map" }
pipe.hidden = true
pipe.minable = { mining_time = 0.1 }
pipe.placeable_by = { item = "bpd-test-pipe", count = 1 }
pipe.gui_mode = "all"
pipe.fast_replaceable_group = nil
pipe.next_upgrade = nil

data:extend({
  loader, loader_chest, chest, pipe, power,
  test_item("bpd-test-loader", "__base__/graphics/icons/loader.png", "a"),
  test_item("bpd-test-chest", "__base__/graphics/icons/infinity-chest.png", "b"),
  test_item("bpd-test-pipe", "__base__/graphics/icons/pipe.png", "c"),
  test_item("bpd-test-power", "__base__/graphics/icons/accumulator.png", "d"),
})
