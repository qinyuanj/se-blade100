local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local Stats = require("common.kernel.api").Stats
local SessionUiTips = require("client.hud.session_ui_tips")
local spoke = require("common.packages.spoke.api")

local StaticScope = spoke.Epoch.extend("StaticScope", {
  auto_arm_tick_after_init = false,
  constructor = function(self, initFn)
    if initFn ~= nil and type(initFn) ~= "function" then
      error("StaticScope.new expects a block function", 2)
    end
    self._init_fn = initFn
  end,
  init = function(self, s)
    local initFn = self._init_fn
    self._init_fn = nil
    if initFn ~= nil then
      initFn(s)
    end
    return nil
  end,
})

local ATTR_MASK = Config.ATTRS.MASK
local HUD_TIMER_SPECS = {
  { remain = "invulnerableRemain", flag = "isInvulnerable", attr = Config.ATTRS.INVULNERABLE_END },
  { remain = "protectedRemain", flag = "isProtected", attr = Config.ATTRS.PROTECTED_END },
  { remain = "stunRemain", flag = "isStunned", attr = Config.ATTRS.STUN_END, updatesHeld = true },
  { remain = "slowRemain", flag = "isSlowed", attr = Config.ATTRS.SLOW_END },
  { remain = "speedBoostRemain", flag = "isSpeedBoosted", attr = Config.ATTRS.SPEED_BOOST_END },
  { remain = "reforgeRemain", flag = nil, attr = Config.ATTRS.REFORGE_END },
}

local HudController = {}
HudController.__index = HudController

local function make_readonly_signal(inner)
  return {
    now = function()
      return inner:now()
    end,
    subscribe = function(_, fn)
      return inner:subscribe(fn)
    end,
    unsubscribe = function(_, fn)
      inner:unsubscribe(fn)
    end,
  }
end

-- 离线兜底投影：与 client/menus/ui_respawn_shop_view.lua 导出的商城投影保持同一字段集，
-- 集成路径由 Bootstrap 注入商城投影，避免 client.hud 反向依赖 client.menus。
local function default_respawn_hud_memo(hs)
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

local function is_finite_number(v)
  return type(v) == "number" and v == v and v < math.huge and v > -math.huge
end

local function timer_bucket_tenths(v)
  if type(v) ~= "number" or v <= 1e-9 then
    return 0
  end
  return math.ceil(v * 10.0 - 1e-9)
end

local function record_display_timers(self, hudStats)
  local buckets = self._lastDisplayTimerT
  for i = 1, #HUD_TIMER_SPECS do
    local spec = HUD_TIMER_SPECS[i]
    buckets[i] = hudStats and timer_bucket_tenths(hudStats[spec.remain]) or nil
  end
end

local function has_display_timer_changed(self, hudStats)
  if not hudStats then
    return false
  end
  local buckets = self._lastDisplayTimerT
  for i = 1, #HUD_TIMER_SPECS do
    if timer_bucket_tenths(hudStats[HUD_TIMER_SPECS[i].remain]) ~= buckets[i] then
      return true
    end
  end
  return false
end

local function resolve_shop_items(self)
  if self.respawnState and self.respawnState.shopItems then
    return self.respawnState.shopItems
  end
  if self._fallbackShopItems == nil or self._fallbackShopItemsHudRef ~= self.hudStats then
    local s = self.hudStats or {}
    local isDead = s.state == Config.PLAYER_STATE.DEAD
    self._fallbackShopItems = Protocol.build_shop_items(s.permStats, s.permRespawnCharmCount, isDead)
    self._fallbackShopItemsHudRef = self.hudStats
  end
  return self._fallbackShopItems
end

local function find_shop_item(self, goodsId)
  if not goodsId then
    return nil
  end
  local items = resolve_shop_items(self)
  for i = 1, #items do
    local item = items[i]
    if item.goodsId == goodsId then
      return item
    end
  end
  return nil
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
  if not host or not host.on_command then
    return
  end
  host.on_command({
    kind = "prompt_goods",
    goodsId = goodsId,
  })
end

