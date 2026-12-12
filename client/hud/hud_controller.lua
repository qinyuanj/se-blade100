local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local Stats = require("common.kernel.api").Stats
local SessionUiTips = require("client.hud.session_ui_tips")

local ATTR_MASK = Config.ATTRS.MASK
local ATTR_INVULNERABLE_END = Config.ATTRS.INVULNERABLE_END
local ATTR_PROTECTED_END = Config.ATTRS.PROTECTED_END
local ATTR_STUN_END = Config.ATTRS.STUN_END
local ATTR_SLOW_END = Config.ATTRS.SLOW_END
local ATTR_REFORGE_END = Config.ATTRS.REFORGE_END

local HudController = {}
HudController.__index = HudController

local function is_finite_number(v)
  return type(v) == "number" and v == v and v < math.huge and v > -math.huge
end

local function timer_bucket_tenths(v)
  if type(v) ~= "number" or v <= 1e-9 then
    return 0
  end
  return math.ceil(v * 10.0 - 1e-9)
end

local function compute_suppressed(self)
  local rs = self.respawnState
  local isRespawnVisible = (rs ~= nil and rs.visible == true)
  return isRespawnVisible or (self._leaderboardOpen == true)
end

local function refresh_suppressed(self)
  local nextSuppressed = compute_suppressed(self)
  if nextSuppressed ~= self._combatHudSuppressed then
    self._combatHudSuppressed = nextSuppressed
    return true
  end
  return false
end

local function record_display_snapshot(self, hudStats, bMask)
  self._lastDisplayMask = bMask
  if hudStats then
    self._lastDisplayInvulnerableT = timer_bucket_tenths(hudStats.invulnerableRemain)
    self._lastDisplayProtectedT = timer_bucket_tenths(hudStats.protectedRemain)
    self._lastDisplayStunT = timer_bucket_tenths(hudStats.stunRemain)
    self._lastDisplaySlowT = timer_bucket_tenths(hudStats.slowRemain)
    self._lastDisplayReforgeT = timer_bucket_tenths(hudStats.reforgeRemain)
  else
    self._lastDisplayInvulnerableT = nil
    self._lastDisplayProtectedT = nil
    self._lastDisplayStunT = nil
    self._lastDisplaySlowT = nil
    self._lastDisplayReforgeT = nil
  end
  self._lastDisplayHudStatsRef = hudStats
end

local function is_display_dirty(self, hudStats, bMask)
  if not hudStats then
    return false
  end
  return bMask ~= self._lastDisplayMask
    or timer_bucket_tenths(hudStats.invulnerableRemain) ~= self._lastDisplayInvulnerableT
    or timer_bucket_tenths(hudStats.protectedRemain) ~= self._lastDisplayProtectedT
    or timer_bucket_tenths(hudStats.stunRemain) ~= self._lastDisplayStunT
    or timer_bucket_tenths(hudStats.slowRemain) ~= self._lastDisplaySlowT
    or timer_bucket_tenths(hudStats.reforgeRemain) ~= self._lastDisplayReforgeT
    or hudStats ~= self._lastDisplayHudStatsRef
end

local function build_snapshot(self)
  return {
    localUserId = self.localUserId,
    hudStats = self.hudStats,
    bladeMask = self.bladeMask,
    now = self._lastNow,
    respawnState = self.respawnState,
    leaderState = self.leaderState,
    leaderboards = self.leaderboards,
    leaderboardOpen = self._leaderboardOpen,
    combatHudSuppressed = self._combatHudSuppressed,
  }
end

local function emit_state_change(self, dirty)
  local host = self.host
  if not host then
    return
  end
  if host.on_state_change then
    host.on_state_change(build_snapshot(self), dirty)
  end
  if dirty.hudStatsChanged and host.update_hud then
    host.update_hud(self.hudStats)
  elseif dirty.hudTimersChanged and host.update_hud_timers then
    host.update_hud_timers(self.hudStats)
  end
  if dirty.respawn and host.update_respawn_ui then
    host.update_respawn_ui(self.respawnState)
  end
  if dirty.leaderboards and host.update_leaderboards then
    host.update_leaderboards(self.leaderboards)
  elseif dirty.leader and host.update_leader_state then
    host.update_leader_state(self.leaderState)
  end
end

local function emit_send_intent(host, payload)
  if not host then
    return nil
  end
  if host.on_command then
    return host.on_command({
      kind = "send_intent",
      payload = payload,
    })
  end
  if host.send_intent then
    return host.send_intent(payload)
  end
  return nil
end

