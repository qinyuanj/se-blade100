local Kernel        = require("common.kernel.api")
local Config        = Kernel.Config
local Stats         = Kernel.Stats
local UiStyle       = require("client.ui_kit.api").UiStyle
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives

local STYLE = UiStyle.STYLE
local MAX_BLADE_SLOTS = math.max(Config.MAX_BLADE_COUNT or 21, 21)
local BASE_WALK_SPEED = Config.BASE_WALK_SPEED or 6.0
local EMPTY_CAPS = {}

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
local MAX_ATK_DISPLAY = to_round_int(Stats.blade_max_dur(Config.MAX_LEVEL))

local set_visible = EuiPrimitives.set_visible
local set_text = EuiPrimitives.set_text
local set_color = EuiPrimitives.set_color
local set_rect = EuiPrimitives.set_rect
local relayout_label = EuiPrimitives.relayout_label

local STAT_TEXT_KEYS = {}
local STAT_CAP_KEYS = {}
local STAT_OUTER_KEYS = {}
for _, meta in ipairs(UiStyle.STAT_META) do
  local k = meta.key
  STAT_TEXT_KEYS[k] = "statText_" .. k
  STAT_CAP_KEYS[k] = "statCap_" .. k
  STAT_OUTER_KEYS[k] = "statOuter_" .. k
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
  return self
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

  local enums = api.Enums
  local hAlignLeft = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Left

  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self.conns = {}
  self._expanded = false
  self._suppressed = false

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
      touchEnabled = true,
      swallowTouch = true,
      zOrder       = 1,
    }, api)
    local innerW = statW - 4 * scale
    local innerH = statH - 4 * scale
    local inner = UiStyle.CreateImage(world, {
      parent       = outer,
      name         = pName .. "_inner",
      image        = STYLE.ASSET_SOLID,
      color        = STYLE.PARCHMENT_BG_COLOR,
      stretchArea  = STYLE.SA_PANEL,
      x            = statW * 0.5,
      y            = statH * 0.5,
      w            = innerW,
      h            = innerH,
      touchEnabled = false,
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
      textColor    = STYLE.TXT_MUTED_COLOR,
      hAlign       = hAlignLeft,
      touchEnabled = false,
    }, api)
    local valLabel = UiStyle.CreateLabel(world, {
      parent       = inner,
      name         = "label_stat_" .. meta.key,
      text         = meta.shortLabel,
      x            = innerW * 0.5 + 4 * scale,
      y            = 20 * scale,
      w            = innerW - 14 * scale,
      h            = 30 * scale,
      fontSize     = scale_font(STYLE.FONT_BADGE, scale),
      textColor    = STYLE.TXT_INK_COLOR,
      hAlign       = hAlignLeft,
      touchEnabled = false,
    }, api)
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
      zOrder       = 2,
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
    self.nodes.statIcons[meta.key] = statIcon
    self.nodes.statNameLabels[meta.key] = statNameLabel
    self.nodes.statLabels[meta.key] = valLabel
    self.nodes.statCapBadges[meta.key] = capBadge
    self.nodes.statCapLabels[meta.key] = statCapLabel
    self.cache[STAT_TEXT_KEYS[meta.key]] = meta.shortLabel
    self.cache[STAT_CAP_KEYS[meta.key]] = false
    self.cache[STAT_OUTER_KEYS[meta.key]] = color_key(STYLE.ICE_CYAN_BORDER_COLOR)

    local normalInnerColor = UiStyle.ToColor(api, STYLE.PARCHMENT_BG_COLOR)
    local pressInnerColor = UiStyle.ToColor(api, STYLE.PARCHMENT_INSET_COLOR)
    bind_conn(self.conns, outer.OnTouchBegan, function()
      inner.Color = pressInnerColor
    end)
    bind_conn(self.conns, outer.OnTouchEnded, function()
      inner.Color = normalInnerColor
    end)
    local goodsId = meta.goodsId
    if goodsId then
      bind_conn(self.conns, outer.OnClicked, function()
        if onBuyShopItem then
          pcall(onBuyShopItem, goodsId)
        end
      end)
    end
  end

  return self.nodes
