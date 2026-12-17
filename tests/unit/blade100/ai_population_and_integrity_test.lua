local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
local AiConfig = require("server.ai_bots.ai_config")
local Spawner = require("server.combat_arena.spawner")
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

local function step_ticks(host, rt, count)
  local dt = Config.FIXED_DT
  for _ = 1, count do
    host:advance(dt)
    if host.step_physics then
      host:step_physics(dt, rt)
    end
    rt:on_step(dt)
  end
end

local function list_bots(rt)
  local out = {}
  for uid, p in pairs(rt.players or {}) do
    if p and (p.isBot == true or Config.is_bot_user_id(uid)) then
      out[#out + 1] = p
    end
  end
  table.sort(out, function(a, b)
    return tostring(a.userId) < tostring(b.userId)
  end)
  return out
end

local function force_kill(rt, host, killer, victim)
  assert.is_not_nil(killer)
  assert.is_not_nil(victim)
  local savedPos = {}
  local parkIdx = 0
  for uid, p in pairs(rt.players or {}) do
    if uid ~= killer.userId and uid ~= victim.userId and p.state == Config.PLAYER_STATE.ALIVE then
      local px, py, pz = host.ports.world.get_player_position(uid)
      savedPos[uid] = { x = px, y = py, z = pz }
      parkIdx = parkIdx + 1
      local col = (parkIdx - 1) % 10
      local row = math.floor((parkIdx - 1) / 10)
      host:set_player_position(uid, -180.0 + col * 16.0, Config.SPAWN_DEFAULT_Y, -180.0 + row * 16.0)
    end
  end

  local kx, ky, kz = host.ports.world.get_player_position(killer.userId)
  local prevKillerInvul = killer.invulnerableEnd
  local prevKillerProt = killer.protectedEnd
  killer.invulnerableEnd = 0.0
  killer.protectedEnd = 0.0
  victim.invulnerableEnd = 0.0
  victim.protectedEnd = 0.0
  if Stats.count_alive_blades(killer) == 0 then
    Stats.refill_blades(killer)
  end
  victim.blades = {}
  for i = 1, victim.stats.bladeCount do
    victim.blades[i] = 0
  end
  victim.health = 1

  local guard = 0
  while victim.state == Config.PLAYER_STATE.ALIVE and guard < 30 do
    guard = guard + 1
    local ang = Geometry.base_angle(killer.anchor, host.ports.clock.now() + Config.FIXED_DT * 0.5)
    host:set_player_position(killer.userId, 0.0, Config.SPAWN_DEFAULT_Y, 45.0)
    host:set_player_position(victim.userId, 2.0 * math.cos(ang), Config.SPAWN_DEFAULT_Y, 45.0 + 2.0 * math.sin(ang))
    host:advance(Config.FIXED_DT)
    rt:on_step(Config.FIXED_DT)
  end
  assert.are.equal(Config.PLAYER_STATE.DEAD, victim.state)

  killer.invulnerableEnd = prevKillerInvul
  killer.protectedEnd = prevKillerProt
  if kx ~= nil then
    host:set_player_position(killer.userId, kx, ky or Config.SPAWN_DEFAULT_Y, kz)
  end
  for uid, pos in pairs(savedPos) do
    if pos.x ~= nil then
      host:set_player_position(uid, pos.x, pos.y or Config.SPAWN_DEFAULT_Y, pos.z)
    end
  end
end

describe("blade100 AI virtual entity isolation (R-060)", function()
  it("Bot 加入、升级、扣血、死亡、复活与离房全程不发个人 UI、不弹商品、不读写 perm 存档", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6001 })
    local rt = Runtime.new(host.ports, { aiEnabled = true })
    rt:set_ai_target_population(4)

    rt:on_player_join("real_1", "Alice")
    local bot = rt:spawn_bot({ tier = "standard", archetype = "farmer" })
    assert.is_not_nil(bot)
    assert.is_true(Config.is_bot_user_id(bot.userId))
    assert.is_true(Config.is_virtual_user_id(bot.userId))

    step_ticks(host, rt, 180)
    Stats.apply_upgrade(bot, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    force_kill(rt, host, rt:get_player("real_1"), bot)
    step_ticks(host, rt, 270)
    rt:on_player_leave(bot.userId)

    for _, msg in ipairs(host:get_ui_messages()) do
      if msg.target ~= "all" then
        assert.is_false(Config.is_bot_user_id(msg.target))
      end
    end

    for _, call in ipairs(host:get_prompt_goods_calls()) do
      assert.is_false(Config.is_bot_user_id(call.userId))
    end

    for _, uid in ipairs(host:get_perm_load_calls()) do
      assert.is_false(Config.is_bot_user_id(uid))
    end
    for _, rec in ipairs(host:get_perm_save_calls()) do
      assert.is_false(Config.is_bot_user_id(rec.userId))
    end
  end)
end)

