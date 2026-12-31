local Config = require("common.kernel.config")
local BladeSkillMath = require("common.kernel.blade_skill_math")

local Stats = {}

local TIME_EPS = 1e-9

Stats.PERM_KEYS = { "lv", "cnt", "spd", "len", "move", "hp" }

function Stats.copy_stats(src, maxVal)
  local s = src or {}
  local out = {}
  for _, k in ipairs(Stats.PERM_KEYS) do
    local v = s[k] or 0
    if type(v) ~= "number" then
      v = 0
    end
    out[k] = maxVal and math.min(maxVal, math.max(0, v)) or v
  end
  return out
end

function Stats.is_perm_stat_capped(permStats, permKey)
  local val = permStats and permStats[permKey] or 0
  return val >= Config.MAX_PERM_STEPS
end

function Stats.is_respawn_charm_capped(count)
  return (count or 0) >= Config.MAX_RESPAWN_CHARMS
end

function Stats.clamp(value, minVal, maxVal)
  if value < minVal then
    return minVal
  end
  if value > maxVal then
    return maxVal
  end
  return value
end

function Stats.round(value)
  if value >= 0 then
    return math.floor(value + 0.5)
  end
  return math.ceil(value - 0.5)
end

function Stats.blade_max_dur(level)
  local clampedLv = Stats.clamp(level or Config.BASE_LEVEL, Config.BASE_LEVEL, Config.MAX_LEVEL)
  return Config.BASE_BLADE_DUR + Config.STEP_BLADE_DUR * (clampedLv - Config.BASE_LEVEL)
end

local function compute_move_steps(permStats, runStats)
  local moveBonus = ((permStats and permStats.move) or 0) + ((runStats and runStats.move) or 0)
  return Stats.clamp(moveBonus, 0, Config.MAX_MOVE_STEPS)
end

function Stats.compute_walk_speed(permStats, runStats, isSlowed, isSpeedBoosted)
  local moveSteps = compute_move_steps(permStats, runStats)
  local walkPct = Stats.clamp(moveSteps * Config.STEP_WALK_SPEED_PCT, 0, Config.MAX_WALK_SPEED_BONUS)
  local speed = Config.BASE_WALK_SPEED * (1.0 + walkPct)
  if isSpeedBoosted == true then
    speed = speed * Config.SPEED_BOOST_MULTIPLIER
  end
  if isSlowed == true then
    speed = speed * Config.SLOW_SPEED_MULTIPLIER
  end
  if Config.MAX_EFFECTIVE_WALK_SPEED and speed > Config.MAX_EFFECTIVE_WALK_SPEED then
    speed = Config.MAX_EFFECTIVE_WALK_SPEED
  end
  return speed
end

local function table_has_temp_speed_mod(t)
  if type(t) ~= "table" then
    return false
  end
  return (t.isSlowed == true)
    or ((tonumber(t.slowRemain) or 0) > 0)
    or (t.isSpeedBoosted == true)
    or ((tonumber(t.speedBoostRemain) or 0) > 0)
end

function Stats.has_temp_speed_mod(hs, extra)
  return table_has_temp_speed_mod(hs) or table_has_temp_speed_mod(extra)
end

