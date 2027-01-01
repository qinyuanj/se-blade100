local SpatialTopology = require("common.kernel.spatial_topology")

local Config = {}

Config.TICK_RATE = 30
Config.FIXED_DT = 1 / 30
Config.MAX_STEPS_PER_FRAME = 2

Config.ARENA_HALF_EXTENT = SpatialTopology.ARENA_HALF_EXTENT
Config.SAFE_HALF_EXTENT = SpatialTopology.SAFE_HALF_EXTENT
Config.SPAWN_DEFAULT_Y = 2.0
Config.SPAWN_SAMPLE_COUNT = 10
Config.SPAWN_SAFE_MIN_DIST = 15.0

Config.SKILL_MAX_LEVEL = 20
Config.BASE_LEVEL = 0
Config.MAX_LEVEL = Config.SKILL_MAX_LEVEL
Config.BLADE_BASE_ATTACK = 10
Config.BLADE_ATTACK_PER_LEVEL = 10
Config.BASE_BLADE_DUR = Config.BLADE_BASE_ATTACK
Config.STEP_BLADE_DUR = Config.BLADE_ATTACK_PER_LEVEL

Config.BASE_BLADE_COUNT = 2
Config.MAX_BLADE_COUNT = Config.BASE_BLADE_COUNT + (Config.SKILL_MAX_LEVEL - Config.BASE_LEVEL)

Config.BASE_BLADE_SPEED_DEG = 60
Config.STEP_BLADE_SPEED_DEG = 15
Config.MAX_BLADE_SPEED_DEG = 360

Config.BASE_BLADE_LENGTH = 2.0
Config.STEP_BLADE_LENGTH = 0.5
Config.MAX_BLADE_LENGTH = 12.0

Config.BASE_WALK_SPEED = 6.0
Config.CLIMB_SPEED = 4.5
Config.STEP_WALK_SPEED_PCT = 0.10
Config.MAX_WALK_SPEED_BONUS = (Config.SKILL_MAX_LEVEL - Config.BASE_LEVEL) * Config.STEP_WALK_SPEED_PCT
Config.SLOW_SPEED_MULTIPLIER = 0.5
Config.SPEED_BOOST_DURATION = 10.0
Config.SPEED_BOOST_MULTIPLIER = 2.0
Config.MAX_EFFECTIVE_WALK_SPEED = 24.0

Config.BASE_MAX_HEALTH = 500
Config.STEP_MAX_HEALTH = 100
Config.MAX_HP_STEPS = Config.SKILL_MAX_LEVEL - Config.BASE_LEVEL
Config.MAX_HEALTH_CAP = Config.BASE_MAX_HEALTH + Config.MAX_HP_STEPS * Config.STEP_MAX_HEALTH

Config.BODY_RADIUS = 0.6
Config.MAX_HEIGHT_DIFF = 2.5

Config.GRID_SIZE = 7
Config.GRID_CELL_SIZE = 30.0
Config.CLASH_SUBSTEPS = 2
Config.CLASH_SUBSTEPS_MIN = 2
Config.CLASH_SUBSTEPS_MAX = 6
Config.CLASH_SUBSTEP_MAX_ARC = 0.65
Config.BLADE_CLASH_CONTACT_OFFSET = 0.12
Config.BLADE_CLASH_MAX_TICK_DISP = 2.0
Config.CLASH_HIT_COOLDOWN = 0.10
Config.HIT_GUARD_DURATION = 0.25
Config.MULTI_KILL_WINDOW_SECONDS = 8.0
Config.RED_NAME_KILL_STREAK_THRESHOLD = 5
Config.RED_NAME_SCALE = 1.5
Config.SHUTDOWN_EXTRA_DROP_COUNT = 3
Config.REFORGE_DURATION = 2.0
Config.LOOT_DROP_UPGRADE_MIN = 1
Config.LOOT_DROP_UPGRADE_MAX = 6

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
Config.KILL_DROP_MATERIALIZE_PER_TICK = 3
Config.MAX_NEW_EFFECTS_PER_FRAME = 8
Config.MAX_NEW_SOUNDS_PER_FRAME = 8
Config.HITSTOP_SKIP_FRAME_DT = 0.033
Config.CLOUD_MUSIC = {
  ENABLED = true,
  MUSIC_ID = "399341199",
  SEEK_SECONDS = 0,
  VOLUME_SCALE = 0.35,
  DURATION_SECONDS = 354.5,
  ENABLE_CLIENT_LOOP = false,
}
Config.OVERFLOW_FLAT_HEAL = 100

