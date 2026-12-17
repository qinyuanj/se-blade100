local spoke = require("common.packages.spoke.api")
local SeHostTestEnv = require("tests.support.se_host_test_env")

local function make_char(label)
  return SeHostTestEnv.make_char({ label = label })
end

local function make_se_env()
  return SeHostTestEnv.create({ startTime = 100.0, isStudio = true })
end

describe("se_host spoke lifecycle & isolation", function()
  it("玩家反复进出、同账号快速重进、角色重建与 LoseClient/PlayerRemoving 乱序竞态均安全且连接归零", function()
    local _, d = make_se_env()
    local started = d.start_host()
    assert.is_nil(started.tree.fault)
    assert.is_nil(started.host._trackedPlayers)
    assert.is_nil(started.host._trackedChars)

    local leaveCount = 0
    local origLeave = started.runtime.on_player_leave
    started.runtime.on_player_leave = function(self, uid)
      leaveCount = leaveCount + 1
      return origLeave(self, uid)
    end

    local p1Old = d.make_player("u1", "P1_old", make_char("old"))
    d.set_online(p1Old)
    d.playerAdded:Fire(p1Old)
    assert.is_not_nil(started.runtime:get_player_snapshot("u1"))
    assert.are.equal(1, p1Old.CharacterAdded:count())
    assert.are.equal(1, p1Old.LoseClient:count())

    p1Old.LoseClient:Fire()
    assert.are.equal(1, leaveCount)
    assert.is_nil(started.runtime:get_player_snapshot("u1"))
    assert.are.equal(0, p1Old.CharacterAdded:count())
    assert.are.equal(0, p1Old.LoseClient:count())

    local newChar = make_char("new")
    local p1New = d.make_player("u1", "P1_new", newChar)
    d.set_online(p1New)
    d.playerAdded:Fire(p1New)
    assert.is_not_nil(started.runtime:get_player_snapshot("u1"))
    assert.is_false(newChar.Controller.LiftedEnabled)
    newChar.pos = { x = 11.0, y = 2.0, z = 22.0 }
    local nx1, ny1, nz1 = started.host.world.get_player_xyz("u1")
    assert.are.equal(11.0, nx1)
    assert.are.equal(2.0, ny1)
    assert.are.equal(22.0, nz1)

    local ghostChar = make_char("ghost")
    p1Old.CharacterAdded:Fire(ghostChar)
    d.playerRemoving:Fire(p1Old)
    assert.is_not_nil(started.runtime:get_player_snapshot("u1"))
    assert.is_true(ghostChar.Controller.LiftedEnabled)
    assert.is_false(newChar.destroyed == true)
    local nx2, _, nz2 = started.host.world.get_player_xyz("u1")
    assert.are.equal(11.0, nx2)
    assert.are.equal(22.0, nz2)
    assert.are.equal(1, leaveCount)

    local respawnChar = make_char("respawned")
    respawnChar.pos = { x = 33.0, y = 2.0, z = 44.0 }
    p1New.Character = respawnChar
    p1New.CharacterAdded:Fire(respawnChar)
    assert.is_false(respawnChar.Controller.LiftedEnabled)
    local rx, _, rz = started.host.world.get_player_xyz("u1")
    assert.are.equal(33.0, rx)
    assert.are.equal(44.0, rz)
    assert.is_not_nil(started.runtime:get_player_snapshot("u1"))

    local leavesBefore = leaveCount
    p1New.LoseClient:Fire()
    d.playerRemoving:Fire(p1New)
    assert.are.equal(leavesBefore + 1, leaveCount)
    assert.are.equal(0, p1New.CharacterAdded:count())
    assert.are.equal(0, p1New.LoseClient:count())

    local p2 = d.make_player(200, "P2", make_char("p2"))
    d.set_online(p2)
    d.playerAdded:Fire(p2)
    local leavesBefore2 = leaveCount
    d.playerRemoving:Fire(p2)
    p2.LoseClient:Fire()
    assert.are.equal(leavesBefore2 + 1, leaveCount)
    assert.are.equal(0, p2.CharacterAdded:count())
    assert.are.equal(0, p2.LoseClient:count())

    local hbBase = d.heartbeat:count()
    local p3 = d.make_player("u3", "P3", false)
    d.set_online(p3)
    d.playerAdded:Fire(p3)
    assert.is_nil(started.runtime:get_player_snapshot("u3"))
    assert.are.equal(hbBase + 1, d.heartbeat:count())

    p3.Character = make_char("delayed_p3")
    d.tick(1 / 30)
    assert.is_not_nil(started.runtime:get_player_snapshot("u3"))
    assert.are.equal(hbBase, d.heartbeat:count())

    for i = 1, 10 do
      local p = d.make_player("churn_" .. i, "Churn" .. i, make_char("c" .. i))
      d.set_online(p)
      d.playerAdded:Fire(p)
      d.playerRemoving:Fire(p)
      assert.are.equal(0, p.CharacterAdded:count())
      assert.are.equal(0, p.LoseClient:count())
    end

    started.stop()
    started.stop()
    assert.are.equal(0, p3.CharacterAdded:count())
    assert.are.equal(0, p3.LoseClient:count())
    assert.are.equal(0, d.playerAdded:count())
    assert.are.equal(0, d.playerRemoving:count())
    assert.are.equal(0, d.heartbeat:count())
    assert.are.equal(0, d.purchaseCompleted:count())
    for _, ev in pairs(d.remoteEvents) do
      assert.are.equal(0, ev.OnServerEvent:count())
    end
  end)

  it("回调重入安全：on_player_join 内重入触发 LoseClient 时安全清理且不崩溃", function()
    local _, d = make_se_env()
    local started = d.start_host()

    local origJoin = started.runtime.on_player_join
    local pReenter = d.make_player("u_reenter", "Reenter", make_char("r1"))
    d.set_online(pReenter)

    started.runtime.on_player_join = function(self, uid, name)
      origJoin(self, uid, name)
      if uid == "u_reenter" then
        pReenter.LoseClient:Fire()
      end
    end

    d.playerAdded:Fire(pReenter)
    assert.is_nil(started.runtime:get_player_snapshot("u_reenter"))
    assert.are.equal(0, pReenter.CharacterAdded:count())
    assert.are.equal(0, pReenter.LoseClient:count())
    assert.is_nil(started.tree.fault)

    started.stop()
  end)

  it("同 player 对象重复触发 PlayerAdded（如 GetPlayers 与 PlayerAdded 竞态）保持幂等，不误踢也不销毁角色", function()
    local env, d = make_se_env()
    local p1 = d.make_player("u_dup", "DupPlayer", make_char("dup_c1"))
    d.set_online(p1)
    local Players = env.game:GetService("Players")
    local origGetPlayers = Players.GetPlayers
    Players.GetPlayers = function()
      return { p1 }
    end

    local started = d.start_host()
    Players.GetPlayers = origGetPlayers
    assert.is_not_nil(started.runtime:get_player_snapshot("u_dup"))
    assert.is_false(p1.Character.destroyed == true)

    local leaveCount = 0
    local origLeave = started.runtime.on_player_leave
    started.runtime.on_player_leave = function(self, uid)
      leaveCount = leaveCount + 1
      return origLeave(self, uid)
    end

    d.playerAdded:Fire(p1)
    assert.are.equal(0, leaveCount, "同一 player 对象重复 PlayerAdded 不得触发离场")
    assert.is_not_nil(started.runtime:get_player_snapshot("u_dup"))
    assert.is_not_nil(p1.Character)
    assert.is_false(p1.Character.destroyed == true)
    assert.are.equal(1, p1.CharacterAdded:count())
    assert.are.equal(1, p1.LoseClient:count())

    started.stop()
  end)

  it("on_player_join 内重入触发 LoseClient 并同帧接管新 player 会话时，旧会话清理不得误踢新会话", function()
    local _, d = make_se_env()
    local started = d.start_host()

    local oldSwapChar = make_char("old_c")
    local newSwapChar = make_char("new_c")
    local pOld = d.make_player("u_swap", "Old", oldSwapChar)
    local pNew = d.make_player("u_swap", "New", newSwapChar)
    d.set_online(pOld)

    local origJoin = started.runtime.on_player_join
    local swapped = false
    started.runtime.on_player_join = function(self, uid, name)
      origJoin(self, uid, name)
      if uid == "u_swap" and not swapped then
        swapped = true
        pOld.LoseClient:Fire()
        d.set_online(pNew)
        d.playerAdded:Fire(pNew)
      end
    end

    d.playerAdded:Fire(pOld)
    assert.is_not_nil(started.runtime:get_player_snapshot("u_swap"), "新 player 会话应保持在线")
    assert.is_true(oldSwapChar.destroyed == true)
    assert.is_false(newSwapChar.destroyed == true)
    assert.is_false(newSwapChar.Controller.LiftedEnabled)
    newSwapChar.pos = { x = 55.0, y = 2.0, z = 66.0 }
    local sx, _, sz = started.host.world.get_player_xyz("u_swap")
    assert.are.equal(55.0, sx)
    assert.are.equal(66.0, sz)
    assert.are.equal(0, pOld.CharacterAdded:count())
    assert.are.equal(0, pOld.LoseClient:count())
    assert.are.equal(1, pNew.CharacterAdded:count())
    assert.are.equal(1, pNew.LoseClient:count())
    assert.is_nil(started.tree.fault)

    started.stop()
  end)

  it("tree.fault 故障隔离：独立 SpokeTree 故障不会中断 SeHostTree 主树运行", function()
    local _, d = make_se_env()
    local silentLogger = { log = function() end, error = function() end }
    local started = d.start_host({ logger = silentLogger })

    local triggerState = spoke.State.new("faultProbe", 0)
    local faultTree = spoke.SpokeTree.spawn("FaultyProbeTree", spoke.Effect.new("FaultProbe", function(s)
      local v = s:d(triggerState)
      if v == 1 then
        error("simulated observer fault")
      end
    end), { logger = silentLogger })

    triggerState:set(1)
    assert.is_not_nil(faultTree.fault)
    assert.is_nil(started.tree.fault)

    local p = d.make_player("u_after_fault", "Alive", make_char("alive"))
    d.set_online(p)
    d.playerAdded:Fire(p)
    assert.is_not_nil(started.runtime:get_player_snapshot("u_after_fault"))

    faultTree:dispose()
    started.stop()
  end)

  it("on_char_ready 使用本地 O(1) 会话表判存在性，不调用 runtime:get_player_snapshot()", function()
    local _, d = make_se_env()
    local started = d.start_host()

    local snapCalls = 0
    local origSnap = started.runtime.get_player_snapshot
    started.runtime.get_player_snapshot = function(selfRt, uid)
      snapCalls = snapCalls + 1
      return origSnap(selfRt, uid)
    end

    local joinCount = 0
    local origJoin = started.runtime.on_player_join
    started.runtime.on_player_join = function(selfRt, uid, name)
      joinCount = joinCount + 1
      return origJoin(selfRt, uid, name)
    end

    local c1 = make_char("c1")
    local p1 = d.make_player("u_fast_check", "Fast", c1)
    d.set_online(p1)
    d.playerAdded:Fire(p1)

    assert.are.equal(1, joinCount)
    assert.are.equal(0, snapCalls)
    assert.is_false(c1.Controller.LiftedEnabled)

    -- 同一玩家角色重建：应直接配置新角色而非重复 on_player_join，且不构造快照
    local c2 = make_char("c2")
    p1.Character = c2
    p1.CharacterAdded:Fire(c2)
    assert.are.equal(1, joinCount)
    assert.are.equal(0, snapCalls)
    assert.is_false(c2.Controller.LiftedEnabled)

    -- 离场后重新加入：应再次触发 on_player_join
    d.playerRemoving:Fire(p1)
    local c3 = make_char("c3")
    local p2 = d.make_player("u_fast_check", "Fast2", c3)
    d.set_online(p2)
    d.playerAdded:Fire(p2)
    assert.are.equal(2, joinCount)
    assert.are.equal(0, snapCalls)

    started.stop()
  end)
end)