local function emit_prompt_goods(host, goodsId)
  if not host then
    return
  end
  if host.on_command then
    host.on_command({
      kind = "prompt_goods",
      goodsId = goodsId,
    })
    return
  end
  if host.prompt_goods then
    host.prompt_goods(goodsId)
  end
end

local function emit_disabled_action_tip(host, reason)
  if not host then
    return
  end
  local msg, dur = SessionUiTips.format_disabled_action_tip(reason)
  if not msg then
    return
  end
  if host.on_command then
    host.on_command({
      kind = "show_action_tip",
      reason = reason,
      msg = msg,
      duration = dur,
    })
    return
  end
  local tipFn = host.show_action_tip or host.show_tips
  if tipFn then
    tipFn(msg, dur)
  end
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

local function sync_live_end_attrs(self, now, dt, charAttrs)
  local invEnd = charAttrs[ATTR_INVULNERABLE_END]
  local protEnd = charAttrs[ATTR_PROTECTED_END]
  local stunEnd = charAttrs[ATTR_STUN_END]
  local slowEnd = charAttrs[ATTR_SLOW_END]
  local reforgeEnd = charAttrs[ATTR_REFORGE_END]

  local hasLiveEndAttrs = (type(invEnd) == "number")
    or (type(protEnd) == "number")
    or (type(stunEnd) == "number")
    or (type(slowEnd) == "number")
    or (type(reforgeEnd) == "number")
  self._hasLiveEndAttrs = hasLiveEndAttrs

  local s = self.hudStats
  if not hasLiveEndAttrs or not s or not is_finite_number(now) then
    return hasLiveEndAttrs
  end

  local hasDt = is_finite_number(dt) and dt > 0.0
  if type(invEnd) == "number" then
    s.invulnerableRemain = math.max(0.0, invEnd - now)
  elseif hasDt and type(s.invulnerableRemain) == "number" and s.invulnerableRemain > 0.0 then
    s.invulnerableRemain = math.max(0.0, s.invulnerableRemain - dt)
  end
  s.isInvulnerable = (s.invulnerableRemain or 0.0) > 0.0

  if type(protEnd) == "number" then
    s.protectedRemain = math.max(0.0, protEnd - now)
  elseif hasDt and type(s.protectedRemain) == "number" and s.protectedRemain > 0.0 then
    s.protectedRemain = math.max(0.0, s.protectedRemain - dt)
  end
  s.isProtected = (s.protectedRemain or 0.0) > 0.0

  if type(stunEnd) == "number" then
    s.stunRemain = math.max(0.0, stunEnd - now)
  elseif hasDt and type(s.stunRemain) == "number" and s.stunRemain > 0.0 then
    s.stunRemain = math.max(0.0, s.stunRemain - dt)
  end
  s.isStunned = (s.stunRemain or 0.0) > 0.0

  if type(slowEnd) == "number" then
    s.slowRemain = math.max(0.0, slowEnd - now)
  elseif hasDt and type(s.slowRemain) == "number" and s.slowRemain > 0.0 then
    s.slowRemain = math.max(0.0, s.slowRemain - dt)
  end
  s.isSlowed = (s.slowRemain or 0.0) > 0.0

  if type(reforgeEnd) == "number" then
    s.reforgeRemain = math.max(0.0, reforgeEnd - now)
  elseif hasDt and type(s.reforgeRemain) == "number" and s.reforgeRemain > 0.0 then
    s.reforgeRemain = math.max(0.0, s.reforgeRemain - dt)
  end

  local held = s.heldItem or ""
  s.canUseHeldItem = (s.state ~= Config.PLAYER_STATE.DEAD)
    and (held ~= "")
    and not s.isStunned

  return true
end

