local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology
local AiConfig = require("server.ai_bots.ai_config")
local StateMatrix = require("server.core.api").StateMatrix
local SpatialGrid = require("server.core.api").SpatialGrid

local STATIC_OBSTACLES = SpatialTopology.OBSTACLES
local STATIC_OBSTACLE_COUNT = #STATIC_OBSTACLES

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

local SLOT_COUNT = 12
local DIR_X = {}
local DIR_Z = {}
for k = 1, SLOT_COUNT do
  local angle = (k - 1) * (pi / 6.0)
  DIR_X[k] = cos(angle)
  DIR_Z[k] = sin(angle)
end

local gridQueryBuf = {}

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
      invulnerable = false,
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
    selfInvulnerable = false,
    selfInvulnerableRemain = 0.0,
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
    bestDrop = nil,
    bestDropX = 0.0,
    bestDropZ = 0.0,
    bestDropDist = 0.0,
    bestDropValue = 1.0,
    bestDropThreatNear = false,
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

local function insert_threat_sorted(outBuf, maxK, threatScore, enemySnap, enemyPlayer, ex, ey, ez, vx, vz, dist, distSq, ePower, advRatio, aliveBlades, invulnerable, stunned, slowed)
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
  slot.bodyRadius = enemySnap.bodyRadius
    or (enemyPlayer.stats and enemyPlayer.stats.bodyRadius)
    or Config.BODY_RADIUS
  slot.rOut = enemySnap.rOut or (slot.bodyRadius + (enemyPlayer.stats and enemyPlayer.stats.bladeLength or Config.BASE_BLADE_LENGTH))
  slot.power = ePower
  slot.advRatio = advRatio
  slot.aliveBlades = aliveBlades
  slot.hp = enemyPlayer.health or 0.0
  slot.maxHp = (enemyPlayer.stats and enemyPlayer.stats.maxHealth) or Config.BASE_MAX_HEALTH
  slot.walkSpeed = (enemyPlayer.stats and enemyPlayer.stats.walkSpeed) or Config.BASE_WALK_SPEED
  slot.invulnerable = invulnerable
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

