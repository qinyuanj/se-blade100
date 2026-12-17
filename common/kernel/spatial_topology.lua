-- 编辑器场景树与引擎物理硬约束（本文件为几何拓扑单一真源，改场景几何须同步更新本表）：
-- 1. 物理与渲染隔离：Arena_Physics 仅承载碰撞/承重/攀爬（Visible=false）；Arena_Visual 仅渲染（CanCollide=false, Climbable=false）。
-- 2. 攀爬墙禁静态优化：Arena_Physics 中全部 20 个 Climbable=true 节点（10 组 *_Step1 / *_Wall2）必须保持
--    IsStaticOptimization=false（CanCollide=true, CanQuery=true, BodyType=Static），否则运行时退化为无 Unit 静态体导致无法攀爬。
local SpatialTopology = {}

local abs = math.abs
local min = math.min
local max = math.max
local sqrt = math.sqrt
local cos = math.cos
local sin = math.sin
local TWO_PI = math.pi * 2.0

local EPS = 1e-6
local RAY_EPS = 1e-9
-- SE 物理胶囊站立在地板表面（如 L1=3.6m / L2=7.2m / L0=0.0m）时脚底坐标存在 ~0.01m 接地皮肤下沉（实测 3.589~3.593m）；
-- 2D 障碍与点位阻挡统一上移 0.08m 至脚踝探测平面，消除底层承重墩顶面误遮挡并防止本层立柱底面漏检。
local FLOOR_SURFACE_TOL = 0.08
SpatialTopology.FLOOR_SURFACE_TOL = FLOOR_SURFACE_TOL

local function clamp01(r)
  if r == nil or r < 0.0 then
    return 0.0
  end
  if r >= 1.0 then
    return 1.0 - 1e-12
  end
  return r
end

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
SpatialTopology.NARROW_GAP_TAKEOFF_MAX_DIST = 0.85
SpatialTopology.WIDE_GAP_TAKEOFF_MIN_DIST = 0.40
SpatialTopology.WIDE_GAP_TAKEOFF_MAX_DIST = 1.50

SpatialTopology.FLOOR_LEVELS = {
  SpatialTopology.L0_Y,
  SpatialTopology.L1_Y,
  SpatialTopology.L2_Y,
}

local L0_L1_MID = (SpatialTopology.L0_Y + SpatialTopology.L1_Y) * 0.5
local L1_L2_MID = (SpatialTopology.L1_Y + SpatialTopology.L2_Y) * 0.5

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

SpatialTopology.RAMP_ENTRIES = {
  { id = "main_east_ramp", x = 35.5, z = 0.0, zone = "main_quad" },
  { id = "main_west_ramp", x = -35.5, z = 0.0, zone = "main_quad" },
  { id = "ne_south_ramp", x = 54.0, z = -33.5, zone = "ne_quad" },
  { id = "nw_east_ramp", x = -30.5, z = -54.0, zone = "nw_quad" },
  { id = "se_west_ramp", x = 33.0, z = 61.5, zone = "se_quad" },
  { id = "sw_east_ramp", x = -31.0, z = 54.0, zone = "sw_quad" },
}

SpatialTopology.FLOOR_SUPPORTS = {
  L1 = {
    { id = "main_l1_n", minX = -26.0, maxX = 26.0, minZ = -26.0, maxZ = -18.0, platformId = "plat_main_l1" },
    { id = "main_l1_s", minX = -26.0, maxX = 26.0, minZ = 18.0, maxZ = 26.0, platformId = "plat_main_l1" },
    { id = "main_l1_w", minX = -26.0, maxX = -18.0, minZ = -18.0, maxZ = 18.0, platformId = "plat_main_l1" },
    { id = "main_l1_e", minX = 18.0, maxX = 26.0, minZ = -18.0, maxZ = 18.0, platformId = "plat_main_l1" },
    { id = "main_l1_link_n", minX = -3.0, maxX = 3.0, minZ = -18.0, maxZ = -10.0, platformId = "plat_main_l1" },
    { id = "main_l1_link_s", minX = -3.0, maxX = 3.0, minZ = 10.0, maxZ = 18.0, platformId = "plat_main_l1" },
    { id = "ne_l1", minX = 41.0, maxX = 67.0, minZ = -65.0, maxZ = -43.0, platformId = "plat_ne_l1" },
    { id = "nw_l1_ew", minX = -68.0, maxX = -40.0, minZ = -58.0, maxZ = -50.0, platformId = "plat_nw_l1" },
    { id = "nw_l1_ns_n", minX = -58.0, maxX = -50.0, minZ = -68.0, maxZ = -58.0, platformId = "plat_nw_l1" },
    { id = "nw_l1_ns_s", minX = -58.0, maxX = -50.0, minZ = -50.0, maxZ = -40.0, platformId = "plat_nw_l1" },
    { id = "se_l1_east", minX = 57.5, maxX = 65.5, minZ = 42.5, maxZ = 65.5, platformId = "plat_se_l1" },
    { id = "se_l1_south", minX = 42.5, maxX = 57.5, minZ = 57.5, maxZ = 65.5, platformId = "plat_se_l1" },
    { id = "sw_island_east", minX = -46.5, maxX = -40.5, minZ = 51.0, maxZ = 57.0, platformId = "plat_sw_east" },
    { id = "sw_island_center", minX = -57.0, maxX = -51.0, minZ = 51.0, maxZ = 57.0, platformId = "plat_sw_center" },
    { id = "sw_island_north", minX = -53.0, maxX = -47.0, minZ = 40.5, maxZ = 46.5, platformId = "plat_sw_north" },
    { id = "sw_island_nw", minX = -67.0, maxX = -61.0, minZ = 41.0, maxZ = 47.0, platformId = "plat_sw_nw" },
    { id = "sw_island_south", minX = -57.0, maxX = -51.0, minZ = 65.0, maxZ = 70.0, platformId = "plat_sw_south" },
  },
  L2 = {
    { id = "main_l2_throne", minX = -7.0, maxX = 7.0, minZ = -7.0, maxZ = 7.0, platformId = "plat_l2_throne" },
    { id = "main_l2_west_pad", minX = -22.0, maxX = -15.0, minZ = -5.0, maxZ = 5.0, platformId = "plat_l2_west_pad" },
  },
}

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
for i = 1, DROP_PORTAL_COUNT do
  DROP_PORTALS[i].slotIndex = i
