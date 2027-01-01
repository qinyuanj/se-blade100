local Kernel        = require("common.kernel.api")
local Config        = Kernel.Config
local Stats         = Kernel.Stats
local UiKit         = require("client.ui_kit.api")
local UiStyle       = UiKit.UiStyle
local EuiPrimitives = UiKit.EuiPrimitives
local PriceDisplay  = UiKit.PriceDisplay

local STYLE = UiStyle.STYLE
local MAX_BLADE_SLOTS = math.max(Config.MAX_BLADE_COUNT or 21, 21)
local MAX_BLADE_COUNT = Config.MAX_BLADE_COUNT or MAX_BLADE_SLOTS
local BASE_WALK_SPEED = Config.BASE_WALK_SPEED or 6.0
local MAX_PERM_STEPS = Config.MAX_PERM_STEPS or 20
local EMPTY_CAPS = {}
local EMPTY_STATS = {}
local STAT_KEYS = { "lv", "cnt", "spd", "len", "move", "hp" }

local floor = math.floor
local max = math.max
local min = math.min
local str_format = string.format

local scale_font = EuiPrimitives.scaled_font
local fit_font_box = EuiPrimitives.fit_font
local bind_conn = EuiPrimitives.bind_conn
local append_conns = EuiPrimitives.append_conns
local disconnect_all = EuiPrimitives.disconnect_all
local to_round_int = EuiPrimitives.to_round_int
local to_finite = EuiPrimitives.to_finite
local color_key = EuiPrimitives.color_key
local estimate_text_width = EuiPrimitives.estimate_text_width
local MAX_ATK_DISPLAY = to_round_int(Stats.blade_max_dur(Config.MAX_LEVEL))

local set_visible = EuiPrimitives.set_visible
local set_text = EuiPrimitives.set_text
local set_image = EuiPrimitives.set_image
local set_color = EuiPrimitives.set_color
local set_rect = EuiPrimitives.set_rect
local relayout_label = EuiPrimitives.relayout_label
local relayout_color_btn = EuiPrimitives.relayout_color_btn

local STAT_TEXT_KEYS = {}
local STAT_CAP_KEYS = {}
local STAT_OUTER_KEYS = {}
local STAT_PLUS_TEXT_KEYS = {}
local STAT_PLUS_CAPPED_KEYS = {}
for _, meta in ipairs(UiStyle.STAT_META) do
  local k = meta.key
  STAT_TEXT_KEYS[k] = "statText_" .. k
  STAT_CAP_KEYS[k] = "statCap_" .. k
  STAT_OUTER_KEYS[k] = "statOuter_" .. k
  STAT_PLUS_TEXT_KEYS[k] = "statPlusText_" .. k
  STAT_PLUS_CAPPED_KEYS[k] = "statPermCapped_" .. k
end

local function clamp(value, lo, hi)
  if value < lo then
    return lo
  end
  if value > hi then
    return hi
  end
  return value
end

local function find_meta(key)
  for _, meta in ipairs(UiStyle.STAT_META) do
    if meta.key == key then
      return meta
    end
  end
  return nil
end

local function format_stat_value(key, stats)
  if key == "lv" then
    return str_format("Lv.%d %d/%d", stats.bladeLevel, to_round_int(stats.bladeMaxDur), MAX_ATK_DISPLAY)
  elseif key == "cnt" then
    return str_format("%d/%d", stats.bladeCount, MAX_BLADE_COUNT)
  elseif key == "spd" then
    return str_format("%d°/s", to_round_int(stats.bladeSpeedDeg))
  elseif key == "len" then
    return str_format("%.1fm", stats.bladeLength)
  elseif key == "move" then
    local movePct = floor((stats.walkSpeed / BASE_WALK_SPEED) * 100 + 0.5)
    return str_format("%d%%", movePct)
  elseif key == "hp" then
    return str_format("%d", to_round_int(stats.maxHealth))
  end
  return ""
end

local function compute_detail_snapshot(hudStats, key)
  local meta = find_meta(key)
  if not meta then
    return nil
  end
  local src = type(hudStats) == "table" and hudStats or EMPTY_STATS
  local perm = type(src.permStats) == "table" and src.permStats or {}
  local run = type(src.runStats) == "table" and src.runStats or {}
  local before = Stats.compute(perm, run, false, false, false)
  local currentSteps = clamp(tonumber(perm[meta.permKey]) or 0, 0, MAX_PERM_STEPS)
  local capped
  if type(src.permCaps) == "table" and src.permCaps[meta.permKey] ~= nil then
    capped = src.permCaps[meta.permKey] == true
  else
    capped = currentSteps >= MAX_PERM_STEPS
  end
  local after = before
  if not capped then
    local nextPerm = Stats.copy_stats(perm, MAX_PERM_STEPS)
    nextPerm[meta.permKey] = min(MAX_PERM_STEPS, currentSteps + 1)
    after = Stats.compute(nextPerm, run, false, false, false)
  end
  return meta, before, after, currentSteps, capped
end

local HudStatsSection = {}
HudStatsSection.__index = HudStatsSection

function HudStatsSection.new()
  local self = setmetatable({}, HudStatsSection)
  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self.conns = {}
  self._expanded = false
  self._suppressed = false
  self._detailKey = nil
  self._detailCapped = false
  self._lastHudStats = nil
  self._lastApi = nil
  self._layout = nil
  self._dKey = nil
  self._dCapFlag = nil
  self._dPermSnap = {}
  self._dRunSnap = {}
  self._detailQuoteAt = nil
  return self
end

local function detail_input_scalars(hudStats, key)
  local src = type(hudStats) == "table" and hudStats or EMPTY_STATS
  local perm = type(src.permStats) == "table" and src.permStats or EMPTY_STATS
  local run = type(src.runStats) == "table" and src.runStats or EMPTY_STATS
  local meta = find_meta(key)
  local caps = type(src.permCaps) == "table" and src.permCaps or nil
  local permKey = meta and meta.permKey or key
  local capFlag = caps and (caps[permKey] == true and 1 or 0) or -1
  return perm, run, capFlag
