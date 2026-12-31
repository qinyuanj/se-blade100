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

local SCOPE_HINT_ROOM = "本局战绩排行"
local SCOPE_HINT_GLOBAL = "全服历史排行 · 约 10 分钟同步"
local MAX_DISPLAY_SCORE = 9007199254740991
local HINT_LINE_HEIGHT_RATIO = 1.35
local MIN_HINT_FONT_SIZE = 10
local MIN_SCOPE_BTN_HEIGHT = 14
local MIN_STACKED_BTN_HEIGHT = 16
local STACKED_BTN_MAX_HEIGHT = 22
local STACKED_BTN_ROW_HEIGHT = 42
local SCOPE_BAR_MIN_HEIGHT = 18
local MIN_STACKED_HINT_HEIGHT = 12
local STACKED_BTN_HEIGHT_INSET_PER_SCALE = 8
local STACKED_ROW_GAP_MAX = 4
local STACKED_BAR_PADDING_V_RATIO = 3

local RANK_SILVER_COLOR = { r = 192, g = 204, b = 218, a = 255, _euiKind = "Color" }
local RANK_BRONZE_COLOR = { r = 205, g = 138, b = 72,  a = 255, _euiKind = "Color" }

local scaled_font = EuiPrimitives.scaled_font
local to_int = EuiPrimitives.to_trunc_int
local append_conns = EuiPrimitives.append_conns
local disconnect_all = EuiPrimitives.disconnect_all
local resolve_runtime = EuiPrimitives.resolve_runtime
local set_dirty = EuiPrimitives.set_dirty
local set_dirty_color = EuiPrimitives.set_dirty_color
local set_position = EuiPrimitives.set_position
local set_size = EuiPrimitives.set_size
local set_rect = EuiPrimitives.set_rect
local relayout_label = EuiPrimitives.relayout_label
local relayout_color_btn = EuiPrimitives.relayout_color_btn

local function is_non_empty_string(value)
  return type(value) == "string" and value ~= ""
end

local function safe_id_string(value)
  local valueType = type(value)
  if valueType == "string" then
    return value ~= "" and value or nil
  end
  if valueType == "number" and EuiPrimitives.is_finite_number(value) then
    return tostring(value)
  end
  return nil
end

local function safe_score_int(value)
  local score = to_int(value)
  if score > MAX_DISPLAY_SCORE then
    return MAX_DISPLAY_SCORE
  end
  if score < -MAX_DISPLAY_SCORE then
    return -MAX_DISPLAY_SCORE
  end
  return score
end

local function row_identity(row)
  local rankKeyStr = safe_id_string(row.rank_key)
  local userIdStr = safe_id_string(row.userId)
  return rankKeyStr, userIdStr, userIdStr or rankKeyStr
end

local function resolve_rank(value, fallback)
  local rank = to_int(value)
  if rank < 1 then
    return fallback
  end
  return rank
end

local function collect_room_names(boardState)
  local map = {}
  if not boardState then
    return map
  end
  local function add_name(key, name)
    local keyStr = safe_id_string(key)
    if keyStr ~= nil and is_non_empty_string(name) and name ~= keyStr then
      map[keyStr] = name
    end
  end
  local function add_rows(rows)
    if type(rows) ~= "table" then
      return
    end
    for _, r in ipairs(rows) do
      if type(r) == "table" then
        add_name(r.userId, r.name)
        add_name(r.rank_key, r.name)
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
  if type(boardState.leader) == "table" then
    add_name(boardState.leader.userId, boardState.leader.name)
    add_name(boardState.leader.rank_key, boardState.leader.name)
  end
  return map
end

local function resolve_display_name(row, roomNameById)
  local rankKeyStr, userIdStr = row_identity(row)
  if is_non_empty_string(row.name) and row.name ~= rankKeyStr and row.name ~= userIdStr then
    return row.name
  end
  if rankKeyStr ~= nil then
    local roomName = roomNameById[rankKeyStr]
    if is_non_empty_string(roomName) then
      return roomName
    end
  end
  if userIdStr ~= nil then
    local roomName = roomNameById[userIdStr]
    if is_non_empty_string(roomName) then
      return roomName
    end
  end
  if rankKeyStr ~= nil then
    return rankKeyStr
  end
  if userIdStr ~= nil then
    return userIdStr
  end
  return "未知玩家"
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
  self._layoutCache = nil
  self.conns = nil
  self._isOpen = false
  self._activeTab = "kill"
  self._activeScope = "room"
  self._lastBoardState = nil
  self._lastLocalUserId = nil
  self._renderSerial = 0
  return self
