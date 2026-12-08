-- 竞技场机器人（ArenaBot）决策深模块（纯 Lua 零引擎依赖）：
-- 将局部感知（SpatialGrid）、D2 战力估值、6 意图 Utility 效用打分、迟滞防抖状态机、
-- 12 方向 Context Steering 与四大主动持有道具决策折叠进单一深模块；
-- 对外仅暴露 create_state / decide，所有状态与零分配缓冲字段完全封装于内部。
local Config = require("common.blade100.config")
local AiConfig = require("server.blade100.domain.ai_config")
local StateMatrix = require("server.blade100.domain.state_matrix")
local SpatialGrid = require("server.blade100.domain.spatial_grid")

local ArenaBotBrain = {}

local INTENT = AiConfig.INTENT
local INTENT_ORDER = AiConfig.INTENT_ORDER
local HELD_ITEM = Config.HELD_ITEM

local floor = math.floor
local sqrt = math.sqrt
local abs = math.abs
local sin = math.sin
local cos = math.cos
local max = math.max
local min = math.min
local pi = math.pi
local byte = string.byte
local tostring = tostring
local pairs = pairs

local TIME_EPS = 1e-9

-- 12 方向 Context Steering 单位方向表（模块级预计算）
local SLOT_COUNT = 12
local DIR_X = {}
local DIR_Z = {}
for k = 1, SLOT_COUNT do
  local angle = (k - 1) * (pi / 6.0)
  DIR_X[k] = cos(angle)
  DIR_Z[k] = sin(angle)
end

-- SpatialGrid.query_ring_raw 复用的模块级零分配查询缓冲（单帧同步调用，无重入）
local gridQueryBuf = {}

-- ============================================================================
-- 内部几何与确定性工具函数
-- ============================================================================

local function clamp(v, lo, hi)
  if v < lo then
    return lo
  end
  if v > hi then
    return hi
  end
  return v
end

local function normalize_xz(x, z)
  local lenSq = x * x + z * z
  if lenSq <= 1e-8 then
    return 0.0, 0.0, false
  end
  local inv = 1.0 / sqrt(lenSq)
  return x * inv, z * inv, true
end

local function rotate_xz(x, z, rad)
  local c = cos(rad)
  local s = sin(rad)
  return x * c - z * s, x * s + z * c
end

local function dist_decay(dist, refDist)
  local d = dist or 0.0
  if d < 0.0 then
    d = 0.0
  end
  return 1.0 / (1.0 + d / refDist)
end

-- 基于 (biasSeed, userId) 的确定性 [-1, 1] 哈希，严禁使用 math.random（R-068）
local function deterministic_bias_unit(biasSeed, userId)
  local h = floor(biasSeed or 1) % 2147483647
  if h <= 0 then
    h = h + 2147483646
  end
  local uidStr = tostring(userId or "")
  local len = #uidStr
  for i = 1, len do
    h = (h * 131 + byte(uidStr, i)) % 2147483647
  end
  h = (h * 48271) % 2147483647
  return ((h % 20001) / 10000.0) - 1.0
end

-- 为传送符选取不撞出竞技场安全边界的归一化方向（R-038, R-067）
local function resolve_safe_teleport_dir(sx, sz, rawDx, rawDz)
  local dx, dz, ok = normalize_xz(rawDx, rawDz)
  if not ok then
    dx, dz, ok = normalize_xz(-sx, -sz)
    if not ok then
      return 1.0, 0.0
    end
  end

  local dist = Config.TELEPORT_DISTANCE
  local limit = Config.SAFE_HALF_EXTENT
  local tx = sx + dx * dist
  local tz = sz + dz * dist

  if abs(tx) > limit or abs(tz) > limit then
    if tx > limit and dx > 0.0 then
      dx = -abs(dx)
    elseif tx < -limit and dx < 0.0 then
      dx = abs(dx)
    end
    if tz > limit and dz > 0.0 then
      dz = -abs(dz)
    elseif tz < -limit and dz < 0.0 then
      dz = abs(dz)
    end
    local cx, cz, cok = normalize_xz(-sx, -sz)
    if cok then
      dx = dx * 0.65 + cx * 0.35
      dz = dz * 0.65 + cz * 0.35
    end
    local nx, nz, nok = normalize_xz(dx, dz)
    if nok then
      return nx, nz
    end
    return cok and cx or 1.0, cok and cz or 0.0
  end

  return dx, dz
end

-- ============================================================================
-- 内部零分配缓冲构造
-- ============================================================================

local function new_perception_buffer()
  local threats = {}
  for i = 1, AiConfig.THREAT_TOP_K do
    threats[i] = {
      userId = nil,
      player = nil,
      x = 0.0,
      y = 0.0,
      z = 0.0,
      vx = 0.0,
      vz = 0.0,
      dist = 0.0,
      distSq = 0.0,
      rOut = 0.0,
      power = 0.0,
      advRatio = 1.0,
      aliveBlades = 0,
      hp = 0.0,
      maxHp = 100.0,
      walkSpeed = 6.0,
      shielded = false,
      stunned = false,
      slowed = false,
      threatScore = 0.0,
    }
  end

  local nearObstacles = {}
  for i = 1, AiConfig.OBSTACLE_AVOID_MAX do
    nearObstacles[i] = {
      id = nil,
      x = 0.0,
      z = 0.0,
      radius = Config.ICE_BLOCK_RADIUS,
      distSq = 0.0,
    }
  end

  return {
    selfX = 0.0,
    selfY = 0.0,
    selfZ = 0.0,
    selfROut = 0.0,
    selfPower = 0.0,
    selfAliveBlades = 0,
    selfBladeDamageRatio = 0.0,
    selfHpRatio = 1.0,
    selfShielded = false,
    selfShieldRemain = 0.0,
    selfStunned = false,
    selfSlowed = false,
    threatCount = 0,
    threats = threats,
    primaryThreat = nil,
    bestTarget = nil,
    bestTargetScore = -1.0,
    enemiesInFlashRange = 0,
    enemiesInSnowRange = 0,
    bestIce = nil,
    bestIceX = 0.0,
    bestIceZ = 0.0,
    bestIceDist = 0.0,
    bestIceRare = false,
    bestIceHpRatio = 1.0,
    bestOrb = nil,
    bestOrbX = 0.0,
    bestOrbZ = 0.0,
    bestOrbDist = 0.0,
    bestOrbValue = 1.0,
    bestOrbThreatNear = false,
    nearObstacleCount = 0,
    nearObstacles = nearObstacles,
    leaderUid = nil,
    leaderX = 0.0,
    leaderZ = 0.0,
    leaderDist = 0.0,
    leaderAdvRatio = 1.0,
    leaderValid = false,
  }
end

local function new_steering_buffer()
  local interest = {}
  local danger = {}
  for k = 1, SLOT_COUNT do
    interest[k] = 0.0
    danger[k] = 0.0
  end
  return {
    interest = interest,
    danger = danger,
  }
end

-- ============================================================================
-- 内部阶段 1：D2 战力估值与局部环境感知（复用 SpatialGrid）
-- ============================================================================