describe("blade100 AI population backfill & graceful retire (R-062)", function()
  it("每 2.0s 节流补位（单批最多 4 个）直至达到水位，超额后优先在 10s 后淘汰 AOI 外非榜首 Bot 而不凭空删真人身边 Bot", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6002 })
    local rt = Runtime.new(host.ports, { aiEnabled = true })
    rt:set_ai_target_population(10)

    rt:on_player_join("real_1", "Alice")
    assert.are.equal(0, rt:get_bot_count())

    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS)
    local afterBatch1 = rt:get_bot_count()
    assert.is_true(afterBatch1 >= 1 and afterBatch1 <= AiConfig.MAX_SPAWN_PER_STEP)

    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS * 3)
    assert.are.equal(9, rt:get_bot_count())

    local bots = list_bots(rt)
    host:set_player_position("real_1", 0.0, 2.0, 0.0)
    local nearIds = {}
    local farIds = {}
    for i, b in ipairs(bots) do
      if i <= 5 then
        nearIds[b.userId] = true
        host:set_player_position(b.userId, 10.0 + i * 2.0, 2.0, 0.0)
      else
        farIds[b.userId] = true
        host:set_player_position(b.userId, 140.0 + (i - 5) * 4.0, 2.0, 140.0)
      end
    end

    rt:on_player_join("real_2", "Bob")
    rt:on_player_join("real_3", "Carol")
    host:set_player_position("real_2", 2.0, 2.0, 2.0)
    host:set_player_position("real_3", -2.0, 2.0, 2.0)

    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS)
    local function park_groups()
      local ni = 0
      for uid in pairs(nearIds) do
        ni = ni + 1
        if rt:get_player(uid) then
          local ang = ni * (math.pi * 2.0 / 5.0)
          host:set_player_position(uid, 18.0 * math.cos(ang), 2.0, 18.0 * math.sin(ang))
        end
      end
      local fi = 0
      for uid in pairs(farIds) do
        fi = fi + 1
        if rt:get_player(uid) then
          host:set_player_position(uid, 130.0 + fi * 12.0, 2.0, 150.0)
        end
      end
    end
    park_groups()

    for _ = 1, 6 do
      park_groups()
      step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS)
    end

    assert.are.equal(7, rt:get_bot_count())

    for uid in pairs(nearIds) do
      assert.is_not_nil(rt:get_player(uid))
    end
  end)

  it("超额状态下死亡的 Bot 优先直接退场不再复活", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6003 })
    local rt = Runtime.new(host.ports, { aiEnabled = true })
    rt:set_ai_target_population(3)

    rt:on_player_join("real_1", "Alice")
    local b1 = rt:spawn_bot({ tier = "novice", archetype = "farmer" })
    local b2 = rt:spawn_bot({ tier = "novice", archetype = "farmer" })
    assert.are.equal(2, rt:get_bot_count())

    rt:on_player_join("real_2", "Bob")
    force_kill(rt, host, rt:get_player("real_1"), b1)
    step_ticks(host, rt, 60)

    assert.is_nil(rt:get_player(b1.userId))
    assert.is_not_nil(rt:get_player(b2.userId))
    assert.are.equal(1, rt:get_bot_count())
  end)
end)

