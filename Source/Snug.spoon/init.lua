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

-- Some apps ignore a height change that arrives together with a move: set it without animation
-- and, if the size did not stick, retry in steps.
local function place(w, r)
  w:setFrame(r, 0)
  local f = w:frame()
  if math.abs(f.h - r.h) > 8 or math.abs(f.w - r.w) > 8 then
    w:setSize(r.size, 0); w:setTopLeft(r.topleft, 0); w:setSize(r.size, 0)
  end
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
        g.wins[#g.wins + 1] = { id = w:id(), x = f.x, y = f.y, w = f.w, h = f.h }
        g.byId[w:id()] = w
      end
    end
  end
  local plan = {}
  for _, key in ipairs(order) do
    local g = byScreen[key]
    local f = g.screen:frame()
    local sf = { x = f.x, y = f.y, w = f.w, h = f.h }
    for _, p in ipairs(core.planScreen(sf, g.wins, rigid, self.options)) do
      plan[#plan + 1] = { g.byId[p.id], hs.geometry.rect(p.x, p.y, p.w, p.h) }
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
  -- and the rest is planned again around its real frame, once. Any refusal counts, even a
  -- few points, otherwise a neighbour placed on the planned edge would overlap it.
  local rigid, any = {}, false
  for _, p in ipairs(plan) do
    local f, t = p[1]:frame(), p[2]
    if f.w > t.w + 2 or f.h > t.h + 2 then rigid[p[1]:id()] = true; any = true end
  end
  if any then
    plan = self:plan(rigid)
    for _, p in ipairs(plan) do
      if rigid[p[1]:id()] then p[1]:setTopLeft(p[2].topleft, 0) else place(p[1], p[2]) end
    end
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
