-- 同步属性打包与客户端渲染刀段计算（双端共用）
local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")

local Protocol = {}

local ATTRS = Config.ATTRS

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

---判断在时刻 now 玩家是否处于无敌保护罩状态
function Protocol.is_shield_active(attrs, now)
  if not attrs then
    return false
  end
  local shieldEnd = attrs[ATTRS.SHIELD_END] or 0.0
  return shieldEnd > now
end

---根据菲涅尔模式获取统一的颜色与强度配置
function Protocol.fresnel_spec(mode)
  local cfg = Config.FRESNEL_NONE
  if mode == "shield" then
    cfg = Config.FRESNEL_SHIELD
  elseif mode == "leader" then
    cfg = Config.FRESNEL_LEADER
  end
  return {
    mode = (mode == "shield" or mode == "leader") and mode or "none",
    scale = cfg.scale,
    color = { r = cfg.r, g = cfg.g, b = cfg.b, a = cfg.a },
    intensity = cfg.intensity,
  }
end

---根据同步属性与客户端当前时间，计算所有应渲染刀段的几何变换（60fps 渲染调用）
function Protocol.build_render_blades(attrs, now, px, py, pz)
  local blades = {}
  if not attrs or attrs[ATTRS.STATE] ~= Config.PLAYER_STATE.ALIVE then
    return blades
  end

  local count = attrs[ATTRS.COUNT] or 0
  if count <= 0 then
    return blades
  end

  local mask = attrs[ATTRS.MASK] or 0
  local length = attrs[ATTRS.LENGTH] or Config.BASE_BLADE_LENGTH
  local anchor = {
    anchorTime = attrs[ATTRS.ANCHOR_TIME] or now,
    anchorTheta = attrs[ATTRS.ANCHOR_THETA] or 0.0,
    omegaRad = attrs[ATTRS.OMEGA] or 0.0,
  }
  local baseTheta = Geometry.base_angle(anchor, now)
  local level = attrs[ATTRS.LEVEL] or Config.BASE_LEVEL
  local visual = Protocol.blade_visual_spec(level)

  for slot = 0, count - 1 do
    if Geometry.is_slot_alive(mask, slot) then
      local theta = Geometry.slot_angle(baseTheta, slot, count)
      local seg = Geometry.blade_segment(px, py, pz, theta, Config.BODY_RADIUS, length)
      seg.slot = slot
      seg.level = level
      seg.tier = visual.tier
      seg.color = visual.color
      seg.thicknessScale = visual.thicknessScale
      seg.glowIntensity = visual.glowIntensity
      blades[#blades + 1] = seg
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

---根据冰封类型与剩余血量计算普通/稀有分层视觉规格
function Protocol.ice_visual_spec(kind, hp, maxHp)
  local key = (kind == Config.ICE_KIND.RARE) and Config.ICE_KIND.RARE or Config.ICE_KIND.NORMAL
  local cfg = Config.ICE_VISUALS[key]
  local maxVal = (maxHp and maxHp > 0) and maxHp or 1
  local ratio = math.max(0.0, math.min(1.0, (hp or maxVal) / maxVal))
  return {
    kind = key,
    tier = key,
    color = { r = cfg.color.r, g = cfg.color.g, b = cfg.color.b },
    accentColor = { r = cfg.accentColor.r, g = cfg.accentColor.g, b = cfg.accentColor.b },
    scale = cfg.scale,
    glow = cfg.glow,
    glowIntensity = cfg.glowIntensity,
    alpha = cfg.minAlpha + (1.0 - cfg.minAlpha) * ratio,
  }
end

---获取灵魂强化球的客户端渲染视觉规格
function Protocol.soul_orb_visual_spec()
  local cfg = Config.SOUL_ORB_VISUAL
  return {
    scale = cfg.scale,
    color = { r = cfg.color.r, g = cfg.color.g, b = cfg.color.b },
    accentColor = { r = cfg.accentColor.r, g = cfg.accentColor.g, b = cfg.accentColor.b },
    glow = cfg.glow,
    glowIntensity = cfg.glowIntensity,
    alpha = cfg.alpha,
  }
end

---构建发送给客户端战斗 HUD 的属性载荷
function Protocol.build_hud_payload(playerState, now)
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

  return {
    kind = "hud_stats",
    bladeLevel = s.bladeLevel,
    bladeMaxDur = s.bladeMaxDur,
    bladeCount = s.bladeCount,
    aliveBladeCount = aliveBlades,
    bladeSpeedDeg = s.bladeSpeedDeg,
    bladeLength = s.bladeLength,
    walkSpeed = s.walkSpeed,
    health = playerState.health,
    maxHealth = s.maxHealth,
    shieldRemain = math.max(0.0, (playerState.shieldEnd or 0.0) - (now or 0.0)),
    reforgeRemain = math.max(0.0, (playerState.reforgeEnd or 0.0) - (now or 0.0)),
    heldItem = playerState.heldItem or "",
    killCount = playerState.killCount or 0,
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

return Protocol
