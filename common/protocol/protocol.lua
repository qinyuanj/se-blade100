local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
local TutorialState = require("common.kernel.api").TutorialState
local BladeSkillMath = require("common.kernel.api").BladeSkillMath

local Protocol = {}

local ATTRS = Config.ATTRS
local atan2 = math.atan2 or math.atan
local cos = math.cos
local sin = math.sin
local floor = math.floor
local BASE_LEVEL = Config.BASE_LEVEL

local function make_readonly_table(target)
  return setmetatable({}, {
    __index = target,
    __newindex = function()
      error("Protocol.blade_visual_readonly table is read-only", 2)
    end,
    __pairs = function()
      return pairs(target)
    end,
    __metatable = false,
  })
end

local BLADE_VISUAL_BY_LEVEL = {}
do
  local tiers = Config.BLADE_TIERS
  local fallback = tiers[#tiers]
  for lv = BASE_LEVEL, Config.MAX_LEVEL do
    local chosen = fallback
    for i = 1, #tiers do
      if lv >= tiers[i].minLevel then
        chosen = tiers[i]
        break
      end
    end
    BLADE_VISUAL_BY_LEVEL[lv] = make_readonly_table({
      tier = chosen.tier,
      color = make_readonly_table({ r = chosen.r, g = chosen.g, b = chosen.b }),
      thicknessScale = chosen.thicknessScale,
      glowIntensity = chosen.glowIntensity,
    })
  end
  BLADE_VISUAL_BY_LEVEL = make_readonly_table(BLADE_VISUAL_BY_LEVEL)
end

Protocol.BLADE_VISUAL_BY_LEVEL = BLADE_VISUAL_BY_LEVEL

function Protocol.pack_player_attrs(playerState, now)
  if now ~= nil then
    Stats.sync_effective_blade_length(playerState, now)
  end
  local anchor = playerState.anchor
  local computed = playerState.stats
  local mask = Geometry.mask_from_durabilities(playerState.blades, computed.bladeCount)
  local expandActiveEnd = BladeSkillMath.get_active_end(playerState, Config.BLADE_SKILL.EXPAND, now or 0.0)
  local expandCdEnd = BladeSkillMath.get_cooldown_end(playerState, Config.BLADE_SKILL.EXPAND)
  if expandCdEnd <= (now or 0.0) then
    expandCdEnd = 0.0
  end
  local defenseActiveEnd = BladeSkillMath.get_active_end(playerState, Config.BLADE_SKILL.DEFENSE, now or 0.0)
  local defenseCdEnd = BladeSkillMath.get_cooldown_end(playerState, Config.BLADE_SKILL.DEFENSE)
  if defenseCdEnd <= (now or 0.0) then
    defenseCdEnd = 0.0
  end
  local curHealth = playerState.health or 0
  local curMaxHealth = computed.maxHealth or Config.BASE_MAX_HEALTH
  local curLifeId = playerState.lifeId or 0
  local healthVer = playerState.healthVer or 0
  if playerState._packedHealth ~= curHealth
    or playerState._packedMaxHealth ~= curMaxHealth
    or playerState._packedHealthLifeId ~= curLifeId
  then
    healthVer = healthVer + 1
    playerState.healthVer = healthVer
    playerState._packedHealth = curHealth
    playerState._packedMaxHealth = curMaxHealth
    playerState._packedHealthLifeId = curLifeId
  end

  return {
    [ATTRS.ANCHOR_TIME] = anchor.anchorTime,
    [ATTRS.ANCHOR_THETA] = anchor.anchorTheta,
    [ATTRS.OMEGA] = anchor.omegaRad,
    [ATTRS.COUNT] = computed.bladeCount,
    [ATTRS.LENGTH] = computed.bladeLength,
    [ATTRS.LEVEL] = computed.bladeLevel,
    [ATTRS.MASK] = mask,
    [ATTRS.INVULNERABLE_END] = playerState.invulnerableEnd or 0.0,
    [ATTRS.PROTECTED_END] = playerState.protectedEnd or 0.0,
    [ATTRS.STUN_END] = playerState.stunEnd or 0.0,
    [ATTRS.SLOW_END] = playerState.slowEnd or 0.0,
    [ATTRS.SPEED_BOOST_END] = playerState.speedBoostEnd or 0.0,
    [ATTRS.HELD_ITEM] = playerState.heldItem or "",
    [ATTRS.IS_LEADER] = playerState.isLeader == true,
    [ATTRS.STATE] = playerState.state or Config.PLAYER_STATE.ALIVE,
    [ATTRS.LIFE_ID] = playerState.lifeId or 0,
    [ATTRS.REFORGE_END] = playerState.reforgeEnd or 0.0,
    [ATTRS.KILL_STREAK] = playerState.killStreak or 0,
    [ATTRS.IS_RED_NAME] = playerState.isRedName == true,
    [ATTRS.BODY_RADIUS] = computed.bodyRadius or Config.BODY_RADIUS,
    [ATTRS.DISPLAY_NAME] = playerState.name or tostring(playerState.userId or ""),
    [ATTRS.HEALTH] = curHealth,
    [ATTRS.MAX_HEALTH] = curMaxHealth,
    [ATTRS.HEALTH_VER] = healthVer,
    [ATTRS.SKILL_EXPAND_END] = expandActiveEnd,
    [ATTRS.SKILL_EXPAND_CD_END] = expandCdEnd,
    [ATTRS.SKILL_DEFENSE_END] = defenseActiveEnd,
    [ATTRS.SKILL_DEFENSE_CD_END] = defenseCdEnd,
  }
end

local FRESNEL_MODE_MAP = {
  shield = Config.FRESNEL_SHIELD,
  protected = Config.FRESNEL_PROTECTED,
  leader = Config.FRESNEL_LEADER,
  red_name = Config.FRESNEL_RED_NAME,
  stun = Config.FRESNEL_STUN,
  slow = Config.FRESNEL_SLOW,
  speed_boost = Config.FRESNEL_SPEED_BOOST,
  hit_flash = Config.FRESNEL_HIT_FLASH,
}

local SLOW_FRESNEL_MIN_SCALE = 0.72
local SLOW_FRESNEL_MIN_INTENSITY = 40

function Protocol.fresnel_spec(mode)
  local cfg = FRESNEL_MODE_MAP[mode] or Config.FRESNEL_NONE
  local resolvedMode = FRESNEL_MODE_MAP[mode] and mode or "none"
  local scale = cfg.scale
  local intensity = cfg.intensity
  if resolvedMode == "slow" then
    if (scale or 0.0) < SLOW_FRESNEL_MIN_SCALE then
      scale = SLOW_FRESNEL_MIN_SCALE
    end
    if (intensity or 0.0) < SLOW_FRESNEL_MIN_INTENSITY then
      intensity = SLOW_FRESNEL_MIN_INTENSITY
    end
  end
  return {
    mode = resolvedMode,
    scale = scale,
    color = { r = cfg.r, g = cfg.g, b = cfg.b, a = cfg.a },
    intensity = intensity,
  }
end

function Protocol.blade_visual_readonly(level)
  local lv = level or BASE_LEVEL
  local cached = BLADE_VISUAL_BY_LEVEL[lv]
  if cached then
    return cached
  end
  local tiers = Config.BLADE_TIERS
  for i = 1, #tiers do
    if lv >= tiers[i].minLevel then
      return BLADE_VISUAL_BY_LEVEL[tiers[i].minLevel] or {
        tier = tiers[i].tier,
        color = { r = tiers[i].r, g = tiers[i].g, b = tiers[i].b },
        thicknessScale = tiers[i].thicknessScale,
        glowIntensity = tiers[i].glowIntensity,
      }
    end
  end
  return BLADE_VISUAL_BY_LEVEL[BASE_LEVEL]
end

function Protocol.ice_visual_spec(kind, hp, maxHp, rewardKind, rewardId)
  local key = (kind == Config.ICE_KIND.RARE) and Config.ICE_KIND.RARE or Config.ICE_KIND.NORMAL
  local cfg = Config.ICE_VISUALS[key]
  local maxVal = (maxHp and maxHp > 0) and maxHp or 1
  local ratio = math.max(0.0, math.min(1.0, (hp or maxVal) / maxVal))
  local r, g, b = cfg.color.r, cfg.color.g, cfg.color.b
  local ar, ag, ab = cfg.accentColor.r, cfg.accentColor.g, cfg.accentColor.b
  local preview = rewardId and Config.LOOT_DROP_VISUALS and Config.LOOT_DROP_VISUALS[rewardId] or nil
  if preview and preview.color then
    r = floor(r * 0.45 + preview.color.r * 0.55 + 0.5)
    g = floor(g * 0.45 + preview.color.g * 0.55 + 0.5)
    b = floor(b * 0.45 + preview.color.b * 0.55 + 0.5)
    ar, ag, ab = preview.color.r, preview.color.g, preview.color.b
  end
  return {
    kind = key,
    tier = key,
    meshId = cfg.meshId,
    skinId = cfg.skinId,
    offsetY = cfg.offsetY or 0.0,
    effectOffsetY = cfg.effectOffsetY or 0.0,
    color = { r = r, g = g, b = b },
    accentColor = { r = ar, g = ag, b = ab },
    scale = cfg.scale,
    glow = cfg.glow,
    glowIntensity = cfg.glowIntensity,
    alpha = cfg.minAlpha + (1.0 - cfg.minAlpha) * ratio,
    rewardKind = rewardKind,
    rewardId = rewardId,
    previewLabel = preview and preview.label or nil,
    previewColor = preview and { r = preview.color.r, g = preview.color.g, b = preview.color.b } or nil,
    previewMeshId = preview and preview.meshId or nil,
    previewSkinId = preview and preview.skinId or nil,
    previewScale = preview and preview.scale or nil,
  }
end

function Protocol.loot_drop_visual_spec(rewardKind, rewardId, now, drop)
  local cfg = (rewardId and Config.LOOT_DROP_VISUALS and Config.LOOT_DROP_VISUALS[rewardId])
    or Config.LOOT_DROP_VISUAL
  local tNow = now or 0.0
  local isLocked = false
  local isBlinking = false
  local bounceOffsetY = 0.0
  local renderX = drop and drop.x or nil
  local renderZ = drop and drop.z or nil
  local scaleMul = 1.0
  local alpha = 0.95
  local blinkVisible = true

  if drop then
    local spawnAt = drop.spawnAt or 0.0
    local unlockAt = drop.unlockAt or 0.0
    if unlockAt > spawnAt and tNow < unlockAt then
      isLocked = true
      local u = math.max(0.0, math.min(1.0, (tNow - spawnAt) / (unlockAt - spawnAt)))
      bounceOffsetY = 4.0 * u * (1.0 - u) * 1.4
      scaleMul = 0.80 + 0.20 * u
      alpha = 0.65
      if drop.originX ~= nil and drop.x ~= nil then
        renderX = drop.originX + (drop.x - drop.originX) * u
      end
      if drop.originZ ~= nil and drop.z ~= nil then
        renderZ = drop.originZ + (drop.z - drop.originZ) * u
      end
    else
      bounceOffsetY = 0.15 * sin(tNow * 4.0)
    end

    if drop.expireAt ~= nil then
      local remain = drop.expireAt - tNow
      local blinkWindow = Config.DROP_BLINK_SEC or 5.0
      if remain <= blinkWindow then
        isBlinking = true
        local phase = floor((blinkWindow - math.max(0.0, remain)) * 6.0) % 2
        if phase == 1 then
          alpha = 0.25
          blinkVisible = false
        end
      end
    end
  end

  local c = cfg.color or Config.LOOT_DROP_VISUAL.color
  local ac = cfg.accentColor or Config.LOOT_DROP_VISUAL.accentColor
  return {
    rewardKind = rewardKind or "upgrade",
    rewardId = rewardId or "blade_level",
    label = cfg.label or "",
    meshId = cfg.meshId,
    skinId = cfg.skinId,
    offsetY = (cfg.offsetY or 0.0) + bounceOffsetY,
    bounceOffsetY = bounceOffsetY,
    rotationOffset = cfg.rotationOffset,
    pivotOffset = cfg.pivotOffset,
    renderX = renderX,
    renderZ = renderZ,
    scale = (cfg.scale or 0.78) * scaleMul * (Config.LOOT_DROP_WORLD_SCALE_MUL or 1.0),
    color = { r = c.r, g = c.g, b = c.b },
    accentColor = { r = ac.r, g = ac.g, b = ac.b },
    glow = cfg.glow == true,
    glowIntensity = cfg.glowIntensity or 0,
    alpha = alpha,
    isLocked = isLocked,
    isBlinking = isBlinking,
    blinkVisible = blinkVisible,
  }
end

function Protocol.is_nonzero_vec3(v)
  return v ~= nil and ((v.x or 0.0) ~= 0.0 or (v.y or 0.0) ~= 0.0 or (v.z or 0.0) ~= 0.0)
end

function Protocol.compose_yaw_rest_components(
  x, y, z, yaw, yawSign,
  a00, a01, a02, a10, a11, a12, a20, a21, a22,
  px, py, pz
)
  local c = cos(yaw)
  local signedSin = (yawSign or 1.0) * sin(yaw)
  local m00 = c * a00 + signedSin * a20
  local m01 = c * a01 + signedSin * a21
  local m02 = c * a02 + signedSin * a22
  local m10 = a10
  local m11 = a11
  local m12 = a12
  local m20 = -signedSin * a00 + c * a20
  local m21 = -signedSin * a01 + c * a21
  local m22 = -signedSin * a02 + c * a22

  local tx, ty, tz = x, y, z
  if px ~= nil or py ~= nil or pz ~= nil then
    local lx = px or 0.0
    local ly = py or 0.0
    local lz = pz or 0.0
    if lx ~= 0.0 or ly ~= 0.0 or lz ~= 0.0 then
      tx = x - (m00 * lx + m01 * ly + m02 * lz)
      ty = y - (m10 * lx + m11 * ly + m12 * lz)
      tz = z - (m20 * lx + m21 * ly + m22 * lz)
    end
  end
  return tx, ty, tz, m00, m01, m02, m10, m11, m12, m20, m21, m22
end

function Protocol.build_perm_caps(permStats, permRespawnCharmCount)
  local perm = Stats.copy_stats(permStats, Config.MAX_PERM_STEPS)
  local caps = {
    respawnCharm = Stats.is_respawn_charm_capped(permRespawnCharmCount),
  }
  for _, k in ipairs(Stats.PERM_KEYS) do
    caps[k] = Stats.is_perm_stat_capped(perm, k)
  end
  return caps
end

function Protocol.build_shop_items(permStats, permRespawnCharmCount, isDead)
  local perm = Stats.copy_stats(permStats, Config.MAX_PERM_STEPS)
  local charms = Stats.clamp(permRespawnCharmCount or 0, 0, Config.MAX_RESPAWN_CHARMS)
  local items = {}

  for _, entry in ipairs(Config.SHOP_CATALOG) do
    local current = 0
    local capped = false
    if entry.category == "perm_stat" then
      current = perm[entry.permKey] or 0
      capped = current >= Config.MAX_PERM_STEPS
    elseif entry.category == "respawn_charm" then
      current = charms
      capped = charms >= Config.MAX_RESPAWN_CHARMS
    end
    local disabled = capped or (entry.category == "respawn" and not isDead)
    items[#items + 1] = {
      goodsId = entry.goodsId,
      category = entry.category,
      permKey = entry.permKey,
      respawnMode = entry.respawnMode,
      label = entry.label,
      current = current,
      max = entry.cap,
      capped = capped,
      disabled = disabled,
    }
  end

  return items
end

function Protocol.build_hud_payload(playerState, now)
  local tNow = now or 0.0
  playerState.uiStateSeq = (playerState.uiStateSeq or 0) + 1
  Stats.sync_effective_blade_length(playerState, tNow)
  local s = playerState.stats
  local perm = playerState.permStats or {}
  local run = playerState.runStats or {}
  local bladeCount = s.bladeCount
  local aliveBlades = 0
  local bladesSnapshot = {}
  for i = 1, bladeCount do
    local dur = playerState.blades and playerState.blades[i]
    if type(dur) == "number" and dur > 0 then
      bladesSnapshot[i] = dur
      aliveBlades = aliveBlades + 1
    else
      bladesSnapshot[i] = 0
    end
  end

  local invulnerableRemain = math.max(0.0, (playerState.invulnerableEnd or 0.0) - tNow)
  local protectedRemain = math.max(0.0, (playerState.protectedEnd or 0.0) - tNow)
  local stunRemain = math.max(0.0, (playerState.stunEnd or 0.0) - tNow)
  local slowRemain = math.max(0.0, (playerState.slowEnd or 0.0) - tNow)
  local speedBoostRemain = math.max(0.0, (playerState.speedBoostEnd or 0.0) - tNow)
  local state = playerState.state or Config.PLAYER_STATE.ALIVE
  local heldItem = playerState.heldItem or ""
  local canUseExpand, expandDisabledReason = BladeSkillMath.can_cast(
    playerState, Config.BLADE_SKILL.EXPAND, tNow
  )
  local expandActiveEnd = BladeSkillMath.get_active_end(playerState, Config.BLADE_SKILL.EXPAND, tNow)
  local expandCdRemain = math.max(0.0, BladeSkillMath.get_cooldown_end(playerState, Config.BLADE_SKILL.EXPAND) - tNow)
  local canUseDefense, defenseDisabledReason = BladeSkillMath.can_cast(
    playerState, Config.BLADE_SKILL.DEFENSE, tNow
  )
  local defenseActiveEnd = BladeSkillMath.get_active_end(playerState, Config.BLADE_SKILL.DEFENSE, tNow)
  local defenseCdRemain = math.max(0.0, BladeSkillMath.get_cooldown_end(playerState, Config.BLADE_SKILL.DEFENSE) - tNow)

  return {
    kind = "hud_stats",
    serverTime = tNow,
    stateSeq = playerState.uiStateSeq,
    lifeId = playerState.lifeId or 0,
    state = state,
    bladeLevel = s.bladeLevel,
    bladeMaxDur = s.bladeMaxDur,
    bladeCount = bladeCount,
    aliveBladeCount = aliveBlades,
    blades = bladesSnapshot,
    bladeSpeedDeg = s.bladeSpeedDeg,
    bladeLength = s.bladeLength,
    baseBladeLength = s.baseBladeLength or s.bladeLength,
    expandRemain = math.max(0.0, expandActiveEnd - tNow),
    expandCdRemain = expandCdRemain,
    expandCdTotal = Config.BLADE_EXPAND_COOLDOWN,
    canUseExpand = canUseExpand,
    expandDisabledReason = expandDisabledReason,
    defenseRemain = math.max(0.0, defenseActiveEnd - tNow),
    defenseCdRemain = defenseCdRemain,
    defenseCdTotal = Config.BLADE_DEFENSE_COOLDOWN,
    canUseDefense = canUseDefense,
    defenseDisabledReason = defenseDisabledReason,
    walkSpeed = s.walkSpeed,
    health = playerState.health,
    maxHealth = s.maxHealth,
    invulnerableRemain = invulnerableRemain,
    protectedRemain = protectedRemain,
    stunRemain = stunRemain,
    slowRemain = slowRemain,
    speedBoostRemain = speedBoostRemain,
    reforgeRemain = math.max(0.0, (playerState.reforgeEnd or 0.0) - tNow),
    isInvulnerable = invulnerableRemain > 0.0,
    isProtected = protectedRemain > 0.0,
    isStunned = stunRemain > 0.0,
    isSlowed = slowRemain > 0.0,
    isSpeedBoosted = speedBoostRemain > 0.0,
    heldItem = heldItem,
    canUseHeldItem = (state == Config.PLAYER_STATE.ALIVE) and (heldItem ~= "") and (stunRemain <= 0.0),
    killCount = playerState.killCount or 0,
    killStreak = playerState.killStreak or 0,
    isLeader = playerState.isLeader == true,
    respawnCount = playerState.respawnCount or 0,
    respawnRemain = math.max(0.0, playerState.respawnRemain or 0.0),
    permRespawnCharmCount = playerState.permRespawnCharmCount or 0,
    permStats = Stats.copy_stats(perm, Config.MAX_PERM_STEPS),
    runStats = Stats.copy_stats(run),
    permCaps = Protocol.build_perm_caps(perm, playerState.permRespawnCharmCount or 0),
    caps = {
      bladeLevel = s.bladeLevel >= Config.MAX_LEVEL,
      bladeCount = s.bladeCount >= Config.MAX_BLADE_COUNT,
      bladeSpeed = s.bladeSpeedDeg >= Config.MAX_BLADE_SPEED_DEG,
      bladeLength = (s.baseBladeLength or s.bladeLength) >= Config.MAX_BLADE_LENGTH,
      walkSpeed = ((perm.move or 0) + (run.move or 0)) >= Config.MAX_MOVE_STEPS,
      maxHealth = ((perm.hp or 0) + (run.hp or 0)) >= Config.MAX_HP_STEPS,
    },
  }
end

function Protocol.build_tutorial_payload(state, now, extra)
  local opts = type(extra) == "table" and extra or {}
  local snapshot = TutorialState.snapshot(state) or TutorialState.snapshot(TutorialState.default_state())
  local active = snapshot.active == true
  if type(opts.active) == "boolean" then
    active = opts.active
  end
  local finished = snapshot.finished == true
  local target = type(opts.target) == "table" and opts.target or nil
  local skillHint = nil
  if type(opts.skillHint) == "table" and type(opts.skillHint.kind) == "string" then
    skillHint = {
      kind = opts.skillHint.kind,
      skillId = opts.skillHint.skillId,
      key = opts.skillHint.key,
      text = opts.skillHint.text,
    }
  end
  local step = (type(opts.step) == "string") and opts.step or snapshot.step
  local protectionRemain = (type(opts.protectionRemain) == "number") and opts.protectionRemain or snapshot.protectionRemain
  local hint = opts.hint
  if type(hint) ~= "string" then
    if step == TutorialState.STEP.COMBAT and protectionRemain <= 0.0 then
      hint = TutorialState.COMBAT_ENGAGE_HINT
    else
      hint = TutorialState.hint_for(step)
    end
  end
  local canSkip = active
  if type(opts.canSkip) == "boolean" then
    canSkip = opts.canSkip
  end
  return {
    kind = "tutorial_progress",
    serverTime = now or 0.0,
    status = snapshot.status,
    step = step,
    active = active,
    finished = finished,
    completed = snapshot.completed == true,
    skipped = snapshot.skipped == true,
    stepIndex = TutorialState.step_index(step),
    stepCount = snapshot.stepCount,
    protectionRemain = protectionRemain,
    rewardClaimed = snapshot.rewardClaimed == true,
    guaranteeEnded = snapshot.guaranteeEnded == true,
    guaranteeActive = snapshot.guaranteeActive == true,
    target = target,
    targetKind = target and target.kind or nil,
    targetId = target and target.id or nil,
    hint = hint,
    skillHint = skillHint,
    canSkip = canSkip,
    relearnAvailable = finished or snapshot.status == TutorialState.STATUS.SKIPPED,
    hintOnly = opts.hintOnly == true,
    event = opts.event,
    completedStep = opts.completedStep,
    nextStep = opts.nextStep,
    completedSteps = opts.completedSteps,
    bladeChange = opts.bladeChange,
    feedback = opts.feedback,
    feedbackUntil = opts.feedbackUntil,
  }
end

function Protocol.normalize_pre_death_stats(rawStats, permStats, runStats, extra)
  local src = type(rawStats) == "table" and rawStats or {}
  local perm = type(permStats) == "table" and permStats or {}
  local run = type(runStats) == "table" and runStats or {}
  local opts = type(extra) == "table" and extra or {}
  local hasTempSpeedMod = Stats.has_temp_speed_mod(src, opts)
  local computed = Stats.compute(perm, run, false, opts.isRedName == true, false)

  local bladeLevel = Stats.clamp(src.bladeLevel or computed.bladeLevel, Config.BASE_LEVEL, Config.MAX_LEVEL)
  local bladeCount = Stats.clamp(src.bladeCount or computed.bladeCount, Config.BASE_BLADE_COUNT, Config.MAX_BLADE_COUNT)
  local bladeSpeedDeg = Stats.clamp(src.bladeSpeedDeg or computed.bladeSpeedDeg, Config.BASE_BLADE_SPEED_DEG, Config.MAX_BLADE_SPEED_DEG)
  local bladeLength = Stats.clamp(src.bladeLength or computed.bladeLength, Config.BASE_BLADE_LENGTH, Config.MAX_BLADE_LENGTH)

  local maxNormalWalkSpeed = Config.BASE_WALK_SPEED * (1.0 + Config.MAX_WALK_SPEED_BONUS)
  local rawWalkSpeed = (type(src.walkSpeed) == "number" and src.walkSpeed > 0) and src.walkSpeed or nil
  local canUseRawWalkSpeed = (rawWalkSpeed ~= nil)
    and (not hasTempSpeedMod)
    and (rawWalkSpeed <= maxNormalWalkSpeed + 1e-6)

  local moveSteps
  if type(src.moveSteps) == "number" then
    moveSteps = Stats.clamp(Stats.round(src.moveSteps), 0, Config.MAX_MOVE_STEPS)
  elseif canUseRawWalkSpeed then
    moveSteps = Stats.clamp(
      Stats.round(((rawWalkSpeed / Config.BASE_WALK_SPEED) - 1.0) / Config.STEP_WALK_SPEED_PCT),
      0,
      Config.MAX_MOVE_STEPS
    )
  else
    moveSteps = computed.moveSteps
  end
  local walkSpeed = canUseRawWalkSpeed
    and rawWalkSpeed
    or (Config.BASE_WALK_SPEED * (1.0 + moveSteps * Config.STEP_WALK_SPEED_PCT))

  local maxHpCap = Config.MAX_HEALTH_CAP
  local maxHealth
  if type(src.maxHealth) == "number" and src.maxHealth > 0 then
    maxHealth = Stats.clamp(Stats.round(src.maxHealth), Config.BASE_MAX_HEALTH, maxHpCap)
  elseif type(src.hpSteps) == "number" then
    local steps = Stats.clamp(Stats.round(src.hpSteps), 0, Config.MAX_HP_STEPS)
    maxHealth = Stats.clamp(Config.BASE_MAX_HEALTH + steps * Config.STEP_MAX_HEALTH, Config.BASE_MAX_HEALTH, maxHpCap)
  else
    maxHealth = Stats.clamp(computed.maxHealth, Config.BASE_MAX_HEALTH, maxHpCap)
  end
  local hpSteps = type(src.hpSteps) == "number"
    and Stats.clamp(Stats.round(src.hpSteps), 0, Config.MAX_HP_STEPS)
    or Stats.clamp(
      Stats.round((maxHealth - Config.BASE_MAX_HEALTH) / Config.STEP_MAX_HEALTH),
      0,
      Config.MAX_HP_STEPS
    )

  return {
    deathId = opts.deathId or src.deathId,
    bladeLevel = bladeLevel,
    bladeMaxDur = src.bladeMaxDur or Stats.blade_max_dur(bladeLevel),
    bladeCount = bladeCount,
    bladeSpeedDeg = bladeSpeedDeg,
    bladeLength = bladeLength,
    walkSpeed = walkSpeed,
    maxHealth = maxHealth,
    moveSteps = moveSteps,
    hpSteps = hpSteps,
    runStats = Stats.copy_stats(run),
    heldItem = opts.heldItem or src.heldItem or "",
    killStreak = opts.killStreak or src.killStreak or 0,
  }
end

local function build_pre_death_stats(playerState)
  local snap = playerState and playerState.deathSnapshot
  if type(snap) ~= "table" then
    return nil
  end
  local base = nil
  local permSrc = type(snap.permStats) == "table" and snap.permStats or playerState.permStats
  if type(snap.preDeathStats) == "table" then
    base = snap.preDeathStats
  elseif type(snap.stats) == "table" then
    base = snap.stats
  elseif type(snap.permStats) == "table" then
    base = Stats.compute(snap.permStats, snap.runStats, false, snap.isRedName, false)
  elseif type(playerState.stats) == "table" then
    base = playerState.stats
  end
  return Protocol.normalize_pre_death_stats(base, permSrc, snap.runStats, {
    deathId = snap.deathId,
    heldItem = snap.heldItem or "",
    killStreak = snap.killStreak or 0,
    isRedName = snap.isRedName or playerState.isRedName,
    isSlowed = snap.isSlowed == true,
    isSpeedBoosted = snap.isSpeedBoosted == true,
  })
end

function Protocol.build_respawn_payload(playerState, now, extra)
  local tNow = now or 0.0
  playerState.uiStateSeq = (playerState.uiStateSeq or 0) + 1
  local opts = extra or {}
  local state = playerState.state or Config.PLAYER_STATE.ALIVE
  local isDead = state == Config.PLAYER_STATE.DEAD
  local visible = opts.visible
  if visible == nil then
    visible = isDead
  end
  local remain = isDead and math.max(0.0, playerState.respawnRemain or 0.0) or 0.0
  local isPaused = isDead and playerState.respawnPaused == true
  local pauseRemain = isPaused and math.max(0.0, (playerState.respawnPauseEnd or 0.0) - tNow) or 0.0
  local pauseBudget = isDead
      and math.max(0.0, playerState.respawnPauseBudget or Config.RESPAWN_PAUSE_MAX_SECONDS)
    or 0.0
  local displaySeconds = (remain > 1e-9) and math.ceil(remain - 1e-9) or 0
  local perm = Stats.copy_stats(playerState.permStats, Config.MAX_PERM_STEPS)
  local charms = Stats.clamp(playerState.permRespawnCharmCount or 0, 0, Config.MAX_RESPAWN_CHARMS)
  local preDeathStats = isDead and build_pre_death_stats(playerState) or nil
  local preDeathKillStreak = preDeathStats and (preDeathStats.killStreak or 0) or nil

  return {
    kind = "respawn_state",
    serverTime = tNow,
    stateSeq = playerState.uiStateSeq,
    visible = visible == true,
    state = state,
    respawnRemain = remain,
    respawnTotal = playerState.respawnTotal or 0.0,
    displaySeconds = displaySeconds,
    respawnCount = playerState.respawnCount or 0,
    killCount = playerState.killCount or 0,
    killStreak = playerState.killStreak or 0,
    preDeathKillStreak = preDeathKillStreak,
    permRespawnCharmCount = charms,
    permStats = perm,
    preDeathStats = preDeathStats,
    permCaps = Protocol.build_perm_caps(perm, charms),
    shopItems = Protocol.build_shop_items(perm, charms, isDead),
    isPaused = isPaused,
    pauseRemain = pauseRemain,
    lifeId = playerState.lifeId,
    pauseGoodsId = isPaused and playerState.respawnPauseGoodsId or nil,
    pauseToken = isPaused and playerState.respawnPauseToken or nil,
    pauseStateSeq = playerState.respawnPauseStateSeq or 0,
    pauseClientSeq = playerState.respawnPauseClientSeq or 0,
    detailGoodsId = isDead and playerState.respawnPauseDetailGoodsId or nil,
    completedGoodsId = opts.completedGoodsId,
    closedDetailGoodsId = opts.closedDetailGoodsId,
    releasedGoodsId = opts.releasedGoodsId,
    releasedPauseToken = opts.releasedPauseToken,
    respawnPauseBudget = pauseBudget,
    respawnPauseExhausted = isDead and playerState.respawnPauseExhausted == true or false,
    canAutoRespawn = isDead,
    lastMode = opts.lastMode,
  }
end

function Protocol.build_leader_state_payload(leaderPlayer, pos, now)
  local leader = nil
  if leaderPlayer then
    leader = {
      userId = leaderPlayer.userId,
      name = leaderPlayer.name or tostring(leaderPlayer.userId),
      killCount = leaderPlayer.killCount or 0,
      state = leaderPlayer.state or Config.PLAYER_STATE.ALIVE,
      x = pos and pos.x or 0.0,
      y = pos and pos.y or Config.SPAWN_DEFAULT_Y,
      z = pos and pos.z or 0.0,
    }
  end
  return {
    kind = "leader_state",
    serverTime = now or 0.0,
    leaderUserId = leader and leader.userId or nil,
    leader = leader,
  }
end

local function hidden_leader_arrow(distance, leaderUserId)
  return {
    visible = false,
    alpha = 0.0,
    distance = distance or 0.0,
    dirX = 0.0,
    dirZ = 0.0,
    angleRad = 0.0,
    angleDeg = 0.0,
    screenAngleDeg = 0.0,
    normX = 0.0,
    normY = 0.0,
    edgeX = 0.0,
    edgeY = 0.0,
    leaderUserId = leaderUserId,
  }
end

local function clamp_ray_to_rect(vx, vy, halfW, halfH)
  local ax = math.abs(vx)
  local ay = math.abs(vy)
  if ax < 1e-9 and ay < 1e-9 then
    return 0.0, -halfH
  end
  local scaleX = (ax > 1e-9) and (halfW / ax) or math.huge
  local scaleY = (ay > 1e-9) and (halfH / ay) or math.huge
  local t = math.min(scaleX, scaleY)
  return vx * t, vy * t
end

function Protocol.compute_leader_arrow(localPos, leaderInfo, viewParams)
  local params = viewParams or {}
  if not localPos or not leaderInfo or not leaderInfo.userId then
    return hidden_leader_arrow(0.0, nil)
  end
  if leaderInfo.state and leaderInfo.state ~= Config.PLAYER_STATE.ALIVE then
    return hidden_leader_arrow(0.0, leaderInfo.userId)
  end
  if params.localUserId and params.localUserId == leaderInfo.userId then
    return hidden_leader_arrow(0.0, leaderInfo.userId)
  end

  local dx = (leaderInfo.x or 0.0) - (localPos.x or 0.0)
  local dz = (leaderInfo.z or 0.0) - (localPos.z or 0.0)
  local dist = math.sqrt(dx * dx + dz * dz)
  if dist < Config.LEADER_ARROW_FADE_DIST or dist <= 1e-9 then
    return hidden_leader_arrow(dist, leaderInfo.userId)
  end

  local dirX = dx / dist
  local dirZ = dz / dist
  local angleRad = atan2(dirZ, dirX)
  local w = params.viewportWidth or 1280
  local h = params.viewportHeight or 720
  local margin = params.margin or 48
  local halfW = math.max(1.0, w * 0.5 - margin)
  local halfH = math.max(1.0, h * 0.5 - margin)

  local svx, svy = dirX, -dirZ
  local sp = params.screenPoint
  if sp and sp.x ~= nil and sp.y ~= nil then
    svx = sp.x - w * 0.5
    svy = sp.y - h * 0.5
    if (sp.z or 1.0) < 0.0 then
      svx = -svx
      svy = -svy
    end
  end

  local normX, normY = clamp_ray_to_rect(svx, svy, 1.0, 1.0)
  local offX, offY = clamp_ray_to_rect(svx, svy, halfW, halfH)
  -- EUI 坐标系原点在左下（+Y 向上），SE 节点 Rotation 正值为顺时针（0° 朝右），故对 svy 取反
  local screenAngleDeg = math.deg(atan2(svy == 0 and 0 or -svy, svx))

  return {
    visible = true,
    alpha = 1.0,
    distance = dist,
    dirX = dirX,
    dirZ = dirZ,
    angleRad = angleRad,
    angleDeg = math.deg(angleRad),
    screenAngleDeg = screenAngleDeg,
    normX = normX,
    normY = normY,
    edgeX = w * 0.5 + offX,
    edgeY = h * 0.5 + offY,
    viewportWidth = w,
    viewportHeight = h,
    leaderUserId = leaderInfo.userId,
  }
end

Protocol.FX_EVENT_TYPE = {
  HELD_ITEM_USED = "held_item_used",
  CONTROL_APPLIED = "control_applied",
  BLADE_REFORGE = "blade_reforge",
  PLAYER_RESPAWN = "player_respawn",
  LOOT_DROP_SPAWN = "loot_drop_spawn",
  ICE_BREAK = "ice_break",
  ICE_HIT = "ice_hit",
  LEADER_BOUNTY = "leader_bounty",
  PLAYER_KILL = "player_kill",
  RED_NAME_ENTER = "red_name_enter",
  RED_NAME_SHUTDOWN = "red_name_shutdown",
  LOOT_DROP_PICKUP = "loot_drop_pickup",
  BLADE_BREAK = "blade_break",
  BLADE_CLASH = "blade_clash",
  PLAYER_HIT = "player_hit",
  BLADE_SKILL_STARTED = "blade_skill_started",
  BLADE_SKILL_ENDED = "blade_skill_ended",
  PERM_ITEM_PURCHASED = "perm_item_purchased",
  KEEP_RESPAWN_RESTORED = "keep_respawn_restored",
}

local VALID_FX_EVENT_TYPES = {}
for _, evType in pairs(Protocol.FX_EVENT_TYPE) do
  VALID_FX_EVENT_TYPES[evType] = true
end

local UPGRADE_ID_BY_TYPE = {
  [Config.UPGRADE_TYPE.BLADE_LEVEL] = "blade_level",
  [Config.UPGRADE_TYPE.BLADE_COUNT] = "blade_count",
  [Config.UPGRADE_TYPE.BLADE_SPEED] = "blade_speed",
  [Config.UPGRADE_TYPE.BLADE_LENGTH] = "blade_length",
  [Config.UPGRADE_TYPE.WALK_SPEED] = "walk_speed",
  [Config.UPGRADE_TYPE.MAX_HEALTH] = "max_health",
}
Protocol.UPGRADE_ID_BY_TYPE = UPGRADE_ID_BY_TYPE

function Protocol.validate_fx_event(ev)
  if type(ev) ~= "table" then
    return false, "invalid_fx_event"
  end
  if type(ev.type) ~= "string" or not VALID_FX_EVENT_TYPES[ev.type] then
    return false, "unknown_fx_event_type"
  end
  return true, nil
end

function Protocol.build_fx_event(eventType, fields)
  if type(eventType) ~= "string" or not VALID_FX_EVENT_TYPES[eventType] then
    error("Protocol.build_fx_event: unknown eventType " .. tostring(eventType), 2)
  end
  local ev = { type = eventType }
  if type(fields) == "table" then
    for k, v in pairs(fields) do
      if k ~= "type" then
        ev[k] = v
      end
    end
  end
  if eventType == Protocol.FX_EVENT_TYPE.LEADER_BOUNTY
    or eventType == Protocol.FX_EVENT_TYPE.LOOT_DROP_PICKUP
  then
    if ev.rewardKind == nil then
      ev.rewardKind = "upgrade"
    end
    if ev.rewardId == nil and ev.dropType ~= nil then
      ev.rewardId = UPGRADE_ID_BY_TYPE[ev.dropType] or "blade_level"
    end
  end
  return ev
end

function Protocol.pack_fx_batch(events)
  if type(events) ~= "table" then
    return {}
  end
  local out = {}
  for i = 1, #events do
    local ev = events[i]
    local ok = Protocol.validate_fx_event(ev)
    if ok then
      out[#out + 1] = ev
    end
  end
  return out
end

function Protocol.build_fx_envelope(events)
  return {
    events = Protocol.pack_fx_batch(events),
  }
end

function Protocol.parse_fx_envelope(payload)
  if type(payload) ~= "table" or type(payload.events) ~= "table" then
    return nil
  end
  local raw = payload.events
  local out = {}
  for i = 1, #raw do
    local ev = raw[i]
    if Protocol.validate_fx_event(ev) then
      out[#out + 1] = ev
    end
  end
  return out
end

function Protocol.build_room_leaderboards_payload(opts)
  local o = opts or {}
  local roomKill = type(o.killBoard) == "table" and o.killBoard or {}
  local roomRespawn = type(o.respawnBoard) == "table" and o.respawnBoard or {}
  local globalKill = type(o.globalKillBoard) == "table" and o.globalKillBoard or {}
  local globalRespawn = type(o.globalRespawnBoard) == "table" and o.globalRespawnBoard or {}
  return {
    kind = "room_leaderboards",
    serverTime = o.serverTime or 0.0,
    leaderUserId = o.leaderUserId,
    leader = o.leader,
    boards = {
      kill = {
        mode = "room_and_global",
        room = roomKill,
        global = globalKill,
      },
      respawn = {
        mode = "room_and_global",
        room = roomRespawn,
        global = globalRespawn,
      },
    },
  }
end

function Protocol.parse_room_leaderboards_payload(payload)
  if type(payload) ~= "table" or payload.kind ~= "room_leaderboards" then
    return nil
  end
  local boards = payload.boards
  if type(boards) ~= "table"
    or type(boards.kill) ~= "table" or type(boards.kill.room) ~= "table" or type(boards.kill.global) ~= "table"
    or type(boards.respawn) ~= "table" or type(boards.respawn.room) ~= "table" or type(boards.respawn.global) ~= "table"
  then
    return nil
  end
  return payload
end

return Protocol
