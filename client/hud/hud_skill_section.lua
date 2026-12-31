local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local BladeSkillMath = Kernel.BladeSkillMath
local UiStyle = require("client.ui_kit.api").UiStyle
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives

local STYLE = UiStyle.STYLE

local set_visible = EuiPrimitives.set_visible
local set_disabled = EuiPrimitives.set_disabled
local set_text = EuiPrimitives.set_text
local set_rect = EuiPrimitives.set_rect
local relayout_label = EuiPrimitives.relayout_label
local compact_font = EuiPrimitives.compact_font
local bind_conn = EuiPrimitives.bind_conn
local disconnect_all = EuiPrimitives.disconnect_all

local EXPAND = Config.BLADE_SKILL.EXPAND
local DEFENSE = Config.BLADE_SKILL.DEFENSE
local EPS = 1e-6

local REASON_LABELS = {
  active = "生效中",
  cooldown = "冷却中",
  protected = "保护中",
  stunned = "眩晕中",
  shattered = "全碎",
  dead = "阵亡",
  locked = "锁定",
}

local SKILL_SPECS = {
  {
    id = EXPAND,
    layoutKey = "attack",
    prefix = "Expand",
    btnName = "btn_skillExpand",
    maskName = "mask_skillExpandCd",
    keyBadgeName = "badge_skillExpandKey",
    keyLabelName = "label_skillExpandKey",
    titleLabelName = "label_skillExpandTitle",
    cdLabelName = "label_skillExpandCd",
    reasonBadgeName = "badge_skillExpandReason",
    reasonLabelName = "label_skillExpandReason",
    defaultKey = "Q",
    title = "扩张",
    normalColor = STYLE.ICE_ORANGE_COLOR,
    pressColor = STYLE.ICE_ORANGE_PRESS_COLOR,
    callbackKey = "onUseBladeExpand",
    cdField = "expandCdRemain",
    cdTotalField = "expandCdTotal",
    cdTotalDefault = Config.BLADE_EXPAND_COOLDOWN,
    canField = "canUseExpand",
    reasonField = "expandDisabledReason",
  },
  {
    id = DEFENSE,
    layoutKey = "defense",
    prefix = "Defense",
    btnName = "btn_skillDefense",
    maskName = "mask_skillDefenseCd",
    keyBadgeName = "badge_skillDefenseKey",
    keyLabelName = "label_skillDefenseKey",
    titleLabelName = "label_skillDefenseTitle",
    cdLabelName = "label_skillDefenseCd",
    reasonBadgeName = "badge_skillDefenseReason",
    reasonLabelName = "label_skillDefenseReason",
    defaultKey = "R",
    title = "防御",
    normalColor = STYLE.ICE_CYAN_BORDER_COLOR,
    pressColor = STYLE.SLOW_ICE_COLOR,
    callbackKey = "onUseBladeDefense",
    cdField = "defenseCdRemain",
    cdTotalField = "defenseCdTotal",
    cdTotalDefault = Config.BLADE_DEFENSE_COOLDOWN,
    canField = "canUseDefense",
    reasonField = "defenseDisabledReason",
  },
}

local HudSkillSection = {}
HudSkillSection.__index = HudSkillSection

for _, spec in ipairs(SKILL_SPECS) do
  local p = spec.prefix
  spec.cacheKeys = {
    disabled = p .. "Disabled",
    maskVisible = p .. "MaskVisible",
    titleVisible = p .. "TitleVisible",
    cdLabelVisible = p .. "CdLabelVisible",
    cdLabelText = p .. "CdLabelText",
    cdSecBucket = p .. "CdSecBucket",
    reasonBadgeVisible = p .. "ReasonBadgeVisible",
    reasonLabelVisible = p .. "ReasonLabelVisible",
    reasonLabelText = p .. "ReasonLabelText",
  }
end

function HudSkillSection.new()
  local self = setmetatable({}, HudSkillSection)
  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self.conns = {}
  self._hudStats = nil
  self._sampledAt = nil
  self._sampledCdRemain = {}
  self._layout = nil
  self._skillHint = nil
  self._hintGeoLayout = nil
  self._hintGeoKind = nil
  self._hintGeo = nil
  return self
end