local function scan_ice_ring(outBuf, iceGrid, cx, cz, ring, selfX, selfY, selfZ, needObstacles, selfPower, bot, selfHpRatio)
  local candCount = SpatialGrid.query_ring_raw(iceGrid, cx, cz, ring, gridQueryBuf, ring > 1)
  if candCount == 0 then
    return outBuf.bestIce ~= nil
  end

  local obsDistSqMax = AiConfig.OBSTACLE_AVOID_DIST * AiConfig.OBSTACLE_AVOID_DIST
  local obsMax = AiConfig.OBSTACLE_AVOID_MAX
  local heightThresh = AiConfig.ICE_HEIGHT_PENALTY_THRESHOLD
  local heightFactor = AiConfig.ICE_HEIGHT_PENALTY_FACTOR
  local channelBonus = AiConfig.ICE_CHANNEL_PREF_BONUS
  local sy = selfY or 0.0
  local bestIce = outBuf.bestIce
  local bestIceScore = -1.0

  for i = 1, candCount do
    local block = gridQueryBuf[i]
    if block and (block.hp or 0) > 0 then
      local by = block.y or 0.0
      local dy = abs(by - sy)
      local dx = block.x - selfX
      local dz = block.z - selfZ
      local d2 = dx * dx + dz * dz
      if needObstacles and dy <= heightThresh and d2 <= obsDistSqMax and outBuf.nearObstacleCount < obsMax then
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
      local verticalFactor = (dy > heightThresh) and heightFactor or 1.0
      local prefBonus = 1.0
      if dy <= heightThresh and (SpatialTopology.is_in_outer_ring(block.x, block.z) or SpatialTopology.is_in_cross_corridor(block.x, block.z)) then
        prefBonus = channelBonus
      end
      local score = rarityBonus * previewBonus * earlyRarePenalty * verticalFactor * prefBonus * (1.0 + 0.35 * (1.0 - hpRatio)) / (dist + 6.0)
      if score > bestIceScore then
        bestIceScore = score
        bestIce = block
        outBuf.bestIce = block
        outBuf.bestIceX = block.x
        outBuf.bestIceY = by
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
  local selfInvulnerable = StateMatrix.is_invulnerable(bot, now)
  local selfInvulnerableRemain = selfInvulnerable and max(0.0, (bot.invulnerableEnd or 0.0) - now) or 0.0

  outBuf.selfX = sx
  outBuf.selfY = sy
  outBuf.selfZ = sz
  local selfBodyRadius = botSnap.bodyRadius or (bot.stats and bot.stats.bodyRadius) or Config.BODY_RADIUS
  outBuf.selfROut = botSnap.rOut or (selfBodyRadius + (bot.stats and bot.stats.bladeLength or Config.BASE_BLADE_LENGTH))
  outBuf.selfPower = selfPower
  outBuf.selfAliveBlades = selfAliveBlades
  outBuf.selfBladeDamageRatio = selfBladeDamageRatio
  outBuf.selfHpRatio = maxHp > 0 and max(0.0, min(1.0, (bot.health or 0.0) / maxHp)) or 0.0
  outBuf.selfInvulnerable = selfInvulnerable
  outBuf.selfInvulnerableRemain = selfInvulnerableRemain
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
  outBuf.bestDrop = nil
  outBuf.bestDropDist = 0.0
  outBuf.bestDropValue = 1.0
  outBuf.bestDropThreatNear = false
  outBuf.nearObstacleCount = 0
  outBuf.leaderValid = false

  local cx, cz = SpatialGrid.cell_coords(sx, sz)
  local lod = lodLevel or 0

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
              if d2 <= 1600.0 then
                local dist = sqrt(d2)
                local eInvulnerable = StateMatrix.is_invulnerable(ePlayer, now)
                local eStunned = StateMatrix.is_stunned(ePlayer, now)
                local eSlowed = StateMatrix.is_slowed(ePlayer, now)
                if not eInvulnerable then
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

                local invulnerableMul = eInvulnerable and 0.12 or 1.0
                local dangerFactor = (ePower + 15.0) / (selfPower + 15.0)
                local threatScore = invulnerableMul * dangerFactor * (32.0 / (dist + 4.0))

                local slot = insert_threat_sorted(
                  outBuf, AiConfig.THREAT_TOP_K, threatScore,
                  eSnap, ePlayer, ex, ey, ez, vx, vz, dist, d2,
                  ePower, advRatio, eAliveBlades, eInvulnerable, eStunned, eSlowed
                )

                if slot and not eInvulnerable and dist <= 32.0 then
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

  local iceGrid = worldView.iceGrid
  local selfHpRatio = outBuf.selfHpRatio
  if iceGrid then
    local found = scan_ice_ring(outBuf, iceGrid, cx, cz, 1, sx, sy, sz, lod <= 1, selfPower, bot, selfHpRatio)
    if not found and lod <= 1 then
      scan_ice_ring(outBuf, iceGrid, cx, cz, 2, sx, sy, sz, false, selfPower, bot, selfHpRatio)
    end
  end

  if lod <= 1 then
    local bestDrop = nil
    local bestDropDist = 36.0
    local bestDropScore = -1.0
    local bestDropVal = 1.0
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
            if score > bestDropScore then
              bestDropScore = score
              bestDropDist = dist
              bestDropVal = val
              bestDrop = drop
            end
          end
        end
      end
    else
      local drops = worldView.worldDrops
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
              if score > bestDropScore then
                bestDropScore = score
                bestDropDist = dist
                bestDropVal = val
                bestDrop = drop
              end
            end
          end
        end
      end
    end

    if bestDrop then
      outBuf.bestDrop = bestDrop
      outBuf.bestDropX = bestDrop.x
      outBuf.bestDropZ = bestDrop.z
      outBuf.bestDropDist = bestDropDist
      outBuf.bestDropValue = bestDropVal
      local threats = outBuf.threats
      for i = 1, outBuf.threatCount do
        local t = threats[i]
        if not t.invulnerable and t.advRatio < 0.90 then
          local odx = t.x - bestDrop.x
          local odz = t.z - bestDrop.z
          if odx * odx + odz * odz <= 64.0 then
            outBuf.bestDropThreatNear = true
            break
          end
        end
      end
    end
  end

  local leaderInfo = worldView.leaderInfo
  if leaderInfo and leaderInfo.userId and leaderInfo.userId ~= botSnap.userId and leaderInfo.x ~= nil then
    local ldx = leaderInfo.x - sx
    local ldz = leaderInfo.z - sz
    local lDist = sqrt(ldx * ldx + ldz * ldz)
    outBuf.leaderUid = leaderInfo.userId
    outBuf.leaderX = leaderInfo.x
    outBuf.leaderZ = leaderInfo.z
    outBuf.leaderDist = lDist
    if leaderInfo.player and StateMatrix.is_alive(leaderInfo.player) and not StateMatrix.is_invulnerable(leaderInfo.player, now) then
      local lPower = evaluate_power(leaderInfo.player, false, tier, aiState and aiState.powerBiasSeed)
      outBuf.leaderAdvRatio = selfPower / (lPower + 10.0)
      outBuf.leaderValid = true
    end
  end

  return outBuf
