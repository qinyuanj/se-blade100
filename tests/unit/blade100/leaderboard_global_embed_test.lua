local Config = require("common.kernel.api").Config
local FakeHost = require("tests.support.fake_host")
local HostTestEnv = require("tests.support.host_test_env")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime

local KILL_ARCHIVE_NAME = Config.GLOBAL_ARCHIVE_NAMES.KILL
local RESPAWN_ARCHIVE_NAME = Config.GLOBAL_ARCHIVE_NAMES.RESPAWN

local function make_archive_ids()
  return {
    [KILL_ARCHIVE_NAME] = 8801,
    [RESPAWN_ARCHIVE_NAME] = 8802,
  }
end

local function last_room_leaderboards(host)
  local msgs = host:get_ui_messages()
  for i = #msgs, 1, -1 do
    local msg = msgs[i]
    if msg.target == "all" and type(msg.payload) == "table" and msg.payload.kind == "room_leaderboards" then
      return msg.payload
    end
  end
  return nil
end

local REFRESH_PERIOD_SECONDS = 60

local function advance_to_next_refresh(host, rt)
  local target = host.ports.clock.now() + REFRESH_PERIOD_SECONDS
  local guard = 0
  while host.ports.clock.now() + 1e-9 < target do
    guard = guard + 1
    assert.is_true(guard <= 4000, "refresh time guard exceeded")
    host:tick_frames(rt, 1, Config.FIXED_DT)
  end
end

local function kill_by_pvp(host, rt, killerId, victimId, parkOthers)
  local killerSnap = rt:get_player_snapshot(killerId)
  local victimSnap = rt:get_player_snapshot(victimId)
  assert.is_not_nil(killerSnap)
  assert.is_not_nil(victimSnap)

  if parkOthers then
    CombatTestHelpers.park_players_grid(host, parkOthers)
  end

  if victimSnap.isProtected or victimSnap.isInvulnerable then
    CombatTestHelpers.wait_immunity_end(host, rt, { victimId })
  end
  if not victimSnap.isBot and not victimSnap.isDummy then
    CombatTestHelpers.gm_break_all_blades(rt, victimId)
  end
  local targetHp = math.min(victimSnap.health, killerSnap.stats.bladeMaxDur)
  CombatTestHelpers.damage_player_to(host, rt, victimId, targetHp)

  return CombatTestHelpers.kill_by_pvp(host, rt, killerId, victimId, {
    x = 0.0,
    z = 30.0,
  })
end

