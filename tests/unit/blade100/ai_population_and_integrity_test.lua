local Config = require("common.kernel.api").Config
local Stats = require("common.kernel.api").Stats
local FX = require("common.protocol.api").Protocol.FX_EVENT_TYPE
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
  local snap = rt:get_room_snapshot()
  for uid, p in pairs(snap.players) do
    if p and (p.isBot == true or Config.is_bot_user_id(uid)) then
      out[#out + 1] = p
    end
  end
  table.sort(out, function(a, b)
    return tostring(a.userId) < tostring(b.userId)
  end)
  return out
end

local function force_kill_by_real(rt, host, killerUid, victimUid)
  assert.is_not_nil(rt:get_player_snapshot(killerUid))
  assert.is_not_nil(rt:get_player_snapshot(victimUid))

  local savedPos = {}
  local parkIdx = 0
  local snap0 = rt:get_room_snapshot()
  for uid, p in pairs(snap0.players) do
    if uid ~= killerUid and uid ~= victimUid and p.state == Config.PLAYER_STATE.ALIVE then
      local px, py, pz = host.ports.world.get_player_position(uid)
      savedPos[uid] = { x = px, y = py, z = pz }
      parkIdx = parkIdx + 1
      local col = (parkIdx - 1) % 10
      local row = math.floor((parkIdx - 1) / 10)
      host:set_player_position(uid, -180.0 + col * 16.0, Config.SPAWN_DEFAULT_Y, -180.0 + row * 16.0)
    end
  end

  local kx, ky, kz = host.ports.world.get_player_position(killerUid)
  assert.is_true(rt:on_gm_command(killerUid, { action = "max_all_stats" }, true).ok)
  assert.is_true(rt:on_gm_command(killerUid, { action = "apply_shield" }, true).ok)

  local vSnap = rt:get_player_snapshot(victimUid)
  if vSnap and vSnap.isProtected then
    local remain = math.max(0.0, (vSnap.protectedEnd or 0.0) - host.ports.clock.now())
    local waitTicks = math.ceil(remain * Config.TICK_RATE) + 2
    for _ = 1, waitTicks do
      host:set_player_position(killerUid, 0.0, Config.SPAWN_DEFAULT_Y, 45.0)
      host:set_player_position(victimUid, 15.0, Config.SPAWN_DEFAULT_Y, 45.0)
      host:advance(Config.FIXED_DT)
      rt:on_step(Config.FIXED_DT)
    end
  end

  local guard = 0
  while guard < 120 do
    local cur = rt:get_player_snapshot(victimUid)
    if (not cur) or cur.state == Config.PLAYER_STATE.DEAD then
      break
    end
    guard = guard + 1
    host:set_player_position(killerUid, 0.0, Config.SPAWN_DEFAULT_Y, 45.0)
    host:set_player_position(victimUid, 2.0, Config.SPAWN_DEFAULT_Y, 45.0)
    host:advance(Config.FIXED_DT)
    rt:on_step(Config.FIXED_DT)
  end
  local finalVic = rt:get_player_snapshot(victimUid)
  assert.is_true(finalVic == nil or finalVic.state == Config.PLAYER_STATE.DEAD)

  if kx ~= nil then
    host:set_player_position(killerUid, kx, ky or Config.SPAWN_DEFAULT_Y, kz)
  end
  for uid, pos in pairs(savedPos) do
    if pos.x ~= nil then
      host:set_player_position(uid, pos.x, pos.y or Config.SPAWN_DEFAULT_Y, pos.z)
    end
  end
end

local function feed_bot_drop(rt, host, botUid, rewardKind, rewardId, rewardType)
  local bx, by, bz = host.ports.world.get_player_position(botUid)
  rt.arena:spawn_drop({
    source = "ice",
    rewardKind = rewardKind,
    rewardId = rewardId,
    rewardType = rewardType,
    originX = bx,
    originZ = bz,
    x = bx,
    y = by or Config.SPAWN_DEFAULT_Y,
    z = bz,
    pickupLockSec = 0.0,
    ttlSec = 30.0,
  }, host.ports.clock.now())
  host:advance(Config.FIXED_DT)
  rt:on_step(Config.FIXED_DT)
end

local function force_kill_bot_duel(rt, host, killerBot, victimBot)
  assert.is_not_nil(killerBot)
  assert.is_not_nil(victimBot)
  local killerUid = killerBot.userId
  local victimUid = victimBot.userId
  for _ = 1, 5 do
    host:set_player_position(killerUid, 0.0, Config.SPAWN_DEFAULT_Y, 45.0)
    host:set_player_position(victimUid, 25.0, Config.SPAWN_DEFAULT_Y, 45.0)
    feed_bot_drop(rt, host, killerUid, "upgrade", "blade_level", Config.UPGRADE_TYPE.BLADE_LEVEL)
  end
  for _ = 1, 4 do
    host:set_player_position(killerUid, 0.0, Config.SPAWN_DEFAULT_Y, 45.0)
    host:set_player_position(victimUid, 25.0, Config.SPAWN_DEFAULT_Y, 45.0)
    feed_bot_drop(rt, host, killerUid, "upgrade", "blade_count", Config.UPGRADE_TYPE.BLADE_COUNT)
  end

  local vSnap = rt:get_player_snapshot(victimUid)
  local kSnap = rt:get_player_snapshot(killerUid)
  local maxProtEnd = math.max(vSnap and vSnap.protectedEnd or 0.0, kSnap and kSnap.protectedEnd or 0.0)
  if maxProtEnd > host.ports.clock.now() then
    local waitTicks = math.ceil((maxProtEnd - host.ports.clock.now()) * Config.TICK_RATE) + 2
    for _ = 1, waitTicks do
      host:set_player_position(killerUid, 0.0, Config.SPAWN_DEFAULT_Y, 45.0)
      host:set_player_position(victimUid, 15.0, Config.SPAWN_DEFAULT_Y, 45.0)
      host:advance(Config.FIXED_DT)
      rt:on_step(Config.FIXED_DT)
    end
  end

  local guard = 0
  while guard < 180 do
    local cur = rt:get_player_snapshot(victimUid)
    if (not cur) or cur.state == Config.PLAYER_STATE.DEAD then
      break
    end
    guard = guard + 1
    host:set_player_position(killerUid, 0.0, Config.SPAWN_DEFAULT_Y, 45.0)
    host:set_player_position(victimUid, 2.0, Config.SPAWN_DEFAULT_Y, 45.0)
    host:advance(Config.FIXED_DT)
    rt:on_step(Config.FIXED_DT)
  end
  assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot(victimUid).state)
