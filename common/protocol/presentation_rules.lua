local Config = require("common.kernel.api").Config

local PresentationRules = {}

local ATTRS = Config.ATTRS
local ATTR_STATE = ATTRS.STATE
local ATTR_INVULNERABLE_END = ATTRS.INVULNERABLE_END
local ATTR_PROTECTED_END = ATTRS.PROTECTED_END
local ATTR_STUN_END = ATTRS.STUN_END
local ATTR_SLOW_END = ATTRS.SLOW_END
local ATTR_SPEED_BOOST_END = ATTRS.SPEED_BOOST_END
local ATTR_IS_RED_NAME = ATTRS.IS_RED_NAME
local ATTR_IS_LEADER = ATTRS.IS_LEADER
local ATTR_KILL_STREAK = ATTRS.KILL_STREAK
local ATTR_HELD_ITEM = ATTRS.HELD_ITEM
local STATE_ALIVE = Config.PLAYER_STATE.ALIVE
local STATE_DEAD = Config.PLAYER_STATE.DEAD
local HELD_ITEM = Config.HELD_ITEM

local floor = math.floor
local tonumber = tonumber
local type = type

local function freeze_shallow(tbl)
  return setmetatable({}, {
    __index = tbl,
    __newindex = function()
      error("PresentationRules table is read-only", 2)
    end,
    __pairs = function()
      return pairs(tbl)
    end,
    __ipairs = function()
      return ipairs(tbl)
    end,
    __len = function()
      return #tbl
    end,
    __metatable = false,
  })
end

PresentationRules.CHANNELS = freeze_shallow({
  fresnel = freeze_shallow({
    composition = "exclusive",
    cueLifecycle = "hybrid",
    spokeDock = nil,
  }),
  blade_visual = freeze_shallow({
    composition = "exclusive",
    cueLifecycle = "while_active",
    spokeDock = nil,
  }),
  followed_particles = freeze_shallow({
    composition = "overlay",
    cueLifecycle = "hybrid",
    spokeDock = "followed_fx",
  }),
  burst_particles = freeze_shallow({
    composition = "overlay",
    cueLifecycle = "executed",
    spokeDock = "world_fx",
  }),
  overhead_badges = freeze_shallow({
    composition = "overlay",
    cueLifecycle = "hybrid",
    spokeDock = nil,
  }),
  hud_capsules = freeze_shallow({
    composition = "composite",
    cueLifecycle = "while_active",
    spokeDock = nil,
  }),
  audio = freeze_shallow({
    composition = "overlay",
    cueLifecycle = "executed",
    spokeDock = nil,
  }),
  trauma_hitstop = freeze_shallow({
    composition = "composite",
    cueLifecycle = "executed",
    spokeDock = nil,
  }),
})

local FRESNEL_LAYERS_RAW = {
  {
    order = 1,
    layer = "life_gate",
    cueLifecycle = "while_active",
    entries = {
      { flag = "dead", mode = "none" },
    },
  },
  {
    order = 2,
    layer = "immunity",
    cueLifecycle = "while_active",
    entries = {
      { flag = "invulnerable", mode = "shield" },
      { flag = "protected", mode = "protected" },
    },
  },
  {
    order = 3,
    layer = "impact_flash",
    cueLifecycle = "executed",
    entries = {
      { flag = "hit_flash", mode = "hit_flash" },
    },
  },
  {
    order = 4,
    layer = "crowd_control",
    cueLifecycle = "while_active",
    entries = {
      { flag = "stun", mode = "stun" },
      { flag = "slow", mode = "slow" },
    },
  },
  {
    order = 5,
    layer = "mobility_buff",
    cueLifecycle = "while_active",
    entries = {
      { flag = "speed_boost", mode = "speed_boost" },
    },
  },
  {
    order = 6,
    layer = "identity",
    cueLifecycle = "while_active",
    entries = {
      { flag = "red_name", mode = "red_name" },
      { flag = "leader", mode = "leader" },
    },
  },
  {
    order = 7,
    layer = "base",
    cueLifecycle = "while_active",
    entries = {},
    fallbackMode = "none",
  },
}
PresentationRules.FRESNEL_CASCADE_LAYERS = freeze_shallow(FRESNEL_LAYERS_RAW)