end

local function render_board(self)
  if not self.nodes then
    return
  end
  self._renderSerial = (self._renderSerial or 0) + 1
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
          isActive and STYLE.ICE_ORANGE_COLOR or STYLE.ICE_DEEP_BG_COLOR,
          isActive and STYLE.ICE_ORANGE_PRESS_COLOR or STYLE.ICE_DEEP_MID_COLOR
        )
        if tNode.btn.label then
          tNode.btn.label.TextColor = UiStyle.ToColor(api, STYLE.ICE_SNOW_TEXT_COLOR)
        end
        if tNode.accentBar then
          tNode.accentBar.Visible = isActive
        end
        if tNode.btn.root then
          set_position(
            self._layoutCache,
            "tab_" .. def.key .. "_root_pos",
            tNode.btn.root,
            tNode.baseX,
            isActive and (tNode.baseY + 2) or tNode.baseY,
            api,
            0.5
          )
        end
      end
    end
  end

  local isRoom = (scope == "room")
  if cache._appliedRoomScope ~= isRoom then
    cache._appliedRoomScope = isRoom
    nodes.scopeRoomBtn.setColor(
      isRoom and STYLE.ICE_ORANGE_COLOR or STYLE.ICE_DEEP_BG_COLOR,
      isRoom and STYLE.ICE_ORANGE_PRESS_COLOR or STYLE.ICE_DEEP_MID_COLOR
    )
    nodes.scopeGlobalBtn.setColor(
      (not isRoom) and STYLE.ICE_ORANGE_COLOR or STYLE.ICE_DEEP_BG_COLOR,
      (not isRoom) and STYLE.ICE_ORANGE_PRESS_COLOR or STYLE.ICE_DEEP_MID_COLOR
    )
    if nodes.scopeRoomBtn.label then
      nodes.scopeRoomBtn.label.TextColor = UiStyle.ToColor(api, STYLE.ICE_SNOW_TEXT_COLOR)
    end
    if nodes.scopeGlobalBtn.label then
      nodes.scopeGlobalBtn.label.TextColor = UiStyle.ToColor(api, STYLE.ICE_SNOW_TEXT_COLOR)
    end
  end

  local scopeHintTxt = isRoom and SCOPE_HINT_ROOM or SCOPE_HINT_GLOBAL
  set_dirty(cache, "scopeHint", scopeHintTxt, nodes.scopeHintLabel, "Text")

  local rows = resolve_board_rows(boardState, tab, scope)
  local rowCount = #rows
  local rowLimit = math.min(rowCount, MAX_ROWS)
  local hasRows = false
  for i = 1, rowLimit do
    if type(rows[i]) == "table" then
      hasRows = true
      break
    end
  end
  set_dirty(cache, "listVisible", hasRows, nodes.listView, "Visible")
  set_dirty(cache, "emptyHintVisible", not hasRows, nodes.emptyHintLabel, "Visible")

  local roomNameById = collect_room_names(boardState)
  local localUidStr = safe_id_string(localUserId)
  local leaderUidStr = nil
  if isRoom and type(boardState) == "table" then
    local luid = boardState.leaderUserId or (boardState.leader and boardState.leader.userId)
    leaderUidStr = safe_id_string(luid)
  end
  local scoreUnit = (tab == "kill") and "击杀" or "复活"

  for i = 1, MAX_ROWS do
    local rNode = nodes.rows[i]
    local rCache = cache.rows[i]
    local row = rows[i]

    if type(row) ~= "table" then
      set_dirty(rCache, "visible", false, rNode.root, "Visible")
    else
      set_dirty(rCache, "visible", true, rNode.root, "Visible")

      local rankNum = resolve_rank(row.rank, i)
      local rankKeyStr, userIdStr, uidStr = row_identity(row)
      uidStr = uidStr or ""
      local isSelf = (localUidStr ~= nil)
        and ((userIdStr ~= nil and userIdStr == localUidStr)
          or (rankKeyStr ~= nil and rankKeyStr == localUidStr))
      local displayName = resolve_display_name(row, roomNameById)
      local nameText = isSelf and (displayName .. " (你)") or displayName
      local scoreText = string.format("%d %s", safe_score_int(row.score), scoreUnit)

      local isLeaderRow = false
      if isRoom then
        if row.isLeader ~= nil then
          isLeaderRow = (row.isLeader == true)
        elseif leaderUidStr ~= nil then
          isLeaderRow = (uidStr == leaderUidStr) or (rankKeyStr ~= nil and rankKeyStr == leaderUidStr)
        end
      end
      local tagText = ""
      local tagColor = STYLE.ICE_SNOW_TEXT_COLOR
      local tagColorTag = "muted"
      if isLeaderRow then
        tagText = "榜首"
        tagColor = STYLE.ICE_ORANGE_COLOR
        tagColorTag = "leader"
      elseif isSelf then
        tagText = "我"
        tagColor = STYLE.ICE_GOLD_COLOR
        tagColorTag = "self"
      end

      local isEvenRow = (i % 2 == 0)
      local baseRowColor = isEvenRow and STYLE.ICE_ROW_ALT_BG_COLOR or STYLE.ICE_DEEP_BG_COLOR
      local baseRowTag = isEvenRow and "even" or "odd"
      local bgTag = isSelf and "self" or ((rankNum == 1) and "top1" or baseRowTag)
      local bgColor = isSelf and STYLE.ROW_SELF_BG_COLOR or ((rankNum == 1) and STYLE.ICE_DEEP_MID_COLOR or baseRowColor)
      set_dirty_color(rCache, "bgColor", bgColor, bgTag, rNode.bg, "Color", api)

      local borderTag = isSelf and "self" or ((rankNum == 1) and "top1" or baseRowTag)
      local borderColor = isSelf and STYLE.ICE_GOLD_COLOR or ((rankNum == 1) and STYLE.ICE_ORANGE_COLOR or baseRowColor)
      set_dirty_color(rCache, "borderColor", borderColor, borderTag, rNode.border, "Color", api)

      local rankColor = STYLE.ICE_SNOW_TEXT_COLOR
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

