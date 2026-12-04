-- ============================================================================
-- 《百人转刀大比拼》双画幅（16:9 / 19.5:9）响应式屏幕预算与热区避让纯数学模块
-- 坐标系：EggyUI 原点在屏幕左下角，x 向右为正，y 向上为正
-- 特点：零引擎依赖、require 零副作用，支持离线单元测试
-- ============================================================================

local UiLayout = {}

local DEFAULT_W = 1280
local DEFAULT_H = 720

local function clamp(val, minVal, maxVal)
  if val < minVal then
    return minVal
  end
  if val > maxVal then
    return maxVal
  end
  return val
end

local function is_valid_dim(v)
  return type(v) == "number" and v > 0 and v == v and v < math.huge
end

---计算指定屏幕分辨率下的全部 HUD / 弹窗布局坐标与原生 CoreGui 安全区包络
---@param sw number|nil 屏幕宽度（无效/非正数回退 1280）
---@param sh number|nil 屏幕高度（无效/非正数回退 720）
function UiLayout.Compute(sw, sh)
  if not is_valid_dim(sw) or not is_valid_dim(sh) then
    sw = DEFAULT_W
    sh = DEFAULT_H
  end

  local aspect = sw / sh
  local isWide = aspect >= 2.0
  local scale = clamp(sh / 1080, 0.55, 1.35)
  local safeX = isWide and (sw * 0.04) or (sw * 0.025)
  local topSafeY = sh * 0.88

  local joyRatioW = isWide and 0.20 or 0.22
  local joyW = sw * joyRatioW
  local joyH = sh * 0.38

  -- 原生保留热区包络（左下角原点坐标系）
  local zones = {
    joystick = {
      x1 = 0,
      y1 = 0,
      x2 = joyW,
      y2 = joyH,
    },
    jump = {
      x1 = sw - joyW,
      y1 = 0,
      x2 = sw,
      y2 = joyH,
    },
    -- 原生跳跃核心圆键位置（对照 HTML 1080p 基准：right 110 + 74 = 184, bottom 92 + 74 = 166）
    jumpCore = {
      cx     = sw - 184 * scale,
      cy     = 166 * scale,
      w      = 148 * scale,
      h      = 148 * scale,
      radius = 74 * scale,
    },
    topLeftSys = {
      x1 = 0,
      y1 = topSafeY,
      x2 = sw * 0.34,
      y2 = sh,
    },
    topRightSys = {
      x1 = sw * 0.66,
      y1 = topSafeY,
      x2 = sw,
      y2 = sh,
    },
    centerClear = {
      x1 = sw * 0.24,
      y1 = sh * 0.24,
      x2 = sw * 0.76,
      y2 = sh * 0.76,
    },
  }

  -- 战斗态 HUD 布局（0.2s 扫视层）
  local topPanelW = math.min(520 * scale, sw * 0.30)
  local hpBarW = math.min(480 * scale, sw * 0.28)
  local miniBoardW = 250 * scale
  local miniBoardH = 124 * scale

  local hud = {
    topCenterPos      = { x = sw * 0.5, y = sh - 60 * scale },
    topPanelSize      = { w = topPanelW, h = 84 * scale },
    hpBarSize         = { w = hpBarW, h = 28 * scale },
    bladeSlotsCenter  = { x = sw * 0.5, y = sh - 134 * scale },
    bladeSlotsSize    = { w = math.min(420 * scale, sw * 0.30), h = 44 * scale },
    reforgeRingCenter = { x = sw * 0.5 + 152 * scale, y = sh - 134 * scale },
    reforgeRingSize   = 48 * scale,
    statusRowCenter   = { x = sw * 0.5, y = sh - 182 * scale },
    -- 1A 左侧 6 项成长属性常驻微标列（位于左侧安全带 [safeX, 21%W] × [42%H, 84%H]）
    statsColCenter    = { x = safeX + 86 * scale, y = sh * 0.63 },
    statsItemStepY    = 44 * scale,
    statsItemSize     = { w = 148 * scale, h = 36 * scale },
    -- 4B 主动道具按钮（跳跃键左上方 45° 扇形防误触区：中心距 >= 160 * scale 且边缘零重叠）
    useItemCenter     = { x = sw - 358 * scale, y = 338 * scale },
    useItemSize       = { w = 124 * scale, h = 124 * scale },
    -- 分层防刷屏：中上方高优事件轻播报条（位于 centerClear 上边界之上）
    fxBannerCenter    = { x = sw * 0.5, y = sh - 228 * scale },
    fxBannerSize      = { w = math.min(520 * scale, sw * 0.44), h = 38 * scale },
    -- 必选 3A 右上角迷你前 3 名榜 + 本人排名入口（严格处于 topSafeY 之下）
    miniBoardCenter   = { x = sw - safeX - miniBoardW * 0.5, y = topSafeY - miniBoardH * 0.5 - 12 * scale },
    miniBoardSize     = { w = miniBoardW, h = miniBoardH },
  }

  -- 3A 死亡复活与永久商城左右分栏弹窗尺寸
  local respawnModalW = math.min(1180 * scale, sw - 2 * safeX - 32 * scale)
  local respawnModalH = math.min(820 * scale, sh * 0.86)
  local respawnPad = 18 * scale
  local respawnGap = 16 * scale
  local respawnLeftW = math.floor((respawnModalW - 2 * respawnPad - respawnGap) * 0.38)
  local respawnRightW = respawnModalW - 2 * respawnPad - respawnGap - respawnLeftW

  local respawn = {
    modalW    = respawnModalW,
    modalH    = respawnModalH,
    headerH   = 124 * scale,
    pad       = respawnPad,
    colGap    = respawnGap,
    leftColW  = respawnLeftW,
    rightColW = respawnRightW,
  }

  -- 四大排行榜 4 Tab 弹窗尺寸
  local leaderboard = {
    modalW  = math.min(980 * scale, sw - 2 * safeX - 32 * scale),
    modalH  = math.min(760 * scale, sh * 0.84),
    tabBarH = 52 * scale,
    rowH    = 44 * scale,
  }

  -- Studio-only 右侧独立安全带 GM 调试抽屉布局（停靠 C）
  local gmGap = 10 * scale
  local gmToggleSize = {
    w = math.max(120, 136 * scale),
    h = math.max(44, 46 * scale),
  }
  local gmDrawerBottom = math.max(zones.jump.y2, hud.useItemCenter.y + hud.useItemSize.h * 0.5) + gmGap
  local gmDrawerTop = (hud.miniBoardCenter.y - hud.miniBoardSize.h * 0.5) - gmGap
  local gmDrawerH = math.max(0, gmDrawerTop - gmDrawerBottom)
  local gmDrawerW = math.max(0, math.min(340 * scale, (sw - safeX) - zones.centerClear.x2 - gmGap))
  local gmHeaderH = math.max(36, 40 * scale)
  local gmTabBarH = math.max(34, 36 * scale)
  local gmFooterH = math.max(44, 46 * scale)
  local gmPadV = 16 * scale
  local gmChromeH = gmHeaderH + gmTabBarH + gmFooterH + gmPadV
  local gmScrollH
  if gmDrawerH <= 0 then
    gmHeaderH = 0
    gmTabBarH = 0
    gmFooterH = 0
    gmScrollH = 0
  elseif gmDrawerH < gmChromeH + 48 then
    local usableH = math.max(0, gmDrawerH - math.min(gmPadV, gmDrawerH * 0.08))
    local ratio = usableH / (gmHeaderH + gmTabBarH + gmFooterH + 48)
    gmHeaderH = math.floor(gmHeaderH * ratio)
    gmTabBarH = math.floor(gmTabBarH * ratio)
    gmFooterH = math.floor(gmFooterH * ratio)
    gmScrollH = math.max(0, usableH - gmHeaderH - gmTabBarH - gmFooterH)
  else
    gmScrollH = gmDrawerH - gmChromeH
  end

  local gm = {
    gap          = gmGap,
    drawerBottom = gmDrawerBottom,
    drawerTop    = gmDrawerTop,
    toggleSize   = gmToggleSize,
    toggleCenter = {
      x = sw - safeX - gmToggleSize.w * 0.5,
      y = gmDrawerTop - gmToggleSize.h * 0.5,
    },
    drawerSize   = {
      w = gmDrawerW,
      h = gmDrawerH,
    },
    drawerCenter = {
      x = sw - safeX - gmDrawerW * 0.5,
      y = (gmDrawerBottom + gmDrawerTop) * 0.5,
    },
    headerH      = gmHeaderH,
    tabBarH      = gmTabBarH,
    footerH      = gmFooterH,
    scrollH      = gmScrollH,
  }

  return {
    sw          = sw,
    sh          = sh,
    aspect      = aspect,
    isWide      = isWide,
    scale       = scale,
    safeX       = safeX,
    topSafeY    = topSafeY,
    zones       = zones,
    hud         = hud,
    respawn     = respawn,
    leaderboard = leaderboard,
    gm          = gm,
  }
