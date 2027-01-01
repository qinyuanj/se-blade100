local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
local Protocol = require("common.protocol.api").Protocol
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime

local function kill_by_pvp(host, rt, killerId, victimId)
  return CombatTestHelpers.kill_by_pvp(host, rt, killerId, victimId)
end

describe("blade100 economy, permanent stats cap & death-wait shop (R-004, R-052)", function()
  it("永久强化 1~6 单项硬上限 19 档、满档服务端拒收、等待期购买于本次复活生效且受总硬上限约束", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 701 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("buyer", "B")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 9)

    kill_by_pvp(host, rt, "killer", "buyer")
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("buyer").state)

    local permGoods = {
      { goodsId = Config.GOODS_ID.PERM_LV, key = "lv" },
      { goodsId = Config.GOODS_ID.PERM_CNT, key = "cnt" },
      { goodsId = Config.GOODS_ID.PERM_SPD, key = "spd" },
      { goodsId = Config.GOODS_ID.PERM_LEN, key = "len" },
      { goodsId = Config.GOODS_ID.PERM_MOVE, key = "move" },
      { goodsId = Config.GOODS_ID.PERM_HP, key = "hp" },
    }

    for idx, entry in ipairs(permGoods) do
      for step = 1, Config.MAX_PERM_STEPS do
        local r = rt:on_purchase_completed("buyer", entry.goodsId, 1, "tx_" .. tostring(step) .. "_" .. tostring(idx))
        assert.is_true(r.ok)
        assert.are.equal(step, rt:get_player_snapshot("buyer").permStats[entry.key])
      end

      local rOver = rt:on_purchase_completed("buyer", entry.goodsId, 1, "tx_over_" .. tostring(idx))
      assert.is_false(rOver.ok)
      assert.are.equal("perm_stat_capped", rOver.reason)
      assert.are.equal(Config.MAX_PERM_STEPS, rt:get_player_snapshot("buyer").permStats[entry.key])
    end

    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 240, 1 / 30)
    local buyerAlive = rt:get_player_snapshot("buyer")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, buyerAlive.state)
    assert.are.equal(Config.MAX_LEVEL, buyerAlive.stats.bladeLevel)
    assert.are.equal(210, buyerAlive.stats.bladeMaxDur)
    assert.are.equal(Config.MAX_BLADE_COUNT, buyerAlive.stats.bladeCount)
    assert.are.equal(Config.MAX_BLADE_SPEED_DEG, buyerAlive.stats.bladeSpeedDeg)
    assert.is_near(Config.MAX_BLADE_LENGTH, buyerAlive.stats.bladeLength, 1e-9)
    assert.is_near(18.0, buyerAlive.stats.walkSpeed, 1e-9)
    assert.are.equal(Config.MAX_HEALTH_CAP, buyerAlive.stats.maxHealth)
    assert.are.equal(Config.MAX_HEALTH_CAP, buyerAlive.health)

    for _, stat in ipairs({ "lv", "cnt", "spd", "len", "move", "hp" }) do
      CombatTestHelpers.gm_upgrade(rt, "buyer", stat, 5)
    end
    local buyerCapped = rt:get_player_snapshot("buyer")
    assert.are.equal(Config.MAX_LEVEL, buyerCapped.stats.bladeLevel)
    assert.are.equal(Config.MAX_BLADE_COUNT, buyerCapped.stats.bladeCount)
    assert.are.equal(Config.MAX_BLADE_SPEED_DEG, buyerCapped.stats.bladeSpeedDeg)
    assert.is_near(Config.MAX_BLADE_LENGTH, buyerCapped.stats.bladeLength, 1e-9)
    assert.is_near(18.0, buyerCapped.stats.walkSpeed, 1e-9)
    assert.are.equal(Config.MAX_HEALTH_CAP, buyerCapped.stats.maxHealth)
  end)

  it("减时卡上限 12 个、超限服务端拒收，等待期间购买立减当前倒计时 5s 并最低钳制 0.5s", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 702 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("buyer", "B")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 9)

    kill_by_pvp(host, rt, "killer", "buyer")
    assert.is_near(8.0, rt:get_player_snapshot("buyer").respawnRemain, 1e-9)

    local r1 = rt:on_purchase_completed("buyer", Config.GOODS_ID.RESPAWN_CHARM, 1, "charm_1")
    assert.is_true(r1.ok)
    assert.are.equal(1, rt:get_player_snapshot("buyer").permRespawnCharmCount)
    assert.is_near(3.0, rt:get_player_snapshot("buyer").respawnRemain, 1e-6)
    assert.is_near(3.0, rt:get_player_snapshot("buyer").respawnTotal, 1e-6)

    local msgs = host:get_ui_messages()
    local lastRespawnMsg = nil
    for i = #msgs, 1, -1 do
      if msgs[i].target == "buyer" and msgs[i].payload.kind == "respawn_state" then
        lastRespawnMsg = msgs[i].payload
        break
      end
    end
    assert.is_not_nil(lastRespawnMsg)
    assert.is_near(3.0, lastRespawnMsg.respawnRemain, 1e-6)
    assert.is_near(3.0, lastRespawnMsg.respawnTotal, 1e-6)
    assert.are.equal(1, lastRespawnMsg.permRespawnCharmCount)

    local r2 = rt:on_purchase_completed("buyer", Config.GOODS_ID.RESPAWN_CHARM, 1, "charm_2")
    assert.is_true(r2.ok)
    local snap2 = rt:get_player_snapshot("buyer")
    assert.are.equal(2, snap2.permRespawnCharmCount)
    assert.are.equal(Config.PLAYER_STATE.DEAD, snap2.state)
    assert.is_near(0.5, snap2.respawnRemain, 1e-6)
    assert.is_near(0.5, snap2.respawnTotal, 1e-6)

    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 9, 1 / 30)
    local snapWait = rt:get_player_snapshot("buyer")
    assert.are.equal(Config.PLAYER_STATE.DEAD, snapWait.state)
    assert.is_near(0.2, snapWait.respawnRemain, 1e-6)

    local r3 = rt:on_purchase_completed("buyer", Config.GOODS_ID.RESPAWN_CHARM, 1, "charm_3")
    assert.is_true(r3.ok)
    local snap3 = rt:get_player_snapshot("buyer")
    assert.are.equal(3, snap3.permRespawnCharmCount)
    assert.is_near(0.2, snap3.respawnRemain, 1e-6)

    host:tick_frames(rt, 6, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rt:get_player_snapshot("buyer").state)

    for i = 4, Config.MAX_RESPAWN_CHARMS do
      local okRes = rt:on_purchase_completed("buyer", Config.GOODS_ID.RESPAWN_CHARM, 1, "charm_" .. tostring(i))
      assert.is_true(okRes.ok)
      assert.are.equal(i, rt:get_player_snapshot("buyer").permRespawnCharmCount)
    end

    local overCap = rt:on_purchase_completed("buyer", Config.GOODS_ID.RESPAWN_CHARM, 1, "charm_13")
    assert.is_false(overCap.ok)
    assert.are.equal("respawn_charm_capped", overCap.reason)
    assert.are.equal(Config.MAX_RESPAWN_CHARMS, rt:get_player_snapshot("buyer").permRespawnCharmCount)
  end)

  it("阵亡等待已流逝后购买减时卡，respawnTotal 按已耗时 + 新剩余重算为当次实际总等待", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 704 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("buyer", "B")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 9)

    kill_by_pvp(host, rt, "killer", "buyer")
    assert.is_near(8.0, rt:get_player_snapshot("buyer").respawnRemain, 1e-9)

    host:tick_frames(rt, 180, 1 / 30)
    local snapWait = rt:get_player_snapshot("buyer")
    assert.are.equal(Config.PLAYER_STATE.DEAD, snapWait.state)
    assert.is_near(2.0, snapWait.respawnRemain, 1e-5)
    assert.is_near(8.0, snapWait.respawnTotal, 1e-9)

    local r = rt:on_purchase_completed("buyer", Config.GOODS_ID.RESPAWN_CHARM, 1, "charm_elapsed_1")
    assert.is_true(r.ok)
    local snap = rt:get_player_snapshot("buyer")
    assert.is_near(0.5, snap.respawnRemain, 1e-6)
    assert.is_near(6.5, snap.respawnTotal, 1e-6)

    local msgs = host:get_ui_messages()
    local lastRespawnMsg = nil
    for i = #msgs, 1, -1 do
      if msgs[i].target == "buyer" and msgs[i].payload.kind == "respawn_state" then
        lastRespawnMsg = msgs[i].payload
        break
      end
    end
    assert.is_not_nil(lastRespawnMsg)
    assert.is_near(0.5, lastRespawnMsg.respawnRemain, 1e-6)
    assert.is_near(6.5, lastRespawnMsg.respawnTotal, 1e-6)
  end)
