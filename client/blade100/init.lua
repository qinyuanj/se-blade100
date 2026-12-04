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

local function read_character_attrs(char)
  local attrs = {}
  for _, key in ipairs(ATTR_KEYS) do
    attrs[key] = char:GetAttribute(key)
  end
  return attrs
end

local function make_se_client_host()
  local World = game:GetService("World")
  local Players = game:GetService("Players")
  local CameraService = game:GetService("CameraService")

  local localPlayer = Players and Players.LocalPlayer
  local host = {
    localUserId = localPlayer and localPlayer.UserId or nil,
  }

  function host.get_server_time()
    return World:GetServerTime()
  end

  function host.get_local_position()
    local localPlayer = Players.LocalPlayer
    local char = localPlayer and localPlayer.Character
    if not char then
      return nil
    end
    local pos = char:GetPosition()
    return pos.x, pos.y, pos.z
  end

  function host.get_player_render_inputs()
    local list = {}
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
    if Config.BLADE_RENDER_MESH_ID then
      props.RenderMeshId = Config.BLADE_RENDER_MESH_ID
    end
    return World:CreateUnit("RenderUnit", props)
  end

  function host.update_blade_unit(unit, spec)
    unit.ModelVisible = true
    local thick = Config.BLADE_RENDER_THICKNESS * (spec.thicknessScale or 1.0)
    unit.Scale = Vector3.New(
      thick,
      Config.BLADE_RENDER_HEIGHT,
      spec.length / Config.BLADE_BASE_RENDER_LENGTH
    )
    if Color3 and spec.color then
      unit.ModelColor1 = Color3.FromRGB(spec.color.r, spec.color.g, spec.color.b)
    end
    local mid = Vector3.New(spec.midX, spec.midY, spec.midZ)
    local dir = Vector3.New(spec.dirX, 0, spec.dirZ)
    unit:PivotTo(CFrame.LookAlong(mid, dir))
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
    unit.Scale = Vector3.New(spec.scale, spec.scale, spec.scale)
    if Color3 and spec.color then
      unit.ModelColor1 = Color3.FromRGB(spec.color.r, spec.color.g, spec.color.b)
    end
    unit:PivotTo(CFrame.New(Vector3.New(spec.x, spec.y, spec.z)))
  end

  function host.hide_held_unit(unit)
    unit.ModelVisible = false
  end

  function host.apply_fresnel(userId, mode)
    local player = Players:GetPlayerByUserId(userId)
    local char = player and player.Character
    if not char then
      return
    end
    local spec = Protocol.fresnel_spec(mode)
    char:EnableFresnelEffect(
      spec.scale,
      Color.New(spec.color.r, spec.color.g, spec.color.b, spec.color.a),
      spec.intensity
    )
  end

  function host.get_leader_view_params(leaderInfo)
    if not CameraService or not CameraService.WorldToScreenPoint or not Vector3 or not leaderInfo then
      return nil
    end
    local lp = Players and Players.LocalPlayer
    local sp, _ = CameraService:WorldToScreenPoint(Vector3.New(leaderInfo.x, leaderInfo.y or 2.0, leaderInfo.z))
    if not sp then
      return nil
    end
    return {
      localUserId = lp and lp.UserId or host.localUserId,
      screenPoint = { x = sp.x, y = sp.y, z = sp.z },
    }
  end

  return host
end

