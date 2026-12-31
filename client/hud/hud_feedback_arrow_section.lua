local UiStyle       = require("client.ui_kit.api").UiStyle
local UiLayout      = require("client.ui_kit.api").UiLayout
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives
local CombatJuice2D = require("client.ui_kit.api").CombatJuice2D
local SessionUiTips = require("client.hud.session_ui_tips")

local STYLE = UiStyle.STYLE
local COLOR = UiStyle.COLOR

local BANNER_DURATION = SessionUiTips.DURATION_BANNER
local WHITE_TIP_MIN_DURATION = SessionUiTips.DURATION_NORMAL
local WHITE_TIP_FONT_BASE = 32
local WHITE_TIP_FONT_MIN = 22
local WHITE_TIP_TEXT_COLOR = { r = 255, g = 255, b = 255, a = 255, _euiKind = "Color" }
local WHITE_TIP_BG_COLOR = { r = 16, g = 22, b = 34, a = 255, _euiKind = "Color" }
local WHITE_TIP_BG_OPACITY = 0.72
local TIP_THROTTLE_SECONDS = 0.8
local FCT_POOL_SIZE = CombatJuice2D.FCT_POOL_SIZE
local FCT_OUTLINE_COLOR = CombatJuice2D.FCT_OUTLINE_COLOR

local floor = math.floor
local abs = math.abs
local max = math.max
local min = math.min

local scale_font = EuiPrimitives.scaled_font
local is_finite_number = EuiPrimitives.is_finite_number
local to_round_int = EuiPrimitives.to_round_int
local to_finite = EuiPrimitives.to_finite
local color_key = EuiPrimitives.color_key

local set_visible = EuiPrimitives.set_visible
local set_text = EuiPrimitives.set_text
local set_color = EuiPrimitives.set_color
local set_opacity = EuiPrimitives.set_opacity
local set_position = EuiPrimitives.set_position
local set_rotation = EuiPrimitives.set_rotation
local set_size = EuiPrimitives.set_size
local set_font_size = EuiPrimitives.set_font_size
local set_rect = EuiPrimitives.set_rect
local relayout_label = EuiPrimitives.relayout_label

local HudFeedbackArrowSection = {}
HudFeedbackArrowSection.__index = HudFeedbackArrowSection

local function compute_fx_banner_metrics(layout)
  local scale = layout.scale or 1.0
  local hud = layout.hud
  local fxW, fxH = hud.fxBannerSize.w, hud.fxBannerSize.h
  local fxBorder = min(6 * scale, max(0, min(fxW, fxH) * 0.15))
  local fxInnerW = max(1, fxW - fxBorder)
  local fxInnerH = max(1, fxH - fxBorder)
  local fxTagW = max(1, min(72 * scale, fxInnerW * 0.22))
  local fxTagH = max(1, min(34 * scale, fxInnerH * 0.76))
  local fxTagPad = min(10 * scale, fxInnerW * 0.04)
  local fxTagCx = fxTagPad + fxTagW * 0.5
  local fxLabelLeft = fxTagPad + fxTagW + fxTagPad
  local fxLabelW = max(1, fxInnerW - fxLabelLeft - fxTagPad)
  local fxLabelCx = fxLabelLeft + fxLabelW * 0.5
  local fxLabelH = max(1, fxInnerH - min(8 * scale, fxInnerH * 0.18))
  return {
    fxW = fxW,
    fxH = fxH,
    fxInnerW = fxInnerW,
    fxInnerH = fxInnerH,
    fxTagW = fxTagW,
    fxTagH = fxTagH,
    fxTagCx = fxTagCx,
    fxLabelCx = fxLabelCx,
    fxLabelW = fxLabelW,
    fxLabelH = fxLabelH,
  }
end

