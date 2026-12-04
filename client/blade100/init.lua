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

local Init = {}

local GM_EVENT_NAME = (Config.EVENTS and Config.EVENTS.GM) or "Blade100_GM"
local GM_DUMMY_CONTAINER_NAME = Config.GM_DUMMY_CONTAINER_NAME or "Blade100_SandboxDummies"
local GM_DUMMY_PREFIX = Config.GM_DUMMY_PREFIX or "__gm_dummy_"
local ATTR_DUMMY_ID = (Config.ATTRS and Config.ATTRS.DUMMY_ID) or "B_DummyId"
local ATTR_IS_DUMMY = (Config.ATTRS and Config.ATTRS.IS_DUMMY) or "B_IsDummy"

local GM_ACK_ERROR_TIPS = {
  not_studio          = "仅 Studio 试玩模式可用",
  invalid_sender      = "无效的发送者",
  missing_player      = "玩家尚未进入竞技场",
  unknown_action      = "未知的 GM 指令",
  invalid_payload     = "GM 请求格式无效",
  invalid_arg         = "GM 参数无效",
  player_dead         = "死亡状态无法执行该操作",
  dummy_limit_reached = "靶场假人已达上限(" .. tostring(Config.GM_MAX_DUMMIES or 100) .. ")",
  quota_exceeded      = "GM生成物已达上限",
  no_dummy            = "场上暂无存活假人",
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

local _activeSession = nil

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

local function read_character_attrs(char)
  local attrs = {}
  for _, key in ipairs(ATTR_KEYS) do
    if char and char.GetAttribute then
      local ok, val = pcall(char.GetAttribute, char, key)
      if ok then
        attrs[key] = val
      end
    end
  end
  return attrs
end

local function safe_get(obj, key)
  if not obj then
    return nil
  end
  local ok, val = pcall(function()
    return obj[key]
  end)
  return ok and val or nil
end

local function safe_set(obj, key, val)
  if not obj then
    return false
  end
  return pcall(function()
    obj[key] = val
  end)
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
  local ok, svc = pcall(function()
    return g:GetService(name)
  end)
  return ok and svc or nil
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

local function get_local_character(e)
  local Players = get_service_safe(e and e.game, "Players")
  local lp = safe_get(Players, "LocalPlayer")
  return safe_get(lp, "Character")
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

local function track_conn(conns, conn)
  if conns and conn ~= nil then
    conns[#conns + 1] = conn
  end
  return conn
end

local function disconnect_all(conns)
  if not conns then
    return
  end
  for i = #conns, 1, -1 do
    local conn = conns[i]
    conns[i] = nil
    if conn then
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
  end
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

local function make_se_client_host(e, isStudio)
  local g = e.game
  local World = get_service_safe(g, "World")
  local Players = get_service_safe(g, "Players")
  local CameraService = get_service_safe(g, "CameraService")

  local isStudioFlag = (isStudio == true)
  local cachedDummyContainer = nil
  local worldScanInitialized = false
  local hasWorldChildAdded = false
  local trackedDummySet = {}
  local trackedDummyHadParent = {}
  local trackedDummyList = {}
  local hostConns = {}

  local localPlayer = safe_get(Players, "LocalPlayer")
  local host = {
    localUserId = safe_get(localPlayer, "UserId"),
  }

  local function is_dummy_candidate(unit)
    if not unit or not is_object_like(unit) then
      return false
    end
    local dummyId = safe_get_attr(unit, ATTR_DUMMY_ID)
    if dummyId ~= nil and dummyId ~= "" then
      return true
    end
    if safe_get_attr(unit, ATTR_IS_DUMMY) == true then
      return true
    end
    local name = safe_get(unit, "Name")
    if type(name) == "string" then
      if string.sub(name, 1, 6) == "Dummy_" or string.sub(name, 1, #GM_DUMMY_PREFIX) == GM_DUMMY_PREFIX then
        return true
      end
    end
    return false
  end

  local function add_candidate_unit(unit)
    if is_dummy_candidate(unit) and not trackedDummySet[unit] then
      trackedDummySet[unit] = true
      if safe_get(unit, "Parent") ~= nil then
        trackedDummyHadParent[unit] = true
      end
      trackedDummyList[#trackedDummyList + 1] = unit
    end
  end

  local function remove_candidate_unit(unit)
    if unit then
      trackedDummySet[unit] = nil
      trackedDummyHadParent[unit] = nil
    end
  end

  local function ensure_world_dummy_tracking()
    if not isStudioFlag or not World or worldScanInitialized then
      return
    end
    worldScanInitialized = true

    local childAddedSig = safe_get(World, "ChildAdded")
    if childAddedSig and childAddedSig.Connect then
      local okConn, conn = pcall(childAddedSig.Connect, childAddedSig, function(child)
        if safe_get(child, "Name") == GM_DUMMY_CONTAINER_NAME then
          cachedDummyContainer = child
        else
          add_candidate_unit(child)
        end
      end)
      if okConn and conn ~= nil then
        hasWorldChildAdded = true
        hostConns[#hostConns + 1] = conn
      end
    end

    local childRemovedSig = safe_get(World, "ChildRemoved")
    if childRemovedSig and childRemovedSig.Connect then
      local okConn, conn = pcall(childRemovedSig.Connect, childRemovedSig, function(child)
        if child == cachedDummyContainer then
          cachedDummyContainer = nil
        else
          remove_candidate_unit(child)
        end
      end)
      if okConn and conn ~= nil then
        hostConns[#hostConns + 1] = conn
      end
    end

    if World.FindFirstChild then
      local okFind, found = pcall(World.FindFirstChild, World, GM_DUMMY_CONTAINER_NAME)
      if okFind and found ~= nil then
        cachedDummyContainer = found
      end
    end

    if World.GetChildren then
      local okCh, children = pcall(World.GetChildren, World)
      if okCh and is_object_like(children) then
        for _, child in ipairs(children) do
          add_candidate_unit(child)
        end
      end
    elseif is_object_like(safe_get(World, "children")) then
      for _, child in ipairs(World.children) do
        add_candidate_unit(child)
      end
    end
  end

  local function resolve_dummy_container()
    if not isStudioFlag or not World then
      return nil
    end
    if cachedDummyContainer ~= nil then
      local okParent, parentVal = pcall(function()
        return cachedDummyContainer.Parent
      end)
      if okParent and parentVal ~= nil then
        return cachedDummyContainer
      end
      cachedDummyContainer = nil
    end
    if not hasWorldChildAdded and World.FindFirstChild then
      local okFind, found = pcall(World.FindFirstChild, World, GM_DUMMY_CONTAINER_NAME)
      if okFind and found ~= nil then
        cachedDummyContainer = found
      end
    end
    return cachedDummyContainer
  end

  local function get_dummy_units()
    if not isStudioFlag then
      return nil
    end
    ensure_world_dummy_tracking()

    local out = {}
    local seen = {}

    local i = 1
    while i <= #trackedDummyList do
      local unit = trackedDummyList[i]
      local stillValid = (trackedDummySet[unit] == true)
        and (safe_get(unit, "destroyed") ~= true)
      if stillValid and trackedDummyHadParent[unit] and safe_get(unit, "Parent") == nil then
        stillValid = false
      end
      if not stillValid then
        trackedDummySet[unit] = nil
        trackedDummyHadParent[unit] = nil
        trackedDummyList[i] = trackedDummyList[#trackedDummyList]
        trackedDummyList[#trackedDummyList] = nil
      else
        if not seen[unit] then
          seen[unit] = true
          local dummyId = safe_get_attr(unit, ATTR_DUMMY_ID)
          if dummyId ~= nil and dummyId ~= "" then
            out[#out + 1] = unit
          end
        end
        i = i + 1
      end
    end

    local container = resolve_dummy_container()
    if container then
      local containerChildren = nil
      if container.GetChildren then
        local ok, children = pcall(container.GetChildren, container)
        if ok and is_object_like(children) then
          containerChildren = children
        end
      elseif is_object_like(container.children) then
        containerChildren = container.children
      end
      if containerChildren then
        for _, unit in ipairs(containerChildren) do
          if unit and not seen[unit] then
            seen[unit] = true
            local dummyId = safe_get_attr(unit, ATTR_DUMMY_ID)
            if dummyId ~= nil and dummyId ~= "" then
              out[#out + 1] = unit
            end
          end
        end
      end
    end

    return out
  end

  function host.destroy()
    disconnect_all(hostConns)
    trackedDummySet = {}
    trackedDummyHadParent = {}
    trackedDummyList = {}
    cachedDummyContainer = nil
    worldScanInitialized = false
    hasWorldChildAdded = false
  end

  function host.get_server_time()
    return World:GetServerTime()
  end

  function host.get_local_position()
    local lp = safe_get(Players, "LocalPlayer")
    local char = safe_get(lp, "Character")
    if not char then
      return nil
    end
    local pos = char:GetPosition()
    return pos.x, pos.y, pos.z
  end

  function host.get_player_render_inputs()
    local list = {}
    if Players and Players.GetPlayers then
      for _, player in pairs(Players:GetPlayers()) do
        local char = player and player.Character
        if char then
          local pos = char:GetPosition()
          list[#list + 1] = {
            userId = player.UserId,
            x = pos.x,
            y = pos.y,
            z = pos.z,
            attrs = read_character_attrs(char),
          }
        end
      end
    end
    if isStudioFlag then
      local dummies = get_dummy_units()
      if dummies then
        for _, unit in ipairs(dummies) do
          local dummyId = safe_get_attr(unit, ATTR_DUMMY_ID)
          if dummyId ~= nil and dummyId ~= "" then
            local okPos, pos = pcall(function()
              if unit.GetPosition then
                return unit:GetPosition()
              end
              return unit.Position
            end)
            if okPos and pos then
              list[#list + 1] = {
                userId = dummyId,
                x = pos.x,
                y = pos.y,
                z = pos.z,
                attrs = read_character_attrs(unit),
              }
            end
          end
        end
      end
    end
    return list
  end

  local bladeStateCache = setmetatable({}, { __mode = "k" })
  local heldStateCache = setmetatable({}, { __mode = "k" })
  local upVec = (e.Vector3 and e.Vector3.New) and e.Vector3.New(0, 1, 0) or nil
  local bladeRotOffset = nil
  if Config.BLADE_ROTATION_OFFSET and e.CFrame and e.CFrame.FromEulerAnglesXYZ then
    local rot = Config.BLADE_ROTATION_OFFSET
    bladeRotOffset = e.CFrame.FromEulerAnglesXYZ(rot.x or 0, rot.y or 0, rot.z or 0)
  end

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

  function host.update_blade_unit(unit, spec)
    local cache = bladeStateCache[unit]
    if not cache then
      cache = {}
      bladeStateCache[unit] = cache
    end
    if cache.visible ~= true then
      unit.ModelVisible = true
      cache.visible = true
    end
    local thickScale = spec.thicknessScale or 1.0
    local len = spec.length or Config.BASE_BLADE_LENGTH
    if cache.length ~= len or cache.thickScale ~= thickScale then
      local thick = Config.BLADE_RENDER_THICKNESS * thickScale
      unit.Scale = e.Vector3.New(
        Config.BLADE_RENDER_HEIGHT,
        len / Config.BLADE_BASE_RENDER_LENGTH,
        thick
      )
      cache.length = len
      cache.thickScale = thickScale
    end
    if e.Color3 and spec.color then
      local c = spec.color
      if cache.r ~= c.r or cache.g ~= c.g or cache.b ~= c.b then
        unit.ModelColor1 = e.Color3.FromRGB(c.r, c.g, c.b)
        cache.r, cache.g, cache.b = c.r, c.g, c.b
      end
    end
    local rootX = spec.inX ~= nil and spec.inX or spec.midX
    local rootY = spec.midY ~= nil and spec.midY or ((spec.inY or 0.0) + Config.BLADE_HEIGHT_OFFSET)
    local rootZ = spec.inZ ~= nil and spec.inZ or spec.midZ
    local root = e.Vector3.New(rootX, rootY, rootZ)
    local dir = e.Vector3.New(spec.dirX, 0, spec.dirZ)
    local cf = e.CFrame.LookAlong(root, dir, upVec or e.Vector3.New(0, 1, 0))
    if bladeRotOffset ~= nil then
      cf = cf * bladeRotOffset
    end
    unit:PivotTo(cf)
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
      Scale = e.Vector3.New(scale, scale, scale),
    }
    if cfg and cfg.meshId and cfg.meshId ~= "" then
      props.RenderMeshId = cfg.meshId
    end
    if cfg and cfg.skinId and cfg.skinId ~= "" then
      props.SkinId = cfg.skinId
    end
    local unit = World:CreateUnit("RenderUnit", props)
    if unit ~= nil then
      if e.Color3 and cfg then
        unit.ModelColor1 = e.Color3.FromRGB(cfg.r, cfg.g, cfg.b)
      end
      heldStateCache[unit] = { visible = false, itemId = itemId }
    end
    return unit
  end

  function host.update_held_unit(unit, spec)
    local cache = heldStateCache[unit]
    if not cache then
      cache = {}
      heldStateCache[unit] = cache
    end
    if cache.visible ~= true then
      unit.ModelVisible = true
      cache.visible = true
    end
    unit:PivotTo(e.CFrame.New(e.Vector3.New(spec.x, spec.y, spec.z)))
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
    if not char and isStudioFlag then
      local dummies = get_dummy_units()
      if dummies then
        for _, unit in ipairs(dummies) do
          if safe_get_attr(unit, ATTR_DUMMY_ID) == userId then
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

  function host.get_leader_view_params(leaderInfo)
    if not leaderInfo then
      return nil
    end
    local lp = safe_get(Players, "LocalPlayer")
    local vw, vh = get_viewport_size(e)
    local screenPoint = nil
    if CameraService and CameraService.WorldToScreenPoint and e.Vector3 then
      local okSp, sp = pcall(function()
        return CameraService:WorldToScreenPoint(e.Vector3.New(leaderInfo.x, leaderInfo.y or 2.0, leaderInfo.z))
      end)
      if okSp and sp then
        screenPoint = { x = sp.x, y = sp.y, z = sp.z }
      end
    end
    return {
      localUserId = safe_get(lp, "UserId") or host.localUserId,
      viewportWidth = vw,
      viewportHeight = vh,
      screenPoint = screenPoint,
    }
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
local function make_legacy_ui_adapter(e, initialRoot, sessionConns)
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
  local boundButtons = {}
  local uiRef = { hud = nil, useItemFn = nil }

  local function connect_cached_btn(btn, handler)
    if not btn or boundButtons[btn] then
      return
    end
    local sig = safe_get(btn, "OnClicked")
    if sig and sig.Connect then
      boundButtons[btn] = true
      track_conn(sessionConns, sig:Connect(handler))
    end
  end

  local function bind_cached_buttons()
    local hud = uiRef.hud
    if not hud then
      return
    end
    if cache.useItemBtn and uiRef.useItemFn then
      connect_cached_btn(cache.useItemBtn, function()
        uiRef.useItemFn()
      end)
    end
    for _, entry in ipairs(Config.SHOP_CATALOG) do
      local goodsId = entry.goodsId
      local btn = cache.shopBtns[goodsId]
      if btn then
        connect_cached_btn(btn, function()
          hud:request_buy_shop_item(goodsId)
        end)
      end
    end
    if cache.cancelBtn then
      connect_cached_btn(cache.cancelBtn, function()
        hud:cancel_paid_respawn()
      end)
    end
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
    local curRoot = get_eui_root(e) or initialRoot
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
      if cs and lp and cs.ShowGoodsPurchasePanel then
        cs:ShowGoodsPurchasePanel(lp, goodsId, 0)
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

-- ============================================================================
-- 模式 B：新模块化运行时桥接（UiHudView + UiRespawnShopView + UiLeaderboardView）
-- ============================================================================
local function make_modular_ui_bridge(e, rootNode, clientHost, opts, isStudio)
  local g = e.game
  local World = get_service_safe(g, "World")
  local Players = get_service_safe(g, "Players")
  local localPlayer = safe_get(Players, "LocalPlayer")
  local localUserId = safe_get(localPlayer, "UserId") or (clientHost and clientHost.localUserId)
  local euiManager = get_eui_manager(e)
  local intentEvent = e.RemoteEvent and e.RemoteEvent.New(Config.EVENTS.INTENT) or nil
  local rawShowTips = make_show_tips_fn(e)

  local hudView = UiHudView.new()
  local respawnView = UiRespawnShopView.new()
  local leaderboardView = UiLeaderboardView.new()
  local gmView = nil

  local stateBox = {
    hud = nil,
    useItemFn = nil,
    hasLiveEndAttrs = false,
    lastFrameHudSig = nil,
    lastAppliedMask = nil,
    lastNow = nil,
  }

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
    local char = get_local_character(e)
    local m = safe_get_attr(char, Config.ATTRS.MASK)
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

  local uiHost = {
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
      if not state then
        return
      end
      local mask = read_local_mask()
      local now = read_now()
      stateBox.lastAppliedMask = mask
      hudView:UpdateHud(state, mask, now)
      if gmView then
        gmView:UpdateState(state)
      end
      if stateBox.hud then
        respawnView:UpdateRespawn(stateBox.hud:get_respawn_state(), state)
      end
    end,
    update_hud_timers = function(state)
      if not state then
        return
      end
      local mask = read_local_mask()
      local now = read_now()
      stateBox.lastAppliedMask = mask
      hudView:UpdateHud(state, mask, now)
      if gmView then
        gmView:UpdateState(state)
      end
    end,
    update_respawn_ui = function(state)
      local hudStats = stateBox.hud and stateBox.hud:get_hud_state() or nil
      respawnView:UpdateRespawn(state, hudStats)
    end,
    prompt_goods = function(goodsId)
      local cs = get_service_safe(g, "CommodityService")
      local lp = safe_get(Players, "LocalPlayer")
      if cs and lp and cs.ShowGoodsPurchasePanel then
        cs:ShowGoodsPurchasePanel(lp, goodsId, 0)
      end
    end,
    update_leader_arrow = function(spec)
      hudView:UpdateLeaderArrow(spec)
    end,
    update_leader_state = function(leaderState)
      local boards = stateBox.hud and stateBox.hud:get_leaderboards() or nil
      hudView:UpdateMiniBoard(leaderState, boards, localUserId)
    end,
    update_leaderboards = function(boardState)
      local leader = boardState and boardState.leader or nil
      hudView:UpdateMiniBoard(leader, boardState, localUserId)
      leaderboardView:UpdateLeaderboards(boardState, localUserId)
    end,
    on_fx_event = function(ev)
      hudView:PushFxEvent(ev, localUserId, read_now())
    end,
    open_platform_board = function(boardKey, meta)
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

  local function sync_frame(now, dt)
    if type(now) == "number" then
      stateBox.lastNow = now
    end

    local char = get_local_character(e)
    local bMask = safe_get_attr(char, Config.ATTRS.MASK)
    if type(bMask) ~= "number" then
      bMask = nil
    end

    local shieldEnd = safe_get_attr(char, Config.ATTRS.SHIELD_END)
    local stunEnd = safe_get_attr(char, Config.ATTRS.STUN_END)
    local slowEnd = safe_get_attr(char, Config.ATTRS.SLOW_END)
    local reforgeEnd = safe_get_attr(char, Config.ATTRS.REFORGE_END)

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
      hud:step_time(now)
      hudStats = hud:get_hud_state()
    end

    if hudStats then
      local sig = string.format(
        "%s|%d|%d|%d|%d|%s",
        tostring(bMask),
        timer_tenths(hudStats.shieldRemain),
        timer_tenths(hudStats.stunRemain),
        timer_tenths(hudStats.slowRemain),
        timer_tenths(hudStats.reforgeRemain),
        tostring(hudStats)
      )
      if sig ~= stateBox.lastFrameHudSig or bMask ~= stateBox.lastAppliedMask then
        stateBox.lastFrameHudSig = sig
        stateBox.lastAppliedMask = bMask
        hudView:UpdateHud(hudStats, bMask, now)
        if gmView then
          gmView:UpdateState(hudStats)
        end
      end
    end

    hudView:Step(now, dt)
  end

  local function destroy_views()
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

local function make_se_ui_host(e, rootNode, clientHost, sessionConns, opts, isStudio)
  if not e or not e.game then
    return { mode = "noop", uiHost = {} }
  end
  local world = get_service_safe(e.game, "World")
  local legacyHudPanel = rootNode and find_once(rootNode, "Blade100_HudPanel") or nil
  if legacyHudPanel ~= nil or not world or not world.CreateUnit or not rootNode then
    return make_legacy_ui_adapter(e, rootNode, sessionConns)
  end
  return make_modular_ui_bridge(e, rootNode, clientHost, opts, isStudio)
end

local function disable_native_actions(disableFn, e, isCustom)
  disableFn("RollButton")
  disableFn("RushButton")
  disableFn("LiftButton")
  local hasBattle = e and e.Enums and e.Enums.CoreGuiType and e.Enums.CoreGuiType.BattleButton ~= nil
  if not isCustom or hasBattle then
    disableFn("BattleButton")
  end
end

local function track_remote_result(sessionConns, res)
  if not is_object_like(res) then
    return
  end
  local okDisc, hasDisc = pcall(function()
    return res.Disconnect or res.disconnect
  end)
  if okDisc and hasDisc then
    track_conn(sessionConns, res)
    return
  end
  if type(res) == "table" then
    for _, item in ipairs(res) do
      track_conn(sessionConns, item)
    end
  end
end

local function mount_session(opts)
  opts = opts or {}
  local e = get_env(opts.env)
  local isStudio = resolve_is_studio(opts, e)
  local sessionConns = {}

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
  local clientHost = opts.clientHost or make_se_client_host(e, isStudio)
  local renderer = BladeRenderer.new(clientHost)
  local rootNode = opts.rootNode or get_eui_root(e)

  local uiBridge = nil
  local uiHost = opts.uiHost
  if not uiHost then
    uiBridge = make_se_ui_host(e, rootNode, clientHost, sessionConns, opts, isStudio)
    uiHost = uiBridge.uiHost
  end
  if opts.sendIntent then
    uiHost.send_intent = opts.sendIntent
  end

  local fxPlayer = nil
  if opts.fxHost or (e and e.game) then
    fxPlayer = FxPlayer.new(opts.fxHost or FxPlayer.create_se_host(e, clientHost))
    local prevCombatFx = uiHost.on_combat_fx
    uiHost.on_combat_fx = function(ev)
      if prevCombatFx then
        prevCombatFx(ev)
      end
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
    track_conn(sessionConns, opts.bindUseItem(useItemFn))
    if isStudio and gmView and e.game and e.Enums and e.Enums.KeyCode and e.Enums.KeyCode.G ~= nil then
      local uis = get_service_safe(e.game, "UserInputService")
      if uis and uis.InputBegan and uis.InputBegan.Connect then
        track_conn(sessionConns, uis.InputBegan:Connect(function(inputObj, processed)
          if not processed and isStudio and inputObj and inputObj.KeyCode == e.Enums.KeyCode.G then
            gmView:ToggleExpanded()
          end
        end))
      end
    end
  elseif e.game and e.Enums and e.Enums.KeyCode then
    local uis = get_service_safe(e.game, "UserInputService")
    if uis and uis.InputBegan and uis.InputBegan.Connect then
      track_conn(sessionConns, uis.InputBegan:Connect(function(inputObj, processed)
        if not processed and inputObj and inputObj.KeyCode == e.Enums.KeyCode.E then
          useItemFn()
        elseif not processed and isStudio and gmView and e.Enums.KeyCode.G ~= nil and inputObj and inputObj.KeyCode == e.Enums.KeyCode.G then
          gmView:ToggleExpanded()
        end
      end))
    end
  end

  local bindRemoteFn = opts.bindRemoteEvents
  if not bindRemoteFn and e.RemoteEvent then
    bindRemoteFn = function(onState, onFx)
      local stateEv = e.RemoteEvent.New(Config.EVENTS.STATE)
      if stateEv and stateEv.OnClientEvent and stateEv.OnClientEvent.Connect then
        track_conn(sessionConns, stateEv.OnClientEvent:Connect(onState))
      end
      local fxEv = e.RemoteEvent.New(Config.EVENTS.FX)
      if fxEv and fxEv.OnClientEvent and fxEv.OnClientEvent.Connect then
        track_conn(sessionConns, fxEv.OnClientEvent:Connect(onFx))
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
        hud:on_state_message(payload)
      end,
      function(payload) hud:on_fx_message(payload) end
    )
    track_remote_result(sessionConns, remoteRes)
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
  track_conn(sessionConns, frameConn)

  renderer.destroy = function()
    Init.Destroy()
  end
  if uiBridge and uiBridge.views then
    renderer.views = uiBridge.views
  end
  renderer.uiMode = uiBridge and uiBridge.mode or "custom"

  _activeSession = {
    rootNode = rootNode,
    envGame = e and e.game or nil,
    clientHost = opts.clientHost,
    ownedClientHost = ownsClientHost and clientHost or nil,
    usesDefaultClientHost = (opts.clientHost == nil),
    uiHostArg = opts.uiHost,
    isStudio = isStudio,
    conns = sessionConns,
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
  disconnect_all(session.conns)
  if session.ownedClientHost and session.ownedClientHost.destroy then
    pcall(session.ownedClientHost.destroy)
  end
  if session.fxPlayer and session.fxPlayer.destroy then
    session.fxPlayer:destroy()
  end
  if session.uiBridge and session.uiBridge.destroy then
    session.uiBridge.destroy()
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
