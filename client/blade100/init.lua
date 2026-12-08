-- 客户端装配与 SE 引擎渲染入口（支持模块化运行时视图与既有测试桩兼容双模式）
local Config = require("common.blade100.config")
local Protocol = require("common.blade100.protocol")
local BladeRenderer = require("client.blade100.blade_renderer")
local FxPlayer = require("client.blade100.fx_player")
local HudController = require("client.blade100.hud_controller")
local UiHudView = require("client.blade100.ui_hud_view")
local UiRespawnShopView = require("client.blade100.ui_respawn_shop_view")
local UiLeaderboardView = require("client.blade100.ui_leaderboard_view")
local UiGmPanel = require("client.blade100.ui_gm_panel")
local spoke = require("common.packages.spoke.api")

local Init = {}

local GM_EVENT_NAME = (Config.EVENTS and Config.EVENTS.GM) or "Blade100_GM"
local GM_DUMMY_CONTAINER_NAME = Config.GM_DUMMY_CONTAINER_NAME or "Blade100_SandboxDummies"
local GM_DUMMY_PREFIX = Config.GM_DUMMY_PREFIX or "__gm_dummy_"
local BOT_CONTAINER_NAME = Config.BOT_CONTAINER_NAME or "Blade100_Bots"
local BOT_USER_PREFIX = Config.BOT_USER_PREFIX or "__bot_"
local ATTR_DUMMY_ID = (Config.ATTRS and Config.ATTRS.DUMMY_ID) or "B_DummyId"
local ATTR_UNIT_ID = (Config.ATTRS and Config.ATTRS.UNIT_ID) or "B_UnitId"
local ATTR_IS_DUMMY = (Config.ATTRS and Config.ATTRS.IS_DUMMY) or "B_IsDummy"
local ATTR_IS_BOT = (Config.ATTRS and Config.ATTRS.IS_BOT) or "B_IsBot"

local GM_ACK_ERROR_TIPS = {
  not_studio          = "仅 Studio 试玩模式可用",
  invalid_sender      = "无效的发送者",
  missing_player      = "玩家尚未进入竞技场",
  unknown_action      = "未知的 GM 指令",
  invalid_payload     = "GM 请求格式无效",
  invalid_arg         = "GM 参数无效",
  player_dead         = "死亡状态无法执行该操作",
  dummy_limit_reached = "靶场假人已达上限(" .. tostring(Config.GM_MAX_DUMMIES) .. ")",
  quota_exceeded      = "GM生成物已达上限",
  no_dummy            = "场上暂无在场假人",
  ai_unavailable      = "AI 管理器未就绪",
}

local ATTR_KEYS = {
  Config.ATTRS.ANCHOR_TIME,
  Config.ATTRS.ANCHOR_THETA,
  Config.ATTRS.OMEGA,
  Config.ATTRS.COUNT,
  Config.ATTRS.LENGTH,
  Config.ATTRS.LEVEL,
  Config.ATTRS.MASK,
  Config.ATTRS.SHIELD_END,
  Config.ATTRS.STUN_END,
  Config.ATTRS.SLOW_END,
  Config.ATTRS.HELD_ITEM,
  Config.ATTRS.IS_LEADER,
  Config.ATTRS.STATE,
  Config.ATTRS.REFORGE_END,
}

local DEFAULT_VIEWPORT_W = 1280
local DEFAULT_VIEWPORT_H = 720
local VIEW_DIST_SQ = Config.CLIENT_VIEW_DISTANCE * Config.CLIENT_VIEW_DISTANCE
local ATTR_IS_LEADER = Config.ATTRS.IS_LEADER
local ATTR_MASK = Config.ATTRS.MASK
local ATTR_SHIELD_END = Config.ATTRS.SHIELD_END
local ATTR_STUN_END = Config.ATTRS.STUN_END
local ATTR_SLOW_END = Config.ATTRS.SLOW_END
local ATTR_REFORGE_END = Config.ATTRS.REFORGE_END
local LOCAL_HUD_ATTR_KEYS = {
  ATTR_MASK,
  ATTR_SHIELD_END,
  ATTR_STUN_END,
  ATTR_SLOW_END,
  ATTR_REFORGE_END,
}

local _activeSession = nil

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

local function safe_get(obj, key)
  if not obj then
    return nil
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

local function get_eui_manager(e)
  local Players = get_service_safe(e and e.game, "Players")
  local lp = safe_get(Players, "LocalPlayer")
  local pg = safe_get(lp, "PlayerGui")
  return safe_get(pg, "EuiManager")
end

local function get_eui_root(e)
  local em = get_eui_manager(e)
  if not em or not em.GetRootNode then
    return nil
  end
  local ok, root = pcall(function()
    return em:GetRootNode()
  end)
  return ok and root or nil
end

-- 仅用于初始化/根节点切换时一次性查找，绝不在帧循环或状态刷新中调用
local function find_once(root, name)
  if not root or not name or not root.FindFirstChild then
    return nil
  end
  local ok, node = pcall(function()
    return root:FindFirstChild(name, true)
  end)
  return ok and node or nil
end

local function read_vec2_positive(v)
  if not v then
    return nil, nil
  end
  local ok, x, y = pcall(function()
    return v.x or v.X, v.y or v.Y
  end)
  if ok and type(x) == "number" and type(y) == "number" and x > 0 and y > 0 then
    return x, y
  end
  return nil, nil
end

local function get_viewport_size(e)
  -- EggyUI 坐标系以 EuiManager:GetDeviceResolution()（即 EUI 逻辑画布尺寸）为准；
  -- PC 窗口缩放时 CameraService.ViewportSize 可能小于逻辑画布尺寸，仅作为缺失时的回退。
  local em = get_eui_manager(e)
  if em and em.GetDeviceResolution then
    local okRes, res = pcall(function()
      return em:GetDeviceResolution()
    end)
    if okRes then
      local w, h = read_vec2_positive(res)
      if w and h then
        return w, h
      end
    end
  end

  local g = e and e.game
  local cs = get_service_safe(g, "CameraService")
  if cs then
    local w, h = read_vec2_positive(safe_get(cs, "ViewportSize"))
    if w and h then
      return w, h
    end
    local cam = safe_get(cs, "LiveCamera") or safe_get(cs, "MainCamera")
    w, h = read_vec2_positive(safe_get(cam, "ViewportSize"))
    if w and h then
      return w, h
    end
  end

  return DEFAULT_VIEWPORT_W, DEFAULT_VIEWPORT_H
