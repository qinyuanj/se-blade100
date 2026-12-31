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
local bind_conn = EuiPrimitives.bind_conn
local disconnect_all = EuiPrimitives.disconnect_all

local EXPAND = Config.BLADE_SKILL.EXPAND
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

local HudSkillSection = {}
HudSkillSection.__index = HudSkillSection

function HudSkillSection.new()
  local self = setmetatable({}, HudSkillSection)
  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self.conns = {}
  self._hudStats = nil
  self._sampledAt = nil
  self._sampledCdRemain = 0.0
  return self
end

function HudSkillSection:init(opts)
  local world, api, parent, layout = opts.world, opts.api, opts.parent, opts.layout
  local skillLayout = (layout.hud.skills and layout.hud.skills.attack) or {}
  local itemW = (skillLayout.size and skillLayout.size.w) or 96
  local itemH = (skillLayout.size and skillLayout.size.h) or itemW
  local enums = api.Enums

  local btn = world:CreateUnit("EUIButton", {
    Parent              = parent,
    Name                = "btn_skillExpand",
    NormalImage         = STYLE.ASSET_CIRCLE,
    PressImage          = STYLE.ASSET_CIRCLE,
    DisableImage        = STYLE.ASSET_CIRCLE,
    ButtonNormalColor   = UiStyle.ToColor(api, STYLE.ICE_ORANGE_COLOR),
    ButtonPressColor    = UiStyle.ToColor(api, STYLE.ICE_ORANGE_PRESS_COLOR),
    ButtonDisableColor  = UiStyle.ToColor(api, STYLE.ICE_DEEP_MID_COLOR),
    Disabled            = false,
    Anchor              = UiStyle.ToVector2(api, 0.5, 0.5),
    Position            = UiStyle.ToVector2(api, (skillLayout.center and skillLayout.center.x) or 0, (skillLayout.center and skillLayout.center.y) or 0),
    Size                = UiStyle.ToVector2(api, itemW, itemH),
    TouchEnabled        = true,
    SwallowTouchEnabled = true,
    LocalZOrder         = 14,
  })

  local mask = world:CreateUnit("EUIProgressTimer", {
    Parent      = btn,
    Name        = "mask_skillExpandCd",
    Image       = STYLE.ASSET_CIRCLE,
    Color       = UiStyle.ToColor(api, STYLE.ICE_OUTLINE_COLOR),
    Direction   = enums and enums.EUIProgressDirection and enums.EUIProgressDirection.Normal,
    Anchor      = UiStyle.ToVector2(api, 0.5, 0.5),
    Position    = UiStyle.ToVector2(api, itemW * 0.5, itemH * 0.5),
    Size        = UiStyle.ToVector2(api, itemW, itemH),
    Percent     = 0,
    Opacity     = 0.78,
    Visible     = false,
    TouchEnabled = false,
    LocalZOrder = 1,
  })

  local keyBadge = UiStyle.CreateImage(world, {
    parent = btn, name = "badge_skillExpandKey", image = STYLE.ASSET_CIRCLE,
    color = STYLE.ICE_CYAN_BORDER_COLOR, x = itemW * 0.5, y = itemH * 0.18,
    w = itemW * 0.28, h = itemW * 0.28, touchEnabled = false, zOrder = 4,
  }, api)
  local labelKey = UiStyle.CreateLabel(world, {
    parent = keyBadge, name = "label_skillExpandKey", text = skillLayout.keyHint or "Q",
    textColor = STYLE.ICE_DEEP_BG_COLOR, x = itemW * 0.14, y = itemW * 0.14,
    w = itemW * 0.32, h = math.max(20, itemW * 0.3), fontSize = 20, touchEnabled = false, zOrder = 5,
  }, api)

  local labelTitle = UiStyle.CreateLabel(world, {
    parent = btn, name = "label_skillExpandTitle", text = "扩张",
    textColor = STYLE.ICE_SNOW_TEXT_COLOR, x = itemW * 0.5, y = itemH * 0.46,
    w = itemW * 0.88, h = itemH * 0.36, fontSize = 22, touchEnabled = false, zOrder = 5,
  }, api)
  local labelCd = UiStyle.CreateLabel(world, {
    parent = btn, name = "label_skillExpandCd", text = "",
    textColor = STYLE.ICE_GOLD_COLOR, x = itemW * 0.5, y = itemH * 0.46,
    w = itemW * 0.9, h = itemH * 0.42, fontSize = 28, touchEnabled = false, zOrder = 6,
  }, api)

  local reasonBadge = UiStyle.CreateImage(world, {
    parent = btn, name = "badge_skillExpandReason", image = STYLE.ASSET_CIRCLE,
    color = STYLE.ICE_DEEP_BG_COLOR, x = itemW * 0.5, y = itemH * 0.8,
    w = itemW * 0.92, h = itemH * 0.24, visible = false, touchEnabled = false, zOrder = 7,
  }, api)
  local labelReason = UiStyle.CreateLabel(world, {
    parent = reasonBadge, name = "label_skillExpandReason", text = "",
    textColor = STYLE.ICE_GOLD_COLOR, x = itemW * 0.46, y = itemH * 0.12,
    w = itemW * 0.92, h = math.max(20, itemH * 0.24), fontSize = 20, touchEnabled = false, zOrder = 8,
  }, api)

  bind_conn(self.conns, btn.OnClicked, function(player)
    if opts.onUseBladeExpand then
      pcall(opts.onUseBladeExpand, player)
    end
  end)

  self.nodes.btn_skillExpand = btn
  self.nodes.mask_skillExpandCd = mask
  self.nodes.badge_skillExpandKey = keyBadge
  self.nodes.label_skillExpandKey = labelKey
  self.nodes.label_skillExpandTitle = labelTitle
  self.nodes.label_skillExpandCd = labelCd
  self.nodes.badge_skillExpandReason = reasonBadge
  self.nodes.label_skillExpandReason = labelReason
  self._layoutCache = {}
  self.cache = {}
  self:apply_layout(layout, api)
  self:update(nil, nil, api)
  return self.nodes
