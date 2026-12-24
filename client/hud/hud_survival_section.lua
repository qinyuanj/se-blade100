local Config        = require("common.kernel.api").Config
local Geometry          = require("common.kernel.api").Geometry
local PresentationRules = require("common.protocol.api").PresentationRules
local UiStyle       = require("client.ui_kit.api").UiStyle
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives
local CombatJuice2D = require("client.ui_kit.api").CombatJuice2D

local STYLE = UiStyle.STYLE
local COLOR = UiStyle.COLOR
local MIN_FILL_PX = UiStyle.BLADE_DUR_MIN_FILL_PX
local LOW_RATIO = UiStyle.BLADE_DUR_LOW_RATIO
local FCT_OUTLINE_COLOR = CombatJuice2D.FCT_OUTLINE_COLOR

local MAX_BLADE_SLOTS = math.max(Config.MAX_BLADE_COUNT or 21, 21)
local REFORGE_DURATION = Config.REFORGE_DURATION or 2.0
local MAX_INVULNERABLE_DURATION = Config.MAX_INVULNERABLE_DURATION or 15.0
local BASE_MAX_HEALTH = Config.BASE_MAX_HEALTH or 500
local INIT_HP_TEXT = string.format("HP %d/%d", BASE_MAX_HEALTH, BASE_MAX_HEALTH)
local INIT_TOP_SUMMARY_TEXT = string.format(
  "Lv.%d (%d攻/耐) · 击杀 0",
  Config.BASE_LEVEL or 0,
  Config.BASE_BLADE_DUR or 10
)
local INIT_REFORGE_TEXT = string.format("%.1fs", REFORGE_DURATION)

local floor = math.floor
local ceil = math.ceil
local max = math.max
local min = math.min
local abs = math.abs
local str_format = string.format

local scale_font = EuiPrimitives.scaled_font
local to_int = EuiPrimitives.to_int
local to_finite = EuiPrimitives.to_finite
local color_key = EuiPrimitives.color_key

local set_visible = EuiPrimitives.set_visible
local set_text = EuiPrimitives.set_text
local set_color = EuiPrimitives.set_color
local set_opacity = EuiPrimitives.set_opacity
local set_percent = EuiPrimitives.set_percent
local set_position = EuiPrimitives.set_position
local set_size = EuiPrimitives.set_size
local set_rect = EuiPrimitives.set_rect
local relayout_label = EuiPrimitives.relayout_label

local SLOT_VIS_KEYS = {}
local SLOT_LBL_VIS_KEYS = {}
local SLOT_COLOR_KEYS = {}
local SLOT_OP_KEYS = {}
local SLOT_TXT_KEYS = {}
local SLOT_TXTCOLOR_KEYS = {}
local SLOT_NUM_STRS = {}
local SLOT_FILL_VIS_KEYS = {}
local SLOT_FILL_COLOR_KEYS = {}
for i = 1, MAX_BLADE_SLOTS do
  SLOT_VIS_KEYS[i] = "slotVis_" .. i
  SLOT_LBL_VIS_KEYS[i] = "slotLblVis_" .. i
  SLOT_COLOR_KEYS[i] = "slotColor_" .. i
  SLOT_OP_KEYS[i] = "slotOp_" .. i
  SLOT_TXT_KEYS[i] = "slotTxt_" .. i
  SLOT_TXTCOLOR_KEYS[i] = "slotTxtColor_" .. i
  SLOT_NUM_STRS[i] = tostring(i)
  SLOT_FILL_VIS_KEYS[i] = "slotFillVis_" .. i
  SLOT_FILL_COLOR_KEYS[i] = "slotFillColor_" .. i
end

local RATIO_WRITE_EPS = 0.01

local function clamp_ratio(v)
  return max(0, min(1, v))
end

local function fill_height_for_ratio(ratio, slotH)
  if ratio <= 0 then
    return min(slotH, MIN_FILL_PX)
  end
  return min(slotH, max(MIN_FILL_PX, ratio * slotH))
end

local function apply_fill_height(sizeTable, fillNode, ratio, slotW, slotH, api)
  local fillH = fill_height_for_ratio(ratio, slotH)
  local prevR = sizeTable.ratio
  local boundaryChanged = (ratio == 0) ~= (prevR == 0)
    or (ratio == 1) ~= (prevR == 1)
    or (ratio <= LOW_RATIO) ~= (prevR <= LOW_RATIO)
  if boundaryChanged or abs(ratio - prevR) >= RATIO_WRITE_EPS or abs(slotW - sizeTable.w) > 0.01 or abs(fillH - sizeTable.h) > 0.5 then
    sizeTable.w = slotW
    sizeTable.h = fillH
    sizeTable.ratio = ratio
    fillNode.Size = UiStyle.ToVector2(api, slotW, fillH)
  end
end

local HudSurvivalSection = {}
HudSurvivalSection.__index = HudSurvivalSection

local function compute_ctrl_pill_inner_metrics(w, h, scale)
  local iconSize = max(8, floor(h * 0.62))
  local padL = min(5 * scale, max(2, w * 0.03))
  local lblLeft = padL + iconSize + max(2, 3 * scale)
  local lblW = max(1, w - lblLeft - padL)
  return iconSize, padL, lblLeft, lblW
end

