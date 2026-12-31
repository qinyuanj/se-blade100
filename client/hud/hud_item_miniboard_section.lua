local UiStyle       = require("client.ui_kit.api").UiStyle
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives

local STYLE = UiStyle.STYLE

local max = math.max
local min = math.min
local str_format = string.format

local scale_font = EuiPrimitives.scaled_font
local bind_conn = EuiPrimitives.bind_conn
local append_conns = EuiPrimitives.append_conns
local disconnect_all = EuiPrimitives.disconnect_all
local to_int = EuiPrimitives.to_int
local color_key = EuiPrimitives.color_key

local set_visible = EuiPrimitives.set_visible
local set_disabled = EuiPrimitives.set_disabled
local set_text = EuiPrimitives.set_text
local set_image = EuiPrimitives.set_image
local set_color = EuiPrimitives.set_color
local set_opacity = EuiPrimitives.set_opacity
local set_rect = EuiPrimitives.set_rect
local relayout_label = EuiPrimitives.relayout_label

local MINI_ROW_NAMES = { "label_miniRow_1", "label_miniRow_2", "label_miniRow_3" }
local MINI_ROW_COLOR_KEYS = { "label_miniRow_1_color", "label_miniRow_2_color", "label_miniRow_3_color" }

local HudItemMiniboardSection = {}
HudItemMiniboardSection.__index = HudItemMiniboardSection

function HudItemMiniboardSection.new()
  local self = setmetatable({}, HudItemMiniboardSection)
  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self.conns = {}
  return self
end

