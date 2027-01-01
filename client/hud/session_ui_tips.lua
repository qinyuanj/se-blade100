local Config = require("common.kernel.api").Config
local UiStyle = require("client.ui_kit.api").UiStyle
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives

local str_format = string.format
local ids_match = EuiPrimitives.ids_match
local to_int = EuiPrimitives.to_int

local SessionUiTips = {}

local DURATION_BANNER = 3.5
local DURATION_NORMAL = 3.2

SessionUiTips.DURATION_BANNER = DURATION_BANNER
SessionUiTips.DURATION_NORMAL = DURATION_NORMAL

local HIGH_PRIO_FX_TYPES = {
  blade_reforge         = true,
  leader_bounty         = true,
  player_kill           = true,
  red_name_enter        = true,
  red_name_shutdown     = true,
  keep_respawn_restored = true,
}

local BANNER_PRIORITY_BY_TYPE = {
  red_name_enter    = 100,
  red_name_shutdown = 110,
}

local DEFAULT_HIGH_PRIO_BANNER_PRIORITY = 10

local DISABLED_ACTION_TIPS = {
  dead     = { msg = "阵亡状态无法使用道具", duration = DURATION_NORMAL },
  stunned  = { msg = "眩晕中无法释放道具", duration = DURATION_NORMAL },
  capped   = { msg = "已达购买上限，无法重复购买", duration = DURATION_NORMAL },
  disabled = { msg = "当前状态不可购买", duration = DURATION_NORMAL },
  blade_expand_active    = { msg = "刀阵扩张生效中", duration = DURATION_NORMAL },
  blade_expand_cooldown  = { msg = "刀阵扩张冷却中", duration = DURATION_NORMAL },
  blade_expand_dead      = { msg = "阵亡状态无法发动刀阵扩张", duration = DURATION_NORMAL },
  blade_expand_stunned   = { msg = "眩晕中无法发动刀阵扩张", duration = DURATION_NORMAL },
  blade_expand_protected = { msg = "保护中无法发动刀阵扩张", duration = DURATION_NORMAL },
  blade_expand_shattered = { msg = "全碎状态无法发动刀阵扩张", duration = DURATION_NORMAL },
  blade_expand_locked    = { msg = "另一刀阵效果生效中，暂不可发动", duration = DURATION_NORMAL },
  blade_defense_active    = { msg = "收刀防御生效中", duration = DURATION_NORMAL },
  blade_defense_cooldown  = { msg = "收刀防御冷却中", duration = DURATION_NORMAL },
  blade_defense_dead      = { msg = "阵亡状态无法发动收刀防御", duration = DURATION_NORMAL },
  blade_defense_stunned   = { msg = "眩晕中无法发动收刀防御", duration = DURATION_NORMAL },
  blade_defense_protected = { msg = "保护中无法发动收刀防御", duration = DURATION_NORMAL },
  blade_defense_shattered = { msg = "全碎状态无法发动收刀防御", duration = DURATION_NORMAL },
  blade_defense_locked    = { msg = "另一刀阵效果生效中，暂不可收刀防御", duration = DURATION_NORMAL },
}

local function resolve_banner_priority(evType, isHighPrio)
  if not isHighPrio then
    return 0
  end
  return BANNER_PRIORITY_BY_TYPE[evType] or DEFAULT_HIGH_PRIO_BANNER_PRIORITY
end

function SessionUiTips.resolve_reward_label(ev, kindOverride)
  if type(ev) ~= "table" then
    return "道具"
  end
  local kind = kindOverride or ev.rewardKind
  local rewardId = ev.rewardId
  local typeId = ev.dropType ~= nil and UiStyle.UPGRADE_ID_BY_TYPE[ev.dropType] or nil

  if kind == "held" then
    local label = rewardId ~= nil and UiStyle.HELD_ITEM_LABELS[rewardId] or nil
    if label then
      return label
    end
    if type(rewardId) == "string" and rewardId ~= "" then
      return rewardId
    end
    return "道具"
  end

  if kind == "upgrade" then
    local label = (rewardId ~= nil and UiStyle.UPGRADE_LABELS[rewardId])
      or (typeId ~= nil and UiStyle.UPGRADE_LABELS[typeId])
    if label then
      return label
    end
    if type(rewardId) == "string" and rewardId ~= "" then
      return rewardId
    end
    return "强化"
  end

  return (rewardId ~= nil and (UiStyle.HELD_ITEM_LABELS[rewardId] or UiStyle.UPGRADE_LABELS[rewardId]))
    or (typeId ~= nil and UiStyle.UPGRADE_LABELS[typeId])
    or "道具"
