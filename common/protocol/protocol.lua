local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats

local Protocol = {}

local ATTRS = Config.ATTRS
local atan2 = math.atan2 or math.atan
local cos = math.cos
local sin = math.sin
local floor = math.floor
local TWO_PI = math.pi * 2.0
local POW2 = {
  [0] = 1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048,
  4096, 8192, 16384, 32768, 65536, 131072, 262144, 524288, 1048576, 2097152,
}
local BODY_RADIUS = Config.BODY_RADIUS
local BASE_BLADE_LENGTH = Config.BASE_BLADE_LENGTH
local BLADE_HEIGHT_OFFSET = Config.BLADE_HEIGHT_OFFSET
local BASE_LEVEL = Config.BASE_LEVEL
local STATE_ALIVE = Config.PLAYER_STATE.ALIVE
local ATTR_STATE = ATTRS.STATE
local ATTR_COUNT = ATTRS.COUNT
local ATTR_MASK = ATTRS.MASK
local ATTR_LENGTH = ATTRS.LENGTH
local ATTR_ANCHOR_TIME = ATTRS.ANCHOR_TIME
local ATTR_ANCHOR_THETA = ATTRS.ANCHOR_THETA
local ATTR_OMEGA = ATTRS.OMEGA
local ATTR_LEVEL = ATTRS.LEVEL
local ATTR_BODY_RADIUS = ATTRS.BODY_RADIUS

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
  for lv = 1, Config.MAX_LEVEL do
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

local STEP_COS = {}
local STEP_SIN = {}
local STEP_ANGLE = {}
for c = 1, Config.MAX_BLADE_COUNT do
  local step = TWO_PI / c
  STEP_ANGLE[c] = step
  STEP_COS[c] = cos(step)
  STEP_SIN[c] = sin(step)
end

Protocol.STEP_COS = STEP_COS
Protocol.STEP_SIN = STEP_SIN
Protocol.BLADE_VISUAL_BY_LEVEL = BLADE_VISUAL_BY_LEVEL

function Protocol.pack_player_attrs(playerState)
  local anchor = playerState.anchor
  local computed = playerState.stats
  local mask = Geometry.mask_from_durabilities(playerState.blades, computed.bladeCount)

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
    [ATTRS.REFORGE_END] = playerState.reforgeEnd or 0.0,
    [ATTRS.KILL_STREAK] = playerState.killStreak or 0,
    [ATTRS.IS_RED_NAME] = playerState.isRedName == true,
    [ATTRS.BODY_RADIUS] = computed.bodyRadius or Config.BODY_RADIUS,
    [ATTRS.DISPLAY_NAME] = playerState.name or tostring(playerState.userId or ""),
  }
end

local function is_attr_time_active(attrs, key, now)
  if not attrs then
    return false
  end
  local endTime = attrs[key] or 0.0
  return endTime > now
end

function Protocol.is_invulnerable_active(attrs, now)
  return is_attr_time_active(attrs, ATTRS.INVULNERABLE_END, now)
end

function Protocol.is_protected_active(attrs, now)
  return is_attr_time_active(attrs, ATTRS.PROTECTED_END, now)
end

function Protocol.is_stun_active(attrs, now)
  return is_attr_time_active(attrs, ATTRS.STUN_END, now)
end

function Protocol.is_slow_active(attrs, now)
  return is_attr_time_active(attrs, ATTRS.SLOW_END, now)
end

function Protocol.is_speed_boost_active(attrs, now)
  return is_attr_time_active(attrs, ATTRS.SPEED_BOOST_END, now)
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

function Protocol.resolve_fresnel_mode(isLeader, isInvulnerable, isStunned, isSlowed, isRedName, isProtected, isSpeedBoosted)
  if isInvulnerable then
    return "shield"
  end
  if isProtected then
    return "protected"
  end
  if isStunned then
    return "stun"
  end
  if isSlowed then
    return "slow"
  end
  if isSpeedBoosted then
    return "speed_boost"
  end
  if isRedName then
    return "red_name"
  end
  if isLeader then
    return "leader"
  end
  return "none"
