local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local RespawnHudMemo = require("client.ui_kit.api").RespawnHudMemo
local Stats = require("common.kernel.api").Stats
local BladeSkillMath = require("common.kernel.api").BladeSkillMath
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
local ATTR_LIFE_ID = Config.ATTRS.LIFE_ID
local ATTR_INVULNERABLE_END = Config.ATTRS.INVULNERABLE_END
local ATTR_PROTECTED_END = Config.ATTRS.PROTECTED_END
local HUD_TIMER_SPECS = {
  { remain = "invulnerableRemain", flag = "isInvulnerable", attr = ATTR_INVULNERABLE_END, isDefense = true },
  { remain = "protectedRemain", flag = "isProtected", attr = ATTR_PROTECTED_END, isDefense = true },
  { remain = "stunRemain", flag = "isStunned", attr = Config.ATTRS.STUN_END, updatesHeld = true },
  { remain = "slowRemain", flag = "isSlowed", attr = Config.ATTRS.SLOW_END },
  { remain = "speedBoostRemain", flag = "isSpeedBoosted", attr = Config.ATTRS.SPEED_BOOST_END },
  { remain = "reforgeRemain", flag = nil, attr = Config.ATTRS.REFORGE_END },
  { remain = "expandRemain", flag = nil, attr = Config.ATTRS.SKILL_EXPAND_END, isExpand = true },
  { remain = "expandCdRemain", flag = nil, attr = Config.ATTRS.SKILL_EXPAND_CD_END, isExpand = true },
  { remain = "defenseRemain", flag = nil, attr = Config.ATTRS.SKILL_DEFENSE_END },
  { remain = "defenseCdRemain", flag = nil, attr = Config.ATTRS.SKILL_DEFENSE_CD_END },
}
local PURCHASE_PROMPT_DEBOUNCE_SECONDS = 0.5

local HudController = {}
HudController.__index = HudController

local internalsByHud = setmetatable({}, { __mode = "k" })

local function get_internal(self)
  return internalsByHud[self]
end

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

local function deep_copy_table(value, seen)
  if type(value) ~= "table" then
    return value
  end
  seen = seen or {}
  local existing = seen[value]
  if existing ~= nil then
    return existing
  end
  local copy = {}
  seen[value] = copy
  for k, v in pairs(value) do
    copy[deep_copy_table(k, seen)] = deep_copy_table(v, seen)
  end
  return copy
end

