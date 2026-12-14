local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology
local AiConfig = require("server.ai_bots.ai_config")
local CoreApi = require("server.core.api")
local StateMatrix = CoreApi.StateMatrix
local SpatialGrid = CoreApi.SpatialGrid

local AiPerception = {}

local ALIVE_STATE = Config.PLAYER_STATE.ALIVE
local HELD_ITEM = Config.HELD_ITEM
local HELD_FLASHBANG = HELD_ITEM.FLASHBANG
local HELD_SNOWBALL = HELD_ITEM.SNOWBALL
local HELD_TELEPORT = HELD_ITEM.TELEPORT
local HELD_POTION = HELD_ITEM.POTION
local ICE_KIND_RARE = Config.ICE_KIND.RARE
local ICE_RARE_HP = Config.ICE_RARE_HP
local ICE_NORMAL_HP = Config.ICE_NORMAL_HP
local ICE_BLOCK_RADIUS = Config.ICE_BLOCK_RADIUS
local MAX_HEIGHT_DIFF = Config.MAX_HEIGHT_DIFF
local BASE_WALK_SPEED = Config.BASE_WALK_SPEED
local BASE_MAX_HEALTH = Config.BASE_MAX_HEALTH
local BASE_BODY_RADIUS = Config.BODY_RADIUS
local BASE_BLADE_LENGTH = Config.BASE_BLADE_LENGTH
local BASE_BLADE_COUNT = Config.BASE_BLADE_COUNT
local BASE_BLADE_DUR = Config.BASE_BLADE_DUR
local BASE_BLADE_SPEED_DEG = Config.BASE_BLADE_SPEED_DEG
local MAX_LEVEL = Config.MAX_LEVEL
local MAX_BLADE_COUNT = Config.MAX_BLADE_COUNT
local SPEED_SPAN_INV = 1.0 / math.max(1.0, Config.MAX_BLADE_SPEED_DEG - BASE_BLADE_SPEED_DEG)
local LENGTH_SPAN_INV = 1.0 / math.max(0.1, Config.MAX_BLADE_LENGTH - BASE_BLADE_LENGTH)
local TIERS = AiConfig.TIERS
local ARCHETYPES = AiConfig.ARCHETYPES
local CLIMB_SEG1 = AiConfig.CLIMB_PHASE.CLIMB_SEG1
local CLIMB_SEG2 = AiConfig.CLIMB_PHASE.CLIMB_SEG2

local is_in_outer_ring = SpatialTopology.is_in_outer_ring
local is_in_cross_corridor = SpatialTopology.is_in_cross_corridor
local resolve_platform_id = SpatialTopology.resolve_platform_id
local is_platform_reachable = SpatialTopology.is_platform_reachable
local begin_single_source_query = SpatialTopology.begin_single_source_query
local query_single_source_target = SpatialTopology.query_single_source_target

local floor = math.floor
local sqrt = math.sqrt
local abs = math.abs
local max = math.max
local min = math.min
local byte = string.byte
local tostring = tostring
local pairs = pairs
local next = next

local TIME_EPS = 1e-9

local GRID_SIZE = Config.GRID_SIZE
local MAX_GRID_IDX = GRID_SIZE - 1
local TOTAL_GRID_CELLS = GRID_SIZE * GRID_SIZE
local HALF_EXTENT = Config.ARENA_HALF_EXTENT
local CELL_SIZE = Config.GRID_CELL_SIZE
local nextPlayerMetaId = 0

local crossIceBuf = {}

local pwrCacheGen = 0
local pwrCacheNow = -99999.0
local leaderCacheX = -99999.0
local leaderCacheY = -99999.0
local leaderCacheZ = -99999.0
local leaderCachePlat = "plat_l0"

local function clamp(v, lo, hi)
  if v < lo then
    return lo
  end
  if v > hi then
    return hi
  end
  return v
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
    allowNarrowGap = false,
    allowWideGap = false,
    wideGapTeleportReady = false,
    wideGapDirX = 0.0,
    wideGapDirZ = 0.0,
    suppressNonGapTeleport = false,
  }
end

local function compute_raw_power(player)
  local stats = player.stats
  local bladeCount = (stats and stats.bladeCount) or BASE_BLADE_COUNT
  local bladeMaxDur = (stats and stats.bladeMaxDur) or BASE_BLADE_DUR
  local omegaDeg = (stats and stats.bladeSpeedDeg) or BASE_BLADE_SPEED_DEG
  local bladeLen = (stats and stats.bladeLength) or BASE_BLADE_LENGTH
  local maxHp = (stats and stats.maxHealth) or BASE_MAX_HEALTH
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
  local statMul = 1.0
    + 0.15 * ((omegaDeg - BASE_BLADE_SPEED_DEG) * SPEED_SPAN_INV)
    + 0.12 * ((bladeLen - BASE_BLADE_LENGTH) * LENGTH_SPAN_INV)
  local power
  if aliveBlades == 0 then
    power = 0.15 * hp
  else
    power = bladePool * statMul + 0.55 * hp
  end
  return power, aliveBlades, bladePool, maxPool, statMul, maxHp
end

local function get_or_init_player_meta(player)
  local meta = player._aiMeta
  if not meta then
    local uidStr = tostring(player.userId or "")
    local m = 1
    local a = 0
    for i = 1, #uidStr do
      m = (m * 131) % 2147483647
      a = (a * 131 + byte(uidStr, i)) % 2147483647
    end
    nextPlayerMetaId = nextPlayerMetaId + 1
    meta = {
      id = nextPlayerMetaId,
      mul = m,
      add = a,
      gen = -1,
      tickToken = -1,
      hp = -1.0,
      b1 = -1.0,
      b2 = -1.0,
      b3 = -1.0,
      b4 = -1.0,
      held = "",
      raw = 0.0,
      alive = 0,
      dmgRatio = 1.0,
      fullPower = 0.0,
      px = -99999.0,
      py = -99999.0,
      pz = -99999.0,
      plat = "plat_l0",
      scanTok = -99999999,
      stCode = 0,
    }
    player._aiMeta = meta
  end
  return meta
end

local function update_player_meta_power(meta, p, tickToken)
  if tickToken ~= nil and meta.tickToken == tickToken then
    return meta.raw, meta.alive
  end
  local stats = p.stats
  local hp = max(0.0, p.health or 0.0)
  local blades = p.blades
  local b1 = (blades and blades[1]) or -1.0
  if stats ~= nil and meta.statsRef == stats then
    local bCount = meta.bCount
    if bCount == 2 then
      local b2 = (blades and blades[2]) or -1.0
      if meta.hp == hp and meta.b1 == b1 and meta.b2 == b2 then
        meta.gen = pwrCacheGen
        if tickToken ~= nil then meta.tickToken = tickToken end
        return meta.raw, meta.alive
      end
      meta.b2 = b2
    elseif bCount == 3 then
      local b2 = (blades and blades[2]) or -1.0
      local b3 = (blades and blades[3]) or -1.0
      if meta.hp == hp and meta.b1 == b1 and meta.b2 == b2 and meta.b3 == b3 then
        meta.gen = pwrCacheGen
        if tickToken ~= nil then meta.tickToken = tickToken end
        return meta.raw, meta.alive
      end
      meta.b2, meta.b3 = b2, b3
    elseif bCount == 4 then
      local b2 = (blades and blades[2]) or -1.0
      local b3 = (blades and blades[3]) or -1.0
      local b4 = (blades and blades[4]) or -1.0
      if meta.hp == hp and meta.b1 == b1 and meta.b2 == b2 and meta.b3 == b3 and meta.b4 == b4 then
        meta.gen = pwrCacheGen
        if tickToken ~= nil then meta.tickToken = tickToken end
        return meta.raw, meta.alive
      end
      meta.b2, meta.b3, meta.b4 = b2, b3, b4
    end
    local bladePool, alive = 0.0, 0
    if blades then
      for i = 1, bCount do
        local dur = blades[i]
        if dur and dur > 0.0 then
          alive = alive + 1
          bladePool = bladePool + dur
        end
      end
    end
    if meta.hp == hp and meta.pool == bladePool and meta.alive == alive then
      meta.gen = pwrCacheGen
      if tickToken ~= nil then meta.tickToken = tickToken end
      meta.b1, meta.held = b1, p.heldItem or ""
      return meta.raw, alive
    end
    local maxPool = meta.maxPool
    local raw = (alive == 0) and (0.15 * hp) or (bladePool * meta.statMul + 0.55 * hp)
    meta.gen = pwrCacheGen
    if tickToken ~= nil then meta.tickToken = tickToken end
    meta.hp, meta.b1, meta.pool, meta.held = hp, b1, bladePool, p.heldItem or ""
    meta.raw, meta.alive = raw, alive
    meta.dmgRatio = (maxPool > 0.0) and clamp(1.0 - (bladePool / maxPool), 0.0, 1.0) or 1.0
    return raw, alive
  end

  local raw, alive, bladePool, maxPool, statMul, maxHp = compute_raw_power(p)
  meta.statsRef = stats
  meta.bCount = (stats and stats.bladeCount) or BASE_BLADE_COUNT
  meta.statMul, meta.maxPool, meta.pool = statMul, maxPool, bladePool
  meta.gen = pwrCacheGen
  if tickToken ~= nil then
    meta.tickToken = tickToken
  end
  meta.hp = hp
  meta.b1 = b1
  meta.b2 = (blades and blades[2]) or -1.0
  meta.b3 = (blades and blades[3]) or -1.0
  meta.b4 = (blades and blades[4]) or -1.0
  meta.held = p.heldItem or ""
  meta.raw = raw
  meta.alive = alive
  meta.dmgRatio = (maxPool > 0.0) and clamp(1.0 - (bladePool / maxPool), 0.0, 1.0) or 1.0
  meta.fullPower = maxPool * statMul + 0.55 * maxHp
  return raw, alive
