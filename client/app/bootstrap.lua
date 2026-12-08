-- ============================================================================
-- 客户端装配与会话生命周期入口
-- 职责：
--   1. 装配 SeWorldAdapter / BladeRenderer / FxPlayer / HudController 与模块化 UI 视图；
--   2. 通过 SpokeTree 专管引擎事件连接（FrameUpdate / RemoteEvent / InputBegan）与子系统 LIFO teardown；
--   3. 直接驱动各 View:Update*（带面板级异常隔离与重入保护），提供 Init.Init / Init.start / Init.Destroy。
-- ============================================================================

local Config = require("common.kernel.api").Config
local GmProtocol = require("common.protocol.api").GmProtocol
local SeWorldAdapter = require("client.world_fx.api").SeWorldAdapter
local BladeRenderer = require("client.world_fx.api").BladeRenderer
local FxPlayer = require("client.world_fx.api").FxPlayer
local HudController = require("client.hud.api").HudController
local UiHudView = require("client.hud.api").UiHudView
local UiRespawnShopView = require("client.menus.api").UiRespawnShopView
local UiLeaderboardView = require("client.menus.api").UiLeaderboardView
local UiGmPanel = require("client.devtools.gm.api").UiGmPanel
local spoke = require("common.packages.spoke.api")

local Init = {}

local GM_EVENT_NAME = (Config.EVENTS and Config.EVENTS.GM) or "Blade100_GM"
local ATTR_MASK = Config.ATTRS.MASK
local ATTR_SHIELD_END = Config.ATTRS.SHIELD_END
local ATTR_STUN_END = Config.ATTRS.STUN_END
local ATTR_SLOW_END = Config.ATTRS.SLOW_END
local ATTR_REFORGE_END = Config.ATTRS.REFORGE_END

local EMPTY_ATTRS = {}

local get_env = SeWorldAdapter.get_env
local safe_get = SeWorldAdapter.safe_get
local get_service_safe = SeWorldAdapter.get_service_safe
local get_eui_manager = SeWorldAdapter.get_eui_manager
local get_eui_root = SeWorldAdapter.get_eui_root
local get_viewport_size = SeWorldAdapter.get_viewport_size
local is_object_like = SeWorldAdapter.is_object_like
local disconnect_handle = SeWorldAdapter.disconnect_handle
local make_show_tips_fn = SeWorldAdapter.make_show_tips_fn
local resolve_is_studio = SeWorldAdapter.resolve_is_studio

local _activeSession = nil

local function timer_tenths(v)
  if type(v) ~= "number" or v <= 1e-9 then
    return 0
  end
  return math.ceil(v * 10.0 - 1e-9)
end

local function own_handle_in_epoch(s, conn)
  if conn == nil then
    return nil
  end
  local cleaned = false
  s:on_cleanup(function()
    if not cleaned then
      cleaned = true
      disconnect_handle(conn)
    end
  end)
  return conn
end

local function connect_signal_in_epoch(s, sig, fn)
  if not sig or not sig.Connect then
    return nil
  end
  local okConn, conn = pcall(sig.Connect, sig, fn)
  if okConn and conn ~= nil then
    return own_handle_in_epoch(s, conn)
  end
  return nil
end

local function report_panel_error(logger, panelName, err)
  if logger and type(logger.error) == "function" then
    pcall(logger.error, logger, string.format("[Blade100:%s] %s", tostring(panelName), tostring(err)))
  end
end