end

local function detail_inputs_unchanged(self, hudStats, key)
  if self._dKey ~= key then
    return false
  end
  local perm, run, capFlag = detail_input_scalars(hudStats, key)
  if self._dCapFlag ~= capFlag then
    return false
  end
  local pSnap, rSnap = self._dPermSnap, self._dRunSnap
  for i = 1, #STAT_KEYS do
    local k = STAT_KEYS[i]
    if (perm[k] or 0) ~= pSnap[k] or (run[k] or 0) ~= rSnap[k] then
      return false
    end
  end
  return true
end

local function store_detail_inputs(self, hudStats, key)
  local perm, run, capFlag = detail_input_scalars(hudStats, key)
  self._dKey = key
  self._dCapFlag = capFlag
  local pSnap, rSnap = self._dPermSnap, self._dRunSnap
  for i = 1, #STAT_KEYS do
    local k = STAT_KEYS[i]
    pSnap[k] = perm[k] or 0
    rSnap[k] = run[k] or 0
  end
end

function HudStatsSection:init(opts)
  local world = opts.world
  local parent = opts.parent
  local api = opts.api
  local layout = opts.layout
  local scale = layout.scale
  local hud = layout.hud
  local onToggle = opts.onToggle
  local onBuyShopItem = opts.onBuyShopItem
  local getGoodsQuote = opts.getGoodsQuote

  local enums = api.Enums
  local hAlignLeft = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Left

  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self.conns = {}
  self._expanded = false
  self._suppressed = false
  self._detailKey = nil
  self._detailCapped = false
  self._lastHudStats = nil
  self._lastApi = api
  self._layout = layout
  self._onBuyShopItem = onBuyShopItem
  self._getGoodsQuote = getGoodsQuote

  local toggleW = hud.statsToggleSize.w
  local toggleH = hud.statsToggleSize.h
  local statsToggleHandle = UiStyle.CreateColorBtn(world, {
    parent       = parent,
    name         = "btn_statsToggle",
    x            = hud.statsToggleCenter.x,
    y            = hud.statsToggleCenter.y,
    w            = toggleW,
    h            = toggleH,
    color        = STYLE.ICE_DEEP_BG_COLOR,
    pressColor   = STYLE.ICE_DEEP_MID_COLOR,
    text         = "属性面板 ▼",
    textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
    outlineEnabled = true,
    outlineColor   = STYLE.ICE_OUTLINE_COLOR,
    outlineWidth   = 2,
    pressScale     = 0.94,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    stretchArea  = STYLE.SA_PANEL,
    touchEnabled = true,
    swallowTouch = true,
    zOrder       = 12,
    onClick      = function()
      if onToggle then
        onToggle()
      else
        self:toggle_expanded()
      end
    end,
  }, api)
  append_conns(self.conns, statsToggleHandle.conns)
  self.nodes.btn_statsToggle = statsToggleHandle.root
  self.nodes.label_statsToggle = statsToggleHandle.label
  self.cache.statsToggleVisible = true

  local gridW = hud.statsPanelSize.w
  local gridH = hud.statsPanelSize.h
  local gridPad = hud.statsGridPad or (8 * scale)
  local gridGapX = hud.statsGridGapX or (8 * scale)
  local gridGapY = hud.statsGridGapY or (8 * scale)
  local statW = hud.statsItemSize.w
  local statH = hud.statsItemSize.h

  local panelStatsGrid = UiStyle.CreateImage(world, {
    parent       = parent,
    name         = "panel_statsGrid",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.ICE_DEEP_BG_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = hud.statsPanelCenter.x,
    y            = hud.statsPanelCenter.y,
    w            = gridW,
    h            = gridH,
    visible      = false,
    touchEnabled = false,
    zOrder       = 11,
  }, api)
  self.nodes.panel_statsGrid = panelStatsGrid
  self.cache.statsExpanded = false
  self.cache.statsToggleText = "属性面板 ▼"

  self.nodes.statPanels = {}
  self.nodes.statInners = {}
  self.nodes.statRows = {}
  self.nodes.statPlus = {}
  self.nodes.statPlusHandles = {}
  self.nodes.statPlusLabels = {}
  self.nodes.statIcons = {}
  self.nodes.statNameLabels = {}
  self.nodes.statLabels = {}
  self.nodes.statCapBadges = {}
  self.nodes.statCapLabels = {}

  for idx, meta in ipairs(UiStyle.STAT_META) do
    local colIdx = (idx - 1) % 2
    local rowIdx = floor((idx - 1) / 2)
    local sx = gridPad + colIdx * (statW + gridGapX) + statW * 0.5
    local sy = gridH - gridPad - rowIdx * (statH + gridGapY) - statH * 0.5
    local pName = "panel_stat_" .. meta.key
    local outer = UiStyle.CreateImage(world, {
      parent       = panelStatsGrid,
      name         = pName,
      image        = STYLE.ASSET_SOLID,
      color        = STYLE.ICE_CYAN_BORDER_COLOR,
      stretchArea  = STYLE.SA_PANEL,
      x            = sx,
      y            = sy,
      w            = statW,
      h            = statH,
      touchEnabled = false,
      swallowTouch = false,
      zOrder       = 1,
    }, api)
    local innerW = statW - 4 * scale
    local innerH = statH - 4 * scale
    local inner = UiStyle.CreateImage(world, {
      parent       = outer,
      name         = pName .. "_inner",
      image        = STYLE.ASSET_SOLID,
      color        = STYLE.ICE_CARD_BG_COLOR,
      stretchArea  = STYLE.SA_PANEL,
      x            = statW * 0.5,
      y            = statH * 0.5,
      w            = innerW,
      h            = innerH,
      touchEnabled = false,
      zOrder       = 0,
    }, api)

    local rowHotspot = UiStyle.CreateImage(world, {
      parent       = inner,
      name         = "btn_statRow_" .. meta.key,
      image        = STYLE.ASSET_SOLID,
      color        = STYLE.ICE_CARD_BG_COLOR,
      stretchArea  = STYLE.SA_PANEL,
      x            = innerW * 0.35,
      y            = innerH * 0.5,
      w            = innerW * 0.7,
      h            = innerH,
      touchEnabled = true,
      swallowTouch = true,
      zOrder       = 1,
    }, api)

    local iconSz = floor(26 * scale)
    local statIcon = UiStyle.CreateImage(world, {
      parent       = inner,
      name         = "img_statIcon_" .. meta.key,
      image        = meta.icon,
      x            = iconSz * 0.5 + 8 * scale,
      y            = innerH - iconSz * 0.5 - 6 * scale,
      w            = iconSz,
      h            = iconSz,
      touchEnabled = false,
      zOrder       = 2,
    }, api)
    local statNameLabel = UiStyle.CreateLabel(world, {
      parent       = inner,
      name         = "label_statName_" .. meta.key,
      text         = meta.shortLabel,
      x            = iconSz + 52 * scale,
      y            = innerH - iconSz * 0.5 - 6 * scale,
      w            = innerW - iconSz - 16 * scale,
      h            = 26 * scale,
      fontSize     = scale_font(STYLE.FONT_MICRO, scale),
      textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
      outlineEnabled = true,
      outlineColor = STYLE.ICE_OUTLINE_COLOR,
      outlineWidth = 2,
      hAlign       = hAlignLeft,
      touchEnabled = false,
      zOrder       = 2,
    }, api)
    local valLabel = UiStyle.CreateLabel(world, {
      parent       = inner,
      name         = "label_stat_" .. meta.key,
      text         = meta.shortLabel,
      x            = innerW * 0.5,
      y            = 20 * scale,
      w            = innerW - 14 * scale,
      h            = 30 * scale,
      fontSize     = scale_font(STYLE.FONT_BADGE, scale),
      textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
      outlineEnabled = true,
      outlineColor = STYLE.ICE_OUTLINE_COLOR,
      outlineWidth = 2,
      hAlign       = hAlignLeft,
      touchEnabled = false,
      zOrder       = 2,
    }, api)

    local plusHandle = UiStyle.CreateColorBtn(world, {
      parent       = inner,
      name         = "btn_statPlus_" .. meta.key,
      labelName    = "label_statPlus_" .. meta.key,
      x            = innerW - 16 * scale,
      y            = innerH - 16 * scale,
      w            = 28 * scale,
      h            = 28 * scale,
      color        = STYLE.ICE_ORANGE_COLOR,
      pressColor   = STYLE.ICE_ORANGE_PRESS_COLOR,
      disabledColor = STYLE.ICE_GOLD_COLOR,
      text         = "+",
      textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
      outlineEnabled = true,
      outlineColor   = STYLE.ICE_OUTLINE_COLOR,
      outlineWidth   = 2,
      pressScale     = 0.92,
      fontSize     = scale_font(STYLE.FONT_MICRO, scale),
      stretchArea  = STYLE.SA_PANEL,
      touchEnabled = true,
      swallowTouch = true,
      zOrder       = 3,
      onClick      = function()
        self:open_detail(meta.key)
      end,
    }, api)
    append_conns(self.conns, plusHandle.conns)

    local capW = 54 * scale
    local capH = 24 * scale
    local capBadge = UiStyle.CreateImage(world, {
      parent       = inner,
      name         = "badge_statCap_" .. meta.key,
      image        = STYLE.ASSET_SOLID,
      color        = STYLE.CAP_BADGE_COLOR,
      stretchArea  = STYLE.SA_PANEL,
      x            = innerW - capW * 0.5 - 4 * scale,
      y            = innerH - capH * 0.5 - 4 * scale,
      w            = capW,
      h            = capH,
      visible      = false,
      touchEnabled = false,
      zOrder       = 4,
    }, api)
    local statCapLabel = UiStyle.CreateLabel(world, {
      parent       = capBadge,
      name         = "label_statCap_" .. meta.key,
      text         = "MAX",
      x            = capW * 0.5,
      y            = capH * 0.5,
      w            = capW,
      h            = capH,
      fontSize     = scale_font(STYLE.FONT_MICRO, scale),
      textColor    = STYLE.PARCHMENT_BG_COLOR,
      touchEnabled = false,
    }, api)

    self.nodes[pName] = outer
    self.nodes[pName .. "_inner"] = inner
    self.nodes.statPanels[meta.key] = outer
    self.nodes.statInners[meta.key] = inner
    self.nodes.statRows[meta.key] = rowHotspot
    self.nodes.statPlus[meta.key] = plusHandle.root
    self.nodes.statPlusHandles[meta.key] = plusHandle
    self.nodes.statPlusLabels[meta.key] = plusHandle.label
    self.nodes.statIcons[meta.key] = statIcon
    self.nodes.statNameLabels[meta.key] = statNameLabel
    self.nodes.statLabels[meta.key] = valLabel
    self.nodes.statCapBadges[meta.key] = capBadge
    self.nodes.statCapLabels[meta.key] = statCapLabel
    self.cache[STAT_TEXT_KEYS[meta.key]] = meta.shortLabel
    self.cache[STAT_CAP_KEYS[meta.key]] = false
    self.cache[STAT_OUTER_KEYS[meta.key]] = color_key(STYLE.ICE_CYAN_BORDER_COLOR)
    self.cache[STAT_PLUS_TEXT_KEYS[meta.key]] = "+"
    self.cache[STAT_PLUS_CAPPED_KEYS[meta.key]] = false

    local normalInnerColor = UiStyle.ToColor(api, STYLE.ICE_CARD_BG_COLOR)
    local pressInnerColor = UiStyle.ToColor(api, STYLE.ICE_CARD_PRESS_COLOR)
    bind_conn(self.conns, rowHotspot.OnTouchBegan, function()
      inner.Color = pressInnerColor
      rowHotspot.Color = pressInnerColor
    end)
    bind_conn(self.conns, rowHotspot.OnTouchEnded, function()
      inner.Color = normalInnerColor
      rowHotspot.Color = normalInnerColor
    end)
  end

  local panelDetail = UiStyle.CreateImage(world, {
    parent       = parent,
    name         = "panel_statDetail",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.ICE_CYAN_BORDER_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = hud.statsPanelCenter.x,
    y            = hud.statsPanelCenter.y,
    w            = gridW,
    h            = gridH,
    visible      = false,
    touchEnabled = true,
    swallowTouch = true,
    zOrder       = 14,
  }, api)
  local detailBg = UiStyle.CreateImage(world, {
    parent       = panelDetail,
    name         = "panel_statDetailBg",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.ICE_DEEP_BG_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = gridW * 0.5,
    y            = gridH * 0.5,
    w            = gridW,
    h            = gridH,
    touchEnabled = false,
  }, api)

  local detailFont = scale_font(STYLE.FONT_MICRO, scale)
  local detailIcon = UiStyle.CreateImage(world, {
    parent       = detailBg,
    name         = "img_statDetailIcon",
    image        = UiStyle.STAT_META[1].icon,
    x            = 32 * scale,
    y            = gridH - 32 * scale,
    w            = 24 * scale,
    h            = 24 * scale,
    touchEnabled = false,
    zOrder       = 2,
  }, api)
  local detailName = UiStyle.CreateLabel(world, {
    parent       = detailBg,
    name         = "label_statDetailName",
    text         = UiStyle.STAT_META[1].label,
    x            = gridW * 0.5,
    y            = gridH - 32 * scale,
    w            = gridW - 48 * scale,
    h            = 28 * scale,
    fontSize     = detailFont,
    textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
    hAlign       = hAlignLeft,
    outlineEnabled = true,
    outlineColor   = STYLE.ICE_OUTLINE_COLOR,
    outlineWidth   = 2,
    touchEnabled = false,
    zOrder       = 2,
  }, api)
  local detailCap = UiStyle.CreateLabel(world, {
    parent       = detailBg,
    name         = "label_statDetailCap",
    text         = "已购 0/20",
    x            = gridW * 0.5,
    y            = gridH * 0.58,
    w            = gridW - 32 * scale,
    h            = 24 * scale,
    fontSize     = detailFont,
    textColor    = STYLE.ICE_GOLD_COLOR,
    hAlign       = hAlignLeft,
    touchEnabled = false,
    zOrder       = 2,
  }, api)
  local detailBefore = UiStyle.CreateLabel(world, {
    parent       = detailBg,
    name         = "label_statDetailBefore",
    text         = "当前",
    x            = gridW * 0.5,
    y            = gridH * 0.44,
    w            = gridW - 32 * scale,
    h            = 28 * scale,
    fontSize     = detailFont,
    textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
    hAlign       = hAlignLeft,
    touchEnabled = false,
    zOrder       = 2,
  }, api)
  local detailAfter = UiStyle.CreateLabel(world, {
    parent       = detailBg,
    name         = "label_statDetailAfter",
    text         = "购买后",
    x            = gridW * 0.5,
    y            = gridH * 0.30,
    w            = gridW - 32 * scale,
    h            = 28 * scale,
    fontSize     = detailFont,
    textColor    = STYLE.ICE_LIFE_GREEN_COLOR,
    hAlign       = hAlignLeft,
    touchEnabled = false,
    zOrder       = 2,
  }, api)

  local confirmHandle = UiStyle.CreateColorBtn(world, {
    parent       = detailBg,
    name         = "btn_statDetailConfirm",
    labelName    = "label_statDetailConfirm",
    x            = gridW * 0.35,
    y            = gridH * 0.15,
    w            = gridW * 0.55,
    h            = 40 * scale,
    color        = STYLE.ICE_ORANGE_COLOR,
    pressColor   = STYLE.ICE_ORANGE_PRESS_COLOR,
    disabledColor = STYLE.BTN_DISABLED_BG_COLOR,
    text         = "购买",
    textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
    outlineEnabled = true,
    outlineColor   = STYLE.ICE_OUTLINE_COLOR,
    outlineWidth   = 2,
    pressScale     = 0.95,
    fontSize     = detailFont,
    stretchArea  = STYLE.SA_PANEL,
    touchEnabled = true,
    swallowTouch = true,
    zOrder       = 3,
    onClick      = function()
      self:confirm_detail_purchase()
    end,
  }, api)
  append_conns(self.conns, confirmHandle.conns)
  local detailPriceHandle = PriceDisplay.create(world, {
    parent = confirmHandle.root,
    namePrefix = "price_statDetail",
    iconName = "img_statDetailPriceIcon",
    amountLabelName = "label_statDetailPriceAmount",
    fontSize = detailFont,
    textColor = STYLE.ICE_SNOW_TEXT_COLOR,
    zOrder = 4,
  }, api)

  local cancelHandle = UiStyle.CreateColorBtn(world, {
    parent       = detailBg,
    name         = "btn_statDetailCancel",
    labelName    = "label_statDetailCancel",
    x            = gridW * 0.78,
    y            = gridH * 0.15,
    w            = gridW * 0.30,
    h            = 40 * scale,
    color        = STYLE.RESPAWN_CANCEL_BG_COLOR,
    pressColor   = STYLE.RESPAWN_CANCEL_PRESS_COLOR,
    text         = "取消",
    textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
    outlineEnabled = true,
    outlineColor   = STYLE.ICE_OUTLINE_COLOR,
    outlineWidth   = 2,
    pressScale     = 0.95,
    fontSize     = detailFont,
    stretchArea  = STYLE.SA_PANEL,
    touchEnabled = true,
    swallowTouch = true,
    zOrder       = 3,
    onClick      = function()
      self:cancel_detail()
    end,
  }, api)
  append_conns(self.conns, cancelHandle.conns)

  self.nodes.panel_statDetail = panelDetail
  self.nodes.panel_statDetailBg = detailBg
  self.nodes.img_statDetailIcon = detailIcon
  self.nodes.label_statDetailName = detailName
  self.nodes.label_statDetailCap = detailCap
  self.nodes.label_statDetailBefore = detailBefore
  self.nodes.label_statDetailAfter = detailAfter
  self.nodes.btn_statDetailConfirm = confirmHandle.root
  self.nodes.label_statDetailConfirm = confirmHandle.label
  self.nodes.btn_statDetailCancel = cancelHandle.root
  self.nodes.label_statDetailCancel = cancelHandle.label
  self.nodes.img_statDetailPriceIcon = detailPriceHandle.icon
  self.nodes.label_statDetailPriceAmount = detailPriceHandle.amountLabel
  self._detailConfirmHandle = confirmHandle
  self._detailCancelHandle = cancelHandle
  self._detailPriceHandle = detailPriceHandle
  self.cache.statDetailVisible = false

  return self.nodes