describe("blade100 AI ice target scaling (R-063)", function()
  it("混编房 Bot 计入冰封人口使冰块数显著高于单真人基线，且添加 GM 假人绝不抬高目标数", function()
    local dummyHost = FakeHost.new({ start_time = 0.0, seed = 6003 })
    local dummyRt = Runtime.new(dummyHost.ports, { aiEnabled = false })
    for i = 1, 8 do
      local id = "real_" .. i
      dummyRt:on_player_join(id, "Player" .. i)
      dummyHost:set_player_position(id, -70.0 + (i - 1) * 18.0, 0.0, -70.0)
    end
    local eightTarget = Spawner.target_ice_count(8)
    assert.is_true(Spawner.target_ice_count(13) > eightTarget)
    for _ = 1, 10 do
      dummyHost:tick_frames(dummyRt, 60, 1 / 30)
    end
    assert.are.equal(eightTarget, dummyRt:get_ice_block_count())

    for _ = 1, 5 do
      local res = dummyRt:on_gm_command("real_1", { action = "spawn_dummy", preset = "zero_blade" }, true)
      assert.is_true(res and res.ok)
    end
    for _ = 1, 5 do
      dummyHost:tick_frames(dummyRt, 60, 1 / 30)
    end
    assert.are.equal(eightTarget, dummyRt:get_ice_block_count())

    local host = FakeHost.new({ start_time = 0.0, seed = 6004 })
    local rt = Runtime.new(host.ports, { aiEnabled = false })

    rt:on_player_join("real_1", "Alice")
    for _ = 1, 29 do
      rt:spawn_bot({ tier = "standard", archetype = "farmer" })
    end
    assert.are.equal(29, rt:get_bot_count())

    local singleTarget = Spawner.target_ice_count(1)
    local expected = Spawner.target_ice_count(30)
    for _ = 1, 10 do
      host:tick_frames(rt, 60, 1 / 30)
    end
    local mixedCount = rt:get_ice_block_count()
    assert.is_true(mixedCount > singleTarget + 20 and mixedCount <= expected)
  end)
end)

describe("blade100 AI leader participation & global board zero-pollution (R-064)", function()
  it("Bot 击杀进入房间人屠榜并可成为 Leader 榜首，但绝不写入全服 dirtyKills/dirtyRespawns；默认真人杀 Bot 也不污染全服榜", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6005 })
    local rt = Runtime.new(host.ports, { aiEnabled = false })

    rt:on_player_join("real_1", "Alice")
    rt:on_player_join("real_2", "Bob")
    local botA = rt:spawn_bot({ tier = "elite", archetype = "hunter" })
    local botB = rt:spawn_bot({ tier = "novice", archetype = "farmer" })

    force_kill(rt, host, botA, botB)
    assert.are.equal(1, botA.killCount)
    assert.are.equal(botA.userId, rt:get_leader_user_id())
    assert.is_true(host:get_character(botA.userId).attrs.B_IsLeader)
    assert.are.equal(0, botA.dirtyKillDelta or 0)

    assert.is_false(Config.BOT_KILLS_COUNT_GLOBAL)
    rt:respawn_player(botB.userId, Config.RESPAWN_MODE.AUTO, host.ports.clock.now())
    assert.are.equal(0, botB.dirtyRespawnDelta or 0)

    force_kill(rt, host, rt:get_player("real_1"), botB)
    assert.are.equal(1, rt:get_player("real_1").killCount)
    assert.are.equal(0, rt:get_player("real_1").dirtyKillDelta or 0)

    step_ticks(host, rt, Config.BOARD_FLUSH_TICKS + 5)
    rt:on_player_leave("real_1")
    rt:on_close()

    for _, batch in ipairs(host:get_board_writes()) do
      for _, entry in ipairs(batch) do
        assert.is_false(Config.is_bot_user_id(entry.userId))
        if entry.userId == "real_1" and entry.board == "kill" then
          error("默认 BOT_KILLS_COUNT_GLOBAL = false 时，真人击杀 Bot 不应写入全服击杀榜")
        end
      end
    end
  end)
end)

