local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology
local Stats = KernelApi.Stats
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

local function step_sim_ticks(host, rt, count)
  local dt = Config.FIXED_DT
  for _ = 1, count do
    host:advance(dt)
    host.step_physics(dt, rt)
    rt:on_step(dt)
  end
end

describe("按需动态攀爬门控、全生命周期复位与离线三维运动物理仿真 (#109)", function()
  it("玩家常开攀爬、假人静止与巡逻均永禁攀爬、AI 蛋仔常规移动破冰拼刀保持门控关闭且切换幂等", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 1091 })
    local rt = Runtime.new(host, { aiEnabled = true })
    rt:set_ai_target_population(0)

    -- 1. 玩家常开攀爬且攀爬速度 4.5 m/s
    rt:on_player_join("p1", "Alice")
    host:set_player_position("p1", 50.0, 0.0, 50.0)
    local pChar = host:get_character("p1")
    assert.is_true(pChar.controller.climbEnabled)
    assert.is_true(pChar.controller.states.Climbing)
    assert.are.equal(Config.CLIMB_SPEED, pChar.controller.climbSpeed)
    assert.is_true(host.set_climb_enabled("p1", false))
    assert.is_true(pChar.controller.climbEnabled)

    -- 2. 假人静止与巡逻模式下攀爬门控始终关闭且拒绝任何动态开启请求
    rt:on_gm_command("p1", { action = "spawn_dummy", preset = "normal" }, true)
    local dummyUid = nil
    for uid, p in pairs(rt.players) do
      if p.isDummy then
        dummyUid = uid
        break
      end
    end
    assert.is_not_nil(dummyUid)
    local dChar = host:get_character(dummyUid)
    assert.is_false(dChar.controller.climbEnabled)
    assert.is_false(dChar.controller.states.Climbing)
    assert.are.equal(Config.CLIMB_SPEED, dChar.controller.climbSpeed)
    assert.is_false(host.set_climb_enabled(dummyUid, true))
    assert.is_false(dChar.controller.climbEnabled)

    rt:on_gm_command("p1", { action = "dummy_action", op = "toggle_patrol" }, true)
    step_sim_ticks(host, rt, 30)
    assert.is_false(dChar.controller.climbEnabled)
    assert.is_false(dChar.controller.states.Climbing)
    assert.is_false(host.set_climb_enabled(dummyUid, true))
    assert.is_false(dChar.controller.climbEnabled)

    -- 3. AI 蛋仔初始化及常规平地移动、绕障、破冰、贴攀爬墙拼刀期间攀爬门控始终为 false
    local bot1 = rt:spawn_bot({ x = 0.0, y = 0.0, z = -31.5 })
    local bot2 = rt:spawn_bot({ x = 2.5, y = 0.0, z = -31.5 })
    assert.is_not_nil(bot1)
    assert.is_not_nil(bot2)
    local b1Char = host:get_character(bot1.userId)
    local b2Char = host:get_character(bot2.userId)
    assert.is_false(b1Char.controller.climbEnabled)
    assert.is_false(b1Char.controller.states.Climbing)
    assert.are.equal(Config.CLIMB_SPEED, b1Char.controller.climbSpeed)

    -- 在攀爬墙前刷一块地面冰块并解除出生保护触发平地贴墙破冰与拼刀
    rt.arena:spawn_gm_ice(Config.ICE_KIND.NORMAL, 1.2, 0.0, -30.5, host.rand)
    bot1.protectedEnd = 0.0
    bot2.protectedEnd = 0.0
    for _ = 1, 60 do
      step_sim_ticks(host, rt, 1)
      assert.is_false(b1Char.controller.climbEnabled)
      assert.is_false(b2Char.controller.climbEnabled)
    end

    -- 4. 窄端口幂等缓存与非眩晕存活滚动触发
    local ports = rt.botManager.ports
    assert.is_function(ports.set_climb_enabled)
    assert.is_function(ports.roll_player)

    local writes0 = b1Char.controller.climbWriteCount or 0
    assert.is_false(ports.set_climb_enabled(bot1.userId, false))
    assert.are.equal(writes0, b1Char.controller.climbWriteCount or 0)

    assert.is_true(ports.set_climb_enabled(bot1.userId, true))
    assert.is_true(b1Char.controller.climbEnabled)
    assert.are.equal(writes0 + 1, b1Char.controller.climbWriteCount)
    assert.is_true(ports.set_climb_enabled(bot1.userId, true))
    assert.are.equal(writes0 + 1, b1Char.controller.climbWriteCount)

    local rollsBefore = #host:get_roll_calls()
    assert.is_true(ports.roll_player(bot1.userId))
    assert.are.equal(rollsBefore + 1, #host:get_roll_calls())
  end)

  it("已开启攀爬门控的 AI 蛋仔遭遇眩晕、阵亡、复活重刷或退场移除时立即强制复位为 false", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 1092 })
    local rt = Runtime.new(host, { aiEnabled = true })
    rt:set_ai_target_population(0)

    rt:on_player_join("caster", "Caster")
    host:set_player_position("caster", 0.0, 0.0, -33.0)
    local caster = rt:get_player("caster")
    caster.protectedEnd = 0.0

    local bot = rt:spawn_bot({ x = 0.0, y = 0.0, z = -30.0 })
    bot.protectedEnd = 0.0
    bot.invulnerableEnd = 0.0
    local bChar = host:get_character(bot.userId)
    local ports = rt.botManager.ports

    -- 1. 眩晕强制复位且眩晕期拒绝滚动
    assert.is_true(ports.set_climb_enabled(bot.userId, true))
    assert.is_true(bChar.controller.climbEnabled)
    Stats.apply_held_item(caster, Config.HELD_ITEM.FLASHBANG)
    local stunRes = rt:on_intent("caster", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(stunRes.used)
    assert.is_false(bChar.controller.climbEnabled)
    assert.is_false(bChar.controller.states.Climbing)
    assert.is_false(ports.roll_player(bot.userId))

    -- 等待眩晕结束
    step_sim_ticks(host, rt, math.ceil(Config.FLASHBANG_DURATION / Config.FIXED_DT) + 5)

    -- 2. 阵亡强制复位
    assert.is_true(ports.set_climb_enabled(bot.userId, true))
    assert.is_true(bChar.controller.climbEnabled)
    bot.blades = { 0, 0 }
    bot.health = 1
    bot.protectedEnd = 0.0
    bot.invulnerableEnd = 0.0
    caster.protectedEnd = 0.0
    Stats.refill_blades(caster)
    for _ = 1, 95 do
      host:set_player_position("caster", 0.0, 0.0, -32.0)
      host:set_player_position(bot.userId, 0.0, 0.0, -30.5)
      step_sim_ticks(host, rt, 1)
      if bot.state == Config.PLAYER_STATE.DEAD then
        break
      end
    end
    assert.are.equal(Config.PLAYER_STATE.DEAD, bot.state)
    assert.is_false(bChar.controller.climbEnabled)
    assert.is_false(bChar.controller.states.Climbing)
    assert.is_false(ports.roll_player(bot.userId))

    -- 3. 复活重刷强制保持/复位为 false
    bChar.controller.climbEnabled = true
    bChar.controller.states.Climbing = true
    local respRes = rt:respawn_player(bot.userId, Config.RESPAWN_MODE.AUTO, host.now())
    assert.is_true(respRes.respawned)
    assert.is_false(bChar.controller.climbEnabled)
    assert.is_false(bChar.controller.states.Climbing)

    -- 4. 退场移除前强制复位为 false
    assert.is_true(ports.set_climb_enabled(bot.userId, true))
    assert.is_true(bChar.controller.climbEnabled)
    assert.is_true(rt:remove_bot(bot.userId, "retire"))
    local destroyed = host:get_destroyed_history()
    assert.are.equal(bot.userId, destroyed[#destroyed].userId)
    assert.is_false(destroyed[#destroyed].climbEnabledBeforeDestroy)
  end)

  it("FakeHost 三维运动物理支持 7 处宽坡双向连续升降与高台浮岛越界重力下落", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 1093 })
    local dt = Config.FIXED_DT
    local botUid = "bot_phys_ramp"
    host.create_bot_unit(botUid, "RampBot", -30.0, 0.0, 54.0)
    host.configure_character(botUid)

    -- 1. 沿西南一层宽坡 ramp_sw_east 上行 (0.0 -> 3.6) 与下行 (3.6 -> 0.0)
    host.move_player(botUid, -1.0, 0.0)
    local sawMidRampL1 = false
    for _ = 1, 80 do
      host:advance(dt)
      host.step_physics(dt)
      local x, y = host.get_player_position(botUid)
      if y > 0.6 and y < 3.0 then
        sawMidRampL1 = true
      end
      if x <= -42.0 then
        break
      end
    end
    local x1, y1 = host.get_player_position(botUid)
    assert.is_true(sawMidRampL1)
    assert.is_true(x1 <= -42.0)
    assert.is_near(SpatialTopology.L1_Y, y1, 1e-3)

    host.move_player(botUid, 1.0, 0.0)
    for _ = 1, 90 do
      host:advance(dt)
      host.step_physics(dt)
      local x = host.get_player_position(botUid)
      if x >= -30.0 then
        break
      end
    end
    local _, yBack0 = host.get_player_position(botUid)
    assert.is_near(SpatialTopology.L0_Y, yBack0, 1e-3)

    -- 2. 沿二层东侧斜桥 ramp_l2_east 上行 (3.6 -> 7.2) 与下行 (7.2 -> 3.6)
    host:set_player_position(botUid, 19.2, SpatialTopology.L1_Y, 0.0)
    host.move_player(botUid, -1.0, 0.0)
    local sawMidRampL2 = false
    for _ = 1, 90 do
      host:advance(dt)
      host.step_physics(dt)
      local x, y = host.get_player_position(botUid)
      if y > 4.2 and y < 6.6 then
        sawMidRampL2 = true
      end
      if x <= 5.8 then
        break
      end
    end
    local x2, y2 = host.get_player_position(botUid)
    assert.is_true(sawMidRampL2)
    assert.is_true(x2 <= 5.8)
    assert.is_near(SpatialTopology.L2_Y, y2, 1e-3)

    host.move_player(botUid, 1.0, 0.0)
    for _ = 1, 90 do
      host:advance(dt)
      host.step_physics(dt)
      local x = host.get_player_position(botUid)
      if x >= 19.2 then
        break
      end
    end
    local _, yBack1 = host.get_player_position(botUid)
    assert.is_near(SpatialTopology.L1_Y, yBack1, 1e-3)

    -- 3. 从西南东岛无跳跃走入 4.5m 断隙触发重力连续下落至 L0
    host:set_player_position(botUid, -44.5, SpatialTopology.L1_Y, 54.0)
    host.move_player(botUid, -1.0, 0.0)
    local sawFalling = false
    for _ = 1, 45 do
      host:advance(dt)
      host.step_physics(dt)
      local x, y = host.get_player_position(botUid)
      if x < -46.5 and y > 0.3 and y < 3.3 then
        sawFalling = true
      end
    end
    local xf, yf = host.get_player_position(botUid)
    assert.is_true(sawFalling)
    assert.is_true(xf < -46.5)
    assert.is_near(SpatialTopology.L0_Y, yf, 1e-3)
  end)

  it("FakeHost 三维运动物理支持攀爬门控 4.5m/s 两段式抬升、关闭阻挡、半途断门控滑落及跳跃+滚动跨 4.5m 窄断隙", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 1094 })
    local dt = Config.FIXED_DT
    local botUid = "bot_phys_climb"
    host.create_bot_unit(botUid, "ClimbBot", 0.0, 0.0, -29.9)
    host.configure_character(botUid)

    -- 1. 攀爬门控关闭时撞向 climb_main_n 被外壁阻挡且高度不抬升
    host.move_player(botUid, 0.0, 1.0)
    for _ = 1, 30 do
      host:advance(dt)
      host.step_physics(dt)
    end
    local _, yBlocked, zBlocked = host.get_player_position(botUid)
    assert.is_near(0.0, yBlocked, 1e-3)
    assert.is_true(zBlocked <= -29.0 + 1e-3)

    -- 2. 开启攀爬门控后按 4.5m/s 完成两段式攀爬登上主区北侧 L1 高台 (3.6m)
    assert.is_true(host.set_climb_enabled(botUid, true))
    local sawStepLedge = false
    for _ = 1, 80 do
      host:advance(dt)
      host.step_physics(dt)
      local _, y, z = host.get_player_position(botUid)
      if math.abs(y - 1.8) < 0.2 and z > -29.0 and z < -26.0 then
        sawStepLedge = true
      end
      if z >= -24.8 and math.abs(y - SpatialTopology.L1_Y) < 1e-3 then
        break
      end
    end
    local _, yTop1, zTop1 = host.get_player_position(botUid)
    assert.is_true(sawStepLedge)
    assert.is_near(SpatialTopology.L1_Y, yTop1, 1e-3)
    assert.is_true(zTop1 >= -25.5)

    -- 3. 二层攀爬墙 climb_l2_n 半途关闭门控立即中断抬升并滑落回 L1 连廊，重开后登顶 L2 (7.2m)
    host:set_player_position(botUid, 0.0, SpatialTopology.L1_Y, -10.9)
    assert.is_true(host.set_climb_enabled(botUid, true))
    host.move_player(botUid, 0.0, 1.0)
    for _ = 1, 12 do
      host:advance(dt)
      host.step_physics(dt)
      local _, y = host.get_player_position(botUid)
      if y >= 4.5 then
        break
      end
    end
    local _, yMidClimb = host.get_player_position(botUid)
    assert.is_true(yMidClimb >= 4.4 and yMidClimb < 5.3)
    assert.is_false(host.set_climb_enabled(botUid, false))
    host.move_player(botUid, 0.0, 0.0)
    for _ = 1, 25 do
      host:advance(dt)
      host.step_physics(dt)
    end
    local _, ySlid = host.get_player_position(botUid)
    assert.is_near(SpatialTopology.L1_Y, ySlid, 1e-3)

    assert.is_true(host.set_climb_enabled(botUid, true))
    host.move_player(botUid, 0.0, 1.0)
    for _ = 1, 80 do
      host:advance(dt)
      host.step_physics(dt)
      local _, y, z = host.get_player_position(botUid)
      if z >= -5.8 and math.abs(y - SpatialTopology.L2_Y) < 1e-3 then
        break
      end
    end
    local _, yTop2, zTop2 = host.get_player_position(botUid)
    assert.is_near(SpatialTopology.L2_Y, yTop2, 1e-3)
    assert.is_true(zTop2 >= -6.5)

    -- 3b. 二层西跳板 climb_l2_west：仅在正面有效支撑宽度 [-21, -18] 内按 4.5m/s 抬升，天井悬空段 (-18, -16] 不起爬
    host:set_player_position(botUid, -16.8, SpatialTopology.L1_Y, -8.5)
    host.move_player(botUid, 0.0, 1.0)
    for _ = 1, 10 do
      host:advance(dt)
      host.step_physics(dt)
    end
    local _, yOverVoid = host.get_player_position(botUid)
    assert.is_true(yOverVoid < SpatialTopology.L1_Y)

    host:set_player_position(botUid, -19.5, SpatialTopology.L1_Y, -8.9)
    host.move_player(botUid, 0.0, 1.0)
    for _ = 1, 80 do
      host:advance(dt)
      host.step_physics(dt)
      local _, y, z = host.get_player_position(botUid)
      if z >= -3.8 and math.abs(y - SpatialTopology.L2_Y) < 1e-3 then
        break
      end
    end
    local _, yWestTop = host.get_player_position(botUid)
    assert.is_near(SpatialTopology.L2_Y, yWestTop, 1e-3)

    -- 4. 跳跃 + 滚动成功飞跃西南 4.5m 窄断隙 (-46.5 -> -51.0)，面对 8.0m 宽断隙 (-53.0 -> -61.0) 则坠落至 L0
    assert.is_false(host.set_climb_enabled(botUid, false))
    host:set_player_position(botUid, -46.2, SpatialTopology.L1_Y, 54.0)
    host.move_player(botUid, -1.0, 0.0)
    host.jump_player(botUid)
    assert.is_true(host.roll_player(botUid))
    for _ = 1, 30 do
      host:advance(dt)
      host.step_physics(dt)
      local x = host.get_player_position(botUid)
      if x <= -52.5 then
        host.move_player(botUid, 0.0, 0.0)
      end
    end
    local xNarrow, yNarrow = host.get_player_position(botUid)
    assert.is_true(xNarrow <= -51.0 and xNarrow >= -57.0)
    assert.is_near(SpatialTopology.L1_Y, yNarrow, 1e-3)

    host:set_player_position(botUid, -52.7, SpatialTopology.L1_Y, 44.0)
    host.move_player(botUid, -1.0, 0.0)
    host.jump_player(botUid)
    assert.is_true(host.roll_player(botUid))
    for _ = 1, 45 do
      host:advance(dt)
      host.step_physics(dt)
    end
    local xWide, yWide = host.get_player_position(botUid)
    assert.is_true(xWide < -53.0)
    assert.is_near(SpatialTopology.L0_Y, yWide, 1e-3)
  end)
end)