end

function Protocol.compose_fresnel_mode(baseMode, isHitFlashActive)
  if isHitFlashActive == true then
    return "hit_flash"
  end
  return baseMode or "none"
end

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
  return BLADE_VISUAL_BY_LEVEL[1]
end

function Protocol.for_each_render_blade(attrs, now, px, py, pz, onSlot)
  if not attrs or attrs[ATTR_STATE] ~= STATE_ALIVE then
    return 0
  end

  local count = attrs[ATTR_COUNT] or 0
  if count <= 0 then
    return 0
  end

  local mask = attrs[ATTR_MASK] or 0
  if mask <= 0 then
    return 0
  end

  local anchorTime = attrs[ATTR_ANCHOR_TIME] or now
  local anchorTheta = attrs[ATTR_ANCHOR_THETA] or 0.0
  local omega = attrs[ATTR_OMEGA] or 0.0
  local baseTheta = (anchorTheta + omega * (now - anchorTime)) % TWO_PI

  local length = attrs[ATTR_LENGTH] or BASE_BLADE_LENGTH
  local level = attrs[ATTR_LEVEL] or BASE_LEVEL
  local visual = Protocol.blade_visual_readonly(level)

  local stepCos = STEP_COS[count]
  local stepSin = STEP_SIN[count]
  local stepAng = STEP_ANGLE[count]
  if not stepCos then
    stepAng = TWO_PI / count
    stepCos = cos(stepAng)
    stepSin = sin(stepAng)
  end

  local dirX = cos(baseTheta)
  local dirZ = sin(baseTheta)
  local y = py or 0.0
  local midY = y + BLADE_HEIGHT_OFFSET
  local rIn = attrs[ATTR_BODY_RADIUS] or BODY_RADIUS
  local rMid = rIn + length * 0.5
  local rOut = rIn + length
  local theta = baseTheta
  local rendered = 0

  for slot = 0, count - 1 do
    local bitVal = POW2[slot] or (2 ^ slot)
    if floor(mask / bitVal) % 2 == 1 then
      rendered = rendered + 1
      onSlot(
        slot,
        px + dirX * rIn, y, pz + dirZ * rIn,
        px + dirX * rMid, midY, pz + dirZ * rMid,
        px + dirX * rOut, pz + dirZ * rOut,
        dirX, dirZ, theta, length, level, visual
      )
    end
    if slot < count - 1 then
      local nx = dirX * stepCos - dirZ * stepSin
      local nz = dirX * stepSin + dirZ * stepCos
      dirX, dirZ = nx, nz
      theta = (theta + stepAng) % TWO_PI
    end
  end

  return rendered
end

function Protocol.build_render_blades(attrs, now, px, py, pz)
  local blades = {}
  if not attrs or attrs[ATTR_STATE] ~= STATE_ALIVE then
    return blades
  end

  local count = attrs[ATTR_COUNT] or 0
  if count <= 0 then
    return blades
  end

  local mask = attrs[ATTR_MASK] or 0
  if mask <= 0 then
    return blades
  end

  local length = attrs[ATTR_LENGTH] or BASE_BLADE_LENGTH
  local anchorTime = attrs[ATTR_ANCHOR_TIME] or now
  local anchorTheta = attrs[ATTR_ANCHOR_THETA] or 0.0
  local omega = attrs[ATTR_OMEGA] or 0.0
  local baseTheta = (anchorTheta + omega * (now - anchorTime)) % TWO_PI
  local level = attrs[ATTR_LEVEL] or BASE_LEVEL
  local visual = Protocol.blade_visual_spec(level)

  local stepCos = STEP_COS[count]
  local stepSin = STEP_SIN[count]
  local stepAng = STEP_ANGLE[count]
  if not stepCos then
    stepAng = TWO_PI / count
    stepCos = cos(stepAng)
    stepSin = sin(stepAng)
  end

  local dirX = cos(baseTheta)
  local dirZ = sin(baseTheta)
  local y = py or 0.0
  local midY = y + BLADE_HEIGHT_OFFSET
  local rIn = attrs[ATTR_BODY_RADIUS] or BODY_RADIUS
  local rMid = rIn + length * 0.5
  local rOut = rIn + length
  local theta = baseTheta

  for slot = 0, count - 1 do
    local bitVal = POW2[slot] or (2 ^ slot)
    if floor(mask / bitVal) % 2 == 1 then
      blades[#blades + 1] = {
        inX = px + dirX * rIn,
        inY = y,
        inZ = pz + dirZ * rIn,
        outX = px + dirX * rOut,
        outY = y,
        outZ = pz + dirZ * rOut,
        midX = px + dirX * rMid,
        midY = midY,
        midZ = pz + dirZ * rMid,
        dirX = dirX,
        dirZ = dirZ,
        theta = theta,
        length = length,
        slot = slot,
        level = level,
        tier = visual.tier,
        color = visual.color,
        thicknessScale = visual.thicknessScale,
        glowIntensity = visual.glowIntensity,
      }
    end
    if slot < count - 1 then
      local nx = dirX * stepCos - dirZ * stepSin
      local nz = dirX * stepSin + dirZ * stepCos
      dirX, dirZ = nx, nz
      theta = (theta + stepAng) % TWO_PI
    end
  end

  return blades
