-- 同步属性打包与客户端渲染刀段计算（双端共用）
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
local POW2 = { [0] = 1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024 }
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

-- 预缓存每个刀具等级对应的只读视觉分级规格与各刀数的槽位步进三角函数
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
    BLADE_VISUAL_BY_LEVEL[lv] = {
      tier = chosen.tier,
      color = { r = chosen.r, g = chosen.g, b = chosen.b },
      thicknessScale = chosen.thicknessScale,
      glowIntensity = chosen.glowIntensity,
    }
  end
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

---从服务端玩家状态生成 EggyUnit 同步属性表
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
    [ATTRS.SHIELD_END] = playerState.shieldEnd or 0.0,
    [ATTRS.STUN_END] = playerState.stunEnd or 0.0,
    [ATTRS.SLOW_END] = playerState.slowEnd or 0.0,
    [ATTRS.HELD_ITEM] = playerState.heldItem or "",
    [ATTRS.IS_LEADER] = playerState.isLeader == true,
    [ATTRS.STATE] = playerState.state or Config.PLAYER_STATE.ALIVE,
    [ATTRS.REFORGE_END] = playerState.reforgeEnd or 0.0,
  }
end

local function is_attr_time_active(attrs, key, now)
  if not attrs then
    return false
  end
  local endTime = attrs[key] or 0.0
  return endTime > now
end

---判断在时刻 now 玩家是否处于无敌保护罩状态
function Protocol.is_shield_active(attrs, now)
  return is_attr_time_active(attrs, ATTRS.SHIELD_END, now)
end

---判断在时刻 now 玩家是否处于眩晕控制中
function Protocol.is_stun_active(attrs, now)
  return is_attr_time_active(attrs, ATTRS.STUN_END, now)
end

---判断在时刻 now 玩家是否处于冰雪减速中
function Protocol.is_slow_active(attrs, now)
  return is_attr_time_active(attrs, ATTRS.SLOW_END, now)
end

local FRESNEL_MODE_MAP = {
  shield = Config.FRESNEL_SHIELD,
  leader = Config.FRESNEL_LEADER,
  stun = Config.FRESNEL_STUN,
  slow = Config.FRESNEL_SLOW,
  hit_flash = Config.FRESNEL_HIT_FLASH,
}

local SLOW_FRESNEL_MIN_SCALE = 0.72
local SLOW_FRESNEL_MIN_INTENSITY = 40

---按统一优先级裁决角色菲涅尔光效模式（无敌罩 > 眩晕 > 减速 > 榜首 > none，确保受控态不被榜首红光吞没）
function Protocol.resolve_fresnel_mode(isLeader, isShielded, isStunned, isSlowed)
  if isShielded then
    return "shield"
  end
  if isStunned then
    return "stun"
  end
  if isSlowed then
    return "slow"
  end
  if isLeader then
    return "leader"
  end
  return "none"
end

---叠加常驻菲涅尔模式与瞬态受击白闪（白闪激活时覆盖常驻态）
function Protocol.compose_fresnel_mode(baseMode, isHitFlashActive)
  if isHitFlashActive == true then
    return "hit_flash"
  end
  return baseMode or "none"
end

---根据菲涅尔模式获取统一的颜色与强度配置
function Protocol.fresnel_spec(mode)
  local cfg = FRESNEL_MODE_MAP[mode] or Config.FRESNEL_NONE
  local resolvedMode = FRESNEL_MODE_MAP[mode] and mode or "none"
  local scale = cfg.scale
  local intensity = cfg.intensity
  if resolvedMode == "slow" then
    -- 抬升减速态冰蓝菲涅尔缩放与强度，避免低强度在亮场景中被吞没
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

---获取刀具等级对应的预缓存只读视觉分级规格（零分配，调用方不得修改返回表）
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

---零分配遍历单个玩家的全部存活刀段：每玩家仅算 1 次基准 cos/sin，按槽位步进旋转递推
---返回渲染的刀数（0 表示死亡、无刀或 mask==0）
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
  local rIn = BODY_RADIUS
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

