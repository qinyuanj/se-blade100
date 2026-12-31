local floor = math.floor
local ceil = math.ceil
local abs = math.abs
local max = math.max
local min = math.min

local DEFAULT_FONT_MICRO = 20
local DEFAULT_FONT_BODY = 26

local EuiPrimitives = {}

EuiPrimitives.DEFAULT_FONT_MICRO = DEFAULT_FONT_MICRO
EuiPrimitives.DEFAULT_FONT_BODY = DEFAULT_FONT_BODY

local function resolve_api(api)
  return {
    Vector2 = (api and api.Vector2) or _G.Vector2,
    Vector3 = (api and api.Vector3) or _G.Vector3,
    Vector4 = (api and api.Vector4) or _G.Vector4,
    Color   = (api and api.Color)   or _G.Color,
    Enums   = (api and api.Enums)   or _G.Enums,
  }
end

local function to_vec2(resolved, x, y)
  if resolved.Vector2 and resolved.Vector2.New then
    return resolved.Vector2.New(x, y)
  end
  return { x = x, y = y }
end

local function to_vec4(resolved, v)
  if v == nil then
    return nil
  end
  if resolved.Vector4 and resolved.Vector4.New then
    if type(v) == "table" and v._euiKind == "Vector4" then
      return resolved.Vector4.New(v.top, v.bottom, v.left, v.right)
    end
  end
  return v
end

local function to_color(resolved, c)
  if c == nil then
    return nil
  end
  if type(c) == "table" then
    if c._euiKind == "Color" then
      if resolved.Color and resolved.Color.New then
        return resolved.Color.New(c.r, c.g, c.b, c.a)
      end
      return c
    end
    if c[1] ~= nil then
      local r = c[1] or 255
      local g = c[2] or 255
      local b = c[3] or 255
      local a = c[4] ~= nil and c[4] or 255
      if resolved.Color and resolved.Color.New then
        return resolved.Color.New(r, g, b, a)
      end
      return { r = r, g = g, b = b, a = a, _euiKind = "Color" }
    end
  end
  return c
end

EuiPrimitives.resolve_api = resolve_api
EuiPrimitives.to_vec2     = to_vec2
EuiPrimitives.to_vec4     = to_vec4
EuiPrimitives.to_color    = to_color

function EuiPrimitives.is_object_like(v)
  local t = type(v)
  return t == "table" or (t ~= "nil" and t ~= "boolean" and t ~= "number" and t ~= "string" and t ~= "function" and t ~= "thread")
end

function EuiPrimitives.is_finite_number(v)
  return type(v) == "number" and v == v and v > -math.huge and v < math.huge
end

function EuiPrimitives.clamp(val, minVal, maxVal)
  if val < minVal then
    return minVal
  end
  if val > maxVal then
    return maxVal
  end
  return val
end

function EuiPrimitives.to_int(v, defaultVal)
  local n = tonumber(v)
  if not EuiPrimitives.is_finite_number(n) then
    return defaultVal or 0
  end
  return floor(n)
end

function EuiPrimitives.to_trunc_int(v)
  local n = tonumber(v)
  if not EuiPrimitives.is_finite_number(n) then
    return 0
  end
  if n >= 0 then
    return floor(n)
  end
  return ceil(n)
end

function EuiPrimitives.to_round_int(v, defaultVal)
  local n = tonumber(v)
  if not EuiPrimitives.is_finite_number(n) then
    return defaultVal or 0
  end
  return floor(n + 0.5)
end

function EuiPrimitives.to_finite(v, defaultVal)
  local n = tonumber(v)
  if not EuiPrimitives.is_finite_number(n) then
    return defaultVal or 0
  end
  return n
end

function EuiPrimitives.ids_match(a, b)
  if a == nil or b == nil then
    return false
  end
  if a == b then
    return true
  end
  return type(a) ~= type(b) and tostring(a) == tostring(b)
end

