local UiStyle       = require("client.ui_kit.api").UiStyle
local UiLayout      = require("client.ui_kit.api").UiLayout
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives
local Config        = require("common.kernel.api").Config
local GmProtocol    = require("common.protocol.api").GmProtocol

local STYLE = UiStyle.STYLE

local BATCH_MIN = Config.GM_BATCH_MIN
local BATCH_MAX = Config.GM_BATCH_MAX
local BATCH_STEP = Config.GM_BATCH_STEP
local BATCH_PRESET_ORDER = Config.GM_BATCH_PRESET_ORDER
local BATCH_PRESET_LABELS = Config.GM_BATCH_PRESET_LABELS
local BATCH_COUNT_SHORTCUTS = { 10, 30, 50, 100 }
local AI_TARGET_SHORTCUTS = { 0, 15, 30, 60, 100 }

local UiGmPanel = {}
UiGmPanel.__index = UiGmPanel

local GM_ZORDER = 70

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
  warn    = { normal = STYLE.STUN_AMBER_COLOR,      press = STYLE.BTN_CTA_GOLD_PRESS, text = STYLE.TXT_INK_COLOR },
  danger  = { normal = STYLE.REFORGE_CRIMSON_COLOR, press = STYLE.LEADER_RED_COLOR,  text = STYLE.TXT_ON_ACCENT_COLOR },
  neutral = { normal = STYLE.TAB_BG_DEEP_COLOR,     press = STYLE.WOOD_OUTER_COLOR,   text = STYLE.TXT_INK_COLOR },
}

local build_api = EuiPrimitives.build_api
local resolve_resolution = EuiPrimitives.resolve_resolution
local scaled_font = EuiPrimitives.scaled_font
local append_conns = EuiPrimitives.append_conns
local disconnect_all = EuiPrimitives.disconnect_all
local set_dirty = EuiPrimitives.set_dirty
local set_dirty_color = EuiPrimitives.set_dirty_color

local function build_command_payload(item)
  local payload = { action = item.action }
  if type(item.args) == "table" then
    for k, v in pairs(item.args) do
      payload[k] = v
    end
  end
  return payload
end

local function dispatch_command(self, payload)
  if not self.ctx or type(self.ctx.onCommand) ~= "function" then
    return false
  end
  local ok, res = pcall(self.ctx.onCommand, payload)
  return ok and res ~= false
end

local function clamp_batch_count(value)
  local v = math.floor(tonumber(value) or 10)
  if v < BATCH_MIN then
    return BATCH_MIN
  end
  if v > BATCH_MAX then
    return BATCH_MAX
  end
  return v
end

local function refresh_batch_count_label(self)
  if not self.nodes then
    return
  end
  local txt = tostring(self._batchCount)
  if self.cache.batchCount == txt then
    return
  end
  self.cache.batchCount = txt
  local node = self.nodes.label_gmBatchCount
  if node then
    node.Text = txt
  end
end

local function refresh_batch_preset_buttons(self)
  if not self.nodes then
    return
  end
  local btns = self.nodes.batchPresetBtns
  if not btns then
    return
  end
  for _, key in ipairs(BATCH_PRESET_ORDER) do
    local handle = btns[key]
    if handle then
      local active = (key == self._batchPreset)
      handle.setColor(
        active and STYLE.BTN_CTA_GOLD_COLOR or STYLE.PARCHMENT_INSET_COLOR,
        active and STYLE.BTN_CTA_GOLD_PRESS or STYLE.WOOD_BEVEL_COLOR
      )
      if handle.label then
        handle.label.TextColor = UiStyle.ToColor(
          self.api,
          active and STYLE.TXT_INK_COLOR or STYLE.TXT_MUTED_COLOR
        )
      end
    end
  end
end

local function update_color_btn_rect(btn, x, y, w, h, fontSize, api)
  if not btn then
    return
  end
  if btn.root then
    btn.root.Position = UiStyle.ToVector2(api, x, y)
    btn.root.Size = UiStyle.ToVector2(api, w, h)
  end
  if btn.label then
    btn.label.Position = UiStyle.ToVector2(api, w * 0.5, h * 0.5)
    btn.label.Size = UiStyle.ToVector2(api, w, h)
    if fontSize then
      btn.label.FontSize = fontSize
    end
  end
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

