local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Protocol = require("common.protocol.api").Protocol
local SpatialGrid = require("server.core.api").SpatialGrid

local Combat = {}

local floor = math.floor
local ceil = math.ceil
local sqrt = math.sqrt
local abs = math.abs
local cos = math.cos
local sin = math.sin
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
local TIME_EPS = 1e-9
local CAPSULE_EPS = 1e-4
local CAPSULE_MAX_DEPTH = 5
local CAPSULE_STOP_ARC = 0.015

local seg_seg_closest_2d = Geometry.seg_seg_closest_2d
local DEFAULT_CONTACT_OFFSET = Config.BLADE_CLASH_CONTACT_OFFSET or 0.0
local BLADE_HEIGHT_OFFSET = Config.BLADE_HEIGHT_OFFSET or 0.0
local SPAWN_DEFAULT_Y = Config.SPAWN_DEFAULT_Y or 2.0
local GRID_CELL_SIZE = Config.GRID_CELL_SIZE or 20.0

local FX_TYPE_BLADE_BREAK = Protocol.FX_EVENT_TYPE.BLADE_BREAK
local FX_TYPE_BLADE_CLASH = Protocol.FX_EVENT_TYPE.BLADE_CLASH
local FX_TYPE_PLAYER_HIT = Protocol.FX_EVENT_TYPE.PLAYER_HIT
local build_fx_event = Protocol.build_fx_event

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

local fallbackGrid = SpatialGrid.new()
local neighborCandBuf = {}
local flatPairsBuf = {
  flat = true,
  shieldFiltered = false,
  a = {},
  b = {},
  distSq = {},
  count = 0,
}

local bladeCachePool = {}
local bladeCacheBySnap = {}
local bladeCachedSnaps = {}
local bladeCacheCount = 0
local brokenInPrevSubstep = {}
local brokenSnaps = {}
local brokenSnapCount = 0
local candSlotsA = {}
local candSlotsB = {}
local capStU0 = {}
local capStU1 = {}
local capStD0 = {}
local capStD1 = {}
local capStDep = {}
local pairExtBuf = {}

local function snap_contact_offset(snap)
  local off = snap.contactOffset
  if off == nil then
    off = Config.BLADE_CLASH_CONTACT_OFFSET
    if off == nil then
      off = DEFAULT_CONTACT_OFFSET
    end
  end
  if off < 0.0 then
    return 0.0
  end
  return off
end

local function snap_tick_disp(snap)
  local d = snap.disp
  if d ~= nil then
    return d > 0.0 and d or 0.0
  end
  local px = snap.prevX
  local pz = snap.prevZ
  if px == nil or pz == nil then
    return 0.0
  end
  local dx = snap.x - px
  local dz = snap.z - pz
  local d2 = dx * dx + dz * dz
  if d2 <= 0.0 then
    return 0.0
  end
  return sqrt(d2)
end

Combat.grid_coords = SpatialGrid.cell_coords

function Combat.new_state()
  return {
    clashCooldowns = {},
    hitGuards = {},
  }
end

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

function Combat.is_invulnerable(player, now)
  if not player then
    return false
  end
  return player.invulnerableEnd ~= nil and (player.invulnerableEnd - TIME_EPS) > now
end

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
  h = mix_int(h, floor(h / 256))
  h = mix_int(h, h % 131071)
  return h
end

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

