-- 200m x 200m 三层立体 WCT 竞技场共享空间拓扑与静态障碍单一真源（Batch 0 实机锁定版）
-- 纯 Lua 零引擎依赖，供战斗遮挡、安全出生、POI 冰块刷新、技能垂直截断与 AI 立体避障共用。

local SpatialTopology = {}

local abs = math.abs
local sqrt = math.sqrt
local cos = math.cos
local sin = math.sin
local TWO_PI = math.pi * 2.0

local EPS = 1e-6
local RAY_EPS = 1e-9

local function clamp01(r)
  if r == nil or r < 0.0 then
    return 0.0
  end
  if r >= 1.0 then
    return 1.0 - 1e-12
  end
  return r
end

-- ============================================================
-- 1. 全局边界与 Batch 0 锁定标高
-- ============================================================
SpatialTopology.ARENA_HALF_EXTENT = 100.0
SpatialTopology.SAFE_HALF_EXTENT = 94.0

SpatialTopology.L0_Y = 0.0
SpatialTopology.L1_Y = 3.6
SpatialTopology.L2_Y = 7.2
SpatialTopology.SLAB_THICKNESS = 0.4
SpatialTopology.STANDARD_CLEARANCE = 3.2
SpatialTopology.CLIMB_SEGMENT_HEIGHT = 1.8
SpatialTopology.JUMP_ROLL_GAP = 4.5
SpatialTopology.TELEPORT_GAP = 8.0
SpatialTopology.TELEPORT_GAP_MIN = 7.5
SpatialTopology.TELEPORT_GAP_MAX = 8.5
SpatialTopology.NARROW_GAP_TAKEOFF_MIN_DIST = 0.12
SpatialTopology.NARROW_GAP_TAKEOFF_MAX_DIST = 0.85
SpatialTopology.WIDE_GAP_TAKEOFF_MIN_DIST = 0.40
SpatialTopology.WIDE_GAP_TAKEOFF_MAX_DIST = 1.50

SpatialTopology.FLOOR_LEVELS = {
  SpatialTopology.L0_Y,
  SpatialTopology.L1_Y,
  SpatialTopology.L2_Y,
}

-- 层间分界中点（用于将任意 Y 归类到 L0/L1/L2）
local L0_L1_MID = (SpatialTopology.L0_Y + SpatialTopology.L1_Y) * 0.5
local L1_L2_MID = (SpatialTopology.L1_Y + SpatialTopology.L2_Y) * 0.5

-- ============================================================
-- 2. 外环发育带与 18m 十字主干道安全区定义
-- ============================================================
SpatialTopology.OUTER_RING = {
  minRadius = 76.0,
  maxRadius = 94.0,
  safeHalfExtent = SpatialTopology.SAFE_HALF_EXTENT,
}

SpatialTopology.CROSS_CORRIDORS = {
  width = 18.0,
  halfWidth = 9.0,
  innerClear = 26.0,
  outerExtent = SpatialTopology.SAFE_HALF_EXTENT,
}

local OUTER_MIN_R_SQ = SpatialTopology.OUTER_RING.minRadius * SpatialTopology.OUTER_RING.minRadius
local OUTER_MAX_R_SQ = SpatialTopology.OUTER_RING.maxRadius * SpatialTopology.OUTER_RING.maxRadius
local CORRIDOR_HALF_WIDTH = SpatialTopology.CROSS_CORRIDORS.halfWidth
local CORRIDOR_INNER = SpatialTopology.CROSS_CORRIDORS.innerClear
local CORRIDOR_OUTER = SpatialTopology.CROSS_CORRIDORS.outerExtent

-- 有效一层宽坡坡脚入口单一真源（仅包含 6 处 L0 -> L1 真实宽坡入口，不含主 Quad 南北攀爬墙）
SpatialTopology.RAMP_ENTRIES = {
  { id = "main_east_ramp", x = 35.5, z = 0.0, zone = "main_quad" },
  { id = "main_west_ramp", x = -35.5, z = 0.0, zone = "main_quad" },
  { id = "ne_south_ramp", x = 54.0, z = -33.5, zone = "ne_quad" },
  { id = "nw_east_ramp", x = -30.5, z = -54.0, zone = "nw_quad" },
  { id = "se_west_ramp", x = 33.0, z = 61.5, zone = "se_quad" },
  { id = "sw_east_ramp", x = -31.0, z = 54.0, zone = "sw_quad" },
}

-- 高台有效承重支撑矩形（精确对齐场景 Arena_Physics 物理构件，含西南 5 座独立悬空浮岛与二层南北连廊）
SpatialTopology.FLOOR_SUPPORTS = {
  L1 = {
    -- 中央主区一层环廊四边与二层南北攀爬连廊
    { id = "main_l1_n", minX = -26.0, maxX = 26.0, minZ = -26.0, maxZ = -18.0, platformId = "plat_main_l1" },
    { id = "main_l1_s", minX = -26.0, maxX = 26.0, minZ = 18.0, maxZ = 26.0, platformId = "plat_main_l1" },
    { id = "main_l1_w", minX = -26.0, maxX = -18.0, minZ = -18.0, maxZ = 18.0, platformId = "plat_main_l1" },
    { id = "main_l1_e", minX = 18.0, maxX = 26.0, minZ = -18.0, maxZ = 18.0, platformId = "plat_main_l1" },
    { id = "main_l1_link_n", minX = -3.0, maxX = 3.0, minZ = -18.0, maxZ = -10.0, platformId = "plat_main_l1" },
    { id = "main_l1_link_s", minX = -3.0, maxX = 3.0, minZ = 10.0, maxZ = 18.0, platformId = "plat_main_l1" },
    -- 东北实心高台
    { id = "ne_l1", minX = 41.0, maxX = 67.0, minZ = -65.0, maxZ = -43.0, platformId = "plat_ne_l1" },
    -- 西北十字立交高台
    { id = "nw_l1_ew", minX = -68.0, maxX = -40.0, minZ = -58.0, maxZ = -50.0, platformId = "plat_nw_l1" },
    { id = "nw_l1_ns_n", minX = -58.0, maxX = -50.0, minZ = -68.0, maxZ = -58.0, platformId = "plat_nw_l1" },
    { id = "nw_l1_ns_s", minX = -58.0, maxX = -50.0, minZ = -50.0, maxZ = -40.0, platformId = "plat_nw_l1" },
    -- 东南 L 形高台
    { id = "se_l1_east", minX = 57.5, maxX = 65.5, minZ = 42.5, maxZ = 65.5, platformId = "plat_se_l1" },
    { id = "se_l1_south", minX = 42.5, maxX = 57.5, minZ = 57.5, maxZ = 65.5, platformId = "plat_se_l1" },
    -- 西南 5 座独立悬空浮岛（东岛、中心岛、北岛、西北孤岛、南侧孤岛）
    { id = "sw_island_east", minX = -46.5, maxX = -40.5, minZ = 51.0, maxZ = 57.0, platformId = "plat_sw_east" },
    { id = "sw_island_center", minX = -57.0, maxX = -51.0, minZ = 51.0, maxZ = 57.0, platformId = "plat_sw_center" },
    { id = "sw_island_north", minX = -53.0, maxX = -47.0, minZ = 40.5, maxZ = 46.5, platformId = "plat_sw_north" },
    { id = "sw_island_nw", minX = -67.0, maxX = -61.0, minZ = 41.0, maxZ = 47.0, platformId = "plat_sw_nw" },
    { id = "sw_island_south", minX = -57.0, maxX = -51.0, minZ = 65.0, maxZ = 70.0, platformId = "plat_sw_south" },
  },
  L2 = {
    -- 二层中央王座与西跳板
    { id = "main_l2_throne", minX = -7.0, maxX = 7.0, minZ = -7.0, maxZ = 7.0, platformId = "plat_l2_throne" },
    { id = "main_l2_west_pad", minX = -22.0, maxX = -15.0, minZ = -5.0, maxZ = 5.0, platformId = "plat_l2_west_pad" },
  },
}

-- 7 处宽坡双向门户（6 处 L0 <-> L1 宽坡 + 1 处 L1 <-> L2 二层东侧斜桥）
SpatialTopology.RAMP_PORTALS = {
  {
    id = "ramp_main_east",
    lowPlatformId = "plat_l0", highPlatformId = "plat_main_l1",
    minX = 26.0, maxX = 35.5, minZ = -4.0, maxZ = 4.0,
    axis = "x", lowCoord = 35.5, highCoord = 26.0,
    lowY = 0.0, highY = 3.6,
    lowAnchorX = 36.5, lowAnchorZ = 0.0,
    highAnchorX = 24.8, highAnchorZ = 0.0,
  },
  {
    id = "ramp_main_west",
    lowPlatformId = "plat_l0", highPlatformId = "plat_main_l1",
    minX = -35.5, maxX = -26.0, minZ = -4.0, maxZ = 4.0,
    axis = "x", lowCoord = -35.5, highCoord = -26.0,
    lowY = 0.0, highY = 3.6,
    lowAnchorX = -36.5, lowAnchorZ = 0.0,
    highAnchorX = -24.8, highAnchorZ = 0.0,
  },
  {
    id = "ramp_ne_south",
    lowPlatformId = "plat_l0", highPlatformId = "plat_ne_l1",
    minX = 51.0, maxX = 57.0, minZ = -43.0, maxZ = -33.5,
    axis = "z", lowCoord = -33.5, highCoord = -43.0,
    lowY = 0.0, highY = 3.6,
    lowAnchorX = 54.0, lowAnchorZ = -32.5,
    highAnchorX = 54.0, highAnchorZ = -44.2,
  },
  {
    id = "ramp_nw_east",
    lowPlatformId = "plat_l0", highPlatformId = "plat_nw_l1",
    minX = -40.0, maxX = -30.5, minZ = -58.0, maxZ = -50.0,
    axis = "x", lowCoord = -30.5, highCoord = -40.0,
    lowY = 0.0, highY = 3.6,
    lowAnchorX = -29.5, lowAnchorZ = -54.0,
    highAnchorX = -41.2, highAnchorZ = -54.0,
  },
  {
    id = "ramp_se_west",
    lowPlatformId = "plat_l0", highPlatformId = "plat_se_l1",
    minX = 33.0, maxX = 42.5, minZ = 58.5, maxZ = 64.5,
    axis = "x", lowCoord = 33.0, highCoord = 42.5,
    lowY = 0.0, highY = 3.6,
    lowAnchorX = 32.0, lowAnchorZ = 61.5,
    highAnchorX = 43.7, highAnchorZ = 61.5,
  },
  {
    id = "ramp_sw_east",
    lowPlatformId = "plat_l0", highPlatformId = "plat_sw_east",
    minX = -40.5, maxX = -31.0, minZ = 51.0, maxZ = 57.0,
    axis = "x", lowCoord = -31.0, highCoord = -40.5,
    lowY = 0.0, highY = 3.6,
    lowAnchorX = -30.0, lowAnchorZ = 54.0,
    highAnchorX = -41.7, highAnchorZ = 54.0,
  },
  {
    id = "ramp_l2_east",
    lowPlatformId = "plat_main_l1", highPlatformId = "plat_l2_throne",
    minX = 7.0, maxX = 18.0, minZ = -2.0, maxZ = 2.0,
    axis = "x", lowCoord = 18.0, highCoord = 7.0,
    lowY = 3.6, highY = 7.2,
    lowAnchorX = 19.2, lowAnchorZ = 0.0,
    highAnchorX = 5.8, highAnchorZ = 0.0,
  },
}

