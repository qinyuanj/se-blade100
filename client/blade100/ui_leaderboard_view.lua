-- ============================================================================
-- 《百人转刀大比拼》四大排行榜 4 Tab 弹窗视图（调性 B）
-- 说明：
--   1. require 本模块零副作用；同时支持 UiLeaderboardView.new() 实例调用与静态代理调用；
--   2. Init(ctx) 预建 4 Tab、作用域切换栏、EUIListView 固定 10 行复用池与平台榜提示卡；
--   3. 运行期 0 次 FindFirstChild，全部属性刷新经脏检查过滤；
--   4. Destroy() 断开全部信号连接并 RemoveFromParent()，清理缓存表。
-- ============================================================================

local Config = require("common.blade100.config")
local UiStyle = require("client.blade100.ui_style")
local UiLayout = require("client.blade100.ui_layout")

local UiLeaderboardView = {}
UiLeaderboardView.__index = UiLeaderboardView

local STYLE = UiStyle.STYLE
local MAX_ROWS = Config.LEADERBOARD_TOP_LIMIT or 10

local TAB_DEFS = {
  { key = "kill",         label = "人屠榜", isPlatform = false },
  { key = "respawn",      label = "复活榜", isPlatform = false },
  { key = "contribution", label = "贡献榜", isPlatform = true },
  { key = "coin",         label = "投币榜", isPlatform = true },
}

local VALID_TABS = {
  kill = true,
  respawn = true,
  contribution = true,
  coin = true,
}

local RANK_SILVER_COLOR = { r = 192, g = 204, b = 218, a = 255, _euiKind = "Color" }
local RANK_BRONZE_COLOR = { r = 205, g = 138, b = 72,  a = 255, _euiKind = "Color" }

-- ============================================================================
-- 内部工具函数
-- ============================================================================
local function scaled_font(basePx, scale, minPx)
  local s = scale or 1.0
  local effBase = math.max(STYLE.FONT_MICRO or 20, basePx or STYLE.FONT_BODY or 26)
  local v = math.floor(effBase * s + 0.5)
  local floorPx = math.max(minPx or 12, math.floor((STYLE.FONT_MICRO or 20) * s + 0.5))
  if v < floorPx then
    return floorPx
  end
  return v
end

local function to_int(v)
  local n = tonumber(v) or 0
  if n ~= n or n == math.huge or n == -math.huge then
    return 0
  end
  if n >= 0 then
    return math.floor(n)
  end
  return math.ceil(n)
end