function Combat.collect_neighbor_pairs_flat(snapshots, prebuiltGrid, now)
  local count = #snapshots
  if count < 2 then
    flatPairsBuf.count = 0
    flatPairsBuf.shieldFiltered = (now ~= nil)
    return flatPairsBuf
  end

  local grid
  if prebuiltGrid and prebuiltGrid.snapCount == count then
    grid = prebuiltGrid
  else
    grid = SpatialGrid.rebuild_snapshots(fallbackGrid, snapshots, count)
  end

  local maxHeightDiff = Config.MAX_HEIGHT_DIFF
  local coordX = grid.coordX
  local coordZ = grid.coordZ
  local outA = flatPairsBuf.a
  local outB = flatPairsBuf.b
  local outDistSq = flatPairsBuf.distSq
  local pairCount = 0

  local maxExt = 0.0
  for i = 1, count do
    local s = snapshots[i]
    local ext = (s.rOut or 0.0) + snap_contact_offset(s) + snap_tick_disp(s)
    pairExtBuf[i] = ext
    if ext > maxExt then
      maxExt = ext
    end
  end

  for i = 1, count do
    local sA = snapshots[i]
    local pA = sA.player
    local invulA = pA and pA.invulnerableEnd
    if now == nil or invulA == nil or (invulA - TIME_EPS) <= now then
      local ax = sA.x
      local ay = sA.y or 0
      local az = sA.z
      local extAEps = pairExtBuf[i] + 1e-6
      local reachMax = extAEps + maxExt
      local ring = (reachMax > GRID_CELL_SIZE) and ceil(reachMax / GRID_CELL_SIZE) or 1
      local candCount = SpatialGrid.query_ring_raw(grid, coordX[i], coordZ[i], ring, neighborCandBuf)
      for bi = 1, candCount do
        local sB = neighborCandBuf[bi]
        local j = sB._snapIdx
        if j > i then
          local pB = sB.player
          local invulB = pB and pB.invulnerableEnd
          if now == nil or invulB == nil or (invulB - TIME_EPS) <= now then
            local dy = ay - (sB.y or 0)
            if dy < 0 then dy = -dy end
            if dy <= maxHeightDiff then
              local reach = extAEps + pairExtBuf[j]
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

  flatPairsBuf.count = pairCount
  flatPairsBuf.shieldFiltered = (now ~= nil)
  return flatPairsBuf
end

---按参与拼刀快照的最大刀尖位移上界（旋转弧长 + 线性位移）计算自适应子步数。
function Combat.compute_adaptive_substeps(pairsOrSnapshots)
  local minSub = Config.CLASH_SUBSTEPS_MIN or Config.CLASH_SUBSTEPS or 2
  local maxSub = Config.CLASH_SUBSTEPS_MAX or 6
  if maxSub < minSub then
    maxSub = minSub
  end
  local maxArc = Config.CLASH_SUBSTEP_MAX_ARC or 0.65
  if not pairsOrSnapshots or maxArc <= 1e-9 then
    return minSub
  end

  local maxTipMove = 0.0
  if pairsOrSnapshots.flat == true then
    local n = pairsOrSnapshots.count or 0
    local arrA = pairsOrSnapshots.a
    local arrB = pairsOrSnapshots.b
    for i = 1, n do
      local sA = arrA[i]
      local mA = (sA.rOut or 0.0) * abs(sA.dTheta or 0.0) + snap_tick_disp(sA)
      if mA > maxTipMove then maxTipMove = mA end
      local sB = arrB[i]
      local mB = (sB.rOut or 0.0) * abs(sB.dTheta or 0.0) + snap_tick_disp(sB)
      if mB > maxTipMove then maxTipMove = mB end
    end
  else
    local n = #pairsOrSnapshots
    for i = 1, n do
      local item = pairsOrSnapshots[i]
      if item and item.a ~= nil and item.b ~= nil then
        local sA, sB = item.a, item.b
        local mA = (sA.rOut or 0.0) * abs(sA.dTheta or 0.0) + snap_tick_disp(sA)
        if mA > maxTipMove then maxTipMove = mA end
        local mB = (sB.rOut or 0.0) * abs(sB.dTheta or 0.0) + snap_tick_disp(sB)
        if mB > maxTipMove then maxTipMove = mB end
      elseif item then
        local m = (item.rOut or 0.0) * abs(item.dTheta or 0.0) + snap_tick_disp(item)
        if m > maxTipMove then maxTipMove = m end
      end
    end
  end

  if maxTipMove <= 0.0 then
    return minSub
  end
  local substeps = ceil(maxTipMove / maxArc)
  if substeps < minSub then
    return minSub
  end
  if substeps > maxSub then
    return maxSub
  end
  return substeps
