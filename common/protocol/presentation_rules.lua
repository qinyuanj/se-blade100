local Config = require("common.kernel.api").Config

local PresentationRules = {}

local ATTRS = Config.ATTRS
local ATTR_STATE = ATTRS.STATE
local ATTR_LIFE_ID = ATTRS.LIFE_ID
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
local next = next

local function freeze_deep(tbl)
  local backing = {}
  for key, value in pairs(tbl) do
    if type(value) == "table" and getmetatable(value) == nil then
      backing[key] = freeze_deep(value)
    else
      backing[key] = value
    end
  end
  return setmetatable({}, {
    __index = backing,
    __newindex = function()
      error("PresentationRules table is read-only", 2)
    end,
    __pairs = function()
      return function(_, key)
        return next(backing, key)
      end
    end,
    __len = function()
      return #backing
    end,
    __metatable = false,
  })
end

PresentationRules.CHANNELS = freeze_deep({
  fresnel = {
    composition = "exclusive",
    cueLifecycle = "hybrid",
    spokeDock = nil,
  },
  blade_visual = {
    composition = "exclusive",
    cueLifecycle = "while_active",
    spokeDock = nil,
  },
  followed_particles = {
    composition = "overlay",
    cueLifecycle = "hybrid",
    spokeDock = "followed_fx",
  },
  burst_particles = {
    composition = "overlay",
    cueLifecycle = "executed",
    spokeDock = "world_fx",
  },
  overhead_badges = {
    composition = "overlay",
    cueLifecycle = "hybrid",
    spokeDock = nil,
  },
  hud_capsules = {
    composition = "composite",
    cueLifecycle = "while_active",
    spokeDock = nil,
  },
  audio = {
    composition = "overlay",
    cueLifecycle = "executed",
    spokeDock = nil,
  },
  trauma_hitstop = {
    composition = "composite",
    cueLifecycle = "executed",
    spokeDock = nil,
  },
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
PresentationRules.FRESNEL_CASCADE_LAYERS = freeze_deep(FRESNEL_LAYERS_RAW)

local CUE_RULES_RAW = {
  hit_flash = {
    channel = "fresnel",
    channels = { "fresnel" },
    cueLifecycle = "executed",
    blockedBy = { "dead", "invulnerable", "protected" },
  },
  player_hit = {
    channel = "burst_particles",
    channels = { "fresnel", "burst_particles", "audio", "trauma_hitstop" },
    cueLifecycle = "executed",
    blockedBy = { "dead", "invulnerable", "protected" },
  },
  control_applied = {
    channel = "followed_particles",
    channels = { "followed_particles", "audio" },
    cueLifecycle = "executed",
    blockedBy = { "dead", "invulnerable", "protected" },
  },
  held_item_used = {
    channel = "followed_particles",
    channels = { "followed_particles", "burst_particles", "audio" },
    cueLifecycle = "executed",
    blockedBy = { "dead" },
  },
  kill_callout = {
    channel = "overhead_badges",
    channels = { "overhead_badges" },
    cueLifecycle = "executed",
    blockedBy = { "dead" },
  },
  player_kill = {
    channel = "burst_particles",
    channels = { "burst_particles", "audio", "trauma_hitstop", "overhead_badges" },
    cueLifecycle = "executed",
    blockedBy = {},
  },
}
PresentationRules.CUE_RULES = freeze_deep(CUE_RULES_RAW)

local FOLLOWED_FX_RULES_RAW = {
  speed_boost_trail = {
    cueLifecycle = "while_active",
    spokeDock = "followed_fx",
    requiresFlag = "speed_boost",
    purgedBy = { "dead" },
  },
  blade_expand_trail = {
    cueLifecycle = "while_active",
    spokeDock = "followed_fx",
    requiresFlag = "blade_expand",
    purgedBy = { "dead" },
  },
  blade_defense_crystal = {
    cueLifecycle = "while_active",
    spokeDock = "followed_fx",
    requiresFlag = "blade_defense",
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
    controlState = "slow",
  },
  stun_control = {
    cueLifecycle = "executed",
    spokeDock = "followed_fx",
    controlState = "stun",
  },
  slow_control_cast = {
    cueLifecycle = "executed",
    spokeDock = "followed_fx",
    purgedBy = { "dead" },
  },
  stun_control_cast = {
    cueLifecycle = "executed",
    spokeDock = "followed_fx",
    purgedBy = { "dead" },
  },
}
PresentationRules.FOLLOWED_FX_RULES = freeze_deep(FOLLOWED_FX_RULES_RAW)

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
PresentationRules.CONFLICT_MATRIX = freeze_deep(CONFLICT_MATRIX_RAW)

local HELD_ITEM_FOLLOWED_FX_TAG = {
  [HELD_ITEM.INVULNERABLE_SHIELD] = "invulnerable_shield",
  [HELD_ITEM.SPEED_BOOST] = "speed_boost_cast",
  [HELD_ITEM.POTION] = "potion_heal",
  [HELD_ITEM.TELEPORT] = "teleport_arrive",
  [HELD_ITEM.SNOWBALL] = "slow_control_cast",
  [HELD_ITEM.FLASHBANG] = "stun_control_cast",
}

local CONTROL_KIND_FOLLOWED_FX_TAG = {
  slow = "slow_control",
  stun = "stun_control",
}

local function to_nonneg_finite(v)
  if type(v) ~= "number" or v ~= v or v <= 0.0 or v == math.huge then
    return 0.0
  end
  return v
end

local function to_positive_life(v)
  if type(v) == "number" and v > 0 and v == v and v < math.huge then
    return v
  end
  return nil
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
  f.hudDeadSampledAt = nil
  if type(attrs) ~= "table" then
    f.known = false
    f.alive = false
    f.dead = false
    f.invulnerable = false
    f.protected = false
    f.stun = false
    f.slow = false
    f.speed_boost = false
    f.blade_expand = false
    f.blade_defense = false
    f.red_name = false
    f.leader = false
    f.protectedRemain = 0.0
    f.killStreak = 0
    f.heldItem = ""
    f.lifeId = nil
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
  local expandEnd = attrs[ATTRS.SKILL_EXPAND_END]
  local defenseEnd = attrs[ATTRS.SKILL_DEFENSE_END]

  f.known = (isAlive or isDead or rawState == Config.PLAYER_STATE.RESPAWNING)
  f.alive = isAlive
  f.dead = isDead
  f.lifeId = to_positive_life(attrs[ATTR_LIFE_ID])
  if isDead then
    f.invulnerable = false
    f.protected = false
    f.stun = false
    f.slow = false
    f.speed_boost = false
    f.blade_expand = false
    f.blade_defense = false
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
  f.blade_expand = (type(expandEnd) == "number" and expandEnd > tNow)
  f.blade_defense = (type(defenseEnd) == "number" and defenseEnd > tNow)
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
  f.hudDeadSampledAt = nil
  if type(hudStats) ~= "table" then
    f.known = false
    f.alive = false
    f.dead = false
    f.invulnerable = false
    f.protected = false
    f.stun = false
    f.slow = false
    f.speed_boost = false
    f.blade_expand = false
    f.blade_defense = false
    f.red_name = false
    f.leader = false
    f.protectedRemain = 0.0
    f.killStreak = 0
    f.heldItem = ""
    f.lifeId = nil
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
  f.lifeId = to_positive_life(hudStats.lifeId)
  if isDead then
    f.invulnerable = false
    f.protected = false
    f.stun = false
    f.slow = false
    f.speed_boost = false
    f.blade_expand = false
    f.blade_defense = false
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
  f.blade_expand = (to_nonneg_finite(hudStats.expandRemain) > 0.0)
  f.blade_defense = (to_nonneg_finite(hudStats.defenseRemain) > 0.0)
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

local EVENT_GATE_TTL_SEC = 1.0

function PresentationRules.cue_target(ev)
  local kind = ev.type
  if kind == "player_hit" or kind == "player_kill" then
    return ev.victimId
  elseif kind == "control_applied" then
    return ev.targetId
  elseif kind == "held_item_used" then
    return ev.casterId
  elseif kind == "player_respawn" then
    return ev.userId
  elseif kind == "blade_skill_started" or kind == "blade_skill_ended" then
    return ev.userId
  end
end

function PresentationRules.cue_source(ev)
  local kind = ev.type
  if kind == "player_kill" then
    return ev.killerId, ev.killerLifeId
  elseif kind == "player_hit" then
    return ev.attackerId, ev.attackerLifeId
  end
  return nil, nil
end

local function norm_uid(uid)
  if type(uid) == "number" then
    return tostring(uid)
  end
  return uid
end

local function is_finite_number(v)
  return type(v) == "number" and v == v and v < math.huge and v > -math.huge
end

local DEFAULT_MAX_ACTIVE_LIVES = 256
local DEFAULT_MAX_TOMBSTONES = 128

function PresentationRules.new_event_gate(opts)
  local maxEntries = (type(opts) == "table" and type(opts.maxEntries) == "number" and opts.maxEntries >= 1)
    and floor(opts.maxEntries) or DEFAULT_MAX_ACTIVE_LIVES
  local maxTombstones = (type(opts) == "table" and type(opts.maxTombstones) == "number" and opts.maxTombstones >= 1)
    and floor(opts.maxTombstones) or DEFAULT_MAX_TOMBSTONES

  local lives = {}
  local activeCount = 0
  local lruHead, lruTail = nil, nil

  local tombstones = {}
  local tombCount = 0
  local tombHead, tombTail = nil, nil

  local gate = {}

  local function lru_link_tail(entry)
    entry._prev = lruTail
    entry._next = nil
    if lruTail ~= nil then
      lruTail._next = entry
    else
      lruHead = entry
    end
    lruTail = entry
  end

  local function lru_unlink(entry)
    local p, n = entry._prev, entry._next
    if p ~= nil then
      p._next = n
    else
      lruHead = n
    end
    if n ~= nil then
      n._prev = p
    else
      lruTail = p
    end
    entry._prev = nil
    entry._next = nil
  end

  local function lru_touch(entry)
    if entry == nil or entry == lruTail then
      return
    end
    lru_unlink(entry)
    lru_link_tail(entry)
  end

  local function tomb_link_tail(tomb)
    tomb._prev = tombTail
    tomb._next = nil
    if tombTail ~= nil then
      tombTail._next = tomb
    else
      tombHead = tomb
    end
    tombTail = tomb
  end

  local function tomb_unlink(tomb)
    local p, n = tomb._prev, tomb._next
    if p ~= nil then
      p._next = n
    else
      tombHead = n
    end
    if n ~= nil then
      n._prev = p
    else
      tombTail = p
    end
    tomb._prev = nil
    tomb._next = nil
  end

  local function remove_tombstone(key)
    local tomb = tombstones[key]
    if tomb ~= nil then
      tomb_unlink(tomb)
      tombstones[key] = nil
      tombCount = tombCount - 1
    end
  end

  local function record_tombstone(key, life, departedAt, explicit)
    local tomb = tombstones[key]
    if tomb ~= nil then
      if life ~= nil and (tomb.life == nil or life > tomb.life) then
        tomb.life = life
      end
      if departedAt ~= nil and (tomb.departedAt == nil or departedAt > tomb.departedAt) then
        tomb.departedAt = departedAt
      end
      tomb.explicit = (tomb.explicit == true) or (explicit == true)
      if tomb ~= tombTail then
        tomb_unlink(tomb)
        tomb_link_tail(tomb)
      end
      return
    end
    if tombCount >= maxTombstones and tombHead ~= nil then
      remove_tombstone(tombHead.key)
    end
    tomb = {
      key = key,
      life = life,
      departedAt = departedAt,
      explicit = explicit == true,
      _prev = nil,
      _next = nil,
    }
    tombstones[key] = tomb
    tomb_link_tail(tomb)
    tombCount = tombCount + 1
  end

  local function has_trusted_event_time_after_departure(tomb, eventTime)
    return is_finite_number(eventTime) and is_finite_number(tomb.departedAt) and eventTime > tomb.departedAt
  end

  -- 真实当前实体属性：世界刚读到的 Character 属性，当前存在即证明已有 Player/Character 实体，允许重建当前代。
  local function can_reenter_from_current_attrs(tomb, life)
    if tomb == nil then
      return true
    end
    if life == nil then
      return false
    end
    if tomb.life ~= nil then
      return life > tomb.life
    end
    return true
  end

  -- 事件侧证据（目标 record / 来源 is_source_stale / HUD observe 共用同一规则）：
  -- 显式离场墓碑（带 departedAt）即便 lifeId 严格更大，也必须有源时间严格晚于离场才是新代；
  -- 不得用接收时刻 now 冒充事件时间；容量淘汰墓碑无离场时间，保持仅按代号比较。
  local function can_reenter_from_event(tomb, life, eventTime, allowNoLifeReentry)
    if tomb == nil then
      return true
    end
    if tomb.explicit == true and not has_trusted_event_time_after_departure(tomb, eventTime) then
      return false
    end
    if life ~= nil then
      if tomb.life ~= nil then
        return life > tomb.life
      end
      return true
    end
    if tomb.life ~= nil then
      return false
    end
    if not allowNoLifeReentry then
      return false
    end
    if tomb.explicit == true then
      return true
    end
    return has_trusted_event_time_after_departure(tomb, eventTime)
  end

  local function can_reenter_from_hud_sample(tomb, lifeId, sampledAt)
    if tomb == nil then
      return true
    end
    if tomb.explicit == true and not has_trusted_event_time_after_departure(tomb, sampledAt) then
      return false
    end
    if lifeId ~= nil then
      if tomb.life ~= nil then
        return lifeId > tomb.life
      end
      return true
    end
    if tomb.life ~= nil then
      return false
    end
    return tomb.explicit == true
  end

  local function evict_key(key, now, explicit)
    local entry = lives[key]
    local prevLife = entry and entry.life or nil
    if entry ~= nil then
      lru_unlink(entry)
      activeCount = activeCount - 1
      lives[key] = nil
    end
    local depTime = is_finite_number(now) and now or nil
    record_tombstone(key, prevLife, depTime, explicit == true)
  end

  local function get_entry(uid)
    if uid == nil then
      return nil
    end
    return lives[norm_uid(uid)]
  end

  local function ensure_entry(uid)
    local key = norm_uid(uid)
    local entry = lives[key]
    if entry ~= nil then
      lru_touch(entry)
      return entry
    end
    if activeCount >= maxEntries and lruHead ~= nil then
      evict_key(lruHead.key, nil)
    end
    entry = {
      key = key,
      _prev = nil,
      _next = nil,
      life = nil,
      deadLife = nil,
      seenRespawnLife = nil,
      respawnAt = nil,
      hud = nil,
      pendingLife = nil,
      deathUntil = 0.0,
      shieldUntil = 0.0,
      protectedUntil = 0.0,
      shieldSampledAt = nil,
      protectedSampledAt = nil,
      sawDead = false,
    }
    lives[key] = entry
    lru_link_tail(entry)
    activeCount = activeCount + 1
    return entry
  end

  local function clear_pending(entry)
    entry.pendingLife = nil
    entry.deathUntil = 0.0
    entry.shieldUntil = 0.0
    entry.protectedUntil = 0.0
    entry.shieldSampledAt = nil
    entry.protectedSampledAt = nil
    entry.sawDead = false
  end

  local function advance_life(uid, life)
    if uid == nil or life == nil then
      return nil
    end
    local entry = ensure_entry(uid)
    local prev = entry.life
    if prev == nil or life > prev then
      entry.life = life
      if entry.deadLife ~= nil and entry.deadLife < life then
        entry.deadLife = nil
      end
      if entry.pendingLife == nil or entry.pendingLife < life then
        clear_pending(entry)
      end
      if entry.hud ~= nil and (entry.hud.lifeId == nil or entry.hud.lifeId < life) then
        entry.hud = nil
      end
    end
    return entry
  end

  -- 仅由原子权威来源（player_kill 或 hud_stats DEAD）调用，不从拆分 Character 属性推断持久阵亡
  local function mark_dead_life(entry, life)
    if entry == nil or life == nil then
      return
    end
    if entry.life == nil or life > entry.life then
      entry.life = life
      if entry.hud ~= nil and (entry.hud.lifeId == nil or entry.hud.lifeId < life) then
        entry.hud = nil
      end
    end
    if entry.life == life then
      entry.deadLife = life
      entry.shieldUntil = 0.0
      entry.protectedUntil = 0.0
      entry.shieldSampledAt = nil
      entry.protectedSampledAt = nil
    end
  end

  function gate.evict(uid, now)
    if uid == nil then
      return
    end
    evict_key(norm_uid(uid), now, true)
  end

  function gate.observe_life(uid, life)
    local l = to_positive_life(life)
    if uid == nil or l == nil then
      return
    end
    local key = norm_uid(uid)
    local tomb = tombstones[key]
    if tomb ~= nil then
      if not can_reenter_from_current_attrs(tomb, l) then
        return
      end
      remove_tombstone(key)
    end
    advance_life(uid, l)
  end

  function gate.get_life(uid)
    local entry = get_entry(uid)
    return entry and entry.life or nil
  end

  function gate.observe_hud(uid, payload)
    if uid == nil or type(payload) ~= "table" then
      return true
    end
    local sampledAt = payload.serverTime
    if not is_finite_number(sampledAt) then
      local entry = get_entry(uid)
      if entry ~= nil and entry.hud ~= nil and entry.hud.lifeId == nil then
        entry.hud = nil
      end
      return true
    end
    local lifeId = to_positive_life(payload.lifeId)
    local key = norm_uid(uid)
    local tomb = tombstones[key]
    if tomb ~= nil then
      if not can_reenter_from_hud_sample(tomb, lifeId, sampledAt) then
        return false
      end
      remove_tombstone(key)
    end
    local entry = ensure_entry(uid)
    if lifeId ~= nil and entry.life ~= nil and lifeId < entry.life then
      return false
    end
    local prevHud = entry.hud
    if prevHud ~= nil then
      if prevHud.lifeId ~= nil and lifeId == nil then
        return false
      end
      if prevHud.lifeId ~= nil and lifeId ~= nil and lifeId < prevHud.lifeId then
        return false
      end
      if prevHud.lifeId == lifeId and prevHud.sampledAt ~= nil then
        if sampledAt < prevHud.sampledAt then
          return false
        end
        if sampledAt == prevHud.sampledAt and prevHud.state == STATE_DEAD and payload.state ~= STATE_DEAD then
          return false
        end
      end
    end
    if lifeId ~= nil and entry.deadLife == lifeId and payload.state ~= STATE_DEAD then
      return false
    end
    if lifeId ~= nil then
      advance_life(uid, lifeId)
    end
    local invRem = to_nonneg_finite(payload.invulnerableRemain)
    local protRem = to_nonneg_finite(payload.protectedRemain)
    local stunRem = to_nonneg_finite(payload.stunRemain)
    local slowRem = to_nonneg_finite(payload.slowRemain)
    local speedRem = to_nonneg_finite(payload.speedBoostRemain)
    local expandRem = to_nonneg_finite(payload.expandRemain)
    local defenseRem = to_nonneg_finite(payload.defenseRemain)
    local invEnd = invRem > 0.0 and (sampledAt + invRem) or 0.0
    local protEnd = protRem > 0.0 and (sampledAt + protRem) or 0.0
    local hud = entry.hud
    if hud == nil then
      hud = {}
      entry.hud = hud
    end
    hud.state = payload.state
    hud.lifeId = lifeId
    hud.sampledAt = sampledAt
    hud.rawInvRem = invRem
    hud.rawProtRem = protRem
    hud.invulnerableEnd = invEnd
    hud.protectedEnd = protEnd
    hud.stunEnd = stunRem > 0.0 and (sampledAt + stunRem) or 0.0
    hud.slowEnd = slowRem > 0.0 and (sampledAt + slowRem) or 0.0
    hud.speedBoostEnd = speedRem > 0.0 and (sampledAt + speedRem) or 0.0
    hud.expandEnd = expandRem > 0.0 and (sampledAt + expandRem) or 0.0
    hud.defenseEnd = defenseRem > 0.0 and (sampledAt + defenseRem) or 0.0
    hud.isRedName = payload.isRedName == true
    hud.isLeader = payload.isLeader == true
    hud.killStreak = tonumber(payload.killStreak) or 0
    hud.heldItem = (type(payload.heldItem) == "string") and payload.heldItem or ""
    if payload.state == STATE_DEAD and lifeId ~= nil then
      mark_dead_life(entry, lifeId)
    elseif payload.state ~= STATE_DEAD and (entry.life == nil or entry.deadLife ~= entry.life) then
      local defenseLifeMatches = (lifeId ~= nil and entry.life == lifeId) or (lifeId == nil and entry.life == nil)
      if defenseLifeMatches then
        if lifeId ~= nil and (entry.pendingLife == nil or entry.pendingLife < lifeId) then
          entry.pendingLife = lifeId
        end
        if invEnd > 0.0 then
          if invEnd > entry.shieldUntil then
            entry.shieldUntil = invEnd
          end
          if entry.shieldSampledAt == nil or sampledAt > entry.shieldSampledAt then
            entry.shieldSampledAt = sampledAt
          end
          -- 服务端开启无敌会清空 protectedEnd，按采样时刻单调同步取消保护
          if protEnd == 0.0 and (entry.protectedSampledAt == nil or sampledAt >= entry.protectedSampledAt) then
            entry.protectedUntil = 0.0
            entry.protectedSampledAt = sampledAt
          end
        elseif entry.shieldUntil > 0.0 and entry.shieldSampledAt ~= nil and sampledAt > entry.shieldSampledAt then
          entry.shieldUntil = 0.0
          entry.shieldSampledAt = sampledAt
        end
        if protEnd > 0.0 then
          if protEnd > entry.protectedUntil then
            entry.protectedUntil = protEnd
          end
          if entry.protectedSampledAt == nil or sampledAt > entry.protectedSampledAt then
            entry.protectedSampledAt = sampledAt
          end
        elseif entry.protectedUntil > 0.0 and entry.protectedSampledAt ~= nil and sampledAt > entry.protectedSampledAt then
          entry.protectedUntil = 0.0
          entry.protectedSampledAt = sampledAt
        end
      end
    end
    return true
  end

  local function check_source_stale(ev, sourceAttrs, mutate)
    if type(ev) ~= "table" then
      return false
    end
    local srcUid, rawSrcLife = PresentationRules.cue_source(ev)
    if srcUid == nil then
      return false
    end
    local key = norm_uid(srcUid)
    local entry = lives[key]
    local tomb = tombstones[key]
    local curLife = entry and entry.life or nil
    if type(sourceAttrs) == "table" then
      local attrLife = to_positive_life(sourceAttrs[ATTR_LIFE_ID])
      if attrLife ~= nil then
        if tomb == nil then
          if mutate then
            entry = advance_life(srcUid, attrLife)
            curLife = entry and entry.life or curLife
          elseif curLife == nil or attrLife > curLife then
            curLife = attrLife
          end
        elseif can_reenter_from_current_attrs(tomb, attrLife) then
          if mutate then
            remove_tombstone(key)
            entry = advance_life(srcUid, attrLife)
            tomb = nil
            curLife = entry and entry.life or curLife
          else
            tomb = nil
            if curLife == nil or attrLife > curLife then
              curLife = attrLife
            end
          end
        end
      end
    end
    local srcLife = to_positive_life(rawSrcLife)
    local emittedAt = to_nonneg_finite(ev.serverTime)
    if entry == nil and tomb ~= nil then
      if srcLife ~= nil then
        if not can_reenter_from_event(tomb, srcLife, emittedAt, false) then
          return true
        end
        if mutate then
          remove_tombstone(key)
          advance_life(srcUid, srcLife)
        end
        return false
      end
      if not can_reenter_from_event(tomb, nil, emittedAt, false) then
        return true
      end
      return false
    end
    if mutate and entry ~= nil then
      lru_touch(entry)
    end
    if srcLife ~= nil then
      if curLife ~= nil and srcLife < curLife then
        return true
      end
      if mutate then
        advance_life(srcUid, srcLife)
      end
      return false
    end
    if emittedAt > 0 and entry ~= nil and entry.respawnAt ~= nil and emittedAt < entry.respawnAt then
      return true
    end
    return false
  end

  function gate.is_source_stale(ev, sourceAttrs)
    return check_source_stale(ev, sourceAttrs, true)
  end

  function gate.is_source_stale_readonly(ev, sourceAttrs)
    return check_source_stale(ev, sourceAttrs, false)
  end

  function gate.record(ev, now, attrs)
    if type(ev) ~= "table" then
      return true
    end
    local kind = ev.type
    local uid = PresentationRules.cue_target(ev)
    if uid == nil then
      return true
    end
    local key = norm_uid(uid)
    local emittedAt = to_nonneg_finite(ev.serverTime)
    local life = to_positive_life(ev.lifeId)
    local attrLife = type(attrs) == "table" and to_positive_life(attrs[ATTR_LIFE_ID]) or nil
    local tomb = tombstones[key]
    if tomb ~= nil then
      if attrLife ~= nil and can_reenter_from_current_attrs(tomb, attrLife) then
        remove_tombstone(key)
      elseif can_reenter_from_event(tomb, life, emittedAt, kind == "player_respawn") then
        remove_tombstone(key)
      else
        return false
      end
    end
    local entry = ensure_entry(uid)
    if attrLife ~= nil then
      advance_life(uid, attrLife)
    end

    local curLife = entry.life
    if life ~= nil then
      if curLife ~= nil and life < curLife then
        return false
      end
      if kind == "player_respawn" and (entry.seenRespawnLife == life or entry.deadLife == life) then
        return false
      end
      advance_life(uid, life)
    else
      local lastRespawnAt = entry.respawnAt
      if emittedAt > 0 and lastRespawnAt ~= nil and emittedAt < lastRespawnAt then
        return false
      end
    end

    if kind == "player_respawn" then
      if emittedAt > 0 then
        local prevAt = entry.respawnAt
        if life == nil and prevAt ~= nil and prevAt == emittedAt then
          return false
        end
        if prevAt == nil or emittedAt > prevAt then
          entry.respawnAt = emittedAt
        end
      end
      if life ~= nil then
        entry.seenRespawnLife = life
        if entry.pendingLife == nil or entry.pendingLife < life then
          clear_pending(entry)
        end
      else
        clear_pending(entry)
      end
      return true
    end

    if kind ~= "player_kill" and kind ~= "held_item_used" then
      return true
    end

    if kind == "player_kill" and life ~= nil then
      mark_dead_life(entry, life)
      return true
    end

    local deathUntil, shieldUntil, protectedUntil
    if kind == "player_kill" then
      deathUntil = (emittedAt > 0 and emittedAt or now) + EVENT_GATE_TTL_SEC
    elseif ev.itemId == HELD_ITEM.INVULNERABLE_SHIELD then
      if ev.invulnerableEnd ~= nil then
        local shieldEnd = to_nonneg_finite(ev.invulnerableEnd)
        if shieldEnd <= now then
          return false
        end
        shieldUntil = shieldEnd
      else
        shieldUntil = now + EVENT_GATE_TTL_SEC
      end
    elseif ev.itemId == HELD_ITEM.TELEPORT then
      protectedUntil = to_nonneg_finite(ev.protectedEnd)
    end
    if not ((deathUntil or 0) > now or (shieldUntil or 0) > now or (protectedUntil or 0) > now) then
      return true
    end
    if life ~= nil and (entry.pendingLife == nil or entry.pendingLife < life) then
      entry.pendingLife = life
    end
    local evTime = emittedAt > 0 and emittedAt or now
    if deathUntil ~= nil then
      if entry.deathUntil <= now then
        entry.sawDead = false
      end
      entry.deathUntil = math.max(entry.deathUntil, deathUntil)
      entry.shieldUntil, entry.protectedUntil = 0.0, 0.0
      entry.shieldSampledAt, entry.protectedSampledAt = nil, nil
    elseif entry.deathUntil <= now and (entry.life == nil or entry.deadLife ~= entry.life) then
      if shieldUntil ~= nil then
        entry.shieldUntil = math.max(entry.shieldUntil, shieldUntil)
        if is_finite_number(evTime) and (entry.shieldSampledAt == nil or evTime > entry.shieldSampledAt) then
          entry.shieldSampledAt = evTime
        end
        if is_finite_number(evTime) and (entry.protectedSampledAt == nil or evTime >= entry.protectedSampledAt) then
          entry.protectedUntil = 0.0
          entry.protectedSampledAt = evTime
        end
      end
      if protectedUntil ~= nil then
        entry.protectedUntil = math.max(entry.protectedUntil, protectedUntil)
        if is_finite_number(evTime) and (entry.protectedSampledAt == nil or evTime > entry.protectedSampledAt) then
          entry.protectedSampledAt = evTime
        end
      end
    end
    return true
  end

  function gate.apply(flags, uid, now)
    if type(flags) ~= "table" or uid == nil then
      return flags
    end
    local key = norm_uid(uid)
    local attrLife = to_positive_life(flags.lifeId)
    local tomb = tombstones[key]
    if tomb ~= nil then
      if attrLife ~= nil and can_reenter_from_current_attrs(tomb, attrLife) then
        remove_tombstone(key)
        advance_life(uid, attrLife)
      else
        return flags
      end
    elseif attrLife ~= nil then
      advance_life(uid, attrLife)
    end
    local entry = lives[key]
    if entry == nil then
      return flags
    end
    if entry.life ~= nil and entry.deadLife == entry.life then
      local f = PresentationRules.extract_state_flags(nil, now, flags)
      f.known, f.dead = true, true
      f.lifeId = entry.life
      return f
    end
    if flags.dead then
      if type(now) == "number" and entry.deathUntil > now and (attrLife == nil or entry.pendingLife == nil or entry.pendingLife == attrLife) then
        entry.sawDead = true
        flags.hudDeadSampledAt = nil
      end
      return flags
    end
    if type(now) ~= "number" then
      return flags
    end
    if entry.sawDead then
      if entry.deathUntil <= now then
        entry.sawDead = false
      elseif flags.alive then
        clear_pending(entry)
        return flags
      end
    end
    if entry.deathUntil > now then
      local f = PresentationRules.extract_state_flags(nil, now, flags)
      f.known, f.dead = true, true
      f.lifeId = attrLife
    elseif entry.shieldUntil > now then
      flags.known, flags.invulnerable = true, true
    elseif not flags.invulnerable and entry.protectedUntil > now then
      flags.known, flags.protected = true, true
      flags.protectedRemain = math.max(flags.protectedRemain, entry.protectedUntil - now)
    end
    return flags
  end

  function gate.resolve_state_flags(uid, attrs, now, out)
    local attrLife = type(attrs) == "table" and to_positive_life(attrs[ATTR_LIFE_ID]) or nil
    local entry = nil
    if uid ~= nil then
      local key = norm_uid(uid)
      local tomb = tombstones[key]
      if tomb ~= nil then
        if attrLife ~= nil then
          if can_reenter_from_current_attrs(tomb, attrLife) then
            remove_tombstone(key)
            entry = advance_life(uid, attrLife)
          else
            return PresentationRules.extract_state_flags(nil, now, out), true
          end
        else
          return PresentationRules.extract_state_flags(attrs, now, out), false
        end
      else
        if attrLife ~= nil then
          entry = advance_life(uid, attrLife)
        else
          entry = lives[key]
          if entry ~= nil and type(attrs) == "table" then
            lru_touch(entry)
          end
        end
      end
    end
    local curLife = entry and entry.life or nil
    local attrsStale = (attrLife ~= nil and curLife ~= nil and attrLife < curLife)
    local flags
    if attrsStale then
      flags = PresentationRules.extract_state_flags(nil, now, out)
    else
      flags = PresentationRules.extract_state_flags(attrs, now, out)
    end
    if not flags.known and entry ~= nil and entry.hud ~= nil then
      local hud = entry.hud
      local hudLife = hud.lifeId
      local hudMatches = (curLife ~= nil and hudLife == curLife)
        or (curLife == nil and hudLife == nil)
      if hudMatches then
        local tNow = type(now) == "number" and now or 0.0
        local hudState = hud.state
        if hudState == STATE_DEAD then
          flags = PresentationRules.extract_state_flags(nil, tNow, flags)
          flags.known = true
          flags.dead = true
          flags.lifeId = hudLife
          -- 仅最终由 HUD DEAD 回退得到的阵亡携带权威采样时刻，供调用方判断其是否早于复活。
          flags.hudDeadSampledAt = hud.sampledAt
        elseif hudState == STATE_ALIVE or hudState == Config.PLAYER_STATE.RESPAWNING then
          flags.known = true
          flags.alive = (hudState == STATE_ALIVE)
          flags.dead = false
          flags.lifeId = hudLife or flags.lifeId
          if attrsStale or type(attrs) ~= "table" then
            flags.invulnerable = hud.invulnerableEnd > tNow
            flags.protected = hud.protectedEnd > tNow
            flags.protectedRemain = flags.protected and (hud.protectedEnd - tNow) or 0.0
            flags.stun = hud.stunEnd > tNow
            flags.slow = hud.slowEnd > tNow
            flags.speed_boost = hud.speedBoostEnd > tNow
            flags.blade_expand = (hud.expandEnd or 0.0) > tNow
            flags.blade_defense = (hud.defenseEnd or 0.0) > tNow
            flags.red_name = hud.isRedName == true
            flags.leader = hud.isLeader == true
            flags.killStreak = hud.killStreak or 0
            flags.heldItem = hud.heldItem or ""
          else
            flags.invulnerable = flags.invulnerable or (hud.invulnerableEnd > tNow)
            if hud.protectedEnd > tNow then
              flags.protected = true
              flags.protectedRemain = math.max(flags.protectedRemain, hud.protectedEnd - tNow)
            end
            flags.stun = flags.stun or (hud.stunEnd > tNow)
            flags.slow = flags.slow or (hud.slowEnd > tNow)
            flags.speed_boost = flags.speed_boost or (hud.speedBoostEnd > tNow)
            flags.blade_expand = flags.blade_expand or (hud.expandEnd or 0.0) > tNow
            flags.blade_defense = flags.blade_defense or (hud.defenseEnd or 0.0) > tNow
            flags.red_name = flags.red_name or (hud.isRedName == true)
            flags.leader = flags.leader or (hud.isLeader == true)
            if flags.killStreak == 0 and (hud.killStreak or 0) > 0 then
              flags.killStreak = hud.killStreak
            end
            if flags.heldItem == "" and hud.heldItem ~= nil and hud.heldItem ~= "" then
              flags.heldItem = hud.heldItem
            end
          end
        end
      end
    end
    gate.apply(flags, uid, now)
    return flags, attrsStale
  end

  function gate.get_hud_overlay(uid, hudStats, now)
    if uid == nil or type(hudStats) ~= "table" or type(now) ~= "number" then
      return false, 0.0, 0.0, false, false
    end
    if hudStats.state == STATE_DEAD then
      return true, 0.0, 0.0, false, false
    end
    local entry = get_entry(uid)
    if entry == nil then
      return false, 0.0, 0.0, false, false
    end
    local hudLife = to_positive_life(hudStats.lifeId)
    if entry.life ~= nil and entry.deadLife == entry.life and (hudLife == nil or hudLife <= entry.life) then
      return true, 0.0, 0.0, false, true
    end
    if entry.deathUntil > now then
      return true, 0.0, 0.0, false, true
    end
    local staleLife = (hudLife ~= nil and entry.life ~= nil and hudLife < entry.life)
    if staleLife then
      local shieldRem, protRem = 0.0, 0.0
      if entry.pendingLife == entry.life then
        shieldRem = (entry.shieldUntil > now) and (entry.shieldUntil - now) or 0.0
        protRem = (entry.protectedUntil > now) and (entry.protectedUntil - now) or 0.0
      end
      return false, shieldRem, protRem, true, true
    end
    local pendingMatches = (hudLife == nil or entry.pendingLife == nil or entry.pendingLife == hudLife)
    local shieldRem = (pendingMatches and entry.shieldUntil > now) and (entry.shieldUntil - now) or 0.0
    local protRem = (pendingMatches and entry.protectedUntil > now) and (entry.protectedUntil - now) or 0.0
    local hasAuthDefense = entry.hud ~= nil
      and is_finite_number(hudStats.serverTime)
      and entry.hud.sampledAt == hudStats.serverTime
      and entry.hud.lifeId == hudLife
    return false, shieldRem, protRem, false, hasAuthDefense
  end

  function gate.is_raw_hud_defense(uid, hudStats, rawInv, rawProt)
    local entry = get_entry(uid)
    local hud = entry and entry.hud or nil
    if hud == nil or type(hudStats) ~= "table" or not is_finite_number(hudStats.serverTime) then
      return false, false
    end
    if hud.sampledAt ~= hudStats.serverTime or hud.lifeId ~= to_positive_life(hudStats.lifeId) then
      return false, false
    end
    return (rawInv == hud.rawInvRem), (rawProt == hud.rawProtRem)
  end

  function gate.evaluate_target_cue(ev, uid, attrs, now, scratch)
    if not gate.record(ev, now, attrs) then
      return "rejected"
    end
    local flags = gate.resolve_state_flags(uid, attrs, now, scratch)
    if PresentationRules.is_cue_blocked(ev.type, flags) then
      return "blocked"
    end
    return "accepted"
  end

  function gate.adjudicate_event(ev, localId, now, scratch, read_attrs)
    local uid = PresentationRules.cue_target(ev)
    local attrs = read_attrs and read_attrs(uid, localId) or nil
    local decision = gate.evaluate_target_cue(ev, uid, attrs, now, scratch)
    if decision ~= "accepted" then
      return decision, nil
    end
    local srcUid = PresentationRules.cue_source(ev)
    local srcAttrs = read_attrs and read_attrs(srcUid, localId) or nil
    return "accepted", gate.is_source_stale(ev, srcAttrs)
  end

  return gate
end

function PresentationRules.does_cue_override(cueType, targetState)
  local row = CONFLICT_MATRIX_RAW[cueType]
  return row ~= nil and row[targetState] == "suppress"
end

local function control_conflict(existing, dead, invulnerable, protected)
  if dead then
    return PresentationRules.get_conflict_policy("dead", existing)
  elseif invulnerable then
    return PresentationRules.get_conflict_policy("invulnerable", existing)
  elseif protected then
    return PresentationRules.get_conflict_policy("protected", existing)
  end
end

function PresentationRules.is_followed_fx_suppressed(fxTag, flags)
  local rule = fxTag and FOLLOWED_FX_RULES_RAW[fxTag]
  return rule ~= nil and rule.controlState ~= nil and flags ~= nil and flags.known ~= false
    and control_conflict(rule.controlState, flags.dead, flags.invulnerable, flags.protected) == "suppress"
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
  if rule.controlState ~= nil and control_conflict(rule.controlState, flags.dead, flags.invulnerable, flags.protected) == "purge" then
    return true, "invulnerable"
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

function PresentationRules.derive_player_presentation(attrs, now, transient, out, gate, userId, isLocalPlayer)
  local res = out or {}
  local flags, attrsStale
  if gate ~= nil and gate.resolve_state_flags then
    flags, attrsStale = gate.resolve_state_flags(userId, attrs, now, res.flags)
  else
    flags = PresentationRules.extract_state_flags(attrs, now, res.flags)
    if gate ~= nil then
      gate.apply(flags, userId, now)
    end
  end
  res.flags = flags

  if attrsStale then
    res.hitFlashBlocked = true
    res.fresnelMode = "none"
    res.bladeMode = "hidden"
    res.speedBoostTrail = false
    res.showHeldItem = false
    res.showNameplate = false
    res.isRedName = false
    res.allowKillCallout = false
    return res
  end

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
  local alive = flags.alive == true
  local showNameplate = alive and (isLocalPlayer ~= true or (flags.killStreak or 0) >= 1)
  res.showNameplate = showNameplate == true
  res.isRedName = flags.red_name == true
  res.allowKillCallout = (flags.alive and not PresentationRules.is_cue_blocked("kill_callout", flags)) == true
  return res
end

function PresentationRules.derive_hud_capsules(hudStats, out, gate, userId, now)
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
  local pendingShieldRem = 0.0
  local pendingProtRem = 0.0
  local staleLife = false
  local hasAuthDefense = false
  if (not isDead) and gate ~= nil and gate.get_hud_overlay and userId ~= nil and type(now) == "number" then
    local gateDead, gateShieldRem, gateProtRem, gateStale, gateAuth = gate.get_hud_overlay(userId, hudStats, now)
    if gateDead then
      isDead = true
    else
      pendingShieldRem = gateShieldRem or 0.0
      pendingProtRem = gateProtRem or 0.0
      staleLife = (gateStale == true)
      hasAuthDefense = (gateAuth == true)
    end
  end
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

  local invRem, protRem, stunRem, slowRem, speedRem
  if staleLife then
    invRem = pendingShieldRem
    protRem = pendingProtRem
    stunRem = 0.0
    slowRem = 0.0
    speedRem = 0.0
  else
    local rawInv = to_nonneg_finite(hudStats.invulnerableRemain)
    local rawProt = to_nonneg_finite(hudStats.protectedRemain)
    if hasAuthDefense and gate ~= nil and gate.is_raw_hud_defense then
      local invIsRaw, protIsRaw = gate.is_raw_hud_defense(userId, hudStats, rawInv, rawProt)
      invRem = invIsRaw and pendingShieldRem or math.max(rawInv, pendingShieldRem)
      protRem = protIsRaw and pendingProtRem or math.max(rawProt, pendingProtRem)
    else
      invRem = math.max(rawInv, pendingShieldRem)
      protRem = math.max(rawProt, pendingProtRem)
    end
    stunRem = to_nonneg_finite(hudStats.stunRemain)
    slowRem = to_nonneg_finite(hudStats.slowRemain)
    speedRem = to_nonneg_finite(hudStats.speedBoostRemain)
  end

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

  local stunPolicy = control_conflict("stun", false, invRem > 0.0, protRem > 0.0)
  local slowPolicy = control_conflict("slow", false, invRem > 0.0, protRem > 0.0)
  res.stunVisible = stunRem > 0.0 and stunPolicy ~= "purge" and stunPolicy ~= "suppress"
  res.stunRemain = stunPolicy == "purge" and 0.0 or stunRem
  res.slowVisible = slowRem > 0.0 and slowPolicy ~= "purge" and slowPolicy ~= "suppress"
  res.slowRemain = slowPolicy == "purge" and 0.0 or slowRem
  res.speedBoostVisible = speedRem > 0.0
  res.speedBoostRemain = speedRem
  return res
end

return PresentationRules
