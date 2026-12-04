-- 客户端战斗 HUD 与飘字提示控制器
local HudController = {}
HudController.__index = HudController

local UPGRADE_LABELS = {
  blade_level = "刀具等级+1",
  blade_count = "刀子数量+1",
  blade_speed = "刀子转速+30°/s",
  blade_length = "刀子长度+1m",
  walk_speed = "移动速度+15%",
  max_health = "生命上限+30%",
  shield = "无敌保护罩+10s",
  heal_all = "恢复所有生命",
}

local HELD_ITEM_LABELS = {
  Snowball = "冰雪球",
  Flashbang = "震撼弹",
  Teleport = "传送符",
  Potion = "恢复药",
}

function HudController.new(uiHost)
  local self = setmetatable({}, HudController)
  self.host = uiHost or {}
  self.hudStats = nil
  return self
end

local function format_ice_break_tip(ev)
  if ev.overflow then
    return string.format("属性满配溢出补偿：全刀修复 + 回复 %d 生命", ev.healAmount or 0)
  end
  if ev.dropKind == "held" then
    local label = HELD_ITEM_LABELS[ev.dropId] or tostring(ev.dropId)
    return "获得持有道具：" .. label
  end
  if ev.dropKind == "upgrade" then
    local label = UPGRADE_LABELS[ev.dropId] or tostring(ev.dropId)
    return "破冰升级：" .. label
  end
  return nil
end

local function is_for_local(targetId, localId)
  return not localId or targetId == localId
end

local function format_soul_orb_tip(ev)
  if ev.overflow then
    return string.format("灵魂球溢出补偿：全刀修复 + 回复 %d 生命", ev.healAmount or 0)
  end
  local label = UPGRADE_LABELS[ev.dropId] or tostring(ev.dropId)
  return "拾取灵魂强化球：" .. label
end

local FX_TIP_FORMATTERS = {
  ice_break = function(ev, localId)
    if is_for_local(ev.killerId, localId) then
      return format_ice_break_tip(ev), 1.5
    end
  end,
  blade_break = function(ev, localId)
    if is_for_local(ev.ownerId, localId) then
      if ev.remainingBlades == 0 then
        return "刀阵全部碎裂，3秒后保底重铸", 1.5
      end
      return string.format("刀子碎裂，剩余 %d 把", ev.remainingBlades or 0), 1.0
    end
  end,
  blade_reforge = function(ev, localId)
    if is_for_local(ev.userId, localId) then
      return "保底重铸完成：获得 1 把满耐久刀", 1.5
    end
  end,
  player_hit = function(ev, localId)
    if localId and ev.victimId == localId then
      return string.format("受到攻击 -%d 生命", ev.damage or 0), 1.0
    end
  end,
  player_kill = function(ev, localId)
    if localId and ev.killerId == localId then
      return (ev.isDoubleKill and "同帧双杀！击杀对手" or "击杀对手！"), 1.5
    elseif localId and ev.victimId == localId then
      return (ev.isDoubleKill and "同帧双杀！已被击败" or "已被击败！"), 2.0
    end
  end,
  soul_orb_pickup = function(ev, localId)
    if is_for_local(ev.userId, localId) then
      return format_soul_orb_tip(ev), 1.5
    end
  end,
}

function HudController:on_state_message(payload)
  if type(payload) ~= "table" then
    return
  end
  if payload.kind == "hud_stats" then
    self.hudStats = payload
    if self.host.update_hud then
      self.host.update_hud(payload)
    end
  end
end

function HudController:on_fx_message(payload)
  if type(payload) ~= "table" then
    return
  end
  local events = payload.events or payload
  if type(events) ~= "table" then
    return
  end

  local localId = self.host.localUserId
  for _, ev in ipairs(events) do
    if self.host.on_combat_fx then
      self.host.on_combat_fx(ev)
    end
    local formatter = FX_TIP_FORMATTERS[ev.type]
    if formatter and self.host.show_tips then
      local msg, dur = formatter(ev, localId)
      if msg then
        self.host.show_tips(msg, dur)
      end
    end
  end
end

function HudController:get_hud_state()
  return self.hudStats
end

return HudController
