-- PvP 刀阵碰撞、空间网格、确定性 hash 与伤害结算纯逻辑（R-011~R-014, R-022~R-029a）
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")

local Combat = {}

local HASH_MOD = 2147483647
local HASH_SPLIT = 65536
local HASH_MULT = 48271
local GEO_EPS = 1e-9
local SUBSTEP_EPS = 1e-4
local TIME_EPS = 1e-9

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
  local hi = math.floor(h / HASH_SPLIT)
  local lo = h % HASH_SPLIT
  return (lo * 65521 + hi * 48271 + 1013904223) % HASH_MOD
end

local function mix_str(h, str)
  for i = 1, #str do
    h = mix_int(h, string.byte(str, i) * (i + 31))
  end
  return mix_int(h, #str)
end

---计算同子步多刀碰撞的确定性伪随机排序键（无静态 ID 偏置，对称于双方顺序）
function Combat.clash_hash(tick, subStep, idA, slotA, idB, slotB)
  local sa = tostring(idA)
  local sb = tostring(idB)
  local slA = slotA or 0
  local slB = slotB or 0
  if sa > sb or (sa == sb and slA > slB) then
    sa, sb = sb, sa
    slA, slB = slB, slA
  end

  local h = mix_int(17, tick or 0)
  h = mix_int(h, (subStep or 1) * 997)
  h = mix_str(h, sa)
  h = mix_int(h, slA + 1)
  h = mix_str(h, sb)
  h = mix_int(h, slB + 1)
  -- 二次雪崩混洗，消除相邻 tick 的线性相关性
  h = mix_int(h, math.floor(h / 256))
  h = mix_int(h, h % 131071)
  return h
end

---将世界 XZ 坐标映射至 20x20 空间网格坐标 [0..19, 0..19]
function Combat.grid_coords(x, z)
  local half = Config.ARENA_HALF_EXTENT
  local cellSize = Config.GRID_CELL_SIZE
  local maxIdx = Config.GRID_SIZE - 1
  local cx = math.max(0, math.min(maxIdx, math.floor((x + half) / cellSize)))
  local cz = math.max(0, math.min(maxIdx, math.floor((z + half) / cellSize)))
  return cx, cz
end

---构建 20x20 空间网格并收集高度差及圆包围盒粗筛通过的近邻玩家对
function Combat.collect_neighbor_pairs(snapshots)
  local count = #snapshots
  if count < 2 then
    return {}
  end

  local gridSize = Config.GRID_SIZE
  local cells = {}
  local coords = {}
  for i = 1, count do
    local s = snapshots[i]
    local cx, cz = Combat.grid_coords(s.x, s.z)
    coords[i] = { cx = cx, cz = cz }
    local key = cx * gridSize + cz
    local bucket = cells[key]
    if not bucket then
      bucket = {}
      cells[key] = bucket
    end
    bucket[#bucket + 1] = i
  end

  local pairsList = {}
  local maxIdx = gridSize - 1
  for i = 1, count do
    local sA = snapshots[i]
    local c = coords[i]
    local xMin = math.max(0, c.cx - 1)
    local xMax = math.min(maxIdx, c.cx + 1)
    local zMin = math.max(0, c.cz - 1)
    local zMax = math.min(maxIdx, c.cz + 1)
    for gx = xMin, xMax do
      for gz = zMin, zMax do
        local bucket = cells[gx * gridSize + gz]
        if bucket then
          for _, j in ipairs(bucket) do
            if j > i then
              local sB = snapshots[j]
              if Geometry.height_diff_ok(sA.y, sB.y) then
                local reach = (sA.rOut or 0) + (sB.rOut or 0) + 1e-6
                if Geometry.xz_distance_sq(sA.x, sA.z, sB.x, sB.z) <= reach * reach then
                  pairsList[#pairsList + 1] = { a = sA, b = sB }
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

local function same_side(v1, v2, eps)
  return (v1 > eps and v2 > eps) or (v1 < -eps and v2 < -eps)
end

local function cross2d(ax, az, bx, bz)
  return ax * bz - az * bx
end

---判定两条 2D 线段在允许误差 eps 下是否相交（含共线重叠与端点相触）
function Combat.segments_intersect_2d(ax1, az1, ax2, az2, bx1, bz1, bx2, bz2, eps)
  local e = eps or GEO_EPS
  local aMinX, aMaxX = math.min(ax1, ax2), math.max(ax1, ax2)
  local bMinX, bMaxX = math.min(bx1, bx2), math.max(bx1, bx2)
  if aMaxX + e < bMinX or bMaxX + e < aMinX then
    return false
  end

  local aMinZ, aMaxZ = math.min(az1, az2), math.max(az1, az2)
  local bMinZ, bMaxZ = math.min(bz1, bz2), math.max(bz1, bz2)
  if aMaxZ + e < bMinZ or bMaxZ + e < aMinZ then
    return false
  end

  local dxB = bx2 - bx1
  local dzB = bz2 - bz1
  local d1 = cross2d(dxB, dzB, ax1 - bx1, az1 - bz1)
  local d2 = cross2d(dxB, dzB, ax2 - bx1, az2 - bz1)
  if same_side(d1, d2, e) then
    return false
  end

  local dxA = ax2 - ax1
  local dzA = az2 - az1
  local d3 = cross2d(dxA, dzA, bx1 - ax1, bz1 - az1)
  local d4 = cross2d(dxA, dzA, bx2 - ax1, bz2 - az1)
  if same_side(d3, d4, e) then
    return false
  end

  return true
end

local function eval_blade_endpoints(px, pz, rIn, rOut, theta)
  local c = math.cos(theta)
  local s = math.sin(theta)
  return px + c * rIn, pz + s * rIn, px + c * rOut, pz + s * rOut
end

local function eval_cross_tuple(ax1, az1, ax2, az2, bx1, bz1, bx2, bz2)
  local dxB = bx2 - bx1
  local dzB = bz2 - bz1
  local dxA = ax2 - ax1
  local dzA = az2 - az1
  return {
    cross2d(dxB, dzB, ax1 - bx1, az1 - bz1),
    cross2d(dxB, dzB, ax2 - bx1, az2 - bz1),
    cross2d(dxA, dzA, bx1 - ax1, bz1 - az1),
    cross2d(dxA, dzA, bx2 - ax1, bz2 - az1),
  }
end

local function test_crossing_interval(ua, ub, valsA, valsB, sampleFn)
  for idx = 1, 4 do
    local va = valsA[idx]
    local vb = valsB[idx]
    if va * vb <= 0 and (math.abs(va) + math.abs(vb)) > 1e-12 then
      local u1 = ua + (ub - ua) * (math.abs(va) / (math.abs(va) + math.abs(vb)))
      local ax1, az1, ax2, az2, bx1, bz1, bx2, bz2 = sampleFn(u1)
      if Combat.segments_intersect_2d(ax1, az1, ax2, az2, bx1, bz1, bx2, bz2, SUBSTEP_EPS) then
        return true, u1
      end
      -- 一次割线修正消除小角度扫掠下的二次矢高误差
      local vals1 = eval_cross_tuple(ax1, az1, ax2, az2, bx1, bz1, bx2, bz2)
      local v1 = vals1[idx]
      local loU, loV, hiU, hiV = ua, va, u1, v1
      if v1 * va > 0 then
        loU, loV, hiU, hiV = u1, v1, ub, vb
      end
      if (math.abs(loV) + math.abs(hiV)) > 1e-12 then
        local u2 = loU + (hiU - loU) * (math.abs(loV) / (math.abs(loV) + math.abs(hiV)))
        local sx1, sz1, sx2, sz2, tx1, tz1, tx2, tz2 = sampleFn(u2)
        if Combat.segments_intersect_2d(sx1, sz1, sx2, sz2, tx1, tz1, tx2, tz2, SUBSTEP_EPS) then
          return true, u2
        end
      end
    end
  end
  return false, nil
end

---单个子步内连续检测两条旋转刀段是否在同时刻相交（防止离散帧穿透且无幽灵擦肩误判）
function Combat.detect_blade_substep_hit(pxA, pzA, rInA, rOutA, theta0A, subDThetaA, pxB, pzB, rInB, rOutB, theta0B, subDThetaB)
  local function sample(u)
    local ax1, az1, ax2, az2 = eval_blade_endpoints(pxA, pzA, rInA, rOutA, theta0A + subDThetaA * u)
    local bx1, bz1, bx2, bz2 = eval_blade_endpoints(pxB, pzB, rInB, rOutB, theta0B + subDThetaB * u)
    return ax1, az1, ax2, az2, bx1, bz1, bx2, bz2
  end

  local ax0, az0, ax02, az02, bx0, bz0, bx02, bz02 = sample(0.0)
  if Combat.segments_intersect_2d(ax0, az0, ax02, az02, bx0, bz0, bx02, bz02, GEO_EPS) then
    return true, 0.0
  end

  local ax1, az1, ax12, az12, bx1, bz1, bx12, bz12 = sample(1.0)
  if Combat.segments_intersect_2d(ax1, az1, ax12, az12, bx1, bz1, bx12, bz12, GEO_EPS) then
    return true, 1.0
  end

  local axM, azM, axM2, azM2, bxM, bzM, bxM2, bzM2 = sample(0.5)
  if Combat.segments_intersect_2d(axM, azM, axM2, azM2, bxM, bzM, bxM2, bzM2, GEO_EPS) then
    return true, 0.5
  end

  local v0 = eval_cross_tuple(ax0, az0, ax02, az02, bx0, bz0, bx02, bz02)
  local vM = eval_cross_tuple(axM, azM, axM2, azM2, bxM, bzM, bxM2, bzM2)
  local hit1, uHit1 = test_crossing_interval(0.0, 0.5, v0, vM, sample)
  if hit1 then
    return true, uHit1
  end

  local v1 = eval_cross_tuple(ax1, az1, ax12, az12, bx1, bz1, bx12, bz12)
  local hit2, uHit2 = test_crossing_interval(0.5, 1.0, vM, v1, sample)
  if hit2 then
    return true, uHit2
  end

  return false, nil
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

local function normalize_blade_pair(idA, slotA, idB, slotB)
  local sa = tostring(idA)
  local sb = tostring(idB)
  if sa < sb or (sa == sb and slotA <= slotB) then
    return idA, slotA, idB, slotB, sa, sb
  end
  return idB, slotB, idA, slotA, sb, sa
end

local function is_clash_on_cooldown(clashCooldowns, id1, slot1, id2, slot2, now)
  local byId1 = clashCooldowns[id1]
  local byId2 = byId1 and byId1[id2]
  local slotKey = tostring(slot1) .. "#" .. tostring(slot2)
  local lastHit = byId2 and byId2[slotKey]
  return lastHit ~= nil and (now + TIME_EPS) < (lastHit + Config.CLASH_HIT_COOLDOWN)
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
  byId2[tostring(slot1) .. "#" .. tostring(slot2)] = now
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

local function collect_substep_clash_hits(combatState, neighborPairs, tick, subStep, uStart, stepFraction, now)
  local hits = {}
  local cooldowns = combatState.clashCooldowns

  for _, pair in ipairs(neighborPairs) do
    local sA = pair.a
    local sB = pair.b
    local pA = sA.player
    local pB = sB.player
    if not Combat.is_shield_active(pA, now) and not Combat.is_shield_active(pB, now) then
      local cntA = pA.stats.bladeCount
      local cntB = pB.stats.bladeCount
      local subDThetaA = sA.dTheta * stepFraction
      local subDThetaB = sB.dTheta * stepFraction
      local baseA = sA.thetaPrev + sA.dTheta * uStart
      local baseB = sB.thetaPrev + sB.dTheta * uStart

      for slotA = 0, cntA - 1 do
        local durA = pA.blades[slotA + 1]
        if durA and durA > 0 then
          local theta0A = Geometry.slot_angle(baseA, slotA, cntA)
          for slotB = 0, cntB - 1 do
            local durB = pB.blades[slotB + 1]
            if durB and durB > 0 then
              local id1, sl1, id2, sl2, str1, str2 = normalize_blade_pair(sA.userId, slotA, sB.userId, slotB)
              if not is_clash_on_cooldown(cooldowns, id1, sl1, id2, sl2, now) then
                local theta0B = Geometry.slot_angle(baseB, slotB, cntB)
                if Combat.detect_blade_substep_hit(
                  sA.x, sA.z, sA.rIn, sA.rOut, theta0A, subDThetaA,
                  sB.x, sB.z, sB.rIn, sB.rOut, theta0B, subDThetaB
                ) then
                  hits[#hits + 1] = {
                    hash = Combat.clash_hash(tick, subStep, id1, sl1, id2, sl2),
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

  if #hits > 1 then
    table.sort(hits, compare_clash_hits)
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
  local changed = {}
  local pairsList = neighborPairs or Combat.collect_neighbor_pairs(snapshots)
  if #pairsList == 0 then
    return changed
  end

  local substeps = Config.CLASH_SUBSTEPS
  local stepFraction = 1.0 / substeps
  local cooldowns = combatState.clashCooldowns

  for subStep = 1, substeps do
    local uStart = (subStep - 1) * stepFraction
    local hits = collect_substep_clash_hits(combatState, pairsList, tick, subStep, uStart, stepFraction, now)
    for _, h in ipairs(hits) do
      local pA = h.sA.player
      local pB = h.sB.player
      local durA = pA.blades[h.slotA + 1] or 0
      local durB = pB.blades[h.slotB + 1] or 0
      if durA > 0 and durB > 0 then
        mark_clash_cooldown(cooldowns, h.id1, h.slot1, h.id2, h.slot2, now)
        local loss = math.min(durA, durB)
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
          emit_blade_break_fx(fxEvents, h.sA, pB.userId, h.slotA)
        end
        if remB <= 0 then
          emit_blade_break_fx(fxEvents, h.sB, pA.userId, h.slotB)
        end
      end
    end
  end

  return changed
end

local function is_hit_guarded(hitGuards, defId, atkId, now)
  local byDef = hitGuards[defId]
  local lastHit = byDef and byDef[atkId]
  return lastHit ~= nil and (now + TIME_EPS) < (lastHit + Config.HIT_GUARD_DURATION)
end

local function mark_hit_guard(hitGuards, defId, atkId, now)
  local byDef = hitGuards[defId]
  if not byDef then
    byDef = {}
    hitGuards[defId] = byDef
  end
  byDef[atkId] = now
end

local function find_earliest_body_hit(atkSnap, defSnap)
  local atk = atkSnap.player
  return Geometry.swept_blades_circle_earliest_hit(
    atkSnap.x, atkSnap.z, atkSnap.rIn, atkSnap.rOut,
    atkSnap.thetaPrev, atkSnap.dTheta,
    atk.blades, atk.stats.bladeCount,
    defSnap.x, defSnap.z, Config.BODY_RADIUS
  )
end

local function collect_body_hit(pending, hitGuards, atkSnap, defSnap, now)
  local atk = atkSnap.player
  local def = defSnap.player
  if Combat.is_shield_active(atk, now) or Combat.is_shield_active(def, now) then
    return
  end
  if is_hit_guarded(hitGuards, defSnap.userId, atkSnap.userId, now) then
    return
  end
  local bestU = find_earliest_body_hit(atkSnap, defSnap)
  if bestU == nil then
    return
  end
  mark_hit_guard(hitGuards, defSnap.userId, atkSnap.userId, now)
  pending[#pending + 1] = {
    atkSnap = atkSnap,
    defSnap = defSnap,
    damage = atk.stats.bladeMaxDur,
    uHit = bestU,
    uKey = math.floor(bestU * 1e9 + 0.5),
    atkStr = tostring(atkSnap.userId),
    defStr = tostring(defSnap.userId),
  }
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
  local pairsList = neighborPairs or Combat.collect_neighbor_pairs(snapshots)
  if #pairsList == 0 then
    return damaged, deaths
  end

  local pending = {}
  local hitGuards = combatState.hitGuards
  for _, pair in ipairs(pairsList) do
    collect_body_hit(pending, hitGuards, pair.a, pair.b, now)
    collect_body_hit(pending, hitGuards, pair.b, pair.a, now)
  end

  if #pending == 0 then
    return damaged, deaths
  end
  if #pending > 1 then
    table.sort(pending, compare_body_hits)
  end

  local killerByVictim = {}
  for _, h in ipairs(pending) do
    local def = h.defSnap.player
    local prevHp = def.health
    def.health = math.max(0, prevHp - h.damage)
    damaged[def.userId] = true

    if fxEvents then
      fxEvents[#fxEvents + 1] = {
        type = "player_hit",
        attackerId = h.atkSnap.userId,
        victimId = h.defSnap.userId,
        damage = h.damage,
        health = def.health,
        maxHealth = def.stats.maxHealth,
        x = h.defSnap.x,
        z = h.defSnap.z,
      }
    end

    if prevHp > 0 and def.health <= 0 then
      killerByVictim[def.userId] = h.atkSnap.userId
      deaths[#deaths + 1] = {
        victimSnap = h.defSnap,
        killerSnap = h.atkSnap,
        isDoubleKill = false,
      }
    end
  end

  for _, d in ipairs(deaths) do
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
  local reach = (grid.maxROut or 0.0) + Config.SOUL_ORB_RADIUS + 1e-6
  local half = Config.ARENA_HALF_EXTENT
  local invCell = 1.0 / Config.GRID_CELL_SIZE
  local gridSize = Config.GRID_SIZE
  local maxIdx = gridSize - 1
  local xMin = math.floor((orb.x - reach + half) * invCell)
  local xMax = math.floor((orb.x + reach + half) * invCell)
  local zMin = math.floor((orb.z - reach + half) * invCell)
  local zMax = math.floor((orb.z + reach + half) * invCell)
  if xMin < 0 then xMin = 0 elseif xMin > maxIdx then xMin = maxIdx end
  if xMax < 0 then xMax = 0 elseif xMax > maxIdx then xMax = maxIdx end
  if zMin < 0 then zMin = 0 elseif zMin > maxIdx then zMin = maxIdx end
  if zMax < 0 then zMax = 0 elseif zMax > maxIdx then zMax = maxIdx end

  local cells = grid.cells
  local lens = grid.lens
  local aliveState = Config.PLAYER_STATE.ALIVE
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
            local dx = snap.x - orb.x
            local dz = snap.z - orb.z
            local d2 = dx * dx + dz * dz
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
