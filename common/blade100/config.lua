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

-- 角色基础属性与硬上限（R-001）
Config.BASE_LEVEL = 1
Config.MAX_LEVEL = 10
Config.BASE_BLADE_DUR = 10
Config.BLADE_DUR_GROWTH = 1.4

Config.BASE_BLADE_COUNT = 3
Config.MAX_BLADE_COUNT = 8

Config.BASE_BLADE_SPEED_DEG = 90
Config.STEP_BLADE_SPEED_DEG = 30
Config.MAX_BLADE_SPEED_DEG = 270

Config.BASE_BLADE_LENGTH = 3.0
Config.STEP_BLADE_LENGTH = 1.0
Config.MAX_BLADE_LENGTH = 7.0

Config.BASE_WALK_SPEED = 6.0
Config.STEP_WALK_SPEED_PCT = 0.15
Config.MAX_WALK_SPEED_BONUS = 1.20
Config.SLOW_SPEED_MULTIPLIER = 0.5

Config.BASE_MAX_HEALTH = 100
Config.STEP_MAX_HEALTH_PCT = 0.30
Config.MAX_HEALTH_BONUS = 3.00

Config.BODY_RADIUS = 0.6
Config.MAX_HEIGHT_DIFF = 2.5

-- 无敌保护罩（Shield）
Config.SPAWN_SHIELD_DURATION = 5.0
Config.MAX_SHIELD_DURATION = 15.0

-- 玩家生命周期状态
Config.PLAYER_STATE = {
  SPAWNING = "Spawning",
  ALIVE = "Alive",
  DEAD = "Dead",
  RESPAWNING = "Respawning",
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
}

-- 出生禁用的原生动作状态（仅保留 Jumping）
Config.DISABLED_CONTROLLER_STATES = {
  "EggyLiftStart",
  "Climbing",
  "EggyRush",
  "EggyRoll",
}

-- 客户端渲染与视觉常量
Config.CLIENT_VIEW_DISTANCE = 60.0
Config.BLADE_HEIGHT_OFFSET = 1.0
Config.BLADE_BASE_RENDER_LENGTH = 1.0
Config.BLADE_RENDER_THICKNESS = 0.25
Config.BLADE_RENDER_HEIGHT = 0.12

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

Config.FRESNEL_NONE = {
  scale = 0.05,
  r = 255,
  g = 255,
  b = 255,
  a = 255,
  intensity = 0,
}

return Config
