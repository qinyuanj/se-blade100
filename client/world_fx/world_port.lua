local Config = require("common.kernel.api").Config
local VisualAssets = require("client.ui_kit.api").VisualAssets
local UiProjection = require("client.ui_kit.api").UiProjection
local Common = require("client.world_fx.adapter_common")

local GM_DUMMY_CONTAINER_NAME = Common.GM_DUMMY_CONTAINER_NAME
local GM_DUMMY_PREFIX = Common.GM_DUMMY_PREFIX
local BOT_CONTAINER_NAME = Common.BOT_CONTAINER_NAME
local BOT_USER_PREFIX = Common.BOT_USER_PREFIX
local ATTR_DUMMY_ID = Common.ATTR_DUMMY_ID
local ATTR_UNIT_ID = Common.ATTR_UNIT_ID
local ATTR_IS_DUMMY = Common.ATTR_IS_DUMMY
local ATTR_IS_BOT = Common.ATTR_IS_BOT
local ATTR_IS_LEADER = Common.ATTR_IS_LEADER
local ATTR_DROP_REWARD_ID = Common.ATTR_DROP_REWARD_ID
local ATTR_DROP_ID = Common.ATTR_DROP_ID
local ATTR_DROP_ANCHOR = Config.ATTRS.DROP_ANCHOR
local ATTR_STATE = Config.ATTRS.STATE
local STATE_DEAD = Config.PLAYER_STATE.DEAD
local ATTR_KEYS = Common.ATTR_KEYS
local ATTR_HEALTH = Config.ATTRS.HEALTH
local ATTR_MAX_HEALTH = Config.ATTRS.MAX_HEALTH
local ATTR_HEALTH_VER = Config.ATTRS.HEALTH_VER
local VIEW_DIST_SQ = Common.VIEW_DIST_SQ
local EMPTY_ATTRS = Common.EMPTY_ATTRS

local DROP_POSE_STATE = {
  PENDING = "pending",
  AWAITING_SIGNAL = "awaiting_signal",
  RESOLVED = "resolved",
}
local MAX_DROP_REWARD_PROBES = 2

local read_character_prop = Common.read_character_prop
local read_get_position_prop = Common.read_get_position_prop
local safe_get = Common.safe_get
local safe_set = Common.safe_set
local safe_get_attr = Common.safe_get_attr
local call_get_device_resolution = Common.call_get_device_resolution
local read_vec2_positive = Common.read_vec2_positive
local read_vec2_finite = Common.read_vec2_finite
local read_xyz_props = Common.read_xyz_props
local is_object_like = Common.is_object_like

local WorldPort = {}

local function connect_signal_safe(sig, fn)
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
  if not okConn then
    return nil
  end
  return conn
end

local function is_health_attr_key(key)
  return key == ATTR_HEALTH or key == ATTR_MAX_HEALTH or key == ATTR_HEALTH_VER
end

local function read_unit_attr_value(unit, key, getAttrFn)
  if getAttrFn then
    if type(unit) == "table" then
      local ok, val = pcall(getAttrFn, unit, key)
      if ok then
        return val
      end
    else
      local ok, val = pcall(getAttrFn, unit, key)
      if ok then
        return val
      end
    end
  end
  return safe_get_attr(unit, key)
end

local function commit_staged_health(attrs, healthState)
  local verNum = tonumber(healthState.pendingVer)
  if verNum == nil or verNum <= healthState.committedVer then
    return false
  end
  if not healthState.hpSet or not healthState.maxSet then
    return false
  end
  attrs[ATTR_HEALTH] = healthState.hp
  attrs[ATTR_MAX_HEALTH] = healthState.maxHp
  attrs[ATTR_HEALTH_VER] = verNum
  healthState.committedVer = verNum
  healthState.hpSet = false
  healthState.maxSet = false
  return true
end

local function stage_health_attr(unit, key, value, attrs, healthState, getAttrFn)
  local resolved = value
  if resolved == nil then
    resolved = read_unit_attr_value(unit, key, getAttrFn)
  end
  if key == ATTR_HEALTH then
    healthState.hp = resolved
    healthState.hpSet = true
  elseif key == ATTR_MAX_HEALTH then
    healthState.maxHp = resolved
    healthState.maxSet = true
  else
    local verNum = tonumber(resolved)
    if verNum ~= nil and verNum > healthState.committedVer then
      healthState.pendingVer = verNum
    end
  end
  commit_staged_health(attrs, healthState)