end

SpatialTopology.GAP_PORTALS = {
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

SpatialTopology.GUARDRAIL_SEGMENTS = {
  { layer = 1, axis = "x", coord = -26.0, min = -26.0, max = -18.0, inNx = 0.0, inNz = 1.0 },
  { layer = 1, axis = "x", coord = -26.0, min = -10.0, max = -3.0, inNx = 0.0, inNz = 1.0 },
  { layer = 1, axis = "x", coord = -26.0, min = 3.0, max = 10.0, inNx = 0.0, inNz = 1.0 },
  { layer = 1, axis = "x", coord = -26.0, min = 18.0, max = 26.0, inNx = 0.0, inNz = 1.0 },
  { layer = 1, axis = "x", coord = 26.0, min = -26.0, max = -18.0, inNx = 0.0, inNz = -1.0 },
  { layer = 1, axis = "x", coord = 26.0, min = -10.0, max = -3.0, inNx = 0.0, inNz = -1.0 },
  { layer = 1, axis = "x", coord = 26.0, min = 3.0, max = 10.0, inNx = 0.0, inNz = -1.0 },
  { layer = 1, axis = "x", coord = 26.0, min = 18.0, max = 26.0, inNx = 0.0, inNz = -1.0 },
  { layer = 1, axis = "z", coord = -26.0, min = -26.0, max = -18.0, inNx = 1.0, inNz = 0.0 },
  { layer = 1, axis = "z", coord = -26.0, min = -10.0, max = -4.0, inNx = 1.0, inNz = 0.0 },
  { layer = 1, axis = "z", coord = -26.0, min = 4.0, max = 10.0, inNx = 1.0, inNz = 0.0 },
  { layer = 1, axis = "z", coord = -26.0, min = 18.0, max = 26.0, inNx = 1.0, inNz = 0.0 },
  { layer = 1, axis = "z", coord = 26.0, min = -26.0, max = -18.0, inNx = -1.0, inNz = 0.0 },
  { layer = 1, axis = "z", coord = 26.0, min = -10.0, max = -4.0, inNx = -1.0, inNz = 0.0 },
  { layer = 1, axis = "z", coord = 26.0, min = 4.0, max = 10.0, inNx = -1.0, inNz = 0.0 },
  { layer = 1, axis = "z", coord = 26.0, min = 18.0, max = 26.0, inNx = -1.0, inNz = 0.0 },
  { layer = 1, axis = "x", coord = -65.0, min = 41.0, max = 50.0, inNx = 0.0, inNz = 1.0 },
  { layer = 1, axis = "x", coord = -65.0, min = 58.0, max = 67.0, inNx = 0.0, inNz = 1.0 },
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

        for g = 1, #rails do
          local rl = rails[g]
          if rl.layer == layerIdx and rl.axis == ed.axis
            and abs(rl.coord - ed.coord) < 0.05
            and rl.inNx == ed.inNx and rl.inNz == ed.inNz
          then
            spans = subtract_interval(spans, rl.min, rl.max)
          end
        end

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

        for cp = 1, CLIMB_PORTAL_COUNT do
          local climb = CLIMB_PORTALS[cp]
          if abs(climb.baseY - floorY) < 0.1
            and climb.widthAxis == ed.axis
            and abs(climb.outerCoord - ed.coord) < 0.05
            and climb.normalX == -ed.inNx
            and climb.normalZ == -ed.inNz
          then
            spans = subtract_interval(spans, climb.minLateral, climb.maxLateral)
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

SpatialTopology.OBSTACLES = {
  {
    id = "central_core",
    zone = "main_quad",
    minX = -6.0, maxX = 6.0,
    minY = 0.0, maxY = 3.6,
    minZ = -6.0, maxZ = 6.0,
    occludesCombat = true,
  },

  {
    id = "ne_core",
    zone = "ne_quad",
    minX = 49.0, maxX = 59.0,
    minY = 0.0, maxY = 3.6,
    minZ = -59.0, maxZ = -49.0,
    occludesCombat = true,
  },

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

  {
    id = "sw_pier_c",
    zone = "sw_quad",
    minX = -55.5, maxX = -52.5,
    minY = 0.0, maxY = 3.6,
    minZ = 52.5, maxZ = 55.5,
    occludesCombat = true,
  },

  -- 8 根 L0 支撑柱（y ∈ [0.0, 3.2]）
  {
    id = "l1_pillar_nw",
    zone = "main_quad",
    minX = -25.5, maxX = -23.5,
    minY = 0.0, maxY = 3.2,
    minZ = -25.5, maxZ = -23.5,
    occludesCombat = true,
  },
  {
    id = "l1_pillar_ne",
    zone = "main_quad",
    minX = 23.5, maxX = 25.5,
    minY = 0.0, maxY = 3.2,
    minZ = -25.5, maxZ = -23.5,
    occludesCombat = true,
  },
  {
    id = "l1_pillar_sw",
    zone = "main_quad",
    minX = -25.5, maxX = -23.5,
    minY = 0.0, maxY = 3.2,
    minZ = 23.5, maxZ = 25.5,
    occludesCombat = true,
  },
  {
    id = "l1_pillar_se",
    zone = "main_quad",
    minX = 23.5, maxX = 25.5,
    minY = 0.0, maxY = 3.2,
    minZ = 23.5, maxZ = 25.5,
    occludesCombat = true,
  },
  {
    id = "ne_pillar_nw",
    zone = "ne_quad",
    minX = 41.5, maxX = 43.5,
    minY = 0.0, maxY = 3.2,
    minZ = -64.5, maxZ = -62.5,
    occludesCombat = true,
  },
  {
    id = "ne_pillar_ne",
    zone = "ne_quad",
    minX = 64.5, maxX = 66.5,
    minY = 0.0, maxY = 3.2,
    minZ = -64.5, maxZ = -62.5,
    occludesCombat = true,
  },
  {
    id = "ne_pillar_sw",
    zone = "ne_quad",
    minX = 41.5, maxX = 43.5,
    minY = 0.0, maxY = 3.2,
    minZ = -45.5, maxZ = -43.5,
    occludesCombat = true,
  },
  {
    id = "ne_pillar_se",
    zone = "ne_quad",
    minX = 64.5, maxX = 66.5,
    minY = 0.0, maxY = 3.2,
    minZ = -45.5, maxZ = -43.5,
    occludesCombat = true,
  },

  -- 3 根 L1 支撑柱（y ∈ [3.6, 6.8]）
  {
    id = "l2_center_support",
    zone = "main_quad",
    minX = -2.0, maxX = 2.0,
    minY = 3.6, maxY = 6.8,
    minZ = -2.0, maxZ = 2.0,
    occludesCombat = true,
  },
  {
    id = "l2_west_support_n",
    zone = "main_quad",
    minX = -21.75, maxX = -20.25,
    minY = 3.6, maxY = 6.8,
    minZ = -4.75, maxZ = -3.25,
    occludesCombat = true,
  },
  {
    id = "l2_west_support_s",
    zone = "main_quad",
    minX = -21.75, maxX = -20.25,
    minY = 3.6, maxY = 6.8,
    minZ = 3.25, maxZ = 4.75,
    occludesCombat = true,
  },

  -- L2 王座中心立柱（实测碰撞外接 Extent=(2.76,4.44,2.494)，y ∈ [7.2, 11.76]）
  {
    id = "l2_throne_shaft",
    zone = "main_quad",
    minX = -1.38, maxX = 1.38,
    minY = 7.2, maxY = 11.76,
    minZ = -1.25, maxZ = 1.25,
    occludesCombat = true,
  },
}

-- 复活落点专属禁刷投影盒（含 7 个 L0 攀爬台阶 Step1、6 条 L0->L1 实心斜坡、17 块 L1 楼板底座投影）
-- 不加入 OBSTACLES.occludesCombat，避免误拦斜坡与台阶上的正常战斗
SpatialTopology.SPAWN_FORBIDDEN_BOXES = {
  -- 7 个 L0 攀爬台阶 Step1
  { id = "l1_climb_north_step1", kind = "climb_step", minX = -3.0, maxX = 3.0, minZ = -29.0, maxZ = -26.0 },
  { id = "l1_climb_south_step1", kind = "climb_step", minX = -3.0, maxX = 3.0, minZ = 26.0, maxZ = 29.0 },
  { id = "ne_climb_west_step1", kind = "climb_step", minX = 38.0, maxX = 41.0, minZ = -57.0, maxZ = -51.0 },
  { id = "ne_climb_east_step1", kind = "climb_step", minX = 67.0, maxX = 70.0, minZ = -57.0, maxZ = -51.0 },
  { id = "nw_climb_north_step1", kind = "climb_step", minX = -57.0, maxX = -51.0, minZ = -71.0, maxZ = -68.0 },
  { id = "se_climb_north_step1", kind = "climb_step", minX = 58.5, maxX = 64.5, minZ = 39.5, maxZ = 42.5 },
  { id = "sw_climb_north_step1", kind = "climb_step", minX = -53.0, maxX = -47.0, minZ = 37.5, maxZ = 40.5 },

  -- 6 条 L0->L1 实心斜坡（取实测旋转投影与拓扑边界的并集）
  { id = "l1_ramp_east", kind = "ramp", minX = 25.79, maxX = 35.5, minZ = -4.0, maxZ = 4.0 },
  { id = "l1_ramp_west", kind = "ramp", minX = -35.5, maxX = -25.79, minZ = -4.0, maxZ = 4.0 },
  { id = "ne_ramp_south", kind = "ramp", minX = 51.0, maxX = 57.0, minZ = -43.21, maxZ = -33.5 },
  { id = "nw_ramp_east", kind = "ramp", minX = -40.21, maxX = -30.5, minZ = -58.0, maxZ = -50.0 },
  { id = "se_ramp_west", kind = "ramp", minX = 33.0, maxX = 42.71, minZ = 58.5, maxZ = 64.5 },
  { id = "sw_ramp_east", kind = "ramp", minX = -40.71, maxX = -31.0, minZ = 51.0, maxZ = 57.0 },
}
do
  local boxes = SpatialTopology.SPAWN_FORBIDDEN_BOXES
  local l1Supports = SpatialTopology.FLOOR_SUPPORTS.L1
  for i = 1, #l1Supports do
    local rect = l1Supports[i]
    boxes[#boxes + 1] = {
      id = "l1_footprint_" .. rect.id,
      kind = "l1_deck_footprint",
      minX = rect.minX,
      maxX = rect.maxX,
      minZ = rect.minZ,
      maxZ = rect.maxZ,
    }
  end
end

local SPAWN_FORBIDDEN_BOXES = SpatialTopology.SPAWN_FORBIDDEN_BOXES
local SPAWN_FORBIDDEN_COUNT = #SPAWN_FORBIDDEN_BOXES

local FLOOR_SLABS = {}
do
  local thick = SpatialTopology.SLAB_THICKNESS
  local l1Supports = SpatialTopology.FLOOR_SUPPORTS.L1
  for i = 1, #l1Supports do
    local r = l1Supports[i]
    FLOOR_SLABS[#FLOOR_SLABS + 1] = {
      id = r.id,
      layer = 1,
      platformId = r.platformId,
      minX = r.minX,
      maxX = r.maxX,
      minY = SpatialTopology.L1_Y - thick,
      maxY = SpatialTopology.L1_Y,
      minZ = r.minZ,
      maxZ = r.maxZ,
    }
  end
  local l2Supports = SpatialTopology.FLOOR_SUPPORTS.L2
  for i = 1, #l2Supports do
    local r = l2Supports[i]
    FLOOR_SLABS[#FLOOR_SLABS + 1] = {
      id = r.id,
      layer = 2,
      platformId = r.platformId,
      minX = r.minX,
      maxX = r.maxX,
      minY = SpatialTopology.L2_Y - thick,
      maxY = SpatialTopology.L2_Y,
      minZ = r.minZ,
      maxZ = r.maxZ,
    }
  end
end
local FLOOR_SLAB_COUNT = #FLOOR_SLABS
SpatialTopology.FLOOR_SLABS = FLOOR_SLABS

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

local floor = math.floor
local STATIC_GRID_CELL = 10.0
local STATIC_GRID_INV = 1.0 / STATIC_GRID_CELL
local STATIC_GRID_HALF = 100.0
local STATIC_GRID_DIM = 20
local STATIC_GRID_MAX_IDX = STATIC_GRID_DIM - 1
local STATIC_GRID_MAX_PAD = 3.0

local OBS_GRID = {}
local SPAWN_BLOCK_GRID = {}
do
  local function grid_idx(v)
    local idx = floor((v + STATIC_GRID_HALF) * STATIC_GRID_INV)
    if idx < 0 then return 0 end
    if idx > STATIC_GRID_MAX_IDX then return STATIC_GRID_MAX_IDX end
    return idx
  end

  local function insert_box(grid, box)
    local x0 = grid_idx(box.minX - STATIC_GRID_MAX_PAD)
    local x1 = grid_idx(box.maxX + STATIC_GRID_MAX_PAD)
    local z0 = grid_idx(box.minZ - STATIC_GRID_MAX_PAD)
    local z1 = grid_idx(box.maxZ + STATIC_GRID_MAX_PAD)
    for gx = x0, x1 do
      local row = gx * STATIC_GRID_DIM
      for gz = z0, z1 do
        local key = row + gz
        local cell = grid[key]
        if not cell then
          cell = { box }
          grid[key] = cell
        else
          cell[#cell + 1] = box
        end
      end
    end
  end

  local l0ProbeY = SpatialTopology.L0_Y + FLOOR_SURFACE_TOL
  for i = 1, OBSTACLE_COUNT do
    local ob = OBSTACLES[i]
    insert_box(OBS_GRID, ob)
    if l0ProbeY >= (ob.minY - EPS) and l0ProbeY < (ob.maxY - EPS) then
      insert_box(SPAWN_BLOCK_GRID, ob)
    end
  end
  for i = 1, SPAWN_FORBIDDEN_COUNT do
    insert_box(SPAWN_BLOCK_GRID, SPAWN_FORBIDDEN_BOXES[i])
  end
end

SpatialTopology.POI_ANCHORS = {
  L2 = {
    { x = 3.5, y = 7.2, z = -3.5, layer = 2, zone = "main_quad", weight = 3.0, scarce = true },
    { x = -3.5, y = 7.2, z = -3.5, layer = 2, zone = "main_quad", weight = 3.0, scarce = true },
    { x = 3.5, y = 7.2, z = 3.5, layer = 2, zone = "main_quad", weight = 3.0, scarce = true },
  },
  L1 = {
    { x = -22.0, y = 3.6, z = -22.0, layer = 1, zone = "main_quad", weight = 2.0, scarce = false },
    { x = 22.0, y = 3.6, z = -22.0, layer = 1, zone = "main_quad", weight = 2.0, scarce = false },
    { x = -22.0, y = 3.6, z = 22.0, layer = 1, zone = "main_quad", weight = 2.0, scarce = false },
    { x = 22.0, y = 3.6, z = 22.0, layer = 1, zone = "main_quad", weight = 2.0, scarce = false },
    { x = 0.0, y = 3.6, z = -22.0, layer = 1, zone = "main_quad", weight = 2.0, scarce = false },
    { x = 0.0, y = 3.6, z = 22.0, layer = 1, zone = "main_quad", weight = 2.0, scarce = false },
    { x = 54.0, y = 3.6, z = -54.0, layer = 1, zone = "ne_quad", weight = 2.0, scarce = false },
    { x = 44.0, y = 3.6, z = -54.0, layer = 1, zone = "ne_quad", weight = 2.0, scarce = false },
    { x = -54.0, y = 3.6, z = -54.0, layer = 1, zone = "nw_quad", weight = 2.0, scarce = false },
    { x = -44.0, y = 3.6, z = -54.0, layer = 1, zone = "nw_quad", weight = 2.0, scarce = false },
    { x = 61.5, y = 3.6, z = 61.5, layer = 1, zone = "se_quad", weight = 2.0, scarce = false },
    { x = 61.5, y = 3.6, z = 46.5, layer = 1, zone = "se_quad", weight = 2.0, scarce = false },
    { x = -54.0, y = 3.6, z = 54.0, layer = 1, zone = "sw_quad", weight = 2.0, scarce = false },
    { x = -64.0, y = 3.6, z = 44.0, layer = 1, zone = "sw_quad", weight = 2.0, scarce = false },
  },
  L0 = {
    { x = -13.0, y = 0.0, z = 0.0, layer = 0, zone = "main_quad", weight = 1.0, scarce = false },
    { x = 13.0, y = 0.0, z = 0.0, layer = 0, zone = "main_quad", weight = 1.0, scarce = false },
    { x = 0.0, y = 0.0, z = -13.0, layer = 0, zone = "main_quad", weight = 1.0, scarce = false },
    { x = 0.0, y = 0.0, z = 13.0, layer = 0, zone = "main_quad", weight = 1.0, scarce = false },
    { x = 0.0, y = 0.0, z = -45.0, layer = 0, zone = "corridor", weight = 1.0, scarce = false },
    { x = 0.0, y = 0.0, z = 45.0, layer = 0, zone = "corridor", weight = 1.0, scarce = false },
    { x = -45.0, y = 0.0, z = 0.0, layer = 0, zone = "corridor", weight = 1.0, scarce = false },
    { x = 45.0, y = 0.0, z = 0.0, layer = 0, zone = "corridor", weight = 1.0, scarce = false },
    { x = 54.0, y = 0.0, z = -30.0, layer = 0, zone = "ne_quad", weight = 1.0, scarce = false },
    { x = -54.0, y = 0.0, z = -34.0, layer = 0, zone = "nw_quad", weight = 1.0, scarce = false },
    { x = 54.0, y = 0.0, z = 34.0, layer = 0, zone = "se_quad", weight = 1.0, scarce = false },
    { x = -54.0, y = 0.0, z = 34.0, layer = 0, zone = "sw_quad", weight = 1.0, scarce = false },
  },
}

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

function SpatialTopology.sample_outer_ring_xz(u1, u2)
  local u = clamp01(u1)
  local ang = clamp01(u2) * TWO_PI
  local r = sqrt(OUTER_MIN_R_SQ + u * (OUTER_MAX_R_SQ - OUTER_MIN_R_SQ))
  return cos(ang) * r, sin(ang) * r
end

function SpatialTopology.sample_cross_corridor_xz(uAxis, uSign, uLong, uLat)
  local along = CORRIDOR_INNER + clamp01(uLong) * (CORRIDOR_OUTER - CORRIDOR_INNER)
  local sign = (clamp01(uSign) < 0.5) and -1.0 or 1.0
  local lateral = (clamp01(uLat) * 2.0 - 1.0) * CORRIDOR_HALF_WIDTH
  if clamp01(uAxis) < 0.5 then
    return lateral, sign * along
  end
  return sign * along, lateral
end

local L1_SUPPORT_MIN_Y = SpatialTopology.L1_Y - 0.5
local L2_SUPPORT_MIN_Y = SpatialTopology.L2_Y - 0.5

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

function SpatialTopology.is_point_blocked(x, y, z, pad)
  local yy = (y or 0.0) + FLOOR_SURFACE_TOL
  if yy < (OBS_GLOBAL_MIN_Y - EPS) or yy >= (OBS_GLOBAL_MAX_Y - EPS) then
    return false, nil
  end
  local p = pad or 0.0
  if p < 0.0 then
    p = 0.0
  end
  if p <= STATIC_GRID_MAX_PAD and x >= -STATIC_GRID_HALF and x <= STATIC_GRID_HALF
    and z >= -STATIC_GRID_HALF and z <= STATIC_GRID_HALF
  then
    local gx = floor((x + STATIC_GRID_HALF) * STATIC_GRID_INV)
    local gz = floor((z + STATIC_GRID_HALF) * STATIC_GRID_INV)
    if gx > STATIC_GRID_MAX_IDX then gx = STATIC_GRID_MAX_IDX end
    if gz > STATIC_GRID_MAX_IDX then gz = STATIC_GRID_MAX_IDX end
    local cell = OBS_GRID[gx * STATIC_GRID_DIM + gz]
    if not cell then
      return false, nil
    end
    for i = 1, #cell do
      local ob = cell[i]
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

function SpatialTopology.is_spawn_point_blocked(x, z, pad)
  local p = pad or 0.0
  if p < 0.0 then
    p = 0.0
  end
  if p <= STATIC_GRID_MAX_PAD and x >= -STATIC_GRID_HALF and x <= STATIC_GRID_HALF
    and z >= -STATIC_GRID_HALF and z <= STATIC_GRID_HALF
  then
    local gx = floor((x + STATIC_GRID_HALF) * STATIC_GRID_INV)
    local gz = floor((z + STATIC_GRID_HALF) * STATIC_GRID_INV)
    if gx > STATIC_GRID_MAX_IDX then gx = STATIC_GRID_MAX_IDX end
    if gz > STATIC_GRID_MAX_IDX then gz = STATIC_GRID_MAX_IDX end
    local cell = SPAWN_BLOCK_GRID[gx * STATIC_GRID_DIM + gz]
    if not cell then
      return false, nil
    end
    for i = 1, #cell do
      local box = cell[i]
      if x >= (box.minX - p) and x <= (box.maxX + p)
        and z >= (box.minZ - p) and z <= (box.maxZ + p)
      then
        return true, box
      end
    end
    return false, nil
  end
  local blocked, ob = SpatialTopology.is_point_blocked(x, SpatialTopology.L0_Y, z, p)
  if blocked then
    return true, ob
  end
  for i = 1, SPAWN_FORBIDDEN_COUNT do
    local box = SPAWN_FORBIDDEN_BOXES[i]
    if x >= (box.minX - p) and x <= (box.maxX + p)
      and z >= (box.minZ - p) and z <= (box.maxZ + p)
    then
      return true, box
    end
  end
  return false, nil
end

function SpatialTopology.raycast_obstacles_2d(x1, z1, x2, z2, yPlane, pad, combatOnly)
  local yy = (yPlane or 0.0) + FLOOR_SURFACE_TOL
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

      if x1 >= minX and x1 <= maxX and z1 >= minZ and z1 <= maxZ then
        return true, 0.0, 0.0, 0.0, ob
      end

      local tMin = 0.0
      local tMax = 1.0
      local nx = 0.0
      local nz = 0.0
      local possible = true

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

function SpatialTopology.resolve_support_y(x, y, z, margin)
  local m = margin or 0.0
  if m < 0.0 then
    m = 0.0
  end
  local yy = y or 0.0
  local bestY = SpatialTopology.L0_Y
  local maxAcceptY = yy + 0.55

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

  local rampY = SpatialTopology.sample_ramp_y(x, nil, z)
  if rampY ~= nil and rampY <= maxAcceptY and rampY > bestY then
    bestY = rampY
  end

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

local COMBAT_INTERACT_Y_OFFSET = 0.65
local COMBAT_DEFAULT_MAX_HEIGHT_DIFF = 2.5
local COMBAT_CROSS_PLATFORM_MAX_DY = 1.6
-- 同层 2D 脚踝快路径与跨高差 3D 刀面线段的垂直切换阈值：
-- |y2 - y1| <= SAME_PLANE_Y_TOL 走 2D 脚踝平面快路径（以 max(y1, y2) + FLOOR_SURFACE_TOL 为探测高度，
-- 既保证 L1 真实接地 3.59m 与坡顶/接触点 3.44m 交互越过 3.60m 底层承重墩顶面，又继续命中本层立柱底面）；
-- |y2 - y1| > SAME_PLANE_Y_TOL 走 3D 刀面斜线段（脚底 + COMBAT_INTERACT_Y_OFFSET）与静态障碍 AABB 精确求交。
local SAME_PLANE_Y_TOL = 0.15
SpatialTopology.SAME_PLANE_Y_TOL = SAME_PLANE_Y_TOL
local L1_SLAB_CROSS_LOW = SpatialTopology.L1_Y - SpatialTopology.SLAB_THICKNESS - 0.05
local L1_SLAB_CROSS_HIGH = SpatialTopology.L1_Y - 0.25
local L2_SLAB_CROSS_LOW = SpatialTopology.L2_Y - SpatialTopology.SLAB_THICKNESS - 0.05
local L2_SLAB_CROSS_HIGH = SpatialTopology.L2_Y - 0.25

local function clip_segment_axis(origin, delta, minBound, maxBound, tMin, tMax)
  if abs(delta) < RAY_EPS then
    if origin < minBound or origin > maxBound then
      return nil
    end
    return tMin, tMax
  end

  local inv = 1.0 / delta
  local t1 = (minBound - origin) * inv
  local t2 = (maxBound - origin) * inv
  if t1 > t2 then
    t1, t2 = t2, t1
  end
  if t1 > tMin then
    tMin = t1
  end
  if t2 < tMax then
    tMax = t2
  end
  if tMin > tMax then
    return nil
  end
  return tMin, tMax
end

local function segment_hits_aabb_3d(x1, y1, z1, x2, y2, z2, minX, maxX, minY, maxY, minZ, maxZ)
  local tMin = 0.0
  local tMax = 1.0

  tMin, tMax = clip_segment_axis(x1, x2 - x1, minX, maxX, tMin, tMax)
  if tMin == nil then return false end
  tMin, tMax = clip_segment_axis(y1, y2 - y1, minY, maxY, tMin, tMax)
  if tMin == nil then return false end
  tMin, tMax = clip_segment_axis(z1, z2 - z1, minZ, maxZ, tMin, tMax)
  return tMin ~= nil
end

-- 双模战斗线段遮挡判定：
-- 1. 同层/小高差（y2 为空或 |y2 - y1| <= SAME_PLANE_Y_TOL）：走 2D 脚踝平面快路径，
--    取两端较高脚底 max(y1, y2) 叠加 FLOOR_SURFACE_TOL，防止高台接地容差边界跌回下层承重墩顶面下方；
-- 2. 跨高差（|y2 - y1| > SAME_PLANE_Y_TOL）：沿 3D 刀面线段（两端脚底 + COMBAT_INTERACT_Y_OFFSET）与实体障碍 AABB 求交。
function SpatialTopology.segment_occluded_2d(x1, z1, x2, z2, yPlane, y2)
  local y1 = yPlane or 0.0
  if y2 == nil or abs(y2 - y1) <= SAME_PLANE_Y_TOL then
    local yy = (y2 ~= nil and y2 > y1) and y2 or y1
    local hit, _, _, _, ob = SpatialTopology.raycast_obstacles_2d(x1, z1, x2, z2, yy, 0.0, true)
    return hit, ob
  end

  local sy1 = y1 + COMBAT_INTERACT_Y_OFFSET
  local sy2 = y2 + COMBAT_INTERACT_Y_OFFSET
  local segMinY = (sy1 < sy2 and sy1 or sy2)
  local segMaxY = (sy1 > sy2 and sy1 or sy2)
  if segMaxY < (OBS_GLOBAL_MIN_Y - EPS) or segMinY >= (OBS_GLOBAL_MAX_Y - EPS) then
    return false, nil
  end
  local segMinX = (x1 < x2 and x1 or x2)
  local segMaxX = (x1 > x2 and x1 or x2)
  local segMinZ = (z1 < z2 and z1 or z2)
  local segMaxZ = (z1 > z2 and z1 or z2)
  for i = 1, OBSTACLE_COUNT do
    local ob = OBSTACLES[i]
    if ob.occludesCombat
      and segMaxX >= ob.minX and segMinX <= ob.maxX
      and segMaxZ >= ob.minZ and segMinZ <= ob.maxZ
      and segMaxY >= (ob.minY - EPS) and segMinY < (ob.maxY - EPS)
    then
      if segment_hits_aabb_3d(x1, sy1, z1, x2, sy2, z2, ob.minX, ob.maxX, ob.minY, ob.maxY - EPS, ob.minZ, ob.maxZ) then
        return true, ob
      end
    end
  end
  return false, nil
end

function SpatialTopology.crosses_combat_slab(ay, by)
  local yA = ay or 0.0
  local yB = by or 0.0
  local loFoot = yA < yB and yA or yB
  local hiFoot = yA > yB and yA or yB
  return (loFoot < L1_SLAB_CROSS_LOW and hiFoot >= L1_SLAB_CROSS_HIGH)
    or (loFoot < L2_SLAB_CROSS_LOW and hiFoot >= L2_SLAB_CROSS_HIGH)
end

local function is_climb_top_mouth_pair(ax, ay, az, bx, by, bz)
  local loX, loY, loZ, hiX, hiY, hiZ
  if ay <= by then
    loX, loY, loZ = ax, ay, az
    hiX, hiY, hiZ = bx, by, bz
  else
    loX, loY, loZ = bx, by, bz
    hiX, hiY, hiZ = ax, ay, az
  end

  for i = 1, CLIMB_PORTAL_COUNT do
    local c = CLIMB_PORTALS[i]
    if loY >= (c.baseY + 0.5) and loY <= (c.topY - 0.1) and abs(hiY - c.topY) <= 0.6 then
      local lat = (c.widthAxis == "x") and loX or loZ
      if lat >= c.minLateral and lat <= c.maxLateral then
        local along = (c.widthAxis == "x") and loZ or loX
        local minA = c.outerCoord
        local maxA = c.wall2Coord
        if minA > maxA then
          minA, maxA = maxA, minA
        end
        if along >= minA and along <= maxA then
          local dx = hiX - c.topAnchorX
          local dz = hiZ - c.topAnchorZ
          if (dx * dx + dz * dz) <= 6.25 then
            return true
          end
        end
      end
    end
  end
  return false
end

local function segment_crosses_ramp_mouth(px, pz, ox, oz, ramp, boundaryCoord, margin)
  local pAlong, pLat, oAlong, oLat, minLat, maxLat
  if ramp.axis == "x" then
    pAlong, pLat = px, pz
    oAlong, oLat = ox, oz
    minLat, maxLat = ramp.minZ - margin, ramp.maxZ + margin
  else
    pAlong, pLat = pz, px
    oAlong, oLat = oz, ox
    minLat, maxLat = ramp.minX - margin, ramp.maxX + margin
  end
  local delta = oAlong - pAlong
  if abs(delta) < RAY_EPS then
    return abs(pAlong - boundaryCoord) <= 0.6 and pLat >= minLat and pLat <= maxLat
  end
  local t = (boundaryCoord - pAlong) / delta
  if t < -0.05 or t > 1.05 then
    return false
  end
  local latCross = pLat + (oLat - pLat) * t
  return latCross >= minLat and latCross <= maxLat
end

local function is_one_on_valid_ramp_pair(px, py, pz, ox, oy, oz, platO)
  local ry, ramp = SpatialTopology.sample_ramp_y(px, py, pz, 0.65)
  if ry == nil or ramp == nil then
    return false
  end
  local oyRamp, rampO = SpatialTopology.sample_ramp_y(ox, oy, oz, 0.65)
  if oyRamp ~= nil and rampO == ramp then
    return true
  end
  if platO == ramp.highPlatformId then
    local dxH = ox - ramp.highAnchorX
    local dzH = oz - ramp.highAnchorZ
    if (dxH * dxH + dzH * dzH) <= 16.0 then
      return true
    end
    return segment_crosses_ramp_mouth(px, pz, ox, oz, ramp, ramp.highCoord, 0.6)
  end
  if platO == ramp.lowPlatformId then
    local dxL = ox - ramp.lowAnchorX
    local dzL = oz - ramp.lowAnchorZ
    if (dxL * dxL + dzL * dzL) <= 16.0 then
      return true
    end
    return segment_crosses_ramp_mouth(px, pz, ox, oz, ramp, ramp.lowCoord, 0.6)
  end
  return false
end

-- 单一权威战斗/拆冰/拾取隔板遮挡判定（Plan C_opt）
-- 1. |dy| > maxHeightDiff -> false
-- 2. 同层快路径（未跨越 L1/L2 楼板带）-> 仅做 2D 障碍遮挡
-- 3. 跨楼板带 -> 仅放行严格位于斜坡/爬墙顶口的合法交互；否则做 3D 楼板 AABB 穿板拦截 + 跨平台悬崖 |dy| > 1.6 拦截
function SpatialTopology.is_combat_interaction_clear(ax, ay, az, bx, by, bz, maxHeightDiff)
  local yA = ay or 0.0
  local yB = by or 0.0
  local maxDy = maxHeightDiff or COMBAT_DEFAULT_MAX_HEIGHT_DIFF
  local dy = abs(yA - yB)
  if dy > maxDy then
    return false
  end

  local loFoot = yA < yB and yA or yB
  local hiFoot = yA > yB and yA or yB
  if not SpatialTopology.crosses_combat_slab(yA, yB) then
    return not SpatialTopology.segment_occluded_2d(ax, az, bx, bz, yA, yB)
  end

  local platA = SpatialTopology.resolve_platform_id(ax, yA, az)
  local platB = SpatialTopology.resolve_platform_id(bx, yB, bz)

  if is_climb_top_mouth_pair(ax, yA, az, bx, yB, bz)
    or is_one_on_valid_ramp_pair(ax, yA, az, bx, yB, bz, platB)
    or is_one_on_valid_ramp_pair(bx, yB, bz, ax, yA, az, platA)
  then
    return not SpatialTopology.segment_occluded_2d(ax, az, bx, bz, yA, yB)
  end

  local y1 = yA + COMBAT_INTERACT_Y_OFFSET
  local y2 = yB + COMBAT_INTERACT_Y_OFFSET
  for i = 1, FLOOR_SLAB_COUNT do
    local s = FLOOR_SLABS[i]
    if loFoot < (s.minY - 0.05) and hiFoot >= (s.maxY - 0.25) then
      if segment_hits_aabb_3d(ax, y1, az, bx, y2, bz, s.minX, s.maxX, s.minY, s.maxY, s.minZ, s.maxZ) then
        return false
      end
    end
  end

  if platA ~= platB and dy > COMBAT_CROSS_PLATFORM_MAX_DY then
    return false
  end

  return not SpatialTopology.segment_occluded_2d(ax, az, bx, bz, yA, yB)
end

local PLATFORM_EDGE_TOL = 0.45

local L1_RECTS_MAIN = { 1, 2, 3, 4, 5, 6 }
local L1_RECTS_NE = { 7 }
local L1_RECTS_NW = { 8, 9, 10 }
local L1_RECTS_SE = { 11, 12 }
local L1_RECTS_SW = { 13, 14, 15, 16, 17 }

function SpatialTopology.resolve_platform_id(x, y, z)
  local yy = y or 0.0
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
    local bothInNorthCorridor = (abs(x1) <= 3.0 and abs(x2) <= 3.0 and z1 <= -9.5 and z2 <= -9.5)
    local bothInSouthCorridor = (abs(x1) <= 3.0 and abs(x2) <= 3.0 and z1 >= 9.5 and z2 >= 9.5)
    if not (bothInNorthCorridor or bothInSouthCorridor) then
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
  end
  return sqrt(dx * dx + dz * dz)
end

local INV_CLIMB_SPEED = 1.0 / 4.5
local CLIMB_TRANSITION_FIXED_SEC = 1.15
local DROP_GRAVITY_FIXED_SEC = 0.55
local DROP_COMMIT_SPAN_M = 1.6

function SpatialTopology.query_unguarded_edge(x, y, z, maxDist, platformIdHint)
  local yy = y or 0.0
  if yy < L1_SUPPORT_MIN_Y then
    return nil, nil, nil
  end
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

  for i = 1, CLIMB_PORTAL_COUNT do
    local climb = CLIMB_PORTALS[i]
    if climb.fromPlatformId == fromPlat then
      local slot = climb.slotIndex
      local blockedUntil = blacklistUntilBySlot and blacklistUntilBySlot[slot] or 0.0
      local activeCount = activeClimbersBySlot and (activeClimbersBySlot[slot] or 0) or 0
      if blockedUntil <= nowTime and activeCount < congThresh then
        local dx = climb.entryX - sx
        local dz = climb.entryZ - sz
        local rawD = sqrt(dx * dx + dz * dz)
        local dist = (fromPlat == "plat_l0") and rawD or estimate_platform_dist(fromPlat, sx, sz, climb.entryX, climb.entryZ)
        if dist <= maxD then
          local towardThreat = 0.0
          if rawD > 0.25 and tLen > 1e-4 then
            towardThreat = (dx / rawD) * tnx + (dz / rawD) * tnz
          end
          if not (towardThreat > 0.55 and tLen <= rawD + 2.5) then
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

  if fromPlat ~= "plat_l0" then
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
local fastKeyMap, nextCacheEvict = {}, 1

local function alloc_chain_slot()
  if chainCacheCount < MAX_CHAIN_CACHE_SIZE then
    chainCacheCount = chainCacheCount + 1
    local fromReady = {}
    for p = 1, PLATFORM_COUNT do fromReady[p] = false end
    local sl = {
      valid = false, baseKey = nil, mode = 0, invSpeed = 0.0,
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
local ssClimbExtra, ssCongThresh, ssCongPenalty, ssCongSig = 0.0, 2, 18.0, 0
local ssCurSlot, ssCurFromData = nil, nil
local ssFirstWalk, ssWalkReady, ssMinFirstWalk = {}, false, 0.0
local ssToReadyGen, ssQueryGen = {}, 0
local ssMinExitCost = {}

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

  if ssValid and fromIdx == ssFromIdx and sx == ssSx and sz == ssSz
    and invSpeed == ssInvSpeed and mode == ssMode and climbExtra == ssClimbExtra
    and congThresh == ssCongThresh and congPenalty == ssCongPenalty and congSig == ssCongSig
  then
    return fromPlat
  end

  local baseKey = (mode * 16384 + speedBins) * 64 + extraBins
  local sub = fastKeyMap[baseKey]
  local cand = sub and sub[congSig]
  local hitSlot = nil
  if cand and cand.valid and cand.congThresh == congThresh and cand.congPenalty == congPenalty then
    hitSlot = cand
  end

  if not hitSlot then
    hitSlot = alloc_chain_slot()
    hitSlot.valid, hitSlot.mode, hitSlot.invSpeed = true, mode, invSpeed
    hitSlot.baseKey, hitSlot.congThresh, hitSlot.congPenalty, hitSlot.congSig = baseKey, congThresh, congPenalty, congSig
    if not sub then sub = {}; fastKeyMap[baseKey] = sub end
    sub[congSig] = hitSlot
    for s = 1, CLIMB_PORTAL_COUNT do
      local blockedUntil = blacklistUntilBySlot and blacklistUntilBySlot[s] or 0.0
      hitSlot.slotSig[s] = (blockedUntil <= nowTime)
        and compute_climb_portal_cost(CLIMB_PORTALS[s], invSpeed, activeClimbersBySlot, congThresh, congPenalty, climbExtra)
        or -1.0
    end
    for p = 1, PLATFORM_COUNT do hitSlot.fromReady[p] = false end
  end

  if not hitSlot.fromReady[fromIdx] then
    build_chain_for_source(hitSlot, fromIdx)
  end
  ssValid, ssFromPlat, ssFromIdx, ssSx, ssSz, ssInvSpeed, ssMode = true, fromPlat, fromIdx, sx, sz, invSpeed, mode
  ssClimbExtra, ssCongThresh, ssCongPenalty, ssCongSig = climbExtra, congThresh, congPenalty, congSig
  ssCurSlot, ssCurFromData = hitSlot, hitSlot.fromData[fromIdx]
  ssWalkReady = false
  ssQueryGen = ssQueryGen + 1
  return fromPlat
end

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