function HudItemMiniboardSection:init(opts)
  local world = opts.world
  local parent = opts.parent
  local api = opts.api
  local layout = opts.layout
  local scale = layout.scale
  local hud = layout.hud
  local onUseHeldItem = opts.onUseHeldItem
  local onOpenLeaderboards = opts.onOpenLeaderboards

  local enums = api.Enums
  local hAlignLeft = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Left
  local hAlignRight = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Right

  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self.conns = {}

  local itemW, itemH = hud.useItemSize.w, hud.useItemSize.h
  local btnUseHeldItem = EuiPrimitives.create_unit(world, "EUIButton", {
    Parent              = parent,
    Name                = "btn_useHeldItem",
    NormalImage         = STYLE.ASSET_BTN_BLUE,
    PressImage          = STYLE.ASSET_BTN_BLUE,
    DisableImage        = STYLE.ASSET_BTN_BLUE,
    StretchArea         = UiStyle.ToVector4(api, STYLE.SA_CARD),
    ButtonNormalColor   = UiStyle.ToColor(api, STYLE.ICE_CYAN_BORDER_COLOR),
    ButtonPressColor    = UiStyle.ToColor(api, STYLE.ICE_DEEP_MID_COLOR),
    ButtonDisableColor  = UiStyle.ToColor(api, STYLE.ICE_DEEP_MID_COLOR),
    Disabled            = true,
    Position            = UiStyle.ToVector2(api, hud.useItemCenter.x, hud.useItemCenter.y),
    Size                = UiStyle.ToVector2(api, itemW, itemH),
    Opacity             = 0.78,
    TouchEnabled        = true,
    SwallowTouchEnabled = true,
    LocalZOrder         = 15,
  })
  -- SE EUIButton 切 Disabled 会清空 TouchEnabled 且不自动还原，显式开启并配合 set_disabled 保持
  btnUseHeldItem.TouchEnabled = true
  btnUseHeldItem.SwallowTouchEnabled = true
  local rimW = max(2, 3 * scale)
  local imgHeldItemBorder = UiStyle.CreateImage(world, {
    parent       = btnUseHeldItem,
    name         = "img_heldItemBorder",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.ICE_CARD_BG_COLOR,
    stretchArea  = STYLE.SA_CARD,
    x            = itemW * 0.5,
    y            = itemH * 0.5,
    w            = max(1, itemW - 2 * rimW),
    h            = max(1, itemH - 2 * rimW),
    touchEnabled = false,
    zOrder       = 0,
  }, api)
  local imgHeldItemIcon = UiStyle.CreateImage(world, {
    parent       = btnUseHeldItem,
    name         = "img_heldItemIcon",
    image        = STYLE.ASSET_SOLID,
    x            = itemW * 0.5,
    y            = itemH * 0.58,
    w            = itemW * 0.52,
    h            = itemH * 0.52,
    visible      = false,
    opacity      = 0.45,
    touchEnabled = false,
    zOrder       = 1,
  }, api)
  local labelHeldItem = UiStyle.CreateLabel(world, {
    parent       = btnUseHeldItem,
    name         = "label_heldItem",
    text         = "无道具",
    x            = itemW * 0.5,
    y            = itemH * 0.19,
    w            = itemW - 10 * scale,
    h            = 34 * scale,
    fontSize     = scale_font(STYLE.FONT_BODY, scale),
    textColor    = STYLE.BTN_DISABLED_TXT_COLOR,
    outlineEnabled = true,
    outlineColor = STYLE.ICE_OUTLINE_COLOR,
    touchEnabled = false,
    zOrder       = 3,
  }, api)
  local keyBadgeW, keyBadgeH = 28 * scale, 22 * scale
  local badgeHeldKey = UiStyle.CreateImage(world, {
    parent       = btnUseHeldItem,
    name         = "badge_heldKey",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.BORDER_DARK_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = itemW - keyBadgeW * 0.5 - 6 * scale,
    y            = itemH - keyBadgeH * 0.5 - 6 * scale,
    w            = keyBadgeW,
    h            = keyBadgeH,
    opacity      = 0.72,
    touchEnabled = false,
    zOrder       = 4,
  }, api)
  local labelHeldKey = UiStyle.CreateLabel(world, {
    parent       = badgeHeldKey,
    name         = "label_heldKey",
    text         = "E",
    x            = keyBadgeW * 0.5,
    y            = keyBadgeH * 0.5,
    w            = keyBadgeW,
    h            = keyBadgeH,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
    outlineEnabled = true,
    outlineColor = STYLE.ICE_OUTLINE_COLOR,
    touchEnabled = false,
    zOrder       = 2,
  }, api)

  local lockBadgeW, lockBadgeH = 112 * scale, 28 * scale
  local badgeHeldLock = UiStyle.CreateImage(world, {
    parent       = btnUseHeldItem,
    name         = "badge_heldLock",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.REFORGE_CRIMSON_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = itemW * 0.5,
    y            = 6 * scale,
    w            = lockBadgeW,
    h            = lockBadgeH,
    visible      = false,
    touchEnabled = false,
    zOrder       = 5,
  }, api)
  local labelHeldLock = UiStyle.CreateLabel(world, {
    parent       = badgeHeldLock,
    name         = "label_heldLock",
    text         = "眩晕禁用",
    x            = lockBadgeW * 0.5,
    y            = lockBadgeH * 0.5,
    w            = lockBadgeW,
    h            = lockBadgeH,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
    outlineEnabled = true,
    outlineColor = STYLE.ICE_OUTLINE_COLOR,
    touchEnabled = false,
  }, api)

  UiStyle.BindPressScale(btnUseHeldItem, self.conns, api, 0.94)
  bind_conn(self.conns, btnUseHeldItem.OnClicked, function(player)
    if onUseHeldItem then
      pcall(onUseHeldItem, player)
    end
  end)

  self.nodes.btn_useHeldItem = btnUseHeldItem
  self.nodes.img_heldItemBorder = imgHeldItemBorder
  self.nodes.img_heldItemIcon = imgHeldItemIcon
  self.nodes.label_heldItem = labelHeldItem
  self.nodes.badge_heldKey = badgeHeldKey
  self.nodes.label_heldKey = labelHeldKey
  self.nodes.badge_heldLock = badgeHeldLock
  self.nodes.label_heldLock = labelHeldLock
  self.cache.useItemDisabled = true
  self.cache.useItemOpacity = 0.78
  self.cache.heldItemIconVisible = false
  self.cache.heldItemIconUri = ""
  self.cache.heldItemIconOpacity = 0.45
  self.cache.heldItemText = "无道具"
  self.cache.heldItemTextColor = color_key(STYLE.BTN_DISABLED_TXT_COLOR)
  self.cache.heldLockVisible = false

  local mbW, mbH = hud.miniBoardSize.w, hud.miniBoardSize.h
  local mbInnerW, mbInnerH = mbW - 6 * scale, mbH - 6 * scale
  local panelMiniBoard = UiStyle.CreateImage(world, {
    parent       = parent,
    name         = "panel_miniBoard",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.ICE_CYAN_BORDER_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = hud.miniBoardCenter.x,
    y            = hud.miniBoardCenter.y,
    w            = mbW,
    h            = mbH,
    touchEnabled = false,
    zOrder       = 12,
  }, api)

  local openBoardsBtnHandle = UiStyle.CreateColorBtn(world, {
    parent       = panelMiniBoard,
    name         = "btn_openBoards",
    x            = mbW * 0.5,
    y            = mbH * 0.5,
    w            = mbInnerW,
    h            = mbInnerH,
    color        = STYLE.ICE_DEEP_BG_COLOR,
    pressColor   = STYLE.ICE_DEEP_MID_COLOR,
    pressScale   = 0.96,
    stretchArea  = STYLE.SA_PANEL,
    touchEnabled = true,
    swallowTouch = true,
    onClick      = function()
      if onOpenLeaderboards then
        pcall(onOpenLeaderboards)
      end
    end,
  }, api)
  append_conns(self.conns, openBoardsBtnHandle.conns)
  local btnOpenBoards = openBoardsBtnHandle.root

  local imgMiniTrophy = UiStyle.CreateImage(world, {
    parent       = btnOpenBoards,
    name         = "img_miniTrophy",
    image        = STYLE.ASSET_TROPHY,
    x            = 18 * scale,
    y            = mbInnerH - 18 * scale,
    w            = 22 * scale,
    h            = 22 * scale,
    touchEnabled = false,
  }, api)
  local labelMiniTitle = UiStyle.CreateLabel(world, {
    parent       = btnOpenBoards,
    name         = "label_miniTitle",
    text         = "人屠榜 Top3",
    x            = 118 * scale,
    y            = mbInnerH - 18 * scale,
    w            = 168 * scale,
    h            = 26 * scale,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
    outlineEnabled = true,
    outlineColor   = STYLE.ICE_OUTLINE_COLOR,
    outlineWidth   = 2,
    hAlign       = hAlignLeft,
    touchEnabled = false,
  }, api)
  local labelMiniOpenHint = UiStyle.CreateLabel(world, {
    parent       = btnOpenBoards,
    name         = "label_miniOpenHint",
    text         = "榜单 ▶",
    x            = mbInnerW - 44 * scale,
    y            = mbInnerH - 18 * scale,
    w            = 80 * scale,
    h            = 26 * scale,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.ICE_GOLD_COLOR,
    outlineEnabled = true,
    outlineColor   = STYLE.ICE_OUTLINE_COLOR,
    outlineWidth   = 2,
    hAlign       = hAlignRight,
    touchEnabled = false,
  }, api)

  self.nodes.panel_miniBoard = panelMiniBoard
  self.cache.miniBoardVisible = true
  self.nodes.btn_openBoards = btnOpenBoards
  self.nodes.img_miniTrophy = imgMiniTrophy
  self.nodes.label_miniTitle = labelMiniTitle
  self.nodes.label_miniOpenHint = labelMiniOpenHint
  for i = 1, 3 do
    local rowName = MINI_ROW_NAMES[i]
    local initText = (i == 1) and "#1 暂无榜首" or ("#" .. tostring(i) .. " --")
    local rowLabel = UiStyle.CreateLabel(world, {
      parent       = btnOpenBoards,
      name         = rowName,
      text         = initText,
      x            = mbInnerW * 0.5,
      y            = mbInnerH - (22 + i * 26) * scale,
      w            = mbInnerW - 16 * scale,
      h            = 25 * scale,
      fontSize     = scale_font(STYLE.FONT_MICRO, scale),
      textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
      outlineEnabled = true,
      outlineColor   = STYLE.ICE_OUTLINE_COLOR,
      outlineWidth   = 2,
      hAlign       = hAlignLeft,
      touchEnabled = false,
    }, api)
    self.nodes[rowName] = rowLabel
    self.cache[rowName] = initText
    self.cache[MINI_ROW_COLOR_KEYS[i]] = color_key(STYLE.ICE_SNOW_TEXT_COLOR)
  end

  local bgMiniSelf = UiStyle.CreateImage(world, {
    parent       = btnOpenBoards,
    name         = "bg_miniSelf",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.ICE_DEEP_MID_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = mbInnerW * 0.5,
    y            = 18 * scale,
    w            = mbInnerW - 10 * scale,
    h            = 30 * scale,
    touchEnabled = false,
  }, api)
  local labelMiniSelf = UiStyle.CreateLabel(world, {
    parent       = bgMiniSelf,
    name         = "label_miniSelf",
    text         = "我的排名: 暂无",
    x            = (mbInnerW - 10 * scale) * 0.5,
    y            = 15 * scale,
    w            = mbInnerW - 18 * scale,
    h            = 28 * scale,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
    outlineEnabled = true,
    outlineColor   = STYLE.ICE_OUTLINE_COLOR,
    outlineWidth   = 2,
    hAlign       = hAlignLeft,
    touchEnabled = false,
  }, api)
  self.nodes.bg_miniSelf = bgMiniSelf
  self.nodes.label_miniSelf = labelMiniSelf
  self.cache.miniSelfText = "我的排名: 暂无"

  return self.nodes