describe("blade100 AI auto-respawn & liquidity rotation (R-065)", function()
  it("Bot 死亡掉落 LootDrop 并走 Dead 倒计时自动复活，多次复活达到流动性阈值后退房并由新 Bot 补位", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6006 })
    local rt = Runtime.new(host.ports, { aiEnabled = true })
    rt:set_ai_target_population(2)

    rt:on_player_join("real_1", "Alice")
    local bot = rt:spawn_bot({ tier = "standard", archetype = "farmer" })
    local originalUid = bot.userId
    assert.are.equal(1, rt:get_bot_count())

    local realPlayer = rt:get_player("real_1")
    realPlayer.invulnerableEnd = 0.0
    realPlayer.protectedEnd = 0.0
    bot.invulnerableEnd = 0.0
    bot.protectedEnd = 0.0
    Stats.apply_upgrade(bot, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    bot.health = 1
    for i = 1, bot.stats.bladeCount do
      bot.blades[i] = 0
    end
    host:set_player_position("real_1", 0.0, Config.SPAWN_DEFAULT_Y, 30.0)
    host:set_player_position(originalUid, 2.0, Config.SPAWN_DEFAULT_Y, 30.0)
    for _ = 1, 45 do
      step_ticks(host, rt, 1)
      if bot.state == Config.PLAYER_STATE.DEAD then
        break
      end
      host:set_player_position(originalUid, 2.0, Config.SPAWN_DEFAULT_Y, 30.0)
    end
    assert.are.equal(Config.PLAYER_STATE.DEAD, bot.state)
    assert.is_not_nil(next(host:get_world_drops()))

    step_ticks(host, rt, 270)
    assert.is_not_nil(rt:get_player(originalUid))
    assert.are.equal(Config.PLAYER_STATE.ALIVE, bot.state)
    assert.are.equal(1, bot.respawnCount)

    local rotated = false
    for _ = 1, 16 do
      local cur = rt:get_player(originalUid)
      if not cur then
        rotated = true
        break
      end
      force_kill(rt, host, rt:get_player("real_1"), cur)
      local waitSec = Stats.respawn_wait_seconds(cur.respawnCount, 0) + 1.5
      local waitTicks = math.ceil(waitSec * Config.TICK_RATE)
      step_ticks(host, rt, waitTicks)
      if not rt:get_player(originalUid) then
        rotated = true
        break
      end
    end

    assert.is_true(rotated)
    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS + 5)
    assert.are.equal(1, rt:get_bot_count())
    local botsNow = list_bots(rt)
    assert.are.equal(1, #botsNow)
    assert.are_not.equal(originalUid, botsNow[1].userId)
  end)
end)

