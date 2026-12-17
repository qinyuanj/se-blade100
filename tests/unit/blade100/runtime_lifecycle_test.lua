local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

describe("blade100 runtime lifecycle & spawn (R-040, R-041)", function()
  it("玩家入房空降落点始终位于 [-185, 185]^2 安全区内", function()
    local host = FakeHost.new({
      rand_seq = { 0.0, 0.999999 },
    })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    local x, y, z = host.ports.world.get_player_position("p1")

    assert.is_true(x >= -185.0 and x <= 185.0)
    assert.is_true(z >= -185.0 and z <= 185.0)
    assert.is_true(y >= 0)
  end)

  it("防贴脸空降在已有存活玩家时始终与最近敌方保持 >= SPAWN_SAFE_MIN_DIST", function()
    local host = FakeHost.new({ seed = 4101 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    local x1, _, z1 = host.ports.world.get_player_position("p1")
    rt:on_player_join("p2", "Bob")

    local x2, _, z2 = host.ports.world.get_player_position("p2")
    assert.is_true(Geometry.xz_distance(x1, z1, x2, z2) >= Config.SPAWN_SAFE_MIN_DIST - 1e-6)
  end)

  it("出生保留跳跃、攀爬与默认滚动（仅禁抓举/前扑），眩晕期动态禁用 EggyRoll 且结束后恢复", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 7 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    local char = host:get_character("p1")

    assert.is_true(char.controller.climbEnabled)
    assert.is_false(char.controller.liftedEnabled)
    assert.is_false(char.controller.states.EggyLiftStart)
    assert.is_true(char.controller.states.Climbing)
    assert.is_false(char.controller.states.EggyRush)
    assert.is_true(char.controller.states.EggyRoll)
    assert.is_true(char.controller.states.Jumping)

    assert.are.equal(Config.BASE_MAX_HEALTH, char.controller.health)
    assert.are.equal(Config.BASE_MAX_HEALTH, char.controller.maxHealth)
    assert.is_near(6.0, char.controller.walkSpeed, 1e-9)
    assert.are.equal("protected", char.fresnel.mode)
    assert.is_true(char.fresnel.intensity > 0)

    assert.are.equal("Alive", char.attrs.B_State)
    assert.are.equal(Config.BASE_BLADE_COUNT, char.attrs.B_Count)
    assert.are.equal(1, char.attrs.B_Level)
    assert.is_near(Config.BASE_BLADE_LENGTH, char.attrs.B_Len, 1e-9)
    assert.is_near(math.rad(Config.BASE_BLADE_SPEED_DEG), char.attrs.B_Omega, 1e-9)
    assert.are.equal(3, char.attrs.B_Mask)
    assert.is_near(15.0, char.attrs.B_ProtectedEnd, 1e-9)
    assert.are.equal(0.0, char.attrs.B_InvulnerableEnd)

    local p1 = rt:get_player("p1")
    p1.protectedEnd = 0
    p1.invulnerableEnd = 0
    p1.stunEnd = 13.0
    rt:sync_player(p1, host.ports.clock.now())
    assert.is_false(char.controller.states.Jumping)
    assert.is_false(char.controller.states.EggyRoll)

    host:tick_frames(rt, 95, 1 / 30)
    assert.is_true(char.controller.states.Jumping)
    assert.is_true(char.controller.states.EggyRoll)
  end)

  it("30Hz 步进 5s 后出生保护自动过期并关闭保护菲涅尔", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 9 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    host:tick_frames(rt, 149, 1 / 30)
    local char = host:get_character("p1")
    assert.are.equal("protected", char.fresnel.mode)
    assert.is_true(char.fresnel.intensity > 0)

    host:advance(1 / 30)
    rt:on_step(1 / 30)
    assert.are.equal("none", char.fresnel.mode)
    assert.are.equal(0, char.fresnel.intensity)
    assert.are.equal(0.0, char.attrs.B_ProtectedEnd)
    assert.are.equal(0.0, char.attrs.B_InvulnerableEnd)
  end)

  it("30Hz 主循环单帧最多追 2 步且不重放溢出债务", function()
    local host = FakeHost.new({ start_time = 0.0 })
    local rt = Runtime.new(host.ports)

    host:step(rt, 1.0)
    assert.are.equal(2, rt:get_tick())

    host:step(rt, 0.001)
    assert.are.equal(2, rt:get_tick())
  end)

  it("Alive 离房或掉线立即销毁角色并清理会话且不计入任何人的击杀数 (R-053)", function()
    local host = FakeHost.new({ start_time = 2.0, seed = 11 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")
    assert.are.equal(2, rt:get_player_count())

    rt:on_player_leave("p1")
    assert.is_nil(host:get_character("p1"))
    assert.is_nil(rt:get_player("p1"))
    assert.are.equal(1, rt:get_player_count())
    assert.are.equal(0, rt:get_player("p2").killCount)

    local destroyed = host:get_destroyed_history()
    assert.are.equal(1, #destroyed)
    assert.are.equal("p1", destroyed[1].userId)

    rt:on_player_leave("p1")
    assert.are.equal(1, #host:get_destroyed_history())
  end)

  it("Runtime 与全部服务端协作层严格仅经五领域分组子端口访问宿主，且 FakeHost 控制句柄与纯端口表彻底分离 (#140/#142)", function()
    local fake = FakeHost.new({ start_time = 5.0, seed = 140 })
    assert.is_nil(getmetatable(fake.ports))
    assert.is_nil(getmetatable(fake))
    assert.is_nil(fake.now)
    assert.is_nil(fake.ports.now)
    assert.has_error(function()
      Runtime.new(fake)
    end)

    local strictGroupedHost = setmetatable({
      clock = fake.ports.clock,
      world = fake.ports.world,
      net = fake.ports.net,
      storage = fake.ports.storage,
      platform = fake.ports.platform,
    }, {
      __index = function(_, key)
        error("Runtime/协作层禁止访问顶层扁平宿主键: " .. tostring(key))
      end,
    })

    local rt = Runtime.new(strictGroupedHost, { aiEnabled = true, targetPopulation = 4 })
    rt:on_player_join("u1", "Alice")
    rt:on_player_join("u2", "Bob")

    -- 覆盖 GM 沙盒端口（假人、冰块、属性、榜单）、AI 蛋仔步进、道具使用、商城购买、离场与关服刷盘
    local gmIce = rt:on_gm_command("u1", { action = "spawn_ice", kind = "rare" }, true)
    assert.is_true(gmIce.ok)
    local gmDummy = rt:on_gm_command("u1", { action = "spawn_dummy", preset = "normal" }, true)
    assert.is_true(gmDummy.ok)
    local gmItem = rt:on_gm_command("u1", { action = "give_held_item", itemId = Config.HELD_ITEM.TELEPORT }, true)
    assert.is_true(gmItem.ok)

    local useRes = rt:on_intent("u1", { kind = Config.INTENT_KIND.USE_HELD_ITEM, dir = { x = 1, z = 0 } })
    assert.is_true(useRes.used)

    local buyRes = rt:on_purchase_completed("u1", Config.GOODS_ID.PERM_LV, 1, "tx_strict_1")
    assert.is_true(buyRes.ok)

    fake:tick_frames(rt, 95, 1 / 30)
    assert.is_true(rt:get_tick() >= 95)

    local resetRes = rt:on_gm_command("u1", { action = "reset_sandbox" }, true)
    assert.is_true(resetRes.ok)
    rt:on_player_leave("u2")
    local closeRes = rt:on_close()
    assert.is_not_nil(closeRes.economy)
    assert.are.equal(1, closeRes.economy.savedCount)
  end)
end)
