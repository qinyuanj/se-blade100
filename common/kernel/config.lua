-- 《百人转刀大比拼》核心常量与协议配置（零引擎依赖）
local Config = {}

-- 权威主循环步长与防追帧雪崩限制
Config.TICK_RATE = 30
Config.FIXED_DT = 1 / 30
Config.MAX_STEPS_PER_FRAME = 2

-- 竞技场边界（R-040）与防贴脸选点（R-041）
Config.ARENA_HALF_EXTENT = 200.0
Config.SAFE_HALF_EXTENT = 185.0
Config.SPAWN_DEFAULT_Y = 2.0
Config.SPAWN_SAMPLE_COUNT = 10
Config.SPAWN_SAFE_MIN_DIST = 15.0

-- 角色基础属性与硬上限（R-001，统一 6 项技能 Lv.1 -> Lv.10）
Config.SKILL_MAX_LEVEL = 10
Config.BASE_LEVEL = 1
Config.MAX_LEVEL = Config.SKILL_MAX_LEVEL
Config.BLADE_BASE_ATTACK = 10
Config.BLADE_ATTACK_PER_LEVEL = 10
Config.BASE_BLADE_DUR = Config.BLADE_BASE_ATTACK
Config.STEP_BLADE_DUR = Config.BLADE_ATTACK_PER_LEVEL

Config.BASE_BLADE_COUNT = 3
Config.MAX_BLADE_COUNT = Config.SKILL_MAX_LEVEL

Config.BASE_BLADE_SPEED_DEG = 90
Config.STEP_BLADE_SPEED_DEG = 20
Config.MAX_BLADE_SPEED_DEG = 270

Config.BASE_BLADE_LENGTH = 3.0
Config.STEP_BLADE_LENGTH = 0.5
Config.MAX_BLADE_LENGTH = 7.5

Config.BASE_WALK_SPEED = 6.0
Config.STEP_WALK_SPEED_PCT = 0.10
Config.MAX_WALK_SPEED_BONUS = 0.90
Config.SLOW_SPEED_MULTIPLIER = 0.5

Config.BASE_MAX_HEALTH = 100
Config.STEP_MAX_HEALTH_PCT = 0.30
Config.MAX_HEALTH_BONUS = 3.00
Config.MAX_HEALTH_CAP = 400

Config.BODY_RADIUS = 0.6
Config.MAX_HEIGHT_DIFF = 2.5

-- PvP 碰撞、空间网格、重铸与灵魂强化球常量（R-014, R-022 ~ R-029a）
Config.GRID_SIZE = 20
Config.GRID_CELL_SIZE = 20.0
Config.CLASH_SUBSTEPS = 2
Config.CLASH_HIT_COOLDOWN = 0.10
Config.HIT_GUARD_DURATION = 0.25
Config.REFORGE_DURATION = 3.0
Config.SOUL_ORB_RADIUS = 1.2
Config.SOUL_ORB_DURATION = 30.0
Config.SOUL_ORB_UPGRADE_MIN = 1
Config.SOUL_ORB_UPGRADE_MAX = 6

-- 统一世界掉落物（LootDrop）常量（切冰掉落 + 击杀掉落）
Config.MAX_WORLD_DROPS = 160
Config.DROP_TTL_SEC = 25.0
Config.DROP_BLINK_SEC = 5.0
Config.ICE_PICKUP_LOCK_SEC = 0.45
Config.KILL_PICKUP_LOCK_SEC = 0.35
Config.PICKUP_RADIUS = 1.8
Config.ICE_DROP_SCATTER_MIN = 1.8
Config.ICE_DROP_SCATTER_MAX = 3.2
Config.KILL_DROP_SCATTER_MIN = 2.5
Config.KILL_DROP_SCATTER_MAX = 4.2
Config.KILL_DROP_MAX_COUNT = 3
Config.OVERFLOW_FLAT_HEAL = 30

-- 无敌保护罩（Shield）与道具成长常量
Config.SPAWN_SHIELD_DURATION = 5.0
Config.ITEM_SHIELD_DURATION = 10.0
Config.MAX_SHIELD_DURATION = 15.0
Config.MAX_MOVE_STEPS = Config.SKILL_MAX_LEVEL - 1
Config.MAX_HP_STEPS = Config.SKILL_MAX_LEVEL - 1
Config.OVERFLOW_HEAL_PCT = 0.20

