local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local Geometry = KernelApi.Geometry
local SpatialTopology = KernelApi.SpatialTopology
local Protocol = require("common.protocol.api").Protocol
local StateMatrix = require("server.core.api").StateMatrix

local BodyCombat = {}

local floor = math.floor
local sqrt = math.sqrt
local tostring = tostring
local sort = table.sort
local pairs = pairs

local GEO_EPS = 1e-9
local TIME_EPS = 1e-9

local FX_TYPE_PLAYER_HIT = Protocol.FX_EVENT_TYPE.PLAYER_HIT
local build_fx_event = Protocol.build_fx_event
local swept_blades_circle_earliest_hit = Geometry.swept_blades_circle_earliest_hit
local is_combat_interaction_clear = SpatialTopology.is_combat_interaction_clear
local MAX_HEIGHT_DIFF = Config.MAX_HEIGHT_DIFF
local can_attack_others = StateMatrix.can_attack_others
local can_take_damage = StateMatrix.can_take_damage

function BodyCombat.new_state()
  return {
    hitGuards = {},
  }
end

function BodyCombat.clear_player(bodyState, userId)
  if not bodyState or not userId then
    return
  end
  local hitGuards = bodyState.hitGuards
  hitGuards[userId] = nil
  for _, attackers in pairs(hitGuards) do
    if attackers then
      attackers[userId] = nil
    end
  end
end

function BodyCombat.clear_players(bodyState, userIds)
  local hitGuards = bodyState.hitGuards
  for userId in pairs(userIds) do
    hitGuards[userId] = nil
  end
  for _, attackers in pairs(hitGuards) do
    for userId in pairs(attackers) do
      if userIds[userId] then
        attackers[userId] = nil
      end
    end
  end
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

