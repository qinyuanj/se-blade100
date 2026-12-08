local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local VisualAssets = require("client.ui_kit.api").VisualAssets
local SeHost = require("server.app.api").SeHost
local ClientInit = require("client.app.api").Bootstrap
local FxPlayer = require("client.world_fx.api").FxPlayer
local UiStyle = require("client.ui_kit.api").UiStyle

local function make_vec3(x, y, z)
  return { x = x, y = y, z = z }
end

local function make_cframe(pos, dir, rot)
  local cf = { pos = pos, dir = dir, rot = rot }
  return setmetatable(cf, {
    __mul = function(a, b)
      return make_cframe(a.pos, a.dir, b.rot or a.rot)
    end,
  })
end

local function make_mock_client_env()
  local now = 0.0
  local createdUnits = {}
  local playerList = {}

  local Vector3 = {
    New = function(x, y, z)
      return make_vec3(x, y, z)
    end,
  }
  local CFrame = {
    New = function(v)
      return make_cframe(v, nil, nil)
    end,
    LookAlong = function(pos, dir, up)
      return make_cframe(pos, dir, nil)
    end,
    FromEulerAnglesXYZ = function(rx, ry, rz)
      return make_cframe(nil, nil, { x = rx, y = ry, z = rz })
    end,
  }
  local Color3 = {
    FromRGB = function(r, g, b)
      return { r = r, g = g, b = b }
    end,
  }
  local Color = {
    New = function(r, g, b, a)
      return { r = r, g = g, b = b, a = a }
    end,
  }

  local World
  World = {
    GetServerTime = function()
      return now
    end,
    CreateUnit = function(_, unitType, props)
      local raw = {
        unitType = unitType,
        props = props,
        Parent = World,
        writes = { Scale = 0, ModelColor1 = 0, ModelVisible = 0 },
        pivots = {},
        restarts = 0,
        plays = 0,
        stops = 0,
        positions = {},
        destroyed = false,
      }
      for k, v in pairs(props or {}) do
        raw[k] = v
      end
      local unit = setmetatable({
        PivotTo = function(_, cf)
          raw.pivots[#raw.pivots + 1] = cf
        end,
        Restart = function()
          raw.restarts = raw.restarts + 1
        end,
        Play = function()
          raw.plays = raw.plays + 1
        end,
        Stop = function()
          raw.stops = raw.stops + 1
        end,
        SetPosition = function(_, pos)
          raw.positions[#raw.positions + 1] = pos
        end,
        SetVolume = function(_, vol)
          raw.Volume = vol
        end,
        Destroy = function()
          raw.destroyed = true
        end,
        _raw = raw,
      }, {
        __index = raw,
        __newindex = function(_, k, v)
          if raw.writes[k] ~= nil then
            raw.writes[k] = raw.writes[k] + 1
          end
          raw[k] = v
        end,
      })
      createdUnits[#createdUnits + 1] = unit
      return unit
    end,
  }

  local Players = {
    LocalPlayer = nil,
    GetPlayers = function()
      return playerList
    end,
    GetPlayerByUserId = function(_, uid)
      for _, p in ipairs(playerList) do
        if p.UserId == uid then
          return p
        end
      end
      return nil
    end,
  }

  local gameObj = {
    GetService = function(_, name)
      if name == "World" then return World end
      if name == "Players" then return Players end
      return nil
    end,
  }

  local env = {
    game = gameObj,
    Vector3 = Vector3,
    CFrame = CFrame,
    Color3 = Color3,
    Color = Color,
  }

  return env, {
    set_time = function(t) now = t end,
    set_players = function(list)
      playerList = list
      Players.LocalPlayer = list[1]
    end,
    get_units = function() return createdUnits end,
  }
end

describe("blade100 dynamic assets & P0 FxPlayer", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("配置与协议完整对齐 1A/2A/3A/4A/5A 推荐 URI 与几何校准参数", function()
    assert.are.equal("official://mesh/57363", VisualAssets.BLADE_RENDER_MESH_ID)
    assert.are.equal("official://skin/57363_0", VisualAssets.BLADE_RENDER_SKIN_ID)
    assert.are.equal(7.0, VisualAssets.BLADE_BASE_RENDER_LENGTH)
    assert.are.equal(0.35, VisualAssets.BLADE_RENDER_HEIGHT)
    assert.are.equal(0.25, VisualAssets.BLADE_RENDER_THICKNESS)

    local normalIce = Protocol.ice_visual_spec("normal", 30, 30)
    assert.are.equal("official://mesh/250152", normalIce.meshId)
    assert.are.equal("official://skin/250152_0", normalIce.skinId)
    assert.are.equal(1.2, normalIce.scale)
    assert.are.equal(-2.0, normalIce.offsetY)

    local rareIce = Protocol.ice_visual_spec("rare", 80, 80)
    assert.are.equal("official://mesh/250152", rareIce.meshId)
    assert.are.equal(1.4, rareIce.scale)
    assert.are.equal(-2.0, rareIce.offsetY)
    assert.are.equal(1.4, rareIce.effectOffsetY)

    local orb = Protocol.soul_orb_visual_spec()
    assert.are.equal("official://mesh/59302", orb.meshId)
    assert.are.equal("official://skin/59302_0", orb.skinId)
    assert.are.equal(0.28, orb.scale)

    -- 全部世界掉落物均使用具象官方 Mesh，不再回退到圆球 official://mesh/90001
    for rewardId, cfg in pairs(Config.LOOT_DROP_VISUALS) do
      assert.are_not.equal("official://mesh/90001", cfg.meshId, rewardId .. " should not use sphere 90001")
      local spec = Protocol.loot_drop_visual_spec("upgrade", rewardId)
      assert.are.equal(cfg.meshId, spec.meshId)
      assert.are.equal(cfg.skinId, spec.skinId)
    end

    local flash = VisualAssets.held_item_visual_spec("Flashbang", 10.0, 2.0, 4.0)
    assert.are.equal("official://mesh/400833", flash.meshId)
    assert.are.equal("official://skin/400833_0", flash.skinId)
    assert.is_near(10.13, flash.x, 1e-6)
    assert.is_near(4.55, flash.y, 1e-6)
    assert.are.equal(0.65, flash.scale)

    local tp = VisualAssets.held_item_visual_spec("Teleport", 0.0, 2.0, 0.0)
    assert.are.equal("official://mesh/50729", tp.meshId)
    assert.are.equal(0.10, tp.scale)
    assert.is_near(4.65, tp.y, 1e-6)

    -- HUD 图标推荐方案 A 与右指 0° 榜首箭头
    assert.are.equal("official://image/21553", UiStyle.STYLE.ASSET_ARROW)
    assert.are.equal("official://image/14058", UiStyle.HELD_ITEM_META.Snowball.icon)
    assert.are.equal("official://image/15569", UiStyle.HELD_ITEM_META.Flashbang.icon)
    assert.are.equal("official://image/14954", UiStyle.HELD_ITEM_META.Teleport.icon)
    assert.are.equal("official://image/15580", UiStyle.HELD_ITEM_META.Potion.icon)
  end)

  it("服务端 SeHost 为冰封与灵魂球传入默认皮肤与接地/特效中心高度校准", function()
    local created = {}
    local World
  World = {
      CreateUnit = function(_, unitType, props)
        local u = {
          unitType = unitType,
          props = props,
          attrs = {},
          SetAttribute = function(self, k, v) self.attrs[k] = v end,
          Destroy = function(self) self.destroyed = true end,
        }
        created[#created + 1] = u
        return u
      end,
    }
    local env = {
      game = {
        GetService = function(_, name)
          if name == "World" then return World end
          return nil
        end,
      },
      Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
      Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
      Enums = { BodyType = { Static = 1 } },
    }
    local host = SeHost.create(env)

    host.upsert_ice_block("i1", "rare", 12.0, 2.0, -5.0, 80, 80)
    assert.are.equal(2, #created)
    local iceUnit, effUnit = created[1], created[2]
    assert.are.equal("WorldUnit", iceUnit.unitType)
    assert.are.equal(1, iceUnit.props.BodyType)
    assert.is_true(iceUnit.props.CanCollide)
    assert.is_true(iceUnit.props.CanQuery)
    assert.is_true(iceUnit.props.PhysicsActive)
    assert.is_false(iceUnit.props.Climbable)
    assert.are.equal("official://mesh/250152", iceUnit.props.RenderMeshId)
    assert.are.equal("official://skin/250152_0", iceUnit.props.SkinId)
    assert.is_near(0.0, iceUnit.props.Position.y, 1e-6)
    assert.is_near(1.4, iceUnit.props.Scale.x, 1e-6)
    assert.are.equal("EffectUnit", effUnit.unitType)
    assert.are.equal("official://effect/432", effUnit.props.EffectId)
    assert.are.equal(iceUnit, effUnit.props.Parent)
    assert.is_near(1.4, effUnit.props.Position.y, 1e-6)

    host.upsert_soul_orb("s1", 3.0, 2.0, 4.0)
    local orbUnit = created[3]
    assert.are.equal("official://mesh/59302", orbUnit.props.RenderMeshId)
    assert.are.equal("official://skin/59302_0", orbUnit.props.SkinId)
    assert.is_near(2.0, orbUnit.props.Position.y, 1e-6)
    assert.is_near(0.28, orbUnit.props.Scale.x, 1e-6)
  end)

  it("客户端刀阵使用根部锚点与欧拉偏置且稳态帧零重复写入 Scale/ModelColor1", function()
    local env, driver = make_mock_client_env()
    local attrs = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_AnchorTime = 0.0,
      B_AnchorTheta = 0.0,
      B_Omega = math.rad(90),
      B_Count = 1,
      B_Len = 3.5,
      B_Level = 1,
      B_Mask = 1,
      B_HeldItem = "Snowball",
    }
    local char = {
      GetPosition = function() return make_vec3(0, 2, 0) end,
      GetAttribute = function(_, k) return attrs[k] end,
      EnableFresnelEffect = function() end,
    }
    driver.set_players({ { UserId = "p1", Character = char } })

    local frameCb = nil
    ClientInit.start({
      env = env,
      disableCoreGui = function() end,
      bindRemoteEvents = function() end,
      bindFrameUpdate = function(fn) frameCb = fn end,
    })

    -- 第 1 帧：创建 1 把刀 + 1 个 Snowball 挂件
    driver.set_time(0.0)
    frameCb()
    local units = driver.get_units()
    assert.are.equal(2, #units)
    local blade = units[1]
    local held = units[2]

    assert.are.equal("official://mesh/57363", blade._raw.props.RenderMeshId)
    assert.are.equal("official://skin/57363_0", blade._raw.props.SkinId)
    assert.are.equal(1, blade._raw.writes.Scale)
    assert.are.equal(1, blade._raw.writes.ModelColor1)
    assert.is_near(0.35, blade._raw.Scale.x, 1e-6)
    assert.is_near(3.5 / 7.0, blade._raw.Scale.y, 1e-6)
    assert.is_near(0.25, blade._raw.Scale.z, 1e-6)
    -- 根部锚点距离原点为 BODY_RADIUS = 0.6（而非中点 2.35）
    local p1 = blade._raw.pivots[1]
    assert.is_near(Config.BODY_RADIUS, p1.pos.x, 1e-6)
    assert.is_near(3.0, p1.pos.y, 1e-6)
    assert.is_near(math.pi / 2, p1.rot.x, 1e-6)
    assert.is_near(math.pi / 2, p1.rot.z, 1e-6)

    -- 头顶道具在创建时一次性绑定 mesh/skin/scale，每帧只做 PivotTo
    assert.are.equal("official://mesh/40246", held._raw.props.RenderMeshId)
    assert.are.equal("official://skin/40246_0", held._raw.props.SkinId)
    assert.are.equal(0, held._raw.writes.Scale)

    -- 连续 5 帧稳态旋转：Scale 与 ModelColor1 写入次数必须保持为 1，PivotTo 持续更新
    for i = 1, 5 do
      driver.set_time(i * 0.05)
      frameCb()
    end
    assert.are.equal(1, blade._raw.writes.Scale)
    assert.are.equal(1, blade._raw.writes.ModelColor1)
    assert.are.equal(6, #blade._raw.pivots)

    -- 升级到 Lv.8 并拉长到 7.0m：触发脏更新，Scale 与 ModelColor1 各增加 1 次写入
    attrs.B_Level = 8
    attrs.B_Len = 7.0
    driver.set_time(0.5)
    frameCb()
    assert.are.equal(2, blade._raw.writes.Scale)
    assert.are.equal(2, blade._raw.writes.ModelColor1)
    assert.is_near(1.0, blade._raw.Scale.y, 1e-6)
    assert.is_near(0.25 * 1.50, blade._raw.Scale.z, 1e-6)
  end)

  it("FxPlayer 完成 P0 全部 5A 资产路由、60m 视距剔除、碰刀限流与对象池上限", function()
    local now = 1.0
    local localPos = { x = 0.0, y = 2.0, z = 0.0 }
    local createdFx, replayedFx = {}, {}
    local createdSfx, replayedSfx = {}, {}
    local destroyed = 0

    local fxPlayer = FxPlayer.new({
      get_time = function() return now end,
      get_local_position = function() return localPos.x, localPos.y, localPos.z end,
      create_effect_unit = function(effectId, x, y, z, duration)
        local u = { id = #createdFx + 1, effectId = effectId, x = x, y = y, z = z, duration = duration }
        createdFx[#createdFx + 1] = u
        return u
      end,
      replay_effect_unit = function(u, x, y, z, duration)
        replayedFx[#replayedFx + 1] = { unit = u, x = x, y = y, z = z, duration = duration }
      end,
      create_sound_unit = function(audioId, x, y, z, volume)
        local u = { id = #createdSfx + 1, audioId = audioId, x = x, y = y, z = z, volume = volume }
        createdSfx[#createdSfx + 1] = u
        return u
      end,
      replay_sound_unit = function(u, x, y, z, volume)
        replayedSfx[#replayedSfx + 1] = { unit = u, x = x, y = y, z = z, volume = volume }
      end,
      destroy_unit = function() destroyed = destroyed + 1 end,
    })

    -- 1) 视距外事件直接剔除
    fxPlayer:handle_event({ type = "ice_break", x = 80.0, y = 2.0, z = 0.0 })
    assert.are.equal(0, #createdFx)
    assert.are.equal(0, #createdSfx)

    -- 2) 冰破 / 断刀 / 单杀 / 双杀 / 四种持有道具（含瞬移起跳+落点双粒子）
    fxPlayer:handle_event({ type = "ice_break", x = 10.0, y = 2.0, z = 0.0 })
    fxPlayer:handle_event({ type = "blade_break", x = 12.0, z = 0.0 })
    fxPlayer:handle_event({ type = "player_kill", x = 5.0, y = 2.0, z = 5.0, isDoubleKill = false })
    fxPlayer:handle_event({ type = "player_kill", x = 6.0, y = 2.0, z = 5.0, isDoubleKill = true })
    fxPlayer:handle_event({ type = "held_item_used", itemId = "Snowball", x = 4.0, z = 0.0 })
    fxPlayer:handle_event({ type = "control_applied", controlKind = "slow", targetId = "enemy_1", x = 14.0, y = 2.0, z = 0.0 })
    fxPlayer:handle_event({ type = "held_item_used", itemId = "Flashbang", x = 4.0, z = 0.0 })
    fxPlayer:handle_event({
      type = "held_item_used", itemId = "Teleport",
      fromX = 1.0, fromZ = 1.0, toX = 11.0, toY = 2.0, toZ = 1.0,
    })
    fxPlayer:handle_event({ type = "held_item_used", itemId = "Potion", x = 2.0, z = 2.0 })

    local fxIds = {}
    for _, u in ipairs(createdFx) do fxIds[u.effectId] = true end
    local sfxIds = {}
    for _, u in ipairs(createdSfx) do sfxIds[u.audioId] = true end

    assert.is_true(fxIds["official://effect/320"])
    assert.is_true(fxIds["official://effect/2311"])
    assert.is_true(fxIds["official://effect/2032"])
    assert.is_true(fxIds["official://effect/2073"])
    assert.is_true(fxIds["official://effect/1228"])
    assert.is_true(fxIds["official://effect/2264"])
    assert.is_true(fxIds["official://effect/2421"])
    assert.is_true(fxIds["official://effect/4191"])
    assert.is_true(fxIds["official://effect/3292"])

    assert.is_true(sfxIds["official://audio/4876"])
    assert.is_true(sfxIds["official://audio/14850"])
    assert.is_true(sfxIds["official://audio/5331"])
    assert.is_true(sfxIds["official://audio/10744"])
    assert.is_true(sfxIds["official://audio/10774"])
    assert.is_true(sfxIds["official://audio/14828"])
    assert.is_true(sfxIds["official://audio/14855"])

    -- 3) blade_clash 限流：同一帧 5 组碰撞最多新增 2 个火花 + 1 次音效
    local fxBefore = #createdFx
    local sfxBefore = #createdSfx
    now = 2.0
    fxPlayer:begin_frame(now)
    for i = 1, 5 do
      fxPlayer:handle_event({ type = "blade_clash", playerA = "p" .. i, playerB = "q" .. i, x = i, z = 0 })
    end
    assert.are.equal(fxBefore + 2, #createdFx)
    assert.are.equal(sfxBefore + 1, #createdSfx)

    -- 同对在 0.05s 冷却期内不重复触发火花，全局 0.08s 内不重复触发音效
    now = 2.05
    fxPlayer:begin_frame(now)
    fxPlayer:handle_event({ type = "blade_clash", playerA = "p1", playerB = "q1", x = 1, z = 0 })
    assert.are.equal(fxBefore + 2, #createdFx)
    assert.are.equal(sfxBefore + 1, #createdSfx)

    -- 连续多帧打满池上限（16 个火花 / 4 个音效）后转为环形复用
    for step = 1, 20 do
      now = 3.0 + step * 0.12
      fxPlayer:begin_frame(now)
      fxPlayer:handle_event({ type = "blade_clash", playerA = "a" .. step, playerB = "b" .. step, x = 2, z = 0 })
    end
    local clashFxCreated, clashSfxCreated = 0, 0
    for _, u in ipairs(createdFx) do
      if u.effectId == "official://effect/2276" then clashFxCreated = clashFxCreated + 1 end
    end
    for _, u in ipairs(createdSfx) do
      if u.audioId == "official://audio/4880" then clashSfxCreated = clashSfxCreated + 1 end
    end
    assert.are.equal(16, clashFxCreated)
    assert.are.equal(4, clashSfxCreated)
    assert.is_true(#replayedFx > 0)
    assert.is_true(#replayedSfx > 0)

    -- destroy 清理全部池化单位
    local totalUnits = #createdFx + #createdSfx
    fxPlayer:destroy()
    assert.are.equal(totalUnits, destroyed)
  end)

  it("FxPlayer.create_se_host 遵守 SE 引擎 EffectUnit/SoundUnit 生命周期契约并挂载到 ClientInit", function()
    local env, driver = make_mock_client_env()
    local char = {
      GetPosition = function() return make_vec3(0, 2, 0) end,
      GetAttribute = function() return nil end,
    }
    driver.set_players({ { UserId = "p1", Character = char } })

    local onFxCb = nil
    ClientInit.start({
      env = env,
      disableCoreGui = function() end,
      bindFrameUpdate = function() end,
      bindRemoteEvents = function(_, onFx) onFxCb = onFx end,
    })

    onFxCb({ events = { { type = "ice_break", x = 3.0, y = 2.0, z = 4.0 } } })
    local units = driver.get_units()
    assert.are.equal(2, #units)
    local eff, sfx = units[1], units[2]
    assert.are.equal("EffectUnit", eff._raw.unitType)
    assert.are.equal("official://effect/320", eff._raw.props.EffectId)
    assert.is_false(eff._raw.props.ForceLoop)
    assert.is_true(eff._raw.props.IsMute)
    assert.are.equal(1.0, eff._raw.props.Duration)

    assert.are.equal("SoundUnit", sfx._raw.unitType)
    assert.are.equal("official://audio/4876", sfx._raw.props.SoundId)
    assert.are.equal("3D", sfx._raw.props.SoundType)
    assert.is_false(sfx._raw.props.Looped)
    assert.are.equal(-1.0, sfx._raw.props.Duration)
    assert.are.equal(90, sfx._raw.props.Volume)
    assert.are.equal(1, sfx._raw.plays)

    -- 模拟 SE 引擎 EffectUnit 到期自毁（Parent=nil）：再次触发 ice_break 应原地重建而非复用死节点
    eff._raw.Parent = nil
    onFxCb({ events = { { type = "ice_break", x = 5.0, y = 2.0, z = 6.0 } } })
    assert.are.equal(4, #units)
    assert.are.equal("EffectUnit", units[3]._raw.unitType)
    assert.are.equal("SoundUnit", units[4]._raw.unitType)

    ClientInit.Destroy()
    assert.is_true(units[3]._raw.destroyed)
    assert.is_true(sfx._raw.destroyed)
    assert.is_true(units[4]._raw.destroyed)
  end)

  it("事件分级与预算隔离：路人碰刀占满上限不挤占本地打击，NEARBY 满池拒绝 AMBIENT 抢占", function()
    local now = 1.0
    local createdFx, replayedFx, destroyed = {}, {}, 0
    local localSounds = {}

    local fxPlayer = FxPlayer.new({
      get_local_user_id = function() return "local" end,
      get_time = function() return now end,
      get_local_position = function() return 0.0, 2.0, 0.0 end,
      create_effect_unit = function(effectId, x, y, z, duration)
        local u = { id = #createdFx + 1, effectId = effectId, x = x, y = y, z = z, duration = duration }
        createdFx[#createdFx + 1] = u
        return u
      end,
      replay_effect_unit = function(u, x, y, z, duration)
        replayedFx[#replayedFx + 1] = { unit = u, x = x, y = y, z = z, duration = duration }
      end,
      create_sound_unit = function(audioId, x, y, z, volume, speed)
        return { audioId = audioId, x = x, y = y, z = z, volume = volume, speed = speed }
      end,
      replay_sound_unit = function() end,
      play_local_sound = function(audioId, volume, speed)
        localSounds[#localSounds + 1] = { audioId = audioId, volume = volume, speed = speed }
        return true
      end,
      destroy_unit = function() destroyed = destroyed + 1 end,
    })

    -- 1) 路人大量 blade_clash 填满碰刀共享池（16）并占满当帧限流名额（CLASH_EFFECT_MAX_PER_FRAME = 2）
    for step = 1, 16 do
      now = 1.0 + step * 0.12
      fxPlayer:begin_frame(now)
      fxPlayer:handle_event({ type = "blade_clash", playerA = "b" .. step, playerB = "c" .. step, x = 4.0, z = 0.0 })
      fxPlayer:handle_event({ type = "blade_clash", playerA = "d" .. step, playerB = "e" .. step, x = 5.0, z = 0.0 })
      fxPlayer:handle_event({ type = "blade_clash", playerA = "f" .. step, playerB = "g" .. step, x = 6.0, z = 0.0 })
    end
    assert.are.equal(VisualAssets.FX_LIMITS.CLASH_EFFECT_POOL_MAX, #fxPlayer.clashEffectPool)

    -- 同一帧下，本地玩家的攻击、受击、击冰仍必须通过独立本地池与 2D 音轨播放
    local fxBeforeLocal = #createdFx
    local sfxBeforeLocal = #localSounds
    fxPlayer:handle_event({ type = "player_hit", attackerId = "local", victimId = "e1", damage = 15, maxHealth = 100, x = 3.0, z = 0.0 })
    fxPlayer:handle_event({ type = "player_hit", attackerId = "e2", victimId = "local", damage = 15, maxHealth = 100, x = 0.0, z = 0.0 })
    fxPlayer:handle_event({ type = "ice_hit", iceId = "ice1", attackerId = "local", x = 4.0, z = 0.0 })

    assert.are.equal(fxBeforeLocal + 3, #createdFx)
    assert.are.equal(3, #fxPlayer.localEffectPool)
    assert.are.equal(sfxBeforeLocal + 2, #localSounds)

    -- 2) Voice Stealing：generalEffectPool 被未过期 NEARBY 占满后，AMBIENT 不可抢占高优先活跃槽
    local vFxCount, vDestroyed = 0, 0
    local vNow = 10.0
    local vPlayer = FxPlayer.new({
      get_local_user_id = function() return "local" end,
      get_time = function() return vNow end,
      get_local_position = function() return 0.0, 2.0, 0.0 end,
      create_effect_unit = function(effectId, x, y, z)
        vFxCount = vFxCount + 1
        return { id = vFxCount, effectId = effectId, x = x, y = y, z = z }
      end,
      replay_effect_unit = function() end,
      destroy_unit = function() vDestroyed = vDestroyed + 1 end,
    })

    for i = 1, VisualAssets.FX_LIMITS.GENERAL_EFFECT_POOL_MAX do
      vNow = 10.0 + i * 0.01
      vPlayer:handle_event({ type = "ice_break", iceId = "ib" .. i, killerId = "other" .. i, x = 10.0, z = 0.0 })
    end
    assert.are.equal(VisualAssets.FX_LIMITS.GENERAL_EFFECT_POOL_MAX, #vPlayer.generalEffectPool)
    local fxAfterFill = vFxCount

    -- 远距 AMBIENT 事件（x = 30 > NEARBY_THREAT_DISTANCE 18，且处于 60m 视距内）不得抢占或新建
    vNow = 10.30
    vPlayer:handle_event({ type = "player_hit", attackerId = "r1", victimId = "r2", x = 30.0, z = 0.0 })
    assert.are.equal(fxAfterFill, vFxCount)
    assert.are.equal(0, vDestroyed)

    -- 近距 NEARBY 事件（x = 8 <= 18，同级）允许通过 Voice Stealing 替换最老活跃槽
    vNow = 10.40
    vPlayer:handle_event({ type = "player_hit", attackerId = "r3", victimId = "r4", x = 8.0, z = 0.0 })
    assert.are.equal(fxAfterFill + 1, vFxCount)
    assert.are.equal(1, vDestroyed)
  end)

  it("攻守分离、来向偏移、ice_hit 接通与确定性防机关枪轮换", function()
    local now = 1.0
    local createdFx, createdSfx, localSounds = {}, {}, {}

    local fxPlayer = FxPlayer.new({
      get_local_user_id = function() return "local" end,
      get_time = function() return now end,
      get_local_position = function() return 10.0, 2.0, 10.0 end,
      create_effect_unit = function(effectId, x, y, z, duration)
        local u = { effectId = effectId, x = x, y = y, z = z, duration = duration }
        createdFx[#createdFx + 1] = u
        return u
      end,
      replay_effect_unit = function() end,
      create_sound_unit = function(audioId, x, y, z, volume, speed)
        local u = { audioId = audioId, x = x, y = y, z = z, volume = volume, speed = speed }
        createdSfx[#createdSfx + 1] = u
        return u
      end,
      replay_sound_unit = function() end,
      play_local_sound = function(audioId, volume, speed)
        localSounds[#localSounds + 1] = { audioId = audioId, volume = volume, speed = speed }
        return true
      end,
    })

    -- 1) 攻击方优先走 2D 命中确认音，且连续命中确定性轮播（相邻音色/倍速不同，防机关枪）
    for i = 1, 8 do
      now = 1.0 + i * 0.05
      fxPlayer:begin_frame(now)
      fxPlayer:handle_event({
        type = "player_hit",
        attackerId = "local",
        victimId = "enemy",
        damage = 14,
        maxHealth = 100,
        x = 14.0, y = 2.0, z = 10.0,
      })
    end
    assert.are.equal(8, #localSounds)
    assert.are.equal(0, #createdSfx)
    assert.are.equal(VisualAssets.FX_ASSETS.player_hit.effectId, createdFx[1].effectId)
    assert.is_near(14.0, createdFx[1].x, 1e-6)

    local seenSignatures = {}
    for i = 1, #localSounds do
      assert.are.equal(VisualAssets.FX_ASSETS.player_hit.volume, localSounds[i].volume)
      local sig = tostring(localSounds[i].audioId) .. "@" .. tostring(localSounds[i].speed)
      seenSignatures[sig] = true
      if i > 1 then
        local prevSig = tostring(localSounds[i - 1].audioId) .. "@" .. tostring(localSounds[i - 1].speed)
        assert.are_not.equal(prevSig, sig, "相邻命中确认音色或倍速不得完全重复")
      end
    end
    local uniqueSigCount = 0
    for _ in pairs(seenSignatures) do uniqueSigCount = uniqueSigCount + 1 end
    assert.is_true(uniqueSigCount >= 4)

    -- 2) 受击方播放低频音色与沿 (-hitDirX, -hitDirZ) 偏移的受击碎裂特效
    now = 3.0
    fxPlayer:begin_frame(now)
    local fxBeforeVic = #createdFx
    fxPlayer:handle_event({
      type = "player_hit",
      attackerId = "enemy",
      victimId = "local",
      damage = 18,
      maxHealth = 100,
      x = 10.0, y = 2.0, z = 10.0,
      hitDirX = 0.6, hitDirZ = 0.8,
    })
    local vicSfx = localSounds[#localSounds]
    local isVictimVariant = false
    for _, id in ipairs(VisualAssets.FX_ASSETS.player_hit.victimAudioVariants) do
      if id == vicSfx.audioId then isVictimVariant = true end
    end
    assert.is_true(isVictimVariant)
    assert.are.equal(VisualAssets.FX_ASSETS.player_hit.victimVolume, vicSfx.volume)
    local vicFx = createdFx[fxBeforeVic + 1]
    assert.are.equal(VisualAssets.FX_ASSETS.player_hit.victimEffectId, vicFx.effectId)
    assert.is_near(10.0 - 0.6 * 0.45, vicFx.x, 1e-6)
    assert.is_near(10.0 - 0.8 * 0.45, vicFx.z, 1e-6)

    -- 3) ice_hit 本地与旁观者分级路由
    now = 4.0
    fxPlayer:begin_frame(now)
    fxPlayer:handle_event({ type = "ice_hit", iceId = "ice1", attackerId = "local", x = 12.0, y = 2.0, z = 10.0 })
    assert.is_true(#createdSfx >= 1)
    assert.are.equal(VisualAssets.FX_ASSETS.ice_hit.volume, createdSfx[#createdSfx].volume)
    assert.are.equal(VisualAssets.FX_ASSETS.ice_hit.effectId, createdFx[#createdFx].effectId)

    now = 4.2
    fxPlayer:begin_frame(now)
    fxPlayer:handle_event({ type = "ice_hit", iceId = "ice2", attackerId = "bystander", x = 16.0, y = 2.0, z = 10.0 })
    assert.are.equal(VisualAssets.FX_ASSETS.ice_hit.ambientVolume, createdSfx[#createdSfx].volume)
    assert.are.equal(1, #fxPlayer.generalEffectPool)
    assert.are.equal(VisualAssets.FX_IMPORTANCE.NEARBY, fxPlayer.generalEffectPool[1].importance)
  end)

  it("Trauma 相机震屏：仅本地增伤累加并钳制 [0, 1]，振幅服从 trauma^2 且随时间衰减归零", function()
    local now = 1.0
    local shakes = {}

    local fxPlayer = FxPlayer.new({
      get_local_user_id = function() return "local" end,
      get_time = function() return now end,
      get_local_position = function() return 0.0, 2.0, 0.0 end,
      shake_camera = function(shakeType, amplitude, duration, curve)
        shakes[#shakes + 1] = {
          shakeType = shakeType,
          amplitude = amplitude,
          duration = duration,
          curve = curve,
        }
      end,
    })

    -- 路人击杀/受击不得增加本地 trauma
    fxPlayer:handle_event({ type = "player_hit", attackerId = "a", victimId = "b", damage = 50, maxHealth = 100, x = 4.0, z = 0.0 })
    fxPlayer:handle_event({ type = "player_kill", killerId = "a", victimId = "b", x = 4.0, z = 0.0 })
    assert.is_near(0.0, fxPlayer:get_trauma(), 1e-6)
    assert.are.equal(0, #shakes)

    -- 轻击仅增加 0.14：trauma^2 = 0.0196 < TRAUMA_MIN_SHAKE (0.04)，低于阈值不抖动
    fxPlayer:handle_event({ type = "player_hit", attackerId = "local", victimId = "e1", damage = 10, maxHealth = 100, x = 3.0, z = 0.0 })
    assert.is_near(VisualAssets.COMBAT_JUICE.TRAUMA_GAIN.player_hit_attacker, fxPlayer:get_trauma(), 1e-6)
    assert.are.equal(0, #shakes)

    -- 重击受击叠加 +0.48 -> 0.492：立即触发 MAX_AMPLITUDE * 0.492^2 的 ROTATE 震屏
    now = 1.08
    fxPlayer:begin_frame(now)
    fxPlayer:handle_event({ type = "player_hit", attackerId = "e1", victimId = "local", damage = 30, maxHealth = 100, x = 0.0, z = 0.0 })
    local decayedAt108 = math.max(0, VisualAssets.COMBAT_JUICE.TRAUMA_GAIN.player_hit_attacker - VisualAssets.COMBAT_JUICE.TRAUMA_DECAY_PER_SEC * 0.08)
    local expectedTrauma = decayedAt108 + VisualAssets.COMBAT_JUICE.TRAUMA_GAIN.player_hit_victim_heavy
    assert.is_near(expectedTrauma, fxPlayer:get_trauma(), 1e-6)
    assert.are.equal(1, #shakes)
    assert.are.equal("ROTATE", shakes[1].shakeType)
    assert.is_near(VisualAssets.COMBAT_JUICE.TRAUMA_MAX_AMPLITUDE * expectedTrauma * expectedTrauma, shakes[1].amplitude, 1e-6)

    -- 两次本地击杀叠加超过 1.0 时严格钳制在 1.0
    now = 1.20
    fxPlayer:begin_frame(now)
    fxPlayer:handle_event({ type = "player_kill", killerId = "local", victimId = "e1", x = 3.0, z = 0.0 })
    fxPlayer:handle_event({ type = "player_kill", killerId = "local", victimId = "e2", x = 4.0, z = 0.0 })
    assert.is_near(1.0, fxPlayer:get_trauma(), 1e-6)

    -- 推进帧时间：按 TRAUMA_DECAY_PER_SEC (1.6/s) 线性衰减，振幅严格服从 MAX_AMPLITUDE * trauma^2
    now = 1.35
    fxPlayer:begin_frame(now)
    local decayed = 1.0 - VisualAssets.COMBAT_JUICE.TRAUMA_DECAY_PER_SEC * 0.15
    assert.is_near(decayed, fxPlayer:get_trauma(), 1e-6)
    assert.is_near(VisualAssets.COMBAT_JUICE.TRAUMA_MAX_AMPLITUDE * decayed * decayed, shakes[#shakes].amplitude, 1e-6)

    -- 继续推进至彻底归零后不再触发抖动
    now = 2.00
    fxPlayer:begin_frame(now)
    assert.is_near(0.0, fxPlayer:get_trauma(), 1e-6)
    local shakesAtZero = #shakes
    now = 2.10
    fxPlayer:begin_frame(now)
    assert.are.equal(shakesAtZero, #shakes)
  end)

  it("冰雪球特效归属：施法者脚下不播受击冰爆，control_applied(slow/stun) 在目标坐标播特效（支持 Bot/Dummy）", function()
    local now = 5.0
    local createdFx, createdSfx, localSounds = {}, {}, {}

    local fxPlayer = FxPlayer.new({
      get_local_user_id = function() return "caster" end,
      get_time = function() return now end,
      get_local_position = function() return 0.0, 2.0, 0.0 end,
      get_player_position = function(uid)
        if uid == "caster" then
          return 0.0, 2.0, 0.0
        end
        -- Bot/Dummy 不在 Players 列表中，返回 nil
        return nil
      end,
      create_effect_unit = function(effectId, x, y, z, duration)
        local u = { effectId = effectId, x = x, y = y, z = z, duration = duration }
        createdFx[#createdFx + 1] = u
        return u
      end,
      replay_effect_unit = function() end,
      create_sound_unit = function(audioId, x, y, z, volume)
        local u = { audioId = audioId, x = x, y = y, z = z, volume = volume }
        createdSfx[#createdSfx + 1] = u
        return u
      end,
      replay_sound_unit = function() end,
      play_local_sound = function(audioId, volume, speed)
        localSounds[#localSounds + 1] = { audioId = audioId, volume = volume, speed = speed }
        return true
      end,
    })

    -- 1) 本地施放冰雪球：仅播施法音效，绝不在施法者脚下 (0, 2, 0) 播 official://effect/1228
    fxPlayer:handle_event({
      type = "held_item_used",
      casterId = "caster",
      itemId = "Snowball",
      x = 0.0,
      y = 2.0,
      z = 0.0,
      affected = { "__bot_3" },
    })
    assert.are.equal(0, #createdFx)
    assert.are.equal(1, #createdSfx)
    assert.are.equal("official://audio/10744", createdSfx[1].audioId)

    -- 2) 收到 control_applied(slow, targetId="__bot_3", x=18, y=2.5, z=-6)：在目标坐标播 official://effect/1228
    fxPlayer:handle_event({
      type = "control_applied",
      controlKind = "slow",
      casterId = "caster",
      targetId = "__bot_3",
      x = 18.0,
      y = 2.5,
      z = -6.0,
      duration = 10.0,
    })
    assert.are.equal(1, #createdFx)
    assert.are.equal("official://effect/1228", createdFx[1].effectId)
    assert.is_near(18.0, createdFx[1].x, 1e-6)
    assert.is_near(2.5, createdFx[1].y, 1e-6)
    assert.is_near(-6.0, createdFx[1].z, 1e-6)

    -- 3) 收到 control_applied(stun, targetId="__gm_dummy_1", x=-12, y=2, z=8)：在目标坐标播 official://effect/2264
    fxPlayer:handle_event({
      type = "control_applied",
      controlKind = "stun",
      casterId = "caster",
      targetId = "__gm_dummy_1",
      x = -12.0,
      y = 2.0,
      z = 8.0,
      duration = 3.0,
    })
    assert.are.equal(2, #createdFx)
    assert.are.equal("official://effect/2264", createdFx[2].effectId)
    assert.is_near(-12.0, createdFx[2].x, 1e-6)
    assert.is_near(2.0, createdFx[2].y, 1e-6)
    assert.is_near(8.0, createdFx[2].z, 1e-6)
  end)
end)
