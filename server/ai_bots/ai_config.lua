local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology

local AiConfig = {}

AiConfig.INTENT = {
  FLEE = "Flee",
  LOOT_DROP = "LootDrop",
  FARM_ICE = "FarmIce",
  ENGAGE = "Engage",
  HUNT_LEADER = "HuntLeader",
  ROAM = "Roam",
}

AiConfig.INTENT_ORDER = {
  AiConfig.INTENT.FLEE,
  AiConfig.INTENT.LOOT_DROP,
  AiConfig.INTENT.FARM_ICE,
  AiConfig.INTENT.ENGAGE,
  AiConfig.INTENT.HUNT_LEADER,
  AiConfig.INTENT.ROAM,
}

AiConfig.TIERS = {
  novice = {
    id = "novice",
    weight = 40,
    lod0Stride = 6,
    reactionDelay = 0.35,
    steerNoiseRad = math.rad(18.0),
    powerErrorRange = 0.30,
    potionPowerFactor = 0.0,
    canPredictVelocity = false,
    useFlashbangRange = 10.0,
    useSnowballRange = 14.0,
    potionHpRatio = 0.25,
    canOffensiveTeleport = false,
    canEscapeTeleport = true,
    escapeTeleportHpRatio = 0.22,
    canNarrowGap = false,
    canWideGapTeleport = false,
    climbExtraCostSec = 8.5,
    highLayerValueMul = 0.72,
    throneValueMul = 0.55,
    roamL1Prob = 0.10,
    roamL2Prob = 0.00,
    crossEscapeMaxDist = 8.0,
  },
  standard = {
    id = "standard",
    weight = 45,
    lod0Stride = 3,
    reactionDelay = 0.18,
    steerNoiseRad = math.rad(8.0),
    powerErrorRange = 0.12,
    potionPowerFactor = 0.75,
    canPredictVelocity = true,
    useFlashbangRange = 18.0,
    useSnowballRange = 18.0,
    potionHpRatio = 0.38,
    canOffensiveTeleport = false,
    canEscapeTeleport = true,
    escapeTeleportHpRatio = 0.65,
    canNarrowGap = true,
    canWideGapTeleport = false,
    climbExtraCostSec = 0.0,
    highLayerValueMul = 1.05,
    throneValueMul = 1.12,
    roamL1Prob = 0.22,
    roamL2Prob = 0.08,
    crossEscapeMaxDist = 16.5,
  },
  elite = {
    id = "elite",
    weight = 15,
    lod0Stride = 2,
    reactionDelay = 0.08,
    steerNoiseRad = math.rad(3.0),
    powerErrorRange = 0.05,
    potionPowerFactor = 0.75,
    canPredictVelocity = true,
    useFlashbangRange = 22.0,
    useSnowballRange = 20.0,
    potionHpRatio = 0.42,
    potionBladeRatio = 0.35,
    canOffensiveTeleport = true,
    canEscapeTeleport = true,
    escapeTeleportHpRatio = 0.75,
    canNarrowGap = true,
    canWideGapTeleport = true,
    climbExtraCostSec = -0.35,
    highLayerValueMul = 1.25,
    throneValueMul = 1.48,
    roamL1Prob = 0.30,
    roamL2Prob = 0.25,
    crossEscapeMaxDist = 18.5,
  },
}

AiConfig.TIER_ORDER = { "novice", "standard", "elite" }

