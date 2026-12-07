-- 竞技场机器人（ArenaBot）D2 战力估值与 6 意图效用打分器（零引擎依赖）
local Config = require("common.blade100.config")
local AiConfig = require("common.blade100.ai_config")

local AiEvaluator = {}

local INTENT = AiConfig.INTENT
local floor = math.floor
local max = math.max
local min = math.min
local byte = string.byte
local tostring = tostring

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

-- 基于 (biasSeed, userId) 的确定性 [-1, 1] 哈希，严禁使用 math.random（R-068）
local function deterministic_bias_unit(biasSeed, userId)
  local h = floor(biasSeed or 1) % 2147483647
  if h <= 0 then
    h = h + 2147483646
  end
  local uidStr = tostring(userId or "")
  local len = #uidStr
  for i = 1, len do
    h = (h * 131 + byte(uidStr, i)) % 2147483647
  end
  h = (h * 48271) % 2147483647
  return ((h % 20001) / 10000.0) - 1.0
end

---基于 D2 剩余耐久守恒模型评估角色实战战力
---@param player table 玩家权威状态
---@param now number 当前时间（秒）
---@param isSelf boolean 是否为 Bot 自身
---@param tier table|nil 难度档位配置
---@param biasSeed number|nil 敌方估值静态误差种子
---@return number power 有效战力估值
---@return integer aliveBlades 存活刀数
---@return number bladeDamageRatio 刀阵受损比例 [0, 1]
function AiEvaluator.evaluate_power(player, now, isSelf, tier, biasSeed)
  if not player then
    return 0.0, 0, 1.0
  end

  local stats = player.stats
  local bladeCount = (stats and stats.bladeCount) or Config.BASE_BLADE_COUNT
  local bladeMaxDur = (stats and stats.bladeMaxDur) or Config.BASE_BLADE_DUR
  local omegaDeg = (stats and stats.bladeSpeedDeg) or Config.BASE_BLADE_SPEED_DEG
  local bladeLen = (stats and stats.bladeLength) or Config.BASE_BLADE_LENGTH
  local maxHp = (stats and stats.maxHealth) or Config.BASE_MAX_HEALTH
  local hp = max(0.0, player.health or 0.0)

  local blades = player.blades
  local bladePool = 0.0
  local aliveBlades = 0
  if blades then
    for i = 1, bladeCount do
      local dur = blades[i]
      if dur and dur > 0.0 then
        aliveBlades = aliveBlades + 1
        bladePool = bladePool + dur
      end
    end
  end

  local maxPool = bladeCount * bladeMaxDur
  local bladeDamageRatio = 1.0
  if maxPool > 0.0 then
    bladeDamageRatio = clamp(1.0 - (bladePool / maxPool), 0.0, 1.0)
  end

  local speedSpan = max(1.0, Config.MAX_BLADE_SPEED_DEG - Config.BASE_BLADE_SPEED_DEG)
  local lengthSpan = max(0.1, Config.MAX_BLADE_LENGTH - Config.BASE_BLADE_LENGTH)
  local statMul = 1.0
    + 0.15 * ((omegaDeg - Config.BASE_BLADE_SPEED_DEG) / speedSpan)
    + 0.12 * ((bladeLen - Config.BASE_BLADE_LENGTH) / lengthSpan)
  local power
  if aliveBlades == 0 then
    power = 0.15 * hp
  else
    power = bladePool * statMul + 0.55 * hp
  end

  -- 自身持有恢复药时，按满状态折算可战能力，支持残刀换血后秒喝反打
  if isSelf and player.heldItem == Config.HELD_ITEM.POTION and tier then
    local potionFactor = tier.potionPowerFactor or 0.0
    if potionFactor > 0.0 then
      local fullPower = maxPool * statMul + 0.55 * maxHp
      local potionPower = fullPower * potionFactor
      if potionPower > power then
        power = potionPower
      end
    end
  end

  -- 评估敌方战力时按难度叠加确定性静态估值误差
  if not isSelf and tier then
    local errRange = tier.powerErrorRange or 0.0
    if errRange > 0.0 then
      local err = deterministic_bias_unit(biasSeed, player.userId) * errRange
      power = power * (1.0 + err)
      if power < 0.0 then
        power = 0.0
      end
    end
  end

  return power, aliveBlades, bladeDamageRatio
end

local function find_active_threat(perception)
  local primary = perception.primaryThreat
  if primary and not primary.shielded then
    return primary
  end
  local threats = perception.threats
  local count = perception.threatCount or 0
  for i = 1, count do
    local t = threats[i]
    if t and not t.shielded then
      return t
    end
  end
  return nil
end