describe("blade100 AI full-pipeline determinism (R-068)", function()
  it("相同种子运行两套独立 Runtime（含 Bot 填房与步进 120 ticks），最终 Bot 列表、意图与坐标完全一致", function()
    local function run_simulation(seed)
      local host = FakeHost.new({ start_time = 0.0, seed = seed })
      local rt = Runtime.new(host.ports, { aiEnabled = true })
      rt:set_ai_target_population(12)
      rt:on_player_join("real_1", "Alice")
      host:set_player_position("real_1", 0.0, 2.0, 0.0)

      step_ticks(host, rt, 120)

      local snapshot = {}
      local bots = list_bots(rt)
      for i, b in ipairs(bots) do
        local x, y, z = host.ports.world.get_player_position(b.userId)
        local intent = nil
        if rt.botManager and rt.botManager.bots and rt.botManager.bots[b.userId] then
          local rec = rt.botManager.bots[b.userId]
          intent = rec.aiState and (rec.aiState.currentIntent or rec.aiState.intent) or rec.intent
        end
        snapshot[i] = {
          userId = b.userId,
          displayName = b.displayName,
          state = b.state,
          health = b.health,
          x = x,
          y = y,
          z = z,
          intent = intent,
        }
      end
      return snapshot
    end

    local snapA = run_simulation(202601)
    local snapB = run_simulation(202601)

    assert.is_true(#snapA > 0)
    assert.are.equal(#snapA, #snapB)
    for i = 1, #snapA do
      assert.are.equal(snapA[i].userId, snapB[i].userId)
      assert.are.equal(snapA[i].displayName, snapB[i].displayName)
      assert.are.equal(snapA[i].state, snapB[i].state)
      assert.are.equal(snapA[i].health, snapB[i].health)
      assert.are.equal(snapA[i].intent, snapB[i].intent)
      assert.is_near(snapA[i].x, snapB[i].x, 1e-9)
      assert.is_near(snapA[i].y, snapB[i].y, 1e-9)
      assert.is_near(snapA[i].z, snapB[i].z, 1e-9)
    end
  end)
end)

describe("blade100 BotManager direct behavior: round-robin cursor", function()
  it("动态移除 Bot 后轮询游标不越界且覆盖剩余全部 Bot，同时不再挂接假人 AI 大脑路径", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 202609 })
    local rt = Runtime.new(host.ports, { aiEnabled = true })
    rt:on_player_join("op", "Operator")
    host:set_player_position("op", 0.0, 2.0, 0.0)

    assert.is_nil(rt.botManager.dummyBrains)
    assert.is_nil(rt.botManager.has_dummy_brains)
    assert.is_nil(rt.botManager.toggle_dummy_brain)
    assert.is_nil(rt.botManager.on_dummy_removed)
    assert.is_nil(rt.botManager.ports.set_dummy_patrol)
    assert.is_nil(rt.botManager.ports.get_dummy)
    assert.is_nil(rt.botManager.ports.list_dummy_ids)
    assert.is_nil(rt.gmSandbox.set_dummy_patrol)
    assert.is_nil(rt.gmSandbox.ports.set_ai_enabled)
    assert.is_nil(rt.gmSandbox.ports.toggle_dummy_brain)

    local origStepTick = rt.botManager.step_tick
    local lastThinks = 0
    rt.botManager.step_tick = function(mgr, ...)
      lastThinks = origStepTick(mgr, ...)
      assert.is_true(lastThinks <= AiConfig.MAX_THINKS_PER_TICK)
      return lastThinks
    end

    local spawned = {}
    for i = 1, 20 do
      local p = rt:spawn_bot({ tier = "elite" })
      assert.is_not_nil(p)
      spawned[i] = p.userId
    end
    step_ticks(host, rt, 1)
    assert.is_true(lastThinks > 0 and lastThinks <= AiConfig.MAX_THINKS_PER_TICK)
    assert.is_true(rt.botManager.roundRobinCursor >= 1 and rt.botManager.roundRobinCursor <= rt:get_bot_count())

    for i = 1, 10 do
      rt:on_player_leave(spawned[i])
      assert.is_nil(rt:get_player_snapshot(spawned[i]))
    end
    assert.are.equal(10, rt:get_bot_count())
    assert.is_true(rt.botManager.roundRobinCursor >= 1 and rt.botManager.roundRobinCursor <= 10)
    step_ticks(host, rt, 6)
    assert.is_true(lastThinks <= AiConfig.MAX_THINKS_PER_TICK)
  end)
end)