local function compute_white_tip_metrics(layout)
  local scale = layout.scale or 1.0
  local sw, sh = layout.sw, layout.sh
  local hud = layout.hud
  local safeX = layout.safeX or 0
  local tipH = max(36, floor(54 * scale + 0.5))
  local maxW = max(1, sw - 2 * safeX)
  local tipW = max(1, min(maxW, max(hud.fxBannerSize.w, floor(760 * scale + 0.5))))
  local gap = max(6, floor(10 * scale + 0.5))
  local fxBottom = hud.fxBannerCenter.y - hud.fxBannerSize.h * 0.5
  local desiredY = fxBottom - gap - tipH * 0.5
  local minY = tipH * 0.5 + 8
  local maxY = sh - tipH * 0.5 - 8
  local tipY = (minY <= maxY) and max(minY, min(maxY, desiredY)) or (sh * 0.5)
  local tipFs = scale_font(WHITE_TIP_FONT_BASE, scale, WHITE_TIP_FONT_MIN)
  local tipLblW = max(1, tipW - min(28 * scale, tipW * 0.1))
  local tipLblH = max(1, tipH - min(8 * scale, tipH * 0.16))
  return {
    x = sw * 0.5,
    y = tipY,
    w = tipW,
    h = tipH,
    fontSize = tipFs,
    lblW = tipLblW,
    lblH = tipLblH,
  }
end

function HudFeedbackArrowSection.new()
  local self = setmetatable({}, HudFeedbackArrowSection)
  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self._tipLastAt = {}
  self._lastNow = nil
  self._localUserId = nil
  self._bannerExpireAt = nil
  self._bannerRemain = 0
  self._bannerPriority = 0
  self._whiteTipExpireAt = nil
  self._whiteTipRemain = 0
  self._arrowLayout = nil
  self._lastArrowSpec = nil
  self._lastArrowScale = nil
  self._suppressed = false
  self._juice = nil
  self._showTipsFn = nil
  return self
end