---根据同步属性与客户端当前时间，计算所有应渲染刀段的几何变换（60fps 渲染调用）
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
  local rIn = BODY_RADIUS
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

---根据刀具等级计算视觉分级规格（Lv1~2/Lv3~4/Lv5~7/Lv8~10）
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

---根据冰封类型、剩余血量与前置预览道具计算普通/稀有分层视觉规格（D4：冰壳按道具类型着色 + 内置预览信息）
function Protocol.ice_visual_spec(kind, hp, maxHp, rewardKind, rewardId)
  local key = (kind == Config.ICE_KIND.RARE) and Config.ICE_KIND.RARE or Config.ICE_KIND.NORMAL
  local cfg = Config.ICE_VISUALS[key]
  local maxVal = (maxHp and maxHp > 0) and maxHp or 1
  local ratio = math.max(0.0, math.min(1.0, (hp or maxVal) / maxVal))
  local r, g, b = cfg.color.r, cfg.color.g, cfg.color.b
  local ar, ag, ab = cfg.accentColor.r, cfg.accentColor.g, cfg.accentColor.b
  local preview = rewardId and Config.LOOT_DROP_VISUALS and Config.LOOT_DROP_VISUALS[rewardId] or nil
  if preview and preview.color then
    -- 冰壳按道具主色柔和着色，同时保留冰晶质感；accentColor 直接取道具色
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

---获取统一世界掉落物（LootDrop）的客户端渲染视觉规格（含防瞬吸弹跳、最后 5s 闪烁与道具颜色区分）
function Protocol.loot_drop_visual_spec(rewardKind, rewardId, now, drop)
  local cfg = (rewardId and Config.LOOT_DROP_VISUALS and Config.LOOT_DROP_VISUALS[rewardId])
    or Config.SOUL_ORB_VISUAL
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

  local c = cfg.color or Config.SOUL_ORB_VISUAL.color
  local ac = cfg.accentColor or Config.SOUL_ORB_VISUAL.accentColor
  return {
    rewardKind = rewardKind or "upgrade",
    rewardId = rewardId or "blade_level",
    label = cfg.label or "",
    meshId = cfg.meshId,
    skinId = cfg.skinId,
    offsetY = (cfg.offsetY or 0.0) + bounceOffsetY,
    bounceOffsetY = bounceOffsetY,
    renderX = renderX,
    renderZ = renderZ,
    scale = (cfg.scale or 0.78) * scaleMul,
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

---获取灵魂强化球的客户端渲染视觉规格
function Protocol.soul_orb_visual_spec()
  local cfg = Config.SOUL_ORB_VISUAL
  return {
    meshId = cfg.meshId,
    skinId = cfg.skinId,
    offsetY = cfg.offsetY or 0.0,
    scale = cfg.scale,
    color = { r = cfg.color.r, g = cfg.color.g, b = cfg.color.b },
    accentColor = { r = cfg.accentColor.r, g = cfg.accentColor.g, b = cfg.accentColor.b },
    glow = cfg.glow,
    glowIntensity = cfg.glowIntensity,
    alpha = cfg.alpha,
  }
end

---构建永久属性与减复活道具满档状态表（R-004, R-050）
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

---构建死亡等待商城条目的可点击与置灰状态（R-004, R-050 ~ R-052）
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

---构建发送给客户端战斗 HUD 的属性载荷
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

  local shieldRemain = math.max(0.0, (playerState.shieldEnd or 0.0) - tNow)
  local stunRemain = math.max(0.0, (playerState.stunEnd or 0.0) - tNow)
  local slowRemain = math.max(0.0, (playerState.slowEnd or 0.0) - tNow)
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
    shieldRemain = shieldRemain,
    stunRemain = stunRemain,
    slowRemain = slowRemain,
    reforgeRemain = math.max(0.0, (playerState.reforgeEnd or 0.0) - tNow),
    isShielded = shieldRemain > 0.0,
    isStunned = stunRemain > 0.0,
    isSlowed = slowRemain > 0.0,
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

---构建发送给客户端复活倒计时与操作界面的同步载荷（R-030, R-050）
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
    permCaps = Protocol.build_perm_caps(perm, charms),
    shopItems = Protocol.build_shop_items(perm, charms, isDead),
    isPaused = isPaused,
    pauseRemain = pauseRemain,
    canAutoRespawn = isDead,
    lastMode = opts.lastMode,
  }
