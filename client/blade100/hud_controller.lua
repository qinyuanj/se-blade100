-- 客户端战斗 HUD、主动道具释放与控制状态提示控制器
local Config = require("common.blade100.config")
local Protocol = require("common.blade100.protocol")
local Stats = require("common.blade100.stats")
local UiStyle = require("client.blade100.ui_style")

local HudController = {}
HudController.__index = HudController

local UPGRADE_LABELS = UiStyle.UPGRADE_LABELS
local HELD_ITEM_LABELS = UiStyle.HELD_ITEM_LABELS
local HELD_CAST_TIPS = UiStyle.HELD_CAST_TIPS
local CONTROL_TIPS = UiStyle.CONTROL_TIPS

function HudController.new(uiHost)
  local self = setmetatable({}, HudController)
  self.host = uiHost or {}
  self.hudStats = nil
  self.respawnState = nil
  self.leaderState = nil
  self.leaderArrow = nil
  self.leaderboards = nil
  self._lastStepTime = nil
  self._lastRespawnStateRef = nil
  self._lastRespawnNotifyRemain = nil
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

local function ids_match(a, b)
  if a == nil or b == nil then
    return false
  end
  if a == b then
    return true
  end
  return type(a) ~= type(b) and tostring(a) == tostring(b)
end

local function is_for_local(targetId, localId)
  return ids_match(targetId, localId)
end

