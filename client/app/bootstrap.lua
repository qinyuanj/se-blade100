local Config = require("common.kernel.api").Config
local GmProtocol = require("common.protocol.api").GmProtocol
local UiLayout = require("client.ui_kit.api").UiLayout
local SeWorldAdapter = require("client.world_fx.api").SeWorldAdapter
local BladeRenderer = require("client.world_fx.api").BladeRenderer
local FxPlayer = require("client.world_fx.api").FxPlayer
local LeaderTracker = require("client.world_fx.api").LeaderTracker
local HudController = require("client.hud.api").HudController
local UiHudView = require("client.hud.api").UiHudView
local UiRespawnShopView = require("client.menus.api").UiRespawnShopView
local UiLeaderboardView = require("client.menus.api").UiLeaderboardView
local UiGmPanel = require("client.devtools.gm.api").UiGmPanel
local SePlatformHost = require("client.app.se_platform_host")
local spoke = require("common.packages.spoke.api")

local Init = {}

local GM_EVENT_NAME = (Config.EVENTS and Config.EVENTS.GM) or "Blade100_GM"
local EMPTY_ATTRS = {}
local RELAYOUT_MIN_DELTA_PX = 2.0

local get_env = SePlatformHost.get_env
local safe_get = SePlatformHost.safe_get
local get_service_safe = SePlatformHost.get_service_safe
local get_eui_manager = SePlatformHost.get_eui_manager
local get_eui_root = SePlatformHost.get_eui_root
local poll_viewport_size = SePlatformHost.poll_viewport_size
local get_viewport_size = SePlatformHost.get_viewport_size
local is_object_like = SePlatformHost.is_object_like
local disconnect_handle = SePlatformHost.disconnect_handle
local make_show_tips_fn = SePlatformHost.make_show_tips_fn
local prompt_goods = SePlatformHost.prompt_goods
local resolve_is_studio = SePlatformHost.resolve_is_studio

local _activeSession = nil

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