end

describe("blade100 AI virtual entity isolation (R-060)", function()
  it("Bot 加入、升级、扣血、阵亡、复活与离房全程不发个人 UI、不弹商品、不读写 perm 持久化数据", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6001 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 4 })

    rt:on_player_join("real_1", "Alice")
    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS)
    local botIds = rt:get_room_snapshot().ai.botIds
    assert.is_true(#botIds >= 1)
    local botUid = botIds[1]
    assert.is_true(Config.is_bot_user_id(botUid))
    assert.is_true(Config.is_virtual_user_id(botUid))

    step_ticks(host, rt, 180)
    local bx, by, bz = host.ports.world.get_player_position(botUid)
    rt.arena:spawn_drop({
      source = "ice",
      rewardKind = "upgrade",
      rewardId = "blade_level",
      rewardType = Config.UPGRADE_TYPE.BLADE_LEVEL,
      originX = bx,
      originZ = bz,
      x = bx,
      y = by,
      z = bz,
      pickupLockSec = 0.0,
      ttlSec = 30.0,
    }, host.ports.clock.now())
    step_ticks(host, rt, 3)

    force_kill_by_real(rt, host, "real_1", botUid)
    step_ticks(host, rt, 270)
    rt:on_player_leave(botUid)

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
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 10 })

    rt:on_player_join("real_1", "Alice")
    assert.are.equal(0, rt:get_room_snapshot().counts.bots)

    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS)
    local afterBatch1 = rt:get_room_snapshot().counts.bots
    assert.is_true(afterBatch1 >= 1 and afterBatch1 <= AiConfig.MAX_SPAWN_PER_STEP)

    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS * 3)
    assert.are.equal(9, rt:get_room_snapshot().counts.bots)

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
        if rt:get_player_snapshot(uid) then
          local ang = ni * (math.pi * 2.0 / 5.0)
          host:set_player_position(uid, 18.0 * math.cos(ang), 2.0, 18.0 * math.sin(ang))
        end
      end
      local fi = 0
      for uid in pairs(farIds) do
        fi = fi + 1
        if rt:get_player_snapshot(uid) then
          host:set_player_position(uid, 130.0 + fi * 12.0, 2.0, 150.0)
        end
      end
    end
    park_groups()

    for _ = 1, 6 do
      park_groups()
      step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS)
    end

    assert.are.equal(7, rt:get_room_snapshot().counts.bots)

    for uid in pairs(nearIds) do
      assert.is_not_nil(rt:get_player_snapshot(uid))
    end
  end)

  it("超额状态下阵亡的 Bot 优先直接退场不再复活", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6003 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 3 })

    rt:on_player_join("real_1", "Alice")
    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS)
    local botIds = rt:get_room_snapshot().ai.botIds
    assert.are.equal(2, #botIds)
    local b1Uid, b2Uid = botIds[1], botIds[2]

    rt:on_player_join("real_2", "Bob")
    force_kill_by_real(rt, host, "real_1", b1Uid)
    step_ticks(host, rt, 60)

    assert.is_nil(rt:get_player_snapshot(b1Uid))
    assert.is_not_nil(rt:get_player_snapshot(b2Uid))
    assert.are.equal(1, rt:get_room_snapshot().counts.bots)
  end)