AiConfig.ARCHETYPES = {
  farmer = {
    id = "farmer",
    weight = 25,
    farm = 1.30,
    brawl = 0.75,
    scav = 1.00,
    hunt = 0.70,
    highLayerIceMul = 1.32,
    crossLootMul = 1.05,
    crossEngageMul = 0.85,
    crossHuntMul = 0.85,
    dropAmbushMul = 0.90,
    crossEscapeBonus = 0.18,
  },
  brawler = {
    id = "brawler",
    weight = 25,
    farm = 0.85,
    brawl = 1.35,
    scav = 1.00,
    hunt = 1.05,
    highLayerIceMul = 0.95,
    crossLootMul = 1.00,
    crossEngageMul = 1.18,
    crossHuntMul = 1.10,
    dropAmbushMul = 1.45,
    crossEscapeBonus = 0.12,
  },
  scavenger = {
    id = "scavenger",
    weight = 25,
    farm = 1.00,
    brawl = 0.90,
    scav = 1.45,
    hunt = 0.95,
    highLayerIceMul = 1.08,
    crossLootMul = 1.38,
    crossEngageMul = 0.95,
    crossHuntMul = 0.95,
    dropAmbushMul = 1.10,
    crossEscapeBonus = 0.32,
  },
  hunter = {
    id = "hunter",
    weight = 25,
    farm = 0.95,
    brawl = 1.10,
    scav = 1.05,
    hunt = 1.50,
    highLayerIceMul = 1.00,
    crossLootMul = 1.05,
    crossEngageMul = 1.38,
    crossHuntMul = 1.38,
    dropAmbushMul = 1.28,
    crossEscapeBonus = 0.16,
  },
}

AiConfig.ARCHETYPE_ORDER = { "farmer", "brawler", "scavenger", "hunter" }

AiConfig.LOD = {
  NEAR_DIST = 65.0,
  MID_DIST = 130.0,
  LOD1_STRIDE = 10,
  LOD2_STRIDE = 20,
  REFRESH_TICKS = 15,
}

AiConfig.MAX_THINKS_PER_TICK = 16
AiConfig.MOVE_DIR_DOT_THRESHOLD = 0.990

AiConfig.HYSTERESIS_BONUS = 0.18
AiConfig.INTENT_MIN_HOLD_SEC = 0.75
AiConfig.PROTECTED_PRE_ENGAGE_SEC = 0.25
AiConfig.ROAM_HALF_EXTENT = SpatialTopology.SAFE_HALF_EXTENT
AiConfig.ROAM_REACH_DIST = 6.0
AiConfig.ROAM_TIMEOUT_SEC = 8.0