describe("blade100 GM 靶场 AI 清场水位同步与 reset_sandbox 边界", function()
  local function find_latest_gm_ack(host, userId)
    local msgs = host:get_ui_messages()
    for i = #msgs, 1, -1 do
      local m = msgs[i]
      if m.target == userId and type(m.payload) == "table" and m.payload.kind == "gm_ack" then
        return m.payload
      end
    end
    return nil
  end

  it("ai_clear_bots 立即清空全部 AI 蛋仔并归零目标人数、ACK 附带 target=0、后续多帧不再填房，重设非零水位后恢复填房；旧 AI 指令一律 unknown_action", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 202610 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 15 })
    rt:on_player_join("op", "Operator")
    host:set_player_position("op", 0.0, Config.SPAWN_DEFAULT_Y, 0.0)

    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS * 3)
    local beforeBots = rt:get_bot_count()
    assert.is_true(beforeBots > 0)

    local clearRes = rt:on_gm_command("op", { action = "ai_clear_bots" }, true)
    assert.is_true(clearRes.ok)
    assert.are.equal(beforeBots, clearRes.removed)
    assert.are.equal(0, clearRes.targetPopulation)
    assert.are.equal(0, rt:get_bot_count())
    assert.are.equal(0, rt.botManager:get_target_population())

    local clearAck = find_latest_gm_ack(host, "op")
    assert.is_not_nil(clearAck)
    assert.is_true(clearAck.ok)
    assert.are.equal("ai_clear_bots", clearAck.action)
    assert.are.equal(0, clearAck.target)

    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS * 4)
    assert.are.equal(0, rt:get_bot_count())
    assert.are.equal(0, rt.botManager:get_target_population())

    local targetRes = rt:on_gm_command("op", { action = "ai_set_target", count = 15 }, true)
    assert.is_true(targetRes.ok)
    assert.are.equal(15, targetRes.targetPopulation)
    local targetAck = find_latest_gm_ack(host, "op")
    assert.is_not_nil(targetAck)
    assert.is_true(targetAck.ok)
    assert.are.equal("ai_set_target", targetAck.action)
    assert.are.equal(15, targetAck.target)

    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS * 2)
    assert.is_true(rt:get_bot_count() > 0)

    for _, legacyPayload in ipairs({
      { action = "ai_set_enabled", enabled = "on" },
      { action = "ai_set_enabled", enabled = "off" },
      { action = "ai_toggle_dummy_brain", enabled = "toggle" },
    }) do
      local res = rt:on_gm_command("op", legacyPayload, true)
      assert.is_false(res.ok)
      assert.are.equal("unknown_action", res.reason)
      local errAck = find_latest_gm_ack(host, "op")
      assert.is_not_nil(errAck)
      assert.is_false(errAck.ok)
      assert.are.equal("unknown_action", errAck.reason)
    end
  end)

  it("reset_sandbox 仅清理假人、GM 生成物并重置玩家自身，不移除 AI 蛋仔也不改变目标人数水位", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 202611 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 15 })
    rt:on_player_join("op", "Operator")
    host:set_player_position("op", 0.0, Config.SPAWN_DEFAULT_Y, 0.0)

    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS * 2)
    local botsBefore = list_bots(rt)
    local botCountBefore = #botsBefore
    assert.is_true(botCountBefore > 0)

    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "normal" }, true).ok)
    local iceRes = rt:on_gm_command("op", { action = "spawn_ice", kind = "rare" }, true)
    assert.is_true(iceRes.ok)
    assert.is_not_nil(host:get_ice_blocks()[iceRes.iceId])
    assert.is_true(rt:on_gm_command("op", { action = "upgrade_stat", stat = "lv" }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "give_held_item", itemId = Config.HELD_ITEM.SNOWBALL }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "add_kill" }, true).ok)

    local resetRes = rt:on_gm_command("op", { action = "reset_sandbox" }, true)
    assert.is_true(resetRes.ok)

    local op = rt:get_player("op")
    assert.are.equal(0, rt:get_dummy_count())
    assert.is_nil(host:get_ice_blocks()[iceRes.iceId])
    assert.are.equal(0, op.runStats.lv)
    assert.are.equal("", op.heldItem)
    assert.are.equal(0, op.killCount)

    assert.are.equal(botCountBefore, rt:get_bot_count())
    assert.are.equal(15, rt.botManager:get_target_population())
    for _, bot in ipairs(botsBefore) do
      assert.is_not_nil(rt:get_player(bot.userId))
    end
  end)
end)

