local Spoke = require("common.packages.spoke.api")
local Common = require("client.world_fx.adapter_common")
local WorldPort = require("client.world_fx.world_port")
local VisualsPort = require("client.world_fx.visuals_port")
local FxPort = require("client.world_fx.fx_port")

local WorldAdapter = {}
WorldAdapter.ATTR_KEYS = Common.ATTR_KEYS

local get_env = Common.get_env
local safe_get = Common.safe_get
local get_service_safe = Common.get_service_safe
local disconnect_handle = Common.disconnect_handle

local STATIC_SCOPE_DEFINITION = {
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
}

local staticScopeClassByLifecycle = setmetatable({}, { __mode = "k" })
local function get_static_scope_class(lifecycle)
  local cls = staticScopeClassByLifecycle[lifecycle]
  if cls == nil then
    cls = lifecycle.Epoch.extend("StaticScope", STATIC_SCOPE_DEFINITION)
    staticScopeClassByLifecycle[lifecycle] = cls
  end
  return cls
end

local function read_local_player_prop(players)
  return players.LocalPlayer
end

local function is_dock_alive(dock)
  return dock ~= nil and not dock.is_detached and not dock._is_detaching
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

local function own_handle_list_in_epoch(s, handles)
  if not handles then
    return
  end
  local cleaned = false
  s:on_cleanup(function()
    if cleaned then
      return
    end
    cleaned = true
    for i = #handles, 1, -1 do
      local h = handles[i]
      handles[i] = nil
      disconnect_handle(h)
    end
  end)
end

local function connect_signal_in_epoch(s, sig, fn)
  if sig == nil then
    return nil
  end
  local okField, connectFn = pcall(function()
    return sig.Connect
  end)
  if not okField or type(connectFn) ~= "function" then
    return nil
  end
  local okConn, conn = pcall(connectFn, sig, fn)
  if okConn and conn ~= nil then
    return own_handle_in_epoch(s, conn)
  end
  return nil
end

local function new_static_dock(lifecycle, name)
  local dock = lifecycle.Dock.new(name)
  dock._auto_arm_tick_after_init = false
  return dock
end

