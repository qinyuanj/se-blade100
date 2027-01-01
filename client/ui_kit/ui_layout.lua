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

local function compute_self_health_bar(sw, sh, scale, safeBottom, safeInnerW, zones, ringLeftLimit, ringRightLimit, ringSideMargin, ringBottomMargin)
  local barBottomMargin = safeBottom + clamp(10 * scale, 6, 16)
  local barHeight = clamp(48 * scale, 26, 58)
  local countsHeight = clamp(28 * scale, 16, 34)
  local countsBarGap = clamp(4 * scale, 2, 6)
  local ringBarGap = clamp(8 * scale, 4, 12)
  local barBorder = clamp(4 * scale, 2, 5)
  local baseExtraH = barBottomMargin + countsHeight + countsBarGap + barHeight + ringBarGap - ringBottomMargin
  local maxExtraH = math.max(0, zones.centerClear.y2 - math.max(1, sh * 0.01) - zones.centerClear.y1)
  local extraH = baseExtraH
  if extraH > maxExtraH and baseExtraH > 0 then
    local fit = maxExtraH / baseExtraH
    barBottomMargin = barBottomMargin * fit
    countsHeight = countsHeight * fit
    countsBarGap = countsBarGap * fit
    barHeight = barHeight * fit
    ringBarGap = ringBarGap * fit
    barBorder = math.max(1, barBorder * fit)
    extraH = barBottomMargin + countsHeight + countsBarGap + barHeight + ringBarGap - ringBottomMargin
  end
  if extraH < 0 then
    extraH = 0
  end
  local barCorridorLeft = ringLeftLimit + ringSideMargin
  local barCorridorRight = ringRightLimit - ringSideMargin
  local barCorridorW = barCorridorRight - barCorridorLeft
  local ratioW = safeInnerW * 0.31
  local minBarW = math.min(280 * scale, safeInnerW * 0.28)
  local maxBarW = math.max(minBarW, math.min(720 * scale, safeInnerW * 0.35))
  local barW = clamp(ratioW, minBarW, maxBarW)
  local barCx = sw * 0.5
  if barCorridorW >= 8 then
    barW = math.max(1, math.min(barW, barCorridorW))
    local minCx = barCorridorLeft + barW * 0.5
    local maxCx = barCorridorRight - barW * 0.5
    if minCx <= maxCx then
      barCx = clamp(sw * 0.5, minCx, maxCx)
    else
      barCx = (barCorridorLeft + barCorridorRight) * 0.5
    end
  else
    barW = math.max(1, math.min(barW, safeInnerW))
  end
  local countsW = math.max(1, math.min(barW, math.max(160 * scale, barW * 0.62)))
  local countsCy = barBottomMargin + countsHeight * 0.5
  local barCy = barBottomMargin + countsHeight + countsBarGap + barHeight * 0.5
  local feedbackW = math.max(1, math.min(barW * 0.92, safeInnerW))
  local feedbackH = math.max(16, math.min(40 * scale, barHeight * 0.9))
  local barInnerW = math.max(1, barW - 2 * barBorder)
  local barInnerH = math.max(1, barHeight - 2 * barBorder)
  return extraH, {
    center       = { x = barCx, y = barCy },
    size         = { w = barW, h = barHeight },
    innerSize    = { w = barInnerW, h = barInnerH },
    border       = barBorder,
    widthRatio   = barW / safeInnerW,
    bottomMargin = barBottomMargin,
    countsCenter = { x = barCx, y = countsCy },
    countsSize   = { w = countsW, h = countsHeight },
    feedbackAnchor = { x = barCx, y = barCy },
    feedbackSize   = { w = feedbackW, h = feedbackH },
    feedbackRise   = 14 * scale,
  }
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
  local jumpW = math.min(sw * 0.45, math.max(560 * coreScale, sw * 0.23))
  local jumpY2 = math.min(sh * 0.46, math.max(456 * coreScale, sh * 0.415))

  local sysRailW = math.max(safeX, math.min(sw * 0.16, 152 * coreScale))
  local leftSysRailX = sysRailW
  local rightSysRailX = sw - sysRailW
  -- CoreGui 左上返回/相机/购物车与右侧语音/聊天/表情为两块贴角固定像素局部区域：
  -- 按 coreScale 缩放并取完整线上包络（含图标间隙），不拉通整条全高侧轨。
  local nativeBarW = math.max(safeX, math.min(sw * 0.16, 168 * coreScale))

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
    rushCore = {
      cx     = sw - 455 * coreScale,
      cy     = 258 * coreScale,
      w      = 132 * coreScale,
      h      = 132 * coreScale,
      radius = 66 * coreScale,
    },
    topLeftSys = {
      x1 = 0,
      y1 = sh - 436 * coreScale,
      x2 = nativeBarW,
      y2 = sh,
    },
    topLeftHat = {
      x1 = 0,
      y1 = sh - 172 * coreScale,
      x2 = 360 * coreScale,
      y2 = sh,
    },
    topRightSys = {
      x1 = sw - nativeBarW,
      y1 = sh - 592 * coreScale,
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
  -- 底部同心环形 HUD：严格收在 centerClear.y1（左下原点坐标系下缘）之下、摇杆右缘与跳跃/滚动左缘之间。
  -- 状态胶囊分列环左右（5 个固定槽位），使外环可占满底部纵向带高而不被胶囊行压缩。
  local ringLeftLimit = math.max(zones.joystick.x2, leftSysRailX)
  local ringRightLimit = math.min(zones.jump.x1, zones.rollCore.cx - zones.rollCore.radius)
  local ringSideMargin = 10 * scale
  local ringBottomMargin = 18 * scale + safeBottom
  local ringBandTop = zones.centerClear.y1 - 4 * scale
  if ringBandTop - ringBottomMargin < 16 then
    ringBottomMargin = math.max(1, math.min(ringBottomMargin, zones.centerClear.y1 * 0.12))
  end
  local ringBandH

  -- 本人横向血条与刀数/击杀底栏占用底部安全带，环形 HUD 整体上移并保持既有外径与刻度几何。
  local extraH, selfHealthBar = compute_self_health_bar(
    sw, sh, scale, safeBottom, safeInnerW, zones, ringLeftLimit, ringRightLimit, ringSideMargin, ringBottomMargin
  )
  zones.centerClear.y1 = zones.centerClear.y1 + extraH
  ringBottomMargin = ringBottomMargin + extraH
  ringBandTop = zones.centerClear.y1 - 4 * scale
  ringBandH = math.max(8, ringBandTop - ringBottomMargin)

  local ringCorridorW = math.max(8, math.min(sw - 2, ringRightLimit - ringLeftLimit - 2 * ringSideMargin))
  local capsuleSideGap = 8 * scale
  local capsuleMinSideW = 76 * scale
  local capsuleMaxSideW = 156 * scale
  local ringSideReserve = 2 * (capsuleMinSideW + capsuleSideGap)
  local ringOuterDiameter = math.min(252 * scale, ringBandH, ringCorridorW - ringSideReserve)
  local maxRingDiameter = math.max(8, math.min(ringCorridorW, ringBandH, sw - 2, sh - 2))
  ringOuterDiameter = clamp(ringOuterDiameter, 8, maxRingDiameter)
  local ringCxMin = ringLeftLimit + ringSideMargin + ringOuterDiameter * 0.5
  local ringCxMax = ringRightLimit - ringSideMargin - ringOuterDiameter * 0.5
  local ringCx = (ringCxMin <= ringCxMax) and clamp(sw * 0.5, ringCxMin, ringCxMax) or ((ringLeftLimit + ringRightLimit) * 0.5)
  ringCx = clamp(ringCx, ringOuterDiameter * 0.5, sw - ringOuterDiameter * 0.5)
  local ringCy = clamp(ringBottomMargin + ringBandH * 0.5, ringOuterDiameter * 0.5, sh - ringOuterDiameter * 0.5)

  local capsuleGapY = math.min(4 * scale, ringBandH * 0.08)
  local capsuleH = math.max(1, math.min(32 * scale, (ringBandH - 4 * capsuleGapY) / 3))
  local capsuleStepY = capsuleH + capsuleGapY
  local capsuleLeftAvail = ringCx - ringOuterDiameter * 0.5 - ringLeftLimit - ringSideMargin - capsuleSideGap
  local capsuleRightAvail = ringRightLimit - ringSideMargin - (ringCx + ringOuterDiameter * 0.5) - capsuleSideGap
  local capsuleW = math.max(1, math.min(capsuleMaxSideW, capsuleLeftAvail, capsuleRightAvail))
  local capsuleLeftX = ringCx - ringOuterDiameter * 0.5 - capsuleSideGap - capsuleW * 0.5
  local capsuleRightX = ringCx + ringOuterDiameter * 0.5 + capsuleSideGap + capsuleW * 0.5

  local outerR = ringOuterDiameter * 0.5
  local bladeTickLength = clamp(ringOuterDiameter * 0.125, math.min(8 * scale, outerR * 0.28), 32 * scale)
  bladeTickLength = math.max(1, math.min(bladeTickLength, outerR * 0.35))
  local bladeTickMinW = math.max(1, math.min(math.max(2, 3.5 * scale), bladeTickLength * 0.45))
  local bladeTickMaxW = math.max(bladeTickMinW, math.min(14 * scale, bladeTickLength * 0.65))
  local tickOuterCenterRMin = math.sqrt(math.max(0.25, outerR ^ 2 - (bladeTickMaxW * 0.5) ^ 2))
  local hpRingGap = math.min(math.max(2, 5 * scale), math.max(0.5, (tickOuterCenterRMin - bladeTickLength) * 0.2))
  local hpRingR = math.max(1, math.min(outerR - 1, tickOuterCenterRMin - bladeTickLength - hpRingGap))
  local hpRingDiameter = math.min(ringOuterDiameter - 1, 2 * hpRingR)
  if hpRingDiameter <= 1 then
    hpRingDiameter = math.max(0.5, ringOuterDiameter * 0.55)
  end
  local centerInnerDiameter = math.max(0.25, hpRingDiameter * 0.78)
  -- 跳字独占右侧胶囊列最下空槽（row = -1）：与外圈刻度、5 枚状态胶囊、centerClear 及原生操作区严格分离。
  local hpDeltaSizeW = math.max(1, math.min(120 * scale, ringOuterDiameter * 0.56, capsuleW))
  local hpDeltaSizeH = math.max(1, math.min(32 * scale, math.max(14 * scale, centerInnerDiameter * 0.24), capsuleH))
  local hpDeltaX = ringCx + outerR + capsuleSideGap + hpDeltaSizeW * 0.5
  local hpDeltaY = ringCy - capsuleStepY

  -- 左榜位于左上局部原生栏右侧并贴屏幕顶；右栏（折叠属性入口 + 属性面板 + 右下集群）收在右局部原生栏与中央净空之间的走廊。
  local colGap = math.max(4, 8 * scale)
  local leftColLeft = zones.topLeftSys.x2 + colGap
  local leftColRight = zones.centerClear.x1 - colGap
  local rightColLeft = zones.centerClear.x2 + colGap
  local rightColRight = math.min(rightSysRailX, zones.topRightSys.x1) - colGap
  local rightCorridorW = math.max(1, rightColRight - rightColLeft)
  local rightColCenterX = (rightColLeft + rightColRight) * 0.5
  local topMargin = math.max(4, 12 * scale)
  local upperTopY = sh - topMargin

  local clusterBottom = zones.jump.y2 + colGap
  local availAboveCluster = math.max(4, upperTopY - clusterBottom)
  local skillColGap = math.min(12 * scale, rightCorridorW * 0.08)
  local skillD = math.max(1, math.min(120 * scale, (rightCorridorW - skillColGap) * 0.5, availAboveCluster * 0.20))
  local skillRowGap = math.max(2, math.min(12 * scale, skillD * 0.14))
  local itemTarget = math.max(80, math.min(120, 120 * scale))
  local itemSize = math.max(1, math.min(itemTarget, rightCorridorW, availAboveCluster * 0.24))
  local skillCenterY = clamp(clusterBottom + itemSize + skillRowGap + skillD * 0.5, skillD * 0.5, sh - skillD * 0.5)
  local skillDefenseCenterX = clamp(rightColLeft + skillD * 0.5, skillD * 0.5, sw - skillD * 0.5)
  local skillAttackCenterX = clamp(rightColRight - skillD * 0.5, skillD * 0.5, sw - skillD * 0.5)
  local skillReserveArea = {
    x1 = math.min(skillDefenseCenterX, skillAttackCenterX) - skillD * 0.5,
    y1 = skillCenterY - skillD * 0.5,
    x2 = math.max(skillDefenseCenterX, skillAttackCenterX) + skillD * 0.5,
    y2 = skillCenterY + skillD * 0.5,
  }
  local clusterTop = clusterBottom + itemSize + skillRowGap + skillD

  local useItemW = itemSize
  local useItemH = itemSize
  local useItemCenterX = clamp(rightColCenterX, useItemW * 0.5, sw - useItemW * 0.5)
  local useItemCenterY = clamp(clusterBottom + useItemH * 0.5, useItemH * 0.5, sh - useItemH * 0.5)

  local rightSecGap = math.max(3, 6 * scale)
  local rightItemGap = math.max(4, 8 * scale)
  local miniBoardW = math.max(1, math.min(280 * scale, leftColRight - leftColLeft, railInnerW))
  local miniBoardTop = math.min(upperTopY, zones.topLeftHat.y1 - colGap)
  local miniBoardH = math.max(1, math.min(176 * scale, miniBoardTop - zones.joystick.y2 - colGap))
  local miniBoardCenterX = clamp(leftColLeft + miniBoardW * 0.5, miniBoardW * 0.5, sw - miniBoardW * 0.5)
  local miniBoardCenterY = clamp(miniBoardTop - miniBoardH * 0.5, miniBoardH * 0.5, sh - miniBoardH * 0.5)
  local miniBoardBottom = miniBoardTop - miniBoardH

  local skillHintGap = math.max(4, 6 * scale)
  local skillHintH = clamp(34 * scale, 22, 40 * scale)
  local skillHintReserve = skillHintH + 2 * skillHintGap
  local upperBudget = math.max(1, upperTopY - (clusterTop + math.max(rightItemGap, skillHintReserve)))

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
  local statsGridW = math.max(1, math.min(rightCorridorW, 320 * scale))
  local statsToggleW = math.max(1, math.min(196 * scale, statsGridW))
  local statsToggleCenterX = clamp(rightColCenterX, statsToggleW * 0.5, sw - statsToggleW * 0.5)
  local statsToggleCenterY = clamp(statsTopY - statsToggleH * 0.5, statsToggleH * 0.5, sh - statsToggleH * 0.5)

  local statsGridGapX = math.min(8 * scale, statsGridW * 0.05)
  local statsCellW = math.max(1, (statsGridW - 2 * statsGridPad - statsGridGapX) * 0.5)
  local statsGridTop = statsTopY - statsToggleH - rightSecGap
  local statsGridCenterX = clamp(rightColCenterX, statsGridW * 0.5, sw - statsGridW * 0.5)
  local statsGridCenterY = clamp(statsGridTop - statsGridH * 0.5, statsGridH * 0.5, sh - statsGridH * 0.5)

  local fxBannerGap = math.max(4, 8 * scale)
  local fxBannerMinBottom = zones.centerClear.y2 + fxBannerGap
  local fxBannerMaxTop = math.min(topSafeY, sh - 4 * scale) - fxBannerGap * 0.5
  local fxBannerH = math.min(68 * scale, math.max(1, fxBannerMaxTop - fxBannerMinBottom))
  local fxBannerCenterY = clamp((fxBannerMinBottom + fxBannerMaxTop) * 0.5, fxBannerH * 0.5 + 1, sh - fxBannerH * 0.5 - 1)
  local miniBoardRight = miniBoardCenterX + miniBoardW * 0.5
  local statsLeft = math.min(statsGridCenterX - statsGridW * 0.5, statsToggleCenterX - statsToggleW * 0.5)
  local maxBannerHalf = math.min(
    math.min(statsLeft, zones.centerClear.x2) - sw * 0.5,
    sw * 0.5 - math.max(miniBoardRight, zones.centerClear.x1)
  ) - fxBannerGap
  local maxBannerW = maxBannerHalf > 0 and (2 * maxBannerHalf) or 1
  local fxBannerW = math.max(1, math.min(820 * scale, sw * 0.48, maxBannerW, railInnerW))

  local tutorialBannerW = math.max(1, math.min(640 * scale, sw * 0.52, railInnerW))
  local tutorialBannerH = math.max(1, math.min(64 * scale, math.max(36 * scale, sh * 0.062)))
  local tutorialBannerCenterX = sw * 0.5
  local tutorialBannerCenterY = upperTopY - tutorialBannerH * 0.5
  local tutorialFeedbackW = math.max(1, math.min(520 * scale, sw * 0.48, railInnerW))
  local tutorialFeedbackH = math.max(1, math.min(38 * scale, math.max(24 * scale, sh * 0.035)))
  local tutorialFeedbackCenterY = tutorialBannerCenterY - tutorialBannerH * 0.5 - 6 * scale - tutorialFeedbackH * 0.5
  local tutorialProtectionW = math.max(1, math.min(220 * scale, miniBoardW))
  local tutorialProtectionH = math.max(1, math.min(44 * scale, math.max(28 * scale, miniBoardH * 0.32)))
  local tutorialProtectionCenterX = miniBoardCenterX
  local tutorialProtectionCenterY = miniBoardTop - tutorialProtectionH * 0.5
  local tutorialSkipW = math.max(1, math.min(132 * scale, statsToggleW))
  local tutorialSkipH = math.max(1, math.min(46 * scale, statsToggleH))
  local tutorialSkipCenterX = statsToggleCenterX
  local tutorialSkipCenterY = statsToggleCenterY
  local tutorialRelearnW = math.max(1, math.min(150 * scale, miniBoardW))
  local tutorialRelearnH = math.max(1, math.min(42 * scale, statsToggleH))
  local tutorialRelearnCenterX = miniBoardCenterX
  local tutorialRelearnCenterY = miniBoardBottom - 8 * scale - tutorialRelearnH * 0.5

  local hud = {
    ringCenter          = { x = ringCx, y = ringCy },
    ringOuterDiameter   = ringOuterDiameter,
    hpRingDiameter      = hpRingDiameter,
    centerInnerDiameter = centerInnerDiameter,
    reforgeRingSize     = centerInnerDiameter * 0.19,
    bladeTickLength     = bladeTickLength,
    bladeTickMinW       = bladeTickMinW,
    bladeTickMaxW       = bladeTickMaxW,
    selfHealthBar       = selfHealthBar,
    capsules            = {
      pillW   = capsuleW,
      pillH   = capsuleH,
      leftX   = capsuleLeftX,
      rightX  = capsuleRightX,
      stepY   = capsuleStepY,
      centerY = ringCy,
    },
    statusCapsuleArea = {
      x1 = math.min(capsuleLeftX - capsuleW * 0.5,
        selfHealthBar.center.x - selfHealthBar.size.w * 0.5,
        selfHealthBar.center.x - selfHealthBar.countsSize.w * 0.5),
      y1 = math.min(ringBottomMargin, selfHealthBar.bottomMargin),
      x2 = math.max(capsuleRightX + capsuleW * 0.5,
        selfHealthBar.center.x + selfHealthBar.size.w * 0.5,
        selfHealthBar.center.x + selfHealthBar.countsSize.w * 0.5),
      y2 = ringBandTop,
    },
    hpDeltaAnchor       = { x = hpDeltaX, y = hpDeltaY },
    hpDeltaSize         = { w = hpDeltaSizeW, h = hpDeltaSizeH },
    statsToggleCenter = { x = statsToggleCenterX, y = statsToggleCenterY },
    statsToggleSize   = { w = statsToggleW, h = statsToggleH },
    statsPanelCenter  = { x = statsGridCenterX, y = statsGridCenterY },
    statsPanelSize    = { w = statsGridW, h = statsGridH },
    statsGridPad      = statsGridPad,
    statsGridGapX     = statsGridGapX,
    statsGridGapY     = statsGridGapY,
    statsColCenter    = { x = statsGridCenterX, y = statsGridCenterY },
    skillHint         = { height = skillHintH, gap = skillHintGap },
    statsItemStepY    = statsCellH + statsGridGapY,
    statsItemSize     = { w = statsCellW, h = statsCellH },
    useItemCenter     = { x = useItemCenterX, y = useItemCenterY },
    useItemSize       = { w = useItemW, h = useItemH },
    skills            = {
      attack = {
        center = { x = skillAttackCenterX, y = skillCenterY },
        size = { w = skillD, h = skillD },
        diameter = skillD,
        keyHint = "Q",
      },
      defense = {
        center = { x = skillDefenseCenterX, y = skillCenterY },
        size = { w = skillD, h = skillD },
        diameter = skillD,
        keyHint = "R",
      },
      reserveArea = skillReserveArea,
    },
    fxBannerCenter    = { x = sw * 0.5, y = fxBannerCenterY },
    fxBannerSize      = { w = fxBannerW, h = fxBannerH },
    miniBoardCenter   = { x = miniBoardCenterX, y = miniBoardCenterY },
    miniBoardSize     = { w = miniBoardW, h = miniBoardH },
    tutorial = {
      bannerCenter     = { x = tutorialBannerCenterX, y = tutorialBannerCenterY },
      bannerSize       = { w = tutorialBannerW, h = tutorialBannerH },
      feedbackCenter   = { x = tutorialBannerCenterX, y = tutorialFeedbackCenterY },
      feedbackSize     = { w = tutorialFeedbackW, h = tutorialFeedbackH },
      protectionCenter = { x = tutorialProtectionCenterX, y = tutorialProtectionCenterY },
      protectionSize   = { w = tutorialProtectionW, h = tutorialProtectionH },
      skipCenter       = { x = tutorialSkipCenterX, y = tutorialSkipCenterY },
      skipSize         = { w = tutorialSkipW, h = tutorialSkipH },
      relearnCenter    = { x = tutorialRelearnCenterX, y = tutorialRelearnCenterY },
      relearnSize      = { w = tutorialRelearnW, h = tutorialRelearnH },
      targetHighlightSize = math.max(1, 78 * scale),
      targetIconSize      = math.max(1, 44 * scale),
      targetArrowSize     = math.max(1, 38 * scale),
    },
  }

  local respawnSafeSide = math.max(safeX, nativeBarW + colGap)
  local availRespawnW = math.max(1, sw - 2 * respawnSafeSide)
  local respawnModalW = math.min(availRespawnW, 2280 * scale)
  local respawnBottomY = math.max(0, safeBottom)
  local hatClearTopY = zones.topLeftHat.y1 - math.max(4, 8 * scale)
  local respawnTopY = math.max(respawnBottomY + 1, math.min(topSafeY, hatClearTopY))
  local respawnModalH = math.max(1, respawnTopY - respawnBottomY)
  local respawnCenterY = respawnBottomY + respawnModalH * 0.5
  local respawnPad = math.min(14 * scale, respawnModalW * 0.02, respawnModalH * 0.02)
  local respawnGap = math.min(12 * scale, respawnModalW * 0.015, respawnModalH * 0.02)
  local innerW = math.max(2, respawnModalW - 2 * respawnPad)
  local innerH = math.max(2, respawnModalH - 2 * respawnPad)
  local respawnLeftPanelW = math.max(1, math.floor((innerW - respawnGap) * 0.34))
  local respawnRightPanelW = math.max(1, innerW - respawnGap - respawnLeftPanelW)
  local panelCenterY = respawnModalH * 0.5
  local leftPanelCenterX = respawnPad + respawnLeftPanelW * 0.5
  local rightPanelCenterX = respawnPad + respawnLeftPanelW + respawnGap + respawnRightPanelW * 0.5

  local rightPad = math.min(10 * scale, respawnRightPanelW * 0.02, innerH * 0.02)
  local rightTitleH = math.min(38 * scale, math.max(1, innerH * 0.05))
  local rightGap = math.min(10 * scale, respawnRightPanelW * 0.015, innerH * 0.015)
  local rightContentH = math.max(1, innerH - 2 * rightPad - rightTitleH - rightGap)
  local rightBottomRowH = math.max(1, rightContentH * 0.25)
  local rightPermGridH = math.max(1, rightContentH - rightBottomRowH - 2 * rightGap)
  local rightRowH = math.max(1, (rightPermGridH - rightGap) / 2)
  local rightCellW = math.max(1, (respawnRightPanelW - 2 * rightPad - 2 * rightGap) / 3)

  local respawn = {
    safeSide      = respawnSafeSide,
    modalW        = respawnModalW,
    modalH        = respawnModalH,
    modalCenter   = { x = sw * 0.5, y = respawnCenterY },
    modalTopY     = respawnTopY,
    modalBottomY  = respawnBottomY,
    headerH       = rightTitleH,
    pad           = respawnPad,
    colGap        = respawnGap,
    sectionGap    = respawnGap,
    leftColW      = respawnLeftPanelW,
    rightColW     = respawnRightPanelW,
    leftPanel     = {
      x = leftPanelCenterX,
      y = panelCenterY,
      w = respawnLeftPanelW,
      h = innerH,
    },
    rightPanel    = {
      x = rightPanelCenterX,
      y = panelCenterY,
      w = respawnRightPanelW,
      h = innerH,
    },
    rightGrid     = {
      cols       = 3,
      rows       = 2,
      pad        = rightPad,
      gap        = rightGap,
      titleH     = rightTitleH,
      cellW      = rightCellW,
      rowH       = rightRowH,
      bottomRowH = rightBottomRowH,
      contentH   = rightContentH,
    },
  }

  local lbSafeH = math.max(1, sh - 2 * safeBottom)
  local lbAvailW = math.max(1, math.min(
    sw - 2 * safeX - math.min(32 * scale, safeInnerW * 0.1),
    sw - 2 * nativeBarW - math.max(4, 8 * scale)
  ))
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
  local gmLeftX = math.max(leftSysRailX, zones.topLeftSys.x2)
  local gmDrawerTop = math.min(miniBoardBottom, topLeftSafeY) - gmGap
  if gmDrawerTop < gmDrawerBottom + gmToggleH then
    gmDrawerTop = math.max(gmToggleH, miniBoardBottom - math.min(gmGap, 4 * scale))
    gmDrawerBottom = math.max(0, math.min(zones.joystick.y2, gmDrawerTop - gmToggleH))
  end
  local gmDrawerH = math.max(0, gmDrawerTop - gmDrawerBottom)
  local gmMinUsableW = math.min(180 * scale, railInnerW)
  local gmClearW = zones.centerClear.x1 - gmLeftX - math.min(gmGap, math.max(1, 2 * scale))
  local gmCompactFallback = gmClearW < gmMinUsableW
  local gmDrawerW = math.min(340 * scale, math.max(gmClearW, gmMinUsableW))
  gmDrawerW = math.max(0, math.min(gmDrawerW, railInnerW, sw - gmLeftX))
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
      x = clamp(gmLeftX + gmToggleSize.w * 0.5, gmToggleSize.w * 0.5, math.max(gmToggleSize.w * 0.5, sw - gmToggleSize.w * 0.5)),
      y = gmDrawerTop - gmToggleSize.h * 0.5,
    },
    drawerSize        = {
      w = gmDrawerW,
      h = gmDrawerH,
    },
    drawerCenter      = {
      x = gmLeftX + gmDrawerW * 0.5,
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

  local z = layout.zones
  local nativeLeftX = (z and z.topLeftSys and z.topLeftSys.x2) or 0
  local nativeRightX = (z and z.topRightSys and z.topRightSys.x1) or sw
  local leftBound = math.max(layout.safeX or 0, layout.leftSysRailX or 0, nativeLeftX)
  local rightBound = math.min(sw - (layout.safeX or 0), layout.rightSysRailX or sw, nativeRightX)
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

  local survival = layout.hud and layout.hud.statusCapsuleArea
  if survival and y < survival.y2 + margin and y > survival.y1 - margin
    and x > survival.x1 - margin and x < survival.x2 + margin then
    local leftMinX = math.max(minX, joy and (joy.x2 + margin) or minX)
    local rightMaxX = math.min(maxX, jump and (jump.x1 - margin) or maxX)
    local leftX = survival.x1 - margin
    local rightX = survival.x2 + margin
    local leftCan = leftX >= leftMinX - 1e-4
    local rightCan = rightX <= rightMaxX + 1e-4
    if leftCan and rightCan then
      if x < (survival.x1 + survival.x2) * 0.5 then
        x = leftX
      else
        x = rightX
      end
    elseif leftCan then
      x = leftX
    elseif rightCan then
      x = rightX
    else
      local cc = layout.zones and layout.zones.centerClear
      local leftRailY = joy and (joy.y2 + margin) or y
      local rightRailY = jump and (jump.y2 + margin) or y
      if cc and minX <= cc.x1 - margin + 1e-4 and leftRailY <= maxY then
        x = minX
        y = math.max(y, leftRailY)
      elseif cc and maxX >= cc.x2 + margin - 1e-4 and rightRailY <= maxY then
        x = maxX
        y = math.max(y, rightRailY)
      else
        x = (x < (survival.x1 + survival.x2) * 0.5) and leftMinX or rightMaxX
      end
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