local function make_readonly_copy_signal(inner)
  local wrappedListByFn = setmetatable({}, { __mode = "k" })
  local function remove_all(_, fn)
    local list = wrappedListByFn[fn]
    if list then
      wrappedListByFn[fn] = nil
      for i = 1, #list do
        inner:unsubscribe(list[i])
      end
    end
  end
  return {
    now = function()
      return deep_copy_table(inner:now())
    end,
    subscribe = function(_, fn)
      local wrapped = function(v)
        return fn(deep_copy_table(v))
      end
      local list = wrappedListByFn[fn]
      if not list then
        list = {}
        wrappedListByFn[fn] = list
      end
      list[#list + 1] = wrapped
      return inner:subscribe(wrapped)
    end,
    unsubscribe = remove_all,
  }
end

local function is_suppressed(rs, boardOpen)
  return (rs ~= nil and rs.visible == true) or (boardOpen == true)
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

local function to_positive_life(v)
  if type(v) == "number" and v > 0 and v == v and v < math.huge then
    return v
  end
  return nil
end

local function is_stale_hud_stats(prev, nextPayload)
  if type(prev) ~= "table" or type(nextPayload) ~= "table" then
    return false
  end
  if not is_finite_number(nextPayload.serverTime) or not is_finite_number(prev.serverTime) then
    return false
  end
  local prevLife = to_positive_life(prev.lifeId)
  local nextLife = to_positive_life(nextPayload.lifeId)
  if prevLife ~= nil and nextLife == nil then
    return true
  end
  if prevLife ~= nil and nextLife ~= nil and nextLife < prevLife then
    return true
  end
  if prevLife == nextLife then
    if nextPayload.serverTime < prev.serverTime then
      return true
    end
    if nextPayload.serverTime == prev.serverTime
      and is_finite_number(nextPayload.stateSeq) and is_finite_number(prev.stateSeq)
    then
      return nextPayload.stateSeq < prev.stateSeq
    end
    if nextPayload.serverTime == prev.serverTime and prev.state == Config.PLAYER_STATE.DEAD and nextPayload.state ~= Config.PLAYER_STATE.DEAD then
      return true
    end
  end
  return false
end

local function compute_gate_overlay_key(d, hudStats, now, uidOverride)
  local gate = d.eventGate
  local uid = uidOverride ~= nil and uidOverride or d.localUserId
  if not (gate and gate.get_hud_overlay and hudStats and uid ~= nil and is_finite_number(now)) then
    return nil
  end
  local isDead, shieldRem, protRem, staleLife = gate.get_hud_overlay(uid, hudStats, now)
  local deadBit = isDead and 1 or 0
  local staleBit = staleLife and 1 or 0
  return deadBit * 10000000 + staleBit * 1000000 + timer_bucket_tenths(shieldRem) * 1000 + timer_bucket_tenths(protRem)
end

local function record_display_timers(d, hudStats, now, uidOverride)
  local buckets = d.lastDisplayTimerT
  for i = 1, #HUD_TIMER_SPECS do
    local spec = HUD_TIMER_SPECS[i]
    buckets[i] = hudStats and timer_bucket_tenths(hudStats[spec.remain]) or nil
  end
  d.lastGateOverlayKey = compute_gate_overlay_key(d, hudStats, now, uidOverride)
end

local function has_display_timer_changed(d, hudStats, now, uidOverride)
  if not hudStats then
    return false
  end
  local buckets = d.lastDisplayTimerT
  for i = 1, #HUD_TIMER_SPECS do
    if timer_bucket_tenths(hudStats[HUD_TIMER_SPECS[i].remain]) ~= buckets[i] then
      return true
    end
  end
  if compute_gate_overlay_key(d, hudStats, now, uidOverride) ~= d.lastGateOverlayKey then
    return true
  end
  return false
end

local function resolve_shop_items(d)
  if d.shopStateSource == "respawn" and d.respawnState and d.respawnState.shopItems then
    return d.respawnState.shopItems
  end
  if d.hudStats == nil and d.respawnState and d.respawnState.shopItems then
    return d.respawnState.shopItems
  end
  if d.fallbackShopItems == nil or d.fallbackShopItemsHudRef ~= d.hudStats then
    local s = d.hudStats or {}
    local isDead = s.state == Config.PLAYER_STATE.DEAD
    d.fallbackShopItems = Protocol.build_shop_items(s.permStats, s.permRespawnCharmCount, isDead)
    d.fallbackShopItemsHudRef = d.hudStats
  end
  return d.fallbackShopItems
end

local function find_shop_item(d, goodsId)
  if not goodsId then
    return nil
  end
  local items = resolve_shop_items(d)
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

local function clear_payment_goods(d)
  if d.paymentGoods then
    for goodsId in pairs(d.paymentGoods) do
      d.paymentGoods[goodsId] = nil
    end
  end
  d.pauseHolds.payment = false
end

local function has_pause_hold(d)
  return d.detailGoodsId ~= nil or (d.paymentGoods ~= nil and next(d.paymentGoods) ~= nil)
end

local function sync_pause_hold_flags(d)
  d.pauseHolds.detail = d.detailGoodsId ~= nil
  d.pauseHolds.payment = d.paymentGoods ~= nil and next(d.paymentGoods) ~= nil
end

local function reset_pause_holds(d)
  d.detailGoodsId = nil
  clear_payment_goods(d)
  d.manualPauseResumed = false
  d.pauseHolds.detail = false
  d.pauseRequested = false
  d.pauseLockedOut = false
  d.pauseGoodsId = nil
  d.pauseToken = nil
end

local function is_dead_visible(d)
  local rs = d.respawnState
  return type(rs) == "table" and rs.visible == true and rs.state == Config.PLAYER_STATE.DEAD
end

local function next_pause_client_seq(d)
  d.pauseClientSeq = (d.pauseClientSeq or 0) + 1
  return d.pauseClientSeq
end

local function send_detail_hold_sync(d, prevGoodsId)
  if not is_dead_visible(d) then
    return false
  end
  emit_send_intent(d.host, {
    kind = Config.INTENT_KIND.SYNC_SHOP_HOLDS,
    detailOpen = d.detailGoodsId ~= nil,
    detailGoodsId = d.detailGoodsId,
    prevGoodsId = prevGoodsId,
    lifeId = d.respawnState and d.respawnState.lifeId or nil,
    clientSeq = next_pause_client_seq(d),
  })
  return true
end

local function send_payment_hold_add(d, goodsId)
  emit_send_intent(d.host, {
    kind = Config.INTENT_KIND.SYNC_SHOP_HOLDS,
    paymentGoodsId = goodsId,
    lifeId = d.respawnState and d.respawnState.lifeId or nil,
    clientSeq = next_pause_client_seq(d),
  })
end

local function ensure_pause_for_holds(d, goodsId, holdType)
  if not has_pause_hold(d) or d.pauseLockedOut or d.pauseRequested or d.manualPauseResumed or not is_dead_visible(d) then
    return false
  end
  emit_send_intent(d.host, {
    kind = Config.INTENT_KIND.PAUSE_RESPAWN_TIMER,
    holdType = holdType or (d.detailGoodsId ~= nil and "detail" or "payment"),
    goodsId = goodsId or d.detailGoodsId,
    lifeId = d.respawnState and d.respawnState.lifeId or nil,
    clientSeq = next_pause_client_seq(d),
  })
  d.pauseRequested = true
  d.pauseGoodsId = goodsId or d.detailGoodsId
  return true
end

local function apply_pause_acknowledgement(d, nextRs, wasDeadVisible)
  local nextDeadVisible = type(nextRs) == "table"
    and nextRs.visible == true
    and nextRs.state == Config.PLAYER_STATE.DEAD
  if not nextDeadVisible then
    reset_pause_holds(d)
    return
  end
  if nextRs.completedGoodsId ~= nil then
    if d.paymentGoods then
      d.paymentGoods[nextRs.completedGoodsId] = nil
    end
    if d.detailGoodsId == nextRs.completedGoodsId then
      d.detailGoodsId = nil
    end
  end
  if nextRs.respawnPauseExhausted == true then
    d.pauseLockedOut = true
    clear_payment_goods(d)
  end
  if not wasDeadVisible then
    d.detailGoodsId = nil
    clear_payment_goods(d)
    d.manualPauseResumed = false
    d.pauseLockedOut = nextRs.respawnPauseExhausted == true
    d.pauseRequested = nextRs.isPaused == true
    d.pauseGoodsId = nextRs.pauseGoodsId
    d.pauseToken = nextRs.pauseToken
    sync_pause_hold_flags(d)
    return
  end

  if nextRs.isPaused == false
    and nextRs.pauseStateSeq == nil
    and d.pauseRequested
    and nextRs.releasedGoodsId ~= nil
    and d.pauseGoodsId ~= nil
    and nextRs.releasedGoodsId ~= d.pauseGoodsId
  then
    nextRs.isPaused = true
    return
  end

  if d.manualPauseResumed and nextRs.isPaused == true then
    nextRs.isPaused = false
  end
  d.pauseRequested = nextRs.isPaused == true
  d.pauseToken = nextRs.isPaused and nextRs.pauseToken or nil
  if nextRs.isPaused then
    if nextRs.pauseGoodsId ~= nil then
      d.pauseGoodsId = nextRs.pauseGoodsId
    end
  else
    d.pauseGoodsId = nil
  end
  if nextRs.closedDetailGoodsId ~= nil and d.detailGoodsId == nextRs.closedDetailGoodsId then
    d.detailGoodsId = nil
  end
  sync_pause_hold_flags(d)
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

local function refresh_skill_availability(s)
  if type(s) ~= "table" then
    return false
  end
  local expandUse, expandReason = BladeSkillMath.can_cast_from_status(s, Config.BLADE_SKILL.EXPAND)
  local defenseUse, defenseReason = BladeSkillMath.can_cast_from_status(s, Config.BLADE_SKILL.DEFENSE)
  local changed = (s.canUseExpand ~= expandUse) or (s.expandDisabledReason ~= expandReason)
    or (s.canUseDefense ~= defenseUse) or (s.defenseDisabledReason ~= defenseReason)
  s.canUseExpand = expandUse
  s.expandDisabledReason = expandReason
  s.canUseDefense = defenseUse
  s.defenseDisabledReason = defenseReason
  return changed
end

local function is_char_attrs_stale(d, s, charAttrs, uidOverride)
  if type(charAttrs) ~= "table" then
    return true
  end
  local uid = uidOverride ~= nil and uidOverride or d.localUserId
  local attrLife = to_positive_life(charAttrs[ATTR_LIFE_ID])
  local gateLife = d.eventGate and uid ~= nil and d.eventGate.get_life and d.eventGate.get_life(uid) or nil
  local hudLife = s and to_positive_life(s.lifeId) or nil
  local curLife = gateLife or hudLife
  return attrLife ~= nil and curLife ~= nil and attrLife < curLife
end

local function reconcile_defense_timers(d, s, charAttrs, now, uidOverride)
  if type(s) ~= "table" or s.state == Config.PLAYER_STATE.DEAD or not is_finite_number(now) then
    return
  end
  local gate = d.eventGate
  local uid = uidOverride ~= nil and uidOverride or d.localUserId
  local hasGate = (gate ~= nil and gate.get_hud_overlay ~= nil and uid ~= nil)
  local gateDead, gateShieldRem, gateProtRem, gateStaleLife, gateHasAuth = false, 0.0, 0.0, false, false
  if hasGate then
    gateDead, gateShieldRem, gateProtRem, gateStaleLife, gateHasAuth = gate.get_hud_overlay(uid, s, now)
  end
  if gateDead or gateStaleLife then
    return
  end
  local attrsValid = (type(charAttrs) == "table") and not is_char_attrs_stale(d, s, charAttrs, uid)
  local hasAttrInv = attrsValid and type(charAttrs[ATTR_INVULNERABLE_END]) == "number"
  local hasAttrProt = attrsValid and type(charAttrs[ATTR_PROTECTED_END]) == "number"
  local attrInvRem = hasAttrInv and math.max(0.0, charAttrs[ATTR_INVULNERABLE_END] - now) or 0.0
  local attrProtRem = hasAttrProt and math.max(0.0, charAttrs[ATTR_PROTECTED_END] - now) or 0.0

  if d.hasHudAuthDefense then
    local baseInvRem, baseProtRem
    if gateHasAuth then
      baseInvRem = gateShieldRem
      baseProtRem = gateProtRem
    else
      local authInvRem = (d.hudAuthInvulnerableEnd ~= nil and d.hudAuthInvulnerableEnd > now) and (d.hudAuthInvulnerableEnd - now) or 0.0
      local authProtRem = (d.hudAuthProtectedEnd ~= nil and d.hudAuthProtectedEnd > now) and (d.hudAuthProtectedEnd - now) or 0.0
      baseInvRem = math.max(authInvRem, gateShieldRem)
      baseProtRem = math.max(authProtRem, gateProtRem)
    end
    s.invulnerableRemain = math.max(attrInvRem, baseInvRem)
    s.protectedRemain = math.max(attrProtRem, baseProtRem)
    s.isInvulnerable = s.invulnerableRemain > 0.0
    s.isProtected = s.protectedRemain > 0.0
  elseif hasGate and (gateShieldRem > 0.0 or gateProtRem > 0.0) then
    if hasAttrInv then
      s.invulnerableRemain = math.max(attrInvRem, gateShieldRem)
      s.isInvulnerable = s.invulnerableRemain > 0.0
    elseif gateShieldRem > (s.invulnerableRemain or 0.0) then
      s.invulnerableRemain = gateShieldRem
      s.isInvulnerable = true
    end
    if hasAttrProt then
      s.protectedRemain = math.max(attrProtRem, gateProtRem)
      s.isProtected = s.protectedRemain > 0.0
    elseif gateProtRem > (s.protectedRemain or 0.0) then
      s.protectedRemain = gateProtRem
      s.isProtected = true
    end
  end
end

local function sync_live_end_attrs(d, now, dt, charAttrs, uidOverride)
  local s = d.hudStats
  if is_char_attrs_stale(d, s, charAttrs, uidOverride) then
    d.hasLiveEndAttrs = false
    return false
  end
  local hasLiveEndAttrs = false
  for i = 1, #HUD_TIMER_SPECS do
    if type(charAttrs[HUD_TIMER_SPECS[i].attr]) == "number" then
      hasLiveEndAttrs = true
      break
    end
  end
  d.hasLiveEndAttrs = hasLiveEndAttrs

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
    elseif hasDt and not (spec.isDefense and d.hasHudAuthDefense) and type(s[remainKey]) == "number" and s[remainKey] > 0.0 then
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

local function step_timers_internal(d, dt, skipAuthDefense)
  if not is_finite_number(dt) or dt <= 0.0 then
    return false, false
  end
  d.promptClock = (d.promptClock or 0) + dt

  local hudTimerChanged = false
  local s = d.hudStats
  if s and s.state == Config.PLAYER_STATE.ALIVE and not d.hasLiveEndAttrs then
    for i = 1, #HUD_TIMER_SPECS do
      local spec = HUD_TIMER_SPECS[i]
      if not (skipAuthDefense and spec.isDefense) then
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
  end

  local respawnChanged = false
  local rs = d.respawnState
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
      if d.lastRespawnStateRef == rs and d.lastRespawnNotifyRemain ~= nil then
        lastNotifyRemain = d.lastRespawnNotifyRemain
      end
      local shouldNotify = (nextDisplay ~= prevDisplay)
        or (math.abs(nextRemain - lastNotifyRemain) >= (0.05 - 1e-9))
        or (nextRemain <= 0.0)
      if shouldNotify then
        d.lastRespawnStateRef = rs
        d.lastRespawnNotifyRemain = nextRemain
        respawnChanged = true
      end
    end
  end

  if s and refresh_skill_availability(s) then
    hudTimerChanged = true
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

local function apply_hud_stats_batch(d, payload, hasMask, nextMask)
  local st = d.states
  refresh_skill_availability(payload)
  if hasMask then
    d.bladeMask = nextMask
    st.bladeMask:set(nextMask)
  end
  d.hudStats = payload
  d.shopStateSource = "hud"
  record_display_timers(d, payload, d.lastNow)
  st.hudStats:set(payload)
  if d.respawnState and d.respawnState.visible and payload.state == Config.PLAYER_STATE.ALIVE then
    local hidden = clone_hidden_respawn_state(d.respawnState)
    d.respawnState = hidden
    d.lastRespawnStateRef = hidden
    d.lastRespawnNotifyRemain = 0.0
    st.respawnState:set(hidden)
    reset_pause_holds(d)
  end
end

local function apply_respawn_state_batch(d, nextRs, hasMask, nextMask)
  local st = d.states
  if hasMask then
    d.bladeMask = nextMask
    st.bladeMask:set(nextMask)
  end
  local prev = d.respawnState
  local wasDeadVisible = type(prev) == "table"
    and prev.visible == true
    and prev.state == Config.PLAYER_STATE.DEAD
  apply_pause_acknowledgement(d, nextRs, wasDeadVisible)
  d.respawnState = nextRs
  d.shopStateSource = "respawn"
  d.lastRespawnStateRef = nextRs
  d.lastRespawnNotifyRemain = nextRs.respawnRemain
  st.respawnState:set(nextRs)
end

local function apply_room_leaderboards_batch(d, boardPayload, hasMask, nextMask)
  local st = d.states
  if hasMask then
    d.bladeMask = nextMask
    st.bladeMask:set(nextMask)
  end
  d.leaderState = boardPayload.leader
  d.leaderboards = boardPayload
  st.leaderState:set(boardPayload.leader)
  st.leaderboards:set(boardPayload)
end

local function apply_step_batch(d, hudTimerChanged, respawnChanged, shopFieldsChanged)
  local st = d.states
  if hudTimerChanged then
    record_display_timers(d, d.hudStats, d.lastNow)
    bump_state_counter(st.hudTimersTick)
  end
  if respawnChanged then
    bump_state_counter(st.respawnTick)
  end
  if shopFieldsChanged then
    bump_state_counter(st.respawnHudRev)
  end
end

local function apply_step_frame_batch(d, uidChanged, nextUid, maskChanged, nextMask, timerChanged, respawnChanged, shopFieldsChanged)
  local st = d.states
  if uidChanged then
    d.localUserId = nextUid
    if d.host then
      d.host.localUserId = nextUid
    end
    st.localUserId:set(nextUid)
  end
  if maskChanged then
    st.bladeMask:set(nextMask)
  end
  if timerChanged then
    record_display_timers(d, d.hudStats, d.lastNow)
    bump_state_counter(st.hudTimersTick)
  end
  if respawnChanged then
    bump_state_counter(st.respawnTick)
  end
  if shopFieldsChanged then
    bump_state_counter(st.respawnHudRev)
  end
end

function HudController.new(port)
  local self = setmetatable({}, HudController)
  local host = port or {}
  local initialUserId = host.localUserId

  local states = {
    localUserId = spoke.State.new("HudLocalUserId", initialUserId),
    hudStats = spoke.State.new("HudStats", nil),
    bladeMask = spoke.State.new("HudBladeMask", nil),
    hudTimersTick = spoke.State.new("HudTimersTick", 0),
    respawnState = spoke.State.new("HudRespawnState", nil),
    respawnTick = spoke.State.new("HudRespawnTick", 0),
    respawnHudRev = spoke.State.new("HudRespawnHudRev", 0),
    leaderState = spoke.State.new("HudLeaderState", nil),
    leaderboards = spoke.State.new("HudLeaderboards", nil),
    leaderboardOpen = spoke.State.new("HudLeaderboardOpen", false),
    tutorial = spoke.State.new("HudTutorial", nil),
  }

  local d = {
    host = host,
    localUserId = initialUserId,
    hudStats = nil,
    bladeMask = nil,
    respawnState = nil,
    leaderState = nil,
    leaderboards = nil,
    leaderboardOpen = false,
    tutorial = nil,
    hasLiveEndAttrs = false,
    lastStepTime = nil,
    lastNow = nil,
    promptClock = 0,
    lastPromptByGoods = {},
    pauseHolds = { detail = false, payment = false },
    detailGoodsId = nil,
    paymentGoods = {},
    manualPauseResumed = false,
    pauseRequested = false,
    pauseLockedOut = false,
    pauseClientSeq = 0,
    lastDisplayTimerT = {},
    lastGateOverlayKey = nil,
    eventGate = host.eventGate,
    lastRespawnStateRef = nil,
    lastRespawnNotifyRemain = nil,
    fallbackShopItems = nil,
    fallbackShopItemsHudRef = nil,
    shopStateSource = nil,
    states = states,
    ownedTree = nil,
    dock = nil,
    dockKey = nil,
  }
  internalsByHud[self] = d

  local combatHudSuppressedMemo = nil
  local respawnHudMemo = nil
  local mountDerived = StaticScope.new("HudStoreDerived", function(s)
    combatHudSuppressedMemo = s:call(spoke.Memo.new("CombatHudSuppressed", function(ms)
      local rs = ms:d(states.respawnState)
      local boardOpen = ms:d(states.leaderboardOpen)
      return is_suppressed(rs, boardOpen)
    end))
    respawnHudMemo = s:call(spoke.Memo.new("RespawnHudMemo", function(ms)
      ms:d(states.respawnHudRev)
      return RespawnHudMemo.build(ms:d(states.hudStats))
    end))
  end)

  local dock = host.dock or host.parentDock
  if dock and type(dock.call) == "function" then
    d.dock = dock
    d.dockKey = "hud_store_derived"
    d.ownedTree = nil
    dock:call(d.dockKey, mountDerived)
  else
    d.dock = nil
    d.dockKey = nil
    d.ownedTree = spoke.SpokeTree.spawn("HudStoreTree", mountDerived)
  end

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
    tutorial = make_readonly_copy_signal(states.tutorial),
  }
  return self