local function evaluate_power(player, isSelf, tier, biasSeed)
  if not player then
    return 0.0, 0, 1.0
  end

  local stats = player.stats
  local bladeCount = (stats and stats.bladeCount) or Config.BASE_BLADE_COUNT
  local bladeMaxDur = (stats and stats.bladeMaxDur) or Config.BASE_BLADE_DUR
  local omegaDeg = (stats and stats.bladeSpeedDeg) or Config.BASE_BLADE_SPEED_DEG
  local bladeLen = (stats and stats.bladeLength) or Config.BASE_BLADE_LENGTH
  local maxHp = (stats and stats.maxHealth) or Config.BASE_MAX_HEALTH
  local hp = max(0.0, player.health or 0.0)

  local blades = player.blades
  local bladePool = 0.0
  local aliveBlades = 0
  if blades then
    for i = 1, bladeCount do
      local dur = blades[i]
      if dur and dur > 0.0 then
        aliveBlades = aliveBlades + 1
        bladePool = bladePool + dur
      end
    end
  end

  local maxPool = bladeCount * bladeMaxDur
  local bladeDamageRatio = 1.0
  if maxPool > 0.0 then
    bladeDamageRatio = clamp(1.0 - (bladePool / maxPool), 0.0, 1.0)
  end

  local speedSpan = max(1.0, Config.MAX_BLADE_SPEED_DEG - Config.BASE_BLADE_SPEED_DEG)
  local lengthSpan = max(0.1, Config.MAX_BLADE_LENGTH - Config.BASE_BLADE_LENGTH)
  local statMul = 1.0
    + 0.15 * ((omegaDeg - Config.BASE_BLADE_SPEED_DEG) / speedSpan)
    + 0.12 * ((bladeLen - Config.BASE_BLADE_LENGTH) / lengthSpan)
  local power
  if aliveBlades == 0 then
    power = 0.15 * hp
  else
    power = bladePool * statMul + 0.55 * hp
  end

  -- 自身持有恢复药时，按满状态折算可战能力，支持残刀换血后秒喝反打
  if isSelf and player.heldItem == HELD_ITEM.POTION and tier then
    local potionFactor = tier.potionPowerFactor or 0.0
    if potionFactor > 0.0 then
      local fullPower = maxPool * statMul + 0.55 * maxHp
      local potionPower = fullPower * potionFactor
      if potionPower > power then
        power = potionPower
      end
    end
  end

  -- 评估敌方战力时按难度叠加确定性静态估值误差
  if not isSelf and tier then
    local errRange = tier.powerErrorRange or 0.0
    if errRange > 0.0 then
      local err = deterministic_bias_unit(biasSeed, player.userId) * errRange
      power = power * (1.0 + err)
      if power < 0.0 then
        power = 0.0
      end
    end
  end

  return power, aliveBlades, bladeDamageRatio
end

local function update_enemy_velocity(aiState, enemyUid, ex, ez, now, canPredict)
  if not canPredict or not aiState then
    return 0.0, 0.0
  end
  local cache = aiState.enemyPosCache
  if not cache then
    return 0.0, 0.0
  end
  local rec = cache[enemyUid]
  local vx, vz = 0.0, 0.0
  if rec then
    local dt = now - rec.t
    if dt >= 0.03 and dt <= 1.2 then
      vx = (ex - rec.x) / dt
      vz = (ez - rec.z) / dt
      local spdSq = vx * vx + vz * vz
      if spdSq > 400.0 then
        vx, vz = 0.0, 0.0
      end
    end
    rec.x = ex
    rec.z = ez
    rec.t = now
  else
    local count = aiState.enemyPosCacheCount or 0
    if count >= 24 then
      for k in pairs(cache) do
        cache[k] = nil
      end
      count = 0
    end
    cache[enemyUid] = { x = ex, z = ez, t = now }
    aiState.enemyPosCacheCount = count + 1
  end
  return vx, vz
end

local function insert_threat_sorted(outBuf, maxK, threatScore, enemySnap, enemyPlayer, ex, ey, ez, vx, vz, dist, distSq, ePower, advRatio, aliveBlades, shielded, stunned, slowed)
  local count = outBuf.threatCount
  local threats = outBuf.threats
  local insertPos = nil

  if count < maxK then
    count = count + 1
    outBuf.threatCount = count
    insertPos = count
  elseif threatScore > threats[maxK].threatScore then
    insertPos = maxK
  else
    return nil
  end

  while insertPos > 1 and threatScore > threats[insertPos - 1].threatScore do
    local tmp = threats[insertPos]
    threats[insertPos] = threats[insertPos - 1]
    threats[insertPos - 1] = tmp
    insertPos = insertPos - 1
  end

  local slot = threats[insertPos]
  slot.userId = enemySnap.userId
  slot.player = enemyPlayer
  slot.x = ex
  slot.y = ey
  slot.z = ez
  slot.vx = vx
  slot.vz = vz
  slot.dist = dist
  slot.distSq = distSq
  slot.rOut = enemySnap.rOut or (Config.BODY_RADIUS + (enemyPlayer.stats and enemyPlayer.stats.bladeLength or Config.BASE_BLADE_LENGTH))
  slot.power = ePower
  slot.advRatio = advRatio
  slot.aliveBlades = aliveBlades
  slot.hp = enemyPlayer.health or 0.0
  slot.maxHp = (enemyPlayer.stats and enemyPlayer.stats.maxHealth) or Config.BASE_MAX_HEALTH
  slot.walkSpeed = (enemyPlayer.stats and enemyPlayer.stats.walkSpeed) or Config.BASE_WALK_SPEED
  slot.shielded = shielded
  slot.stunned = stunned
  slot.slowed = slowed
  slot.threatScore = threatScore
  return slot
end

local function eval_reward_priority(bot, rewardKind, rewardId, selfHpRatio)
  if not rewardId or rewardId == "" then
    return 1.0
  end
  local stats = bot and bot.stats
  if rewardKind == "held" then
    local hasHeld = bot and bot.heldItem ~= nil and bot.heldItem ~= ""
    if not hasHeld then
      if rewardId == HELD_ITEM.FLASHBANG or rewardId == HELD_ITEM.SNOWBALL then
        return 1.40
      end
      return 1.30
    end
    return 0.92
  end
  if rewardId == "blade_level" then
    if stats and (stats.bladeLevel or 1) >= Config.MAX_LEVEL then
      return (selfHpRatio < 0.75) and 0.90 or 0.65
    end
    return 1.35
  elseif rewardId == "blade_count" then
    if stats and (stats.bladeCount or 3) >= Config.MAX_BLADE_COUNT then
      return (selfHpRatio < 0.75) and 0.90 or 0.65
    end
    return 1.30
  elseif rewardId == "shield" then
    return (selfHpRatio < 0.65) and 1.45 or 1.25
  elseif rewardId == "heal_all" then
    return (selfHpRatio < 0.60) and 1.50 or 0.85
  elseif rewardId == "blade_speed" or rewardId == "blade_length" then
    return 1.15
  elseif rewardId == "walk_speed" or rewardId == "max_health" then
    return 1.08
  end
  return 1.0
end

local function scan_ice_ring(outBuf, iceGrid, cx, cz, ring, selfX, selfZ, needObstacles, selfPower, bot, selfHpRatio)
  local candCount = SpatialGrid.query_ring_raw(iceGrid, cx, cz, ring, gridQueryBuf, ring > 1)
  if candCount == 0 then
    return outBuf.bestIce ~= nil
  end

  local obsDistSqMax = AiConfig.OBSTACLE_AVOID_DIST * AiConfig.OBSTACLE_AVOID_DIST
  local obsMax = AiConfig.OBSTACLE_AVOID_MAX
  local bestIce = outBuf.bestIce
  local bestIceScore = -1.0

  for i = 1, candCount do
    local block = gridQueryBuf[i]
    if block and (block.hp or 0) > 0 then
      local dx = block.x - selfX
      local dz = block.z - selfZ
      local d2 = dx * dx + dz * dz
      if needObstacles and d2 <= obsDistSqMax and outBuf.nearObstacleCount < obsMax then
        local oi = outBuf.nearObstacleCount + 1
        outBuf.nearObstacleCount = oi
        local ob = outBuf.nearObstacles[oi]
        ob.id = block.id
        ob.x = block.x
        ob.z = block.z
        ob.radius = block.radius or Config.ICE_BLOCK_RADIUS
        ob.distSq = d2
      end

      local dist = sqrt(d2)
      local isRare = block.kind == Config.ICE_KIND.RARE
      local maxHp = block.maxHp or (isRare and Config.ICE_RARE_HP or Config.ICE_NORMAL_HP)
      local hpRatio = maxHp > 0 and (block.hp / maxHp) or 1.0
      local rarityBonus = isRare and 1.35 or 1.0
      local previewBonus = eval_reward_priority(bot, block.rewardKind, block.rewardId, selfHpRatio)
      local earlyRarePenalty = (isRare and selfPower < 95.0) and 0.85 or 1.0
      local score = rarityBonus * previewBonus * earlyRarePenalty * (1.0 + 0.35 * (1.0 - hpRatio)) / (dist + 6.0)
      if score > bestIceScore then
        bestIceScore = score
        bestIce = block
        outBuf.bestIce = block
        outBuf.bestIceX = block.x
        outBuf.bestIceZ = block.z
        outBuf.bestIceDist = dist
        outBuf.bestIceRare = isRare
        outBuf.bestIceHpRatio = hpRatio
      end
    end
  end

  return bestIce ~= nil