function HudFeedbackArrowSection:init(opts)
  local world = opts.world
  local parent = opts.parent
  local rootNode = opts.rootNode
  local api = opts.api
  local layout = opts.layout
  local scale = layout.scale
  local hud = layout.hud

  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self._tipLastAt = {}
  self._lastNow = nil
  self._localUserId = opts.localUserId
  self._bannerExpireAt = nil
  self._bannerRemain = 0
  self._bannerPriority = 0
  self._whiteTipExpireAt = nil
  self._whiteTipRemain = 0
  self._arrowLayout = nil
  self._lastArrowSpec = nil
  self._lastArrowScale = nil
  self._suppressed = false
  self._showTipsFn = opts.showTipsFn

  local bm = compute_fx_banner_metrics(layout)
  local panelFxBanner = UiStyle.CreateImage(world, {
    parent       = parent,
    name         = "panel_fxBanner",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.ICE_CYAN_BORDER_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = hud.fxBannerCenter.x,
    y            = hud.fxBannerCenter.y,
    w            = bm.fxW,
    h            = bm.fxH,
    visible      = false,
    touchEnabled = false,
    zOrder       = 30,
  }, api)
  local fxInner = UiStyle.CreateImage(world, {
    parent       = panelFxBanner,
    name         = "panel_fxBannerInner",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.ICE_DEEP_BG_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = bm.fxW * 0.5,
    y            = bm.fxH * 0.5,
    w            = bm.fxInnerW,
    h            = bm.fxInnerH,
    touchEnabled = false,
  }, api)
  local badgeFxTag = UiStyle.CreateImage(world, {
    parent       = fxInner,
    name         = "badge_fxBannerTag",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.CAP_BADGE_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = bm.fxTagCx,
    y            = bm.fxInnerH * 0.5,
    w            = bm.fxTagW,
    h            = bm.fxTagH,
    visible      = false,
    touchEnabled = false,
  }, api)
  local labelFxTag = UiStyle.CreateLabel(world, {
    parent       = badgeFxTag,
    name         = "label_fxBannerTag",
    text         = "播报",
    x            = bm.fxTagW * 0.5,
    y            = bm.fxTagH * 0.5,
    w            = bm.fxTagW,
    h            = bm.fxTagH,
    fontSize     = scale_font(STYLE.FONT_BADGE, scale),
    textColor    = STYLE.PARCHMENT_BG_COLOR,
    touchEnabled = false,
  }, api)
  local labelFxBanner = UiStyle.CreateLabel(world, {
    parent       = fxInner,
    name         = "label_fxBanner",
    text         = "",
    x            = bm.fxLabelCx,
    y            = bm.fxInnerH * 0.5,
    w            = bm.fxLabelW,
    h            = bm.fxLabelH,
    fontSize     = scale_font(STYLE.FONT_SUBTITLE, scale),
    textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
    outlineEnabled = true,
    outlineColor   = STYLE.ICE_OUTLINE_COLOR,
    outlineWidth   = 2,
    touchEnabled = false,
  }, api)
  self.nodes.panel_fxBanner = panelFxBanner
  self.nodes.panel_fxBannerInner = fxInner
  self.nodes.badge_fxBannerTag = badgeFxTag
  self.nodes.label_fxBannerTag = labelFxTag
  self.nodes.label_fxBanner = labelFxBanner
  self.cache.fxBannerVisible = false
  self.cache.fxBannerTagVisible = false
  self.cache.fxBannerText = ""
  self.cache.fxBannerTag = "播报"
  self.cache.fxBannerTagColor = color_key(STYLE.CAP_BADGE_COLOR)

  local wt = compute_white_tip_metrics(layout)
  local panelWhiteTip = UiStyle.CreateImage(world, {
    parent       = rootNode,
    name         = "panel_whiteTip",
    image        = STYLE.ASSET_SOLID,
    color        = WHITE_TIP_BG_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = wt.x,
    y            = wt.y,
    w            = wt.w,
    h            = wt.h,
    visible      = false,
    opacity      = WHITE_TIP_BG_OPACITY,
    touchEnabled = false,
    zOrder       = 80,
  }, api)
  local labelWhiteTip = UiStyle.CreateLabel(world, {
    parent         = panelWhiteTip,
    name           = "label_whiteTip",
    text           = "",
    x              = wt.w * 0.5,
    y              = wt.h * 0.5,
    w              = wt.lblW,
    h              = wt.lblH,
    fontSize       = wt.fontSize,
    textColor      = WHITE_TIP_TEXT_COLOR,
    outlineEnabled = true,
    outlineColor   = FCT_OUTLINE_COLOR,
    outlineWidth   = 3,
    touchEnabled   = false,
  }, api)
  self.nodes.panel_whiteTip = panelWhiteTip
  self.nodes.label_whiteTip = labelWhiteTip
  self.cache.whiteTipVisible = false
  self.cache.whiteTipText = ""

  local arrowSz = 42 * scale
  local imgLeaderArrow = UiStyle.CreateImage(world, {
    parent       = rootNode,
    name         = "img_leaderArrow",
    image        = STYLE.ASSET_ARROW,
    color        = STYLE.LEADER_RED_COLOR,
    x            = layout.sw * 0.5,
    y            = layout.topSafeY - 36 * scale,
    w            = arrowSz,
    h            = arrowSz,
    visible      = false,
    opacity      = 0.0,
    rotation     = 0,
    touchEnabled = false,
    zOrder       = 25,
  }, api)
  local distPillW, distPillH = 68 * scale, 22 * scale
  local bgLeaderArrowDist = UiStyle.CreateImage(world, {
    parent       = rootNode,
    name         = "bg_leaderArrowDist",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.LEADER_RED_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = layout.sw * 0.5,
    y            = layout.topSafeY - 64 * scale,
    w            = distPillW,
    h            = distPillH,
    visible      = false,
    opacity      = 0.0,
    touchEnabled = false,
    zOrder       = 25,
  }, api)
  local labelLeaderArrowDist = UiStyle.CreateLabel(world, {
    parent       = bgLeaderArrowDist,
    name         = "label_leaderArrowDist",
    text         = "0m",
    x            = distPillW * 0.5,
    y            = distPillH * 0.5,
    w            = distPillW,
    h            = distPillH,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.PARCHMENT_BG_COLOR,
    touchEnabled = false,
  }, api)

  self.nodes.img_leaderArrow = imgLeaderArrow
  self.nodes.bg_leaderArrowDist = bgLeaderArrowDist
  self.nodes.label_leaderArrowDist = labelLeaderArrowDist
  self.cache.arrowVisible = false
  self.cache.arrowOpacity = 0.0
  self.cache.arrowRotation = 0
  self.cache.arrowPos = { x = layout.sw * 0.5, y = layout.topSafeY - 36 * scale }
  self.cache.arrowDistPos = { x = layout.sw * 0.5, y = layout.topSafeY - 64 * scale }
  self.cache.arrowDistText = "0m"

  local vignetteImg = (UiStyle.ASSET and UiStyle.ASSET.WHITE_PIXEL) or STYLE.ASSET_SOLID
  local vThick = max(16, floor(56 * scale + 0.5))
  local fullW, fullH = layout.sw, layout.sh
  self.nodes.img_hitVignetteTop = UiStyle.CreateImage(world, {
    parent       = parent,
    name         = "img_hitVignetteTop",
    image        = vignetteImg,
    color        = COLOR.HIT_VIGNETTE,
    stretchArea  = STYLE.SA_PANEL,
    x            = fullW * 0.5,
    y            = fullH - vThick * 0.5,
    w            = fullW,
    h            = vThick,
    visible      = false,
    opacity      = 0.0,
    touchEnabled = false,
    zOrder       = 40,
  }, api)
  self.nodes.img_hitVignetteBottom = UiStyle.CreateImage(world, {
    parent       = parent,
    name         = "img_hitVignetteBottom",
    image        = vignetteImg,
    color        = COLOR.HIT_VIGNETTE,
    stretchArea  = STYLE.SA_PANEL,
    x            = fullW * 0.5,
    y            = vThick * 0.5,
    w            = fullW,
    h            = vThick,
    visible      = false,
    opacity      = 0.0,
    touchEnabled = false,
    zOrder       = 40,
  }, api)
  self.nodes.img_hitVignetteLeft = UiStyle.CreateImage(world, {
    parent       = parent,
    name         = "img_hitVignetteLeft",
    image        = vignetteImg,
    color        = COLOR.HIT_VIGNETTE,
    stretchArea  = STYLE.SA_PANEL,
    x            = vThick * 0.5,
    y            = fullH * 0.5,
    w            = vThick,
    h            = fullH,
    visible      = false,
    opacity      = 0.0,
    touchEnabled = false,
    zOrder       = 40,
  }, api)
  self.nodes.img_hitVignetteRight = UiStyle.CreateImage(world, {
    parent       = parent,
    name         = "img_hitVignetteRight",
    image        = vignetteImg,
    color        = COLOR.HIT_VIGNETTE,
    stretchArea  = STYLE.SA_PANEL,
    x            = fullW - vThick * 0.5,
    y            = fullH * 0.5,
    w            = vThick,
    h            = fullH,
    visible      = false,
    opacity      = 0.0,
    touchEnabled = false,
    zOrder       = 40,
  }, api)

  self.nodes.fctLabels = {}
  local fctW = max(120, floor(240 * scale + 0.5))
  local fctH = max(24, floor(48 * scale + 0.5))
  local fctInitFs = scale_font(26, scale)
  local initX, initY = fullW * 0.5, fullH * 0.5
  for i = 1, FCT_POOL_SIZE do
    local fctName = "label_fct_" .. tostring(i)
    local fctNode = UiStyle.CreateLabel(world, {
      parent         = parent,
      name           = fctName,
      text           = "",
      x              = initX,
      y              = initY,
      w              = fctW,
      h              = fctH,
      anchor         = { x = 0.5, y = 0.5 },
      fontSize       = fctInitFs,
      textColor      = COLOR.FCT_ATTACK,
      outlineEnabled = true,
      outlineColor   = FCT_OUTLINE_COLOR,
      outlineWidth   = 2,
      visible        = false,
      opacity        = 0.0,
      touchEnabled   = false,
      zOrder         = 45,
    }, api)
    self.nodes[fctName] = fctNode
    self.nodes.fctLabels[i] = fctNode
  end

  local juiceNodes = {
    img_hitVignetteTop    = self.nodes.img_hitVignetteTop,
    img_hitVignetteBottom = self.nodes.img_hitVignetteBottom,
    img_hitVignetteLeft   = self.nodes.img_hitVignetteLeft,
    img_hitVignetteRight  = self.nodes.img_hitVignetteRight,
    fctLabels             = self.nodes.fctLabels,
  }
  if type(opts.juiceHostNodes) == "table" then
    juiceNodes.bar_hpGhost = opts.juiceHostNodes.bar_hpGhost
    juiceNodes.bar_selfHealthGhost = opts.juiceHostNodes.bar_selfHealthGhost
    juiceNodes.bar_hpFlash = opts.juiceHostNodes.bar_hpFlash
    juiceNodes.label_hpDelta = opts.juiceHostNodes.label_hpDelta
  end

  self._juice = CombatJuice2D.new({
    nodes       = juiceNodes,
    api         = api,
    layout      = layout,
    localUserId = opts.localUserId,
    projectWorldToUi = opts.projectWorldToUi,
  })

  return self.nodes