local function step_timers_internal(self, dt)
  if not is_finite_number(dt) or dt <= 0.0 then
    return false, false
  end

  local hudTimerChanged = false
  local s = self.hudStats
  if s and s.state == Config.PLAYER_STATE.ALIVE and not self._hasLiveEndAttrs then
    local active, changed = advance_hud_timer(s, "invulnerableRemain", dt)
    if active then
      s.isInvulnerable = s.invulnerableRemain > 0.0
      if changed then
        hudTimerChanged = true
      end
    end
    active, changed = advance_hud_timer(s, "protectedRemain", dt)
    if active then
      s.isProtected = s.protectedRemain > 0.0
      if changed then
        hudTimerChanged = true
      end
    end
    active, changed = advance_hud_timer(s, "stunRemain", dt)
    if active then
      s.isStunned = s.stunRemain > 0.0
      local heldItem = s.heldItem or ""
      s.canUseHeldItem = (heldItem ~= "") and not s.isStunned
      if changed then
        hudTimerChanged = true
      end
    end
    active, changed = advance_hud_timer(s, "slowRemain", dt)
    if active then
      s.isSlowed = s.slowRemain > 0.0
      if changed then
        hudTimerChanged = true
      end
    end
    _, changed = advance_hud_timer(s, "reforgeRemain", dt)
    if changed then
      hudTimerChanged = true
    end
  end

  local respawnChanged = false
  local rs = self.respawnState
  if rs and rs.visible then
    if rs.isPaused then
      local prevPause = rs.pauseRemain
      if type(prevPause) == "number" and prevPause > 0.0 then
        local nextPause = math.max(0.0, prevPause - dt)
        rs.pauseRemain = nextPause
        local changed = (prevPause > 0.0 and nextPause <= 0.0)
          or (timer_bucket_tenths(prevPause) ~= timer_bucket_tenths(nextPause))
        if changed then
          respawnChanged = true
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
        respawnChanged = true
      end
    end
  end

  return hudTimerChanged, respawnChanged
end

function HudController.new(port)
  local self = setmetatable({}, HudController)
  self.host = port or {}
  self.localUserId = self.host.localUserId
  self.hudStats = nil
  self.bladeMask = nil
  self.respawnState = nil
  self.leaderState = nil
  self.leaderboards = nil
  self._leaderboardOpen = false
  self._combatHudSuppressed = false
  self._hasLiveEndAttrs = false
  self._lastStepTime = nil
  self._lastNow = nil
  self._lastDisplayMask = nil
  self._lastDisplayInvulnerableT = nil
  self._lastDisplayProtectedT = nil
  self._lastDisplayStunT = nil
  self._lastDisplaySlowT = nil
  self._lastDisplayReforgeT = nil
  self._lastDisplayHudStatsRef = nil
  self._lastRespawnStateRef = nil
  self._lastRespawnNotifyRemain = nil
  return self
end

function HudController:get_snapshot()
  return build_snapshot(self)
end

function HudController:get_local_user_id()
  return self.localUserId
end

function HudController:set_local_user_id(userId)
  if userId == nil or userId == self.localUserId then
    return false
  end
  self.localUserId = userId
  if self.host then
    self.host.localUserId = userId
  end
  emit_state_change(self, { localUserId = true })
  return true
end

function HudController:is_leaderboard_open()
  return self._leaderboardOpen
end

function HudController:is_combat_hud_suppressed()
  return self._combatHudSuppressed
end

function HudController:set_leaderboard_open(isOpen)
  local nextOpen = (isOpen == true)
  if nextOpen == self._leaderboardOpen then
    return false
  end
  self._leaderboardOpen = nextOpen
  if refresh_suppressed(self) then
    emit_state_change(self, { suppressed = true })
  end
  return true
end

function HudController:clear_respawn_state()
  self.respawnState = nil
  self._lastRespawnStateRef = nil
  self._lastRespawnNotifyRemain = nil
  local suppressedChanged = refresh_suppressed(self)
  emit_state_change(self, {
    respawn = true,
    suppressed = suppressedChanged or nil,
  })
end

function HudController:on_state_message(payload, charAttrs, now)
  if type(payload) ~= "table" then
    return
  end
  if is_finite_number(now) then
    self._lastNow = now
  end
  if type(charAttrs) == "table" then
    local m = charAttrs[ATTR_MASK]
    self.bladeMask = (type(m) == "number") and m or nil
  end

  if payload.kind == "hud_stats" then
    self.hudStats = payload
    record_display_snapshot(self, payload, self.bladeMask)
    local dirty = {
      hud = true,
      hudStatsChanged = true,
    }
    if self.respawnState and self.respawnState.visible and payload.state == Config.PLAYER_STATE.ALIVE then
      self.respawnState.visible = false
      self.respawnState.state = Config.PLAYER_STATE.ALIVE
      self.respawnState.respawnRemain = 0.0
      self.respawnState.displaySeconds = 0
      self._lastRespawnStateRef = self.respawnState
      self._lastRespawnNotifyRemain = 0.0
      dirty.respawn = true
      if refresh_suppressed(self) then
        dirty.suppressed = true
      end
    end
    emit_state_change(self, dirty)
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
    if is_finite_number(payload.serverTime) then
      self._lastNow = payload.serverTime
    end
    self._lastRespawnStateRef = self.respawnState
    self._lastRespawnNotifyRemain = remain
    local suppressedChanged = refresh_suppressed(self)
    emit_state_change(self, {
      respawn = true,
      suppressed = suppressedChanged or nil,
    })
  elseif payload.kind == "leader_state" then
    self.leaderState = payload.leader
    emit_state_change(self, { leader = true })
  elseif payload.kind == "room_leaderboards" then
    local boardPayload = Protocol.parse_room_leaderboards_payload(payload)
    if not boardPayload then
      return
    end
    self.leaderState = boardPayload.leader
    self.leaderboards = boardPayload
    emit_state_change(self, {
      leader = true,
      leaderboards = true,
    })
  end
