local Config = require("common.kernel.api").Config
local ProtocolApi = require("common.protocol.api")
local GmProtocol = ProtocolApi.GmProtocol
local PresentationRules = ProtocolApi.PresentationRules
local UiLayout = require("client.ui_kit.api").UiLayout
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives
local WorldAdapter = require("client.world_fx.api").WorldAdapter
local BladeRenderer = require("client.world_fx.api").BladeRenderer
local FxPlayer = require("client.world_fx.api").FxPlayer
local LeaderTracker = require("client.world_fx.api").LeaderTracker
local HudController = require("client.hud.api").HudController
local UiHudView = require("client.hud.api").UiHudView
local UiRespawnShopView = require("client.menus.api").UiRespawnShopView
local UiLeaderboardView = require("client.menus.api").UiLeaderboardView
local UiGmPanel = require("client.devtools.gm.api").UiGmPanel
local PlatformHost = require("client.app.platform_host")
local spoke = require("common.packages.spoke.api")

local Init = {}

local GM_EVENT_NAME = (Config.EVENTS and Config.EVENTS.GM) or "Blade100_GM"
local EMPTY_ATTRS = {}
local RELAYOUT_MIN_DELTA_PX = 2.0

local get_env = PlatformHost.get_env
local get_world_service = PlatformHost.get_world_service
local get_local_user_id = PlatformHost.get_local_user_id
local get_eui_manager = PlatformHost.get_eui_manager
local get_eui_root = PlatformHost.get_eui_root
local poll_viewport_size = PlatformHost.poll_viewport_size
local get_viewport_size = PlatformHost.get_viewport_size
local collect_disconnectable_handles = PlatformHost.collect_disconnectable_handles
local disconnect_handle = PlatformHost.disconnect_handle
local make_disable_core_gui_fn = PlatformHost.make_disable_core_gui_fn
local get_input_began_signal = PlatformHost.get_input_began_signal
local make_bind_frame_update_fn = PlatformHost.make_bind_frame_update_fn
local make_show_tips_fn = PlatformHost.make_show_tips_fn
local make_goods_quote_fn = PlatformHost.make_goods_quote_fn
local prompt_goods = PlatformHost.prompt_goods
local resolve_is_studio = PlatformHost.resolve_is_studio
local play_cloud_music = PlatformHost.play_cloud_music
local resume_map_music = PlatformHost.resume_map_music

local _activeSession = nil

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

local function new_static_dock(name)
  local dock = spoke.Dock.new(name)
  dock._auto_arm_tick_after_init = false
  return dock
end