end

local function find_active_threat(perception)
  local primary = perception.primaryThreat
  if primary and not primary.invulnerable then
    return primary
  end
  local threats = perception.threats
  local count = perception.threatCount or 0
  for i = 1, count do
    local t = threats[i]
    if t and not t.invulnerable then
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
  local selfInvulnerable = perception.selfInvulnerable == true
  local selfInvulnerableRemain = perception.selfInvulnerableRemain or 0.0
  local invulnerableLocked = selfInvulnerable and (selfInvulnerableRemain > AiConfig.INVULNERABLE_PRE_ENGAGE_SEC)

  local fleeScore = 0.0
  if not invulnerableLocked then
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

  local dropScore = 0.0
  if perception.bestDrop ~= nil then
    local closeBoost = (perception.bestDropDist or 99.0) <= 10.0 and 1.25 or 1.0
    local valueMul = clamp(perception.bestDropValue or 1.0, 0.75, 1.35)
    dropScore = 0.88
      * closeBoost
      * valueMul
      * dist_decay(perception.bestDropDist, 28.0)
      * (1.0 + 0.30 * selfBladeDamageRatio)
      * (arch.scav or 1.0)
    if perception.bestDropThreatNear and not invulnerableLocked then
      dropScore = dropScore * 0.25
    end
    dropScore = clamp(dropScore, 0.0, 1.5)
  end

  local iceScore = 0.0
  if perception.bestIce ~= nil then
    local rareBonus = perception.bestIceRare and 0.25 or 0.0
    local hpBonus = 0.20 * (1.0 - (perception.bestIceHpRatio or 1.0))
    local dmgBonus = 0.30 * selfBladeDamageRatio
    iceScore = (0.62 + rareBonus + hpBonus + dmgBonus)
      * dist_decay(perception.bestIceDist, 35.0)
      * (arch.farm or 1.0)
    if invulnerableLocked then
      iceScore = iceScore + 0.35
    end
    iceScore = clamp(iceScore, 0.0, 1.5)
  end

  local engageScore = 0.0
  local target = perception.bestTarget
  if not invulnerableLocked and selfAliveBlades > 0 and target ~= nil and not target.invulnerable then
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

  local huntScore = 0.0
  if not invulnerableLocked and selfAliveBlades > 0 and perception.leaderValid and (perception.leaderDist or 0.0) > 25.0 then
    local bladeLevel = (bot and bot.stats and bot.stats.bladeLevel) or Config.BASE_LEVEL
    if bladeLevel >= 3 or arch.id == "hunter" then
      huntScore = 0.55
        * dist_decay(perception.leaderDist, 120.0)
        * clamp(perception.leaderAdvRatio or 1.0, 0.4, 1.2)
        * (arch.hunt or 1.0)
      huntScore = clamp(huntScore, 0.0, 1.5)
    end
  end

  scores[INTENT.FLEE] = fleeScore
  scores[INTENT.LOOT_DROP] = dropScore
  scores[INTENT.FARM_ICE] = iceScore
  scores[INTENT.ENGAGE] = engageScore
  scores[INTENT.HUNT_LEADER] = huntScore
  scores[INTENT.ROAM] = 0.25

  return scores