end

function HudFeedbackArrowSection:set_local_user_id(localUserId)
  self._localUserId = localUserId
  if self._juice then
    self._juice:set_local_user_id(localUserId)
  end
end

function HudFeedbackArrowSection:clear_fct()
  if self._juice then
    self._juice:clear_fct()
  end
end

function HudFeedbackArrowSection:reset_hp_feedback()
  if self._juice then
    self._juice:reset_hp_feedback()
  end
end

function HudFeedbackArrowSection:sync_hp(health, maxHealth, now)
  if is_finite_number(now) then
    self._lastNow = now
  end
  if self._juice then
    return self._juice:sync_hp(health, maxHealth, now)
  end
  return nil, nil, nil
end

function HudFeedbackArrowSection:apply_layout(layout, oldSw, oldSh, api, deferFctPosition)
  local nodes = self.nodes
  local cache = self.cache
  local layoutCache = self._layoutCache
  local hud = layout.hud
  local scale = layout.scale
  local fsSub = scale_font(STYLE.FONT_SUBTITLE, scale)
  local fsBadge = scale_font(STYLE.FONT_BADGE, scale)
  local fsMicro = scale_font(STYLE.FONT_MICRO, scale)

  local bm = compute_fx_banner_metrics(layout)
  set_rect(layoutCache, "panel_fxBanner", nodes.panel_fxBanner, hud.fxBannerCenter.x, hud.fxBannerCenter.y, bm.fxW, bm.fxH, api)
  set_rect(layoutCache, "panel_fxBannerInner", nodes.panel_fxBannerInner, bm.fxW * 0.5, bm.fxH * 0.5, bm.fxInnerW, bm.fxInnerH, api)
  set_rect(layoutCache, "badge_fxBannerTag", nodes.badge_fxBannerTag, bm.fxTagCx, bm.fxInnerH * 0.5, bm.fxTagW, bm.fxTagH, api)
  relayout_label(layoutCache, "label_fxBannerTag", nodes.label_fxBannerTag, bm.fxTagW * 0.5, bm.fxTagH * 0.5, bm.fxTagW, bm.fxTagH, fsBadge, api)
  relayout_label(layoutCache, "label_fxBanner", nodes.label_fxBanner, bm.fxLabelCx, bm.fxInnerH * 0.5, bm.fxLabelW, bm.fxLabelH, fsSub, api)

  local wt = compute_white_tip_metrics(layout)
  set_rect(layoutCache, "panel_whiteTip", nodes.panel_whiteTip, wt.x, wt.y, wt.w, wt.h, api)
  relayout_label(layoutCache, "label_whiteTip", nodes.label_whiteTip, wt.w * 0.5, wt.h * 0.5, wt.lblW, wt.lblH, wt.fontSize, api)

  self._arrowLayout = nil
  self._lastArrowScale = scale

  local arrowSz = 42 * scale
  local distPillW, distPillH = 68 * scale, 22 * scale
  set_size(cache, "arrowSize", nodes.img_leaderArrow, arrowSz, arrowSz, api)
  set_size(cache, "arrowDistSize", nodes.bg_leaderArrowDist, distPillW, distPillH, api)
  set_size(cache, "arrowDistLabelSize", nodes.label_leaderArrowDist, distPillW, distPillH, api)
  set_position(cache, "arrowDistLabelPos", nodes.label_leaderArrowDist, distPillW * 0.5, distPillH * 0.5, api, 0.5)
  set_font_size(cache, "arrowDistFontSize", nodes.label_leaderArrowDist, fsMicro)

  local spec = self._lastArrowSpec
  if type(spec) == "table" then
    local nextSpec = {}
    for k, v in pairs(spec) do
      nextSpec[k] = v
    end
    local edgeX = is_finite_number(spec.rawEdgeX) and spec.rawEdgeX or spec.edgeX
    local edgeY = is_finite_number(spec.rawEdgeY) and spec.rawEdgeY or spec.edgeY
    if is_finite_number(edgeX) and is_finite_number(edgeY) then
      local refW = (is_finite_number(spec.viewportWidth) and spec.viewportWidth > 0) and spec.viewportWidth or oldSw
      local refH = (is_finite_number(spec.viewportHeight) and spec.viewportHeight > 0) and spec.viewportHeight or oldSh
      if is_finite_number(refW) and refW > 0 and is_finite_number(refH) and refH > 0 then
        edgeX = edgeX * (layout.sw / refW)
        edgeY = edgeY * (layout.sh / refH)
      end
      nextSpec.edgeX = edgeX
      nextSpec.edgeY = edgeY
      nextSpec.rawEdgeX = edgeX
      nextSpec.rawEdgeY = edgeY
    end
    nextSpec.clamped = nil
    nextSpec.clampedX = nil
    nextSpec.clampedY = nil
    nextSpec.distY = nil
    nextSpec.viewportWidth = layout.sw
    nextSpec.viewportHeight = layout.sh
    self._lastArrowSpec = nextSpec

    if self._suppressed ~= true and nextSpec.visible == true then
      local cx, cy, distY = UiLayout.ResolveLeaderArrowLayout(
        edgeX,
        edgeY,
        nextSpec.normX,
        nextSpec.normY,
        layout
      )
      set_position(cache, "arrowPos", nodes.img_leaderArrow, cx, cy, api, 0.5)
      set_position(cache, "arrowDistPos", nodes.bg_leaderArrowDist, cx, distY, api, 0.5)
    end
  end

  if self._juice and self._juice.Relayout then
    self._juice:Relayout(layout, deferFctPosition)
  end