end

function HudController:destroy()
  local d = get_internal(self)
  if d == nil then
    return
  end
  reset_pause_holds(d)
  if d.ownedTree then
    local tree = d.ownedTree
    d.ownedTree = nil
    tree:dispose()
  end
  local dock = d.dock
  if dock and not dock.is_detached then
    local key = d.dockKey
    d.dockKey = nil
    if key ~= nil then
      pcall(dock.drop, dock, key)
    end
  end
  d.dock = nil
end

function HudController:set_local_user_id(userId)
  local d = get_internal(self)
  if userId == nil or userId == d.localUserId then
    return false
  end
  d.localUserId = userId
  if d.host then
    d.host.localUserId = userId
  end
  if d.tutorial ~= nil then
    d.tutorial = nil
    d.states.tutorial:set(nil)
  end
  reset_pause_holds(d)
  d.states.localUserId:set(userId)
  return true
end

function HudController:is_combat_hud_suppressed()
  local d = get_internal(self)
  return is_suppressed(d.respawnState, d.leaderboardOpen)
end

function HudController:set_leaderboard_open(isOpen)
  local d = get_internal(self)
  local nextOpen = (isOpen == true)
  if nextOpen == d.leaderboardOpen then
    return false
  end
  d.leaderboardOpen = nextOpen
  d.states.leaderboardOpen:set(nextOpen)
  return true
