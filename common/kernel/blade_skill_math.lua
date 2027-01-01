local Config = require("common.kernel.config")

-- 纯 Lua 刀阵计算：不依赖引擎与服务端模块，服务端裁决与客户端 HUD 共用同一判定
local BladeSkillMath = {}

local TIME_EPS = 1e-9
local ALIVE_STATE = Config.PLAYER_STATE.ALIVE
local KNOWN_BLADE_SKILL_IDS = {}
for _, id in pairs(Config.BLADE_SKILL) do
  KNOWN_BLADE_SKILL_IDS[id] = true
end

BladeSkillMath.TRANSITION_SEC = Config.BLADE_SKILL_TRANSITION_SEC

BladeSkillMath.PROFILES = {
  [Config.BLADE_SKILL.EXPAND] = {
    skillId = Config.BLADE_SKILL.EXPAND,
    duration = Config.BLADE_EXPAND_DURATION,
    cooldown = Config.BLADE_EXPAND_COOLDOWN,
    bonusLength = Config.BLADE_EXPAND_BONUS_LENGTH,
  },
  [Config.BLADE_SKILL.DEFENSE] = {
    skillId = Config.BLADE_SKILL.DEFENSE,
    duration = Config.BLADE_DEFENSE_DURATION,
    cooldown = Config.BLADE_DEFENSE_COOLDOWN,
    lengthRatio = Config.BLADE_DEFENSE_LENGTH_RATIO,
  },
}

local STATUS_FIELDS = {
  [Config.BLADE_SKILL.EXPAND] = {
    remain = "expandRemain", cdRemain = "expandCdRemain", otherRemain = "defenseRemain",
  },
  [Config.BLADE_SKILL.DEFENSE] = {
    remain = "defenseRemain", cdRemain = "defenseCdRemain", otherRemain = "expandRemain",
  },
}

function BladeSkillMath.get_profile(skillId)
  return BladeSkillMath.PROFILES[skillId]
end

function BladeSkillMath.ensure_tables(player)
  if not player.skillCooldowns then
    player.skillCooldowns = {}
  end
  if not player.skillActive then
    player.skillActive = {}
  end
  return player.skillCooldowns, player.skillActive
end

function BladeSkillMath.count_alive_blades(player)
  if not player or not player.blades or not player.stats then
    return 0
  end
  local alive = 0
  for i = 1, (player.stats.bladeCount or 0) do
    local dur = player.blades[i]
    if dur and dur > 0 then
      alive = alive + 1
    end
  end
  return alive
end

function BladeSkillMath.get_cooldown_end(player, skillId)
  if not player or not player.skillCooldowns then
    return 0.0
  end
  return tonumber(player.skillCooldowns[skillId]) or 0.0
end

-- 获取未到期生效记录；仅表示计时表上仍在生效，是否可用由 can_cast / 终止规则决定
function BladeSkillMath.get_raw_active(player, skillId, now)
  if not player or not player.skillActive then
    return nil
  end
  local rec = player.skillActive[skillId]
  local tNow = now or 0.0
  if type(rec) ~= "table" or type(rec.endAt) ~= "number" or rec.endAt <= tNow + TIME_EPS then
    return nil
  end
  return rec
end

function BladeSkillMath.envelope_factor(startAt, endAt, now, transitionSec)
  local t = now or 0.0
  local span = endAt - startAt
  if span <= TIME_EPS or t <= startAt or t >= endAt then
    return 0.0
  end
  local ramp = math.min(transitionSec or BladeSkillMath.TRANSITION_SEC, span * 0.5)
  if ramp <= TIME_EPS then
    return 1.0
  end
  if t < startAt + ramp then
    return (t - startAt) / ramp
  end
  if t > endAt - ramp then
    return (endAt - t) / ramp
  end
  return 1.0
end

-- 当前是否处于有效扩张形态（未阵亡、未全碎且未到期）
function BladeSkillMath.is_effectively_expanding(player, now)
  if not player or player.state ~= ALIVE_STATE then
    return false
  end
  if BladeSkillMath.count_alive_blades(player) <= 0 then
    return false
  end
  return BladeSkillMath.get_raw_active(player, Config.BLADE_SKILL.EXPAND, now) ~= nil
end

function BladeSkillMath.is_effectively_defending(player, now)
  if not player or player.state ~= ALIVE_STATE then
    return false
  end
  if BladeSkillMath.count_alive_blades(player) <= 0 then
    return false
  end
  return BladeSkillMath.get_raw_active(player, Config.BLADE_SKILL.DEFENSE, now) ~= nil
end

