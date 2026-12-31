local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local ArchiveValues = KernelApi.ArchiveValues
local LeaderboardRows = KernelApi.LeaderboardRows
local Protocol = require("common.protocol.api").Protocol
local Rng = require("server.core.api").Rng
local Runtime = require("server.app.runtime")
local SettlementProbe = require("server.app.settlement_probe")
local spoke = require("common.packages.spoke.api")

local Host = {}

local CUSTOM_EVENT_FIELD_KEYS = { "CustomField01", "CustomField02", "CustomField03" }
local CUSTOM_EVENT_MAX_NAME_LEN = 50
local CUSTOM_EVENT_MAX_STR_LEN = 200

local function truncate_utf8_safe(str, maxBytes)
  if #str <= maxBytes then
    return str
  end
  local cut = maxBytes
  while cut > 0 do
    local b = string.byte(str, cut)
    if b < 128 or b >= 192 then
      break
    end
    cut = cut - 1
  end
  if cut <= 0 then
    return string.sub(str, 1, maxBytes)
  end
  local lead = string.byte(str, cut)
  local needed = 1
  if lead >= 240 then
    needed = 4
  elseif lead >= 224 then
    needed = 3
  elseif lead >= 192 then
    needed = 2
  end
  if cut + needed - 1 > maxBytes then
    cut = cut - 1
  end
  if cut <= 0 then
    return ""
  end
  return string.sub(str, 1, cut)
end

local function sanitize_custom_event_args(eventName, value, customData)
  if type(eventName) ~= "string" or eventName == "" then
    return nil
  end
  local cleanName = eventName:gsub("[^%w_]", "_")
  if #cleanName > CUSTOM_EVENT_MAX_NAME_LEN then
    cleanName = string.sub(cleanName, 1, CUSTOM_EVENT_MAX_NAME_LEN)
  end
  if cleanName == "" then
    return nil
  end
  local cleanVal = 1.0
  if value ~= nil then
    if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
      return nil
    end
    cleanVal = value
  end
  local cleanData = {}
  if type(customData) == "table" then
    for i = 1, #CUSTOM_EVENT_FIELD_KEYS do
      local k = CUSTOM_EVENT_FIELD_KEYS[i]
      local v = customData[k]
      local vt = type(v)
      if vt == "string" then
        local cleaned = v:gsub("[,\"\r\n]", "_")
        cleanData[k] = truncate_utf8_safe(cleaned, CUSTOM_EVENT_MAX_STR_LEN)
      elseif vt == "boolean" then
        cleanData[k] = v
      elseif vt == "number" and v == v and v > -math.huge and v < math.huge then
        cleanData[k] = v
      end
    end
  end
  return cleanName, cleanVal, cleanData
end

local function player_session_key(userId)
  return type(userId) .. ":" .. tostring(userId)
end

local StaticScope = spoke.Epoch.extend("StaticScope", {
  auto_arm_tick_after_init = false,
  constructor = function(self, block)
    if block ~= nil and type(block) ~= "function" then
      error("StaticScope.new expects a block function", 2)
    end
    self._block = block
  end,
  init = function(self, s)
    local block = self._block
    self._block = nil
    if block ~= nil then
      block(s)
    end
    return nil
  end,
})

local function new_static_dock(name)
  local dock = spoke.Dock.new(name)
  dock._auto_arm_tick_after_init = false
  return dock
end

local function connect_signal(s, signal, fn)
  if not signal then
    return nil
  end
  local okConnectField, connectFn = pcall(function()
    return signal.Connect
  end)
  if not okConnectField or type(connectFn) ~= "function" then
    return nil
  end
  local okConn, conn = pcall(connectFn, signal, fn)
  if not okConn or conn == nil then
    return nil
  end
  local disconnected = false
  s:on_cleanup(function()
    if not disconnected then
      disconnected = true
      local okDisconnectField, disconnectFn = pcall(function()
        return conn.Disconnect
      end)
      if okDisconnectField and type(disconnectFn) == "function" then
        pcall(disconnectFn, conn)
      end
    end
  end)
  return conn
end


local function get_env(env)
  if env then
    return env
  end
  return {
    game = game,
    Vector3 = Vector3,
    CFrame = CFrame,
    Color = Color,
    Color3 = Color3,
    DataStoreGetOptions = DataStoreGetOptions,
    Enums = Enums,
    RaycastParams = RaycastParams,
    RemoteEvent = RemoteEvent,
  }
end

local function find_character(Players, trackedPlayers, userId)
  local player = trackedPlayers[userId] or (Players and Players:GetPlayerByUserId(userId))
  if not player then
    return nil, nil
  end
  return player, player.Character
end

local function is_object_like(v)
  local t = type(v)
  return t == "table" or (t ~= "nil" and t ~= "boolean" and t ~= "number" and t ~= "string" and t ~= "function" and t ~= "thread")
end

local function extract_player_user_id(player)
  if player == nil then
    return nil
  end
  local pt = type(player)
  if pt == "number" or pt == "string" then
    return player
  end
  if is_object_like(player) then
    local ok, uid = pcall(function()
      return player.UserId
    end)
    if ok and uid ~= nil then
      return uid
    end
    local okLower, uidLower = pcall(function()
      return player.userId
    end)
    if okLower and uidLower ~= nil then
      return uidLower
    end
  end
  return nil
end

local function read_field_safe(obj, key)
  if not is_object_like(obj) then
    return nil
  end
  local ok, val = pcall(function()
    return obj[key]
  end)
  if ok then
    return val
  end
  return nil
end

-- SE DataStore GetAsync/SetAsync 为 Awaitable，须在可挂起协程中调用。
local function run_on_yieldable_thread(gameRef, fn)
  local okYieldable, yieldable = pcall(function()
    return coroutine and coroutine.isyieldable and coroutine.isyieldable()
  end)
  if okYieldable and yieldable == true then
    fn()
    return
  end
  local okTask, taskService = pcall(function()
    return gameRef and gameRef:GetService("Task")
  end)
  local spawnFn = (okTask and taskService) and read_field_safe(taskService, "Spawn") or nil
  if type(spawnFn) == "function" and pcall(spawnFn, taskService, fn) then
    return
  end
  fn()
end

local function new_remote_event_safe(e, name)
  local remote = e and e.RemoteEvent
  if not remote then
    return nil
  end
  local newFn = read_field_safe(remote, "New")
  if type(newFn) ~= "function" then
    return nil
  end
  local ok, event = pcall(newFn, name)
  if ok and event ~= nil then
    return event
  end
  local okWithSelf, selfEvent = pcall(newFn, remote, name)
  if okWithSelf then
    return selfEvent
  end
  return nil
end

local function pick_tx_id_from_obj(obj)
  if obj == nil then
    return nil
  end
  local ot = type(obj)
  if ot == "string" or ot == "number" then
    return tostring(obj)
  end
  if is_object_like(obj) then
    for _, field in ipairs({ "txId", "transactionId", "orderId", "TxId", "TransactionId", "OrderId" }) do
      local v = read_field_safe(obj, field)
      if v ~= nil and v ~= "" then
        return tostring(v)
      end
    end
  end
  return nil
end

local function extract_purchase_args(goodsArg, txArg)
  local goodsId = goodsArg
  local txId = pick_tx_id_from_obj(txArg)
  if is_object_like(goodsArg) then
    local resolvedId = read_field_safe(goodsArg, "goodsId") or read_field_safe(goodsArg, "id")
    if resolvedId ~= nil then
      goodsId = resolvedId
    end
    if not txId then
      txId = pick_tx_id_from_obj(goodsArg)
    end
  end
  return goodsId, txId
end