local CUE_RULES_RAW = {
  hit_flash = {
    channel = "fresnel",
    channels = { "fresnel" },
    cueLifecycle = "executed",
    blockedBy = { "dead", "invulnerable", "protected" },
    overrides = { "stun", "slow", "speed_boost", "red_name", "leader" },
  },
  player_hit = {
    channel = "burst_particles",
    channels = { "fresnel", "burst_particles", "audio", "trauma_hitstop" },
    cueLifecycle = "executed",
    blockedBy = { "dead", "invulnerable", "protected" },
    overrides = {},
  },
  control_applied = {
    channel = "followed_particles",
    channels = { "followed_particles", "audio" },
    cueLifecycle = "executed",
    blockedBy = { "dead", "invulnerable", "protected" },
    overrides = {},
  },
  held_item_used = {
    channel = "followed_particles",
    channels = { "followed_particles", "burst_particles", "audio" },
    cueLifecycle = "executed",
    blockedBy = { "dead" },
    overrides = {},
  },
  kill_callout = {
    channel = "overhead_badges",
    channels = { "overhead_badges" },
    cueLifecycle = "executed",
    blockedBy = { "dead" },
    overrides = { "kill_callout" },
  },
  player_kill = {
    channel = "burst_particles",
    channels = { "burst_particles", "audio", "trauma_hitstop", "overhead_badges" },
    cueLifecycle = "executed",
    blockedBy = {},
    overrides = {},
    purgesTarget = { "all_followed_fx", "hit_flash", "kill_callout" },
  },
}
PresentationRules.CUE_RULES = freeze_shallow(CUE_RULES_RAW)

local FOLLOWED_FX_RULES_RAW = {
  speed_boost_trail = {
    cueLifecycle = "while_active",
    spokeDock = "followed_fx",
    requiresFlag = "speed_boost",
    purgedBy = { "dead" },
  },
  invulnerable_shield = {
    cueLifecycle = "executed",
    spokeDock = "followed_fx",
    purgedBy = { "dead" },
  },
  speed_boost_cast = {
    cueLifecycle = "executed",
    spokeDock = "followed_fx",
    purgedBy = { "dead" },
  },
  potion_heal = {
    cueLifecycle = "executed",
    spokeDock = "followed_fx",
    purgedBy = { "dead" },
  },
  teleport_arrive = {
    cueLifecycle = "executed",
    spokeDock = "followed_fx",
    purgedBy = { "dead" },
  },
  slow_control = {
    cueLifecycle = "executed",
    spokeDock = "followed_fx",
    purgedBy = { "dead", "invulnerable" },
  },
  stun_control = {
    cueLifecycle = "executed",
    spokeDock = "followed_fx",
    purgedBy = { "dead", "invulnerable" },
  },
}
PresentationRules.FOLLOWED_FX_RULES = freeze_shallow(FOLLOWED_FX_RULES_RAW)

local CONFLICT_MATRIX_RAW = {
  dead = {
    invulnerable = "purge",
    protected = "purge",
    stun = "purge",
    slow = "purge",
    speed_boost = "purge",
    reforge = "purge",
    hit_flash = "purge",
    kill_callout = "purge",
    red_name = "suppress",
    leader = "suppress",
  },
  invulnerable = {
    protected = "purge",
    stun = "purge",
    slow = "purge",
    hit_flash = "purge",
    speed_boost = "coexist",
    red_name = "coexist",
    leader = "coexist",
  },
  protected = {
    invulnerable = "overridden",
    stun = "suppress",
    slow = "suppress",
    hit_flash = "suppress",
    speed_boost = "coexist",
    red_name = "coexist",
    leader = "coexist",
  },
  hit_flash = {
    dead = "blocked",
    invulnerable = "blocked",
    protected = "blocked",
    stun = "suppress",
    slow = "suppress",
    speed_boost = "suppress",
    red_name = "suppress",
    leader = "suppress",
  },
  stun = {
    slow = "coexist",
    speed_boost = "coexist",
    red_name = "coexist",
    leader = "coexist",
  },
  slow = {
    stun = "coexist",
    speed_boost = "coexist",
    red_name = "coexist",
    leader = "coexist",
  },
  speed_boost = {
    invulnerable = "coexist",
    protected = "coexist",
    stun = "coexist",
    slow = "coexist",
    red_name = "coexist",
    leader = "coexist",
  },
  red_name = {
    leader = "coexist",
  },
}
PresentationRules.CONFLICT_MATRIX = freeze_shallow(CONFLICT_MATRIX_RAW)

