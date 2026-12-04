-- 安全区随机采样、防贴脸空降选点与动态冰封刷怪（R-040 ~ R-043）
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")
local Stats = require("common.blade100.stats")

local Spawner = {}

local function sample_safe_xz(randFn)
  local extent = Config.SAFE_HALF_EXTENT
  local span = extent * 2.0
  local rx = math.max(0.0, math.min(1.0, randFn()))
  local rz = math.max(0.0, math.min(1.0, randFn()))
  local x = -extent + rx * span
  local z = -extent + rz * span
  return x, z
end

local function nearest_enemy_dist_sq(x, z, alivePositions)
  local minD2 = nil
  for _, pos in ipairs(alivePositions) do
    local d2 = Geometry.xz_distance_sq(x, z, pos.x, pos.z)
    if minD2 == nil or d2 < minD2 then
      minD2 = d2
    end
  end
  return minD2
end

---从安全区 [-185, 185]^2 选取防贴脸出生坐标
function Spawner.pick_spawn_position(alivePositions, randFn)
  local y = Config.SPAWN_DEFAULT_Y
  if not alivePositions or #alivePositions == 0 then
    local x, z = sample_safe_xz(randFn)
    return x, y, z
  end

  local safeThresholdSq = Config.SPAWN_SAFE_MIN_DIST * Config.SPAWN_SAFE_MIN_DIST
  local bestX, bestZ = nil, nil
  local bestDistSq = -1

  for i = 1, Config.SPAWN_SAMPLE_COUNT do
    local cx, cz = sample_safe_xz(randFn)
    local d2 = nearest_enemy_dist_sq(cx, cz, alivePositions) or 0
    if i == 1 and d2 >= safeThresholdSq then
      return cx, y, cz
    end
    if d2 > bestDistSq then
      bestDistSq = d2
      bestX = cx
      bestZ = cz
    end
  end

  return bestX, y, bestZ
end

---根据当前在线人数计算动态冰封目标数量（R-043）
function Spawner.target_ice_count(playerCount)
  local p = math.max(0, playerCount or 0)
  local raw = Stats.round(Config.ICE_TARGET_BASE + Config.ICE_TARGET_PER_PLAYER * p)
  return Stats.clamp(raw, Config.ICE_TARGET_MIN, Config.ICE_TARGET_MAX)
end

---根据当前冰封数量与目标数量计算单次节流补刷数（R-043）
function Spawner.refill_quota(currentCount, targetCount)
  local cur = currentCount or 0
  local target = targetCount or 0
  if cur >= target then
    return 0
  end
  local deficit = target - cur
  local batch = math.max(Config.ICE_REFILL_MIN, math.ceil(deficit * Config.ICE_REFILL_RATIO))
  return math.min(deficit, batch)
end

---按 80%/20% 概率抽取冰封类型（R-042）
function Spawner.roll_ice_kind(randFn)
  local r = math.max(0.0, math.min(1.0 - 1e-12, randFn()))
  if r < Config.ICE_NORMAL_PROB then
    return Config.ICE_KIND.NORMAL
  end
  return Config.ICE_KIND.RARE
end

local function pick_weighted(entries, randFn)
  local totalWeight = 0
  for _, item in ipairs(entries) do
    totalWeight = totalWeight + (item.weight or 1)
  end
  local r = math.max(0.0, math.min(1.0 - 1e-12, randFn())) * totalWeight
  local acc = 0
  for _, item in ipairs(entries) do
    acc = acc + (item.weight or 1)
    if r < acc then
      return { kind = item.kind, id = item.id, type = item.type }
    end
  end
  local last = entries[#entries]
  return { kind = last.kind, id = last.id, type = last.type }
end

---校验候选冰封坐标是否满足与现有冰封 >= 6m、与存活玩家 >= 8m 的间距要求
local function is_valid_ice_spot(x, z, existingBlocks, alivePositions)
  local minBlockSq = Config.ICE_MIN_BLOCK_DIST * Config.ICE_MIN_BLOCK_DIST
  for _, block in pairs(existingBlocks) do
    if Geometry.xz_distance_sq(x, z, block.x, block.z) < minBlockSq then
      return false
    end
  end

  local minPlayerSq = Config.ICE_MIN_PLAYER_DIST * Config.ICE_MIN_PLAYER_DIST
  for _, pos in ipairs(alivePositions) do
    if Geometry.xz_distance_sq(x, z, pos.x, pos.z) < minPlayerSq then
      return false
    end
  end
  return true
end

---在安全区 [-185, 185]^2 内采样不重叠、不贴脸的冰封坐标（R-043）
function Spawner.pick_ice_position(existingBlocks, alivePositions, randFn)
  local y = Config.SPAWN_DEFAULT_Y
  local blocks = existingBlocks or {}
  local players = alivePositions or {}

  for _ = 1, Config.ICE_SPAWN_MAX_ATTEMPTS do
    local cx, cz = sample_safe_xz(randFn)
    if is_valid_ice_spot(cx, cz, blocks, players) then
      return cx, y, cz
    end
  end
  return nil
end

---按冰封类型从分层池中抽取掉落道具（R-042）
function Spawner.roll_ice_drop(iceKind, randFn)
  local pool = Config.ICE_DROP_POOLS[iceKind] or Config.ICE_DROP_POOLS.normal
  return pick_weighted(pool, randFn)
end

return Spawner
