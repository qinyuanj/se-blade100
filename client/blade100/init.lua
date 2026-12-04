-- 客户端装配与 SE 引擎渲染入口
local Config = require("common.blade100.config")
local Protocol = require("common.blade100.protocol")
local BladeRenderer = require("client.blade100.blade_renderer")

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

local function level_color3(level)
  if not Color3 then
    return nil
  end
  if level >= 8 then
    return Color3.FromRGB(255, 80, 80)
  elseif level >= 5 then
    return Color3.FromRGB(190, 90, 255)
  elseif level >= 3 then
    return Color3.FromRGB(70, 180, 255)
  end
  return Color3.FromRGB(220, 235, 255)
end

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

  local host = {}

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
    unit.Scale = Vector3.New(
      Config.BLADE_RENDER_THICKNESS,
      Config.BLADE_RENDER_HEIGHT,
      spec.length / Config.BLADE_BASE_RENDER_LENGTH
    )
    local col = level_color3(spec.level)
    if col then
      unit.ModelColor1 = col
    end
    local mid = Vector3.New(spec.midX, spec.midY, spec.midZ)
    local dir = Vector3.New(spec.dirX, 0, spec.dirZ)
    unit:PivotTo(CFrame.LookAlong(mid, dir))
  end

  function host.hide_blade_unit(unit)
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

  return host
end

local function disable_native_actions(disableFn)
  disableFn("RollButton")
  disableFn("RushButton")
  disableFn("LiftButton")
end

---启动客户端渲染与原生动作按钮隐藏（支持注入假宿主用于离线验证）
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

  local bindFn = opts.bindFrameUpdate
  if not bindFn then
    local RunService = game:GetService("RunService")
    bindFn = function(fn)
      RunService.FrameUpdate:Connect(fn)
    end
  end
  bindFn(function()
    renderer:on_frame()
  end)

  return renderer
end

return Init