local HELD_ITEM_FOLLOWED_FX_TAG = {
  [HELD_ITEM.INVULNERABLE_SHIELD] = "invulnerable_shield",
  [HELD_ITEM.SPEED_BOOST] = "speed_boost_cast",
  [HELD_ITEM.POTION] = "potion_heal",
  [HELD_ITEM.TELEPORT] = "teleport_arrive",
  [HELD_ITEM.SNOWBALL] = "slow_control",
  [HELD_ITEM.FLASHBANG] = "stun_control",
}

local CONTROL_KIND_FOLLOWED_FX_TAG = {
  slow = "slow_control",
  stun = "stun_control",
}

local function to_nonneg_finite(v)
  if type(v) ~= "number" or v ~= v or v <= 0.0 then
    return 0.0
  end
  return v
end

function PresentationRules.get_conflict_policy(incomingState, existingState)
  local row = CONFLICT_MATRIX_RAW[incomingState]
  return row and row[existingState] or nil
end

function PresentationRules.resolve_followed_fx_tag(evType, key)
  if evType == "held_item_used" then
    return HELD_ITEM_FOLLOWED_FX_TAG[key]
  elseif evType == "control_applied" then
    return CONTROL_KIND_FOLLOWED_FX_TAG[key]
  elseif evType == "speed_boost_trail" then
    return "speed_boost_trail"
  end
  return nil
end

function PresentationRules.extract_state_flags(attrs, now, out)
  local f = out or {}
  if type(attrs) ~= "table" then
    f.known = false
    f.alive = false
    f.dead = false
    f.invulnerable = false
    f.protected = false
    f.stun = false
    f.slow = false
    f.speed_boost = false
    f.red_name = false
    f.leader = false
    f.protectedRemain = 0.0
    f.killStreak = 0
    f.heldItem = ""
    return f
  end

  local tNow = type(now) == "number" and now or 0.0
  local rawState = attrs[ATTR_STATE]
  local isDead = (rawState == STATE_DEAD)
  local isAlive = (rawState == STATE_ALIVE)

  local invEnd = attrs[ATTR_INVULNERABLE_END]
  local protEnd = attrs[ATTR_PROTECTED_END]
  local stunEnd = attrs[ATTR_STUN_END]
  local slowEnd = attrs[ATTR_SLOW_END]
  local speedEnd = attrs[ATTR_SPEED_BOOST_END]

  f.known = true
  f.alive = isAlive
  f.dead = isDead
  if isDead then
    f.invulnerable = false
    f.protected = false
    f.stun = false
    f.slow = false
    f.speed_boost = false
    f.red_name = false
    f.leader = false
    f.protectedRemain = 0.0
    f.killStreak = 0
    f.heldItem = ""
    return f
  end

  f.invulnerable = (type(invEnd) == "number" and invEnd > tNow)
  f.protected = (type(protEnd) == "number" and protEnd > tNow)
  f.stun = (type(stunEnd) == "number" and stunEnd > tNow)
  f.slow = (type(slowEnd) == "number" and slowEnd > tNow)
  f.speed_boost = (type(speedEnd) == "number" and speedEnd > tNow)
  f.red_name = (attrs[ATTR_IS_RED_NAME] == true)
  f.leader = (attrs[ATTR_IS_LEADER] == true)
  f.protectedRemain = f.protected and (protEnd - tNow) or 0.0
  f.killStreak = tonumber(attrs[ATTR_KILL_STREAK]) or 0
  local held = attrs[ATTR_HELD_ITEM]
  f.heldItem = (type(held) == "string") and held or ""
  return f
end

