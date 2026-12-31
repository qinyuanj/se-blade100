local HostTestEnv = require("tests.support.host_test_env")
local FakeHost = require("tests.support.fake_host")
local Config = require("common.kernel.api").Config

local KILL_ARCHIVE_NAME = "全服击杀数"
local RESPAWN_ARCHIVE_NAME = "全服复活数"

local function fake_archive_player(host, userId, name)
  local existingToken = host:get_archive_session_token(userId)
  if existingToken ~= nil then
    return {
      userId = userId,
      name = name or userId,
      _hostSession = existingToken,
    }
  end
  return host:create_archive_session_player(userId, name)
end

local function entry_value(entries, kind)
  local entry = type(entries) == "table" and entries[kind] or nil
  assert.is_table(entry, "missing archive entry " .. tostring(kind))
  assert.is_true(entry.ok == true, "archive entry failed " .. tostring(kind))
  assert.is_true(entry.configured == true, "archive entry unconfigured " .. tostring(kind))
  return entry.value
end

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

    local ok1, entries1, err1 = storage.load_player_archives(p1)
    assert.is_true(ok1)
    assert.is_nil(err1)
    assert.are.equal(12, entry_value(entries1, "kill"))
    assert.are.equal(3, entry_value(entries1, "respawn"))

    local ok2, entries2, err2 = storage.load_player_archives(p2)
    assert.is_true(ok2)
    assert.is_nil(err2)
    assert.are.equal(0, entry_value(entries2, "kill"))
    assert.are.equal(0, entry_value(entries2, "respawn"))

    driver.set_archive_read_handler(function()
      error("read unavailable")
    end)
    local ok3, entries3, err3 = storage.load_player_archives(p1)
    assert.is_false(ok3)
    assert.is_table(entries3)
    assert.is_false(entries3.kill.ok)
    assert.is_true(entries3.kill.configured)
    assert.is_false(entries3.respawn.ok)
    assert.is_not_nil(err3)
    assert.is_truthy(tostring(err3):find("read unavailable", 1, true))
  end)

  it("真实宿主读取非法自定义数据读数按失败处理，绝不归一化成 0，写值必须为有限非负整数", function()
    local invalidValues = {
      0 / 0,
      math.huge,
      -math.huge,
      1.5,
      -1,
      "12",
    }
    for _, invalid in ipairs(invalidValues) do
      local _, driver = HostTestEnv.create({
        archiveIds = {
          [KILL_ARCHIVE_NAME] = 7701,
          [RESPAWN_ARCHIVE_NAME] = 7702,
        },
        archiveTable = {
          u1 = { kill = invalid, respawn = 3 },
        },
      })
      local storage = driver.start_host().host.storage
      local p1 = driver.add_player("u1", "P1")
      local ok, entries, err = storage.load_player_archives(p1)
      assert.is_false(ok)
      assert.is_table(entries)
      assert.is_true(entries.kill.configured)
      assert.is_false(entries.kill.ok)
      assert.is_not_nil(entries.kill.error)
      assert.are.equal(3, entry_value(entries, "respawn"))
      assert.is_not_nil(err)
      local saveOk, saveEntries, saveErr = storage.save_player_archives(p1, { kill = invalid, respawn = 3 })
      assert.is_false(saveOk)
      assert.is_table(saveEntries)
      assert.is_false(saveEntries.kill.ok)
      assert.is_not_nil(saveErr)
      assert.are.equal(0, #driver.archiveSetCalls)
    end
  end)

  it("真实宿主写入绝对值前校验玩家仍有效，失败受保护并返回每项结果", function()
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

    local ok, writeEntries, err = storage.save_player_archives(p1, { kill = 25, respawn = 4 })
    assert.is_true(ok)
    assert.is_nil(err)
    assert.are.equal(25, writeEntries.kill.value)
    assert.are.equal(4, writeEntries.respawn.value)
    assert.are.equal(2, #driver.archiveSetCalls)
    assert.are.equal(7701, driver.archiveSetCalls[1].key)
    assert.are.equal(25, driver.archiveSetCalls[1].value)
    assert.are.equal(7702, driver.archiveSetCalls[2].key)
    assert.are.equal(4, driver.archiveSetCalls[2].value)

    local okAfter, entriesAfter = storage.load_player_archives(p1)
    assert.is_true(okAfter)
    assert.are.equal(25, entry_value(entriesAfter, "kill"))
    assert.are.equal(4, entry_value(entriesAfter, "respawn"))

    driver.remove_player(p1)
    local callsBeforeInvalid = #driver.archiveSetCalls
    local okInvalid, invalidEntries, invalidErr = storage.save_player_archives(p1, { kill = 26, respawn = 5 })
    assert.is_false(okInvalid)
    assert.is_nil(invalidEntries)
    assert.are.equal("invalid_player", invalidErr)
    assert.are.equal(callsBeforeInvalid, #driver.archiveSetCalls)

    local p2 = driver.add_player("u2", "P2")
    driver.set_archive_write_handler(function()
      error("write unavailable")
    end)
    local okFail, failEntries, failErr = storage.save_player_archives(p2, { kill = 1, respawn = 1 })
    assert.is_false(okFail)
    assert.is_table(failEntries)
    assert.is_false(failEntries.kill.ok)
    assert.is_false(failEntries.respawn.ok)
    assert.is_truthy(tostring(failErr):find("write unavailable", 1, true))
  end)

  it("旧宿主玩家对象与旧运行时描述符都不能把绝对值写到同一编号的新会话", function()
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

    local ok, oldEntries, oldErr = storage.save_player_archives(previousPlayer, { kill = 1, respawn = 1 })
    assert.is_false(ok)
    assert.is_nil(oldEntries)
    assert.are.equal("invalid_player", oldErr)

    local okDescriptor, descriptorEntries, descriptorErr =
      storage.save_player_archives({ userId = "u1" }, { kill = 1, respawn = 1 })
    assert.is_false(okDescriptor)
    assert.is_nil(descriptorEntries)
    assert.are.equal("invalid_player", descriptorErr)
    assert.are.equal(0, #driver.archiveSetCalls)

    local sameSession = driver.add_player("u2", "同会话")
    local okSame, sameEntries, sameErr = storage.save_player_archives(sameSession, { kill = 2, respawn = 1 })
    assert.is_true(okSame)
    assert.is_nil(sameErr)
    assert.are.equal(2, sameEntries.kill.value)
    assert.are.equal(1, sameEntries.respawn.value)
    assert.are.equal(2, #driver.archiveSetCalls)
    assert.are.equal("u2", driver.archiveSetCalls[1].userId)
    assert.is_table(sameSession)
  end)

  it("真实宿主按自定义数据项逐项降级：单项可读写，未配置项跳过且不阻塞已配置项", function()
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

    local okRead, entriesRead = missingStorage.load_player_archives(p1)
    assert.is_true(okRead)
    assert.is_true(entriesRead.kill.configured)
    assert.is_true(entriesRead.kill.ok)
    assert.are.equal(0, entriesRead.kill.value)
    assert.is_false(entriesRead.respawn.configured)
    assert.is_true(entriesRead.respawn.skipped)

    local okWrite, entriesWrite, errWrite =
      missingStorage.save_player_archives(p1, { kill = 1, respawn = 1 })
    assert.is_true(okWrite)
    assert.is_nil(errWrite)
    assert.is_true(entriesWrite.kill.ok)
    assert.is_false(entriesWrite.respawn.configured)
    assert.are.equal(1, #missingDriver.archiveSetCalls)
    assert.are.equal(7701, missingDriver.archiveSetCalls[1].key)
    assert.are.equal(1, missingDriver.archiveSetCalls[1].value)

    local okReload, entriesReload = missingStorage.load_player_archives(p1)
    assert.is_true(okReload)
    assert.are.equal(1, entry_value(entriesReload, "kill"))

    local _, noneDriver = HostTestEnv.create({
      archiveIds = {},
    })
    local noneStorage = noneDriver.start_host().host.storage
    local nonePlayer = noneDriver.add_player("u_none", "None")
    local okNone, entriesNone = noneStorage.load_player_archives(nonePlayer)
    assert.is_true(okNone)
    assert.is_false(entriesNone.kill.configured)
    assert.is_false(entriesNone.respawn.configured)
    local okNoneWrite, entriesNoneWrite, noneErr =
      noneStorage.save_player_archives(nonePlayer, { kill = 9, respawn = 9 })
    assert.is_true(okNoneWrite)
    assert.is_nil(noneErr)
    assert.is_false(entriesNoneWrite.kill.configured)
    assert.is_false(entriesNoneWrite.respawn.configured)
    assert.are.equal(0, #noneDriver.archiveSetCalls)

    local _, downDriver = HostTestEnv.create({
      enableArchiveService = false,
    })
    local downStarted = downDriver.start_host()
    local downStorage = downStarted.host.storage
    local downPlayer = downDriver.add_player("u2", "P2")

    local downId, downErr = downStorage.resolve_archive_id(KILL_ARCHIVE_NAME)
    assert.is_nil(downId)
    assert.is_not_nil(downErr)
    local downOk, downEntries = downStorage.load_player_archives(downPlayer)
    assert.is_false(downOk)
    assert.is_true(downEntries.kill.configured)
    assert.is_false(downEntries.kill.ok)
    assert.is_true(downEntries.respawn.configured)
    assert.is_false(downEntries.respawn.ok)
    local downSaveOk, downSaveEntries, downSaveErr =
      downStorage.save_player_archives(downPlayer, { kill = 1, respawn = 1 })
    assert.is_false(downSaveOk)
    assert.is_false(downSaveEntries.kill.ok)
    assert.is_false(downSaveEntries.respawn.ok)
    assert.is_not_nil(downSaveErr)
    assert.are.equal(0, #downDriver.archiveSetCalls)
  end)

  it("仿真宿主支持读取失败、写入失败、非法值、逐项未配置与不可用，并保持同等端口行为", function()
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
    local player = fake_archive_player(host, "u1")

    assert.are.equal(8801, storage.resolve_archive_id(KILL_ARCHIVE_NAME))
    assert.are.equal(8802, storage.resolve_archive_id(RESPAWN_ARCHIVE_NAME))
    assert.are.equal("archive_not_configured:unknown", select(2, storage.resolve_archive_id("unknown")))

    local okRead, entries = storage.load_player_archives(player)
    assert.is_true(okRead)
    assert.are.equal(9, entry_value(entries, "kill"))
    assert.are.equal(2, entry_value(entries, "respawn"))

    local okNew, newEntries = storage.load_player_archives(fake_archive_player(host, "u_new"))
    assert.is_true(okNew)
    assert.are.equal(0, entry_value(newEntries, "kill"))
    assert.are.equal(0, entry_value(newEntries, "respawn"))

    host:set_load_archive_handler(function()
      error("fake read failure")
    end)
    local okFailRead, failEntries, failReadErr = storage.load_player_archives(player)
    assert.is_false(okFailRead)
    assert.is_table(failEntries)
    assert.is_false(failEntries.kill.ok)
    assert.is_false(failEntries.respawn.ok)
    assert.is_truthy(tostring(failReadErr):find("fake read failure", 1, true))
    host:set_load_archive_handler(nil)

    for _, invalid in ipairs({ 0 / 0, math.huge, -math.huge, 1.5, -1, "bad" }) do
      host:set_load_archive_handler(function()
        return invalid
      end)
      local okBad, badEntries = storage.load_player_archives(player)
      assert.is_false(okBad)
      assert.is_false(badEntries.kill.ok)
      assert.is_false(badEntries.respawn.ok)
    end
    host:set_load_archive_handler(nil)

    host:set_save_archive_handler(function()
      error("fake write failure")
    end)
    local okFailWrite, failWriteEntries, failWriteErr =
      storage.save_player_archives(player, { kill = 10, respawn = 3 })
    assert.is_false(okFailWrite)
    assert.is_false(failWriteEntries.kill.ok)
    assert.is_truthy(tostring(failWriteErr):find("fake write failure", 1, true))
    assert.are.equal(0, #host:get_archive_writes())
    host:set_save_archive_handler(nil)

    for _, invalid in ipairs({ 0 / 0, math.huge, -math.huge, 1.5, -1, "7" }) do
      local okInvalidWrite, invalidWriteEntries, invalidWriteErr =
        storage.save_player_archives(player, { kill = invalid, respawn = 3 })
      assert.is_false(okInvalidWrite)
      assert.is_false(invalidWriteEntries.kill.ok)
      assert.is_false(invalidWriteEntries.respawn.ok)
      assert.is_not_nil(invalidWriteErr)
      assert.are.equal(0, #host:get_archive_writes())
    end

    local u2Player = fake_archive_player(host, "u2")
    local okWrite, writeEntries, writeErr = storage.save_player_archives(u2Player, { kill = 7, respawn = 4 })
    assert.is_true(okWrite)
    assert.is_nil(writeErr)
    assert.are.equal(7, writeEntries.kill.value)
    assert.are.equal(4, writeEntries.respawn.value)
    assert.are.equal(1, #host:get_archive_writes())
    assert.are.equal(7, host:get_archive_writes()[1].kill)
    assert.are.equal(4, host:get_archive_writes()[1].respawn)
    local okReload, reloaded = storage.load_player_archives(u2Player)
    assert.is_true(okReload)
    assert.are.equal(7, entry_value(reloaded, "kill"))
    assert.are.equal(4, entry_value(reloaded, "respawn"))

    host:invalidate_archive_player("u2")
    local okInvalid, invalidEntries, invalidErr = storage.save_player_archives(u2Player, { kill = 8, respawn = 5 })
    assert.is_false(okInvalid)
    assert.is_nil(invalidEntries)
    assert.are.equal("invalid_player", invalidErr)
    assert.are.equal(1, #host:get_archive_writes())

    local missingHost = FakeHost.new({ archive_ids = { [KILL_ARCHIVE_NAME] = 8801 } })
    local missingStorage = missingHost.ports.storage
    local missingPlayer = fake_archive_player(missingHost, "u1")
    local missingOk, missingEntries = missingStorage.load_player_archives(missingPlayer)
    assert.is_true(missingOk)
    assert.is_true(missingEntries.kill.ok)
    assert.is_false(missingEntries.respawn.configured)
    local missingWriteOk, missingWriteEntries = missingStorage.save_player_archives(missingPlayer, { kill = 3 })
    assert.is_true(missingWriteOk)
    assert.are.equal(3, missingWriteEntries.kill.value)
    assert.is_false(missingWriteEntries.respawn.configured)

    local downHost = FakeHost.new({ archive_service_available = false })
    local downStorage = downHost.ports.storage
    local downPlayer = fake_archive_player(downHost, "u1")
    local downOk, downEntries, downReadErr = downStorage.load_player_archives(downPlayer)
    assert.is_false(downOk)
    assert.is_true(downEntries.kill.configured)
    assert.is_false(downEntries.kill.ok)
    assert.is_not_nil(downReadErr)
    local downWriteOk, downWriteEntries = downStorage.save_player_archives(downPlayer, { kill = 1, respawn = 1 })
    assert.is_false(downWriteOk)
    assert.is_false(downWriteEntries.kill.ok)
    assert.are.equal(0, #downHost:get_archive_writes())

    local noneHost = FakeHost.new({ archive_ids = {} })
    local noneStorage = noneHost.ports.storage
    local nonePlayer = fake_archive_player(noneHost, "u_none")
    local noneReadOk, noneEntries = noneStorage.load_player_archives(nonePlayer)
    assert.is_true(noneReadOk)
    assert.is_false(noneEntries.kill.configured)
    assert.is_false(noneEntries.respawn.configured)
    assert.is_true(noneEntries.kill.skipped)
    assert.is_true(noneEntries.respawn.skipped)
    local noneWriteOk, noneWriteEntries, noneWriteErr =
      noneStorage.save_player_archives(nonePlayer, { kill = 1, respawn = 1 })
    assert.is_true(noneWriteOk)
    assert.is_nil(noneWriteErr)
    assert.is_false(noneWriteEntries.kill.configured)
    assert.is_false(noneWriteEntries.respawn.configured)
    assert.are.equal(0, #noneHost:get_archive_writes())
  end)

  it("仿真宿主按会话校验玩家引用，旧描述符在换新会话对象后拒绝写", function()
    local host = FakeHost.new()
    local storage = host.ports.storage
    local oldSession = { userId = "u1", UserId = 1001 }
    local newSession = { userId = "u1", UserId = 1002 }
    host:register_archive_session("u1", oldSession)
    host:replace_archive_session("u1", newSession)

    local oldDescriptor = { userId = "u1" }
    local okOld, oldEntries, oldErr = storage.save_player_archives(oldDescriptor, { kill = 1, respawn = 1 })
    assert.is_false(okOld)
    assert.is_nil(oldEntries)
    assert.are.equal("invalid_player", oldErr)
    assert.are.equal(0, #host:get_archive_writes())

    local okNewObject, newEntries, newErr = storage.save_player_archives(newSession, { kill = 2, respawn = 1 })
    assert.is_true(okNewObject)
    assert.is_nil(newErr)
    assert.are.equal(2, newEntries.kill.value)
    assert.are.equal(newSession, host:get_archive_writes()[1].player)

    local sameSession = { userId = "u2", UserId = 2001 }
    host:register_archive_session("u2", sameSession)
    local okSameDescriptor, sameEntries, sameErr =
      storage.save_player_archives(sameSession, { kill = 3, respawn = 2 })
    assert.is_true(okSameDescriptor)
    assert.is_nil(sameErr)
    assert.are.equal(3, sameEntries.kill.value)
    assert.are.equal(3, host:get_archive_writes()[2].kill)
    assert.are.equal(2, host:get_archive_writes()[2].respawn)
    assert.are.equal(sameSession, host:get_archive_writes()[2].player)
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

  it("真实宿主与仿真宿主拉榜都先过滤空 rank_key/非法行再截断前 10", function()
    local rows = {}
    for i = 1, 11 do
      rows[#rows + 1] = {
        rank_key = "valid_" .. tostring(i),
        score = 1000 - i,
        ranking = i,
      }
      if i == 1 then
        rows[#rows + 1] = { rank_key = "", score = 9999, ranking = 100 }
        rows[#rows + 1] = { rank_key = nil, score = 9999, ranking = 100 }
        rows[#rows + 1] = "bad-row"
      end
    end
    local _, driver = HostTestEnv.create({
      archiveIds = {
        [KILL_ARCHIVE_NAME] = 7701,
        [RESPAWN_ARCHIVE_NAME] = 7702,
      },
      embedRanks = { ["7701"] = rows },
    })
    local realStorage = driver.start_host().host.storage
    local realTop = realStorage.fetch_embed_rank(7701)
    assert.are.equal(10, #realTop)
    for i = 1, 10 do
      assert.are.equal("valid_" .. tostring(i), realTop[i].rank_key)
    end

    local host = FakeHost.new({
      embed_ranks = { ["8801"] = rows },
    })
    local fakeTop = host.ports.storage.fetch_embed_rank(8801)
    assert.are.equal(10, #fakeTop)
    for i = 1, 10 do
      assert.are.equal("valid_" .. tostring(i), fakeTop[i].rank_key)
    end
  end)

  it("真实宿主在 RankService 不可用、抛错或返回空表时优雅返回空表", function()
    local _, downDriver = HostTestEnv.create({
      enableRankService = false,
    })
    local downStarted = downDriver.start_host()
    local downStorage = downStarted.host.storage
    assert.are.same({}, downStorage.fetch_embed_rank(7701))

    local _, errorDriver = HostTestEnv.create({
      embedRankHandler = function()
        error("rank query failed")
      end,
    })
    local errorStarted = errorDriver.start_host()
    local errorStorage = errorStarted.host.storage
    assert.are.same({}, errorStorage.fetch_embed_rank(7701))

    local _, emptyDriver = HostTestEnv.create({
      embedRanks = { ["7701"] = {} },
    })
    local emptyStarted = emptyDriver.start_host()
    local emptyStorage = emptyStarted.host.storage
    assert.are.same({}, emptyStorage.fetch_embed_rank(7701))
  end)

  it("真实宿主异步拉榜在 Task 缺失或调度抛错时立即返回 false 且不执行查询", function()
    for _, scenario in ipairs({
      { name = "Task 缺失", opts = { taskServiceUnavailable = true } },
      { name = "Task.Spawn 抛错", opts = { failTaskSpawn = true } },
    }) do
      local _, driver = HostTestEnv.create({
        archiveIds = { [KILL_ARCHIVE_NAME] = 7701, [RESPAWN_ARCHIVE_NAME] = 7702 },
        embedRankHandler = function()
          error("query must not run on caller stack")
        end,
        taskServiceUnavailable = scenario.opts.taskServiceUnavailable,
        failTaskSpawn = scenario.opts.failTaskSpawn,
      })
      local storage = driver.start_host().host.storage
      local callbackCount = 0
      local scheduled = storage.fetch_embed_rank_async(7701, 10, function()
        callbackCount = callbackCount + 1
      end)
      assert.is_false(scheduled, scenario.name .. " 应明确返回 false")
      assert.are.equal(0, #driver.embedRankCalls, scenario.name .. " 不得在调用方栈执行查询")
      assert.are.equal(0, callbackCount, scenario.name .. " 不得回调")
    end
  end)

  it("真实宿主异步拉榜经 Task 排队，查询挂起时调用方立即返回且不阻塞主循环", function()
    local _, driver = HostTestEnv.create({
      archiveIds = { [KILL_ARCHIVE_NAME] = 7701, [RESPAWN_ARCHIVE_NAME] = 7702 },
      embedRanks = {
        ["7701"] = { { rank_key = "queued_top", score = 8, ranking = 1 } },
      },
      deferTaskSpawn = true,
    })
    local storage = driver.start_host().host.storage
    driver.flush_tasks()
    local pendingBefore = driver.get_pending_task_count()
    local callsBefore = #driver.embedRankCalls
    local completedRows = nil
    local scheduled = storage.fetch_embed_rank_async(7701, 10, function(rows)
      completedRows = rows
    end)
    assert.is_true(scheduled)
    assert.are.equal(callsBefore, #driver.embedRankCalls, "查询必须等待异步任务执行，不得阻塞调用方")
    assert.are.equal(pendingBefore + 1, driver.get_pending_task_count())
    driver.flush_tasks()
    assert.are.equal(callsBefore + 1, #driver.embedRankCalls)
    assert.is_table(completedRows)
    assert.are.equal("queued_top", completedRows[1].rank_key)
  end)

  it("真实宿主异步写自定义数据经 Task 调度，Task 缺失或抛错时返回 false 且不退回同步写", function()
    local _, deferDriver = HostTestEnv.create({
      deferTaskSpawn = true,
      archiveTable = { u1 = { kill = 10, respawn = 5 } },
    })
    local deferStorage = deferDriver.start_host().host.storage
    local player = deferDriver.add_player("u1", "U1")
    local pendingBefore = deferDriver.get_pending_task_count()
    local completed = nil
    local scheduled = deferStorage.save_player_archives_async(player, 12, 6, function(_, killValue, respawnValue, ok, result)
      completed = { kill = killValue, respawn = respawnValue, ok = ok, result = result }
    end)
    assert.is_true(scheduled)
    assert.is_true(deferDriver.get_pending_task_count() > pendingBefore, "写存档应排队到 Task")
    assert.are.equal(10, deferDriver.archiveTable.u1.kill, "排队时不得同步写")
    assert.are.equal(5, deferDriver.archiveTable.u1.respawn)
    deferDriver.flush_tasks()
    assert.are.equal(12, deferDriver.archiveTable.u1.kill)
    assert.are.equal(6, deferDriver.archiveTable.u1.respawn)
    assert.is_table(completed)
    assert.is_true(completed.ok)
    assert.are.equal(12, completed.kill)
    assert.are.equal(6, completed.respawn)

    for _, scenario in ipairs({
      { name = "Task 缺失", opts = { taskServiceUnavailable = true } },
      { name = "Task.Spawn 抛错", opts = { failTaskSpawn = true } },
    }) do
      local _, driver = HostTestEnv.create({
        archiveTable = { u1 = { kill = 10, respawn = 5 } },
        taskServiceUnavailable = scenario.opts.taskServiceUnavailable,
        failTaskSpawn = scenario.opts.failTaskSpawn,
      })
      local storage = driver.start_host().host.storage
      local p1 = driver.add_player("u1", "U1")
      local callbackCount = 0
      local ok = storage.save_player_archives_async(p1, 12, 6, function()
        callbackCount = callbackCount + 1
      end)
      assert.is_false(ok, scenario.name .. " 应明确返回 false")
      assert.are.equal(0, callbackCount, scenario.name .. " 不得回调")
      assert.are.equal(0, #driver.archiveSetCalls, scenario.name .. " 不得退回同步写")
    end
  end)

  it("仿真宿主异步拉榜调度不可用时本轮降级为空榜且不调用同步端口", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local host = FakeHost.new({
      archive_ids = {
        [KILL_ARCHIVE_NAME] = 8801,
        [RESPAWN_ARCHIVE_NAME] = 8802,
      },
      embed_ranks = {
        ["8801"] = { { rank_key = "should_not_appear", score = 99, ranking = 1 } },
      },
      embed_rank_async_unavailable = true,
    })
    local store = LeaderboardStore.new(host.ports.storage, { now = function() return 0 end })
    assert.are.equal(0, #host:get_embed_rank_calls())
    local payload = store:build_broadcast_payload({}, 0)
    assert.are.equal(0, #payload.boards.kill.global)
    assert.are.equal(0, #payload.boards.respawn.global)
    assert.is_true(store:consume_global_boards_dirty(), "本轮应完成而非永久 in-flight")
  end)

  it("全服榜只走异步端口：缺失、返回 false、抛错或挂起均不阻塞且不调用同步端口", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local killName = Config.GLOBAL_ARCHIVE_NAMES.KILL
    local respawnName = Config.GLOBAL_ARCHIVE_NAMES.RESPAWN
    local function base_storage(kind)
      local syncCalls = 0
      local storage = {
        resolve_archive_id = function(name)
          if name == killName then
            return 101
          end
          if name == respawnName then
            return 102
          end
          return nil
        end,
        fetch_embed_rank = function()
          syncCalls = syncCalls + 1
          return { { rank_key = "sync_bad", score = 1, ranking = 1 } }
        end,
      }
      if kind == "false" then
        storage.fetch_embed_rank_async = function()
          return false
        end
      elseif kind == "throw" then
        storage.fetch_embed_rank_async = function()
          error("async schedule failed")
        end
      elseif kind == "hang" then
        storage.pending = {}
        storage.fetch_embed_rank_async = function(archiveId, _, onComplete)
          storage.pending[archiveId] = onComplete
          return true
        end
      elseif kind == "partial_false" then
        storage.fetch_embed_rank_async = function(archiveId, _, onComplete)
          if archiveId == 101 then
            storage.killCallback = onComplete
            return true
          end
          return false
        end
      end
      return storage, function()
        return syncCalls
      end
    end

    for _, kind in ipairs({ "missing", "false", "throw" }) do
      local storage, getSyncCalls = base_storage(kind)
      local store = LeaderboardStore.new(storage, { now = function() return 0 end })
      assert.are.equal(0, getSyncCalls(), kind .. " 不得退回同步端口")
      local payload = store:build_broadcast_payload({}, 0)
      assert.are.equal(0, #payload.boards.kill.global)
      assert.are.equal(0, #payload.boards.respawn.global)
      assert.is_true(store:consume_global_boards_dirty(), kind .. " 本轮应完成而非永久 in-flight")
    end

    local hangStorage, getHangSyncCalls = base_storage("hang")
    local hungStore = LeaderboardStore.new(hangStorage, { now = function() return 0 end })
    assert.are.equal(0, getHangSyncCalls(), "挂起查询不得退回同步端口")
    assert.is_function(hangStorage.pending[101])
    assert.is_function(hangStorage.pending[102])
    assert.is_false(hungStore:consume_global_boards_dirty())
    hangStorage.pending[101]({ { rank_key = "late_k", score = 8, ranking = 1 } })
    assert.is_false(hungStore:consume_global_boards_dirty())
    hangStorage.pending[102]({ { rank_key = "late_r", score = 2, ranking = 1 } })
    local hungPayload = hungStore:build_broadcast_payload({}, 0)
    assert.are.equal("late_k", hungPayload.boards.kill.global[1].rank_key)
    assert.are.equal("late_r", hungPayload.boards.respawn.global[1].rank_key)
    assert.is_true(hungStore:consume_global_boards_dirty())

    local partialStorage, getPartialSyncCalls = base_storage("partial_false")
    local partialStore = LeaderboardStore.new(partialStorage, { now = function() return 0 end })
    assert.are.equal(0, getPartialSyncCalls())
    assert.is_false(partialStore:consume_global_boards_dirty())
    partialStorage.killCallback({ { rank_key = "only_k", score = 9, ranking = 1 } })
    local partialPayload = partialStore:build_broadcast_payload({}, 0)
    assert.are.equal("only_k", partialPayload.boards.kill.global[1].rank_key)
    assert.are.equal(0, #partialPayload.boards.respawn.global)
    assert.is_true(partialStore:consume_global_boards_dirty())
  end)

  it("仓库归一化先过滤空 rank_key 与非法行再截取前 10 条有效记录", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local killName = Config.GLOBAL_ARCHIVE_NAMES.KILL
    local rows = {
      { rank_key = "", score = 9999, ranking = 1 },
      { rank_key = nil, score = 9999, ranking = 2 },
      "invalid-row",
    }
    for i = 1, 11 do
      rows[#rows + 1] = { rank_key = "valid_" .. i, score = 100 - i, ranking = i + 10 }
    end
    local storage = {
      resolve_archive_id = function(name)
        return name == killName and 101 or 102
      end,
      fetch_embed_rank_async = function(archiveId, _, onComplete)
        onComplete(archiveId == 101 and rows or {})
        return true
      end,
    }
    local store = LeaderboardStore.new(storage, { now = function() return 0 end })
    local payload = store:build_broadcast_payload({}, 0)
    local globalKill = payload.boards.kill.global
    assert.are.equal(10, #globalKill)
    for i = 1, 10 do
      assert.are.equal("valid_" .. i, globalKill[i].rank_key)
    end
    assert.are.equal(0, #payload.boards.respawn.global)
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

    local failedHost = FakeHost.new({
      embed_rank_handler = function()
        error("fake rank failure")
      end,
    })
    assert.are.same({}, failedHost.ports.storage.fetch_embed_rank(8801))

    local downHost = FakeHost.new({ rank_service_available = false })
    assert.are.same({}, downHost.ports.storage.fetch_embed_rank(8801))
  end)

  it("真实宿主优先复用在线玩家显示名，离线查询缓存且失败返回 nil 不冒充已解析名", function()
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

    local offline = storage.resolve_display_name("u_offline")
    assert.are.equal("离线蛋仔", offline)
    assert.are.equal(1, #driver.displayNameCalls)
    assert.are.equal("u_offline", driver.displayNameCalls[1].userId)
    assert.is_true(driver.displayNameCalls[1].yieldable)
    assert.are.equal("离线蛋仔", storage.resolve_display_name("u_offline"))
    assert.are.equal(1, #driver.displayNameCalls)

    local missing = storage.resolve_display_name("u_missing")
    assert.is_nil(missing)
    assert.are.equal(2, #driver.displayNameCalls)
    assert.is_nil(storage.resolve_display_name("u_missing"))
    assert.are.equal(2, #driver.displayNameCalls)

    local _, lateDriver = HostTestEnv.create({
      playerNames = {
        u_late = "离线旧名",
      },
    })
    local lateStorage = lateDriver.start_host().host.storage
    assert.are.equal("离线旧名", lateStorage.resolve_display_name("u_late"))
    assert.are.equal(1, #lateDriver.displayNameCalls)
    lateDriver.add_player("u_late", "在线新名")
    assert.are.equal("在线新名", lateStorage.resolve_display_name("u_late"))
    assert.are.equal(1, #lateDriver.displayNameCalls, "在线当前名应优先于已缓存的离线旧名")
  end)

  it("仿真宿主支持注入在线显示名、离线显示名查询与查询失败缓存，失败返回 nil", function()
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

    assert.are.equal("离线蛋仔", storage.resolve_display_name("u_offline"))
    assert.are.equal("离线蛋仔", storage.resolve_display_name("u_offline"))
    assert.are.equal(1, #host:get_display_name_queries())
    assert.are.equal("u_offline", host:get_display_name_queries()[1])

    local failedHost = FakeHost.new({
      display_name_handler = function()
        error("offline lookup down")
      end,
    })
    assert.is_nil(failedHost.ports.storage.resolve_display_name("u_any"))
    assert.is_nil(failedHost.ports.storage.resolve_display_name("u_any"))
    assert.are.equal(1, #failedHost:get_display_name_queries())
  end)

  it("真实宿主完整离房重进后旧运行时描述符的排队写回任务不得覆盖新会话自定义数据", function()
    local _, driver = HostTestEnv.create({
      archiveIds = {
        [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 7701,
        [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 7702,
      },
      archiveTable = {
        hero = { kill = 100, respawn = 5 },
      },
      deferTaskSpawn = true,
    })
    local started = driver.start_host()
    local runtime = started.runtime
    local storage = started.host.storage
    local oldHostPlayer = driver.add_player("hero", "旧会话")
    driver.flush_tasks()

    local oldRuntimePlayer = runtime.players.hero
    assert.is_not_nil(oldRuntimePlayer)
    assert.is_table(oldRuntimePlayer._hostSession, "运行时玩家描述符须绑定宿主会话 token")
    local loadedOk, oldEntries = storage.load_player_archives(oldRuntimePlayer)
    assert.is_true(loadedOk)
    assert.are.equal(100, oldEntries.kill.value)

    local oldCallback = nil
    assert.is_true(storage.save_player_archives_async(oldRuntimePlayer, 7, 5, function(_, _, _, ok)
      oldCallback = { ok = ok }
    end))
    assert.are.equal(1, driver.get_pending_task_count(), "旧异步写应已排队且尚未执行")

    driver.remove_player(oldHostPlayer)
    local newHostPlayer = driver.add_player("hero", "新会话")
    assert.is_not_nil(newHostPlayer)
    driver.flush_tasks()
    local newRuntimePlayer = runtime.players.hero
    assert.are_not.equal(oldRuntimePlayer, newRuntimePlayer)
    assert.are.equal(100, driver.archiveTable.hero.kill, "旧会话描述符任务不得覆盖新会话自定义数据")
    assert.is_not_nil(oldCallback)
    assert.is_false(oldCallback.ok)
    local newLoadedOk, newEntries = storage.load_player_archives(newRuntimePlayer)
    assert.is_true(newLoadedOk)
    assert.are.equal(100, newEntries.kill.value)

    local newCallback = nil
    assert.is_true(storage.save_player_archives_async(newRuntimePlayer, 101, 5, function(_, _, _, ok)
      newCallback = { ok = ok }
    end))
    driver.flush_tasks()
    assert.are.equal(101, driver.archiveTable.hero.kill)
    assert.is_not_nil(newCallback)
    assert.is_true(newCallback.ok)
  end)

  it("真实宿主无令牌运行时描述符读档写入与异步排队均被拒绝，不覆盖新会话 101", function()
    local _, driver = HostTestEnv.create({
      archiveIds = {
        [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 7701,
        [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 7702,
      },
      archiveTable = {
        hero = { kill = 101, respawn = 5 },
      },
      deferTaskSpawn = true,
    })
    local started = driver.start_host()
    local runtime = started.runtime
    local storage = started.host.storage
    local oldHostPlayer = driver.add_player("hero", "旧会话")
    driver.flush_tasks()
    local oldRuntimePlayer = runtime.players.hero
    assert.is_not_nil(oldRuntimePlayer)

    local noTokenBeforeRejoin = { userId = "hero", name = "无令牌旧描述符" }
    local beforeReadOk, beforeReadEntries, beforeReadErr =
      storage.load_player_archives(noTokenBeforeRejoin)
    assert.is_false(beforeReadOk)
    assert.is_nil(beforeReadEntries)
    assert.are.equal("invalid_player", beforeReadErr)
    local beforeWriteOk, beforeWriteEntries, beforeWriteErr =
      storage.save_player_archives(noTokenBeforeRejoin, { kill = 7, respawn = 5 })
    assert.is_false(beforeWriteOk)
    assert.is_nil(beforeWriteEntries)
    assert.are.equal("invalid_player", beforeWriteErr)
    local beforePending = driver.get_pending_task_count()
    assert.is_false(storage.save_player_archives_async(noTokenBeforeRejoin, 7, 5, function() end))
    assert.are.equal(beforePending, driver.get_pending_task_count())

    driver.remove_player(oldHostPlayer)
    local newHostPlayer = driver.add_player("hero", "新会话")
    assert.is_not_nil(newHostPlayer)
    driver.flush_tasks()
    local newRuntimePlayer = runtime.players.hero
    assert.are_not.equal(oldRuntimePlayer, newRuntimePlayer)
    assert.are.equal(101, driver.archiveTable.hero.kill)

    local noToken = { userId = "hero", name = "无令牌描述符" }
    local readOk, readEntries, readErr = storage.load_player_archives(noToken)
    assert.is_false(readOk)
    assert.is_nil(readEntries)
    assert.are.equal("invalid_player", readErr)
    local writeOk, writeEntries, writeErr =
      storage.save_player_archives(noToken, { kill = 7, respawn = 5 })
    assert.is_false(writeOk)
    assert.is_nil(writeEntries)
    assert.are.equal("invalid_player", writeErr)
    local pendingBefore = driver.get_pending_task_count()
    local queued = storage.save_player_archives_async(noToken, 7, 5, function() end)
    assert.is_false(queued)
    assert.are.equal(pendingBefore, driver.get_pending_task_count())
    driver.flush_tasks()
    assert.are.equal(101, driver.archiveTable.hero.kill)
    assert.are.equal(0, #driver.archiveSetCalls)

    local oldReadOk, oldReadEntries, oldReadErr = storage.load_player_archives(oldRuntimePlayer)
    assert.is_false(oldReadOk)
    assert.is_nil(oldReadEntries)
    assert.are.equal("invalid_player", oldReadErr)

    local newLoadedOk, newEntries = storage.load_player_archives(newRuntimePlayer)
    assert.is_true(newLoadedOk)
    assert.are.equal(101, newEntries.kill.value)
    local newDone = nil
    assert.is_true(storage.save_player_archives_async(newRuntimePlayer, 102, 5, function(_, _, _, ok)
      newDone = { ok = ok }
    end))
    driver.flush_tasks()
    assert.is_not_nil(newDone)
    assert.is_true(newDone.ok)
    assert.are.equal(102, driver.archiveTable.hero.kill)
  end)

  it("仿真宿主完整离房重进后旧描述符被拒绝写入，新会话描述符正常写入", function()
    local host = FakeHost.new({
      archive_ids = {
        [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 8801,
        [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 8802,
      },
      archive_values = {
        hero = { kill = 100, respawn = 5 },
      },
      defer_archive_save_async = true,
    })
    local storage = host.ports.storage
    local oldHostSession = host:create_archive_session_player("hero", "旧会话")
    local oldToken = oldHostSession._hostSession
    local newHostSession = host:create_archive_session_player("hero", "新会话")
    local newToken = newHostSession._hostSession
    local oldDescriptor = { userId = "hero", name = "旧会话", _hostSession = oldToken }
    local newDescriptor = { userId = "hero", name = "新会话", _hostSession = newToken }
    local oldLoadOk, oldLoadEntries, oldLoadErr = storage.load_player_archives(oldDescriptor)
    assert.is_false(oldLoadOk)
    assert.is_nil(oldLoadEntries)
    assert.are.equal("invalid_player", oldLoadErr)
    assert.is_true(storage.load_player_archives(newDescriptor))
    local writesBefore = #host:get_archive_writes()

    local oldHostSession2 = host:create_archive_session_player("hero", "旧会话2")
    local oldToken2 = oldHostSession2._hostSession
    local oldDescriptor2 = { userId = "hero", name = "旧会话2", _hostSession = oldToken2 }
    assert.is_true(storage.load_player_archives(oldDescriptor2))
    local oldDone = nil
    assert.is_true(storage.save_player_archives_async(oldDescriptor2, 7, 5, function(_, _, _, ok)
      oldDone = { ok = ok }
    end))
    assert.are.equal(1, #host:get_pending_archive_save_requests())

    local newHostSession2 = host:create_archive_session_player("hero", "新会话2")
    local newToken2 = newHostSession2._hostSession
    host:flush_pending_archive_saves()
    assert.are.equal(writesBefore, #host:get_archive_writes(), "旧会话异步写不得产生宿主写入")
    assert.is_not_nil(oldDone)
    assert.is_false(oldDone.ok)

    local newDescriptor2 = { userId = "hero", name = "新会话2", _hostSession = newToken2 }
    assert.is_true(storage.load_player_archives(newDescriptor2))
    local newDone = nil
    assert.is_true(storage.save_player_archives_async(newDescriptor2, 101, 5, function(_, _, _, ok)
      newDone = { ok = ok }
    end))
    host:flush_pending_archive_saves()
    local writes = host:get_archive_writes()
    assert.are.equal(writesBefore + 1, #writes)
    assert.are.equal(101, writes[#writes].kill)
    assert.is_not_nil(newDone)
    assert.is_true(newDone.ok)
  end)

  it("仿真宿主运行时完整离房重进后旧会话描述符失效，新会话写入正常", function()
    local Runtime = require("server.app.api").Runtime
    local host = FakeHost.new({
      archive_ids = {
        [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 8801,
        [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 8802,
      },
      archive_values = {
        hero = { kill = 100, respawn = 5 },
      },
      defer_archive_save_async = true,
    })
    local storage = host.ports.storage
    local runtime = Runtime.new(host.ports)
    runtime:on_player_join("hero", "旧会话")
    local oldPlayer = runtime.players.hero
    assert.is_table(oldPlayer._hostSession)
    assert.is_true(storage.load_player_archives(oldPlayer))

    local oldDone = nil
    assert.is_true(storage.save_player_archives_async(oldPlayer, 7, 5, function(_, _, _, ok)
      oldDone = { ok = ok }
    end))
    runtime:on_player_leave("hero")
    runtime:on_player_join("hero", "新会话")
    local newPlayer = runtime.players.hero
    assert.are_not.equal(oldPlayer, newPlayer)
    assert.is_true(storage.load_player_archives(newPlayer))

    host:flush_pending_archive_saves()
    assert.are.equal(0, #host:get_archive_writes(), "旧会话描述符任务不得写入新会话")
    assert.is_not_nil(oldDone)
    assert.is_false(oldDone.ok)

    local newDone = nil
    assert.is_true(storage.save_player_archives_async(newPlayer, 101, 5, function(_, _, _, ok)
      newDone = { ok = ok }
    end))
    host:flush_pending_archive_saves()
    local writes = host:get_archive_writes()
    assert.are.equal(1, #writes)
    assert.are.equal(101, writes[1].kill)
    assert.is_not_nil(newDone)
    assert.is_true(newDone.ok)
  end)

  it("仿真宿主无令牌运行时描述符读写与异步排队均被拒绝，合法运行时玩家正常写入", function()
    local Runtime = require("server.app.api").Runtime
    local host = FakeHost.new({
      archive_ids = {
        [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 8801,
        [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 8802,
      },
      archive_values = {
        hero = { kill = 101, respawn = 5 },
      },
      defer_archive_save_async = true,
    })
    local storage = host.ports.storage
    local noToken = { userId = "hero", name = "无令牌描述符" }
    local readOk, readEntries, readErr = storage.load_player_archives(noToken)
    assert.is_false(readOk)
    assert.is_nil(readEntries)
    assert.are.equal("invalid_player", readErr)
    local writeOk, writeEntries, writeErr =
      storage.save_player_archives(noToken, { kill = 7, respawn = 5 })
    assert.is_false(writeOk)
    assert.is_nil(writeEntries)
    assert.are.equal("invalid_player", writeErr)
    local queued = storage.save_player_archives_async(noToken, 7, 5, function() end)
    assert.is_false(queued)
    assert.are.equal(0, #host:get_pending_archive_save_requests())
    host:flush_pending_archive_saves()
    assert.are.equal(0, #host:get_archive_writes())

    local runtime = Runtime.new(host.ports)
    runtime:on_player_join("hero", "合法运行时玩家")
    local legalPlayer = runtime.players.hero
    assert.is_table(legalPlayer._hostSession)
    local loadedOk, entries = storage.load_player_archives(legalPlayer)
    assert.is_true(loadedOk)
    assert.are.equal(101, entries.kill.value)
    local done = nil
    assert.is_true(storage.save_player_archives_async(legalPlayer, 102, 5, function(_, _, _, ok)
      done = { ok = ok }
    end))
    host:flush_pending_archive_saves()
    local writes = host:get_archive_writes()
    assert.are.equal(1, #writes)
    assert.are.equal(102, writes[1].kill)
    assert.is_not_nil(done)
    assert.is_true(done.ok)

    local oldPlayer = runtime.players.hero
    runtime:on_player_leave("hero")
    runtime:on_player_join("hero", "新会话")
    local newPlayer = runtime.players.hero
    assert.are_not.equal(oldPlayer, newPlayer)

    local noTokenAfterRejoin = { userId = "hero", name = "无令牌旧描述符" }
    local afterReadOk, afterReadEntries, afterReadErr = storage.load_player_archives(noTokenAfterRejoin)
    assert.is_false(afterReadOk)
    assert.is_nil(afterReadEntries)
    assert.are.equal("invalid_player", afterReadErr)
    local afterWriteOk, afterWriteEntries, afterWriteErr =
      storage.save_player_archives(noTokenAfterRejoin, { kill = 7, respawn = 5 })
    assert.is_false(afterWriteOk)
    assert.is_nil(afterWriteEntries)
    assert.are.equal("invalid_player", afterWriteErr)
    assert.is_false(storage.save_player_archives_async(noTokenAfterRejoin, 7, 5, function() end))
    assert.are.equal(0, #host:get_pending_archive_save_requests())
    assert.is_false(storage.load_player_archives(oldPlayer))

    local newLoadedOk, newEntries = storage.load_player_archives(newPlayer)
    assert.is_true(newLoadedOk)
    assert.are.equal(102, newEntries.kill.value)
    local newDone = nil
    assert.is_true(storage.save_player_archives_async(newPlayer, 103, 5, function(_, _, _, ok)
      newDone = { ok = ok }
    end))
    host:flush_pending_archive_saves()
    local finalWrites = host:get_archive_writes()
    assert.are.equal(2, #finalWrites)
    assert.are.equal(103, finalWrites[2].kill)
    assert.is_not_nil(newDone)
    assert.is_true(newDone.ok)
  end)

  it("仿真宿主未登记手造 active 令牌描述符被拒，正式会话登记后可正常读写与排队", function()
    local host = FakeHost.new({
      archive_ids = {
        [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 8801,
        [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 8802,
      },
      archive_values = {
        hero = { kill = 101, respawn = 5 },
      },
      defer_archive_save_async = true,
    })
    local storage = host.ports.storage
    local forged = {
      userId = "hero",
      name = "手造令牌",
      _hostSession = {
        userId = "hero",
        active = true,
        storage = storage,
      },
    }
    local readOk, readEntries, readErr = storage.load_player_archives(forged)
    assert.is_false(readOk)
    assert.is_nil(readEntries)
    assert.are.equal("invalid_player", readErr)
    local writeOk, writeEntries, writeErr =
      storage.save_player_archives(forged, { kill = 7, respawn = 5 })
    assert.is_false(writeOk)
    assert.is_nil(writeEntries)
    assert.are.equal("invalid_player", writeErr)
    assert.is_false(storage.save_player_archives_async(forged, 7, 5, function() end))
    assert.are.equal(0, #host:get_pending_archive_save_requests())
    assert.are.equal(0, #host:get_archive_writes())

    local formal = host:create_archive_session_player("hero", "正式玩家")
    assert.are.equal(101, entry_value(select(2, storage.load_player_archives(formal)), "kill"))
    assert.is_true(storage.save_player_archives_async(formal, 102, 5, function() end))
    assert.are.equal(1, #host:get_pending_archive_save_requests())
    host:flush_pending_archive_saves()
    local writes = host:get_archive_writes()
    assert.are.equal(1, #writes)
    assert.are.equal(102, writes[1].kill)

    local forgedAfter = {
      userId = "hero",
      name = "手造令牌新",
      _hostSession = {
        userId = "hero",
        active = true,
        storage = storage,
      },
    }
    assert.is_false(storage.load_player_archives(forgedAfter))
    assert.is_false(storage.save_player_archives(forgedAfter, { kill = 7, respawn = 5 }))
    assert.is_false(storage.save_player_archives_async(forgedAfter, 7, 5, function() end))
  end)

  it("仿真宿主旧会话永久档读取挂起恢复后放弃进房，不污染新会话且永久档保持最新值", function()
    local Runtime = require("server.app.api").Runtime
    local host = FakeHost.new({
      archive_ids = {
        [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 8801,
        [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 8802,
      },
      archive_values = {
        hero = { kill = 100, respawn = 5 },
      },
    })
    local storage = host.ports.storage
    local runtime = Runtime.new(host.ports)
    local oldToken = host.ports.platform.create_session_token("hero")
    local oldLoadStarted = false
    host:set_load_perm_handler(function()
      if not oldLoadStarted then
        oldLoadStarted = true
        coroutine.yield()
      end
      return nil, true
    end)
    local oldCo = coroutine.create(function()
      runtime:on_player_join("hero", "旧会话", oldToken)
    end)
    assert.is_true(coroutine.resume(oldCo))
    assert.are.equal("suspended", coroutine.status(oldCo))
    assert.is_nil(runtime.players.hero)
    assert.are.equal(0, runtime.playerCount)

    runtime:on_player_leave("hero")
    runtime:on_player_join("hero", "新会话")
    local newPlayer = runtime.players.hero
    assert.is_not_nil(newPlayer)
    assert.are.equal(1, runtime.playerCount)
    assert.is_true(storage.save_player_archives(newPlayer, { kill = 101, respawn = 5 }))

    assert.is_true(coroutine.resume(oldCo))
    assert.are.equal(1, runtime.playerCount, "旧会话恢复后不得增加 playerCount")
    assert.are.equal(newPlayer, runtime.players.hero, "旧会话不得覆盖新会话玩家")
    local loadedOk, entries = storage.load_player_archives(newPlayer)
    assert.is_true(loadedOk)
    assert.are.equal(101, entry_value(entries, "kill"))

    local oldDescriptor = { userId = "hero", name = "旧会话", _hostSession = oldToken }
    local oldReadOk, oldReadEntries, oldReadErr = storage.load_player_archives(oldDescriptor)
    assert.is_false(oldReadOk)
    assert.is_nil(oldReadEntries)
    assert.are.equal("invalid_player", oldReadErr)
    local oldWriteOk, oldWriteEntries, oldWriteErr =
      storage.save_player_archives(oldDescriptor, { kill = 7, respawn = 5 })
    assert.is_false(oldWriteOk)
    assert.is_nil(oldWriteEntries)
    assert.are.equal("invalid_player", oldWriteErr)
    assert.is_false(storage.save_player_archives_async(oldDescriptor, 7, 5, function() end))
    assert.are.equal(101, entry_value(select(2, storage.load_player_archives(newPlayer)), "kill"))
    local newDone = nil
    assert.is_true(storage.save_player_archives_async(newPlayer, 102, 5, function(_, _, _, ok)
      newDone = { ok = ok }
    end))
    assert.is_not_nil(newDone)
    assert.is_true(newDone.ok)
    assert.are.equal(102, entry_value(select(2, storage.load_player_archives(newPlayer)), "kill"))
  end)

  it("真实宿主旧会话永久档读取挂起恢复后不得污染新会话，新会话读写正常", function()
    local _, driver = HostTestEnv.create({
      deferTaskSpawn = true,
      permTable = {},
      archiveIds = {
        [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 7701,
        [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 7702,
      },
      archiveTable = {
        hero = { kill = 100, respawn = 5 },
      },
    })
    local oldGetStarted = false
    local rawGet = driver.permDataStore.GetAsync
    driver.permDataStore.GetAsync = function(dataStore, key)
      if not oldGetStarted then
        oldGetStarted = true
        coroutine.yield()
      end
      return rawGet(dataStore, key)
    end
    local started = driver.start_host()
    local runtime = started.runtime
    local storage = started.host.storage
    local oldSessionToken = nil
    local originalJoin = runtime.on_player_join
    runtime.on_player_join = function(self, userId, name, sessionToken)
      if oldSessionToken == nil then
        oldSessionToken = sessionToken
      end
      return originalJoin(self, userId, name, sessionToken)
    end
    local oldHostPlayer = driver.add_player("hero", "旧会话")
    driver.flush_tasks()
    assert.is_true(oldGetStarted)
    assert.is_table(oldSessionToken, "旧会话应携带宿主会话令牌")
    assert.is_nil(runtime.players.hero)
    assert.are.equal(0, runtime.playerCount)

    driver.remove_player(oldHostPlayer)
    local newHostPlayer = driver.add_player("hero", "新会话")
    driver.flush_tasks()
    local newRuntimePlayer = runtime.players.hero
    assert.is_not_nil(newRuntimePlayer)
    assert.are.equal(1, runtime.playerCount)
    assert.are.equal(newHostPlayer, driver.current_player("hero"))
    assert.is_true(storage.save_player_archives(newRuntimePlayer, { kill = 101, respawn = 5 }))
    assert.are.equal(101, driver.archiveTable.hero.kill)

    driver.resume_yielded_tasks()
    driver.flush_tasks()
    assert.are.equal(1, runtime.playerCount, "旧会话恢复后不得增加 playerCount")
    assert.are.equal(newRuntimePlayer, runtime.players.hero, "旧会话不得覆盖新会话玩家")
    assert.are.equal(newHostPlayer, driver.current_player("hero"))
    assert.are.equal(101, driver.archiveTable.hero.kill)
    local newLoadedOk, newEntries = storage.load_player_archives(newRuntimePlayer)
    assert.is_true(newLoadedOk)
    assert.are.equal(101, newEntries.kill.value)

    local oldDescriptor = {
      userId = "hero",
      name = "旧会话",
      _hostSession = oldSessionToken,
    }
    local oldReadOk, oldReadEntries, oldReadErr = storage.load_player_archives(oldDescriptor)
    assert.is_false(oldReadOk)
    assert.is_nil(oldReadEntries)
    assert.are.equal("invalid_player", oldReadErr)
    local oldWriteOk, oldWriteEntries, oldWriteErr =
      storage.save_player_archives(oldDescriptor, { kill = 7, respawn = 5 })
    assert.is_false(oldWriteOk)
    assert.is_nil(oldWriteEntries)
    assert.are.equal("invalid_player", oldWriteErr)
    local oldPendingBefore = driver.get_pending_task_count()
    assert.is_false(storage.save_player_archives_async(oldDescriptor, 7, 5, function() end))
    assert.are.equal(oldPendingBefore, driver.get_pending_task_count())
    local oldHostWriteOk, _, oldHostWriteErr =
      storage.save_player_archives(oldHostPlayer, { kill = 7, respawn = 5 })
    assert.is_false(oldHostWriteOk)
    assert.are.equal("invalid_player", oldHostWriteErr)
    assert.are.equal(101, driver.archiveTable.hero.kill)
    local newDone = nil
    assert.is_true(storage.save_player_archives_async(newRuntimePlayer, 102, 5, function(_, _, _, ok)
      newDone = { ok = ok }
    end))
    driver.flush_tasks()
    assert.is_not_nil(newDone)
    assert.is_true(newDone.ok)
    assert.are.equal(102, driver.archiveTable.hero.kill)
  end)

  it("离房回调前宿主在线表已移除玩家时仍能凭活跃会话令牌完成离房补写，离房结束后旧引用立即失效", function()
    local _, driver = HostTestEnv.create({
      archiveIds = {
        [KILL_ARCHIVE_NAME] = 7701,
        [RESPAWN_ARCHIVE_NAME] = 7702,
      },
      archiveTable = {
        hero = { kill = 3, respawn = 1 },
      },
      permTable = {},
    })
    local started = driver.start_host({ aiEnabled = false })
    local runtime = started.runtime
    local storage = started.host.storage
    local heroPlayer = driver.add_player("hero", "一只小飘飘")
    local bot = runtime:spawn_bot({ tier = "novice", archetype = "farmer" })
    assert.is_not_nil(bot)

    runtime.leaderboardStore:on_kill(runtime.players.hero, runtime.players[bot.userId], driver.now())
    assert.are.equal(1, runtime:get_player_snapshot("hero").dirtyKillDelta)

    driver.set_offline("hero")
    assert.is_nil(driver.current_player("hero"))
    driver.playerRemoving:Fire(heroPlayer)

    assert.are.equal(4, driver.archiveTable.hero.kill)
    assert.are.equal(1, driver.archiveTable.hero.respawn)
    assert.is_table(driver.permTable.hero)
    assert.is_table(driver.permTable.hero.archiveFloor)
    assert.are.equal(4, driver.permTable.hero.archiveFloor.kill)

    local staleOk, staleEntries, staleErr = storage.save_player_archives(heroPlayer, { kill = 99, respawn = 99 })
    assert.is_false(staleOk)
    assert.is_nil(staleEntries)
    assert.are.equal("invalid_player", staleErr)
    assert.are.equal(4, driver.archiveTable.hero.kill)
    started.stop()
  end)

  it("宿主玩家编号字符串与数字混用可正常解析，且非可挂起线程写永久强化经协程兜底落盘", function()
    local yieldChecked = false
    local _, driver = HostTestEnv.create({
      archiveIds = {
        [KILL_ARCHIVE_NAME] = 7701,
        [RESPAWN_ARCHIVE_NAME] = 7702,
      },
      archiveTable = {
        [10086] = { kill = 6, respawn = 2 },
      },
      permTable = {},
    })
    local rawSetAsync = driver.permDataStore.SetAsync
    driver.permDataStore.SetAsync = function(ds, key, val)
      assert.is_true(coroutine.isyieldable(), "DataStore SetAsync 应在可挂起协程内调用")
      yieldChecked = true
      return rawSetAsync(ds, key, val)
    end
    local rawUpdateAsync = driver.permDataStore.UpdateAsync
    driver.permDataStore.UpdateAsync = function(ds, key, transform)
      assert.is_true(coroutine.isyieldable(), "DataStore UpdateAsync 应在可挂起协程内调用")
      yieldChecked = true
      return rawUpdateAsync(ds, key, transform)
    end
    local rawGetByUid = driver.add_player
    assert.is_function(rawGetByUid)

    local started = driver.start_host({ aiEnabled = false })
    local hostPlayer = driver.make_player(10086, "数字编号玩家")
    driver.set_online(hostPlayer)
    driver.set_offline(10086)
    driver.register_external_player("10086", hostPlayer, hostPlayer.Character)

    local runtimePlayer = started.runtime.players[10086]
    assert.is_not_nil(runtimePlayer)
    local loadOk, loadEntries = started.host.storage.load_player_archives(runtimePlayer)
    assert.is_true(loadOk)
    assert.are.equal(6, entry_value(loadEntries, "kill"))

    driver.fire_goods_purchase(Config.GOODS_ID.PERM_LV, 1, hostPlayer)
    hostPlayer.LoseClient:Fire()
    assert.is_true(yieldChecked)
    assert.is_table(driver.permTable["10086"])
    assert.are.equal(1, driver.permTable["10086"].permStats.lv)
    started.stop()
  end)

  it("宿主按编号读写自定义数据异常时自动回退按名称读写，未配置项仍跳过且上报服务端埋点", function()
    local _, driver = HostTestEnv.create({
      archiveIds = {
        [KILL_ARCHIVE_NAME] = 7701,
      },
      archiveTable = {
        hero = { kill = 8 },
      },
      archiveReadHandler = function()
        error("GetCustomArchive by id failed")
      end,
      archiveWriteHandler = function()
        error("SetCustomArchive by id failed")
      end,
      archiveByNameReadHandler = function(_, name)
        if name == KILL_ARCHIVE_NAME then
          return 8
        end
        return nil
      end,
      archiveByNameWriteHandler = function() end,
    })
    local started = driver.start_host({ aiEnabled = false })
    driver.add_player("hero", "一只小飘飘")
    local runtime = started.runtime
    local runtimePlayer = runtime.players.hero
    assert.is_not_nil(runtimePlayer)
    assert.are.equal(1, #driver.archiveByNameReadCalls)
    assert.are.equal(KILL_ARCHIVE_NAME, driver.archiveByNameReadCalls[1].name)

    local bot = runtime:spawn_bot({ tier = "novice", archetype = "farmer" })
    runtime.leaderboardStore:on_kill(runtimePlayer, runtime.players[bot.userId], driver.now())
    local flushRes = runtime.leaderboardStore:flush_player(runtimePlayer, "close", driver.now())
    assert.are.equal(1, flushRes.flushed)
    assert.are.equal(1, #driver.archiveByNameSetCalls)
    assert.are.equal(KILL_ARCHIVE_NAME, driver.archiveByNameSetCalls[1].name)
    assert.are.equal(9, driver.archiveByNameSetCalls[1].value)
    assert.are.equal(9, driver.archiveTable.hero.kill)
    assert.is_true(#driver.analyticsEvents >= 2)
    for _, ev in ipairs(driver.analyticsEvents) do
      assert.are.equal("hero", ev.userId)
      for k in pairs(ev.customData) do
        assert.is_true(k == "CustomField01" or k == "CustomField02" or k == "CustomField03")
      end
    end
    started.stop()
  end)
end)