end

function HudController:on_state_message(payload, charAttrs, now)
  if type(payload) ~= "table" then
    return
  end
  local d = get_internal(self)
  if is_finite_number(now) then
    d.lastNow = now
  elseif is_finite_number(payload.serverTime) then
    d.lastNow = payload.serverTime
  end
  if is_finite_number(payload.serverTime) and payload.serverTime > (d.promptClock or 0) then
    d.promptClock = payload.serverTime
  end
  local hasMask = (type(charAttrs) == "table")
  local nextMask = nil
  if hasMask then
    local m = charAttrs[ATTR_MASK]
    nextMask = (type(m) == "number") and m or nil
  end

  if payload.kind == "hud_stats" then
    if is_stale_hud_stats(d.hudStats, payload) then
      return
    end
    if hasMask and is_char_attrs_stale(d, payload, charAttrs, d.localUserId) then
      nextMask = nil
    end
    if is_finite_number(payload.serverTime) then
      local sampledAt = payload.serverTime
      local rawInv = (type(payload.invulnerableRemain) == "number" and payload.invulnerableRemain > 0.0) and payload.invulnerableRemain or 0.0
      local rawProt = (type(payload.protectedRemain) == "number" and payload.protectedRemain > 0.0) and payload.protectedRemain or 0.0
      d.hudAuthInvulnerableEnd = rawInv > 0.0 and (sampledAt + rawInv) or 0.0
      d.hudAuthProtectedEnd = rawProt > 0.0 and (sampledAt + rawProt) or 0.0
      d.hasHudAuthDefense = true
    else
      d.hudAuthInvulnerableEnd = nil
      d.hudAuthProtectedEnd = nil
      d.hasHudAuthDefense = false
    end
    reconcile_defense_timers(d, payload, charAttrs, d.lastNow, d.localUserId)
    spoke.batch(apply_hud_stats_batch, d, payload, hasMask, nextMask)
  elseif payload.kind == "respawn_state" then
    local prevRs = d.respawnState
    if prevRs ~= nil and payload.lifeId ~= nil and prevRs.lifeId == payload.lifeId then
      if is_finite_number(payload.pauseStateSeq) and is_finite_number(prevRs.pauseStateSeq)
        and payload.pauseStateSeq < prevRs.pauseStateSeq
      then
        return
      end
      if is_finite_number(payload.pauseClientSeq) and payload.pauseClientSeq < (d.pauseClientSeq or 0) then
        return
      end
      if is_finite_number(payload.stateSeq) and is_finite_number(prevRs.stateSeq)
        and payload.stateSeq < prevRs.stateSeq
      then
        return
      end
    end
    local remain = math.max(0.0, payload.respawnRemain or 0.0)
    local isDead = payload.state == Config.PLAYER_STATE.DEAD
    local permStats = Stats.copy_stats(payload.permStats, Config.MAX_PERM_STEPS)
    local charms = Stats.clamp(payload.permRespawnCharmCount or 0, 0, Config.MAX_RESPAWN_CHARMS)
    local shopItems = payload.shopItems or Protocol.build_shop_items(permStats, charms, isDead)

    local nextRs = {
      kind = "respawn_state",
      serverTime = payload.serverTime,
      stateSeq = payload.stateSeq,
      visible = payload.visible == true,
      state = payload.state,
      respawnRemain = remain,
      respawnTotal = payload.respawnTotal or 0.0,
      displaySeconds = payload.displaySeconds or math.ceil(remain - 1e-9),
      respawnCount = payload.respawnCount or 0,
      killCount = payload.killCount,
      killStreak = payload.killStreak or 0,
      preDeathKillStreak = payload.preDeathKillStreak,
      permRespawnCharmCount = charms,
      permStats = permStats,
      preDeathStats = payload.preDeathStats,
      permCaps = payload.permCaps or Protocol.build_perm_caps(permStats, charms),
      shopItems = shopItems,
      isPaused = payload.isPaused == true,
      pauseRemain = payload.pauseRemain or 0.0,
      lifeId = payload.lifeId,
      pauseGoodsId = payload.pauseGoodsId,
      pauseToken = payload.pauseToken,
      pauseStateSeq = payload.pauseStateSeq,
      pauseClientSeq = payload.pauseClientSeq,
      detailGoodsId = payload.detailGoodsId,
      completedGoodsId = payload.completedGoodsId,
      closedDetailGoodsId = payload.closedDetailGoodsId,
      releasedGoodsId = payload.releasedGoodsId,
      releasedPauseToken = payload.releasedPauseToken,
      respawnPauseBudget = payload.respawnPauseBudget or 0.0,
      respawnPauseExhausted = payload.respawnPauseExhausted == true,
      canAutoRespawn = payload.canAutoRespawn == true,
      lastMode = payload.lastMode,
    }
    d.lastStepTime = payload.serverTime
    if is_finite_number(payload.serverTime) then
      d.lastNow = payload.serverTime
    end
    spoke.batch(apply_respawn_state_batch, d, nextRs, hasMask, nextMask)
  elseif payload.kind == "leader_state" then
    if hasMask then
      d.bladeMask = nextMask
      d.states.bladeMask:set(nextMask)
    end
    d.leaderState = payload.leader
    d.states.leaderState:set(payload.leader)
  elseif payload.kind == "room_leaderboards" then
    local boardPayload = Protocol.parse_room_leaderboards_payload(payload)
    if not boardPayload then
      return
    end
    spoke.batch(apply_room_leaderboards_batch, d, boardPayload, hasMask, nextMask)
  elseif payload.kind == "tutorial_progress" then
    d.tutorial = deep_copy_table(payload)
    d.states.tutorial:set(deep_copy_table(payload))
  elseif hasMask then
    d.bladeMask = nextMask
    d.states.bladeMask:set(nextMask)
  end
