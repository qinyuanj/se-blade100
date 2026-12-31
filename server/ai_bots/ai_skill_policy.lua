local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local BladeSkillMath = KernelApi.BladeSkillMath
local AiConfig = require("server.ai_bots.ai_config")

local AiSkillPolicy = {}

local EXPAND_ID = Config.BLADE_SKILL.EXPAND
local DEFENSE_ID = Config.BLADE_SKILL.DEFENSE
local ALIVE_STATE = Config.PLAYER_STATE.ALIVE
local MAX_HEIGHT_DIFF = Config.MAX_HEIGHT_DIFF
local TIME_EPS = 1e-9
local abs = math.abs
local max = math.max

-- 战术阈值：损伤/生命比例与优势比（比值）和距离余量（米）分开命名，避免调档时误联动
local THRESHOLD = {
  SELF_BLADE_LOSS_RATIO = 0.35,
  SELF_LOW_HP_RATIO = 0.45,
  DISADV_ENEMY_ADV_RATIO = 0.95,
  DISADV_PRESSURE_MARGIN_M = 1.2,
  DEFENSE_RANGE_MARGIN_M = 2.0,
  EXPAND_RANGE_MARGIN_M = 0.75,
  ELITE_INVULNERABLE_DEF_MARGIN_M = 1.5,
  ELITE_PUNISH_EXPAND_MARGIN_M = 0.6,
  ELITE_PRESSURE_MARGIN_M = 0.8,
  ELITE_PRESSURE_ADV_RATIO = 1.05,
  ELITE_COUNTER_ADV_RATIO = 0.85,
  ELITE_CLOSE_DEF_MARGIN_M = -0.35,
  ELITE_CLOSE_DEF_ADV_RATIO = 0.95,
  ELITE_GUARD_ENEMY_REACH_MARGIN_M = 0.25,
  ELITE_GUARD_HP_RATIO = 0.5,
  NOVICE_DEFENSE_HP_RATIO = 0.4,
  NOVICE_MISJUDGE_EXTRA_M = 8.0,
  PENDING_EXPAND_RANGE_MARGIN_M = 1.0,
  PENDING_DEFENSE_RANGE_MARGIN_M = 2.5,
}

local function tuning_for(tier)
  local id = tier and tier.id or "standard"
  return AiConfig.BLADE_SKILL_TUNING[id] or AiConfig.BLADE_SKILL_TUNING.standard
end

local function next_roll(aiState)
  local state = aiState.skillRngState
  if not state or state <= 0 then
    state = aiState.powerBiasSeed or 1
  end
  state = (state * 48271) % 2147483647
  if state <= 0 then
    state = state + 2147483646
  end
  aiState.skillRngState = state
  return (state - 1) / 2147483646
end

local function base_reach(bot)
  local stats = bot and bot.stats
  local bodyRadius = (stats and stats.bodyRadius) or Config.BODY_RADIUS
  local baseLength = (stats and stats.baseBladeLength) or (stats and stats.bladeLength) or Config.BASE_BLADE_LENGTH
  return bodyRadius + baseLength
end

local function target_distance(target, perception)
  local dist = target.dist or target.horizDist
  if dist == nil then
    local dx = (target.x or 0.0) - (perception.selfX or 0.0)
    local dz = (target.z or 0.0) - (perception.selfZ or 0.0)
    dist = (dx * dx + dz * dz) ^ 0.5
  end
  return dist
end

local function find_target(perception, allowProtected, allowInvulnerable)
  local best = perception.bestTarget
  if best and not best.crossLayer then
    if (allowProtected or not best.protected) and (allowInvulnerable or not best.invulnerable) then
      return best
    end
  end
  local threats = perception.threats
  local count = perception.threatCount or 0
  local found = nil
  local foundDist = math.huge
  for i = 1, count do
    local t = threats[i]
    if t and not t.crossLayer
      and (allowProtected or not t.protected)
      and (allowInvulnerable or not t.invulnerable)
    then
      local dist = target_distance(t, perception)
      if dist < foundDist then
        found = t
        foundDist = dist
      end
    end
  end
  return found
end

local function is_disadvantaged(perception, target, distance)
  local selfAlive = perception.selfAliveBlades or 0
  local enemyAlive = target.aliveBlades or 0
  if selfAlive < enemyAlive then
    return true
  end
  if (perception.selfBladeDamageRatio or 0.0) >= THRESHOLD.SELF_BLADE_LOSS_RATIO then
    return true
  end
  local hpRatio = perception.selfHpRatio or 1.0
  local targetMaxHp = target.maxHp or Config.BASE_MAX_HEALTH
  local targetHpRatio = targetMaxHp > 0 and ((target.hp or 0.0) / targetMaxHp) or 1.0
  if hpRatio <= THRESHOLD.SELF_LOW_HP_RATIO and hpRatio < targetHpRatio then
    return true
  end
  local enemyReach = target.rOut or (target.bodyRadius or Config.BODY_RADIUS)
  if distance <= enemyReach + THRESHOLD.DISADV_PRESSURE_MARGIN_M and (target.advRatio or 1.0) < THRESHOLD.DISADV_ENEMY_ADV_RATIO then
    return true
  end
  return false
