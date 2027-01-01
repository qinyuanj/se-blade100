local Config        = require("common.kernel.api").Config
local Geometry          = require("common.kernel.api").Geometry
local UiStyle       = require("client.ui_kit.api").UiStyle
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives
local CombatJuice2D = require("client.ui_kit.api").CombatJuice2D

local STYLE = UiStyle.STYLE
local COLOR = UiStyle.COLOR
local MIN_FILL_PX = UiStyle.BLADE_DUR_MIN_FILL_PX
local LOW_RATIO = UiStyle.BLADE_DUR_LOW_RATIO
local FCT_OUTLINE_COLOR = CombatJuice2D.FCT_OUTLINE_COLOR

-- #214 原型按 21 格设计，Config 成长上限为 22（2 + 20），槽位数从 Config 上限推导以兼容第 22 把刀。
local MAX_BLADE_SLOTS = math.max(1, Config.MAX_BLADE_COUNT or 21)
local REFORGE_DURATION_SEC = Config.REFORGE_DURATION or 2.0
local MAX_INVULNERABLE_DURATION = Config.MAX_INVULNERABLE_DURATION or 15.0
local BASE_MAX_HEALTH = Config.BASE_MAX_HEALTH or 500
local BASE_BLADE_DUR = Config.BASE_BLADE_DUR or 10
local INIT_HP_TEXT = string.format("HP %d/%d", BASE_MAX_HEALTH, BASE_MAX_HEALTH)
local INIT_HP_BAR_TEXT = string.format("%d/%d", BASE_MAX_HEALTH, BASE_MAX_HEALTH)
local INIT_REFORGE_TEXT = string.format("%.1fs", REFORGE_DURATION_SEC)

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
local ids_match = EuiPrimitives.ids_match

local set_visible = EuiPrimitives.set_visible
local set_text = EuiPrimitives.set_text
local set_color = EuiPrimitives.set_color
local set_opacity = EuiPrimitives.set_opacity
local set_percent = EuiPrimitives.set_percent
local set_position = EuiPrimitives.set_position
local set_font_size = EuiPrimitives.set_font_size
local set_size = EuiPrimitives.set_size
local set_rect = EuiPrimitives.set_rect
local relayout_label = EuiPrimitives.relayout_label

local SLOT_VIS_KEYS = {}
local SLOT_COLOR_KEYS = {}
local SLOT_OP_KEYS = {}
local SLOT_FILL_VIS_KEYS = {}
local SLOT_FILL_COLOR_KEYS = {}
for i = 1, MAX_BLADE_SLOTS do
  SLOT_VIS_KEYS[i] = "slotVis_" .. i
  SLOT_COLOR_KEYS[i] = "slotColor_" .. i
  SLOT_OP_KEYS[i] = "slotOp_" .. i
  SLOT_FILL_VIS_KEYS[i] = "slotFillVis_" .. i
  SLOT_FILL_COLOR_KEYS[i] = "slotFillColor_" .. i
end

local RATIO_WRITE_EPS = 1e-6
local SLOT_WIDTH_WRITE_EPS_PX = 0.01
local FILL_HEIGHT_WRITE_EPS_PX = 0.5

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
  if boundaryChanged or abs(ratio - prevR) > RATIO_WRITE_EPS
    or abs(slotW - sizeTable.w) > SLOT_WIDTH_WRITE_EPS_PX
    or abs(fillH - sizeTable.h) > FILL_HEIGHT_WRITE_EPS_PX then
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
  return { root = pill, icon = icon, label = label, title = meta.label, visible = false }
end

local function update_pill(pill, visible, remain)
  set_visible(pill, "visible", pill.root, visible)
  if visible then
    local tenths = floor(remain * 10 + 0.5)
    if tenths ~= pill.tenths then
      pill.tenths = tenths
      set_text(pill, "text", pill.label, str_format("%s %.1fs", pill.title, remain))
    end
  end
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
  self._slotRatios = {}
  return self
end

local PILL_SLOTS = {
  { key = "ctrlShield", meta = UiStyle.CONTROL_META.shield, side = "leftX", row = 1 },
  { key = "ctrlProtected", meta = UiStyle.CONTROL_META.protected, side = "rightX", row = 1 },
  { key = "ctrlStun", meta = UiStyle.CONTROL_META.stun, side = "leftX", row = 0 },
  { key = "ctrlSlow", meta = UiStyle.CONTROL_META.slow, side = "rightX", row = 0 },
  { key = "ctrlSpeedBoost", meta = UiStyle.CONTROL_META.speedBoost, side = "leftX", row = -1 },
}

local function create_ring(world, api, parent, name, color, order, percent, opacity)
  local enums = api.Enums
  return EuiPrimitives.create_unit(world, "EUIProgressTimer", {
    Parent = parent, Name = name, LocalZOrder = order,
    Image = STYLE.ASSET_RING_FILL, Color = UiStyle.ToColor(api, color),
    Direction = enums and enums.EUIProgressDirection and enums.EUIProgressDirection.Normal,
    Anchor = UiStyle.ToVector2(api, 0.5, 0.5), Position = UiStyle.ToVector2(api, 0, 0),
    Size = UiStyle.ToVector2(api, 1, 1), Percent = percent, Opacity = opacity or 1,
    TouchEnabled = false,
  })
end

local function create_text(world, api, parent, name, text, color)
  return UiStyle.CreateLabel(world, {
    parent = parent, name = name, text = text, textColor = color, zOrder = 5,
    x = 0, y = 0, w = 1, h = 1, fontSize = STYLE.FONT_MICRO, touchEnabled = false,
  }, api)
end

