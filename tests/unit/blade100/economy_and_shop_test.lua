local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

local function kill_by_pvp(host, rt, killerId, victimId)
  local killer = rt:get_player(killerId)
  local victim = rt:get_player(victimId)
  assert.is_not_nil(killer)
  assert.is_not_nil(victim)

  local fightIdx = (victim.respawnCount or 0) % 10
  local fightX = -90.0 + fightIdx * 20.0
  local fightZ = ((victim.respawnCount or 0) % 2 == 0) and -40.0 or 40.0

  local guard = 0
  while victim.state == Config.PLAYER_STATE.ALIVE and guard < 600 do
    guard = guard + 1
    local now = host.ports.clock.now()
    local immuneEnd = math.max(
      killer.invulnerableEnd or 0.0,
      killer.protectedEnd or 0.0,
      victim.invulnerableEnd or 0.0,
      victim.protectedEnd or 0.0
    )
    if immuneEnd > now then
      host:set_player_position(killerId, -160.0, 2.0, 160.0)
      host:set_player_position(victimId, 160.0, 2.0, -160.0)
      host:tick_frames(rt, 1, 1 / 30)
    else
      local aliveSlot = nil
      for s = 0, killer.stats.bladeCount - 1 do
        if (killer.blades[s + 1] or 0) > 0 then
          aliveSlot = s
          break
        end
      end
      if aliveSlot == nil then
        host:set_player_position(killerId, -160.0, 2.0, 160.0)
        host:set_player_position(victimId, 160.0, 2.0, -160.0)
        host:tick_frames(rt, 1, 1 / 30)
      else
        local ang = Geometry.slot_angle(Geometry.base_angle(killer.anchor, now + 1 / 60), aliveSlot, killer.stats.bladeCount)
        host:set_player_position(killerId, fightX, 2.0, fightZ)
        host:set_player_position(victimId, fightX + 2.0 * math.cos(ang), 2.0, fightZ + 2.0 * math.sin(ang))
        host:tick_frames(rt, 1, 1 / 30)
        if victim.state == Config.PLAYER_STATE.ALIVE then
          host:set_player_position(victimId, 160.0, 2.0, -160.0)
          host:tick_frames(rt, 8, 1 / 30)
        end
      end
    end
  end
  assert.are.equal(Config.PLAYER_STATE.DEAD, victim.state)
end