end

local function make_vec2(e, x, y)
  if e and e.Vector2 and e.Vector2.New then
    return e.Vector2.New(x, y)
  end
  return { x = x, y = y }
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

local function make_show_tips_fn(e)
  local g = e and e.game
  local Players = get_service_safe(g, "Players")
  local StarterGui = get_service_safe(g, "StarterGui")
  return function(msg, duration)
    if not msg or msg == "" then
      return
    end
    local lp = safe_get(Players, "LocalPlayer")
    local pg = safe_get(lp, "PlayerGui")
    local sg = safe_get(pg, "ScreenGui")
    if sg and sg.ShowTips then
      pcall(sg.ShowTips, sg, msg, duration)
      return
    end
    if StarterGui and StarterGui.ShowTips then
      pcall(StarterGui.ShowTips, StarterGui, msg, duration)
    end
  end
end

local function resolve_is_studio(opts, e)
  if opts and opts.isStudio ~= nil then
    return opts.isStudio == true
  end
  local RunService = get_service_safe(e and e.game, "RunService")
  if RunService and RunService.IsStudio then
    local ok, res = pcall(RunService.IsStudio, RunService)
    return ok and (res == true)
  end
  return false
end

local function make_se_client_host(e, isStudio, treeServices)
  local g = e.game
  local World = get_service_safe(g, "World")
  local Players = get_service_safe(g, "Players")
  local CameraService = get_service_safe(g, "CameraService")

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
  local attrCache = setmetatable({}, { __mode = "k" })
  local trackedPlayerChar = setmetatable({}, { __mode = "k" })
  local unitKeyByObj = setmetatable({}, { __mode = "k" })
  local nextUnitKeySeq = 0
  local renderInputsBuf = {}
  local lastRenderInputCount = 0
  local snapByUnit = setmetatable({}, { __mode = "k" })
  local bladeStateCache = {}
  local heldStateCache = {}

  local hostDisposed = false
  local worldDock = nil
  local containerDock = nil
  local unitAttrDock = nil
  local unitIdDock = nil

  local clientHostTree = spoke.SpokeTree.spawn("ClientHostTree", spoke.Effect.new("ClientHostRoot", function(s)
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

  local localPlayer = safe_get(Players, "LocalPlayer")
  local host = {
    localUserId = safe_get(localPlayer, "UserId"),
  }

  function host.get_local_user_id()
    local lp = safe_get(Players, "LocalPlayer")
    local uid = safe_get(lp, "UserId")
    if uid ~= nil then
      return uid
    end
    return host.localUserId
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
      unitAttrDock:call(unitKey, spoke.Effect.new("UnitAttrs:" .. unitKey, function(s)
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
      -- 非 Studio 线上环境仅追踪 ArenaBot，不追踪 Studio 沙盒假人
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

    -- Studio 环境同时兼容 ArenaBot 与 GM 沙盒假人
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
      unitIdDock:call(unitKey, spoke.Effect.new("DummyId:" .. unitKey, function(s)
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

    containerDock:call("bot", spoke.Effect.new("BotContainerWatcher", function(s)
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

    containerDock:call("dummy", spoke.Effect.new("DummyContainerWatcher", function(s)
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

  local function ensure_world_dummy_tracking()
    if not World or worldScanInitialized or hostDisposed then
      return
    end
    worldScanInitialized = true

    if worldDock ~= nil then
      worldDock:call("world_children", spoke.Effect.new("WorldChildrenWatcher", function(s)
        local childAddedSig = safe_get(World, "ChildAdded")
        if connect_signal_in_epoch(s, childAddedSig, function(child)
          if child and child.Name == BOT_CONTAINER_NAME then
            bind_bot_container(child)
          elseif isStudioFlag and child and child.Name == GM_DUMMY_CONTAINER_NAME then
            bind_dummy_container(child)
          elseif not track_ice_unit(child) then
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
          elseif not untrack_ice_unit(child) then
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
            if not track_ice_unit(child) then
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
          if not track_ice_unit(child) then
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
    worldDock:call("player_removing", spoke.Effect.new("PlayerRemovingWatcher", function(s)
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

  host._tree = clientHostTree

  function host.destroy()
    if not hostDisposed then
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
    bladeStateCache = {}
    heldStateCache = {}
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

  function host.get_server_time()
    return World:GetServerTime()
  end

  function host.get_local_position()
    local lp = Players and Players.LocalPlayer
    local char = lp and lp.Character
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

  function host.get_player_render_inputs(lx, lz)
    local list = renderInputsBuf
    local n = 0
    local hasViewFilter = (lx ~= nil and lz ~= nil)

    if Players and Players.GetPlayers then
      local players = Players:GetPlayers()
      for i = 1, #players do
        local player = players[i]
        local char = player and player.Character
        if player then
          local prevChar = trackedPlayerChar[player]
          if prevChar ~= char then
            if prevChar ~= nil then
              cleanup_unit_attr_cache(prevChar)
            end
            trackedPlayerChar[player] = char
          end
        end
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

  local vec3New = e.Vector3 and e.Vector3.New or nil
  local color3FromRGB = e.Color3 and e.Color3.FromRGB or nil
  local cframeLib = e.CFrame
  local cframeNew = cframeLib and cframeLib.New or nil
  local cframeLookAlong = cframeLib and cframeLib.LookAlong or nil
  local upVec = vec3New and vec3New(0, 1, 0) or nil
  local bladeRotOffset = nil
  if Config.BLADE_ROTATION_OFFSET and cframeLib and cframeLib.FromEulerAnglesXYZ then
    local rot = Config.BLADE_ROTATION_OFFSET
    bladeRotOffset = cframeLib.FromEulerAnglesXYZ(rot.x or 0, rot.y or 0, rot.z or 0)
  end

  -- 初始化一次性自验证：确认 12 参 CFrame.New 与 LookAlong * bladeRotOffset 逐分量等价后启用零分配快路径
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

  local bladeBaseRenderLen = Config.BLADE_BASE_RENDER_LENGTH
  local bladeRenderHeight = Config.BLADE_RENDER_HEIGHT
  local bladeRenderThickness = Config.BLADE_RENDER_THICKNESS
  local bladeHeightOffset = Config.BLADE_HEIGHT_OFFSET
  local baseBladeLen = Config.BASE_BLADE_LENGTH

  function host.create_blade_unit()
    local props = {
      ModelVisible = false,
      CastShadow = false,
    }
    if Config.BLADE_RENDER_MESH_ID and Config.BLADE_RENDER_MESH_ID ~= "" then
      props.RenderMeshId = Config.BLADE_RENDER_MESH_ID
    end
    if Config.BLADE_RENDER_SKIN_ID and Config.BLADE_RENDER_SKIN_ID ~= "" then
      props.SkinId = Config.BLADE_RENDER_SKIN_ID
    end
    local unit = World:CreateUnit("RenderUnit", props)
    if unit ~= nil then
      bladeStateCache[unit] = { visible = false }
    end
    return unit
  end

  function host.update_blade_unit_fast(unit, rootX, rootY, rootZ, dirX, dirZ, len, thickScale, r, g, b)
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
    if color3FromRGB and r ~= nil and (cache.r ~= r or cache.g ~= g or cache.b ~= b) then
      unit.ModelColor1 = color3FromRGB(r, g, b)
      cache.r, cache.g, cache.b = r, g, b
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

  function host.update_blade_unit(unit, spec)
    local c = spec.color
    host.update_blade_unit_fast(
      unit,
      spec.inX ~= nil and spec.inX or spec.midX,
      spec.midY ~= nil and spec.midY or ((spec.inY or 0.0) + bladeHeightOffset),
      spec.inZ ~= nil and spec.inZ or spec.midZ,
      spec.dirX,
      spec.dirZ,
      spec.length or baseBladeLen,
      spec.thicknessScale or 1.0,
      c and c.r or nil,
      c and c.g or nil,
      c and c.b or nil
    )
  end

  function host.hide_blade_unit(unit)
    local cache = bladeStateCache[unit]
    if cache then
      cache.visible = false
    end
    unit.ModelVisible = false
  end

  function host.create_held_unit(itemId)
    local cfg = itemId and Config.HELD_ITEM_VISUALS and Config.HELD_ITEM_VISUALS[itemId] or nil
    local scale = (cfg and cfg.scale) or Config.HELD_ITEM_SCALE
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

  function host.update_held_unit_fast(unit, x, y, z)
    local cache = heldStateCache[unit]
    if not cache then
      cache = {}
      heldStateCache[unit] = cache
    end
    if cache.visible ~= true then
      unit.ModelVisible = true
      cache.visible = true
    end
    if useFastHeldCFrame then
      unit:PivotTo(cframeNew(x, y, z))
    else
      unit:PivotTo(cframeNew(vec3New(x, y, z)))
    end
  end

  function host.update_held_unit(unit, spec)
    host.update_held_unit_fast(unit, spec.x, spec.y, spec.z)
  end

  function host.hide_held_unit(unit)
    local cache = heldStateCache[unit]
    if cache then
      cache.visible = false
    end
    unit.ModelVisible = false
  end

  function host.apply_fresnel(userId, mode)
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

  ---仅更新 IceBlock 渲染缩放（用于冰块纯视觉 Squash & Stretch，严禁改动位置）
  function host.apply_ice_visual_scale(iceId, scaleX, scaleY, scaleZ)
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

  local leaderScreenPointBuf = { x = 0.0, y = 0.0, z = 0.0 }
  local leaderViewParamsBuf = {
    localUserId = nil,
    viewportWidth = DEFAULT_VIEWPORT_W,
    viewportHeight = DEFAULT_VIEWPORT_H,
    screenPoint = nil,
  }

  local function read_cached_viewport_size()
    if CameraService then
      local vs
      if type(CameraService) == "table" and getmetatable(CameraService) == nil then
        vs = CameraService.ViewportSize
      else
        vs = safe_get(CameraService, "ViewportSize")
      end
      if vs then
        local w, h = vs.x or vs.X, vs.y or vs.Y
        if type(w) == "number" and type(h) == "number" and w > 0 and h > 0 then
          return w, h
        end
      end
    end
    return get_viewport_size(e)
  end

  function host.get_leader_view_params(leaderInfo)
    if not leaderInfo then
      return nil
    end
    local lp = Players and Players.LocalPlayer
    local vw, vh = read_cached_viewport_size()
    local screenPoint = nil
    if CameraService and CameraService.WorldToScreenPoint and vec3New then
      local okSp, sp = pcall(
        CameraService.WorldToScreenPoint,
        CameraService,
        vec3New(leaderInfo.x, leaderInfo.y or 2.0, leaderInfo.z)
      )
      if okSp and sp then
        leaderScreenPointBuf.x = sp.x
        leaderScreenPointBuf.y = sp.y
        leaderScreenPointBuf.z = sp.z
        screenPoint = leaderScreenPointBuf
      end
    end
    leaderViewParamsBuf.localUserId = (lp and lp.UserId) or host.localUserId
    leaderViewParamsBuf.viewportWidth = vw
    leaderViewParamsBuf.viewportHeight = vh
    leaderViewParamsBuf.screenPoint = screenPoint
    return leaderViewParamsBuf
  end

  return host
end

local function timer_tenths(v)
  if type(v) ~= "number" or v <= 1e-9 then
    return 0
  end
  return math.ceil(v * 10.0 - 1e-9)
end

local function make_dirty_setter(dirty)
  return function(key, obj, prop, val)
    if not obj then
      return
    end
    if dirty[key] ~= val then
      dirty[key] = val
      safe_set(obj, prop, val)
    end
  end
end

-- ============================================================================
-- 模式 A：既有测试桩 / 预摆节点兼容适配器（仅首次查找并缓存，运行期 0 FindFirstChild）
-- ============================================================================
local function make_legacy_ui_adapter(e, initialRoot, sessionConnDock)
  local g = e.game
  local Players = get_service_safe(g, "Players")
  local localPlayer = safe_get(Players, "LocalPlayer")
  local intentEvent = e.RemoteEvent and e.RemoteEvent.New(Config.EVENTS.INTENT) or nil
  local rawShowTips = make_show_tips_fn(e)

  local cache = {
    root = nil,
    shopBtns = {},
  }
  local dirty = {}
  local set_dirty = make_dirty_setter(dirty)
  local boundRoot = nil
  local boundHud = nil
  local uiRef = { hud = nil, useItemFn = nil }

  local function bind_cached_buttons()
    local hud = uiRef.hud
    if not hud or not is_dock_alive(sessionConnDock) then
      return
    end
    if boundRoot == cache.root and boundHud == hud then
      return
    end
    boundRoot = cache.root
    boundHud = hud

    sessionConnDock:call("legacy_btns", spoke.Effect.new("LegacyRootButtons", function(s)
      local handles = {}
      own_handle_list_in_epoch(s, handles)
      local seenBtns = {}
      local function bind_btn(btn, handler)
        if not btn or seenBtns[btn] then
          return
        end
        local sig = safe_get(btn, "OnClicked")
        if sig and sig.Connect then
          seenBtns[btn] = true
          local okConn, conn = pcall(sig.Connect, sig, handler)
          if okConn and conn ~= nil then
            handles[#handles + 1] = conn
          end
        end
      end

      if cache.useItemBtn and uiRef.useItemFn then
        bind_btn(cache.useItemBtn, function()
          uiRef.useItemFn()
        end)
      end
      for _, entry in ipairs(Config.SHOP_CATALOG) do
        local goodsId = entry.goodsId
        local btn = cache.shopBtns[goodsId]
        if btn then
          bind_btn(btn, function()
            hud:request_buy_shop_item(goodsId)
          end)
        end
      end
      if cache.cancelBtn then
        bind_btn(cache.cancelBtn, function()
          hud:cancel_paid_respawn()
        end)
      end
    end))
  end

  local function cache_root_nodes(root)
    if not root or cache.root == root then
      return
    end
    cache.root = root
    -- 重置脏检查状态以适配新 rootNode
    for k in pairs(dirty) do
      dirty[k] = nil
    end

    local hudPanel = find_once(root, "Blade100_HudPanel")
    cache.hudPanel = hudPanel
    cache.levelLabel = hudPanel and find_once(hudPanel, "LevelLabel") or nil
    cache.bladeLabel = hudPanel and find_once(hudPanel, "BladeCountLabel") or nil
    cache.healthLabel = hudPanel and find_once(hudPanel, "HealthLabel") or nil
    cache.killLabel = hudPanel and find_once(hudPanel, "KillCountLabel") or nil
    cache.speedLabel = hudPanel and find_once(hudPanel, "SpeedLabel") or nil
    cache.bladeLengthLabel = hudPanel and find_once(hudPanel, "BladeLengthLabel") or nil
    cache.bladeSpeedLabel = hudPanel and find_once(hudPanel, "BladeSpeedLabel") or nil
    cache.heldLabel = hudPanel and find_once(hudPanel, "HeldItemLabel") or nil
    cache.useItemBtn = find_once(root, "Blade100_UseItemButton") or (hudPanel and find_once(hudPanel, "UseItemButton") or nil)

    local respawnPanel = find_once(root, "Blade100_RespawnPanel")
    cache.respawnPanel = respawnPanel
    cache.countdownLabel = respawnPanel and find_once(respawnPanel, "CountdownLabel") or nil
    cache.shopBtns = {}
    local shopRoot = respawnPanel or root
    for _, entry in ipairs(Config.SHOP_CATALOG) do
      local goodsId = entry.goodsId
      cache.shopBtns[goodsId] = find_once(shopRoot, "ShopItem_" .. tostring(goodsId))
    end
    cache.cancelBtn = find_once(shopRoot, "CancelPaidRespawnButton")

    cache.leaderArrow = find_once(root, "Blade100_LeaderArrow")
    local leaderPanel = find_once(root, "Blade100_LeaderboardPanel")
    cache.leaderPanel = leaderPanel
    cache.leaderNameLabel = leaderPanel and find_once(leaderPanel, "LeaderNameLabel") or nil

    bind_cached_buttons()
  end

  local function ensure_cache()
    local lp = Players and Players.LocalPlayer
    local pg = lp and lp.PlayerGui
    local em = pg and pg.EuiManager
    local curRoot = initialRoot
    if em and em.GetRootNode then
      local ok, root = pcall(em.GetRootNode, em)
      if ok and root ~= nil then
        curRoot = root
      end
    end
    if curRoot and curRoot ~= cache.root then
      cache_root_nodes(curRoot)
    end
  end

  if initialRoot then
    cache_root_nodes(initialRoot)
  end

  local uiHost = {
    localUserId = safe_get(localPlayer, "UserId"),
    _bind_controller = function(hud, useItemFn)
      uiRef.hud = hud
      uiRef.useItemFn = useItemFn
      ensure_cache()
      bind_cached_buttons()
    end,
    show_tips = rawShowTips,
    update_hud = function(state)
      if not state then
        return
      end
      ensure_cache()
      if not cache.hudPanel then
        return
      end

      set_dirty("lvText", cache.levelLabel, "Text", string.format("Lv.%d", state.bladeLevel or 1))
      set_dirty(
        "bladeText",
        cache.bladeLabel,
        "Text",
        string.format("刀数 %d/%d", state.aliveBladeCount or 0, state.bladeCount or 0)
      )
      set_dirty(
        "hpText",
        cache.healthLabel,
        "Text",
        string.format("HP %d/%d", math.ceil(state.health or 0), math.ceil(state.maxHealth or 100))
      )
      set_dirty("killText", cache.killLabel, "Text", string.format("击杀 %d", state.killCount or 0))
      set_dirty("speedText", cache.speedLabel, "Text", string.format("移速 %.1f", state.walkSpeed or 0))
      set_dirty("lenText", cache.bladeLengthLabel, "Text", string.format("刀长 %.1fm", state.bladeLength or 0))
      set_dirty(
        "bSpdText",
        cache.bladeSpeedLabel,
        "Text",
        string.format("转速 %d°/s", math.floor((state.bladeSpeedDeg or 0) + 0.5))
      )

      local heldText = (state.heldItem and state.heldItem ~= "") and tostring(state.heldItem) or "无道具"
      set_dirty("heldText", cache.heldLabel, "Text", heldText)
      set_dirty("useBtnDisabled", cache.useItemBtn, "Disabled", state.canUseHeldItem ~= true)
    end,
    update_respawn_ui = function(state)
      if not state then
        return
      end
      ensure_cache()
      if not cache.respawnPanel then
        return
      end

      set_dirty("respawnVisible", cache.respawnPanel, "Visible", state.visible == true)
      if cache.countdownLabel then
        local txt = state.isPaused
          and string.format("支付中暂停 (%ds)", math.ceil(state.pauseRemain or 0))
          or string.format("复活倒计时: %ds", state.displaySeconds or 0)
        set_dirty("cdText", cache.countdownLabel, "Text", txt)
      end
      if state.shopItems then
        for _, item in ipairs(state.shopItems) do
          local btn = cache.shopBtns[item.goodsId]
          if btn then
            set_dirty("shop_" .. tostring(item.goodsId), btn, "Disabled", item.disabled == true)
          end
        end
      end
    end,
    prompt_goods = function(goodsId)
      local cs = get_service_safe(g, "CommodityService")
      local lp = safe_get(Players, "LocalPlayer")
      if not cs or not lp then
        return
      end
      -- 优先拉起居中顶层商品购买详情模态窗；缺失时回退到推荐悬浮条并传正数展示时长
      if cs.ShowGoodsDetailPanel then
        local ok = pcall(cs.ShowGoodsDetailPanel, cs, lp, goodsId)
        if ok then
          return
        end
      end
      if cs.ShowGoodsPurchasePanel then
        pcall(cs.ShowGoodsPurchasePanel, cs, lp, goodsId, Config.RESPAWN_PAUSE_MAX_SECONDS or 15)
      end
    end,
    update_leader_arrow = function(spec)
      if not spec then
        return
      end
      ensure_cache()
      local arrow = cache.leaderArrow
      if not arrow then
        return
      end

      local visible = spec.visible == true
      local opacity = spec.alpha ~= nil and spec.alpha or (visible and 1.0 or 0.0)
      local rotation = spec.screenAngleDeg or 0

      set_dirty("arrowVisible", arrow, "Visible", visible)
      if dirty.arrowOpacity == nil or math.abs(opacity - dirty.arrowOpacity) > 0.01 or (opacity == 0 and dirty.arrowOpacity ~= 0) then
        dirty.arrowOpacity = opacity
        safe_set(arrow, "Opacity", opacity)
      end
      if dirty.arrowRot == nil or math.abs(rotation - dirty.arrowRot) > 0.5 then
        dirty.arrowRot = rotation
        safe_set(arrow, "Rotation", rotation)
      end

      local edgeX, edgeY = spec.edgeX, spec.edgeY
      if edgeX == nil or edgeY == nil then
        local vw, vh = get_viewport_size(e)
        edgeX = vw * 0.5 + (spec.normX or 0) * math.max(1.0, vw * 0.5 - 48)
        edgeY = vh * 0.5 + (spec.normY or 0) * math.max(1.0, vh * 0.5 - 48)
      end
      local prevPos = dirty.arrowPos
      if not prevPos or math.abs(edgeX - prevPos.x) > 0.5 or math.abs(edgeY - prevPos.y) > 0.5 then
        dirty.arrowPos = { x = edgeX, y = edgeY }
        safe_set(arrow, "Position", make_vec2(e, edgeX, edgeY))
      end
    end,
    update_leaderboards = function(boardState)
      ensure_cache()
      if not cache.leaderPanel or not boardState then
        return
      end
      set_dirty(
        "leaderName",
        cache.leaderNameLabel,
        "Text",
        boardState.leader and boardState.leader.name or "暂无榜首"
      )
    end,
    open_platform_board = function(_boardKey, _meta)
      -- 平台贡献榜 / 投币榜沿用蛋仔乐园平台原生榜单入口与统计口径
    end,
    send_intent = function(payload)
      if intentEvent then
        intentEvent:FireServer(payload)
      end
    end,
  }

  return {
    mode = "legacy",
    uiHost = uiHost,
  }
end

local function never_equal()
  return false
end

-- ============================================================================
-- 模式 B：新模块化运行时桥接（UiHudView + UiRespawnShopView + UiLeaderboardView）
-- ============================================================================
local function make_modular_ui_bridge(e, rootNode, clientHost, opts, isStudio, treeServices)
  local g = e.game
  local World = get_service_safe(g, "World")
  local Players = get_service_safe(g, "Players")
  local localPlayer = safe_get(Players, "LocalPlayer")
  local localUserId = safe_get(localPlayer, "UserId")
    or (clientHost and ((clientHost.get_local_user_id and clientHost.get_local_user_id()) or clientHost.localUserId))
  local euiManager = get_eui_manager(e)
  local intentEvent = e.RemoteEvent and e.RemoteEvent.New(Config.EVENTS.INTENT) or nil
  local rawShowTips = make_show_tips_fn(e)

  local hudView = UiHudView.new()
  local respawnView = UiRespawnShopView.new()
  local leaderboardView = UiLeaderboardView.new()
  local gmView = nil
  local uiHost = nil

  local bridgeDisposed = false
  local localCharDock = nil
  local localCharTree = spoke.SpokeTree.spawn("ClientLocalCharTree", spoke.Effect.new("LocalCharRoot", function(s)
    localCharDock = s:dock("LocalCharAttrs")
  end), treeServices)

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
    latestHudMask = nil,
    latestHudNow = nil,
    hasHudPacketWrite = false,
    hasRespawnWrite = false,
    hasMiniBoardWrite = false,
  }

  local cachedChar = nil
  local cachedAttrs = {}
  local cachedCharEventDriven = false
  local cachedCharGetAttr = nil

  local function ensure_local_char_attrs()
    if localPlayer == nil and Players ~= nil then
      if type(Players) == "table" and getmetatable(Players) == nil then
        localPlayer = Players.LocalPlayer
      else
        local okLp, lp = pcall(read_local_player_prop, Players)
        if okLp then
          localPlayer = lp
        end
      end
      if localPlayer ~= nil and localUserId == nil then
        localUserId = safe_get(localPlayer, "UserId") or localUserId
        if localUserId ~= nil then
          hudView:SetLocalUserId(localUserId)
          if uiHost then
            uiHost.localUserId = localUserId
          end
        end
      end
    end

    local char = nil
    if localPlayer ~= nil then
      if type(localPlayer) == "table" and getmetatable(localPlayer) == nil then
        char = localPlayer.Character
      else
        local okChar, c = pcall(read_character_prop, localPlayer)
        if okChar then
          char = c
        end
      end
    end

    if char ~= cachedChar then
      if localCharDock ~= nil and not bridgeDisposed then
        localCharDock:drop("char")
      end
      cachedAttrs = {}
      cachedCharEventDriven = false
      cachedCharGetAttr = nil
      cachedChar = char

      if char ~= nil then
        local getAttrFn = safe_get(char, "GetAttribute")
        if type(getAttrFn) == "function" then
          cachedCharGetAttr = getAttrFn
          local isTableChar = (type(char) == "table")
          for i = 1, #LOCAL_HUD_ATTR_KEYS do
            local key = LOCAL_HUD_ATTR_KEYS[i]
            if isTableChar then
              cachedAttrs[key] = getAttrFn(char, key)
            else
              local okV, val = pcall(getAttrFn, char, key)
              if okV then
                cachedAttrs[key] = val
              end
            end
          end
        end

        local getSigFn = safe_get(char, "GetAttributeChangedSignal")
        if type(getSigFn) == "function" and is_dock_alive(localCharDock) and not bridgeDisposed then
          local allConnected = true
          local targetChar = char
          local isTableChar = (type(targetChar) == "table")
          localCharDock:call("char", spoke.Effect.new("LocalCharAttrsWatcher", function(s)
            local handles = {}
            own_handle_list_in_epoch(s, handles)
            for i = 1, #LOCAL_HUD_ATTR_KEYS do
              local key = LOCAL_HUD_ATTR_KEYS[i]
              local okSig, sig = pcall(getSigFn, targetChar, key)
              if okSig and sig and sig.Connect then
                local okConn, conn = pcall(sig.Connect, sig, function(newVal)
                  if bridgeDisposed or targetChar ~= cachedChar then
                    return
                  end
                  if newVal ~= nil then
                    cachedAttrs[key] = newVal
                  elseif getAttrFn then
                    if isTableChar then
                      cachedAttrs[key] = getAttrFn(targetChar, key)
                    else
                      local okVal, val = pcall(getAttrFn, targetChar, key)
                      if okVal then
                        cachedAttrs[key] = val
                      end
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
            cachedCharEventDriven = true
          else
            localCharDock:drop("char")
          end
        end
      end
    elseif char ~= nil and not cachedCharEventDriven and cachedCharGetAttr ~= nil then
      if type(char) == "table" then
        for i = 1, #LOCAL_HUD_ATTR_KEYS do
          local key = LOCAL_HUD_ATTR_KEYS[i]
          cachedAttrs[key] = cachedCharGetAttr(char, key)
        end
      else
        for i = 1, #LOCAL_HUD_ATTR_KEYS do
          local key = LOCAL_HUD_ATTR_KEYS[i]
          local okV, val = pcall(cachedCharGetAttr, char, key)
          if okV then
            cachedAttrs[key] = val
          end
        end
      end
    end

    return cachedAttrs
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
    local attrs = ensure_local_char_attrs()
    local m = attrs[ATTR_MASK]
    if type(m) == "number" then
      return m
    end
    return nil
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
        leaderboardView:UpdateLeaderboards(boards, localUserId)
      end
    end
    leaderboardView:Open("kill")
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

  local hudDisplayState = spoke.State.new("HudDisplay", nil, never_equal)
  local hudPacketState = spoke.State.new("HudPacket", nil, never_equal)
  local respawnPanelState = spoke.State.new("RespawnPanel", nil, never_equal)
  local leaderStateSig = spoke.State.new("LeaderState", nil, never_equal)
  local leaderboardsSig = spoke.State.new("Leaderboards", nil, never_equal)

  local hudPanelTree = spoke.SpokeTree.spawn("HudPanelTree", spoke.Effect.new("HudPanelRoot", function(s)
    s:effect("HudCombatEffect", function(es)
      if bridgeDisposed then
        return
      end
      local hs = es:d(hudDisplayState)
      if hs ~= nil then
        hudView:UpdateHud(hs, stateBox.latestHudMask, stateBox.latestHudNow)
      end
    end)
    s:effect("HudMiniBoardEffect", function(es)
      if bridgeDisposed then
        return
      end
      local leader = es:d(leaderStateSig)
      local boards = es:d(leaderboardsSig)
      if not stateBox.hasMiniBoardWrite then
        return
      end
      local effectiveBoards = boards or (stateBox.hud and stateBox.hud:get_leaderboards() or nil)
      hudView:UpdateMiniBoard(leader, effectiveBoards, localUserId)
    end)
  end), treeServices)

  local respawnPanelTree = spoke.SpokeTree.spawn("RespawnPanelTree", spoke.Effect.new("RespawnPanelRoot", function(s)
    if bridgeDisposed then
      return
    end
    local rs = s:d(respawnPanelState)
    local hs = s:d(hudPacketState)
    if not stateBox.hasRespawnWrite and not stateBox.hasHudPacketWrite then
      return
    end
    if not stateBox.hasRespawnWrite then
      if stateBox.hud then
        respawnView:UpdateRespawn(stateBox.hud:get_respawn_state(), hs)
      end
      return
    end
    local effectiveHs = hs or (stateBox.hud and stateBox.hud:get_hud_state() or nil)
    respawnView:UpdateRespawn(rs, effectiveHs)
  end), treeServices)

  local leaderboardPanelTree = spoke.SpokeTree.spawn("LeaderboardPanelTree", spoke.Effect.new("LeaderboardPanelRoot", function(s)
    if bridgeDisposed then
      return
    end
    local boards = s:d(leaderboardsSig)
    if boards ~= nil then
      leaderboardView:UpdateLeaderboards(boards, localUserId)
    end
  end), treeServices)

  local gmPanelTree = nil
  if gmView then
    gmPanelTree = spoke.SpokeTree.spawn("GmPanelTree", spoke.Effect.new("GmPanelRoot", function(s)
      if bridgeDisposed then
        return
      end
      local hs = s:d(hudDisplayState)
      if hs ~= nil then
        gmView:UpdateState(hs)
      end
    end), treeServices)
  end

  local function batch_update_hud(state)
    stateBox.hasHudPacketWrite = true
    hudDisplayState:set(state)
    hudPacketState:set(state)
  end

  local function batch_update_leaderboards(boardState)
    stateBox.hasMiniBoardWrite = true
    leaderStateSig:set(boardState and boardState.leader or nil)
    leaderboardsSig:set(boardState)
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
      stateBox.lastAppliedMask = mask
      stateBox.latestHudMask = mask
      stateBox.latestHudNow = now
      spoke.batch(batch_update_hud, state)
    end,
    update_hud_timers = function(state)
      if not state or bridgeDisposed then
        return
      end
      local mask = read_local_mask()
      local now = read_now()
      stateBox.lastAppliedMask = mask
      stateBox.latestHudMask = mask
      stateBox.latestHudNow = now
      hudDisplayState:set(state)
    end,
    update_respawn_ui = function(state)
      if bridgeDisposed then
        return
      end
      stateBox.hasRespawnWrite = true
      respawnPanelState:set(state)
    end,
    prompt_goods = function(goodsId)
      local cs = get_service_safe(g, "CommodityService")
      local lp = safe_get(Players, "LocalPlayer")
      if not cs or not lp then
        return
      end
      -- 优先拉起居中顶层商品购买详情模态窗；缺失时回退到推荐悬浮条并传正数展示时长
      if cs.ShowGoodsDetailPanel then
        local ok = pcall(cs.ShowGoodsDetailPanel, cs, lp, goodsId)
        if ok then
          return
        end
      end
      if cs.ShowGoodsPurchasePanel then
        pcall(cs.ShowGoodsPurchasePanel, cs, lp, goodsId, Config.RESPAWN_PAUSE_MAX_SECONDS or 15)
      end
    end,
    update_leader_arrow = function(spec)
      if bridgeDisposed then
        return
      end
      hudView:UpdateLeaderArrow(spec)
    end,
    update_leader_state = function(leaderState)
      if bridgeDisposed then
        return
      end
      stateBox.hasMiniBoardWrite = true
      leaderStateSig:set(leaderState)
    end,
    update_leaderboards = function(boardState)
      if bridgeDisposed then
        return
      end
      spoke.batch(batch_update_leaderboards, boardState)
    end,
    on_fx_event = function(ev)
      if bridgeDisposed then
        return
      end
      hudView:PushFxEvent(ev, localUserId, read_now())
    end,
    open_platform_board = function(boardKey, meta)
      if bridgeDisposed then
        return
      end
      if stateBox.hud then
        local boards = stateBox.hud:get_leaderboards()
        if boards then
          leaderboardView:UpdateLeaderboards(boards, localUserId)
        end
      end
      leaderboardView:OpenTab(boardKey)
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
      stateBox.lastAppliedMask = bMask
      stateBox.lastShieldT = shieldT
      stateBox.lastStunT = stunT
      stateBox.lastSlowT = slowT
      stateBox.lastReforgeT = reforgeT
      stateBox.lastHudStatsRef = hudStats
      stateBox.latestHudMask = bMask
      stateBox.latestHudNow = now
      hudDisplayState:set(hudStats)
    end
  end

  local function batch_step_and_sync_hud(hud, now, bMask)
    hud:step_time(now)
    sync_hud_display_if_dirty(hud:get_hud_state(), bMask, now)
  end

  local function sync_frame(now, dt)
    if bridgeDisposed then
      return
    end
    if type(now) == "number" then
      stateBox.lastNow = now
    end

    local attrs = ensure_local_char_attrs()
    local bMask = attrs[ATTR_MASK]
    if type(bMask) ~= "number" then
      bMask = nil
    end

    local shieldEnd = attrs[ATTR_SHIELD_END]
    local stunEnd = attrs[ATTR_STUN_END]
    local slowEnd = attrs[ATTR_SLOW_END]
    local reforgeEnd = attrs[ATTR_REFORGE_END]

    local hasLiveEndAttrs = (type(shieldEnd) == "number")
      or (type(stunEnd) == "number")
      or (type(slowEnd) == "number")
      or (type(reforgeEnd) == "number")
    stateBox.hasLiveEndAttrs = hasLiveEndAttrs

    local hud = stateBox.hud
    local hudStats = hud and hud:get_hud_state() or nil

    if hasLiveEndAttrs and hudStats and type(now) == "number" then
      if type(shieldEnd) == "number" then
        hudStats.shieldRemain = math.max(0.0, shieldEnd - now)
      elseif type(dt) == "number" and dt > 0 and type(hudStats.shieldRemain) == "number" and hudStats.shieldRemain > 0 then
        hudStats.shieldRemain = math.max(0.0, hudStats.shieldRemain - dt)
      end
      hudStats.isShielded = (hudStats.shieldRemain or 0.0) > 0.0

      if type(stunEnd) == "number" then
        hudStats.stunRemain = math.max(0.0, stunEnd - now)
      elseif type(dt) == "number" and dt > 0 and type(hudStats.stunRemain) == "number" and hudStats.stunRemain > 0 then
        hudStats.stunRemain = math.max(0.0, hudStats.stunRemain - dt)
      end
      hudStats.isStunned = (hudStats.stunRemain or 0.0) > 0.0

      if type(slowEnd) == "number" then
        hudStats.slowRemain = math.max(0.0, slowEnd - now)
      elseif type(dt) == "number" and dt > 0 and type(hudStats.slowRemain) == "number" and hudStats.slowRemain > 0 then
        hudStats.slowRemain = math.max(0.0, hudStats.slowRemain - dt)
      end
      hudStats.isSlowed = (hudStats.slowRemain or 0.0) > 0.0

      if type(reforgeEnd) == "number" then
        hudStats.reforgeRemain = math.max(0.0, reforgeEnd - now)
      elseif type(dt) == "number" and dt > 0 and type(hudStats.reforgeRemain) == "number" and hudStats.reforgeRemain > 0 then
        hudStats.reforgeRemain = math.max(0.0, hudStats.reforgeRemain - dt)
      end

      local held = hudStats.heldItem or ""
      hudStats.canUseHeldItem = (hudStats.state ~= Config.PLAYER_STATE.DEAD)
        and (held ~= "")
        and not hudStats.isStunned
    end

    if hud and type(now) == "number" then
      spoke.batch(batch_step_and_sync_hud, hud, now, bMask)
    else
      sync_hud_display_if_dirty(hudStats, bMask, now)
    end

    if not bridgeDisposed then
      hudView:Step(now, dt)
    end
  end

  local function destroy_views()
    if not bridgeDisposed then
      bridgeDisposed = true
      localCharTree:dispose()
      hudPanelTree:dispose()
      respawnPanelTree:dispose()
      leaderboardPanelTree:dispose()
      if gmPanelTree then
        gmPanelTree:dispose()
      end
      localCharDock = nil
    end
    cachedChar = nil
    cachedAttrs = {}
    cachedCharEventDriven = false
    cachedCharGetAttr = nil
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
    trees = {
      localChar = localCharTree,
      hud = hudPanelTree,
      respawn = respawnPanelTree,
      leaderboard = leaderboardPanelTree,
      gm = gmPanelTree,
    },
    states = {
      hudDisplay = hudDisplayState,
      hudPacket = hudPacketState,
      respawn = respawnPanelState,
      leader = leaderStateSig,
      leaderboards = leaderboardsSig,
    },
    sync_frame = sync_frame,
    destroy = destroy_views,
    rawShowTips = rawShowTips,
  }
end

local function make_se_ui_host(e, rootNode, clientHost, sessionConnDock, opts, isStudio, treeServices)
  if not e or not e.game then
    return { mode = "noop", uiHost = {} }
  end
  local world = get_service_safe(e.game, "World")
  local legacyHudPanel = rootNode and find_once(rootNode, "Blade100_HudPanel") or nil
  if legacyHudPanel ~= nil or not world or not world.CreateUnit or not rootNode then
    return make_legacy_ui_adapter(e, rootNode, sessionConnDock)
  end
  return make_modular_ui_bridge(e, rootNode, clientHost, opts, isStudio, treeServices)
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
  local clientHost = opts.clientHost or make_se_client_host(e, isStudio, treeServices)
  if ownsClientHost then
    ownedClientHostRef = clientHost
  end
  local renderer = BladeRenderer.new(clientHost)
  local rootNode = opts.rootNode or get_eui_root(e)

  local uiBridge = nil
  local uiHost = opts.uiHost
  if not uiHost then
    uiBridge = make_se_ui_host(e, rootNode, clientHost, sessionConnDock, opts, isStudio, treeServices)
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
  local prevCombatFx = uiHost.on_combat_fx
  uiHost.on_combat_fx = function(ev)
    if prevCombatFx then
      prevCombatFx(ev)
    end
    local now = clientHost.get_server_time and clientHost.get_server_time() or nil
    renderer:on_combat_fx(ev, now)
    if fxPlayer then
      fxPlayer:handle_event(ev)
    end
  end

  local hud = HudController.new(uiHost)
  renderer.hud = hud
  renderer.fxPlayer = fxPlayer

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

  local function batch_dispatch_state_message(payload)
    hud:on_state_message(payload)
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
        if isStudio and type(payload) == "table" and payload.kind == "gm_ack" then
          if gmView then
            gmView:OnAck(payload)
          end
          if payload.ok == false then
            local reason = tostring(payload.reason or "unknown")
            local tipMsg = GM_ACK_ERROR_TIPS[reason] or ("GM 操作失败: " .. reason)
            rawShowTips(tipMsg, 1.5)
          end
          return
        end
        spoke.batch(batch_dispatch_state_message, payload)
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
    ui = uiBridge and uiBridge.trees or nil,
  }
  if uiBridge and uiBridge.states then
    renderer._uiStates = uiBridge.states
  end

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