function HudSurvivalSection:init(opts)
  local world, api, parent = opts.world, opts.api, opts.parent
  local nodes = self.nodes
  local initBladeCount = Config.BASE_BLADE_COUNT or 2
  local ring = EuiPrimitives.create_unit(world, "EUILayout", {
    Name = "panel_hudRing", Parent = parent, TouchEnabled = false, SwallowTouchEnabled = false,
    Anchor = UiStyle.ToVector2(api, 0.5, 0.5), LocalZOrder = 10,
  })
  nodes.panel_hudRing = ring
  nodes.img_hpBg = create_ring(world, api, ring, "img_hpBg", STYLE.HP_RING_BG_COLOR, 1, 100)
  nodes.bar_hpGhost = create_ring(world, api, ring, "bar_hpGhost", STYLE.HUD_HP_GHOST_COLOR, 2, 100)
  nodes.bar_hp = create_ring(world, api, ring, "bar_hp", STYLE.HUD_HP_FILL_COLOR, 3, 100)
  nodes.bar_shieldOverlay = create_ring(world, api, ring, "bar_shieldOverlay", STYLE.SHIELD_GOLD_COLOR, 4, 0, STYLE.HUD_SHIELD_OVERLAY_OPACITY)
  nodes.bar_shieldOverlay.Visible = false
  nodes.bar_hpFlash = create_ring(world, api, ring, "bar_hpFlash", STYLE.HP_RING_BG_COLOR, 5, 100)
  nodes.bar_hpFlash.Visible = false
  nodes.label_hpDelta = UiStyle.CreateLabel(world, {
    parent = parent, name = "label_hpDelta", text = "", visible = false,
    x = 0, y = 0, w = 1, h = 1, fontSize = STYLE.FONT_HUD_NUM, zOrder = 15,
    textColor = COLOR.FCT_VICTIM, outlineEnabled = true, outlineColor = FCT_OUTLINE_COLOR,
    touchEnabled = false,
  }, api)
  nodes.panel_selfHealthBar = UiStyle.CreateImage(world, {
    parent = parent, name = "panel_selfHealthBar", image = STYLE.ASSET_SOLID,
    color = STYLE.HUD_SELF_HEALTH_BORDER_COLOR, stretchArea = STYLE.SA_PANEL,
    x = 0, y = 0, w = 1, h = 1, touchEnabled = false, zOrder = 8,
  }, api)
  nodes.img_selfHealthTrack = UiStyle.CreateImage(world, {
    parent = nodes.panel_selfHealthBar, name = "img_selfHealthTrack", image = STYLE.ASSET_SOLID,
    color = STYLE.HUD_SELF_HEALTH_TRACK_COLOR, stretchArea = STYLE.SA_PANEL,
    x = 0, y = 0, w = 1, h = 1, touchEnabled = false, zOrder = 1,
  }, api)
  local progress_dir = api.Enums and api.Enums.EUIProgressDirection and api.Enums.EUIProgressDirection.Normal or nil
  nodes.bar_selfHealthGhost = EuiPrimitives.create_unit(world, "EUILoadingBar", {
    Parent = nodes.img_selfHealthTrack, Name = "bar_selfHealthGhost",
    Image = STYLE.ASSET_PROGRESS_FILL,
    Anchor = UiStyle.ToVector2(api, 0, 0), Position = UiStyle.ToVector2(api, 0, 0),
    Size = UiStyle.ToVector2(api, 1, 1), Percent = 100, Direction = progress_dir,
    Color = UiStyle.ToColor(api, STYLE.HUD_SELF_HEALTH_GHOST_COLOR),
    TouchEnabled = false, LocalZOrder = 1,
  })
  nodes.bar_selfHealthFill = EuiPrimitives.create_unit(world, "EUILoadingBar", {
    Parent = nodes.img_selfHealthTrack, Name = "bar_selfHealthFill",
    Image = STYLE.ASSET_PROGRESS_FILL,
    Anchor = UiStyle.ToVector2(api, 0, 0), Position = UiStyle.ToVector2(api, 0, 0),
    Size = UiStyle.ToVector2(api, 1, 1), Percent = 100, Direction = progress_dir,
    Color = UiStyle.ToColor(api, STYLE.HUD_SELF_HEALTH_GREEN_COLOR),
    TouchEnabled = false, LocalZOrder = 2,
  })
  nodes.label_selfHealthValue = UiStyle.CreateLabel(world, {
    parent = nodes.panel_selfHealthBar, name = "label_selfHealthValue", text = INIT_HP_BAR_TEXT,
    x = 0, y = 0, w = 1, h = 1, fontSize = STYLE.FONT_HUD_NUM,
    textColor = STYLE.HUD_SELF_HEALTH_TEXT_COLOR, outlineEnabled = true,
    outlineColor = STYLE.HUD_SELF_HEALTH_BORDER_COLOR, outlineWidth = 2,
    touchEnabled = false, zOrder = 3,
  }, api)
  nodes.panel_selfHealthCounts = UiStyle.CreateImage(world, {
    parent = parent, name = "panel_selfHealthCounts", image = STYLE.ASSET_SOLID,
    color = STYLE.HUD_SELF_HEALTH_COUNTS_BG_COLOR, stretchArea = STYLE.SA_PANEL,
    x = 0, y = 0, w = 1, h = 1, touchEnabled = false, zOrder = 7,
  }, api)
  nodes.label_selfHealthBlades = UiStyle.CreateLabel(world, {
    parent = nodes.panel_selfHealthCounts, name = "label_selfHealthBlades",
    text = str_format("刀数 %d/%d", initBladeCount, initBladeCount),
    x = 0, y = 0, w = 1, h = 1, fontSize = STYLE.FONT_BADGE,
    textColor = STYLE.HUD_TXT_STRONG_COLOR, touchEnabled = false,
  }, api)
  nodes.label_selfHealthKills = UiStyle.CreateLabel(world, {
    parent = nodes.panel_selfHealthCounts, name = "label_selfHealthKills",
    text = "击杀 0", x = 0, y = 0, w = 1, h = 1, fontSize = STYLE.FONT_BADGE,
    textColor = STYLE.HUD_TXT_STRONG_COLOR, touchEnabled = false,
  }, api)
  nodes.label_bladeFeedback = UiStyle.CreateLabel(world, {
    parent = parent, name = "label_bladeFeedback", text = "", visible = false,
    x = 0, y = 0, w = 1, h = 1, fontSize = STYLE.FONT_SUBTITLE,
    textColor = STYLE.BLADE_DUR_FILL_COLOR, outlineEnabled = true,
    outlineColor = FCT_OUTLINE_COLOR, outlineWidth = 3,
    touchEnabled = false, zOrder = 22,
  }, api)
  nodes.img_bladeJoinFx = UiStyle.CreateImage(world, {
    parent = ring, name = "img_bladeJoinFx", image = STYLE.ASSET_CIRCLE,
    color = STYLE.BLADE_DUR_FILL_COLOR, x = 0, y = 0, w = 1, h = 1,
    visible = false, opacity = 0, touchEnabled = false, zOrder = 8,
  }, api)
  self._api = api
  self._layout = opts.layout
  self._hpPct = 100
  self._feedbackRemain = 0
  self._joinFxRemain = 0
  self._bladePulseRemain = 0
  self._bladeBaseFont = 12
  self._ringHalf = opts.layout.hud.ringOuterDiameter * 0.5
  self._ringDiameter = opts.layout.hud.ringOuterDiameter
  self._pendingPickupKind = nil
  self._pendingPickupUntil = 0
  self._suppressBladeFeedbackUntil = 0
  self._lastBladeTransition = nil
  self._prevDead = false
  nodes.bladeSlots, nodes.bladeSlotFills = {}, {}
  self._fillSizeCache = {}
  self._slotRatios = {}
  local slotW, slotH = opts.layout.hud.bladeTickMaxW, opts.layout.hud.bladeTickLength
  for i = 1, MAX_BLADE_SLOTS do
    local slotName = "img_bladeSlot_" .. tostring(i)
    local isInitVisible = (i <= initBladeCount)
    local slotImg = UiStyle.CreateImage(world, {
      parent       = ring,
      name         = slotName,
      image        = STYLE.ASSET_SOLID,
      color        = STYLE.BLADE_DUR_EMPTY_COLOR,
      anchor       = { x = 0.5, y = 0.5 },
      x            = 0,
      y            = 0,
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
      anchor       = { x = 0.5, y = 0 },
      x            = slotW * 0.5,
      y            = 0,
      w            = slotW,
      h            = slotH,
      visible      = isInitVisible,
      touchEnabled = false,
      zOrder       = 1,
    }, api)
    nodes[slotName] = slotImg
    nodes[fillName] = fillImg
    nodes.bladeSlots[i] = slotImg
    nodes.bladeSlotFills[i] = fillImg
    self._fillSizeCache[i] = { w = slotW, h = slotH, ratio = 1 }
    self._slotRatios[i] = 1
    self.cache[SLOT_VIS_KEYS[i]] = isInitVisible
    self.cache[SLOT_COLOR_KEYS[i]] = color_key(STYLE.BLADE_DUR_EMPTY_COLOR)
    self.cache[SLOT_OP_KEYS[i]] = 1.0
    self.cache[SLOT_FILL_VIS_KEYS[i]] = isInitVisible
    self.cache[SLOT_FILL_COLOR_KEYS[i]] = color_key(STYLE.BLADE_DUR_FILL_COLOR)
  end

  local center = UiStyle.CreateImage(world, {
    parent = ring, name = "panel_hudCenter", image = STYLE.ASSET_CIRCLE, color = STYLE.HUD_CENTER_BG_COLOR,
    x = 0, y = 0, w = 1, h = 1, touchEnabled = false, zOrder = 5,
  }, api)
  nodes.panel_hudCenter = center
  nodes.label_topSummary = create_text(world, api, center, "label_topSummary", "Lv." .. Config.BASE_LEVEL, STYLE.HUD_TXT_STRONG_COLOR)
  nodes.label_bladeAlive = create_text(world, api, center, "label_bladeAlive", str_format("刀数 %d/%d", initBladeCount, initBladeCount), STYLE.SHIELD_GOLD_COLOR)
  nodes.label_hp = create_text(world, api, center, "label_hp", INIT_HP_TEXT, STYLE.HUD_TXT_STRONG_COLOR)
  nodes.label_hudMeta = create_text(world, api, center, "label_hudMeta", "", STYLE.HUD_TXT_DIM_COLOR)
  nodes.badge_leaderTop = UiStyle.CreateImage(world, {
    parent = center, name = "badge_leaderTop", image = STYLE.ASSET_SOLID, color = STYLE.LEADER_RED_COLOR,
    x = 0, y = 0, w = 1, h = 1, touchEnabled = false, visible = false, zOrder = 6,
  }, api)
  nodes.img_leaderCrown = UiStyle.CreateImage(world, {
    parent = nodes.badge_leaderTop, name = "img_leaderCrown", image = STYLE.ASSET_CROWN,
    x = 0, y = 0, w = 1, h = 1, touchEnabled = false,
  }, api)
  nodes.label_leaderTag = create_text(world, api, nodes.badge_leaderTop, "label_leaderTag", "榜首", STYLE.HUD_TXT_STRONG_COLOR)
  nodes.panel_reforge = EuiPrimitives.create_unit(world, "EUILayout", {
    Parent = center, Name = "panel_reforge", Visible = false, TouchEnabled = false, SwallowTouchEnabled = false,
    Anchor = UiStyle.ToVector2(api, 0.5, 0.5), LocalZOrder = 4,
  })
  nodes.ring_reforge = create_ring(world, api, nodes.panel_reforge, "ring_reforge", STYLE.SHIELD_GOLD_COLOR, 1, 0)
  nodes.ring_reforge.Visible = false
  nodes.label_reforge = create_text(world, api, nodes.panel_reforge, "label_reforge", INIT_REFORGE_TEXT, STYLE.BLADE_DUR_LOW_COLOR)
  nodes.label_reforge.Visible = false
  nodes.fx_reforgeWarn = EuiPrimitives.create_unit(world, "EUIEffect", {
    Parent = nodes.panel_reforge, Name = "fx_reforgeWarn", EffectId = STYLE.EFFECT_WARN_LOOP,
    LoopPlay = true, Visible = false, TouchEnabled = false, LocalZOrder = 2,
  })
  local caps = opts.layout.hud.capsules
  for _, spec in ipairs(PILL_SLOTS) do
    local key = spec.key
    local pill = build_control_pill(world, api, parent, "panel_" .. key, spec.meta, 0, 0, caps.pillW, caps.pillH, opts.layout.scale)
    nodes[key] = pill
    nodes["panel_" .. key] = pill.root
    nodes["label_" .. key] = pill.label
  end
  self._juiceNodes = {
    bar_hpGhost = nodes.bar_hpGhost,
    bar_selfHealthGhost = nodes.bar_selfHealthGhost,
    bar_hpFlash = nodes.bar_hpFlash,
    label_hpDelta = nodes.label_hpDelta,
  }
  self._bladeCount = initBladeCount
  self:apply_layout(opts.layout, api)
  return nodes
