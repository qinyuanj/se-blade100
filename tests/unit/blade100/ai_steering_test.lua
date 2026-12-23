local Config = require("common.kernel.api").Config
local SpatialTopology = require("common.kernel.api").SpatialTopology
local Stats = require("common.kernel.api").Stats
local Rng = require("server.core.api").Rng
local SpatialGrid = require("server.core.api").SpatialGrid
local AiConfig = require("server.ai_bots.ai_config")
local ArenaBotBrain = require("server.ai_bots.arena_bot_brain")
local Runtime = require("server.app.api").Runtime
local FakeHost = require("tests.support.fake_host")

local INTENT = AiConfig.INTENT

local function make_player(opts)
  opts = opts or {}
  local perm = Stats.copy_stats(opts.permStats, Config.MAX_PERM_STEPS)
  local run = Stats.copy_stats(opts.runStats)
  local st = Stats.compute(perm, run, false, opts.isRedName == true)
  local blades = {}
  if opts.blades then
    for i = 1, #opts.blades do
      blades[i] = opts.blades[i]
    end
  else
    for i = 1, st.bladeCount do
      blades[i] = st.bladeMaxDur
    end
  end
  return {
    userId = opts.userId or "__bot_s1",
    displayName = opts.displayName or "走位蛋仔",
    isBot = true,
    state = opts.state or Config.PLAYER_STATE.ALIVE,
    permStats = perm,
    runStats = run,
    stats = st,
    blades = blades,
    health = opts.health ~= nil and opts.health or st.maxHealth,
    heldItem = opts.heldItem or "",
    invulnerableEnd = opts.invulnerableEnd or 0.0,
    protectedEnd = opts.protectedEnd or 0.0,
    stunEnd = opts.stunEnd or 0.0,
    slowEnd = opts.slowEnd or 0.0,
    reforgeEnd = 0.0,
    isRedName = opts.isRedName == true,
  }
end

local function make_snap(player, x, z, y)
  local bodyRadius = (player.stats and player.stats.bodyRadius) or Config.BODY_RADIUS
  local rOut = bodyRadius + (player.stats and player.stats.bladeLength or Config.BASE_BLADE_LENGTH)
  return {
    userId = player.userId,
    player = player,
    x = x or 0.0,
    y = y or Config.SPAWN_DEFAULT_Y,
    z = z or 0.0,
    bodyRadius = bodyRadius,
    rIn = bodyRadius,
    rOut = rOut,
  }
end

local function make_world(opts)
  opts = opts or {}
  local playerGrid = SpatialGrid.rebuild_snapshots(SpatialGrid.new(), opts.snaps or {})
  local iceGrid = SpatialGrid.new()
  for _, block in ipairs(opts.iceBlocks or {}) do
    SpatialGrid.add(iceGrid, block)
  end
  local dropGrid = SpatialGrid.new()
  for _, drop in pairs(opts.worldDrops or {}) do
    SpatialGrid.add(dropGrid, drop)
  end
  return {
    playerGrid = playerGrid,
    iceGrid = iceGrid,
    dropGrid = dropGrid,
    worldDrops = opts.worldDrops or {},
  }
end

