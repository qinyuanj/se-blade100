local Config = require("common.kernel.api").Config
local AiConfig = require("server.ai_bots.ai_config")
local StateMatrix = require("server.core.api").StateMatrix

local AiItemPolicy = {}

local INTENT = AiConfig.INTENT
local HELD_ITEM = Config.HELD_ITEM

local sqrt = math.sqrt
local abs = math.abs
local max = math.max

local function normalize_xz(x, z)
  local lenSq = x * x + z * z
  if lenSq <= 1e-8 then
    return 0.0, 0.0, false
  end
  local inv = 1.0 / sqrt(lenSq)
  return x * inv, z * inv, true
end

local function resolve_safe_teleport_dir(sx, sz, rawDx, rawDz)
  local dx, dz, ok = normalize_xz(rawDx, rawDz)
  if not ok then
    dx, dz, ok = normalize_xz(-sx, -sz)
    if not ok then
      return 1.0, 0.0
    end
  end

  local dist = Config.TELEPORT_DISTANCE
  local limit = Config.SAFE_HALF_EXTENT
  local tx = sx + dx * dist
  local tz = sz + dz * dist

  if abs(tx) > limit or abs(tz) > limit then
    if tx > limit and dx > 0.0 then
      dx = -abs(dx)
    elseif tx < -limit and dx < 0.0 then
      dx = abs(dx)
    end
    if tz > limit and dz > 0.0 then
      dz = -abs(dz)
    elseif tz < -limit and dz < 0.0 then
      dz = abs(dz)
    end
    local cx, cz, cok = normalize_xz(-sx, -sz)
    if cok then
      dx = dx * 0.65 + cx * 0.35
      dz = dz * 0.65 + cz * 0.35
    end
    local nx, nz, nok = normalize_xz(dx, dz)
    if nok then
      return nx, nz
    end
    return cok and cx or 1.0, cok and cz or 0.0
  end

  return dx, dz
end

local function is_control_vulnerable(t)
  return t ~= nil and not t.invulnerable and not t.protected
end

local function find_nearest_non_protected_dist(perception)
  local threats = perception.threats
  local count = perception.threatCount or 0
  local bestDist = 1e9
  for i = 1, count do
    local t = threats[i]
    if t and not t.protected and (t.dist or 1e9) < bestDist then
      bestDist = t.dist
    end
  end
  return bestDist
end