function EuiPrimitives.build_api(ctx)
  local raw = {
    Vector2 = (ctx and ctx.api and ctx.api.Vector2) or (ctx and ctx.Vector2) or _G.Vector2,
    Vector3 = (ctx and ctx.api and ctx.api.Vector3) or (ctx and ctx.Vector3) or _G.Vector3,
    Vector4 = (ctx and ctx.api and ctx.api.Vector4) or (ctx and ctx.Vector4) or _G.Vector4,
    Color   = (ctx and ctx.api and ctx.api.Color)   or (ctx and ctx.Color)   or _G.Color,
    Enums   = (ctx and ctx.api and ctx.api.Enums)   or (ctx and ctx.Enums)   or _G.Enums,
  }
  return resolve_api(raw)
end

function EuiPrimitives.resolve_resolution(ctx, euiManager)
  local em = euiManager or (ctx and ctx.euiManager)
  if em and em.GetDeviceResolution then
    local ok, res = pcall(em.GetDeviceResolution, em)
    if ok and res then
      local okDim, w, h = pcall(function()
        return res.x or res.X, res.y or res.Y
      end)
      if okDim and type(w) == "number" and type(h) == "number" and w > 0 and h > 0 then
        return w, h
      end
    end
  end
  if ctx and type(ctx.sw) == "number" and type(ctx.sh) == "number" and ctx.sw > 0 and ctx.sh > 0 then
    return ctx.sw, ctx.sh
  end
  return nil, nil
end

function EuiPrimitives.resolve_runtime(ctx)
  ctx = ctx or {}
  local g = _G.game
  local world = ctx.world
  if not world and g and g.GetService then
    local ok, w = pcall(g.GetService, g, "World")
    if ok then
      world = w
    end
  end

  local euiManager = ctx.euiManager
  local rootNode = ctx.rootNode
  if (not euiManager or not rootNode) and g and g.GetService then
    local okP, players = pcall(g.GetService, g, "Players")
    local lp = okP and players and players.LocalPlayer or nil
    local pg = lp and lp.PlayerGui or nil
    if pg then
      euiManager = euiManager or pg.EuiManager
      if not rootNode and euiManager and euiManager.GetRootNode then
        local okR, rn = pcall(euiManager.GetRootNode, euiManager)
        if okR then
          rootNode = rn
        end
      end
    end
  end

  local sw, sh = EuiPrimitives.resolve_resolution(ctx, euiManager)
  if not sw or not sh then
    if g and g.GetService then
      local okC, cs = pcall(g.GetService, g, "CameraService")
      if okC and cs then
        local okV, vs = pcall(function()
          return cs.ViewportSize
        end)
        if okV and vs then
          local vx = vs.x or vs.X
          local vy = vs.y or vs.Y
          if type(vx) == "number" and type(vy) == "number" and vx > 0 and vy > 0 then
            sw, sh = vx, vy
          end
        end
      end
    end
  end
  if not sw or not sh then
    sw, sh = 1280, 720
  end

  local api = EuiPrimitives.build_api(ctx)
  return world, rootNode, euiManager, sw, sh, api
end

function EuiPrimitives.scaled_font(basePx, scale, minPx)
  local s = scale or 1.0
  local effBase = max(DEFAULT_FONT_MICRO, basePx or DEFAULT_FONT_BODY)
  local v = floor(effBase * s + 0.5)
  local floorPx = max(minPx or 12, floor(DEFAULT_FONT_MICRO * s + 0.5))
  if v < floorPx then
    return floorPx
  end
  return v
end

function EuiPrimitives.compact_font(basePx, scale, minPx)
  local s = scale or 1.0
  local base = EuiPrimitives.is_finite_number(basePx) and basePx or DEFAULT_FONT_MICRO
  local floorPx = EuiPrimitives.is_finite_number(minPx) and minPx or 10
  return max(floorPx, floor(base * s + 0.5))
end