end

function HudSurvivalSection:get_juice_nodes()
  return self._juiceNodes
end

local function layout_ticks(self, hud, count, api)
  self._bladeCount = count
  local divisions = max(2, count)
  local outer = hud.ringOuterDiameter * 0.5
  local density = (divisions - 2) / (MAX_BLADE_SLOTS - 2)
  local length = max(0.5, hud.bladeTickLength * (1 - 0.10 * density))
  local chord = max(0.5, 2 * max(0.25, outer - length) * math.sin(math.pi / divisions))
  local width = max(0.5, min(hud.bladeTickMaxW, max(hud.bladeTickMinW, chord * 0.42), chord * 0.65))
  local radius = max(0.25, math.sqrt(max(0.25, outer ^ 2 - (width * 0.5) ^ 2)) - length * 0.5)
  self._slotW, self._slotH = width, length
  for index = 1, MAX_BLADE_SLOTS do
    local slot = self.nodes.bladeSlots[index]
    local fill = self.nodes.bladeSlotFills[index]
    local size = self._fillSizeCache[index]
    -- EUI 布局原点在左下、Y 轴向上；实测 Rotation 正方向为屏幕顺时针，与十二点起顺时针角度公式一致。
    local degrees = index <= count and (index - 1) * 360 / divisions or 0
    local angle = math.rad(degrees)
    set_position(size, "center", slot, outer + radius * math.sin(angle), outer + radius * math.cos(angle), api, 0.001)
    EuiPrimitives.set_rotation(size, "angle", slot, degrees)
    if size.w ~= width or size.length ~= length then
      size.length = length
      slot.Size = UiStyle.ToVector2(api, width, length)
      fill.Position = UiStyle.ToVector2(api, width * 0.5, 0)
      size.w, size.h = width, fill_height_for_ratio(size.ratio, length)
      fill.Size = UiStyle.ToVector2(api, width, size.h)
    end
  end
