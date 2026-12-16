local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local VisualAssets = require("client.ui_kit.api").VisualAssets
local Spoke = require("common.packages.spoke.api")

local SeWorldAdapter = {}

local GM_DUMMY_CONTAINER_NAME = Config.GM_DUMMY_CONTAINER_NAME or "Blade100_SandboxDummies"
local GM_DUMMY_PREFIX = Config.GM_DUMMY_PREFIX or "__gm_dummy_"
local BOT_CONTAINER_NAME = Config.BOT_CONTAINER_NAME or "Blade100_Bots"
local BOT_USER_PREFIX = Config.BOT_USER_PREFIX or "__bot_"
local ATTR_DUMMY_ID = (Config.ATTRS and Config.ATTRS.DUMMY_ID) or "B_DummyId"
local ATTR_UNIT_ID = (Config.ATTRS and Config.ATTRS.UNIT_ID) or "B_UnitId"
local ATTR_IS_DUMMY = (Config.ATTRS and Config.ATTRS.IS_DUMMY) or "B_IsDummy"
local ATTR_IS_BOT = (Config.ATTRS and Config.ATTRS.IS_BOT) or "B_IsBot"
local ATTR_IS_LEADER = Config.ATTRS.IS_LEADER
local ATTR_DROP_REWARD_ID = (Config.ATTRS and Config.ATTRS.DROP_REWARD_ID) or "B_DropRewardId"

local ATTR_KEYS = {
  Config.ATTRS.ANCHOR_TIME,
  Config.ATTRS.ANCHOR_THETA,
  Config.ATTRS.OMEGA,
  Config.ATTRS.COUNT,
  Config.ATTRS.LENGTH,
  Config.ATTRS.LEVEL,
  Config.ATTRS.MASK,
  Config.ATTRS.INVULNERABLE_END,
  Config.ATTRS.PROTECTED_END,
  Config.ATTRS.STUN_END,
  Config.ATTRS.SLOW_END,
  Config.ATTRS.SPEED_BOOST_END,
  Config.ATTRS.HELD_ITEM,
  Config.ATTRS.IS_LEADER,
  Config.ATTRS.STATE,
  Config.ATTRS.REFORGE_END,
  Config.ATTRS.KILL_STREAK,
  Config.ATTRS.IS_RED_NAME,
  Config.ATTRS.BODY_RADIUS,
  Config.ATTRS.DISPLAY_NAME,
}
SeWorldAdapter.ATTR_KEYS = ATTR_KEYS

local DEFAULT_VIEWPORT_W = 1280
local DEFAULT_VIEWPORT_H = 720
local VIEW_DIST_SQ = VisualAssets.CLIENT_VIEW_DISTANCE * VisualAssets.CLIENT_VIEW_DISTANCE
local EMPTY_ATTRS = {}

local function extract_cframe_components(cf)
  if not cf then
    return nil
  end
  local okGc, getComp = pcall(function()
    return cf.GetComponents
  end)
  if okGc and type(getComp) == "function" then
    local ok, x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22 = pcall(getComp, cf)
    if ok and type(x) == "number" and type(r22) == "number" then
      return x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22
    end
  end
  if type(cf) == "table" and type(cf.x) == "number" and type(cf.r00) == "number" and type(cf.r22) == "number" then
    return cf.x, cf.y, cf.z, cf.r00, cf.r01, cf.r02, cf.r10, cf.r11, cf.r12, cf.r20, cf.r21, cf.r22
  end
  return nil
end

local function components_near(
  ax, ay, az, ar00, ar01, ar02, ar10, ar11, ar12, ar20, ar21, ar22,
  bx, by, bz, br00, br01, br02, br10, br11, br12, br20, br21, br22
)
  local abs = math.abs
  local eps = 1e-4
  return abs(ax - bx) <= eps and abs(ay - by) <= eps and abs(az - bz) <= eps
    and abs(ar00 - br00) <= eps and abs(ar01 - br01) <= eps and abs(ar02 - br02) <= eps
    and abs(ar10 - br10) <= eps and abs(ar11 - br11) <= eps and abs(ar12 - br12) <= eps
    and abs(ar20 - br20) <= eps and abs(ar21 - br21) <= eps and abs(ar22 - br22) <= eps
end

local function get_env(rawEnv)
  if rawEnv then
    return rawEnv
  end
  return {
    game = _G.game,
    Vector2 = _G.Vector2,
    Vector4 = _G.Vector4,
    Vector3 = _G.Vector3,
    CFrame = _G.CFrame,
    Color = _G.Color,
    Color3 = _G.Color3,
    Enums = _G.Enums,
    RemoteEvent = _G.RemoteEvent,
  }
end

local function raw_index(obj, key)
  return obj[key]
end

local function raw_newindex(obj, key, val)
  obj[key] = val
end

local function call_get_service(g, name)
  return g:GetService(name)
end

local function read_character_prop(lp)
  return lp.Character
end

local function read_local_player_prop(players)
  return players.LocalPlayer
end

local function read_get_position_prop(unit)
  return unit.GetPosition
end

local function read_parent(unit)
  return unit.Parent
end

local function write_pos_prop(unit, pos)
  unit.Position = pos
end

local function write_effect_props(unit, duration)
  unit.Duration = duration
  unit.Visible = true
end

local function write_vol_prop(unit, volume)
  unit.Volume = volume
end

local function write_speed_prop(unit, speed)
  unit.Speed = speed
end

local function write_playback_speed_prop(unit, speed)
  unit.PlaybackSpeed = speed
end

local function safe_get(obj, key)
  if obj == nil then
    return nil
  end
  if type(obj) == "table" and getmetatable(obj) == nil then
    return obj[key]
  end
  local ok, val = pcall(raw_index, obj, key)
  if ok then
    return val
  end
  return nil
end

local function safe_set(obj, key, val)
  if not obj then
    return false
  end
  return pcall(raw_newindex, obj, key, val)
end

local function safe_get_attr(char, key)
  if not char or not char.GetAttribute then
    return nil
  end
  local ok, val = pcall(char.GetAttribute, char, key)
  if ok then
    return val
  end
  return nil
end

local function get_service_safe(g, name)
  if not g or not g.GetService then
    return nil
  end
  local ok, svc = pcall(call_get_service, g, name)
  if ok then
    return svc
  end
  return nil
end

local function resolve_enum_member(enumTable, requested, fallbackA, fallbackB)
  if not enumTable then
    return nil
  end
  if requested ~= nil then
    if type(requested) == "string" then
      local val = safe_get(enumTable, requested)
      if val ~= nil then
        return val
      end
    else
      return requested
    end
  end
  local a = fallbackA and safe_get(enumTable, fallbackA) or nil
  if a ~= nil then
    return a
  end
  local b = fallbackB and safe_get(enumTable, fallbackB) or nil
  if b ~= nil then
    return b
  end
  return nil
end

local function is_finite_number(v)
  return type(v) == "number" and v == v and v > -math.huge and v < math.huge
end

local function read_xy_props(v)
  return v.x or v.X, v.y or v.Y
end

local function read_xyz_props(v)
  return v.x or v.X, v.y or v.Y, v.z or v.Z
end

local function call_get_device_resolution(em)
  return em:GetDeviceResolution()
end

local function read_vec2_positive(v)
  if not v then
    return nil, nil
  end
  local ok, x, y = pcall(read_xy_props, v)
  if ok and is_finite_number(x) and is_finite_number(y) and x > 0 and y > 0 then
    return x, y
  end
  return nil, nil
end

local function read_vec2_finite(v)
  if not v then
    return nil, nil
  end
  local ok, x, y = pcall(read_xy_props, v)
  if ok and is_finite_number(x) and is_finite_number(y) then
    return x, y
  end
  return nil, nil
end

local function read_vec3_finite(v)
  if not v then
    return nil, nil, nil
  end
  local ok, x, y, z = pcall(read_xyz_props, v)
  if ok and is_finite_number(x) and is_finite_number(y) then
    return x, y, is_finite_number(z) and z or 1.0
  end
  return nil, nil, nil
end

local function is_object_like(v)
  local t = type(v)
  return t == "table" or (t ~= "nil" and t ~= "boolean" and t ~= "number" and t ~= "string" and t ~= "function" and t ~= "thread")
end

local function disconnect_handle(conn)
  if conn == nil then
    return
  end
  if is_object_like(conn) then
    local okGet, discFn = pcall(function()
      return conn.Disconnect or conn.disconnect
    end)
    if okGet and discFn then
      pcall(discFn, conn)
    end
  elseif type(conn) == "function" then
    pcall(conn)
  end
end

local function acquire_slot_map(slotMapPool)
  local n = #slotMapPool
  if n > 0 then
    local sm = slotMapPool[n]
    slotMapPool[n] = nil
    sm.maxSlot = -1
    sm.frame = 0
    return sm
  end
  return {
    f = {},
    maxSlot = -1,
    frame = 0,
  }
end

local function get_kind_pool(pools, kind)
  local pool = pools[kind]
  if not pool then
    pool = {}
    pools[kind] = pool
  end
  return pool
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
  if not sig or not sig.Connect then
    return nil
  end
  local okConn, conn = pcall(sig.Connect, sig, fn)
  if okConn and conn ~= nil then
    return own_handle_in_epoch(s, conn)
  end
  return nil
end