local function bind_conn(conns, signal, fn)
  if signal and signal.Connect then
    local conn = signal:Connect(fn)
    if conn then
      conns[#conns + 1] = conn
    end
    return conn
  end
  return nil
end

local function append_conns(dst, src)
  if not src then
    return
  end
  for i = 1, #src do
    dst[#dst + 1] = src[i]
  end
end

local function disconnect_all(conns)
  if not conns then
    return
  end
  for i = 1, #conns do
    local c = conns[i]
    if c then
      if type(c) == "table" or type(c) == "userdata" then
        if c.Disconnect then
          pcall(c.Disconnect, c)
        elseif c.disconnect then
          pcall(c.disconnect, c)
        end
      end
    end
  end
end

local function resolve_runtime(ctx)
  local g = _G.game
  local world = ctx.world
  if not world and g and g.GetService then
    local ok, w = pcall(g.GetService, g, "World")
    if ok then
      world = w
    end
  end

  local euiManager = ctx.euiManager
  local rootNode = ctx.rootNode
  if (not euiManager or not rootNode) and g and g.GetService then
    local okP, players = pcall(g.GetService, g, "Players")
    local lp = okP and players and players.LocalPlayer or nil
    local pg = lp and lp.PlayerGui or nil
    if pg then
      euiManager = euiManager or pg.EuiManager
      if not rootNode and euiManager and euiManager.GetRootNode then
        local okR, rn = pcall(euiManager.GetRootNode, euiManager)
        if okR then
          rootNode = rn
        end
      end
    end
  end

  local sw, sh = nil, nil
  if euiManager and euiManager.GetDeviceResolution then
    local okRes, res = pcall(euiManager.GetDeviceResolution, euiManager)
    if okRes and res then
      local rx = res.x or res.X
      local ry = res.y or res.Y
      if type(rx) == "number" and type(ry) == "number" and rx > 0 and ry > 0 then
        sw, sh = rx, ry
      end
    end
  end
  if (not sw or not sh) and type(ctx.sw) == "number" and type(ctx.sh) == "number" and ctx.sw > 0 and ctx.sh > 0 then
    sw, sh = ctx.sw, ctx.sh
  end
  if not sw or not sh then
    if g and g.GetService then
      local okC, cs = pcall(g.GetService, g, "CameraService")
      if okC and cs then
        local okV, vs = pcall(function()
          return cs.ViewportSize
        end)
        if okV and vs then
          local vx = vs.x or vs.X
          local vy = vs.y or vs.Y
          if type(vx) == "number" and type(vy) == "number" and vx > 0 and vy > 0 then
            sw, sh = vx, vy
          end
        end
      end
    end
  end
  if not sw or not sh then
    sw, sh = 1280, 720
  end

  local api = UiStyle.ResolveApi(ctx)
  return world, rootNode, euiManager, sw, sh, api
end

local function set_dirty(cache, key, val, node, prop)
  if cache[key] == val then
    return false
  end
  cache[key] = val
  if node then
    node[prop] = val
  end
  return true
end

local function set_dirty_color(cache, key, colorVal, tag, node, prop, api)
  if cache[key] == tag then
    return false
  end
  cache[key] = tag
  if node then
    node[prop] = UiStyle.ToColor(api, colorVal)
  end
  return true
end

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

  add_rows(boardState.roomKillBoard)
  add_rows(boardState.roomRespawnBoard)
  add_rows(boardState.killBoard)
  add_rows(boardState.respawnBoard)
  if boardState.boards then
    if boardState.boards.kill then
      add_rows(boardState.boards.kill.room)
    end
    if boardState.boards.respawn then
      add_rows(boardState.boards.respawn.room)
    end
  end
  if boardState.leader and boardState.leader.userId ~= nil and boardState.leader.name and boardState.leader.name ~= "" then
    map[tostring(boardState.leader.userId)] = boardState.leader.name
  end
  return map
end

local function resolve_board_rows(boardState, tabKey, scopeKey)
  if not boardState then
    return {}
  end
  local boards = boardState.boards
  if boards and boards[tabKey] and type(boards[tabKey][scopeKey]) == "table" then
    return boards[tabKey][scopeKey]
  end
  if tabKey == "kill" then
    if scopeKey == "global" then
      return boardState.globalKillBoard or {}
    end
    return boardState.roomKillBoard or boardState.killBoard or {}
  elseif tabKey == "respawn" then
    if scopeKey == "global" then
      return boardState.globalRespawnBoard or {}
    end
    return boardState.roomRespawnBoard or boardState.respawnBoard or {}
  end
  return {}
end

-- ============================================================================
-- 实例生命周期与渲染刷新
-- ============================================================================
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

  -- 1) 4 个书签 Tab 状态（⚠️ approximation: 色差 + 4px 顶高亮条 + 2px 纵移微凸）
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

  local isPlatform = (tab == "contribution" or tab == "coin")

  -- 2) 子范围栏与平台原生榜单提示切换
  set_dirty(cache, "scopeBarVisible", not isPlatform, nodes.scopeBar, "Visible")
  set_dirty(cache, "platformHintVisible", isPlatform, nodes.platformHintPanel, "Visible")

  if isPlatform then
    set_dirty(cache, "listVisible", false, nodes.listView, "Visible")
    set_dirty(cache, "emptyHintVisible", false, nodes.emptyHintLabel, "Visible")

    local isCoin = (tab == "coin")
    local titleTxt = isCoin and "投币榜 (Coin) · 蛋仔平台原生榜单" or "贡献榜 (Contribution) · 蛋仔平台原生榜单"
    local descTxt = string.format(
      "根据 LeaderboardStore 契约（mode = \"platform_default\"），%s由蛋仔派对平台侧直接托管统计与展示。\n点击下方按钮将调用平台原生榜单入口。",
      isCoin and "投币榜" or "贡献榜"
    )
    local btnTxt = isCoin and "打开平台原生投币榜" or "打开平台原生贡献榜"
    local iconImg = isCoin and STYLE.ASSET_GOLD_BEAN or STYLE.ASSET_TROPHY
    set_dirty(cache, "platformTitle", titleTxt, nodes.platformTitleLabel, "Text")
    set_dirty(cache, "platformDesc", descTxt, nodes.platformDescLabel, "Text")
    set_dirty(cache, "platformBtnText", btnTxt, nodes.platformOpenBtn, "ButtonText")
    set_dirty(cache, "platformIcon", iconImg, nodes.platformIcon, "Image")
    return
  end

  -- 3) 房间实时 / 全服历史子按钮高亮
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
    and "本局每 3.0s 同步 · 自身行高亮"
    or "全服 60s 节流刷新 · 缺省昵称自动兜底"
  set_dirty(cache, "scopeHint", scopeHintTxt, nodes.scopeHintLabel, "Text")

  -- 4) 预建 10 行固定复用池渲染（零销毁重建）
  local rows = resolve_board_rows(boardState, tab, scope)
  local hasRows = (#rows > 0)
  set_dirty(cache, "listVisible", hasRows, nodes.listView, "Visible")
  set_dirty(cache, "emptyHintVisible", not hasRows, nodes.emptyHintLabel, "Visible")

  local roomNameById = collect_room_names(boardState)
  local localUidStr = (localUserId ~= nil) and tostring(localUserId) or nil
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

      local isLeaderRow = (rankNum == 1 and tab == "kill" and isRoom) or (row.isLeader == true)
      local tagText = isLeaderRow and "榜首悬赏中" or ("ID:" .. uidStr)

      -- 行底色（本人行高亮 > 常规底）
      local bgTag = isSelf and "self" or ((rankNum == 1) and "top1" or "normal")
      local bgColor = isSelf and STYLE.ROW_SELF_BG_COLOR or STYLE.PARCHMENT_INSET_COLOR
      set_dirty_color(rCache, "bgColor", bgColor, bgTag, rNode.bg, "Color", api)

      -- 边框强调（本人金边 / 第1名红边 / 其余暖边）
      local borderTag = isSelf and "self" or ((rankNum == 1) and "top1" or "normal")
      local borderColor = isSelf and STYLE.BTN_CTA_GOLD_COLOR or ((rankNum == 1) and STYLE.LEADER_RED_COLOR or STYLE.BORDER_WARM_COLOR)
      set_dirty_color(rCache, "borderColor", borderColor, borderTag, rNode.border, "Color", api)

      -- 前 3 名金 / 银 / 铜配色区分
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
        isLeaderRow and STYLE.LEADER_RED_COLOR or STYLE.TXT_MUTED_COLOR,
        isLeaderRow and "leader" or "muted",
        rNode.tagLabel,
        "TextColor",
        api
      )
    end
  end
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
  local scale = layout.scale or 1.0
  local w = layout.leaderboard.modalW
  local h = layout.leaderboard.modalH
  local tabBarH = layout.leaderboard.tabBarH
  local rowH = layout.leaderboard.rowH
  local pad = math.floor(18 * scale)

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
    zOrder        = 65,
    visible       = false,
    title         = "百人转刀 · 四大排行榜",
    titleFontSize = scaled_font(STYLE.FONT_TITLE, scale, 18),
    onClose       = function()
      self:Close()
    end,
  }, api)
  append_conns(self.conns, shell.conns)

  local panel = shell.panel
  self.nodes.mask = shell.mask
  self.nodes.panel = panel
  self.nodes.btnClose = shell.btnClose
  self.nodes.titleLabel = shell.titleLabel

  local enums = api.Enums
  local hLeft = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Left or nil
  local hRight = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Right or nil
  local fsSub = scaled_font(STYLE.FONT_SUBTITLE, scale, 15)
  local fsBody = scaled_font(STYLE.FONT_BODY, scale, 13)
  local fsBadge = scaled_font(STYLE.FONT_BADGE, scale, 12)
  local fsMicro = scaled_font(STYLE.FONT_MICRO, scale, 11)

  -- 1) 4 个书签 Tab（⚠️ approximation: 色差 + 4px 顶高亮条 + 2px 纵移微凸）
  local innerW = w - 2 * pad
  local tabStripTopY = h - pad - math.floor(44 * scale)
  local tabStripBg = world:CreateUnit("EUIImage", {
    Parent       = panel,
    Name         = "panel_boardTabsBar",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.WOOD_OUTER_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, w * 0.5, tabStripTopY - tabBarH * 0.5),
    Size         = UiStyle.ToVector2(api, innerW, tabBarH),
    TouchEnabled = false,
  })
  self.nodes.tabStripBg = tabStripBg

  local tabGap = math.floor(6 * scale)
  local tabW = math.floor((innerW - tabGap * (#TAB_DEFS + 1)) / #TAB_DEFS)
  local tabH = math.max(32, tabBarH - math.floor(8 * scale))
  local tabCenterY = tabStripTopY - tabBarH * 0.5

  for idx, def in ipairs(TAB_DEFS) do
    local tabX = pad + tabGap * idx + tabW * (idx - 0.5)
    local btnHandle = UiStyle.CreateColorBtn(world, {
      parent     = panel,
      name       = "btn_tab_" .. def.key,
      x          = tabX,
      y          = tabCenterY,
      w          = tabW,
      h          = tabH,
      color      = STYLE.TAB_BG_DEEP_COLOR,
      pressColor = STYLE.TAB_BG_RISE_COLOR,
      text       = def.label,
      textColor  = STYLE.TXT_MUTED_COLOR,
      fontSize   = fsBadge,
      zOrder     = 3,
      onClick    = function()
        self._activeTab = def.key
        render_board(self)
        if self.ctx and self.ctx.onSelectTab then
          self.ctx.onSelectTab(def.key, { fromHintButton = false })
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
      Position     = UiStyle.ToVector2(api, tabW * 0.5, tabH - 2),
      Size         = UiStyle.ToVector2(api, tabW, 4),
      Visible      = false,
      TouchEnabled = false,
      LocalZOrder  = 4,
    })

    self.nodes.tabs[def.key] = {
      btn       = btnHandle,
      accentBar = accentBar,
      baseX     = tabX,
      baseY     = tabCenterY,
    }
    self.cache.tabs[def.key] = {}
  end

  -- 2) 子范围切换栏（仅 kill / respawn 显示）
  local scopeBarH = math.floor(52 * scale)
  local scopeTopY = tabStripTopY - tabBarH - math.floor(6 * scale)
  local scopeCenterY = scopeTopY - scopeBarH * 0.5

  local scopeBar = world:CreateUnit("EUIImage", {
    Parent       = panel,
    Name         = "panel_scopeBar",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.PARCHMENT_INSET_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, w * 0.5, scopeCenterY),
    Size         = UiStyle.ToVector2(api, innerW, scopeBarH),
    TouchEnabled = false,
  })
  self.nodes.scopeBar = scopeBar

  local scopeBtnW = math.floor(196 * scale)
  local scopeBtnH = math.max(32, scopeBarH - math.floor(10 * scale))
  local roomBtn = UiStyle.CreateColorBtn(world, {
    parent     = scopeBar,
    name       = "btn_scope_room",
    x          = 12 * scale + scopeBtnW * 0.5,
    y          = scopeBarH * 0.5,
    w          = scopeBtnW,
    h          = scopeBtnH,
    color      = STYLE.BTN_CTA_GOLD_COLOR,
    pressColor = STYLE.BTN_CTA_GOLD_PRESS,
    text       = "本局实时 Top10",
    textColor  = STYLE.TXT_INK_COLOR,
    fontSize   = fsMicro,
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
    x          = 20 * scale + scopeBtnW * 1.5,
    y          = scopeBarH * 0.5,
    w          = scopeBtnW,
    h          = scopeBtnH,
    color      = STYLE.TAB_BG_DEEP_COLOR,
    pressColor = STYLE.BTN_CTA_GOLD_PRESS,
    text       = "全服历史 Top10",
    textColor  = STYLE.TXT_MUTED_COLOR,
    fontSize   = fsMicro,
    onClick    = function()
      self._activeScope = "global"
      render_board(self)
    end,
  }, api)
  append_conns(self.conns, globalBtn.conns)
  self.nodes.scopeGlobalBtn = globalBtn

  local hintW = math.max(120, innerW - 2 * scopeBtnW - 44 * scale)
  self.nodes.scopeHintLabel = UiStyle.CreateLabel(world, {
    parent       = scopeBar,
    name         = "label_scopeHint",
    text         = "本局每 3.0s 同步 · 自身行高亮",
    x            = innerW - 12 * scale - hintW * 0.5,
    y            = scopeBarH * 0.5,
    w            = hintW,
    h            = scopeBarH - 6,
    fontSize     = fsMicro,
    textColor    = STYLE.TXT_MUTED_COLOR,
    hAlign       = hRight,
    touchEnabled = false,
  }, api)

  -- 3) 列表容器 list_boardRows（EUIListView + 透明底 11017 + 预建 10 行固定复用池）
  local listTopY = scopeTopY - scopeBarH - math.floor(8 * scale)
  local listH = math.max(160, listTopY - pad)
  local listCenterY = pad + listH * 0.5

  local listDesc = {
    Parent              = panel,
    Name                = "list_boardRows",
    BackgroundImage     = STYLE.ASSET_SOLID,
    BackgroundOpacity   = 0,
    Position            = UiStyle.ToVector2(api, w * 0.5, listCenterY),
    Size                = UiStyle.ToVector2(api, innerW, listH),
    ItemsMargin         = math.floor(6 * scale),
    BounceEnabled       = true,
    ClippingEnabled     = true,
    ScrollEnabled       = true,
    SwallowTouchEnabled = true,
  }
  if enums and enums.EUIScrollDirection then
    listDesc.ScrollDirection = enums.EUIScrollDirection.Vertical
  end
  if enums and enums.EUIListviewGravity then
    listDesc.ListviewGravity = enums.EUIListviewGravity.Left
  end

  local listView = world:CreateUnit("EUIListView", listDesc)
  self.nodes.listView = listView

  local rowW = innerW - 4
  local actualRowH = math.max(34, math.floor(rowH))
  for i = 1, MAX_ROWS do
    local border = world:CreateUnit("EUIImage", {
      Parent       = listView,
      Name         = "row_board_" .. tostring(i),
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, STYLE.BORDER_WARM_COLOR),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, 0, 0),
      Size         = UiStyle.ToVector2(api, rowW, actualRowH),
      Visible      = false,
      TouchEnabled = false,
    })

    local rowBg = world:CreateUnit("EUIImage", {
      Parent       = border,
      Name         = "row_boardBg_" .. tostring(i),
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, STYLE.PARCHMENT_INSET_COLOR),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, rowW * 0.5, actualRowH * 0.5),
      Size         = UiStyle.ToVector2(api, rowW - 4, actualRowH - 4),
      TouchEnabled = false,
    })

    local rW = rowW - 4
    local rH = actualRowH - 4
    local iconSz = math.min(math.floor(24 * scale), rH - 6)
    local rankIcon = world:CreateUnit("EUIImage", {
      Parent       = rowBg,
      Name         = "img_rowRankIcon_" .. tostring(i),
      Image        = STYLE.ASSET_CROWN,
      Position     = UiStyle.ToVector2(api, 14 * scale + iconSz * 0.5, rH * 0.5),
      Size         = UiStyle.ToVector2(api, iconSz, iconSz),
      Visible      = false,
      TouchEnabled = false,
    })

    local rankLblW = math.floor(64 * scale)
    local rankLabel = UiStyle.CreateLabel(world, {
      parent       = rowBg,
      name         = "label_rowRank_" .. tostring(i),
      text         = "#" .. tostring(i),
      x            = 18 * scale + iconSz + rankLblW * 0.5,
      y            = rH * 0.5,
      w            = rankLblW,
      h            = rH - 4,
      fontSize     = fsBody,
      textColor    = STYLE.TXT_INK_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)

    local tagW = math.floor(160 * scale)
    local scoreW = math.floor(152 * scale)
    local nameX = 24 * scale + iconSz + rankLblW
    local nameW = math.max(100, rW - nameX - scoreW - tagW - 24 * scale)

    local nameLabel = UiStyle.CreateLabel(world, {
      parent       = rowBg,
      name         = "label_rowName_" .. tostring(i),
      text         = "",
      x            = nameX + nameW * 0.5,
      y            = rH * 0.5,
      w            = nameW,
      h            = rH - 4,
      fontSize     = fsBody,
      textColor    = STYLE.TXT_INK_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)

    local scoreLabel = UiStyle.CreateLabel(world, {
      parent       = rowBg,
      name         = "label_rowScore_" .. tostring(i),
      text         = "0",
      x            = rW - tagW - scoreW * 0.5 - 12 * scale,
      y            = rH * 0.5,
      w            = scoreW,
      h            = rH - 4,
      fontSize     = fsBody,
      textColor    = STYLE.TXT_INK_COLOR,
      hAlign       = hRight,
      touchEnabled = false,
    }, api)

    local tagLabel = UiStyle.CreateLabel(world, {
      parent       = rowBg,
      name         = "label_rowTag_" .. tostring(i),
      text         = "",
      x            = rW - tagW * 0.5 - 10 * scale,
      y            = rH * 0.5,
      w            = tagW,
      h            = rH - 4,
      fontSize     = fsMicro,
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
    y            = listCenterY,
    w            = innerW,
    h            = 48 * scale,
    fontSize     = fsSub,
    textColor    = STYLE.TXT_MUTED_COLOR,
    visible      = false,
    touchEnabled = false,
  }, api)

  -- 4) 平台原生榜单提示卡（contribution / coin 时显示）
  local platH = math.max(180, scopeTopY - pad)
  local platCenterY = pad + platH * 0.5
  local platPanel = world:CreateUnit("EUIImage", {
    Parent       = panel,
    Name         = "panel_platformBoardHint",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.PARCHMENT_INSET_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, w * 0.5, platCenterY),
    Size         = UiStyle.ToVector2(api, innerW, platH),
    Visible      = false,
    TouchEnabled = false,
  })
  self.nodes.platformHintPanel = platPanel

  local platIconSz = math.floor(56 * scale)
  self.nodes.platformIcon = world:CreateUnit("EUIImage", {
    Parent       = platPanel,
    Name         = "img_platformBoardIcon",
    Image        = STYLE.ASSET_TROPHY,
    Position     = UiStyle.ToVector2(api, innerW * 0.5, platH * 0.74),
    Size         = UiStyle.ToVector2(api, platIconSz, platIconSz),
    TouchEnabled = false,
  })

  self.nodes.platformTitleLabel = UiStyle.CreateLabel(world, {
    parent       = platPanel,
    name         = "label_platformBoardTitle",
    text         = "贡献榜 · 蛋仔平台原生榜单",
    x            = innerW * 0.5,
    y            = platH * 0.56,
    w            = innerW - 40 * scale,
    h            = 34 * scale,
    fontSize     = fsSub,
    textColor    = STYLE.TXT_INK_COLOR,
    touchEnabled = false,
  }, api)

  self.nodes.platformDescLabel = UiStyle.CreateLabel(world, {
    parent       = platPanel,
    name         = "label_platformBoardDesc",
    text         = "由蛋仔派对平台侧直接托管统计与展示。",
    x            = innerW * 0.5,
    y            = platH * 0.39,
    w            = innerW - 80 * scale,
    h            = 64 * scale,
    fontSize     = fsBody,
    textColor    = STYLE.TXT_MUTED_COLOR,
    touchEnabled = false,
  }, api)

  local openPlatBtnW = math.floor(320 * scale)
  local openPlatBtnH = math.max(44, math.floor(58 * scale))
  local openPlatBtn = world:CreateUnit("EUIButton", {
    Parent             = platPanel,
    Name               = "btn_openPlatformBoard",
    NormalImage        = STYLE.ASSET_BTN_GOLD,
    PressImage         = STYLE.ASSET_BTN_GOLD,
    DisableImage       = STYLE.ASSET_BTN_GOLD,
    ButtonNormalColor  = UiStyle.ToColor(api, STYLE.BTN_CTA_GOLD_COLOR),
    ButtonPressColor   = UiStyle.ToColor(api, STYLE.BTN_CTA_GOLD_PRESS),
    ButtonDisableColor = UiStyle.ToColor(api, STYLE.BTN_DISABLED_BG_COLOR),
    StretchArea        = UiStyle.ToVector4(api, STYLE.SA_BTN),
    Position           = UiStyle.ToVector2(api, innerW * 0.5, platH * 0.18),
    Size               = UiStyle.ToVector2(api, openPlatBtnW, openPlatBtnH),
    ButtonText         = "打开平台原生榜单",
    ButtonTextColor    = UiStyle.ToColor(api, STYLE.TXT_INK_COLOR),
    ButtonTextFontSize = fsBody,
    TouchEnabled       = true,
  })
  self.nodes.platformOpenBtn = openPlatBtn
  bind_conn(self.conns, openPlatBtn.OnClicked, function()
    if self.ctx and self.ctx.onSelectTab then
      self.ctx.onSelectTab(self._activeTab, { fromHintButton = true })
    end
  end)

  self._api = api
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
  self._isOpen = true
  if not self.nodes then
    return
  end
  set_dirty(self.cache, "modalVisible", true, self.nodes.mask, "Visible")
  render_board(self)
