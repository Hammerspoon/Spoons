-- Snug core: pure Lua, no Hammerspoon calls, so it runs (and is tested) with plain `lua`.
--
-- Input:  a screen rect and the windows on it, front-most first.
-- Output: a target rect for every window, back-most first (the order to raise them in).
--
-- The idea: keep the layout you already made by hand, just make it clean.
--   1. snap edges to handy fractions of the screen (halves, thirds, quarters) and to each other
--   2. windows that mostly overlap share their area in equal parts, in the direction you nudged them
--   3. partial overlaps get cut on a clean fraction, the front window wins
--   4. every window grows until it touches a neighbour or the screen edge (no gaps)
--   5. snap once more, so the edges created by step 4 land on clean fractions too
-- Running it twice gives the same result (tested), so pressing the hotkey again changes nothing.

local M = {}

M.defaults = {
  snap = 0.04,       -- snap tolerance, as a fraction of the screen
  snapFinal = 0.06,  -- wider tolerance for the last pass, after gaps are closed
  minArea = 0.08,    -- smaller windows (palettes, mini players) are left alone
  overlap = 0.5,     -- overlapping more than this share of the smaller one: they split the area
  cuts = { 1/3, 1/2, 2/3 },
  fractions = { 0, 1/4, 1/3, 1/2, 2/3, 3/4, 1 },
  minSide = 200,     -- a cut never leaves a window narrower than this (points)
}

local function R(x, y, w, h) return { x = x, y = y, x2 = x + w, y2 = y + h } end
local function area(r) return math.max(0, r.x2 - r.x) * math.max(0, r.y2 - r.y) end
local function inter(a, b)
  return { x = math.max(a.x, b.x), y = math.max(a.y, b.y), x2 = math.min(a.x2, b.x2), y2 = math.min(a.y2, b.y2) }
end
local function round(v) return math.floor(v + 0.5) end

-- Snap a list of coordinates on one axis: first to handy fractions, then to each other,
-- so two edges that almost touch become the same edge.
local function snapAxis(edges, origin, size, tolFrac, fractions)
  local tol = tolFrac * size
  for _, e in ipairs(edges) do
    local rel = (e.v - origin) / size
    for _, f in ipairs(fractions) do
      if math.abs(rel - f) * size < tol then e.v = origin + round(f * size); e.fixed = true; break end
    end
  end
  table.sort(edges, function(a, b) return a.v < b.v end)
  local i = 1
  while i <= #edges do
    local j, sum, anchor = i, 0, nil
    while j <= #edges and edges[j].v - edges[i].v < tol do
      sum = sum + edges[j].v
      if edges[j].fixed then anchor = edges[j].v end
      j = j + 1
    end
    local v = anchor or round(sum / (j - i))
    for k = i, j - 1 do edges[k].v = v end
    i = j
  end
  for _, e in ipairs(edges) do e.set(e.v) end
end

-- Move a cut to the nearest handy fraction, as long as both windows keep at least minSide.
local function niceCut(cut, lo, hi, origin, size, fractions, minSide, maxDist)
  local best, bestD = cut, maxDist or math.huge
  for _, f in ipairs(fractions) do
    local v = origin + round(f * size)
    local d = math.abs(v - cut)
    if d < bestD and v > lo + minSide and v < hi - minSide then best, bestD = v, d end
  end
  return best
end

-- Cut the overlap between two windows along one axis ("x" or "y"). front is in front.
-- If front sits inside back on that axis, front keeps its size (you put it there) and back
-- takes the larger side left over. Otherwise the overlap is cut in the middle.
-- A rigid window (the app refused a smaller size) never gives way.
local function cutAxis(front, back, frontRigid, backRigid, ax, S, o)
  local lo, hi = ax, ax .. "2"
  local origin, size = S[lo], S[hi] - S[lo]
  local first, second = front, back
  if back[lo] < front[lo] or (back[lo] == front[lo] and back[hi] < front[hi]) then first, second = back, front end
  -- explicit branch: `cond and false or true` would turn a false flag into true
  local firstRigid, secondRigid
  if first == front then firstRigid, secondRigid = frontRigid, backRigid
  else firstRigid, secondRigid = backRigid, frontRigid end
  local cut
  if firstRigid then cut = first[hi]
  elseif secondRigid then cut = second[lo]
  elseif front[lo] >= back[lo] - 8 and front[hi] <= back[hi] + 8 then
    local before, after = front[lo] - back[lo], back[hi] - front[hi]
    if after >= before then
      cut = niceCut(front[hi], front[lo], back[hi], origin, size, o.fractions, o.minSide, 0.08 * size)
      front[hi], back[lo] = cut, cut
    else
      cut = niceCut(front[lo], back[lo], front[hi], origin, size, o.fractions, o.minSide, 0.08 * size)
      back[hi], front[lo] = cut, cut
    end
    return
  else
    local o1, o2 = math.max(first[lo], second[lo]), math.min(first[hi], second[hi])
    cut = niceCut(math.floor((o1 + o2) / 2), first[lo], second[hi], origin, size, o.cuts, o.minSide)
  end
  first[hi], second[lo] = cut, cut
