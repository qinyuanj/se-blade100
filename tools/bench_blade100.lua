-- 《百人转刀大比拼》服务端与客户端性能基准测试工具（零外部依赖，确定性可复跑）
-- 用法：
--   lua tools/bench_blade100.lua [--mode all|server|client|profile] [--runs 7] [--ticks 60] [--frames 120]

local function setup_package_path()
  local sep = package.config:sub(1, 1)
  local add = "./?.lua;./?/init.lua"
  if sep == "\\" then
    add = ".\\?.lua;.\\?\\init.lua;./?.lua;./?/init.lua"
  end
  package.path = add .. ";" .. package.path
end
setup_package_path()

local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Protocol = require("common.protocol.api").Protocol
local Combat = require("server.combat_arena.api").Combat
local LootDrop = require("server.combat_arena.api").LootDrop
local Rng = require("server.core.api").Rng
local Runtime = require("server.app.api").Runtime
local SeHost = require("server.app.api").SeHost
local BladeRenderer = require("client.world_fx.api").BladeRenderer
local ClientInit = require("client.app.api").Bootstrap

local function parse_args(argv)
  local opts = {
    mode = "all",
    runs = 7,
    ticks = 60,
    frames = 120,
  }
  local i = 1
  while i <= #argv do
    local a = argv[i]
    if a == "--mode" and argv[i + 1] then
      opts.mode = argv[i + 1]
      i = i + 2
    elseif a == "--runs" and argv[i + 1] then
      opts.runs = math.max(1, tonumber(argv[i + 1]) or 7)
      i = i + 2
    elseif a == "--ticks" and argv[i + 1] then
      opts.ticks = math.max(1, tonumber(argv[i + 1]) or 60)
      i = i + 2
    elseif a == "--frames" and argv[i + 1] then
      opts.frames = math.max(1, tonumber(argv[i + 1]) or 120)
      i = i + 2
    else
      i = i + 1
    end
  end
  return opts
end

local function median_and_range(values)
  local copy = {}
  for i = 1, #values do
    copy[i] = values[i]
  end
  table.sort(copy)
  local n = #copy
  local med
  if n % 2 == 1 then
    med = copy[(n + 1) / 2]
  else
    med = (copy[n / 2] + copy[n / 2 + 1]) * 0.5
  end
  return med, copy[1], copy[n]
end

