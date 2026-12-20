-- Unit tests for scripts/params.lua. run.py provides `helpers` (zlib + base64 + JSON, done in Python).
package.path = arg[1].."/?.lua;"..package.path
serpent = { line = function(t) local function s(v) if type(v)=="table" then local k={} for a in pairs(v) do k[#k+1]=tostring(a) end table.sort(k) local o={} for _,a in ipairs(k) do o[#o+1]=a.."="..s(v[a]) end return "{"..table.concat(o,",").."}" end return tostring(v) end return s(t) end }
local params = require("scripts.params")
local function check(c,m) if not c then error("FAIL: "..m) end print("ok  "..m) end

-- A fake blueprint item stack holding an export string.
local function stack_of(json)
  local st = { object_name = "LuaItemStack" }
  st.data = "0" .. helpers.encode_string(json)
  st.export_stack = function() return st.data end
  st.import_stack = function(s) if not helpers.decode_string(s:sub(2)) then return 1 end st.data = s return 0 end
  st.is_blueprint_setup = function() return true end
  return st
end

local json = '{"blueprint":{"icons":[{"signal":{"name":"parameter-0"},"index":1}],"entities":[' ..
  '{"entity_number":1,"name":"assembling-machine-1","position":{"x":0.5,"y":0.5},"recipe":"parameter-0"},' ..
  '{"entity_number":2,"name":"inserter","position":{"x":2.5,"y":0.5},"filters":[{"index":1,"name":"parameter-2"}],"stack_size_override":60}' ..
  '],"item":"blueprint","version":562949958402048}}'
local st = stack_of(json)

check(#params.read(st) == 0, "a blueprint without a list reads as an empty list")
local used = params.used(params.decode(st.export_stack()))
check(used["parameter-0"] and used["parameter-2"] and not used["parameter-1"], "placeholders in use are found")

local kept = { { type = "id", id = "parameter-0", name = "Product" }, { type = "id", id = "parameter-1", name = "Gone" },
  { type = "number", number = "60", name = "Hand size" } }
local list = params.complete(kept, used)
check(#list == 3 and list[1].name == "Product" and list[2].type == "number" and list[3].id == "parameter-2",
  "complete keeps named entries, drops unused placeholders, adds missing ones")

check(params.write(st, list), "the list is written into the blueprint")
local back = params.read(st)
check(#back == 3 and back[1].name == "Product" and back[3].id == "parameter-2", "and reads back the same")
check(params.decode(st.export_stack()):find('"entities"', 1, true), "the rest of the blueprint is untouched")
check(params.digest(back) == params.digest(list) and params.digest(back) ~= params.digest({}), "digests tell lists apart")

local bad = stack_of("not json")
check(params.write(bad, list) == false and bad.export_stack() == "0" .. helpers.encode_string("not json"), "an unexpected blueprint is left alone")
check(params.read("EXPORT:{}") == nil, "an unreadable export reads as nil")

-- Placed copies
local snap = { name = "inserter", position = { x = 2, y = 0 }, filters = { { index = 1, name = "parameter-2" } }, stack_size_override = 60 }
local real = { name = "inserter", position = { x = 9, y = 9 }, filters = { { index = 1, name = "iron-plate" } }, stack_size_override = 3 }
local found = params.learn(snap, real, list, { ids = {}, numbers = {} })
check(found.ids["parameter-2"] == "iron-plate" and found.numbers[60] == 3, "a copy's values are learnt from what was built")
check(params.uses_placeholder(snap) and not params.uses_placeholder(real), "placeholder use is detected")
local e = params.resolve(snap, found)
check(e.filters[1].name == "iron-plate" and e.stack_size_override == 3 and e.position.x == 2 and snap.filters[1].name == "parameter-2",
  "resolving puts the copy's values into a copy of the snapshot entity")
local none, missing = params.resolve({ name = "assembling-machine-1", recipe = "parameter-0", position = { x = 0, y = 0 } }, found)
check(none == nil and missing == "parameter-0", "an unknown value is reported instead of building a placeholder")
-- The marker's bpd_ph tag is patched in the same JSON pass, after the list.
local tagged = stack_of('{"blueprint":{"entities":[{"entity_number":1,"name":"bpd-marker","position":{"x":0.5,"y":0.5},"tags":{"bpd_design":1,"bpd_ph":0}},' ..
  '{"entity_number":2,"name":"inserter","position":{"x":1.5,"y":0.5},"filters":[{"index":1,"name":"parameter-0"}]}],"item":"blueprint"}}')
check(params.write(tagged, list), "write the list")
check(params.write(tagged, nil, function(t) return (t:gsub('"bpd_ph"%s*:%s*0([,}])', '"bpd_ph":12345%1', 1)) end), "patch the tag")
local text = params.decode(tagged.export_stack())
check(text:find('"bpd_ph":12345', 1, true) and #params.read(tagged) == 3, "the tag is patched and the list kept")
check(params.keeps_names(params.read(tagged), list), "names are kept")
check(not params.keeps_names({ { type = "id", id = "parameter-0" } }, list), "a lost name is noticed")
-- The game keeps its own list in every blueprint: ours is merged into it, never added as a second one.
local gamebp = stack_of('{"blueprint":{"icons":[],"entities":[{"entity_number":1,"name":"programmable-speaker","position":{"x":0.5,"y":0.5},' ..
  '"parameters":{"playback_volume":1},"alert_parameters":{"show_alert":false}},{"entity_number":2,"name":"constant-combinator","position":{"x":1.5,"y":0.5},' ..
  '"control_behavior":{"sections":{"sections":[{"index":1,"filters":[{"index":1,"name":"copper-plate","count":48}]}]}}}],' ..
  '"parameters":[{"type":"id","id":"copper-plate","parameter":false},{"type":"number","number":"48","not-parametrised":true}],"item":"blueprint"}}')
local a, b = params.list_span(params.decode(gamebp.export_stack()))
check(a and params.decode(gamebp.export_stack()):sub(a, a + 13) == '[{"type":"id",', "the blueprint's own list is found, not a speaker's parameters")
local ours = { { type = "number", number = "48", name = "Amount" }, { type = "id", id = "copper-plate", name = "Plate", parameter = true } }
check(params.write(gamebp, ours), "our settings are written into the game's list")
local merged = params.read(gamebp)
local text2 = params.decode(gamebp.export_stack())
local _, count = text2:gsub('"parameters":%[', "")
check(count == 1, "there is still only one list")
check(#merged == 2 and merged[1].name == "Amount" and merged[1]["not-parametrised"] == nil and merged[2].name == "Plate" and merged[2].parameter == true,
  "with our names, ticks and order laid over the game's rows")
check(params.keeps_names(merged, ours), "and the names are kept")

-- A copy of a design with a real thing ticked as a parameter: its value is learnt and put back.
local list2 = { { type = "id", id = "copper-plate", parameter = true } }
local snap2 = { name = "inserter", position = { x = 0, y = 0 }, filters = { { index = 1, name = "copper-plate" } } }
local real2 = { name = "inserter", position = { x = 5, y = 5 }, filters = { { index = 1, name = "iron-plate" } } }
local found2 = params.learn(snap2, real2, list2, { ids = {}, numbers = {} })
check(found2.ids["copper-plate"] == "iron-plate", "a ticked thing's value is learnt from the copy")
check(params.resolve(snap2, found2).filters[1].name == "iron-plate", "and put back into updates")
-- The window's rows: every thing and number the entities use, in order, with saved set-up first.
local bpjson = '{"blueprint":{"entities":[' ..
  '{"entity_number":1,"name":"bpd-marker","position":{"x":0.5,"y":0.5},"tags":{"bpd_design":1}},' ..
  '{"entity_number":2,"name":"constant-combinator","position":{"x":1.5,"y":0.5},"direction":4,"control_behavior":{"sections":{"sections":[{"index":1,"filters":[' ..
    '{"index":1,"type":"item","name":"parameter-0","quality":"normal","comparator":"=","count":48},' ..
    '{"index":2,"type":"item","name":"parameter-1","quality":"normal","comparator":"=","count":1},' ..
    '{"index":3,"type":"item","name":"copper-plate","quality":"normal","comparator":"=","count":8000}]}]}}},' ..
  '{"entity_number":3,"name":"decider-combinator","position":{"x":3,"y":0.5},"control_behavior":{"decider_conditions":{"conditions":[' ..
    '{"first_signal":{"type":"virtual","name":"signal-A"},"constant":546,"comparator":">"}]}}},' ..
  '{"entity_number":4,"name":"arithmetic-combinator","position":{"x":5,"y":0.5},"control_behavior":{"arithmetic_conditions":' ..
    '{"first_signal":{"type":"virtual","name":"signal-each"},"second_constant":1,"operation":"*","output_signal":{"type":"virtual","name":"signal-each"}}}},' ..
  '{"entity_number":5,"name":"train-stop","position":{"x":7,"y":0.5},"station":"[item=parameter-0] [virtual-signal=down-arrow]","manual_trains_limit":4}],"item":"blueprint"}}'
local derived = params.derive(bpjson)
local order = {}
for _, r in ipairs(derived) do order[#order + 1] = r.type == "number" and r.number or r.id end
print("    rows: " .. table.concat(order, ", "))
check(#derived == 10, "every thing and number shows up once, the marker and positions do not")
check(table.concat(order, ",") == "parameter-0,48,parameter-1,1,copper-plate,8000,signal-A,546,down-arrow,4",
  "rows come in the order the game meets them; each/everything signals are left out; rich text names count")
local function row(key) for _, r in ipairs(derived) do if params.key(r) == key then return r end end end
check(row("parameter-0").parameter == true and row("copper-plate").parameter == false and row("signal-A").signal_type == "virtual",
  "placeholders start ticked, real things unticked")
check(row("#546")["not-parametrised"] == true and row("#8000") ~= nil, "numbers start as not parametrised")
local saved = { { type = "number", number = "546", name = "Threshold" }, { type = "id", id = "copper-plate", parameter = true, name = "Plate" } }
local rows = params.rows(derived, saved)
check(#rows == 10 and rows[1].name == "Threshold" and rows[2].name == "Plate" and rows[3].id == "parameter-0", "saved rows come first, in their order")
local to_save = params.to_save(rows)
check(#to_save == 2 and to_save[1].name == "Threshold" and to_save[2].parameter == true, "only rows with something set up are saved")
-- The game lists only rows with something set up (Thomas's vanilla blueprint: just the placeholder). A number
-- with a formula must survive the merge even though the game doesn't list it.
local game_only = { { type = "id", name = "Item To Request", id = "parameter-0" } }
local mine = { { type = "number", number = "48", variable = "n", dependent = true, formula = "n*2" },
  { type = "id", id = "parameter-0", name = "Item To Request" } }
local m = params.merge(game_only, mine)
check(#m == 2 and m[1].formula == "n*2" and m[1].variable == "n" and m[2].name == "Item To Request",
  "a number's formula is kept when the game's list doesn't have the number")
local pruned = params.prune({ { type = "number", number = "48", formula = "x" }, { type = "number", number = "777", formula = "y" },
  { type = "id", id = "parameter-1", name = "P1" } }, bpjson)
check(#pruned == 2 and pruned[1].number == "48" and pruned[2].id == "parameter-1", "rows for numbers the blueprint no longer uses are dropped")
print("params passed")