function HudSkillSection:_init_skill(spec, opts, layout)
  local world, api, parent = opts.world, opts.api, opts.parent
  local skillLayout = (layout.hud.skills and layout.hud.skills[spec.layoutKey]) or {}
  local itemW = (skillLayout.size and skillLayout.size.w) or 96
  local itemH = (skillLayout.size and skillLayout.size.h) or itemW
  local enums = api.Enums
  local isDefense = (spec.id == DEFENSE)

  local btn = EuiPrimitives.create_unit(world, "EUIButton", {
    Parent              = parent,
    Name                = spec.btnName,
    NormalImage         = STYLE.ASSET_CIRCLE,
    PressImage          = STYLE.ASSET_CIRCLE,
    DisableImage        = STYLE.ASSET_CIRCLE,
    ButtonNormalColor   = UiStyle.ToColor(api, spec.normalColor),
    ButtonPressColor    = UiStyle.ToColor(api, spec.pressColor),
    ButtonDisableColor  = UiStyle.ToColor(api, STYLE.ICE_DEEP_MID_COLOR),
    Disabled            = false,
    Anchor              = UiStyle.ToVector2(api, 0.5, 0.5),
    Position            = UiStyle.ToVector2(api, (skillLayout.center and skillLayout.center.x) or 0, (skillLayout.center and skillLayout.center.y) or 0),
    Size                = UiStyle.ToVector2(api, itemW, itemH),
    TouchEnabled        = true,
    SwallowTouchEnabled = true,
    LocalZOrder         = 14,
  })
  -- SE EUIButton 切 Disabled 会清空 TouchEnabled 且不自动还原，显式开启并配合 set_disabled 保持
  btn.TouchEnabled = true
  btn.SwallowTouchEnabled = true

  local mask = EuiPrimitives.create_unit(world, "EUIProgressTimer", {
    Parent       = btn,
    Name         = spec.maskName,
    Image        = STYLE.ASSET_CIRCLE,
    Color        = UiStyle.ToColor(api, STYLE.ICE_OUTLINE_COLOR),
    Direction    = enums and enums.EUIProgressDirection and enums.EUIProgressDirection.Normal,
    Anchor       = UiStyle.ToVector2(api, 0.5, 0.5),
    Position     = UiStyle.ToVector2(api, itemW * 0.5, itemH * 0.5),
    Size         = UiStyle.ToVector2(api, itemW, itemH),
    Percent      = 0,
    Opacity      = 0.78,
    Visible      = false,
    TouchEnabled = false,
    LocalZOrder  = 1,
  })

  local keyBadge = UiStyle.CreateImage(world, {
    parent = btn, name = spec.keyBadgeName, image = STYLE.ASSET_CIRCLE,
    color = STYLE.ICE_DEEP_BG_COLOR, x = itemW * 0.5, y = itemH * 0.18,
    w = itemW * 0.28, h = itemW * 0.28, touchEnabled = false, zOrder = 4,
  }, api)
  local labelKey = UiStyle.CreateLabel(world, {
    parent = keyBadge, name = spec.keyLabelName, text = skillLayout.keyHint or spec.defaultKey,
    textColor = STYLE.ICE_SNOW_TEXT_COLOR, x = itemW * 0.14, y = itemW * 0.14,
    w = itemW * 0.32, h = math.max(20, itemW * 0.3), fontSize = 20, touchEnabled = false, zOrder = 5,
    outlineEnabled = true, outlineColor = STYLE.ICE_OUTLINE_COLOR,
  }, api)

  local labelTitle = UiStyle.CreateLabel(world, {
    parent = btn, name = spec.titleLabelName, text = spec.title,
    textColor = STYLE.ICE_SNOW_TEXT_COLOR, x = itemW * 0.5, y = itemH * 0.46,
    w = itemW * 0.88, h = itemH * 0.36, fontSize = 22, touchEnabled = false, zOrder = 5,
    outlineEnabled = true, outlineColor = STYLE.ICE_OUTLINE_COLOR,
  }, api)
  local labelCd = UiStyle.CreateLabel(world, {
    parent = btn, name = spec.cdLabelName, text = "",
    textColor = isDefense and STYLE.ICE_SNOW_TEXT_COLOR or STYLE.ICE_GOLD_COLOR,
    x = itemW * 0.5, y = itemH * 0.46,
    w = itemW * 0.9, h = itemH * 0.42, fontSize = 28, touchEnabled = false, zOrder = 6,
    outlineEnabled = true, outlineColor = STYLE.ICE_OUTLINE_COLOR,
  }, api)

  local reasonBadge = UiStyle.CreateImage(world, {
    parent = btn, name = spec.reasonBadgeName, image = STYLE.ASSET_CIRCLE,
    color = STYLE.ICE_DEEP_BG_COLOR, x = itemW * 0.5, y = itemH * 0.8,
    w = itemW * 0.92, h = itemH * 0.24, visible = false, touchEnabled = false, zOrder = 7,
  }, api)
  local labelReason = UiStyle.CreateLabel(world, {
    parent = reasonBadge, name = spec.reasonLabelName, text = "",
    textColor = isDefense and STYLE.ICE_CYAN_BORDER_COLOR or STYLE.ICE_GOLD_COLOR,
    x = itemW * 0.46, y = itemH * 0.12,
    w = itemW * 0.92, h = math.max(20, itemH * 0.24), fontSize = 20, touchEnabled = false, zOrder = 8,
    outlineEnabled = true, outlineColor = STYLE.ICE_OUTLINE_COLOR,
  }, api)

  local callbackKey = spec.callbackKey
  UiStyle.BindPressScale(btn, self.conns, api, 0.94)
  bind_conn(self.conns, btn.OnClicked, function(player)
    if opts[callbackKey] then
      pcall(opts[callbackKey], player)
    end
  end)

  self.nodes[spec.btnName] = btn
  self.nodes[spec.maskName] = mask
  self.nodes[spec.keyBadgeName] = keyBadge
  self.nodes[spec.keyLabelName] = labelKey
  self.nodes[spec.titleLabelName] = labelTitle
  self.nodes[spec.cdLabelName] = labelCd
  self.nodes[spec.reasonBadgeName] = reasonBadge
  self.nodes[spec.reasonLabelName] = labelReason
