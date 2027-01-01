local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology
local Stats = KernelApi.Stats
local BladeSkillMath = KernelApi.BladeSkillMath
local Protocol = require("common.protocol.api").Protocol
local StateMatrix = require("server.core.api").StateMatrix
local ClashSolver = require("server.combat_arena.clash_solver")

local BladeClash = {}

local pairs = pairs

local TIME_EPS = 1e-9
local BLADE_HEIGHT_OFFSET = Config.BLADE_HEIGHT_OFFSET or 0.0
local SPAWN_DEFAULT_Y = Config.SPAWN_DEFAULT_Y or 2.0
local MAX_HEIGHT_DIFF = Config.MAX_HEIGHT_DIFF
local crosses_combat_slab = SpatialTopology.crosses_combat_slab

local FX_TYPE_BLADE_BREAK = Protocol.FX_EVENT_TYPE.BLADE_BREAK
local FX_TYPE_BLADE_CLASH = Protocol.FX_EVENT_TYPE.BLADE_CLASH
local build_fx_event = Protocol.build_fx_event
local segment_occluded = SpatialTopology.segment_occluded
local is_combat_interaction_clear = SpatialTopology.is_combat_interaction_clear
local can_interact_in_pvp = StateMatrix.can_interact_in_pvp
local is_blade_durability_immune = StateMatrix.is_blade_durability_immune

local stepCtx = {
  cooldowns = nil,
  cdDuration = 0.0,
  now = 0.0,
  nowPlusEps = 0.0,
  tick = 0,
  fxEvents = nil,
  changed = nil,
}

local function clear_step_ctx()
  stepCtx.cooldowns = nil
  stepCtx.fxEvents = nil
  stepCtx.changed = nil
end

function BladeClash.new_state()
  return {
    cooldowns = {},
  }
end

function BladeClash.clear_player(clashState, userId)
  if not clashState or not userId then
    return
  end
  local cooldowns = clashState.cooldowns
  cooldowns[userId] = nil
  for _, inner in pairs(cooldowns) do
    if inner then
      inner[userId] = nil
    end
  end
end

function BladeClash.clear_players(clashState, userIds)
  local cooldowns = clashState.cooldowns
  for userId in pairs(userIds) do
    cooldowns[userId] = nil
  end
  for _, inner in pairs(cooldowns) do
    for userId in pairs(inner) do
      if userIds[userId] then
        inner[userId] = nil
      end
    end
  end
end

local function is_pair_on_cooldown(ctx, id1, slot1, id2, slot2)
  local byId1 = ctx.cooldowns[id1]
  local pairCd = byId1 and byId1[id2]
  if not pairCd then
    return false
  end
  local lastHit = pairCd[slot1 * 64 + slot2]
  return lastHit ~= nil and ctx.nowPlusEps < (lastHit + ctx.cdDuration)
end

local function mark_clash_cooldown(cooldowns, id1, slot1, id2, slot2, now)
  local byId1 = cooldowns[id1]
  if not byId1 then
    byId1 = {}
    cooldowns[id1] = byId1
  end
  local byId2 = byId1[id2]
  if not byId2 then
    byId2 = {}
    byId1[id2] = byId2
  end
  byId2[slot1 * 64 + slot2] = now
end

local function emit_blade_break_fx(fxEvents, ownerSnap, attackerId, slot)
  if not fxEvents then
    return
  end
  fxEvents[#fxEvents + 1] = build_fx_event(FX_TYPE_BLADE_BREAK, {
    ownerId = ownerSnap.userId,
    attackerId = attackerId,
    slot = slot,
    remainingBlades = Stats.count_alive_blades(ownerSnap.player),
    x = ownerSnap.x,
    y = (ownerSnap.y or SPAWN_DEFAULT_Y) + BLADE_HEIGHT_OFFSET,
    z = ownerSnap.z,
  })
end

local function lerp(a, b, t)
  return a + (b - a) * t
end

local function project_contact_t(sA, sB, cx, cz)
  local abx = sB.x - sA.x
  local abz = sB.z - sA.z
  local abLenSq = abx * abx + abz * abz
  if abLenSq <= 1e-12 then
    return 0.5
  end
  local dx = cx - sA.x
  local dz = cz - sA.z
  local t = (dx * abx + dz * abz) / abLenSq
  if t < 0.0 then
    return 0.0
  elseif t > 1.0 then
    return 1.0
  end
  return t
end

