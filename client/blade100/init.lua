-- 客户端装配与 SE 引擎渲染入口
local Config = require("common.blade100.config")
local Protocol = require("common.blade100.protocol")
local BladeRenderer = require("client.blade100.blade_renderer")
local HudController = require("client.blade100.hud_controller")

local Init = {}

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

local function get_env(rawEnv)
  if rawEnv then
    return rawEnv
  end
  return {
    game = game,
    Vector2 = Vector2,
    Vector3 = Vector3,
    CFrame = CFrame,
    Color = Color,
    Color3 = Color3,
    Enums = Enums,
    RemoteEvent = RemoteEvent,
  }
end

local function read_character_attrs(char)
  local attrs = {}
  for _, key in ipairs(ATTR_KEYS) do
    attrs[key] = char:GetAttribute(key)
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

local function get_service_safe(g, name)
  if not g or not g.GetService then
    return nil
  end
  local ok, svc = pcall(function()
    return g:GetService(name)
  end)
  return ok and svc or nil
end

local function get_eui_root(e)
  local Players = get_service_safe(e and e.game, "Players")
  local lp = safe_get(Players, "LocalPlayer")
  local pg = safe_get(lp, "PlayerGui")
  local em = safe_get(pg, "EuiManager")
  if not em or not em.GetRootNode then
    return nil
  end
  local ok, root = pcall(function()
    return em:GetRootNode()
  end)
  return ok and root or nil
end

local function find_eui_node(root, name)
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

  local Players = get_service_safe(g, "Players")
  local lp = safe_get(Players, "LocalPlayer")
  local pg = safe_get(lp, "PlayerGui")
  local em = safe_get(pg, "EuiManager")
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

local function make_se_client_host(e)
  local g = e.game
  local World = get_service_safe(g, "World")
  local Players = get_service_safe(g, "Players")
  local CameraService = get_service_safe(g, "CameraService")

  local localPlayer = safe_get(Players, "LocalPlayer")
  local host = {
    localUserId = safe_get(localPlayer, "UserId"),
  }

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
    if not Players or not Players.GetPlayers then
      return list
    end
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
    return list
  end

  function host.create_blade_unit()
    local props = {
      ModelVisible = false,
      CastShadow = false,
    }
    if Config.BLADE_RENDER_MESH_ID and Config.BLADE_RENDER_MESH_ID ~= "" then
      props.RenderMeshId = Config.BLADE_RENDER_MESH_ID
    end
    return World:CreateUnit("RenderUnit", props)
  end

  function host.update_blade_unit(unit, spec)
    unit.ModelVisible = true
    local thick = Config.BLADE_RENDER_THICKNESS * (spec.thicknessScale or 1.0)
    unit.Scale = e.Vector3.New(
      thick,
      Config.BLADE_RENDER_HEIGHT,
      spec.length / Config.BLADE_BASE_RENDER_LENGTH
    )
    if e.Color3 and spec.color then
      unit.ModelColor1 = e.Color3.FromRGB(spec.color.r, spec.color.g, spec.color.b)
    end
    local mid = e.Vector3.New(spec.midX, spec.midY, spec.midZ)
    local dir = e.Vector3.New(spec.dirX, 0, spec.dirZ)
    unit:PivotTo(e.CFrame.LookAlong(mid, dir, e.Vector3.New(0, 1, 0)))
  end

  function host.hide_blade_unit(unit)
    unit.ModelVisible = false
  end

  function host.create_held_unit()
    return World:CreateUnit("RenderUnit", {
      ModelVisible = false,
      CastShadow = false,
    })
  end

  function host.update_held_unit(unit, spec)
    unit.ModelVisible = true
    unit.Scale = e.Vector3.New(spec.scale, spec.scale, spec.scale)
    if e.Color3 and spec.color then
      unit.ModelColor1 = e.Color3.FromRGB(spec.color.r, spec.color.g, spec.color.b)
    end
    unit:PivotTo(e.CFrame.New(e.Vector3.New(spec.x, spec.y, spec.z)))
  end

  function host.hide_held_unit(unit)
    unit.ModelVisible = false
  end

  function host.apply_fresnel(userId, mode)
    local player = Players and Players:GetPlayerByUserId(userId)
    local char = player and player.Character
    if not char then
      return
    end
    local spec = Protocol.fresnel_spec(mode)
    char:EnableFresnelEffect(
      spec.scale,
      e.Color.New(spec.color.r, spec.color.g, spec.color.b, spec.color.a),
      spec.intensity
    )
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