end

local function fit_line(boxWidthPx, boxHeightPx, maxTextEmUnits)
  return EuiPrimitives.fit_font(max(1, floor(boxWidthPx / maxTextEmUnits)), boxHeightPx, 0.92, 1)
end

local function fit_label_font(text, boxWidthPx, boxHeightPx)
  local units = EuiPrimitives.estimate_text_width(text, 1)
  local maxByWidth = units > 0 and floor(max(1, boxWidthPx) * 0.96 / units) or math.huge
  local maxByHeight = max(1, floor(boxHeightPx * 0.92))
  return max(1, min(maxByWidth, maxByHeight))
end

local function set_fitted_text(cache, layoutCache, textKey, fsKey, node, text)
  local nextText = text or ""
  local changed = cache[textKey] ~= nextText
  set_text(cache, textKey, node, nextText)
  if changed then
    local sz = node.Size
    local boxWidthPx = (sz and sz.x) or 1
    local boxHeightPx = (sz and sz.y) or 1
    set_font_size(layoutCache, fsKey, node, fit_label_font(nextText, boxWidthPx, boxHeightPx))
  end
end

local HP_LAYERS = { "img_hpBg", "bar_hpGhost", "bar_hp", "bar_shieldOverlay", "bar_hpFlash" }
local CENTER_LABEL_SPECS = {
  { key = "level", nodeKey = "label_topSummary", yRatio = 0.77, wRatio = 0.62, hRatio = 0.16 },
  { key = "alive", nodeKey = "label_bladeAlive", yRatio = 0.56, wRatio = 0.90, hRatio = 0.20 },
  { key = "hp", nodeKey = "label_hp", yRatio = 0.37, wRatio = 0.88, hRatio = 0.15 },
  { key = "meta", nodeKey = "label_hudMeta", yRatio = 0.21, wRatio = 0.82, hRatio = 0.13 },
}

local function apply_blade_label_font(self)
  local node = self.nodes and self.nodes.label_selfHealthBlades
  if not node then
    return
  end
  local base = self._bladeBaseFont or 12
  local remain = self._bladePulseRemain or 0
  local factor = 1.0
  if remain > 0 then
    local progress = remain / UiStyle.HUD_SELF_HEALTH_NEW_BLADE_FX_SEC
    factor = 1.0 + 0.35 * progress
  end
  local fs = max(1, floor(base * factor + 0.5))
  set_font_size(self._layoutCache, "selfHealthBlades_fs", node, fs)
end

