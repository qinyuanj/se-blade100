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

local function new_enemy_slot()
  return {
    userId = nil,
    player = nil,
    x = 0.0,
    y = 0.0,
    z = 0.0,
    vx = 0.0,
    vz = 0.0,
    dist = 0.0,
    horizDist = 0.0,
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
    crossLayer = false,
    hopKind = "same",
    hopPortalId = nil,
    isDropAmbush = false,
    tacticMul = 1.0,
  }
end

function AiPerception.new_buffer()
  local threats = {}
  for i = 1, AiConfig.THREAT_TOP_K do
    threats[i] = new_enemy_slot()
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
    selfWalkSpeed = Config.BASE_WALK_SPEED,
    selfPlatformId = "plat_l0",
    threatCount = 0,
    threats = threats,
    primaryThreat = nil,
    crossTargetSlot = new_enemy_slot(),
    bestTarget = nil,
    bestTargetScore = -1.0,
    enemiesInFlashRange = 0,
    enemiesInSnowRange = 0,
    bestIce = nil,
    bestIceScore = -1.0,
    bestIceX = 0.0,
    bestIceY = 0.0,
    bestIceZ = 0.0,
    bestIceDist = 0.0,
    bestIceRare = false,
    bestIceHpRatio = 1.0,
    bestIceLayerMul = 1.0,
    bestIceHopKind = nil,
    bestIceHopPortalId = nil,
    bestDrop = nil,
    bestDropX = 0.0,
    bestDropY = 0.0,
    bestDropZ = 0.0,
    bestDropDist = 0.0,
    bestDropValue = 1.0,
    bestDropThreatNear = false,
    bestDropHopKind = nil,
    bestDropHopPortalId = nil,
    nearObstacleCount = 0,
    nearObstacles = nearObstacles,
    leaderUid = nil,
    leaderX = 0.0,
    leaderY = 0.0,
    leaderZ = 0.0,
    leaderDist = 0.0,
    leaderAdvRatio = 1.0,
    leaderCrossLayer = false,
    leaderLayerMul = 1.0,
    leaderHopKind = nil,
    leaderHopPortalId = nil,
    leaderValid = false,
    escapeHopKind = nil,
    escapePortal = nil,
    escapeEntryX = 0.0,
    escapeEntryZ = 0.0,
    escapeExitX = 0.0,
    escapeExitZ = 0.0,
    escapeEntryDist = 0.0,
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
  slot.horizDist = dist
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
  slot.crossLayer = false
  slot.hopKind = "same"
  slot.hopPortalId = nil
  slot.isDropAmbush = false
  slot.tacticMul = 1.0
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

local function resolve_effective_path(
  sx, sy, sz, selfPlat,
  tx, ty, tz, horizDist,
  walkSpeed, activeCounts, blacklist, now, climbExtra
)
  local gY = ty or 0.0
  -- 地面 L0 -> L0 与二层王座 L2 -> L2 同层快路径短路，免除平台与门户遍历
  if selfPlat == "plat_l0" and gY < 3.1 then
    return horizDist, "same", nil
  end
  if selfPlat == "plat_l2_throne" and gY >= 6.8 then
    return horizDist, "same", nil
  end
  local kind, portal, _, _, _, _, costSec = SpatialTopology.query_cross_layer_next_hop(
    sx, sy, sz,
    tx, gY, tz,
    activeCounts,
    blacklist,
    now,
    walkSpeed,
    AiConfig.CLIMB_CONGESTION_THRESHOLD,
    AiConfig.CLIMB_CONGESTION_PENALTY_SEC,
    climbExtra
  )
  if kind == nil then
    return nil, nil, nil
  end
  local effDist = (costSec or 0.0) * walkSpeed
  if effDist < horizDist then
    effDist = horizDist
  end
  return effDist, kind, portal
end

local function eval_high_layer_mul(targetY, selfY, isHighValue, tier, roleMul)
  local ty = targetY or 0.0
  local sy = selfY or 0.0
  if abs(ty - sy) <= Config.MAX_HEIGHT_DIFF then
    if ty >= 6.0 then
      return max(1.0, (tier.throneValueMul or 1.0) * 0.88)
    end
    return 1.0
  end
  if ty > sy + Config.MAX_HEIGHT_DIFF then
    local baseMul = (ty >= 6.0) and (tier.throneValueMul or 1.0) or (tier.highLayerValueMul or 1.0)
    if not isHighValue then
      return min(1.0, baseMul) * 0.92
    end
    return clamp(baseMul * (roleMul or 1.0) * 1.15, 0.40, 2.15)
  end
  return 1.0