end

function HudController:on_fx_message(payload, now)
  local d = get_internal(self)
  if is_finite_number(now) then
    d.lastNow = now
  end
  local events = Protocol.parse_fx_envelope(payload)
  if not events then
    return
  end

  local host = d.host
  local localId = d.localUserId
  if localId == nil and host then
    localId = host.localUserId
  end
  local currentNow = d.lastNow

  if host and host.on_fx_batch then
    host.on_fx_batch(events, localId, currentNow)
  end
end

function HudController:request_use_held_item(dir)
  local d = get_internal(self)
  local host = d.host
  local s = d.hudStats
  if not s or not s.heldItem or s.heldItem == "" then
    return false, "no_held_item"
  end
  if s.state == Config.PLAYER_STATE.DEAD then
    emit_disabled_action_tip(host, "dead")
    return false, "dead"
  end
  if s.isStunned or (s.stunRemain or 0.0) > 0.0 then
    emit_disabled_action_tip(host, "stunned")
    return false, "stunned"
  end

  local aimDir = dir
  if not aimDir and host and host.get_aim_direction then
    aimDir = host.get_aim_direction()
  end
  emit_send_intent(host, {
    kind = Config.INTENT_KIND.USE_HELD_ITEM,
    dir = aimDir,
  })
  return true, nil
