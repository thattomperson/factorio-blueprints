-- Measured rates of a design's test run: what the test loaders and test pipes feed in and take out, and what the
-- design's own machines make and use up.
--
-- storage.meters[surface_index] = {
--   start    = tick the counting started (run start, or the last Clear),
--   stop     = tick the run stopped (nil while running),
--   totals   = { [key] = { kind = "item"|"fluid", name, quality, input, output } }   counted since start,
--   history  = { { tick, counts = { [key] = { input, output } } }, ... }              a snapshot a second,
--   machines = rows frozen when the run stopped (see machine_rows),
-- }
-- Keys are "item:<name>/<quality>" and "fluid:<name>". "input" is what fixtures fed into the design, "output"
-- what they took out of it.
--
-- Fixture counts come from scripts/testing.lua: each test loader's box is serviced every LOADER_INTERVAL ticks
-- and each test pipe every tick. Machine figures come from the game's own production statistics: every design
-- tier has its own surface, so the designer force's statistics for that surface are that design's alone.

local surf = require("scripts.surface")
local testing = require("scripts.testing")

local M = {}

M.WINDOW = 60          -- seconds the rates are averaged over
local SAMPLE = 60      -- ticks between history snapshots
local PIPE_SCAN = 30   -- ticks between looks for test pipes to take over

function M.init()
  storage.meters = storage.meters or {}
end

-- Set by the GUI module; called once a second while any test is running.
function M.on_update() end

function M.get(surface)
  return surface and storage.meters[surface.index]
end

local function force_of(cell)
  local marker = cell and cell.marker
  return marker and marker.valid and marker.force or nil
end

---------------------------------------------------------------------------------------------------
-- Machine statistics

