local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local UiStyle = require("client.ui_kit.api").UiStyle
local UiLayout = require("client.ui_kit.api").UiLayout
local ClientInit = require("client.app.api").Bootstrap
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime
local RelayoutEnv = require("tests.support.relayout_test_env")
local CombatTestHelpers = require("tests.support.combat_test_helpers")

local compute_screen_rect = RelayoutEnv.compute_screen_rect
local overlap_area = RelayoutEnv.overlap_area
local assert_inside = RelayoutEnv.assert_inside

local GOODS_ID = Config.GOODS_ID
local CURRENCY_TYPE = RelayoutEnv.CURRENCY_TYPE

local function make_hud_harness(opts)
  opts = opts or {}
  local host = FakeHost.new({
    start_time = opts.startTime or 100.0,
    seed = opts.seed or 24901,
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
    playerState = Config.PLAYER_STATE.ALIVE,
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

  rt:on_player_join("hero", "Hero")
  CombatTestHelpers.skip_tutorial(rt, "hero")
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

  local function push_refresh()
    local snap = rt:get_player_snapshot("hero")
    if snap then
      fx.set_time(host.ports.clock.now())
      sync_char_attrs()
      fx.stateSignal:Fire(Protocol.build_hud_payload(rt.players.hero, host.ports.clock.now()))
      fx.stateSignal:Fire(Protocol.build_respawn_payload(rt.players.hero, host.ports.clock.now()))
    end
  end

  return {
    fx = fx,
    host = host,
    rt = rt,
    client = client,
    prices = prices,
    paymentPrompts = paymentPrompts,
    detailPanels = detailPanels,
    purchasePanels = purchasePanels,
    advance = advance,
    pump = pump,
    push_refresh = push_refresh,
    set_price = function(goodsId, currencyTypeKey, amount)
      if currencyTypeKey == nil then
        prices[goodsId] = nil
      else
        prices[goodsId] = { [currencyTypeKey] = amount }
      end
    end,
    expand_stats = function()
      if not client.views.hud:IsStatsExpanded() then
        fx.byName.btn_statsToggle.OnClicked:Fire("hero")
      end
    end,
  }
end

describe("issue-249 战斗属性行查看与独立加号购买", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("属性行与加号热区完全分离，点行/折叠展开不拉起支付，确认后才购买对应商品", function()
    local h = make_hud_harness()
    for idx, meta in ipairs(UiStyle.STAT_META) do
      h.set_price(meta.goodsId, CURRENCY_TYPE.GOLD, idx * 10)
    end
    h.expand_stats()

    local fx = h.fx
    for _, meta in ipairs(UiStyle.STAT_META) do
      local row = fx.byName["btn_statRow_" .. meta.key]
      local plus = fx.byName["btn_statPlus_" .. meta.key]
      assert.is_not_nil(row, "缺少属性查看行热区 " .. meta.key)
      assert.is_not_nil(plus, "缺少独立加号热区 " .. meta.key)
      assert.is_true(row.TouchEnabled, "属性行须可触摸 " .. meta.key)
      assert.is_true(plus.TouchEnabled, "加号须可触摸 " .. meta.key)
      local rowRect = compute_screen_rect(row, fx.rootNode)
      local plusRect = compute_screen_rect(plus, fx.rootNode)
      assert.are.equal(0, overlap_area(rowRect, plusRect), "属性行与加号热区必须完全分离 " .. meta.key)
      assert.is_true(rowRect.w > 10 and rowRect.h > 10, "属性行热区过小 " .. meta.key)
      assert.is_true(plusRect.w >= 16 and plusRect.h >= 16, "加号热区过小 " .. meta.key)

      row.OnClicked:Fire("hero")
      assert.are.equal(0, #h.paymentPrompts, "点属性行不得拉起支付 " .. meta.key)
      assert.is_false(fx.byName.panel_statDetail.Visible, "点属性行不得打开购买详情 " .. meta.key)
    end

    fx.byName.btn_statsToggle.OnClicked:Fire("hero")
    assert.are.equal(0, #h.paymentPrompts, "折叠面板不得拉起支付")
    assert.is_false(fx.byName.panel_statDetail.Visible)
    fx.byName.btn_statsToggle.OnClicked:Fire("hero")
    assert.are.equal(0, #h.paymentPrompts, "展开面板不得拉起支付")
    assert.is_true(fx.byName.panel_statsGrid.Visible)

    local lvMeta = UiStyle.STAT_META[1]
    fx.byName.btn_statPlus_lv.OnClicked:Fire("hero")
    assert.are.equal(0, #h.paymentPrompts, "点加号只预览不得直接购买")
    assert.is_true(fx.byName.panel_statDetail.Visible, "点加号须打开购买详情")
    assert.are.equal(lvMeta.icon, fx.byName.img_statDetailIcon.Image)
    assert.are.equal(lvMeta.label, fx.byName.label_statDetailName.Text)
    assert.are.equal("已购 0/20", fx.byName.label_statDetailCap.Text)
    assert.are.equal("当前 Lv.0 10/210", fx.byName.label_statDetailBefore.Text)
    assert.are.equal("购买后 Lv.1 20/210", fx.byName.label_statDetailAfter.Text)
    assert.are.equal("购买", fx.byName.label_statDetailConfirm.Text)
    assert.is_true(fx.byName.img_statDetailPriceIcon.Visible)
    assert.are.equal(UiStyle.STYLE.ASSET_GOLD_BEAN, fx.byName.img_statDetailPriceIcon.Image)
    assert.are.equal("10", fx.byName.label_statDetailPriceAmount.Text)

    fx.byName.btn_statDetailConfirm.OnClicked:Fire("hero")
    fx.byName.btn_statDetailConfirm.OnClicked:Fire("hero")
    assert.are.equal(1, #h.paymentPrompts, "主动确认只发起一次对应商品购买")
    assert.are.equal(lvMeta.goodsId, h.paymentPrompts[1])

    fx.byName.btn_statDetailCancel.OnClicked:Fire("hero")
    assert.is_false(fx.byName.panel_statDetail.Visible, "取消后关闭详情")
    assert.is_true(fx.byName.panel_statsGrid.Visible, "取消后返回属性面板")
    assert.is_true(h.client.views.hud:IsStatsExpanded(), "取消后保留面板展开态")

    local cntMeta = UiStyle.STAT_META[2]
    fx.byName.btn_statPlus_cnt.OnClicked:Fire("hero")
    assert.is_true(fx.byName.panel_statDetail.Visible)
    assert.are.equal(cntMeta.icon, fx.byName.img_statDetailIcon.Image)
    fx.byName.btn_statDetailConfirm.OnClicked:Fire("hero")
    assert.are.equal(2, #h.paymentPrompts, "取消后可继续操作其他属性")
    assert.are.equal(cntMeta.goodsId, h.paymentPrompts[2])
    fx.byName.btn_statDetailCancel.OnClicked:Fire("hero")

    h.advance(0.6)
    h.push_refresh()
    fx.byName.btn_statPlus_lv.OnClicked:Fire("hero")
    fx.byName.btn_statDetailConfirm.OnClicked:Fire("hero")
    assert.are.equal(3, #h.paymentPrompts, "防抖窗口后可再次发起同一商品")
    assert.are.equal(lvMeta.goodsId, h.paymentPrompts[3])
  end)

  it("六项属性点加号展示图标/前后变化/上限/报价，覆盖金豆、乐园币与无报价官方支付", function()
    local h = make_hud_harness()
    h.set_price(GOODS_ID.PERM_LV, CURRENCY_TYPE.GOLD, 120)
    h.set_price(GOODS_ID.PERM_CNT, CURRENCY_TYPE.GALLERY, 45)
    h.set_price(GOODS_ID.PERM_LEN, CURRENCY_TYPE.GALLERY, 9)
    h.set_price(GOODS_ID.PERM_MOVE, CURRENCY_TYPE.GOLD, 66)
    h.expand_stats()
    local fx = h.fx

    local expected = {
      lv   = { before = "当前 Lv.0 10/210", after = "购买后 Lv.1 20/210" },
      cnt  = { before = "当前 2/22", after = "购买后 3/22" },
      spd  = { before = "当前 60°/s", after = "购买后 75°/s" },
      len  = { before = "当前 2.0m", after = "购买后 2.5m" },
      move = { before = "当前 100%", after = "购买后 110%" },
      hp   = { before = "当前 500", after = "购买后 600" },
    }
    local quoteByKey = {
      lv   = { icon = UiStyle.STYLE.ASSET_GOLD_BEAN, amount = "120" },
      cnt  = { icon = UiStyle.STYLE.ASSET_GALLERY_COIN, amount = "45" },
      spd  = nil,
      len  = { icon = UiStyle.STYLE.ASSET_GALLERY_COIN, amount = "9" },
      move = { icon = UiStyle.STYLE.ASSET_GOLD_BEAN, amount = "66" },
      hp   = nil,
    }

    for idx, meta in ipairs(UiStyle.STAT_META) do
      local key = meta.key
      local exp = expected[key]
      local quote = quoteByKey[key]
      fx.byName["btn_statPlus_" .. key].OnClicked:Fire("hero")
      assert.is_true(fx.byName.panel_statDetail.Visible, "点加号打开详情 " .. key)
      assert.are.equal(meta.icon, fx.byName.img_statDetailIcon.Image, "永久强化图标 " .. key)
      assert.are.equal(meta.label, fx.byName.label_statDetailName.Text, "强化名称 " .. key)
      assert.are.equal(exp.before, fx.byName.label_statDetailBefore.Text, "购买前 " .. key)
      assert.are.equal(exp.after, fx.byName.label_statDetailAfter.Text, "购买后 " .. key)
      assert.are.equal("已购 0/20", fx.byName.label_statDetailCap.Text, "购买上限 " .. key)
      assert.are.equal("购买", fx.byName.label_statDetailConfirm.Text, "确认按钮 " .. key)
      local confirmBtn = fx.byName.btn_statDetailConfirm
      local confirmRect = compute_screen_rect(confirmBtn, fx.rootNode)
      local titleRect = compute_screen_rect(fx.byName.label_statDetailConfirm, fx.rootNode)
      local priceIcon = fx.byName.img_statDetailPriceIcon
      local priceAmount = fx.byName.label_statDetailPriceAmount
      if quote then
        assert.is_true(priceIcon.Visible, "报价图标可见 " .. key)
        assert.is_true(priceAmount.Visible, "报价金额可见 " .. key)
        assert.are.equal(quote.icon, priceIcon.Image, "报价币种 " .. key)
        assert.are.equal(quote.amount, priceAmount.Text, "报价金额 " .. key)
        assert_inside(compute_screen_rect(priceIcon, fx.rootNode), confirmRect, "报价图标在确认按钮内 " .. key)
        assert_inside(compute_screen_rect(priceAmount, fx.rootNode), confirmRect, "报价金额在确认按钮内 " .. key)
        assert.are.equal(0, overlap_area(compute_screen_rect(priceIcon, fx.rootNode), titleRect), "报价图标不压标题 " .. key)
      else
        assert.is_false(priceIcon.Visible, "无报价隐藏图标 " .. key)
        assert.is_false(priceAmount.Visible, "无报价隐藏金额 " .. key)
        assert.are.equal("", priceAmount.Text, "无报价金额为空 " .. key)
        assert.is_near(confirmRect.cx, titleRect.cx, 1.0, "无报价标题居中 " .. key)
      end
      fx.byName.btn_statDetailConfirm.OnClicked:Fire("hero")
      assert.are.equal(idx, #h.paymentPrompts, "主动确认发起一次对应商品购买 " .. key)
      assert.are.equal(meta.goodsId, h.paymentPrompts[idx], "购买商品匹配 " .. key)
      fx.byName.btn_statDetailCancel.OnClicked:Fire("hero")
      assert.is_false(fx.byName.panel_statDetail.Visible, "取消关闭详情 " .. key)
      h.advance(0.6)
    end
    assert.is_false(h.rt:get_player_snapshot("hero").respawnPaused, "战斗属性购买不得触发复活暂停")
  end)

  it("封顶显示 MAX 且不可购买，交易成功后按服务端 HUD 结果更新数值与封顶状态", function()
    local h = make_hud_harness({
      perm_storage = {
        hero = {
          permStats = {
            lv = Config.MAX_PERM_STEPS,
            cnt = 0,
            spd = 0,
            len = 0,
            move = 0,
            hp = Config.MAX_PERM_STEPS - 1,
          },
          permRespawnCharmCount = 0,
        },
      },
    })
    h.set_price(GOODS_ID.PERM_LV, CURRENCY_TYPE.GOLD, 99)
    h.set_price(GOODS_ID.PERM_HP, CURRENCY_TYPE.GALLERY, 88)
    h.expand_stats()
    local fx = h.fx

    assert.are.equal("210/210", fx.byName.label_stat_lv.Text)
    assert.are.equal("MAX", fx.byName.label_statPlus_lv.Text)
    assert.is_true(fx.byName.badge_statCap_lv.Visible)
    fx.byName.btn_statPlus_lv.OnClicked:Fire("hero")
    assert.is_false(fx.byName.panel_statDetail.Visible, "封顶加号不得打开购买详情")
    assert.are.equal(0, #h.paymentPrompts, "封顶加号不得拉起支付")

    assert.are.equal("2400", fx.byName.label_stat_hp.Text)
    assert.are.equal("+", fx.byName.label_statPlus_hp.Text)
    fx.byName.btn_statPlus_hp.OnClicked:Fire("hero")
    assert.is_true(fx.byName.panel_statDetail.Visible)
    assert.are.equal("当前 2400", fx.byName.label_statDetailBefore.Text)
    assert.are.equal("购买后 2500", fx.byName.label_statDetailAfter.Text)
    assert.are.equal("已购 19/20", fx.byName.label_statDetailCap.Text)
    assert.are.equal(UiStyle.STYLE.ASSET_GALLERY_COIN, fx.byName.img_statDetailPriceIcon.Image)
    assert.are.equal("88", fx.byName.label_statDetailPriceAmount.Text)

    fx.byName.btn_statDetailConfirm.OnClicked:Fire("hero")
    assert.are.equal(1, #h.paymentPrompts)
    assert.are.equal(GOODS_ID.PERM_HP, h.paymentPrompts[1])

    local res = h.rt:on_purchase_completed("hero", GOODS_ID.PERM_HP, 1, "tx-249-hp-1")
    assert.is_true(res.ok, "服务端购买成功")
    h.pump()
    assert.are.equal(Config.MAX_PERM_STEPS, h.rt:get_player_snapshot("hero").permStats.hp)
    assert.are.equal("2500", fx.byName.label_stat_hp.Text, "HUD 数值以服务端结果更新")
    assert.are.equal("MAX", fx.byName.label_statPlus_hp.Text, "封顶后加号替换为 MAX")
    assert.is_true(fx.byName.badge_statCap_hp.Visible)
    assert.is_true(fx.byName.panel_statDetail.Visible, "交易成功后详情保持打开并刷新")
    assert.are.equal("当前 2500", fx.byName.label_statDetailBefore.Text)
    assert.are.equal("购买后 已达上限", fx.byName.label_statDetailAfter.Text)
    assert.are.equal("已达上限 20/20", fx.byName.label_statDetailCap.Text)
    assert.are.equal("已达上限", fx.byName.label_statDetailConfirm.Text)
    assert.is_false(fx.byName.img_statDetailPriceIcon.Visible)
    fx.byName.btn_statDetailConfirm.OnClicked:Fire("hero")
    assert.are.equal(1, #h.paymentPrompts, "封顶后确认不得再次发起购买")
    fx.byName.btn_statDetailCancel.OnClicked:Fire("hero")

    local h2 = make_hud_harness()
    h2.set_price(GOODS_ID.PERM_LV, CURRENCY_TYPE.GOLD, 10)
    h2.expand_stats()
    local fx2 = h2.fx
    assert.are.equal("10/210", fx2.byName.label_stat_lv.Text)
    fx2.byName.btn_statPlus_lv.OnClicked:Fire("hero")
    assert.are.equal("已购 0/20", fx2.byName.label_statDetailCap.Text)
    fx2.byName.btn_statDetailConfirm.OnClicked:Fire("hero")
    assert.are.equal(1, #h2.paymentPrompts)
    local res2 = h2.rt:on_purchase_completed("hero", GOODS_ID.PERM_LV, 1, "tx-249-lv-1")
    assert.is_true(res2.ok)
    h2.pump()
    assert.are.equal("20/210", fx2.byName.label_stat_lv.Text)
    assert.are.equal("当前 Lv.1 20/210", fx2.byName.label_statDetailBefore.Text)
    assert.are.equal("购买后 Lv.2 30/210", fx2.byName.label_statDetailAfter.Text)
    assert.are.equal("已购 1/20", fx2.byName.label_statDetailCap.Text)
  end)

  it("六种画幅下属性详情与热区避让原生栏，展开状态保留且原地重排零新建零查找", function()
    local h = make_hud_harness()
    h.set_price(GOODS_ID.PERM_LV, CURRENCY_TYPE.GOLD, 1280)
    h.expand_stats()
    local fx = h.fx
    fx.byName.btn_statPlus_lv.OnClicked:Fire("hero")
    assert.is_true(fx.byName.panel_statDetail.Visible)

    local cases = {
      { 1920, 1441 },
      { 1920, 1199 },
      { 1922, 1080 },
      { 2280, 1080 },
      { 2402, 1080 },
      { 2134, 960 },
      { 1024, 768 },
    }
    local function rect_disjoint_native(rect, zones, tag)
      assert.are.equal(0, overlap_area(rect, zones.topLeftSys), tag .. " 避让左上原生区")
      assert.are.equal(0, overlap_area(rect, zones.topRightSys), tag .. " 避让右上原生区")
      assert.are.equal(0, overlap_area(rect, zones.centerClear), tag .. " 避让中央净空")
    end

    for idx, dim in ipairs(cases) do
      local sw, sh = dim[1], dim[2]
      fx.reset_create_count()
      fx.reset_find_count()
      fx.set_device_resolution(sw, sh)
      fx.set_time(h.host.ports.clock.now() + idx * 0.05)
      fx.frameSignal:Fire()
      local tag = string.format("%dx%d", sw, sh)
      assert.are.equal(0, fx.get_create_count(), tag .. " 重排零 CreateUnit")
      assert.are.equal(0, fx.get_find_count(), tag .. " 重排零 FindFirstChild")
      assert.is_true(h.client.views.hud:IsStatsExpanded(), tag .. " 保留展开态")
      assert.is_true(fx.byName.panel_statsGrid.Visible, tag .. " 属性面板可见")
      assert.are.equal("属性面板 ▲", fx.byName.btn_statsToggle_label.Text, tag .. " 展开文案")
      assert.is_true(fx.byName.panel_statDetail.Visible, tag .. " 详情保留")

      local layout = UiLayout.Compute(sw, sh)
      local z = layout.zones
      local screen = { x1 = 0, y1 = 0, x2 = sw, y2 = sh }
      local detailRect = compute_screen_rect(fx.byName.panel_statDetail, fx.rootNode)
      local gridRect = compute_screen_rect(fx.byName.panel_statsGrid, fx.rootNode)
      assert_inside(detailRect, screen, tag .. " 详情在屏内")
      assert_inside(gridRect, screen, tag .. " 属性面板在屏内")
      assert.is_true(overlap_area(detailRect, gridRect) > 0, tag .. " 详情覆盖属性面板区域")
      assert.are.equal(0, overlap_area(detailRect, z.topLeftSys), tag .. " 详情避让左上原生区")
      assert.are.equal(0, overlap_area(detailRect, z.topRightSys), tag .. " 详情避让右上原生区")
      assert.are.equal(0, overlap_area(detailRect, z.centerClear), tag .. " 详情避让中央净空")

      local confirmRect = compute_screen_rect(fx.byName.btn_statDetailConfirm, fx.rootNode)
      local cancelRect = compute_screen_rect(fx.byName.btn_statDetailCancel, fx.rootNode)
      assert_inside(confirmRect, detailRect, tag .. " 确认按钮在详情内")
      assert_inside(cancelRect, detailRect, tag .. " 取消按钮在详情内")
      assert.are.equal(0, overlap_area(confirmRect, cancelRect), tag .. " 确认取消不重叠")
      assert.is_true(confirmRect.w > 20 and confirmRect.h > 12, tag .. " 确认热区可用")
      assert.is_true(cancelRect.w > 16 and cancelRect.h > 12, tag .. " 取消热区可用")
      assert.is_true(fx.byName.btn_statDetailConfirm.TouchEnabled)
      assert.is_true(fx.byName.btn_statDetailCancel.TouchEnabled)

      local titleRect = compute_screen_rect(fx.byName.label_statDetailConfirm, fx.rootNode)
      local priceIconRect = compute_screen_rect(fx.byName.img_statDetailPriceIcon, fx.rootNode)
      local priceAmountRect = compute_screen_rect(fx.byName.label_statDetailPriceAmount, fx.rootNode)
      assert_inside(titleRect, confirmRect, tag .. " 确认标题在按钮内")
      assert_inside(priceIconRect, confirmRect, tag .. " 报价图标在按钮内")
      assert_inside(priceAmountRect, confirmRect, tag .. " 报价金额在按钮内")
      assert.are.equal(0, overlap_area(priceIconRect, titleRect), tag .. " 报价图标不压标题")
      assert.are.equal(0, overlap_area(priceAmountRect, titleRect), tag .. " 报价金额不压标题")
      assert.are.equal(0, overlap_area(priceIconRect, priceAmountRect), tag .. " 报价图标不压金额")

      for _, meta in ipairs(UiStyle.STAT_META) do
        local k = meta.key
        local innerRect = compute_screen_rect(fx.byName["panel_stat_" .. k .. "_inner"], fx.rootNode)
        local rowRect = compute_screen_rect(fx.byName["btn_statRow_" .. k], fx.rootNode)
        local plusRect = compute_screen_rect(fx.byName["btn_statPlus_" .. k], fx.rootNode)
        local nameRect = compute_screen_rect(fx.byName["label_statName_" .. k], fx.rootNode)
        local valRect = compute_screen_rect(fx.byName["label_stat_" .. k], fx.rootNode)
        local cellTag = tag .. " " .. k
        assert_inside(rowRect, innerRect, cellTag .. " 行热区在内")
        assert_inside(plusRect, innerRect, cellTag .. " 加号在内")
        assert.are.equal(0, overlap_area(rowRect, plusRect), cellTag .. " 行与加号热区完全分离")
        assert.are.equal(0, overlap_area(nameRect, plusRect), cellTag .. " 名称不压加号")
        assert.are.equal(0, overlap_area(valRect, plusRect), cellTag .. " 数值不压加号")
        assert_inside(nameRect, innerRect, cellTag .. " 名称在内")
        assert_inside(valRect, innerRect, cellTag .. " 数值在内")
        assert.is_true(plusRect.w >= 16 and plusRect.h >= 16, cellTag .. " 加号热区可用")
        assert.is_true(fx.byName["btn_statPlus_" .. k].TouchEnabled)
        rect_disjoint_native(compute_screen_rect(fx.byName["panel_stat_" .. k], fx.rootNode), z, cellTag .. " 属性格")
      end
    end
  end)
end)