end

function HudStatsSection:_resolve_quote(goodsId)
  local getQuote = self._getGoodsQuote
  if type(getQuote) ~= "function" or goodsId == nil then
    return nil
  end
  local ok, quote = pcall(getQuote, goodsId)
  if not ok or type(quote) ~= "table" then
    return nil
  end
  return PriceDisplay.normalize_quote(quote)
end

function HudStatsSection:step(now)
  local nowSec = tonumber(now)
  if self._detailKey == nil or nowSec == nil then
    return false
  end
  if self._detailQuoteAt ~= nil and (nowSec - self._detailQuoteAt) < 1.0 then
    return false
  end
  self._detailQuoteAt = nowSec
  local meta = find_meta(self._detailKey)
  local priceHandle = self._detailPriceHandle
  if not (meta and priceHandle) then
    return false
  end
  local prevQuote = priceHandle.quote
  local quote = (not self._detailCapped) and self:_resolve_quote(meta.goodsId) or nil
  priceHandle:update(quote, STYLE.ICE_SNOW_TEXT_COLOR)
  local nextQuote = priceHandle.quote
  local changed = (prevQuote == nil) ~= (nextQuote == nil)
    or (prevQuote ~= nil and nextQuote ~= nil
      and (prevQuote.currency ~= nextQuote.currency or prevQuote.amount ~= nextQuote.amount))
  if changed and self._layout then
    self:_apply_detail_layout(self._layout, self._lastApi)
  end
  return changed
