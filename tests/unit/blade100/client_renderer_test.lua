local Config = require("common.blade100.config")
local Geometry = require("common.blade100.geometry")
local BladeRenderer = require("client.blade100.blade_renderer")
local ClientInit = require("client.blade100.init")

local function make_fake_client_host(opts)
  opts = opts or {}
  local now = opts.start_time or 0.0
  local localPos = opts.local_pos or { x = 0.0, y = 2.0, z = 0.0 }
  local snapshots = opts.snapshots or {}

  local nextId = 0
  local createdUnits = {}
  local fresnelCalls = {}

  local host = {}

  function host.get_server_time()
    return now
  end

  function host.get_local_position()
    if not localPos then
      return nil
    end
    return localPos.x, localPos.y, localPos.z
  end

  function host.get_player_render_inputs()
    return snapshots
  end

  function host.create_blade_unit()
    nextId = nextId + 1
    local u = {
      id = nextId,
      visible = false,
      lastSpec = nil,
      pivotCount = 0,
    }
    createdUnits[#createdUnits + 1] = u
    return u
  end

  function host.update_blade_unit(unit, spec)
    unit.visible = true
    unit.lastSpec = spec
    unit.pivotCount = unit.pivotCount + 1
  end

  function host.hide_blade_unit(unit)
    unit.visible = false
  end

  function host.apply_fresnel(userId, mode)
    fresnelCalls[#fresnelCalls + 1] = { userId = userId, mode = mode, time = now }
  end

  -- 测试辅助
  function host:set_time(t)
    now = t
  end

  function host:set_snapshots(list)
    snapshots = list
  end

  function host:get_created_units()
    return createdUnits
  end

  function host:get_fresnel_calls()
    return fresnelCalls
  end

  return host
end

local function make_alive_snapshot(userId, x, z, shieldEnd, omegaRad)
  return {
    userId = userId,
    x = x,
    y = 2.0,
    z = z,
    attrs = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_AnchorTime = 0.0,
      B_AnchorTheta = 0.0,
      B_Omega = omegaRad or math.rad(90),
      B_Count = 3,
      B_Len = 3.0,
      B_Level = 1,
      B_Mask = 7,
      B_ShieldEnd = shieldEnd or 5.0,
      B_IsLeader = false,
    },
  }
end

describe("blade100 client pooled renderer & init", function()
  it("视距 60m 内对 Alive 玩家池化渲染旋转刀阵并在离场/超距后零分配复用", function()
    local cHost = make_fake_client_host({
      start_time = 0.0,
      snapshots = {
        make_alive_snapshot("p1", 0.0, 0.0, 5.0),
        make_alive_snapshot("p2", 30.0, 0.0, 0.0),
      },
    })
    local renderer = BladeRenderer.new(cHost)

    -- 2 个存活玩家 * 3 把刀 = 6 个可见池化 RenderUnit
    renderer:on_frame()
    local units = cHost:get_created_units()
    assert.are.equal(6, #units)
    for _, u in ipairs(units) do
      assert.is_true(u.visible)
    end

    -- p2 移动到 65m（超出 60m 视距）：回收隐藏 3 个单元
    cHost:set_snapshots({
      make_alive_snapshot("p1", 0.0, 0.0, 5.0),
      make_alive_snapshot("p2", 65.0, 0.0, 0.0),
    })
    renderer:on_frame()
    local visibleCount = 0
    for _, u in ipairs(units) do
      if u.visible then
        visibleCount = visibleCount + 1
      end
    end
    assert.are.equal(3, visibleCount)
    assert.are.equal(6, #units)

    -- p2 回到 20m 内：应直接复用池内已有 RenderUnit，不新建任何对象
    cHost:set_snapshots({
      make_alive_snapshot("p1", 0.0, 0.0, 5.0),
      make_alive_snapshot("p2", 20.0, 0.0, 0.0),
    })
    renderer:on_frame()
    visibleCount = 0
    for _, u in ipairs(units) do
      if u.visible then
        visibleCount = visibleCount + 1
      end
    end
    assert.are.equal(6, visibleCount)
    assert.are.equal(6, #units)
  end)

  it("按同步无敌时间戳展示和熄灭金光菲涅尔，且稳态不重复调用", function()
    local cHost = make_fake_client_host({
      start_time = 1.0,
      snapshots = {
        make_alive_snapshot("p1", 0.0, 0.0, 5.0),
      },
    })
    local renderer = BladeRenderer.new(cHost)

    renderer:on_frame()
    renderer:on_frame()
    local calls = cHost:get_fresnel_calls()
    assert.are.equal(1, #calls)
    assert.are.equal("shield", calls[1].mode)

    -- 无敌到期
    cHost:set_time(5.0)
    renderer:on_frame()
    assert.are.equal(2, #calls)
    assert.are.equal("none", calls[2].mode)
  end)

  it("转速无缝变更时客户端刀阵渲染位置连续无跳变", function()
    local anchor = Geometry.create_anchor(0.0, 0.0, math.rad(90))
    local snap = make_alive_snapshot("p1", 0.0, 0.0, 0.0, anchor.omegaRad)
    local cHost = make_fake_client_host({
      start_time = 2.0,
      snapshots = { snap },
    })
    local renderer = BladeRenderer.new(cHost)

    renderer:on_frame()
    local beforePos = {}
    for _, u in ipairs(cHost:get_created_units()) do
      if u.visible then
        beforePos[u.lastSpec.slot] = { x = u.lastSpec.midX, z = u.lastSpec.midZ }
      end
    end

    -- 在 t = 2.0 变更为 270°/s 并写入同步属性
    Geometry.set_omega_keep_phase(anchor, 2.0, math.rad(270))
    snap.attrs.B_AnchorTime = anchor.anchorTime
    snap.attrs.B_AnchorTheta = anchor.anchorTheta
    snap.attrs.B_Omega = anchor.omegaRad

    renderer:on_frame()
    for _, u in ipairs(cHost:get_created_units()) do
      if u.visible then
        local b = beforePos[u.lastSpec.slot]
        assert.is_near(b.x, u.lastSpec.midX, 1e-6)
        assert.is_near(b.z, u.lastSpec.midZ, 1e-6)
      end
    end
  end)

  it("客户端初始化隐藏原生滚蛋/前扑/举起按钮并绑定 FrameUpdate", function()
    local disabledCoreGui = {}
    local frameCallbacks = {}
    local cHost = make_fake_client_host()

    ClientInit.start({
      clientHost = cHost,
      disableCoreGui = function(name)
        disabledCoreGui[name] = true
      end,
      bindFrameUpdate = function(fn)
        frameCallbacks[#frameCallbacks + 1] = fn
      end,
    })

    assert.is_true(disabledCoreGui.RollButton)
    assert.is_true(disabledCoreGui.RushButton)
    assert.is_true(disabledCoreGui.LiftButton)
    assert.is_nil(disabledCoreGui.JumpButton)
    assert.are.equal(1, #frameCallbacks)
  end)

  it("SE 客户端 GetAttributes 返回空表时回退 GetAttribute 初始化，且无参属性变更信号可实时刷新", function()
    local attrValues = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_Count = 3,
      B_Mask = 7,
      B_Length = 1.5,
      B_Level = 1,
      B_AnchorTime = 0.0,
      B_AnchorTheta = 0.0,
      B_Omega = math.rad(120),
    }
    local sigListeners = {}
    local char = {
      GetPosition = function()
        return { x = 0.0, y = 1.0, z = 0.0 }
      end,
      GetAttributes = function()
        -- 模拟 SE 客户端 GetAttributes 返回空表不含服务端同步属性
        return {}
      end,
      GetAttribute = function(_, k)
        return attrValues[k]
      end,
      GetAttributeChangedSignal = function(_, k)
        return {
          Connect = function(_, fn)
            sigListeners[k] = fn
            return { Disconnect = function() sigListeners[k] = nil end }
          end,
        }
      end,
    }
    local player = { UserId = "u_se_1", Character = char }
    local createdUnits = {}
    local mockEnv = {
      game = {
        GetService = function(_, name)
          if name == "World" then
            return {
              GetServerTime = function() return 1.0 end,
              CreateUnit = function(_, _, props)
                local u = {
                  ModelVisible = props and props.ModelVisible or false,
                  PivotTo = function() end,
                }
                createdUnits[#createdUnits + 1] = u
                return u
              end,
              GetChildren = function() return {} end,
            }
          elseif name == "Players" then
            return {
              LocalPlayer = player,
              GetPlayers = function() return { player } end,
            }
          end
          return nil
        end,
      },
      Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
      CFrame = {
        New = function(x, y, z) return { x = x, y = y, z = z } end,
        LookAlong = function(pos) return { x = pos.x, y = pos.y, z = pos.z } end,
      },
      Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
    }

    local frameFn = nil
    local renderer = ClientInit.start({
      env = mockEnv,
      isStudio = false,
      uiHost = {},
      disableCoreGui = function() end,
      bindUseItem = function() return nil end,
      bindRemoteEvents = function() return nil end,
      bindFrameUpdate = function(fn)
        frameFn = fn
        return { Disconnect = function() end }
      end,
    })

    frameFn()
    local vis1 = 0
    for _, u in ipairs(createdUnits) do
      if u.ModelVisible then vis1 = vis1 + 1 end
    end
    assert.are.equal(3, vis1)

    -- 模拟 SE 服务端修改 B_Mask 且客户端信号不带参数触发（碎掉 1 把刀）
    attrValues.B_Mask = 5
    assert.is_function(sigListeners.B_Mask)
    sigListeners.B_Mask()
    frameFn()
    local vis2 = 0
    for _, u in ipairs(createdUnits) do
      if u.ModelVisible then vis2 = vis2 + 1 end
    end
    assert.are.equal(2, vis2)
    renderer.destroy()
  end)
end)