-- 10 组两段式攀爬墙门户（1.8m 踏台进深 3.0m + 1.8m 上壁厚 0.4m）
SpatialTopology.CLIMB_PORTALS = {
  {
    id = "climb_main_n",
    fromPlatformId = "plat_l0", toPlatformId = "plat_main_l1",
    baseY = 0.0, stepY = 1.8, topY = 3.6, stepDepth = 3.0, wall2Thickness = 0.4,
    normalX = 0.0, normalZ = 1.0,
    widthAxis = "x", minLateral = -3.0, maxLateral = 3.0,
    usableMinLateral = -3.0, usableMaxLateral = 3.0, width = 6.0,
    outerCoord = -29.0, wall2Coord = -26.0,
    entryX = 0.0, entryZ = -29.9,
    topAnchorX = 0.0, topAnchorZ = -24.5,
  },
  {
    id = "climb_main_s",
    fromPlatformId = "plat_l0", toPlatformId = "plat_main_l1",
    baseY = 0.0, stepY = 1.8, topY = 3.6, stepDepth = 3.0, wall2Thickness = 0.4,
    normalX = 0.0, normalZ = -1.0,
    widthAxis = "x", minLateral = -3.0, maxLateral = 3.0,
    usableMinLateral = -3.0, usableMaxLateral = 3.0, width = 6.0,
    outerCoord = 29.0, wall2Coord = 26.0,
    entryX = 0.0, entryZ = 29.9,
    topAnchorX = 0.0, topAnchorZ = 24.5,
  },
  {
    id = "climb_l2_n",
    fromPlatformId = "plat_main_l1", toPlatformId = "plat_l2_throne",
    baseY = 3.6, stepY = 5.4, topY = 7.2, stepDepth = 3.0, wall2Thickness = 0.4,
    normalX = 0.0, normalZ = 1.0,
    widthAxis = "x", minLateral = -3.0, maxLateral = 3.0,
    usableMinLateral = -3.0, usableMaxLateral = 3.0, width = 6.0,
    outerCoord = -10.0, wall2Coord = -7.0,
    entryX = 0.0, entryZ = -10.9,
    topAnchorX = 0.0, topAnchorZ = -5.5,
  },
  {
    id = "climb_l2_s",
    fromPlatformId = "plat_main_l1", toPlatformId = "plat_l2_throne",
    baseY = 3.6, stepY = 5.4, topY = 7.2, stepDepth = 3.0, wall2Thickness = 0.4,
    normalX = 0.0, normalZ = -1.0,
    widthAxis = "x", minLateral = -3.0, maxLateral = 3.0,
    usableMinLateral = -3.0, usableMaxLateral = 3.0, width = 6.0,
    outerCoord = 10.0, wall2Coord = 7.0,
    entryX = 0.0, entryZ = 10.9,
    topAnchorX = 0.0, topAnchorZ = 5.5,
  },
  {
    id = "climb_l2_west",
    fromPlatformId = "plat_main_l1", toPlatformId = "plat_l2_west_pad",
    baseY = 3.6, stepY = 5.4, topY = 7.2, stepDepth = 3.0, wall2Thickness = 0.4,
    normalX = 0.0, normalZ = 1.0,
    widthAxis = "x", minLateral = -21.0, maxLateral = -16.0,
    usableMinLateral = -21.0, usableMaxLateral = -18.0, width = 5.0,
    outerCoord = -8.0, wall2Coord = -5.0,
    entryX = -19.5, entryZ = -8.9,
    topAnchorX = -19.0, topAnchorZ = -3.2,
  },
  {
    id = "climb_ne_west",
    fromPlatformId = "plat_l0", toPlatformId = "plat_ne_l1",
    baseY = 0.0, stepY = 1.8, topY = 3.6, stepDepth = 3.0, wall2Thickness = 0.4,
    normalX = 1.0, normalZ = 0.0,
    widthAxis = "z", minLateral = -57.0, maxLateral = -51.0,
    usableMinLateral = -57.0, usableMaxLateral = -51.0, width = 6.0,
    outerCoord = 38.0, wall2Coord = 41.0,
    entryX = 37.1, entryZ = -54.0,
    topAnchorX = 42.5, topAnchorZ = -54.0,
  },
  {
    id = "climb_ne_east",
    fromPlatformId = "plat_l0", toPlatformId = "plat_ne_l1",
    baseY = 0.0, stepY = 1.8, topY = 3.6, stepDepth = 3.0, wall2Thickness = 0.4,
    normalX = -1.0, normalZ = 0.0,
    widthAxis = "z", minLateral = -57.0, maxLateral = -51.0,
    usableMinLateral = -57.0, usableMaxLateral = -51.0, width = 6.0,
    outerCoord = 70.0, wall2Coord = 67.0,
    entryX = 70.9, entryZ = -54.0,
    topAnchorX = 65.5, topAnchorZ = -54.0,
  },
  {
    id = "climb_nw_north",
    fromPlatformId = "plat_l0", toPlatformId = "plat_nw_l1",
    baseY = 0.0, stepY = 1.8, topY = 3.6, stepDepth = 3.0, wall2Thickness = 0.4,
    normalX = 0.0, normalZ = 1.0,
    widthAxis = "x", minLateral = -57.0, maxLateral = -51.0,
    usableMinLateral = -57.0, usableMaxLateral = -51.0, width = 6.0,
    outerCoord = -71.0, wall2Coord = -68.0,
    entryX = -54.0, entryZ = -71.9,
    topAnchorX = -54.0, topAnchorZ = -66.5,
  },
  {
    id = "climb_se_north",
    fromPlatformId = "plat_l0", toPlatformId = "plat_se_l1",
    baseY = 0.0, stepY = 1.8, topY = 3.6, stepDepth = 3.0, wall2Thickness = 0.4,
    normalX = 0.0, normalZ = 1.0,
    widthAxis = "x", minLateral = 58.5, maxLateral = 64.5,
    usableMinLateral = 58.5, usableMaxLateral = 64.5, width = 6.0,
    outerCoord = 39.5, wall2Coord = 42.5,
    entryX = 61.5, entryZ = 38.6,
    topAnchorX = 61.5, topAnchorZ = 44.0,
  },
  {
    id = "climb_sw_north",
    fromPlatformId = "plat_l0", toPlatformId = "plat_sw_north",
    baseY = 0.0, stepY = 1.8, topY = 3.6, stepDepth = 3.0, wall2Thickness = 0.4,
    normalX = 0.0, normalZ = 1.0,
    widthAxis = "x", minLateral = -53.0, maxLateral = -47.0,
    usableMinLateral = -53.0, usableMaxLateral = -47.0, width = 6.0,
    outerCoord = 37.5, wall2Coord = 40.5,
    entryX = -50.0, entryZ = 36.6,
    topAnchorX = -50.0, topAnchorZ = 42.0,
  },
}

local RAMP_PORTALS = SpatialTopology.RAMP_PORTALS
local RAMP_PORTAL_COUNT = #RAMP_PORTALS
for i = 1, RAMP_PORTAL_COUNT do
  local ramp = RAMP_PORTALS[i]
  local dx = ramp.highAnchorX - ramp.lowAnchorX
  local dz = ramp.highAnchorZ - ramp.lowAnchorZ
  ramp.spanDist = sqrt(dx * dx + dz * dz)
end

local CLIMB_PORTALS = SpatialTopology.CLIMB_PORTALS
local CLIMB_PORTAL_COUNT = #CLIMB_PORTALS
SpatialTopology.CLIMB_PORTAL_COUNT = CLIMB_PORTAL_COUNT
for i = 1, CLIMB_PORTAL_COUNT do
  local climb = CLIMB_PORTALS[i]
  climb.slotIndex = i
  local centerLat = (climb.usableMinLateral + climb.usableMaxLateral) * 0.5
  if climb.widthAxis == "x" then
    climb.baseCenterX = centerLat
    climb.baseCenterZ = climb.outerCoord
  else
    climb.baseCenterX = climb.outerCoord
    climb.baseCenterZ = centerLat
  end
end

-- 16 处无护栏单向跳落口门户（中央主区四边 8 处 + 四卫星区各 2 处，L1 -> L0 单向，经 L0 碰撞盒与 0.9m 红名净空校验）
SpatialTopology.DROP_PORTALS = {
  {
    id = "drop_c_n1",
    fromPlatformId = "plat_main_l1", toPlatformId = "plat_l0",
    normalX = 0.0, normalZ = -1.0,
    widthAxis = "x", edgeCoord = -26.0, minLateral = -18.0, maxLateral = -10.0,
    entryX = -14.0, entryY = 3.6, entryZ = -24.8,
    landingX = -14.0, landingY = 0.0, landingZ = -28.0,
  },
  {
    id = "drop_c_n2",
    fromPlatformId = "plat_main_l1", toPlatformId = "plat_l0",
    normalX = 0.0, normalZ = -1.0,
    widthAxis = "x", edgeCoord = -26.0, minLateral = 10.0, maxLateral = 18.0,
    entryX = 14.0, entryY = 3.6, entryZ = -24.8,
    landingX = 14.0, landingY = 0.0, landingZ = -28.0,
  },
  {
    id = "drop_c_s1",
    fromPlatformId = "plat_main_l1", toPlatformId = "plat_l0",
    normalX = 0.0, normalZ = 1.0,
    widthAxis = "x", edgeCoord = 26.0, minLateral = -18.0, maxLateral = -10.0,
    entryX = -14.0, entryY = 3.6, entryZ = 24.8,
    landingX = -14.0, landingY = 0.0, landingZ = 28.0,
  },
  {
    id = "drop_c_s2",
    fromPlatformId = "plat_main_l1", toPlatformId = "plat_l0",
    normalX = 0.0, normalZ = 1.0,
    widthAxis = "x", edgeCoord = 26.0, minLateral = 10.0, maxLateral = 18.0,
    entryX = 14.0, entryY = 3.6, entryZ = 24.8,
    landingX = 14.0, landingY = 0.0, landingZ = 28.0,
  },
  {
    id = "drop_c_w1",
    fromPlatformId = "plat_main_l1", toPlatformId = "plat_l0",
    normalX = -1.0, normalZ = 0.0,
    widthAxis = "z", edgeCoord = -26.0, minLateral = -18.0, maxLateral = -10.0,
    entryX = -24.8, entryY = 3.6, entryZ = -14.0,
    landingX = -28.0, landingY = 0.0, landingZ = -14.0,
  },
  {
    id = "drop_c_w2",
    fromPlatformId = "plat_main_l1", toPlatformId = "plat_l0",
    normalX = -1.0, normalZ = 0.0,
    widthAxis = "z", edgeCoord = -26.0, minLateral = 10.0, maxLateral = 18.0,
    entryX = -24.8, entryY = 3.6, entryZ = 14.0,
    landingX = -28.0, landingY = 0.0, landingZ = 14.0,
  },
  {
    id = "drop_c_e1",
    fromPlatformId = "plat_main_l1", toPlatformId = "plat_l0",
    normalX = 1.0, normalZ = 0.0,
    widthAxis = "z", edgeCoord = 26.0, minLateral = -18.0, maxLateral = -10.0,
    entryX = 24.8, entryY = 3.6, entryZ = -14.0,
    landingX = 28.0, landingY = 0.0, landingZ = -14.0,
  },
  {
    id = "drop_c_e2",
    fromPlatformId = "plat_main_l1", toPlatformId = "plat_l0",
    normalX = 1.0, normalZ = 0.0,
    widthAxis = "z", edgeCoord = 26.0, minLateral = 10.0, maxLateral = 18.0,
    entryX = 24.8, entryY = 3.6, entryZ = 14.0,
    landingX = 28.0, landingY = 0.0, landingZ = 14.0,
  },
  {
    id = "drop_ne_n",
    fromPlatformId = "plat_ne_l1", toPlatformId = "plat_l0",
    normalX = 0.0, normalZ = -1.0,
    widthAxis = "x", edgeCoord = -65.0, minLateral = 50.0, maxLateral = 58.0,
    entryX = 54.0, entryY = 3.6, entryZ = -63.8,
    landingX = 54.0, landingY = 0.0, landingZ = -67.0,
  },
  {
    id = "drop_ne_s",
    fromPlatformId = "plat_ne_l1", toPlatformId = "plat_l0",
    normalX = 0.0, normalZ = 1.0,
    widthAxis = "x", edgeCoord = -43.0, minLateral = 43.5, maxLateral = 51.0,
    entryX = 46.0, entryY = 3.6, entryZ = -44.2,
    landingX = 46.0, landingY = 0.0, landingZ = -41.0,
  },
  {
    id = "drop_nw_s",
    fromPlatformId = "plat_nw_l1", toPlatformId = "plat_l0",
    normalX = 0.0, normalZ = 1.0,
    widthAxis = "x", edgeCoord = -40.0, minLateral = -58.0, maxLateral = -50.0,
    entryX = -54.0, entryY = 3.6, entryZ = -41.2,
    landingX = -54.0, landingY = 0.0, landingZ = -38.0,
  },
  {
    id = "drop_nw_w",
    fromPlatformId = "plat_nw_l1", toPlatformId = "plat_l0",
    normalX = -1.0, normalZ = 0.0,
    widthAxis = "z", edgeCoord = -68.0, minLateral = -58.0, maxLateral = -50.0,
    entryX = -66.8, entryY = 3.6, entryZ = -54.0,
    landingX = -70.0, landingY = 0.0, landingZ = -54.0,
  },
  {
    id = "drop_se_s",
    fromPlatformId = "plat_se_l1", toPlatformId = "plat_l0",
    normalX = 0.0, normalZ = 1.0,
    widthAxis = "x", edgeCoord = 65.5, minLateral = 47.0, maxLateral = 53.0,
    entryX = 50.0, entryY = 3.6, entryZ = 64.3,
    landingX = 50.0, landingY = 0.0, landingZ = 67.5,
  },
  {
    id = "drop_se_w",
    fromPlatformId = "plat_se_l1", toPlatformId = "plat_l0",
    normalX = -1.0, normalZ = 0.0,
    widthAxis = "z", edgeCoord = 57.5, minLateral = 49.5, maxLateral = 57.5,
    entryX = 58.7, entryY = 3.6, entryZ = 53.5,
    landingX = 55.0, landingY = 0.0, landingZ = 53.5,
  },
  {
    id = "drop_sw_s",
    fromPlatformId = "plat_sw_south", toPlatformId = "plat_l0",
    normalX = 0.0, normalZ = 1.0,
    widthAxis = "x", edgeCoord = 70.0, minLateral = -57.0, maxLateral = -51.0,
    entryX = -54.0, entryY = 3.6, entryZ = 68.8,
    landingX = -54.0, landingY = 0.0, landingZ = 72.0,
  },
  {
    id = "drop_sw_w",
    fromPlatformId = "plat_sw_nw", toPlatformId = "plat_l0",
    normalX = -1.0, normalZ = 0.0,
    widthAxis = "z", edgeCoord = -67.0, minLateral = 41.0, maxLateral = 47.0,
    entryX = -65.8, entryY = 3.6, entryZ = 44.0,
    landingX = -69.0, landingY = 0.0, landingZ = 44.0,
  },
}

local DROP_PORTALS = SpatialTopology.DROP_PORTALS
local DROP_PORTAL_COUNT = #DROP_PORTALS
SpatialTopology.DROP_PORTAL_COUNT = DROP_PORTAL_COUNT
for i = 1, DROP_PORTAL_COUNT do
  DROP_PORTALS[i].slotIndex = i
end

-- 二层西跳板无传送符保底下撤口（西缘 X=-22.0 正下方为 L1_Deck_West [-26,-18]x[-18,18]，不计入 16 处 L1->L0 标准跳落口）
local L2_WEST_PAD_EXIT_DROP = {
  id = "drop_l2_west_to_l1",
  fromPlatformId = "plat_l2_west_pad", toPlatformId = "plat_main_l1",
  normalX = -1.0, normalZ = 0.0,
  widthAxis = "z", edgeCoord = -22.0, minLateral = -3.0, maxLateral = 3.0,
  entryX = -21.0, entryY = 7.2, entryZ = 0.0,
  landingX = -23.5, landingY = 3.6, landingZ = 0.0,
}