end

function HudSkillSection:init(opts)
  local layout = opts.layout
  for _, spec in ipairs(SKILL_SPECS) do
    self:_init_skill(spec, opts, layout)
  end
  local panelSkillHint = UiStyle.CreateImage(opts.world, {
    parent = opts.parent,
    name = "panel_skillHint",
    image = STYLE.ASSET_SOLID,
    color = STYLE.ICE_DEEP_BG_COLOR,
    stretchArea = STYLE.SA_PANEL,
    x = 0, y = 0, w = 1, h = 1,
    visible = false,
    touchEnabled = false,
    swallowTouch = false,
    zOrder = 16,
  }, opts.api)
  local labelSkillHint = UiStyle.CreateLabel(opts.world, {
    parent = panelSkillHint,
    name = "label_skillHint",
    text = "",
    x = 0, y = 0, w = 1, h = 1,
    fontSize = 20,
    textColor = STYLE.ICE_SNOW_TEXT_COLOR,
    touchEnabled = false,
    zOrder = 17,
  }, opts.api)
  self.nodes.panel_skillHint = panelSkillHint
  self.nodes.label_skillHint = labelSkillHint
  self._layout = layout
  self._layoutCache = {}
  self.cache = {}
  self:apply_layout(layout, opts.api)
  self:update(nil, nil, opts.api)
  return self.nodes
end

function HudSkillSection:_hint_geometry(kind)
  local layout = self._layout
  if not layout or not layout.hud or not layout.zones then
    return nil
  end
  if self._hintGeoLayout == layout and self._hintGeoKind == kind and self._hintGeo ~= nil then
    return self._hintGeo
  end
  local scale = layout.scale or 1.0
  local zones = layout.zones
  local center = zones.centerClear
  local topRight = zones.topRightSys
  local rightLimit = math.min(
    topRight and topRight.x1 or (layout.sw or 0),
    layout.rightSysRailX or (layout.sw or 0)
  )
  local gap = math.max(4, 6 * scale)
  local left = (center and center.x2 or 0) + gap
  local right = rightLimit - gap
  local corridorW = math.max(1, right - left)
  local w = math.min(corridorW, math.max(140, 260 * scale))
  local key = kind == "defense" and "defense" or "attack"
  local skill = layout.hud.skills and layout.hud.skills[key]
  local btnCx = skill and skill.center and skill.center.x or (left + right) * 0.5
  local btnTop = skill and skill.center and skill.size
    and (skill.center.y + skill.size.h * 0.5)
    or 0
  local upper = (layout.hud.statsPanelCenter and layout.hud.statsPanelSize)
    and (layout.hud.statsPanelCenter.y - layout.hud.statsPanelSize.h * 0.5)
    or (layout.sh or 0)
  local hintCfg = layout.hud.skillHint
  local hintGap = (hintCfg and hintCfg.gap) or gap
  local reservedH = (hintCfg and hintCfg.height) or math.min(40 * scale, 34)
  local availH = upper - btnTop - 2 * hintGap
  local h = math.min(reservedH, math.max(1, availH))
  local cx = math.min(right - w * 0.5, math.max(left + w * 0.5, btnCx))
  local cy = btnTop + hintGap + h * 0.5
  local geo = {
    cx = cx,
    cy = cy,
    w = w,
    h = h,
    scale = scale,
  }
  self._hintGeoLayout = layout
  self._hintGeoKind = kind
  self._hintGeo = geo
  return geo