end

local function perceive(botSnap, aiState, worldView, now, lodLevel, outBuf)
  local bot = botSnap.player
  local tier = AiConfig.get_tier(aiState and aiState.tier)
  local sx, sy, sz = botSnap.x, botSnap.y or 0.0, botSnap.z

  local selfPower, selfAliveBlades, selfBladeDamageRatio = evaluate_power(bot, true, tier, nil)
  local maxHp = (bot.stats and bot.stats.maxHealth) or Config.BASE_MAX_HEALTH
  local selfShielded = StateMatrix.is_shielded(bot, now)
  local selfShieldRemain = selfShielded and max(0.0, (bot.shieldEnd or 0.0) - now) or 0.0

  outBuf.selfX = sx
  outBuf.selfY = sy
  outBuf.selfZ = sz
  outBuf.selfROut = botSnap.rOut or (Config.BODY_RADIUS + (bot.stats and bot.stats.bladeLength or Config.BASE_BLADE_LENGTH))
  outBuf.selfPower = selfPower
  outBuf.selfAliveBlades = selfAliveBlades
  outBuf.selfBladeDamageRatio = selfBladeDamageRatio
  outBuf.selfHpRatio = maxHp > 0 and max(0.0, min(1.0, (bot.health or 0.0) / maxHp)) or 0.0
  outBuf.selfShielded = selfShielded
  outBuf.selfShieldRemain = selfShieldRemain
  outBuf.selfStunned = StateMatrix.is_stunned(bot, now)
  outBuf.selfSlowed = StateMatrix.is_slowed(bot, now)

  outBuf.threatCount = 0
  outBuf.primaryThreat = nil
  outBuf.bestTarget = nil
  outBuf.bestTargetScore = -1.0
  outBuf.enemiesInFlashRange = 0
  outBuf.enemiesInSnowRange = 0
  outBuf.bestIce = nil
  outBuf.bestIceDist = 0.0
  outBuf.bestOrb = nil
  outBuf.bestOrbDist = 0.0
  outBuf.bestOrbValue = 1.0
  outBuf.bestOrbThreatNear = false
  outBuf.nearObstacleCount = 0
  outBuf.leaderValid = false

  local cx, cz = SpatialGrid.cell_coords(sx, sz)
  local lod = lodLevel or 0

  -- 1. 扫描 20x20 playerGrid 的 3x3 邻域（LOD 2 跳过精细敌情仅做低开销破冰与游荡）
  local playerGrid = worldView.playerGrid
  if lod <= 1 and playerGrid then
    local candCount = SpatialGrid.query_ring_raw(playerGrid, cx, cz, 1, gridQueryBuf)
    if candCount > 0 then
      local canPredict = (lod == 0) and tier.canPredictVelocity
      local flashRangeSq = Config.FLASHBANG_RADIUS * Config.FLASHBANG_RADIUS
      local snowRangeSq = Config.SNOWBALL_RADIUS * Config.SNOWBALL_RADIUS
      local maxH = Config.MAX_HEIGHT_DIFF
      local selfUid = botSnap.userId
      local biasSeed = aiState and aiState.powerBiasSeed

      for i = 1, candCount do
        local eSnap = gridQueryBuf[i]
        if eSnap and eSnap.userId ~= selfUid then
          local ePlayer = eSnap.player
          if ePlayer and StateMatrix.is_alive(ePlayer) then
            local ey = eSnap.y or 0.0
            if abs(sy - ey) <= maxH + 2.0 then
              local ex, ez = eSnap.x, eSnap.z
              local dx = ex - sx
              local dz = ez - sz
              local d2 = dx * dx + dz * dz
              if d2 <= 1600.0 then -- 40m 有效感知半径
                local dist = sqrt(d2)
                local eShielded = StateMatrix.is_shielded(ePlayer, now)
                local eStunned = StateMatrix.is_stunned(ePlayer, now)
                local eSlowed = StateMatrix.is_slowed(ePlayer, now)
                if not eShielded then
                  if d2 <= flashRangeSq then
                    outBuf.enemiesInFlashRange = outBuf.enemiesInFlashRange + 1
                  end
                  if d2 <= snowRangeSq then
                    outBuf.enemiesInSnowRange = outBuf.enemiesInSnowRange + 1
                  end
                end

                local ePower, eAliveBlades = evaluate_power(ePlayer, false, tier, biasSeed)
                local advRatio = selfPower / (ePower + 10.0)
                local vx, vz = update_enemy_velocity(aiState, eSnap.userId, ex, ez, now, canPredict)

                local shieldMul = eShielded and 0.12 or 1.0
                local dangerFactor = (ePower + 15.0) / (selfPower + 15.0)
                local threatScore = shieldMul * dangerFactor * (32.0 / (dist + 4.0))

                local slot = insert_threat_sorted(
                  outBuf, AiConfig.THREAT_TOP_K, threatScore,
                  eSnap, ePlayer, ex, ey, ez, vx, vz, dist, d2,
                  ePower, advRatio, eAliveBlades, eShielded, eStunned, eSlowed
                )

                if slot and not eShielded and dist <= 32.0 then
                  local vulnBonus = (eAliveBlades == 0 or (ePlayer.health or 0) <= ((ePlayer.stats and ePlayer.stats.maxHealth or 100) * 0.35)) and 1.35 or 1.0
                  local ccBonus = (eStunned or eSlowed) and 1.25 or 1.0
                  local targetScore = advRatio * vulnBonus * ccBonus * (26.0 / (dist + 5.0))
                  if targetScore > outBuf.bestTargetScore then
                    outBuf.bestTargetScore = targetScore
                    outBuf.bestTarget = slot
                  end
                end
              end
            end
          end
        end
      end

      if outBuf.threatCount > 0 then
        outBuf.primaryThreat = outBuf.threats[1]
      end
    end
  end

  -- 2. 扫描增量 iceGrid（先 3x3；若未发现冰块且 LOD <= 1 扩展至 5x5 外环）
  local iceGrid = worldView.iceGrid
  local selfHpRatio = outBuf.selfHpRatio
  if iceGrid then
    local found = scan_ice_ring(outBuf, iceGrid, cx, cz, 1, sx, sz, lod <= 1, selfPower, bot, selfHpRatio)
    if not found and lod <= 1 then
      scan_ice_ring(outBuf, iceGrid, cx, cz, 2, sx, sz, false, selfPower, bot, selfHpRatio)
    end
  end

  -- 3. 扫描世界掉落物（优先走 SpatialGrid dropGrid 3x3 邻域，兼容离线 worldDrops / soulOrbs 字典）
  if lod <= 1 then
    local bestOrb = nil
    local bestOrbDist = 36.0
    local bestOrbScore = -1.0
    local bestOrbVal = 1.0
    local maxDropDistSq = 36.0 * 36.0

    local dropGrid = worldView.dropGrid
    if dropGrid then
      local dropCount = SpatialGrid.query_ring_raw(dropGrid, cx, cz, 1, gridQueryBuf)
      for i = 1, dropCount do
        local drop = gridQueryBuf[i]
        if drop
          and (drop.expireAt == nil or (drop.expireAt - TIME_EPS) > now)
          and (drop.unlockAt == nil or (drop.unlockAt - now) <= 0.50)
        then
          local dx = drop.x - sx
          local dz = drop.z - sz
          local d2 = dx * dx + dz * dz
          if d2 < maxDropDistSq then
            local dist = sqrt(d2)
            local val = eval_reward_priority(bot, drop.rewardKind, drop.rewardId, selfHpRatio)
            local score = val / (dist + 4.0)
            if score > bestOrbScore then
              bestOrbScore = score
              bestOrbDist = dist
              bestOrbVal = val
              bestOrb = drop
            end
          end
        end
      end
    else
      local drops = worldView.worldDrops or worldView.soulOrbs
      if drops then
        for _, drop in pairs(drops) do
          if drop
            and (drop.expireAt == nil or (drop.expireAt - TIME_EPS) > now)
            and (drop.unlockAt == nil or (drop.unlockAt - now) <= 0.50)
          then
            local dx = drop.x - sx
            local dz = drop.z - sz
            local d2 = dx * dx + dz * dz
            if d2 < maxDropDistSq then
              local dist = sqrt(d2)
              local val = eval_reward_priority(bot, drop.rewardKind, drop.rewardId, selfHpRatio)
              local score = val / (dist + 4.0)
              if score > bestOrbScore then
                bestOrbScore = score
                bestOrbDist = dist
                bestOrbVal = val
                bestOrb = drop
              end
            end
          end
        end
      end
    end

    if bestOrb then
      outBuf.bestOrb = bestOrb
      outBuf.bestOrbX = bestOrb.x
      outBuf.bestOrbZ = bestOrb.z
      outBuf.bestOrbDist = bestOrbDist
      outBuf.bestOrbValue = bestOrbVal
      local threats = outBuf.threats
      for i = 1, outBuf.threatCount do
        local t = threats[i]
        if not t.shielded and t.advRatio < 0.90 then
          local odx = t.x - bestOrb.x
          local odz = t.z - bestOrb.z
          if odx * odx + odz * odz <= 64.0 then
            outBuf.bestOrbThreatNear = true
            break
          end
        end
      end
    end
  end

  -- 4. 读取全局榜首信息（供 HuntLeader 决策）
  local leaderInfo = worldView.leaderInfo
  if leaderInfo and leaderInfo.userId and leaderInfo.userId ~= botSnap.userId and leaderInfo.x ~= nil then
    local ldx = leaderInfo.x - sx
    local ldz = leaderInfo.z - sz
    local lDist = sqrt(ldx * ldx + ldz * ldz)
    outBuf.leaderUid = leaderInfo.userId
    outBuf.leaderX = leaderInfo.x
    outBuf.leaderZ = leaderInfo.z
    outBuf.leaderDist = lDist
    if leaderInfo.player and StateMatrix.is_alive(leaderInfo.player) and not StateMatrix.is_shielded(leaderInfo.player, now) then
      local lPower = evaluate_power(leaderInfo.player, false, tier, aiState and aiState.powerBiasSeed)
      outBuf.leaderAdvRatio = selfPower / (lPower + 10.0)
      outBuf.leaderValid = true
    end
  end

  return outBuf