local function make_signal()
  local handlers = {}
  return {
    Connect = function(_, fn)
      handlers[#handlers + 1] = fn
      local active = true
      return {
        Disconnect = function()
          if not active then
            return
          end
          active = false
          for i = #handlers, 1, -1 do
            if handlers[i] == fn then
              table.remove(handlers, i)
              break
            end
          end
        end,
      }
    end,
    Fire = function(_, ...)
      for i = 1, #handlers do
        handlers[i](...)
      end
    end,
    _count = function()
      return #handlers
    end,
  }
end

-- ============================================================================
-- 服务端基准构造（SeHost + Runtime 完整 30Hz 权威仿真）
-- ============================================================================
local function make_server_mock_env(counters)
  local serverTime = 100.0
  local playerById = {}
  local dummyContainer = nil

  local env = {}
  env.Enums = {
    ControllerStateType = {
      EggyLiftStart = "EggyLiftStart",
      Climbing = "Climbing",
      EggyRush = "EggyRush",
      EggyRoll = "EggyRoll",
      Jumping = "Jumping",
    },
    RaycastFilterType = { Exclude = 0 },
    BodyType = { Static = 1 },
  }
  env.Vector3 = {
    New = function(x, y, z)
      counters.vec3New = counters.vec3New + 1
      return { x = x, y = y, z = z }
    end,
  }
  env.Color3 = {
    FromRGB = function(r, g, b)
      return { r = r, g = g, b = b }
    end,
  }
  env.CFrame = {
    New = function(x, y, z)
      return { x = x, y = y, z = z }
    end,
  }
  env.RemoteEvent = {
    New = function(name)
      return {
        name = name,
        FireAllClients = function(_, payload)
          counters.fireAll = counters.fireAll + 1
          if payload and payload.events then
            counters.fxEvents = counters.fxEvents + #payload.events
            for i = 1, #payload.events do
              local ev = payload.events[i]
              local t = ev.type
              if t == "blade_clash" then
                counters.clashes = counters.clashes + 1
              elseif t == "player_hit" then
                counters.bodyHits = counters.bodyHits + 1
              elseif t == "player_kill" then
                counters.kills = counters.kills + 1
              elseif t == "ice_hit" then
                counters.iceHits = counters.iceHits + 1
              elseif t == "ice_break" then
                counters.iceBreaks = counters.iceBreaks + 1
              elseif t == "soul_orb_pickup" then
                counters.soulPickups = counters.soulPickups + 1
              end
            end
          end
        end,
        FireClient = function(_, _, _)
          counters.fireClient = counters.fireClient + 1
        end,
      }
    end,
  }

  local function make_unit(unitType, props)
    counters.createUnit = counters.createUnit + 1
    local pos = (props and props.Position) or { x = 0, y = Config.SPAWN_DEFAULT_Y, z = 0 }
    local attrs = {}
    local unit = {
      unitType = unitType,
      Name = props and props.Name or unitType,
      Parent = props and props.Parent or nil,
      Visible = true,
      ModelVisible = true,
      ModelAlpha = 1.0,
      destroyed = false,
      Controller = {
        ClimbEnabled = true,
        LiftedEnabled = true,
        MaxHealth = 100,
        Health = 100,
        WalkSpeed = 6.0,
        SetStateEnabled = function()
          counters.setStateEnabled = counters.setStateEnabled + 1
        end,
      },
      GetPosition = function()
        counters.getPos = counters.getPos + 1
        return pos
      end,
      SetPosition = function(_, v)
        counters.setPos = counters.setPos + 1
        pos = { x = v.x, y = v.y, z = v.z }
      end,
      GetYaw = function()
        return 0.0
      end,
      SetAttribute = function(_, k, v)
        counters.setAttr = counters.setAttr + 1
        attrs[k] = v
      end,
      GetAttribute = function(_, k)
        counters.getAttr = counters.getAttr + 1
        return attrs[k]
      end,
      EnableFresnelEffect = function()
        counters.fresnel = counters.fresnel + 1
      end,
      PivotTo = function(_, cf)
        counters.pivotTo = counters.pivotTo + 1
        pos = { x = cf.x or 0, y = cf.y or 0, z = cf.z or 0 }
      end,
      Destroy = function(self)
        self.destroyed = true
      end,
      _attrs = attrs,
    }
    return unit
  end

  local world = {
    GetServerTime = function()
      return serverTime
    end,
    FindFirstChild = function(_, name)
      if name == Config.GM_DUMMY_CONTAINER_NAME then
        return dummyContainer
      end
      return nil
    end,
    CreateUnit = function(_, unitType, props)
      local u = make_unit(unitType, props)
      if unitType == "Folder" and props and props.Name == Config.GM_DUMMY_CONTAINER_NAME then
        dummyContainer = u
      end
      return u
    end,
  }

  local playersService = {
    GetPlayers = function()
      local out = {}
      for _, p in pairs(playerById) do
        out[#out + 1] = p
      end
      return out
    end,
    GetPlayerByUserId = function(_, uid)
      return playerById[uid]
    end,
  }

  local services = {
    World = world,
    Players = playersService,
    PhysicsService = { Raycast = function() return nil end },
    RunService = {},
  }

  env.game = {
    GetService = function(_, name)
      return services[name]
    end,
    BindToClose = function() end,
  }

  local function add_real_player(uid, x, z)
    local char = make_unit("EggyUnit", {
      Name = "Player_" .. tostring(uid),
      Position = { x = x, y = Config.SPAWN_DEFAULT_Y, z = z },
    })
    local playerObj = {
      UserId = uid,
      Character = char,
      GetName = function() return "P_" .. tostring(uid) end,
    }
    playerById[uid] = playerObj
    return playerObj, char
  end

  return env, {
    set_time = function(t) serverTime = t end,
    get_time = function() return serverTime end,
    add_real_player = add_real_player,
    playerById = playerById,
  }
end

local function build_server_scenario(spec)
  local counters = {
    vec3New = 0, fireAll = 0, fireClient = 0, fxEvents = 0,
    clashes = 0, bodyHits = 0, kills = 0, iceHits = 0, iceBreaks = 0, soulPickups = 0,
    createUnit = 0, getPos = 0, setPos = 0, setAttr = 0, getAttr = 0,
    fresnel = 0, pivotTo = 0, setStateEnabled = 0,
  }
  local env, ctrl = make_server_mock_env(counters)
  local host = SeHost.create(env)
  local rng = Rng.new(20261205)
  host.rand = rng.nextFloat

  local rt = Runtime.new(host)

  -- 1. 构造真实玩家（成团分布在多个交战簇中，满配 8 刀 + 7m 刀长 + 270deg/s 转速，无保护罩）
  local clusterCount = spec.clusters or 5
  local totalPlayers = spec.realPlayers + spec.dummies
  local function cluster_pos(idx)
    local c = (idx - 1) % clusterCount
    local inCluster = math.floor((idx - 1) / clusterCount)
    local cx = -120.0 + c * 60.0
    local cz = ((c % 2 == 0) and -40.0 or 40.0)
    local angle = (inCluster * 2.399963229728653)
    local rad = 3.5 + (inCluster % 6) * 2.6
    return cx + math.cos(angle) * rad, cz + math.sin(angle) * rad
  end

  for i = 1, spec.realPlayers do
    local uid = string.format("u_%03d", i)
    local x, z = cluster_pos(i)
    local pObj = ctrl.add_real_player(uid, x, z)
    host._trackedPlayers[uid] = pObj
    host._trackedChars[uid] = pObj.Character
    rt:on_player_join(uid, "Player" .. i)
    local p = rt.players[uid]
    p.runStats.lv = 7
    p.runStats.cnt = 5
    p.runStats.spd = 6
    p.runStats.len = 4
    p.runStats.hp = 8
    p.stats = require("common.kernel.api").Stats.compute(p.permStats, p.runStats, false)
    p.health = p.stats.maxHealth
    require("common.kernel.api").Stats.refill_blades(p)
    p.anchor = Geometry.create_anchor(100.0, (i * 0.37) % (math.pi * 2), p.stats.bladeSpeedRad)
    p.shieldEnd = 0.0
    host.teleport_player(uid, x, Config.SPAWN_DEFAULT_Y, z)
    rt:_sync_player(p, 100.0)
  end

  -- 2. 构造沙盒满配巡逻假人
  for i = 1, spec.dummies do
    local globalIdx = spec.realPlayers + i
    local uid = Config.GM_DUMMY_PREFIX .. string.format("%03d", i)
    local x, z = cluster_pos(globalIdx)
    host.create_dummy_unit(uid, "Dummy" .. i, x, Config.SPAWN_DEFAULT_Y, z)
    local p = {
      userId = uid,
      name = "Dummy" .. i,
      isDummy = true,
      patrolEnabled = (i % 2 == 0),
      patrolPhase = i * 0.25,
      patrolOrigin = { x = x, y = Config.SPAWN_DEFAULT_Y, z = z },
      state = Config.PLAYER_STATE.ALIVE,
      permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
      runStats = { lv = 7, cnt = 5, spd = 6, len = 4, move = 0, hp = 8 },
      permRespawnCharmCount = 0,
      stats = nil,
      health = 0,
      blades = {},
      anchor = nil,
      shieldEnd = 0.0,
      stunEnd = 0.0,
      slowEnd = 0.0,
      heldItem = "",
      isLeader = false,
      reforgeEnd = 0.0,
      killCount = 0,
      respawnCount = 0,
    }
    p.stats = require("common.kernel.api").Stats.compute(p.permStats, p.runStats, false)
    p.health = p.stats.maxHealth
    require("common.kernel.api").Stats.refill_blades(p)
    p.anchor = Geometry.create_anchor(100.0, (globalIdx * 0.53) % (math.pi * 2), p.stats.bladeSpeedRad)
    rt.players[uid] = p
    rt.dummyCount = rt.dummyCount + 1
    rt:_sync_player(p, 100.0)
  end

  -- 3. 铺满冰块
  for i = 1, spec.iceCount do
    local id = "ice_" .. tostring(i)
    local gx = -170.0 + ((i - 1) % 15) * 24.0
    local gz = -165.0 + math.floor((i - 1) / 15) * 22.0
    local kind = (i % 5 == 0) and Config.ICE_KIND.RARE or Config.ICE_KIND.NORMAL
    local maxHp = (kind == Config.ICE_KIND.RARE) and Config.ICE_RARE_HP or Config.ICE_NORMAL_HP
    rt.iceBlocks[id] = {
      id = id, kind = kind, x = gx, y = Config.SPAWN_DEFAULT_Y, z = gz, hp = maxHp, maxHp = maxHp,
    }
    rt.iceBlockCount = rt.iceBlockCount + 1
    rt.nextIceId = i
    host.upsert_ice_block(id, kind, gx, Config.SPAWN_DEFAULT_Y, gz, maxHp, maxHp)
  end

  -- 4. 铺满世界掉落物
  for i = 1, spec.orbCount do
    local id = "drop_bench_" .. tostring(i)
    local ox = -120.0 + ((i - 1) % 8) * 35.0
    local oz = (i <= 8) and -35.0 or 35.0
    local upgradeType, rewardId = LootDrop.roll_random_upgrade(rt.host.rand)
    rt:_spawn_world_drop({
      id = id,
      source = "kill",
      rewardKind = "upgrade",
      rewardId = rewardId,
      rewardType = upgradeType,
      x = ox,
      y = Config.SPAWN_DEFAULT_Y,
      z = oz,
      pickupLockSec = 0.0,
      ttlSec = 200.0,
    }, 0.0, nil)
  end

  -- 重置计数器，仅测量稳态 tick 阶段
  for k in pairs(counters) do
    counters[k] = 0
  end

  return rt, ctrl, counters, totalPlayers
end

local function compute_server_checksum(rt)
  local bladesDurSum = 0
  local hpSum = 0
  local aliveCount = 0
  for _, p in pairs(rt.players) do
    if p.state == Config.PLAYER_STATE.ALIVE then
      aliveCount = aliveCount + 1
      hpSum = hpSum + (p.health or 0)
      for i = 1, p.stats.bladeCount do
        bladesDurSum = bladesDurSum + (p.blades[i] or 0)
      end
    end
  end
  return string.format("alive=%d hp=%d dur=%d ice=%d orbs=%d",
    aliveCount, hpSum, bladesDurSum, rt.iceBlockCount, rt:get_world_drop_count())
end

local function run_server_sample(spec, ticks)
  local rt, ctrl, counters = build_server_scenario(spec)
  collectgarbage("collect")
  local memBefore = collectgarbage("count")
  local t0 = os.clock()
  local errors = 0
  local now = ctrl.get_time()
  for _ = 1, ticks do
    now = now + Config.FIXED_DT
    ctrl.set_time(now)
    local ok = pcall(rt.on_step, rt, Config.FIXED_DT)
    if not ok then
      errors = errors + 1
    end
  end
  local elapsedMs = (os.clock() - t0) * 1000.0
  local memDeltaKB = collectgarbage("count") - memBefore
  return {
    msPerTick = elapsedMs / ticks,
    totalMs = elapsedMs,
    memDeltaKB = memDeltaKB,
    errors = errors,
    counters = counters,
    checksum = compute_server_checksum(rt),
  }
end

-- ============================================================================
-- 客户端基准构造（ClientInit.start 完整 60fps 帧循环 + SE 宿主适配 + 渲染器 + HUD）
-- ============================================================================
local function make_cframe_lib(counters)
  local CFrameMT = {}
  CFrameMT.__index = CFrameMT

  local function new_cf(x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22)
    counters.cframeNew = counters.cframeNew + 1
    return setmetatable({
      x = x or 0, y = y or 0, z = z or 0,
      r00 = r00 or 1, r01 = r01 or 0, r02 = r02 or 0,
      r10 = r10 or 0, r11 = r11 or 1, r12 = r12 or 0,
      r20 = r20 or 0, r21 = r21 or 0, r22 = r22 or 1,
    }, CFrameMT)
  end

  function CFrameMT.__mul(a, b)
    counters.cframeMul = counters.cframeMul + 1
    return new_cf(
      a.x + a.r00 * b.x + a.r01 * b.y + a.r02 * b.z,
      a.y + a.r10 * b.x + a.r11 * b.y + a.r12 * b.z,
      a.z + a.r20 * b.x + a.r21 * b.y + a.r22 * b.z,
      a.r00 * b.r00 + a.r01 * b.r10 + a.r02 * b.r20,
      a.r00 * b.r01 + a.r01 * b.r11 + a.r02 * b.r21,
      a.r00 * b.r02 + a.r01 * b.r12 + a.r02 * b.r22,
      a.r10 * b.r00 + a.r11 * b.r10 + a.r12 * b.r20,
      a.r10 * b.r01 + a.r11 * b.r11 + a.r12 * b.r21,
      a.r10 * b.r02 + a.r11 * b.r12 + a.r12 * b.r22,
      a.r20 * b.r00 + a.r21 * b.r10 + a.r22 * b.r20,
      a.r20 * b.r01 + a.r21 * b.r11 + a.r22 * b.r21,
      a.r20 * b.r02 + a.r21 * b.r12 + a.r22 * b.r22
    )
  end

  local CFrame = {}
  function CFrame.New(a, b, c, r00, r01, r02, r10, r11, r12, r20, r21, r22)
    if type(a) == "table" then
      return new_cf(a.x, a.y, a.z)
    end
    return new_cf(a, b, c, r00, r01, r02, r10, r11, r12, r20, r21, r22)
  end

  function CFrame.FromEulerAnglesXYZ(rx, ry, rz)
    local cx, sx = math.cos(rx), math.sin(rx)
    local cy, sy = math.cos(ry), math.sin(ry)
    local cz, sz = math.cos(rz), math.sin(rz)
    return new_cf(
      0, 0, 0,
      cy * cz, -cy * sz, sy,
      cx * sz + sx * sy * cz, cx * cz - sx * sy * sz, -sx * cy,
      sx * sz - cx * sy * cz, sx * cz + cx * sy * sz, cx * cy
    )
  end

  function CFrame.LookAlong(at, dir, up)
    counters.lookAlong = counters.lookAlong + 1
    local fx, fy, fz = dir.x or 0, dir.y or 0, dir.z or 1
    local fl = math.sqrt(fx * fx + fy * fy + fz * fz)
    if fl > 1e-9 then
      fx, fy, fz = fx / fl, fy / fl, fz / fl
    else
      fx, fy, fz = 0, 0, 1
    end
    local zx, zy, zz = -fx, -fy, -fz
    local ux, uy, uz = (up and up.x or 0), (up and up.y or 1), (up and up.z or 0)
    -- right = normalize(up x z)
    local rx = uy * zz - uz * zy
    local ry = uz * zx - ux * zz
    local rz = ux * zy - uy * zx
    local rl = math.sqrt(rx * rx + ry * ry + rz * rz)
    if rl > 1e-9 then
      rx, ry, rz = rx / rl, ry / rl, rz / rl
    else
      rx, ry, rz = 1, 0, 0
    end
    -- trueUp = z x right
    local tux = zy * rz - zz * ry
    local tuy = zz * rx - zx * rz
    local tuz = zx * ry - zy * rx
    return new_cf(at.x, at.y, at.z, rx, tux, zx, ry, tuy, zy, rz, tuz, zz)
  end

  return CFrame
end

local function make_client_mock_env(spec, counters)
  local serverTime = 100.0
  local frameUpdate = make_signal()
  local worldChildAdded = make_signal()
  local worldChildRemoved = make_signal()
  local stateEventSignal = make_signal()
  local fxEventSignal = make_signal()

  local env = {}
  env.Vector2 = {
    New = function(x, y)
      return { x = x, y = y }
    end,
  }
  env.Vector3 = {
    New = function(x, y, z)
      counters.vec3New = counters.vec3New + 1
      return { x = x, y = y, z = z }
    end,
  }
  env.Color3 = {
    FromRGB = function(r, g, b)
      counters.color3New = counters.color3New + 1
      return { r = r, g = g, b = b }
    end,
  }
  env.CFrame = make_cframe_lib(counters)
  env.Enums = {
    CoreGuiType = {
      RollButton = 1, RushButton = 2, LiftButton = 3, BattleButton = 4,
    },
    KeyCode = { E = 1, G = 2 },
  }
  env.RemoteEvent = {
    New = function(name)
      if name == Config.EVENTS.STATE then
        return { OnClientEvent = stateEventSignal }
      elseif name == Config.EVENTS.FX then
        return { OnClientEvent = fxEventSignal }
      end
      return { FireServer = function() end, OnClientEvent = make_signal() }
    end,
  }

  local function make_char(uid, x, z, isDummy, attrsInit)
    local pos = { x = x, y = Config.SPAWN_DEFAULT_Y, z = z }
    local attrs = {}
    for k, v in pairs(attrsInit) do
      attrs[k] = v
    end
    local attrSignals = {}
    local char = {
      Name = isDummy and ("Dummy_" .. tostring(uid)) or ("Player_" .. tostring(uid)),
      Parent = true,
      destroyed = false,
      GetPosition = function()
        counters.getPos = counters.getPos + 1
        return pos
      end,
      GetAttribute = function(_, k)
        counters.getAttr = counters.getAttr + 1
        return attrs[k]
      end,
      SetAttribute = function(_, k, v)
        attrs[k] = v
        local sig = attrSignals[k]
        if sig then
          sig:Fire(v)
        end
      end,
      GetAttributeChangedSignal = function(_, k)
        local sig = attrSignals[k]
        if not sig then
          sig = make_signal()
          attrSignals[k] = sig
        end
        return sig
      end,
      EnableFresnelEffect = function()
        counters.fresnel = counters.fresnel + 1
      end,
      _pos = pos,
    }
    return char
  end

  local playersList = {}
  local playerById = {}
  local dummyUnits = {}
  local renderUnits = {}

  local function make_attrs(idx, isLeader, hasHeld, isDummy, uid)
    local attrs = {
      [Config.ATTRS.ANCHOR_TIME] = 100.0,
      [Config.ATTRS.ANCHOR_THETA] = (idx * 0.41) % (math.pi * 2),
      [Config.ATTRS.OMEGA] = math.rad(270),
      [Config.ATTRS.COUNT] = 8,
      [Config.ATTRS.LENGTH] = 7.0,
      [Config.ATTRS.LEVEL] = 8,
      [Config.ATTRS.MASK] = 255,
      [Config.ATTRS.SHIELD_END] = 0.0,
      [Config.ATTRS.STUN_END] = 0.0,
      [Config.ATTRS.SLOW_END] = 0.0,
      [Config.ATTRS.HELD_ITEM] = hasHeld and Config.HELD_ITEM.SNOWBALL or "",
      [Config.ATTRS.IS_LEADER] = isLeader == true,
      [Config.ATTRS.STATE] = Config.PLAYER_STATE.ALIVE,
      [Config.ATTRS.REFORGE_END] = 0.0,
    }
    if isDummy then
      attrs[Config.ATTRS.IS_DUMMY] = true
      attrs[Config.ATTRS.DUMMY_ID] = uid
      attrs[Config.ATTRS.DUMMY_PATROL] = true
    end
    return attrs
  end

  -- 本地玩家在 (0, 2, 0)
  for i = 1, spec.realPlayers do
    local uid = string.format("p_%03d", i)
    local x, z = 0.0, 0.0
    if i > 1 then
      local inView = (i <= spec.inViewReal)
      local dist = inView and (8.0 + ((i - 2) * 4.7) % 45.0) or (75.0 + ((i - 2) * 13.0) % 90.0)
      local ang = i * 2.399963229728653
      x = math.cos(ang) * dist
      z = math.sin(ang) * dist
    end
    local char = make_char(uid, x, z, false, make_attrs(i, i == 2, (i % 3 == 0), false, uid))
    local pObj = {
      UserId = uid,
      Character = char,
      PlayerGui = {},
    }
    playersList[#playersList + 1] = pObj
    playerById[uid] = pObj
  end

  for i = 1, spec.dummies do
    local uid = Config.GM_DUMMY_PREFIX .. string.format("%03d", i)
    local inView = (i <= spec.inViewDummies)
    local dist = inView and (10.0 + (i * 1.9) % 46.0) or (70.0 + (i * 11.3) % 105.0)
    local ang = (spec.realPlayers + i) * 2.399963229728653
    local x = math.cos(ang) * dist
    local z = math.sin(ang) * dist
    local unit = make_char(uid, x, z, true, make_attrs(spec.realPlayers + i, false, (i % 10 == 0), true, uid))
    dummyUnits[#dummyUnits + 1] = unit
  end

  local dummyContainer = {
    Name = Config.GM_DUMMY_CONTAINER_NAME,
    Parent = true,
    ChildAdded = make_signal(),
    ChildRemoved = make_signal(),
    GetChildren = function()
      counters.getChildren = counters.getChildren + 1
      return dummyUnits
    end,
  }
  for i = 1, #dummyUnits do
    dummyUnits[i].Parent = dummyContainer
  end

  local world = {
    ChildAdded = worldChildAdded,
    ChildRemoved = worldChildRemoved,
    GetServerTime = function()
      return serverTime
    end,
    FindFirstChild = function(_, name)
      counters.findFirstChild = counters.findFirstChild + 1
      if name == Config.GM_DUMMY_CONTAINER_NAME then
        return dummyContainer
      end
      return nil
    end,
    GetChildren = function()
      counters.getChildren = counters.getChildren + 1
      return { dummyContainer }
    end,
    CreateUnit = function(_, unitType, props)
      counters.createUnit = counters.createUnit + 1
      local u = {
        unitType = unitType,
        ModelVisible = props and props.ModelVisible or false,
        Scale = props and props.Scale or nil,
        ModelColor1 = nil,
        Parent = true,
        lastCf = nil,
        PivotTo = function(self, cf)
          counters.pivotTo = counters.pivotTo + 1
          self.lastCf = cf
        end,
        Destroy = function(self)
          self.Parent = nil
        end,
      }
      renderUnits[#renderUnits + 1] = u
      return u
    end,
  }

  local playersService = {
    LocalPlayer = playersList[1],
    GetPlayers = function()
      counters.getPlayers = counters.getPlayers + 1
      return playersList
    end,
    GetPlayerByUserId = function(_, uid)
      return playerById[uid]
    end,
  }

  local cameraService = {
    ViewportSize = { x = 1280, y = 720 },
    WorldToScreenPoint = function(_, v)
      counters.worldToScreen = counters.worldToScreen + 1
      return { x = 640 + v.x * 4, y = 360 + v.z * 4, z = 1.0 }
    end,
  }

  local services = {
    World = world,
    Players = playersService,
    CameraService = cameraService,
    RunService = {
      IsStudio = function() return true end,
      FrameUpdate = frameUpdate,
    },
    StarterGui = {
      SetCoreGuiEnabled = function() end,
      ShowTips = function() end,
    },
    UserInputService = {
      InputBegan = make_signal(),
    },
  }

  env.game = {
    GetService = function(_, name)
      counters.getService = counters.getService + 1
      return services[name]
    end,
  }

  return env, {
    set_time = function(t) serverTime = t end,
    get_time = function() return serverTime end,
    step_frame = function() frameUpdate:Fire() end,
    fire_state = function(p) stateEventSignal:Fire(p) end,
    fire_fx = function(p) fxEventSignal:Fire(p) end,
    renderUnits = renderUnits,
    playersList = playersList,
    dummyUnits = dummyUnits,
  }
end

local function compute_client_checksum(renderUnits)
  local visibleCount = 0
  local sumX, sumY, sumZ, sumR = 0.0, 0.0, 0.0, 0.0
  for i = 1, #renderUnits do
    local u = renderUnits[i]
    if u.ModelVisible and u.lastCf then
      visibleCount = visibleCount + 1
      local cf = u.lastCf
      sumX = sumX + (cf.x or 0)
      sumY = sumY + (cf.y or 0)
      sumZ = sumZ + (cf.z or 0)
      sumR = sumR + (cf.r00 or 0) + (cf.r02 or 0) + (cf.r20 or 0) + (cf.r22 or 0)
    end
  end
  return string.format("vis=%d pos=(%.2f,%.2f,%.2f) rot=%.2f",
    visibleCount, sumX, sumY, sumZ, sumR)
end

local function run_client_sample(spec, frames)
  local counters = {
    vec3New = 0, color3New = 0, cframeNew = 0, cframeMul = 0, lookAlong = 0,
    getPos = 0, getAttr = 0, fresnel = 0, getChildren = 0, findFirstChild = 0,
    createUnit = 0, pivotTo = 0, getPlayers = 0, worldToScreen = 0, getService = 0,
  }
  local env, ctrl = make_client_mock_env(spec, counters)
  local renderer = ClientInit.start({
    env = env,
    isStudio = true,
  })

  -- 预热 1 帧完成渲染单元池创建
  ctrl.step_frame()
  -- 重置计数器仅测稳态帧
  for k in pairs(counters) do
    counters[k] = 0
  end

  collectgarbage("collect")
  local memBefore = collectgarbage("count")
  local t0 = os.clock()
  local errors = 0
  local now = ctrl.get_time()
  local dt = 1.0 / 60.0
  for f = 1, frames do
    now = now + dt
    ctrl.set_time(now)
    -- 模拟部分玩家轻微移动
    local p2 = ctrl.playersList[2]
    if p2 and p2.Character and p2.Character._pos then
      p2.Character._pos.x = p2.Character._pos.x + 0.02
    end
    local ok = pcall(ctrl.step_frame)
    if not ok then
      errors = errors + 1
    end
  end
  local elapsedMs = (os.clock() - t0) * 1000.0
  local memDeltaKB = collectgarbage("count") - memBefore
  local checksum = compute_client_checksum(ctrl.renderUnits)
  renderer.destroy()
  return {
    msPerFrame = elapsedMs / frames,
    totalMs = elapsedMs,
    memDeltaKB = memDeltaKB,
    errors = errors,
    counters = counters,
    checksum = checksum,
  }
end

-- ============================================================================
-- 子阶段热点剖析（仅 --mode profile 使用，回答 "Why not double?"）
-- ============================================================================
local function run_profile(ticks, frames)
  print("=== SERVER PROFILE (100p combat, " .. tostring(ticks) .. " ticks) ===")
  local rt, ctrl = build_server_scenario({
    realPlayers = 20, dummies = 80, clusters = 5, iceCount = 220, orbCount = 16,
  })
  local stages = {
    dummy_patrol = 0, ice_combat = 0, pvp_combat = 0,
    soul_orb = 0, status_timers = 0, expire_orbs = 0, refill_and_misc = 0,
  }
  local now = ctrl.get_time()
  for _ = 1, ticks do
    now = now + Config.FIXED_DT
    ctrl.set_time(now)
    rt.tick = rt.tick + 1
    local fxEvents = {}
    local t0 = os.clock()
    rt:_step_dummy_patrol(now)
    local t1 = os.clock()
    rt:_step_ice_combat(now, fxEvents)
    local t2 = os.clock()
    local deaths = rt:_step_pvp_combat(now, fxEvents)
    local t3 = os.clock()
    rt:_step_world_drop_pickups(now, fxEvents)
    local t4 = os.clock()
    if deaths then
      for _, d in ipairs(deaths) do
        local vs = d.victimSnap
        rt:_spawn_kill_drops(vs.player, vs.x, vs.y, vs.z, now, fxEvents)
      end
    end
    rt:_step_status_timers(now, fxEvents)
    local t5 = os.clock()
    rt:_expire_world_drops(now)
    local t6 = os.clock()
    rt.iceRefillTicks = rt.iceRefillTicks + 1
    if rt.iceRefillTicks >= Config.ICE_REFILL_TICKS then
      rt.iceRefillTicks = 0
      rt:_refill_ice_blocks()
    end
    if #fxEvents > 0 then
      rt.host.broadcast_fx(fxEvents)
    end
    local t7 = os.clock()
    stages.dummy_patrol = stages.dummy_patrol + (t1 - t0)
    stages.ice_combat = stages.ice_combat + (t2 - t1)
    stages.pvp_combat = stages.pvp_combat + (t3 - t2)
    stages.soul_orb = stages.soul_orb + (t4 - t3)
    stages.status_timers = stages.status_timers + (t5 - t4)
    stages.expire_orbs = stages.expire_orbs + (t6 - t5)
    stages.refill_and_misc = stages.refill_and_misc + (t7 - t6)
  end
  local total = 0
  for _, v in pairs(stages) do total = total + v end
  for k, v in pairs(stages) do
    print(string.format("  %-18s : %7.3f ms/tick (%5.1f%%)",
      k, v * 1000 / ticks, total > 0 and (v / total * 100) or 0))
  end

  -- 细分 PvP 内部子阶段
  local rt2, ctrl2 = build_server_scenario({
    realPlayers = 20, dummies = 80, clusters = 5, iceCount = 220, orbCount = 16,
  })
  local tSnap, tNeigh, tClash, tBody = 0, 0, 0, 0
  local pairCountSum = 0
  local now2 = ctrl2.get_time()
  for tick = 1, ticks do
    now2 = now2 + Config.FIXED_DT
    ctrl2.set_time(now2)
    local a0 = os.clock()
    local snaps = {}
    local tPrev = now2 - Config.FIXED_DT
    for _, p in pairs(rt2.players) do
      if p.state == Config.PLAYER_STATE.ALIVE then
        local px, py, pz = rt2.host.get_player_position(p.userId)
        if px ~= nil then
          snaps[#snaps + 1] = {
            player = p, userId = p.userId, x = px, y = py or 2.0, z = pz,
            thetaPrev = Geometry.base_angle(p.anchor, tPrev),
            dTheta = p.anchor.omegaRad * Config.FIXED_DT,
            rIn = p.stats.bodyRadius, rOut = p.stats.bodyRadius + p.stats.bladeLength,
          }
        end
      end
    end
    local a1 = os.clock()
    local pairsList = Combat.collect_neighbor_pairs_flat(snaps, nil, now2)
    pairCountSum = pairCountSum + pairsList.count
    local a2 = os.clock()
    local fx = {}
    Combat.step_blade_clash(rt2.combatState, snaps, tick, now2, fx, pairsList)
    local a3 = os.clock()
    Combat.step_body_combat(rt2.combatState, snaps, now2, fx, pairsList)
    local a4 = os.clock()
    tSnap = tSnap + (a1 - a0)
    tNeigh = tNeigh + (a2 - a1)
    tClash = tClash + (a3 - a2)
    tBody = tBody + (a4 - a3)
  end
  print(string.format("  [PvP breakdown] avgPairs=%.1f | snap=%.3f | neighbor=%.3f | clash=%.3f | body=%.3f ms/tick",
    pairCountSum / ticks, tSnap * 1000 / ticks, tNeigh * 1000 / ticks, tClash * 1000 / ticks, tBody * 1000 / ticks))

  print("\n=== CLIENT PROFILE (100p SE frame, " .. tostring(frames) .. " frames) ===")
  local counters = {
    vec3New = 0, color3New = 0, cframeNew = 0, cframeMul = 0, lookAlong = 0,
    getPos = 0, getAttr = 0, fresnel = 0, getChildren = 0, findFirstChild = 0,
    createUnit = 0, pivotTo = 0, getPlayers = 0, worldToScreen = 0, getService = 0,
  }
  local env, cctrl = make_client_mock_env({
    realPlayers = 20, inViewReal = 10, dummies = 80, inViewDummies = 25,
  }, counters)
  local renderer = ClientInit.start({ env = env, isStudio = true })
  cctrl.step_frame()
  local cHost = renderer.host
  local tInputs, tRenderPlayers, tArrow = 0, 0, 0
  local nowC = cctrl.get_time()
  for _ = 1, frames do
    nowC = nowC + 1.0 / 60.0
    cctrl.set_time(nowC)
    local c0 = os.clock()
    local lx, ly, lz = cHost.get_local_position()
    local snaps = cHost.get_player_render_inputs()
    local c1 = os.clock()
    -- 仅测 render_players 内部除 get_player_render_inputs 外的时间
    local savedFn = cHost.get_player_render_inputs
    cHost.get_player_render_inputs = function() return snaps end
    renderer:_render_players(nowC, lx, lz)
    cHost.get_player_render_inputs = savedFn
    local c2 = os.clock()
    renderer:_update_leader_arrow(lx, ly, lz, snaps)
    local c3 = os.clock()
    tInputs = tInputs + (c1 - c0)
    tRenderPlayers = tRenderPlayers + (c2 - c1)
    tArrow = tArrow + (c3 - c2)
  end
  local cTot = tInputs + tRenderPlayers + tArrow
  print(string.format("  get_render_inputs  : %7.3f ms/frame (%5.1f%%)", tInputs * 1000 / frames, tInputs / cTot * 100))
  print(string.format("  render_players     : %7.3f ms/frame (%5.1f%%)", tRenderPlayers * 1000 / frames, tRenderPlayers / cTot * 100))
  print(string.format("  leader_arrow       : %7.3f ms/frame (%5.1f%%)", tArrow * 1000 / frames, tArrow / cTot * 100))
  renderer.destroy()
end

-- ============================================================================
-- 主入口
-- ============================================================================
local function run_suite(label, runs, fn)
  -- 1 次 warmup
  fn()
  local times = {}
  local mems = {}
  local lastRes = nil
  local totalErrs = 0
  for _ = 1, runs do
    local res = fn()
    times[#times + 1] = res.msPerTick or res.msPerFrame
    mems[#mems + 1] = res.memDeltaKB
    totalErrs = totalErrs + res.errors
    lastRes = res
  end
  local med, lo, hi = median_and_range(times)
  local memMed = median_and_range(mems)
  print(string.format(
    "[%s] median=%.4f ms (range %.4f..%.4f, n=%d) | memDelta=%.1f KB | errors=%d | %s",
    label, med, lo, hi, runs, memMed, totalErrs, lastRes.checksum
  ))
  local c = lastRes.counters
  local parts = {}
  for k, v in pairs(c) do
    if v > 0 then
      parts[#parts + 1] = string.format("%s=%d", k, v)
    end
  end
  table.sort(parts)
  print("  work: " .. table.concat(parts, " "))
  return med, lo, hi, totalErrs, lastRes
end

local opts = parse_args(arg)
print(string.format("blade100 benchmark | Lua=%s | mode=%s | runs=%d | ticks=%d | frames=%d",
  _VERSION, opts.mode, opts.runs, opts.ticks, opts.frames))

if opts.mode == "profile" then
  run_profile(opts.ticks, opts.frames)
  os.exit(0)
end

if opts.mode == "all" or opts.mode == "server" then
  run_suite("server_10p_light", opts.runs, function()
    return run_server_sample({
      realPlayers = 4, dummies = 6, clusters = 2, iceCount = 70, orbCount = 4,
    }, opts.ticks)
  end)
  run_suite("server_100p_combat", opts.runs, function()
    return run_server_sample({
      realPlayers = 20, dummies = 80, clusters = 5, iceCount = 220, orbCount = 16,
    }, opts.ticks)
  end)
end

if opts.mode == "all" or opts.mode == "client" then
  run_suite("client_10p_light", opts.runs, function()
    return run_client_sample({
      realPlayers = 10, inViewReal = 5, dummies = 0, inViewDummies = 0,
    }, opts.frames)
  end)
  run_suite("client_100p_se", opts.runs, function()
    return run_client_sample({
      realPlayers = 20, inViewReal = 10, dummies = 80, inViewDummies = 25,
    }, opts.frames)
  end)
end