Config.SPAWN_PROTECTED_DURATION = 5.0
Config.BOT_SPAWN_PROTECTED_DURATION = 2.0
Config.TUTORIAL_PROTECTION_SECONDS = 20.0
Config.TUTORIAL_MOVE_DISTANCE = 0.15
Config.TUTORIAL_MAX_TARGET_RECOVERIES = 2
Config.TUTORIAL_ICE_DISTANCE = 4.2
Config.TUTORIAL_DROP_DISTANCE = 2.4
Config.TUTORIAL_DEFENSE_CLOSE_MARGIN = 0.8
Config.TUTORIAL_DEFENSE_DURABILITY_MARGIN = 1.5
Config.INVULNERABLE_SHIELD_DURATION = 10.0
Config.ITEM_SHIELD_DURATION = Config.INVULNERABLE_SHIELD_DURATION
Config.MAX_INVULNERABLE_DURATION = 15.0
Config.MAX_MOVE_STEPS = math.floor(Config.MAX_WALK_SPEED_BONUS / Config.STEP_WALK_SPEED_PCT + 0.5)
Config.OVERFLOW_HEAL_PCT = 0.20

Config.ICE_KIND = {
  NORMAL = "normal",
  RARE = "rare",
}
Config.ICE_BLOCK_RADIUS = 1.2
Config.ICE_RARE_BLOCK_RADIUS = 1.5
Config.ICE_BLOCK_RADIUS_BY_KIND = {
  [Config.ICE_KIND.NORMAL] = Config.ICE_BLOCK_RADIUS,
  [Config.ICE_KIND.RARE] = Config.ICE_RARE_BLOCK_RADIUS,
}
Config.ICE_BLOCK_MAX_RADIUS = math.max(Config.ICE_BLOCK_RADIUS, Config.ICE_RARE_BLOCK_RADIUS)

function Config.ice_block_radius(kind)
  return Config.ICE_BLOCK_RADIUS_BY_KIND[kind] or Config.ICE_BLOCK_RADIUS
end
Config.ICE_NORMAL_HP = 30
Config.ICE_RARE_HP = 80
Config.ICE_NORMAL_PROB = 0.80
Config.ICE_HIT_COOLDOWN = 0.20
Config.ICE_TARGET_BASE = 54
Config.ICE_TARGET_PER_PLAYER = 1.4
Config.ICE_TARGET_MIN = 64
Config.ICE_TARGET_MAX = 180
Config.ICE_REFILL_INTERVAL = 2.0
Config.ICE_REFILL_TICKS = 60
Config.ICE_REFILL_RATIO = 0.35
Config.ICE_REFILL_MIN = 2
Config.ICE_MIN_BLOCK_DIST = 4.5
Config.ICE_MIN_SPACING = 4.5
Config.ICE_MIN_PLAYER_DIST = 14.2
Config.ICE_POI_MIN_PLAYER_DIST = 14.2
Config.ICE_POI_ANCHOR_COOLDOWN_SEC = 20.0
Config.ICE_POI_ZONE_RECENT_SEC = 15.0
Config.ICE_POI_ZONE_RECENT_WEIGHT = 0.25
Config.ICE_SPAWN_MAX_ATTEMPTS = 32
Config.SPAWN_OBSTACLE_PAD = 1.8
Config.ICE_OBSTACLE_PAD = 2.0
Config.DROP_OBSTACLE_PAD = 1.0
Config.ICE_POI_L1_RARE_PROB = 0.55
Config.ICE_POI_L2_RARE_PROB = 0.85

Config.UPGRADE_TYPE = {
  BLADE_LEVEL = 1,
  BLADE_COUNT = 2,
  BLADE_SPEED = 3,
  BLADE_LENGTH = 4,
  WALK_SPEED = 5,
  MAX_HEALTH = 6,
}

Config.HELD_ITEM = {
  SNOWBALL = "Snowball",
  FLASHBANG = "Flashbang",
  TELEPORT = "Teleport",
  POTION = "Potion",
  SPEED_BOOST = "SpeedBoost",
  INVULNERABLE_SHIELD = "InvulnerableShield",
}