function PresentationRules.extract_state_flags_from_hud(hudStats, out)
  local f = out or {}
  if type(hudStats) ~= "table" then
    f.known = false
    f.alive = false
    f.dead = false
    f.invulnerable = false
    f.protected = false
    f.stun = false
    f.slow = false
    f.speed_boost = false
    f.red_name = false
    f.leader = false
    f.protectedRemain = 0.0
    f.killStreak = 0
    f.heldItem = ""
    return f
  end

  local isDead = (hudStats.state == STATE_DEAD)
  local isAlive = (not isDead)
  local invRem = to_nonneg_finite(hudStats.invulnerableRemain)
  local protRem = to_nonneg_finite(hudStats.protectedRemain)
  local stunRem = to_nonneg_finite(hudStats.stunRemain)
  local slowRem = to_nonneg_finite(hudStats.slowRemain)
  local speedRem = to_nonneg_finite(hudStats.speedBoostRemain)

  f.known = true
  f.alive = isAlive
  f.dead = isDead
  if isDead then
    f.invulnerable = false
    f.protected = false
    f.stun = false
    f.slow = false
    f.speed_boost = false
    f.red_name = false
    f.leader = false
    f.protectedRemain = 0.0
    f.killStreak = 0
    f.heldItem = ""
    return f
  end

  f.invulnerable = invRem > 0.0
  f.protected = protRem > 0.0
  f.stun = stunRem > 0.0
  f.slow = slowRem > 0.0
  f.speed_boost = speedRem > 0.0
  f.red_name = (hudStats.isRedName == true)
  f.leader = (hudStats.isLeader == true)
  f.protectedRemain = protRem
  f.killStreak = tonumber(hudStats.killStreak) or 0
  f.heldItem = (type(hudStats.heldItem) == "string") and hudStats.heldItem or ""
  return f
end

function PresentationRules.is_cue_blocked(cueType, flags)
  if type(flags) ~= "table" or flags.known == false then
    return false, nil
  end
  local rule = CUE_RULES_RAW[cueType]
  if not rule or not rule.blockedBy then
    return false, nil
  end
  local blockers = rule.blockedBy
  for i = 1, #blockers do
    local flagName = blockers[i]
    if flags[flagName] == true then
      return true, flagName
    end
  end
  return false, nil
end

function PresentationRules.does_cue_override(cueType, targetState)
  local rule = CUE_RULES_RAW[cueType]
  if not rule or not rule.overrides then
    return false
  end
  local list = rule.overrides
  for i = 1, #list do
    if list[i] == targetState then
      return true
    end
  end
  return false
end

function PresentationRules.is_followed_fx_purged(fxTag, flags)
  if type(flags) ~= "table" or flags.known == false then
    return false, nil
  end
  if flags.dead == true then
    return true, "dead"
  end
  local rule = fxTag and FOLLOWED_FX_RULES_RAW[fxTag] or nil
  if not rule then
    return false, nil
  end
  if rule.purgedBy then
    local purgers = rule.purgedBy
    for i = 1, #purgers do
      local flagName = purgers[i]
      if flags[flagName] == true then
        return true, flagName
      end
    end
  end
  if rule.requiresFlag ~= nil and flags[rule.requiresFlag] ~= true then
    return true, "inactive_" .. rule.requiresFlag
  end
  return false, nil
end

function PresentationRules.resolve_fresnel_mode(flags, isHitFlashActive)
  if type(flags) ~= "table" then
    return "none"
  end
  if flags.dead == true or flags.alive == false then
    return "none"
  end
  local hitFlash = (isHitFlashActive == true) or (flags.hit_flash == true)
  for i = 1, #FRESNEL_LAYERS_RAW do
    local layer = FRESNEL_LAYERS_RAW[i]
    local entries = layer.entries
    for j = 1, #entries do
      local entry = entries[j]
      local flagName = entry.flag
      if flagName == "hit_flash" then
        if hitFlash then
          return entry.mode
        end
      elseif flags[flagName] == true then
        return entry.mode
      end
    end
  end
  return "none"
end

local scratchBoolFlags = {
  known = true,
  alive = true,
  dead = false,
  invulnerable = false,
  protected = false,
  stun = false,
  slow = false,
  speed_boost = false,
  red_name = false,
  leader = false,
}

function PresentationRules.resolve_fresnel_from_booleans(
  isLeader, isInvulnerable, isStunned, isSlowed, isRedName, isProtected, isSpeedBoosted, isHitFlashActive, isDead
)
  local dead = (isDead == true)
  scratchBoolFlags.dead = dead
  scratchBoolFlags.alive = not dead
  scratchBoolFlags.invulnerable = (isInvulnerable == true)
  scratchBoolFlags.protected = (isProtected == true)
  scratchBoolFlags.stun = (isStunned == true)
  scratchBoolFlags.slow = (isSlowed == true)
  scratchBoolFlags.speed_boost = (isSpeedBoosted == true)
  scratchBoolFlags.red_name = (isRedName == true)
  scratchBoolFlags.leader = (isLeader == true)
  return PresentationRules.resolve_fresnel_mode(scratchBoolFlags, isHitFlashActive == true)