end

function HudSkillSection:_render_hint(api)
  local nodes, cache = self.nodes, self.cache
  local panel = nodes.panel_skillHint
  local label = nodes.label_skillHint
  if not panel or not label then
    return
  end
  local hint = self._skillHint
  local kind = type(hint) == "table" and hint.kind or nil
  local visible = false
  local text = ""
  if kind == "expand" or kind == "defense" then
    local spec = kind == "expand" and SKILL_SPECS[1] or SKILL_SPECS[2]
    local s = self._hudStats
    local canUse = true
    if s then
      canUse = s[spec.canField]
      if canUse == nil then
        canUse = BladeSkillMath.can_cast_from_status(s, spec.id)
      end
      canUse = (canUse == true)
    end
    if canUse and type(hint.text) == "string" and hint.text ~= "" then
      visible = true
      text = hint.text
    end
  end
  set_visible(cache, "SkillHintVisible", panel, visible)
  set_visible(cache, "SkillHintLabelVisible", label, visible)
  if not visible then
    return
  end
  set_text(cache, "SkillHintText", label, text)
  local geo = self:_hint_geometry(kind)
  if not geo then
    return
  end
  set_rect(cache, "panelSkillHint", panel, geo.cx, geo.cy, geo.w, geo.h, api)
  local pad = math.max(8, 12 * geo.scale)
  local baseFont = compact_font(STYLE.FONT_BODY, geo.scale, 10)
  local units = EuiPrimitives.estimate_text_width(text, 1)
  local fitFont = units > 0 and math.floor((geo.w - pad) / units) or baseFont
  local fontSize = math.max(10, math.min(baseFont, fitFont))
  relayout_label(
    cache,
    "label_skillHint",
    label,
    geo.w * 0.5,
    geo.h * 0.5,
    math.max(1, geo.w - pad),
    geo.h,
    fontSize,
    api
  )
end

function HudSkillSection:_render_skill(spec, s, now)
  local nodes, cache = self.nodes, self.cache
  local keys = spec.cacheKeys
  local canUse = s[spec.canField]
  local reasonCode = s[spec.reasonField]
  if canUse == nil then
    canUse, reasonCode = BladeSkillMath.can_cast_from_status(s, spec.id)
  end
  canUse = (canUse == true)

  local cdRemain = math.max(0.0, s[spec.cdField] or 0.0)
  local sampledCd = self._sampledCdRemain[spec.id]
  if now ~= nil and self._sampledAt ~= nil and sampledCd ~= nil and now >= self._sampledAt then
    cdRemain = math.max(0.0, sampledCd - (now - self._sampledAt))
  end
  local cdTotalVal = s[spec.cdTotalField]
  local cdTotal = (type(cdTotalVal) == "number" and cdTotalVal > 0) and cdTotalVal or spec.cdTotalDefault

  local btn = nodes[spec.btnName]
  local mask = nodes[spec.maskName]
  local labelTitle = nodes[spec.titleLabelName]
  local labelCd = nodes[spec.cdLabelName]
  local reasonBadge = nodes[spec.reasonBadgeName]
  local labelReason = nodes[spec.reasonLabelName]

  set_disabled(cache, keys.disabled, btn, not canUse)
  local cooling = cdRemain > EPS
  local maskPercent = cooling and math.max(0.0, math.min(100.0, cdRemain / cdTotal * 100.0)) or 0.0
  set_visible(cache, keys.maskVisible, mask, cooling)
  if mask and mask.Percent ~= maskPercent then
    mask.Percent = maskPercent
  end

  set_visible(cache, keys.titleVisible, labelTitle, not cooling)
  set_visible(cache, keys.cdLabelVisible, labelCd, cooling)
  local cdSecBucket = cooling and math.max(1, math.ceil(cdRemain - EPS)) or 0
  if cache[keys.cdSecBucket] ~= cdSecBucket then
    cache[keys.cdSecBucket] = cdSecBucket
    set_text(cache, keys.cdLabelText, labelCd, cooling and tostring(cdSecBucket) or "")
  end

  local showReason = (not canUse) and type(reasonCode) == "string" and reasonCode ~= ""
  set_visible(cache, keys.reasonBadgeVisible, reasonBadge, showReason)
  set_visible(cache, keys.reasonLabelVisible, labelReason, showReason)
  set_text(cache, keys.reasonLabelText, labelReason, showReason and (REASON_LABELS[reasonCode] or "不可用") or "")