AiConfig.WALL_AVOID_START = 84.0
AiConfig.WALL_AVOID_HARD = SpatialTopology.SAFE_HALF_EXTENT
AiConfig.OBSTACLE_AVOID_DIST = 3.5
AiConfig.OBSTACLE_AVOID_MAX = 6
AiConfig.STATIC_OBSTACLE_LOOKAHEAD = 6.5
AiConfig.STATIC_OBSTACLE_PAD = 0.55
AiConfig.STATIC_OBSTACLE_TANGENT_BONUS = 0.38
AiConfig.ICE_HEIGHT_PENALTY_THRESHOLD = 2.5
AiConfig.ICE_HEIGHT_PENALTY_FACTOR = 0.22
AiConfig.ICE_CHANNEL_PREF_BONUS = 1.18
AiConfig.STUCK_OBSTACLE_CHECK_DIST = 2.6
AiConfig.RAMP_ENTRIES = SpatialTopology.RAMP_ENTRIES
AiConfig.CLIMB_PHASE = {
  IDLE = 0,
  APPROACH = 1,
  CLIMB_SEG1 = 2,
  CLIMB_SEG2 = 3,
  TOP_OUT = 4,
}
AiConfig.CLIMB_COMMIT_DIST = 18.0
AiConfig.CLIMB_NEAR_COMMIT_DIST = 2.5
AiConfig.CLIMB_GATE_OPEN_DIST = 1.4
AiConfig.CLIMB_ALIGN_COS = 0.80
AiConfig.CLIMB_SEG1_DONE_GAIN = 1.65
AiConfig.CLIMB_JUMP_TRIGGER_DIST = 0.95
AiConfig.CLIMB_JUMP_COOLDOWN_SEC = 0.55
AiConfig.CLIMB_USABLE_MARGIN = 0.55
AiConfig.CLIMB_JUMP_CEIL_MARGIN = 0.30
AiConfig.CLIMB_SEG2_ENTER_TOL = 0.25
AiConfig.CLIMB_SEG2_GAIN_INWARD_MIN = -1.0
AiConfig.CLIMB_TOP_OUT_REMAIN = 0.25
AiConfig.CLIMB_TOP_OUT_HEIGHT_TOL = 0.10
AiConfig.CLIMB_TOP_OUT_INWARD_MIN = 1.15
AiConfig.CLIMB_MOVE_REFRESH_TICKS = 4
AiConfig.CLIMB_SEG_TIMEOUT_SEC = 1.8
AiConfig.CLIMB_SEG_MIN_RISE = 0.35
AiConfig.CLIMB_APPROACH_MIN_ADVANCE = 0.45
AiConfig.CLIMB_TOTAL_TIMEOUT_SEC = 4.2
AiConfig.CLIMB_BACKOFF_SEC = 0.6
AiConfig.CLIMB_BLACKLIST_SEC = 5.0
AiConfig.CLIMB_CONGESTION_THRESHOLD = 2
AiConfig.CLIMB_CONGESTION_PENALTY_SEC = 18.0
AiConfig.CLIMB_LANE_BIASES = { -0.92, 0.92, -0.42, 0.42, -0.68, 0.68 }
AiConfig.DROP_ENTRY_COMMIT_DIST = 2.4
AiConfig.DROP_WINDOW_HOLD_SEC = 0.85
AiConfig.EDGE_SAFETY_MARGIN = 1.95
AiConfig.GAP_PHASE = {
  IDLE = 0,
  APPROACH = 1,
  LEAPING = 2,
}
AiConfig.GAP_COMMIT_DIST = 14.0
AiConfig.NARROW_GAP_TIMEOUT_SEC = 1.65
AiConfig.WIDE_GAP_TIMEOUT_SEC = 2.40
AiConfig.WIDE_GAP_ALIGN_COS = 0.960
AiConfig.ROAM_HIGH_ANCHORS = {
  L1 = {
    { x = 0.0, y = 3.6, z = -22.0, jitter = 2.0 },
    { x = 0.0, y = 3.6, z = 22.0, jitter = 2.0 },
    { x = -22.0, y = 3.6, z = 0.0, jitter = 2.0 },
    { x = 22.0, y = 3.6, z = 0.0, jitter = 2.0 },
    { x = 54.0, y = 3.6, z = -54.0, jitter = 3.0 },
    { x = -54.0, y = 3.6, z = -54.0, jitter = 2.0 },
    { x = 61.5, y = 3.6, z = 58.0, jitter = 2.0 },
    { x = -43.5, y = 3.6, z = 54.0, jitter = 1.5 },
  },
  L2 = {
    { x = 0.0, y = 7.2, z = 0.0, jitter = 2.2 },
    { x = -3.0, y = 7.2, z = -3.0, jitter = 1.5 },
    { x = 3.0, y = 7.2, z = 3.0, jitter = 1.5 },
  },
}
AiConfig.THREAT_TOP_K = 4
AiConfig.STUCK_CHECK_INTERVAL = 1.0
AiConfig.STUCK_MIN_DIST = 0.45
AiConfig.STUCK_ESCAPE_DURATION = 0.80
AiConfig.STUCK_ESCAPE_ANGLE_RAD = math.rad(105.0)
AiConfig.ITEM_GLOBAL_COOLDOWN = 0.40
-- AI 双招分档参数：novice 按固定间隔低频尝试并允许误判；standard/elite 在思考拍按条件即时决策
AiConfig.BLADE_SKILL_TUNING = {
  novice = {
    attemptIntervalSec = 3.0,
    misjudgeChance = 0.5,
  },
  standard = {
    attemptIntervalSec = 0.0,
    misjudgeChance = 0.0,
  },
  elite = {
    attemptIntervalSec = 0.0,
    misjudgeChance = 0.0,
  },
}
-- 按 LOD0/LOD1/LOD2 控制双招候选评估最小间隔（秒），远距降低决策频率、靠近恢复正常判断
AiConfig.SKILL_LOD_INTERVAL_SEC = { 0.0, 1.5, 3.0 }

