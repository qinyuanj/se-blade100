-- 客户端战斗 HUD、主动道具释放与控制状态提示控制器
local Config = require("common.blade100.config")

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

local HELD_CAST_TIPS = {
  Snowball = "释放冰雪球：30m 内敌人减速",
  Flashbang = "释放震撼弹：30m 内敌人眩晕",
  Teleport = "使用传送符：向前方瞬移",
  Potion = "使用恢复药：生命与刀阵已回满",
}

local CONTROL_TIPS = {
  stun = "受到震撼弹眩晕，无法移动跳跃或使用道具！",
  slow = "受到冰雪球减速，移动速度降低 50%！",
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
    if ev.replacedHeldItem and ev.replacedHeldItem ~= "" then
      local prevLabel = HELD_ITEM_LABELS[ev.replacedHeldItem] or tostring(ev.replacedHeldItem)
      return "获得持有道具：" .. label .. "（替换" .. prevLabel .. "）"
    end
    return "获得持有道具：" .. label
  end
  if ev.dropKind == "upgrade" then
    local label = UPGRADE_LABELS[ev.dropId] or tostring(ev.dropId)
    return "破冰升级：" .. label
  end
  return nil
end

local function format_fx_tip(ev, localId)
  if ev.type == "ice_break" and (not localId or ev.killerId == localId) then
    return format_ice_break_tip(ev), 1.5
  end
  if ev.type == "held_item_used" and (not localId or ev.casterId == localId) then
    return HELD_CAST_TIPS[ev.itemId], 1.5
  end
  if ev.type == "control_applied" and (not localId or ev.targetId == localId) then
    return CONTROL_TIPS[ev.controlKind], 1.5
  end
  return nil, nil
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
    local msg, dur = format_fx_tip(ev, localId)
    if msg and self.host.show_tips then
      self.host.show_tips(msg, dur)
    end
    if self.host.on_fx_event then
      self.host.on_fx_event(ev)
    end
  end
end

---客户端发起主动持有道具释放（本地校验死亡/眩晕拦截并经 Intent 通道上报服务端）
function HudController:request_use_held_item(dir)
  local s = self.hudStats
  if not s or not s.heldItem or s.heldItem == "" then
    return false, "no_held_item"
  end
  if s.state == Config.PLAYER_STATE.DEAD then
    if self.host.show_tips then
      self.host.show_tips("死亡状态无法使用道具", 1.2)
    end
    return false, "dead"
  end
  if s.isStunned or (s.stunRemain or 0.0) > 0.0 then
    if self.host.show_tips then
      self.host.show_tips("眩晕中无法释放道具", 1.2)
    end
    return false, "stunned"
  end

  local aimDir = dir
  if not aimDir and self.host.get_aim_direction then
    aimDir = self.host.get_aim_direction()
  end
  if self.host.send_intent then
    self.host.send_intent({
      kind = Config.INTENT_KIND.USE_HELD_ITEM,
      dir = aimDir,
    })
  end
  return true, nil
end

function HudController:get_control_status()
  local s = self.hudStats or {}
  local isStunned = s.isStunned == true or (s.stunRemain or 0.0) > 0.0
  local isSlowed = s.isSlowed == true or (s.slowRemain or 0.0) > 0.0
  local isShielded = s.isShielded == true or (s.shieldRemain or 0.0) > 0.0
  local heldItem = s.heldItem or ""
  return {
    isShielded = isShielded,
    isStunned = isStunned,
    isSlowed = isSlowed,
    heldItem = heldItem,
    canUseHeldItem = (s.state ~= Config.PLAYER_STATE.DEAD) and (heldItem ~= "") and not isStunned,
  }
end

function HudController:get_hud_state()
  return self.hudStats
end

return HudController
