local UiStyle       = require("client.ui_kit.api").UiStyle
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives

local STYLE = UiStyle.STYLE

local max = math.max
local ceil = math.ceil

local scale_font = EuiPrimitives.scaled_font
local append_conns = EuiPrimitives.append_conns
local disconnect_all = EuiPrimitives.disconnect_all
local to_finite = EuiPrimitives.to_finite
local is_finite_number = EuiPrimitives.is_finite_number

local set_visible = EuiPrimitives.set_visible
local set_text = EuiPrimitives.set_text
local set_rect = EuiPrimitives.set_rect
local relayout_label = EuiPrimitives.relayout_label
local relayout_color_btn = EuiPrimitives.relayout_color_btn

local TUTORIAL_BANNER_BG = { 20, 45, 82, 236 }
local TUTORIAL_BORDER_BLUE = { 85, 206, 255, 255 }
local TUTORIAL_TEXT = { 244, 252, 255, 255 }
local TUTORIAL_FEEDBACK = { 255, 211, 78, 255 }
local TUTORIAL_BTN_PRESS = { 20, 70, 125, 255 }

local HudTutorialSection = {}
HudTutorialSection.__index = HudTutorialSection

function HudTutorialSection.new()
  local self = setmetatable({}, HudTutorialSection)
  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self._handles = {}
  self.conns = {}
  self._state = nil
  self._protectionRemain = 0.0
  self._protectionEndAt = nil
  self._feedbackUntil = nil
  self._feedbackRemain = nil
  self._feedbackText = ""
  return self
end

function HudTutorialSection:init(opts)
  local world = opts.world
  local parent = opts.parent
  local api = opts.api
  local layout = opts.layout
  local scale = layout.scale
  local hud = layout.hud
  local tutorial = hud.tutorial
  local onSkip = opts.onSkip
  local onRelearn = opts.onRelearn

  local enums = api.Enums
  local hAlignCenter = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Center

  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self._handles = {}
  self.conns = {}
  self._state = nil
  self._protectionRemain = 0.0
  self._protectionEndAt = nil
  self._feedbackUntil = nil
  self._feedbackRemain = nil
  self._feedbackText = ""

  local bannerW, bannerH = tutorial.bannerSize.w, tutorial.bannerSize.h
  local panelTutorialBanner = UiStyle.CreateImage(world, {
    parent       = parent,
    name         = "panel_tutorialBanner",
    image        = STYLE.ASSET_SOLID,
    color        = TUTORIAL_BANNER_BG,
    stretchArea  = STYLE.SA_PANEL,
    x            = tutorial.bannerCenter.x,
    y            = tutorial.bannerCenter.y,
    w            = bannerW,
    h            = bannerH,
    visible      = false,
    touchEnabled = false,
    zOrder       = 18,
  }, api)
  local labelTutorialHint = UiStyle.CreateLabel(world, {
    parent       = panelTutorialBanner,
    name         = "label_tutorialHint",
    text         = "",
    x            = bannerW * 0.5,
    y            = bannerH * 0.5,
    w            = max(1, bannerW - 24 * scale),
    h            = bannerH,
    fontSize     = scale_font(STYLE.FONT_BADGE, scale),
    textColor    = TUTORIAL_TEXT,
    hAlign       = hAlignCenter,
    touchEnabled = false,
    zOrder       = 1,
  }, api)

  local protectW, protectH = tutorial.protectionSize.w, tutorial.protectionSize.h
  local panelTutorialProtection = UiStyle.CreateImage(world, {
    parent       = parent,
    name         = "panel_tutorialProtection",
    image        = STYLE.ASSET_SOLID,
    color        = TUTORIAL_BANNER_BG,
    stretchArea  = STYLE.SA_PANEL,
    x            = tutorial.protectionCenter.x,
    y            = tutorial.protectionCenter.y,
    w            = protectW,
    h            = protectH,
    visible      = false,
    touchEnabled = false,
    zOrder       = 17,
  }, api)
  local labelTutorialProtection = UiStyle.CreateLabel(world, {
    parent       = panelTutorialProtection,
    name         = "label_tutorialProtection",
    text         = "新手保护",
    x            = protectW * 0.5,
    y            = protectH * 0.5,
    w            = max(1, protectW - 12 * scale),
    h            = protectH,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = TUTORIAL_BORDER_BLUE,
    hAlign       = hAlignCenter,
    touchEnabled = false,
    zOrder       = 1,
  }, api)

  local feedbackW, feedbackH = tutorial.feedbackSize.w, tutorial.feedbackSize.h
  local labelTutorialFeedback = UiStyle.CreateLabel(world, {
    parent       = parent,
    name         = "label_tutorialFeedback",
    text         = "",
    x            = tutorial.feedbackCenter.x,
    y            = tutorial.feedbackCenter.y,
    w            = feedbackW,
    h            = feedbackH,
    fontSize     = scale_font(STYLE.FONT_BODY, scale),
    textColor    = TUTORIAL_FEEDBACK,
    hAlign       = hAlignCenter,
    visible      = false,
    touchEnabled = false,
    zOrder       = 19,
  }, api)

  local skipW, skipH = tutorial.skipSize.w, tutorial.skipSize.h
  local skipHandle = UiStyle.CreateColorBtn(world, {
    parent       = parent,
    name         = "btn_skipTutorial",
    labelName    = "label_skipTutorial",
    x            = tutorial.skipCenter.x,
    y            = tutorial.skipCenter.y,
    w            = skipW,
    h            = skipH,
    color        = STYLE.BTN_CTA_BLUE_COLOR,
    pressColor   = TUTORIAL_BTN_PRESS,
    text         = "跳过",
    textColor    = STYLE.TXT_ON_ACCENT_COLOR,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    stretchArea  = STYLE.SA_PANEL,
    visible      = false,
    touchEnabled = true,
    swallowTouch = true,
    zOrder       = 18,
    onClick      = function()
      if onSkip then
        pcall(onSkip)
      end
    end,
  }, api)
  append_conns(self.conns, skipHandle.conns)
  self._handles.skip = skipHandle

  local relearnW, relearnH = tutorial.relearnSize.w, tutorial.relearnSize.h
  local relearnHandle = UiStyle.CreateColorBtn(world, {
    parent       = parent,
    name         = "btn_relearnTutorial",
    labelName    = "label_relearnTutorial",
    x            = tutorial.relearnCenter.x,
    y            = tutorial.relearnCenter.y,
    w            = relearnW,
    h            = relearnH,
    color        = STYLE.BTN_CTA_BLUE_COLOR,
    pressColor   = TUTORIAL_BTN_PRESS,
    text         = "重学教学",
    textColor    = STYLE.TXT_ON_ACCENT_COLOR,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    stretchArea  = STYLE.SA_PANEL,
    visible      = false,
    touchEnabled = true,
    swallowTouch = true,
    zOrder       = 16,
    onClick      = function()
      if onRelearn then
        pcall(onRelearn)
      end
    end,
  }, api)
  append_conns(self.conns, relearnHandle.conns)
  self._handles.relearn = relearnHandle

  self.nodes.panel_tutorialBanner = panelTutorialBanner
  self.nodes.label_tutorialHint = labelTutorialHint
  self.nodes.panel_tutorialProtection = panelTutorialProtection
  self.nodes.label_tutorialProtection = labelTutorialProtection
  self.nodes.label_tutorialFeedback = labelTutorialFeedback
  self.nodes.btn_skipTutorial = skipHandle.root
  self.nodes.label_skipTutorial = skipHandle.label
  self.nodes.btn_relearnTutorial = relearnHandle.root
  self.nodes.label_relearnTutorial = relearnHandle.label
  self.cache.tutorialBannerVisible = false
  self.cache.tutorialProtectionVisible = false
  self.cache.tutorialFeedbackVisible = false
  self.cache.tutorialSkipVisible = false
  self.cache.tutorialRelearnVisible = false

  return self.nodes