end

function HudStatsSection._detail_metrics(layout)
  local hud = layout.hud
  local scale = layout.scale
  local w = hud.statsPanelSize.w
  local h = hud.statsPanelSize.h
  local border = min(4 * scale, max(1, min(w, h) * 0.04))
  local innerW = max(1, w - border)
  local innerH = max(1, h - border)
  local padX = min(10 * scale, innerW * 0.05)
  local padY = min(8 * scale, innerH * 0.05)
  local gap = max(2, min(6 * scale, innerH * 0.02))
  local headerH = clamp(innerH * 0.14, 18, 36)
  local capH = clamp(innerH * 0.10, 14, 24)
  local changeH = clamp(innerH * 0.13, 16, 32)
  local btnH = clamp(innerH * 0.17, 22, 44)
  local contentH = headerH + capH + changeH * 2 + btnH + gap * 4
  local contentTop = innerH - padY - max(0, (innerH - 2 * padY - contentH) * 0.5)
  local headerY = contentTop - headerH * 0.5
  local capTop = contentTop - headerH - gap
  local capY = capTop - capH * 0.5
  local beforeTop = capTop - capH - gap
  local beforeY = beforeTop - changeH * 0.5
  local afterTop = beforeTop - changeH - gap
  local afterY = afterTop - changeH * 0.5
  local btnTop = afterTop - changeH - gap
  local btnY = btnTop - btnH * 0.5

  local iconSz = max(8, min(headerH * 0.82, innerW * 0.16))
  local iconX = padX + iconSz * 0.5
  local nameX = padX + iconSz + gap
  local nameW = max(1, innerW - nameX - padX)
  local labelW = max(1, innerW - 2 * padX)
  local btnGapX = max(2, min(8 * scale, innerW * 0.04))
  local innerBtnW = max(1, innerW - 2 * padX)
  local confirmW = max(1, (innerBtnW - btnGapX) * 0.62)
  local cancelW = max(1, innerBtnW - btnGapX - confirmW)
  local confirmX = padX + confirmW * 0.5
  local cancelX = padX + confirmW + btnGapX + cancelW * 0.5

  return {
    w = w,
    h = h,
    border = border,
    innerW = innerW,
    innerH = innerH,
    padX = padX,
    headerY = headerY,
    headerH = headerH,
    iconSz = iconSz,
    iconX = iconX,
    nameX = nameX,
    nameW = nameW,
    labelX = padX + labelW * 0.5,
    labelW = labelW,
    capY = capY,
    capH = capH,
    beforeY = beforeY,
    afterY = afterY,
    changeH = changeH,
    btnY = btnY,
    btnH = btnH,
    confirmX = confirmX,
    confirmW = confirmW,
    cancelX = cancelX,
    cancelW = cancelW,
    fsHeader = fit_font_box(scale_font(STYLE.FONT_MICRO, scale), headerH, 0.85, 11),
    fsCap = fit_font_box(scale_font(STYLE.FONT_MICRO, scale), capH, 0.85, 11),
    fsChange = fit_font_box(scale_font(STYLE.FONT_MICRO, scale), changeH, 0.85, 11),
    fsBtn = fit_font_box(scale_font(STYLE.FONT_MICRO, scale), btnH, 0.8, 11),
  }