function SeWorldAdapter.new(eOrOpts, isStudio, treeServices, spokeApi)
  local e
  if type(eOrOpts) == "table" and (eOrOpts.env ~= nil or eOrOpts.spoke ~= nil or eOrOpts.treeServices ~= nil) and eOrOpts.game == nil then
    e = get_env(eOrOpts.env)
    isStudio = eOrOpts.isStudio
    treeServices = eOrOpts.treeServices
    spokeApi = eOrOpts.spoke
  else
    e = get_env(eOrOpts)
  end

  local lifecycle = spokeApi or Spoke
  local g = e.game
  local World = get_service_safe(g, "World")
  local Players = get_service_safe(g, "Players")
  local SoundService = get_service_safe(g, "SoundService")
  local CameraService = get_service_safe(g, "CameraService")
  local UserInputService = get_service_safe(g, "UserInputService")
  local SceneGui = get_service_safe(g, "SceneGui")
  local enumsLib = e.Enums
  local fxFadeDist = VisualAssets.FX_LIMITS.VIEW_DISTANCE
  local userdataSpeedCache = { probed = false, prop = nil }
  local metatableSpeedCache = { probed = false, prop = nil }

  local isStudioFlag = (isStudio == true)
  local cachedDummyContainer = nil
  local cachedBotContainer = nil
  local worldScanInitialized = false
  local hasWorldChildAdded = false
  local hasWorldChildRemoved = false
  local hasContainerChildAdded = false
  local hasContainerChildRemoved = false
  local hasBotContainerChildAdded = false
  local hasBotContainerChildRemoved = false
  local dummyPatrolTick = 0
  local skipBatchGetAttributes = false
  local cachedPlayerUserdataGetPos = nil
  local cachedDummyUserdataGetPos = nil
  local dummyPosProbed = false
  local trackedDummyIndex = {}
  local trackedDummyHadParent = {}
  local trackedDummyList = {}
  local trackedDummyId = {}
  local dummyById = {}
  local trackedIceById = {}
  local trackedDropByKey = {}
  local attrCache = setmetatable({}, { __mode = "k" })
  local trackedPlayerChar = setmetatable({}, { __mode = "k" })
  local unitKeyByObj = setmetatable({}, { __mode = "k" })
  local nextUnitKeySeq = 0
  local renderInputsBuf = {}
  local lastRenderInputCount = 0
  local snapByUnit = setmetatable({}, { __mode = "k" })
  local bladeStateCache = {}
  local heldStateCache = {}
  local debugMarkerStateCache = {}
  local activeRedNameBadges = {}
  local activeRedNameFrame = {}
  local activeKillCallouts = {}
  local activeKillCalloutFrame = {}
  local visualFrameId = 0
  local bladePool = {}
  local activeBlades = {}
  local slotMapPool = {}
  local heldPools = {}
  local activeHeld = {}
  local activeHeldKind = {}
  local activeHeldFrame = {}
  local speedTrailPool = {}
  local activeSpeedTrails = {}
  local activeSpeedTrailFrame = {}
  local debugMarkerPool = {}
  local debugMarkerActive = {}
  local debugMarkerActiveCount = 0
  local debugMarkerUsed = 0

  local hostDisposed = false
  local worldDock = nil
  local containerDock = nil
  local unitAttrDock = nil
  local unitIdDock = nil

  local clientHostTree = lifecycle.SpokeTree.spawn("ClientHostTree", lifecycle.Effect.new("ClientHostRoot", function(s)
    worldDock = s:dock("WorldHost")
    containerDock = s:dock("Containers")
    unitAttrDock = s:dock("UnitAttrs")
    unitIdDock = s:dock("UnitIds")
  end), treeServices)

  local function get_unit_dock_key(unit)
    local key = unitKeyByObj[unit]
    if key == nil then
      nextUnitKeySeq = nextUnitKeySeq + 1
      key = "u:" .. tostring(nextUnitKeySeq)
      unitKeyByObj[unit] = key
    end
    return key
  end

  local cachedLocalPlayer = safe_get(Players, "LocalPlayer")
  local cachedLocalUserId = safe_get(cachedLocalPlayer, "UserId")

  local world = {}
  local visuals = {}
  local fx = {}
  local adapter = {
    world = world,
    visuals = visuals,
    fx = fx,
  }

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

  function world.get_local_user_id()
    local lp = resolve_local_player()
    local uid = safe_get(lp, "UserId")
    if uid ~= nil then
      cachedLocalUserId = uid
      return uid
    end
    return cachedLocalUserId
  end

  local function read_attrs_fast(unit, attrs, getAttrFn)
    if not getAttrFn then
      return
    end
    if type(unit) == "table" then
      for i = 1, #ATTR_KEYS do
        local key = ATTR_KEYS[i]
        attrs[key] = getAttrFn(unit, key)
      end
    else
      for i = 1, #ATTR_KEYS do
        local key = ATTR_KEYS[i]
        local ok, val = pcall(getAttrFn, unit, key)
        if ok then
          attrs[key] = val
        end
      end
    end
  end

  local function cleanup_unit_attr_cache(unit)
    if not unit then
      return
    end
    local unitKey = unitKeyByObj[unit]
    if unitKey ~= nil and not hostDisposed then
      if is_dock_alive(unitAttrDock) then
        unitAttrDock:drop(unitKey)
      end
      if is_dock_alive(unitIdDock) then
        unitIdDock:drop(unitKey)
      end
    end
    attrCache[unit] = nil
  end

  local function get_or_init_unit_attrs(unit)
    local entry = attrCache[unit]
    if entry ~= nil then
      if entry.eventDriven then
        return entry.attrs
      end
      read_attrs_fast(unit, entry.attrs, entry.getAttrFn)
      return entry.attrs
    end

    local attrs = {}
    local getAttrFn = unit.GetAttribute
    local eventDriven = false
    local getSigFn = unit.GetAttributeChangedSignal
    if type(getSigFn) == "function" and is_dock_alive(unitAttrDock) and not hostDisposed then
      local unitKey = get_unit_dock_key(unit)
      local allConnected = true
      unitAttrDock:call(unitKey, lifecycle.Effect.new("UnitAttrs:" .. unitKey, function(s)
        local handles = {}
        own_handle_list_in_epoch(s, handles)
        for i = 1, #ATTR_KEYS do
          local key = ATTR_KEYS[i]
          local okSig, sig = pcall(getSigFn, unit, key)
          if okSig and sig and sig.Connect then
            local okConn, conn = pcall(sig.Connect, sig, function(newVal)
              if newVal ~= nil then
                attrs[key] = newVal
              elseif getAttrFn then
                local okVal, val = pcall(getAttrFn, unit, key)
                if okVal then
                  attrs[key] = val
                end
              end
            end)
            if okConn and conn ~= nil then
              handles[#handles + 1] = conn
            else
              allConnected = false
              break
            end
          else
            allConnected = false
            break
          end
        end
      end))
      if allConnected then
        eventDriven = true
      else
        unitAttrDock:drop(unitKey)
      end
    end

    -- SE 客户端中 GetAttributes() 可能仅返回空表而不包含服务端复制属性，
    -- 仅当批量读取至少命中一个有效属性键时才信任批量结果，否则回退逐键初始化读取；
    -- 对非 table（真实 SE userdata）一旦批量无效则记住 skipBatchGetAttributes，消除批量入视距尖刺
    local isTable = (type(unit) == "table")
    local filledByBatch = false
    if isTable or not skipBatchGetAttributes then
      local getAllFn = isTable and unit.GetAttributes or safe_get(unit, "GetAttributes")
      if type(getAllFn) == "function" then
        local okAll, allAttrs = pcall(getAllFn, unit)
        if okAll and type(allAttrs) == "table" then
          local hitAny = false
          for i = 1, #ATTR_KEYS do
            local key = ATTR_KEYS[i]
            local val = allAttrs[key]
            if val ~= nil then
              attrs[key] = val
              hitAny = true
            end
          end
          filledByBatch = hitAny
        end
      end
      if not isTable and not filledByBatch then
        skipBatchGetAttributes = true
      end
    end
    if not filledByBatch then
      read_attrs_fast(unit, attrs, getAttrFn)
    end

    attrCache[unit] = {
      attrs = attrs,
      eventDriven = eventDriven,
      getAttrFn = getAttrFn,
    }
    return attrs
  end

  local function track_player_character(player, char)
    if player == nil then
      return
    end
    local prevChar = trackedPlayerChar[player]
    if prevChar ~= char then
      if prevChar ~= nil then
        cleanup_unit_attr_cache(prevChar)
      end
      trackedPlayerChar[player] = char
    end
  end

  local function set_dummy_id_mapping(unit, newId)
    local oldId = trackedDummyId[unit]
    if oldId == newId then
      return
    end
    if oldId ~= nil and dummyById[oldId] == unit then
      dummyById[oldId] = nil
    end
    if newId ~= nil and newId ~= "" then
      trackedDummyId[unit] = newId
      dummyById[newId] = unit
    else
      trackedDummyId[unit] = nil
    end
  end

  local function read_virtual_unit_id(unit)
    local getAttrFn = unit.GetAttribute
    if not getAttrFn then
      return nil
    end
    local val
    if type(unit) == "table" then
      val = getAttrFn(unit, ATTR_UNIT_ID)
      if val == nil or val == "" then
        val = getAttrFn(unit, ATTR_DUMMY_ID)
      end
    else
      local okUnit, resUnit = pcall(getAttrFn, unit, ATTR_UNIT_ID)
      if okUnit and resUnit ~= nil and resUnit ~= "" then
        val = resUnit
      else
        local okDummy, resDummy = pcall(getAttrFn, unit, ATTR_DUMMY_ID)
        if okDummy then
          val = resDummy
        end
      end
    end
    if val ~= nil and val ~= "" then
      return val
    end
    return nil
  end

  local function get_dummy_id_cached(unit)
    local cached = trackedDummyId[unit]
    if cached ~= nil then
      return cached
    end
    local val = read_virtual_unit_id(unit)
    if val ~= nil then
      set_dummy_id_mapping(unit, val)
      return val
    end
    return nil
  end

  local function is_bot_name(name)
    if type(name) ~= "string" then
      return false
    end
    return string.sub(name, 1, 4) == "Bot_" or string.sub(name, 1, #BOT_USER_PREFIX) == BOT_USER_PREFIX
  end

  local function is_dummy_name(name)
    if type(name) ~= "string" then
      return false
    end
    return string.sub(name, 1, 6) == "Dummy_" or string.sub(name, 1, #GM_DUMMY_PREFIX) == GM_DUMMY_PREFIX
  end

  local function is_dummy_candidate(unit, fromBotContainer)
    if not unit or not is_object_like(unit) then
      return false, nil
    end
    local unitId = read_virtual_unit_id(unit)
    local isBotAttr = (safe_get_attr(unit, ATTR_IS_BOT) == true)
    if not isStudioFlag then
      if fromBotContainer == true or isBotAttr then
        return true, unitId
      end
      if unitId ~= nil and Config.is_bot_user_id and Config.is_bot_user_id(unitId) then
        return true, unitId
      end
      if is_bot_name(unit.Name) then
        return true, unitId
      end
      return false, nil
    end

    if fromBotContainer == true or isBotAttr then
      return true, unitId
    end
    if unitId ~= nil then
      return true, unitId
    end
    if safe_get_attr(unit, ATTR_IS_DUMMY) == true then
      return true, nil
    end
    local name = unit.Name
    if is_dummy_name(name) or is_bot_name(name) then
      return true, nil
    end
    return false, nil
  end

  local function add_candidate_unit(unit, fromBotContainer)
    if not unit or trackedDummyIndex[unit] ~= nil then
      return
    end
    local okCand, initialDummyId = is_dummy_candidate(unit, fromBotContainer)
    if not okCand then
      return
    end
    local idx = #trackedDummyList + 1
    trackedDummyList[idx] = unit
    trackedDummyIndex[unit] = idx
    if unit.Parent ~= nil then
      trackedDummyHadParent[unit] = true
    end
    if initialDummyId ~= nil then
      set_dummy_id_mapping(unit, initialDummyId)
    end
    local getSigFn = unit.GetAttributeChangedSignal
    if type(getSigFn) == "function" and is_dock_alive(unitIdDock) and not hostDisposed then
      local unitKey = get_unit_dock_key(unit)
      local connectedAny = false
      unitIdDock:call(unitKey, lifecycle.Effect.new("DummyId:" .. unitKey, function(s)
        local handles = {}
        own_handle_list_in_epoch(s, handles)
        local idAttrKeys = { ATTR_UNIT_ID, ATTR_DUMMY_ID }
        for kIdx = 1, #idAttrKeys do
          local attrKey = idAttrKeys[kIdx]
          local okSig, sig = pcall(getSigFn, unit, attrKey)
          if okSig and sig and sig.Connect then
            local okConn, conn = pcall(sig.Connect, sig, function(newVal)
              if newVal ~= nil and newVal ~= "" then
                set_dummy_id_mapping(unit, newVal)
              else
                set_dummy_id_mapping(unit, read_virtual_unit_id(unit))
              end
            end)
            if okConn and conn ~= nil then
              handles[#handles + 1] = conn
              connectedAny = true
            end
          end
        end
      end))
      if not connectedAny then
        unitIdDock:drop(unitKey)
      end
    end
  end

  local function remove_candidate_unit(unit)
    if not unit then
      return
    end
    local idx = trackedDummyIndex[unit]
    if idx ~= nil then
      local lastIdx = #trackedDummyList
      local lastUnit = trackedDummyList[lastIdx]
      trackedDummyList[lastIdx] = nil
      if idx < lastIdx then
        trackedDummyList[idx] = lastUnit
        trackedDummyIndex[lastUnit] = idx
      end
      trackedDummyIndex[unit] = nil
    end
    trackedDummyHadParent[unit] = nil
    set_dummy_id_mapping(unit, nil)
    cleanup_unit_attr_cache(unit)
  end

  local function scan_container_children(container, fromBotContainer)
    if not container then
      return
    end
    if container.GetChildren then
      local okCh, children = pcall(container.GetChildren, container)
      if okCh and is_object_like(children) then
        for i = 1, #children do
          local child = children[i]
          if child and trackedDummyIndex[child] == nil then
            add_candidate_unit(child, fromBotContainer)
          end
        end
      end
    elseif is_object_like(container.children) then
      local children = container.children
      for i = 1, #children do
        local child = children[i]
        if child and trackedDummyIndex[child] == nil then
          add_candidate_unit(child, fromBotContainer)
        end
      end
    end
  end

  local function remove_units_in_container(oldContainer)
    if oldContainer == nil then
      return
    end
    for i = #trackedDummyList, 1, -1 do
      local unit = trackedDummyList[i]
      if unit ~= nil and safe_get(unit, "Parent") == oldContainer then
        remove_candidate_unit(unit)
      end
    end
  end

  local function bind_bot_container(container)
    if cachedBotContainer == container then
      return
    end
    local prevContainer = cachedBotContainer
    if is_dock_alive(containerDock) and not hostDisposed then
      containerDock:drop("bot")
    end
    cachedBotContainer = container
    hasBotContainerChildAdded = false
    hasBotContainerChildRemoved = false
    if prevContainer ~= nil then
      remove_units_in_container(prevContainer)
    end
    if not container or not is_dock_alive(containerDock) or hostDisposed then
      return
    end

    containerDock:call("bot", lifecycle.Effect.new("BotContainerWatcher", function(s)
      local cAdded = safe_get(container, "ChildAdded")
      if connect_signal_in_epoch(s, cAdded, function(child)
        add_candidate_unit(child, true)
      end) ~= nil then
        hasBotContainerChildAdded = true
      end

      local cRemoved = safe_get(container, "ChildRemoved")
      if connect_signal_in_epoch(s, cRemoved, function(child)
        remove_candidate_unit(child)
      end) ~= nil then
        hasBotContainerChildRemoved = true
      end
    end))

    scan_container_children(container, true)
  end

  local function bind_dummy_container(container)
    if cachedDummyContainer == container then
      return
    end
    local prevContainer = cachedDummyContainer
    if is_dock_alive(containerDock) and not hostDisposed then
      containerDock:drop("dummy")
    end
    cachedDummyContainer = container
    hasContainerChildAdded = false
    hasContainerChildRemoved = false
    if prevContainer ~= nil then
      remove_units_in_container(prevContainer)
    end
    if not container or not is_dock_alive(containerDock) or hostDisposed then
      return
    end

    containerDock:call("dummy", lifecycle.Effect.new("DummyContainerWatcher", function(s)
      local cAdded = safe_get(container, "ChildAdded")
      if connect_signal_in_epoch(s, cAdded, function(child)
        add_candidate_unit(child, false)
      end) ~= nil then
        hasContainerChildAdded = true
      end

      local cRemoved = safe_get(container, "ChildRemoved")
      if connect_signal_in_epoch(s, cRemoved, function(child)
        remove_candidate_unit(child)
      end) ~= nil then
        hasContainerChildRemoved = true
      end
    end))

    scan_container_children(container, false)
  end

  local function extract_ice_id_from_name(unit)
    if not unit then
      return nil
    end
    local name = safe_get(unit, "Name")
    if type(name) ~= "string" then
      return nil
    end
    return string.match(name, "^IceBlock_(.+)$")
  end

  local function track_ice_unit(unit)
    local iceKey = extract_ice_id_from_name(unit)
    if iceKey ~= nil then
      trackedIceById[iceKey] = unit
      return true
    end
    return false
  end

  local function untrack_ice_unit(unit)
    local iceKey = extract_ice_id_from_name(unit)
    if iceKey ~= nil and trackedIceById[iceKey] == unit then
      trackedIceById[iceKey] = nil
      return true
    end
    return false
  end

  local function extract_drop_key_from_name(unit)
    if not unit then
      return nil
    end
    local name = safe_get(unit, "Name")
    if type(name) ~= "string" then
      return nil
    end
    return string.match(name, "^LootDrop_(.+)$")
  end

  local function disconnect_drop_attr_conn(rec)
    if rec and rec.rewardAttrConn ~= nil then
      disconnect_handle(rec.rewardAttrConn)
      rec.rewardAttrConn = nil
    end
  end

  -- 世界掉落由服务端创建在贴地落点；客户端以名字为键记录服务端落点，
  -- 之后只在本地做悬浮起伏与自转（SE 客户端每次取到的单位代理不稳定，不能以单位对象为键）
  local function track_drop_unit(unit)
    local dropKey = extract_drop_key_from_name(unit)
    if dropKey == nil then
      return false
    end
    local pos = safe_get(unit, "Position")
    if pos ~= nil and trackedDropByKey[dropKey] == nil then
      local rewardId = safe_get_attr(unit, ATTR_DROP_REWARD_ID)
      local initPivotCf = nil
      if unit.GetPivot then
        local okPiv, curCf = pcall(unit.GetPivot, unit)
        if okPiv and curCf then
          initPivotCf = curCf
        end
      end
      local rec = {
        unit = unit,
        x = pos.x,
        y = pos.y,
        z = pos.z,
        phase = VisualAssets.loot_drop_hover_phase(dropKey),
        rewardId = rewardId,
        initPivotCf = initPivotCf,
        poseResolved = false,
        poseProbeCount = 0,
        rewardAttrConn = nil,
        restPose = nil,
      }
      -- 若服务端属性尚未同步到位，优先订阅一次性变更信号，避免每帧轮询或有限帧数后永久错位
      if (rewardId == nil or rewardId == "") and type(unit.GetAttributeChangedSignal) == "function" then
        local okSig, sig = pcall(unit.GetAttributeChangedSignal, unit, ATTR_DROP_REWARD_ID)
        if okSig and sig and sig.Connect then
          local okConn, conn = pcall(sig.Connect, sig, function(newVal)
            local resolved = newVal
            if resolved == nil or resolved == "" then
              resolved = safe_get_attr(unit, ATTR_DROP_REWARD_ID)
            end
            if resolved ~= nil and resolved ~= "" then
              rec.rewardId = resolved
              rec.poseResolved = false
              disconnect_drop_attr_conn(rec)
            end
          end)
          if okConn and conn ~= nil then
            rec.rewardAttrConn = conn
            rec.poseResolved = true
          end
        end
      end
      trackedDropByKey[dropKey] = rec
    end
    return true
  end

  local function untrack_drop_unit(unit)
    local dropKey = extract_drop_key_from_name(unit)
    if dropKey == nil then
      return false
    end
    disconnect_drop_attr_conn(trackedDropByKey[dropKey])
    trackedDropByKey[dropKey] = nil
    return true
  end

  local function track_world_visual_unit(unit)
    return track_ice_unit(unit) or track_drop_unit(unit)
  end

  local function untrack_world_visual_unit(unit)
    return untrack_ice_unit(unit) or untrack_drop_unit(unit)
  end

  local function ensure_world_dummy_tracking()
    if not World or worldScanInitialized or hostDisposed then
      return
    end
    worldScanInitialized = true

    if worldDock ~= nil then
      worldDock:call("world_children", lifecycle.Effect.new("WorldChildrenWatcher", function(s)
        local childAddedSig = safe_get(World, "ChildAdded")
        if connect_signal_in_epoch(s, childAddedSig, function(child)
          if child and child.Name == BOT_CONTAINER_NAME then
            bind_bot_container(child)
          elseif isStudioFlag and child and child.Name == GM_DUMMY_CONTAINER_NAME then
            bind_dummy_container(child)
          elseif not track_world_visual_unit(child) then
            add_candidate_unit(child, false)
          end
        end) ~= nil then
          hasWorldChildAdded = true
        end

        local childRemovedSig = safe_get(World, "ChildRemoved")
        if connect_signal_in_epoch(s, childRemovedSig, function(child)
          if child == cachedBotContainer then
            bind_bot_container(nil)
          elseif isStudioFlag and child == cachedDummyContainer then
            bind_dummy_container(nil)
          elseif not untrack_world_visual_unit(child) then
            remove_candidate_unit(child)
          end
        end) ~= nil then
          hasWorldChildRemoved = true
        end
      end))
    end

    if World.FindFirstChild then
      local okBot, foundBot = pcall(World.FindFirstChild, World, BOT_CONTAINER_NAME)
      if okBot and foundBot ~= nil then
        bind_bot_container(foundBot)
      end
      if isStudioFlag then
        local okFind, found = pcall(World.FindFirstChild, World, GM_DUMMY_CONTAINER_NAME)
        if okFind and found ~= nil then
          bind_dummy_container(found)
        end
      end
    end

    if World.GetChildren then
      local okCh, children = pcall(World.GetChildren, World)
      if okCh and is_object_like(children) then
        for i = 1, #children do
          local child = children[i]
          if child ~= cachedDummyContainer and child ~= cachedBotContainer then
            if not track_world_visual_unit(child) then
              add_candidate_unit(child, false)
            end
          end
        end
      end
    elseif is_object_like(safe_get(World, "children")) then
      local children = World.children
      for i = 1, #children do
        local child = children[i]
        if child ~= cachedDummyContainer and child ~= cachedBotContainer then
          if not track_world_visual_unit(child) then
            add_candidate_unit(child, false)
          end
        end
      end
    end
  end

  local function resolve_bot_container()
    if not World then
      return nil
    end
    if cachedBotContainer ~= nil then
      if cachedBotContainer.Parent ~= nil then
        return cachedBotContainer
      end
      bind_bot_container(nil)
    end
    if not hasWorldChildAdded and World.FindFirstChild then
      local okFind, found = pcall(World.FindFirstChild, World, BOT_CONTAINER_NAME)
      if okFind and found ~= nil then
        bind_bot_container(found)
      end
    end
    return cachedBotContainer
  end

  local function resolve_dummy_container()
    if not isStudioFlag or not World then
      return nil
    end
    if cachedDummyContainer ~= nil then
      if cachedDummyContainer.Parent ~= nil then
        return cachedDummyContainer
      end
      bind_dummy_container(nil)
    end
    if not hasWorldChildAdded and World.FindFirstChild then
      local okFind, found = pcall(World.FindFirstChild, World, GM_DUMMY_CONTAINER_NAME)
      if okFind and found ~= nil then
        bind_dummy_container(found)
      end
    end
    return cachedDummyContainer
  end

  local playerRemovingSig = safe_get(Players, "PlayerRemoving")
  if playerRemovingSig and playerRemovingSig.Connect and worldDock ~= nil then
    worldDock:call("player_removing", lifecycle.Effect.new("PlayerRemovingWatcher", function(s)
      connect_signal_in_epoch(s, playerRemovingSig, function(player)
        local char = (player and player.Character) or (player and trackedPlayerChar[player])
        if player then
          trackedPlayerChar[player] = nil
        end
        if char then
          cleanup_unit_attr_cache(char)
        end
      end)
    end))
  end

  local remove_red_name_badge
  local remove_kill_callout

  local function dispose_render_unit_cache(cache)
    for unit in pairs(cache) do
      if unit ~= nil then
        if unit.Destroy then
          pcall(unit.Destroy, unit)
        else
          pcall(function() unit.ModelVisible = false end)
        end
      end
    end
  end

  function adapter.destroy()
    if not hostDisposed then
      for userId in pairs(activeRedNameBadges) do
        if remove_red_name_badge then
          remove_red_name_badge(userId)
        end
      end
      for userId in pairs(activeKillCallouts) do
        if remove_kill_callout then
          remove_kill_callout(userId)
        end
      end
      dispose_render_unit_cache(debugMarkerStateCache)
      dispose_render_unit_cache(bladeStateCache)
      dispose_render_unit_cache(heldStateCache)
      hostDisposed = true
      clientHostTree:dispose()
      worldDock = nil
      containerDock = nil
      unitAttrDock = nil
      unitIdDock = nil
    end
    attrCache = setmetatable({}, { __mode = "k" })
    trackedPlayerChar = setmetatable({}, { __mode = "k" })
    unitKeyByObj = setmetatable({}, { __mode = "k" })
    trackedDummyIndex = {}
    trackedDummyHadParent = {}
    trackedDummyList = {}
    trackedDummyId = {}
    dummyById = {}
    trackedIceById = {}
    for _, rec in pairs(trackedDropByKey) do
      disconnect_drop_attr_conn(rec)
    end
    trackedDropByKey = {}
    bladeStateCache = {}
    heldStateCache = {}
    debugMarkerStateCache = {}
    activeRedNameBadges = {}
    activeRedNameFrame = {}
    activeKillCallouts = {}
    activeKillCalloutFrame = {}
    bladePool = {}
    activeBlades = {}
    slotMapPool = {}
    heldPools = {}
    activeHeld = {}
    activeHeldKind = {}
    activeHeldFrame = {}
    speedTrailPool = {}
    activeSpeedTrails = {}
    activeSpeedTrailFrame = {}
    debugMarkerPool = {}
    debugMarkerActive = {}
    debugMarkerActiveCount = 0
    debugMarkerUsed = 0
    cachedDummyContainer = nil
    cachedBotContainer = nil
    cachedLocalPlayer = nil
    worldScanInitialized = false
    hasWorldChildAdded = false
    hasWorldChildRemoved = false
    hasContainerChildAdded = false
    hasContainerChildRemoved = false
    hasBotContainerChildAdded = false
    hasBotContainerChildRemoved = false
    dummyPatrolTick = 0
    skipBatchGetAttributes = false
    cachedPlayerUserdataGetPos = nil
    cachedDummyUserdataGetPos = nil
    dummyPosProbed = false
    userdataSpeedCache = { probed = false, prop = nil }
    metatableSpeedCache = { probed = false, prop = nil }
  end

  function world.get_server_time()
    if World and World.GetServerTime then
      return World:GetServerTime()
    end
    return 0.0
  end

  function world.get_local_char_attrs()
    if hostDisposed then
      return EMPTY_ATTRS
    end
    local lp = resolve_local_player()
    if lp == nil then
      return EMPTY_ATTRS
    end
    local char = nil
    if type(lp) == "table" and getmetatable(lp) == nil then
      char = lp.Character
    else
      local okChar, c = pcall(read_character_prop, lp)
      if okChar then
        char = c
      end
    end
    track_player_character(lp, char)
    if char == nil then
      return EMPTY_ATTRS
    end
    return get_or_init_unit_attrs(char)
  end

  function world.get_local_position()
    local lp = resolve_local_player()
    if lp == nil then
      return nil
    end
    local char = nil
    if type(lp) == "table" and getmetatable(lp) == nil then
      char = lp.Character
    else
      local okChar, c = pcall(read_character_prop, lp)
      if okChar then
        char = c
      end
    end
    if not char then
      return nil
    end
    local pos
    if type(char) == "table" then
      pos = char:GetPosition()
    else
      cachedPlayerUserdataGetPos = cachedPlayerUserdataGetPos or char.GetPosition
      pos = cachedPlayerUserdataGetPos(char)
    end
    if not pos then
      return nil
    end
    return pos.x, pos.y, pos.z
  end

  function world.get_player_render_inputs(lx, lz)
    local list = renderInputsBuf
    local n = 0
    local hasViewFilter = (lx ~= nil and lz ~= nil)

    if Players and Players.GetPlayers then
      local players = Players:GetPlayers()
      for i = 1, #players do
        local player = players[i]
        local char = player and player.Character
        track_player_character(player, char)
        if char then
          local pos
          if type(char) == "table" then
            pos = char:GetPosition()
          else
            cachedPlayerUserdataGetPos = cachedPlayerUserdataGetPos or char.GetPosition
            pos = cachedPlayerUserdataGetPos(char)
          end
          if pos then
            local px, py, pz = pos.x, pos.y, pos.z
            local attrs = get_or_init_unit_attrs(char)
            local include = true
            if hasViewFilter then
              local dx = lx - px
              local dz = lz - pz
              if (dx * dx + dz * dz) > VIEW_DIST_SQ and not (attrs and attrs[ATTR_IS_LEADER]) then
                include = false
              end
            end
            if include then
              local snap = snapByUnit[char]
              if snap == nil then
                snap = {}
                snapByUnit[char] = snap
              end
              snap.userId = player.UserId
              snap.x = px
              snap.y = py
              snap.z = pz
              snap.attrs = attrs
              n = n + 1
              list[n] = snap
            end
          end
        end
      end
    end

    if World then
      ensure_world_dummy_tracking()
      local botContainer = resolve_bot_container()
      if botContainer and not hasBotContainerChildAdded then
        scan_container_children(botContainer, true)
      end
      local container = isStudioFlag and resolve_dummy_container() or nil
      if container and not hasContainerChildAdded then
        scan_container_children(container, false)
      end

      dummyPatrolTick = dummyPatrolTick + 1
      local fullEventTracked = (hasWorldChildAdded and hasWorldChildRemoved)
        and (botContainer == nil or (hasBotContainerChildAdded and hasBotContainerChildRemoved))
        and (container == nil or (hasContainerChildAdded and hasContainerChildRemoved))
      local checkParentThisFrame = (not fullEventTracked) or (dummyPatrolTick % 30 == 0)

      local i = 1
      local dummyCount = #trackedDummyList
      while i <= dummyCount do
        local unit = trackedDummyList[i]
        local stillValid = true
        if type(unit) == "table" and rawget(unit, "destroyed") == true then
          stillValid = false
        elseif checkParentThisFrame and trackedDummyHadParent[unit] and unit.Parent == nil then
          stillValid = false
        end
        if not stillValid then
          remove_candidate_unit(unit)
          dummyCount = #trackedDummyList
        else
          local dummyId = trackedDummyId[unit]
          if dummyId == nil then
            dummyId = get_dummy_id_cached(unit)
          end
          if dummyId ~= nil then
            local pos
            if type(unit) == "table" then
              local getPos = unit.GetPosition
              pos = getPos and getPos(unit) or unit.Position
            else
              if not dummyPosProbed then
                dummyPosProbed = true
                local okGp, gp = pcall(read_get_position_prop, unit)
                if okGp and type(gp) == "function" then
                  cachedDummyUserdataGetPos = gp
                end
              end
              pos = cachedDummyUserdataGetPos and cachedDummyUserdataGetPos(unit) or unit.Position
            end
            if pos then
              local px, py, pz = pos.x, pos.y, pos.z
              local entry = attrCache[unit]
              local attrs = (entry and entry.eventDriven) and entry.attrs or get_or_init_unit_attrs(unit)
              local inView = true
              if hasViewFilter then
                local dx = lx - px
                local dz = lz - pz
                if (dx * dx + dz * dz) > VIEW_DIST_SQ and not (attrs and attrs[ATTR_IS_LEADER]) then
                  inView = false
                end
              end
              if inView then
                local snap = snapByUnit[unit]
                if snap == nil then
                  snap = {}
                  snapByUnit[unit] = snap
                end
                snap.userId = dummyId
                snap.x = px
                snap.y = py
                snap.z = pz
                snap.attrs = attrs
                n = n + 1
                list[n] = snap
              end
            end
          end
          i = i + 1
        end
      end
    end

    for j = n + 1, lastRenderInputCount do
      list[j] = nil
    end
    lastRenderInputCount = n
    return list
  end

  local vec2New = e.Vector2 and e.Vector2.New or nil
  local vec3New = e.Vector3 and e.Vector3.New or nil
  local color3FromRGB = e.Color3 and e.Color3.FromRGB or nil
  local cframeLib = e.CFrame
  local cframeNew = cframeLib and cframeLib.New or nil
  local cframeLookAlong = cframeLib and cframeLib.LookAlong or nil
  local upVec = vec3New and vec3New(0, 1, 0) or nil
  local bladeRotOffset = nil
  if VisualAssets.BLADE_ROTATION_OFFSET and cframeLib and cframeLib.FromEulerAnglesXYZ then
    local rot = VisualAssets.BLADE_ROTATION_OFFSET
    bladeRotOffset = cframeLib.FromEulerAnglesXYZ(rot.x or 0, rot.y or 0, rot.z or 0)
  end

  local useFastBladeCFrame = false
  local b00, b01, b02 = 1.0, 0.0, 0.0
  local b10, b11, b12 = 0.0, 1.0, 0.0
  local b20, b21, b22 = 0.0, 0.0, 1.0
  if cframeNew and cframeLookAlong and vec3New then
    local hasOffsetMatrix = true
    if bladeRotOffset ~= nil then
      local _, _, _, r00, r01, r02, r10, r11, r12, r20, r21, r22 = extract_cframe_components(bladeRotOffset)
      if r00 ~= nil then
        b00, b01, b02 = r00, r01, r02
        b10, b11, b12 = r10, r11, r12
        b20, b21, b22 = r20, r21, r22
      else
        hasOffsetMatrix = false
      end
    end
    if hasOffsetMatrix then
      local okProbe, matched = pcall(function()
        local tx, ty, tz = 1.0, 2.0, 3.0
        local dx, dz = 0.6, 0.8
        local refCf = cframeLookAlong(vec3New(tx, ty, tz), vec3New(dx, 0.0, dz), upVec)
        if bladeRotOffset ~= nil then
          refCf = refCf * bladeRotOffset
        end
        local fastCf = cframeNew(
          tx, ty, tz,
          -dz * b00 - dx * b20, -dz * b01 - dx * b21, -dz * b02 - dx * b22,
          b10, b11, b12,
          dx * b00 - dz * b20, dx * b01 - dz * b21, dx * b02 - dz * b22
        )
        local rx, ry, rz, rr00, rr01, rr02, rr10, rr11, rr12, rr20, rr21, rr22 = extract_cframe_components(refCf)
        local fx, fy, fz, fr00, fr01, fr02, fr10, fr11, fr12, fr20, fr21, fr22 = extract_cframe_components(fastCf)
        if rx == nil or fx == nil then
          return false
        end
        return components_near(
          rx, ry, rz, rr00, rr01, rr02, rr10, rr11, rr12, rr20, rr21, rr22,
          fx, fy, fz, fr00, fr01, fr02, fr10, fr11, fr12, fr20, fr21, fr22
        )
      end)
      if okProbe and matched then
        useFastBladeCFrame = true
      end
    end
  end

  local useFastHeldCFrame = false
  if cframeNew and vec3New then
    local okHeld, matched = pcall(function()
      local refCf = cframeNew(vec3New(1.0, 2.0, 3.0))
      local fastCf = cframeNew(1.0, 2.0, 3.0)
      local rx, ry, rz, rr00, rr01, rr02, rr10, rr11, rr12, rr20, rr21, rr22 = extract_cframe_components(refCf)
      local fx, fy, fz, fr00, fr01, fr02, fr10, fr11, fr12, fr20, fr21, fr22 = extract_cframe_components(fastCf)
      if rx == nil or fx == nil then
        return false
      end
      return components_near(
        rx, ry, rz, rr00, rr01, rr02, rr10, rr11, rr12, rr20, rr21, rr22,
        fx, fy, fz, fr00, fr01, fr02, fr10, fr11, fr12, fr20, fr21, fr22
      )
    end)
    if okHeld and matched then
      useFastHeldCFrame = true
    end
  end

  local isDefaultBladeRot = false
  if useFastBladeCFrame then
    local abs = math.abs
    if abs(b00) < 1e-6 and abs(b01 + 1.0) < 1e-6 and abs(b02) < 1e-6
      and abs(b10) < 1e-6 and abs(b11) < 1e-6 and abs(b12 + 1.0) < 1e-6
      and abs(b20 - 1.0) < 1e-6 and abs(b21) < 1e-6 and abs(b22) < 1e-6 then
      isDefaultBladeRot = true
    end
  end

  local bladeBaseRenderLen = VisualAssets.BLADE_BASE_RENDER_LENGTH
  local bladeRenderHeight = VisualAssets.BLADE_RENDER_HEIGHT
  local bladeRenderThickness = VisualAssets.BLADE_RENDER_THICKNESS

  local function create_blade_unit()
    if hostDisposed or not World or not World.CreateUnit then
      return nil
    end
    local props = {
      ModelVisible = false,
      CastShadow = false,
    }
    if VisualAssets.BLADE_RENDER_MESH_ID and VisualAssets.BLADE_RENDER_MESH_ID ~= "" then
      props.RenderMeshId = VisualAssets.BLADE_RENDER_MESH_ID
    end
    if VisualAssets.BLADE_RENDER_SKIN_ID and VisualAssets.BLADE_RENDER_SKIN_ID ~= "" then
      props.SkinId = VisualAssets.BLADE_RENDER_SKIN_ID
    end
    local unit = World:CreateUnit("RenderUnit", props)
    if unit ~= nil then
      bladeStateCache[unit] = { visible = false }
    end
    return unit
  end

  local function update_blade_unit(unit, rootX, rootY, rootZ, dirX, dirZ, len, thickScale, r, gVal, b)
    local cache = bladeStateCache[unit]
    if not cache then
      cache = {}
      bladeStateCache[unit] = cache
    end
    if cache.visible ~= true then
      unit.ModelVisible = true
      cache.visible = true
    end
    if cache.length ~= len or cache.thickScale ~= thickScale then
      unit.Scale = vec3New(
        bladeRenderHeight,
        len / bladeBaseRenderLen,
        bladeRenderThickness * thickScale
      )
      cache.length = len
      cache.thickScale = thickScale
    end
    if color3FromRGB and r ~= nil and (cache.r ~= r or cache.g ~= gVal or cache.b ~= b) then
      unit.ModelColor1 = color3FromRGB(r, gVal, b)
      cache.r, cache.g, cache.b = r, gVal, b
    end
    if isDefaultBladeRot then
      unit:PivotTo(cframeNew(
        rootX, rootY, rootZ,
        -dirX, dirZ, 0.0,
        0.0, 0.0, -1.0,
        -dirZ, -dirX, 0.0
      ))
    elseif useFastBladeCFrame then
      unit:PivotTo(cframeNew(
        rootX, rootY, rootZ,
        -dirZ * b00 - dirX * b20, -dirZ * b01 - dirX * b21, -dirZ * b02 - dirX * b22,
        b10, b11, b12,
        dirX * b00 - dirZ * b20, dirX * b01 - dirZ * b21, dirX * b02 - dirZ * b22
      ))
    else
      local cf = cframeLookAlong(vec3New(rootX, rootY, rootZ), vec3New(dirX, 0, dirZ), upVec or vec3New(0, 1, 0))
      if bladeRotOffset ~= nil then
        cf = cf * bladeRotOffset
      end
      unit:PivotTo(cf)
    end
  end

  local function hide_blade_unit(unit)
    local cache = bladeStateCache[unit]
    if cache then
      cache.visible = false
    end
    unit.ModelVisible = false
  end

  local function recycle_blade_slot_map(slots)
    local maxSlot = slots.maxSlot
    for s = 0, maxSlot do
      local unit = slots[s]
      if unit ~= nil then
        hide_blade_unit(unit)
        bladePool[#bladePool + 1] = unit
        slots[s] = nil
      end
    end
    slots.maxSlot = -1
    slots.frame = 0
    slotMapPool[#slotMapPool + 1] = slots
  end

  local heldRotOffsetByItem = {}
  local canMulHeldCFrame = false
  if cframeNew and vec3New and cframeLib and cframeLib.FromEulerAnglesXYZ then
    local okMul = pcall(function()
      local base = useFastHeldCFrame and cframeNew(1.0, 2.0, 3.0) or cframeNew(vec3New(1.0, 2.0, 3.0))
      local rot = cframeLib.FromEulerAnglesXYZ(-math.pi / 2, 0.0, 0.0)
      local combined = base * rot
      return combined ~= nil
    end)
    if okMul then
      canMulHeldCFrame = true
      for itemKey, cfg in pairs(VisualAssets.HELD_ITEM_VISUALS or {}) do
        if cfg and Protocol.is_nonzero_vec3(cfg.rotationOffset) then
          local rot = cfg.rotationOffset
          heldRotOffsetByItem[itemKey] = cframeLib.FromEulerAnglesXYZ(rot.x or 0.0, rot.y or 0.0, rot.z or 0.0)
        end
      end
    end
  end

  local function create_held_unit(itemId)
    if hostDisposed or not World or not World.CreateUnit or not vec3New then
      return nil
    end
    local cfg = itemId and VisualAssets.HELD_ITEM_VISUALS and VisualAssets.HELD_ITEM_VISUALS[itemId] or nil
    local scale = (cfg and cfg.scale) or VisualAssets.HELD_ITEM_SCALE
    local props = {
      ModelVisible = false,
      CastShadow = false,
      Scale = vec3New(scale, scale, scale),
    }
    if cfg and cfg.meshId and cfg.meshId ~= "" then
      props.RenderMeshId = cfg.meshId
    end
    if cfg and cfg.skinId and cfg.skinId ~= "" then
      props.SkinId = cfg.skinId
    end
    local unit = World:CreateUnit("RenderUnit", props)
    if unit ~= nil then
      if color3FromRGB and cfg then
        unit.ModelColor1 = color3FromRGB(cfg.r, cfg.g, cfg.b)
      end
      heldStateCache[unit] = { visible = false, itemId = itemId }
    end
    return unit
  end

  local function update_held_unit(unit, x, y, z, itemId)
    local cache = heldStateCache[unit]
    if not cache then
      cache = {}
      heldStateCache[unit] = cache
    end
    if cache.visible ~= true then
      unit.ModelVisible = true
      cache.visible = true
    end
    local cf = useFastHeldCFrame and cframeNew(x, y, z) or cframeNew(vec3New(x, y, z))
    if canMulHeldCFrame and itemId ~= nil then
      local rotCf = heldRotOffsetByItem[itemId]
      if rotCf ~= nil then
        cf = cf * rotCf
      end
    end
    unit:PivotTo(cf)
  end

  local function hide_held_unit(unit)
    local cache = heldStateCache[unit]
    if cache then
      cache.visible = false
    end
    unit.ModelVisible = false
  end

  local speedBoostFxCfg = VisualAssets.FX_ASSETS
    and VisualAssets.FX_ASSETS.held_item_used
    and VisualAssets.FX_ASSETS.held_item_used.SpeedBoost
  local speedTrailEffectId = (speedBoostFxCfg and speedBoostFxCfg.trailEffectId) or "official://effect/1986"
  local speedTrailDuration = (speedBoostFxCfg and speedBoostFxCfg.trailDuration) or Config.SPEED_BOOST_DURATION or 10.0

  local function create_speed_trail_unit(x, y, z)
    if hostDisposed or not World or not World.CreateUnit or not vec3New or not speedTrailEffectId or speedTrailEffectId == "" then
      return nil
    end
    local ok, created = pcall(World.CreateUnit, World, "EffectUnit", {
      EffectId = speedTrailEffectId,
      Position = vec3New(x, y, z),
      Duration = speedTrailDuration,
      ForceLoop = true,
      Visible = true,
      IsMute = true,
    })
    return ok and created or nil
  end

  local function update_speed_trail_unit(unit, x, y, z)
    if unit == nil or not vec3New then
      return
    end
    local pos = vec3New(x, y, z)
    if unit.PivotTo and cframeNew then
      pcall(unit.PivotTo, unit, useFastHeldCFrame and cframeNew(x, y, z) or cframeNew(pos))
    else
      pcall(write_pos_prop, unit, pos)
    end
    safe_set(unit, "Visible", true)
  end

  local function hide_speed_trail_unit(unit)
    if unit == nil then
      return
    end
    safe_set(unit, "Visible", false)
  end

  local function create_debug_marker_unit()
    if hostDisposed or not World or not World.CreateUnit then
      return nil
    end
    local unit = World:CreateUnit("RenderUnit", {
      ModelVisible = false,
      CastShadow = false,
      ModelAlpha = 0.65,
    })
    if unit ~= nil then
      debugMarkerStateCache[unit] = { visible = false }
    end
    return unit
  end

  local function update_debug_marker_unit(unit, x, y, z, sx, sy, sz, r, gVal, b)
    if unit == nil then
      return
    end
    local cache = debugMarkerStateCache[unit]
    if not cache then
      cache = {}
      debugMarkerStateCache[unit] = cache
    end
    if cache.visible ~= true then
      unit.ModelVisible = true
      cache.visible = true
    end
    if vec3New and (cache.sx ~= sx or cache.sy ~= sy or cache.sz ~= sz) then
      unit.Scale = vec3New(sx, sy, sz)
      cache.sx, cache.sy, cache.sz = sx, sy, sz
    end
    if color3FromRGB and r ~= nil and (cache.r ~= r or cache.g ~= gVal or cache.b ~= b) then
      unit.ModelColor1 = color3FromRGB(r, gVal, b)
      cache.r, cache.g, cache.b = r, gVal, b
    end
    if useFastHeldCFrame then
      unit:PivotTo(cframeNew(x, y, z))
    elseif cframeNew and vec3New then
      unit:PivotTo(cframeNew(vec3New(x, y, z)))
    end
  end

  local function hide_debug_marker_unit(unit)
    if unit == nil then
      return
    end
    local cache = debugMarkerStateCache[unit]
    if cache then
      cache.visible = false
    end
    unit.ModelVisible = false
  end

  local function resolve_player_character(userId)
    local player = Players and Players.GetPlayerByUserId and Players:GetPlayerByUserId(userId)
    if not player and Players and Players.GetPlayers then
      local okPlayers, players = pcall(Players.GetPlayers, Players)
      if okPlayers and type(players) == "table" then
        for i = 1, #players do
          local candidate = players[i]
          if candidate and tostring(safe_get(candidate, "UserId")) == tostring(userId) then
            player = candidate
            break
          end
        end
      end
    end
    local char = player and safe_get(player, "Character") or nil
    if char then
      return char
    end
    char = dummyById[userId]
    if char then
      return char
    end
    ensure_world_dummy_tracking()
    for i = 1, #trackedDummyList do
      local unit = trackedDummyList[i]
      if get_dummy_id_cached(unit) == userId then
        return unit
      end
    end
    return nil
  end

  local function destroy_scene_badge_record(rec)
    if not rec then
      return
    end
    local label = rec.label
    if label then
      safe_set(label, "Visible", false)
      if safe_get(label, "RemoveFromParent") then
        pcall(label.RemoveFromParent, label)
      end
      if safe_get(label, "Destroy") then
        pcall(label.Destroy, label)
      end
    end
    local root = rec.root
    if root then
      safe_set(root, "Visible", false)
      if safe_get(root, "RemoveFromParent") then
        pcall(root.RemoveFromParent, root)
      end
      if safe_get(root, "Destroy") then
        pcall(root.Destroy, root)
      elseif safe_get(root, "Release") then
        pcall(root.Release, root)
      end
    end
  end

  local function remove_scene_badge(activeMap, frameMap, userId)
    local rec = activeMap[userId]
    if not rec then
      return
    end
    activeMap[userId] = nil
    frameMap[userId] = nil
    destroy_scene_badge_record(rec)
  end

  remove_red_name_badge = function(userId)
    remove_scene_badge(activeRedNameBadges, activeRedNameFrame, userId)
  end

  remove_kill_callout = function(userId)
    remove_scene_badge(activeKillCallouts, activeKillCalloutFrame, userId)
  end

  local redNameBadgeChannel = {
    active = activeRedNameBadges,
    frame = activeRedNameFrame,
    remove = remove_red_name_badge,
    labelName = "RedNameBadgeText",
  }

  local killCalloutChannel = {
    active = activeKillCallouts,
    frame = activeKillCalloutFrame,
    remove = remove_kill_callout,
    labelName = "KillCalloutText",
  }

  local function sync_scene_text_badge(channel, userId, spec)
    if hostDisposed or not SceneGui or not World or not World.CreateUnit or not vec3New then
      return false
    end
    local char = resolve_player_character(userId)
    if not char then
      channel.remove(userId)
      return false
    end

    local text = spec.text
    local fontSize = spec.fontSize
    local offsetY = spec.offsetY
    local width = spec.width
    local height = spec.height
    local textColorSpec = spec.textColor
    local outlineColorSpec = spec.outlineColor
    local outlineWidth = spec.outlineWidth or 2
    local activeMap = channel.active
    local frameMap = channel.frame
    local labelName = channel.labelName

    local tr = (textColorSpec and textColorSpec.r) or 255
    local tg = (textColorSpec and textColorSpec.g) or 255
    local tb = (textColorSpec and textColorSpec.b) or 255
    local ta = (textColorSpec and textColorSpec.a) or 255
    local or_ = (outlineColorSpec and outlineColorSpec.r) or 16
    local og = (outlineColorSpec and outlineColorSpec.g) or 18
    local ob = (outlineColorSpec and outlineColorSpec.b) or 24
    local oa = (outlineColorSpec and outlineColorSpec.a) or 255

    local rec = activeMap[userId]
    if rec and (rec.unit ~= char or rec.offsetY ~= offsetY) then
      channel.remove(userId)
      rec = nil
    end

    local function make_color(r, g, b, a)
      return (e.Color and e.Color.New) and e.Color.New(r, g, b, a) or { r = r, g = g, b = b, a = a }
    end

    if not rec then
      local okRoot, root = pcall(
        SceneGui.CreateSceneNodeAttachUnit,
        SceneGui,
        char,
        "",
        vec3New(0.0, offsetY, 0.0),
        true,
        { MaxVisibleDistance = VisualAssets.CLIENT_VIEW_DISTANCE }
      )
      if not okRoot or not root then
        return false
      end

      local textColor = make_color(tr, tg, tb, ta)
      local outlineColor = make_color(or_, og, ob, oa)
      local size = vec2New and vec2New(width, height) or { x = width, y = height }

      local labelProps = {
        Parent = root,
        Name = labelName,
        Text = text,
        TextColor = textColor,
        FontSize = fontSize,
        Size = size,
        OutlineEnabled = true,
        OutlineWidth = outlineWidth,
        OutlineColor = outlineColor,
      }
      if vec2New then
        labelProps.Anchor = vec2New(0.5, 0.5)
      end
      local hCenter = resolve_enum_member(safe_get(enumsLib, "EUITextHorizontalAlignment"), "Center")
      if hCenter ~= nil then
        labelProps.TextHorizontalAlignment = hCenter
      end
      local vCenter = resolve_enum_member(safe_get(enumsLib, "EUITextVerticalAlignment"), "Center")
      if vCenter ~= nil then
        labelProps.TextVerticalAlignment = vCenter
      end

      local okLabel, label = pcall(World.CreateUnit, World, "EUITextLabel", labelProps)
      if not okLabel or not label then
        destroy_scene_badge_record({ root = root })
        return false
      end

      rec = {
        root = root,
        label = label,
        unit = char,
        offsetY = offsetY,
        text = text,
        fontSize = fontSize,
        width = width,
        height = height,
        tr = tr,
        tg = tg,
        tb = tb,
        ta = ta,
        or_ = or_,
        og = og,
        ob = ob,
        oa = oa,
        outlineWidth = outlineWidth,
      }
      activeMap[userId] = rec
    else
      if rec.text ~= text then
        safe_set(rec.label, "Text", text)
        rec.text = text
      end
      if rec.fontSize ~= fontSize then
        safe_set(rec.label, "FontSize", fontSize)
        rec.fontSize = fontSize
      end
      if rec.width ~= width or rec.height ~= height then
        local size = vec2New and vec2New(width, height) or { x = width, y = height }
        safe_set(rec.label, "Size", size)
        rec.width = width
        rec.height = height
      end
      if rec.tr ~= tr or rec.tg ~= tg or rec.tb ~= tb or rec.ta ~= ta then
        safe_set(rec.label, "TextColor", make_color(tr, tg, tb, ta))
        rec.tr, rec.tg, rec.tb, rec.ta = tr, tg, tb, ta
      end
      if rec.or_ ~= or_ or rec.og ~= og or rec.ob ~= ob or rec.oa ~= oa then
        safe_set(rec.label, "OutlineColor", make_color(or_, og, ob, oa))
        rec.or_, rec.og, rec.ob, rec.oa = or_, og, ob, oa
      end
      if rec.outlineWidth ~= outlineWidth then
        safe_set(rec.label, "OutlineWidth", outlineWidth)
        rec.outlineWidth = outlineWidth
      end
    end

    frameMap[userId] = visualFrameId
    return true
  end

  function visuals.begin_frame()
    visualFrameId = visualFrameId + 1
    debugMarkerUsed = 0
  end

  function visuals.sync_blade(userId, slot, rootX, rootY, rootZ, dirX, dirZ, len, thickScale, r, gVal, b)
    local slots = activeBlades[userId]
    if slots == nil then
      slots = acquire_slot_map(slotMapPool)
      activeBlades[userId] = slots
    end
    slots.frame = visualFrameId
    local unit = slots[slot]
    if unit == nil then
      local pn = #bladePool
      if pn > 0 then
        unit = bladePool[pn]
        bladePool[pn] = nil
      else
        unit = create_blade_unit()
      end
      if unit == nil then
        return
      end
      slots[slot] = unit
      if slot > slots.maxSlot then
        slots.maxSlot = slot
      end
    end
    slots.f[slot] = visualFrameId
    update_blade_unit(unit, rootX, rootY, rootZ, dirX, dirZ, len, thickScale, r, gVal, b)
  end

  function visuals.sync_held_item(userId, itemId, x, y, z)
    local heldUnit = activeHeld[userId]
    if heldUnit ~= nil and activeHeldKind[userId] ~= itemId then
      hide_held_unit(heldUnit)
      local oldPool = get_kind_pool(heldPools, activeHeldKind[userId] or "_default")
      oldPool[#oldPool + 1] = heldUnit
      heldUnit = nil
    end
    if heldUnit == nil then
      local kindPool = get_kind_pool(heldPools, itemId)
      local pn = #kindPool
      if pn > 0 then
        heldUnit = kindPool[pn]
        kindPool[pn] = nil
      else
        heldUnit = create_held_unit(itemId)
      end
      if heldUnit == nil then
        return
      end
      activeHeld[userId] = heldUnit
      activeHeldKind[userId] = itemId
    end
    activeHeldFrame[userId] = visualFrameId
    update_held_unit(heldUnit, x, y, z, itemId)
  end

  function visuals.sync_speed_boost_trail(userId, x, y, z)
    local unit = activeSpeedTrails[userId]
    if unit == nil then
      local pn = #speedTrailPool
      if pn > 0 then
        unit = speedTrailPool[pn]
        speedTrailPool[pn] = nil
        if unit.Restart then
          pcall(unit.Restart, unit)
        end
      else
        unit = create_speed_trail_unit(x, y, z)
      end
      if unit == nil then
        return
      end
      activeSpeedTrails[userId] = unit
    end
    activeSpeedTrailFrame[userId] = visualFrameId
    update_speed_trail_unit(unit, x, y, z)
  end

  function visuals.sync_red_name_badge(userId, displayName, killStreak, isRedName)
    local cfg = (isRedName ~= false) and VisualAssets.RED_NAME_BADGE or VisualAssets.KILL_STREAK_BADGE
    return sync_scene_text_badge(redNameBadgeChannel, userId, {
      text = string.format("%s [%d]", tostring(displayName or userId), math.floor(tonumber(killStreak) or 0)),
      fontSize = cfg.fontSize,
      offsetY = cfg.offsetY,
      width = cfg.width,
      height = cfg.height,
      textColor = cfg.textColor,
      outlineColor = cfg.outlineColor,
      outlineWidth = cfg.outlineWidth,
    })
  end

  function visuals.sync_kill_callout(userId, text, fontSize, isRedName)
    local cfg = VisualAssets.KILL_CALLOUT
    return sync_scene_text_badge(killCalloutChannel, userId, {
      text = tostring(text or cfg.singleKillText),
      fontSize = math.floor(tonumber(fontSize) or cfg.singleKillFontSize),
      offsetY = (isRedName == true) and cfg.redNameOffsetY or cfg.offsetY,
      width = cfg.width,
      height = cfg.height,
      textColor = cfg.textColor,
      outlineColor = cfg.outlineColor,
      outlineWidth = cfg.outlineWidth,
    })
  end

  function visuals.sync_debug_marker(x, y, z, sx, sy, sz, r, gVal, b)
    debugMarkerUsed = debugMarkerUsed + 1
    local unit = debugMarkerActive[debugMarkerUsed]
    if unit == nil then
      local pn = #debugMarkerPool
      if pn > 0 then
        unit = debugMarkerPool[pn]
        debugMarkerPool[pn] = nil
      else
        unit = create_debug_marker_unit()
      end
      if unit == nil then
        debugMarkerUsed = debugMarkerUsed - 1
        return
      end
      debugMarkerActive[debugMarkerUsed] = unit
    end
    update_debug_marker_unit(unit, x, y, z, sx, sy, sz, r, gVal, b)
  end

  function visuals.clear_debug_markers()
    for i = 1, debugMarkerActiveCount do
      local unit = debugMarkerActive[i]
      if unit ~= nil then
        hide_debug_marker_unit(unit)
        debugMarkerPool[#debugMarkerPool + 1] = unit
        debugMarkerActive[i] = nil
      end
    end
    debugMarkerActiveCount = 0
    debugMarkerUsed = 0
  end

  function visuals.apply_fresnel(userId, mode)
    local player = Players and Players.GetPlayerByUserId and Players:GetPlayerByUserId(userId)
    local char = player and player.Character
    if not char then
      char = dummyById[userId]
      if not char then
        ensure_world_dummy_tracking()
        for i = 1, #trackedDummyList do
          local unit = trackedDummyList[i]
          if get_dummy_id_cached(unit) == userId then
            char = unit
            break
          end
        end
      end
    end
    if not char or not char.EnableFresnelEffect then
      return
    end
    local spec = Protocol.fresnel_spec(mode)
    local c = spec.color or {}
    local r = math.floor(c.r or 255)
    local gVal = math.floor(c.g or 255)
    local b = math.floor(c.b or 255)
    local rgb = r * 65536 + gVal * 256 + b
    pcall(char.EnableFresnelEffect, char, spec.scale, rgb, spec.intensity)
  end

  function visuals.apply_ice_scale(iceId, scaleX, scaleY, scaleZ)
    if iceId == nil then
      return
    end
    ensure_world_dummy_tracking()
    local iceKey = tostring(iceId)
    local unit = trackedIceById[iceKey]
    if not unit or (type(unit) == "table" and rawget(unit, "destroyed") == true) or safe_get(unit, "Parent") == nil then
      trackedIceById[iceKey] = nil
      unit = nil
      if World and World.FindFirstChild then
        local okFind, found = pcall(World.FindFirstChild, World, "IceBlock_" .. iceKey)
        if okFind and found ~= nil and not (type(found) == "table" and rawget(found, "destroyed") == true) then
          unit = found
          if safe_get(found, "Parent") ~= nil then
            trackedIceById[iceKey] = found
          end
        end
      end
    end
    if not unit or not vec3New then
      return
    end
    local nextScale = vec3New(scaleX, scaleY, scaleZ)
    if type(unit) == "table" and getmetatable(unit) == nil then
      unit.Scale = nextScale
    else
      safe_set(unit, "Scale", nextScale)
    end
  end

  -- 绕 Y 轴旋转的 12 分量快速 CFrame：同时探测纯 RotY 与 Translate*RotY*RotRest*Translate(-pivot) 的行主序与符号约定，
  -- 仅当两条路径全部 12 分量严格一致时启用快速路径，否则回退为欧拉角 CFrame 乘法路径
  local fromEulerXYZ = cframeLib and cframeLib.FromEulerAnglesXYZ or nil
  local composeYawRest = Protocol.compose_yaw_rest_components
  local fastYawSign = nil
  local fastRestSupported = false
  if cframeNew and fromEulerXYZ then
    local okYaw = pcall(function()
      local probeYaw = 0.7
      local c, s = math.cos(probeYaw), math.sin(probeYaw)
      local refCf = cframeNew(1.0, 2.0, 3.0) * fromEulerXYZ(0.0, probeYaw, 0.0)
      local rx, ry, rz, rr00, rr01, rr02, rr10, rr11, rr12, rr20, rr21, rr22 = extract_cframe_components(refCf)
      if rx == nil then
        return
      end
      for _, sign in ipairs({ 1.0, -1.0 }) do
        local fastCf = cframeNew(1.0, 2.0, 3.0, c, 0.0, sign * s, 0.0, 1.0, 0.0, -sign * s, 0.0, c)
        local fx, fy, fz, fr00, fr01, fr02, fr10, fr11, fr12, fr20, fr21, fr22 = extract_cframe_components(fastCf)
        if fx ~= nil and components_near(
          rx, ry, rz, rr00, rr01, rr02, rr10, rr11, rr12, rr20, rr21, rr22,
          fx, fy, fz, fr00, fr01, fr02, fr10, fr11, fr12, fr20, fr21, fr22
        ) then
          fastYawSign = sign
          break
        end
      end
      if fastYawSign ~= nil and composeYawRest then
        local probeRest = fromEulerXYZ(0.3, 0.5, -0.7)
        local _, _, _, a00, a01, a02, a10, a11, a12, a20, a21, a22 = extract_cframe_components(probeRest)
        if a00 ~= nil then
          local refRestCf = cframeNew(1.0, 2.0, 3.0) * fromEulerXYZ(0.0, probeYaw, 0.0) * probeRest * cframeNew(-0.2, -0.4, -0.6)
          local rrx, rry, rrz, rm00, rm01, rm02, rm10, rm11, rm12, rm20, rm21, rm22 = extract_cframe_components(refRestCf)
          local tx, ty, tz, fm00, fm01, fm02, fm10, fm11, fm12, fm20, fm21, fm22 = composeYawRest(
            1.0, 2.0, 3.0, probeYaw, fastYawSign,
            a00, a01, a02, a10, a11, a12, a20, a21, a22,
            0.2, 0.4, 0.6
          )
          local fastRestCf = cframeNew(tx, ty, tz, fm00, fm01, fm02, fm10, fm11, fm12, fm20, fm21, fm22)
          local ffx, ffy, ffz, f00, f01, f02, f10, f11, f12, f20, f21, f22 = extract_cframe_components(fastRestCf)
          if rrx ~= nil and ffx ~= nil and components_near(
            rrx, rry, rrz, rm00, rm01, rm02, rm10, rm11, rm12, rm20, rm21, rm22,
            ffx, ffy, ffz, f00, f01, f02, f10, f11, f12, f20, f21, f22
          ) then
            fastRestSupported = true
          end
        end
      end
    end)
    if not okYaw then
      fastYawSign = nil
      fastRestSupported = false
    end
  end

  local dropRestPoseCache = {}
  local function resolve_drop_rest_pose(rewardId)
    if not rewardId or rewardId == "" then
      return nil
    end
    local cached = dropRestPoseCache[rewardId]
    if cached ~= nil then
      return cached ~= false and cached or nil
    end
    local cfg = Config.LOOT_DROP_VISUALS and Config.LOOT_DROP_VISUALS[rewardId] or nil
    local rot = cfg and cfg.rotationOffset or nil
    local piv = cfg and cfg.pivotOffset or nil
    local hasRot = Protocol.is_nonzero_vec3(rot)
    local hasPiv = Protocol.is_nonzero_vec3(piv)
    if not hasRot and not hasPiv then
      dropRestPoseCache[rewardId] = false
      return nil
    end
    local rx = hasRot and (rot.x or 0.0) or 0.0
    local ry = hasRot and (rot.y or 0.0) or 0.0
    local rz = hasRot and (rot.z or 0.0) or 0.0
    local px = hasPiv and (piv.x or 0.0) or 0.0
    local py = hasPiv and (piv.y or 0.0) or 0.0
    local pz = hasPiv and (piv.z or 0.0) or 0.0
    local restCf = (hasRot and fromEulerXYZ) and fromEulerXYZ(rx, ry, rz) or nil
    local pivotShiftCf = (hasPiv and cframeNew) and (useFastHeldCFrame and cframeNew(-px, -py, -pz) or cframeNew(vec3New(-px, -py, -pz))) or nil
    local a00, a01, a02, a10, a11, a12, a20, a21, a22 = 1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0
    local hasRestMatrix = true
    if restCf ~= nil then
      local _, _, _, r00, r01, r02, r10, r11, r12, r20, r21, r22 = extract_cframe_components(restCf)
      if r00 ~= nil then
        a00, a01, a02, a10, a11, a12, a20, a21, a22 = r00, r01, r02, r10, r11, r12, r20, r21, r22
      else
        hasRestMatrix = false
      end
    end
    local pose = {
      hasRot = hasRot,
      hasPiv = hasPiv,
      px = px,
      py = py,
      pz = pz,
      restCf = restCf,
      pivotShiftCf = pivotShiftCf,
      hasRestMatrix = hasRestMatrix,
      a00 = a00, a01 = a01, a02 = a02,
      a10 = a10, a11 = a11, a12 = a12,
      a20 = a20, a21 = a21, a22 = a22,
    }
    dropRestPoseCache[rewardId] = pose
    return pose
  end

  local MAX_DROP_REWARD_PROBES = 2

  local function reconcile_drop_anchor_if_needed(rec)
    if rec.poseResolved then
      return
    end
    local rewardId = rec.rewardId
    if rewardId == nil or rewardId == "" then
      if not rec.unit or not rec.unit.GetAttribute then
        rec.poseResolved = true
        return
      end
      rec.poseProbeCount = (rec.poseProbeCount or 0) + 1
      rewardId = safe_get_attr(rec.unit, ATTR_DROP_REWARD_ID)
      rec.rewardId = rewardId
      if rewardId == nil or rewardId == "" then
        if rec.poseProbeCount >= MAX_DROP_REWARD_PROBES then
          rec.poseResolved = true
        end
        return
      end
    end
    rec.poseResolved = true
    disconnect_drop_attr_conn(rec)
    local pose = resolve_drop_rest_pose(rewardId)
    rec.restPose = pose
    -- 若服务端已在创建时施加初始姿态与枢轴归心，则 unit.Position 为 (dropPos - R_cur * pivotOffset)，
    -- 此处优先使用入队瞬间捕获的 initPivotCf 精确还原逻辑锚点，避免迟到属性被客户端悬停 PivotTo 覆盖
    local curCf = rec.initPivotCf
    rec.initPivotCf = nil
    if curCf == nil and pose and pose.hasPiv and rec.unit and rec.unit.GetPivot then
      local okPiv, fetched = pcall(rec.unit.GetPivot, rec.unit)
      if okPiv and fetched then
        curCf = fetched
      end
    end
    if pose and pose.hasPiv and curCf then
      local cx, cy, cz, r00, r01, r02, r10, r11, r12, r20, r21, r22 = extract_cframe_components(curCf)
      if cx ~= nil then
        local isIdentity = math.abs(r00 - 1.0) <= 1e-3 and math.abs(r11 - 1.0) <= 1e-3 and math.abs(r22 - 1.0) <= 1e-3
          and math.abs(r01) <= 1e-3 and math.abs(r02) <= 1e-3 and math.abs(r10) <= 1e-3
          and math.abs(r12) <= 1e-3 and math.abs(r20) <= 1e-3 and math.abs(r21) <= 1e-3
        if not isIdentity or not pose.hasRot then
          rec.x = cx + (r00 * pose.px + r01 * pose.py + r02 * pose.pz)
          rec.y = cy + (r10 * pose.px + r11 * pose.py + r12 * pose.pz)
          rec.z = cz + (r20 * pose.px + r21 * pose.py + r22 * pose.pz)
        end
      end
    end
  end

  local function build_yaw_cframe(x, y, z, yaw, restPose)
    if restPose == nil then
      if fastYawSign ~= nil then
        local c, s = math.cos(yaw), math.sin(yaw)
        return cframeNew(x, y, z, c, 0.0, fastYawSign * s, 0.0, 1.0, 0.0, -fastYawSign * s, 0.0, c)
      end
      local base = useFastHeldCFrame and cframeNew(x, y, z) or cframeNew(vec3New(x, y, z))
      if fromEulerXYZ then
        return base * fromEulerXYZ(0.0, yaw, 0.0)
      end
      return base
    end

    if fastRestSupported and fastYawSign ~= nil and restPose.hasRestMatrix and composeYawRest then
      local tx, ty, tz, m00, m01, m02, m10, m11, m12, m20, m21, m22 = composeYawRest(
        x, y, z, yaw, fastYawSign,
        restPose.a00, restPose.a01, restPose.a02,
        restPose.a10, restPose.a11, restPose.a12,
        restPose.a20, restPose.a21, restPose.a22,
        restPose.px, restPose.py, restPose.pz
      )
      return cframeNew(tx, ty, tz, m00, m01, m02, m10, m11, m12, m20, m21, m22)
    end

    local cf = useFastHeldCFrame and cframeNew(x, y, z) or cframeNew(vec3New(x, y, z))
    if fromEulerXYZ then
      cf = cf * fromEulerXYZ(0.0, yaw, 0.0)
    end
    if restPose.restCf ~= nil then
      cf = cf * restPose.restCf
    end
    if restPose.pivotShiftCf ~= nil then
      cf = cf * restPose.pivotShiftCf
    end
    return cf
  end

  local hoverPose = VisualAssets.loot_drop_hover_pose

  local function pivot_unit(unit, cf)
    unit:PivotTo(cf)
  end

  function visuals.step_loot_drop_hover(now, lx, lz)
    if not cframeNew then
      return
    end
    ensure_world_dummy_tracking()
    local t = now or 0.0
    for dropKey, rec in pairs(trackedDropByKey) do
      reconcile_drop_anchor_if_needed(rec)
      local inView = true
      if lx ~= nil and lz ~= nil then
        local dx, dz = rec.x - lx, rec.z - lz
        inView = (dx * dx + dz * dz) <= VIEW_DIST_SQ
      end
      if inView then
        local y, yaw = hoverPose(rec.y, t, rec.phase)
        local ok = pcall(pivot_unit, rec.unit, build_yaw_cframe(rec.x, y, rec.z, yaw, rec.restPose))
        if not ok then
          disconnect_drop_attr_conn(rec)
          trackedDropByKey[dropKey] = nil
        end
      end
    end
  end

  function visuals.end_frame()
    for uid, slots in pairs(activeBlades) do
      if slots.frame ~= visualFrameId then
        recycle_blade_slot_map(slots)
        activeBlades[uid] = nil
      else
        local maxSlot = slots.maxSlot
        local slotFrames = slots.f
        local newMax = -1
        for s = 0, maxSlot do
          local unit = slots[s]
          if unit ~= nil then
            if slotFrames[s] ~= visualFrameId then
              hide_blade_unit(unit)
              bladePool[#bladePool + 1] = unit
              slots[s] = nil
            else
              newMax = s
            end
          end
        end
        slots.maxSlot = newMax
        if newMax < 0 then
          slots.frame = 0
          slotMapPool[#slotMapPool + 1] = slots
          activeBlades[uid] = nil
        end
      end
    end

    for uid, unit in pairs(activeHeld) do
      if activeHeldFrame[uid] ~= visualFrameId then
        hide_held_unit(unit)
        local kindPool = get_kind_pool(heldPools, activeHeldKind[uid] or "_default")
        kindPool[#kindPool + 1] = unit
        activeHeld[uid] = nil
        activeHeldKind[uid] = nil
        activeHeldFrame[uid] = nil
      end
    end

    for uid, unit in pairs(activeSpeedTrails) do
      if activeSpeedTrailFrame[uid] ~= visualFrameId then
        hide_speed_trail_unit(unit)
        speedTrailPool[#speedTrailPool + 1] = unit
        activeSpeedTrails[uid] = nil
        activeSpeedTrailFrame[uid] = nil
      end
    end

    for uid in pairs(activeRedNameBadges) do
      if activeRedNameFrame[uid] ~= visualFrameId then
        remove_red_name_badge(uid)
      end
    end

    for uid in pairs(activeKillCallouts) do
      if activeKillCalloutFrame[uid] ~= visualFrameId then
        remove_kill_callout(uid)
      end
    end

    for i = debugMarkerUsed + 1, debugMarkerActiveCount do
      local unit = debugMarkerActive[i]
      if unit ~= nil then
        hide_debug_marker_unit(unit)
        debugMarkerPool[#debugMarkerPool + 1] = unit
        debugMarkerActive[i] = nil
      end
    end
    debugMarkerActiveCount = debugMarkerUsed
  end

  local leaderScreenPointBuf = { x = 0.0, y = 0.0, z = 0.0 }
  local leaderScreenInputBuf = { x = 0.0, y = 0.0 }
  local leaderViewParamsBuf = {
    localUserId = nil,
    viewportWidth = DEFAULT_VIEWPORT_W,
    viewportHeight = DEFAULT_VIEWPORT_H,
    screenPoint = nil,
  }

  local function read_camera_viewport_size()
    if not CameraService then
      return nil, nil
    end
    local vs
    if type(CameraService) == "table" and getmetatable(CameraService) == nil then
      vs = CameraService.ViewportSize
    else
      vs = safe_get(CameraService, "ViewportSize")
    end
    local w, h = read_vec2_positive(vs)
    if w and h then
      return w, h
    end
    local cam = safe_get(CameraService, "LiveCamera") or safe_get(CameraService, "MainCamera")
    if cam then
      w, h = read_vec2_positive(safe_get(cam, "ViewportSize"))
      if w and h then
        return w, h
      end
    end
    return nil, nil
  end

  local function read_ui_canvas_size(camW, camH)
    local lp = resolve_local_player()
    local pg = safe_get(lp, "PlayerGui")
    local em = safe_get(pg, "EuiManager")
    local getResFn = em and safe_get(em, "GetDeviceResolution") or nil
    if type(getResFn) == "function" then
      local okRes, res = pcall(call_get_device_resolution, em)
      if okRes then
        local w, h = read_vec2_positive(res)
        if w and h then
          return w, h
        end
      end
    end
    if camW and camH then
      return camW, camH
    end
    return DEFAULT_VIEWPORT_W, DEFAULT_VIEWPORT_H
  end

  local function convert_screen_to_ui(sx, sy, uiW, uiH, vpW, vpH)
    if UserInputService then
      local convertFn = (type(UserInputService) == "table" and getmetatable(UserInputService) == nil)
        and UserInputService.ConvertScreenToUIPosition
        or safe_get(UserInputService, "ConvertScreenToUIPosition")
      if type(convertFn) == "function" then
        local arg
        if vec2New then
          arg = vec2New(sx, sy)
        else
          leaderScreenInputBuf.x = sx
          leaderScreenInputBuf.y = sy
          arg = leaderScreenInputBuf
        end
        local okUi, uiPos = pcall(convertFn, UserInputService, arg)
        if okUi and uiPos ~= nil then
          local ux, uy = read_vec2_finite(uiPos)
          if ux and uy then
            return ux, uy
          end
        end
      end
    end
    -- #52 实机等价兜底：屏幕物理像素（左上原点，+Y 向下）-> EUI 逻辑画布（左下原点，+Y 向上）
    if vpW and vpH and vpW > 0 and vpH > 0 then
      return sx * (uiW / vpW), (vpH - sy) * (uiH / vpH)
    end
    return sx, uiH - sy
  end

  function world.get_leader_view_params(leaderInfo)
    if not leaderInfo then
      return nil
    end
    local camW, camH = read_camera_viewport_size()
    local uiW, uiH = read_ui_canvas_size(camW, camH)
    local screenPoint = nil
    if CameraService and CameraService.WorldToScreenPoint and vec3New then
      local okSp, sp = pcall(
        CameraService.WorldToScreenPoint,
        CameraService,
        vec3New(leaderInfo.x, leaderInfo.y or 2.0, leaderInfo.z)
      )
      if okSp and sp ~= nil then
        local sx, sy, sz = read_vec3_finite(sp)
        if sx and sy then
          local ux, uy = convert_screen_to_ui(sx, sy, uiW, uiH, camW, camH)
          leaderScreenPointBuf.x = ux
          leaderScreenPointBuf.y = uy
          leaderScreenPointBuf.z = sz
          screenPoint = leaderScreenPointBuf
        end
      end
    end
    leaderViewParamsBuf.localUserId = world.get_local_user_id()
    leaderViewParamsBuf.viewportWidth = uiW
    leaderViewParamsBuf.viewportHeight = uiH
    leaderViewParamsBuf.screenPoint = screenPoint
    return leaderViewParamsBuf
  end

  local function apply_cached_speed(cache, unit, speed)
    if not cache.probed then
      cache.probed = true
      if pcall(write_speed_prop, unit, speed) then
        cache.prop = "Speed"
      elseif pcall(write_playback_speed_prop, unit, speed) then
        cache.prop = "PlaybackSpeed"
      else
        cache.prop = false
      end
      return
    end
    if cache.prop == "Speed" then
      pcall(write_speed_prop, unit, speed)
    elseif cache.prop == "PlaybackSpeed" then
      pcall(write_playback_speed_prop, unit, speed)
    end
  end

  local function apply_sound_speed(unit, speed)
    if not unit or type(speed) ~= "number" then
      return
    end
    if type(unit) == "table" then
      if getmetatable(unit) == nil then
        unit.Speed = speed
      else
        apply_cached_speed(metatableSpeedCache, unit, speed)
      end
      return
    end
    apply_cached_speed(userdataSpeedCache, unit, speed)
  end

  function world.get_player_position(userId)
    if not userId then
      return nil
    end
    local char = nil
    if Players and Players.GetPlayerByUserId then
      local okP, player = pcall(Players.GetPlayerByUserId, Players, userId)
      char = okP and player and safe_get(player, "Character") or nil
    end
    if not char then
      char = dummyById[userId]
    end
    if not char then
      return nil
    end
    local getPosFn = safe_get(char, "GetPosition")
    if type(getPosFn) ~= "function" then
      return nil
    end
    local okPos, pos = pcall(getPosFn, char)
    if okPos and pos then
      return pos.x, pos.y, pos.z
    end
    return nil
  end

  function fx.play_effect(unit, effectId, x, y, z, duration)
    if not vec3New then
      return nil
    end
    if unit ~= nil then
      local pos = vec3New(x, y, z)
      if unit.PivotTo and cframeNew then
        pcall(unit.PivotTo, unit, cframeNew(pos))
      else
        pcall(write_pos_prop, unit, pos)
      end
      pcall(write_effect_props, unit, duration)
      if unit.Restart then
        pcall(unit.Restart, unit)
      end
      return unit
    end
    if not World or not World.CreateUnit then
      return nil
    end
    local ok, created = pcall(World.CreateUnit, World, "EffectUnit", {
      EffectId = effectId,
      Position = vec3New(x, y, z),
      Duration = duration,
      ForceLoop = false,
      Visible = true,
      IsMute = true,
    })
    return ok and created or nil
  end

  function fx.play_sound_3d(unit, audioId, x, y, z, volume, speed)
    if not vec3New then
      return nil
    end
    if unit ~= nil then
      if unit.Stop then
        pcall(unit.Stop, unit)
      end
      if unit.SetPosition then
        pcall(unit.SetPosition, unit, vec3New(x, y, z))
      end
      if unit.SetVolume then
        pcall(unit.SetVolume, unit, volume)
      else
        pcall(write_vol_prop, unit, volume)
      end
      if type(speed) == "number" then
        apply_sound_speed(unit, speed)
      end
      if unit.Play then
        pcall(unit.Play, unit)
      end
      return unit
    end
    if not World or not World.CreateUnit then
      return nil
    end
    local ok, created = pcall(World.CreateUnit, World, "SoundUnit", {
      SoundId = audioId,
      SoundType = "3D",
      Volume = volume,
      Looped = false,
      Duration = -1.0,
      FadeDistance = fxFadeDist,
      Playing = false,
    })
    if not ok or not created then
      return nil
    end
    if created.SetPosition then
      pcall(created.SetPosition, created, vec3New(x, y, z))
    end
    if type(speed) == "number" then
      apply_sound_speed(created, speed)
    end
    if created.Play then
      pcall(created.Play, created)
    end
    return created
  end

  function fx.spawn_sound_2d(audioId, volume, speed)
    if not World or not World.CreateUnit or not audioId or audioId == "" then
      return nil
    end
    local ok, unit = pcall(World.CreateUnit, World, "SoundUnit", {
      SoundId = audioId,
      SoundType = "2D",
      Volume = volume,
      Looped = false,
      Duration = -1.0,
      Playing = false,
    })
    if not ok or not unit then
      return nil
    end
    if type(speed) == "number" then
      apply_sound_speed(unit, speed)
    end
    if unit.Play then
      pcall(unit.Play, unit)
    end
    return unit
  end

  function fx.stop_sound(unit)
    if unit and unit.Stop then
      pcall(unit.Stop, unit)
    end
  end

  function fx.play_local_sound(audioId, volume, speed)
    if not SoundService or not SoundService.PlayLocalSound or not audioId or audioId == "" then
      return false
    end
    local vol = volume ~= nil and volume or 100
    local spd = type(speed) == "number" and speed or 1.0
    if spd <= 0.0 then
      spd = 0.05
    elseif spd > 1.0 then
      spd = 1.0
    end
    local ok = pcall(SoundService.PlayLocalSound, SoundService, audioId, vol, spd)
    return ok == true
  end

  function fx.shake_camera(shakeType, maxAmplitude, shakeTime, shakeCurve)
    if not CameraService or not CameraService.ShakeCamera then
      return false
    end
    local lp = resolve_local_player()
    if not lp then
      return false
    end
    local shakeEnumTbl = safe_get(enumsLib, "CameraShakeType")
    local curveEnumTbl = safe_get(enumsLib, "ShakeCurveType")
    local resolvedShakeType = resolve_enum_member(shakeEnumTbl, shakeType, "UP_AND_DOWN", "ROTATE")
    if resolvedShakeType == nil then
      resolvedShakeType = (type(shakeType) == "string" and shakeType) or "UP_AND_DOWN"
    end
    local resolvedCurve = resolve_enum_member(curveEnumTbl, shakeCurve, "NOISE", "SINE")
    if resolvedCurve == nil then
      resolvedCurve = (type(shakeCurve) == "string" and shakeCurve) or "NOISE"
    end
    local ok = pcall(
      CameraService.ShakeCamera,
      CameraService,
      lp,
      resolvedShakeType,
      maxAmplitude,
      shakeTime,
      resolvedCurve
    )
    return ok == true
  end

  function fx.is_unit_alive(unit)
    if not unit then
      return false
    end
    local ok, parent = pcall(read_parent, unit)
    return ok and parent ~= nil
  end

  function fx.destroy_unit(unit)
    if unit and unit.Destroy then
      pcall(unit.Destroy, unit)
    end
  end

  return adapter
end

return SeWorldAdapter