end

function UiLeaderboardView:OpenTab(tabKey)
  return self:Open(tabKey)
end

function UiLeaderboardView:Close()
  self._isOpen = false
  if not self.nodes then
    return
  end
  set_dirty(self.cache, "modalVisible", false, self.nodes.mask, "Visible")
end

function UiLeaderboardView:IsOpen()
  return self._isOpen == true
end

-- ============================================================================
-- 静态代理支持（同时兼容 UiLeaderboardView.Init(ctx) / :Init(ctx) 与实例调用）
-- ============================================================================
local defaultInstance = nil

local function get_default_instance()
  if not defaultInstance then
    defaultInstance = UiLeaderboardView.new()
  end
  return defaultInstance
end

local origInit = UiLeaderboardView.Init
function UiLeaderboardView.Init(arg1, arg2)
  if arg1 == UiLeaderboardView then
    return origInit(get_default_instance(), arg2)
  elseif getmetatable(arg1) == UiLeaderboardView then
    return origInit(arg1, arg2)
  end
  return origInit(get_default_instance(), arg1)
end

local origDestroy = UiLeaderboardView.Destroy
function UiLeaderboardView.Destroy(arg1)
  if arg1 == UiLeaderboardView or arg1 == nil then
    if defaultInstance then
      origDestroy(defaultInstance)
      defaultInstance = nil
    end
    return
  end
  if getmetatable(arg1) == UiLeaderboardView then
    return origDestroy(arg1)
  end
  if defaultInstance then
    origDestroy(defaultInstance)
    defaultInstance = nil
  end
