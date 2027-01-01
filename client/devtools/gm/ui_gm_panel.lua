local UiStyle       = require("client.ui_kit.api").UiStyle
local UiLayout      = require("client.ui_kit.api").UiLayout
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives
local Config        = require("common.kernel.api").Config
local GmProtocol    = require("common.protocol.api").GmProtocol

local STYLE = UiStyle.STYLE

local AI_TARGET_SHORTCUTS = { 0, 15, 30, 60, 100 }

local UiGmPanel = {}
UiGmPanel.__index = UiGmPanel

local GM_ZORDER = 70
local CLEAR_SAVE_CONFIRM_SECONDS = 3.0
local CLEAR_SAVE_ACTION = GmProtocol.ACTIONS.CLEAR_PERM_SAVE

local TAB_LABELS = {
  self  = "自身",
  items = "道具",
  range = "靶场",
}

local VALID_TABS = {
  self  = true,
  items = true,
  range = true,
}

local TONE_COLORS = {
  primary = { normal = STYLE.PARCHMENT_INSET_COLOR, press = STYLE.WOOD_BEVEL_COLOR,   text = STYLE.TXT_INK_COLOR },
  gold    = { normal = STYLE.BTN_CTA_GOLD_COLOR,    press = STYLE.BTN_CTA_GOLD_PRESS, text = STYLE.TXT_INK_COLOR },
  blue    = { normal = STYLE.BTN_CTA_BLUE_COLOR,    press = STYLE.BTN_CTA_BLUE_PRESS, text = STYLE.TXT_ON_ACCENT_COLOR },
  danger  = { normal = STYLE.REFORGE_CRIMSON_COLOR, press = STYLE.LEADER_RED_COLOR,  text = STYLE.TXT_ON_ACCENT_COLOR },
  neutral = { normal = STYLE.TAB_BG_DEEP_COLOR,     press = STYLE.WOOD_OUTER_COLOR,   text = STYLE.TXT_INK_COLOR },
}

local build_api = EuiPrimitives.build_api
local resolve_resolution = EuiPrimitives.resolve_resolution
local scaled_font = EuiPrimitives.scaled_font
local compact_font = EuiPrimitives.compact_font
local append_conns = EuiPrimitives.append_conns
local disconnect_all = EuiPrimitives.disconnect_all
local set_dirty = EuiPrimitives.set_dirty
local set_dirty_color = EuiPrimitives.set_dirty_color
local set_size = EuiPrimitives.set_size
local set_rect = EuiPrimitives.set_rect
local relayout_label = EuiPrimitives.relayout_label
local relayout_color_btn = EuiPrimitives.relayout_color_btn

local function build_command_payload(item)
  local payload = { action = item.action }
  if type(item.args) == "table" then
    for k, v in pairs(item.args) do
      payload[k] = v
    end
  end
  return payload
end

local disarm_clear_confirm

local function read_panel_clock(self)
  local fn = self.ctx and self.ctx.readServerTime
  if type(fn) ~= "function" then
    return nil
  end
  local ok, value = pcall(fn)
  if ok and type(value) == "number" then
    return value
  end
  return nil
end

local function set_clear_confirm_pending(self, pending)
  self._clearConfirmRemaining = nil
  self._clearConfirmUntil = nil
  local handle = self.nodes and self.nodes.buttons and self.nodes.buttons.clear_perm_save
  if not handle then
    self._clearConfirmPending = false
    return
  end
  if pending == true then
    self._clearConfirmPending = true
    local now = read_panel_clock(self)
    if now then
      self._clearConfirmUntil = now + CLEAR_SAVE_CONFIRM_SECONDS
    else
      self._clearConfirmRemaining = CLEAR_SAVE_CONFIRM_SECONDS
    end
    handle.label.Text = "再点确认清档"
    handle.setColor(STYLE.LEADER_RED_COLOR, STYLE.LEADER_RED_COLOR)
  else
    self._clearConfirmPending = false
    handle.label.Text = self._clearSaveDefaultLabel
    handle.setColor(TONE_COLORS.danger.normal, TONE_COLORS.danger.press)
  end
end

disarm_clear_confirm = function(self)
  if self._clearConfirmPending then
    set_clear_confirm_pending(self, false)
  end
end

local function is_clear_confirm_valid(self)
  if not self._clearConfirmPending then
    return false
  end
  if self._clearConfirmUntil ~= nil then
    local now = read_panel_clock(self)
    return now ~= nil and now <= self._clearConfirmUntil
  end
  return (self._clearConfirmRemaining or 0) > 0
end

local function dispatch_command(self, payload)
  if not (payload and payload.action == CLEAR_SAVE_ACTION) then
    disarm_clear_confirm(self)
  end
  if not self.ctx or type(self.ctx.onCommand) ~= "function" then
    return false
  end
  local ok, res = pcall(self.ctx.onCommand, payload)
  return ok and res ~= false
end

local function handle_action_click(self, item)
  if item.action ~= CLEAR_SAVE_ACTION then
    dispatch_command(self, build_command_payload(item))
    return
  end
  if is_clear_confirm_valid(self) then
    disarm_clear_confirm(self)
    dispatch_command(self, build_command_payload(item))
    return
  end
  set_clear_confirm_pending(self, true)