end

function HudStatsSection:apply_layout(layout, api)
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
  local valRowH = max(1, innerH * 0.48)
  local valRowY = innerH * 0.26
  local padX = min(6 * scale, innerW * 0.06)
  local iconSz = max(6, min(floor(26 * scale), floor(topRowH), floor(innerW * 0.24)))
  local capW = max(1, min(54 * scale, innerW * 0.36))
  local capH = max(1, min(24 * scale, topRowH))
  local nameLeft = padX + iconSz + max(2, 4 * scale)
  local nameW = max(1, innerW - nameLeft - padX)
  local statNameFs = fit_font_box(scale_font(STYLE.FONT_MICRO, scale), topRowH, 0.85, 11)
  local statValFs = fit_font_box(scale_font(STYLE.FONT_BADGE, scale), valRowH, 0.85, 11)
  local statCapFs = fit_font_box(scale_font(STYLE.FONT_MICRO, scale), capH, 0.85, 11)

  for idx, meta in ipairs(UiStyle.STAT_META) do
    local k = meta.key
    local colIdx = (idx - 1) % 2
    local rowIdx = floor((idx - 1) / 2)
    local sx = gridPad + colIdx * (statW + gridGapX) + statW * 0.5
    local sy = gridH - gridPad - rowIdx * (statH + gridGapY) - statH * 0.5
    set_rect(layoutCache, "statPanel_" .. k, nodes.statPanels[k], sx, sy, statW, statH, api)
    set_rect(layoutCache, "statInner_" .. k, nodes.statInners[k], statW * 0.5, statH * 0.5, innerW, innerH, api)
    set_rect(layoutCache, "statIcon_" .. k, nodes.statIcons[k], padX + iconSz * 0.5, topRowY, iconSz, iconSz, api)
    relayout_label(layoutCache, "statName_" .. k, nodes.statNameLabels[k], nameLeft + nameW * 0.5, topRowY, nameW, topRowH, statNameFs, api)
    relayout_label(layoutCache, "statVal_" .. k, nodes.statLabels[k], innerW * 0.5 + min(4 * scale, padX * 0.5), valRowY, max(1, innerW - padX * 2), valRowH, statValFs, api)
    set_rect(layoutCache, "statCapBadge_" .. k, nodes.statCapBadges[k], innerW - capW * 0.5 - padX * 0.5, topRowY, capW, capH, api)
    relayout_label(layoutCache, "statCapLbl_" .. k, nodes.statCapLabels[k], capW * 0.5, capH * 0.5, capW, capH, statCapFs, api)
  end
end

function HudStatsSection:update(hudStats, bladeLevel, bladeCount, hpMaxInt, api)
  local nodes = self.nodes
  local cache = self.cache
  local caps = hudStats.caps or EMPTY_CAPS
  local statLabels = nodes.statLabels
  local statCapBadges = nodes.statCapBadges
  local statPanels = nodes.statPanels

  local bladeAtk = to_round_int(hudStats.bladeMaxDur, to_round_int(Stats.blade_max_dur(bladeLevel)))
  if cache._statLv ~= bladeAtk then
    cache._statLv = bladeAtk
    set_text(cache, STAT_TEXT_KEYS.lv, statLabels.lv, str_format("%d/%d", bladeAtk, MAX_ATK_DISPLAY))
  end
  if cache._statCnt ~= bladeCount then
    cache._statCnt = bladeCount
    set_text(cache, STAT_TEXT_KEYS.cnt, statLabels.cnt, str_format("%d/%d", bladeCount, Config.MAX_BLADE_COUNT or MAX_BLADE_SLOTS))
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
end

return HudStatsSection
