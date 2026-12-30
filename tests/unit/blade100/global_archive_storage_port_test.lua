local HostTestEnv = require("tests.support.host_test_env")
local FakeHost = require("tests.support.fake_host")

local KILL_ARCHIVE_NAME = "全服击杀数"
local RESPAWN_ARCHIVE_NAME = "全服复活数"

describe("blade100 全服历史排行宿主自定义数据端口 (#226)", function()
  it("真实宿主按名称运行时解析整型自定义数据 ID，不硬编码数字编号", function()
    local _, driver = HostTestEnv.create({
      archiveIds = {
        [KILL_ARCHIVE_NAME] = 7701,
        [RESPAWN_ARCHIVE_NAME] = 7702,
      },
    })
    local started = driver.start_host()
    local storage = started.host.storage

    local killId, killErr = storage.resolve_archive_id(KILL_ARCHIVE_NAME)
    local respawnId, respawnErr = storage.resolve_archive_id(RESPAWN_ARCHIVE_NAME)

    assert.are.equal(7701, killId)
    assert.is_nil(killErr)
    assert.are.equal(7702, respawnId)
    assert.is_nil(respawnErr)
    assert.are.equal(2, #driver.archiveIdLookups)
    assert.are.equal(KILL_ARCHIVE_NAME, driver.archiveIdLookups[1].name)
    assert.are.equal(RESPAWN_ARCHIVE_NAME, driver.archiveIdLookups[2].name)

    local _, otherDriver = HostTestEnv.create({
      archiveIds = {
        [KILL_ARCHIVE_NAME] = 9911,
        [RESPAWN_ARCHIVE_NAME] = 9912,
      },
    })
    local otherStarted = otherDriver.start_host()
    assert.are.equal(9911, otherStarted.host.storage.resolve_archive_id(KILL_ARCHIVE_NAME))
    assert.are.equal(9912, otherStarted.host.storage.resolve_archive_id(RESPAWN_ARCHIVE_NAME))
  end)

  it("真实宿主读取区分首次无记录默认 0、已有累计值与读取失败", function()
    local _, driver = HostTestEnv.create({
      archiveIds = {
        [KILL_ARCHIVE_NAME] = 7701,
        [RESPAWN_ARCHIVE_NAME] = 7702,
      },
      archiveTable = {
        u1 = { kill = 12, respawn = 3 },
      },
    })
    local started = driver.start_host()
    local storage = started.host.storage
    local p1 = driver.add_player("u1", "P1")
    local p2 = driver.add_player("u2", "P2")

    local ok1, values1, err1 = storage.load_player_archives(p1)
    assert.is_true(ok1)
    assert.is_nil(err1)
    assert.are.same({ kill = 12, respawn = 3 }, values1)

    local ok2, values2, err2 = storage.load_player_archives(p2)
    assert.is_true(ok2)
    assert.is_nil(err2)
    assert.are.same({ kill = 0, respawn = 0 }, values2)

    driver.set_archive_read_handler(function()
      error("read unavailable")
    end)
    local ok3, values3, err3 = storage.load_player_archives(p1)
    assert.is_false(ok3)
    assert.is_nil(values3)
    assert.is_not_nil(err3)
    assert.is_truthy(tostring(err3):find("read unavailable", 1, true))
  end)

  it("真实宿主写入绝对值前校验玩家仍有效，失败受保护并返回成败", function()
    local _, driver = HostTestEnv.create({
      archiveIds = {
        [KILL_ARCHIVE_NAME] = 7701,
        [RESPAWN_ARCHIVE_NAME] = 7702,
      },
      archiveTable = {
        u1 = { kill = 5, respawn = 1 },
      },
    })
    local started = driver.start_host()
    local storage = started.host.storage
    local p1 = driver.add_player("u1", "P1")

    local ok, err = storage.save_player_archives(p1, { kill = 25, respawn = 4 })
    assert.is_true(ok)
    assert.is_nil(err)
    assert.are.equal(2, #driver.archiveSetCalls)
    assert.are.equal(7701, driver.archiveSetCalls[1].key)
    assert.are.equal(25, driver.archiveSetCalls[1].value)
    assert.are.equal(7702, driver.archiveSetCalls[2].key)
    assert.are.equal(4, driver.archiveSetCalls[2].value)

    local okAfter, valuesAfter = storage.load_player_archives(p1)
    assert.is_true(okAfter)
    assert.are.same({ kill = 25, respawn = 4 }, valuesAfter)

    driver.remove_player(p1)
    local callsBeforeInvalid = #driver.archiveSetCalls
    local okInvalid, invalidErr = storage.save_player_archives(p1, { kill = 26, respawn = 5 })
    assert.is_false(okInvalid)
    assert.is_not_nil(invalidErr)
    assert.are.equal(callsBeforeInvalid, #driver.archiveSetCalls)

    local p2 = driver.add_player("u2", "P2")
    driver.set_archive_write_handler(function()
      error("write unavailable")
    end)
    local okFail, failErr = storage.save_player_archives(p2, { kill = 1, respawn = 1 })
    assert.is_false(okFail)
    assert.is_truthy(tostring(failErr):find("write unavailable", 1, true))
  end)

  it("旧宿主玩家引用不能把绝对值写到同一编号的新会话", function()
    local _, driver = HostTestEnv.create({
      archiveIds = {
        [KILL_ARCHIVE_NAME] = 7701,
        [RESPAWN_ARCHIVE_NAME] = 7702,
      },
    })
    local storage = driver.start_host().host.storage
    local previousPlayer = driver.add_player("u1", "旧会话")
    local currentPlayer = driver.make_player("u1", "新会话")
    driver.set_online(currentPlayer)

    local ok, err = storage.save_player_archives(previousPlayer, { kill = 1, respawn = 1 })
    assert.is_false(ok)
    assert.are.equal("invalid_player", err)
    assert.are.equal(0, #driver.archiveSetCalls)
  end)

  it("真实宿主在自定义数据未配置或 ArchiveService 不可用时安全降级并记录状态", function()
    local _, missingDriver = HostTestEnv.create({
      archiveIds = {
        [KILL_ARCHIVE_NAME] = 7701,
      },
    })
    local missingStarted = missingDriver.start_host()
    local missingStorage = missingStarted.host.storage
    local p1 = missingDriver.add_player("u1", "P1")

    local missingId, missingErr = missingStorage.resolve_archive_id(RESPAWN_ARCHIVE_NAME)
    assert.is_nil(missingId)
    assert.is_not_nil(missingErr)
    local missingStatus = missingStorage.get_storage_status()
    assert.is_true(missingStatus.degraded)
    assert.is_true(missingStatus.archives[RESPAWN_ARCHIVE_NAME].degraded)

    local okRead, valuesRead, errRead = missingStorage.load_player_archives(p1)
    assert.is_false(okRead)
    assert.is_nil(valuesRead)
    assert.is_not_nil(errRead)
    local okWrite, errWrite = missingStorage.save_player_archives(p1, { kill = 1, respawn = 1 })
    assert.is_false(okWrite)
    assert.is_not_nil(errWrite)
    assert.are.equal(0, #missingDriver.archiveSetCalls)

    local _, downDriver = HostTestEnv.create({
      enableArchiveService = false,
    })
    local downStarted = downDriver.start_host()
    local downStorage = downStarted.host.storage
    local downPlayer = downDriver.add_player("u2", "P2")

    local downId, downErr = downStorage.resolve_archive_id(KILL_ARCHIVE_NAME)
    assert.is_nil(downId)
    assert.is_not_nil(downErr)
    local downStatus = downStorage.get_storage_status()
    assert.is_true(downStatus.degraded)
    assert.is_true(downStatus.services.ArchiveService.degraded)

    assert.is_false(downStorage.load_player_archives(downPlayer))
    assert.is_false(downStorage.save_player_archives(downPlayer, { kill = 1, respawn = 1 }))
    assert.are.equal(0, #downDriver.archiveSetCalls)
  end)

  it("仿真宿主支持注入读取失败、写入失败、未配置与不可用并保持同等端口行为", function()
    local host = FakeHost.new({
      archive_ids = {
        [KILL_ARCHIVE_NAME] = 8801,
        [RESPAWN_ARCHIVE_NAME] = 8802,
      },
      archive_values = {
        u1 = { kill = 9, respawn = 2 },
      },
    })
    local storage = host.ports.storage
    local player = { userId = "u1" }

    assert.are.equal(8801, storage.resolve_archive_id(KILL_ARCHIVE_NAME))
    assert.are.equal(8802, storage.resolve_archive_id(RESPAWN_ARCHIVE_NAME))
    assert.are.equal("archive_not_configured:unknown", select(2, storage.resolve_archive_id("unknown")))

    local okRead, values = storage.load_player_archives(player)
    assert.is_true(okRead)
    assert.are.same({ kill = 9, respawn = 2 }, values)

    local okNew, newValues = storage.load_player_archives({ userId = "u_new" })
    assert.is_true(okNew)
    assert.are.same({ kill = 0, respawn = 0 }, newValues)

    host:set_load_archive_handler(function()
      error("fake read failure")
    end)
    local okFailRead, failValues, failReadErr = storage.load_player_archives(player)
    assert.is_false(okFailRead)
    assert.is_nil(failValues)
    assert.is_truthy(tostring(failReadErr):find("fake read failure", 1, true))
    host:set_load_archive_handler(nil)

    host:set_save_archive_handler(function()
      error("fake write failure")
    end)
    local okFailWrite, failWriteErr = storage.save_player_archives(player, { kill = 10, respawn = 3 })
    assert.is_false(okFailWrite)
    assert.is_truthy(tostring(failWriteErr):find("fake write failure", 1, true))
    assert.are.equal(0, #host:get_archive_writes())
    host:set_save_archive_handler(nil)

    local okWrite, writeErr = storage.save_player_archives({ userId = "u2" }, { kill = 7, respawn = 4 })
    assert.is_true(okWrite)
    assert.is_nil(writeErr)
    assert.are.equal(1, #host:get_archive_writes())
    assert.are.equal(7, host:get_archive_writes()[1].kill)
    assert.are.equal(4, host:get_archive_writes()[1].respawn)
    local okReload, reloaded = storage.load_player_archives({ userId = "u2" })
    assert.is_true(okReload)
    assert.are.same({ kill = 7, respawn = 4 }, reloaded)

    host:invalidate_archive_player("u2")
    local okInvalid, invalidErr = storage.save_player_archives({ userId = "u2" }, { kill = 8, respawn = 5 })
    assert.is_false(okInvalid)
    assert.is_not_nil(invalidErr)
    assert.are.equal(1, #host:get_archive_writes())

    local missingHost = FakeHost.new({ archive_ids = { [KILL_ARCHIVE_NAME] = 8801 } })
    local missingStorage = missingHost.ports.storage
    local missingOk, missingValues, missingReadErr = missingStorage.load_player_archives({ userId = "u1" })
    assert.is_false(missingOk)
    assert.is_nil(missingValues)
    assert.is_not_nil(missingReadErr)
    assert.is_true(missingStorage.get_storage_status().degraded)
    assert.is_true(missingStorage.get_storage_status().archives[RESPAWN_ARCHIVE_NAME].degraded)

    local downHost = FakeHost.new({ archive_service_available = false })
    local downStorage = downHost.ports.storage
    local downOk, downValues, downReadErr = downStorage.load_player_archives({ userId = "u1" })
    assert.is_false(downOk)
    assert.is_nil(downValues)
    assert.is_not_nil(downReadErr)
    assert.is_true(downStorage.get_storage_status().degraded)
    assert.is_true(downStorage.get_storage_status().services.ArchiveService.degraded)
  end)

  it("真实宿主在可挂起协程内以降序自定义数据类型拉取内嵌榜并截取前 10 名", function()
    local rows = {}
    for i = 1, 13 do
      rows[i] = {
        rank_key = "p" .. tostring(i),
        score = 100 - i,
        ranking = i,
      }
    end
    local _, driver = HostTestEnv.create({
      archiveIds = {
        [KILL_ARCHIVE_NAME] = 7701,
        [RESPAWN_ARCHIVE_NAME] = 7702,
      },
      embedRanks = {
        ["7701"] = rows,
        ["7702"] = {},
      },
    })
    local started = driver.start_host()
    local storage = started.host.storage

    local callsBefore = #driver.embedRankCalls
    local top = storage.fetch_embed_rank(7701)
    assert.are.equal(10, #top)
    assert.are.same({ rank_key = "p1", score = 99, ranking = 1 }, top[1])
    assert.are.same({ rank_key = "p10", score = 90, ranking = 10 }, top[10])
    assert.are.equal(callsBefore + 1, #driver.embedRankCalls)
    local call = driver.embedRankCalls[callsBefore + 1]
    assert.are.equal("archive", call.rankType)
    assert.are.equal("7701", call.key)
    assert.is_true(call.reverse)
    assert.is_true(call.yieldable)

    local limited = storage.fetch_embed_rank(7701, 3)
    assert.are.equal(3, #limited)
    local capped = storage.fetch_embed_rank(7701, 50)
    assert.are.equal(10, #capped)

    local insideCoroutine = nil
    local co = coroutine.create(function()
      insideCoroutine = storage.fetch_embed_rank(7702)
    end)
    local okResume, resumeErr = coroutine.resume(co)
    assert.is_true(okResume, tostring(resumeErr))
    assert.are.same({}, insideCoroutine)
    assert.is_true(driver.embedRankCalls[#driver.embedRankCalls].yieldable)
  end)

  it("真实宿主在 RankService 不可用、抛错或返回空表时优雅返回空表并记录降级", function()
    local _, downDriver = HostTestEnv.create({
      enableRankService = false,
    })
    local downStarted = downDriver.start_host()
    local downStorage = downStarted.host.storage
    local downRows = downStorage.fetch_embed_rank(7701)
    assert.are.same({}, downRows)
    local downStatus = downStorage.get_storage_status()
    assert.is_true(downStatus.degraded)
    assert.is_true(downStatus.services.RankService.degraded)

    local _, errorDriver = HostTestEnv.create({
      embedRankHandler = function()
        error("rank query failed")
      end,
    })
    local errorStarted = errorDriver.start_host()
    local errorStorage = errorStarted.host.storage
    assert.are.same({}, errorStorage.fetch_embed_rank(7701))
    assert.is_true(errorStorage.get_storage_status().services.RankService.degraded)

    local _, emptyDriver = HostTestEnv.create({
      embedRanks = { ["7701"] = {} },
    })
    local emptyStarted = emptyDriver.start_host()
    local emptyStorage = emptyStarted.host.storage
    assert.are.same({}, emptyStorage.fetch_embed_rank(7701))
    local emptyStatus = emptyStorage.get_storage_status()
    assert.is_false(emptyStatus.services.RankService.degraded)
  end)

  it("仿真宿主支持注入内嵌榜数据、空表、截断、异常与不可用", function()
    local rows = {}
    for i = 1, 12 do
      rows[i] = {
        rank_key = "rank_" .. tostring(i),
        score = 200 - i,
        ranking = i,
      }
    end
    local host = FakeHost.new({
      embed_ranks = {
        ["8801"] = rows,
        ["8802"] = {},
      },
    })
    local storage = host.ports.storage

    local top = storage.fetch_embed_rank(8801)
    assert.are.equal(10, #top)
    assert.are.same({ rank_key = "rank_1", score = 199, ranking = 1 }, top[1])
    assert.are.same({ rank_key = "rank_10", score = 190, ranking = 10 }, top[10])
    assert.are.equal(3, #storage.fetch_embed_rank(8801, 3))
    assert.are.equal(10, #storage.fetch_embed_rank(8801, 99))
    assert.are.same({}, storage.fetch_embed_rank(8802))
    assert.are.equal(4, #host:get_embed_rank_calls())
    assert.are.equal(8801, host:get_embed_rank_calls()[1].archiveId)

    host:set_embed_rank_handler(function()
      error("fake rank failure")
    end)
    assert.are.same({}, storage.fetch_embed_rank(8801))
    assert.is_true(storage.get_storage_status().services.RankService.degraded)
    host:set_embed_rank_handler(nil)

    local downHost = FakeHost.new({ rank_service_available = false })
    local downStorage = downHost.ports.storage
    assert.are.same({}, downStorage.fetch_embed_rank(8801))
    assert.is_true(downStorage.get_storage_status().services.RankService.degraded)
    assert.is_true(downStorage.get_storage_status().degraded)
  end)

  it("真实宿主优先复用在线玩家显示名，离线查询缓存且失败回退 rank_key 不重复请求", function()
    local _, driver = HostTestEnv.create({
      playerNames = {
        u_offline = "离线蛋仔",
      },
    })
    local started = driver.start_host()
    local storage = started.host.storage
    driver.add_player("u_online", "本房蛋仔")

    local online = storage.resolve_display_name("u_online")
    assert.are.equal("本房蛋仔", online)
    assert.are.equal(0, #driver.displayNameCalls)

    local known = storage.resolve_display_name("u_known", "已知显示名")
    assert.are.equal("已知显示名", known)
    assert.are.equal(0, #driver.displayNameCalls)

    local offline = storage.resolve_display_name("u_offline")
    assert.are.equal("离线蛋仔", offline)
    assert.are.equal(1, #driver.displayNameCalls)
    assert.are.equal("u_offline", driver.displayNameCalls[1].userId)
    assert.is_true(driver.displayNameCalls[1].yieldable)
    assert.are.equal("离线蛋仔", storage.resolve_display_name("u_offline"))
    assert.are.equal(1, #driver.displayNameCalls)

    local missing = storage.resolve_display_name("u_missing")
    assert.are.equal("u_missing", missing)
    assert.are.equal(2, #driver.displayNameCalls)
    assert.are.equal("u_missing", storage.resolve_display_name("u_missing"))
    assert.are.equal(2, #driver.displayNameCalls)
  end)

  it("仿真宿主支持注入在线显示名、离线显示名查询与查询失败缓存", function()
    local host = FakeHost.new({
      online_display_names = {
        u_online = "在线蛋仔",
      },
      display_names = {
        u_offline = "离线蛋仔",
      },
    })
    local storage = host.ports.storage

    assert.are.equal("在线蛋仔", storage.resolve_display_name("u_online"))
    assert.are.equal(0, #host:get_display_name_queries())
    assert.are.equal("已知名字", storage.resolve_display_name("u_known", "已知名字"))
    assert.are.equal(0, #host:get_display_name_queries())

    assert.are.equal("离线蛋仔", storage.resolve_display_name("u_offline"))
    assert.are.equal("离线蛋仔", storage.resolve_display_name("u_offline"))
    assert.are.equal(1, #host:get_display_name_queries())
    assert.are.equal("u_offline", host:get_display_name_queries()[1])

    host:set_display_name_handler(function()
      error("fake name lookup failure")
    end)
    assert.are.equal("u_failed", storage.resolve_display_name("u_failed"))
    assert.are.equal("u_failed", storage.resolve_display_name("u_failed"))
    assert.are.equal(2, #host:get_display_name_queries())

    local failedHost = FakeHost.new({
      display_name_handler = function()
        error("offline lookup down")
      end,
    })
    assert.are.equal("u_any", failedHost.ports.storage.resolve_display_name("u_any"))
    assert.are.equal(1, #failedHost:get_display_name_queries())
  end)

  it("降级状态快照为只读副本，外部修改不影响端口内部记录", function()
    local host = FakeHost.new({ archive_service_available = false })
    local storage = host.ports.storage
    storage.resolve_archive_id(KILL_ARCHIVE_NAME)

    local snapshot = storage.get_storage_status()
    assert.is_true(snapshot.services.ArchiveService.degraded)
    snapshot.services.ArchiveService.degraded = false
    snapshot.degraded = false
    snapshot.services.ArchiveService.reason = "tampered"

    local fresh = storage.get_storage_status()
    assert.is_true(fresh.degraded)
    assert.is_true(fresh.services.ArchiveService.degraded)
    assert.is_true(fresh.services.ArchiveService.reason ~= "tampered")
  end)
end)