end

function HudController:on_fx_message(payload, now)
  if is_finite_number(now) then
    self._lastNow = now
  end
  local events = Protocol.parse_fx_envelope(payload)
  if not events then
    return
  end

  local host = self.host
  local localId = self.localUserId
  if localId == nil and host then
    localId = host.localUserId
  end
  local onFx = host and host.on_fx
  local showTips = host and host.show_tips
  local onCombatFx = host and host.on_combat_fx
  local onFxEvent = host and host.on_fx_event
  local currentNow = self._lastNow

  for i = 1, #events do
    local ev = events[i]
    if onFx then
      onFx(ev, localId, currentNow)
    end
    if showTips
      and ev.type ~= Protocol.FX_EVENT_TYPE.RED_NAME_ENTER
      and ev.type ~= Protocol.FX_EVENT_TYPE.RED_NAME_SHUTDOWN
    then
      local msg, dur = SessionUiTips.format_fx_tip(ev, localId, { includeLocalHitFallback = true })
      if msg then
        showTips(msg, dur)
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

function HudController:request_use_held_item(dir)
  local s = self.hudStats
  if not s or not s.heldItem or s.heldItem == "" then
    return false, "no_held_item"
  end
  if s.state == Config.PLAYER_STATE.DEAD then
    emit_disabled_action_tip(self.host, "dead")
    return false, "dead"
  end
  if s.isStunned or (s.stunRemain or 0.0) > 0.0 then
    emit_disabled_action_tip(self.host, "stunned")
    return false, "stunned"
  end

  local aimDir = dir
  if not aimDir and self.host.get_aim_direction then
    aimDir = self.host.get_aim_direction()
  end
  emit_send_intent(self.host, {
    kind = Config.INTENT_KIND.USE_HELD_ITEM,
    dir = aimDir,
  })
  return true, nil
end

function HudController:get_control_status()
  local s = self.hudStats or {}
  local isStunned = s.isStunned == true or (s.stunRemain or 0.0) > 0.0
  local isSlowed = s.isSlowed == true or (s.slowRemain or 0.0) > 0.0
  local isInvulnerable = s.isInvulnerable == true or (s.invulnerableRemain or 0.0) > 0.0
  local isProtected = s.isProtected == true or (s.protectedRemain or 0.0) > 0.0
  local heldItem = s.heldItem or ""
  return {
    isInvulnerable = isInvulnerable,
    isProtected = isProtected,
    isStunned = isStunned,
    isSlowed = isSlowed,
    heldItem = heldItem,
    canUseHeldItem = (s.state ~= Config.PLAYER_STATE.DEAD) and (heldItem ~= "") and not isStunned,
  }
end

function HudController:get_hud_state()
  return self.hudStats
end

function HudController:get_blade_mask()
  return self.bladeMask
end

function HudController:get_respawn_state()
  return self.respawnState
end

function HudController:get_leader_state()
  return self.leaderState
end

function HudController:get_leaderboards()
  return self.leaderboards
end

function HudController:open_leaderboard_tab(boardKey)
  if not self.leaderboards then
    return nil
  end
  return self.leaderboards.boards[boardKey]
end

function HudController:get_shop_items()
  if self.respawnState and self.respawnState.shopItems then
    return self.respawnState.shopItems
  end
  local s = self.hudStats or {}
  local isDead = s.state == Config.PLAYER_STATE.DEAD
  return Protocol.build_shop_items(s.permStats, s.permRespawnCharmCount, isDead)
end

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

function HudController:is_shop_item_disabled(goodsId)
  local item = self:get_shop_item(goodsId)
  if not item then
    return true
  end
  return item.disabled == true
end

function HudController:request_buy_shop_item(goodsId)
  local item = self:get_shop_item(goodsId)
  if not item then
    return false, "unknown_goods"
  end
  if item.disabled then
    local reason = item.capped and "capped" or "disabled"
    emit_disabled_action_tip(self.host, reason)
    return false, reason
  end

  if item.category == "respawn" then
    emit_send_intent(self.host, {
      kind = Config.INTENT_KIND.PAUSE_RESPAWN_TIMER,
      goodsId = goodsId,
    })
  end
  emit_prompt_goods(self.host, goodsId)
  return true, nil