end

local function target_is_expanding(target, now)
  local player = target and target.player
  return player ~= nil and BladeSkillMath.is_effectively_expanding(player, now)
end

local function target_is_defending(target, now)
  local player = target and target.player
  return player ~= nil and BladeSkillMath.is_effectively_defending(player, now)
end

local function target_reach(target, now)
  local player = target and target.player
  local stats = player and player.stats
  if stats then
    local bodyRadius = (stats and stats.bodyRadius) or Config.BODY_RADIUS
    local baseLength = stats.baseBladeLength or Config.BASE_BLADE_LENGTH
    if target_is_expanding(target, now) then
      return bodyRadius + baseLength + Config.BLADE_EXPAND_BONUS_LENGTH
    end
    if target_is_defending(target, now) then
      return bodyRadius + baseLength * Config.BLADE_DEFENSE_LENGTH_RATIO
    end
    return bodyRadius + baseLength
  end
  local bodyRadius = (target and target.bodyRadius) or Config.BODY_RADIUS
  local rOut = (target and target.rOut) or 0.0
  return rOut > bodyRadius and rOut or (bodyRadius + Config.BASE_BLADE_LENGTH)
end

local function pick_standard(bot, perception, now)
  local target = find_target(perception, false, false)
  if not target then
    return nil, nil, false
  end
  local canExpand = BladeSkillMath.can_cast(bot, EXPAND_ID, now)
  local canDefense = BladeSkillMath.can_cast(bot, DEFENSE_ID, now)
  if not canExpand and not canDefense then
    return nil, nil, false
  end
  local distance = target_distance(target, perception)
  if is_disadvantaged(perception, target, distance) then
    local enemyReach = target.rOut or (target.bodyRadius or Config.BODY_RADIUS)
    local defenseRange = max(enemyReach, base_reach(bot)) + THRESHOLD.DEFENSE_RANGE_MARGIN_M
    if canDefense and distance <= defenseRange then
      return DEFENSE_ID, target, false
    end
    return nil, nil, false
  end
  local expandReach = base_reach(bot) + Config.BLADE_EXPAND_BONUS_LENGTH
  if canExpand and distance <= expandReach + THRESHOLD.EXPAND_RANGE_MARGIN_M then
    return EXPAND_ID, target, false
  end
  return nil, nil, false
end

local function pick_elite(bot, perception, now)
  local target = find_target(perception, false, false)
  if not target then
    local candidate = find_target(perception, false, true)
    if candidate and candidate.invulnerable and not candidate.protected then
      target = candidate
    end
  end
  if not target then
    return nil, nil, false
  end
  local canExpand = BladeSkillMath.can_cast(bot, EXPAND_ID, now)
  local canDefense = BladeSkillMath.can_cast(bot, DEFENSE_ID, now)
  if not canExpand and not canDefense then
    return nil, nil, false
  end
  local distance = target_distance(target, perception)
  local selfReach = base_reach(bot)
  local expandReach = selfReach + Config.BLADE_EXPAND_BONUS_LENGTH
  local enemyReach = target_reach(target, now)
  local enemyAlive = target.aliveBlades or 0
  local selfAlive = perception.selfAliveBlades or 0
  local targetMaxHp = target.maxHp or Config.BASE_MAX_HEALTH
  local targetHpRatio = targetMaxHp > 0 and ((target.hp or 0.0) / targetMaxHp) or 1.0
  local selfDamage = perception.selfBladeDamageRatio or 0.0
  local enemyExpanding = target_is_expanding(target, now)
  local enemyDefending = target_is_defending(target, now)

  if target.invulnerable then
    if canDefense and distance <= enemyReach + THRESHOLD.ELITE_INVULNERABLE_DEF_MARGIN_M then
      return DEFENSE_ID, target, false
    end
    return nil, nil, false
  end

  if target.stunned or enemyAlive == 0 then
    if canExpand and distance <= expandReach + THRESHOLD.ELITE_PUNISH_EXPAND_MARGIN_M then
      return EXPAND_ID, target, false
    end
  end

  local advRatio = target.advRatio or 1.0
  local pressured = distance <= enemyReach + THRESHOLD.ELITE_PRESSURE_MARGIN_M
    and (advRatio < THRESHOLD.ELITE_PRESSURE_ADV_RATIO or enemyExpanding or target.stunned)
  local disadvantaged = is_disadvantaged(perception, target, distance)
    or pressured
    or (selfDamage >= THRESHOLD.SELF_BLADE_LOSS_RATIO and distance <= enemyReach + THRESHOLD.ELITE_INVULNERABLE_DEF_MARGIN_M)
  if disadvantaged then
    local defenseRange = max(enemyReach, selfReach) + THRESHOLD.DEFENSE_RANGE_MARGIN_M
    if canDefense and distance <= defenseRange then
      return DEFENSE_ID, target, false
    end
    if canExpand and (target.stunned or enemyAlive == 0 or advRatio < THRESHOLD.ELITE_COUNTER_ADV_RATIO or enemyExpanding)
      and distance <= expandReach + THRESHOLD.ELITE_PUNISH_EXPAND_MARGIN_M
    then
      return EXPAND_ID, target, false
    end
    return nil, nil, false
  end

  if canDefense and enemyExpanding and distance <= enemyReach + THRESHOLD.ELITE_PRESSURE_MARGIN_M then
    return DEFENSE_ID, target, false
  end

  if distance <= selfReach + THRESHOLD.ELITE_CLOSE_DEF_MARGIN_M then
    if canDefense and (advRatio < THRESHOLD.ELITE_CLOSE_DEF_ADV_RATIO or selfAlive < enemyAlive) then
      return DEFENSE_ID, target, false
    end
    return nil, nil, false
  end

  if canExpand and distance <= expandReach + THRESHOLD.ELITE_PUNISH_EXPAND_MARGIN_M then
    if enemyDefending and distance <= enemyReach + THRESHOLD.ELITE_GUARD_ENEMY_REACH_MARGIN_M and targetHpRatio > THRESHOLD.ELITE_GUARD_HP_RATIO then
      return nil, nil, false
    end
    return EXPAND_ID, target, false
  end
  return nil, nil, false