end)

describe("blade100 paid respawn authority, settlement diff & idempotency (R-051, R-052)", function()
  it("拒绝客户端伪造购买意图；立即复活清局内保永久；保级复活保留全属性与道具并防交易重复发奖", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 703,
      perm_storage = {
        hero = {
          permStats = { lv = 1, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
          permRespawnCharmCount = 0,
        },
      },
    })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 9)

    CombatTestHelpers.gm_upgrade(rt, "hero", "lv", 2)
    CombatTestHelpers.gm_upgrade(rt, "hero", "cnt", 1)
    CombatTestHelpers.gm_upgrade(rt, "hero", "hp", 1)
    CombatTestHelpers.gm_give_item(rt, "hero", Config.HELD_ITEM.SNOWBALL)
    kill_by_pvp(host, rt, "killer", "hero")
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("hero").state)

    local forged1 = rt:on_intent("hero", { kind = "PurchaseCompleted", goodsId = Config.GOODS_ID.KEEP_RESPAWN })
    assert.is_false(forged1.handled)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("hero").state)
    local forged2 = rt:on_intent("hero", { kind = "KeepRespawn" })
    assert.is_false(forged2.handled)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("hero").state)

    local permBuy = rt:on_purchase_completed("hero", Config.GOODS_ID.PERM_CNT, 1, "tx_perm_cnt_1")
    assert.is_true(permBuy.ok)
    local permDup = rt:on_purchase_completed("hero", Config.GOODS_ID.PERM_CNT, 1, "tx_perm_cnt_1")
    assert.is_false(permDup.ok)
    assert.is_true(permDup.duplicate)
    assert.are.equal(1, rt:get_player_snapshot("hero").permStats.cnt)

    local coinRes = CombatTestHelpers.purchase_respawn(rt, "hero", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_coin_1")
    local coinTime = host.ports.clock.now()
    assert.is_true(coinRes.ok)
    assert.are.equal(Config.RESPAWN_MODE.COIN, coinRes.mode)
    local heroCoin = rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, heroCoin.state)
    assert.are.equal(1, heroCoin.respawnCount)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, heroCoin.runStats)
    assert.are.equal("", heroCoin.heldItem)
    assert.same({ lv = 1, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 }, heroCoin.permStats)
    assert.are.equal(1, heroCoin.stats.bladeLevel)
    assert.are.equal(3, heroCoin.stats.bladeCount)
    assert.are.equal(Config.BASE_MAX_HEALTH, heroCoin.health)
    assert.same({ 20, 20, 20 }, heroCoin.blades)
    assert.is_near(coinTime + 5.0, heroCoin.protectedEnd, 1e-6)
    assert.are.equal(0.0, heroCoin.invulnerableEnd)

    CombatTestHelpers.gm_upgrade(rt, "hero", "lv", 2)
    CombatTestHelpers.gm_upgrade(rt, "hero", "cnt", 1)
    CombatTestHelpers.gm_upgrade(rt, "hero", "spd", 1)
    CombatTestHelpers.gm_upgrade(rt, "hero", "len", 1)
    CombatTestHelpers.gm_upgrade(rt, "hero", "move", 1)
    CombatTestHelpers.gm_upgrade(rt, "hero", "hp", 1)
    CombatTestHelpers.gm_give_item(rt, "hero", Config.HELD_ITEM.FLASHBANG)
    kill_by_pvp(host, rt, "killer", "hero")
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("hero").state)

    local coinReplay = rt:on_purchase_completed("hero", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_coin_1")
    assert.is_false(coinReplay.ok)
    assert.is_true(coinReplay.duplicate)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("hero").state)

    assert.is_true(rt:on_purchase_completed("hero", Config.GOODS_ID.PERM_LV, 1, "tx_perm_lv_2").ok)
    local keepRes = CombatTestHelpers.purchase_respawn(rt, "hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_1")
    local keepTime = host.ports.clock.now()
    assert.is_true(keepRes.ok)
    assert.are.equal(Config.RESPAWN_MODE.KEEP, keepRes.mode)
    local heroKeep = rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, heroKeep.state)
    assert.are.equal(2, heroKeep.respawnCount)
    assert.are.equal(4, heroKeep.stats.bladeLevel)
    assert.are.equal(50, heroKeep.stats.bladeMaxDur)
    assert.are.equal(4, heroKeep.stats.bladeCount)
    assert.are.equal(75, heroKeep.stats.bladeSpeedDeg)
    assert.is_near(2.5, heroKeep.stats.bladeLength, 1e-9)
    assert.is_near(6.6, heroKeep.stats.walkSpeed, 1e-9)
    assert.are.equal(600, heroKeep.stats.maxHealth)
    assert.are.equal(600, heroKeep.health)
    assert.same({ 50, 50, 50, 50 }, heroKeep.blades)
    assert.are.equal(Config.HELD_ITEM.FLASHBANG, heroKeep.heldItem)
    assert.is_near(keepTime + 5.0, heroKeep.protectedEnd, 1e-6)
    assert.are.equal(0.0, heroKeep.invulnerableEnd)

    local keepDupTx = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_1")
    assert.is_false(keepDupTx.ok)
    assert.is_true(keepDupTx.duplicate)
    local keepDupNoTx = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1)
    assert.is_false(keepDupNoTx.ok)
    assert.are.equal(2, rt:get_player_snapshot("hero").respawnCount)
  end)
end)

