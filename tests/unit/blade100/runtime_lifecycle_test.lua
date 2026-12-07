local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.blade100.runtime")

local function rand_for_coord(val)
  return (val + 185.0) / 370.0
end

describe("blade100 runtime lifecycle & spawn (R-040, R-041)", function()
  it("玩家入房空降落点始终位于 [-185, 185]^2 安全区内", function()
    local host = FakeHost.new({
      rand_seq = { 0.0, 0.999999 },
    })
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Alice")
    local x, y, z = host.get_player_position("p1")

    assert.is_true(x >= -185.0 and x <= 185.0)
    assert.is_true(z >= -185.0 and z <= 185.0)
    assert.is_true(y >= 0)
  end)

  it("防贴脸空降首次采样即 >= 15m 时提前返回", function()
    -- p1 落在 (0, 0)；为 p2 准备样本1 = (20, 0) [距20m >= 15m]，样本2 = (100, 0) [更远但应已提前返回]
    local host = FakeHost.new({
      rand_seq = {
        rand_for_coord(0), rand_for_coord(0),
        rand_for_coord(20), rand_for_coord(0),
        rand_for_coord(100), rand_for_coord(0),
      },
    })
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")

    local x2, _, z2 = host.get_player_position("p2")
    assert.is_near(20.0, x2, 1e-6)
    assert.is_near(0.0, z2, 1e-6)
  end)

  it("首次采样 < 15m 时在 10 次采样中选取距最近存活敌方最远的点", function()
    -- p1 落在 (0, 0)；p2 采样1 = (5, 0)，采样2..10 中最远为第 7 次 (14, 0)
    local seq = {
      rand_for_coord(0), rand_for_coord(0),
      rand_for_coord(5), rand_for_coord(0),
      rand_for_coord(3), rand_for_coord(0),
      rand_for_coord(-8), rand_for_coord(0),
      rand_for_coord(6), rand_for_coord(0),
      rand_for_coord(4), rand_for_coord(0),
      rand_for_coord(9), rand_for_coord(0),
      rand_for_coord(14), rand_for_coord(0),
      rand_for_coord(-10), rand_for_coord(0),
      rand_for_coord(2), rand_for_coord(0),
      rand_for_coord(-12), rand_for_coord(0),
    }
    local host = FakeHost.new({ rand_seq = seq })
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("p2", "Bob")

    local x2, _, z2 = host.get_player_position("p2")
    assert.is_near(14.0, x2, 1e-6)
    assert.is_near(0.0, z2, 1e-6)
  end)

  it("出生保留跳跃与默认滚动（仅禁抓举/攀爬/前扑），眩晕期动态禁用 EggyRoll 且结束后恢复", function()
    local host = FakeHost.new({ start_time = 10.0, seed = 7 })
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Alice")
    local char = host:get_character("p1")

    assert.is_false(char.controller.climbEnabled)
    assert.is_false(char.controller.liftedEnabled)
    assert.is_false(char.controller.states.EggyLiftStart)
    assert.is_false(char.controller.states.Climbing)
    assert.is_false(char.controller.states.EggyRush)
    assert.is_true(char.controller.states.EggyRoll)
    assert.is_true(char.controller.states.Jumping)

    assert.are.equal(100, char.controller.health)
    assert.are.equal(100, char.controller.maxHealth)
    assert.is_near(6.0, char.controller.walkSpeed, 1e-9)
    assert.are.equal("shield", char.fresnel.mode)
    assert.is_true(char.fresnel.intensity > 0)

    assert.are.equal("Alive", char.attrs.B_State)
    assert.are.equal(3, char.attrs.B_Count)
    assert.are.equal(1, char.attrs.B_Level)
    assert.is_near(3.0, char.attrs.B_Len, 1e-9)
    assert.is_near(math.rad(90), char.attrs.B_Omega, 1e-9)
    assert.are.equal(7, char.attrs.B_Mask)
    assert.is_near(15.0, char.attrs.B_ShieldEnd, 1e-9)

    -- 进入眩晕态：禁用跳跃与 EggyRoll；眩晕结束恢复 EggyRoll
    local p1 = rt:get_player("p1")
    p1.shieldEnd = 0
    p1.stunEnd = 13.0
    rt:_sync_player(p1, host.now())
    assert.is_false(char.controller.states.Jumping)
    assert.is_false(char.controller.states.EggyRoll)

    host:tick_frames(rt, 95, 1 / 30)
    assert.is_true(char.controller.states.Jumping)
    assert.is_true(char.controller.states.EggyRoll)
  end)

  it("30Hz 步进 5s 后无敌保护罩自动过期并关闭金光菲涅尔", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 9 })
    local rt = Runtime.new(host)

    rt:on_player_join("p1", "Alice")
    host:tick_frames(rt, 149, 1 / 30)
    local char = host:get_character("p1")
    assert.are.equal("shield", char.fresnel.mode)
    assert.is_true(char.fresnel.intensity > 0)

    host:advance(1 / 30)
    rt:on_step(1 / 30)
    assert.are.equal("none", char.fresnel.mode)
    assert.are.equal(0, char.fresnel.intensity)
    assert.are.equal(0.0, char.attrs.B_ShieldEnd)
  end)

  it("30Hz 主循环单帧最多追 2 步且不重放溢出债务", function()
    local host = FakeHost.new({ start_time = 0.0 })
    local rt = Runtime.new(host)

    host:step(rt, 1.0)
    assert.are.equal(2, rt:get_tick())

    host:step(rt, 0.001)
    assert.are.equal(2, rt:get_tick())
  end)

  it("Alive 离房或掉线立即销毁角色并清理会话且不计入任何人的击杀数 (R-053)", function()
    local host = FakeHost.new({ start_time = 2.0, seed = 11 })
    local rt = Runtime.new(host)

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

    -- 重复触发（例如 LoseClient 后紧接 PlayerRemoving）应幂等安全
    rt:on_player_leave("p1")
    assert.are.equal(1, #host:get_destroyed_history())
  end)
end)
