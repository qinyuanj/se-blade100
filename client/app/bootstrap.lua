local Config = require("common.kernel.api").Config
local GmProtocol = require("common.protocol.api").GmProtocol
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
local ATTR_MASK = Config.ATTRS.MASK
local ATTR_INVULNERABLE_END = Config.ATTRS.INVULNERABLE_END
local ATTR_STUN_END = Config.ATTRS.STUN_END
local ATTR_SLOW_END = Config.ATTRS.SLOW_END
local ATTR_REFORGE_END = Config.ATTRS.REFORGE_END

local EMPTY_ATTRS = {}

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

local RELAYOUT_MIN_DELTA_PX = 2.0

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

local function make_modular_ui_bridge(e, rootNode, clientHost, opts, isStudio, uiPanelsDock, isSessionDisposed)
  local g = e.game
  local World = get_service_safe(g, "World")
  local Players = get_service_safe(g, "Players")
  local worldPort = clientHost and clientHost.world or nil
  local localPlayer = safe_get(Players, "LocalPlayer")
  local localUserId = safe_get(localPlayer, "UserId")
    or (worldPort and worldPort.get_local_user_id and worldPort.get_local_user_id())
  local euiManager = get_eui_manager(e)
  local intentEvent = e.RemoteEvent and e.RemoteEvent.New(Config.EVENTS.INTENT) or nil
  local rawShowTips = make_show_tips_fn(e)
  local logger = opts and opts.logger or nil

  local hudView = UiHudView.new()
  local respawnView = UiRespawnShopView.new()
  local leaderboardView = UiLeaderboardView.new()
  local gmView = nil
  local uiHost = nil
  local panelAlive = true
  local panelScope = nil

  local hudState = spoke.State.new("HudState", nil)
  local hudRev = spoke.State.new("HudRev", 0)
  local respawnState = spoke.State.new("RespawnState", nil)
  local respawnRev = spoke.State.new("RespawnRev", 0)
  local leaderboardsState = spoke.State.new("LeaderboardsState", nil)
  local leaderboardsRev = spoke.State.new("LeaderboardsRev", 0)
  local localUserIdState = spoke.State.new("LocalUserId", localUserId)

  local function commit_hud_state(state)
    hudState:set(state)
    hudRev:set(hudRev:now() + 1)
  end

  local function commit_respawn_state(state)
    respawnState:set(state)
    respawnRev:set(respawnRev:now() + 1)
  end

  local function commit_leaderboards_state(boardState)
    leaderboardsState:set(boardState)
    leaderboardsRev:set(leaderboardsRev:now() + 1)
  end

  local stateBox = {
    hud = nil,
    useItemFn = nil,
    hasLiveEndAttrs = false,
    lastAppliedMask = nil,
    lastInvulnerableT = nil,
    lastStunT = nil,
    lastSlowT = nil,
    lastReforgeT = nil,
    lastHudStatsRef = nil,
    lastNow = nil,
  }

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

  local function read_local_attrs()
    local attrs = EMPTY_ATTRS
    if worldPort and worldPort.get_local_char_attrs then
      attrs = worldPort.get_local_char_attrs() or EMPTY_ATTRS
    end
    if localUserId == nil and worldPort and worldPort.get_local_user_id then
      local uid = worldPort.get_local_user_id()
      if uid ~= nil then
        localUserId = uid
        hudView:SetLocalUserId(uid)
        if uiHost then
          uiHost.localUserId = uid
        end
        localUserIdState:set(uid)
      end
    end
    return attrs
  end

  local function read_now()
    if worldPort and worldPort.get_server_time then
      local ok, t = pcall(worldPort.get_server_time)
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
    stateBox.lastInvulnerableT = timer_tenths(hudStats.invulnerableRemain)
    stateBox.lastStunT = timer_tenths(hudStats.stunRemain)
    stateBox.lastSlowT = timer_tenths(hudStats.slowRemain)
    stateBox.lastReforgeT = timer_tenths(hudStats.reforgeRemain)
    stateBox.lastHudStatsRef = hudStats
  end

  local function push_hud_display(hudStats, bMask, now)
    if not hudStats or not is_panel_alive() then
      return
    end
    record_hud_snapshot(hudStats, bMask)
    safe_view_call("HudView", hudView.UpdateHud, hudView, hudStats, bMask, now)
    if gmView then
      safe_view_call("GmPanel", gmView.UpdateState, gmView, hudStats)
    end
  end

  local vw, vh = get_viewport_size(e)
  local lastViewportW, lastViewportH = vw, vh

  local function dispatch_view_layout(panelName, view, layout)
    if view and type(view.ApplyLayout) == "function" then
      safe_view_call(panelName, view.ApplyLayout, view, layout)
    end
  end

  local function sync_viewport_relayout()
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
    local layout = UiHudView.ComputeLayout(nw, nh)
    dispatch_view_layout("HudView", hudView, layout)
    dispatch_view_layout("RespawnView", respawnView, layout)
    dispatch_view_layout("LeaderboardView", leaderboardView, layout)
    if gmView then
      dispatch_view_layout("GmPanel", gmView, layout)
    end
    return true
  end

  local function on_use_held_item_click()
    if stateBox.useItemFn then
      stateBox.useItemFn()
    elseif stateBox.hud then
      local ok, reason = stateBox.hud:request_use_held_item()
      if not ok then
        if reason == "dead" then
          rawShowTips("阵亡状态无法使用道具", 1.2)
        elseif reason == "stunned" then
          rawShowTips("眩晕中无法释放道具", 1.2)
        end
      end
    end
  end

  local function sync_combat_hud_suppressed()
    if not is_panel_alive() then
      return
    end
    local rs = respawnState:now()
    local isRespawnVisible = (rs ~= nil and rs.visible == true)
    local isLeaderboardOpen = (leaderboardView and leaderboardView.IsOpen and leaderboardView:IsOpen() == true)
    safe_view_call("HudView", hudView.SetCombatHudSuppressed, hudView, isRespawnVisible or isLeaderboardOpen)
  end

  local function on_open_leaderboards()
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
    onVisibilityChange = function()
      sync_combat_hud_suppressed()
    end,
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
      sync_combat_hud_suppressed()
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
    update_hud = function(state)
      if not state or not is_panel_alive() then
        return
      end
      push_hud_display(state, read_local_mask(), read_now())
      if is_panel_alive() then
        spoke.batch(commit_hud_state, state)
      end
    end,
    update_hud_timers = function(state)
      if not state then
        return
      end
      push_hud_display(state, read_local_mask(), read_now())
    end,
    update_respawn_ui = function(state)
      if not is_panel_alive() then
        return
      end
      spoke.batch(commit_respawn_state, state)
    end,
    prompt_goods = function(goodsId)
      prompt_goods(e, goodsId)
    end,
    update_leader_arrow = function(spec)
      safe_view_call("HudView", hudView.UpdateLeaderArrow, hudView, spec)
    end,
    update_leader_state = function(leaderState)
      local boards = leaderboardsState:now() or (stateBox.hud and stateBox.hud:get_leaderboards() or nil)
      safe_view_call("HudView", hudView.UpdateMiniBoard, hudView, leaderState, boards, localUserId)
    end,
    update_leaderboards = function(boardState)
      if not is_panel_alive() then
        return
      end
      local leader = boardState and boardState.leader or nil
      safe_view_call("HudView", hudView.UpdateMiniBoard, hudView, leader, boardState, localUserId)
      if boardState ~= nil and is_panel_alive() then
        spoke.batch(commit_leaderboards_state, boardState)
      end
    end,
    on_fx_event = function(ev)
      safe_view_call("HudView", hudView.PushFxEvent, hudView, ev, localUserId, read_now())
    end,
    send_intent = function(payload)
      if intentEvent then
        intentEvent:FireServer(payload)
      end
    end,
  }

  local function sync_hud_display_if_dirty(hudStats, bMask, now)
    if not hudStats or not is_panel_alive() then
      return
    end
    local invulnerableT = timer_tenths(hudStats.invulnerableRemain)
    local stunT = timer_tenths(hudStats.stunRemain)
    local slowT = timer_tenths(hudStats.slowRemain)
    local reforgeT = timer_tenths(hudStats.reforgeRemain)
    if bMask ~= stateBox.lastAppliedMask
      or invulnerableT ~= stateBox.lastInvulnerableT
      or stunT ~= stateBox.lastStunT
      or slowT ~= stateBox.lastSlowT
      or reforgeT ~= stateBox.lastReforgeT
      or hudStats ~= stateBox.lastHudStatsRef then
      push_hud_display(hudStats, bMask, now)
    end
  end

  local function sync_frame(now, dt)
    if not is_panel_alive() then
      return
    end
    sync_viewport_relayout()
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
        attrs[ATTR_INVULNERABLE_END],
        attrs[ATTR_STUN_END],
        attrs[ATTR_SLOW_END],
        attrs[ATTR_REFORGE_END]
      )
      if type(now) == "number" then
        hud:step_time(now)
      end
    else
      stateBox.hasLiveEndAttrs = (type(attrs[ATTR_INVULNERABLE_END]) == "number")
        or (type(attrs[ATTR_STUN_END]) == "number")
        or (type(attrs[ATTR_SLOW_END]) == "number")
        or (type(attrs[ATTR_REFORGE_END]) == "number")
    end

    sync_hud_display_if_dirty(hud and hud:get_hud_state() or nil, bMask, now)
    safe_view_call("HudView", hudView.Step, hudView, now, dt)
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
    rawShowTips = rawShowTips,
  }