local function format_held_item_used_tip(ev)
  if ev.itemId == Config.HELD_ITEM.SNOWBALL then
    local hitCount = type(ev.affected) == "table" and #ev.affected or 0
    if hitCount > 0 then
      return string.format("释放冰雪球：命中 %d 名敌人（减速 10s）", hitCount)
    end
    return "释放冰雪球：范围内无有效目标"
  elseif ev.itemId == Config.HELD_ITEM.FLASHBANG then
    local hitCount = type(ev.affected) == "table" and #ev.affected or 0
    if hitCount > 0 then
      return string.format("释放震撼弹：命中 %d 名敌人（眩晕 3s）", hitCount)
    end
    return "释放震撼弹：范围内无有效目标"
  end
  return HELD_CAST_TIPS[ev.itemId]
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
  held_item_used = function(ev, localId)
    if is_for_local(ev.casterId, localId) then
      return format_held_item_used_tip(ev), 1.5
    end
  end,
  control_applied = function(ev, localId)
    if is_for_local(ev.targetId, localId) then
      return CONTROL_TIPS[ev.controlKind], 1.5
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
    if is_for_local(ev.victimId, localId) then
      return string.format("受到攻击 -%d 生命", ev.damage or 0), 1.0
    end
  end,
  player_kill = function(ev, localId)
    if is_for_local(ev.killerId, localId) then
      return (ev.isDoubleKill and "同帧双杀！击杀对手" or "击杀对手！"), 1.5
    elseif is_for_local(ev.victimId, localId) then
      return (ev.isDoubleKill and "同帧双杀！已被击败" or "已被击败！"), 2.0
    end
  end,
  soul_orb_pickup = function(ev, localId)
    if is_for_local(ev.userId, localId) then
      return format_soul_orb_tip(ev), 1.5
    end
  end,
  player_respawn = function(ev, localId)
    if is_for_local(ev.userId, localId) then
      if ev.mode == Config.RESPAWN_MODE.KEEP then
        return "保级复活：已保留局内属性并恢复满血满刀！", 1.8
      elseif ev.mode == Config.RESPAWN_MODE.COIN then
        return "乐园币复活：已重返战场（5秒无敌保护）！", 1.8
      end
      return "自动复活：已重返战场（5秒无敌保护）！", 1.8
    end
  end,
  leader_bounty = function(ev, localId)
    if is_for_local(ev.killerId, localId) then
      if ev.overflow then
        return "击杀榜首悬赏！已满血满刀（溢出属性补偿）", 2.0
      end
      local label = UPGRADE_LABELS[ev.dropId] or tostring(ev.dropId)
      return "击杀榜首悬赏！满血满刀 + " .. label, 2.0
    end
  end,
  perm_item_purchased = function(ev, localId)
    if is_for_local(ev.userId, localId) then
      if ev.category == "respawn_charm" then
        return string.format("购买减复活道具成功（%d/%d），倒计时缩短 5s", ev.newValue or 0, Config.MAX_RESPAWN_CHARMS), 1.5
      end
      return string.format("购买成功：%s（%d/%d）", ev.label or tostring(ev.goodsId), ev.newValue or 0, Config.MAX_PERM_STEPS), 1.5
    end
  end,
  keep_respawn_restored = function(ev, localId)
    if is_for_local(ev.userId, localId) then
      return "网络延迟保级补恢复：已从死亡快照恢复局内属性与满血满刀！", 2.0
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
    if self.respawnState and self.respawnState.visible and payload.state == Config.PLAYER_STATE.ALIVE then
      self.respawnState.visible = false
      self.respawnState.state = Config.PLAYER_STATE.ALIVE
      self.respawnState.respawnRemain = 0.0
      self.respawnState.displaySeconds = 0
      self._lastRespawnStateRef = self.respawnState
      self._lastRespawnNotifyRemain = 0.0
      if self.host.update_respawn_ui then
        self.host.update_respawn_ui(self.respawnState)
      end
    end
  elseif payload.kind == "respawn_state" then
    local remain = math.max(0.0, payload.respawnRemain or 0.0)
    local isDead = payload.state == Config.PLAYER_STATE.DEAD
    local permStats = Stats.copy_stats(payload.permStats, Config.MAX_PERM_STEPS)
    local charms = Stats.clamp(payload.permRespawnCharmCount or 0, 0, Config.MAX_RESPAWN_CHARMS)
    local shopItems = payload.shopItems or Protocol.build_shop_items(permStats, charms, isDead)

    self.respawnState = {
      kind = "respawn_state",
      serverTime = payload.serverTime,
      visible = payload.visible == true,
      state = payload.state,
      respawnRemain = remain,
      respawnTotal = payload.respawnTotal or 0.0,
      displaySeconds = payload.displaySeconds or math.ceil(remain - 1e-9),
      respawnCount = payload.respawnCount or 0,
      permRespawnCharmCount = charms,
      permStats = permStats,
      permCaps = payload.permCaps or Protocol.build_perm_caps(permStats, charms),
      shopItems = shopItems,
      isPaused = payload.isPaused == true,
      pauseRemain = payload.pauseRemain or 0.0,
      canAutoRespawn = payload.canAutoRespawn == true,
      lastMode = payload.lastMode,
    }
    self._lastStepTime = payload.serverTime
    self._lastRespawnStateRef = self.respawnState
    self._lastRespawnNotifyRemain = remain
    if self.host.update_respawn_ui then
      self.host.update_respawn_ui(self.respawnState)
    end
  elseif payload.kind == "leader_state" then
    self.leaderState = payload.leader
    if self.host.update_leader_state then
      self.host.update_leader_state(self.leaderState)
    end
  elseif payload.kind == "room_leaderboards" then
    self.leaderState = payload.leader
    local platform = payload.platformBoards or Config.PLATFORM_BOARDS
    self.leaderboards = {
      serverTime = payload.serverTime or 0.0,
      leaderUserId = payload.leaderUserId,
      leader = payload.leader,
      roomKillBoard = payload.killBoard or {},
      roomRespawnBoard = payload.respawnBoard or {},
      globalKillBoard = payload.globalKillBoard or {},
      globalRespawnBoard = payload.globalRespawnBoard or {},
      boards = {
        kill = { mode = "room_and_global", room = payload.killBoard or {}, global = payload.globalKillBoard or {} },
        respawn = { mode = "room_and_global", room = payload.respawnBoard or {}, global = payload.globalRespawnBoard or {} },
        contribution = platform.contribution or Config.PLATFORM_BOARDS.contribution,
        coin = platform.coin or Config.PLATFORM_BOARDS.coin,
      },
    }
    if self.host.update_leaderboards then
      self.host.update_leaderboards(self.leaderboards)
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

  local host = self.host
  local localId = host.localUserId
  local showTips = host.show_tips
  local onCombatFx = host.on_combat_fx
  local onFxEvent = host.on_fx_event
  for i = 1, #events do
    local ev = events[i]
    if showTips then
      local formatter = FX_TIP_FORMATTERS[ev.type]
      if formatter then
        local msg, dur = formatter(ev, localId)
        if msg then
          showTips(msg, dur)
        end
      end
    end
    if onCombatFx then
      onCombatFx(ev)
    end
    if onFxEvent then
      onFxEvent(ev)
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