local function apply_substep_hits(ctx, hits, hitCount, subStep, uStart, stepFraction, markBroken)
  local cooldowns = ctx.cooldowns
  local now = ctx.now
  local tick = ctx.tick
  local fxEvents = ctx.fxEvents
  local changed = ctx.changed

  for hi = 1, hitCount do
    local h = hits[hi]
    local pA = h.sA.player
    local pB = h.sB.player
    local durA = pA.blades[h.slotA + 1] or 0
    local durB = pB.blades[h.slotB + 1] or 0
    local yA = h.sA.y or 0.0
    local yB = h.sB.y or 0.0
    local contactX = h.cx ~= nil and h.cx or ((h.sA.x + h.sB.x) * 0.5)
    local contactZ = h.cz ~= nil and h.cz or ((h.sA.z + h.sB.z) * 0.5)
    local projT = project_contact_t(h.sA, h.sB, contactX, contactZ)
    local contactY = lerp(yA, yB, projT)
    local occluded = false
    if durA > 0 and durB > 0 then
      local crossesSlab = crosses_combat_slab(yA, yB)
      if crossesSlab and not is_combat_interaction_clear(h.sA.x, yA, h.sA.z, h.sB.x, yB, h.sB.z, MAX_HEIGHT_DIFF) then
        occluded = true
      else
        occluded = segment_occluded(h.sA.x, h.sA.z, contactX, contactZ, yA, contactY)
          or segment_occluded(h.sB.x, h.sB.z, contactX, contactZ, yB, contactY)
      end
    end
    local canClashPair = now == nil or can_interact_in_pvp(pA, pB, now)
    if canClashPair and durA > 0 and durB > 0 and not occluded then
      local immuneA = now ~= nil and is_blade_durability_immune(pA, now)
      local immuneB = now ~= nil and is_blade_durability_immune(pB, now)
      mark_clash_cooldown(cooldowns, h.id1, h.slot1, h.id2, h.slot2, now)
      local lossBase = durA < durB and durA or durB
      local defendA = BladeSkillMath.is_effectively_defending(pA, now)
      local defendB = BladeSkillMath.is_effectively_defending(pB, now)
      local lossRatio = Config.BLADE_DEFENSE_DURABILITY_LOSS_RATIO or 0.2
      local lossA = immuneA and 0 or (defendA and math.max(1, lossBase * lossRatio) or lossBase)
      local lossB = immuneB and 0 or (defendB and math.max(1, lossBase * lossRatio) or lossBase)
      local remA = math.max(0, durA - lossA)
      local remB = math.max(0, durB - lossB)
      if not immuneA then
        pA.blades[h.slotA + 1] = remA
        changed[pA.userId] = true
      end
      if not immuneB then
        pB.blades[h.slotB + 1] = remB
        changed[pB.userId] = true
      end

      if fxEvents then
        local fxYA = h.sA.y or SPAWN_DEFAULT_Y
        local fxYB = h.sB.y or SPAWN_DEFAULT_Y
        local fxContactY = lerp(fxYA, fxYB, projT) + BLADE_HEIGHT_OFFSET
        local toi = uStart + (h.uHit or 0.0) * stepFraction
        fxEvents[#fxEvents + 1] = build_fx_event(FX_TYPE_BLADE_CLASH, {
          tick = tick,
          subStep = subStep,
          toi = toi,
          playerA = pA.userId,
          slotA = h.slotA,
          playerB = pB.userId,
          slotB = h.slotB,
          loss = lossBase,
          lossA = lossA,
          lossB = lossB,
          defendA = defendA,
          defendB = defendB,
          remainA = remA,
          remainB = remB,
          x = contactX,
          y = fxContactY,
          z = contactZ,
        })
      end
      if (not immuneA) and remA <= 0 then
        markBroken(h.sA)
        emit_blade_break_fx(fxEvents, h.sA, pB.userId, h.slotA)
      end
      if (not immuneB) and remB <= 0 then
        markBroken(h.sB)
        emit_blade_break_fx(fxEvents, h.sB, pA.userId, h.slotB)
      end
    end
  end
end

function BladeClash.step(clashState, pairsBuf, tick, now, fxEvents)
  local changed = {}
  if not pairsBuf or pairsBuf.count == 0 then
    return changed
  end

  stepCtx.cooldowns = clashState.cooldowns
  stepCtx.cdDuration = Config.CLASH_HIT_COOLDOWN
  stepCtx.now = now
  stepCtx.nowPlusEps = now + TIME_EPS
  stepCtx.tick = tick
  stepCtx.fxEvents = fxEvents
  stepCtx.changed = changed

  local ok, err = pcall(
    ClashSolver.solve_tick,
    pairsBuf, tick, is_pair_on_cooldown, apply_substep_hits, stepCtx
  )
  clear_step_ctx()
  if not ok then
    error(err, 0)
  end

  return changed
end

return BladeClash