local function compute_metrics(layout)
  local scale = layout.scale
  local hud = layout.hud
  local sw, sh = layout.sw, layout.sh

  local topW, topH = hud.topPanelSize.w, hud.topPanelSize.h
  local topBorder = min(6 * scale, max(0, min(topW, topH) * 0.12))
  local topInnerW = max(1, topW - topBorder)
  local topInnerH = max(1, topH - topBorder)
  local hpW = max(1, min(hud.hpBarSize.w, topInnerW - 4))
  local hpH = max(1, min(hud.hpBarSize.h, topInnerH * 0.58))
  local hpTopPad = min(8 * scale, max(2, (topInnerH - hpH) * 0.22))
  local hpCenterY = topInnerH - hpH * 0.5 - hpTopPad
  local hpBottomY = hpCenterY - hpH * 0.5
  local subAreaH = max(1, hpBottomY - 2)
  local subCenterY = subAreaH * 0.5 + 1
  local subRowH = min(30 * scale, subAreaH)
  local leaderW = min(96 * scale, topInnerW * 0.28)
  local leaderPadR = min(8 * scale, topInnerW * 0.03)
  local leaderX = topInnerW - leaderW * 0.5 - leaderPadR
  local summaryW = max(1, topInnerW - leaderW - leaderPadR * 2 - 4 * scale)
  local summaryX = leaderPadR + summaryW * 0.5

  local bw, bh = hud.bladeSlotsSize.w, hud.bladeSlotsSize.h
  local bBorder = min(6 * scale, max(0, min(bw, bh) * 0.12))
  local bInnerW = max(1, bw - bBorder)
  local bInnerH = max(1, bh - bBorder)
  local aliveLblW = min(156 * scale, max(40, bInnerW * 0.28))
  local alivePadR = min(8 * scale, bInnerW * 0.02)
  local fsMicro = scale_font(STYLE.FONT_MICRO, scale)
  local availSlotsW = max(20, bInnerW - aliveLblW - alivePadR - 12 * scale)
  local slotStep = min(floor(42 * scale), max(2, floor(availSlotsW / MAX_BLADE_SLOTS)))
  local slotH = max(8, min(floor(38 * scale), max(8, floor(bInnerH - 4))))
  local slotGap = (slotStep >= 6) and 2 or 1
  local slotW = max(2, min(floor(38 * scale), max(2, slotStep - slotGap)))
  local showSlotLabel = (slotW >= fsMicro * 1.3)
  local slotStartX
  if slotStep >= floor(42 * scale) and (28 * scale + (MAX_BLADE_SLOTS - 1) * slotStep + slotW * 0.5) <= (bInnerW - aliveLblW - alivePadR) then
    slotStartX = 28 * scale
  else
    slotStartX = 6 * scale + slotW * 0.5
  end

  local ringSize = hud.reforgeRingSize
  local reforgeW = max(36, min(128 * scale, bw * 0.5))
  local reforgeH = max(bh + 6 * scale, ringSize + 8 * scale)
  local reforgeLblW = max(16, reforgeW - ringSize - 12 * scale)

  local ctrlAvailW = topW
  if layout.zones and layout.zones.joystick and layout.zones.jump then
    local leftLim = layout.zones.joystick.x2 or 0
    local rightLim = layout.zones.jump.x1 or sw
    if layout.zones.rollCore then
      rightLim = min(rightLim, (layout.zones.rollCore.cx or rightLim) - (layout.zones.rollCore.radius or 0))
    end
    local availHalf = min(sw * 0.5 - leftLim, rightLim - sw * 0.5) - 12 * scale
    if availHalf > 0 then
      ctrlAvailW = max(topW, min(700 * scale, 2 * availHalf))
    end
  end
  local ctrlGap = min(8 * scale, max(2, ctrlAvailW * 0.015))
  local maxCtrlW = max(1, (ctrlAvailW - 3 * ctrlGap) / 4)
  local ctrlW = max(1, min(168 * scale, maxCtrlW))
  local ctrlH = max(12, min(40 * scale, sh * 0.08))
  local ctrlStepX = ctrlW + ctrlGap
  local ctrlLblW = select(4, compute_ctrl_pill_inner_metrics(ctrlW, ctrlH, scale))
  local ctrlFs = min(
    EuiPrimitives.fit_font(fsMicro, ctrlH, 0.85, 9),
    max(9, floor(ctrlLblW / 6.2))
  )

  return {
    scale = scale,
    sw = sw,
    sh = sh,
    fsHudNum = scale_font(STYLE.FONT_HUD_NUM, scale),
    fsBody   = scale_font(STYLE.FONT_BODY, scale),
    fsBadge  = scale_font(STYLE.FONT_BADGE, scale),
    fsMicro  = fsMicro,
    topW = topW, topH = topH, topInnerW = topInnerW, topInnerH = topInnerH,
    hpW = hpW, hpH = hpH, hpCenterY = hpCenterY,
    subCenterY = subCenterY, subRowH = subRowH,
    leaderW = leaderW, leaderX = leaderX, summaryW = summaryW, summaryX = summaryX,
    bw = bw, bh = bh, bInnerW = bInnerW, bInnerH = bInnerH,
    aliveLblW = aliveLblW, alivePadR = alivePadR,
    slotW = slotW, slotH = slotH, slotStep = slotStep, slotStartX = slotStartX,
    showSlotLabel = showSlotLabel,
    ringSize = ringSize, reforgeW = reforgeW, reforgeH = reforgeH, reforgeLblW = reforgeLblW,
    ctrlW = ctrlW, ctrlH = ctrlH, ctrlStepX = ctrlStepX, ctrlFs = ctrlFs,
  }
end

local function build_control_pill(world, api, parent, name, meta, x, y, w, h, scale, fontSize)
  local pill = UiStyle.CreateImage(world, {
    parent       = parent,
    name         = name,
    image        = STYLE.ASSET_SOLID,
    color        = meta.color,
    stretchArea  = STYLE.SA_PANEL,
    x            = x,
    y            = y,
    w            = w,
    h            = h,
    visible      = false,
    touchEnabled = false,
    zOrder       = 12,
  }, api)
  local iconSize, padL, lblLeft, lblW = compute_ctrl_pill_inner_metrics(w, h, scale)
  local icon = UiStyle.CreateImage(world, {
    parent       = pill,
    name         = name .. "_icon",
    image        = meta.icon,
    x            = iconSize * 0.5 + padL,
    y            = h * 0.5,
    w            = iconSize,
    h            = iconSize,
    touchEnabled = false,
  }, api)
  local hAlignLeft = api.Enums and api.Enums.EUITextHorizontalAlignment and api.Enums.EUITextHorizontalAlignment.Left
  local label = UiStyle.CreateLabel(world, {
    parent       = pill,
    name         = name .. "_label",
    text         = meta.label,
    x            = lblLeft + lblW * 0.5,
    y            = h * 0.5,
    w            = lblW,
    h            = h,
    fontSize     = fontSize or scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hAlignLeft,
    touchEnabled = false,
  }, api)
  return { root = pill, icon = icon, label = label }
end

local function apply_ctrl_pill_inner(layoutCache, keyPrefix, pill, ctrlW, ctrlH, scale, ctrlFs, api)
  if not pill then
    return
  end
  set_size(layoutCache, keyPrefix .. "_root_sz", pill.root, ctrlW, ctrlH, api)
  local iconSize, padL, lblLeft, lblW = compute_ctrl_pill_inner_metrics(ctrlW, ctrlH, scale)
  set_rect(layoutCache, keyPrefix .. "_icon", pill.icon, iconSize * 0.5 + padL, ctrlH * 0.5, iconSize, iconSize, api)
  relayout_label(layoutCache, keyPrefix .. "_lbl", pill.label, lblLeft + lblW * 0.5, ctrlH * 0.5, lblW, ctrlH, ctrlFs, api)
end

function HudSurvivalSection.new()
  local self = setmetatable({}, HudSurvivalSection)
  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self._metrics = nil
  return self
end

