-- 200m x 200m 三层立体 WCT 竞技场共享空间拓扑与静态障碍单一真源（Batch 0 实机锁定版）
-- 纯 Lua 零引擎依赖，供战斗遮挡、安全出生、POI 冰块刷新、技能垂直截断与 AI 立体避障共用。

local SpatialTopology = {}

local abs = math.abs

local EPS = 1e-6
local RAY_EPS = 1e-9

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
  local p = pad or 0.0
  if p < 0.0 then
    p = 0.0
  end
  local dx = x2 - x1
  local dz = z2 - z1

  local hit = false
  local bestT = 2.0
  local bestNx = 0.0
  local bestNz = 0.0
  local bestOb = nil

  for i = 1, OBSTACLE_COUNT do
    local ob = OBSTACLES[i]
    if (not combatOnly or ob.occludesCombat)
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
      if abs(dx) < RAY_EPS then
        if x1 < minX or x1 > maxX then
          possible = false
        end
      else
        local invDx = 1.0 / dx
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
        if abs(dz) < RAY_EPS then
          if z1 < minZ or z1 > maxZ then
            possible = false
          end
        else
          local invDz = 1.0 / dz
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

return SpatialTopology