-- ============================================================================
-- 模块化运行时 UI 桥接（直调 View:Update* + 面板级异常隔离 + 重入保护）
-- ============================================================================
local function make_modular_ui_bridge(e, rootNode, clientHost, opts, isStudio)
  local g = e.game
  local World = get_service_safe(g, "World")
  local Players = get_service_safe(g, "Players")
  local localPlayer = safe_get(Players, "LocalPlayer")
  local localUserId = safe_get(localPlayer, "UserId")
    or (clientHost and ((clientHost.get_local_user_id and clientHost.get_local_user_id()) or clientHost.localUserId))
  local euiManager = get_eui_manager(e)
  local intentEvent = e.RemoteEvent and e.RemoteEvent.New(Config.EVENTS.INTENT) or nil
  local rawShowTips = make_show_tips_fn(e)
  local logger = opts and opts.logger or nil

  local hudView = UiHudView.new()
  local respawnView = UiRespawnShopView.new()
  local leaderboardView = UiLeaderboardView.new()
  local gmView = nil
  local uiHost = nil
  local bridgeDisposed = false

  local stateBox = {
    hud = nil,
    useItemFn = nil,
    hasLiveEndAttrs = false,
    lastAppliedMask = nil,
    lastShieldT = nil,
    lastStunT = nil,
    lastSlowT = nil,
    lastReforgeT = nil,
    lastHudStatsRef = nil,
    lastNow = nil,
  }

  local function safe_view_call(panelName, fn, ...)
    if bridgeDisposed or not fn then
      return false
    end
    local ok, err = pcall(fn, ...)
    if not ok then
      report_panel_error(logger, panelName, err)
    end
    return ok
  end

  local function read_local_attrs()
    local attrs = EMPTY_ATTRS
    if clientHost and clientHost.get_local_char_attrs then
      attrs = clientHost.get_local_char_attrs() or EMPTY_ATTRS
    end
    if localUserId == nil and clientHost and clientHost.get_local_user_id then
      local uid = clientHost.get_local_user_id()
      if uid ~= nil then
        localUserId = uid
        hudView:SetLocalUserId(uid)
        if uiHost then
          uiHost.localUserId = uid
        end
      end
    end
    return attrs
  end

  local function read_now()
    if clientHost and clientHost.get_server_time then
      local ok, t = pcall(clientHost.get_server_time)
      if ok and type(t) == "number" then
        stateBox.lastNow = t
        return t
      end
    end
    return stateBox.lastNow
  end

  local function read_local_mask()
    local attrs = read_local_attrs()
    local m = attrs[ATTR_MASK]
    if type(m) == "number" then
      return m
    end
    return nil
  end

  local function record_hud_snapshot(hudStats, bMask)
    stateBox.lastAppliedMask = bMask
    stateBox.lastShieldT = timer_tenths(hudStats.shieldRemain)
    stateBox.lastStunT = timer_tenths(hudStats.stunRemain)
    stateBox.lastSlowT = timer_tenths(hudStats.slowRemain)
    stateBox.lastReforgeT = timer_tenths(hudStats.reforgeRemain)
    stateBox.lastHudStatsRef = hudStats
  end

  local function push_hud_display(hudStats, bMask, now)
    if not hudStats or bridgeDisposed then
      return
    end
    record_hud_snapshot(hudStats, bMask)
    safe_view_call("HudView", hudView.UpdateHud, hudView, hudStats, bMask, now)
    if bridgeDisposed then
      return
    end
    if gmView then
      safe_view_call("GmPanel", gmView.UpdateState, gmView, hudStats)
    end
  end

  local vw, vh = get_viewport_size(e)

  local function on_use_held_item_click()
    if stateBox.useItemFn then
      stateBox.useItemFn()
    elseif stateBox.hud then
      local ok, reason = stateBox.hud:request_use_held_item()
      if not ok then
        if reason == "dead" then
          rawShowTips("死亡状态无法使用道具", 1.2)
        elseif reason == "stunned" then
          rawShowTips("眩晕中无法释放道具", 1.2)
        end
      end
    end
  end

  local function on_open_leaderboards()
    if stateBox.hud then
      local boards = stateBox.hud:get_leaderboards()
      if boards then
        safe_view_call("LeaderboardView", leaderboardView.UpdateLeaderboards, leaderboardView, boards, localUserId)
      end
    end
    safe_view_call("LeaderboardView", leaderboardView.Open, leaderboardView, "kill")
  end

  local function on_buy_shop_item(goodsId)
    if not stateBox.hud then
      return
    end
    local ok, reason = stateBox.hud:request_buy_shop_item(goodsId)
    if not ok then
      if reason == "capped" then
        rawShowTips("已达购买上限，无法重复购买", 1.2)
      elseif reason == "disabled" then
        rawShowTips("当前状态不可购买", 1.2)
      end
    end
  end

  local function on_cancel_pause()
    if stateBox.hud then
      stateBox.hud:cancel_paid_respawn()
    end
  end

  local function on_select_tab(tabKey, meta)
    if (tabKey == "contribution" or tabKey == "coin") and meta and meta.fromHintButton then
      local platformMeta = Config.PLATFORM_BOARDS and Config.PLATFORM_BOARDS[tabKey]
      local label = (platformMeta and platformMeta.label) or (tabKey == "coin" and "投币榜" or "贡献榜")
      rawShowTips(string.format("%s由蛋仔平台原生入口托管展示", tostring(label)), 1.6)
    end
  end

  hudView:Init({
    world = World,
    rootNode = rootNode,
    euiManager = euiManager,
    sw = vw,
    sh = vh,
    Vector2 = e.Vector2,
    Vector4 = e.Vector4,
    Color = e.Color,
    Enums = e.Enums,
    onUseHeldItem = on_use_held_item_click,
    onOpenLeaderboards = on_open_leaderboards,
    showTipsFn = rawShowTips,
  })
  if localUserId ~= nil then
    hudView:SetLocalUserId(localUserId)
  end

  respawnView:Init({
    world = World,
    rootNode = rootNode,
    euiManager = euiManager,
    sw = vw,
    sh = vh,
    Vector2 = e.Vector2,
    Vector4 = e.Vector4,
    Color = e.Color,
    Enums = e.Enums,
    onBuyShopItem = on_buy_shop_item,
    onCancelPause = on_cancel_pause,
  })

  leaderboardView:Init({
    world = World,
    rootNode = rootNode,
    euiManager = euiManager,
    sw = vw,
    sh = vh,
    Vector2 = e.Vector2,
    Vector4 = e.Vector4,
    Color = e.Color,
    Enums = e.Enums,
    localUserId = localUserId,
    onSelectTab = on_select_tab,
  })

  if isStudio == true then
    local sendGmFn = opts and opts.sendGmCommand or nil
    if not sendGmFn and e.RemoteEvent then
      local gmEvent = e.RemoteEvent.New(GM_EVENT_NAME)
      if gmEvent and gmEvent.FireServer then
        sendGmFn = function(payload)
          gmEvent:FireServer(payload)
        end
      end
    end
    local candidateGm = UiGmPanel.new()
    local okGm = candidateGm:Init({
      world      = World,
      rootNode   = rootNode,
      euiManager = euiManager,
      sw         = vw,
      sh         = vh,
      Vector2    = e.Vector2,
      Vector4    = e.Vector4,
      Color      = e.Color,
      Enums      = e.Enums,
      isStudio   = true,
      onCommand  = sendGmFn,
    })
    if okGm then
      gmView = candidateGm
    end
  end

  uiHost = {
    localUserId = localUserId,
    externalHudTimers = false,
    has_live_hud_timers = function()
      return stateBox.hasLiveEndAttrs == true
    end,
    _bind_controller = function(hud, useItemFn)
      stateBox.hud = hud
      stateBox.useItemFn = useItemFn
    end,
    -- 模块化模式不设 uiHost.show_tips，确保所有 FX 统一经 on_fx_event 进入 HudView 分层节流通道
    update_hud = function(state)
      if not state or bridgeDisposed then
        return
      end
      local mask = read_local_mask()
      local now = read_now()
      push_hud_display(state, mask, now)
      if bridgeDisposed then
        return
      end
      -- 存活态 hud_stats 会由 HudController 紧接着调用 update_respawn_ui 隐藏面板，避免重复刷新
      if stateBox.hud then
        local rs = stateBox.hud:get_respawn_state()
        if rs and rs.visible and state.state ~= Config.PLAYER_STATE.ALIVE then
          safe_view_call("RespawnView", respawnView.UpdateRespawn, respawnView, rs, state)
        end
      end
    end,
    update_hud_timers = function(state)
      if not state or bridgeDisposed then
        return
      end
      push_hud_display(state, read_local_mask(), read_now())
    end,
    update_respawn_ui = function(state)
      if bridgeDisposed then
        return
      end
      local hs = stateBox.hud and stateBox.hud:get_hud_state() or nil
      safe_view_call("RespawnView", respawnView.UpdateRespawn, respawnView, state, hs)
    end,
    prompt_goods = function(goodsId)
      SeWorldAdapter.prompt_goods(e, goodsId)
    end,
    update_leader_arrow = function(spec)
      if bridgeDisposed then
        return
      end
      safe_view_call("HudView", hudView.UpdateLeaderArrow, hudView, spec)
    end,
    update_leader_state = function(leaderState)
      if bridgeDisposed then
        return
      end
      local boards = stateBox.hud and stateBox.hud:get_leaderboards() or nil
      safe_view_call("HudView", hudView.UpdateMiniBoard, hudView, leaderState, boards, localUserId)
    end,
    update_leaderboards = function(boardState)
      if bridgeDisposed then
        return
      end
      local leader = boardState and boardState.leader or nil
      safe_view_call("HudView", hudView.UpdateMiniBoard, hudView, leader, boardState, localUserId)
      if bridgeDisposed then
        return
      end
      if boardState ~= nil then
        safe_view_call("LeaderboardView", leaderboardView.UpdateLeaderboards, leaderboardView, boardState, localUserId)
      end
    end,
    on_fx_event = function(ev)
      if bridgeDisposed then
        return
      end
      safe_view_call("HudView", hudView.PushFxEvent, hudView, ev, localUserId, read_now())
    end,
    open_platform_board = function(boardKey, meta)
      if bridgeDisposed then
        return
      end
      if stateBox.hud then
        local boards = stateBox.hud:get_leaderboards()
        if boards then
          safe_view_call("LeaderboardView", leaderboardView.UpdateLeaderboards, leaderboardView, boards, localUserId)
        end
      end
      safe_view_call("LeaderboardView", leaderboardView.OpenTab, leaderboardView, boardKey)
      local label = (meta and meta.label) or (boardKey == "coin" and "投币榜" or "贡献榜")
      rawShowTips(string.format("%s由蛋仔平台原生入口托管展示", tostring(label)), 1.6)
    end,
    send_intent = function(payload)
      if intentEvent then
        intentEvent:FireServer(payload)
      end
    end,
  }

  local function sync_hud_display_if_dirty(hudStats, bMask, now)
    if not hudStats or bridgeDisposed then
      return
    end
    local shieldT = timer_tenths(hudStats.shieldRemain)
    local stunT = timer_tenths(hudStats.stunRemain)
    local slowT = timer_tenths(hudStats.slowRemain)
    local reforgeT = timer_tenths(hudStats.reforgeRemain)
    if bMask ~= stateBox.lastAppliedMask
      or shieldT ~= stateBox.lastShieldT
      or stunT ~= stateBox.lastStunT
      or slowT ~= stateBox.lastSlowT
      or reforgeT ~= stateBox.lastReforgeT
      or hudStats ~= stateBox.lastHudStatsRef then
      push_hud_display(hudStats, bMask, now)
    end
  end

  local function sync_frame(now, dt)
    if bridgeDisposed then
      return
    end
    if type(now) == "number" then
      stateBox.lastNow = now
    end

    local attrs = read_local_attrs()
    local bMask = attrs[ATTR_MASK]
    if type(bMask) ~= "number" then
      bMask = nil
    end

    local hud = stateBox.hud
    if hud then
      stateBox.hasLiveEndAttrs = hud:sync_live_timers(
        now,
        dt,
        attrs[ATTR_SHIELD_END],
        attrs[ATTR_STUN_END],
        attrs[ATTR_SLOW_END],
        attrs[ATTR_REFORGE_END]
      )
      if type(now) == "number" then
        hud:step_time(now)
      end
    else
      stateBox.hasLiveEndAttrs = (type(attrs[ATTR_SHIELD_END]) == "number")
        or (type(attrs[ATTR_STUN_END]) == "number")
        or (type(attrs[ATTR_SLOW_END]) == "number")
        or (type(attrs[ATTR_REFORGE_END]) == "number")
    end

    if not bridgeDisposed then
      sync_hud_display_if_dirty(hud and hud:get_hud_state() or nil, bMask, now)
    end
    if not bridgeDisposed then
      safe_view_call("HudView", hudView.Step, hudView, now, dt)
    end
  end

  local function destroy_views()
    if bridgeDisposed then
      return
    end
    bridgeDisposed = true
    pcall(function() hudView:Destroy() end)
    pcall(function() respawnView:Destroy() end)
    pcall(function() leaderboardView:Destroy() end)
    if gmView then
      pcall(function() gmView:Destroy() end)
    end
  end

  return {
    mode = "modular",
    uiHost = uiHost,
    views = {
      hud = hudView,
      respawn = respawnView,
      leaderboard = leaderboardView,
      gm = gmView,
    },
    sync_frame = sync_frame,
    destroy = destroy_views,
    rawShowTips = rawShowTips,
  }
