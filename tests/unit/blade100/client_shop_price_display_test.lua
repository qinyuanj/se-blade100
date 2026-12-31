local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local UiStyle = require("client.ui_kit.api").UiStyle
local ClientInit = require("client.app.api").Bootstrap
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime
local RelayoutEnv = require("tests.support.relayout_test_env")

local compute_screen_rect = RelayoutEnv.compute_screen_rect
local overlap_area = RelayoutEnv.overlap_area
local assert_inside = RelayoutEnv.assert_inside

local GOODS_ID = Config.GOODS_ID
local CURRENCY_TYPE = RelayoutEnv.CURRENCY_TYPE
local ALL_PRICE_GOODS = {
  GOODS_ID.PERM_LV,
  GOODS_ID.PERM_CNT,
  GOODS_ID.PERM_SPD,
  GOODS_ID.PERM_LEN,
  GOODS_ID.PERM_MOVE,
  GOODS_ID.PERM_HP,
  GOODS_ID.RESPAWN_CHARM,
  GOODS_ID.COIN_RESPAWN,
  GOODS_ID.KEEP_RESPAWN,
}

local function make_shop_harness(opts)
  opts = opts or {}
  local host = FakeHost.new({
    start_time = opts.startTime or 100.0,
    seed = opts.seed or 24701,
    perm_storage = opts.perm_storage,
  })
  local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
  local prices = {}
  local paymentPrompts = {}
  local detailPanels = {}
  local purchasePanels = {}

  local commodityService = {
    GetGoodsInfo = function(_, goodsId)
      local price = prices[goodsId]
      if type(price) ~= "table" then
        return nil
      end
      return { Price = price }
    end,
    ShowGoodsDetailPanel = function(_, player, goodsId)
      detailPanels[#detailPanels + 1] = { goodsId = goodsId, userId = player and player.UserId }
      paymentPrompts[#paymentPrompts + 1] = goodsId
    end,
    ShowGoodsPurchasePanel = function(_, player, goodsId, showTime)
      purchasePanels[#purchasePanels + 1] = { goodsId = goodsId, userId = player and player.UserId, showTime = showTime }
      paymentPrompts[#paymentPrompts + 1] = goodsId
    end,
  }

  local fx = RelayoutEnv.make_relayout_env({
    sw = opts.sw or 1922,
    sh = opts.sh or 1080,
    localUserId = "hero",
    playerState = Config.PLAYER_STATE.DEAD,
    commodityService = commodityService,
  })

  local uiCursor = 0
  local fxCursor = 0
  local function sync_char_attrs()
    local snap = rt:get_player_snapshot("hero")
    local char = fx.env.game:GetService("Players").LocalPlayer.Character
    if snap and char and char.attrs then
      char.attrs[Config.ATTRS.STATE] = snap.state
      if Config.ATTRS.LIFE_ID then
        char.attrs[Config.ATTRS.LIFE_ID] = snap.lifeId
      end
    end
  end

  local function pump()
    local messages = host:get_ui_messages()
    for i = uiCursor + 1, #messages do
      local msg = messages[i]
      if msg.target == "hero" or msg.target == "all" then
        fx.set_time(host.ports.clock.now())
        sync_char_attrs()
        fx.stateSignal:Fire(msg.payload)
      end
    end
    uiCursor = #messages
    local fxBatches = host:get_fx_batches()
    for i = fxCursor + 1, #fxBatches do
      fx.fxSignal:Fire({ events = fxBatches[i] })
    end
    fxCursor = #fxBatches
  end

  rt:on_player_join("killer", "Killer")
  rt:on_player_join("hero", "Hero")
  ClientInit.Init({
    env = fx.env,
    sendIntent = function(payload)
      return rt:on_intent("hero", payload)
    end,
  })
  pump()

  local function advance(seconds)
    local stepDt = Config.FIXED_DT
    local steps = math.max(1, math.ceil(seconds / stepDt))
    host:tick_frames(rt, steps, stepDt)
    pump()
    fx.set_time(host.ports.clock.now())
    fx.frameSignal:Fire()
  end

  return {
    fx = fx,
    host = host,
    rt = rt,
    prices = prices,
    paymentPrompts = paymentPrompts,
    detailPanels = detailPanels,
    purchasePanels = purchasePanels,
    advance = advance,
    pump = pump,
    set_price = function(goodsId, currencyTypeKey, amount)
      if currencyTypeKey == nil then
        prices[goodsId] = nil
      else
        prices[goodsId] = { [currencyTypeKey] = amount }
      end
    end,
    kill_hero = function()
      CombatTestHelpers.gm_kill_self(rt, "hero")
      pump()
    end,
    push_refresh = function()
      local snap = rt:get_player_snapshot("hero")
      if snap then
        fx.set_time(host.ports.clock.now())
        sync_char_attrs()
        fx.stateSignal:Fire(Protocol.build_hud_payload(rt.players.hero, host.ports.clock.now()))
        fx.stateSignal:Fire(Protocol.build_respawn_payload(rt.players.hero, host.ports.clock.now()))
      end
    end,
  }
end

describe("blade100 商城统一报价（#247 Runtime+FakeHost→Protocol→Bootstrap→RelayoutEnv）", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("有效金豆报价下六项永久强化与减时卡显示官方金豆图标与独立金额数字", function()
    local h = make_shop_harness()
    local expected = {
      [GOODS_ID.PERM_LV] = 10,
      [GOODS_ID.PERM_CNT] = 20,
      [GOODS_ID.PERM_SPD] = 30,
      [GOODS_ID.PERM_LEN] = 40,
      [GOODS_ID.PERM_MOVE] = 50,
      [GOODS_ID.PERM_HP] = 60,
      [GOODS_ID.RESPAWN_CHARM] = 70,
    }
    for goodsId, amount in pairs(expected) do
      h.set_price(goodsId, CURRENCY_TYPE.GOLD, amount)
    end
    h.kill_hero()

    for goodsId, amount in pairs(expected) do
      local icon = h.fx.byName["img_priceIcon_" .. goodsId]
      local amountLabel = h.fx.byName["label_priceAmount_" .. goodsId]
      assert.is_not_nil(icon, "缺少价格图标 " .. tostring(goodsId))
      assert.is_not_nil(amountLabel, "缺少金额标签 " .. tostring(goodsId))
      assert.is_true(icon.Visible)
      assert.is_true(amountLabel.Visible)
      assert.are.equal(UiStyle.STYLE.ASSET_GOLD_BEAN, icon.Image)
      assert.are.equal(tostring(amount), amountLabel.Text)
      assert.is_true(amountLabel.FontSize > 0)
      assert.is_true(icon.Size.y >= amountLabel.FontSize)
      assert.is_true(icon.Size.y <= amountLabel.FontSize * 1.4)
    end
  end)

  it("商品卡切换金豆/乐园币/无报价无残留，无报价隐藏图标金额且标题居中仍可打开官方支付", function()
    local h = make_shop_harness()
    h.set_price(GOODS_ID.PERM_LV, CURRENCY_TYPE.GOLD, 120)
    h.set_price(GOODS_ID.PERM_CNT, CURRENCY_TYPE.GALLERY, 45)
    h.kill_hero()

    local function assert_card_price(goodsId, expectedIcon, expectedAmount)
      local fx = h.fx
      local icon = fx.byName["img_priceIcon_" .. goodsId]
      local amountLabel = fx.byName["label_priceAmount_" .. goodsId]
      local btn = fx.byName["btn_shop_" .. goodsId]
      local title = fx.byName["label_shopBtn_" .. goodsId]
      local btnRect = compute_screen_rect(btn, fx.rootNode)
      local titleRect = compute_screen_rect(title, fx.rootNode)
      assert.is_true(icon.Visible)
      assert.is_true(amountLabel.Visible)
      assert.are.equal(expectedIcon, icon.Image)
      assert.are.equal(expectedAmount, amountLabel.Text)
      assert.are.equal("购买", title.Text)
      assert_inside(compute_screen_rect(icon, fx.rootNode), btnRect, "price icon in button")
      assert_inside(compute_screen_rect(amountLabel, fx.rootNode), btnRect, "price amount in button")
      assert.are.equal(0, overlap_area(compute_screen_rect(icon, fx.rootNode), titleRect), "icon vs title")
      assert.are.equal(0, overlap_area(compute_screen_rect(icon, fx.rootNode), compute_screen_rect(amountLabel, fx.rootNode)), "icon vs amount")
      assert.is_near(icon.Size.y, icon.Size.x, 1e-2, "icon square")
    end

    local function assert_card_no_quote(goodsId)
      local fx = h.fx
      local icon = fx.byName["img_priceIcon_" .. goodsId]
      local amountLabel = fx.byName["label_priceAmount_" .. goodsId]
      local btn = fx.byName["btn_shop_" .. goodsId]
      local title = fx.byName["label_shopBtn_" .. goodsId]
      local btnRect = compute_screen_rect(btn, fx.rootNode)
      local titleRect = compute_screen_rect(title, fx.rootNode)
      assert.is_false(icon.Visible)
      assert.is_false(amountLabel.Visible)
      assert.are.equal("", amountLabel.Text)
      assert.are.equal("购买", title.Text)
      assert.is_near(btnRect.cx, titleRect.cx, 1e-2, "unquoted card title centered")
    end

    assert_card_price(GOODS_ID.PERM_LV, UiStyle.STYLE.ASSET_GOLD_BEAN, "120")
    assert_card_price(GOODS_ID.PERM_CNT, UiStyle.STYLE.ASSET_GALLERY_COIN, "45")

    h.set_price(GOODS_ID.PERM_LV, CURRENCY_TYPE.GALLERY, 99)
    h.set_price(GOODS_ID.PERM_CNT, CURRENCY_TYPE.GOLD, 66)
    h.push_refresh()
    assert_card_price(GOODS_ID.PERM_LV, UiStyle.STYLE.ASSET_GALLERY_COIN, "99")
    assert_card_price(GOODS_ID.PERM_CNT, UiStyle.STYLE.ASSET_GOLD_BEAN, "66")

    h.set_price(GOODS_ID.PERM_LV, nil)
    h.set_price(GOODS_ID.PERM_CNT, nil)
    h.push_refresh()
    assert_card_no_quote(GOODS_ID.PERM_LV)
    assert_card_no_quote(GOODS_ID.PERM_CNT)

    h.fx.byName["btn_shop_" .. GOODS_ID.PERM_LV].OnClicked:Fire()
    h.fx.byName.btn_shopDetailConfirm.OnClicked:Fire()
    assert.are.equal(1, #h.paymentPrompts)
    assert.are.equal(GOODS_ID.PERM_LV, h.paymentPrompts[1])

    h.advance(0.6)
    h.fx.byName["btn_shop_" .. GOODS_ID.PERM_CNT].OnClicked:Fire()
    h.fx.byName.btn_shopDetailConfirm.OnClicked:Fire()
    assert.are.equal(2, #h.paymentPrompts)
    assert.are.equal(GOODS_ID.PERM_CNT, h.paymentPrompts[2])
  end)

  it("立即复活与保级复活共用图标+金额报价组件，切换与重排后无残留且标题规则一致", function()
    local h = make_shop_harness()
    h.set_price(GOODS_ID.COIN_RESPAWN, CURRENCY_TYPE.GOLD, 20)
    h.set_price(GOODS_ID.KEEP_RESPAWN, CURRENCY_TYPE.GALLERY, 100)
    h.kill_hero()

    local function assert_cta(goodsId, baseTitle, expectedIcon, expectedAmount, subName)
      local fx = h.fx
      local btn = fx.byName["btn_shop_" .. goodsId]
      local title = fx.byName[baseTitle]
      local icon = fx.byName["img_priceIcon_" .. goodsId]
      local amountLabel = fx.byName["label_priceAmount_" .. goodsId]
      local sub = fx.byName[subName]
      local btnRect = compute_screen_rect(btn, fx.rootNode)
      assert.is_not_nil(icon)
      assert.is_not_nil(amountLabel)
      assert.are.equal(goodsId == GOODS_ID.COIN_RESPAWN and "立即复活" or "保级复活", title.Text)
      assert_inside(compute_screen_rect(title, fx.rootNode), btnRect, "cta title in button")
      assert_inside(compute_screen_rect(sub, fx.rootNode), btnRect, "cta sub in button")
      assert.are.equal(0, overlap_area(compute_screen_rect(title, fx.rootNode), compute_screen_rect(sub, fx.rootNode)), "title vs sub")
      if expectedIcon then
        assert.is_true(icon.Visible)
        assert.is_true(amountLabel.Visible)
        assert.are.equal(expectedIcon, icon.Image)
        assert.are.equal(expectedAmount, amountLabel.Text)
        assert.is_true(icon.Size.y >= amountLabel.FontSize)
        assert.is_true(icon.Size.y <= amountLabel.FontSize * 1.4)
        assert_inside(compute_screen_rect(icon, fx.rootNode), btnRect, "cta icon in button")
        assert_inside(compute_screen_rect(amountLabel, fx.rootNode), btnRect, "cta amount in button")
        assert.are.equal(0, overlap_area(compute_screen_rect(icon, fx.rootNode), compute_screen_rect(title, fx.rootNode)), "icon vs title")
        assert.are.equal(0, overlap_area(compute_screen_rect(icon, fx.rootNode), compute_screen_rect(amountLabel, fx.rootNode)), "icon vs amount")
        assert.are.equal(0, overlap_area(compute_screen_rect(amountLabel, fx.rootNode), compute_screen_rect(sub, fx.rootNode)), "amount vs sub")
      else
        assert.is_false(icon.Visible)
        assert.is_false(amountLabel.Visible)
        assert.are.equal("", amountLabel.Text)
        assert.is_near(btnRect.cx, compute_screen_rect(title, fx.rootNode).cx, 1e-2, "cta unquoted title centered")
      end
    end

    assert_cta(GOODS_ID.COIN_RESPAWN, "label_coinCardTitle", UiStyle.STYLE.ASSET_GOLD_BEAN, "20", "label_autoRespawnStatus")
    assert_cta(GOODS_ID.KEEP_RESPAWN, "label_keepCardTitle", UiStyle.STYLE.ASSET_GALLERY_COIN, "100", "label_keepCardDesc")

    h.set_price(GOODS_ID.COIN_RESPAWN, CURRENCY_TYPE.GALLERY, 8)
    h.set_price(GOODS_ID.KEEP_RESPAWN, nil)
    h.push_refresh()
    assert_cta(GOODS_ID.COIN_RESPAWN, "label_coinCardTitle", UiStyle.STYLE.ASSET_GALLERY_COIN, "8", "label_autoRespawnStatus")
    assert_cta(GOODS_ID.KEEP_RESPAWN, "label_keepCardTitle", nil, nil, "label_keepCardDesc")

    local fx = h.fx
    fx.reset_create_count()
    fx.reset_find_count()
    fx.set_device_resolution(1440, 1080)
    fx.set_time(h.host.ports.clock.now())
    fx.frameSignal:Fire()
    assert.are.equal(0, fx.get_create_count(), "relayout zero CreateUnit")
    assert.are.equal(0, fx.get_find_count(), "relayout zero FindFirstChild")
    assert_cta(GOODS_ID.COIN_RESPAWN, "label_coinCardTitle", UiStyle.STYLE.ASSET_GALLERY_COIN, "8", "label_autoRespawnStatus")
    assert_cta(GOODS_ID.KEEP_RESPAWN, "label_keepCardTitle", nil, nil, "label_keepCardDesc")

    fx.byName["btn_shop_" .. GOODS_ID.KEEP_RESPAWN].OnClicked:Fire()
    assert.are.equal(1, #h.paymentPrompts)
    assert.are.equal(GOODS_ID.KEEP_RESPAWN, h.paymentPrompts[1])
  end)

  it("六种画幅下全部报价图标略高于数字且与标题金额不重叠，原地重排保留报价状态与准确点击热区", function()
    local h = make_shop_harness()
    h.set_price(GOODS_ID.PERM_LV, CURRENCY_TYPE.GOLD, 1280)
    h.set_price(GOODS_ID.PERM_CNT, CURRENCY_TYPE.GALLERY, 7)
    h.set_price(GOODS_ID.PERM_SPD, CURRENCY_TYPE.GOLD, 66)
    h.set_price(GOODS_ID.PERM_LEN, CURRENCY_TYPE.GALLERY, 3456)
    h.set_price(GOODS_ID.PERM_MOVE, CURRENCY_TYPE.GOLD, 9)
    h.set_price(GOODS_ID.COIN_RESPAWN, CURRENCY_TYPE.GALLERY, 128)
    h.set_price(GOODS_ID.KEEP_RESPAWN, CURRENCY_TYPE.GOLD, 2560)
    h.kill_hero()

    local cases = {
      { 1920, 1440 },
      { 1920, 1200 },
      { 1920, 1080 },
      { 2280, 1080 },
      { 2400, 1080 },
      { 1024, 640 },
    }
    local panel = h.fx.byName.panel_respawnShop
    for idx, size in ipairs(cases) do
      local sw, sh = size[1], size[2]
      h.fx.reset_create_count()
      h.fx.reset_find_count()
      h.fx.set_device_resolution(sw, sh)
      h.fx.set_time(h.host.ports.clock.now() + idx * 0.05)
      h.fx.frameSignal:Fire()
      assert.are.equal(0, h.fx.get_create_count(), "relayout CreateUnit at " .. sw)
      assert.are.equal(0, h.fx.get_find_count(), "relayout FindFirstChild at " .. sw)

      local panelRect = compute_screen_rect(panel, h.fx.rootNode)
      for _, goodsId in ipairs(ALL_PRICE_GOODS) do
        local btn = h.fx.byName["btn_shop_" .. goodsId]
        local btnRect = compute_screen_rect(btn, h.fx.rootNode)
        assert_inside(btnRect, panelRect, "buy button inside panel at " .. sw)
        assert.is_true(btnRect.w > 20 and btnRect.h > 10, "buy hit area non-trivial at " .. sw)
        assert.is_true(btn.TouchEnabled ~= false, "buy button touch enabled")
      end

      local function check_row(goodsId, titleNode, iconExpected)
        local fx = h.fx
        local btn = fx.byName["btn_shop_" .. goodsId]
        local btnRect = compute_screen_rect(btn, fx.rootNode)
        local titleRect = compute_screen_rect(titleNode, fx.rootNode)
        local icon = fx.byName["img_priceIcon_" .. goodsId]
        local amountLabel = fx.byName["label_priceAmount_" .. goodsId]
        local iconRect = compute_screen_rect(icon, fx.rootNode)
        local amountRect = compute_screen_rect(amountLabel, fx.rootNode)
        assert_inside(titleRect, btnRect, "title in button " .. goodsId)
        if iconExpected then
          assert.is_true(icon.Visible, "icon visible " .. goodsId)
          assert.is_true(amountLabel.Visible, "amount visible " .. goodsId)
          assert.is_true(iconRect.h >= amountLabel.FontSize and iconRect.h <= amountLabel.FontSize * 1.4, "icon height ratio")
          assert_inside(iconRect, btnRect, "icon in button " .. goodsId)
          assert_inside(amountRect, btnRect, "amount in button " .. goodsId)
          assert.are.equal(0, overlap_area(iconRect, amountRect), "icon vs amount")
          assert.are.equal(0, overlap_area(iconRect, titleRect), "icon vs title")
          assert.are.equal(0, overlap_area(amountRect, titleRect), "amount vs title")
        else
          assert.is_false(icon.Visible, "icon hidden " .. goodsId)
          assert.is_false(amountLabel.Visible, "amount hidden " .. goodsId)
          assert.is_near(btnRect.cx, titleRect.cx, 1.0, "unquoted centered title")
        end
      end

      check_row(GOODS_ID.PERM_LV, h.fx.byName["label_shopBtn_" .. GOODS_ID.PERM_LV], true)
      check_row(GOODS_ID.PERM_CNT, h.fx.byName["label_shopBtn_" .. GOODS_ID.PERM_CNT], true)
      check_row(GOODS_ID.PERM_HP, h.fx.byName["label_shopBtn_" .. GOODS_ID.PERM_HP], false)
      check_row(GOODS_ID.COIN_RESPAWN, h.fx.byName.label_coinCardTitle, true)
      check_row(GOODS_ID.KEEP_RESPAWN, h.fx.byName.label_keepCardTitle, true)
    end

    h.fx.byName["btn_shop_" .. GOODS_ID.PERM_HP].OnClicked:Fire()
    h.fx.byName.btn_shopDetailConfirm.OnClicked:Fire()
    assert.are.equal(1, #h.paymentPrompts)
    assert.are.equal(GOODS_ID.PERM_HP, h.paymentPrompts[1])
  end)

  it("封顶商品隐藏价格图标金额并拦截购买，可购商品与复活按钮防重复点击且取消后交互恢复", function()
    local zeroCharm = Config.MAX_RESPAWN_CHARMS
    local h = make_shop_harness({
      perm_storage = {
        hero = {
          permStats = { lv = Config.MAX_PERM_STEPS, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
          permRespawnCharmCount = zeroCharm,
        },
      },
    })
    h.set_price(GOODS_ID.PERM_LV, CURRENCY_TYPE.GOLD, 99)
    h.set_price(GOODS_ID.RESPAWN_CHARM, CURRENCY_TYPE.GALLERY, 50)
    h.set_price(GOODS_ID.PERM_CNT, CURRENCY_TYPE.GOLD, 20)
    h.set_price(GOODS_ID.COIN_RESPAWN, CURRENCY_TYPE.GOLD, 10)
    h.set_price(GOODS_ID.KEEP_RESPAWN, CURRENCY_TYPE.GALLERY, 100)
    h.kill_hero()

    local fx = h.fx
    for _, cappedGoods in ipairs({ GOODS_ID.PERM_LV, GOODS_ID.RESPAWN_CHARM }) do
      local btn = fx.byName["btn_shop_" .. cappedGoods]
      assert.are.equal("MAX", fx.byName["label_shopBtn_" .. cappedGoods].Text)
      assert.is_false(fx.byName["img_priceIcon_" .. cappedGoods].Visible)
      assert.is_false(fx.byName["label_priceAmount_" .. cappedGoods].Visible)
      assert.is_near(compute_screen_rect(btn, fx.rootNode).cx, compute_screen_rect(fx.byName["label_shopBtn_" .. cappedGoods], fx.rootNode).cx, 1e-2)
      btn.OnClicked:Fire()
      btn.OnClicked:Fire()
    end
    assert.are.equal(0, #h.paymentPrompts, "封顶点击不得拉起官方支付")

    local cntBtn = fx.byName["btn_shop_" .. GOODS_ID.PERM_CNT]
    cntBtn.OnClicked:Fire()
    cntBtn.OnClicked:Fire()
    fx.byName.btn_shopDetailConfirm.OnClicked:Fire()
    fx.byName.btn_shopDetailConfirm.OnClicked:Fire()
    assert.are.equal(1, #h.paymentPrompts, "同一可购商品连点只拉起一次官方支付")
    assert.are.equal(GOODS_ID.PERM_CNT, h.paymentPrompts[1])

    h.advance(0.6)
    cntBtn.OnClicked:Fire()
    fx.byName.btn_shopDetailConfirm.OnClicked:Fire()
    assert.are.equal(2, #h.paymentPrompts, "间隔足够后允许再次发起同一商品")

    local keepBtn = fx.byName["btn_shop_" .. GOODS_ID.KEEP_RESPAWN]
    keepBtn.OnClicked:Fire()
    keepBtn.OnClicked:Fire()
    h.pump()
    assert.are.equal(3, #h.paymentPrompts, "保级复活连点只拉起一次支付")
    assert.are.equal(GOODS_ID.KEEP_RESPAWN, h.paymentPrompts[3])
    assert.is_true(h.rt:get_player_snapshot("hero").respawnPaused)
    assert.is_true(fx.byName.panel_pauseLockBanner.Visible)

    local remainBeforePause = h.rt:get_player_snapshot("hero").respawnRemain
    assert.is_true(remainBeforePause > 0.2)
    h.advance(0.2)
    assert.is_near(remainBeforePause, h.rt:get_player_snapshot("hero").respawnRemain, 1e-2, "支付暂停冻结倒计时")

    fx.byName.btn_cancelPause.OnClicked:Fire()
    h.pump()
    assert.is_false(h.rt:get_player_snapshot("hero").respawnPaused)
    assert.is_false(fx.byName.panel_pauseLockBanner.Visible)
    h.advance(0.2)
    assert.is_true(h.rt:get_player_snapshot("hero").respawnRemain < remainBeforePause - 0.1, "取消后恢复倒计时")

    local coinBtn = fx.byName["btn_shop_" .. GOODS_ID.COIN_RESPAWN]
    coinBtn.OnClicked:Fire()
    h.pump()
    assert.are.equal(4, #h.paymentPrompts)
    assert.are.equal(GOODS_ID.COIN_RESPAWN, h.paymentPrompts[4])
    assert.is_true(h.rt:get_player_snapshot("hero").respawnPaused)

    fx.byName.panel_respawnShop.OnTouchBegan:Fire()
    h.pump()
    assert.is_false(h.rt:get_player_snapshot("hero").respawnPaused, "官方弹窗关闭后触摸恢复交互")
    assert.is_false(fx.byName.panel_pauseLockBanner.Visible)

    coinBtn.OnClicked:Fire()
    h.pump()
    assert.are.equal(5, #h.paymentPrompts, "触摸取消后无需等待即可重新发起")
    assert.are.equal(GOODS_ID.COIN_RESPAWN, h.paymentPrompts[5])
  end)
end)