describe("ArenaBotBrain 12-direction context steering (observable via decide)", function()
  it("FarmIce 破冰切向轨道（Orbit-to-Break）：在理想擦刀距离附近包含显著切向分量而不直冲冰块中心", function()
    local now = 10.0
    local rng = Rng.new(401)
    local bot = make_player({ userId = "__bot_orbit", health = 100 })
    local botSnap = make_snap(bot, 0.0, 0.0)

    local ice = { id = 101, kind = Config.ICE_KIND.NORMAL, x = 2.6, z = 0.0, hp = 30, maxHp = 30, radius = Config.ICE_BLOCK_RADIUS }
    local world = make_world({
      snaps = { botSnap },
      iceBlocks = { ice },
    })

    local aiState = ArenaBotBrain.create_state("__bot_orbit", "elite", "farmer", rng)
    local out = ArenaBotBrain.decide(botSnap, aiState, world, now, 0, rng)

    assert.are.equal(INTENT.FARM_ICE, out.intent)
    assert.is_false(out.stop)
    local mag = math.sqrt(out.moveX * out.moveX + out.moveZ * out.moveZ)
    assert.is_near(1.0, mag, 1e-4)
    assert.is_true(math.abs(out.moveZ) >= 0.45)
  end)

  it("非目标冰块避障：前往 +X 掉落物途中右前方 < 3m 有非目标冰块阻挡时，移动向量向 -Z 明显绕开", function()
    local now = 15.0
    local rng = Rng.new(402)
    local bot = make_player({ userId = "__bot_obs", health = 100 })
    local botSnap = make_snap(bot, 0.0, 0.0)

    local blockerIce = { id = 201, kind = Config.ICE_KIND.NORMAL, x = 1.8, z = 0.6, hp = 30, maxHp = 30, radius = Config.ICE_BLOCK_RADIUS }
    local worldBlocked = make_world({
      snaps = { botSnap },
      iceBlocks = { blockerIce },
      worldDrops = {
        drop1 = { id = "drop1", rewardKind = "upgrade", rewardId = "blade_level", x = 8.0, z = 0.0, expireAt = now + 20.0 },
      },
    })

    local aiState = ArenaBotBrain.create_state("__bot_obs", "elite", "scavenger", rng)
    local out = ArenaBotBrain.decide(botSnap, aiState, worldBlocked, now, 0, rng)

    assert.are.equal(INTENT.LOOT_DROP, out.intent)
    assert.is_false(out.stop)
    assert.is_true(out.moveZ < -0.15)
  end)

  it("空气墙折返：处于 x = 95 靠近 +100 边界时，外向 +X 方向被压制并偏向场内", function()
    local now = 20.0
    local rng = Rng.new(403)
    local bot = make_player({ userId = "__bot_wall", health = 100 })
    local botSnap = make_snap(bot, 95.0, 0.0)

    local worldRoam = make_world({ snaps = { botSnap } })
    local aiState = ArenaBotBrain.create_state("__bot_wall", "elite", "farmer", rng)
    local outRoam = ArenaBotBrain.decide(botSnap, aiState, worldRoam, now, 0, rng)
    assert.are.equal(INTENT.ROAM, outRoam.intent)
    assert.is_false(outRoam.stop)
    assert.is_true(outRoam.moveX < 0.0)

    local worldDrop = make_world({
      snaps = { botSnap },
      worldDrops = {
        dropEdge = { id = "dropEdge", x = 99.0, z = 0.0, expireAt = now + 20.0 },
      },
    })
    local aiState2 = ArenaBotBrain.create_state("__bot_wall2", "elite", "scavenger", Rng.new(403))
    local outDrop = ArenaBotBrain.decide(botSnap, aiState2, worldDrop, now, 0, Rng.new(403))
    assert.are.equal(INTENT.LOOT_DROP, outDrop.intent)
    assert.is_false(outDrop.stop)
    assert.is_true(outDrop.moveX < 0.15)
  end)

  it("静态障碍避让与切向滑墙：迎面中央 12m×12m 核心、SE 5.5m×5.5m 粗柱及 NE 墙基时主动切向绕开", function()
    local cases = {
      {
        name = "central_core",
        botX = -9.5, botZ = 0.0,
        dropX = 12.0, dropZ = 0.0,
        seed = 7001,
      },
      {
        name = "se_pillar_nw",
        botX = 40.5, botZ = 46.5,
        dropX = 54.0, dropZ = 46.5,
        seed = 7002,
      },
      {
        name = "ne_core",
        botX = 45.5, botZ = -54.0,
        dropX = 64.0, dropZ = -54.0,
        seed = 7003,
      },
    }

    for _, c in ipairs(cases) do
      local now = 30.0
      local rng = Rng.new(c.seed)
      local bot = make_player({ userId = "__bot_static_" .. c.name, health = 100 })
      local botSnap = make_snap(bot, c.botX, c.botZ, 0.0)
      local world = make_world({
        snaps = { botSnap },
        worldDrops = {
          targetDrop = { id = "targetDrop", rewardKind = "upgrade", rewardId = "blade_level", x = c.dropX, z = c.dropZ, expireAt = now + 20.0 },
        },
      })
      local aiState = ArenaBotBrain.create_state(bot.userId, "elite", "scavenger", rng)
      local out = ArenaBotBrain.decide(botSnap, aiState, world, now, 0, rng)
      assert.are.equal(INTENT.LOOT_DROP, out.intent, c.name)
      assert.is_false(out.stop, c.name)
      assert.is_true(math.abs(out.moveZ) >= 0.35, c.name .. " moveZ=" .. tostring(out.moveZ))
      assert.is_true(out.moveX < 0.85, c.name .. " moveX=" .. tostring(out.moveX))
    end
  end)

  it("立体通道偏好与高差冰块降权：优先同层与外环/十字干道冰块，且漫游航点偏向外环/干道不落障碍内", function()
    local now = 40.0
    local rng = Rng.new(7010)
    local bot = make_player({ userId = "__bot_vert_ice", health = 100 })
    local botSnap = make_snap(bot, 0.0, -35.0, 0.0)

    local highIce = { id = 901, kind = Config.ICE_KIND.NORMAL, x = 0.0, y = 3.6, z = -29.0, hp = 30, maxHp = 30, radius = Config.ICE_BLOCK_RADIUS }
    local sameLayerIce = { id = 902, kind = Config.ICE_KIND.NORMAL, x = 0.0, y = 0.0, z = -43.0, hp = 30, maxHp = 30, radius = Config.ICE_BLOCK_RADIUS }
    local world = make_world({
      snaps = { botSnap },
      iceBlocks = { highIce, sameLayerIce },
    })

    local aiState = ArenaBotBrain.create_state("__bot_vert_ice", "elite", "farmer", rng)
    local out = ArenaBotBrain.decide(botSnap, aiState, world, now, 0, rng)
    assert.are.equal(INTENT.FARM_ICE, out.intent)
    assert.is_true(out.moveZ < -0.2, "expected moveZ < -0.2, got " .. tostring(out.moveZ))

    local roamRng = Rng.new(7011)
    local roamState = ArenaBotBrain.create_state("__bot_roam_pref", "standard", "farmer", roamRng)
    local roamBot = make_player({ userId = "__bot_roam_pref", health = 100 })
    local emptyWorld = make_world({ snaps = { make_snap(roamBot, 0.0, -35.0, 0.0) } })
    local outerCount = 0
    local corridorCount = 0
    local totalSamples = 40
    for i = 1, totalSamples do
      roamState.roamExpireAt = 0.0
      local snap = make_snap(roamBot, 0.0, -35.0, 0.0)
      ArenaBotBrain.decide(snap, roamState, emptyWorld, 50.0 + i * 10.0, 0, roamRng)
      local rx, rz = roamState.roamX, roamState.roamZ
      assert.is_true(math.abs(rx) <= SpatialTopology.SAFE_HALF_EXTENT + 1e-6)
      assert.is_true(math.abs(rz) <= SpatialTopology.SAFE_HALF_EXTENT + 1e-6)
      local blocked = SpatialTopology.is_point_blocked(rx, roamState.roamY or 0.0, rz, 0.5)
      assert.is_false(blocked, "roam waypoint fell inside static obstacle")
      if SpatialTopology.is_in_outer_ring(rx, rz) then
        outerCount = outerCount + 1
      elseif SpatialTopology.is_in_cross_corridor(rx, rz) then
        corridorCount = corridorCount + 1
      end
    end
    assert.is_true(outerCount >= 8, "outerCount=" .. tostring(outerCount))
    assert.is_true(corridorCount >= 6, "corridorCount=" .. tostring(corridorCount))
  end)

  it("敌方刀阵危险排斥：全碎且残血时遇 +X 强敌时触发 Flee 且移动向量远离强敌（moveX < -0.5）", function()
    local now = 25.0
    local rng = Rng.new(404)
    local bot = make_player({ userId = "__bot_flee", health = 40, blades = { 0, 0, 0 } })
    local strongEnemy = make_player({
      userId = "p_strong",
      runStats = { lv = 5, cnt = 3, len = 2 },
      health = 100,
    })

    local botSnap = make_snap(bot, 0.0, 0.0)
    local enemySnap = make_snap(strongEnemy, 6.0, 0.0)
    local world = make_world({ snaps = { botSnap, enemySnap } })

    local aiState = ArenaBotBrain.create_state("__bot_flee", "elite", "farmer", rng)
    local out = ArenaBotBrain.decide(botSnap, aiState, world, now, 0, rng)

    assert.are.equal(INTENT.FLEE, out.intent)
    assert.is_false(out.stop)
    assert.is_true(out.moveX < -0.5)
  end)

  it("危险场差异化：敌方无敌纳入斥力危险场主动绕避，敌方保护排除在危险场外不偏转，自身无敌迎面压进不被排斥", function()
    local now = 26.0

    local botScav = make_player({
      userId = "__bot_steer_invul",
      runStats = { lv = 5, cnt = 3 },
      health = 120,
    })
    local invulBlocker = make_player({
      userId = "p_invul_blk",
      health = 100,
      invulnerableEnd = now + 8.0,
    })
    local botScavSnap = make_snap(botScav, 0.0, 0.0)
    local worldInvulBlocker = make_world({
      snaps = { botScavSnap, make_snap(invulBlocker, 5.0, 2.5) },
      worldDrops = {
        drop1 = { id = "drop1", rewardKind = "upgrade", rewardId = "shield", x = 14.0, z = 0.0, expireAt = now + 20.0 },
      },
    })
    local stInvulBlk = ArenaBotBrain.create_state("__bot_steer_invul", "elite", "scavenger", Rng.new(406))
    stInvulBlk.currentIntent = INTENT.LOOT_DROP
    stInvulBlk.intentStartTime = now
    local outInvulBlk = ArenaBotBrain.decide(botScavSnap, stInvulBlk, worldInvulBlocker, now, 0, Rng.new(406))
    assert.is_false(outInvulBlk.stop)
    assert.is_true(outInvulBlk.moveZ < -0.25 or outInvulBlk.moveX < -0.25,
      "expected deflect/flee away from invul blocker, got move=(" .. tostring(outInvulBlk.moveX) .. "," .. tostring(outInvulBlk.moveZ) .. ")")

    local protBlocker = make_player({
      userId = "p_prot_blk",
      runStats = { lv = 6, cnt = 4, len = 2 },
      health = 150,
      protectedEnd = now + 4.0,
    })
    local worldProtBlocker = make_world({
      snaps = { botScavSnap, make_snap(protBlocker, 4.0, 1.5) },
      worldDrops = {
        drop1 = { id = "drop1", rewardKind = "upgrade", rewardId = "blade_level", x = 10.0, z = 0.0, expireAt = now + 20.0 },
      },
    })
    local stProtBlk = ArenaBotBrain.create_state("__bot_steer_invul", "elite", "scavenger", Rng.new(407))
    local outProtBlk = ArenaBotBrain.decide(botScavSnap, stProtBlk, worldProtBlocker, now, 0, Rng.new(407))
    assert.are.equal(INTENT.LOOT_DROP, outProtBlk.intent)
    assert.is_true(outProtBlk.moveX > 0.85, "protected enemy should not deflect path, got moveX=" .. tostring(outProtBlk.moveX))

    local invulSelfBot = make_player({
      userId = "__bot_self_invul_chase",
      health = 60,
      invulnerableEnd = now + 9.0,
    })
    local titanEnemy = make_player({
      userId = "p_titan_chase",
      runStats = { lv = 6, cnt = 4, len = 2 },
      health = 150,
    })
    local invulSelfSnap = make_snap(invulSelfBot, 0.0, 0.0)
    local worldSelfInvul = make_world({
      snaps = { invulSelfSnap, make_snap(titanEnemy, 6.0, 0.0) },
    })
    local stSelfInvul = ArenaBotBrain.create_state("__bot_self_invul_chase", "elite", "brawler", Rng.new(408))
    local outSelfInvul = ArenaBotBrain.decide(invulSelfSnap, stSelfInvul, worldSelfInvul, now, 0, Rng.new(408))
    assert.are.equal(INTENT.ENGAGE, outSelfInvul.intent)
    assert.is_true(outSelfInvul.moveX > 0.5, "self invul should press toward +X titan, got moveX=" .. tostring(outSelfInvul.moveX))
  end)

  it("Engage spacing includes the target effective body radius for normal and Red Name entities", function()
    local function engage_move_x(targetIsRedName)
      local now = 24.0
      local bot = make_player({
        userId = targetIsRedName and "__bot_red_target" or "__bot_normal_target",
        runStats = { lv = 5, cnt = 3 },
        health = Config.BASE_MAX_HEALTH,
      })
      local target = make_player({
        userId = targetIsRedName and "red_target" or "normal_target",
        health = Config.BASE_MAX_HEALTH,
        isRedName = targetIsRedName,
      })
      local botSnap = make_snap(bot, 0.0, 0.0)
      local targetSnap = make_snap(target, 2.4, 0.0)
      targetSnap.rOut = nil
      assert.is_near(targetIsRedName and 0.9 or 0.6, targetSnap.bodyRadius, 1e-9)
      local world = make_world({ snaps = { botSnap, targetSnap } })
      local aiState = ArenaBotBrain.create_state(bot.userId, "elite", "brawler", Rng.new(4701))
      local out = ArenaBotBrain.decide(botSnap, aiState, world, now, 0, Rng.new(4701))
      assert.are.equal(INTENT.ENGAGE, out.intent)
      return out.moveX
    end

    local normalMoveX = engage_move_x(false)
    local redTargetMoveX = engage_move_x(true)
    assert.is_true(normalMoveX > 0.0, "normal target moveX=" .. tostring(normalMoveX))
    assert.is_true(redTargetMoveX < 0.0, "Red Name target moveX=" .. tostring(redTargetMoveX))
  end)

  it("防卡死脱困（Anti-Stuck）：非眩晕持续移动 1.0s 原地不动触发偏转脱困，连续第 2 次卡死触发 wantJump = true", function()
    local rng = Rng.new(405)
    local bot = make_player({ userId = "__bot_stuck", health = 100 })
    local botSnap = make_snap(bot, 0.0, 0.0)

    local world = make_world({
      snaps = { botSnap },
      worldDrops = {
        dropFar = { id = "dropFar", x = 20.0, z = 0.0, expireAt = 100.0 },
      },
    })

    local aiState = ArenaBotBrain.create_state("__bot_stuck", "elite", "scavenger", rng)

    local out0 = ArenaBotBrain.decide(botSnap, aiState, world, 10.0, 0, rng)
    assert.are.equal(INTENT.LOOT_DROP, out0.intent)
    local baseX, baseZ = out0.moveX, out0.moveZ
    assert.is_true(baseX > 0.85)
    assert.is_false(out0.wantJump)

    local sawEscapeDeflection = false
    local sawSecondStuckJump = false
    for step = 1, 12 do
      local t = 10.0 + step * 0.25
      local out = ArenaBotBrain.decide(botSnap, aiState, world, t, 0, rng)
      local dot = out.moveX * baseX + out.moveZ * baseZ
      if t >= 11.0 and dot < 0.5 then
        sawEscapeDeflection = true
      end
      if out.wantJump then
        sawSecondStuckJump = true
      end
    end

    assert.is_true(sawEscapeDeflection)
    assert.is_true(sawSecondStuckJump)
  end)

  it("RAMP_ENTRIES 收归 SpatialTopology 单一真源，不含主 Quad 南北攀爬墙 (0, ±26) 且全部入口无障碍", function()
    assert.are.equal(SpatialTopology.RAMP_ENTRIES, AiConfig.RAMP_ENTRIES)
    assert.are.equal(6, #AiConfig.RAMP_ENTRIES)

    for _, entry in ipairs(AiConfig.RAMP_ENTRIES) do
      local isClimbWall = (math.abs(entry.x) < 1e-6) and (math.abs(math.abs(entry.z) - 26.0) < 1e-6)
      assert.is_false(isClimbWall, "RAMP_ENTRIES must not contain climb wall (0, ±26)")
      assert.is_false(
        SpatialTopology.is_point_blocked(entry.x, SpatialTopology.L0_Y, entry.z, 0.5),
        "ramp entry blocked: " .. tostring(entry.id)
      )
    end
  end)

  it("FarmIce 破冰身位按冰块类别区分（普通 1.20m vs 稀有 1.50m）：近距对稀有冰块主动外推避挤、远距更早切入环绕", function()
    local function decide_farm_ice(iceKind, dist)
      local now = 12.0
      local rng = Rng.new(13111)
      local bot = make_player({ userId = "__bot_ice_rad", health = 100 })
      local botSnap = make_snap(bot, 0.0, -45.0)
      local hp = (iceKind == Config.ICE_KIND.RARE) and Config.ICE_RARE_HP or Config.ICE_NORMAL_HP
      local ice = {
        id = "ice_probe_" .. iceKind,
        kind = iceKind,
        x = dist,
        y = Config.SPAWN_DEFAULT_Y,
        z = -45.0,
        hp = hp,
        maxHp = hp,
      }
      local world = make_world({
        snaps = { botSnap },
        iceBlocks = { ice },
      })
      local aiState = ArenaBotBrain.create_state(bot.userId, "elite", "farmer", rng)
      local out = ArenaBotBrain.decide(botSnap, aiState, world, now, 0, rng)
      assert.are.equal(INTENT.FARM_ICE, out.intent)
      assert.is_false(out.stop)
      return out
    end

    local nearNormal = decide_farm_ice(Config.ICE_KIND.NORMAL, 2.15)
    local nearRare = decide_farm_ice(Config.ICE_KIND.RARE, 2.15)
    assert.is_true(nearNormal.moveX > 0.0, "普通冰 2.15m 仍处于环绕内收带，got moveX=" .. tostring(nearNormal.moveX))
    assert.is_true(math.abs(nearNormal.moveZ) >= 0.45)
    assert.is_true(nearRare.moveX < 0.0, "稀有冰 2.15m 必须外推避挤，got moveX=" .. tostring(nearRare.moveX))
    assert.is_true(math.abs(nearRare.moveZ) >= 0.45)

    local farNormal = decide_farm_ice(Config.ICE_KIND.NORMAL, 3.20)
    local farRare = decide_farm_ice(Config.ICE_KIND.RARE, 3.20)
    assert.is_true(farNormal.moveX > 0.85, "普通冰 3.20m 应直线逼近，got moveX=" .. tostring(farNormal.moveX))
    assert.is_true(math.abs(farRare.moveZ) >= 0.45, "稀有冰 3.20m 应提前进入切向环绕，got moveZ=" .. tostring(farRare.moveZ))
  end)

  it("非目标冰块避障按类别解析半径：绕行未显式带 radius 的稀有冰块时侧向规避强于同位置普通冰块", function()
    local function steer_past_blocker(iceKind)
      local now = 18.0
      local rng = Rng.new(13112)
      local bot = make_player({ userId = "__bot_obs_rare", health = 100 })
      local botSnap = make_snap(bot, 0.0, 0.0)
      local hp = (iceKind == Config.ICE_KIND.RARE) and Config.ICE_RARE_HP or Config.ICE_NORMAL_HP
      local blocker = {
        id = "blocker_" .. iceKind,
        kind = iceKind,
        x = 2.4,
        y = Config.SPAWN_DEFAULT_Y,
        z = 0.7,
        hp = hp,
        maxHp = hp,
      }
      local world = make_world({
        snaps = { botSnap },
        iceBlocks = { blocker },
        worldDrops = {
          dropTarget = { id = "dropTarget", rewardKind = "upgrade", rewardId = "blade_level", x = 8.0, z = 0.0, expireAt = now + 20.0 },
        },
      })
      local aiState = ArenaBotBrain.create_state(bot.userId, "elite", "scavenger", rng)
      local out = ArenaBotBrain.decide(botSnap, aiState, world, now, 0, rng)
      assert.are.equal(INTENT.LOOT_DROP, out.intent)
      return out
    end

    local outNormal = steer_past_blocker(Config.ICE_KIND.NORMAL)
    local outRare = steer_past_blocker(Config.ICE_KIND.RARE)
    assert.is_true(outNormal.moveZ < 0.0)
    assert.is_true(outRare.moveZ < outNormal.moveZ, "稀有冰避障侧移应强于普通冰: rare=" .. tostring(outRare.moveZ) .. " normal=" .. tostring(outNormal.moveZ))
  end)

  it("Runtime + FakeHost 端到端：AI 蛋仔感知并绕行攻击稀有冰块，保持更大破冰身位不挤压卡顿并稳定击碎", function()
    local function run_bot_farm_e2e(iceKind)
      local host = FakeHost.new({ start_time = 0.0, seed = 13113 })
      local rt = Runtime.new(host.ports, { aiEnabled = true, targetPopulation = 0 })
      rt:on_player_join("real_observer", "Observer")
      host:set_player_position("real_observer", -18.0, Config.SPAWN_DEFAULT_Y, -45.0)

      local iceX, iceZ = 6.0, -45.0
      local bot = rt:spawn_bot({
        tier = "elite",
        archetype = "farmer",
        x = 0.5,
        y = Config.SPAWN_DEFAULT_Y,
        z = -45.0,
      })
      assert.is_not_nil(bot)
      local botUid = bot.userId
      local ice = rt.arena:spawn_gm_ice(iceKind, iceX, Config.SPAWN_DEFAULT_Y, iceZ, host.ports.clock.rand, 0.0)
      local iceId = ice.id

      local dt = Config.FIXED_DT
      local broken = false
      local minDist = math.huge
      local totalTravel = 0.0
      local prevX, _, prevZ = host.ports.world.get_player_position(botUid)
      for _ = 1, 450 do
        host:advance(dt)
        host:step_physics(dt, rt)
        rt:on_step(dt)

        local cx, _, cz = host.ports.world.get_player_position(botUid)
        local stepDist = math.sqrt((cx - prevX) * (cx - prevX) + (cz - prevZ) * (cz - prevZ))
        totalTravel = totalTravel + stepDist
        prevX, prevZ = cx, cz

        local blocks = rt.arena:get_ice_view()
        if blocks[iceId] then
          local d = math.sqrt((cx - iceX) * (cx - iceX) + (cz - iceZ) * (cz - iceZ))
          if d < minDist then
            minDist = d
          end
        else
          broken = true
          break
        end
      end

      return {
        broken = broken,
        minDist = minDist,
        totalTravel = totalTravel,
      }
    end

    local normalRes = run_bot_farm_e2e(Config.ICE_KIND.NORMAL)
    local rareRes = run_bot_farm_e2e(Config.ICE_KIND.RARE)

    assert.is_true(normalRes.broken, "AI 蛋仔应能击碎普通冰块")
    assert.is_true(rareRes.broken, "AI 蛋仔应在合理步数内绕行击碎稀有冰块")
    assert.is_true(rareRes.totalTravel >= 5.0, "AI 蛋仔破冰期间应保持顺畅环绕位移而非贴脸卡死，travel=" .. tostring(rareRes.totalTravel))
    assert.is_true(rareRes.minDist >= (Config.BODY_RADIUS + Config.ICE_RARE_BLOCK_RADIUS),
      "AI 蛋仔自身转向应保持在稀有冰块 1.50m 受击外缘之外不贴脸挤压，minDist=" .. tostring(rareRes.minDist))
    local function farm_move_x_at(d, kind)
      local b = make_player({ userId = "__bot_farm_probe", health = Config.BASE_MAX_HEALTH })
      local bSnap = make_snap(b, 0.0, 0.0)
      local world = make_world({
        snaps = { bSnap },
        iceBlocks = {
          { id = "probe_ice", kind = kind, x = d, y = Config.SPAWN_DEFAULT_Y, z = 0.0, radius = Config.ice_block_radius(kind), hp = 80, maxHp = 80 },
        },
      })
      local st = ArenaBotBrain.create_state(b.userId, "elite", "farmer", Rng.new(9091))
      local out = ArenaBotBrain.decide(bSnap, st, world, 10.0, 0, Rng.new(9091))
      assert.are.equal(INTENT.FARM_ICE, out.intent)
      return out.moveX
    end
    assert.is_true(farm_move_x_at(2.0, Config.ICE_KIND.NORMAL) > 0,
      "普通冰块 d=2.0 高于 dNear 时应继续靠近")
    assert.is_true(farm_move_x_at(2.0, Config.ICE_KIND.RARE) < 0,
      "稀有冰块 d=2.0 低于更大 dNear 时应主动退开保持身位")
  end)

  it("高台真实接地 sy≈3.59 位于底层承重墩外缘正前方时无虚拟推斥，AI 蛋仔沿期望方向直线前进 (#130)", function()
    local cases = {
      {
        name = "l1_over_ne_core",
        botX = 46.5, botY = 3.59, botZ = -54.0,
        dropX = 58.0, dropY = 3.6, dropZ = -54.0,
        wantDirX = 1.0, wantDirZ = 0.0,
        seed = 7101,
      },
      {
        name = "l1_over_se_pillar_ne",
        botX = 61.5, botY = 3.59, botZ = 52.0,
        dropX = 61.5, dropY = 3.6, dropZ = 45.5,
        wantDirX = 0.0, wantDirZ = -1.0,
        seed = 7102,
      },
    }

    for _, c in ipairs(cases) do
      local now = 32.0
      local rng0 = Rng.new(c.seed)
      local bot0 = make_player({ userId = "__bot_ground_" .. c.name .. "_0", health = 100 })
      local botSnap0 = make_snap(bot0, c.botX, c.botZ, c.botY)
      local world0 = make_world({
        snaps = { botSnap0 },
        worldDrops = {
          targetDrop = {
            id = "targetDrop",
            rewardKind = "upgrade",
            rewardId = "blade_level",
            x = c.dropX,
            y = c.dropY,
            z = c.dropZ,
            expireAt = now + 20.0,
          },
        },
      })
      local aiState0 = ArenaBotBrain.create_state(bot0.userId, "elite", "scavenger", rng0)
      local out0 = ArenaBotBrain.decide(botSnap0, aiState0, world0, now, 0, rng0)
      assert.are.equal(INTENT.LOOT_DROP, out0.intent, c.name .. " lod=0")
      assert.is_false(out0.stop, c.name .. " lod=0")
      local align0 = out0.moveX * c.wantDirX + out0.moveZ * c.wantDirZ
      assert.is_true(
        align0 > 0.90,
        string.format("%s lod=0 不得受底层承重墩虚拟推斥: align=%.3f move=(%.3f, %.3f)", c.name, align0, out0.moveX, out0.moveZ)
      )

      local rng2 = Rng.new(c.seed + 2)
      local bot2 = make_player({ userId = "__bot_ground_" .. c.name .. "_2", health = 100 })
      local botSnap2 = make_snap(bot2, c.botX, c.botZ, c.botY)
      local world2 = make_world({ snaps = { botSnap2 } })
      local aiState2 = ArenaBotBrain.create_state(bot2.userId, "elite", "farmer", rng2)
      aiState2.roamX = c.dropX
      aiState2.roamY = c.dropY
      aiState2.roamZ = c.dropZ
      aiState2.roamExpireAt = now + 20.0
      local out2 = ArenaBotBrain.decide(botSnap2, aiState2, world2, now, 2, rng2)
      assert.are.equal(INTENT.ROAM, out2.intent, c.name .. " lod=2")
      assert.is_false(out2.stop, c.name .. " lod=2")
      local align2 = out2.moveX * c.wantDirX + out2.moveZ * c.wantDirZ
      assert.is_true(
        align2 > 0.90,
        string.format("%s lod=2 不得受底层承重墩虚拟推斥: align=%.3f move=(%.3f, %.3f)", c.name, align2, out2.moveX, out2.moveZ)
      )
    end
  end)

  it("高台与王座真实接地 sy≈3.59 / 7.19 迎面本层真实立柱时正确触发避障与切向滑墙 (#130)", function()
    local cases = {
      {
        name = "l1_l2_center_support",
        botX = -5.0, botY = 3.59, botZ = 0.0,
        dropX = 8.0, dropY = 3.6, dropZ = 0.0,
        checkLod2Tangent = true,
        seed = 7201,
      },
      {
        name = "l2_throne_shaft",
        botX = -3.8, botY = 7.19, botZ = 0.0,
        dropX = 4.2, dropY = 7.2, dropZ = 0.0,
        checkLod2Tangent = false,
        seed = 7202,
      },
    }

    for _, c in ipairs(cases) do
      local now = 35.0
      local rng0 = Rng.new(c.seed)
      local bot0 = make_player({ userId = "__bot_pillar_" .. c.name .. "_0", health = 100 })
      local botSnap0 = make_snap(bot0, c.botX, c.botZ, c.botY)
      local world0 = make_world({
        snaps = { botSnap0 },
        worldDrops = {
          targetDrop = {
            id = "targetDrop",
            rewardKind = "upgrade",
            rewardId = "blade_level",
            x = c.dropX,
            y = c.dropY,
            z = c.dropZ,
            expireAt = now + 20.0,
          },
        },
      })
      local aiState0 = ArenaBotBrain.create_state(bot0.userId, "elite", "scavenger", rng0)
      local out0 = ArenaBotBrain.decide(botSnap0, aiState0, world0, now, 0, rng0)
      assert.are.equal(INTENT.LOOT_DROP, out0.intent, c.name .. " lod=0")
      assert.is_false(out0.stop, c.name .. " lod=0")
      assert.is_true(
        math.abs(out0.moveZ) >= 0.35 and out0.moveX < 0.85,
        string.format("%s lod=0 迎面本层立柱必须切向绕开: move=(%.3f, %.3f)", c.name, out0.moveX, out0.moveZ)
      )

      local rng2 = Rng.new(c.seed + 2)
      local bot2 = make_player({ userId = "__bot_pillar_" .. c.name .. "_2", health = 100 })
      local botSnap2 = make_snap(bot2, c.botX, c.botZ, c.botY)
      local world2 = make_world({ snaps = { botSnap2 } })
      local aiState2 = ArenaBotBrain.create_state(bot2.userId, "elite", "farmer", rng2)
      aiState2.roamX = c.dropX
      aiState2.roamY = c.dropY
      aiState2.roamZ = c.dropZ
      aiState2.roamExpireAt = now + 20.0
      local out2 = ArenaBotBrain.decide(botSnap2, aiState2, world2, now, 2, rng2)
      assert.are.equal(INTENT.ROAM, out2.intent, c.name .. " lod=2")
      if c.checkLod2Tangent then
        assert.is_false(out2.stop, c.name .. " lod=2")
        assert.is_true(
          math.abs(out2.moveZ) >= 0.35 and out2.moveX < 0.85,
          string.format("%s lod=2 迎面本层立柱必须切向绕开: move=(%.3f, %.3f)", c.name, out2.moveX, out2.moveZ)
        )
      else
        assert.is_true(
          out2.stop or out2.moveX < 0.85,
          string.format("%s lod=2 不得直撞本层立柱: stop=%s move=(%.3f, %.3f)", c.name, tostring(out2.stop), out2.moveX, out2.moveZ)
        )
      end
    end
  end)
end)