describe("blade100 payment pause lock & 3s death snapshot race guard (R-052)", function()
  it("拉起支付触发最长 15s 倒计时支付暂停；支持主动取消解锁与 15s 超时自动恢复倒计时", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 704 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 9)

    local alivePause = rt:on_intent("hero", { kind = "PauseRespawnTimer" })
    assert.is_true(alivePause.handled)
    assert.is_false(alivePause.ok)
    assert.are.equal("not_dead", alivePause.reason)

    kill_by_pvp(host, rt, "killer", "hero")
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("hero").state)

    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 225, 1 / 30)
    assert.is_near(0.5, rt:get_player_snapshot("hero").respawnRemain, 1e-6)

    local pauseRes = rt:on_intent("hero", {
      kind = "PauseRespawnTimer",
      goodsId = Config.GOODS_ID.KEEP_RESPAWN,
      duration = 30.0,
    })
    assert.is_true(pauseRes.handled)
    assert.is_true(pauseRes.ok)
    assert.is_true(rt:get_player_snapshot("hero").respawnPaused)
    assert.is_near(15.0, pauseRes.pauseRemain, 1e-6)

    host:tick_frames(rt, 300, 1 / 30)
    local pausedSnap = rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.DEAD, pausedSnap.state)
    assert.is_true(pausedSnap.respawnPaused)
    assert.is_near(0.5, pausedSnap.respawnRemain, 1e-6)

    local cancelRes = rt:on_intent("hero", { kind = "CancelRespawnPause" })
    assert.is_true(cancelRes.handled)
    assert.is_true(cancelRes.ok)
    assert.is_false(rt:get_player_snapshot("hero").respawnPaused)

    host:tick_frames(rt, 14, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("hero").state)
    host:tick_frames(rt, 1, 1 / 30)
    local revived1 = rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, revived1.state)
    assert.are.equal(1, revived1.respawnCount)

    kill_by_pvp(host, rt, "killer", "hero")
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 285, 1 / 30)
    assert.is_near(0.5, rt:get_player_snapshot("hero").respawnRemain, 1e-6)

    local p2 = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.COIN_RESPAWN })
    assert.is_true(p2.ok)

    host:tick_frames(rt, 449, 1 / 30)
    local stillPaused = rt:get_player_snapshot("hero")
    assert.is_true(stillPaused.respawnPaused)
    assert.is_near(0.5, stillPaused.respawnRemain, 1e-6)

    host:tick_frames(rt, 1, 1 / 30)
    local unpaused = rt:get_player_snapshot("hero")
    assert.is_false(unpaused.respawnPaused)
    assert.are.equal(Config.PLAYER_STATE.DEAD, unpaused.state)
    local msgs = host:get_ui_messages()
    local lastMsg = nil
    for i = #msgs, 1, -1 do
      if msgs[i].target == "hero" and msgs[i].payload.kind == "respawn_state" then
        lastMsg = msgs[i].payload
        break
      end
    end
    assert.is_not_nil(lastMsg)
    assert.is_false(lastMsg.isPaused)

    host:tick_frames(rt, 14, 1 / 30)
    local revived2 = rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, revived2.state)
    assert.are.equal(2, revived2.respawnCount)
  end)

  it("极端延迟下免费复活先触发时，3s 内收到金豆保级回调按阵亡快照完整补恢复且不重计复活次数；超时 3s 拒绝", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 705 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    rt:on_player_join("late", "Late")
    CombatTestHelpers.skip_tutorial(rt, "killer")
    CombatTestHelpers.skip_tutorial(rt, "hero")
    CombatTestHelpers.skip_tutorial(rt, "late")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 9)

    CombatTestHelpers.gm_upgrade(rt, "hero", "lv", 3)
    CombatTestHelpers.gm_upgrade(rt, "hero", "cnt", 1)
    CombatTestHelpers.gm_upgrade(rt, "hero", "spd", 1)
    CombatTestHelpers.gm_upgrade(rt, "hero", "len", 1)
    CombatTestHelpers.gm_upgrade(rt, "hero", "hp", 1)
    CombatTestHelpers.gm_give_item(rt, "hero", Config.HELD_ITEM.FLASHBANG)

    host:set_player_position("late", -180.0, 2.0, -180.0)
    kill_by_pvp(host, rt, "killer", "hero")

    assert.is_true(rt:on_purchase_completed("hero", Config.GOODS_ID.PERM_LV, 1, "tx_perm_race").ok)

    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 240, 1 / 30)
    local autoAt = host.ports.clock.now()
    local heroAuto = rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, heroAuto.state)
    assert.are.equal(1, heroAuto.respawnCount)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, heroAuto.runStats)
    assert.are.equal("", heroAuto.heldItem)
    assert.are.equal(1, heroAuto.stats.bladeLevel)

    host:tick_frames(rt, 75, 1 / 30)
    local recoverTime = host.ports.clock.now()
    assert.is_near(2.5, recoverTime - autoAt, 0.05)

    local thetaBefore = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "hero"), recoverTime)
    local recRes = CombatTestHelpers.purchase_respawn(rt, "hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_race")
    assert.is_true(recRes.ok)
    assert.is_true(recRes.recovered)
    assert.are.equal(Config.RESPAWN_MODE.KEEP, recRes.mode)

    local heroRec = rt:get_player_snapshot("hero")
    assert.are.equal(1, heroRec.respawnCount)
    assert.are.equal(4, heroRec.stats.bladeLevel)
    assert.are.equal(50, heroRec.stats.bladeMaxDur)
    assert.are.equal(3, heroRec.stats.bladeCount)
    assert.are.equal(75, heroRec.stats.bladeSpeedDeg)
    assert.is_near(2.5, heroRec.stats.bladeLength, 1e-9)
    assert.are.equal(600, heroRec.stats.maxHealth)
    assert.are.equal(600, heroRec.health)
    assert.same({ 50, 50, 50 }, heroRec.blades)
    assert.are.equal(Config.HELD_ITEM.FLASHBANG, heroRec.heldItem)
    assert.is_near(thetaBefore, Geometry.base_angle(CombatTestHelpers.get_anchor(host, "hero"), recoverTime), 1e-6)
    assert.is_near(recoverTime + 5.0, heroRec.protectedEnd, 1e-6)
    assert.are.equal(0.0, heroRec.invulnerableEnd)

    local charH = host:get_character("hero")
    assert.are.equal(4, charH.attrs.B_Level)
    assert.are.equal(7, charH.attrs.B_Mask)
    assert.are.equal(Config.HELD_ITEM.FLASHBANG, charH.attrs.B_HeldItem)
    assert.are.equal(600, charH.controller.health)

    local msgs = host:get_ui_messages()
    local lastRespawnMsg = nil
    for i = #msgs, 1, -1 do
      if msgs[i].target == "hero" and msgs[i].payload.kind == "respawn_state" then
        lastRespawnMsg = msgs[i].payload
        break
      end
    end
    assert.is_not_nil(lastRespawnMsg)
    assert.is_false(lastRespawnMsg.visible)
    assert.are.equal(Config.RESPAWN_MODE.KEEP, lastRespawnMsg.lastMode)
    assert.are.equal(1, lastRespawnMsg.respawnCount)

    local beforeDup = rt:get_player_snapshot("hero")
    local uiCountBeforeDup = #host:get_ui_messages()
    local fxCountBeforeDup = #host:get_fx_batches()
    local dupTx = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_race")
    assert.is_false(dupTx.ok)
    assert.is_true(dupTx.duplicate)
    assert.are.equal("duplicate_transaction", dupTx.reason)
    local afterDup = rt:get_player_snapshot("hero")
    assert.are.equal(uiCountBeforeDup, #host:get_ui_messages())
    assert.are.equal(fxCountBeforeDup, #host:get_fx_batches())
    assert.are.equal(beforeDup.respawnCount, afterDup.respawnCount)
    assert.are.equal(beforeDup.health, afterDup.health)
    assert.are.equal(beforeDup.heldItem, afterDup.heldItem)
    assert.same(beforeDup.runStats, afterDup.runStats)
    assert.same(beforeDup.stats, afterDup.stats)
    assert.is_near(beforeDup.protectedEnd, afterDup.protectedEnd, 1e-9)
    assert.is_true(afterDup.deathSnapshot.keepRestored)
    assert.are.equal(Config.RESPAWN_MODE.KEEP, afterDup.deathSnapshot.respawnMode)

    local replayNoTx = CombatTestHelpers.purchase_respawn(rt, "hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_recheck_restored")
    assert.is_false(replayNoTx.ok)
    assert.are.equal("already_restored", replayNoTx.reason)

    CombatTestHelpers.gm_upgrade(rt, "late", "lv", 1)
    CombatTestHelpers.gm_give_item(rt, "late", Config.HELD_ITEM.POTION)
    host:set_player_position("hero", -180.0, 2.0, -180.0)
    kill_by_pvp(host, rt, "killer", "late")
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 240, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rt:get_player_snapshot("late").state)
    host:tick_frames(rt, 93, 1 / 30)

    local lateExpired = CombatTestHelpers.purchase_respawn(rt, "late", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_late")
    assert.is_false(lateExpired.ok)
    assert.are.equal("grace_window_expired", lateExpired.reason)
    local lateRetry = CombatTestHelpers.purchase_respawn(rt, "late", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_late")
    assert.is_false(lateRetry.ok)
    assert.are.equal("grace_window_expired", lateRetry.reason)
    assert.is_nil(lateRetry.duplicate)
    local lateSnap = rt:get_player_snapshot("late")
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, lateSnap.runStats)
    assert.are.equal("", lateSnap.heldItem)
  end)

  it("保级恢复后 FX 通知抛错时交易已在提交后确认，同一交易重试被拒且下一次阵亡不再二次保级", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 708 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 9)
    CombatTestHelpers.gm_upgrade(rt, "hero", "lv", 3)
    CombatTestHelpers.gm_upgrade(rt, "hero", "cnt", 1)
    CombatTestHelpers.gm_upgrade(rt, "hero", "hp", 1)
    CombatTestHelpers.gm_give_item(rt, "hero", Config.HELD_ITEM.FLASHBANG)

    kill_by_pvp(host, rt, "killer", "hero")
    assert.is_true(rt:on_purchase_completed("hero", Config.GOODS_ID.PERM_LV, 1, "tx_perm_notify_fail").ok)

    local dt = Config.FIXED_DT
    local withinGraceFrames = math.floor(Config.DEATH_SNAPSHOT_GRACE_SECONDS / (2 * dt))
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, math.ceil(rt:get_player_snapshot("hero").respawnRemain / dt), dt)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rt:get_player_snapshot("hero").state)
    host:tick_frames(rt, withinGraceFrames, dt)

    local origBroadcastFx = host.ports.net.broadcast_fx
    local notifyFailures = 0
    host.ports.net.broadcast_fx = function(events)
      for i = 1, #events do
        if events[i].type == Protocol.FX_EVENT_TYPE.KEEP_RESPAWN_RESTORED then
          notifyFailures = notifyFailures + 1
          error("fx notification failed")
        end
      end
      origBroadcastFx(events)
    end

    local called, notifyErr = pcall(function()
      return CombatTestHelpers.purchase_respawn(rt, "hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_notify_fail")
    end)
    assert.is_false(called)
    assert.are.equal(1, notifyFailures)
    assert.is_true(tostring(notifyErr):find("fx notification failed", 1, true) ~= nil)

    local recovered = rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, recovered.state)
    assert.are.equal(1, recovered.respawnCount)
    assert.are.equal(4, recovered.stats.bladeLevel)
    assert.same({ lv = 3, cnt = 1, spd = 0, len = 0, move = 0, hp = 1 }, recovered.runStats)
    assert.are.equal(Config.HELD_ITEM.FLASHBANG, recovered.heldItem)
    assert.is_true(recovered.deathSnapshot.keepRestored)

    host.ports.net.broadcast_fx = origBroadcastFx
    local beforeRetry = rt:get_player_snapshot("hero")
    local retry = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_notify_fail")
    assert.is_false(retry.ok)
    assert.is_true(retry.duplicate)
    assert.are.equal("duplicate_transaction", retry.reason)
    local afterRetry = rt:get_player_snapshot("hero")
    assert.are.equal(beforeRetry.respawnCount, afterRetry.respawnCount)
    assert.are.equal(beforeRetry.health, afterRetry.health)
    assert.same(beforeRetry.runStats, afterRetry.runStats)

    kill_by_pvp(host, rt, "killer", "hero")
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("hero").state)
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, math.ceil(rt:get_player_snapshot("hero").respawnRemain / dt), dt)
    local secondAuto = rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, secondAuto.state)
    assert.are.equal(2, secondAuto.respawnCount)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, secondAuto.runStats)
    host:tick_frames(rt, withinGraceFrames, dt)

    local replayAfterNextDeath = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_notify_fail")
    assert.is_false(replayAfterNextDeath.ok)
    assert.is_true(replayAfterNextDeath.duplicate)
    assert.are.equal("duplicate_transaction", replayAfterNextDeath.reason)
    local afterNext = rt:get_player_snapshot("hero")
    assert.are.equal(2, afterNext.respawnCount)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, afterNext.runStats)
    assert.are.equal("", afterNext.heldItem)
  end)

  for _, product in ipairs({
    { goodsId = Config.GOODS_ID.KEEP_RESPAWN, mode = Config.RESPAWN_MODE.KEEP },
    { goodsId = Config.GOODS_ID.COIN_RESPAWN, mode = Config.RESPAWN_MODE.COIN },
  }) do
    it("复活购买的 HUD 通知失败后下一次阵亡不能重放交易 " .. product.mode, function()
      local host = FakeHost.new({ start_time = 0.0, seed = 709 })
      local rt = Runtime.new(host.ports)
      rt:on_player_join("killer", "K")
      rt:on_player_join("hero", "Hero")
      CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 9)
      CombatTestHelpers.gm_give_item(rt, "hero", Config.HELD_ITEM.FLASHBANG)
      kill_by_pvp(host, rt, "killer", "hero")
      local intentSnap = rt:get_player_snapshot("hero")
      rt:on_intent("hero", {
        kind = Config.INTENT_KIND.SYNC_SHOP_HOLDS,
        paymentGoodsId = product.goodsId,
        lifeId = intentSnap.lifeId,
      })

      local sendUi = host.ports.net.send_ui
      local notificationError = {}
      host.ports.net.send_ui = function(userId, payload)
        if userId == "hero" then
          error(notificationError)
        end
        sendUi(userId, payload)
      end
      local called, err = pcall(rt.on_purchase_completed, rt, "hero", product.goodsId, 1, "tx_paid_notify_fail")
      host.ports.net.send_ui = sendUi
      assert.is_false(called)
      assert.are.equal(notificationError, err)

      local committed = rt:get_player_snapshot("hero")
      assert.are.equal(Config.PLAYER_STATE.ALIVE, committed.state)
      assert.are.equal(1, committed.respawnCount)
      assert.are.equal(product.mode, committed.deathSnapshot.respawnMode)

      kill_by_pvp(host, rt, "killer", "hero")
      local replay = rt:on_purchase_completed("hero", product.goodsId, 1, "tx_paid_notify_fail")
      assert.are.equal("duplicate_transaction", replay.reason)
      local afterReplay = rt:get_player_snapshot("hero")
      assert.are.equal(Config.PLAYER_STATE.DEAD, afterReplay.state)
      assert.are.equal(1, afterReplay.respawnCount)

      local keep = product.mode == Config.RESPAWN_MODE.KEEP
      assert.are.equal(keep, committed.deathSnapshot.keepRestored)
      assert.are.equal(keep and Config.HELD_ITEM.FLASHBANG or "", committed.heldItem)
    end)
  end

  it("宽限期内拾取护盾或身中控制后再触发金豆保级快照恢复时，必须清零无敌与控制、授予 5s 保护且移速恢复正常", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 706 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("caster", "C")
    rt:on_player_join("hero_shield", "HeroShield")
    rt:on_player_join("hero_ctrl", "HeroCtrl")
    CombatTestHelpers.skip_tutorial(rt, "killer")
    CombatTestHelpers.skip_tutorial(rt, "caster")
    CombatTestHelpers.skip_tutorial(rt, "hero_shield")
    CombatTestHelpers.skip_tutorial(rt, "hero_ctrl")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 9)

    CombatTestHelpers.gm_upgrade(rt, "hero_shield", "lv", 1)
    CombatTestHelpers.gm_upgrade(rt, "hero_shield", "move", 1)
    kill_by_pvp(host, rt, "killer", "hero_shield")
    CombatTestHelpers.park_other_players(host, rt, nil)
    host:tick_frames(rt, 240, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rt:get_player_snapshot("hero_shield").state)

    host:tick_frames(rt, 30, 1 / 30)
    CombatTestHelpers.gm_give_item(rt, "hero_shield", Config.HELD_ITEM.SPEED_BOOST)
    assert.is_true(rt:on_intent("hero_shield", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    CombatTestHelpers.gm_give_item(rt, "hero_shield", Config.HELD_ITEM.INVULNERABLE_SHIELD)
    assert.is_true(rt:on_intent("hero_shield", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    local shieldBefore = rt:get_player_snapshot("hero_shield")
    assert.is_true(shieldBefore.isInvulnerable)
    assert.is_true(shieldBefore.isSpeedBoosted)

    local recShield = CombatTestHelpers.purchase_respawn(rt, "hero_shield", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_clear_shield")
    assert.is_true(recShield.ok)
    assert.is_true(recShield.recovered)
    local recoverTimeA = host.ports.clock.now()
    local shieldAfter = rt:get_player_snapshot("hero_shield")
    assert.are.equal(0.0, shieldAfter.invulnerableEnd)
    assert.are.equal(0.0, shieldAfter.speedBoostEnd)
    assert.are.equal(0.0, shieldAfter.stunEnd)
    assert.are.equal(0.0, shieldAfter.slowEnd)
    assert.is_true(shieldAfter.protectedEnd >= recoverTimeA + Config.SPAWN_PROTECTED_DURATION - 1e-6)
    local expectedSpeedA = Stats.compute(shieldAfter.permStats, shieldAfter.runStats, false, shieldAfter.isRedName).walkSpeed
    assert.is_near(expectedSpeedA, shieldAfter.stats.walkSpeed, 1e-9)
    local charA = host:get_character("hero_shield")
    assert.are.equal(0.0, charA.attrs.B_InvulnerableEnd)
    assert.are.equal(0.0, charA.attrs.B_SpeedBoostEnd)
    assert.is_true(charA.attrs.B_ProtectedEnd >= recoverTimeA + Config.SPAWN_PROTECTED_DURATION - 1e-6)
    assert.is_near(expectedSpeedA, charA.controller.walkSpeed, 1e-9)

    CombatTestHelpers.gm_upgrade(rt, "hero_ctrl", "lv", 1)
    CombatTestHelpers.gm_upgrade(rt, "hero_ctrl", "move", 1)
    kill_by_pvp(host, rt, "killer", "hero_ctrl")
    CombatTestHelpers.park_other_players(host, rt, nil)
    host:tick_frames(rt, 240, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rt:get_player_snapshot("hero_ctrl").state)

    -- #168: 借 gm_reset_stats 清除出生保护，使宽限期内吃满减速与眩晕控制
    host:tick_frames(rt, 30, 1 / 30)
    CombatTestHelpers.gm_reset_stats(rt, "hero_ctrl")
    host:set_player_position("hero_ctrl", 40.0, 2.0, 40.0)
    host:set_player_position("caster", 46.0, 2.0, 40.0)
    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.SNOWBALL)
    assert.is_true(rt:on_intent("caster", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.FLASHBANG)
    assert.is_true(rt:on_intent("caster", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)

    local ctrlBefore = rt:get_player_snapshot("hero_ctrl")
    assert.is_true(ctrlBefore.isSlowed)
    assert.is_true(ctrlBefore.isStunned)
    assert.is_true(ctrlBefore.stats.walkSpeed < Config.BASE_WALK_SPEED)

    local recCtrl = CombatTestHelpers.purchase_respawn(rt, "hero_ctrl", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_clear_ctrl")
    assert.is_true(recCtrl.ok)
    assert.is_true(recCtrl.recovered)
    local recoverTimeB = host.ports.clock.now()
    local ctrlAfter = rt:get_player_snapshot("hero_ctrl")
    assert.are.equal(0.0, ctrlAfter.invulnerableEnd)
    assert.are.equal(0.0, ctrlAfter.stunEnd)
    assert.are.equal(0.0, ctrlAfter.slowEnd)
    assert.are.equal(0.0, ctrlAfter.speedBoostEnd)
    assert.is_true(ctrlAfter.protectedEnd >= recoverTimeB + Config.SPAWN_PROTECTED_DURATION - 1e-6)

    local expectedSpeedB = Stats.compute(ctrlAfter.permStats, ctrlAfter.runStats, false, ctrlAfter.isRedName).walkSpeed
    assert.is_near(expectedSpeedB, ctrlAfter.stats.walkSpeed, 1e-9)

    local charB = host:get_character("hero_ctrl")
    assert.are.equal(0.0, charB.attrs.B_InvulnerableEnd)
    assert.are.equal(0.0, charB.attrs.B_StunEnd)
    assert.are.equal(0.0, charB.attrs.B_SlowEnd)
    assert.is_true(charB.attrs.B_ProtectedEnd >= recoverTimeB + Config.SPAWN_PROTECTED_DURATION - 1e-6)
    assert.is_near(expectedSpeedB, charB.controller.walkSpeed, 1e-9)
  end)

  it("同一次阵亡周期内重复发送 PauseRespawnTimer 不得延长既有 pauseEnd，且超时或取消耗尽预算后不可无限重锁 (R-052)", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 709 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 19)
    CombatTestHelpers.gm_break_all_blades(rt, "hero")

    kill_by_pvp(host, rt, "killer", "hero")
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 210, 1 / 30)
    assert.is_near(1.0, rt:get_player_snapshot("hero").respawnRemain, 1e-6)

    local firstPause = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.KEEP_RESPAWN })
    assert.is_true(firstPause.ok)
    local initialPauseEnd = rt:get_player_snapshot("hero").respawnPauseEnd
    assert.is_near(host.ports.clock.now() + 15.0, initialPauseEnd, 1e-6)

    host:tick_frames(rt, 300, 1 / 30)
    assert.is_true(rt:get_player_snapshot("hero").respawnPaused)
    local repeatWhilePaused = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.COIN_RESPAWN, duration = 15.0 })
    assert.is_false(repeatWhilePaused.ok)
    assert.are.equal("already_paused", repeatWhilePaused.reason)
    local snapStillPaused = rt:get_player_snapshot("hero")
    assert.is_true(snapStillPaused.respawnPaused)
    assert.is_near(initialPauseEnd, snapStillPaused.respawnPauseEnd, 1e-6)

    host:tick_frames(rt, 150, 1 / 30)
    local snapTimedOut = rt:get_player_snapshot("hero")
    assert.is_false(snapTimedOut.respawnPaused)
    assert.are.equal(Config.PLAYER_STATE.DEAD, snapTimedOut.state)

    local afterTimeout = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.KEEP_RESPAWN })
    assert.is_false(afterTimeout.ok)
    assert.are.equal("pause_lock_exhausted", afterTimeout.reason)
    assert.is_false(rt:get_player_snapshot("hero").respawnPaused)

    host:tick_frames(rt, 30, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rt:get_player_snapshot("hero").state)
    kill_by_pvp(host, rt, "killer", "hero")
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 270, 1 / 30)

    local p2First = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.KEEP_RESPAWN })
    assert.is_true(p2First.ok)
    host:tick_frames(rt, 420, 1 / 30)
    assert.is_true(rt:on_intent("hero", { kind = "CancelRespawnPause" }).ok)
    assert.is_false(rt:get_player_snapshot("hero").respawnPaused)

    local p2Second = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.COIN_RESPAWN, duration = 15.0 })
    assert.is_true(p2Second.ok)
    assert.is_true(p2Second.pauseRemain <= 1.0 + 1e-5)

    host:tick_frames(rt, 30, 1 / 30)
    assert.is_false(rt:get_player_snapshot("hero").respawnPaused)
    local p2Exhausted = rt:on_intent("hero", { kind = "PauseRespawnTimer" })
    assert.is_false(p2Exhausted.ok)
    assert.are.equal("pause_lock_exhausted", p2Exhausted.reason)
  end)