local function connect_button_once(boundMap, btn, handler)
  if not btn or boundMap[btn] then
    return
  end
  local sig = safe_get(btn, "OnClicked")
  if sig and sig.Connect then
    boundMap[btn] = true
    sig:Connect(handler)
  end
end

local function bind_eui_buttons(root, hud, useItemFn, boundMap)
  if not root or not hud then
    return
  end
  local useBtn = find_eui_node(root, "Blade100_UseItemButton")
    or find_eui_node(find_eui_node(root, "Blade100_HudPanel"), "UseItemButton")
  if useBtn and useItemFn then
    connect_button_once(boundMap, useBtn, function()
      useItemFn()
    end)
  end

  local respawnPanel = find_eui_node(root, "Blade100_RespawnPanel") or root
  for _, entry in ipairs(Config.SHOP_CATALOG) do
    local goodsId = entry.goodsId
    local btn = find_eui_node(respawnPanel, "ShopItem_" .. tostring(goodsId))
    if btn then
      connect_button_once(boundMap, btn, function()
        hud:request_buy_shop_item(goodsId)
      end)
    end
  end

  local cancelBtn = find_eui_node(respawnPanel, "CancelPaidRespawnButton")
  if cancelBtn then
    connect_button_once(boundMap, cancelBtn, function()
      hud:cancel_paid_respawn()
    end)
  end
end