end

local origUpdate = UiLeaderboardView.UpdateLeaderboards
function UiLeaderboardView.UpdateLeaderboards(arg1, arg2, arg3)
  if arg1 == UiLeaderboardView then
    return origUpdate(get_default_instance(), arg2, arg3)
  elseif getmetatable(arg1) == UiLeaderboardView then
    return origUpdate(arg1, arg2, arg3)
  end
  return origUpdate(get_default_instance(), arg1, arg2)
end

local origOpen = UiLeaderboardView.Open
function UiLeaderboardView.Open(arg1, arg2)
  if arg1 == UiLeaderboardView then
    return origOpen(get_default_instance(), arg2)
  elseif getmetatable(arg1) == UiLeaderboardView then
    return origOpen(arg1, arg2)
  end
  return origOpen(get_default_instance(), arg1)
end

function UiLeaderboardView.OpenTab(arg1, arg2)
  return UiLeaderboardView.Open(arg1, arg2)
end

local origClose = UiLeaderboardView.Close
function UiLeaderboardView.Close(arg1)
  if arg1 == UiLeaderboardView or arg1 == nil then
    return origClose(get_default_instance())
  elseif getmetatable(arg1) == UiLeaderboardView then
    return origClose(arg1)
  end
  return origClose(get_default_instance())
end

local origIsOpen = UiLeaderboardView.IsOpen
function UiLeaderboardView.IsOpen(arg1)
  if arg1 == UiLeaderboardView or arg1 == nil then
    return origIsOpen(get_default_instance())
  elseif getmetatable(arg1) == UiLeaderboardView then
    return origIsOpen(arg1)
  end
  return origIsOpen(get_default_instance())
end

return UiLeaderboardView