end

-- ============================================================================
-- 内部阶段 2：6 意图 Utility 效用打分
-- ============================================================================

local function find_active_threat(perception)
  local primary = perception.primaryThreat
  if primary and not primary.shielded then
    return primary
  end
  local threats = perception.threats
  local count = perception.threatCount or 0
  for i = 1, count do
    local t = threats[i]
    if t and not t.shielded then
      return t
    end
  end
  return nil
end

local function score_intents(bot, perception, archetype, outScores)
  local scores = outScores
  local arch = archetype or AiConfig.ARCHETYPES.farmer

  local selfAliveBlades = perception.selfAliveBlades or 0
  local selfBladeDamageRatio = perception.selfBladeDamageRatio or 0.0
  local selfHpRatio = perception.selfHpRatio or 1.0
  local selfShielded = perception.selfShielded == true
  local selfShieldRemain = perception.selfShieldRemain or 0.0
  -- R-066：无敌罩剩余 > 0.8s 期间禁止发起 Engage / HuntLeader，聚焦破冰与拾球发育
  local shieldLocked = selfShielded and (selfShieldRemain > AiConfig.SHIELD_PRE_ENGAGE_SEC)

  -- 1. Flee（逃生拉扯）
  local fleeScore = 0.0
  if not shieldLocked then
    local threat = find_active_threat(perception)
    if threat then
      if selfAliveBlades == 0 and threat.dist <= 22.0 then
        fleeScore = 1.35
      else
        local prox = clamp(1.0 - (threat.dist / 26.0), 0.0, 1.0)
        if prox > 0.0 then
          local advRatio = threat.advRatio or 1.0
          local pressure = max(0.0, 1.15 - advRatio) * prox
          local lowHpBonus = 0.0
          if advRatio < 1.15 or selfHpRatio <= 0.30 then
            lowHpBonus = (1.0 - selfHpRatio) * 0.45 * (0.35 + 0.65 * prox)
          end
          fleeScore = clamp(pressure + lowHpBonus, 0.0, 1.5)
        end
      end
    end
  end

  -- 2. LootOrb（拾取世界掉落物：近身 10m 内优先主动拾取）
  local orbScore = 0.0
  if perception.bestOrb ~= nil then
    local closeBoost = (perception.bestOrbDist or 99.0) <= 10.0 and 1.25 or 1.0
    local valueMul = clamp(perception.bestOrbValue or 1.0, 0.75, 1.35)
    orbScore = 0.88
      * closeBoost
      * valueMul
      * dist_decay(perception.bestOrbDist, 28.0)
      * (1.0 + 0.30 * selfBladeDamageRatio)
      * (arch.scav or 1.0)
    if perception.bestOrbThreatNear and not shieldLocked then
      orbScore = orbScore * 0.25
    end
    orbScore = clamp(orbScore, 0.0, 1.5)
  end

  -- 3. FarmIce（破冰发育）
  local iceScore = 0.0
  if perception.bestIce ~= nil then
    local rareBonus = perception.bestIceRare and 0.25 or 0.0
    local hpBonus = 0.20 * (1.0 - (perception.bestIceHpRatio or 1.0))
    local dmgBonus = 0.30 * selfBladeDamageRatio
    iceScore = (0.62 + rareBonus + hpBonus + dmgBonus)
      * dist_decay(perception.bestIceDist, 35.0)
      * (arch.farm or 1.0)
    if shieldLocked then
      iceScore = iceScore + 0.35
    end
    iceScore = clamp(iceScore, 0.0, 1.5)
  end

  -- 4. Engage（刀阵追杀）
  local engageScore = 0.0
  local target = perception.bestTarget
  if not shieldLocked and selfAliveBlades > 0 and target ~= nil and not target.shielded then
    local advTerm = clamp((target.advRatio or 0.0) - 0.85, 0.0, 0.85)
    local targetMaxHp = target.maxHp or Config.BASE_MAX_HEALTH
    local targetLowHp = (target.hp or 0.0) <= (targetMaxHp * 0.35)
    local vulnMul = (target.aliveBlades == 0 or targetLowHp) and 1.35 or 1.0
    engageScore = advTerm * dist_decay(target.dist, 26.0) * vulnMul * (arch.brawl or 1.0)
    if target.stunned or target.slowed then
      engageScore = engageScore + 0.25
    end
    engageScore = clamp(engageScore, 0.0, 1.5)
  end

  -- 5. HuntLeader（围剿榜首；25m 内交由 Engage / Flee 精细交战）
  local huntScore = 0.0
  if not shieldLocked and selfAliveBlades > 0 and perception.leaderValid and (perception.leaderDist or 0.0) > 25.0 then
    local bladeLevel = (bot and bot.stats and bot.stats.bladeLevel) or Config.BASE_LEVEL
    if bladeLevel >= 3 or arch.id == "hunter" then
      huntScore = 0.55
        * dist_decay(perception.leaderDist, 120.0)
        * clamp(perception.leaderAdvRatio or 1.0, 0.4, 1.2)
        * (arch.hunt or 1.0)
      huntScore = clamp(huntScore, 0.0, 1.5)
    end
  end

  -- 6. Roam（安全区巡航兜底基线）
  scores[INTENT.FLEE] = fleeScore
  scores[INTENT.LOOT_ORB] = orbScore
  scores[INTENT.FARM_ICE] = iceScore
  scores[INTENT.ENGAGE] = engageScore
  scores[INTENT.HUNT_LEADER] = huntScore
  scores[INTENT.ROAM] = 0.25

  return scores
