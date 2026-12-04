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

  for slot = 0, count - 1 do
    if Geometry.is_slot_alive(mask, slot) then
      local theta = Geometry.slot_angle(baseTheta, slot, count)
      local seg = Geometry.blade_segment(px, py, pz, theta, Config.BODY_RADIUS, length)
      seg.slot = slot
      seg.level = attrs[ATTRS.LEVEL] or Config.BASE_LEVEL
      blades[#blades + 1] = seg
    end
  end

  return blades
end

return Protocol