end

function HudFeedbackArrowSection:update_leader_arrow(arrowSpec, baseLayout, api)
  local nodes = self.nodes
  local cache = self.cache
  local layout = baseLayout

  self._lastArrowSpec = arrowSpec
  if self._suppressed == true or type(arrowSpec) ~= "table" or arrowSpec.visible ~= true then
    if cache.arrowVisible ~= false or cache.arrowDistVisible ~= false then
      set_visible(cache, "arrowVisible", nodes.img_leaderArrow, false)
      set_opacity(cache, "arrowOpacity", nodes.img_leaderArrow, 0.0)
      set_visible(cache, "arrowDistVisible", nodes.bg_leaderArrowDist, false)
      set_opacity(cache, "arrowDistOpacity", nodes.bg_leaderArrowDist, 0.0)
    end
    return
  end

  local specW = arrowSpec.viewportWidth
  local specH = arrowSpec.viewportHeight
  if is_finite_number(specW) and specW > 0 and is_finite_number(specH) and specH > 0 then
    if abs(specW - layout.sw) >= 1 or abs(specH - layout.sh) >= 1 then
      local cached = self._arrowLayout
      if not cached or abs(specW - cached.sw) >= 1 or abs(specH - cached.sh) >= 1 then
        cached = UiLayout.Compute(specW, specH)
        self._arrowLayout = cached
      end
      layout = cached
    else
      self._arrowLayout = nil
    end
  end
  local scale = layout.scale

  local prevArrowScale = self._lastArrowScale or baseLayout.scale
  if abs(scale - prevArrowScale) > 1e-4 then
    self._lastArrowScale = scale
    local arrowSz = 42 * scale
    local distPillW, distPillH = 68 * scale, 22 * scale
    set_size(cache, "arrowSize", nodes.img_leaderArrow, arrowSz, arrowSz, api)
    set_size(cache, "arrowDistSize", nodes.bg_leaderArrowDist, distPillW, distPillH, api)
    set_size(cache, "arrowDistLabelSize", nodes.label_leaderArrowDist, distPillW, distPillH, api)
    set_position(cache, "arrowDistLabelPos", nodes.label_leaderArrowDist, distPillW * 0.5, distPillH * 0.5, api)
    set_font_size(cache, "arrowDistFontSize", nodes.label_leaderArrowDist, scale_font(STYLE.FONT_MICRO, scale))
  end

  local cx, cy, distY
  if arrowSpec.clamped == true
    and is_finite_number(arrowSpec.clampedX)
    and is_finite_number(arrowSpec.clampedY)
  then
    cx = arrowSpec.clampedX
    cy = arrowSpec.clampedY
    if is_finite_number(arrowSpec.distY) then
      distY = arrowSpec.distY
    else
      distY = UiLayout.ResolveLeaderArrowDistY(cy, layout)
    end
  else
    cx, cy, distY = UiLayout.ResolveLeaderArrowLayout(
      arrowSpec.edgeX,
      arrowSpec.edgeY,
      arrowSpec.normX,
      arrowSpec.normY,
      layout
    )
  end

  local alpha = arrowSpec.alpha ~= nil and max(0, min(1, to_finite(arrowSpec.alpha, 1.0))) or 1.0
  local angleDeg = to_finite(arrowSpec.screenAngleDeg or arrowSpec.angleDeg, 0)
  local distMeters = is_finite_number(arrowSpec.distMeters)
    and to_round_int(max(0, arrowSpec.distMeters), 0)
    or to_round_int(max(0, to_finite(arrowSpec.distance, 0)), 0)

  set_visible(cache, "arrowVisible", nodes.img_leaderArrow, true)
  set_opacity(cache, "arrowOpacity", nodes.img_leaderArrow, alpha)
  set_rotation(cache, "arrowRotation", nodes.img_leaderArrow, angleDeg)
  set_position(cache, "arrowPos", nodes.img_leaderArrow, cx, cy, api)

  set_visible(cache, "arrowDistVisible", nodes.bg_leaderArrowDist, true)
  set_opacity(cache, "arrowDistOpacity", nodes.bg_leaderArrowDist, alpha)
  set_position(cache, "arrowDistPos", nodes.bg_leaderArrowDist, cx, distY, api)
  if cache._arrowDistMeters ~= distMeters then
    cache._arrowDistMeters = distMeters
    set_text(cache, "arrowDistText", nodes.label_leaderArrowDist, distMeters .. "m")
  end