function HudController:get_respawn_state()
  return self.respawnState
end

function HudController:get_leader_state()
  return self.leaderState
end

function HudController:set_leader_arrow(arrowSpec)
  self.leaderArrow = arrowSpec
  if self.host.update_leader_arrow then
    self.host.update_leader_arrow(arrowSpec)
  end
end

function HudController:get_leader_arrow()
  return self.leaderArrow
end

function HudController:get_leaderboards()
  return self.leaderboards
end

function HudController:open_leaderboard_tab(boardKey)
  local platformMeta = Config.PLATFORM_BOARDS[boardKey]
  if platformMeta then
    if self.host.open_platform_board then
      self.host.open_platform_board(boardKey, platformMeta)
    end
    return { mode = platformMeta.mode, board = boardKey, meta = platformMeta }
  end
  if not self.leaderboards then
    return nil
  end
  return self.leaderboards.boards[boardKey]
end

---获取当前死亡等待商城条目列表（含满档置灰状态）
function HudController:get_shop_items()
  if self.respawnState and self.respawnState.shopItems then
    return self.respawnState.shopItems
  end
  local s = self.hudStats or {}
  local isDead = s.state == Config.PLAYER_STATE.DEAD
  return Protocol.build_shop_items(s.permStats, s.permRespawnCharmCount, isDead)
end

---查找指定商品条目当前状态
function HudController:get_shop_item(goodsId)
  if not goodsId then
    return nil
  end
  for _, item in ipairs(self:get_shop_items()) do
    if item.goodsId == goodsId then
      return item
    end
  end
  return nil
end

---判断商城按钮是否应当置灰禁用（达到上限或当前状态不可购买）
function HudController:is_shop_item_disabled(goodsId)
  local item = self:get_shop_item(goodsId)
  if not item then
    return true
  end
  return item.disabled == true
end

---客户端发起商城购买请求（满档置灰直接拦截；付费复活先发 PauseRespawnTimer 暂停锁）
function HudController:request_buy_shop_item(goodsId)
  local item = self:get_shop_item(goodsId)
  if not item then
    return false, "unknown_goods"
  end
  if item.disabled then
    if self.host.show_tips then
      local msg = item.capped and "已达购买上限，无法重复购买" or "当前状态不可购买"
      self.host.show_tips(msg, 1.2)
    end
    return false, item.capped and "capped" or "disabled"
  end

  if item.category == "respawn" and self.host.send_intent then
    self.host.send_intent({
      kind = Config.INTENT_KIND.PAUSE_RESPAWN_TIMER,
      goodsId = goodsId,
    })
  end
  if self.host.prompt_goods then
    self.host.prompt_goods(goodsId)
  end
  return true, nil
end

---客户端快捷发起乐园币复活或金豆保级复活支付
function HudController:request_paid_respawn(modeOrGoodsId)
  local goodsId = modeOrGoodsId
  if modeOrGoodsId == Config.RESPAWN_MODE.COIN then
    goodsId = Config.GOODS_ID.COIN_RESPAWN
  elseif modeOrGoodsId == Config.RESPAWN_MODE.KEEP then
    goodsId = Config.GOODS_ID.KEEP_RESPAWN
  end
  return self:request_buy_shop_item(goodsId)
end

---客户端取消付费复活支付，通知服务端解除倒计时暂停锁
function HudController:cancel_paid_respawn()
  if self.host.send_intent then
    return self.host.send_intent({
      kind = Config.INTENT_KIND.CANCEL_RESPAWN_PAUSE,
    })
  end
  return nil
end

local function timer_bucket_tenths(v)
  if not v or v <= 1e-9 then
    return 0
  end
  return math.ceil(v * 10.0 - 1e-9)
end