end

---构建榜首身份与全图位置同步载荷（R-029b，供 60m AOI 外玩家边缘方向箭使用）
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

---计算其余玩家屏幕边缘指向当前榜首的方向指示箭纯数学参数（双方距离 < 25.0m 时淡出；R-029b）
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
  local screenAngleDeg = math.deg(atan2(svy, svx))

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
    leaderUserId = leaderInfo.userId,
  }
end

-- ============================================================================
-- 跨端排行榜与 Blade100_FX 统一协议构造与校验 Seam
-- ============================================================================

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
  LOOT_DROP_PICKUP = "loot_drop_pickup",
  BLADE_BREAK = "blade_break",
  BLADE_CLASH = "blade_clash",
  PLAYER_HIT = "player_hit",
  PERM_ITEM_PURCHASED = "perm_item_purchased",
  KEEP_RESPAWN_RESTORED = "keep_respawn_restored",
  SOUL_ORB_PICKUP = "soul_orb_pickup",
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
  [Config.UPGRADE_TYPE.SHIELD] = "shield",
  [Config.UPGRADE_TYPE.HEAL_ALL] = "heal_all",
}
Protocol.UPGRADE_ID_BY_TYPE = UPGRADE_ID_BY_TYPE

---校验单条 Blade100_FX 事件载荷是否合法
function Protocol.validate_fx_event(ev)
  if type(ev) ~= "table" then
    return false, "invalid_fx_event"
  end
  if type(ev.type) ~= "string" or not VALID_FX_EVENT_TYPES[ev.type] then
    return false, "unknown_fx_event_type"
  end
  return true, nil
end

---构造规范的 Blade100_FX 单条事件载荷（禁止裸表散落发送）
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
  if eventType == Protocol.FX_EVENT_TYPE.LEADER_BOUNTY then
    if ev.rewardKind == nil then
      ev.rewardKind = "upgrade"
    end
    if ev.rewardId == nil and ev.dropType ~= nil then
      ev.rewardId = UPGRADE_ID_BY_TYPE[ev.dropType] or "blade_level"
    end
  elseif eventType == Protocol.FX_EVENT_TYPE.SOUL_ORB_PICKUP then
    if ev.rewardKind == nil then
      ev.rewardKind = "upgrade"
    end
    if ev.rewardId == nil and ev.dropType ~= nil then
      ev.rewardId = UPGRADE_ID_BY_TYPE[ev.dropType] or "blade_level"
    end
  end
  return ev
end

---校验并打包 FX 事件数组（供服务端 host.broadcast_fx 发出前统一过检）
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

---构造规范的 Blade100_FX 跨端消息信封
function Protocol.build_fx_envelope(events)
  return {
    events = Protocol.pack_fx_batch(events),
  }
end

---解析并校验客户端收到的 Blade100_FX 跨端信封（仅接受规范 { events = { ... } }，不猜测裸数组）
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

---构造规范的 room_leaderboards 跨端载荷（唯一结构：boards.{kill,respawn}.{room,global} + boards.{contribution,coin}）
function Protocol.build_room_leaderboards_payload(opts)
  local o = opts or {}
  local roomKill = type(o.killBoard) == "table" and o.killBoard or {}
  local roomRespawn = type(o.respawnBoard) == "table" and o.respawnBoard or {}
  local globalKill = type(o.globalKillBoard) == "table" and o.globalKillBoard or {}
  local globalRespawn = type(o.globalRespawnBoard) == "table" and o.globalRespawnBoard or {}
  local platform = type(o.platformBoards) == "table" and o.platformBoards or Config.PLATFORM_BOARDS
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
      contribution = platform.contribution or Config.PLATFORM_BOARDS.contribution,
      coin = platform.coin or Config.PLATFORM_BOARDS.coin,
    },
  }
end

---校验客户端收到的 room_leaderboards 跨端载荷（消费唯一规范结构，不做字段重塑或形态猜谜）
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