describe("blade100 economy, permanent stats cap & death-wait shop (R-004, R-052)", function()
  it("永久属性 1~6 单项硬上限 19 档、满档服务端拒收、等待期购买于本次复活生效且受总硬上限约束", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 701 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("buyer", "B")
    local killer = rt:get_player("killer")
    local buyer = rt:get_player("buyer")
    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    end

    kill_by_pvp(host, rt, "killer", "buyer")
    assert.are.equal(Config.PLAYER_STATE.DEAD, buyer.state)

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
        assert.are.equal(step, buyer.permStats[entry.key])
      end

      local rOver = rt:on_purchase_completed("buyer", entry.goodsId, 1, "tx_over_" .. tostring(idx))
      assert.is_false(rOver.ok)
      assert.are.equal("perm_stat_capped", rOver.reason)
      assert.are.equal(Config.MAX_PERM_STEPS, buyer.permStats[entry.key])
    end

    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 240, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, buyer.state)
    assert.are.equal(Config.MAX_LEVEL, buyer.stats.bladeLevel)
    assert.are.equal(200, buyer.stats.bladeMaxDur)
    assert.are.equal(Config.MAX_BLADE_COUNT, buyer.stats.bladeCount)
    assert.are.equal(Config.MAX_BLADE_SPEED_DEG, buyer.stats.bladeSpeedDeg)
    assert.is_near(Config.MAX_BLADE_LENGTH, buyer.stats.bladeLength, 1e-9)
    assert.is_near(17.4, buyer.stats.walkSpeed, 1e-9)
    assert.are.equal(Config.MAX_HEALTH_CAP, buyer.stats.maxHealth)
    assert.are.equal(Config.MAX_HEALTH_CAP, buyer.health)

    for _ = 1, 5 do
      Stats.apply_upgrade(buyer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
      Stats.apply_upgrade(buyer, Config.UPGRADE_TYPE.BLADE_COUNT, host.ports.clock.now())
      Stats.apply_upgrade(buyer, Config.UPGRADE_TYPE.BLADE_SPEED, host.ports.clock.now())
      Stats.apply_upgrade(buyer, Config.UPGRADE_TYPE.BLADE_LENGTH, host.ports.clock.now())
      Stats.apply_upgrade(buyer, Config.UPGRADE_TYPE.WALK_SPEED, host.ports.clock.now())
      Stats.apply_upgrade(buyer, Config.UPGRADE_TYPE.MAX_HEALTH, host.ports.clock.now())
    end
    assert.are.equal(Config.MAX_LEVEL, buyer.stats.bladeLevel)
    assert.are.equal(Config.MAX_BLADE_COUNT, buyer.stats.bladeCount)
    assert.are.equal(Config.MAX_BLADE_SPEED_DEG, buyer.stats.bladeSpeedDeg)
    assert.is_near(Config.MAX_BLADE_LENGTH, buyer.stats.bladeLength, 1e-9)
    assert.is_near(17.4, buyer.stats.walkSpeed, 1e-9)
    assert.are.equal(Config.MAX_HEALTH_CAP, buyer.stats.maxHealth)
  end)

  it("减复活道具上限 12 个、超限服务端拒收，等待期间购买立减当前倒计时 5s 并最低钳制 0.5s", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 702 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("buyer", "B")
    local killer = rt:get_player("killer")
    local buyer = rt:get_player("buyer")
    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    end

    kill_by_pvp(host, rt, "killer", "buyer")
    assert.is_near(8.0, buyer.respawnRemain, 1e-9)

    local r1 = rt:on_purchase_completed("buyer", Config.GOODS_ID.RESPAWN_CHARM, 1, "charm_1")
    assert.is_true(r1.ok)
    assert.are.equal(1, buyer.permRespawnCharmCount)
    assert.is_near(3.0, buyer.respawnRemain, 1e-6)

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
    assert.are.equal(1, lastRespawnMsg.permRespawnCharmCount)

    local r2 = rt:on_purchase_completed("buyer", Config.GOODS_ID.RESPAWN_CHARM, 1, "charm_2")
    assert.is_true(r2.ok)
    assert.are.equal(2, buyer.permRespawnCharmCount)
    assert.are.equal(Config.PLAYER_STATE.DEAD, buyer.state)
    assert.is_near(0.5, buyer.respawnRemain, 1e-6)

    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 9, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, buyer.state)
    assert.is_near(0.2, buyer.respawnRemain, 1e-6)

    local r3 = rt:on_purchase_completed("buyer", Config.GOODS_ID.RESPAWN_CHARM, 1, "charm_3")
    assert.is_true(r3.ok)
    assert.are.equal(3, buyer.permRespawnCharmCount)
    assert.is_near(0.2, buyer.respawnRemain, 1e-6)

    host:tick_frames(rt, 6, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, buyer.state)

    for i = 4, Config.MAX_RESPAWN_CHARMS do
      local okRes = rt:on_purchase_completed("buyer", Config.GOODS_ID.RESPAWN_CHARM, 1, "charm_" .. tostring(i))
      assert.is_true(okRes.ok)
      assert.are.equal(i, buyer.permRespawnCharmCount)
    end

    local overCap = rt:on_purchase_completed("buyer", Config.GOODS_ID.RESPAWN_CHARM, 1, "charm_13")
    assert.is_false(overCap.ok)
    assert.are.equal("respawn_charm_capped", overCap.reason)
    assert.are.equal(Config.MAX_RESPAWN_CHARMS, buyer.permRespawnCharmCount)
  end)
end)

