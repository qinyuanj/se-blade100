-- 竞技场机器人（ArenaBot）配置中心：难度梯队、人格原型、LOD 调度与拟真昵称池（零引擎依赖）
local Config = require("common.blade100.config")

local AiConfig = {}

-- 意图枚举（与 ai_evaluator / ai_steering / ai_brain 共用）
AiConfig.INTENT = {
  FLEE = "Flee",
  LOOT_ORB = "LootOrb",
  FARM_ICE = "FarmIce",
  ENGAGE = "Engage",
  HUNT_LEADER = "HuntLeader",
  ROAM = "Roam",
}

-- 意图遍历顺序（保证确定性平局裁决）
AiConfig.INTENT_ORDER = {
  AiConfig.INTENT.FLEE,
  AiConfig.INTENT.LOOT_ORB,
  AiConfig.INTENT.FARM_ICE,
  AiConfig.INTENT.ENGAGE,
  AiConfig.INTENT.HUNT_LEADER,
  AiConfig.INTENT.ROAM,
}

-- 3 级难度梯队配置（默认分布：novice 40% / standard 45% / elite 15%）
AiConfig.TIERS = {
  novice = {
    id = "novice",
    weight = 40,
    lod0Stride = 6,        -- 5 Hz（每 6 tick）
    reactionDelay = 0.35,  -- 秒
    steerNoiseRad = math.rad(18.0),
    powerErrorRange = 0.30,
    potionPowerFactor = 0.0,
    canPredictVelocity = false,
    useFlashbangRange = 10.0,
    useSnowballRange = 18.0,
    potionHpRatio = 0.25,
    canOffensiveTeleport = false,
    canEscapeTeleport = true,
    escapeTeleportHpRatio = 0.22,
  },
  standard = {
    id = "standard",
    weight = 45,
    lod0Stride = 3,        -- 10 Hz（每 3 tick）
    reactionDelay = 0.18,
    steerNoiseRad = math.rad(8.0),
    powerErrorRange = 0.12,
    potionPowerFactor = 0.75,
    canPredictVelocity = true,
    useFlashbangRange = 25.0,
    useSnowballRange = 26.0,
    potionHpRatio = 0.38,
    canOffensiveTeleport = false,
    canEscapeTeleport = true,
    escapeTeleportHpRatio = 0.65,
  },
  elite = {
    id = "elite",
    weight = 15,
    lod0Stride = 2,        -- 15 Hz（每 2 tick）
    reactionDelay = 0.08,
    steerNoiseRad = math.rad(3.0),
    powerErrorRange = 0.05,
    potionPowerFactor = 0.75,
    canPredictVelocity = true,
    useFlashbangRange = 28.0,
    useSnowballRange = 28.0,
    potionHpRatio = 0.42,
    potionBladeRatio = 0.35,
    canOffensiveTeleport = true,
    canEscapeTeleport = true,
    escapeTeleportHpRatio = 0.75,
  },
}

AiConfig.TIER_ORDER = { "novice", "standard", "elite" }

-- 4 种行为原型（BotArchetype），默认均分各 25%
AiConfig.ARCHETYPES = {
  farmer = {
    id = "farmer",
    weight = 25,
    farm = 1.30,
    brawl = 0.75,
    scav = 1.00,
    hunt = 0.70,
  },
  brawler = {
    id = "brawler",
    weight = 25,
    farm = 0.85,
    brawl = 1.35,
    scav = 1.00,
    hunt = 1.05,
  },
  scavenger = {
    id = "scavenger",
    weight = 25,
    farm = 1.00,
    brawl = 0.90,
    scav = 1.45,
    hunt = 0.95,
  },
  hunter = {
    id = "hunter",
    weight = 25,
    farm = 0.95,
    brawl = 1.10,
    scav = 1.05,
    hunt = 1.50,
  },
}

AiConfig.ARCHETYPE_ORDER = { "farmer", "brawler", "scavenger", "hunter" }

-- 3 级 AOI LOD 距离与调度参数（R-069）
AiConfig.LOD = {
  NEAR_DIST = 65.0,
  MID_DIST = 130.0,
  LOD1_STRIDE = 10,        -- 3 Hz（每 10 tick）
  LOD2_STRIDE = 20,        -- 1.5 Hz（每 20 tick）
  REFRESH_TICKS = 15,      -- 每 0.5s 重算一次距最近真人的 LOD
}

-- 性能护栏与运动滤波常量
AiConfig.MAX_THINKS_PER_TICK = 16
AiConfig.MOVE_DIR_DOT_THRESHOLD = 0.990 -- 偏角 > ~8.1° 才重新下发 Controller:Move

-- 决策滞后与防抖参数
AiConfig.HYSTERESIS_BONUS = 0.18
AiConfig.INTENT_MIN_HOLD_SEC = 0.75
AiConfig.SHIELD_PRE_ENGAGE_SEC = 0.80   -- R-066：无敌剩余 <= 0.8s 时恢复战斗意图评估
AiConfig.ROAM_HALF_EXTENT = 160.0
AiConfig.ROAM_REACH_DIST = 6.0
AiConfig.ROAM_TIMEOUT_SEC = 8.0

-- Steering 与防卡死参数
AiConfig.WALL_AVOID_START = 175.0
AiConfig.WALL_AVOID_HARD = 192.0
AiConfig.OBSTACLE_AVOID_DIST = 3.5
AiConfig.OBSTACLE_AVOID_MAX = 6
AiConfig.THREAT_TOP_K = 4
AiConfig.STUCK_CHECK_INTERVAL = 1.0
AiConfig.STUCK_MIN_DIST = 0.45
AiConfig.STUCK_ESCAPE_DURATION = 0.80
AiConfig.STUCK_ESCAPE_ANGLE_RAD = math.rad(105.0)
AiConfig.ITEM_GLOBAL_COOLDOWN = 0.40

-- 人口水位调度与换人流动性参数（R-062, R-065）
AiConfig.POPULATION_STEP_INTERVAL = 2.0
AiConfig.POPULATION_STEP_TICKS = 60
AiConfig.MAX_SPAWN_PER_STEP = 4
AiConfig.EXCESS_GRACE_SECONDS = 10.0
AiConfig.RETIRE_MIN_AOI_DIST = 65.0
AiConfig.LIQUIDITY_ENABLED = true
AiConfig.LIQUIDITY_RESPAWN_MIN = 3
AiConfig.LIQUIDITY_RESPAWN_MAX = 6
AiConfig.LIQUIDITY_LEAVE_PROB = 0.65
AiConfig.DEFAULT_TARGET_POPULATION = Config.AI_DEFAULT_TARGET_POPULATION
AiConfig.MAX_BOTS = Config.AI_MAX_BOTS

-- 拟真双段安全昵称词库（24 × 24 = 576 组合）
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

---按默认权重确定性抽取难度档位
function AiConfig.pick_tier(rng)
  return pick_weighted(AiConfig.TIER_ORDER, AiConfig.TIERS, rng)
end

---按默认权重确定性抽取行为原型
function AiConfig.pick_archetype(rng)
  return pick_weighted(AiConfig.ARCHETYPE_ORDER, AiConfig.ARCHETYPES, rng)
end

---获取难度配置（缺省回退 standard）
function AiConfig.get_tier(tierId)
  return AiConfig.TIERS[tierId] or AiConfig.TIERS.standard
end

---获取行为原型配置（缺省回退 farmer）
function AiConfig.get_archetype(archetypeId)
  return AiConfig.ARCHETYPES[archetypeId] or AiConfig.ARCHETYPES.farmer
end

---确定性生成不重复的拟真昵称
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
