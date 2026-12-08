-- AI 虚拟实体隔离(R-060)、动态人口水位与优雅退场(R-062)、冰封联动(R-063)、
-- 榜首与全服防污染(R-064)、自动复活与换人流动性(R-065)、全链路确定性(R-068) 离线单测
local Config = require("common.blade100.config")
local Stats = require("common.blade100.stats")
local AiConfig = require("server.blade100.domain.ai_config")
local Spawner = require("server.blade100.domain.spawner")
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.blade100.runtime")

---兼容 FakeHost 物理积分的步进辅助：优先在每帧调用 host.step_physics（若已扩展）
local function step_ticks(host, rt, count)
  local dt = Config.FIXED_DT
  for _ = 1, count do
    host:advance(dt)
    if host.step_physics then
      host.step_physics(dt, rt)
    end
    rt:on_step(dt)
  end
end

---收集当前 Runtime 中全部按 userId 排序的 Bot 列表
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

---强制对目标执行致死结算（走 Runtime 权威死亡管线以测试掉落/榜单/复活）
local function force_kill(rt, host, killer, victim)
  local vx, vy, vz = host.get_player_position(victim.userId)
  local pos = { x = vx or 0.0, y = vy or Config.SPAWN_DEFAULT_Y, z = vz or 0.0 }
  rt:_enter_dead_state(victim, killer, pos, host.now(), false, {})
end

describe("blade100 AI virtual entity isolation (R-060)", function()
  it("Bot 加入、升级、扣血、死亡、复活与离房全程不发个人 UI、不弹商品、不读写 perm 存档", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6001 })
    local rt = Runtime.new(host, { aiEnabled = true })
    rt:set_ai_target_population(4)

    rt:on_player_join("real_1", "Alice")
    local bot = rt:spawn_bot({ tier = "standard", archetype = "farmer" })
    assert.is_not_nil(bot)
    assert.is_true(Config.is_bot_user_id(bot.userId))
    assert.is_true(Config.is_virtual_user_id(bot.userId))

    -- 推进补位与正常步进，经历升级、死亡、自动复活与移除
    step_ticks(host, rt, 180)
    Stats.apply_upgrade(bot, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    force_kill(rt, host, rt:get_player("real_1"), bot)
    step_ticks(host, rt, 270) -- 经过 8s+ 自动复活
    rt:remove_bot(bot.userId, "test_cleanup")

    -- 校验 send_ui 绝不定向发给任何 Bot
    for _, msg in ipairs(host:get_ui_messages()) do
      if msg.target ~= "all" then
        assert.is_false(Config.is_bot_user_id(msg.target))
      end
    end

    -- 校验 prompt_goods 绝不针对任何 Bot 弹窗
    for _, call in ipairs(host:get_prompt_goods_calls()) do
      assert.is_false(Config.is_bot_user_id(call.userId))
    end

    -- 校验 load_perm / save_perm 绝不读写任何 Bot 存档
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
    local rt = Runtime.new(host, { aiEnabled = true })
    rt:set_ai_target_population(10)

    -- 加入 1 名真人，目标水位 10 -> 需补 9 名 Bot
    rt:on_player_join("real_1", "Alice")
    assert.are.equal(0, rt:get_bot_count())

    -- 第 1 批（60 tick = 2.0s）：单批最多补 4 个
    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS)
    local afterBatch1 = rt:get_bot_count()
    assert.is_true(afterBatch1 >= 1 and afterBatch1 <= AiConfig.MAX_SPAWN_PER_STEP)

    -- 再推进 3 批（共 8.0s），应精准达到目标水位 10（1 真人 + 9 Bot）
    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS * 3)
    assert.are.equal(9, rt:get_bot_count())

    -- 将真人放到 (0, 2, 0)，固定前 5 个 Bot 在 AOI 内（距真人 15m），后 4 个 Bot 在 AOI 外（距真人 > 120m）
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

    -- 真人加入导致超额（新增 2 名真人 -> 总计 12 人 > 水位 10，excess = 2）
    rt:on_player_join("real_2", "Bob")
    rt:on_player_join("real_3", "Carol")
    host:set_player_position("real_2", 2.0, 2.0, 2.0)
    host:set_player_position("real_3", -2.0, 2.0, 2.0)

    -- 推进 2.0s（小于 10s 宽限期）：未死亡时不应立刻在视野内凭空删人
    step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS)
    -- 保持近远位置以防物理积分把近处 Bot 带出 AOI，且彼此错开避免测试期内互杀触发 Dead 优先退场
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

    -- 推进超过 10s 宽限期（共再跑 12s），每 2s 固定一次近远坐标确保 AOI 区分清晰
    for _ = 1, 6 do
      park_groups()
      step_ticks(host, rt, AiConfig.POPULATION_STEP_TICKS)
    end

    -- 应已优雅淘汰 2 名超额 Bot（总计 3 真人 + 7 Bot = 10）
    assert.are.equal(7, rt:get_bot_count())

    -- 确认 5 名 AOI 内近处 Bot 全部未被凭空删除，被淘汰的全是 AOI 外远处 Bot
    for uid in pairs(nearIds) do
      assert.is_not_nil(rt:get_player(uid))
    end
  end)

  it("超额状态下死亡的 Bot 优先直接退场不再复活", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6003 })
    local rt = Runtime.new(host, { aiEnabled = true })
    rt:set_ai_target_population(3)

    rt:on_player_join("real_1", "Alice")
    local b1 = rt:spawn_bot({ tier = "novice", archetype = "farmer" })
    local b2 = rt:spawn_bot({ tier = "novice", archetype = "farmer" })
    assert.are.equal(2, rt:get_bot_count())

    -- 加入第 2 名真人制造超额（2 真人 + 2 Bot = 4 > 3）
    rt:on_player_join("real_2", "Bob")
    -- 击杀 b1：应在死亡结算或下一人口/复活步进时直接退场而不复活
    force_kill(rt, host, rt:get_player("real_1"), b1)
    step_ticks(host, rt, 60)

    assert.is_nil(rt:get_player(b1.userId))
    assert.is_not_nil(rt:get_player(b2.userId))
    assert.are.equal(1, rt:get_bot_count())
  end)