describe("blade100 AI combat status end-to-end via Runtime + FakeHost (#104)", function()
  it("保护期 Bot 禁战转向发育；获得护盾无敌后对更强对手发动进攻传送并在落地 0.2s 保护期继续无敌进攻", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 6104 })
    local rt = Runtime.new(host.ports, { aiEnabled = true })
    rt:set_ai_target_population(2)

    rt:on_player_join("real_titan", "Titan")
    local titan = rt:get_player("real_titan")
    titan.protectedEnd = 0.0
    titan.invulnerableEnd = 0.0
    for _ = 1, 5 do
      Stats.apply_upgrade(titan, Config.UPGRADE_TYPE.BLADE_LEVEL, host.ports.clock.now())
    end
    for _ = 1, 3 do
      Stats.apply_upgrade(titan, Config.UPGRADE_TYPE.BLADE_COUNT, host.ports.clock.now())
    end
    Stats.refill_blades(titan)

    local bot = rt:spawn_bot({ tier = "elite", archetype = "brawler" })
    assert.is_true((bot.protectedEnd or 0.0) > host.ports.clock.now() + 1.0)
    assert.are.equal(0.0, bot.invulnerableEnd or 0.0)

    host:set_player_position(bot.userId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("real_titan", 10.5, Config.SPAWN_DEFAULT_Y, -35.0)
    step_ticks(host, rt, 6)

    local botRec = rt.botManager.bots[bot.userId]
    assert.is_not_nil(botRec)
    assert.are_not.equal(AiConfig.INTENT.ENGAGE, botRec.aiState.currentIntent)

    Stats.apply_invulnerable_state(bot, Config.INVULNERABLE_SHIELD_DURATION, host.ports.clock.now())
    assert.is_true((bot.invulnerableEnd or 0.0) > host.ports.clock.now() + 8.0)
    assert.are.equal(0.0, bot.protectedEnd or 0.0)
    bot.heldItem = Config.HELD_ITEM.TELEPORT
    botRec.aiState.intentStartTime = 0.0
    botRec.aiState.lastItemCastTime = -999.0
    host:set_player_position(bot.userId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("real_titan", 10.5, Config.SPAWN_DEFAULT_Y, -35.0)

    step_ticks(host, rt, 6)
    assert.are.equal(AiConfig.INTENT.ENGAGE, botRec.aiState.currentIntent)
    assert.are.equal("", bot.heldItem)
    local bxAfterTp, _, _ = host.ports.world.get_player_position(bot.userId)
    assert.is_true(bxAfterTp > 5.0, "expected offensive teleport toward +X titan, got x=" .. tostring(bxAfterTp))
    assert.is_true((bot.protectedEnd or 0.0) > host.ports.clock.now())

    step_ticks(host, rt, 3)
    assert.are.equal(AiConfig.INTENT.ENGAGE, botRec.aiState.currentIntent)
  end)

  it("Runtime 端到端：普通 Bot 遇开盾无敌玩家避让逃跑且不空放震撼弹，遇保护玩家不逃跑亦不空放震撼弹", function()
    local host = FakeHost.new({ start_time = 20.0, seed = 6105 })
    local rt = Runtime.new(host.ports, { aiEnabled = true })
    rt:set_ai_target_population(2)

    rt:on_player_join("real_shield", "ShieldHero")
    local hero = rt:get_player("real_shield")
    local bot = rt:spawn_bot({ tier = "standard", archetype = "brawler" })
    bot.protectedEnd = 0.0
    bot.invulnerableEnd = 0.0
    bot.heldItem = Config.HELD_ITEM.FLASHBANG

    Stats.apply_invulnerable_state(hero, Config.INVULNERABLE_SHIELD_DURATION, host.ports.clock.now())
    host:set_player_position(bot.userId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("real_shield", 8.0, Config.SPAWN_DEFAULT_Y, -35.0)
    step_ticks(host, rt, 10)

    local botRec = rt.botManager.bots[bot.userId]
    assert.are.equal(AiConfig.INTENT.FLEE, botRec.aiState.currentIntent)
    assert.are.equal(Config.HELD_ITEM.FLASHBANG, bot.heldItem)
    local bxFlee, _, _ = host.ports.world.get_player_position(bot.userId)
    assert.is_true(bxFlee < -0.5, "expected bot to move away from +X invulnerable hero, got x=" .. tostring(bxFlee))

    hero.invulnerableEnd = 0.0
    hero.protectedEnd = host.ports.clock.now() + 4.0
    botRec.aiState.intentStartTime = 0.0
    host:set_player_position(bot.userId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("real_shield", 8.0, Config.SPAWN_DEFAULT_Y, -35.0)
    step_ticks(host, rt, 10)

    assert.are_not.equal(AiConfig.INTENT.FLEE, botRec.aiState.currentIntent)
    assert.are.equal(Config.HELD_ITEM.FLASHBANG, bot.heldItem)
  end)
end)