end

function HudStatsSection:_apply_detail_layout(layout, api)
  local nodes = self.nodes
  local layoutCache = self._layoutCache
  local hud = layout.hud
  local m = HudStatsSection._detail_metrics(layout)
  local center = hud.statsPanelCenter
  set_rect(layoutCache, "statDetail", nodes.panel_statDetail, center.x, center.y, m.w, m.h, api)
  set_rect(layoutCache, "statDetailBg", nodes.panel_statDetailBg, m.w * 0.5, m.h * 0.5, m.innerW, m.innerH, api)
  set_rect(layoutCache, "statDetailIcon", nodes.img_statDetailIcon, m.iconX, m.headerY, m.iconSz, m.iconSz, api)
  relayout_label(layoutCache, "statDetailName", nodes.label_statDetailName, m.nameX + m.nameW * 0.5, m.headerY, m.nameW, m.headerH, m.fsHeader, api)
  relayout_label(layoutCache, "statDetailCap", nodes.label_statDetailCap, m.labelX, m.capY, m.labelW, m.capH, m.fsCap, api)
  relayout_label(layoutCache, "statDetailBefore", nodes.label_statDetailBefore, m.labelX, m.beforeY, m.labelW, m.changeH, m.fsChange, api)
  relayout_label(layoutCache, "statDetailAfter", nodes.label_statDetailAfter, m.labelX, m.afterY, m.labelW, m.changeH, m.fsChange, api)

  local confirmHandle = self._detailConfirmHandle
  set_rect(layoutCache, "statDetailConfirmRoot", confirmHandle.root, m.confirmX, m.btnY, m.confirmW, m.btnH, api)
  local confirmLabel = confirmHandle.label
  local priceHandle = self._detailPriceHandle
  local rowLayout = PriceDisplay.compute_row_layout(confirmLabel and confirmLabel.Text or "购买", priceHandle.quote, {
    w = m.confirmW,
    h = m.btnH,
    y = m.btnH * 0.5,
    fontSize = m.fsBtn,
  })
  relayout_label(
    layoutCache,
    "statDetailConfirmLabel",
    confirmLabel,
    rowLayout.titleX,
    rowLayout.titleY,
    rowLayout.titleW,
    rowLayout.titleH,
    rowLayout.titleFontSize,
    api
  )
  if rowLayout.hasQuote then
    priceHandle:relayout(rowLayout, api)
  end
  relayout_color_btn(layoutCache, "statDetailCancel", self._detailCancelHandle, m.cancelX, m.btnY, m.cancelW, m.btnH, m.fsBtn, api)