local function apply_join_fx_visuals(self)
  local node = self.nodes and self.nodes.img_bladeJoinFx
  if not node then
    return
  end
  local remain = self._joinFxRemain or 0
  if remain > 0 and self._ringDiameter then
    local progress = 1.0 - remain / UiStyle.HUD_SELF_HEALTH_NEW_BLADE_FX_SEC
    local size = self._ringDiameter * (0.24 + 0.36 * progress)
    set_rect(self._layoutCache, "bladeJoinFx", node, self._ringHalf or 0, self._ringHalf or 0, size, size, self._api)
    set_visible(self.cache, "bladeJoinFxVisible", node, true)
    set_opacity(self.cache, "bladeJoinFxOpacity", node, max(0.0, 0.85 * (1.0 - progress)))
  else
    set_visible(self.cache, "bladeJoinFxVisible", node, false)
    set_opacity(self.cache, "bladeJoinFxOpacity", node, 0.0)
  end
end

local function apply_blade_feedback_visuals(self)
  local node = self.nodes and self.nodes.label_bladeFeedback
  if not node then
    return
  end
  local remain = self._feedbackRemain or 0
  if remain <= 0 then
    return
  end
  local dur = UiStyle.HUD_SELF_HEALTH_FEEDBACK_SEC
  local progress = max(0, min(1, 1.0 - remain / dur))
  local y = (self._feedbackBaseY or 0) + (self._feedbackRise or 0) * progress
  relayout_label(self._layoutCache, "bladeFeedback", node, self._feedbackBaseX or 0, y,
    self._feedbackW or 1, self._feedbackH or 1, self._feedbackFontSize or 12, self._api)
  local fade = min(1.0, (remain / dur) / 0.35)
  set_opacity(self.cache, "bladeFeedbackOpacity", node, max(0.0, fade))
end

local function trigger_blade_feedback(self, text)
  local node = self.nodes and self.nodes.label_bladeFeedback
  if not node then
    return
  end
  self._feedbackRemain = UiStyle.HUD_SELF_HEALTH_FEEDBACK_SEC
  set_text(self.cache, "bladeFeedbackText", node, text)
  set_visible(self.cache, "bladeFeedbackVisible", node, true)
  apply_blade_feedback_visuals(self)
end

local function trigger_blade_transition(self, kind)
  if kind == "new_blade" then
    self._bladePulseRemain = UiStyle.HUD_SELF_HEALTH_NEW_BLADE_FX_SEC
    self._joinFxRemain = UiStyle.HUD_SELF_HEALTH_NEW_BLADE_FX_SEC
    trigger_blade_feedback(self, "新刀加入")
  elseif kind == "repair" then
    trigger_blade_feedback(self, "修刀")
  end
  if self._lastBladeTransition then
    self._lastBladeTransition.triggered = true
  end
end

function HudSurvivalSection:push_fx_event(ev, localUserId, now)
  if type(ev) ~= "table" or localUserId == nil then
    return
  end
  local nowNum = to_finite(now, 0)
  if ev.type == "loot_drop_pickup" and ids_match(ev.userId, localUserId) then
    local kind = ev.bladeChange
    if kind ~= "new_blade" and kind ~= "repair" and kind ~= "none" then
      local isCount = ev.rewardKind == "upgrade" and (
        ev.rewardId == "blade_count"
        or (Config.UPGRADE_TYPE and ev.dropType == Config.UPGRADE_TYPE.BLADE_COUNT)
      )
      kind = isCount and "new_blade" or "repair"
    end
    if kind == "none" then
      self._pendingPickupKind = nil
      return
    end
    local last = self._lastBladeTransition
    if last and last.kind == kind and abs(nowNum - last.now) <= 0.6 then
      if not last.triggered then
        trigger_blade_transition(self, kind)
      end
      return
    end
    self._pendingPickupKind = kind
    self._pendingPickupUntil = nowNum + 0.6
  elseif ev.type == "held_item_used" and (ev.casterId == nil or ids_match(ev.casterId, localUserId)) then
    self._suppressBladeFeedbackUntil = nowNum + 0.6
    self._pendingPickupKind = nil
  elseif (ev.type == "player_respawn" or ev.type == "blade_reforge")
    and ev.userId ~= nil and ids_match(ev.userId, localUserId) then
    self._suppressBladeFeedbackUntil = nowNum + 0.6
    self._pendingPickupKind = nil
  end
end