end

function HudItemMiniboardSection:apply_layout(layout, api)
  local nodes = self.nodes
  local layoutCache = self._layoutCache
  local hud = layout.hud
  local scale = layout.scale
  local fsBody = scale_font(STYLE.FONT_BODY, scale)
  local fsMicro = scale_font(STYLE.FONT_MICRO, scale)

  local itemW, itemH = hud.useItemSize.w, hud.useItemSize.h
  set_rect(layoutCache, "btn_useHeldItem", nodes.btn_useHeldItem, hud.useItemCenter.x, hud.useItemCenter.y, itemW, itemH, api)
  local rimW = max(2, 3 * scale)
  set_rect(layoutCache, "img_heldItemBorder", nodes.img_heldItemBorder, itemW * 0.5, itemH * 0.5, max(1, itemW - 2 * rimW), max(1, itemH - 2 * rimW), api)
  set_rect(layoutCache, "img_heldItemIcon", nodes.img_heldItemIcon, itemW * 0.5, itemH * 0.58, itemW * 0.52, itemH * 0.52, api)
  relayout_label(layoutCache, "label_heldItem", nodes.label_heldItem, itemW * 0.5, itemH * 0.19, max(1, itemW - min(10 * scale, itemW * 0.12)), min(34 * scale, itemH * 0.34), fsBody, api)

  local keyPad = min(6 * scale, itemW * 0.08)
  local keyW = max(1, min(28 * scale, itemW * 0.32))
  local keyH = max(1, min(22 * scale, itemH * 0.26))
  set_rect(layoutCache, "badge_heldKey", nodes.badge_heldKey, itemW - keyW * 0.5 - keyPad, itemH - keyH * 0.5 - keyPad, keyW, keyH, api)
  relayout_label(layoutCache, "label_heldKey", nodes.label_heldKey, keyW * 0.5, keyH * 0.5, keyW, keyH, fsMicro, api)

  local lockW = max(1, min(112 * scale, itemW - 4))
  local lockH = max(1, min(28 * scale, itemH * 0.28))
  local lockY = max(lockH * 0.5, min(6 * scale, itemH - lockH * 0.5))
  set_rect(layoutCache, "badge_heldLock", nodes.badge_heldLock, itemW * 0.5, lockY, lockW, lockH, api)
  relayout_label(layoutCache, "label_heldLock", nodes.label_heldLock, lockW * 0.5, lockH * 0.5, lockW, lockH, fsMicro, api)

  local mbW, mbH = hud.miniBoardSize.w, hud.miniBoardSize.h
  local mbBorder = min(6 * scale, max(0, min(mbW, mbH) * 0.10))
  local mbInnerW = max(1, mbW - mbBorder)
  local mbInnerH = max(1, mbH - mbBorder)
  set_rect(layoutCache, "panel_miniBoard", nodes.panel_miniBoard, hud.miniBoardCenter.x, hud.miniBoardCenter.y, mbW, mbH, api)
  set_rect(layoutCache, "btn_openBoards", nodes.btn_openBoards, mbW * 0.5, mbH * 0.5, mbInnerW, mbInnerH, api)

  local mbPadX = min(8 * scale, mbInnerW * 0.04)
  local mbPadY = min(4 * scale, mbInnerH * 0.04)
  local headerH = max(1, min(26 * scale, mbInnerH * 0.20))
  local headerY = mbInnerH - mbPadY - headerH * 0.5
  local trophySz = max(6, min(22 * scale, headerH * 0.85, mbInnerW * 0.14))
  local hintW = max(1, min(80 * scale, mbInnerW * 0.30))
  local titleLeft = mbPadX + trophySz + max(2, 4 * scale)
  local titleRight = mbInnerW - mbPadX - hintW - max(2, 4 * scale)
  local titleW = max(1, titleRight - titleLeft)
  set_rect(layoutCache, "img_miniTrophy", nodes.img_miniTrophy, mbPadX + trophySz * 0.5, headerY, trophySz, trophySz, api)
  relayout_label(layoutCache, "label_miniTitle", nodes.label_miniTitle, titleLeft + titleW * 0.5, headerY, titleW, headerH, fsMicro, api)
  relayout_label(layoutCache, "label_miniOpenHint", nodes.label_miniOpenHint, mbInnerW - mbPadX - hintW * 0.5, headerY, hintW, headerH, fsMicro, api)

  local selfH = max(1, min(30 * scale, mbInnerH * 0.22))
  local selfW = max(1, mbInnerW - mbPadX * 1.25)
  local selfY = mbPadY + selfH * 0.5
  set_rect(layoutCache, "bg_miniSelf", nodes.bg_miniSelf, mbInnerW * 0.5, selfY, selfW, selfH, api)
  relayout_label(layoutCache, "label_miniSelf", nodes.label_miniSelf, selfW * 0.5, selfH * 0.5, max(1, selfW - mbPadX), max(1, selfH - 2), fsMicro, api)

  local rowGap = min(2 * scale, mbInnerH * 0.02)
  local rowsTop = headerY - headerH * 0.5 - rowGap
  local rowsBottom = selfY + selfH * 0.5 + rowGap
  local rowsSpan = max(3, rowsTop - rowsBottom)
  local rowStep = rowsSpan / 3
  local rowH = max(1, min(25 * scale, rowStep - 0.5))
  local rowW = max(1, mbInnerW - mbPadX * 2)
  for i = 1, 3 do
    local rowY = rowsTop - (i - 0.5) * rowStep
    relayout_label(layoutCache, "miniRow_" .. i, nodes[MINI_ROW_NAMES[i]], mbInnerW * 0.5, rowY, rowW, rowH, fsMicro, api)
  end