end

function Protocol.blade_visual_spec(level)
  local lv = level or Config.BASE_LEVEL
  for _, spec in ipairs(Config.BLADE_TIERS) do
    if lv >= spec.minLevel then
      return {
        tier = spec.tier,
        color = { r = spec.r, g = spec.g, b = spec.b },
        thicknessScale = spec.thicknessScale,
        glowIntensity = spec.glowIntensity,
      }
    end
  end
  local fallback = Config.BLADE_TIERS[#Config.BLADE_TIERS]
  return {
    tier = fallback.tier,
    color = { r = fallback.r, g = fallback.g, b = fallback.b },
    thicknessScale = fallback.thicknessScale,
    glowIntensity = fallback.glowIntensity,
  }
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
      currency = entry.currency,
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
  local s = playerState.stats
  local perm = playerState.permStats or {}
  local run = playerState.runStats or {}
  local aliveBlades = 0
  for i = 1, s.bladeCount do
    local dur = playerState.blades and playerState.blades[i]
    if dur and dur > 0 then
      aliveBlades = aliveBlades + 1
    end
  end

  local invulnerableRemain = math.max(0.0, (playerState.invulnerableEnd or 0.0) - tNow)
  local protectedRemain = math.max(0.0, (playerState.protectedEnd or 0.0) - tNow)
  local stunRemain = math.max(0.0, (playerState.stunEnd or 0.0) - tNow)
  local slowRemain = math.max(0.0, (playerState.slowEnd or 0.0) - tNow)
  local speedBoostRemain = math.max(0.0, (playerState.speedBoostEnd or 0.0) - tNow)
  local state = playerState.state or Config.PLAYER_STATE.ALIVE
  local heldItem = playerState.heldItem or ""

  return {
    kind = "hud_stats",
    state = state,
    bladeLevel = s.bladeLevel,
    bladeMaxDur = s.bladeMaxDur,
    bladeCount = s.bladeCount,
    aliveBladeCount = aliveBlades,
    bladeSpeedDeg = s.bladeSpeedDeg,
    bladeLength = s.bladeLength,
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
      bladeLength = s.bladeLength >= Config.MAX_BLADE_LENGTH,
      walkSpeed = ((perm.move or 0) + (run.move or 0)) >= Config.MAX_MOVE_STEPS,
      maxHealth = ((perm.hp or 0) + (run.hp or 0)) >= Config.MAX_HP_STEPS,
    },
  }
end