Config.HELD_ITEM_ORDER = {
  Config.HELD_ITEM.TELEPORT,
  Config.HELD_ITEM.SNOWBALL,
  Config.HELD_ITEM.POTION,
  Config.HELD_ITEM.FLASHBANG,
  Config.HELD_ITEM.SPEED_BOOST,
  Config.HELD_ITEM.INVULNERABLE_SHIELD,
}

Config.ICE_HELD_TARGET_SHARE = {
  Teleport = 0.19,
  Potion = 0.18,
  SpeedBoost = 0.18,
  Snowball = 0.16,
  InvulnerableShield = 0.15,
  Flashbang = 0.14,
}
Config.ICE_HELD_STOCK_RATIO = 0.28
Config.ICE_HELD_MIN_FACTOR = 0.88
Config.ICE_HELD_NOMINAL_FACTOR = 1.10
Config.ICE_IDLE_TTL_SEC = 45.0
Config.ICE_POI_IDLE_TTL_SEC = 35.0
Config.ICE_IDLE_RECYCLE_SAFE_DIST = 14.0
Config.ICE_IDLE_RECYCLE_MAX_PER_CYCLE = 6

Config.ICE_DROP_POOLS = {
  normal = {
    categoryWeights = { upgrade = 74, held = 26 },
    upgrades = {
      { kind = "upgrade", id = "blade_level", type = 1, weight = 1 },
      { kind = "upgrade", id = "blade_count", type = 2, weight = 1 },
      { kind = "upgrade", id = "blade_speed", type = 3, weight = 1 },
      { kind = "upgrade", id = "blade_length", type = 4, weight = 1 },
      { kind = "upgrade", id = "walk_speed", type = 5, weight = 1 },
      { kind = "upgrade", id = "max_health", type = 6, weight = 1 },
    },
    held = {
      { kind = "held", id = Config.HELD_ITEM.TELEPORT, weight = 6 },
      { kind = "held", id = Config.HELD_ITEM.POTION, weight = 6 },
      { kind = "held", id = Config.HELD_ITEM.SPEED_BOOST, weight = 5 },
      { kind = "held", id = Config.HELD_ITEM.SNOWBALL, weight = 4 },
      { kind = "held", id = Config.HELD_ITEM.FLASHBANG, weight = 2 },
      { kind = "held", id = Config.HELD_ITEM.INVULNERABLE_SHIELD, weight = 2 },
    },
  },
  rare = {
    categoryWeights = { upgrade = 68, held = 32 },
    upgrades = {
      { kind = "upgrade", id = "blade_level", type = 1, weight = 3 },
      { kind = "upgrade", id = "blade_count", type = 2, weight = 3 },
      { kind = "upgrade", id = "blade_length", type = 4, weight = 2 },
      { kind = "upgrade", id = "blade_speed", type = 3, weight = 2 },
    },
    held = {
      { kind = "held", id = Config.HELD_ITEM.INVULNERABLE_SHIELD, weight = 5 },
      { kind = "held", id = Config.HELD_ITEM.FLASHBANG, weight = 5 },
      { kind = "held", id = Config.HELD_ITEM.SNOWBALL, weight = 5 },
      { kind = "held", id = Config.HELD_ITEM.SPEED_BOOST, weight = 4 },
      { kind = "held", id = Config.HELD_ITEM.TELEPORT, weight = 3 },
      { kind = "held", id = Config.HELD_ITEM.POTION, weight = 3 },
    },
  },
  rare_high = {
    categoryWeights = { upgrade = 64, held = 36 },
    upgrades = {
      { kind = "upgrade", id = "blade_level", type = 1, weight = 4 },
      { kind = "upgrade", id = "blade_count", type = 2, weight = 4 },
      { kind = "upgrade", id = "blade_length", type = 4, weight = 2 },
    },
    held = {
      { kind = "held", id = Config.HELD_ITEM.INVULNERABLE_SHIELD, weight = 7 },
      { kind = "held", id = Config.HELD_ITEM.FLASHBANG, weight = 5 },
      { kind = "held", id = Config.HELD_ITEM.SNOWBALL, weight = 4 },
      { kind = "held", id = Config.HELD_ITEM.SPEED_BOOST, weight = 4 },
      { kind = "held", id = Config.HELD_ITEM.TELEPORT, weight = 3 },
      { kind = "held", id = Config.HELD_ITEM.POTION, weight = 2 },
    },
  },
}