local function emit_disabled_action_tip(host, reason)
  if not host or not host.on_command then
    return
  end
  local msg, dur = SessionUiTips.format_disabled_action_tip(reason)
  if not msg then
    return
  end
  host.on_command({
    kind = "show_action_tip",
    reason = reason,
    msg = msg,
    duration = dur,
  })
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
  local hasLiveEndAttrs = false
  for i = 1, #HUD_TIMER_SPECS do
    if type(charAttrs[HUD_TIMER_SPECS[i].attr]) == "number" then
      hasLiveEndAttrs = true
      break
    end
  end
  self._hasLiveEndAttrs = hasLiveEndAttrs

  local s = self.hudStats
  if not hasLiveEndAttrs or not s or not is_finite_number(now) then
    return hasLiveEndAttrs
  end

  local hasDt = is_finite_number(dt) and dt > 0.0
  for i = 1, #HUD_TIMER_SPECS do
    local spec = HUD_TIMER_SPECS[i]
    local endVal = charAttrs[spec.attr]
    local remainKey = spec.remain
    if type(endVal) == "number" then
      s[remainKey] = math.max(0.0, endVal - now)
    elseif hasDt and type(s[remainKey]) == "number" and s[remainKey] > 0.0 then
      s[remainKey] = math.max(0.0, s[remainKey] - dt)
    end
    if spec.flag then
      s[spec.flag] = (s[remainKey] or 0.0) > 0.0
    end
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
    for i = 1, #HUD_TIMER_SPECS do
      local spec = HUD_TIMER_SPECS[i]
      local active, changed = advance_hud_timer(s, spec.remain, dt)
      if active then
        if spec.flag then
          s[spec.flag] = s[spec.remain] > 0.0
        end
        if spec.updatesHeld then
          local heldItem = s.heldItem or ""
          s.canUseHeldItem = (heldItem ~= "") and not s.isStunned
        end
        if changed then
          hudTimerChanged = true
        end
      end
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

local function clone_hidden_respawn_state(rs)
  local copy = {}
  for k, v in pairs(rs) do
    copy[k] = v
  end
  copy.visible = false
  copy.state = Config.PLAYER_STATE.ALIVE
  copy.respawnRemain = 0.0
  copy.displaySeconds = 0
  return copy
end

local function bump_state_counter(stateObj)
  stateObj:set(stateObj:now() + 1)
end

local function apply_hud_stats_batch(self, payload, hasMask, nextMask)
  local st = self._states
  if hasMask then
    self.bladeMask = nextMask
    st.bladeMask:set(nextMask)
  end
  self.hudStats = payload
  record_display_timers(self, payload)
  st.hudStats:set(payload)
  if self.respawnState and self.respawnState.visible and payload.state == Config.PLAYER_STATE.ALIVE then
    local hidden = clone_hidden_respawn_state(self.respawnState)
    self.respawnState = hidden
    self._lastRespawnStateRef = hidden
    self._lastRespawnNotifyRemain = 0.0
    st.respawnState:set(hidden)
  end
end

local function apply_respawn_state_batch(self, nextRs, hasMask, nextMask)
  local st = self._states
  if hasMask then
    self.bladeMask = nextMask
    st.bladeMask:set(nextMask)
  end
  self.respawnState = nextRs
  self._lastRespawnStateRef = nextRs
  self._lastRespawnNotifyRemain = nextRs.respawnRemain
  st.respawnState:set(nextRs)
end

local function apply_room_leaderboards_batch(self, boardPayload, hasMask, nextMask)
  local st = self._states
  if hasMask then
    self.bladeMask = nextMask
    st.bladeMask:set(nextMask)
  end
  self.leaderState = boardPayload.leader
  self.leaderboards = boardPayload
  st.leaderState:set(boardPayload.leader)
  st.leaderboards:set(boardPayload)
end

local function apply_step_batch(self, hudTimerChanged, respawnChanged)
  local st = self._states
  if hudTimerChanged then
    record_display_timers(self, self.hudStats)
    bump_state_counter(st.hudTimersTick)
  end
  if respawnChanged then
    bump_state_counter(st.respawnTick)
  end
end

local function apply_step_frame_batch(self, uidChanged, nextUid, maskChanged, nextMask, timerChanged, respawnChanged)
  local st = self._states
  if uidChanged then
    self.localUserId = nextUid
    if self.host then
      self.host.localUserId = nextUid
    end
    st.localUserId:set(nextUid)
  end
  if maskChanged then
    st.bladeMask:set(nextMask)
  end
  if timerChanged then
    record_display_timers(self, self.hudStats)
    bump_state_counter(st.hudTimersTick)
  end
  if respawnChanged then
    bump_state_counter(st.respawnTick)
  end
