-- 属性合成与数值公式（R-001）
local Config = require("common.blade100.config")

local Stats = {}

---将数值钳制在 [minVal, maxVal] 区间内
function Stats.clamp(value, minVal, maxVal)
  if value < minVal then
    return minVal
  end
  if value > maxVal then
    return maxVal
  end
  return value
end

---四舍五入至最近整数
function Stats.round(value)
  if value >= 0 then
    return math.floor(value + 0.5)
  end
  return math.ceil(value - 0.5)
end

---计算指定刀具等级对应的单刀攻击力与最大耐久
function Stats.blade_max_dur(level)
  local clampedLv = Stats.clamp(level or Config.BASE_LEVEL, Config.BASE_LEVEL, Config.MAX_LEVEL)
  return Stats.round(Config.BASE_BLADE_DUR * (Config.BLADE_DUR_GROWTH ^ (clampedLv - 1)))
end

---根据永久属性、局内属性及减速状态合成有效角色属性
function Stats.compute(permStats, runStats, isSlowed)
  local perm = permStats or {}
  local run = runStats or {}

  local lvBonus = (perm.lv or 0) + (run.lv or 0)
  local cntBonus = (perm.cnt or 0) + (run.cnt or 0)
  local spdBonus = (perm.spd or 0) + (run.spd or 0)
  local lenBonus = (perm.len or 0) + (run.len or 0)
  local moveBonus = (perm.move or 0) + (run.move or 0)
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

  local walkPct = Stats.clamp(moveBonus * Config.STEP_WALK_SPEED_PCT, 0, Config.MAX_WALK_SPEED_BONUS)
  local slowMul = isSlowed and Config.SLOW_SPEED_MULTIPLIER or 1.0
  local walkSpeed = Config.BASE_WALK_SPEED * (1.0 + walkPct) * slowMul

  local hpPct = Stats.clamp(hpBonus * Config.STEP_MAX_HEALTH_PCT, 0, Config.MAX_HEALTH_BONUS)
  local maxHealth = Stats.round(Config.BASE_MAX_HEALTH * (1.0 + hpPct))

  return {
    bladeLevel = bladeLevel,
    bladeMaxDur = bladeMaxDur,
    bladeCount = bladeCount,
    bladeSpeedDeg = bladeSpeedDeg,
    bladeSpeedRad = math.rad(bladeSpeedDeg),
    bladeLength = bladeLength,
    walkSpeed = walkSpeed,
    maxHealth = maxHealth,
    bodyRadius = Config.BODY_RADIUS,
  }
end

return Stats