end

function PresentationRules.resolve_blade_visual_mode(flags, pulseWindowSec, pulseHalfPeriodSec)
  if type(flags) ~= "table" or not flags.alive then
    return "hidden"
  end
  if not flags.invulnerable and flags.protected then
    local remain = flags.protectedRemain or 0.0
    local win = pulseWindowSec or 0.8
    local halfP = pulseHalfPeriodSec or 0.10
    if remain <= win and halfP > 0.0 and (floor(remain / halfP) % 2 == 1) then
      return "protected_pulse"
    end
    return "protected_solid"
  end
  return "normal"
end

function PresentationRules.derive_player_presentation(attrs, now, transient, out)
  local res = out or {}
  local flags = PresentationRules.extract_state_flags(attrs, now, res.flags)
  res.flags = flags

  local hitFlashBlocked = (not flags.alive) or PresentationRules.is_cue_blocked("hit_flash", flags)
  local isHitFlash = (not hitFlashBlocked) and (type(transient) == "table" and transient.isHitFlashActive == true)
  res.hitFlashBlocked = hitFlashBlocked
  res.fresnelMode = PresentationRules.resolve_fresnel_mode(flags, isHitFlash)
  res.bladeMode = PresentationRules.resolve_blade_visual_mode(
    flags,
    transient and transient.protectedPulseWindowSec,
    transient and transient.protectedPulseHalfPeriodSec
  )
  res.speedBoostTrail = (flags.alive and flags.speed_boost) == true
  res.showHeldItem = (flags.alive and flags.heldItem ~= "") == true
  res.showStreakBadge = (flags.alive and flags.killStreak >= 1) == true
  res.isRedName = flags.red_name == true
  res.allowKillCallout = (flags.alive and not PresentationRules.is_cue_blocked("kill_callout", flags)) == true
  return res
end

function PresentationRules.derive_hud_capsules(hudStats, out)
  local res = out or {}
  if type(hudStats) ~= "table" then
    res.isDead = false
    res.shieldBarVisible = false
    res.invulnerableRemain = 0.0
    res.primarySlot = nil
    res.primaryRemain = 0.0
    res.stunVisible = false
    res.stunRemain = 0.0
    res.slowVisible = false
    res.slowRemain = 0.0
    res.speedBoostVisible = false
    res.speedBoostRemain = 0.0
    return res
  end

  local isDead = (hudStats.state == STATE_DEAD)
  res.isDead = isDead
  if isDead then
    res.shieldBarVisible = false
    res.invulnerableRemain = 0.0
    res.primarySlot = nil
    res.primaryRemain = 0.0
    res.stunVisible = false
    res.stunRemain = 0.0
    res.slowVisible = false
    res.slowRemain = 0.0
    res.speedBoostVisible = false
    res.speedBoostRemain = 0.0
    return res
  end

  local invRem = to_nonneg_finite(hudStats.invulnerableRemain)
  local protRem = to_nonneg_finite(hudStats.protectedRemain)
  local stunRem = to_nonneg_finite(hudStats.stunRemain)
  local slowRem = to_nonneg_finite(hudStats.slowRemain)
  local speedRem = to_nonneg_finite(hudStats.speedBoostRemain)

  res.invulnerableRemain = invRem
  res.shieldBarVisible = invRem > 0.0
  if invRem > 0.0 then
    res.primarySlot = "shield"
    res.primaryRemain = invRem
  elseif protRem > 0.0 then
    res.primarySlot = "protected"
    res.primaryRemain = protRem
  else
    res.primarySlot = nil
    res.primaryRemain = 0.0
  end

  res.stunVisible = stunRem > 0.0
  res.stunRemain = stunRem
  res.slowVisible = slowRem > 0.0
  res.slowRemain = slowRem
  res.speedBoostVisible = speedRem > 0.0
  res.speedBoostRemain = speedRem
  return res
end

return PresentationRules