end

function HudFeedbackArrowSection:set_suppressed(flag, baseLayout, api)
  self._suppressed = (flag == true)
  if self._juice then
    self._juice:set_fct_suppressed(self._suppressed)
  end
  if self._suppressed then
    set_visible(self.cache, "arrowVisible", self.nodes.img_leaderArrow, false)
    set_opacity(self.cache, "arrowOpacity", self.nodes.img_leaderArrow, 0.0)
    set_visible(self.cache, "arrowDistVisible", self.nodes.bg_leaderArrowDist, false)
    set_opacity(self.cache, "arrowDistOpacity", self.nodes.bg_leaderArrowDist, 0.0)
  elseif self._lastArrowSpec ~= nil then
    self:update_leader_arrow(self._lastArrowSpec, baseLayout, api)
  end
end

local function present_fx_banner(self, ev, msg, tagLabel, bannerPriority, dur, tNow, api)
  local tagColor = STYLE.CAP_BADGE_COLOR
  if ev.type == "blade_reforge" then
    tagColor = STYLE.REFORGE_CRIMSON_COLOR
  elseif ev.type == "leader_bounty" or ev.type == "player_kill" or ev.type == "red_name_enter" or ev.type == "red_name_shutdown" then
    tagColor = STYLE.LEADER_RED_COLOR
  elseif ev.type == "control_applied" then
    tagColor = STYLE.STUN_AMBER_COLOR
  end

  set_visible(self.cache, "fxBannerVisible", self.nodes.panel_fxBanner, true)
  set_visible(self.cache, "fxBannerTagVisible", self.nodes.badge_fxBannerTag, true)
  set_text(self.cache, "fxBannerTag", self.nodes.label_fxBannerTag, tagLabel or "播报")
  set_color(self.cache, "fxBannerTagColor", self.nodes.badge_fxBannerTag, tagColor, api)
  set_text(self.cache, "fxBannerText", self.nodes.label_fxBanner, msg)

  local parsedDur = tonumber(dur)
  local duration = (is_finite_number(parsedDur) and parsedDur >= BANNER_DURATION) and parsedDur or BANNER_DURATION
  self._bannerRemain = duration
  self._bannerExpireAt = tNow + duration
  self._bannerPriority = bannerPriority