function HudSurvivalSection:init(opts)
  local world = opts.world
  local parent = opts.parent
  local api = opts.api
  local layout = opts.layout
  local scale = layout.scale
  local hud = layout.hud

  local enums = api.Enums
  local hAlignLeft = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Left
  local hAlignRight = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Right
  local progressNormal = enums and enums.EUIProgressDirection and enums.EUIProgressDirection.Normal

  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}

  local topW, topH = hud.topPanelSize.w, hud.topPanelSize.h
  local topInnerW, topInnerH = topW - 6 * scale, topH - 6 * scale
  local hpW, hpH = hud.hpBarSize.w, hud.hpBarSize.h

  local panelTopOuter = UiStyle.CreateImage(world, {
    parent       = parent,
    name         = "panel_topBarOuter",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.WOOD_OUTER_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = hud.topCenterPos.x,
    y            = hud.topCenterPos.y,
    w            = topW,
    h            = topH,
    touchEnabled = false,
    zOrder       = 10,
  }, api)
  local panelTopInner = UiStyle.CreateImage(world, {
    parent       = panelTopOuter,
    name         = "panel_topBarInner",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.WOOD_MID_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = topW * 0.5,
    y            = topH * 0.5,
    w            = topInnerW,
    h            = topInnerH,
    touchEnabled = false,
  }, api)
  local imgHpBg = UiStyle.CreateImage(world, {
    parent       = panelTopInner,
    name         = "img_hpBg",
    image        = STYLE.ASSET_HP_BG,
    color        = STYLE.HP_BG_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = topInnerW * 0.5,
    y            = topInnerH - hpH * 0.5 - 8 * scale,
    w            = hpW,
    h            = hpH,
    touchEnabled = false,
  }, api)

  local barHpGhostDesc = {
    Parent       = imgHpBg,
    Name         = "bar_hpGhost",
    Image        = STYLE.ASSET_HP_FILL,
    Anchor       = UiStyle.ToVector2(api, 0, 0),
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, hpW, hpH),
    Percent      = 100,
    Color        = UiStyle.ToColor(api, STYLE.HUD_HP_GHOST_COLOR),
    TouchEnabled = false,
    LocalZOrder  = 1,
  }
  if progressNormal ~= nil then
    barHpGhostDesc.Direction = progressNormal
  end
  local barHpGhost = world:CreateUnit("EUILoadingBar", barHpGhostDesc)

  local barHpDesc = {
    Parent       = imgHpBg,
    Name         = "bar_hp",
    Image        = STYLE.ASSET_HP_FILL,
    Anchor       = UiStyle.ToVector2(api, 0, 0),
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, hpW, hpH),
    Percent      = 100,
    Color        = UiStyle.ToColor(api, STYLE.HUD_HP_FILL_COLOR),
    TouchEnabled = false,
    LocalZOrder  = 2,
  }
  if progressNormal ~= nil then
    barHpDesc.Direction = progressNormal
  end
  local barHp = world:CreateUnit("EUILoadingBar", barHpDesc)

  local barShieldDesc = {
    Parent       = imgHpBg,
    Name         = "bar_shieldOverlay",
    Image        = STYLE.ASSET_HP_FILL,
    Anchor       = UiStyle.ToVector2(api, 0, 0),
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, hpW, hpH),
    Percent      = 0,
    Color        = UiStyle.ToColor(api, STYLE.SHIELD_GOLD_COLOR),
    Opacity      = 0.55,
    Visible      = false,
    TouchEnabled = false,
    LocalZOrder  = 3,
  }
  if progressNormal ~= nil then
    barShieldDesc.Direction = progressNormal
  end
  local barShield = world:CreateUnit("EUILoadingBar", barShieldDesc)

  local labelHp = UiStyle.CreateLabel(world, {
    parent         = imgHpBg,
    name           = "label_hp",
    text           = INIT_HP_TEXT,
    x              = hpW * 0.5,
    y              = hpH * 0.5,
    w              = hpW,
    h              = hpH,
    fontSize       = scale_font(STYLE.FONT_HUD_NUM, scale),
    textColor      = STYLE.PARCHMENT_BG_COLOR,
    outlineEnabled = true,
    outlineColor   = STYLE.BORDER_DARK_COLOR,
    outlineWidth   = 2,
    touchEnabled   = false,
    zOrder         = 4,
  }, api)

  local labelHpDelta = UiStyle.CreateLabel(world, {
    parent         = panelTopOuter,
    name           = "label_hpDelta",
    text           = "",
    x              = topW - 72 * scale,
    y              = topH + 14 * scale,
    w              = 144 * scale,
    h              = 36 * scale,
    fontSize       = scale_font(STYLE.FONT_BODY, scale),
    textColor      = COLOR.FCT_VICTIM,
    hAlign         = hAlignRight,
    outlineEnabled = true,
    outlineColor   = FCT_OUTLINE_COLOR,
    outlineWidth   = 2,
    visible        = false,
    opacity        = 0.0,
    touchEnabled   = false,
    zOrder         = 8,
  }, api)

  local labelTopSummary = UiStyle.CreateLabel(world, {
    parent       = panelTopInner,
    name         = "label_topSummary",
    text         = INIT_TOP_SUMMARY_TEXT,
    x            = topInnerW * 0.5 - 46 * scale,
    y            = 20 * scale,
    w            = topInnerW - 116 * scale,
    h            = 30 * scale,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hAlignLeft,
    touchEnabled = false,
  }, api)

  local badgeLeaderTop = UiStyle.CreateImage(world, {
    parent       = panelTopInner,
    name         = "badge_leaderTop",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.LEADER_RED_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = topInnerW - 56 * scale,
    y            = 20 * scale,
    w            = 96 * scale,
    h            = 30 * scale,
    visible      = false,
    touchEnabled = false,
    zOrder       = 2,
  }, api)
  local imgLeaderCrown = UiStyle.CreateImage(world, {
    parent       = badgeLeaderTop,
    name         = "img_leaderCrown",
    image        = STYLE.ASSET_CROWN,
    x            = 16 * scale,
    y            = 15 * scale,
    w            = 20 * scale,
    h            = 20 * scale,
    touchEnabled = false,
  }, api)
  local labelLeaderTag = UiStyle.CreateLabel(world, {
    parent       = badgeLeaderTop,
    name         = "label_leaderTag",
    text         = "榜首",
    x            = 60 * scale,
    y            = 15 * scale,
    w            = 60 * scale,
    h            = 28 * scale,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.PARCHMENT_BG_COLOR,
    touchEnabled = false,
  }, api)

  self.nodes.panel_topBarOuter = panelTopOuter
  self.nodes.panel_topBarInner = panelTopInner
  self.nodes.img_hpBg = imgHpBg
  self.nodes.bar_hpGhost = barHpGhost
  self.nodes.bar_hp = barHp
  self.nodes.bar_shieldOverlay = barShield
  self.nodes.label_hp = labelHp
  self.nodes.label_hpDelta = labelHpDelta
  self.nodes.label_topSummary = labelTopSummary
  self.nodes.badge_leaderTop = badgeLeaderTop
  self.nodes.img_leaderCrown = imgLeaderCrown
  self.nodes.label_leaderTag = labelLeaderTag

  self.cache.hpPercent = 100
  self.cache.hpText = INIT_HP_TEXT
  self.cache.shieldBarVisible = false
  self.cache.shieldBarPercent = 0
  self.cache.topSummaryText = INIT_TOP_SUMMARY_TEXT
  self.cache.leaderBadgeVisible = false

  local bm = compute_metrics(layout)
  self._metrics = bm
  local bw, bh = bm.bw, bm.bh
  local bInnerW, bInnerH = bm.bInnerW, bm.bInnerH

  local panelBladeOuter = UiStyle.CreateImage(world, {
    parent       = parent,
    name         = "panel_bladeSlotsOuter",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.WOOD_OUTER_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = hud.bladeSlotsCenter.x,
    y            = hud.bladeSlotsCenter.y,
    w            = bw,
    h            = bh,
    touchEnabled = false,
    zOrder       = 10,
  }, api)
  local panelBladeSlots = UiStyle.CreateImage(world, {
    parent       = panelBladeOuter,
    name         = "panel_bladeSlots",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.WOOD_MID_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = bw * 0.5,
    y            = bh * 0.5,
    w            = bInnerW,
    h            = bInnerH,
    touchEnabled = false,
  }, api)
  self.nodes.panel_bladeSlotsOuter = panelBladeOuter
  self.nodes.panel_bladeSlots = panelBladeSlots
  self.nodes.bladeSlots = {}
  self.nodes.bladeSlotLabels = {}
  self.nodes.bladeSlotFills = {}
  self._fillSizeCache = {}

  local slotW = bm.slotW
  local slotH = bm.slotH
  local slotStep = bm.slotStep
  local slotStartX = bm.slotStartX
  local initBladeCount = Config.BASE_BLADE_COUNT or 2
  for i = 1, MAX_BLADE_SLOTS do
    local slotName = "img_bladeSlot_" .. tostring(i)
    local isInitVisible = (i <= initBladeCount)
    local sx = slotStartX + (i - 1) * slotStep
    local slotImg = UiStyle.CreateImage(world, {
      parent       = panelBladeSlots,
      name         = slotName,
      image        = STYLE.ASSET_SOLID,
      color        = STYLE.BLADE_DUR_EMPTY_COLOR,
      stretchArea  = STYLE.SA_PANEL,
      x            = sx,
      y            = bInnerH * 0.5,
      w            = slotW,
      h            = slotH,
      visible      = isInitVisible,
      opacity      = 1.0,
      touchEnabled = false,
    }, api)
    local fillName = "img_bladeSlotFill_" .. tostring(i)
    local fillImg = UiStyle.CreateImage(world, {
      parent       = slotImg,
      name         = fillName,
      image        = STYLE.ASSET_SOLID,
      color        = STYLE.BLADE_DUR_FILL_COLOR,
      stretchArea  = STYLE.SA_PANEL,
      anchor       = { x = 0.5, y = 0 },
      x            = slotW * 0.5,
      y            = 0,
      w            = slotW,
      h            = slotH,
      visible      = isInitVisible,
      touchEnabled = false,
      zOrder       = 1,
    }, api)
    local slotLabel = UiStyle.CreateLabel(world, {
      parent       = slotImg,
      name         = "label_bladeSlot_" .. tostring(i),
      text         = tostring(i),
      x            = slotW * 0.5,
      y            = slotH * 0.5,
      w            = slotW,
      h            = slotH,
      fontSize     = bm.fsMicro,
      textColor    = STYLE.TXT_INK_COLOR,
      visible      = bm.showSlotLabel,
      touchEnabled = false,
      zOrder       = 2,
    }, api)
    self.nodes[slotName] = slotImg
    self.nodes[fillName] = fillImg
    self.nodes.bladeSlots[i] = slotImg
    self.nodes.bladeSlotLabels[i] = slotLabel
    self.nodes.bladeSlotFills[i] = fillImg
    self._fillSizeCache[i] = { w = slotW, h = slotH, ratio = 1 }
    self.cache[SLOT_VIS_KEYS[i]] = isInitVisible
    self.cache[SLOT_LBL_VIS_KEYS[i]] = bm.showSlotLabel
    self.cache[SLOT_COLOR_KEYS[i]] = color_key(STYLE.BLADE_DUR_EMPTY_COLOR)
    self.cache[SLOT_OP_KEYS[i]] = 1.0
    self.cache[SLOT_TXT_KEYS[i]] = tostring(i)
    self.cache[SLOT_TXTCOLOR_KEYS[i]] = color_key(STYLE.TXT_INK_COLOR)
    self.cache[SLOT_FILL_VIS_KEYS[i]] = isInitVisible
    self.cache[SLOT_FILL_COLOR_KEYS[i]] = color_key(STYLE.BLADE_DUR_FILL_COLOR)
  end

  local initBladeAliveText = str_format("刀数 %d/%d", initBladeCount, initBladeCount)
  local labelBladeAlive = UiStyle.CreateLabel(world, {
    parent       = panelBladeSlots,
    name         = "label_bladeAlive",
    text         = initBladeAliveText,
    x            = bInnerW - bm.alivePadR - bm.aliveLblW * 0.5,
    y            = bInnerH * 0.5,
    w            = bm.aliveLblW,
    h            = bInnerH,
    fontSize     = bm.fsBadge,
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hAlignRight,
    touchEnabled = false,
  }, api)
  self.nodes.label_bladeAlive = labelBladeAlive
  self.cache.bladeAliveText = initBladeAliveText
  self.cache.bladeAliveVisible = true

  local ringSize = hud.reforgeRingSize
  local reforgeW = 128 * scale
  local reforgeH = max(bh + 6 * scale, ringSize + 8 * scale)
  local panelReforge = UiStyle.CreateImage(world, {
    parent       = parent,
    name         = "panel_reforge",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.REFORGE_CRIMSON_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = hud.reforgeRingCenter.x,
    y            = hud.reforgeRingCenter.y,
    w            = reforgeW,
    h            = reforgeH,
    visible      = false,
    touchEnabled = false,
    zOrder       = 14,
  }, api)
  local ringBg = UiStyle.CreateImage(world, {
    parent       = panelReforge,
    name         = "img_reforgeRingBg",
    image        = STYLE.ASSET_RING_BG,
    x            = ringSize * 0.5 + 8 * scale,
    y            = reforgeH * 0.5,
    w            = ringSize,
    h            = ringSize,
    touchEnabled = false,
  }, api)
  local ringDesc = {
    Parent       = ringBg,
    Name         = "ring_reforge",
    Image        = STYLE.ASSET_RING_FILL,
    Anchor       = UiStyle.ToVector2(api, 0, 0),
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, ringSize, ringSize),
    Percent      = 0,
    Color        = UiStyle.ToColor(api, STYLE.SHIELD_GOLD_COLOR),
    TouchEnabled = false,
    LocalZOrder  = 1,
  }
  if progressNormal ~= nil then
    ringDesc.Direction = progressNormal
  end
  local ringReforge = world:CreateUnit("EUIProgressTimer", ringDesc)
  local imgReforgeIcon = UiStyle.CreateImage(world, {
    parent       = ringBg,
    name         = "img_reforgeIcon",
    image        = UiStyle.CONTROL_META.reforge.icon,
    x            = ringSize * 0.5,
    y            = ringSize * 0.5,
    w            = ringSize * 0.56,
    h            = ringSize * 0.56,
    touchEnabled = false,
    zOrder       = 2,
  }, api)
  local labelReforge = UiStyle.CreateLabel(world, {
    parent       = panelReforge,
    name         = "label_reforge",
    text         = INIT_REFORGE_TEXT,
    x            = ringSize + 40 * scale,
    y            = reforgeH * 0.5,
    w            = reforgeW - ringSize - 12 * scale,
    h            = reforgeH,
    fontSize     = scale_font(STYLE.FONT_BADGE, scale),
    textColor    = STYLE.PARCHMENT_BG_COLOR,
    touchEnabled = false,
    zOrder       = 2,
  }, api)
  local fxReforge = world:CreateUnit("EUIEffect", {
    Parent   = panelReforge,
    Name     = "fx_reforgeWarn",
    Position = UiStyle.ToVector2(api, ringSize * 0.5 + 8 * scale, reforgeH * 0.5),
    Size     = UiStyle.ToVector2(api, ringSize * 1.25, ringSize * 1.25),
    EffectId = STYLE.EFFECT_WARN_LOOP,
    LoopPlay = true,
    Visible  = false,
  })
  self.nodes.panel_reforge = panelReforge
  self.nodes.img_reforgeRingBg = ringBg
  self.nodes.ring_reforge = ringReforge
  self.nodes.img_reforgeIcon = imgReforgeIcon
  self.nodes.label_reforge = labelReforge
  self.nodes.fx_reforgeWarn = fxReforge
  self.cache.reforgeVisible = false
  self.cache.reforgePercent = 0
  self.cache.reforgeText = INIT_REFORGE_TEXT

  local ctrlW = bm.ctrlW
  local ctrlH = bm.ctrlH
  local ctrlStepX = bm.ctrlStepX
  local ctrlFs = bm.ctrlFs
  local ctrlY = hud.statusRowCenter.y
  local ctrlShield     = build_control_pill(world, api, parent, "panel_ctrlShield",     UiStyle.CONTROL_META.shield,     hud.statusRowCenter.x - 1.5 * ctrlStepX, ctrlY, ctrlW, ctrlH, scale, ctrlFs)
  local ctrlProtected  = build_control_pill(world, api, parent, "panel_ctrlProtected",  UiStyle.CONTROL_META.protected,  hud.statusRowCenter.x - 1.5 * ctrlStepX, ctrlY, ctrlW, ctrlH, scale, ctrlFs)
  local ctrlStun       = build_control_pill(world, api, parent, "panel_ctrlStun",       UiStyle.CONTROL_META.stun,       hud.statusRowCenter.x - 0.5 * ctrlStepX, ctrlY, ctrlW, ctrlH, scale, ctrlFs)
  local ctrlSlow       = build_control_pill(world, api, parent, "panel_ctrlSlow",       UiStyle.CONTROL_META.slow,       hud.statusRowCenter.x + 0.5 * ctrlStepX, ctrlY, ctrlW, ctrlH, scale, ctrlFs)
  local ctrlSpeedBoost = build_control_pill(world, api, parent, "panel_ctrlSpeedBoost", UiStyle.CONTROL_META.speedBoost, hud.statusRowCenter.x + 1.5 * ctrlStepX, ctrlY, ctrlW, ctrlH, scale, ctrlFs)

  self.nodes.ctrlShield           = ctrlShield
  self.nodes.ctrlProtected        = ctrlProtected
  self.nodes.ctrlStun             = ctrlStun
  self.nodes.ctrlSlow             = ctrlSlow
  self.nodes.ctrlSpeedBoost       = ctrlSpeedBoost
  self.nodes.panel_ctrlShield     = ctrlShield.root
  self.nodes.label_ctrlShield     = ctrlShield.label
  self.nodes.panel_ctrlProtected  = ctrlProtected.root
  self.nodes.label_ctrlProtected  = ctrlProtected.label
  self.nodes.panel_ctrlStun       = ctrlStun.root
  self.nodes.label_ctrlStun       = ctrlStun.label
  self.nodes.panel_ctrlSlow       = ctrlSlow.root
  self.nodes.label_ctrlSlow       = ctrlSlow.label
  self.nodes.panel_ctrlSpeedBoost = ctrlSpeedBoost.root
  self.nodes.label_ctrlSpeedBoost = ctrlSpeedBoost.label
  self.cache.ctrlShieldVisible     = false
  self.cache.ctrlProtectedVisible  = false
  self.cache.ctrlStunVisible       = false
  self.cache.ctrlSlowVisible       = false
  self.cache.ctrlSpeedBoostVisible = false

  return self.nodes
