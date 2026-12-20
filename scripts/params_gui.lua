-- The "Blueprint parametrisation" window for a design tier: the mod's own version of the game's window, since
-- the game's one can't be pointed at a design (see params.lua for the list it edits).
--
-- Rows are the tier's parameter list, top to bottom (the order they are evaluated in):
--   placeholder rows: Name, Value (the placeholder), Parameter (asked when placing), Independent / Ingredient of
--   an earlier placeholder row.
--   number rows: Name, Value (the number it replaces), Parameter, Variable, Formula.
-- Like the game's window, it lists every thing and number the tier's blueprint can parametrise (the game keeps
-- that list in each blueprint it captures), and ticking "Parameter" makes one a parameter.
-- The window edits a draft (storage.ui[i].param_draft); Save writes it to the tier and saves the tier, so it is in
-- every blueprint from then on.

local designs = require("scripts.designs")
local params = require("scripts.params")
local deepcopy = require("scripts.copy")

local M = {}

M.WINDOW = "bpd_params"

local function destroy(el) if el and el.valid then el.destroy() end end

local function draft_of(player)
  storage.ui = storage.ui or {}
  local u = storage.ui[player.index]
  return u and u.param_draft, u
end

local SPRITE_TYPES = { item = "item", fluid = "fluid", recipe = "recipe", virtual = "virtual-signal",
  entity = "entity", quality = "quality", ["space-location"] = "space-location", ["asteroid-chunk"] = "asteroid-chunk" }

-- The sprite path of an id row's thing, or nil.
local function sprite_of(p)
  local id = p.id
  if type(id) == "table" then
    local path = (SPRITE_TYPES[id.type or "item"] or "item") .. "/" .. tostring(id.name)
    return helpers.is_valid_sprite_path(path) and path or nil
  end
  if type(id) ~= "string" then return nil end
  for _, kind in ipairs({ "item", "fluid", "recipe", "virtual-signal", "entity" }) do
    local path = kind .. "/" .. id
    if helpers.is_valid_sprite_path(path) then return path end
  end
  return nil
end

local function row_label(p, i)
  if p.name and p.name ~= "" then return p.name end
  if p.type == "number" then return { "bpd.param-number-row", p.number or "?" } end
  return { "bpd.param-id-row", params.id_name(p) or "?", i }
end

