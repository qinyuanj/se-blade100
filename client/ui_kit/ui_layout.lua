-- ============================================================================
-- 《百人转刀大比拼》双画幅（16:9 / 20:9）响应式屏幕预算与热区避让纯数学模块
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
    -- 原生跳跃核心圆键位置（1080p 基准：right 110 + 74 = 184, bottom 92 + 74 = 166）
    jumpCore = {
      cx     = sw - 184 * scale,
      cy     = 166 * scale,
      w      = 148 * scale,
      h      = 148 * scale,
      radius = 74 * scale,
    },
    -- 恢复后的原生 EggyRoll 滚动核心圆键位置（跳跃键左下方，1080p 基准：cx = sw - 340, cy = 118）
    rollCore = {
      cx     = sw - 340 * scale,
      cy     = 118 * scale,
      w      = 116 * scale,
      h      = 116 * scale,
      radius = 58 * scale,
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

  -- ==========================================================================
  -- 移动端战斗态 HUD 布局（底部血条+刀槽、右侧可收放技能板、放大主动技能键）
  -- ==========================================================================
  -- 1) 底部中央大血条 + 刀数槽 + 控制状态条（与左下摇杆和右下 RollButton 均留 >= 210px 间距）
  local maxBottomW = math.max(320 * scale, sw - 2 * joyW - 40 * scale)
  local bottomBarW = math.min(640 * scale, maxBottomW)
  local bottomMargin = 26 * scale
  local topPanelH = 96 * scale
  local hpBarW = bottomBarW - 32 * scale
  local hpBarH = 44 * scale
  local topCenterY = bottomMargin + topPanelH * 0.5

  local bladeSlotsH = 54 * scale
  local bladeSlotsCenterY = bottomMargin + topPanelH + 8 * scale + bladeSlotsH * 0.5
  local statusRowCenterY = bladeSlotsCenterY + bladeSlotsH * 0.5 + 10 * scale + 21 * scale

  -- 2) 右上角迷你前 3 名榜（严格处于 topSafeY 之下，与下方技能板右对齐）
  local rightPanelW = 340 * scale
  local miniBoardW = rightPanelW
  local miniBoardH = 164 * scale
  local miniBoardTop = topSafeY - 8 * scale
  local miniBoardCenterY = miniBoardTop - miniBoardH * 0.5
  local miniBoardBottom = miniBoardTop - miniBoardH

  -- 3) 右侧可收放技能板（位于迷你人屠榜下方，16:9 right=48px / 20:9 right=96px，top≈314px）
  local statsTopY = miniBoardBottom - 12 * scale
  local statsToggleW = 196 * scale
  local statsToggleH = 48 * scale
  local statsToggleCenterX = sw - safeX - statsToggleW * 0.5
  local statsToggleCenterY = statsTopY - statsToggleH * 0.5

  local statsGridW = rightPanelW
  local statsGridPad = 8 * scale
  local statsGridGapX = 8 * scale
  local statsGridGapY = 8 * scale
  local statsCellW = (statsGridW - 2 * statsGridPad - statsGridGapX) * 0.5
  local statsCellH = 74 * scale
  local statsGridH = 2 * statsGridPad + 3 * statsCellH + 2 * statsGridGapY
  local statsGridTop = statsTopY - statsToggleH - 8 * scale
  local statsGridCenterX = sw - safeX - statsGridW * 0.5
  local statsGridCenterY = statsGridTop - statsGridH * 0.5

  -- 4) 放大主动技能按钮（164x164px，定位 right≈198px, bottom≈274px，零重叠避让跳跃/Roll/技能板）
  local useItemW = 164 * scale
  local useItemH = 164 * scale
  local useItemRightEdge = sw - (isWide and 246 or 198) * scale
  local useItemBottomEdge = 274 * scale
  local useItemCenterX = useItemRightEdge - useItemW * 0.5
  local useItemCenterY = useItemBottomEdge + useItemH * 0.5

  -- 5) 高优事件轻播报条（顶部中央，低于 topSafeY 且高于 centerClear）
  local fxBannerH = 52 * scale
  local fxBannerW = math.min(640 * scale, sw * 0.44)
  local fxBannerCenterY = topSafeY - fxBannerH * 0.5 - 8 * scale

  local hud = {
    -- 底部大血条与摘要（保留 topCenterPos/topPanelSize/hpBarSize 命名兼容）
    topCenterPos      = { x = sw * 0.5, y = topCenterY },
    topPanelSize      = { w = bottomBarW, h = topPanelH },
    hpBarSize         = { w = hpBarW, h = hpBarH },
    -- 底部刀数槽与 0 刀重铸环
    bladeSlotsCenter  = { x = sw * 0.5, y = bladeSlotsCenterY },
    bladeSlotsSize    = { w = bottomBarW, h = bladeSlotsH },
    reforgeRingCenter = { x = sw * 0.5 + bottomBarW * 0.5 - 84 * scale, y = bladeSlotsCenterY },
    reforgeRingSize   = 46 * scale,
    -- 紧贴底部刀数槽上方的控制状态条（低于 centerClear.y1）
    statusRowCenter   = { x = sw * 0.5, y = statusRowCenterY },
    -- 右侧可收放技能板（2x3 网格 + 顶部收起/展开按钮，默认展开）
    statsToggleCenter = { x = statsToggleCenterX, y = statsToggleCenterY },
    statsToggleSize   = { w = statsToggleW, h = statsToggleH },
    statsPanelCenter  = { x = statsGridCenterX, y = statsGridCenterY },
    statsPanelSize    = { w = statsGridW, h = statsGridH },
    statsGridPad      = statsGridPad,
    statsGridGapX     = statsGridGapX,
    statsGridGapY     = statsGridGapY,
    -- 兼容旧字段名（指向右侧技能板网格）
    statsColCenter    = { x = statsGridCenterX, y = statsGridCenterY },
    statsItemStepY    = statsCellH + statsGridGapY,
    statsItemSize     = { w = statsCellW, h = statsCellH },
    -- 放大主动道具按钮（164x164）
    useItemCenter     = { x = useItemCenterX, y = useItemCenterY },
    useItemSize       = { w = useItemW, h = useItemH },
    -- 顶部中央高优事件轻播报条
    fxBannerCenter    = { x = sw * 0.5, y = fxBannerCenterY },
    fxBannerSize      = { w = fxBannerW, h = fxBannerH },
    -- 右上角迷你前 3 名榜
    miniBoardCenter   = { x = sw - safeX - miniBoardW * 0.5, y = miniBoardCenterY },
    miniBoardSize     = { w = miniBoardW, h = miniBoardH },
  }

  -- ==========================================================================
  -- 全屏三段复活界面布局（铺满逻辑画布，20:9 自动加宽左右刘海留白）
  -- ==========================================================================
  local respawnSafeSide = isWide and (sw * 0.055) or (sw * 0.025)
  local respawnModalW = math.max(640 * scale, sw - 2 * respawnSafeSide)
  local respawnModalH = math.max(480 * scale, sh - 48 * scale)
  local respawnPad = 24 * scale
  local respawnGap = 16 * scale
  -- 上段预留独立进度条 + 暂停锁胶囊条空间，避免暂停锁覆盖进度条
  local topSectionH = 184 * scale
  local bottomSectionH = 176 * scale
  local midSectionH = math.max(220 * scale, respawnModalH - 2 * respawnPad - topSectionH - bottomSectionH - 2 * respawnGap)

  -- EggyUI 面板内坐标：y=0 为面板底边，y=respawnModalH 为面板顶边
  local bottomSectionBottomY = respawnPad
  local bottomSectionTopY = bottomSectionBottomY + bottomSectionH
  local bottomSectionCenterY = bottomSectionBottomY + bottomSectionH * 0.5

  local midSectionBottomY = bottomSectionTopY + respawnGap
  local midSectionTopY = midSectionBottomY + midSectionH
  local midSectionCenterY = midSectionBottomY + midSectionH * 0.5

  local topSectionBottomY = midSectionTopY + respawnGap
  local topSectionTopY = topSectionBottomY + topSectionH
  local topSectionCenterY = topSectionBottomY + topSectionH * 0.5

  -- 底部双 CTA 非对称主次权重：左次(42% 快速复活) + 右主(58% 金豆保级复活，右手黄金拇指区)
  local ctaGap = 20 * scale
  local innerW = respawnModalW - 2 * respawnPad
  local leftCtaW = math.floor((innerW - ctaGap) * 0.42)
  local rightCtaW = innerW - ctaGap - leftCtaW

  local respawn = {
    isFullscreen  = true,
    safeSide      = respawnSafeSide,
    modalW        = respawnModalW,
    modalH        = respawnModalH,
    headerH       = topSectionH,
    pad           = respawnPad,
    colGap        = ctaGap,
    sectionGap    = respawnGap,
    leftColW      = leftCtaW,
    rightColW     = rightCtaW,
    topSection    = {
      y       = topSectionCenterY,
      h       = topSectionH,
      topY    = topSectionTopY,
      bottomY = topSectionBottomY,
    },
    midSection    = {
      y       = midSectionCenterY,
      h       = midSectionH,
      topY    = midSectionTopY,
      bottomY = midSectionBottomY,
      cols    = 4,
      rows    = 2,
      gap     = 14 * scale,
    },
    bottomSection = {
      y         = bottomSectionCenterY,
      h         = bottomSectionH,
      topY      = bottomSectionTopY,
      bottomY   = bottomSectionBottomY,
      ctaGap    = ctaGap,
      ctaW      = leftCtaW,
      leftCtaW  = leftCtaW,
      rightCtaW = rightCtaW,
    },
  }

  -- 四大排行榜 4 Tab 弹窗尺寸（适配大字号略微加宽加高）
  local leaderboard = {
    modalW  = math.min(1120 * scale, sw - 2 * safeX - 32 * scale),
    modalH  = math.min(840 * scale, sh * 0.88),
    tabBarH = 60 * scale,
    rowH    = 54 * scale,
  }

  -- Studio-only 左侧独立安全带 GM 调试抽屉布局（左迁避让右侧技能板）
  local gmGap = 10 * scale
  local gmToggleSize = {
    w = math.max(120, 148 * scale),
    h = math.max(44, 48 * scale),
  }
  local gmDrawerBottom = zones.joystick.y2 + gmGap
  local gmDrawerTop = topSafeY - gmGap
  local gmDrawerH = math.max(0, gmDrawerTop - gmDrawerBottom)
  local gmDrawerW = math.max(0, math.min(340 * scale, zones.centerClear.x1 - safeX - gmGap))
  local gmHeaderH = math.max(36, 44 * scale)
  local gmTabBarH = math.max(34, 42 * scale)
  local gmFooterH = math.max(44, 50 * scale)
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
    side         = "left",
    gap          = gmGap,
    drawerBottom = gmDrawerBottom,
    drawerTop    = gmDrawerTop,
    toggleSize   = gmToggleSize,
    toggleCenter = {
      x = safeX + gmToggleSize.w * 0.5,
      y = gmDrawerTop - gmToggleSize.h * 0.5,
    },
    drawerSize   = {
      w = gmDrawerW,
      h = gmDrawerH,
    },
    drawerCenter = {
      x = safeX + gmDrawerW * 0.5,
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