end)

describe("blade100 AI ice target scaling (R-063)", function()
  it("混编房 Bot 计入冰块目标人数使冰块数显著高于单真人基线，且添加 GM 假人绝不抬高目标数", function()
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
    assert.are.equal(eightTarget, dummyRt:get_room_snapshot().counts.iceBlocks)

    for _ = 1, 5 do
      local res = dummyRt:on_gm_command("real_1", { action = "spawn_dummy", preset = "zero_blade" }, true)
      assert.is_true(res and res.ok)
    end
    for _ = 1, 5 do
      dummyHost:tick_frames(dummyRt, 60, 1 / 30)
    end
    assert.are.equal(eightTarget, dummyRt:get_room_snapshot().counts.iceBlocks)

    local host = FakeHost.new({ start_time = 0.0, seed = 6004 })
    local rt = Runtime.new(host.ports, { aiEnabled = false })

    rt:on_player_join("real_1", "Alice")
    for _ = 1, 29 do
      rt:spawn_bot({ tier = "standard", archetype = "farmer" })
    end
    assert.are.equal(29, rt:get_room_snapshot().counts.bots)

    local singleTarget = Spawner.target_ice_count(1)
    local expected = Spawner.target_ice_count(30)
    for _ = 1, 10 do
      host:tick_frames(rt, 60, 1 / 30)
    end
    local mixedCount = rt:get_room_snapshot().counts.iceBlocks
    assert.is_true(mixedCount > singleTarget + 20 and mixedCount <= expected)
  end)
end)

