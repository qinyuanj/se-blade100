local Config = require("common.kernel.api").Config
local ClientInit = require("client.app.api").Bootstrap
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime
local RelayoutEnv = require("tests.support.relayout_test_env")

local GOODS_ID = Config.GOODS_ID
local INTENT_KIND = Config.INTENT_KIND

local function make_harness()
  local host = FakeHost.new({ start_time = 100.0, seed = 23631 })
  local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
  local commodityService = {
    GetGoodsInfo = function()
      return { Price = { [RelayoutEnv.CURRENCY_TYPE.GOLD] = 100 } }
    end,
    ShowGoodsPurchasePanel = function()
      return true
    end,
  }
  local fx = RelayoutEnv.make_relayout_env({
    sw = 1920,
    sh = 1080,
    localUserId = "hero",
    playerState = Config.PLAYER_STATE.ALIVE,
    commodityService = commodityService,
  })
  local uiCursor = 0
  local lastRespawnPayload = nil
  local function sync_char_attrs()
    local snap = rt:get_player_snapshot("hero")
    local char = fx.env.game:GetService("Players").LocalPlayer.Character
    if snap and char and char.attrs then
      char.attrs[Config.ATTRS.STATE] = snap.state
      char.attrs[Config.ATTRS.LIFE_ID] = snap.lifeId
    end
  end
  local function pump()
    local messages = host:get_ui_messages()
    for i = uiCursor + 1, #messages do
      local msg = messages[i]
      if msg.target == "hero" or msg.target == "all" then
        if msg.payload.kind == "respawn_state" then
          lastRespawnPayload = msg.payload
        end
        fx.set_time(host.ports.clock.now())
        sync_char_attrs()
        fx.stateSignal:Fire(msg.payload)
      end
    end
    uiCursor = #messages
  end
  rt:on_player_join("hero", "Hero")
  local client = ClientInit.Init({
    env = fx.env,
    sendIntent = function(payload)
      return rt:on_intent("hero", payload)
    end,
  })
  pump()
  local h = {}
  h.fx = fx
  h.host = host
  h.rt = rt
  h.client = client
  h.view = client.views.respawn
  h.pump = pump
  h.snapshot = function()
    return rt:get_player_snapshot("hero")
  end
  h.last_respawn_payload = function()
    return lastRespawnPayload
  end
  h.advance = function(seconds)
    local dt = Config.FIXED_DT
    local steps = math.max(1, math.floor(seconds / dt + 1e-6))
    host:tick_frames(rt, steps, dt)
    pump()
    fx.set_time(host.ports.clock.now())
    fx.frameSignal:Fire(dt)
  end
  h.kill_hero = function()
    CombatTestHelpers.gm_kill_self(rt, "hero")
    pump()
  end
  h.click_card = function(goodsId)
    fx.byName["panel_shopCard_" .. goodsId].OnClicked:Fire("hero")
    pump()
  end
  h.click_confirm = function()
    fx.byName.btn_shopDetailConfirm.OnClicked:Fire("hero")
    pump()
  end
  h.click_coin = function()
    fx.byName["btn_shop_" .. GOODS_ID.COIN_RESPAWN].OnClicked:Fire("hero")
    pump()
  end
  h.complete = function(goodsId, count)
    -- 官方 GoodsPurchaseCompleted 形态：(goodsId, goodsNum, player)，无 txId
    return rt:on_purchase_completed("hero", goodsId, count or 1)
  end
  return h
end

