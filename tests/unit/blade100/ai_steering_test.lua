-- ArenaBotBrain 运动合成单测（通过 create_state/decide 验证破冰切向轨道、避障、空气墙折返、刀阵排斥与防卡死脱困）
local Config = require("common.blade100.config")
local Stats = require("common.blade100.stats")
local Rng = require("server.blade100.domain.rng")
local SpatialGrid = require("server.blade100.domain.spatial_grid")
local AiConfig = require("server.blade100.domain.ai_config")
local ArenaBotBrain = require("server.blade100.domain.arena_bot_brain")

local INTENT = AiConfig.INTENT

local function make_player(opts)
  opts = opts or {}
  local perm = Stats.copy_stats(opts.permStats, Config.MAX_PERM_STEPS)
  local run = Stats.copy_stats(opts.runStats)
  local st = Stats.compute(perm, run, false)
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
    shieldEnd = opts.shieldEnd or 0.0,
    stunEnd = opts.stunEnd or 0.0,
    slowEnd = opts.slowEnd or 0.0,
    reforgeEnd = 0.0,
  }
end

local function make_snap(player, x, z, y)
  local rOut = Config.BODY_RADIUS + (player.stats and player.stats.bladeLength or Config.BASE_BLADE_LENGTH)
  return {
    userId = player.userId,
    player = player,
    x = x or 0.0,
    y = y or Config.SPAWN_DEFAULT_Y,
    z = z or 0.0,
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

    -- 冰块位于 +X 方向 2.6m（恰好位于理想擦刀半径 d_opt ≈ 2.55m 附近）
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
    -- 径向为 +X，切向为 ±Z：必须具有显著切向分量（|moveZ| >= 0.45），避免直冲冰心顶死静态刚体
    assert.is_true(math.abs(out.moveZ) >= 0.45)
  end)

  it("非目标冰块避障：前往 +X 掉落物途中右前方 < 3m 有非目标冰块阻挡时，移动向量向 -Z 明显绕开", function()
    local now = 15.0
    local rng = Rng.new(402)
    local bot = make_player({ userId = "__bot_obs", health = 100 })
    local botSnap = make_snap(bot, 0.0, 0.0)

    -- 目标高价值掉落物在正前方 +X 8m（使 scavenger 选中 LootOrb），右前方 (1.8, 0.6) 有非目标冰块阻挡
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

    assert.are.equal(INTENT.LOOT_ORB, out.intent)
    assert.is_false(out.stop)
    -- 冰块在 +Z 一侧阻挡，必须向 -Z 侧明显偏转绕开障碍
    assert.is_true(out.moveZ < -0.15)
  end)

  it("空气墙折返：处于 x = 195 靠近 +200 边界时，外向 +X 方向被压制并偏向场内", function()
    local now = 20.0
    local rng = Rng.new(403)
    local bot = make_player({ userId = "__bot_wall", health = 100 })
    local botSnap = make_snap(bot, 195.0, 0.0)

    -- 场景 A：Roam 处于 x = 195 必向场内折返 moveX < 0
    local worldRoam = make_world({ snaps = { botSnap } })
    local aiState = ArenaBotBrain.create_state("__bot_wall", "elite", "farmer", rng)
    local outRoam = ArenaBotBrain.decide(botSnap, aiState, worldRoam, now, 0, rng)
    assert.are.equal(INTENT.ROAM, outRoam.intent)
    assert.is_false(outRoam.stop)
    assert.is_true(outRoam.moveX < 0.0)

    -- 场景 B：即使外侧 (199, 0) 有掉落物诱饵，外向 +X 分量也被墙危险场彻底压制（不会直冲 +X 撞墙）
    local worldDrop = make_world({
      snaps = { botSnap },
      worldDrops = {
        dropEdge = { id = "dropEdge", x = 199.0, z = 0.0, expireAt = now + 20.0 },
      },
    })
    local aiState2 = ArenaBotBrain.create_state("__bot_wall2", "elite", "scavenger", Rng.new(403))
    local outDrop = ArenaBotBrain.decide(botSnap, aiState2, worldDrop, now, 0, Rng.new(403))
    assert.are.equal(INTENT.LOOT_ORB, outDrop.intent)
    assert.is_false(outDrop.stop)
    assert.is_true(outDrop.moveX < 0.15)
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

    -- t = 10.0s：初始正常朝向 +X
    local out0 = ArenaBotBrain.decide(botSnap, aiState, world, 10.0, 0, rng)
    assert.are.equal(INTENT.LOOT_ORB, out0.intent)
    local baseX, baseZ = out0.moveX, out0.moveZ
    assert.is_true(baseX > 0.85)
    assert.is_false(out0.wantJump)

    -- 位置始终卡在 (0, 0)，每隔 0.25s 步进一次，在 t = 11.0s~11.25s 触发第 1 次卡死偏转，第 2 次触发跳跃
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
end)