AiConfig.POPULATION_STEP_INTERVAL = 2.0
AiConfig.POPULATION_STEP_TICKS = 60
AiConfig.MAX_SPAWN_PER_STEP = 4
AiConfig.MAX_DEAD_RETIRE_PER_STEP = 4
AiConfig.EXCESS_GRACE_SECONDS = 10.0
AiConfig.LIQUIDITY_ENABLED = true
AiConfig.LIQUIDITY_RESPAWN_MIN = 3
AiConfig.LIQUIDITY_RESPAWN_MAX = 6
AiConfig.LIQUIDITY_LEAVE_PROB = 0.65
AiConfig.DEFAULT_TARGET_POPULATION = Config.AI_DEFAULT_TARGET_POPULATION
AiConfig.MAX_BOTS = Config.AI_MAX_BOTS

AiConfig.NAME_PREFIXES = {
  "极速", "旋风", "霜刃", "星河", "橘猫", "棉花",
  "青柠", "可乐", "糯米", "蛋黄", "奶酪", "薄荷",
  "云朵", "赤焰", "雷霆", "幽蓝", "翡翠", "糖霜",
  "雪松", "晨曦", "晚风", "流星", "布丁", "团子",
}

AiConfig.NAME_SUFFIXES = {
  "刀客", "蛋仔", "剑圣", "小侠", "旋涡", "滚滚",
  "骑士", "飞燕", "闪电", "大师", "浪人", "影刃",
  "先锋", "游侠", "猎手", "圆球", "泡泡", "猛将",
  "冠军", "行者", "达人", "精灵", "星探", "快手",
}

local function pick_weighted(order, tableByKey, rng)
  local total = 0
  for i = 1, #order do
    total = total + (tableByKey[order[i]].weight or 0)
  end
  if total <= 0 then
    return order[1]
  end
  local roll = rng.nextInt(1, total)
  local acc = 0
  for i = 1, #order do
    local key = order[i]
    acc = acc + (tableByKey[key].weight or 0)
    if roll <= acc then
      return key
    end
  end
  return order[#order]
end

function AiConfig.pick_tier(rng)
  return pick_weighted(AiConfig.TIER_ORDER, AiConfig.TIERS, rng)
end

function AiConfig.pick_archetype(rng)
  return pick_weighted(AiConfig.ARCHETYPE_ORDER, AiConfig.ARCHETYPES, rng)
end

function AiConfig.get_tier(tierId)
  return AiConfig.TIERS[tierId] or AiConfig.TIERS.standard
end

function AiConfig.get_archetype(archetypeId)
  return AiConfig.ARCHETYPES[archetypeId] or AiConfig.ARCHETYPES.farmer
end

function AiConfig.pick_display_name(rng, usedNames, seq)
  local prefixes = AiConfig.NAME_PREFIXES
  local suffixes = AiConfig.NAME_SUFFIXES
  local pCount = #prefixes
  local sCount = #suffixes
  for _ = 1, 16 do
    local name = prefixes[rng.nextInt(1, pCount)] .. suffixes[rng.nextInt(1, sCount)]
    if not usedNames or not usedNames[name] then
      return name
    end
  end
  local pIdx = ((seq or 1) - 1) % pCount + 1
  local sIdx = math.floor(((seq or 1) - 1) / pCount) % sCount + 1
  local base = prefixes[pIdx] .. suffixes[sIdx]
  if not usedNames or not usedNames[base] then
    return base
  end
  return base .. tostring((seq or 1) % 100)
end

return AiConfig