function EuiPrimitives.fit_font(baseFs, boxH, ratio, minPx)
  local target = EuiPrimitives.is_finite_number(baseFs) and baseFs or DEFAULT_FONT_BODY
  if not EuiPrimitives.is_finite_number(boxH) or boxH <= 0 then
    return max(1, floor(target + 0.5))
  end
  local r = (EuiPrimitives.is_finite_number(ratio) and ratio > 0) and ratio or 0.92
  local floorPx = (EuiPrimitives.is_finite_number(minPx) and minPx > 0) and minPx or 8
  local maxFs = max(floorPx, floor(boxH * r))
  return min(target, maxFs)
end

local function estimate_text_units(text)
  local units = 0
  local i = 1
  local n = #text
  while i <= n do
    local b = string.byte(text, i)
    if b >= 240 then
      units = units + 1.0
      i = i + 4
    elseif b >= 224 then
      units = units + 1.0
      i = i + 3
    elseif b >= 192 then
      units = units + 0.85
      i = i + 2
    elseif b == 37 then
      units = units + 0.95
      i = i + 1
    else
      units = units + 0.60
      i = i + 1
    end
  end
  return units
end

function EuiPrimitives.estimate_text_width(text, fontSize)
  local str = type(text) == "string" and text or ""
  local fs = EuiPrimitives.is_finite_number(fontSize) and fontSize or 0
  return estimate_text_units(str) * fs
end

