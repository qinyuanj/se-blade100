local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Protocol = require("common.protocol.api").Protocol
local BladeRenderer = require("client.world_fx.api").BladeRenderer
local WorldAdapter = require("client.world_fx.api").WorldAdapter
local ClientInit = require("client.app.api").Bootstrap
local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")

local function make_fake_client_host(opts)
  return MemoryWorldFxAdapter.new(opts)
end

local function make_alive_snapshot(userId, x, z, invulnerableEnd, omegaRad)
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
      B_InvulnerableEnd = invulnerableEnd or 5.0,
      B_IsLeader = false,
    },
  }
end

describe("blade100 client pooled renderer & init", function()
  it("视距 60m 内对 Alive 玩家池化渲染刀阵旋转并在离场/超距后零分配复用", function()
    local cHost = make_fake_client_host({
      start_time = 0.0,
      snapshots = {
        make_alive_snapshot("p1", 0.0, 0.0, 5.0),
        make_alive_snapshot("p2", 30.0, 0.0, 0.0),
      },
    })
    local renderer = BladeRenderer.new(cHost)

    renderer:on_frame()
    local units = cHost:get_blade_units()
    assert.are.equal(6, #units)
    for _, u in ipairs(units) do
      assert.is_true(u.visible)
    end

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

  it("Client Bootstrap renders synchronized Red Name Blade Ring radius through unified WorldFx port", function()
    local redSnap = make_alive_snapshot("red", 0.0, 0.0, 0.0, 0.0)
    redSnap.attrs.B_BodyRadius = 0.9
    local normalSnap = make_alive_snapshot("normal", 0.0, 0.0, 0.0, 0.0)
    local cHost = make_fake_client_host({
      start_time = 0.0,
      snapshots = { redSnap, normalSnap },
    })

    local frame
    ClientInit.start({
      clientHost = cHost,
      disableCoreGui = function() end,
      bindFrameUpdate = function(fn) frame = fn end,
      bindRemoteEvents = function() end,
      bindUseItem = function() end,
    })
    frame()
    local units = cHost:get_blade_units()
    assert.are.equal(6, #units)
    assert.is_near(0.9, units[1].rootX, 1e-9)
    assert.is_near(3.9, units[1].outX, 1e-9)
    assert.is_near(0.6, units[4].rootX, 1e-9)
    assert.is_near(3.6, units[4].outX, 1e-9)
    ClientInit.Destroy()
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

    cHost:set_time(5.0)
    renderer:on_frame()
    assert.are.equal(2, #calls)
    assert.are.equal("none", calls[2].mode)
  end)

  it("Client Bootstrap keeps Red Name outline below combat states and cleans it up on death and departure", function()
    local snap = make_alive_snapshot("red", 0.0, 0.0, 0.0, 0.0)
    snap.attrs.B_IsRedName = true
    local cHost = make_fake_client_host({ start_time = 10.0, snapshots = { snap } })
    local frame
    local renderer = ClientInit.start({
      clientHost = cHost,
      disableCoreGui = function() end,
      bindFrameUpdate = function(fn) frame = fn end,
      bindRemoteEvents = function() end,
      bindUseItem = function() end,
    })
    local function last_mode()
      local calls = cHost:get_fresnel_calls()
      return calls[#calls] and calls[#calls].mode or nil
    end

    frame()
    assert.are.equal("red_name", last_mode())
    snap.attrs.B_IsLeader = true
    frame()
    assert.are.equal("red_name", last_mode())
    snap.attrs.B_IsLeader = false
    snap.attrs.B_SlowEnd = 15.0
    frame()
    assert.are.equal("slow", last_mode())
    snap.attrs.B_StunEnd = 15.0
    frame()
    assert.are.equal("stun", last_mode())
    snap.attrs.B_InvulnerableEnd = 15.0
    frame()
    assert.are.equal("shield", last_mode())

    snap.attrs.B_InvulnerableEnd = 0.0
    snap.attrs.B_StunEnd = 0.0
    snap.attrs.B_SlowEnd = 0.0
    frame()
    assert.are.equal("red_name", last_mode())
    renderer:on_combat_fx({ type = "player_hit", attackerId = "other", victimId = "red", damage = 10 }, 10.0)
    frame()
    assert.are.equal("hit_flash", last_mode())
    cHost:set_time(10.1)
    frame()
    assert.are.equal("red_name", last_mode())

    snap.attrs.B_State = Config.PLAYER_STATE.DEAD
    frame()
    assert.are.equal("none", last_mode())
    snap.attrs.B_State = Config.PLAYER_STATE.ALIVE
    frame()
    assert.are.equal("red_name", last_mode())
    cHost:set_snapshots({})
    frame()
    assert.are.equal("none", last_mode())
    ClientInit.Destroy()
  end)

  it("按显式菲涅尔级联层切换无敌/保护/控制/红名/榜首，保护压制受击白闪且到期后眩晕可受击白闪还原", function()
    local shieldSpec = Protocol.fresnel_spec("shield")
    local protectedSpec = Protocol.fresnel_spec("protected")
    assert.are.equal("shield", shieldSpec.mode)
    assert.are.equal("protected", protectedSpec.mode)
    assert.are.equal(255, shieldSpec.color.r)
    assert.are.equal(215, shieldSpec.color.g)
    assert.are.equal(0, shieldSpec.color.b)
    assert.is_true(protectedSpec.color.b > protectedSpec.color.r)
    assert.is_true(protectedSpec.color.g >= 230 and protectedSpec.color.b >= 245)

    local snap = make_alive_snapshot("p1", 0.0, 0.0, 0.0, 0.0)
    snap.attrs[Config.ATTRS.IS_LEADER] = true
    local cHost = make_fake_client_host({ start_time = 10.0, snapshots = { snap } })
    local renderer = BladeRenderer.new(cHost)
    local function last_mode()
      local calls = cHost:get_fresnel_calls()
      return calls[#calls] and calls[#calls].mode or nil
    end

    renderer:on_frame()
    assert.are.equal("leader", last_mode())

    snap.attrs[Config.ATTRS.IS_RED_NAME] = true
    renderer:on_frame()
    assert.are.equal("red_name", last_mode())

    snap.attrs[Config.ATTRS.SLOW_END] = 20.0
    renderer:on_frame()
    assert.are.equal("slow", last_mode())

    snap.attrs[Config.ATTRS.STUN_END] = 20.0
    renderer:on_frame()
    assert.are.equal("stun", last_mode())

    snap.attrs[Config.ATTRS.PROTECTED_END] = 15.0
    renderer:on_frame()
    local callsAfterProtected = #cHost:get_fresnel_calls()
    assert.are.equal("protected", last_mode())
    renderer:on_frame()
    assert.are.equal(callsAfterProtected, #cHost:get_fresnel_calls())

    renderer:on_combat_fx({ type = "player_hit", attackerId = "e1", victimId = "p1", damage = 10, maxHealth = 100 }, 10.0)
    renderer:on_frame()
    assert.are.equal("protected", last_mode())
    assert.are.equal(callsAfterProtected, #cHost:get_fresnel_calls())

    snap.attrs[Config.ATTRS.INVULNERABLE_END] = 18.0
    renderer:on_frame()
    assert.are.equal("shield", last_mode())

    snap.attrs[Config.ATTRS.INVULNERABLE_END] = 0.0
    renderer:on_frame()
    assert.are.equal("protected", last_mode())

    cHost:set_time(15.0)
    renderer:on_frame()
    assert.are.equal("stun", last_mode())

    renderer:on_combat_fx({ type = "player_hit", attackerId = "e1", victimId = "p1", damage = 10, maxHealth = 100 }, 15.0)
    renderer:on_frame()
    assert.are.equal("hit_flash", last_mode())
    cHost:set_time(15.10)
    renderer:on_frame()
    assert.are.equal("stun", last_mode())

    snap.attrs[Config.ATTRS.STUN_END] = 0.0
    snap.attrs[Config.ATTRS.SLOW_END] = 0.0
    snap.attrs[Config.ATTRS.IS_RED_NAME] = false
    snap.attrs[Config.ATTRS.IS_LEADER] = false
    renderer:on_frame()
    assert.are.equal("none", last_mode())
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
    for _, u in ipairs(cHost:get_blade_units()) do
      if u.visible then
        beforePos[u.slot] = { x = u.midX, z = u.midZ }
      end
    end

    Geometry.set_omega_keep_phase(anchor, 2.0, math.rad(270))
    snap.attrs.B_AnchorTime = anchor.anchorTime
    snap.attrs.B_AnchorTheta = anchor.anchorTheta
    snap.attrs.B_Omega = anchor.omegaRad

    renderer:on_frame()
    for _, u in ipairs(cHost:get_blade_units()) do
      if u.visible then
        local b = beforePos[u.slot]
        assert.is_near(b.x, u.midX, 1e-6)
        assert.is_near(b.z, u.midZ, 1e-6)
      end
    end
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

describe("blade100 Round 2C: userdata skipBatchGetAttributes、本地 Character 重生缓存重建与事件驱动假人巡检", function()
  local function make_signal()
    local cbs = {}
    local nextId = 0
    return {
      Connect = function(_, fn)
        nextId = nextId + 1
        local id = nextId
        cbs[id] = fn
        return {
          Disconnect = function()
            cbs[id] = nil
          end,
        }
      end,
      Fire = function(_, ...)
        for _, fn in pairs(cbs) do
          fn(...)
        end
      end,
      count = function()
        local n = 0
        for _ in pairs(cbs) do
          n = n + 1
        end
        return n
      end,
    }
  end

  local function with_userdata_proxies(count, fn)
    local files = {}
    local store = {}
    for i = 1, count do
      local f = assert(io.tmpfile())
      assert.are.equal("userdata", type(f))
      files[i] = f
      store[f] = {}
    end
    local mt = debug.getmetatable(files[1])
    local origIndex = mt.__index
    local origNewIndex = mt.__newindex
    local indexHooks = {}

    mt.__index = function(self, key)
      local data = store[self]
      if data then
        local hook = indexHooks[self]
        if hook then
          hook(key)
        end
        local v = data[key]
        if v ~= nil then
          return v
        end
        return nil
      end
      if type(origIndex) == "table" then
        return origIndex[key]
      elseif type(origIndex) == "function" then
        return origIndex(self, key)
      end
      return nil
    end
    mt.__newindex = function(self, key, val)
      local data = store[self]
      if data then
        data[key] = val
        return
      end
      if type(origNewIndex) == "function" then
        origNewIndex(self, key, val)
      end
    end

    local ok, err = pcall(fn, files, store, indexHooks)

    mt.__index = origIndex
    mt.__newindex = origNewIndex
    for i = 1, #files do
      files[i]:close()
    end
    assert.is_true(ok, tostring(err))
  end

  local function make_base_attrs(overrides)
    local t = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_AnchorTime = 0.0,
      B_AnchorTheta = 0.0,
      B_Omega = math.rad(90),
      B_Count = 3,
      B_Len = 3.0,
      B_Level = 1,
      B_Mask = 7,
      B_InvulnerableEnd = 0.0,
      B_StunEnd = 0.0,
      B_SlowEnd = 0.0,
      B_ReforgeEnd = 0.0,
      B_IsLeader = false,
    }
    for k, v in pairs(overrides or {}) do
      t[k] = v
    end
    return t
  end

  local function make_se_test_env(opts)
    opts = opts or {}
    local serverTime = opts.startTime or 10.0
    local frameSignal = make_signal()
    local inputSignal = make_signal()
    local stateSignal = make_signal()
    local fxSignal = make_signal()
    local worldChildAdded = opts.withWorldChildAdded ~= false and make_signal() or nil
    local worldChildRemoved = opts.withWorldChildRemoved ~= false and make_signal() or nil

    local createdRenderUnits = {}
    local createdUiByName = {}
    local playersList = {}
    local localPlayer = opts.localPlayer

    local function make_node(className, name, desc)
      local raw = {
        ClassName = className,
        Name = name or className,
        Visible = true,
        TouchEnabled = false,
        children = {},
        OnClicked = make_signal(),
        OnTouchBegan = make_signal(),
        OnTouchEnded = make_signal(),
      }
      for k, v in pairs(desc or {}) do
        raw[k] = v
      end
      local node = {
        FindFirstChild = function() return nil end,
        AddChild = function(self, child)
          raw.children[#raw.children + 1] = child
          child.Parent = self
          return child
        end,
        RemoveFromParent = function() raw.removed = true end,
        PlayAnimation = function() end,
        StopAnimation = function() end,
      }
      return setmetatable(node, {
        __index = function(_, k) return raw[k] end,
        __newindex = function(_, k, v) raw[k] = v end,
      })
    end

    local rootNode = make_node("EUILayout", "Root", { Visible = true })
    if localPlayer and not localPlayer.PlayerGui then
      localPlayer.PlayerGui = {
        ScreenGui = { ShowTips = function() end },
        EuiManager = {
          GetRootNode = function() return rootNode end,
          GetDeviceResolution = function() return { x = 1280, y = 720 } end,
        },
      }
    end

    local worldChildren = opts.worldChildren or {}
    local worldObj = {
      ChildAdded = worldChildAdded,
      ChildRemoved = worldChildRemoved,
      GetServerTime = function() return serverTime end,
      GetChildren = function() return worldChildren end,
      FindFirstChild = function(_, name)
        if opts.dummyContainer and name == Config.GM_DUMMY_CONTAINER_NAME then
          return opts.dummyContainer
        end
        return nil
      end,
      CreateUnit = function(_, className, desc)
        if className == "RenderUnit" then
          local ru = {
            ModelVisible = desc and desc.ModelVisible or false,
            Scale = nil,
            PivotTo = function() end,
          }
          createdRenderUnits[#createdRenderUnits + 1] = ru
          return ru
        end
        local n = make_node(className, desc and desc.Name or className, desc)
        if n.Name then
          createdUiByName[n.Name] = n
        end
        return n
      end,
    }

    local services = {
      World = worldObj,
      Players = {
        LocalPlayer = localPlayer,
        GetPlayers = function() return playersList end,
        GetPlayerByUserId = function(_, uid)
          for _, p in ipairs(playersList) do
            if p.UserId == uid then return p end
          end
          return nil
        end,
      },
      CameraService = {
        ViewportSize = { x = 1280, y = 720 },
        WorldToScreenPoint = function() return { x = 640, y = 360, z = 10 }, true end,
      },
      StarterGui = { SetCoreGuiEnabled = function() end },
      UserInputService = { InputBegan = inputSignal },
      RunService = {
        FrameUpdate = frameSignal,
        IsStudio = function() return opts.isStudio == true end,
      },
    }

    local env = {
      Enums = {
        CoreGuiType = { RollButton = 1, RushButton = 2, LiftButton = 3, BattleButton = 4 },
        KeyCode = { E = "E", G = "G" },
        TextFontType = { YUANTI_BOLD = "YUANTI_BOLD", HKXZYT_W9_GB = "HKXZYT_W9_GB" },
        EUITextHorizontalAlignment = { Left = "Left", Center = "Center", Right = "Right" },
        EUITextVerticalAlignment = { Top = "Top", Center = "Center", Bottom = "Bottom" },
        EUIProgressDirection = { Normal = "Normal", Reverse = "Reverse" },
        EUIScrollDirection = { Vertical = "Vertical" },
        EUIListviewGravity = { Left = "Left" },
      },
      Vector2 = { New = function(x, y) return { x = x, y = y } end },
      Vector4 = { New = function(t, b, l, r) return { x = t, y = b, z = l, w = r, top = t, bottom = b, left = l, right = r } end },
      Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
      CFrame = {
        New = function(x, y, z) return { x = x, y = y, z = z } end,
        LookAlong = function(pos) return { x = pos.x, y = pos.y, z = pos.z } end,
      },
      Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end },
      Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
      RemoteEvent = {
        New = function(name)
          if name == Config.EVENTS.STATE then
            return { OnClientEvent = stateSignal }
          elseif name == Config.EVENTS.FX then
            return { OnClientEvent = fxSignal }
          end
          return { FireServer = function() end, OnClientEvent = make_signal() }
        end,
      },
      game = { GetService = function(_, name) return services[name] end },
    }

    return {
      env = env,
      rootNode = rootNode,
      worldObj = worldObj,
      worldChildren = worldChildren,
      worldChildAdded = worldChildAdded,
      worldChildRemoved = worldChildRemoved,
      frameSignal = frameSignal,
      stateSignal = stateSignal,
      playersList = playersList,
      createdRenderUnits = createdRenderUnits,
      createdUiByName = createdUiByName,
      set_time = function(t) serverTime = t end,
      count_visible = function()
        local n = 0
        for _, ru in ipairs(createdRenderUnits) do
          if ru.ModelVisible then n = n + 1 end
        end
        return n
      end,
    }
  end

  it("真实 userdata 代理首次 GetAttributes 返回空表后记住跳过后续 userdata 批量调用，且会话隔离、table mock 不受影响", function()
    with_userdata_proxies(3, function(uds, store)
      local getAllCalls = { u1 = 0, u2 = 0, u3 = 0, tbl = 0 }
      local getAttrCalls = { u2 = 0 }

      local function init_ud(ud, tag, x, attrs)
        store[ud] = {
          GetPosition = function() return { x = x, y = 2.0, z = 0.0 } end,
          GetAttributes = function()
            getAllCalls[tag] = getAllCalls[tag] + 1
            return {}
          end,
          GetAttribute = function(_, k)
            if getAttrCalls[tag] ~= nil then
              getAttrCalls[tag] = getAttrCalls[tag] + 1
            end
            return attrs[k]
          end,
        }
      end

      init_ud(uds[1], "u1", 0.0, make_base_attrs({ B_Count = 3, B_Mask = 7 }))
      init_ud(uds[2], "u2", 5.0, make_base_attrs({ B_Count = 2, B_Mask = 3 }))
      init_ud(uds[3], "u3", 10.0, make_base_attrs({ B_Count = 1, B_Mask = 1 }))

      local tableChar = {
        GetPosition = function() return { x = 12.0, y = 2.0, z = 0.0 } end,
        GetAttributes = function()
          getAllCalls.tbl = getAllCalls.tbl + 1
          return make_base_attrs({ B_Count = 4, B_Mask = 15 })
        end,
        GetAttribute = function() return nil end,
      }

      local lp = { UserId = "p1", Character = uds[1] }
      local fx = make_se_test_env({ localPlayer = lp, startTime = 1.0 })
      fx.playersList[1] = lp
      fx.playersList[2] = { UserId = "p2", Character = uds[2] }
      fx.playersList[3] = { UserId = "p_tbl", Character = tableChar }

      ClientInit.start({
        env = fx.env,
        isStudio = false,
        disableCoreGui = function() end,
        bindUseItem = function() return nil end,
        bindRemoteEvents = function() return nil end,
      })

      fx.frameSignal:Fire()
      assert.are.equal(1, getAllCalls.u1)
      assert.are.equal(0, getAllCalls.u2)
      assert.is_true(getAttrCalls.u2 > 0)
      assert.are.equal(1, getAllCalls.tbl)
      assert.are.equal(9, fx.count_visible())

      ClientInit.Destroy()
      local fx2 = make_se_test_env({ localPlayer = { UserId = "p3", Character = uds[3] }, startTime = 1.0 })
      fx2.playersList[1] = { UserId = "p3", Character = uds[3] }
      ClientInit.start({
        env = fx2.env,
        isStudio = false,
        disableCoreGui = function() end,
        bindUseItem = function() return nil end,
        bindRemoteEvents = function() return nil end,
      })
      fx2.frameSignal:Fire()
      assert.are.equal(1, getAllCalls.u3)
      assert.are.equal(1, fx2.count_visible())
      ClientInit.Destroy()
    end)
  end)

  it("本地 Character阵亡置 nil 与重生切换后 sync_frame 自动断开旧监听并重绑新 Character 属性缓存", function()
    local function make_event_char(initialAttrs)
      local attrs = make_base_attrs(initialAttrs)
      local listeners = {}
      local sigObjects = {}
      return {
        attrs = attrs,
        listeners = listeners,
        GetPosition = function() return { x = 0.0, y = 2.0, z = 0.0 } end,
        GetAttribute = function(_, k) return attrs[k] end,
        GetAttributeChangedSignal = function(_, k)
          if not sigObjects[k] then
            sigObjects[k] = make_signal()
          end
          local rawSig = sigObjects[k]
          return {
            Connect = function(_, fn)
              local conn = rawSig:Connect(fn)
              listeners[k] = rawSig
              return conn
            end,
          }
        end,
        fire = function(k, newVal)
          attrs[k] = newVal
          if sigObjects[k] then
            sigObjects[k]:Fire(newVal)
          end
        end,
        conn_count = function(k)
          return sigObjects[k] and sigObjects[k].count() or 0
        end,
      }
    end

    local char1 = make_event_char({ B_Count = 5, B_Mask = 31, B_InvulnerableEnd = 105.0 })
    local char2 = make_event_char({ B_Count = 5, B_Mask = 21, B_InvulnerableEnd = 0.0, B_StunEnd = 103.0 })
    local lp = { UserId = "p1", Character = char1 }

    local fx = make_se_test_env({ localPlayer = lp, startTime = 100.0 })
    fx.playersList[1] = lp
    ClientInit.start({ env = fx.env })

    fx.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 4,
      bladeMaxDur = 27,
      bladeCount = 5,
      aliveBladeCount = 5,
      health = 100,
      maxHealth = 130,
      heldItem = "Teleport",
      canUseHeldItem = true,
      caps = {},
    })

    fx.frameSignal:Fire()
    assert.is_near(1.0, fx.createdUiByName.img_bladeSlot_2.Opacity, 1e-6)
    assert.is_true(fx.createdUiByName.panel_ctrlShield.Visible)
    assert.are.equal(1, char1.conn_count("B_Mask"))

    char1.fire("B_Mask", 29)
    fx.frameSignal:Fire()
    assert.is_false(fx.createdUiByName.img_bladeSlotFill_2.Visible)
    assert.is_true(fx.createdUiByName.img_bladeSlot_2.Opacity < 0.8)

    lp.Character = nil
    fx.set_time(100.5)
    fx.frameSignal:Fire()
    assert.are.equal(0, char1.conn_count("B_Mask"))
    assert.are.equal(0, char1.conn_count("B_InvulnerableEnd"))

    lp.Character = char2
    fx.set_time(101.0)
    fx.frameSignal:Fire()
    assert.are.equal(1, char2.conn_count("B_Mask"))
    assert.is_false(fx.createdUiByName.img_bladeSlotFill_2.Visible)
    assert.is_true(fx.createdUiByName.img_bladeSlot_2.Opacity < 0.8)
    assert.is_false(fx.createdUiByName.img_bladeSlotFill_4.Visible)
    assert.is_true(fx.createdUiByName.img_bladeSlot_4.Opacity < 0.8)
    assert.is_false(fx.createdUiByName.panel_ctrlShield.Visible)
    assert.is_true(fx.createdUiByName.panel_ctrlStun.Visible)
    assert.matches("2%.0s", fx.createdUiByName.panel_ctrlStun_label.Text)

    char2.fire("B_Mask", 31)
    fx.set_time(101.1)
    fx.frameSignal:Fire()
    assert.is_near(1.0, fx.createdUiByName.img_bladeSlot_2.Opacity, 1e-6)
    ClientInit.Destroy()
    assert.are.equal(0, char2.conn_count("B_Mask"))
  end)

  it("WorldAdapter 监听 B_ProtectedEnd 并按银白浅青与金色区分驱动菲涅尔及自动解绑", function()
    local hasProtectedKey = false
    for _, key in ipairs(WorldAdapter.ATTR_KEYS) do
      if key == Config.ATTRS.PROTECTED_END then
        hasProtectedKey = true
        break
      end
    end
    assert.is_true(hasProtectedKey, "WorldAdapter.ATTR_KEYS 必须包含 B_ProtectedEnd")

    local attrs = make_base_attrs({
      B_Count = 3,
      B_Mask = 7,
      B_InvulnerableEnd = 0.0,
      B_ProtectedEnd = 105.0,
    })
    local sigObjects = {}
    local fresnelCalls = {}
    local char = {
      GetPosition = function() return { x = 0.0, y = 2.0, z = 0.0 } end,
      GetAttribute = function(_, k) return attrs[k] end,
      GetAttributeChangedSignal = function(_, k)
        if not sigObjects[k] then
          sigObjects[k] = make_signal()
        end
        local rawSig = sigObjects[k]
        return {
          Connect = function(_, fn)
            return rawSig:Connect(fn)
          end,
        }
      end,
      EnableFresnelEffect = function(_, scale, rgb, intensity)
        fresnelCalls[#fresnelCalls + 1] = { scale = scale, rgb = rgb, intensity = intensity }
      end,
      fire = function(k, newVal)
        attrs[k] = newVal
        if sigObjects[k] then
          sigObjects[k]:Fire(newVal)
        end
      end,
      conn_count = function(k)
        return sigObjects[k] and sigObjects[k].count() or 0
      end,
    }

    local lp = { UserId = "p1", Character = char }
    local fx = make_se_test_env({ localPlayer = lp, startTime = 100.0 })
    fx.playersList[1] = lp
    ClientInit.start({ env = fx.env })

    fx.frameSignal:Fire()
    assert.are.equal(1, char.conn_count(Config.ATTRS.PROTECTED_END))
    local protSpec = Protocol.fresnel_spec("protected")
    local expectedProtRgb = math.floor(protSpec.color.r) * 65536 + math.floor(protSpec.color.g) * 256 + math.floor(protSpec.color.b)
    assert.are.equal(1, #fresnelCalls)
    assert.are.equal(expectedProtRgb, fresnelCalls[1].rgb)

    char.fire(Config.ATTRS.INVULNERABLE_END, 110.0)
    char.fire(Config.ATTRS.PROTECTED_END, 0.0)
    fx.frameSignal:Fire()
    local shieldSpec = Protocol.fresnel_spec("shield")
    local expectedShieldRgb = math.floor(shieldSpec.color.r) * 65536 + math.floor(shieldSpec.color.g) * 256 + math.floor(shieldSpec.color.b)
    assert.are.equal(2, #fresnelCalls)
    assert.are.equal(expectedShieldRgb, fresnelCalls[2].rgb)
    assert.are_not.equal(expectedProtRgb, expectedShieldRgb)

    ClientInit.Destroy()
    assert.are.equal(0, char.conn_count(Config.ATTRS.PROTECTED_END))
  end)

  it("事件驱动假人 ChildRemoved 下一帧立即回收，非巡检帧不读 userdata.Parent 且 30 帧兜底回收；缺 ChildRemoved 时每帧即时回收", function()
    with_userdata_proxies(2, function(uds, store, indexHooks)
      local d1, d2 = uds[1], uds[2]
      local parentReads1 = 0
      local dummyAttrs = make_base_attrs({ B_Count = 2, B_Mask = 3 })

      local lp = { UserId = "p1", Character = nil }
      local fx = make_se_test_env({
        localPlayer = lp,
        isStudio = true,
        startTime = 10.0,
        withWorldChildAdded = true,
        withWorldChildRemoved = true,
      })

      local function setup_dummy(ud, id, x)
        store[ud] = {
          Name = "Dummy_" .. id,
          Parent = fx.worldObj,
          GetPosition = function() return { x = x, y = 2.0, z = 0.0 } end,
          GetAttributes = function() return {} end,
          GetAttribute = function(_, k)
            if k == Config.ATTRS.DUMMY_ID then return id end
            if k == Config.ATTRS.IS_DUMMY then return true end
            return dummyAttrs[k]
          end,
        }
      end
      setup_dummy(d1, "__gm_dummy_1", 4.0)
      setup_dummy(d2, "__gm_dummy_2", 6.0)
      fx.worldChildren[1] = d1
      fx.worldChildren[2] = d2

      ClientInit.start({
        env = fx.env,
        isStudio = true,
        disableCoreGui = function() end,
        bindUseItem = function() return nil end,
        bindRemoteEvents = function() return nil end,
      })

      fx.frameSignal:Fire()
      assert.are.equal(4, fx.count_visible())

      store[d2].Parent = nil
      fx.worldChildRemoved:Fire(d2)
      fx.frameSignal:Fire()
      assert.are.equal(2, fx.count_visible())

      indexHooks[d1] = function(k)
        if k == "Parent" then parentReads1 = parentReads1 + 1 end
      end
      parentReads1 = 0
      store[d1].Parent = nil

      fx.frameSignal:Fire()
      assert.are.equal(0, parentReads1)
      assert.are.equal(2, fx.count_visible())

      for _ = 1, 31 do
        fx.frameSignal:Fire()
      end
      assert.is_true(parentReads1 >= 1)
      assert.are.equal(0, fx.count_visible())
      ClientInit.Destroy()
    end)

    with_userdata_proxies(1, function(uds, store)
      local d = uds[1]
      local dummyAttrs = make_base_attrs({ B_Count = 3, B_Mask = 7 })
      local container = {
        Name = Config.GM_DUMMY_CONTAINER_NAME,
        Parent = nil,
        ChildAdded = make_signal(),
        ChildRemoved = nil,
        GetChildren = function() return { d } end,
      }
      store[d] = {
        Name = "Dummy___gm_dummy_c",
        Parent = container,
        GetPosition = function() return { x = 3.0, y = 2.0, z = 0.0 } end,
        GetAttributes = function() return {} end,
        GetAttribute = function(_, k)
          if k == Config.ATTRS.DUMMY_ID then return "__gm_dummy_c" end
          if k == Config.ATTRS.IS_DUMMY then return true end
          return dummyAttrs[k]
        end,
      }

      local fx = make_se_test_env({
        localPlayer = { UserId = "p1", Character = nil },
        isStudio = true,
        startTime = 10.0,
        withWorldChildAdded = true,
        withWorldChildRemoved = true,
        dummyContainer = container,
      })
      container.Parent = fx.worldObj

      ClientInit.start({
        env = fx.env,
        isStudio = true,
        disableCoreGui = function() end,
        bindUseItem = function() return nil end,
        bindRemoteEvents = function() return nil end,
      })

      fx.frameSignal:Fire()
      assert.are.equal(3, fx.count_visible())

      store[d].Parent = nil
      fx.frameSignal:Fire()
      assert.are.equal(0, fx.count_visible())
      ClientInit.Destroy()
    end)
  end)
end)

describe("blade100 BladeRenderer Combat Juice（白闪 / 冰块形变 / Hitstop）", function()
  it("无敌/保护态压制受击白闪；领跑者/减速常驻态允许白闪覆写并在到期还原，冷却期不重触发", function()
    local snap = make_alive_snapshot("p1", 0.0, 0.0, 20.0)
    local cHost = make_fake_client_host({
      start_time = 10.0,
      snapshots = { snap },
    })
    local renderer = BladeRenderer.new(cHost)

    renderer:on_frame()
    assert.are.equal("shield", cHost:get_fresnel_calls()[1].mode)

    renderer:on_combat_fx({ type = "player_hit", attackerId = "e1", victimId = "p1", damage = 12, maxHealth = 100 }, 10.0)
    renderer:on_frame()
    assert.are.equal(1, #cHost:get_fresnel_calls())
    assert.are.equal("shield", cHost:get_fresnel_calls()[1].mode)
    assert.are.equal(20.0, snap.attrs.B_InvulnerableEnd)

    snap.attrs.B_InvulnerableEnd = 0.0
    snap.attrs.B_ProtectedEnd = 20.0
    renderer:on_frame()
    assert.are.equal("protected", cHost:get_fresnel_calls()[2].mode)
    renderer:on_combat_fx({ type = "player_hit", attackerId = "e1", victimId = "p1", damage = 12, maxHealth = 100 }, 10.05)
    renderer:on_frame()
    assert.are.equal(2, #cHost:get_fresnel_calls())
    assert.are.equal("protected", cHost:get_fresnel_calls()[2].mode)

    cHost:set_time(10.20)
    snap.attrs.B_ProtectedEnd = 0.0
    snap.attrs.B_IsLeader = true
    renderer:on_frame()
    assert.are.equal("leader", cHost:get_fresnel_calls()[#cHost:get_fresnel_calls()].mode)

    renderer:on_combat_fx({ type = "player_hit", attackerId = "e1", victimId = "p1", damage = 12, maxHealth = 100 }, 10.20)
    renderer:on_frame()
    assert.are.equal("hit_flash", cHost:get_fresnel_calls()[#cHost:get_fresnel_calls()].mode)

    cHost:set_time(10.29)
    renderer:on_frame()
    assert.are.equal("leader", cHost:get_fresnel_calls()[#cHost:get_fresnel_calls()].mode)

    local callsBeforeCd = #cHost:get_fresnel_calls()
    cHost:set_time(10.32)
    renderer:on_combat_fx({ type = "player_hit", attackerId = "e1", victimId = "p1", damage = 12, maxHealth = 100 }, 10.32)
    renderer:on_frame()
    assert.are.equal(callsBeforeCd, #cHost:get_fresnel_calls())

    cHost:set_time(10.45)
    snap.attrs.B_IsLeader = false
    snap.attrs.B_SlowEnd = 15.0
    renderer:on_frame()
    assert.are.equal("slow", cHost:get_fresnel_calls()[#cHost:get_fresnel_calls()].mode)

    renderer:on_combat_fx({ type = "player_hit", attackerId = "e1", victimId = "p1", damage = 12, maxHealth = 100 }, 10.45)
    renderer:on_frame()
    assert.are.equal("hit_flash", cHost:get_fresnel_calls()[#cHost:get_fresnel_calls()].mode)

    cHost:set_time(10.55)
    renderer:on_frame()
    assert.are.equal("slow", cHost:get_fresnel_calls()[#cHost:get_fresnel_calls()].mode)
  end)

  it("ice_hit 驱动冰块压扁->过冲->还原纯视觉 Squash and Stretch 并驱动世界缩放回调，ice_break 即时清理", function()
    local cHost = make_fake_client_host({ start_time = 10.0, snapshots = {} })
    local scaleCalls = cHost:get_ice_scale_calls()

    local renderer = BladeRenderer.new(cHost)
    renderer:on_combat_fx({ type = "ice_hit", iceId = "ice_n", iceKind = "normal" }, 10.0)

    cHost:set_time(10.03)
    renderer:on_frame()
    local callN1 = scaleCalls[#scaleCalls]
    assert.are.equal("ice_n", callN1.iceId)
    assert.is_true(callN1.sy < 1.2)
    assert.is_true(callN1.sx > 1.2)
    assert.is_near(callN1.sx, callN1.sz, 1e-6)

    cHost:set_time(10.12)
    renderer:on_frame()
    local callN2 = scaleCalls[#scaleCalls]
    assert.is_true(callN2.sy > 1.2)
    assert.is_true(callN2.sx < 1.2)

    cHost:set_time(10.18)
    renderer:on_frame()
    local callN3 = scaleCalls[#scaleCalls]
    assert.is_near(1.2, callN3.sx, 1e-6)
    assert.is_near(1.2, callN3.sy, 1e-6)
    assert.is_near(1.2, callN3.sz, 1e-6)

    local countAfterDone = #scaleCalls
    cHost:set_time(10.22)
    renderer:on_frame()
    assert.are.equal(countAfterDone, #scaleCalls)

    renderer:on_combat_fx({ type = "ice_hit", iceId = "ice_r", iceKind = "rare" }, 10.22)
    cHost:set_time(10.24)
    renderer:on_frame()
    assert.are.equal("ice_r", scaleCalls[#scaleCalls].iceId)
    assert.is_true(scaleCalls[#scaleCalls].sy < 1.4)

    renderer:on_combat_fx({ type = "ice_break", iceId = "ice_r" }, 10.25)
    local countBeforeBreakFrame = #scaleCalls
    cHost:set_time(10.26)
    renderer:on_frame()
    assert.are.equal(countBeforeBreakFrame, #scaleCalls)
  end)

  it("纯客户端 Local Hitstop 仅在本地击杀/碎刀/重击时触发 45ms 冻结、结束后无缝恢复且冷却期内不卡死", function()
    local omega = math.rad(180)
    local snap = make_alive_snapshot("p1", 0.0, 0.0, 0.0, omega)
    local cHost = make_fake_client_host({
      start_time = 1.0,
      local_user_id = "p1",
      snapshots = { snap },
    })

    local renderer = BladeRenderer.new(cHost)
    renderer:on_frame()
    local unit0 = cHost:get_blade_units()[1]
    local expectedAtOne = (omega * 1.0) % (math.pi * 2.0)
    assert.is_near(expectedAtOne, unit0.theta, 1e-6)

    cHost:set_time(1.02)
    renderer:on_combat_fx({ type = "player_kill", killerId = "e1", victimId = "e2" }, 1.02)
    cHost:set_time(1.025)
    renderer:on_frame()
    assert.is_near((omega * 1.025) % (math.pi * 2.0), unit0.theta, 1e-6)

    cHost:set_time(1.03)
    renderer:on_combat_fx({ type = "player_hit", attackerId = "p1", victimId = "e1", damage = 10, maxHealth = 100 }, 1.03)
    cHost:set_time(1.04)
    renderer:on_frame()
    assert.is_near((omega * 1.04) % (math.pi * 2.0), unit0.theta, 1e-6)

    cHost:set_time(1.10)
    renderer:on_combat_fx({ type = "player_hit", attackerId = "p1", victimId = "e1", damage = 30, maxHealth = 100 }, 1.10)
    local freezeTheta = (omega * 1.10) % (math.pi * 2.0)
    cHost:set_time(1.125)
    renderer:on_frame()
    assert.is_near(freezeTheta, unit0.theta, 1e-6)

    cHost:set_time(1.15)
    renderer:on_frame()
    assert.is_near((omega * 1.15) % (math.pi * 2.0), unit0.theta, 1e-6)

    cHost:set_time(1.20)
    renderer:on_combat_fx({ type = "player_kill", killerId = "p1", victimId = "e1" }, 1.20)
    cHost:set_time(1.22)
    renderer:on_frame()
    assert.is_near((omega * 1.22) % (math.pi * 2.0), unit0.theta, 1e-6)

    cHost:set_time(1.40)
    renderer:on_combat_fx({ type = "player_kill", killerId = "p1", victimId = "e2" }, 1.40)
    cHost:set_time(1.42)
    renderer:on_frame()
    assert.is_near((omega * 1.40) % (math.pi * 2.0), unit0.theta, 1e-6)
    cHost:set_time(1.45)
    renderer:on_frame()
    assert.is_near((omega * 1.45) % (math.pi * 2.0), unit0.theta, 1e-6)

    cHost:set_time(1.70)
    renderer:on_combat_fx({ type = "blade_break", ownerId = "p1", attackerId = "e2" }, 1.70)
    cHost:set_time(1.72)
    renderer:on_frame()
    assert.is_near((omega * 1.70) % (math.pi * 2.0), unit0.theta, 1e-6)
  end)

  it("仅从 WorldFx 端口解析 localUserId（不回退读取外部挂载的 hud.host.localUserId）", function()
    local omega = math.rad(90)
    local snap = make_alive_snapshot("ghost_uid", 0.0, 0.0, 0.0, omega)
    local cHostNoUid = make_fake_client_host({ start_time = 2.0, snapshots = { snap } })
    local r2 = BladeRenderer.new(cHostNoUid)
    r2.hud = { host = { localUserId = "ghost_uid" } }
    r2:on_frame()
    local unit = cHostNoUid:get_blade_units()[1]
    r2:on_combat_fx({ type = "player_kill", killerId = "ghost_uid", victimId = "e2" }, 2.0)
    cHostNoUid:set_time(2.02)
    r2:on_frame()
    assert.is_near((omega * 2.02) % (math.pi * 2.0), unit.theta, 1e-6)
  end)

  it("逻辑半径与刀尖 Debug Visualization 默认关闭零分配；开启后精确对齐逻辑外径 rOut、刀尖与拼刀接触点并在关闭时全量回收复用", function()
    local snap = make_alive_snapshot("p1", 10.0, -4.0, 0.0, math.rad(90))
    snap.attrs.B_Count = 3
    snap.attrs.B_Mask = 5
    snap.attrs.B_Len = 4.5
    snap.attrs.B_BodyRadius = 0.6

    local cHost = make_fake_client_host({
      start_time = 1.0,
      local_pos = { x = 10.0, y = 2.0, z = -4.0 },
      snapshots = { snap },
    })
    local debugUnits = cHost:get_debug_markers()

    local renderer = BladeRenderer.new(cHost)
    assert.is_false(renderer:is_hitbox_debug_enabled())
    renderer:on_frame()
    assert.are.equal(0, #debugUnits)

    renderer:set_hitbox_debug_enabled(true)
    assert.is_true(renderer:is_hitbox_debug_enabled())
    renderer:on_frame()

    local visibleTips = {}
    local visibleRing = {}
    local visibleCount = 0
    for _, u in ipairs(debugUnits) do
      if u.visible then
        visibleCount = visibleCount + 1
        if u.r == 255 and u.g == 225 and u.b == 45 then
          visibleTips[#visibleTips + 1] = u
        elseif u.r == 40 and u.g == 240 and u.b == 160 then
          visibleRing[#visibleRing + 1] = u
        end
      end
    end
    assert.are.equal(19, visibleCount)
    assert.are.equal(16, #visibleRing)
    assert.are.equal(2, #visibleTips)

    local expectedROut = 0.6 + 4.5
    local expectedY = 2.0 + Config.BLADE_HEIGHT_OFFSET
    for _, u in ipairs(visibleRing) do
      local dist = math.sqrt((u.x - 10.0) ^ 2 + (u.z + 4.0) ^ 2)
      assert.is_near(expectedROut, dist, 1e-6)
      assert.is_near(expectedY, u.y, 1e-6)
    end

    local baseTheta = Geometry.base_angle(Geometry.create_anchor(0.0, 0.0, math.rad(90)), 1.0)
    local seg0 = Geometry.blade_segment(10.0, 2.0, -4.0, Geometry.slot_angle(baseTheta, 0, 3), 0.6, 4.5)
    local seg2 = Geometry.blade_segment(10.0, 2.0, -4.0, Geometry.slot_angle(baseTheta, 2, 3), 0.6, 4.5)
    assert.is_near(seg0.outX, visibleTips[1].x, 1e-6)
    assert.is_near(seg0.outZ, visibleTips[1].z, 1e-6)
    assert.is_near(seg2.outX, visibleTips[2].x, 1e-6)
    assert.is_near(seg2.outZ, visibleTips[2].z, 1e-6)
    assert.is_true(visibleTips[1].sx >= Config.BLADE_CLASH_CONTACT_OFFSET * 2.0 - 1e-9)

    renderer:on_combat_fx({ type = "blade_clash", x = 15.1, y = expectedY, z = -4.0 }, 1.0)
    renderer:on_frame()
    local clashMarkers = 0
    for _, u in ipairs(debugUnits) do
      if u.visible and u.r == 255 and u.g == 60 and u.b == 220 then
        clashMarkers = clashMarkers + 1
        assert.is_near(15.1, u.x, 1e-6)
        assert.is_near(-4.0, u.z, 1e-6)
      end
    end
    assert.are.equal(1, clashMarkers)
    local peakCreated = #debugUnits
    assert.are.equal(20, peakCreated)

    cHost:set_time(2.0)
    renderer:on_frame()
    local afterExpireVisible = 0
    for _, u in ipairs(debugUnits) do
      if u.visible then afterExpireVisible = afterExpireVisible + 1 end
    end
    assert.are.equal(19, afterExpireVisible)

    renderer:set_hitbox_debug_enabled(false)
    for _, u in ipairs(debugUnits) do
      assert.is_false(u.visible)
    end
    renderer:set_hitbox_debug_enabled(true)
    renderer:on_frame()
    assert.are.equal(peakCreated, #debugUnits)
  end)

  it("任意本命击杀（1..4 杀）均同步非红名头顶标、5 杀切换红名标、阵亡或清零即时移除", function()
    local snap = make_alive_snapshot("p1", 0.0, 0.0, 0.0, 0.0)
    snap.attrs[Config.ATTRS.DISPLAY_NAME] = "Hero"
    snap.attrs[Config.ATTRS.KILL_STREAK] = 0
    snap.attrs[Config.ATTRS.IS_RED_NAME] = false

    local cHost = make_fake_client_host({
      start_time = 10.0,
      local_user_id = "p1",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      snapshots = { snap },
    })
    local renderer = BladeRenderer.new(cHost)

    renderer:on_frame()
    assert.is_nil(cHost:get_red_name_badges()["p1"])

    snap.attrs[Config.ATTRS.KILL_STREAK] = 1
    renderer:on_frame()
    local badge1 = cHost:get_red_name_badges()["p1"]
    assert.is_not_nil(badge1)
    assert.are.equal("Hero", badge1.displayName)
    assert.are.equal(1, badge1.killStreak)
    assert.is_false(badge1.isRedName)

    snap.attrs[Config.ATTRS.KILL_STREAK] = 4
    renderer:on_frame()
    local badge4 = cHost:get_red_name_badges()["p1"]
    assert.is_not_nil(badge4)
    assert.are.equal(4, badge4.killStreak)
    assert.is_false(badge4.isRedName)

    snap.attrs[Config.ATTRS.KILL_STREAK] = 5
    snap.attrs[Config.ATTRS.IS_RED_NAME] = true
    renderer:on_frame()
    local badge5 = cHost:get_red_name_badges()["p1"]
    assert.is_not_nil(badge5)
    assert.are.equal(5, badge5.killStreak)
    assert.is_true(badge5.isRedName)

    snap.attrs[Config.ATTRS.STATE] = Config.PLAYER_STATE.DEAD
    renderer:on_frame()
    assert.is_nil(cHost:get_red_name_badges()["p1"])

    snap.attrs[Config.ATTRS.STATE] = Config.PLAYER_STATE.ALIVE
    snap.attrs[Config.ATTRS.KILL_STREAK] = 0
    snap.attrs[Config.ATTRS.IS_RED_NAME] = false
    renderer:on_frame()
    assert.is_nil(cHost:get_red_name_badges()["p1"])
  end)

  it("他人 0 连杀起常显纯显示名、1..4 连杀附带连杀数、5 连杀切红名，60m 视距外与阵亡即隐藏，重入后恢复", function()
    local localSnap = make_alive_snapshot("p1", 0.0, 0.0, 0.0, 0.0)
    localSnap.attrs[Config.ATTRS.DISPLAY_NAME] = "自己"
    localSnap.attrs[Config.ATTRS.KILL_STREAK] = 0
    localSnap.attrs[Config.ATTRS.IS_RED_NAME] = false

    local remoteSnap = make_alive_snapshot("p2", 10.0, 0.0, 0.0, 0.0)
    remoteSnap.attrs[Config.ATTRS.DISPLAY_NAME] = "小蛋"
    remoteSnap.attrs[Config.ATTRS.KILL_STREAK] = 0
    remoteSnap.attrs[Config.ATTRS.IS_RED_NAME] = false

    local cHost = make_fake_client_host({
      start_time = 10.0,
      local_user_id = "p1",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      snapshots = { localSnap, remoteSnap },
    })
    local renderer = BladeRenderer.new(cHost)

    renderer:on_frame()
    assert.is_nil(cHost:get_red_name_badges()["p1"], "本地玩家 0 连杀隐藏头顶名牌")
    local remote0 = cHost:get_red_name_badges()["p2"]
    assert.is_not_nil(remote0)
    assert.are.equal("小蛋", remote0.displayName)
    assert.are.equal(0, remote0.killStreak)
    assert.is_false(remote0.isRedName)

    local historyBefore = #cHost:get_red_name_history()
    remoteSnap.attrs[Config.ATTRS.KILL_STREAK] = 2
    renderer:on_frame()
    local remote2 = cHost:get_red_name_badges()["p2"]
    assert.are.equal(2, remote2.killStreak)
    assert.is_false(remote2.isRedName)
    for i = historyBefore + 1, #cHost:get_red_name_history() do
      local entry = cHost:get_red_name_history()[i]
      assert.is_false(entry.action == "remove" and entry.userId == "p2", "同一目标连杀变化不得销毁重建名牌")
    end

    remoteSnap.attrs[Config.ATTRS.KILL_STREAK] = 5
    remoteSnap.attrs[Config.ATTRS.IS_RED_NAME] = true
    renderer:on_frame()
    local remote5 = cHost:get_red_name_badges()["p2"]
    assert.are.equal(5, remote5.killStreak)
    assert.is_true(remote5.isRedName)

    remoteSnap.x = 75.0
    renderer:on_frame()
    assert.is_nil(cHost:get_red_name_badges()["p2"], "超过 60m 视距的名牌须隐藏")

    remoteSnap.x = 20.0
    renderer:on_frame()
    assert.is_not_nil(cHost:get_red_name_badges()["p2"], "重新进入 60m 视距后名牌须恢复")

    remoteSnap.attrs[Config.ATTRS.STATE] = Config.PLAYER_STATE.DEAD
    renderer:on_frame()
    assert.is_nil(cHost:get_red_name_badges()["p2"])

    remoteSnap.attrs[Config.ATTRS.STATE] = Config.PLAYER_STATE.ALIVE
    remoteSnap.attrs[Config.ATTRS.KILL_STREAK] = 0
    remoteSnap.attrs[Config.ATTRS.IS_RED_NAME] = false
    renderer:on_frame()
    assert.are.equal(0, cHost:get_red_name_badges()["p2"].killStreak, "他人复活回 0 连杀后仍显示纯显示名")

    localSnap.attrs[Config.ATTRS.KILL_STREAK] = 1
    renderer:on_frame()
    assert.are.equal(1, cHost:get_red_name_badges()["p1"].killStreak, "本地玩家 1 连杀起显示名牌")
    localSnap.attrs[Config.ATTRS.KILL_STREAK] = 5
    localSnap.attrs[Config.ATTRS.IS_RED_NAME] = true
    renderer:on_frame()
    assert.is_true(cHost:get_red_name_badges()["p1"].isRedName)
    localSnap.attrs[Config.ATTRS.STATE] = Config.PLAYER_STATE.DEAD
    localSnap.attrs[Config.ATTRS.KILL_STREAK] = 0
    localSnap.attrs[Config.ATTRS.IS_RED_NAME] = false
    renderer:on_frame()
    assert.is_nil(cHost:get_red_name_badges()["p1"])
    localSnap.attrs[Config.ATTRS.STATE] = Config.PLAYER_STATE.ALIVE
    renderer:on_frame()
    assert.is_nil(cHost:get_red_name_badges()["p1"], "本地玩家复活回 0 连杀后恢复隐藏")
  end)

  it("显示名尚未同步时不以内部编号作为头顶名牌并等待后续帧恢复", function()
    local remoteSnap = make_alive_snapshot("__bot_7", 6.0, 0.0, 0.0, 0.0)
    remoteSnap.attrs[Config.ATTRS.DISPLAY_NAME] = nil
    remoteSnap.attrs[Config.ATTRS.KILL_STREAK] = 0
    remoteSnap.attrs[Config.ATTRS.IS_RED_NAME] = false
    local cHost = make_fake_client_host({
      start_time = 10.0,
      local_user_id = "p1",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      snapshots = { remoteSnap },
    })
    local renderer = BladeRenderer.new(cHost)

    renderer:on_frame()
    assert.is_nil(cHost:get_red_name_badges()["__bot_7"], "显示名未同步时不得展示内部编号")

    remoteSnap.attrs[Config.ATTRS.DISPLAY_NAME] = "小蛋"
    renderer:on_frame()
    assert.are.equal("小蛋", cHost:get_red_name_badges()["__bot_7"].displayName)
  end)

  it("视距外或未入帧玩家的击杀提示在 expireAt 到期前持续保留，进入视距后正常显示，阵亡立即清除", function()
    local p1Snap = make_alive_snapshot("p1", 0.0, 0.0, 0.0, 0.0)
    local p2Snap = make_alive_snapshot("p2", 75.0, 0.0, 0.0, 0.0)
    p2Snap.attrs[Config.ATTRS.IS_RED_NAME] = false

    local cHost = make_fake_client_host({
      start_time = 10.0,
      local_user_id = "p1",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      snapshots = { p1Snap },
    })
    local renderer = BladeRenderer.new(cHost)

    renderer:on_combat_fx({ type = "player_kill", killerId = "p2", victimId = "v1", multiKillCount = 2 }, 10.0)

    cHost:set_time(10.5)
    renderer:on_frame()
    assert.is_nil(cHost:get_kill_callouts()["p2"])

    cHost:set_snapshots({ p1Snap, p2Snap })
    cHost:set_time(11.0)
    renderer:on_frame()
    assert.is_nil(cHost:get_kill_callouts()["p2"])

    p2Snap.x = 20.0
    cHost:set_time(11.5)
    renderer:on_frame()
    local calloutInView = cHost:get_kill_callouts()["p2"]
    assert.is_not_nil(calloutInView)
    assert.are.equal("双杀！", calloutInView.text)
    assert.is_false(calloutInView.isRedName)

    cHost:set_snapshots({ p1Snap })
    cHost:set_time(12.0)
    renderer:on_frame()
    assert.is_nil(cHost:get_kill_callouts()["p2"])

    cHost:set_snapshots({ p1Snap, p2Snap })
    cHost:set_time(12.5)
    renderer:on_frame()
    assert.is_not_nil(cHost:get_kill_callouts()["p2"])
    assert.are.equal("双杀！", cHost:get_kill_callouts()["p2"].text)

    cHost:set_time(13.05)
    renderer:on_frame()
    assert.is_nil(cHost:get_kill_callouts()["p2"])

    local p3Snap = make_alive_snapshot("p3", 80.0, 0.0, 0.0, 0.0)
    renderer:on_combat_fx({ type = "player_kill", killerId = "p3", victimId = "v2", multiKillCount = 3 }, 20.0)
    p3Snap.attrs[Config.ATTRS.STATE] = Config.PLAYER_STATE.DEAD
    cHost:set_snapshots({ p1Snap, p3Snap })
    cHost:set_time(20.5)
    renderer:on_frame()
    assert.is_nil(cHost:get_kill_callouts()["p3"])

    p3Snap.x = 10.0
    p3Snap.attrs[Config.ATTRS.STATE] = Config.PLAYER_STATE.ALIVE
    cHost:set_time(21.0)
    renderer:on_frame()
    assert.is_nil(cHost:get_kill_callouts()["p3"])
  end)
end)

describe("blade100 保护态刀阵视觉区分与解除前高频脉冲预警", function()
  it("常规状态按刀具等级渲染原色与原厚度；保护前期保持完好刀可见并覆盖青白保护色与 0.55× 厚度", function()
    local lv16Snap = make_alive_snapshot("p_lv16", 0.0, 0.0, 0.0, 0.0)
    lv16Snap.attrs[Config.ATTRS.LEVEL] = 16
    local MASK_SLOTS_0_1_3 = 1 | 2 | 8
    lv16Snap.attrs[Config.ATTRS.COUNT] = 4
    lv16Snap.attrs[Config.ATTRS.MASK] = MASK_SLOTS_0_1_3

    local lv1Snap = make_alive_snapshot("p_lv1", 5.0, 0.0, 0.0, 0.0)
    lv1Snap.attrs[Config.ATTRS.LEVEL] = 1
    lv1Snap.attrs[Config.ATTRS.COUNT] = 3
    lv1Snap.attrs[Config.ATTRS.MASK] = 7

    local cHost = make_fake_client_host({
      start_time = 10.0,
      snapshots = { lv16Snap, lv1Snap },
    })
    local renderer = BladeRenderer.new(cHost)

    local function visible_blades_for(uid)
      local res = {}
      for _, u in ipairs(cHost:get_blade_units()) do
        if u.visible and u.userId == uid then
          res[#res + 1] = u
        end
      end
      return res
    end

    renderer:on_frame()
    local lv16Normal = visible_blades_for("p_lv16")
    assert.are.equal(3, #lv16Normal)
    for _, u in ipairs(lv16Normal) do
      assert.are.equal(255, u.color.r)
      assert.are.equal(80, u.color.g)
      assert.are.equal(80, u.color.b)
      assert.is_near(1.50, u.thicknessScale, 1e-6)
    end
    local lv1Normal = visible_blades_for("p_lv1")
    assert.are.equal(3, #lv1Normal)
    for _, u in ipairs(lv1Normal) do
      assert.are.equal(220, u.color.r)
      assert.are.equal(235, u.color.g)
      assert.are.equal(255, u.color.b)
      assert.is_near(1.00, u.thicknessScale, 1e-6)
    end

    lv16Snap.attrs[Config.ATTRS.PROTECTED_END] = 13.0
    lv1Snap.attrs[Config.ATTRS.PROTECTED_END] = 13.0
    renderer:on_frame()

    local lv16Prot = visible_blades_for("p_lv16")
    assert.are.equal(3, #lv16Prot)
    for _, u in ipairs(lv16Prot) do
      assert.are.equal(210, u.color.r)
      assert.are.equal(245, u.color.g)
      assert.are.equal(255, u.color.b)
      assert.is_near(1.50 * 0.55, u.thicknessScale, 1e-6)
    end

    local lv1Prot = visible_blades_for("p_lv1")
    assert.are.equal(3, #lv1Prot)
    for _, u in ipairs(lv1Prot) do
      assert.are.equal(210, u.color.r)
      assert.are.equal(245, u.color.g)
      assert.are.equal(255, u.color.b)
      assert.is_near(1.00 * 0.55, u.thicknessScale, 1e-6)
    end
  end)

  it("保护末期剩余 <= 0.8s 时按高频离散脉冲在（青白、0.55×）与（常规刀具等级色、0.85×）间切换", function()
    local snap = make_alive_snapshot("p_pulse", 0.0, 0.0, 0.0, 0.0)
    snap.attrs[Config.ATTRS.LEVEL] = 11
    snap.attrs[Config.ATTRS.COUNT] = 3
    snap.attrs[Config.ATTRS.MASK] = 7
    snap.attrs[Config.ATTRS.PROTECTED_END] = 15.0

    local cHost = make_fake_client_host({
      start_time = 14.05,
      snapshots = { snap },
    })
    local renderer = BladeRenderer.new(cHost)

    for _, t in ipairs({ 14.05, 14.10, 14.15, 14.19 }) do
      cHost:set_time(t)
      renderer:on_frame()
      for _, u in ipairs(cHost:get_blade_units()) do
        assert.is_true(u.visible)
        assert.are.equal(210, u.color.r)
        assert.are.equal(245, u.color.g)
        assert.are.equal(255, u.color.b)
        assert.is_near(1.30 * 0.55, u.thicknessScale, 1e-6)
      end
    end

    local protectedStateFrames = 0
    local normalPulseFrames = 0
    local transitions = 0
    local prevPhase = nil

    for step = 0, 39 do
      local t = 14.20 + step * 0.02
      cHost:set_time(t)
      renderer:on_frame()

      local units = cHost:get_blade_units()
      assert.are.equal(3, #units)
      local framePhase = nil
      for _, u in ipairs(units) do
        assert.is_true(u.visible)
        local isProtectedLook = (u.color.r == 210 and u.color.g == 245 and u.color.b == 255
          and math.abs(u.thicknessScale - 1.30 * 0.55) < 1e-6)
        local isNormalPulseLook = (u.color.r == 190 and u.color.g == 90 and u.color.b == 255
          and math.abs(u.thicknessScale - 1.30 * 0.85) < 1e-6)
        assert.is_true(
          isProtectedLook or isNormalPulseLook,
          string.format("末期预警窗口内应严格落入离散两态，t=%.2f 实测 rgb=(%d,%d,%d) thick=%.4f",
            t, u.color.r, u.color.g, u.color.b, u.thicknessScale)
        )
        local phase = isProtectedLook and "protected" or "normal_pulse"
        if framePhase == nil then
          framePhase = phase
        else
          assert.are.equal(framePhase, phase)
        end
      end

      if framePhase == "protected" then
        protectedStateFrames = protectedStateFrames + 1
      else
        normalPulseFrames = normalPulseFrames + 1
      end
      if prevPhase ~= nil and prevPhase ~= framePhase then
        transitions = transitions + 1
      end
      prevPhase = framePhase
    end

    assert.is_true(protectedStateFrames > 0, "末期脉冲窗口内应观测到保护态（冰青白、0.55×）")
    assert.is_true(normalPulseFrames > 0, "末期脉冲窗口内应观测到常规脉冲态（等级原色、0.85×）")
    assert.is_true(transitions >= 4, "末期 0.8s 内应发生多次高频脉冲切换，实测=" .. tostring(transitions))
  end)

  it("保护到期瞬间、无敌优先（无敌 > 保护）与 hitstop 冻结期间均按实时 now 即时恢复常规配色与 1.0× 厚度", function()
    local localSnap = make_alive_snapshot("p_local", 0.0, 0.0, 0.0, 0.0)
    local targetSnap = make_alive_snapshot("p_target", 6.0, 0.0, 0.0, 0.0)
    targetSnap.attrs[Config.ATTRS.LEVEL] = 6
    targetSnap.attrs[Config.ATTRS.COUNT] = 3
    targetSnap.attrs[Config.ATTRS.MASK] = 7
    targetSnap.attrs[Config.ATTRS.PROTECTED_END] = 20.0
    targetSnap.attrs[Config.ATTRS.INVULNERABLE_END] = 0.0

    local cHost = make_fake_client_host({
      start_time = 15.0,
      local_user_id = "p_local",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      snapshots = { localSnap, targetSnap },
    })
    local renderer = BladeRenderer.new(cHost)

    local function assert_target_blades(expectedR, expectedG, expectedB, expectedThick)
      local count = 0
      for _, u in ipairs(cHost:get_blade_units()) do
        if u.visible and u.userId == "p_target" then
          count = count + 1
          assert.are.equal(expectedR, u.color.r)
          assert.are.equal(expectedG, u.color.g)
          assert.are.equal(expectedB, u.color.b)
          assert.is_near(expectedThick, u.thicknessScale, 1e-6)
        end
      end
      assert.are.equal(3, count)
    end

    local function last_fresnel_for(uid)
      local calls = cHost:get_fresnel_calls()
      for i = #calls, 1, -1 do
        if calls[i].userId == uid then
          return calls[i].mode
        end
      end
      return nil
    end

    renderer:on_frame()
    assert_target_blades(210, 245, 255, 1.15 * 0.55)
    assert.are.equal("protected", last_fresnel_for("p_target"))

    targetSnap.attrs[Config.ATTRS.INVULNERABLE_END] = 18.0
    renderer:on_frame()
    assert_target_blades(70, 180, 255, 1.15)
    assert.are.equal("shield", last_fresnel_for("p_target"))

    cHost:set_time(18.0)
    renderer:on_frame()
    assert_target_blades(210, 245, 255, 1.15 * 0.55)
    assert.are.equal("protected", last_fresnel_for("p_target"))

    cHost:set_time(19.55)
    targetSnap.attrs[Config.ATTRS.INVULNERABLE_END] = 19.8
    renderer:on_frame()
    assert_target_blades(70, 180, 255, 1.15)
    assert.are.equal("shield", last_fresnel_for("p_target"))

    targetSnap.attrs[Config.ATTRS.INVULNERABLE_END] = 0.0
    cHost:set_time(20.0)
    renderer:on_frame()
    assert_target_blades(70, 180, 255, 1.15)
    assert.are.equal("none", last_fresnel_for("p_target"))

    targetSnap.attrs[Config.ATTRS.PROTECTED_END] = 25.02
    cHost:set_time(25.00)
    renderer:on_combat_fx({ type = "player_kill", killerId = "p_local", victimId = "v1", multiKillCount = 1 }, 25.00)
    renderer:on_frame()
    assert.are.equal("protected", last_fresnel_for("p_target"))

    cHost:set_time(25.02)
    renderer:on_frame()
    assert.are.equal("none", last_fresnel_for("p_target"))
    assert_target_blades(70, 180, 255, 1.15)
  end)
end)
