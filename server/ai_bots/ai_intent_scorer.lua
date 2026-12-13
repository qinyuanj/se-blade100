local Config = require("common.kernel.api").Config
local AiConfig = require("server.ai_bots.ai_config")

local AiIntentScorer = {}

local INTENT = AiConfig.INTENT

local max = math.max

local function clamp(v, lo, hi)
  if v < lo then
    return lo
  end
  if v > hi then
    return hi
  end
  return v
end

local function dist_decay(dist, refDist)
  local d = dist or 0.0
  if d < 0.0 then
    d = 0.0
  end
  return 1.0 / (1.0 + d / refDist)
end

local function find_active_threat(perception)
  if perception.selfInvulnerable == true then
    return nil
  end
  local primary = perception.primaryThreat
  if primary and not primary.protected then
    return primary
  end
  local threats = perception.threats
  local count = perception.threatCount or 0
  for i = 1, count do
    local t = threats[i]
    if t and not t.protected then
      return t
    end
  end
  return nil
end

function AiIntentScorer.new_scores_buffer()
  return {
    [INTENT.FLEE] = 0.0,
    [INTENT.LOOT_DROP] = 0.0,
    [INTENT.FARM_ICE] = 0.0,
    [INTENT.ENGAGE] = 0.0,
    [INTENT.HUNT_LEADER] = 0.0,
    [INTENT.ROAM] = 0.25,
  }
end

function AiIntentScorer.score(bot, perception, archetype, outScores)
  local scores = outScores
  local arch = archetype or AiConfig.ARCHETYPES.farmer

  local selfAliveBlades = perception.selfAliveBlades or 0
  local selfBladeDamageRatio = perception.selfBladeDamageRatio or 0.0
  local selfHpRatio = perception.selfHpRatio or 1.0
  local selfInvulnerable = perception.selfInvulnerable == true
  local protectedLocked = perception.protectedLocked == true

  local fleeScore = 0.0
  if not protectedLocked and not selfInvulnerable then
    local threat = find_active_threat(perception)
    if threat then
      if selfAliveBlades == 0 and threat.dist <= 22.0 then
        fleeScore = 1.35
      else
        local prox = clamp(1.0 - (threat.dist / 26.0), 0.0, 1.0)
        if prox > 0.0 then
          local advRatio = threat.advRatio or 1.0
          local pressure = max(0.0, 1.15 - advRatio) * prox
          if threat.invulnerable then
            pressure = max(pressure, 1.35 * prox)
          end
          local lowHpBonus = 0.0
          if advRatio < 1.15 or selfHpRatio <= 0.30 then
            lowHpBonus = (1.0 - selfHpRatio) * 0.45 * (0.35 + 0.65 * prox)
          end
          fleeScore = clamp(pressure + lowHpBonus, 0.0, 1.5)
        end
      end
      if fleeScore > 0.15 and perception.escapeHopKind ~= nil and (selfAliveBlades == 0 or selfHpRatio <= 0.45 or threat.invulnerable) then
        fleeScore = clamp(fleeScore + (arch.crossEscapeBonus or 0.15), 0.0, 1.5)
      end
    end
  end

  local dropScore = 0.0
  if perception.bestDrop ~= nil then
    local closeBoost = (perception.bestDropDist or 99.0) <= 10.0 and 1.25 or 1.0
    local valueMul = clamp(perception.bestDropValue or 1.0, 0.65, 1.65)
    dropScore = 0.88
      * closeBoost
      * valueMul
      * dist_decay(perception.bestDropDist, 28.0)
      * (1.0 + 0.30 * selfBladeDamageRatio)
      * (arch.scav or 1.0)
    if perception.bestDropThreatNear and not protectedLocked and not selfInvulnerable then
      dropScore = dropScore * 0.25
    end
    dropScore = clamp(dropScore, 0.0, 1.5)
  end

  local iceScore = 0.0
  if perception.bestIce ~= nil then
    local rareBonus = perception.bestIceRare and 0.30 or 0.0
    local hpBonus = 0.20 * (1.0 - (perception.bestIceHpRatio or 1.0))
    local dmgBonus = 0.30 * selfBladeDamageRatio
    local layerMul = perception.bestIceLayerMul or 1.0
    iceScore = (0.62 + rareBonus + hpBonus + dmgBonus)
      * layerMul
      * dist_decay(perception.bestIceDist, 38.0)
      * (arch.farm or 1.0)
    if protectedLocked then
      iceScore = iceScore + 0.35
    end
    iceScore = clamp(iceScore, 0.0, 1.5)
  end

  local engageScore = 0.0
  local target = perception.bestTarget
  if not protectedLocked and selfAliveBlades > 0 and target ~= nil and not target.invulnerable and not target.protected then
    local advTerm = clamp((target.advRatio or 0.0) - 0.85, 0.0, 0.90)
    if selfInvulnerable then
      advTerm = max(advTerm, 0.85)
    end
    local targetMaxHp = target.maxHp or Config.BASE_MAX_HEALTH
    local targetLowHp = (target.hp or 0.0) <= (targetMaxHp * 0.38)
    local vulnMul = (target.aliveBlades == 0 or targetLowHp) and 1.38 or 1.0
    local tacticMul = target.tacticMul or 1.0
    engageScore = advTerm * dist_decay(target.dist, 28.0) * vulnMul * tacticMul * (arch.brawl or 1.0)
    if target.isDropAmbush then
      engageScore = engageScore + 0.22 * (arch.dropAmbushMul or 1.0)
    end
    if selfInvulnerable then
      engageScore = engageScore + 0.45
    end
    if target.stunned or target.slowed then
      engageScore = engageScore + 0.25
    end
    engageScore = clamp(engageScore, 0.0, 1.5)
  end

  local huntScore = 0.0
  local leaderCross = perception.leaderCrossLayer == true
  if not protectedLocked and selfAliveBlades > 0 and perception.leaderValid and (leaderCross or (perception.leaderDist or 0.0) > 25.0) then
    local bladeLevel = (bot and bot.stats and bot.stats.bladeLevel) or Config.BASE_LEVEL
    if selfInvulnerable or bladeLevel >= 3 or arch.id == "hunter" then
      local advClamp = selfInvulnerable and 1.2 or clamp(perception.leaderAdvRatio or 1.0, 0.4, 1.2)
      local crossMul = leaderCross and ((arch.crossHuntMul or 1.0) * (perception.leaderLayerMul or 1.0)) or 1.0
      huntScore = 0.55
        * dist_decay(perception.leaderDist, 120.0)
        * advClamp
        * crossMul
        * (arch.hunt or 1.0)
      if selfInvulnerable then
        huntScore = huntScore + 0.25
      end
      huntScore = clamp(huntScore, 0.0, 1.5)
    end
  end

  scores[INTENT.FLEE] = fleeScore
  scores[INTENT.LOOT_DROP] = dropScore
  scores[INTENT.FARM_ICE] = iceScore
  scores[INTENT.ENGAGE] = engageScore
  scores[INTENT.HUNT_LEADER] = huntScore
  scores[INTENT.ROAM] = 0.25

  return scores
end

return AiIntentScorer