-- 冰封道具与动态刷新（R-020, R-042, R-043）
Config.ICE_KIND = {
  NORMAL = "normal",
  RARE = "rare",
}
Config.ICE_BLOCK_RADIUS = 1.2
Config.ICE_NORMAL_HP = 30
Config.ICE_RARE_HP = 80
Config.ICE_NORMAL_PROB = 0.80
Config.ICE_HIT_COOLDOWN = 0.20
Config.ICE_TARGET_BASE = 90
Config.ICE_TARGET_PER_PLAYER = 2.4
Config.ICE_TARGET_MIN = 110
Config.ICE_TARGET_MAX = 330
Config.ICE_REFILL_INTERVAL = 2.0
Config.ICE_REFILL_TICKS = 60
Config.ICE_REFILL_RATIO = 0.35
Config.ICE_REFILL_MIN = 2
Config.ICE_MIN_BLOCK_DIST = 4.5
Config.ICE_MIN_SPACING = 4.5
Config.ICE_MIN_PLAYER_DIST = 8.0
Config.ICE_SPAWN_MAX_ATTEMPTS = 32

-- 升级道具类型枚举（1~8）与持有道具枚举
Config.UPGRADE_TYPE = {
  BLADE_LEVEL = 1,
  BLADE_COUNT = 2,
  BLADE_SPEED = 3,
  BLADE_LENGTH = 4,
  WALK_SPEED = 5,
  MAX_HEALTH = 6,
  SHIELD = 7,
  HEAL_ALL = 8,
}

Config.HELD_ITEM = {
  SNOWBALL = "Snowball",
  FLASHBANG = "Flashbang",
  TELEPORT = "Teleport",
  POTION = "Potion",
}

Config.ICE_DROP_POOLS = {
  normal = {
    { kind = "upgrade", id = "blade_level", type = 1, weight = 1 },
    { kind = "upgrade", id = "blade_count", type = 2, weight = 1 },
    { kind = "upgrade", id = "blade_speed", type = 3, weight = 1 },
    { kind = "upgrade", id = "blade_length", type = 4, weight = 1 },
    { kind = "upgrade", id = "walk_speed", type = 5, weight = 1 },
    { kind = "upgrade", id = "max_health", type = 6, weight = 1 },
    { kind = "upgrade", id = "heal_all", type = 8, weight = 1 },
    { kind = "held", id = "Teleport", weight = 1 },
    { kind = "held", id = "Potion", weight = 1 },
  },
  rare = {
    { kind = "upgrade", id = "blade_level", type = 1, weight = 2 },
    { kind = "upgrade", id = "blade_count", type = 2, weight = 2 },
    { kind = "upgrade", id = "shield", type = 7, weight = 1 },
    { kind = "held", id = "Snowball", weight = 1 },
    { kind = "held", id = "Flashbang", weight = 1 },
  },
}

-- 玩家生命周期状态
Config.PLAYER_STATE = {
  SPAWNING = "Spawning",
  ALIVE = "Alive",
  DEAD = "Dead",
  RESPAWNING = "Respawning",
}

-- 复活方式与时间常量（R-004, R-050 ~ R-052）
Config.RESPAWN_MODE = {
  AUTO = "AutoRespawn",
  COIN = "CoinRespawn",
  KEEP = "KeepRespawn",
}
Config.RESPAWN_BASE_SECONDS = 8.0
Config.RESPAWN_STEP_SECONDS = 2.0
Config.RESPAWN_CHARM_REDUCTION = 5.0
Config.RESPAWN_MIN_SECONDS = 1.0
Config.RESPAWN_MAX_SECONDS = 60.0
Config.MAX_RESPAWN_CHARMS = 12
Config.RESPAWN_CHARM_INSTANT_MIN = 0.5
Config.RESPAWN_PAUSE_MAX_SECONDS = 15.0
Config.DEATH_SNAPSHOT_GRACE_SECONDS = 3.0
Config.MAX_PERM_STEPS = 2

-- 商城商品 ID 与商业化目录（R-004, R-050 ~ R-052）
-- 全部 9 项均为【地图商城】真实 raw_id
Config.GOODS_ID = {
  PERM_LV = "axZUj1BQdlxA3I4+",
  PERM_CNT = "axZUk1BQdlxA3I4/",
  PERM_SPD = "axZUllBQdlxA3I5A",
  PERM_LEN = "axZUmVBQdlxA3I5B",
  PERM_MOVE = "axZUnVBQdlxA3I5C",
  PERM_HP = "axZUoFBQdlxA3I5D",
  RESPAWN_CHARM = "axZYJ1BQdlxA3I5H",
  COIN_RESPAWN = "axZT51BQdlxA3I47",
  KEEP_RESPAWN = "axZTlVBQdlxA3I45",
}

