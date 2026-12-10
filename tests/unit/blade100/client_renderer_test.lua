local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local BladeRenderer = require("client.world_fx.api").BladeRenderer
local ClientInit = require("client.app.api").Bootstrap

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
  it("视距 60m 内对 Alive 玩家池化渲染旋转刀阵并在离场/超距后零分配复用", function()
    local cHost = make_fake_client_host({
      start_time = 0.0,
      snapshots = {
        make_alive_snapshot("p1", 0.0, 0.0, 5.0),
        make_alive_snapshot("p2", 30.0, 0.0, 0.0),
      },
    })
    local renderer = BladeRenderer.new(cHost)

    renderer:on_frame()
    local units = cHost:get_created_units()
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

  it("Client Bootstrap renders synchronized Red Name Blade Ring radius on fast and fallback paths", function()
    for _, useFastPath in ipairs({ false, true }) do
      local redSnap = make_alive_snapshot("red", 0.0, 0.0, 0.0, 0.0)
      redSnap.attrs.B_BodyRadius = 0.9
      local normalSnap = make_alive_snapshot("normal", 0.0, 0.0, 0.0, 0.0)
      local cHost = make_fake_client_host({
        start_time = 0.0,
        snapshots = { redSnap, normalSnap },
      })
      if useFastPath then
        cHost.update_blade_unit_fast = function(unit, x, y, z, dirX, dirZ, length)
          unit.visible = true
          unit.fastSpec = { x = x, y = y, z = z, dirX = dirX, dirZ = dirZ, length = length }
        end
      end

      local frame
      ClientInit.start({
        clientHost = cHost,
        disableCoreGui = function() end,
        bindFrameUpdate = function(fn) frame = fn end,
        bindRemoteEvents = function() end,
        bindUseItem = function() end,
      })
      frame()
      local units = cHost:get_created_units()
      assert.are.equal(6, #units)
      if useFastPath then
        assert.is_near(0.9, units[1].fastSpec.x, 1e-9)
        assert.is_near(3.9, units[1].fastSpec.x + units[1].fastSpec.length, 1e-9)
        assert.is_near(0.6, units[4].fastSpec.x, 1e-9)
        assert.is_near(3.6, units[4].fastSpec.x + units[4].fastSpec.length, 1e-9)
      else
        assert.is_near(0.9, units[1].lastSpec.inX, 1e-9)
        assert.is_near(3.9, units[1].lastSpec.outX, 1e-9)
        assert.is_near(0.6, units[4].lastSpec.inX, 1e-9)
        assert.is_near(3.6, units[4].lastSpec.outX, 1e-9)
      end
      ClientInit.Destroy()
    end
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

    assert.is_nil(disabledCoreGui.RollButton)
    assert.is_true(disabledCoreGui.RushButton)
    assert.is_true(disabledCoreGui.LiftButton)
    assert.is_nil(disabledCoreGui.JumpButton)
    assert.are.equal(1, #frameCallbacks)
  end)

  it("Red Name entry uses the room banner event without duplicating a routine local tip", function()
    local remoteFx = nil
    local tips = {}
    local bannerEvents = {}
    ClientInit.start({
      clientHost = make_fake_client_host(),
      uiHost = {
        localUserId = "observer",
        show_tips = function(msg) tips[#tips + 1] = msg end,
        on_fx_event = function(ev) bannerEvents[#bannerEvents + 1] = ev end,
      },
      disableCoreGui = function() end,
      bindFrameUpdate = function() end,
      bindRemoteEvents = function(_, onFx) remoteFx = onFx end,
      bindUseItem = function() end,
    })

    remoteFx({ events = {
      {
        type = "red_name_enter",
        userId = "p1",
        nickname = "Alice",
        killStreak = 5,
        msg = "红名降临：Alice 达成5连杀！",
      },
    } })
    assert.are.equal(0, #tips)
    assert.are.equal(1, #bannerEvents)
    assert.are.equal("红名降临：Alice 达成5连杀！", bannerEvents[1].msg)
    ClientInit.Destroy()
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

describe("blade100 Round 2C: userdata skipBatchGetAttributes、本地角色重生缓存重建与事件驱动假人巡检", function()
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
        uiHost = {},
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
        uiHost = {},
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

  it("本地角色死亡置 nil 与重生切换后 sync_frame 自动断开旧监听并重绑新角色属性缓存", function()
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
    assert.are.equal("✕", fx.createdUiByName.label_bladeSlot_2.Text)

    lp.Character = nil
    fx.set_time(100.5)
    fx.frameSignal:Fire()
    assert.are.equal(0, char1.conn_count("B_Mask"))
    assert.are.equal(0, char1.conn_count("B_InvulnerableEnd"))

    lp.Character = char2
    fx.set_time(101.0)
    fx.frameSignal:Fire()
    assert.are.equal(1, char2.conn_count("B_Mask"))
    assert.are.equal("✕", fx.createdUiByName.label_bladeSlot_2.Text)
    assert.are.equal("✕", fx.createdUiByName.label_bladeSlot_4.Text)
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
        uiHost = {},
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
        uiHost = {},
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
  it("瞬态 White Flash 叠加于护盾/领跑者/减速常驻态之上并在到期自动还原，冷却期不重触发", function()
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
    assert.are.equal("hit_flash", cHost:get_fresnel_calls()[2].mode)
    assert.are.equal(20.0, snap.attrs.B_InvulnerableEnd)

    cHost:set_time(10.09)
    renderer:on_frame()
    assert.are.equal("shield", cHost:get_fresnel_calls()[3].mode)

    local callsBeforeCd = #cHost:get_fresnel_calls()
    cHost:set_time(10.12)
    renderer:on_combat_fx({ type = "player_hit", attackerId = "e1", victimId = "p1", damage = 12, maxHealth = 100 }, 10.12)
    renderer:on_frame()
    assert.are.equal(callsBeforeCd, #cHost:get_fresnel_calls())

    cHost:set_time(10.20)
    snap.attrs.B_InvulnerableEnd = 0.0
    snap.attrs.B_IsLeader = true
    renderer:on_frame()
    assert.are.equal("leader", cHost:get_fresnel_calls()[#cHost:get_fresnel_calls()].mode)

    renderer:on_combat_fx({ type = "player_hit", attackerId = "e1", victimId = "p1", damage = 12, maxHealth = 100 }, 10.20)
    renderer:on_frame()
    assert.are.equal("hit_flash", cHost:get_fresnel_calls()[#cHost:get_fresnel_calls()].mode)

    cHost:set_time(10.30)
    renderer:on_frame()
    assert.are.equal("leader", cHost:get_fresnel_calls()[#cHost:get_fresnel_calls()].mode)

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
    local scaleCalls = {}
    function cHost.apply_ice_visual_scale(iceId, sx, sy, sz, kind)
      scaleCalls[#scaleCalls + 1] = { iceId = iceId, sx = sx, sy = sy, sz = sz, kind = kind }
    end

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

  it("纯客户端 Local Hitstop 仅在本地击杀/断刀/重击时触发 45ms 冻结、结束后无缝恢复且冷却期内不卡死", function()
    local omega = math.rad(180)
    local snap = make_alive_snapshot("p1", 0.0, 0.0, 0.0, omega)
    local cHost = make_fake_client_host({
      start_time = 1.0,
      snapshots = { snap },
    })
    cHost.get_local_user_id = function() return "p1" end

    local renderer = BladeRenderer.new(cHost)
    renderer:on_frame()
    local unit0 = cHost:get_created_units()[1]
    local expectedAtOne = (omega * 1.0) % (math.pi * 2.0)
    assert.is_near(expectedAtOne, unit0.lastSpec.theta, 1e-6)

    cHost:set_time(1.02)
    renderer:on_combat_fx({ type = "player_kill", killerId = "e1", victimId = "e2" }, 1.02)
    assert.is_false(renderer:is_hitstop_active(1.02))

    cHost:set_time(1.03)
    renderer:on_combat_fx({ type = "player_hit", attackerId = "p1", victimId = "e1", damage = 10, maxHealth = 100 }, 1.03)
    assert.is_false(renderer:is_hitstop_active(1.03))

    cHost:set_time(1.10)
    renderer:on_combat_fx({ type = "player_hit", attackerId = "p1", victimId = "e1", damage = 30, maxHealth = 100 }, 1.10)
    assert.is_true(renderer:is_hitstop_active(1.10))
    assert.is_true(renderer:is_hitstop_active(1.14))

    local freezeTheta = (omega * 1.10) % (math.pi * 2.0)
    cHost:set_time(1.125)
    renderer:on_frame()
    assert.is_near(freezeTheta, unit0.lastSpec.theta, 1e-6)

    cHost:set_time(1.15)
    assert.is_false(renderer:is_hitstop_active(1.15))
    renderer:on_frame()
    assert.is_near((omega * 1.15) % (math.pi * 2.0), unit0.lastSpec.theta, 1e-6)

    cHost:set_time(1.20)
    renderer:on_combat_fx({ type = "player_kill", killerId = "p1", victimId = "e1" }, 1.20)
    assert.is_false(renderer:is_hitstop_active(1.20))

    cHost:set_time(1.40)
    renderer:on_combat_fx({ type = "player_kill", killerId = "p1", victimId = "e2" }, 1.40)
    assert.is_true(renderer:is_hitstop_active(1.40))
    assert.is_false(renderer:is_hitstop_active(1.45))

    cHost:set_time(1.70)
    renderer:on_combat_fx({ type = "blade_break", ownerId = "p1", attackerId = "e2" }, 1.70)
    assert.is_true(renderer:is_hitstop_active(1.70))
  end)

  it("构造注入 opts.getLeaderState 与 opts.onLeaderArrow 驱动榜首箭头，且仅从 clientHost 解析 localUserId", function()
    local cHost = make_fake_client_host({
      start_time = 5.0,
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      snapshots = {},
    })
    cHost.localUserId = "local_p1"

    local fallbackLeader = {
      userId = "leader_remote",
      x = 40.0,
      y = 2.0,
      z = 0.0,
      state = Config.PLAYER_STATE.ALIVE,
    }
    local arrowSpecs = {}
    local renderer = BladeRenderer.new(cHost, {
      getLeaderState = function()
        return fallbackLeader
      end,
      onLeaderArrow = function(spec)
        arrowSpecs[#arrowSpecs + 1] = spec
      end,
    })

    renderer:on_frame()
    assert.are.equal(1, #arrowSpecs)
    assert.is_true(arrowSpecs[1].visible)
    assert.is_near(40.0, arrowSpecs[1].distance, 1e-6)

    fallbackLeader = {
      userId = "local_p1",
      x = 0.0,
      y = 2.0,
      z = 0.0,
      state = Config.PLAYER_STATE.ALIVE,
    }
    renderer:on_frame()
    assert.are.equal(2, #arrowSpecs)
    assert.is_false(arrowSpecs[2].visible)

    local snapLeader = make_alive_snapshot("leader_live", 0.0, 25.0, 0.0)
    snapLeader.attrs.B_IsLeader = true
    cHost:set_snapshots({ snapLeader })
    renderer:on_frame()
    assert.are.equal(3, #arrowSpecs)
    assert.is_true(arrowSpecs[3].visible)
    assert.is_near(25.0, arrowSpecs[3].distance, 1e-6)

    local cHostNoUid = make_fake_client_host({ start_time = 2.0, snapshots = {} })
    local r2 = BladeRenderer.new(cHostNoUid)
    r2.hud = { host = { localUserId = "ghost_uid" } }
    r2:on_combat_fx({ type = "player_kill", killerId = "ghost_uid", victimId = "e2" }, 2.0)
    assert.is_false(r2:is_hitstop_active(2.0))
  end)

  it("逻辑半径与刀尖 Debug Visualization 默认关闭零分配；开启后精确对齐逻辑外径 rOut、刀尖与拼刀接触点并在关闭时全量回收复用", function()
    local snap = make_alive_snapshot("p1", 10.0, -4.0, 0.0, math.rad(90))
    snap.attrs.B_Count = 3
    snap.attrs.B_Mask = 5 -- slot 0 与 slot 2 存活
    snap.attrs.B_Len = 4.5
    snap.attrs.B_BodyRadius = 0.6

    local cHost = make_fake_client_host({
      start_time = 1.0,
      local_pos = { x = 10.0, y = 2.0, z = -4.0 },
      snapshots = { snap },
    })

    local debugUnits = {}
    cHost.create_debug_marker_unit = function()
      local u = { id = #debugUnits + 1, visible = false }
      debugUnits[#debugUnits + 1] = u
      return u
    end
    cHost.update_debug_marker_unit = function(u, x, y, z, sx, sy, sz, r, g, b)
      u.visible = true
      u.x, u.y, u.z = x, y, z
      u.sx, u.sy, u.sz = sx, sy, sz
      u.r, u.g, u.b = r, g, b
    end
    cHost.hide_debug_marker_unit = function(u)
      u.visible = false
    end

    local renderer = BladeRenderer.new(cHost)
    assert.is_false(renderer:is_hitbox_debug_enabled())
    renderer:on_frame()
    assert.are.equal(0, #debugUnits)

    renderer:set_hitbox_debug_enabled(true)
    assert.is_true(renderer:is_hitbox_debug_enabled())
    renderer:on_frame()

    -- 1 个中心点 + 16 个外圈点 + 2 个存活刀尖 = 19 个可见标点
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

    -- 校验每个外圈标点到玩家中心距离严格等于逻辑 rOut = bodyRadius + bladeLength
    local expectedROut = 0.6 + 4.5
    local expectedY = 2.0 + Config.BLADE_HEIGHT_OFFSET
    for _, u in ipairs(visibleRing) do
      local dist = math.sqrt((u.x - 10.0) ^ 2 + (u.z + 4.0) ^ 2)
      assert.is_near(expectedROut, dist, 1e-6)
      assert.is_near(expectedY, u.y, 1e-6)
    end

    -- 校验逻辑刀尖坐标与服务端 Geometry.blade_segment 精确一致，且尺寸覆盖 2 * contactOffset
    local baseTheta = Geometry.base_angle(Geometry.create_anchor(0.0, 0.0, math.rad(90)), 1.0)
    local seg0 = Geometry.blade_segment(10.0, 2.0, -4.0, Geometry.slot_angle(baseTheta, 0, 3), 0.6, 4.5)
    local seg2 = Geometry.blade_segment(10.0, 2.0, -4.0, Geometry.slot_angle(baseTheta, 2, 3), 0.6, 4.5)
    assert.is_near(seg0.outX, visibleTips[1].x, 1e-6)
    assert.is_near(seg0.outZ, visibleTips[1].z, 1e-6)
    assert.is_near(seg2.outX, visibleTips[2].x, 1e-6)
    assert.is_near(seg2.outZ, visibleTips[2].z, 1e-6)
    assert.is_true(visibleTips[1].sx >= Config.BLADE_CLASH_CONTACT_OFFSET * 2.0 - 1e-9)

    -- 收到 blade_clash FX 后标出 Contact Manifold 接触点，TTL 过期后自动隐藏回收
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

    -- 关闭后全部隐藏，再开启零分配复用对象池
    renderer:set_hitbox_debug_enabled(false)
    for _, u in ipairs(debugUnits) do
      assert.is_false(u.visible)
    end
    renderer:set_hitbox_debug_enabled(true)
    renderer:on_frame()
    assert.are.equal(peakCreated, #debugUnits)
  end)
end)
