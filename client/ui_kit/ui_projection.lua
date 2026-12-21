-- 共享世界坐标 → UI 画布投影能力：同帧视口/设备分辨率快照、屏幕到画布换算兜底与镜头深度可见性判定。
local UiProjection = {}

local DEFAULT_VIEWPORT_W = 1280
local DEFAULT_VIEWPORT_H = 720
-- EggyAPI.lua CameraUnit.ClippingRange 的默认近远裁剪距离（米）。
local DEFAULT_NEAR_CLIP_METERS = 0.5
local DEFAULT_FAR_CLIP_METERS = 15000

local function is_finite_number(value)
  return type(value) == "number" and value == value and value > -math.huge and value < math.huge
end

local function is_positive_number(value)
  return is_finite_number(value) and value > 0
end

-- 沿用 #52 画布探针后的榜首箭头兜底：物理像素到 EUI 画布独立缩放 X/Y，翻转 Y。
local function screen_to_ui_fallback(sx, sy, uiW, uiH, vpW, vpH)
  if vpW and vpH then
    return sx * (uiW / vpW), (vpH - sy) * (uiH / vpH)
  end
  return sx, uiH - sy
end

-- opts:
--   read_viewport_size() -> vpW, vpH
--   read_ui_canvas_size() -> uiW, uiH, sampled（尺寸非法但设备 API 存在时 sampled 仍为 true）
--   read_clipping_range() -> near, far（可选）
--   world_to_screen(x, y, z, projectContext) -> sx, sy, depth, inScreen
--   convert_screen_to_ui(sx, sy) -> ux, uy（可选引擎路径）
function UiProjection.new(opts)
  opts = opts or {}
  local read_viewport_size = opts.read_viewport_size
  local read_ui_canvas_size = opts.read_ui_canvas_size
  local read_clipping_range = opts.read_clipping_range
  local world_to_screen = opts.world_to_screen
  local convert_screen_to_ui = opts.convert_screen_to_ui

  local projector = {}
  local scope_depth = 0
  local has_snapshot = false
  local snap_vpW, snap_vpH = nil, nil
  local snap_near, snap_far
  local snap_layoutW, snap_layoutH
  local snap_uiW, snap_uiH = DEFAULT_VIEWPORT_W, DEFAULT_VIEWPORT_H
  local last_deviceW, last_deviceH

  local function capture_resolution()
    local vpW, vpH
    if read_viewport_size then
      vpW, vpH = read_viewport_size()
    end
    if not is_positive_number(vpW) or not is_positive_number(vpH) then
      vpW, vpH = nil, nil
    end
    local uiW, uiH, sampled
    if read_ui_canvas_size then
      uiW, uiH, sampled = read_ui_canvas_size()
    end
    if is_positive_number(uiW) and is_positive_number(uiH) then
      last_deviceW, last_deviceH = uiW, uiH
      snap_layoutW, snap_layoutH = uiW, uiH
    elseif sampled then
      -- 无效的设备样本不能触发重排；投影兜底优先保留最近有效的设备尺寸。
      snap_layoutW, snap_layoutH = nil, nil
      uiW, uiH = last_deviceW or vpW, last_deviceH or vpH
    else
      snap_layoutW, snap_layoutH = vpW, vpH
      uiW, uiH = vpW, vpH
    end
    local near, far
    if read_clipping_range then
      near, far = read_clipping_range()
    end
    if not is_positive_number(near) or not is_positive_number(far) or near > far then
      near, far = DEFAULT_NEAR_CLIP_METERS, DEFAULT_FAR_CLIP_METERS
    end
    snap_uiW, snap_uiH = uiW or DEFAULT_VIEWPORT_W, uiH or DEFAULT_VIEWPORT_H
    snap_vpW, snap_vpH, snap_near, snap_far = vpW, vpH, near, far
    has_snapshot = true
  end

  function projector:begin_frame(deferSample)
    if scope_depth == 0 then
      has_snapshot = false
    end
    scope_depth = scope_depth + 1
    if not deferSample then
      if not has_snapshot then
        capture_resolution()
      end
      return snap_layoutW, snap_layoutH
    end
  end

  function projector:end_frame()
    if scope_depth > 0 then
      scope_depth = scope_depth - 1
    end
  end

  function projector:ui_canvas_size()
    return snap_uiW, snap_uiH
  end

  function projector:project(x, y, z, projectContext)
    if scope_depth == 0 or not has_snapshot then
      capture_resolution()
    end

    if not is_finite_number(x) or not is_finite_number(y) or not is_finite_number(z) then
      return nil, nil, nil, false
    end
    if not world_to_screen then
      return nil, nil, nil, false
    end
    local sx, sy, depth, inScreen = world_to_screen(x, y, z, projectContext)
    if not is_finite_number(sx) or not is_finite_number(sy) then
      return nil, nil, nil, false
    end

    local ux, uy = nil, nil
    if convert_screen_to_ui then
      local ok, cx, cy = pcall(convert_screen_to_ui, sx, sy)
      if ok and is_finite_number(cx) and is_finite_number(cy) then
        ux, uy = cx, cy
      end
    end
    if ux == nil then
      ux, uy = screen_to_ui_fallback(sx, sy, snap_uiW, snap_uiH, snap_vpW, snap_vpH)
    end
    if not is_finite_number(ux) or not is_finite_number(uy) then
      return nil, nil, nil, false
    end
    if inScreen == nil and snap_vpW and snap_vpH then
      inScreen = sx >= 0 and sx <= snap_vpW and sy >= 0 and sy <= snap_vpH
    end
    if not is_finite_number(depth) then
      depth = nil
    end

    -- 榜首追踪箭头仍需要不可见点的 xy 和带符号深度；缺深度时由榜首沿用旧默认值。
    return ux, uy, depth, inScreen ~= false and depth ~= nil and depth >= snap_near and depth <= snap_far
  end

  return projector
end

return UiProjection