end

local function find_novice_target(bot, perception)
  local target = find_target(perception, false, false)
  if target then
    return target
  end
  local candidate = find_target(perception, true, true)
  if not candidate then
    return nil
  end
  local misjudgeRange = base_reach(bot) + Config.BLADE_EXPAND_BONUS_LENGTH + THRESHOLD.NOVICE_MISJUDGE_EXTRA_M
  if target_distance(candidate, perception) <= misjudgeRange then
    return candidate
  end
  return nil
end

local function pick_novice(bot, perception, now, tuning, aiState)
  local target = find_novice_target(bot, perception)
  if not target then
    return nil, nil, false
  end
  local canExpand = BladeSkillMath.can_cast(bot, EXPAND_ID, now)
  local canDefense = BladeSkillMath.can_cast(bot, DEFENSE_ID, now)
  if not canExpand and not canDefense then
    return nil, nil, false
  end
  local distance = target_distance(target, perception)
  local expandReach = base_reach(bot) + Config.BLADE_EXPAND_BONUS_LENGTH
  local hpRatio = perception.selfHpRatio or 1.0
  local suitable = (not target.protected)
    and (not target.invulnerable)
    and distance <= expandReach + THRESHOLD.EXPAND_RANGE_MARGIN_M
  local misjudge = false
  if not suitable then
    local chance = tuning.misjudgeChance or 0.0
    if chance <= 0.0 or next_roll(aiState) >= chance then
      return nil, nil, false
    end
    misjudge = true
  end
  local skillId = nil
  if canDefense and hpRatio <= THRESHOLD.NOVICE_DEFENSE_HP_RATIO then
    skillId = DEFENSE_ID
  elseif canExpand then
    skillId = EXPAND_ID
  elseif canDefense then
    skillId = DEFENSE_ID
  end
  if not skillId then
    return nil, nil, false
  end
  return skillId, target, misjudge
end

local function has_skill_candidate(bot, perception, tierId)
  if tierId == "novice" then
    return find_novice_target(bot, perception) ~= nil
  end
  if tierId == "elite" then
    if find_target(perception, false, false) then
      return true
    end
    local candidate = find_target(perception, false, true)
    return candidate ~= nil and candidate.invulnerable == true and not candidate.protected
  end
  return find_target(perception, false, false) ~= nil
end

function AiSkillPolicy.clear_pending(aiState)
  if not aiState then
    return
  end
  aiState.pendingSkillId = false
  aiState.pendingSkillAt = 0.0
  aiState.pendingSkillTargetUid = false
  aiState.pendingSkillMisjudge = false
end