end

-- 从屏幕中心向目标点投射射线，求其进入左下/右下排斥矩形外沿的交点
local function push_out_bottom_corner(px, py, cx, cy, edgeX, edgeY, boundX, boundY, isLeftCorner)
  local vx = edgeX - cx
  local vy = edgeY - cy
  local bestT = math.huge

  -- 检测射线与垂直边界 x = boundX 的交点
  if (isLeftCorner and vx < -1e-5) or ((not isLeftCorner) and vx > 1e-5) then
    local tx = (boundX - cx) / vx
    if tx > 0 then
      local iy = cy + vy * tx
      if iy <= boundY + 1e-5 then
        bestT = math.min(bestT, tx)
      end
    end
  end

  -- 检测射线与水平边界 y = boundY 的交点
  if vy < -1e-5 then
    local ty = (boundY - cy) / vy
    if ty > 0 then
      local ix = cx + vx * ty
      if (isLeftCorner and ix <= boundX + 1e-5) or ((not isLeftCorner) and ix >= boundX - 1e-5) then
        bestT = math.min(bestT, ty)
      end
    end
  end

  if bestT < math.huge then
    return cx + vx * bestT, cy + vy * bestT
  end

  -- 退化情形兜底：沿最短轴推出矩形外沿
  local dx = isLeftCorner and (boundX - px) or (px - boundX)
  local dy = boundY - py
  if dx < dy then
    return boundX, py
  end
  return px, boundY
