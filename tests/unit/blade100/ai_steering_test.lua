local Config = require("common.kernel.api").Config
local SpatialTopology = require("common.kernel.api").SpatialTopology
local Stats = require("common.kernel.api").Stats
local Rng = require("server.core.api").Rng
local SpatialGrid = require("server.core.api").SpatialGrid
local AiConfig = require("server.ai_bots.ai_config")
local ArenaBotBrain = require("server.ai_bots.arena_bot_brain")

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
  it("FarmIce 破冰切向轨道（Orbit-to-Break）：在理想擦刀距离附近包含显著切向分量而不直冲冰心", function()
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
      -- 迎面墙体被压制且产生显著切向滑墙分量
      assert.is_true(math.abs(out.moveZ) >= 0.35, c.name .. " moveZ=" .. tostring(out.moveZ))
      assert.is_true(out.moveX < 0.85, c.name .. " moveX=" .. tostring(out.moveX))
    end
  end)

  it("立体通道偏好与高差冰块降权：优先同层与外环/十字干道冰块，且漫游航点偏向外环/干道不落障碍内", function()
    local now = 40.0
    local rng = Rng.new(7010)
    local bot = make_player({ userId = "__bot_vert_ice", health = 100 })
    local botSnap = make_snap(bot, 0.0, -35.0, 0.0)

    -- 高差 > 2.5m 的 L1 冰块更近，但同层 L0 冰块应被优先选择
    local highIce = { id = 901, kind = Config.ICE_KIND.NORMAL, x = 0.0, y = 3.6, z = -29.0, hp = 30, maxHp = 30, radius = Config.ICE_BLOCK_RADIUS }
    local sameLayerIce = { id = 902, kind = Config.ICE_KIND.NORMAL, x = 0.0, y = 0.0, z = -43.0, hp = 30, maxHp = 30, radius = Config.ICE_BLOCK_RADIUS }
    local world = make_world({
      snaps = { botSnap },
      iceBlocks = { highIce, sameLayerIce },
    })

    local aiState = ArenaBotBrain.create_state("__bot_vert_ice", "elite", "farmer", rng)
    local out = ArenaBotBrain.decide(botSnap, aiState, world, now, 0, rng)
    assert.are.equal(INTENT.FARM_ICE, out.intent)
    -- 朝向同层冰块 (-Z 方向) 而非死怼 L1 高台 (+Z 方向)
    assert.is_true(out.moveZ < -0.2, "expected moveZ < -0.2, got " .. tostring(out.moveZ))

    -- 漫游航点采样：覆盖外环发育带与 18m 十字主干道，且无航点落入静态障碍内部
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

  it("敌方刀阵危险排斥：0 刀残血遇 +X 强敌时触发 Flee 且移动向量远离强敌（moveX < -0.5）", function()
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

    -- 1. 前往 +X 近距离高价值掉落物途中，右前方 (5.0, 2.5) 存在开盾无敌弱敌：斥力危险场将向量明显推向 -Z 绕避或直接 Flee 远离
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
    -- 在 LootDrop 意图保持期内观察危险场对前往 +X 掉落物方向的偏转
    local stInvulBlk = ArenaBotBrain.create_state("__bot_steer_invul", "elite", "scavenger", Rng.new(406))
    stInvulBlk.currentIntent = INTENT.LOOT_DROP
    stInvulBlk.intentStartTime = now
    local outInvulBlk = ArenaBotBrain.decide(botScavSnap, stInvulBlk, worldInvulBlocker, now, 0, Rng.new(406))
    assert.is_false(outInvulBlk.stop)
    -- 无论是否触发紧急 Flee，绝不朝向 (5, 2.5) 撞上去，必须明显偏向 -Z 或远离 -X
    assert.is_true(outInvulBlk.moveZ < -0.25 or outInvulBlk.moveX < -0.25,
      "expected deflect/flee away from invul blocker, got move=(" .. tostring(outInvulBlk.moveX) .. "," .. tostring(outInvulBlk.moveZ) .. ")")

    -- 2. 同位置换为处于保护期的强敌：保护敌排除在危险场之外，直线朝 +X 掉落物前进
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

    -- 3. 自身开盾无敌追击 +X 强敌：跳过敌方危险场，正向逼近（moveX > 0.5）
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
        health = 100,
      })
      local target = make_player({
        userId = targetIsRedName and "red_target" or "normal_target",
        health = 100,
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
end)