Config.SHOP_CATALOG = {
  {
    goodsId = Config.GOODS_ID.PERM_LV,
    category = "perm_stat",
    permKey = "lv",
    upgradeType = 1,
    currency = "gold",
    cap = Config.MAX_PERM_STEPS,
    label = "永久刀具等级+1",
  },
  {
    goodsId = Config.GOODS_ID.PERM_CNT,
    category = "perm_stat",
    permKey = "cnt",
    upgradeType = 2,
    currency = "gold",
    cap = Config.MAX_PERM_STEPS,
    label = "永久刀子数量+1",
  },
  {
    goodsId = Config.GOODS_ID.PERM_SPD,
    category = "perm_stat",
    permKey = "spd",
    upgradeType = 3,
    currency = "gold",
    cap = Config.MAX_PERM_STEPS,
    label = "永久刀子转速+20°/s",
  },
  {
    goodsId = Config.GOODS_ID.PERM_LEN,
    category = "perm_stat",
    permKey = "len",
    upgradeType = 4,
    currency = "gold",
    cap = Config.MAX_PERM_STEPS,
    label = "永久刀子长度+0.5m",
  },
  {
    goodsId = Config.GOODS_ID.PERM_MOVE,
    category = "perm_stat",
    permKey = "move",
    upgradeType = 5,
    currency = "gold",
    cap = Config.MAX_PERM_STEPS,
    label = "永久移动速度+10%",
  },
  {
    goodsId = Config.GOODS_ID.PERM_HP,
    category = "perm_stat",
    permKey = "hp",
    upgradeType = 6,
    currency = "gold",
    cap = Config.MAX_PERM_STEPS,
    label = "永久生命+30%",
  },
  {
    goodsId = Config.GOODS_ID.RESPAWN_CHARM,
    category = "respawn_charm",
    currency = "gold",
    cap = Config.MAX_RESPAWN_CHARMS,
    label = "减复活道具(-5s)",
  },
  {
    goodsId = Config.GOODS_ID.COIN_RESPAWN,
    category = "respawn",
    respawnMode = Config.RESPAWN_MODE.COIN,
    currency = "gallery",
    label = "乐园币复活",
  },
  {
    goodsId = Config.GOODS_ID.KEEP_RESPAWN,
    category = "respawn",
    respawnMode = Config.RESPAWN_MODE.KEEP,
    currency = "gold",
    label = "金豆保级复活",
  },
}

-- 参数化刀阵与状态同步属性键（写入 EggyUnit:SetAttribute）
Config.ATTRS = {
  ANCHOR_TIME = "B_AnchorTime",
  ANCHOR_THETA = "B_AnchorTheta",
  OMEGA = "B_Omega",
  COUNT = "B_Count",
  LENGTH = "B_Len",
  LEVEL = "B_Level",
  MASK = "B_Mask",
  SHIELD_END = "B_ShieldEnd",
  STUN_END = "B_StunEnd",
  SLOW_END = "B_SlowEnd",
  HELD_ITEM = "B_HeldItem",
  IS_LEADER = "B_IsLeader",
  STATE = "B_State",
  REFORGE_END = "B_ReforgeEnd",
  DUMMY_ID = "B_DummyId",
  IS_DUMMY = "B_IsDummy",
  DUMMY_PATROL = "B_DummyPatrol",
  IS_BOT = "B_IsBot",
  BOT_TIER = "B_BotTier",
  UNIT_ID = "B_UnitId",
  ICE_REWARD_KIND = "B_IceRewardKind",
  ICE_REWARD_ID = "B_IceRewardId",
  DROP_ID = "B_DropId",
  DROP_KIND = "B_DropKind",
  DROP_REWARD_ID = "B_DropRewardId",
  DROP_SOURCE = "B_DropSource",
  DROP_UNLOCK_AT = "B_DropUnlockAt",
  DROP_EXPIRE_AT = "B_DropExpireAt",
  DROP_SPAWN_AT = "B_DropSpawnAt",
  DROP_ORIGIN_X = "B_DropOriginX",
  DROP_ORIGIN_Z = "B_DropOriginZ",
}

-- 出生禁用的原生动作状态（保留 Jumping 与 EggyRoll，仅眩晕期动态禁用 EggyRoll）
Config.DISABLED_CONTROLLER_STATES = {
  "EggyLiftStart",
  "Climbing",
  "EggyRush",
}