local function mount_modular_panels(e, rootNode, worldPort, opts, isStudio, uiPanelsDock, isSessionDisposed, actions)
  local g = e.game
  local World = get_service_safe(g, "World")
  if not World or not World.CreateUnit or not rootNode then
    return nil
  end

  local Players = get_service_safe(g, "Players")
  local localPlayer = safe_get(Players, "LocalPlayer")
  local localUserId = safe_get(localPlayer, "UserId")
    or (worldPort and worldPort.get_local_user_id and worldPort.get_local_user_id())
  local euiManager = get_eui_manager(e)
  local rawShowTips = make_show_tips_fn(e)
  local logger = opts and opts.logger or nil

  local sendIntentFn = actions.sendIntent
  if not sendIntentFn and e.RemoteEvent then
    local intentEvent = e.RemoteEvent.New(Config.EVENTS.INTENT)
    if intentEvent and intentEvent.FireServer then
      sendIntentFn = function(payload)
        intentEvent:FireServer(payload)
      end
    end
  end

  local hudView = UiHudView.new()
  local respawnView = UiRespawnShopView.new()
  local leaderboardView = UiLeaderboardView.new()
  local gmView = nil
  local panelAlive = true
  local panelScope = nil

  local hudState = spoke.State.new("HudState", nil)
  local hudRev = spoke.State.new("HudRev", 0)
  local respawnState = spoke.State.new("RespawnState", nil)
  local respawnRev = spoke.State.new("RespawnRev", 0)
  local leaderboardsState = spoke.State.new("LeaderboardsState", nil)
  local leaderboardsRev = spoke.State.new("LeaderboardsRev", 0)
  local localUserIdState = spoke.State.new("LocalUserId", localUserId)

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
  local lastViewportW, lastViewportH = vw, vh

  local function dispatch_view_layout(panelName, view, layout)
    if view and type(view.ApplyLayout) == "function" then
      safe_view_call(panelName, view.ApplyLayout, view, layout)
    end
  end

  local function sync_viewport_relayout()
    if not is_panel_alive() then
      return false
    end
    local nw, nh = poll_viewport_size(e)
    if not nw or not nh then
      return false
    end
    if math.abs(nw - lastViewportW) < RELAYOUT_MIN_DELTA_PX
      and math.abs(nh - lastViewportH) < RELAYOUT_MIN_DELTA_PX then
      return false
    end
    lastViewportW = nw
    lastViewportH = nh
    local layout = UiLayout.Compute(nw, nh)
    dispatch_view_layout("HudView", hudView, layout)
    dispatch_view_layout("RespawnView", respawnView, layout)
    dispatch_view_layout("LeaderboardView", leaderboardView, layout)
    if gmView then
      dispatch_view_layout("GmPanel", gmView, layout)
    end
    return true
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
    onUseHeldItem = actions.onUseHeldItem,
    onOpenLeaderboards = function()
      safe_view_call("LeaderboardView", leaderboardView.Open, leaderboardView, "kill")
    end,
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
    onBuyShopItem = actions.onBuyShopItem,
    onCancelPause = actions.onCancelPause,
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
    onVisibilityChange = actions.onLeaderboardVisibilityChange,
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

  panelScope = uiPanelsDock:call("modular_panels", spoke.LambdaEpoch.new("ModularUiPanels", function(s)
    s:on_cleanup(function()
      pcall(hudView.Destroy, hudView)
    end)
    s:on_cleanup(function()
      pcall(respawnView.Destroy, respawnView)
    end)
    s:on_cleanup(function()
      pcall(leaderboardView.Destroy, leaderboardView)
    end)
    if gmView then
      s:on_cleanup(function()
        pcall(gmView.Destroy, gmView)
      end)
    end

    s:call(spoke.Effect.new("RespawnPanelSync", function(es)
      local rev = es:d(respawnRev)
      local rs = es:d(respawnState)
      if rev == 0 then
        return
      end
      local hs = nil
      if rs and rs.visible then
        es:d(hudRev)
        hs = es:d(hudState)
      else
        hs = hudState:now()
      end
      safe_view_call("RespawnView", respawnView.UpdateRespawn, respawnView, rs, hs)
    end))

    s:call(spoke.Effect.new("LeaderboardPanelSync", function(es)
      local rev = es:d(leaderboardsRev)
      local boards = es:d(leaderboardsState)
      local uid = es:d(localUserIdState)
      if rev == 0 or boards == nil then
        return
      end
      safe_view_call("LeaderboardView", leaderboardView.UpdateLeaderboards, leaderboardView, boards, uid)
    end))

    s:on_cleanup(function()
      panelAlive = false
    end)
  end))

  local sessionPort = {
    localUserId = localUserId,
    on_state_change = function(snapshot, dirty)
      if not is_panel_alive() then
        return
      end
      if dirty.localUserId then
        safe_view_call("HudView", hudView.SetLocalUserId, hudView, snapshot.localUserId)
      end
      if dirty.suppressed then
        safe_view_call("HudView", hudView.SetCombatHudSuppressed, hudView, snapshot.combatHudSuppressed)
      end
      if dirty.hud and snapshot.hudStats then
        safe_view_call("HudView", hudView.UpdateHud, hudView, snapshot.hudStats, snapshot.bladeMask, snapshot.now)
        if gmView then
          safe_view_call("GmPanel", gmView.UpdateState, gmView, snapshot.hudStats)
        end
      end
      if dirty.leaderboards or dirty.leader then
        safe_view_call("HudView", hudView.UpdateMiniBoard, hudView, snapshot.leaderState, snapshot.leaderboards, snapshot.localUserId)
      end
      if (dirty.localUserId or dirty.hudStatsChanged or dirty.respawn or (dirty.leaderboards and snapshot.leaderboards ~= nil))
        and is_panel_alive()
      then
        spoke.batch(function()
          if dirty.localUserId then
            localUserIdState:set(snapshot.localUserId)
          end
          if dirty.hudStatsChanged then
            hudState:set(snapshot.hudStats)
            hudRev:set(hudRev:now() + 1)
          end
          if dirty.respawn then
            respawnState:set(snapshot.respawnState)
            respawnRev:set(respawnRev:now() + 1)
          end
          if dirty.leaderboards and snapshot.leaderboards ~= nil then
            leaderboardsState:set(snapshot.leaderboards)
            leaderboardsRev:set(leaderboardsRev:now() + 1)
          end
        end)
      end
    end,
    on_fx = function(ev, localId, now)
      if actions.onCombatFx then
        actions.onCombatFx(ev, now)
      end
      safe_view_call("HudView", hudView.PushFxEvent, hudView, ev, localId, now)
    end,
    on_command = function(cmd)
      if cmd.kind == "send_intent" then
        if sendIntentFn then
          return sendIntentFn(cmd.payload)
        end
      elseif cmd.kind == "prompt_goods" then
        prompt_goods(e, cmd.goodsId)
      elseif cmd.kind == "show_action_tip" then
        rawShowTips(cmd.msg, cmd.duration)
      end
      return nil
    end,
  }

  return {
    views = {
      hud = hudView,
      respawn = respawnView,
      leaderboard = leaderboardView,
      gm = gmView,
    },
    sessionPort = sessionPort,
    rawShowTips = rawShowTips,
    sync_viewport_relayout = sync_viewport_relayout,
    step_hud_view = function(now, dt)
      safe_view_call("HudView", hudView.Step, hudView, now, dt)
    end,
    update_leader_arrow = function(spec)
      safe_view_call("HudView", hudView.UpdateLeaderArrow, hudView, spec)
    end,
  }
