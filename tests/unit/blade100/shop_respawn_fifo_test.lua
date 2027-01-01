local Config = require("common.kernel.api").Config
local ClientInit = require("client.app.api").Bootstrap
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime
local Protocol = require("common.protocol.api").Protocol
local RelayoutEnv = require("tests.support.relayout_test_env")

local GOODS_ID = Config.GOODS_ID

local function make_harness()
  local host = FakeHost.new({ start_time = 100.0, seed = 23651 })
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
        fx.set_time(host.ports.clock.now())
        sync_char_attrs()
        fx.stateSignal:Fire(msg.payload)
      end
    end
    uiCursor = #messages
  end
  rt:on_player_join("hero", "Hero")
  ClientInit.Init({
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
  h.pump = pump
  h.snapshot = function()
    return rt:get_player_snapshot("hero")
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
  h.click_coin = function()
    fx.byName["btn_shop_" .. GOODS_ID.COIN_RESPAWN].OnClicked:Fire("hero")
    pump()
  end
  h.click_keep = function()
    fx.byName["btn_shop_" .. GOODS_ID.KEEP_RESPAWN].OnClicked:Fire("hero")
    pump()
  end
  h.complete = function(goodsId, txId)
    local res = rt:on_purchase_completed("hero", goodsId, 1, txId)
    h.pump()
    return res
  end
  h.keep_restore_fx_count = function()
    local n = 0
    for _, batch in ipairs(host:get_fx_batches()) do
      for _, ev in ipairs(batch) do
        if ev.type == Protocol.FX_EVENT_TYPE.KEEP_RESPAWN_RESTORED then n = n + 1 end
      end
    end
    return n
  end
  return h
end

describe("issue-236 三参数复活回调 FIFO 队列与阵亡代际", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("反例一：旧命单、预算耗尽免费复活、新阵亡同款新单，FIFO 先到旧回调不串新快照不丢新单", function()
    local h = make_harness()
    h.kill_hero()
    h.click_coin()
    assert.is_true(h.snapshot().respawnPaused)

    -- 预算耗尽后倒计时恢复并免费复活，再次阵亡并发起同款新单（两代同款同时在队列）。
    h.advance(16.0)
    assert.is_false(h.snapshot().respawnPaused)
    h.advance(h.snapshot().respawnRemain + 1.0)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, h.snapshot().state)
    CombatTestHelpers.gm_upgrade(h.rt, "hero", "lv", 3)
    h.kill_hero()
    local newLifeId = h.snapshot().lifeId
    local newDeathSeq = h.snapshot().deathSeq
    h.click_coin()
    assert.is_true(h.snapshot().respawnPaused)
    local newPauseEnd = h.snapshot().respawnPauseEnd
    local respawnCountBefore = h.snapshot().respawnCount

    local oldCallback = h.complete(GOODS_ID.COIN_RESPAWN)
    assert.is_false(oldCallback.ok, "旧命单对应快照已被新阵亡替换，只消费不串当前新快照")
    local afterOld = h.snapshot()
    assert.are.equal(Config.PLAYER_STATE.DEAD, afterOld.state, "旧回调不得把新阵亡直接复活")
    assert.are.equal(newLifeId, afterOld.lifeId)
    assert.are.equal(newDeathSeq, afterOld.deathSeq)
    assert.is_true(afterOld.respawnPaused, "旧回调不得清除当前新暂停")
    assert.is_near(newPauseEnd, afterOld.respawnPauseEnd, 1e-6)

    local newCallback = h.complete(GOODS_ID.COIN_RESPAWN)
    assert.is_true(newCallback.ok, tostring(newCallback.reason))
    local afterNew = h.snapshot()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, afterNew.state, "队列里的新单留给下一次回调正常结算")
    assert.are.equal(respawnCountBefore + 1, afterNew.respawnCount)
    assert.is_false(afterNew.respawnPaused)
  end)

  it("反例二：同次阵亡免费复活后 3s 宽限内收到该次保级成交，恢复局内成长且快照只消费一次", function()
    local h = make_harness()
    CombatTestHelpers.gm_upgrade(h.rt, "hero", "lv", 3)
    CombatTestHelpers.gm_upgrade(h.rt, "hero", "cnt", 1)
    CombatTestHelpers.gm_give_item(h.rt, "hero", Config.HELD_ITEM.FLASHBANG)
    h.kill_hero()
    h.click_keep()
    assert.is_true(h.snapshot().respawnPaused)

    -- 15s 暂停预算耗尽后倒计时继续，触发免费复活进入 3s 保级宽限。
    h.advance(16.0)
    h.advance(h.snapshot().respawnRemain + 0.5)
    local aliveSnap = h.snapshot()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, aliveSnap.state)
    assert.are.equal(1, aliveSnap.respawnCount)
    assert.are.equal(0, aliveSnap.runStats.lv)
    assert.are.equal("", aliveSnap.heldItem)
    local deathId = aliveSnap.deathSnapshot and aliveSnap.deathSnapshot.deathId
    assert.is_not_nil(deathId)

    h.advance(1.0)
    local recovered = h.complete(GOODS_ID.KEEP_RESPAWN)
    assert.is_true(recovered.ok, tostring(recovered.reason))
    assert.is_true(recovered.recovered)
    assert.are.equal(Config.RESPAWN_MODE.KEEP, recovered.mode)
    local afterKeep = h.snapshot()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, afterKeep.state)
    assert.are.equal(1, afterKeep.respawnCount, "宽限保级恢复不重复累加复活次数")
    assert.are.equal(Config.BASE_LEVEL + 3, afterKeep.stats.bladeLevel, "恢复阵亡快照中的局内等级成长")
    assert.are.equal(Config.HELD_ITEM.FLASHBANG, afterKeep.heldItem)
    assert.are.equal(deathId, afterKeep.deathSnapshot.deathId, "恢复的是同一次阵亡快照")
    assert.is_true(afterKeep.deathSnapshot.keepRestored)
    assert.are.equal(1, h.keep_restore_fx_count(), "宽限保级只广播一次恢复通知")

    local dupNoTx = h.complete(GOODS_ID.KEEP_RESPAWN)
    assert.is_false(dupNoTx.ok, "消费后无 pending 的重复回调不得二次恢复")
    local dupTx = h.complete(GOODS_ID.KEEP_RESPAWN, "tx-r4-dup-keep")
    assert.is_false(dupTx.ok)
    assert.are.equal(1, h.keep_restore_fx_count(), "重复回调不重复发恢复 FX")
    assert.are.equal(1, h.snapshot().respawnCount)
  end)

  it("无 pending 的三参数立即或保级回调不执行复活、不清当前暂停也不发货", function()
    local h = make_harness()
    h.kill_hero()
    h.fx.byName["panel_shopCard_" .. GOODS_ID.PERM_CNT].OnClicked:Fire("hero")
    h.pump()
    assert.is_true(h.snapshot().respawnPaused)

    local noPendingCoin = h.complete(GOODS_ID.COIN_RESPAWN, "tx-r4-no-pending-coin")
    assert.is_false(noPendingCoin.ok)
    assert.are.equal("unmatched_payment", noPendingCoin.reason)
    local noPendingKeep = h.complete(GOODS_ID.KEEP_RESPAWN, "tx-r4-no-pending-keep")
    assert.is_false(noPendingKeep.ok)
    assert.are.equal("unmatched_payment", noPendingKeep.reason)
    assert.are.equal(Config.PLAYER_STATE.DEAD, h.snapshot().state)
    assert.is_true(h.snapshot().respawnPaused, "无 pending 回调不得清除当前详情暂停")

    -- 正常发起一次立即复活：只生效一次，后续无 pending 伪造/重复回调不再复活。
    h.fx.byName.btn_shopDetailCancel.OnClicked:Fire("hero")
    h.pump()
    h.click_coin()
    local firstCoin = h.complete(GOODS_ID.COIN_RESPAWN, "tx-r4-valid-coin")
    assert.is_true(firstCoin.ok)
    assert.are.equal(1, h.snapshot().respawnCount)
    local repeatCoin = h.complete(GOODS_ID.COIN_RESPAWN, "tx-r4-forged-coin-retry")
    assert.is_false(repeatCoin.ok)
    assert.are.equal(1, h.snapshot().respawnCount, "无 pending 的新 txId 回调也不能二次复活")
  end)

  it("双代际都登记保级：旧命保级过期只消费旧单，新命保级留给下一次回调恢复新快照", function()
    local h = make_harness()
    CombatTestHelpers.gm_upgrade(h.rt, "hero", "lv", 2)
    h.kill_hero()
    local firstDeathId = h.snapshot().deathSnapshot.deathId
    h.click_keep()
    h.advance(16.0)
    h.advance(h.snapshot().respawnRemain + 0.5)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, h.snapshot().state)

    -- 再强化并第二次阵亡：旧快照被替换为代际 2 的新阵亡快照。
    CombatTestHelpers.gm_upgrade(h.rt, "hero", "lv", 5)
    h.kill_hero()
    local secondDeathId = h.snapshot().deathSnapshot.deathId
    assert.is_not_nil(firstDeathId)
    assert.is_not_nil(secondDeathId)
    assert.is_true(secondDeathId ~= firstDeathId)
    h.click_keep()
    assert.is_true(h.snapshot().respawnPaused)

    local oldKeepCb = h.complete(GOODS_ID.KEEP_RESPAWN)
    assert.is_false(oldKeepCb.ok)
    assert.are.equal("stale_death_snapshot", oldKeepCb.reason)
    assert.are.equal(Config.PLAYER_STATE.DEAD, h.snapshot().state, "旧代际保级回调不得消费新代际快照")
    assert.is_true(h.snapshot().respawnPaused)
    assert.is_false(h.snapshot().deathSnapshot.keepRestored)

    local newKeepCb = h.complete(GOODS_ID.KEEP_RESPAWN)
    assert.is_true(newKeepCb.ok, tostring(newKeepCb.reason))
    assert.are.equal(Config.RESPAWN_MODE.KEEP, newKeepCb.mode)
    local after = h.snapshot()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, after.state)
    assert.are.equal(Config.RESPAWN_MODE.KEEP, after.deathSnapshot.respawnMode)
    assert.are.equal(Config.BASE_LEVEL + 5, after.stats.bladeLevel, "新命保级恢复新阵亡快照中的局内等级")
  end)

  it("手动恢复先于三参数回调：不注销付费立即复活订单，回调仍复活且不二次结算", function()
    local h = make_harness()
    h.kill_hero()
    h.click_coin()
    assert.is_true(h.snapshot().respawnPaused)
    assert.are.equal(Config.PLAYER_STATE.DEAD, h.snapshot().state)

    h.fx.byName.btn_cancelPause.OnClicked:Fire("hero")
    h.pump()
    assert.is_false(h.snapshot().respawnPaused, "恢复按钮立即释放倒计时")
    assert.are.equal(Config.PLAYER_STATE.DEAD, h.snapshot().state)

    local paid = h.complete(GOODS_ID.COIN_RESPAWN)
    assert.is_true(paid.ok, "手动恢复后合法付费复活成交仍须生效: " .. tostring(paid.reason))
    assert.are.equal(Config.PLAYER_STATE.ALIVE, h.snapshot().state)

    local replay = h.complete(GOODS_ID.COIN_RESPAWN)
    assert.is_false(replay.ok, "无剩余 pending 的重复回调不得二次结算复活")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, h.snapshot().state)
  end)
end)