-- 主动持有道具参数（R-036 ~ R-039）
Config.SNOWBALL_RADIUS = 30.0
Config.SNOWBALL_DURATION = 10.0
Config.FLASHBANG_RADIUS = 30.0
Config.FLASHBANG_DURATION = 3.0
Config.TELEPORT_DISTANCE = 10.0
Config.TELEPORT_WALL_BACKOFF = 0.8
Config.TELEPORT_SHIELD_DURATION = 0.2

-- RemoteEvent 通道名称（双端共用）
Config.EVENTS = {
  INTENT = "Blade100_Intent",
  FX = "Blade100_FX",
  STATE = "Blade100_State",
  GM = "Blade100_GM",
}

-- Studio-only 权威 GM 面板与沙盒假人配置
Config.GM_DUMMY_PREFIX = "__gm_dummy_"
Config.GM_DUMMY_CONTAINER_NAME = "Blade100_SandboxDummies"
Config.GM_MAX_DUMMIES = 100
Config.GM_MAX_SPAWNED_ICE = 24
Config.GM_MAX_SPAWNED_ORBS = 16
Config.GM_SPAWN_FORWARD_DIST = 5.0
Config.GM_DUMMY_PATROL_RADIUS = 4.0
Config.GM_DUMMY_PATROL_SPEED = 4.0

-- 批量撒点（BatchSpawn）：数量、预设、棋盘间距与撒点禁区
Config.GM_BATCH_MIN = 1
Config.GM_BATCH_MAX = 100
Config.GM_BATCH_STEP = 5
Config.GM_BATCH_PRESET_ORDER = { "zero_blade", "normal", "maxed", "mixed" }
Config.GM_BATCH_PRESET_LABELS = {
  zero_blade = "木桩",
  normal = "普通",
  maxed = "满配",
  mixed = "混合",
}
-- 混合档构成：普通 60% / 木桩 20% / 满配 20%，余数归普通
Config.GM_BATCH_MIX = { normal = 0.6, zero_blade = 0.2, maxed = 0.2 }
Config.GM_BATCH_CELL_JITTER = 0.35
Config.GM_BATCH_PLAYER_MIN_DIST = 10.0
Config.GM_BATCH_DUMMY_MIN_DIST_TIERS = { 6.0, 4.0, 2.0 }
-- 撒点禁区：等级 >= 8 的刀阵覆盖圈（半径 = 刀长 + 余量）
Config.GM_BATCH_EXCLUDE_LEVEL = 8
Config.GM_BATCH_EXCLUDE_PAD = 1.0

-- 竞技场机器人（ArenaBot）基础标识与全局默认口径（R-060 ~ R-069）
Config.BOT_USER_PREFIX = "__bot_"
Config.BOT_CONTAINER_NAME = "Blade100_Bots"
Config.AI_DEFAULT_TARGET_POPULATION = 30
Config.AI_MAX_POPULATION = 100
Config.AI_MAX_BOTS = 99
Config.BOT_KILLS_COUNT_GLOBAL = false