end

function HudTutorialSection:apply_layout(layout, api)
  local nodes = self.nodes
  local layoutCache = self._layoutCache
  local tutorial = layout.hud.tutorial
  local scale = layout.scale
  local fsBadge = scale_font(STYLE.FONT_BADGE, scale)
  local fsMicro = scale_font(STYLE.FONT_MICRO, scale)
  local fsBody = scale_font(STYLE.FONT_BODY, scale)

  local bannerW, bannerH = tutorial.bannerSize.w, tutorial.bannerSize.h
  set_rect(layoutCache, "panel_tutorialBanner", nodes.panel_tutorialBanner, tutorial.bannerCenter.x, tutorial.bannerCenter.y, bannerW, bannerH, api)
  relayout_label(layoutCache, "label_tutorialHint", nodes.label_tutorialHint, bannerW * 0.5, bannerH * 0.5, max(1, bannerW - 24 * scale), bannerH, fsBadge, api)

  local protectW, protectH = tutorial.protectionSize.w, tutorial.protectionSize.h
  set_rect(layoutCache, "panel_tutorialProtection", nodes.panel_tutorialProtection, tutorial.protectionCenter.x, tutorial.protectionCenter.y, protectW, protectH, api)
  relayout_label(layoutCache, "label_tutorialProtection", nodes.label_tutorialProtection, protectW * 0.5, protectH * 0.5, max(1, protectW - 12 * scale), protectH, fsMicro, api)

  local feedbackW, feedbackH = tutorial.feedbackSize.w, tutorial.feedbackSize.h
  relayout_label(layoutCache, "label_tutorialFeedback", nodes.label_tutorialFeedback, tutorial.feedbackCenter.x, tutorial.feedbackCenter.y, feedbackW, feedbackH, fsBody, api)

  local skipW, skipH = tutorial.skipSize.w, tutorial.skipSize.h
  relayout_color_btn(layoutCache, "btn_skipTutorial", self._handles.skip, tutorial.skipCenter.x, tutorial.skipCenter.y, skipW, skipH, fsMicro, api)

  local relearnW, relearnH = tutorial.relearnSize.w, tutorial.relearnSize.h
  relayout_color_btn(layoutCache, "btn_relearnTutorial", self._handles.relearn, tutorial.relearnCenter.x, tutorial.relearnCenter.y, relearnW, relearnH, fsMicro, api)