describe("blade100 AI leader participation & global board zero-pollution (R-064)", function()
  it("Bot 击杀进入房间人屠榜并可成为 Leader 榜首，但绝不写入全服 dirtyKills/dirtyRespawns；默认真人杀 Bot 也不污染全服榜", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6005 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 4 })

    rt:on_player_join("real_1", "Alice")
    rt:on_player_join("real_2", "Bob")
    local botA = rt:spawn_bot({ tier = "elite", archetype = "hunter" })
    local botB = rt:spawn_bot({ tier = "novice", archetype = "farmer" })

    force_kill_bot_duel(rt, host, botA, botB)
    local botASnap = rt:get_player_snapshot(botA.userId)
    assert.are.equal(1, botASnap.killCount)
    assert.are.equal(botA.userId, rt:get_room_snapshot().leaderUserId)
    assert.is_true(host:get_character(botA.userId).attrs.B_IsLeader)
    assert.are.equal(0, botASnap.dirtyKillDelta or 0)

    assert.is_false(Config.BOT_KILLS_COUNT_GLOBAL)
    local autoWaitTicks = math.ceil((Stats.respawn_wait_seconds(0, 0) + 1.5) * Config.TICK_RATE)
    step_ticks(host, rt, autoWaitTicks)
    local botBSnap = rt:get_player_snapshot(botB.userId)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, botBSnap.state)
    assert.are.equal(0, botBSnap.dirtyRespawnDelta or 0)

    force_kill_by_real(rt, host, "real_1", botB.userId)
    local real1Snap = rt:get_player_snapshot("real_1")
    assert.are.equal(1, real1Snap.killCount)
    assert.are.equal(0, real1Snap.dirtyKillDelta or 0)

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
  it("Bot 阵亡掉落 LootDrop 并走 Dead 倒计时免费复活，多次复活达到流动性阈值后退房并由新 Bot 补位", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6006 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 2 })

    rt:on_player_join("real_1", "Alice")
    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS)
    local botIds = rt:get_room_snapshot().ai.botIds
    assert.are.equal(1, #botIds)
    local originalUid = botIds[1]
    assert.are.equal(1, rt:get_room_snapshot().counts.bots)

    local bx, by, bz = host.ports.world.get_player_position(originalUid)
    rt.arena:spawn_drop({
      source = "ice",
      rewardKind = "upgrade",
      rewardId = "blade_level",
      rewardType = Config.UPGRADE_TYPE.BLADE_LEVEL,
      originX = bx,
      originZ = bz,
      x = bx,
      y = by,
      z = bz,
      pickupLockSec = 0.0,
      ttlSec = 30.0,
    }, host.ports.clock.now())
    step_ticks(host, rt, 3)
    assert.is_true(rt:get_player_snapshot(originalUid).runStats.lv >= 1)

    force_kill_by_real(rt, host, "real_1", originalUid)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot(originalUid).state)
    assert.is_not_nil(next(host:get_world_drops()))

    step_ticks(host, rt, 270)
    local revived = rt:get_player_snapshot(originalUid)
    assert.is_not_nil(revived)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, revived.state)
    assert.are.equal(1, revived.respawnCount)

    local rotated = false
    for _ = 1, 16 do
      local cur = rt:get_player_snapshot(originalUid)
      if not cur then
        rotated = true
        break
      end
      force_kill_by_real(rt, host, "real_1", originalUid)
      local afterKill = rt:get_player_snapshot(originalUid)
      if not afterKill then
        rotated = true
        break
      end
      local waitSec = Stats.respawn_wait_seconds(afterKill.respawnCount, 0) + 1.5
      local waitTicks = math.ceil(waitSec * Config.TICK_RATE)
      step_ticks(host, rt, waitTicks)
      if not rt:get_player_snapshot(originalUid) then
        rotated = true
        break
      end
    end

    assert.is_true(rotated)
    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS + 5)
    assert.are.equal(1, rt:get_room_snapshot().counts.bots)
    local botsNow = list_bots(rt)
    assert.are.equal(1, #botsNow)
    assert.are_not.equal(originalUid, botsNow[1].userId)
  end)
end)