end

local function sync_health_from_readback(unit, attrs, healthState, getAttrFn)
  local ver = read_unit_attr_value(unit, ATTR_HEALTH_VER, getAttrFn)
  local verNum = tonumber(ver)
  if verNum ~= nil and verNum > healthState.committedVer then
    healthState.pendingVer = verNum
    healthState.hp = read_unit_attr_value(unit, ATTR_HEALTH, getAttrFn)
    healthState.maxHp = read_unit_attr_value(unit, ATTR_MAX_HEALTH, getAttrFn)
    healthState.hpSet = true
    healthState.maxSet = true
    commit_staged_health(attrs, healthState)
  end
end

local function read_attrs_fast(unit, attrs, getAttrFn, healthState)
  for i = 1, #ATTR_KEYS do
    local key = ATTR_KEYS[i]
    if not is_health_attr_key(key) then
      if getAttrFn then
        attrs[key] = read_unit_attr_value(unit, key, getAttrFn)
      else
        attrs[key] = safe_get_attr(unit, key)
      end
    end
  end
  if healthState then
    sync_health_from_readback(unit, attrs, healthState, getAttrFn)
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

-- 掉落身份以 B_DropId 属性为准：服务端池化复用渲染单位时不再改名（引擎把改名当作销毁+重建），
-- 名字只保留首次创建时的旧身份，属性才是当前掉落编号。
local function drop_key_of(unit)
  if not unit then
    return nil
  end
  local attrId = safe_get_attr(unit, ATTR_DROP_ID)
  if attrId ~= nil and attrId ~= "" then
    return tostring(attrId)
  end
  return extract_drop_key_from_name(unit)
end

local function drop_signal(unit, getter, key)
  if type(getter) == "function" then
    local ok, signal = pcall(getter, unit, key)
    if ok then
      return signal
    end
  end
end

local function refresh_drop_anchor(rec)
  local anchor = safe_get_attr(rec.unit, ATTR_DROP_ANCHOR)
  if anchor then
    rec.x, rec.y, rec.z = anchor.x, anchor.y, anchor.z
    rec.hasAnchor = true
  end
end