end

-- How far apart two rects are, per axis, as a fraction of the screen.
local function drift(A, B, S)
  local dx = math.abs((A.x + A.x2) - (B.x + B.x2)) / 2 / (S.x2 - S.x)
  local dy = math.abs((A.y + A.y2) - (B.y + B.y2)) / 2 / (S.y2 - S.y)
  return dx, dy
end

local function resolveOverlaps(items, S, o)
  for a = 1, #items do
    for b = a + 1, #items do
      local A, B = items[a].r, items[b].r
      local i = inter(A, B)
      local ow, oh = i.x2 - i.x, i.y2 - i.y
      if ow > 2 and oh > 2 then
        -- the cut follows how you placed them: nudged sideways more than up or down (relative to
        -- the screen) means side by side, even when both are full width
        local dx, dy = drift(A, B, S)
        local axis
        if dx < 0.01 and dy < 0.01 then axis = (ow <= oh) and "x" or "y" else axis = (dx >= dy) and "x" or "y" end
        cutAxis(A, B, items[a].rigid, items[b].rigid, axis, S, o)
      end
    end
  end
end

-- Grow every window on every side until it touches another window or the screen edge.
local function fillGaps(items, S)
  local tol = 4
  for _ = 1, 2 do
    for _, it in ipairs(items) do
      local r = it.r
      local left, right, top, bottom = S.x, S.x2, S.y, S.y2
      for _, other in ipairs(items) do
        if other ~= it then
          local q = other.r
          local vOverlap = q.y < r.y2 - tol and q.y2 > r.y + tol
          local hOverlap = q.x < r.x2 - tol and q.x2 > r.x + tol
          if vOverlap and q.x2 <= r.x + tol then left = math.max(left, q.x2) end
          if vOverlap and q.x >= r.x2 - tol then right = math.min(right, q.x) end
          if hOverlap and q.y2 <= r.y + tol then top = math.max(top, q.y2) end
          if hOverlap and q.y >= r.y2 - tol then bottom = math.min(bottom, q.y) end
        end
      end
      if not it.rigid then
        r.x, r.x2, r.y, r.y2 = math.min(r.x, left), math.max(r.x2, right), math.min(r.y, top), math.max(r.y2, bottom)
      end
    end
  end
end