function BodyCombat.step(bodyState, pairsBuf, now, fxEvents, outDamageHits)
  local damaged = {}
  local deaths = {}
  local damageHits = outDamageHits or {}
  for i = #damageHits, 1, -1 do
    damageHits[i] = nil
  end
  local hitRecPool
  if outDamageHits then
    hitRecPool = bodyState._hitRecPool
    if not hitRecPool then
      hitRecPool = {}
      bodyState._hitRecPool = hitRecPool
    end
  end
  local pairCount = pairsBuf and pairsBuf.count or 0
  if pairCount == 0 then
    return damaged, deaths
  end

  local pairsA = pairsBuf.a
  local pairsB = pairsBuf.b
  local pairsDistSq = pairsBuf.distSq

  local pending = bodyState._pending
  if not pending then
    pending = {}
    bodyState._pending = pending
  end
  local pendingPool = bodyState._pendingPool
  if not pendingPool then
    pendingPool = {}
    bodyState._pendingPool = pendingPool
  end
  local poolUsed = 0
  local pendingCount = 0
  local hitGuards = bodyState.hitGuards
  local guardDuration = Config.HIT_GUARD_DURATION
  local nowPlusEps = now + TIME_EPS

  for pi = 1, pairCount do
    local sA = pairsA[pi]
    local sB = pairsB[pi]
    local pA = sA.player
    local pB = sB.player
    local bodyRadiusA = sA.bodyRadius or (pA.stats and pA.stats.bodyRadius) or Config.BODY_RADIUS
    local bodyRadiusB = sB.bodyRadius or (pB.stats and pB.stats.bodyRadius) or Config.BODY_RADIUS
    local ax, az = sA.x, sA.z
    local bx, bz = sB.x, sB.z
    local distSq = pairsDistSq[pi]
    local ay = sA.y or 0.0
    local by = sB.y or 0.0
    local reachA = sA.rOut + bodyRadiusB + GEO_EPS
    local reachB = sB.rOut + bodyRadiusA + GEO_EPS
    local inReachA = distSq <= reachA * reachA
    local inReachB = distSq <= reachB * reachB
    local canHitB = inReachA and (now == nil or (can_attack_others(pA, now) and can_take_damage(pB, now)))
    local canHitA = inReachB and (now == nil or (can_attack_others(pB, now) and can_take_damage(pA, now)))

    if (canHitB or canHitA) and is_combat_interaction_clear(ax, ay, az, bx, by, bz, MAX_HEIGHT_DIFF) then
      local idA = sA.userId
      local idB = sB.userId

      if canHitB then
        local byDef = hitGuards[idB]
        local lastHit = byDef and byDef[idA]
        if lastHit == nil or nowPlusEps >= (lastHit + guardDuration) then
          local bestU = swept_blades_circle_earliest_hit(
            ax, az, sA.rIn, sA.rOut,
            sA.thetaPrev, sA.dTheta,
            pA.blades, pA.stats.bladeCount,
            bx, bz, bodyRadiusB
          )
          if bestU ~= nil then
            mark_hit_guard(hitGuards, idB, idA, now)
            pendingCount = pendingCount + 1
            poolUsed = poolUsed + 1
            local entry = pendingPool[poolUsed]
            if not entry then
              entry = {}
              pendingPool[poolUsed] = entry
            end
            entry.atkSnap = sA
            entry.defSnap = sB
            entry.damage = pA.stats.bladeMaxDur
            entry.uHit = bestU
            entry.uKey = floor(bestU * 1e9 + 0.5)
            entry.atkStr = tostring(idA)
            entry.defStr = tostring(idB)
            pending[pendingCount] = entry
          end
        end
      end

      if canHitA then
        local byDef = hitGuards[idA]
        local lastHit = byDef and byDef[idB]
        if lastHit == nil or nowPlusEps >= (lastHit + guardDuration) then
          local bestU = swept_blades_circle_earliest_hit(
            bx, bz, sB.rIn, sB.rOut,
            sB.thetaPrev, sB.dTheta,
            pB.blades, pB.stats.bladeCount,
            ax, az, bodyRadiusA
          )
          if bestU ~= nil then
            mark_hit_guard(hitGuards, idA, idB, now)
            pendingCount = pendingCount + 1
            poolUsed = poolUsed + 1
            local entry = pendingPool[poolUsed]
            if not entry then
              entry = {}
              pendingPool[poolUsed] = entry
            end
            entry.atkSnap = sB
            entry.defSnap = sA
            entry.damage = pB.stats.bladeMaxDur
            entry.uHit = bestU
            entry.uKey = floor(bestU * 1e9 + 0.5)
            entry.atkStr = tostring(idB)
            entry.defStr = tostring(idA)
            pending[pendingCount] = entry
          end
        end
      end
    end
  end

  for i = #pending, pendingCount + 1, -1 do
    pending[i] = nil
  end
  if pendingCount == 0 then
    return damaged, deaths
  end
  if pendingCount > 1 then
    sort(pending, compare_body_hits)
  end

  local killerByVictim = {}
  local deathCount = 0
  local damageHitCount = 0
  for i = 1, pendingCount do
    local h = pending[i]
    local def = h.defSnap.player
    local prevHp = def.health
    local nextHp = prevHp - h.damage
    if nextHp < 0 then nextHp = 0 end
    def.health = nextHp
    damaged[def.userId] = true
    local actualDamage = prevHp - nextHp
    if actualDamage > 0 then
      damageHitCount = damageHitCount + 1
      local hitRec
      if hitRecPool then
        hitRec = hitRecPool[damageHitCount]
        if not hitRec then
          hitRec = {}
          hitRecPool[damageHitCount] = hitRec
        end
      else
        hitRec = {}
      end
      damageHits[damageHitCount] = hitRec
      hitRec.attackerId = h.atkSnap.userId
      hitRec.victimId = def.userId
      hitRec.damage = actualDamage
    end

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
        attackerLifeId = h.atkSnap.player and h.atkSnap.player.lifeId or nil,
        victimId = h.defSnap.userId,
        lifeId = def.lifeId,
        serverTime = now,
        damage = h.damage,
        health = nextHp,
        maxHealth = def.stats.maxHealth,
        x = h.defSnap.x,
        y = h.defSnap.y,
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

  for i = #damageHits, damageHitCount + 1, -1 do
    damageHits[i] = nil
  end
  for i = 1, pendingCount do
    local entry = pending[i]
    entry.atkSnap = nil
    entry.defSnap = nil
    pending[i] = nil
  end
  return damaged, deaths, damageHits
end

return BodyCombat
