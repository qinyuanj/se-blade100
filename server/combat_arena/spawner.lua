local Config = require("common.kernel.api").Config
local SpatialTopology = require("common.kernel.api").SpatialTopology
local Stats = require("common.kernel.api").Stats

local Spawner = {}

local abs = math.abs
local max = math.max
local min = math.min
local ceil = math.ceil
local floor = math.floor
local sqrt = math.sqrt
local huge = math.huge
local TIME_EPS = 1e-9

local SAFE_HALF_EXTENT = Config.SAFE_HALF_EXTENT
local SAFE_SPAN = SAFE_HALF_EXTENT * 2.0
local L0_Y = SpatialTopology.L0_Y
local MAX_HEIGHT_DIFF = Config.MAX_HEIGHT_DIFF
local SPAWN_SAFE_MIN_DIST_SQ = Config.SPAWN_SAFE_MIN_DIST * Config.SPAWN_SAFE_MIN_DIST
local SPAWN_SAMPLE_COUNT = Config.SPAWN_SAMPLE_COUNT
local SPAWN_OBSTACLE_PAD = Config.SPAWN_OBSTACLE_PAD or 1.8
local ICE_OBSTACLE_PAD = Config.ICE_OBSTACLE_PAD or 2.0
local ICE_TARGET_BASE = Config.ICE_TARGET_BASE
local ICE_TARGET_PER_PLAYER = Config.ICE_TARGET_PER_PLAYER
local ICE_TARGET_MIN = Config.ICE_TARGET_MIN
local ICE_TARGET_MAX = Config.ICE_TARGET_MAX
local ICE_REFILL_MIN = Config.ICE_REFILL_MIN
local ICE_REFILL_RATIO = Config.ICE_REFILL_RATIO
local ICE_NORMAL_PROB = Config.ICE_NORMAL_PROB
local ICE_POI_L1_RARE_PROB = Config.ICE_POI_L1_RARE_PROB or 0.55
local ICE_POI_L2_RARE_PROB = Config.ICE_POI_L2_RARE_PROB or 0.85
local ICE_KIND_NORMAL = Config.ICE_KIND.NORMAL
local ICE_KIND_RARE = Config.ICE_KIND.RARE
local ICE_MIN_BLOCK_DIST_SQ = Config.ICE_MIN_BLOCK_DIST * Config.ICE_MIN_BLOCK_DIST
local ICE_MIN_PLAYER_DIST_SQ = Config.ICE_MIN_PLAYER_DIST * Config.ICE_MIN_PLAYER_DIST
local ICE_POI_MIN_PLAYER_DIST = Config.ICE_POI_MIN_PLAYER_DIST or 14.0
local ICE_POI_MIN_PLAYER_DIST_SQ = ICE_POI_MIN_PLAYER_DIST * ICE_POI_MIN_PLAYER_DIST
local ICE_POI_ZONE_RECENT_SEC = Config.ICE_POI_ZONE_RECENT_SEC or 15.0
local ICE_POI_ZONE_RECENT_WEIGHT = Config.ICE_POI_ZONE_RECENT_WEIGHT or 0.25
local ICE_SPAWN_MAX_ATTEMPTS = Config.ICE_SPAWN_MAX_ATTEMPTS

local HARD_CC_SET = {
  [Config.HELD_ITEM.SNOWBALL] = true,
  [Config.HELD_ITEM.FLASHBANG] = true,
}

local ALL_POI_ANCHORS = {}
do
  local layers = { "L2", "L1", "L0" }
  for li = 1, #layers do
    local list = SpatialTopology.POI_ANCHORS[layers[li]]
    if list then
      for i = 1, #list do
        local src = list[i]
        local idx = #ALL_POI_ANCHORS + 1
        ALL_POI_ANCHORS[idx] = {
          anchorIdx = idx,
          x = src.x,
          y = src.y,
          z = src.z,
          layer = src.layer,
          zone = src.zone,
          weight = src.weight,
          scarce = src.scarce,
        }
      end
    end
  end
end

