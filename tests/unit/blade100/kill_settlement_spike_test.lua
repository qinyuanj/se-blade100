local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local ArenaApi = require("server.combat_arena.api")
local LootDrop = require("server.combat_arena.loot_drop")
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime

local function kill_drop_count(host)
  local count = 0
  for _, drop in pairs(host:get_world_drops()) do
    if drop.source == "kill" then
      count = count + 1
    end
  end
  return count
end

local function victim_drop_count(runtime, victimId)
  local count = 0
  for _, drop in pairs(runtime:get_room_snapshot().worldDrops) do
    if drop.victimId == victimId then count = count + 1 end
  end
  return count
end

describe("blade100 击杀结算性能尖峰治理（掉落分帧物化与阵亡禁同步刷榜）", function()
  it("同 tick 三次终结的十八件掉落按顺序跨 tick 现形，排队后受害者属性重置不影响奖励", function()
    local arena = ArenaApi.new()
    local spawned = {}
    local function on_spawn(drop)
      spawned[#spawned + 1] = drop
    end
    local function rand() return 0.2 end
    for index = 1, 3 do
      local victim = { userId = tostring(index), runStats = { lv = 8 } }
      arena:spawn_kill_drops(victim, 10, 2, 10, rand, 1, { shutdown = true }, nil, on_spawn, nil, 1)
      victim.runStats = {}
    end
    assert.are.equal(3, #spawned)
    for tick = 2, 6 do
      local now = 1 + (tick - 1) * Config.FIXED_DT
      arena:step_pending_kill_drops(now, on_spawn, nil, tick)
      assert.are.equal(tick * 3, #spawned)
      for index = (tick - 1) * 3 + 1, tick * 3 do
        local drop = spawned[index]
        assert.are.equal(tostring(math.ceil(index / 6)), drop.victimId)
        assert.are.equal(now, drop.spawnAt)
        assert.is_false(LootDrop.is_pickable(drop, now))
        assert.is_true(LootDrop.is_pickable(drop, now + Config.KILL_PICKUP_LOCK_SEC))
        assert.is_false(LootDrop.is_pickable(drop, now + Config.DROP_TTL_SEC))
      end
    end
    arena:step_pending_kill_drops(2, on_spawn, nil, 7)
    assert.are.equal(18, #spawned)
  end)

  it("清空待物化队列后不会再出现已锁定的额外终结掉落", function()
    local arena = ArenaApi.new()
    arena:spawn_kill_drops({ userId = "victim", runStats = { lv = 8 } }, 10, 2, 10,
      function() return 0.2 end, 1, { shutdown = true }, nil, nil, nil, 1)
    assert.are.equal(3, arena:get_drop_count())
    arena:clear_pending_kill_drops()
    arena:step_pending_kill_drops(2, nil, nil, 2)
    assert.are.equal(3, arena:get_drop_count())
  end)

  it("连续 tick 终结时旧队列出清后新奖励仍按 FIFO 入队", function()
    local arena = ArenaApi.new()
    local drops = {}
    local function on_spawn(drop) drops[#drops + 1] = drop.victimId end
    local function rand() return 0.2 end
    arena:spawn_kill_drops({ userId = "first", runStats = { lv = 3 } }, 10, 2, 10,
      rand, 1, { shutdown = true }, nil, on_spawn, nil, 1)
    arena:step_pending_kill_drops(2, on_spawn, nil, 2)
    arena:spawn_kill_drops({ userId = "second", runStats = { lv = 3 } }, 10, 2, 10,
      rand, 2, { shutdown = true }, nil, on_spawn, nil, 2)
    assert.are.equal(6, #drops)
    arena:step_pending_kill_drops(3, on_spawn, nil, 3)
    arena:step_pending_kill_drops(4, on_spawn, nil, 4)
    assert.are.same({ "first", "first", "first", "first", "first", "first",
      "second", "second", "second", "second", "second", "second" }, drops)
  end)

  it("AI 蛋仔退场后仍出清已按原落点锁定的击杀掉落", function()
    local host = FakeHost.new({ start_time = 0, seed = 1975 })
    local runtime = Runtime.new(host.ports, { aiEnabled = false })
    local bot = runtime:spawn_bot({ x = 0, y = 2, z = 30 })
    local botId = bot.userId
    for _ = 1, Config.KILL_DROP_MAX_COUNT do
      runtime.arena:spawn_drop({ rewardId = "blade_level", x = 0, y = 2, z = 30, pickupLockSec = 0 }, host.ports.clock.now())
      host:tick_frames(runtime, 1, Config.FIXED_DT)
    end
    bot = runtime:get_player_snapshot(botId)
    assert.are.equal(Config.KILL_DROP_MAX_COUNT, bot.runStats.lv)
    local now = host.ports.clock.now()
    local tick = runtime:get_room_snapshot().tick
    runtime.arena:spawn_kill_drops({ userId = "other", runStats = { lv = 3 } }, 10, 2, 10,
      host.ports.clock.rand, now, nil, nil, nil, nil, tick)
    runtime.arena:spawn_kill_drops(bot, 0, 2, 30, host.ports.clock.rand, now, nil, nil, nil, nil, tick)
    assert.are.equal(0, victim_drop_count(runtime, botId))
    runtime:on_player_leave(botId)
    assert.is_nil(runtime:get_player_snapshot(botId))
    host:tick_frames(runtime, 1, Config.FIXED_DT)
    assert.are.equal(Config.KILL_DROP_MAX_COUNT, victim_drop_count(runtime, botId))
    for _, drop in pairs(runtime:get_room_snapshot().worldDrops) do
      if drop.victimId == botId then
        assert.are.equal(0, drop.originX)
        assert.are.equal(30, drop.originZ)
      end
    end
  end)

  it("击杀掉落先锁定落点，按每 tick 预算分批现形，防瞬吸与保留时长自现形帧起算", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 1971 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("killer", "K")
    rt:on_player_join("victim", "V")
    CombatTestHelpers.skip_tutorial(rt, "killer")
    CombatTestHelpers.skip_tutorial(rt, "victim")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 19)
    CombatTestHelpers.gm_upgrade(rt, "victim", "lv", 2)
    CombatTestHelpers.gm_upgrade(rt, "victim", "cnt", 1)
    CombatTestHelpers.gm_break_all_blades(rt, "victim")

    CombatTestHelpers.kill_by_pvp(host, rt, "killer", "victim", {
      x = 20.0, y = 2.0, z = 20.0, victimFixedPos = true,
    })
    local budget = Config.KILL_DROP_MATERIALIZE_PER_TICK
    assert.is_true(budget >= 1 and budget <= Config.KILL_DROP_MAX_COUNT)
    assert.are.equal(Config.KILL_DROP_MAX_COUNT, kill_drop_count(host))

    host:tick_frames(rt, 1, Config.FIXED_DT)
    assert.are.equal(Config.KILL_DROP_MAX_COUNT, kill_drop_count(host))

    local seen = {}
    for _, drop in pairs(host:get_world_drops()) do
      assert.is_near(drop.spawnAt + Config.KILL_PICKUP_LOCK_SEC, drop.unlockAt, 1e-9)
      assert.is_near(drop.spawnAt + Config.DROP_TTL_SEC, drop.expireAt, 1e-9)
      seen[drop.originX .. "," .. drop.originZ] = true
    end
    assert.are.equal(1, (function()
      local n = 0
      for _ in pairs(seen) do n = n + 1 end
      return n
    end)())
  end)

  it("受害者保级复活后击杀掉落照常保留", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 1972 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("killer", "K")
    rt:on_player_join("victim", "V")
    CombatTestHelpers.skip_tutorial(rt, "killer")
    CombatTestHelpers.skip_tutorial(rt, "victim")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 19)
    CombatTestHelpers.grant_kill_streak(host, rt, "victim", 5, { expireMultiKill = true })
    CombatTestHelpers.gm_upgrade(rt, "victim", "lv", 2)
    CombatTestHelpers.gm_upgrade(rt, "victim", "cnt", 1)
    CombatTestHelpers.gm_break_all_blades(rt, "victim")
    CombatTestHelpers.wait_immunity_end(host, rt, { "killer", "victim" })
    CombatTestHelpers.kill_by_pvp(host, rt, "killer", "victim", {
      x = -20.0, y = 2.0, z = 20.0, victimFixedPos = true,
    })
    assert.are.equal(Config.KILL_DROP_MATERIALIZE_PER_TICK, victim_drop_count(rt, "victim"))
    local purchase = CombatTestHelpers.purchase_respawn(rt, "victim", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_1972")
    assert.is_true(purchase.ok)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rt:get_player_snapshot("victim").state)
    host:tick_frames(rt, 1, Config.FIXED_DT)
    assert.are.equal(Config.KILL_DROP_MAX_COUNT + Config.SHUTDOWN_EXTRA_DROP_COUNT, victim_drop_count(rt, "victim"))
  end)

  it("满 160 件上限时保留最旧强化优先淘汰语义", function()
    local world = LootDrop.new_world()
    local firstUpgrade = nil
    for i = 1, 159 do
      local drop = LootDrop.spawn(world, {
        source = "ice", rewardKind = "upgrade", rewardId = "blade_level", x = -100 + i, z = i,
      }, i * 0.01)
      if i == 1 then firstUpgrade = drop end
    end
    local heldDropAtCap = LootDrop.spawn(world, {
      source = "ice", rewardKind = "held", rewardId = "Snowball", x = 100, z = 100,
    }, 2.0)
    assert.are.equal(160, world.count)
    local _, evicted = LootDrop.spawn(world, {
      source = "kill", rewardKind = "upgrade", rewardId = "blade_count", x = 0, z = 0,
    }, 3.0)
    assert.are.equal(firstUpgrade.id, evicted.id)
    assert.is_not_nil(world.drops[heldDropAtCap.id])
  end)

  it("全场为手持物掉落时淘汰回退到最旧任意掉落且不突破 160 件上限", function()
    local world = LootDrop.new_world()
    local oldest = nil
    for i = 1, Config.MAX_WORLD_DROPS do
      local dropped = LootDrop.spawn(world, {
        source = "ice", rewardKind = "held", rewardId = "Snowball", x = -100 + i, z = i,
      }, i * 0.01)
      oldest = oldest or dropped.id
    end
    assert.are.equal(Config.MAX_WORLD_DROPS, world.count)
    local _, evicted = LootDrop.spawn(world, {
      source = "kill", rewardKind = "upgrade", rewardId = "blade_count", x = 0, z = 0,
    }, 3.0)
    assert.are.equal(oldest, evicted.id, "无强化可选时应回退淘汰最旧手持物掉落")
    assert.are.equal(Config.MAX_WORLD_DROPS, world.count)
  end)

  it("阵亡热路径零同步刷榜且同 tick HUD 下发至多一次", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 1973, perm_storage = {} })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("killer", "Killer")
    rt:on_player_join("victim_a", "VictimA")
    rt:on_player_join("victim_b", "VictimB")
    CombatTestHelpers.skip_tutorial(rt, "killer")
    CombatTestHelpers.skip_tutorial(rt, "victim_a")
    CombatTestHelpers.skip_tutorial(rt, "victim_b")
    CombatTestHelpers.gm_reset_stats(rt, "killer")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 19)
    for _, uid in ipairs({ "victim_a", "victim_b" }) do
      CombatTestHelpers.gm_reset_stats(rt, uid)
      CombatTestHelpers.gm_upgrade(rt, uid, "lv", 3)
      CombatTestHelpers.gm_break_all_blades(rt, uid)
    end
    CombatTestHelpers.wait_immunity_end(host, rt, { "killer", "victim_a", "victim_b" })
    CombatTestHelpers.gm_break_all_blades(rt, "victim_a")
    CombatTestHelpers.gm_break_all_blades(rt, "victim_b")
    for _, uid in ipairs({ "victim_a", "victim_b" }) do
      CombatTestHelpers.damage_player_to(host, rt, uid, 10, { allowClash = true })
    end
    CombatTestHelpers.wait_immunity_end(host, rt, { "killer" })
    CombatTestHelpers.park_other_players(host, rt, { killer = true, victim_a = true, victim_b = true })

    local killerSnap = rt:get_player_snapshot("killer")
    local aliveSlot = CombatTestHelpers.find_alive_blade_slot(killerSnap)
    assert.is_not_nil(aliveSlot)
    local now = host.ports.clock.now()
    local anchor = CombatTestHelpers.get_anchor(host, "killer")
    local ang = Geometry.slot_angle(Geometry.base_angle(anchor, now + Config.FIXED_DT * 0.5), aliveSlot, killerSnap.bladeCount)
    local dist = 2.0
    local victimX, victimZ = 0.0, 30.0
    host:set_player_position("killer", victimX - dist * math.cos(ang), 2.0, victimZ - dist * math.sin(ang))
    host:set_player_position("victim_a", victimX, 2.0, victimZ)
    host:set_player_position("victim_b", victimX, 2.0, victimZ)

    local beforeArchiveWrites = #host:get_archive_writes()
    local beforeUi = #host:get_ui_messages()
    local Probe = require("server.app.settlement_probe")
    Probe.arm(os.clock)
    host:tick_frames(rt, 1, Config.FIXED_DT)
    local sampled = Probe.stop()
    assert.are.equal(1, #sampled.tickMs)
    assert.are.equal(2, sampled.deaths)
    assert.are.equal(2, sampled.maxDeaths)
    assert.are.equal(Config.KILL_DROP_MATERIALIZE_PER_TICK, sampled.materialized)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("victim_a").state)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("victim_b").state)
    assert.are.equal(2, rt:get_player_snapshot("killer").killCount)
    assert.are.equal(0, #host:get_archive_writes() - beforeArchiveWrites)
    local killerUi = 0
    for i = beforeUi + 1, #host:get_ui_messages() do
      if host:get_ui_messages()[i].target == "killer" then
        killerUi = killerUi + 1
      end
    end
    assert.is_true(killerUi <= 1)
    assert.are.equal(1, killerUi, "同 tick 击杀者 HUD 应去重为一次")
    host:tick_frames(rt, 1, Config.FIXED_DT)
    assert.are.equal(Config.KILL_DROP_MAX_COUNT, victim_drop_count(rt, "victim_a"))
    assert.are.equal(Config.KILL_DROP_MAX_COUNT, victim_drop_count(rt, "victim_b"))
  end)

  it("房间关闭清空待物化队列，不会在新一轮开局刷出旧战利品", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 1974 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("killer", "K")
    rt:on_player_join("victim", "V")
    CombatTestHelpers.skip_tutorial(rt, "killer")
    CombatTestHelpers.skip_tutorial(rt, "victim")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 19)
    CombatTestHelpers.grant_kill_streak(host, rt, "victim", 5, { expireMultiKill = true })
    CombatTestHelpers.gm_upgrade(rt, "victim", "lv", 2)
    CombatTestHelpers.gm_upgrade(rt, "victim", "cnt", 1)
    CombatTestHelpers.gm_break_all_blades(rt, "victim")
    CombatTestHelpers.kill_by_pvp(host, rt, "killer", "victim", {
      x = 40.0, y = 2.0, z = 40.0, victimFixedPos = true,
    })
    assert.are.equal(Config.KILL_DROP_MATERIALIZE_PER_TICK, victim_drop_count(rt, "victim"))

    rt:on_close()
    local dropsAfterClose = victim_drop_count(rt, "victim")
    host:tick_frames(rt, 3, Config.FIXED_DT)
    assert.are.equal(dropsAfterClose, victim_drop_count(rt, "victim"))
  end)
end)