end

-- 通用刀阵主动释放内部入口：统一裁决扩张与收刀防御；不乐观改冷却，完全以服务端 HUD 为准
local function request_blade_skill_internal(self, skillId)
  local d = get_internal(self)
  local id = skillId or Config.BLADE_SKILL.EXPAND
  local s = d.hudStats
  if s and (id == Config.BLADE_SKILL.EXPAND or id == Config.BLADE_SKILL.DEFENSE) then
    local canUse, reason
    if id == Config.BLADE_SKILL.EXPAND then
      canUse, reason = s.canUseExpand, s.expandDisabledReason
    else
      canUse, reason = s.canUseDefense, s.defenseDisabledReason
    end
    if canUse == nil then
      canUse, reason = BladeSkillMath.can_cast_from_status(s, id)
    end
    if canUse == false then
      emit_disabled_action_tip(d.host, id .. "_" .. tostring(reason or "disabled"))
      return false, reason or "disabled"
    end
  end
  emit_send_intent(d.host, {
    kind = Config.INTENT_KIND.USE_BLADE_SKILL,
    skillId = id,
  })
  return true, nil
end

function HudController:request_use_blade_expand()
  return request_blade_skill_internal(self, Config.BLADE_SKILL.EXPAND)
end

function HudController:request_use_blade_defense()
  return request_blade_skill_internal(self, Config.BLADE_SKILL.DEFENSE)