end

-- ============================================================================
-- 内部阶段 3：12 方向 Context Steering 运动合成与防卡死脱困
-- ============================================================================

local function ensure_roam_waypoint(aiState, sx, sz, now, rng)
  if not aiState then
    return 0.0, 0.0
  end
  local dx = (aiState.roamX or 0.0) - sx
  local dz = (aiState.roamZ or 0.0) - sz
  local reachSq = AiConfig.ROAM_REACH_DIST * AiConfig.ROAM_REACH_DIST
  local expired = (aiState.roamExpireAt or 0.0) <= now
  if expired or (dx * dx + dz * dz) <= reachSq then
    local half = AiConfig.ROAM_HALF_EXTENT
    if rng then
      aiState.roamX = (rng.nextFloat() * 2.0 - 1.0) * half
      aiState.roamZ = (rng.nextFloat() * 2.0 - 1.0) * half
    else
      aiState.roamX = 0.0
      aiState.roamZ = 0.0
    end
    aiState.roamExpireAt = now + AiConfig.ROAM_TIMEOUT_SEC
  end
  return aiState.roamX, aiState.roamZ
end

local function compute_desired_direction(bot, intent, perception, aiState, tier, lod, rng, now)
  local sx = perception.selfX or 0.0
  local sz = perception.selfZ or 0.0
  local stats = bot and bot.stats
  local rBody = (stats and stats.bodyRadius) or Config.BODY_RADIUS
  local bladeLen = (stats and stats.bladeLength) or Config.BASE_BLADE_LENGTH
  local rOut = (perception.selfROut and perception.selfROut > 0.0) and perception.selfROut or (rBody + bladeLen)
  local orbitSign = (aiState and aiState.orbitSign) or 1

  if intent == INTENT.FARM_ICE and perception.bestIce then
    -- 破冰切向轨道（Orbit-to-Break）：保持刀阵中段高速切碎冰块，绝不直冲冰心顶死静刚体
    local dx = perception.bestIceX - sx
    local dz = perception.bestIceZ - sz
    local d = sqrt(dx * dx + dz * dz)
    local dOptMax = max(2.2, rOut - 0.35)
    local dOpt = clamp(rBody + 0.65 * bladeLen, 2.2, dOptMax)
    if d > 1e-4 then
      local rx = dx / d
      local rz = dz / d
      local tx = -rz * orbitSign
      local tz = rx * orbitSign
      if d > dOpt + 0.8 then
        return rx, rz
      elseif d >= dOpt - 0.6 then
        return 0.30 * rx + 0.70 * tx, 0.30 * rz + 0.70 * tz
      else
        return -0.45 * rx + 0.85 * tx, -0.45 * rz + 0.85 * tz
      end
    end
    return orbitSign, 0.0
  end

  if intent == INTENT.ENGAGE and perception.bestTarget then
    local target = perception.bestTarget
    local txPos = target.x
    local tzPos = target.z
    if lod == 0 and tier and tier.canPredictVelocity then
      local leadT = clamp((target.dist or 0.0) / 16.0, 0.0, 0.35)
      txPos = txPos + (target.vx or 0.0) * leadT
      tzPos = tzPos + (target.vz or 0.0) * leadT
    end
    local dx = txPos - sx
    local dz = tzPos - sz
    local d = sqrt(dx * dx + dz * dz)
    if d > 1e-4 then
      local rx = dx / d
      local rz = dz / d
      local tx = -rz * orbitSign
      local tz = rx * orbitSign
      local bladeMaxDur = (stats and stats.bladeMaxDur) or Config.BASE_BLADE_DUR
      local targetMaxHp = target.maxHp or Config.BASE_MAX_HEALTH
      local isFinisher = (target.aliveBlades == 0)
        or ((target.hp or 0.0) <= max(bladeMaxDur * 1.2, targetMaxHp * 0.30))
      if isFinisher then
        return rx, rz
      end
      local dFight = max(rOut - 0.45, 1.6)
      if d > dFight + 0.7 then
        return 0.85 * rx + 0.25 * tx, 0.85 * rz + 0.25 * tz
      elseif d >= dFight - 0.5 then
        return 0.25 * rx + 0.75 * tx, 0.25 * rz + 0.75 * tz
      else
        return -0.40 * rx + 0.80 * tx, -0.40 * rz + 0.80 * tz
      end
    end
    return orbitSign, 0.0
  end

  if intent == INTENT.FLEE then
    local desX, desZ = 0.0, 0.0
    local threats = perception.threats
    local count = perception.threatCount or 0
    for i = 1, count do
      local t = threats[i]
      if t and not t.shielded then
        local dx = t.x - sx
        local dz = t.z - sz
        local d = t.dist or sqrt(dx * dx + dz * dz)
        if d > 1e-4 then
          local adv = t.advRatio or 1.0
          local w = (1.0 / (d + 2.0)) * (adv < 1.0 and (1.4 - adv) or 0.5)
          desX = desX - (dx / d) * w
          desZ = desZ - (dz / d) * w
        end
      end
    end
    local distCenter = sqrt(sx * sx + sz * sz)
    if distCenter > 20.0 then
      local centerW = 0.18 + 0.45 * clamp((distCenter - 120.0) / 70.0, 0.0, 1.0)
      desX = desX - (sx / distCenter) * centerW
      desZ = desZ - (sz / distCenter) * centerW
    end
    return desX, desZ
  end

  if intent == INTENT.LOOT_ORB and perception.bestOrb then
    return perception.bestOrbX - sx, perception.bestOrbZ - sz
  end

  if intent == INTENT.HUNT_LEADER and perception.leaderValid then
    return perception.leaderX - sx, perception.leaderZ - sz
  end

  local rx, rz = ensure_roam_waypoint(aiState, sx, sz, now, rng)
  return rx - sx, rz - sz
end