end

local function eval_enemy_power_fast(player, errRange, seedH, tickToken)
  local meta = player._aiMeta or get_or_init_player_meta(player)
  local power, aliveBlades
  if tickToken ~= nil and meta.tickToken == tickToken then
    power = meta.raw
    aliveBlades = meta.alive
  else
    local hp = player.health or 0.0
    local blades = player.blades
    local b1 = (blades and blades[1]) or -1.0
    local held = player.heldItem or ""
    if meta.gen == pwrCacheGen and meta.hp == hp and meta.b1 == b1 and meta.held == held then
      if tickToken ~= nil then
        meta.tickToken = tickToken
      end
      power = meta.raw
      aliveBlades = meta.alive
    else
      power, aliveBlades = update_player_meta_power(meta, player, tickToken)
    end
  end
  if errRange > 0.0 then
    local h = (seedH * meta.mul + meta.add) % 2147483647
    h = (h * 48271) % 2147483647
    local unit = ((h % 20001) * 0.0001) - 1.0
    power = power * (1.0 + unit * errRange)
    if power < 0.0 then
      power = 0.0
    end
  end
  return power, aliveBlades
end

local function eval_self_power_fast(player, meta, tier, tickToken)
  if not (tickToken ~= nil and meta.tickToken == tickToken) then
    local hp = player.health or 0.0
    local blades = player.blades
    local b1 = (blades and blades[1]) or -1.0
    local held = player.heldItem or ""
    if meta.gen ~= pwrCacheGen or meta.hp ~= hp or meta.b1 ~= b1 or meta.held ~= held then
      update_player_meta_power(meta, player, tickToken)
    elseif tickToken ~= nil then
      meta.tickToken = tickToken
    end
  end
  local power = meta.raw
  local held = player.heldItem or ""
  if held == HELD_POTION and tier then
    local potionFactor = tier.potionPowerFactor or 0.0
    if potionFactor > 0.0 then
      local potionPower = meta.fullPower * potionFactor
      if potionPower > power then
        power = potionPower
      end
    end
  end
  return power, meta.alive, meta.dmgRatio
end

local EPC_CAPACITY = 36

local function update_enemy_velocity(aiState, enemyUid, ex, ez, now, canPredict)
  if not canPredict or not aiState then
    return 0.0, 0.0
  end
  local cache = aiState.enemyPosCache
  if not cache then
    return 0.0, 0.0
  end
  local epcX = aiState._epcX
  local idx = cache[enemyUid]
  local vx, vz = 0.0, 0.0
  if idx ~= nil and epcX ~= nil then
    local epcZ, epcT = aiState._epcZ, aiState._epcT
    local dt = now - epcT[idx]
    if dt >= 0.03 and dt <= 1.2 then
      vx = (ex - epcX[idx]) / dt
      vz = (ez - epcZ[idx]) / dt
      if (vx * vx + vz * vz) > 400.0 then
        vx, vz = 0.0, 0.0
      end
    end
    epcX[idx] = ex
    epcZ[idx] = ez
    epcT[idx] = now
  else
    local epcUid, epcZ, epcT
    if epcX == nil then
      epcUid, epcX, epcZ, epcT = {}, {}, {}, {}
      aiState._epcUid = epcUid
      aiState._epcX = epcX
      aiState._epcZ = epcZ
      aiState._epcT = epcT
      aiState._epcCursor = 0
    else
      epcUid, epcZ, epcT = aiState._epcUid, aiState._epcZ, aiState._epcT
    end
    local slotIdx = (aiState._epcCursor % EPC_CAPACITY) + 1
    aiState._epcCursor = slotIdx
    local oldUid = epcUid[slotIdx]
    if oldUid ~= nil and cache[oldUid] == slotIdx then
      cache[oldUid] = nil
    end
    epcUid[slotIdx] = enemyUid
    epcX[slotIdx] = ex
    epcZ[slotIdx] = ez
    epcT[slotIdx] = now
    cache[enemyUid] = slotIdx
  end
  return vx, vz
end

local percSSReady = false
local percAllowNarrowGap = false
local percAllowWideGap = false
local RING1_DX = { 0, 0, -1, 1, 0, -1, 1, -1, 1 }
local RING1_DZ = { 0, -1, 0, 0, 1, -1, -1, 1, 1 }
local RING2_DX = { -2, -2, -2, -2, -2, -1, -1, 0, 0, 1, 1, 2, 2, 2, 2, 2 }
local RING2_DZ = { -2, -1, 0, 1, 2, -2, 2, -2, 2, -2, 2, -2, -1, 0, 1, 2 }
local rewardPrioMap = {
  [HELD_FLASHBANG] = 1.40,
  [HELD_SNOWBALL] = 1.40,
  [HELD_TELEPORT] = 1.30,
  [HELD_POTION] = 1.30,
  blade_level = 1.35,
  blade_count = 1.30,
  shield = 1.25,
  heal_all = 0.85,
  blade_speed = 1.15,
  blade_length = 1.15,
  walk_speed = 1.08,
  max_health = 1.08,
}
local percHeldDefaultPrio = 1.30
local lastPrioMask = -1

local function refresh_reward_prio_map(bot, stats, selfHpRatio)
  local hasHeld = (bot and bot.heldItem ~= nil and bot.heldItem ~= "") and 1 or 0
  local maxLvl = (stats and (stats.bladeLevel or 1) >= MAX_LEVEL) and 2 or 0
  local maxCnt = (stats and (stats.bladeCount or 3) >= MAX_BLADE_COUNT) and 4 or 0
  local hp75 = (selfHpRatio < 0.75) and 8 or 0
  local hp65 = (selfHpRatio < 0.65) and 16 or 0
  local hp60 = (selfHpRatio < 0.60) and 32 or 0
  local mask = hasHeld + maxLvl + maxCnt + hp75 + hp65 + hp60
  if mask == lastPrioMask then
    return
  end
  lastPrioMask = mask
  if hasHeld == 1 then
    rewardPrioMap[HELD_FLASHBANG] = 0.92
    rewardPrioMap[HELD_SNOWBALL] = 0.92
    rewardPrioMap[HELD_TELEPORT] = 0.92
    rewardPrioMap[HELD_POTION] = 0.92
    percHeldDefaultPrio = 0.92
  else
    rewardPrioMap[HELD_FLASHBANG] = 1.40
    rewardPrioMap[HELD_SNOWBALL] = 1.40
    rewardPrioMap[HELD_TELEPORT] = 1.30
    rewardPrioMap[HELD_POTION] = 1.30
    percHeldDefaultPrio = 1.30
  end
  local maxedPrio = (hp75 ~= 0) and 0.90 or 0.65
  rewardPrioMap.blade_level = (maxLvl ~= 0) and maxedPrio or 1.35
  rewardPrioMap.blade_count = (maxCnt ~= 0) and maxedPrio or 1.30
  rewardPrioMap.shield = (hp65 ~= 0) and 1.45 or 1.25
  rewardPrioMap.heal_all = (hp60 ~= 0) and 1.50 or 0.85
end

