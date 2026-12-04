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
    if ev.type == "ice_break" and (not localId or ev.killerId == localId) then
      local msg = format_ice_break_tip(ev)
      if msg and self.host.show_tips then
        self.host.show_tips(msg, 1.5)
      end
    end
  end
end

function HudController:get_hud_state()
  return self.hudStats
end

return HudController
