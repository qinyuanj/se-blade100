local Config = require("common.kernel.api").Config

local SePlatformHost = {}

local DEFAULT_VIEWPORT_W = 1280
local DEFAULT_VIEWPORT_H = 720

local function raw_index(obj, key)
  return obj[key]
end

local function raw_newindex(obj, key, val)
  obj[key] = val
end

local function call_get_service(g, name)
  return g:GetService(name)
end

local function is_finite_number(v)
  return type(v) == "number" and v == v and v > -math.huge and v < math.huge
end

local function read_xy_props(v)
  return v.x or v.X, v.y or v.Y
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

function SePlatformHost.get_env(rawEnv)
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

function SePlatformHost.safe_get(obj, key)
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

function SePlatformHost.safe_set(obj, key, val)
  if not obj then
    return false
  end
  return pcall(raw_newindex, obj, key, val)
end

function SePlatformHost.get_service_safe(g, name)
  if not g or not g.GetService then
    return nil
  end
  local ok, svc = pcall(call_get_service, g, name)
  if ok then
    return svc
  end
  return nil
end

local safe_get = SePlatformHost.safe_get
local get_service_safe = SePlatformHost.get_service_safe

function SePlatformHost.get_eui_manager(e)
  local Players = get_service_safe(e and e.game, "Players")
  local lp = safe_get(Players, "LocalPlayer")
  local pg = safe_get(lp, "PlayerGui")
  return safe_get(pg, "EuiManager")
end

function SePlatformHost.get_eui_root(e)
  local em = SePlatformHost.get_eui_manager(e)
  if not em or not em.GetRootNode then
    return nil
  end
  local ok, root = pcall(function()
    return em:GetRootNode()
  end)
  return ok and root or nil
end

function SePlatformHost.poll_viewport_size(e)
  -- EggyUI 坐标系以 EuiManager:GetDeviceResolution()（即 EUI 逻辑画布尺寸）为准；
  -- 仅在缺失或返回 nil 时回退 CameraService.ViewportSize 及 LiveCamera/MainCamera.ViewportSize。
  -- 若全部不可用或为非正/NaN/Inf，返回 nil, nil（不静默伪造 1280x720）。
  local em = SePlatformHost.get_eui_manager(e)
  if em and em.GetDeviceResolution then
    local okRes, res = pcall(call_get_device_resolution, em)
    if okRes and res ~= nil then
      return read_vec2_positive(res)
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

  return nil, nil
end

function SePlatformHost.get_viewport_size(e)
  local w, h = SePlatformHost.poll_viewport_size(e)
  if w and h then
    return w, h
  end
  return DEFAULT_VIEWPORT_W, DEFAULT_VIEWPORT_H
end

function SePlatformHost.is_object_like(v)
  local t = type(v)
  return t == "table" or (t ~= "nil" and t ~= "boolean" and t ~= "number" and t ~= "string" and t ~= "function" and t ~= "thread")
end

local is_object_like = SePlatformHost.is_object_like

function SePlatformHost.disconnect_handle(conn)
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

function SePlatformHost.make_show_tips_fn(e)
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

function SePlatformHost.prompt_goods(e, goodsId)
  local g = e and e.game
  local cs = get_service_safe(g, "CommodityService")
  local Players = get_service_safe(g, "Players")
  local lp = safe_get(Players, "LocalPlayer")
  if not cs or not lp then
    return
  end
  if cs.ShowGoodsDetailPanel then
    local ok = pcall(cs.ShowGoodsDetailPanel, cs, lp, goodsId)
    if ok then
      return
    end
  end
  if cs.ShowGoodsPurchasePanel then
    pcall(cs.ShowGoodsPurchasePanel, cs, lp, goodsId, Config.RESPAWN_PAUSE_MAX_SECONDS or 15)
  end
end

function SePlatformHost.resolve_is_studio(opts, e)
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

return SePlatformHost