end

local function sample_channel_roam_point(rng)
  local safe = SpatialTopology.SAFE_HALF_EXTENT
  local roll = rng.nextFloat()
  if roll < 0.45 then
    -- 外环发育带：r ∈ [76, 94]，裁剪在安全区内
    local angle = rng.nextFloat() * (2.0 * pi)
    local r = SpatialTopology.OUTER_RING.minRadius
      + rng.nextFloat() * (SpatialTopology.OUTER_RING.maxRadius - SpatialTopology.OUTER_RING.minRadius)
    local rx = clamp(cos(angle) * r, -safe, safe)
    local rz = clamp(sin(angle) * r, -safe, safe)
    return rx, rz
  elseif roll < 0.80 then
    -- 18m 十字主干道（主 Quad 外 |coord| ∈ [26, 90]）
    local halfW = SpatialTopology.CROSS_CORRIDORS.halfWidth - 1.0
    local inner = SpatialTopology.CROSS_CORRIDORS.innerClear
    local outer = safe - 4.0
    local along = inner + rng.nextFloat() * (outer - inner)
    local sign = (rng.nextInt(0, 1) == 0) and 1.0 or -1.0
    local lateral = (rng.nextFloat() * 2.0 - 1.0) * halfW
    if rng.nextInt(0, 1) == 0 then
      return lateral, sign * along
    end
    return sign * along, lateral
  else
    -- 宽坡入口锚点附近
    local entries = AiConfig.RAMP_ENTRIES
    local idx = rng.nextInt(1, #entries)
    local anchor = entries[idx]
    local jx = (rng.nextFloat() * 2.0 - 1.0) * 4.0
    local jz = (rng.nextFloat() * 2.0 - 1.0) * 4.0
    return clamp(anchor.x + jx, -safe, safe), clamp(anchor.z + jz, -safe, safe)
  end
end

local function ensure_roam_waypoint(aiState, sx, sz, now, rng)
  if not aiState then
    return 0.0, -35.0
  end
  local dx = (aiState.roamX or 0.0) - sx
  local dz = (aiState.roamZ or 0.0) - sz
  local reachSq = AiConfig.ROAM_REACH_DIST * AiConfig.ROAM_REACH_DIST
  local expired = (aiState.roamExpireAt or 0.0) <= now
  if expired or (dx * dx + dz * dz) <= reachSq then
    if rng then
      local pickedX, pickedZ = 0.0, -35.0
      for _ = 1, 6 do
        local cx, cz = sample_channel_roam_point(rng)
        if not SpatialTopology.is_point_blocked(cx, 0.0, cz, 1.5) then
          pickedX, pickedZ = cx, cz
          break
        end
      end
      aiState.roamX = pickedX
      aiState.roamZ = pickedZ
    else
      aiState.roamX = 0.0
      aiState.roamZ = -35.0
    end
    aiState.roamExpireAt = now + AiConfig.ROAM_TIMEOUT_SEC
  end
  return aiState.roamX, aiState.roamZ
end

local function find_nearest_ramp_entry(sx, sz)
  local entries = AiConfig.RAMP_ENTRIES
  local bestX, bestZ = 0.0, -26.0
  local bestD2 = 1e18
  for i = 1, #entries do
    local e = entries[i]
    local dx = e.x - sx
    local dz = e.z - sz
    local d2 = dx * dx + dz * dz
    if d2 < bestD2 then
      bestD2 = d2
      bestX = e.x
      bestZ = e.z
    end
  end
  return bestX, bestZ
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
    local sy = perception.selfY or 0.0
    local iceY = perception.bestIceY or 0.0
    local dx = perception.bestIceX - sx
    local dz = perception.bestIceZ - sz
    local d = sqrt(dx * dx + dz * dz)
    if abs(iceY - sy) > AiConfig.ICE_HEIGHT_PENALTY_THRESHOLD and d < 14.0 then
      local rampX, rampZ = find_nearest_ramp_entry(sx, sz)
      return rampX - sx, rampZ - sz
    end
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
      local dFight = max(rOut + (target.bodyRadius or Config.BODY_RADIUS) - 0.45, 1.6)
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
      if t and not t.invulnerable then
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

  if intent == INTENT.LOOT_DROP and perception.bestDrop then
    return perception.bestDropX - sx, perception.bestDropZ - sz
  end

  if intent == INTENT.HUNT_LEADER and perception.leaderValid then
    return perception.leaderX - sx, perception.leaderZ - sz
  end

  local rx, rz = ensure_roam_waypoint(aiState, sx, sz, now, rng)
  return rx - sx, rz - sz
end

local function has_nearby_static_obstacle(sx, sy, sz, margin)
  if sy >= (SpatialTopology.L1_Y - 1e-6) then
    return false
  end
  for i = 1, STATIC_OBSTACLE_COUNT do
    local ob = STATIC_OBSTACLES[i]
    if sx >= (ob.minX - margin) and sx <= (ob.maxX + margin)
      and sz >= (ob.minZ - margin) and sz <= (ob.maxZ + margin)
    then
      return true
    end
  end
  return false
end

local function apply_danger_fields(danger, interest, step, intent, perception, aiState, sx, sy, sz, rBody, desX, desZ)
  local threats = perception.threats
  local tCount = perception.threatCount or 0
  local isFlee = (intent == INTENT.FLEE)
  for i = 1, tCount do
    local t = threats[i]
    if t and not t.invulnerable and (isFlee or (t.advRatio or 1.0) < 0.92) then
      local dSafe = (t.rOut or ((t.bodyRadius or Config.BODY_RADIUS) + Config.BASE_BLADE_LENGTH)) + rBody + 1.8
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

  -- 静态立体障碍（中央 12m 核心、SE 粗柱、四大卫星 Quad 墙基）射线斥力与切向滑墙引导
  local lookahead = AiConfig.STATIC_OBSTACLE_LOOKAHEAD
  local pad = rBody + AiConfig.STATIC_OBSTACLE_PAD
  if has_nearby_static_obstacle(sx, sy, sz, lookahead + pad) then
    local tangentBonus = AiConfig.STATIC_OBSTACLE_TANGENT_BONUS
    local bestTx, bestTz = 0.0, 0.0
    local hasTangent = false
    for k = 1, SLOT_COUNT, step do
      local ex = sx + DIR_X[k] * lookahead
      local ez = sz + DIR_Z[k] * lookahead
      local hit, t, nx, nz = SpatialTopology.raycast_obstacles_2d(sx, sz, ex, ez, sy, pad, false)
      if hit and (nx ~= 0.0 or nz ~= 0.0) then
        local val = clamp(1.0 - (t or 0.0) * 0.68, 0.40, 1.0)
        if val > danger[k] then
          danger[k] = val
        end
        if not hasTangent and (interest[k] or 0.0) >= 0.55 then
          local tx1, tz1 = -nz, nx
          local dot1 = tx1 * desX + tz1 * desZ
          if abs(dot1) < 0.08 then
            bestTx = tx1 * breakSign
            bestTz = tz1 * breakSign
          elseif dot1 > 0.0 then
            bestTx, bestTz = tx1, tz1
          else
            bestTx, bestTz = -tx1, -tz1
          end
          hasTangent = true
        end
      end
    end
    if hasTangent then
      for k = 1, SLOT_COUNT, step do
        local tAlign = DIR_X[k] * bestTx + DIR_Z[k] * bestTz
        if tAlign > 0.35 and danger[k] < 0.5 then
          interest[k] = interest[k] + tAlign * tangentBonus
        end
      end
    end
  end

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

local function apply_anti_stuck(aiState, sx, sy, sz, mx, mz, now, rng, outMove)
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
      local ex, ez
      local checkDist = AiConfig.STUCK_OBSTACLE_CHECK_DIST
      local hitObs, _, nx, nz = SpatialTopology.raycast_obstacles_2d(
        sx, sz, sx + mx * checkDist, sz + mz * checkDist, sy or 0.0, 0.9, false
      )
      if hitObs and (nx ~= 0.0 or nz ~= 0.0) then
        local sign = ((aiState.orbitSign or 1) * ((count % 2 == 1) and 1 or -1))
        local tx = -nz * sign
        local tz = nx * sign
        ex = tx * 0.85 + nx * 0.52
        ez = tz * 0.85 + nz * 0.52
      else
        local sign = (rng and rng.nextInt(0, 1) == 0) and 1.0 or -1.0
        ex, ez = rotate_xz(mx, mz, sign * AiConfig.STUCK_ESCAPE_ANGLE_RAD)
      end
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
  local sy = perception.selfY or 0.0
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
    local lookahead = AiConfig.STATIC_OBSTACLE_LOOKAHEAD
    local pad = rBody + AiConfig.STATIC_OBSTACLE_PAD
    if has_nearby_static_obstacle(sx, sy, sz, lookahead + pad) then
      local hit, _, nx, nz = SpatialTopology.raycast_obstacles_2d(
        sx, sz, sx + desX * lookahead, sz + desZ * lookahead, sy, pad, false
      )
      if hit and (nx ~= 0.0 or nz ~= 0.0) then
        local sign = (aiState and aiState.orbitSign == -1) and -1.0 or 1.0
        desX = (-nz * sign) * 0.85 + nx * 0.35
        desZ = (nx * sign) * 0.85 + nz * 0.35
      end
    end
    local nx, nz, normOk = normalize_xz(desX, desZ)
    if normOk then
      move.moveX, move.moveZ = nx, nz
    else
      move.moveX, move.moveZ = 1.0, 0.0
    end
    return move
  end

  local step = (lod == 1) and 2 or 1
  local interest = steerBuf.interest
  local danger = steerBuf.danger
  for k = 1, SLOT_COUNT, step do
    local dot = DIR_X[k] * desX + DIR_Z[k] * desZ
    interest[k] = dot > 0.0 and dot or 0.0
    danger[k] = 0.0
  end

  apply_danger_fields(danger, interest, step, intent, perception, aiState, sx, sy, sz, rBody, desX, desZ)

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

  if lod <= 1 and not perception.selfStunned then
    mx, mz = apply_anti_stuck(aiState, sx, sy, sz, mx, mz, now or 0.0, rng, move)
  end

  move.moveX = mx
  move.moveZ = mz
  return move
end

local function find_nearest_non_invulnerable_dist(perception)
  local threats = perception.threats
  local count = perception.threatCount or 0
  local bestDist = 1e9
  for i = 1, count do
    local t = threats[i]
    if t and not t.invulnerable and (t.dist or 1e9) < bestDist then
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
  local selfROut = perception.selfROut
    or (((bot.stats and bot.stats.bodyRadius) or Config.BODY_RADIUS) + Config.BASE_BLADE_LENGTH)
  local threats = perception.threats
  local tCount = perception.threatCount or 0

  if itemId == HELD_ITEM.POTION then
    local hpRatio = perception.selfHpRatio or 1.0
    local aliveBlades = perception.selfAliveBlades or 0
    local nearestEnemy = find_nearest_non_invulnerable_dist(perception)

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
      if t and not t.invulnerable and not t.stunned and (t.dist or 1e9) <= maxRange then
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
        and not target.invulnerable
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

  if itemId == HELD_ITEM.SNOWBALL then
    if (perception.enemiesInSnowRange or 0) <= 0 then
      return false, 0.0, 0.0
    end
    local maxRange = cfgTier.useSnowballRange or 26.0
    local selfSpeed = (bot.stats and bot.stats.walkSpeed) or Config.BASE_WALK_SPEED

    if tierId == "novice" then
      for i = 1, tCount do
        local t = threats[i]
        if t and not t.invulnerable and not t.slowed and (t.dist or 1e9) <= maxRange then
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
      if target and not target.invulnerable and not target.slowed
        and (target.dist or 0.0) >= 10.0 and (target.dist or 1e9) <= maxRange
      then
        return true, 0.0, 0.0
      end
      for i = 1, tCount do
        local t = threats[i]
        if t and not t.invulnerable and not t.slowed and (t.dist or 1e9) <= 18.0 and (t.advRatio or 1.0) < 1.0 then
          return true, 0.0, 0.0
        end
      end
      return false, 0.0, 0.0
    end

    for i = 1, tCount do
      local t = threats[i]
      if t and not t.invulnerable and not t.slowed and (t.dist or 1e9) <= maxRange then
        local eSpeed = t.walkSpeed or Config.BASE_WALK_SPEED
        if eSpeed >= selfSpeed * 0.90 then
          return true, 0.0, 0.0
        end
      end
    end
    return false, 0.0, 0.0
  end

  if itemId == HELD_ITEM.TELEPORT then
    local hpRatio = perception.selfHpRatio or 1.0
    local curIntent = (aiState and aiState.currentIntent) or INTENT.ROAM

    if cfgTier.canEscapeTeleport then
      local dangerThreat = nil
      for i = 1, tCount do
        local t = threats[i]
        if t and not t.invulnerable and (t.advRatio or 1.0) < 1.0 then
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

    local invulnerableLocked = perception.selfInvulnerable
      and ((perception.selfInvulnerableRemain or 0.0) > AiConfig.INVULNERABLE_PRE_ENGAGE_SEC)
    if cfgTier.canOffensiveTeleport and not invulnerableLocked and (perception.selfAliveBlades or 0) > 0 then
      local target = perception.bestTarget
      if target and not target.invulnerable then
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
      [INTENT.LOOT_DROP] = 0.0,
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

function ArenaBotBrain.decide(botSnap, aiState, worldView, now, lodLevel, rng)
  local tNow = now or 0.0
  local lod = lodLevel or 0
  local bot = botSnap.player
  local tier = AiConfig.get_tier(aiState.tier)
  local arch = AiConfig.get_archetype(aiState.archetype)
  local out = aiState.decisionOut

  local perception = perceive(botSnap, aiState, worldView, tNow, lod, aiState.perceptionBuf)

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

  local scores = score_intents(bot, perception, arch, aiState.scoresBuf)

  local curIntent = aiState.currentIntent or INTENT.ROAM
  local fleeScore = scores[INTENT.FLEE] or 0.0
  local emergencyFlee = (fleeScore >= 0.75)
    or ((perception.selfAliveBlades or 0) == 0 and fleeScore > 0.0)
  local invulnerableLocked = perception.selfInvulnerable
    and ((perception.selfInvulnerableRemain or 0.0) > AiConfig.INVULNERABLE_PRE_ENGAGE_SEC)
  local invulnerableForceBreak = invulnerableLocked
    and (curIntent == INTENT.ENGAGE or curIntent == INTENT.HUNT_LEADER)
  local holdExpired = (tNow - (aiState.intentStartTime or 0.0)) >= AiConfig.INTENT_MIN_HOLD_SEC

  local bestIntent = INTENT.ROAM
  local bestScore = -1.0
  for i = 1, #INTENT_ORDER do
    local intent = INTENT_ORDER[i]
    local s = scores[intent] or 0.0
    if intent == curIntent and s > 0.0 and not emergencyFlee and not invulnerableForceBreak then
      s = s + AiConfig.HYSTERESIS_BONUS
    end
    if s > bestScore then
      bestScore = s
      bestIntent = intent
    end
  end

  local curRawScore = scores[curIntent] or 0.0
  if bestIntent ~= curIntent then
    if emergencyFlee or invulnerableForceBreak or curRawScore <= 0.0 or holdExpired then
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

  local move = compute_move_vector(
    bot, activeIntent, perception, aiState, tier, lod, rng, tNow, aiState.steerBuf, aiState.moveOut
  )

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
