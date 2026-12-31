local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local UiStyle = require("client.ui_kit.api").UiStyle
local UiLayout = require("client.ui_kit.api").UiLayout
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

local function make_shop_harness(opts)
  opts = opts or {}
  local host = FakeHost.new({
    start_time = opts.startTime or 100.0,
    seed = opts.seed or 25001,
    perm_storage = opts.perm_storage,
  })
  local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
  local prices = {}
  local paymentPrompts = {}
  local commodityService = {
    GetGoodsInfo = function(_, goodsId)
      local price = prices[goodsId]
      if type(price) ~= "table" then
        return nil
      end
      return { Price = price }
    end,
    ShowGoodsPurchasePanel = function(_, player, goodsId, showTime)
      paymentPrompts[#paymentPrompts + 1] = {
        goodsId = goodsId,
        userId = player and player.UserId,
        showTime = showTime,
      }
    end,
  }
  local fx = RelayoutEnv.make_relayout_env({
    sw = opts.sw or 1920,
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
  local client = ClientInit.Init({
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
    client = client,
    paymentPrompts = paymentPrompts,
    advance = advance,
    pump = pump,
    set_price = function(goodsId, currencyTypeKey, amount)
      if currencyTypeKey == nil then
        prices[goodsId] = nil
      else
        prices[goodsId] = { [currencyTypeKey] = amount }
      end
    end,
    push_refresh = function()
      fx.set_time(host.ports.clock.now())
      sync_char_attrs()
      fx.stateSignal:Fire(Protocol.build_hud_payload(rt.players.hero, host.ports.clock.now()))
      fx.stateSignal:Fire(Protocol.build_respawn_payload(rt.players.hero, host.ports.clock.now()))
    end,
    kill_hero = function()
      CombatTestHelpers.gm_kill_self(rt, "hero")
      pump()
    end,
  }
end

describe("issue-250 复活商城强化卡、减时卡与商品详情", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("右栏三列两行按序排六项强化并单列减时卡，展示短文案、购买前后收益、上限 MAX 与统一报价", function()
    local h = make_shop_harness({
      perm_storage = {
        hero = {
          permStats = { lv = 2, cnt = 3, len = 3, spd = 1, move = 1, hp = 1 },
          permRespawnCharmCount = 1,
        },
      },
    })
    h.set_price(GOODS_ID.PERM_LV, CURRENCY_TYPE.GOLD, 120)
    h.set_price(GOODS_ID.PERM_CNT, CURRENCY_TYPE.GALLERY, 45)
    h.set_price(GOODS_ID.RESPAWN_CHARM, CURRENCY_TYPE.GOLD, 10)
    h.kill_hero()
    local fx = h.fx

    local row0 = { GOODS_ID.PERM_LV, GOODS_ID.PERM_CNT, GOODS_ID.PERM_LEN }
    local row1 = { GOODS_ID.PERM_SPD, GOODS_ID.PERM_MOVE, GOODS_ID.PERM_HP }
    local rightRect = compute_screen_rect(fx.byName.panel_respawnRightSection, fx.rootNode)
    for r, row in ipairs({ row0, row1 }) do
      local prevRect = nil
      for c, gid in ipairs(row) do
        local rect = compute_screen_rect(fx.byName["panel_shopCardBorder_" .. gid], fx.rootNode)
        assert_inside(rect, rightRect, "perm card in right")
        if prevRect then
          assert.is_true(prevRect.x2 <= rect.x1 + 1e-2, "row column order")
          assert.is_near(prevRect.cy, rect.cy, 1e-2, "row aligned")
        end
        if r == 2 then
          local aboveGid = row0[c]
          local aboveRect = compute_screen_rect(fx.byName["panel_shopCardBorder_" .. aboveGid], fx.rootNode)
          assert.is_true(rect.y2 <= aboveRect.y1 + 1e-2, "row1 below row0")
        end
        prevRect = rect
      end
    end
    local charmRect = compute_screen_rect(fx.byName["panel_shopCardBorder_" .. GOODS_ID.RESPAWN_CHARM], fx.rootNode)
    local row1MaxBottom = compute_screen_rect(fx.byName["panel_shopCardBorder_" .. GOODS_ID.PERM_HP], fx.rootNode).y1
    assert.is_true(charmRect.y2 <= row1MaxBottom + 1e-2, "charm card below six perm cards")

    local expectedNames = {
      [GOODS_ID.PERM_LV] = "刀具等级",
      [GOODS_ID.PERM_CNT] = "刀数上限",
      [GOODS_ID.PERM_LEN] = "刀长",
      [GOODS_ID.PERM_SPD] = "转速",
      [GOODS_ID.PERM_MOVE] = "移速",
      [GOODS_ID.PERM_HP] = "生命上限",
      [GOODS_ID.RESPAWN_CHARM] = "减时卡",
    }
    local expectedChange = {
      [GOODS_ID.PERM_LV] = "Lv.2 → Lv.3",
      [GOODS_ID.PERM_CNT] = "5 → 6",
      [GOODS_ID.PERM_LEN] = "3.5m → 4.0m",
      [GOODS_ID.PERM_SPD] = "75 → 90°/s",
      [GOODS_ID.PERM_MOVE] = "110% → 120%",
      [GOODS_ID.PERM_HP] = "600 → 700",
      -- 当前剩余 3s，立即购买 1 张减时卡按服务端规则最多减 5s、最低保留 0.5s
      [GOODS_ID.RESPAWN_CHARM] = "3s → 0.5s",
    }
    local expectedTier = {
      [GOODS_ID.PERM_LV] = "刀攻永久+10",
      [GOODS_ID.PERM_CNT] = "刀数永久+1",
      [GOODS_ID.PERM_LEN] = "刀长永久+0.5m",
      [GOODS_ID.PERM_SPD] = "转速永久+15°/s",
      [GOODS_ID.PERM_MOVE] = "移速永久+10%",
      [GOODS_ID.PERM_HP] = "生命永久+100",
      [GOODS_ID.RESPAWN_CHARM] = "复活等待永久-5s",
    }
    for gid, name in pairs(expectedNames) do
      assert.are.equal(name, fx.byName["label_shopName_" .. gid].Text, "title " .. gid)
      assert.are.equal(expectedChange[gid], fx.byName["label_shopTotal_" .. gid].Text, "change " .. gid)
      assert.are.equal(expectedTier[gid], fx.byName["label_shopTier_" .. gid].Text, "short " .. gid)
    end

    assert.are.equal("已购 2/20", fx.byName["label_shopPreDeath_" .. GOODS_ID.PERM_LV].Text)
    assert.are.equal("已购 3/20", fx.byName["label_shopPreDeath_" .. GOODS_ID.PERM_CNT].Text)
    assert.are.equal("已购 3/20", fx.byName["label_shopPreDeath_" .. GOODS_ID.PERM_LEN].Text)
    assert.are.equal("已购 1/20", fx.byName["label_shopPreDeath_" .. GOODS_ID.PERM_SPD].Text)
    assert.are.equal("已购 1/20", fx.byName["label_shopPreDeath_" .. GOODS_ID.PERM_MOVE].Text)
    assert.are.equal("已购 1/20", fx.byName["label_shopPreDeath_" .. GOODS_ID.PERM_HP].Text)
    assert.are.equal("已购 1/12", fx.byName["label_shopPreDeath_" .. GOODS_ID.RESPAWN_CHARM].Text)

    assert.is_true(fx.byName["img_priceIcon_" .. GOODS_ID.PERM_LV].Visible)
    assert.are.equal(UiStyle.STYLE.ASSET_GOLD_BEAN, fx.byName["img_priceIcon_" .. GOODS_ID.PERM_LV].Image)
    assert.are.equal("120", fx.byName["label_priceAmount_" .. GOODS_ID.PERM_LV].Text)
    assert.is_true(fx.byName["img_priceIcon_" .. GOODS_ID.PERM_CNT].Visible)
    assert.are.equal(UiStyle.STYLE.ASSET_GALLERY_COIN, fx.byName["img_priceIcon_" .. GOODS_ID.PERM_CNT].Image)
    assert.are.equal("45", fx.byName["label_priceAmount_" .. GOODS_ID.PERM_CNT].Text)
    for _, gid in ipairs({ GOODS_ID.PERM_LEN, GOODS_ID.PERM_SPD, GOODS_ID.PERM_MOVE, GOODS_ID.PERM_HP }) do
      assert.are.equal("购买", fx.byName["label_shopBtn_" .. gid].Text)
      assert.is_false(fx.byName["img_priceIcon_" .. gid].Visible)
      assert.is_false(fx.byName["label_priceAmount_" .. gid].Visible)
      local btnRect = compute_screen_rect(fx.byName["btn_shop_" .. gid], fx.rootNode)
      local titleRect = compute_screen_rect(fx.byName["label_shopBtn_" .. gid], fx.rootNode)
      assert.is_near(btnRect.cx, titleRect.cx, 1.0, "unquoted title centered")
    end

    local leftRect = compute_screen_rect(fx.byName.panel_respawnLeftSection, fx.rootNode)
    local coinRect = compute_screen_rect(fx.byName["btn_shop_" .. GOODS_ID.COIN_RESPAWN], fx.rootNode)
    local keepRect = compute_screen_rect(fx.byName["btn_shop_" .. GOODS_ID.KEEP_RESPAWN], fx.rootNode)
    assert_inside(coinRect, leftRect, "coin respawn in left")
    assert_inside(keepRect, leftRect, "keep respawn in left")
    assert.are.equal(0, overlap_area(coinRect, keepRect), "coin vs keep no overlap")

    local layout = UiLayout.Compute(1920, 1080)
    assert.is_table(layout.respawn.rightGrid)
  end)

  it("卡片打开详情即暂停、切换不恢复不重置，关闭恢复且提供公开详情状态查询与回调 seam", function()
    local h = make_shop_harness()
    h.set_price(GOODS_ID.PERM_CNT, CURRENCY_TYPE.GOLD, 60)
    h.kill_hero()
    local fx = h.fx
    local respawnView = h.client.views.respawn

    local detailEvents = {}
    local originalDetailChanged = respawnView.ctx.onDetailGoodsChanged
    respawnView.ctx.onDetailGoodsChanged = function(goodsId)
      detailEvents[#detailEvents + 1] = goodsId or false
      if type(originalDetailChanged) == "function" then
        return originalDetailChanged(goodsId)
      end
    end

    h.advance(1.0)
    local remainBeforeOpen = h.rt:get_player_snapshot("hero").respawnRemain
    assert.is_false(fx.byName.panel_shopGoodsDetail.Visible)
    assert.is_false(fx.byName.panel_shopGoodsDetail.TouchEnabled)
    assert.is_nil(respawnView:GetDetailGoodsId())

    fx.byName["panel_shopCard_" .. GOODS_ID.PERM_CNT].OnClicked:Fire("hero")
    assert.is_true(fx.byName.panel_shopGoodsDetail.Visible, "click card opens detail")
    assert.is_true(fx.byName.panel_shopGoodsDetail.TouchEnabled, "open detail accepts touch")
    assert.are.equal(GOODS_ID.PERM_CNT, respawnView:GetDetailGoodsId())
    assert.are.equal(GOODS_ID.PERM_CNT, respawnView:GetDetailGoodsId())
    assert.are.equal(0, #h.paymentPrompts, "open detail must not prompt payment")
    local openedSnap = h.rt:get_player_snapshot("hero")
    assert.is_true(openedSnap.respawnPaused, "opening detail pauses countdown")
    local pauseEnd = openedSnap.respawnPauseEnd

    h.advance(1.0)
    local remainAfterBrowse = h.rt:get_player_snapshot("hero").respawnRemain
    assert.is_near(remainBeforeOpen, remainAfterBrowse, 1e-6, "countdown freezes while detail is open")
    assert.is_true(fx.byName.panel_shopGoodsDetail.Visible)
    assert.are.equal(GOODS_ID.PERM_CNT, respawnView:GetDetailGoodsId())

    fx.byName["btn_shop_" .. GOODS_ID.PERM_LEN].OnClicked:Fire("hero")
    assert.is_true(fx.byName.panel_shopGoodsDetail.Visible)
    assert.are.equal(GOODS_ID.PERM_LEN, respawnView:GetDetailGoodsId(), "switch detail to another card")
    assert.is_true(h.rt:get_player_snapshot("hero").respawnPaused, "switching detail keeps pause")
    assert.is_near(pauseEnd, h.rt:get_player_snapshot("hero").respawnPauseEnd, 1e-6, "switching detail keeps budget")

    local beforeSwitchCount = #detailEvents
    fx.byName.btn_shopDetailNext.OnClicked:Fire("hero")
    assert.are.equal(1, #detailEvents - beforeSwitchCount, "single callback per switch without nil gap")
    assert.is_string(detailEvents[#detailEvents])
    assert.is_true(h.rt:get_player_snapshot("hero").respawnPaused)
    assert.is_near(pauseEnd, h.rt:get_player_snapshot("hero").respawnPauseEnd, 1e-6)

    fx.byName.btn_shopDetailCancel.OnClicked:Fire("hero")
    assert.is_false(fx.byName.panel_shopGoodsDetail.Visible, "cancel closes detail")
    assert.is_false(fx.byName.panel_shopGoodsDetail.TouchEnabled)
    assert.is_nil(respawnView:GetDetailGoodsId())
    assert.is_nil(respawnView:GetDetailGoodsId())
    assert.is_false(detailEvents[#detailEvents], "close notifies nil to detail listener")
    assert.is_false(h.rt:get_player_snapshot("hero").respawnPaused, "cancel detail resumes countdown")
    local remainAfterCancel = h.rt:get_player_snapshot("hero").respawnRemain
    h.advance(0.5)
    assert.is_true(h.rt:get_player_snapshot("hero").respawnRemain < remainAfterCancel - 0.2)

    fx.byName["btn_shop_" .. GOODS_ID.PERM_HP].OnClicked:Fire("hero")
    assert.are.equal(GOODS_ID.PERM_HP, respawnView:GetDetailGoodsId())
    assert.is_true(fx.byName.panel_shopGoodsDetail.TouchEnabled)
    fx.byName.btn_shopDetailClose.OnClicked:Fire("hero")
    assert.is_false(fx.byName.panel_shopGoodsDetail.Visible, "close button closes detail")
    assert.is_false(fx.byName.panel_shopGoodsDetail.TouchEnabled)
    assert.is_nil(respawnView:GetDetailGoodsId())
    assert.is_false(h.rt:get_player_snapshot("hero").respawnPaused)

    local remainBeforeResume = h.rt:get_player_snapshot("hero").respawnRemain
    h.advance(0.5)
    assert.is_true(h.rt:get_player_snapshot("hero").respawnRemain < remainBeforeResume - 0.2, "countdown continues after close")
  end)

  it("详情展示图标/前后变化/上限/报价，主动确认复用商城购买且防重，无报价仍可打开官方支付", function()
    local h = make_shop_harness()
    h.set_price(GOODS_ID.PERM_HP, CURRENCY_TYPE.GALLERY, 88)
    h.set_price(GOODS_ID.PERM_LEN, nil)
    h.kill_hero()
    local fx = h.fx
    local view = h.client.views.respawn

    fx.byName["btn_shop_" .. GOODS_ID.PERM_HP].OnClicked:Fire("hero")
    assert.is_true(fx.byName.panel_shopGoodsDetail.Visible)
    assert.are.equal(UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_HP], fx.byName.img_shopDetailIcon.Image)
    assert.are.equal("生命上限", fx.byName.label_shopDetailName.Text)
    assert.are.equal("已购 0/20", fx.byName.label_shopDetailCap.Text)
    assert.are.equal("购买前 生命上限 500", fx.byName.label_shopDetailBefore.Text)
    assert.are.equal("购买后 生命上限 600", fx.byName.label_shopDetailAfter.Text)
    assert.is_true(fx.byName.img_shopDetailPriceIcon.Visible)
    assert.are.equal(UiStyle.STYLE.ASSET_GALLERY_COIN, fx.byName.img_shopDetailPriceIcon.Image)
    assert.are.equal("88", fx.byName.label_shopDetailPriceAmount.Text)

    fx.byName.btn_shopDetailConfirm.OnClicked:Fire("hero")
    fx.byName.btn_shopDetailConfirm.OnClicked:Fire("hero")
    assert.are.equal(1, #h.paymentPrompts, "rapid double confirm debounced")
    assert.are.equal(GOODS_ID.PERM_HP, h.paymentPrompts[1].goodsId, "correct goods purchased")

    local res = h.rt:on_purchase_completed("hero", GOODS_ID.PERM_HP, 1, "tx-250-hp-1")
    assert.is_true(res.ok)
    h.pump()
    assert.are.equal("600 → 700", fx.byName["label_shopTotal_" .. GOODS_ID.PERM_HP].Text)
    assert.are.equal("已购 1/20", fx.byName["label_shopPreDeath_" .. GOODS_ID.PERM_HP].Text)
    assert.is_false(fx.byName.panel_shopGoodsDetail.Visible, "普通购买成功同步关闭详情")
    view:OpenDetail(GOODS_ID.PERM_HP)
    assert.is_true(fx.byName.panel_shopGoodsDetail.Visible)
    assert.are.equal("已购 1/20", fx.byName.label_shopDetailCap.Text)
    assert.are.equal("购买前 生命上限 600", fx.byName.label_shopDetailBefore.Text)
    assert.are.equal("购买后 生命上限 700", fx.byName.label_shopDetailAfter.Text)

    view:OpenDetail(GOODS_ID.PERM_LEN)
    assert.are.equal(GOODS_ID.PERM_LEN, view:GetDetailGoodsId())
    assert.are.equal("购买前 刀长 2.0m", fx.byName.label_shopDetailBefore.Text)
    assert.are.equal("购买后 刀长 2.5m", fx.byName.label_shopDetailAfter.Text)
    assert.is_false(fx.byName.img_shopDetailPriceIcon.Visible)
    assert.is_false(fx.byName.label_shopDetailPriceAmount.Visible)
    local confirmRect = compute_screen_rect(fx.byName.btn_shopDetailConfirm, fx.rootNode)
    local confirmLabelRect = compute_screen_rect(fx.byName.label_shopDetailConfirm, fx.rootNode)
    assert.is_near(confirmRect.cx, confirmLabelRect.cx, 1.0, "unquoted detail confirm title centered")

    fx.byName.btn_shopDetailConfirm.OnClicked:Fire("hero")
    assert.are.equal(2, #h.paymentPrompts, "unquoted goods still opens official payment")
    assert.are.equal(GOODS_ID.PERM_LEN, h.paymentPrompts[2].goodsId)
  end)

  it("购买至封顶后卡片与详情进入 MAX 且确认不再发起购买，减时卡详情按实际减时效果展示", function()
    local h = make_shop_harness({
      perm_storage = {
        hero = {
          permStats = { lv = Config.MAX_PERM_STEPS - 1, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
          permRespawnCharmCount = 0,
        },
      },
    })
    h.set_price(GOODS_ID.PERM_LV, CURRENCY_TYPE.GOLD, 99)
    h.kill_hero()
    local fx = h.fx

    fx.byName["panel_shopCard_" .. GOODS_ID.PERM_LV].OnClicked:Fire("hero")
    assert.is_true(fx.byName.panel_shopGoodsDetail.Visible)
    assert.are.equal("已购 19/20", fx.byName.label_shopDetailCap.Text)
    assert.are.equal("购买前 Lv.19（刀攻 200）", fx.byName.label_shopDetailBefore.Text)
    assert.are.equal("购买后 Lv.20（刀攻 210）", fx.byName.label_shopDetailAfter.Text)

    fx.byName.btn_shopDetailConfirm.OnClicked:Fire("hero")
    assert.are.equal(1, #h.paymentPrompts)
    assert.is_true(h.rt:on_purchase_completed("hero", GOODS_ID.PERM_LV, 1, "tx-250-lv-cap").ok)
    h.pump()

    assert.are.equal("MAX", fx.byName["label_shopBtn_" .. GOODS_ID.PERM_LV].Text)
    assert.are.equal("MAX", fx.byName["label_shopPreDeath_" .. GOODS_ID.PERM_LV].Text)
    assert.is_false(fx.byName["img_priceIcon_" .. GOODS_ID.PERM_LV].Visible)
    assert.is_false(fx.byName["label_priceAmount_" .. GOODS_ID.PERM_LV].Visible)

    assert.is_false(fx.byName.panel_shopGoodsDetail.Visible, "购买至封顶同步关闭详情")
    h.client.views.respawn:OpenDetail(GOODS_ID.PERM_LV)
    assert.is_true(fx.byName.panel_shopGoodsDetail.Visible)
    assert.matches("MAX", fx.byName.label_shopDetailCap.Text)
    assert.are.equal("MAX", fx.byName.label_shopDetailConfirm.Text)
    assert.is_false(fx.byName.img_shopDetailPriceIcon.Visible)
    fx.byName.btn_shopDetailConfirm.OnClicked:Fire("hero")
    fx.byName.btn_shopDetailConfirm.OnClicked:Fire("hero")
    assert.are.equal(1, #h.paymentPrompts, "capped confirm must not prompt again")

    fx.byName["panel_shopCard_" .. GOODS_ID.RESPAWN_CHARM].OnClicked:Fire("hero")
    assert.are.equal(GOODS_ID.RESPAWN_CHARM, h.client.views.respawn:GetDetailGoodsId())
    assert.are.equal("购买前 复活等待 8s", fx.byName.label_shopDetailBefore.Text)
    assert.are.equal("购买后 复活等待 3s", fx.byName.label_shopDetailAfter.Text)
  end)

  it("六种画幅下卡片、详情和控件热区避让原生栏且互不重叠，原地重排零新建零查找并保留详情与倒计时状态", function()
    local h = make_shop_harness()
    h.set_price(GOODS_ID.KEEP_RESPAWN, CURRENCY_TYPE.GALLERY, 100)
    for _, gid in ipairs({
      GOODS_ID.PERM_LV, GOODS_ID.PERM_CNT, GOODS_ID.PERM_LEN,
      GOODS_ID.PERM_SPD, GOODS_ID.PERM_MOVE, GOODS_ID.PERM_HP,
      GOODS_ID.RESPAWN_CHARM,
    }) do
      h.set_price(gid, CURRENCY_TYPE.GOLD, 1280)
    end
    h.kill_hero()
    local fx = h.fx
    local view = h.client.views.respawn

    local cases = {
      { 1920, 1440, "4:3" },
      { 1920, 1200, "16:10" },
      { 1920, 1080, "16:9" },
      { 2280, 1080, "19:9" },
      { 2400, 1080, "20:9" },
      { 1024, 640, "自由比例" },
    }
    local detailGids = {
      GOODS_ID.PERM_LV, GOODS_ID.PERM_CNT, GOODS_ID.PERM_LEN,
      GOODS_ID.PERM_SPD, GOODS_ID.PERM_MOVE, GOODS_ID.PERM_HP,
      GOODS_ID.RESPAWN_CHARM,
    }
    local gridOrder = {
      GOODS_ID.PERM_LV, GOODS_ID.PERM_CNT, GOODS_ID.PERM_LEN,
      GOODS_ID.PERM_SPD, GOODS_ID.PERM_MOVE, GOODS_ID.PERM_HP,
      GOODS_ID.RESPAWN_CHARM,
    }

    view:OpenDetail(GOODS_ID.PERM_LEN)
    assert.is_true(fx.byName.panel_shopGoodsDetail.Visible)
    local initialCountdown = fx.byName.label_respawnCountdown.Text
    assert.are.equal("8s", initialCountdown)

    for idx, item in ipairs(cases) do
      local sw, sh, tag = item[1], item[2], item[3]
      view:OpenDetail(detailGids[idx])
      fx.reset_create_count()
      fx.reset_find_count()
      fx.set_device_resolution(sw, sh)
      fx.set_time(h.host.ports.clock.now() + idx * 0.02)
      fx.frameSignal:Fire()

      assert.are.equal(0, fx.get_create_count(), tag .. " zero CreateUnit")
      assert.are.equal(0, fx.get_find_count(), tag .. " zero FindFirstChild")
      assert.is_true(fx.byName.panel_shopGoodsDetail.Visible, tag .. " detail visible")
      assert.is_true(fx.byName.panel_shopGoodsDetail.TouchEnabled, tag .. " detail touch enabled")
      assert.are.equal(detailGids[idx], view:GetDetailGoodsId(), tag .. " detail goods kept")
      assert.are.equal(initialCountdown, fx.byName.label_respawnCountdown.Text, tag .. " countdown state kept")

      local layout = UiLayout.Compute(sw, sh)
      local modalRect = compute_screen_rect(fx.byName.panel_respawnShop, fx.rootNode)
      local leftRect = compute_screen_rect(fx.byName.panel_respawnLeftSection, fx.rootNode)
      local rightRect = compute_screen_rect(fx.byName.panel_respawnRightSection, fx.rootNode)
      local detailRect = compute_screen_rect(fx.byName.panel_shopGoodsDetail, fx.rootNode)
      assert_inside(modalRect, { x1 = layout.leftSysRailX, y1 = layout.safeBottom, x2 = layout.rightSysRailX, y2 = layout.topSafeY }, tag .. " modal safe")
      assert_inside(detailRect, modalRect, tag .. " detail in modal")
      assert_inside(detailRect, rightRect, tag .. " detail in right panel")
      assert.are.equal(0, overlap_area(detailRect, leftRect), tag .. " detail does not cover left revive column")
      assert.are.equal(0, overlap_area(detailRect, layout.zones.leftSysRail), tag .. " detail avoids left rail")
      assert.are.equal(0, overlap_area(detailRect, layout.zones.rightSysRail), tag .. " detail avoids right rail")

      local detailControls = {
        { fx.byName.img_shopDetailIcon, "icon" },
        { fx.byName.label_shopDetailName, "name" },
        { fx.byName.btn_shopDetailClose, "close" },
        { fx.byName.btn_shopDetailPrev, "prev" },
        { fx.byName.label_shopDetailCap, "cap" },
        { fx.byName.btn_shopDetailNext, "next" },
        { fx.byName.label_shopDetailBefore, "before" },
        { fx.byName.label_shopDetailAfter, "after" },
        { fx.byName.btn_shopDetailConfirm, "confirm" },
        { fx.byName.btn_shopDetailCancel, "cancel" },
      }
      for i = 1, #detailControls do
        local r = compute_screen_rect(detailControls[i][1], fx.rootNode)
        assert_inside(r, detailRect, tag .. " " .. detailControls[i][2] .. " in detail")
        assert.is_true(r.w >= 12 and r.h >= 10, tag .. " " .. detailControls[i][2] .. " hotspot size")
        for j = i + 1, #detailControls do
          local other = compute_screen_rect(detailControls[j][1], fx.rootNode)
          assert.are.equal(0, overlap_area(r, other), tag .. " " .. detailControls[i][2] .. " vs " .. detailControls[j][2])
        end
      end

      local confirmRect = compute_screen_rect(fx.byName.btn_shopDetailConfirm, fx.rootNode)
      local confirmLabelRect = compute_screen_rect(fx.byName.label_shopDetailConfirm, fx.rootNode)
      assert_inside(confirmLabelRect, confirmRect, tag .. " confirm label inside")
      assert.is_true(fx.byName.img_shopDetailPriceIcon.Visible, tag .. " 有报价商品详情价格图标应可见")
      if fx.byName.img_shopDetailPriceIcon.Visible then
        local pIconRect = compute_screen_rect(fx.byName.img_shopDetailPriceIcon, fx.rootNode)
        local pAmtRect = compute_screen_rect(fx.byName.label_shopDetailPriceAmount, fx.rootNode)
        assert_inside(pIconRect, confirmRect, tag .. " detail price icon in confirm")
        assert_inside(pAmtRect, confirmRect, tag .. " detail price amount in confirm")
        assert.are.equal(0, overlap_area(pIconRect, confirmLabelRect), tag .. " detail icon vs label")
        assert.are.equal(0, overlap_area(pAmtRect, confirmLabelRect), tag .. " detail amount vs label")
      end

      local cardRects = {}
      for _, gid in ipairs(gridOrder) do
        local cr = compute_screen_rect(fx.byName["panel_shopCardBorder_" .. gid], fx.rootNode)
        assert_inside(cr, rightRect, tag .. " card in right " .. gid)
        cardRects[#cardRects + 1] = cr
        for _, prefix in ipairs({ "label_shopName_", "label_shopTier_", "label_shopTotal_", "label_shopPreDeath_" }) do
          local lbl = fx.byName[prefix .. gid]
          assert.is_true(
            RelayoutEnv.estimate_line_px(lbl.Text or "", lbl.FontSize or 0) <= lbl.Size.x + 1,
            tag .. " card text fits " .. prefix .. gid .. " text=" .. tostring(lbl.Text)
          )
        end
      end
      for i = 1, #cardRects do
        for j = i + 1, #cardRects do
          assert.are.equal(0, overlap_area(cardRects[i], cardRects[j]), tag .. " cards pairwise disjoint")
        end
      end
      assert.is_true(fx.byName["img_priceIcon_" .. GOODS_ID.KEEP_RESPAWN].Visible, tag .. " left keep quote visible")
      assert.are.equal("100", fx.byName["label_priceAmount_" .. GOODS_ID.KEEP_RESPAWN].Text)
    end

    -- 支付暂停横幅与商品详情并存时，切画幅仍保留暂停和冻结倒计时
    fx.byName["btn_shop_" .. GOODS_ID.KEEP_RESPAWN].OnClicked:Fire("hero")
    h.advance(0.05)
    view:OpenDetail(GOODS_ID.PERM_CNT)
    fx.set_device_resolution(1920, 1200)
    fx.set_time(h.host.ports.clock.now() + 0.02)
    fx.frameSignal:Fire()
    assert.is_true(fx.byName.panel_pauseLockBanner.Visible)
    assert.is_true(fx.byName.panel_shopGoodsDetail.Visible)
    assert.is_true(fx.byName.panel_shopGoodsDetail.TouchEnabled)
    assert.are.equal(GOODS_ID.PERM_CNT, view:GetDetailGoodsId())

    view:CloseDetail()
    assert.is_false(fx.byName.panel_shopGoodsDetail.Visible)
    assert.is_false(fx.byName.panel_shopGoodsDetail.TouchEnabled)
    fx.byName["panel_shopCard_" .. GOODS_ID.PERM_SPD].OnClicked:Fire("hero")
    assert.is_true(fx.byName.panel_shopGoodsDetail.Visible, "detail close after relayout does not block touch")
    assert.is_true(fx.byName.panel_shopGoodsDetail.TouchEnabled)
    assert.are.equal(GOODS_ID.PERM_SPD, view:GetDetailGoodsId())
  end)
end)