local function apply_danger_fields(danger, step, intent, perception, aiState, sx, sz, rBody)
  -- 1. 敌方刀阵危险圈
  local threats = perception.threats
  local tCount = perception.threatCount or 0
  local isFlee = (intent == INTENT.FLEE)
  for i = 1, tCount do
    local t = threats[i]
    if t and not t.shielded and (isFlee or (t.advRatio or 1.0) < 0.92) then
      local dSafe = (t.rOut or (Config.BODY_RADIUS + Config.BASE_BLADE_LENGTH)) + rBody + 1.8
      local outer = dSafe + 6.0
      local dist = t.dist or 0.0
      if dist < outer and dist > 1e-4 then
        local ux = (t.x - sx) / dist
        local uz = (t.z - sz) / dist
        local strength = clamp((outer - dist) / 6.0, 0.0, 1.0)
        for k = 1, SLOT_COUNT, step do
          local align = DIR_X[k] * ux + DIR_Z[k] * uz
          if align > 0.0 then
            local val = align * strength
            if val > danger[k] then
              danger[k] = val
            end
          end
        end
      end
    end
  end

  -- 2. 非目标冰封静态刚体避障（< 3.5m，覆盖 ±45° 方向槽，按 orbitSign 打破 0° 对称抵消）
  local targetIceId = nil
  if intent == INTENT.FARM_ICE and perception.bestIce then
    targetIceId = perception.bestIce.id
  end
  local obsCount = perception.nearObstacleCount or 0
  local obstacles = perception.nearObstacles
  local avoidDist = AiConfig.OBSTACLE_AVOID_DIST
  local breakSign = (aiState and aiState.orbitSign == -1) and -1.0 or 1.0
  for i = 1, obsCount do
    local ob = obstacles[i]
    if ob and ob.id ~= targetIceId then
      local od = sqrt(ob.distSq or 0.0)
      if od < avoidDist and od > 1e-4 then
        local ux = (ob.x - sx) / od
        local uz = (ob.z - sz) / od
        local span = max(0.5, avoidDist - (ob.radius or Config.ICE_BLOCK_RADIUS))
        local strength = clamp((avoidDist - od) / span, 0.25, 1.0)
        for k = 1, SLOT_COUNT, step do
          local align = DIR_X[k] * ux + DIR_Z[k] * uz
          if align >= 0.65 then
            local side = ux * DIR_Z[k] - uz * DIR_X[k]
            local asym = (side * breakSign < 0.0) and 0.08 or 0.0
            local val = clamp(strength * ((align - 0.55) / 0.45) + asym, 0.0, 1.0)
            if val > danger[k] then
              danger[k] = val
            end
          end
        end
      end
    end
  end

  -- 3. 竞技场空气墙防贴边（|x/z| > 175m 起平滑排斥，192m 达 1.0）
  local wallStart = AiConfig.WALL_AVOID_START
  local wallSpan = max(1.0, AiConfig.WALL_AVOID_HARD - wallStart)
  if sx > wallStart then
    local w = clamp((sx - wallStart) / wallSpan, 0.0, 1.0)
    for k = 1, SLOT_COUNT, step do
      if DIR_X[k] > 0.0 then
        local val = DIR_X[k] * w
        if val > danger[k] then
          danger[k] = val
        end
      end
    end
  elseif sx < -wallStart then
    local w = clamp((-sx - wallStart) / wallSpan, 0.0, 1.0)
    for k = 1, SLOT_COUNT, step do
      if DIR_X[k] < 0.0 then
        local val = (-DIR_X[k]) * w
        if val > danger[k] then
          danger[k] = val
        end
      end
    end
  end

  if sz > wallStart then
    local w = clamp((sz - wallStart) / wallSpan, 0.0, 1.0)
    for k = 1, SLOT_COUNT, step do
      if DIR_Z[k] > 0.0 then
        local val = DIR_Z[k] * w
        if val > danger[k] then
          danger[k] = val
        end
      end
    end
  elseif sz < -wallStart then
    local w = clamp((-sz - wallStart) / wallSpan, 0.0, 1.0)
    for k = 1, SLOT_COUNT, step do
      if DIR_Z[k] < 0.0 then
        local val = (-DIR_Z[k]) * w
        if val > danger[k] then
          danger[k] = val
        end
      end
    end
  end
end

local function apply_anti_stuck(aiState, sx, sz, mx, mz, now, rng, outMove)
  if not aiState then
    return mx, mz
  end
  if (aiState.stuckEscapeUntil or 0.0) > now then
    return aiState.stuckDirX or mx, aiState.stuckDirZ or mz
  end

  local lastT = aiState.stuckCheckTime or 0.0
  if lastT <= 0.0 then
    aiState.stuckCheckTime = now
    aiState.stuckCheckX = sx
    aiState.stuckCheckZ = sz
    return mx, mz
  end

  if (now - lastT) >= AiConfig.STUCK_CHECK_INTERVAL then
    local ddx = sx - (aiState.stuckCheckX or sx)
    local ddz = sz - (aiState.stuckCheckZ or sz)
    local movedSq = ddx * ddx + ddz * ddz
    aiState.stuckCheckTime = now
    aiState.stuckCheckX = sx
    aiState.stuckCheckZ = sz

    local minDistSq = AiConfig.STUCK_MIN_DIST * AiConfig.STUCK_MIN_DIST
    if movedSq < minDistSq then
      local count = (aiState.stuckCount or 0) + 1
      aiState.stuckCount = count
      local sign = (rng and rng.nextInt(0, 1) == 0) and 1.0 or -1.0
      local ex, ez = rotate_xz(mx, mz, sign * AiConfig.STUCK_ESCAPE_ANGLE_RAD)
      local enx, enz, ok = normalize_xz(ex, ez)
      if not ok then
        enx, enz = 1.0, 0.0
      end
      aiState.stuckDirX = enx
      aiState.stuckDirZ = enz
      aiState.stuckEscapeUntil = now + AiConfig.STUCK_ESCAPE_DURATION
      if count >= 2 then
        outMove.wantJump = true
      end
      return enx, enz
    else
      aiState.stuckCount = 0
    end
  end

  return mx, mz
end

local function compute_move_vector(bot, intent, perception, aiState, tier, lodLevel, rng, now, steerBuf, outMove)
  local move = outMove
  move.stop = false
  move.wantJump = false

  local lod = lodLevel or 0
  local sx = perception.selfX or 0.0
  local sz = perception.selfZ or 0.0
  local rBody = (bot and bot.stats and bot.stats.bodyRadius) or Config.BODY_RADIUS

  local rawX, rawZ = compute_desired_direction(bot, intent, perception, aiState, tier, lod, rng, now)
  local desX, desZ, ok = normalize_xz(rawX, rawZ)
  if not ok then
    desX, desZ, ok = normalize_xz(-sx, -sz)
    if not ok then
      desX, desZ = 1.0, 0.0
    end
  end

  -- LOD 2 快速路径：直向目标 + 边界折返，极致节省远景算力
  if lod >= 2 then
    local wallStart = AiConfig.WALL_AVOID_START
    if sx > wallStart and desX > 0.0 then
      desX = -abs(desX)
    elseif sx < -wallStart and desX < 0.0 then
      desX = abs(desX)
    end
    if sz > wallStart and desZ > 0.0 then
      desZ = -abs(desZ)
    elseif sz < -wallStart and desZ < 0.0 then
      desZ = abs(desZ)
    end
    local nx, nz, normOk = normalize_xz(desX, desZ)
    if normOk then
      move.moveX, move.moveZ = nx, nz
    else
      move.moveX, move.moveZ = 1.0, 0.0
    end
    return move
  end

  -- LOD 0 遍历 12 方向（step=1）；LOD 1 仅遍历奇数槽 6 方向（step=2）
  local step = (lod == 1) and 2 or 1
  local interest = steerBuf.interest
  local danger = steerBuf.danger
  for k = 1, SLOT_COUNT, step do
    local dot = DIR_X[k] * desX + DIR_Z[k] * desZ
    interest[k] = dot > 0.0 and dot or 0.0
    danger[k] = 0.0
  end

  apply_danger_fields(danger, step, intent, perception, aiState, sx, sz, rBody)

  local sumX, sumZ = 0.0, 0.0
  local fallbackK = 1
  local fallbackDanger = 1e9
  local fallbackInterest = -1.0
  for k = 1, SLOT_COUNT, step do
    local dVal = danger[k]
    local iVal = interest[k]
    local net = iVal - dVal
    if net > 0.0 then
      sumX = sumX + net * DIR_X[k]
      sumZ = sumZ + net * DIR_Z[k]
    end
    if dVal < fallbackDanger - 1e-6 or (abs(dVal - fallbackDanger) <= 1e-6 and iVal > fallbackInterest) then
      fallbackDanger = dVal
      fallbackInterest = iVal
      fallbackK = k
    end
  end

  local mx, mz, sumOk = normalize_xz(sumX, sumZ)
  if not sumOk then
    mx = DIR_X[fallbackK]
    mz = DIR_Z[fallbackK]
  end

  -- LOD 0 拟人低频相位微操噪声（确定性相位，无 math.random）
  if lod == 0 and tier and (tier.steerNoiseRad or 0.0) > 0.0 then
    local seedMod = ((aiState and aiState.powerBiasSeed) or 1) % 997
    local phase = (now or 0.0) * 1.7 + seedMod * 0.013
    local noiseAngle = sin(phase) * tier.steerNoiseRad
    mx, mz = rotate_xz(mx, mz, noiseAngle)
    local rnx, rnz, rok = normalize_xz(mx, mz)
    if rok then
      mx, mz = rnx, rnz
    end
  end

  -- LOD 0 防卡死监测与脱困偏转
  if lod == 0 and not perception.selfStunned then
    mx, mz = apply_anti_stuck(aiState, sx, sz, mx, mz, now or 0.0, rng, move)
  end

  move.moveX = mx
  move.moveZ = mz
  return move