function Spawner.find_poi_anchor(x, y, z)
  local yy = y or L0_Y
  for i = 1, #ALL_POI_ANCHORS do
    local a = ALL_POI_ANCHORS[i]
    if abs(a.x - x) <= 0.25 and abs(a.z - z) <= 0.25 and abs(a.y - yy) <= 0.5 then
      return a
    end
  end
  return nil
end

local function clamp01(r)
  if r == nil or r < 0.0 then
    return 0.0
  end
  if r >= 1.0 then
    return 1.0 - 1e-12
  end
  return r
end

local function sample_outer_ring_xz(randFn)
  return SpatialTopology.sample_outer_ring_xz(randFn(), randFn())
end

local function sample_cross_corridor_xz(randFn)
  return SpatialTopology.sample_cross_corridor_xz(randFn(), randFn(), randFn(), randFn())
end

local function sample_safe_l0_xz(randFn, pad)
  for _ = 1, 24 do
    local cx, cz
    if clamp01(randFn()) < 0.70 then
      cx, cz = sample_outer_ring_xz(randFn)
    else
      cx, cz = sample_cross_corridor_xz(randFn)
    end
    if abs(cx) <= SAFE_HALF_EXTENT and abs(cz) <= SAFE_HALF_EXTENT
      and not SpatialTopology.is_spawn_point_blocked(cx, cz, pad)
    then
      return cx, cz
    end
  end
  for _ = 1, 32 do
    local cx = -SAFE_HALF_EXTENT + clamp01(randFn()) * SAFE_SPAN
    local cz = -SAFE_HALF_EXTENT + clamp01(randFn()) * SAFE_SPAN
    if not SpatialTopology.is_spawn_point_blocked(cx, cz, pad) then
      return cx, cz
    end
  end
  return 0.0, -45.0
end

function Spawner.pick_spawn_position(alivePositions, randFn)
  local nAlive = alivePositions and #alivePositions or 0
  if nAlive == 0 then
    local x, z = sample_safe_l0_xz(randFn, SPAWN_OBSTACLE_PAD)
    return x, L0_Y, z
  end

  local bestX, bestZ = nil, nil
  local bestDistSq = -1

  for i = 1, SPAWN_SAMPLE_COUNT do
    local cx, cz = sample_safe_l0_xz(randFn, SPAWN_OBSTACLE_PAD)
    local minD2 = nil
    local pruned = false
    for j = 1, nAlive do
      local pos = alivePositions[j]
      local dx = pos.x - cx
      local dz = pos.z - cz
      local d2 = dx * dx + dz * dz
      if minD2 == nil or d2 < minD2 then
        minD2 = d2
        if i > 1 and d2 <= bestDistSq then
          pruned = true
          break
        end
      end
    end
    if not pruned then
      local d2 = minD2 or 0
      if i == 1 and d2 >= SPAWN_SAFE_MIN_DIST_SQ then
        return cx, L0_Y, cz
      end
      if d2 > bestDistSq then
        bestDistSq = d2
        bestX = cx
        bestZ = cz
      end
    end
  end

  return bestX, L0_Y, bestZ
end

function Spawner.target_ice_count(playerCount)
  local p = max(0, playerCount or 0)
  local raw = Stats.round(ICE_TARGET_BASE + ICE_TARGET_PER_PLAYER * p)
  return Stats.clamp(raw, ICE_TARGET_MIN, ICE_TARGET_MAX)
end

function Spawner.refill_quota(currentCount, targetCount)
  local cur = currentCount or 0
  local target = targetCount or 0
  if cur >= target then
    return 0
  end
  local deficit = target - cur
  local batch = max(ICE_REFILL_MIN, ceil(deficit * ICE_REFILL_RATIO))
  return min(deficit, batch)
end

