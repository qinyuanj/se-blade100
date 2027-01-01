local Config = require("common.kernel.api").Config
local ClientInit = require("client.app.api").Bootstrap
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime
local RelayoutEnv = require("tests.support.relayout_test_env")

local GOODS_ID = Config.GOODS_ID
local INTENT_KIND = Config.INTENT_KIND

local function make_harness()
  local host = FakeHost.new({ start_time = 100.0, seed = 23641 })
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
  local sentIntents = {}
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
      sentIntents[#sentIntents + 1] = payload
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
  h.count_intent = function(kind)
    local n = 0
    for i = 1, #sentIntents do
      if sentIntents[i].kind == kind then n = n + 1 end
    end
    return n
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
  return h
end

describe("issue-236 第四轮商城暂停持有与恢复", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("A 发起支付弹窗关闭未成交后箭头切 B，清掉 A 支付持有，关闭 B 立即恢复倒计时", function()
    local h = make_harness()
    h.kill_hero()
    h.click_card(GOODS_ID.PERM_CNT)
    h.click_confirm()
    assert.is_true(h.snapshot().respawnPaused)

    -- 原生 A 弹窗关闭未成交无回调，玩家直接点详情箭头切到 B。
    h.fx.byName.btn_shopDetailNext.OnClicked:Fire("hero")
    h.pump()
    assert.are.equal(GOODS_ID.PERM_LEN, h.view:GetDetailGoodsId())
    assert.are.equal(GOODS_ID.PERM_LEN, h.snapshot().respawnPauseGoodsId)

    local remainBeforeClose = h.snapshot().respawnRemain
    h.view:CloseDetail()
    h.pump()
    assert.is_false(h.snapshot().respawnPaused, "A 支付持有不得残留到关闭 B 之后")
    h.advance(0.5)
    assert.is_true(h.snapshot().respawnRemain < remainBeforeClose - 0.4, "关闭 B 后无需等 15s 预算耗尽即可继续倒计时")
  end)

  it("A 支付后箭头切 B 再成交 B，B 成交即关闭 B 详情并清全部持有", function()
    local h = make_harness()
    h.kill_hero()
    h.click_card(GOODS_ID.PERM_CNT)
    h.click_confirm()
    h.fx.byName.btn_shopDetailNext.OnClicked:Fire("hero")
    h.pump()
    h.click_confirm()
    local resB = h.rt:on_purchase_completed("hero", GOODS_ID.PERM_LEN, 1, "tx-r4-b-after-switch")
    assert.is_true(resB.ok, tostring(resB.reason))
    h.pump()
    assert.is_false(h.snapshot().respawnPaused)
    assert.is_false(h.view:IsDetailOpen())
    assert.are.equal(1, h.snapshot().permStats.len)
    assert.are.equal(0, h.snapshot().permStats.cnt)
  end)

  it("协议层同命取消支付留下 inactive 记录后重买同 SKU，成交消费新 active 并释放暂停", function()
    local h = make_harness()
    h.kill_hero()
    local firstPause = h.rt:on_intent("hero", {
      kind = INTENT_KIND.PAUSE_RESPAWN_TIMER,
      holdType = "payment",
      goodsId = GOODS_ID.PERM_CNT,
      lifeId = h.snapshot().lifeId,
      clientSeq = 1,
    })
    assert.is_true(firstPause.ok)
    local cancel = h.rt:on_intent("hero", {
      kind = INTENT_KIND.CANCEL_RESPAWN_PAUSE,
      holdType = "payment",
      goodsId = GOODS_ID.PERM_CNT,
      lifeId = h.snapshot().lifeId,
      clientSeq = 2,
    })
    assert.is_true(cancel.ok)
    assert.is_false(h.snapshot().respawnPaused)

    local secondPause = h.rt:on_intent("hero", {
      kind = INTENT_KIND.PAUSE_RESPAWN_TIMER,
      holdType = "payment",
      goodsId = GOODS_ID.PERM_CNT,
      lifeId = h.snapshot().lifeId,
      clientSeq = 3,
    })
    assert.is_true(secondPause.ok)
    assert.is_true(h.snapshot().respawnPaused)

    local done = h.rt:on_purchase_completed("hero", GOODS_ID.PERM_CNT, 1)
    assert.is_true(done.ok, tostring(done.reason))
    h.pump()
    assert.are.equal(1, h.snapshot().permStats.cnt)
    assert.is_false(h.snapshot().respawnPaused, "重买成交后新 active 支付持有已消费，不得再被旧记录拖延")
    local replay = h.rt:on_purchase_completed("hero", GOODS_ID.PERM_CNT, 1)
    assert.is_false(replay.ok, "pending 消费一次后重复无 txId 回调不得二次发货")
    assert.are.equal(1, h.snapshot().permStats.cnt)
  end)

  it("纯详情打开时点面板空白与恢复按钮一致：清全部持有、关详情、不立即重挂暂停", function()
    for _, mode in ipairs({ "touch", "button" }) do
      local h = make_harness()
      h.kill_hero()
      h.click_card(GOODS_ID.PERM_CNT)
      h.advance(1.0)
      assert.is_true(h.snapshot().respawnPaused)
      local pausesBefore = h.count_intent(INTENT_KIND.PAUSE_RESPAWN_TIMER)

      if mode == "touch" then
        h.fx.byName.panel_respawnShop.OnTouchBegan:Fire("hero")
      else
        h.fx.byName.btn_cancelPause.OnClicked:Fire("hero")
      end
      h.pump()
      assert.is_false(h.snapshot().respawnPaused, mode .. " 必须立即恢复倒计时")
      assert.is_false(h.view:IsDetailOpen(), mode .. " 同步关闭详情")
      assert.is_false(h.last_respawn_payload().isPaused)
      assert.is_true(h.snapshot().respawnPauseBudget < 15.0 and h.snapshot().respawnPauseBudget > 13.0, "只扣本段已耗共享预算")

      h.advance(0.5)
      assert.are.equal(pausesBefore, h.count_intent(INTENT_KIND.PAUSE_RESPAWN_TIMER), mode .. " 恢复后下一帧及后续帧不得自动重挂详情暂停")
      assert.is_false(h.snapshot().respawnPaused)
      assert.is_false(h.fx.byName.panel_pauseLockBanner.Visible)

      -- 玩家下一次主动打开详情可重新获得正常暂停。
      h.click_card(GOODS_ID.PERM_HP)
      assert.is_true(h.snapshot().respawnPaused, "手动恢复标记不得阻止下一次主动打开详情")
      ClientInit.Destroy()
    end
  end)

  it("详情内支付后点显式恢复按钮只发一次全量取消且不被迟到暂停回包重挂", function()
    local h = make_harness()
    h.kill_hero()
    h.click_card(GOODS_ID.PERM_LEN)
    h.click_confirm()
    h.advance(1.0)
    local cancelsBefore = h.count_intent(INTENT_KIND.CANCEL_RESPAWN_PAUSE)
    h.fx.byName.btn_cancelPause.OnClicked:Fire("hero")
    h.pump()
    assert.are.equal(cancelsBefore + 1, h.count_intent(INTENT_KIND.CANCEL_RESPAWN_PAUSE), "恢复按钮只发一次全量取消 intent")
    assert.is_false(h.snapshot().respawnPaused)

    -- 模拟手动恢复前发出的请求产生迟到回包（同 serverTime 不同 pauseStateSeq 仍可能携带旧 isPaused）。
    local rs = h.last_respawn_payload()
    local staleAck = {}
    for k, v in pairs(rs) do staleAck[k] = v end
    staleAck.isPaused = true
    staleAck.pauseRemain = 9
    staleAck.pauseGoodsId = GOODS_ID.PERM_LEN
    staleAck.pauseStateSeq = (rs.pauseStateSeq or 0) + 1
    staleAck.stateSeq = (rs.stateSeq or 0) + 1
    staleAck.serverTime = (rs.serverTime or 100) + 0.2
    h.fx.stateSignal:Fire(staleAck)
    h.fx.frameSignal:Fire(Config.FIXED_DT)
    assert.is_false(h.fx.byName.panel_pauseLockBanner.Visible, "手动恢复后迟到旧暂停状态不得重挂画横幅")
  end)

  it("手动恢复（空白或恢复按钮）先于官方三参数成交：只释放暂停不注销订单，普通强化仍发货且仅一次", function()
    for _, mode in ipairs({ "button", "touch" }) do
      local h = make_harness()
      h.kill_hero()
      h.click_card(GOODS_ID.PERM_CNT)
      h.click_confirm()
      assert.is_true(h.snapshot().respawnPaused)

      if mode == "button" then
        h.fx.byName.btn_cancelPause.OnClicked:Fire("hero")
      else
        h.fx.byName.panel_respawnShop.OnTouchBegan:Fire("hero")
      end
      h.pump()
      assert.is_false(h.snapshot().respawnPaused, mode .. " 手动恢复后倒计时立即恢复")
      assert.are.equal(0, h.snapshot().permStats.cnt)

      local res = h.rt:on_purchase_completed("hero", GOODS_ID.PERM_CNT, 1)
      assert.is_true(res.ok, mode .. " 手动恢复后官方回调仍须结算已付款订单: " .. tostring(res.reason))
      h.pump()
      assert.are.equal(1, h.snapshot().permStats.cnt)
      assert.is_false(h.snapshot().respawnPaused, "已手动恢复的暂停不得被迟到成交重挂")

      local replay = h.rt:on_purchase_completed("hero", GOODS_ID.PERM_CNT, 1)
      assert.is_false(replay.ok, "订单结算后重复回调不得二次发货")
      assert.are.equal(1, h.snapshot().permStats.cnt)
      ClientInit.Destroy()
    end
  end)

  it("PAUSE_RESPAWN_TIMER 校验 lifeId，小于已应用 client_seq 的开启或关闭请求被拒", function()
    local h = make_harness()
    h.kill_hero()
    local lifeId = h.snapshot().lifeId
    local badLife = h.rt:on_intent("hero", {
      kind = INTENT_KIND.PAUSE_RESPAWN_TIMER,
      holdType = "detail",
      goodsId = GOODS_ID.PERM_CNT,
      lifeId = lifeId - 1,
      clientSeq = 99,
    })
    assert.is_false(badLife.ok)
    assert.are.equal("life_mismatch", badLife.reason)
    assert.is_false(h.snapshot().respawnPaused)

    local open1 = h.rt:on_intent("hero", {
      kind = INTENT_KIND.PAUSE_RESPAWN_TIMER,
      holdType = "detail",
      goodsId = GOODS_ID.PERM_CNT,
      lifeId = lifeId,
      clientSeq = 10,
    })
    assert.is_true(open1.ok)
    assert.is_true(h.snapshot().respawnPaused)

    local staleClose = h.rt:on_intent("hero", {
      kind = INTENT_KIND.CANCEL_RESPAWN_PAUSE,
      holdType = "all",
      lifeId = lifeId,
      clientSeq = 9,
    })
    assert.is_false(staleClose.ok, "小于最近 client_seq 的过期关闭不得覆盖新暂停")
    assert.is_true(h.snapshot().respawnPaused)

    local close12 = h.rt:on_intent("hero", {
      kind = INTENT_KIND.CANCEL_RESPAWN_PAUSE,
      holdType = "all",
      lifeId = lifeId,
      clientSeq = 12,
    })
    assert.is_true(close12.ok)
    assert.is_false(h.snapshot().respawnPaused)

    local staleOpen = h.rt:on_intent("hero", {
      kind = INTENT_KIND.PAUSE_RESPAWN_TIMER,
      holdType = "detail",
      goodsId = GOODS_ID.PERM_CNT,
      lifeId = lifeId,
      clientSeq = 11,
    })
    assert.is_false(staleOpen.ok, "小于最近 client_seq 的过期开启不得重新暂停")
    assert.is_false(h.snapshot().respawnPaused)
  end)

  it("视图合并击杀数在同 serverTime 下仅 stateSeq 更大才覆盖", function()
    local h = make_harness()
    h.kill_hero()
    local baseRs = h.last_respawn_payload()
    local function makeRs(killCount, stateSeq)
      local t = {}
      for k, v in pairs(baseRs) do t[k] = v end
      t.lifeId = 1
      t.killCount = killCount
      t.serverTime = 200
      t.stateSeq = stateSeq
      return t
    end
    local function makeHud(killCount, stateSeq)
      return { lifeId = 1, killCount = killCount, serverTime = 200, stateSeq = stateSeq }
    end
    local label = h.fx.byName.label_respawnSummary
    h.view:UpdateRespawn(makeRs(2, 10), makeHud(2, 10))
    assert.are.equal("2 击杀", label.Text)

    h.view:UpdateRespawn(makeRs(1, 11), makeHud(5, 9))
    assert.are.equal("1 击杀", label.Text, "同 serverTime 更低 stateSeq 的 HUD 不得覆盖高序号视图击杀数")

    h.view:UpdateRespawn(makeRs(1, 11), makeHud(5, 11))
    assert.are.equal("1 击杀", label.Text, "同 serverTime 相等 stateSeq 不视为更新")

    h.view:UpdateRespawn(makeRs(1, 11), makeHud(5, 12))
    assert.are.equal("5 击杀", label.Text, "同 serverTime 更高 stateSeq 且击杀更高时正常覆盖")
  end)
end)