-- Items and fluids the design's machines made and used up, per second over the last minute (or since the
-- count started, if that is less): { { kind, name, made, used }, ... } sorted by kind then name.
function M.machine_rows(force, surface, m, now)
  local rows = {}
  local secs = math.min(M.WINDOW, ((now or game.tick) - m.start) / 60)
  if not (force and surface and secs > 0) then return rows end
  local precision = defines.flow_precision_index.one_minute
  for _, kind in ipairs({ "item", "fluid" }) do
    local ok, stats = pcall(function()
      if kind == "item" then return force.get_item_production_statistics(surface) end
      return force.get_fluid_production_statistics(surface)
    end)
    if ok and stats then
      local names = {}
      for name in pairs(stats.input_counts) do names[name] = true end
      for name in pairs(stats.output_counts) do names[name] = true end
      for name in pairs(names) do
        local made = stats.get_flow_count({ name = name, category = "input", precision_index = precision, count = true }) / secs
        local used = stats.get_flow_count({ name = name, category = "output", precision_index = precision, count = true }) / secs
        if made > 0 or used > 0 then
          rows[#rows + 1] = { kind = kind, name = name, made = made, used = used }
        end
      end
    end
  end
  table.sort(rows, function(a, b)
    if a.kind ~= b.kind then return a.kind == "item" end
    return a.name < b.name
  end)
  return rows
end

---------------------------------------------------------------------------------------------------
-- Starting and stopping

local function clear_stats(cell, surface)
  local force = force_of(cell)
  if not force then return end
  pcall(function()
    force.get_item_production_statistics(surface).clear()
    force.get_fluid_production_statistics(surface).clear()
  end)
end

-- Start counting afresh for a tier (on run start, and on Clear once it has been run).
function M.reset(design, tier)
  local cell = design.tiers[tier]
  local surface = cell and surf.surface_of(cell)
  if not surface then return end
  if not cell.running and not storage.meters[surface.index] then return end   -- Clear before any run: nothing to show
  local tick = game.tick
  storage.meters[surface.index] = {
    start = tick,
    stop = not cell.running and tick or nil,
    totals = {},
    history = { { tick = tick, counts = {} } },
  }
  clear_stats(cell, surface)
end

local function stop(surface, m, tick)
  testing.release_pipes(surface)
  m.stop = tick
  local cell = surf.cell_of(surface)
  m.machines = M.machine_rows(force_of(cell), surface, m, tick)
end

-- A tier's test run was switched on or off.
function M.on_running(design, tier, on)
  local cell = design.tiers[tier]
  local surface = cell and surf.surface_of(cell)
  if not surface then return end
  if on then
    M.reset(design, tier)
    testing.hold_pipes(surface)
  else
    local m = storage.meters[surface.index]
    if m and not m.stop then stop(surface, m, game.tick) else testing.release_pipes(surface) end
  end
end

---------------------------------------------------------------------------------------------------
-- Counting

local function add(m, key, kind, name, quality, amount)
  local t = m.totals[key]
  if not t then
    t = { kind = kind, name = name, quality = quality, input = 0, output = 0 }
    m.totals[key] = t
  end
  if amount > 0 then t.input = t.input + amount else t.output = t.output - amount end
end

local function meter(surface, m, tick)
  local index = surface.index
  local age = tick - m.start

  if age % PIPE_SCAN == 0 then
    testing.hold_pipes(surface)
  end
  if storage.held_pipes then
    local function count(name, amount) add(m, "fluid:" .. name, "fluid", name, nil, amount) end
    for id, held in pairs(storage.held_pipes) do
      if held.surface_index == index then
        if held.entity and held.entity.valid then
          pcall(testing.service_pipe, held, count)
        else
          storage.held_pipes[id] = nil
        end
      end
    end
  end

  if age % testing.LOADER_INTERVAL == 0 then
    local function count(key, name, quality, amount) add(m, "item:" .. key, "item", name, quality, amount) end
    for _, loader in pairs(surface.find_entities_filtered({ name = testing.LOADER })) do
      local box = loader.loader_container
      if box and box.valid and box.name == testing.LOADER_CHEST then
        pcall(testing.service_box, loader, box, count)
      end
    end
  end

  if age > 0 and age % SAMPLE == 0 then
    local counts = {}
    for key, t in pairs(m.totals) do counts[key] = { input = t.input, output = t.output } end
    local h = m.history
    h[#h + 1] = { tick = tick, counts = counts }
    while #h >= 2 and tick - h[2].tick >= M.WINDOW * 60 do table.remove(h, 1) end
  end
end

function M.on_tick(event)
  local tick, any = event.tick, false
  for index, m in pairs(storage.meters) do
    if not m.stop then
      local surface = game.surfaces[index]
      if not (surface and surface.valid) then
        storage.meters[index] = nil
      elseif not testing.is_running(surface) then
        stop(surface, m, tick)
      else
        meter(surface, m, tick)
        any = true
      end
    end
  end
  if any and tick % SAMPLE == 0 then M.on_update() end
end

function M.on_surface_deleted(event)
  storage.meters[event.surface_index] = nil
  if storage.held_pipes then
    for id, held in pairs(storage.held_pipes) do
      if held.surface_index == event.surface_index then storage.held_pipes[id] = nil end
    end
  end
end

---------------------------------------------------------------------------------------------------
-- Reading

-- What the fixtures fed in and took out, per second over the last minute (or since the count started):
-- { { kind, name, quality, input, output }, ... } sorted by kind then name, and the seconds that covers.
function M.fixture_rows(m)
  local now = m.stop or game.tick
  local base = m.history[1]
  local secs = (now - base.tick) / 60
  local rows = {}
  if secs <= 0 then return rows, 0 end
  for key, t in pairs(m.totals) do
    local b = base.counts[key] or { input = 0, output = 0 }
    rows[#rows + 1] = { kind = t.kind, name = t.name, quality = t.quality,
      input = (t.input - b.input) / secs, output = (t.output - b.output) / secs }
  end
  table.sort(rows, function(a, b)
    if a.kind ~= b.kind then return a.kind == "item" end
    if a.name ~= b.name then return a.name < b.name end
    return (a.quality or "") < (b.quality or "")
  end)
  return rows, secs
end

return M