local function is_external_hud_timers(host)
  if not host then
    return false
  end
  if host.externalHudTimers == true then
    return true
  end
  if type(host.has_live_hud_timers) == "function" and host.has_live_hud_timers() then
    return true
  end
  return false
end

local function advance_hud_timer(s, field, dt)
  local prev = s[field]
  if type(prev) ~= "number" or prev <= 0.0 then
    return false, false
  end
  local nextVal = prev - dt
  if nextVal < 0.0 then
    nextVal = 0.0
  end
  s[field] = nextVal
  local changed = (nextVal <= 0.0) or (timer_bucket_tenths(prev) ~= timer_bucket_tenths(nextVal))
  return true, changed
end

---在客户端渲染帧推进战斗态倒计时与本地复活倒计时显示（仅在展示刻度或阈值变化时通知 UI，服务端下发时覆盖校准）
function HudController:step(dt)
  if type(dt) ~= "number" or dt <= 0.0 or dt ~= dt or dt >= math.huge then
    return
  end

  local host = self.host
  local s = self.hudStats
  if s and s.state == Config.PLAYER_STATE.ALIVE and not is_external_hud_timers(host) then
    local timerChanged = false
    local active, changed = advance_hud_timer(s, "shieldRemain", dt)
    if active then
      s.isShielded = s.shieldRemain > 0.0
      if changed then
        timerChanged = true
      end
    end
    active, changed = advance_hud_timer(s, "stunRemain", dt)
    if active then
      s.isStunned = s.stunRemain > 0.0
      local heldItem = s.heldItem or ""
      s.canUseHeldItem = (heldItem ~= "") and not s.isStunned
      if changed then
        timerChanged = true
      end
    end
    active, changed = advance_hud_timer(s, "slowRemain", dt)
    if active then
      s.isSlowed = s.slowRemain > 0.0
      if changed then
        timerChanged = true
      end
    end
    _, changed = advance_hud_timer(s, "reforgeRemain", dt)
    if changed then
      timerChanged = true
    end

    if timerChanged and host.update_hud_timers then
      host.update_hud_timers(s)
    end
  end

  local rs = self.respawnState
  if rs and rs.visible then
    if rs.isPaused then
      local prevPause = rs.pauseRemain
      if type(prevPause) == "number" and prevPause > 0.0 then
        local nextPause = math.max(0.0, prevPause - dt)
        rs.pauseRemain = nextPause
        local changed = (prevPause > 0.0 and nextPause <= 0.0)
          or (timer_bucket_tenths(prevPause) ~= timer_bucket_tenths(nextPause))
        if changed and host.update_respawn_ui then
          host.update_respawn_ui(self:get_respawn_state())
        end
      end
    elseif (rs.respawnRemain or 0.0) > 0.0 then
      local prevRemain = rs.respawnRemain
      local prevDisplay = rs.displaySeconds
      local nextRemain = math.max(0.0, prevRemain - dt)
      local nextDisplay = (nextRemain > 1e-9) and math.ceil(nextRemain - 1e-9) or 0
      rs.respawnRemain = nextRemain
      rs.displaySeconds = nextDisplay

      local lastNotifyRemain = prevRemain
      if self._lastRespawnStateRef == rs and self._lastRespawnNotifyRemain ~= nil then
        lastNotifyRemain = self._lastRespawnNotifyRemain
      end
      local shouldNotify = (nextDisplay ~= prevDisplay)
        or (math.abs(nextRemain - lastNotifyRemain) >= (0.05 - 1e-9))
        or (nextRemain <= 0.0)
      if shouldNotify then
        self._lastRespawnStateRef = rs
        self._lastRespawnNotifyRemain = nextRemain
        if host.update_respawn_ui then
          host.update_respawn_ui(self:get_respawn_state())
        end
      end
    end
  end

  if host.step_hud_fx then
    host.step_hud_fx(dt, self._lastStepTime)
  end
end

function HudController:step_time(now)
  if type(now) ~= "number" or now ~= now or now >= math.huge or now <= -math.huge then
    return
  end
  local prev = self._lastStepTime
  self._lastStepTime = now
  if prev ~= nil and now > prev then
    self:step(now - prev)
  end
end

return HudController