end

-- 2D 胶囊 Minkowski Sum 窄相求解器（Lipschitz 分支定界 + 叶子二次极小值补查）。
-- 归约为子步 u ∈ [0, 1] 内最小线段距 d(u) <= R (= rCapA + rCapB)，返回：
--   hit (bool), uHit (子步局部 TOI ∈ [0, 1]), cx, cz (Contact Manifold 接触点)
local function detect_substep_capsule(
  ax0, az0, ax02, az02, ax1, az1, ax12, az12,
  bx0, bz0, bx02, bz02, bx1, bz1, bx12, bz12,
  pxA0, pzA0, subDxA, subDzA, rInA, rOutA, theta0A, subDThetaA,
  pxB0, pzB0, subDxB, subDzB, rInB, rOutB, theta0B, subDThetaB,
  R, wA, lipSub
)
  local R2 = R * R + GEO_EPS
  local d2_0, axA0, azA0, bxB0, bzB0 = seg_seg_closest_2d(
    ax0, az0, ax02, az02,
    bx0, bz0, bx02, bz02
  )
  if d2_0 <= R2 then
    return true, 0.0, axA0 + (bxB0 - axA0) * wA, azA0 + (bzB0 - azA0) * wA
  end

  -- 严格单端点 Lipschitz 拒绝：若 d(0) > R + L，则 [0, 1] 内必然无接触
  local singleThr = R + lipSub + CAPSULE_EPS
  local singleThrSq = singleThr * singleThr
  if d2_0 > singleThrSq then
    return false, nil, nil, nil
  end

  local d2_1, axA1, azA1, bxB1, bzB1 = seg_seg_closest_2d(
    ax1, az1, ax12, az12,
    bx1, bz1, bx12, bz12
  )
  if d2_1 > singleThrSq then
    return false, nil, nil, nil
  end

  local d0 = sqrt(d2_0)
  local d1 = sqrt(d2_1)
  local twoR = 2.0 * R + CAPSULE_EPS
  if d0 + d1 - lipSub > twoR then
    return false, nil, nil, nil
  end

  local top = 1
  capStU0[1] = 0.0
  capStU1[1] = 1.0
  capStD0[1] = d0
  capStD1[1] = d1
  capStDep[1] = 0

  local foundU, foundX, foundZ = nil, nil, nil
  local maxDepth = CAPSULE_MAX_DEPTH
  local stopArc = CAPSULE_STOP_ARC

  while top > 0 do
    local ua = capStU0[top]
    local ub = capStU1[top]
    local da = capStD0[top]
    local db = capStD1[top]
    local dep = capStDep[top]
    top = top - 1

    local span = ub - ua
    if (not foundU or ua < foundU) and (da + db - lipSub * span <= twoR) then
      local um = 0.5 * (ua + ub)
      local angA = theta0A + subDThetaA * um
      local angB = theta0B + subDThetaB * um
      local cA, sA = cos(angA), sin(angA)
      local cB, sB = cos(angB), sin(angB)
      local pAx, pAz = pxA0 + subDxA * um, pzA0 + subDzA * um
      local pBx, pBz = pxB0 + subDxB * um, pzB0 + subDzB * um
      local d2m, cxA, czA, cxB, czB = seg_seg_closest_2d(
        pAx + cA * rInA, pAz + sA * rInA, pAx + cA * rOutA, pAz + sA * rOutA,
        pBx + cB * rInB, pBz + sB * rInB, pBx + cB * rOutB, pBz + sB * rOutB
      )
      if d2m <= R2 then
        foundU = um
        foundX = cxA + (cxB - cxA) * wA
        foundZ = czA + (czB - czA) * wA
        if dep < maxDepth and (um - ua) * lipSub > stopArc then
          top = top + 1
          capStU0[top] = ua
          capStU1[top] = um
          capStD0[top] = da
          capStD1[top] = sqrt(d2m)
          capStDep[top] = dep + 1
        end
      elseif dep < maxDepth and span * lipSub > stopArc then
        local dm = sqrt(d2m)
        -- 先压右半再压左半，优先搜索更早的 TOI
        local halfSpan = span * 0.5
        if dm + db - lipSub * halfSpan <= twoR then
          top = top + 1
          capStU0[top] = um
          capStU1[top] = ub
          capStD0[top] = dm
          capStD1[top] = db
          capStDep[top] = dep + 1
        end
        if da + dm - lipSub * halfSpan <= twoR then
          top = top + 1
          capStU0[top] = ua
          capStU1[top] = um
          capStD0[top] = da
          capStD1[top] = dm
          capStDep[top] = dep + 1
        end
      else
        -- 叶子区间三点抛物线极小值补查：保证 R == 0 或极窄掠射不漏判
        local y0 = da * da
        local y1 = db * db
        local quadDen = y0 - 2.0 * d2m + y1
        if quadDen > 1e-12 then
          local uOpt = um + 0.25 * span * (y0 - y1) / quadDen
          if uOpt > ua and uOpt < ub and (not foundU or uOpt < foundU) then
            local oAngA = theta0A + subDThetaA * uOpt
            local oAngB = theta0B + subDThetaB * uOpt
            local ocA, osA = cos(oAngA), sin(oAngA)
            local ocB, osB = cos(oAngB), sin(oAngB)
            local opAx, opAz = pxA0 + subDxA * uOpt, pzA0 + subDzA * uOpt
            local opBx, opBz = pxB0 + subDxB * uOpt, pzB0 + subDzB * uOpt
            local d2o, ocxA, oczA, ocxB, oczB = seg_seg_closest_2d(
              opAx + ocA * rInA, opAz + osA * rInA, opAx + ocA * rOutA, opAz + osA * rOutA,
              opBx + ocB * rInB, opBz + osB * rInB, opBx + ocB * rOutB, opBz + osB * rOutB
            )
            if d2o <= R2 then
              foundU = uOpt
              foundX = ocxA + (ocxB - ocxA) * wA
              foundZ = oczA + (oczB - oczA) * wA
            end
          end
        end
      end
    end
  end

  if foundU then
    return true, foundU, foundX, foundZ
  end
  if d2_1 <= R2 then
    return true, 1.0, axA1 + (bxB1 - axA1) * wA, azA1 + (bzB1 - azA1) * wA
  end
  return false, nil, nil, nil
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
  if a.uKey ~= b.uKey then
    return a.uKey < b.uKey
  end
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
      px0 = 0.0,
      pz0 = 0.0,
      px1 = 0.0,
      pz1 = 0.0,
      subDx = 0.0,
      subDz = 0.0,
      contactOffset = 0.0,
      subLip = 0.0,
      ch = 1.0,
      sh = 0.0,
      pad = 0.0,
      fullCircle = false,
      fullR = 0.0,
      fullMinX = 0.0,
      fullMaxX = 0.0,
      fullMinZ = 0.0,
      fullMaxZ = 0.0,
      subDTheta = 0.0,
      count = 0,
      slots = {},
      theta0 = {},
      x0_1 = {}, z0_1 = {}, x0_2 = {}, z0_2 = {},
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

  local curX, curZ = snap.x, snap.z
  local prevX = snap.prevX ~= nil and snap.prevX or curX
  local prevZ = snap.prevZ ~= nil and snap.prevZ or curZ
  local totalDx = curX - prevX
  local totalDz = curZ - prevZ
  local subDx = totalDx * stepFraction
  local subDz = totalDz * stepFraction
  local px0 = prevX + totalDx * uStart
  local pz0 = prevZ + totalDz * uStart
  local pxM = px0 + subDx * 0.5
  local pzM = pz0 + subDz * 0.5
  local px1 = px0 + subDx
  local pz1 = pz0 + subDz
  local subDisp = (subDx ~= 0.0 or subDz ~= 0.0) and sqrt(subDx * subDx + subDz * subDz) or 0.0
  local contactOffset = snap_contact_offset(snap)

  local rIn, rOut = snap.rIn, snap.rOut
  local dTheta = snap.dTheta
  local subDTheta = dTheta * stepFraction
  local absSub = subDTheta < 0 and -subDTheta or subDTheta

  rec.px0, rec.pz0 = px0, pz0
  rec.px1, rec.pz1 = px1, pz1
  rec.subDx, rec.subDz = subDx, subDz
  rec.contactOffset = contactOffset
  rec.subDTheta = subDTheta
  rec.subLip = subDisp + rOut * absSub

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

  local fullCircle = absSub > TWO_PI
  local pad = 0.0
  local fullR = rOut + contactOffset + 1e-3
  local fullMinX, fullMaxX, fullMinZ, fullMaxZ = 0.0, 0.0, 0.0, 0.0
  if fullCircle then
    local minPx = px0 < px1 and px0 or px1
    local maxPx = px0 > px1 and px0 or px1
    local minPz = pz0 < pz1 and pz0 or pz1
    local maxPz = pz0 > pz1 and pz0 or pz1
    fullMinX, fullMaxX = minPx - fullR, maxPx + fullR
    fullMinZ, fullMaxZ = minPz - fullR, maxPz + fullR
  else
    local q = absSub * 0.25
    if q > HALF_PI then q = HALF_PI end
    pad = rOut * (1.0 - cos(q)) + contactOffset + 1e-3
  end
  rec.fullCircle = fullCircle
  rec.fullR = fullR
  rec.pad = pad
  rec.fullMinX = fullMinX
  rec.fullMaxX = fullMaxX
  rec.fullMinZ = fullMinZ
  rec.fullMaxZ = fullMaxZ

  local slots = rec.slots
  local theta0Arr = rec.theta0
  local x0_1Arr, z0_1Arr, x0_2Arr, z0_2Arr = rec.x0_1, rec.z0_1, rec.x0_2, rec.z0_2
  local x1_1Arr, z1_1Arr, x1_2Arr, z1_2Arr = rec.x1_1, rec.z1_1, rec.x1_2, rec.z1_2
  local minXArr, maxXArr, minZArr, maxZArr = rec.minX, rec.maxX, rec.minZ, rec.maxZ

  local k = 0
  for slot = 0, cnt - 1 do
    local dur = blades[slot + 1]
    if dur and dur > 0 then
      k = k + 1
      slots[k] = slot
      theta0Arr[k] = (base + stepAng * slot) % TWO_PI

      local ax0, az0 = px0 + c0 * rIn, pz0 + s0 * rIn
      local ax02, az02 = px0 + c0 * rOut, pz0 + s0 * rOut
      local axM, azM = pxM + cM * rIn, pzM + sM * rIn
      local axM2, azM2 = pxM + cM * rOut, pzM + sM * rOut
      local ax1, az1 = px1 + c1 * rIn, pz1 + s1 * rIn
      local ax12, az12 = px1 + c1 * rOut, pz1 + s1 * rOut

      x0_1Arr[k], z0_1Arr[k], x0_2Arr[k], z0_2Arr[k] = ax0, az0, ax02, az02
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
  local subDx, subDz = prevRec.subDx, prevRec.subDz
  local px0, pz0 = prevRec.px1, prevRec.pz1
  local pxM, pzM = px0 + subDx * 0.5, pz0 + subDz * 0.5
  local px1, pz1 = px0 + subDx, pz0 + subDz
  prevRec.px0, prevRec.pz0 = px0, pz0
  prevRec.px1, prevRec.pz1 = px1, pz1

  local ch, sh = prevRec.ch, prevRec.sh
  local subDTheta = prevRec.subDTheta
  local fullCircle = prevRec.fullCircle
  local pad = prevRec.pad
  local fullMinX, fullMaxX, fullMinZ, fullMaxZ = prevRec.fullMinX, prevRec.fullMaxX, prevRec.fullMinZ, prevRec.fullMaxZ
  if fullCircle then
    local fullR = prevRec.fullR
    local minPx = px0 < px1 and px0 or px1
    local maxPx = px0 > px1 and px0 or px1
    local minPz = pz0 < pz1 and pz0 or pz1
    local maxPz = pz0 > pz1 and pz0 or pz1
    fullMinX, fullMaxX = minPx - fullR, maxPx + fullR
    fullMinZ, fullMaxZ = minPz - fullR, maxPz + fullR
    prevRec.fullMinX, prevRec.fullMaxX = fullMinX, fullMaxX
    prevRec.fullMinZ, prevRec.fullMaxZ = fullMinZ, fullMaxZ
  end

  local slots = prevRec.slots
  local theta0Arr = prevRec.theta0
  local x0_1Arr, z0_1Arr, x0_2Arr, z0_2Arr = prevRec.x0_1, prevRec.z0_1, prevRec.x0_2, prevRec.z0_2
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

      local dx0, dz0 = ax0 - px0, az0 - pz0
      local dxM = dx0 * ch - dz0 * sh
      local dzM = dz0 * ch + dx0 * sh
      local axM, azM = pxM + dxM, pzM + dzM

      local dx02, dz02 = ax02 - px0, az02 - pz0
      local dxM2 = dx02 * ch - dz02 * sh
      local dzM2 = dz02 * ch + dx02 * sh
      local axM2, azM2 = pxM + dxM2, pzM + dzM2

      local ax1 = px1 + (dxM * ch - dzM * sh)
      local az1 = pz1 + (dzM * ch + dxM * sh)
      local ax12 = px1 + (dxM2 * ch - dzM2 * sh)
      local az12 = pz1 + (dzM2 * ch + dxM2 * sh)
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
      local invulA = pA.invulnerableEnd
      local invulB = pB.invulnerableEnd
      noShield = (invulA == nil or (invulA - TIME_EPS) <= now)
        and (invulB == nil or (invulB - TIME_EPS) <= now)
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
          local bMinPx = cB.px0 < cB.px1 and cB.px0 or cB.px1
          local bMaxPx = cB.px0 > cB.px1 and cB.px0 or cB.px1
          local bMinPz = cB.pz0 < cB.pz1 and cB.pz0 or cB.pz1
          local bMaxPz = cB.pz0 > cB.pz1 and cB.pz0 or cB.pz1
          local bReach = sB.rOut + cB.contactOffset + 1e-3
          local bBoxMinX, bBoxMaxX = bMinPx - bReach, bMaxPx + bReach
          local bBoxMinZ, bBoxMaxZ = bMinPz - bReach, bMaxPz + bReach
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

              local pxA0, pzA0 = cA.px0, cA.pz0
              local subDxA, subDzA = cA.subDx, cA.subDz
              local pxB0, pzB0 = cB.px0, cB.pz0
              local subDxB, subDzB = cB.subDx, cB.subDz
              local rInA, rOutA = sA.rIn, sA.rOut
              local rInB, rOutB = sB.rIn, sB.rOut
              local subDThetaA, subDThetaB = cA.subDTheta, cB.subDTheta
              local rCapA, rCapB = cA.contactOffset, cB.contactOffset
              local R = rCapA + rCapB
              local wA = (R > GEO_EPS) and (rCapA / R) or 0.5
              local lipSub = cA.subLip + cB.subLip

              local aSlots, bSlots = cA.slots, cB.slots
              local aTheta0, bTheta0 = cA.theta0, cB.theta0
              local ax0_1, az0_1, ax0_2, az0_2 = cA.x0_1, cA.z0_1, cA.x0_2, cA.z0_2
              local ax1_1, az1_1, ax1_2, az1_2 = cA.x1_1, cA.z1_1, cA.x1_2, cA.z1_2
              local bx0_1, bz0_1, bx0_2, bz0_2 = cB.x0_1, cB.z0_1, cB.x0_2, cB.z0_2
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
                      local hit, uHit, cx, cz = detect_substep_capsule(
                        ax0_1[ia], az0_1[ia], ax0_2[ia], az0_2[ia],
                        ax1_1[ia], az1_1[ia], ax1_2[ia], az1_2[ia],
                        bx0_1[ib], bz0_1[ib], bx0_2[ib], bz0_2[ib],
                        bx1_1[ib], bz1_1[ib], bx1_2[ib], bz1_2[ib],
                        pxA0, pzA0, subDxA, subDzA, rInA, rOutA, aTheta0[ia], subDThetaA,
                        pxB0, pzB0, subDxB, subDzB, rInB, rOutB, bTheta0[ib], subDThetaB,
                        R, wA, lipSub
                      )
                      if hit then
                        local uVal = uHit or 0.0
                        hitCount = hitCount + 1
                        hits[hitCount] = {
                          uHit = uVal,
                          uKey = floor(uVal * 1e6 + 0.5),
                          cx = cx,
                          cz = cz,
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
  fxEvents[#fxEvents + 1] = build_fx_event(FX_TYPE_BLADE_BREAK, {
    ownerId = ownerSnap.userId,
    attackerId = attackerId,
    slot = slot,
    remainingBlades = Combat.count_alive_blades(ownerSnap.player),
    x = ownerSnap.x,
    z = ownerSnap.z,
  })
