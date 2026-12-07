-- 安全区随机采样、防贴脸空降选点与动态冰封刷怪（R-040 ~ R-043）
local Config = require("common.blade100.config")
local Stats = require("common.blade100.stats")
local LootDrop = require("common.blade100.loot_drop")

local Spawner = {}

local max = math.max
local min = math.min
local ceil = math.ceil

local SAFE_HALF_EXTENT = Config.SAFE_HALF_EXTENT
local SAFE_SPAN = SAFE_HALF_EXTENT * 2.0
local SPAWN_DEFAULT_Y = Config.SPAWN_DEFAULT_Y
local SPAWN_SAFE_MIN_DIST_SQ = Config.SPAWN_SAFE_MIN_DIST * Config.SPAWN_SAFE_MIN_DIST
local SPAWN_SAMPLE_COUNT = Config.SPAWN_SAMPLE_COUNT
local ICE_TARGET_BASE = Config.ICE_TARGET_BASE
local ICE_TARGET_PER_PLAYER = Config.ICE_TARGET_PER_PLAYER
local ICE_TARGET_MIN = Config.ICE_TARGET_MIN
local ICE_TARGET_MAX = Config.ICE_TARGET_MAX
local ICE_REFILL_MIN = Config.ICE_REFILL_MIN
local ICE_REFILL_RATIO = Config.ICE_REFILL_RATIO
local ICE_NORMAL_PROB = Config.ICE_NORMAL_PROB
local ICE_KIND_NORMAL = Config.ICE_KIND.NORMAL
local ICE_KIND_RARE = Config.ICE_KIND.RARE
local ICE_MIN_BLOCK_DIST_SQ = Config.ICE_MIN_BLOCK_DIST * Config.ICE_MIN_BLOCK_DIST
local ICE_MIN_PLAYER_DIST_SQ = Config.ICE_MIN_PLAYER_DIST * Config.ICE_MIN_PLAYER_DIST
local ICE_SPAWN_MAX_ATTEMPTS = Config.ICE_SPAWN_MAX_ATTEMPTS

local function sample_safe_xz(randFn)
  local rx = randFn()
  if rx < 0.0 then
    rx = 0.0
  elseif rx > 1.0 then
    rx = 1.0
  end
  local rz = randFn()
  if rz < 0.0 then
    rz = 0.0
  elseif rz > 1.0 then
    rz = 1.0
  end
  return -SAFE_HALF_EXTENT + rx * SAFE_SPAN, -SAFE_HALF_EXTENT + rz * SAFE_SPAN
end

---从安全区 [-185, 185]^2 选取防贴脸出生坐标
function Spawner.pick_spawn_position(alivePositions, randFn)
  local nAlive = alivePositions and #alivePositions or 0
  if nAlive == 0 then
    local x, z = sample_safe_xz(randFn)
    return x, SPAWN_DEFAULT_Y, z
  end

  local bestX, bestZ = nil, nil
  local bestDistSq = -1

  for i = 1, SPAWN_SAMPLE_COUNT do
    local cx, cz = sample_safe_xz(randFn)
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
        return cx, SPAWN_DEFAULT_Y, cz
      end
      if d2 > bestDistSq then
        bestDistSq = d2
        bestX = cx
        bestZ = cz
      end
    end
  end

  return bestX, SPAWN_DEFAULT_Y, bestZ
end

---根据当前在线人数计算动态冰封目标数量（R-043）
function Spawner.target_ice_count(playerCount)
  local p = max(0, playerCount or 0)
  local raw = Stats.round(ICE_TARGET_BASE + ICE_TARGET_PER_PLAYER * p)
  return Stats.clamp(raw, ICE_TARGET_MIN, ICE_TARGET_MAX)
end

---根据当前冰封数量与目标数量计算单次节流补刷数（R-043）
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

---按 80%/20% 概率抽取冰封类型（R-042）
function Spawner.roll_ice_kind(randFn)
  local r = max(0.0, min(1.0 - 1e-12, randFn()))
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
  local r = max(0.0, min(1.0 - 1e-12, randFn())) * totalWeight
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

---校验候选冰封坐标是否满足与现有冰封 >= 6m、与存活玩家 >= 8m 的间距要求
local function is_valid_ice_spot(x, z, existingBlocks, alivePositions, nPlayers)
  for i = 1, nPlayers do
    local pos = alivePositions[i]
    local dx = pos.x - x
    local dz = pos.z - z
    if dx * dx + dz * dz < ICE_MIN_PLAYER_DIST_SQ then
      return false
    end
  end

  if existingBlocks then
    for _, block in pairs(existingBlocks) do
      local dx = block.x - x
      local dz = block.z - z
      if dx * dx + dz * dz < ICE_MIN_BLOCK_DIST_SQ then
        return false
      end
    end
  end
  return true
end

---在安全区 [-185, 185]^2 内采样不重叠、不贴脸的冰封坐标（R-043）
function Spawner.pick_ice_position(existingBlocks, alivePositions, randFn)
  local nPlayers = alivePositions and #alivePositions or 0
  for _ = 1, ICE_SPAWN_MAX_ATTEMPTS do
    local cx, cz = sample_safe_xz(randFn)
    if is_valid_ice_spot(cx, cz, existingBlocks, alivePositions, nPlayers) then
      return cx, SPAWN_DEFAULT_Y, cz
    end
  end
  return nil
end

---按冰封类型从分层池中抽取掉落道具（R-042）
function Spawner.roll_ice_drop(iceKind, randFn)
  local pool = Config.ICE_DROP_POOLS[iceKind] or Config.ICE_DROP_POOLS.normal
  return pick_weighted(pool, randFn)
end

---击杀掉落抽取（D2=A）：仅统计受害者本局升级记录 runStats，无放回随机抽 min(3, totalUpgraded) 件
function Spawner.roll_kill_drops(runStats, randFn, maxCount)
  return LootDrop.roll_kill_drops(runStats, randFn, maxCount)
end

return Spawner