---判断 UserId 是否属于沙盒假人虚拟账号段
function Config.is_dummy_user_id(userId)
  return type(userId) == "string"
    and string.sub(userId, 1, #Config.GM_DUMMY_PREFIX) == Config.GM_DUMMY_PREFIX
end

---判断 UserId 是否属于竞技场机器人（ArenaBot）虚拟账号段
function Config.is_bot_user_id(userId)
  return type(userId) == "string"
    and string.sub(userId, 1, #Config.BOT_USER_PREFIX) == Config.BOT_USER_PREFIX
end

---判断 UserId 是否属于任意虚拟单位（沙盒假人或竞技场机器人），用于统一屏蔽 UI / 商城 / 永久存档
function Config.is_virtual_user_id(userId)
  return Config.is_dummy_user_id(userId) or Config.is_bot_user_id(userId)
end

Config.INTENT_KIND = {
  USE_HELD_ITEM = "UseHeldItem",
  PAUSE_RESPAWN_TIMER = "PauseRespawnTimer",
  CANCEL_RESPAWN_PAUSE = "CancelRespawnPause",
}

-- 双端共享实体高度偏移与世界实体视觉规格（服务端 se_host 创建冰块/掉落物与双端菲涅尔/刀阶共用）
-- 纯客户端独占渲染/网格/特效/音效/打击感配置已剥离至 client/blade100/visual_assets.lua
Config.BLADE_HEIGHT_OFFSET = 1.0
Config.ICE_RARE_EFFECT_ID = "official://effect/432"

Config.BLADE_TIERS = {
  { minLevel = 8, tier = 4, r = 255, g = 80, b = 80, thicknessScale = 1.50, glowIntensity = 35 },
  { minLevel = 5, tier = 3, r = 190, g = 90, b = 255, thicknessScale = 1.30, glowIntensity = 20 },
  { minLevel = 3, tier = 2, r = 70, g = 180, b = 255, thicknessScale = 1.15, glowIntensity = 10 },
  { minLevel = 1, tier = 1, r = 220, g = 235, b = 255, thicknessScale = 1.00, glowIntensity = 0 },
}

Config.ICE_VISUALS = {
  normal = {
    meshId = "official://mesh/250152",
    skinId = "official://skin/250152_0",
    scale = 1.2,
    offsetY = -2.0,
    effectOffsetY = 0.0,
    color = { r = 130, g = 215, b = 255 },
    accentColor = { r = 200, g = 240, b = 255 },
    glow = false,
    glowIntensity = 0,
    minAlpha = 0.55,
  },
  rare = {
    meshId = "official://mesh/250152",
    skinId = "official://skin/250152_0",
    scale = 1.4,
    offsetY = -2.0,
    effectOffsetY = 1.4,
    color = { r = 255, g = 205, b = 70 },
    accentColor = { r = 195, g = 90, b = 255 },
    glow = true,
    glowIntensity = 40,
    minAlpha = 0.65,
  },
}

Config.SOUL_ORB_VISUAL = {
  -- ugc_钻石体（包围盒半长 3.00 x 2.50 x 3.00）
  meshId = "official://mesh/59302",
  skinId = "official://skin/59302_0",
  scale = 0.28,
  offsetY = 0.0,
  color = { r = 255, g = 215, b = 90 },
  accentColor = { r = 175, g = 90, b = 255 },
  glow = true,
  glowIntensity = 45,
  alpha = 0.95,
}

-- 统一世界掉落物与冰箱前置预览视觉规格（全部复用已验证通过的合法官方资产 ID）
Config.LOOT_DROP_VISUALS = {
  blade_level = {
    label = "攻+1",
    -- UGC_暴怒神符（包围盒半长 0.68 x 1.20 x 0.80）
    meshId = "official://mesh/57985",
    skinId = "official://skin/57985_0",
    scale = 0.75,
    color = { r = 255, g = 95, b = 70 },
    accentColor = { r = 255, g = 180, b = 120 },
    glow = true,
    glowIntensity = 35,
  },
  blade_count = {
    label = "刀+1",
    -- 哥特长剑（包围盒半长 0.50 x 7.00 x 1.50）
    meshId = "official://mesh/57363",
    skinId = "official://skin/57363_0",
    scale = 0.18,
    color = { r = 75, g = 185, b = 255 },
    accentColor = { r = 175, g = 230, b = 255 },
    glow = true,
    glowIntensity = 32,
  },
  blade_speed = {
    label = "速+1",
    -- 雷电（包围盒半长 0.58 x 2.15 x 0.17）
    meshId = "official://mesh/400794",
    skinId = "official://skin/400794_0",
    scale = 0.48,
    color = { r = 80, g = 240, b = 225 },
    accentColor = { r = 185, g = 255, b = 245 },
    glow = false,
    glowIntensity = 20,
  },
  blade_length = {
    label = "长+1",
    -- 哥特骑枪（包围盒半长 1.00 x 6.50 x 1.00）
    meshId = "official://mesh/57365",
    skinId = "official://skin/57365_0",
    scale = 0.20,
    color = { r = 195, g = 105, b = 255 },
    accentColor = { r = 230, g = 180, b = 255 },
    glow = false,
    glowIntensity = 22,
  },
  walk_speed = {
    label = "移+1",
    -- 加速鞋（包围盒半长 1.88 x 1.42 x 1.08）
    meshId = "official://mesh/400807",
    skinId = "official://skin/400807_0",
    scale = 0.48,
    color = { r = 110, g = 235, b = 120 },
    accentColor = { r = 190, g = 255, b = 195 },
    glow = false,
    glowIntensity = 18,
  },
  max_health = {
    label = "血+1",
    -- 爱心水晶
    meshId = "official://mesh/59472",
    skinId = "official://skin/59472_0",
    scale = 0.30,
    color = { r = 255, g = 110, b = 165 },
    accentColor = { r = 255, g = 190, b = 215 },
    glow = false,
    glowIntensity = 18,
  },
  shield = {
    label = "护盾",
    -- 哥特盾牌（包围盒半长 0.50 x 2.50 x 2.00）
    meshId = "official://mesh/57362",
    skinId = "official://skin/57362_0",
    scale = 0.42,
    color = { r = 255, g = 215, b = 65 },
    accentColor = { r = 255, g = 245, b = 170 },
    glow = true,
    glowIntensity = 42,
  },
  heal_all = {
    label = "满血",
    -- 小型加血包
    meshId = "official://mesh/400620",
    skinId = "official://skin/400620_0",
    scale = 0.65,
    color = { r = 70, g = 240, b = 140 },
    accentColor = { r = 180, g = 255, b = 210 },
    glow = false,
    glowIntensity = 20,
  },
  Snowball = {
    label = "雪球",
    meshId = "official://mesh/40246",
    skinId = "official://skin/40246_0",
    scale = 0.65,
    color = { r = 135, g = 225, b = 255 },
    accentColor = { r = 215, g = 245, b = 255 },
    glow = true,
    glowIntensity = 38,
  },
  Flashbang = {
    label = "震爆",
    meshId = "official://mesh/400833",
    skinId = "official://skin/400833_0",
    scale = 0.72,
    color = { r = 255, g = 220, b = 70 },
    accentColor = { r = 255, g = 245, b = 175 },
    glow = true,
    glowIntensity = 40,
  },
  Teleport = {
    label = "传送",
    meshId = "official://mesh/50729",
    skinId = "official://skin/50729_0",
    scale = 0.14,
    color = { r = 185, g = 100, b = 255 },
    accentColor = { r = 225, g = 175, b = 255 },
    glow = true,
    glowIntensity = 36,
  },
  Potion = {
    label = "药水",
    meshId = "official://mesh/55887",
    skinId = "official://skin/55887_0",
    scale = 0.14,
    color = { r = 90, g = 235, b = 130 },
    accentColor = { r = 180, g = 255, b = 200 },
    glow = false,
    glowIntensity = 22,
  },
}

-- 菲涅尔视觉配置（Color.New RGBA 0~255）
Config.FRESNEL_SHIELD = {
  scale = 0.6,
  r = 255,
  g = 215,
  b = 0,
  a = 255,
  intensity = 35,
}

Config.FRESNEL_LEADER = {
  scale = 0.6,
  r = 255,
  g = 60,
  b = 60,
  a = 255,
  intensity = 35,
}

Config.FRESNEL_STUN = {
  scale = 0.55,
  r = 255,
  g = 210,
  b = 50,
  a = 255,
  intensity = 30,
}

Config.FRESNEL_SLOW = {
  scale = 0.55,
  r = 90,
  g = 200,
  b = 255,
  a = 255,
  intensity = 25,
}

Config.FRESNEL_NONE = {
  scale = 0.05,
  r = 255,
  g = 255,
  b = 255,
  a = 255,
  intensity = 0,
}

-- 瞬态受击白闪菲涅尔视觉配置
Config.FRESNEL_HIT_FLASH = { scale = 1.6, r = 255, g = 255, b = 255, a = 1.0, intensity = 3.5 }

-- 榜首标记、悬赏与四大排行榜配置（R-029b, R-054）
Config.LEADER_MIN_KILLS = 1
Config.LEADER_ARROW_FADE_DIST = 25.0
Config.LEADER_BOUNTY_UPGRADE_MIN = 1
Config.LEADER_BOUNTY_UPGRADE_MAX = 6
Config.LEADERBOARD_TOP_LIMIT = 10
Config.LEADERBOARD_BROADCAST_INTERVAL = 3.0
Config.LEADERBOARD_BROADCAST_TICKS = 90
Config.BOARD_FLUSH_INTERVAL = 60.0
Config.BOARD_FLUSH_TICKS = 1800
Config.BOARD_FLUSH_BACKOFF_SECONDS = 5.0
Config.BOARD_FLUSH_BATCH_SIZE = 50
Config.BOARD_STORE_NAMES = {
  KILL = "Blade100_KillBoard_v1",
  RESPAWN = "Blade100_RespawnBoard_v1",
}
Config.PLATFORM_BOARDS = {
  contribution = { mode = "platform_default", label = "贡献榜" },
  coin = { mode = "platform_default", label = "投币榜" },
}

return Config