local RING0_KEYS1 = {}
local RING1_KEYS1 = {}
local RING2_KEYS1 = {}
local RING1_KEYS0 = {}
local RING2_KEYS0 = {}
local QUAD_KEYS0 = {}
do
  for gx0 = 0, MAX_GRID_IDX do
    for gz0 = 0, MAX_GRID_IDX do
      local k1 = gx0 * GRID_SIZE + gz0 + 1
      RING0_KEYS1[k1] = { k1 }
      local r1_1, r1_0 = {}, {}
      for ri = 1, 9 do
        local gx = gx0 + RING1_DX[ri]
        local gz = gz0 + RING1_DZ[ri]
        if gx >= 0 and gx <= MAX_GRID_IDX and gz >= 0 and gz <= MAX_GRID_IDX then
          local k0 = gx * GRID_SIZE + gz
          r1_0[#r1_0 + 1] = k0
          r1_1[#r1_1 + 1] = k0 + 1
        end
      end
      RING1_KEYS1[k1] = r1_1
      RING1_KEYS0[k1] = r1_0

      local r2_1, r2_0 = {}, {}
      for ri = 1, 16 do
        local gx = gx0 + RING2_DX[ri]
        local gz = gz0 + RING2_DZ[ri]
        if gx >= 0 and gx <= MAX_GRID_IDX and gz >= 0 and gz <= MAX_GRID_IDX then
          local k0 = gx * GRID_SIZE + gz
          r2_0[#r2_0 + 1] = k0
          r2_1[#r2_1 + 1] = k0 + 1
        end
      end
      RING2_KEYS1[k1] = r2_1
      RING2_KEYS0[k1] = r2_0

      for qi = 0, 3 do
        local sx = (qi == 1 or qi == 3) and 1 or -1
        local sz = (qi >= 2) and 1 or -1
        local q = {}
        local dxs = { 0, sx, 0, sx }
        local dzs = { 0, 0, sz, sz }
        for ri = 1, 4 do
          local gx = gx0 + dxs[ri]
          local gz = gz0 + dzs[ri]
          if gx >= 0 and gx <= MAX_GRID_IDX and gz >= 0 and gz <= MAX_GRID_IDX then
            q[#q + 1] = gx * GRID_SIZE + gz
          end
        end
        QUAD_KEYS0[(k1 - 1) * 4 + qi + 1] = q
      end
    end
  end
end

local topScore, topSnap, topSame, topD2, topPwr = {}, {}, {}, {}, {}
local crossSnapBuf, crossD2Buf, crossPlatBuf = {}, {}, {}

local dropEmptyTok = -1
local dropEmptyRef = nil
local dropIsEmpty = false

local function resolve_effective_path(
  sx, sy, sz, selfPlat,
  tx, ty, tz, horizDist,
  walkSpeed, activeCounts, blacklist, now, climbExtra,
  toPlatHint, maxAllowDist
)
  local gY = ty or 0.0
  if selfPlat == "plat_l0" and gY < 3.0 then
    return horizDist, "same", nil
  end
  local toPlat = toPlatHint or resolve_platform_id(tx, gY, tz)
  if toPlat == selfPlat then
    return horizDist, "same", nil
  end
  if not is_platform_reachable(selfPlat, toPlat, percAllowNarrowGap, percAllowWideGap) then
    return nil, nil, nil
  end
  if not percSSReady then
    begin_single_source_query(
      sx, sy, sz,
      activeCounts,
      blacklist,
      now,
      walkSpeed,
      AiConfig.CLIMB_CONGESTION_THRESHOLD,
      AiConfig.CLIMB_CONGESTION_PENALTY_SEC,
      climbExtra,
      percAllowNarrowGap,
      percAllowWideGap,
      selfPlat
    )
    percSSReady = true
  end
  local maxCostSec = (maxAllowDist and maxAllowDist > 0.0) and (maxAllowDist / walkSpeed) or nil
  local kind, portal, _, _, _, _, costSec = query_single_source_target(tx, gY, tz, toPlat, maxCostSec)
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

local ICE_CELL_STRIDE = 32
local ICE_OVERFLOW_BASE = TOTAL_GRID_CELLS * ICE_CELL_STRIDE
local iceSoaTok = -1
local iceManualTok = -10
local iceCurTok = -10
local iceSoaGridRef = nil
local iceSoaCursor = ICE_OVERFLOW_BASE
local iceCoarseTok, iceRawLen = {}, {}
local iceRawBlk, iceRawHp = {}, {}
local iceStart, iceEnd, iceAllL0 = {}, {}, {}
for k = 1, TOTAL_GRID_CELLS do
  iceCoarseTok[k] = -99999999
  iceRawLen[k] = -1
  iceStart[k] = 1
  iceEnd[k] = 0
  iceAllL0[k] = false
end
local iceBlockArr, iceXArr, iceYArr, iceZArr, icePlatArr = {}, {}, {}, {}, {}
local iceRareArr, iceHpRatioArr, iceStaticArr, iceRIdArr, iceHeldArr = {}, {}, {}, {}, {}
for k = 1, ICE_OVERFLOW_BASE do
  iceRawBlk[k] = false
  iceRawHp[k] = -1
  iceBlockArr[k] = false
  iceXArr[k], iceYArr[k], iceZArr[k] = 0.0, 0.0, 0.0
  icePlatArr[k] = "plat_l0"
  iceRareArr[k], iceHeldArr[k], iceRIdArr[k] = false, false, false
  iceHpRatioArr[k], iceStaticArr[k] = 1.0, 1.0
end

local function expand_ice_coarse_cell(cKey1, iCells, iLens, channelBonus)
  iceCoarseTok[cKey1] = iceCurTok
  local cKey = cKey1 - 1
  local bLen = iLens[cKey]
  if not bLen or bLen <= 0 then
    iceRawLen[cKey1] = 0
    iceEnd[cKey1] = 0
    return
  end
  local bucket = iCells[cKey]
  local useFixed = (bLen <= ICE_CELL_STRIDE)
  local base = useFixed and ((cKey1 - 1) * ICE_CELL_STRIDE) or iceSoaCursor
  if useFixed and iceCurTok > 0 and iceRawLen[cKey1] == bLen then
    local unchanged = true
    local rawBlk, rawHp = iceRawBlk, iceRawHp
    local pos = base
    for i = 1, bLen do
      pos = pos + 1
      local blk = bucket[i]
      if blk ~= rawBlk[pos] or (blk and blk.hp or 0) ~= rawHp[pos] then
        unchanged = false
        break
      end
    end
    if unchanged then
      return
    end
  end
  local cur = base
  local startIdx = cur + 1
  local allL0 = true
  for i = 1, bLen do
    local block = bucket[i]
    local bhp = block and block.hp or 0
    if useFixed then
      iceRawBlk[base + i] = block
      iceRawHp[base + i] = bhp
    end
    if bhp > 0 then
      cur = cur + 1
      local bx, by, bz = block.x, block.y or 0.0, block.z
      local bp = block._aiPlat
      if bp == nil then
        bp = (by < 0.10) and "plat_l0" or resolve_platform_id(bx, by, bz)
        block._aiPlat = bp
        local isRare = (block.kind == ICE_KIND_RARE)
        local pref = (is_in_outer_ring(bx, bz) or is_in_cross_corridor(bx, bz)) and channelBonus or 1.0
        block._aiRare = isRare
        block._aiBaseBonus = (isRare and 1.48 or 1.0) * pref
        local rId = block.rewardId
        block._aiRId = (rId and rId ~= "") and rId or false
        block._aiHeld = (block.rewardKind == "held")
      end
      if bp ~= "plat_l0" or by > 0.10 then
        allL0 = false
      end
      if block._aiHp ~= bhp then
        block._aiHp = bhp
        local isRare = block._aiRare
        if isRare == nil then
          isRare = (block.kind == ICE_KIND_RARE)
          block._aiRare = isRare
        end
        local baseBonus = block._aiBaseBonus
        if baseBonus == nil then
          local pref = (is_in_outer_ring(bx, bz) or is_in_cross_corridor(bx, bz)) and channelBonus or 1.0
          baseBonus = (isRare and 1.48 or 1.0) * pref
          block._aiBaseBonus = baseBonus
        end
        local maxHp = block.maxHp or (isRare and ICE_RARE_HP or ICE_NORMAL_HP)
        local hpRatio = maxHp > 0 and (bhp / maxHp) or 1.0
        block._aiHpRat = hpRatio
        block._aiStat = baseBonus * (1.35 - 0.35 * hpRatio)
        if block._aiRId == nil then
          local rId = block.rewardId
          block._aiRId = (rId and rId ~= "") and rId or false
          block._aiHeld = (block.rewardKind == "held")
        end
      end
      iceBlockArr[cur], iceXArr[cur], iceYArr[cur], iceZArr[cur], icePlatArr[cur] = block, bx, by, bz, bp
      iceRareArr[cur], iceHpRatioArr[cur], iceStaticArr[cur] = block._aiRare, block._aiHpRat, block._aiStat
      iceRIdArr[cur], iceHeldArr[cur] = block._aiRId, block._aiHeld
    end
  end
  if useFixed then
    iceRawLen[cKey1] = bLen
  else
    iceSoaCursor = cur
  end
  if cur >= startIdx then
    iceStart[cKey1] = startIdx
    iceEnd[cKey1] = cur
    iceAllL0[cKey1] = allL0
  else
    iceEnd[cKey1] = 0
    iceAllL0[cKey1] = false
  end
end

local function scan_ice_ring(
  outBuf, iceGrid, cx, cz, ring,
  selfX, selfY, selfZ, selfPlat,
  needObstacles, allowCross, selfPower, bot, selfHpRatio,
  tier, arch, walkSpeed, activeCounts, blacklist, now, climbExtra
)
  local iCells = iceGrid.cells
  local iLens = iceGrid.lens
  if not iCells or not iLens then
    return outBuf.bestIce ~= nil
  end
  local r = ring or 1
  local obsDistSqMax = AiConfig.OBSTACLE_AVOID_DIST * AiConfig.OBSTACLE_AVOID_DIST
  local obsMax = AiConfig.OBSTACLE_AVOID_MAX
  local heightThresh = MAX_HEIGHT_DIFF
  local channelBonus = AiConfig.ICE_CHANNEL_PREF_BONUS
  local sy = selfY or 0.0
  local bestIce = outBuf.bestIce
  local bestIceScore = outBuf.bestIceScore or -1.0
  local highIceRoleMul = arch.highLayerIceMul or 1.0
  local lowSelfPower = (selfPower < 95.0)
  local sameLayerMul = (sy >= 6.0) and max(1.0, (tier.throneValueMul or 1.0) * 0.88) or 1.0
  local maxSameNum = 1.48 * 1.50 * sameLayerMul * channelBonus * 1.35
  local maxCrossNum = 1.48 * 1.50 * 2.15 * channelBonus * 1.35
  local cutoffD2 = math.huge
  local crossCutoffD2 = allowCross and math.huge or -1.0
  if bestIceScore > 0.0 then
    local maxD = (maxSameNum / bestIceScore) - 6.0
    cutoffD2 = (maxD > 0.0) and (maxD * maxD) or -1.0
    if allowCross then
      local maxCD = (maxCrossNum / bestIceScore) - 6.0
      crossCutoffD2 = (maxCD > 0.0) and (maxCD * maxCD) or -1.0
    end
  end
  local crossCount = 0

  local winBlock = nil
  local winDist = 0.0
  local winRare = false
  local winHpRatio = 1.0
  local winLayerMul = sameLayerMul
  local winHopKind = "same"
  local winHopPortalId = nil
  local winHopPortal = nil

  local iBlk, iX, iY, iZ, iPlat = iceBlockArr, iceXArr, iceYArr, iceZArr, icePlatArr
  local iRare, iHpRat, iStat, iRId, iHeld = iceRareArr, iceHpRatioArr, iceStaticArr, iceRIdArr, iceHeldArr
  local iStart, iEnd, cTokArr, iAllL0 = iceStart, iceEnd, iceCoarseTok, iceAllL0
  local rMap, heldDefPrio = rewardPrioMap, percHeldDefaultPrio
  local earlySameMul = 0.88 * sameLayerMul
  local invBestIce = (bestIceScore > 0.0) and (1.0 / bestIceScore) or 0.0
  local curIceTok = iceCurTok
  local selfKey1 = cx * GRID_SIZE + cz + 1
  local keyList = (r == 0) and RING0_KEYS1[selfKey1] or ((r == 1) and RING1_KEYS1[selfKey1] or RING2_KEYS1[selfKey1])
  local offCount = #keyList
  local obsCnt = outBuf.nearObstacleCount
  local obsArr = outBuf.nearObstacles
  local needObs = needObstacles and (obsCnt < obsMax)
  local maxCheckD2 = (crossCutoffD2 > cutoffD2) and crossCutoffD2 or cutoffD2
  if needObs and obsDistSqMax > maxCheckD2 then
    maxCheckD2 = obsDistSqMax
  end
  local negHeightThresh = -heightThresh
  local selfIsL0 = (selfPlat == "plat_l0" and sy <= heightThresh and sy >= -heightThresh)

  for ri = 1, offCount do
    local cKey1 = keyList[ri]
    if cTokArr[cKey1] ~= curIceTok then
      expand_ice_coarse_cell(cKey1, iCells, iLens, channelBonus)
    end
    local bEnd = iEnd[cKey1]
    if bEnd > 0 then
      if selfIsL0 and iAllL0[cKey1] then
        local limL0D2 = (needObs and obsDistSqMax > cutoffD2) and obsDistSqMax or cutoffD2
        for idx = iStart[cKey1], bEnd do
          local bx, bz = iX[idx], iZ[idx]
          local dx, dz = bx - selfX, bz - selfZ
          local d2 = dx * dx + dz * dz
          if d2 <= limL0D2 then
            if needObs and d2 <= obsDistSqMax then
              local block = iBlk[idx]
              obsCnt = obsCnt + 1
              local ob = obsArr[obsCnt]
              ob.id, ob.x, ob.z = block.id, bx, bz
              ob.radius, ob.distSq = block.radius or ICE_BLOCK_RADIUS, d2
              if obsCnt >= obsMax then
                needObs = false
                limL0D2 = cutoffD2
                maxCheckD2 = (crossCutoffD2 > cutoffD2) and crossCutoffD2 or cutoffD2
              end
            end
            if d2 < cutoffD2 then
              local rId = iRId[idx]
              local previewBonus = rId and (rMap[rId] or (iHeld[idx] and heldDefPrio or 1.0)) or 1.0
              local isRare = iRare[idx]
              local earlyMul = (isRare and lowSelfPower) and earlySameMul or sameLayerMul
              local numerator = iStat[idx] * previewBonus * earlyMul
              local beat = (bestIceScore <= 0.0)
              if not beat then
                local limD = numerator * invBestIce - 6.0
                beat = (limD > 0.0) and (d2 < limD * limD)
              end
              if beat then
                local horizDist = sqrt(d2)
                local score = numerator / (horizDist + 6.0)
                if score > bestIceScore then
                  local block = iBlk[idx]
                  bestIceScore, bestIce, winBlock = score, block, block
                  invBestIce = 1.0 / score
                  winDist, winRare, winHpRatio, winLayerMul = horizDist, isRare, iHpRat[idx], sameLayerMul
                  winHopKind, winHopPortalId, winHopPortal = "same", nil, nil
                  local maxD = maxSameNum * invBestIce - 6.0
                  cutoffD2 = (maxD > 0.0) and (maxD * maxD) or -1.0
                  if allowCross then
                    local maxCD = maxCrossNum * invBestIce - 6.0
                    crossCutoffD2 = (maxCD > 0.0) and (maxCD * maxCD) or -1.0
                  end
                  limL0D2 = (needObs and obsDistSqMax > cutoffD2) and obsDistSqMax or cutoffD2
                  maxCheckD2 = (crossCutoffD2 > cutoffD2) and crossCutoffD2 or cutoffD2
                  if needObs and obsDistSqMax > maxCheckD2 then
                    maxCheckD2 = obsDistSqMax
                  end
                end
              end
            end
          end
        end
      else
        for idx = iStart[cKey1], bEnd do
          local bx, bz = iX[idx], iZ[idx]
          local dx, dz = bx - selfX, bz - selfZ
          local d2 = dx * dx + dz * dz
          if d2 <= maxCheckD2 then
            local dyRaw = iY[idx] - sy
            local sameIceH = (dyRaw <= heightThresh and dyRaw >= negHeightThresh)
            if needObs and sameIceH and d2 <= obsDistSqMax then
              local block = iBlk[idx]
              obsCnt = obsCnt + 1
              local ob = obsArr[obsCnt]
              ob.id, ob.x, ob.z = block.id, bx, bz
              ob.radius, ob.distSq = block.radius or ICE_BLOCK_RADIUS, d2
              if obsCnt >= obsMax then
                needObs = false
                maxCheckD2 = (crossCutoffD2 > cutoffD2) and crossCutoffD2 or cutoffD2
              end
            end
            local bPlat = iPlat[idx]
            if sameIceH and bPlat == selfPlat then
              if d2 < cutoffD2 then
                local rId = iRId[idx]
                local previewBonus = rId and (rMap[rId] or (iHeld[idx] and heldDefPrio or 1.0)) or 1.0
                local isRare = iRare[idx]
                local earlyMul = (isRare and lowSelfPower) and earlySameMul or sameLayerMul
                local numerator = iStat[idx] * previewBonus * earlyMul
                local beat = (bestIceScore <= 0.0)
                if not beat then
                  local limD = numerator * invBestIce - 6.0
                  beat = (limD > 0.0) and (d2 < limD * limD)
                end
                if beat then
                  local horizDist = sqrt(d2)
                  local score = numerator / (horizDist + 6.0)
                  if score > bestIceScore then
                    local block = iBlk[idx]
                    bestIceScore, bestIce, winBlock = score, block, block
                    invBestIce = 1.0 / score
                    winDist, winRare, winHpRatio, winLayerMul = horizDist, isRare, iHpRat[idx], sameLayerMul
                    winHopKind, winHopPortalId, winHopPortal = "same", nil, nil
                    local maxD = maxSameNum * invBestIce - 6.0
                    cutoffD2 = (maxD > 0.0) and (maxD * maxD) or -1.0
                    if allowCross then
                      local maxCD = maxCrossNum * invBestIce - 6.0
                      crossCutoffD2 = (maxCD > 0.0) and (maxCD * maxCD) or -1.0
                    end
                    maxCheckD2 = (crossCutoffD2 > cutoffD2) and crossCutoffD2 or cutoffD2
                    if needObs and obsDistSqMax > maxCheckD2 then
                      maxCheckD2 = obsDistSqMax
                    end
                  end
                end
              end
            elseif allowCross and d2 < crossCutoffD2 and is_platform_reachable(selfPlat, bPlat, percAllowNarrowGap, percAllowWideGap) then
              crossCount = crossCount + 1
              crossIceBuf[crossCount] = idx
            end
          end
        end
      end
    end
    if ri == 1 and r == 1 and bestIceScore >= 0.145 then
      local xLo = -HALF_EXTENT + cx * CELL_SIZE
      local zLo = -HALF_EXTENT + cz * CELL_SIZE
      local minEdge = selfX - xLo
      local e2 = (xLo + CELL_SIZE) - selfX
      local e3 = selfZ - zLo
      local e4 = (zLo + CELL_SIZE) - selfZ
      if e2 < minEdge then minEdge = e2 end
      if e3 < minEdge then minEdge = e3 end
      if e4 < minEdge then minEdge = e4 end
      local safeEdge = (not needObs) and 0.0 or 3.6
      if minEdge > safeEdge then
        local remMaxNum = allowCross and maxCrossNum or maxSameNum
        local remLim = remMaxNum * invBestIce - 6.0
        if minEdge >= remLim then
          break
        end
      end
    end
  end
  outBuf.nearObstacleCount = obsCnt

  local climbSpeedRatio = walkSpeed * (1.0 / 4.6)
  for i = 1, crossCount do
    local idx = crossIceBuf[i]
    local bx, bz = iX[idx], iZ[idx]
    local dx = bx - selfX
    local dz = bz - selfZ
    local d2 = dx * dx + dz * dz
    if d2 < crossCutoffD2 then
      local by = iY[idx]
      local dy = abs(by - sy)
      local isRare = iRare[idx]
      local hpRatio = iHpRat[idx]
      local rId = iRId[idx]
      local previewBonus = rId and (rMap[rId] or (iHeld[idx] and heldDefPrio or 1.0)) or 1.0
      local earlyRarePenalty = (isRare and lowSelfPower and dy <= heightThresh) and 0.88 or 1.0
      local layerMul = eval_high_layer_mul(by, sy, isRare or previewBonus >= 1.30, tier, highIceRoleMul)
      local numerator = (dy <= heightThresh)
        and (iStat[idx] * previewBonus * earlyRarePenalty * layerMul)
        or ((isRare and 1.48 or 1.0) * previewBonus * layerMul * (1.35 - 0.35 * hpRatio))
      local passBound = (bestIceScore <= 0.0)
      local climbMinDist = (by > sy + heightThresh) and max((by - sy) * climbSpeedRatio, min(12.0, 1.75 * walkSpeed)) or 0.0
      local maxAllowD = nil
      if not passBound then
        maxAllowD = numerator * invBestIce - 6.0
        passBound = (maxAllowD > climbMinDist) and (d2 < maxAllowD * maxAllowD)
      end
      if passBound then
        local horizDist = sqrt(d2)
        local effDist, hopKind, hopPortal = resolve_effective_path(
          selfX, sy, selfZ, selfPlat,
          bx, by, bz, horizDist,
          walkSpeed, activeCounts, blacklist, now, climbExtra,
          iPlat[idx], maxAllowD
        )
        if effDist ~= nil then
          local score = numerator / (effDist + 6.0)
          if score > bestIceScore then
            local block = iBlk[idx]
            bestIceScore, bestIce, winBlock = score, block, block
            invBestIce = 1.0 / score
            winDist, winRare, winHpRatio, winLayerMul = effDist, isRare, hpRatio, layerMul
            winHopKind = hopKind
            winHopPortalId = hopPortal and hopPortal.id or nil
            winHopPortal = hopPortal
            local maxCD = maxCrossNum * invBestIce - 6.0
            crossCutoffD2 = (maxCD > 0.0) and (maxCD * maxCD) or -1.0
          end
        end
      end
    end
  end

  if winBlock ~= nil then
    outBuf.bestIce = winBlock
    outBuf.bestIceScore = bestIceScore
    outBuf.bestIceX = winBlock.x
    outBuf.bestIceY = winBlock.y or 0.0
    outBuf.bestIceZ = winBlock.z
    outBuf.bestIceDist = winDist
    outBuf.bestIceRare = winRare
    outBuf.bestIceHpRatio = winHpRatio
    outBuf.bestIceLayerMul = winLayerMul
    outBuf.bestIceHopKind = winHopKind
    outBuf.bestIceHopPortalId = winHopPortalId
    outBuf.bestIceHopPortal = winHopPortal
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
  local rId = drop.rewardId
  local rawVal = (rId and rId ~= "")
    and (rewardPrioMap[rId] or (drop.rewardKind == "held" and percHeldDefaultPrio or 1.0))
    or 1.0
  local layerMul = eval_high_layer_mul(dy, sy, true, tier, crossLootMul)
  local val = rawVal * layerMul
  local maxAllowD = nil
  if bestDropScore > 0.0 then
    maxAllowD = (val / bestDropScore) - 4.0
    if maxAllowD <= 0.0 or d2 >= maxAllowD * maxAllowD then
      return nil
    end
  end
  local horizDist = sqrt(d2)
  local dPlat = nil
  if not (selfPlat == "plat_l0" and dy < 3.0) then
    dPlat = drop._aiPlat
    if dPlat == nil then
      dPlat = (dy < 0.10) and "plat_l0" or resolve_platform_id(drop.x, dy, drop.z)
      drop._aiPlat = dPlat
    end
  end
  local effDist, hopKind, hopPortal = resolve_effective_path(
    sx, sy, sz, selfPlat,
    drop.x, dy, drop.z, horizDist,
    walkSpeed, activeCounts, blacklist, now, climbExtra,
    dPlat, maxAllowD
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
  if now ~= pwrCacheNow then
    pwrCacheNow = now
    pwrCacheGen = pwrCacheGen + 1
  end
  local tickToken = worldView and worldView.tickToken
  local nowEps = now + TIME_EPS
  local bot = botSnap.player
  local stats = bot.stats
  local tier = (aiState and TIERS[aiState.tier]) or TIERS.standard
  local arch = (aiState and ARCHETYPES[aiState.archetype]) or ARCHETYPES.balanced
  local sx, sy, sz = botSnap.x, botSnap.y or 0.0, botSnap.z
  local selfStunned = (bot.stunEnd or 0.0) > nowEps
  local selfSlowed = (bot.slowEnd or 0.0) > nowEps
  local walkSpeed
  if not selfStunned and not selfSlowed then
    local baseWs = (stats and stats.walkSpeed) or BASE_WALK_SPEED
    walkSpeed = baseWs > 0.5 and baseWs or BASE_WALK_SPEED
  else
    local rawWalkSpeed = StateMatrix.effective_walk_speed(bot, now)
    walkSpeed = (rawWalkSpeed and rawWalkSpeed > 0.5) and rawWalkSpeed or BASE_WALK_SPEED
  end
  local selfMeta = get_or_init_player_meta(bot)
  local selfPlat
  if sy < 0.10 then
    selfPlat = "plat_l0"
  elseif selfMeta.px == sx and selfMeta.py == sy and selfMeta.pz == sz then
    selfPlat = selfMeta.plat
  else
    selfPlat = resolve_platform_id(sx, sy, sz)
    selfMeta.px, selfMeta.py, selfMeta.pz = sx, sy, sz
    selfMeta.plat = selfPlat
  end
  local activeCounts = worldView and worldView.activeClimbersBySlot or nil
  local blacklist = aiState and aiState.climbBlacklistUntil or nil
  local climbExtra = tier.climbExtraCostSec or 0.0

  local selfPower, selfAliveBlades, selfBladeDamageRatio = eval_self_power_fast(bot, selfMeta, tier, tickToken)
  local maxHp = (stats and stats.maxHealth) or BASE_MAX_HEALTH
  local selfInvulnerable = (bot.invulnerableEnd or 0.0) > nowEps
  local selfInvulnerableRemain = selfInvulnerable and max(0.0, (bot.invulnerableEnd or 0.0) - now) or 0.0
  local selfPureProtected = (not selfInvulnerable) and ((bot.protectedEnd or 0.0) > nowEps)
  local selfProtectedRemain = selfPureProtected and max(0.0, (bot.protectedEnd or 0.0) - now) or 0.0

  outBuf.selfX = sx
  outBuf.selfY = sy
  outBuf.selfZ = sz
  local selfBodyRadius = botSnap.bodyRadius or (stats and stats.bodyRadius) or BASE_BODY_RADIUS
  outBuf.selfROut = botSnap.rOut or (selfBodyRadius + (stats and stats.bladeLength or BASE_BLADE_LENGTH))
  outBuf.selfPower = selfPower
  outBuf.selfAliveBlades = selfAliveBlades
  outBuf.selfBladeDamageRatio = selfBladeDamageRatio
  outBuf.selfHpRatio = maxHp > 0 and max(0.0, min(1.0, (bot.health or 0.0) / maxHp)) or 0.0
  outBuf.selfInvulnerable = selfInvulnerable
  outBuf.selfInvulnerableRemain = selfInvulnerableRemain
  outBuf.selfProtected = selfPureProtected
  outBuf.selfProtectedRemain = selfProtectedRemain
  outBuf.protectedLocked = selfPureProtected and (selfProtectedRemain > AiConfig.PROTECTED_PRE_ENGAGE_SEC)
  outBuf.selfStunned = selfStunned
  outBuf.selfSlowed = selfSlowed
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
  outBuf.bestIceHopKind = nil
  outBuf.bestIceHopPortal = nil
  outBuf.bestDrop = nil
  outBuf.bestDropThreatNear = false
  outBuf.bestDropHopKind = nil
  outBuf.bestDropHopPortal = nil
  outBuf.nearObstacleCount = 0
  outBuf.leaderCrossLayer = false
  outBuf.leaderValid = false
  outBuf.escapeHopKind = nil
  outBuf.escapePortal = nil
  local climbPhase = aiState and aiState.climbPhase or 0
  outBuf.isWallClimbing = (climbPhase == CLIMB_SEG1 or climbPhase == CLIMB_SEG2)

  local cx, cz = SpatialGrid.cell_coords(sx, sz)
  local lod = lodLevel or 0
  local allowNarrowGap = (lod < 2) and (tier.canNarrowGap == true)
  local allowWideGap = (lod < 2) and (tier.canWideGapTeleport == true) and (bot.heldItem == HELD_ITEM.TELEPORT)
  outBuf.allowNarrowGap = allowNarrowGap
  outBuf.allowWideGap = allowWideGap
  outBuf.wideGapTeleportReady = false
  outBuf.wideGapDirX = 0.0
  outBuf.wideGapDirZ = 0.0
  outBuf.suppressNonGapTeleport = false
  if selfStunned then
    return outBuf
  end

  percSSReady = false
  percAllowNarrowGap = allowNarrowGap
  percAllowWideGap = allowWideGap
  refresh_reward_prio_map(bot, stats, outBuf.selfHpRatio)

  local errRange = tier.powerErrorRange or 0.0
  local seedH = 1
  if errRange > 0.0 then
    seedH = floor((aiState and aiState.powerBiasSeed) or 1) % 2147483647
    if seedH <= 0 then
      seedH = seedH + 2147483646
    end
  end

  local playerGrid = worldView.playerGrid
  if lod <= 1 and playerGrid and playerGrid.cells and playerGrid.lens then
    local canPredict = (lod == 0) and tier.canPredictVelocity
    local flashRangeSq = Config.FLASHBANG_RADIUS * Config.FLASHBANG_RADIUS
    local snowRangeSq = Config.SNOWBALL_RADIUS * Config.SNOWBALL_RADIUS
    local maxH = MAX_HEIGHT_DIFF
    local maxK = (lod == 0) and AiConfig.THREAT_TOP_K or 2
    local maxScanD2 = (lod == 0) and 1600.0 or 784.0
    local threatsArr = outBuf.threats
    local selfUid = botSnap.userId
    local nowEps = now + TIME_EPS
    local invSelfP15 = 1.0 / (selfPower + 15.0)
    local maxErrMul = 1.0 + errRange
    local hasErr = (errRange > 0.0)
    local crossEnemyCount = 0
    local canHuntCross = (lod <= 1) and (selfAliveBlades > 0)
    local tCount = 0
    local minTopScore = 0.0
    local flashCnt = 0
    local snowCnt = 0

    local pCells, pLens = playerGrid.cells, playerGrid.lens
    local tScoreArr, tSnapArr, tSameArr, tD2Arr, tPwrArr = topScore, topSnap, topSame, topD2, topPwr
    local maxThrowSq = (flashRangeSq > snowRangeSq) and flashRangeSq or snowRangeSq
    local heldItem = bot.heldItem
    local needThrowCnt = (tickToken == nil) or (heldItem == HELD_FLASHBANG) or (heldItem == HELD_SNOWBALL)
    local errMulArr = nil
    if hasErr and aiState then
      if aiState._errMulSeed == seedH and aiState._errMulRange == errRange then
        errMulArr = aiState._errMulArr
      else
        errMulArr = {}
        aiState._errMulArr = errMulArr
        aiState._errMulSeed = seedH
        aiState._errMulRange = errRange
      end
    end
    local num32InvSelf = 32.0 * invSelfP15
    local cutFactor = 0.0
    local selfKey1 = cx * GRID_SIZE + cz + 1
    local pKeys
    if lod == 0 then
      pKeys = RING1_KEYS0[selfKey1]
    else
      maxScanD2 = 676.0
      local qi = ((sx >= -HALF_EXTENT + (cx + 0.5) * CELL_SIZE) and 1 or 0)
        + ((sz >= -HALF_EXTENT + (cz + 0.5) * CELL_SIZE) and 2 or 0)
      pKeys = QUAD_KEYS0[(selfKey1 - 1) * 4 + qi + 1]
    end
    local pKeyCount = #pKeys

    for ri = 1, pKeyCount do
      local cKey = pKeys[ri]
      local bLen = pLens[cKey]
      if bLen and bLen > 0 then
        local bucket = pCells[cKey]
        for bi = 1, bLen do
          local eSnap = bucket[bi]
          if eSnap then
            local dx = eSnap.x - sx
            local dz = eSnap.z - sz
            local d2 = dx * dx + dz * dz
            if d2 <= maxScanD2 and eSnap.userId ~= selfUid then
              local ePlayer = eSnap.player
              if ePlayer and ePlayer.state == ALIVE_STATE then
                local ey = eSnap.y or 0.0
                local dyP = sy - ey
                local sameLayer = (dyP <= maxH and dyP >= -maxH)
                local meta = ePlayer._aiMeta or get_or_init_player_meta(ePlayer)
                local rawPwr, eAlive, stCode, ePlat
                if tickToken ~= nil and meta.scanTok == tickToken then
                  rawPwr, eAlive, stCode, ePlat = meta.raw, meta.alive, meta.stCode, meta.plat
                else
                  if tickToken ~= nil and meta.tickToken == tickToken then
                    rawPwr, eAlive = meta.raw, meta.alive
                  else
                    rawPwr, eAlive = update_player_meta_power(meta, ePlayer, tickToken)
                  end
                  if ey < 0.10 then
                    ePlat = "plat_l0"
                  elseif meta.px == eSnap.x and meta.py == ey and meta.pz == eSnap.z then
                    ePlat = meta.plat
                  else
                    ePlat = resolve_platform_id(eSnap.x, ey, eSnap.z)
                    meta.px, meta.py, meta.pz, meta.plat = eSnap.x, ey, eSnap.z, ePlat
                  end
                  stCode = ((ePlayer.invulnerableEnd or 0.0) > nowEps) and 2
                    or (((ePlayer.protectedEnd or 0.0) > nowEps) and 1 or 0)
                  if tickToken ~= nil then
                    meta.stCode = stCode
                    meta.plat = ePlat
                    meta.scanTok = tickToken
                  end
                end
                if sameLayer and ePlat == selfPlat then
                  if needThrowCnt and d2 <= maxThrowSq and stCode == 0 then
                    if d2 <= flashRangeSq then flashCnt = flashCnt + 1 end
                    if d2 <= snowRangeSq then snowCnt = snowCnt + 1 end
                  end
                  local passPre = (tCount < maxK)
                  if not passPre then
                    local maxSt = (stCode == 0) and 1.0 or ((stCode == 1 or selfInvulnerable) and 0.12 or 2.0)
                    local ubD = maxSt * (rawPwr * maxErrMul + 15.0) * cutFactor - 4.0
                    passPre = (ubD > 0.0) and (d2 < ubD * ubD)
                  end
                  if passPre then
                    local ePower = rawPwr
                    if hasErr then
                      local mId = meta.id
                      local em = errMulArr and errMulArr[mId]
                      if not em then
                        local h = (((seedH * meta.mul + meta.add) % 2147483647) * 48271) % 2147483647
                        em = 1.0 + (((h % 20001) * 0.0001) - 1.0) * errRange
                        if em < 0.0 then em = 0.0 end
                        if errMulArr then errMulArr[mId] = em end
                      end
                      ePower = rawPwr * em
                    end
                    local statusMul = 1.0
                    if stCode == 1 then
                      statusMul = 0.12
                    elseif stCode == 2 then
                      statusMul = selfInvulnerable and 0.12 or ((eAlive > 0) and 2.0 or 1.25)
                    end
                    local passCut = (tCount < maxK)
                    if not passCut then
                      local maxD = statusMul * (ePower + 15.0) * cutFactor - 4.0
                      passCut = (maxD > 0.0) and (d2 < maxD * maxD)
                    end
                    if passCut then
                      local tScore = statusMul * (ePower + 15.0) * (num32InvSelf / (sqrt(d2) + 4.0))
                      if tCount < maxK or tScore > minTopScore then
                        local pos = (tCount < maxK) and (tCount + 1) or maxK
                        if tCount < maxK then tCount = pos end
                        while pos > 1 and tScore > tScoreArr[pos - 1] do
                          tScoreArr[pos], tSnapArr[pos], tSameArr[pos] = tScoreArr[pos - 1], tSnapArr[pos - 1], tSameArr[pos - 1]
                          tD2Arr[pos], tPwrArr[pos] = tD2Arr[pos - 1], tPwrArr[pos - 1]
                          pos = pos - 1
                        end
                        tScoreArr[pos], tSnapArr[pos], tSameArr[pos], tD2Arr[pos], tPwrArr[pos] = tScore, eSnap, true, d2, ePower
                        minTopScore = tScoreArr[tCount]
                        cutFactor = num32InvSelf / minTopScore
                      end
                    end
                  end
                else
                  if sameLayer then
                    local eStats = ePlayer.stats
                    local bRad = eSnap.bodyRadius or (eStats and eStats.bodyRadius) or BASE_BODY_RADIUS
                    local eROut = eSnap.rOut or (bRad + ((eStats and eStats.bladeLength) or BASE_BLADE_LENGTH))
                    local reachLim = eROut + selfBodyRadius + 1.5
                    if d2 <= reachLim * reachLim then
                      local ePower = rawPwr
                      if hasErr then
                        local mId = meta.id
                        local em = errMulArr and errMulArr[mId]
                        if not em then
                          local h = (((seedH * meta.mul + meta.add) % 2147483647) * 48271) % 2147483647
                          em = 1.0 + (((h % 20001) * 0.0001) - 1.0) * errRange
                          if em < 0.0 then em = 0.0 end
                          if errMulArr then errMulArr[mId] = em end
                        end
                        ePower = ePower * em
                      end
                      local statusMul = 1.0
                      if stCode == 1 then
                        statusMul = 0.12
                      elseif stCode == 2 then
                        statusMul = selfInvulnerable and 0.12 or ((eAlive > 0) and 2.0 or 1.25)
                      end
                      local tScore = statusMul * (ePower + 15.0) * (num32InvSelf / (sqrt(d2) + 4.0))
                      if tCount < maxK or tScore > minTopScore then
                        local pos = (tCount < maxK) and (tCount + 1) or maxK
                        if tCount < maxK then tCount = pos end
                        while pos > 1 and tScore > tScoreArr[pos - 1] do
                          tScoreArr[pos], tSnapArr[pos], tSameArr[pos] = tScoreArr[pos - 1], tSnapArr[pos - 1], tSameArr[pos - 1]
                          tD2Arr[pos], tPwrArr[pos] = tD2Arr[pos - 1], tPwrArr[pos - 1]
                          pos = pos - 1
                        end
                        tScoreArr[pos], tSnapArr[pos], tSameArr[pos], tD2Arr[pos], tPwrArr[pos] = tScore, eSnap, false, d2, ePower
                        minTopScore = tScoreArr[tCount]
                        cutFactor = num32InvSelf / minTopScore
                      end
                    end
                  end
                  if canHuntCross and stCode == 0 and is_platform_reachable(selfPlat, ePlat, allowNarrowGap, allowWideGap) then
                    crossEnemyCount = crossEnemyCount + 1
                    crossSnapBuf[crossEnemyCount] = eSnap
                    crossD2Buf[crossEnemyCount] = d2
                    crossPlatBuf[crossEnemyCount] = ePlat
                  end
                end
              end
            end
          end
        end
      end
    end

    outBuf.enemiesInFlashRange = flashCnt
    outBuf.enemiesInSnowRange = snowCnt
    outBuf.threatCount = tCount

    local bestTgt = nil
    local bestTgtScore = -1.0
    for k = 1, tCount do
      local eSnap = tSnapArr[k]
      local isSame = tSameArr[k]
      local ePlayer = eSnap.player
      local meta = ePlayer._aiMeta
      local ex, ey, ez = eSnap.x, eSnap.y or 0.0, eSnap.z
      local d2 = tD2Arr[k]
      local horizDist = sqrt(d2)
      local ePower = tPwrArr[k]
      local eAliveB = meta.alive
      local stCode = (tickToken ~= nil and meta.scanTok == tickToken)
        and meta.stCode
        or (((ePlayer.invulnerableEnd or 0.0) > nowEps) and 2 or (((ePlayer.protectedEnd or 0.0) > nowEps) and 1 or 0))
      local eInv, eProt = (stCode == 2), (stCode == 1)
      local advRatio = selfPower / (ePower + 10.0)
      if eInv and (not selfInvulnerable) then
        local capAdv = (eAliveB > 0) and 0.25 or 0.55
        if advRatio > capAdv then advRatio = capAdv end
      end
      local eStats = ePlayer.stats
      local eStun = (ePlayer.stunEnd or 0.0) > nowEps
      local eSlow = (ePlayer.slowEnd or 0.0) > nowEps
      local eMaxHp = (eStats and eStats.maxHealth) or BASE_MAX_HEALTH
      local eHp = ePlayer.health or 0.0
      local bRad = eSnap.bodyRadius or (eStats and eStats.bodyRadius) or BASE_BODY_RADIUS
      local slot = threatsArr[k]
      slot.userId, slot.player = eSnap.userId, ePlayer
      slot.x, slot.y, slot.z, slot.vx, slot.vz = ex, ey, ez, 0.0, 0.0
      slot.dist, slot.horizDist, slot.distSq = horizDist, horizDist, d2
      slot.bodyRadius = bRad
      slot.rOut = eSnap.rOut or (bRad + ((eStats and eStats.bladeLength) or BASE_BLADE_LENGTH))
      slot.power, slot.advRatio, slot.aliveBlades = ePower, advRatio, eAliveB
      slot.hp, slot.maxHp = eHp, eMaxHp
      slot.walkSpeed = (eStats and eStats.walkSpeed) or BASE_WALK_SPEED
      slot.invulnerable, slot.protected, slot.stunned, slot.slowed = eInv, eProt, eStun, eSlow
      slot.threatScore = topScore[k]
      if isSame and stCode == 0 and horizDist <= 32.0 then
        local vulnB = (eAliveB == 0 or eHp <= eMaxHp * 0.35) and 1.35 or 1.0
        local ccB = (eStun or eSlow) and 1.25 or 1.0
        local tgtScore = advRatio * vulnB * ccB * (26.0 / (horizDist + 5.0))
        if tgtScore > bestTgtScore then
          bestTgtScore = tgtScore
          bestTgt = slot
        end
      end
    end
    if bestTgt ~= nil and canPredict then
      bestTgt.vx, bestTgt.vz = update_enemy_velocity(aiState, bestTgt.userId, bestTgt.x, bestTgt.z, now, true)
    end

    if crossEnemyCount > 0 then
      local winCSnap = nil
      local winCEff, winCHoriz, winCD2, winCPwr, winCAdv = 0.0, 0.0, 0.0, 0.0, 1.0
      local winCKind, winCPortal, winCDrop, winCTac = nil, nil, false, 1.0
      local crossEngMul = arch.crossEngageMul or 1.0
      local dropAmbMul = arch.dropAmbushMul or 1.25
      local dropUpperMul = max(1.0, dropAmbMul)
      local highMul = tier.highLayerValueMul or 1.0
      local throneMul = tier.throneValueMul or 1.0
      for i = 1, crossEnemyCount do
        local eSnap = crossSnapBuf[i]
        local ePlayer = eSnap.player
        local meta = ePlayer._aiMeta
        local ePower = meta.raw
        if hasErr then
          local mId = meta.id
          local em = errMulArr and errMulArr[mId]
          if not em then
            local h = (((seedH * meta.mul + meta.add) % 2147483647) * 48271) % 2147483647
            em = 1.0 + (((h % 20001) * 0.0001) - 1.0) * errRange
            if em < 0.0 then em = 0.0 end
            if errMulArr then errMulArr[mId] = em end
          end
          ePower = ePower * em
        end
        local advRatio = selfPower / (ePower + 10.0)
        local eStats = ePlayer.stats
        local eMaxHp = (eStats and eStats.maxHealth) or BASE_MAX_HEALTH
        local isVuln = (meta.alive == 0) or ((ePlayer.health or 0.0) <= eMaxHp * 0.42)
        if selfInvulnerable or isVuln or advRatio >= 1.08 then
          local d2 = crossD2Buf[i]
          local horizDist = sqrt(d2)
          local ey = eSnap.y or 0.0
          local sameLayer = (abs(sy - ey) <= maxH)
          local goingUp = (ey > sy + maxH)
          local vulnB = isVuln and 1.42 or 1.0
          local ccB = ((ePlayer.stunEnd or 0.0) > nowEps or (ePlayer.slowEnd or 0.0) > nowEps) and 1.25 or 1.0
          local maxRoleMul = goingUp
            and (crossEngMul * (ey >= 6.0 and throneMul or highMul))
            or (sameLayer and crossEngMul or dropUpperMul)
          local numBase = advRatio * vulnB * ccB
          local maxNum = numBase * maxRoleMul * 26.0
          if (maxNum / (horizDist + 5.0)) > bestTgtScore then
            local allowD = 96.0
            if bestTgtScore > 0.0 then
              local ubD = (maxNum / bestTgtScore) - 5.0
              if ubD < allowD then allowD = ubD end
            end
            if allowD > 0.0 then
              local effDist, hopKind, hopPortal = resolve_effective_path(
                sx, sy, sz, selfPlat,
                eSnap.x, ey, eSnap.z, horizDist,
                walkSpeed, activeCounts, blacklist, now, climbExtra,
                crossPlatBuf[i], allowD
              )
              if effDist ~= nil and effDist <= 96.0 then
                local isDropAmbush = (not sameLayer) and (not goingUp) and (hopKind == "drop") and isVuln and (horizDist <= 22.0)
                local tacticMul = isDropAmbush and dropAmbMul
                  or (goingUp and (crossEngMul * (ey >= 6.0 and throneMul or highMul))
                  or (sameLayer and crossEngMul or 1.0))
                local tgtScore = numBase * tacticMul * (26.0 / (effDist + 5.0))
                if tgtScore > bestTgtScore then
                  bestTgtScore = tgtScore
                  winCSnap, winCEff, winCHoriz, winCD2 = eSnap, effDist, horizDist, d2
                  winCPwr, winCAdv, winCKind, winCPortal = ePower, advRatio, hopKind, hopPortal
                  winCDrop, winCTac = isDropAmbush, tacticMul
                end
              end
            end
          end
        end
      end
      if winCSnap ~= nil then
        local ePlayer = winCSnap.player
        local meta, eStats = ePlayer._aiMeta, ePlayer.stats
        local ex, ey, ez = winCSnap.x, winCSnap.y or 0.0, winCSnap.z
        local vx, vz = update_enemy_velocity(aiState, winCSnap.userId, ex, ez, now, canPredict)
        local bRad = winCSnap.bodyRadius or (eStats and eStats.bodyRadius) or BASE_BODY_RADIUS
        local cSlot = outBuf.crossTargetSlot
        cSlot.userId, cSlot.player = winCSnap.userId, ePlayer
        cSlot.x, cSlot.y, cSlot.z, cSlot.vx, cSlot.vz = ex, ey, ez, vx, vz
        cSlot.dist, cSlot.horizDist, cSlot.distSq = winCEff, winCHoriz, winCD2
        cSlot.bodyRadius = bRad
        cSlot.rOut = winCSnap.rOut or (bRad + ((eStats and eStats.bladeLength) or BASE_BLADE_LENGTH))
        cSlot.power, cSlot.advRatio, cSlot.aliveBlades = winCPwr, winCAdv, meta.alive
        cSlot.hp = ePlayer.health or 0.0
        cSlot.maxHp = (eStats and eStats.maxHealth) or BASE_MAX_HEALTH
        cSlot.walkSpeed = (eStats and eStats.walkSpeed) or BASE_WALK_SPEED
        cSlot.invulnerable, cSlot.protected = false, false
        cSlot.stunned = (ePlayer.stunEnd or 0.0) > nowEps
        cSlot.slowed = (ePlayer.slowEnd or 0.0) > nowEps
        cSlot.threatScore, cSlot.crossLayer = 0.0, true
        cSlot.hopKind = winCKind
        cSlot.hopPortalId = winCPortal and winCPortal.id or nil
        cSlot.hopPortal = winCPortal
        cSlot.isDropAmbush, cSlot.tacticMul = winCDrop, winCTac
        bestTgt = cSlot
      end
    end

    outBuf.bestTarget = bestTgt
    outBuf.bestTargetScore = bestTgtScore
    if tCount > 0 then
      outBuf.primaryThreat = threatsArr[1]
    end
  end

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
    if tickToken ~= nil then
      if iceGrid ~= iceSoaGridRef then
        iceSoaGridRef = iceGrid
        for k = 1, TOTAL_GRID_CELLS do iceRawLen[k] = -1 end
      end
      if tickToken ~= iceSoaTok then
        iceSoaTok = tickToken
        iceSoaCursor = ICE_OVERFLOW_BASE
      end
      iceCurTok = tickToken
    else
      iceManualTok = iceManualTok - 1
      iceCurTok = iceManualTok
      iceSoaGridRef = iceGrid
      iceSoaCursor = ICE_OVERFLOW_BASE
      for k = 1, TOTAL_GRID_CELLS do iceRawLen[k] = -1 end
    end
    if lod == 0 then
      local found = scan_ice_ring(
        outBuf, iceGrid, cx, cz, 1,
        sx, sy, sz, selfPlat,
        true, true, selfPower, bot, selfHpRatio,
        tier, arch, walkSpeed, activeCounts, blacklist, now, climbExtra
      )
      if not found or (outBuf.bestIceScore or -1.0) < 0.045 then
        scan_ice_ring(
          outBuf, iceGrid, cx, cz, 2,
          sx, sy, sz, selfPlat,
          false, true, selfPower, bot, selfHpRatio,
          tier, arch, walkSpeed, activeCounts, blacklist, now, climbExtra
        )
      end
    elseif lod == 1 then
      scan_ice_ring(
        outBuf, iceGrid, cx, cz, 1,
        sx, sy, sz, selfPlat,
        false, true, selfPower, bot, selfHpRatio,
        tier, arch, walkSpeed, activeCounts, blacklist, now, climbExtra
      )
    else
      local found = scan_ice_ring(
        outBuf, iceGrid, cx, cz, 0,
        sx, sy, sz, selfPlat,
        false, false, selfPower, bot, selfHpRatio,
        tier, arch, walkSpeed, activeCounts, blacklist, now, climbExtra
      )
      if not found then
        scan_ice_ring(
          outBuf, iceGrid, cx, cz, 1,
          sx, sy, sz, selfPlat,
          false, false, selfPower, bot, selfHpRatio,
          tier, arch, walkSpeed, activeCounts, blacklist, now, climbExtra
        )
      end
    end
  end

  local worldDrops = worldView.worldDrops
  local skipDrops = false
  if lod <= 1 and tickToken ~= nil and worldDrops ~= nil then
    if tickToken ~= dropEmptyTok or worldDrops ~= dropEmptyRef then
      dropEmptyTok = tickToken
      dropEmptyRef = worldDrops
      dropIsEmpty = (next(worldDrops) == nil)
    end
    skipDrops = dropIsEmpty
  end
  if lod <= 1 and not skipDrops and (worldDrops == nil or next(worldDrops) ~= nil) then
    local bestDrop = nil
    local bestDropDist = 54.0
    local bestDropScore = -1.0
    local bestDropVal = 1.0
    local bestDropHopKind = nil
    local bestDropHopPortalId = nil
    local bestDropHopPortal = nil
    local crossLootMul = arch.crossLootMul or 1.0

    local dropGrid = worldView.dropGrid
    if dropGrid and dropGrid.cells and dropGrid.lens then
      local dCells = dropGrid.cells
      local dLens = dropGrid.lens
      local x1 = (lod == 0 and cx > 0) and (cx - 1) or cx
      local x2 = (lod == 0 and cx < MAX_GRID_IDX) and (cx + 1) or cx
      local z1 = (lod == 0 and cz > 0) and (cz - 1) or cz
      local z2 = (lod == 0 and cz < MAX_GRID_IDX) and (cz + 1) or cz
      local nowLockLim = now + 0.50
      local nowExpLim = now + TIME_EPS
      for gx = x1, x2 do
        local rowBase = gx * GRID_SIZE
        for gz = z1, z2 do
          local key = rowBase + gz
          local bLen = dLens[key]
          if bLen and bLen > 0 then
            local bucket = dCells[key]
            for i = 1, bLen do
              local drop = bucket[i]
              if drop
                and (drop.expireAt == nil or drop.expireAt > nowExpLim)
                and (drop.unlockAt == nil or drop.unlockAt <= nowLockLim)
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
                  bestDropHopPortal = hopPortal
                end
              end
            end
          end
        end
      end
      if lod == 0 and bestDropScore < 0.12 then
        local r2Keys = RING2_KEYS0[cx * GRID_SIZE + cz + 1]
        for ri = 1, #r2Keys do
          local key = r2Keys[ri]
          local bLen = dLens[key]
          if bLen and bLen > 0 then
            local bucket = dCells[key]
            for i = 1, bLen do
              local drop = bucket[i]
              if drop
                and (drop.expireAt == nil or drop.expireAt > nowExpLim)
                and (drop.unlockAt == nil or drop.unlockAt <= nowLockLim)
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
                  bestDropHopPortal = hopPortal
                end
              end
            end
          end
        end
      end
    else
      local drops = worldDrops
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
              bestDropHopPortal = hopPortal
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
      outBuf.bestDropHopPortal = bestDropHopPortal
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
    local lCross = abs(ly - sy) > MAX_HEIGHT_DIFF
    outBuf.leaderCrossLayer = lCross
    local canHuntLeader = (not outBuf.protectedLocked)
      and (selfAliveBlades > 0)
      and (selfInvulnerable or ((stats and stats.bladeLevel) or 1) >= 3 or arch.id == "hunter")
      and (lCross or lHorizDist > 25.0)
    local lPlayer = leaderInfo.player
    if canHuntLeader
      and lPlayer
      and lPlayer.state == ALIVE_STATE
      and (lPlayer.invulnerableEnd or 0.0) <= nowEps
      and (lPlayer.protectedEnd or 0.0) <= nowEps
    then
      local lPlat
      if ly < 0.10 then
        lPlat = "plat_l0"
      elseif leaderCacheX == lx and leaderCacheY == ly and leaderCacheZ == lz then
        lPlat = leaderCachePlat
      else
        lPlat = resolve_platform_id(lx, ly, lz)
        leaderCacheX, leaderCacheY, leaderCacheZ = lx, ly, lz
        leaderCachePlat = lPlat
      end
      local effDist, hopKind, hopPortal = resolve_effective_path(
        sx, sy, sz, selfPlat,
        lx, ly, lz, lHorizDist,
        walkSpeed, activeCounts, blacklist, now, climbExtra,
        lPlat
      )
      if effDist ~= nil then
        local lPower = eval_enemy_power_fast(lPlayer, errRange, seedH, tickToken)
        outBuf.leaderDist = effDist
        outBuf.leaderAdvRatio = selfPower / (lPower + 10.0)
        outBuf.leaderLayerMul = (ly >= 6.0) and (tier.throneValueMul or 1.0)
          or ((ly >= 3.1) and (tier.highLayerValueMul or 1.0) or 1.0)
        outBuf.leaderHopKind = hopKind
        outBuf.leaderHopPortalId = hopPortal and hopPortal.id or nil
        outBuf.leaderHopPortal = hopPortal
        outBuf.leaderValid = true
      end
    end
  end

  return outBuf
end

return AiPerception