end

local function expire_fx_banner(self)
  set_visible(self.cache, "fxBannerVisible", self.nodes.panel_fxBanner, false)
  set_visible(self.cache, "fxBannerTagVisible", self.nodes.badge_fxBannerTag, false)
  self._bannerExpireAt = nil
  self._bannerRemain = 0
  self._bannerPriority = 0
end

local function present_white_tip(self, msg, dur, tNow)
  if type(msg) ~= "string" or msg == "" then
    return
  end
  local parsedDur = tonumber(dur)
  local effDur = (is_finite_number(parsedDur) and parsedDur >= WHITE_TIP_MIN_DURATION) and parsedDur or WHITE_TIP_MIN_DURATION
  set_text(self.cache, "whiteTipText", self.nodes.label_whiteTip, msg)
  set_visible(self.cache, "whiteTipVisible", self.nodes.panel_whiteTip, true)
  self._whiteTipRemain = effDur
  self._whiteTipExpireAt = tNow + effDur
  if self._showTipsFn then
    pcall(self._showTipsFn, msg, effDur)
  end
end

local function expire_white_tip(self)
  set_visible(self.cache, "whiteTipVisible", self.nodes.panel_whiteTip, false)
  self._whiteTipExpireAt = nil
  self._whiteTipRemain = 0