local function compute_step_row_metrics(rowW, preferredGap)
  local gap = math.min(math.max(1, preferredGap or 3), math.floor(rowW * 0.03))
  local avail = math.max(4, rowW - gap * 3)
  local minusW = math.max(1, math.floor(avail * 0.17))
  local countW = math.max(1, math.floor(avail * 0.22))
  local plusW = minusW
  local spawnW = math.max(1, avail - minusW - countW - plusW)
  local usedW = minusW + countW + plusW + spawnW + gap * 3
  local startX = math.max(0, (rowW - usedW) * 0.5)
  local xMinus = startX + minusW * 0.5
  local xCount = startX + minusW + gap + countW * 0.5
  local xPlus = startX + minusW + gap + countW + gap + plusW * 0.5
  local xSpawn = startX + minusW + gap + countW + gap + plusW + gap + spawnW * 0.5
  return {
    minusW = minusW,
    countW = countW,
    plusW  = plusW,
    spawnW = spawnW,
    xMinus = xMinus,
    xCount = xCount,
    xPlus  = xPlus,
    xSpawn = xSpawn,
  }
end

local function compact_font(basePx, scale, minPx)
  return math.max(minPx or 10, math.floor(basePx * (scale or 1.0) + 0.5))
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

local function create_batch_btn(self, world, parent, api, spec)
  local handle = UiStyle.CreateColorBtn(world, {
    parent       = parent,
    name         = spec.name,
    labelName    = spec.labelName,
    x            = spec.x,
    y            = spec.y,
    w            = spec.w,
    h            = spec.h,
    color        = spec.color,
    pressColor   = spec.pressColor,
    text         = spec.text,
    textColor    = STYLE.TXT_INK_COLOR,
    fontSize     = spec.fontSize,
    touchEnabled = true,
    swallowTouch = true,
    onClick      = spec.onClick,
  }, api)
  append_conns(self.conns, handle.conns)
  return handle
end