end

function HudController.new(port)
  local self = setmetatable({}, HudController)
  self.host = port or {}
  local initialUserId = self.host.localUserId
  self.localUserId = initialUserId
  self.hudStats = nil
  self.bladeMask = nil
  self.respawnState = nil
  self.leaderState = nil
  self.leaderboards = nil
  self._leaderboardOpen = false
  self._hasLiveEndAttrs = false
  self._lastStepTime = nil
  self._lastNow = nil
  self._lastDisplayTimerT = {}
  self._lastRespawnStateRef = nil
  self._lastRespawnNotifyRemain = nil
  self._fallbackShopItems = nil
  self._fallbackShopItemsHudRef = nil

  local states = {
    localUserId = spoke.State.new("HudLocalUserId", initialUserId),
    hudStats = spoke.State.new("HudStats", nil),
    bladeMask = spoke.State.new("HudBladeMask", nil),
    hudTimersTick = spoke.State.new("HudTimersTick", 0),
    respawnState = spoke.State.new("HudRespawnState", nil),
    respawnTick = spoke.State.new("HudRespawnTick", 0),
    leaderState = spoke.State.new("HudLeaderState", nil),
    leaderboards = spoke.State.new("HudLeaderboards", nil),
    leaderboardOpen = spoke.State.new("HudLeaderboardOpen", false),
  }
  self._states = states

  local projectRespawnHud = self.host.respawn_hud_memo
  if type(projectRespawnHud) ~= "function" then
    projectRespawnHud = default_respawn_hud_memo
  end

  local combatHudSuppressedMemo = nil
  local respawnHudMemo = nil
  local mountDerived = StaticScope.new("HudStoreDerived", function(s)
    combatHudSuppressedMemo = s:call(spoke.Memo.new("CombatHudSuppressed", function(ms)
      local rs = ms:d(states.respawnState)
      local boardOpen = ms:d(states.leaderboardOpen)
      return (rs ~= nil and rs.visible == true) or (boardOpen == true)
    end))
    respawnHudMemo = s:call(spoke.Memo.new("RespawnHudMemo", function(ms)
      return projectRespawnHud(ms:d(states.hudStats))
    end))
  end)

  local dock = self.host.dock or self.host.parentDock
  if dock and type(dock.call) == "function" then
    self._dock = dock
    self._dockKey = "hud_store_derived"
    self._ownedTree = nil
    dock:call(self._dockKey, mountDerived)
  else
    self._dock = nil
    self._dockKey = nil
    self._ownedTree = spoke.SpokeTree.spawn("HudStoreTree", mountDerived)
  end

  self._memos = {
    combatHudSuppressed = combatHudSuppressedMemo,
    respawnHudMemo = respawnHudMemo,
  }
  self.signals = {
    hudStats = make_readonly_signal(states.hudStats),
    hudTimersTick = make_readonly_signal(states.hudTimersTick),
    bladeMask = make_readonly_signal(states.bladeMask),
    respawnState = make_readonly_signal(states.respawnState),
    respawnHudMemo = make_readonly_signal(respawnHudMemo),
    respawnTick = make_readonly_signal(states.respawnTick),
    leaderState = make_readonly_signal(states.leaderState),
    leaderboards = make_readonly_signal(states.leaderboards),
    leaderboardOpen = make_readonly_signal(states.leaderboardOpen),
    localUserId = make_readonly_signal(states.localUserId),
    combatHudSuppressed = make_readonly_signal(combatHudSuppressedMemo),
  }
  return self
end

function HudController:destroy()
  if self._ownedTree then
    local tree = self._ownedTree
    self._ownedTree = nil
    tree:dispose()
  end
  local dock = self._dock
  if dock and not dock.is_detached then
    local key = self._dockKey
    self._dockKey = nil
    if key ~= nil then
      pcall(dock.drop, dock, key)
    end
  end
  self._dock = nil
end

