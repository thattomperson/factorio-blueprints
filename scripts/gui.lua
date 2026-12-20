-- GUIs:
--   * Designs window (screen): searchable folder tree of designs + details of the selected design (tier picker,
--     camera preview, stats, actions) or folder (contents, actions)
--   * Copies window (screen): placed copies of one design, tabbed by tier, with filters, selection and bulk actions
--   * Editing bar (top): while on the designer: tier switcher, New tier, test run + test fixtures, Delete tier,
--     Save, Save & return
--   * Test rates (left): while a tier has been test-run, what its test loaders and pipes fed in and took out and
--     what its machines made and used, per second
--   * Confirmation dialogs (screen): delete tier, delete design
--
-- Per-player GUI state lives in storage.ui[player_index]:
--   { search, selected (design id) or folder (folder id), open = { [folder id] = true }, tier, rows,
--     folder_choices, refs = { list },
--     copies = { design, tab, status, surface, selected = { [inst id] = true }, visible, surfaces, moves, refs },
--     locations = { [window name] = GuiLocation } }

local books = require("scripts.books")
local designs = require("scripts.designs")
local folders = require("scripts.folders")
local editor = require("scripts.editor")
local instances = require("scripts.instances")
local surf = require("scripts.surface")
local testing = require("scripts.testing")
local forces = require("scripts.forces")
local rates = require("scripts.rates")
local params_gui = require("scripts.params_gui")

local M = {}

local WINDOW = "bpd_window"
local COPIES = "bpd_copies"
local BAR = "bpd_editing_bar"
local RATES = "bpd_rates"
local CONFIRM = "bpd_confirm_delete_tier"
local CONFIRM_DESIGN = "bpd_confirm_delete_design"

local STATUS_ANY, STATUS_OUTDATED, STATUS_CURRENT = 1, 2, 3

local function ui(player)
  storage.ui = storage.ui or {}
  local u = storage.ui[player.index]
  if not u then
    u = { search = "", refs = {} }
    storage.ui[player.index] = u
  end
  return u
end

-- Windows that remember where the player dragged them. Confirmation dialogs always open centred.
local REMEMBER = { [WINDOW] = true, [COPIES] = true }

-- Saved only from on_gui_location_changed (i.e. when the player drags a window): a freshly
-- auto-centred frame may not report its final location yet.
local function remember_location(element)
  if not (REMEMBER[element.name] and element.location) then return end
  local u = storage.ui and storage.ui[element.player_index]
  if not u then return end
  u.locations = u.locations or {}
  u.locations[element.name] = { x = element.location.x, y = element.location.y }
end

local function destroy(element) if element and element.valid then element.destroy() end end

local function filler(parent, style, drag_target)
  local w = parent.add({ type = "empty-widget", style = style, ignored_by_interaction = drag_target == nil })
  w.style.horizontally_stretchable = true
  if drag_target then w.drag_target = drag_target end
  return w
end

-- Vanilla titlebar: [back] title ====drag==== [extra buttons] [close]
local function titlebar(frame, caption, opts)
  opts = opts or {}
  local bar = frame.add({ type = "flow", direction = "horizontal", style = "frame_header_flow" })
  bar.drag_target = frame
  if opts.back then
    bar.add({ type = "sprite-button", style = "frame_action_button", sprite = "utility/left_arrow",
      tooltip = { "bpd.back" }, tags = opts.back })
  end
  bar.add({ type = "label", caption = caption, style = "frame_title", ignored_by_interaction = true })
  local drag = bar.add({ type = "empty-widget", style = "draggable_space_header", ignored_by_interaction = true })
  drag.style.horizontally_stretchable = true
  drag.style.height = 24
  drag.style.right_margin = 4
  for _, b in pairs(opts.buttons or {}) do
    bar.add({ type = "sprite-button", style = "frame_action_button", sprite = b.sprite, tooltip = b.tooltip, tags = b.tags })
  end
  if opts.close then
    bar.add({ type = "sprite-button", style = "frame_action_button", sprite = "utility/close",
      tooltip = { "bpd.close" }, tags = { bpd = "close", window = opts.close } })
  end
  return bar
end

local function screen_frame(player, name)
  local u = ui(player)
  destroy(player.gui.screen[name])
  local frame = player.gui.screen.add({ type = "frame", name = name, direction = "vertical" })
  local saved_location = REMEMBER[name] and u.locations and u.locations[name]
  if saved_location then
    frame.location = { x = saved_location.x, y = saved_location.y }
  else
    frame.auto_center = true
  end
  return frame
end

---------------------------------------------------------------------------------------------------
-- Shared helpers

local function copy_counts(design_id)
  local total, outdated, per_tier = 0, 0, {}
  for _, inst in pairs(instances.for_design(design_id)) do
    total = total + 1
    per_tier[inst.tier] = (per_tier[inst.tier] or 0) + 1
    if instances.is_outdated(inst) then outdated = outdated + 1 end
  end
  return total, outdated, per_tier
end

local function saved(cell) return cell ~= nil and cell.version > 0 end

-- Camera position and zoom that fit a cell's saved contents into a w x h widget.
local function cell_view(design, tier, w, h)
  local c = surf.ORIGIN
  local cell = design.tiers[tier]
  local snap = cell and cell.snapshot
  local x1, y1, x2, y2
  if snap and #snap > 0 then
    x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
    for _, e in pairs(snap) do
      local p = e.position
      if p.x < x1 then x1 = p.x end
      if p.y < y1 then y1 = p.y end
      if p.x > x2 then x2 = p.x end
      if p.y > y2 then y2 = p.y end
    end
    x1, y1, x2, y2 = x1 - 3, y1 - 3, x2 + 3, y2 + 3
  else
    x1, y1, x2, y2 = -10, -10, 10, 10
  end
  -- Snapshot positions are relative to the marker, which sits at the surface origin + 0.5.
  local position = { x = c.x + 0.5 + (x1 + x2) / 2, y = c.y + 0.5 + (y1 + y2) / 2 }
  local zoom = math.min(w / ((x2 - x1) * 32), h / ((y2 - y1) * 32))
  zoom = math.max(0.03, math.min(1, zoom))
  return position, zoom
end

local function add_camera(parent, design, tier, w, h)
  local box = parent.add({ type = "frame", style = "deep_frame_in_shallow_frame" })
  local position, zoom = cell_view(design, tier, w, h)
  local surface = surf.surface_of(design.tiers[tier])
  if not surface then
    box.add({ type = "label", caption = { "bpd.no-preview" } })
    return nil
  end
  local cam = box.add({ type = "camera", position = position, surface_index = surface.index, zoom = zoom })
  cam.style.width = w
  cam.style.height = h
  return cam
end