end

local function disable_native_actions(disableFn, e, isCustom)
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
  dock:call(key, spoke.LambdaEpoch.new("SessionHandle:" .. key, function(s)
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

local function mount_session(opts)
  opts = opts or {}
  local e = get_env(opts.env)
  local isStudio = resolve_is_studio(opts, e)
  local treeServices = (opts.logger ~= nil) and { logger = opts.logger } or nil

  local sessionDisposed = false
  local sessionConnDock = nil
  local uiPanelsDock = nil
  local ownedClientHostRef = nil
  local ownedFxHostRef = nil
  local fxPlayerRef = nil

  local function is_session_disposed()
    return sessionDisposed
  end

  local sessionTree = spoke.SpokeTree.spawn("ClientSessionTree", spoke.LambdaEpoch.new("ClientSessionRoot", function(s)
    s:on_cleanup(function()
      sessionDisposed = true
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
    uiPanelsDock = s:call(spoke.Dock.new("UiPanels"))
    sessionConnDock = s:call(spoke.Dock.new("SessionConns"))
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
  local worldPort = clientHost and clientHost.world or nil
  local rootNode = opts.rootNode or get_eui_root(e)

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
      local seFxAdapter = SeWorldAdapter.new(e, isStudio, treeServices, spoke)
      fxHost = seFxAdapter
      ownedFxHostRef = seFxAdapter
    end
  end
  local fxPlayer = nil
  if fxHost then
    fxPlayer = FxPlayer.new(fxHost)
    fxPlayerRef = fxPlayer
  end

  local renderer = nil
  local hud = nil

  local function dispatch_combat_fx(ev, now)
    if sessionDisposed then
      return
    end
    local t = (type(now) == "number") and now or read_server_time()
    if renderer then
      renderer:on_combat_fx(ev, t)
    end
    if fxPlayer then
      fxPlayer:handle_event(ev)
    end
  end

  local useItemFn = function(dir)
    if hud then
      return hud:request_use_held_item(dir)
    end
    return false, "not_ready"
  end

  local panels = nil
  local customUiHost = opts.uiHost
  local uiMode = "custom"
  local sessionPort = nil

  if not customUiHost then
    if e and e.game then
      panels = mount_modular_panels(e, rootNode, worldPort, opts, isStudio, uiPanelsDock, is_session_disposed, {
        sendIntent = opts.sendIntent,
        onUseHeldItem = function()
          useItemFn()
        end,
        onBuyShopItem = function(goodsId)
          if hud then
            hud:request_buy_shop_item(goodsId)
          end
        end,
        onCancelPause = function()
          if hud then
            hud:cancel_paid_respawn()
          end
        end,
        onLeaderboardVisibilityChange = function(isOpen)
          if hud then
            hud:set_leaderboard_open(isOpen == true)
          end
        end,
        onCombatFx = dispatch_combat_fx,
      })
    end
    if panels then
      uiMode = "modular"
      sessionPort = panels.sessionPort
    else
      uiMode = "noop"
      sessionPort = {
        send_intent = opts.sendIntent,
        on_combat_fx = dispatch_combat_fx,
      }
    end
  else
    if opts.sendIntent then
      customUiHost.send_intent = opts.sendIntent
    end
    local prevCombatFx = customUiHost.on_combat_fx
    customUiHost.on_combat_fx = function(ev)
      if prevCombatFx then
        prevCombatFx(ev)
      end
      dispatch_combat_fx(ev)
    end
    sessionPort = customUiHost
  end

  hud = HudController.new(sessionPort)
  renderer = BladeRenderer.new(clientHost, {
    hitboxDebug = opts.hitboxDebug == true,
  })
  local leaderTracker = LeaderTracker.new(clientHost)

  local rawShowTips = (panels and panels.rawShowTips) or make_show_tips_fn(e)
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
      local uis = get_service_safe(e.game, "UserInputService")
      if uis and uis.InputBegan and uis.InputBegan.Connect and sessionConnDock ~= nil then
        sessionConnDock:call("input_gm_toggle", spoke.LambdaEpoch.new("InputGmToggleWatcher", function(s)
          connect_signal_in_epoch(s, uis.InputBegan, function(inputObj, processed)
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
    local uis = get_service_safe(e.game, "UserInputService")
    if uis and uis.InputBegan and uis.InputBegan.Connect and sessionConnDock ~= nil then
      sessionConnDock:call("input_began", spoke.LambdaEpoch.new("InputBeganWatcher", function(s)
        connect_signal_in_epoch(s, uis.InputBegan, function(inputObj, processed)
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

  local bindRemoteFn = opts.bindRemoteEvents
  if not bindRemoteFn and e.RemoteEvent then
    bindRemoteFn = function(onState, onFx)
      local stateEv = e.RemoteEvent.New(Config.EVENTS.STATE)
      if stateEv and stateEv.OnClientEvent and stateEv.OnClientEvent.Connect and sessionConnDock ~= nil then
        sessionConnDock:call("remote_state", spoke.LambdaEpoch.new("RemoteStateWatcher", function(s)
          connect_signal_in_epoch(s, stateEv.OnClientEvent, onState)
        end))
      end
      local fxEv = e.RemoteEvent.New(Config.EVENTS.FX)
      if fxEv and fxEv.OnClientEvent and fxEv.OnClientEvent.Connect and sessionConnDock ~= nil then
        sessionConnDock:call("remote_fx", spoke.LambdaEpoch.new("RemoteFxWatcher", function(s)
          connect_signal_in_epoch(s, fxEv.OnClientEvent, onFx)
        end))
      end
    end
  end

  local function sync_local_user_id()
    local uid = read_local_user_id()
    if uid ~= nil and hud and hud:get_local_user_id() ~= uid then
      hud:set_local_user_id(uid)
    end
  end

  local function dispatch_state_message(payload)
    sync_local_user_id()
    if panels then
      hud:on_state_message(payload, read_local_attrs(), read_server_time())
    else
      hud:on_state_message(payload)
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
        spoke.batch(dispatch_state_message, payload)
      end,
      function(payload)
        sync_local_user_id()
        hud:on_fx_message(payload, read_server_time())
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
    if panels then
      panels.sync_viewport_relayout()
      hud:step_frame(now, dt, read_local_attrs(), read_local_user_id())
      panels.step_hud_view(now, dt)
      local arrowSpec = leaderTracker:compute(hud:get_leader_state(), snapshots, panels.views.hud.layout, lx, ly, lz)
      panels.update_leader_arrow(arrowSpec)
    else
      if type(now) == "number" then
        hud:step_time(now)
      end
      if customUiHost and customUiHost.update_leader_arrow then
        local arrowSpec = leaderTracker:compute(hud:get_leader_state(), snapshots, nil, lx, ly, lz)
        customUiHost.update_leader_arrow(arrowSpec)
      end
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
  renderer.uiMode = uiMode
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
    panels = panels,
    fxPlayer = fxPlayer,
    renderer = renderer,
  }

  return renderer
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
    local sameUiHost = (_activeSession.uiHostArg == opts.uiHost)
    local sameStudio = (_activeSession.isStudio == isStudio)
    if sameRoot and sameClient and sameUiHost and sameStudio then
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