function HudController:set_local_user_id(userId)
  if userId == nil or userId == self.localUserId then
    return false
  end
  self.localUserId = userId
  if self.host then
    self.host.localUserId = userId
  end
  self._states.localUserId:set(userId)
  return true
end

function HudController:is_combat_hud_suppressed()
  local rs = self.respawnState
  return (rs ~= nil and rs.visible == true) or (self._leaderboardOpen == true)
end

function HudController:set_leaderboard_open(isOpen)
  local nextOpen = (isOpen == true)
  if nextOpen == self._leaderboardOpen then
    return false
  end
  self._leaderboardOpen = nextOpen
  self._states.leaderboardOpen:set(nextOpen)
  return true
end

function HudController:on_state_message(payload, charAttrs, now)
  if type(payload) ~= "table" then
    return
  end
  if is_finite_number(now) then
    self._lastNow = now
  end
  local hasMask = (type(charAttrs) == "table")
  local nextMask = nil
  if hasMask then
    local m = charAttrs[ATTR_MASK]
    nextMask = (type(m) == "number") and m or nil
  end

  if payload.kind == "hud_stats" then
    spoke.batch(apply_hud_stats_batch, self, payload, hasMask, nextMask)
  elseif payload.kind == "respawn_state" then
    local remain = math.max(0.0, payload.respawnRemain or 0.0)
    local isDead = payload.state == Config.PLAYER_STATE.DEAD
    local permStats = Stats.copy_stats(payload.permStats, Config.MAX_PERM_STEPS)
    local charms = Stats.clamp(payload.permRespawnCharmCount or 0, 0, Config.MAX_RESPAWN_CHARMS)
    local shopItems = payload.shopItems or Protocol.build_shop_items(permStats, charms, isDead)

    local nextRs = {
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
      preDeathStats = payload.preDeathStats,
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
    spoke.batch(apply_respawn_state_batch, self, nextRs, hasMask, nextMask)
  elseif payload.kind == "leader_state" then
    if hasMask then
      self.bladeMask = nextMask
      self._states.bladeMask:set(nextMask)
    end
    self.leaderState = payload.leader
    self._states.leaderState:set(payload.leader)
  elseif payload.kind == "room_leaderboards" then
    local boardPayload = Protocol.parse_room_leaderboards_payload(payload)
    if not boardPayload then
      return
    end
    spoke.batch(apply_room_leaderboards_batch, self, boardPayload, hasMask, nextMask)
  elseif hasMask then
    self.bladeMask = nextMask
    self._states.bladeMask:set(nextMask)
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
  local onCombatFx = host and host.on_combat_fx
  local currentNow = self._lastNow

  for i = 1, #events do
    local ev = events[i]
    if onFx then
      onFx(ev, localId, currentNow)
    end
    if onCombatFx then
      onCombatFx(ev)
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

function HudController:request_buy_shop_item(goodsId)
  local item = find_shop_item(self, goodsId)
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
    spoke.batch(apply_step_batch, self, hudTimerChanged, respawnChanged)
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
  local uidChanged = (localUserId ~= nil and localUserId ~= self.localUserId)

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

  local maskChanged = false
  local nextMask = self.bladeMask
  if type(charAttrs) == "table" then
    local m = charAttrs[ATTR_MASK]
    nextMask = (type(m) == "number") and m or nil
    maskChanged = (nextMask ~= self.bladeMask)
    self.bladeMask = nextMask
    local attrDt = (is_finite_number(dt) and dt > 0.0) and dt or stepDt
    sync_live_end_attrs(self, validNow and now or nil, attrDt, charAttrs)
  else
    self._hasLiveEndAttrs = false
  end

  local hudTimerChanged, respawnChanged = false, false
  if stepDt ~= nil then
    hudTimerChanged, respawnChanged = step_timers_internal(self, stepDt)
  end

  local timerChanged = hudTimerChanged or has_display_timer_changed(self, self.hudStats)
  local hasSignalUpdate = uidChanged or maskChanged or timerChanged or respawnChanged
  if hasSignalUpdate then
    spoke.batch(
      apply_step_frame_batch,
      self,
      uidChanged,
      localUserId,
      maskChanged,
      nextMask,
      timerChanged,
      respawnChanged
    )
  end

  return uidChanged or (self.hudStats ~= nil and (maskChanged or timerChanged)) or respawnChanged
end

return HudController
