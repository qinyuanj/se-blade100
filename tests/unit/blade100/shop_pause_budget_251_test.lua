local Config = require("common.kernel.api").Config
local ClientInit = require("client.app.api").Bootstrap
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime
local RelayoutEnv = require("tests.support.relayout_test_env")

local GOODS_ID = Config.GOODS_ID
local INTENT_KIND = Config.INTENT_KIND

local function make_shop_harness(opts)
  opts = opts or {}
  local host = FakeHost.new({
    start_time = opts.startTime or 100.0,
    seed = opts.seed or 25101,
    perm_storage = opts.perm_storage,
  })
  local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
  local paymentPrompts = {}
  local commodityService = {
    GetGoodsInfo = function()
      return nil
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
    sw = opts.sw or 1922,
    sh = opts.sh or 1080,
    localUserId = "hero",
    playerState = Config.PLAYER_STATE.ALIVE,
    commodityService = commodityService,
  })
  local sentIntents = {}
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
  local client = ClientInit.Init({
    env = fx.env,
    sendIntent = function(payload)
      sentIntents[#sentIntents + 1] = payload
      return rt:on_intent("hero", payload)
    end,
  })
  pump()
  local function advance(seconds)
    local stepDt = Config.FIXED_DT
    local steps = math.max(1, math.floor(seconds / stepDt + 1e-6))
    host:tick_frames(rt, steps, stepDt)
    pump()
    fx.set_time(host.ports.clock.now())
    fx.frameSignal:Fire()
  end
  local h = {
    fx = fx,
    host = host,
    rt = rt,
    client = client,
    paymentPrompts = paymentPrompts,
    sentIntents = sentIntents,
    advance = advance,
    pump = pump,
    snapshot = function()
      return rt:get_player_snapshot("hero")
    end,
    count_intents = function(kind)
      local count = 0
      for i = 1, #sentIntents do
        if sentIntents[i].kind == kind then
          count = count + 1
        end
      end
      return count
    end,
    kill_hero = function()
      CombatTestHelpers.gm_kill_self(rt, "hero")
      pump()
    end,
    click_card = function(goodsId)
      fx.byName["panel_shopCard_" .. goodsId].OnClicked:Fire("hero")
      pump()
    end,
    click_confirm = function()
      fx.byName.btn_shopDetailConfirm.OnClicked:Fire("hero")
      pump()
    end,
    close_detail = function()
      fx.byName.btn_shopDetailCancel.OnClicked:Fire("hero")
      pump()
    end,
    click_keep = function()
      fx.byName["btn_shop_" .. GOODS_ID.KEEP_RESPAWN].OnClicked:Fire("hero")
      pump()
    end,
    click_coin = function()
      fx.byName["btn_shop_" .. GOODS_ID.COIN_RESPAWN].OnClicked:Fire("hero")
      pump()
    end,
    touch_panel = function()
      fx.byName.panel_respawnShop.OnTouchBegan:Fire("hero")
      pump()
    end,
  }
  return h
end

describe("issue-251 商品详情与复活支付共享暂停额度", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("进入详情即暂停，切换商品不恢复不重置，额度耗尽后倒计时继续直至免费复活", function()
    local h = make_shop_harness()
    h.kill_hero()
    local fx = h.fx
    local view = h.client.views.respawn
    local initial = h.snapshot()
    assert.are.equal(Config.PLAYER_STATE.DEAD, initial.state)
    assert.is_false(initial.respawnPaused)
    assert.is_near(Config.RESPAWN_PAUSE_MAX_SECONDS, initial.respawnPauseBudget, 1e-6)
    assert.is_near(8.0, initial.respawnRemain, 1e-6)

    h.advance(1.0)
    local browsing = h.snapshot()
    assert.is_false(browsing.respawnPaused)
    assert.is_near(7.0, browsing.respawnRemain, 1e-5)
    assert.is_false(fx.byName.panel_pauseLockBanner.Visible)
    assert.are.equal(0, h.count_intents(INTENT_KIND.PAUSE_RESPAWN_TIMER))

    h.click_card(GOODS_ID.PERM_CNT)
    local openedAt = h.host.ports.clock.now()
    local paused = h.snapshot()
    assert.is_true(paused.respawnPaused, "进入具体商品详情须暂停复活倒计时")
    assert.is_near(openedAt + 15.0, paused.respawnPauseEnd, 1e-6)
    assert.is_true(view:IsDetailOpen())
    assert.are.equal(GOODS_ID.PERM_CNT, view:GetDetailGoodsId())
    assert.is_true(fx.byName.panel_pauseLockBanner.Visible)
    assert.are.equal(1, h.count_intents(INTENT_KIND.PAUSE_RESPAWN_TIMER))
    local pauseEnd = paused.respawnPauseEnd
    local remainAtPause = paused.respawnRemain

    h.click_card(GOODS_ID.PERM_CNT)
    assert.is_near(pauseEnd, h.snapshot().respawnPauseEnd, 1e-6, "重复点击同一详情不重置预算")
    assert.are.equal(1, h.count_intents(INTENT_KIND.PAUSE_RESPAWN_TIMER), "重复点击同一详情不叠加暂停")

    h.advance(6.0)
    local afterSix = h.snapshot()
    assert.is_true(afterSix.respawnPaused)
    assert.is_near(remainAtPause, afterSix.respawnRemain, 1e-6)
    assert.is_near(pauseEnd, afterSix.respawnPauseEnd, 1e-6)
    assert.are.equal(1, h.count_intents(INTENT_KIND.PAUSE_RESPAWN_TIMER))

    fx.byName.btn_shopDetailNext.OnClicked:Fire("hero")
    h.pump()
    assert.are.equal(GOODS_ID.PERM_LEN, view:GetDetailGoodsId(), "切换商品直接给新 goodsId")
    local switched = h.snapshot()
    assert.is_true(switched.respawnPaused, "切换商品不得恢复倒计时")
    assert.is_near(pauseEnd, switched.respawnPauseEnd, 1e-6, "切换商品不得重置预算")
    assert.are.equal(1, h.count_intents(INTENT_KIND.PAUSE_RESPAWN_TIMER), "切换商品不得叠加暂停句柄")
    assert.are.equal(0, h.count_intents(INTENT_KIND.CANCEL_RESPAWN_PAUSE))

    h.advance(5.0)
    local afterEleven = h.snapshot()
    assert.is_true(afterEleven.respawnPaused)
    assert.is_near(remainAtPause, afterEleven.respawnRemain, 1e-6)
    assert.are.equal(1, h.count_intents(INTENT_KIND.PAUSE_RESPAWN_TIMER))

    h.click_keep()
    local paying = h.snapshot()
    assert.is_true(paying.respawnPaused, "从详情进入支付保持暂停")
    assert.is_near(pauseEnd, paying.respawnPauseEnd, 1e-6, "从详情进入支付不得重置已消耗预算")
    assert.are.equal(1, h.count_intents(INTENT_KIND.PAUSE_RESPAWN_TIMER))
    assert.are.equal(GOODS_ID.KEEP_RESPAWN, h.paymentPrompts[1].goodsId)

    h.advance(4.0)
    local expired = h.snapshot()
    assert.is_false(expired.respawnPaused, "累计 15 秒后恢复倒计时")
    assert.is_true(expired.respawnPauseExhausted)
    assert.is_near(0.0, expired.respawnPauseBudget, 1e-6)
    assert.is_true(expired.respawnRemain < remainAtPause - 0.01)
    assert.is_false(fx.byName.panel_pauseLockBanner.Visible)
    assert.is_true(view:IsDetailOpen(), "额度耗尽后详情仍可保持打开")
    local remainAfterExpire = expired.respawnRemain

    fx.byName.btn_shopDetailNext.OnClicked:Fire("hero")
    h.pump()
    assert.are.equal(GOODS_ID.PERM_SPD, view:GetDetailGoodsId())
    assert.are.equal(1, h.count_intents(INTENT_KIND.PAUSE_RESPAWN_TIMER), "额度耗尽后切换商品不得重新暂停")
    h.advance(0.5)
    local stillCounting = h.snapshot()
    assert.is_false(stillCounting.respawnPaused)
    assert.is_true(stillCounting.respawnRemain < remainAfterExpire - 0.4, "额度耗尽后免费复活倒计时继续走")

    h.touch_panel()
    h.click_coin()
    local coinPrompted = h.snapshot()
    assert.is_false(coinPrompted.respawnPaused, "额度耗尽后发起付费复活也不得重新暂停")
    assert.are.equal(1, h.count_intents(INTENT_KIND.PAUSE_RESPAWN_TIMER))

    local beforeAuto = h.snapshot().respawnRemain
    h.advance(beforeAuto + 0.5)
    local alive = h.snapshot()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, alive.state, "倒计时走完免费复活")
    assert.is_false(fx.byName.mask_respawn.Visible, "免费复活后关闭商城遮罩")
    assert.is_false(fx.byName.panel_shopGoodsDetail.Visible)
    assert.is_false(fx.byName.panel_pauseLockBanner.Visible)
    assert.is_false(fx.byName.panel_shopGoodsDetail.TouchEnabled, "关闭详情后不残留触摸拦截")
    assert.is_false(view:IsDetailOpen())
  end)

  it("关闭详情、详情内取消、官方弹窗关闭后触摸恢复按阵亡状态恢复并累计扣预算", function()
    local h = make_shop_harness()
    h.kill_hero()
    local fx = h.fx
    local view = h.client.views.respawn

    h.click_card(GOODS_ID.PERM_CNT)
    h.advance(2.0)
    assert.is_true(h.snapshot().respawnPaused)
    fx.byName.btn_shopDetailClose.OnClicked:Fire("hero")
    h.pump()
    local afterClose = h.snapshot()
    assert.is_false(afterClose.respawnPaused, "关闭详情恢复倒计时")
    assert.is_near(13.0, afterClose.respawnPauseBudget, 0.08)
    assert.is_false(fx.byName.panel_shopGoodsDetail.Visible)
    assert.is_false(fx.byName.panel_shopGoodsDetail.TouchEnabled)
    local remain1 = afterClose.respawnRemain
    h.advance(0.5)
    assert.is_true(h.snapshot().respawnRemain < remain1 - 0.4)

    h.click_card(GOODS_ID.PERM_CNT)
    h.advance(3.0)
    local cancelsBefore = h.count_intents(INTENT_KIND.CANCEL_RESPAWN_PAUSE)
    fx.byName.btn_shopDetailCancel.OnClicked:Fire("hero")
    h.pump()
    local afterCancel = h.snapshot()
    assert.is_false(afterCancel.respawnPaused, "详情内主动取消恢复倒计时")
    assert.is_near(10.0, afterCancel.respawnPauseBudget, 0.1)
    assert.are.equal(cancelsBefore + 1, h.count_intents(INTENT_KIND.CANCEL_RESPAWN_PAUSE))
    view:CloseDetail()
    h.pump()
    assert.are.equal(cancelsBefore + 1, h.count_intents(INTENT_KIND.CANCEL_RESPAWN_PAUSE), "重复关闭不得重复发取消")

    h.click_keep()
    assert.are.equal(GOODS_ID.KEEP_RESPAWN, h.paymentPrompts[#h.paymentPrompts].goodsId)
    assert.is_true(h.snapshot().respawnPaused)
    h.advance(1.0)
    local remainBeforeTouch = h.snapshot().respawnRemain
    h.touch_panel()
    local afterTouch = h.snapshot()
    assert.is_false(afterTouch.respawnPaused, "官方弹窗关闭后触摸恢复倒计时")
    assert.is_near(9.0, afterTouch.respawnPauseBudget, 0.12)
    assert.are.equal(Config.PLAYER_STATE.DEAD, afterTouch.state, "触摸恢复不得直接发放复活权益")
    h.advance(0.5)
    assert.is_true(h.snapshot().respawnRemain < remainBeforeTouch - 0.4)

    local pausesBeforeDetailPay = h.count_intents(INTENT_KIND.PAUSE_RESPAWN_TIMER)
    h.click_card(GOODS_ID.PERM_CNT)
    assert.are.equal(pausesBeforeDetailPay + 1, h.count_intents(INTENT_KIND.PAUSE_RESPAWN_TIMER))
    h.click_keep()
    assert.are.equal(pausesBeforeDetailPay + 1, h.count_intents(INTENT_KIND.PAUSE_RESPAWN_TIMER), "从详情进入支付不叠加暂停")
    assert.are.equal(GOODS_ID.KEEP_RESPAWN, h.paymentPrompts[#h.paymentPrompts].goodsId)
    h.advance(1.0)
    local remainBeforeDetailTouch = h.snapshot().respawnRemain
    h.touch_panel()
    local afterDetailTouch = h.snapshot()
    assert.is_false(afterDetailTouch.respawnPaused, "详情内发起支付后关闭官方弹窗触摸也恢复")
    assert.is_near(8.0, afterDetailTouch.respawnPauseBudget, 0.15)
    assert.is_false(view:IsDetailOpen(), "官方弹窗取消触摸同步关闭详情")
    h.advance(0.5)
    assert.is_true(h.snapshot().respawnRemain < remainBeforeDetailTouch - 0.4)

    view:CloseDetail()
    h.pump()
    h.click_card(GOODS_ID.PERM_HP)
    h.touch_panel()
    assert.is_false(h.snapshot().respawnPaused, "纯详情下点面板空白与恢复按钮一致清除全部持有并恢复倒计时")
    assert.is_false(view:IsDetailOpen())
    h.click_card(GOODS_ID.PERM_CNT)
    assert.is_true(h.snapshot().respawnPaused, "重新打开详情正常恢复详情暂停")
    local cancelBeforeBanner = h.count_intents(INTENT_KIND.CANCEL_RESPAWN_PAUSE)
    fx.byName.panel_pauseLockBanner.OnClicked:Fire("hero")
    h.pump()
    local afterBanner = h.snapshot()
    assert.is_false(afterBanner.respawnPaused, "暂停横幅显式取消恢复倒计时")
    assert.are.equal(cancelBeforeBanner + 1, h.count_intents(INTENT_KIND.CANCEL_RESPAWN_PAUSE))
    assert.is_false(view:IsDetailOpen())
    assert.is_false(fx.byName.panel_shopGoodsDetail.Visible)
    assert.is_false(fx.byName.panel_shopGoodsDetail.TouchEnabled)
    assert.is_false(fx.byName.panel_pauseLockBanner.Visible)
    assert.are.equal(Config.PLAYER_STATE.DEAD, afterBanner.state)
  end)

  it("服务端确认购买成功后恢复续行，强化减时卡与立即保级复活共享同一阵亡预算且下次阵亡重置", function()
    local h = make_shop_harness()
    h.kill_hero()
    local fx = h.fx
    local view = h.client.views.respawn
    local function complete(goodsId, txId)
      local res = h.rt:on_purchase_completed("hero", goodsId, 1, txId)
      h.pump()
      return res
    end

    h.click_card(GOODS_ID.PERM_CNT)
    h.advance(2.0)
    local pausesBeforeConfirm = h.count_intents(INTENT_KIND.PAUSE_RESPAWN_TIMER)
    local cancelsBeforeConfirm = h.count_intents(INTENT_KIND.CANCEL_RESPAWN_PAUSE)
    local pauseEndBeforeConfirm = h.snapshot().respawnPauseEnd
    h.click_confirm()
    assert.are.equal(GOODS_ID.PERM_CNT, h.paymentPrompts[#h.paymentPrompts].goodsId)
    assert.are.equal(pausesBeforeConfirm, h.count_intents(INTENT_KIND.PAUSE_RESPAWN_TIMER), "普通商品确认不叠加暂停")
    assert.are.equal(cancelsBeforeConfirm, h.count_intents(INTENT_KIND.CANCEL_RESPAWN_PAUSE), "普通商品购买流程不提前取消暂停")
    assert.is_true(h.snapshot().respawnPaused)
    assert.is_near(pauseEndBeforeConfirm, h.snapshot().respawnPauseEnd, 1e-6)
    local resPerm = complete(GOODS_ID.PERM_CNT, "tx251-perm-1")
    assert.is_true(resPerm.ok)
    local afterPerm = h.snapshot()
    assert.are.equal(1, afterPerm.permStats.cnt)
    assert.is_false(afterPerm.respawnPaused, "服务端确认购买成功后恢复倒计时")
    assert.is_near(13.0, afterPerm.respawnPauseBudget, 0.1)
    assert.is_near(8.0, afterPerm.respawnRemain, 0.05)
    assert.is_false(view:IsDetailOpen(), "普通商品购买成功同步关闭详情")
    local dupPerm = complete(GOODS_ID.PERM_CNT, "tx251-perm-1")
    assert.is_false(dupPerm.ok)
    assert.is_true(dupPerm.duplicate)
    assert.are.equal(1, h.snapshot().permStats.cnt)
    assert.is_near(13.0, h.snapshot().respawnPauseBudget, 0.1, "重复交易不重复扣预算")
    h.advance(1.0)
    local afterBrowse = h.snapshot()
    assert.is_true(afterBrowse.respawnRemain < 7.3, "购买成功后倒计时继续")
    assert.is_near(13.0, afterBrowse.respawnPauseBudget, 0.1)

    view:CloseDetail()
    h.pump()
    h.click_card(GOODS_ID.RESPAWN_CHARM)
    h.click_confirm()
    h.advance(3.0)
    local resCharm = complete(GOODS_ID.RESPAWN_CHARM, "tx251-charm-1")
    assert.is_true(resCharm.ok)
    local afterCharm = h.snapshot()
    assert.are.equal(1, afterCharm.permRespawnCharmCount)
    assert.is_false(afterCharm.respawnPaused)
    assert.is_near(10.0, afterCharm.respawnPauseBudget, 0.15)
    assert.is_near(afterBrowse.respawnRemain - 5.0, afterCharm.respawnRemain, 0.2, "减时卡按服务端规则缩短剩余等待")
    assert.is_true(afterCharm.respawnRemain >= 0.5 - 1e-6)
    h.advance(0.2)
    assert.is_true(h.snapshot().respawnRemain < afterCharm.respawnRemain - 0.1)

    local beforeKeep = h.snapshot()
    h.click_keep()
    assert.are.equal(GOODS_ID.KEEP_RESPAWN, h.paymentPrompts[#h.paymentPrompts].goodsId)
    local keepPaused = h.snapshot()
    assert.is_true(keepPaused.respawnPaused, "购买强化后再次发起付费复活仍可用剩余预算暂停")
    assert.is_near(keepPaused.respawnPauseStart + beforeKeep.respawnPauseBudget, keepPaused.respawnPauseEnd, 0.15)
    h.advance(4.0)
    assert.is_true(h.snapshot().respawnPaused)
    local resKeep = complete(GOODS_ID.KEEP_RESPAWN, "tx251-keep-1")
    assert.is_true(resKeep.ok, tostring(resKeep.reason))
    assert.are.equal(Config.RESPAWN_MODE.KEEP, resKeep.mode)
    local afterKeep = h.snapshot()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, afterKeep.state)
    assert.is_false(afterKeep.respawnPaused)
    assert.is_false(fx.byName.mask_respawn.Visible)
    assert.is_false(fx.byName.panel_shopGoodsDetail.Visible)
    assert.is_false(fx.byName.panel_shopGoodsDetail.TouchEnabled)
    assert.is_false(fx.byName.panel_pauseLockBanner.Visible)

    h.kill_hero()
    local dead2 = h.snapshot()
    assert.are.equal(Config.PLAYER_STATE.DEAD, dead2.state)
    assert.is_false(dead2.respawnPaused)
    assert.is_near(15.0, dead2.respawnPauseBudget, 1e-6, "下一次阵亡恢复满预算")
    assert.is_false(dead2.respawnPauseExhausted)

    h.click_card(GOODS_ID.PERM_HP)
    h.click_confirm()
    h.advance(1.0)
    assert.is_true(complete(GOODS_ID.PERM_HP, "tx251-hp-2").ok)
    local afterHp = h.snapshot()
    assert.are.equal(1, afterHp.permStats.hp)
    assert.is_false(afterHp.respawnPaused)
    assert.is_near(14.0, afterHp.respawnPauseBudget, 0.1)
    h.click_coin()
    assert.are.equal(GOODS_ID.COIN_RESPAWN, h.paymentPrompts[#h.paymentPrompts].goodsId)
    assert.is_true(h.snapshot().respawnPaused)
    h.advance(2.0)
    local resCoin = complete(GOODS_ID.COIN_RESPAWN, "tx251-coin-2")
    assert.is_true(resCoin.ok)
    assert.are.equal(Config.RESPAWN_MODE.COIN, resCoin.mode)
    local afterCoin = h.snapshot()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, afterCoin.state)
    assert.is_false(afterCoin.respawnPaused)
    assert.is_false(fx.byName.mask_respawn.Visible)
    assert.is_false(fx.byName.panel_pauseLockBanner.Visible)

    h.kill_hero()
    local dead3 = h.snapshot()
    assert.are.equal(Config.PLAYER_STATE.DEAD, dead3.state)
    assert.is_near(15.0, dead3.respawnPauseBudget, 1e-6, "每次新阵亡预算重置")
    assert.is_false(dead3.respawnPauseExhausted)
  end)

  it("触摸与取消只恢复交互不发权益，重复与迟到回调不重复结算或错误复活", function()
    local h = make_shop_harness()
    h.kill_hero()
    local fx = h.fx
    local view = h.client.views.respawn

    h.click_card(GOODS_ID.PERM_CNT)
    h.advance(1.0)
    h.click_keep()
    assert.are.equal(GOODS_ID.KEEP_RESPAWN, h.paymentPrompts[#h.paymentPrompts].goodsId)
    assert.is_true(h.snapshot().respawnPaused)
    h.advance(1.0)
    h.touch_panel()
    local afterTouch = h.snapshot()
    assert.are.equal(Config.PLAYER_STATE.DEAD, afterTouch.state)
    assert.is_false(afterTouch.respawnPaused)
    assert.are.equal(0, afterTouch.permStats.cnt)
    assert.are.equal(0, afterTouch.permRespawnCharmCount)
    assert.are.equal(0, afterTouch.respawnCount)
    assert.is_nil(h.rt.players.hero.keepRecovery, "触摸恢复不得触发保级复活权益")
    assert.is_true(fx.byName.mask_respawn.Visible)
    assert.is_false(view:IsDetailOpen(), "官方弹窗取消触摸同步关闭详情")
    local cancelBeforeRepeat = h.count_intents(INTENT_KIND.CANCEL_RESPAWN_PAUSE)
    h.touch_panel()
    assert.are.equal(cancelBeforeRepeat, h.count_intents(INTENT_KIND.CANCEL_RESPAWN_PAUSE), "重复触摸不重复取消")

    view:CloseDetail()
    h.pump()
    h.click_card(GOODS_ID.PERM_LEN)
    h.advance(1.0)
    local cancelBeforeExplicit = h.count_intents(INTENT_KIND.CANCEL_RESPAWN_PAUSE)
    fx.byName.btn_cancelPause.OnClicked:Fire("hero")
    h.pump()
    local afterExplicit = h.snapshot()
    assert.are.equal(Config.PLAYER_STATE.DEAD, afterExplicit.state)
    assert.is_false(afterExplicit.respawnPaused)
    assert.are.equal(0, afterExplicit.respawnCount)
    assert.is_nil(h.rt.players.hero.keepRecovery)
    assert.are.equal(cancelBeforeExplicit + 1, h.count_intents(INTENT_KIND.CANCEL_RESPAWN_PAUSE))
    assert.is_false(view:IsDetailOpen())
    assert.is_false(fx.byName.panel_shopGoodsDetail.Visible)
    assert.is_false(fx.byName.panel_shopGoodsDetail.TouchEnabled)
    assert.is_false(fx.byName.panel_pauseLockBanner.Visible)

    h.click_coin()
    h.advance(1.0)
    local coinRes = h.rt:on_purchase_completed("hero", GOODS_ID.COIN_RESPAWN, 1, "tx251-coin-dup")
    h.pump()
    assert.is_true(coinRes.ok)
    local alive = h.snapshot()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, alive.state)
    assert.are.equal(1, alive.respawnCount)
    local dupCoin = h.rt:on_purchase_completed("hero", GOODS_ID.COIN_RESPAWN, 1, "tx251-coin-dup")
    h.pump()
    assert.is_false(dupCoin.ok)
    assert.is_true(dupCoin.duplicate)
    assert.are.equal(1, h.snapshot().respawnCount, "重复回调不重复复活结算")
    assert.is_false(fx.byName.mask_respawn.Visible)
    assert.is_false(fx.byName.panel_pauseLockBanner.Visible)

    local h2 = make_shop_harness()
    h2.kill_hero()
    h2.advance(8.5)
    local freeAlive = h2.snapshot()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, freeAlive.state)
    assert.are.equal(1, freeAlive.respawnCount)
    h2.advance(3.5)
    local late = CombatTestHelpers.purchase_respawn(h2.rt, "hero", GOODS_ID.KEEP_RESPAWN, 1, "tx251-late-keep")
    h2.pump()
    assert.is_false(late.ok)
    assert.are.equal("grace_window_expired", late.reason)
    local afterLate = h2.snapshot()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, afterLate.state)
    assert.are.equal(1, afterLate.respawnCount, "迟到回调不得再次结算复活")
    assert.is_false(h2.fx.byName.mask_respawn.Visible)
    assert.is_false(h2.fx.byName.panel_pauseLockBanner.Visible)
    assert.is_false(h2.fx.byName.panel_shopGoodsDetail.Visible)
    assert.is_false(h2.fx.byName.panel_shopGoodsDetail.TouchEnabled)
  end)

  it("阵亡暂停中重进离场不残留暂停、遮罩或详情触摸拦截", function()
    local h = make_shop_harness()
    h.kill_hero()
    local fx = h.fx
    local view = h.client.views.respawn
    h.click_card(GOODS_ID.PERM_CNT)
    h.advance(1.0)
    assert.is_true(h.snapshot().respawnPaused)
    h.rt:on_player_leave("hero")
    h.rt:on_player_join("hero", "Hero")
    h.pump()
    h.advance(0.2)
    local rejoin = h.snapshot()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rejoin.state)
    assert.is_false(rejoin.respawnPaused)
    assert.is_false(fx.byName.mask_respawn.Visible)
    assert.is_false(fx.byName.panel_pauseLockBanner.Visible)
    assert.is_false(fx.byName.panel_shopGoodsDetail.Visible)
    assert.is_false(fx.byName.panel_shopGoodsDetail.TouchEnabled)
    assert.is_false(view:IsDetailOpen())
  end)
end)