end

function HudStatsSection:apply_layout(layout, api)
  self._layout = layout
  self._lastApi = api
  local nodes = self.nodes
  local layoutCache = self._layoutCache
  local hud = layout.hud
  local scale = layout.scale
  local fsMicro = scale_font(STYLE.FONT_MICRO, scale)

  local toggleW, toggleH = hud.statsToggleSize.w, hud.statsToggleSize.h
  set_rect(layoutCache, "btn_statsToggle", nodes.btn_statsToggle, hud.statsToggleCenter.x, hud.statsToggleCenter.y, toggleW, toggleH, api)
  relayout_label(layoutCache, "label_statsToggle", nodes.label_statsToggle, toggleW * 0.5, toggleH * 0.5, toggleW, toggleH, fsMicro, api)

  local gridW, gridH = hud.statsPanelSize.w, hud.statsPanelSize.h
  local gridPad = hud.statsGridPad or (8 * scale)
  local gridGapX = hud.statsGridGapX or (8 * scale)
  local gridGapY = hud.statsGridGapY or (8 * scale)
  local statW, statH = hud.statsItemSize.w, hud.statsItemSize.h
  set_rect(layoutCache, "panel_statsGrid", nodes.panel_statsGrid, hud.statsPanelCenter.x, hud.statsPanelCenter.y, gridW, gridH, api)

  local borderPad = min(4 * scale, max(0, min(statW, statH) * 0.12))
  local innerW = max(1, statW - borderPad)
  local innerH = max(1, statH - borderPad)
  local topRowH = max(1, innerH * 0.44)
  local topRowY = innerH * 0.76
  local valRowH = max(1, innerH * 0.44)
  local valRowY = innerH * 0.23
  local padX = min(6 * scale, innerW * 0.06)
  local padY = min(3 * scale, innerH * 0.05)
  local plusGap = max(2, min(3 * scale, innerW * 0.03))
  local plusW = max(20, min(36 * scale, innerW * 0.24))
  plusW = min(plusW, max(1, innerW - plusGap - 1))
  local plusH = min(innerH * 0.55, plusW)
  local plusX = innerW - plusW * 0.5 - padX * 0.5
  local plusY = innerH - plusH * 0.5 - padY * 0.5
  local rowW = max(1, innerW - plusW - plusGap)
  local rowX = rowW * 0.5
  local rowY = innerH * 0.5
  local iconSz = max(6, min(floor(24 * scale), floor(topRowH * 0.8), floor(innerW * 0.18)))
  local capW = plusW
  local capH = plusH
  local nameLeft = padX + iconSz + max(2, 4 * scale)
  local nameW = max(1, rowW - nameLeft - padX * 0.4)
  local statNameFs = fit_font_box(scale_font(STYLE.FONT_MICRO, scale), topRowH, 0.85, 11)
  local statValFs = fit_font_box(scale_font(STYLE.FONT_BADGE, scale), valRowH, 0.85, 11)
  local statCapFs = fit_font_box(scale_font(STYLE.FONT_MICRO, scale), capH, 0.85, 11)
  local plusFs = fit_font_box(scale_font(STYLE.FONT_MICRO, scale), plusH, 0.8, 11)
  local maxTextW = estimate_text_width("MAX", plusFs)
  if maxTextW > plusW then
    plusFs = max(11, floor(plusFs * plusW / maxTextW))
    statCapFs = plusFs
  end

  for idx, meta in ipairs(UiStyle.STAT_META) do
    local k = meta.key
    local colIdx = (idx - 1) % 2
    local rowIdx = floor((idx - 1) / 2)
    local sx = gridPad + colIdx * (statW + gridGapX) + statW * 0.5
    local sy = gridH - gridPad - rowIdx * (statH + gridGapY) - statH * 0.5
    set_rect(layoutCache, "statPanel_" .. k, nodes.statPanels[k], sx, sy, statW, statH, api)
    set_rect(layoutCache, "statInner_" .. k, nodes.statInners[k], statW * 0.5, statH * 0.5, innerW, innerH, api)
    set_rect(layoutCache, "statRow_" .. k, nodes.statRows[k], rowX, rowY, rowW, innerH, api)
    set_rect(layoutCache, "statIcon_" .. k, nodes.statIcons[k], padX + iconSz * 0.5, topRowY, iconSz, iconSz, api)
    local nameFs = statNameFs
    local shortW = estimate_text_width(meta.shortLabel, nameFs)
    if shortW > nameW then
      nameFs = max(11, floor(nameFs * nameW / shortW))
    end
    relayout_label(layoutCache, "statName_" .. k, nodes.statNameLabels[k], nameLeft + nameW * 0.5, topRowY, nameW, topRowH, nameFs, api)
    relayout_label(layoutCache, "statVal_" .. k, nodes.statLabels[k], innerW * 0.5, valRowY, max(1, innerW - padX * 2), valRowH, statValFs, api)
    relayout_color_btn(layoutCache, "statPlus_" .. k, nodes.statPlusHandles[k], plusX, plusY, plusW, plusH, plusFs, api)
    set_rect(layoutCache, "statCapBadge_" .. k, nodes.statCapBadges[k], plusX, plusY, capW, capH, api)
    relayout_label(layoutCache, "statCapLbl_" .. k, nodes.statCapLabels[k], capW * 0.5, capH * 0.5, capW, capH, statCapFs, api)
  end

  self:_apply_detail_layout(layout, api)