end

function HudItemMiniboardSection:update_held_item(hudStats, isDead, stunRemain, api)
  local nodes = self.nodes
  local cache = self.cache

  local heldKey = hudStats.heldItem or ""
  local heldMeta = (heldKey ~= "") and UiStyle.HELD_ITEM_META[heldKey] or nil
  local isStunned = (hudStats.isStunned == true) or (stunRemain > 0)
  local canUse
  if hudStats.canUseHeldItem ~= nil then
    canUse = (hudStats.canUseHeldItem == true) and (not isDead)
  else
    canUse = (not isDead) and (heldKey ~= "") and (not isStunned)
  end

  if heldMeta then
    set_text(cache, "heldItemText", nodes.label_heldItem, heldMeta.label)
    set_image(cache, "heldItemIconUri", nodes.img_heldItemIcon, heldMeta.icon)
    set_visible(cache, "heldItemIconVisible", nodes.img_heldItemIcon, true)
  elseif heldKey ~= "" then
    set_text(cache, "heldItemText", nodes.label_heldItem, tostring(heldKey))
    set_visible(cache, "heldItemIconVisible", nodes.img_heldItemIcon, false)
  else
    set_text(cache, "heldItemText", nodes.label_heldItem, "无道具")
    set_visible(cache, "heldItemIconVisible", nodes.img_heldItemIcon, false)
  end

  set_disabled(cache, "useItemDisabled", nodes.btn_useHeldItem, not canUse)
  set_opacity(cache, "useItemOpacity", nodes.btn_useHeldItem, canUse and 1.0 or 0.78)
  set_opacity(cache, "heldItemIconOpacity", nodes.img_heldItemIcon, canUse and 1.0 or 0.45)
  set_color(
    cache,
    "heldItemTextColor",
    nodes.label_heldItem,
    canUse and STYLE.ICE_SNOW_TEXT_COLOR or STYLE.BTN_DISABLED_TXT_COLOR,
    api,
    "TextColor"
  )
  set_visible(cache, "heldLockVisible", nodes.badge_heldLock, heldKey ~= "" and isStunned)