end

function HudFeedbackArrowSection:push_fx_event(ev, localUserId, now, api, sourceSuppressed)
  if type(ev) ~= "table" then
    return
  end
  local tNow = is_finite_number(now) and now or (self._lastNow or 0)
  if is_finite_number(now) then
    self._lastNow = now
  end

  if ev.type == "white_tip" then
    present_white_tip(self, ev.msg, ev.duration, tNow)
    return
  end

  local effLocalId = localUserId
  if effLocalId ~= nil then
    self._localUserId = effLocalId
  else
    effLocalId = self._localUserId
  end

  if self._juice then
    self._juice:push_fx_event(ev, effLocalId, tNow, sourceSuppressed)
  end

  local msg, dur, isHighPrio, tagLabel, bannerPriority = SessionUiTips.format_fx_tip(ev, effLocalId, sourceSuppressed)
  if not msg or msg == "" then
    return
  end

  if isHighPrio then
    local prio = bannerPriority or 10
    if self.cache.fxBannerVisible and (self._bannerPriority or 0) > prio then
      return
    end
    present_fx_banner(self, ev, msg, tagLabel, prio, dur, tNow, api)
    return
  end

  local throttleKey
  if ev.type == "loot_drop_pickup" then
    throttleKey = "loot_drop_pickup:" .. tostring(ev.rewardKind)
  elseif ev.type == "blade_break" and ev.remainingBlades == 0 then
    throttleKey = "blade_break:zero"
  else
    throttleKey = tostring(ev.type)
  end

  local lastSent = self._tipLastAt[throttleKey]
  if lastSent == nil or (tNow - lastSent) >= (TIP_THROTTLE_SECONDS - 1e-9) then
    self._tipLastAt[throttleKey] = tNow
    present_white_tip(self, msg, dur, tNow)
  end
end

function HudFeedbackArrowSection:step(now, dt)
  local hasNow = is_finite_number(now)
  local hasDt = is_finite_number(dt) and dt > 0
  local prevNow = self._lastNow
  local effDt = 0
  if hasDt then
    effDt = dt
  elseif hasNow and prevNow ~= nil then
    effDt = max(0, now - prevNow)
  end

  if hasNow then
    self._lastNow = now
    if self.cache.fxBannerVisible and self._bannerExpireAt ~= nil and now >= self._bannerExpireAt then
      expire_fx_banner(self)
    end
    if self.cache.whiteTipVisible and self._whiteTipExpireAt ~= nil and now >= self._whiteTipExpireAt then
      expire_white_tip(self)
    end
  elseif effDt > 0 then
    self._lastNow = (prevNow or 0) + effDt
    if self.cache.fxBannerVisible then
      self._bannerRemain = max(0, (self._bannerRemain or 0) - effDt)
      if self._bannerRemain <= 0 then
        expire_fx_banner(self)
      end
    end
    if self.cache.whiteTipVisible then
      self._whiteTipRemain = max(0, (self._whiteTipRemain or 0) - effDt)
      if self._whiteTipRemain <= 0 then
        expire_white_tip(self)
      end
    end
  end

  if self._juice then
    self._juice:step(now, dt)
  end
end

function HudFeedbackArrowSection:destroy()
  self:clear_fct()
  local nodes = self.nodes
  if nodes then
    for _, n in ipairs({ nodes.img_leaderArrow, nodes.bg_leaderArrowDist, nodes.panel_whiteTip }) do
      if n and n.RemoveFromParent then
        pcall(function()
          n:RemoveFromParent()
        end)
      end
    end
  end

  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self._tipLastAt = {}
  self._lastNow = nil
  self._localUserId = nil
  self._bannerExpireAt = nil
  self._bannerRemain = 0
  self._bannerPriority = 0
  self._whiteTipExpireAt = nil
  self._whiteTipRemain = 0
  self._arrowLayout = nil
  self._lastArrowSpec = nil
  self._lastArrowScale = nil
  self._suppressed = false
  self._juice = nil
  self._showTipsFn = nil
end

return HudFeedbackArrowSection