end)

describe("blade100 AI ice target scaling (R-063)", function()
  it("混编房 1 真人 + 29 Bot 的冰封目标数等于 Spawner.target_ice_count(30)，且添加 GM 假人不抬高目标数", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6004 })
    local rt = Runtime.new(host, { aiEnabled = false })

    rt:on_player_join("real_1", "Alice")
    for _ = 1, 29 do
      rt:spawn_bot({ tier = "standard", archetype = "farmer" })
    end
    assert.are.equal(29, rt:get_bot_count())

    local expected = Spawner.target_ice_count(30)
    assert.are.equal(expected, rt:get_ice_target_count())

    -- 通过 Studio GM 命令添加 5 个靶场假人，绝不能抬高冰封目标数
    for _ = 1, 5 do
      local res = rt:on_gm_command("real_1", { action = "spawn_dummy", preset = "zero_blade" }, true)
      assert.is_true(res and res.ok)
    end
    assert.are.equal(expected, rt:get_ice_target_count())
  end)
end)

describe("blade100 AI leader participation & global board zero-pollution (R-064)", function()
  it("Bot 击杀进入房间人屠榜并可成为 Leader 榜首，但绝不写入全服 dirtyKills/dirtyRespawns；默认真人杀 Bot 也不污染全服榜", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6005 })
    local rt = Runtime.new(host, { aiEnabled = false })

    rt:on_player_join("real_1", "Alice")
    rt:on_player_join("real_2", "Bob")
    local botA = rt:spawn_bot({ tier = "elite", archetype = "hunter" })
    local botB = rt:spawn_bot({ tier = "novice", archetype = "farmer" })

    -- botA 击杀 botB：botA 进入房间人屠榜并成为房间 Leader 榜首
    force_kill(rt, host, botA, botB)
    assert.are.equal(1, botA.killCount)
    assert.are.equal(botA.userId, rt:get_leader_user_id())
    assert.is_true(host:get_character(botA.userId).attrs.B_IsLeader)
    assert.are.equal(0, botA.dirtyKillDelta or 0)

    -- botB 复活后被真人 real_1 击杀：默认 Config.BOT_KILLS_COUNT_GLOBAL == false
    -- real_1 计房间榜 killCount，但不污染全服 dirtyKillDelta
    assert.is_false(Config.BOT_KILLS_COUNT_GLOBAL)
    rt:respawn_player(botB.userId, Config.RESPAWN_MODE.AUTO, host.now())
    assert.are.equal(0, botB.dirtyRespawnDelta or 0)

    force_kill(rt, host, rt:get_player("real_1"), botB)
    assert.are.equal(1, rt:get_player("real_1").killCount)
    assert.are.equal(0, rt:get_player("real_1").dirtyKillDelta or 0)

    -- 推进 60s 刷盘 + 离房 + 关服兜底，确认所有 OrderedDataStore 写入中零 Bot 条目且零真人杀 Bot 脏写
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
  it("Bot 死亡掉落 SoulOrb 并走 Dead 倒计时自动复活，多次复活达到流动性阈值后退房并由新 Bot 补位", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 6006 })
    local rt = Runtime.new(host, { aiEnabled = true })
    rt:set_ai_target_population(2)

    rt:on_player_join("real_1", "Alice")
    local bot = rt:spawn_bot({ tier = "standard", archetype = "farmer" })
    local originalUid = bot.userId
    assert.are.equal(1, rt:get_bot_count())

    -- 第 1 次死亡：给 Bot 赋予 1 次本局升级后通过真实 PvP 刀阵命中击杀，验证掉落世界掉落物并进入 Dead 状态
    local realPlayer = rt:get_player("real_1")
    realPlayer.shieldEnd = 0.0
    bot.shieldEnd = 0.0
    Stats.apply_upgrade(bot, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    bot.health = 1
    for i = 1, bot.stats.bladeCount do
      bot.blades[i] = 0
    end
    host:set_player_position("real_1", 0.0, Config.SPAWN_DEFAULT_Y, 0.0)
    host:set_player_position(originalUid, 2.0, Config.SPAWN_DEFAULT_Y, 0.0)
    for _ = 1, 45 do
      step_ticks(host, rt, 1)
      if bot.state == Config.PLAYER_STATE.DEAD then
        break
      end
      -- 防止 Bot 跑远，保持在 real_1 刀阵扫掠圈内直到受击致死
      host:set_player_position(originalUid, 2.0, Config.SPAWN_DEFAULT_Y, 0.0)
    end
    assert.are.equal(Config.PLAYER_STATE.DEAD, bot.state)
    assert.is_not_nil(next(host:get_world_drops()))

    -- 步进自动复活倒计时（基础 8s -> 240 tick，多跑至 270 tick）
    step_ticks(host, rt, 270)
    assert.is_not_nil(rt:get_player(originalUid))
    assert.are.equal(Config.PLAYER_STATE.ALIVE, bot.state)
    assert.are.equal(1, bot.respawnCount)

    -- 持续击杀并等待自动复活，直到触发流动性换人（阈值 3~6 次复活后概率退房）
    local rotated = false
    for _ = 1, 16 do
      local cur = rt:get_player(originalUid)
      if not cur then
        rotated = true
        break
      end
      force_kill(rt, host, rt:get_player("real_1"), cur)
      -- 复活等待时间随 respawnCount 递增（8 + 2*n 秒），按需步进充足帧数
      local waitSec = Stats.respawn_wait_seconds(cur.respawnCount, 0) + 1.5
      local waitTicks = math.ceil(waitSec * Config.TICK_RATE)
      step_ticks(host, rt, waitTicks)
      if not rt:get_player(originalUid) then
        rotated = true
        break
      end
    end

    assert.is_true(rotated)
    -- 再推进 1 个补位周期（2.0s），应由新 Bot 补位顶上，房间恢复水位 2（1 真人 + 1 新 Bot）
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
      local rt = Runtime.new(host, { aiEnabled = true })
      rt:set_ai_target_population(12)
      rt:on_player_join("real_1", "Alice")
      host:set_player_position("real_1", 0.0, 2.0, 0.0)

      step_ticks(host, rt, 120)

      local snapshot = {}
      local bots = list_bots(rt)
      for i, b in ipairs(bots) do
        local x, y, z = host.get_player_position(b.userId)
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

describe("blade100 BotManager direct behavior: round-robin cursor & multi-dummy brain toggle", function()
  it("动态移除 Bot 后轮询游标不越界且覆盖剩余全部 Bot，多假人 AI 脑开关与移除清理保持一致", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 202609 })
    local rt = Runtime.new(host, { aiEnabled = true })
    rt:on_player_join("op", "Operator")
    host:set_player_position("op", 0.0, 2.0, 0.0)

    -- 1) 生成 20 个 Bot（超过单帧 MAX_THINKS_PER_TICK=16），步进 1 帧后游标推进，移除前半部分 Bot 游标自动回正不越界
    local spawned = {}
    for i = 1, 20 do
      local p = rt:spawn_bot({ tier = "elite" })
      assert.is_not_nil(p)
      spawned[i] = p.userId
    end
    step_ticks(host, rt, 1)
    assert.is_true(rt.botManager.lastTickThinkCount <= AiConfig.MAX_THINKS_PER_TICK)
    assert.is_true(rt.botManager.roundRobinCursor >= 1 and rt.botManager.roundRobinCursor <= rt:get_bot_count())

    for i = 1, 10 do
      assert.is_true(rt:remove_bot(spawned[i], "test_remove"))
    end
    assert.are.equal(10, rt:get_bot_count())
    assert.is_true(rt.botManager.roundRobinCursor >= 1 and rt.botManager.roundRobinCursor <= 10)
    step_ticks(host, rt, 6)
    assert.is_true(rt.botManager.lastTickThinkCount <= AiConfig.MAX_THINKS_PER_TICK)

    -- 2) 多 GM 假人开启/关闭 AI 脑及清场同步清理 dummyBrains
    rt:set_ai_enabled(false)
    rt:clear_all_bots()
    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "normal" }, true).ok)
    assert.is_true(rt:on_gm_command("op", { action = "spawn_dummy", preset = "normal" }, true).ok)

    local enableRes = rt.botManager:toggle_dummy_brain(nil, true, "elite")
    assert.is_true(enableRes.ok)
    assert.are.equal(2, enableRes.toggled)
    assert.is_true(enableRes.enabled)

    step_ticks(host, rt, 3)
    assert.is_true(rt.botManager.lastTickThinkCount <= AiConfig.MAX_THINKS_PER_TICK)

    local disableRes = rt.botManager:toggle_dummy_brain(nil, false)
    assert.is_true(disableRes.ok)
    assert.are.equal(2, disableRes.toggled)
    assert.is_false(disableRes.enabled)
    assert.is_nil(next(rt.botManager.dummyBrains))

    -- 重新开启后清场假人，dummyBrains 必须同步归零
    assert.is_true(rt.botManager:toggle_dummy_brain(nil, true, "standard").ok)
    assert.is_true(rt:on_gm_command("op", { action = "clear_dummies" }, true).ok)
    assert.is_nil(next(rt.botManager.dummyBrains))
  end)
end)
