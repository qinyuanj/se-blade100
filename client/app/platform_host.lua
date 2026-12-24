local Config = require("common.kernel.api").Config

local PlatformHost = {}

local DEFAULT_VIEWPORT_W = 1280
local DEFAULT_VIEWPORT_H = 720

local function raw_index(obj, key)
  return obj[key]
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

function PlatformHost.get_env(rawEnv)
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

local function is_object_like(v)
  local t = type(v)
  return t == "table" or (t ~= "nil" and t ~= "boolean" and t ~= "number" and t ~= "string" and t ~= "function" and t ~= "thread")
end

function PlatformHost.get_world_service(e)
  return get_service_safe(e and e.game, "World")
end

function PlatformHost.get_local_user_id(e)
  local Players = get_service_safe(e and e.game, "Players")
  local lp = safe_get(Players, "LocalPlayer")
  return safe_get(lp, "UserId")
end

function PlatformHost.get_eui_manager(e)
  local Players = get_service_safe(e and e.game, "Players")
  local lp = safe_get(Players, "LocalPlayer")
  local pg = safe_get(lp, "PlayerGui")
  return safe_get(pg, "EuiManager")
end

function PlatformHost.get_eui_root(e)
  local em = PlatformHost.get_eui_manager(e)
  if not em or not em.GetRootNode then
    return nil
  end
  local ok, root = pcall(function()
    return em:GetRootNode()
  end)
  return ok and root or nil
end

function PlatformHost.poll_viewport_size(e)
  -- EggyUI 坐标系以 EuiManager:GetDeviceResolution()（即 EUI 逻辑画布尺寸）为准。
  local em = PlatformHost.get_eui_manager(e)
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

function PlatformHost.get_viewport_size(e)
  local w, h = PlatformHost.poll_viewport_size(e)
  if w and h then
    return w, h
  end
  return DEFAULT_VIEWPORT_W, DEFAULT_VIEWPORT_H
end

local function get_disconnect_fn(obj)
  return safe_get(obj, "Disconnect") or safe_get(obj, "disconnect")
end

function PlatformHost.collect_disconnectable_handles(res)
  if not is_object_like(res) then
    return nil
  end
  if get_disconnect_fn(res) then
    return { res }
  end
  if type(res) == "table" then
    local handles = {}
    for i = 1, #res do
      handles[i] = res[i]
    end
    return handles
  end
  return nil
end

function PlatformHost.disconnect_handle(conn)
  if conn == nil then
    return
  end
  if is_object_like(conn) then
    local discFn = get_disconnect_fn(conn)
    if discFn then
      pcall(discFn, conn)
    end
  elseif type(conn) == "function" then
    pcall(conn)
  end
end

function PlatformHost.make_disable_core_gui_fn(e)
  local StarterGui = get_service_safe(e and e.game, "StarterGui")
  return function(name)
    local ct = e and e.Enums and e.Enums.CoreGuiType and e.Enums.CoreGuiType[name]
    if ct ~= nil and StarterGui and StarterGui.SetCoreGuiEnabled then
      pcall(StarterGui.SetCoreGuiEnabled, StarterGui, ct, false)
    end
  end
end

function PlatformHost.get_input_began_signal(e)
  local uis = get_service_safe(e and e.game, "UserInputService")
  local sig = safe_get(uis, "InputBegan")
  if sig and safe_get(sig, "Connect") then
    return sig
  end
  return nil
end

function PlatformHost.make_bind_frame_update_fn(e)
  local RunService = get_service_safe(e and e.game, "RunService")
  return function(fn)
    if RunService and RunService.FrameUpdate and RunService.FrameUpdate.Connect then
      return RunService.FrameUpdate:Connect(fn)
    end
    return nil
  end
end

function PlatformHost.make_show_tips_fn(e)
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

function PlatformHost.prompt_goods(e, goodsId)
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

local CURRENCY_ENUM_KEYS = {
  { currency = "gold", enumKey = "GOLD" },
  { currency = "gallery", enumKey = "GALLERY" },
}