end

function HudController:request_buy_shop_item(goodsId)
  local d = get_internal(self)
  local host = d.host
  local item = find_shop_item(d, goodsId)
  if not item then
    return false, "unknown_goods"
  end
  if item.disabled then
    local reason = item.capped and "capped" or "disabled"
    emit_disabled_action_tip(host, reason)
    return false, reason
  end

  local promptClock = d.promptClock or 0
  local lastPromptAt = d.lastPromptByGoods[goodsId]
  if lastPromptAt ~= nil and (promptClock - lastPromptAt) < PURCHASE_PROMPT_DEBOUNCE_SECONDS then
    return false, "purchase_debounce"
  end

  d.manualPauseResumed = false
  if is_dead_visible(d) and not d.pauseLockedOut then
    d.paymentGoods[goodsId] = true
    d.pauseHolds.payment = true
    if d.pauseRequested then
      send_payment_hold_add(d, goodsId)
    else
      ensure_pause_for_holds(d, goodsId, "payment")
    end
  else
    send_payment_hold_add(d, goodsId)
  end
  d.lastPromptByGoods[goodsId] = promptClock
  emit_prompt_goods(host, goodsId)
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

function HudController:on_detail_goods_changed(goodsId)
  local d = get_internal(self)
  if goodsId ~= nil then
    local prevGoodsId = d.detailGoodsId
    d.manualPauseResumed = false
    d.detailGoodsId = goodsId
    if prevGoodsId ~= nil and prevGoodsId ~= goodsId and d.paymentGoods then
      d.paymentGoods[prevGoodsId] = nil
    end
    sync_pause_hold_flags(d)
    if not ensure_pause_for_holds(d, goodsId, "detail")
      and (d.pauseRequested or (prevGoodsId ~= nil and prevGoodsId ~= goodsId))
    then
      send_detail_hold_sync(d, prevGoodsId ~= goodsId and prevGoodsId or nil)
    end
    return true
  end
  local prevDetailGoodsId = d.detailGoodsId
  d.detailGoodsId = nil
  sync_pause_hold_flags(d)
  if has_pause_hold(d) then
    send_detail_hold_sync(d)
    return false
  end
  if is_dead_visible(d) and (d.pauseRequested or prevDetailGoodsId ~= nil) then
    emit_send_intent(d.host, {
      kind = Config.INTENT_KIND.CANCEL_RESPAWN_PAUSE,
      holdType = "detail",
      goodsId = prevDetailGoodsId,
      lifeId = d.respawnState and d.respawnState.lifeId or nil,
      clientSeq = next_pause_client_seq(d),
    })
  end
  d.pauseRequested = false
  d.pauseGoodsId = nil
  d.pauseToken = nil
  return false