function BladeSkillMath.get_active_end(player, skillId, now)
  local rec = BladeSkillMath.get_raw_active(player, skillId, now)
  if not rec then
    return 0.0
  end
  if skillId == Config.BLADE_SKILL.EXPAND and not BladeSkillMath.is_effectively_expanding(player, now) then
    return 0.0
  end
  if skillId == Config.BLADE_SKILL.DEFENSE and not BladeSkillMath.is_effectively_defending(player, now) then
    return 0.0
  end
  return rec.endAt
end

function BladeSkillMath.expand_factor(player, now)
  if not BladeSkillMath.is_effectively_expanding(player, now) then
    return 0.0
  end
  local rec = BladeSkillMath.get_raw_active(player, Config.BLADE_SKILL.EXPAND, now)
  return BladeSkillMath.envelope_factor(rec.startAt, rec.endAt, now, BladeSkillMath.TRANSITION_SEC)
end

function BladeSkillMath.defense_factor(player, now)
  if not BladeSkillMath.is_effectively_defending(player, now) then
    return 0.0
  end
  local rec = BladeSkillMath.get_raw_active(player, Config.BLADE_SKILL.DEFENSE, now)
  return BladeSkillMath.envelope_factor(rec.startAt, rec.endAt, now, BladeSkillMath.TRANSITION_SEC)
end

-- 双招互斥/锁定接口：#244 收刀防御加入后自动与本招互斥
function BladeSkillMath.is_mutually_locked(player, skillId, now)
  local active = player and player.skillActive
  if type(active) ~= "table" then
    return false
  end
  for otherId in pairs(KNOWN_BLADE_SKILL_IDS) do
    if otherId ~= skillId and BladeSkillMath.get_active_end(player, otherId, now) > 0 then
      return true
    end
  end
  return false
end

function BladeSkillMath.can_cast(player, skillId, now)
  local profile = BladeSkillMath.PROFILES[skillId]
  if not profile then
    return false, "unknown_skill"
  end
  if not player then
    return false, "missing_player"
  end
  local tNow = now or 0.0
  if player.state ~= ALIVE_STATE then
    return false, "dead"
  end
  if ((player.stunEnd or 0.0) - TIME_EPS) > tNow then
    return false, "stunned"
  end
  -- ADR-0002：无敌期间压制普通保护限制；新手/出生保护在无无敌覆盖时禁止发动
  if ((player.protectedEnd or 0.0) - TIME_EPS) > tNow
    and ((player.invulnerableEnd or 0.0) - TIME_EPS) <= tNow then
    return false, "protected"
  end
  if BladeSkillMath.count_alive_blades(player) <= 0 then
    return false, "shattered"
  end
  if BladeSkillMath.is_mutually_locked(player, skillId, tNow) then
    return false, "locked"
  end
  if BladeSkillMath.get_raw_active(player, skillId, tNow) ~= nil then
    return false, "active"
  end
  local cdRemain = BladeSkillMath.get_cooldown_end(player, skillId) - tNow
  if cdRemain > TIME_EPS then
    return false, "cooldown"
  end
  return true, nil
end

-- 客户端 HUD 基于已插值的剩余秒数与布尔状态重算可用性，避免混用本地/服务端时钟
function BladeSkillMath.can_cast_from_status(s, skillId)
  local fields = STATUS_FIELDS[skillId]
  if not fields then
    return false, "unknown_skill"
  end
  if not s or s.state ~= ALIVE_STATE then
    return false, "dead"
  end
  if s.isStunned == true or (s.stunRemain or 0.0) > TIME_EPS then
    return false, "stunned"
  end
  local invulnerable = s.isInvulnerable == true or (s.invulnerableRemain or 0.0) > TIME_EPS
  local protected = s.isProtected == true or (s.protectedRemain or 0.0) > TIME_EPS
  if protected and not invulnerable then
    return false, "protected"
  end
  local aliveBlades = s.aliveBladeCount
  if type(aliveBlades) ~= "number" and type(s.blades) == "table" then
    aliveBlades = 0
    for i = 1, #(s.blades) do
      if (s.blades[i] or 0) > 0 then
        aliveBlades = aliveBlades + 1
      end
    end
  end
  if (aliveBlades or 0) <= 0 then
    return false, "shattered"
  end
  if s.skillLocked == true then
    return false, "locked"
  end
  local otherRemainField = fields.otherRemain
  if (s[otherRemainField] or 0.0) > TIME_EPS then
    return false, "locked"
  end
  if (s[fields.remain] or 0.0) > TIME_EPS then
    return false, "active"
  end
  if (s[fields.cdRemain] or 0.0) > TIME_EPS then
    return false, "cooldown"
  end
  return true, nil
end

return BladeSkillMath