local function create_host_internal(rawEnv)
  local e = get_env(rawEnv)
  local g = e.game
  local World = g:GetService("World")
  local Players = g:GetService("Players")
  local PhysicsService = g:GetService("PhysicsService")

  local trackedPlayers = {}
  local trackedChars = {}
  local archiveSessionTokens = {}
  local trackedIceUnits = {}
  local trackedWorldDrops = {}
  local dropRenderPools = {}
  local dropVisualKeys = {}
  local dropSyncCache = setmetatable({}, { __mode = "k" })
  local pooledDropCount = 0
  local charSyncCache = setmetatable({}, { __mode = "k" })
  local dummyContainer = nil
  local botContainer = nil
  local permStore = nil
  local fxEvent = nil
  local uiEvent = nil

  local clock = {}
  local world = {}
  local net = {}
  local storage = {}
  local platform = {}

  local host = {
    clock = clock,
    world = world,
    net = net,
    storage = storage,
    platform = platform,
  }
  local trackers = {
    players = trackedPlayers,
    chars = trackedChars,
    archiveSessionTokens = archiveSessionTokens,
  }

  local initSeed
  local okTime, serverNow = pcall(function()
    return World and World.GetServerTime and World:GetServerTime() or nil
  end)
  if okTime and type(serverNow) == "number" then
    initSeed = math.floor(serverNow * 1000) + 1
  else
    initSeed = 1
  end
  local hostRng = Rng.new(initSeed)

  function clock.now()
    return World:GetServerTime()
  end

  function clock.rand()
    return hostRng.nextFloat()
  end

  local function ensure_char_cache(char)
    local cache = charSyncCache[char]
    if not cache then
      cache = { attrs = {} }
      charSyncCache[char] = cache
    end
    return cache
  end

  local function apply_climb_gate(cache, ctrl, enabled)
    cache.climbEnabled = enabled
    ctrl.ClimbEnabled = enabled
    local stateType = e.Enums and e.Enums.ControllerStateType
    if stateType and stateType.Climbing ~= nil and ctrl.SetStateEnabled then
      ctrl:SetStateEnabled(stateType.Climbing, enabled)
    end
  end

  local function hide_native_overhead(ctrl)
    if not ctrl then
      return
    end
    local displayEnum = e.Enums and e.Enums.DisplayDistanceType
    local hpBarEnum = e.Enums and e.Enums.HpBarShowMode
    local displayNone = displayEnum and displayEnum.None
    if displayNone == nil then
      displayNone = 0
    end
    local hpBarNone = hpBarEnum and hpBarEnum.None
    if hpBarNone == nil then
      hpBarNone = 0
    end
    pcall(function()
      ctrl.DisplayDistanceType = displayNone
    end)
    pcall(function()
      ctrl.HPBarShowMode = hpBarNone
    end)
  end

  local function apply_controller_state(cache, ctrl, stateType, cacheKey, stateName, enabled, force)
    if enabled == nil or not stateType or not ctrl.SetStateEnabled then
      return
    end
    if not force and cache[cacheKey] == enabled then
      return
    end
    local st = stateType[stateName]
    if st ~= nil then
      cache[cacheKey] = enabled
      ctrl:SetStateEnabled(st, enabled)
    end
  end

  function world.configure_character(userId)
    local _, char = find_character(Players, trackedPlayers, userId)
    if not char then
      return
    end
    local ctrl = char.Controller
    if not ctrl then
      return
    end
    hide_native_overhead(ctrl)
    local cache = ensure_char_cache(char)
    local tp = trackedPlayers[userId]
    local isBot = Config.is_bot_user_id(userId) or (type(tp) == "table" and tp.isBot == true)
    local isVirtual = Config.is_virtual_user_id(userId)
      or (type(tp) == "table" and (tp.isBot == true or tp.isDummy == true))
    local climbEnabled = not isVirtual
    if Config.CLIMB_SPEED ~= nil then
      pcall(function()
        ctrl.ClimbSpeed = Config.CLIMB_SPEED
      end)
    end
    ctrl.LiftedEnabled = false
    if isBot then
      pcall(function()
        ctrl.InertiaEnabled = false
      end)
    end
    local stateType = e.Enums and e.Enums.ControllerStateType
    if stateType and ctrl.SetStateEnabled then
      for _, stateName in ipairs(Config.DISABLED_CONTROLLER_STATES) do
        local st = stateType[stateName]
        if st ~= nil then
          ctrl:SetStateEnabled(st, false)
        end
      end
      apply_controller_state(cache, ctrl, stateType, "jumpingEnabled", "Jumping", true, true)
      apply_controller_state(cache, ctrl, stateType, "rollEnabled", "EggyRoll", true, true)
      apply_controller_state(cache, ctrl, stateType, "rushEnabled", "EggyRush", true, true)
    end
    apply_climb_gate(cache, ctrl, climbEnabled)
  end

  local cachedUserdataGetPos = nil
  local userdataYawProbed = false
  local userdataGetYaw = nil

  local function resolve_char_fast(userId)
    local tp = trackedPlayers[userId]
    if tp then
      local c = tp.Character
      if c then
        return c
      end
    end
    if Players and Players.GetPlayerByUserId then
      local p = Players:GetPlayerByUserId(userId)
      if p then
        return p.Character
      end
    end
    return nil
  end

  function world.get_player_xyz(userId)
    local char = resolve_char_fast(userId)
    if not char then
      return nil
    end
    local pos
    if type(char) == "table" then
      pos = char:GetPosition()
    else
      if not cachedUserdataGetPos then
        cachedUserdataGetPos = char.GetPosition
      end
      pos = cachedUserdataGetPos(char)
    end
    return pos.x, pos.y, pos.z
  end

  function world.get_player_position(userId)
    local char = resolve_char_fast(userId)
    if not char then
      return nil
    end
    local pos, yaw
    if type(char) == "table" then
      pos = char:GetPosition()
      yaw = char.GetYaw and char:GetYaw() or 0.0
    else
      if not cachedUserdataGetPos then
        cachedUserdataGetPos = char.GetPosition
      end
      pos = cachedUserdataGetPos(char)
      if not userdataYawProbed then
        userdataYawProbed = true
        local okYaw, fn = pcall(function() return char.GetYaw end)
        if okYaw and type(fn) == "function" then
          userdataGetYaw = fn
        end
      end
      yaw = userdataGetYaw and userdataGetYaw(char) or 0.0
    end
    return pos.x, pos.y, pos.z, yaw
  end

  function world.get_player_forward(userId)
    local _, char = find_character(Players, trackedPlayers, userId)
    if not char then
      return nil
    end
    if char.GetPivot then
      local pivot = char:GetPivot()
      local look = pivot and pivot.LookVector
      if look and (look.x * look.x + look.z * look.z) > 1e-8 then
        local len = math.sqrt(look.x * look.x + look.z * look.z)
        return look.x / len, look.z / len
      end
    end
    if char.GetRotation then
      local rot = char:GetRotation()
      local fwd = rot and rot.GetForward and rot:GetForward()
      if fwd and (fwd.x * fwd.x + fwd.z * fwd.z) > 1e-8 then
        local len = math.sqrt(fwd.x * fwd.x + fwd.z * fwd.z)
        return fwd.x / len, fwd.z / len
      end
    end
    local yaw = char.GetYaw and char:GetYaw() or 0.0
    return math.cos(yaw), math.sin(yaw)
  end

  function world.teleport_player(userId, x, y, z)
    local _, char = find_character(Players, trackedPlayers, userId)
    if not char then
      return
    end
    char:SetPosition(e.Vector3.New(x, y, z))
  end

  function world.move_player(userId, dirX, dirZ)
    local char = resolve_char_fast(userId)
    if not char then
      return
    end
    local dx = dirX or 0.0
    local dz = dirZ or 0.0
    local ctrl = char.Controller
    if ctrl and ctrl.Move then
      ctrl:Move(e.Vector3.New(dx, 0.0, dz), false)
    end
  end

  function world.jump_player(userId)
    local char = resolve_char_fast(userId)
    if not char then
      return
    end
    local ctrl = char.Controller
    if ctrl and ctrl.Jump then
      ctrl:Jump()
    end
  end

  function world.set_climb_enabled(userId, enabled)
    local char = resolve_char_fast(userId)
    if not char then
      return false
    end
    local ctrl = char.Controller
    if not ctrl then
      return false
    end
    local cache = ensure_char_cache(char)
    local tp = trackedPlayers[userId]
    local isDummy = Config.is_dummy_user_id(userId) or (type(tp) == "table" and tp.isDummy == true)
    if isDummy then
      if cache.climbEnabled ~= false then
        apply_climb_gate(cache, ctrl, false)
      end
      return false
    end
    local isBot = Config.is_bot_user_id(userId) or (type(tp) == "table" and tp.isBot == true)
    if not isBot then
      return cache.climbEnabled ~= false
    end
    local wantEnabled = (enabled == true)
    if wantEnabled and (
      cache.jumpingEnabled == false
      or cache.rollEnabled == false
      or cache.visible == false
      or char.Visible == false
    ) then
      wantEnabled = false
    end
    if cache.climbEnabled == wantEnabled then
      return wantEnabled
    end
    apply_climb_gate(cache, ctrl, wantEnabled)
    return wantEnabled
  end

  function world.roll_player(userId)
    local char = resolve_char_fast(userId)
    if not char then
      return false
    end
    local tp = trackedPlayers[userId]
    if Config.is_dummy_user_id(userId) or (type(tp) == "table" and tp.isDummy == true) then
      return false
    end
    local cache = charSyncCache[char]
    if char.Visible == false or (cache and (
      cache.visible == false
      or cache.rollEnabled == false
      or cache.jumpingEnabled == false
    )) then
      return false
    end
    local ctrl = char.Controller
    if ctrl and ctrl.Fling then
      ctrl:Fling()
      return true
    end
    return false
  end

  local raycastParams = nil
  local raycastExcludes = {}
  local raycastSeen = {}
  local raycastExcludesDirty = true
  function trackers.mark_raycast_excludes_dirty()
    raycastExcludesDirty = true
  end

  function world.raycast_static(ox, oy, oz, dx, dy, dz)
    if not PhysicsService or not e.RaycastParams then
      return nil
    end
    if raycastExcludesDirty then
      local seen = raycastSeen
      for unit in pairs(seen) do seen[unit] = nil end
      local writeIndex = 0
      for _, player in pairs(Players:GetPlayers()) do
        if player.Character and not seen[player.Character] then
          seen[player.Character] = true
          writeIndex = writeIndex + 1
          raycastExcludes[writeIndex] = player.Character
        end
      end
      for _, charUnit in pairs(trackedChars) do
        if charUnit and not seen[charUnit] then
          seen[charUnit] = true
          writeIndex = writeIndex + 1
          raycastExcludes[writeIndex] = charUnit
        end
      end
      for _, iceUnit in pairs(trackedIceUnits) do
        if iceUnit and not seen[iceUnit] then
          seen[iceUnit] = true
          writeIndex = writeIndex + 1
          raycastExcludes[writeIndex] = iceUnit
        end
      end
      for i = writeIndex + 1, #raycastExcludes do
        raycastExcludes[i] = nil
      end
      raycastExcludesDirty = false
      if raycastParams then
        raycastParams.FilterDescendantsInstances = raycastExcludes
      end
    end
    if not raycastParams then
      raycastParams = e.RaycastParams.New()
      if e.Enums and e.Enums.RaycastFilterType then
        raycastParams.FilterType = e.Enums.RaycastFilterType.Exclude
      end
      raycastParams.FilterDescendantsInstances = raycastExcludes
    end
    local params = raycastParams
    local probe = SettlementProbe.active
    if probe then probe.raycasts = probe.raycasts + 1 end
    local res = PhysicsService:Raycast(
      e.Vector3.New(ox, oy, oz),
      e.Vector3.New(dx, dy, dz),
      params
    )
    if not res then
      return nil
    end
    return {
      hit = true,
      x = res.Position.x,
      y = res.Position.y,
      z = res.Position.z,
      distance = res.Distance,
    }
  end

  function world.sync_player(userId, attrs, controllerProps)
    local _, char = find_character(Players, trackedPlayers, userId)
    if not char then
      return
    end
    local cache = ensure_char_cache(char)
    if attrs and char.SetAttribute then
      local cachedAttrs = cache.attrs
      local healthVerKey = Config.ATTRS.HEALTH_VER
      local healthKey = Config.ATTRS.HEALTH
      local maxHealthKey = Config.ATTRS.MAX_HEALTH
      for k, v in pairs(attrs) do
        if k ~= healthVerKey and k ~= healthKey and k ~= maxHealthKey and cachedAttrs[k] ~= v then
          cachedAttrs[k] = v
          char:SetAttribute(k, v)
        end
      end
      -- SE 逐键复制顺序无保证：生命版本变化必须同拍全量重写 hp/max，版本号最后写入供客户端配对提交。
      local healthVer = attrs[healthVerKey]
      if healthVer ~= nil and cachedAttrs[healthVerKey] ~= healthVer then
        if attrs[healthKey] ~= nil then
          cachedAttrs[healthKey] = attrs[healthKey]
          char:SetAttribute(healthKey, attrs[healthKey])
        end
        if attrs[maxHealthKey] ~= nil then
          cachedAttrs[maxHealthKey] = attrs[maxHealthKey]
          char:SetAttribute(maxHealthKey, attrs[maxHealthKey])
        end
        cachedAttrs[healthVerKey] = healthVer
        char:SetAttribute(healthVerKey, healthVer)
      end
    end
    if controllerProps then
      local ctrl = char.Controller
      local tp = trackedPlayers[userId]
      local isVirtual = Config.is_virtual_user_id(userId)
        or (type(tp) == "table" and (tp.isBot == true or tp.isDummy == true))
      if ctrl then
        if controllerProps.maxHealth ~= nil and cache.maxHealth ~= controllerProps.maxHealth then
          cache.maxHealth = controllerProps.maxHealth
          ctrl.MaxHealth = controllerProps.maxHealth
        end
        if controllerProps.health ~= nil then
          -- 引擎原生 Health 一旦归零：开启 Dead 会触发 5s 自动 OnReborn 重置 Visible=true，
          -- 禁用 Dead 则会把引擎 Health 永久锁死在 0；因此引擎侧保底写 >= 1，业务血量仍以 Lua/HUD 为准。
          local engineHealth = math.max(1, controllerProps.health)
          if cache.health ~= engineHealth then
            cache.health = engineHealth
            ctrl.Health = engineHealth
          end
        end
        if controllerProps.walkSpeed ~= nil and cache.walkSpeed ~= controllerProps.walkSpeed then
          cache.walkSpeed = controllerProps.walkSpeed
          ctrl.WalkSpeed = controllerProps.walkSpeed
        end
        local stateType = e.Enums and e.Enums.ControllerStateType
        local rollEnabled = controllerProps.rollEnabled
        if rollEnabled == nil then
          rollEnabled = controllerProps.jumpingEnabled
        end
        apply_controller_state(cache, ctrl, stateType, "jumpingEnabled", "Jumping", controllerProps.jumpingEnabled, false)
        apply_controller_state(cache, ctrl, stateType, "rollEnabled", "EggyRoll", rollEnabled, false)
        apply_controller_state(cache, ctrl, stateType, "rushEnabled", "EggyRush", controllerProps.jumpingEnabled, false)
        if isVirtual and cache.climbEnabled == true and (
          controllerProps.jumpingEnabled == false
          or rollEnabled == false
          or controllerProps.visible == false
        ) then
          apply_climb_gate(cache, ctrl, false)
        end
      end
      if controllerProps.visible ~= nil and cache.visible ~= controllerProps.visible then
        cache.visible = controllerProps.visible
        char.Visible = controllerProps.visible
        if controllerProps.visible then
          if char.AddCollisionWithGroup then
            pcall(char.AddCollisionWithGroup, char, "Character")
            pcall(char.AddCollisionWithGroup, char, "Creature")
          end
        else
          if char.RemoveCollisionWithGroup then
            pcall(char.RemoveCollisionWithGroup, char, "Character")
            pcall(char.RemoveCollisionWithGroup, char, "Creature")
          end
        end
      end
      if controllerProps.scale ~= nil and cache.scale ~= controllerProps.scale then
        local s = controllerProps.scale
        local scaleVec = (e.Vector3 and e.Vector3.New) and e.Vector3.New(s, s, s) or nil
        local applied = false
        if scaleVec ~= nil and char.SetScale then
          applied = pcall(char.SetScale, char, scaleVec)
        end
        if not applied and scaleVec ~= nil then
          applied = pcall(function()
            char.Scale = scaleVec
          end)
        end
        if applied then
          cache.scale = s
        end
      end
      if controllerProps.fresnel and char.EnableFresnelEffect then
        local f = controllerProps.fresnel
        local col = f.color or {}
        local rgb = (col.r or 255) * 65536 + (col.g or 255) * 256 + (col.b or 255)
        if cache.fresnelScale ~= f.scale or cache.fresnelRgb ~= rgb or cache.fresnelIntensity ~= f.intensity then
          cache.fresnelScale = f.scale
          cache.fresnelRgb = rgb
          cache.fresnelIntensity = f.intensity
          pcall(char.EnableFresnelEffect, char, f.scale, rgb, f.intensity)
        end
      end
    end
  end

  local function ensure_dummy_container()
    if not World then
      return nil
    end
    if World.FindFirstChild then
      local ok, found = pcall(World.FindFirstChild, World, Config.GM_DUMMY_CONTAINER_NAME)
      if ok and found then
        dummyContainer = found
        return found
      end
    elseif dummyContainer then
      return dummyContainer
    end
    if World.CreateUnit then
      local ok, created = pcall(World.CreateUnit, World, "Folder", {
        Name = Config.GM_DUMMY_CONTAINER_NAME,
      })
      if ok and created then
        dummyContainer = created
        return created
      end
    end
    return nil
  end

  function world.create_dummy_unit(dummyUid, name, x, y, z)
    if not World or not World.CreateUnit then
      return nil
    end
    local container = ensure_dummy_container()
    local props = {
      Name = "Dummy_" .. tostring(dummyUid),
      Position = e.Vector3.New(x, y, z),
      EnableController = true,
      EnableAppearance = true,
    }
    if container then
      props.Parent = container
    end
    local unit = World:CreateUnit("EggyUnit", props)
    if unit then
      if container then
        pcall(function()
          unit.Parent = container
        end)
      end
      if unit.SetAttribute then
        unit:SetAttribute(Config.ATTRS.IS_DUMMY, true)
        unit:SetAttribute(Config.ATTRS.DUMMY_ID, dummyUid)
      end
      local dummyLabel = name or tostring(dummyUid)
      trackedPlayers[dummyUid] = {
        UserId = dummyUid,
        Character = unit,
        isDummy = true,
        GetName = function()
          return dummyLabel
        end,
      }
      trackedChars[dummyUid] = unit
      raycastExcludesDirty = true
    end
    return unit
  end

  local function ensure_bot_container()
    if not World then
      return nil
    end
    if World.FindFirstChild then
      local ok, found = pcall(World.FindFirstChild, World, Config.BOT_CONTAINER_NAME)
      if ok and found then
        botContainer = found
        return found
      end
    elseif botContainer then
      return botContainer
    end
    if World.CreateUnit then
      local ok, created = pcall(World.CreateUnit, World, "Folder", {
        Name = Config.BOT_CONTAINER_NAME,
      })
      if ok and created then
        botContainer = created
        return created
      end
    end
    return nil
  end

  function world.create_bot_unit(botUid, displayName, x, y, z, appearanceSpec)
    if not World or not World.CreateUnit then
      return nil
    end
    local container = ensure_bot_container()
    local props = {
      Name = "Bot_" .. tostring(botUid),
      Position = e.Vector3.New(x, y, z),
      EnableController = true,
      EnableAppearance = true,
    }
    if container then
      props.Parent = container
    end
    if type(appearanceSpec) == "table" and appearanceSpec.skinId and appearanceSpec.skinId ~= "" then
      props.SkinId = appearanceSpec.skinId
    end
    local unit = World:CreateUnit("EggyUnit", props)
    if unit then
      if container then
        pcall(function()
          unit.Parent = container
        end)
      end
      if unit.SetAttribute then
        unit:SetAttribute(Config.ATTRS.IS_BOT, true)
        unit:SetAttribute(Config.ATTRS.DUMMY_ID, botUid)
        unit:SetAttribute(Config.ATTRS.UNIT_ID, botUid)
      end
      local botLabel = displayName or tostring(botUid)
      trackedPlayers[botUid] = {
        UserId = botUid,
        Character = unit,
        isBot = true,
        GetName = function()
          return botLabel
        end,
      }
      trackedChars[botUid] = unit
      raycastExcludesDirty = true
    end
    return unit
  end

  function world.destroy_character(userId)
    local player, char = find_character(Players, trackedPlayers, userId)
    local targetChar = char or trackedChars[userId]
    if targetChar then
      local cache = charSyncCache[targetChar]
      if cache and cache.climbEnabled == true and targetChar.Controller then
        local tp = trackedPlayers[userId]
        local isVirtual = Config.is_virtual_user_id(userId)
          or (type(tp) == "table" and (tp.isBot == true or tp.isDummy == true))
        if isVirtual then
          apply_climb_gate(cache, targetChar.Controller, false)
        end
      end
      charSyncCache[targetChar] = nil
    end
    trackedChars[userId] = nil
    trackedPlayers[userId] = nil
    raycastExcludesDirty = true
    if targetChar and targetChar.Destroy then
      targetChar:Destroy()
    end
    if player then
      player.Character = nil
    end
  end

  local function apply_unit_colors(unit, visual)
    if e.Color3 then
      unit.ModelColor1 = e.Color3.FromRGB(visual.color.r, visual.color.g, visual.color.b)
      unit.ModelColor2 = e.Color3.FromRGB(visual.accentColor.r, visual.accentColor.g, visual.accentColor.b)
    end
    unit.ModelAlpha = visual.alpha
  end

  local function apply_ice_visual(unit, visual, hp, maxHp, rewardKind, rewardId)
    apply_unit_colors(unit, visual)
    if unit.SetAttribute then
      unit:SetAttribute("B_IceKind", visual.kind)
      unit:SetAttribute("B_IceHp", hp)
      unit:SetAttribute("B_IceMaxHp", maxHp)
      if rewardKind ~= nil then
        unit:SetAttribute(Config.ATTRS.ICE_REWARD_KIND, rewardKind)
      end
      if rewardId ~= nil then
        unit:SetAttribute(Config.ATTRS.ICE_REWARD_ID, rewardId)
      end
    end
  end

  function world.upsert_ice_block(id, kind, x, y, z, hp, maxHp, rewardKind, rewardId)
    if not World or not World.CreateUnit then
      return
    end
    local visual = Protocol.ice_visual_spec(kind, hp, maxHp, rewardKind, rewardId)
    local unit = trackedIceUnits[id]
    if not unit then
      local renderY = (y or 0.0) + (visual.offsetY or 0.0)
      local props = {
        Name = "IceBlock_" .. tostring(id),
        Position = e.Vector3.New(x, renderY, z),
        Scale = e.Vector3.New(visual.scale, visual.scale, visual.scale),
        CastShadow = visual.glow,
        CanCollide = true,
        CanQuery = true,
        Climbable = false,
        PhysicsActive = true,
      }
      if e.Enums and e.Enums.BodyType then
        props.BodyType = e.Enums.BodyType.Static
      end
      if visual.meshId and visual.meshId ~= "" then
        props.RenderMeshId = visual.meshId
      end
      if visual.skinId and visual.skinId ~= "" then
        props.SkinId = visual.skinId
      end
      unit = World:CreateUnit("WorldUnit", props)
      trackedIceUnits[id] = unit
      raycastExcludesDirty = true
      if visual.glow and Config.ICE_RARE_EFFECT_ID and Config.ICE_RARE_EFFECT_ID ~= "" then
        local effectY = renderY + (visual.effectOffsetY or 0.0)
        World:CreateUnit("EffectUnit", {
          EffectId = Config.ICE_RARE_EFFECT_ID,
          Parent = unit,
          Position = e.Vector3.New(x, effectY, z),
          Visible = true,
          ForceLoop = true,
          IsMute = true,
        })
      end
    end
    if unit then
      apply_ice_visual(unit, visual, hp, maxHp, rewardKind, rewardId)
    end
  end

  function world.remove_ice_block(id)
    local unit = trackedIceUnits[id]
    trackedIceUnits[id] = nil
    raycastExcludesDirty = true
    if unit and unit.Destroy then
      unit:Destroy()
    end
  end

  local function build_drop_initial_cframe(x, y, z, visual)
    if not e.CFrame or not e.CFrame.New then
      return nil
    end
    local cf = e.CFrame.New(x, y, z)
    local rot = visual and visual.rotationOffset or nil
    if Protocol.is_nonzero_vec3(rot) and e.CFrame.FromEulerAnglesXYZ then
      cf = cf * e.CFrame.FromEulerAnglesXYZ(rot.x or 0.0, rot.y or 0.0, rot.z or 0.0)
    end
    local piv = visual and visual.pivotOffset or nil
    if Protocol.is_nonzero_vec3(piv) then
      cf = cf * e.CFrame.New(-(piv.x or 0.0), -(piv.y or 0.0), -(piv.z or 0.0))
    end
    return cf
  end

  local function sync_drop_attribute(unit, cache, key, value)
    if cache[key] ~= value then
      unit:SetAttribute(key, value)
      cache[key] = value
    end
  end

  local DROP_POOL_REUSE_RADIUS_SQ = 20.0 * 20.0
  local dropPoolSeq = 0

  local function destroy_drop_unit(target)
    dropSyncCache[target] = nil
    if target.Destroy then
      target:Destroy()
    end
    local probe = SettlementProbe.active
    if probe then
      probe.renderDestroyed = probe.renderDestroyed + 1
    end
  end

  local function evict_oldest_pooled_drop()
    local oldestPool = nil
    local oldestSeq = nil
    for _, pool in pairs(dropRenderPools) do
      local head = pool[1]
      if head ~= nil then
        local cache = dropSyncCache[head]
        local seq = (cache and cache.poolSeq) or 0
        if oldestSeq == nil or seq < oldestSeq then
          oldestSeq = seq
          oldestPool = pool
        end
      end
    end
    if not oldestPool then
      return false
    end
    local evictedUnit = table.remove(oldestPool, 1)
    pooledDropCount = pooledDropCount - 1
    destroy_drop_unit(evictedUnit)
    return true
  end

  local function take_nearby_pooled_drop(visualKey, posX, posZ)
    local pool = dropRenderPools[visualKey]
    if not pool or #pool == 0 then
      return nil
    end
    local now = (World and World.GetServerTime) and World:GetServerTime() or 0.0
    local bestIdx = nil
    local bestSettled = false
    local bestDistSq = nil
    for idx = 1, #pool do
      local candidate = pool[idx]
      local cache = dropSyncCache[candidate]
      local homeX = (cache and cache.homeX) or posX
      local homeZ = (cache and cache.homeZ) or posZ
      local lastX = (cache and cache.lastX) or homeX
      local lastZ = (cache and cache.lastZ) or homeZ
      local dhx, dhz = posX - homeX, posZ - homeZ
      local dlx, dlz = posX - lastX, posZ - lastZ
      local homeDistSq = dhx * dhx + dhz * dhz
      local lastDistSq = dlx * dlx + dlz * dlz
      if homeDistSq <= DROP_POOL_REUSE_RADIUS_SQ and lastDistSq <= DROP_POOL_REUSE_RADIUS_SQ then
        local settled = not cache or cache.retiredAt == nil or cache.retiredAt < now
        if bestIdx == nil
          or (settled and not bestSettled)
          or (settled == bestSettled and lastDistSq < bestDistSq)
        then
          bestIdx = idx
          bestSettled = settled
          bestDistSq = lastDistSq
        end
      end
    end
    if not bestIdx then
      return nil
    end
    local picked = table.remove(pool, bestIdx)
    pooledDropCount = pooledDropCount - 1
    return picked
  end

  function world.upsert_world_drop(drop)
    if not World or not World.CreateUnit or not drop then
      return
    end
    local id = drop.id
    local dx = drop.x or 0.0
    local dz = drop.z or 0.0
    local visual = Protocol.loot_drop_visual_spec(drop.rewardKind, drop.rewardId)
    local renderY = (drop.y or 0.0) + (visual.offsetY or 0.0)
    local unit = trackedWorldDrops[id]
    local hasPoseOffset = Protocol.is_nonzero_vec3(visual.rotationOffset)
      or Protocol.is_nonzero_vec3(visual.pivotOffset)
    local visualKey = tostring(visual.meshId or "") .. "|" .. tostring(visual.skinId or "") .. "|"
      .. tostring(visual.scale) .. "|" .. tostring(visual.glow == true)
    dropVisualKeys[id] = visualKey
    local anchor = e.Vector3.New(dx, renderY, dz)
    if not unit then
      unit = take_nearby_pooled_drop(visualKey, dx, dz)
      if unit then
        local restoredCf = unit.PivotTo and build_drop_initial_cframe(dx, renderY, dz, visual) or nil
        if restoredCf then
          unit:PivotTo(restoredCf)
        else
          unit.Position = anchor
        end
      else
        local props = {
          Name = "LootDrop_" .. tostring(id),
          Position = anchor,
          Scale = e.Vector3.New(visual.scale, visual.scale, visual.scale),
          CastShadow = visual.glow == true,
        }
        if visual.meshId and visual.meshId ~= "" then
          props.RenderMeshId = visual.meshId
        end
        if visual.skinId and visual.skinId ~= "" then
          props.SkinId = visual.skinId
        end
        unit = World:CreateUnit("RenderUnit", props)
        local probe = SettlementProbe.active
        if unit and probe then probe.renderCreated = probe.renderCreated + 1 end
        if unit and hasPoseOffset and unit.PivotTo then
          local initCf = build_drop_initial_cframe(dx, renderY, dz, visual)
          if initCf then
            unit:PivotTo(initCf)
          end
        end
      end
      trackedWorldDrops[id] = unit
    elseif unit.PivotTo and e.CFrame then
      local nextCf = hasPoseOffset and build_drop_initial_cframe(dx, renderY, dz, visual)
        or e.CFrame.New(dx, renderY, dz)
      unit:PivotTo(nextCf)
    end
    if unit then
      local cache = dropSyncCache[unit]
      if not cache then
        cache = {}
        dropSyncCache[unit] = cache
      end
      if cache.homeX == nil then
        cache.homeX = dx
        cache.homeZ = dz
      end
      cache.lastX = dx
      cache.lastZ = dz
      cache.retiredAt = nil
      local A = Config.ATTRS
      if cache[A.DROP_KIND] ~= drop.rewardKind or cache[A.DROP_REWARD_ID] ~= drop.rewardId then
        apply_unit_colors(unit, visual)
      end
      if unit.SetAttribute then
        sync_drop_attribute(unit, cache, A.DROP_ANCHOR, anchor)
        sync_drop_attribute(unit, cache, A.DROP_ID, id)
        sync_drop_attribute(unit, cache, A.DROP_KIND, drop.rewardKind)
        sync_drop_attribute(unit, cache, A.DROP_REWARD_ID, drop.rewardId)
        sync_drop_attribute(unit, cache, A.DROP_SOURCE, drop.source or "ice")
        sync_drop_attribute(unit, cache, A.DROP_UNLOCK_AT, drop.unlockAt or 0.0)
        sync_drop_attribute(unit, cache, A.DROP_EXPIRE_AT, drop.expireAt or 0.0)
        sync_drop_attribute(unit, cache, A.DROP_SPAWN_AT, drop.spawnAt or 0.0)
        sync_drop_attribute(unit, cache, A.DROP_ORIGIN_X, drop.originX or drop.x or 0.0)
        sync_drop_attribute(unit, cache, A.DROP_ORIGIN_Z, drop.originZ or drop.z or 0.0)
      end
      -- 池化复用不得改名：SE 引擎把单位改名当作销毁+重建，客户端会收到重复 UnitID 并撤销该单位，
      -- 掉落身份一律由 B_DropId 属性承载。
      unit.ModelVisible = true
    end
  end

  function world.remove_world_drop(id)
    local unit = trackedWorldDrops[id]
    trackedWorldDrops[id] = nil
    if unit then
      unit.ModelVisible = false
      local key = dropVisualKeys[id]
      dropVisualKeys[id] = nil
      local maxPool = Config.MAX_WORLD_DROPS or 0
      if maxPool <= 0 or key == nil then
        destroy_drop_unit(unit)
        return
      end
      while pooledDropCount >= maxPool do
        if not evict_oldest_pooled_drop() then
          destroy_drop_unit(unit)
          return
        end
      end
      local cache = dropSyncCache[unit]
      if not cache then
        cache = {}
        dropSyncCache[unit] = cache
      end
      dropPoolSeq = dropPoolSeq + 1
      cache.poolSeq = dropPoolSeq
      cache.retiredAt = (World and World.GetServerTime) and World:GetServerTime() or 0.0
      local pool = dropRenderPools[key]
      if not pool then
        pool = {}
        dropRenderPools[key] = pool
      end
      pool[#pool + 1] = unit
      pooledDropCount = pooledDropCount + 1
    end
  end

  function net.broadcast_fx(events)
    if not fxEvent and e.RemoteEvent then
      fxEvent = e.RemoteEvent.New(Config.EVENTS.FX)
    end
    if fxEvent then
      fxEvent:FireAllClients({ events = events })
    end
  end

  function net.send_ui(userId, payload)
    if Config.is_virtual_user_id(userId) then
      return
    end
    local tp = trackedPlayers[userId]
    if type(tp) == "table" then
      if tp.isDummy == true or tp.isBot == true then
        return
      end
    elseif read_field_safe(tp, "isDummy") == true or read_field_safe(tp, "isBot") == true then
      return
    end
    if not uiEvent and e.RemoteEvent then
      uiEvent = e.RemoteEvent.New(Config.EVENTS.STATE)
    end
    local player = tp or Players:GetPlayerByUserId(userId)
    if uiEvent and player then
      uiEvent:FireClient(player, payload)
    end
  end

  function net.broadcast_ui(payload)
    if not uiEvent and e.RemoteEvent then
      uiEvent = e.RemoteEvent.New(Config.EVENTS.STATE)
    end
    if uiEvent then
      uiEvent:FireAllClients(payload)
    end
  end

  local function get_perm_store()
    local ds = g:GetService("DataStoreService")
    if not ds then
      return nil, false
    end
    if not permStore then
      local storeName = Config.PERM_STORE_NAME or "Blade100_Perm_v2"
      local ok, store = pcall(function()
        return ds:GetDataStore(storeName)
      end)
      if not ok or not store then
        return nil, true
      end
      permStore = store
    end
    return permStore, true
  end

  local function get_service_safe(name)
    local ok, service = pcall(function()
      return g:GetService(name)
    end)
    if ok then
      return service
    end
    return nil
  end

  local function call_in_yieldable_coroutine(fn)
    local okYieldable, yieldable = pcall(function()
      return coroutine ~= nil and coroutine.isyieldable ~= nil and coroutine.isyieldable()
    end)
    if okYieldable and yieldable == true then
      local ok, result = pcall(fn)
      return ok, result, true
    end
    local taskService = get_service_safe("Task")
    local spawnFn = taskService and read_field_safe(taskService, "Spawn") or nil
    if type(spawnFn) == "function" then
      local box = { done = false, ok = false, result = nil }
      local okSpawn = pcall(spawnFn, taskService, function()
        local ok, result = pcall(fn)
        box.ok = ok
        box.result = result
        box.done = true
      end)
      if okSpawn and box.done then
        return box.ok == true, box.result, true
      end
      return false, "not_yieldable", false
    end
    local ok, result = pcall(fn)
    return ok, result, true
  end

  function storage.load_perm(userId)
    local store, hasService = get_perm_store()
    if not store then
      if hasService then
        local storeName = Config.PERM_STORE_NAME or "Blade100_Perm_v2"
        return nil, false, storeName .. " unavailable"
      end
      return nil, true
    end
    local ok, data, ran = call_in_yieldable_coroutine(function()
      local getOptions = e.DataStoreGetOptions
      if getOptions then
        local options = getOptions.New()
        options.UseCache = false
        return store:GetAsync(tostring(userId), options)
      end
      return store:GetAsync(tostring(userId))
    end)
    if not ran then
      return nil, false, data
    end
    if ok then
      return data, true
    end
    return nil, false, data
  end

  function storage.save_perm(userId, data, mergeRecord)
    local store = get_perm_store()
    if not store then
      return false, "DataStoreService unavailable"
    end
    local function write_store()
      if type(mergeRecord) == "function" and store.UpdateAsync ~= nil then
        local result = store:UpdateAsync(tostring(userId), function(current)
          return mergeRecord(current, data)
        end)
        if result == nil then
          error("perm UpdateAsync returned nil")
        end
      else
        store:SetAsync(tostring(userId), data)
      end
    end
    local okYieldable, yieldable = pcall(function()
      return coroutine ~= nil and coroutine.isyieldable ~= nil and coroutine.isyieldable()
    end)
    if okYieldable and yieldable == true then
      local ok, err = pcall(write_store)
      return ok, err
    end
    local taskService = get_service_safe("Task")
    local spawnFn = taskService and read_field_safe(taskService, "Spawn") or nil
    if type(spawnFn) == "function" then
      local box = { done = false, ok = false, err = nil }
      local okSpawn, spawnRes = pcall(spawnFn, taskService, function()
        local okWrite, writeErr = pcall(write_store)
        box.ok = okWrite
        box.err = writeErr
        box.done = true
      end)
      if not okSpawn or spawnRes == false then
        return false, okSpawn and "task_spawn_rejected" or tostring(spawnRes)
      end
      if box.done then
        return box.ok == true, box.err
      end
      return true, nil
    end
    local ok, err = pcall(write_store)
    return ok, err
  end

  local archiveIdCache = {}
  local storageDegraded = {}

  local function note_storage_degraded(operation, reason)
    local normalized = reason or "unavailable"
    if storageDegraded[operation] ~= normalized then
      storageDegraded[operation] = normalized
    end
  end

  local function clear_storage_degraded(operation)
    if storageDegraded[operation] ~= nil then
      storageDegraded[operation] = nil
    end
  end

  local function lookup_uid_entry(map, userId)
    if type(map) ~= "table" or userId == nil then
      return nil
    end
    local direct = map[userId]
    if direct ~= nil then
      return direct
    end
    local strKey = tostring(userId)
    local byStr = map[strKey]
    if byStr ~= nil then
      return byStr
    end
    local numKey = tonumber(userId)
    if numKey ~= nil then
      return map[numKey]
    end
    return nil
  end

  local function find_online_player(playersSvc, userId)
    if not playersSvc or userId == nil then
      return nil
    end
    local getByUid = read_field_safe(playersSvc, "GetPlayerByUserId")
    if type(getByUid) == "function" then
      local ok, current = pcall(getByUid, playersSvc, userId)
      if ok and current ~= nil then
        return current
      end
      local altUid = (type(userId) == "number") and tostring(userId) or tonumber(userId)
      if altUid ~= nil then
        local okAlt, altCurrent = pcall(getByUid, playersSvc, altUid)
        if okAlt and altCurrent ~= nil then
          return altCurrent
        end
      end
    end
    local getPlayers = read_field_safe(playersSvc, "GetPlayers")
    if type(getPlayers) == "function" then
      local okList, list = pcall(getPlayers, playersSvc)
      if okList and type(list) == "table" then
        local targetStr = tostring(userId)
        for _, candidate in pairs(list) do
          local candUid = extract_player_user_id(candidate)
          if candUid ~= nil and tostring(candUid) == targetStr then
            return candidate
          end
        end
      end
    end
    return nil
  end

  local function resolve_archive_player_ref(player)
    if player == nil then
      return nil
    end
    local userId = extract_player_user_id(player)
    if userId == nil then
      return nil
    end
    local tracked = lookup_uid_entry(trackedPlayers, userId)
    local isRuntimeDescriptor = type(player) == "table"
      and read_field_safe(player, "UserId") == nil and read_field_safe(player, "userId") ~= nil
    local activeToken = lookup_uid_entry(archiveSessionTokens, userId)
    local function validate_runtime_token(currentPlayer)
      local token = read_field_safe(player, "_hostSession")
      if
        type(token) ~= "table"
        or token.active ~= true
        or tostring(token.userId) ~= tostring(userId)
        or token ~= activeToken
        or activeToken == nil
        or activeToken.active ~= true
        or activeToken.player ~= currentPlayer
        or tostring(activeToken.userId) ~= tostring(userId)
      then
        return false
      end
      return true
    end
    local hasOnlineLookup = Players ~= nil
      and (
        type(read_field_safe(Players, "GetPlayerByUserId")) == "function"
        or type(read_field_safe(Players, "GetPlayers")) == "function"
      )
    if hasOnlineLookup then
      local current = find_online_player(Players, userId)
      if current ~= nil then
        if isRuntimeDescriptor then
          if tracked == nil or tracked ~= current then
            return nil
          end
          if not validate_runtime_token(current) then
            return nil
          end
          return current
        end
        if current == player then
          return current
        end
        return nil
      end
      if isRuntimeDescriptor and tracked ~= nil and is_object_like(tracked) and validate_runtime_token(tracked) then
        return tracked
      end
      return nil
    end
    if isRuntimeDescriptor then
      local token = read_field_safe(player, "_hostSession")
      if
        type(token) ~= "table"
        or token.active ~= true
        or tostring(token.userId) ~= tostring(userId)
        or token ~= activeToken
        or activeToken == nil
        or tracked ~= token.player
      then
        return nil
      end
      if tracked ~= nil and is_object_like(tracked) then
        return tracked
      end
      return nil
    end
    if not isRuntimeDescriptor and is_object_like(player) then
      return player
    end
    return nil
  end

  function storage.resolve_archive_id(name)
    if type(name) ~= "string" or name == "" then
      return nil, "invalid_archive_name"
    end
    local cached = archiveIdCache[name]
    if cached ~= nil then
      return cached, nil
    end
    local archiveService = get_service_safe("ArchiveService")
    if not archiveService then
      local reason = "ArchiveService unavailable"
      note_storage_degraded("ArchiveService", reason)
      return nil, reason
    end
    local ok, id = pcall(function()
      return archiveService:GetCustomArchiveIdByName(name)
    end)
    if not ok then
      local reason = tostring(id)
      note_storage_degraded("ArchiveService", reason)
      return nil, reason
    end
    if type(id) ~= "number" or id ~= math.floor(id) then
      local reason = "archive_not_configured:" .. name
      note_storage_degraded("archive:" .. name, reason)
      return nil, reason
    end
    clear_storage_degraded("ArchiveService")
    clear_storage_degraded("archive:" .. name)
    archiveIdCache[name] = id
    return id, nil
  end

  local function is_archive_not_configured_reason(reason)
    return type(reason) == "string" and reason:find("archive_not_configured:", 1, true) ~= nil
  end

  local function resolve_archive_kinds()
    local killId, killErr = storage.resolve_archive_id(Config.GLOBAL_ARCHIVE_NAMES.KILL)
    local respawnId, respawnErr = storage.resolve_archive_id(Config.GLOBAL_ARCHIVE_NAMES.RESPAWN)
    return {
      kill = { id = killId, err = killErr },
      respawn = { id = respawnId, err = respawnErr },
    }
  end

  local ARCHIVE_NAME_BY_KIND = {
    kill = Config.GLOBAL_ARCHIVE_NAMES.KILL,
    respawn = Config.GLOBAL_ARCHIVE_NAMES.RESPAWN,
  }

  local function try_read_archive_by_name(service, playerRef, archiveName)
    if not service or type(archiveName) ~= "string" or archiveName == "" then
      return false, nil
    end
    local fn = read_field_safe(service, "GetCustomArchiveByName")
    if type(fn) ~= "function" then
      return false, nil
    end
    local ok, rawVal = pcall(fn, service, playerRef, archiveName)
    if not ok then
      return false, tostring(rawVal)
    end
    return true, rawVal
  end

  local function try_write_archive_by_name(service, playerRef, archiveName, value)
    if not service or type(archiveName) ~= "string" or archiveName == "" then
      return false, nil
    end
    local fn = read_field_safe(service, "SetCustomArchiveByName")
    if type(fn) ~= "function" then
      return false, nil
    end
    local ok, err = pcall(fn, service, playerRef, archiveName, value)
    if not ok then
      return false, tostring(err)
    end
    return true, nil
  end

  function storage.load_player_archives(player)
    local playerRef = resolve_archive_player_ref(player)
    if playerRef == nil then
      return false, nil, "invalid_player"
    end
    local targets = resolve_archive_kinds()
    local entries = {}
    local errors = {}
    local anyFailed = false
    local archiveService = nil
    local function get_archive_service()
      if archiveService == nil then
        archiveService = get_service_safe("ArchiveService") or false
      end
      return archiveService or nil
    end
    for _, kind in ipairs({ "kill", "respawn" }) do
      local target = targets[kind]
      local id = target.id
      local resolveErr = target.err
      local archiveName = ARCHIVE_NAME_BY_KIND[kind]
      if type(id) ~= "number" or id ~= math.floor(id) then
        if is_archive_not_configured_reason(resolveErr) then
          entries[kind] = {
            configured = false,
            ok = true,
            skipped = true,
            reason = resolveErr,
          }
        else
          local service = get_archive_service()
          local byNameOk, byNameVal = try_read_archive_by_name(service, playerRef, archiveName)
          if byNameOk then
            local parsed, parseErr = ArchiveValues.parse_stored_value(byNameVal)
            if parsed ~= nil then
              entries[kind] = {
                configured = true,
                ok = true,
                value = parsed,
                fallback = "by_name",
              }
            else
              entries[kind] = {
                configured = true,
                ok = false,
                error = parseErr,
              }
              anyFailed = true
              errors[#errors + 1] = parseErr
            end
          else
            local reason = resolveErr or "archive_unavailable"
            entries[kind] = {
              configured = true,
              ok = false,
              error = reason,
            }
            anyFailed = true
            errors[#errors + 1] = reason
          end
        end
      else
        local service = get_archive_service()
        if not service then
          local reason = "ArchiveService unavailable"
          entries[kind] = {
            configured = true,
            ok = false,
            error = reason,
          }
          anyFailed = true
          errors[#errors + 1] = reason
        else
          local ok, value = pcall(function()
            return service:GetCustomArchive(playerRef, id)
          end)
          if not ok then
            local byNameOk, byNameVal = try_read_archive_by_name(service, playerRef, archiveName)
            if byNameOk then
              local parsed, parseErr = ArchiveValues.parse_stored_value(byNameVal)
              if parsed ~= nil then
                entries[kind] = {
                  configured = true,
                  ok = true,
                  value = parsed,
                  fallback = "by_name",
                }
              else
                entries[kind] = {
                  configured = true,
                  ok = false,
                  error = parseErr,
                }
                anyFailed = true
                errors[#errors + 1] = parseErr
              end
            else
              local reason = tostring(value)
              entries[kind] = {
                configured = true,
                ok = false,
                error = reason,
              }
              anyFailed = true
              errors[#errors + 1] = reason
            end
          else
            local parsed, parseErr = ArchiveValues.parse_stored_value(value)
            if parsed == nil then
              entries[kind] = {
                configured = true,
                ok = false,
                error = parseErr,
              }
              anyFailed = true
              errors[#errors + 1] = parseErr
            else
              entries[kind] = {
                configured = true,
                ok = true,
                value = parsed,
              }
            end
          end
        end
      end
    end
    if anyFailed then
      local reason = table.concat(errors, "; ")
      return false, entries, reason
    end
    return true, entries, nil
  end

  function storage.save_player_archives(player, values)
    local playerRef = resolve_archive_player_ref(player)
    if playerRef == nil then
      return false, nil, "invalid_player"
    end
    if type(values) ~= "table" then
      return false, nil, "invalid_values"
    end
    for _, kind in ipairs({ "kill", "respawn" }) do
      local value = values[kind]
      if value ~= nil and not ArchiveValues.is_valid_count(value) then
        return false, {
          kill = { configured = true, ok = false, error = "invalid_values" },
          respawn = { configured = true, ok = false, error = "invalid_values" },
        }, "invalid_values"
      end
    end
    local targets = resolve_archive_kinds()
    local result = {}
    local errors = {}
    local anyFailed = false
    local archiveService = nil
    local function get_archive_service()
      if archiveService == nil then
        archiveService = get_service_safe("ArchiveService") or false
      end
      return archiveService or nil
    end
    for _, kind in ipairs({ "kill", "respawn" }) do
      local target = targets[kind]
      local id = target.id
      local resolveErr = target.err
      local value = values[kind]
      local archiveName = ARCHIVE_NAME_BY_KIND[kind]
      if type(id) ~= "number" or id ~= math.floor(id) then
        if is_archive_not_configured_reason(resolveErr) then
          result[kind] = {
            configured = false,
            ok = true,
            skipped = true,
            reason = resolveErr,
          }
        else
          local service = get_archive_service()
          local hasByName = service ~= nil and type(read_field_safe(service, "SetCustomArchiveByName")) == "function"
          if hasByName and value == nil then
            result[kind] = {
              configured = true,
              ok = true,
              skipped = true,
              reason = "not_provided",
            }
          elseif hasByName and ArchiveValues.is_valid_count(value) then
            local byNameOk = try_write_archive_by_name(service, playerRef, archiveName, value)
            if byNameOk then
              result[kind] = {
                configured = true,
                ok = true,
                value = value,
                fallback = "by_name",
              }
            else
              local reason = resolveErr or "archive_unavailable"
              result[kind] = {
                configured = true,
                ok = false,
                error = reason,
              }
              anyFailed = true
              errors[#errors + 1] = reason
            end
          else
            local reason = resolveErr or "archive_unavailable"
            result[kind] = {
              configured = true,
              ok = false,
              error = reason,
            }
            anyFailed = true
            errors[#errors + 1] = reason
          end
        end
      elseif value == nil then
        result[kind] = {
          configured = true,
          ok = true,
          skipped = true,
          reason = "not_provided",
        }
      elseif not ArchiveValues.is_valid_count(value) then
        result[kind] = {
          configured = true,
          ok = false,
          error = "invalid_values",
        }
        anyFailed = true
        errors[#errors + 1] = "invalid_values"
      else
        local service = get_archive_service()
        if not service then
          local reason = "ArchiveService unavailable"
          result[kind] = {
            configured = true,
            ok = false,
            error = reason,
          }
          anyFailed = true
          errors[#errors + 1] = reason
        else
          local ok, err = pcall(function()
            service:SetCustomArchive(playerRef, id, value)
          end)
          if ok then
            result[kind] = {
              configured = true,
              ok = true,
              value = value,
            }
          else
            local byNameOk = try_write_archive_by_name(service, playerRef, archiveName, value)
            if byNameOk then
              result[kind] = {
                configured = true,
                ok = true,
                value = value,
                fallback = "by_name",
              }
            else
              local reason = tostring(err)
              result[kind] = {
                configured = true,
                ok = false,
                error = reason,
              }
              anyFailed = true
              errors[#errors + 1] = reason
            end
          end
        end
      end
    end
    if anyFailed then
      local reason = table.concat(errors, "; ")
      return false, result, reason
    end
    return true, result, nil
  end

  function storage.fetch_embed_rank(archiveId, limit)
    if archiveId == nil then
      return {}
    end
    local maxRows = Config.LEADERBOARD_TOP_LIMIT
    if type(limit) == "number" then
      maxRows = math.floor(limit)
      if maxRows > Config.LEADERBOARD_TOP_LIMIT then
        maxRows = Config.LEADERBOARD_TOP_LIMIT
      end
    end
    if maxRows <= 0 then
      return {}
    end
    local rankService = get_service_safe("RankService")
    if not rankService then
      note_storage_degraded("RankService", "RankService unavailable")
      return {}
    end
    local ok, rows, ran = call_in_yieldable_coroutine(function()
      return rankService:GetEmbedRankListAsync(Config.EMBED_RANK_ARCHIVE_TYPE, tostring(archiveId), true)
    end)
    if not ran then
      note_storage_degraded("RankService", "not_yieldable")
      return {}
    end
    if not ok then
      note_storage_degraded("RankService", tostring(rows))
      return {}
    end
    if type(rows) ~= "table" then
      note_storage_degraded("RankService", "invalid_rank_rows")
      return {}
    end
    clear_storage_degraded("RankService")
    return LeaderboardRows.normalize_fetched(rows, maxRows)
  end

  function storage.fetch_embed_rank_async(archiveId, limit, onComplete)
    if type(onComplete) ~= "function" then
      return false
    end
    local function run()
      local ok, rows = pcall(storage.fetch_embed_rank, archiveId, limit)
      if not ok or type(rows) ~= "table" then
        rows = {}
      end
      pcall(onComplete, rows)
    end
    local taskService = get_service_safe("Task")
    local spawnFn = taskService and read_field_safe(taskService, "Spawn") or nil
    if type(spawnFn) ~= "function" then
      note_storage_degraded("fetch_embed_rank_async", "task_service_unavailable")
      return false
    end
    local okSpawn, spawnResult = pcall(spawnFn, taskService, run)
    if not okSpawn or spawnResult == false then
      note_storage_degraded("fetch_embed_rank_async", okSpawn and "task_spawn_rejected" or tostring(spawnResult))
      return false
    end
    clear_storage_degraded("fetch_embed_rank_async")
    return true
  end

  function storage.save_player_archives_async(player, killValue, respawnValue, onComplete)
    if type(onComplete) ~= "function" then
      return false
    end
    if resolve_archive_player_ref(player) == nil then
      note_storage_degraded("save_player_archives_async", "invalid_player")
      return false
    end
    local scheduledState = type(player) == "table" and read_field_safe(player, "globalArchive") or nil
    local scheduledEpoch = type(scheduledState) == "table"
        and read_field_safe(scheduledState, "cancelEpoch")
      or nil
    local function run()
      local liveRef = resolve_archive_player_ref(player)
      local liveState = type(player) == "table" and read_field_safe(player, "globalArchive") or nil
      local staleWrite = liveRef == nil
      if type(scheduledState) == "table" and liveState ~= scheduledState then
        staleWrite = true
      end
      if not staleWrite and type(liveState) == "table" then
        if read_field_safe(liveState, "sessionActive") == false then
          staleWrite = true
        elseif
          scheduledEpoch ~= nil
          and read_field_safe(liveState, "cancelEpoch") ~= scheduledEpoch
        then
          staleWrite = true
        end
      end
      if staleWrite then
        pcall(onComplete, player, killValue, respawnValue, false, nil)
        return
      end
      local values = {}
      if killValue ~= nil then
        values.kill = killValue
      end
      if respawnValue ~= nil then
        values.respawn = respawnValue
      end
      local callOk, saveOk, result = pcall(storage.save_player_archives, player, values)
      local succeeded = callOk and saveOk == true
      pcall(onComplete, player, killValue, respawnValue, succeeded, callOk and result or nil)
    end
    local taskService = get_service_safe("Task")
    local spawnFn = taskService and read_field_safe(taskService, "Spawn") or nil
    if type(spawnFn) ~= "function" then
      note_storage_degraded("save_player_archives_async", "task_service_unavailable")
      return false
    end
    local okSpawn, spawnResult = pcall(spawnFn, taskService, run)
    if not okSpawn or spawnResult == false then
      note_storage_degraded("save_player_archives_async", okSpawn and "task_spawn_rejected" or tostring(spawnResult))
      return false
    end
    clear_storage_degraded("save_player_archives_async")
    return true
  end

  local displayNameCache = {}

  local function normalize_display_key(rankKey)
    if rankKey == nil then
      return nil
    end
    local key = tostring(rankKey)
    if key == "" then
      return nil
    end
    return key
  end

  local function normalize_nonempty_name(value)
    if type(value) ~= "string" or value == "" then
      return nil
    end
    return value
  end

  local function read_online_player_name(player)
    if player == nil then
      return nil
    end
    local getNameFn = read_field_safe(player, "GetName")
    if type(getNameFn) == "function" then
      local ok, name = pcall(getNameFn, player)
      if ok then
        local normalized = normalize_nonempty_name(name)
        if normalized then
          return normalized
        end
      end
    end
    return normalize_nonempty_name(read_field_safe(player, "Name"))
  end

  local function resolve_display_name_cached(key)
    if Players then
      local player = find_online_player(Players, key)
      if player ~= nil then
        local onlineName = read_online_player_name(player)
        if onlineName and onlineName ~= key then
          displayNameCache[key] = onlineName
          return onlineName
        end
      end
    end
    local cached = displayNameCache[key]
    if cached ~= nil then
      if cached == false then
        return nil
      end
      return cached
    end
    if Players and type(Players.GetNameFromUserIdAsync) == "function" then
      local ok, result, ran = call_in_yieldable_coroutine(function()
        return Players:GetNameFromUserIdAsync(key)
      end)
      if not ran then
        displayNameCache[key] = false
        return nil
      end
      if ok then
        local resolved = normalize_nonempty_name(result)
        if resolved and resolved ~= key then
          displayNameCache[key] = resolved
          return resolved
        end
      end
    end
    displayNameCache[key] = false
    return nil
  end

  function storage.resolve_display_name(rankKey)
    local key = normalize_display_key(rankKey)
    if key == nil then
      return nil
    end
    return resolve_display_name_cached(key)
  end

  function storage.resolve_display_name_async(rankKey, onComplete)
    if type(onComplete) ~= "function" then
      return false
    end
    local key = normalize_display_key(rankKey)
    if key == nil then
      pcall(onComplete, nil)
      return true
    end
    local function run()
      local ok, value = pcall(resolve_display_name_cached, key)
      local resolved = ok and normalize_nonempty_name(value) or nil
      if resolved == key then
        resolved = nil
      end
      pcall(onComplete, resolved)
    end
    local taskService = get_service_safe("Task")
    local spawnFn = taskService and read_field_safe(taskService, "Spawn") or nil
    if type(spawnFn) ~= "function" then
      note_storage_degraded("resolve_display_name_async", "task_service_unavailable")
      return false
    end
    local okSpawn, spawnResult = pcall(spawnFn, taskService, run)
    if not okSpawn or spawnResult == false then
      note_storage_degraded(
        "resolve_display_name_async",
        okSpawn and "task_spawn_rejected" or tostring(spawnResult)
      )
      return false
    end
    clear_storage_degraded("resolve_display_name_async")
    return true
  end

  function platform.bind_to_close(fn)
    if g.BindToClose then
      pcall(g.BindToClose, g, fn)
    end
  end

  function platform.create_session_token(userId)
    local token = {
      userId = userId,
      active = true,
    }
    archiveSessionTokens[userId] = token
    return token
  end

  function platform.get_session_token(userId)
    local active = archiveSessionTokens[userId]
    if type(active) == "table" and active.active == true then
      return active
    end
    return nil
  end

  function platform.finish_session_token(userId, token)
    if type(token) == "table" then
      token.active = false
    end
    if token == nil then
      local active = archiveSessionTokens[userId]
      if type(active) == "table" then
        active.active = false
      end
      archiveSessionTokens[userId] = nil
    elseif archiveSessionTokens[userId] == token then
      archiveSessionTokens[userId] = nil
    end
  end

  function platform.is_session_token_current(userId, token)
    local active = archiveSessionTokens[userId]
    return type(token) == "table"
      and token.active == true
      and active ~= nil
      and active == token
      and active.active == true
      and active.userId ~= nil
      and tostring(active.userId) == tostring(userId)
  end

  function platform.prompt_goods(userId, goodsId)
    if Config.is_virtual_user_id(userId) then
      return
    end
    local tp = lookup_uid_entry(trackedPlayers, userId)
    if type(tp) == "table" then
      if tp.isDummy == true or tp.isBot == true then
        return
      end
    elseif read_field_safe(tp, "isDummy") == true or read_field_safe(tp, "isBot") == true then
      return
    end
    local cs = g:GetService("CommodityService")
    local player = tp or find_online_player(Players, userId)
    if cs and player then
      if cs.ShowGoodsDetailPanel then
        local ok = pcall(cs.ShowGoodsDetailPanel, cs, player, goodsId)
        if ok then
          return
        end
      end
      if cs.ShowGoodsPurchasePanel then
        pcall(cs.ShowGoodsPurchasePanel, cs, player, goodsId, Config.RESPAWN_PAUSE_MAX_SECONDS or 15)
      end
    end
  end

  function platform.log_custom_event(playerOrUserId, eventName, value, customData)
    local userId = extract_player_user_id(playerOrUserId)
    if userId == nil or Config.is_virtual_user_id(userId) then
      return false
    end
    if is_object_like(playerOrUserId) then
      if read_field_safe(playerOrUserId, "isDummy") == true or read_field_safe(playerOrUserId, "isBot") == true then
        return false
      end
    end
    local tracked = lookup_uid_entry(trackedPlayers, userId)
    if tracked ~= nil then
      if read_field_safe(tracked, "isDummy") == true or read_field_safe(tracked, "isBot") == true then
        return false
      end
    end
    local playerRef
    if is_object_like(playerOrUserId) then
      playerRef = resolve_archive_player_ref(playerOrUserId)
    else
      if tracked ~= nil and is_object_like(tracked) then
        playerRef = tracked
      else
        playerRef = find_online_player(Players, userId)
      end
    end
    if playerRef == nil then
      return false
    end
    local cleanName, cleanVal, cleanData = sanitize_custom_event_args(eventName, value, customData)
    if cleanName == nil then
      return false
    end
    local analyticsService = get_service_safe("AnalyticsService")
    local logFn = analyticsService and read_field_safe(analyticsService, "LogCustomEvent") or nil
    if type(logFn) ~= "function" then
      return false
    end
    local ok = pcall(logFn, analyticsService, playerRef, cleanName, cleanVal, cleanData)
    return ok == true
  end

  return host, e, trackers
end

function Host.create(rawEnv)
  local host, e = create_host_internal(rawEnv)
  return host, e
end

function Host.start(rawEnv, opts)
  local host, e, trackers = create_host_internal(rawEnv)
  local aiEnabled = (opts == nil or opts.aiEnabled ~= false)
  local runtime = Runtime.new(host, {
    aiEnabled = aiEnabled,
    targetPopulation = opts and opts.targetPopulation,
    maxBots = opts and opts.maxBots,
    aiSeed = opts and opts.aiSeed,
  })
  local g = e.game
  local okPlayersSvc, Players = pcall(g.GetService, g, "Players")
  if not okPlayersSvc then
    Players = nil
  end
  local okRunSvc, RunService = pcall(g.GetService, g, "RunService")
  if not okRunSvc then
    RunService = nil
  end
  local isStudio = false
  if opts and opts.isStudio ~= nil then
    isStudio = opts.isStudio == true
  elseif RunService then
    local isStudioFn = read_field_safe(RunService, "IsStudio")
    if type(isStudioFn) == "function" then
      local okStudio, studioValue = pcall(isStudioFn, RunService)
      isStudio = okStudio and studioValue == true
    end
  end

  local sessionDock = nil
  local activeSessionPlayer = {}
  local sessionHandles = {}
  local joinedPlayers = {}
  local stopped = false
  local markRaycastExcludesDirty = trackers.mark_raycast_excludes_dirty

  local function finalize_session(key, player)
    local entry = sessionHandles[key]
    if entry == nil then
      return
    end
    if player ~= nil and entry.player ~= player then
      return
    end
    entry.close()
  end

  local function make_player_session_epoch(player, userId, key)
    return StaticScope.new("PlayerSession:" .. key, function(s)
      local sessionToken = {
        userId = userId,
        player = player,
        active = true,
      }
      local name = tostring(userId)
      local getNameFn = read_field_safe(player, "GetName")
      if type(getNameFn) == "function" then
        local okName, resolvedName = pcall(getNameFn, player)
        if okName and resolvedName ~= nil and resolvedName ~= false then
          name = resolvedName
        end
      end
      local sessionAlive = true
      local sessionClosed = false
      local pendingPollScope = nil
      local pendingPollKey = nil

      activeSessionPlayer[key] = player
      trackers.players[userId] = player
      trackers.archiveSessionTokens[userId] = sessionToken

      local function stop_pending_poll()
        local scope = pendingPollScope
        local pollKey = pendingPollKey
        pendingPollScope = nil
        pendingPollKey = nil
        if scope == nil then
          return
        end
        if sessionDock ~= nil and pollKey ~= nil and not sessionDock.is_detached then
          sessionDock:drop(pollKey)
        end
        if not scope.is_detached then
          scope:detach()
        end
      end

      local function close_session()
        if sessionClosed then
          return
        end
        sessionClosed = true
        sessionAlive = false
        stop_pending_poll()
        local ownsSession = (activeSessionPlayer[key] == player)
        if ownsSession then
          activeSessionPlayer[key] = nil
          joinedPlayers[userId] = nil
          runtime:on_player_leave(userId, sessionToken)
        end
        sessionToken.active = false
        if trackers.archiveSessionTokens[userId] == sessionToken then
          trackers.archiveSessionTokens[userId] = nil
        end
        if trackers.players[userId] == player then
          trackers.players[userId] = nil
          trackers.chars[userId] = nil
          markRaycastExcludesDirty()
        end
        if sessionHandles[key] ~= nil and sessionHandles[key].player == player then
          sessionHandles[key] = nil
        end
      end
      sessionHandles[key] = { player = player, close = close_session }

      local function on_char_ready(char)
        if not sessionAlive or char == nil then
          return
        end
        stop_pending_poll()
        trackers.chars[userId] = char
        markRaycastExcludesDirty()
        if joinedPlayers[userId] then
          host.world.configure_character(userId)
        else
          joinedPlayers[userId] = true
          run_on_yieldable_thread(g, function()
            if sessionAlive then
              runtime:on_player_join(userId, name, sessionToken)
            end
          end)
        end
      end

      s:on_cleanup(close_session)

      connect_signal(s, read_field_safe(player, "CharacterAdded"), on_char_ready)
      connect_signal(s, read_field_safe(player, "LoseClient"), function()
        if not stopped and activeSessionPlayer[key] == player and sessionDock ~= nil then
          finalize_session(key, player)
          sessionDock:drop(key)
        end
      end)

      local existingChar = read_field_safe(player, "Character")
      if existingChar ~= nil then
        on_char_ready(existingChar)
      elseif not Config.is_dummy_user_id(userId) and read_field_safe(player, "isDummy") ~= true then
        local heartbeat = RunService and read_field_safe(RunService, "Heartbeat") or nil
        if type(read_field_safe(heartbeat, "Connect")) == "function" and sessionDock ~= nil then
          local pollKey = "PendingCharPoll:" .. key
          local pollScope = StaticScope.new(pollKey, function(ps)
            connect_signal(ps, heartbeat, function()
              local liveChar = read_field_safe(player, "Character")
              if trackers.chars[userId] == nil and liveChar ~= nil then
                on_char_ready(liveChar)
              end
            end)
          end)
          sessionDock:call(pollKey, pollScope)
          pendingPollScope = pollScope
          pendingPollKey = pollKey
        end
      end
    end)
  end

  local function attach_player(player)
    if stopped or sessionDock == nil then
      return
    end
    local userId = extract_player_user_id(player)
    if not userId then
      return
    end
    local key = player_session_key(userId)
    if activeSessionPlayer[key] == player then
      return
    end
    if sessionHandles[key] ~= nil then
      finalize_session(key, nil)
      sessionDock:drop(key)
    end
    sessionDock:call(key, make_player_session_epoch(player, userId, key))
  end

  local function detach_player(player)
    if stopped or sessionDock == nil then
      return
    end
    local uid = extract_player_user_id(player)
    if not uid then
      return
    end
    local key = player_session_key(uid)
    local current = activeSessionPlayer[key]
    if current == nil then
      return
    end
    if is_object_like(player) and current ~= player then
      return
    end
    sessionDock:drop(key)
  end

  local treeServices = nil
  if opts and opts.logger then
    treeServices = { logger = opts.logger }
  end

  local hostTree = spoke.SpokeTree.spawn("HostTree", StaticScope.new("HostRoot", function(s)
    sessionDock = s:call(new_static_dock("PlayerSessions"))

    if Players then
      local okList, playersList = pcall(function()
        local getPlayers = read_field_safe(Players, "GetPlayers")
        if type(getPlayers) ~= "function" then
          return nil
        end
        return getPlayers(Players)
      end)
      if okList and type(playersList) == "table" then
        for _, player in pairs(playersList) do
          attach_player(player)
        end
      end
      connect_signal(s, read_field_safe(Players, "PlayerAdded"), attach_player)
      connect_signal(s, read_field_safe(Players, "PlayerRemoving"), detach_player)
    end

    if RunService then
      connect_signal(s, read_field_safe(RunService, "Heartbeat"), function(dt)
        runtime:on_step(dt)
      end)
    end

    local intentEvent = new_remote_event_safe(e, Config.EVENTS.INTENT)
    if intentEvent then
      connect_signal(s, read_field_safe(intentEvent, "OnServerEvent"), function(player, payload)
        local uid = extract_player_user_id(player)
        if uid then
          runtime:on_intent(uid, payload)
        end
      end)
    end

    if isStudio then
      local gmEvent = new_remote_event_safe(e, Config.EVENTS.GM)
      if gmEvent then
        connect_signal(s, read_field_safe(gmEvent, "OnServerEvent"), function(player, payload)
          local uid = extract_player_user_id(player)
          if uid then
            run_on_yieldable_thread(g, function()
              runtime:on_gm_command(uid, payload, isStudio)
            end)
          end
        end)
      end
    end

    local okCommodity, CommodityService = pcall(g.GetService, g, "CommodityService")
    if not okCommodity then
      CommodityService = nil
    end
    if CommodityService then
      -- SE 引擎 GoodsPurchaseCompleted 原生回调仅 3 参数 (goodsId, goodsNum, player)，Player 为 userdata；第 4 参数 txInfo 供离线单测注入
      connect_signal(s, read_field_safe(CommodityService, "GoodsPurchaseCompleted"), function(goodsId, goodsNum, player, txInfo)
        local uid = extract_player_user_id(player)
        local resolvedGoodsId, txId = extract_purchase_args(goodsId, txInfo)
        if uid and resolvedGoodsId then
          runtime:on_purchase_completed(uid, resolvedGoodsId, goodsNum, txId)
        end
      end)
    end
  end), treeServices)

  local function stop()
    if stopped then
      return
    end
    stopped = true
    hostTree:dispose()
    sessionDock = nil
  end

  host.platform.bind_to_close(function()
    joinedPlayers = {}
    runtime:on_close()
  end)

  return {
    host = host,
    runtime = runtime,
    tree = hostTree,
    stop = stop,
  }
end

return Host