local function compute_leaderboard_metrics(layout, scope)
  local scale = layout.scale or 1.0
  local isRoomScope = (scope == nil or scope == "room")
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

  local fsMicro = scaled_font(STYLE.FONT_MICRO, scale, 11)
  local availBodyH = math.max(12, tabStripTopY - pad)
  local tabBarH = lb.tabBarH
  local scopeBarH = math.floor(52 * scale)
  local secGap = math.floor(6 * scale)
  local listGap = math.floor(8 * scale)

  local scopeEdgePad = math.min(12 * scale, innerW * 0.04)
  local scopeBtnGap = math.min(8 * scale, innerW * 0.025)
  local scopeBtnW = math.max(1, math.min(math.floor(196 * scale), math.floor((innerW - 2 * scopeEdgePad - scopeBtnGap) * 0.42)))
  local globalRight = scopeEdgePad + 2 * scopeBtnW + scopeBtnGap
  local singleHintW = math.max(1, innerW - globalRight - scopeEdgePad - scopeBtnGap)
  local hintNeedW = EuiPrimitives.estimate_text_width(SCOPE_HINT_GLOBAL, fsMicro)
  local stackedHint = (not isRoomScope) and (singleHintW < hintNeedW)

  local stackedHintH = 0
  local stackedBtnH = 0
  local stackedRowGap = 0
  local stackedContentH = 0
  if stackedHint then
    stackedHintH = math.max(MIN_STACKED_HINT_HEIGHT, math.ceil(fsMicro * HINT_LINE_HEIGHT_RATIO))
    stackedRowGap = math.max(2, math.floor(STACKED_ROW_GAP_MAX * scale))
    local btnRowH = math.max(STACKED_BTN_MAX_HEIGHT, math.floor(STACKED_BTN_ROW_HEIGHT * scale))
    stackedBtnH = math.max(MIN_STACKED_BTN_HEIGHT, btnRowH - math.floor(STACKED_BTN_HEIGHT_INSET_PER_SCALE * scale))
    stackedContentH = stackedBtnH + stackedRowGap + stackedHintH
    local stackedPadV = math.max(2, math.floor(STACKED_BAR_PADDING_V_RATIO * scale))
    scopeBarH = math.max(scopeBarH, stackedContentH + 2 * stackedPadV)
  end

  local minListH = math.min(math.max(48, math.floor(80 * scale)), availBodyH * 0.45)
  local chromeNeed = tabBarH + secGap + scopeBarH + listGap
  local minScopeBarH = stackedHint and scopeBarH or SCOPE_BAR_MIN_HEIGHT
  if chromeNeed + minListH > availBodyH then
    local k = math.max(0.1, (availBodyH - minListH) / math.max(1, chromeNeed))
    tabBarH = math.max(18, math.floor(tabBarH * k))
    scopeBarH = math.max(minScopeBarH, math.floor(scopeBarH * k))
    secGap = math.max(2, math.floor(secGap * k))
    listGap = math.max(2, math.floor(listGap * k))
  end

  local tabCenterY = tabStripTopY - tabBarH * 0.5
  local tabGap = math.min(math.floor(6 * scale), math.floor(innerW * 0.02))
  local tabW = math.max(1, math.floor((innerW - tabGap * (#TAB_DEFS + 1)) / #TAB_DEFS))
  local tabH = math.max(16, math.min(tabBarH - 4, math.max(32, tabBarH - math.floor(8 * scale))))

  local scopeTopY = tabStripTopY - tabBarH - secGap
  local scopeCenterY = scopeTopY - scopeBarH * 0.5
  local roomBtnX = scopeEdgePad + scopeBtnW * 0.5
  local globalBtnX = scopeEdgePad + scopeBtnW + scopeBtnGap + scopeBtnW * 0.5
  local scopeBtnH
  local scopeBtnCenterY
  local hintW
  local hintX
  local scopeHintH
  local scopeHintCenterY
  local fsHint = fsMicro
  if stackedHint then
    scopeBtnH = stackedBtnH
    scopeHintH = stackedHintH
    hintW = math.max(1, innerW - 2 * scopeEdgePad)
    hintX = innerW * 0.5
    local contentBottom = (scopeBarH - stackedContentH) * 0.5
    scopeHintCenterY = contentBottom + scopeHintH * 0.5
    scopeBtnCenterY = contentBottom + scopeHintH + stackedRowGap + scopeBtnH * 0.5
    while fsHint > MIN_HINT_FONT_SIZE and EuiPrimitives.estimate_text_width(SCOPE_HINT_GLOBAL, fsHint) > hintW do
      fsHint = fsHint - 1
    end
  else
    scopeBtnH = math.max(MIN_SCOPE_BTN_HEIGHT, math.min(scopeBarH - 2, math.max(32, scopeBarH - math.floor(10 * scale))))
    hintW = singleHintW
    hintX = globalRight + scopeBtnGap + hintW * 0.5
    scopeHintH = math.max(12, scopeBarH - 6)
    scopeBtnCenterY = scopeBarH * 0.5
    scopeHintCenterY = scopeBarH * 0.5
  end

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
    scopeBtnCenterY = scopeBtnCenterY,
    roomBtnX     = roomBtnX,
    globalBtnX   = globalBtnX,
    hintW        = hintW,
    hintX        = hintX,
    scopeHintH   = scopeHintH,
    scopeHintCenterY = scopeHintCenterY,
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
    fsMicro      = fsMicro,
    fsHint       = fsHint,
  }
end

local function apply_layout_to_nodes(self, layout)
  local nodes = self.nodes
  local api = self._api
  local layoutCache = self._layoutCache
  local m = compute_leaderboard_metrics(layout, self._activeScope or "room")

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

  set_rect(layoutCache, "tabStripBg", nodes.tabStripBg, m.w * 0.5, m.tabCenterY, m.innerW, m.tabBarH, api)

  local activeTab = self._activeTab or "kill"
  for idx, def in ipairs(TAB_DEFS) do
    local tNode = nodes.tabs[def.key]
    if tNode then
      local tabX = m.pad + m.tabGap * idx + m.tabW * (idx - 0.5)
      local isActive = (activeTab == def.key)
      tNode.baseX = tabX
      tNode.baseY = m.tabCenterY
      relayout_color_btn(
        layoutCache,
        "tab_" .. def.key,
        tNode.btn,
        tabX,
        isActive and (m.tabCenterY + 2) or m.tabCenterY,
        m.tabW,
        m.tabH,
        m.fsBadge,
        api
      )
      set_rect(layoutCache, "tabAccent_" .. def.key, tNode.accentBar, m.tabW * 0.5, m.tabH - 2, m.tabW, 4, api)
    end
  end

  set_rect(layoutCache, "scopeBar", nodes.scopeBar, m.w * 0.5, m.scopeCenterY, m.innerW, m.scopeBarH, api)
  relayout_color_btn(layoutCache, "scopeRoomBtn", nodes.scopeRoomBtn, m.roomBtnX, m.scopeBtnCenterY, m.scopeBtnW, m.scopeBtnH, m.fsMicro, api)
  relayout_color_btn(layoutCache, "scopeGlobalBtn", nodes.scopeGlobalBtn, m.globalBtnX, m.scopeBtnCenterY, m.scopeBtnW, m.scopeBtnH, m.fsMicro, api)

  relayout_label(layoutCache, "scopeHintLabel", nodes.scopeHintLabel, m.hintX, m.scopeHintCenterY, m.hintW, m.scopeHintH, m.fsHint, api)

  set_rect(layoutCache, "listBg", nodes.listBg, m.w * 0.5, m.listCenterY, m.innerW, m.listH, api)

  set_rect(layoutCache, "listView", nodes.listView, m.w * 0.5, m.listCenterY, m.innerW, m.listH, api)
  set_dirty(layoutCache, "listItemsMargin", m.itemsMargin, nodes.listView, "ItemsMargin")

  local lblH = math.max(10, m.rH - 4)
  for i = 1, MAX_ROWS do
    local rNode = nodes.rows[i]
    if rNode then
      local rp = "row_" .. i
      set_size(layoutCache, rp .. "_border_sz", rNode.border, m.rowW, m.actualRowH, api)
      set_rect(layoutCache, rp .. "_bg", rNode.bg, m.rowW * 0.5, m.actualRowH * 0.5, m.rW, m.rH, api)
      set_rect(layoutCache, rp .. "_rankIcon", rNode.rankIcon, m.iconX, m.rH * 0.5, m.iconSz, m.iconSz, api)
      relayout_label(layoutCache, rp .. "_rankLbl", rNode.rankLabel, m.rankX, m.rH * 0.5, m.rankLblW, lblH, m.fsBody, api)
      relayout_label(layoutCache, rp .. "_nameLbl", rNode.nameLabel, m.nameX, m.rH * 0.5, m.nameW, lblH, m.fsBody, api)
      relayout_label(layoutCache, rp .. "_scoreLbl", rNode.scoreLabel, m.scoreX, m.rH * 0.5, m.scoreW, lblH, m.fsBody, api)
      relayout_label(layoutCache, rp .. "_tagLbl", rNode.tagLabel, m.tagX, m.rH * 0.5, m.tagW, lblH, m.fsMicro, api)
    end
  end

  relayout_label(layoutCache, "emptyHintLabel", nodes.emptyHintLabel, m.w * 0.5, m.listCenterY, m.innerW, math.min(m.listH, 48 * m.scale), m.fsSub, api)

  self._layout = layout
end

local function build_view(self, ctx)
  ctx = ctx or {}
  self.ctx = ctx
  self.nodes = { tabs = {}, rows = {} }
  self.cache = { tabs = {}, rows = {} }
  self._layoutCache = {}
  self.conns = {}
  self._isOpen = false
  self._activeTab = "kill"
  self._activeScope = "room"

  local world, rootNode, _, sw, sh, api = resolve_runtime(ctx)
  assert(world and world.CreateUnit, "UiLeaderboardView.Init requires ctx.world with CreateUnit")
  assert(rootNode, "UiLeaderboardView.Init requires ctx.rootNode")

  local layout = ctx.layout
  if not (type(layout) == "table" and layout.leaderboard and layout.sw and layout.sh) then
    layout = UiLayout.Compute(sw, sh)
  end
  self._layout = nil
  local m = compute_leaderboard_metrics(layout, self._activeScope or "room")
  sw = layout.sw
  sh = layout.sh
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
    modalImage    = STYLE.ASSET_SOLID,
    panelColor    = STYLE.ICE_DEEP_BG_COLOR,
    stretchArea   = STYLE.SA_PANEL,
    scrimColor    = STYLE.ICE_SCRIM_COLOR,
    scrimTouchEnabled = false,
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
  if shell.titleLabel then
    shell.titleLabel.TextColor = UiStyle.ToColor(api, STYLE.ICE_SNOW_TEXT_COLOR)
    shell.titleLabel.OutlineEnabled = true
    shell.titleLabel.OutlineColor = UiStyle.ToColor(api, STYLE.ICE_OUTLINE_COLOR)
    shell.titleLabel.OutlineWidth = 2
  end

  local panel = shell.panel
  self.nodes.mask = shell.mask
  self.nodes.scrim = shell.scrim
  self.nodes.panel = panel
  self.nodes.btnClose = shell.btnClose
  self.nodes.titleLabel = shell.titleLabel

  local enums = api.Enums
  local hLeft = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Left or nil
  local hRight = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Right or nil

  local tabStripBg = EuiPrimitives.create_unit(world, "EUIImage", {
    Parent       = panel,
    Name         = "panel_boardTabsBar",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.ICE_DEEP_MID_COLOR),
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
      color      = STYLE.ICE_DEEP_BG_COLOR,
      pressColor = STYLE.ICE_DEEP_MID_COLOR,
      text       = def.label,
      textColor  = STYLE.ICE_SNOW_TEXT_COLOR,
      outlineEnabled = true,
      outlineColor   = STYLE.ICE_OUTLINE_COLOR,
      outlineWidth   = 2,
      pressScale     = 0.94,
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

    local accentBar = EuiPrimitives.create_unit(world, "EUIImage", {
      Parent       = btnHandle.root,
      Name         = "bar_tabAccent_" .. def.key,
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, STYLE.ICE_GOLD_COLOR),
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

  local scopeBar = EuiPrimitives.create_unit(world, "EUIImage", {
    Parent       = panel,
    Name         = "panel_scopeBar",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.ICE_DEEP_MID_COLOR),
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
    y          = m.scopeBtnCenterY,
    w          = m.scopeBtnW,
    h          = m.scopeBtnH,
    color      = STYLE.ICE_ORANGE_COLOR,
    pressColor = STYLE.ICE_ORANGE_PRESS_COLOR,
    text       = "本局实时 Top10",
    textColor  = STYLE.ICE_SNOW_TEXT_COLOR,
    outlineEnabled = true,
    outlineColor   = STYLE.ICE_OUTLINE_COLOR,
    outlineWidth   = 2,
    pressScale     = 0.94,
    fontSize   = m.fsMicro,
    onClick    = function()
      self._activeScope = "room"
      if self._layout then
        self:ApplyLayout(self._layout)
      end
      render_board(self)
    end,
  }, api)
  append_conns(self.conns, roomBtn.conns)
  self.nodes.scopeRoomBtn = roomBtn

  local globalBtn = UiStyle.CreateColorBtn(world, {
    parent     = scopeBar,
    name       = "btn_scope_global",
    x          = m.globalBtnX,
    y          = m.scopeBtnCenterY,
    w          = m.scopeBtnW,
    h          = m.scopeBtnH,
    color      = STYLE.ICE_DEEP_BG_COLOR,
    pressColor = STYLE.ICE_DEEP_MID_COLOR,
    text       = "全服历史 Top10",
    textColor  = STYLE.ICE_SNOW_TEXT_COLOR,
    outlineEnabled = true,
    outlineColor   = STYLE.ICE_OUTLINE_COLOR,
    outlineWidth   = 2,
    pressScale     = 0.94,
    fontSize   = m.fsMicro,
    onClick    = function()
      self._activeScope = "global"
      if self._layout then
        self:ApplyLayout(self._layout)
      end
      render_board(self)
    end,
  }, api)
  append_conns(self.conns, globalBtn.conns)
  self.nodes.scopeGlobalBtn = globalBtn

  self.nodes.scopeHintLabel = UiStyle.CreateLabel(world, {
    parent       = scopeBar,
    name         = "label_scopeHint",
    text         = SCOPE_HINT_ROOM,
    x            = m.hintX,
    y            = m.scopeHintCenterY,
    w            = m.hintW,
    h            = m.scopeHintH,
    fontSize     = m.fsHint,
    textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
    outlineEnabled = true,
    outlineColor   = STYLE.ICE_OUTLINE_COLOR,
    outlineWidth   = 2,
    hAlign       = hRight,
    touchEnabled = false,
  }, api)

  -- 列表与空态区域铺设实色底板，避免 ASSET_MODAL_LIGHT 在高画幅下 9-slice 拉伸露出透底横缝
  local listBg = EuiPrimitives.create_unit(world, "EUIImage", {
    Parent       = panel,
    Name         = "panel_boardListBg",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.ICE_DEEP_MID_COLOR),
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

  local listView = EuiPrimitives.create_unit(world, "EUIListView", listDesc)
  self.nodes.listView = listView

  local lblH = math.max(10, m.rH - 4)
  for i = 1, MAX_ROWS do
    local initRowColor = (i % 2 == 0) and STYLE.ICE_ROW_ALT_BG_COLOR or STYLE.ICE_DEEP_BG_COLOR
    local border = EuiPrimitives.create_unit(world, "EUIImage", {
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

    local rowBg = EuiPrimitives.create_unit(world, "EUIImage", {
      Parent       = border,
      Name         = "row_boardBg_" .. tostring(i),
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, initRowColor),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, m.rowW * 0.5, m.actualRowH * 0.5),
      Size         = UiStyle.ToVector2(api, m.rW, m.rH),
      TouchEnabled = false,
    })

    local rankIcon = EuiPrimitives.create_unit(world, "EUIImage", {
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
      textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
      outlineEnabled = true,
      outlineColor   = STYLE.ICE_OUTLINE_COLOR,
      outlineWidth   = 2,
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
      textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
      outlineEnabled = true,
      outlineColor   = STYLE.ICE_OUTLINE_COLOR,
      outlineWidth   = 2,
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
      textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
      outlineEnabled = true,
      outlineColor   = STYLE.ICE_OUTLINE_COLOR,
      outlineWidth   = 2,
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
      textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
      outlineEnabled = true,
      outlineColor   = STYLE.ICE_OUTLINE_COLOR,
      outlineWidth   = 2,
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
    textColor    = STYLE.ICE_SNOW_TEXT_COLOR,
    outlineEnabled = true,
    outlineColor   = STYLE.ICE_OUTLINE_COLOR,
    outlineWidth   = 2,
    visible      = false,
    touchEnabled = false,
    zOrder       = 3,
  }, api)

  self._api = api
  self._layout = layout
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
  self._layoutCache = nil
  self.conns = nil
  self.ctx = nil
  self._api = nil
  self._shell = nil
  self._layout = nil
  self._isOpen = false
  self._lastBoardState = nil
  self._lastLocalUserId = nil
  self._renderSerial = 0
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
  local renderSerialBefore = self._renderSerial or 0
  -- #166: onVisibilityChange(true) 可能同步重入触发 render_board，凭 _renderSerial 仅在未重入时兜底首帧渲染
  if changed and self.ctx and type(self.ctx.onVisibilityChange) == "function" then
    pcall(self.ctx.onVisibilityChange, true)
  end
  if self.nodes then
    set_dirty(self.cache, "modalVisible", true, self.nodes.mask, "Visible")
    if (self._renderSerial or 0) == renderSerialBefore then
      render_board(self)
    end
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