function Stats.compute(permStats, runStats, isSlowed, isRedName, isSpeedBoosted)
  local perm = permStats or {}
  local run = runStats or {}

  local lvBonus = (perm.lv or 0) + (run.lv or 0)
  local cntBonus = (perm.cnt or 0) + (run.cnt or 0)
  local spdBonus = (perm.spd or 0) + (run.spd or 0)
  local lenBonus = (perm.len or 0) + (run.len or 0)
  local hpBonus = (perm.hp or 0) + (run.hp or 0)

  local bladeLevel = Stats.clamp(Config.BASE_LEVEL + lvBonus, Config.BASE_LEVEL, Config.MAX_LEVEL)
  local bladeMaxDur = Stats.blade_max_dur(bladeLevel)
  local bladeCount = Stats.clamp(Config.BASE_BLADE_COUNT + cntBonus, Config.BASE_BLADE_COUNT, Config.MAX_BLADE_COUNT)
  local bladeSpeedDeg = Stats.clamp(
    Config.BASE_BLADE_SPEED_DEG + spdBonus * Config.STEP_BLADE_SPEED_DEG,
    Config.BASE_BLADE_SPEED_DEG,
    Config.MAX_BLADE_SPEED_DEG
  )
  local bladeLength = Stats.clamp(
    Config.BASE_BLADE_LENGTH + lenBonus * Config.STEP_BLADE_LENGTH,
    Config.BASE_BLADE_LENGTH,
    Config.MAX_BLADE_LENGTH
  )

  local walkSpeed = Stats.compute_walk_speed(perm, run, isSlowed, isSpeedBoosted)
  local moveSteps = compute_move_steps(perm, run)

  local hpSteps = Stats.clamp(hpBonus, 0, Config.MAX_HP_STEPS)
  local maxHealth = Stats.clamp(
    Config.BASE_MAX_HEALTH + hpSteps * Config.STEP_MAX_HEALTH,
    Config.BASE_MAX_HEALTH,
    Config.MAX_HEALTH_CAP
  )

  return {
    bladeLevel = bladeLevel,
    bladeMaxDur = bladeMaxDur,
    bladeCount = bladeCount,
    bladeSpeedDeg = bladeSpeedDeg,
    bladeSpeedRad = math.rad(bladeSpeedDeg),
    bladeLength = bladeLength,
    baseBladeLength = bladeLength,
    walkSpeed = walkSpeed,
    moveSteps = moveSteps,
    maxHealth = maxHealth,
    bodyRadius = Config.BODY_RADIUS * (isRedName == true and Config.RED_NAME_SCALE or 1.0),
  }
end

-- 把刀阵扩张包络叠加到基础刀长上；baseBladeLength 由 Stats.compute 维护，避免加成叠加污染
function Stats.sync_effective_blade_length(player, now)
  if not player or not player.stats then
    return nil
  end
  local stats = player.stats
  local base = stats.baseBladeLength
  if type(base) ~= "number" then
    local fresh = Stats.compute(
      player.permStats,
      player.runStats,
      ((player.slowEnd or 0.0) > (now or 0.0)),
      player.isRedName == true,
      ((player.speedBoostEnd or 0.0) > (now or 0.0))
    )
    base = fresh.bladeLength
    stats.baseBladeLength = base
  end
  local bonus = Config.BLADE_EXPAND_BONUS_LENGTH * BladeSkillMath.expand_factor(player, now or 0.0)
  local defenseFactor = BladeSkillMath.defense_factor(player, now or 0.0)
  local defenseScale = 1.0 - (1.0 - Config.BLADE_DEFENSE_LENGTH_RATIO) * defenseFactor
  stats.bladeLength = (base + bonus) * defenseScale
  return stats.bladeLength, base
end

function Stats.refill_blades(player)
  local count = player.stats.bladeCount
  local maxDur = player.stats.bladeMaxDur
  local blades = player.blades or {}
  for i = 1, count do
    blades[i] = maxDur
  end
  for i = count + 1, #blades do
    blades[i] = nil
  end
  player.blades = blades
  player.reforgeEnd = 0.0
  return blades
end

function Stats.repair_one_blade(player)
  local count = player.stats.bladeCount
  local maxDur = player.stats.bladeMaxDur
  local blades = player.blades or {}
  local bestSlot = nil
  local bestDur = nil

  for i = 1, count do
    local dur = blades[i]
    if dur == nil or dur < 0 then
      dur = 0
      blades[i] = 0
    elseif dur > maxDur then
      dur = maxDur
      blades[i] = maxDur
    end
    if dur < maxDur then
      if bestDur == nil or dur < bestDur then
        bestDur = dur
        bestSlot = i
      end
    end
  end

  for i = count + 1, #blades do
    blades[i] = nil
  end

  if bestSlot ~= nil then
    blades[bestSlot] = maxDur
  end

  player.blades = blades
  if Stats.count_alive_blades(player) > 0 then
    player.reforgeEnd = 0.0
  end
  return bestSlot
end

function Stats.count_alive_blades(player)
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