-- Windows that overlap a lot form a group. Their sizes say nothing (often they are all full
-- width), only how you nudged them does: nudged sideways they go side by side, nudged up or
-- down they stack, flush on the longer side. Equal shares, never one hidden under another.
local function splitGroups(items, S, o)
  local parent = {}
  local function find(i) while parent[i] ~= i do i = parent[i] end return i end
  for i = 1, #items do parent[i] = i end
  for i = 1, #items do
    for j = i + 1, #items do
      local A, B = items[i], items[j]
      if not A.rigid and not B.rigid then
        if area(inter(A.r, B.r)) > o.overlap * math.min(area(A.r), area(B.r)) then parent[find(j)] = find(i) end
      end
    end
  end
  local groups, order = {}, {}
  for i = 1, #items do
    local root = find(i)
    if not groups[root] then groups[root] = {}; order[#order + 1] = root end
    table.insert(groups[root], items[i])
  end
  for _, root in ipairs(order) do
    local group = groups[root]
    if #group > 1 then
      local box = { x = math.huge, y = math.huge, x2 = -math.huge, y2 = -math.huge }
      local minX, maxX, minY, maxY = math.huge, -math.huge, math.huge, -math.huge
      for i, it in ipairs(group) do
        it.order = i
        box.x, box.y = math.min(box.x, it.r.x), math.min(box.y, it.r.y)
        box.x2, box.y2 = math.max(box.x2, it.r.x2), math.max(box.y2, it.r.y2)
        local cx, cy = (it.r.x + it.r.x2) / 2, (it.r.y + it.r.y2) / 2
        minX, maxX, minY, maxY = math.min(minX, cx), math.max(maxX, cx), math.min(minY, cy), math.max(maxY, cy)
      end
      local dx, dy = (maxX - minX) / (S.x2 - S.x), (maxY - minY) / (S.y2 - S.y)
      local horizontal
      if dx < 0.01 and dy < 0.01 then horizontal = (box.x2 - box.x) >= (box.y2 - box.y) else horizontal = dx >= dy end
      -- left to right (or top to bottom); on a tie, whoever was in front comes first
      table.sort(group, function(p, q)
        local pc = horizontal and (p.r.x + p.r.x2) or (p.r.y + p.r.y2)
        local qc = horizontal and (q.r.x + q.r.x2) or (q.r.y + q.r.y2)
        if math.abs(pc - qc) > 2 then return pc < qc end
        return p.order < q.order
      end)
      local n = #group
      local len = horizontal and (box.x2 - box.x) or (box.y2 - box.y)
      local step = math.floor(len / n)
      for i, it in ipairs(group) do
        local a0 = (horizontal and box.x or box.y) + (i - 1) * step
        local a1 = (i == n) and (horizontal and box.x2 or box.y2) or (a0 + step)
        it.r = horizontal and { x = a0, x2 = a1, y = box.y, y2 = box.y2 } or { x = box.x, x2 = box.x2, y = a0, y2 = a1 }
      end
    end
  end
end

local function merge(opts)
  local o = {}
  for k, v in pairs(M.defaults) do o[k] = v end
  for k, v in pairs(opts or {}) do o[k] = v end
  return o
end

-- screen: {x, y, w, h}. wins: { {id=..., x=, y=, w=, h=}, ... } front-most first.
-- rigid: set of ids whose app refused the size last time. Returns { {id=, x=, y=, w=, h=}, ... }
-- back-most first.
function M.planScreen(screen, wins, rigid, opts)
  local o = merge(opts)
  local S = R(screen.x, screen.y, screen.w, screen.h)
  local items = {}
  for _, w in ipairs(wins) do
    local r = R(w.x, w.y, w.w, w.h)
    if area(r) >= o.minArea * area(S) then
      local isRigid = rigid and rigid[w.id] or false
      if isRigid then
        -- a rigid window keeps its size: move it inside the screen without shrinking it
        if r.x2 > S.x2 then r.x, r.x2 = S.x2 - (r.x2 - r.x), S.x2 end
        if r.y2 > S.y2 then r.y, r.y2 = S.y2 - (r.y2 - r.y), S.y2 end
        if r.x < S.x then r.x2, r.x = S.x + (r.x2 - r.x), S.x end
        if r.y < S.y then r.y2, r.y = S.y + (r.y2 - r.y), S.y end
      else
        r.x, r.x2 = math.max(r.x, S.x), math.min(r.x2, S.x2)
        r.y, r.y2 = math.max(r.y, S.y), math.min(r.y2, S.y2)
      end
      items[#items + 1] = { id = w.id, r = r, rigid = isRigid }
    end
  end
  if #items == 0 then return {} end

  splitGroups(items, S, o)

  local function snapAll(tol)
    local xs, ys = {}, {}
    for _, it in ipairs(items) do
      local r = it.r
      if not it.rigid then
        xs[#xs + 1] = { v = r.x, set = function(v) r.x = v end }
        xs[#xs + 1] = { v = r.x2, set = function(v) r.x2 = v end }
        ys[#ys + 1] = { v = r.y, set = function(v) r.y = v end }
        ys[#ys + 1] = { v = r.y2, set = function(v) r.y2 = v end }
      end
    end
    snapAxis(xs, S.x, S.x2 - S.x, tol, o.fractions)
    snapAxis(ys, S.y, S.y2 - S.y, tol, o.fractions)
  end
  snapAll(o.snap)
  resolveOverlaps(items, S, o)
  fillGaps(items, S)
  snapAll(o.snapFinal)
  resolveOverlaps(items, S, o)
  fillGaps(items, S)

  local plan = {}
  for i = #items, 1, -1 do
    local r = items[i].r
    plan[#plan + 1] = { id = items[i].id, x = r.x, y = r.y, w = r.x2 - r.x, h = r.y2 - r.y }
  end
  return plan
end

return M