end

local function compute_uniform_row_metrics(rowW, count, preferredGap)
  local n = math.max(1, count or 1)
  local gap = (n > 1) and math.min(math.max(1, preferredGap or 2), math.floor(rowW / (n * 4))) or 0
  local avail = math.max(n, rowW - gap * (n - 1))
  local itemW = math.max(1, math.floor(avail / n))
  local usedW = itemW * n + gap * (n - 1)
  local startX = math.max(0, (rowW - usedW) * 0.5)
  return itemW, gap, startX
end

local function compute_gm_metrics(layout, tabCount)
  local scale = layout.scale or 1.0
  local gm = layout.gm
  local drawerW = math.max(0, gm.drawerSize.w)
  local drawerH = math.max(0, gm.drawerSize.h)
  local frameThick = math.min(
    math.max(1, math.floor(STYLE.WOOD_FRAME_THICK * scale)),
    math.floor(math.min(drawerW, drawerH) * 0.1)
  )
  local innerW = math.max(0, drawerW - frameThick * 2)
  local innerH = math.max(0, drawerH - frameThick * 2)

  local gapV = (innerH >= 24) and 1 or 0
  local padTotal = 4 * gapV
  local headerH = gm.headerH
  local tabBarH = gm.tabBarH
  local footerH = gm.footerH
  local scrollH = gm.scrollH
  local totalFixed = headerH + tabBarH + footerH
  local usableInnerH = math.max(0, innerH - padTotal)
  if totalFixed + scrollH > usableInnerH and usableInnerH > 0 then
    local availScale = usableInnerH / math.max(1, totalFixed + scrollH)
    headerH = math.floor(headerH * availScale)
    tabBarH = math.floor(tabBarH * availScale)
    footerH = math.floor(footerH * availScale)
    scrollH = math.max(0, usableInnerH - headerH - tabBarH - footerH)
  end

  local headerCenterY = innerH - headerH * 0.5
  local hdrPadX = math.min(math.max(2, math.floor(6 * scale)), math.floor(innerW * 0.05))
  local hdrGapX = math.min(math.max(2, math.floor(4 * scale)), math.floor(innerW * 0.03))
  local maxCloseByH = math.max(1, headerH - 2)
  local closeSize = math.min(maxCloseByH, math.max(12, math.floor(headerH - 4 * scale)), math.max(1, math.floor(innerW * 0.25)))
  local closeRight = innerW - hdrPadX
  local closeLeft = math.max(hdrPadX, closeRight - closeSize)
  local closeX = closeLeft + closeSize * 0.5

  local availTextW = math.max(2, closeLeft - hdrPadX - hdrGapX * 2)
  local titleW = math.max(1, math.floor(availTextW * 0.35))
  local statusW = math.max(1, availTextW - titleW)
  local titleX = hdrPadX + titleW * 0.5
  local statusX = hdrPadX + titleW + hdrGapX + statusW * 0.5

  local sideInset = math.min(math.floor(4 * scale), math.floor(innerW * 0.04))
  local tabsW = math.max(0, innerW - sideInset * 2)
  local tabBarCenterY = innerH - headerH - tabBarH * 0.5 - gapV
  local nTabs = math.max(1, tabCount or 3)
  local tabW, tabGap, tabStartX = compute_uniform_row_metrics(tabsW, nTabs, math.max(2, math.floor(4 * scale)))
  local tabH = math.max(1, math.min(math.max(1, tabBarH - 2), tabBarH - math.min(math.floor(6 * scale), math.floor(tabBarH * 0.25))))
  local accentH = math.min(3, math.max(1, math.floor(tabH * 0.2)))

  local footerCenterY = footerH * 0.5 + gapV
  local resetPadX = math.min(math.floor(6 * scale), math.floor(tabsW * 0.08))
  local resetW = math.max(1, tabsW - resetPadX * 2)
  local resetH = math.max(1, math.min(math.max(1, footerH - 2), footerH - math.min(math.floor(8 * scale), math.floor(footerH * 0.25))))

  local listBottom = footerH + 2 * gapV
  local listTop = math.max(listBottom, innerH - headerH - tabBarH - 2 * gapV)
  local availListH = math.max(0, listTop - listBottom)
  local listH = math.min(scrollH, availListH)
  local listCenterY = listBottom + availListH * 0.5
  local listInset = math.min(math.floor(5 * scale), math.floor(innerW * 0.04))
  local listW = math.max(0, innerW - listInset * 2)
  local rowW = math.max(4, listW - 4)
  local colGap = math.max(3, math.floor(6 * scale))
  local btnH = math.max(18, math.floor(38 * scale))
  local rowH = btnH + math.max(2, math.floor(4 * scale))

  return {
    scale         = scale,
    gm            = gm,
    drawerW       = drawerW,
    drawerH       = drawerH,
    innerW        = innerW,
    innerH        = innerH,
    headerH       = headerH,
    headerCenterY = headerCenterY,
    closeSize     = closeSize,
    closeX        = closeX,
    titleW        = titleW,
    titleX        = titleX,
    statusW       = statusW,
    statusX       = statusX,
    tabsW         = tabsW,
    tabBarH       = tabBarH,
    tabBarCenterY = tabBarCenterY,
    tabW          = tabW,
    tabGap        = tabGap,
    tabStartX     = tabStartX,
    tabH          = tabH,
    accentH       = accentH,
    footerH       = footerH,
    footerCenterY = footerCenterY,
    resetW        = resetW,
    resetH        = resetH,
    listW         = listW,
    listH         = listH,
    listCenterY   = listCenterY,
    itemsMargin   = math.max(3, math.floor(4 * scale)),
    rowW          = rowW,
    colGap        = colGap,
    btnH          = btnH,
    rowH          = rowH,
    fsBody         = scaled_font(STYLE.FONT_BODY, scale, 13),
    fsBadge        = scaled_font(STYLE.FONT_BADGE, scale, 12),
    fsMicro        = scaled_font(STYLE.FONT_MICRO, scale, 11),
    fsHeaderTitle  = compact_font(16, scale, 11),
    fsHeaderStatus = compact_font(13, scale, 10),
  }
