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
  -- smaller windows (palettes, mini players, picture in picture) are left alone. 2%, not more: on
  -- a 34" monitor a 580x385 Terminal is under 5% and is still a window you work in (7/12)
  minArea = 0.02,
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

-- Split a length among items with a minimum each: equal shares, an item whose minimum is larger
-- keeps its minimum and the others share what is left. Returns the lengths, in order.
local function shares(total, mins)
  local n, fixed = #mins, {}
  while true do
    local free, left = total, n
    for i = 1, n do if fixed[i] then free, left = free - mins[i], left - 1 end end
    local each = left > 0 and math.floor(free / left) or 0
    local grew = false
    for i = 1, n do
      if not fixed[i] and mins[i] > each then fixed[i] = true; grew = true end
    end
    if not grew then
      local out, used = {}, 0
      for i = 1, n do out[i] = fixed[i] and mins[i] or each; used = used + out[i] end
      -- the last flexible item takes the points that rounding left over
      for i = n, 1, -1 do if not fixed[i] then out[i] = out[i] + total - used; break end end
      return out
    end
  end
end

-- Some apps have a minimum size (Topics will not go below 800x600 points, Spotify 336 wide).
-- When the plan cannot give every window its minimum, windows regroup into columns, left to right
-- in the order of the plan, stacked inside each column. Every way of cutting that order into
-- columns is tried (a screen holds a handful of windows, so it is cheap) and the one kept is the
-- one that changes the plan least (fewest windows joining or leaving a column), then the one
-- with most columns. A size an app never refused counts
-- as minSide. Column edges then move to the nearest half, third or quarter that still fits.
local function fitColumns(S, plan, mins, o)
  local W, H = S.x2 - S.x, S.y2 - S.y
  local items = {}
  for _, p in ipairs(plan) do items[#items + 1] = p end
  table.sort(items, function(a, b)
    local ca, cb = a.x + a.w / 2, b.x + b.w / 2
    if math.abs(ca - cb) > 2 then return ca < cb end
    return a.y < b.y
  end)
  local function wMin(p) local m = mins[p.id] return math.min((m and m.w) or o.minSide, W) end
  local function hMin(p) local m = mins[p.id] return (m and m.h) or o.minSide end
  local n = #items
  -- 2^(n-1) ways to try: past a dozen windows on one screen, keep the plan as it is
  if n > 12 then return nil end
  -- in the plan, does item i share its column with item i + 1?
  local together = {}
  for i = 1, n - 1 do together[i] = items[i].x == items[i + 1].x and items[i].w == items[i + 1].w end
  local best, bestCols, bestCost
  local least, leastOver, leastCost
  for mask = 0, 2 ^ (n - 1) - 1 do
    -- bit i set: a new column starts after item i
    local cols, cur = {}, { items[1] }
    for i = 2, n do
      if math.floor(mask / 2 ^ (i - 2)) % 2 == 1 then cols[#cols + 1] = cur; cur = {} end
      cur[#cur + 1] = items[i]
    end
    cols[#cols + 1] = cur
    local totalW, ok, cost = 0, true, 0
    for i = 1, n - 1 do
      if (math.floor(mask / 2 ^ (i - 1)) % 2 == 0) ~= together[i] then cost = cost + 1 end
    end
    for _, c in ipairs(cols) do
      local mw, mh = 0, 0
      for _, p in ipairs(c) do mw = math.max(mw, wMin(p)); mh = mh + hMin(p) end
      if mh > H then ok = false end
      totalW = totalW + mw
    end
    if ok and totalW <= W and (best == nil or cost < bestCost or (cost == bestCost and #cols > bestCols)) then
      best, bestCols, bestCost = cols, #cols, cost
    end
    -- when nothing fits, the arrangement that overflows least, so windows overlap as little as possible
    local over = math.max(0, totalW - W)
    for _, c in ipairs(cols) do
      local mh = 0
      for _, p in ipairs(c) do mh = mh + hMin(p) end
      over = over + math.max(0, mh - H)
    end
    if leastOver == nil or over < leastOver or (over == leastOver and cost < leastCost) then
      least, leastOver, leastCost = cols, over, cost
    end
  end
  best = best or least
  -- widths: each column its minimum plus a share of what is left, in proportion to the plan
  local mw, weight, sumW, free = {}, {}, 0, W
  for i, c in ipairs(best) do
    mw[i], weight[i] = 0, 0
    for _, p in ipairs(c) do mw[i] = math.max(mw[i], wMin(p)); weight[i] = math.max(weight[i], p.w) end
    sumW, free = sumW + weight[i], free - mw[i]
  end
  local edges, x = { S.x }, S.x
  for i = 1, #best do
    x = (i == #best) and S.x2 or (x + mw[i] + math.floor(free * weight[i] / sumW))
    edges[i + 1] = x
  end
  for i = 2, #best do
    local lo, hi = edges[i - 1] + mw[i - 1], edges[i + 1] - mw[i]
    local pick, d = edges[i], math.huge
    for _, f in ipairs(o.fractions) do
      local v = S.x + round(f * W)
      if v >= lo and v <= hi and math.abs(v - edges[i]) < d then pick, d = v, math.abs(v - edges[i]) end
    end
    edges[i] = pick
  end
  local out = {}
  for i, c in ipairs(best) do
    table.sort(c, function(a, b) return a.y < b.y end)
    local mh = {}
    for k, p in ipairs(c) do mh[k] = hMin(p) end
    local hs_ = shares(H, mh)
    -- taller than the screen at their minimums: they overlap by equal amounts, never past the bottom
    local sum = 0
    for _, h in ipairs(hs_) do sum = sum + h end
    local squeeze = (#hs_ > 1 and sum > H) and (sum - H) / (#hs_ - 1) or 0
    local y = S.y
    for k, h in ipairs(hs_) do
      h = math.min(h, H)
      out[c[k].id] = { x = edges[i], y = round(y), w = edges[i + 1] - edges[i], h = h }
      y = y + h - squeeze
    end
  end
  local result = { fitted = true }
  for _, p in ipairs(plan) do local r = out[p.id]; result[#result + 1] = { id = p.id, x = r.x, y = r.y, w = r.w, h = r.h } end
  return result
end

-- True when a plan hides part of a window under another, leaves the screen, or gives a window
-- less than the minimum size its app accepts.
local function broken(S, plan, mins)
  local tol = 4
  for i, a in ipairs(plan) do
    local m = mins[a.id] or {}
    if a.w < (m.w or 0) - tol or a.h < (m.h or 0) - tol then return true end
    if a.x < S.x - tol or a.y < S.y - tol or a.x + a.w > S.x2 + tol or a.y + a.h > S.y2 + tol then return true end
    for j = i + 1, #plan do
      local b = plan[j]
      local ow = math.min(a.x + a.w, b.x + b.w) - math.max(a.x, b.x)
      local oh = math.min(a.y + a.h, b.y + b.h) - math.max(a.y, b.y)
      if ow > tol and oh > tol then return true end
    end
  end
  return false
end

-- screen: {x, y, w, h}. wins: { {id=..., x=, y=, w=, h=, minW=, minH=, keep=}, ... } front-most
-- first; minW/minH are optional, the smallest size the app accepted so far; keep tidies the window
-- whatever its size.
-- rigid: set of ids whose app refused the size last time. Returns { {id=, x=, y=, w=, h=}, ... }
-- back-most first, with `fitted = true` when the columns had to stack to respect minimum sizes.
function M.planScreen(screen, wins, rigid, opts)
  local mins, any = {}, false
  for _, w in ipairs(wins) do
    if (w.minW or 0) > 0 or (w.minH or 0) > 0 then mins[w.id] = { w = w.minW, h = w.minH }; any = true end
  end
  local plan = M.layout(screen, wins, rigid, opts)
  if not any then return plan end
  local S = R(screen.x, screen.y, screen.w, screen.h)
  if not broken(S, plan, mins) then return plan end
  local fitted = fitColumns(S, M.layout(screen, wins, nil, opts), mins, merge(opts))
  if not fitted then return plan end   -- the minimums cannot fit this screen in any arrangement
  -- one normal pass over the fitted layout puts its edges where a second press would, so pressing
  -- again changes nothing
  local again = {}
  for i = #fitted, 1, -1 do again[#again + 1] = fitted[i] end
  local settled = M.layout(screen, again, nil, opts)
  if #settled ~= #fitted or broken(S, settled, mins) then return fitted end
  settled.fitted = true
  return settled
end

function M.layout(screen, wins, rigid, opts)
  local o = merge(opts)
  local S = R(screen.x, screen.y, screen.w, screen.h)
  local items = {}
  for _, w in ipairs(wins) do
    local r = R(w.x, w.y, w.w, w.h)
    -- keep: a window Snug tidied before stays tidied even when it is now small (Snug may have
    -- made it small to fit eleven windows on a laptop)
    if w.keep or area(r) >= o.minArea * area(S) then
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
