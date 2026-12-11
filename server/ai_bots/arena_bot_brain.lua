local AiConfig = require("server.ai_bots.ai_config")
local AiPerception = require("server.ai_bots.ai_perception")
local AiIntentScorer = require("server.ai_bots.ai_intent_scorer")
local AiSteering = require("server.ai_bots.ai_steering")
local AiItemPolicy = require("server.ai_bots.ai_item_policy")

local ArenaBotBrain = {}

local INTENT = AiConfig.INTENT
local INTENT_ORDER = AiConfig.INTENT_ORDER

function ArenaBotBrain.create_state(botUid, tierId, archetypeId, rng)
  local resolvedTier = tierId or (rng and AiConfig.pick_tier(rng) or "standard")
  local resolvedArch = archetypeId or (rng and AiConfig.pick_archetype(rng) or "farmer")
  local orbitSign = (rng and rng.nextInt(0, 1) == 0) and 1 or -1
  local biasSeed = rng and rng.nextInt(1, 2147483646) or 1

  return {
    botUid = botUid,
    tier = resolvedTier,
    archetype = resolvedArch,
    orbitSign = orbitSign,
    powerBiasSeed = biasSeed,
    currentIntent = INTENT.ROAM,
    intentStartTime = 0.0,
    lastThinkTime = -999.0,
    lastItemCastTime = -999.0,
    pendingIntent = nil,
    pendingSince = 0.0,
    roamX = 0.0,
    roamZ = 0.0,
    roamExpireAt = 0.0,
    stuckCheckTime = 0.0,
    stuckCheckX = 0.0,
    stuckCheckZ = 0.0,
    stuckCount = 0,
    stuckEscapeUntil = 0.0,
    stuckDirX = 1.0,
    stuckDirZ = 0.0,
    enemyPosCache = {},
    enemyPosCacheCount = 0,
    perceptionBuf = AiPerception.new_buffer(),
    scoresBuf = AiIntentScorer.new_scores_buffer(),
    steerBuf = AiSteering.new_buffer(),
    moveOut = AiSteering.new_move_out(),
    decisionOut = {
      intent = INTENT.ROAM,
      moveX = 0.0,
      moveZ = 0.0,
      stop = false,
      wantJump = false,
      castItem = false,
      castDirX = 0.0,
      castDirZ = 0.0,
    },
  }
end

function ArenaBotBrain.decide(botSnap, aiState, worldView, now, lodLevel, rng)
  local tNow = now or 0.0
  local lod = lodLevel or 0
  local bot = botSnap.player
  local tier = AiConfig.get_tier(aiState.tier)
  local arch = AiConfig.get_archetype(aiState.archetype)
  local out = aiState.decisionOut

  -- 阶段 1：感知，向预分配缓冲写入只读感知快照
  local perception = AiPerception.perceive(botSnap, aiState, worldView, tNow, lod, aiState.perceptionBuf)

  if perception.selfStunned then
    out.intent = aiState.currentIntent
    out.moveX = 0.0
    out.moveZ = 0.0
    out.stop = true
    out.wantJump = false
    out.castItem = false
    out.castDirX = 0.0
    out.castDirZ = 0.0
    aiState.lastThinkTime = tNow
    return out
  end

  -- 阶段 2：意图打分（纯函数）与协调入口滞回状态机
  local scores = AiIntentScorer.score(bot, perception, arch, aiState.scoresBuf)

  local curIntent = aiState.currentIntent or INTENT.ROAM
  local fleeScore = scores[INTENT.FLEE] or 0.0
  local emergencyFlee = (fleeScore >= 0.75)
    or ((perception.selfAliveBlades or 0) == 0 and fleeScore > 0.0)
  local invulnerableLocked = perception.selfInvulnerable
    and ((perception.selfInvulnerableRemain or 0.0) > AiConfig.INVULNERABLE_PRE_ENGAGE_SEC)
  local invulnerableForceBreak = invulnerableLocked
    and (curIntent == INTENT.ENGAGE or curIntent == INTENT.HUNT_LEADER)
  local holdExpired = (tNow - (aiState.intentStartTime or 0.0)) >= AiConfig.INTENT_MIN_HOLD_SEC

  local bestIntent = INTENT.ROAM
  local bestScore = -1.0
  for i = 1, #INTENT_ORDER do
    local intent = INTENT_ORDER[i]
    local s = scores[intent] or 0.0
    if intent == curIntent and s > 0.0 and not emergencyFlee and not invulnerableForceBreak then
      s = s + AiConfig.HYSTERESIS_BONUS
    end
    if s > bestScore then
      bestScore = s
      bestIntent = intent
    end
  end

  local curRawScore = scores[curIntent] or 0.0
  if bestIntent ~= curIntent then
    if emergencyFlee or invulnerableForceBreak or curRawScore <= 0.0 or holdExpired then
      aiState.currentIntent = bestIntent
      aiState.intentStartTime = tNow
      aiState.pendingIntent = nil
      aiState.pendingSince = 0.0
    else
      if aiState.pendingIntent ~= bestIntent then
        aiState.pendingIntent = bestIntent
        aiState.pendingSince = tNow
      end
    end
  else
    aiState.pendingIntent = nil
    aiState.pendingSince = 0.0
  end

  local activeIntent = aiState.currentIntent

  -- 阶段 3：转向与防卡墙
  local move = AiSteering.compute(
    bot, activeIntent, perception, aiState, tier, lod, rng, tNow, aiState.steerBuf, aiState.moveOut
  )

  -- 阶段 4：道具施法策略（由协调入口记录施法时间）
  local castItem, castDirX, castDirZ = AiItemPolicy.decide(
    bot, perception, activeIntent, aiState.lastItemCastTime, tier, lod, tNow, rng
  )
  if castItem then
    aiState.lastItemCastTime = tNow
  end

  out.intent = activeIntent
  out.moveX = move.moveX
  out.moveZ = move.moveZ
  out.stop = move.stop
  out.wantJump = move.wantJump
  out.castItem = castItem
  out.castDirX = castDirX
  out.castDirZ = castDirZ
  aiState.lastThinkTime = tNow
  return out
end

return ArenaBotBrain