-- 10 处窄/宽断隙有向飞跃门户（2 组双向 4.5m 跳滚窄断隙 + 3 组双向 8.0m 定向传送符宽断隙）
SpatialTopology.GAP_PORTALS = {
  -- 1) 西南东岛 <-> 西南中心岛（4.5m 窄断隙，重叠走廊 Z ∈ [51.0, 57.0]，中轴 Z = 54.0）
  {
    id = "gap_sw_e_to_c",
    gapKind = "gap_narrow", gapSpan = 4.5,
    fromPlatformId = "plat_sw_east", toPlatformId = "plat_sw_center", y = 3.6,
    normalX = -1.0, normalZ = 0.0,
    widthAxis = "z", edgeCoord = -46.5, targetEdgeCoord = -51.0,
    minLateral = 51.0, maxLateral = 57.0,
    usableMinLateral = 52.0, usableMaxLateral = 56.0,
    entryX = -45.6, entryY = 3.6, entryZ = 54.0,
    landingX = -52.5, landingY = 3.6, landingZ = 54.0,
  },
  {
    id = "gap_sw_c_to_e",
    gapKind = "gap_narrow", gapSpan = 4.5,
    fromPlatformId = "plat_sw_center", toPlatformId = "plat_sw_east", y = 3.6,
    normalX = 1.0, normalZ = 0.0,
    widthAxis = "z", edgeCoord = -51.0, targetEdgeCoord = -46.5,
    minLateral = 51.0, maxLateral = 57.0,
    usableMinLateral = 52.0, usableMaxLateral = 56.0,
    entryX = -51.9, entryY = 3.6, entryZ = 54.0,
    landingX = -45.0, landingY = 3.6, landingZ = 54.0,
  },
  -- 2) 西南北岛 <-> 西南中心岛（4.5m 窄断隙，重叠对齐走廊 X ∈ [-53.0, -51.0]，中轴 X = -52.0）
  {
    id = "gap_sw_n_to_c",
    gapKind = "gap_narrow", gapSpan = 4.5,
    fromPlatformId = "plat_sw_north", toPlatformId = "plat_sw_center", y = 3.6,
    normalX = 0.0, normalZ = 1.0,
    widthAxis = "x", edgeCoord = 46.5, targetEdgeCoord = 51.0,
    minLateral = -53.0, maxLateral = -51.0,
    usableMinLateral = -52.1, usableMaxLateral = -51.9,
    entryX = -52.0, entryY = 3.6, entryZ = 45.6,
    landingX = -52.0, landingY = 3.6, landingZ = 52.5,
  },
  {
    id = "gap_sw_c_to_n",
    gapKind = "gap_narrow", gapSpan = 4.5,
    fromPlatformId = "plat_sw_center", toPlatformId = "plat_sw_north", y = 3.6,
    normalX = 0.0, normalZ = -1.0,
    widthAxis = "x", edgeCoord = 51.0, targetEdgeCoord = 46.5,
    minLateral = -53.0, maxLateral = -51.0,
    usableMinLateral = -52.1, usableMaxLateral = -51.9,
    entryX = -52.0, entryY = 3.6, entryZ = 51.9,
    landingX = -52.0, landingY = 3.6, landingZ = 45.0,
  },
  -- 3) 二层西跳板 <-> 二层中央王座（8.0m 宽断隙，重叠走廊 Z ∈ [-5.0, 5.0]，中轴 Z = 0.0）
  {
    id = "gap_l2_pad_to_throne",
    gapKind = "gap_wide", gapSpan = 8.0,
    fromPlatformId = "plat_l2_west_pad", toPlatformId = "plat_l2_throne", y = 7.2,
    normalX = 1.0, normalZ = 0.0,
    widthAxis = "z", edgeCoord = -15.0, targetEdgeCoord = -7.0,
    minLateral = -5.0, maxLateral = 5.0,
    usableMinLateral = -4.0, usableMaxLateral = 4.0,
    entryX = -15.9, entryY = 7.2, entryZ = 0.0,
    landingX = -5.5, landingY = 7.2, landingZ = 0.0,
  },
  {
    id = "gap_l2_throne_to_pad",
    gapKind = "gap_wide", gapSpan = 8.0,
    fromPlatformId = "plat_l2_throne", toPlatformId = "plat_l2_west_pad", y = 7.2,
    normalX = -1.0, normalZ = 0.0,
    widthAxis = "z", edgeCoord = -7.0, targetEdgeCoord = -15.0,
    minLateral = -5.0, maxLateral = 5.0,
    usableMinLateral = -4.0, usableMaxLateral = 4.0,
    entryX = -6.1, entryY = 7.2, entryZ = 0.0,
    landingX = -16.5, landingY = 7.2, landingZ = 0.0,
  },
  -- 4) 西南北岛 <-> 西南西北孤岛（8.0m 宽断隙，重叠走廊 Z ∈ [41.0, 46.5]，安全中轴 Z = 43.75）
  {
    id = "gap_sw_n_to_nw",
    gapKind = "gap_wide", gapSpan = 8.0,
    fromPlatformId = "plat_sw_north", toPlatformId = "plat_sw_nw", y = 3.6,
    normalX = -1.0, normalZ = 0.0,
    widthAxis = "z", edgeCoord = -53.0, targetEdgeCoord = -61.0,
    minLateral = 41.0, maxLateral = 46.5,
    usableMinLateral = 41.9, usableMaxLateral = 45.6,
    entryX = -52.1, entryY = 3.6, entryZ = 43.75,
    landingX = -62.5, landingY = 3.6, landingZ = 43.75,
  },
  {
    id = "gap_sw_nw_to_n",
    gapKind = "gap_wide", gapSpan = 8.0,
    fromPlatformId = "plat_sw_nw", toPlatformId = "plat_sw_north", y = 3.6,
    normalX = 1.0, normalZ = 0.0,
    widthAxis = "z", edgeCoord = -61.0, targetEdgeCoord = -53.0,
    minLateral = 41.0, maxLateral = 46.5,
    usableMinLateral = 41.9, usableMaxLateral = 45.6,
    entryX = -61.9, entryY = 3.6, entryZ = 43.75,
    landingX = -51.5, landingY = 3.6, landingZ = 43.75,
  },
  -- 5) 西南中心岛 <-> 西南南侧孤岛（8.0m 宽断隙，重叠走廊 X ∈ [-57.0, -51.0]，安全中轴 X = -54.0）
  {
    id = "gap_sw_c_to_s",
    gapKind = "gap_wide", gapSpan = 8.0,
    fromPlatformId = "plat_sw_center", toPlatformId = "plat_sw_south", y = 3.6,
    normalX = 0.0, normalZ = 1.0,
    widthAxis = "x", edgeCoord = 57.0, targetEdgeCoord = 65.0,
    minLateral = -57.0, maxLateral = -51.0,
    usableMinLateral = -56.0, usableMaxLateral = -52.0,
    entryX = -54.0, entryY = 3.6, entryZ = 56.1,
    landingX = -54.0, landingY = 3.6, landingZ = 66.5,
  },
  {
    id = "gap_sw_s_to_c",
    gapKind = "gap_wide", gapSpan = 8.0,
    fromPlatformId = "plat_sw_south", toPlatformId = "plat_sw_center", y = 3.6,
    normalX = 0.0, normalZ = -1.0,
    widthAxis = "x", edgeCoord = 65.0, targetEdgeCoord = 57.0,
    minLateral = -57.0, maxLateral = -51.0,
    usableMinLateral = -56.0, usableMaxLateral = -52.0,
    entryX = -54.0, entryY = 3.6, entryZ = 65.9,
    landingX = -54.0, landingY = 3.6, landingZ = 55.5,
  },
}

local GAP_PORTALS = SpatialTopology.GAP_PORTALS
local GAP_PORTAL_COUNT = #GAP_PORTALS
SpatialTopology.GAP_PORTAL_COUNT = GAP_PORTAL_COUNT
for i = 1, GAP_PORTAL_COUNT do
  GAP_PORTALS[i].slotIndex = i
end

-- 全图 19 段 0.8m 物理护栏（中央主区外缘 16 段 + NE 北缘 2 段 + SE 东缘 1 段）
SpatialTopology.GUARDRAIL_SEGMENTS = {
  -- 中央主区北缘 Z = -26.0
  { layer = 1, axis = "x", coord = -26.0, min = -26.0, max = -18.0, inNx = 0.0, inNz = 1.0 },
  { layer = 1, axis = "x", coord = -26.0, min = -10.0, max = -3.0, inNx = 0.0, inNz = 1.0 },
  { layer = 1, axis = "x", coord = -26.0, min = 3.0, max = 10.0, inNx = 0.0, inNz = 1.0 },
  { layer = 1, axis = "x", coord = -26.0, min = 18.0, max = 26.0, inNx = 0.0, inNz = 1.0 },
  -- 中央主区南缘 Z = 26.0
  { layer = 1, axis = "x", coord = 26.0, min = -26.0, max = -18.0, inNx = 0.0, inNz = -1.0 },
  { layer = 1, axis = "x", coord = 26.0, min = -10.0, max = -3.0, inNx = 0.0, inNz = -1.0 },
  { layer = 1, axis = "x", coord = 26.0, min = 3.0, max = 10.0, inNx = 0.0, inNz = -1.0 },
  { layer = 1, axis = "x", coord = 26.0, min = 18.0, max = 26.0, inNx = 0.0, inNz = -1.0 },
  -- 中央主区西缘 X = -26.0
  { layer = 1, axis = "z", coord = -26.0, min = -26.0, max = -18.0, inNx = 1.0, inNz = 0.0 },
  { layer = 1, axis = "z", coord = -26.0, min = -10.0, max = -4.0, inNx = 1.0, inNz = 0.0 },
  { layer = 1, axis = "z", coord = -26.0, min = 4.0, max = 10.0, inNx = 1.0, inNz = 0.0 },
  { layer = 1, axis = "z", coord = -26.0, min = 18.0, max = 26.0, inNx = 1.0, inNz = 0.0 },
  -- 中央主区东缘 X = 26.0
  { layer = 1, axis = "z", coord = 26.0, min = -26.0, max = -18.0, inNx = -1.0, inNz = 0.0 },
  { layer = 1, axis = "z", coord = 26.0, min = -10.0, max = -4.0, inNx = -1.0, inNz = 0.0 },
  { layer = 1, axis = "z", coord = 26.0, min = 4.0, max = 10.0, inNx = -1.0, inNz = 0.0 },
  { layer = 1, axis = "z", coord = 26.0, min = 18.0, max = 26.0, inNx = -1.0, inNz = 0.0 },
  -- NE 北缘 Z = -65.0
  { layer = 1, axis = "x", coord = -65.0, min = 41.0, max = 50.0, inNx = 0.0, inNz = 1.0 },
  { layer = 1, axis = "x", coord = -65.0, min = 58.0, max = 67.0, inNx = 0.0, inNz = 1.0 },
  -- SE 东缘 X = 65.5
  { layer = 1, axis = "z", coord = 65.5, min = 45.0, max = 57.0, inNx = -1.0, inNz = 0.0 },
}