end

function HudController:cancel_paid_respawn()
  local d = get_internal(self)
  local hadActivity = has_pause_hold(d) or d.pauseRequested
  d.manualPauseResumed = true
  d.pauseHolds.detail = false
  d.pauseHolds.payment = false
  d.detailGoodsId = nil
  clear_payment_goods(d)
  d.lastPromptByGoods = {}
  if (hadActivity or is_dead_visible(d)) and is_dead_visible(d) then
    emit_send_intent(d.host, {
      kind = Config.INTENT_KIND.CANCEL_RESPAWN_PAUSE,
      holdType = "all",
      lifeId = d.respawnState and d.respawnState.lifeId or nil,
      clientSeq = next_pause_client_seq(d),
    })
  end
  d.pauseRequested = false
  d.pauseGoodsId = nil
  d.pauseToken = nil
  return hadActivity
end

function HudController:request_skip_tutorial()
  local d = get_internal(self)
  local tutorial = d.tutorial
  if not (tutorial and tutorial.active == true) then
    return false, "tutorial_not_active"
  end
  emit_send_intent(d.host, {
    kind = Config.INTENT_KIND.SKIP_TUTORIAL,
  })
  return true, nil
end

function HudController:request_relearn_tutorial()
  local d = get_internal(self)
  emit_send_intent(d.host, {
    kind = Config.INTENT_KIND.RELEARN_TUTORIAL,
  })
  return true, nil
end

function HudController:step(dt)
  if not is_finite_number(dt) or dt <= 0.0 then
    return
  end
  local d = get_internal(self)
  local oldTempSpeed = Stats.has_temp_speed_mod(d.hudStats)
  local hudTimerChanged, respawnChanged = step_timers_internal(d, dt)
  local shopFieldsChanged = (Stats.has_temp_speed_mod(d.hudStats) ~= oldTempSpeed)
  if hudTimerChanged or respawnChanged or shopFieldsChanged then
    spoke.batch(apply_step_batch, d, hudTimerChanged, respawnChanged, shopFieldsChanged)
  end
end

function HudController:step_time(now)
  if not is_finite_number(now) then
    return
  end
  local d = get_internal(self)
  d.lastNow = now
  local prev = d.lastStepTime
  d.lastStepTime = now
  if prev ~= nil and now > prev then
    self:step(now - prev)
  end
end

function HudController:step_frame(now, dt, charAttrs, localUserId)
  local d = get_internal(self)
  local uidChanged = (localUserId ~= nil and localUserId ~= d.localUserId)
  local effUid = localUserId ~= nil and localUserId or d.localUserId
  if uidChanged and d.tutorial ~= nil then
    d.tutorial = nil
    d.states.tutorial:set(nil)
  end
  if uidChanged then
    reset_pause_holds(d)
  end

  local validNow = is_finite_number(now)
  if validNow then
    d.lastNow = now
  end

  local stepDt = nil
  if validNow then
    local prev = d.lastStepTime
    d.lastStepTime = now
    if prev ~= nil and now > prev then
      stepDt = now - prev
    end
  elseif is_finite_number(dt) and dt > 0.0 then
    stepDt = dt
  end

  local oldTempSpeed = Stats.has_temp_speed_mod(d.hudStats)
  local maskChanged = false
  local nextMask = d.bladeMask
  if type(charAttrs) == "table" then
    local m = charAttrs[ATTR_MASK]
    nextMask = (type(m) == "number") and m or nil
    if is_char_attrs_stale(d, d.hudStats, charAttrs, effUid) then
      nextMask = nil
    end
    maskChanged = (nextMask ~= d.bladeMask)
    d.bladeMask = nextMask
    local attrDt = (is_finite_number(dt) and dt > 0.0) and dt or stepDt
    sync_live_end_attrs(d, validNow and now or nil, attrDt, charAttrs, effUid)
  else
    d.hasLiveEndAttrs = false
  end

  local hudTimerChanged, respawnChanged = false, false
  if stepDt ~= nil then
    hudTimerChanged, respawnChanged = step_timers_internal(d, stepDt, validNow and d.hasHudAuthDefense)
  end
  reconcile_defense_timers(d, d.hudStats, charAttrs, validNow and now or nil, effUid)
  local expandAvailChanged = refresh_skill_availability(d.hudStats)

  local shopFieldsChanged = (Stats.has_temp_speed_mod(d.hudStats) ~= oldTempSpeed)
  local timerChanged = hudTimerChanged or expandAvailChanged or has_display_timer_changed(d, d.hudStats, d.lastNow, effUid)
  local hasSignalUpdate = uidChanged or maskChanged or timerChanged or respawnChanged or shopFieldsChanged
  if hasSignalUpdate then
    spoke.batch(
      apply_step_frame_batch,
      d,
      uidChanged,
      localUserId,
      maskChanged,
      nextMask,
      timerChanged,
      respawnChanged,
      shopFieldsChanged
    )
  end

  return uidChanged or (d.hudStats ~= nil and (maskChanged or timerChanged or shopFieldsChanged)) or respawnChanged
end

return HudController