local GOODS_ID_FIELDS = {
  "ProductId",
  "RawId",
  "GoodsId",
  "Id",
}

local function extract_goods_quote(info, currencyType)
  if not is_object_like(info) or type(currencyType) ~= "table" then
    return nil
  end
  local price = safe_get(info, "Price")
  if type(price) ~= "table" then
    return nil
  end
  for i = 1, #CURRENCY_ENUM_KEYS do
    local entry = CURRENCY_ENUM_KEYS[i]
    local key = currencyType[entry.enumKey]
    local v = (key ~= nil) and price[key] or nil
    if is_finite_number(v) and v > 0 then
      return { amount = math.floor(v + 0.5), currency = entry.currency }
    end
  end
  return nil
end

local function find_goods_in_collection(all, goodsId)
  if type(all) ~= "table" then
    return nil
  end
  local direct = all[goodsId]
  if is_object_like(direct) then
    return direct
  end
  local targetStr = tostring(goodsId)
  for _, entry in ipairs(all) do
    if is_object_like(entry) then
      for i = 1, #GOODS_ID_FIELDS do
        local idVal = safe_get(entry, GOODS_ID_FIELDS[i])
        if idVal ~= nil and (idVal == goodsId or tostring(idVal) == targetStr) then
          return entry
        end
      end
    end
  end
  return nil
end

local QUOTE_MISS_BACKOFF_CALLS = 10

function PlatformHost.make_goods_quote_fn(e)
  local cache = {}
  local missBackoff = {}
  local currencyType = e and e.Enums and e.Enums.CurrencyType
  return function(goodsId)
    if goodsId == nil or goodsId == "" or type(currencyType) ~= "table" then
      return nil
    end
    local cached = cache[goodsId]
    if cached ~= nil then
      return cached
    end
    local remain = missBackoff[goodsId]
    if remain ~= nil and remain > 0 then
      missBackoff[goodsId] = remain - 1
      return nil
    end
    local g = e and e.game
    local cs = get_service_safe(g, "CommodityService")
    if not cs then
      missBackoff[goodsId] = QUOTE_MISS_BACKOFF_CALLS
      return nil
    end
    local quote = nil
    if cs.GetGoodsInfo then
      local ok, res = pcall(cs.GetGoodsInfo, cs, goodsId)
      if ok and is_object_like(res) then
        quote = extract_goods_quote(res, currencyType)
      end
    end
    if quote == nil and cs.GetGoods then
      local ok, all = pcall(cs.GetGoods, cs)
      if ok and type(all) == "table" then
        local entry = find_goods_in_collection(all, goodsId)
        if entry ~= nil then
          quote = extract_goods_quote(entry, currencyType)
        end
      end
    end
    if quote ~= nil then
      cache[goodsId] = quote
      missBackoff[goodsId] = nil
    else
      missBackoff[goodsId] = QUOTE_MISS_BACKOFF_CALLS
    end
    return quote
  end
end

function PlatformHost.resolve_is_studio(opts, e)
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

local function get_cloud_music_service(e)
  local g = e and e.game
  if not g or not g.GetService then
    return nil
  end
  local ok, svcOrErr = pcall(call_get_service, g, "CloudMusicService")
  if not ok then
    return nil, svcOrErr
  end
  return svcOrErr, nil
end

function PlatformHost.play_cloud_music(e, musicId, seekTime, volumeScale)
  local svc, getErr = get_cloud_music_service(e)
  if getErr ~= nil then
    return false, getErr
  end
  local playFn = svc and safe_get(svc, "PlayMusic")
  if not playFn then
    return nil
  end
  local ok, err = pcall(playFn, svc, musicId, seekTime, volumeScale)
  if not ok then
    return false, err
  end
  return true
end

function PlatformHost.resume_map_music(e)
  local svc, getErr = get_cloud_music_service(e)
  if getErr ~= nil then
    return false, getErr
  end
  local resumeFn = svc and safe_get(svc, "ResumeMapMusic")
  if not resumeFn then
    return true
  end
  local ok, err = pcall(resumeFn, svc)
  if not ok then
    return false, err
  end
  return true
end

return PlatformHost