end

function HudSkillSection:_render(hudStats, now, _api)
  local nodes, cache = self.nodes, self.cache
  local s = hudStats or {}
  local canUse = s.canUseExpand
  local reasonCode = s.expandDisabledReason
  if canUse == nil then
    canUse, reasonCode = BladeSkillMath.can_cast_from_status(s, EXPAND)
  end
  canUse = (canUse == true)

  local cdRemain = math.max(0.0, s.expandCdRemain or 0.0)
  if now ~= nil and self._sampledAt ~= nil and now >= self._sampledAt then
    cdRemain = math.max(0.0, self._sampledCdRemain - (now - self._sampledAt))
  end
  local cdTotal = (type(s.expandCdTotal) == "number" and s.expandCdTotal > 0) and s.expandCdTotal or Config.BLADE_EXPAND_COOLDOWN

  set_disabled(cache, "btnDisabled", nodes.btn_skillExpand, not canUse)
  local cooling = cdRemain > EPS
  local maskPercent = cooling and math.max(0.0, math.min(100.0, cdRemain / cdTotal * 100.0)) or 0.0
  set_visible(cache, "maskVisible", nodes.mask_skillExpandCd, cooling)
  if nodes.mask_skillExpandCd and nodes.mask_skillExpandCd.Percent ~= maskPercent then
    nodes.mask_skillExpandCd.Percent = maskPercent
  end

  set_visible(cache, "titleVisible", nodes.label_skillExpandTitle, not cooling)
  set_visible(cache, "cdLabelVisible", nodes.label_skillExpandCd, cooling)
  set_text(cache, "cdLabelText", nodes.label_skillExpandCd, cooling and tostring(math.max(1, math.ceil(cdRemain - EPS))) or "")

  local showReason = (not canUse) and type(reasonCode) == "string" and reasonCode ~= ""
  set_visible(cache, "reasonBadgeVisible", nodes.badge_skillExpandReason, showReason)
  set_visible(cache, "reasonLabelVisible", nodes.label_skillExpandReason, showReason)
  set_text(cache, "reasonLabelText", nodes.label_skillExpandReason, showReason and (REASON_LABELS[reasonCode] or "不可用") or "")
end

function HudSkillSection:update(hudStats, now, api)
  self._hudStats = hudStats or self._hudStats
  if hudStats and type(hudStats.expandCdRemain) == "number" then
    self._sampledCdRemain = math.max(0.0, hudStats.expandCdRemain)
    self._sampledAt = now or hudStats.serverTime
  end
  self:_render(self._hudStats, now, api)
end

function HudSkillSection:step(now, api)
  if self._hudStats == nil then
    return
  end
  self:_render(self._hudStats, now, api)
end

function HudSkillSection:apply_layout(layout, api)
  local nodes = self.nodes
  if not nodes.btn_skillExpand then
    return
  end
  local skill = (layout.hud.skills and layout.hud.skills.attack) or {}
  local itemW = (skill.size and skill.size.w) or 96
  local itemH = (skill.size and skill.size.h) or itemW
  local scale = layout.scale or 1.0
  local cx = (skill.center and skill.center.x) or 0
  local cy = (skill.center and skill.center.y) or 0

  local fsKey = math.max(20, math.floor(20 * scale + 0.5))
  local fsTitle = math.max(20, math.floor(24 * scale + 0.5))
  local fsCd = math.max(20, math.floor(28 * scale + 0.5))
  local fsReason = math.max(20, math.floor(20 * scale + 0.5))

  set_rect(self._layoutCache, "btn_skillExpand", nodes.btn_skillExpand, cx, cy, itemW, itemH, api)
  set_rect(self._layoutCache, "mask_skillExpandCd", nodes.mask_skillExpandCd, itemW * 0.5, itemH * 0.5, itemW, itemH, api)
  set_rect(self._layoutCache, "badge_skillExpandKey", nodes.badge_skillExpandKey, itemW * 0.5, itemH * 0.18, itemW * 0.28, itemW * 0.28, api)
  relayout_label(self._layoutCache, "label_skillExpandKey", nodes.label_skillExpandKey,
    itemW * 0.14, itemW * 0.14, itemW * 0.32, math.max(20, itemW * 0.3), fsKey, api)
  relayout_label(self._layoutCache, "label_skillExpandTitle", nodes.label_skillExpandTitle,
    itemW * 0.5, itemH * 0.46, itemW * 0.88, itemH * 0.36, fsTitle, api)
  relayout_label(self._layoutCache, "label_skillExpandCd", nodes.label_skillExpandCd,
    itemW * 0.5, itemH * 0.46, itemW * 0.9, itemH * 0.42, fsCd, api)
  set_rect(self._layoutCache, "badge_skillExpandReason", nodes.badge_skillExpandReason,
    itemW * 0.5, itemH * 0.8, itemW * 0.92, itemH * 0.24, api)
  relayout_label(self._layoutCache, "label_skillExpandReason", nodes.label_skillExpandReason,
    itemW * 0.46, itemH * 0.12, itemW * 0.92, math.max(20, itemH * 0.24), fsReason, api)
end

function HudSkillSection:destroy()
  disconnect_all(self.conns)
  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self.conns = {}
  self._hudStats = nil
end

return HudSkillSection