end

-- ============================================================================
-- 内部阶段 4：四大主动持有道具触发决策（R-067）
-- ============================================================================

local function find_nearest_non_shielded_dist(perception)
  local threats = perception.threats
  local count = perception.threatCount or 0
  local bestDist = 1e9
  for i = 1, count do
    local t = threats[i]
    if t and not t.shielded and (t.dist or 1e9) < bestDist then
      bestDist = t.dist
    end
  end
  return bestDist
end

local function decide_held_item(bot, perception, aiState, tier, lodLevel, now, rng)
  if not StateMatrix.can_use_held_item(bot, now) then
    return false, 0.0, 0.0
  end

  local lod = lodLevel or 0
  if lod >= 2 then
    return false, 0.0, 0.0
  end

  local itemId = bot.heldItem
  -- LOD 1 仅允许使用恢复药，节省远景控场开销
  if lod == 1 and itemId ~= HELD_ITEM.POTION then
    return false, 0.0, 0.0
  end

  local cfgTier = tier or AiConfig.get_tier(aiState and aiState.tier)
  local cooldown = max(AiConfig.ITEM_GLOBAL_COOLDOWN, cfgTier.reactionDelay or 0.0)
  if aiState and ((now or 0.0) - (aiState.lastItemCastTime or -999.0)) < cooldown then
    return false, 0.0, 0.0
  end

  local tierId = cfgTier.id or "standard"
  local sx = perception.selfX or 0.0
  local sz = perception.selfZ or 0.0
  local selfROut = perception.selfROut or (Config.BODY_RADIUS + Config.BASE_BLADE_LENGTH)
  local threats = perception.threats
  local tCount = perception.threatCount or 0

  -- 1. 恢复药（Potion）
  if itemId == HELD_ITEM.POTION then
    local hpRatio = perception.selfHpRatio or 1.0
    local aliveBlades = perception.selfAliveBlades or 0
    local nearestEnemy = find_nearest_non_shielded_dist(perception)

    if tierId == "novice" then
      if hpRatio <= (cfgTier.potionHpRatio or 0.25) then
        return true, 0.0, 0.0
      end
      return false, 0.0, 0.0
    end

    if tierId == "standard" then
      if (hpRatio <= (cfgTier.potionHpRatio or 0.38) and nearestEnemy <= 20.0)
        or (aliveBlades == 0 and nearestEnemy <= 15.0)
      then
        return true, 0.0, 0.0
      end
      return false, 0.0, 0.0
    end

    local bladeCount = (bot.stats and bot.stats.bladeCount) or Config.BASE_BLADE_COUNT
    local bladeRatio = bladeCount > 0 and (aliveBlades / bladeCount) or 0.0
    if (hpRatio <= (cfgTier.potionHpRatio or 0.42) and nearestEnemy <= 22.0)
      or (aliveBlades == 0 and nearestEnemy <= 18.0)
      or (bladeRatio <= (cfgTier.potionBladeRatio or 0.35) and nearestEnemy <= 14.0)
    then
      return true, 0.0, 0.0
    end
    return false, 0.0, 0.0
  end

  -- 2. 震撼弹（Flashbang, 30m 眩晕）：严禁对无敌敌空放
  if itemId == HELD_ITEM.FLASHBANG then
    if (perception.enemiesInFlashRange or 0) <= 0 then
      return false, 0.0, 0.0
    end
    local maxRange = cfgTier.useFlashbangRange or 25.0
    local validCount = 0
    local hasCloseThreat = false
    local hasEliteSnapThreat = false
    local hasNoviceTarget = false

    for i = 1, tCount do
      local t = threats[i]
      if t and not t.shielded and not t.stunned and (t.dist or 1e9) <= maxRange then
        validCount = validCount + 1
        if t.dist <= 10.0 then
          hasNoviceTarget = true
        end
        if t.dist <= 14.0 and (t.advRatio or 1.0) < 1.05 then
          hasCloseThreat = true
        end
        local snapDist = max(selfROut, t.rOut or selfROut) + 4.0
        if t.dist <= snapDist and (t.advRatio or 1.0) < 1.10 then
          hasEliteSnapThreat = true
        end
      end
    end

    if validCount == 0 then
      return false, 0.0, 0.0
    end

    if tierId == "novice" then
      if hasNoviceTarget and (not rng or rng.nextFloat() < 0.45) then
        return true, 0.0, 0.0
      end
      return false, 0.0, 0.0
    end

    if tierId == "standard" then
      local target = perception.bestTarget
      local canStunTarget = target ~= nil
        and not target.shielded
        and not target.stunned
        and (target.dist or 1e9) <= maxRange
      if canStunTarget or hasCloseThreat then
        return true, 0.0, 0.0
      end
      return false, 0.0, 0.0
    end

    if validCount >= 2 or hasEliteSnapThreat then
      return true, 0.0, 0.0
    end
    return false, 0.0, 0.0
  end

  -- 3. 冰雪球（Snowball, 30m 减速）：严禁对无敌敌空放
  if itemId == HELD_ITEM.SNOWBALL then
    if (perception.enemiesInSnowRange or 0) <= 0 then
      return false, 0.0, 0.0
    end
    local maxRange = cfgTier.useSnowballRange or 26.0
    local selfSpeed = (bot.stats and bot.stats.walkSpeed) or Config.BASE_WALK_SPEED

    if tierId == "novice" then
      for i = 1, tCount do
        local t = threats[i]
        if t and not t.shielded and not t.slowed and (t.dist or 1e9) <= maxRange then
          if not rng or rng.nextFloat() < 0.45 then
            return true, 0.0, 0.0
          end
          return false, 0.0, 0.0
        end
      end
      return false, 0.0, 0.0
    end

    if tierId == "standard" then
      local target = perception.bestTarget
      if target and not target.shielded and not target.slowed
        and (target.dist or 0.0) >= 10.0 and (target.dist or 1e9) <= maxRange
      then
        return true, 0.0, 0.0
      end
      for i = 1, tCount do
        local t = threats[i]
        if t and not t.shielded and not t.slowed and (t.dist or 1e9) <= 18.0 and (t.advRatio or 1.0) < 1.0 then
          return true, 0.0, 0.0
        end
      end
      return false, 0.0, 0.0
    end

    for i = 1, tCount do
      local t = threats[i]
      if t and not t.shielded and not t.slowed and (t.dist or 1e9) <= maxRange then
        local eSpeed = t.walkSpeed or Config.BASE_WALK_SPEED
        if eSpeed >= selfSpeed * 0.90 then
          return true, 0.0, 0.0
        end
      end
    end
    return false, 0.0, 0.0
  end

  -- 4. 传送符（Teleport, 10m 带安全方向）
  if itemId == HELD_ITEM.TELEPORT then
    local hpRatio = perception.selfHpRatio or 1.0
    local curIntent = (aiState and aiState.currentIntent) or INTENT.ROAM

    if cfgTier.canEscapeTeleport then
      local dangerThreat = nil
      for i = 1, tCount do
        local t = threats[i]
        if t and not t.shielded and (t.advRatio or 1.0) < 1.0 then
          dangerThreat = t
          break
        end
      end
      if dangerThreat then
        local triggerDist
        local hpGate = cfgTier.escapeTeleportHpRatio or 0.65
        if tierId == "novice" then
          triggerDist = 12.0
          if hpRatio <= hpGate and (dangerThreat.dist or 1e9) <= triggerDist then
            local dirX, dirZ = resolve_safe_teleport_dir(sx, sz, sx - dangerThreat.x, sz - dangerThreat.z)
            return true, dirX, dirZ
          end
        else
          triggerDist = max(selfROut, dangerThreat.rOut or selfROut) + (tierId == "elite" and 3.5 or 3.0)
          if (curIntent == INTENT.FLEE or hpRatio <= hpGate) and (dangerThreat.dist or 1e9) <= triggerDist then
            local dirX, dirZ = resolve_safe_teleport_dir(sx, sz, sx - dangerThreat.x, sz - dangerThreat.z)
            return true, dirX, dirZ
          end
        end
      end
    end

    local shieldLocked = perception.selfShielded
      and ((perception.selfShieldRemain or 0.0) > AiConfig.SHIELD_PRE_ENGAGE_SEC)
    if cfgTier.canOffensiveTeleport and not shieldLocked and (perception.selfAliveBlades or 0) > 0 then
      local target = perception.bestTarget
      if target and not target.shielded then
        local d = target.dist or 0.0
        local targetMaxHp = target.maxHp or Config.BASE_MAX_HEALTH
        local vulnerable = (target.aliveBlades == 0) or ((target.hp or 0.0) <= targetMaxHp * 0.35)
        if vulnerable and d >= 8.0 and d <= 13.0 then
          local dirX, dirZ = resolve_safe_teleport_dir(sx, sz, target.x - sx, target.z - sz)
          return true, dirX, dirZ
        end
      end
    end
  end

  return false, 0.0, 0.0