end

function HudSkillSection:_render(hudStats, now, api)
  local s = hudStats or {}
  for _, spec in ipairs(SKILL_SPECS) do
    self:_render_skill(spec, s, now)
  end
  self:_render_hint(api)
end

function HudSkillSection:update(hudStats, now, api)
  self._hudStats = hudStats or self._hudStats
  if hudStats then
    local sampledAt = now or hudStats.serverTime
    for _, spec in ipairs(SKILL_SPECS) do
      if type(hudStats[spec.cdField]) == "number" then
        self._sampledCdRemain[spec.id] = math.max(0.0, hudStats[spec.cdField])
        self._sampledAt = sampledAt
      end
    end
  end
  self:_render(self._hudStats, now, api)
end

function HudSkillSection:step(now, api)
  if self._hudStats == nil then
    return
  end
  self:_render(self._hudStats, now, api)
end

function HudSkillSection:update_hint(state, _now, api)
  self._skillHint = type(state) == "table" and type(state.skillHint) == "table"
    and state.skillHint
    or nil
  self:_render_hint(api)
end

function HudSkillSection:apply_layout(layout, api)
  local nodes = self.nodes
  if not nodes.btn_skillExpand then
    return
  end
  self._layout = layout
  local scale = layout.scale or 1.0
  local fsKey = math.max(20, math.floor(20 * scale + 0.5))
  local fsTitle = math.max(20, math.floor(24 * scale + 0.5))
  local fsCd = math.max(20, math.floor(28 * scale + 0.5))
  local fsReason = math.max(20, math.floor(20 * scale + 0.5))
  local cache = self._layoutCache

  for _, spec in ipairs(SKILL_SPECS) do
    local skill = (layout.hud.skills and layout.hud.skills[spec.layoutKey]) or {}
    local itemW = (skill.size and skill.size.w) or 96
    local itemH = (skill.size and skill.size.h) or itemW
    local cx = (skill.center and skill.center.x) or 0
    local cy = (skill.center and skill.center.y) or 0
    local px = spec.prefix

    set_rect(cache, px .. "Btn", nodes[spec.btnName], cx, cy, itemW, itemH, api)
    set_rect(cache, px .. "Mask", nodes[spec.maskName], itemW * 0.5, itemH * 0.5, itemW, itemH, api)
    set_rect(cache, px .. "KeyBadge", nodes[spec.keyBadgeName], itemW * 0.5, itemH * 0.18, itemW * 0.28, itemW * 0.28, api)
    relayout_label(cache, spec.keyLabelName, nodes[spec.keyLabelName],
      itemW * 0.14, itemW * 0.14, itemW * 0.32, math.max(20, itemW * 0.3), fsKey, api)
    relayout_label(cache, spec.titleLabelName, nodes[spec.titleLabelName],
      itemW * 0.5, itemH * 0.46, itemW * 0.88, itemH * 0.36, fsTitle, api)
    relayout_label(cache, spec.cdLabelName, nodes[spec.cdLabelName],
      itemW * 0.5, itemH * 0.46, itemW * 0.9, itemH * 0.42, fsCd, api)
    set_rect(cache, px .. "ReasonBadge", nodes[spec.reasonBadgeName],
      itemW * 0.5, itemH * 0.8, itemW * 0.92, itemH * 0.24, api)
    relayout_label(cache, spec.reasonLabelName, nodes[spec.reasonLabelName],
      itemW * 0.46, itemH * 0.12, itemW * 0.92, math.max(20, itemH * 0.24), fsReason, api)
  end
  self:_render_hint(api)
end

function HudSkillSection:destroy()
  disconnect_all(self.conns)
  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self.conns = {}
  self._hudStats = nil
  self._sampledCdRemain = {}
  self._layout = nil
  self._skillHint = nil
end

return HudSkillSection