end

function HudStatsSection:_refresh_detail(hudStats, api)
  local key = self._detailKey
  if key == nil then
    return
  end
  local nodes = self.nodes
  local meta, before, after, currentSteps, capped = compute_detail_snapshot(hudStats, key)
  if not meta then
    return
  end
  self._detailCapped = capped
  set_image(self.cache, "statDetailIcon", nodes.img_statDetailIcon, meta.icon)
  set_text(self.cache, "statDetailName", nodes.label_statDetailName, meta.label)
  local capText
  if capped then
    capText = str_format("已达上限 %d/%d", currentSteps, MAX_PERM_STEPS)
  else
    capText = str_format("已购 %d/%d", currentSteps, MAX_PERM_STEPS)
  end
  set_text(self.cache, "statDetailCap", nodes.label_statDetailCap, capText)
  set_text(self.cache, "statDetailBefore", nodes.label_statDetailBefore, "当前 " .. format_stat_value(key, before))
  local afterText = capped and "购买后 已达上限" or ("购买后 " .. format_stat_value(key, after))
  set_text(self.cache, "statDetailAfter", nodes.label_statDetailAfter, afterText)
  local quote = nil
  if not capped then
    quote = self:_resolve_quote(meta.goodsId)
  end
  set_text(self.cache, "statDetailConfirmText", nodes.label_statDetailConfirm, capped and "已达上限" or "购买")
  self._detailPriceHandle:update(quote, STYLE.ICE_SNOW_TEXT_COLOR)
  if self._detailConfirmHandle then
    self._detailConfirmHandle.setDisabled(capped)
  end
  if self._layout then
    self:_apply_detail_layout(self._layout, api or self._lastApi)
  end
  store_detail_inputs(self, hudStats, key)
  self._detailQuoteAt = self._lastUpdateNow or tonumber(hudStats and hudStats.serverTime)
end

function HudStatsSection:open_detail(key)
  local meta = find_meta(key)
  if not meta then
    return false
  end
  self._detailKey = key
  self._detailCapped = false
  self._dKey = nil
  self._detailQuoteAt = nil
  set_visible(self.cache, "statDetailVisible", self.nodes.panel_statDetail, true)
  self:_refresh_detail(self._lastHudStats, self._lastApi)
  return true
end

function HudStatsSection:close_detail()
  if self._detailKey == nil then
    return false
  end
  self._detailKey = nil
  self._detailCapped = false
  self._dKey = nil
  set_visible(self.cache, "statDetailVisible", self.nodes.panel_statDetail, false)
  return true
end

function HudStatsSection:cancel_detail()
  return self:close_detail()
end

function HudStatsSection:confirm_detail_purchase()
  local key = self._detailKey
  if key == nil or self._detailCapped then
    return false
  end
  local meta = find_meta(key)
  if not meta or not meta.goodsId then
    return false
  end
  if type(self._onBuyShopItem) == "function" then
    pcall(self._onBuyShopItem, meta.goodsId)
    return true
  end
  return false
end