end

function SessionUiTips.format_loot_pickup_tip(ev)
  if type(ev) ~= "table" then
    return nil
  end
  if ev.overflow then
    return str_format("属性已满：修复 1 把刀 + 回复 %d 生命", to_int(ev.healAmount, 0))
  end
  local kind = ev.rewardKind
  if kind == "held" then
    local label = SessionUiTips.resolve_reward_label(ev, "held")
    if ev.replacedHeldItem and ev.replacedHeldItem ~= "" then
      local prevLabel = UiStyle.HELD_ITEM_LABELS[ev.replacedHeldItem] or tostring(ev.replacedHeldItem)
      return "拾取道具：" .. label .. "（替换" .. prevLabel .. "）"
    end
    return "拾取道具：" .. label
  end
  if kind == "upgrade" then
    local label = SessionUiTips.resolve_reward_label(ev, "upgrade")
    return "拾取强化：" .. label
  end
  return nil
end

function SessionUiTips.format_disabled_action_tip(reason)
  local entry = DISABLED_ACTION_TIPS[reason]
  if not entry then
    return nil, nil
  end
  return entry.msg, entry.duration
end

local FX_FORMATTERS = {
  blade_reforge = function(ev, localId)
    if ids_match(ev.userId, localId) then
      return ev.msg or "重铸完成：获得 1 把满耐久刀", DURATION_BANNER, true, "重铸"
    end
  end,
  leader_bounty = function(ev, localId)
    if ids_match(ev.killerId, localId) then
      if ev.msg then
        return ev.msg, DURATION_BANNER, true, "悬赏"
      end
      if ev.overflow then
        return "击杀榜首悬赏！已满血满刀（属性已满回复）", DURATION_BANNER, true, "悬赏"
      end
      local label = SessionUiTips.resolve_reward_label(ev, "upgrade")
      return "击杀榜首悬赏！满血满刀 + " .. label, DURATION_BANNER, true, "悬赏"
    end
  end,
  player_kill = function(ev, localId, sourceSuppressed)
    if ids_match(ev.killerId, localId) and not sourceSuppressed then
      if ev.isMutualKill then
        return ev.msg or "同归于尽！击杀对手", DURATION_BANNER, true, "击杀"
      end
      return nil
    elseif ids_match(ev.victimId, localId) then
      return ev.msg or (ev.isMutualKill and "同归于尽！已阵亡" or "已阵亡！"), DURATION_BANNER, true, "阵亡"
    end
  end,
  red_name_enter = function(ev)
    local nickname = ev.nickname or ev.killerName or tostring(ev.userId or "")
    return ev.msg or str_format("红名降临：%s 达成5连杀！", nickname), DURATION_BANNER, true, "红名"
  end,
  red_name_shutdown = function(ev)
    local killerName = ev.killerName or tostring(ev.killerId or "")
    local victimName = ev.victimName or tostring(ev.victimId or "")
    return ev.msg or str_format("%s终结了红名玩家：%s，特此嘉奖", killerName, victimName), DURATION_BANNER, true, "终结"
  end,
  keep_respawn_restored = function(ev, localId)
    if ids_match(ev.userId, localId) then
      return ev.msg or "保级复活成功：已恢复局内成长与满血满刀", DURATION_BANNER, true, "保级"
    end
  end,
  control_applied = function(ev, localId)
    if ids_match(ev.targetId, localId) then
      local isStun = ev.controlKind == "stun"
      local msg = ev.msg or UiStyle.CONTROL_TIPS[ev.controlKind]
      if msg then
        return msg, isStun and DURATION_BANNER or DURATION_NORMAL, isStun, isStun and "眩晕" or nil
      end
    end
  end,
  loot_drop_pickup = function(ev, localId)
    if ids_match(ev.userId, localId) then
      if ev.msg then
        return ev.msg, DURATION_NORMAL, false, nil
      end
      local msg = SessionUiTips.format_loot_pickup_tip(ev)
      if msg then
        return msg, DURATION_NORMAL, false, nil
      end
    end
  end,
  held_item_used = function(ev, localId)
    if ids_match(ev.casterId, localId) then
      local msg = ev.msg
      if not msg then
        if ev.itemId == Config.HELD_ITEM.SNOWBALL then
          local hitCount = type(ev.affected) == "table" and #ev.affected or 0
          if hitCount > 0 then
            msg = str_format("释放冰雪球：命中 %d 名敌人（减速 10s）", hitCount)
          else
            msg = "释放冰雪球：范围内无有效目标"
          end
        elseif ev.itemId == Config.HELD_ITEM.FLASHBANG then
          local hitCount = type(ev.affected) == "table" and #ev.affected or 0
          if hitCount > 0 then
            msg = str_format("释放震撼弹：命中 %d 名敌人（眩晕 3s）", hitCount)
          else
            msg = "释放震撼弹：范围内无有效目标"
          end
        else
          msg = UiStyle.HELD_CAST_TIPS[ev.itemId]
        end
      end
      if msg then
        return msg, DURATION_NORMAL, false, nil
      end
    end
  end,
  blade_break = function(ev, localId)
    if ids_match(ev.ownerId, localId) then
      if ev.msg then
        return ev.msg, DURATION_NORMAL, false, nil
      end
      if ev.remainingBlades == 0 then
        local sec = to_int(Config.REFORGE_DURATION, 2)
        return str_format("刀阵全部碎裂，%d秒后自动恢复1把刀（拾取强化/道具立即补1把）", sec), DURATION_NORMAL, false, nil
      end
      return str_format("碎刀，剩余 %d 把", to_int(ev.remainingBlades, 0)), DURATION_NORMAL, false, nil
    end
  end,
  player_respawn = function(ev, localId)
    if ids_match(ev.userId, localId) then
      if ev.msg then
        return ev.msg, DURATION_NORMAL, false, nil
      end
      if ev.mode == Config.RESPAWN_MODE.KEEP then
        return "保级复活：已保留局内成长并恢复满血满刀！", DURATION_NORMAL, false, nil
      elseif ev.mode == Config.RESPAWN_MODE.COIN then
        return "立即复活：已重返战场（5秒保护）！", DURATION_NORMAL, false, nil
      end
      return "免费复活：已重返战场（5秒保护）！", DURATION_NORMAL, false, nil
    end
  end,
  perm_item_purchased = function(ev, localId)
    if ids_match(ev.userId, localId) then
      if ev.msg then
        return ev.msg, DURATION_NORMAL, false, nil
      end
      if ev.category == "respawn_charm" then
        return str_format(
          "购买减时卡成功（%d/%d），倒计时缩短 5s",
          to_int(ev.newValue, 0),
          to_int(Config.MAX_RESPAWN_CHARMS, 12)
        ), DURATION_NORMAL, false, nil
      end
      return str_format(
        "购买成功：%s（%d/%d）",
        ev.label or tostring(ev.goodsId),
        to_int(ev.newValue, 0),
        to_int(Config.MAX_PERM_STEPS, 20)
      ), DURATION_NORMAL, false, nil
    end
  end,
}

function SessionUiTips.format_fx_tip(ev, localId, sourceSuppressed)
  if type(ev) ~= "table" then
    return nil, DURATION_NORMAL, false, nil, 0
  end
  local evType = ev.type
  local formatter = FX_FORMATTERS[evType]
  if formatter then
    local msg, dur, isHighPrio, tagLabel = formatter(ev, localId, sourceSuppressed)
    if msg ~= nil then
      return msg, dur, isHighPrio, tagLabel, resolve_banner_priority(evType, isHighPrio)
    end
  end
  if ev.msg then
    local isHighPrio = HIGH_PRIO_FX_TYPES[evType] == true
    return ev.msg, isHighPrio and DURATION_BANNER or DURATION_NORMAL, isHighPrio, nil, resolve_banner_priority(evType, isHighPrio)
  end
  return nil, DURATION_NORMAL, false, nil, 0
end

return SessionUiTips