Config.PLAYER_STATE = {
  SPAWNING = "Spawning",
  ALIVE = "Alive",
  DEAD = "Dead",
  RESPAWNING = "Respawning",
}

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
Config.MAX_PERM_STEPS = Config.SKILL_MAX_LEVEL - Config.BASE_LEVEL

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
    cap = Config.MAX_PERM_STEPS,
    label = "永久刀具等级+1",
  },
  {
    goodsId = Config.GOODS_ID.PERM_CNT,
    category = "perm_stat",
    permKey = "cnt",
    upgradeType = 2,
    cap = Config.MAX_PERM_STEPS,
    label = "永久刀数+1",
  },
  {
    goodsId = Config.GOODS_ID.PERM_SPD,
    category = "perm_stat",
    permKey = "spd",
    upgradeType = 3,
    cap = Config.MAX_PERM_STEPS,
    label = "永久转速+15°/s",
  },
  {
    goodsId = Config.GOODS_ID.PERM_LEN,
    category = "perm_stat",
    permKey = "len",
    upgradeType = 4,
    cap = Config.MAX_PERM_STEPS,
    label = "永久刀长+0.5m",
  },
  {
    goodsId = Config.GOODS_ID.PERM_MOVE,
    category = "perm_stat",
    permKey = "move",
    upgradeType = 5,
    cap = Config.MAX_PERM_STEPS,
    label = "永久移速+10%",
  },
  {
    goodsId = Config.GOODS_ID.PERM_HP,
    category = "perm_stat",
    permKey = "hp",
    upgradeType = 6,
    cap = Config.MAX_PERM_STEPS,
    label = "永久生命+100",
  },
  {
    goodsId = Config.GOODS_ID.RESPAWN_CHARM,
    category = "respawn_charm",
    cap = Config.MAX_RESPAWN_CHARMS,
    label = "减时卡(-5s)",
  },
  {
    goodsId = Config.GOODS_ID.COIN_RESPAWN,
    category = "respawn",
    respawnMode = Config.RESPAWN_MODE.COIN,
    label = "立即复活",
  },
  {
    goodsId = Config.GOODS_ID.KEEP_RESPAWN,
    category = "respawn",
    respawnMode = Config.RESPAWN_MODE.KEEP,
    label = "保级复活",
  },
}

Config.ATTRS = {
  ANCHOR_TIME = "B_AnchorTime",
  ANCHOR_THETA = "B_AnchorTheta",
  OMEGA = "B_Omega",
  COUNT = "B_Count",
  LENGTH = "B_Len",
  LEVEL = "B_Level",
  MASK = "B_Mask",
  INVULNERABLE_END = "B_InvulnerableEnd",
  PROTECTED_END = "B_ProtectedEnd",
  STUN_END = "B_StunEnd",
  SLOW_END = "B_SlowEnd",
  SPEED_BOOST_END = "B_SpeedBoostEnd",
  HELD_ITEM = "B_HeldItem",
  IS_LEADER = "B_IsLeader",
  STATE = "B_State",
  LIFE_ID = "B_LifeId",
  REFORGE_END = "B_ReforgeEnd",
  KILL_STREAK = "B_KillStreak",
  IS_RED_NAME = "B_IsRedName",
  BODY_RADIUS = "B_BodyRadius",
  DISPLAY_NAME = "B_DisplayName",
  HEALTH = "B_Health",
  MAX_HEALTH = "B_MaxHealth",
  HEALTH_RATIO = "B_HealthRatio",
  SKILL_EXPAND_END = "B_SkillExpandEnd",
  SKILL_EXPAND_CD_END = "B_SkillExpandCdEnd",
  SKILL_DEFENSE_END = "B_SkillDefenseEnd",
  SKILL_DEFENSE_CD_END = "B_SkillDefenseCdEnd",
  DUMMY_ID = "B_DummyId",
  IS_DUMMY = "B_IsDummy",
  DUMMY_PATROL = "B_DummyPatrol",
  IS_BOT = "B_IsBot",
  BOT_TIER = "B_BotTier",
  UNIT_ID = "B_UnitId",
  ICE_REWARD_KIND = "B_IceRewardKind",
  ICE_REWARD_ID = "B_IceRewardId",
  DROP_ID = "B_DropId",
  DROP_ANCHOR = "B_DropAnchor",
  DROP_KIND = "B_DropKind",
  DROP_REWARD_ID = "B_DropRewardId",
  DROP_SOURCE = "B_DropSource",
  DROP_UNLOCK_AT = "B_DropUnlockAt",
  DROP_EXPIRE_AT = "B_DropExpireAt",
  DROP_SPAWN_AT = "B_DropSpawnAt",
  DROP_ORIGIN_X = "B_DropOriginX",
  DROP_ORIGIN_Z = "B_DropOriginZ",
}