describe("blade100 AI full-pipeline determinism (R-068)", function()
  it("相同种子运行两套独立 Runtime（含 Bot 填房与步进 120 ticks），最终 Bot 列表、意图与坐标完全一致", function()
    local function run_simulation(seed)
      local host = FakeHost.new({ start_time = 0.0, seed = seed })
      local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 12 })
      rt:on_player_join("real_1", "Alice")
      host:set_player_position("real_1", 0.0, 2.0, 0.0)

      step_ticks(host, rt, 120)

      local snapshot = {}
      local roomSnap = rt:get_room_snapshot()
      local bots = list_bots(rt)
      for i, b in ipairs(bots) do
        local x, y, z = host.ports.world.get_player_position(b.userId)
        local botAi = roomSnap.ai.bots[b.userId]
        snapshot[i] = {
          userId = b.userId,
          displayName = botAi and botAi.displayName or b.name,
          state = b.state,
          health = b.health,
          x = x,
          y = y,
          z = z,
          intent = botAi and botAi.currentIntent or nil,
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
    assert.is_true(rt.botManager.roundRobinCursor >= 1 and rt.botManager.roundRobinCursor <= rt:get_room_snapshot().counts.bots)

    for i = 1, 10 do
      rt:on_player_leave(spawned[i])
      assert.is_nil(rt:get_player_snapshot(spawned[i]))
    end
    assert.are.equal(10, rt:get_room_snapshot().counts.bots)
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
    local beforeBots = rt:get_room_snapshot().counts.bots
    assert.is_true(beforeBots > 0)

    local clearRes = rt:on_gm_command("op", { action = "ai_clear_bots" }, true)
    assert.is_true(clearRes.ok)
    assert.are.equal(beforeBots, clearRes.removed)
    assert.are.equal(0, clearRes.targetPopulation)
    local afterClearSnap = rt:get_room_snapshot()
    assert.are.equal(0, afterClearSnap.counts.bots)
    assert.are.equal(0, afterClearSnap.ai.targetPopulation)

    local clearAck = find_latest_gm_ack(host, "op")
    assert.is_not_nil(clearAck)
    assert.is_true(clearAck.ok)
    assert.are.equal("ai_clear_bots", clearAck.action)
    assert.are.equal(0, clearAck.target)

    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS * 4)
    local stillZeroSnap = rt:get_room_snapshot()
    assert.are.equal(0, stillZeroSnap.counts.bots)
    assert.are.equal(0, stillZeroSnap.ai.targetPopulation)

    local targetRes = rt:on_gm_command("op", { action = "ai_set_target", count = 15 }, true)
    assert.is_true(targetRes.ok)
    assert.are.equal(15, targetRes.targetPopulation)
    local targetAck = find_latest_gm_ack(host, "op")
    assert.is_not_nil(targetAck)
    assert.is_true(targetAck.ok)
    assert.are.equal("ai_set_target", targetAck.action)
    assert.are.equal(15, targetAck.target)

    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS * 2)
    assert.is_true(rt:get_room_snapshot().counts.bots > 0)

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

    local afterResetSnap = rt:get_room_snapshot()
    local op = afterResetSnap.players["op"]
    assert.are.equal(0, afterResetSnap.counts.dummies)
    assert.is_nil(host:get_ice_blocks()[iceRes.iceId])
    assert.are.equal(0, op.runStats.lv)
    assert.are.equal("", op.heldItem)
    assert.are.equal(0, op.killCount)

    assert.are.equal(botCountBefore, afterResetSnap.counts.bots)
    assert.are.equal(15, afterResetSnap.ai.targetPopulation)
    for _, bot in ipairs(botsBefore) do
      assert.is_not_nil(afterResetSnap.players[bot.userId])
    end
  end)
end)