function EuiPrimitives.bind_conn(conns, signal, fn)
  if signal and signal.Connect then
    local conn = signal:Connect(fn)
    if conn and conns then
      conns[#conns + 1] = conn
    end
    return conn
  end
  return nil
end

function EuiPrimitives.append_conns(dst, src)
  if not dst or not src then
    return
  end
  for i = 1, #src do
    dst[#dst + 1] = src[i]
  end
end

function EuiPrimitives.disconnect_all(conns)
  if not conns then
    return
  end
  for i = #conns, 1, -1 do
    local c = conns[i]
    conns[i] = nil
    if c ~= nil then
      if EuiPrimitives.is_object_like(c) then
        local okGet, discFn = pcall(function()
          return c.Disconnect or c.disconnect
        end)
        if okGet and discFn then
          pcall(discFn, c)
        end
      elseif type(c) == "function" then
        pcall(c)
      end
    end
  end
end

function EuiPrimitives.color_key(c)
  if type(c) == "table" then
    if c.r ~= nil then
      return EuiPrimitives.to_int(c.r, 0) * 16777216
        + EuiPrimitives.to_int(c.g, 0) * 65536
        + EuiPrimitives.to_int(c.b, 0) * 256
        + EuiPrimitives.to_int(c.a, 255)
    elseif c[1] ~= nil then
      return EuiPrimitives.to_int(c[1], 0) * 16777216
        + EuiPrimitives.to_int(c[2], 0) * 65536
        + EuiPrimitives.to_int(c[3], 0) * 256
        + EuiPrimitives.to_int(c[4], 255)
    end
  end
  return tostring(c)
end

function EuiPrimitives.set_dirty(cache, key, val, node, prop)
  if cache[key] == val then
    return false
  end
  cache[key] = val
  if node then
    node[prop] = val
  end
  return true
end

function EuiPrimitives.set_dirty_color(cache, key, colorVal, tag, node, prop, api)
  if cache[key] == tag then
    return false
  end
  cache[key] = tag
  if node then
    node[prop] = to_color(api or resolve_api(nil), colorVal)
  end
  return true
end

function EuiPrimitives.set_visible(cache, key, node, visible)
  local v = (visible == true)
  if node and cache[key] ~= v then
    cache[key] = v
    node.Visible = v
  end
end

-- SE 部分节点（EUIButton/EUIImage/EUITextLabel 等）在 CreateUnit 参数表中忽略 TouchEnabled，
-- 统一封装创建后在最后显式写回触摸开关，避免暗幕/纯展示底框意外吞触摸。
function EuiPrimitives.create_unit(world, className, desc)
  local node = world:CreateUnit(className, desc)
  if node ~= nil and desc ~= nil then
    if desc.TouchEnabled ~= nil then
      node.TouchEnabled = (desc.TouchEnabled == true)
    end
    if desc.SwallowTouchEnabled ~= nil then
      node.SwallowTouchEnabled = (desc.SwallowTouchEnabled == true)
    end
  end
  return node
end

function EuiPrimitives.set_disabled(cache, key, node, disabled)
  local v = (disabled == true)
  if node and cache[key] ~= v then
    cache[key] = v
    -- SE EUIButton 在 Disabled=true 时会清空 TouchEnabled，需重新赋值保持原触摸开关
    local okTouch, prevTouch = pcall(function() return node.TouchEnabled end)
    node.Disabled = v
    if okTouch and prevTouch == true and node.TouchEnabled ~= true then
      node.TouchEnabled = true
    end
  end
end

function EuiPrimitives.set_text(cache, key, node, text)
  local s = text ~= nil and tostring(text) or ""
  if node and cache[key] ~= s then
    cache[key] = s
    node.Text = s
  end
end

function EuiPrimitives.set_image(cache, key, node, uri)
  local s = uri ~= nil and tostring(uri) or ""
  if node and cache[key] ~= s then
    cache[key] = s
    node.Image = s
  end
end

function EuiPrimitives.set_color(cache, key, node, c, api, propName)
  if not node or c == nil then
    return
  end
  local tag = EuiPrimitives.color_key(c)
  if cache[key] ~= tag then
    cache[key] = tag
    node[propName or "Color"] = to_color(api or resolve_api(nil), c)
  end
end

function EuiPrimitives.set_opacity(cache, key, node, opacity)
  if not node or not EuiPrimitives.is_finite_number(opacity) then
    return
  end
  local prev = cache[key]
  if prev == nil or abs(opacity - prev) > 0.01 or (opacity == 0 and prev ~= 0) or (opacity == 1 and prev ~= 1) then
    cache[key] = opacity
    node.Opacity = opacity
  end
end

function EuiPrimitives.set_percent(cache, key, node, pct)
  if not node or not EuiPrimitives.is_finite_number(pct) then
    return
  end
  local clamped = max(0, min(100, pct))
  local prev = cache[key]
  local boundaryDiff = prev == nil
    or ((clamped <= 0) ~= (prev <= 0))
    or ((clamped >= 100) ~= (prev >= 100))
  if boundaryDiff or abs(clamped - prev) >= 0.5 or floor(clamped) ~= floor(prev) then
    cache[key] = clamped
    node.Percent = clamped
  end
end

function EuiPrimitives.set_ghost_percent(cache, key, node, pct, forceExact)
  if not node or not EuiPrimitives.is_finite_number(pct) then
    return
  end
  local clamped = max(0, min(100, pct))
  local targetVal = forceExact and clamped or (floor(clamped * 10 + 0.5) * 0.1)
  local prev = cache[key]
  local boundaryDiff = prev == nil
    or ((clamped <= 0) ~= (prev <= 0))
    or ((clamped >= 100) ~= (prev >= 100))
  if boundaryDiff or (forceExact and abs(clamped - prev) > 1e-6) or abs(targetVal - prev) >= 0.1 then
    cache[key] = targetVal
    node.Percent = targetVal
  end
end

function EuiPrimitives.set_position(cache, key, node, x, y, api, threshold)
  if not node or not EuiPrimitives.is_finite_number(x) or not EuiPrimitives.is_finite_number(y) then
    return false
  end
  local eps = threshold or 1
  local prev = (cache and key) and cache[key] or nil
  if not prev then
    if cache and key then
      cache[key] = { x = x, y = y }
    end
    node.Position = to_vec2(api or resolve_api(nil), x, y)
    return true
  elseif abs(x - prev.x) > eps or abs(y - prev.y) > eps then
    prev.x = x
    prev.y = y
    node.Position = to_vec2(api or resolve_api(nil), x, y)
    return true
  end
  return false
end

function EuiPrimitives.set_rotation(cache, key, node, deg)
  if not node or not EuiPrimitives.is_finite_number(deg) then
    return
  end
  local prev = cache[key]
  if prev == nil or abs(deg - prev) > 0.5 then
    cache[key] = deg
    node.Rotation = deg
  end
end

function EuiPrimitives.set_size(cache, key, node, w, h, api)
  if not node or not EuiPrimitives.is_finite_number(w) or not EuiPrimitives.is_finite_number(h) then
    return false
  end
  if w < 0 or h < 0 then
    return false
  end
  local prev = (cache and key) and cache[key] or nil
  if not prev then
    if cache and key then
      cache[key] = { w = w, h = h }
    end
    node.Size = to_vec2(api or resolve_api(nil), w, h)
    return true
  elseif abs(w - prev.w) > 0.5 or abs(h - prev.h) > 0.5 then
    prev.w = w
    prev.h = h
    node.Size = to_vec2(api or resolve_api(nil), w, h)
    return true
  end
  return false
end

function EuiPrimitives.set_font_size(cache, key, node, size)
  if not node or not EuiPrimitives.is_finite_number(size) or size <= 0 then
    return false
  end
  local rounded = max(1, floor(size + 0.5))
  if not (cache and key) or cache[key] ~= rounded then
    if cache and key then
      cache[key] = rounded
    end
    node.FontSize = rounded
    return true
  end
  return false
end

function EuiPrimitives.set_rect(cache, keyPrefix, node, x, y, w, h, api)
  if not node then
    return false
  end
  local resolved = api or resolve_api(nil)
  local posKey = (cache and keyPrefix) and (keyPrefix .. "_pos") or nil
  local szKey = (cache and keyPrefix) and (keyPrefix .. "_sz") or nil
  local posChanged = EuiPrimitives.set_position(cache, posKey, node, x, y, resolved, 0.5)
  local szChanged = EuiPrimitives.set_size(cache, szKey, node, w, h, resolved)
  return posChanged or szChanged
end

function EuiPrimitives.relayout_label(cache, keyPrefix, label, x, y, w, h, fontSize, api)
  if not label then
    return false
  end
  local resolved = api or resolve_api(nil)
  local rectChanged = EuiPrimitives.set_rect(cache, keyPrefix, label, x, y, w, h, resolved)
  local fsKey = (cache and keyPrefix) and (keyPrefix .. "_fs") or nil
  local fontChanged = EuiPrimitives.set_font_size(cache, fsKey, label, fontSize)
  return rectChanged or fontChanged
end

function EuiPrimitives.relayout_color_btn(cache, keyPrefix, btnHandle, x, y, w, h, fontSize, api)
  if not btnHandle or not btnHandle.root then
    return false
  end
  local resolved = api or resolve_api(nil)
  local rootPrefix = keyPrefix and (keyPrefix .. "_root") or nil
  local changed = EuiPrimitives.set_rect(cache, rootPrefix, btnHandle.root, x, y, w, h, resolved)
  if btnHandle.label then
    local lblPrefix = keyPrefix and (keyPrefix .. "_lbl") or nil
    local lx = EuiPrimitives.is_finite_number(w) and (w * 0.5) or nil
    local ly = EuiPrimitives.is_finite_number(h) and (h * 0.5) or nil
    if EuiPrimitives.relayout_label(cache, lblPrefix, btnHandle.label, lx, ly, w, h, fontSize, resolved) then
      changed = true
    end
  end
  return changed
end

function EuiPrimitives.relayout_wood_slot(cache, keyPrefix, slot, x, y, size, api, iconScale)
  if not slot or not EuiPrimitives.is_finite_number(size) or size < 0 then
    return false
  end
  local resolved = api or resolve_api(nil)
  local half = size * 0.5
  local iconSz = size * (iconScale or 0.68)
  local c1 = EuiPrimitives.set_rect(cache, keyPrefix and (keyPrefix .. "_root") or nil, slot.root, x, y, size, size, resolved)
  local c2 = EuiPrimitives.set_rect(cache, keyPrefix and (keyPrefix .. "_border") or nil, slot.border, half, half, size, size, resolved)
  local c3 = EuiPrimitives.set_rect(cache, keyPrefix and (keyPrefix .. "_icon") or nil, slot.icon, half, half, iconSz, iconSz, resolved)
  return c1 or c2 or c3
end

return EuiPrimitives