describe("blade100 paid respawn authority, settlement diff & idempotency (R-051, R-052)", function()
  it("拒绝客户端伪造购买意图；乐园币复活清局内保永久；金豆保级保留全属性与持有道具并防交易重复发奖", function()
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
    local killer = rt:get_player("killer")
    local hero = rt:get_player("hero")
    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    end

    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_COUNT, host.ports.clock.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.MAX_HEALTH, host.ports.clock.now())
    Stats.apply_held_item(hero, Config.HELD_ITEM.SNOWBALL)
    kill_by_pvp(host, rt, "killer", "hero")
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)

    local forged1 = rt:on_intent("hero", { kind = "PurchaseCompleted", goodsId = Config.GOODS_ID.KEEP_RESPAWN })
    assert.is_false(forged1.handled)
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)
    local forged2 = rt:on_intent("hero", { kind = "KeepRespawn" })
    assert.is_false(forged2.handled)
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)

    local permBuy = rt:on_purchase_completed("hero", Config.GOODS_ID.PERM_CNT, 1, "tx_perm_cnt_1")
    assert.is_true(permBuy.ok)
    local permDup = rt:on_purchase_completed("hero", Config.GOODS_ID.PERM_CNT, 1, "tx_perm_cnt_1")
    assert.is_false(permDup.ok)
    assert.is_true(permDup.duplicate)
    assert.are.equal(1, hero.permStats.cnt)

    local coinRes = rt:on_purchase_completed("hero", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_coin_1")
    local coinTime = host.ports.clock.now()
    assert.is_true(coinRes.ok)
    assert.are.equal(Config.RESPAWN_MODE.COIN, coinRes.mode)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.are.equal(1, hero.respawnCount)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, hero.runStats)
    assert.are.equal("", hero.heldItem)
    assert.same({ lv = 1, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 }, hero.permStats)
    assert.are.equal(2, hero.stats.bladeLevel)
    assert.are.equal(3, hero.stats.bladeCount)
    assert.are.equal(Config.BASE_MAX_HEALTH, hero.health)
    assert.same({ 20, 20, 20 }, hero.blades)
    assert.is_near(coinTime + 5.0, hero.protectedEnd, 1e-6)
    assert.are.equal(0.0, hero.invulnerableEnd)

    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_COUNT, host.ports.clock.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_SPEED, host.ports.clock.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LENGTH, host.ports.clock.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.WALK_SPEED, host.ports.clock.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.MAX_HEALTH, host.ports.clock.now())
    Stats.apply_held_item(hero, Config.HELD_ITEM.FLASHBANG)
    kill_by_pvp(host, rt, "killer", "hero")
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)

    local coinReplay = rt:on_purchase_completed("hero", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_coin_1")
    assert.is_false(coinReplay.ok)
    assert.is_true(coinReplay.duplicate)
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)

    assert.is_true(rt:on_purchase_completed("hero", Config.GOODS_ID.PERM_LV, 1, "tx_perm_lv_2").ok)
    local keepRes = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_1")
    local keepTime = host.ports.clock.now()
    assert.is_true(keepRes.ok)
    assert.are.equal(Config.RESPAWN_MODE.KEEP, keepRes.mode)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.are.equal(2, hero.respawnCount)
    assert.are.equal(5, hero.stats.bladeLevel)
    assert.are.equal(50, hero.stats.bladeMaxDur)
    assert.are.equal(4, hero.stats.bladeCount)
    assert.are.equal(90, hero.stats.bladeSpeedDeg)
    assert.is_near(3.0, hero.stats.bladeLength, 1e-9)
    assert.is_near(6.6, hero.stats.walkSpeed, 1e-9)
    assert.are.equal(600, hero.stats.maxHealth)
    assert.are.equal(600, hero.health)
    assert.same({ 50, 50, 50, 50 }, hero.blades)
    assert.are.equal(Config.HELD_ITEM.FLASHBANG, hero.heldItem)
    assert.is_near(keepTime + 5.0, hero.protectedEnd, 1e-6)
    assert.are.equal(0.0, hero.invulnerableEnd)

    local keepDupTx = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_1")
    assert.is_false(keepDupTx.ok)
    assert.is_true(keepDupTx.duplicate)
    local keepDupNoTx = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1)
    assert.is_false(keepDupNoTx.ok)
    assert.are.equal(2, hero.respawnCount)
  end)
end)