end

local function scan_ice_ring(
  outBuf, iceGrid, cx, cz, ring,
  selfX, selfY, selfZ, selfPlat,
  needObstacles, selfPower, bot, selfHpRatio,
  tier, arch, walkSpeed, activeCounts, blacklist, now, climbExtra
)
  local candCount = SpatialGrid.query_ring_raw(iceGrid, cx, cz, ring, gridQueryBuf, ring > 1)
  if candCount == 0 then
    return outBuf.bestIce ~= nil
  end

  local obsDistSqMax = AiConfig.OBSTACLE_AVOID_DIST * AiConfig.OBSTACLE_AVOID_DIST
  local obsMax = AiConfig.OBSTACLE_AVOID_MAX
  local heightThresh = Config.MAX_HEIGHT_DIFF
  local channelBonus = AiConfig.ICE_CHANNEL_PREF_BONUS
  local sy = selfY or 0.0
  local bestIce = outBuf.bestIce
  local bestIceScore = outBuf.bestIceScore or -1.0
  local highIceRoleMul = arch.highLayerIceMul or 1.0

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

      local horizDist = sqrt(d2)
      local isRare = block.kind == Config.ICE_KIND.RARE
      local maxHp = block.maxHp or (isRare and Config.ICE_RARE_HP or Config.ICE_NORMAL_HP)
      local hpRatio = maxHp > 0 and (block.hp / maxHp) or 1.0
      local rarityBonus = isRare and 1.48 or 1.0
      local previewBonus = eval_reward_priority(bot, block.rewardKind, block.rewardId, selfHpRatio)
      local earlyRarePenalty = (isRare and selfPower < 95.0 and dy <= heightThresh) and 0.88 or 1.0
      local layerMul = eval_high_layer_mul(by, sy, isRare or previewBonus >= 1.30, tier, highIceRoleMul)
      local prefBonus = 1.0
      if dy <= heightThresh and (SpatialTopology.is_in_outer_ring(block.x, block.z) or SpatialTopology.is_in_cross_corridor(block.x, block.z)) then
        prefBonus = channelBonus
      end
      local numerator = rarityBonus * previewBonus * earlyRarePenalty * layerMul * prefBonus * (1.0 + 0.35 * (1.0 - hpRatio))
      -- Branch-and-Bound：先以物理可达距离下界剪枝，避免对无望超越当前最优的异层冰块做拓扑寻路
      local minEffDist = horizDist
      if by > sy + heightThresh then
        local climbMinDist = (by - sy) * (walkSpeed / 4.6)
        if climbMinDist > minEffDist then
          minEffDist = climbMinDist
        end
      end
      if (numerator / (minEffDist + 6.0)) > bestIceScore then
        local effDist, hopKind, hopPortal = resolve_effective_path(
          selfX, sy, selfZ, selfPlat,
          block.x, by, block.z, horizDist,
          walkSpeed, activeCounts, blacklist, now, climbExtra
        )
        if effDist ~= nil then
          local score = numerator / (effDist + 6.0)
          if score > bestIceScore then
            bestIceScore = score
            bestIce = block
            outBuf.bestIce = block
            outBuf.bestIceScore = score
            outBuf.bestIceX = block.x
            outBuf.bestIceY = by
            outBuf.bestIceZ = block.z
            outBuf.bestIceDist = effDist
            outBuf.bestIceRare = isRare
            outBuf.bestIceHpRatio = hpRatio
            outBuf.bestIceLayerMul = layerMul
            outBuf.bestIceHopKind = hopKind
            outBuf.bestIceHopPortalId = hopPortal and hopPortal.id or nil
          end
        end
      end
    end
  end

  return bestIce ~= nil
end