function HudStatsSection:update(hudStats, bladeLevel, bladeCount, hpMaxInt, api, now)
  self._lastHudStats = hudStats
  self._lastApi = api
  local nowSec = tonumber(now) or tonumber(hudStats and hudStats.serverTime)
  self._lastUpdateNow = nowSec
  local nodes = self.nodes
  local cache = self.cache
  local caps = hudStats.caps or EMPTY_CAPS
  local statLabels = nodes.statLabels
  local statCapBadges = nodes.statCapBadges
  local statPanels = nodes.statPanels
  local statPlusLabels = nodes.statPlusLabels
  local statPlusHandles = nodes.statPlusHandles

  local bladeAtk = to_round_int(hudStats.bladeMaxDur, to_round_int(Stats.blade_max_dur(bladeLevel)))
  if cache._statLv ~= bladeAtk then
    cache._statLv = bladeAtk
    set_text(cache, STAT_TEXT_KEYS.lv, statLabels.lv, str_format("%d/%d", bladeAtk, MAX_ATK_DISPLAY))
  end
  if cache._statCnt ~= bladeCount then
    cache._statCnt = bladeCount
    set_text(cache, STAT_TEXT_KEYS.cnt, statLabels.cnt, str_format("%d/%d", bladeCount, MAX_BLADE_COUNT))
  end
  local spdInt = to_round_int(hudStats.bladeSpeedDeg, Config.BASE_BLADE_SPEED_DEG)
  if cache._statSpd ~= spdInt then
    cache._statSpd = spdInt
    set_text(cache, STAT_TEXT_KEYS.spd, statLabels.spd, str_format("%d°", spdInt))
  end
  local lenVal = to_finite(hudStats.bladeLength, Config.BASE_BLADE_LENGTH)
  local lenTenths = floor(lenVal * 10 + 0.5)
  if cache._statLen ~= lenTenths then
    cache._statLen = lenTenths
    set_text(cache, STAT_TEXT_KEYS.len, statLabels.len, str_format("%.1fm", lenVal))
  end
  local moveVal = to_finite(hudStats.walkSpeed, BASE_WALK_SPEED)
  local movePct = floor((moveVal / BASE_WALK_SPEED) * 100 + 0.5)
  if cache._statMove ~= movePct then
    cache._statMove = movePct
    set_text(cache, STAT_TEXT_KEYS.move, statLabels.move, str_format("%d%%", movePct))
  end
  if cache._statHp ~= hpMaxInt then
    cache._statHp = hpMaxInt
    set_text(cache, STAT_TEXT_KEYS.hp, statLabels.hp, tostring(hpMaxInt))
  end

  local statMeta = UiStyle.STAT_META
  for i = 1, #statMeta do
    local meta = statMeta[i]
    local k = meta.key
    local isCapped = caps[meta.capKey] == true
    set_visible(cache, STAT_CAP_KEYS[k], statCapBadges[k], isCapped)
    set_color(
      cache,
      STAT_OUTER_KEYS[k],
      statPanels[k],
      isCapped and STYLE.ICE_GOLD_COLOR or STYLE.ICE_CYAN_BORDER_COLOR,
      api
    )

    local permCapped
    if type(hudStats.permCaps) == "table" and hudStats.permCaps[meta.permKey] ~= nil then
      permCapped = hudStats.permCaps[meta.permKey] == true
    else
      local perm = type(hudStats.permStats) == "table" and hudStats.permStats or {}
      permCapped = (tonumber(perm[meta.permKey]) or 0) >= MAX_PERM_STEPS
    end
    set_text(cache, STAT_PLUS_TEXT_KEYS[k], statPlusLabels[k], permCapped and "MAX" or "+")
    if cache[STAT_PLUS_CAPPED_KEYS[k]] ~= permCapped then
      cache[STAT_PLUS_CAPPED_KEYS[k]] = permCapped
      local handle = statPlusHandles[k]
      if handle then
        handle.setDisabled(permCapped)
        if permCapped then
          handle.setColor(STYLE.ICE_GOLD_COLOR, STYLE.ICE_GOLD_COLOR)
        else
          handle.setColor(STYLE.ICE_ORANGE_COLOR, STYLE.ICE_ORANGE_PRESS_COLOR)
        end
      end
    end
  end

  if self._detailKey ~= nil then
    if not detail_inputs_unchanged(self, hudStats, self._detailKey) then
      self:_refresh_detail(hudStats, api)
    else
      self:step(nowSec)
    end
  end
end

function HudStatsSection:set_expanded(expanded)
  local flag = (expanded == true)
  if self._suppressed then
    flag = false
  end
  self._expanded = flag
  set_visible(self.cache, "statsExpanded", self.nodes.panel_statsGrid, flag)
  set_text(self.cache, "statsToggleText", self.nodes.label_statsToggle, flag and "属性面板 ▲" or "属性面板 ▼")
  if not flag then
    self:close_detail()
  end
  return flag
end

function HudStatsSection:set_suppressed(suppressed)
  local flag = (suppressed == true)
  if self._suppressed == flag then
    return flag
  end
  self._suppressed = flag
  if flag then
    self:set_expanded(false)
    set_visible(self.cache, "statsToggleVisible", self.nodes.btn_statsToggle, false)
  else
    set_visible(self.cache, "statsToggleVisible", self.nodes.btn_statsToggle, true)
  end
  return flag
end

function HudStatsSection:is_suppressed()
  return self._suppressed == true
end

function HudStatsSection:toggle_expanded()
  return self:set_expanded(self._expanded ~= true)
end

function HudStatsSection:is_expanded()
  return self._expanded == true
end

function HudStatsSection:destroy()
  disconnect_all(self.conns)
  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self.conns = {}
  self._expanded = false
  self._suppressed = false
  self._detailKey = nil
  self._detailCapped = false
  self._lastHudStats = nil
  self._lastApi = nil
  self._layout = nil
  self._detailConfirmHandle = nil
  self._detailCancelHandle = nil
  self._detailPriceHandle = nil
end

return HudStatsSection