end

local function make_se_ui_host(e, rootNode, clientHost, opts, isStudio)
  if not e or not e.game then
    return { mode = "noop", uiHost = {} }
  end
  local world = get_service_safe(e.game, "World")
  if not world or not world.CreateUnit or not rootNode then
    return { mode = "noop", uiHost = {} }
  end
  return make_modular_ui_bridge(e, rootNode, clientHost, opts, isStudio)
end

local function disable_native_actions(disableFn, e, isCustom)
  -- 保留原生 RollButton（默认滚动技能），仅隐藏扑飞/举起/战斗按钮
  disableFn("RushButton")
  disableFn("LiftButton")
  local hasBattle = e and e.Enums and e.Enums.CoreGuiType and e.Enums.CoreGuiType.BattleButton ~= nil
  if not isCustom or hasBattle then
    disableFn("BattleButton")
  end
end

local function own_session_handle(dock, key, handle)
  if dock == nil or handle == nil then
    return nil
  end
  dock:call(key, spoke.Effect.new("SessionHandle:" .. key, function(s)
    own_handle_in_epoch(s, handle)
  end))
  return handle
end

local function track_remote_result(dock, res)
  if dock == nil or not is_object_like(res) then
    return
  end
  local okDisc, hasDisc = pcall(function()
    return res.Disconnect or res.disconnect
  end)
  if okDisc and hasDisc then
    own_session_handle(dock, "remote_res:0", res)
    return
  end
  if type(res) == "table" then
    for i, item in ipairs(res) do
      own_session_handle(dock, "remote_res:" .. tostring(i), item)
    end
  end
