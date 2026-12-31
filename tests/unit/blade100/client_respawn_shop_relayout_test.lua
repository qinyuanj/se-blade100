local Config = require("common.kernel.api").Config
local Stats = require("common.kernel.api").Stats
local Protocol = require("common.protocol.api").Protocol
local ClientInit = require("client.app.api").Bootstrap
local UiStyle = require("client.ui_kit.api").UiStyle
local UiLayout = require("client.ui_kit.api").UiLayout
local UiRespawnShopView = require("client.menus.api").UiRespawnShopView
local RelayoutEnv = require("tests.support.relayout_test_env")

local compute_screen_rect = RelayoutEnv.compute_screen_rect
local overlap_area = RelayoutEnv.overlap_area
local assert_inside = RelayoutEnv.assert_inside
local estimate_line_px = RelayoutEnv.estimate_line_px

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

local function make_relayout_env(opts)
  local merged = {}
  for k, v in pairs(opts or {}) do
    merged[k] = v
  end
  if merged.playerState == nil then
    merged.playerState = Config.PLAYER_STATE.DEAD
  end
  return RelayoutEnv.make_relayout_env(merged)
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
    respawnCount = 36,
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

  local panelRect = compute_screen_rect(fx.byName.panel_respawnShop, fx.rootNode)
  assert.is_near(layout.respawn.modalCenter.x, panelRect.cx, 1e-2, tag .. " panel.cx")
  assert.is_near(sh * 0.5, panelRect.cy, 1e-2, tag .. " panel.cy centered")
  assert.is_near(layout.respawn.modalCenter.y, panelRect.cy, 1e-2, tag .. " panel.cy")
  assert.is_near(layout.respawn.modalW, panelRect.w, 1e-2, tag .. " panel.w")
  assert.is_near(layout.respawn.modalH, panelRect.h, 1e-2, tag .. " panel.h")
  assert.is_true(panelRect.w <= 2280 * layout.scale + 1e-2, tag .. " max width cap")
  assert.is_true(panelRect.h >= sh * 0.85 - 1e-2, tag .. " panel fills full screen height")
  assert_inside(panelRect, screenRect, tag .. " panel in screen")
  if checkStrictNoOverlap then
    assert.is_true(panelRect.x1 >= layout.respawn.safeSide - 1e-2, tag .. " left safeSide")
    assert.is_true(panelRect.x2 <= sw - layout.respawn.safeSide + 1e-2, tag .. " right safeSide")
  end
end