end

-- ============================================================================
-- 公开窄接口（仅 create_state 与 decide）
-- ============================================================================

---创建 Bot 全预分配可复用 AI 内部状态对象（零热路径表分配）
function ArenaBotBrain.create_state(botUid, tierId, archetypeId, rng)
  local resolvedTier = tierId or (rng and AiConfig.pick_tier(rng) or "standard")
  local resolvedArch = archetypeId or (rng and AiConfig.pick_archetype(rng) or "farmer")
  local orbitSign = (rng and rng.nextInt(0, 1) == 0) and 1 or -1
  local biasSeed = rng and rng.nextInt(1, 2147483646) or 1

  return {
    botUid = botUid,
    tier = resolvedTier,
    archetype = resolvedArch,
    orbitSign = orbitSign,
    powerBiasSeed = biasSeed,
    currentIntent = INTENT.ROAM,
    intentStartTime = 0.0,
    lastThinkTime = -999.0,
    lastItemCastTime = -999.0,
    pendingIntent = nil,
    pendingSince = 0.0,
    roamX = 0.0,
    roamZ = 0.0,
    roamExpireAt = 0.0,
    stuckCheckTime = 0.0,
    stuckCheckX = 0.0,
    stuckCheckZ = 0.0,
    stuckCount = 0,
    stuckEscapeUntil = 0.0,
    stuckDirX = 1.0,
    stuckDirZ = 0.0,
    enemyPosCache = {},
    enemyPosCacheCount = 0,
    perceptionBuf = new_perception_buffer(),
    scoresBuf = {
      [INTENT.FLEE] = 0.0,
      [INTENT.LOOT_ORB] = 0.0,
      [INTENT.FARM_ICE] = 0.0,
      [INTENT.ENGAGE] = 0.0,
      [INTENT.HUNT_LEADER] = 0.0,
      [INTENT.ROAM] = 0.25,
    },
    steerBuf = new_steering_buffer(),
    moveOut = {
      moveX = 0.0,
      moveZ = 0.0,
      stop = false,
      wantJump = false,
    },
    decisionOut = {
      intent = INTENT.ROAM,
      moveX = 0.0,
      moveZ = 0.0,
      stop = false,
      wantJump = false,
      castItem = false,
      castDirX = 0.0,
      castDirZ = 0.0,
    },
  }
end

---执行一次完整的 Bot 决策周期（感知 -> 效用打分 -> 迟滞切换 -> Steering -> 主动道具决策）
function ArenaBotBrain.decide(botSnap, aiState, worldView, now, lodLevel, rng)
  local tNow = now or 0.0
  local lod = lodLevel or 0
  local bot = botSnap.player
  local tier = AiConfig.get_tier(aiState.tier)
  local arch = AiConfig.get_archetype(aiState.archetype)
  local out = aiState.decisionOut

  -- 1. 零分配局部环境感知
  local perception = perceive(botSnap, aiState, worldView, tNow, lod, aiState.perceptionBuf)

  -- 眩晕期间严格禁止移动、跳跃与释放道具（R-061）
  if perception.selfStunned then
    out.intent = aiState.currentIntent
    out.moveX = 0.0
    out.moveZ = 0.0
    out.stop = true
    out.wantJump = false
    out.castItem = false
    out.castDirX = 0.0
    out.castDirZ = 0.0
    aiState.lastThinkTime = tNow
    return out
  end

  -- 2. 6 意图 Utility 效用打分
  local scores = score_intents(bot, perception, arch, aiState.scoresBuf)

  -- 3. Utility + Hysteresis 防抖状态机选择意图
  local curIntent = aiState.currentIntent or INTENT.ROAM
  local fleeScore = scores[INTENT.FLEE] or 0.0
  local emergencyFlee = (fleeScore >= 0.75)
    or ((perception.selfAliveBlades or 0) == 0 and fleeScore > 0.0)
  local shieldLocked = perception.selfShielded
    and ((perception.selfShieldRemain or 0.0) > AiConfig.SHIELD_PRE_ENGAGE_SEC)
  local shieldForceBreak = shieldLocked
    and (curIntent == INTENT.ENGAGE or curIntent == INTENT.HUNT_LEADER)
  local holdExpired = (tNow - (aiState.intentStartTime or 0.0)) >= AiConfig.INTENT_MIN_HOLD_SEC

  local bestIntent = INTENT.ROAM
  local bestScore = -1.0
  for i = 1, #INTENT_ORDER do
    local intent = INTENT_ORDER[i]
    local s = scores[intent] or 0.0
    if intent == curIntent and s > 0.0 and not emergencyFlee and not shieldForceBreak then
      s = s + AiConfig.HYSTERESIS_BONUS
    end
    if s > bestScore then
      bestScore = s
      bestIntent = intent
    end
  end

  local curRawScore = scores[curIntent] or 0.0
  if bestIntent ~= curIntent then
    if emergencyFlee or shieldForceBreak or curRawScore <= 0.0 or holdExpired then
      aiState.currentIntent = bestIntent
      aiState.intentStartTime = tNow
      aiState.pendingIntent = nil
      aiState.pendingSince = 0.0
    else
      if aiState.pendingIntent ~= bestIntent then
        aiState.pendingIntent = bestIntent
        aiState.pendingSince = tNow
      end
    end
  else
    aiState.pendingIntent = nil
    aiState.pendingSince = 0.0
  end

  local activeIntent = aiState.currentIntent

  -- 4. 12 方向 Context Steering 运动合成
  local move = compute_move_vector(
    bot, activeIntent, perception, aiState, tier, lod, rng, tNow, aiState.steerBuf, aiState.moveOut
  )

  -- 5. 四大主动持有道具触发决策（R-067）
  local castItem, castDirX, castDirZ = decide_held_item(
    bot, perception, aiState, tier, lod, tNow, rng
  )
  if castItem then
    aiState.lastItemCastTime = tNow
  end

  out.intent = activeIntent
  out.moveX = move.moveX
  out.moveZ = move.moveZ
  out.stop = move.stop
  out.wantJump = move.wantJump
  out.castItem = castItem
  out.castDirX = castDirX
  out.castDirZ = castDirZ
  aiState.lastThinkTime = tNow
  return out
end

return ArenaBotBrain
