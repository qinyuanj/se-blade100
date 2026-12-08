local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

-- 通过真实 30Hz PvP 碰撞将目标玩家击杀至 Dead 状态
local function kill_by_pvp(host, rt, killerId, victimId)
  local killer = rt:get_player(killerId)
  local victim = rt:get_player(victimId)
  assert.is_not_nil(killer)
  assert.is_not_nil(victim)

  -- 每次击杀按受害者复活次数轮换干净的决斗坐标，避免踩到上一轮击杀爆出的世界掉落物；并选取存活刀槽瞄准
  local fightIdx = (victim.respawnCount or 0) % 10
  local fightX = -90.0 + fightIdx * 20.0
  local fightZ = ((victim.respawnCount or 0) % 2 == 0) and -40.0 or 40.0

  local guard = 0
  while victim.state == Config.PLAYER_STATE.ALIVE and guard < 600 do
    guard = guard + 1
    local now = host.now()
    local shieldEnd = math.max(killer.shieldEnd or 0.0, victim.shieldEnd or 0.0)
    if shieldEnd > now then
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
  it("永久属性 1~6 单项硬上限 +2 档、满档服务端拒收、等待期购买于本次复活生效且受总硬上限约束", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 701 })
    local rt = Runtime.new(host)

    rt:on_player_join("killer", "K")
    rt:on_player_join("buyer", "B")
    local killer = rt:get_player("killer")
    local buyer = rt:get_player("buyer")
    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end

    kill_by_pvp(host, rt, "killer", "buyer")
    assert.are.equal(Config.PLAYER_STATE.DEAD, buyer.state)

    -- 死亡等待期依次购买 1~6 永久属性（以 perm_lv、perm_hp、perm_move 代表并验证全 6 项上限）
    local permGoods = {
      { goodsId = Config.GOODS_ID.PERM_LV, key = "lv" },
      { goodsId = Config.GOODS_ID.PERM_CNT, key = "cnt" },
      { goodsId = Config.GOODS_ID.PERM_SPD, key = "spd" },
      { goodsId = Config.GOODS_ID.PERM_LEN, key = "len" },
      { goodsId = Config.GOODS_ID.PERM_MOVE, key = "move" },
      { goodsId = Config.GOODS_ID.PERM_HP, key = "hp" },
    }

    for idx, entry in ipairs(permGoods) do
      local r1 = rt:on_purchase_completed("buyer", entry.goodsId, 1, "tx_1_" .. tostring(idx))
      assert.is_true(r1.ok)
      assert.are.equal(1, buyer.permStats[entry.key])

      local r2 = rt:on_purchase_completed("buyer", entry.goodsId, 1, "tx_2_" .. tostring(idx))
      assert.is_true(r2.ok)
      assert.are.equal(2, buyer.permStats[entry.key])

      -- 第 3 次超出 +2 档上限，服务端必须拒收
      local r3 = rt:on_purchase_completed("buyer", entry.goodsId, 1, "tx_3_" .. tostring(idx))
      assert.is_false(r3.ok)
      assert.are.equal("perm_stat_capped", r3.reason)
      assert.are.equal(2, buyer.permStats[entry.key])
    end

    -- 推进满 8s 自动复活：等待期购买的 6 项永久属性必须在本次复活出生即刻生效
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 240, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, buyer.state)
    assert.are.equal(3, buyer.stats.bladeLevel)       -- 1 + 2 = Lv3
    assert.are.equal(30, buyer.stats.bladeMaxDur)
    assert.are.equal(5, buyer.stats.bladeCount)        -- 3 + 2 = 5
    assert.are.equal(130, buyer.stats.bladeSpeedDeg)   -- 90 + 2*20 = 130
    assert.is_near(4.0, buyer.stats.bladeLength, 1e-9) -- 3 + 2*0.5 = 4.0m
    assert.is_near(7.2, buyer.stats.walkSpeed, 1e-9)   -- 6 * 1.20 = 7.2
    assert.are.equal(160, buyer.stats.maxHealth)       -- 100 * 1.60 = 160
    assert.are.equal(160, buyer.health)

    -- 叠加局内升级仍受总硬上限约束（Lv10 / 10刀 / 270°/s / 7.5m / 11.4m/s / 400HP）
    for _ = 1, 10 do
      Stats.apply_upgrade(buyer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
      Stats.apply_upgrade(buyer, Config.UPGRADE_TYPE.BLADE_COUNT, host.now())
      Stats.apply_upgrade(buyer, Config.UPGRADE_TYPE.BLADE_SPEED, host.now())
      Stats.apply_upgrade(buyer, Config.UPGRADE_TYPE.BLADE_LENGTH, host.now())
      Stats.apply_upgrade(buyer, Config.UPGRADE_TYPE.WALK_SPEED, host.now())
      Stats.apply_upgrade(buyer, Config.UPGRADE_TYPE.MAX_HEALTH, host.now())
    end
    assert.are.equal(10, buyer.stats.bladeLevel)
    assert.are.equal(10, buyer.stats.bladeCount)
    assert.are.equal(270, buyer.stats.bladeSpeedDeg)
    assert.is_near(7.5, buyer.stats.bladeLength, 1e-9)
    assert.is_near(11.4, buyer.stats.walkSpeed, 1e-9)
    assert.are.equal(400, buyer.stats.maxHealth)
  end)

  it("减复活道具上限 12 个、超限服务端拒收，等待期间购买立减当前倒计时 5s 并最低钳制 0.5s", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 702 })
    local rt = Runtime.new(host)

    rt:on_player_join("killer", "K")
    rt:on_player_join("buyer", "B")
    local killer = rt:get_player("killer")
    local buyer = rt:get_player("buyer")
    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end

    kill_by_pvp(host, rt, "killer", "buyer")
    assert.is_near(8.0, buyer.respawnRemain, 1e-9)

    -- 第 1 个减复活道具：8.0s -> 3.0s
    local r1 = rt:on_purchase_completed("buyer", Config.GOODS_ID.RESPAWN_CHARM, 1, "charm_1")
    assert.is_true(r1.ok)
    assert.are.equal(1, buyer.permRespawnCharmCount)
    assert.is_near(3.0, buyer.respawnRemain, 1e-6)

    -- 校验最后一条 respawn_state 已即时同步至 3.0s / permRespawnCharmCount=1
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

    -- 第 2 个减复活道具：3.0s - 5.0s -> 最低钳制至 0.5s，不立即自动复活
    local r2 = rt:on_purchase_completed("buyer", Config.GOODS_ID.RESPAWN_CHARM, 1, "charm_2")
    assert.is_true(r2.ok)
    assert.are.equal(2, buyer.permRespawnCharmCount)
    assert.are.equal(Config.PLAYER_STATE.DEAD, buyer.state)
    assert.is_near(0.5, buyer.respawnRemain, 1e-6)

    -- 推进 0.3s（9 帧）至 0.2s，再买第 3 个减复活道具不得把 0.2s 拉长回 0.5s
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 9, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, buyer.state)
    assert.is_near(0.2, buyer.respawnRemain, 1e-6)

    local r3 = rt:on_purchase_completed("buyer", Config.GOODS_ID.RESPAWN_CHARM, 1, "charm_3")
    assert.is_true(r3.ok)
    assert.are.equal(3, buyer.permRespawnCharmCount)
    assert.is_near(0.2, buyer.respawnRemain, 1e-6)

    -- 再推进 6 帧（0.2s）触发自动复活
    host:tick_frames(rt, 6, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, buyer.state)

    -- 继续购买至 12 个上限；第 13 个必须被服务端拒收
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
    local rt = Runtime.new(host)

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    local killer = rt:get_player("killer")
    local hero = rt:get_player("hero")
    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end

    -- 积累局内属性与持有道具后死亡
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_COUNT, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.MAX_HEALTH, host.now())
    Stats.apply_held_item(hero, Config.HELD_ITEM.SNOWBALL)
    kill_by_pvp(host, rt, "killer", "hero")
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)

    -- 1. 客户端伪造购买意图绝不能生效
    local forged1 = rt:on_intent("hero", { kind = "PurchaseCompleted", goodsId = Config.GOODS_ID.KEEP_RESPAWN })
    assert.is_false(forged1.handled)
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)
    local forged2 = rt:on_intent("hero", { kind = "KeepRespawn" })
    assert.is_false(forged2.handled)
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)

    -- 2. 等待期间买 1 档永久刀数，再用乐园币复活：跳过倒计时、清局内与持有道具、保永久、满血满刀+5s无敌
    local permBuy = rt:on_purchase_completed("hero", Config.GOODS_ID.PERM_CNT, 1, "tx_perm_cnt_1")
    assert.is_true(permBuy.ok)
    -- 同流水号重放必须幂等拦截
    local permDup = rt:on_purchase_completed("hero", Config.GOODS_ID.PERM_CNT, 1, "tx_perm_cnt_1")
    assert.is_false(permDup.ok)
    assert.is_true(permDup.duplicate)
    assert.are.equal(1, hero.permStats.cnt)

    local coinRes = rt:on_purchase_completed("hero", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_coin_1")
    local coinTime = host.now()
    assert.is_true(coinRes.ok)
    assert.are.equal(Config.RESPAWN_MODE.COIN, coinRes.mode)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.are.equal(1, hero.respawnCount)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, hero.runStats)
    assert.are.equal("", hero.heldItem)
    assert.same({ lv = 1, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 }, hero.permStats)
    assert.are.equal(2, hero.stats.bladeLevel)
    assert.are.equal(4, hero.stats.bladeCount)
    assert.are.equal(100, hero.health)
    assert.same({ 20, 20, 20, 20 }, hero.blades)
    assert.is_near(coinTime + 5.0, hero.shieldEnd, 1e-6)

    -- 3. 再次发育并死亡，等待期再买 perm_lv（达+2）后使用金豆保级复活：100% 保留 runStats + heldItem + 新老 permStats 叠加
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_COUNT, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_SPEED, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LENGTH, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.WALK_SPEED, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.MAX_HEALTH, host.now())
    Stats.apply_held_item(hero, Config.HELD_ITEM.FLASHBANG)
    kill_by_pvp(host, rt, "killer", "hero")
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)

    -- 用旧交易号 tx_coin_1 再次重放乐园币复活也必须幂等拒绝
    local coinReplay = rt:on_purchase_completed("hero", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_coin_1")
    assert.is_false(coinReplay.ok)
    assert.is_true(coinReplay.duplicate)
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)

    assert.is_true(rt:on_purchase_completed("hero", Config.GOODS_ID.PERM_LV, 1, "tx_perm_lv_2").ok)
    local keepRes = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_1")
    local keepTime = host.now()
    assert.is_true(keepRes.ok)
    assert.are.equal(Config.RESPAWN_MODE.KEEP, keepRes.mode)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.are.equal(2, hero.respawnCount)
    assert.are.equal(5, hero.stats.bladeLevel)       -- 1 + perm(2) + run(2) = Lv5
    assert.are.equal(50, hero.stats.bladeMaxDur)
    assert.are.equal(5, hero.stats.bladeCount)        -- 3 + perm(1) + run(1) = 5
    assert.are.equal(110, hero.stats.bladeSpeedDeg)
    assert.is_near(3.5, hero.stats.bladeLength, 1e-9)
    assert.is_near(6.6, hero.stats.walkSpeed, 1e-9)
    assert.are.equal(130, hero.stats.maxHealth)
    assert.are.equal(130, hero.health)
    assert.same({ 50, 50, 50, 50, 50 }, hero.blades)
    assert.are.equal(Config.HELD_ITEM.FLASHBANG, hero.heldItem)
    assert.is_near(keepTime + 5.0, hero.shieldEnd, 1e-6)

    -- 重放 keep_respawn（同 txId 或无 txId 重复回调）均不得二次发奖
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
    local rt = Runtime.new(host)

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    local killer = rt:get_player("killer")
    local hero = rt:get_player("hero")
    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end

    -- 存活状态发 PauseRespawnTimer 必须拒收
    local alivePause = rt:on_intent("hero", { kind = "PauseRespawnTimer" })
    assert.is_true(alivePause.handled)
    assert.is_false(alivePause.ok)
    assert.are.equal("not_dead", alivePause.reason)

    kill_by_pvp(host, rt, "killer", "hero")
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)

    -- 推进 7.5s（225 帧），剩余倒计时 0.5s
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 225, 1 / 30)
    assert.is_near(0.5, hero.respawnRemain, 1e-6)

    -- 拉起支付（即使请求 duration=30s，服务端也必须钳制为最长 15s）
    local pauseRes = rt:on_intent("hero", {
      kind = "PauseRespawnTimer",
      goodsId = Config.GOODS_ID.KEEP_RESPAWN,
      duration = 30.0,
    })
    assert.is_true(pauseRes.handled)
    assert.is_true(pauseRes.ok)
    assert.is_true(hero.respawnPaused)
    assert.is_near(15.0, pauseRes.pauseRemain, 1e-6)

    -- 推进 10.0s（300 帧）：仍在暂停锁中，未触发自动复活，剩余保持 0.5s
    host:tick_frames(rt, 300, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)
    assert.is_true(hero.respawnPaused)
    assert.is_near(0.5, hero.respawnRemain, 1e-6)

    -- 情况 A：玩家主动取消支付 -> 立即解锁，再等 0.5s（15 帧）自动复活
    local cancelRes = rt:on_intent("hero", { kind = "CancelRespawnPause" })
    assert.is_true(cancelRes.handled)
    assert.is_true(cancelRes.ok)
    assert.is_false(hero.respawnPaused)

    host:tick_frames(rt, 14, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.are.equal(1, hero.respawnCount)

    -- 情况 B：第二次死亡（等待 10s），推进至剩 0.5s 后开启 15s 锁且不取消也不完成支付 -> 满 15s 自动解锁并继续倒计时复活
    kill_by_pvp(host, rt, "killer", "hero")
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 285, 1 / 30) -- 9.5s -> remain 0.5s
    assert.is_near(0.5, hero.respawnRemain, 1e-6)

    local p2 = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.COIN_RESPAWN })
    assert.is_true(p2.ok)

    -- 推进 449 帧（14.9667s）：仍锁定且 remain=0.5
    host:tick_frames(rt, 449, 1 / 30)
    assert.is_true(hero.respawnPaused)
    assert.is_near(0.5, hero.respawnRemain, 1e-6)

    -- 第 450 帧（满 15.0s）：暂停锁到期自动解除，并立即同步 isPaused=false 且扣减第 1 帧 (0.5 - 1/30)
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

    -- 再过 14 帧（总 0.5s）自动复活触发
    host:tick_frames(rt, 14, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.are.equal(2, hero.respawnCount)
  end)

  it("极端延迟下自动复活先触发时，3s 内收到金豆保级回调按死亡快照完整补恢复且不重计复活次数；超时 3s 拒绝", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 705 })
    local rt = Runtime.new(host)

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    rt:on_player_join("late", "Late")
    local killer = rt:get_player("killer")
    local hero = rt:get_player("hero")
    local late = rt:get_player("late")
    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end

    -- hero 拥有丰富的局内属性与持有道具
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now()) -- run.lv = 3
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_COUNT, host.now()) -- run.cnt = 1
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_SPEED, host.now()) -- run.spd = 1 (120°/s)
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.BLADE_LENGTH, host.now()) -- run.len = 1 (4m)
    Stats.apply_upgrade(hero, Config.UPGRADE_TYPE.MAX_HEALTH, host.now())  -- run.hp = 1 (130HP)
    Stats.apply_held_item(hero, Config.HELD_ITEM.FLASHBANG)

    host:set_player_position("late", -180.0, 2.0, -180.0)
    kill_by_pvp(host, rt, "killer", "hero")

    -- 等待期买了 +1 永久等级（应与稍后补恢复的局内属性叠加）
    assert.is_true(rt:on_purchase_completed("hero", Config.GOODS_ID.PERM_LV, 1, "tx_perm_race").ok)

    -- 推进满 8s（240 帧）让自动复活先行触发，局内属性与道具被清零
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 240, 1 / 30)
    local autoAt = host.now()
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    assert.are.equal(1, hero.respawnCount)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, hero.runStats)
    assert.are.equal("", hero.heldItem)
    assert.are.equal(2, hero.stats.bladeLevel) -- 仅剩 perm_lv=1

    -- 在自动复活后 2.5s（<= 3.0s）收到延迟到达的金豆保级成功回调
    host:tick_frames(rt, 75, 1 / 30)
    local recoverTime = host.now()
    assert.is_near(2.5, recoverTime - autoAt, 0.05)

    local thetaBefore = Geometry.base_angle(hero.anchor, recoverTime)
    local recRes = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_race")
    assert.is_true(recRes.ok)
    assert.is_true(recRes.recovered)
    assert.are.equal(Config.RESPAWN_MODE.KEEP, recRes.mode)

    -- 验证从死亡快照补恢复：runStats + heldItem + permStats 叠加、满血满刀、转速零跳变且不重复 +1 respawnCount
    assert.are.equal(1, hero.respawnCount)
    assert.are.equal(5, hero.stats.bladeLevel)     -- 1 + perm(1) + run(3) = Lv5
    assert.are.equal(50, hero.stats.bladeMaxDur)
    assert.are.equal(4, hero.stats.bladeCount)      -- 3 + run(1) = 4
    assert.are.equal(110, hero.stats.bladeSpeedDeg)
    assert.is_near(3.5, hero.stats.bladeLength, 1e-9)
    assert.are.equal(130, hero.stats.maxHealth)
    assert.are.equal(130, hero.health)
    assert.same({ 50, 50, 50, 50 }, hero.blades)
    assert.are.equal(Config.HELD_ITEM.FLASHBANG, hero.heldItem)
    assert.is_near(thetaBefore, Geometry.base_angle(hero.anchor, recoverTime), 1e-6)
    assert.is_near(recoverTime + 5.0, hero.shieldEnd, 1e-6)

    local charH = host:get_character("hero")
    assert.are.equal(5, charH.attrs.B_Level)
    assert.are.equal(15, charH.attrs.B_Mask)
    assert.are.equal(Config.HELD_ITEM.FLASHBANG, charH.attrs.B_HeldItem)
    assert.are.equal(130, charH.controller.health)

    -- 同一次死亡再重放无 txId 的金豆保级回调不得再次补恢复
    local replayNoTx = rt:on_purchase_completed("hero", Config.GOODS_ID.KEEP_RESPAWN, 1)
    assert.is_false(replayNoTx.ok)
    assert.are.equal("already_restored", replayNoTx.reason)

    -- 超过 3.0s 窗口的延迟回调必须被拒绝（late 拥有 runStats 后死亡，自动复活过 3.1s）
    Stats.apply_upgrade(late, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    Stats.apply_held_item(late, Config.HELD_ITEM.POTION)
    host:set_player_position("hero", -180.0, 2.0, -180.0)
    kill_by_pvp(host, rt, "killer", "late")
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 240, 1 / 30) -- auto respawn
    assert.are.equal(Config.PLAYER_STATE.ALIVE, late.state)
    host:tick_frames(rt, 93, 1 / 30)  -- 3.1s > 3.0s

    local lateExpired = rt:on_purchase_completed("late", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_late")
    assert.is_false(lateExpired.ok)
    assert.are.equal("grace_window_expired", lateExpired.reason)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, late.runStats)
    assert.are.equal("", late.heldItem)
  end)

  it("同一次死亡周期内重复发送 PauseRespawnTimer 不得延长既有 pauseEnd，且超时或取消耗尽预算后不可无限重锁 (R-052)", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 709 })
    local rt = Runtime.new(host)

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    local killer = rt:get_player("killer")
    local hero = rt:get_player("hero")
    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end

    kill_by_pvp(host, rt, "killer", "hero")
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    -- 推进 7.0s，剩余倒计时 1.0s
    host:tick_frames(rt, 210, 1 / 30)
    assert.is_near(1.0, hero.respawnRemain, 1e-6)

    -- 1. 首次发 PauseRespawnTimer -> 锁定 15.0s
    local firstPause = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.KEEP_RESPAWN })
    assert.is_true(firstPause.ok)
    local initialPauseEnd = hero.respawnPauseEnd
    assert.is_near(host.now() + 15.0, initialPauseEnd, 1e-6)

    -- 2. 暂停 10.0s 后仍在暂停中重复发送 PauseRespawnTimer：不得重置或延长 respawnPauseEnd
    host:tick_frames(rt, 300, 1 / 30)
    assert.is_true(hero.respawnPaused)
    local repeatWhilePaused = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.COIN_RESPAWN, duration = 15.0 })
    assert.is_false(repeatWhilePaused.ok)
    assert.are.equal("already_paused", repeatWhilePaused.reason)
    assert.is_true(hero.respawnPaused)
    assert.is_near(initialPauseEnd, hero.respawnPauseEnd, 1e-6)

    -- 3. 再推进 5.0s（150 帧），严格在原始 15.0s 节点解锁而非被续期到第 25s
    host:tick_frames(rt, 150, 1 / 30)
    assert.is_false(hero.respawnPaused)
    assert.are.equal(Config.PLAYER_STATE.DEAD, hero.state)

    -- 4. 同一次死亡已超时解锁后再次发送 PauseRespawnTimer，必须拒收且不可重新暂停
    local afterTimeout = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.KEEP_RESPAWN })
    assert.is_false(afterTimeout.ok)
    assert.are.equal("pause_lock_exhausted", afterTimeout.reason)
    assert.is_false(hero.respawnPaused)

    -- 自动复活完成本轮，再死一次（第 2 次死亡）：恢复完整 15s 预算，测试取消后重发不得超 15s 总上限
    host:tick_frames(rt, 30, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, hero.state)
    kill_by_pvp(host, rt, "killer", "hero")
    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 270, 1 / 30) -- 第 2 次死亡需 10s，推进 9.0s 剩 1.0s

    local p2First = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.KEEP_RESPAWN })
    assert.is_true(p2First.ok)
    host:tick_frames(rt, 420, 1 / 30) -- 消耗 14.0s 后取消
    assert.is_true(rt:on_intent("hero", { kind = "CancelRespawnPause" }).ok)
    assert.is_false(hero.respawnPaused)

    -- 立刻重发 PauseRespawnTimer：仅剩 <= 1.0s 预算，绝不能再拿 15.0s
    local p2Second = rt:on_intent("hero", { kind = "PauseRespawnTimer", goodsId = Config.GOODS_ID.COIN_RESPAWN, duration = 15.0 })
    assert.is_true(p2Second.ok)
    assert.is_true(p2Second.pauseRemain <= 1.0 + 1e-5)

    -- 推进 1.0s 后自动解锁耗尽，后续请求再次拒收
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
    local rt = Runtime.new(host)
    host.bind_to_close(function()
      rt:on_close()
    end)

    -- 1. 玩家 A 入房未购买直接离房：不触发冗余 save_perm 写盘
    rt:on_player_join("uA", "A")
    assert.is_false(rt:get_player("uA").permDirty)
    rt:on_player_leave("uA")
    assert.are.equal(0, #host:get_perm_save_calls())

    -- 2. 玩家 B 入房购买 perm_lv 与 RespawnCharm -> 标记脏数据；离房异步存盘并在重进后加载生效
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

    -- 再次离房或新建 Runtime 重进 uB：必须从存储加载 lv=1、charms=2
    local rt2 = Runtime.new(host)
    rt2:on_player_join("uB", "B")
    local pB2 = rt2:get_player("uB")
    assert.are.equal(1, pB2.permStats.lv)
    assert.are.equal(2, pB2.permStats.lv + 1) -- 等效 Lv2
    assert.are.equal(2, pB2.stats.bladeLevel)
    assert.are.equal(2, pB2.permRespawnCharmCount)
    assert.is_false(pB2.permDirty)

    -- 3. 玩家 C 在线购买、玩家 D 离房存盘短暂失败保留脏标 -> 关服 BindToClose 全量刷盘成功恢复
    rt:on_player_join("uC", "C")
    rt:on_player_join("uD", "D")
    assert.is_true(rt:on_purchase_completed("uC", Config.GOODS_ID.PERM_HP, 2, "tx_c1").ok)
    assert.is_true(rt:on_purchase_completed("uD", Config.GOODS_ID.PERM_CNT, 1, "tx_d1").ok)

    -- 模拟 D 离房瞬间存储限流写盘失败
    host:set_save_perm_handler(function(uid)
      if uid == "uD" then
        return false, "throttled"
      end
      return true
    end)
    rt:on_player_leave("uD")
    assert.is_nil(rt:get_player("uD"))

    -- 存储恢复正常后触发关服 BindToClose：必须把在线脏玩家 uC 以及离房失败残留脏玩家 uD 全部刷盘
    host:set_save_perm_handler(nil)
    local beforeCloseWrites = #host:get_perm_save_calls()
    host:trigger_close()
    assert.are.equal(beforeCloseWrites + 2, #host:get_perm_save_calls())
    assert.are.equal(2, host.load_perm("uC").permStats.hp)
    assert.are.equal(1, host.load_perm("uD").permStats.cnt)
    assert.is_false(rt:get_player("uC").permDirty)

    -- 重复触发 close 不再重复写已刷盘的数据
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
    local rt = Runtime.new(host)
    host.bind_to_close(function()
      rt:on_close()
    end)

    rt:on_player_join("uFail", "FailUser")
    rt:on_player_join("uNew", "NewUser")

    local pFail = rt:get_player("uFail")
    local pNew = rt:get_player("uNew")
    assert.is_true(pFail.permLoadFailed)
    assert.is_false(pNew.permLoadFailed)

    -- 读档失败玩家禁止购买永久属性与减复活道具，避免以空表覆写旧档
    local buyHp = rt:on_purchase_completed("uFail", Config.GOODS_ID.PERM_HP, 1, "tx_fail_hp")
    assert.is_false(buyHp.ok)
    assert.are.equal("perm_load_failed", buyHp.reason)
    assert.are.equal(0, pFail.permStats.hp)
    assert.is_false(pFail.permDirty)

    local buyCharm = rt:on_purchase_completed("uFail", Config.GOODS_ID.RESPAWN_CHARM, 1, "tx_fail_charm")
    assert.is_false(buyCharm.ok)
    assert.are.equal("perm_load_failed", buyCharm.reason)

    -- 即使手动调用 flush_player、离房或 BindToClose 关服，也不得触发 save_perm 覆盖旧档
    local flushOk, flushCount, flushErr = rt.economy:flush_player(pFail, host)
    assert.is_false(flushOk)
    assert.are.equal(0, flushCount)
    assert.are.equal("perm_load_failed", flushErr)

    rt:on_player_leave("uFail")
    assert.are.equal(0, #host:get_perm_save_calls())

    -- 新号空档（loadOk=true, data=nil）正常购买并能在关服时落盘；uFail 旧档依然完好
    assert.is_true(rt:on_purchase_completed("uNew", Config.GOODS_ID.PERM_LV, 1, "tx_new_lv").ok)
    host:trigger_close()
    assert.are.equal(1, #host:get_perm_save_calls())
    assert.are.equal("uNew", host:get_perm_save_calls()[1].userId)

    -- 恢复读档正常后 uFail 重进，完整读回原有旧档 lv=2, cnt=1
    host:set_load_perm_handler(nil)
    local rt2 = Runtime.new(host)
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
    local rt = Runtime.new(host)
    rt:on_player_join("uLegacy1", "L1")
    rt:on_player_join("uLegacy2", "L2")

    local p1 = rt:get_player("uLegacy1")
    local p2 = rt:get_player("uLegacy2")
    assert.are.equal(4, p1.permRespawnCharmCount)
    assert.are.equal(2, p2.permRespawnCharmCount)

    -- 购买 1 个减复活道具后离房存盘：新存档统一使用 permRespawnCharmCount 且不写回旧字段
    assert.is_true(rt:on_purchase_completed("uLegacy1", Config.GOODS_ID.RESPAWN_CHARM, 1, "tx_mig_1").ok)
    assert.are.equal(5, p1.permRespawnCharmCount)
    rt:on_player_leave("uLegacy1")

    local saved = host.load_perm("uLegacy1")
    assert.are.equal(5, saved.permRespawnCharmCount)
    assert.is_nil(saved.permRespawnItemCount)
    assert.is_nil(saved.respawnCharms)
  end)
end)

describe("blade100 client shop gray-out & SeHost CommodityService / DataStore wiring", function()
  local HudController = require("client.hud.api").HudController
  local SeHost = require("server.app.api").SeHost

  it("HudController 满档商城按钮置灰并拦截重复购买，拉起付费复活自动发 PauseRespawnTimer / CancelRespawnPause", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 707,
      perm_storage = {
        hero = {
          permStats = { lv = 2, cnt = 1, spd = 0, len = 0, move = 0, hp = 0 },
          permRespawnCharmCount = 12,
        },
      },
    })
    local rt = Runtime.new(host)

    local prompted = {}
    local tips = {}
    local respawnUis = {}
    local hud = HudController.new({
      localUserId = "hero",
      show_tips = function(msg, dur) tips[#tips + 1] = { msg = msg, dur = dur } end,
      update_respawn_ui = function(s) respawnUis[#respawnUis + 1] = s end,
      prompt_goods = function(goodsId) prompted[#prompted + 1] = goodsId end,
      send_intent = function(payload) return rt:on_intent("hero", payload) end,
    })

    local origSendUi = host.send_ui
    host.send_ui = function(uid, payload)
      origSendUi(uid, payload)
      if uid == "hero" then
        hud:on_state_message(payload)
      end
    end
    local origBroadcastFx = host.broadcast_fx
    host.broadcast_fx = function(events)
      origBroadcastFx(events)
      hud:on_fx_message({ events = events })
    end

    rt:on_player_join("killer", "K")
    rt:on_player_join("hero", "Hero")
    local killer = rt:get_player("killer")
    local hero = rt:get_player("hero")
    for _ = 1, 9 do
      Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end

    kill_by_pvp(host, rt, "killer", "hero")

    -- 验证满档按钮置灰：perm_lv(2/2) 与 respawn_charm(12/12) 必须置灰，perm_cnt(1/2) 与付费复活可用
    assert.is_true(hud:is_shop_item_disabled(Config.GOODS_ID.PERM_LV))
    assert.is_true(hud:is_shop_item_disabled(Config.GOODS_ID.RESPAWN_CHARM))
    assert.is_false(hud:is_shop_item_disabled(Config.GOODS_ID.PERM_CNT))
    assert.is_false(hud:is_shop_item_disabled(Config.GOODS_ID.COIN_RESPAWN))
    assert.is_false(hud:is_shop_item_disabled(Config.GOODS_ID.KEEP_RESPAWN))

    -- 点击置灰按钮被客户端拦截，不拉起购买弹窗
    local blockedLv, blockReason = hud:request_buy_shop_item(Config.GOODS_ID.PERM_LV)
    assert.is_false(blockedLv)
    assert.are.equal("capped", blockReason)
    assert.are.equal(0, #prompted)

    local blockedCharm, charmReason = hud:request_buy_shop_item(Config.GOODS_ID.RESPAWN_CHARM)
    assert.is_false(blockedCharm)
    assert.are.equal("capped", charmReason)
    assert.are.equal(0, #prompted)

    -- 购买未满档的 perm_cnt -> 弹出购买并完成回调后变为 2/2 置灰
    assert.is_true(hud:request_buy_shop_item(Config.GOODS_ID.PERM_CNT))
    assert.are.equal(Config.GOODS_ID.PERM_CNT, prompted[1])
    assert.is_true(rt:on_purchase_completed("hero", Config.GOODS_ID.PERM_CNT, 1, "tx_ui_cnt").ok)
    assert.is_true(hud:is_shop_item_disabled(Config.GOODS_ID.PERM_CNT))

    -- 拉起金豆保级复活：自动发 PauseRespawnTimer 锁住倒计时并拉起购买；取消后解锁
    assert.is_true(hud:request_paid_respawn(Config.RESPAWN_MODE.KEEP))
    assert.is_true(hero.respawnPaused)
    assert.is_true(hud:get_respawn_state().isPaused)
    assert.are.equal(Config.GOODS_ID.KEEP_RESPAWN, prompted[2])

    hud:cancel_paid_respawn()
    assert.is_false(hero.respawnPaused)
    assert.is_false(hud:get_respawn_state().isPaused)
  end)

  it("SeHost 接入 CommodityService.GoodsPurchaseCompleted、Blade100_Perm_v1 读写与 LoseClient/BindToClose 刷盘", function()
    local function make_signal()
      local handlers = {}
      return {
        Connect = function(_, fn) handlers[#handlers + 1] = fn end,
        Fire = function(_, ...)
          for _, fn in ipairs(handlers) do fn(...) end
        end,
      }
    end

    local serverTime = 0.0
    local playerAdded = make_signal()
    local playerRemoving = make_signal()
    local heartbeat = make_signal()
    local goodsPurchaseCompleted = make_signal()
    local closeCallbacks = {}
    local playerById = {}
    local permTable = {
      u1 = {
        version = 1,
        permStats = { lv = 1, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
        permRespawnCharmCount = 1,
      },
    }
    local storeSets = {}
    local remoteEvents = {}

    local env = {
      Enums = {
        ControllerStateType = { EggyLiftStart = 1, Climbing = 2, EggyRush = 3, EggyRoll = 4, Jumping = 5 },
        RaycastFilterType = { Exclude = 0 },
      },
      Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
      Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end },
      Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
      RemoteEvent = {
        New = function(name)
          if not remoteEvents[name] then
            remoteEvents[name] = {
              OnServerEvent = make_signal(),
              FireAllClients = function() end,
              FireClient = function() end,
            }
          end
          return remoteEvents[name]
        end,
      },
    }
    local permDataStore = {
      GetAsync = function(_, key) return permTable[key] end,
      SetAsync = function(_, key, val)
        permTable[key] = val
        storeSets[#storeSets + 1] = { key = key, val = val }
      end,
    }
    local services = {
      World = {
        GetServerTime = function() return serverTime end,
        CreateUnit = function() return { SetAttribute = function() end, Destroy = function() end } end,
      },
      Players = {
        PlayerAdded = playerAdded,
        PlayerRemoving = playerRemoving,
        GetPlayers = function()
          local list = {}
          for _, p in pairs(playerById) do list[#list + 1] = p end
          return list
        end,
        GetPlayerByUserId = function(_, uid) return playerById[uid] end,
      },
      RunService = { Heartbeat = heartbeat },
      PhysicsService = { Raycast = function() return nil end },
      DataStoreService = {
        GetDataStore = function(_, name)
          assert.are.equal("Blade100_Perm_v1", name)
          return permDataStore
        end,
      },
      CommodityService = {
        GoodsPurchaseCompleted = goodsPurchaseCompleted,
        ShowGoodsPurchasePanel = function() end,
      },
    }
    env.game = {
      GetService = function(_, name) return services[name] end,
      BindToClose = function(_, fn) closeCallbacks[#closeCallbacks + 1] = fn end,
    }

    local function add_se_player(uid)
      local char = {
        pos = { x = 0, y = 2, z = 0 },
        yaw = 0,
        Visible = true,
        Controller = { Health = 0, MaxHealth = 0, WalkSpeed = 0, SetStateEnabled = function() end },
        GetPosition = function(self) return self.pos end,
        GetYaw = function(self) return self.yaw end,
        SetPosition = function(self, v) self.pos = v end,
        SetAttribute = function() end,
        EnableFresnelEffect = function() end,
        Destroy = function() end,
      }
      local p = {
        UserId = uid,
        Character = char,
        CharacterAdded = make_signal(),
        LoseClient = make_signal(),
        GetName = function() return uid end,
      }
      playerById[uid] = p
      playerAdded:Fire(p)
      p.CharacterAdded:Fire(char)
      return p
    end

    local started = SeHost.start(env)
    local p1 = add_se_player("u1")
    local p2 = add_se_player("u2")
    local r1 = started.runtime:get_player("u1")
    assert.are.equal(2, r1.stats.bladeLevel) -- 入房从 Blade100_Perm_v1 读取 lv=1 -> Lv2
    assert.are.equal(1, r1.permRespawnCharmCount)

    -- 触发 SE GoodsPurchaseCompleted(goodsId, goodsNum, player) 真实参数顺序
    goodsPurchaseCompleted:Fire(Config.GOODS_ID.PERM_HP, 1, p1)
    goodsPurchaseCompleted:Fire(Config.GOODS_ID.PERM_SPD, 2, p2)
    assert.are.equal(1, r1.permStats.hp)
    assert.are.equal(2, started.runtime:get_player("u2").permStats.spd)

    -- u1 触发 LoseClient 掉线立即刷盘至 Blade100_Perm_v1
    p1.LoseClient:Fire()
    assert.are.equal(1, #storeSets)
    assert.are.equal("u1", storeSets[1].key)
    assert.are.equal(1, permTable.u1.permStats.lv)
    assert.are.equal(1, permTable.u1.permStats.hp)

    -- 关服 BindToClose 全量刷盘在线脏玩家 u2
    for _, fn in ipairs(closeCallbacks) do
      fn()
    end
    assert.are.equal(2, #storeSets)
    assert.are.equal("u2", storeSets[2].key)
    assert.are.equal(2, permTable.u2.permStats.spd)

    -- 模拟读档抛错的 uErr 进房：标记 permLoadFailed=true，购买被阻断且 LoseClient/BindToClose 不覆写旧档
    local origGetAsync = permDataStore.GetAsync
    permTable.uErr = {
      version = 1,
      permStats = { lv = 2, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
      permRespawnCharmCount = 2,
    }
    permDataStore.GetAsync = function(ds, key)
      if key == "uErr" then
        error("DataStore GetAsync timeout")
      end
      return origGetAsync(ds, key)
    end
    local pErr = add_se_player("uErr")
    local rErr = started.runtime:get_player("uErr")
    assert.is_true(rErr.permLoadFailed)
    goodsPurchaseCompleted:Fire(Config.GOODS_ID.PERM_LEN, 1, pErr)
    assert.are.equal(0, rErr.permStats.len)
    local setsBeforeErrLeave = #storeSets
    pErr.LoseClient:Fire()
    for _, fn in ipairs(closeCallbacks) do
      fn()
    end
    assert.are.equal(setsBeforeErrLeave, #storeSets)
    assert.are.equal(2, permTable.uErr.permStats.lv)
    assert.are.equal(2, permTable.uErr.permRespawnCharmCount)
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

    -- 开启暂停锁返回 sendRespawnState + promptGoods 效果指令，不触发外部副作用
    local pRes, pEff = eco:pause_respawn_timer(player, 100.0, {
      goodsId = Config.GOODS_ID.KEEP_RESPAWN,
      prompt = true,
      duration = 10.0,
    })
    assert.is_true(pRes.ok)
    assert.is_true(pEff.sendRespawnState)
    assert.are.equal("solo_1", pEff.promptGoods.userId)
    assert.are.equal(Config.GOODS_ID.KEEP_RESPAWN, pEff.promptGoods.goodsId)

    -- 推进未到期 -> paused=true；到期 -> expired=true 且 sendRespawnState=true 并耗尽预算
    local midStep = eco:step_respawn_pause(player, 105.0)
    assert.is_true(midStep.paused)
    assert.is_false(midStep.expired)

    local expStep = eco:step_respawn_pause(player, 110.0)
    assert.is_false(expStep.paused)
    assert.is_true(expStep.expired)
    assert.is_true(expStep.sendRespawnState)
    assert.is_true(player.respawnPauseExhausted)

    -- 付费复活返回 respawn 指令，确认前不提前锁定交易号，confirm_transaction 后幂等生效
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
end)
