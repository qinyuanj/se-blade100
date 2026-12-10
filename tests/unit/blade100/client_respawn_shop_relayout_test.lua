local Config = require("common.kernel.api").Config
local ClientInit = require("client.app.api").Bootstrap
local UiStyle = require("client.ui_kit.api").UiStyle
local UiLayout = require("client.ui_kit.api").UiLayout
local UiRespawnShopView = require("client.menus.api").UiRespawnShopView

local GOODS_ID = Config.GOODS_ID
local SHOP_GOODS_ORDER = {
  GOODS_ID.PERM_LV,
  GOODS_ID.PERM_CNT,
  GOODS_ID.PERM_SPD,
  GOODS_ID.PERM_LEN,
  GOODS_ID.PERM_MOVE,
  GOODS_ID.PERM_HP,
  GOODS_ID.RESPAWN_CHARM,
}

local function make_signal()
  local cbs = {}
  local nextId = 0
  return {
    Connect = function(_, fn)
      nextId = nextId + 1
      local id = nextId
      cbs[id] = fn
      return {
        Disconnect = function()
          cbs[id] = nil
        end,
      }
    end,
    Fire = function(_, ...)
      for _, fn in pairs(cbs) do
        fn(...)
      end
    end,
  }
end

local function make_relayout_env(opts)
  opts = opts or {}
  local sw = opts.sw or 1922
  local sh = opts.sh or 1080
  local serverTime = opts.startTime or 10.0
  local findCount = 0
  local createCount = 0
  local created = {}
  local byName = {}
  local promptedGoods = {}
  local sentIntents = {}

  local stateSignal = make_signal()
  local fxSignal = make_signal()
  local frameSignal = make_signal()
  local inputSignal = make_signal()

  local function make_node(className, name, props)
    local raw = {
      ClassName = className,
      Name = name or className,
      Visible = true,
      TouchEnabled = false,
      children = {},
      removed = false,
      OnClicked = make_signal(),
      OnTouchBegan = make_signal(),
      OnTouchEnded = make_signal(),
    }
    for k, v in pairs(props or {}) do
      raw[k] = v
    end
    local node = {}
    function node:FindFirstChild(targetName, recursive)
      findCount = findCount + 1
      for _, ch in ipairs(raw.children) do
        if ch.Name == targetName then
          return ch
        end
        if recursive then
          local found = ch:FindFirstChild(targetName, true)
          if found then
            return found
          end
        end
      end
      return nil
    end
    function node:RemoveFromParent()
      raw.removed = true
    end
    function node:PlayAnimation() end
    function node:StopAnimation() end
    return setmetatable(node, {
      __index = function(_, k) return raw[k] end,
      __newindex = function(_, k, v) raw[k] = v end,
    })
  end

  local rootNode = make_node("EUILayout", "Root", {
    Visible = true,
    Position = { x = sw * 0.5, y = sh * 0.5 },
    Size = { x = sw, y = sh },
  })

  local localChar = {
    pos = { x = 0.0, y = 2.0, z = 0.0 },
    attrs = {
      B_State = Config.PLAYER_STATE.DEAD,
      B_AnchorTime = 0.0,
      B_AnchorTheta = 0.0,
      B_Omega = math.rad(90),
      B_Count = 5,
      B_Len = 4.0,
      B_Level = 4,
      B_Mask = 31,
      B_InvulnerableEnd = 0.0,
      B_StunEnd = 0.0,
      B_SlowEnd = 0.0,
      B_ReforgeEnd = 0.0,
      B_IsLeader = false,
    },
    GetPosition = function(self) return self.pos end,
    GetAttribute = function(self, k) return self.attrs[k] end,
    EnableFresnelEffect = function() end,
  }

  local euiManager = {
    GetRootNode = function() return rootNode end,
    GetDeviceResolution = function() return { x = sw, y = sh } end,
  }

  local localPlayer = {
    UserId = opts.localUserId or "p1",
    Character = localChar,
    PlayerGui = {
      ScreenGui = { ShowTips = function() end },
      EuiManager = euiManager,
    },
  }

  local services = {
    World = {
      GetServerTime = function() return serverTime end,
      CreateUnit = function(_, className, desc)
        if className == "RenderUnit" then
          return { ModelVisible = false, Scale = nil, PivotTo = function() end }
        end
        createCount = createCount + 1
        local n = make_node(className, desc and desc.Name or className, desc)
        if desc and desc.Parent and desc.Parent.children then
          desc.Parent.children[#desc.Parent.children + 1] = n
        end
        created[#created + 1] = n
        if n.Name then
          byName[n.Name] = n
        end
        return n
      end,
    },
    Players = {
      LocalPlayer = localPlayer,
      GetPlayers = function() return { localPlayer } end,
      GetPlayerByUserId = function(_, uid)
        return uid == localPlayer.UserId and localPlayer or nil
      end,
    },
    CameraService = {
      ViewportSize = { x = sw, y = sh },
      WorldToScreenPoint = function() return { x = sw * 0.5, y = sh * 0.5, z = 10 }, true end,
    },
    StarterGui = { SetCoreGuiEnabled = function() end },
    UserInputService = { InputBegan = inputSignal },
    RunService = {
      FrameUpdate = frameSignal,
      IsStudio = function() return false end,
    },
    CommodityService = {
      ShowGoodsPurchasePanel = function(_, _player, goodsId)
        promptedGoods[#promptedGoods + 1] = goodsId
      end,
    },
  }

  local env = {
    Enums = {
      CoreGuiType = { RollButton = 1, RushButton = 2, LiftButton = 3, BattleButton = 4 },
      KeyCode = { E = "E", G = "G" },
      TextFontType = { YUANTI_BOLD = "YUANTI_BOLD", HKXZYT_W9_GB = "HKXZYT_W9_GB" },
      EUITextHorizontalAlignment = { Left = "Left", Center = "Center", Right = "Right" },
      EUITextVerticalAlignment = { Top = "Top", Center = "Center", Bottom = "Bottom" },
      EUIProgressDirection = { Normal = "Normal", Reverse = "Reverse" },
      EUIScrollDirection = { Vertical = "Vertical" },
      EUIListviewGravity = { Left = "Left" },
    },
    Vector2 = { New = function(x, y) return { x = x, y = y } end },
    Vector4 = { New = function(t, b, l, r) return { x = t, y = b, z = l, w = r } end },
    Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
    CFrame = {
      New = function(v) return { pos = v } end,
      LookAlong = function(pos, dir) return { pos = pos, dir = dir } end,
    },
    Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end },
    Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
    RemoteEvent = {
      New = function(name)
        if name == Config.EVENTS.STATE then
          return { OnClientEvent = stateSignal }
        elseif name == Config.EVENTS.FX then
          return { OnClientEvent = fxSignal }
        end
        return {
          OnClientEvent = make_signal(),
          FireServer = function(_, payload)
            sentIntents[#sentIntents + 1] = payload
          end,
        }
      end,
    },
    game = { GetService = function(_, name) return services[name] end },
  }

  return {
    env = env,
    rootNode = rootNode,
    created = created,
    byName = byName,
    stateSignal = stateSignal,
    frameSignal = frameSignal,
    promptedGoods = promptedGoods,
    sentIntents = sentIntents,
    set_time = function(t) serverTime = t end,
    set_device_resolution = function(nw, nh)
      sw = nw
      sh = nh
    end,
    get_create_count = function() return createCount end,
    reset_create_count = function() createCount = 0 end,
    get_find_count = function() return findCount end,
    reset_find_count = function() findCount = 0 end,
  }
end

local function compute_screen_rect(node, rootNode)
  if node == nil or node == rootNode then
    return { x1 = 0, y1 = 0, x2 = 0, y2 = 0, w = 0, h = 0, cx = 0, cy = 0, sx = 1, sy = 1 }
  end
  local pRect = compute_screen_rect(node.Parent, rootNode)
  local pos = node.Position or { x = 0, y = 0 }
  local sz = node.Size or { x = 0, y = 0 }
  local anc = node.Anchor or { x = 0.5, y = 0.5 }
  local sc = node.Scale or { x = 1, y = 1 }
  local sx = pRect.sx * (sc.x or 1)
  local sy = pRect.sy * (sc.y or 1)
  local w = (sz.x or 0) * sx
  local h = (sz.y or 0) * sy
  local ax = pRect.x1 + (pos.x or 0) * pRect.sx
  local ay = pRect.y1 + (pos.y or 0) * pRect.sy
  local x1 = ax - w * (anc.x or 0.5)
  local y1 = ay - h * (anc.y or 0.5)
  return {
    x1 = x1, y1 = y1, x2 = x1 + w, y2 = y1 + h,
    w = w, h = h, cx = x1 + w * 0.5, cy = y1 + h * 0.5,
    sx = sx, sy = sy,
  }
end

local function overlap_area(a, b, eps)
  eps = eps or 1e-3
  local ox = math.min(a.x2, b.x2) - math.max(a.x1, b.x1)
  local oy = math.min(a.y2, b.y2) - math.max(a.y1, b.y1)
  if ox <= eps or oy <= eps then
    return 0
  end
  return ox * oy
end

local function assert_inside(inner, outer, label, tol)
  tol = tol or 1e-2
  assert.is_true(inner.x1 >= outer.x1 - tol, label .. " left out: " .. tostring(inner.x1) .. " < " .. tostring(outer.x1))
  assert.is_true(inner.x2 <= outer.x2 + tol, label .. " right out: " .. tostring(inner.x2) .. " > " .. tostring(outer.x2))
  assert.is_true(inner.y1 >= outer.y1 - tol, label .. " bottom out: " .. tostring(inner.y1) .. " < " .. tostring(outer.y1))
  assert.is_true(inner.y2 <= outer.y2 + tol, label .. " top out: " .. tostring(inner.y2) .. " > " .. tostring(outer.y2))
end

local function make_dead_payloads(opts)
  opts = opts or {}
  local permStats = { lv = Config.MAX_PERM_STEPS, cnt = 1, spd = 0, len = 0, move = 2, hp = 0 }
  local runStats = { lv = 2, cnt = 2, spd = 3, len = 1, move = 2, hp = 1 }
  local deadHud = {
    kind = "hud_stats",
    state = Config.PLAYER_STATE.DEAD,
    killCount = 7,
    bladeLevel = 5,
    bladeCount = 6,
    aliveBladeCount = 0,
    bladeSpeedDeg = 150,
    bladeLength = 4.0,
    walkSpeed = 9.0,
    health = 0,
    maxHealth = 160,
    heldItem = "Snowball",
    permStats = permStats,
    runStats = runStats,
    caps = {},
  }
  local respawnState = {
    kind = "respawn_state",
    serverTime = opts.serverTime or 10.0,
    visible = true,
    state = Config.PLAYER_STATE.DEAD,
    respawnRemain = opts.remain or 12.0,
    respawnTotal = opts.total or 20.0,
    displaySeconds = opts.displaySeconds or 12,
    respawnCount = 3,
    permRespawnCharmCount = Config.MAX_RESPAWN_CHARMS,
    permStats = permStats,
    isPaused = opts.isPaused == true,
    pauseRemain = opts.pauseRemain or 0.0,
  }
  return deadHud, respawnState
end

local function assert_respawn_geometry(fx, sw, sh, tag, checkStrictNoOverlap)
  local layout = UiLayout.Compute(sw, sh)
  local screenRect = { x1 = 0, y1 = 0, x2 = sw, y2 = sh }

  -- 1) 暗幕与遮罩 100% 铺满屏幕无漏边
  local maskRect = compute_screen_rect(fx.byName.mask_respawn, fx.rootNode)
  local scrimRect = compute_screen_rect(fx.byName.scrim_respawn, fx.rootNode)
  assert.is_near(0, maskRect.x1, 1e-2, tag .. " mask.x1")
  assert.is_near(0, maskRect.y1, 1e-2, tag .. " mask.y1")
  assert.is_near(sw, maskRect.x2, 1e-2, tag .. " mask.x2")
  assert.is_near(sh, maskRect.y2, 1e-2, tag .. " mask.y2")
  assert.is_near(0, scrimRect.x1, 1e-2, tag .. " scrim.x1")
  assert.is_near(0, scrimRect.y1, 1e-2, tag .. " scrim.y1")
  assert.is_near(sw, scrimRect.x2, 1e-2, tag .. " scrim.x2")
  assert.is_near(sh, scrimRect.y2, 1e-2, tag .. " scrim.y2")

  -- 2) 主面板水平垂直居中、纵向避让左上/顶部原生栏与底安全区、受 1760*scale 上限与左右安全边约束
  local panelRect = compute_screen_rect(fx.byName.panel_respawnShop, fx.rootNode)
  assert.is_near(layout.respawn.modalCenter.x, panelRect.cx, 1e-2, tag .. " panel.cx")
  assert.is_near(sh * 0.5, panelRect.cy, 1e-2, tag .. " panel.cy centered")
  assert.is_near(layout.respawn.modalCenter.y, panelRect.cy, 1e-2, tag .. " panel.cy")
  assert.is_near(layout.respawn.modalW, panelRect.w, 1e-2, tag .. " panel.w")
  assert.is_near(layout.respawn.modalH, panelRect.h, 1e-2, tag .. " panel.h")
  assert.is_true(panelRect.w <= 1760 * layout.scale + 1e-2, tag .. " max width cap")
  assert.is_true(panelRect.y2 <= layout.topSafeY + 1e-2, tag .. " panel top must clear topSafeY")
  assert.is_true(panelRect.y2 <= layout.topLeftSafeY + 1e-2, tag .. " panel top must clear topLeftSafeY")
  assert_inside(panelRect, screenRect, tag .. " panel in screen")
  if checkStrictNoOverlap then
    assert.is_true(panelRect.x1 >= layout.respawn.safeSide - 1e-2, tag .. " left safeSide")
    assert.is_true(panelRect.x2 <= sw - layout.respawn.safeSide + 1e-2, tag .. " right safeSide")
  end
end

local function assert_respawn_sections_clean(fx, sw, sh, tag)
  local panelRect = compute_screen_rect(fx.byName.panel_respawnShop, fx.rootNode)
  local topRect = compute_screen_rect(fx.byName.panel_respawnTopSection, fx.rootNode)
  local midRect = compute_screen_rect(fx.byName.panel_respawnMidSection, fx.rootNode)
  local botRect = compute_screen_rect(fx.byName.panel_respawnBottomSection, fx.rootNode)

  assert_inside(topRect, panelRect, tag .. " topSection")
  assert_inside(midRect, panelRect, tag .. " midSection")
  assert_inside(botRect, panelRect, tag .. " bottomSection")
  assert.are.equal(0, overlap_area(topRect, midRect), tag .. " top vs mid")
  assert.are.equal(0, overlap_area(midRect, botRect), tag .. " mid vs bot")
  assert.is_true(topRect.y1 >= midRect.y2 - 1e-2, tag .. " top above mid")
  assert.is_true(midRect.y1 >= botRect.y2 - 1e-2, tag .. " mid above bot")

  -- 顶段：三列、进度条、暂停横幅零重叠且均在 topSection 内
  local leftTitle = compute_screen_rect(fx.byName.label_respawn_title, fx.rootNode)
  local leftSummary = compute_screen_rect(fx.byName.label_respawnSummary, fx.rootNode)
  local midCd = compute_screen_rect(fx.byName.label_respawnCountdown, fx.rootNode)
  local midSub = compute_screen_rect(fx.byName.label_respawnCountdownSub, fx.rootNode)
  local rightTimes = compute_screen_rect(fx.byName.label_respawnTimes, fx.rootNode)
  local rightCount = compute_screen_rect(fx.byName.label_respawnCount, fx.rootNode)
  local progRect = compute_screen_rect(fx.byName.img_respawnProgressBg, fx.rootNode)
  local pauseRect = compute_screen_rect(fx.byName.panel_pauseLockBanner, fx.rootNode)
  local pauseInnerRect = compute_screen_rect(fx.byName.panel_pauseLockInner, fx.rootNode)
  local lockIconRect = compute_screen_rect(fx.byName.img_pauseLockIcon, fx.rootNode)
  local pauseTxtRect = compute_screen_rect(fx.byName.label_pauseLockText, fx.rootNode)
  local cancelRect = compute_screen_rect(fx.byName.btn_cancelPause, fx.rootNode)

  for _, item in ipairs({
    { leftTitle, "title" }, { leftSummary, "summary" }, { midCd, "cd" }, { midSub, "cdSub" },
    { rightTimes, "times" }, { rightCount, "count" }, { progRect, "prog" }, { pauseRect, "pause" },
  }) do
    assert_inside(item[1], topRect, tag .. " top." .. item[2])
  end
  assert.are.equal(0, overlap_area(leftTitle, leftSummary), tag .. " left rows")
  assert.are.equal(0, overlap_area(midCd, midSub), tag .. " mid rows")
  assert.are.equal(0, overlap_area(rightTimes, rightCount), tag .. " right rows")
  assert.are.equal(0, overlap_area(leftSummary, midCd), tag .. " left vs mid")
  assert.are.equal(0, overlap_area(midCd, rightTimes), tag .. " mid vs right")
  assert.are.equal(0, overlap_area(leftSummary, progRect), tag .. " summary vs prog")
  assert.are.equal(0, overlap_area(midSub, progRect), tag .. " cdSub vs prog")
  assert.are.equal(0, overlap_area(progRect, pauseRect), tag .. " prog vs pause")
  assert.is_true(progRect.cy > pauseRect.cy, tag .. " prog above pause")
  assert_inside(lockIconRect, pauseInnerRect, tag .. " lockIcon")
  assert_inside(pauseTxtRect, pauseInnerRect, tag .. " pauseTxt")
  assert_inside(cancelRect, pauseInnerRect, tag .. " cancelBtn")
  assert.are.equal(0, overlap_area(lockIconRect, pauseTxtRect), tag .. " lock vs txt")
  assert.are.equal(0, overlap_area(pauseTxtRect, cancelRect), tag .. " txt vs cancel")

  -- 中段：4x2 共 8 张卡彼此零重叠且都在 midSection 内，卡内子元素零重叠
  local cardRects = {}
  for _, goodsId in ipairs(SHOP_GOODS_ORDER) do
    local bRect = compute_screen_rect(fx.byName["panel_shopCardBorder_" .. goodsId], fx.rootNode)
    local bgRect = compute_screen_rect(fx.byName["panel_shopCard_" .. goodsId], fx.rootNode)
    assert_inside(bRect, midRect, tag .. " card " .. goodsId)
    assert_inside(bgRect, bRect, tag .. " cardBg " .. goodsId)
    cardRects[#cardRects + 1] = { rect = bRect, id = goodsId }

    local slotRect = compute_screen_rect(fx.byName["slot_shop_" .. goodsId], fx.rootNode)
    local nameRect = compute_screen_rect(fx.byName["label_shopName_" .. goodsId], fx.rootNode)
    local tierRect = compute_screen_rect(fx.byName["label_shopTier_" .. goodsId], fx.rootNode)
    local stripRect = compute_screen_rect(fx.byName["panel_shopTotal_" .. goodsId], fx.rootNode)
    local buyRect = compute_screen_rect(fx.byName["btn_shop_" .. goodsId], fx.rootNode)

    for _, sub in ipairs({
      { slotRect, "slot" }, { nameRect, "name" }, { tierRect, "tier" },
      { stripRect, "strip" }, { buyRect, "buy" },
    }) do
      assert_inside(sub[1], bgRect, tag .. " " .. goodsId .. "." .. sub[2])
    end
    assert.are.equal(0, overlap_area(slotRect, nameRect), tag .. " " .. goodsId .. " slot vs name")
    assert.are.equal(0, overlap_area(nameRect, tierRect), tag .. " " .. goodsId .. " name vs tier")
    assert.are.equal(0, overlap_area(tierRect, stripRect), tag .. " " .. goodsId .. " tier vs strip")
    assert.are.equal(0, overlap_area(stripRect, buyRect), tag .. " " .. goodsId .. " strip vs buy")
  end

  local lossBorderRect = compute_screen_rect(fx.byName.panel_lossCompareBorder, fx.rootNode)
  local lossBgRect = compute_screen_rect(fx.byName.panel_lossCompareCard, fx.rootNode)
  local lossTitleRect = compute_screen_rect(fx.byName.label_lossCompareTitle, fx.rootNode)
  local lossBodyRect = compute_screen_rect(fx.byName.label_keepLossSummary, fx.rootNode)
  assert_inside(lossBorderRect, midRect, tag .. " lossBorder")
  assert_inside(lossTitleRect, lossBgRect, tag .. " lossTitle")
  assert_inside(lossBodyRect, lossBgRect, tag .. " lossBody")
  assert.are.equal(0, overlap_area(lossTitleRect, lossBodyRect), tag .. " loss title vs body")
  cardRects[#cardRects + 1] = { rect = lossBorderRect, id = "loss_card" }

  for i = 1, #cardRects do
    for j = i + 1, #cardRects do
      assert.are.equal(
        0,
        overlap_area(cardRects[i].rect, cardRects[j].rect),
        tag .. " card overlap " .. cardRects[i].id .. " vs " .. cardRects[j].id
      )
    end
  end

  -- 底段：左蓝右金双 CTA 及其内嵌图标、标题、副标题零重叠且不越界
  local coinRect = compute_screen_rect(fx.byName["btn_shop_" .. GOODS_ID.COIN_RESPAWN], fx.rootNode)
  local keepRect = compute_screen_rect(fx.byName["btn_shop_" .. GOODS_ID.KEEP_RESPAWN], fx.rootNode)
  assert_inside(coinRect, botRect, tag .. " coinBtn")
  assert_inside(keepRect, botRect, tag .. " keepBtn")
  assert.are.equal(0, overlap_area(coinRect, keepRect), tag .. " coin vs keep")
  assert.is_true(coinRect.x2 <= keepRect.x1 + 1e-2, tag .. " coin left of keep")

  local coinIcon = compute_screen_rect(fx.byName.img_coinGalleryIcon, fx.rootNode)
  local coinTitle = compute_screen_rect(fx.byName.label_coinCardTitle, fx.rootNode)
  local coinSub = compute_screen_rect(fx.byName.label_autoRespawnStatus, fx.rootNode)
  assert_inside(coinIcon, coinRect, tag .. " coinIcon")
  assert_inside(coinTitle, coinRect, tag .. " coinTitle")
  assert_inside(coinSub, coinRect, tag .. " coinSub")
  assert.are.equal(0, overlap_area(coinIcon, coinTitle), tag .. " coin icon vs title")
  assert.are.equal(0, overlap_area(coinTitle, coinSub), tag .. " coin title vs sub")

  local keepIcon = compute_screen_rect(fx.byName.img_keepBeanIcon, fx.rootNode)
  local keepTitle = compute_screen_rect(fx.byName.label_keepCardTitle, fx.rootNode)
  local keepSub = compute_screen_rect(fx.byName.label_keepCardDesc, fx.rootNode)
  assert_inside(keepIcon, keepRect, tag .. " keepIcon")
  assert_inside(keepTitle, keepRect, tag .. " keepTitle")
  assert_inside(keepSub, keepRect, tag .. " keepSub")
  assert.are.equal(0, overlap_area(keepIcon, keepTitle), tag .. " keep icon vs title")
  assert.are.equal(0, overlap_area(keepTitle, keepSub), tag .. " keep title vs sub")
end

describe("blade100 respawn shop multi-aspect adaptation & runtime relayout (#56)", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("A1. 5 档预设（实机+参考）及 4:3~21:9 连续自由比例下，暗幕满屏、19:9/20:9 受限居中、4x2 卡片与双 CTA 零重叠且无声明式 AdaptMode", function()
    local cases = {
      { name = "4:3 real",       sw = 1920, sh = 1441 },
      { name = "4:3 ref",        sw = 1440, sh = 1080 },
      { name = "16:10 real",     sw = 1920, sh = 1199 },
      { name = "16:10 ref",      sw = 1728, sh = 1080 },
      { name = "16:9 real",      sw = 1922, sh = 1080 },
      { name = "16:9 720p",      sw = 1280, sh = 720 },
      { name = "19:9 real",      sw = 2280, sh = 1080, expectCap = true },
      { name = "20:9 real",      sw = 2402, sh = 1080, expectCap = true },
      { name = "free 1920x1254", sw = 1920, sh = 1254 },
      { name = "free 1920x1413", sw = 1920, sh = 1413 },
      { name = "free 2520x1080", sw = 2520, sh = 1080, expectCap = true },
      { name = "free 1600x1000", sw = 1600, sh = 1000 },
      { name = "free 1366x768",  sw = 1366, sh = 768 },
    }

    local fx = make_relayout_env({ sw = 1922, sh = 1080 })
    ClientInit.Init({ env = fx.env })
    local deadHud, rs = make_dead_payloads({ isPaused = true, pauseRemain = 9.5 })
    fx.stateSignal:Fire(deadHud)
    fx.stateSignal:Fire(rs)
    assert.is_true(fx.byName.mask_respawn.Visible)

    for idx, c in ipairs(cases) do
      fx.set_device_resolution(c.sw, c.sh)
      fx.set_time(20.0 + idx * 0.1)
      fx.frameSignal:Fire()

      local tag = c.name .. "(" .. c.sw .. "x" .. c.sh .. ")"
      assert_respawn_geometry(fx, c.sw, c.sh, tag, true)
      assert_respawn_sections_clean(fx, c.sw, c.sh, tag)

      if c.expectCap then
        local layout = UiLayout.Compute(c.sw, c.sh)
        local panelRect = compute_screen_rect(fx.byName.panel_respawnShop, fx.rootNode)
        assert.is_near(1760 * layout.scale, panelRect.w, 1e-2, tag .. " wide width cap")
      end
      -- 字号可读且不高于文本框高度（防垂直裁切）
      assert.is_true(fx.byName.label_respawnCountdown.FontSize >= 20, tag .. " cd font readable")
      assert.is_true(fx.byName.label_coinCardTitle.FontSize <= fx.byName.label_coinCardTitle.Size.y, tag .. " coin title fit")
      assert.is_true(fx.byName.label_keepCardTitle.FontSize <= fx.byName.label_keepCardTitle.Size.y, tag .. " keep title fit")
    end

    -- 纯 Lua 原地更新（禁用引擎声明式 AdaptMode）
    for _, node in ipairs(fx.created) do
      assert.is_nil(node.LeftAdaptMode)
      assert.is_nil(node.RightAdaptMode)
      assert.is_nil(node.TopAdaptMode)
      assert.is_nil(node.BottomAdaptMode)
      assert.is_nil(node.AnchorXAdaptMode)
      assert.is_nil(node.AnchorYAdaptMode)
    end
  end)

  it("B1. 极端自由比例（< 4:3 与 > 21:9）及直接传 (sw, sh) 调用 ApplyLayout 不崩溃、零重叠且核心复活与购买按钮在屏内合法可点", function()
    local extremes = {
      { 800, 480 },
      { 640, 640 },
      { 480, 800 },
      { 320, 240 },
      { 3440, 1080 },
      { 2560, 800 },
    }
    local fx = make_relayout_env({ sw = 1922, sh = 1080 })
    local view = UiRespawnShopView.new()
    view:Init({
      world = fx.env.game:GetService("World"),
      rootNode = fx.rootNode,
      euiManager = fx.env.game:GetService("Players").LocalPlayer.PlayerGui.EuiManager,
      sw = 1922,
      sh = 1080,
      Vector2 = fx.env.Vector2,
      Vector4 = fx.env.Vector4,
      Color = fx.env.Color,
      Enums = fx.env.Enums,
    })
    local deadHud, rs = make_dead_payloads({ isPaused = true, pauseRemain = 8.0 })
    view:UpdateRespawn(rs, deadHud)

    for _, dim in ipairs(extremes) do
      local sw, sh = dim[1], dim[2]
      local tag = "extreme(" .. sw .. "x" .. sh .. ")"
      assert.is_true(view:ApplyLayout(sw, sh), tag)
      assert_respawn_geometry(fx, sw, sh, tag, false)
      assert_respawn_sections_clean(fx, sw, sh, tag)

      local screenRect = { x1 = 0, y1 = 0, x2 = sw, y2 = sh }
      local coinRect = compute_screen_rect(fx.byName["btn_shop_" .. GOODS_ID.COIN_RESPAWN], fx.rootNode)
      local keepRect = compute_screen_rect(fx.byName["btn_shop_" .. GOODS_ID.KEEP_RESPAWN], fx.rootNode)
      local buyRect = compute_screen_rect(fx.byName["btn_shop_" .. GOODS_ID.PERM_CNT], fx.rootNode)
      local cancelRect = compute_screen_rect(fx.byName.btn_cancelPause, fx.rootNode)
      for _, btn in ipairs({
        { coinRect, "coin" }, { keepRect, "keep" }, { buyRect, "buy" }, { cancelRect, "cancel" },
      }) do
        assert_inside(btn[1], screenRect, tag .. " " .. btn[2])
        assert.is_true(btn[1].w >= 8 and btn[1].h >= 8, tag .. " " .. btn[2] .. " clickable size")
      end
    end
    view:Destroy()
  end)

  it("C1. 阵亡打开商城（含倒计时、进度条、支付暂停与封顶/可购卡）期间连续缩放：零新建/销毁/查找、运行态与交互完整保留且几何准确更新", function()
    local fx = make_relayout_env({ sw = 1922, sh = 1080, startTime = 10.0 })
    ClientInit.Init({ env = fx.env })

    local deadHud, rsPaused = make_dead_payloads({
      serverTime = 10.0,
      remain = 12.0,
      total = 20.0,
      displaySeconds = 12,
      isPaused = true,
      pauseRemain = 11.4,
    })
    fx.stateSignal:Fire(deadHud)
    fx.stateSignal:Fire(rsPaused)

    assert.is_true(fx.byName.mask_respawn.Visible)
    assert.is_true(fx.byName.panel_pauseLockBanner.Visible)
    assert.are.equal("12s", fx.byName.label_respawnCountdown.Text)
    assert.is_near(60.0, fx.byName.bar_respawnProgress.Percent, 0.5)
    assert.matches("11%.4s", fx.byName.label_pauseLockText.Text)
    assert.are.equal("已满档", fx.byName["label_shopBtn_" .. GOODS_ID.PERM_LV].Text)
    assert.are.equal("已满档", fx.byName["label_shopBtn_" .. GOODS_ID.RESPAWN_CHARM].Text)
    assert.are.equal("+1 永久强化", fx.byName["label_shopBtn_" .. GOODS_ID.PERM_CNT].Text)
    assert.are.equal(UiStyle.STYLE.RESPAWN_BUY_CAPPED_BG_COLOR.r, fx.byName["btn_shop_" .. GOODS_ID.PERM_LV].Color.r)
    assert.are.equal(UiStyle.STYLE.RESPAWN_BUY_OPEN_BG_COLOR.r, fx.byName["btn_shop_" .. GOODS_ID.PERM_CNT].Color.r)

    local origPanelW = fx.byName.panel_respawnShop.Size.x
    local origCoinPosX = fx.byName["btn_shop_" .. GOODS_ID.COIN_RESPAWN].Position.x
    local origCardW = fx.byName["panel_shopCardBorder_" .. GOODS_ID.PERM_CNT].Size.x
    local origPauseInnerW = fx.byName.panel_pauseLockInner.Size.x
    local origSlotW = fx.byName["slot_shop_" .. GOODS_ID.PERM_CNT].Size.x

    fx.reset_create_count()
    fx.reset_find_count()

    local resizeSeq = {
      { 1920, 1441 },
      { 2402, 1080 },
      { 1440, 1080 },
      { 1280, 720 },
    }
    for i, dim in ipairs(resizeSeq) do
      fx.set_device_resolution(dim[1], dim[2])
      fx.set_time(10.0 + i * 0.05)
      fx.frameSignal:Fire()
    end

    -- 零新建、零销毁、零 FindFirstChild
    assert.are.equal(0, fx.get_create_count())
    assert.are.equal(0, fx.get_find_count())
    for _, n in ipairs(fx.created) do
      assert.is_false(n.removed)
    end

    -- 几何确已原地刷新至 1280x720（含原漏存句柄 pauseInner / woodSlot / CTA 内部）
    assert_respawn_geometry(fx, 1280, 720, "after-resize-720p", true)
    assert_respawn_sections_clean(fx, 1280, 720, "after-resize-720p")
    assert.is_true(math.abs(fx.byName.panel_respawnShop.Size.x - origPanelW) > 100)
    assert.is_true(math.abs(fx.byName["btn_shop_" .. GOODS_ID.COIN_RESPAWN].Position.x - origCoinPosX) > 50)
    assert.is_true(math.abs(fx.byName["panel_shopCardBorder_" .. GOODS_ID.PERM_CNT].Size.x - origCardW) > 50)
    assert.is_true(math.abs(fx.byName.panel_pauseLockInner.Size.x - origPauseInnerW) > 100)
    assert.is_true(math.abs(fx.byName["slot_shop_" .. GOODS_ID.PERM_CNT].Size.x - origSlotW) > 5)

    -- 商城显隐、倒计时冻结、进度条、支付暂停横幅（随 0.2s 帧推进 11.4s -> 11.2s）及各商品卡已购/封顶/可购态完整保留
    assert.is_true(fx.byName.mask_respawn.Visible)
    assert.is_true(fx.byName.panel_pauseLockBanner.Visible)
    assert.are.equal("12s", fx.byName.label_respawnCountdown.Text)
    assert.are.equal("倒计时已冻结", fx.byName.label_respawnCountdownSub.Text)
    assert.is_near(60.0, fx.byName.bar_respawnProgress.Percent, 0.5)
    assert.matches("11%.2s", fx.byName.label_pauseLockText.Text)
    assert.are.equal("已满档", fx.byName["label_shopBtn_" .. GOODS_ID.PERM_LV].Text)
    assert.are.equal("已满档", fx.byName["label_shopBtn_" .. GOODS_ID.RESPAWN_CHARM].Text)
    assert.are.equal("+1 永久强化", fx.byName["label_shopBtn_" .. GOODS_ID.PERM_CNT].Text)
    assert.are.equal(UiStyle.STYLE.RESPAWN_BUY_CAPPED_BG_COLOR.r, fx.byName["btn_shop_" .. GOODS_ID.PERM_LV].Color.r)
    assert.are.equal(UiStyle.STYLE.RESPAWN_BUY_OPEN_BG_COLOR.r, fx.byName["btn_shop_" .. GOODS_ID.PERM_CNT].Color.r)
    assert.matches("冰雪球", fx.byName.label_keepLossSummary.Text)

    -- 缩放后交互回调完整保留（封顶不可买、可购卡触发购买、取消支付恢复可用）
    fx.byName["btn_shop_" .. GOODS_ID.PERM_LV].OnClicked:Fire("p1")
    assert.are.equal(0, #fx.promptedGoods)
    fx.byName["btn_shop_" .. GOODS_ID.PERM_CNT].OnClicked:Fire("p1")
    assert.are.equal(1, #fx.promptedGoods)
    assert.are.equal(GOODS_ID.PERM_CNT, fx.promptedGoods[1])
    fx.byName.btn_cancelPause.OnClicked:Fire("p1")
    assert.is_true(#fx.sentIntents >= 1)

    -- 关闭复活商城后再缩放：保持隐藏，不意外弹回可见
    fx.stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 12.0,
      visible = false,
      state = Config.PLAYER_STATE.ALIVE,
      respawnRemain = 0.0,
      respawnTotal = 20.0,
    })
    assert.is_false(fx.byName.mask_respawn.Visible)
    fx.set_device_resolution(2280, 1080)
    fx.set_time(12.2)
    fx.frameSignal:Fire()
    assert.is_false(fx.byName.mask_respawn.Visible)
    assert.is_near(2280, fx.byName.scrim_respawn.Size.x, 1e-2)
  end)

  it("C2. 非暂停倒计时态缩放保持暂停横幅隐藏、缓存 _lastRespawnState 且 Destroy 后 ApplyLayout 安全返回 false", function()
    local fx = make_relayout_env({ sw = 1922, sh = 1080, startTime = 20.0 })
    local rt = ClientInit.Init({ env = fx.env })
    local deadHud, rsNormal = make_dead_payloads({
      serverTime = 20.0,
      remain = 15.0,
      total = 20.0,
      displaySeconds = 15,
      isPaused = false,
    })
    fx.stateSignal:Fire(deadHud)
    fx.stateSignal:Fire(rsNormal)

    assert.is_true(fx.byName.mask_respawn.Visible)
    assert.is_false(fx.byName.panel_pauseLockBanner.Visible)
    assert.is_table(rt.views.respawn._lastRespawnState)
    assert.are.equal("15s", fx.byName.label_respawnCountdown.Text)
    assert.is_near(75.0, fx.byName.bar_respawnProgress.Percent, 0.5)

    fx.reset_create_count()
    fx.reset_find_count()
    fx.set_device_resolution(1920, 1199)
    fx.set_time(20.0)
    fx.frameSignal:Fire()

    assert.are.equal(0, fx.get_create_count())
    assert.are.equal(0, fx.get_find_count())
    assert.is_true(fx.byName.mask_respawn.Visible)
    assert.is_false(fx.byName.panel_pauseLockBanner.Visible)
    assert.are.equal("15s", fx.byName.label_respawnCountdown.Text)
    assert.is_near(75.0, fx.byName.bar_respawnProgress.Percent, 0.5)
    assert_respawn_geometry(fx, 1920, 1199, "normal-16:10", true)
    assert_respawn_sections_clean(fx, 1920, 1199, "normal-16:10")

    local respawnView = rt.views.respawn
    ClientInit.Destroy()
    assert.is_nil(respawnView._lastRespawnState)
    assert.is_false(respawnView:ApplyLayout(1280, 720))
  end)
end)
