-- PvP 刀阵碰撞、空间网格、确定性 hash 与伤害结算纯逻辑（R-011~R-014, R-022~R-029a）
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")

local Combat = {}

local abs = math.abs
local floor = math.floor
local min = math.min
local max = math.max
local sqrt = math.sqrt
local cos = math.cos
local sin = math.sin
local asin = math.asin
local acos = math.acos
local atan2 = math.atan2 or math.atan
local PI = math.pi
local HALF_PI = PI * 0.5
local TWO_PI = PI * 2.0
local byte = string.byte
local tostring = tostring
local sort = table.sort
local pairs = pairs

local HASH_MOD = 2147483647
local HASH_SPLIT = 65536
local HASH_MULT = 48271
local GEO_EPS = 1e-9
local SUBSTEP_EPS = 1e-4
local TIME_EPS = 1e-9

-- 预计算常见刀槽数（1..MAX_BLADE_COUNT）的单位圆步进旋转三角值，消除子步内逐槽位 cos/sin
local SLOT_STEP_COS = {}
local SLOT_STEP_SIN = {}
local SLOT_STEP_ANG = {}
for cnt = 1, Config.MAX_BLADE_COUNT do
  local ang = TWO_PI / cnt
  SLOT_STEP_ANG[cnt] = ang
  SLOT_STEP_COS[cnt] = cos(ang)
  SLOT_STEP_SIN[cnt] = sin(ang)
end

local function uid_str(id)
  if type(id) == "string" then
    return id
  end
  return tostring(id)
end

-- collect_neighbor_pairs 复用的模块级空间网格桶与扁平坐标缓冲（零每帧临时表）
local neighborCells = {}
local neighborLens = {}
local neighborUsedKeys = {}
local neighborUsedCount = 0
local neighborCoordX = {}
local neighborCoordZ = {}
local neighborX = {}
local neighborY = {}
local neighborZ = {}
local neighborROut = {}

-- 供 Runtime 零分配复用的平坦近邻对缓冲
local flatPairsBuf = {
  flat = true,
  shieldFiltered = false,
  a = {},
  b = {},
  distSq = {},
  count = 0,
}

-- collect_substep_clash_hits 复用的模块级玩家刀段缓存池与候选槽位缓冲
local bladeCachePool = {}
local bladeCacheBySnap = {}
local bladeCachedSnaps = {}
local bladeCacheCount = 0
local brokenInPrevSubstep = {}
local brokenSnaps = {}
local brokenSnapCount = 0
local candSlotsA = {}
local candSlotsB = {}

---创建 PvP 战斗冷却与受击保护状态容器
function Combat.new_state()
  return {
    clashCooldowns = {},
    hitGuards = {},
  }
end

---清理指定玩家在战斗冷却表与受击保护表中的所有记录
function Combat.clear_player(combatState, userId)
  if not combatState or not userId then
    return
  end
  combatState.clashCooldowns[userId] = nil
  for _, inner in pairs(combatState.clashCooldowns) do
    if inner then
      inner[userId] = nil
    end
  end
  combatState.hitGuards[userId] = nil
  for _, attackers in pairs(combatState.hitGuards) do
    if attackers then
      attackers[userId] = nil
    end
  end
end

---判断玩家当前是否处于无敌保护罩状态
function Combat.is_shield_active(player, now)
  if not player then
    return false
  end
  return player.shieldEnd ~= nil and (player.shieldEnd - TIME_EPS) > now
end

---统计玩家当前仍存活的刀数量
function Combat.count_alive_blades(player)
  local alive = 0
  if not player or not player.blades or not player.stats then
    return 0
  end
  for i = 1, player.stats.bladeCount do
    local dur = player.blades[i]
    if dur and dur > 0 then
      alive = alive + 1
    end
  end
  return alive
end

local function mix_int(h, val)
  h = (h * HASH_MULT + (val % HASH_MOD) + 1234567) % HASH_MOD
  local hi = floor(h / HASH_SPLIT)
  local lo = h % HASH_SPLIT
  return (lo * 65521 + hi * 48271 + 1013904223) % HASH_MOD
end