describe("blade100 payment pause lock & 3s death snapshot race guard (R-052)", function()
  it("拉起支付触发最长 15s 倒计时暂停锁；支持主动取消解锁与 15s 超时自动恢复倒计时", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 704 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    local killer = rt:get_player("killer")
    local hero = rt:get_player("hero")
    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    end

    local alivePause = rt:on_intent("hero", { kind = "PauseRespawnTimer" })
    assert.is_true(alivePause.handled)
    assert.is_false(alivePause.ok)
    assert.are.equal("not_dead", alivePause.reason)

    kill_by_pvp(host, rt, "killer", "hero")
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)

    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 225, 1 / 30)
    assert.is_near(0.5, hero.respawnRemain, 1e-6)

    local pauseRes = rt:on_intent("hero", {
      kind = "PauseRespawnTimer",
      goodsId = Config.GOODS_ID.KEEP_RESPAWN,
      duration = 30.0,
    })
    assert.is_true(pauseRes.handled)
    assert.is_true(pauseRes.ok)
    assert.is_true(hero.respawnPaused)
    assert.is_near(15.0, pauseRes.pauseRemain, 1e-6)

    host:tick_frames(rt, 300, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)
    assert.is_true(hero.respawnPaused)
    assert.is_near(0.5, hero.respawnRemain, 1e-6)

    local cancelRes = rt:on_intent("hero", { kind = "CancelRespawnPause" })
    assert.is_true(cancelRes.handled)
    assert.is_true(cancelRes.ok)
    assert.is_false(hero.respawnPaused)

    host:tick_frames(rt, 14, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.are.equal(1, hero.respawnCount)

    kill_by_pvp(host, rt, "killer", "hero")
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 285, 1 / 30)
    assert.is_near(0.5, hero.respawnRemain, 1e-6)

    local p2 = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.COIN_RESPAWN })
    assert.is_true(p2.ok)

    host:tick_frames(rt, 449, 1 / 30)
    assert.is_true(hero.respawnPaused)
    assert.is_near(0.5, hero.respawnRemain, 1e-6)

    host:tick_frames(rt, 1, 1 / 30)
    assert.is_false(hero.respawnPaused)
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)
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
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.are.equal(2, hero.respawnCount)
  end)

  it("极端延迟下自动复活先触发时，3s 内收到金豆保级回调按死亡快照完整补恢复且不重计复活次数；超时 3s 拒绝", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 705 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    rt:on_player_join("late", "Late")
    local killer = rt:get_player("killer")
    local hero = rt:get_player("hero")
    local late = rt:get_player("late")
    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    end

    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_COUNT, host.ports.clock.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_SPEED, host.ports.clock.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LENGTH, host.ports.clock.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.MAX_HEALTH, host.ports.clock.now())
    Stats.apply_held_item(hero, Config.HELD_ITEM.FLASHBANG)

    host:set_player_position("late", -180.0, 2.0, -180.0)
    kill_by_pvp(host, rt, "killer", "hero")

    assert.is_true(rt:on_purchase_completed("hero", Config.GOODS_ID.PERM_LV, 1, "tx_perm_race").ok)

    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 240, 1 / 30)
    local autoAt = host.ports.clock.now()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.are.equal(1, hero.respawnCount)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, hero.runStats)
    assert.are.equal("", hero.heldItem)
    assert.are.equal(2, hero.stats.bladeLevel)

    host:tick_frames(rt, 75, 1 / 30)
    local recoverTime = host.ports.clock.now()
    assert.is_near(2.5, recoverTime - autoAt, 0.05)

    local thetaBefore = Geometry.base_angle(hero.anchor, recoverTime)
    local recRes = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_race")
    assert.is_true(recRes.ok)
    assert.is_true(recRes.recovered)
    assert.are.equal(Config.RESPAWN_MODE.KEEP, recRes.mode)

    assert.are.equal(1, hero.respawnCount)
    assert.are.equal(5, hero.stats.bladeLevel)
    assert.are.equal(50, hero.stats.bladeMaxDur)
    assert.are.equal(3, hero.stats.bladeCount)
    assert.are.equal(90, hero.stats.bladeSpeedDeg)
    assert.is_near(3.0, hero.stats.bladeLength, 1e-9)
    assert.are.equal(600, hero.stats.maxHealth)
    assert.are.equal(600, hero.health)
    assert.same({ 50, 50, 50 }, hero.blades)
    assert.are.equal(Config.HELD_ITEM.FLASHBANG, hero.heldItem)
    assert.is_near(thetaBefore, Geometry.base_angle(hero.anchor, recoverTime), 1e-6)
    assert.is_near(recoverTime + 5.0, hero.protectedEnd, 1e-6)
    assert.are.equal(0.0, hero.invulnerableEnd)

    local charH = host:get_character("hero")
    assert.are.equal(5, charH.attrs.B_Level)
    assert.are.equal(7, charH.attrs.B_Mask)
    assert.are.equal(Config.HELD_ITEM.FLASHBANG, charH.attrs.B_HeldItem)
    assert.are.equal(600, charH.controller.health)

    local replayNoTx = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1)
    assert.is_false(replayNoTx.ok)
    assert.are.equal("already_restored", replayNoTx.reason)

    Stats.apply_upgrade(late, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    Stats.apply_held_item(late, Config.HELD_ITEM.POTION)
    host:set_player_position("hero", -180.0, 2.0, -180.0)
    kill_by_pvp(host, rt, "killer", "late")
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 240, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, late.state)
    host:tick_frames(rt, 93, 1 / 30)

    local lateExpired = rt:on_purchase_completed("late", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_late")
    assert.is_false(lateExpired.ok)
    assert.are.equal("grace_window_expired", lateExpired.reason)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, late.runStats)
    assert.are.equal("", late.heldItem)
  end)

  it("宽限期内拾取护盾或身中控制后再触发金豆保级快照恢复时，必须清零无敌与控制、授予 5s 保护且移速恢复正常", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 706 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    local killer = rt:get_player("killer")
    local hero = rt:get_player("hero")
    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    end
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.WALK_SPEED, host.ports.clock.now())

    kill_by_pvp(host, rt, "killer", "hero")
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 240, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)

    host:tick_frames(rt, 30, 1 / 30)
    local tBefore = host.ports.clock.now()
    Stats.apply_invulnerable_state(hero, Config.INVULNERABLE_SHIELD_DURATION, tBefore)
    hero.stunEnd = tBefore + 2.5
    hero.slowEnd = tBefore + 8.0
    hero.speedBoostEnd = tBefore + 8.0
    hero.stats = Stats.compute(hero.permStats, hero.runStats, true, hero.isRedName, false)
    assert.is_true(hero.invulnerableEnd > tBefore)
    assert.is_true(hero.stats.walkSpeed < Config.BASE_WALK_SPEED)

    local recRes = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_clear_status")
    assert.is_true(recRes.ok)
    assert.is_true(recRes.recovered)

    local recoverTime = host.ports.clock.now()
    assert.are.equal(0.0, hero.invulnerableEnd)
    assert.are.equal(0.0, hero.stunEnd)
    assert.are.equal(0.0, hero.slowEnd)
    assert.are.equal(0.0, hero.speedBoostEnd)
    assert.is_true(hero.protectedEnd >= recoverTime + Config.SPAWN_PROTECTED_DURATION - 1e-6)

    local expectedWalkSpeed = Stats.compute(hero.permStats, hero.runStats, false, hero.isRedName).walkSpeed
    assert.is_near(expectedWalkSpeed, hero.stats.walkSpeed, 1e-9)

    local charH = host:get_character("hero")
    assert.are.equal(0.0, charH.attrs.B_InvulnerableEnd)
    assert.are.equal(0.0, charH.attrs.B_StunEnd)
    assert.are.equal(0.0, charH.attrs.B_SlowEnd)
    assert.is_true(charH.attrs.B_ProtectedEnd >= recoverTime + Config.SPAWN_PROTECTED_DURATION - 1e-6)
    assert.is_near(expectedWalkSpeed, charH.controller.walkSpeed, 1e-9)
  end)

  it("同一次死亡周期内重复发送 PauseRespawnTimer 不得延长既有 pauseEnd，且超时或取消耗尽预算后不可无限重锁 (R-052)", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 709 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    local killer = rt:get_player("killer")
    local hero = rt:get_player("hero")
    for _ = 1, 19 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    end
    for i = 1, hero.stats.bladeCount do
      hero.blades[i] = 0
    end

    kill_by_pvp(host, rt, "killer", "hero")
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 210, 1 / 30)
    assert.is_near(1.0, hero.respawnRemain, 1e-6)

    local firstPause = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.KEEP_RESPAWN })
    assert.is_true(firstPause.ok)
    local initialPauseEnd = hero.respawnPauseEnd
    assert.is_near(host.ports.clock.now() + 15.0, initialPauseEnd, 1e-6)

    host:tick_frames(rt, 300, 1 / 30)
    assert.is_true(hero.respawnPaused)
    local repeatWhilePaused = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.COIN_RESPAWN, duration = 15.0 })
    assert.is_false(repeatWhilePaused.ok)
    assert.are.equal("already_paused", repeatWhilePaused.reason)
    assert.is_true(hero.respawnPaused)
    assert.is_near(initialPauseEnd, hero.respawnPauseEnd, 1e-6)

    host:tick_frames(rt, 150, 1 / 30)
    assert.is_false(hero.respawnPaused)
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)

    local afterTimeout = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.KEEP_RESPAWN })
    assert.is_false(afterTimeout.ok)
    assert.are.equal("pause_lock_exhausted", afterTimeout.reason)
    assert.is_false(hero.respawnPaused)

    host:tick_frames(rt, 30, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    kill_by_pvp(host, rt, "killer", "hero")
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 270, 1 / 30)

    local p2First = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.KEEP_RESPAWN })
    assert.is_true(p2First.ok)
    host:tick_frames(rt, 420, 1 / 30)
    assert.is_true(rt:on_intent("hero", { kind = "CancelRespawnPause" }).ok)
    assert.is_false(hero.respawnPaused)

    local p2Second = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.COIN_RESPAWN, duration = 15.0 })
    assert.is_true(p2Second.ok)
    assert.is_true(p2Second.pauseRemain <= 1.0 + 1e-5)

    host:tick_frames(rt, 30, 1 / 30)
    assert.is_false(hero.respawnPaused)
    local p2Exhausted = rt:on_intent("hero", { kind = "PauseRespawnTimer" })
    assert.is_false(p2Exhausted.ok)
    assert.are.equal("pause_lock_exhausted", p2Exhausted.reason)
  end)
