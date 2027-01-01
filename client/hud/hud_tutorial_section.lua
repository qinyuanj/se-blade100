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
local set_position = EuiPrimitives.set_position
local set_rotation = EuiPrimitives.set_rotation
local set_size = EuiPrimitives.set_size
local relayout_label = EuiPrimitives.relayout_label
local relayout_color_btn = EuiPrimitives.relayout_color_btn

local min = math.min
local sqrt = math.sqrt
local atan = math.atan
local deg = math.deg

local TUTORIAL_BANNER_BG = { 20, 45, 82, 236 }
local TUTORIAL_BORDER_BLUE = { 85, 206, 255, 255 }
local TUTORIAL_TEXT = { 244, 252, 255, 255 }
local TUTORIAL_FEEDBACK = { 255, 211, 78, 255 }
local TUTORIAL_BTN_PRESS = { 20, 70, 125, 255 }
local TUTORIAL_TARGET_HIGHLIGHT = { 255, 211, 78, 190 }
local COMBAT_STEP = "combat"
local COMBAT_ENGAGE_HINT = "保护结束，开始交战！"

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
  self._target = nil
  self._sw = nil
  self._sh = nil
  self._scale = 1.0
  self._highlightSize = 78.0
  self._arrowSize = 38.0
  self._getLocalPosition = nil
  self._projectWorldToUi = nil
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
  self._target = nil
  self._sw = nil
  self._sh = nil
  self._scale = 1.0
  self._highlightSize = 78.0
  self._arrowSize = 38.0
  self._getLocalPosition = opts.getLocalPosition
  self._projectWorldToUi = opts.projectWorldToUi
  self._api = api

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

  local highlightSize = tutorial.targetHighlightSize or max(1, 78 * scale)
  local iconSize = tutorial.targetIconSize or max(1, 44 * scale)
  local arrowSize = tutorial.targetArrowSize or max(1, 38 * scale)
  local panelTutorialTargetHighlight = UiStyle.CreateImage(world, {
    parent       = parent,
    name         = "panel_tutorialTargetHighlight",
    image        = STYLE.ASSET_SOLID,
    color        = TUTORIAL_TARGET_HIGHLIGHT,
    stretchArea  = STYLE.SA_PANEL,
    x            = layout.sw * 0.5,
    y            = layout.sh * 0.5,
    w            = highlightSize,
    h            = highlightSize,
    opacity      = 0.65,
    visible      = false,
    touchEnabled = false,
    zOrder       = 17,
  }, api)
  local labelTutorialTargetIcon = UiStyle.CreateLabel(world, {
    parent       = parent,
    name         = "label_tutorialTargetIcon",
    text         = "刀",
    x            = layout.sw * 0.5,
    y            = layout.sh * 0.5,
    w            = iconSize,
    h            = iconSize,
    fontSize     = scale_font(STYLE.FONT_BADGE, scale),
    textColor    = TUTORIAL_TEXT,
    hAlign       = hAlignCenter,
    visible      = false,
    touchEnabled = false,
    zOrder       = 18,
  }, api)
  local imgTutorialArrow = UiStyle.CreateImage(world, {
    parent       = parent,
    name         = "img_tutorialArrow",
    image        = STYLE.ASSET_ARROW,
    color        = TUTORIAL_FEEDBACK,
    x            = layout.sw * 0.5,
    y            = layout.sh * 0.5,
    w            = arrowSize,
    h            = arrowSize,
    rotation     = 0,
    opacity      = 0.95,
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
  self.nodes.panel_tutorialTargetHighlight = panelTutorialTargetHighlight
  self.nodes.img_tutorialTargetHighlight = panelTutorialTargetHighlight
  self.nodes.label_tutorialTargetIcon = labelTutorialTargetIcon
  self.nodes.label_tutorialBladeIcon = labelTutorialTargetIcon
  self.nodes.img_tutorialArrow = imgTutorialArrow
  self.nodes.img_tutorialTargetArrow = imgTutorialArrow
  self.cache.tutorialBannerVisible = false
  self.cache.tutorialProtectionVisible = false
  self.cache.tutorialFeedbackVisible = false
  self.cache.tutorialSkipVisible = false
  self.cache.tutorialRelearnVisible = false
  self.cache.tutorialTargetVisible = false
  self.cache.tutorialTargetIconVisible = false
  self.cache.tutorialArrowVisible = false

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

  local highlightSize = tutorial.targetHighlightSize or max(1, 78 * scale)
  local iconSize = tutorial.targetIconSize or max(1, 44 * scale)
  local arrowSize = tutorial.targetArrowSize or max(1, 38 * scale)
  self._sw = layout.sw
  self._sh = layout.sh
  self._scale = scale
  self._highlightSize = highlightSize
  self._arrowSize = arrowSize
  self._api = api
  set_size(layoutCache, "panel_tutorialTargetHighlight", nodes.panel_tutorialTargetHighlight, highlightSize, highlightSize, api)
  set_size(layoutCache, "label_tutorialTargetIcon", nodes.label_tutorialTargetIcon, iconSize, iconSize, api)
  set_size(layoutCache, "img_tutorialArrow", nodes.img_tutorialArrow, arrowSize, arrowSize, api)
  self:_update_target_visuals(api)
end

local function safe_project(self, x, y, z)
  if type(self._projectWorldToUi) ~= "function" then
    return nil, nil, nil
  end
  local ok, ux, uy, _, visible = pcall(self._projectWorldToUi, x, y, z)
  if not ok or not is_finite_number(ux) or not is_finite_number(uy) then
    return nil, nil, nil
  end
  return ux, uy, visible ~= false
end

local function local_position(self)
  if type(self._getLocalPosition) ~= "function" then
    return nil, nil, nil
  end
  local ok, x, y, z = pcall(self._getLocalPosition)
  if not ok or not is_finite_number(x) or not is_finite_number(z) then
    return nil, nil, nil
  end
  return x, is_finite_number(y) and y or 0.0, z
end

function HudTutorialSection:_update_target_visuals(api)
  local nodes = self.nodes
  local target = self._target
  local sw = self._sw
  local sh = self._sh
  if type(target) ~= "table" or not is_finite_number(sw) or not is_finite_number(sh) then
    return
  end
  local resolvedApi = api or self._api
  local cache = self._layoutCache

  local tx = to_finite(target.x, nil)
  local ty = to_finite(target.y, 0.0)
  local tz = to_finite(target.z, nil)
  local lx, ly, lz = local_position(self)
  local dx, dz
  if lx ~= nil and lz ~= nil and tx ~= nil and tz ~= nil then
    dx, dz = tx - lx, tz - lz
  else
    dx = to_finite(target.dx, 0.0)
    dz = to_finite(target.dz, 0.0)
  end
  local dist = sqrt(dx * dx + dz * dz)

  local ptx, pty, targetOnScreen
  if tx ~= nil and tz ~= nil then
    local lift = (target.kind == "drop") and 0.8 or 1.2
    ptx, pty, targetOnScreen = safe_project(self, tx, ty + lift, tz)
  end
  local plx, ply
  if lx ~= nil and lz ~= nil then
    plx, ply = safe_project(self, lx, ly, lz)
  end

  local svx, svy
  if ptx ~= nil and pty ~= nil and plx ~= nil and ply ~= nil then
    svx, svy = ptx - plx, pty - ply
  end
  if svx == nil or svy == nil or (math.abs(svx) < 1e-3 and math.abs(svy) < 1e-3) then
    if dist > 1e-6 then
      svx, svy = dx / dist, -dz / dist
    else
      svx, svy = 0.0, 1.0
    end
  end
  local slen = sqrt(svx * svx + svy * svy)
  if slen > 1e-9 then
    svx, svy = svx / slen, svy / slen
  end

  local centerX, centerY = sw * 0.5, sh * 0.5
  local margin = max(24.0 * self._scale, 18.0)
  local ringRadius = max(54.0 * self._scale, min(sw, sh) * 0.15)
  local arrowX = centerX + svx * ringRadius
  local arrowY = centerY + svy * ringRadius
  arrowX = min(sw - margin, max(margin, arrowX))
  arrowY = min(sh - margin, max(margin, arrowY))
  local rotation = deg(atan(-svy, svx))
  if not is_finite_number(rotation) then
    rotation = 0.0
  end
  set_position(cache, "tutorialArrowPos", nodes.img_tutorialArrow, arrowX, arrowY, resolvedApi, 0.5)
  set_rotation(cache, "tutorialArrowRot", nodes.img_tutorialArrow, rotation)

  local showOnScreen = (ptx ~= nil and pty ~= nil and targetOnScreen == true)
  local fallback = (ptx == nil and type(self._projectWorldToUi) ~= "function")
  local showMarker = showOnScreen or fallback
  local markerX, markerY = centerX, centerY
  if showOnScreen then
    markerX, markerY = ptx, pty
  elseif fallback then
    markerX = centerX + svx * ringRadius
    markerY = centerY + svy * ringRadius
  end
  set_visible(self.cache, "tutorialTargetVisible", nodes.panel_tutorialTargetHighlight, showMarker)
  set_visible(self.cache, "tutorialTargetIconVisible", nodes.label_tutorialTargetIcon, showMarker)
  if showMarker then
    set_position(cache, "tutorialTargetPos", nodes.panel_tutorialTargetHighlight, markerX, markerY, resolvedApi, 0.5)
    set_position(cache, "label_tutorialTargetIconPos", nodes.label_tutorialTargetIcon, markerX, markerY, resolvedApi, 0.5)
  end
end

local function render_protection(self, remain)
  local seconds = ceil(max(0.0, to_finite(remain, 0.0)) - 1e-9)
  if seconds < 0 then
    seconds = 0
  end
  if self._lastProtectionSeconds == seconds and self.cache.tutorialProtectionText ~= nil then
    return
  end
  self._lastProtectionSeconds = seconds
  local text = (seconds <= 0) and "新手保护已结束" or ("新手保护 " .. tostring(seconds) .. " 秒")
  set_text(self.cache, "tutorialProtectionText", self.nodes.label_tutorialProtection, text)
end

function HudTutorialSection:update(state, now)
  local nodes = self.nodes
  if type(state) ~= "table" then
    self._state = nil
    self._lastProtectionSeconds = nil
    self._protectionEndAt = nil
    self._feedbackUntil = nil
    self._feedbackRemain = nil
    self._feedbackText = ""
    self._target = nil
    set_visible(self.cache, "tutorialBannerVisible", nodes.panel_tutorialBanner, false)
    set_visible(self.cache, "tutorialProtectionVisible", nodes.panel_tutorialProtection, false)
    set_visible(self.cache, "tutorialFeedbackVisible", nodes.label_tutorialFeedback, false)
    set_visible(self.cache, "tutorialSkipVisible", nodes.btn_skipTutorial, false)
    set_visible(self.cache, "tutorialRelearnVisible", nodes.btn_relearnTutorial, false)
    set_visible(self.cache, "tutorialTargetVisible", nodes.panel_tutorialTargetHighlight, false)
    set_visible(self.cache, "tutorialTargetIconVisible", nodes.label_tutorialTargetIcon, false)
    set_visible(self.cache, "tutorialArrowVisible", nodes.img_tutorialArrow, false)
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
    local showProtection = remain > 0.0 and state.hintOnly ~= true
    set_visible(self.cache, "tutorialProtectionVisible", nodes.panel_tutorialProtection, showProtection)
    if showProtection then
      render_protection(self, remain)
    end
  else
    set_visible(self.cache, "tutorialProtectionVisible", nodes.panel_tutorialProtection, false)
  end

  set_visible(self.cache, "tutorialSkipVisible", nodes.btn_skipTutorial, active and state.canSkip == true)
  set_visible(self.cache, "tutorialRelearnVisible", nodes.btn_relearnTutorial, (not active) and state.relearnAvailable == true)

  local target = (active and type(state.target) == "table") and state.target or nil
  self._target = target
  set_visible(self.cache, "tutorialArrowVisible", nodes.img_tutorialArrow, target ~= nil)
  if target == nil then
    set_visible(self.cache, "tutorialTargetVisible", nodes.panel_tutorialTargetHighlight, false)
    set_visible(self.cache, "tutorialTargetIconVisible", nodes.label_tutorialTargetIcon, false)
  else
    set_visible(self.cache, "tutorialTargetVisible", nodes.panel_tutorialTargetHighlight, true)
    set_visible(self.cache, "tutorialTargetIconVisible", nodes.label_tutorialTargetIcon, true)
    self:_update_target_visuals(self._api)
  end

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
    local protectionPanel = self.nodes.panel_tutorialProtection
    local showProtection = true
    if is_finite_number(now) and self._protectionEndAt ~= nil then
      self._protectionRemain = max(0.0, self._protectionEndAt - now)
    elseif is_finite_number(dt) and dt > 0.0 then
      self._protectionRemain = max(0.0, self._protectionRemain - dt)
    else
      showProtection = self._protectionRemain > 0.0
    end
    showProtection = showProtection and self._protectionRemain > 1e-9
    set_visible(self.cache, "tutorialProtectionVisible", protectionPanel, showProtection)
    if showProtection then
      render_protection(self, self._protectionRemain)
    elseif state.step == COMBAT_STEP and state.hintOnly ~= true then
      set_text(self.cache, "tutorialHintText", self.nodes.label_tutorialHint, COMBAT_ENGAGE_HINT)
    end
    if self._target ~= nil then
      self:_update_target_visuals(self._api)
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
  self._target = nil
  self._sw = nil
  self._sh = nil
  self._getLocalPosition = nil
  self._projectWorldToUi = nil
  self._api = nil
end

return HudTutorialSection