local function evaluate_drop_candidate(
  drop, sx, sy, sz, selfPlat, bot, selfHpRatio,
  tier, crossLootMul, walkSpeed, activeCounts, blacklist, now, climbExtra,
  bestDropScore
)
  local dy = drop.y or 0.0
  local dx = drop.x - sx
  local dz = drop.z - sz
  local d2 = dx * dx + dz * dz
  if d2 >= 2304.0 then
    return nil
  end
  local horizDist = sqrt(d2)
  local rawVal = eval_reward_priority(bot, drop.rewardKind, drop.rewardId, selfHpRatio)
  local layerMul = eval_high_layer_mul(dy, sy, true, tier, crossLootMul)
  local val = rawVal * layerMul
  if (val / (horizDist + 4.0)) <= bestDropScore then
    return nil
  end
  local effDist, hopKind, hopPortal = resolve_effective_path(
    sx, sy, sz, selfPlat,
    drop.x, dy, drop.z, horizDist,
    walkSpeed, activeCounts, blacklist, now, climbExtra
  )
  if effDist == nil then
    return nil
  end
  local score = val / (effDist + 4.0)
  if score <= bestDropScore then
    return nil
  end
  return score, effDist, val, hopKind, hopPortal
end

function AiPerception.perceive(botSnap, aiState, worldView, now, lodLevel, outBuf)
  local bot = botSnap.player
  local tier = AiConfig.get_tier(aiState and aiState.tier)
  local arch = AiConfig.get_archetype(aiState and aiState.archetype)
  local sx, sy, sz = botSnap.x, botSnap.y or 0.0, botSnap.z
  local rawWalkSpeed = StateMatrix.effective_walk_speed(bot, now)
  local walkSpeed = (rawWalkSpeed and rawWalkSpeed > 0.5) and rawWalkSpeed or Config.BASE_WALK_SPEED
  local selfPlat = (sy < 0.10) and "plat_l0" or SpatialTopology.resolve_platform_id(sx, sy, sz)
  local activeCounts = worldView and worldView.activeClimbersBySlot or nil
  local blacklist = aiState and aiState.climbBlacklistUntil or nil
  local climbExtra = tier.climbExtraCostSec or 0.0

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
  outBuf.selfWalkSpeed = walkSpeed
  outBuf.selfPlatformId = selfPlat

  outBuf.threatCount = 0
  outBuf.primaryThreat = nil
  outBuf.bestTarget = nil
  outBuf.bestTargetScore = -1.0
  outBuf.enemiesInFlashRange = 0
  outBuf.enemiesInSnowRange = 0
  outBuf.bestIce = nil
  outBuf.bestIceScore = -1.0
  outBuf.bestIceY = 0.0
  outBuf.bestIceDist = 0.0
  outBuf.bestIceLayerMul = 1.0
  outBuf.bestIceHopKind = nil
  outBuf.bestIceHopPortalId = nil
  outBuf.bestDrop = nil
  outBuf.bestDropY = 0.0
  outBuf.bestDropDist = 0.0
  outBuf.bestDropValue = 1.0
  outBuf.bestDropThreatNear = false
  outBuf.bestDropHopKind = nil
  outBuf.bestDropHopPortalId = nil
  outBuf.nearObstacleCount = 0
  outBuf.leaderY = 0.0
  outBuf.leaderCrossLayer = false
  outBuf.leaderLayerMul = 1.0
  outBuf.leaderHopKind = nil
  outBuf.leaderHopPortalId = nil
  outBuf.leaderValid = false
  outBuf.escapeHopKind = nil
  outBuf.escapePortal = nil
  outBuf.escapeEntryX = 0.0
  outBuf.escapeEntryZ = 0.0
  outBuf.escapeExitX = 0.0
  outBuf.escapeExitZ = 0.0
  outBuf.escapeEntryDist = 0.0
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
            local dy = abs(sy - ey)
            local ex, ez = eSnap.x, eSnap.z
            local dx = ex - sx
            local dz = ez - sz
            local d2 = dx * dx + dz * dz
            if d2 <= 1600.0 then
              local horizDist = sqrt(d2)
              local eInvulnerable = StateMatrix.is_invulnerable(ePlayer, now)
              local ePureProtected = (not eInvulnerable) and StateMatrix.is_protected(ePlayer, now)
              local eStunned = StateMatrix.is_stunned(ePlayer, now)
              local eSlowed = StateMatrix.is_slowed(ePlayer, now)

              if dy <= maxH then
                -- 同层对手 (|ΔY| <= 2.5m)：计入威胁避让、近身道具范围与同层进攻目标
                if not eInvulnerable and not ePureProtected then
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
                local threatScore = statusMul * dangerFactor * (32.0 / (horizDist + 4.0))

                local slot = insert_threat_sorted(
                  outBuf, AiConfig.THREAT_TOP_K, threatScore,
                  eSnap, ePlayer, ex, ey, ez, vx, vz, horizDist, d2,
                  ePower, advRatio, eAliveBlades, eInvulnerable, ePureProtected, eStunned, eSlowed
                )

                if slot and not eInvulnerable and not ePureProtected and horizDist <= 32.0 then
                  local eMaxHp = (ePlayer.stats and ePlayer.stats.maxHealth) or Config.BASE_MAX_HEALTH
                  local vulnBonus = (eAliveBlades == 0 or (ePlayer.health or 0) <= (eMaxHp * 0.35)) and 1.35 or 1.0
                  local ccBonus = (eStunned or eSlowed) and 1.25 or 1.0
                  local targetScore = advRatio * vulnBonus * ccBonus * (26.0 / (horizDist + 5.0))
                  if targetScore > outBuf.bestTargetScore then
                    outBuf.bestTargetScore = targetScore
                    outBuf.bestTarget = slot
                  end
                end
              elseif lod == 0 and selfAliveBlades > 0 and not eInvulnerable and not ePureProtected then
                -- 异层对手 (|ΔY| > 2.5m)：绝不写入 threats（严格威胁隔离），仅按门户等效路径评估登台追猎或居高跳落收割
                local ePower, eAliveBlades = evaluate_power(ePlayer, false, tier, biasSeed)
                local advRatio = selfPower / (ePower + 10.0)
                local eMaxHp = (ePlayer.stats and ePlayer.stats.maxHealth) or Config.BASE_MAX_HEALTH
                local eHp = ePlayer.health or 0.0
                local isVulnerable = (eAliveBlades == 0) or (eHp <= eMaxHp * 0.42)
                if selfInvulnerable or isVulnerable or advRatio >= 1.08 then
                  local vulnBonus = isVulnerable and 1.42 or 1.0
                  local ccBonus = (eStunned or eSlowed) and 1.25 or 1.0
                  local goingUp = (ey > sy + maxH)
                  local maxRoleMul = goingUp
                    and ((arch.crossEngageMul or 1.0) * (ey >= 6.0 and (tier.throneValueMul or 1.0) or (tier.highLayerValueMul or 1.0)))
                    or (arch.dropAmbushMul or 1.0)
                  local upperScore = advRatio * vulnBonus * ccBonus * maxRoleMul * (26.0 / (horizDist + 5.0))
                  if upperScore > outBuf.bestTargetScore then
                    local effDist, hopKind, hopPortal = resolve_effective_path(
                      sx, sy, sz, selfPlat,
                      ex, ey, ez, horizDist,
                      walkSpeed, activeCounts, blacklist, now, climbExtra
                    )
                    if effDist ~= nil and effDist <= 96.0 then
                      local isDropAmbush = (not goingUp) and (hopKind == "drop") and isVulnerable and (horizDist <= 22.0)
                      local tacticMul = 1.0
                      if isDropAmbush then
                        tacticMul = arch.dropAmbushMul or 1.25
                      elseif goingUp then
                        tacticMul = (arch.crossEngageMul or 1.0)
                          * (ey >= 6.0 and (tier.throneValueMul or 1.0) or (tier.highLayerValueMul or 1.0))
                      end
                      local targetScore = advRatio * vulnBonus * ccBonus * tacticMul * (26.0 / (effDist + 5.0))
                      if targetScore > outBuf.bestTargetScore then
                        local vx, vz = update_enemy_velocity(aiState, eSnap.userId, ex, ez, now, canPredict)
                        local cSlot = outBuf.crossTargetSlot
                        cSlot.userId = eSnap.userId
                        cSlot.player = ePlayer
                        cSlot.x = ex
                        cSlot.y = ey
                        cSlot.z = ez
                        cSlot.vx = vx
                        cSlot.vz = vz
                        cSlot.dist = effDist
                        cSlot.horizDist = horizDist
                        cSlot.distSq = d2
                        cSlot.bodyRadius = eSnap.bodyRadius
                          or (ePlayer.stats and ePlayer.stats.bodyRadius)
                          or Config.BODY_RADIUS
                        cSlot.rOut = eSnap.rOut or (cSlot.bodyRadius + (ePlayer.stats and ePlayer.stats.bladeLength or Config.BASE_BLADE_LENGTH))
                        cSlot.power = ePower
                        cSlot.advRatio = advRatio
                        cSlot.aliveBlades = eAliveBlades
                        cSlot.hp = eHp
                        cSlot.maxHp = eMaxHp
                        cSlot.walkSpeed = (ePlayer.stats and ePlayer.stats.walkSpeed) or Config.BASE_WALK_SPEED
                        cSlot.invulnerable = false
                        cSlot.protected = false
                        cSlot.stunned = eStunned
                        cSlot.slowed = eSlowed
                        cSlot.threatScore = 0.0
                        cSlot.crossLayer = true
                        cSlot.hopKind = hopKind
                        cSlot.hopPortalId = hopPortal and hopPortal.id or nil
                        cSlot.isDropAmbush = isDropAmbush
                        cSlot.tacticMul = tacticMul
                        outBuf.bestTargetScore = targetScore
                        outBuf.bestTarget = cSlot
                      end
                    end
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

  -- 若面临同层活跃威胁且处于全碎、残血劣势或遭遇无敌强敌，评估近处攀爬墙或跳落口跨层脱战门户
  local pThreat = outBuf.primaryThreat
  if pThreat and not pThreat.protected and not selfInvulnerable and not outBuf.protectedLocked then
    if selfAliveBlades == 0 or outBuf.selfHpRatio <= 0.38 or pThreat.invulnerable then
      local escKind, escPortal, enX, enZ, exX, exZ, enDist = SpatialTopology.find_nearest_escape_portal(
        sx, sy, sz,
        pThreat.x, pThreat.z,
        tier.crossEscapeMaxDist or 16.0,
        activeCounts, blacklist, now,
        AiConfig.CLIMB_CONGESTION_THRESHOLD
      )
      if escKind ~= nil then
        outBuf.escapeHopKind = escKind
        outBuf.escapePortal = escPortal
        outBuf.escapeEntryX = enX
        outBuf.escapeEntryZ = enZ
        outBuf.escapeExitX = exX
        outBuf.escapeExitZ = exZ
        outBuf.escapeEntryDist = enDist
      end
    end
  end

  local iceGrid = worldView.iceGrid
  local selfHpRatio = outBuf.selfHpRatio
  if iceGrid then
    local found = scan_ice_ring(
      outBuf, iceGrid, cx, cz, 1,
      sx, sy, sz, selfPlat,
      lod <= 1, selfPower, bot, selfHpRatio,
      tier, arch, walkSpeed, activeCounts, blacklist, now, climbExtra
    )
    if (not found and lod <= 1) or (lod == 0 and (outBuf.bestIceScore or -1.0) < 0.045) then
      scan_ice_ring(
        outBuf, iceGrid, cx, cz, 2,
        sx, sy, sz, selfPlat,
        false, selfPower, bot, selfHpRatio,
        tier, arch, walkSpeed, activeCounts, blacklist, now, climbExtra
      )
    end
  end

  if lod <= 1 then
    local bestDrop = nil
    local bestDropDist = 54.0
    local bestDropScore = -1.0
    local bestDropVal = 1.0
    local bestDropHopKind = nil
    local bestDropHopPortalId = nil
    local crossLootMul = arch.crossLootMul or 1.0

    local dropGrid = worldView.dropGrid
    if dropGrid then
      local dropCount = SpatialGrid.query_ring_raw(dropGrid, cx, cz, 1, gridQueryBuf)
      for i = 1, dropCount do
        local drop = gridQueryBuf[i]
        if drop
          and (drop.expireAt == nil or (drop.expireAt - TIME_EPS) > now)
          and (drop.unlockAt == nil or (drop.unlockAt - now) <= 0.50)
        then
          local score, effDist, val, hopKind, hopPortal = evaluate_drop_candidate(
            drop, sx, sy, sz, selfPlat, bot, selfHpRatio,
            tier, crossLootMul, walkSpeed, activeCounts, blacklist, now, climbExtra,
            bestDropScore
          )
          if score then
            bestDropScore = score
            bestDropDist = effDist
            bestDropVal = val
            bestDrop = drop
            bestDropHopKind = hopKind
            bestDropHopPortalId = hopPortal and hopPortal.id or nil
          end
        end
      end
      if lod == 0 and bestDropScore < 0.12 then
        local dropCount2 = SpatialGrid.query_ring_raw(dropGrid, cx, cz, 2, gridQueryBuf, true)
        for i = 1, dropCount2 do
          local drop = gridQueryBuf[i]
          if drop
            and (drop.expireAt == nil or (drop.expireAt - TIME_EPS) > now)
            and (drop.unlockAt == nil or (drop.unlockAt - now) <= 0.50)
          then
            local score, effDist, val, hopKind, hopPortal = evaluate_drop_candidate(
              drop, sx, sy, sz, selfPlat, bot, selfHpRatio,
              tier, crossLootMul, walkSpeed, activeCounts, blacklist, now, climbExtra,
              bestDropScore
            )
            if score then
              bestDropScore = score
              bestDropDist = effDist
              bestDropVal = val
              bestDrop = drop
              bestDropHopKind = hopKind
              bestDropHopPortalId = hopPortal and hopPortal.id or nil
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
            local score, effDist, val, hopKind, hopPortal = evaluate_drop_candidate(
              drop, sx, sy, sz, selfPlat, bot, selfHpRatio,
              tier, crossLootMul, walkSpeed, activeCounts, blacklist, now, climbExtra,
              bestDropScore
            )
            if score then
              bestDropScore = score
              bestDropDist = effDist
              bestDropVal = val
              bestDrop = drop
              bestDropHopKind = hopKind
              bestDropHopPortalId = hopPortal and hopPortal.id or nil
            end
          end
        end
      end
    end

    if bestDrop then
      local bdy = bestDrop.y or 0.0
      outBuf.bestDrop = bestDrop
      outBuf.bestDropX = bestDrop.x
      outBuf.bestDropY = bdy
      outBuf.bestDropZ = bestDrop.z
      outBuf.bestDropDist = bestDropDist
      outBuf.bestDropValue = bestDropVal
      outBuf.bestDropHopKind = bestDropHopKind
      outBuf.bestDropHopPortalId = bestDropHopPortalId
      if not selfInvulnerable then
        local threats = outBuf.threats
        local maxH = Config.MAX_HEIGHT_DIFF
        for i = 1, outBuf.threatCount do
          local t = threats[i]
          if not t.protected and (t.invulnerable or t.advRatio < 0.90) and abs((t.y or 0.0) - bdy) <= maxH then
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
    local lx = leaderInfo.x
    local ly = leaderInfo.y or 0.0
    local lz = leaderInfo.z
    local ldx = lx - sx
    local ldz = lz - sz
    local lHorizDist = sqrt(ldx * ldx + ldz * ldz)
    outBuf.leaderUid = leaderInfo.userId
    outBuf.leaderX = lx
    outBuf.leaderY = ly
    outBuf.leaderZ = lz
    outBuf.leaderDist = lHorizDist
    outBuf.leaderCrossLayer = abs(ly - sy) > Config.MAX_HEIGHT_DIFF
    if leaderInfo.player
      and StateMatrix.is_alive(leaderInfo.player)
      and not StateMatrix.is_invulnerable(leaderInfo.player, now)
      and not StateMatrix.is_protected(leaderInfo.player, now)
    then
      local effDist, hopKind, hopPortal = resolve_effective_path(
        sx, sy, sz, selfPlat,
        lx, ly, lz, lHorizDist,
        walkSpeed, activeCounts, blacklist, now, climbExtra
      )
      if effDist ~= nil then
        local lPower = evaluate_power(leaderInfo.player, false, tier, aiState and aiState.powerBiasSeed)
        outBuf.leaderDist = effDist
        outBuf.leaderAdvRatio = selfPower / (lPower + 10.0)
        outBuf.leaderLayerMul = (ly >= 6.0) and (tier.throneValueMul or 1.0)
          or ((ly >= 3.1) and (tier.highLayerValueMul or 1.0) or 1.0)
        outBuf.leaderHopKind = hopKind
        outBuf.leaderHopPortalId = hopPortal and hopPortal.id or nil
        outBuf.leaderValid = true
      end
    end
  end

  return outBuf
end

return AiPerception