function Spawner.roll_ice_kind(randFn, anchor)
  local r = clamp01(randFn())
  if anchor then
    if anchor.scarce or (anchor.layer or 0) >= 2 then
      return (r < ICE_POI_L2_RARE_PROB) and ICE_KIND_RARE or ICE_KIND_NORMAL
    elseif (anchor.layer or 0) == 1 then
      return (r < ICE_POI_L1_RARE_PROB) and ICE_KIND_RARE or ICE_KIND_NORMAL
    end
  end
  if r < ICE_NORMAL_PROB then
    return ICE_KIND_NORMAL
  end
  return ICE_KIND_RARE
end

local function pick_weighted(entries, randFn)
  local n = #entries
  local totalWeight = 0
  for i = 1, n do
    totalWeight = totalWeight + (entries[i].weight or 1)
  end
  local r = clamp01(randFn()) * totalWeight
  local acc = 0
  for i = 1, n do
    local item = entries[i]
    acc = acc + (item.weight or 1)
    if r < acc then
      return { kind = item.kind, id = item.id, type = item.type }
    end
  end
  local last = entries[n]
  return { kind = last.kind, id = last.id, type = last.type }
end

local function is_valid_ice_spot(x, y, z, existingBlocks, alivePositions, nPlayers, minPlayerDistSq)
  if SpatialTopology.is_point_blocked(x, y, z, ICE_OBSTACLE_PAD) then
    return false
  end

  local playerDistSq = minPlayerDistSq or ICE_MIN_PLAYER_DIST_SQ
  for i = 1, nPlayers do
    local pos = alivePositions[i]
    if abs((pos.y or L0_Y) - y) <= MAX_HEIGHT_DIFF then
      local dx = pos.x - x
      local dz = pos.z - z
      if dx * dx + dz * dz < playerDistSq then
        return false
      end
    end
  end

  if existingBlocks then
    for _, block in pairs(existingBlocks) do
      if abs((block.y or L0_Y) - y) <= MAX_HEIGHT_DIFF then
        local dx = block.x - x
        local dz = block.z - z
        if dx * dx + dz * dz < ICE_MIN_BLOCK_DIST_SQ then
          return false
        end
      end
    end
  end
  return true
end