end

function HudItemMiniboardSection:update_mini_board(leaderState, boardState, localUserId, lastHudStats, api)
  local nodes = self.nodes
  local cache = self.cache

  local killRows = {}
  if type(boardState) == "table" then
    if type(boardState.boards) == "table" and type(boardState.boards.kill) == "table" and type(boardState.boards.kill.room) == "table" then
      killRows = boardState.boards.kill.room
    end
    if not leaderState and boardState.leader then
      leaderState = boardState.leader
    end
  end

  local localUidStr = localUserId ~= nil and tostring(localUserId) or nil
  local selfRow = nil
  for _, r in ipairs(killRows) do
    if localUidStr and r and r.userId ~= nil and tostring(r.userId) == localUidStr then
      selfRow = r
      break
    end
  end

  for i = 1, 3 do
    local rowName = MINI_ROW_NAMES[i]
    local row = killRows[i]
    local text
    local textColor = STYLE.TXT_INK_COLOR
    if row then
      local uidStr = tostring(row.userId or "")
      local name = (row.name ~= nil and row.name ~= "") and tostring(row.name) or ("UID:" .. uidStr)
      text = str_format("#%d %s · %d杀", to_int(row.rank, i), name, to_int(row.score, 0))
      if localUidStr and uidStr == localUidStr then
        textColor = STYLE.ICE_GOLD_COLOR
      elseif i == 1 then
        textColor = STYLE.ICE_ORANGE_COLOR
      end
    elseif i == 1 and type(leaderState) == "table" and leaderState.userId ~= nil then
      local uidStr = tostring(leaderState.userId)
      local name = (leaderState.name ~= nil and leaderState.name ~= "") and tostring(leaderState.name) or ("UID:" .. uidStr)
      text = str_format("#1 %s · %d杀", name, to_int(leaderState.killCount, 0))
      textColor = STYLE.ICE_ORANGE_COLOR
    else
      text = str_format("#%d --", i)
      textColor = STYLE.ICE_SNOW_TEXT_COLOR
    end
    set_text(cache, rowName, nodes[rowName], text)
    set_color(cache, MINI_ROW_COLOR_KEYS[i], nodes[rowName], textColor, api, "TextColor")
  end

  local selfText
  if selfRow then
    selfText = str_format("我的排名 #%d · %d杀", to_int(selfRow.rank, 0), to_int(selfRow.score, 0))
  elseif lastHudStats then
    selfText = str_format("我的排名: 未上榜 · %d杀", to_int(lastHudStats.killCount, 0))
  else
    selfText = "我的排名: 暂无"
  end
  set_text(cache, "miniSelfText", nodes.label_miniSelf, selfText)
end

function HudItemMiniboardSection:set_hidden(hidden)
  set_visible(self.cache, "miniBoardVisible", self.nodes.panel_miniBoard, hidden ~= true)
end

function HudItemMiniboardSection:destroy()
  disconnect_all(self.conns)
  self.nodes = {}
  self.cache = {}
  self._layoutCache = {}
  self.conns = {}
end

return HudItemMiniboardSection
