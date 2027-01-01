local Host = require("server.app.api").Host
local Config = require("common.kernel.api").Config
local HostTestEnv = require("tests.support.host_test_env")

local make_signal = HostTestEnv.make_signal

describe("host SE 引擎适配连线", function()
  it("连接 PlayerAdded/CharacterAdded/Heartbeat/PlayerRemoving/BindToClose 并同步控制器与属性", function()
    local _, driver = HostTestEnv.create()
    local started = driver.start_host()
    assert.is_not_nil(started.runtime)
    assert.are.equal(1, driver.get_close_count())

    local p1, char1 = driver.add_player("u1", "P1")
    assert.are.equal(0, char1.Controller.DisplayDistanceType)
    assert.are.equal(0, char1.Controller.HPBarShowMode)
    assert.are.equal("P1", char1.attrs[Config.ATTRS.DISPLAY_NAME])
    assert.is_true(char1.Controller.ClimbEnabled)
    assert.are.equal(Config.CLIMB_SPEED, char1.Controller.ClimbSpeed)
    assert.is_false(char1.Controller.LiftedEnabled)
    assert.is_false(char1.Controller.stateEnabled.EggyLiftStart)
    assert.is_true(char1.Controller.stateEnabled.Climbing)
    assert.is_true(char1.Controller.stateEnabled.EggyRush)
    assert.is_true(char1.Controller.stateEnabled.EggyRoll)
    assert.is_true(char1.Controller.stateEnabled.Jumping)

    local botUnit = started.host.world.create_bot_unit("__bot_1", "Bot1", 0, 2, 0)
    started.host.world.configure_character("__bot_1")
    assert.are.equal(0, botUnit.Controller.DisplayDistanceType)
    assert.are.equal(0, botUnit.Controller.HPBarShowMode)
    assert.are.equal("Bot___bot_1", botUnit.Name)
    assert.is_false(botUnit.Controller.ClimbEnabled)
    assert.is_false(botUnit.Controller.stateEnabled.Climbing)
    assert.is_true(botUnit.Controller.stateEnabled.EggyRush)
    assert.is_false(botUnit.Controller.stateEnabled.EggyLiftStart)
    assert.is_false(botUnit.Controller.LiftedEnabled)
    assert.are.equal(Config.CLIMB_SPEED, botUnit.Controller.ClimbSpeed)
    assert.is_false(botUnit.Controller.InertiaEnabled)

    local dummyUnit = started.host.world.create_dummy_unit("__gm_dummy_1", "Dummy1", 0, 2, 0)
    started.host.world.configure_character("__gm_dummy_1")
    assert.are.equal(0, dummyUnit.Controller.DisplayDistanceType)
    assert.are.equal(0, dummyUnit.Controller.HPBarShowMode)
    assert.are.equal("Dummy___gm_dummy_1", dummyUnit.Name)
    assert.is_false(dummyUnit.Controller.ClimbEnabled)
    assert.is_false(dummyUnit.Controller.stateEnabled.Climbing)
    assert.is_true(dummyUnit.Controller.stateEnabled.EggyRush)
    assert.is_false(dummyUnit.Controller.stateEnabled.EggyLiftStart)
    assert.is_false(dummyUnit.Controller.LiftedEnabled)
    assert.are.equal(Config.CLIMB_SPEED, dummyUnit.Controller.ClimbSpeed)

    assert.is_true(started.runtime:on_gm_command("u1", { action = "reset_stats" }, true).ok)
    local pCaster, charCaster = driver.add_player("u_caster", "Caster")
    char1.pos = { x = 0.0, y = 2.0, z = 30.0 }
    charCaster.pos = { x = 6.0, y = 2.0, z = 30.0 }
    assert.is_true(started.runtime:on_gm_command("u_caster", { action = "give_held_item", itemId = Config.HELD_ITEM.FLASHBANG }, true).ok)
    assert.is_true(started.runtime:on_intent("u_caster", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    assert.is_false(char1.Controller.stateEnabled.EggyRoll)
    assert.is_false(char1.Controller.stateEnabled.EggyRush)
    driver.remove_player(pCaster)

    for _ = 1, 95 do
      driver.tick(1 / 30)
    end
    assert.is_true(char1.Controller.stateEnabled.EggyRoll)
    assert.is_true(char1.Controller.stateEnabled.EggyRush)

    assert.is_true(started.runtime:on_gm_command("u1", { action = "apply_shield" }, true).ok)
    assert.are.equal(Config.BASE_MAX_HEALTH, char1.Controller.Health)
    assert.are.equal(2, char1.attrs.B_Count)
    assert.are.equal(3, char1.attrs.B_Mask)
    assert.is_true(char1.pos.x >= -185 and char1.pos.x <= 185)
    assert.is_true(char1.fresnelHistory[#char1.fresnelHistory].intensity > 0)

    for _ = 1, 305 do
      driver.tick(1 / 30)
    end
    assert.are.equal(0, char1.fresnelHistory[#char1.fresnelHistory].intensity)

    driver.remove_player(p1)
    assert.is_true(char1.destroyed)
    assert.are.equal(0, started.runtime:get_room_snapshot().counts.players)

    local p2, char2 = driver.add_player("u2", "P2")
    assert.are.equal(1, started.runtime:get_room_snapshot().counts.players)
    p2.LoseClient:Fire()
    assert.is_true(char2.destroyed)
    assert.are.equal(0, started.runtime:get_room_snapshot().counts.players)
  end)

  it("在 SE 环境中创建/区分普通与稀有冰块 WorldUnit 并下发 HUD 与 FX RemoteEvent", function()
    local _, driver = HostTestEnv.create()
    local started = driver.start_host()
    driver.add_player("u1", "P1")

    local stateEv = driver.get_remote_event("Blade100_State")
    assert.is_not_nil(stateEv)
    assert.are.equal(2, #stateEv.sentClient, "默认进房须只下发一次 HUD 与一次教学进度")
    assert.are.equal("hud_stats", stateEv.sentClient[1].args.kind)
    assert.are.equal("tutorial_progress", stateEv.sentClient[2].args.kind)
    assert.are.equal("move", stateEv.sentClient[2].args.step)
    assert.is_true(stateEv.sentClient[2].args.active)

    for _ = 1, 60 do
      driver.tick(1 / 30)
    end
    local units = driver.get_created_units()
    local renderUnits, effectUnits = {}, {}
    local sawNormal, rareCount = false, 0
    for _, u in ipairs(units) do
      if u.unitType == "WorldUnit" then
        renderUnits[#renderUnits + 1] = u
        assert.is_true(u.props.CanCollide)
        assert.is_true(u.props.CanQuery)
        assert.is_true(u.props.PhysicsActive)
        assert.are.equal(1, u.props.BodyType)
        assert.is_string(u.attrs.B_IceRewardKind)
        assert.is_string(u.attrs.B_IceRewardId)
        if u.attrs.B_IceKind == "normal" then
          sawNormal = true
        elseif u.attrs.B_IceKind == "rare" then
          rareCount = rareCount + 1
        end
      elseif u.unitType == "EffectUnit" then
        effectUnits[#effectUnits + 1] = u
        assert.are.equal(Config.ICE_RARE_EFFECT_ID, u.props.EffectId)
        assert.is_true(u.props.ForceLoop)
        assert.is_true(u.props.IsMute)
        assert.is_not_nil(u.props.Parent)
      else
        error("unexpected unitType: " .. tostring(u.unitType))
      end
    end
    assert.are.equal(24, #renderUnits)
    assert.is_true(sawNormal and rareCount > 0)
    if Config.ICE_RARE_EFFECT_ID and Config.ICE_RARE_EFFECT_ID ~= "" then
      assert.are.equal(rareCount, #effectUnits)
    else
      assert.are.equal(0, #effectUnits)
    end

    local firstId = renderUnits[1].props.Name:gsub("^IceBlock_", "")
    started.host.world.remove_ice_block(firstId)
    assert.is_true(renderUnits[1].destroyed)

    started.host.net.broadcast_fx({ { type = "ice_break", killerId = "u1" } })
    local fxEv = driver.get_remote_event("Blade100_FX")
    assert.are.equal(1, #fxEv.sentAll)
    assert.are.equal("ice_break", fxEv.sentAll[1].events[1].type)
  end)

  it("GoodsPurchaseCompleted 兼容 userdata、metatable 代理与直接 uid，并支持透传 txId 幂等拦截", function()
    local _, driver = HostTestEnv.create()
    local started = driver.start_host()

    local tmpFile = assert(io.tmpfile())
    assert.are.equal("userdata", type(tmpFile))
    local mt = debug.getmetatable(tmpFile)
    local origIndex = mt.__index
    local origNewIndex = mt.__newindex

    local charUd = {
      pos = { x = 0, y = 2, z = 0 },
      yaw = 0,
      Visible = true,
      Controller = { Health = 0, MaxHealth = 0, WalkSpeed = 0, SetStateEnabled = function() end },
      GetPosition = function(self) return self.pos end,
      GetYaw = function(self) return self.yaw end,
      SetPosition = function(self, v) self.pos = v end,
      SetAttribute = function() end,
      EnableFresnelEffect = function() end,
      Destroy = function() end,
    }
    local udFields = {
      UserId = "u_ud",
      Character = nil,
      CharacterAdded = make_signal(),
      LoseClient = make_signal(),
      GetName = function() return "UdPlayer" end,
    }

    local okTest, testErr = pcall(function()
      mt.__index = function(self, key)
        local v = udFields[key]
        if v ~= nil then
          return v
        end
        if type(origIndex) == "table" then
          return origIndex[key]
        elseif type(origIndex) == "function" then
          return origIndex(self, key)
        end
        return nil
      end
      mt.__newindex = function(_, key, val)
        udFields[key] = val
      end

      driver.register_external_player("u_ud", tmpFile, charUd)
      assert.is_not_nil(started.runtime:get_player_snapshot("u_ud"))

      driver.fire_goods_purchase(Config.GOODS_ID.PERM_LV, 1, tmpFile)
      assert.are.equal(1, started.runtime:get_player_snapshot("u_ud").permStats.lv)
      driver.fire_goods_purchase(Config.GOODS_ID.PERM_LV, 1, tmpFile)
      assert.are.equal(2, started.runtime:get_player_snapshot("u_ud").permStats.lv)

      local _, _ = driver.add_player("u_mt", "MtPlayer")
      local mtProxy = setmetatable({}, {
        __index = { UserId = "u_mt" },
      })
      driver.fire_goods_purchase(Config.GOODS_ID.PERM_HP, 1, mtProxy, "tx_se_001")
      driver.fire_goods_purchase(Config.GOODS_ID.PERM_HP, 1, mtProxy, "tx_se_001")
      assert.are.equal(1, started.runtime:get_player_snapshot("u_mt").permStats.hp)

      driver.add_player(10086, "NumPlayer")
      driver.add_player("u_str", "StrPlayer")
      driver.fire_goods_purchase(Config.GOODS_ID.PERM_CNT, 1, 10086, { txId = "tx_num_1" })
      driver.fire_goods_purchase({ goodsId = Config.GOODS_ID.PERM_CNT, txId = "tx_num_1" }, 1, 10086)
      assert.are.equal(1, started.runtime:get_player_snapshot(10086).permStats.cnt)

      driver.fire_goods_purchase({ goodsId = Config.GOODS_ID.PERM_CNT, txId = "tx_str_obj_1" }, 1, "u_str")
      driver.fire_goods_purchase({ goodsId = Config.GOODS_ID.PERM_CNT, txId = "tx_str_obj_1" }, 1, "u_str")
      assert.are.equal(1, started.runtime:get_player_snapshot("u_str").permStats.cnt)

      local badProxy = setmetatable({}, {
        __index = function() error("broken proxy") end,
      })
      driver.fire_goods_purchase(Config.GOODS_ID.PERM_CNT, 1, badProxy)
    end)

    mt.__index = origIndex
    mt.__newindex = origNewIndex
    tmpFile:close()
    assert.is_true(okTest, tostring(testErr))
  end)

  it("按需动态攀爬门控缓存幂等、假人永禁/玩家常开不变式、滚动触发与眩晕/阵亡强制复位 (#109)", function()
    local _, driver = HostTestEnv.create()
    local started = driver.start_host()
    local world = started.host.world

    local _, playerChar = driver.add_player("u_real", "RealP")
    local botUnit = world.create_bot_unit("__bot_climb", "ClimbBot", 0, 0, 0)
    world.configure_character("__bot_climb")
    local dummyUnit = world.create_dummy_unit("__gm_dummy_climb", "ClimbDummy", 0, 0, 0)
    world.configure_character("__gm_dummy_climb")

    assert.are.equal(1, botUnit.Controller.stateWriteCounts.Climbing)
    assert.is_false(world.set_climb_enabled("__bot_climb", false))
    assert.are.equal(1, botUnit.Controller.stateWriteCounts.Climbing)

    assert.is_true(world.set_climb_enabled("__bot_climb", true))
    assert.is_true(botUnit.Controller.ClimbEnabled)
    assert.is_true(botUnit.Controller.stateEnabled.Climbing)
    assert.are.equal(2, botUnit.Controller.stateWriteCounts.Climbing)
    assert.is_true(world.set_climb_enabled("__bot_climb", true))
    assert.are.equal(2, botUnit.Controller.stateWriteCounts.Climbing)

    local dummyWritesBefore = dummyUnit.Controller.stateWriteCounts.Climbing
    assert.is_false(world.set_climb_enabled("__gm_dummy_climb", true))
    assert.is_false(dummyUnit.Controller.ClimbEnabled)
    assert.is_false(dummyUnit.Controller.stateEnabled.Climbing)
    assert.are.equal(dummyWritesBefore, dummyUnit.Controller.stateWriteCounts.Climbing)

    assert.is_true(world.set_climb_enabled("u_real", false))
    assert.is_true(playerChar.Controller.ClimbEnabled)
    assert.is_true(playerChar.Controller.stateEnabled.Climbing)

    assert.is_true(world.roll_player("__bot_climb"))
    assert.are.equal(1, botUnit.Controller.flingCount)

    world.sync_player("__bot_climb", nil, { jumpingEnabled = false, visible = true })
    assert.is_false(botUnit.Controller.ClimbEnabled)
    assert.is_false(botUnit.Controller.stateEnabled.Climbing)
    assert.is_false(botUnit.Controller.stateEnabled.EggyRush)
    assert.is_false(world.roll_player("__bot_climb"))
    assert.are.equal(1, botUnit.Controller.flingCount)
    assert.is_false(world.set_climb_enabled("__bot_climb", true))
    assert.is_false(botUnit.Controller.ClimbEnabled)

    world.sync_player("__bot_climb", nil, { jumpingEnabled = true, visible = true })
    assert.is_true(botUnit.Controller.stateEnabled.EggyRush)
    assert.is_true(world.set_climb_enabled("__bot_climb", true))
    assert.is_true(botUnit.Controller.ClimbEnabled)
    assert.is_true(world.roll_player("__bot_climb"))
    assert.are.equal(2, botUnit.Controller.flingCount)

    world.sync_player("__bot_climb", nil, { jumpingEnabled = false, visible = false })
    assert.is_false(botUnit.Controller.ClimbEnabled)
    assert.is_false(botUnit.Controller.stateEnabled.Climbing)
    assert.is_false(botUnit.Controller.stateEnabled.EggyRush)

    world.sync_player("__bot_climb", nil, { jumpingEnabled = true, visible = true })
    assert.is_true(world.set_climb_enabled("__bot_climb", true))
    world.configure_character("__bot_climb")
    assert.is_false(botUnit.Controller.ClimbEnabled)
    assert.is_false(botUnit.Controller.stateEnabled.Climbing)
    assert.is_true(botUnit.Controller.stateEnabled.EggyRush)

    world.sync_player("__bot_climb", nil, { jumpingEnabled = false, visible = false })
    assert.is_false(botUnit.Controller.stateEnabled.EggyRush)
    world.configure_character("__bot_climb")
    assert.is_true(botUnit.Controller.stateEnabled.EggyRush)
    world.sync_player("__bot_climb", nil, { jumpingEnabled = false, visible = true })
    assert.is_false(botUnit.Controller.stateEnabled.EggyRush)
  end)

  it("Host.start 默认开启 AI 填房，仅显式 opts.aiEnabled=false 关闭且忽略 rawEnv.aiEnabled", function()
    local envDefault, _ = HostTestEnv.create()
    envDefault.aiEnabled = false
    local startedDefault = Host.start(envDefault)
    assert.is_true(startedDefault.runtime:get_room_snapshot().ai.enabled)
    startedDefault.stop()

    local envGlobal, _ = HostTestEnv.create()
    local savedGlobals = {}
    for k, v in pairs(envGlobal) do
      savedGlobals[k] = rawget(_G, k)
      rawset(_G, k, v)
    end
    local okNoArg, errNoArg = pcall(function()
      local startedNoArg = Host.start()
      assert.is_true(startedNoArg.runtime:get_room_snapshot().ai.enabled)
      startedNoArg.stop()
    end)
    for k, _ in pairs(envGlobal) do
      rawset(_G, k, savedGlobals[k])
    end
    assert.is_true(okNoArg, tostring(errNoArg))

    local envDisabled, _ = HostTestEnv.create()
    local startedDisabled = Host.start(envDisabled, { aiEnabled = false })
    assert.is_false(startedDisabled.runtime:get_room_snapshot().ai.enabled)
    startedDisabled.stop()
  end)

  it("服务端 Host 为冰块与掉落物传入默认皮肤、接地/特效中心高度校准并支持更新与销毁", function()
    local env, driver = HostTestEnv.create()
    local host = Host.create(env)
    local world = host.world
    local created = driver.get_created_units()

    world.upsert_ice_block("i1", "rare", 12.0, 0.0, -5.0, 80, 80)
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

    world.upsert_ice_block("i_l1", "normal", -54.0, 3.6, 54.0, 30, 30)
    local iceL1 = created[3]
    assert.is_near(3.6, iceL1.props.Position.y, 1e-6)
    assert.is_near(1.2, iceL1.props.Scale.x, 1e-6)

    world.upsert_ice_block("i_l2", "rare", 0.0, 7.2, 0.0, 80, 80)
    local iceL2, effL2 = created[4], created[5]
    assert.is_near(7.2, iceL2.props.Position.y, 1e-6)
    assert.is_near(8.6, effL2.props.Position.y, 1e-6)

    world.upsert_world_drop({ id = "s1", rewardKind = "upgrade", rewardId = "__unknown__", x = 3.0, y = 2.0, z = 4.0 })
    local dropUnit = created[6]
    assert.are.equal("official://mesh/59302", dropUnit.props.RenderMeshId)
    assert.are.equal("official://skin/59302_0", dropUnit.props.SkinId)
    assert.is_near(2.0, dropUnit.props.Position.y, 1e-6)
    assert.is_near(0.28 * Config.LOOT_DROP_WORLD_SCALE_MUL, dropUnit.props.Scale.x, 1e-6)

    world.upsert_world_drop({ id = "drop_1", rewardKind = "upgrade", rewardId = "blade_speed", x = 12.0, y = 4.0, z = -8.0 })
    local drop1 = created[7]
    assert.are.equal("RenderUnit", drop1.unitType)
    assert.are.equal("LootDrop_drop_1", drop1.props.Name)
    assert.are.equal("drop_1", drop1.attrs[Config.ATTRS.DROP_ID])
    assert.are.equal("upgrade", drop1.attrs[Config.ATTRS.DROP_KIND])
    assert.are.equal("blade_speed", drop1.attrs[Config.ATTRS.DROP_REWARD_ID])

    world.remove_world_drop("drop_1")
    assert.is_false(drop1.destroyed)
    assert.is_false(drop1.ModelVisible)
  end)

  it("掉落渲染单位隐藏回池复用，按外观身份分池且稳态不重复创建", function()
    local env, driver = HostTestEnv.create()
    local host = Host.create(env)
    local world = host.world
    local created = driver.get_created_units()

    world.upsert_world_drop({ id = "drop_a", rewardKind = "upgrade", rewardId = "blade_speed", x = 3.0, y = 2.0, z = 4.0 })
    world.upsert_world_drop({ id = "drop_b", rewardKind = "held", rewardId = "Snowball", x = 6.0, y = 2.0, z = 8.0 })
    assert.are.equal(2, #created)
    local first = created[1]
    local held = created[2]

    world.remove_world_drop("drop_a")
    assert.is_false(first.destroyed)
    assert.is_false(first.ModelVisible)

    world.upsert_world_drop({ id = "drop_c", rewardKind = "upgrade", rewardId = "blade_speed", x = 12.0, y = 2.0, z = 14.0 })
    assert.are.equal(2, #created)
    assert.is_false(first.destroyed)
    assert.is_true(first.ModelVisible)
    assert.are.equal("LootDrop_drop_a", first.Name, "池化复用不得改名：引擎把改名当作销毁+重建")
    assert.are.equal("drop_c", first.attrs[Config.ATTRS.DROP_ID])
    local anchor = first.attrs.B_DropAnchor
    assert.is_not_nil(anchor)
    assert.are.equal(12.0, anchor.x)
    assert.are.equal(first.Position.y, anchor.y)
    assert.are.equal(14.0, anchor.z)
    assert.are.equal(12.0, first.Position.x)
    assert.are.equal(14.0, first.Position.z)
    assert.is_true(first.attrWrites < 18, "复用不得重复同步未变化的全部属性")

    world.remove_world_drop("drop_b")
    world.upsert_world_drop({ id = "drop_d", rewardKind = "upgrade", rewardId = "blade_speed", x = 18.0, y = 2.0, z = 20.0 })
    assert.are.equal(3, #created)
    assert.is_false(held.destroyed)
  end)

  it("静态地面射线复用排除表与参数对象，实体增删时按脏标记刷新", function()
    local env, driver = HostTestEnv.create()
    local session = Host.start(env, { aiEnabled = false })
    local world = session.host.world
    local paramsByCall = {}
    local function recordRaycast(_, _, _, params)
      paramsByCall[#paramsByCall + 1] = params
      return nil
    end
    driver.set_raycast(recordRaycast)

    world.raycast_static(0.0, 4.0, 0.0, 0.0, -2.0, 0.0)
    world.raycast_static(1.0, 4.0, 1.0, 0.0, -2.0, 0.0)
    assert.are.equal(2, #paramsByCall)
    assert.are.equal(paramsByCall[1], paramsByCall[2])
    local excludedBefore = paramsByCall[1].FilterDescendantsInstances
    local excludedCountBefore = #excludedBefore

    local player, char = driver.add_player("uRay", "Ray")
    session.runtime:on_intent("uRay", { kind = Config.INTENT_KIND.SKIP_TUTORIAL })
    world.raycast_static(2.0, 4.0, 2.0, 0.0, -2.0, 0.0)
    assert.are.equal(3, #paramsByCall)
    assert.are.equal(excludedCountBefore + 1, #paramsByCall[3].FilterDescendantsInstances)
    assert.are.equal(char, paramsByCall[3].FilterDescendantsInstances[1])
    assert.are.equal(paramsByCall[2], paramsByCall[3])
    local replacement = HostTestEnv.make_char()
    player.Character = replacement
    player.CharacterAdded:Fire(replacement)
    world.raycast_static(3.0, 4.0, 3.0, 0.0, -2.0, 0.0)
    assert.are.equal(replacement, paramsByCall[4].FilterDescendantsInstances[1])
    driver.remove_player(player)
    world.raycast_static(4.0, 4.0, 4.0, 0.0, -2.0, 0.0)
    assert.are.equal(excludedCountBefore, #paramsByCall[5].FilterDescendantsInstances)
    session.stop()
  end)

  it("红名缩放以 Vector3 调用 EggyUnit:SetScale，并在阵亡清除红名后恢复 (1,1,1)", function()
    local _, driver = HostTestEnv.create()
    local started = driver.start_host()
    local _, char = driver.add_player("uRed", "RedHero")

    assert.is_near(1.0, char.scale.x, 1e-6)
    assert.is_true(started.runtime:on_gm_command("uRed", { action = "max_all_stats" }, true).ok)
    assert.is_true(started.runtime:on_gm_command("uRed", { action = "apply_shield" }, true).ok)
    char.pos = { x = 0.0, y = 2.0, z = 30.0 }

    for i = 1, Config.RED_NAME_KILL_STREAK_THRESHOLD do
      local vicId = "uVic_" .. tostring(i)
      local pVic, charVic = driver.add_player(vicId, "Vic" .. tostring(i))
      assert.is_true(started.runtime:on_gm_command(vicId, { action = "reset_stats" }, true).ok)
      assert.is_true(started.runtime:on_gm_command(vicId, { action = "break_all_blades" }, true).ok)
      char.pos = { x = 0.0, y = 2.0, z = 30.0 }
      charVic.pos = { x = 2.0, y = 2.0, z = 30.0 }
      for _ = 1, 30 do
        driver.tick(1 / 30)
        local snap = started.runtime:get_player_snapshot(vicId)
        if snap and snap.state == Config.PLAYER_STATE.DEAD then
          break
        end
      end
      assert.are.equal(Config.PLAYER_STATE.DEAD, started.runtime:get_player_snapshot(vicId).state)
      driver.remove_player(pVic)
    end

    assert.is_true(started.runtime:get_player_snapshot("uRed").isRedName)
    assert.is_near(Config.RED_NAME_SCALE, char.scale.x, 1e-6)
    assert.is_near(Config.RED_NAME_SCALE, char.scale.y, 1e-6)
    assert.is_near(Config.RED_NAME_SCALE, char.scale.z, 1e-6)

    assert.is_true(started.runtime:on_gm_command("uRed", { action = "kill_self" }, true).ok)
    assert.is_false(started.runtime:get_player_snapshot("uRed").isRedName)
    assert.is_near(1.0, char.scale.x, 1e-6)
    assert.is_near(1.0, char.scale.y, 1e-6)
    assert.is_near(1.0, char.scale.z, 1e-6)
  end)
end)