describe("blade100 客户端单帧反馈预算（特效音效与打击顿帧）", function()
  it("音效满池替换不同资源时同样受新建预算约束，同资源复用不额外创建", function()
    local FxPlayer = require("client.world_fx.api").FxPlayer
    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local VisualAssets = require("client.ui_kit.api").VisualAssets
    local adapter = MemoryWorldFxAdapter.new({ start_time = 1, local_user_id = "local" })
    local fxPlayer = FxPlayer.new(adapter)
    local pool = {}
    local importance = VisualAssets.FX_IMPORTANCE.NEARBY
    fxPlayer:begin_frame(1)
    fxPlayer:acquire_sound_slot(pool, 1, "audio_0", 0.1, 1, importance, 0, 2, 0)
    local before = #adapter:get_created_sounds_3d()
    fxPlayer:begin_frame(2)
    fxPlayer:acquire_sound_slot(pool, 1, "audio_0", 0.1, 2, importance, 1, 2, 0)
    assert.are.equal(before, #adapter:get_created_sounds_3d())
    for index = 1, 20 do
      fxPlayer:acquire_sound_slot(pool, 1, "audio_" .. index, 0.1, 2, importance, 0, 2, 0)
    end
    local created = #adapter:get_created_sounds_3d() - before
    assert.is_true(created > 0 and created <= Config.MAX_NEW_SOUNDS_PER_FRAME)
  end)

  it("单帧新建次要特效与音效不超过预算，核心本地反馈优先且超额当帧直接丢弃", function()
    local VisualAssets = require("client.ui_kit.api").VisualAssets
    local FxPlayer = require("client.world_fx.api").FxPlayer
    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 10.0, local_user_id = "local", local_pos = { x = 0, y = 2, z = 0 },
    })
    local fxPlayer = FxPlayer.new(adapter)
    local maxFx = Config.MAX_NEW_EFFECTS_PER_FRAME
    local maxSfx = Config.MAX_NEW_SOUNDS_PER_FRAME
    assert.is_true(maxFx >= 2)
    assert.is_true(maxSfx >= 2)

    adapter:set_time(10.0)
    fxPlayer:begin_frame(10.0)
    for i = 1, 20 do
      fxPlayer:handle_event({ type = "ice_break", iceId = "ice_" .. i, x = 5, z = 5 })
      fxPlayer:handle_event({ type = "blade_clash", playerA = "local", playerB = "enemy_" .. i, x = 1, z = 1 })
    end
    fxPlayer:handle_event({ type = "player_kill", killerId = "local", victimId = "far1", x = 30, z = 30, multiKillCount = 5 })
    local effects = adapter:get_created_effects()
    local effectsCreated = #effects
    local soundsCreated = #adapter:get_created_sounds_3d() + #adapter:get_local_sounds() + #adapter:get_created_sounds_2d()
    assert.is_true(effectsCreated > 0, "缺少可观测特效创建")
    assert.is_true(soundsCreated > 0, "缺少可观测音效创建")
    assert.is_true(effectsCreated <= maxFx)
    assert.is_true(soundsCreated <= maxSfx)
    assert.are.equal(VisualAssets.FX_ASSETS.player_kill.effectId, effects[effectsCreated].effectId)
    assert.is_true(#adapter:get_created_sounds_2d() > 0, "本地多杀播报不被次要音效挤掉")

    local createdFx2 = #adapter:get_created_effects()
    adapter:set_time(10.5)
    fxPlayer:begin_frame(10.5)
    fxPlayer:sweep_active_effects(10.5)
    assert.are.equal(createdFx2, #adapter:get_created_effects(), "超预算次要反馈不得在后续帧补播")
  end)

  it("帧耗时健康保留 45ms 打击顿帧，传入大于 33ms 的掉帧步长自动跳过", function()
    local BladeRenderer = require("client.world_fx.api").BladeRenderer
    local function make_renderer()
      local now = 1.0
      local world = {
        get_server_time = function() return now end,
        get_local_user_id = function() return "local" end,
        get_player_render_inputs = function() return {} end,
        get_local_position = function() return 0, 2, 0 end,
      }
      local visuals = {
        begin_frame = function() end, end_frame = function() end,
        apply_fresnel = function() end, sync_blade = function() end,
      }
      return BladeRenderer.new({ world = world, visuals = visuals })
    end

    local renderer = make_renderer()
    renderer:on_combat_fx({ type = "player_kill", killerId = "local", victimId = "e1" }, 1.0, true, false, 0.016)
    assert.is_near(1.045, renderer.hitstopEnd, 1e-9)

    local slow = make_renderer()
    slow:on_combat_fx({ type = "player_kill", killerId = "local", victimId = "e2" }, 2.0, true, false, 0.05)
    assert.are.equal(0.0, slow.hitstopEnd)
  end)
end)