end

function Combat.step_blade_clash(combatState, snapshots, tick, now, fxEvents, neighborPairs)
  clear_clash_scratch()
  local changed = {}
  local pairsList = neighborPairs or Combat.collect_neighbor_pairs_flat(snapshots, nil, now)
  local pairCount = pairsList.flat and pairsList.count or #pairsList
  if pairCount == 0 then
    return changed
  end

  local substeps = Combat.compute_adaptive_substeps(pairsList)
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
            local contactX = h.cx ~= nil and h.cx or ((h.sA.x + h.sB.x) * 0.5)
            local contactZ = h.cz ~= nil and h.cz or ((h.sA.z + h.sB.z) * 0.5)
            local contactY = ((h.sA.y or SPAWN_DEFAULT_Y) + (h.sB.y or SPAWN_DEFAULT_Y)) * 0.5 + BLADE_HEIGHT_OFFSET
            local toi = uStart + (h.uHit or 0.0) * stepFraction
            fxEvents[#fxEvents + 1] = build_fx_event(FX_TYPE_BLADE_CLASH, {
              tick = tick,
              subStep = subStep,
              toi = toi,
              playerA = pA.userId,
              slotA = h.slotA,
              playerB = pB.userId,
              slotB = h.slotB,
              loss = loss,
              remainA = remA,
              remainB = remB,
              x = contactX,
              y = contactY,
              z = contactZ,
            })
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
    local bodyRadiusA = sA.bodyRadius or (pA.stats and pA.stats.bodyRadius) or Config.BODY_RADIUS
    local bodyRadiusB = sB.bodyRadius or (pB.stats and pB.stats.bodyRadius) or Config.BODY_RADIUS
    local noShield = shieldFiltered
    if not noShield then
      local invulA = pA.invulnerableEnd
      local invulB = pB.invulnerableEnd
      noShield = (invulA == nil or (invulA - TIME_EPS) <= now)
        and (invulB == nil or (invulB - TIME_EPS) <= now)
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

      local reachA = sA.rOut + bodyRadiusB + GEO_EPS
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
            bx, bz, bodyRadiusB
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

      local reachB = sB.rOut + bodyRadiusA + GEO_EPS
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
            ax, az, bodyRadiusA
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
      fxEvents[#fxEvents + 1] = build_fx_event(FX_TYPE_PLAYER_HIT, {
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
      })
    end

    if prevHp > 0 and nextHp <= 0 then
      killerByVictim[def.userId] = h.atkSnap.userId
      deathCount = deathCount + 1
      deaths[deathCount] = {
        victimSnap = h.defSnap,
        killerSnap = h.atkSnap,
        isMutualKill = false,
      }
    end
  end

  for i = 1, deathCount do
    local d = deaths[i]
    local vid = d.victimSnap.userId
    local kid = d.killerSnap and d.killerSnap.userId
    if kid and killerByVictim[kid] == vid then
      d.isMutualKill = true
    end
  end

  return damaged, deaths
end

return Combat