function HudSurvivalSection:apply_layout(layout, api)
  local hud, nodes, cache = layout.hud, self.nodes, self._layoutCache
  local diameter, center = hud.ringOuterDiameter, hud.ringCenter
  local half, inner = diameter * 0.5, hud.centerInnerDiameter
  self._ringHalf = half
  self._ringDiameter = diameter
  set_rect(cache, "ring", nodes.panel_hudRing, center.x, center.y, diameter, diameter, api)
  apply_join_fx_visuals(self)
  layout_ticks(self, hud, self._bladeCount, api)
  for _, key in ipairs(HP_LAYERS) do
    set_rect(cache, key, nodes[key], half, half, hud.hpRingDiameter, hud.hpRingDiameter, api)
  end
  local anchor, delta = hud.hpDeltaAnchor, hud.hpDeltaSize
  relayout_label(cache, "delta", nodes.label_hpDelta, anchor.x, anchor.y, delta.w, delta.h, fit_line(delta.w, delta.h, 4), api)
  local barSpec = hud.selfHealthBar or {}
  local barCenter, barSize = barSpec.center, barSpec.size
  local barInner = barSpec.innerSize
  local barBorder = barSpec.border or 0
  local countsCenter, countsSize = barSpec.countsCenter, barSpec.countsSize
  set_rect(cache, "selfHealthBar", nodes.panel_selfHealthBar, barCenter.x, barCenter.y, barSize.w, barSize.h, api)
  set_rect(cache, "selfHealthTrack", nodes.img_selfHealthTrack, barSize.w * 0.5, barSize.h * 0.5, barInner.w, barInner.h, api)
  set_rect(cache, "selfHealthGhost", nodes.bar_selfHealthGhost, 0, 0, barInner.w, barInner.h, api)
  set_rect(cache, "selfHealthFill", nodes.bar_selfHealthFill, 0, 0, barInner.w, barInner.h, api)
  local barFs = min(scale_font(STYLE.FONT_HUD_NUM, layout.scale), max(1, floor(barInner.h * 0.86)))
  relayout_label(cache, "selfHealthValue", nodes.label_selfHealthValue, barSize.w * 0.5, barSize.h * 0.5,
    max(1, barInner.w - 4 * layout.scale), barInner.h, max(1, barFs), api)
  set_rect(cache, "selfHealthCounts", nodes.panel_selfHealthCounts, countsCenter.x, countsCenter.y, countsSize.w, countsSize.h, api)
  local countsFsBase = scale_font(STYLE.FONT_BADGE, layout.scale)
  local bladesBoxW = max(1, countsSize.w * 0.56)
  local killsBoxW = max(1, countsSize.w - bladesBoxW)
  local bladesFs = min(countsFsBase, fit_label_font(nodes.label_selfHealthBlades.Text, bladesBoxW, countsSize.h))
  local killsFs = min(countsFsBase, fit_label_font(nodes.label_selfHealthKills.Text, killsBoxW, countsSize.h))
  relayout_label(cache, "selfHealthBlades", nodes.label_selfHealthBlades, bladesBoxW * 0.5, countsSize.h * 0.5,
    bladesBoxW, countsSize.h, max(1, bladesFs), api)
  self._bladeBaseFont = max(1, bladesFs)
  apply_blade_label_font(self)
  relayout_label(cache, "selfHealthKills", nodes.label_selfHealthKills, bladesBoxW + killsBoxW * 0.5, countsSize.h * 0.5,
    killsBoxW, countsSize.h, max(1, killsFs), api)
  local feedbackAnchor, feedbackSize = barSpec.feedbackAnchor, barSpec.feedbackSize
  if feedbackAnchor and feedbackSize then
    self._feedbackBaseX = feedbackAnchor.x
    self._feedbackBaseY = feedbackAnchor.y
    self._feedbackRise = barSpec.feedbackRise or 0
    self._feedbackW = feedbackSize.w
    self._feedbackH = feedbackSize.h
    self._feedbackFontSize = min(scale_font(STYLE.FONT_SUBTITLE, layout.scale), max(1, floor(feedbackSize.h * 0.86)))
    if (self._feedbackRemain or 0) > 0 then
      apply_blade_feedback_visuals(self)
    else
      relayout_label(cache, "bladeFeedback", nodes.label_bladeFeedback, self._feedbackBaseX, self._feedbackBaseY,
        self._feedbackW, self._feedbackH, self._feedbackFontSize, api)
    end
  end
  if barBorder > 0 then
    self._barBorder = barBorder
  end
  self._barInnerW = barInner.w
  self._barInnerH = barInner.h
  set_rect(cache, "center", nodes.panel_hudCenter, half, half, inner, inner, api)
  local mid = inner * 0.5
  local badgeW, badgeH = inner * 0.42, inner * 0.14
  set_rect(cache, "leader", nodes.badge_leaderTop, mid, inner * 0.935, badgeW, badgeH, api)
  set_rect(cache, "crown", nodes.img_leaderCrown, badgeH * 0.5, badgeH * 0.5, badgeH, badgeH, api)
  relayout_label(cache, "tag", nodes.label_leaderTag, (badgeW + badgeH) * 0.5, badgeH * 0.5,
    badgeW - badgeH, badgeH, fit_line(badgeW - badgeH, badgeH, 2), api)
  for _, spec in ipairs(CENTER_LABEL_SPECS) do
    local node = nodes[spec.nodeKey]
    local boxWidthPx, boxHeightPx = inner * spec.wRatio, inner * spec.hRatio
    relayout_label(cache, spec.key, node, mid, inner * spec.yRatio, boxWidthPx, boxHeightPx,
      fit_label_font(node.Text, boxWidthPx, boxHeightPx), api)
  end
  local reforgeRowW, reforgeRowH = inner * 0.67, inner * 0.20
  local reforge = min(hud.reforgeRingSize, reforgeRowH)
  local timerX, rowY = reforge * 0.5, reforgeRowH * 0.5
  local remainW = reforgeRowW - reforge
  set_rect(cache, "reforge", nodes.panel_reforge, mid, inner * 0.56, reforgeRowW, reforgeRowH, api)
  set_rect(cache, "timer", nodes.ring_reforge, timerX, rowY, reforge, reforge, api)
  set_rect(cache, "warning", nodes.fx_reforgeWarn, timerX, rowY, reforge, reforge, api)
  relayout_label(cache, "remain", nodes.label_reforge, reforge + remainW * 0.5, rowY, remainW, reforgeRowH,
    fit_line(remainW, reforgeRowH, 3), api)
  local caps = hud.capsules
  local width, height = caps.pillW, caps.pillH
  local labelW = select(4, compute_ctrl_pill_inner_metrics(width, height, layout.scale))
  local font = min(scale_font(STYLE.FONT_MICRO, layout.scale), fit_line(labelW, height, 6.1))
  for _, spec in ipairs(PILL_SLOTS) do
    local pill = nodes[spec.key]
    set_position(cache, spec.key, pill.root, caps[spec.side], caps.centerY + spec.row * caps.stepY, api, 0.01)
    apply_ctrl_pill_inner(cache, spec.key, pill, width, height, layout.scale, font, api)
  end
end

local function apply_self_health_breath(self, now)
  local node = self.nodes and self.nodes.bar_selfHealthFill
  if not node then
    return
  end
  local hpPct = self._hpPct or 100
  if hpPct >= 30 then
    set_opacity(self.cache, "selfHealthFillOpacity", node, 1.0)
    return
  end
  local phase = to_finite(now, 0) * 2 * math.pi / UiStyle.HUD_SELF_HEALTH_BREATH_PERIOD_SEC
  local depth = UiStyle.HUD_SELF_HEALTH_BREATH_DEPTH * 0.5
  set_opacity(self.cache, "selfHealthFillOpacity", node, 1.0 - depth * (1 - math.cos(phase)))
end