end)

describe("blade100 permanent stats persistence, dirty tracking & BindToClose flush (R-053)", function()
  it("入房读取、无购买离房不写库、购买标脏后离房写库且重进保留；BindToClose 全量刷盘与失败重试保底", function()
    local skippedTutorial = {
      status = "skipped",
      step = "move",
      protectionRemain = 0.0,
      rewardClaimed = false,
    }
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 706,
      perm_storage = {
        uA = { version = 1, permStats = {}, tutorial = skippedTutorial },
        uB = { version = 1, permStats = {}, tutorial = skippedTutorial },
        uC = { version = 1, permStats = {}, tutorial = skippedTutorial },
        uD = { version = 1, permStats = {}, tutorial = skippedTutorial },
      },
    })
    local rt = Runtime.new(host.ports)
    host.ports.platform.bind_to_close(function()
      rt:on_close()
    end)

    rt:on_player_join("uA", "A")
    assert.is_false(rt:get_player_snapshot("uA").permDirty)
    rt:on_player_leave("uA")
    assert.are.equal(0, #host:get_perm_save_calls())

    rt:on_player_join("uB", "B")
    assert.is_true(rt:on_purchase_completed("uB", Config.GOODS_ID.PERM_LV, 1, "tx_b1").ok)
    assert.is_true(rt:on_purchase_completed("uB", Config.GOODS_ID.RESPAWN_CHARM, 2, "tx_b2").ok)
    assert.is_true(rt:get_player_snapshot("uB").permDirty)
    assert.are.equal(0, #host:get_perm_save_calls())

    rt:on_player_leave("uB")
    assert.are.equal(1, #host:get_perm_save_calls())
    assert.are.equal("uB", host:get_perm_save_calls()[1].userId)
    assert.is_nil(rt:get_player_snapshot("uB"))

    local rt2 = Runtime.new(host.ports)
    rt2:on_player_join("uB", "B")
    local pB2 = rt2:get_player_snapshot("uB")
    assert.are.equal(1, pB2.permStats.lv)
    assert.are.equal(2, pB2.permStats.lv + 1)
    assert.are.equal(1, pB2.stats.bladeLevel)
    assert.are.equal(2, pB2.permRespawnCharmCount)
    assert.is_false(pB2.permDirty)

    rt:on_player_join("uC", "C")
    rt:on_player_join("uD", "D")
    assert.is_true(rt:on_purchase_completed("uC", Config.GOODS_ID.PERM_HP, 2, "tx_c1").ok)
    assert.is_true(rt:on_purchase_completed("uD", Config.GOODS_ID.PERM_CNT, 1, "tx_d1").ok)

    host:set_save_perm_handler(function(uid)
      if uid == "uD" then
        return false, "throttled"
      end
      return true
    end)
    rt:on_player_leave("uD")
    assert.is_nil(rt:get_player_snapshot("uD"))

    host:set_save_perm_handler(nil)
    local beforeCloseWrites = #host:get_perm_save_calls()
    host:trigger_close()
    assert.are.equal(beforeCloseWrites + 2, #host:get_perm_save_calls())
    assert.are.equal(2, host.ports.storage.load_perm("uC").permStats.hp)
    assert.are.equal(1, host.ports.storage.load_perm("uD").permStats.cnt)
    assert.is_false(rt:get_player_snapshot("uC").permDirty)

    local afterCloseWrites = #host:get_perm_save_calls()
    host:trigger_close()
    assert.are.equal(afterCloseWrites, #host:get_perm_save_calls())
  end)

  it("load_perm 读档异常返回 loadOk=false 时标记 permLoadFailed，禁止覆盖旧档并阻断永久商品写入 (R-053)", function()
    local existingRecord = {
      version = 1,
      permStats = { lv = 2, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 },
      permRespawnCharmCount = 3,
    }
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 708,
      perm_storage = {
        uFail = existingRecord,
      },
      load_perm_handler = function(uid)
        if uid == "uFail" then
          return nil, false, "datastore_timeout"
        end
        return nil, true
      end,
    })
    local rt = Runtime.new(host.ports)
    host.ports.platform.bind_to_close(function()
      rt:on_close()
    end)

    rt:on_player_join("uFail", "FailUser")
    rt:on_player_join("uNew", "NewUser")

    assert.is_true(rt:get_player_snapshot("uFail").permLoadFailed)
    assert.is_false(rt:get_player_snapshot("uNew").permLoadFailed)

    local buyHp = rt:on_purchase_completed("uFail", Config.GOODS_ID.PERM_HP, 1, "tx_fail_hp")
    assert.is_false(buyHp.ok)
    assert.are.equal("perm_load_failed", buyHp.reason)
    local failSnap = rt:get_player_snapshot("uFail")
    assert.are.equal(0, failSnap.permStats.hp)
    assert.is_false(failSnap.permDirty)

    local buyCharm = rt:on_purchase_completed("uFail", Config.GOODS_ID.RESPAWN_CHARM, 1, "tx_fail_charm")
    assert.is_false(buyCharm.ok)
    assert.are.equal("perm_load_failed", buyCharm.reason)

    rt:on_player_leave("uFail")
    assert.are.equal(0, #host:get_perm_save_calls())

    assert.is_true(rt:on_purchase_completed("uNew", Config.GOODS_ID.PERM_LV, 1, "tx_new_lv").ok)
    host:trigger_close()
    assert.are.equal(1, #host:get_perm_save_calls())
    assert.are.equal("uNew", host:get_perm_save_calls()[1].userId)

    host:set_load_perm_handler(nil)
    local rt2 = Runtime.new(host.ports)
    rt2:on_player_join("uFail", "FailUser")
    local pRecovered = rt2:get_player_snapshot("uFail")
    assert.is_false(pRecovered.permLoadFailed)
    assert.are.equal(2, pRecovered.permStats.lv)
    assert.are.equal(1, pRecovered.permStats.cnt)
    assert.are.equal(3, pRecovered.permRespawnCharmCount)
  end)

  it("load_perm 向后兼容读取旧持久化数据 permRespawnItemCount / respawnCharms，写盘统一产出 permRespawnCharmCount", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 710,
      perm_storage = {
        uLegacy1 = {
          version = 1,
          permStats = { lv = 1, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
          permRespawnItemCount = 4,
        },
        uLegacy2 = {
          version = 1,
          permStats = { lv = 0, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 },
          respawnCharms = 2,
        },
      },
    })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("uLegacy1", "L1")
    rt:on_player_join("uLegacy2", "L2")

    assert.are.equal(4, rt:get_player_snapshot("uLegacy1").permRespawnCharmCount)
    assert.are.equal(2, rt:get_player_snapshot("uLegacy2").permRespawnCharmCount)

    assert.is_true(rt:on_purchase_completed("uLegacy1", Config.GOODS_ID.RESPAWN_CHARM, 1, "tx_mig_1").ok)
    assert.are.equal(5, rt:get_player_snapshot("uLegacy1").permRespawnCharmCount)
    rt:on_player_leave("uLegacy1")

    local saved = host.ports.storage.load_perm("uLegacy1")
    assert.are.equal(5, saved.permRespawnCharmCount)
    assert.is_nil(saved.permRespawnItemCount)
    assert.is_nil(saved.respawnCharms)
  end)
end)

describe("blade100 client shop gray-out & Host CommodityService / DataStore wiring", function()
  local HudController = require("client.hud.api").HudController
  local HostTestEnv = require("tests.support.host_test_env")

  it("HudController 满档商城按钮置灰并拦截重复购买，拉起立即复活自动发 PauseRespawnTimer / CancelRespawnPause", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 707,
      perm_storage = {
        hero = {
          permStats = { lv = Config.MAX_PERM_STEPS, cnt = Config.MAX_PERM_STEPS - 1, spd = 0, len = 0, move = 0, hp = 0 },
          permRespawnCharmCount = 12,
        },
      },
    })
    local rt = Runtime.new(host.ports)

    local prompted = {}
    local hud = HudController.new({
      localUserId = "hero",
      on_command = function(cmd)
        if cmd.kind == "prompt_goods" then
          prompted[#prompted + 1] = cmd.goodsId
        elseif cmd.kind == "send_intent" then
          return rt:on_intent("hero", cmd.payload)
        end
      end,
    })

    local origSendUi = host.ports.net.send_ui
    host.ports.net.send_ui = function(uid, payload)
      origSendUi(uid, payload)
      if uid == "hero" then
        hud:on_state_message(payload)
      end
    end
    local origBroadcastFx = host.ports.net.broadcast_fx
    host.ports.net.broadcast_fx = function(events)
      origBroadcastFx(events)
      hud:on_fx_message({ events = events })
    end

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 19)
    CombatTestHelpers.gm_break_all_blades(rt, "hero")

    kill_by_pvp(host, rt, "killer", "hero")

    local function is_shop_item_disabled(goodsId)
      local rs = hud.signals.respawnState:now()
      local items = rs and rs.shopItems or {}
      for _, item in ipairs(items) do
        if item.goodsId == goodsId then
          return item.disabled == true
        end
      end
      return true
    end

    assert.is_true(is_shop_item_disabled(Config.GOODS_ID.PERM_LV))
    assert.is_true(is_shop_item_disabled(Config.GOODS_ID.RESPAWN_CHARM))
    assert.is_false(is_shop_item_disabled(Config.GOODS_ID.PERM_CNT))
    assert.is_false(is_shop_item_disabled(Config.GOODS_ID.COIN_RESPAWN))
    assert.is_false(is_shop_item_disabled(Config.GOODS_ID.KEEP_RESPAWN))

    local blockedLv, blockReason = hud:request_buy_shop_item(Config.GOODS_ID.PERM_LV)
    assert.is_false(blockedLv)
    assert.are.equal("capped", blockReason)
    assert.are.equal(0, #prompted)

    local blockedCharm, charmReason = hud:request_buy_shop_item(Config.GOODS_ID.RESPAWN_CHARM)
    assert.is_false(blockedCharm)
    assert.are.equal("capped", charmReason)
    assert.are.equal(0, #prompted)

    assert.is_true(hud:request_buy_shop_item(Config.GOODS_ID.PERM_CNT))
    assert.are.equal(Config.GOODS_ID.PERM_CNT, prompted[1])
    assert.is_true(rt:on_purchase_completed("hero", Config.GOODS_ID.PERM_CNT, 1, "tx_ui_cnt").ok)
    assert.is_true(is_shop_item_disabled(Config.GOODS_ID.PERM_CNT))

    assert.is_true(hud:request_paid_respawn(Config.RESPAWN_MODE.KEEP))
    assert.is_true(rt:get_player_snapshot("hero").respawnPaused)
    assert.is_true(hud.signals.respawnState:now().isPaused)
    assert.are.equal(Config.GOODS_ID.KEEP_RESPAWN, prompted[2])

    hud:cancel_paid_respawn()
    assert.is_false(rt:get_player_snapshot("hero").respawnPaused)
    assert.is_false(hud.signals.respawnState:now().isPaused)
  end)

  it("Host 接入 CommodityService.GoodsPurchaseCompleted、Blade100_Perm_v2 读写与 LoseClient/BindToClose 刷盘", function()
    local _, driver = HostTestEnv.create({
      permTable = {
        u1 = {
          version = 1,
          permStats = { lv = 1, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
          permRespawnCharmCount = 1,
        },
      },
    })

    local started = driver.start_host()
    local p1 = driver.add_player("u1", "u1")
    assert.are.equal("Blade100_Perm_v2", Config.PERM_STORE_NAME)
    assert.are.same({ Config.PERM_STORE_NAME }, driver.dataStoreNames)
    local p2 = driver.add_player("u2", "u2")
    local r1 = started.runtime:get_player_snapshot("u1")
    assert.are.equal(1, r1.stats.bladeLevel)
    assert.are.equal(1, r1.permRespawnCharmCount)
    local r2 = started.runtime:get_player_snapshot("u2")
    assert.are.equal(0, r2.stats.bladeLevel)
    assert.are.equal(Config.BASE_BLADE_DUR, r2.stats.bladeMaxDur)
    assert.are.equal(Config.BASE_BLADE_COUNT, r2.stats.bladeCount)
    assert.are.equal(Config.BASE_BLADE_SPEED_DEG, r2.stats.bladeSpeedDeg)
    assert.are.equal(Config.BASE_BLADE_LENGTH, r2.stats.bladeLength)
    assert.are.equal(Config.BASE_WALK_SPEED, r2.stats.walkSpeed)
    assert.are.equal(Config.BASE_MAX_HEALTH, r2.stats.maxHealth)

    driver.fire_goods_purchase(Config.GOODS_ID.PERM_HP, 1, p1)
    driver.fire_goods_purchase(Config.GOODS_ID.PERM_SPD, 2, p2)
    assert.are.equal(1, started.runtime:get_player_snapshot("u1").permStats.hp)
    assert.are.equal(2, started.runtime:get_player_snapshot("u2").permStats.spd)

    p1.LoseClient:Fire()
    assert.are.equal(1, #driver.storeSets)
    assert.are.equal("u1", driver.storeSets[1].key)
    assert.are.equal(1, driver.permTable.u1.permStats.lv)
    assert.are.equal(1, driver.permTable.u1.permStats.hp)

    driver.run_close_callbacks()
    assert.are.equal(2, #driver.storeSets)
    assert.are.equal("u2", driver.storeSets[2].key)
    assert.are.equal(2, driver.permTable.u2.permStats.spd)

    local origGetAsync = driver.permDataStore.GetAsync
    driver.permTable.uErr = {
      version = 1,
      permStats = { lv = 2, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
      permRespawnCharmCount = 2,
    }
    driver.permDataStore.GetAsync = function(ds, key)
      if key == "uErr" then
        error("DataStore GetAsync timeout")
      end
      return origGetAsync(ds, key)
    end
    local pErr = driver.add_player("uErr", "uErr")
    assert.is_true(started.runtime:get_player_snapshot("uErr").permLoadFailed)
    driver.fire_goods_purchase(Config.GOODS_ID.PERM_LEN, 1, pErr)
    assert.are.equal(0, started.runtime:get_player_snapshot("uErr").permStats.len)
    local setsBeforeErrLeave = #driver.storeSets
    pErr.LoseClient:Fire()
    driver.run_close_callbacks()
    assert.are.equal(setsBeforeErrLeave, #driver.storeSets)
    assert.are.equal(2, driver.permTable.uErr.permStats.lv)
    assert.are.equal(2, driver.permTable.uErr.permRespawnCharmCount)
  end)
end)

describe("Economy 独立纯效果指令与复活等待支付暂停单一所有权契约", function()
  local Economy = require("server.shop_rank.api").Economy

  it("Economy 仅消费 storage 窄子端口即可完成永久强化读写与批量刷盘 (#140)", function()
    local eco = Economy.new()
    local savedByUid = {
      u_narrow = {
        version = 1,
        permStats = { lv = 2, cnt = 1, len = 0, spd = 0, mov = 0, hp = 3 },
        permRespawnCharmCount = 1,
      },
    }
    local storagePort = setmetatable({
      load_perm = function(uid)
        return savedByUid[uid], true
      end,
      save_perm = function(uid, rec)
        savedByUid[uid] = rec
        return true, nil
      end,
    }, {
      __index = function(_, key)
        error("Economy 不得访问非 storage 子端口字段: " .. tostring(key))
      end,
    })

    local permStats, charms, dirty, loadOk = eco:load_player_perm(storagePort, "u_narrow")
    assert.is_true(loadOk)
    assert.is_false(dirty)
    assert.are.equal(2, permStats.lv)
    assert.are.equal(3, permStats.hp)
    assert.are.equal(1, charms)

    local player = {
      userId = "u_narrow",
      state = Config.PLAYER_STATE.ALIVE,
      permStats = permStats,
      permRespawnCharmCount = charms,
      permDirty = false,
      permLoadFailed = false,
      runStats = Stats.copy_stats(nil),
      stats = Stats.compute(permStats, nil, false),
      health = 500,
      blades = {},
    }
    local buyRes = eco:process_purchase(player, "u_narrow", Config.GOODS_ID.PERM_LV, 1, "tx_narrow_1", 10.0)
    assert.is_true(buyRes.ok)
    local ok, cnt = eco:flush_player(player, storagePort)
    assert.is_true(ok)
    assert.are.equal(1, cnt)
    assert.are.equal(3, savedByUid.u_narrow.permStats.lv)

    local buyRes2 = eco:process_purchase(player, "u_narrow", Config.GOODS_ID.RESPAWN_CHARM, 1, "tx_narrow_2", 11.0)
    assert.is_true(buyRes2.ok)
    local allRes = eco:flush_all({ u_narrow = player }, storagePort)
    assert.are.equal(1, allRes.savedCount)
    assert.are.equal(0, allRes.failedCount)
    assert.are.equal(2, savedByUid.u_narrow.permRespawnCharmCount)

    local failedPlayer = {
      userId = "u_fail_direct",
      permStats = Stats.copy_stats(nil),
      permRespawnCharmCount = 0,
      permDirty = true,
      permLoadFailed = true,
    }
    local flushOk, flushCount, flushErr = eco:flush_player(failedPlayer, storagePort)
    assert.is_false(flushOk)
    assert.are.equal(0, flushCount)
    assert.are.equal("perm_load_failed", flushErr)
  end)

  it("Economy 产出 keepRecovery 指令时不改动玩家与阵亡快照，确认与恢复均由生命周期提交后执行", function()
    local SessionLifecycle = require("server.app.session_lifecycle")
    local host = FakeHost.new()
    local eco = Economy.new()
    local snap = {
      deathId = "u_keep#1",
      runStats = Stats.copy_stats({ lv = 3, cnt = 1, spd = 1, len = 1, move = 1, hp = 1 }),
      heldItem = Config.HELD_ITEM.FLASHBANG,
      respawnMode = Config.RESPAWN_MODE.AUTO,
      autoRespawnAt = 10.0,
      keepRestored = false,
    }
    local player = {
      userId = "u_keep",
      state = Config.PLAYER_STATE.ALIVE,
      permStats = Stats.copy_stats(nil),
      permRespawnCharmCount = 0,
      permDirty = false,
      permLoadFailed = false,
      runStats = Stats.copy_stats(nil),
      heldItem = "",
      stats = Stats.compute(Stats.copy_stats(nil), nil, false),
      anchor = Geometry.create_anchor(10.0, 0.0, math.rad(Config.BASE_BLADE_SPEED_DEG)),
      health = Config.BASE_MAX_HEALTH,
      blades = { 20, 20, 20 },
      protectedEnd = 0.0,
      deathSnapshot = snap,
    }

    local now, txId = 11.0, "tx_keep_pure"
    local function purchase()
      eco:sync_shop_holds(player, now, { paymentGoodsId = Config.GOODS_ID.KEEP_RESPAWN })
      return eco:process_purchase(player, player.userId, Config.GOODS_ID.KEEP_RESPAWN, 1, txId, now)
    end
    local res, effects = purchase()
    assert.is_true(res.ok)
    assert.is_true(res.recovered)
    assert.is_true(effects.keepRecovery)
    assert.are.equal(txId, effects.confirmTxId)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, player.runStats)
    assert.are.equal("", player.heldItem)
    assert.are.equal(Config.BASE_MAX_HEALTH, player.health)
    assert.same({ 20, 20, 20 }, player.blades)
    assert.are.equal(0.0, player.protectedEnd)
    assert.is_false(snap.keepRestored)
    assert.are.equal(Config.RESPAWN_MODE.AUTO, snap.respawnMode)
    assert.is_nil(snap.keepRestoredAt)

    local retry, retryEffects = purchase()
    assert.is_true(retry.ok)
    assert.is_true(retryEffects.keepRecovery)
    assert.are.equal(txId, retryEffects.confirmTxId)

    local ctx = { economy = eco, _world = host.ports.world, _net = host.ports.net }
    assert.is_true(SessionLifecycle.apply_economy_effects(ctx, player, res, effects, now).ok)
    assert.is_true(snap.keepRestored)
    local duplicate, duplicateEffects = purchase()
    assert.are.equal("duplicate_transaction", duplicate.reason)
    assert.is_nil(duplicateEffects)
  end)
end)