local function is_upgrade_capped(player, upgradeType)
  local perm = player.permStats or {}
  local run = player.runStats or {}
  local ut = Config.UPGRADE_TYPE
  if upgradeType == ut.BLADE_LEVEL then
    return player.stats.bladeLevel >= Config.MAX_LEVEL
  elseif upgradeType == ut.BLADE_COUNT then
    return player.stats.bladeCount >= Config.MAX_BLADE_COUNT
  elseif upgradeType == ut.BLADE_SPEED then
    return player.stats.bladeSpeedDeg >= Config.MAX_BLADE_SPEED_DEG
  elseif upgradeType == ut.BLADE_LENGTH then
    local baseLength = player.stats.baseBladeLength or player.stats.bladeLength
    return baseLength >= Config.MAX_BLADE_LENGTH
  elseif upgradeType == ut.WALK_SPEED then
    return ((perm.move or 0) + (run.move or 0)) >= Config.MAX_MOVE_STEPS
  elseif upgradeType == ut.MAX_HEALTH then
    return ((perm.hp or 0) + (run.hp or 0)) >= Config.MAX_HP_STEPS
  end
  return false
end

local UPGRADE_RUN_KEY = {
  [1] = "lv",
  [2] = "cnt",
  [3] = "spd",
  [4] = "len",
  [5] = "move",
  [6] = "hp",
}

function Stats.apply_invulnerable_state(player, duration, now, opts)
  local tNow = now or 0.0
  local dur = duration or Config.INVULNERABLE_SHIELD_DURATION
  local cfg = opts or {}
  local curEnd = player.invulnerableEnd or 0.0

  if cfg.purify == false then
    player.invulnerableEnd = math.max(curEnd, tNow + dur)
    return {
      invulnerableEnd = player.invulnerableEnd,
      purifiedStun = false,
      purifiedSlow = false,
    }
  end

  local maxDur = cfg.maxDuration or Config.MAX_INVULNERABLE_DURATION
  if cfg.accumulate == false then
    player.invulnerableEnd = math.max(curEnd, tNow + math.min(maxDur, dur))
  else
    local nextEnd = math.min(tNow + maxDur, math.max(curEnd, tNow) + dur)
    player.invulnerableEnd = math.max(curEnd, nextEnd)
  end

  local purifiedStun = ((player.stunEnd or 0.0) - TIME_EPS) > tNow
  local purifiedSlow = ((player.slowEnd or 0.0) - TIME_EPS) > tNow
  player.protectedEnd = 0.0
  if player.tutorial then
    player.tutorial.protectionRemain = 0.0
  end
  player.stunEnd = 0.0
  player.slowEnd = 0.0
  if cfg.recomputeStats ~= false then
    local isSpeedBoosted = ((player.speedBoostEnd or 0.0) - TIME_EPS) > tNow
    player.stats = Stats.compute(player.permStats, player.runStats, false, player.isRedName, isSpeedBoosted)
  end
  return {
    invulnerableEnd = player.invulnerableEnd,
    purifiedStun = purifiedStun,
    purifiedSlow = purifiedSlow,
  }
end

function Stats.apply_speed_boost_state(player, now, duration)
  local tNow = now or 0.0
  local dur = duration or Config.SPEED_BOOST_DURATION

  player.speedBoostEnd = math.max(player.speedBoostEnd or 0.0, tNow + dur)
  local isSlowed = ((player.slowEnd or 0.0) - TIME_EPS) > tNow
  local isSpeedBoosted = ((player.speedBoostEnd or 0.0) - TIME_EPS) > tNow
  player.stats = Stats.compute(player.permStats, player.runStats, isSlowed, player.isRedName, isSpeedBoosted)
  Stats.sync_effective_blade_length(player, tNow)
  return {
    speedBoostEnd = player.speedBoostEnd,
    duration = dur,
  }
end

function Stats.apply_spawn_protected_state(player, now, duration, opts)
  local tNow = now or 0.0
  local dur = duration or Config.spawn_protected_duration(player)
  local cfg = opts or {}

  player.invulnerableEnd = 0.0
  player.stunEnd = 0.0
  player.slowEnd = 0.0
  player.speedBoostEnd = 0.0
  player.protectedEnd = math.max(player.protectedEnd or 0.0, tNow + dur)
  if cfg.recomputeStats ~= false then
    player.stats = Stats.compute(player.permStats, player.runStats, false, player.isRedName, false)
  end
  return {
    protectedEnd = player.protectedEnd,
  }
end