end

local function mount_session(opts)
  opts = opts or {}
  local e = get_env(opts.env)
  local isStudio = resolve_is_studio(opts, e)
  local treeServices = (opts.logger ~= nil) and { logger = opts.logger } or nil

  local sessionDisposed = false
  local sessionConnDock = nil
  local ownedClientHostRef = nil
  local fxPlayerRef = nil
  local uiBridgeRef = nil

  local sessionTree = spoke.SpokeTree.spawn("ClientSessionTree", spoke.Effect.new("ClientSessionRoot", function(s)
    -- 先注册子系统 teardown，再建 sessionConnDock；LIFO 释放时确保先断开所有外部信号再清理子系统
    s:on_cleanup(function()
      sessionDisposed = true
      if ownedClientHostRef and ownedClientHostRef.destroy then
        pcall(ownedClientHostRef.destroy)
      end
      if fxPlayerRef and fxPlayerRef.destroy then
        pcall(fxPlayerRef.destroy, fxPlayerRef)
      end
      if uiBridgeRef and uiBridgeRef.destroy then
        pcall(uiBridgeRef.destroy)
      end
    end)
    sessionConnDock = s:dock("SessionConns")
  end), treeServices)

  local isCustomDisable = (opts.disableCoreGui ~= nil)
  local disableFn = opts.disableCoreGui
  if not disableFn then
    local StarterGui = get_service_safe(e.game, "StarterGui")
    disableFn = function(name)
      local ct = e.Enums and e.Enums.CoreGuiType and e.Enums.CoreGuiType[name]
      if ct ~= nil and StarterGui and StarterGui.SetCoreGuiEnabled then
        pcall(StarterGui.SetCoreGuiEnabled, StarterGui, ct, false)
      end
    end
  end
  disable_native_actions(disableFn, e, isCustomDisable)

  local ownsClientHost = (opts.clientHost == nil)
  local clientHost = opts.clientHost or SeWorldAdapter.new(e, isStudio, treeServices, spoke)
  if ownsClientHost then
    ownedClientHostRef = clientHost
  end
  local rootNode = opts.rootNode or get_eui_root(e)

  local uiBridge = nil
  local uiHost = opts.uiHost
  if not uiHost then
    uiBridge = make_se_ui_host(e, rootNode, clientHost, opts, isStudio)
    uiBridgeRef = uiBridge
    uiHost = uiBridge.uiHost
  end
  if opts.sendIntent then
    uiHost.send_intent = opts.sendIntent
  end

  local fxPlayer = nil
  if opts.fxHost or (e and e.game) then
    fxPlayer = FxPlayer.new(opts.fxHost or FxPlayer.create_se_host(e, clientHost))
    fxPlayerRef = fxPlayer
  end
  local renderer = nil
  local prevCombatFx = uiHost.on_combat_fx
  uiHost.on_combat_fx = function(ev)
    if prevCombatFx then
      prevCombatFx(ev)
    end
    local now = clientHost.get_server_time and clientHost.get_server_time() or nil
    if renderer then
      renderer:on_combat_fx(ev, now)
    end
    if fxPlayer then
      fxPlayer:handle_event(ev)
    end
  end

  local hud = HudController.new(uiHost)
  renderer = BladeRenderer.new(clientHost, {
    getLeaderState = function()
      return hud:get_leader_state()
    end,
    onLeaderArrow = function(spec)
      hud:set_leader_arrow(spec)
    end,
  })

  local rawShowTips = (uiBridge and uiBridge.rawShowTips) or make_show_tips_fn(e)
  local isModular = (uiBridge and uiBridge.mode == "modular") == true
  local gmView = (isStudio and isModular and uiBridge and uiBridge.views and uiBridge.views.gm) or nil

  local useItemFn = function(dir)
    local ok, reason = hud:request_use_held_item(dir)
    if not ok and isModular then
      if reason == "dead" then
        rawShowTips("死亡状态无法使用道具", 1.2)
      elseif reason == "stunned" then
        rawShowTips("眩晕中无法释放道具", 1.2)
      end
    end
    return ok, reason
  end

  if uiHost._bind_controller then
    uiHost._bind_controller(hud, useItemFn)
  end

  if opts.bindUseItem then
    own_session_handle(sessionConnDock, "use_item_custom", opts.bindUseItem(useItemFn))
    if isStudio and gmView and e.game and e.Enums and e.Enums.KeyCode and e.Enums.KeyCode.G ~= nil then
      local uis = get_service_safe(e.game, "UserInputService")
      if uis and uis.InputBegan and uis.InputBegan.Connect and sessionConnDock ~= nil then
        sessionConnDock:call("input_gm_toggle", spoke.Effect.new("InputGmToggleWatcher", function(s)
          connect_signal_in_epoch(s, uis.InputBegan, function(inputObj, processed)
            if not sessionDisposed and not processed and isStudio and inputObj and inputObj.KeyCode == e.Enums.KeyCode.G then
              gmView:ToggleExpanded()
            end
          end)
        end))
      end
    end
  elseif e.game and e.Enums and e.Enums.KeyCode then
    local uis = get_service_safe(e.game, "UserInputService")
    if uis and uis.InputBegan and uis.InputBegan.Connect and sessionConnDock ~= nil then
      sessionConnDock:call("input_began", spoke.Effect.new("InputBeganWatcher", function(s)
        connect_signal_in_epoch(s, uis.InputBegan, function(inputObj, processed)
          if sessionDisposed then
            return
          end
          if not processed and inputObj and inputObj.KeyCode == e.Enums.KeyCode.E then
            useItemFn()
          elseif not processed and isStudio and gmView and e.Enums.KeyCode.G ~= nil and inputObj and inputObj.KeyCode == e.Enums.KeyCode.G then
            gmView:ToggleExpanded()
          end
        end)
      end))
    end
  end

  local bindRemoteFn = opts.bindRemoteEvents
  if not bindRemoteFn and e.RemoteEvent then
    bindRemoteFn = function(onState, onFx)
      local stateEv = e.RemoteEvent.New(Config.EVENTS.STATE)
      if stateEv and stateEv.OnClientEvent and stateEv.OnClientEvent.Connect and sessionConnDock ~= nil then
        sessionConnDock:call("remote_state", spoke.Effect.new("RemoteStateWatcher", function(s)
          connect_signal_in_epoch(s, stateEv.OnClientEvent, onState)
        end))
      end
      local fxEv = e.RemoteEvent.New(Config.EVENTS.FX)
      if fxEv and fxEv.OnClientEvent and fxEv.OnClientEvent.Connect and sessionConnDock ~= nil then
        sessionConnDock:call("remote_fx", spoke.Effect.new("RemoteFxWatcher", function(s)
          connect_signal_in_epoch(s, fxEv.OnClientEvent, onFx)
        end))
      end
    end
  end
  if bindRemoteFn then
    local remoteRes = bindRemoteFn(
      function(payload)
        if isStudio and GmProtocol.is_ack(payload) then
          if gmView then
            gmView:OnAck(payload)
          end
          if payload.ok == false then
            local tipMsg = GmProtocol.format_ack_error(payload.reason)
            rawShowTips(tipMsg, 1.5)
          end
          return
        end
        hud:on_state_message(payload)
      end,
      function(payload)
        hud:on_fx_message(payload)
      end
    )
    track_remote_result(sessionConnDock, remoteRes)
  end

  local lastFrameTime = nil
  local bindFn = opts.bindFrameUpdate
  if not bindFn then
    local RunService = get_service_safe(e.game, "RunService")
    bindFn = function(fn)
      if RunService and RunService.FrameUpdate and RunService.FrameUpdate.Connect then
        return RunService.FrameUpdate:Connect(fn)
      end
      return nil
    end
  end
  local frameConn = bindFn(function()
    local now = clientHost.get_server_time and clientHost.get_server_time() or nil
    if fxPlayer and type(now) == "number" then
      fxPlayer:begin_frame(now)
    end
    renderer:on_frame()
    local dt = nil
    if type(now) == "number" then
      if lastFrameTime ~= nil and now > lastFrameTime then
        dt = now - lastFrameTime
      end
      lastFrameTime = now
    end
    if uiBridge and uiBridge.sync_frame then
      uiBridge.sync_frame(now, dt)
    elseif type(now) == "number" then
      hud:step_time(now)
    end
  end)
  own_session_handle(sessionConnDock, "frame_update", frameConn)

  -- 对外会话句柄（BladeRenderer 内部已通过构造注入回调解耦，零 self.hud 读取）
  renderer.hud = hud
  renderer.fxPlayer = fxPlayer
  renderer.destroy = function()
    Init.Destroy()
  end
  if uiBridge and uiBridge.views then
    renderer.views = uiBridge.views
  end
  renderer.uiMode = uiBridge and uiBridge.mode or "custom"
  renderer._trees = {
    session = sessionTree,
    clientHost = clientHost._tree,
  }

  _activeSession = {
    rootNode = rootNode,
    envGame = e and e.game or nil,
    clientHost = opts.clientHost,
    ownedClientHost = ownsClientHost and clientHost or nil,
    usesDefaultClientHost = (opts.clientHost == nil),
    uiHostArg = opts.uiHost,
    isStudio = isStudio,
    sessionTree = sessionTree,
    markDisposed = function()
      sessionDisposed = true
    end,
    uiBridge = uiBridge,
    fxPlayer = fxPlayer,
    renderer = renderer,
  }

  return renderer