end

function HudController:request_paid_respawn(modeOrGoodsId)
  local goodsId = modeOrGoodsId
  if modeOrGoodsId == Config.RESPAWN_MODE.COIN then
    goodsId = Config.GOODS_ID.COIN_RESPAWN
  elseif modeOrGoodsId == Config.RESPAWN_MODE.KEEP then
    goodsId = Config.GOODS_ID.KEEP_RESPAWN
  end
  return self:request_buy_shop_item(goodsId)
end

function HudController:cancel_paid_respawn()
  return emit_send_intent(self.host, {
    kind = Config.INTENT_KIND.CANCEL_RESPAWN_PAUSE,
  })
end

function HudController:step(dt)
  if not is_finite_number(dt) or dt <= 0.0 then
    return
  end

  local hudTimerChanged, respawnChanged = step_timers_internal(self, dt)
  if hudTimerChanged or respawnChanged then
    local dirty = {}
    if hudTimerChanged then
      record_display_snapshot(self, self.hudStats, self.bladeMask)
      dirty.hud = true
      dirty.hudTimersChanged = true
    end
    if respawnChanged then
      dirty.respawn = true
    end
    emit_state_change(self, dirty)
  end

  if self.host.step_hud_fx then
    self.host.step_hud_fx(dt, self._lastStepTime)
  end
end

function HudController:step_time(now)
  if not is_finite_number(now) then
    return
  end
  self._lastNow = now
  local prev = self._lastStepTime
  self._lastStepTime = now
  if prev ~= nil and now > prev then
    self:step(now - prev)
  end
end

function HudController:step_frame(now, dt, charAttrs, localUserId)
  local dirty = nil
  local function mark(key)
    if not dirty then
      dirty = {}
    end
    dirty[key] = true
  end

  if localUserId ~= nil and localUserId ~= self.localUserId then
    self.localUserId = localUserId
    if self.host then
      self.host.localUserId = localUserId
    end
    mark("localUserId")
  end

  local validNow = is_finite_number(now)
  if validNow then
    self._lastNow = now
  end

  local stepDt = nil
  if validNow then
    local prev = self._lastStepTime
    self._lastStepTime = now
    if prev ~= nil and now > prev then
      stepDt = now - prev
    end
  elseif is_finite_number(dt) and dt > 0.0 then
    stepDt = dt
  end

  if type(charAttrs) == "table" then
    local m = charAttrs[ATTR_MASK]
    self.bladeMask = (type(m) == "number") and m or nil
    local attrDt = (is_finite_number(dt) and dt > 0.0) and dt or stepDt
    sync_live_end_attrs(self, validNow and now or nil, attrDt, charAttrs)
  else
    self._hasLiveEndAttrs = false
  end

  local hudTimerChanged, respawnChanged = false, false
  if stepDt ~= nil then
    hudTimerChanged, respawnChanged = step_timers_internal(self, stepDt)
  end

  local liveTimerBucketChanged = false
  if self.hudStats then
    liveTimerBucketChanged = timer_bucket_tenths(self.hudStats.invulnerableRemain) ~= self._lastDisplayInvulnerableT
      or timer_bucket_tenths(self.hudStats.protectedRemain) ~= self._lastDisplayProtectedT
      or timer_bucket_tenths(self.hudStats.stunRemain) ~= self._lastDisplayStunT
      or timer_bucket_tenths(self.hudStats.slowRemain) ~= self._lastDisplaySlowT
      or timer_bucket_tenths(self.hudStats.reforgeRemain) ~= self._lastDisplayReforgeT
  end

  if is_display_dirty(self, self.hudStats, self.bladeMask) then
    record_display_snapshot(self, self.hudStats, self.bladeMask)
    mark("hud")
    if hudTimerChanged or liveTimerBucketChanged then
      mark("hudTimersChanged")
    end
  elseif hudTimerChanged then
    record_display_snapshot(self, self.hudStats, self.bladeMask)
    mark("hud")
    mark("hudTimersChanged")
  end

  if respawnChanged then
    mark("respawn")
  end

  if dirty then
    emit_state_change(self, dirty)
  end

  if stepDt ~= nil and self.host.step_hud_fx then
    self.host.step_hud_fx(stepDt, self._lastStepTime)
  end

  return dirty ~= nil
end

return HudController
