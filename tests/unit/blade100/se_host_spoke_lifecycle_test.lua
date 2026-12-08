-- SeHost Spoke 生命周期、竞态、重入、清理归零与故障隔离专项测试
local SeHost = require("server.blade100.se_host")
local spoke = require("common.packages.spoke.api")

local function make_countable_signal()
  local listeners = {}
  local sig = {}
  function sig:Connect(fn)
    local entry = { fn = fn, active = true }
    listeners[#listeners + 1] = entry
    return {
      Disconnect = function()
        entry.active = false
      end,
    }
  end
  function sig:Fire(...)
    local snap = {}
    for i = 1, #listeners do
      snap[i] = listeners[i]
    end
    for i = 1, #snap do
      if snap[i].active then
        snap[i].fn(...)
      end
    end
  end
  function sig:count()
    local c = 0
    for i = 1, #listeners do
      if listeners[i].active then
        c = c + 1
      end
    end
    return c
  end
  return sig
end

local function make_vec3(x, y, z)
  return { x = x or 0, y = y or 0, z = z or 0 }
end

local function make_char(label)
  return {
    _label = label,
    pos = make_vec3(0, 2, 0),
    yaw = 0,
    Visible = true,
    Controller = {
      Health = 0,
      MaxHealth = 0,
      WalkSpeed = 0,
      SetStateEnabled = function() end,
    },
    GetPosition = function(self) return self.pos end,
    GetYaw = function(self) return self.yaw end,
    SetPosition = function(self, v) self.pos = v end,
    SetAttribute = function() end,
    EnableFresnelEffect = function() end,
    Destroy = function(self) self.destroyed = true end,
  }
end

local function make_se_env()
  local serverTime = 100.0
  local playerAdded = make_countable_signal()
  local playerRemoving = make_countable_signal()
  local heartbeat = make_countable_signal()
  local purchaseCompleted = make_countable_signal()
  local remoteEvents = {}
  local playerMap = {}
  local playerList = {}

  local Players = {
    PlayerAdded = playerAdded,
    PlayerRemoving = playerRemoving,
    GetPlayers = function() return playerList end,
    GetPlayerByUserId = function(_, uid) return playerMap[uid] end,
  }
  local RunService = {
    Heartbeat = heartbeat,
    IsStudio = function() return true end,
  }
  local World = {
    GetServerTime = function() return serverTime end,
    CreateUnit = function(_, unitType, props)
      return {
        unitType = unitType,
        props = props or {},
        attrs = {},
        SetAttribute = function(self, k, v) self.attrs[k] = v end,
        Destroy = function(self) self.destroyed = true end,
      }
    end,
    FindFirstChild = function() return nil end,
  }
  local CommodityService = {
    GoodsPurchaseCompleted = purchaseCompleted,
  }
  local services = {
    Players = Players,
    RunService = RunService,
    World = World,
    CommodityService = CommodityService,
  }

  local RemoteEvent = {
    New = function(name)
      if not remoteEvents[name] then
        remoteEvents[name] = {
          Name = name,
          OnServerEvent = make_countable_signal(),
          FireClient = function() end,
          FireAllClients = function() end,
        }
      end
      return remoteEvents[name]
    end,
  }

  local env = {
    game = {
      GetService = function(_, name) return services[name] end,
      BindToClose = function() end,
    },
    Vector3 = { New = make_vec3 },
    CFrame = { New = function(...) return { ... } end },
    Color = { New = function(...) return { ... } end },
    Color3 = { New = function(...) return { ... } end },
    Enums = { UnitType = { WorldUnit = "WorldUnit", EffectUnit = "EffectUnit" } },
    RemoteEvent = RemoteEvent,
  }

  local function make_player(uid, name, charImmediate)
    local p = {
      UserId = uid,
      Character = charImmediate,
      CharacterAdded = make_countable_signal(),
      LoseClient = make_countable_signal(),
      GetName = function() return name or tostring(uid) end,
    }
    return p
  end

  local function set_online(p)
    playerMap[p.UserId] = p
  end

  return env, {
    playerAdded = playerAdded,
    playerRemoving = playerRemoving,
    heartbeat = heartbeat,
    purchaseCompleted = purchaseCompleted,
    remoteEvents = remoteEvents,
    make_player = make_player,
    set_online = set_online,
    tick = function(dt)
      serverTime = serverTime + (dt or (1 / 30))
      heartbeat:Fire(dt or (1 / 30))
    end,
  }
end

describe("se_host spoke lifecycle & isolation", function()
  it("玩家反复进出、同账号快速重进、角色重建与 LoseClient/PlayerRemoving 乱序竞态均安全且连接归零", function()
    local env, d = make_se_env()
    local started = SeHost.start(env)
    assert.is_nil(started.tree.fault)

    local leaveCount = 0
    local origLeave = started.runtime.on_player_leave
    started.runtime.on_player_leave = function(self, uid)
      leaveCount = leaveCount + 1
      return origLeave(self, uid)
    end

    -- 1. 同账号快速重进：旧玩家 LoseClient 后新玩家立刻重进，旧玩家延迟触发 CharacterAdded 与 PlayerRemoving 不得污染/误踢新会话
    local p1Old = d.make_player("u1", "P1_old", make_char("old"))
    d.set_online(p1Old)
    d.playerAdded:Fire(p1Old)
    assert.is_not_nil(started.runtime:get_player("u1"))
    assert.are.equal(1, p1Old.CharacterAdded:count())
    assert.are.equal(1, p1Old.LoseClient:count())

    p1Old.LoseClient:Fire()
    assert.are.equal(1, leaveCount)
    assert.is_nil(started.runtime:get_player("u1"))
    assert.are.equal(0, p1Old.CharacterAdded:count())
    assert.are.equal(0, p1Old.LoseClient:count())

    local p1New = d.make_player("u1", "P1_new", make_char("new"))
    d.set_online(p1New)
    d.playerAdded:Fire(p1New)
    assert.is_not_nil(started.runtime:get_player("u1"))
    assert.are.equal("new", started.host._trackedChars["u1"]._label)

    -- 旧玩家迟到的 CharacterAdded 与 PlayerRemoving
    p1Old.CharacterAdded:Fire(make_char("ghost"))
    d.playerRemoving:Fire(p1Old)
    assert.is_not_nil(started.runtime:get_player("u1"))
    assert.are.equal("new", started.host._trackedChars["u1"]._label)
    assert.are.equal(1, leaveCount)

    -- 2. 同玩家角色重建（第二次 CharacterAdded）应走 configure_character 而非重复 join
    local respawnChar = make_char("respawned")
    p1New.CharacterAdded:Fire(respawnChar)
    assert.are.equal("respawned", started.host._trackedChars["u1"]._label)
    assert.is_not_nil(started.runtime:get_player("u1"))

    -- 3. LoseClient + PlayerRemoving 双触发（两种顺序）均只触发一次离场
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

    -- 4. 无 CharacterAdded 的延迟角色通过 Heartbeat 兜底绑定，并在就绪后立即断开临时监听
    local hbBase = d.heartbeat:count()
    local p3 = d.make_player("u3", "P3", nil)
    d.set_online(p3)
    d.playerAdded:Fire(p3)
    assert.is_nil(started.runtime:get_player("u3"))
    assert.are.equal(hbBase + 1, d.heartbeat:count())

    p3.Character = make_char("delayed_p3")
    d.tick(1 / 30)
    assert.is_not_nil(started.runtime:get_player("u3"))
    assert.are.equal(hbBase, d.heartbeat:count())

    -- 5. 反复进出 10 轮后连接全部归零
    for i = 1, 10 do
      local p = d.make_player("churn_" .. i, "Churn" .. i, make_char("c" .. i))
      d.set_online(p)
      d.playerAdded:Fire(p)
      d.playerRemoving:Fire(p)
      assert.are.equal(0, p.CharacterAdded:count())
      assert.are.equal(0, p.LoseClient:count())
    end

    -- 6. stop() 后全局连接与玩家连接全部归零，且多次 stop() 幂等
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
    local env, d = make_se_env()
    local started = SeHost.start(env)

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
    assert.is_nil(started.runtime:get_player("u_reenter"))
    assert.are.equal(0, pReenter.CharacterAdded:count())
    assert.are.equal(0, pReenter.LoseClient:count())
    assert.is_nil(started.tree.fault)

    started.stop()
  end)

  it("同 player 对象重复触发 PlayerAdded（如 GetPlayers 与 PlayerAdded 竞态）保持幂等，不误踢也不销毁角色", function()
    local env, d = make_se_env()
    local p1 = d.make_player("u_dup", "DupPlayer", make_char("dup_c1"))
    d.set_online(p1)
    -- 模拟启动时已在房间内的玩家
    local Players = env.game:GetService("Players")
    local origGetPlayers = Players.GetPlayers
    Players.GetPlayers = function()
      return { p1 }
    end

    local started = SeHost.start(env)
    Players.GetPlayers = origGetPlayers
    assert.is_not_nil(started.runtime:get_player("u_dup"))
    assert.is_false(p1.Character.destroyed == true)

    local leaveCount = 0
    local origLeave = started.runtime.on_player_leave
    started.runtime.on_player_leave = function(self, uid)
      leaveCount = leaveCount + 1
      return origLeave(self, uid)
    end

    -- 引擎补发同一 player 对象的 PlayerAdded
    d.playerAdded:Fire(p1)
    assert.are.equal(0, leaveCount, "同一 player 对象重复 PlayerAdded 不得触发离场")
    assert.is_not_nil(started.runtime:get_player("u_dup"))
    assert.is_not_nil(p1.Character)
    assert.is_false(p1.Character.destroyed == true)
    assert.are.equal(1, p1.CharacterAdded:count())
    assert.are.equal(1, p1.LoseClient:count())

    started.stop()
  end)

  it("on_player_join 内重入触发 LoseClient 并同帧接管新 player 会话时，旧会话清理不得误踢新会话", function()
    local env, d = make_se_env()
    local started = SeHost.start(env)

    local pOld = d.make_player("u_swap", "Old", make_char("old_c"))
    local pNew = d.make_player("u_swap", "New", make_char("new_c"))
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
    assert.is_not_nil(started.runtime:get_player("u_swap"), "新 player 会话应保持在线")
    assert.are.equal("new_c", started.host._trackedChars["u_swap"]._label)
    assert.are.equal(0, pOld.CharacterAdded:count())
    assert.are.equal(0, pOld.LoseClient:count())
    assert.are.equal(1, pNew.CharacterAdded:count())
    assert.are.equal(1, pNew.LoseClient:count())
    assert.is_nil(started.tree.fault)

    started.stop()
  end)

  it("tree.fault 故障隔离：独立 SpokeTree 故障不会中断 SeHostTree 主树运行", function()
    local env, d = make_se_env()
    local silentLogger = { log = function() end, error = function() end }
    local started = SeHost.start(env, { logger = silentLogger })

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

    -- SeHost 主树在旁路树 fault 后仍正常工作
    local p = d.make_player("u_after_fault", "Alive", make_char("alive"))
    d.set_online(p)
    d.playerAdded:Fire(p)
    assert.is_not_nil(started.runtime:get_player("u_after_fault"))

    faultTree:dispose()
    started.stop()
  end)
end)