local function assert_respawn_sections_clean(fx, _sw, _sh, tag)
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

  local leftTitle = compute_screen_rect(fx.byName.label_respawn_title, fx.rootNode)
  local leftSummary = compute_screen_rect(fx.byName.label_respawnSummary, fx.rootNode)
  local midCd = compute_screen_rect(fx.byName.label_respawnCountdown, fx.rootNode)
  local midSub = compute_screen_rect(fx.byName.label_respawnCountdownSub, fx.rootNode)
  local rightTimes = compute_screen_rect(fx.byName.label_respawnTimes, fx.rootNode)
  local progRect = compute_screen_rect(fx.byName.img_respawnProgressBg, fx.rootNode)
  local pauseRect = compute_screen_rect(fx.byName.panel_pauseLockBanner, fx.rootNode)
  local pauseInnerRect = compute_screen_rect(fx.byName.panel_pauseLockInner, fx.rootNode)
  local lockIconRect = compute_screen_rect(fx.byName.img_pauseLockIcon, fx.rootNode)
  local pauseTxtRect = compute_screen_rect(fx.byName.label_pauseLockText, fx.rootNode)
  local cancelRect = compute_screen_rect(fx.byName.btn_cancelPause, fx.rootNode)

  for _, item in ipairs({
    { leftTitle, "title" }, { leftSummary, "summary" }, { midCd, "cd" }, { midSub, "cdSub" },
    { rightTimes, "times" }, { progRect, "prog" }, { pauseRect, "pause" },
  }) do
    assert_inside(item[1], topRect, tag .. " top." .. item[2])
  end
  assert.are.equal(0, overlap_area(leftTitle, leftSummary), tag .. " left rows")
  assert.are.equal(0, overlap_area(midCd, midSub), tag .. " mid rows")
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
    local totalLblRect = compute_screen_rect(fx.byName["label_shopTotal_" .. goodsId], fx.rootNode)
    local preDeathLblRect = compute_screen_rect(fx.byName["label_shopPreDeath_" .. goodsId], fx.rootNode)
    local buyRect = compute_screen_rect(fx.byName["btn_shop_" .. goodsId], fx.rootNode)

    assert_inside(totalLblRect, stripRect, tag .. " " .. goodsId .. ".totalLbl")
    assert_inside(preDeathLblRect, stripRect, tag .. " " .. goodsId .. ".preDeathLbl")
    assert.are.equal(0, overlap_area(totalLblRect, preDeathLblRect), tag .. " " .. goodsId .. " total vs preDeath")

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

  local coinRect = compute_screen_rect(fx.byName["btn_shop_" .. GOODS_ID.COIN_RESPAWN], fx.rootNode)
  local keepRect = compute_screen_rect(fx.byName["btn_shop_" .. GOODS_ID.KEEP_RESPAWN], fx.rootNode)
  assert_inside(coinRect, botRect, tag .. " coinBtn")
  assert_inside(keepRect, botRect, tag .. " keepBtn")
  assert.are.equal(0, overlap_area(coinRect, keepRect), tag .. " coin vs keep")
  assert.is_true(coinRect.x2 <= keepRect.x1 + 1e-2, tag .. " coin left of keep")

  local coinPriceIconNode = fx.byName["img_priceIcon_" .. GOODS_ID.COIN_RESPAWN]
  local coinPriceLabelNode = fx.byName["label_priceAmount_" .. GOODS_ID.COIN_RESPAWN]
  local coinIcon = compute_screen_rect(coinPriceIconNode, fx.rootNode)
  local coinPriceLabel = compute_screen_rect(coinPriceLabelNode, fx.rootNode)
  local coinTitle = compute_screen_rect(fx.byName.label_coinCardTitle, fx.rootNode)
  local coinSub = compute_screen_rect(fx.byName.label_autoRespawnStatus, fx.rootNode)
  assert_inside(coinTitle, coinRect, tag .. " coinTitle")
  assert_inside(coinSub, coinRect, tag .. " coinSub")
  if coinPriceIconNode.Visible ~= false then
    assert_inside(coinIcon, coinRect, tag .. " coinIcon")
    assert_inside(coinPriceLabel, coinRect, tag .. " coinPriceLabel")
    assert.are.equal(0, overlap_area(coinIcon, coinTitle), tag .. " coin icon vs title")
    assert.are.equal(0, overlap_area(coinPriceLabel, coinTitle), tag .. " coin price vs title")
    assert.are.equal(0, overlap_area(coinIcon, coinPriceLabel), tag .. " coin icon vs price")
  else
    assert.is_near(coinRect.cx, coinTitle.cx, 1e-2, tag .. " coin title centered when unquoted")
  end
  assert.are.equal(0, overlap_area(coinTitle, coinSub), tag .. " coin title vs sub")

  local keepPriceIconNode = fx.byName["img_priceIcon_" .. GOODS_ID.KEEP_RESPAWN]
  local keepPriceLabelNode = fx.byName["label_priceAmount_" .. GOODS_ID.KEEP_RESPAWN]
  local keepIcon = compute_screen_rect(keepPriceIconNode, fx.rootNode)
  local keepPriceLabel = compute_screen_rect(keepPriceLabelNode, fx.rootNode)
  local keepTitle = compute_screen_rect(fx.byName.label_keepCardTitle, fx.rootNode)
  local keepSub = compute_screen_rect(fx.byName.label_keepCardDesc, fx.rootNode)
  assert_inside(keepTitle, keepRect, tag .. " keepTitle")
  assert_inside(keepSub, keepRect, tag .. " keepSub")
  if keepPriceIconNode.Visible ~= false then
    assert_inside(keepIcon, keepRect, tag .. " keepIcon")
    assert_inside(keepPriceLabel, keepRect, tag .. " keepPriceLabel")
    assert.are.equal(0, overlap_area(keepIcon, keepTitle), tag .. " keep icon vs title")
    assert.are.equal(0, overlap_area(keepPriceLabel, keepTitle), tag .. " keep price vs title")
    assert.are.equal(0, overlap_area(keepIcon, keepPriceLabel), tag .. " keep icon vs price")
  else
    assert.is_near(keepRect.cx, keepTitle.cx, 1e-2, tag .. " keep title centered when unquoted")
  end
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
        local expectedW = math.min(c.sw - 2 * layout.respawn.safeSide, 2280 * layout.scale)
        assert.is_near(expectedW, panelRect.w, 1e-2, tag .. " wide width cap")
      end
      if c.sw == 1280 and c.sh == 720 then
        local nameLbl = fx.byName["label_shopName_" .. GOODS_ID.PERM_CNT]
        local tierLbl = fx.byName["label_shopTier_" .. GOODS_ID.PERM_CNT]
        local totalLbl = fx.byName["label_shopTotal_" .. GOODS_ID.PERM_CNT]
        local preLbl = fx.byName["label_shopPreDeath_" .. GOODS_ID.PERM_CNT]
        local buyLbl = fx.byName["label_shopBtn_" .. GOODS_ID.PERM_CNT]
        assert.is_true(nameLbl.FontSize >= 22 and nameLbl.FontSize <= nameLbl.Size.y, "720p card name readable")
        assert.is_true(tierLbl.FontSize >= 18 and tierLbl.FontSize <= tierLbl.Size.y, "720p card tier readable")
        assert.is_true(totalLbl.FontSize >= 15 and totalLbl.FontSize <= totalLbl.Size.y, "720p card total readable")
        assert.is_true(preLbl.FontSize >= 15 and preLbl.FontSize <= preLbl.Size.y, "720p card preDeath readable")
        assert.is_true(buyLbl.FontSize >= 20 and buyLbl.FontSize <= buyLbl.Size.y, "720p card buy readable")
      end
      if c.sw >= 1166 and c.sh >= 720 then
        for _, gid in ipairs({
          GOODS_ID.PERM_LV, GOODS_ID.PERM_CNT, GOODS_ID.PERM_SPD,
          GOODS_ID.PERM_LEN, GOODS_ID.PERM_MOVE, GOODS_ID.PERM_HP, GOODS_ID.RESPAWN_CHARM,
        }) do
          for _, prefix in ipairs({ "label_shopTier_", "label_shopTotal_", "label_shopPreDeath_", "label_shopBtn_" }) do
            local lbl = fx.byName[prefix .. gid]
            assert.is_not_nil(lbl)
            local estW = estimate_line_px(lbl.Text or "", lbl.FontSize or 0)
            assert.is_true(
              estW <= lbl.Size.x,
              string.format("%s %s%s 水平单行超宽: est=%.1f > box=%.1f (%s)", tag, prefix, gid, estW, lbl.Size.x, tostring(lbl.Text))
            )
          end
        end
      end
      assert.is_true(fx.byName.label_respawnCountdown.FontSize >= 20, tag .. " cd font readable")
      assert.is_true(fx.byName.label_coinCardTitle.FontSize <= fx.byName.label_coinCardTitle.Size.y, tag .. " coin title fit")
      assert.is_true(fx.byName.label_keepCardTitle.FontSize <= fx.byName.label_keepCardTitle.Size.y, tag .. " keep title fit")
    end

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
    assert.are.equal("已购满", fx.byName["label_shopBtn_" .. GOODS_ID.PERM_LV].Text)
    assert.are.equal("已购满", fx.byName["label_shopBtn_" .. GOODS_ID.RESPAWN_CHARM].Text)
    assert.are.equal("购买", fx.byName["label_shopBtn_" .. GOODS_ID.PERM_CNT].Text)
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

    assert.are.equal(0, fx.get_create_count())
    assert.are.equal(0, fx.get_find_count())
    for _, n in ipairs(fx.created) do
      assert.is_false(n.removed)
    end

    assert_respawn_geometry(fx, 1280, 720, "after-resize-720p", true)
    assert_respawn_sections_clean(fx, 1280, 720, "after-resize-720p")
    assert.is_true(math.abs(fx.byName.panel_respawnShop.Size.x - origPanelW) > 100)
    assert.is_true(math.abs(fx.byName["btn_shop_" .. GOODS_ID.COIN_RESPAWN].Position.x - origCoinPosX) > 50)
    assert.is_true(math.abs(fx.byName["panel_shopCardBorder_" .. GOODS_ID.PERM_CNT].Size.x - origCardW) > 50)
    assert.is_true(math.abs(fx.byName.panel_pauseLockInner.Size.x - origPauseInnerW) > 100)
    assert.is_true(math.abs(fx.byName["slot_shop_" .. GOODS_ID.PERM_CNT].Size.x - origSlotW) > 5)

    assert.is_true(fx.byName.mask_respawn.Visible)
    assert.is_true(fx.byName.panel_pauseLockBanner.Visible)
    assert.are.equal("12s", fx.byName.label_respawnCountdown.Text)
    assert.are.equal("倒计时已冻结", fx.byName.label_respawnCountdownSub.Text)
    assert.is_near(60.0, fx.byName.bar_respawnProgress.Percent, 0.5)
    assert.matches("11%.2s", fx.byName.label_pauseLockText.Text)
    assert.are.equal("已购满", fx.byName["label_shopBtn_" .. GOODS_ID.PERM_LV].Text)
    assert.are.equal("已购满", fx.byName["label_shopBtn_" .. GOODS_ID.RESPAWN_CHARM].Text)
    assert.are.equal("购买", fx.byName["label_shopBtn_" .. GOODS_ID.PERM_CNT].Text)
    assert.are.equal(UiStyle.STYLE.RESPAWN_BUY_CAPPED_BG_COLOR.r, fx.byName["btn_shop_" .. GOODS_ID.PERM_LV].Color.r)
    assert.are.equal(UiStyle.STYLE.RESPAWN_BUY_OPEN_BG_COLOR.r, fx.byName["btn_shop_" .. GOODS_ID.PERM_CNT].Color.r)
    assert.matches("冰雪球", fx.byName.label_keepLossSummary.Text)

    fx.byName["btn_shop_" .. GOODS_ID.PERM_LV].OnClicked:Fire("p1")
    assert.are.equal(0, #fx.promptedGoods)
    fx.byName["btn_shop_" .. GOODS_ID.PERM_CNT].OnClicked:Fire("p1")
    assert.are.equal(1, #fx.promptedGoods)
    assert.are.equal(GOODS_ID.PERM_CNT, fx.promptedGoods[1])
    fx.byName.btn_cancelPause.OnClicked:Fire("p1")
    assert.is_true(#fx.sentIntents >= 1)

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

  it("D1. 按钮状态文案严格区分已购满 / 不可购买 / 价格，且阵亡期间购买永久强化不会篡改阵亡前数值（含协议 preDeathStats 与前端冻结兜底）", function()
    local fx = make_relayout_env({ sw = 1280, sh = 720, startTime = 30.0 })
    local view = UiRespawnShopView.new()
    view:Init({
      world = fx.env.game:GetService("World"),
      rootNode = fx.rootNode,
      euiManager = fx.env.game:GetService("Players").LocalPlayer.PlayerGui.EuiManager,
      sw = 1280,
      sh = 720,
      Vector2 = fx.env.Vector2,
      Vector4 = fx.env.Vector4,
      Color = fx.env.Color,
      Enums = fx.env.Enums,
      getGoodsQuote = function(goodsId)
        if goodsId == GOODS_ID.PERM_CNT then return { amount = 60, currency = "gold" } end
        return nil
      end,
    })

    local permAtDeath = { lv = 0, cnt = 1, spd = 0, len = 0, move = 1, hp = 0 }
    local runAtDeath = { lv = 2, cnt = 2, spd = 1, len = 1, move = 2, hp = 1 }
    local statsAtDeath = Stats.compute(permAtDeath, runAtDeath, false, false)
    local serverPlayer = {
      userId = "p1",
      state = Config.PLAYER_STATE.DEAD,
      killCount = 9,
      killStreak = 4,
      respawnCount = 1,
      respawnRemain = 10.0,
      respawnTotal = 10.0,
      permRespawnCharmCount = 2,
      permStats = { lv = 0, cnt = 1, spd = 0, len = 0, move = 1, hp = 0 },
      runStats = runAtDeath,
      stats = statsAtDeath,
      health = 0,
      blades = {},
      heldItem = "Snowball",
      deathSnapshot = {
        deathId = "p1#1",
        deathSeq = 1,
        runStats = runAtDeath,
        heldItem = "Snowball",
      },
    }

    local hudPayload = Protocol.build_hud_payload(serverPlayer, 30.0)
    assert.are.equal(9, hudPayload.killCount)

    local rs1 = Protocol.build_respawn_payload(serverPlayer, 30.0)
    assert.is_table(rs1.preDeathStats)
    assert.are.equal(2, rs1.preDeathStats.bladeLevel)
    assert.are.equal(5, rs1.preDeathStats.bladeCount)
    assert.are.equal(3, rs1.preDeathStats.moveSteps)
    assert.are.equal(1, rs1.preDeathStats.hpSteps)

    rs1.shopItems = {
      { goodsId = GOODS_ID.PERM_LV, current = Config.MAX_PERM_STEPS, max = Config.MAX_PERM_STEPS, capped = true, disabled = true },
      { goodsId = GOODS_ID.PERM_SPD, current = 0, max = Config.MAX_PERM_STEPS, capped = false, disabled = true },
      { goodsId = GOODS_ID.PERM_CNT, current = 1, max = Config.MAX_PERM_STEPS, capped = false, disabled = false },
    }
    view:UpdateRespawn(rs1, hudPayload)

    local cards = view.nodes.shopCards
    assert.are.equal("已购满", cards[GOODS_ID.PERM_LV].buyLabel.Text)
    assert.are.equal("不可购买", cards[GOODS_ID.PERM_SPD].buyLabel.Text)
    assert.are.equal("购买", cards[GOODS_ID.PERM_CNT].buyLabel.Text)
    assert.is_true(cards[GOODS_ID.PERM_CNT].priceIcon.Visible)
    assert.are.equal(UiStyle.STYLE.ASSET_GOLD_BEAN, cards[GOODS_ID.PERM_CNT].priceIcon.Image)
    assert.is_true(cards[GOODS_ID.PERM_CNT].priceLabel.Visible)
    assert.are.equal("60", cards[GOODS_ID.PERM_CNT].priceLabel.Text)
    assert.is_false(cards[GOODS_ID.PERM_LV].priceIcon.Visible)
    assert.is_false(cards[GOODS_ID.PERM_SPD].priceIcon.Visible)
    assert.are.equal("初始：Lv.1 3/22", cards[GOODS_ID.PERM_CNT].totalLabel.Text)
    assert.are.equal("阵亡前：Lv.3 5/22", cards[GOODS_ID.PERM_CNT].preDeathLabel.Text)
    assert.are.equal("初始：Lv.1 110%/300%", cards[GOODS_ID.PERM_MOVE].totalLabel.Text)
    assert.are.equal("阵亡前：Lv.3 130%/300%", cards[GOODS_ID.PERM_MOVE].preDeathLabel.Text)

    serverPlayer.permStats.cnt = 2
    serverPlayer.permStats.move = 2
    local rs2 = Protocol.build_respawn_payload(serverPlayer, 31.0)
    assert.are.equal(5, rs2.preDeathStats.bladeCount)
    assert.are.equal(3, rs2.preDeathStats.moveSteps)
    view:UpdateRespawn(rs2, hudPayload)

    assert.are.equal("初始：Lv.2 4/22", cards[GOODS_ID.PERM_CNT].totalLabel.Text)
    assert.are.equal("阵亡前：Lv.3 5/22", cards[GOODS_ID.PERM_CNT].preDeathLabel.Text)
    assert.are.equal("初始：Lv.2 120%/300%", cards[GOODS_ID.PERM_MOVE].totalLabel.Text)
    assert.are.equal("阵亡前：Lv.3 130%/300%", cards[GOODS_ID.PERM_MOVE].preDeathLabel.Text)

    view:UpdateRespawn({ visible = false, state = Config.PLAYER_STATE.ALIVE })
    view:UpdateRespawn({
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnCount = 2,
      respawnRemain = 12.0,
      respawnTotal = 12.0,
      permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
    }, {
      bladeLevel = 2,
      bladeCount = 4,
      bladeSpeedDeg = 90,
      bladeLength = 3.0,
      walkSpeed = 6.6,
      maxHealth = 600,
      runStats = { lv = 1, cnt = 2, spd = 1, len = 1, move = 1, hp = 1 },
    })
    assert.are.equal("初始：Lv.0 10/210", cards[GOODS_ID.PERM_LV].totalLabel.Text)
    assert.are.equal("阵亡前：Lv.2 30/210", cards[GOODS_ID.PERM_LV].preDeathLabel.Text)
    assert.are.equal("初始：Lv.0 100%/300%", cards[GOODS_ID.PERM_MOVE].totalLabel.Text)

    view:UpdateRespawn({
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnCount = 2,
      respawnRemain = 11.0,
      respawnTotal = 12.0,
      permStats = { lv = 2, cnt = 2, spd = 1, len = 1, move = 2, hp = 1 },
    }, {
      bladeLevel = 4,
      bladeCount = 6,
      bladeSpeedDeg = 120,
      bladeLength = 4.0,
      walkSpeed = 7.8,
      maxHealth = 700,
      runStats = { lv = 1, cnt = 2, spd = 1, len = 1, move = 1, hp = 1 },
    })
    assert.are.equal("初始：Lv.2 30/210", cards[GOODS_ID.PERM_LV].totalLabel.Text)
    assert.are.equal("阵亡前：Lv.2 30/210", cards[GOODS_ID.PERM_LV].preDeathLabel.Text)
    assert.are.equal("初始：Lv.2 120%/300%", cards[GOODS_ID.PERM_MOVE].totalLabel.Text)
    assert.are.equal("阵亡前：Lv.1 110%/300%", cards[GOODS_ID.PERM_MOVE].preDeathLabel.Text)

    view:UpdateRespawn({
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnCount = 3,
      respawnRemain = 14.0,
      respawnTotal = 14.0,
      permStats = { lv = 2, cnt = 2, spd = 1, len = 1, move = 2, hp = 1 },
    }, {
      bladeLevel = 5,
      bladeCount = 7,
      bladeSpeedDeg = 135,
      bladeLength = 4.5,
      walkSpeed = 8.4,
      maxHealth = 800,
    })
    assert.are.equal("阵亡前：Lv.5 60/210", cards[GOODS_ID.PERM_LV].preDeathLabel.Text)

    view:Destroy()
  end)

  it("D2. Bootstrap 复活商城经 CommodityService 按 CurrencyType 键读取编辑器价格，以及 GetGoods() 的 map 与 array 双格式回退", function()
    local CurrencyType = RelayoutEnv.CURRENCY_TYPE
    local function open_shop_with_commodity_service(commodityService)
      local fx = make_relayout_env({
        sw = 1922,
        sh = 1080,
        commodityService = commodityService,
      })
      ClientInit.Init({ env = fx.env })
      local zeroPerm = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }
      fx.stateSignal:Fire({
        kind = "respawn_state",
        serverTime = 50.0,
        visible = true,
        state = Config.PLAYER_STATE.DEAD,
        respawnRemain = 10.0,
        respawnTotal = 10.0,
        displaySeconds = 10,
        respawnCount = 1,
        permRespawnCharmCount = 0,
        permStats = zeroPerm,
        preDeathStats = Protocol.normalize_pre_death_stats(nil, zeroPerm, nil),
      })
      return fx
    end

    local fxPreferred = open_shop_with_commodity_service({
      GetGoodsInfo = function(_, id)
        if id == GOODS_ID.PERM_LV then
          return { Price = { [CurrencyType.GOLD] = 60 } }
        elseif id == GOODS_ID.PERM_CNT then
          return { Price = { [CurrencyType.GALLERY] = 25.4 } }
        elseif id == GOODS_ID.PERM_SPD then
          return { Price = { GoldBean = 88 }, BuyCoinNum = 88 }
        end
        return nil
      end,
    })
    local function assert_card_quote(byName, goodsId, expectedIcon, expectedAmount)
      assert.are.equal("购买", byName["label_shopBtn_" .. goodsId].Text)
      assert.is_true(byName["img_priceIcon_" .. goodsId].Visible)
      assert.are.equal(expectedIcon, byName["img_priceIcon_" .. goodsId].Image)
      assert.is_true(byName["label_priceAmount_" .. goodsId].Visible)
      assert.are.equal(expectedAmount, byName["label_priceAmount_" .. goodsId].Text)
    end
    local function assert_card_unquoted(byName, goodsId)
      assert.are.equal("购买", byName["label_shopBtn_" .. goodsId].Text)
      assert.is_false(byName["img_priceIcon_" .. goodsId].Visible)
      assert.is_false(byName["label_priceAmount_" .. goodsId].Visible)
    end
    assert_card_quote(fxPreferred.byName, GOODS_ID.PERM_LV, UiStyle.STYLE.ASSET_GOLD_BEAN, "60")
    assert_card_quote(fxPreferred.byName, GOODS_ID.PERM_CNT, UiStyle.STYLE.ASSET_GALLERY_COIN, "25")
    assert.are.equal("购买", fxPreferred.byName["label_shopBtn_" .. GOODS_ID.PERM_SPD].Text)
    assert.are.equal("购买", fxPreferred.byName["label_shopBtn_" .. GOODS_ID.PERM_LEN].Text)
    assert_card_unquoted(fxPreferred.byName, GOODS_ID.PERM_SPD)
    assert_card_unquoted(fxPreferred.byName, GOODS_ID.PERM_LEN)
    ClientInit.Destroy()

    local fxMulti = open_shop_with_commodity_service({
      GetGoodsInfo = function(_, id)
        if id == GOODS_ID.PERM_LV then
          return { Price = { [CurrencyType.GOLD] = 0, [CurrencyType.GALLERY] = 100 } }
        elseif id == GOODS_ID.PERM_CNT then
          return { Price = { [CurrencyType.GALLERY] = 100, [CurrencyType.GOLD] = 60 } }
        end
        return nil
      end,
    })
    assert_card_quote(fxMulti.byName, GOODS_ID.PERM_LV, UiStyle.STYLE.ASSET_GALLERY_COIN, "100")
    assert_card_quote(fxMulti.byName, GOODS_ID.PERM_CNT, UiStyle.STYLE.ASSET_GOLD_BEAN, "60")
    ClientInit.Destroy()

    local fxMap = open_shop_with_commodity_service({
      GetGoods = function()
        return {
          [GOODS_ID.PERM_LV] = { Price = { [CurrencyType.GOLD] = 120 } },
          [GOODS_ID.PERM_CNT] = { Price = { [CurrencyType.GALLERY] = 40 } },
        }
      end,
    })
    assert_card_quote(fxMap.byName, GOODS_ID.PERM_LV, UiStyle.STYLE.ASSET_GOLD_BEAN, "120")
    assert_card_quote(fxMap.byName, GOODS_ID.PERM_CNT, UiStyle.STYLE.ASSET_GALLERY_COIN, "40")
    ClientInit.Destroy()

    local fxArr = open_shop_with_commodity_service({
      GetGoods = function()
        return {
          { ProductId = GOODS_ID.PERM_LV, Price = { [CurrencyType.GOLD] = 55 } },
          { RawId = GOODS_ID.PERM_CNT, Price = { [CurrencyType.GOLD] = 65 } },
          { GoodsId = GOODS_ID.PERM_SPD, Price = { [CurrencyType.GALLERY] = 75 } },
          { Id = GOODS_ID.PERM_LEN, Price = { [CurrencyType.GOLD] = 85 } },
        }
      end,
    })
    assert_card_quote(fxArr.byName, GOODS_ID.PERM_LV, UiStyle.STYLE.ASSET_GOLD_BEAN, "55")
    assert_card_quote(fxArr.byName, GOODS_ID.PERM_CNT, UiStyle.STYLE.ASSET_GOLD_BEAN, "65")
    assert_card_quote(fxArr.byName, GOODS_ID.PERM_SPD, UiStyle.STYLE.ASSET_GALLERY_COIN, "75")
    assert_card_quote(fxArr.byName, GOODS_ID.PERM_LEN, UiStyle.STYLE.ASSET_GOLD_BEAN, "85")
    assert_card_unquoted(fxArr.byName, GOODS_ID.PERM_MOVE)
  end)

  it("D3. 1.2 商城 19 次上限判定（1~18 可购、19/Lv.20 已购满）与满配 Lv.20 极长文案全分辨率零溢宽零重叠", function()
    local fx = make_relayout_env({ sw = 1922, sh = 1080 })
    ClientInit.Init({ env = fx.env })

    local permGoods = {
      { gid = GOODS_ID.PERM_LV,   key = "lv" },
      { gid = GOODS_ID.PERM_CNT,  key = "cnt" },
      { gid = GOODS_ID.PERM_SPD,  key = "spd" },
      { gid = GOODS_ID.PERM_LEN,  key = "len" },
      { gid = GOODS_ID.PERM_MOVE, key = "move" },
      { gid = GOODS_ID.PERM_HP,   key = "hp" },
    }

    for step = 0, Config.MAX_PERM_STEPS - 1 do
      local perm = { lv = step, cnt = step, spd = step, len = step, move = step, hp = step }
      fx.stateSignal:Fire({
        kind = "respawn_state",
        serverTime = 50.0 + step * 0.1,
        visible = true,
        state = Config.PLAYER_STATE.DEAD,
        respawnRemain = 10.0,
        respawnTotal = 10.0,
        displaySeconds = 10,
        respawnCount = 1,
        permRespawnCharmCount = 0,
        permStats = perm,
        preDeathStats = Protocol.normalize_pre_death_stats(nil, perm, nil),
      })
      for _, entry in ipairs(permGoods) do
        assert.are.equal("购买", fx.byName["label_shopBtn_" .. entry.gid].Text, "step=" .. step .. " " .. entry.key .. " should stay buyable")
      end
    end

    assert.are.equal("初始：Lv.19 290%/300%", fx.byName["label_shopTotal_" .. GOODS_ID.PERM_MOVE].Text)

    local maxPerm = { lv = 20, cnt = 20, spd = 20, len = 20, move = 20, hp = 20 }
    local maxPre = Protocol.normalize_pre_death_stats(nil, maxPerm, nil)
    fx.stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 60.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 10.0,
      respawnTotal = 10.0,
      displaySeconds = 10,
      respawnCount = 2,
      permRespawnCharmCount = 12,
      permStats = maxPerm,
      preDeathStats = maxPre,
    })

    for _, entry in ipairs(permGoods) do
      assert.are.equal("已购满", fx.byName["label_shopBtn_" .. entry.gid].Text, entry.key .. " capped at 20")
    end
    assert.are.equal("初始：Lv.20 210/210", fx.byName["label_shopTotal_" .. GOODS_ID.PERM_LV].Text)
    assert.are.equal("阵亡前：Lv.20 210/210", fx.byName["label_shopPreDeath_" .. GOODS_ID.PERM_LV].Text)
    assert.are.equal("初始：Lv.20 22/22", fx.byName["label_shopTotal_" .. GOODS_ID.PERM_CNT].Text)
    assert.are.equal("阵亡前：Lv.20 22/22", fx.byName["label_shopPreDeath_" .. GOODS_ID.PERM_CNT].Text)
    assert.are.equal("初始：Lv.20 360/360°/s", fx.byName["label_shopTotal_" .. GOODS_ID.PERM_SPD].Text)
    assert.are.equal("阵亡前：Lv.20 360/360°/s", fx.byName["label_shopPreDeath_" .. GOODS_ID.PERM_SPD].Text)
    assert.are.equal("初始：Lv.20 12.0/12.0m", fx.byName["label_shopTotal_" .. GOODS_ID.PERM_LEN].Text)
    assert.are.equal("阵亡前：Lv.20 12.0/12.0m", fx.byName["label_shopPreDeath_" .. GOODS_ID.PERM_LEN].Text)
    assert.are.equal("初始：Lv.20 300%/300%", fx.byName["label_shopTotal_" .. GOODS_ID.PERM_MOVE].Text)
    assert.are.equal("阵亡前：Lv.20 300%/300%", fx.byName["label_shopPreDeath_" .. GOODS_ID.PERM_MOVE].Text)
    assert.are.equal("初始：Lv.20 2500/2500", fx.byName["label_shopTotal_" .. GOODS_ID.PERM_HP].Text)
    assert.are.equal("阵亡前：Lv.20 2500/2500", fx.byName["label_shopPreDeath_" .. GOODS_ID.PERM_HP].Text)

    local resolutions = {
      { "4:3 1024x768",  1024, 768 },
      { "4:3 1440x1080", 1440, 1080 },
      { "4:3 1920x1441", 1920, 1441 },
      { "16:10 1280x800", 1280, 800 },
      { "16:10 1728x1080", 1728, 1080 },
      { "16:10 1920x1199", 1920, 1199 },
      { "16:9 1280x720", 1280, 720 },
      { "16:9 1366x768", 1366, 768 },
      { "16:9 1922x1080", 1922, 1080 },
      { "19:9 2280x1080", 2280, 1080 },
      { "19.5:9 2340x1080", 2340, 1080 },
      { "20:9 2402x1080", 2402, 1080 },
      { "21:9 2520x1080", 2520, 1080 },
      { "ultra 3440x1080", 3440, 1080 },
      { "narrow 960x540", 960, 540 },
    }

    for idx, r in ipairs(resolutions) do
      local tag, sw, sh = r[1], r[2], r[3]
      fx.set_device_resolution(sw, sh)
      fx.set_time(65.0 + idx * 0.1)
      fx.frameSignal:Fire()
      assert_respawn_sections_clean(fx, sw, sh, tag)
      for _, entry in ipairs(permGoods) do
        for _, prefix in ipairs({ "label_shopTotal_", "label_shopPreDeath_" }) do
          local lbl = fx.byName[prefix .. entry.gid]
          local estW = estimate_line_px(lbl.Text or "", lbl.FontSize or 0)
          assert.is_true(
            estW <= lbl.Size.x + 1.0,
            string.format("%s %s overflow: text=%q fs=%d est=%.1f boxW=%.1f", tag, prefix .. entry.key, lbl.Text, lbl.FontSize, estW, lbl.Size.x)
          )
          assert.is_true(lbl.FontSize <= lbl.Size.y + 0.5, tag .. " vertical clip " .. prefix .. entry.key)
        end
      end
    end

    ClientInit.Destroy()
  end)
end)