describe("第三轮商城共享预算：分类型持有与官方三参数回调", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("A 取消后 B 打开，A 迟到成交只发 A 且不重复发奖，B 详情与暂停保持", function()
    local h = make_harness()
    h.kill_hero()
    h.click_card(GOODS_ID.PERM_CNT)
    h.click_confirm()
    assert.is_true(h.snapshot().respawnPaused)

    h.fx.byName.panel_shopGoodsDetail.OnTouchBegan:Fire("hero")
    h.pump()
    assert.is_false(h.snapshot().respawnPaused, "A 弹窗取消后服务端恢复倒计时")
    assert.is_false(h.view:IsDetailOpen())

    h.click_card(GOODS_ID.PERM_LEN)
    h.advance(0.5)
    local pauseEndB = h.snapshot().respawnPauseEnd
    assert.is_true(h.snapshot().respawnPaused)

    local lateA = h.rt:on_purchase_completed("hero", GOODS_ID.PERM_CNT, 1, "tx-r3-late-a-after-cancel")
    assert.is_true(lateA.ok, tostring(lateA.reason))
    h.pump()
    assert.are.equal(1, h.snapshot().permStats.cnt, "已实际成交的 A 仍发货")
    assert.are.equal(0, h.snapshot().permStats.len, "绝不发放回调之外的商品")
    assert.is_true(h.snapshot().respawnPaused, "B 的 detail 持有不被 A 迟到成交解开")
    assert.is_near(pauseEndB, h.snapshot().respawnPauseEnd, 1e-6)
    assert.is_true(h.view:IsDetailOpen())
    assert.are.equal(GOODS_ID.PERM_LEN, h.view:GetDetailGoodsId())
    assert.is_true(h.fx.byName.panel_pauseLockBanner.Visible)

    local replayA = h.rt:on_purchase_completed("hero", GOODS_ID.PERM_CNT, 1, "tx-r3-late-a-after-cancel")
    assert.is_false(replayA.ok, "同一成交记录重放不再发奖")
    assert.are.equal(1, h.snapshot().permStats.cnt)
    assert.is_true(h.snapshot().respawnPaused)

    h.fx.byName.btn_shopDetailCancel.OnClicked:Fire("hero")
    h.pump()
    assert.is_false(h.snapshot().respawnPaused)
    assert.is_false(h.view:IsDetailOpen())
  end)

  it("A 发起支付后详情内箭头直切 B 同步 detail 持有，A 迟到成交不解开 B 且 B 成交正常", function()
    local h = make_harness()
    h.kill_hero()
    h.click_card(GOODS_ID.PERM_CNT)
    h.click_confirm()
    local pausesBeforeSwitch = 0
    local cancelsBeforeSwitch = 0
    for _, p in ipairs(h.host:get_ui_messages()) do
      if p.payload.kind == "respawn_state" and p.payload.isPaused then
        pausesBeforeSwitch = pausesBeforeSwitch + 1
      end
    end
    assert.is_true(pausesBeforeSwitch > 0)
    local pauseEndA = h.snapshot().respawnPauseEnd

    h.fx.byName.btn_shopDetailNext.OnClicked:Fire("hero")
    h.pump()
    assert.are.equal(GOODS_ID.PERM_LEN, h.view:GetDetailGoodsId())
    local snapB = h.snapshot()
    assert.is_true(snapB.respawnPaused)
    assert.is_near(pauseEndA, snapB.respawnPauseEnd, 1e-6, "直切 B 不重置共享预算")
    assert.are.equal(GOODS_ID.PERM_LEN, snapB.respawnPauseGoodsId, "服务端当前持有已切到 B")
    assert.are.equal(0, cancelsBeforeSwitch)

    local lateA = h.complete(GOODS_ID.PERM_CNT)
    assert.is_true(lateA.ok)
    h.pump()
    assert.are.equal(1, h.snapshot().permStats.cnt)
    assert.is_true(h.snapshot().respawnPaused, "A 成交只清自身 payment 持有，B detail 持有继续暂停")
    assert.are.equal(GOODS_ID.PERM_LEN, h.view:GetDetailGoodsId(), "视图保持 B 打开")
    assert.is_true(h.fx.byName.panel_pauseLockBanner.Visible)

    h.click_confirm()
    local resB = h.complete(GOODS_ID.PERM_LEN)
    assert.is_true(resB.ok)
    h.pump()
    assert.are.equal(1, h.snapshot().permStats.len)
    assert.is_false(h.snapshot().respawnPaused, "B 自身成交且无剩余持有时恢复倒计时")
    assert.is_false(h.view:IsDetailOpen(), "B 自身成交关闭 B 详情")
    assert.is_false(h.fx.byName.panel_pauseLockBanner.Visible)
  end)

  it("快关 A 快开快关 B 与服务端 isPaused reconcile 一致且可再次暂停", function()
    local h = make_harness()
    h.kill_hero()
    h.click_card(GOODS_ID.PERM_CNT)
    h.click_confirm()
    h.fx.byName.panel_shopGoodsDetail.OnTouchBegan:Fire("hero")
    h.pump()
    assert.is_false(h.snapshot().respawnPaused)

    h.click_card(GOODS_ID.PERM_LEN)
    assert.is_true(h.snapshot().respawnPaused)
    h.view:CloseDetail()
    h.pump()
    assert.is_false(h.snapshot().respawnPaused)
    assert.is_false(h.last_respawn_payload().isPaused)
    assert.is_false(h.fx.byName.panel_pauseLockBanner.Visible)

    -- 仅关闭详情而保留仍在进行的支付持有：服务端与客户端同为暂停，随后触摸恢复可彻底释放
    h.click_card(GOODS_ID.PERM_HP)
    h.click_confirm()
    h.view:CloseDetail()
    h.pump()
    assert.is_true(h.snapshot().respawnPaused)
    assert.is_true(h.last_respawn_payload().isPaused, "客户端收到最新服务端暂停状态")
    h.fx.byName.panel_respawnShop.OnTouchBegan:Fire("hero")
    h.pump()
    assert.is_false(h.snapshot().respawnPaused)
    assert.is_false(h.last_respawn_payload().isPaused)

    -- 旧 lifeId 的取消被服务端拒绝时必须回送当前状态，客户端不能落入假释放死状态
    h.click_card(GOODS_ID.PERM_SPD)
    local staleCancel = h.rt:on_intent("hero", {
      kind = INTENT_KIND.CANCEL_RESPAWN_PAUSE,
      holdType = "all",
      lifeId = (h.snapshot().lifeId or 1) - 1,
    })
    assert.is_false(staleCancel.ok)
    h.pump()
    assert.is_true(h.snapshot().respawnPaused)
    assert.is_true(h.last_respawn_payload().isPaused)
    assert.is_true(h.fx.byName.panel_pauseLockBanner.Visible)
  end)

  it("同 SKU 跨命重开：旧一代已取消支付迟到成交不清新命同 SKU 详情", function()
    local h = make_harness()
    h.kill_hero()
    h.click_card(GOODS_ID.PERM_CNT)
    h.click_confirm()
    local life1 = h.snapshot().lifeId
    h.fx.byName.panel_shopGoodsDetail.OnTouchBegan:Fire("hero")
    h.pump()
    assert.is_false(h.snapshot().respawnPaused)

    h.advance(h.snapshot().respawnRemain + 1.0)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, h.snapshot().state)
    h.kill_hero()
    local life2 = h.snapshot().lifeId
    assert.is_true(life2 > life1)

    h.click_card(GOODS_ID.PERM_CNT)
    assert.is_true(h.snapshot().respawnPaused)

    local lateLife1 = h.rt:on_purchase_completed("hero", GOODS_ID.PERM_CNT, 1, "tx-r3-cross-life-a-late")
    assert.is_true(lateLife1.ok)
    h.pump()
    assert.are.equal(1, h.snapshot().permStats.cnt)
    assert.is_true(h.snapshot().respawnPaused, "跨命旧成交不得释放新命暂停")
    assert.is_true(h.view:IsDetailOpen(), "新命重开的同 SKU 详情保持打开")
    assert.are.equal(GOODS_ID.PERM_CNT, h.view:GetDetailGoodsId())

    -- 新命自己完成同 SKU 购买：立即支付确认后本单成交正常释放
    h.click_confirm()
    local curLifeBuy = h.complete(GOODS_ID.PERM_CNT)
    assert.is_true(curLifeBuy.ok)
    h.pump()
    assert.are.equal(2, h.snapshot().permStats.cnt)
    assert.is_false(h.snapshot().respawnPaused)
    assert.is_false(h.view:IsDetailOpen())
  end)

  it("旧代际立即复活迟到回调不用新阵亡快照复活，正常即时复活仍生效", function()
    local h = make_harness()
    h.kill_hero()
    h.click_coin()
    assert.is_true(h.snapshot().respawnPaused)
    h.advance(16.0)
    assert.is_false(h.snapshot().respawnPaused, "15 秒预算耗尽后倒计时恢复")
    h.advance(h.snapshot().respawnRemain + 1.0)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, h.snapshot().state)
    h.kill_hero()
    local newDeathLife = h.snapshot().lifeId
    h.click_card(GOODS_ID.PERM_LEN)
    assert.is_true(h.snapshot().respawnPaused)

    local staleCoin = h.complete(GOODS_ID.COIN_RESPAWN)
    assert.is_false(staleCoin.ok)
    assert.are.equal("stale_death_snapshot", staleCoin.reason)
    h.pump()
    assert.are.equal(Config.PLAYER_STATE.DEAD, h.snapshot().state)
    assert.are.equal(newDeathLife, h.snapshot().lifeId)
    assert.is_true(h.snapshot().respawnPaused, "旧代际成交不得清除当前暂停")
    assert.is_true(h.view:IsDetailOpen())

    -- 取消当前详情后用本局新发起的付费立即复活正常结算
    h.fx.byName.btn_shopDetailCancel.OnClicked:Fire("hero")
    h.pump()
    assert.is_false(h.snapshot().respawnPaused)
    h.click_coin()
    local okCoin = h.complete(GOODS_ID.COIN_RESPAWN)
    assert.is_true(okCoin.ok, tostring(okCoin.reason))
    h.pump()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, h.snapshot().state)
    assert.is_false(h.snapshot().respawnPaused)
  end)
end)