-- 禁用抓举以及引擎原生 Dead 状态：SE 引擎原生 Dead 会在 5 秒后自动 OnReborn 并重置
-- Visible=true 与满血，早于业务 8~60 秒复活等待，导致阵亡蛋仔以无刀阵幽灵态傻站原地。
Config.DISABLED_CONTROLLER_STATES = {
  "EggyLiftStart",
  "Dead",
}

Config.SNOWBALL_RADIUS = 30.0
Config.SNOWBALL_DURATION = 10.0
Config.FLASHBANG_RADIUS = 30.0
Config.FLASHBANG_DURATION = 3.0
Config.ITEM_AOE_MAX_HEIGHT_DIFF = 3.0
Config.TELEPORT_DISTANCE = 10.0
Config.TELEPORT_WALL_BACKOFF = 0.8
Config.TELEPORT_PROTECTED_DURATION = 0.2

Config.EVENTS = {
  INTENT = "Blade100_Intent",
  FX = "Blade100_FX",
  STATE = "Blade100_State",
  GM = "Blade100_GM",
}

Config.GM_DUMMY_PREFIX = "__gm_dummy_"
Config.GM_DUMMY_CONTAINER_NAME = "Blade100_SandboxDummies"
Config.GM_MAX_DUMMIES = 100
Config.GM_MAX_SPAWNED_ICE = 24
Config.GM_SPAWN_FORWARD_DIST = 5.0
Config.GM_DUMMY_SPAWN_SAFE_BUFFER = 2.5
Config.GM_DUMMY_PATROL_RADIUS = 4.0
Config.GM_DUMMY_PATROL_SPEED = 4.0

Config.BOT_USER_PREFIX = "__bot_"
Config.BOT_CONTAINER_NAME = "Blade100_Bots"
Config.AI_DEFAULT_TARGET_POPULATION = 30
Config.AI_MAX_POPULATION = 100
Config.AI_MAX_BOTS = 99

