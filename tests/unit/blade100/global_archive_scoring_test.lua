local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime

local txSeq = 0
local function next_tx(prefix)
  txSeq = txSeq + 1
  return prefix .. "_" .. tostring(txSeq)
end

local function park_others(host, rt, exclude)
  local snap = rt:get_room_snapshot()
  local ids = {}
  for uid, p in pairs(snap.players) do
    if p.state == Config.PLAYER_STATE.ALIVE and (not exclude or not exclude[uid]) then
      ids[#ids + 1] = uid
    end
  end
  table.sort(ids)
  CombatTestHelpers.park_players_grid(host, ids)
end

local function force_real_kill(host, rt, killerId, victimId)
  local initialVictim = rt:get_player_snapshot(victimId)
  assert.is_not_nil(initialVictim, "victim should exist before kill")
  CombatTestHelpers.skip_tutorial(rt, killerId)
  CombatTestHelpers.skip_tutorial(rt, victimId)
  local killsBefore = CombatTestHelpers.count_player_kill_events(host, victimId, killerId)
  assert(rt:on_gm_command(killerId, { action = "max_all_stats" }, true).ok)
  assert(rt:on_gm_command(killerId, { action = "apply_shield" }, true).ok)
  local exclude = { [killerId] = true, [victimId] = true }
  local guard = 0
  while guard < 400 do
    local victimSnap = rt:get_player_snapshot(victimId)
    if not victimSnap or victimSnap.state ~= Config.PLAYER_STATE.ALIVE then
      break
    end
    guard = guard + 1
    park_others(host, rt, exclude)
    host:set_player_position(killerId, 0.0, Config.SPAWN_DEFAULT_Y, 45.0)
    host:set_player_position(victimId, 2.0, Config.SPAWN_DEFAULT_Y, 45.0)
    host:tick_frames(rt, 1, Config.FIXED_DT)
  end
  local finalVictim = rt:get_player_snapshot(victimId)
  local killsAfter = CombatTestHelpers.count_player_kill_events(host, victimId, killerId)
  assert.is_true(killsAfter > killsBefore, "victim should be killed")
  if initialVictim.isBot or initialVictim.isDummy then
    assert.is_true(
      finalVictim == nil or finalVictim.state == Config.PLAYER_STATE.DEAD,
      "bot/dummy victim should be dead or removed after kill"
    )
  else
    assert.is_not_nil(finalVictim, "victim snapshot should exist after kill")
    assert.are.equal(Config.PLAYER_STATE.DEAD, finalVictim.state, "victim should be dead")
  end
  return host.ports.clock.now()
end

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

local function read_archive(host, userId)
  local ok, entries, err = host.ports.storage.load_player_archives(
    fake_archive_player(host, userId)
  )
  assert.is_true(ok, tostring(err))
  local values = {}
  for _, kind in ipairs({ "kill", "respawn" }) do
    local entry = type(entries) == "table" and entries[kind] or nil
    if type(entry) == "table" and entry.ok == true and entry.configured ~= false then
      values[kind] = entry.value
    end
  end
  return values
end

local function archive_writes_for(host, userId)
  local out = {}
  for _, rec in ipairs(host:get_archive_writes()) do
    if rec.userId == userId then
      out[#out + 1] = rec
    end
  end
  return out
end

local function archive_reads_for(host, userId)
  local count = 0
  for _, rec in ipairs(host:get_archive_reads()) do
    if rec.userId == userId then
      count = count + 1
    end
  end
  return count
end

local function force_bot_kill_real(host, rt, botUid, victimUid)
  assert.is_not_nil(rt:get_player_snapshot(victimUid), "victim should exist before bot kill")
  CombatTestHelpers.skip_tutorial(rt, victimUid)
  local killsBefore = CombatTestHelpers.count_player_kill_events(host, victimUid, botUid)
  CombatTestHelpers.gm_break_all_blades(rt, victimUid)
  CombatTestHelpers.damage_player_to(host, rt, victimUid, 10, {
    x = 150.0,
    y = Config.SPAWN_DEFAULT_Y,
    z = 150.0,
    allowClash = true,
  })
  local exclude = { [botUid] = true, [victimUid] = true }
  local guard = 0
  while guard < 500 do
    local victimSnap = rt:get_player_snapshot(victimUid)
    if not victimSnap or victimSnap.state ~= Config.PLAYER_STATE.ALIVE then
      break
    end
    guard = guard + 1
    park_others(host, rt, exclude)
    CombatTestHelpers.gm_break_all_blades(rt, victimUid)
    host:set_player_position(botUid, 0.0, Config.SPAWN_DEFAULT_Y, 45.0)
    host:set_player_position(victimUid, 2.0, Config.SPAWN_DEFAULT_Y, 45.0)
    host:tick_frames(rt, 1, Config.FIXED_DT)
  end
  local finalVictim = rt:get_player_snapshot(victimUid)
  local killsAfter = CombatTestHelpers.count_player_kill_events(host, victimUid, botUid)
  assert.is_true(killsAfter > killsBefore, "bot should kill real victim")
  assert.is_not_nil(finalVictim, "victim snapshot should exist after bot kill")
  assert.are.equal(Config.PLAYER_STATE.DEAD, finalVictim.state, "bot should kill real victim")
end

local function kill_pairs_same_tick(host, rt, pairs)
  local allIds = {}
  for _, pair in ipairs(pairs) do
    allIds[#allIds + 1] = pair.killer
    allIds[#allIds + 1] = pair.victim
  end
  for _, pair in ipairs(pairs) do
    CombatTestHelpers.gm_reset_stats(rt, pair.killer)
    CombatTestHelpers.gm_upgrade(rt, pair.killer, "lv", 19)
    CombatTestHelpers.gm_reset_stats(rt, pair.victim)
  end
  for _, pair in ipairs(pairs) do
    CombatTestHelpers.damage_player_to(host, rt, pair.victim, 10, {
      x = 150.0,
      y = Config.SPAWN_DEFAULT_Y,
      z = 150.0,
      allowClash = true,
    })
  end
  local exclude = {}
  for _, uid in ipairs(allIds) do
    exclude[uid] = true
  end
  CombatTestHelpers.wait_immunity_end(host, rt, allIds)
  for _, pair in ipairs(pairs) do
    CombatTestHelpers.gm_break_all_blades(rt, pair.victim)
  end
  local tMid = host.ports.clock.now() + Config.FIXED_DT * 0.5
  for idx, pair in ipairs(pairs) do
    local col = (idx - 1) % 5
    local row = math.floor((idx - 1) / 5)
    local fx = 100.0 + col * 24.0
    local fz = 100.0 + row * 24.0
    local killerSnap = rt:get_player_snapshot(pair.killer)
    local slot = CombatTestHelpers.find_alive_blade_slot(killerSnap)
    assert.is_not_nil(slot)
    local anchor = CombatTestHelpers.get_anchor(host, pair.killer)
    local ang = Geometry.slot_angle(Geometry.base_angle(anchor, tMid), slot, killerSnap.bladeCount)
    host:set_player_position(pair.killer, fx, 2.0, fz)
    host:set_player_position(pair.victim, fx + 2.0 * math.cos(ang), 2.0, fz + 2.0 * math.sin(ang))
  end
  park_others(host, rt, exclude)
  host:tick_frames(rt, 1, Config.FIXED_DT)
  for _, pair in ipairs(pairs) do
    local victimSnap = rt:get_player_snapshot(pair.victim)
    assert.are.equal(Config.PLAYER_STATE.DEAD, victimSnap.state)
  end
end

describe("blade100 全服历史排行计分口径 (#227)", function()
  it("仅真人击杀真人累计全服人屠榜；热路径当帧不写自定义数据，脱离热路径后写回最新绝对值", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9001,
      archive_values = {
        killer = { kill = 10, respawn = 4 },
      },
    })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "Killer")
    rt:on_player_join("victim", "Victim")
    local baseValues = read_archive(host, "killer")
    assert.are.same({ kill = 10, respawn = 4 }, baseValues)

    local deathNow = force_real_kill(host, rt, "killer", "victim")
    assert.are.equal(1, rt:get_player_snapshot("killer").killCount)
    assert.are.equal(1, rt:get_player_snapshot("killer").dirtyKillDelta)
    assert.are.equal(0, #archive_writes_for(host, "killer"), "击杀结算当帧不得同步写自定义数据")
    assert.are.equal("killer", rt:get_room_snapshot().leaderUserId)

    host:tick_frames(rt, 1, Config.FIXED_DT)
    local writes = archive_writes_for(host, "killer")
    assert.are.equal(1, #writes)
    assert.are.equal(11, writes[1].kill)
    assert.are.equal(4, writes[1].respawn)
    assert.is_true(writes[1].time > deathNow)
    assert.are.same({ kill = 11, respawn = 4 }, read_archive(host, "killer"))
    assert.are.equal(0, rt:get_player_snapshot("killer").dirtyKillDelta)

    local victimWrites = archive_writes_for(host, "victim")
    assert.are.equal(0, #victimWrites)
  end)

  it("真人击杀 AI 蛋仔累计全服人屠榜并异步写回，击杀假人及 AI 蛋仔或假人作为击杀者不写自定义数据", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 9002 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 6, maxBots = 4 })

    rt:on_player_join("p1", "P1")
    rt:on_player_join("p2", "P2")
    for _ = 1, 120 do
      host:tick_frames(rt, 1, Config.FIXED_DT)
      if #rt:get_room_snapshot().ai.botIds >= 1 then
        break
      end
    end
    local botUid = rt:get_room_snapshot().ai.botIds[1]
    assert.is_not_nil(botUid)

    force_real_kill(host, rt, "p1", botUid)
    assert.are.equal(1, rt:get_player_snapshot("p1").dirtyKillDelta)
    assert.are.equal(0, #archive_writes_for(host, "p1"))
    host:tick_frames(rt, 3, Config.FIXED_DT)
    assert.are.equal(0, rt:get_player_snapshot("p1").dirtyKillDelta)
    local p1Writes = archive_writes_for(host, "p1")
    assert.are.equal(1, #p1Writes)
    assert.are.equal(1, p1Writes[1].kill)
    assert.are.equal(0, p1Writes[1].respawn)
    assert.are.equal(0, #archive_writes_for(host, botUid))

    local dummyRes = rt:on_gm_command("p1", { action = "spawn_dummy", preset = "zero_blade" }, true)
    assert.is_true(dummyRes.ok)
    local dummyUid = dummyRes.dummyId
    force_real_kill(host, rt, "p1", dummyUid)
    assert.are.equal(0, rt:get_player_snapshot("p1").dirtyKillDelta)
    host:tick_frames(rt, 3, Config.FIXED_DT)
    assert.are.equal(1, #archive_writes_for(host, "p1"))
    assert.are.equal(0, #archive_writes_for(host, dummyUid))

    host:tick_frames(rt, 3, Config.FIXED_DT)
    assert.are.equal(0, #archive_writes_for(host, botUid))
    assert.are.equal(0, #archive_writes_for(host, "p2"))
    assert.are.equal(1, #host:get_archive_writes())
  end)

  it("全服复活榜仅真实玩家有效复活提交累计，免费/立即/保级每次阵亡计 1 次，首次出生与宽限期补购保级复活不重复计数", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9003,
      archive_values = {
        victim = { kill = 2, respawn = 5 },
      },
    })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("killer", "Killer")
    rt:on_player_join("victim", "Victim")
    assert.are.equal(0, #archive_writes_for(host, "victim"), "首次出生不计入复活榜")
    assert.are.equal(0, rt:get_player_snapshot("victim").dirtyRespawnDelta)
    host:tick_frames(rt, 1, Config.FIXED_DT)
    assert.are.equal(0, #host:get_archive_writes(), "首次出生不得写全服复活存档")

    force_real_kill(host, rt, "killer", "victim")
    local coinRes = CombatTestHelpers.purchase_respawn(rt, "victim", Config.GOODS_ID.COIN_RESPAWN, 1, next_tx("coin"))
    assert.is_true(coinRes.ok)
    host:tick_frames(rt, 2, Config.FIXED_DT)
    local writes = archive_writes_for(host, "victim")
    assert.are.equal(1, #writes)
    assert.are.equal(6, writes[1].respawn)
    assert.are.equal(2, writes[1].kill)

    park_others(host, rt, { killer = true, victim = true })
    force_real_kill(host, rt, "killer", "victim")
    local keepRes = CombatTestHelpers.purchase_respawn(rt, "victim", Config.GOODS_ID.KEEP_RESPAWN, 1, next_tx("keep"))
    assert.is_true(keepRes.ok)
    assert.are.equal(Config.RESPAWN_MODE.KEEP, keepRes.mode)
    host:tick_frames(rt, 2, Config.FIXED_DT)
    writes = archive_writes_for(host, "victim")
    assert.are.equal(2, #writes)
    assert.are.equal(7, writes[2].respawn)
    assert.are.equal(2, writes[2].kill)

    force_real_kill(host, rt, "killer", "victim")
    local autoTicks = math.ceil(Stats.respawn_wait_seconds(2, 0) / Config.FIXED_DT) + 5
    host:tick_frames(rt, autoTicks, Config.FIXED_DT)
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rt:get_player_snapshot("victim").state)
    host:tick_frames(rt, 2, Config.FIXED_DT)
    writes = archive_writes_for(host, "victim")
    local writesAfterAuto = #writes
    assert.are.equal(8, writes[writesAfterAuto].respawn)

    local keepGraceRes = CombatTestHelpers.purchase_respawn(rt, "victim", Config.GOODS_ID.KEEP_RESPAWN, 1, next_tx("keep_grace"))
    assert.is_true(keepGraceRes.ok)
    assert.is_true(keepGraceRes.recovered == true)
    host:tick_frames(rt, 3, Config.FIXED_DT)
    writes = archive_writes_for(host, "victim")
    assert.are.equal(writesAfterAuto, #writes, "宽限期补购保级复活不得新增复活计数")
    assert.are.equal(8, writes[#writes].respawn)
  end)

  it("AI 蛋仔击杀真人时不计入全服人屠榜且不写自定义数据", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 9012 })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 4, maxBots = 3 })

    rt:on_player_join("victim", "Victim")
    rt:on_player_join("observer", "Observer")
    local bot = rt:spawn_bot({ tier = "elite", archetype = "hunter" })
    assert.is_not_nil(bot)

    force_bot_kill_real(host, rt, bot.userId, "victim")
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("victim").state)
    local botSnap = rt:get_player_snapshot(bot.userId)
    assert.is_not_nil(botSnap)
    assert.is_true((botSnap.killCount or 0) >= 1)
    assert.are.equal(0, botSnap.dirtyKillDelta or 0)
    assert.are.equal(0, rt:get_player_snapshot("victim").dirtyRespawnDelta or 0)
    host:tick_frames(rt, 3, Config.FIXED_DT)
    assert.are.equal(0, #host:get_archive_writes())
  end)

  it("真人玩家退出并重新进入新房间后历史累计继续累加不归零", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9004,
      archive_values = {
        hero = { kill = 4, respawn = 1 },
      },
    })
    local rt1 = Runtime.new(host.ports)
    rt1:on_player_join("hero", "Hero")
    rt1:on_player_join("foe", "Foe")
    force_real_kill(host, rt1, "hero", "foe")
    host:tick_frames(rt1, 1, Config.FIXED_DT)
    local firstWrites = archive_writes_for(host, "hero")
    assert.are.equal(1, #firstWrites)
    assert.are.equal(5, firstWrites[1].kill)
    assert.are.equal(1, firstWrites[1].respawn)

    rt1:on_player_leave("hero")
    local rt2 = Runtime.new(host.ports)
    rt2:on_player_join("hero", "Hero")
    rt2:on_player_join("foe2", "Foe2")
    force_real_kill(host, rt2, "hero", "foe2")
    assert.are.equal(1, #archive_writes_for(host, "hero"))
    host:tick_frames(rt2, 1, Config.FIXED_DT)
    local allWrites = archive_writes_for(host, "hero")
    assert.are.equal(2, #allWrites)
    assert.are.equal(6, allWrites[2].kill)
    assert.are.equal(1, allWrites[2].respawn)
    assert.are.same({ kill = 6, respawn = 1 }, read_archive(host, "hero"))
  end)

  it("进房读取历史基数失败时保留局内增量且禁止覆盖旧档，补读成功后合并基数再写", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9005,
      archive_values = {
        hero = { kill = 50, respawn = 20 },
      },
    })
    local loadFails = true
    host:set_load_archive_handler(function()
      if loadFails then
        error("archive read unavailable")
      end
    end)
    local rt = Runtime.new(host.ports)
    rt:on_player_join("hero", "Hero")
    rt:on_player_join("victim", "Victim")

    force_real_kill(host, rt, "hero", "victim")
    assert.are.equal(0, #host:get_archive_writes())
    host:tick_frames(rt, 2, Config.FIXED_DT)
    assert.are.equal(0, #host:get_archive_writes(), "未取得权威基数前严禁覆盖写")
    assert.are.equal(1, rt:get_player_snapshot("hero").dirtyKillDelta)

    loadFails = false
    host:set_load_archive_handler(nil)
    host:tick_frames(rt, 90, Config.FIXED_DT)
    local writes = archive_writes_for(host, "hero")
    assert.are.equal(1, #writes)
    assert.are.equal(51, writes[1].kill)
    assert.are.equal(20, writes[1].respawn)
    assert.are.same({ kill = 51, respawn = 20 }, read_archive(host, "hero"))
    assert.are.equal(0, rt:get_player_snapshot("hero").dirtyKillDelta)
  end)

  it("历史基数持续读取失败时离房也不覆盖旧档且补读次数有上限", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9006,
      archive_values = {
        hero = { kill = 50, respawn = 20 },
      },
    })
    local killId = host.ports.storage.resolve_archive_id(Config.GLOBAL_ARCHIVE_NAMES.KILL)
    local heroKillReads = 0
    local victimKillReads = 0
    host:set_load_archive_handler(function(player, id)
      if id == killId and type(player) == "table" then
        if player.userId == "hero" then
          heroKillReads = heroKillReads + 1
        elseif player.userId == "victim" then
          victimKillReads = victimKillReads + 1
        end
      end
      error("archive read down")
    end)
    local rt = Runtime.new(host.ports)
    rt:on_player_join("hero", "Hero")
    rt:on_player_join("victim", "Victim")
    force_real_kill(host, rt, "hero", "victim")
    rt:on_player_leave("victim")

    host:tick_frames(rt, 360, Config.FIXED_DT)
    local reads = archive_reads_for(host, "hero")
    local expectedAttempts = 1 + Config.GLOBAL_ARCHIVE_LOAD_MAX_RETRIES
    assert.are.equal(expectedAttempts, heroKillReads)
    assert.are.equal(2 * expectedAttempts, reads)
    assert.are.equal(1, victimKillReads)
    assert.are.equal(2, archive_reads_for(host, "victim"))
    assert.are.equal(0, #host:get_archive_writes())

    rt:on_player_leave("hero")
    assert.are.equal(expectedAttempts + 1, heroKillReads)
    assert.are.equal(2 * (expectedAttempts + 1), archive_reads_for(host, "hero"))
    assert.are.equal(0, #host:get_archive_writes())

    host:set_load_archive_handler(nil)
    assert.are.same({ kill = 50, respawn = 20 }, read_archive(host, "hero"))
  end)

  it("写入失败后按退避有限重试，恢复后写回最新累计绝对值", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9007,
      archive_values = {
        hero = { kill = 10, respawn = 5 },
      },
    })
    local killId = host.ports.storage.resolve_archive_id(Config.GLOBAL_ARCHIVE_NAMES.KILL)
    local saveAttempts = 0
    local failRemaining = 2
    host:set_save_archive_handler(function(_, id)
      if id ~= killId then
        return
      end
      saveAttempts = saveAttempts + 1
      if failRemaining > 0 then
        failRemaining = failRemaining - 1
        error("archive write unavailable")
      end
    end)
    local rt = Runtime.new(host.ports)
    rt:on_player_join("hero", "Hero")
    rt:on_player_join("victim", "Victim")
    force_real_kill(host, rt, "hero", "victim")
    rt:on_player_leave("victim")

    host:tick_frames(rt, 150, Config.FIXED_DT)
    assert.are.equal(3, saveAttempts)
    assert.are.equal(0, failRemaining)
    local writes = archive_writes_for(host, "hero")
    assert.are.equal(1, #writes)
    assert.are.equal(11, writes[1].kill)
    assert.are.equal(5, writes[1].respawn)
    assert.are.same({ kill = 11, respawn = 5 }, read_archive(host, "hero"))
    assert.are.equal(0, rt:get_player_snapshot("hero").dirtyKillDelta)
  end)

  it("已有击杀待重试时，同一帧新增的复活成绩也延到下一帧写回", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9014,
      archive_values = { hero = { kill = 10, respawn = 5 } },
    })
    host:set_save_archive_handler(function()
      error("archive write unavailable")
    end)
    local rt = Runtime.new(host.ports)
    rt:on_player_join("hero", "Hero")
    rt:on_player_join("victim", "Victim")
    rt:on_player_join("enemy", "Enemy")
    force_real_kill(host, rt, "hero", "victim")
    rt:on_player_leave("victim")
    kill_pairs_same_tick(host, rt, { { killer = "enemy", victim = "hero" } })

    host:advance(10.0)
    host:set_save_archive_handler(nil)
    local result = CombatTestHelpers.purchase_respawn(rt, "hero", Config.GOODS_ID.COIN_RESPAWN, 1, next_tx("retry_respawn"))
    assert.is_true(result.ok)
    rt:on_step(Config.FIXED_DT)
    assert.are.equal(0, #archive_writes_for(host, "hero"))

    host:tick_frames(rt, 1, Config.FIXED_DT)
    local writes = archive_writes_for(host, "hero")
    assert.are.equal(1, #writes)
    assert.are.equal(11, writes[1].kill)
    assert.are.equal(6, writes[1].respawn)
  end)

  it("写入失败保留待写状态并按上限有限重试，耗尽后离房仍尽力补写最新绝对值且不重复累计", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9008,
      archive_values = {
        hero = { kill = 10, respawn = 5 },
      },
    })
    local killId = host.ports.storage.resolve_archive_id(Config.GLOBAL_ARCHIVE_NAMES.KILL)
    local saveAttempts = 0
    local failAll = true
    host:set_save_archive_handler(function(_, id)
      if id ~= killId then
        return
      end
      saveAttempts = saveAttempts + 1
      if failAll then
        error("archive write down")
      end
    end)
    local rt = Runtime.new(host.ports)
    rt:on_player_join("hero", "Hero")
    rt:on_player_join("victim", "Victim")
    force_real_kill(host, rt, "hero", "victim")
    rt:on_player_leave("victim")

    host:tick_frames(rt, 420, Config.FIXED_DT)
    assert.are.equal(1 + Config.GLOBAL_ARCHIVE_FLUSH_MAX_RETRIES, saveAttempts)
    assert.are.equal(0, #host:get_archive_writes())
    assert.are.equal(1, rt:get_player_snapshot("hero").dirtyKillDelta)
    assert.are.same({ kill = 10, respawn = 5 }, read_archive(host, "hero"))

    failAll = false
    host:tick_frames(rt, 90, Config.FIXED_DT)
    assert.are.equal(0, #host:get_archive_writes())
    assert.are.equal(1 + Config.GLOBAL_ARCHIVE_FLUSH_MAX_RETRIES, saveAttempts)

    rt:on_player_join("victim2", "Victim2")
    force_real_kill(host, rt, "hero", "victim2")
    assert.are.equal(0, #host:get_archive_writes())
    host:tick_frames(rt, 1, Config.FIXED_DT)
    local writes = archive_writes_for(host, "hero")
    assert.are.equal(1, #writes)
    assert.are.equal(12, writes[1].kill)
    assert.are.equal(5, writes[1].respawn)
    assert.are.same({ kill = 12, respawn = 5 }, read_archive(host, "hero"))
    rt:on_player_leave("hero")
    host:tick_frames(rt, 60, Config.FIXED_DT)
    rt:on_close()
    assert.are.equal(1, #archive_writes_for(host, "hero"))
  end)

  it("关服补写未落盘最新绝对值且重复关服不重复累计", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9009,
      archive_values = {
        closer = { kill = 4, respawn = 2 },
      },
    })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("closer", "Closer")
    rt:on_player_join("victim", "Victim")
    force_real_kill(host, rt, "closer", "victim")
    assert.are.equal(0, #archive_writes_for(host, "closer"))
    local room = rt:get_room_snapshot()
    assert.are.equal("closer", room.leaderUserId)
    assert.are.equal(1, room.players.closer.killCount)

    rt:on_close()
    local writes = archive_writes_for(host, "closer")
    assert.are.equal(1, #writes)
    assert.are.equal(5, writes[1].kill)
    assert.are.equal(2, writes[1].respawn)
    rt:on_close()
    assert.are.equal(1, #archive_writes_for(host, "closer"))
    assert.are.same({ kill = 5, respawn = 2 }, read_archive(host, "closer"))
  end)

  it("离房在清理玩家表和销毁实体前补写未落盘最新绝对值且不重复累计", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9013,
      archive_values = {
        leaver = { kill = 3, respawn = 1 },
      },
    })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("leaver", "Leaver")
    rt:on_player_join("victim", "Victim")
    force_real_kill(host, rt, "leaver", "victim")
    assert.are.equal(0, #archive_writes_for(host, "leaver"))

    rt:on_player_leave("leaver")
    local writes = archive_writes_for(host, "leaver")
    assert.are.equal(1, #writes)
    assert.are.equal(4, writes[1].kill)
    assert.are.equal(1, writes[1].respawn)
    assert.are.same({ kill = 4, respawn = 1 }, read_archive(host, "leaver"))

    rt:on_player_leave("leaver")
    rt:on_close()
    host:tick_frames(rt, 30, Config.FIXED_DT)
    assert.are.equal(1, #archive_writes_for(host, "leaver"))
  end)

  it("清空永久存档不清除全服历史排行自定义数据，本局榜与榜首实时刷新不受影响", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9010,
      archive_values = {
        hero = { kill = 7, respawn = 3 },
      },
      perm_storage = {
        hero = { permStats = { lv = 2, cnt = 1 }, permRespawnCharmCount = 1 },
      },
    })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("hero", "Hero")
    assert.are.equal(2, rt:get_player_snapshot("hero").permStats.lv)
    assert.are.same({ kill = 7, respawn = 3 }, read_archive(host, "hero"))

    local clearRes = rt:on_gm_command("hero", { action = "clear_perm_save" }, true)
    assert.is_true(clearRes.ok)
    assert.are.equal(0, rt:get_player_snapshot("hero").permStats.lv)
    assert.are.equal(1, #host:get_perm_save_calls())
    assert.are.equal(0, #host:get_archive_writes())
    assert.are.same({ kill = 7, respawn = 3 }, read_archive(host, "hero"))

    rt:on_player_join("victim", "Victim")
    force_real_kill(host, rt, "hero", "victim")
    local room = rt:get_room_snapshot()
    assert.are.equal("hero", room.leaderUserId)
    assert.are.equal(1, room.players.hero.killCount)
    assert.are.equal(0, #archive_writes_for(host, "hero"))
    host:tick_frames(rt, 1, Config.FIXED_DT)
    assert.are.same({ kill = 8, respawn = 3 }, read_archive(host, "hero"))
    assert.are.equal(0, rt:get_player_snapshot("hero").permStats.lv)
    assert.are.equal(1, #host:get_perm_save_calls())
  end)

  it("多人同帧阵亡后按宿主帧节流写回，补跑多个 tick 也不突破上限", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 9011 })
    local rt = Runtime.new(host.ports)
    local pairs = {}
    for i = 1, 5 do
      local killer = string.format("pair_k%d", i)
      local victim = string.format("pair_v%d", i)
      rt:on_player_join(killer, killer)
      rt:on_player_join(victim, victim)
      pairs[i] = { killer = killer, victim = victim }
    end

    kill_pairs_same_tick(host, rt, pairs)
    assert.are.equal(0, #host:get_archive_writes(), "同帧阵亡热路径零写")
    for _, pair in ipairs(pairs) do
      assert.are.equal(1, rt:get_player_snapshot(pair.killer).dirtyKillDelta)
    end

    local maxPerFrame = Config.GLOBAL_ARCHIVE_FLUSH_MAX_PLAYERS_PER_FRAME
    host:step(rt, 3 * Config.FIXED_DT)
    local totalWritten = #host:get_archive_writes()
    assert.are.equal(maxPerFrame, totalWritten)

    for _ = 1, 60 do
      local before = #host:get_archive_writes()
      host:tick_frames(rt, 1, Config.FIXED_DT)
      local delta = #host:get_archive_writes() - before
      assert.is_true(delta <= maxPerFrame, "单宿主帧写回不得超过上限")
      totalWritten = totalWritten + delta
      if totalWritten >= #pairs then
        break
      end
    end
    assert.are.equal(#pairs, totalWritten)
    for _, pair in ipairs(pairs) do
      local writes = archive_writes_for(host, pair.killer)
      assert.are.equal(1, #writes)
      assert.are.equal(1, writes[1].kill)
    end
  end)

  it("真实宿主清空永久存档不触碰全服历史排行自定义数据", function()
    local HostTestEnv = require("tests.support.host_test_env")
    local _, driver = HostTestEnv.create({
      archiveIds = {
        [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 7701,
        [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 7702,
      },
      archiveTable = {
        hero = { kill = 9, respawn = 4 },
      },
      permTable = {
        hero = { permStats = { lv = 2, cnt = 1 }, permRespawnCharmCount = 1 },
      },
    })
    local started = driver.start_host()
    driver.add_player("hero", "Hero")
    assert.are.equal(2, started.runtime:get_player_snapshot("hero").permStats.lv)

    local clearRes = started.runtime:on_gm_command("hero", { action = "clear_perm_save" }, true)
    assert.is_true(clearRes.ok)
    assert.are.equal(0, started.runtime:get_player_snapshot("hero").permStats.lv)
    assert.are.equal(9, driver.archiveTable.hero.kill)
    assert.are.equal(4, driver.archiveTable.hero.respawn)
    assert.are.equal(0, #driver.archiveSetCalls)
  end)

  it("仿真宿主读取非法自定义数据时禁止覆盖旧档，旧值保留且补读成功后合并增量写回", function()
    for _, invalid in ipairs({ 0 / 0, math.huge, -math.huge, 1.5, -1, "12" }) do
      local host = FakeHost.new({
        start_time = 0.0,
        seed = 9020,
        archive_values = {
          hero = { kill = 12, respawn = 3 },
        },
      })
      local loadInvalid = true
      host:set_load_archive_handler(function(player)
        if loadInvalid and type(player) == "table" and player.userId == "hero" then
          return invalid
        end
      end)
      local rt = Runtime.new(host.ports)
      rt:on_player_join("hero", "Hero")
      rt:on_player_join("victim", "Victim")
      force_real_kill(host, rt, "hero", "victim")
      host:tick_frames(rt, 45, Config.FIXED_DT)
      assert.are.equal(0, #archive_writes_for(host, "hero"), "非法读数不得触发覆盖写: " .. tostring(invalid))

      loadInvalid = false
      host:set_load_archive_handler(nil)
      host:advance(10.0)
      host:tick_frames(rt, 2, Config.FIXED_DT)
      local writes = archive_writes_for(host, "hero")
      assert.are.equal(1, #writes, "补读成功后应写回: " .. tostring(invalid))
      assert.are.equal(13, writes[1].kill)
      assert.are.equal(3, writes[1].respawn)
    end
  end)

  it("真实宿主读取非法自定义数据时禁止覆盖旧档，补读成功后写回合并值", function()
    local HostTestEnv = require("tests.support.host_test_env")
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    for _, invalid in ipairs({ 0 / 0, math.huge, -math.huge, 1.5, -1, "12" }) do
      local _, driver = HostTestEnv.create({
        archiveIds = {
          [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 7701,
          [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 7702,
        },
        archiveTable = {
          hero = { kill = invalid, respawn = 3 },
        },
      })
      local started = driver.start_host()
      local storage = started.host.storage
      driver.add_player("hero", "Hero")
      local store = LeaderboardStore.new(storage, { now = function() return 0 end })
      local hero = started.runtime.players.hero
      local victim = { userId = "victim", name = "Victim" }
      store:on_player_join(hero, 0.0)
      store:on_kill(hero, victim, 0.1)
      store:step_flush({ hero = hero }, 0.1, storage)
      store:step_flush({ hero = hero }, 2.0, storage)
      assert.are.equal(0, #driver.archiveSetCalls, "非法旧档读数不得触发覆盖写: " .. tostring(invalid))
      local rawKill = driver.archiveTable.hero.kill
      if invalid ~= invalid then
        assert.is_true(rawKill ~= rawKill, "旧档 NaN 读数应保持原样而非被覆盖")
      else
        assert.are.equal(invalid, rawKill, "旧档非法读数应保持原样而非被覆盖")
      end

      driver.archiveTable.hero.kill = 12
      store:step_flush({ hero = hero }, 10.0, storage)
      assert.are.equal(13, driver.archiveTable.hero.kill)
      assert.are.equal(3, driver.archiveTable.hero.respawn)
      assert.are.equal(2, #driver.archiveSetCalls)
    end
  end)

  it("仿真宿主单项配置可正常累计写回，双项未配置安全空转", function()
    local singleHost = FakeHost.new({
      start_time = 0.0,
      seed = 9021,
      archive_ids = { [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 8801 },
      archive_values = { hero = { kill = 5 } },
    })
    local singleRt = Runtime.new(singleHost.ports)
    singleRt:on_player_join("hero", "Hero")
    singleRt:on_player_join("victim", "Victim")
    force_real_kill(singleHost, singleRt, "hero", "victim")
    singleHost:tick_frames(singleRt, 1, Config.FIXED_DT)
    local singleWrites = archive_writes_for(singleHost, "hero")
    assert.are.equal(1, #singleWrites)
    assert.are.equal(6, singleWrites[1].kill)
    assert.is_nil(singleWrites[1].respawn)
    assert.are.same({ kill = 6 }, read_archive(singleHost, "hero"))

    local noneHost = FakeHost.new({
      start_time = 0.0,
      seed = 9022,
      archive_ids = {},
    })
    local noneRt = Runtime.new(noneHost.ports)
    noneRt:on_player_join("hero", "Hero")
    noneRt:on_player_join("victim", "Victim")
    force_real_kill(noneHost, noneRt, "hero", "victim")
    noneHost:tick_frames(noneRt, 2, Config.FIXED_DT)
    assert.are.equal(0, #noneHost:get_archive_writes())
    local noneOk, noneEntries = noneHost.ports.storage.load_player_archives(
      fake_archive_player(noneHost, "hero")
    )
    assert.is_true(noneOk)
    assert.is_false(noneEntries.kill.configured)
    assert.is_false(noneEntries.respawn.configured)
  end)

  it("真实宿主单项配置按项读写，双项未配置安全空转", function()
    local HostTestEnv = require("tests.support.host_test_env")
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local _, singleDriver = HostTestEnv.create({
      archiveIds = { [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 7701 },
      archiveTable = { hero = { kill = 5 } },
    })
    local singleStarted = singleDriver.start_host()
    local singleStorage = singleStarted.host.storage
    singleDriver.add_player("hero", "Hero")
    local singleStore = LeaderboardStore.new(singleStorage, { now = function() return 0 end })
    local hero = singleStarted.runtime.players.hero
    local victim = { userId = "victim", name = "Victim" }
    singleStore:on_player_join(hero, 0.0)
    singleStore:on_kill(hero, victim, 0.1)
    singleStore:step_flush({ hero = hero }, 0.1, singleStorage)
    singleStore:step_flush({ hero = hero }, 0.2, singleStorage)
    assert.are.equal(6, singleDriver.archiveTable.hero.kill)
    assert.is_nil(singleDriver.archiveTable.hero.respawn)
    assert.are.equal(1, #singleDriver.archiveSetCalls)
    assert.are.equal(7701, singleDriver.archiveSetCalls[1].key)
    assert.are.equal(6, singleDriver.archiveSetCalls[1].value)

    local _, noneDriver = HostTestEnv.create({ archiveIds = {} })
    local noneStarted = noneDriver.start_host()
    local noneStorage = noneStarted.host.storage
    noneDriver.add_player("hero", "Hero")
    local noneStore = LeaderboardStore.new(noneStorage, { now = function() return 0 end })
    local noneHero = noneStarted.runtime.players.hero
    noneStore:on_player_join(noneHero, 0.0)
    noneStore:on_kill(noneHero, victim, 0.1)
    noneStore:step_flush({ hero = noneHero }, 0.2, noneStorage)
    assert.are.equal(0, #noneDriver.archiveSetCalls)
    local noneOk, noneEntries = noneStorage.load_player_archives(noneHero)
    assert.is_true(noneOk)
    assert.is_false(noneEntries.kill.configured)
    assert.is_false(noneEntries.respawn.configured)
  end)

  it("已有待写玩家时下一帧真实击杀不触发当帧自定义数据写调用，脱离该帧后写回最新绝对值", function()
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9023,
      archive_values = {
        hero = { kill = 10, respawn = 5 },
        enemy = { kill = 0, respawn = 0 },
        victim1 = { kill = 0, respawn = 0 },
        victim2 = { kill = 0, respawn = 0 },
      },
    })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("hero", "Hero")
    rt:on_player_join("victim1", "Victim1")
    rt:on_player_join("enemy", "Enemy")
    rt:on_player_join("victim2", "Victim2")
    CombatTestHelpers.gm_reset_stats(rt, "enemy")
    CombatTestHelpers.gm_upgrade(rt, "enemy", "lv", 19)
    CombatTestHelpers.gm_reset_stats(rt, "victim2")
    CombatTestHelpers.damage_player_to(host, rt, "victim2", 10, {
      x = 150.0,
      y = Config.SPAWN_DEFAULT_Y,
      z = 150.0,
      allowClash = true,
    })
    CombatTestHelpers.gm_break_all_blades(rt, "victim2")

    host:advance(5.0)
    force_real_kill(host, rt, "hero", "victim1")
    assert.are.equal(0, #host:get_archive_writes())
    assert.are.equal(1, rt:get_player_snapshot("hero").dirtyKillDelta)

    local enemySnap = rt:get_player_snapshot("enemy")
    local slot = CombatTestHelpers.find_alive_blade_slot(enemySnap)
    assert.is_not_nil(slot)
    local nextTime = host.ports.clock.now() + Config.FIXED_DT * 0.5
    local anchor = CombatTestHelpers.get_anchor(host, "enemy")
    local ang = Geometry.slot_angle(Geometry.base_angle(anchor, nextTime), slot, enemySnap.bladeCount)
    host:set_player_position("enemy", 100.0, 2.0, 100.0)
    host:set_player_position(
      "victim2",
      100.0 + 2.0 * math.cos(ang),
      2.0,
      100.0 + 2.0 * math.sin(ang)
    )
    park_others(host, rt, { hero = true, victim1 = true, enemy = true, victim2 = true })
    host:tick_frames(rt, 1, Config.FIXED_DT)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("victim2").state)
    assert.are.equal(0, #host:get_archive_writes(), "击杀结算帧不得写自定义数据")

    host:tick_frames(rt, 1, Config.FIXED_DT)
    local heroWrites = archive_writes_for(host, "hero")
    assert.are.equal(1, #heroWrites)
    assert.are.equal(11, heroWrites[1].kill)
    assert.are.equal(5, heroWrites[1].respawn)
    local enemyWrites = archive_writes_for(host, "enemy")
    assert.are.equal(1, #enemyWrites)
    assert.are.equal(1, enemyWrites[1].kill)
  end)

  it("最大等待到期遇击杀结算帧仍零自动写回，下一非结算帧写回最新绝对值", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9037,
      archive_values = {
        hero = { kill = 10, respawn = 5 },
      },
    })
    local storage = host.ports.storage
    local store = LeaderboardStore.new(storage, {
      now = function()
        return host.ports.clock.now()
      end,
    })
    local hero = fake_archive_player(host, "hero", "Hero")
    local victim = { userId = "victim", name = "Victim" }
    store:on_player_join(hero, 0.0)
    store:on_kill(hero, victim, 0.0)
    store:on_kill(hero, victim, 0.9)
    assert.are.equal(0, #archive_writes_for(host, "hero"))

    store:on_kill(hero, victim, 1.0)
    store:step_flush({ hero = hero }, 1.0, storage)
    assert.are.equal(0, #archive_writes_for(host, "hero"), "最大等待不得突破结算帧屏障")

    store:step_flush({ hero = hero }, 1.0 + Config.FIXED_DT, storage)
    local writes = archive_writes_for(host, "hero")
    assert.are.equal(1, #writes)
    assert.are.equal(13, writes[1].kill)
    assert.are.equal(5, writes[1].respawn)
  end)

  it("真实宿主关服强制补写后旧异步写任务失效，不覆盖关服写入的新值", function()
    local HostTestEnv = require("tests.support.host_test_env")
    local _, driver = HostTestEnv.create({
      deferTaskSpawn = true,
      archiveIds = {
        [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 7701,
        [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 7702,
      },
      archiveTable = {
        hero = { kill = 10, respawn = 5 },
      },
    })
    local started = driver.start_host()
    local runtime = started.runtime
    local storage = started.host.storage
    driver.add_player("hero", "Hero")
    driver.flush_tasks()
    assert.are.equal(0, driver.get_pending_task_count())

    local store = runtime.leaderboardStore
    local hero = runtime.players.hero
    local victim = { userId = "victim", name = "Victim" }
    local tNow = driver.now()
    store:on_kill(hero, victim, tNow)
    store:step_flush(runtime.players, tNow, storage)
    store:step_flush(runtime.players, tNow + Config.GLOBAL_ARCHIVE_FLUSH_MAX_WAIT_SECONDS, storage)
    assert.are.equal(1, driver.get_pending_task_count(), "旧异步写任务应已排队")
    assert.are.equal(0, #driver.archiveSetCalls)

    store:on_kill(hero, victim, tNow + Config.GLOBAL_ARCHIVE_FLUSH_MAX_WAIT_SECONDS)
    driver.run_close_callbacks()
    assert.are.equal(12, driver.archiveTable.hero.kill)
    assert.are.equal(2, #driver.archiveSetCalls, "关服应同步强制补写最新值")

    driver.flush_tasks()
    assert.are.equal(12, driver.archiveTable.hero.kill, "旧异步任务不得覆盖关服写入值")
    assert.are.equal(2, #driver.archiveSetCalls, "旧异步任务不得再发起宿主写入")
  end)

  it("仿真宿主关服强制补写后旧排队异步写任务失效，不覆盖最新值", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9039,
      archive_ids = {
        [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 7701,
        [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 7702,
      },
      archive_values = {
        hero = { kill = 10, respawn = 5 },
      },
      defer_archive_save_async = true,
    })
    local storage = host.ports.storage
    local store = LeaderboardStore.new(storage, {
      now = function()
        return host.ports.clock.now()
      end,
    })
    local hero = fake_archive_player(host, "hero", "Hero")
    local victim = { userId = "victim", name = "Victim" }
    store:on_player_join(hero, 0.0)
    store:on_kill(hero, victim, 0.0)
    store:step_flush({ hero = hero }, 0.0, storage)
    store:step_flush({ hero = hero }, 2.0, storage)
    assert.are.equal(1, #host:get_pending_archive_save_requests())

    store:on_kill(hero, victim, 2.0)
    local flushed = store:flush_dirty_batch({ hero = hero }, "close", 2.1, true, storage)
    assert.are.equal(1, flushed.flushed)
    local writes = archive_writes_for(host, "hero")
    assert.are.equal(1, #writes)
    assert.are.equal(12, writes[1].kill)

    store:close()
    host:flush_pending_archive_saves()
    assert.are.equal(1, #archive_writes_for(host, "hero"), "旧排队异步任务不得覆盖关服写入值")
    assert.are.equal(12, archive_writes_for(host, "hero")[1].kill)
  end)

  it("仿真宿主同 uid 新会话创建后旧玩家排队异步写回不覆盖新会话自定义数据", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9041,
      archive_ids = {
        [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 7701,
        [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 7702,
      },
      archive_values = {
        hero = { kill = 10, respawn = 5 },
      },
      defer_archive_save_async = true,
    })
    local storage = host.ports.storage
    local store = LeaderboardStore.new(storage, {
      now = function()
        return host.ports.clock.now()
      end,
    })
    local oldHero = fake_archive_player(host, "hero", "OldHero")
    local victim = { userId = "victim", name = "Victim" }
    store:on_player_join(oldHero, 0.0)
    store:on_kill(oldHero, victim, 0.0)
    store:step_flush({ hero = oldHero }, 0.0, storage)
    store:step_flush({ hero = oldHero }, 2.0, storage)
    assert.are.equal(1, #host:get_pending_archive_save_requests())

    local newHero = fake_archive_player(host, "hero", "NewHero")
    assert.is_true(storage.save_player_archives(newHero, { kill = 100, respawn = 5 }))
    store:on_player_join(newHero, 2.1)
    assert.are.equal(100, host:get_archive_writes()[#host:get_archive_writes()].kill)

    host:flush_pending_archive_saves()
    local writesAfterOldTask = archive_writes_for(host, "hero")
    assert.are.equal(1, #writesAfterOldTask, "旧会话排队任务不得写入新会话自定义数据")
    assert.are.equal(100, writesAfterOldTask[1].kill)

    store:on_kill(newHero, victim, 3.0)
    store:step_flush({ hero = newHero }, 3.0, storage)
    store:step_flush({ hero = newHero }, 5.0, storage)
    host:flush_pending_archive_saves()
    local finalWrites = archive_writes_for(host, "hero")
    assert.are.equal(2, #finalWrites)
    assert.are.equal(101, finalWrites[2].kill)
  end)

  it("交替结算帧与空闲帧持续得分时异步写回持续推进并最终收敛到 21 分", function()
    local LeaderboardStore = require("server.shop_rank.api").LeaderboardStore
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9047,
      archive_ids = {
        [Config.GLOBAL_ARCHIVE_NAMES.KILL] = 7701,
        [Config.GLOBAL_ARCHIVE_NAMES.RESPAWN] = 7702,
      },
      archive_values = {
        p1 = { kill = 0, respawn = 0 },
      },
      defer_archive_save_async = true,
    })
    local storage = host.ports.storage
    local store = LeaderboardStore.new(storage, {
      now = function()
        return host.ports.clock.now()
      end,
    })
    local player = host:create_archive_session_player("p1", "P1")
    local victim = { userId = "v1", name = "V1" }
    store:on_player_join(player, 0.0)
    local now = 0.0
    for cycle = 1, 21 do
      now = now + Config.FIXED_DT
      store:on_kill(player, victim, now)
      local writesBefore = #archive_writes_for(host, "p1")
      store:step_flush({ p1 = player }, now, storage)
      assert.are.equal(writesBefore, #archive_writes_for(host, "p1"), "结算帧不得自动写回")

      now = now + Config.FIXED_DT
      host:flush_pending_archive_saves()
      store:step_flush({ p1 = player }, now, storage)
      if cycle >= 2 then
        assert.are.equal(cycle - 1, #archive_writes_for(host, "p1"), "空闲帧应推进在途异步写回")
      end
    end
    host:flush_pending_archive_saves()
    local writes = archive_writes_for(host, "p1")
    assert.is_true(#writes > 0)
    assert.are.equal(21, writes[#writes].kill)
  end)

  it("跨房间快速重进当宿主自定义数据读回零值时按历史下界自愈写回，且 clear_perm_save 保留该下界", function()
    local sharedPerm = {}
    local host1 = FakeHost.new({
      start_time = 0.0,
      seed = 9051,
      perm_storage = sharedPerm,
      archive_values = {
        hero = { kill = 0, respawn = 0 },
      },
    })
    local rt1 = Runtime.new(host1.ports, { aiEnabled = true, targetPopulation = 4, maxBots = 3 })
    rt1:on_player_join("hero", "一只小飘飘")
    local bot = rt1:spawn_bot({ tier = "novice", archetype = "farmer" })
    assert.is_not_nil(bot)
    force_real_kill(host1, rt1, "hero", bot.userId)
    host1:tick_frames(rt1, 3, Config.FIXED_DT)
    assert.are.same({ kill = 1, respawn = 0 }, read_archive(host1, "hero"))

    local clearRes = rt1:on_gm_command("hero", { action = "clear_perm_save" }, true)
    assert.is_true(clearRes.ok)
    rt1:on_player_leave("hero")
    assert.is_table(sharedPerm.hero)
    assert.is_table(sharedPerm.hero.archiveFloor)
    assert.are.equal(1, sharedPerm.hero.archiveFloor.kill)

    local host2 = FakeHost.new({
      start_time = 10.0,
      seed = 9052,
      perm_storage = sharedPerm,
      archive_values = {
        hero = { kill = 0, respawn = 0 },
      },
    })
    local rt2 = Runtime.new(host2.ports, { aiEnabled = true, targetPopulation = 4, maxBots = 3 })
    rt2:on_player_join("hero", "一只小飘飘")
    host2:tick_frames(rt2, 3, Config.FIXED_DT)
    assert.are.same({ kill = 1, respawn = 0 }, read_archive(host2, "hero"))

    local bot2 = rt2:spawn_bot({ tier = "novice", archetype = "farmer" })
    force_real_kill(host2, rt2, "hero", bot2.userId)
    host2:tick_frames(rt2, 3, Config.FIXED_DT)
    assert.are.same({ kill = 2, respawn = 0 }, read_archive(host2, "hero"))
  end)

  it("服务端自定义事件埋点覆盖读档自愈、写档与内嵌榜异常，清洗字段且客户端消息零探针泄露", function()
    local sharedPerm = {
      hero = {
        version = 1,
        permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
        permRespawnCharmCount = 0,
        archiveFloor = { kill = 3, respawn = 1 },
      },
    }
    local host = FakeHost.new({
      start_time = 0.0,
      seed = 9053,
      perm_storage = sharedPerm,
      archive_values = {
        hero = { kill = 0, respawn = 0 },
      },
      embed_ranks = {
        ["101"] = {},
        ["102"] = {},
      },
    })
    local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 4, maxBots = 3 })
    rt:on_player_join("hero", "一只小飘飘")
    host:tick_frames(rt, 3, Config.FIXED_DT)
    host:step(rt, 61.0)

    assert.is_true(host.ports.platform.log_custom_event("hero", "Blade100_Test$Bad", 2.5, {
      CustomField01 = 'bad,quote"line\r\nend',
      CustomField02 = string.rep("x", 260),
      CustomField03 = true,
      ExtraForbiddenKey = "must_drop",
    }))
    local bot = rt:spawn_bot({ tier = "novice", archetype = "farmer" })
    assert.is_false(host.ports.platform.log_custom_event(bot.userId, "Blade100_BotIgnored", 1.0, {}))

    local events = host:get_custom_events()
    assert.is_true(#events >= 3)
    local sawLoadHeal = false
    local sawSave = false
    local sawEmbed = false
    local sawSanitized = false
    for _, ev in ipairs(events) do
      assert.is_false(Config.is_virtual_user_id(ev.userId))
      for k in pairs(ev.customData) do
        assert.is_true(k == "CustomField01" or k == "CustomField02" or k == "CustomField03")
      end
      if ev.eventName == "Blade100_ArchiveLoad" and ev.customData.CustomField01 == "floor_heal" then
        sawLoadHeal = true
      elseif ev.eventName == "Blade100_ArchiveSave" then
        sawSave = true
      elseif ev.eventName == "Blade100_EmbedRank" then
        sawEmbed = true
      elseif ev.eventName == "Blade100_Test_Bad" then
        sawSanitized = true
        assert.is_nil(ev.customData.CustomField01:find("[,\"\r\n]"))
        assert.is_true(#ev.customData.CustomField02 <= 200)
        assert.is_true(ev.customData.CustomField03)
        assert.is_nil(ev.customData.ExtraForbiddenKey)
      end
    end
    assert.is_true(sawLoadHeal)
    assert.is_true(sawSave)
    assert.is_true(sawEmbed)
    assert.is_true(sawSanitized)

    for _, msg in ipairs(host:get_ui_messages()) do
      local payload = msg.payload
      if type(payload) == "table" then
        assert.is_nil(payload.telemetry)
        assert.is_nil(payload.probe)
        assert.is_nil(payload.archiveFloor)
        assert.is_nil(payload.CustomField01)
      end
    end
    for _, batch in ipairs(host:get_fx_batches()) do
      if type(batch) == "table" then
        assert.is_nil(batch.telemetry)
        assert.is_nil(batch.probe)
      end
    end
  end)
end)