local function mix_str(h, str)
  for i = 1, #str do
    h = mix_int(h, byte(str, i) * (i + 31))
  end
  return mix_int(h, #str)
end

local function clash_hash_ordered(tick, subStep, sa, slA, sb, slB)
  local h = mix_int(17, tick or 0)
  h = mix_int(h, (subStep or 1) * 997)
  h = mix_str(h, sa)
  h = mix_int(h, slA + 1)
  h = mix_str(h, sb)
  h = mix_int(h, slB + 1)
  -- 二次雪崩混洗，消除相邻 tick 的线性相关性
  h = mix_int(h, floor(h / 256))
  h = mix_int(h, h % 131071)
  return h
end

---计算同子步多刀碰撞的确定性伪随机排序键（无静态 ID 偏置，对称于双方顺序）
function Combat.clash_hash(tick, subStep, idA, slotA, idB, slotB)
  local sa = uid_str(idA)
  local sb = uid_str(idB)
  local slA = slotA or 0
  local slB = slotB or 0
  if sa > sb or (sa == sb and slA > slB) then
    sa, sb = sb, sa
    slA, slB = slB, slA
  end
  return clash_hash_ordered(tick, subStep, sa, slA, sb, slB)
end

---将世界 XZ 坐标映射至 20x20 空间网格坐标 [0..19, 0..19]
function Combat.grid_coords(x, z)
  local half = Config.ARENA_HALF_EXTENT
  local invCell = 1.0 / Config.GRID_CELL_SIZE
  local maxIdx = Config.GRID_SIZE - 1
  local cx = floor((x + half) * invCell)
  local cz = floor((z + half) * invCell)
  if cx < 0 then cx = 0 elseif cx > maxIdx then cx = maxIdx end
  if cz < 0 then cz = 0 elseif cz > maxIdx then cz = maxIdx end
  return cx, cz
end

---构建 20x20 空间网格并收集高度差及圆包围盒粗筛通过的近邻玩家对
function Combat.collect_neighbor_pairs(snapshots)
  local count = #snapshots
  if count < 2 then
    return {}
  end

  local gridSize = Config.GRID_SIZE
  local maxIdx = gridSize - 1
  local half = Config.ARENA_HALF_EXTENT
  local invCell = 1.0 / Config.GRID_CELL_SIZE
  local maxHeightDiff = Config.MAX_HEIGHT_DIFF

  for u = 1, neighborUsedCount do
    neighborLens[neighborUsedKeys[u]] = 0
  end
  local usedCount = 0

  for i = 1, count do
    local s = snapshots[i]
    local sx = s.x
    local sz = s.z
    neighborX[i] = sx
    neighborY[i] = s.y or 0
    neighborZ[i] = sz
    neighborROut[i] = s.rOut or 0
    local cx = floor((sx + half) * invCell)
    local cz = floor((sz + half) * invCell)
    if cx < 0 then cx = 0 elseif cx > maxIdx then cx = maxIdx end
    if cz < 0 then cz = 0 elseif cz > maxIdx then cz = maxIdx end
    neighborCoordX[i] = cx
    neighborCoordZ[i] = cz
    local key = cx * gridSize + cz
    local len = neighborLens[key] or 0
    if len == 0 then
      usedCount = usedCount + 1
      neighborUsedKeys[usedCount] = key
    end
    local bucket = neighborCells[key]
    if not bucket then
      bucket = {}
      neighborCells[key] = bucket
    end
    len = len + 1
    bucket[len] = i
    neighborLens[key] = len
  end
  neighborUsedCount = usedCount

  local pairsList = {}
  local pairCount = 0
  for i = 1, count do
    local sA = snapshots[i]
    local ax = neighborX[i]
    local ay = neighborY[i]
    local az = neighborZ[i]
    local rOutAEps = neighborROut[i] + 1e-6
    local cx = neighborCoordX[i]
    local cz = neighborCoordZ[i]
    local xMin = cx > 0 and (cx - 1) or 0
    local xMax = cx < maxIdx and (cx + 1) or maxIdx
    local zMin = cz > 0 and (cz - 1) or 0
    local zMax = cz < maxIdx and (cz + 1) or maxIdx
    for gx = xMin, xMax do
      local rowBase = gx * gridSize
      for gz = zMin, zMax do
        local key = rowBase + gz
        local len = neighborLens[key]
        if len and len > 0 then
          local bucket = neighborCells[key]
          for bi = 1, len do
            local j = bucket[bi]
            if j > i then
              local dy = ay - neighborY[j]
              if dy < 0 then dy = -dy end
              if dy <= maxHeightDiff then
                local reach = rOutAEps + neighborROut[j]
                local dx = ax - neighborX[j]
                local dz = az - neighborZ[j]
                if dx * dx + dz * dz <= reach * reach then
                  pairCount = pairCount + 1
                  pairsList[pairCount] = { a = sA, b = snapshots[j] }
                end
              end
            end
          end
        end
      end
    end
  end

  return pairsList
end

---零分配平坦近邻对收集（支持复用 Runtime 已构建的空间网格，跳过护盾中玩家，并缓存 distSq 供本体检测复用）
function Combat.collect_neighbor_pairs_flat(snapshots, prebuiltGrid, now)
  local count = #snapshots
  if count < 2 then
    flatPairsBuf.count = 0
    flatPairsBuf.shieldFiltered = (now ~= nil)
    return flatPairsBuf
  end

  local gridSize = Config.GRID_SIZE
  local maxIdx = gridSize - 1
  local maxHeightDiff = Config.MAX_HEIGHT_DIFF
  local outA = flatPairsBuf.a
  local outB = flatPairsBuf.b
  local outDistSq = flatPairsBuf.distSq
  local pairCount = 0

  if prebuiltGrid and prebuiltGrid.snapCount == count then
    local cells = prebuiltGrid.cells
    local lens = prebuiltGrid.lens
    local coordX = prebuiltGrid.coordX
    local coordZ = prebuiltGrid.coordZ
    for i = 1, count do
      local sA = snapshots[i]
      local pA = sA.player
      local shieldA = pA and pA.shieldEnd
      if now == nil or shieldA == nil or (shieldA - TIME_EPS) <= now then
        local ax = sA.x
        local ay = sA.y or 0
        local az = sA.z
        local rOutAEps = (sA.rOut or 0) + 1e-6
        local cx = coordX[i]
        local cz = coordZ[i]
        local xMin = cx > 0 and (cx - 1) or 0
        local xMax = cx < maxIdx and (cx + 1) or maxIdx
        local zMin = cz > 0 and (cz - 1) or 0
        local zMax = cz < maxIdx and (cz + 1) or maxIdx
        for gx = xMin, xMax do
          local rowBase = gx * gridSize
          for gz = zMin, zMax do
            local key = rowBase + gz
            local len = lens[key]
            if len and len > 0 then
              local bucket = cells[key]
              for bi = 1, len do
                local sB = bucket[bi]
                local j = sB._snapIdx
                if j > i then
                  local pB = sB.player
                  local shieldB = pB and pB.shieldEnd
                  if now == nil or shieldB == nil or (shieldB - TIME_EPS) <= now then
                    local dy = ay - (sB.y or 0)
                    if dy < 0 then dy = -dy end
                    if dy <= maxHeightDiff then
                      local reach = rOutAEps + (sB.rOut or 0)
                      local dx = ax - sB.x
                      local dz = az - sB.z
                      local d2 = dx * dx + dz * dz
                      if d2 <= reach * reach then
                        pairCount = pairCount + 1
                        outA[pairCount] = sA
                        outB[pairCount] = sB
                        outDistSq[pairCount] = d2
                      end
                    end
                  end
                end
              end
            end
          end
        end
      end
    end
    flatPairsBuf.count = pairCount
    flatPairsBuf.shieldFiltered = (now ~= nil)
    return flatPairsBuf
  end

  local half = Config.ARENA_HALF_EXTENT
  local invCell = 1.0 / Config.GRID_CELL_SIZE
  for u = 1, neighborUsedCount do
    neighborLens[neighborUsedKeys[u]] = 0
  end
  local usedCount = 0

  for i = 1, count do
    local s = snapshots[i]
    local sx = s.x
    local sz = s.z
    neighborX[i] = sx
    neighborY[i] = s.y or 0
    neighborZ[i] = sz
    neighborROut[i] = s.rOut or 0
    local cx = floor((sx + half) * invCell)
    local cz = floor((sz + half) * invCell)
    if cx < 0 then cx = 0 elseif cx > maxIdx then cx = maxIdx end
    if cz < 0 then cz = 0 elseif cz > maxIdx then cz = maxIdx end
    neighborCoordX[i] = cx
    neighborCoordZ[i] = cz
    local key = cx * gridSize + cz
    local len = neighborLens[key] or 0
    if len == 0 then
      usedCount = usedCount + 1
      neighborUsedKeys[usedCount] = key
    end
    local bucket = neighborCells[key]
    if not bucket then
      bucket = {}
      neighborCells[key] = bucket
    end
    len = len + 1
    bucket[len] = i
    neighborLens[key] = len
  end
  neighborUsedCount = usedCount

  for i = 1, count do
    local sA = snapshots[i]
    local pA = sA.player
    local shieldA = pA and pA.shieldEnd
    if now == nil or shieldA == nil or (shieldA - TIME_EPS) <= now then
      local ax = neighborX[i]
      local ay = neighborY[i]
      local az = neighborZ[i]
      local rOutAEps = neighborROut[i] + 1e-6
      local cx = neighborCoordX[i]
      local cz = neighborCoordZ[i]
      local xMin = cx > 0 and (cx - 1) or 0
      local xMax = cx < maxIdx and (cx + 1) or maxIdx
      local zMin = cz > 0 and (cz - 1) or 0
      local zMax = cz < maxIdx and (cz + 1) or maxIdx
      for gx = xMin, xMax do
        local rowBase = gx * gridSize
        for gz = zMin, zMax do
          local key = rowBase + gz
          local len = neighborLens[key]
          if len and len > 0 then
            local bucket = neighborCells[key]
            for bi = 1, len do
              local j = bucket[bi]
              if j > i then
                local sB = snapshots[j]
                local pB = sB.player
                local shieldB = pB and pB.shieldEnd
                if now == nil or shieldB == nil or (shieldB - TIME_EPS) <= now then
                  local dy = ay - neighborY[j]
                  if dy < 0 then dy = -dy end
                  if dy <= maxHeightDiff then
                    local reach = rOutAEps + neighborROut[j]
                    local dx = ax - neighborX[j]
                    local dz = az - neighborZ[j]
                    local d2 = dx * dx + dz * dz
                    if d2 <= reach * reach then
                      pairCount = pairCount + 1
                      outA[pairCount] = sA
                      outB[pairCount] = sB
                      outDistSq[pairCount] = d2
                    end
                  end
                end
              end
            end
          end
        end
      end
    end
  end

  flatPairsBuf.count = pairCount
  flatPairsBuf.shieldFiltered = (now ~= nil)
  return flatPairsBuf
end

local function aabb_overlap_2d(ax1, az1, ax2, az2, bx1, bz1, bx2, bz2, e)
  local aMinX, aMaxX
  if ax1 <= ax2 then aMinX, aMaxX = ax1, ax2 else aMinX, aMaxX = ax2, ax1 end
  local bMinX, bMaxX
  if bx1 <= bx2 then bMinX, bMaxX = bx1, bx2 else bMinX, bMaxX = bx2, bx1 end
  if aMaxX + e < bMinX or bMaxX + e < aMinX then
    return false
  end
  local aMinZ, aMaxZ
  if az1 <= az2 then aMinZ, aMaxZ = az1, az2 else aMinZ, aMaxZ = az2, az1 end
  local bMinZ, bMaxZ
  if bz1 <= bz2 then bMinZ, bMaxZ = bz1, bz2 else bMinZ, bMaxZ = bz2, bz1 end
  if aMaxZ + e < bMinZ or bMaxZ + e < aMinZ then
    return false
  end
  return true
end

local function segments_intersect_2d_fast(ax1, az1, ax2, az2, bx1, bz1, bx2, bz2, e)
  if not aabb_overlap_2d(ax1, az1, ax2, az2, bx1, bz1, bx2, bz2, e) then
    return false
  end
  local dxB = bx2 - bx1
  local dzB = bz2 - bz1
  local d1 = dxB * (az1 - bz1) - dzB * (ax1 - bx1)
  local d2 = dxB * (az2 - bz1) - dzB * (ax2 - bx1)
  if (d1 > e and d2 > e) or (d1 < -e and d2 < -e) then
    return false
  end
  local dxA = ax2 - ax1
  local dzA = az2 - az1
  local d3 = dxA * (bz1 - az1) - dzA * (bx1 - ax1)
  local d4 = dxA * (bz2 - az1) - dzA * (bx2 - ax1)
  if (d3 > e and d4 > e) or (d3 < -e and d4 < -e) then
    return false
  end
  return true
end

---判定两条 2D 线段在允许误差 eps 下是否相交（含共线重叠与端点相触）
function Combat.segments_intersect_2d(ax1, az1, ax2, az2, bx1, bz1, bx2, bz2, eps)
  return segments_intersect_2d_fast(ax1, az1, ax2, az2, bx1, bz1, bx2, bz2, eps or GEO_EPS)
end

local function test_single_crossing(
  idx, ua, ub, va, vb,
  pxA, pzA, rInA, rOutA, theta0A, subDThetaA,
  pxB, pzB, rInB, rOutB, theta0B, subDThetaB
)
  local absVa = va < 0 and -va or va
  local absVb = vb < 0 and -vb or vb
  local denom = absVa + absVb
  if denom <= 1e-12 then
    return false, nil
  end
  local u1 = ua + (ub - ua) * (absVa / denom)
  local angA1 = theta0A + subDThetaA * u1
  local angB1 = theta0B + subDThetaB * u1
  local cA1, sA1 = cos(angA1), sin(angA1)
  local cB1, sB1 = cos(angB1), sin(angB1)
  local ax1, az1 = pxA + cA1 * rInA, pzA + sA1 * rInA
  local ax2, az2 = pxA + cA1 * rOutA, pzA + sA1 * rOutA
  local bx1, bz1 = pxB + cB1 * rInB, pzB + sB1 * rInB
  local bx2, bz2 = pxB + cB1 * rOutB, pzB + sB1 * rOutB
  if segments_intersect_2d_fast(ax1, az1, ax2, az2, bx1, bz1, bx2, bz2, SUBSTEP_EPS) then
    return true, u1
  end

  -- 一次割线修正消除小角度扫掠下的二次矢高误差
  local v1
  if idx == 1 then
    v1 = (bx2 - bx1) * (az1 - bz1) - (bz2 - bz1) * (ax1 - bx1)
  elseif idx == 2 then
    v1 = (bx2 - bx1) * (az2 - bz1) - (bz2 - bz1) * (ax2 - bx1)
  elseif idx == 3 then
    v1 = (ax2 - ax1) * (bz1 - az1) - (az2 - az1) * (bx1 - ax1)
  else
    v1 = (ax2 - ax1) * (bz2 - az1) - (az2 - az1) * (bx2 - ax1)
  end

  local loU, loV, hiU, hiV = ua, va, u1, v1
  if v1 * va > 0 then
    loU, loV, hiU, hiV = u1, v1, ub, vb
  end
  local absLo = loV < 0 and -loV or loV
  local absHi = hiV < 0 and -hiV or hiV
  local denom2 = absLo + absHi
  if denom2 > 1e-12 then
    local u2 = loU + (hiU - loU) * (absLo / denom2)
    local angA2 = theta0A + subDThetaA * u2
    local angB2 = theta0B + subDThetaB * u2
    local cA2, sA2 = cos(angA2), sin(angA2)
    local cB2, sB2 = cos(angB2), sin(angB2)
    if segments_intersect_2d_fast(
      pxA + cA2 * rInA, pzA + sA2 * rInA, pxA + cA2 * rOutA, pzA + sA2 * rOutA,
      pxB + cB2 * rInB, pzB + sB2 * rInB, pxB + cB2 * rOutB, pzB + sB2 * rOutB,
      SUBSTEP_EPS
    ) then
      return true, u2
    end
  end
  return false, nil
end

local function detect_substep_from_endpoints(
  ax0, az0, ax02, az02, axM, azM, axM2, azM2, ax1, az1, ax12, az12,
  bx0, bz0, bx02, bz02, bxM, bzM, bxM2, bzM2, bx1, bz1, bx12, bz12,
  pxA, pzA, rInA, rOutA, theta0A, subDThetaA,
  pxB, pzB, rInB, rOutB, theta0B, subDThetaB
)
  -- u = 0.0
  local dxB0, dzB0 = bx02 - bx0, bz02 - bz0
  local d1_0 = dxB0 * (az0 - bz0) - dzB0 * (ax0 - bx0)
  local d2_0 = dxB0 * (az02 - bz0) - dzB0 * (ax02 - bx0)
  local dxA0, dzA0 = ax02 - ax0, az02 - az0
  local d3_0 = dxA0 * (bz0 - az0) - dzA0 * (bx0 - ax0)
  local d4_0 = dxA0 * (bz02 - az0) - dzA0 * (bx02 - ax0)
  if not ((d1_0 > GEO_EPS and d2_0 > GEO_EPS) or (d1_0 < -GEO_EPS and d2_0 < -GEO_EPS))
    and not ((d3_0 > GEO_EPS and d4_0 > GEO_EPS) or (d3_0 < -GEO_EPS and d4_0 < -GEO_EPS))
    and aabb_overlap_2d(ax0, az0, ax02, az02, bx0, bz0, bx02, bz02, GEO_EPS)
  then
    return true, 0.0
  end

  -- u = 1.0
  local dxB1, dzB1 = bx12 - bx1, bz12 - bz1
  local d1_1 = dxB1 * (az1 - bz1) - dzB1 * (ax1 - bx1)
  local d2_1 = dxB1 * (az12 - bz1) - dzB1 * (ax12 - bx1)
  local dxA1, dzA1 = ax12 - ax1, az12 - az1
  local d3_1 = dxA1 * (bz1 - az1) - dzA1 * (bx1 - ax1)
  local d4_1 = dxA1 * (bz12 - az1) - dzA1 * (bx12 - ax1)
  if not ((d1_1 > GEO_EPS and d2_1 > GEO_EPS) or (d1_1 < -GEO_EPS and d2_1 < -GEO_EPS))
    and not ((d3_1 > GEO_EPS and d4_1 > GEO_EPS) or (d3_1 < -GEO_EPS and d4_1 < -GEO_EPS))
    and aabb_overlap_2d(ax1, az1, ax12, az12, bx1, bz1, bx12, bz12, GEO_EPS)
  then
    return true, 1.0
  end

  -- u = 0.5
  local dxBM, dzBM = bxM2 - bxM, bzM2 - bzM
  local d1_M = dxBM * (azM - bzM) - dzBM * (axM - bxM)
  local d2_M = dxBM * (azM2 - bzM) - dzBM * (axM2 - bxM)
  local dxAM, dzAM = axM2 - axM, azM2 - azM
  local d3_M = dxAM * (bzM - azM) - dzAM * (bxM - axM)
  local d4_M = dxAM * (bzM2 - azM) - dzAM * (bxM2 - axM)
  if not ((d1_M > GEO_EPS and d2_M > GEO_EPS) or (d1_M < -GEO_EPS and d2_M < -GEO_EPS))
    and not ((d3_M > GEO_EPS and d4_M > GEO_EPS) or (d3_M < -GEO_EPS and d4_M < -GEO_EPS))
    and aabb_overlap_2d(axM, azM, axM2, azM2, bxM, bzM, bxM2, bzM2, GEO_EPS)
  then
    return true, 0.5
  end

  -- 区间 [0.0, 0.5] 变号零点检测
  if d1_0 * d1_M <= 0 then
    local hit, uHit = test_single_crossing(1, 0.0, 0.5, d1_0, d1_M, pxA, pzA, rInA, rOutA, theta0A, subDThetaA, pxB, pzB, rInB, rOutB, theta0B, subDThetaB)
    if hit then return true, uHit end
  end
  if d2_0 * d2_M <= 0 then
    local hit, uHit = test_single_crossing(2, 0.0, 0.5, d2_0, d2_M, pxA, pzA, rInA, rOutA, theta0A, subDThetaA, pxB, pzB, rInB, rOutB, theta0B, subDThetaB)
    if hit then return true, uHit end
  end
  if d3_0 * d3_M <= 0 then
    local hit, uHit = test_single_crossing(3, 0.0, 0.5, d3_0, d3_M, pxA, pzA, rInA, rOutA, theta0A, subDThetaA, pxB, pzB, rInB, rOutB, theta0B, subDThetaB)
    if hit then return true, uHit end
  end
  if d4_0 * d4_M <= 0 then
    local hit, uHit = test_single_crossing(4, 0.0, 0.5, d4_0, d4_M, pxA, pzA, rInA, rOutA, theta0A, subDThetaA, pxB, pzB, rInB, rOutB, theta0B, subDThetaB)
    if hit then return true, uHit end
  end

  -- 区间 [0.5, 1.0] 变号零点检测
  if d1_M * d1_1 <= 0 then
    local hit, uHit = test_single_crossing(1, 0.5, 1.0, d1_M, d1_1, pxA, pzA, rInA, rOutA, theta0A, subDThetaA, pxB, pzB, rInB, rOutB, theta0B, subDThetaB)
    if hit then return true, uHit end
  end
  if d2_M * d2_1 <= 0 then
    local hit, uHit = test_single_crossing(2, 0.5, 1.0, d2_M, d2_1, pxA, pzA, rInA, rOutA, theta0A, subDThetaA, pxB, pzB, rInB, rOutB, theta0B, subDThetaB)
    if hit then return true, uHit end
  end
  if d3_M * d3_1 <= 0 then
    local hit, uHit = test_single_crossing(3, 0.5, 1.0, d3_M, d3_1, pxA, pzA, rInA, rOutA, theta0A, subDThetaA, pxB, pzB, rInB, rOutB, theta0B, subDThetaB)
    if hit then return true, uHit end
  end
  if d4_M * d4_1 <= 0 then
    local hit, uHit = test_single_crossing(4, 0.5, 1.0, d4_M, d4_1, pxA, pzA, rInA, rOutA, theta0A, subDThetaA, pxB, pzB, rInB, rOutB, theta0B, subDThetaB)
    if hit then return true, uHit end
  end

  return false, nil
end

---单个子步内连续检测两条旋转刀段是否在同时刻相交（防止离散帧穿透且无幽灵擦肩误判）
function Combat.detect_blade_substep_hit(pxA, pzA, rInA, rOutA, theta0A, subDThetaA, pxB, pzB, rInB, rOutB, theta0B, subDThetaB)
  local cA0, sA0 = cos(theta0A), sin(theta0A)
  local cAh, sAh = cos(subDThetaA * 0.5), sin(subDThetaA * 0.5)
  local cAM = cA0 * cAh - sA0 * sAh
  local sAM = sA0 * cAh + cA0 * sAh
  local cA1 = cAM * cAh - sAM * sAh
  local sA1 = sAM * cAh + cAM * sAh

  local cB0, sB0 = cos(theta0B), sin(theta0B)
  local cBh, sBh = cos(subDThetaB * 0.5), sin(subDThetaB * 0.5)
  local cBM = cB0 * cBh - sB0 * sBh
  local sBM = sB0 * cBh + cB0 * sBh
  local cB1 = cBM * cBh - sBM * sBh
  local sB1 = sBM * cBh + cBM * sBh

  return detect_substep_from_endpoints(
    pxA + cA0 * rInA, pzA + sA0 * rInA, pxA + cA0 * rOutA, pzA + sA0 * rOutA,
    pxA + cAM * rInA, pzA + sAM * rInA, pxA + cAM * rOutA, pzA + sAM * rOutA,
    pxA + cA1 * rInA, pzA + sA1 * rInA, pxA + cA1 * rOutA, pzA + sA1 * rOutA,
    pxB + cB0 * rInB, pzB + sB0 * rInB, pxB + cB0 * rOutB, pzB + sB0 * rOutB,
    pxB + cBM * rInB, pzB + sBM * rInB, pxB + cBM * rOutB, pzB + sBM * rOutB,
    pxB + cB1 * rInB, pzB + sB1 * rInB, pxB + cB1 * rOutB, pzB + sB1 * rOutB,
    pxA, pzA, rInA, rOutA, theta0A, subDThetaA,
    pxB, pzB, rInB, rOutB, theta0B, subDThetaB
  )
end

---对单帧内的 2 个子步依次执行刀碰刀碰撞检测
function Combat.detect_blade_clash_substeps(pxA, pzA, rInA, rOutA, thetaPrevA, dThetaA, pxB, pzB, rInB, rOutB, thetaPrevB, dThetaB)
  local substeps = Config.CLASH_SUBSTEPS
  local stepFraction = 1.0 / substeps
  local subDThetaA = dThetaA * stepFraction
  local subDThetaB = dThetaB * stepFraction

  for subStep = 1, substeps do
    local uStart = (subStep - 1) * stepFraction
    local hit = Combat.detect_blade_substep_hit(
      pxA, pzA, rInA, rOutA, thetaPrevA + dThetaA * uStart, subDThetaA,
      pxB, pzB, rInB, rOutB, thetaPrevB + dThetaB * uStart, subDThetaB
    )
    if hit then
      return true, subStep
    end
  end
  return false, nil
end

local function mark_clash_cooldown(clashCooldowns, id1, slot1, id2, slot2, now)
  local byId1 = clashCooldowns[id1]
  if not byId1 then
    byId1 = {}
    clashCooldowns[id1] = byId1
  end
  local byId2 = byId1[id2]
  if not byId2 then
    byId2 = {}
    byId1[id2] = byId2
  end
  byId2[slot1 * 64 + slot2] = now
end

local function compare_clash_hits(a, b)
  if a.hash ~= b.hash then
    return a.hash < b.hash
  end
  if a.s1 ~= b.s1 then
    return a.s1 < b.s1
  end
  if a.slot1 ~= b.slot1 then
    return a.slot1 < b.slot1
  end
  if a.s2 ~= b.s2 then
    return a.s2 < b.s2
  end
  return a.slot2 < b.slot2
end

local function clear_clash_scratch()
  for ci = 1, bladeCacheCount do
    local snap = bladeCachedSnaps[ci]
    if snap ~= nil then
      bladeCacheBySnap[snap] = nil
      bladeCachedSnaps[ci] = nil
    end
  end
  bladeCacheCount = 0
  for bi = 1, brokenSnapCount do
    local snap = brokenSnaps[bi]
    if snap ~= nil then
      brokenInPrevSubstep[snap] = nil
      brokenSnaps[bi] = nil
    end
  end
  brokenSnapCount = 0
end

local function alloc_blade_cache(poolIdx)
  local rec = bladeCachePool[poolIdx]
  if not rec then
    rec = {
      uidStr = "",
      subStep = 0,
      px = 0.0,
      pz = 0.0,
      ch = 1.0,
      sh = 0.0,
      pad = 0.0,
      fullCircle = false,
      fullMinX = 0.0,
      fullMaxX = 0.0,
      fullMinZ = 0.0,
      fullMaxZ = 0.0,
      subDTheta = 0.0,
      count = 0,
      slots = {},
      theta0 = {},
      x0_1 = {}, z0_1 = {}, x0_2 = {}, z0_2 = {},
      xM_1 = {}, zM_1 = {}, xM_2 = {}, zM_2 = {},
      x1_1 = {}, z1_1 = {}, x1_2 = {}, z1_2 = {},
      minX = {}, maxX = {}, minZ = {}, maxZ = {},
    }
    bladeCachePool[poolIdx] = rec
  end
  return rec
end

local function build_blade_cache(snap, uStart, stepFraction, poolIdx)
  local rec = alloc_blade_cache(poolIdx)
  rec.uidStr = uid_str(snap.userId)
  local p = snap.player
  local cnt = p.stats.bladeCount
  local blades = p.blades
  local hasAlive = false
  for i = 1, cnt do
    local dur = blades[i]
    if dur and dur > 0 then
      hasAlive = true
      break
    end
  end
  if not hasAlive then
    rec.count = 0
    return rec
  end

  local px, pz = snap.x, snap.z
  local rIn, rOut = snap.rIn, snap.rOut
  local dTheta = snap.dTheta
  local subDTheta = dTheta * stepFraction
  rec.px = px
  rec.pz = pz
  rec.subDTheta = subDTheta

  local base = snap.thetaPrev + dTheta * uStart
  local c0, s0 = cos(base), sin(base)
  local halfSub = subDTheta * 0.5
  local ch, sh = cos(halfSub), sin(halfSub)
  rec.ch = ch
  rec.sh = sh
  local cM = c0 * ch - s0 * sh
  local sM = s0 * ch + c0 * sh
  local c1 = cM * ch - sM * sh
  local s1 = sM * ch + cM * sh

  local stepC = SLOT_STEP_COS[cnt] or cos(TWO_PI / cnt)
  local stepS = SLOT_STEP_SIN[cnt] or sin(TWO_PI / cnt)
  local stepAng = SLOT_STEP_ANG[cnt] or (TWO_PI / cnt)

  local absSub = subDTheta < 0 and -subDTheta or subDTheta
  local fullCircle = absSub > TWO_PI
  local pad = 0.0
  local fullMinX, fullMaxX, fullMinZ, fullMaxZ = 0.0, 0.0, 0.0, 0.0
  if fullCircle then
    local fullR = rOut + 1e-3
    fullMinX, fullMaxX = px - fullR, px + fullR
    fullMinZ, fullMaxZ = pz - fullR, pz + fullR
  else
    local q = absSub * 0.25
    if q > HALF_PI then q = HALF_PI end
    pad = rOut * (1.0 - cos(q)) + 1e-3
  end
  rec.fullCircle = fullCircle
  rec.pad = pad
  rec.fullMinX = fullMinX
  rec.fullMaxX = fullMaxX
  rec.fullMinZ = fullMinZ
  rec.fullMaxZ = fullMaxZ

  local slots = rec.slots
  local theta0Arr = rec.theta0
  local x0_1Arr, z0_1Arr, x0_2Arr, z0_2Arr = rec.x0_1, rec.z0_1, rec.x0_2, rec.z0_2
  local xM_1Arr, zM_1Arr, xM_2Arr, zM_2Arr = rec.xM_1, rec.zM_1, rec.xM_2, rec.zM_2
  local x1_1Arr, z1_1Arr, x1_2Arr, z1_2Arr = rec.x1_1, rec.z1_1, rec.x1_2, rec.z1_2
  local minXArr, maxXArr, minZArr, maxZArr = rec.minX, rec.maxX, rec.minZ, rec.maxZ

  local k = 0
  for slot = 0, cnt - 1 do
    local dur = blades[slot + 1]
    if dur and dur > 0 then
      k = k + 1
      slots[k] = slot
      theta0Arr[k] = (base + stepAng * slot) % TWO_PI

      local ax0, az0 = px + c0 * rIn, pz + s0 * rIn
      local ax02, az02 = px + c0 * rOut, pz + s0 * rOut
      local axM, azM = px + cM * rIn, pz + sM * rIn
      local axM2, azM2 = px + cM * rOut, pz + sM * rOut
      local ax1, az1 = px + c1 * rIn, pz + s1 * rIn
      local ax12, az12 = px + c1 * rOut, pz + s1 * rOut

      x0_1Arr[k], z0_1Arr[k], x0_2Arr[k], z0_2Arr[k] = ax0, az0, ax02, az02
      xM_1Arr[k], zM_1Arr[k], xM_2Arr[k], zM_2Arr[k] = axM, azM, axM2, azM2
      x1_1Arr[k], z1_1Arr[k], x1_2Arr[k], z1_2Arr[k] = ax1, az1, ax12, az12

      if fullCircle then
        minXArr[k], maxXArr[k] = fullMinX, fullMaxX
        minZArr[k], maxZArr[k] = fullMinZ, fullMaxZ
      else
        local bMinX = ax0
        if ax02 < bMinX then bMinX = ax02 end
        if axM < bMinX then bMinX = axM end
        if axM2 < bMinX then bMinX = axM2 end
        if ax1 < bMinX then bMinX = ax1 end
        if ax12 < bMinX then bMinX = ax12 end

        local bMaxX = ax0
        if ax02 > bMaxX then bMaxX = ax02 end
        if axM > bMaxX then bMaxX = axM end
        if axM2 > bMaxX then bMaxX = axM2 end
        if ax1 > bMaxX then bMaxX = ax1 end
        if ax12 > bMaxX then bMaxX = ax12 end

        local bMinZ = az0
        if az02 < bMinZ then bMinZ = az02 end
        if azM < bMinZ then bMinZ = azM end
        if azM2 < bMinZ then bMinZ = azM2 end
        if az1 < bMinZ then bMinZ = az1 end
        if az12 < bMinZ then bMinZ = az12 end

        local bMaxZ = az0
        if az02 > bMaxZ then bMaxZ = az02 end
        if azM > bMaxZ then bMaxZ = azM end
        if azM2 > bMaxZ then bMaxZ = azM2 end
        if az1 > bMaxZ then bMaxZ = az1 end
        if az12 > bMaxZ then bMaxZ = az12 end

        minXArr[k] = bMinX - pad
        maxXArr[k] = bMaxX + pad
        minZArr[k] = bMinZ - pad
        maxZArr[k] = bMaxZ + pad
      end
    end

    if slot < cnt - 1 then
      local nc0 = c0 * stepC - s0 * stepS
      local ns0 = s0 * stepC + c0 * stepS
      c0, s0 = nc0, ns0

      local ncM = cM * stepC - sM * stepS
      local nsM = sM * stepC + cM * stepS
      cM, sM = ncM, nsM

      local nc1 = c1 * stepC - s1 * stepS
      local ns1 = s1 * stepC + c1 * stepS
      c1, s1 = nc1, ns1
    end
  end

  rec.count = k
  return rec
end

local function advance_blade_cache(prevRec, snap)
  local prevCount = prevRec.count
  if prevCount == 0 then
    return prevRec
  end

  local isBroken = brokenInPrevSubstep[snap]
  local blades = isBroken and snap.player.blades or nil
  local px, pz = prevRec.px, prevRec.pz
  local ch, sh = prevRec.ch, prevRec.sh
  local subDTheta = prevRec.subDTheta
  local fullCircle = prevRec.fullCircle
  local pad = prevRec.pad
  local fullMinX, fullMaxX, fullMinZ, fullMaxZ = prevRec.fullMinX, prevRec.fullMaxX, prevRec.fullMinZ, prevRec.fullMaxZ

  local slots = prevRec.slots
  local theta0Arr = prevRec.theta0
  local x0_1Arr, z0_1Arr, x0_2Arr, z0_2Arr = prevRec.x0_1, prevRec.z0_1, prevRec.x0_2, prevRec.z0_2
  local xM_1Arr, zM_1Arr, xM_2Arr, zM_2Arr = prevRec.xM_1, prevRec.zM_1, prevRec.xM_2, prevRec.zM_2
  local x1_1Arr, z1_1Arr, x1_2Arr, z1_2Arr = prevRec.x1_1, prevRec.z1_1, prevRec.x1_2, prevRec.z1_2
  local minXArr, maxXArr, minZArr, maxZArr = prevRec.minX, prevRec.maxX, prevRec.minZ, prevRec.maxZ

  local writeIdx = 0
  for k = 1, prevCount do
    local slot = slots[k]
    if not isBroken or (blades[slot + 1] or 0) > 0 then
      writeIdx = writeIdx + 1
      slots[writeIdx] = slot
      theta0Arr[writeIdx] = (theta0Arr[k] + subDTheta) % TWO_PI

      local ax0, az0 = x1_1Arr[k], z1_1Arr[k]
      local ax02, az02 = x1_2Arr[k], z1_2Arr[k]
      x0_1Arr[writeIdx], z0_1Arr[writeIdx], x0_2Arr[writeIdx], z0_2Arr[writeIdx] = ax0, az0, ax02, az02

      local dx0, dz0 = ax0 - px, az0 - pz
      local dxM = dx0 * ch - dz0 * sh
      local dzM = dz0 * ch + dx0 * sh
      local axM, azM = px + dxM, pz + dzM

      local dx02, dz02 = ax02 - px, az02 - pz
      local dxM2 = dx02 * ch - dz02 * sh
      local dzM2 = dz02 * ch + dx02 * sh
      local axM2, azM2 = px + dxM2, pz + dzM2

      xM_1Arr[writeIdx], zM_1Arr[writeIdx], xM_2Arr[writeIdx], zM_2Arr[writeIdx] = axM, azM, axM2, azM2

      local ax1 = px + (dxM * ch - dzM * sh)
      local az1 = pz + (dzM * ch + dxM * sh)
      local ax12 = px + (dxM2 * ch - dzM2 * sh)
      local az12 = pz + (dzM2 * ch + dxM2 * sh)
      x1_1Arr[writeIdx], z1_1Arr[writeIdx], x1_2Arr[writeIdx], z1_2Arr[writeIdx] = ax1, az1, ax12, az12

      if fullCircle then
        minXArr[writeIdx], maxXArr[writeIdx] = fullMinX, fullMaxX
        minZArr[writeIdx], maxZArr[writeIdx] = fullMinZ, fullMaxZ
      else
        local bMinX = ax0
        if ax02 < bMinX then bMinX = ax02 end
        if axM < bMinX then bMinX = axM end
        if axM2 < bMinX then bMinX = axM2 end
        if ax1 < bMinX then bMinX = ax1 end
        if ax12 < bMinX then bMinX = ax12 end

        local bMaxX = ax0
        if ax02 > bMaxX then bMaxX = ax02 end
        if axM > bMaxX then bMaxX = axM end
        if axM2 > bMaxX then bMaxX = axM2 end
        if ax1 > bMaxX then bMaxX = ax1 end
        if ax12 > bMaxX then bMaxX = ax12 end

        local bMinZ = az0
        if az02 < bMinZ then bMinZ = az02 end
        if azM < bMinZ then bMinZ = azM end
        if azM2 < bMinZ then bMinZ = azM2 end
        if az1 < bMinZ then bMinZ = az1 end
        if az12 < bMinZ then bMinZ = az12 end

        local bMaxZ = az0
        if az02 > bMaxZ then bMaxZ = az02 end
        if azM > bMaxZ then bMaxZ = azM end
        if azM2 > bMaxZ then bMaxZ = azM2 end
        if az1 > bMaxZ then bMaxZ = az1 end
        if az12 > bMaxZ then bMaxZ = az12 end

        minXArr[writeIdx] = bMinX - pad
        maxXArr[writeIdx] = bMaxX + pad
        minZArr[writeIdx] = bMinZ - pad
        maxZArr[writeIdx] = bMaxZ + pad
      end
    end
  end

  prevRec.count = writeIdx
  return prevRec
end

local function collect_substep_clash_hits(combatState, neighborPairs, tick, subStep, uStart, stepFraction, now)
  local hits = {}
  local hitCount = 0
  local cooldowns = combatState.clashCooldowns
  local cdDuration = Config.CLASH_HIT_COOLDOWN
  local nowPlusEps = now + TIME_EPS

  local isFlat = neighborPairs.flat == true
  local pairCount = isFlat and neighborPairs.count or #neighborPairs
  local pairsA = isFlat and neighborPairs.a or nil
  local pairsB = isFlat and neighborPairs.b or nil
  local shieldFiltered = isFlat and (neighborPairs.shieldFiltered == true) or false

  for pi = 1, pairCount do
    local sA, sB
    if isFlat then
      sA = pairsA[pi]
      sB = pairsB[pi]
    else
      local pair = neighborPairs[pi]
      sA = pair.a
      sB = pair.b
    end
    local noShield = shieldFiltered
    if not noShield then
      local pA = sA.player
      local pB = sB.player
      local shieldA = pA.shieldEnd
      local shieldB = pB.shieldEnd
      noShield = (shieldA == nil or (shieldA - TIME_EPS) <= now)
        and (shieldB == nil or (shieldB - TIME_EPS) <= now)
    end
    if noShield then
      local cA = bladeCacheBySnap[sA]
      if not cA then
        bladeCacheCount = bladeCacheCount + 1
        bladeCachedSnaps[bladeCacheCount] = sA
        cA = build_blade_cache(sA, uStart, stepFraction, bladeCacheCount)
        cA.subStep = subStep
        bladeCacheBySnap[sA] = cA
      elseif subStep > 1 and cA.subStep ~= subStep then
        advance_blade_cache(cA, sA)
        cA.subStep = subStep
      end
      local nA = cA.count
      if nA > 0 then
        local cB = bladeCacheBySnap[sB]
        if not cB then
          bladeCacheCount = bladeCacheCount + 1
          bladeCachedSnaps[bladeCacheCount] = sB
          cB = build_blade_cache(sB, uStart, stepFraction, bladeCacheCount)
          cB.subStep = subStep
          bladeCacheBySnap[sB] = cB
        elseif subStep > 1 and cB.subStep ~= subStep then
          advance_blade_cache(cB, sB)
          cB.subStep = subStep
        end
        local nB = cB.count
        if nB > 0 then
          -- 先用 B 的外圆包围盒过滤 A 的候选刀，并同步收紧候选 A 的联合包围盒
          local bx, bz = sB.x, sB.z
          local bReach = sB.rOut + 1e-3
          local bBoxMinX, bBoxMaxX = bx - bReach, bx + bReach
          local bBoxMinZ, bBoxMaxZ = bz - bReach, bz + bReach
          local aMinXArr, aMaxXArr = cA.minX, cA.maxX
          local aMinZArr, aMaxZArr = cA.minZ, cA.maxZ

          local mA = 0
          local uMinXA, uMaxXA, uMinZA, uMaxZA
          for ia = 1, nA do
            local amnX, amxX = aMinXArr[ia], aMaxXArr[ia]
            if amxX >= bBoxMinX and amnX <= bBoxMaxX then
              local amnZ, amxZ = aMinZArr[ia], aMaxZArr[ia]
              if amxZ >= bBoxMinZ and amnZ <= bBoxMaxZ then
                mA = mA + 1
                candSlotsA[mA] = ia
                if mA == 1 then
                  uMinXA, uMaxXA, uMinZA, uMaxZA = amnX, amxX, amnZ, amxZ
                else
                  if amnX < uMinXA then uMinXA = amnX end
                  if amxX > uMaxXA then uMaxXA = amxX end
                  if amnZ < uMinZA then uMinZA = amnZ end
                  if amxZ > uMaxZA then uMaxZA = amxZ end
                end
              end
            end
          end

          if mA > 0 then
            -- 用候选 A 的联合包围盒过滤 B 的候选刀
            local bMinXArr, bMaxXArr = cB.minX, cB.maxX
            local bMinZArr, bMaxZArr = cB.minZ, cB.maxZ
            local mB = 0
            for ib = 1, nB do
              if bMaxXArr[ib] >= uMinXA and bMinXArr[ib] <= uMaxXA
                and bMaxZArr[ib] >= uMinZA and bMinZArr[ib] <= uMaxZA
              then
                mB = mB + 1
                candSlotsB[mB] = ib
              end
            end

            if mB > 0 then
              local idA, idB = sA.userId, sB.userId
              local strA, strB = cA.uidStr, cB.uidStr
              local sameStr = (strA == strB)
              local swapped = strA > strB
              local id1, id2, str1, str2
              if swapped then
                id1, id2, str1, str2 = idB, idA, strB, strA
              else
                id1, id2, str1, str2 = idA, idB, strA, strB
              end
              local byId1 = cooldowns[id1]
              local pairCd = byId1 and byId1[id2] or nil

              local ax, az = sA.x, sA.z
              local rInA, rOutA = sA.rIn, sA.rOut
              local rInB, rOutB = sB.rIn, sB.rOut
              local subDThetaA, subDThetaB = cA.subDTheta, cB.subDTheta

              local aSlots, bSlots = cA.slots, cB.slots
              local aTheta0, bTheta0 = cA.theta0, cB.theta0
              local ax0_1, az0_1, ax0_2, az0_2 = cA.x0_1, cA.z0_1, cA.x0_2, cA.z0_2
              local axM_1, azM_1, axM_2, azM_2 = cA.xM_1, cA.zM_1, cA.xM_2, cA.zM_2
              local ax1_1, az1_1, ax1_2, az1_2 = cA.x1_1, cA.z1_1, cA.x1_2, cA.z1_2
              local bx0_1, bz0_1, bx0_2, bz0_2 = cB.x0_1, cB.z0_1, cB.x0_2, cB.z0_2
              local bxM_1, bzM_1, bxM_2, bzM_2 = cB.xM_1, cB.zM_1, cB.xM_2, cB.zM_2
              local bx1_1, bz1_1, bx1_2, bz1_2 = cB.x1_1, cB.z1_1, cB.x1_2, cB.z1_2

              for ca = 1, mA do
                local ia = candSlotsA[ca]
                local amnX, amxX = aMinXArr[ia], aMaxXArr[ia]
                local amnZ, amxZ = aMinZArr[ia], aMaxZArr[ia]
                local slotA = aSlots[ia]

                for cb = 1, mB do
                  local ib = candSlotsB[cb]
                  if amxX >= bMinXArr[ib] and bMaxXArr[ib] >= amnX
                    and amxZ >= bMinZArr[ib] and bMaxZArr[ib] >= amnZ
                  then
                    local slotB = bSlots[ib]
                    local sl1, sl2
                    if swapped or (sameStr and slotA > slotB) then
                      sl1, sl2 = slotB, slotA
                    else
                      sl1, sl2 = slotA, slotB
                    end

                    local onCd = false
                    if pairCd then
                      local lastHit = pairCd[sl1 * 64 + sl2]
                      if lastHit ~= nil and nowPlusEps < (lastHit + cdDuration) then
                        onCd = true
                      end
                    end

                    if not onCd then
                      if detect_substep_from_endpoints(
                        ax0_1[ia], az0_1[ia], ax0_2[ia], az0_2[ia],
                        axM_1[ia], azM_1[ia], axM_2[ia], azM_2[ia],
                        ax1_1[ia], az1_1[ia], ax1_2[ia], az1_2[ia],
                        bx0_1[ib], bz0_1[ib], bx0_2[ib], bz0_2[ib],
                        bxM_1[ib], bzM_1[ib], bxM_2[ib], bzM_2[ib],
                        bx1_1[ib], bz1_1[ib], bx1_2[ib], bz1_2[ib],
                        ax, az, rInA, rOutA, aTheta0[ia], subDThetaA,
                        bx, bz, rInB, rOutB, bTheta0[ib], subDThetaB
                      ) then
                        hitCount = hitCount + 1
                        hits[hitCount] = {
                          hash = clash_hash_ordered(tick, subStep, str1, sl1, str2, sl2),
                          sA = sA,
                          slotA = slotA,
                          sB = sB,
                          slotB = slotB,
                          id1 = id1,
                          slot1 = sl1,
                          id2 = id2,
                          slot2 = sl2,
                          s1 = str1,
                          s2 = str2,
                        }
                      end
                    end
                  end
                end
              end
            end
          end
        end
      end
    end
  end

  if hitCount > 1 then
    sort(hits, compare_clash_hits)
  end
  return hits
end

local function emit_blade_break_fx(fxEvents, ownerSnap, attackerId, slot)
  if not fxEvents then
    return
  end
  fxEvents[#fxEvents + 1] = {
    type = "blade_break",
    ownerId = ownerSnap.userId,
    attackerId = attackerId,
    slot = slot,
    remainingBlades = Combat.count_alive_blades(ownerSnap.player),
    x = ownerSnap.x,
    z = ownerSnap.z,
  }
end

---执行阶段 2（2 子步刀碰刀耐久互扣，D2 守恒，同子步确定性 hash 排序与碎刀标记）（R-011, R-022~024）
function Combat.step_blade_clash(combatState, snapshots, tick, now, fxEvents, neighborPairs)
  clear_clash_scratch()
  local changed = {}
  local pairsList = neighborPairs or Combat.collect_neighbor_pairs_flat(snapshots, nil, now)
  local pairCount = pairsList.flat and pairsList.count or #pairsList
  if pairCount == 0 then
    return changed
  end

  local substeps = Config.CLASH_SUBSTEPS
  local stepFraction = 1.0 / substeps
  local cooldowns = combatState.clashCooldowns

  local ok, err = pcall(function()
    for subStep = 1, substeps do
      local uStart = (subStep - 1) * stepFraction
      local hits = collect_substep_clash_hits(combatState, pairsList, tick, subStep, uStart, stepFraction, now)
      for hi = 1, #hits do
        local h = hits[hi]
        local pA = h.sA.player
        local pB = h.sB.player
        local durA = pA.blades[h.slotA + 1] or 0
        local durB = pB.blades[h.slotB + 1] or 0
        if durA > 0 and durB > 0 then
          mark_clash_cooldown(cooldowns, h.id1, h.slot1, h.id2, h.slot2, now)
          local loss = durA < durB and durA or durB
          local remA = durA - loss
          local remB = durB - loss
          pA.blades[h.slotA + 1] = remA
          pB.blades[h.slotB + 1] = remB
          changed[pA.userId] = true
          changed[pB.userId] = true

          if fxEvents then
            fxEvents[#fxEvents + 1] = {
              type = "blade_clash",
              tick = tick,
              subStep = subStep,
              playerA = pA.userId,
              slotA = h.slotA,
              playerB = pB.userId,
              slotB = h.slotB,
              loss = loss,
              remainA = remA,
              remainB = remB,
              x = (h.sA.x + h.sB.x) * 0.5,
              z = (h.sA.z + h.sB.z) * 0.5,
            }
          end
          if remA <= 0 then
            if not brokenInPrevSubstep[h.sA] then
              brokenInPrevSubstep[h.sA] = true
              brokenSnapCount = brokenSnapCount + 1
              brokenSnaps[brokenSnapCount] = h.sA
            end
            emit_blade_break_fx(fxEvents, h.sA, pB.userId, h.slotA)
          end
          if remB <= 0 then
            if not brokenInPrevSubstep[h.sB] then
              brokenInPrevSubstep[h.sB] = true
              brokenSnapCount = brokenSnapCount + 1
              brokenSnaps[brokenSnapCount] = h.sB
            end
            emit_blade_break_fx(fxEvents, h.sB, pA.userId, h.slotB)
          end
        end
      end
    end
  end)
  clear_clash_scratch()
  if not ok then
    error(err, 0)
  end

  return changed
end

local function mark_hit_guard(hitGuards, defId, atkId, now)
  local byDef = hitGuards[defId]
  if not byDef then
    byDef = {}
    hitGuards[defId] = byDef
  end
  byDef[atkId] = now
end

local function compare_body_hits(a, b)
  if a.uKey ~= b.uKey then
    return a.uKey < b.uKey
  end
  if a.atkStr ~= b.atkStr then
    return a.atkStr < b.atkStr
  end
  return a.defStr < b.defStr
end

---执行阶段 3（仅用未碎存活刀扫掠对方本体圆，受 0.25s 同攻击者保护，延迟统一扣血支持双杀）（R-025~R-029）
function Combat.step_body_combat(combatState, snapshots, now, fxEvents, neighborPairs)
  local damaged = {}
  local deaths = {}
  local pairsList = neighborPairs or Combat.collect_neighbor_pairs_flat(snapshots, nil, now)
  local isFlat = pairsList.flat == true
  local pairCount = isFlat and pairsList.count or #pairsList
  if pairCount == 0 then
    return damaged, deaths
  end

  local pairsA = isFlat and pairsList.a or nil
  local pairsB = isFlat and pairsList.b or nil
  local pairsDistSq = isFlat and pairsList.distSq or nil
  local shieldFiltered = isFlat and (pairsList.shieldFiltered == true) or false

  local pending = {}
  local pendingCount = 0
  local hitGuards = combatState.hitGuards
  local bodyRadius = Config.BODY_RADIUS
  local guardDuration = Config.HIT_GUARD_DURATION
  local nowPlusEps = now + TIME_EPS
  local sweptEarliest = Geometry.swept_blades_circle_earliest_hit

  for pi = 1, pairCount do
    local sA, sB
    if isFlat then
      sA = pairsA[pi]
      sB = pairsB[pi]
    else
      local pair = pairsList[pi]
      sA = pair.a
      sB = pair.b
    end
    local pA = sA.player
    local pB = sB.player
    local noShield = shieldFiltered
    if not noShield then
      local shieldA = pA.shieldEnd
      local shieldB = pB.shieldEnd
      noShield = (shieldA == nil or (shieldA - TIME_EPS) <= now)
        and (shieldB == nil or (shieldB - TIME_EPS) <= now)
    end
    if noShield then
      local ax, az = sA.x, sA.z
      local bx, bz = sB.x, sB.z
      local distSq
      if pairsDistSq ~= nil then
        distSq = pairsDistSq[pi]
      else
        local dx = bx - ax
        local dz = bz - az
        distSq = dx * dx + dz * dz
      end

      -- 方向 A -> B
      local reachA = sA.rOut + bodyRadius + GEO_EPS
      if distSq <= reachA * reachA then
        local idA = sA.userId
        local idB = sB.userId
        local byDef = hitGuards[idB]
        local lastHit = byDef and byDef[idA]
        if lastHit == nil or nowPlusEps >= (lastHit + guardDuration) then
          local bestU = sweptEarliest(
            ax, az, sA.rIn, sA.rOut,
            sA.thetaPrev, sA.dTheta,
            pA.blades, pA.stats.bladeCount,
            bx, bz, bodyRadius
          )
          if bestU ~= nil then
            mark_hit_guard(hitGuards, idB, idA, now)
            pendingCount = pendingCount + 1
            pending[pendingCount] = {
              atkSnap = sA,
              defSnap = sB,
              damage = pA.stats.bladeMaxDur,
              uHit = bestU,
              uKey = floor(bestU * 1e9 + 0.5),
              atkStr = tostring(idA),
              defStr = tostring(idB),
            }
          end
        end
      end

      -- 方向 B -> A
      local reachB = sB.rOut + bodyRadius + GEO_EPS
      if distSq <= reachB * reachB then
        local idA = sA.userId
        local idB = sB.userId
        local byDef = hitGuards[idA]
        local lastHit = byDef and byDef[idB]
        if lastHit == nil or nowPlusEps >= (lastHit + guardDuration) then
          local bestU = sweptEarliest(
            bx, bz, sB.rIn, sB.rOut,
            sB.thetaPrev, sB.dTheta,
            pB.blades, pB.stats.bladeCount,
            ax, az, bodyRadius
          )
          if bestU ~= nil then
            mark_hit_guard(hitGuards, idA, idB, now)
            pendingCount = pendingCount + 1
            pending[pendingCount] = {
              atkSnap = sB,
              defSnap = sA,
              damage = pB.stats.bladeMaxDur,
              uHit = bestU,
              uKey = floor(bestU * 1e9 + 0.5),
              atkStr = tostring(idB),
              defStr = tostring(idA),
            }
          end
        end
      end
    end
  end

  if pendingCount == 0 then
    return damaged, deaths
  end
  if pendingCount > 1 then
    sort(pending, compare_body_hits)
  end

  local killerByVictim = {}
  local deathCount = 0
  for i = 1, pendingCount do
    local h = pending[i]
    local def = h.defSnap.player
    local prevHp = def.health
    local nextHp = prevHp - h.damage
    if nextHp < 0 then nextHp = 0 end
    def.health = nextHp
    damaged[def.userId] = true

    if fxEvents then
      local dx = h.defSnap.x - h.atkSnap.x
      local dz = h.defSnap.z - h.atkSnap.z
      local distSq = dx * dx + dz * dz
      local hitDirX, hitDirZ = 0.0, 0.0
      if distSq > 1e-8 then
        local invDist = 1.0 / sqrt(distSq)
        hitDirX = dx * invDist
        hitDirZ = dz * invDist
      end
      fxEvents[#fxEvents + 1] = {
        type = "player_hit",
        attackerId = h.atkSnap.userId,
        victimId = h.defSnap.userId,
        damage = h.damage,
        health = nextHp,
        maxHealth = def.stats.maxHealth,
        x = h.defSnap.x,
        z = h.defSnap.z,
        hitDirX = hitDirX,
        hitDirZ = hitDirZ,
        attackerX = h.atkSnap.x,
        attackerZ = h.atkSnap.z,
      }
    end

    if prevHp > 0 and nextHp <= 0 then
      killerByVictim[def.userId] = h.atkSnap.userId
      deathCount = deathCount + 1
      deaths[deathCount] = {
        victimSnap = h.defSnap,
        killerSnap = h.atkSnap,
        isDoubleKill = false,
      }
    end
  end

  for i = 1, deathCount do
    local d = deaths[i]
    local vid = d.victimSnap.userId
    local kid = d.killerSnap and d.killerSnap.userId
    if kid and killerByVictim[kid] == vid then
      d.isDoubleKill = true
    end
  end

  return damaged, deaths
end

local function is_touching_soul_orb(snap, orb, distSq)
  if not Geometry.height_diff_ok(snap.y, orb.y) then
    return false
  end
  local bodyReach = Config.BODY_RADIUS + Config.SOUL_ORB_RADIUS + 1e-6
  if distSq <= bodyReach * bodyReach then
    return true
  end
  local bladeReach = snap.rOut + Config.SOUL_ORB_RADIUS + 1e-6
  if distSq > bladeReach * bladeReach then
    return false
  end
  local p = snap.player
  return Geometry.swept_blades_circle_any_hit(
    snap.x, snap.z, snap.rIn, snap.rOut,
    snap.thetaPrev, snap.dTheta,
    p.blades, p.stats.bladeCount,
    orb.x, orb.z, Config.SOUL_ORB_RADIUS
  )
end

---在空间网格的精确包围盒内查找同帧触碰灵魂球的唯一获胜玩家快照（与全量扫描 100% 等价）
function Combat.find_soul_orb_picker_in_grid(grid, snapshots, orb)
  if not grid then
    return Combat.find_soul_orb_picker(snapshots, orb)
  end
  local orbX, orbY, orbZ = orb.x, orb.y or 0, orb.z
  local orbRadius = Config.SOUL_ORB_RADIUS
  local maxHeightDiff = Config.MAX_HEIGHT_DIFF
  local bodyReach = Config.BODY_RADIUS + orbRadius + 1e-6
  local bodyReachSq = bodyReach * bodyReach
  local reach = (grid.maxROut or 0.0) + orbRadius + 1e-6
  local half = Config.ARENA_HALF_EXTENT
  local invCell = 1.0 / Config.GRID_CELL_SIZE
  local gridSize = Config.GRID_SIZE
  local maxIdx = gridSize - 1
  local xMin = floor((orbX - reach + half) * invCell)
  local xMax = floor((orbX + reach + half) * invCell)
  local zMin = floor((orbZ - reach + half) * invCell)
  local zMax = floor((orbZ + reach + half) * invCell)
  if xMin < 0 then xMin = 0 elseif xMin > maxIdx then xMin = maxIdx end
  if xMax < 0 then xMax = 0 elseif xMax > maxIdx then xMax = maxIdx end
  if zMin < 0 then zMin = 0 elseif zMin > maxIdx then zMin = maxIdx end
  if zMax < 0 then zMax = 0 elseif zMax > maxIdx then zMax = maxIdx end

  local cells = grid.cells
  local lens = grid.lens
  local aliveState = Config.PLAYER_STATE.ALIVE
  local sweptAny = Geometry.swept_blades_circle_any_hit
  local bestSnap = nil
  local bestDistSq = nil
  local bestUidStr = nil

  for gx = xMin, xMax do
    local rowBase = gx * gridSize
    for gz = zMin, zMax do
      local key = rowBase + gz
      local len = lens[key]
      if len and len > 0 then
        local bucket = cells[key]
        for bi = 1, len do
          local snap = bucket[bi]
          local p = snap.player
          if p and p.state == aliveState then
            local dy = (snap.y or 0) - orbY
            if dy < 0 then dy = -dy end
            if dy <= maxHeightDiff then
              local dx = snap.x - orbX
              local dz = snap.z - orbZ
              local d2 = dx * dx + dz * dz
              local touched = false
              if d2 <= bodyReachSq then
                touched = true
              else
                local bladeReach = snap.rOut + orbRadius + 1e-6
                if d2 <= bladeReach * bladeReach then
                  touched = sweptAny(
                    snap.x, snap.z, snap.rIn, snap.rOut,
                    snap.thetaPrev, snap.dTheta,
                    p.blades, p.stats.bladeCount,
                    orbX, orbZ, orbRadius
                  )
                end
              end
              if touched then
                local uidStr = tostring(snap.userId)
                local isBetter = false
                if not bestSnap then
                  isBetter = true
                elseif abs(d2 - bestDistSq) > 1e-9 then
                  isBetter = d2 < bestDistSq
                else
                  isBetter = uidStr < bestUidStr
                end
                if isBetter then
                  bestSnap = snap
                  bestDistSq = d2
                  bestUidStr = uidStr
                end
              end
            end
          end
        end
      end
    end
  end

  return bestSnap
end

---查找同帧触碰指定灵魂强化球的唯一获胜玩家快照（距离最近优先，相等按 UserId 字典序裁决）（R-029a）
function Combat.find_soul_orb_picker(snapshots, orb)
  local bestSnap = nil
  local bestDistSq = nil
  local bestUidStr = nil

  for _, snap in ipairs(snapshots) do
    local p = snap.player
    if p and p.state == Config.PLAYER_STATE.ALIVE then
      local d2 = Geometry.xz_distance_sq(snap.x, snap.z, orb.x, orb.z)
      if is_touching_soul_orb(snap, orb, d2) then
        local uidStr = tostring(snap.userId)
        local isBetter = false
        if not bestSnap then
          isBetter = true
        elseif math.abs(d2 - bestDistSq) > 1e-9 then
          isBetter = d2 < bestDistSq
        else
          isBetter = uidStr < bestUidStr
        end
        if isBetter then
          bestSnap = snap
          bestDistSq = d2
          bestUidStr = uidStr
        end
      end
    end
  end

  return bestSnap
end

---从升级道具 1~6 中等概率随机抽取 1 项（R-029a）
function Combat.roll_soul_orb_upgrade(randFn)
  local minT = Config.SOUL_ORB_UPGRADE_MIN
  local maxT = Config.SOUL_ORB_UPGRADE_MAX
  local span = maxT - minT + 1
  local r = math.max(0.0, math.min(1.0 - 1e-12, randFn()))
  return minT + math.floor(r * span)
end

return Combat