end

function HudSurvivalSection:get_juice_nodes()
  return {
    bar_hpGhost = self.nodes.bar_hpGhost,
    panel_topBarOuter = self.nodes.panel_topBarOuter,
    label_hpDelta = self.nodes.label_hpDelta,
  }
end

function HudSurvivalSection:apply_layout(layout, api)
  local nodes = self.nodes
  local cache = self.cache
  local layoutCache = self._layoutCache
  local hud = layout.hud
  local m = compute_metrics(layout)
  self._metrics = m
  local scale = m.scale

  set_rect(layoutCache, "topBarOuter", nodes.panel_topBarOuter, hud.topCenterPos.x, hud.topCenterPos.y, m.topW, m.topH, api)
  set_rect(layoutCache, "topBarInner", nodes.panel_topBarInner, m.topW * 0.5, m.topH * 0.5, m.topInnerW, m.topInnerH, api)
  set_rect(layoutCache, "hpBg", nodes.img_hpBg, m.topInnerW * 0.5, m.hpCenterY, m.hpW, m.hpH, api)

  set_size(layoutCache, "bar_hpGhost_sz", nodes.bar_hpGhost, m.hpW, m.hpH, api)
  set_size(layoutCache, "bar_hp_sz", nodes.bar_hp, m.hpW, m.hpH, api)
  set_size(layoutCache, "bar_shieldOverlay_sz", nodes.bar_shieldOverlay, m.hpW, m.hpH, api)
  relayout_label(layoutCache, "label_hp", nodes.label_hp, m.hpW * 0.5, m.hpH * 0.5, m.hpW, m.hpH, m.fsHudNum, api)

  local deltaW = min(144 * scale, m.topW * 0.5)
  local deltaH = min(36 * scale, m.topH * 0.5)
  relayout_label(layoutCache, "label_hpDelta", nodes.label_hpDelta, m.topW - deltaW * 0.5, m.topH + 14 * scale, deltaW, deltaH, m.fsBody, api)
  relayout_label(layoutCache, "label_topSummary", nodes.label_topSummary, m.summaryX, m.subCenterY, m.summaryW, m.subRowH, m.fsMicro, api)

  set_rect(layoutCache, "badge_leaderTop", nodes.badge_leaderTop, m.leaderX, m.subCenterY, m.leaderW, m.subRowH, api)
  local crownSz = max(8, min(20 * scale, m.subRowH * 0.72, m.leaderW * 0.28))
  local crownPad = min(6 * scale, m.leaderW * 0.08)
  set_rect(layoutCache, "img_leaderCrown", nodes.img_leaderCrown, crownPad + crownSz * 0.5, m.subRowH * 0.5, crownSz, crownSz, api)
  local tagLeft = crownPad + crownSz + max(2, 3 * scale)
  local tagW = max(1, m.leaderW - tagLeft - crownPad)
  relayout_label(layoutCache, "label_leaderTag", nodes.label_leaderTag, tagLeft + tagW * 0.5, m.subRowH * 0.5, tagW, m.subRowH, m.fsMicro, api)

  set_rect(layoutCache, "bladeSlotsOuter", nodes.panel_bladeSlotsOuter, hud.bladeSlotsCenter.x, hud.bladeSlotsCenter.y, m.bw, m.bh, api)
  set_rect(layoutCache, "bladeSlots", nodes.panel_bladeSlots, m.bw * 0.5, m.bh * 0.5, m.bInnerW, m.bInnerH, api)
  for i = 1, MAX_BLADE_SLOTS do
    local sx = m.slotStartX + (i - 1) * m.slotStep
    set_rect(layoutCache, "bladeSlot_" .. i, nodes.bladeSlots[i], sx, m.bInnerH * 0.5, m.slotW, m.slotH, api)
    relayout_label(layoutCache, "bladeSlotLbl_" .. i, nodes.bladeSlotLabels[i], m.slotW * 0.5, m.slotH * 0.5, m.slotW, m.slotH, m.fsMicro, api)
    set_visible(cache, SLOT_LBL_VIS_KEYS[i], nodes.bladeSlotLabels[i], m.showSlotLabel)
    local fillNode = nodes.bladeSlotFills[i]
    local ratio = self._fillSizeCache[i].ratio or 1
    set_position(layoutCache, "bladeSlotFillPos_" .. i, fillNode, m.slotW * 0.5, 0, api, 0.01)
    apply_fill_height(self._fillSizeCache[i], fillNode, ratio, m.slotW, m.slotH, api)
  end
  relayout_label(layoutCache, "label_bladeAlive", nodes.label_bladeAlive, m.bInnerW - m.alivePadR - m.aliveLblW * 0.5, m.bInnerH * 0.5, m.aliveLblW, m.bInnerH, m.fsBadge, api)

  set_rect(layoutCache, "panel_reforge", nodes.panel_reforge, hud.reforgeRingCenter.x, hud.reforgeRingCenter.y, m.reforgeW, m.reforgeH, api)
  local ringPad = min(8 * scale, m.reforgeW * 0.08)
  local ringCx = m.ringSize * 0.5 + ringPad
  set_rect(layoutCache, "img_reforgeRingBg", nodes.img_reforgeRingBg, ringCx, m.reforgeH * 0.5, m.ringSize, m.ringSize, api)
  set_size(layoutCache, "ring_reforge_sz", nodes.ring_reforge, m.ringSize, m.ringSize, api)
  set_rect(layoutCache, "img_reforgeIcon", nodes.img_reforgeIcon, m.ringSize * 0.5, m.ringSize * 0.5, m.ringSize * 0.56, m.ringSize * 0.56, api)
  local refLblLeft = ringPad + m.ringSize + max(2, 4 * scale)
  local refLblW = max(1, m.reforgeW - refLblLeft - ringPad * 0.5)
  relayout_label(layoutCache, "label_reforge", nodes.label_reforge, refLblLeft + refLblW * 0.5, m.reforgeH * 0.5, refLblW, m.reforgeH, m.fsBadge, api)
  set_rect(layoutCache, "fx_reforgeWarn", nodes.fx_reforgeWarn, ringCx, m.reforgeH * 0.5, m.ringSize * 1.25, m.ringSize * 1.25, api)

  apply_ctrl_pill_inner(layoutCache, "ctrlShield", nodes.ctrlShield, m.ctrlW, m.ctrlH, scale, m.ctrlFs, api)
  apply_ctrl_pill_inner(layoutCache, "ctrlProtected", nodes.ctrlProtected, m.ctrlW, m.ctrlH, scale, m.ctrlFs, api)
  apply_ctrl_pill_inner(layoutCache, "ctrlStun", nodes.ctrlStun, m.ctrlW, m.ctrlH, scale, m.ctrlFs, api)
  apply_ctrl_pill_inner(layoutCache, "ctrlSlow", nodes.ctrlSlow, m.ctrlW, m.ctrlH, scale, m.ctrlFs, api)
  apply_ctrl_pill_inner(layoutCache, "ctrlSpeedBoost", nodes.ctrlSpeedBoost, m.ctrlW, m.ctrlH, scale, m.ctrlFs, api)

  local baseX = hud.statusRowCenter.x
  local ctrlY = hud.statusRowCenter.y
  local defaults = {
    { vis = cache.ctrlShieldVisible == true,     key = "ctrlShieldPos",     node = nodes.panel_ctrlShield,     dx = -1.5 * m.ctrlStepX },
    { vis = cache.ctrlProtectedVisible == true,  key = "ctrlProtectedPos",  node = nodes.panel_ctrlProtected,  dx = -1.5 * m.ctrlStepX },
    { vis = cache.ctrlStunVisible == true,       key = "ctrlStunPos",       node = nodes.panel_ctrlStun,       dx = -0.5 * m.ctrlStepX },
    { vis = cache.ctrlSlowVisible == true,       key = "ctrlSlowPos",       node = nodes.panel_ctrlSlow,       dx =  0.5 * m.ctrlStepX },
    { vis = cache.ctrlSpeedBoostVisible == true, key = "ctrlSpeedBoostPos", node = nodes.panel_ctrlSpeedBoost, dx =  1.5 * m.ctrlStepX },
  }
  local activeList = {}
  for i = 1, #defaults do
    local item = defaults[i]
    if item.vis then
      activeList[#activeList + 1] = item
    elseif item.node then
      local px = baseX + item.dx
      set_position(cache, item.key, item.node, px, ctrlY, api, 0.5)
    end
  end
  local activeCnt = #activeList
  local halfSpan = (activeCnt + 1) * 0.5
  for i = 1, activeCnt do
    local item = activeList[i]
    if item.node then
      local px = baseX + (i - halfSpan) * m.ctrlStepX
      set_position(cache, item.key, item.node, px, ctrlY, api, 0.5)
    end
  end
end

function HudSurvivalSection:update(hudStats, maskOverride, hpPct, hpCurInt, hpMaxInt, layout, api, eventGate, localUserId, now)
  local nodes = self.nodes
  local cache = self.cache
  local scale = layout.scale

  if hpPct == nil or hpCurInt == nil or hpMaxInt == nil then
    local health = max(0, to_finite(hudStats.health, 0))
    local maxHealth = max(1, to_finite(hudStats.maxHealth, BASE_MAX_HEALTH))
    hpPct = max(0, min(100, (health / maxHealth) * 100))
    hpCurInt = to_int(ceil(health), 0)
    hpMaxInt = to_int(ceil(maxHealth), BASE_MAX_HEALTH)
  end
  set_percent(cache, "hpPercent", nodes.bar_hp, hpPct)

  if cache._hpCur ~= hpCurInt or cache._hpMax ~= hpMaxInt then
    cache._hpCur = hpCurInt
    cache._hpMax = hpMaxInt
    set_text(cache, "hpText", nodes.label_hp, str_format("HP %d/%d", hpCurInt, hpMaxInt))
  end

  local capsules = PresentationRules.derive_hud_capsules(hudStats, self._capsuleScratch, eventGate, localUserId, now)
  self._capsuleScratch = capsules
  local invulnerableRemain = capsules.invulnerableRemain
  local invulBarVisible = capsules.shieldBarVisible
  set_visible(cache, "shieldBarVisible", nodes.bar_shieldOverlay, invulBarVisible)
  if invulBarVisible then
    local invulPct = max(0, min(100, (invulnerableRemain / MAX_INVULNERABLE_DURATION) * 100))
    set_percent(cache, "shieldBarPercent", nodes.bar_shieldOverlay, invulPct)
  end

  local bladeLevel = to_int(hudStats.bladeLevel, Config.BASE_LEVEL or 0)
  local bladeMaxDur = to_int(hudStats.bladeMaxDur, 10)
  local killCount = to_int(hudStats.killCount, 0)
  if cache._sumLv ~= bladeLevel or cache._sumDur ~= bladeMaxDur or cache._sumKill ~= killCount then
    cache._sumLv = bladeLevel
    cache._sumDur = bladeMaxDur
    cache._sumKill = killCount
    set_text(
      cache,
      "topSummaryText",
      nodes.label_topSummary,
      str_format("Lv.%d (%d攻/耐) · 击杀 %d", bladeLevel, bladeMaxDur, killCount)
    )
  end
  set_visible(cache, "leaderBadgeVisible", nodes.badge_leaderTop, hudStats.isLeader == true)

  local maxBlades = min(Config.MAX_BLADE_COUNT or MAX_BLADE_SLOTS, MAX_BLADE_SLOTS)
  local bladeCount = max(0, min(maxBlades, to_int(hudStats.bladeCount, 0)))
  local mask = maskOverride
  if mask == nil then
    mask = hudStats.mask
  end
  local aliveBladeCount
  if maskOverride ~= nil then
    local cnt = 0
    for slot = 0, bladeCount - 1 do
      if Geometry.is_slot_alive(mask, slot) then
        cnt = cnt + 1
      end
    end
    aliveBladeCount = cnt
  elseif type(hudStats.blades) == "table" then
    local cnt = 0
    for i = 1, bladeCount do
      local d = hudStats.blades[i]
      if type(d) == "number" and d > 0 then
        cnt = cnt + 1
      end
    end
    aliveBladeCount = cnt
  elseif hudStats.aliveBladeCount ~= nil then
    aliveBladeCount = max(0, min(bladeCount, to_int(hudStats.aliveBladeCount, 0)))
  elseif mask ~= nil then
    local cnt = 0
    for slot = 0, bladeCount - 1 do
      if Geometry.is_slot_alive(mask, slot) then
        cnt = cnt + 1
      end
    end
    aliveBladeCount = cnt
  else
    aliveBladeCount = bladeCount
  end
  if mask == nil then
    mask = (aliveBladeCount > 0) and Geometry.full_mask(aliveBladeCount) or 0
  end

  local blades = type(hudStats.blades) == "table" and hudStats.blades or nil
  local maxDurVal = max(1, to_finite(hudStats.bladeMaxDur, 10))
  local slotW = self._metrics.slotW
  local slotH = self._metrics.slotH
  local bladeSlots = nodes.bladeSlots
  local bladeSlotFills = nodes.bladeSlotFills
  local bladeSlotLabels = nodes.bladeSlotLabels
  for i = 1, MAX_BLADE_SLOTS do
    local slotNode = bladeSlots[i]
    local fillNode = bladeSlotFills[i]
    local slotLbl = bladeSlotLabels[i]
    if i <= bladeCount then
      local ratio
      if maskOverride ~= nil then
        if not Geometry.is_slot_alive(maskOverride, i - 1) then
          ratio = 0
        else
          local d = blades and blades[i] or nil
          if type(d) == "number" and d > 0 then
            ratio = clamp_ratio(d / maxDurVal)
          else
            ratio = 1
          end
        end
      elseif blades ~= nil then
        local d = blades[i]
        ratio = (type(d) == "number" and d > 0) and clamp_ratio(d / maxDurVal) or 0
      else
        ratio = Geometry.is_slot_alive(mask, i - 1) and 1 or 0
      end

      set_visible(cache, SLOT_VIS_KEYS[i], slotNode, true)
      local isFullAlive = ratio > 0
      set_color(cache, SLOT_COLOR_KEYS[i], slotNode, isFullAlive and STYLE.BLADE_DUR_EMPTY_COLOR or STYLE.BLADE_DUR_BROKEN_COLOR, api)
      set_opacity(cache, SLOT_OP_KEYS[i], slotNode, isFullAlive and 1.0 or 0.55)
      set_text(cache, SLOT_TXT_KEYS[i], slotLbl, isFullAlive and SLOT_NUM_STRS[i] or "✕")
      set_color(cache, SLOT_TXTCOLOR_KEYS[i], slotLbl, isFullAlive and STYLE.TXT_INK_COLOR or STYLE.TXT_MUTED_COLOR, api, "TextColor")
      set_visible(cache, SLOT_FILL_VIS_KEYS[i], fillNode, isFullAlive)
      if isFullAlive then
        set_color(cache, SLOT_FILL_COLOR_KEYS[i], fillNode, ratio <= LOW_RATIO and STYLE.BLADE_DUR_LOW_COLOR or STYLE.BLADE_DUR_FILL_COLOR, api)
      end
      apply_fill_height(self._fillSizeCache[i], fillNode, ratio, slotW, slotH, api)
    else
      set_visible(cache, SLOT_VIS_KEYS[i], slotNode, false)
      set_visible(cache, SLOT_FILL_VIS_KEYS[i], fillNode, false)
    end
  end

  local isDead = capsules.isDead
  local reforgeRemain = max(0, to_finite(hudStats.reforgeRemain, 0))
  local showReforge = (not isDead) and (aliveBladeCount == 0) and (reforgeRemain > 0)
  local prevReforgeVisible = cache.reforgeVisible == true
  set_visible(cache, "reforgeVisible", nodes.panel_reforge, showReforge)
  if nodes.fx_reforgeWarn and showReforge ~= prevReforgeVisible then
    nodes.fx_reforgeWarn.Visible = showReforge
    if showReforge and nodes.fx_reforgeWarn.PlayAnimation then
      pcall(nodes.fx_reforgeWarn.PlayAnimation, nodes.fx_reforgeWarn)
    elseif (not showReforge) and nodes.fx_reforgeWarn.StopAnimation then
      pcall(nodes.fx_reforgeWarn.StopAnimation, nodes.fx_reforgeWarn)
    end
  end

  if showReforge then
    local ringPct = max(0, min(100, (reforgeRemain / REFORGE_DURATION) * 100))
    set_percent(cache, "reforgePercent", nodes.ring_reforge, ringPct)
    local refTenths = floor(reforgeRemain * 10 + 0.5)
    if cache._reforgeTenths ~= refTenths then
      cache._reforgeTenths = refTenths
      set_text(cache, "reforgeText", nodes.label_reforge, str_format("%.1fs", reforgeRemain))
    end
    set_visible(cache, "bladeAliveVisible", nodes.label_bladeAlive, false)
  else
    set_visible(cache, "bladeAliveVisible", nodes.label_bladeAlive, true)
    if cache._aliveBladeCnt ~= aliveBladeCount or cache._aliveBladeTot ~= bladeCount then
      cache._aliveBladeCnt = aliveBladeCount
      cache._aliveBladeTot = bladeCount
      set_text(cache, "bladeAliveText", nodes.label_bladeAlive, str_format("刀数 %d/%d", aliveBladeCount, bladeCount))
    end
  end

  local stunRemain = capsules.stunRemain
  local slowRemain = capsules.slowRemain
  local speedBoostRemain = capsules.speedBoostRemain
  local ctrlCount = 0
  local c1k, c1n, c2k, c2n, c3k, c3n, c4k, c4n

  if capsules.primarySlot == "shield" then
    set_visible(cache, "ctrlShieldVisible", nodes.panel_ctrlShield, true)
    set_visible(cache, "ctrlProtectedVisible", nodes.panel_ctrlProtected, false)
    local st = floor(capsules.primaryRemain * 10 + 0.5)
    if cache._shieldTenths ~= st then
      cache._shieldTenths = st
      set_text(cache, "ctrlShieldText", nodes.label_ctrlShield, str_format("无敌 %.1fs", capsules.primaryRemain))
    end
    ctrlCount = 1
    c1k, c1n = "ctrlShieldPos", nodes.panel_ctrlShield
  elseif capsules.primarySlot == "protected" then
    set_visible(cache, "ctrlShieldVisible", nodes.panel_ctrlShield, false)
    set_visible(cache, "ctrlProtectedVisible", nodes.panel_ctrlProtected, true)
    local pt = floor(capsules.primaryRemain * 10 + 0.5)
    if cache._protectedTenths ~= pt then
      cache._protectedTenths = pt
      set_text(cache, "ctrlProtectedText", nodes.label_ctrlProtected, str_format("保护 %.1fs", capsules.primaryRemain))
    end
    ctrlCount = 1
    c1k, c1n = "ctrlProtectedPos", nodes.panel_ctrlProtected
  else
    set_visible(cache, "ctrlShieldVisible", nodes.panel_ctrlShield, false)
    set_visible(cache, "ctrlProtectedVisible", nodes.panel_ctrlProtected, false)
  end

  if capsules.stunVisible then
    set_visible(cache, "ctrlStunVisible", nodes.panel_ctrlStun, true)
    local st = floor(stunRemain * 10 + 0.5)
    if cache._stunTenths ~= st then
      cache._stunTenths = st
      set_text(cache, "ctrlStunText", nodes.label_ctrlStun, str_format("眩晕 %.1fs", stunRemain))
    end
    ctrlCount = ctrlCount + 1
    if ctrlCount == 1 then
      c1k, c1n = "ctrlStunPos", nodes.panel_ctrlStun
    else
      c2k, c2n = "ctrlStunPos", nodes.panel_ctrlStun
    end
  else
    set_visible(cache, "ctrlStunVisible", nodes.panel_ctrlStun, false)
  end

  if capsules.slowVisible then
    set_visible(cache, "ctrlSlowVisible", nodes.panel_ctrlSlow, true)
    local st = floor(slowRemain * 10 + 0.5)
    if cache._slowTenths ~= st then
      cache._slowTenths = st
      set_text(cache, "ctrlSlowText", nodes.label_ctrlSlow, str_format("减速 %.1fs", slowRemain))
    end
    ctrlCount = ctrlCount + 1
    if ctrlCount == 1 then
      c1k, c1n = "ctrlSlowPos", nodes.panel_ctrlSlow
    elseif ctrlCount == 2 then
      c2k, c2n = "ctrlSlowPos", nodes.panel_ctrlSlow
    else
      c3k, c3n = "ctrlSlowPos", nodes.panel_ctrlSlow
    end
  else
    set_visible(cache, "ctrlSlowVisible", nodes.panel_ctrlSlow, false)
  end

  if capsules.speedBoostVisible then
    set_visible(cache, "ctrlSpeedBoostVisible", nodes.panel_ctrlSpeedBoost, true)
    local st = floor(speedBoostRemain * 10 + 0.5)
    if cache._speedBoostTenths ~= st then
      cache._speedBoostTenths = st
      set_text(cache, "ctrlSpeedBoostText", nodes.label_ctrlSpeedBoost, str_format("加速 %.1fs", speedBoostRemain))
    end
    ctrlCount = ctrlCount + 1
    if ctrlCount == 1 then
      c1k, c1n = "ctrlSpeedBoostPos", nodes.panel_ctrlSpeedBoost
    elseif ctrlCount == 2 then
      c2k, c2n = "ctrlSpeedBoostPos", nodes.panel_ctrlSpeedBoost
    elseif ctrlCount == 3 then
      c3k, c3n = "ctrlSpeedBoostPos", nodes.panel_ctrlSpeedBoost
    else
      c4k, c4n = "ctrlSpeedBoostPos", nodes.panel_ctrlSpeedBoost
    end
  else
    set_visible(cache, "ctrlSpeedBoostVisible", nodes.panel_ctrlSpeedBoost, false)
  end

  if ctrlCount > 0 then
    local stepX = (self._metrics and self._metrics.ctrlStepX) or (176 * scale)
    local baseCenterX = layout.hud.statusRowCenter.x
    local ctrlY = layout.hud.statusRowCenter.y
    local halfSpan = (ctrlCount + 1) * 0.5
    set_position(cache, c1k, c1n, baseCenterX + (1 - halfSpan) * stepX, ctrlY, api)
    if ctrlCount >= 2 then
      set_position(cache, c2k, c2n, baseCenterX + (2 - halfSpan) * stepX, ctrlY, api)
    end
    if ctrlCount >= 3 then
      set_position(cache, c3k, c3n, baseCenterX + (3 - halfSpan) * stepX, ctrlY, api)
    end
    if ctrlCount == 4 then
      set_position(cache, c4k, c4n, baseCenterX + (4 - halfSpan) * stepX, ctrlY, api)
    end
  end

  return bladeLevel, bladeCount, hpMaxInt, isDead, stunRemain
end

function HudSurvivalSection:destroy()
  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self._metrics = nil
end

return HudSurvivalSection