function WorldPort.create(ctx)
  local World = ctx.World
  local Players = ctx.Players
  local CameraService = ctx.CameraService
  local UserInputService = ctx.UserInputService
  local vec2New = ctx.vec2New
  local vec3New = ctx.vec3New
  local isStudioFlag = ctx.isStudioFlag
  local resolve_local_player = ctx.resolve_local_player
  local enumsLib = ctx.enumsLib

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
  local trackedDropKeyByUnit = setmetatable({}, { __mode = "k" })
  local attrCache = setmetatable({}, { __mode = "k" })
  local trackedPlayerChar = setmetatable({}, { __mode = "k" })
  local departedUnits = setmetatable({}, { __mode = "k" })
  local unitKeyByObj = setmetatable({}, { __mode = "k" })
  local nextUnitKeySeq = 0
  local renderInputsBuf = {}
  local lastRenderInputCount = 0
  local snapByUnit = setmetatable({}, { __mode = "k" })

  local function hide_native_overhead(unit)
    if unit == nil then
      return
    end
    local ctrl = safe_get(unit, "Controller")
    if ctrl == nil then
      return
    end
    local displayEnum = safe_get(enumsLib, "DisplayDistanceType")
    local hpBarEnum = safe_get(enumsLib, "HpBarShowMode")
    local displayNone = safe_get(displayEnum, "None")
    if displayNone == nil then
      displayNone = 0
    end
    local hpBarNone = safe_get(hpBarEnum, "None")
    if hpBarNone == nil then
      hpBarNone = 0
    end
    safe_set(ctrl, "DisplayDistanceType", displayNone)
    safe_set(ctrl, "HPBarShowMode", hpBarNone)
  end

  local function get_unit_dock_key(unit)
    local key = unitKeyByObj[unit]
    if key == nil then
      nextUnitKeySeq = nextUnitKeySeq + 1
      key = "u:" .. tostring(nextUnitKeySeq)
      unitKeyByObj[unit] = key
    end
    return key
  end

  local function evict_event_gate_entity(uid)
    if uid == nil or ctx.hostDisposed or not (ctx.eventGate and ctx.eventGate.evict) then
      return
    end
    local now = nil
    if World and World.GetServerTime then
      local okT, t = pcall(World.GetServerTime, World)
      if okT and type(t) == "number" then
        now = t
      end
    end
    ctx.eventGate.evict(uid, now)
  end

  local function is_departed_unit(unit)
    return unit ~= nil and departedUnits[unit] == true
  end

  local function cleanup_unit_attr_cache(unit)
    if not unit then
      return
    end
    local unitKey = unitKeyByObj[unit]
    if unitKey ~= nil and not ctx.hostDisposed then
      ctx.drop_dock("unit_attr", unitKey)
      ctx.drop_dock("unit_id", unitKey)
    end
    attrCache[unit] = nil
  end

  local function make_readonly_attrs_view(backing)
    return setmetatable({}, {
      __index = backing,
      __newindex = function()
        error("world player attrs view is read-only", 2)
      end,
      __pairs = function()
        return function(_, key)
          return next(backing, key)
        end
      end,
      __metatable = false,
    })
  end

  local function get_or_init_unit_attrs(unit)
    local entry = attrCache[unit]
    if entry ~= nil then
      if entry.eventDriven then
        return entry.attrs, entry.view
      end
      read_attrs_fast(unit, entry.attrs, entry.getAttrFn, entry.healthState)
      return entry.attrs, entry.view
    end

    local attrs = {}
    local getAttrFn = safe_get(unit, "GetAttribute")
    local healthState = { committedVer = -1, hpSet = false, maxSet = false }
    local eventDriven = false
    local getSigFn = safe_get(unit, "GetAttributeChangedSignal")
    if type(getSigFn) == "function" and ctx.is_dock_alive("unit_attr") then
      local unitKey = get_unit_dock_key(unit)
      local allConnected = true
      ctx.mount_dock("unit_attr", unitKey, "UnitAttrs:" .. unitKey, function(epoch)
        local handles = {}
        epoch.own_handle_list(handles)
        for i = 1, #ATTR_KEYS do
          local key = ATTR_KEYS[i]
          local okSig, sig = pcall(getSigFn, unit, key)
          if okSig and sig then
            local conn = connect_signal_safe(sig, function(newVal)
                if is_health_attr_key(key) then
                  stage_health_attr(unit, key, newVal, attrs, healthState, getAttrFn)
                elseif newVal ~= nil then
                  attrs[key] = newVal
                elseif getAttrFn then
                  local okVal, val = pcall(getAttrFn, unit, key)
                  if okVal then
                    attrs[key] = val
                  end
                end
            end)
            if conn ~= nil then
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
      end)
      if allConnected then
        eventDriven = true
      else
        ctx.drop_dock("unit_attr", unitKey)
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
              if not is_health_attr_key(key) then
                attrs[key] = val
              end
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
      read_attrs_fast(unit, attrs, getAttrFn, healthState)
    end
    if healthState.committedVer < 0 then
      local initVer = tonumber(read_unit_attr_value(unit, ATTR_HEALTH_VER, getAttrFn))
      if initVer ~= nil then
        healthState.pendingVer = initVer
        healthState.hp = read_unit_attr_value(unit, ATTR_HEALTH, getAttrFn)
        healthState.maxHp = read_unit_attr_value(unit, ATTR_MAX_HEALTH, getAttrFn)
        healthState.hpSet = true
        healthState.maxSet = true
        commit_staged_health(attrs, healthState)
      else
        attrs[ATTR_HEALTH] = nil
        attrs[ATTR_MAX_HEALTH] = nil
      end
    end

    local view = make_readonly_attrs_view(attrs)
    attrCache[unit] = {
      attrs = attrs,
      view = view,
      eventDriven = eventDriven,
      getAttrFn = getAttrFn,
      healthState = healthState,
    }
    return attrs, view
  end

  local function track_player_character(player, char)
    if player == nil then
      return
    end
    local prevChar = trackedPlayerChar[player]
    if prevChar ~= char then
      if prevChar ~= nil then
        cleanup_unit_attr_cache(prevChar)
        if ctx.notify_target_invalidated then
          ctx.notify_target_invalidated(safe_get(player, "UserId"), prevChar)
        end
      end
      trackedPlayerChar[player] = char
    end
    hide_native_overhead(char)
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
      local prevOwner = dummyById[newId]
      trackedDummyId[unit] = newId
      dummyById[newId] = unit
      if ctx.notify_target_invalidated then
        if oldId ~= nil then
          ctx.notify_target_invalidated(oldId, unit)
        end
        if prevOwner ~= nil and prevOwner ~= unit then
          ctx.notify_target_invalidated(newId, prevOwner)
        end
      end
    else
      trackedDummyId[unit] = nil
    end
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
    hide_native_overhead(unit)
    local idx = #trackedDummyList + 1
    trackedDummyList[idx] = unit
    trackedDummyIndex[unit] = idx
    if unit.Parent ~= nil then
      trackedDummyHadParent[unit] = true
    end
    if initialDummyId ~= nil then
      set_dummy_id_mapping(unit, initialDummyId)
    end
    local getSigFn = safe_get(unit, "GetAttributeChangedSignal")
    if type(getSigFn) == "function" and ctx.is_dock_alive("unit_id") then
      local unitKey = get_unit_dock_key(unit)
      local connectedAny = false
      ctx.mount_dock("unit_id", unitKey, "DummyId:" .. unitKey, function(epoch)
        local handles = {}
        epoch.own_handle_list(handles)
        local idAttrKeys = { ATTR_UNIT_ID, ATTR_DUMMY_ID }
        for kIdx = 1, #idAttrKeys do
          local attrKey = idAttrKeys[kIdx]
          local okSig, sig = pcall(getSigFn, unit, attrKey)
          if okSig and sig then
            local conn = connect_signal_safe(sig, function(newVal)
              if newVal ~= nil and newVal ~= "" then
                set_dummy_id_mapping(unit, newVal)
              else
                set_dummy_id_mapping(unit, read_virtual_unit_id(unit))
              end
            end)
            if conn ~= nil then
              handles[#handles + 1] = conn
              connectedAny = true
            end
          end
        end
      end)
      if not connectedAny then
        ctx.drop_dock("unit_id", unitKey)
      end
    end
  end

  local function remove_candidate_unit(unit)
    if not unit then
      return
    end
    local oldId = trackedDummyId[unit]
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
    departedUnits[unit] = true
    if oldId ~= nil and dummyById[oldId] == nil then
      evict_event_gate_entity(oldId)
    end
    if ctx.notify_target_invalidated then
      ctx.notify_target_invalidated(oldId, unit)
    end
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
    if ctx.is_dock_alive("container") then
      ctx.drop_dock("container", "bot")
    end
    cachedBotContainer = container
    hasBotContainerChildAdded = false
    hasBotContainerChildRemoved = false
    if prevContainer ~= nil then
      remove_units_in_container(prevContainer)
    end
    if not container or not ctx.is_dock_alive("container") then
      return
    end

    ctx.mount_dock("container", "bot", "BotContainerWatcher", function(epoch)
      local cAdded = safe_get(container, "ChildAdded")
      if epoch.connect_signal(cAdded, function(child)
        add_candidate_unit(child, true)
      end) ~= nil then
        hasBotContainerChildAdded = true
      end

      local cRemoved = safe_get(container, "ChildRemoved")
      if epoch.connect_signal(cRemoved, function(child)
        remove_candidate_unit(child)
      end) ~= nil then
        hasBotContainerChildRemoved = true
      end
    end)

    scan_container_children(container, true)
  end

  local function bind_dummy_container(container)
    if cachedDummyContainer == container then
      return
    end
    local prevContainer = cachedDummyContainer
    if ctx.is_dock_alive("container") then
      ctx.drop_dock("container", "dummy")
    end
    cachedDummyContainer = container
    hasContainerChildAdded = false
    hasContainerChildRemoved = false
    if prevContainer ~= nil then
      remove_units_in_container(prevContainer)
    end
    if not container or not ctx.is_dock_alive("container") then
      return
    end

    ctx.mount_dock("container", "dummy", "DummyContainerWatcher", function(epoch)
      local cAdded = safe_get(container, "ChildAdded")
      if epoch.connect_signal(cAdded, function(child)
        add_candidate_unit(child, false)
      end) ~= nil then
        hasContainerChildAdded = true
      end

      local cRemoved = safe_get(container, "ChildRemoved")
      if epoch.connect_signal(cRemoved, function(child)
        remove_candidate_unit(child)
      end) ~= nil then
        hasContainerChildRemoved = true
      end
    end)

    scan_container_children(container, false)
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

  -- 世界掉落由服务端创建在贴地落点；客户端以名字为键记录服务端落点，
  -- 之后只在本地做悬浮起伏与自转（SE 客户端每次取到的单位代理不稳定，不能以单位对象为键）
  local function track_drop_unit(unit, keyOverride)
    local dropKey = keyOverride or extract_drop_key_from_name(unit)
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
        poseState = DROP_POSE_STATE.PENDING,
        poseProbeCount = 0,
        restPose = nil,
        hidden = safe_get(unit, "ModelVisible") == false,
        pollIdentity = true,
        dropIdDirty = false,
      }
      local propertySignal = safe_get(unit, "GetPropertyChangedSignal")
      local attrSignalFn = safe_get(unit, "GetAttributeChangedSignal")
      if propertySignal or attrSignalFn then
        ctx.mount_dock("drop_attr", "identity:" .. dropKey, "DropIdentity:" .. dropKey, function(epoch)
          local function changed() rec.identityDirty = true end
          local nameConn = epoch.connect_signal(drop_signal(unit, propertySignal, "Name"), changed)
          local visibleConn = epoch.connect_signal(drop_signal(unit, propertySignal, "ModelVisible"), changed)
          local idConn = epoch.connect_signal(drop_signal(unit, attrSignalFn, ATTR_DROP_ID), function()
            rec.dropIdDirty = true
            changed()
          end)
          rec.pollIdentity = nameConn == nil or visibleConn == nil or idConn == nil
          epoch.connect_signal(drop_signal(unit, attrSignalFn, ATTR_DROP_ANCHOR), function()
            refresh_drop_anchor(rec)
          end)
        end)
      end
      if (rewardId == nil or rewardId == "") and type(attrSignalFn) == "function" then
        local sig = drop_signal(unit, attrSignalFn, ATTR_DROP_REWARD_ID)
        if sig then
          rec.poseState = DROP_POSE_STATE.AWAITING_SIGNAL
          local connected = false
          local mounted = ctx.mount_dock("drop_attr", dropKey, "DropAttr:" .. dropKey, function(epoch)
            if epoch.connect_signal(sig, function(newVal)
              local resolved = newVal
              if resolved == nil or resolved == "" then
                resolved = safe_get_attr(unit, ATTR_DROP_REWARD_ID)
              end
              if resolved ~= nil and resolved ~= "" then
                rec.rewardId = resolved
                rec.poseState = DROP_POSE_STATE.PENDING
                ctx.drop_dock("drop_attr", dropKey)
              end
            end) ~= nil then
              connected = true
            end
          end)
          if not mounted or not connected then
            rec.poseState = DROP_POSE_STATE.PENDING
          end
        end
      end
      trackedDropByKey[dropKey] = rec
      trackedDropKeyByUnit[unit] = dropKey
    end
    return true
  end

  local function resolve_drop_reward(dropKey, rec)
    if rec.poseState ~= DROP_POSE_STATE.PENDING then
      return nil
    end
    local rewardId = rec.rewardId
    if rewardId == nil or rewardId == "" then
      if not rec.unit or not rec.unit.GetAttribute then
        rec.poseState = DROP_POSE_STATE.RESOLVED
        return nil
      end
      rec.poseProbeCount = (rec.poseProbeCount or 0) + 1
      rewardId = safe_get_attr(rec.unit, ATTR_DROP_REWARD_ID)
      rec.rewardId = rewardId
      if rewardId == nil or rewardId == "" then
        if rec.poseProbeCount >= MAX_DROP_REWARD_PROBES then
          rec.poseState = DROP_POSE_STATE.RESOLVED
        end
        return nil
      end
    end
    rec.poseState = DROP_POSE_STATE.RESOLVED
    refresh_drop_anchor(rec)
    if dropKey ~= nil then
      ctx.drop_dock("drop_attr", dropKey)
    end
    return rewardId
  end

  local function untrack_drop_unit(unit)
    local dropKey = trackedDropKeyByUnit[unit] or extract_drop_key_from_name(unit)
    if dropKey == nil then
      return false
    end
    ctx.drop_dock("drop_attr", dropKey)
    ctx.drop_dock("drop_attr", "identity:" .. dropKey)
    trackedDropByKey[dropKey] = nil
    trackedDropKeyByUnit[unit] = nil
    return true
  end

  local function track_world_visual_unit(unit)
    return track_ice_unit(unit) or track_drop_unit(unit)
  end

  local function untrack_world_visual_unit(unit)
    return untrack_ice_unit(unit) or untrack_drop_unit(unit)
  end

  local function ensure_world_dummy_tracking()
    if not World or worldScanInitialized or ctx.hostDisposed then
      return
    end
    worldScanInitialized = true

    if ctx.is_dock_alive("world") then
      ctx.mount_dock("world", "world_children", "WorldChildrenWatcher", function(epoch)
        local childAddedSig = safe_get(World, "ChildAdded")
        if epoch.connect_signal(childAddedSig, function(child)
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
        if epoch.connect_signal(childRemovedSig, function(child)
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
      end)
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
  if playerRemovingSig and ctx.is_dock_alive("world") then
    ctx.mount_dock("world", "player_removing", "PlayerRemovingWatcher", function(epoch)
      epoch.connect_signal(playerRemovingSig, function(player)
        local uid = safe_get(player, "UserId")
        local char = (player and player.Character) or (player and trackedPlayerChar[player])
        if player then
          trackedPlayerChar[player] = nil
        end
        if char then
          cleanup_unit_attr_cache(char)
        end
        if char ~= nil then
          departedUnits[char] = true
        end
        evict_event_gate_entity(uid)
        if ctx.notify_target_invalidated then
          ctx.notify_target_invalidated(uid, char)
        end
      end)
    end)
  end

  local function find_virtual_unit(userId)
    local char = dummyById[userId]
    if char then
      return char
    end
    ensure_world_dummy_tracking()
    for i = 1, #trackedDummyList do
      local unit = trackedDummyList[i]
      if get_dummy_id_cached(unit) == userId and not is_departed_unit(unit) then
        return unit
      end
    end
    return nil
  end

  local function get_target_unit(userId)
    if not userId then
      return nil
    end
    local player = nil
    if Players and Players.GetPlayerByUserId then
      local okP, found = pcall(Players.GetPlayerByUserId, Players, userId)
      player = okP and found or nil
    end
    if player == nil and Players and Players.GetPlayers then
      local okPs, players = pcall(Players.GetPlayers, Players)
      if okPs and is_object_like(players) then
        local key = tostring(userId)
        for i = 1, #players do
          local p = players[i]
          if p and tostring(safe_get(p, "UserId")) == key then
            player = p
            break
          end
        end
      end
    end
    local char = player and safe_get(player, "Character") or nil
    if char ~= nil then
      if is_departed_unit(char) then
        return nil
      end
      hide_native_overhead(char)
      return char
    end
    local virtualUnit = find_virtual_unit(userId)
    hide_native_overhead(virtualUnit)
    return virtualUnit
  end

  local function is_target_dead(userId, targetUnit)
    local unit = targetUnit
    if unit == nil and userId ~= nil then
      unit = get_target_unit(userId)
    end
    if unit == nil then
      return false
    end
    local state
    if attrCache[unit] ~= nil then
      state = get_or_init_unit_attrs(unit)[ATTR_STATE]
    else
      state = safe_get_attr(unit, ATTR_STATE)
    end
    return state == STATE_DEAD
  end

  local function get_target_attrs(userId, targetUnit)
    local unit = targetUnit
    if unit == nil and userId ~= nil then
      unit = get_target_unit(userId)
    end
    if unit == nil then
      return nil
    end
    local attrs = get_or_init_unit_attrs(unit)
    return attrs
  end

  local function get_target_attrs_view(userId, targetUnit)
    local unit = targetUnit
    if unit == nil and userId ~= nil then
      unit = get_target_unit(userId)
    end
    if unit == nil then
      return nil
    end
    local _, view = get_or_init_unit_attrs(unit)
    return view
  end

  local function get_ice_unit(iceKey)
    ensure_world_dummy_tracking()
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
    return unit
  end

  local function get_tracked_drops()
    ensure_world_dummy_tracking()
    local reactivated = nil
    for key, rec in pairs(trackedDropByKey) do
      if rec.pollIdentity or rec.identityDirty then
        local unit = rec.unit
        rec.identityDirty = nil
        local wasHidden = rec.hidden
        rec.hidden = safe_get(unit, "ModelVisible") == false
        local nextKey = extract_drop_key_from_name(unit)
        if rec.dropIdDirty or (wasHidden and not rec.hidden) then
          -- 池化复用：服务端不改名，当前编号取 B_DropId 属性
          rec.dropIdDirty = false
          local attrKey = drop_key_of(unit)
          if attrKey ~= nil then
            nextKey = attrKey
          end
        end
        if not rec.hidden and nextKey ~= key then
          ctx.drop_dock("drop_attr", key)
          ctx.drop_dock("drop_attr", "identity:" .. key)
          trackedDropByKey[key] = nil
          trackedDropKeyByUnit[unit] = nil
          if nextKey ~= nil then
            reactivated = reactivated or {}
            reactivated[#reactivated + 1] = { unit = unit, key = nextKey }
          end
        end
      end
    end
    if reactivated then
      for _, entry in ipairs(reactivated) do
        track_drop_unit(entry.unit, entry.key)
      end
    end
    return trackedDropByKey
  end

  local function drop_tracked_drop(dropKey)
    if dropKey == nil then
      return
    end
    local rec = trackedDropByKey[dropKey]
    if rec ~= nil then
      ctx.drop_dock("drop_attr", dropKey)
      ctx.drop_dock("drop_attr", "identity:" .. dropKey)
      trackedDropByKey[dropKey] = nil
      if rec.unit ~= nil then
        trackedDropKeyByUnit[rec.unit] = nil
      end
    end
  end

  local world = {}

  function world.get_local_user_id()
    local lp = resolve_local_player()
    local uid = safe_get(lp, "UserId")
    if uid ~= nil then
      ctx.set_cached_local_user_id(uid)
      return uid
    end
    return ctx.get_cached_local_user_id()
  end

  function world.get_server_time()
    if World and World.GetServerTime then
      return World:GetServerTime()
    end
    return 0.0
  end

  function world.get_local_char_attrs()
    if ctx.hostDisposed then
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
    if is_departed_unit(char) then
      return EMPTY_ATTRS
    end
    local attrs = get_or_init_unit_attrs(char)
    return attrs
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
        if is_departed_unit(char) then
          char = nil
        end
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

  local leaderScreenPointBuf = { x = 0.0, y = 0.0, z = 0.0 }
  local leaderScreenInputBuf = { x = 0.0, y = 0.0 }
  local leaderViewParamsBuf = {}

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

  local function read_ui_canvas_size()
    local lp = resolve_local_player()
    local pg = safe_get(lp, "PlayerGui")
    local em = safe_get(pg, "EuiManager")
    local getResFn = em and safe_get(em, "GetDeviceResolution") or nil
    if type(getResFn) == "function" then
      local okRes, res = pcall(call_get_device_resolution, em)
      if okRes then
        local w, h = read_vec2_positive(res)
        return w, h, true
      end
      return nil, nil, true
    end
  end

  local function convert_screen_to_ui_engine(sx, sy)
    if not UserInputService then
      return nil
    end
    local convertFn = (type(UserInputService) == "table" and getmetatable(UserInputService) == nil)
      and UserInputService.ConvertScreenToUIPosition
      or safe_get(UserInputService, "ConvertScreenToUIPosition")
    if type(convertFn) ~= "function" then
      return nil
    end
    local arg
    if vec2New then
      arg = vec2New(sx, sy)
    else
      leaderScreenInputBuf.x = sx
      leaderScreenInputBuf.y = sy
      arg = leaderScreenInputBuf
    end
    return read_vec2_finite(convertFn(UserInputService, arg))
  end

  local function invoke_world_to_screen(projectFn, x, y, z)
    return projectFn(CameraService, vec3New(x, y, z))
  end

  local function resolve_world_to_screen_fn()
    local projectFn = safe_get(CameraService, "WorldToScreenPoint")
    if type(projectFn) == "function" and vec3New then
      return projectFn
    end
    return nil
  end

  local function world_to_screen_point(x, y, z, projectFn)
    if not projectFn then
      return nil
    end
    local okSp, sp, inScreen = pcall(invoke_world_to_screen, projectFn, x, y, z)
    if okSp and sp ~= nil then
      local okVec, sx, sy, sz = pcall(read_xyz_props, sp)
      if okVec then
        return sx, sy, sz, inScreen
      end
    end
    return nil
  end

  local function read_camera_clipping_range()
    local cam = safe_get(CameraService, "LiveCamera") or safe_get(CameraService, "MainCamera")
    return read_vec2_finite(safe_get(cam, "ClippingRange"))
  end

  -- #184 共享世界坐标→UI 画布投影：同帧分辨率快照与换算兜底由 UiProjection 统一承载。
  local uiProjector = UiProjection.new({
    read_viewport_size = read_camera_viewport_size,
    read_ui_canvas_size = read_ui_canvas_size,
    read_clipping_range = read_camera_clipping_range,
    world_to_screen = world_to_screen_point,
    convert_screen_to_ui = convert_screen_to_ui_engine,
  })

  function world.begin_ui_projection_frame(deferSample)
    -- nil 尺寸加 true 表示已采样但不能重排，而非要求引导层重新查询。
    local layoutW, layoutH = uiProjector:begin_frame(deferSample)
    return layoutW, layoutH, not deferSample
  end

  function world.end_ui_projection_frame()
    uiProjector:end_frame()
  end

  function world.project_world_to_ui(x, y, z)
    local projectFn = resolve_world_to_screen_fn()
    if not projectFn then
      return nil, nil, nil, false, false
    end
    local ux, uy, depth, visible = uiProjector:project(x, y, z, projectFn)
    return ux, uy, depth, visible, true
  end

  function world.get_leader_view_params(leaderInfo)
    if not leaderInfo then
      return nil
    end
    local projectFn = resolve_world_to_screen_fn()
    local ux, uy, depth = uiProjector:project(leaderInfo.x, leaderInfo.y or 2.0, leaderInfo.z, projectFn)
    local uiW, uiH = uiProjector:ui_canvas_size()
    local screenPoint = nil
    if ux ~= nil and uy ~= nil then
      leaderScreenPointBuf.x = ux
      leaderScreenPointBuf.y = uy
      leaderScreenPointBuf.z = depth or 1.0
      screenPoint = leaderScreenPointBuf
    end
    leaderViewParamsBuf.localUserId = world.get_local_user_id()
    leaderViewParamsBuf.viewportWidth = uiW
    leaderViewParamsBuf.viewportHeight = uiH
    leaderViewParamsBuf.screenPoint = screenPoint
    return leaderViewParamsBuf
  end

  function world.get_player_position(userId)
    local char = get_target_unit(userId)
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

  function world.get_player_attrs(userId)
    return get_target_attrs_view(userId, nil)
  end

  local function reset()
    attrCache = setmetatable({}, { __mode = "k" })
    trackedPlayerChar = setmetatable({}, { __mode = "k" })
    departedUnits = setmetatable({}, { __mode = "k" })
    unitKeyByObj = setmetatable({}, { __mode = "k" })
    trackedDummyIndex = {}
    trackedDummyHadParent = {}
    trackedDummyList = {}
    trackedDummyId = {}
    dummyById = {}
    trackedIceById = {}
    trackedDropByKey = {}
    trackedDropKeyByUnit = setmetatable({}, { __mode = "k" })
    cachedDummyContainer = nil
    cachedBotContainer = nil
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
  end

  local worldBridge = {
    reset = reset,
    ensure_tracking = ensure_world_dummy_tracking,
    find_virtual_unit = find_virtual_unit,
    get_target_unit = get_target_unit,
    get_target_attrs = get_target_attrs,
    get_server_time = world.get_server_time,
    is_target_dead = is_target_dead,
    get_ice_unit = get_ice_unit,
    get_tracked_drops = get_tracked_drops,
    drop_tracked_drop = drop_tracked_drop,
    resolve_drop_reward = resolve_drop_reward,
  }

  return world, worldBridge
end

return WorldPort