describe("blade100 全服历史排行服务端定时拉取与全房广播 (#228)", function()
  it("启动时拉取人屠榜与复活榜前 10，并全房共享广播带 rank/rank_key/userId/score/name 的条目", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 910,
      archive_ids = make_archive_ids(),
      embed_ranks = {
        ["8801"] = {
          { rank_key = "u_kill_1", score = 120, ranking = 1 },
          { rank_key = "u_kill_2", score = 90, ranking = 2 },
        },
        ["8802"] = {
          { rank_key = "u_respawn_1", score = 45, ranking = 1 },
        },
      },
    })
    local rt = Runtime.new(host.ports)

    for i = 1, 10 do
      rt:on_player_join(string.format("p%02d", i), "P" .. tostring(i))
    end
    host:tick_frames(rt, 1, 1 / 30)

    local payload = last_room_leaderboards(host)
    assert.is_not_nil(payload)

    local globalKill = payload.boards.kill.global
    assert.are.equal(2, #globalKill)
    assert.same({
      rank = 1,
      rank_key = "u_kill_1",
      userId = "u_kill_1",
      score = 120,
    }, globalKill[1])
    assert.is_nil(globalKill[1].name)
    assert.same({
      rank = 2,
      rank_key = "u_kill_2",
      userId = "u_kill_2",
      score = 90,
    }, globalKill[2])
    assert.is_nil(globalKill[2].name)

    local globalRespawn = payload.boards.respawn.global
    assert.are.equal(1, #globalRespawn)
    assert.same({
      rank = 1,
      rank_key = "u_respawn_1",
      userId = "u_respawn_1",
      score = 45,
    }, globalRespawn[1])
    assert.is_nil(globalRespawn[1].name)

    local calls = host:get_embed_rank_calls()
    assert.are.equal(2, #calls)
    assert.are.equal(8801, calls[1].archiveId)
    assert.are.equal(8802, calls[2].archiveId)
    assert.is_true(calls[1].async)
    assert.is_true(calls[2].async)
  end)

  it("全服榜按宿主返回名次顺序截取前 10，并保留 ranking 作为 rank", function()
    local rows = {}
    local displayNames = {}
    for i = 1, 12 do
      local key = string.format("rank_%02d", i)
      rows[i] = { rank_key = key, score = 1000 - i, ranking = i }
      displayNames[key] = "蛋仔" .. tostring(i)
    end
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 917,
      archive_ids = make_archive_ids(),
      embed_ranks = {
        ["8801"] = rows,
        ["8802"] = {},
      },
      display_names = displayNames,
    })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("p1", "P1")
    host:tick_frames(rt, 1, Config.FIXED_DT)

    local payload = last_room_leaderboards(host)
    local globalKill = payload.boards.kill.global
    assert.are.equal(10, #globalKill)
    for i = 1, 10 do
      local entry = globalKill[i]
      assert.are.equal(i, entry.rank)
      assert.are.equal(string.format("rank_%02d", i), entry.rank_key)
      assert.are.equal(entry.rank_key, entry.userId)
      assert.are.equal(1000 - i, entry.score)
      assert.are.equal("蛋仔" .. tostring(i), entry.name)
    end
  end)

  it("每 60 秒即使无脏写也刷新全服榜并更新广播，本局排行实时广播保持不受影响", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 911,
      archive_ids = make_archive_ids(),
      embed_ranks = {
        ["8801"] = {
          { rank_key = "old_king", score = 10, ranking = 1 },
        },
        ["8802"] = {
          { rank_key = "old_phoenix", score = 5, ranking = 1 },
        },
      },
    })
    local rt = Runtime.new(host.ports)
    local function step(count)
      host:tick_frames(rt, count, Config.FIXED_DT)
    end

    rt:on_player_join("killer", "Killer")
    rt:on_player_join("victim", "Victim")
    rt:on_player_join("idle", "Idle")
    step(1)
    local initial = last_room_leaderboards(host)
    assert.are.equal("old_king", initial.boards.kill.global[1].userId)
    assert.are.equal("old_phoenix", initial.boards.respawn.global[1].userId)

    kill_by_pvp(host, rt, "killer", "victim", { "idle" })
    local localBoardPayload = nil
    for _ = 1, 120 do
      step(1)
      local payload = last_room_leaderboards(host)
      if payload and #payload.boards.kill.room > 0
        and payload.boards.kill.room[1].userId == "killer"
        and payload.boards.kill.room[1].score == 1
      then
        localBoardPayload = payload
        break
      end
    end
    assert.is_not_nil(localBoardPayload)

    host:set_embed_ranks({
      ["8801"] = {
        { rank_key = "new_king", score = 150, ranking = 1 },
      },
      ["8802"] = {
        { rank_key = "new_phoenix", score = 200, ranking = 1 },
      },
    })
    local callsBefore = #host:get_embed_rank_calls()
    assert.are.equal(2, callsBefore)

    local now = host.ports.clock.now()
    host:step(rt, 60.0 - now - 0.05)
    assert.are.equal(callsBefore, #host:get_embed_rank_calls())

    host:step(rt, 0.1)
    assert.are.equal(callsBefore + 2, #host:get_embed_rank_calls())

    local after = last_room_leaderboards(host)
    assert.are.equal("new_king", after.boards.kill.global[1].userId)
    assert.are.equal(150, after.boards.kill.global[1].score)
    assert.are.equal("new_phoenix", after.boards.respawn.global[1].userId)
    assert.are.equal(200, after.boards.respawn.global[1].score)
    assert.are.equal("killer", after.boards.kill.room[1].userId)
    assert.are.equal(1, after.boards.kill.room[1].score)
  end)

  it("无新增脏写时每 60 秒仍触发全服榜刷新并广播", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 912,
      archive_ids = make_archive_ids(),
      embed_ranks = {
        ["8801"] = {
          { rank_key = "first_king", score = 33, ranking = 1 },
        },
        ["8802"] = {},
      },
    })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("u1", "U1")
    host:tick_frames(rt, 1, Config.FIXED_DT)
    local initial = last_room_leaderboards(host)
    assert.are.equal("first_king", initial.boards.kill.global[1].userId)

    host:set_embed_ranks({
      ["8801"] = {
        { rank_key = "second_king", score = 66, ranking = 1 },
      },
      ["8802"] = {},
    })
    local callsBefore = #host:get_embed_rank_calls()
    local now = host.ports.clock.now()
    host:step(rt, 60.0 - now - 0.05)
    assert.are.equal(callsBefore, #host:get_embed_rank_calls())
    host:step(rt, 0.1)
    assert.are.equal(callsBefore + 2, #host:get_embed_rank_calls())
    assert.are.equal(0, #host:get_archive_writes())
    local after = last_room_leaderboards(host)
    assert.are.equal("second_king", after.boards.kill.global[1].userId)
    assert.are.equal(66, after.boards.kill.global[1].score)
    assert.are.equal("u1", after.boards.kill.room[1].userId)
  end)

  it("低频帧按 60 真实秒刷新，不按 tick 数提前或滞后", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 917,
      archive_ids = make_archive_ids(),
      embed_ranks = {
        ["8801"] = { { rank_key = "low_king", score = 11, ranking = 1 } },
        ["8802"] = {},
      },
    })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("u1", "U1")
    host:tick_frames(rt, 1, 0.1)
    local callsBefore = #host:get_embed_rank_calls()
    host:tick_frames(rt, 598, 0.1)
    assert.are.equal(callsBefore, #host:get_embed_rank_calls(), "59.9 秒前不得按 tick 数提前刷新")
    host:tick_frames(rt, 1, 0.1)
    assert.are.equal(callsBefore + 2, #host:get_embed_rank_calls(), "满 60 秒应触发刷新")
  end)

  it("掉帧补步触顶丢弃积压时仍按宿主时钟 60 秒触发刷新", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 918,
      archive_ids = make_archive_ids(),
      embed_ranks = {
        ["8801"] = { { rank_key = "drop_king", score = 21, ranking = 1 } },
        ["8802"] = {},
      },
    })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("u1", "U1")
    host:tick_frames(rt, 1, Config.FIXED_DT)
    local callsBefore = #host:get_embed_rank_calls()
    assert.is_true(Config.MAX_STEPS_PER_FRAME * Config.FIXED_DT < 59.0)
    host:step(rt, 60.0)
    assert.is_true(host.ports.clock.now() >= 60.0)
    assert.are.equal(callsBefore + 2, #host:get_embed_rank_calls())
    host:tick_frames(rt, 1, Config.FIXED_DT)
    assert.are.equal(callsBefore + 2, #host:get_embed_rank_calls())
  end)

  it("离线显示名补齐缓存、本房在线显示名优先，查询失败回退 rank_key 且同一编号不重复查询", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 913,
      archive_ids = make_archive_ids(),
      embed_ranks = {
        ["8801"] = {
          { rank_key = "u_online", score = 300, ranking = 1 },
          { rank_key = "u_offline", score = 200, ranking = 2 },
          { rank_key = "u_hidden", score = 100, ranking = 3 },
        },
        ["8802"] = {
          { rank_key = "u_offline", score = 30, ranking = 1 },
        },
      },
      display_names = {
        u_offline = "离线蛋仔",
      },
    })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("p1", "旁观者")
    host:tick_frames(rt, 1, Config.FIXED_DT)

    local initial = last_room_leaderboards(host)
    local killInit = initial.boards.kill.global
    assert.is_nil(killInit[1].name)
    assert.are.equal("离线蛋仔", killInit[2].name)
    assert.is_nil(killInit[3].name)
    assert.are.equal("离线蛋仔", initial.boards.respawn.global[1].name)

    local queriesAfterInit = #host:get_display_name_queries()
    assert.are.equal(3, queriesAfterInit)

    rt:on_player_join("u_online", "本房蛋仔")
    advance_to_next_refresh(host, rt)

    local afterJoinRefresh = last_room_leaderboards(host)
    local killAfter = afterJoinRefresh.boards.kill.global
    assert.are.equal("本房蛋仔", killAfter[1].name)
    assert.are.equal("离线蛋仔", killAfter[2].name)
    assert.is_nil(killAfter[3].name)
    assert.are.equal("离线蛋仔", afterJoinRefresh.boards.respawn.global[1].name)
    assert.are.equal(queriesAfterInit, #host:get_display_name_queries())

    advance_to_next_refresh(host, rt)
    assert.are.equal(queriesAfterInit, #host:get_display_name_queries())
    local afterSecondRefresh = last_room_leaderboards(host)
    assert.are.equal("本房蛋仔", afterSecondRefresh.boards.kill.global[1].name)
    assert.are.equal("离线蛋仔", afterSecondRefresh.boards.kill.global[2].name)
    assert.is_nil(afterSecondRefresh.boards.kill.global[3].name)
  end)

  it("离线旧名已缓存后玩家进房，立即用本房当前显示名覆盖全服榜并广播", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 919,
      archive_ids = make_archive_ids(),
      embed_ranks = {
        ["8801"] = { { rank_key = "u_late", score = 33, ranking = 1 } },
        ["8802"] = {},
      },
      display_names = {
        u_late = "旧离线名",
      },
    })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("p1", "旁观者")
    host:tick_frames(rt, 1, Config.FIXED_DT)
    local initial = last_room_leaderboards(host)
    assert.are.equal("旧离线名", initial.boards.kill.global[1].name)
    assert.are.equal(1, #host:get_display_name_queries())

    rt:on_player_join("u_late", "本房新名")
    host:tick_frames(rt, 1, Config.FIXED_DT)
    local updated = last_room_leaderboards(host)
    assert.are.equal("本房新名", updated.boards.kill.global[1].name)
    assert.are.equal(1, #host:get_display_name_queries(), "进房覆盖不应重复查询离线名")
  end)

  it("自定义数据未配置、服务不可用、内嵌榜异常或空表时降级为空榜并正常广播", function()
    local scenarios = {
      {
        name = "未配置",
        opts = { archive_ids = {} },
        expectedCalls = 0,
      },
      {
        name = "ArchiveService 不可用",
        opts = { archive_ids = make_archive_ids(), archive_service_available = false },
        expectedCalls = 0,
      },
      {
        name = "RankService 不可用",
        opts = { archive_ids = make_archive_ids(), rank_service_available = false },
        expectedCalls = 2,
      },
      {
        name = "内嵌榜查询异常",
        opts = {
          archive_ids = make_archive_ids(),
          embed_rank_handler = function()
            error("rank query failed")
          end,
        },
        expectedCalls = 2,
      },
      {
        name = "内嵌榜返回空表",
        opts = {
          archive_ids = make_archive_ids(),
          embed_ranks = { ["8801"] = {}, ["8802"] = {} },
        },
        expectedCalls = 2,
      },
    }

    for _, scenario in ipairs(scenarios) do
      local host = FakeHost.new({
        start_time = 0.0,
        seed = 914,
        archive_ids = scenario.opts.archive_ids,
        archive_service_available = scenario.opts.archive_service_available,
        rank_service_available = scenario.opts.rank_service_available,
        embed_rank_handler = scenario.opts.embed_rank_handler,
        embed_ranks = scenario.opts.embed_ranks,
      })
      local ok = pcall(function()
        local rt = Runtime.new(host.ports)
        rt:on_player_join("p1", "P1")
        host:tick_frames(rt, 1, Config.FIXED_DT)
        local payload = last_room_leaderboards(host)
        assert.is_not_nil(payload, scenario.name .. " 应正常广播 room_leaderboards")
        assert.are.equal(0, #payload.boards.kill.global, scenario.name .. " 人屠榜应降级为空")
        assert.are.equal(0, #payload.boards.respawn.global, scenario.name .. " 复活榜应降级为空")
        assert.are.equal(scenario.expectedCalls, #host:get_embed_rank_calls(), scenario.name .. " 查询次数不符")
      end)
      assert.is_true(ok, tostring(scenario.name) .. " 不应抛出未捕获异常")
    end
  end)

  it("异步回调不阻塞主循环，完成后更新广播；过期刷新回调不污染当前全服榜", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 915,
      archive_ids = make_archive_ids(),
      embed_ranks = {
        ["8801"] = {
          { rank_key = "king_a", score = 11, ranking = 1 },
        },
        ["8802"] = {
          { rank_key = "phoenix_a", score = 7, ranking = 1 },
        },
      },
      display_names = {
        king_a = "甲榜一",
        king_b = "乙榜一",
        stale_king = "过期榜一",
      },
      defer_embed_rank_async = true,
    })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("p1", "P1")

    local requests = host:get_pending_embed_rank_requests()
    assert.are.equal(2, #requests)
    assert.are.equal(8801, requests[1].archiveId)
    assert.are.equal(8802, requests[2].archiveId)

    host:tick_frames(rt, 90, Config.FIXED_DT)
    local pendingPayload = last_room_leaderboards(host)
    assert.is_not_nil(pendingPayload)
    assert.are.equal(0, #pendingPayload.boards.kill.global)
    assert.are.equal(1, #pendingPayload.boards.kill.room)

    requests[1].complete()
    requests[2].complete()
    host:tick_frames(rt, 1, Config.FIXED_DT)
    local payloadA = last_room_leaderboards(host)
    assert.are.equal("king_a", payloadA.boards.kill.global[1].rank_key)
    assert.are.equal("甲榜一", payloadA.boards.kill.global[1].name)
    assert.are.equal("phoenix_a", payloadA.boards.respawn.global[1].rank_key)

    host:set_embed_ranks({
      ["8801"] = {
        { rank_key = "king_b", score = 22, ranking = 1 },
      },
      ["8802"] = {
        { rank_key = "phoenix_b", score = 14, ranking = 1 },
      },
    })
    advance_to_next_refresh(host, rt)
    local requestsB = host:get_pending_embed_rank_requests()
    assert.are.equal(4, #requestsB)
    local reqB1 = requestsB[3]
    local reqB2 = requestsB[4]

    advance_to_next_refresh(host, rt)
    local requestsStale = host:get_pending_embed_rank_requests()
    assert.are.equal(6, #requestsStale)
    local reqC1 = requestsStale[5]
    local reqC2 = requestsStale[6]

    reqC1.complete()
    reqC2.complete()
    host:tick_frames(rt, 1, Config.FIXED_DT)
    local payloadB = last_room_leaderboards(host)
    assert.are.equal("king_b", payloadB.boards.kill.global[1].rank_key)
    assert.are.equal("乙榜一", payloadB.boards.kill.global[1].name)
    assert.are.equal("phoenix_b", payloadB.boards.respawn.global[1].rank_key)

    local staleRowsKill = {
      { rank_key = "stale_king", score = 999, ranking = 1 },
    }
    local staleRowsRespawn = {
      { rank_key = "stale_phoenix", score = 888, ranking = 1 },
    }
    local messagesBeforeStaleComplete = #host:get_ui_messages()
    reqB1.complete(staleRowsKill)
    reqB2.complete(staleRowsRespawn)
    host:tick_frames(rt, 1, Config.FIXED_DT)
    local latest = last_room_leaderboards(host)
    assert.are.equal("king_b", latest.boards.kill.global[1].rank_key)
    assert.are.equal("phoenix_b", latest.boards.respawn.global[1].rank_key)
    for i = messagesBeforeStaleComplete + 1, #host:get_ui_messages() do
      local msg = host:get_ui_messages()[i]
      local payload = msg.payload
      if type(payload) == "table" and payload.kind == "room_leaderboards" then
        assert.are.equal("king_b", payload.boards.kill.global[1].rank_key)
        assert.are.equal("phoenix_b", payload.boards.respawn.global[1].rank_key)
      end
    end
  end)

  it("关闭后异步回调不写回缓存也不广播过期全服榜", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 916,
      archive_ids = make_archive_ids(),
      embed_ranks = {},
      defer_embed_rank_async = true,
    })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("p1", "P1")
    local requests = host:get_pending_embed_rank_requests()
    assert.are.equal(2, #requests)

    rt:on_close()
    requests[1].complete({ { rank_key = "late_king", score = 999, ranking = 1 } })
    requests[2].complete({ { rank_key = "late_phoenix", score = 888, ranking = 1 } })

    host:tick_frames(rt, 90, Config.FIXED_DT)
    local payload = last_room_leaderboards(host)
    assert.is_not_nil(payload)
    assert.are.equal(0, #payload.boards.kill.global)
    assert.are.equal(0, #payload.boards.respawn.global)
    for _, msg in ipairs(host:get_ui_messages()) do
      local p = msg.payload
      if type(p) == "table" and p.kind == "room_leaderboards" then
        for _, row in ipairs(p.boards.kill.global) do
          assert.are.not_equal("late_king", row.rank_key)
        end
      end
    end
  end)
end)

describe("blade100 真实宿主异步拉取内嵌榜与非阻塞回调 (#228)", function()
  it("Task 异步完成内嵌榜后补齐离线显示名并广播，主循环在回调前不被阻塞", function()
    local _, driver = HostTestEnv.create({
      deferTaskSpawn = true,
      archiveIds = {
        [KILL_ARCHIVE_NAME] = 7701,
        [RESPAWN_ARCHIVE_NAME] = 7702,
      },
      embedRanks = {
        ["7701"] = {
          { rank_key = "u1", score = 50, ranking = 1 },
          { rank_key = "u2", score = 40, ranking = 2 },
        },
        ["7702"] = {
          { rank_key = "u3", score = 5, ranking = 1 },
        },
      },
      playerNames = {
        u1 = "离线一号",
        u3 = "离线三号",
      },
    })
    local started = driver.start_host()
    assert.is_true(driver.get_pending_task_count() >= 2)
    driver.tick(Config.FIXED_DT)
    assert.is_true(driver.get_pending_task_count() >= 2)

    driver.flush_tasks()
    assert.are.equal(0, driver.get_pending_task_count())
    driver.tick(Config.FIXED_DT)

    local stateEvent = driver.get_remote_event(Config.EVENTS.STATE)
    local payload = nil
    for i = #stateEvent.sentAll, 1, -1 do
      local msg = stateEvent.sentAll[i]
      if type(msg) == "table" and msg.kind == "room_leaderboards" then
        payload = msg
        break
      end
    end
    assert.is_not_nil(payload)
    local globalKill = payload.boards.kill.global
    assert.are.equal(2, #globalKill)
    assert.are.equal("u1", globalKill[1].rank_key)
    assert.are.equal("u1", globalKill[1].userId)
    assert.are.equal(50, globalKill[1].score)
    assert.are.equal("离线一号", globalKill[1].name)
    assert.are.equal("u2", globalKill[2].rank_key)
    assert.is_nil(globalKill[2].name)
    local globalRespawn = payload.boards.respawn.global
    assert.are.equal(1, #globalRespawn)
    assert.are.equal("u3", globalRespawn[1].rank_key)
    assert.are.equal("离线三号", globalRespawn[1].name)
    assert.are.equal(3, #driver.displayNameCalls)
    assert.is_not_nil(started.runtime)
  end)

  it("关闭后迟到的真实宿主异步回调被丢弃，不写回全服榜缓存", function()
    local _, driver = HostTestEnv.create({
      deferTaskSpawn = true,
      archiveIds = {
        [KILL_ARCHIVE_NAME] = 7701,
        [RESPAWN_ARCHIVE_NAME] = 7702,
      },
      embedRanks = {
        ["7701"] = {
          { rank_key = "late_real_king", score = 99, ranking = 1 },
        },
        ["7702"] = {
          { rank_key = "late_real_phoenix", score = 88, ranking = 1 },
        },
      },
    })
    driver.start_host()
    assert.is_true(driver.get_pending_task_count() >= 2)
    driver.run_close_callbacks()
    driver.flush_tasks()
    for _ = 1, 90 do
      driver.tick(Config.FIXED_DT)
    end

    local stateEvent = driver.get_remote_event(Config.EVENTS.STATE)
    for _, msg in ipairs(stateEvent.sentAll) do
      if type(msg) == "table" and msg.kind == "room_leaderboards" then
        for _, row in ipairs(msg.boards.kill.global) do
          assert.are.not_equal("late_real_king", row.rank_key)
        end
        for _, row in ipairs(msg.boards.respawn.global) do
          assert.are.not_equal("late_real_phoenix", row.rank_key)
        end
      end
    end
  end)

  it("离线查名回调晚于本房在线名到达时忽略旧结果且不重复查名", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local pendingResolvers = {}
    local asyncNameCalls = 0
    local storage = {}
    storage.resolve_archive_id = function(name)
      if name == KILL_ARCHIVE_NAME then
        return 7701
      end
      return nil
    end
    storage.fetch_embed_rank_async = function(archiveId, _, onComplete)
      assert.are.equal(7701, archiveId)
      onComplete({
        { rank_key = "u_offline", score = 77, ranking = 1 },
      })
      return true
    end
    storage.resolve_display_name = function()
      error("同步查名端口不得被调用")
    end
    storage.resolve_display_name_async = function(rankKey, onDone)
      asyncNameCalls = asyncNameCalls + 1
      pendingResolvers[rankKey] = onDone
      return true
    end

    local store = LeaderboardStore.new(storage, {
      now = function()
        return 0
      end,
    })
    assert.are.equal(1, asyncNameCalls)
    assert.is_true(store:consume_global_boards_dirty())
    local onlinePlayer = {
      userId = "u_offline",
      name = "本房真名",
      _hostSession = { userId = "u_offline", active = true },
    }
    store:on_player_join(onlinePlayer, 1.0)
    local payload = store:build_broadcast_payload({}, 1.0)
    assert.are.equal("本房真名", payload.boards.kill.global[1].name)
    assert.is_true(store:consume_global_boards_dirty())

    pendingResolvers.u_offline("旧离线名")
    assert.is_false(store:consume_global_boards_dirty(), "迟到旧结果不得覆盖在线名或触发广播")
    payload = store:build_broadcast_payload({}, 1.0)
    assert.are.equal("本房真名", payload.boards.kill.global[1].name)
    pendingResolvers.u_offline("更旧离线名")
    payload = store:build_broadcast_payload({}, 1.0)
    assert.are.equal("本房真名", payload.boards.kill.global[1].name)
    store:step_global_refresh(60, storage)
    assert.are.equal(1, asyncNameCalls)
  end)

  it("连续离线查名请求中旧代次回调不得覆盖新代次结果", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local callbacks = {}
    local storage = {}
    storage.resolve_archive_id = function(name)
      if name == KILL_ARCHIVE_NAME then
        return 7701
      end
      return nil
    end
    storage.fetch_embed_rank_async = function(archiveId, _, onComplete)
      assert.are.equal(7701, archiveId)
      onComplete({
        { rank_key = "u_gate", score = 55, ranking = 1 },
      })
      return true
    end
    storage.resolve_display_name_async = function(rankKey, onDone)
      assert.are.equal("u_gate", rankKey)
      callbacks[#callbacks + 1] = onDone
      return true
    end

    local store = LeaderboardStore.new(storage, {
      now = function()
        return 0
      end,
    })
    assert.are.equal(1, #callbacks)

    store:on_player_join({
      userId = "u_gate",
      name = "",
      _hostSession = { userId = "u_gate", active = true },
    }, 1.0)
    assert.is_true(store:refresh_global_boards(storage))
    assert.are.equal(2, #callbacks)

    callbacks[1]("旧离线名")
    local payload = store:build_broadcast_payload({}, 1.0)
    assert.is_nil(payload.boards.kill.global[1].name)

    callbacks[2]("新离线名")
    payload = store:build_broadcast_payload({}, 1.0)
    assert.are.equal("新离线名", payload.boards.kill.global[1].name)

    store:consume_global_boards_dirty()
    store:step_global_refresh(60, storage)
    assert.are.equal(2, #callbacks, "旧代次与已解析结果都不应触发重复查名")
  end)

  it("真实宿主离线查名挂起期间玩家进房，迟到回调不得覆盖真名且广播保持当前名", function()
    local _, driver = HostTestEnv.create({
      deferTaskSpawn = true,
      archiveIds = {
        [KILL_ARCHIVE_NAME] = 7701,
      },
      embedRanks = {
        ["7701"] = {
          { rank_key = "u_offline", score = 66, ranking = 1 },
        },
      },
      displayNameHandler = function(userId)
        if userId == "u_offline" then
          coroutine.yield("yield_old_offline_name")
          return "旧离线名"
        end
        return nil
      end,
    })
    local started = driver.start_host()
    local store = started.runtime.leaderboardStore
    local storage = started.host.storage
    driver.flush_tasks()
    assert.are.equal(1, driver.get_yielded_task_count())
    assert.are.equal(1, #driver.displayNameCalls)
    local beforeJoin = store:build_broadcast_payload({}, driver.now())
    assert.are.equal(1, #beforeJoin.boards.kill.global)
    assert.is_nil(beforeJoin.boards.kill.global[1].name)

    driver.add_player("u_offline", "本房真名")
    driver.flush_tasks()
    driver.tick(Config.FIXED_DT)
    local stateEvent = driver.get_remote_event(Config.EVENTS.STATE)
    local latest = nil
    for i = #stateEvent.sentAll, 1, -1 do
      local msg = stateEvent.sentAll[i]
      if type(msg) == "table" and msg.kind == "room_leaderboards" then
        latest = msg
        break
      end
    end
    assert.is_not_nil(latest)
    assert.are.equal("本房真名", latest.boards.kill.global[1].name)

    driver.resume_yielded_tasks()
    store:step_global_refresh(driver.now() + 61, storage)
    driver.flush_tasks()
    driver.tick(Config.FIXED_DT)
    latest = nil
    for i = #stateEvent.sentAll, 1, -1 do
      local msg = stateEvent.sentAll[i]
      if type(msg) == "table" and msg.kind == "room_leaderboards" then
        latest = msg
        break
      end
    end
    assert.is_not_nil(latest)
    assert.are.equal("本房真名", latest.boards.kill.global[1].name)
    assert.are.equal(1, #driver.displayNameCalls)
  end)

  it("仅单榜配置时离线查名走异步端口，不调用同步查询且返回后更新名称不重复查询", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local asyncNameResolvers = {}
    local syncNameCalls = 0
    local asyncNameCalls = 0
    local storage = {}
    storage.resolve_archive_id = function(name)
      if name == KILL_ARCHIVE_NAME then
        return 7701
      end
      return nil
    end
    storage.fetch_embed_rank_async = function(archiveId, _, onComplete)
      assert.are.equal(7701, archiveId)
      onComplete({
        { rank_key = "u_offline", score = 77, ranking = 1 },
      })
      return true
    end
    storage.resolve_display_name = function()
      syncNameCalls = syncNameCalls + 1
      error("同步查名端口不得在刷新栈中调用")
    end
    storage.resolve_display_name_async = function(rankKey, onDone)
      asyncNameCalls = asyncNameCalls + 1
      asyncNameResolvers[rankKey] = onDone
      return true
    end

    local store = LeaderboardStore.new(storage, {
      now = function()
        return 0
      end,
    })
    assert.are.equal(0, syncNameCalls)
    assert.are.equal(1, asyncNameCalls)
    local payload = store:build_broadcast_payload({}, 0)
    assert.are.equal(1, #payload.boards.kill.global)
    assert.are.equal("u_offline", payload.boards.kill.global[1].rank_key)
    assert.is_nil(payload.boards.kill.global[1].name)
    assert.are.equal(0, #payload.boards.respawn.global)
    assert.is_not_nil(asyncNameResolvers.u_offline)

    store:consume_global_boards_dirty()
    asyncNameResolvers.u_offline("离线恢复名")
    assert.is_true(store:consume_global_boards_dirty(), "异步名称返回后应标脏广播")
    payload = store:build_broadcast_payload({}, 0)
    assert.are.equal("离线恢复名", payload.boards.kill.global[1].name)

    store:step_global_refresh(60, storage)
    assert.are.equal(1, asyncNameCalls, "已解析名称与失败缓存不应重复查名")
    assert.are.equal(0, syncNameCalls)
  end)

  it("双榜配置离线查名均异步解析，失败缓存后不重复查询", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local asyncNameCalls = {}
    local syncNameCalls = 0
    local storage = {}
    storage.resolve_archive_id = function(name)
      if name == KILL_ARCHIVE_NAME then
        return 7701
      elseif name == RESPAWN_ARCHIVE_NAME then
        return 7702
      end
      return nil
    end
    storage.fetch_embed_rank_async = function(archiveId, _, onComplete)
      if archiveId == 7701 then
        onComplete({ { rank_key = "u_off1", score = 30, ranking = 1 } })
      else
        onComplete({ { rank_key = "u_off2", score = 4, ranking = 1 } })
      end
      return true
    end
    storage.resolve_display_name = function()
      syncNameCalls = syncNameCalls + 1
      error("同步查名端口不得被调用")
    end
    storage.resolve_display_name_async = function(rankKey, onDone)
      asyncNameCalls[#asyncNameCalls + 1] = { rankKey = rankKey, onDone = onDone }
      return true
    end

    local store = LeaderboardStore.new(storage, {
      now = function()
        return 0
      end,
    })
    assert.are.equal(0, syncNameCalls)
    assert.are.equal(2, #asyncNameCalls)
    store:consume_global_boards_dirty()
    asyncNameCalls[1].onDone("离线一号")
    assert.is_true(store:consume_global_boards_dirty())
    asyncNameCalls[2].onDone(nil)
    assert.are.equal(0, syncNameCalls)
    local payload = store:build_broadcast_payload({}, 0)
    assert.are.equal("离线一号", payload.boards.kill.global[1].name)
    assert.is_nil(payload.boards.respawn.global[1].name)

    store:step_global_refresh(60, storage)
    assert.are.equal(2, #asyncNameCalls, "成功与失败结果均应缓存，不重复查名")
  end)

  it("真实宿主仅单榜配置且离线查名挂起时刷新立即返回，恢复后更新名称且不重复查询", function()
    local _, driver = HostTestEnv.create({
      deferTaskSpawn = true,
      archiveIds = {
        [KILL_ARCHIVE_NAME] = 7701,
      },
      embedRanks = {
        ["7701"] = {
          { rank_key = "u_offline", score = 66, ranking = 1 },
        },
      },
      displayNameHandler = function(userId)
        if userId == "u_offline" then
          coroutine.yield("yield_offline_name")
          return "离线恢复名"
        end
        return nil
      end,
    })
    local started = driver.start_host()
    local storage = started.host.storage
    local store = started.runtime.leaderboardStore
    local syncCalls = 0
    storage.resolve_display_name = function()
      syncCalls = syncCalls + 1
      error("同步查名不得阻塞刷新调用方")
    end
    driver.flush_tasks()
    assert.are.equal(0, syncCalls)
    assert.are.equal(1, driver.get_yielded_task_count(), "离线查名应挂起在异步任务中")
    assert.are.equal(1, #driver.displayNameCalls)

    local payload = store:build_broadcast_payload({}, 0)
    assert.are.equal(1, #payload.boards.kill.global)
    assert.are.equal("u_offline", payload.boards.kill.global[1].rank_key)
    assert.is_nil(payload.boards.kill.global[1].name)
    store:consume_global_boards_dirty()

    store:step_global_refresh(60, storage)
    assert.are.equal(1, #driver.displayNameCalls)
    driver.resume_yielded_tasks()
    assert.is_true(store:consume_global_boards_dirty(), "异步查名完成后应标脏广播")
    driver.flush_tasks()
    payload = store:build_broadcast_payload({}, 0)
    assert.are.equal("离线恢复名", payload.boards.kill.global[1].name)
    assert.are.equal(1, #driver.displayNameCalls)
  end)
end)