function AiItemPolicy.decide(bot, perception, activeIntent, lastItemCastTime, tier, lodLevel, now, rng)
  if not StateMatrix.can_use_held_item(bot, now) then
    return false, 0.0, 0.0
  end

  local lod = lodLevel or 0
  if lod >= 2 then
    return false, 0.0, 0.0
  end

  local itemId = bot.heldItem
  local isWideGapCast = (itemId == HELD_ITEM.TELEPORT and perception.wideGapTeleportReady == true)
  if lod == 1
    and itemId ~= HELD_ITEM.POTION
    and itemId ~= HELD_ITEM.INVULNERABLE_SHIELD
    and not isWideGapCast
  then
    return false, 0.0, 0.0
  end

  local cfgTier = tier or AiConfig.get_tier(nil)
  local cooldown = max(AiConfig.ITEM_GLOBAL_COOLDOWN, cfgTier.reactionDelay or 0.0)
  if ((now or 0.0) - (lastItemCastTime or -999.0)) < cooldown then
    return false, 0.0, 0.0
  end

  local tierId = cfgTier.id or "standard"
  local sx = perception.selfX or 0.0
  local sz = perception.selfZ or 0.0
  local selfROut = perception.selfROut
    or (((bot.stats and bot.stats.bodyRadius) or Config.BODY_RADIUS) + Config.BASE_BLADE_LENGTH)
  local threats = perception.threats
  local tCount = perception.threatCount or 0

  if itemId == HELD_ITEM.POTION then
    local hpRatio = perception.selfHpRatio or 1.0
    local aliveBlades = perception.selfAliveBlades or 0
    local nearestEnemy = find_nearest_non_protected_dist(perception)

    if tierId == "novice" then
      if hpRatio <= (cfgTier.potionHpRatio or 0.25) then
        return true, 0.0, 0.0
      end
      return false, 0.0, 0.0
    end

    if tierId == "standard" then
      if (hpRatio <= (cfgTier.potionHpRatio or 0.38) and nearestEnemy <= 20.0)
        or (aliveBlades == 0 and nearestEnemy <= 15.0)
      then
        return true, 0.0, 0.0
      end
      return false, 0.0, 0.0
    end

    local bladeCount = (bot.stats and bot.stats.bladeCount) or Config.BASE_BLADE_COUNT
    local bladeRatio = bladeCount > 0 and (aliveBlades / bladeCount) or 0.0
    if (hpRatio <= (cfgTier.potionHpRatio or 0.42) and nearestEnemy <= 22.0)
      or (aliveBlades == 0 and nearestEnemy <= 18.0)
      or (bladeRatio <= (cfgTier.potionBladeRatio or 0.35) and nearestEnemy <= 14.0)
    then
      return true, 0.0, 0.0
    end
    return false, 0.0, 0.0
  end

  if itemId == HELD_ITEM.FLASHBANG then
    if (perception.enemiesInFlashRange or 0) <= 0 then
      return false, 0.0, 0.0
    end
    local maxRange = cfgTier.useFlashbangRange or 18.0
    local validCount = 0
    local hasCloseThreat = false
    local hasEliteSnapThreat = false
    local hasNoviceTarget = false

    for i = 1, tCount do
      local t = threats[i]
      if is_control_vulnerable(t) and not t.stunned and (t.dist or 1e9) <= maxRange then
        validCount = validCount + 1
        if t.dist <= 10.0 then
          hasNoviceTarget = true
        end
        if t.dist <= 14.0 and (t.advRatio or 1.0) < 1.05 then
          hasCloseThreat = true
        end
        local snapDist = max(selfROut, t.rOut or selfROut) + 4.0
        if t.dist <= snapDist and (t.advRatio or 1.0) < 1.10 then
          hasEliteSnapThreat = true
        end
      end
    end

    if validCount == 0 then
      return false, 0.0, 0.0
    end

    if tierId == "novice" then
      if hasNoviceTarget and (not rng or rng.nextFloat() < 0.35) then
        return true, 0.0, 0.0
      end
      return false, 0.0, 0.0
    end

    if tierId == "standard" then
      local target = perception.bestTarget
      local canStunTarget = is_control_vulnerable(target)
        and not target.stunned
        and (target.dist or 1e9) <= maxRange
      if canStunTarget or hasCloseThreat then
        return true, 0.0, 0.0
      end
      return false, 0.0, 0.0
    end

    if validCount >= 2 or hasEliteSnapThreat then
      return true, 0.0, 0.0
    end
    return false, 0.0, 0.0
  end

  if itemId == HELD_ITEM.SNOWBALL then
    if (perception.enemiesInSnowRange or 0) <= 0 then
      return false, 0.0, 0.0
    end
    local maxRange = cfgTier.useSnowballRange or 18.0
    local selfSpeed = (bot.stats and bot.stats.walkSpeed) or Config.BASE_WALK_SPEED

    if tierId == "novice" then
      for i = 1, tCount do
        local t = threats[i]
        if is_control_vulnerable(t) and not t.slowed and (t.dist or 1e9) <= maxRange then
          if not rng or rng.nextFloat() < 0.35 then
            return true, 0.0, 0.0
          end
          return false, 0.0, 0.0
        end
      end
      return false, 0.0, 0.0
    end

    if tierId == "standard" then
      local target = perception.bestTarget
      if is_control_vulnerable(target) and not target.slowed
        and (target.dist or 0.0) >= 10.0 and (target.dist or 1e9) <= maxRange
      then
        return true, 0.0, 0.0
      end
      for i = 1, tCount do
        local t = threats[i]
        if is_control_vulnerable(t) and not t.slowed and (t.dist or 1e9) <= 15.0 and (t.advRatio or 1.0) < 1.0 then
          return true, 0.0, 0.0
        end
      end
      return false, 0.0, 0.0
    end

    for i = 1, tCount do
      local t = threats[i]
      if is_control_vulnerable(t) and not t.slowed and (t.dist or 1e9) <= maxRange then
        local eSpeed = t.walkSpeed or Config.BASE_WALK_SPEED
        if eSpeed >= selfSpeed * 0.95 then
          return true, 0.0, 0.0
        end
      end
    end
    return false, 0.0, 0.0
  end

  if itemId == HELD_ITEM.TELEPORT then
    if perception.isWallClimbing == true then
      return false, 0.0, 0.0
    end
    if perception.wideGapTeleportReady == true and cfgTier.canWideGapTeleport then
      local gx, gz, gok = normalize_xz(perception.wideGapDirX or 0.0, perception.wideGapDirZ or 0.0)
      if gok then
        return true, gx, gz
      end
    end
    local hpRatio = perception.selfHpRatio or 1.0
    local curIntent = activeIntent or INTENT.ROAM
    local selfInvulnerable = perception.selfInvulnerable == true

    if cfgTier.canEscapeTeleport and not selfInvulnerable then
      local dangerThreat = nil
      for i = 1, tCount do
        local t = threats[i]
        if t and not t.protected and (t.invulnerable or (t.advRatio or 1.0) < 1.0) then
          dangerThreat = t
          break
        end
      end
      if dangerThreat then
        local triggerDist
        local hpGate = cfgTier.escapeTeleportHpRatio or 0.65
        if tierId == "novice" then
          triggerDist = 12.0
          if hpRatio <= hpGate and (dangerThreat.dist or 1e9) <= triggerDist then
            local dirX, dirZ = resolve_safe_teleport_dir(sx, sz, sx - dangerThreat.x, sz - dangerThreat.z)
            return true, dirX, dirZ
          end
        else
          triggerDist = max(selfROut, dangerThreat.rOut or selfROut) + (tierId == "elite" and 3.5 or 3.0)
          if (curIntent == INTENT.FLEE or hpRatio <= hpGate) and (dangerThreat.dist or 1e9) <= triggerDist then
            local dirX, dirZ = resolve_safe_teleport_dir(sx, sz, sx - dangerThreat.x, sz - dangerThreat.z)
            return true, dirX, dirZ
          end
        end
      end
    end

    local protectedLocked = perception.protectedLocked == true
    local allowOffense = cfgTier.canOffensiveTeleport or selfInvulnerable
    if allowOffense
      and not protectedLocked
      and not perception.suppressNonGapTeleport
      and (perception.selfAliveBlades or 0) > 0
    then
      local target = perception.bestTarget
      local sy = perception.selfY or 0.0
      local ty = target and (target.y or 0.0) or sy
      if is_control_vulnerable(target) and (not target.crossLayer) and abs(ty - sy) <= Config.MAX_HEIGHT_DIFF then
        local d = target.dist or 0.0
        local targetMaxHp = target.maxHp or Config.BASE_MAX_HEALTH
        local vulnerable = (target.aliveBlades == 0) or ((target.hp or 0.0) <= targetMaxHp * 0.35)
        local canChaseInvul = selfInvulnerable and curIntent == INTENT.ENGAGE
        if (vulnerable or canChaseInvul) and d >= 8.0 and d <= 13.0 then
          local dirX, dirZ = resolve_safe_teleport_dir(sx, sz, target.x - sx, target.z - sz)
          return true, dirX, dirZ
        end
      end
    end
  end

  if itemId == HELD_ITEM.INVULNERABLE_SHIELD then
    if (perception.selfInvulnerableRemain or 0.0) > 2.5 then
      return false, 0.0, 0.0
    end
    local hpRatio = perception.selfHpRatio or 1.0
    local aliveBlades = perception.selfAliveBlades or 0
    local bladeCount = (bot.stats and bot.stats.bladeCount) or Config.BASE_BLADE_COUNT
    local bladeRatio = bladeCount > 0 and (aliveBlades / bladeCount) or 0.0
    local nearestEnemy = find_nearest_non_protected_dist(perception)
    local dangerDist = max(selfROut + 4.0, 14.0)
    local curIntent = activeIntent or INTENT.ROAM

    if tierId == "novice" then
      if nearestEnemy <= dangerDist and (hpRatio <= 0.35 or aliveBlades == 0) then
        return true, 0.0, 0.0
      end
      return false, 0.0, 0.0
    end

    if tierId == "standard" then
      local primary = perception.primaryThreat
      local strongThreatNear = primary ~= nil
        and not primary.protected
        and (primary.dist or 1e9) <= 13.0
        and (primary.advRatio or 1.0) < 0.85
      if (nearestEnemy <= dangerDist and (hpRatio <= 0.45 or aliveBlades == 0))
        or strongThreatNear
      then
        return true, 0.0, 0.0
      end
      return false, 0.0, 0.0
    end

    local target = perception.bestTarget
    local canChargeTarget = curIntent == INTENT.ENGAGE
      and target ~= nil
      and not target.protected
      and not target.invulnerable
      and (target.dist or 1e9) <= 14.0
      and ((target.advRatio or 1.0) < 1.05 or perception.selfSlowed == true)
    if (nearestEnemy <= dangerDist and (hpRatio <= 0.50 or aliveBlades == 0))
      or (bladeRatio <= 0.35 and nearestEnemy <= 16.0)
      or (perception.selfSlowed == true and nearestEnemy <= 16.0)
      or canChargeTarget
    then
      return true, 0.0, 0.0
    end
    return false, 0.0, 0.0
  end

  if itemId == HELD_ITEM.SPEED_BOOST then
    if (perception.selfSpeedBoostRemain or 0.0) > 2.0 then
      return false, 0.0, 0.0
    end
    local hpRatio = perception.selfHpRatio or 1.0
    local aliveBlades = perception.selfAliveBlades or 0
    local nearestEnemy = find_nearest_non_protected_dist(perception)
    local curIntent = activeIntent or INTENT.ROAM

    -- 1. 被冰雪球减速且附近有敌人时立刻开加速符抵消减速
    if perception.selfSlowed == true and nearestEnemy <= 24.0 then
      return true, 0.0, 0.0
    end

    -- 2. 逃生场景：低血/无刀/FLEE 且有追兵
    if (curIntent == INTENT.FLEE and nearestEnemy <= 20.0)
      or ((hpRatio <= 0.45 or aliveBlades == 0) and nearestEnemy <= 18.0)
    then
      return true, 0.0, 0.0
    end

    -- 3. 追击残血 / 无刀 / 开盾冲锋（standard & elite）
    if tierId ~= "novice"
      and not perception.protectedLocked
      and aliveBlades > 0
      and (curIntent == INTENT.ENGAGE or curIntent == INTENT.HUNT_LEADER)
    then
      local target = perception.bestTarget
      if is_control_vulnerable(target) and not target.crossLayer then
        local d = target.dist or 0.0
        local targetMaxHp = target.maxHp or Config.BASE_MAX_HEALTH
        local selfSpeed = perception.selfWalkSpeed or ((bot.stats and bot.stats.walkSpeed) or Config.BASE_WALK_SPEED)
        local targetSpeed = target.walkSpeed or Config.BASE_WALK_SPEED
        local vulnerable = (target.aliveBlades == 0) or ((target.hp or 0.0) <= targetMaxHp * 0.45)
        if d >= 7.0 and d <= 22.0
          and (vulnerable or perception.selfInvulnerable == true or targetSpeed >= selfSpeed * 0.90)
        then
          return true, 0.0, 0.0
        end
      end
    end
    return false, 0.0, 0.0
  end

  return false, 0.0, 0.0
end

return AiItemPolicy