---计算 6 大核心意图效用分（[0, 1.5]），原地写入 outScores 并返回
function AiEvaluator.score_intents(bot, perception, archetype, tier, now, outScores)
  local scores = outScores or {}
  local arch = archetype or AiConfig.ARCHETYPES.farmer

  local selfAliveBlades = perception.selfAliveBlades or 0
  local selfBladeDamageRatio = perception.selfBladeDamageRatio or 0.0
  local selfHpRatio = perception.selfHpRatio or 1.0
  local selfShielded = perception.selfShielded == true
  local selfShieldRemain = perception.selfShieldRemain or 0.0
  -- R-066：无敌罩剩余 > 0.8s 期间禁止发起 Engage / HuntLeader，聚焦破冰与拾球发育
  local shieldLocked = selfShielded and (selfShieldRemain > AiConfig.SHIELD_PRE_ENGAGE_SEC)

  -- 1. Flee（逃生拉扯）
  local fleeScore = 0.0
  if not shieldLocked then
    local threat = find_active_threat(perception)
    if threat then
      if selfAliveBlades == 0 and threat.dist <= 22.0 then
        fleeScore = 1.35
      else
        local prox = clamp(1.0 - (threat.dist / 26.0), 0.0, 1.0)
        if prox > 0.0 then
          local advRatio = threat.advRatio or 1.0
          local pressure = max(0.0, 1.15 - advRatio) * prox
          local lowHpBonus = 0.0
          if advRatio < 1.15 or selfHpRatio <= 0.30 then
            lowHpBonus = (1.0 - selfHpRatio) * 0.45 * (0.35 + 0.65 * prox)
          end
          fleeScore = clamp(pressure + lowHpBonus, 0.0, 1.5)
        end
      end
    end
  end

  -- 2. LootOrb（拾取世界掉落物：刚破冰/击杀近身 10m 内优先主动拾取）
  local orbScore = 0.0
  if perception.bestOrb ~= nil then
    local closeBoost = (perception.bestOrbDist or 99.0) <= 10.0 and 1.25 or 1.0
    local valueMul = clamp(perception.bestOrbValue or 1.0, 0.75, 1.35)
    orbScore = 0.88
      * closeBoost
      * valueMul
      * dist_decay(perception.bestOrbDist, 28.0)
      * (1.0 + 0.30 * selfBladeDamageRatio)
      * (arch.scav or 1.0)
    if perception.bestOrbThreatNear and not shieldLocked then
      orbScore = orbScore * 0.25
    end
    orbScore = clamp(orbScore, 0.0, 1.5)
  end

  -- 3. FarmIce（破冰发育）
  local iceScore = 0.0
  if perception.bestIce ~= nil then
    local rareBonus = perception.bestIceRare and 0.25 or 0.0
    local hpBonus = 0.20 * (1.0 - (perception.bestIceHpRatio or 1.0))
    local dmgBonus = 0.30 * selfBladeDamageRatio
    iceScore = (0.62 + rareBonus + hpBonus + dmgBonus)
      * dist_decay(perception.bestIceDist, 35.0)
      * (arch.farm or 1.0)
    if shieldLocked then
      iceScore = iceScore + 0.35
    end
    iceScore = clamp(iceScore, 0.0, 1.5)
  end

  -- 4. Engage（刀阵追杀）
  local engageScore = 0.0
  local target = perception.bestTarget
  if not shieldLocked and selfAliveBlades > 0 and target ~= nil and not target.shielded then
    local advTerm = clamp((target.advRatio or 0.0) - 0.85, 0.0, 0.85)
    local targetMaxHp = target.maxHp or Config.BASE_MAX_HEALTH
    local targetLowHp = (target.hp or 0.0) <= (targetMaxHp * 0.35)
    local vulnMul = (target.aliveBlades == 0 or targetLowHp) and 1.35 or 1.0
    engageScore = advTerm * dist_decay(target.dist, 26.0) * vulnMul * (arch.brawl or 1.0)
    if target.stunned or target.slowed then
      engageScore = engageScore + 0.25
    end
    engageScore = clamp(engageScore, 0.0, 1.5)
  end

  -- 5. HuntLeader（围剿榜首；25m 内交由 Engage / Flee 精细交战）
  local huntScore = 0.0
  if not shieldLocked and selfAliveBlades > 0 and perception.leaderValid and (perception.leaderDist or 0.0) > 25.0 then
    local bladeLevel = (bot and bot.stats and bot.stats.bladeLevel) or Config.BASE_LEVEL
    if bladeLevel >= 3 or arch.id == "hunter" then
      huntScore = 0.55
        * dist_decay(perception.leaderDist, 120.0)
        * clamp(perception.leaderAdvRatio or 1.0, 0.4, 1.2)
        * (arch.hunt or 1.0)
      huntScore = clamp(huntScore, 0.0, 1.5)
    end
  end

  -- 6. Roam（安全区巡航兜底基线）
  local roamScore = 0.25

  scores[INTENT.FLEE] = fleeScore
  scores[INTENT.LOOT_ORB] = orbScore
  scores[INTENT.FARM_ICE] = iceScore
  scores[INTENT.ENGAGE] = engageScore
  scores[INTENT.HUNT_LEADER] = huntScore
  scores[INTENT.ROAM] = roamScore

  return scores
end

return AiEvaluator