function Stats.apply_upgrade(player, upgradeType, now, opts)
  local ut = Config.UPGRADE_TYPE
  local tNow = now or 0.0
  local isSlowed = ((player.slowEnd or 0.0) - TIME_EPS) > tNow
  local isSpeedBoosted = ((player.speedBoostEnd or 0.0) - TIME_EPS) > tNow
  local overflow = false
  local speedChanged = false
  local healAmount = 0
  local oldMaxHealth = nil
  local oldCount = player.stats and player.stats.bladeCount or 0
  local oldMaxDur = player.stats and player.stats.bladeMaxDur or 0

  local runKey = UPGRADE_RUN_KEY[upgradeType]
  if not runKey then
    return {
      upgradeType = upgradeType,
      applied = false,
      overflow = false,
      atMax = false,
      healAmount = 0,
      speedChanged = false,
      newOmegaRad = player.stats and player.stats.bladeSpeedRad or 0.0,
      repairedBladeSlot = nil,
    }
  end

  if is_upgrade_capped(player, upgradeType) then
    overflow = true
  else
    if upgradeType == ut.MAX_HEALTH then
      oldMaxHealth = player.stats.maxHealth
    elseif upgradeType == ut.BLADE_SPEED then
      speedChanged = true
    end
    player.runStats[runKey] = (player.runStats[runKey] or 0) + 1
  end

  player.stats = Stats.compute(player.permStats, player.runStats, isSlowed, player.isRedName, isSpeedBoosted)

  if oldMaxHealth then
    local delta = player.stats.maxHealth - oldMaxHealth
    if delta > 0 then
      player.health = math.min(player.stats.maxHealth, player.health + delta)
      healAmount = delta
    end
  elseif overflow then
    local bonus = (opts and opts.flatOverflowHeal ~= nil)
      and opts.flatOverflowHeal
      or Stats.round(player.stats.maxHealth * Config.OVERFLOW_HEAL_PCT)
    local beforeHp = player.health
    player.health = math.min(player.stats.maxHealth, player.health + bonus)
    healAmount = player.health - beforeHp
  end

  local repairedBladeSlot = nil
  if opts and opts.refillAllBlades then
    Stats.refill_blades(player)
  else
    local newCount = player.stats.bladeCount
    local newMaxDur = player.stats.bladeMaxDur
    local blades = player.blades or {}
    player.blades = blades

    local durDelta = newMaxDur - oldMaxDur
    if durDelta > 0 then
      local keepCount = math.min(oldCount, newCount)
      for i = 1, keepCount do
        local dur = blades[i]
        if dur and dur > 0 then
          blades[i] = math.min(newMaxDur, dur + durDelta)
        end
      end
    end

    if newCount > oldCount then
      for i = 1, oldCount do
        if blades[i] == nil or blades[i] < 0 then
          blades[i] = 0
        elseif blades[i] > newMaxDur then
          blades[i] = newMaxDur
        end
      end
      for i = oldCount + 1, newCount do
        blades[i] = newMaxDur
      end
      for i = newCount + 1, #blades do
        blades[i] = nil
      end
    end

    repairedBladeSlot = Stats.repair_one_blade(player)
  end

  return {
    upgradeType = upgradeType,
    applied = true,
    overflow = overflow,
    atMax = is_upgrade_capped(player, upgradeType),
    healAmount = healAmount,
    speedChanged = speedChanged,
    newOmegaRad = player.stats.bladeSpeedRad,
    repairedBladeSlot = repairedBladeSlot,
  }
end

function Stats.apply_held_item(player, itemId, opts)
  local prev = player.heldItem or ""
  player.heldItem = itemId or ""
  local repairedBladeSlot = nil
  if opts and opts.repairOneBlade == true then
    repairedBladeSlot = Stats.repair_one_blade(player)
  end
  return {
    itemId = player.heldItem,
    replaced = (prev ~= "") and prev or nil,
    repairedBladeSlot = repairedBladeSlot,
  }
end

function Stats.respawn_wait_seconds(respawnCount, permRespawnCharmCount)
  local count = math.max(0, respawnCount or 0)
  local charms = Stats.clamp(permRespawnCharmCount or 0, 0, Config.MAX_RESPAWN_CHARMS)
  local raw = Config.RESPAWN_BASE_SECONDS
    + count * Config.RESPAWN_STEP_SECONDS
    - charms * Config.RESPAWN_CHARM_REDUCTION
  return Stats.clamp(raw, Config.RESPAWN_MIN_SECONDS, Config.RESPAWN_MAX_SECONDS)
end

return Stats