local function make_se_ui_host()
  if not game then
    return {}
  end
  local Players = game:GetService("Players")
  local localPlayer = Players and Players.LocalPlayer
  local intentEvent = RemoteEvent and RemoteEvent.New(Config.EVENTS.INTENT) or nil
  return {
    localUserId = localPlayer and localPlayer.UserId or nil,
    show_tips = function(msg, duration)
      local lp = Players and Players.LocalPlayer
      local pg = lp and lp.PlayerGui
      local sg = pg and pg.ScreenGui
      if sg and sg.ShowTips then
        sg:ShowTips(msg, duration)
      end
    end,
    update_respawn_ui = function(state)
      local lp = Players and Players.LocalPlayer
      local pg = lp and lp.PlayerGui
      local em = pg and pg.EuiManager
      local root = em and em.GetRootNode and em:GetRootNode()
      local panel = root and root.FindFirstChild and root:FindFirstChild("Blade100_RespawnPanel", true)
      if not panel then
        return
      end
      panel.Visible = state.visible == true
      local cdLabel = panel:FindFirstChild("CountdownLabel", true)
      if cdLabel then
        cdLabel.Text = state.isPaused
          and string.format("支付中暂停 (%ds)", math.ceil(state.pauseRemain or 0))
          or string.format("复活倒计时: %ds", state.displaySeconds or 0)
      end
      if state.shopItems then
        for _, item in ipairs(state.shopItems) do
          local btn = panel:FindFirstChild("ShopItem_" .. tostring(item.goodsId), true)
          if btn then
            if btn.SetEnabled then
              btn:SetEnabled(not item.disabled)
            end
            if btn.Enabled ~= nil then
              btn.Enabled = not item.disabled
            end
          end
        end
      end
    end,
    prompt_goods = function(goodsId)
      local cs = game:GetService("CommodityService")
      local lp = Players and Players.LocalPlayer
      if cs and lp and cs.ShowGoodsPurchasePanel then
        cs:ShowGoodsPurchasePanel(lp, goodsId, 0)
      end
    end,
    update_leader_arrow = function(spec)
      local lp = Players and Players.LocalPlayer
      local pg = lp and lp.PlayerGui
      local em = pg and pg.EuiManager
      local root = em and em.GetRootNode and em:GetRootNode()
      local arrow = root and root.FindFirstChild and root:FindFirstChild("Blade100_LeaderArrow", true)
      if not arrow then
        return
      end
      arrow.Visible = spec.visible == true
      if arrow.Rotation ~= nil then
        arrow.Rotation = spec.screenAngleDeg or 0
      end
    end,
    update_leaderboards = function(boardState)
      local lp = Players and Players.LocalPlayer
      local pg = lp and lp.PlayerGui
      local em = pg and pg.EuiManager
      local root = em and em.GetRootNode and em:GetRootNode()
      local panel = root and root.FindFirstChild and root:FindFirstChild("Blade100_LeaderboardPanel", true)
      if not panel or not boardState then
        return
      end
      local topLabel = panel:FindFirstChild("LeaderNameLabel", true)
      if topLabel then
        topLabel.Text = boardState.leader and boardState.leader.name or "暂无榜首"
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
end

local function disable_native_actions(disableFn)
  disableFn("RollButton")
  disableFn("RushButton")
  disableFn("LiftButton")
end

---启动客户端渲染、HUD 控制与原生动作按钮隐藏（支持注入假宿主用于离线验证）
function Init.start(opts)
  opts = opts or {}

  local disableFn = opts.disableCoreGui
  if not disableFn then
    local StarterGui = game:GetService("StarterGui")
    disableFn = function(name)
      StarterGui:SetCoreGuiEnabled(Enums.CoreGuiType[name], false)
    end
  end
  disable_native_actions(disableFn)

  local clientHost = opts.clientHost or make_se_client_host()
  local renderer = BladeRenderer.new(clientHost)
  local uiHost = opts.uiHost or make_se_ui_host()
  if opts.sendIntent and not uiHost.send_intent then
    uiHost.send_intent = opts.sendIntent
  end
  local hud = HudController.new(uiHost)
  renderer.hud = hud

  local useItemFn = function(dir)
    return hud:request_use_held_item(dir)
  end
  if opts.bindUseItem then
    opts.bindUseItem(useItemFn)
  elseif game and Enums and Enums.KeyCode then
    local uis = game:GetService("UserInputService")
    if uis and uis.InputBegan then
      uis.InputBegan:Connect(function(inputObj, processed)
        if not processed and inputObj and inputObj.KeyCode == Enums.KeyCode.E then
          useItemFn()
        end
      end)
    end
  end

  local bindRemoteFn = opts.bindRemoteEvents
  if not bindRemoteFn and RemoteEvent then
    bindRemoteFn = function(onState, onFx)
      RemoteEvent.New(Config.EVENTS.STATE).OnClientEvent:Connect(onState)
      RemoteEvent.New(Config.EVENTS.FX).OnClientEvent:Connect(onFx)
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
    local RunService = game:GetService("RunService")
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