local function make_tracking_world(world, createdNodes)
  return {
    CreateUnit = function(_, className, desc)
      local unit = EuiPrimitives.create_unit(world, className, desc)
      if unit ~= nil then
        createdNodes[#createdNodes + 1] = unit
      end
      return unit
    end,
  }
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

local function mount_modular_panels(e, rootNode, hud, opts, isStudio, uiPanelsDock, isSessionDisposed, actions)
  local World = get_world_service(e)
  if not World or not World.CreateUnit or not rootNode then
    return nil
  end

  local signals = hud.signals
  local localUserId = signals.localUserId:now()
  local euiManager = get_eui_manager(e)
  local injectedShowTips = opts and opts.showTips or nil
  local rawShowTips = injectedShowTips or make_show_tips_fn(e)
  local logger = opts and opts.logger or nil

  local hudView = UiHudView.new()
  local respawnView = UiRespawnShopView.new()
  local leaderboardView = UiLeaderboardView.new()
  local gmView = nil
  local panelAlive = true
  local panelScope = nil

  local function is_panel_alive()
    return panelAlive
      and not (isSessionDisposed and isSessionDisposed())
      and panelScope ~= nil
      and not panelScope.is_detached
  end

  local function safe_view_call(panelName, fn, ...)
    if not is_panel_alive() or not fn then
      return false
    end
    local ok, err = pcall(fn, ...)
    if not ok then
      report_panel_error(logger, panelName, err)
    end
    return ok
  end

  local vw, vh = get_viewport_size(e)
  local initialLayout = UiLayout.Compute(vw, vh)
  local viewportLayoutState = spoke.State.new("ViewportLayoutState", initialLayout)

  local function dispatch_view_layout(panelName, view, layout, ...)
    if view and type(view.ApplyLayout) == "function" then
      safe_view_call(panelName, view.ApplyLayout, view, layout, ...)
    end
  end

  local function sync_viewport_relayout(frameUiW, frameUiH, frameSampled)
    if not is_panel_alive() then
      return false
    end
    -- 帧首世界投影快照已统一读取设备分辨率，本帧布局同步直接复用，避免重复查询。
    local nw, nh = frameUiW, frameUiH
    if not frameSampled and (not nw or not nh) then
      nw, nh = poll_viewport_size(e)
    end
    if not nw or not nh then
      return false
    end
    local currentLayout = viewportLayoutState:now()
    if currentLayout
      and math.abs(nw - currentLayout.sw) < RELAYOUT_MIN_DELTA_PX
      and math.abs(nh - currentLayout.sh) < RELAYOUT_MIN_DELTA_PX then
      return false
    end
    viewportLayoutState:set(UiLayout.Compute(nw, nh))
    return true
  end

  local createdNodes = {}
  local trackingWorld = make_tracking_world(World, createdNodes)

  local function mount_panel_view(s, view, initFn)
    local nodeStart = #createdNodes
    local okInit, initErr = pcall(initFn)
    local nodeEnd = #createdNodes
    if okInit and type(view.ctx) == "table" and view.ctx.world == trackingWorld then
      view.ctx.world = World
    end
    s:on_cleanup(function()
      pcall(view.Destroy, view)
      for i = nodeEnd, nodeStart + 1, -1 do
        local node = createdNodes[i]
        if node and node.RemoveFromParent then
          pcall(node.RemoveFromParent, node)
        end
      end
    end)
    if not okInit then
      error(initErr, 0)
    end
  end

  local panelEpoch = StaticScope.new("ModularUiPanels", function(s)
    mount_panel_view(s, hudView, function()
      hudView:Init({
        world = trackingWorld,
        rootNode = rootNode,
        euiManager = euiManager,
        layout = initialLayout,
        sw = vw,
        sh = vh,
        Vector2 = e.Vector2,
        Vector3 = e.Vector3,
        Vector4 = e.Vector4,
        Color = e.Color,
        Enums = e.Enums,
        getGoodsQuote = make_goods_quote_fn(e),
        onUseHeldItem = actions.onUseHeldItem,
        onUseBladeExpand = actions.onUseBladeExpand,
        onUseBladeDefense = actions.onUseBladeDefense,
        onBuyShopItem = actions.onBuyShopItem,
        onSkipTutorial = actions.onSkipTutorial,
        onRelearnTutorial = actions.onRelearnTutorial,
        onOpenLeaderboards = function()
          safe_view_call("LeaderboardView", leaderboardView.Open, leaderboardView, "kill")
        end,
        showTipsFn = injectedShowTips,
        projectWorldToUi = actions.projectWorldToUi,
        getLocalPosition = actions.getLocalPosition,
      })
      if localUserId ~= nil then
        hudView:SetLocalUserId(localUserId)
      end
      if actions.eventGate ~= nil and hudView.SetEventGate then
        hudView:SetEventGate(actions.eventGate)
      end
    end)

    mount_panel_view(s, respawnView, function()
      respawnView:Init({
        world = trackingWorld,
        rootNode = rootNode,
        euiManager = euiManager,
        layout = initialLayout,
        sw = vw,
        sh = vh,
        Vector2 = e.Vector2,
        Vector3 = e.Vector3,
        Vector4 = e.Vector4,
        Color = e.Color,
        Enums = e.Enums,
        getGoodsQuote = make_goods_quote_fn(e),
        onBuyShopItem = actions.onBuyShopItem,
        onCancelPause = actions.onCancelPause,
        onDetailGoodsChanged = actions.onDetailGoodsChanged,
      })
    end)

    mount_panel_view(s, leaderboardView, function()
      leaderboardView:Init({
        world = trackingWorld,
        rootNode = rootNode,
        euiManager = euiManager,
        layout = initialLayout,
        sw = vw,
        sh = vh,
        Vector2 = e.Vector2,
        Vector3 = e.Vector3,
        Vector4 = e.Vector4,
        Color = e.Color,
        Enums = e.Enums,
        localUserId = localUserId,
        onVisibilityChange = actions.onLeaderboardVisibilityChange,
      })
    end)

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
      mount_panel_view(s, candidateGm, function()
        local okGm = candidateGm:Init({
          world      = trackingWorld,
          rootNode   = rootNode,
          euiManager = euiManager,
          layout     = initialLayout,
          sw         = vw,
          sh         = vh,
          Vector2    = e.Vector2,
          Vector3    = e.Vector3,
          Vector4    = e.Vector4,
          Color      = e.Color,
          Enums      = e.Enums,
          isStudio   = true,
          onCommand  = sendGmFn,
          readServerTime = actions.readServerTime,
        })
        if okGm then
          gmView = candidateGm
        end
      end)
    end

    local appliedLayout = initialLayout
    s:call(spoke.Effect.new("ViewportLayoutSync", function(es)
      local layout = es:d(viewportLayoutState)
      if layout == nil or layout == appliedLayout then
        return
      end
      appliedLayout = layout
      -- 本帧布局先落地，由随后的 HUD Step 唯一负责投影并定位飘字。
      dispatch_view_layout("HudView", hudView, layout, nil, true)
      dispatch_view_layout("RespawnView", respawnView, layout)
      dispatch_view_layout("LeaderboardView", leaderboardView, layout)
      if gmView then
        dispatch_view_layout("GmPanel", gmView, layout)
      end
    end))

    s:call(spoke.Effect.new("HudLocalUserIdSync", function(es)
      local uid = es:d(signals.localUserId)
      if uid ~= nil then
        safe_view_call("HudView", hudView.SetLocalUserId, hudView, uid)
      end
    end))

    s:call(spoke.Effect.new("HudSuppressedSync", function(es)
      local suppressed = es:d(signals.combatHudSuppressed)
      safe_view_call("HudView", hudView.SetCombatHudSuppressed, hudView, suppressed)
    end))

    s:call(spoke.Effect.new("HudTutorialSync", function(es)
      local tutorial = es:d(signals.tutorial)
      local now = actions.readServerTime and actions.readServerTime() or nil
      safe_view_call("HudView", hudView.UpdateTutorial, hudView, tutorial, now)
    end))

    s:call(spoke.Effect.new("HudCombatSync", function(es)
      local hs = es:d(signals.hudStats)
      local mask = es:d(signals.bladeMask)
      es:d(signals.hudTimersTick)
      if hs == nil then
        return
      end
      local now = actions.readServerTime and actions.readServerTime() or nil
      safe_view_call("HudView", hudView.UpdateHud, hudView, hs, mask, now)
      if gmView then
        safe_view_call("GmPanel", gmView.UpdateState, gmView, hs)
      end
    end))

    s:call(spoke.Effect.new("HudMiniBoardSync", function(es)
      local leader = es:d(signals.leaderState)
      local boards = es:d(signals.leaderboards)
      local uid = es:d(signals.localUserId)
      if leader == nil and boards == nil then
        return
      end
      safe_view_call("HudView", hudView.UpdateMiniBoard, hudView, leader, boards, uid)
    end))

    local lastTickVal, lastRsRef, lastMemoRef = nil, nil, nil
    s:call(spoke.Effect.new("RespawnPanelSync", function(es)
      local rs = es:d(signals.respawnState)
      local tickVal = es:d(signals.respawnTick)
      if rs == nil then
        lastTickVal, lastRsRef, lastMemoRef = nil, nil, nil
        return
      end
      local memo = rs.visible and es:d(signals.respawnHudMemo) or nil
      local tickOnly = (tickVal ~= lastTickVal) and (rs == lastRsRef) and (memo == lastMemoRef)
      lastTickVal, lastRsRef, lastMemoRef = tickVal, rs, memo
      if tickOnly then
        safe_view_call("RespawnView", respawnView.UpdateRespawnTick, respawnView, rs, signals.hudStats:now())
      else
        safe_view_call("RespawnView", respawnView.UpdateRespawn, respawnView, rs, signals.hudStats:now())
      end
    end))

    s:call(spoke.Effect.new("LeaderboardPanelSync", function(es)
      if not es:d(signals.leaderboardOpen) then
        return
      end
      local boards = es:d(signals.leaderboards)
      local uid = es:d(signals.localUserId)
      if boards == nil then
        return
      end
      safe_view_call("LeaderboardView", leaderboardView.UpdateLeaderboards, leaderboardView, boards, uid)
    end))

    s:on_cleanup(function()
      panelAlive = false
    end)
  end)

  panelScope = panelEpoch
  uiPanelsDock:call("modular_panels", panelEpoch)

  local function present_white_tip(msg, duration)
    if type(msg) ~= "string" or msg == "" then
      return
    end
    if is_panel_alive() and hudView.initialized then
      local now = actions.readServerTime and actions.readServerTime() or nil
      safe_view_call("HudView", hudView.PushFxEvent, hudView, {
        type = "white_tip",
        msg = msg,
        duration = duration,
      }, signals.localUserId:now(), now)
      return
    end
    rawShowTips(msg, duration)
  end

  return {
    views = {
      hud = hudView,
      respawn = respawnView,
      leaderboard = leaderboardView,
      gm = gmView,
    },
    rawShowTips = rawShowTips,
    show_white_tip = present_white_tip,
    push_fx_event = function(ev, localId, now, decided, sourceSuppressed)
      safe_view_call("HudView", hudView.PushFxEvent, hudView, ev, localId, now, decided, sourceSuppressed)
    end,
    sync_viewport_relayout = sync_viewport_relayout,
    get_viewport_layout = function()
      return viewportLayoutState:now()
    end,
    step_panel_views = function(now, dt)
      safe_view_call("HudView", hudView.Step, hudView, now, dt)
      if gmView then
        safe_view_call("GmPanel", gmView.Step, gmView, now, dt)
      end
    end,
    update_leader_arrow = function(spec)
      safe_view_call("HudView", hudView.UpdateLeaderArrow, hudView, spec)
    end,
  }
end

local function disable_native_actions(disableFn, e, isCustom)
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
  dock:call(key, StaticScope.new("SessionHandle:" .. key, function(s)
    own_handle_in_epoch(s, handle)
  end))
  return handle
end

local function track_remote_result(dock, res)
  if dock == nil then
    return
  end
  local handles = collect_disconnectable_handles(res)
  if not handles then
    return
  end
  for i = 1, #handles do
    own_session_handle(dock, "remote_res:" .. tostring(i), handles[i])
  end
end

local function has_fx_port(host)
  if type(host) ~= "table" or type(host.fx) ~= "table" then
    return false
  end
  local fx = host.fx
  return fx.play_effect ~= nil
    or fx.play_sound_3d ~= nil
    or fx.spawn_sound_2d ~= nil
    or fx.play_local_sound ~= nil
    or fx.shake_camera ~= nil
end

local function step_panel_frame_batch(panels, hud, now, dt, attrs, uid, frameUiW, frameUiH, frameSampled)
  panels.sync_viewport_relayout(frameUiW, frameUiH, frameSampled)
  hud:step_frame(now, dt, attrs, uid)
end

local function mount_session(opts)
  opts = opts or {}
  local e = get_env(opts.env)
  local isStudio = resolve_is_studio(opts, e)
  local treeServices = (opts.logger ~= nil) and { logger = opts.logger } or nil

  local sessionDisposed = false
  local hudStoreDock = nil
  local sessionConnDock = nil
  local uiPanelsDock = nil
  local ownedClientHostRef = nil
  local ownedFxHostRef = nil
  local fxPlayerRef = nil
  local cloudMusicOwned = false
  local cloudMusicLoopActive = false
  local cloudMusicLoopStartTimeSec = nil

  local function is_session_disposed()
    return sessionDisposed
  end

  local sessionTree = spoke.SpokeTree.spawn("ClientSessionTree", StaticScope.new("ClientSessionRoot", function(s)
    s:on_cleanup(function()
      sessionDisposed = true
      cloudMusicLoopActive = false
      cloudMusicLoopStartTimeSec = nil
      if cloudMusicOwned then
        cloudMusicOwned = false
        local okResume, resumeErr = resume_map_music(e)
        if not okResume then
          print("[Blade100:CloudMusic] ResumeMapMusic 恢复地图音乐失败:", resumeErr)
        end
      end
      if fxPlayerRef and fxPlayerRef.destroy then
        pcall(fxPlayerRef.destroy, fxPlayerRef)
      end
      if ownedFxHostRef and ownedFxHostRef.destroy then
        pcall(ownedFxHostRef.destroy)
      end
      if ownedClientHostRef and ownedClientHostRef.destroy then
        pcall(ownedClientHostRef.destroy)
      end
    end)
    hudStoreDock = s:call(new_static_dock("HudStore"))
    uiPanelsDock = s:call(new_static_dock("UiPanels"))
    sessionConnDock = s:call(new_static_dock("SessionConns"))
  end), treeServices)

  local assemblyOk, assemblyResult = xpcall(function()
  local isCustomDisable = (opts.disableCoreGui ~= nil)
  local disableFn = opts.disableCoreGui or make_disable_core_gui_fn(e)
  disable_native_actions(disableFn, e, isCustomDisable)

  local fxEventGate = PresentationRules.new_event_gate()
  local ownsClientHost = (opts.clientHost == nil)
  local clientHost = opts.clientHost or WorldAdapter.new(e, isStudio, treeServices, spoke, fxEventGate)
  if ownsClientHost then
    ownedClientHostRef = clientHost
  end
  local worldPort = clientHost and clientHost.world or nil
  local rootNode = opts.rootNode or get_eui_root(e)

  local beginUiProjection = worldPort and worldPort.begin_ui_projection_frame
  local endUiProjection = worldPort and worldPort.end_ui_projection_frame
  local hasProjectionScope = type(beginUiProjection) == "function" and type(endUiProjection) == "function"

  local function run_projection_scope(fn, deferSample, payload)
    if not hasProjectionScope then
      return fn(payload)
    end
    local layoutW, layoutH, sampled = beginUiProjection(deferSample)
    return fn(payload, layoutW, layoutH, sampled)
  end

  local function call_with_projection_scope(fn, deferSample, payload)
    local ok, err = pcall(run_projection_scope, fn, deferSample, payload)
    if hasProjectionScope then
      endUiProjection()
    end
    return ok, err
  end

  local function read_server_time()
    if worldPort and worldPort.get_server_time then
      local ok, t = pcall(worldPort.get_server_time)
      if ok and type(t) == "number" then
        return t
      end
    end
    return nil
  end

  local function read_local_attrs()
    if worldPort and worldPort.get_local_char_attrs then
      return worldPort.get_local_char_attrs() or EMPTY_ATTRS
    end
    return EMPTY_ATTRS
  end

  local function read_local_user_id()
    if worldPort and worldPort.get_local_user_id then
      return worldPort.get_local_user_id()
    end
    return nil
  end

  local fxHost = opts.fxHost
  if fxHost == nil then
    if ownsClientHost and e and e.game then
      fxHost = clientHost
    elseif has_fx_port(clientHost) then
      fxHost = clientHost
    elseif e and e.game then
      local fxAdapter = WorldAdapter.new(e, isStudio, treeServices, spoke, fxEventGate)
      fxHost = fxAdapter
      ownedFxHostRef = fxAdapter
    end
  end
  local fxPlayer = nil
  local hud = nil
  local function hud_local_user_id()
    return hud and hud.signals.localUserId:now() or nil
  end
  if fxHost then
    fxPlayer = FxPlayer.new(fxHost, fxEventGate, hud_local_user_id)
    fxPlayerRef = fxPlayer
  end

  local renderer = nil
  local panels = nil

  local ids_match = EuiPrimitives.ids_match

  local function read_player_attrs(uid, localId)
    if uid == nil then
      return nil
    end
    local attrs = worldPort and worldPort.get_player_attrs and worldPort.get_player_attrs(uid) or nil
    if not attrs and ids_match(uid, localId) then
      attrs = read_local_attrs()
    end
    return attrs
  end

  local cueFlags = {}
  local engineFrameDt = nil
  local function on_accepted_fx(ev, localId, t, sourceSuppressed)
    if renderer then
      renderer:on_combat_fx(ev, t, true, sourceSuppressed, engineFrameDt)
    end
    if panels then
      panels.push_fx_event(ev, localId, t, true, sourceSuppressed)
    end
  end

  local function dispatch_combat_fx_fallback(ev, localId, now)
    local decision, sourceSuppressed = fxEventGate.adjudicate_event(
      ev, localId, now, cueFlags, read_player_attrs
    )
    if decision ~= "accepted" then
      return
    end
    on_accepted_fx(ev, localId, now, sourceSuppressed)
  end

  local function ingest_fx_batch(events, localId, now)
    if sessionDisposed then
      return
    end
    local t = now or read_server_time() or 0.0
    if fxPlayer then
      fxPlayer:ingest_fx_batch(events, t, on_accepted_fx, read_player_attrs)
      return
    end
    for i = 1, #events do
      dispatch_combat_fx_fallback(events[i], localId, t)
    end
  end

  local useItemFn = function(dir)
    if hud then
      return hud:request_use_held_item(dir)
    end
    return false, "not_ready"
  end

  local expandSkillFn = function()
    if hud then
      return hud:request_use_blade_expand()
    end
    return false, "not_ready"
  end

  local defenseSkillFn = function()
    if hud then
      return hud:request_use_blade_defense()
    end
    return false, "not_ready"
  end

  local sendIntentFn = opts.sendIntent
  if not sendIntentFn and e.RemoteEvent then
    local intentEvent = e.RemoteEvent.New(Config.EVENTS.INTENT)
    if intentEvent and intentEvent.FireServer then
      sendIntentFn = function(payload)
        intentEvent:FireServer(payload)
      end
    end
  end

  local initialLocalUserId = get_local_user_id(e)
    or (worldPort and worldPort.get_local_user_id and worldPort.get_local_user_id())

  hud = HudController.new({
    dock = hudStoreDock,
    localUserId = initialLocalUserId,
    eventGate = fxEventGate,
    send_intent = sendIntentFn,
    on_fx_batch = ingest_fx_batch,
    on_command = function(cmd)
      if cmd.kind == "send_intent" then
        if sendIntentFn then
          return sendIntentFn(cmd.payload)
        end
      elseif cmd.kind == "prompt_goods" then
        prompt_goods(e, cmd.goodsId)
      elseif cmd.kind == "show_action_tip" and panels then
        panels.show_white_tip(cmd.msg, cmd.duration)
      end
      return nil
    end,
  })

  if e and e.game then
    panels = mount_modular_panels(e, rootNode, hud, opts, isStudio, uiPanelsDock, is_session_disposed, {
      onUseHeldItem = function()
        useItemFn()
      end,
      onUseBladeExpand = function()
        expandSkillFn()
      end,
      onUseBladeDefense = function()
        defenseSkillFn()
      end,
      onBuyShopItem = function(goodsId)
        return hud:request_buy_shop_item(goodsId)
      end,
      onCancelPause = function()
        hud:cancel_paid_respawn()
      end,
      onDetailGoodsChanged = function(goodsId)
        hud:on_detail_goods_changed(goodsId)
      end,
      onSkipTutorial = function()
        hud:request_skip_tutorial()
      end,
      onRelearnTutorial = function()
        hud:request_relearn_tutorial()
      end,
      onLeaderboardVisibilityChange = function(isOpen)
        hud:set_leaderboard_open(isOpen == true)
      end,
      readServerTime = read_server_time,
      eventGate = fxEventGate,
      projectWorldToUi = (worldPort and type(worldPort.project_world_to_ui) == "function")
        and worldPort.project_world_to_ui or nil,
      getLocalPosition = (worldPort and type(worldPort.get_local_position) == "function")
        and worldPort.get_local_position or nil,
    })
  end

  renderer = BladeRenderer.new(clientHost, {
    eventGate = fxEventGate,
    hitboxDebug = opts.hitboxDebug == true,
  })
  local leaderTracker = LeaderTracker.new(clientHost)

  local rawShowTips = (panels and panels.rawShowTips) or (opts.showTips or make_show_tips_fn(e))
  local gmView = (isStudio and panels and panels.views and panels.views.gm) or nil

  local function toggle_hitbox_debug()
    local nextEnabled = not renderer:is_hitbox_debug_enabled()
    renderer:set_hitbox_debug_enabled(nextEnabled)
    rawShowTips(nextEnabled and "逻辑半径/刀尖调试: 开启" or "逻辑半径/刀尖调试: 关闭", 1.2)
  end

  if opts.bindUseItem then
    own_session_handle(sessionConnDock, "use_item_custom", opts.bindUseItem(useItemFn))
    if isStudio and e.game and e.Enums and e.Enums.KeyCode
      and ((gmView and e.Enums.KeyCode.G ~= nil) or e.Enums.KeyCode.H ~= nil)
    then
      local inputBegan = get_input_began_signal(e)
      if inputBegan and sessionConnDock ~= nil then
        sessionConnDock:call("input_gm_toggle", StaticScope.new("InputGmToggleWatcher", function(s)
          connect_signal_in_epoch(s, inputBegan, function(inputObj, processed)
            if sessionDisposed or processed or not isStudio or not inputObj then
              return
            end
            if gmView and e.Enums.KeyCode.G ~= nil and inputObj.KeyCode == e.Enums.KeyCode.G then
              gmView:ToggleExpanded()
            elseif e.Enums.KeyCode.H ~= nil and inputObj.KeyCode == e.Enums.KeyCode.H then
              toggle_hitbox_debug()
            end
          end)
        end))
      end
    end
  elseif e.game and e.Enums and e.Enums.KeyCode then
    local inputBegan = get_input_began_signal(e)
    if inputBegan and sessionConnDock ~= nil then
      sessionConnDock:call("input_began", StaticScope.new("InputBeganWatcher", function(s)
        connect_signal_in_epoch(s, inputBegan, function(inputObj, processed)
          if sessionDisposed then
            return
          end
          if not processed and inputObj and inputObj.KeyCode == e.Enums.KeyCode.E then
            useItemFn()
          elseif not processed and isStudio and gmView and e.Enums.KeyCode.G ~= nil and inputObj and inputObj.KeyCode == e.Enums.KeyCode.G then
            gmView:ToggleExpanded()
          elseif not processed and isStudio and e.Enums.KeyCode.H ~= nil and inputObj and inputObj.KeyCode == e.Enums.KeyCode.H then
            toggle_hitbox_debug()
          end
        end)
      end))
    end
  end

  if e.game and e.Enums and e.Enums.KeyCode and e.Enums.KeyCode.Q ~= nil then
    local inputBegan = get_input_began_signal(e)
    if inputBegan and sessionConnDock ~= nil then
      sessionConnDock:call("input_blade_expand", StaticScope.new("InputBladeExpandWatcher", function(s)
        connect_signal_in_epoch(s, inputBegan, function(inputObj, processed)
          if sessionDisposed or processed or not inputObj then
            return
          end
          if inputObj.KeyCode == e.Enums.KeyCode.Q then
            expandSkillFn()
          end
        end)
      end))
    end
  end

  if e.game and e.Enums and e.Enums.KeyCode and e.Enums.KeyCode.R ~= nil then
    local inputBegan = get_input_began_signal(e)
    if inputBegan and sessionConnDock ~= nil then
      sessionConnDock:call("input_blade_defense", StaticScope.new("InputBladeDefenseWatcher", function(s)
        connect_signal_in_epoch(s, inputBegan, function(inputObj, processed)
          if sessionDisposed or processed or not inputObj then
            return
          end
          if inputObj.KeyCode == e.Enums.KeyCode.R then
            defenseSkillFn()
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
        sessionConnDock:call("remote_state", StaticScope.new("RemoteStateWatcher", function(s)
          connect_signal_in_epoch(s, stateEv.OnClientEvent, onState)
        end))
      end
      local fxEv = e.RemoteEvent.New(Config.EVENTS.FX)
      if fxEv and fxEv.OnClientEvent and fxEv.OnClientEvent.Connect and sessionConnDock ~= nil then
        sessionConnDock:call("remote_fx", StaticScope.new("RemoteFxWatcher", function(s)
          connect_signal_in_epoch(s, fxEv.OnClientEvent, onFx)
        end))
      end
    end
  end

  local function sync_local_user_id()
    local uid = read_local_user_id()
    if uid ~= nil and hud then
      hud:set_local_user_id(uid)
    end
  end

  local function dispatch_state_message(payload)
    sync_local_user_id()
    local serverNow = read_server_time()
    if type(payload) == "table" and payload.kind == "hud_stats" then
      local localUid = read_local_user_id() or hud_local_user_id()
      if localUid ~= nil then
        local hudAccepted = fxEventGate.observe_hud(localUid, payload)
        if not sessionDisposed and fxPlayer then
          fxPlayer:ingest_hud_state(payload, serverNow, hudAccepted)
        end
        if not hudAccepted then
          return
        end
      end
      if fxPlayer and fxPlayer.sweep_active_effects then
        fxPlayer:sweep_active_effects(serverNow)
      end
    end
    if panels then
      hud:on_state_message(payload, read_local_attrs(), serverNow)
    else
      hud:on_state_message(payload, nil, serverNow)
    end
  end

  local function dispatch_fx_message(payload)
    hud:on_fx_message(payload, read_server_time())
  end

  if fxPlayer then
    fxPlayer:begin_frame(read_server_time() or 0.0)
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
        spoke.batch(dispatch_state_message, payload)
      end,
      function(payload)
        sync_local_user_id()
        -- 帧外一批 FX 共用一次尺寸快照；没有世界投影的批次不采样。
        local ok, err = call_with_projection_scope(dispatch_fx_message, true, payload)
        if not ok then
          error(err, 0)
        end
      end
    )
    track_remote_result(sessionConnDock, remoteRes)
  end

  local lastFrameTime = nil
  local function step_frame(frameDelta, frameUiW, frameUiH, frameSampled)
    local now = read_server_time()
    if fxPlayer and type(now) == "number" then
      fxPlayer:begin_frame(now)
    end
    local snapshots, lx, ly, lz = renderer:on_frame()
    local dt = nil
    if type(now) == "number" then
      if lastFrameTime ~= nil and now > lastFrameTime then
        dt = now - lastFrameTime
      end
      lastFrameTime = now
    end
    engineFrameDt = type(frameDelta) == "number" and frameDelta or nil
    if panels then
      spoke.batch(
        step_panel_frame_batch,
        panels,
        hud,
        now,
        dt,
        read_local_attrs(),
        read_local_user_id(),
        frameUiW,
        frameUiH,
        frameSampled
      )
      panels.step_panel_views(now, dt)
      local arrowSpec = leaderTracker:compute(
        hud.signals.leaderState:now(),
        snapshots,
        panels.get_viewport_layout(),
        lx,
        ly,
        lz
      )
      panels.update_leader_arrow(arrowSpec)
    elseif type(now) == "number" then
      hud:step_time(now)
    end
    if cloudMusicLoopActive and not sessionDisposed then
      local loopCfg = Config.CLOUD_MUSIC
      if not loopCfg or loopCfg.ENABLE_CLIENT_LOOP ~= true then
        cloudMusicLoopActive = false
        cloudMusicLoopStartTimeSec = nil
      elseif type(now) == "number" then
        if cloudMusicLoopStartTimeSec == nil then
          cloudMusicLoopStartTimeSec = now
        elseif type(loopCfg.DURATION_SECONDS) == "number"
          and now - cloudMusicLoopStartTimeSec > loopCfg.DURATION_SECONDS
        then
          local okLoop, loopErr = play_cloud_music(
            e,
            loopCfg.MUSIC_ID,
            0,
            loopCfg.VOLUME_SCALE or 1
          )
          if okLoop then
            cloudMusicLoopStartTimeSec = now
          else
            cloudMusicLoopActive = false
            cloudMusicLoopStartTimeSec = nil
            if okLoop == false then
              print("[Blade100:CloudMusic] PlayMusic 续播失败已停止续播:", loopErr)
            end
          end
        end
      end
    end
  end
  local bindFn = opts.bindFrameUpdate or make_bind_frame_update_fn(e)
  local frameConn = bindFn(function(frameDelta)
    local ok, err = call_with_projection_scope(step_frame, false, frameDelta)
    if not ok then
      error(err, 0)
    end
  end)
  own_session_handle(sessionConnDock, "frame_update", frameConn)

  renderer.hud = hud
  renderer.fxPlayer = fxPlayer
  renderer.destroy = function()
    Init.Destroy()
  end
  if panels and panels.views then
    renderer.views = panels.views
  end

  local musicCfg = Config.CLOUD_MUSIC
  if musicCfg and musicCfg.ENABLED == true
    and type(musicCfg.MUSIC_ID) == "string" and musicCfg.MUSIC_ID ~= ""
  then
    local okPlay, playErr = play_cloud_music(
      e,
      musicCfg.MUSIC_ID,
      musicCfg.SEEK_SECONDS or 0,
      musicCfg.VOLUME_SCALE or 1
    )
    if okPlay then
      cloudMusicOwned = true
      if musicCfg.ENABLE_CLIENT_LOOP == true then
        cloudMusicLoopActive = true
        local now = read_server_time()
        if type(now) == "number" then
          cloudMusicLoopStartTimeSec = now
        end
      end
      print(string.format(
        "[Blade100:CloudMusic] PlayMusic musicId=%s seekTime=%s volumeScale=%s",
        tostring(musicCfg.MUSIC_ID),
        tostring(musicCfg.SEEK_SECONDS or 0),
        tostring(musicCfg.VOLUME_SCALE or 1)
      ))
    elseif okPlay == false then
      print("[Blade100:CloudMusic] PlayMusic 起播失败已降级:", playErr)
    end
  end

  _activeSession = {
    rootNode = rootNode,
    envGame = e and e.game or nil,
    clientHost = opts.clientHost,
    ownedClientHost = ownsClientHost and clientHost or nil,
    usesDefaultClientHost = (opts.clientHost == nil),
    isStudio = isStudio,
    sessionTree = sessionTree,
    markDisposed = function()
      sessionDisposed = true
    end,
    panels = panels,
    fxPlayer = fxPlayer,
    renderer = renderer,
  }

  return renderer
  end, function(err)
    return err
  end)

  if not assemblyOk then
    sessionDisposed = true
    if sessionTree then
      pcall(sessionTree.dispose, sessionTree)
    end
    error(assemblyResult, 0)
  end
  return assemblyResult
end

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
    local sameStudio = (_activeSession.isStudio == isStudio)
    if sameRoot and sameClient and sameStudio then
      return _activeSession.renderer
    end
  end

  Init.Destroy()
  return mount_session(opts)
end

function Init.start(opts)
  Init.Destroy()
  return mount_session(opts or {})
end

return Init