end

local function refresh_ai_target_buttons(self)
  if not self.nodes then
    return
  end
  local btns = self.nodes.aiTargetBtns
  if not btns then
    return
  end
  for _, value in ipairs(AI_TARGET_SHORTCUTS) do
    local handle = btns[value]
    if handle then
      local active = (value == self._aiTarget)
      handle.setColor(
        active and STYLE.BTN_CTA_BLUE_COLOR or STYLE.PARCHMENT_INSET_COLOR,
        active and STYLE.BTN_CTA_BLUE_PRESS or STYLE.WOOD_BEVEL_COLOR
      )
      if handle.label then
        handle.label.TextColor = UiStyle.ToColor(
          self.api,
          active and STYLE.TXT_ON_ACCENT_COLOR or STYLE.TXT_INK_COLOR
        )
      end
    end
  end
end

local function build_ai_rows(self, world, parent, rowW, btnH, rowH, colGap, api, fsMicro)
  local nodes = self.nodes
  local aiRow = EuiPrimitives.create_unit(world, "EUILayout", {
    Parent       = parent,
    Name         = "row_gm_aiTargets",
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, rowW, rowH),
    TouchEnabled = false,
  })
  nodes.rows[#nodes.rows + 1] = aiRow
  nodes.aiTargetRow = aiRow
  nodes.aiTargetBtns = {}

  local count = #AI_TARGET_SHORTCUTS
  local itemW, gap, aiStartX = compute_uniform_row_metrics(rowW, count, math.max(3, colGap))
  for idx, value in ipairs(AI_TARGET_SHORTCUTS) do
    local tx = aiStartX + itemW * (idx - 0.5) + gap * (idx - 1)
    local handle = UiStyle.CreateColorBtn(world, {
      parent       = aiRow,
      name         = "btn_gmAiTarget_" .. tostring(value),
      labelName    = "label_gmAiTarget_" .. tostring(value),
      x            = tx,
      y            = rowH * 0.5,
      w            = itemW,
      h            = btnH,
      color        = STYLE.PARCHMENT_INSET_COLOR,
      pressColor   = STYLE.WOOD_BEVEL_COLOR,
      text         = "AI:" .. tostring(value),
      textColor    = STYLE.TXT_INK_COLOR,
      fontSize     = fsMicro,
      touchEnabled = true,
      swallowTouch = true,
      onClick      = function()
        self._aiTarget = value
        refresh_ai_target_buttons(self)
        dispatch_command(self, {
          action = "ai_set_target",
          count  = value,
        })
      end,
    }, api)
    append_conns(self.conns, handle.conns)
    nodes.aiTargetBtns[value] = handle
    nodes["btn_gmAiTarget_" .. tostring(value)] = handle.root
  end

  refresh_ai_target_buttons(self)
end

local function refresh_tabs_and_lists(self)
  if not self.initialized or not self.nodes then
    return
  end
  local activeTab = self._activeTab or "self"
  local api = self.api
  local nodes = self.nodes
  local cache = self.cache

  for _, tabKey in ipairs(self._tabOrder or GmProtocol.TAB_ORDER) do
    local isActive = (tabKey == activeTab)
    local tNode = nodes.tabs[tabKey]
    local tCache = cache.tabs[tabKey]
    if tNode and tCache and tCache.active ~= isActive then
      tCache.active = isActive
      tNode.btn.setColor(
        isActive and STYLE.TAB_BG_RISE_COLOR or STYLE.TAB_BG_DEEP_COLOR,
        STYLE.TAB_BG_RISE_COLOR
      )
      if tNode.btn.label then
        tNode.btn.label.TextColor = UiStyle.ToColor(api, isActive and STYLE.TXT_INK_COLOR or STYLE.TXT_MUTED_COLOR)
      end
      if tNode.accentBar then
        tNode.accentBar.Visible = isActive
      end
    end

    local listNode = nodes.lists[tabKey]
    if listNode then
      set_dirty(cache, "listVis_" .. tabKey, isActive, listNode, "Visible")
    end
  end
end

local function format_hud_summary(hudStats)
  if type(hudStats) ~= "table" then
    return "--"
  end
  local lv = math.floor(tonumber(hudStats.bladeLevel) or (Config.BASE_LEVEL or 0))
  local alive = math.floor(tonumber(hudStats.aliveBladeCount) or 0)
  local cnt = math.floor(tonumber(hudStats.bladeCount) or 0)
  local kills = math.floor(tonumber(hudStats.killCount) or 0)
  local tag = ""
  if hudStats.state == "Dead" then
    tag = " [阵亡]"
  elseif (hudStats.reforgeRemain or 0) > 0 then
    tag = " [重铸]"
  elseif hudStats.isStunned or (hudStats.stunRemain or 0) > 0 then
    tag = " [眩晕]"
  elseif hudStats.isSlowed or (hudStats.slowRemain or 0) > 0 then
    tag = " [减速]"
  elseif hudStats.isInvulnerable or (hudStats.invulnerableRemain or 0) > 0 then
    tag = " [无敌]"
  elseif hudStats.isSpeedBoosted or (hudStats.speedBoostRemain or 0) > 0 then
    tag = " [加速]"
  end
  return string.format("Lv.%d 刀%d/%d 杀%d%s", lv, alive, cnt, kills, tag)
end

function UiGmPanel.new()
  local self = setmetatable({}, UiGmPanel)
  self.initialized = false
  self.ctx = nil
  self.api = nil
  self.layout = nil
  self.nodes = nil
  self.cache = nil
  self._layoutCache = nil
  self.conns = nil
  self._expanded = false
  self._activeTab = "self"
  self._tabOrder = GmProtocol.TAB_ORDER
  self._actionLabelByAction = GmProtocol.ACTION_LABELS
  self._lastHudStats = nil
  self._lastAck = nil
  self._aiTarget = Config.AI_DEFAULT_TARGET_POPULATION or 30
  self._clearConfirmRemaining = nil
  self._clearConfirmUntil = nil
  self._clearConfirmPending = false
  self._lastStepNow = nil
  self._clearSaveDefaultLabel = nil
  return self
end

function UiGmPanel:Init(ctx)
  if self.initialized then
    self:Destroy()
  end

  if type(ctx) ~= "table" or ctx.isStudio ~= true or not ctx.world or not ctx.world.CreateUnit or not ctx.rootNode then
    return false
  end

  local world = ctx.world
  local rootNode = ctx.rootNode
  local api = build_api(ctx)
  local layout = ctx.layout
  if not (type(layout) == "table" and layout.gm and layout.sw and layout.sh) then
    local sw, sh = resolve_resolution(ctx)
    layout = UiLayout.Compute(sw, sh)
  end
  local gm = layout.gm
  local enums = api.Enums

  local tabOrder = GmProtocol.TAB_ORDER
  local panelItems = GmProtocol.PANEL_ITEMS
  local m = compute_gm_metrics(layout, #tabOrder)

  self.ctx = ctx
  self.api = api
  self.layout = layout
  self._tabOrder = tabOrder
  self._expanded = false
  self._activeTab = VALID_TABS[self._activeTab] and self._activeTab or (tabOrder[1] or "self")
  self._actionLabelByAction = GmProtocol.ACTION_LABELS

  self.nodes = {
    tabs       = {},
    lists      = {},
    rows       = {},
    actionRows = {},
    buttons    = {},
  }
  self.cache = {
    tabs = {},
  }
  self._layoutCache = {}
  self.conns = {}

  local hLeft = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Left or nil
  local hRight = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Right or nil

  local toggleHandle = UiStyle.CreateColorBtn(world, {
    parent       = rootNode,
    name         = "btn_gmToggle",
    labelName    = "label_gmToggle",
    x            = gm.toggleCenter.x,
    y            = gm.toggleCenter.y,
    w            = gm.toggleSize.w,
    h            = gm.toggleSize.h,
    color        = STYLE.BTN_CTA_GOLD_COLOR,
    pressColor   = STYLE.BTN_CTA_GOLD_PRESS,
    text         = "GM 面板",
    textColor    = STYLE.TXT_INK_COLOR,
    fontSize     = m.fsBadge,
    visible      = true,
    touchEnabled = true,
    swallowTouch = true,
    zOrder       = GM_ZORDER,
    onClick      = function()
      self:ToggleExpanded()
    end,
  }, api)
  append_conns(self.conns, toggleHandle.conns)
  self.nodes.btn_gmToggle = toggleHandle.root
  self.nodes.label_gmToggle = toggleHandle.label
  self.nodes.toggleBtnHandle = toggleHandle

  local drawer = EuiPrimitives.create_unit(world, "EUIImage", {
    Parent              = rootNode,
    Name                = "panel_gmDrawer",
    Image               = STYLE.ASSET_SOLID,
    Color               = UiStyle.ToColor(api, STYLE.WOOD_OUTER_COLOR),
    StretchArea         = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position            = UiStyle.ToVector2(api, gm.drawerCenter.x, gm.drawerCenter.y),
    Size                = UiStyle.ToVector2(api, m.drawerW, m.drawerH),
    Visible             = false,
    TouchEnabled        = true,
    SwallowTouchEnabled = true,
    LocalZOrder         = GM_ZORDER,
  })
  self.nodes.panel_gmDrawer = drawer

  local drawerInner = EuiPrimitives.create_unit(world, "EUIImage", {
    Parent       = drawer,
    Name         = "panel_gmDrawerInner",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.PARCHMENT_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, m.drawerW * 0.5, m.drawerH * 0.5),
    Size         = UiStyle.ToVector2(api, m.innerW, m.innerH),
    TouchEnabled = false,
  })
  self.nodes.panel_gmDrawerInner = drawerInner

  local closeBtn = UiStyle.CreateColorBtn(world, {
    parent       = drawerInner,
    name         = "btn_gmClose",
    labelName    = "label_gmClose",
    x            = m.closeX,
    y            = m.headerCenterY,
    w            = m.closeSize,
    h            = m.closeSize,
    color        = STYLE.TAB_BG_DEEP_COLOR,
    pressColor   = STYLE.WOOD_OUTER_COLOR,
    text         = "×",
    textColor    = STYLE.TXT_INK_COLOR,
    fontSize     = m.fsBody,
    touchEnabled = true,
    swallowTouch = true,
    onClick      = function()
      self:SetExpanded(false)
    end,
  }, api)
  append_conns(self.conns, closeBtn.conns)
  self.nodes.btn_gmClose = closeBtn.root
  self.nodes.closeBtnHandle = closeBtn

  local labelTitle = UiStyle.CreateLabel(world, {
    parent       = drawerInner,
    name         = "label_gmTitle",
    text         = "GM 调试台",
    x            = m.titleX,
    y            = m.headerCenterY,
    w            = m.titleW,
    h            = m.headerH,
    fontSize     = m.fsHeaderTitle,
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)
  self.nodes.label_gmTitle = labelTitle

  local labelStatus = UiStyle.CreateLabel(world, {
    parent       = drawerInner,
    name         = "label_gmStatus",
    text         = "--",
    x            = m.statusX,
    y            = m.headerCenterY,
    w            = m.statusW,
    h            = m.headerH,
    fontSize     = m.fsHeaderStatus,
    textColor    = STYLE.TXT_MUTED_COLOR,
    hAlign       = hRight,
    touchEnabled = false,
  }, api)
  self.nodes.label_gmStatus = labelStatus

  local panelTabs = EuiPrimitives.create_unit(world, "EUIImage", {
    Parent       = drawerInner,
    Name         = "panel_gmTabs",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.WOOD_OUTER_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, m.innerW * 0.5, m.tabBarCenterY),
    Size         = UiStyle.ToVector2(api, m.tabsW, m.tabBarH),
    TouchEnabled = false,
  })
  self.nodes.panel_gmTabs = panelTabs

  for idx, tabKey in ipairs(tabOrder) do
    local tabX = m.tabStartX + m.tabW * (idx - 0.5) + m.tabGap * (idx - 1)
    local isActive = (tabKey == self._activeTab)
    local btnTab = UiStyle.CreateColorBtn(world, {
      parent       = panelTabs,
      name         = "btn_gmTab_" .. tostring(tabKey),
      labelName    = "label_gmTab_" .. tostring(tabKey),
      x            = tabX,
      y            = m.tabBarH * 0.5,
      w            = m.tabW,
      h            = m.tabH,
      color        = isActive and STYLE.TAB_BG_RISE_COLOR or STYLE.TAB_BG_DEEP_COLOR,
      pressColor   = STYLE.TAB_BG_RISE_COLOR,
      text         = TAB_LABELS[tabKey] or tostring(tabKey),
      textColor    = isActive and STYLE.TXT_INK_COLOR or STYLE.TXT_MUTED_COLOR,
      fontSize     = m.fsMicro,
      touchEnabled = true,
      swallowTouch = true,
      onClick      = function()
        self:SelectTab(tabKey)
      end,
    }, api)
    append_conns(self.conns, btnTab.conns)

    local accentBar = EuiPrimitives.create_unit(world, "EUIImage", {
      Parent       = btnTab.root,
      Name         = "bar_gmTabAccent_" .. tostring(tabKey),
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, STYLE.TAB_ACCENT_BAR_COLOR),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, m.tabW * 0.5, m.tabH - m.accentH * 0.5),
      Size         = UiStyle.ToVector2(api, m.tabW, m.accentH),
      Visible      = isActive,
      TouchEnabled = false,
      LocalZOrder  = 2,
    })

    self.nodes["btn_gmTab_" .. tostring(tabKey)] = btnTab.root
    self.nodes["bar_gmTabAccent_" .. tostring(tabKey)] = accentBar
    self.nodes.tabs[tabKey] = {
      btn       = btnTab,
      accentBar = accentBar,
    }
    self.cache.tabs[tabKey] = { active = isActive }
  end

  local panelFooter = EuiPrimitives.create_unit(world, "EUIImage", {
    Parent       = drawerInner,
    Name         = "panel_gmFooter",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.PARCHMENT_INSET_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, m.innerW * 0.5, m.footerCenterY),
    Size         = UiStyle.ToVector2(api, m.tabsW, m.footerH),
    TouchEnabled = false,
  })
  self.nodes.panel_gmFooter = panelFooter

  local resetBtn = UiStyle.CreateColorBtn(world, {
    parent       = panelFooter,
    name         = "btn_gmResetAll",
    labelName    = "label_gmResetAll",
    x            = m.tabsW * 0.5,
    y            = m.footerH * 0.5,
    w            = m.resetW,
    h            = m.resetH,
    color        = STYLE.REFORGE_CRIMSON_COLOR,
    pressColor   = STYLE.LEADER_RED_COLOR,
    text         = "一键重置战场",
    textColor    = STYLE.TXT_ON_ACCENT_COLOR,
    fontSize     = m.fsBadge,
    touchEnabled = true,
    swallowTouch = true,
    onClick      = function()
      dispatch_command(self, { action = "reset_sandbox" })
    end,
  }, api)
  append_conns(self.conns, resetBtn.conns)
  self.nodes.btn_gmResetAll = resetBtn.root
  self.nodes.resetBtnHandle = resetBtn

  local btnW, actGap, actStartX = compute_uniform_row_metrics(m.rowW, 2, m.colGap)

  local itemsByTab = {}
  for _, tabKey in ipairs(tabOrder) do
    itemsByTab[tabKey] = {}
  end
  for _, item in ipairs(panelItems) do
    local bucket = itemsByTab[item.tab]
    if bucket then
      bucket[#bucket + 1] = item
    end
    if item.action == CLEAR_SAVE_ACTION then
      self._clearSaveDefaultLabel = item.label
    end
  end

  for _, tabKey in ipairs(tabOrder) do
    local isVis = (tabKey == self._activeTab)
    local listDesc = {
      Parent              = drawerInner,
      Name                = "list_gmActions_" .. tostring(tabKey),
      BackgroundImage     = STYLE.ASSET_SOLID,
      BackgroundOpacity   = 0,
      Position            = UiStyle.ToVector2(api, m.innerW * 0.5, m.listCenterY),
      Size                = UiStyle.ToVector2(api, m.listW, m.listH),
      ItemsMargin         = m.itemsMargin,
      BounceEnabled       = true,
      ClippingEnabled     = true,
      ScrollEnabled       = true,
      SwallowTouchEnabled = true,
      Visible             = isVis,
    }
    if enums and enums.EUIScrollDirection then
      listDesc.ScrollDirection = enums.EUIScrollDirection.Vertical
    end
    if enums and enums.EUIListviewGravity then
      listDesc.ListviewGravity = enums.EUIListviewGravity.Left
    end

    local listView = EuiPrimitives.create_unit(world, "EUIListView", listDesc)
    self.nodes["list_gmActions_" .. tostring(tabKey)] = listView
    self.nodes.lists[tabKey] = listView
    self.cache["listVis_" .. tabKey] = isVis

    if tabKey == "range" then
      build_ai_rows(self, world, listView, m.rowW, m.btnH, m.rowH, m.colGap, api, m.fsMicro)
    end

    local tabItems = itemsByTab[tabKey] or {}
    local rowCount = math.ceil(#tabItems / 2)
    for rowIdx = 1, rowCount do
      local rowNode = EuiPrimitives.create_unit(world, "EUILayout", {
        Parent       = listView,
        Name         = string.format("row_gm_%s_%d", tostring(tabKey), rowIdx),
        Position     = UiStyle.ToVector2(api, 0, 0),
        Size         = UiStyle.ToVector2(api, m.rowW, m.rowH),
        TouchEnabled = false,
      })
      self.nodes.rows[#self.nodes.rows + 1] = rowNode
      local rowEntry = { row = rowNode }

      for colIdx = 1, 2 do
        local itemIdx = (rowIdx - 1) * 2 + colIdx
        local item = tabItems[itemIdx]
        if item then
          local tone = TONE_COLORS[item.tone] or TONE_COLORS.primary
          local btnX = actStartX + btnW * (colIdx - 0.5) + actGap * (colIdx - 1)
          local actBtn = UiStyle.CreateColorBtn(world, {
            parent       = rowNode,
            name         = "btn_gmAct_" .. tostring(item.id),
            labelName    = "label_gmAct_" .. tostring(item.id),
            x            = btnX,
            y            = m.rowH * 0.5,
            w            = btnW,
            h            = m.btnH,
            color        = tone.normal,
            pressColor   = tone.press,
            text         = item.label,
            textColor    = tone.text,
            fontSize     = m.fsMicro,
            touchEnabled = true,
            swallowTouch = true,
            onClick      = function()
              handle_action_click(self, item)
            end,
          }, api)
          append_conns(self.conns, actBtn.conns)
          self.nodes["btn_gmAct_" .. tostring(item.id)] = actBtn.root
          self.nodes.buttons[item.id] = actBtn
          if colIdx == 1 then
            rowEntry.left = actBtn
          else
            rowEntry.right = actBtn
          end
        end
      end
      self.nodes.actionRows[#self.nodes.actionRows + 1] = rowEntry
    end
  end

  self.initialized = true
  self.cache.expanded = false
  if self._lastHudStats then
    self:UpdateState(self._lastHudStats)
  end
  return true
end

local function relayout_range_rows(nodes, m, api, layoutCache)
  local rowW, rowH, btnH = m.rowW, m.rowH, m.btnH
  local prefGap = math.max(3, m.colGap)

  if nodes.aiTargetRow then
    set_size(layoutCache, "aiTargetRow_sz", nodes.aiTargetRow, rowW, rowH, api)
    local aCount = #AI_TARGET_SHORTCUTS
    local aW, aGap, aStartX = compute_uniform_row_metrics(rowW, aCount, prefGap)
    local aBtns = nodes.aiTargetBtns
    if aBtns then
      for idx, value in ipairs(AI_TARGET_SHORTCUTS) do
        local tx = aStartX + aW * (idx - 0.5) + aGap * (idx - 1)
        relayout_color_btn(layoutCache, "aiTarget_" .. tostring(value), aBtns[value], tx, rowH * 0.5, aW, btnH, m.fsMicro, api)
      end
    end
  end
end

local function apply_layout_to_nodes(self, layout)
  local nodes = self.nodes
  local api = self.api
  local layoutCache = self._layoutCache
  local tabOrder = self._tabOrder or GmProtocol.TAB_ORDER
  local m = compute_gm_metrics(layout, #tabOrder)
  local gm = m.gm

  relayout_color_btn(
    layoutCache,
    "toggleBtn",
    nodes.toggleBtnHandle,
    gm.toggleCenter.x,
    gm.toggleCenter.y,
    gm.toggleSize.w,
    gm.toggleSize.h,
    m.fsBadge,
    api
  )

  set_rect(layoutCache, "panel_gmDrawer", nodes.panel_gmDrawer, gm.drawerCenter.x, gm.drawerCenter.y, m.drawerW, m.drawerH, api)
  set_rect(layoutCache, "panel_gmDrawerInner", nodes.panel_gmDrawerInner, m.drawerW * 0.5, m.drawerH * 0.5, m.innerW, m.innerH, api)

  relayout_color_btn(layoutCache, "closeBtn", nodes.closeBtnHandle, m.closeX, m.headerCenterY, m.closeSize, m.closeSize, m.fsBody, api)
  relayout_label(layoutCache, "label_gmTitle", nodes.label_gmTitle, m.titleX, m.headerCenterY, m.titleW, m.headerH, m.fsHeaderTitle, api)
  relayout_label(layoutCache, "label_gmStatus", nodes.label_gmStatus, m.statusX, m.headerCenterY, m.statusW, m.headerH, m.fsHeaderStatus, api)

  set_rect(layoutCache, "panel_gmTabs", nodes.panel_gmTabs, m.innerW * 0.5, m.tabBarCenterY, m.tabsW, m.tabBarH, api)
  for idx, tabKey in ipairs(tabOrder) do
    local tNode = nodes.tabs and nodes.tabs[tabKey]
    if tNode then
      local tabX = m.tabStartX + m.tabW * (idx - 0.5) + m.tabGap * (idx - 1)
      relayout_color_btn(layoutCache, "gmTab_" .. tostring(tabKey), tNode.btn, tabX, m.tabBarH * 0.5, m.tabW, m.tabH, m.fsMicro, api)
      set_rect(layoutCache, "gmTabAccent_" .. tostring(tabKey), tNode.accentBar, m.tabW * 0.5, m.tabH - m.accentH * 0.5, m.tabW, m.accentH, api)
    end
  end

  set_rect(layoutCache, "panel_gmFooter", nodes.panel_gmFooter, m.innerW * 0.5, m.footerCenterY, m.tabsW, m.footerH, api)
  relayout_color_btn(layoutCache, "resetBtn", nodes.resetBtnHandle, m.tabsW * 0.5, m.footerH * 0.5, m.resetW, m.resetH, m.fsBadge, api)

  for _, tabKey in ipairs(tabOrder) do
    local listView = nodes.lists and nodes.lists[tabKey]
    if listView then
      set_rect(layoutCache, "list_" .. tostring(tabKey), listView, m.innerW * 0.5, m.listCenterY, m.listW, m.listH, api)
      set_dirty(layoutCache, "listMargin_" .. tostring(tabKey), m.itemsMargin, listView, "ItemsMargin")
    end
  end

  relayout_range_rows(nodes, m, api, layoutCache)

  local btnW, actGap, actStartX = compute_uniform_row_metrics(m.rowW, 2, m.colGap)
  local xLeft = actStartX + btnW * 0.5
  local xRight = actStartX + btnW * 1.5 + actGap
  for idx, entry in ipairs(nodes.actionRows or {}) do
    set_size(layoutCache, "actionRow_" .. idx .. "_sz", entry.row, m.rowW, m.rowH, api)
    relayout_color_btn(layoutCache, "actionRow_" .. idx .. "_L", entry.left, xLeft, m.rowH * 0.5, btnW, m.btnH, m.fsMicro, api)
    relayout_color_btn(layoutCache, "actionRow_" .. idx .. "_R", entry.right, xRight, m.rowH * 0.5, btnW, m.btnH, m.fsMicro, api)
  end

  self.layout = layout
end

function UiGmPanel:ApplyLayout(layoutOrSw, sh)
  if not self.initialized or not self.nodes then
    return false
  end
  local layout
  if type(layoutOrSw) == "table" and layoutOrSw.sw and layoutOrSw.sh and layoutOrSw.gm then
    layout = layoutOrSw
  else
    layout = UiLayout.Compute(layoutOrSw, sh)
  end
  apply_layout_to_nodes(self, layout)
  return true
end

function UiGmPanel:Destroy()
  self._clearConfirmPending = false
  self._clearConfirmRemaining = nil
  self._clearConfirmUntil = nil
  if self.conns then
    disconnect_all(self.conns)
  end
  if self.nodes then
    if self.nodes.btn_gmToggle and self.nodes.btn_gmToggle.RemoveFromParent then
      pcall(self.nodes.btn_gmToggle.RemoveFromParent, self.nodes.btn_gmToggle)
    end
    if self.nodes.panel_gmDrawer and self.nodes.panel_gmDrawer.RemoveFromParent then
      pcall(self.nodes.panel_gmDrawer.RemoveFromParent, self.nodes.panel_gmDrawer)
    end
  end
  self.initialized = false
  self._expanded = false
  self.nodes = nil
  self.cache = nil
  self._layoutCache = nil
  self.conns = nil
  self.ctx = nil
  self.api = nil
  self.layout = nil
end

function UiGmPanel:SetExpanded(expanded)
  local nextExpanded = (expanded == true)
  self._expanded = nextExpanded
  if not self.initialized or not self.nodes then
    disarm_clear_confirm(self)
    return
  end
  if self.cache.expanded ~= nextExpanded then
    self.cache.expanded = nextExpanded
    if self.nodes.btn_gmToggle then
      self.nodes.btn_gmToggle.Visible = not nextExpanded
    end
    if self.nodes.panel_gmDrawer then
      self.nodes.panel_gmDrawer.Visible = nextExpanded
    end
  end
  if not nextExpanded then
    disarm_clear_confirm(self)
  end
end

function UiGmPanel:ToggleExpanded()
  self:SetExpanded(not self._expanded)
  return self._expanded
end

function UiGmPanel:GetExpanded()
  return self._expanded == true
end

function UiGmPanel:SelectTab(tabKey)
  if not VALID_TABS[tabKey] then
    return false
  end
  self._activeTab = tabKey
  disarm_clear_confirm(self)
  refresh_tabs_and_lists(self)
  return true
end

function UiGmPanel:Step(now, dt)
  local prevNow = self._lastStepNow
  self._lastStepNow = (type(now) == "number") and now or nil
  if not self._clearConfirmPending then
    return
  end
  if self._clearConfirmUntil ~= nil then
    if not is_clear_confirm_valid(self) then
      disarm_clear_confirm(self)
    end
    return
  end
  local delta = 0
  if type(now) == "number" and type(prevNow) == "number" and now > prevNow then
    delta = now - prevNow
  elseif type(dt) == "number" and dt > 0 then
    delta = dt
  end
  self._clearConfirmRemaining = (self._clearConfirmRemaining or 0) - delta
  if self._clearConfirmRemaining <= 0 then
    disarm_clear_confirm(self)
  end
end

function UiGmPanel:GetActiveTab()
  return self._activeTab
end

function UiGmPanel:UpdateState(hudStats)
  self._lastHudStats = hudStats
  if not self.initialized or not self.nodes or type(hudStats) ~= "table" then
    return
  end
  local txt = format_hud_summary(hudStats)
  local isDead = (hudStats.state == "Dead")
  local color = isDead and STYLE.REFORGE_CRIMSON_COLOR or STYLE.TXT_MUTED_COLOR
  local colorTag = isDead and "dead" or "muted"
  set_dirty(self.cache, "statusText", txt, self.nodes.label_gmStatus, "Text")
  set_dirty_color(self.cache, "statusColor", color, colorTag, self.nodes.label_gmStatus, "TextColor", self.api)
end

function UiGmPanel:OnAck(ackPayload)
  if not GmProtocol.is_ack(ackPayload) then
    return
  end
  self._lastAck = ackPayload
  local syncAiTarget = (ackPayload.ok == true)
    and (ackPayload.action == "ai_set_target" or ackPayload.action == "ai_clear_bots")
    and ackPayload.target ~= nil
  if syncAiTarget then
    self._aiTarget = ackPayload.target
  end
  if not self.initialized or not self.nodes then
    return
  end
  if syncAiTarget then
    refresh_ai_target_buttons(self)
  end
  local txt
  local color
  local colorTag
  if ackPayload.ok == false then
    local reasonLabel = GmProtocol.format_ack_error(ackPayload.reason)
    txt = "失败: " .. reasonLabel
    color = STYLE.REFORGE_CRIMSON_COLOR
    colorTag = "err"
  else
    local actLabel = self._actionLabelByAction[ackPayload.action] or tostring(ackPayload.action or "完成")
    if ackPayload.action == "ai_set_target" and ackPayload.target ~= nil then
      txt = string.format("AI 目标人数: %d", ackPayload.target)
    else
      txt = "已执行: " .. actLabel
    end
    color = STYLE.CAP_GREEN_COLOR
    colorTag = "ok"
  end
  set_dirty(self.cache, "statusText", txt, self.nodes.label_gmStatus, "Text")
  set_dirty_color(self.cache, "statusColor", color, colorTag, self.nodes.label_gmStatus, "TextColor", self.api)
end

return UiGmPanel