end

---安全销毁当前客户端渲染/UI 会话并断开全部信号连接
function Init.Destroy()
  local session = _activeSession
  _activeSession = nil
  if not session then
    return
  end
  if session.markDisposed then
    session.markDisposed()
  end
  if session.sessionTree then
    session.sessionTree:dispose()
  end
end

---标准化幂等挂载：同 rootNode 与同 clientHost 时直接复用已挂载实例，否则先销毁旧会话后重建
function Init.Init(opts)
  opts = opts or {}
  local e = get_env(opts.env)
  local rootNode = opts.rootNode or get_eui_root(e)
  local isStudio = resolve_is_studio(opts, e)

  if _activeSession then
    local sameRoot = (_activeSession.rootNode == rootNode)
      and (rootNode ~= nil or _activeSession.envGame == (e and e.game or nil))
    local sameClient = (opts.clientHost == nil and _activeSession.usesDefaultClientHost and _activeSession.envGame == (e and e.game or nil))
      or (opts.clientHost ~= nil and _activeSession.clientHost == opts.clientHost)
    local sameUiHost = (_activeSession.uiHostArg == opts.uiHost)
    local sameStudio = (_activeSession.isStudio == isStudio)
    if sameRoot and sameClient and sameUiHost and sameStudio then
      return _activeSession.renderer
    end
  end

  Init.Destroy()
  return mount_session(opts)
end

---启动客户端渲染、HUD 控制与原生动作按钮隐藏（每次调用清理上一轮遗留会话并按新 opts 构建独立上下文）
function Init.start(opts)
  Init.Destroy()
  return mount_session(opts or {})
end

return Init
