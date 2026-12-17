-- SE 引擎原生 CoreGui 控件采用绝对 EUI 逻辑像素贴四角锚定（5 档画幅实测误差 <= 2px，左下原点）：
-- - GetDeviceResolution(): aspect < 16/9 时锁宽 1920 拉高，aspect >= 16/9 时锁高 1080 拉宽；
-- - 左上返回 (91, sh-122) 80x80、Studio 日志 (330, sh-118) 132x123、左缘商城 (90, sh-364) d=84；
-- - 右上药丸 (sw-137, sh-36) 246x56、警示键 (sw-74, sh-104) 54x54；
-- - 左下摇杆 (300, 262) d=147；右下跳跃键 (sw-246, 296) d=266、滚动键 (sw-393, 94) d=141。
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

local function compute_side_panel_w(clearW, scale, railInnerW)
  local w
  if clearW >= 120 * scale then
    w = math.min(340 * scale, clearW)
  else
    w = math.min(math.max(1, clearW), railInnerW)
  end
  return math.max(1, math.min(w, railInnerW))
end

function UiLayout.Compute(sw, sh)
  if not is_valid_dim(sw) or not is_valid_dim(sh) then
    sw = DEFAULT_W
    sh = DEFAULT_H
  end

  local aspect = sw / sh
  local isWide = aspect >= 1.95
  local scale = clamp(math.min(sh / 1080, sw / 1728), 0.55, 1.35)
  local coreScale = math.min(sh / 1080, sw / 1920, 1.0)
  local safeX = isWide and (sw * 0.045) or (sw * 0.025)
  local safeBottom = isWide and (18 * scale) or 0
  local topSafeY = math.min(sh - 148 * coreScale, sh * 0.865)
  local topLeftSafeY = math.min(sh - 196 * coreScale, sh * 0.82)

  local joyX2 = math.min(sw * 0.45, math.max(430 * coreScale, sw * 0.18))
  local joyY2 = math.min(sh * 0.45, math.max(400 * coreScale, sh * 0.35))
  local jumpW = math.min(sw * 0.45, math.max(480 * coreScale, sw * 0.21))
  local jumpY2 = math.min(sh * 0.46, math.max(448 * coreScale, sh * 0.415))

  local sysRailW = math.max(safeX, math.min(sw * 0.16, 152 * coreScale))
  local leftSysRailX = sysRailW
  local rightSysRailX = sw - sysRailW

  local zones = {
    leftSysRail = {
      x1 = 0,
      y1 = 0,
      x2 = leftSysRailX,
      y2 = sh,
    },
    rightSysRail = {
      x1 = rightSysRailX,
      y1 = 0,
      x2 = sw,
      y2 = sh,
    },
    joystick = {
      x1 = 0,
      y1 = 0,
      x2 = joyX2,
      y2 = joyY2,
    },
    jump = {
      x1 = sw - jumpW,
      y1 = 0,
      x2 = sw,
      y2 = jumpY2,
    },
    jumpCore = {
      cx     = sw - 246 * coreScale,
      cy     = 296 * coreScale,
      w      = 280 * coreScale,
      h      = 280 * coreScale,
      radius = 140 * coreScale,
    },
    rollCore = {
      cx     = sw - 393 * coreScale,
      cy     = 94 * coreScale,
      w      = 156 * coreScale,
      h      = 156 * coreScale,
      radius = 78 * coreScale,
    },
    topLeftSys = {
      x1 = 0,
      y1 = topLeftSafeY,
      x2 = math.min(sw * 0.40, math.max(416 * coreScale, sw * 0.22)),
      y2 = sh,
    },
    topRightSys = {
      x1 = sw - math.min(sw * 0.40, math.max(280 * coreScale, sw * 0.16)),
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

  local safeInnerW = math.max(1, sw - 2 * safeX)
  local railInnerW = math.max(1, rightSysRailX - leftSysRailX)
  local bottomLeftLimit = zones.joystick.x2
  local bottomRightLimit = math.min(zones.jump.x1, zones.rollCore.cx - zones.rollCore.radius)
  local availBottomHalf = math.min(sw * 0.5 - bottomLeftLimit, bottomRightLimit - sw * 0.5) - 16 * scale
  local maxBottomW = availBottomHalf > 0 and (2 * availBottomHalf) or safeInnerW
  local bottomBarW = math.min(640 * scale, maxBottomW, safeInnerW)
  bottomBarW = math.max(math.min(120 * scale, safeInnerW), bottomBarW)
  local bottomMargin = 26 * scale + safeBottom
  local topPanelH = math.min(96 * scale, sh * 0.16)
  local hpBarW = math.max(1, bottomBarW - math.min(32 * scale, bottomBarW * 0.25))
  local hpBarH = math.min(44 * scale, topPanelH * 0.65)
  local topCenterY = bottomMargin + topPanelH * 0.5

  local bladeSlotsH = math.min(54 * scale, sh * 0.10)
  local bladeSlotsCenterY = bottomMargin + topPanelH + 8 * scale + bladeSlotsH * 0.5
  local statusRowCenterY = bladeSlotsCenterY + bladeSlotsH * 0.5 + 10 * scale + 21 * scale

  local leftPanelW = compute_side_panel_w(zones.centerClear.x1 - leftSysRailX - 8 * scale, scale, railInnerW)
  local rightPanelW = compute_side_panel_w(rightSysRailX - zones.centerClear.x2 - 8 * scale, scale, railInnerW)

  local baseUseItemSize = 120 * scale
  if sh >= 720 and sw >= 1024 then
    baseUseItemSize = math.max(80, baseUseItemSize)
  end
  local useItemBottomEdge = zones.jumpCore.cy + zones.jumpCore.radius + 16 * coreScale
  local maxUseItemH = math.max(1, (topSafeY - 8 * scale - useItemBottomEdge) * 0.45)
  local useItemW = math.max(1, math.min(baseUseItemSize, rightPanelW, maxUseItemH))
  local useItemH = useItemW
  if useItemBottomEdge + useItemH > topSafeY - 4 * scale then
    useItemBottomEdge = math.max(0, topSafeY - 4 * scale - useItemH)
  end
  local useItemMinCX = zones.centerClear.x2 + 8 * scale + useItemW * 0.5
  local useItemMaxCX = rightSysRailX - useItemW * 0.5
  local desiredUseCX = zones.jumpCore.cx - 60 * coreScale
  local useItemCenterX
  if useItemMinCX <= useItemMaxCX then
    useItemCenterX = clamp(desiredUseCX, useItemMinCX, useItemMaxCX)
  else
    useItemCenterX = clamp(rightSysRailX - useItemW * 0.5, useItemW * 0.5, sw - useItemW * 0.5)
  end
  local useItemCenterY = useItemBottomEdge + useItemH * 0.5
  local useItemTopEdge = useItemBottomEdge + useItemH

  local rightTopGap = 6 * scale
  local rightSecGap = 6 * scale
  local rightItemGap = 8 * scale
  local upperTopY = topSafeY - rightTopGap
  local leftUpperTopY = topLeftSafeY - rightTopGap
  local leftUpperBudget = math.max(1, leftUpperTopY - (zones.joystick.y2 + rightItemGap))
  local miniBoardW = leftPanelW
  local miniBoardH = math.max(1, math.min(164 * scale, leftUpperBudget * 0.48))
  local miniBoardTop = leftUpperTopY
  local miniBoardCenterX = leftSysRailX + miniBoardW * 0.5
  local miniBoardCenterY = miniBoardTop - miniBoardH * 0.5
  local miniBoardBottom = miniBoardTop - miniBoardH

  local upperBudget = math.max(1, upperTopY - (useItemTopEdge + rightItemGap))

  local idealToggleH = 48 * scale
  local idealStatsPad = 8 * scale
  local idealStatsGapY = 8 * scale
  local idealStatsCellH = 74 * scale
  local idealStatsH = 2 * idealStatsPad + 3 * idealStatsCellH + 2 * idealStatsGapY
  local idealStatsTotalH = idealToggleH + rightSecGap + idealStatsH

  local statsToggleH, statsGridPad, statsGridGapY, statsCellH, statsGridH
  if upperBudget >= idealStatsTotalH then
    statsToggleH = idealToggleH
    statsGridPad = idealStatsPad
    statsGridGapY = idealStatsGapY
    statsCellH = idealStatsCellH
    statsGridH = idealStatsH
  else
    local compactRef = 200 * scale
    local t = clamp((upperBudget - compactRef) / math.max(1, idealStatsTotalH - compactRef), 0, 1)
    statsToggleH = (40 + 8 * t) * scale
    statsGridPad = (6 + 2 * t) * scale
    statsGridGapY = (5 + 3 * t) * scale
    local availStatsH = upperBudget - statsToggleH - rightSecGap
    if availStatsH < 60 * scale then
      local totalNeed = statsToggleH + 60 * scale + rightSecGap
      local r = upperBudget / math.max(1, totalNeed)
      statsToggleH = math.max(1, statsToggleH * r)
      rightSecGap = rightSecGap * r
      statsGridPad = statsGridPad * r
      statsGridGapY = statsGridGapY * r
      availStatsH = math.max(1, upperBudget - statsToggleH - rightSecGap)
    end
    local innerGridH = availStatsH - 2 * statsGridPad - 2 * statsGridGapY
    if innerGridH <= 3 then
      statsGridPad = 0
      statsGridGapY = 0
      statsCellH = math.max(1, availStatsH / 3)
    else
      statsCellH = innerGridH / 3
    end
    statsGridH = math.min(availStatsH, 2 * statsGridPad + 3 * statsCellH + 2 * statsGridGapY)
  end

  local statsTopY = upperTopY
  local statsToggleW = math.min(196 * scale, rightPanelW)
  local statsToggleCenterX = rightSysRailX - statsToggleW * 0.5
  local statsToggleCenterY = statsTopY - statsToggleH * 0.5

  local statsGridW = rightPanelW
  local statsGridGapX = math.min(8 * scale, statsGridW * 0.05)
  local statsCellW = math.max(1, (statsGridW - 2 * statsGridPad - statsGridGapX) * 0.5)
  local statsGridTop = statsTopY - statsToggleH - rightSecGap
  local statsGridCenterX = rightSysRailX - statsGridW * 0.5
  local statsGridCenterY = statsGridTop - statsGridH * 0.5

  local fxBannerH = math.min(68 * scale, math.max(1, topSafeY - zones.centerClear.y2 - 2 * rightTopGap))
  local miniBoardRight = leftSysRailX + miniBoardW
  local statsLeft = rightSysRailX - math.max(statsGridW, statsToggleW)
  local maxBannerHalf = math.min(
    statsLeft - sw * 0.5,
    sw * 0.5 - math.max(zones.topLeftSys.x2, miniBoardRight)
  ) - 12 * scale
  local maxBannerW = maxBannerHalf > 0 and (2 * maxBannerHalf) or railInnerW
  local fxBannerW = math.max(1, math.min(820 * scale, sw * 0.48, maxBannerW, railInnerW))
  local fxBannerCenterY = upperTopY - fxBannerH * 0.5

  local reforgeInset = math.min(84 * scale, bottomBarW * 0.25)
  local hud = {
    topCenterPos      = { x = sw * 0.5, y = topCenterY },
    topPanelSize      = { w = bottomBarW, h = topPanelH },
    hpBarSize         = { w = hpBarW, h = hpBarH },
    bladeSlotsCenter  = { x = sw * 0.5, y = bladeSlotsCenterY },
    bladeSlotsSize    = { w = bottomBarW, h = bladeSlotsH },
    reforgeRingCenter = { x = sw * 0.5 + bottomBarW * 0.5 - reforgeInset, y = bladeSlotsCenterY },
    reforgeRingSize   = math.min(46 * scale, bladeSlotsH),
    statusRowCenter   = { x = sw * 0.5, y = statusRowCenterY },
    statsToggleCenter = { x = statsToggleCenterX, y = statsToggleCenterY },
    statsToggleSize   = { w = statsToggleW, h = statsToggleH },
    statsPanelCenter  = { x = statsGridCenterX, y = statsGridCenterY },
    statsPanelSize    = { w = statsGridW, h = statsGridH },
    statsGridPad      = statsGridPad,
    statsGridGapX     = statsGridGapX,
    statsGridGapY     = statsGridGapY,
    statsColCenter    = { x = statsGridCenterX, y = statsGridCenterY },
    statsItemStepY    = statsCellH + statsGridGapY,
    statsItemSize     = { w = statsCellW, h = statsCellH },
    useItemCenter     = { x = useItemCenterX, y = useItemCenterY },
    useItemSize       = { w = useItemW, h = useItemH },
    fxBannerCenter    = { x = sw * 0.5, y = fxBannerCenterY },
    fxBannerSize      = { w = fxBannerW, h = fxBannerH },
    miniBoardCenter   = { x = miniBoardCenterX, y = miniBoardCenterY },
    miniBoardSize     = { w = miniBoardW, h = miniBoardH },
  }

  local respawnSafeSide = math.max(safeX, leftSysRailX, sw - rightSysRailX)
  local availRespawnW = math.max(1, sw - 2 * respawnSafeSide)
  local respawnModalW = math.min(availRespawnW, 2280 * scale)
  local respawnPadV = math.max(safeBottom + math.min(8 * scale, sh * 0.02), math.min(28 * coreScale, sh * 0.03))
  local respawnModalH = math.max(1, sh - 2 * respawnPadV)
  local respawnCenterY = sh * 0.5
  local respawnPad = math.min(14 * scale, respawnModalW * 0.02, respawnModalH * 0.02)
  local respawnGap = math.min(10 * scale, respawnModalH * 0.015)
  local innerRespawnH = math.max(3, respawnModalH - 2 * respawnPad - 2 * respawnGap)
  local topSectionH = 124 * scale
  local bottomSectionH = 138 * scale
  local minMidSectionH = 300 * scale
  local midSectionH
  if topSectionH + bottomSectionH + minMidSectionH > innerRespawnH then
    local ratio = innerRespawnH / (topSectionH + bottomSectionH + minMidSectionH)
    topSectionH = topSectionH * ratio
    bottomSectionH = bottomSectionH * ratio
    midSectionH = math.max(1, innerRespawnH - topSectionH - bottomSectionH)
  else
    midSectionH = innerRespawnH - topSectionH - bottomSectionH
  end

  local bottomSectionBottomY = respawnPad
  local bottomSectionTopY = bottomSectionBottomY + bottomSectionH
  local bottomSectionCenterY = bottomSectionBottomY + bottomSectionH * 0.5

  local midSectionBottomY = bottomSectionTopY + respawnGap
  local midSectionTopY = midSectionBottomY + midSectionH
  local midSectionCenterY = midSectionBottomY + midSectionH * 0.5

  local topSectionBottomY = midSectionTopY + respawnGap
  local topSectionTopY = topSectionBottomY + topSectionH
  local topSectionCenterY = topSectionBottomY + topSectionH * 0.5

  local ctaGap = math.min(20 * scale, respawnModalW * 0.04)
  local innerW = math.max(2, respawnModalW - 2 * respawnPad)
  local leftCtaW = math.max(1, math.floor((innerW - ctaGap) * 0.42))
  local rightCtaW = innerW - ctaGap - leftCtaW
  if rightCtaW <= 0 then
    leftCtaW = (innerW - ctaGap) * 0.42
    rightCtaW = innerW - ctaGap - leftCtaW
  end
  local cardGap = math.min(14 * scale, innerW * 0.02, midSectionH * 0.04)

  local respawn = {
    safeSide      = respawnSafeSide,
    modalW        = respawnModalW,
    modalH        = respawnModalH,
    modalCenter   = { x = sw * 0.5, y = respawnCenterY },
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
      gap     = cardGap,
      cardW   = (innerW - 3 * cardGap) / 4,
      cardH   = (midSectionH - cardGap) / 2,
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

  local lbSafeH = math.max(1, sh - 2 * safeBottom)
  local lbAvailW = math.max(1, sw - 2 * safeX - math.min(32 * scale, safeInnerW * 0.1))
  local lbCenteredHalfH = math.min(topSafeY - sh * 0.5, sh * 0.5 - safeBottom)
  local lbAvailH = lbCenteredHalfH > 0 and (2 * lbCenteredHalfH) or lbSafeH
  local leaderboard = {
    modalW  = math.max(1, math.min(1120 * scale, lbAvailW, safeInnerW)),
    modalH  = math.max(1, math.min(840 * scale, sh * 0.88, lbSafeH, lbAvailH)),
    tabBarH = 60 * scale,
    rowH    = 54 * scale,
  }

  local gmGap = 10 * scale
  local gmToggleW = math.min(math.max(120, 148 * scale), railInnerW)
  local gmToggleH = math.min(math.max(44, 48 * scale), math.max(1, miniBoardBottom))
  local gmToggleSize = {
    w = gmToggleW,
    h = gmToggleH,
  }
  local gmDrawerBottom = zones.joystick.y2 + gmGap
  local gmDrawerTop = miniBoardBottom - gmGap
  if gmDrawerTop < gmDrawerBottom + gmToggleH then
    gmDrawerTop = math.max(gmToggleH, miniBoardBottom - math.min(gmGap, 4 * scale))
    gmDrawerBottom = math.max(0, math.min(zones.joystick.y2, gmDrawerTop - gmToggleH))
  end
  local gmDrawerH = math.max(0, gmDrawerTop - gmDrawerBottom)
  local gmMinUsableW = math.min(180 * scale, railInnerW)
  local gmClearW = zones.centerClear.x1 - leftSysRailX - gmGap
  local gmCompactFallback = gmClearW < gmMinUsableW
  local gmDrawerW = math.min(340 * scale, math.max(gmClearW, gmMinUsableW))
  gmDrawerW = math.max(0, math.min(gmDrawerW, railInnerW))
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
    side              = "left",
    gap               = gmGap,
    isCompactFallback = gmCompactFallback,
    drawerBottom      = gmDrawerBottom,
    drawerTop         = gmDrawerTop,
    toggleSize        = gmToggleSize,
    toggleCenter      = {
      x = leftSysRailX + gmToggleSize.w * 0.5,
      y = gmDrawerTop - gmToggleSize.h * 0.5,
    },
    drawerSize        = {
      w = gmDrawerW,
      h = gmDrawerH,
    },
    drawerCenter      = {
      x = leftSysRailX + gmDrawerW * 0.5,
      y = (gmDrawerBottom + gmDrawerTop) * 0.5,
    },
    headerH           = gmHeaderH,
    tabBarH           = gmTabBarH,
    footerH           = gmFooterH,
    scrollH           = gmScrollH,
  }

  return {
    sw            = sw,
    sh            = sh,
    aspect        = aspect,
    isWide        = isWide,
    scale         = scale,
    coreScale     = coreScale,
    safeX         = safeX,
    leftSysRailX  = leftSysRailX,
    rightSysRailX = rightSysRailX,
    safeBottom    = safeBottom,
    topSafeY      = topSafeY,
    topLeftSafeY  = topLeftSafeY,
    zones         = zones,
    hud           = hud,
    respawn       = respawn,
    leaderboard   = leaderboard,
    gm            = gm,
  }
end

local function push_out_corner_rect(px, py, cx, cy, edgeX, edgeY, boundX, boundY, isLeftCorner, isBottomCorner)
  local vx = edgeX - cx
  local vy = edgeY - cy
  local bestT = math.huge

  if (isLeftCorner and vx < -1e-5) or ((not isLeftCorner) and vx > 1e-5) then
    local tx = (boundX - cx) / vx
    if tx > 0 then
      local iy = cy + vy * tx
      if (isBottomCorner and iy <= boundY + 1e-5) or ((not isBottomCorner) and iy >= boundY - 1e-5) then
        bestT = math.min(bestT, tx)
      end
    end
  end

  if (isBottomCorner and vy < -1e-5) or ((not isBottomCorner) and vy > 1e-5) then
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

  local dx = isLeftCorner and (boundX - px) or (px - boundX)
  local dy = isBottomCorner and (boundY - py) or (py - boundY)
  if dx < dy then
    return boundX, py
  end
  return px, boundY
end

function UiLayout.ClampLeaderArrow(edgeX, edgeY, layout, pad)
  layout = layout or UiLayout.Compute()
  local sw = layout.sw
  local sh = layout.sh
  local scale = layout.scale or 1.0
  local margin = (type(pad) == "number" and pad >= 0) and pad or (36 * scale)

  local leftBound = math.max(layout.safeX or 0, layout.leftSysRailX or 0)
  local rightBound = math.min(sw - (layout.safeX or 0), layout.rightSysRailX or sw)
  local minX = leftBound + margin
  local maxX = rightBound - margin
  if minX > maxX then
    minX = sw * 0.5
    maxX = sw * 0.5
  end

  local minY = (layout.safeBottom or 0) + margin
  local maxY = layout.topSafeY - margin
  if minY > maxY then
    minY = sh * 0.5
    maxY = sh * 0.5
  end

  local rawX = (type(edgeX) == "number" and edgeX == edgeX and edgeX > -math.huge and edgeX < math.huge) and edgeX or (sw * 0.5)
  local rawY = (type(edgeY) == "number" and edgeY == edgeY and edgeY > -math.huge and edgeY < math.huge) and edgeY or maxY

  local x = clamp(rawX, minX, maxX)
  local y = clamp(rawY, minY, maxY)

  local cx = sw * 0.5
  local cy = sh * 0.5

  local joy = layout.zones and layout.zones.joystick
  if joy then
    local joyRight = joy.x2 + margin
    local joyTop = joy.y2 + margin
    if x < joyRight and y < joyTop then
      x, y = push_out_corner_rect(x, y, cx, cy, rawX, rawY, joyRight, joyTop, true, true)
    end
  end

  local jump = layout.zones and layout.zones.jump
  if jump then
    local jumpLeft = jump.x1 - margin
    local jumpTop = jump.y2 + margin
    if x > jumpLeft and y < jumpTop then
      x, y = push_out_corner_rect(x, y, cx, cy, rawX, rawY, jumpLeft, jumpTop, false, true)
    end
  end

  local topLeft = layout.zones and layout.zones.topLeftSys
  if topLeft then
    local tlRight = topLeft.x2 + margin
    local tlBottom = topLeft.y1 - margin
    if tlBottom > minY and tlRight < maxX and x < tlRight and y > tlBottom then
      x, y = push_out_corner_rect(x, y, cx, cy, rawX, rawY, tlRight, tlBottom, true, false)
    end
  end

  x = clamp(x, minX, maxX)
  y = clamp(y, minY, maxY)
  return x, y
end

local LEADER_ARROW_FALLBACK_INSET_BASE = 48.0
local LEADER_ARROW_PAD_BASE = 46.0
local LEADER_ARROW_DIST_HALF_H_BASE = 11.0
local LEADER_ARROW_DIST_OFFSET_Y_BASE = 28.0

local function is_finite_num(v)
  return type(v) == "number" and v == v and v > -math.huge and v < math.huge
end

function UiLayout.ResolveLeaderArrowDistY(cy, layout)
  layout = layout or UiLayout.Compute()
  local scale = layout.scale or 1.0
  local minDistY = (layout.safeBottom or 0.0) + LEADER_ARROW_DIST_HALF_H_BASE * scale
  return math.max(minDistY, cy - LEADER_ARROW_DIST_OFFSET_Y_BASE * scale)
end

function UiLayout.ResolveLeaderArrowLayout(edgeX, edgeY, normX, normY, layout)
  layout = layout or UiLayout.Compute()
  local scale = layout.scale or 1.0
  local rawX = edgeX
  local rawY = edgeY
  if not is_finite_num(rawX) or not is_finite_num(rawY) then
    local nx = is_finite_num(normX) and normX or 0.0
    local ny = is_finite_num(normY) and normY or 0.0
    local inset = LEADER_ARROW_FALLBACK_INSET_BASE * scale
    rawX = layout.sw * 0.5 + nx * math.max(1.0, layout.sw * 0.5 - inset)
    rawY = layout.sh * 0.5 + ny * math.max(1.0, layout.sh * 0.5 - inset)
  end
  local cx, cy = UiLayout.ClampLeaderArrow(rawX, rawY, layout, LEADER_ARROW_PAD_BASE * scale)
  local distY = UiLayout.ResolveLeaderArrowDistY(cy, layout)
  return cx, cy, distY, rawX, rawY
end

return UiLayout