-- The choices for an id row's "Independent / Ingredient of ..." drop-down: earlier id rows only, as the game does.
local function ingredient_choices(list, index)
  local items, ids = { { "bpd.param-independent" } }, { false }
  for j = 1, index - 1 do
    local q = list[j]
    if q.type == "id" and q.id then
      local sprite = sprite_of(q)
      items[#items + 1] = { "bpd.param-ingredient-of", sprite and ("[img=" .. sprite .. "]") or "", row_label(q, j) }
      ids[#ids + 1] = params.id_name(q)
    end
  end
  return items, ids
end

local function add_row(parent, list, i)
  local p = list[i]
  local box = parent.add({ type = "frame", style = "bordered_frame", direction = "horizontal" })
  box.style.horizontally_stretchable = true
  local frame = box.add({ type = "flow", direction = "horizontal" })
  frame.style.vertical_align = "center"
  frame.style.horizontal_spacing = 8

  frame.add({ type = "label", caption = { "bpd.param-name" } })
  local name = frame.add({ type = "textfield", text = p.name or "", tags = { bpd = "param_name", i = i } })
  name.style.width = 160

  frame.add({ type = "label", caption = { "bpd.param-value" } })
  if p.type == "number" then
    local v = frame.add({ type = "textfield", text = p.number or "", numeric = true, allow_decimal = true,
      allow_negative = true, tags = { bpd = "param_number", i = i }, tooltip = { "bpd.param-number-tooltip" } })
    v.style.width = 70
  else
    local sprite = sprite_of(p)
    frame.add({ type = "sprite-button", style = "slot_button", sprite = sprite,
      caption = not sprite and (params.id_name(p) or "?") or nil, tooltip = params.id_name(p) })
  end

  local asked
  if p.type == "number" then asked = not p["not-parametrised"] else asked = p.parameter ~= false end
  frame.add({ type = "checkbox", state = asked, caption = { "bpd.param-parameter" },
    tooltip = { "bpd.param-parameter-tooltip" }, tags = { bpd = "param_flag", i = i } })

  if p.type == "number" then
    frame.add({ type = "label", caption = { "bpd.param-variable" }, tooltip = { "bpd.param-variable-tooltip" } })
    local var = frame.add({ type = "textfield", text = p.variable or "", tags = { bpd = "param_variable", i = i } })
    var.style.width = 60
    frame.add({ type = "checkbox", state = p.dependent == true, caption = { "bpd.param-formula" },
      tooltip = { "bpd.param-formula-tooltip" }, tags = { bpd = "param_dependent", i = i } })
    local f = frame.add({ type = "textfield", text = p.formula or "", tags = { bpd = "param_formula", i = i } })
    f.style.width = 140
    f.enabled = p.dependent == true
  else
    local items, ids = ingredient_choices(list, i)
    local selected = 1
    for j, id in ipairs(ids) do if id and id == p["ingredient-of"] then selected = j end end
    local dd = frame.add({ type = "drop-down", items = items, selected_index = selected,
      tooltip = { "bpd.param-ingredient-tooltip" }, tags = { bpd = "param_ingredient", i = i } })
    dd.style.width = 220
  end

  local filler = frame.add({ type = "empty-widget" })
  filler.style.horizontally_stretchable = true
  local up = frame.add({ type = "sprite-button", style = "tool_button", sprite = "bpd-arrow-up",
    tooltip = { "bpd.param-up" }, tags = { bpd = "param_move", i = i, d = -1 } })
  up.enabled = i > 1
  local down = frame.add({ type = "sprite-button", style = "tool_button", sprite = "bpd-arrow-down",
    tooltip = { "bpd.param-down" }, tags = { bpd = "param_move", i = i, d = 1 } })
  down.enabled = i < #list
  if p.type == "number" then
    frame.add({ type = "sprite-button", style = "tool_button_red", sprite = "utility/trash",
      tooltip = { "bpd.param-remove" }, tags = { bpd = "param_remove", i = i } })
  end
end

-- (Re)draw the window from the player's draft.
function M.refresh(player)
  local draft = draft_of(player)
  local design = draft and designs.get(draft.design_id)
  if not (design and design.tiers[draft.tier]) then
    destroy(player.gui.screen[M.WINDOW])
    return
  end
  local old = player.gui.screen[M.WINDOW]
  local location = old and old.valid and old.location
  destroy(old)
  local frame = player.gui.screen.add({ type = "frame", name = M.WINDOW, direction = "vertical" })
  if location then frame.location = location else frame.auto_center = true end

  local bar = frame.add({ type = "flow", direction = "horizontal", style = "frame_header_flow" })
  bar.drag_target = frame
  bar.add({ type = "label", caption = { "bpd.param-title", design.name, draft.tier }, style = "frame_title",
    ignored_by_interaction = true })
  local drag = bar.add({ type = "empty-widget", style = "draggable_space_header", ignored_by_interaction = true })
  drag.style.horizontally_stretchable = true
  drag.style.height = 24
  bar.add({ type = "sprite-button", style = "frame_action_button", sprite = "utility/close",
    tooltip = { "bpd.close" }, tags = { bpd = "param_close" } })

  local inner = frame.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  local head = inner.add({ type = "frame", style = "subheader_frame", direction = "horizontal" })
  head.style.horizontally_stretchable = true
  head.add({ type = "label", caption = { "bpd.param-order" }, tooltip = { "bpd.param-order-tooltip" } })

  local list = draft.list
  local body = inner.add({ type = "flow", direction = "vertical" })
  body.style.padding = 8
  body.style.vertical_spacing = 8
  if #list == 0 then
    local l = body.add({ type = "label", caption = { "bpd.param-empty" } })
    l.style.single_line = false
    l.style.maximal_width = 700
  else
    local scroll = body.add({ type = "scroll-pane", style = "scroll_pane_in_shallow_frame", direction = "vertical" })
    scroll.style.maximal_height = 560
    scroll.style.minimal_width = 900
    for i = 1, #list do add_row(scroll, list, i) end
  end

  local add = body.add({ type = "flow", direction = "horizontal" })
  add.style.vertical_align = "center"
  add.style.horizontal_spacing = 8
  add.add({ type = "label", caption = { "bpd.param-add-number" }, tooltip = { "bpd.param-add-number-tooltip" } })
  local num = add.add({ type = "textfield", numeric = true, allow_decimal = true, allow_negative = true,
    text = draft.new_number or "", tooltip = { "bpd.param-add-number-tooltip" }, tags = { bpd = "param_new_number" } })
  num.style.width = 70
  add.add({ type = "sprite-button", style = "tool_button", sprite = "utility/add",
    tooltip = { "bpd.param-add-number-tooltip" }, tags = { bpd = "param_add_number" } })

  local buttons = frame.add({ type = "flow", direction = "horizontal", style = "dialog_buttons_horizontal_flow" })
  buttons.add({ type = "button", caption = { "bpd.cancel" }, style = "back_button", tags = { bpd = "param_close" } })
  local fill = buttons.add({ type = "empty-widget", style = "draggable_space" })
  fill.style.horizontally_stretchable = true
  fill.style.height = 32
  fill.drag_target = frame
  buttons.add({ type = "button", caption = { "bpd.param-save" }, style = "confirm_button",
    tooltip = { "bpd.param-save-tooltip" }, tags = { bpd = "param_save" } })
  player.opened = frame
end

-- Open the window for a design tier, with a fresh draft of its list.
function M.open(player, design, tier)
  local cell = design.tiers[tier]
  if not cell then return end
  local _, u = draft_of(player)
  if not u then
    storage.ui = storage.ui or {}
    storage.ui[player.index] = { search = "", refs = {} }
    u = storage.ui[player.index]
  end
  -- The game's rows for the tier's latest blueprint, with what was set up before laid over them.
  local list = params.merge(params.read(cell.export or "") or {}, cell.parameters or {})
  u.param_draft = { design_id = design.id, tier = tier, list = deepcopy(list) }
  M.refresh(player)
end

local function close(player)
  local _, u = draft_of(player)
  if u then u.param_draft = nil end
  destroy(player.gui.screen[M.WINDOW])
end

-- Save the draft into the tier.
local function save(player, draft)
  local design = designs.get(draft.design_id)
  local cell = design and design.tiers[draft.tier]
  if not cell then return close(player) end
  -- An ingredient-of may only name an earlier row, and only rows still in the list.
  local seen = {}
  for _, p in ipairs(draft.list) do
    if p["ingredient-of"] and not seen[p["ingredient-of"]] then p["ingredient-of"] = nil end
    if p.id then seen[params.id_name(p)] = true end
  end
  cell.parameters = (#draft.list > 0) and deepcopy(draft.list) or nil
  local saved = designs.save(design, draft.tier, player.force)
  close(player)
  if not saved then
    player.print({ "bpd.saved-empty", design.name })
    return
  end
  local back = params.read(cell.export)
  if back and not params.keeps_names(back, draft.list) then
    player.print({ "bpd.params-write-failed", "names missing after saving" })
  else
    player.print({ "bpd.param-saved", design.name, draft.tier })
  end
  if M.on_saved then M.on_saved(design.id) end
end

-- Returns true if the event was this window's.
function M.on_click(event)
  local tags = event.element.tags
  local action = tags and tags.bpd
  if not (action and action:sub(1, 6) == "param_") then return false end
  local player = game.get_player(event.player_index)
  local draft = draft_of(player)
  if action == "param_close" then
    close(player)
    return true
  end
  if not draft then return true end
  local list = draft.list
  if action == "param_save" then
    save(player, draft)
  elseif action == "param_move" then
    local i, j = tags.i, tags.i + tags.d
    if list[i] and list[j] then list[i], list[j] = list[j], list[i] end
    M.refresh(player)
  elseif action == "param_remove" then
    if list[tags.i] and list[tags.i].type == "number" then table.remove(list, tags.i) end
    M.refresh(player)
  elseif action == "param_add_number" then
    local text = draft.new_number or ""
    if tonumber(text) then
      for _, p in ipairs(list) do
        if p.type == "number" and tonumber(p.number) == tonumber(text) then
          player.print({ "bpd.param-err-number-listed", text })
          return true
        end
      end
      list[#list + 1] = { type = "number", number = text, name = "" }
      draft.new_number = nil
      M.refresh(player)
    end
  else
    return false
  end
  return true
end

function M.on_text_changed(event)
  local el = event.element
  local tags = el.tags
  if tags and tags.bpd == "param_new_number" then
    local draft = draft_of(game.get_player(event.player_index))
    if draft then draft.new_number = el.text end
    return true
  end
  if not (tags and tags.bpd and tags.i) then return false end
  local draft = draft_of(game.get_player(event.player_index))
  local p = draft and draft.list[tags.i]
  if not p then return false end
  if tags.bpd == "param_name" then p.name = el.text
  elseif tags.bpd == "param_number" then if tonumber(el.text) then p.number = el.text end
  elseif tags.bpd == "param_variable" then p.variable = (el.text ~= "") and el.text or nil
  elseif tags.bpd == "param_formula" then p.formula = (el.text ~= "") and el.text or nil
  else return false end
  return true
end

function M.on_checked_state_changed(event)
  local el = event.element
  local tags = el.tags
  if not (tags and tags.bpd and tags.i) then return false end
  local player = game.get_player(event.player_index)
  local draft = draft_of(player)
  local p = draft and draft.list[tags.i]
  if not p then return false end
  if tags.bpd == "param_flag" then
    if p.type == "number" then p["not-parametrised"] = (not el.state) or nil
    else p.parameter = el.state end
  elseif tags.bpd == "param_dependent" then
    p.dependent = el.state or nil
    M.refresh(player)   -- the formula field follows the checkbox
  else
    return false
  end
  return true
end

function M.on_selection_state_changed(event)
  local el = event.element
  local tags = el.tags
  if not (tags and tags.bpd == "param_ingredient") then return false end
  local draft = draft_of(game.get_player(event.player_index))
  local p = draft and draft.list[tags.i]
  if not p then return true end
  local _, ids = ingredient_choices(draft.list, tags.i)
  p["ingredient-of"] = ids[el.selected_index] or nil
  return true
end


function M.on_closed(event)
  local el = event.element
  if el and el.valid and el.name == M.WINDOW then
    close(game.get_player(event.player_index))
  end
end

return M
