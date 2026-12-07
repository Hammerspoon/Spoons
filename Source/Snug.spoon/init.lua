--- === Snug ===
---
--- One hotkey that tidies the windows you already have, instead of forcing a preset layout.
--- It reads the layout you made by hand and makes it clean: edges on halves, thirds and quarters,
--- no gaps, no window hidden under another, nothing off screen, everything brought to the front.
--- Nothing moves until you press the hotkey: no watchers, no auto tiling.
---
--- Download: https://github.com/zorahrel/Snug.spoon

local obj = {}
obj.__index = obj

obj.name = "Snug"
obj.version = "0.1.0"
obj.author = "Attilio Cianci"
obj.homepage = "https://github.com/zorahrel/Snug.spoon"
obj.license = "MIT - https://opensource.org/licenses/MIT"

local core = dofile(hs.spoons.resourcePath("core.lua"))

--- Snug.options
--- Variable
--- Table of tuning options. Every key and its default is listed at the top of `core.lua`. Example: `spoon.Snug.options.minArea = 0.05`
obj.options = {}

--- Snug.filter
--- Variable
--- Optional function that receives an `hs.window` and returns false to leave it alone. Default nil: every standard, visible, non full screen window is tidied.
obj.filter = nil

--- Snug.raise
--- Variable
--- Boolean. If true (default), tidied windows are brought to the front and focus goes back to the window you were using.
obj.raise = true

--- Snug.logger
--- Variable
--- Logger object used within the Spoon.
obj.logger = hs.logger.new("Snug")

local function managed(self, w)
  if not (w:isStandard() and w:isVisible() and not w:isFullScreen()) then return false end
  return not self.filter or self.filter(w)
end

