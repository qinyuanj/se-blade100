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
  return world:CreateUnit("EUIProgressTimer", {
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
  local ring = world:CreateUnit("EUILayout", {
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
  nodes.bladeSlots, nodes.bladeSlotFills = {}, {}
  self._fillSizeCache = {}
  self._slotRatios = {}
  local slotW, slotH = opts.layout.hud.bladeTickMaxW, opts.layout.hud.bladeTickLength
  local initBladeCount = Config.BASE_BLADE_COUNT or 2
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
  nodes.panel_reforge = world:CreateUnit("EUILayout", {
    Parent = center, Name = "panel_reforge", Visible = false, TouchEnabled = false, SwallowTouchEnabled = false,
    Anchor = UiStyle.ToVector2(api, 0.5, 0.5), LocalZOrder = 4,
  })
  nodes.ring_reforge = create_ring(world, api, nodes.panel_reforge, "ring_reforge", STYLE.SHIELD_GOLD_COLOR, 1, 0)
  nodes.ring_reforge.Visible = false
  nodes.label_reforge = create_text(world, api, nodes.panel_reforge, "label_reforge", INIT_REFORGE_TEXT, STYLE.BLADE_DUR_LOW_COLOR)
  nodes.label_reforge.Visible = false
  nodes.fx_reforgeWarn = world:CreateUnit("EUIEffect", {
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

function HudSurvivalSection:apply_layout(layout, api)
  local hud, nodes, cache = layout.hud, self.nodes, self._layoutCache
  local diameter, center = hud.ringOuterDiameter, hud.ringCenter
  local half, inner = diameter * 0.5, hud.centerInnerDiameter
  set_rect(cache, "ring", nodes.panel_hudRing, center.x, center.y, diameter, diameter, api)
  layout_ticks(self, hud, self._bladeCount, api)
  for _, key in ipairs(HP_LAYERS) do
    set_rect(cache, key, nodes[key], half, half, hud.hpRingDiameter, hud.hpRingDiameter, api)
  end
  local anchor, delta = hud.hpDeltaAnchor, hud.hpDeltaSize
  relayout_label(cache, "delta", nodes.label_hpDelta, anchor.x, anchor.y, delta.w, delta.h, fit_line(delta.w, delta.h, 4), api)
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
  end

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