describe("blade100 AI combat status end-to-end via Runtime + FakeHost (#104)", function()
  it("保护期 Bot 禁战转向发育；获得护盾无敌后对更强对手发动传送符进攻并在落地 0.2s 保护期继续无敌进攻", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 6104 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 2 })

    rt:on_player_join("real_titan", "Titan")
    assert.is_true(rt:on_gm_command("real_titan", { action = "reset_stats" }, true).ok)
    for _ = 1, 5 do
      assert.is_true(rt:on_gm_command("real_titan", { action = "upgrade_stat", stat = "lv" }, true).ok)
    end
    for _ = 1, 3 do
      assert.is_true(rt:on_gm_command("real_titan", { action = "upgrade_stat", stat = "cnt" }, true).ok)
    end

    local bot = rt:spawn_bot({ tier = "elite", archetype = "brawler" })
    local botSnap0 = rt:get_player_snapshot(bot.userId)
    assert.is_true((botSnap0.protectedEnd or 0.0) > host.ports.clock.now() + 1.0)
    assert.are.equal(0.0, botSnap0.invulnerableEnd or 0.0)

    host:set_player_position(bot.userId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("real_titan", 10.5, Config.SPAWN_DEFAULT_Y, -35.0)
    step_ticks(host, rt, 6)

    local botAi1 = rt:get_room_snapshot().ai.bots[bot.userId]
    assert.is_not_nil(botAi1)
    assert.are_not.equal(AiConfig.INTENT.ENGAGE, botAi1.currentIntent)

    host:set_player_position(bot.userId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("real_titan", 40.0, Config.SPAWN_DEFAULT_Y, -35.0)
    feed_bot_drop(rt, host, bot.userId, "held", Config.HELD_ITEM.INVULNERABLE_SHIELD, nil)
    local shieldRes = rt:on_intent(bot.userId, { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(shieldRes and shieldRes.used)
    local botSnapInv = rt:get_player_snapshot(bot.userId)
    assert.is_true((botSnapInv.invulnerableEnd or 0.0) > host.ports.clock.now() + 8.0)
    assert.are.equal(0.0, botSnapInv.protectedEnd or 0.0)
    feed_bot_drop(rt, host, bot.userId, "held", Config.HELD_ITEM.TELEPORT, nil)
    assert.are.equal(Config.HELD_ITEM.TELEPORT, rt:get_player_snapshot(bot.userId).heldItem)
    host:set_player_position(bot.userId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("real_titan", 10.5, Config.SPAWN_DEFAULT_Y, -35.0)

    local tpFired = false
    for _ = 1, 45 do
      step_ticks(host, rt, 1)
      if rt:get_player_snapshot(bot.userId).heldItem == "" then
        tpFired = true
        break
      end
    end
    assert.is_true(tpFired, "expected bot to cast offensive teleport")
    local afterTpRoom = rt:get_room_snapshot()
    assert.are.equal(AiConfig.INTENT.ENGAGE, afterTpRoom.ai.bots[bot.userId].currentIntent)
    assert.are.equal("", afterTpRoom.players[bot.userId].heldItem)
    local bxAfterTp, _, _ = host.ports.world.get_player_position(bot.userId)
    assert.is_true(bxAfterTp > 5.0, "expected offensive teleport toward +X titan, got x=" .. tostring(bxAfterTp))
    assert.is_true((afterTpRoom.players[bot.userId].protectedEnd or 0.0) > host.ports.clock.now())

    step_ticks(host, rt, 3)
    assert.are.equal(AiConfig.INTENT.ENGAGE, rt:get_room_snapshot().ai.bots[bot.userId].currentIntent)
  end)

  it("Runtime 端到端：无敌 Bot 在瞬移 tick 击中落点冰块且不沿被跳过的路径误判拼刀", function()
    local LANE_Z = -35.0
    local BOT_START_X = 16.0
    local OPP_MID_PATH_X = BOT_START_X + 6.0
    local BAIT_TARGET_X = BOT_START_X + 12.5
    local OPP_PARK_X = 40.0
    local BAIT_PARK_X = 60.0
    local EXPECTED_LANDING_X = BOT_START_X + Config.TELEPORT_DISTANCE
    local FEED_DROP_TICKS = 2
    local QUARTER_TURN_TICKS = math.floor(90 / (Config.BASE_BLADE_SPEED_DEG * Config.FIXED_DT) + 0.5)
    local PHASE_ALIGN_TICKS = QUARTER_TURN_TICKS - FEED_DROP_TICKS
    local MAX_CAST_WAIT_TICKS = 15

    local host = FakeHost.new({ start_time = 30.0, seed = 6106 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 3 })

    rt:on_player_join("real_opp", "Opponent")
    assert.is_true(rt:on_gm_command("real_opp", { action = "reset_stats" }, true).ok)
    rt:on_player_join("real_bait", "Bait")
    assert.is_true(rt:on_gm_command("real_bait", { action = "reset_stats" }, true).ok)
    local bot = rt:spawn_bot({ tier = "elite", archetype = "brawler" })

    host:set_player_position(bot.userId, BOT_START_X, Config.SPAWN_DEFAULT_Y, LANE_Z)
    host:set_player_position("real_opp", OPP_PARK_X, Config.SPAWN_DEFAULT_Y, LANE_Z)
    host:set_player_position("real_bait", BAIT_PARK_X, Config.SPAWN_DEFAULT_Y, LANE_Z)
    feed_bot_drop(rt, host, bot.userId, "held", Config.HELD_ITEM.INVULNERABLE_SHIELD, nil)
    local shieldRes = rt:on_intent(bot.userId, { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(shieldRes and shieldRes.used)
    feed_bot_drop(rt, host, bot.userId, "held", Config.HELD_ITEM.TELEPORT, nil)
    assert.are.equal(Config.HELD_ITEM.TELEPORT, rt:get_player_snapshot(bot.userId).heldItem)
    assert.is_true(rt:get_player_snapshot(bot.userId).isInvulnerable)

    for _ = 1, PHASE_ALIGN_TICKS do
      host:set_player_position(bot.userId, BOT_START_X, Config.SPAWN_DEFAULT_Y, LANE_Z)
      host:set_player_position("real_opp", OPP_PARK_X, Config.SPAWN_DEFAULT_Y, LANE_Z)
      host:set_player_position("real_bait", BAIT_PARK_X, Config.SPAWN_DEFAULT_Y, LANE_Z)
      host:advance(Config.FIXED_DT)
      rt:on_step(Config.FIXED_DT)
    end
    assert.are.equal(Config.HELD_ITEM.TELEPORT, rt:get_player_snapshot(bot.userId).heldItem)

    local iceZ = LANE_Z + 2.0
    host:set_player_position("real_bait", EXPECTED_LANDING_X - Config.GM_SPAWN_FORWARD_DIST, Config.SPAWN_DEFAULT_Y, iceZ)
    host:set_player_forward("real_bait", 1.0, 0.0)
    local ice = rt:on_gm_command("real_bait", { action = "spawn_ice", kind = Config.ICE_KIND.RARE }, true)
    assert.is_true(ice.ok)

    assert.is_true(rt:on_gm_command("real_bait", { action = "break_all_blades" }, true).ok)
    host:set_player_position(bot.userId, BOT_START_X, Config.SPAWN_DEFAULT_Y, LANE_Z)
    host:set_player_position("real_opp", OPP_MID_PATH_X, Config.SPAWN_DEFAULT_Y, LANE_Z)
    host:set_player_position("real_bait", BAIT_TARGET_X, Config.SPAWN_DEFAULT_Y, LANE_Z)
    local oppBefore = rt:get_player_snapshot("real_opp")
    local fxMark = #host:get_fx_batches()

    local teleportFired = false
    local castFxMark
    for _ = 1, MAX_CAST_WAIT_TICKS do
      castFxMark = #host:get_fx_batches()
      host:advance(Config.FIXED_DT)
      rt:on_step(Config.FIXED_DT)
      if rt:get_player_snapshot(bot.userId).heldItem == "" then
        teleportFired = true
        break
      end
    end

    assert.is_true(teleportFired, "expected bot AI to cast teleport via public Runtime flow")
    assert.are.equal("", rt:get_player_snapshot(bot.userId).heldItem)
    local bxAfter, _, bzAfter = host.ports.world.get_player_position(bot.userId)
    assert.is_near(EXPECTED_LANDING_X, bxAfter, 1e-6)
    assert.is_near(LANE_Z, bzAfter, 1e-6)

    local oppAfter = rt:get_player_snapshot("real_opp")
    assert.are.equal(oppBefore.health, oppAfter.health)
    assert.are.same(oppBefore.blades, oppAfter.blades, "瞬移经过的对手不应损失刀阵耐久")

    local badFx, hitLandingIce = {}, false
    local batches = host:get_fx_batches()
    for i = fxMark + 1, #batches do
      for _, ev in ipairs(batches[i]) do
        if ev.type == FX.BLADE_CLASH or ev.type == FX.BLADE_BREAK then
          badFx[#badFx + 1] = ev.type
        elseif i > castFxMark and ev.type == FX.ICE_HIT and ev.iceId == ice.iceId and ev.attackerId == bot.userId then
          hitLandingIce = true
        end
      end
    end
    assert.are.same({}, badFx, "teleport skip path must not emit blade clash/break FX")
    assert.is_true(hitLandingIce, "瞬移落点的冰块必须在施放当 tick 被 Bot 击中")
  end)

  it("Runtime 端到端：普通 Bot 遇开盾无敌玩家避让逃跑且不空放震撼弹，遇保护玩家不逃跑亦不空放震撼弹", function()
    local host = FakeHost.new({ start_time = 20.0, seed = 6105 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 2 })

    rt:on_player_join("real_shield", "ShieldHero")
    local bot = rt:spawn_bot({ tier = "standard", archetype = "brawler" })
    for _ = 1, 155 do
      host:set_player_position(bot.userId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:set_player_position("real_shield", 40.0, Config.SPAWN_DEFAULT_Y, -35.0)
      host:advance(Config.FIXED_DT)
      rt:on_step(Config.FIXED_DT)
    end
    assert.is_false(rt:get_player_snapshot(bot.userId).isProtected)
    feed_bot_drop(rt, host, bot.userId, "held", Config.HELD_ITEM.FLASHBANG, nil)
    assert.are.equal(Config.HELD_ITEM.FLASHBANG, rt:get_player_snapshot(bot.userId).heldItem)

    assert.is_true(rt:on_gm_command("real_shield", { action = "apply_shield" }, true).ok)
    host:set_player_position(bot.userId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("real_shield", 8.0, Config.SPAWN_DEFAULT_Y, -35.0)
    step_ticks(host, rt, 24)

    local snapFlee = rt:get_room_snapshot()
    assert.are.equal(AiConfig.INTENT.FLEE, snapFlee.ai.bots[bot.userId].currentIntent)
    assert.are.equal(Config.HELD_ITEM.FLASHBANG, snapFlee.players[bot.userId].heldItem)
    local bxFlee, _, _ = host.ports.world.get_player_position(bot.userId)
    assert.is_true(bxFlee < -0.5, "expected bot to move away from +X invulnerable hero, got x=" .. tostring(bxFlee))

    assert.is_true(rt:on_gm_command("real_shield", { action = "reset_sandbox" }, true).ok)
    local heroProtSnap = rt:get_player_snapshot("real_shield")
    assert.is_true(heroProtSnap.isProtected)
    assert.is_false(heroProtSnap.isInvulnerable)
    host:set_player_position(bot.userId, 0.0, Config.SPAWN_DEFAULT_Y, -35.0)
    host:set_player_position("real_shield", 8.0, Config.SPAWN_DEFAULT_Y, -35.0)
    step_ticks(host, rt, 24)

    local snapProt = rt:get_room_snapshot()
    assert.are_not.equal(AiConfig.INTENT.FLEE, snapProt.ai.bots[bot.userId].currentIntent)
    assert.are.equal(Config.HELD_ITEM.FLASHBANG, snapProt.players[bot.userId].heldItem)
  end)
end)