end)

describe("blade100 permanent stats persistence, dirty tracking & BindToClose flush (R-053)", function()
  it("入房读取、无购买离房不写库、购买标脏后离房写库且重进保留；BindToClose 全量刷盘与失败重试保底", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 706 })
    local rt = Runtime.new(host.ports)
    host.ports.platform.bind_to_close(function()
      rt:on_close()
    end)

    rt:on_player_join("uA", "A")
    assert.is_false(rt:get_player("uA").permDirty)
    rt:on_player_leave("uA")
    assert.are.equal(0, #host:get_perm_save_calls())

    rt:on_player_join("uB", "B")
    local pB = rt:get_player("uB")
    assert.is_true(rt:on_purchase_completed("uB", Config.GOODS_ID.PERM_LV, 1, "tx_b1").ok)
    assert.is_true(rt:on_purchase_completed("uB", Config.GOODS_ID.RESPAWN_CHARM, 2, "tx_b2").ok)
    assert.is_true(pB.permDirty)
    assert.are.equal(0, #host:get_perm_save_calls())

    rt:on_player_leave("uB")
    assert.are.equal(1, #host:get_perm_save_calls())
    assert.are.equal("uB", host:get_perm_save_calls()[1].userId)
    assert.is_false(pB.permDirty)

    local rt2 = Runtime.new(host.ports)
    rt2:on_player_join("uB", "B")
    local pB2 = rt2:get_player("uB")
    assert.are.equal(1, pB2.permStats.lv)
    assert.are.equal(2, pB2.permStats.lv + 1)
    assert.are.equal(2, pB2.stats.bladeLevel)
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
    assert.is_nil(rt:get_player("uD"))

    host:set_save_perm_handler(nil)
    local beforeCloseWrites = #host:get_perm_save_calls()
    host:trigger_close()
    assert.are.equal(beforeCloseWrites + 2, #host:get_perm_save_calls())
    assert.are.equal(2, host.ports.storage.load_perm("uC").permStats.hp)
    assert.are.equal(1, host.ports.storage.load_perm("uD").permStats.cnt)
    assert.is_false(rt:get_player("uC").permDirty)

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

    local pFail = rt:get_player("uFail")
    local pNew = rt:get_player("uNew")
    assert.is_true(pFail.permLoadFailed)
    assert.is_false(pNew.permLoadFailed)

    local buyHp = rt:on_purchase_completed("uFail", Config.GOODS_ID.PERM_HP, 1, "tx_fail_hp")
    assert.is_false(buyHp.ok)
    assert.are.equal("perm_load_failed", buyHp.reason)
    assert.are.equal(0, pFail.permStats.hp)
    assert.is_false(pFail.permDirty)

    local buyCharm = rt:on_purchase_completed("uFail", Config.GOODS_ID.RESPAWN_CHARM, 1, "tx_fail_charm")
    assert.is_false(buyCharm.ok)
    assert.are.equal("perm_load_failed", buyCharm.reason)

    local flushOk, flushCount, flushErr = rt.economy:flush_player(pFail, host.ports.storage)
    assert.is_false(flushOk)
    assert.are.equal(0, flushCount)
    assert.are.equal("perm_load_failed", flushErr)

    rt:on_player_leave("uFail")
    assert.are.equal(0, #host:get_perm_save_calls())

    assert.is_true(rt:on_purchase_completed("uNew", Config.GOODS_ID.PERM_LV, 1, "tx_new_lv").ok)
    host:trigger_close()
    assert.are.equal(1, #host:get_perm_save_calls())
    assert.are.equal("uNew", host:get_perm_save_calls()[1].userId)

    host:set_load_perm_handler(nil)
    local rt2 = Runtime.new(host.ports)
    rt2:on_player_join("uFail", "FailUser")
    local pRecovered = rt2:get_player("uFail")
    assert.is_false(pRecovered.permLoadFailed)
    assert.are.equal(2, pRecovered.permStats.lv)
    assert.are.equal(1, pRecovered.permStats.cnt)
    assert.are.equal(3, pRecovered.permRespawnCharmCount)
  end)

  it("load_perm 向后兼容读取旧存档 permRespawnItemCount / respawnCharms，写盘统一产出 permRespawnCharmCount", function()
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

    local p1 = rt:get_player("uLegacy1")
    local p2 = rt:get_player("uLegacy2")
    assert.are.equal(4, p1.permRespawnCharmCount)
    assert.are.equal(2, p2.permRespawnCharmCount)

    assert.is_true(rt:on_purchase_completed("uLegacy1", Config.GOODS_ID.RESPAWN_CHARM, 1, "tx_mig_1").ok)
    assert.are.equal(5, p1.permRespawnCharmCount)
    rt:on_player_leave("uLegacy1")

    local saved = host.ports.storage.load_perm("uLegacy1")
    assert.are.equal(5, saved.permRespawnCharmCount)
    assert.is_nil(saved.permRespawnItemCount)
    assert.is_nil(saved.respawnCharms)
  end)
end)

describe("blade100 client shop gray-out & SeHost CommodityService / DataStore wiring", function()
  local HudController = require("client.hud.api").HudController
  local SeHostTestEnv = require("tests.support.se_host_test_env")

  it("HudController 满档商城按钮置灰并拦截重复购买，拉起付费复活自动发 PauseRespawnTimer / CancelRespawnPause", function()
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
    local killer = rt:get_player("killer")
    local hero = rt:get_player("hero")
    for _ = 1, 19 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    end
    for i = 1, hero.stats.bladeCount do
      hero.blades[i] = 0
    end

    kill_by_pvp(host, rt, "killer", "hero")

    local function is_shop_item_disabled(goodsId)
      local items = hud:get_snapshot().shopItems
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
    assert.is_true(hero.respawnPaused)
    assert.is_true(hud:get_snapshot().respawnState.isPaused)
    assert.are.equal(Config.GOODS_ID.KEEP_RESPAWN, prompted[2])

    hud:cancel_paid_respawn()
    assert.is_false(hero.respawnPaused)
    assert.is_false(hud:get_snapshot().respawnState.isPaused)
  end)

  it("SeHost 接入 CommodityService.GoodsPurchaseCompleted、Blade100_Perm_v1 读写与 LoseClient/BindToClose 刷盘", function()
    local _, driver = SeHostTestEnv.create({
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
    assert.are.same({ "Blade100_Perm_v1" }, driver.dataStoreNames)
    local p2 = driver.add_player("u2", "u2")
    local r1 = started.runtime:get_player("u1")
    assert.are.equal(2, r1.stats.bladeLevel)
    assert.are.equal(1, r1.permRespawnCharmCount)

    driver.fire_goods_purchase(Config.GOODS_ID.PERM_HP, 1, p1)
    driver.fire_goods_purchase(Config.GOODS_ID.PERM_SPD, 2, p2)
    assert.are.equal(1, r1.permStats.hp)
    assert.are.equal(2, started.runtime:get_player("u2").permStats.spd)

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
    local rErr = started.runtime:get_player("uErr")
    assert.is_true(rErr.permLoadFailed)
    driver.fire_goods_purchase(Config.GOODS_ID.PERM_LEN, 1, pErr)
    assert.are.equal(0, rErr.permStats.len)
    local setsBeforeErrLeave = #driver.storeSets
    pErr.LoseClient:Fire()
    driver.run_close_callbacks()
    assert.are.equal(setsBeforeErrLeave, #driver.storeSets)
    assert.are.equal(2, driver.permTable.uErr.permStats.lv)
    assert.are.equal(2, driver.permTable.uErr.permRespawnCharmCount)
  end)
end)

describe("Economy 独立纯效果指令与复活暂停锁单一所有权契约", function()
  local Economy = require("server.shop_rank.api").Economy

  it("零 runtime 依赖：pause / cancel / step_respawn_pause 与 process_purchase 仅返回纯效果指令", function()
    local eco = Economy.new()
    local player = {
      userId = "solo_1",
      state = Config.PLAYER_STATE.DEAD,
      permStats = Stats.copy_stats(nil),
      permRespawnCharmCount = 0,
      permDirty = false,
      permLoadFailed = false,
      runStats = Stats.copy_stats(nil),
      stats = Stats.compute(nil, nil, false),
      health = 0,
      blades = {},
      respawnRemain = 6.0,
      respawnCount = 0,
    }

    Economy.init_respawn_pause(player)
    assert.is_false(player.respawnPaused)
    assert.are.equal(Config.RESPAWN_PAUSE_MAX_SECONDS, player.respawnPauseBudget)

    local pRes, pEff = eco:pause_respawn_timer(player, 100.0, {
      goodsId = Config.GOODS_ID.KEEP_RESPAWN,
      prompt = true,
      duration = 10.0,
    })
    assert.is_true(pRes.ok)
    assert.is_true(pEff.sendRespawnState)
    assert.are.equal("solo_1", pEff.promptGoods.userId)
    assert.are.equal(Config.GOODS_ID.KEEP_RESPAWN, pEff.promptGoods.goodsId)

    local midStep = eco:step_respawn_pause(player, 105.0)
    assert.is_true(midStep.paused)
    assert.is_false(midStep.expired)

    local expStep = eco:step_respawn_pause(player, 110.0)
    assert.is_false(expStep.paused)
    assert.is_true(expStep.expired)
    assert.is_true(expStep.sendRespawnState)
    assert.is_true(player.respawnPauseExhausted)

    local buyRes, buyEff = eco:process_purchase(player, "solo_1", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_pure_1", 111.0)
    assert.is_true(buyRes.ok)
    assert.is_not_nil(buyEff.respawn)
    assert.are.equal(Config.RESPAWN_MODE.KEEP, buyEff.respawn.mode)
    assert.is_true(buyEff.respawn.restoreSnapshot)
    eco:confirm_transaction("tx_pure_1")
    local dupRes = eco:process_purchase(player, "solo_1", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_pure_1", 112.0)
    assert.is_false(dupRes.ok)
    assert.is_true(dupRes.duplicate)
  end)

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
  end)
end)