local function make_se_ui_host(e)
  if not e or not e.game then
    return {}
  end
  local g = e.game
  local Players = get_service_safe(g, "Players")
  local localPlayer = safe_get(Players, "LocalPlayer")
  local intentEvent = e.RemoteEvent and e.RemoteEvent.New(Config.EVENTS.INTENT) or nil
  local boundMap = {}
  local uiRef = { hud = nil, useItemFn = nil }

  local uiHost = {
    localUserId = safe_get(localPlayer, "UserId"),
    _bind_controller = function(hud, useItemFn)
      uiRef.hud = hud
      uiRef.useItemFn = useItemFn
      bind_eui_buttons(get_eui_root(e), hud, useItemFn, boundMap)
    end,
    show_tips = function(msg, duration)
      local lp = safe_get(Players, "LocalPlayer")
      local pg = safe_get(lp, "PlayerGui")
      local sg = safe_get(pg, "ScreenGui")
      if sg and sg.ShowTips then
        sg:ShowTips(msg, duration)
      end
    end,
    update_hud = function(state)
      if not state then
        return
      end
      local root = get_eui_root(e)
      local panel = find_eui_node(root, "Blade100_HudPanel")
      if not panel then
        return
      end
      bind_eui_buttons(root, uiRef.hud, uiRef.useItemFn, boundMap)

      safe_set(find_eui_node(panel, "LevelLabel"), "Text", string.format("Lv.%d", state.bladeLevel or 1))
      safe_set(
        find_eui_node(panel, "BladeCountLabel"),
        "Text",
        string.format("刀数 %d/%d", state.aliveBladeCount or 0, state.bladeCount or 0)
      )
      safe_set(
        find_eui_node(panel, "HealthLabel"),
        "Text",
        string.format("HP %d/%d", math.ceil(state.health or 0), math.ceil(state.maxHealth or 100))
      )
      safe_set(find_eui_node(panel, "KillCountLabel"), "Text", string.format("击杀 %d", state.killCount or 0))
      safe_set(find_eui_node(panel, "SpeedLabel"), "Text", string.format("移速 %.1f", state.walkSpeed or 0))
      safe_set(find_eui_node(panel, "BladeLengthLabel"), "Text", string.format("刀长 %.1fm", state.bladeLength or 0))
      safe_set(
        find_eui_node(panel, "BladeSpeedLabel"),
        "Text",
        string.format("转速 %d°/s", math.floor((state.bladeSpeedDeg or 0) + 0.5))
      )
      local heldText = (state.heldItem and state.heldItem ~= "") and tostring(state.heldItem) or "无道具"
      safe_set(find_eui_node(panel, "HeldItemLabel"), "Text", heldText)

      local useBtn = find_eui_node(root, "Blade100_UseItemButton") or find_eui_node(panel, "UseItemButton")
      if useBtn then
        safe_set(useBtn, "Disabled", state.canUseHeldItem ~= true)
      end
    end,
    update_respawn_ui = function(state)
      local root = get_eui_root(e)
      local panel = find_eui_node(root, "Blade100_RespawnPanel")
      if not panel then
        return
      end
      bind_eui_buttons(root, uiRef.hud, uiRef.useItemFn, boundMap)
      safe_set(panel, "Visible", state.visible == true)
      local cdLabel = find_eui_node(panel, "CountdownLabel")
      if cdLabel then
        local txt = state.isPaused
          and string.format("支付中暂停 (%ds)", math.ceil(state.pauseRemain or 0))
          or string.format("复活倒计时: %ds", state.displaySeconds or 0)
        safe_set(cdLabel, "Text", txt)
      end
      if state.shopItems then
        for _, item in ipairs(state.shopItems) do
          local btn = find_eui_node(panel, "ShopItem_" .. tostring(item.goodsId))
          if btn then
            safe_set(btn, "Disabled", item.disabled == true)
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
      local arrow = find_eui_node(get_eui_root(e), "Blade100_LeaderArrow")
      if not arrow then
        return
      end
      local visible = spec.visible == true
      safe_set(arrow, "Visible", visible)
      safe_set(arrow, "Opacity", spec.alpha ~= nil and spec.alpha or (visible and 1.0 or 0.0))
      safe_set(arrow, "Rotation", spec.screenAngleDeg or 0)
      local edgeX, edgeY = spec.edgeX, spec.edgeY
      if edgeX == nil or edgeY == nil then
        local vw, vh = get_viewport_size(e)
        edgeX = vw * 0.5 + (spec.normX or 0) * math.max(1.0, vw * 0.5 - 48)
        edgeY = vh * 0.5 + (spec.normY or 0) * math.max(1.0, vh * 0.5 - 48)
      end
      safe_set(arrow, "Position", make_vec2(e, edgeX, edgeY))
    end,
    update_leaderboards = function(boardState)
      local panel = find_eui_node(get_eui_root(e), "Blade100_LeaderboardPanel")
      if not panel or not boardState then
        return
      end
      local topLabel = find_eui_node(panel, "LeaderNameLabel")
      if topLabel then
        safe_set(topLabel, "Text", boardState.leader and boardState.leader.name or "暂无榜首")
      end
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
  return uiHost
end

local function disable_native_actions(disableFn)
  disableFn("RollButton")
  disableFn("RushButton")
  disableFn("LiftButton")
end

---启动客户端渲染、HUD 控制与原生动作按钮隐藏（支持注入假宿主或 SE 环境用于离线验证）
function Init.start(opts)
  opts = opts or {}
  local e = get_env(opts.env)

  local disableFn = opts.disableCoreGui
  if not disableFn then
    local StarterGui = get_service_safe(e.game, "StarterGui")
    disableFn = function(name)
      if StarterGui and StarterGui.SetCoreGuiEnabled and e.Enums and e.Enums.CoreGuiType then
        StarterGui:SetCoreGuiEnabled(e.Enums.CoreGuiType[name], false)
      end
    end
  end
  disable_native_actions(disableFn)

  local clientHost = opts.clientHost or make_se_client_host(e)
  local renderer = BladeRenderer.new(clientHost)
  local uiHost = opts.uiHost or make_se_ui_host(e)
  if opts.sendIntent and not uiHost.send_intent then
    uiHost.send_intent = opts.sendIntent
  end
  local hud = HudController.new(uiHost)
  renderer.hud = hud

  local useItemFn = function(dir)
    return hud:request_use_held_item(dir)
  end
  if uiHost._bind_controller then
    uiHost._bind_controller(hud, useItemFn)
  end
  if opts.bindUseItem then
    opts.bindUseItem(useItemFn)
  elseif e.game and e.Enums and e.Enums.KeyCode then
    local uis = get_service_safe(e.game, "UserInputService")
    if uis and uis.InputBegan then
      uis.InputBegan:Connect(function(inputObj, processed)
        if not processed and inputObj and inputObj.KeyCode == e.Enums.KeyCode.E then
          useItemFn()
        end
      end)
    end
  end

  local bindRemoteFn = opts.bindRemoteEvents
  if not bindRemoteFn and e.RemoteEvent then
    bindRemoteFn = function(onState, onFx)
      e.RemoteEvent.New(Config.EVENTS.STATE).OnClientEvent:Connect(onState)
      e.RemoteEvent.New(Config.EVENTS.FX).OnClientEvent:Connect(onFx)
    end
  end
  if bindRemoteFn then
    bindRemoteFn(
      function(payload) hud:on_state_message(payload) end,
      function(payload) hud:on_fx_message(payload) end
    )
  end

  local bindFn = opts.bindFrameUpdate
  if not bindFn then
    local RunService = get_service_safe(e.game, "RunService")
    bindFn = function(fn)
      RunService.FrameUpdate:Connect(fn)
    end
  end
  bindFn(function()
    renderer:on_frame()
    if clientHost.get_server_time then
      hud:step_time(clientHost.get_server_time())
    end
  end)

  return renderer
end

return Init