function Protocol.normalize_pre_death_stats(rawStats, permStats, runStats, extra)
  local src = type(rawStats) == "table" and rawStats or {}
  local perm = type(permStats) == "table" and permStats or {}
  local run = type(runStats) == "table" and runStats or {}
  local opts = type(extra) == "table" and extra or {}
  local isSlowed = (src.isSlowed == true) or ((tonumber(src.slowRemain) or 0) > 0) or (opts.isSlowed == true)
  local isSpeedBoosted = (src.isSpeedBoosted == true)
    or ((tonumber(src.speedBoostRemain) or 0) > 0)
    or (opts.isSpeedBoosted == true)
  local hasTempSpeedMod = isSlowed or isSpeedBoosted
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
    moveSteps = Stats.clamp((perm.move or 0) + (run.move or 0), 0, Config.MAX_MOVE_STEPS)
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
    isRedName = snap.isRedName or playerState.isRedName,
    isSlowed = snap.isSlowed == true,
    isSpeedBoosted = snap.isSpeedBoosted == true,
  })
end

function Protocol.build_respawn_payload(playerState, now, extra)
  local tNow = now or 0.0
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
  local displaySeconds = (remain > 1e-9) and math.ceil(remain - 1e-9) or 0
  local perm = Stats.copy_stats(playerState.permStats, Config.MAX_PERM_STEPS)
  local charms = Stats.clamp(playerState.permRespawnCharmCount or 0, 0, Config.MAX_RESPAWN_CHARMS)
  local preDeathStats = isDead and build_pre_death_stats(playerState) or nil

  return {
    kind = "respawn_state",
    serverTime = tNow,
    visible = visible == true,
    state = state,
    respawnRemain = remain,
    respawnTotal = playerState.respawnTotal or 0.0,
    displaySeconds = displaySeconds,
    respawnCount = playerState.respawnCount or 0,
    permRespawnCharmCount = charms,
    permStats = perm,
    preDeathStats = preDeathStats,
    permCaps = Protocol.build_perm_caps(perm, charms),
    shopItems = Protocol.build_shop_items(perm, charms, isDead),
    isPaused = isPaused,
    pauseRemain = pauseRemain,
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

function Protocol.build_respawn_hud_memo(hs)
  if type(hs) ~= "table" then
    return ""
  end
  local hasRun = type(hs.runStats) == "table"
  local run = hasRun and hs.runStats or false
  local hasPerm = type(hs.permStats) == "table"
  local perm = hasPerm and hs.permStats or false
  local hasTempSpeedMod = (hs.isSlowed == true)
    or ((tonumber(hs.slowRemain) or 0) > 0)
    or (hs.isSpeedBoosted == true)
    or ((tonumber(hs.speedBoostRemain) or 0) > 0)
  local heldToken = (hs.heldItem == nil) and "<nil>" or tostring(hs.heldItem)
  local charmToken = (hs.permRespawnCharmCount == nil) and "<nil>" or tostring(hs.permRespawnCharmCount)
  return string.format(
    "%s|%s|%d:%s,%s,%s,%s,%s,%s|%d:%s,%s,%s,%s,%s,%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%d",
    tostring(hs.killCount or 0),
    heldToken,
    hasRun and 1 or 0,
    tostring(run and run.lv or 0), tostring(run and run.cnt or 0), tostring(run and run.spd or 0),
    tostring(run and run.len or 0), tostring(run and run.move or 0), tostring(run and run.hp or 0),
    hasPerm and 1 or 0,
    tostring(perm and perm.lv or 0), tostring(perm and perm.cnt or 0), tostring(perm and perm.spd or 0),
    tostring(perm and perm.len or 0), tostring(perm and perm.move or 0), tostring(perm and perm.hp or 0),
    charmToken,
    tostring(hs.deathId or ""),
    tostring(hs.bladeLevel or ""),
    tostring(hs.bladeMaxDur or ""),
    tostring(hs.bladeCount or ""),
    tostring(hs.bladeSpeedDeg or ""),
    tostring(hs.bladeLength or ""),
    tostring(hs.walkSpeed or ""),
    tostring(hs.moveSteps or ""),
    tostring(hs.maxHealth or ""),
    tostring(hs.hpSteps or ""),
    hasTempSpeedMod and 1 or 0
  )
end

return Protocol