local function build_batch_rows(self, world, parent, rowW, btnH, rowH, colGap, api, fsMicro)
  local nodes = self.nodes

  local presetRow = world:CreateUnit("EUILayout", {
    Parent       = parent,
    Name         = "row_gm_batchPresets",
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, rowW, rowH),
    TouchEnabled = false,
  })
  nodes.rows[#nodes.rows + 1] = presetRow
  nodes.batchPresetRow = presetRow
  nodes.batchPresetBtns = {}

  local presetCount = math.max(1, #BATCH_PRESET_ORDER)
  local presetW, presetGap, presetStartX = compute_uniform_row_metrics(rowW, presetCount, math.max(3, colGap))
  for idx, key in ipairs(BATCH_PRESET_ORDER) do
    local px = presetStartX + presetW * (idx - 0.5) + presetGap * (idx - 1)
    local handle = create_batch_btn(self, world, presetRow, api, {
      name      = "btn_gmBatchPreset_" .. tostring(key),
      labelName = "label_gmBatchPreset_" .. tostring(key),
      x         = px,
      y         = rowH * 0.5,
      w         = presetW,
      h         = btnH,
      color     = STYLE.PARCHMENT_INSET_COLOR,
      pressColor = STYLE.WOOD_BEVEL_COLOR,
      text      = BATCH_PRESET_LABELS[key] or tostring(key),
      fontSize  = fsMicro,
      onClick   = function()
        self._batchPreset = key
        refresh_batch_preset_buttons(self)
      end,
    })
    nodes.batchPresetBtns[key] = handle
    nodes["btn_gmBatchPreset_" .. tostring(key)] = handle.root
  end

  local stepRow = world:CreateUnit("EUILayout", {
    Parent       = parent,
    Name         = "row_gm_batchStep",
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, rowW, rowH),
    TouchEnabled = false,
  })
  nodes.rows[#nodes.rows + 1] = stepRow
  nodes.batchStepRow = stepRow

  local sm = compute_step_row_metrics(rowW, colGap)
  local minusBtn = create_batch_btn(self, world, stepRow, api, {
    name      = "btn_gmBatchMinus",
    labelName = "label_gmBatchMinus",
    x         = sm.xMinus,
    y         = rowH * 0.5,
    w         = sm.minusW,
    h         = btnH,
    color     = STYLE.TAB_BG_DEEP_COLOR,
    pressColor = STYLE.WOOD_OUTER_COLOR,
    text      = "-" .. tostring(BATCH_STEP),
    fontSize  = fsMicro,
    onClick   = function()
      self._batchCount = clamp_batch_count(self._batchCount - BATCH_STEP)
      refresh_batch_count_label(self)
    end,
  })
  nodes.btn_gmBatchMinus = minusBtn.root
  nodes.batchMinusHandle = minusBtn

  local countLabel = UiStyle.CreateLabel(world, {
    parent       = stepRow,
    name         = "label_gmBatchCount",
    text         = tostring(self._batchCount),
    x            = sm.xCount,
    y            = rowH * 0.5,
    w            = sm.countW,
    h            = btnH,
    fontSize     = fsMicro,
    textColor    = STYLE.TXT_INK_COLOR,
    touchEnabled = false,
  }, api)
  nodes.label_gmBatchCount = countLabel

  local plusBtn = create_batch_btn(self, world, stepRow, api, {
    name      = "btn_gmBatchPlus",
    labelName = "label_gmBatchPlus",
    x         = sm.xPlus,
    y         = rowH * 0.5,
    w         = sm.plusW,
    h         = btnH,
    color     = STYLE.TAB_BG_DEEP_COLOR,
    pressColor = STYLE.WOOD_OUTER_COLOR,
    text      = "+" .. tostring(BATCH_STEP),
    fontSize  = fsMicro,
    onClick   = function()
      self._batchCount = clamp_batch_count(self._batchCount + BATCH_STEP)
      refresh_batch_count_label(self)
    end,
  })
  nodes.btn_gmBatchPlus = plusBtn.root
  nodes.batchPlusHandle = plusBtn

  local spawnBtn = create_batch_btn(self, world, stepRow, api, {
    name      = "btn_gmBatchSpawn",
    labelName = "label_gmBatchSpawn",
    x         = sm.xSpawn,
    y         = rowH * 0.5,
    w         = sm.spawnW,
    h         = btnH,
    color     = STYLE.BTN_CTA_GOLD_COLOR,
    pressColor = STYLE.BTN_CTA_GOLD_PRESS,
    text      = "批量铺",
    fontSize  = fsMicro,
    onClick   = function()
      dispatch_command(self, {
        action = "spawn_dummy_batch",
        preset = self._batchPreset,
        count  = self._batchCount,
      })
    end,
  })
  nodes.btn_gmBatchSpawn = spawnBtn.root
  nodes.batchSpawnHandle = spawnBtn

  local shortcutRow = world:CreateUnit("EUILayout", {
    Parent       = parent,
    Name         = "row_gm_batchShortcuts",
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, rowW, rowH),
    TouchEnabled = false,
  })
  nodes.rows[#nodes.rows + 1] = shortcutRow
  nodes.batchShortcutRow = shortcutRow
  nodes.batchShortcutBtns = {}

  local shortcutCount = #BATCH_COUNT_SHORTCUTS
  local shortcutW, shortcutGap, shortcutStartX = compute_uniform_row_metrics(rowW, shortcutCount, math.max(3, colGap))
  for idx, value in ipairs(BATCH_COUNT_SHORTCUTS) do
    local sx = shortcutStartX + shortcutW * (idx - 0.5) + shortcutGap * (idx - 1)
    local handle = create_batch_btn(self, world, shortcutRow, api, {
      name      = "btn_gmBatchCount_" .. tostring(value),
      labelName = "label_gmBatchCount_" .. tostring(value),
      x         = sx,
      y         = rowH * 0.5,
      w         = shortcutW,
      h         = btnH,
      color     = STYLE.PARCHMENT_INSET_COLOR,
      pressColor = STYLE.WOOD_BEVEL_COLOR,
      text      = tostring(value),
      fontSize  = fsMicro,
      onClick   = function()
        self._batchCount = clamp_batch_count(value)
        refresh_batch_count_label(self)
      end,
    })
    nodes.batchShortcutBtns[idx] = handle
    nodes["btn_gmBatchCount_" .. tostring(value)] = handle.root
  end

  refresh_batch_preset_buttons(self)
  refresh_batch_count_label(self)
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
  local aiRow = world:CreateUnit("EUILayout", {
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
    local handle = create_batch_btn(self, world, aiRow, api, {
      name       = "btn_gmAiTarget_" .. tostring(value),
      labelName  = "label_gmAiTarget_" .. tostring(value),
      x          = tx,
      y          = rowH * 0.5,
      w          = itemW,
      h          = btnH,
      color      = STYLE.PARCHMENT_INSET_COLOR,
      pressColor = STYLE.WOOD_BEVEL_COLOR,
      text       = "AI:" .. tostring(value),
      fontSize   = fsMicro,
      onClick    = function()
        self._aiTarget = value
        refresh_ai_target_buttons(self)
        dispatch_command(self, {
          action = "ai_set_target",
          count  = value,
        })
      end,
    })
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
  local lv = math.floor(tonumber(hudStats.bladeLevel) or 1)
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
  self.conns = nil
  self._expanded = false
  self._activeTab = "self"
  self._tabOrder = GmProtocol.TAB_ORDER
  self._actionLabelByAction = GmProtocol.ACTION_LABELS
  self._lastHudStats = nil
  self._lastAck = nil
  self._batchPreset = "normal"
  self._batchCount = 10
  self._aiTarget = Config.AI_DEFAULT_TARGET_POPULATION or 30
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
  local sw, sh = resolve_resolution(ctx)
  local layout = UiLayout.Compute(sw, sh)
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

  local drawer = world:CreateUnit("EUIImage", {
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

  local drawerInner = world:CreateUnit("EUIImage", {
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

  local panelTabs = world:CreateUnit("EUIImage", {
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

    local accentBar = world:CreateUnit("EUIImage", {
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

  local panelFooter = world:CreateUnit("EUIImage", {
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

    local listView = world:CreateUnit("EUIListView", listDesc)
    self.nodes["list_gmActions_" .. tostring(tabKey)] = listView
    self.nodes.lists[tabKey] = listView
    self.cache["listVis_" .. tabKey] = isVis

    if tabKey == "range" then
      build_batch_rows(self, world, listView, m.rowW, m.btnH, m.rowH, m.colGap, api, m.fsMicro)
      build_ai_rows(self, world, listView, m.rowW, m.btnH, m.rowH, m.colGap, api, m.fsMicro)
    end

    local tabItems = itemsByTab[tabKey] or {}
    local rowCount = math.ceil(#tabItems / 2)
    for rowIdx = 1, rowCount do
      local rowNode = world:CreateUnit("EUILayout", {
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
              dispatch_command(self, build_command_payload(item))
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

local function relayout_range_rows(nodes, m, api)
  local rowW, rowH, btnH = m.rowW, m.rowH, m.btnH
  local prefGap = math.max(3, m.colGap)

  if nodes.batchPresetRow then
    nodes.batchPresetRow.Size = UiStyle.ToVector2(api, rowW, rowH)
    local presetCount = math.max(1, #BATCH_PRESET_ORDER)
    local presetW, presetGap, presetStartX = compute_uniform_row_metrics(rowW, presetCount, prefGap)
    local btns = nodes.batchPresetBtns
    if btns then
      for idx, key in ipairs(BATCH_PRESET_ORDER) do
        local px = presetStartX + presetW * (idx - 0.5) + presetGap * (idx - 1)
        update_color_btn_rect(btns[key], px, rowH * 0.5, presetW, btnH, m.fsMicro, api)
      end
    end
  end

  if nodes.batchStepRow then
    nodes.batchStepRow.Size = UiStyle.ToVector2(api, rowW, rowH)
    local sm = compute_step_row_metrics(rowW, m.colGap)
    update_color_btn_rect(nodes.batchMinusHandle, sm.xMinus, rowH * 0.5, sm.minusW, btnH, m.fsMicro, api)
    if nodes.label_gmBatchCount then
      nodes.label_gmBatchCount.Position = UiStyle.ToVector2(api, sm.xCount, rowH * 0.5)
      nodes.label_gmBatchCount.Size = UiStyle.ToVector2(api, sm.countW, btnH)
      nodes.label_gmBatchCount.FontSize = m.fsMicro
    end
    update_color_btn_rect(nodes.batchPlusHandle, sm.xPlus, rowH * 0.5, sm.plusW, btnH, m.fsMicro, api)
    update_color_btn_rect(nodes.batchSpawnHandle, sm.xSpawn, rowH * 0.5, sm.spawnW, btnH, m.fsMicro, api)
  end

  if nodes.batchShortcutRow then
    nodes.batchShortcutRow.Size = UiStyle.ToVector2(api, rowW, rowH)
    local sCount = #BATCH_COUNT_SHORTCUTS
    local sW, sGap, sStartX = compute_uniform_row_metrics(rowW, sCount, prefGap)
    local sBtns = nodes.batchShortcutBtns
    if sBtns then
      for idx = 1, sCount do
        local sx = sStartX + sW * (idx - 0.5) + sGap * (idx - 1)
        update_color_btn_rect(sBtns[idx], sx, rowH * 0.5, sW, btnH, m.fsMicro, api)
      end
    end
  end

  if nodes.aiTargetRow then
    nodes.aiTargetRow.Size = UiStyle.ToVector2(api, rowW, rowH)
    local aCount = #AI_TARGET_SHORTCUTS
    local aW, aGap, aStartX = compute_uniform_row_metrics(rowW, aCount, prefGap)
    local aBtns = nodes.aiTargetBtns
    if aBtns then
      for idx, value in ipairs(AI_TARGET_SHORTCUTS) do
        local tx = aStartX + aW * (idx - 0.5) + aGap * (idx - 1)
        update_color_btn_rect(aBtns[value], tx, rowH * 0.5, aW, btnH, m.fsMicro, api)
      end
    end
  end
end

local function apply_layout_to_nodes(self, layout)
  local nodes = self.nodes
  local api = self.api
  local tabOrder = self._tabOrder or GmProtocol.TAB_ORDER
  local m = compute_gm_metrics(layout, #tabOrder)
  local gm = m.gm

  update_color_btn_rect(
    nodes.toggleBtnHandle,
    gm.toggleCenter.x,
    gm.toggleCenter.y,
    gm.toggleSize.w,
    gm.toggleSize.h,
    m.fsBadge,
    api
  )

  if nodes.panel_gmDrawer then
    nodes.panel_gmDrawer.Position = UiStyle.ToVector2(api, gm.drawerCenter.x, gm.drawerCenter.y)
    nodes.panel_gmDrawer.Size = UiStyle.ToVector2(api, m.drawerW, m.drawerH)
  end
  if nodes.panel_gmDrawerInner then
    nodes.panel_gmDrawerInner.Position = UiStyle.ToVector2(api, m.drawerW * 0.5, m.drawerH * 0.5)
    nodes.panel_gmDrawerInner.Size = UiStyle.ToVector2(api, m.innerW, m.innerH)
  end

  update_color_btn_rect(nodes.closeBtnHandle, m.closeX, m.headerCenterY, m.closeSize, m.closeSize, m.fsBody, api)
  if nodes.label_gmTitle then
    nodes.label_gmTitle.Position = UiStyle.ToVector2(api, m.titleX, m.headerCenterY)
    nodes.label_gmTitle.Size = UiStyle.ToVector2(api, m.titleW, m.headerH)
    nodes.label_gmTitle.FontSize = m.fsHeaderTitle
  end
  if nodes.label_gmStatus then
    nodes.label_gmStatus.Position = UiStyle.ToVector2(api, m.statusX, m.headerCenterY)
    nodes.label_gmStatus.Size = UiStyle.ToVector2(api, m.statusW, m.headerH)
    nodes.label_gmStatus.FontSize = m.fsHeaderStatus
  end

  if nodes.panel_gmTabs then
    nodes.panel_gmTabs.Position = UiStyle.ToVector2(api, m.innerW * 0.5, m.tabBarCenterY)
    nodes.panel_gmTabs.Size = UiStyle.ToVector2(api, m.tabsW, m.tabBarH)
  end
  for idx, tabKey in ipairs(tabOrder) do
    local tNode = nodes.tabs and nodes.tabs[tabKey]
    if tNode then
      local tabX = m.tabStartX + m.tabW * (idx - 0.5) + m.tabGap * (idx - 1)
      update_color_btn_rect(tNode.btn, tabX, m.tabBarH * 0.5, m.tabW, m.tabH, m.fsMicro, api)
      if tNode.accentBar then
        tNode.accentBar.Position = UiStyle.ToVector2(api, m.tabW * 0.5, m.tabH - m.accentH * 0.5)
        tNode.accentBar.Size = UiStyle.ToVector2(api, m.tabW, m.accentH)
      end
    end
  end

  if nodes.panel_gmFooter then
    nodes.panel_gmFooter.Position = UiStyle.ToVector2(api, m.innerW * 0.5, m.footerCenterY)
    nodes.panel_gmFooter.Size = UiStyle.ToVector2(api, m.tabsW, m.footerH)
  end
  update_color_btn_rect(nodes.resetBtnHandle, m.tabsW * 0.5, m.footerH * 0.5, m.resetW, m.resetH, m.fsBadge, api)

  for _, tabKey in ipairs(tabOrder) do
    local listView = nodes.lists and nodes.lists[tabKey]
    if listView then
      listView.Position = UiStyle.ToVector2(api, m.innerW * 0.5, m.listCenterY)
      listView.Size = UiStyle.ToVector2(api, m.listW, m.listH)
      listView.ItemsMargin = m.itemsMargin
    end
  end

  relayout_range_rows(nodes, m, api)

  local btnW, actGap, actStartX = compute_uniform_row_metrics(m.rowW, 2, m.colGap)
  local xLeft = actStartX + btnW * 0.5
  local xRight = actStartX + btnW * 1.5 + actGap
  for _, entry in ipairs(nodes.actionRows or {}) do
    if entry.row then
      entry.row.Size = UiStyle.ToVector2(api, m.rowW, m.rowH)
    end
    if entry.left then
      update_color_btn_rect(entry.left, xLeft, m.rowH * 0.5, btnW, m.btnH, m.fsMicro, api)
    end
    if entry.right then
      update_color_btn_rect(entry.right, xRight, m.rowH * 0.5, btnW, m.btnH, m.fsMicro, api)
    end
  end

  self.layout = layout
end

function UiGmPanel.ComputeLayout(sw, sh)
  return UiLayout.Compute(sw, sh)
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
  self.conns = nil
  self.ctx = nil
  self.api = nil
  self.layout = nil
end

function UiGmPanel:SetExpanded(expanded)
  local nextExpanded = (expanded == true)
  self._expanded = nextExpanded
  if not self.initialized or not self.nodes then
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
  refresh_tabs_and_lists(self)
  return true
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
  if not self.initialized or not self.nodes then
    return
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
    if ackPayload.action == "spawn_dummy_batch" and ackPayload.spawned ~= nil then
      txt = string.format("已铺 %d / 目标 %d", ackPayload.spawned, ackPayload.requested or ackPayload.spawned)
    elseif ackPayload.action == "ai_set_target" and ackPayload.target ~= nil then
      txt = string.format("AI目标水位: %d", ackPayload.target)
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