-- The screen a window belongs to. With "Displays have separate Spaces" (the macOS default) a window
-- dragged to another display belongs to the display it was dropped on, even when most of its frame
-- still lies on the old one (macOS just doesn't draw that part). w:screen() goes by the largest
-- overlap and would send the window back, so the window's Space decides first.
local function screenOf(w)
  local ok, s = pcall(function()
    if not hs.spaces.screensHaveSeparateSpaces() then return nil end
    local spaces = hs.spaces.windowSpaces(w)
    local uuid = spaces and spaces[1] and hs.spaces.spaceDisplay(spaces[1])
    return uuid and hs.screen.find(uuid)
  end)
  return (ok and s) or w:screen()
end

-- Shrink where it stands, then move, then grow. setFrame grows first: a window low on the upper
-- display grew past its bottom edge, macOS handed it to the display below, and from then on every
-- move was confined to that display (7/12: a Terminal sent to the top of the big monitor landed
-- on the laptop). In this order the window never hangs over another display more than it did.
-- Some apps ignore a height change that arrives together with a move: if the size did not
-- stick, it is set once more.
local function place(w, r)
  local f = w:frame()
  if f.w > r.w or f.h > r.h then w:setSize(math.min(f.w, r.w), math.min(f.h, r.h)) end
  w:setTopLeft(r.x, r.y)
  w:setSize(r.w, r.h)
  f = w:frame()
  if math.abs(f.x - r.x) > 8 or math.abs(f.y - r.y) > 8 or math.abs(f.h - r.h) > 8 or math.abs(f.w - r.w) > 8 then
    w:setTopLeft(r.x, r.y); w:setSize(r.w, r.h)
  end
end

-- Minimum sizes are a property of the app (Topics never goes below 800 points wide), so they are
-- kept by bundle id in hs.settings and survive a reload.
local MINS_KEY = "Snug.minimumSizes"
local function appKey(w) local a = w:application() return a and (a:bundleID() or a:name()) end
local function minsOf(w) local k = appKey(w) return k and (hs.settings.get(MINS_KEY) or {})[k] or {} end
local function learnMin(w, dw, dh)
  local k = appKey(w)
  if not k then return end
  local all = hs.settings.get(MINS_KEY) or {}
  local m = all[k] or {}
  if dw then m.w = math.max(m.w or 0, math.floor(dw)) end
  if dh then m.h = math.max(m.h or 0, math.floor(dh)) end
  all[k] = m
  hs.settings.set(MINS_KEY, all)
end

--- Snug:plan([rigid]) -> table
--- Method
--- Computes what `tidy()` would do, without moving anything.
---
--- Parameters:
---  * rigid - An optional set of window ids that must keep their size
---
--- Returns:
---  * A table of `{ hs.window, hs.geometry rect }` pairs, back-most window first
function obj:plan(rigid)
  local byScreen, order = {}, {}
  for _, w in ipairs(hs.window.orderedWindows()) do
    if managed(self, w) then
      local s = screenOf(w)
      if s then
        local key = s:id()
        if not byScreen[key] then byScreen[key] = { screen = s, wins = {}, byId = {} }; order[#order + 1] = key end
        local g, f = byScreen[key], w:frame()
        local m = minsOf(w)
        g.wins[#g.wins + 1] = { id = w:id(), x = f.x, y = f.y, w = f.w, h = f.h, minW = m.w, minH = m.h }
        g.byId[w:id()] = w
      end
    end
  end
  local plan = {}
  for _, key in ipairs(order) do
    local g = byScreen[key]
    local f = g.screen:frame()
    local sf = { x = f.x, y = f.y, w = f.w, h = f.h }
    local screenPlan = core.planScreen(sf, g.wins, rigid, self.options)
    for _, p in ipairs(screenPlan) do
      plan[#plan + 1] = { g.byId[p.id], hs.geometry.rect(p.x, p.y, p.w, p.h), fitted = screenPlan.fitted }
    end
  end
  return plan
end

--- Snug:tidy() -> Snug
--- Method
--- Tidies every window on every screen, then brings them to the front.
---
--- Parameters:
---  * None
---
--- Returns:
---  * The Snug object
function obj:tidy()
  local current = hs.window.focusedWindow()
  local plan = self:plan()
  for _, p in ipairs(plan) do place(p[1], p[2]) end
  -- An app that refuses the size (minimum height, terminal character grid) becomes rigid,
  -- and the rest is planned again around its real frame. Any refusal counts, even a few points,
  -- otherwise a neighbour placed on the planned edge would overlap it. A refusal larger than a
  -- couple of characters is the app's minimum size and is remembered: when the minimums cannot
  -- all stand side by side, the plan stacks columns instead (fitColumns in core.lua), and that
  -- new plan is checked the same way, for at most three rounds.
  for _ = 1, 3 do
    local rigid, any = {}, false
    for _, p in ipairs(plan) do
      local id, f, t = p[1]:id(), p[1]:frame(), p[2]
      if f.w > t.w + 2 or f.h > t.h + 2 then rigid[id] = true; any = true end
      if f.w > t.w + 20 or f.h > t.h + 20 then
        learnMin(p[1], f.w > t.w + 20 and f.w or nil, f.h > t.h + 20 and f.h or nil)
      end
    end
    if not any then break end
    plan = self:plan(rigid)
    local fitted = false
    for _, p in ipairs(plan) do
      if p.fitted then fitted = true end
      if rigid[p[1]:id()] and not p.fitted then p[1]:setTopLeft(p[2].topleft, 0) else place(p[1], p[2]) end
    end
    if not fitted then break end
  end
  if self.raise then
    -- back-most first, so the window that was in front ends up in front again
    for _, p in ipairs(plan) do p[1]:focus() end
    if current then current:focus() end
  end
  return self
end

--- Snug:dryRun() -> string
--- Method
--- Describes what `tidy()` would move, without moving anything.
---
--- Parameters:
---  * None
---
--- Returns:
---  * A string with one line per window: where it is and where it would go
---
--- Notes:
---  * From a terminal: `hs -c 'print(spoon.Snug:dryRun())'` (needs `require("hs.ipc")`)
function obj:dryRun()
  local lines = {}
  for _, p in ipairs(self:plan()) do
    local w, to, f = p[1], p[2], p[1]:frame()
    local same = math.abs(f.x - to.x) < 8 and math.abs(f.y - to.y) < 8 and math.abs(f.w - to.w) < 8 and math.abs(f.h - to.h) < 8
    lines[#lines + 1] = string.format("%-12s %5d,%5d %4dx%4d -> %5d,%5d %4dx%4d%s", w:application():name(),
      f.x, f.y, f.w, f.h, to.x, to.y, to.w, to.h, same and "  (already there)" or "")
  end
  return table.concat(lines, "\n")
end

--- Snug:bindHotkeys(mapping) -> Snug
--- Method
--- Binds hotkeys for Snug.
---
--- Parameters:
---  * mapping - A table with a `tidy` key, e.g. `{ tidy = { {"ctrl", "alt", "cmd"}, "space" } }`
---
--- Returns:
---  * The Snug object
function obj:bindHotkeys(mapping)
  hs.spoons.bindHotkeysToSpec({ tidy = function() self:tidy() end }, mapping)
  return self
end

return obj
