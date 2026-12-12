local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology
local AiConfig = require("server.ai_bots.ai_config")
local CoreApi = require("server.core.api")
local StateMatrix = CoreApi.StateMatrix
local SpatialGrid = CoreApi.SpatialGrid

local AiPerception = {}

local HELD_ITEM = Config.HELD_ITEM

local floor = math.floor
local sqrt = math.sqrt
local abs = math.abs
local max = math.max
local min = math.min
local byte = string.byte
local tostring = tostring
local pairs = pairs

local TIME_EPS = 1e-9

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

function AiPerception.new_buffer()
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
      bodyRadius = Config.BODY_RADIUS,
      rOut = 0.0,
      power = 0.0,
      advRatio = 1.0,
      aliveBlades = 0,
      hp = 0.0,
      maxHp = 100.0,
      walkSpeed = 6.0,
      invulnerable = false,
      protected = false,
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
    selfProtected = false,
    selfProtectedRemain = 0.0,
    protectedLocked = false,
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
    bestIceY = 0.0,
    bestIceZ = 0.0,
    bestIceDist = 0.0,
    bestIceRare = false,
    bestIceHpRatio = 1.0,
    bestDrop = nil,
    bestDropX = 0.0,
    bestDropY = 0.0,
    bestDropZ = 0.0,
    bestDropDist = 0.0,
    bestDropValue = 1.0,
    bestDropThreatNear = false,
    nearObstacleCount = 0,
    nearObstacles = nearObstacles,
    leaderUid = nil,
    leaderX = 0.0,
    leaderY = 0.0,
    leaderZ = 0.0,
    leaderDist = 0.0,
    leaderAdvRatio = 1.0,
    leaderValid = false,
    isWallClimbing = false,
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

local function insert_threat_sorted(
  outBuf, maxK, threatScore, enemySnap, enemyPlayer,
  ex, ey, ez, vx, vz, dist, distSq, ePower, advRatio,
  aliveBlades, invulnerable, protected, stunned, slowed
)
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
  slot.protected = protected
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

function AiPerception.perceive(botSnap, aiState, worldView, now, lodLevel, outBuf)
  local bot = botSnap.player
  local tier = AiConfig.get_tier(aiState and aiState.tier)
  local sx, sy, sz = botSnap.x, botSnap.y or 0.0, botSnap.z

  local selfPower, selfAliveBlades, selfBladeDamageRatio = evaluate_power(bot, true, tier, nil)
  local maxHp = (bot.stats and bot.stats.maxHealth) or Config.BASE_MAX_HEALTH
  local selfInvulnerable = StateMatrix.is_invulnerable(bot, now)
  local selfInvulnerableRemain = selfInvulnerable and max(0.0, (bot.invulnerableEnd or 0.0) - now) or 0.0
  -- AI 视角下无敌优先于保护：仅排除无敌后记为纯保护态
  local selfPureProtected = (not selfInvulnerable) and StateMatrix.is_protected(bot, now)
  local selfProtectedRemain = selfPureProtected and max(0.0, (bot.protectedEnd or 0.0) - now) or 0.0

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
  outBuf.selfProtected = selfPureProtected
  outBuf.selfProtectedRemain = selfProtectedRemain
  outBuf.protectedLocked = selfPureProtected and (selfProtectedRemain > AiConfig.PROTECTED_PRE_ENGAGE_SEC)
  outBuf.selfStunned = StateMatrix.is_stunned(bot, now)
  outBuf.selfSlowed = StateMatrix.is_slowed(bot, now)

  outBuf.threatCount = 0
  outBuf.primaryThreat = nil
  outBuf.bestTarget = nil
  outBuf.bestTargetScore = -1.0
  outBuf.enemiesInFlashRange = 0
  outBuf.enemiesInSnowRange = 0
  outBuf.bestIce = nil
  outBuf.bestIceY = 0.0
  outBuf.bestIceDist = 0.0
  outBuf.bestDrop = nil
  outBuf.bestDropY = 0.0
  outBuf.bestDropDist = 0.0
  outBuf.bestDropValue = 1.0
  outBuf.bestDropThreatNear = false
  outBuf.nearObstacleCount = 0
  outBuf.leaderY = 0.0
  outBuf.leaderValid = false
  local climbPhase = aiState and aiState.climbPhase or 0
  outBuf.isWallClimbing = (climbPhase == AiConfig.CLIMB_PHASE.CLIMB_SEG1 or climbPhase == AiConfig.CLIMB_PHASE.CLIMB_SEG2)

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
                -- AI 视角下无敌优先于保护：slot.protected 仅表示排除无敌后的纯保护态
                local ePureProtected = (not eInvulnerable) and StateMatrix.is_protected(ePlayer, now)
                local eStunned = StateMatrix.is_stunned(ePlayer, now)
                local eSlowed = StateMatrix.is_slowed(ePlayer, now)
                if not eInvulnerable and not ePureProtected and abs(sy - ey) <= maxH then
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

                local statusMul = 1.0
                if ePureProtected then
                  statusMul = 0.12
                elseif eInvulnerable then
                  if selfInvulnerable then
                    statusMul = 0.12
                  elseif eAliveBlades > 0 then
                    statusMul = 2.0
                    if advRatio > 0.25 then
                      advRatio = 0.25
                    end
                  else
                    statusMul = 1.25
                    if advRatio > 0.55 then
                      advRatio = 0.55
                    end
                  end
                end
                local dangerFactor = (ePower + 15.0) / (selfPower + 15.0)
                local threatScore = statusMul * dangerFactor * (32.0 / (dist + 4.0))

                local slot = insert_threat_sorted(
                  outBuf, AiConfig.THREAT_TOP_K, threatScore,
                  eSnap, ePlayer, ex, ey, ez, vx, vz, dist, d2,
                  ePower, advRatio, eAliveBlades, eInvulnerable, ePureProtected, eStunned, eSlowed
                )

                if slot and not eInvulnerable and not ePureProtected and dist <= 32.0 then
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
      outBuf.bestDropY = bestDrop.y or 0.0
      outBuf.bestDropZ = bestDrop.z
      outBuf.bestDropDist = bestDropDist
      outBuf.bestDropValue = bestDropVal
      if not selfInvulnerable then
        local threats = outBuf.threats
        for i = 1, outBuf.threatCount do
          local t = threats[i]
          if not t.protected and (t.invulnerable or t.advRatio < 0.90) then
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
  end

  local leaderInfo = worldView.leaderInfo
  if leaderInfo and leaderInfo.userId and leaderInfo.userId ~= botSnap.userId and leaderInfo.x ~= nil then
    local ldx = leaderInfo.x - sx
    local ldz = leaderInfo.z - sz
    local lDist = sqrt(ldx * ldx + ldz * ldz)
    outBuf.leaderUid = leaderInfo.userId
    outBuf.leaderX = leaderInfo.x
    outBuf.leaderY = leaderInfo.y or 0.0
    outBuf.leaderZ = leaderInfo.z
    outBuf.leaderDist = lDist
    if leaderInfo.player
      and StateMatrix.is_alive(leaderInfo.player)
      and not StateMatrix.is_invulnerable(leaderInfo.player, now)
      and not StateMatrix.is_protected(leaderInfo.player, now)
    then
      local lPower = evaluate_power(leaderInfo.player, false, tier, aiState and aiState.powerBiasSeed)
      outBuf.leaderAdvRatio = selfPower / (lPower + 10.0)
      outBuf.leaderValid = true
    end
  end

  return outBuf
end

return AiPerception