-- 全脑思考内仅做候选选择与排程；实际确认由 BotManager 每拍 step_pending 执行
function AiSkillPolicy.consider(bot, perception, tier, lod, now, aiState)
  if not bot or not perception or not aiState then
    return
  end
  if aiState.skillsEnabled == false or aiState.pendingSkillId then
    return
  end

  local tierId = tier and tier.id or "standard"
  local lodLevel = lod or 0
  if not has_skill_candidate(bot, perception, tierId) then
    if lodLevel > 0 then
      aiState.skillLodLevel = lodLevel
      aiState.skillNextEvalAt = 0.0
    end
    if tierId == "novice" then
      aiState.skillNextDecisionAt = 0.0
    end
    return
  end

  local tuning = tuning_for(tier)
  local lodInterval = AiConfig.SKILL_LOD_INTERVAL_SEC[lodLevel + 1] or 0.0
  if lodInterval > 0.0 then
    if aiState.skillLodLevel ~= lodLevel or (aiState.skillNextEvalAt or 0.0) <= 0.0 then
      aiState.skillLodLevel = lodLevel
      aiState.skillNextEvalAt = now + lodInterval
      return
    end
    if now + TIME_EPS < aiState.skillNextEvalAt then
      return
    end
    aiState.skillNextEvalAt = now + lodInterval
  else
    aiState.skillLodLevel = 0
    aiState.skillNextEvalAt = 0.0
  end

  if tierId == "novice" then
    local nextAt = aiState.skillNextDecisionAt
    local interval = tuning.attemptIntervalSec or 3.0
    if not nextAt or nextAt <= 0.0 then
      aiState.skillNextDecisionAt = now + interval
      return
    end
    if now + TIME_EPS < nextAt then
      return
    end
    aiState.skillNextDecisionAt = now + interval
  end

  local skillId, target, misjudge
  if tierId == "novice" then
    skillId, target, misjudge = pick_novice(bot, perception, now, tuning, aiState)
  elseif tierId == "elite" then
    skillId, target, misjudge = pick_elite(bot, perception, now)
  else
    skillId, target, misjudge = pick_standard(bot, perception, now)
  end
  if not skillId or not target then
    return
  end

  local delay = (tier and tier.reactionDelay) or 0.0
  if delay < 0.0 then
    delay = 0.0
  end
  aiState.pendingSkillId = skillId
  aiState.pendingSkillAt = now + delay
  aiState.pendingSkillTargetUid = target.userId
  aiState.pendingSkillMisjudge = misjudge == true
end

-- 每拍 O(1) 待发确认：无 table 分配，直接复用 can_cast 与快照世界坐标
function AiSkillPolicy.step_pending(botSnap, player, snapByUid, now, aiState)
  local skillId = aiState and aiState.pendingSkillId
  if not skillId then
    return nil
  end
  if aiState.skillsEnabled == false
    or not botSnap
    or not player
    or player.state ~= ALIVE_STATE
    or (player.stunEnd or 0.0) > now + TIME_EPS
  then
    AiSkillPolicy.clear_pending(aiState)
    return nil
  end
  if now + TIME_EPS < (aiState.pendingSkillAt or 0.0) then
    return nil
  end

  local targetUid = aiState.pendingSkillTargetUid
  local misjudge = aiState.pendingSkillMisjudge == true
  AiSkillPolicy.clear_pending(aiState)

  if not BladeSkillMath.can_cast(player, skillId, now) then
    return nil
  end
  if misjudge then
    return skillId
  end

  local targetSnap = targetUid and snapByUid and snapByUid[targetUid] or nil
  if not targetSnap then
    return nil
  end
  local tp = targetSnap.player
  if tp and tp.state ~= ALIVE_STATE then
    return nil
  end
  local by = botSnap.y or targetSnap.y or 0.0
  if abs((targetSnap.y or by) - by) > MAX_HEIGHT_DIFF then
    return nil
  end

  local tInv = tp ~= nil and (tp.invulnerableEnd or 0.0) > now + TIME_EPS
  local tProt = tp ~= nil
    and ((tp.protectedEnd or 0.0) - TIME_EPS) > now
    and not tInv
  if tProt then
    return nil
  end

  local dx = (targetSnap.x or 0.0) - (botSnap.x or 0.0)
  local dz = (targetSnap.z or 0.0) - (botSnap.z or 0.0)
  local distSq = dx * dx + dz * dz
  if skillId == EXPAND_ID then
    if tInv then
      return nil
    end
    local maxD = base_reach(player) + Config.BLADE_EXPAND_BONUS_LENGTH + THRESHOLD.PENDING_EXPAND_RANGE_MARGIN_M
    if distSq > maxD * maxD then
      return nil
    end
  elseif skillId == DEFENSE_ID then
    local enemyReach = targetSnap.rOut or ((targetSnap.bodyRadius or Config.BODY_RADIUS) + Config.BASE_BLADE_LENGTH)
    local maxD = max(enemyReach, base_reach(player)) + THRESHOLD.PENDING_DEFENSE_RANGE_MARGIN_M
    if distSq > maxD * maxD then
      return nil
    end
  end
  return skillId
end

return AiSkillPolicy