local function tier_tooltip(design, tier)
  local cell = design.tiers[tier]
  if not saved(cell) then return { "bpd.tier-tooltip-unsaved", tier } end
  return { "bpd.tier-tooltip", tier, cell.version, #(cell.snapshot or {}), instances.count_on_tier(design.id, tier) }
end

local function saved_ago(cell)
  if not (cell and cell.saved_tick) then return nil end
  local minutes = math.floor((game.tick - cell.saved_tick) / 3600)
  if minutes < 1 then return { "bpd.saved-just-now" } end
  if minutes < 120 then return { "bpd.saved-minutes-ago", minutes } end
  return { "bpd.saved-hours-ago", math.floor(minutes / 60) }
end

---------------------------------------------------------------------------------------------------
-- Designs window

local function list_item(design)
  local _, outdated = copy_counts(design.id)
  local warn = outdated > 0 and { "bpd.list-outdated", outdated } or ""
  return { "bpd.list-item", design.name, designs.max_tier(design), warn }
end

local function folder_item(folder, open)
  local _, nd = folders.count_within(folder.id)
  return { "bpd.folder-item", open and "[img=utility/down_arrow]" or "[img=utility/right_arrow]", folder.name, nd }
end

-- The selected folder, or the folder of the selected design: where New design / New folder / Import put things.
local function current_folder(u)
  if u.folder and folders.get(u.folder) then return u.folder end
  local design = u.selected and designs.get(u.selected)
  return design and folders.of_design(design) or nil
end

-- Open folder `id` and every folder it is in, so whatever is inside it shows in the tree.
local function reveal(u, id)
  u.open = u.open or {}
  local seen = {}
  while id and folders.get(id) and not seen[id] do
    seen[id] = true
    u.open[id] = true
    id = folders.parent_of(folders.get(id))
  end
end

local function matches(name, needle)
  return string.find(string.lower(name), needle, 1, true) ~= nil
end

-- The tree rows to show, in order: { folder = f, open = bool, depth } or { design = d, depth }.
-- While searching, only matching designs and the folders leading to them show (all open); a folder whose
-- own name matches shows everything inside it.
local function tree_rows(u)
  local needle = u.search and u.search ~= "" and string.lower(u.search) or nil
  local open = u.open or {}
  local rows = {}
  local function walk(parent, depth, show_all)
    local fs, ds = folders.children(parent)
    local any = false
    for _, f in ipairs(fs) do
      local row = { folder = f, depth = depth, open = needle ~= nil or open[f.id] == true }
      local at = #rows + 1
      rows[at] = row
      local all = show_all or (needle ~= nil and matches(f.name, needle))
      local inner
      if row.open then
        inner = walk(f.id, depth + 1, all)
      end
      if needle and not (all or inner) then
        for i = #rows, at, -1 do rows[i] = nil end   -- nothing in here matches
      else
        any = true
      end
    end
    for _, d in ipairs(ds) do
      if not needle or show_all or matches(d.name, needle) then
        rows[#rows + 1] = { design = d, depth = depth }
        any = true
      end
    end
    return any
  end
  walk(nil, 0, false)
  return rows
end

-- Refill the tree in place (keeps focus in the search/rename textfields).
local function refresh_list(player)
  local u = ui(player)
  local list = u.refs.list
  if not (list and list.valid) then return end
  list.clear()
  u.rows = tree_rows(u)
  for _, row in ipairs(u.rows) do
    local b
    if row.folder then
      b = list.add({ type = "button", style = "list_box_item", caption = folder_item(row.folder, row.open),
        toggled = u.folder == row.folder.id, tooltip = { "bpd.folder-row-tooltip" },
        tags = { bpd = "pick_folder", folder = row.folder.id } })
    else
      b = list.add({ type = "button", style = "list_box_item", caption = list_item(row.design),
        toggled = u.folder == nil and u.selected == row.design.id, tags = { bpd = "pick_design", design = row.design.id } })
    end
    b.style.horizontally_stretchable = true
    b.style.left_padding = 4 + 16 * row.depth
  end
  if #u.rows == 0 then
    local l = list.add({ type = "label", caption = { (u.search or "") ~= "" and "bpd.no-matches" or "bpd.list-empty" } })
    l.style.margin = 8
  end
end

-- Drop-down of folders to move something into: top level first, then every folder by path (leaving out
-- `skip` and what is inside it). Returns the items, the folder ids (0 = top level) and the index of `current`.
local function folder_choices(skip, current)
  local items, ids, index = { { "bpd.top-level" } }, { 0 }, 1
  for _, row in ipairs(folders.flat(skip)) do
    items[#items + 1] = folders.path_text(row.folder.id)
    ids[#ids + 1] = row.folder.id
    if row.folder.id == current then index = #ids end
  end
  return items, ids, index
end

function M.close_window(player)
  destroy(player.gui.screen[WINDOW])
  destroy(player.gui.screen[COPIES])
end

local function stat(parent, caption, value)
  local box = parent.add({ type = "frame", style = "deep_frame_in_shallow_frame", direction = "vertical" })
  box.style.padding = { 4, 10, 6, 10 }
  box.style.horizontally_stretchable = true
  box.add({ type = "label", caption = caption })
  box.add({ type = "label", caption = value, style = "bold_label" })
end

local function action_button(parent, sprite, tooltip, tags, enabled, style)
  local b = parent.add({ type = "sprite-button", style = style or "tool_button", sprite = sprite, tooltip = tooltip, tags = tags })
  b.enabled = enabled
  return b
end

-- A copy's status: outdated (behind its tier's latest version), edited (drifted from its version, only
-- checked when `check_drift`), or up to date. Returns sprite, caption.
local function copy_status(inst, check_drift)
  local design = designs.get(inst.design)
  local cell = design and design.tiers[inst.tier]
  if instances.is_outdated(inst) then return "utility/status_yellow", { "bpd.outdated", cell.version } end
  local drift = check_drift and instances.drift(inst)
  if drift and drift > 0 then return "utility/status_not_working", { "bpd.drifted", drift } end
  return "utility/status_working", { "bpd.current" }
end

-- Where a copy is: the outer design and tier for a nested copy, else the surface's name.
local function copy_place(inst)
  local outer, tier = instances.parent(inst)
  if outer then return { "bpd.design-tier", outer.name, tier } end
  local surface = game.surfaces[inst.surface_index]
  return surface and surface.name or "?"
end

-- Designs placed inside this tier (with versions, drift and update buttons), and the designs this one is
-- placed inside.
local function nested_section(parent, design, tier)
  local children = instances.children(design.id, tier)
  local uses = instances.used_in(design.id)
  if #children == 0 and #uses == 0 then return end

  if #children > 0 then
    local outdated = 0
    for _, inst in pairs(children) do
      if instances.is_outdated(inst) then outdated = outdated + 1 end
    end
    local head = parent.add({ type = "flow", direction = "horizontal" })
    head.style.vertical_align = "center"
    head.add({ type = "label", caption = { "bpd.contains-heading" }, style = "caption_label", tooltip = { "bpd.contains-tooltip" } })
    filler(head)
    local all = head.add({ type = "button", caption = { "bpd.update-nested", outdated }, tooltip = { "bpd.update-nested-tooltip" },
      tags = { bpd = "nested_update_all", design = design.id, tier = tier } })
    all.enabled = outdated > 0

    local scroll = parent.add({ type = "scroll-pane", style = "scroll_pane_in_shallow_frame", vertical_scroll_policy = "auto" })
    scroll.style.maximal_height = 112
    scroll.style.horizontally_stretchable = true
    local tbl = scroll.add({ type = "table", column_count = 4 })
    tbl.style.horizontal_spacing = 12
    tbl.style.vertical_spacing = 2
    tbl.style.column_alignments[4] = "right"
    for _, inst in pairs(children) do
      local inner = designs.get(inst.design)
      local cell = inner and inner.tiers[inst.tier]
      local outdated_one = instances.is_outdated(inst)
      local name = tbl.add({ type = "label", caption = { "bpd.design-tier", inner and inner.name or "?", inst.tier },
        style = "clickable_label", tooltip = { "bpd.nested-open-tooltip" }, tags = { bpd = "pick_design", design = inst.design } })
      name.style.font = "default-bold"
      tbl.add({ type = "label", caption = { "bpd.version", inst.version } })
      local status = tbl.add({ type = "flow", direction = "horizontal" })
      status.style.vertical_align = "center"
      local sprite, caption = copy_status(inst, true)
      status.add({ type = "sprite", style = "status_image", sprite = sprite })
      status.add({ type = "label", caption = caption })
      local acts = tbl.add({ type = "flow", direction = "horizontal" })
      acts.style.horizontal_spacing = 4
      action_button(acts, "utility/refresh",
        outdated_one and { "bpd.update-tooltip", cell and cell.version or 0 } or { "bpd.update-current" },
        { bpd = "nested_update", inst = inst.id }, outdated_one)
      action_button(acts, "utility/check_mark", { "bpd.nested-force-tooltip" }, { bpd = "nested_force", inst = inst.id },
        true, "tool_button_red")
    end
  end

  if #uses > 0 then
    local line = parent.add({ type = "flow", direction = "horizontal" })
    line.style.horizontal_spacing = 6
    line.add({ type = "label", caption = { "bpd.used-in-heading" }, style = "caption_label" })
    for i, use in ipairs(uses) do
      if i > 6 then
        line.add({ type = "label", caption = { "bpd.used-in-more", #uses - 6 } })
        break
      end
      line.add({ type = "label", caption = { "bpd.used-in-entry", use.design.name, use.tier, use.count },
        style = "clickable_label", tooltip = { "bpd.nested-open-tooltip" }, tags = { bpd = "pick_design", design = use.design.id } })
    end
  end
end

local function design_details(parent, player, design, u)
  local max = designs.max_tier(design)
  if not (u.tier and design.tiers[u.tier]) then u.tier = max end
  local tier = u.tier
  local cell = design.tiers[tier]
  local total, outdated = copy_counts(design.id)

  local pane = parent.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  pane.style.width = 540
  pane.style.vertically_stretchable = true

  local sub = pane.add({ type = "frame", style = "subheader_frame", direction = "horizontal" })
  sub.style.horizontally_stretchable = true
  local name = sub.add({ type = "textfield", text = design.name, tooltip = { "bpd.rename-tooltip" },
    tags = { bpd = "rename", design = design.id } })
  name.style.width = 240
  filler(sub)
  local items, ids, index = folder_choices(nil, folders.of_design(design))
  u.folder_choices = ids
  local move = sub.add({ type = "drop-down", items = items, selected_index = index, tooltip = { "bpd.design-folder-tooltip" },
    tags = { bpd = "design_folder", design = design.id } })
  move.style.width = 200
  sub.add({ type = "sprite-button", style = "tool_button_red", sprite = "utility/trash",
    tooltip = { "bpd.delete-design-tooltip" }, tags = { bpd = "delete_design", design = design.id } })

  local body = pane.add({ type = "flow", direction = "vertical" })
  body.style.padding = 12
  body.style.vertical_spacing = 8

  local tiers = body.add({ type = "flow", direction = "horizontal" })
  tiers.style.vertical_align = "center"
  tiers.style.horizontal_spacing = 4
  local tl = tiers.add({ type = "label", caption = { "bpd.tier-heading" }, style = "caption_label" })
  tl.style.right_margin = 6
  for t = 1, max do
    local b = tiers.add({ type = "button", caption = { "bpd.tier", t }, toggled = t == tier,
      tooltip = tier_tooltip(design, t), tags = { bpd = "select_tier", tier = t } })
    b.style.minimal_width = 44
  end
  filler(tiers)
  local ago = saved_ago(cell)
  tiers.add({ type = "label", caption = saved(cell)
    and (ago and { "", { "bpd.version", cell.version }, " · ", ago } or { "bpd.version", cell.version })
    or { "bpd.not-saved" } })

  add_camera(body, design, tier, 512, 256)

  local stats = body.add({ type = "table", column_count = 4 })
  stats.style.horizontal_spacing = 8
  stats.style.horizontally_stretchable = true
  stat(stats, { "bpd.stat-entities" }, tostring(#((cell and cell.snapshot) or {})))
  stat(stats, { "bpd.stat-on-tier" }, tostring(instances.count_on_tier(design.id, tier)))
  stat(stats, { "bpd.stat-placed" }, tostring(total))
  stat(stats, { "bpd.stat-outdated" }, outdated > 0 and { "", "[img=utility/status_yellow] ", tostring(outdated) } or "0")

  nested_section(body, design, tier)

  local spacer = pane.add({ type = "empty-widget" })
  spacer.style.vertically_stretchable = true

  local actions = pane.add({ type = "flow", direction = "horizontal" })
  actions.style.padding = { 0, 12, 12, 12 }
  actions.style.horizontal_spacing = 8
  actions.add({ type = "button", caption = { "bpd.edit" }, tooltip = { "bpd.edit-tooltip", tier },
    tags = { bpd = "edit", design = design.id, tier = tier } })
  local get = actions.add({ type = "button", caption = { "", "[img=item/blueprint] ", { "bpd.get" } },
    tooltip = { "bpd.get-tooltip", tier }, tags = { bpd = "get", design = design.id, tier = tier } })
  if not saved(cell) then
    get.enabled = false
    get.tooltip = { "bpd.err-tier-unsaved" }
  end
  local any_saved = false
  for _, c in pairs(design.tiers) do if saved(c) then any_saved = true break end end
  local book = actions.add({ type = "button", caption = { "", "[img=item/blueprint-book] ", { "bpd.get-book" } },
    tooltip = { "bpd.get-book-tooltip" }, tags = { bpd = "get_book", design = design.id } })
  if not any_saved then
    book.enabled = false
    book.tooltip = { "bpd.err-nothing-saved" }
  end
  filler(actions)
  actions.add({ type = "button", caption = { "bpd.copies-count", total }, tags = { bpd = "copies", design = design.id } })
end

local function folder_details(parent, folder, u)
  local nf, nd = folders.count_within(folder.id)
  local placed, outdated, saved_any = 0, 0, false
  for _, d in ipairs(folders.designs_within(folder.id)) do
    local t, o = copy_counts(d.id)
    placed, outdated = placed + t, outdated + o
    for _, c in pairs(d.tiers) do if saved(c) then saved_any = true end end
  end

  local pane = parent.add({ type = "frame", style = "inside_shallow_frame", direction = "vertical" })
  pane.style.width = 540
  pane.style.vertically_stretchable = true

  local sub = pane.add({ type = "frame", style = "subheader_frame", direction = "horizontal" })
  sub.style.horizontally_stretchable = true
  local name = sub.add({ type = "textfield", text = folder.name, tooltip = { "bpd.rename-folder-tooltip" },
    tags = { bpd = "rename_folder", folder = folder.id } })
  name.style.width = 240
  filler(sub)
  local items, ids, index = folder_choices(folder.id, folders.parent_of(folder))
  u.folder_choices = ids
  local move = sub.add({ type = "drop-down", items = items, selected_index = index, tooltip = { "bpd.folder-parent-tooltip" },
    tags = { bpd = "folder_parent", folder = folder.id } })
  move.style.width = 200
  sub.add({ type = "sprite-button", style = "tool_button_red", sprite = "utility/trash",
    tooltip = { "bpd.delete-folder-tooltip" }, tags = { bpd = "delete_folder", folder = folder.id } })

  local body = pane.add({ type = "flow", direction = "vertical" })
  body.style.padding = 12
  body.style.vertical_spacing = 8
  local path = body.add({ type = "label", caption = { "", "[img=item/blueprint-book] ", folders.path_text(folder.id) },
    style = "caption_label" })
  path.style.single_line = false
  path.style.maximal_width = 500

  local stats = body.add({ type = "table", column_count = 4 })
  stats.style.horizontal_spacing = 8
  stats.style.horizontally_stretchable = true
  stat(stats, { "bpd.stat-folders" }, tostring(nf))
  stat(stats, { "bpd.stat-designs" }, tostring(nd))
  stat(stats, { "bpd.stat-placed" }, tostring(placed))
  stat(stats, { "bpd.stat-outdated" }, outdated > 0 and { "", "[img=utility/status_yellow] ", tostring(outdated) } or "0")

  local hint = body.add({ type = "label", caption = { "bpd.folder-hint" } })
  hint.style.single_line = false
  hint.style.maximal_width = 500

  local spacer = pane.add({ type = "empty-widget" })
  spacer.style.vertically_stretchable = true

  local actions = pane.add({ type = "flow", direction = "horizontal" })
  actions.style.padding = { 0, 12, 12, 12 }
  actions.style.horizontal_spacing = 8
  actions.add({ type = "button", caption = { "bpd.new-design-here" }, tags = { bpd = "new" } })
  actions.add({ type = "button", caption = { "bpd.new-folder-here" }, tags = { bpd = "new_folder" } })
  filler(actions)
  local book = actions.add({ type = "button", caption = { "", "[img=item/blueprint-book] ", { "bpd.get-book" } },
    tooltip = { "bpd.get-folder-book-tooltip" }, tags = { bpd = "get_folder_book", folder = folder.id } })
  if not saved_any then
    book.enabled = false
    book.tooltip = { "bpd.err-folder-nothing-saved" }
  end
end

function M.open_window(player)
  M.close_window(player)
  local u = ui(player)
  if u.folder and not folders.get(u.folder) then u.folder = nil end
  if u.selected and not designs.get(u.selected) then u.selected = nil end
  if not (u.selected or u.folder) then
    local first = folders.designs_within(nil)[1]
    if first then
      u.selected = first.id
      reveal(u, folders.of_design(first))
    end
  end
  local folder = u.folder and folders.get(u.folder)

  local frame = screen_frame(player, WINDOW)
  titlebar(frame, { "bpd.window-title" }, {
    buttons = {
      { sprite = "utility/export", tooltip = { "bpd.export-all-tooltip" }, tags = { bpd = "export_all" } },
      { sprite = "utility/import", tooltip = { "bpd.import-tooltip" }, tags = { bpd = "import" } },
    },
    close = WINDOW,
  })

  local body = frame.add({ type = "flow", direction = "horizontal" })
  body.style.horizontal_spacing = 12
  body.style.height = 520

  local left = body.add({ type = "frame", style = "inside_deep_frame", direction = "vertical" })
  local sub = left.add({ type = "frame", style = "subheader_frame", direction = "horizontal" })
  sub.style.horizontally_stretchable = true
  local search = sub.add({ type = "textfield", text = u.search or "", tooltip = { "bpd.search-tooltip" },
    tags = { bpd = "search" } })
  search.style.horizontally_stretchable = true
  search.style.width = 280
  local list = left.add({ type = "scroll-pane", style = "list_box_scroll_pane", horizontal_scroll_policy = "never" })
  list.style.width = 300
  list.style.vertically_stretchable = true
  u.refs = { list = list }
  refresh_list(player)

  local design = not folder and u.selected and designs.get(u.selected)
  if folder then
    folder_details(body, folder, u)
  elseif design then
    design_details(body, player, design, u)
  else
    local empty = body.add({ type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" })
    empty.style.width = 540
    empty.style.vertically_stretchable = true
    local l = empty.add({ type = "label", caption = { "bpd.no-designs" } })
    l.style.single_line = false
    l.style.maximal_width = 500
  end

  local footer = frame.add({ type = "flow", direction = "horizontal", style = "dialog_buttons_horizontal_flow" })
  footer.style.vertical_align = "center"
  local count = 0
  for _ in pairs(storage.designs) do count = count + 1 end
  footer.add({ type = "label", caption = { "bpd.design-count", count } })
  filler(footer, "draggable_space", frame).style.height = 32
  footer.add({ type = "button", caption = { "bpd.new-folder" }, tooltip = { "bpd.new-folder-tooltip" }, tags = { bpd = "new_folder" } })
  footer.add({ type = "button", caption = { "bpd.new-design" }, style = "confirm_button", tags = { bpd = "new" } })
  player.opened = frame
end

---------------------------------------------------------------------------------------------------
-- Copies window

local function copy_filter(inst, c, surfaces)
  if c.tab > 1 and inst.tier ~= c.tab - 1 then return false end
  local outdated = instances.is_outdated(inst)
  if c.status == STATUS_OUTDATED and not outdated then return false end
  if c.status == STATUS_CURRENT and outdated then return false end
  if c.surface > 1 and inst.surface_index ~= surfaces[c.surface] then return false end
  return true
end

local function selected_visible(c)
  local n = 0
  for _, id in pairs(c.visible or {}) do
    if c.selected[id] and storage.instances[id] then n = n + 1 end
  end
  return n
end

-- Update the selection counter, select-all box and bulk buttons without rebuilding the window.
local function refresh_selection(c)
  local refs = c.refs or {}
  local n = selected_visible(c)
  if refs.count and refs.count.valid then refs.count.caption = { "bpd.selected", n } end
  if refs.all and refs.all.valid then refs.all.state = n > 0 and n == #c.visible end
  for _, b in pairs(refs.bulk or {}) do
    if b.valid then b.enabled = n > 0 end
  end
end

local function tier_moves(design, per_tier)
  local moves = {}
  local max = designs.max_tier(design)
  for t = 1, max - 1 do
    if (per_tier[t] or 0) > 0 and saved(design.tiers[t + 1]) then
      moves[#moves + 1] = { action = "upgrade_all", tier = t, caption = { "bpd.upgrade-all", t, t + 1 } }
    end
  end
  for t = 2, max do
    if (per_tier[t] or 0) > 0 and saved(design.tiers[t - 1]) then
      moves[#moves + 1] = { action = "downgrade_all", tier = t, caption = { "bpd.downgrade-all", t, t - 1 } }
    end
  end
  return moves
end

local function copy_row(tbl, player, design, inst, c)
  local id = inst.id
  local outdated = instances.is_outdated(inst)
  local surface = game.surfaces[inst.surface_index]
  local refs = c.refs

  refs.rows[id] = tbl.add({ type = "checkbox", state = c.selected[id] == true, tags = { bpd = "select_copy", inst = id } })

  if surface then
    local mm = tbl.add({ type = "minimap", position = inst.position, surface_index = inst.surface_index, zoom = 1.5 })
    mm.style.width = 64
    mm.style.height = 48
  else
    tbl.add({ type = "empty-widget" })
  end

  tbl.add({ type = "label", caption = { "bpd.tier", inst.tier }, style = "bold_label" })
  tbl.add({ type = "label", caption = { "bpd.version", inst.version } })

  local loc = tbl.add({ type = "flow", direction = "vertical" })
  loc.style.vertical_spacing = 0
  loc.add({ type = "label", caption = copy_place(inst), style = "bold_label" })
  loc.add({ type = "label", caption = { "bpd.position", math.floor(inst.position.x), math.floor(inst.position.y) } })

  local status = tbl.add({ type = "flow", direction = "horizontal" })
  status.style.vertical_align = "center"
  local cell = design.tiers[inst.tier]
  local sprite, caption = copy_status(inst, inst.nested)
  status.add({ type = "sprite", style = "status_image", sprite = sprite })
  status.add({ type = "label", caption = caption })

  local acts = tbl.add({ type = "flow", direction = "horizontal" })
  acts.style.horizontal_spacing = 4
  local prev_ok = saved(design.tiers[inst.tier - 1])
  local next_ok = saved(design.tiers[inst.tier + 1])
  action_button(acts, "utility/gps_map_icon", { "bpd.show-tooltip" }, { bpd = "show", inst = id }, not editor.is_editing(player))
  action_button(acts, "utility/refresh", outdated and { "bpd.update-tooltip", cell.version } or { "bpd.update-current" },
    { bpd = "update", inst = id }, outdated)
  action_button(acts, "bpd-arrow-down", prev_ok and { "bpd.downgrade", inst.tier - 1 } or { "bpd.err-lowest-tier" },
    { bpd = "downgrade", inst = id }, prev_ok)
  action_button(acts, "bpd-arrow-up", next_ok and { "bpd.upgrade", inst.tier + 1 } or { "bpd.upgrade-none" },
    { bpd = "upgrade", inst = id }, next_ok)
  action_button(acts, "utility/check_mark", { "bpd.force-match-tooltip" }, { bpd = "force", inst = id }, true, "tool_button_red")
end

function M.open_copies(player, design_id)
  local design = designs.get(design_id)
  if not design then return end
  local u = ui(player)
  local c = u.copies
  if not c or c.design ~= design_id then
    c = { design = design_id, tab = 1, status = STATUS_ANY, surface = 1, selected = {} }
    u.copies = c
  end
  destroy(player.gui.screen[WINDOW])
  local frame = screen_frame(player, COPIES)
  titlebar(frame, { "bpd.copies-title", design.name }, { back = { bpd = "back", design = design_id }, close = COPIES })

  local max = designs.max_tier(design)
  local all = instances.for_design(design_id)
  local _, _, per_tier = copy_counts(design_id)
  if c.tab > max + 1 then c.tab = 1 end

  -- Surfaces that hold copies, for the filter.
  local surfaces, surface_items, seen = { false }, { { "bpd.all-surfaces" } }, {}
  for _, inst in pairs(all) do
    local s = game.surfaces[inst.surface_index]
    if s and not seen[s.index] then
      seen[s.index] = true
      surfaces[#surfaces + 1] = s.index
      surface_items[#surface_items + 1] = surf.is_designer(s) and copy_place(inst) or s.name   -- nested: the outer design
    end
  end
  if c.surface > #surfaces then c.surface = 1 end
  c.surfaces = surfaces

  local tabs = frame.add({ type = "tabbed-pane", style = "tabbed_pane_with_no_side_padding", tags = { bpd = "copies_tab" } })
  local contents = {}
  for i = 1, max + 1 do
    local count = i == 1 and #all or (per_tier[i - 1] or 0)
    local tab = tabs.add({ type = "tab", caption = i == 1 and { "bpd.tab-all" } or { "bpd.tier", i - 1 },
      badge_text = tostring(count) })
    contents[i] = tabs.add({ type = "flow", direction = "vertical" })
    tabs.add_tab(tab, contents[i])
  end
  tabs.selected_tab_index = c.tab
  local panel = contents[c.tab]
  panel.style.width = 900

  local visible = {}
  for _, inst in pairs(all) do
    if copy_filter(inst, c, surfaces) then visible[#visible + 1] = inst end
  end
  c.visible = {}
  for i, inst in pairs(visible) do c.visible[i] = inst.id end
  c.refs = { rows = {}, bulk = {} }

  local sub = panel.add({ type = "frame", style = "subheader_frame", direction = "horizontal" })
  sub.style.horizontally_stretchable = true
  c.refs.all = sub.add({ type = "checkbox", state = false, tooltip = { "bpd.select-all" }, tags = { bpd = "select_all" } })
  c.refs.count = sub.add({ type = "label", style = "subheader_caption_label", caption = "" })
  c.refs.count.style.right_margin = 8
  c.refs.bulk[1] = sub.add({ type = "button", caption = { "bpd.update" }, tooltip = { "bpd.bulk-update-tooltip" }, tags = { bpd = "bulk_update" } })
  c.refs.bulk[2] = sub.add({ type = "button", caption = { "bpd.downgrade-short" }, tooltip = { "bpd.bulk-downgrade-tooltip" }, tags = { bpd = "bulk_downgrade" } })
  c.refs.bulk[3] = sub.add({ type = "button", caption = { "bpd.upgrade-short" }, tooltip = { "bpd.bulk-upgrade-tooltip" }, tags = { bpd = "bulk_upgrade" } })
  filler(sub)
  sub.add({ type = "drop-down", items = { { "bpd.status-any" }, { "bpd.status-outdated" }, { "bpd.status-current" } },
    selected_index = c.status, tags = { bpd = "filter_status" } })
  sub.add({ type = "drop-down", items = surface_items, selected_index = c.surface, tags = { bpd = "filter_surface" } })

  local box = panel.add({ type = "frame", style = "deep_frame_in_shallow_frame", direction = "vertical" })
  box.style.margin = 12
  box.style.horizontally_stretchable = true
  local scroll = box.add({ type = "scroll-pane", style = "naked_scroll_pane", horizontal_scroll_policy = "never" })
  scroll.style.maximal_height = 440
  scroll.style.horizontally_stretchable = true

  if #all == 0 then
    local l = scroll.add({ type = "label", caption = { "bpd.no-copies" } })
    l.style.single_line = false
    l.style.margin = 12
    l.style.maximal_width = 860
  elseif #visible == 0 then
    local l = scroll.add({ type = "label", caption = { "bpd.no-matching-copies" } })
    l.style.margin = 12
  else
    local tbl = scroll.add({ type = "table", column_count = 7, draw_horizontal_line_after_headers = true })
    tbl.style.horizontal_spacing = 12
    tbl.style.vertical_spacing = 6
    tbl.style.padding = { 6, 10, 6, 10 }
    for _, h in pairs({ "", { "bpd.col-preview" }, { "bpd.col-tier" }, { "bpd.col-version" }, { "bpd.col-location" },
      { "bpd.col-status" }, { "bpd.col-actions" } }) do
      tbl.add({ type = "label", caption = h, style = "caption_label" })
    end
    for _, inst in pairs(visible) do copy_row(tbl, player, design, inst, c) end
  end
  refresh_selection(c)

  local footer = frame.add({ type = "flow", direction = "horizontal", style = "dialog_buttons_horizontal_flow" })
  footer.style.vertical_align = "center"
  c.moves = tier_moves(design, per_tier)
  local move_items = {}
  for i, m in pairs(c.moves) do move_items[i] = m.caption end
  if #move_items == 0 then move_items[1] = { "bpd.no-tier-moves" } end
  local dd = footer.add({ type = "drop-down", items = move_items, selected_index = 1, tags = { bpd = "tier_move" } })
  dd.enabled = #c.moves > 0
  local apply = footer.add({ type = "button", caption = { "bpd.apply" }, tags = { bpd = "tier_move_apply" } })
  apply.enabled = #c.moves > 0
  c.refs.move = dd
  filler(footer, "draggable_space", frame).style.height = 32
  local n_outdated = 0
  for _, inst in pairs(all) do if instances.is_outdated(inst) then n_outdated = n_outdated + 1 end end
  local upd = footer.add({ type = "button", caption = { "bpd.update-all", n_outdated }, style = "confirm_button",
    tags = { bpd = "update_all", design = design_id } })
  upd.enabled = n_outdated > 0
  player.opened = frame
end

---------------------------------------------------------------------------------------------------
-- Editing bar

function M.refresh_bar(player)
  destroy(player.gui.top[BAR])
  local ed = storage.editing[player.index]
  if not ed then
    destroy(player.gui.left[RATES])
    return
  end
  local design = designs.get(ed.design_id)
  if not design then return end
  local max = designs.max_tier(design)
  local cell = design.tiers[ed.tier]

  local frame = player.gui.top.add({ type = "frame", name = BAR, direction = "horizontal" })
  local row = frame.add({ type = "flow", direction = "horizontal" })
  row.style.vertical_align = "center"
  row.style.horizontal_spacing = 6

  local icon = row.add({ type = "sprite", sprite = "item/blueprint", resize_to_sprite = false })
  icon.style.width = 28
  icon.style.height = 28
  icon.style.stretch_image_to_widget_size = true
  row.add({ type = "label", caption = design.name, style = "frame_title" })
  row.add({ type = "line", direction = "vertical" })

  for t = 1, max do
    local b = row.add({ type = "button", caption = { "bpd.tier", t }, toggled = t == ed.tier,
      tooltip = tier_tooltip(design, t), tags = { bpd = "goto_tier", tier = t } })
    b.style.minimal_width = 40
  end
  row.add({ type = "sprite-button", style = "tool_button", sprite = "utility/add", tooltip = { "bpd.new-tier-tooltip" },
    tags = { bpd = "new_tier" } })
  row.add({ type = "line", direction = "vertical" })

  row.add({ type = "label", caption = saved(cell) and { "bpd.version", cell.version } or { "bpd.not-saved" } })
  row.add({ type = "line", direction = "vertical" })

  -- Testing: run/pause the cell, empty it, and place test sources, sinks and power.
  local running = cell and cell.running == true
  row.add({ type = "sprite-button", style = "tool_button", sprite = running and "utility/pause" or "utility/play",
    toggled = running, tooltip = { running and "bpd.test-pause-tooltip" or "bpd.test-run-tooltip" }, tags = { bpd = "test_run" } })
  row.add({ type = "sprite-button", style = "tool_button", sprite = "utility/reset", tooltip = { "bpd.test-clear-tooltip" },
    tags = { bpd = "test_clear" } })
  for _, name in ipairs(testing.TOOLS) do
    row.add({ type = "sprite-button", style = "tool_button", sprite = "item/" .. name,
      tooltip = { "bpd.tool-tooltip-" .. name }, tags = { bpd = "test_tool", tool = name } })
  end
  row.add({ type = "line", direction = "vertical" })
  local n = cell and cell.parameters and #cell.parameters or 0
  row.add({ type = "sprite-button", style = "tool_button", sprite = "utility/parametrise",
    number = n > 0 and n or nil, tooltip = { "bpd.parameters-tooltip" }, tags = { bpd = "parameters" } })
  row.add({ type = "line", direction = "vertical" })
  if forces.allowed() and forces.is_designer(player.force) then
    local on = forces.unlocked(player.force)
    row.add({ type = "button", caption = { on and "bpd.research-on" or "bpd.research-off" }, toggled = on,
      tooltip = { "bpd.research-tooltip" }, tags = { bpd = "toggle_research" } })
    row.add({ type = "line", direction = "vertical" })
  end

  local del = row.add({ type = "sprite-button", style = "tool_button_red", sprite = "utility/trash",
    tooltip = { "bpd.delete-tier-tooltip" }, tags = { bpd = "delete_tier" } })
  if max <= 1 then
    del.enabled = false
    del.tooltip = { "bpd.tier-delete-last" }
  end
  row.add({ type = "button", caption = { "bpd.save" }, tooltip = { "bpd.save-tooltip" }, tags = { bpd = "save" } })
  row.add({ type = "button", caption = { "bpd.save-return" }, style = "confirm_button", tags = { bpd = "save_return" } })
  M.refresh_rates(player)
end

---------------------------------------------------------------------------------------------------
-- Test rates

local function rate_text(v)
  if v <= 0.005 then return "-" end
  if v >= 100 then return string.format("%.0f", v) end
  if v >= 10 then return string.format("%.1f", v) end
  return string.format("%.2f", v)
end

local function rate_icon(row)
  if row.kind == "fluid" then return "[fluid=" .. row.name .. "]" end
  if row.quality and row.quality ~= "normal" then return "[item=" .. row.name .. ",quality=" .. row.quality .. "]" end
  return "[item=" .. row.name .. "]"
end

local function rate_name(row)
  local list = row.kind == "fluid" and prototypes.fluid or prototypes.item
  local proto = list and list[row.name]
  return proto and proto.localised_name or row.name
end

-- One section of the rates panel: a heading, then a row per item/fluid with two per-second columns.
local function rate_section(parent, heading, left, right, rows, a, b, empty)
  parent.add({ type = "label", caption = heading, style = "caption_label" })
  if #rows == 0 then
    local l = parent.add({ type = "label", caption = empty })
    l.style.font_color = { 0.6, 0.6, 0.6 }
    return
  end
  local tbl = parent.add({ type = "table", column_count = 3 })
  tbl.style.horizontal_spacing = 16
  tbl.style.column_alignments[2] = "right"
  tbl.style.column_alignments[3] = "right"
  tbl.add({ type = "empty-widget" })
  tbl.add({ type = "label", caption = left, style = "bold_label" })
  tbl.add({ type = "label", caption = right, style = "bold_label" })
  for _, row in ipairs(rows) do
    tbl.add({ type = "label", caption = rate_icon(row), tooltip = rate_name(row) })
    tbl.add({ type = "label", caption = rate_text(row[a]) })
    tbl.add({ type = "label", caption = rate_text(row[b]) })
  end
end

-- The rates panel of the tier the player is editing, if it has been test-run since it was last cleared.
function M.refresh_rates(player)
  destroy(player.gui.left[RATES])
  local ed = storage.editing[player.index]
  local design = ed and designs.get(ed.design_id)
  local cell = design and design.tiers[ed.tier]
  local surface = cell and surf.surface_of(cell)
  local m = rates.get(surface)
  if not m then return end

  local frame = player.gui.left.add({ type = "frame", name = RATES, direction = "vertical", caption = { "bpd.rates-title" } })
  local fixtures, secs = rates.fixture_rows(m)
  local status = frame.add({ type = "label", caption = { m.stop and "bpd.rates-stopped" or "bpd.rates-running",
    string.format("%d", math.floor(secs + 0.5)) }, tooltip = { "bpd.rates-tooltip" } })
  status.style.single_line = false
  status.style.maximal_width = 260
  -- Spacing can only be set on flows and tables, not frames: space the sections with a flow inside.
  local inner = frame.add({ type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" })
    .add({ type = "flow", direction = "vertical" })
  inner.style.vertical_spacing = 6
  rate_section(inner, { "bpd.rates-fixtures" }, { "bpd.rates-in" }, { "bpd.rates-out" }, fixtures, "input", "output",
    { "bpd.rates-no-fixtures" })
  local machines = m.machines
  if not m.stop then machines = rates.machine_rows(player.force, surface, m) end
  rate_section(inner, { "bpd.rates-machines" }, { "bpd.rates-made" }, { "bpd.rates-used" }, machines or {}, "made", "used",
    { "bpd.rates-no-machines" })
end

-- Once a second during test runs: refresh the panel of everyone editing.
rates.on_update = function()
  for index in pairs(storage.editing) do
    local player = game.get_player(index)
    if player and player.valid then M.refresh_rates(player) end
  end
end

---------------------------------------------------------------------------------------------------
-- Confirmation dialogs

local function confirm_dialog(player, name, title, preview, lines, cancel_tags, confirm_caption, confirm_tags)
  local frame = screen_frame(player, name)
  titlebar(frame, title)
  local body = frame.add({ type = "frame", style = "inside_shallow_frame_with_padding", direction = "horizontal" })
    .add({ type = "flow", direction = "horizontal" })   -- spacing can only be set on a flow, not a frame
  body.style.horizontal_spacing = 12
  if preview then add_camera(body, preview.design, preview.tier, 128, 128) end
  local text = body.add({ type = "flow", direction = "vertical" })
  text.style.vertical_spacing = 6
  for i, line in pairs(lines) do
    local caption = i == 1 and { "", "[img=utility/warning_icon] ", line } or line
    local l = text.add({ type = "label", caption = caption })
    l.style.single_line = false
    l.style.maximal_width = 380
  end
  local buttons = frame.add({ type = "flow", direction = "horizontal", style = "dialog_buttons_horizontal_flow" })
  buttons.add({ type = "button", caption = { "bpd.cancel" }, style = "back_button", tags = cancel_tags })
  filler(buttons, "draggable_space", frame).style.height = 32
  buttons.add({ type = "button", caption = confirm_caption, style = "red_confirm_button", tags = confirm_tags })
  player.opened = frame
end

function M.confirm_delete_tier(player)
  local ed = storage.editing[player.index]
  local design = ed and designs.get(ed.design_id)
  if not design or designs.max_tier(design) <= 1 then return end
  local lines = { { "bpd.delete-tier-body" } }
  if ed.tier < designs.max_tier(design) then
    lines[#lines + 1] = { "bpd.delete-tier-shift", ed.tier + 1, ed.tier }
  end
  local copies = instances.count_on_tier(design.id, ed.tier)
  if copies > 0 then
    lines[#lines + 1] = { "bpd.delete-tier-copies", copies }
  end
  confirm_dialog(player, CONFIRM, { "bpd.delete-tier-title", design.name, ed.tier }, { design = design, tier = ed.tier },
    lines, { bpd = "close", window = CONFIRM }, { "bpd.delete-tier" },
    { bpd = "delete_tier_confirm", design = design.id, tier = ed.tier })
end

function M.confirm_delete_design(player, design)
  M.close_window(player)
  local lines = { { "bpd.delete-design-body", designs.max_tier(design) } }
  local copies = #instances.for_design(design.id)
  if copies > 0 then lines[#lines + 1] = { "bpd.delete-design-copies", copies } end
  confirm_dialog(player, CONFIRM_DESIGN, { "bpd.delete-design-title", design.name }, { design = design, tier = 1 },
    lines, { bpd = "cancel_delete_design" }, { "bpd.delete-design" }, { bpd = "delete_design_confirm", design = design.id })
end

editor.on_change = function(player)
  destroy(player.gui.screen[CONFIRM])
  M.refresh_bar(player)
end
-- Another player changed shared state (test run, saved version, tiers): redraw the bar only, keep any open dialog.
editor.on_bar_change = function(player) M.refresh_bar(player) end

---------------------------------------------------------------------------------------------------
-- Actions

local function report(player, counts, err)
  if err then
    player.print({ err })
  elseif counts then
    player.print({ "bpd.applied", counts.add, counts.remove, counts.upgrade, counts.paste, counts.cancelled or 0 })
    if (counts.unresolved or 0) > 0 then player.print({ "bpd.applied-unresolved", counts.unresolved }) end
  end
end

local function run_all(player, list, fn)
  local total = { add = 0, remove = 0, upgrade = 0, paste = 0, cancelled = 0 }
  local n = 0
  for _, inst in pairs(list) do
    local counts = fn(inst)
    if counts then
      n = n + 1
      for k, v in pairs(counts) do total[k] = (total[k] or 0) + v end
    end
  end
  player.print({ "bpd.applied-many", n, total.add, total.remove, total.upgrade, total.paste, total.cancelled })
  if (total.unresolved or 0) > 0 then player.print({ "bpd.applied-unresolved", total.unresolved }) end
end

local function selected_copies(player)
  local c = ui(player).copies
  local list = {}
  if not c then return list end
  for _, id in pairs(c.visible or {}) do
    local inst = storage.instances[id]
    if c.selected[id] and inst then list[#list + 1] = inst end
  end
  return list
end

local function tier_move(player, design_id, action, tier)
  run_all(player, instances.for_design(design_id), function(i)
    if i.tier ~= tier then return nil end
    if action == "upgrade_all" then return instances.upgrade(i, player) end
    return instances.downgrade(i, player)
  end)
end

local function delete_design(player, design)
  for index, ed in pairs(storage.editing) do
    if ed.design_id == design.id then
      local p = game.get_player(index)
      if p and p.valid then editor.leave(p, { save = false }) else storage.editing[index] = nil end
    end
  end
  local copies = instances.for_design(design.id)
  for _, inst in pairs(copies) do instances.unlink(inst) end
  local name = design.name
  designs.delete(design)
  player.print({ "bpd.design-deleted", name, #copies })
end

-- Import the held book; select the first design it made (or matched) and report what happened.
function M.import_book(player, book)
  local u = ui(player)
  local created, known = books.import(player, book, current_folder(u))
  local first = created[1] or known[1]
  if not first then
    player.print({ "bpd.import-book-empty" })
    return
  end
  u.selected, u.folder, u.tier = first.id, nil, 1
  reveal(u, folders.of_design(first))
  if #created == 1 then
    player.print({ "bpd.imported-book", created[1].name, designs.max_tier(created[1]) })
  elseif #created > 1 then
    player.print({ "bpd.imported-books", #created })
  end
  if #known > 0 then
    local names = {}
    for _, d in ipairs(known) do names[#names + 1] = d.name end
    player.print({ "bpd.import-book-known", #known, table.concat(names, ", ") })
  end
end

local function import_held(player)
  local u = ui(player)
  local book = books.readable_book(player)
  if book then
    M.import_book(player, book)
    M.open_window(player)
    return
  end
  local blueprint = designs.readable_blueprint(player)
  if not blueprint then
    player.print({ "bpd.import-hold" })
    return
  end
  local id, tier, _, tags = designs.identify(blueprint)
  if id and designs.get(id) then
    u.selected, u.folder, u.tier = id, nil, tier
    reveal(u, folders.of_design(designs.get(id)))
    local adopted = tier and designs.adopt_parameters(player, designs.get(id), tier, blueprint, tags)
    if adopted then
      player.print({ "bpd.params-" .. adopted, designs.get(id).name, tier })
    else
      player.print({ "bpd.import-known", designs.get(id).name })
    end
  else
    local design = designs.import(player, blueprint)
    designs.save(design, 1, player.force)
    folders.move_design(design, current_folder(u))
    u.selected, u.folder, u.tier = design.id, nil, 1
    player.print({ "bpd.imported", design.name })
  end
  M.open_window(player)
end

function M.on_click(event)
  local tags = event.element.tags
  if not (tags and tags.bpd) then return end
  if params_gui.on_click(event) then return end
  local player = game.get_player(event.player_index)
  local u = ui(player)
  local action = tags.bpd
  local inst = tags.inst and storage.instances[tags.inst]

  if action == "close" then
    destroy(player.gui.screen[tags.window])
  elseif action == "back" then
    if tags.design then u.selected = tags.design end
    M.open_window(player)
  elseif action == "new" then
    local where = current_folder(u)
    M.close_window(player)
    local design = designs.create(nil, player.force)
    folders.move_design(design, where)
    reveal(u, where)
    u.selected, u.folder, u.tier = design.id, nil, 1
    editor.enter(player, design, 1)
  elseif action == "new_folder" then
    local where = current_folder(u)
    local folder = folders.create(nil, where)
    reveal(u, where)
    u.folder = folder.id
    M.open_window(player)
  elseif action == "pick_folder" then
    local id = tags.folder
    if not folders.get(id) then M.open_window(player) return end
    u.open = u.open or {}
    if u.folder == id and (u.search or "") == "" then
      u.open[id] = not u.open[id] or nil   -- clicking the selected folder again opens / closes it
    else
      u.folder = id
      u.open[id] = true
    end
    M.open_window(player)
  elseif action == "pick_design" then
    if designs.get(tags.design) and (u.folder or u.selected ~= tags.design) then
      u.selected, u.folder, u.tier = tags.design, nil, nil
    end
    M.open_window(player)
  elseif action == "delete_folder" then
    local folder = folders.get(tags.folder)
    if folder then
      local parent = folders.parent_of(folder)
      folders.delete(folder)
      u.folder = parent
      reveal(u, parent)
      player.print({ "bpd.folder-deleted", folder.name })
    end
    M.open_window(player)
  elseif action == "get_folder_book" then
    if folders.get(tags.folder) then M.close_window(player) books.give_folder(player, tags.folder) end
  elseif action == "import" then
    import_held(player)
  elseif action == "select_tier" then
    u.tier = tags.tier
    M.open_window(player)
  elseif action == "edit" then
    local design = designs.get(tags.design)
    if design then M.close_window(player) editor.enter(player, design, tags.tier or 1) end
  elseif action == "get" then
    local design = designs.get(tags.design)
    if design then M.close_window(player) designs.give(player, design, tags.tier or 1) end
  elseif action == "get_book" then
    local design = designs.get(tags.design)
    if design then M.close_window(player) books.give_design(player, design) end
  elseif action == "export_all" then
    M.close_window(player)
    books.give_folder(player, nil)
  elseif action == "copies" then
    M.open_copies(player, tags.design)
  elseif action == "delete_design" then
    local design = designs.get(tags.design)
    if design then M.confirm_delete_design(player, design) end
  elseif action == "cancel_delete_design" then
    destroy(player.gui.screen[CONFIRM_DESIGN])
    M.open_window(player)
  elseif action == "delete_design_confirm" then
    destroy(player.gui.screen[CONFIRM_DESIGN])
    local design = designs.get(tags.design)
    if design then
      local where = folders.of_design(design)
      delete_design(player, design)
      if where then u.folder = where end   -- stay in the folder it was in
    end
    M.open_window(player)
  elseif action == "save" then
    editor.save_in_place(player)
    M.refresh_bar(player)
  elseif action == "save_return" then
    editor.leave(player, { save = true })
  elseif action == "parameters" then
    local ed = storage.editing[player.index]
    local design = ed and designs.get(ed.design_id)
    if design then
      designs.save(design, ed.tier, player.force)   -- so the list matches what is on the designer
      params_gui.open(player, design, ed.tier)
    end
  elseif action == "toggle_research" then
    editor.toggle_research(player)
  elseif action == "new_tier" then
    editor.new_tier(player)
  elseif action == "test_run" then
    editor.toggle_test(player)
  elseif action == "test_clear" then
    editor.clear_test_items(player)
    M.refresh_rates(player)
  elseif action == "test_tool" then
    if editor.is_editing(player) then testing.give_tool(player, tags.tool) end
  elseif action == "delete_tier" then
    M.confirm_delete_tier(player)
  elseif action == "delete_tier_confirm" then
    destroy(player.gui.screen[CONFIRM])
    local ed = storage.editing[player.index]
    -- Only act if the player is still on the tier they confirmed for.
    if ed and ed.design_id == tags.design and ed.tier == tags.tier then
      editor.delete_tier(player)
    end
  elseif action == "goto_tier" then
    local ed = storage.editing[player.index]
    local design = ed and designs.get(ed.design_id)
    if design and ed.tier ~= tags.tier then
      editor.enter(player, design, tags.tier)
    elseif design then
      M.refresh_bar(player)   -- keep the toggled state on the current tier
    end
  elseif action == "show" and inst then
    local surface = game.surfaces[inst.surface_index]
    local outer, outer_tier = instances.parent(inst)
    if outer and not editor.is_editing(player) then
      M.close_window(player)
      if editor.enter(player, outer, outer_tier) then
        player.set_controller({ type = defines.controllers.remote, surface = surface, position = inst.position })
      end
    elseif surface and not editor.is_editing(player) then
      M.close_window(player)
      player.set_controller({ type = defines.controllers.remote, surface = surface, position = inst.position })
    end
  elseif action == "update" and inst then
    report(player, instances.update(inst, player, "safe"))
    M.open_copies(player, inst.design)
  elseif action == "upgrade" and inst then
    report(player, instances.upgrade(inst, player))
    M.open_copies(player, inst.design)
  elseif action == "downgrade" and inst then
    report(player, instances.downgrade(inst, player))
    M.open_copies(player, inst.design)
  elseif action == "force" and inst then
    report(player, instances.update(inst, player, "exact"))
    M.open_copies(player, inst.design)
  elseif action == "nested_update" and inst then
    report(player, instances.update(inst, player, "safe"))
    M.open_window(player)
  elseif action == "nested_force" and inst then
    report(player, instances.update(inst, player, "exact"))
    M.open_window(player)
  elseif action == "nested_update_all" then
    run_all(player, instances.children(tags.design, tags.tier), function(i)
      if instances.is_outdated(i) then return instances.update(i, player, "safe") end
    end)
    M.open_window(player)
  elseif action == "update_all" then
    run_all(player, instances.for_design(tags.design), function(i)
      if instances.is_outdated(i) then return instances.update(i, player, "safe") end
    end)
    M.open_copies(player, tags.design)
  elseif action == "upgrade_all" or action == "downgrade_all" then
    tier_move(player, tags.design, action, tags.tier)
    M.open_copies(player, tags.design)
  elseif action == "tier_move_apply" then
    local c = u.copies
    local dd = c and c.refs and c.refs.move
    local move = dd and dd.valid and c.moves[dd.selected_index]
    if move then
      tier_move(player, c.design, move.action, move.tier)
      M.open_copies(player, c.design)
    end
  elseif action == "bulk_update" or action == "bulk_downgrade" or action == "bulk_upgrade" then
    local c = u.copies
    if not c then return end
    run_all(player, selected_copies(player), function(i)
      if action == "bulk_update" then
        if instances.is_outdated(i) then return instances.update(i, player, "safe") end
      elseif action == "bulk_downgrade" then
        return instances.downgrade(i, player)
      else
        local design = designs.get(i.design)
        if design and saved(design.tiers[i.tier + 1]) then return instances.upgrade(i, player) end
      end
    end)
    M.open_copies(player, c.design)
  end
end

function M.on_checked_state_changed(event)
  local el = event.element
  local tags = el.tags
  if not (tags and tags.bpd) then return end
  if params_gui.on_checked_state_changed(event) then return end
  local c = ui(game.get_player(event.player_index)).copies
  if not c then return end
  if tags.bpd == "select_copy" then
    c.selected[tags.inst] = el.state or nil
  elseif tags.bpd == "select_all" then
    for _, id in pairs(c.visible or {}) do
      c.selected[id] = el.state or nil
      local box = c.refs.rows[id]
      if box and box.valid then box.state = el.state end
    end
  else
    return
  end
  refresh_selection(c)
end

function M.on_selection_state_changed(event)
  local el = event.element
  local tags = el.tags
  if not (tags and tags.bpd) then return end
  if params_gui.on_selection_state_changed(event) then return end
  local player = game.get_player(event.player_index)
  local u = ui(player)
  if tags.bpd == "design_folder" or tags.bpd == "folder_parent" then
    local id = u.folder_choices and u.folder_choices[el.selected_index]
    if not id then return end
    if id == 0 then id = nil end
    if tags.bpd == "design_folder" then
      local design = designs.get(tags.design)
      if design then folders.move_design(design, id) end
    else
      local folder = folders.get(tags.folder)
      if folder and not folders.move(folder, id) then player.print({ "bpd.err-folder-into-itself" }) end
    end
    reveal(u, id)
    M.open_window(player)
  elseif tags.bpd == "filter_status" and u.copies then
    u.copies.status = el.selected_index
    M.open_copies(player, u.copies.design)
  elseif tags.bpd == "filter_surface" and u.copies then
    u.copies.surface = el.selected_index
    M.open_copies(player, u.copies.design)
  end
end

function M.on_selected_tab_changed(event)
  local el = event.element
  if not (el.tags and el.tags.bpd == "copies_tab") then return end
  local player = game.get_player(event.player_index)
  local c = ui(player).copies
  if not c then return end
  c.tab = el.selected_tab_index or 1
  M.open_copies(player, c.design)
end

function M.on_text_changed(event)
  local tags = event.element.tags
  if not (tags and tags.bpd) then return end
  if params_gui.on_text_changed(event) then return end
  local player = game.get_player(event.player_index)
  if tags.bpd == "rename" then
    local design = designs.get(tags.design)
    if design and event.element.text ~= "" then
      designs.rename(design, event.element.text)
      refresh_list(player)
    end
  elseif tags.bpd == "rename_folder" then
    local folder = folders.get(tags.folder)
    if folder and event.element.text ~= "" then
      folders.rename(folder, event.element.text)
      refresh_list(player)
    end
  elseif tags.bpd == "search" then
    ui(player).search = event.element.text
    refresh_list(player)
  end
end

function M.on_location_changed(event)
  local el = event.element
  if el and el.valid then remember_location(el) end
end

-- A saved position may be off-screen after the resolution or UI scale changes, so go back to centring.
function M.forget_locations(event)
  local u = storage.ui and storage.ui[event.player_index]
  if u then u.locations = nil end
end

-- Redraw the editing bar of everyone on a design whose parameters changed (the button shows how many).
params_gui.on_saved = function(design_id)
  for index, ed in pairs(storage.editing) do
    local player = game.get_player(index)
    if ed.design_id == design_id and player and player.valid then M.refresh_bar(player) end
  end
end

function M.on_closed(event)
  params_gui.on_closed(event)
  local el = event.element
  if el and el.valid and (el.name == WINDOW or el.name == COPIES or el.name == CONFIRM or el.name == CONFIRM_DESIGN) then
    el.destroy()
  end
end

return M