function Spawner.pick_poi_ice_anchor(existingBlocks, alivePositions, randFn, poiState)
  local nPlayers = alivePositions and #alivePositions or 0
  local available = nil
  local weights = nil
  local totalWeight = 0.0

  local now = poiState and poiState.now or nil
  local cooldownUntilMap = poiState and poiState.poiCooldownUntil or nil
  local zoneRecentMap = poiState and poiState.zoneRecentBrokenAt or nil
  local lastBrokenPos = poiState and poiState.lastBrokenPos or nil

  for i = 1, #ALL_POI_ANCHORS do
    local anchor = ALL_POI_ANCHORS[i]
    local onCooldown = false
    if now ~= nil and cooldownUntilMap ~= nil then
      local cdUntil = cooldownUntilMap[anchor.anchorIdx]
      if cdUntil ~= nil and cdUntil > (now + TIME_EPS) then
        onCooldown = true
      end
    end
    if not onCooldown
      and is_valid_ice_spot(anchor.x, anchor.y, anchor.z, existingBlocks, alivePositions, nPlayers, ICE_POI_MIN_PLAYER_DIST_SQ)
    then
      local w = anchor.weight or 1.0
      if now ~= nil and zoneRecentMap ~= nil and anchor.zone ~= nil then
        local recentAt = zoneRecentMap[anchor.zone]
        if recentAt ~= nil and (now - recentAt) >= -TIME_EPS and (now - recentAt) < ICE_POI_ZONE_RECENT_SEC then
          w = w * ICE_POI_ZONE_RECENT_WEIGHT
        end
      end
      if lastBrokenPos ~= nil then
        local dx = anchor.x - lastBrokenPos.x
        local dz = anchor.z - lastBrokenPos.z
        local dist = sqrt(dx * dx + dz * dz)
        local distFactor = dist / 40.0
        if distFactor < 0.35 then
          distFactor = 0.35
        elseif distFactor > 1.80 then
          distFactor = 1.80
        end
        w = w * distFactor
      end
      if not available then
        available = { anchor }
        weights = { w }
      else
        available[#available + 1] = anchor
        weights[#weights + 1] = w
      end
      totalWeight = totalWeight + w
    end
  end

  if not available then
    return nil
  end

  local r = clamp01(randFn()) * totalWeight
  local acc = 0.0
  for i = 1, #available do
    local anchor = available[i]
    acc = acc + weights[i]
    if r < acc then
      return anchor.x, anchor.y, anchor.z, anchor
    end
  end
  local last = available[#available]
  return last.x, last.y, last.z, last
end

function Spawner.pick_ice_position(existingBlocks, alivePositions, randFn)
  local nPlayers = alivePositions and #alivePositions or 0
  for _ = 1, ICE_SPAWN_MAX_ATTEMPTS do
    local cx, cz = sample_safe_l0_xz(randFn, ICE_OBSTACLE_PAD)
    if is_valid_ice_spot(cx, L0_Y, cz, existingBlocks, alivePositions, nPlayers) then
      return cx, L0_Y, cz
    end
  end
  return nil
end

local function resolve_pool_key(iceKind, anchor)
  if iceKind == ICE_KIND_RARE and anchor and (anchor.layer or 0) >= 1 and Config.ICE_DROP_POOLS.rare_high then
    return "rare_high"
  end
  return (Config.ICE_DROP_POOLS[iceKind] and iceKind) or "normal"
end

local function roll_category_stateless(pool, randFn)
  local cw = pool.categoryWeights
  local upW = (cw and cw.upgrade) or 0
  local heldW = (cw and cw.held) or 0
  local totalW = upW + heldW
  if totalW <= 0 then
    return (#pool.upgrades > 0) and "upgrade" or "held"
  end
  local r = clamp01(randFn())
  if r * totalW < upW and #pool.upgrades > 0 then
    return "upgrade"
  end
  if #pool.held > 0 then
    return "held"
  end
  return "upgrade"
end

function Spawner.roll_ice_drop(iceKind, randFn, anchor)
  local poolKey = resolve_pool_key(iceKind, anchor)
  local pool = Config.ICE_DROP_POOLS[poolKey] or Config.ICE_DROP_POOLS.normal
  local category = roll_category_stateless(pool, randFn)
  local entries = (category == "upgrade") and pool.upgrades or pool.held
  return pick_weighted(entries, randFn)
end

function Spawner.compute_held_quotas(targetIceCount)
  local target = max(1, targetIceCount or ICE_TARGET_MIN)
  local expectedTotal = target * (Config.ICE_HELD_STOCK_RATIO or 0.25)
  local shares = Config.ICE_HELD_TARGET_SHARE
  local minFactor = Config.ICE_HELD_MIN_FACTOR or 0.88
  local nomFactor = Config.ICE_HELD_NOMINAL_FACTOR or 1.10
  local minQuota = {}
  local nominalQuota = {}
  local order = Config.HELD_ITEM_ORDER
  for i = 1, #order do
    local itemId = order[i]
    local expected = expectedTotal * ((shares and shares[itemId]) or 0.25)
    local lo = max(1, min(max(1, floor(expected)), floor(expected * minFactor + 0.5)))
    local hi = max(lo + 1, floor(expected * nomFactor + 0.5))
    minQuota[itemId] = lo
    nominalQuota[itemId] = hi
  end
  return minQuota, nominalQuota
end

function Spawner.new_drop_bag()
  return {
    pools = {},
    lastHeldId = nil,
    upgradeStreak = 0,
    nonCcHeldStreak = 0,
  }
end

local function gcd(a, b)
  a = abs(floor(a or 0))
  b = abs(floor(b or 0))
  while b ~= 0 do
    a, b = b, a % b
  end
  return (a > 0) and a or 1
end

local function shuffle_array(arr, randFn)
  local n = #arr
  for i = n, 2, -1 do
    local j = 1 + floor(clamp01(randFn()) * i)
    if j > i then
      j = i
    end
    arr[i], arr[j] = arr[j], arr[i]
  end
end

local function can_replace_held_with_upgrade(bag, idx)
  local leftUp = 0
  for k = idx - 1, 1, -1 do
    if bag[k] ~= "upgrade" then
      break
    end
    leftUp = leftUp + 1
  end
  local rightUp = 0
  for k = idx + 1, #bag do
    if bag[k] ~= "upgrade" then
      break
    end
    rightUp = rightUp + 1
  end
  return (leftUp + 1 + rightUp) <= 5
end

local function build_category_bag(pool, randFn, forceHeldFirst)
  local cw = pool.categoryWeights
  local upW = max(0, floor((cw and cw.upgrade) or 0))
  local heldW = max(0, floor((cw and cw.held) or 0))
  local g = gcd(upW, heldW)
  local upN = floor(upW / g)
  local heldN = floor(heldW / g)
  local bag = {}
  for _ = 1, upN do
    bag[#bag + 1] = "upgrade"
  end
  for _ = 1, heldN do
    bag[#bag + 1] = "held"
  end
  if #bag == 0 then
    bag[1] = (#pool.upgrades > 0) and "upgrade" or "held"
  elseif #bag > 1 then
    shuffle_array(bag, randFn)
    if forceHeldFirst and bag[1] ~= "held" then
      for j = 2, #bag do
        if bag[j] == "held" then
          bag[1], bag[j] = bag[j], bag[1]
          break
        end
      end
    end
    -- 限制单袋内连续 upgrade 的最长干旱期（<=5），在不改变袋内精确计数的前提下用 held 置换打断
    local upRun = 0
    local fallbackStart = forceHeldFirst and 2 or 1
    for i = 1, #bag do
      if bag[i] == "upgrade" then
        upRun = upRun + 1
        if upRun > 5 then
          local swapIdx = nil
          for j = i + 1, #bag do
            if bag[j] == "held" then
              swapIdx = j
              break
            end
          end
          if not swapIdx then
            for j = fallbackStart, i - 1 do
              if bag[j] == "held" and can_replace_held_with_upgrade(bag, j) then
                swapIdx = j
                break
              end
            end
          end
          if swapIdx then
            bag[i], bag[swapIdx] = bag[swapIdx], bag[i]
            upRun = 0
          end
        end
      else
        upRun = 0
      end
    end
  end
  return bag
end

local function build_held_bag(heldEntries, lastHeldId, randFn)
  local n = #heldEntries
  local g = 0
  for i = 1, n do
    local w = max(0, floor(heldEntries[i].weight or 1))
    if w > 0 then
      g = (g == 0) and w or gcd(g, w)
    end
  end
  if g <= 0 then
    g = 1
  end
  local bag = {}
  for i = 1, n do
    local entry = heldEntries[i]
    local cnt = max(0, floor(floor(entry.weight or 1) / g))
    for _ = 1, cnt do
      bag[#bag + 1] = { kind = entry.kind or "held", id = entry.id, type = entry.type }
    end
  end
  if #bag == 0 and n > 0 then
    for i = 1, n do
      local entry = heldEntries[i]
      bag[#bag + 1] = { kind = entry.kind or "held", id = entry.id, type = entry.type }
    end
  end
  if #bag > 1 then
    shuffle_array(bag, randFn)
    if lastHeldId ~= nil and bag[1].id == lastHeldId then
      local diffIndices = {}
      for j = 2, #bag do
        if bag[j].id ~= lastHeldId then
          diffIndices[#diffIndices + 1] = j
        end
      end
      if #diffIndices > 0 then
        local pickPos = 1 + floor(clamp01(randFn()) * #diffIndices)
        if pickPos > #diffIndices then
          pickPos = #diffIndices
        end
        local j = diffIndices[pickPos]
        bag[1], bag[j] = bag[j], bag[1]
      end
    end
  end
  return bag
end

local function is_in_held_pool(heldEntries, id)
  for i = 1, #heldEntries do
    if heldEntries[i].id == id then
      return true
    end
  end
  return false
end

local function record_held_pick(bagState, id)
  bagState.lastHeldId = id
  bagState.nonCcHeldStreak = HARD_CC_SET[id] and 0 or ((bagState.nonCcHeldStreak or 0) + 1)
end

local function consume_held_at(bagState, pState, pickIdx)
  local heldBag = pState.heldBag
  local cursor = pState.heldCursor
  if pickIdx ~= cursor then
    heldBag[cursor], heldBag[pickIdx] = heldBag[pickIdx], heldBag[cursor]
  end
  local chosen = heldBag[cursor]
  pState.heldCursor = cursor + 1
  record_held_pick(bagState, chosen.id)
  return { kind = chosen.kind or "held", id = chosen.id, type = chosen.type }
end

local function find_held_in_remaining(heldBag, cursor, wantedId)
  for idx = cursor, #heldBag do
    if heldBag[idx].id == wantedId then
      return idx
    end
  end
  return nil
end

local function pick_held_from_stock(bagState, pState, pool, stockCtx)
  local counts = stockCtx.counts or {}
  local minQuota = stockCtx.minQuota or {}
  local nominalQuota = stockCtx.nominalQuota or {}
  local lastHeldId = bagState.lastHeldId
  local preferCc = (bagState.nonCcHeldStreak or 0) >= 2
  local heldEntries = pool.held
  local heldBag = pState.heldBag
  local cursor = pState.heldCursor
  local order = Config.HELD_ITEM_ORDER

  -- 1. 缺额优先：低于 minQuota 且存在当前池中，按相对缺额降序，避开上一件后按强控防干旱与 HELD_ITEM_ORDER 决胜
  local bestDeficitId = nil
  local bestDeficitRatio = -1
  for i = 1, #order do
    local id = order[i]
    local minQ = minQuota[id] or 0
    local cnt = counts[id] or 0
    if minQ > 0 and cnt < minQ and is_in_held_pool(heldEntries, id) then
      local ratio = (minQ - cnt) / minQ
      if ratio > bestDeficitRatio + 1e-12 then
        bestDeficitRatio = ratio
        bestDeficitId = id
      elseif abs(ratio - bestDeficitRatio) <= 1e-12 then
        local bestNotLast = (bestDeficitId ~= lastHeldId)
        local candNotLast = (id ~= lastHeldId)
        if candNotLast and not bestNotLast then
          bestDeficitId = id
        elseif preferCc and candNotLast and bestNotLast and HARD_CC_SET[id] and not HARD_CC_SET[bestDeficitId] then
          bestDeficitId = id
        end
      end
    end
  end
  if bestDeficitId ~= nil then
    local foundIdx = find_held_in_remaining(heldBag, cursor, bestDeficitId)
    if foundIdx ~= nil then
      return consume_held_at(bagState, pState, foundIdx)
    end
    record_held_pick(bagState, bestDeficitId)
    return { kind = "held", id = bestDeficitId }
  end

  -- 2. Nominal 准入检查 + 强控防干旱 + 跨步避重复
  if preferCc then
    for idx = cursor, #heldBag do
      local id = heldBag[idx].id
      if HARD_CC_SET[id] and (counts[id] or 0) < (nominalQuota[id] or huge) and id ~= lastHeldId then
        return consume_held_at(bagState, pState, idx)
      end
    end
    for idx = cursor, #heldBag do
      local id = heldBag[idx].id
      if HARD_CC_SET[id] and (counts[id] or 0) < (nominalQuota[id] or huge) then
        return consume_held_at(bagState, pState, idx)
      end
    end
  end
  for idx = cursor, #heldBag do
    local id = heldBag[idx].id
    if (counts[id] or 0) < (nominalQuota[id] or huge) and id ~= lastHeldId then
      return consume_held_at(bagState, pState, idx)
    end
  end
  for idx = cursor, #heldBag do
    local id = heldBag[idx].id
    if (counts[id] or 0) < (nominalQuota[id] or huge) then
      return consume_held_at(bagState, pState, idx)
    end
  end

  -- Pass 3: 余袋全达 nominal 时，从序列表挑仍低于 nominal 且填充率最低者（不消耗余袋）
  local bestNomId = nil
  local bestFillRatio = huge
  for i = 1, #order do
    local id = order[i]
    local nomQ = nominalQuota[id] or huge
    local cnt = counts[id] or 0
    if cnt < nomQ and is_in_held_pool(heldEntries, id) then
      local fillRatio = (nomQ < huge) and (cnt / nomQ) or 0.0
      if fillRatio < bestFillRatio - 1e-12 then
        bestFillRatio = fillRatio
        bestNomId = id
      elseif abs(fillRatio - bestFillRatio) <= 1e-12 and bestNomId == lastHeldId and id ~= lastHeldId then
        bestNomId = id
      end
    end
  end
  if bestNomId ~= nil then
    record_held_pick(bagState, bestNomId)
    return { kind = "held", id = bestNomId }
  end

  -- Pass 4: 全员已达 nominal，仍优先取余袋中与上次不同的条目
  for idx = cursor, #heldBag do
    if heldBag[idx].id ~= lastHeldId then
      return consume_held_at(bagState, pState, idx)
    end
  end
  return consume_held_at(bagState, pState, cursor)
end

function Spawner.roll_ice_drop_stateful(bagState, iceKind, randFn, anchor, stockCtx)
  if bagState == nil then
    return Spawner.roll_ice_drop(iceKind, randFn, anchor)
  end

  local poolKey = resolve_pool_key(iceKind, anchor)
  local pool = Config.ICE_DROP_POOLS[poolKey] or Config.ICE_DROP_POOLS.normal
  local pState = bagState.pools[poolKey]
  if not pState then
    pState = {
      categoryBag = {},
      categoryCursor = 1,
      heldBag = {},
      heldCursor = 1,
    }
    bagState.pools[poolKey] = pState
  end

  local upStreak = bagState.upgradeStreak or 0
  if pState.categoryCursor > #pState.categoryBag then
    pState.categoryBag = build_category_bag(pool, randFn, upStreak >= 4)
    pState.categoryCursor = 1
  end
  local catBag = pState.categoryBag
  local catCursor = pState.categoryCursor
  if upStreak >= 5 and catBag[catCursor] ~= "held" then
    local swapIdx = nil
    local fallbackIdx = nil
    for j = catCursor + 1, #catBag do
      if catBag[j] == "held" then
        if not fallbackIdx then
          fallbackIdx = j
        end
        if can_replace_held_with_upgrade(catBag, j) then
          swapIdx = j
          break
        end
      end
    end
    swapIdx = swapIdx or fallbackIdx
    if swapIdx then
      catBag[catCursor], catBag[swapIdx] = catBag[swapIdx], catBag[catCursor]
    end
  end
  local category = catBag[catCursor]
  pState.categoryCursor = catCursor + 1
  bagState.upgradeStreak = (category == "upgrade") and (upStreak + 1) or 0

  if category == "upgrade" then
    return pick_weighted(pool.upgrades, randFn)
  end

  if pState.heldCursor > #pState.heldBag then
    pState.heldBag = build_held_bag(pool.held, bagState.lastHeldId, randFn)
    pState.heldCursor = 1
  end

  if stockCtx ~= nil then
    return pick_held_from_stock(bagState, pState, pool, stockCtx)
  end

  local heldBag = pState.heldBag
  local cursor = pState.heldCursor
  local lastHeldId = bagState.lastHeldId
  local preferCc = (bagState.nonCcHeldStreak or 0) >= 2
  if preferCc then
    for idx = cursor, #heldBag do
      local id = heldBag[idx].id
      if HARD_CC_SET[id] and id ~= lastHeldId then
        return consume_held_at(bagState, pState, idx)
      end
    end
    for idx = cursor, #heldBag do
      if HARD_CC_SET[heldBag[idx].id] then
        return consume_held_at(bagState, pState, idx)
      end
    end
  end
  for idx = cursor, #heldBag do
    if heldBag[idx].id ~= lastHeldId then
      return consume_held_at(bagState, pState, idx)
    end
  end
  return consume_held_at(bagState, pState, cursor)
end

return Spawner