end

local function make_se_ui_host(e, rootNode, clientHost, opts, isStudio, uiPanelsDock, isSessionDisposed)
  if not e or not e.game then
    return { mode = "noop", uiHost = {} }
  end
  local world = get_service_safe(e.game, "World")
  if not world or not world.CreateUnit or not rootNode then
    return { mode = "noop", uiHost = {} }
  end
  return make_modular_ui_bridge(e, rootNode, clientHost, opts, isStudio, uiPanelsDock, isSessionDisposed)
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

  local uiBridge = nil
  local uiHost = opts.uiHost
  if not uiHost then
    uiBridge = make_se_ui_host(e, rootNode, clientHost, opts, isStudio, uiPanelsDock, is_session_disposed)
    uiHost = uiBridge.uiHost
  end
  if opts.sendIntent then
    uiHost.send_intent = opts.sendIntent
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
  local prevCombatFx = uiHost.on_combat_fx
  uiHost.on_combat_fx = function(ev)
    if prevCombatFx then
      prevCombatFx(ev)
    end
    local now = worldPort and worldPort.get_server_time and worldPort.get_server_time() or nil
    if renderer then
      renderer:on_combat_fx(ev, now)
    end
    if fxPlayer then
      fxPlayer:handle_event(ev)
    end
  end

  local hud = HudController.new(uiHost)
  renderer = BladeRenderer.new(clientHost, {
    hitboxDebug = opts.hitboxDebug == true,
  })
  local leaderTracker = LeaderTracker.new(clientHost)

  local rawShowTips = (uiBridge and uiBridge.rawShowTips) or make_show_tips_fn(e)
  local isModular = (uiBridge and uiBridge.mode == "modular") == true
  local gmView = (isStudio and isModular and uiBridge and uiBridge.views and uiBridge.views.gm) or nil

  local useItemFn = function(dir)
    local ok, reason = hud:request_use_held_item(dir)
    if not ok and isModular then
      if reason == "dead" then
        rawShowTips("阵亡状态无法使用道具", 1.2)
      elseif reason == "stunned" then
        rawShowTips("眩晕中无法释放道具", 1.2)
      end
    end
    return ok, reason
  end

  if uiHost._bind_controller then
    uiHost._bind_controller(hud, useItemFn)
  end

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
  local function dispatch_state_message(payload)
    hud:on_state_message(payload)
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
    local now = worldPort and worldPort.get_server_time and worldPort.get_server_time() or nil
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
    if uiBridge and uiBridge.sync_frame then
      uiBridge.sync_frame(now, dt)
    elseif type(now) == "number" then
      hud:step_time(now)
    end
    if uiHost.update_leader_arrow then
      local currentLayout = (uiBridge and uiBridge.views and uiBridge.views.hud and uiBridge.views.hud.layout) or nil
      local arrowSpec = leaderTracker:compute(hud:get_leader_state(), snapshots, currentLayout, lx, ly, lz)
      uiHost.update_leader_arrow(arrowSpec)
    end
  end)
  own_session_handle(sessionConnDock, "frame_update", frameConn)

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
