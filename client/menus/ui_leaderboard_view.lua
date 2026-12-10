local Config = require("common.kernel.api").Config
local UiStyle = require("client.ui_kit.api").UiStyle
local UiLayout = require("client.ui_kit.api").UiLayout
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives

local UiLeaderboardView = {}
UiLeaderboardView.__index = UiLeaderboardView

local STYLE = UiStyle.STYLE
local MAX_ROWS = Config.LEADERBOARD_TOP_LIMIT or 10

local TAB_DEFS = {
  { key = "kill",    label = "人屠榜" },
  { key = "respawn", label = "复活榜" },
}

local VALID_TABS = {
  kill = true,
  respawn = true,
}

local RANK_SILVER_COLOR = { r = 192, g = 204, b = 218, a = 255, _euiKind = "Color" }
local RANK_BRONZE_COLOR = { r = 205, g = 138, b = 72,  a = 255, _euiKind = "Color" }
local ROW_ODD_BG_COLOR = { r = 246, g = 250, b = 255, a = 255, _euiKind = "Color" }
local ROW_EVEN_BG_COLOR = { r = 236, g = 243, b = 252, a = 255, _euiKind = "Color" }
local ROW_TOP1_BG_COLOR = { r = 255, g = 246, b = 238, a = 255, _euiKind = "Color" }
local ROW_TOP1_ACCENT_COLOR = { r = 232, g = 148, b = 96, a = 255, _euiKind = "Color" }
local ROW_SELF_ACCENT_COLOR = { r = 240, g = 192, b = 96, a = 255, _euiKind = "Color" }

local scaled_font = EuiPrimitives.scaled_font
local to_int = EuiPrimitives.to_trunc_int
local append_conns = EuiPrimitives.append_conns
local disconnect_all = EuiPrimitives.disconnect_all
local resolve_runtime = EuiPrimitives.resolve_runtime
local set_dirty = EuiPrimitives.set_dirty
local set_dirty_color = EuiPrimitives.set_dirty_color

local function collect_room_names(boardState)
  local map = {}
  if not boardState then
    return map
  end
  local function add_rows(rows)
    if type(rows) ~= "table" then
      return
    end
    for _, r in ipairs(rows) do
      if r and r.userId ~= nil and r.name and r.name ~= "" then
        map[tostring(r.userId)] = r.name
      end
    end
  end

  local boards = boardState.boards
  if type(boards) == "table" then
    if type(boards.kill) == "table" then
      add_rows(boards.kill.room)
    end
    if type(boards.respawn) == "table" then
      add_rows(boards.respawn.room)
    end
  end
  if boardState.leader and boardState.leader.userId ~= nil and boardState.leader.name and boardState.leader.name ~= "" then
    map[tostring(boardState.leader.userId)] = boardState.leader.name
  end
  return map
end

local function resolve_board_rows(boardState, tabKey, scopeKey)
  if type(boardState) ~= "table" or type(boardState.boards) ~= "table" then
    return {}
  end
  local tabBoard = boardState.boards[tabKey]
  if type(tabBoard) == "table" and type(tabBoard[scopeKey]) == "table" then
    return tabBoard[scopeKey]
  end
  return {}
end

function UiLeaderboardView.new()
  local self = setmetatable({}, UiLeaderboardView)
  self.ctx = nil
  self.nodes = nil
  self.cache = nil
  self.conns = nil
  self._isOpen = false
  self._activeTab = "kill"
  self._activeScope = "room"
  self._lastBoardState = nil
  self._lastLocalUserId = nil
  return self
end

