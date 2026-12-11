local VisualAssets  = require("client.ui_kit.api").VisualAssets
local UiStyle       = require("client.ui_kit.api").UiStyle
local UiLayout      = require("client.ui_kit.api").UiLayout
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives
local CombatJuice2D = require("client.ui_kit.api").CombatJuice2D
local SessionUiTips = require("client.hud.session_ui_tips")

local STYLE = UiStyle.STYLE
local COLOR = UiStyle.COLOR

local BANNER_DURATION = 1.8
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

local function create_image(world, api, opts)
  local desc = {
    Parent              = opts.parent,
    Name                = opts.name or "img_node",
    Image               = opts.image or STYLE.ASSET_SOLID,
    Position            = UiStyle.ToVector2(api, opts.x or 0, opts.y or 0),
    Size                = UiStyle.ToVector2(api, opts.w or 32, opts.h or 32),
    TouchEnabled        = (opts.touchEnabled == true),
    SwallowTouchEnabled = (opts.swallowTouch == true),
  }
  if opts.color ~= nil then
    desc.Color = UiStyle.ToColor(api, opts.color)
  end
  if opts.stretchArea ~= nil then
    desc.StretchArea = UiStyle.ToVector4(api, opts.stretchArea)
  end
  if opts.anchor ~= nil then
    desc.Anchor = UiStyle.ToVector2(api, opts.anchor.x or 0.5, opts.anchor.y or 0.5)
  end
  if opts.visible ~= nil then
    desc.Visible = opts.visible
  end
  if opts.opacity ~= nil then
    desc.Opacity = opts.opacity
  end
  if opts.rotation ~= nil then
    desc.Rotation = opts.rotation
  end
  if opts.zOrder ~= nil then
    desc.LocalZOrder = opts.zOrder
  end
  return world:CreateUnit("EUIImage", desc)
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
  self._pendingMultiKillBanner = nil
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
  self._pendingMultiKillBanner = nil
  self._arrowLayout = nil
  self._lastArrowSpec = nil
  self._lastArrowScale = nil
  self._suppressed = false
  self._showTipsFn = opts.showTipsFn

  local fxW, fxH = hud.fxBannerSize.w, hud.fxBannerSize.h
  local panelFxBanner = create_image(world, api, {
    parent       = parent,
    name         = "panel_fxBanner",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.WOOD_OUTER_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = hud.fxBannerCenter.x,
    y            = hud.fxBannerCenter.y,
    w            = fxW,
    h            = fxH,
    visible      = false,
    touchEnabled = false,
    zOrder       = 30,
  })
  local fxInner = create_image(world, api, {
    parent       = panelFxBanner,
    name         = "panel_fxBannerInner",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.PARCHMENT_BG_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = fxW * 0.5,
    y            = fxH * 0.5,
    w            = fxW - 6 * scale,
    h            = fxH - 6 * scale,
    touchEnabled = false,
  })
  local fxTagW = 54 * scale
  local badgeFxTag = create_image(world, api, {
    parent       = fxInner,
    name         = "badge_fxBannerTag",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.CAP_BADGE_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = fxTagW * 0.5 + 8 * scale,
    y            = (fxH - 6 * scale) * 0.5,
    w            = fxTagW,
    h            = 24 * scale,
    visible      = false,
    touchEnabled = false,
  })
  local labelFxTag = UiStyle.CreateLabel(world, {
    parent       = badgeFxTag,
    name         = "label_fxBannerTag",
    text         = "播报",
    x            = fxTagW * 0.5,
    y            = 12 * scale,
    w            = fxTagW,
    h            = 22 * scale,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.PARCHMENT_BG_COLOR,
    touchEnabled = false,
  }, api)
  local labelFxBanner = UiStyle.CreateLabel(world, {
    parent       = fxInner,
    name         = "label_fxBanner",
    text         = "",
    x            = (fxW - 6 * scale) * 0.5,
    y            = (fxH - 6 * scale) * 0.5,
    w            = fxW - 24 * scale,
    h            = fxH - 8 * scale,
    fontSize     = scale_font(STYLE.FONT_BADGE, scale),
    textColor    = STYLE.TXT_INK_COLOR,
    touchEnabled = false,
  }, api)
  self.nodes.panel_fxBanner = panelFxBanner
  self.nodes.panel_fxBannerInner = fxInner
  self.nodes.badge_fxBannerTag = badgeFxTag
  self.nodes.label_fxBannerTag = labelFxTag
  self.nodes.label_fxBanner = labelFxBanner
  self.cache.fxBannerVisible = false
  self.cache.fxBannerText = ""
  self.cache.fxBannerTag = "播报"
  self.cache.fxBannerTagColor = color_key(STYLE.CAP_BADGE_COLOR)

  local arrowSz = 42 * scale
  local imgLeaderArrow = create_image(world, api, {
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
  })
  local distPillW, distPillH = 68 * scale, 22 * scale
  local bgLeaderArrowDist = create_image(world, api, {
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
  })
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
  self.nodes.img_hitVignetteTop = create_image(world, api, {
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
  })
  self.nodes.img_hitVignetteBottom = create_image(world, api, {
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
  })
  self.nodes.img_hitVignetteLeft = create_image(world, api, {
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
  })
  self.nodes.img_hitVignetteRight = create_image(world, api, {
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
  })
  self.nodes.label_multiKill = UiStyle.CreateLabel(world, {
    parent         = parent,
    name           = "label_multiKill",
    text           = "",
    x              = fullW * 0.5,
    y              = fullH * 0.30,
    w              = max(480, floor(900 * scale + 0.5)),
    h              = max(72, floor(120 * scale + 0.5)),
    anchor         = { x = 0.5, y = 0.5 },
    fontSize       = scale_font(44, scale),
    textColor      = COLOR.FCT_KILL,
    outlineEnabled = true,
    outlineColor   = FCT_OUTLINE_COLOR,
    outlineWidth   = 3,
    visible        = false,
    opacity        = 0.0,
    touchEnabled   = false,
    zOrder         = 50,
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
      opacity        = 1.0,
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
    label_multiKill       = self.nodes.label_multiKill,
    fctLabels             = self.nodes.fctLabels,
  }
  if type(opts.juiceHostNodes) == "table" then
    juiceNodes.bar_hpGhost = opts.juiceHostNodes.bar_hpGhost
    juiceNodes.panel_topBarOuter = opts.juiceHostNodes.panel_topBarOuter
    juiceNodes.label_hpDelta = opts.juiceHostNodes.label_hpDelta
  end

  self._juice = CombatJuice2D.new({
    nodes       = juiceNodes,
    api         = api,
    layout      = layout,
    localUserId = opts.localUserId,
  })

  return self.nodes
end

function HudFeedbackArrowSection:set_local_user_id(localUserId)
  self._localUserId = localUserId
  if self._juice then
    self._juice:set_local_user_id(localUserId)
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

function HudFeedbackArrowSection:apply_layout(layout, oldSw, oldSh, api)
  local nodes = self.nodes
  local cache = self.cache
  local layoutCache = self._layoutCache
  local hud = layout.hud
  local scale = layout.scale
  local fsBadge = scale_font(STYLE.FONT_BADGE, scale)
  local fsMicro = scale_font(STYLE.FONT_MICRO, scale)

  local fxW, fxH = hud.fxBannerSize.w, hud.fxBannerSize.h
  local fxBorder = min(6 * scale, max(0, min(fxW, fxH) * 0.15))
  local fxInnerW = max(1, fxW - fxBorder)
  local fxInnerH = max(1, fxH - fxBorder)
  set_rect(layoutCache, "panel_fxBanner", nodes.panel_fxBanner, hud.fxBannerCenter.x, hud.fxBannerCenter.y, fxW, fxH, api)
  set_rect(layoutCache, "panel_fxBannerInner", nodes.panel_fxBannerInner, fxW * 0.5, fxH * 0.5, fxInnerW, fxInnerH, api)
  local fxTagW = max(1, min(54 * scale, fxInnerW * 0.25))
  local fxTagH = max(1, min(24 * scale, fxInnerH * 0.72))
  local fxTagPad = min(8 * scale, fxInnerW * 0.04)
  set_rect(layoutCache, "badge_fxBannerTag", nodes.badge_fxBannerTag, fxTagW * 0.5 + fxTagPad, fxInnerH * 0.5, fxTagW, fxTagH, api)
  relayout_label(layoutCache, "label_fxBannerTag", nodes.label_fxBannerTag, fxTagW * 0.5, fxTagH * 0.5, fxTagW, fxTagH, fsMicro, api)
  relayout_label(layoutCache, "label_fxBanner", nodes.label_fxBanner, fxInnerW * 0.5, fxInnerH * 0.5, max(1, fxW - min(24 * scale, fxW * 0.12)), max(1, fxH - min(8 * scale, fxH * 0.18)), fsBadge, api)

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
      local renderX, renderY = edgeX, edgeY
      if not (is_finite_number(renderX) and is_finite_number(renderY)) then
        local nx = to_finite(nextSpec.normX, 0)
        local ny = to_finite(nextSpec.normY, 0)
        renderX = layout.sw * 0.5 + nx * max(1.0, layout.sw * 0.5 - 48 * scale)
        renderY = layout.sh * 0.5 + ny * max(1.0, layout.sh * 0.5 - 48 * scale)
      end
      local cx, cy = UiLayout.ClampLeaderArrow(renderX, renderY, layout, 46 * scale)
      local distY = max((layout.safeBottom or 0) + 11 * scale, cy - 28 * scale)
      set_position(cache, "arrowPos", nodes.img_leaderArrow, cx, cy, api, 0.5)
      set_position(cache, "arrowDistPos", nodes.bg_leaderArrowDist, cx, distY, api, 0.5)
    end
  end

  if self._juice and self._juice.Relayout then
    self._juice:Relayout(layout)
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
      local distHalfH = 11 * scale
      distY = max((layout.safeBottom or 0) + distHalfH, cy - 28 * scale)
    end
  else
    local edgeX = arrowSpec.edgeX
    local edgeY = arrowSpec.edgeY
    if not is_finite_number(edgeX) or not is_finite_number(edgeY) then
      local nx = to_finite(arrowSpec.normX, 0)
      local ny = to_finite(arrowSpec.normY, 0)
      edgeX = layout.sw * 0.5 + nx * max(1.0, layout.sw * 0.5 - 48 * scale)
      edgeY = layout.sh * 0.5 + ny * max(1.0, layout.sh * 0.5 - 48 * scale)
    end
    local pad = 46 * scale
    cx, cy = UiLayout.ClampLeaderArrow(edgeX, edgeY, layout, pad)
    local distHalfH = 11 * scale
    distY = max((layout.safeBottom or 0) + distHalfH, cy - 28 * scale)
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
  if self._suppressed then
    set_visible(self.cache, "arrowVisible", self.nodes.img_leaderArrow, false)
    set_opacity(self.cache, "arrowOpacity", self.nodes.img_leaderArrow, 0.0)
    set_visible(self.cache, "arrowDistVisible", self.nodes.bg_leaderArrowDist, false)
    set_opacity(self.cache, "arrowDistOpacity", self.nodes.bg_leaderArrowDist, 0.0)
  elseif self._lastArrowSpec ~= nil then
    self:update_leader_arrow(self._lastArrowSpec, baseLayout, api)
  end
end

local function present_fx_banner(self, ev, msg, tagLabel, bannerPriority, tNow, api)
  local tagColor = STYLE.CAP_BADGE_COLOR
  if ev.type == "blade_reforge" then
    tagColor = STYLE.REFORGE_CRIMSON_COLOR
  elseif ev.type == "leader_bounty" or ev.type == "player_kill" or ev.type == "red_name_enter" or ev.type == "red_name_shutdown" then
    tagColor = STYLE.LEADER_RED_COLOR
  elseif ev.type == "control_applied" then
    tagColor = STYLE.STUN_AMBER_COLOR
  end

  set_visible(self.cache, "fxBannerVisible", self.nodes.panel_fxBanner, true)
  set_text(self.cache, "fxBannerTag", self.nodes.label_fxBannerTag, tagLabel or "播报")
  set_color(self.cache, "fxBannerTagColor", self.nodes.badge_fxBannerTag, tagColor, api)
  set_text(self.cache, "fxBannerText", self.nodes.label_fxBanner, msg)

  self._bannerRemain = BANNER_DURATION
  self._bannerExpireAt = tNow + BANNER_DURATION
  self._bannerPriority = bannerPriority
end

local function expire_fx_banner(self, tNow, api)
  set_visible(self.cache, "fxBannerVisible", self.nodes.panel_fxBanner, false)
  self._bannerExpireAt = nil
  self._bannerRemain = 0
  self._bannerPriority = 0

  local pending = self._pendingMultiKillBanner
  self._pendingMultiKillBanner = nil
  if pending then
    present_fx_banner(self, pending.event, pending.msg, pending.tagLabel, pending.priority, tNow, api)
  end
end

function HudFeedbackArrowSection:push_fx_event(ev, localUserId, now, api)
  if type(ev) ~= "table" then
    return
  end
  local tNow = is_finite_number(now) and now or (self._lastNow or 0)
  if is_finite_number(now) then
    self._lastNow = now
  end

  local effLocalId = localUserId
  if effLocalId ~= nil then
    self._localUserId = effLocalId
  else
    effLocalId = self._localUserId
  end

  if self._juice then
    self._juice:push_fx_event(ev, effLocalId, tNow)
  end

  local msg, dur, isHighPrio, tagLabel, bannerPriority = SessionUiTips.format_fx_tip(ev, effLocalId)
  if not msg or msg == "" then
    return
  end

  if isHighPrio then
    local prio = bannerPriority or 10
    if self.cache.fxBannerVisible and (self._bannerPriority or 0) > prio then
      if ev.type == "player_kill" and VisualAssets.resolve_multi_kill_presentation(ev.multiKillCount) then
        self._pendingMultiKillBanner = {
          event = ev,
          msg = msg,
          tagLabel = tagLabel,
          priority = prio,
        }
      end
      return
    end
    present_fx_banner(self, ev, msg, tagLabel, prio, tNow, api)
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
    if self._showTipsFn then
      pcall(self._showTipsFn, msg, dur or 1.5)
    end
  end
end

function HudFeedbackArrowSection:step(now, dt, api)
  local hasNow = is_finite_number(now)
  local hasDt = is_finite_number(dt) and dt > 0
  local prevNow = self._lastNow
  local effDt = 0
  if hasDt then
    effDt = dt
  elseif hasNow and prevNow ~= nil then
    effDt = max(0, now - prevNow)
  end

  local tNow
  if hasNow then
    tNow = now
    self._lastNow = now
    if self.cache.fxBannerVisible and self._bannerExpireAt ~= nil and now >= self._bannerExpireAt then
      expire_fx_banner(self, now, api)
    end
  elseif effDt > 0 then
    tNow = (prevNow or 0) + effDt
    self._lastNow = tNow
    if self.cache.fxBannerVisible then
      self._bannerRemain = max(0, (self._bannerRemain or 0) - effDt)
      if self._bannerRemain <= 0 then
        expire_fx_banner(self, tNow, api)
      end
    end
  else
    tNow = prevNow or 0
  end

  if self._juice then
    self._juice:step(now, dt)
  end
end

function HudFeedbackArrowSection:destroy()
  local nodes = self.nodes
  if nodes then
    for _, n in ipairs({ nodes.img_leaderArrow, nodes.bg_leaderArrowDist }) do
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
  self._pendingMultiKillBanner = nil
  self._arrowLayout = nil
  self._lastArrowSpec = nil
  self._lastArrowScale = nil
  self._suppressed = false
  self._juice = nil
  self._showTipsFn = nil
end

return HudFeedbackArrowSection