local function subtract_interval(intervals, cutMin, cutMax)
  local cMin = cutMin - 1e-4
  local cMax = cutMax + 1e-4
  if cMax <= cMin then
    return intervals
  end
  local nextList = {}
  for i = 1, #intervals do
    local seg = intervals[i]
    local a, b = seg[1], seg[2]
    if cMax <= a or cMin >= b then
      nextList[#nextList + 1] = seg
    else
      if cMin > a + 1e-3 then
        nextList[#nextList + 1] = { a, cMin }
      end
      if cMax < b - 1e-3 then
        nextList[#nextList + 1] = { cMax, b }
      end
    end
  end
  return nextList
end

-- 离线预编译按 platformId 分组的高台无护栏外缘轴对齐线段表（供热路径零分配查询）
local UNGUARDED_EDGES_BY_PLATFORM = {}
do
  local rails = SpatialTopology.GUARDRAIL_SEGMENTS
  local function build_layer_unguarded_edges(rects, layerIdx, floorY)
    for i = 1, #rects do
      local r = rects[i]
      local rawEdges = {
        { axis = "x", coord = r.minZ, min = r.minX, max = r.maxX, inNx = 0.0, inNz = 1.0 },
        { axis = "x", coord = r.maxZ, min = r.minX, max = r.maxX, inNx = 0.0, inNz = -1.0 },
        { axis = "z", coord = r.minX, min = r.minZ, max = r.maxZ, inNx = 1.0, inNz = 0.0 },
        { axis = "z", coord = r.maxX, min = r.minZ, max = r.maxZ, inNx = -1.0, inNz = 0.0 },
      }
      for e = 1, 4 do
        local ed = rawEdges[e]
        local spans = { { ed.min, ed.max } }

        -- 1. 扣除同层紧邻承重矩形的内部无缝拼接边
        for j = 1, #rects do
          if j ~= i then
            local r2 = rects[j]
            if ed.axis == "x" then
              local probeZ = ed.coord - ed.inNz * 0.05
              if probeZ >= (r2.minZ - 1e-4) and probeZ <= (r2.maxZ + 1e-4) then
                spans = subtract_interval(spans, r2.minX, r2.maxX)
              end
            else
              local probeX = ed.coord - ed.inNx * 0.05
              if probeX >= (r2.minX - 1e-4) and probeX <= (r2.maxX + 1e-4) then
                spans = subtract_interval(spans, r2.minZ, r2.maxZ)
              end
            end
          end
        end

        -- 2. 扣除 19 段 0.8m 物理护栏保护段
        for g = 1, #rails do
          local rl = rails[g]
          if rl.layer == layerIdx and rl.axis == ed.axis
            and abs(rl.coord - ed.coord) < 0.05
            and rl.inNx == ed.inNx and rl.inNz == ed.inNz
          then
            spans = subtract_interval(spans, rl.min, rl.max)
          end
        end

        -- 3. 扣除 7 处宽坡平齐交接口（含 L2 斜桥高端与 L1 天井斜桥低端）
        for rp = 1, RAMP_PORTAL_COUNT do
          local ramp = RAMP_PORTALS[rp]
          local rampAxis = (ramp.axis == "x") and "z" or "x"
          if rampAxis == ed.axis then
            local rMin = (ed.axis == "x") and ramp.minX or ramp.minZ
            local rMax = (ed.axis == "x") and ramp.maxX or ramp.maxZ
            if abs(ramp.highY - floorY) < 0.1 and abs(ramp.highCoord - ed.coord) < 0.05 then
              spans = subtract_interval(spans, rMin, rMax)
            elseif abs(ramp.lowY - floorY) < 0.1 and abs(ramp.lowCoord - ed.coord) < 0.05 then
              spans = subtract_interval(spans, rMin, rMax)
            end
          end
        end

        if #spans > 0 then
          local list = UNGUARDED_EDGES_BY_PLATFORM[r.platformId]
          if not list then
            list = {}
            UNGUARDED_EDGES_BY_PLATFORM[r.platformId] = list
          end
          for s = 1, #spans do
            local sp = spans[s]
            local sMin, sMax = sp[1], sp[2]
            -- 判断线段两端点之外侧延伸处是否仍为悬空虚空（如十字桥内凹角、天井凹角），抑或紧邻宽坡交接口
            local function is_void_corner_endpoint(latProbe)
              local pxOut, pzOut
              if ed.axis == "x" then
                pxOut = latProbe
                pzOut = ed.coord - ed.inNz * 0.15
              else
                pxOut = ed.coord - ed.inNx * 0.15
                pzOut = latProbe
              end
              for rp = 1, RAMP_PORTAL_COUNT do
                local ramp = RAMP_PORTALS[rp]
                if pxOut >= (ramp.minX - 0.1) and pxOut <= (ramp.maxX + 0.1)
                  and pzOut >= (ramp.minZ - 0.1) and pzOut <= (ramp.maxZ + 0.1)
                  and (abs(ramp.highY - floorY) < 0.2 or abs(ramp.lowY - floorY) < 0.2)
                then
                  return false
                end
              end
              for g = 1, #rails do
                local rl = rails[g]
                if rl.layer == layerIdx and rl.axis == ed.axis
                  and abs(rl.coord - ed.coord) < 0.08
                  and latProbe >= (rl.min - 0.05) and latProbe <= (rl.max + 0.05)
                then
                  return false
                end
              end
              return true
            end

            list[#list + 1] = {
              axis = ed.axis,
              coord = ed.coord,
              min = sMin,
              max = sMax,
              inNx = ed.inNx,
              inNz = ed.inNz,
              openMin = is_void_corner_endpoint(sMin - 0.12),
              openMax = is_void_corner_endpoint(sMax + 0.12),
            }
          end
        end
      end
    end
  end

  build_layer_unguarded_edges(SpatialTopology.FLOOR_SUPPORTS.L1, 1, SpatialTopology.L1_Y)
  build_layer_unguarded_edges(SpatialTopology.FLOOR_SUPPORTS.L2, 2, SpatialTopology.L2_Y)
end

-- ============================================================
-- 3. 静态实体障碍 3D AABB 列表（11 座：1 主核心 + 4 卫星区实体墙基/粗柱）
-- ============================================================
SpatialTopology.OBSTACLES = {
  -- 中央主 Quad (52m x 52m) L0 实体核心 (12m x 12m x 3.6m)
  {
    id = "central_core",
    zone = "main_quad",
    minX = -6.0, maxX = 6.0,
    minY = 0.0, maxY = 3.6,
    minZ = -6.0, maxZ = 6.0,
    occludesCombat = true,
  },

  -- NE 攀爬阶壁区 实体核心墙基 (10m x 10m x 3.6m)
  {
    id = "ne_core",
    zone = "ne_quad",
    minX = 49.0, maxX = 59.0,
    minY = 0.0, maxY = 3.6,
    minZ = -59.0, maxZ = -49.0,
    occludesCombat = true,
  },

  -- NW 双层立交区 四角桥墩 (4m x 4m x 3.6m)
  {
    id = "nw_pier_1",
    zone = "nw_quad",
    minX = -64.0, maxX = -60.0,
    minY = 0.0, maxY = 3.6,
    minZ = -64.0, maxZ = -60.0,
    occludesCombat = true,
  },
  {
    id = "nw_pier_2",
    zone = "nw_quad",
    minX = -48.0, maxX = -44.0,
    minY = 0.0, maxY = 3.6,
    minZ = -64.0, maxZ = -60.0,
    occludesCombat = true,
  },
  {
    id = "nw_pier_3",
    zone = "nw_quad",
    minX = -64.0, maxX = -60.0,
    minY = 0.0, maxY = 3.6,
    minZ = -48.0, maxZ = -44.0,
    occludesCombat = true,
  },
  {
    id = "nw_pier_4",
    zone = "nw_quad",
    minX = -48.0, maxX = -44.0,
    minY = 0.0, maxY = 3.6,
    minZ = -48.0, maxZ = -44.0,
    occludesCombat = true,
  },

  -- SE 多柱迷阵区 四根 5.5m x 5.5m 实体粗柱
  {
    id = "se_pillar_nw",
    zone = "se_quad",
    minX = 43.75, maxX = 49.25,
    minY = 0.0, maxY = 3.6,
    minZ = 43.75, maxZ = 49.25,
    occludesCombat = true,
  },
  {
    id = "se_pillar_ne",
    zone = "se_quad",
    minX = 58.75, maxX = 64.25,
    minY = 0.0, maxY = 3.6,
    minZ = 43.75, maxZ = 49.25,
    occludesCombat = true,
  },
  {
    id = "se_pillar_sw",
    zone = "se_quad",
    minX = 43.75, maxX = 49.25,
    minY = 0.0, maxY = 3.6,
    minZ = 58.75, maxZ = 64.25,
    occludesCombat = true,
  },
  {
    id = "se_pillar_se",
    zone = "se_quad",
    minX = 58.75, maxX = 64.25,
    minY = 0.0, maxY = 3.6,
    minZ = 58.75, maxZ = 64.25,
    occludesCombat = true,
  },

  -- SW 悬空断台区 中央支墩 (3m x 3m x 3.6m)
  {
    id = "sw_pier_c",
    zone = "sw_quad",
    minX = -55.5, maxX = -52.5,
    minY = 0.0, maxY = 3.6,
    minZ = 52.5, maxZ = 55.5,
    occludesCombat = true,
  },
}

local OBSTACLES = SpatialTopology.OBSTACLES
local OBSTACLE_COUNT = #OBSTACLES
local OBS_GLOBAL_MIN_Y = 1e9
local OBS_GLOBAL_MAX_Y = -1e9
for i = 1, OBSTACLE_COUNT do
  local ob = OBSTACLES[i]
  if ob.minY < OBS_GLOBAL_MIN_Y then
    OBS_GLOBAL_MIN_Y = ob.minY
  end
  if ob.maxY > OBS_GLOBAL_MAX_Y then
    OBS_GLOBAL_MAX_Y = ob.maxY
  end
end

-- ============================================================
-- 4. 三层 POI 锚点坐标池（均位于实心承重台面上）
-- ============================================================
SpatialTopology.POI_ANCHORS = {
  L2 = {
    { x = 0.0, y = 7.2, z = 0.0, layer = 2, zone = "main_quad", weight = 3.0, scarce = true },
    { x = -3.5, y = 7.2, z = -3.5, layer = 2, zone = "main_quad", weight = 3.0, scarce = true },
    { x = 3.5, y = 7.2, z = 3.5, layer = 2, zone = "main_quad", weight = 3.0, scarce = true },
  },
  L1 = {
    -- 中央主 Quad L1 环廊四角与中段
    { x = -22.0, y = 3.6, z = -22.0, layer = 1, zone = "main_quad", weight = 2.0, scarce = false },
    { x = 22.0, y = 3.6, z = -22.0, layer = 1, zone = "main_quad", weight = 2.0, scarce = false },
    { x = -22.0, y = 3.6, z = 22.0, layer = 1, zone = "main_quad", weight = 2.0, scarce = false },
    { x = 22.0, y = 3.6, z = 22.0, layer = 1, zone = "main_quad", weight = 2.0, scarce = false },
    { x = 0.0, y = 3.6, z = -22.0, layer = 1, zone = "main_quad", weight = 2.0, scarce = false },
    { x = 0.0, y = 3.6, z = 22.0, layer = 1, zone = "main_quad", weight = 2.0, scarce = false },
    -- NE 高台
    { x = 54.0, y = 3.6, z = -54.0, layer = 1, zone = "ne_quad", weight = 2.0, scarce = false },
    { x = 44.0, y = 3.6, z = -54.0, layer = 1, zone = "ne_quad", weight = 2.0, scarce = false },
    -- NW 立交桥面
    { x = -54.0, y = 3.6, z = -54.0, layer = 1, zone = "nw_quad", weight = 2.0, scarce = false },
    { x = -44.0, y = 3.6, z = -54.0, layer = 1, zone = "nw_quad", weight = 2.0, scarce = false },
    -- SE L 形瞭望台
    { x = 61.5, y = 3.6, z = 61.5, layer = 1, zone = "se_quad", weight = 2.0, scarce = false },
    { x = 61.5, y = 3.6, z = 46.5, layer = 1, zone = "se_quad", weight = 2.0, scarce = false },
    -- SW 悬空断台
    { x = -54.0, y = 3.6, z = 54.0, layer = 1, zone = "sw_quad", weight = 2.0, scarce = false },
    { x = -64.0, y = 3.6, z = 44.0, layer = 1, zone = "sw_quad", weight = 2.0, scarce = false },
  },
  L0 = {
    -- 主 Quad 周边回廊与十字干道
    { x = -13.0, y = 0.0, z = 0.0, layer = 0, zone = "main_quad", weight = 1.0, scarce = false },
    { x = 13.0, y = 0.0, z = 0.0, layer = 0, zone = "main_quad", weight = 1.0, scarce = false },
    { x = 0.0, y = 0.0, z = -13.0, layer = 0, zone = "main_quad", weight = 1.0, scarce = false },
    { x = 0.0, y = 0.0, z = 13.0, layer = 0, zone = "main_quad", weight = 1.0, scarce = false },
    { x = 0.0, y = 0.0, z = -45.0, layer = 0, zone = "corridor", weight = 1.0, scarce = false },
    { x = 0.0, y = 0.0, z = 45.0, layer = 0, zone = "corridor", weight = 1.0, scarce = false },
    { x = -45.0, y = 0.0, z = 0.0, layer = 0, zone = "corridor", weight = 1.0, scarce = false },
    { x = 45.0, y = 0.0, z = 0.0, layer = 0, zone = "corridor", weight = 1.0, scarce = false },
    -- 卫星区逃生沿途
    { x = 54.0, y = 0.0, z = -34.0, layer = 0, zone = "ne_quad", weight = 1.0, scarce = false },
    { x = -54.0, y = 0.0, z = -34.0, layer = 0, zone = "nw_quad", weight = 1.0, scarce = false },
    { x = 54.0, y = 0.0, z = 34.0, layer = 0, zone = "se_quad", weight = 1.0, scarce = false },
    { x = -54.0, y = 0.0, z = 34.0, layer = 0, zone = "sw_quad", weight = 1.0, scarce = false },
  },
}

-- ============================================================
-- 5. 纯几何查询 Helper（零分配）
-- ============================================================

---返回高度 y 所属楼层索引：0 (L0)、1 (L1)、2 (L2)
function SpatialTopology.get_layer_index(y)
  local yy = y or 0.0
  if yy < L0_L1_MID then
    return 0
  end
  if yy < L1_L2_MID then
    return 1
  end
  return 2
end

---返回高度 y 对应楼层的基准顶面标高（0.0 / 3.6 / 7.2）
function SpatialTopology.get_floor_y(y)
  local yy = y or 0.0
  if yy < L0_L1_MID then
    return SpatialTopology.L0_Y
  end
  if yy < L1_L2_MID then
    return SpatialTopology.L1_Y
  end
  return SpatialTopology.L2_Y
end

---判断 (x, z) 是否位于外环发育带（r ∈ [76, 94] 且在安全区内）
function SpatialTopology.is_in_outer_ring(x, z)
  local safe = SpatialTopology.SAFE_HALF_EXTENT
  if abs(x) > safe or abs(z) > safe then
    return false
  end
  local rSq = x * x + z * z
  local minR = SpatialTopology.OUTER_RING.minRadius
  local maxR = SpatialTopology.OUTER_RING.maxRadius
  return rSq >= minR * minR and rSq <= maxR * maxR
end

---判断 (x, z) 是否位于 18m 十字主干道安全区（主 Quad 外 |coord| ∈ [26, 94]）
function SpatialTopology.is_in_cross_corridor(x, z)
  local ax = abs(x)
  local az = abs(z)
  local hw = SpatialTopology.CROSS_CORRIDORS.halfWidth
  local inner = SpatialTopology.CROSS_CORRIDORS.innerClear
  local outer = SpatialTopology.CROSS_CORRIDORS.outerExtent
  if ax <= hw and az >= inner and az <= outer then
    return true
  end
  if az <= hw and ax >= inner and ax <= outer then
    return true
  end
  return false
end

---外环发育带面积均匀采样（输入两个 [0, 1) 随机数，零 math.random 依赖）
function SpatialTopology.sample_outer_ring_xz(u1, u2)
  local u = clamp01(u1)
  local ang = clamp01(u2) * TWO_PI
  local r = sqrt(OUTER_MIN_R_SQ + u * (OUTER_MAX_R_SQ - OUTER_MIN_R_SQ))
  return cos(ang) * r, sin(ang) * r
end

---18m 十字主干道均匀采样（输入四个 [0, 1) 随机数，零 math.random 依赖）
function SpatialTopology.sample_cross_corridor_xz(uAxis, uSign, uLong, uLat)
  local along = CORRIDOR_INNER + clamp01(uLong) * (CORRIDOR_OUTER - CORRIDOR_INNER)
  local sign = (clamp01(uSign) < 0.5) and -1.0 or 1.0
  local lateral = (clamp01(uLat) * 2.0 - 1.0) * CORRIDOR_HALF_WIDTH
  if clamp01(uAxis) < 0.5 then
    return lateral, sign * along
  end
  return sign * along, lateral
end

-- 高台支撑判定高度阈值（兼容 SPAWN_DEFAULT_Y = 2.0 的 L0 地面高度，避免误判为 L1）
local L1_SUPPORT_MIN_Y = SpatialTopology.L1_Y - 0.5
local L2_SUPPORT_MIN_Y = SpatialTopology.L2_Y - 0.5

---判断点 (x, y, z) 是否落在对应楼层的有效承重支撑范围内（向内缩进 margin）。
---L0 只要在 SAFE_HALF_EXTENT 内即受支撑；L1/L2 需落在 FLOOR_SUPPORTS 任一矩形内缩 margin 范围内。
function SpatialTopology.is_point_supported(x, y, z, margin)
  local m = margin or 0.0
  if m < 0.0 then
    m = 0.0
  end
  local yy = y or 0.0
  if yy < L1_SUPPORT_MIN_Y then
    local limit = SpatialTopology.SAFE_HALF_EXTENT - m
    return abs(x) <= limit and abs(z) <= limit, nil
  end
  local list = (yy < L2_SUPPORT_MIN_Y) and SpatialTopology.FLOOR_SUPPORTS.L1 or SpatialTopology.FLOOR_SUPPORTS.L2
  for i = 1, #list do
    local rect = list[i]
    if x >= (rect.minX + m) and x <= (rect.maxX - m)
      and z >= (rect.minZ + m) and z <= (rect.maxZ - m)
    then
      return true, rect
    end
  end
  return false, nil
end

---将 (x, z) 钳制到对应楼层最近的 FLOOR_SUPPORTS 矩形内（内缩 margin），用于高台边缘掉落物安全回退。
function SpatialTopology.clamp_to_floor_support(x, y, z, margin)
  local m = margin or 0.0
  if m < 0.0 then
    m = 0.0
  end
  local yy = y or 0.0
  if yy < L1_SUPPORT_MIN_Y then
    local limit = SpatialTopology.SAFE_HALF_EXTENT - m
    local cx = x < -limit and -limit or (x > limit and limit or x)
    local cz = z < -limit and -limit or (z > limit and limit or z)
    return cx, cz
  end
  local list = (yy < L2_SUPPORT_MIN_Y) and SpatialTopology.FLOOR_SUPPORTS.L1 or SpatialTopology.FLOOR_SUPPORTS.L2
  local bestX, bestZ = x, z
  local bestDistSq = nil
  for i = 1, #list do
    local rect = list[i]
    local minX = rect.minX + m
    local maxX = rect.maxX - m
    if minX > maxX then
      local mid = (rect.minX + rect.maxX) * 0.5
      minX, maxX = mid, mid
    end
    local minZ = rect.minZ + m
    local maxZ = rect.maxZ - m
    if minZ > maxZ then
      local mid = (rect.minZ + rect.maxZ) * 0.5
      minZ, maxZ = mid, mid
    end
    local cx = x < minX and minX or (x > maxX and maxX or x)
    local cz = z < minZ and minZ or (z > maxZ and maxZ or z)
    local dx = cx - x
    local dz = cz - z
    local d2 = dx * dx + dz * dz
    if bestDistSq == nil or d2 < bestDistSq then
      bestDistSq = d2
      bestX = cx
      bestZ = cz
    end
  end
  return bestX, bestZ
end

---判断点 (x, y, z)（带水平安全外扩 pad）是否落入任意垂直重叠的静态障碍 AABB。
---注意：站在障碍顶面（y >= ob.maxY - EPS）视为不阻挡。
function SpatialTopology.is_point_blocked(x, y, z, pad)
  local yy = y or 0.0
  local p = pad or 0.0
  if p < 0.0 then
    p = 0.0
  end
  for i = 1, OBSTACLE_COUNT do
    local ob = OBSTACLES[i]
    if yy >= (ob.minY - EPS) and yy < (ob.maxY - EPS) then
      if x >= (ob.minX - p) and x <= (ob.maxX + p)
        and z >= (ob.minZ - p) and z <= (ob.maxZ + p)
      then
        return true, ob
      end
    end
  end
  return false, nil
end

---2D slab 线段-AABB 射线求交：检测 (x1, z1) -> (x2, z2) 在高度 yPlane 上与静态障碍的最早命中。
---返回 hit, bestT, nx, nz, hitOb（未命中返回 false, nil, nil, nil, nil）。
---combatOnly 为 true 时仅检测 occludesCombat == true 的障碍。
function SpatialTopology.raycast_obstacles_2d(x1, z1, x2, z2, yPlane, pad, combatOnly)
  local yy = yPlane or 0.0
  if yy < (OBS_GLOBAL_MIN_Y - EPS) or yy >= (OBS_GLOBAL_MAX_Y - EPS) then
    return false, nil, nil, nil, nil
  end
  local p = pad or 0.0
  if p < 0.0 then
    p = 0.0
  end
  local segMinX = (x1 < x2 and x1 or x2) - p
  local segMaxX = (x1 > x2 and x1 or x2) + p
  local segMinZ = (z1 < z2 and z1 or z2) - p
  local segMaxZ = (z1 > z2 and z1 or z2) + p

  local dx = x2 - x1
  local dz = z2 - z1
  local xParallel = abs(dx) < RAY_EPS
  local zParallel = abs(dz) < RAY_EPS
  local invDx = xParallel and 0.0 or (1.0 / dx)
  local invDz = zParallel and 0.0 or (1.0 / dz)

  local hit = false
  local bestT = 2.0
  local bestNx = 0.0
  local bestNz = 0.0
  local bestOb = nil

  for i = 1, OBSTACLE_COUNT do
    local ob = OBSTACLES[i]
    if segMaxX >= ob.minX and segMinX <= ob.maxX
      and segMaxZ >= ob.minZ and segMinZ <= ob.maxZ
      and (not combatOnly or ob.occludesCombat)
      and yy >= (ob.minY - EPS) and yy < (ob.maxY - EPS)
    then
      local minX = ob.minX - p
      local maxX = ob.maxX + p
      local minZ = ob.minZ - p
      local maxZ = ob.maxZ + p

      -- 起点已在障碍内部
      if x1 >= minX and x1 <= maxX and z1 >= minZ and z1 <= maxZ then
        return true, 0.0, 0.0, 0.0, ob
      end

      local tMin = 0.0
      local tMax = 1.0
      local nx = 0.0
      local nz = 0.0
      local possible = true

      -- X 轴 slab
      if xParallel then
        if x1 < minX or x1 > maxX then
          possible = false
        end
      else
        local t1 = (minX - x1) * invDx
        local t2 = (maxX - x1) * invDx
        local enterNx = -1.0
        if t1 > t2 then
          t1, t2 = t2, t1
          enterNx = 1.0
        end
        if t1 > tMin then
          tMin = t1
          nx = enterNx
          nz = 0.0
        end
        if t2 < tMax then
          tMax = t2
        end
        if tMin > tMax then
          possible = false
        end
      end

      -- Z 轴 slab
      if possible then
        if zParallel then
          if z1 < minZ or z1 > maxZ then
            possible = false
          end
        else
          local t1 = (minZ - z1) * invDz
          local t2 = (maxZ - z1) * invDz
          local enterNz = -1.0
          if t1 > t2 then
            t1, t2 = t2, t1
            enterNz = 1.0
          end
          if t1 > tMin then
            tMin = t1
            nx = 0.0
            nz = enterNz
          end
          if t2 < tMax then
            tMax = t2
          end
          if tMin > tMax then
            possible = false
          end
        end
      end

      if possible and tMin >= 0.0 and tMin <= 1.0 and tMin < bestT then
        hit = true
        bestT = tMin
        bestNx = nx
        bestNz = nz
        bestOb = ob
      end
    end
  end

  if hit then
    return true, bestT, bestNx, bestNz, bestOb
  end
  return false, nil, nil, nil, nil
end

---采样点 (x, z) 在 7 处宽坡顶面上的线性插值标高（零分配）。
---若传入 yHint，仅匹配与 yHint 高差不超过 maxDiff（默认 2.2m）的斜坡，以区分桥底与桥面。
function SpatialTopology.sample_ramp_y(x, yHint, z, maxDiff)
  local tol = maxDiff or 2.2
  for i = 1, RAMP_PORTAL_COUNT do
    local ramp = RAMP_PORTALS[i]
    if x >= (ramp.minX - EPS) and x <= (ramp.maxX + EPS)
      and z >= (ramp.minZ - EPS) and z <= (ramp.maxZ + EPS)
    then
      local coord = (ramp.axis == "x") and x or z
      local span = ramp.highCoord - ramp.lowCoord
      local t = 0.0
      if abs(span) > EPS then
        t = (coord - ramp.lowCoord) / span
      end
      if t < 0.0 then
        t = 0.0
      elseif t > 1.0 then
        t = 1.0
      end
      local ry = ramp.lowY + (ramp.highY - ramp.lowY) * t
      if yHint == nil or abs(yHint - ry) <= tol then
        return ry, ramp
      end
    end
  end
  return nil, nil
end

---查询坐标 (x, y, z) 下方最高有效静态承重标高（含二层台面、一层高台/五浮岛、7 处宽坡、攀爬墙一段踏台及地面）。
function SpatialTopology.resolve_support_y(x, y, z, margin)
  local m = margin or 0.0
  if m < 0.0 then
    m = 0.0
  end
  local yy = y or 0.0
  local bestY = SpatialTopology.L0_Y
  local maxAcceptY = yy + 0.55

  -- 1. 二层台面 (7.2m)
  if maxAcceptY >= SpatialTopology.L2_Y then
    local l2 = SpatialTopology.FLOOR_SUPPORTS.L2
    for i = 1, #l2 do
      local rect = l2[i]
      if x >= (rect.minX + m) and x <= (rect.maxX - m)
        and z >= (rect.minZ + m) and z <= (rect.maxZ - m)
      then
        if SpatialTopology.L2_Y > bestY then
          bestY = SpatialTopology.L2_Y
        end
        break
      end
    end
  end

  -- 2. 一层高台与西南五浮岛 (3.6m)
  if maxAcceptY >= SpatialTopology.L1_Y and bestY < SpatialTopology.L1_Y then
    local l1 = SpatialTopology.FLOOR_SUPPORTS.L1
    for i = 1, #l1 do
      local rect = l1[i]
      if x >= (rect.minX + m) and x <= (rect.maxX - m)
        and z >= (rect.minZ + m) and z <= (rect.maxZ - m)
      then
        bestY = SpatialTopology.L1_Y
        break
      end
    end
  end

  -- 3. 7 处宽坡线性插值面
  local rampY = SpatialTopology.sample_ramp_y(x, nil, z)
  if rampY ~= nil and rampY <= maxAcceptY and rampY > bestY then
    bestY = rampY
  end

  -- 4. 10 组两段式攀爬墙的一段中间踏台顶面 (stepY = baseY + 1.8m)
  for i = 1, CLIMB_PORTAL_COUNT do
    local climb = CLIMB_PORTALS[i]
    if climb.stepY <= maxAcceptY and climb.stepY > bestY then
      local lat = (climb.widthAxis == "x") and x or z
      if lat >= (climb.minLateral + m) and lat <= (climb.maxLateral - m) then
        local along = (climb.widthAxis == "x") and z or x
        local minA = climb.outerCoord
        local maxA = climb.wall2Coord
        if minA > maxA then
          minA, maxA = maxA, minA
        end
        if along >= (minA - EPS) and along <= (maxA + EPS) then
          bestY = climb.stepY
        end
      end
    end
  end

  return bestY
end

---检测同层战斗平面上 2D 线段是否被 occludesCombat=true 的静态实体墙核/粗柱阻断。
---支持单高度参数 yPlane 或双高度参数 y1, y2（取中点作为战斗平面高度）。
function SpatialTopology.segment_occluded_2d(x1, z1, x2, z2, yPlane, y2)
  local yy = yPlane or 0.0
  if y2 ~= nil then
    yy = (yy + y2) * 0.5
  end
  local hit, _, _, _, ob = SpatialTopology.raycast_obstacles_2d(x1, z1, x2, z2, yy, 0.0, true)
  return hit, ob
end

-- ============================================================
-- 6. 平台归属识别、横向分道与零分配跨层下一跳拓扑路由 (#110)
-- ============================================================

local PLATFORM_EDGE_TOL = 0.45

-- 按空间象限预分组 L1 承重矩形索引，加速 30Hz 感知期平台归属识别
local L1_RECTS_MAIN = { 1, 2, 3, 4, 5, 6 }
local L1_RECTS_NE = { 7 }
local L1_RECTS_NW = { 8, 9, 10 }
local L1_RECTS_SE = { 11, 12 }
local L1_RECTS_SW = { 13, 14, 15, 16, 17 }

---识别坐标 (x, y, z) 当前所属拓扑平台 ID（零分配）。
function SpatialTopology.resolve_platform_id(x, y, z)
  local yy = y or 0.0
  -- 快速路径：yy < 3.0 时在所有宽坡低端、一段踏台及地面上均严格归属 plat_l0
  if yy < 3.0 then
    return "plat_l0"
  end

  if yy >= L2_SUPPORT_MIN_Y then
    local l2 = SpatialTopology.FLOOR_SUPPORTS.L2
    for i = 1, #l2 do
      local rect = l2[i]
      if x >= (rect.minX - PLATFORM_EDGE_TOL) and x <= (rect.maxX + PLATFORM_EDGE_TOL)
        and z >= (rect.minZ - PLATFORM_EDGE_TOL) and z <= (rect.maxZ + PLATFORM_EDGE_TOL)
      then
        return rect.platformId
      end
    end
  elseif yy >= L1_SUPPORT_MIN_Y then
    local l1 = SpatialTopology.FLOOR_SUPPORTS.L1
    local bucket
    if abs(x) <= 26.6 and abs(z) <= 26.6 then
      bucket = L1_RECTS_MAIN
    elseif x > 35.0 then
      bucket = (z < 0.0) and L1_RECTS_NE or L1_RECTS_SE
    elseif x < -35.0 then
      bucket = (z < 0.0) and L1_RECTS_NW or L1_RECTS_SW
    end
    if bucket ~= nil then
      for bi = 1, #bucket do
        local rect = l1[bucket[bi]]
        if x >= (rect.minX - PLATFORM_EDGE_TOL) and x <= (rect.maxX + PLATFORM_EDGE_TOL)
          and z >= (rect.minZ - PLATFORM_EDGE_TOL) and z <= (rect.maxZ + PLATFORM_EDGE_TOL)
        then
          return rect.platformId
        end
      end
    end
  end

  local ry, ramp = SpatialTopology.sample_ramp_y(x, yy, z, 0.55)
  if ry ~= nil and ramp ~= nil then
    if yy >= (ramp.highY - 0.15) then
      return ramp.highPlatformId
    end
    return ramp.lowPlatformId
  end

  for i = 1, CLIMB_PORTAL_COUNT do
    local climb = CLIMB_PORTALS[i]
    if yy >= (climb.baseY + 0.4) and yy < (climb.topY - 0.15) then
      local lat = (climb.widthAxis == "x") and x or z
      if lat >= (climb.minLateral - 0.6) and lat <= (climb.maxLateral + 0.6) then
        local along = (climb.widthAxis == "x") and z or x
        local minA = climb.outerCoord
        local maxA = climb.wall2Coord
        if minA > maxA then
          minA, maxA = maxA, minA
        end
        if along >= (minA - 0.8) and along <= (maxA + 0.6) then
          return climb.fromPlatformId
        end
      end
    end
  end

  if yy >= L2_SUPPORT_MIN_Y then
    local l2 = SpatialTopology.FLOOR_SUPPORTS.L2
    local bestPlat = nil
    local bestD2 = 2.25
    for i = 1, #l2 do
      local rect = l2[i]
      local cx = x < rect.minX and rect.minX or (x > rect.maxX and rect.maxX or x)
      local cz = z < rect.minZ and rect.minZ or (z > rect.maxZ and rect.maxZ or z)
      local d2 = (cx - x) * (cx - x) + (cz - z) * (cz - z)
      if d2 <= bestD2 then
        bestD2 = d2
        bestPlat = rect.platformId
      end
    end
    if bestPlat ~= nil then
      return bestPlat
    end
  end

  if yy >= L1_SUPPORT_MIN_Y then
    local l1 = SpatialTopology.FLOOR_SUPPORTS.L1
    local bestPlat = nil
    local bestD2 = 2.25
    for i = 1, #l1 do
      local rect = l1[i]
      local cx = x < rect.minX and rect.minX or (x > rect.maxX and rect.maxX or x)
      local cz = z < rect.minZ and rect.minZ or (z > rect.maxZ and rect.maxZ or z)
      local d2 = (cx - x) * (cx - x) + (cz - z) * (cz - z)
      if d2 <= bestD2 then
        bestD2 = d2
        bestPlat = rect.platformId
      end
    end
    if bestPlat ~= nil then
      return bestPlat
    end
  end

  return "plat_l0"
end

---零分配评估个体在断隙门户上的起跳距离与对岸入台进度：
---返回 distToEdge (>0 为距起跳台缘台内距离，<0 为已跃过起跳台缘距离), lateralOffset, pastTargetEdgeDepth (>=0 为已跨入对岸台面深度), halfUsable。
function SpatialTopology.evaluate_gap_portal_progress(portal, x, _, z)
  local usableCenter = (portal.usableMinLateral + portal.usableMaxLateral) * 0.5
  local halfUsable = (portal.usableMaxLateral - portal.usableMinLateral) * 0.5
  if portal.widthAxis == "x" then
    local distToEdge = (portal.edgeCoord - z) * portal.normalZ
    local pastTarget = (z - portal.targetEdgeCoord) * portal.normalZ
    return distToEdge, (x - usableCenter), pastTarget, halfUsable
  end
  local distToEdge = (portal.edgeCoord - x) * portal.normalX
  local pastTarget = (x - portal.targetEdgeCoord) * portal.normalX
  return distToEdge, (z - usableCenter), pastTarget, halfUsable
end

---计算两段式攀爬墙在横向分道偏置 laneBias ∈ [-1, 1] 与体型半径 bodyRadius 下的起爬对准点与登顶入台锚点（零分配）。
---保证起爬点与登顶锚点均严格落在上下层实心承重区内（含 climb_l2_west 窄承重区与红名 0.9m 体型），且入台深度 >= 1.45m。
function SpatialTopology.compute_climb_waypoints(portal, laneBias, bodyRadius)
  local bias = laneBias or 0.0
  if bias < -1.0 then
    bias = -1.0
  elseif bias > 1.0 then
    bias = 1.0
  end
  local rBody = bodyRadius or 0.6
  local usableMin = portal.usableMinLateral
  local usableMax = portal.usableMaxLateral
  local usableCenter = (usableMin + usableMax) * 0.5
  local halfUsable = (usableMax - usableMin) * 0.5

  local edgePad = rBody + 0.3
  if edgePad < 1.2 then
    edgePad = 1.2
  end
  if edgePad > (halfUsable - 0.05) then
    edgePad = halfUsable - 0.05
    if edgePad < 0.0 then
      edgePad = 0.0
    end
  end

  local maxOffset = halfUsable - edgePad
  if maxOffset > 1.8 then
    maxOffset = 1.8
  elseif maxOffset < 0.0 then
    maxOffset = 0.0
  end

  local lateral = usableCenter + bias * maxOffset
  local approachOffset = 0.9
  local topInwardDepth = 1.45

  if portal.widthAxis == "x" then
    local approachZ = portal.outerCoord - portal.normalZ * approachOffset
    local topOutZ = portal.wall2Coord + portal.normalZ * topInwardDepth
    return lateral, approachZ, lateral, topOutZ
  end
  local approachX = portal.outerCoord - portal.normalX * approachOffset
  local topOutX = portal.wall2Coord + portal.normalX * topInwardDepth
  return approachX, lateral, topOutX, lateral
end

---同平台非凸高台（plat_main_l1 中央天井 / plat_nw_l1 十字桥 / plat_se_l1 L 台）安全绕行中间路点（零分配）。
---返回 waypointX, waypointZ, isDetour。
function SpatialTopology.resolve_same_platform_waypoint(platformId, sx, sz, tx, tz)
  if platformId == "plat_main_l1" then
    local sInLinkN = (sz > -18.0 and sz <= -9.0 and abs(sx) <= 3.5)
    local sInLinkS = (sz < 18.0 and sz >= 9.0 and abs(sx) <= 3.5)
    local tInLinkN = (tz > -18.0 and tz <= -9.0 and abs(tx) <= 3.5)
    local tInLinkS = (tz < 18.0 and tz >= 9.0 and abs(tx) <= 3.5)

    if tInLinkN and abs(sx) <= 1.8 and sz <= -9.0 then
      return tx, tz, false
    end
    if tInLinkS and abs(sx) <= 1.8 and sz >= 9.0 then
      return tx, tz, false
    end
    if sInLinkN and not tInLinkN then
      return 0.0, -21.5, true
    end
    if sInLinkS and not tInLinkS then
      return 0.0, 21.5, true
    end

    local gx, gz = tx, tz
    local goalIsEntry = false
    if tInLinkN then
      gx, gz = 0.0, -21.5
      goalIsEntry = true
    elseif tInLinkS then
      gx, gz = 0.0, 21.5
      goalIsEntry = true
    end

    local sNorth = (sz <= -18.2)
    local sSouth = (sz >= 18.2)
    local sWest = (sx <= -18.2)
    local sEast = (sx >= 18.2)

    local gNorth = (gz <= -18.2)
    local gSouth = (gz >= 18.2)
    local gWest = (gx <= -18.2)
    local gEast = (gx >= 18.2)

    if (sNorth and gNorth) or (sSouth and gSouth) or (sWest and gWest) or (sEast and gEast) then
      if goalIsEntry then
        return gx, gz, true
      end
      return tx, tz, false
    end

    if sNorth then
      if gEast then
        return 22.0, -22.0, true
      elseif gWest then
        return -22.0, -22.0, true
      end
      local sideX = ((sx + gx) >= 0.0) and 22.0 or -22.0
      return sideX, -22.0, true
    elseif sSouth then
      if gEast then
        return 22.0, 22.0, true
      elseif gWest then
        return -22.0, 22.0, true
      end
      local sideX = ((sx + gx) >= 0.0) and 22.0 or -22.0
      return sideX, 22.0, true
    elseif sEast then
      if gNorth then
        return 22.0, -22.0, true
      elseif gSouth then
        return 22.0, 22.0, true
      end
      local sideZ = ((sz + gz) <= 0.0) and -22.0 or 22.0
      return 22.0, sideZ, true
    elseif sWest then
      if gNorth then
        return -22.0, -22.0, true
      elseif gSouth then
        return -22.0, 22.0, true
      end
      local sideZ = ((sz + gz) <= 0.0) and -22.0 or 22.0
      return -22.0, sideZ, true
    end
  elseif platformId == "plat_nw_l1" then
    local sOffX = abs(sx - (-54.0)) > 3.1
    local sOffZ = abs(sz - (-54.0)) > 3.1
    local tOffX = abs(tx - (-54.0)) > 3.1
    local tOffZ = abs(tz - (-54.0)) > 3.1
    if (sOffX and tOffZ) or (sOffZ and tOffX) then
      return -54.0, -54.0, true
    end
  elseif platformId == "plat_se_l1" then
    local sInSouthLeg = (sx < 58.2)
    local sInEastLeg = (sz < 58.2)
    local tInSouthLeg = (tx < 58.2)
    local tInEastLeg = (tz < 58.2)
    if (sInSouthLeg and tInEastLeg) or (sInEastLeg and tInSouthLeg) then
      return 61.5, 61.5, true
    end
  end

  return tx, tz, false
end

local function estimate_platform_dist(platId, x1, z1, x2, z2)
  local dx = x2 - x1
  local dz = z2 - z1
  if platId == "plat_main_l1" then
    local mx = (x1 + x2) * 0.5
    local mz = (z1 + z2) * 0.5
    if abs(mx) < 17.5 and abs(mz) < 17.5 then
      local viaEast = abs(22.0 - x1) + abs(22.0 - x2) + abs(dz)
      local viaWest = abs(-22.0 - x1) + abs(-22.0 - x2) + abs(dz)
      local viaNorth = abs(-22.0 - z1) + abs(-22.0 - z2) + abs(dx)
      local viaSouth = abs(22.0 - z1) + abs(22.0 - z2) + abs(dx)
      local best = viaEast
      if viaWest < best then best = viaWest end
      if viaNorth < best then best = viaNorth end
      if viaSouth < best then best = viaSouth end
      return best
    end
  end
  return sqrt(dx * dx + dz * dz)
end

local INV_CLIMB_SPEED = 1.0 / 4.5
local CLIMB_TRANSITION_FIXED_SEC = 1.15
local DROP_GRAVITY_FIXED_SEC = 0.55
local DROP_COMMIT_SPAN_M = 1.6

---零分配查询高台点 (x, y, z) 距最近无护栏外缘（含跳落口缺口、天井内缘、无护栏高台悬崖，已扣除 19 段护栏与 7 处宽坡交接口）的距离与合成向台内法线。
---位于 L0 地面、宽坡斜面或超出 maxDist 时返回 nil。
function SpatialTopology.query_unguarded_edge(x, y, z, maxDist, platformIdHint)
  local yy = y or 0.0
  if yy < L1_SUPPORT_MIN_Y then
    return nil, nil, nil
  end
  -- 踩在宽坡斜面上（非高台水平顶面）时由宽坡中轴导向接管，不触发高台台缘悬崖回推
  local ry, ramp = SpatialTopology.sample_ramp_y(x, yy, z, 0.42)
  if ry ~= nil and ramp ~= nil and yy < (ramp.highY - 0.08) then
    return nil, nil, nil
  end

  local limit = (maxDist and maxDist > 0.0) and maxDist or 2.2
  local platId = platformIdHint or SpatialTopology.resolve_platform_id(x, yy, z)
  if platId == "plat_l0" then
    return nil, nil, nil
  end
  local edges = UNGUARDED_EDGES_BY_PLATFORM[platId]
  if not edges then
    return nil, nil, nil
  end

  local minDist = limit + 1.0
  local sumNx = 0.0
  local sumNz = 0.0
  local hitCount = 0

  for i = 1, #edges do
    local ed = edges[i]
    local lat, perp
    if ed.axis == "x" then
      lat = x
      perp = (z - ed.coord) * ed.inNz
    else
      lat = z
      perp = (x - ed.coord) * ed.inNx
    end

    if perp >= -0.30 and perp <= limit then
      if lat >= ed.min and lat <= ed.max then
        local d = (perp > 0.0) and perp or 0.0
        if d < minDist then
          minDist = d
        end
        local w = (limit - d + 0.05)
        sumNx = sumNx + ed.inNx * w
        sumNz = sumNz + ed.inNz * w
        hitCount = hitCount + 1
      else
        local isMinSide = (lat < ed.min)
        local dl = isMinSide and (ed.min - lat) or (lat - ed.max)
        local isOpenCorner = isMinSide and ed.openMin or ed.openMax
        if isOpenCorner and dl <= limit then
          local effPerp = (perp > 0.0) and perp or 0.0
          local d = sqrt(effPerp * effPerp + dl * dl)
          if d <= limit and d > 1e-5 then
            if d < minDist then
              minDist = d
            end
            local endCoord = isMinSide and ed.min or ed.max
            local rdx, rdz
            if ed.axis == "x" then
              rdx = (x - endCoord) / d
              rdz = (z - ed.coord) / d
            else
              rdx = (x - ed.coord) / d
              rdz = (z - endCoord) / d
            end
            local w = (limit - d + 0.05)
            sumNx = sumNx + rdx * w
            sumNz = sumNz + rdz * w
            hitCount = hitCount + 1
          end
        end
      end
    end
  end

  if hitCount == 0 then
    return nil, nil, nil
  end
  local lenSq = sumNx * sumNx + sumNz * sumNz
  if lenSq <= 1e-10 then
    return nil, nil, nil
  end
  local invLen = 1.0 / sqrt(lenSq)
  return minDist, sumNx * invLen, sumNz * invLen
end

---零分配查询全碎/残血逃生可用的近处跨层脱战门户（地面择近攀爬墙上台，高台择近跳落口或二层下撤坡快速脱战）。
---自动惩罚位于同层威胁追击正前方的门户，避免迎头撞向强敌。
function SpatialTopology.find_nearest_escape_portal(
  sx,
  sy,
  sz,
  threatX,
  threatZ,
  maxEntryDist,
  activeClimbersBySlot,
  blacklistUntilBySlot,
  now,
  congestionThreshold
)
  local maxD = maxEntryDist or 16.0
  local nowTime = now or 0.0
  local congThresh = congestionThreshold or 2
  local fromPlat = SpatialTopology.resolve_platform_id(sx, sy, sz)

  local tdx = (threatX or sx) - sx
  local tdz = (threatZ or sz) - sz
  local tLen = sqrt(tdx * tdx + tdz * tdz)
  local tnx, tnz = 0.0, 0.0
  if tLen > 1e-4 then
    tnx = tdx / tLen
    tnz = tdz / tLen
  end

  local bestKind = nil
  local bestPortal = nil
  local bestEnX, bestEnZ = 0.0, 0.0
  local bestExX, bestExZ = 0.0, 0.0
  local bestRealDist = 0.0
  local bestScoreDist = 1e18

  if fromPlat == "plat_l0" then
    for i = 1, CLIMB_PORTAL_COUNT do
      local climb = CLIMB_PORTALS[i]
      if climb.fromPlatformId == "plat_l0" then
        local slot = climb.slotIndex
        local blockedUntil = blacklistUntilBySlot and blacklistUntilBySlot[slot] or 0.0
        local activeCount = activeClimbersBySlot and (activeClimbersBySlot[slot] or 0) or 0
        if blockedUntil <= nowTime and activeCount < congThresh then
          local dx = climb.entryX - sx
          local dz = climb.entryZ - sz
          local dist = sqrt(dx * dx + dz * dz)
          if dist <= maxD then
            local towardThreat = 0.0
            if dist > 0.25 and tLen > 1e-4 then
              towardThreat = (dx / dist) * tnx + (dz / dist) * tnz
            end
            -- 若攀爬墙入口正处在强敌身前阻截扇区（dot > 0.55 且强敌比墙更近或相当），跳过该墙
            if not (towardThreat > 0.55 and tLen <= dist + 2.5) then
              local scoreDist = dist + (towardThreat > 0.0 and towardThreat * 6.0 or 0.0)
              if scoreDist < bestScoreDist then
                bestScoreDist = scoreDist
                bestRealDist = dist
                bestKind = "climb"
                bestPortal = climb
                bestEnX, bestEnZ = climb.entryX, climb.entryZ
                bestExX, bestExZ = climb.topAnchorX, climb.topAnchorZ
              end
            end
          end
        end
      end
    end
  else
    for i = 1, DROP_PORTAL_COUNT do
      local dp = DROP_PORTALS[i]
      if dp.fromPlatformId == fromPlat then
        local dist = estimate_platform_dist(fromPlat, sx, sz, dp.entryX, dp.entryZ)
        if dist <= maxD then
          local dx = dp.entryX - sx
          local dz = dp.entryZ - sz
          local rawD = sqrt(dx * dx + dz * dz)
          local towardThreat = 0.0
          if rawD > 0.25 and tLen > 1e-4 then
            towardThreat = (dx / rawD) * tnx + (dz / rawD) * tnz
          end
          if not (towardThreat > 0.60 and tLen <= rawD + 2.0) then
            local scoreDist = dist + (towardThreat > 0.0 and towardThreat * 5.0 or 0.0)
            if scoreDist < bestScoreDist then
              bestScoreDist = scoreDist
              bestRealDist = dist
              bestKind = "drop"
              bestPortal = dp
              bestEnX, bestEnZ = dp.entryX, dp.entryZ
              bestExX, bestExZ = dp.landingX, dp.landingZ
            end
          end
        end
      end
    end

    if bestKind == nil then
      if fromPlat == "plat_l2_west_pad" then
        local dp = L2_WEST_PAD_EXIT_DROP
        local dist = estimate_platform_dist(fromPlat, sx, sz, dp.entryX, dp.entryZ)
        if dist <= maxD then
          bestKind = "drop"
          bestPortal = dp
          bestEnX, bestEnZ = dp.entryX, dp.entryZ
          bestExX, bestExZ = dp.landingX, dp.landingZ
          bestRealDist = dist
        end
      else
        for i = 1, RAMP_PORTAL_COUNT do
          local ramp = RAMP_PORTALS[i]
          if ramp.highPlatformId == fromPlat then
            local dist = estimate_platform_dist(fromPlat, sx, sz, ramp.highAnchorX, ramp.highAnchorZ)
            if dist <= maxD then
              bestKind = "ramp"
              bestPortal = ramp
              bestEnX, bestEnZ = ramp.highAnchorX, ramp.highAnchorZ
              bestExX, bestExZ = ramp.lowAnchorX, ramp.lowAnchorZ
              bestRealDist = dist
              break
            end
          end
        end
      end
    end
  end

  if bestKind == nil then
    return nil, nil, nil, nil, nil, nil, nil
  end
  return bestKind, bestPortal, bestEnX, bestEnZ, bestExX, bestExZ, bestRealDist
end

local function compute_climb_portal_cost(climb, invSpeed, activeClimbersBySlot, congThresh, congPenalty, climbExtraSec)
  local climbHeight = (climb.topY or 3.6) - (climb.baseY or 0.0)
  local pCost = climbHeight * INV_CLIMB_SPEED
    + (climb.stepDepth or 3.0) * invSpeed
    + CLIMB_TRANSITION_FIXED_SEC
    + (climbExtraSec or 0.0)
  local slot = climb.slotIndex
  local activeCount = activeClimbersBySlot and (activeClimbersBySlot[slot] or 0) or 0
  if activeCount >= congThresh then
    local over = activeCount - congThresh + 1
    if over > 2 then over = 2 end
    pCost = pCost + congPenalty * over
  end
  return pCost
end

local NARROW_GAP_APPROACH_M = 0.9
local NARROW_GAP_FIXED_SEC = 0.56
local WIDE_GAP_APPROACH_M = 0.9
local WIDE_GAP_FIXED_SEC = 0.18
local ROUTE_INF = 1e18

local PLATFORM_IDS = {
  "plat_l0",
  "plat_main_l1",
  "plat_ne_l1",
  "plat_nw_l1",
  "plat_se_l1",
  "plat_sw_east",
  "plat_sw_north",
  "plat_sw_center",
  "plat_sw_nw",
  "plat_sw_south",
  "plat_l2_throne",
  "plat_l2_west_pad",
}
local PLATFORM_COUNT = #PLATFORM_IDS
local PLATFORM_INDEX = {}
local OUT_EDGES = {}
local IN_EDGES = {}
for i = 1, PLATFORM_COUNT do
  PLATFORM_INDEX[PLATFORM_IDS[i]] = i
  OUT_EDGES[i] = {}
  IN_EDGES[i] = {}
end

local EDGE_COUNT = 0
local EDGE_KIND = {}
local EDGE_PORTAL = {}
local EDGE_FROM_IDX = {}
local EDGE_TO_IDX = {}
local EDGE_ENTRY_X = {}
local EDGE_ENTRY_Z = {}
local EDGE_EXIT_X = {}
local EDGE_EXIT_Z = {}
local EDGE_SPAN_DIST = {}
local EDGE_CLIMB_SLOT = {}
local EDGE_IS_NARROW = {}
local EDGE_IS_WIDE = {}
local NEXT_START = {}
local NEXT_END = {}
local NEXT_EDGE = {}
local NEXT_WALK_DIST = {}

local function register_portal_edge(kind, portal, fromPlat, toPlat, enX, enZ, exX, exZ, spanDist, climbSlot)
  EDGE_COUNT = EDGE_COUNT + 1
  local e = EDGE_COUNT
  local fIdx = PLATFORM_INDEX[fromPlat]
  local tIdx = PLATFORM_INDEX[toPlat]
  EDGE_KIND[e] = kind
  EDGE_PORTAL[e] = portal
  EDGE_FROM_IDX[e] = fIdx
  EDGE_TO_IDX[e] = tIdx
  EDGE_ENTRY_X[e] = enX
  EDGE_ENTRY_Z[e] = enZ
  EDGE_EXIT_X[e] = exX
  EDGE_EXIT_Z[e] = exZ
  EDGE_SPAN_DIST[e] = spanDist or 0.0
  EDGE_CLIMB_SLOT[e] = climbSlot or 0
  EDGE_IS_NARROW[e] = (kind == "gap_narrow")
  EDGE_IS_WIDE[e] = (kind == "gap_wide")
  OUT_EDGES[fIdx][#OUT_EDGES[fIdx] + 1] = e
  IN_EDGES[tIdx][#IN_EDGES[tIdx] + 1] = e
end

do
  for i = 1, RAMP_PORTAL_COUNT do
    local r = RAMP_PORTALS[i]
    register_portal_edge("ramp", r, r.lowPlatformId, r.highPlatformId, r.lowAnchorX, r.lowAnchorZ, r.highAnchorX, r.highAnchorZ, r.spanDist, 0)
    register_portal_edge("ramp", r, r.highPlatformId, r.lowPlatformId, r.highAnchorX, r.highAnchorZ, r.lowAnchorX, r.lowAnchorZ, r.spanDist, 0)
  end
  for i = 1, CLIMB_PORTAL_COUNT do
    local c = CLIMB_PORTALS[i]
    register_portal_edge("climb", c, c.fromPlatformId, c.toPlatformId, c.entryX, c.entryZ, c.topAnchorX, c.topAnchorZ, 0.0, c.slotIndex)
  end
  for i = 1, DROP_PORTAL_COUNT do
    local d = DROP_PORTALS[i]
    register_portal_edge("drop", d, d.fromPlatformId, d.toPlatformId, d.entryX, d.entryZ, d.landingX, d.landingZ, 0.0, 0)
  end
  do
    local d = L2_WEST_PAD_EXIT_DROP
    register_portal_edge("drop", d, d.fromPlatformId, d.toPlatformId, d.entryX, d.entryZ, d.landingX, d.landingZ, 0.0, 0)
  end
  for i = 1, GAP_PORTAL_COUNT do
    local g = GAP_PORTALS[i]
    register_portal_edge(g.gapKind, g, g.fromPlatformId, g.toPlatformId, g.entryX, g.entryZ, g.landingX, g.landingZ, g.gapSpan, 0)
  end

  local cursor = 0
  for e1 = 1, EDGE_COUNT do
    local midIdx = EDGE_TO_IDX[e1]
    local midPlat = PLATFORM_IDS[midIdx]
    local outs = OUT_EDGES[midIdx]
    NEXT_START[e1] = cursor + 1
    for j = 1, #outs do
      local e2 = outs[j]
      if not (EDGE_TO_IDX[e2] == EDGE_FROM_IDX[e1] and EDGE_PORTAL[e2] == EDGE_PORTAL[e1]) then
        cursor = cursor + 1
        NEXT_EDGE[cursor] = e2
        NEXT_WALK_DIST[cursor] = estimate_platform_dist(
          midPlat, EDGE_EXIT_X[e1], EDGE_EXIT_Z[e1], EDGE_ENTRY_X[e2], EDGE_ENTRY_Z[e2]
        )
      end
    end
    NEXT_END[e1] = cursor
  end
end

local function resolve_gap_mode(allowNarrowGap, allowWideGap)
  if allowNarrowGap then
    return allowWideGap and 4 or 2
  end
  return allowWideGap and 3 or 1
end

-- 离线预编译 4 种跨隙能力模式下的 12x12 平台可达性真值表（严格遵守单路径至多 1 次 8m 宽断隙约束）
local REACHABLE_MATRIX = {}
do
  local modeNarrow = { false, true, false, true }
  local modeWide = { false, false, true, true }
  for m = 1, 4 do
    local allowN = modeNarrow[m]
    local allowW = modeWide[m]
    local mat = {}
    REACHABLE_MATRIX[m] = mat
    for src = 1, PLATFORM_COUNT do
      local row = {}
      mat[src] = row
      for dst = 1, PLATFORM_COUNT do
        row[dst] = (src == dst)
      end
      local reach0 = {}
      local reach1 = {}
      for p = 1, PLATFORM_COUNT do
        reach0[p] = (p == src)
        reach1[p] = false
      end
      for _ = 1, PLATFORM_COUNT do
        local changed = false
        for e = 1, EDGE_COUNT do
          local u = EDGE_FROM_IDX[e]
          local v = EDGE_TO_IDX[e]
          if EDGE_IS_WIDE[e] then
            if allowW and reach0[u] and not reach1[v] then
              reach1[v] = true
              changed = true
            end
          elseif (not EDGE_IS_NARROW[e]) or allowN then
            if reach0[u] and not reach0[v] then
              reach0[v] = true
              changed = true
            end
            if allowW and reach1[u] and not reach1[v] then
              reach1[v] = true
              changed = true
            end
          end
        end
        if not changed then
          break
        end
      end
      for dst = 1, PLATFORM_COUNT do
        if reach0[dst] or reach1[dst] then
          row[dst] = true
        end
      end
    end
  end
end

---O(1) 零分配判定从 fromPlatId 到 toPlatId 在给定窄/宽断隙能力下是否静态拓扑可达。
function SpatialTopology.is_platform_reachable(fromPlatId, toPlatId, allowNarrowGap, allowWideGap)
  if fromPlatId == toPlatId then
    return true
  end
  local fIdx = PLATFORM_INDEX[fromPlatId]
  local tIdx = PLATFORM_INDEX[toPlatId]
  if not fIdx or not tIdx then
    return false
  end
  return REACHABLE_MATRIX[resolve_gap_mode(allowNarrowGap, allowWideGap)][fIdx][tIdx] == true
end

-- 模块级零分配单源链式最短路惰性缓存与松弛缓冲（供单次查询与 AiPerception 同帧批量评估共享）
local ssEdgeAllowed, ssEdgeCost = {}, {}
local ssCost0, ssCost1 = {}, {}
local ssActiveCurr, ssActiveNext, ssInNext = {}, {}, {}
local ssBestExitCost, ssBestFirstEdge = {}, {}
local ssTouched, ssTouchedFlag = {}, {}
local tmpEmCount, tmpEmK, tmpEmC = {}, {}, {}
for e = 1, EDGE_COUNT do
  ssEdgeAllowed[e], ssEdgeCost[e] = false, 0.0
  ssCost0[e], ssCost1[e] = ROUTE_INF, ROUTE_INF
  ssInNext[e], ssTouchedFlag[e], tmpEmCount[e] = false, false, 0
  ssBestExitCost[e], ssBestFirstEdge[e] = ROUTE_INF, 0
end

local MAX_CHAIN_CACHE_SIZE = 2048
local chainCache, chainCacheCount = {}, 0
local slowChainCache, slowChainCount = {}, 0
local fastKeyMap, nextCacheEvict = {}, 1

local function alloc_chain_slot()
  if chainCacheCount < MAX_CHAIN_CACHE_SIZE then
    chainCacheCount = chainCacheCount + 1
    local fromReady = {}
    for p = 1, PLATFORM_COUNT do fromReady[p] = false end
    local sl = {
      valid = false, baseKey = nil, mode = 0, invSpeed = 0.0, fastKey = false,
      congThresh = 2, congPenalty = 18.0, congSig = 0,
      slotSig = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
      fromReady = fromReady, fromData = {},
    }
    chainCache[chainCacheCount] = sl
    return sl
  end
  local sl = chainCache[nextCacheEvict]
  nextCacheEvict = (nextCacheEvict < MAX_CHAIN_CACHE_SIZE) and (nextCacheEvict + 1) or 1
  if sl.baseKey ~= nil then
    local sub = fastKeyMap[sl.baseKey]
    if sub and sub[sl.congSig] == sl then sub[sl.congSig] = nil end
  end
  return sl
end

local function build_chain_for_source(slot, fromIdx)
  local invSpeed, mode = slot.invSpeed, slot.mode
  local allowN, allowW = (mode == 2 or mode == 4), (mode == 3 or mode == 4)
  local sig = slot.slotSig
  local dropFixedCost = DROP_COMMIT_SPAN_M * invSpeed + DROP_GRAVITY_FIXED_SEC
  local narrowGapCost = NARROW_GAP_APPROACH_M * invSpeed + NARROW_GAP_FIXED_SEC
  local wideGapCost = WIDE_GAP_APPROACH_M * invSpeed + WIDE_GAP_FIXED_SEC
  for e = 1, EDGE_COUNT do
    tmpEmCount[e] = 0
    local kind = EDGE_KIND[e]
    if kind == "ramp" then
      ssEdgeAllowed[e], ssEdgeCost[e] = true, EDGE_SPAN_DIST[e] * invSpeed
    elseif kind == "drop" then
      ssEdgeAllowed[e], ssEdgeCost[e] = true, dropFixedCost
    elseif kind == "climb" then
      local sc = sig[EDGE_CLIMB_SLOT[e]]
      ssEdgeAllowed[e], ssEdgeCost[e] = (sc >= 0.0), (sc >= 0.0 and sc or 0.0)
    elseif kind == "gap_narrow" then
      ssEdgeAllowed[e], ssEdgeCost[e] = allowN, narrowGapCost
    else
      ssEdgeAllowed[e], ssEdgeCost[e] = allowW, wideGapCost
    end
  end

  local firstOuts = OUT_EDGES[fromIdx]
  for k = 1, #firstOuts do
    local eFirst = firstOuts[k]
    if ssEdgeAllowed[eFirst] then
      if EDGE_IS_WIDE[eFirst] then ssCost1[eFirst] = ssEdgeCost[eFirst] else ssCost0[eFirst] = ssEdgeCost[eFirst] end
      ssTouched[1], ssTouchedFlag[eFirst], ssActiveCurr[1] = eFirst, true, eFirst
      local touchedCount, currCount = 1, 1
      for _ = 1, 5 do
        if currCount == 0 then break end
        local nextCount = 0
        for i = 1, currCount do
          local e1 = ssActiveCurr[i]
          local c0, c1 = ssCost0[e1], ssCost1[e1]
          for adj = NEXT_START[e1], NEXT_END[e1] do
            local e2 = NEXT_EDGE[adj]
            if ssEdgeAllowed[e2] then
              local toNotSrc = (EDGE_TO_IDX[e2] ~= fromIdx)
              if toNotSrc or (allowW and c1 < ROUTE_INF) then
                local stepCost = NEXT_WALK_DIST[adj] * invSpeed + ssEdgeCost[e2]
                local improved = false
                if EDGE_IS_WIDE[e2] then
                  if toNotSrc and c0 < ROUTE_INF and (c0 + stepCost) < ssCost1[e2] then
                    ssCost1[e2], improved = c0 + stepCost, true
                  end
                else
                  if toNotSrc and c0 < ROUTE_INF and (c0 + stepCost) < ssCost0[e2] then
                    ssCost0[e2], improved = c0 + stepCost, true
                  end
                  if allowW and c1 < ROUTE_INF and (c1 + stepCost) < ssCost1[e2] then
                    ssCost1[e2], improved = c1 + stepCost, true
                  end
                end
                if improved then
                  if not ssTouchedFlag[e2] then
                    ssTouchedFlag[e2], touchedCount = true, touchedCount + 1
                    ssTouched[touchedCount] = e2
                  end
                  if not ssInNext[e2] then
                    ssInNext[e2], nextCount = true, nextCount + 1
                    ssActiveNext[nextCount] = e2
                  end
                end
              end
            end
          end
        end
        for i = 1, nextCount do
          local e2 = ssActiveNext[i]
          ssActiveCurr[i], ssInNext[e2] = e2, false
        end
        currCount = nextCount
      end
      for t = 1, touchedCount do
        local em = ssTouched[t]
        local c = ssCost0[em]
        if allowW and ssCost1[em] < c then c = ssCost1[em] end
        ssCost0[em], ssCost1[em], ssTouchedFlag[em] = ROUTE_INF, ROUTE_INF, false
        if c < ROUTE_INF then
          local cnt = tmpEmCount[em] + 1
          tmpEmCount[em] = cnt
          local sIdx = (em - 1) * 16 + cnt
          tmpEmK[sIdx], tmpEmC[sIdx] = k, c
        end
      end
    end
  end

  local fd = slot.fromData[fromIdx]
  if not fd then
    fd = { spStart = {}, spEnd = {}, spK = {}, spEdge = {}, spC = {}, minChain = {} }
    slot.fromData[fromIdx] = fd
  end
  local spStart, spEnd, spK, spEdge, spC, minChain = fd.spStart, fd.spEnd, fd.spK, fd.spEdge, fd.spC, fd.minChain
  for p = 1, PLATFORM_COUNT do minChain[p] = ROUTE_INF end
  local cur = 0
  for em = 1, EDGE_COUNT do
    spStart[em] = cur + 1
    local cnt = tmpEmCount[em]
    if cnt > 0 then
      local base, toP = (em - 1) * 16, EDGE_TO_IDX[em]
      for j = 1, cnt do
        local k, c = tmpEmK[base + j], tmpEmC[base + j]
        cur = cur + 1
        spK[cur], spEdge[cur], spC[cur] = k, firstOuts[k], c
        if c < minChain[toP] then minChain[toP] = c end
      end
    end
    spEnd[em] = cur
  end
  slot.fromReady[fromIdx] = true
end

local ssFromPlat, ssFromIdx = "plat_l0", 1
local ssSx, ssSz = -99999.0, -99999.0
local ssInvSpeed, ssMode, ssValid = 1.0 / 6.0, 1, false
local ssFastKey, ssClimbExtra, ssCongThresh, ssCongPenalty, ssCongSig = false, 0.0, 2, 18.0, 0
local ssCurSlot, ssCurFromData = nil, nil
local ssFirstWalk, ssWalkReady, ssMinFirstWalk = {}, false, 0.0
local ssToReadyGen, ssQueryGen = {}, 0
local ssMinExitCost = {}
local ssSlotSig = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
local tmpSlotCost = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }

---初始化零分配单源跨层/跨隙拓扑松弛上下文（单路径至多消耗 1 次 8.0m 宽断隙传送符）。
function SpatialTopology.begin_single_source_query(
  sx, sy, sz, activeClimbersBySlot, blacklistUntilBySlot, now, walkSpeed,
  congestionThreshold, congestionPenaltySec, climbExtraCostSec, allowNarrowGap, allowWideGap, fromPlatHint
)
  local rawSpeed = (walkSpeed and walkSpeed > 0.5) and walkSpeed or 6.0
  local speedBins = math.floor(rawSpeed * 10.0 + 0.5)
  local speed = speedBins * 0.1
  local invSpeed = 1.0 / speed
  local nowTime = now or 0.0
  local congThresh = congestionThreshold or 2
  local congPenalty = congestionPenaltySec or 18.0
  local rawExtra = climbExtraCostSec or 0.0
  local extraBins = math.floor(rawExtra * 20.0 + 0.5)
  local climbExtra = extraBins * 0.05
  local mode = resolve_gap_mode(allowNarrowGap == true, allowWideGap == true)
  local fromPlat = fromPlatHint or SpatialTopology.resolve_platform_id(sx, sy, sz)
  local fromIdx = PLATFORM_INDEX[fromPlat] or 1

  local useFast = true
  local congSig = 0
  if blacklistUntilBySlot or activeClimbersBySlot then
    for s = 1, CLIMB_PORTAL_COUNT do
      if blacklistUntilBySlot and (blacklistUntilBySlot[s] or 0.0) > nowTime then
        congSig = congSig * 4 + 3
      elseif activeClimbersBySlot then
        local ac = activeClimbersBySlot[s] or 0
        if ac >= congThresh then
          local over = ac - congThresh + 1
          if over > 2 then over = 2 end
          congSig = congSig * 4 + over
        else
          congSig = congSig * 4
        end
      else
        congSig = congSig * 4
      end
    end
  end

  local hitSlot, baseKey = nil, nil
  if useFast then
    if ssValid and ssFastKey and fromIdx == ssFromIdx and sx == ssSx and sz == ssSz
      and invSpeed == ssInvSpeed and mode == ssMode and climbExtra == ssClimbExtra
      and congThresh == ssCongThresh and congPenalty == ssCongPenalty and congSig == ssCongSig
    then
      return fromPlat
    end
    baseKey = (mode * 16384 + speedBins) * 64 + extraBins
    local sub = fastKeyMap[baseKey]
    local cand = sub and sub[congSig]
    if cand and cand.valid and cand.fastKey and cand.congThresh == congThresh and cand.congPenalty == congPenalty then
      hitSlot = cand
    end
  else
    local sameSlots = (not ssFastKey)
    for s = 1, CLIMB_PORTAL_COUNT do
      local blockedUntil = blacklistUntilBySlot and blacklistUntilBySlot[s] or 0.0
      local c = (blockedUntil <= nowTime)
        and compute_climb_portal_cost(CLIMB_PORTALS[s], invSpeed, activeClimbersBySlot, congThresh, congPenalty, climbExtra)
        or -1.0
      tmpSlotCost[s] = c
      if c ~= ssSlotSig[s] then sameSlots = false end
    end
    if ssValid and sameSlots and fromIdx == ssFromIdx and sx == ssSx and sz == ssSz and invSpeed == ssInvSpeed and mode == ssMode then
      return fromPlat
    end
    for s = 1, CLIMB_PORTAL_COUNT do ssSlotSig[s] = tmpSlotCost[s] end
    for pos = 1, slowChainCount do
      local sl = slowChainCache[pos]
      if sl.valid and (not sl.fastKey) and sl.mode == mode and sl.invSpeed == invSpeed then
        local sig, ok = sl.slotSig, true
        for s = 1, CLIMB_PORTAL_COUNT do
          if sig[s] ~= tmpSlotCost[s] then ok = false; break end
        end
        if ok then hitSlot = sl; break end
      end
    end
  end

  if not hitSlot then
    hitSlot = alloc_chain_slot()
    hitSlot.valid, hitSlot.mode, hitSlot.invSpeed, hitSlot.fastKey = true, mode, invSpeed, useFast
    hitSlot.baseKey, hitSlot.congThresh, hitSlot.congPenalty, hitSlot.congSig = baseKey, congThresh, congPenalty, congSig
    if useFast then
      local sub = fastKeyMap[baseKey]
      if not sub then sub = {}; fastKeyMap[baseKey] = sub end
      sub[congSig] = hitSlot
      for s = 1, CLIMB_PORTAL_COUNT do
        local blockedUntil = blacklistUntilBySlot and blacklistUntilBySlot[s] or 0.0
        hitSlot.slotSig[s] = (blockedUntil <= nowTime)
          and compute_climb_portal_cost(CLIMB_PORTALS[s], invSpeed, activeClimbersBySlot, congThresh, congPenalty, climbExtra)
          or -1.0
      end
    else
      if slowChainCount < 32 then slowChainCount = slowChainCount + 1; slowChainCache[slowChainCount] = hitSlot
      else slowChainCache[(nextCacheEvict % 32) + 1] = hitSlot end
      for s = 1, CLIMB_PORTAL_COUNT do hitSlot.slotSig[s] = tmpSlotCost[s] end
    end
    for p = 1, PLATFORM_COUNT do hitSlot.fromReady[p] = false end
  end

  if not hitSlot.fromReady[fromIdx] then
    build_chain_for_source(hitSlot, fromIdx)
  end
  ssValid, ssFastKey, ssFromPlat, ssFromIdx, ssSx, ssSz, ssInvSpeed, ssMode = true, useFast, fromPlat, fromIdx, sx, sz, invSpeed, mode
  ssClimbExtra, ssCongThresh, ssCongPenalty, ssCongSig = climbExtra, congThresh, congPenalty, congSig
  ssCurSlot, ssCurFromData = hitSlot, hitSlot.fromData[fromIdx]
  ssWalkReady = false
  ssQueryGen = ssQueryGen + 1
  return fromPlat
end

---在已初始化的单源松弛上下文上零分配查询目标点 (tx, ty, tz) 的最优首跳门户与总耗时。
function SpatialTopology.query_single_source_target(tx, ty, tz, toPlatHint, maxCostSec)
  local toPlat = toPlatHint or SpatialTopology.resolve_platform_id(tx, ty, tz)
  if toPlat == ssFromPlat then
    local tot = estimate_platform_dist(ssFromPlat, ssSx, ssSz, tx, tz) * ssInvSpeed
    if maxCostSec and tot >= maxCostSec then return nil, nil, nil, nil, nil, nil, nil end
    return "same", nil, tx, tz, tx, tz, tot
  end
  local toIdx = PLATFORM_INDEX[toPlat]
  if not toIdx or not REACHABLE_MATRIX[ssMode][ssFromIdx][toIdx] then
    return nil, nil, nil, nil, nil, nil, nil
  end
  local bestTotal = (maxCostSec and maxCostSec < ROUTE_INF) and maxCostSec or ROUTE_INF
  local fd = ssCurFromData
  if fd.minChain[toIdx] >= bestTotal then
    return nil, nil, nil, nil, nil, nil, nil
  end
  if not ssWalkReady then
    local firstOuts = OUT_EDGES[ssFromIdx]
    local fromIsL0, invS = (ssFromIdx == 1), ssInvSpeed
    local minW = ROUTE_INF
    for k = 1, #firstOuts do
      local e = firstOuts[k]
      local w
      if fromIsL0 then
        local dx, dz = EDGE_ENTRY_X[e] - ssSx, EDGE_ENTRY_Z[e] - ssSz
        w = sqrt(dx * dx + dz * dz) * invS
      else
        w = estimate_platform_dist(ssFromPlat, ssSx, ssSz, EDGE_ENTRY_X[e], EDGE_ENTRY_Z[e]) * invS
      end
      ssFirstWalk[k] = w
      if w < minW then minW = w end
    end
    ssMinFirstWalk, ssWalkReady = minW, true
  end
  if (ssMinFirstWalk + fd.minChain[toIdx]) >= bestTotal then
    return nil, nil, nil, nil, nil, nil, nil
  end
  local ins = IN_EDGES[toIdx]
  if ssToReadyGen[toIdx] ~= ssQueryGen then
    local spStart, spEnd, spK, spEdge, spC = fd.spStart, fd.spEnd, fd.spK, fd.spEdge, fd.spC
    local minExit = ROUTE_INF
    for i = 1, #ins do
      local em = ins[i]
      local bestE, bestC = 0, ROUTE_INF
      for idx = spStart[em], spEnd[em] do
        local tot = ssFirstWalk[spK[idx]] + spC[idx]
        if tot < bestC then bestC, bestE = tot, spEdge[idx] end
      end
      ssBestExitCost[em], ssBestFirstEdge[em] = bestC, bestE
      if bestC < minExit then minExit = bestC end
    end
    ssMinExitCost[toIdx], ssToReadyGen[toIdx] = minExit, ssQueryGen
  end
  if ssMinExitCost[toIdx] >= bestTotal then
    return nil, nil, nil, nil, nil, nil, nil
  end

  local bestFirst = 0
  local invSpd = ssInvSpeed
  if toIdx == 1 then
    for i = 1, #ins do
      local em = ins[i]
      local exitCost = ssBestExitCost[em]
      if exitCost < bestTotal then
        local dx, dz = tx - EDGE_EXIT_X[em], tz - EDGE_EXIT_Z[em]
        local total = exitCost + sqrt(dx * dx + dz * dz) * invSpd
        if total < bestTotal then
          bestTotal = total
          bestFirst = ssBestFirstEdge[em]
        end
      end
    end
  else
    for i = 1, #ins do
      local em = ins[i]
      local exitCost = ssBestExitCost[em]
      if exitCost < bestTotal then
        local total = exitCost
          + estimate_platform_dist(toPlat, EDGE_EXIT_X[em], EDGE_EXIT_Z[em], tx, tz) * invSpd
        if total < bestTotal then
          bestTotal = total
          bestFirst = ssBestFirstEdge[em]
        end
      end
    end
  end

  if bestFirst == 0 then
    return nil, nil, nil, nil, nil, nil, nil
  end
  return EDGE_KIND[bestFirst],
    EDGE_PORTAL[bestFirst],
    EDGE_ENTRY_X[bestFirst],
    EDGE_ENTRY_Z[bestFirst],
    EDGE_EXIT_X[bestFirst],
    EDGE_EXIT_Z[bestFirst],
    bestTotal
end

---零分配跨层/跨隙下一跳查询：结合 10 组攀爬墙、7 处宽坡、16+1 处跳落口与 10 处窄/宽断隙门户，
---返回最优下一跳：portalKind ("same" | "climb" | "ramp" | "drop" | "gap_narrow" | "gap_wide" | nil), portal, entryX, entryZ, exitX, exitZ, totalCostSec。
function SpatialTopology.query_cross_layer_next_hop(
  sx,
  sy,
  sz,
  tx,
  ty,
  tz,
  activeClimbersBySlot,
  blacklistUntilBySlot,
  now,
  walkSpeed,
  congestionThreshold,
  congestionPenaltySec,
  climbExtraCostSec,
  allowNarrowGap,
  allowWideGap
)
  local fromPlat = SpatialTopology.resolve_platform_id(sx, sy, sz)
  local toPlat = SpatialTopology.resolve_platform_id(tx, ty, tz)
  if fromPlat == toPlat then
    local speed = (walkSpeed and walkSpeed > 0.5) and walkSpeed or 6.0
    local d = estimate_platform_dist(fromPlat, sx, sz, tx, tz)
    return "same", nil, tx, tz, tx, tz, d / speed
  end
  if not SpatialTopology.is_platform_reachable(fromPlat, toPlat, allowNarrowGap, allowWideGap) then
    return nil, nil, nil, nil, nil, nil, nil
  end
  SpatialTopology.begin_single_source_query(
    sx,
    sy,
    sz,
    activeClimbersBySlot,
    blacklistUntilBySlot,
    now,
    walkSpeed,
    congestionThreshold,
    congestionPenaltySec,
    climbExtraCostSec,
    allowNarrowGap,
    allowWideGap,
    fromPlat
  )
  return SpatialTopology.query_single_source_target(tx, ty, tz, toPlat)
end

return SpatialTopology
