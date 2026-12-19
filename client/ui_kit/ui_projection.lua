-- 共享世界坐标 → UI 画布投影能力：同帧视口/设备分辨率快照、屏幕到画布换算兜底与镜头深度可见性判定。
local UiProjection = {}

local DEFAULT_VIEWPORT_W = 1280
local DEFAULT_VIEWPORT_H = 720

local function is_finite_number(value)
  return type(value) == "number" and value == value and value > -math.huge and value < math.huge
end

local function is_positive_number(value)
  return is_finite_number(value) and value > 0
end

function UiProjection.is_visible_depth(depth)
  return is_finite_number(depth) and depth > 0
end

-- 屏幕物理像素（左上原点，+Y 向下）→ EUI 逻辑画布（左下原点，+Y 向上）的等比缩放兜底。
function UiProjection.screen_to_ui_fallback(sx, sy, uiW, uiH, vpW, vpH)
  if vpW and vpH and vpW > 0 and vpH > 0 then
    return sx * (uiW / vpW), (vpH - sy) * (uiH / vpH)
  end
  return sx, uiH - sy
end

-- opts:
--   read_viewport_size() -> vpW, vpH
--   read_ui_canvas_size(vpW, vpH) -> uiW, uiH
--   world_to_screen(x, y, z) -> sx, sy, depth
--   convert_screen_to_ui(sx, sy) -> ux, uy（可选引擎路径）
function UiProjection.new(opts)
  opts = opts or {}
  local read_viewport_size = opts.read_viewport_size
  local read_ui_canvas_size = opts.read_ui_canvas_size
  local world_to_screen = opts.world_to_screen
  local convert_screen_to_ui = opts.convert_screen_to_ui

  local projector = {}
  local frame_active = false
  local snap_vpW, snap_vpH = nil, nil
  local snap_uiW, snap_uiH = DEFAULT_VIEWPORT_W, DEFAULT_VIEWPORT_H
  local last_uiW, last_uiH = DEFAULT_VIEWPORT_W, DEFAULT_VIEWPORT_H

  local function capture_resolution()
    local vpW, vpH = nil, nil
    if read_viewport_size then
      vpW, vpH = read_viewport_size()
    end
    local uiW, uiH = nil, nil
    if read_ui_canvas_size then
      uiW, uiH = read_ui_canvas_size(vpW, vpH)
    end
    if not is_positive_number(uiW) or not is_positive_number(uiH) then
      uiW, uiH = vpW, vpH
    end
    if not is_positive_number(uiW) or not is_positive_number(uiH) then
      uiW, uiH = DEFAULT_VIEWPORT_W, DEFAULT_VIEWPORT_H
    end
    return uiW, uiH, vpW, vpH
  end

  function projector:begin_frame()
    frame_active = true
    local uiW, uiH, vpW, vpH = capture_resolution()
    snap_uiW, snap_uiH, snap_vpW, snap_vpH = uiW, uiH, vpW, vpH
    last_uiW, last_uiH = uiW, uiH
  end

  function projector:end_frame()
    frame_active = false
  end

  function projector:ui_canvas_size()
    if frame_active then
      return snap_uiW, snap_uiH
    end
    return last_uiW, last_uiH
  end

  function projector:project(x, y, z)
    local uiW, uiH, vpW, vpH
    if frame_active then
      uiW, uiH, vpW, vpH = snap_uiW, snap_uiH, snap_vpW, snap_vpH
    else
      uiW, uiH, vpW, vpH = capture_resolution()
      last_uiW, last_uiH = uiW, uiH
    end

    if not is_finite_number(x) or not is_finite_number(y) or not is_finite_number(z) then
      return nil, nil, nil, false
    end
    if not world_to_screen then
      return nil, nil, nil, false
    end
    local sx, sy, depth = world_to_screen(x, y, z)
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
      ux, uy = UiProjection.screen_to_ui_fallback(sx, sy, uiW, uiH, vpW, vpH)
    end

    return ux, uy, depth, UiProjection.is_visible_depth(depth)
  end

  return projector
end

return UiProjection