function WorldAdapter.new(eOrOpts, isStudio, treeServices, spokeApi, eventGate)
  local e
  if type(eOrOpts) == "table" and (eOrOpts.env ~= nil or eOrOpts.spoke ~= nil or eOrOpts.treeServices ~= nil or eOrOpts.eventGate ~= nil) and eOrOpts.game == nil then
    e = get_env(eOrOpts.env)
    isStudio = eOrOpts.isStudio
    treeServices = eOrOpts.treeServices
    spokeApi = eOrOpts.spoke
    eventGate = eOrOpts.eventGate
  else
    e = get_env(eOrOpts)
  end

  local lifecycle = spokeApi or Spoke
  local StaticScope = get_static_scope_class(lifecycle)
  local g = e.game
  local World = get_service_safe(g, "World")
  local Players = get_service_safe(g, "Players")
  local SoundService = get_service_safe(g, "SoundService")
  local CameraService = get_service_safe(g, "CameraService")
  local UserInputService = get_service_safe(g, "UserInputService")
  local SceneGui = get_service_safe(g, "SceneGui")
  local enumsLib = e.Enums
  local vec2New = e.Vector2 and e.Vector2.New or nil
  local vec3New = e.Vector3 and e.Vector3.New or nil
  local color3FromRGB = e.Color3 and e.Color3.FromRGB or nil
  local cframeLib = e.CFrame
  local cframeNew = cframeLib and cframeLib.New or nil
  local cframeLookAlong = cframeLib and cframeLib.LookAlong or nil

  local hostDisposed = false
  local docks = {
    world = nil,
    container = nil,
    unit_attr = nil,
    unit_id = nil,
    drop_attr = nil,
    followed_fx = nil,
    world_fx = nil,
  }

  local clientHostTree = lifecycle.SpokeTree.spawn("ClientHostTree", StaticScope.new("ClientHostRoot", function(s)
    docks.world = s:call(new_static_dock(lifecycle, "WorldHost"))
    docks.container = s:call(new_static_dock(lifecycle, "Containers"))
    docks.unit_attr = s:call(new_static_dock(lifecycle, "UnitAttrs"))
    docks.unit_id = s:call(new_static_dock(lifecycle, "UnitIds"))
    docks.drop_attr = s:call(new_static_dock(lifecycle, "DropAttrs"))
    docks.followed_fx = s:call(new_static_dock(lifecycle, "FollowedFx"))
    docks.world_fx = s:call(new_static_dock(lifecycle, "WorldFx"))
  end), treeServices)

  local cachedLocalPlayer = safe_get(Players, "LocalPlayer")
  local cachedLocalUserId = safe_get(cachedLocalPlayer, "UserId")

  local function resolve_local_player()
    if cachedLocalPlayer ~= nil then
      return cachedLocalPlayer
    end
    if Players ~= nil then
      if type(Players) == "table" and getmetatable(Players) == nil then
        cachedLocalPlayer = Players.LocalPlayer
      else
        local okLp, lp = pcall(read_local_player_prop, Players)
        if okLp then
          cachedLocalPlayer = lp
        end
      end
      if cachedLocalPlayer ~= nil and cachedLocalUserId == nil then
        cachedLocalUserId = safe_get(cachedLocalPlayer, "UserId")
      end
    end
    return cachedLocalPlayer
  end

  local function get_cached_local_user_id()
    return cachedLocalUserId
  end

  local function set_cached_local_user_id(uid)
    cachedLocalUserId = uid
  end

  local function check_dock_alive(dockName)
    return not hostDisposed and is_dock_alive(docks[dockName])
  end

  local function mount_dock(dockName, key, label, setupFn)
    local dock = docks[dockName]
    if hostDisposed or not is_dock_alive(dock) then
      return false
    end
    dock:call(key, StaticScope.new(label, function(s)
      setupFn({
        own_handle_list = function(handles)
          return own_handle_list_in_epoch(s, handles)
        end,
        connect_signal = function(sig, fn)
          return connect_signal_in_epoch(s, sig, fn)
        end,
        on_cleanup = function(fn)
          if type(fn) ~= "function" then
            return
          end
          local cleaned = false
          s:on_cleanup(function()
            if not cleaned then
              cleaned = true
              fn()
            end
          end)
        end,
      })
    end))
    return true
  end

  local function drop_dock(dockName, key)
    local dock = docks[dockName]
    if not hostDisposed and is_dock_alive(dock) then
      dock:drop(key)
    end
  end

  local targetInvalidatedListeners = {}
  local function on_target_invalidated(fn)
    if type(fn) == "function" then
      targetInvalidatedListeners[#targetInvalidatedListeners + 1] = fn
    end
  end

  local function notify_target_invalidated(userId, oldUnit)
    if hostDisposed then
      return
    end
    for i = 1, #targetInvalidatedListeners do
      targetInvalidatedListeners[i](userId, oldUnit)
    end
  end

  local ctx = {
    env = e,
    World = World,
    Players = Players,
    SoundService = SoundService,
    CameraService = CameraService,
    UserInputService = UserInputService,
    SceneGui = SceneGui,
    enumsLib = enumsLib,
    vec2New = vec2New,
    vec3New = vec3New,
    color3FromRGB = color3FromRGB,
    cframeLib = cframeLib,
    cframeNew = cframeNew,
    cframeLookAlong = cframeLookAlong,
    isStudioFlag = (isStudio == true),
    hostDisposed = false,
    eventGate = eventGate,
    resolve_local_player = resolve_local_player,
    get_cached_local_user_id = get_cached_local_user_id,
    set_cached_local_user_id = set_cached_local_user_id,
    is_dock_alive = check_dock_alive,
    mount_dock = mount_dock,
    drop_dock = drop_dock,
    on_target_invalidated = on_target_invalidated,
    notify_target_invalidated = notify_target_invalidated,
  }

  local world, worldBridge = WorldPort.create(ctx)
  local visuals, visualsCtrl = VisualsPort.create(ctx, worldBridge)
  local fx, fxCtrl = FxPort.create(ctx, worldBridge)

  local adapter = {
    world = world,
    visuals = visuals,
    fx = fx,
  }

  function adapter.destroy()
    if not hostDisposed then
      visualsCtrl.dispose_active()
      hostDisposed = true
      ctx.hostDisposed = true
      ctx.eventGate = nil
      clientHostTree:dispose()
      docks.world = nil
      docks.container = nil
      docks.unit_attr = nil
      docks.unit_id = nil
      docks.drop_attr = nil
      docks.followed_fx = nil
      docks.world_fx = nil
      targetInvalidatedListeners = {}
    end
    worldBridge.reset()
    visualsCtrl.reset()
    fxCtrl.reset()
    cachedLocalPlayer = nil
  end

  return adapter
end

return WorldAdapter