local function render_board(self)
  if not self.nodes then
    return
  end
  local nodes = self.nodes
  local cache = self.cache
  local api = self._api
  local tab = self._activeTab or "kill"
  local scope = self._activeScope or "room"
  local boardState = self._lastBoardState
  local localUserId = self._lastLocalUserId or (self.ctx and self.ctx.localUserId)

  for _, def in ipairs(TAB_DEFS) do
    local tNode = nodes.tabs[def.key]
    local tCache = cache.tabs[def.key]
    local isActive = (tab == def.key)
    if tNode then
      if tCache.active ~= isActive then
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
        if tNode.btn.root then
          tNode.btn.root.Position = UiStyle.ToVector2(api, tNode.baseX, isActive and (tNode.baseY + 2) or tNode.baseY)
        end
      end
    end
  end

  local isRoom = (scope == "room")
  if cache._appliedRoomScope ~= isRoom then
    cache._appliedRoomScope = isRoom
    nodes.scopeRoomBtn.setColor(
      isRoom and STYLE.BTN_CTA_GOLD_COLOR or STYLE.TAB_BG_DEEP_COLOR,
      STYLE.BTN_CTA_GOLD_PRESS
    )
    nodes.scopeGlobalBtn.setColor(
      (not isRoom) and STYLE.BTN_CTA_GOLD_COLOR or STYLE.TAB_BG_DEEP_COLOR,
      STYLE.BTN_CTA_GOLD_PRESS
    )
    if nodes.scopeRoomBtn.label then
      nodes.scopeRoomBtn.label.TextColor = UiStyle.ToColor(api, isRoom and STYLE.TXT_INK_COLOR or STYLE.TXT_MUTED_COLOR)
    end
    if nodes.scopeGlobalBtn.label then
      nodes.scopeGlobalBtn.label.TextColor = UiStyle.ToColor(api, (not isRoom) and STYLE.TXT_INK_COLOR or STYLE.TXT_MUTED_COLOR)
    end
  end

  local scopeHintTxt = isRoom
    and "本局战绩排行"
    or "全服历史排行"
  set_dirty(cache, "scopeHint", scopeHintTxt, nodes.scopeHintLabel, "Text")

  local rows = resolve_board_rows(boardState, tab, scope)
  local hasRows = (#rows > 0)
  set_dirty(cache, "listVisible", hasRows, nodes.listView, "Visible")
  set_dirty(cache, "emptyHintVisible", not hasRows, nodes.emptyHintLabel, "Visible")

  local roomNameById = collect_room_names(boardState)
  local localUidStr = (localUserId ~= nil) and tostring(localUserId) or nil
  local leaderUidStr = nil
  if isRoom and type(boardState) == "table" then
    local luid = boardState.leaderUserId or (boardState.leader and boardState.leader.userId)
    if luid ~= nil then
      leaderUidStr = tostring(luid)
    end
  end
  local scoreUnit = (tab == "kill") and "击杀" or "复活"

  for i = 1, MAX_ROWS do
    local rNode = nodes.rows[i]
    local rCache = cache.rows[i]
    local row = rows[i]

    if not row then
      set_dirty(rCache, "visible", false, rNode.root, "Visible")
    else
      set_dirty(rCache, "visible", true, rNode.root, "Visible")

      local rankNum = to_int(row.rank or i)
      local uidStr = tostring(row.userId or "")
      local isSelf = (localUidStr ~= nil) and (uidStr == localUidStr)
      local displayName = (row.name and row.name ~= "") and row.name or roomNameById[uidStr] or uidStr
      if displayName == "" then
        displayName = "未知玩家"
      end
      local nameText = isSelf and (displayName .. " (你)") or displayName
      local scoreText = string.format("%d %s", to_int(row.score), scoreUnit)

      local isLeaderRow = false
      if isRoom then
        if row.isLeader ~= nil then
          isLeaderRow = (row.isLeader == true)
        elseif leaderUidStr ~= nil then
          isLeaderRow = (uidStr == leaderUidStr)
        end
      end
      local tagText = ""
      local tagColor = STYLE.TXT_MUTED_COLOR
      local tagColorTag = "muted"
      if isLeaderRow then
        tagText = "榜首"
        tagColor = STYLE.LEADER_RED_COLOR
        tagColorTag = "leader"
      elseif isSelf then
        tagText = "我"
        tagColor = STYLE.BTN_CTA_GOLD_PRESS
        tagColorTag = "self"
      end

      local isEvenRow = (i % 2 == 0)
      local baseRowColor = isEvenRow and ROW_EVEN_BG_COLOR or ROW_ODD_BG_COLOR
      local baseRowTag = isEvenRow and "even" or "odd"
      local bgTag = isSelf and "self" or ((rankNum == 1) and "top1" or baseRowTag)
      local bgColor = isSelf and STYLE.ROW_SELF_BG_COLOR or ((rankNum == 1) and ROW_TOP1_BG_COLOR or baseRowColor)
      set_dirty_color(rCache, "bgColor", bgColor, bgTag, rNode.bg, "Color", api)

      local borderTag = isSelf and "self" or ((rankNum == 1) and "top1" or baseRowTag)
      local borderColor = isSelf and ROW_SELF_ACCENT_COLOR or ((rankNum == 1) and ROW_TOP1_ACCENT_COLOR or baseRowColor)
      set_dirty_color(rCache, "borderColor", borderColor, borderTag, rNode.border, "Color", api)

      local rankColor = STYLE.TXT_INK_COLOR
      local rankTag = "normal"
      if rankNum == 1 then
        rankColor = STYLE.SHIELD_GOLD_COLOR
        rankTag = "gold"
      elseif rankNum == 2 then
        rankColor = RANK_SILVER_COLOR
        rankTag = "silver"
      elseif rankNum == 3 then
        rankColor = RANK_BRONZE_COLOR
        rankTag = "bronze"
      end

      set_dirty(rCache, "rankText", "#" .. tostring(rankNum), rNode.rankLabel, "Text")
      set_dirty_color(rCache, "rankColor", rankColor, rankTag, rNode.rankLabel, "TextColor", api)

      local showMedal = (rankNum >= 1 and rankNum <= 3)
      set_dirty(rCache, "medalVisible", showMedal, rNode.rankIcon, "Visible")
      if showMedal then
        local iconUri = (rankNum == 1) and STYLE.ASSET_CROWN or STYLE.ASSET_CIRCLE
        set_dirty(rCache, "medalImg", iconUri, rNode.rankIcon, "Image")
        set_dirty_color(
          rCache,
          "medalColor",
          (rankNum == 1) and STYLE.SHIELD_GOLD_COLOR or rankColor,
          rankTag,
          rNode.rankIcon,
          "Color",
          api
        )
      end

      set_dirty(rCache, "nameText", nameText, rNode.nameLabel, "Text")
      set_dirty(rCache, "scoreText", scoreText, rNode.scoreLabel, "Text")
      set_dirty(rCache, "tagText", tagText, rNode.tagLabel, "Text")
      set_dirty_color(
        rCache,
        "tagColor",
        tagColor,
        tagColorTag,
        rNode.tagLabel,
        "TextColor",
        api
      )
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

local function compute_leaderboard_metrics(layout)
  local scale = layout.scale or 1.0
  local lb = layout.leaderboard
  local w = lb.modalW
  local h = lb.modalH
  local pad = math.min(math.floor(18 * scale), math.floor(math.min(w, h) * 0.06))
  local innerW = math.max(4, w - 2 * pad)

  local closeSize = math.max(36, math.floor(48 * scale))
  local minSide = math.min(w, h)
  if minSide < closeSize + pad * 1.2 then
    closeSize = math.max(16, math.min(closeSize, math.floor(minSide * 0.45)))
  end
  local closePad = math.min(pad * 0.6, math.max(0, (minSide - closeSize) * 0.5))
  local closeBottomY = h - closePad - closeSize

  local titleH = math.min(math.max(24, math.floor(40 * scale)), math.max(16, math.floor(h * 0.14)))
  local titleY = math.min(h - titleH * 0.5 - pad * 0.5, h - pad - math.max(12, math.floor(18 * scale)))
  local headerGap = math.max(4, math.floor(6 * scale))
  local tabStripTopY = math.min(closeBottomY, titleY - titleH * 0.5) - headerGap

  local availBodyH = math.max(12, tabStripTopY - pad)
  local tabBarH = lb.tabBarH
  local scopeBarH = math.floor(52 * scale)
  local secGap = math.floor(6 * scale)
  local listGap = math.floor(8 * scale)
  local minListH = math.min(math.max(48, math.floor(80 * scale)), availBodyH * 0.45)
  local chromeNeed = tabBarH + secGap + scopeBarH + listGap
  if chromeNeed + minListH > availBodyH then
    local k = math.max(0.1, (availBodyH - minListH) / math.max(1, chromeNeed))
    tabBarH = math.max(18, math.floor(tabBarH * k))
    scopeBarH = math.max(18, math.floor(scopeBarH * k))
    secGap = math.max(2, math.floor(secGap * k))
    listGap = math.max(2, math.floor(listGap * k))
  end

  local tabCenterY = tabStripTopY - tabBarH * 0.5
  local tabGap = math.min(math.floor(6 * scale), math.floor(innerW * 0.02))
  local tabW = math.max(1, math.floor((innerW - tabGap * (#TAB_DEFS + 1)) / #TAB_DEFS))
  local tabH = math.max(16, math.min(tabBarH - 4, math.max(32, tabBarH - math.floor(8 * scale))))

  local scopeTopY = tabStripTopY - tabBarH - secGap
  local scopeCenterY = scopeTopY - scopeBarH * 0.5
  local scopeEdgePad = math.min(12 * scale, innerW * 0.04)
  local scopeBtnGap = math.min(8 * scale, innerW * 0.025)
  local scopeBtnW = math.max(1, math.min(math.floor(196 * scale), math.floor((innerW - 2 * scopeEdgePad - scopeBtnGap) * 0.42)))
  local scopeBtnH = math.max(14, math.min(scopeBarH - 2, math.max(32, scopeBarH - math.floor(10 * scale))))
  local roomBtnX = scopeEdgePad + scopeBtnW * 0.5
  local globalBtnX = scopeEdgePad + scopeBtnW + scopeBtnGap + scopeBtnW * 0.5
  local globalRight = scopeEdgePad + 2 * scopeBtnW + scopeBtnGap
  local hintW = math.max(1, innerW - globalRight - scopeEdgePad - scopeBtnGap)
  local hintX = globalRight + scopeBtnGap + hintW * 0.5

  local listTopY = scopeTopY - scopeBarH - listGap
  local listH = math.max(1, listTopY - pad)
  local listCenterY = pad + listH * 0.5

  local rowW = math.max(4, innerW - 4)
  local actualRowH = math.max(24, math.min(math.max(34, math.floor(lb.rowH)), math.max(24, listH)))
  local rW = math.max(2, rowW - 2)
  local rH = math.max(2, actualRowH - 2)

  local colEdgePad = math.min(12 * scale, rW * 0.03)
  local colGap = math.min(6 * scale, rW * 0.015)
  local iconSz = math.max(8, math.min(math.floor(24 * scale), math.max(8, rH - 6)))
  local rankLblW = math.floor(64 * scale)
  local scoreW = math.floor(152 * scale)
  local tagW = math.floor(160 * scale)
  local minNameW = math.floor(100 * scale)
  local fixedNeed = 2 * colEdgePad + 4 * colGap + iconSz + rankLblW + minNameW + scoreW + tagW
  if fixedNeed > rW then
    local colK = math.max(0.1, (rW - 2 * colEdgePad - 4 * colGap) / math.max(1, iconSz + rankLblW + minNameW + scoreW + tagW))
    iconSz = math.max(4, math.floor(iconSz * colK))
    rankLblW = math.max(12, math.floor(rankLblW * colK))
    scoreW = math.max(20, math.floor(scoreW * colK))
    tagW = math.max(16, math.floor(tagW * colK))
  end
  local iconX = colEdgePad + iconSz * 0.5
  local rankLeft = colEdgePad + iconSz + colGap
  local rankX = rankLeft + rankLblW * 0.5
  local tagRight = rW - colEdgePad
  local tagLeft = tagRight - tagW
  local tagX = tagLeft + tagW * 0.5
  local scoreRight = tagLeft - colGap
  local scoreLeft = scoreRight - scoreW
  local scoreX = scoreLeft + scoreW * 0.5
  local nameLeft = rankLeft + rankLblW + colGap
  local nameRight = math.max(nameLeft + 1, scoreLeft - colGap)
  local nameW = nameRight - nameLeft
  local nameX = nameLeft + nameW * 0.5

  return {
    scale        = scale,
    w            = w,
    h            = h,
    pad          = pad,
    innerW       = innerW,
    closeSize    = closeSize,
    titleH       = titleH,
    titleY       = titleY,
    tabBarH      = tabBarH,
    tabCenterY   = tabCenterY,
    tabGap       = tabGap,
    tabW         = tabW,
    tabH         = tabH,
    scopeBarH    = scopeBarH,
    scopeCenterY = scopeCenterY,
    scopeBtnW    = scopeBtnW,
    scopeBtnH    = scopeBtnH,
    roomBtnX     = roomBtnX,
    globalBtnX   = globalBtnX,
    hintW        = hintW,
    hintX        = hintX,
    listH        = listH,
    listCenterY  = listCenterY,
    itemsMargin  = math.max(2, math.floor(4 * scale)),
    rowW         = rowW,
    actualRowH   = actualRowH,
    rW           = rW,
    rH           = rH,
    iconSz       = iconSz,
    iconX        = iconX,
    rankLblW     = rankLblW,
    rankX        = rankX,
    nameW        = nameW,
    nameX        = nameX,
    scoreW       = scoreW,
    scoreX       = scoreX,
    tagW         = tagW,
    tagX         = tagX,
    fsTitle      = scaled_font(STYLE.FONT_TITLE, scale, 18),
    fsSub        = scaled_font(STYLE.FONT_SUBTITLE, scale, 15),
    fsBody       = scaled_font(STYLE.FONT_BODY, scale, 13),
    fsBadge      = scaled_font(STYLE.FONT_BADGE, scale, 12),
    fsMicro      = scaled_font(STYLE.FONT_MICRO, scale, 11),
  }
end

local function apply_layout_to_nodes(self, layout)
  local nodes = self.nodes
  local api = self._api
  local m = compute_leaderboard_metrics(layout)

  if self._shell and self._shell.relayout then
    self._shell.relayout(layout, {
      w             = m.w,
      h             = m.h,
      pad           = m.pad,
      closeBtnSize  = m.closeSize,
      titleFontSize = m.fsTitle,
      titleY        = m.titleY,
      titleH        = m.titleH,
    })
  end

  nodes.tabStripBg.Position = UiStyle.ToVector2(api, m.w * 0.5, m.tabCenterY)
  nodes.tabStripBg.Size = UiStyle.ToVector2(api, m.innerW, m.tabBarH)

  local activeTab = self._activeTab or "kill"
  for idx, def in ipairs(TAB_DEFS) do
    local tNode = nodes.tabs[def.key]
    if tNode then
      local tabX = m.pad + m.tabGap * idx + m.tabW * (idx - 0.5)
      local isActive = (activeTab == def.key)
      tNode.baseX = tabX
      tNode.baseY = m.tabCenterY
      update_color_btn_rect(
        tNode.btn,
        tabX,
        isActive and (m.tabCenterY + 2) or m.tabCenterY,
        m.tabW,
        m.tabH,
        m.fsBadge,
        api
      )
      if tNode.accentBar then
        tNode.accentBar.Position = UiStyle.ToVector2(api, m.tabW * 0.5, m.tabH - 2)
        tNode.accentBar.Size = UiStyle.ToVector2(api, m.tabW, 4)
      end
    end
  end

  nodes.scopeBar.Position = UiStyle.ToVector2(api, m.w * 0.5, m.scopeCenterY)
  nodes.scopeBar.Size = UiStyle.ToVector2(api, m.innerW, m.scopeBarH)
  update_color_btn_rect(nodes.scopeRoomBtn, m.roomBtnX, m.scopeBarH * 0.5, m.scopeBtnW, m.scopeBtnH, m.fsMicro, api)
  update_color_btn_rect(nodes.scopeGlobalBtn, m.globalBtnX, m.scopeBarH * 0.5, m.scopeBtnW, m.scopeBtnH, m.fsMicro, api)

  nodes.scopeHintLabel.Position = UiStyle.ToVector2(api, m.hintX, m.scopeBarH * 0.5)
  nodes.scopeHintLabel.Size = UiStyle.ToVector2(api, m.hintW, math.max(12, m.scopeBarH - 6))
  nodes.scopeHintLabel.FontSize = m.fsMicro

  if nodes.listBg then
    nodes.listBg.Position = UiStyle.ToVector2(api, m.w * 0.5, m.listCenterY)
    nodes.listBg.Size = UiStyle.ToVector2(api, m.innerW, m.listH)
  end

  nodes.listView.Position = UiStyle.ToVector2(api, m.w * 0.5, m.listCenterY)
  nodes.listView.Size = UiStyle.ToVector2(api, m.innerW, m.listH)
  nodes.listView.ItemsMargin = m.itemsMargin

  local lblH = math.max(10, m.rH - 4)
  for i = 1, MAX_ROWS do
    local rNode = nodes.rows[i]
    if rNode then
      rNode.border.Size = UiStyle.ToVector2(api, m.rowW, m.actualRowH)
      rNode.bg.Position = UiStyle.ToVector2(api, m.rowW * 0.5, m.actualRowH * 0.5)
      rNode.bg.Size = UiStyle.ToVector2(api, m.rW, m.rH)
      rNode.rankIcon.Position = UiStyle.ToVector2(api, m.iconX, m.rH * 0.5)
      rNode.rankIcon.Size = UiStyle.ToVector2(api, m.iconSz, m.iconSz)
      rNode.rankLabel.Position = UiStyle.ToVector2(api, m.rankX, m.rH * 0.5)
      rNode.rankLabel.Size = UiStyle.ToVector2(api, m.rankLblW, lblH)
      rNode.rankLabel.FontSize = m.fsBody
      rNode.nameLabel.Position = UiStyle.ToVector2(api, m.nameX, m.rH * 0.5)
      rNode.nameLabel.Size = UiStyle.ToVector2(api, m.nameW, lblH)
      rNode.nameLabel.FontSize = m.fsBody
      rNode.scoreLabel.Position = UiStyle.ToVector2(api, m.scoreX, m.rH * 0.5)
      rNode.scoreLabel.Size = UiStyle.ToVector2(api, m.scoreW, lblH)
      rNode.scoreLabel.FontSize = m.fsBody
      rNode.tagLabel.Position = UiStyle.ToVector2(api, m.tagX, m.rH * 0.5)
      rNode.tagLabel.Size = UiStyle.ToVector2(api, m.tagW, lblH)
      rNode.tagLabel.FontSize = m.fsMicro
    end
  end

  nodes.emptyHintLabel.Position = UiStyle.ToVector2(api, m.w * 0.5, m.listCenterY)
  nodes.emptyHintLabel.Size = UiStyle.ToVector2(api, m.innerW, math.min(m.listH, 48 * m.scale))
  nodes.emptyHintLabel.FontSize = m.fsSub

  self._layout = layout
end

local function build_view(self, ctx)
  ctx = ctx or {}
  self.ctx = ctx
  self.nodes = { tabs = {}, rows = {} }
  self.cache = { tabs = {}, rows = {} }
  self.conns = {}
  self._isOpen = false
  self._activeTab = "kill"
  self._activeScope = "room"

  local world, rootNode, _, sw, sh, api = resolve_runtime(ctx)
  assert(world and world.CreateUnit, "UiLeaderboardView.Init requires ctx.world with CreateUnit")
  assert(rootNode, "UiLeaderboardView.Init requires ctx.rootNode")

  local layout = UiLayout.Compute(sw, sh)
  local m = compute_leaderboard_metrics(layout)
  local scale = m.scale
  local w = m.w
  local h = m.h
  local pad = m.pad

  local shell = UiStyle.CreateModalShell(world, {
    parent        = rootNode,
    name          = "leaderboards",
    maskName      = "mask_leaderboards",
    panelName     = "panel_leaderboards",
    closeBtnName  = "btn_closeBoards",
    sw            = sw,
    sh            = sh,
    w             = w,
    h             = h,
    pad           = pad,
    scale         = scale,
    closeBtnSize  = m.closeSize,
    titleY        = m.titleY,
    titleH        = m.titleH,
    zOrder        = 65,
    visible       = false,
    title         = "百人转刀 · 排行榜",
    titleFontSize = m.fsTitle,
    onClose       = function()
      self:Close()
    end,
  }, api)
  append_conns(self.conns, shell.conns)
  self._shell = shell

  local panel = shell.panel
  self.nodes.mask = shell.mask
  self.nodes.scrim = shell.scrim
  self.nodes.panel = panel
  self.nodes.btnClose = shell.btnClose
  self.nodes.titleLabel = shell.titleLabel

  local enums = api.Enums
  local hLeft = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Left or nil
  local hRight = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Right or nil

  local tabStripBg = world:CreateUnit("EUIImage", {
    Parent       = panel,
    Name         = "panel_boardTabsBar",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.WOOD_OUTER_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, w * 0.5, m.tabCenterY),
    Size         = UiStyle.ToVector2(api, m.innerW, m.tabBarH),
    TouchEnabled = false,
  })
  self.nodes.tabStripBg = tabStripBg

  for idx, def in ipairs(TAB_DEFS) do
    local tabX = pad + m.tabGap * idx + m.tabW * (idx - 0.5)
    local btnHandle = UiStyle.CreateColorBtn(world, {
      parent     = panel,
      name       = "btn_tab_" .. def.key,
      x          = tabX,
      y          = m.tabCenterY,
      w          = m.tabW,
      h          = m.tabH,
      color      = STYLE.TAB_BG_DEEP_COLOR,
      pressColor = STYLE.TAB_BG_RISE_COLOR,
      text       = def.label,
      textColor  = STYLE.TXT_MUTED_COLOR,
      fontSize   = m.fsBadge,
      zOrder     = 3,
      onClick    = function()
        self._activeTab = def.key
        render_board(self)
        if self.ctx and self.ctx.onSelectTab then
          self.ctx.onSelectTab(def.key)
        end
      end,
    }, api)
    append_conns(self.conns, btnHandle.conns)

    local accentBar = world:CreateUnit("EUIImage", {
      Parent       = btnHandle.root,
      Name         = "bar_tabAccent_" .. def.key,
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, STYLE.TAB_ACCENT_BAR_COLOR),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, m.tabW * 0.5, m.tabH - 2),
      Size         = UiStyle.ToVector2(api, m.tabW, 4),
      Visible      = false,
      TouchEnabled = false,
      LocalZOrder  = 4,
    })

    self.nodes.tabs[def.key] = {
      btn       = btnHandle,
      accentBar = accentBar,
      baseX     = tabX,
      baseY     = m.tabCenterY,
    }
    self.cache.tabs[def.key] = {}
  end

  local scopeBar = world:CreateUnit("EUIImage", {
    Parent       = panel,
    Name         = "panel_scopeBar",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.PARCHMENT_INSET_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, w * 0.5, m.scopeCenterY),
    Size         = UiStyle.ToVector2(api, m.innerW, m.scopeBarH),
    TouchEnabled = false,
  })
  self.nodes.scopeBar = scopeBar

  local roomBtn = UiStyle.CreateColorBtn(world, {
    parent     = scopeBar,
    name       = "btn_scope_room",
    x          = m.roomBtnX,
    y          = m.scopeBarH * 0.5,
    w          = m.scopeBtnW,
    h          = m.scopeBtnH,
    color      = STYLE.BTN_CTA_GOLD_COLOR,
    pressColor = STYLE.BTN_CTA_GOLD_PRESS,
    text       = "本局实时 Top10",
    textColor  = STYLE.TXT_INK_COLOR,
    fontSize   = m.fsMicro,
    onClick    = function()
      self._activeScope = "room"
      render_board(self)
    end,
  }, api)
  append_conns(self.conns, roomBtn.conns)
  self.nodes.scopeRoomBtn = roomBtn

  local globalBtn = UiStyle.CreateColorBtn(world, {
    parent     = scopeBar,
    name       = "btn_scope_global",
    x          = m.globalBtnX,
    y          = m.scopeBarH * 0.5,
    w          = m.scopeBtnW,
    h          = m.scopeBtnH,
    color      = STYLE.TAB_BG_DEEP_COLOR,
    pressColor = STYLE.BTN_CTA_GOLD_PRESS,
    text       = "全服历史 Top10",
    textColor  = STYLE.TXT_MUTED_COLOR,
    fontSize   = m.fsMicro,
    onClick    = function()
      self._activeScope = "global"
      render_board(self)
    end,
  }, api)
  append_conns(self.conns, globalBtn.conns)
  self.nodes.scopeGlobalBtn = globalBtn

  self.nodes.scopeHintLabel = UiStyle.CreateLabel(world, {
    parent       = scopeBar,
    name         = "label_scopeHint",
    text         = "本局战绩排行",
    x            = m.hintX,
    y            = m.scopeBarH * 0.5,
    w            = m.hintW,
    h            = math.max(12, m.scopeBarH - 6),
    fontSize     = m.fsMicro,
    textColor    = STYLE.TXT_MUTED_COLOR,
    hAlign       = hRight,
    touchEnabled = false,
  }, api)

  -- 列表与空态区域铺设实色底板，避免 ASSET_MODAL_LIGHT 在高画幅下 9-slice 拉伸露出透底横缝
  local listBg = world:CreateUnit("EUIImage", {
    Parent       = panel,
    Name         = "panel_boardListBg",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.PARCHMENT_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, w * 0.5, m.listCenterY),
    Size         = UiStyle.ToVector2(api, m.innerW, m.listH),
    TouchEnabled = false,
    LocalZOrder  = 1,
  })
  self.nodes.listBg = listBg

  local listDesc = {
    Parent              = panel,
    Name                = "list_boardRows",
    BackgroundImage     = STYLE.ASSET_SOLID,
    BackgroundOpacity   = 0,
    Position            = UiStyle.ToVector2(api, w * 0.5, m.listCenterY),
    Size                = UiStyle.ToVector2(api, m.innerW, m.listH),
    ItemsMargin         = m.itemsMargin,
    BounceEnabled       = true,
    ClippingEnabled     = true,
    ScrollEnabled       = true,
    SwallowTouchEnabled = true,
    LocalZOrder         = 2,
  }
  if enums and enums.EUIScrollDirection then
    listDesc.ScrollDirection = enums.EUIScrollDirection.Vertical
  end
  if enums and enums.EUIListviewGravity then
    listDesc.ListviewGravity = enums.EUIListviewGravity.Left
  end

  local listView = world:CreateUnit("EUIListView", listDesc)
  self.nodes.listView = listView

  local lblH = math.max(10, m.rH - 4)
  for i = 1, MAX_ROWS do
    local initRowColor = (i % 2 == 0) and ROW_EVEN_BG_COLOR or ROW_ODD_BG_COLOR
    local border = world:CreateUnit("EUIImage", {
      Parent       = listView,
      Name         = "row_board_" .. tostring(i),
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, initRowColor),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, 0, 0),
      Size         = UiStyle.ToVector2(api, m.rowW, m.actualRowH),
      Visible      = false,
      TouchEnabled = false,
    })

    local rowBg = world:CreateUnit("EUIImage", {
      Parent       = border,
      Name         = "row_boardBg_" .. tostring(i),
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, initRowColor),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, m.rowW * 0.5, m.actualRowH * 0.5),
      Size         = UiStyle.ToVector2(api, m.rW, m.rH),
      TouchEnabled = false,
    })

    local rankIcon = world:CreateUnit("EUIImage", {
      Parent       = rowBg,
      Name         = "img_rowRankIcon_" .. tostring(i),
      Image        = STYLE.ASSET_CROWN,
      Position     = UiStyle.ToVector2(api, m.iconX, m.rH * 0.5),
      Size         = UiStyle.ToVector2(api, m.iconSz, m.iconSz),
      Visible      = false,
      TouchEnabled = false,
    })

    local rankLabel = UiStyle.CreateLabel(world, {
      parent       = rowBg,
      name         = "label_rowRank_" .. tostring(i),
      text         = "#" .. tostring(i),
      x            = m.rankX,
      y            = m.rH * 0.5,
      w            = m.rankLblW,
      h            = lblH,
      fontSize     = m.fsBody,
      textColor    = STYLE.TXT_INK_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)

    local nameLabel = UiStyle.CreateLabel(world, {
      parent       = rowBg,
      name         = "label_rowName_" .. tostring(i),
      text         = "",
      x            = m.nameX,
      y            = m.rH * 0.5,
      w            = m.nameW,
      h            = lblH,
      fontSize     = m.fsBody,
      textColor    = STYLE.TXT_INK_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)

    local scoreLabel = UiStyle.CreateLabel(world, {
      parent       = rowBg,
      name         = "label_rowScore_" .. tostring(i),
      text         = "0",
      x            = m.scoreX,
      y            = m.rH * 0.5,
      w            = m.scoreW,
      h            = lblH,
      fontSize     = m.fsBody,
      textColor    = STYLE.TXT_INK_COLOR,
      hAlign       = hRight,
      touchEnabled = false,
    }, api)

    local tagLabel = UiStyle.CreateLabel(world, {
      parent       = rowBg,
      name         = "label_rowTag_" .. tostring(i),
      text         = "",
      x            = m.tagX,
      y            = m.rH * 0.5,
      w            = m.tagW,
      h            = lblH,
      fontSize     = m.fsMicro,
      textColor    = STYLE.TXT_MUTED_COLOR,
      hAlign       = hRight,
      touchEnabled = false,
    }, api)

    self.nodes.rows[i] = {
      root       = border,
      border     = border,
      bg         = rowBg,
      rankIcon   = rankIcon,
      rankLabel  = rankLabel,
      nameLabel  = nameLabel,
      scoreLabel = scoreLabel,
      tagLabel   = tagLabel,
    }
    self.cache.rows[i] = {}
  end

  self.nodes.emptyHintLabel = UiStyle.CreateLabel(world, {
    parent       = panel,
    name         = "label_boardEmptyHint",
    text         = "暂无排行数据，参与战斗后刷新",
    x            = w * 0.5,
    y            = m.listCenterY,
    w            = m.innerW,
    h            = math.min(m.listH, 48 * scale),
    fontSize     = m.fsSub,
    textColor    = STYLE.TXT_MUTED_COLOR,
    visible      = false,
    touchEnabled = false,
    zOrder       = 3,
  }, api)

  self._api = api
  self._layout = layout
end

function UiLeaderboardView.ComputeLayout(sw, sh)
  return UiLayout.Compute(sw, sh)
end

function UiLeaderboardView:ApplyLayout(layoutOrSw, sh)
  if not self.nodes then
    return false
  end
  local layout
  if type(layoutOrSw) == "table" and layoutOrSw.sw and layoutOrSw.sh and layoutOrSw.leaderboard then
    layout = layoutOrSw
  else
    layout = UiLayout.Compute(layoutOrSw, sh)
  end
  apply_layout_to_nodes(self, layout)
  return true
end

function UiLeaderboardView:Init(ctx)
  self:Destroy()
  build_view(self, ctx)
end

function UiLeaderboardView:Destroy()
  if self.conns then
    disconnect_all(self.conns)
  end
  if self.nodes and self.nodes.mask and self.nodes.mask.RemoveFromParent then
    pcall(self.nodes.mask.RemoveFromParent, self.nodes.mask)
  end
  self.nodes = nil
  self.cache = nil
  self.conns = nil
  self.ctx = nil
  self._api = nil
  self._shell = nil
  self._layout = nil
  self._isOpen = false
  self._lastBoardState = nil
  self._lastLocalUserId = nil
end

function UiLeaderboardView:UpdateLeaderboards(boardState, localUserId)
  if boardState ~= nil then
    self._lastBoardState = boardState
  end
  if localUserId ~= nil then
    self._lastLocalUserId = localUserId
  end
  if not self.nodes then
    return
  end
  render_board(self)
end

function UiLeaderboardView:Open(tabKey)
  if tabKey and VALID_TABS[tabKey] then
    self._activeTab = tabKey
  end
  local changed = (self._isOpen ~= true)
  self._isOpen = true
  if self.nodes then
    set_dirty(self.cache, "modalVisible", true, self.nodes.mask, "Visible")
    render_board(self)
  end
  if changed and self.ctx and type(self.ctx.onVisibilityChange) == "function" then
    pcall(self.ctx.onVisibilityChange, true)
  end
end

function UiLeaderboardView:OpenTab(tabKey)
  return self:Open(tabKey)
end

function UiLeaderboardView:Close()
  local changed = (self._isOpen == true)
  self._isOpen = false
  if self.nodes then
    set_dirty(self.cache, "modalVisible", false, self.nodes.mask, "Visible")
  end
  if changed and self.ctx and type(self.ctx.onVisibilityChange) == "function" then
    pcall(self.ctx.onVisibilityChange, false)
  end
end

function UiLeaderboardView:IsOpen()
  return self._isOpen == true
end

return UiLeaderboardView