function HudSurvivalSection:step(now, dt)
  apply_self_health_breath(self, now)
  local stepDt = to_finite(dt, 0)
  local nowNum = tonumber(now)
  local hasNow = nowNum ~= nil and nowNum == nowNum and nowNum ~= math.huge and nowNum ~= -math.huge
  if stepDt <= 0 and hasNow and self._lastStepNow ~= nil then
    stepDt = max(0, nowNum - self._lastStepNow)
  end
  if hasNow then
    self._lastStepNow = nowNum
  end
  if (self._feedbackRemain or 0) > 0 then
    self._feedbackRemain = max(0, self._feedbackRemain - stepDt)
    if self._feedbackRemain <= 0 then
      set_visible(self.cache, "bladeFeedbackVisible", self.nodes.label_bladeFeedback, false)
      set_opacity(self.cache, "bladeFeedbackOpacity", self.nodes.label_bladeFeedback, 0.0)
    else
      apply_blade_feedback_visuals(self)
    end
  end
  if (self._joinFxRemain or 0) > 0 then
    self._joinFxRemain = max(0, self._joinFxRemain - stepDt)
    apply_join_fx_visuals(self)
  end
  if (self._bladePulseRemain or 0) > 0 then
    self._bladePulseRemain = max(0, self._bladePulseRemain - stepDt)
    apply_blade_label_font(self)
  end
end