end

local function render_protection(self, remain)
  local seconds = ceil(max(0.0, to_finite(remain, 0.0)) - 1e-9)
  if seconds < 0 then
    seconds = 0
  end
  local text = (seconds <= 0) and "新手保护已结束" or ("新手保护 " .. tostring(seconds) .. " 秒")
  set_text(self.cache, "tutorialProtectionText", self.nodes.label_tutorialProtection, text)
end

function HudTutorialSection:update(state, now)
  local nodes = self.nodes
  if type(state) ~= "table" then
    self._state = nil
    self._protectionEndAt = nil
    self._feedbackUntil = nil
    self._feedbackRemain = nil
    self._feedbackText = ""
    set_visible(self.cache, "tutorialBannerVisible", nodes.panel_tutorialBanner, false)
    set_visible(self.cache, "tutorialProtectionVisible", nodes.panel_tutorialProtection, false)
    set_visible(self.cache, "tutorialFeedbackVisible", nodes.label_tutorialFeedback, false)
    set_visible(self.cache, "tutorialSkipVisible", nodes.btn_skipTutorial, false)
    set_visible(self.cache, "tutorialRelearnVisible", nodes.btn_relearnTutorial, false)
    return
  end

  self._state = state
  local active = state.active == true
  local sampledAt = is_finite_number(state.serverTime) and state.serverTime
    or (is_finite_number(now) and now or nil)
  local remain = max(0.0, to_finite(state.protectionRemain, 0.0))
  self._protectionRemain = remain
  self._protectionEndAt = (active and sampledAt ~= nil) and (sampledAt + remain) or nil

  local feedbackUntil = is_finite_number(state.feedbackUntil) and state.feedbackUntil or nil
  local feedbackText = (type(state.feedback) == "string" and state.feedback ~= "") and state.feedback or ""
  self._feedbackUntil = feedbackUntil
  self._feedbackText = feedbackText
  if feedbackUntil ~= nil and sampledAt ~= nil then
    self._feedbackRemain = max(0.0, feedbackUntil - sampledAt)
  else
    self._feedbackRemain = nil
  end

  set_visible(self.cache, "tutorialBannerVisible", nodes.panel_tutorialBanner, active)
  if active then
    set_text(self.cache, "tutorialHintText", nodes.label_tutorialHint, state.hint or "")
    set_visible(self.cache, "tutorialProtectionVisible", nodes.panel_tutorialProtection, true)
    render_protection(self, remain)
  else
    set_visible(self.cache, "tutorialProtectionVisible", nodes.panel_tutorialProtection, false)
  end

  set_visible(self.cache, "tutorialSkipVisible", nodes.btn_skipTutorial, active and state.canSkip == true)
  set_visible(self.cache, "tutorialRelearnVisible", nodes.btn_relearnTutorial, (not active) and state.relearnAvailable == true)

  local feedbackVisible = feedbackText ~= ""
    and (feedbackUntil == nil or sampledAt == nil or sampledAt < feedbackUntil)
  if feedbackText ~= "" then
    set_text(self.cache, "tutorialFeedbackText", nodes.label_tutorialFeedback, feedbackText)
  end
  set_visible(self.cache, "tutorialFeedbackVisible", nodes.label_tutorialFeedback, feedbackVisible)
end

function HudTutorialSection:step(now, dt)
  local state = self._state
  if type(state) ~= "table" then
    return
  end
  local active = state.active == true
  if active then
    if is_finite_number(now) and self._protectionEndAt ~= nil then
      self._protectionRemain = max(0.0, self._protectionEndAt - now)
      render_protection(self, self._protectionRemain)
    elseif is_finite_number(dt) and dt > 0.0 then
      self._protectionRemain = max(0.0, self._protectionRemain - dt)
      render_protection(self, self._protectionRemain)
    end
  end

  if self._feedbackText ~= "" then
    local hide = false
    if is_finite_number(now) and self._feedbackUntil ~= nil then
      hide = now >= self._feedbackUntil
    elseif is_finite_number(dt) and dt > 0.0 and self._feedbackRemain ~= nil then
      self._feedbackRemain = max(0.0, self._feedbackRemain - dt)
      hide = self._feedbackRemain <= 0.0
    end
    if hide then
      set_visible(self.cache, "tutorialFeedbackVisible", self.nodes.label_tutorialFeedback, false)
    end
  end
end

function HudTutorialSection:destroy()
  disconnect_all(self.conns)
  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self._handles = {}
  self.conns = {}
  self._state = nil
  self._protectionRemain = 0.0
  self._protectionEndAt = nil
  self._feedbackUntil = nil
  self._feedbackRemain = nil
  self._feedbackText = ""
end

return HudTutorialSection