function Config.is_dummy_user_id(userId)
  return type(userId) == "string"
    and string.sub(userId, 1, #Config.GM_DUMMY_PREFIX) == Config.GM_DUMMY_PREFIX
end

function Config.is_bot_user_id(userId)
  return type(userId) == "string"
    and string.sub(userId, 1, #Config.BOT_USER_PREFIX) == Config.BOT_USER_PREFIX
end

function Config.is_virtual_user_id(userId)
  return Config.is_dummy_user_id(userId) or Config.is_bot_user_id(userId)
end

function Config.spawn_protected_duration(player)
  if type(player) == "table" and (player.isBot == true or Config.is_bot_user_id(player.userId)) then
    return Config.BOT_SPAWN_PROTECTED_DURATION
  end
  return Config.SPAWN_PROTECTED_DURATION
end

function Config.compute_charm_reduced_wait(before, add)
  local b = math.max(0.0, tonumber(before) or 0.0)
  local n = tonumber(add) or 0.0
  local minRemain = tonumber(Config.RESPAWN_CHARM_INSTANT_MIN) or 0.5
  local reduction = tonumber(Config.RESPAWN_CHARM_REDUCTION) or 5.0
  return math.max(minRemain, b - n * reduction)
end

Config.INTENT_KIND = {
  USE_HELD_ITEM = "UseHeldItem",
  USE_BLADE_SKILL = "UseBladeSkill",
  PAUSE_RESPAWN_TIMER = "PauseRespawnTimer",
  CANCEL_RESPAWN_PAUSE = "CancelRespawnPause",
  SYNC_SHOP_HOLDS = "SyncShopHolds",
  SKIP_TUTORIAL = "SkipTutorial",
  RELEARN_TUTORIAL = "RelearnTutorial",
}

-- 刀阵扩张与收刀防御标识及数值
Config.BLADE_SKILL = {
  EXPAND = "blade_expand",
  DEFENSE = "blade_defense",
}
Config.BLADE_EXPAND_BONUS_LENGTH = 3.0
Config.BLADE_EXPAND_DURATION = 2.0
Config.BLADE_EXPAND_COOLDOWN = 10.0
Config.BLADE_DEFENSE_LENGTH_RATIO = 0.6
Config.BLADE_DEFENSE_DURABILITY_LOSS_RATIO = 0.2
Config.BLADE_DEFENSE_DURATION = 2.0
Config.BLADE_DEFENSE_COOLDOWN = 15.0
Config.BLADE_SKILL_TRANSITION_SEC = 0.15

Config.BLADE_HEIGHT_OFFSET = 1.0
Config.ICE_RARE_EFFECT_ID = "official://effect/432"

Config.BLADE_TIERS = {
  { minLevel = 16, tier = 4, r = 255, g = 80, b = 80, thicknessScale = 1.50, glowIntensity = 35 },
  { minLevel = 11, tier = 3, r = 190, g = 90, b = 255, thicknessScale = 1.30, glowIntensity = 20 },
  { minLevel = 6, tier = 2, r = 70, g = 180, b = 255, thicknessScale = 1.15, glowIntensity = 10 },
  { minLevel = 0, tier = 1, r = 220, g = 235, b = 255, thicknessScale = 1.00, glowIntensity = 0 },
}

-- official://mesh/250152 实测 nativeSize=(2,2,2)、视觉与物理原点均在底面中心 (0,0,0)
Config.ICE_VISUALS = {
  normal = {
    meshId = "official://mesh/250152",
    skinId = "official://skin/250152_0",
    scale = 1.2,
    offsetY = 0.0,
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
    offsetY = 0.0,
    effectOffsetY = 1.4,
    color = { r = 255, g = 205, b = 70 },
    accentColor = { r = 195, g = 90, b = 255 },
    glow = true,
    glowIntensity = 40,
    minAlpha = 0.65,
  },
}

Config.LOOT_DROP_VISUAL = {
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

Config.LOOT_DROP_WORLD_SCALE_MUL = 2.0
Config.DROP_GROUND_PROBE_UP = 3.0
Config.DROP_GROUND_PROBE_DEPTH = 30.0
Config.DROP_GROUND_FALLBACK_Y = 0.0

Config.LOOT_DROP_VISUALS = {
  blade_level = {
    label = "攻+1",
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
    meshId = "official://mesh/400807",
    skinId = "official://skin/400807_0",
    scale = 0.52,
    color = { r = 110, g = 235, b = 120 },
    accentColor = { r = 190, g = 255, b = 195 },
    glow = false,
    glowIntensity = 18,
  },
  max_health = {
    label = "血+1",
    meshId = "official://mesh/59472",
    skinId = "official://skin/59472_0",
    scale = 0.15,
    -- 实测 official://mesh/59472 在世界缩放 0.30 下平躺（size=1.95x1.05x2.10，对称轴沿本地 X 轴，枢轴在平躺底面中心）
    -- 绕本地 Z 轴转 -90° 使其心尖朝下正立，并用 pivotOffset 抵消 0.525m 水平偏心、offsetY 抬升贴地
    offsetY = 0.98,
    rotationOffset = { x = 0.0, y = 0.0, z = -math.pi / 2 },
    pivotOffset = { x = 0.0, y = 0.525, z = 0.0 },
    color = { r = 255, g = 110, b = 165 },
    accentColor = { r = 255, g = 190, b = 215 },
    glow = false,
    glowIntensity = 18,
  },
  Snowball = {
    label = "冰雪球",
    meshId = "official://mesh/40246",
    skinId = "official://skin/40246_0",
    scale = 0.85,
    -- 实测 official://mesh/40246 枢轴在球心（世界缩放 1.70 下 relMin.y = -0.850），抬升 0.88m 消除半截穿地
    offsetY = 0.88,
    color = { r = 135, g = 225, b = 255 },
    accentColor = { r = 215, g = 245, b = 255 },
    glow = true,
    glowIntensity = 38,
  },
  Flashbang = {
    label = "震撼弹",
    meshId = "official://mesh/400833",
    skinId = "official://skin/400833_0",
    scale = 0.72,
    color = { r = 255, g = 220, b = 70 },
    accentColor = { r = 255, g = 245, b = 175 },
    glow = true,
    glowIntensity = 40,
  },
  Teleport = {
    label = "传送符",
    meshId = "official://mesh/50729",
    skinId = "official://skin/50729_0",
    scale = 0.125,
    color = { r = 185, g = 100, b = 255 },
    accentColor = { r = 225, g = 175, b = 255 },
    glow = true,
    glowIntensity = 36,
  },
  Potion = {
    label = "恢复药",
    meshId = "official://mesh/55887",
    skinId = "official://skin/55887_0",
    scale = 0.11,
    color = { r = 90, g = 235, b = 130 },
    accentColor = { r = 180, g = 255, b = 200 },
    glow = false,
    glowIntensity = 22,
  },
  SpeedBoost = {
    label = "加速符",
    -- 实测 official://mesh/59482 nativeSize=(7,2,8) 默认平躺，绕 X 转 -90° 竖立（worldScale=0.19 实高 1.52m 贴地零穿地）
    meshId = "official://mesh/59482",
    skinId = "official://skin/59482_0",
    scale = 0.095,
    offsetY = 0.78,
    rotationOffset = { x = -math.pi / 2, y = 0.0, z = 0.0 },
    pivotOffset = { x = 0.0, y = 0.19, z = 0.0 },
    color = { r = 64, g = 255, b = 176 },
    accentColor = { r = 180, g = 255, b = 225 },
    glow = true,
    glowIntensity = 38,
  },
  InvulnerableShield = {
    label = "无敌盾",
    -- 实测 official://mesh/57362 nativeSize=(0.5,2.5,2.0) 枢轴在底面正中心，worldScale=0.60 实高 1.50m
    meshId = "official://mesh/57362",
    skinId = "official://skin/57362_0",
    scale = 0.30,
    offsetY = 0.0,
    color = { r = 255, g = 215, b = 65 },
    accentColor = { r = 255, g = 245, b = 170 },
    glow = true,
    glowIntensity = 42,
  },
}

Config.FRESNEL_SHIELD = {
  scale = 0.6,
  r = 255,
  g = 215,
  b = 0,
  a = 255,
  intensity = 35,
}

Config.FRESNEL_PROTECTED = {
  scale = 0.55,
  r = 210,
  g = 245,
  b = 255,
  a = 255,
  intensity = 28,
}

Config.FRESNEL_LEADER = {
  scale = 0.6,
  r = 255,
  g = 60,
  b = 60,
  a = 255,
  intensity = 35,
}

Config.FRESNEL_RED_NAME = {
  scale = 0.45,
  r = 120,
  g = 0,
  b = 0,
  a = 255,
  intensity = 12,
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

Config.FRESNEL_SPEED_BOOST = {
  scale = 0.55,
  r = 64,
  g = 255,
  b = 176,
  a = 255,
  intensity = 30,
}

Config.FRESNEL_NONE = {
  scale = 0.05,
  r = 255,
  g = 255,
  b = 255,
  a = 255,
  intensity = 0,
}

Config.FRESNEL_HIT_FLASH = { scale = 1.6, r = 255, g = 255, b = 255, a = 1.0, intensity = 3.5 }

Config.LEADER_MIN_KILLS = 1
Config.LEADER_ARROW_FADE_DIST = 25.0
Config.LEADER_BOUNTY_UPGRADE_MIN = 1
Config.LEADER_BOUNTY_UPGRADE_MAX = 6
Config.LEADERBOARD_TOP_LIMIT = 10
Config.LEADERBOARD_BROADCAST_INTERVAL = 3.0
Config.LEADERBOARD_BROADCAST_TICKS = 90
Config.GLOBAL_ARCHIVE_FLUSH_DELAY_SECONDS = Config.FIXED_DT
Config.GLOBAL_ARCHIVE_FLUSH_MAX_WAIT_SECONDS = 1.0
Config.GLOBAL_ARCHIVE_FLUSH_MAX_PLAYERS_PER_FRAME = 4
Config.GLOBAL_ARCHIVE_FLUSH_MAX_RETRIES = 3
Config.GLOBAL_ARCHIVE_LOAD_MAX_RETRIES = 3
Config.GLOBAL_ARCHIVE_FLUSH_BACKOFF_SECONDS = 1.0
Config.GLOBAL_LEADERBOARD_REFRESH_SECONDS = 60
Config.PERM_STORE_NAME = "Blade100_Perm_v2"
Config.GLOBAL_ARCHIVE_NAMES = {
  KILL = "全服击杀数",
  RESPAWN = "全服复活数",
}
Config.EMBED_RANK_ARCHIVE_TYPE = "archive"

return Config