end

---将榜首追踪箭边缘坐标裁剪出顶部系统栏、左右刘海、左下摇杆及右下跳跃键热区
---@param edgeX number 原始边缘 X（左下角原点）
---@param edgeY number 原始边缘 Y（左下角原点）
---@param layout table|nil UiLayout.Compute 返回值
---@param pad number|nil 箭徽标半宽/边距（默认 36 * scale）
---@return number clampedX, number clampedY
function UiLayout.ClampLeaderArrow(edgeX, edgeY, layout, pad)
  layout = layout or UiLayout.Compute()
  local sw = layout.sw
  local sh = layout.sh
  local scale = layout.scale or 1.0
  local margin = (type(pad) == "number" and pad >= 0) and pad or (36 * scale)

  local minX = layout.safeX + margin
  local maxX = sw - layout.safeX - margin
  if minX > maxX then
    minX = sw * 0.5
    maxX = sw * 0.5
  end

  local minY = margin
  local maxY = layout.topSafeY - margin
  if minY > maxY then
    minY = sh * 0.5
    maxY = sh * 0.5
  end

  local rawX = (type(edgeX) == "number" and edgeX == edgeX) and edgeX or (sw * 0.5)
  local rawY = (type(edgeY) == "number" and edgeY == edgeY) and edgeY or maxY

  local x = clamp(rawX, minX, maxX)
  local y = clamp(rawY, minY, maxY)

  local cx = sw * 0.5
  local cy = sh * 0.5

  local joy = layout.zones and layout.zones.joystick
  if joy then
    local joyRight = joy.x2 + margin
    local joyTop = joy.y2 + margin
    if x < joyRight and y < joyTop then
      x, y = push_out_bottom_corner(x, y, cx, cy, rawX, rawY, joyRight, joyTop, true)
    end
  end

  local jump = layout.zones and layout.zones.jump
  if jump then
    local jumpLeft = jump.x1 - margin
    local jumpTop = jump.y2 + margin
    if x > jumpLeft and y < jumpTop then
      x, y = push_out_bottom_corner(x, y, cx, cy, rawX, rawY, jumpLeft, jumpTop, false)
    end
  end

  x = clamp(x, minX, maxX)
  y = clamp(y, minY, maxY)
  return x, y
end

return UiLayout
