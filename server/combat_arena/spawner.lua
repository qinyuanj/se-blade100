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
local cos = math.cos
local sin = math.sin
local TWO_PI = math.pi * 2.0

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
local ICE_SPAWN_MAX_ATTEMPTS = Config.ICE_SPAWN_MAX_ATTEMPTS

local OUTER_MIN_R_SQ = SpatialTopology.OUTER_RING.minRadius * SpatialTopology.OUTER_RING.minRadius
local OUTER_MAX_R_SQ = SpatialTopology.OUTER_RING.maxRadius * SpatialTopology.OUTER_RING.maxRadius
local CORRIDOR_HALF_WIDTH = SpatialTopology.CROSS_CORRIDORS.halfWidth
local CORRIDOR_INNER = SpatialTopology.CROSS_CORRIDORS.innerClear
local CORRIDOR_OUTER = SpatialTopology.CROSS_CORRIDORS.outerExtent

-- 展平的三层策展 POI 锚点池（L2 -> L1 -> L0）
local ALL_POI_ANCHORS = {}
do
  local layers = { "L2", "L1", "L0" }
  for li = 1, #layers do
    local list = SpatialTopology.POI_ANCHORS[layers[li]]
    if list then
      for i = 1, #list do
        ALL_POI_ANCHORS[#ALL_POI_ANCHORS + 1] = list[i]
      end
    end
  end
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
  local u = clamp01(randFn())
  local ang = clamp01(randFn()) * TWO_PI
  local r = sqrt(OUTER_MIN_R_SQ + u * (OUTER_MAX_R_SQ - OUTER_MIN_R_SQ))
  return cos(ang) * r, sin(ang) * r
end

local function sample_cross_corridor_xz(randFn)
  local arm = floor(clamp01(randFn()) * 4)
  local along = CORRIDOR_INNER + clamp01(randFn()) * (CORRIDOR_OUTER - CORRIDOR_INNER)
  local across = (clamp01(randFn()) * 2.0 - 1.0) * CORRIDOR_HALF_WIDTH
  if arm == 0 then
    return across, -along
  elseif arm == 1 then
    return across, along
  elseif arm == 2 then
    return -along, across
  end
  return along, across
end

local function sample_safe_l0_xz(randFn, pad)
  for _ = 1, 16 do
    local cx, cz
    if clamp01(randFn()) < 0.70 then
      cx, cz = sample_outer_ring_xz(randFn)
    else
      cx, cz = sample_cross_corridor_xz(randFn)
    end
    if abs(cx) <= SAFE_HALF_EXTENT and abs(cz) <= SAFE_HALF_EXTENT
      and not SpatialTopology.is_point_blocked(cx, L0_Y, cz, pad)
    then
      return cx, cz
    end
  end
  -- 兜底：全图 L0 无障碍点
  for _ = 1, 16 do
    local cx = -SAFE_HALF_EXTENT + clamp01(randFn()) * SAFE_SPAN
    local cz = -SAFE_HALF_EXTENT + clamp01(randFn()) * SAFE_SPAN
    if not SpatialTopology.is_point_blocked(cx, L0_Y, cz, pad) then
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

local function is_valid_ice_spot(x, y, z, existingBlocks, alivePositions, nPlayers)
  if SpatialTopology.is_point_blocked(x, y, z, ICE_OBSTACLE_PAD) then
    return false
  end

  for i = 1, nPlayers do
    local pos = alivePositions[i]
    if abs((pos.y or L0_Y) - y) <= MAX_HEIGHT_DIFF then
      local dx = pos.x - x
      local dz = pos.z - z
      if dx * dx + dz * dz < ICE_MIN_PLAYER_DIST_SQ then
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

function Spawner.pick_poi_ice_anchor(existingBlocks, alivePositions, randFn)
  local nPlayers = alivePositions and #alivePositions or 0
  local available = nil
  local totalWeight = 0.0

  for i = 1, #ALL_POI_ANCHORS do
    local anchor = ALL_POI_ANCHORS[i]
    if is_valid_ice_spot(anchor.x, anchor.y, anchor.z, existingBlocks, alivePositions, nPlayers) then
      if not available then
        available = { anchor }
      else
        available[#available + 1] = anchor
      end
      totalWeight = totalWeight + (anchor.weight or 1.0)
    end
  end

  if not available then
    return nil
  end

  local r = clamp01(randFn()) * totalWeight
  local acc = 0.0
  for i = 1, #available do
    local anchor = available[i]
    acc = acc + (anchor.weight or 1.0)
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

function Spawner.roll_ice_drop(iceKind, randFn, anchor)
  local pool
  if iceKind == ICE_KIND_RARE and anchor and (anchor.layer or 0) >= 1 and Config.ICE_DROP_POOLS.rare_high then
    pool = Config.ICE_DROP_POOLS.rare_high
  else
    pool = Config.ICE_DROP_POOLS[iceKind] or Config.ICE_DROP_POOLS.normal
  end
  return pick_weighted(pool, randFn)
end

return Spawner