function HudSurvivalSection:update(hudStats, maskOverride, hpPct, hpCurInt, hpMaxInt, layout, api, capsules, now)
  local nodes = self.nodes
  local cache = self.cache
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
    set_fitted_text(cache, self._layoutCache, "hpText", "hp_fs", nodes.label_hp, str_format("HP %d/%d", hpCurInt, hpMaxInt))
    set_fitted_text(cache, self._layoutCache, "selfHealthText", "selfHealthValue_fs", nodes.label_selfHealthValue,
      str_format("%d/%d", hpCurInt, hpMaxInt))
  end
  self._hpPct = hpPct
  set_percent(cache, "selfHealthFillPercent", nodes.bar_selfHealthFill, hpPct)
  local fillColor = STYLE.HUD_SELF_HEALTH_GREEN_COLOR
  if hpPct < 30 then
    fillColor = STYLE.HUD_SELF_HEALTH_RED_COLOR
  elseif hpPct <= 60 then
    fillColor = STYLE.HUD_SELF_HEALTH_YELLOW_COLOR
  end
  set_color(cache, "selfHealthFillColor", nodes.bar_selfHealthFill, fillColor, api)
  apply_self_health_breath(self, now)

  local invulnerableRemain = capsules.invulnerableRemain
  local invulBarVisible = capsules.shieldBarVisible
  set_visible(cache, "shieldBarVisible", nodes.bar_shieldOverlay, invulBarVisible)
  if invulBarVisible then
    local invulPct = max(0, min(100, (invulnerableRemain / MAX_INVULNERABLE_DURATION) * 100))
    set_percent(cache, "shieldBarPercent", nodes.bar_shieldOverlay, invulPct)
  end

  local bladeLevel = to_int(hudStats.bladeLevel, Config.BASE_LEVEL or 0)
  local bladeMaxDur = to_int(hudStats.bladeMaxDur, BASE_BLADE_DUR)
  local killCount = to_int(hudStats.killCount, 0)
  if cache._sumLv ~= bladeLevel then
    cache._sumLv = bladeLevel
    set_fitted_text(cache, self._layoutCache, "topSummaryText", "level_fs", nodes.label_topSummary, str_format("Lv.%d", bladeLevel))
  end
  if cache._sumDur ~= bladeMaxDur or cache._sumKill ~= killCount then
    cache._sumDur = bladeMaxDur
    cache._sumKill = killCount
    set_fitted_text(cache, self._layoutCache, "metaText", "meta_fs", nodes.label_hudMeta, str_format("击杀 %d · %d攻/耐", killCount, bladeMaxDur))
  end
  set_visible(cache, "leaderBadgeVisible", nodes.badge_leaderTop, hudStats.isLeader == true)

  local maxBlades = min(Config.MAX_BLADE_COUNT or MAX_BLADE_SLOTS, MAX_BLADE_SLOTS)
  local bladeCount = max(0, min(maxBlades, to_int(hudStats.bladeCount, 0)))
  local mask = maskOverride
  if mask == nil then
    mask = hudStats.mask
  end
  local blades = type(hudStats.blades) == "table" and hudStats.blades or nil
  if mask == nil and blades == nil and hudStats.aliveBladeCount ~= nil then
    local fallbackCount = max(0, min(bladeCount, to_int(hudStats.aliveBladeCount, 0)))
    mask = (fallbackCount > 0) and Geometry.full_mask(fallbackCount) or 0
  end

  local maxDurVal = max(1, to_finite(hudStats.bladeMaxDur, BASE_BLADE_DUR))
  if self._bladeCount ~= bladeCount then
    layout_ticks(self, layout.hud, bladeCount, api)
  end
  local slotW, slotH = self._slotW, self._slotH
  local bladeSlots = nodes.bladeSlots
  local bladeSlotFills = nodes.bladeSlotFills
  local slotRatios = self._slotRatios
  local aliveBladeCount = 0
  for i = 1, MAX_BLADE_SLOTS do
    local slotNode = bladeSlots[i]
    local fillNode = bladeSlotFills[i]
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
        ratio = (mask == nil or Geometry.is_slot_alive(mask, i - 1)) and 1 or 0
      end

      slotRatios[i] = ratio
      local isBladeIntact = ratio > 0
      if isBladeIntact then
        aliveBladeCount = aliveBladeCount + 1
      end
      set_visible(cache, SLOT_VIS_KEYS[i], slotNode, true)
      set_color(cache, SLOT_COLOR_KEYS[i], slotNode, isBladeIntact and STYLE.BLADE_DUR_EMPTY_COLOR or STYLE.BLADE_DUR_BROKEN_COLOR, api)
      set_opacity(cache, SLOT_OP_KEYS[i], slotNode, isBladeIntact and 1.0 or 0.55)
      set_visible(cache, SLOT_FILL_VIS_KEYS[i], fillNode, isBladeIntact)
      if isBladeIntact then
        set_color(cache, SLOT_FILL_COLOR_KEYS[i], fillNode, ratio <= LOW_RATIO and STYLE.BLADE_DUR_LOW_COLOR or STYLE.BLADE_DUR_FILL_COLOR, api)
      end
      apply_fill_height(self._fillSizeCache[i], fillNode, ratio, slotW, slotH, api)
    else
      slotRatios[i] = 0
      set_visible(cache, SLOT_VIS_KEYS[i], slotNode, false)
      set_visible(cache, SLOT_FILL_VIS_KEYS[i], fillNode, false)
    end
  end

  local isDead = capsules.isDead
  local prevAlive = cache._selfBladesAlive
  local prevTotal = cache._selfBladesTotal
  if prevAlive ~= aliveBladeCount or prevTotal ~= bladeCount then
    cache._selfBladesAlive = aliveBladeCount
    cache._selfBladesTotal = bladeCount
    set_fitted_text(cache, self._layoutCache, "selfHealthBladesText", "selfHealthBlades_fs",
      nodes.label_selfHealthBlades, str_format("刀数 %d/%d", aliveBladeCount, bladeCount))
    local transitionKind = nil
    if prevTotal ~= nil and not isDead and self._prevDead ~= true then
      if bladeCount > prevTotal then
        transitionKind = "new_blade"
      elseif bladeCount == prevTotal and aliveBladeCount > prevAlive then
        transitionKind = "repair"
      end
    end
    local nowNum = to_finite(now, 0)
    if self._pendingPickupKind ~= nil and nowNum > (self._pendingPickupUntil or 0) then
      self._pendingPickupKind = nil
    end
    if transitionKind ~= nil then
      local pendingValid = self._pendingPickupKind ~= nil and nowNum <= (self._pendingPickupUntil or 0)
      local suppressed = nowNum <= (self._suppressBladeFeedbackUntil or 0)
      local naturalReforge = transitionKind == "repair" and cache.reforgeVisible == true and prevAlive == 0
      local shouldTrigger = pendingValid or (not suppressed and not naturalReforge)
      if pendingValid then
        self._pendingPickupKind = nil
      end
      self._lastBladeTransition = { kind = transitionKind, now = nowNum, triggered = shouldTrigger }
      if shouldTrigger then
        trigger_blade_transition(self, transitionKind)
      end
    else
      self._lastBladeTransition = nil
    end
  end
  self._prevDead = isDead
  apply_blade_label_font(self)
  apply_join_fx_visuals(self)
  local nowNum = tonumber(now)
  if nowNum ~= nil and nowNum == nowNum and nowNum ~= math.huge and nowNum ~= -math.huge then
    self._lastStepNow = nowNum
  end
  if cache._selfKills ~= killCount then
    cache._selfKills = killCount
    set_fitted_text(cache, self._layoutCache, "selfHealthKillsText", "selfHealthKills_fs",
      nodes.label_selfHealthKills, str_format("击杀 %d", killCount))
  end
  local reforgeRemain = max(0, to_finite(hudStats.reforgeRemain, 0))
  local showReforge = (not isDead) and (aliveBladeCount == 0) and (reforgeRemain > 0)
  local prevReforgeVisible = cache.reforgeVisible == true
  set_visible(cache, "reforgeVisible", nodes.panel_reforge, showReforge)
  set_visible(cache, "reforgeRingVisible", nodes.ring_reforge, showReforge)
  set_visible(cache, "reforgeLabelVisible", nodes.label_reforge, showReforge)
  if nodes.fx_reforgeWarn and showReforge ~= prevReforgeVisible then
    set_visible(cache, "reforgeWarnVisible", nodes.fx_reforgeWarn, showReforge)
    if showReforge and nodes.fx_reforgeWarn.PlayAnimation then
      pcall(nodes.fx_reforgeWarn.PlayAnimation, nodes.fx_reforgeWarn)
    elseif (not showReforge) and nodes.fx_reforgeWarn.StopAnimation then
      pcall(nodes.fx_reforgeWarn.StopAnimation, nodes.fx_reforgeWarn)
    end
  end

  if showReforge then
    local phase = to_finite(now, 0) * 2 * math.pi / UiStyle.HUD_REFORGE_PULSE_PERIOD_SEC
    set_opacity(cache, "reforgePulse", nodes.ring_reforge, 1 - UiStyle.HUD_REFORGE_DEPTH * (1 - math.cos(phase)))
    local ringPct = max(0, min(100, (reforgeRemain / REFORGE_DURATION_SEC) * 100))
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
      set_fitted_text(cache, self._layoutCache, "bladeAliveText", "alive_fs", nodes.label_bladeAlive, str_format("刀数 %d/%d", aliveBladeCount, bladeCount))
    end
  end

  local stunRemain = capsules.stunRemain
  local slowRemain = capsules.slowRemain
  local speedBoostRemain = capsules.speedBoostRemain
  update_pill(nodes.ctrlShield, capsules.primarySlot == "shield", capsules.primaryRemain)
  update_pill(nodes.ctrlProtected, capsules.primarySlot == "protected", capsules.primaryRemain)
  update_pill(nodes.ctrlStun, capsules.stunVisible, stunRemain)
  update_pill(nodes.ctrlSlow, capsules.slowVisible, slowRemain)
  update_pill(nodes.ctrlSpeedBoost, capsules.speedBoostVisible, speedBoostRemain)

  return bladeLevel, bladeCount, hpMaxInt, isDead, stunRemain
end

function HudSurvivalSection:destroy()
  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self._fillSizeCache = nil
  self._slotRatios = nil
  self._juiceNodes = nil
end

return HudSurvivalSection
