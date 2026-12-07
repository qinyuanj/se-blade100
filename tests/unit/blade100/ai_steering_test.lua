-- AI 12 方向 Context Steering 运动合成、破冰切向轨道、避障、空气墙折返与防卡死脱困离线单测
local Config = require("common.blade100.config")
local Stats = require("common.blade100.stats")
local Rng = require("common.blade100.rng")
local AiConfig = require("common.blade100.ai_config")
local AiPerception = require("common.blade100.ai_perception")
local AiSteering = require("common.blade100.ai_steering")
local AiBrain = require("common.blade100.ai_brain")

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

local function build_grid(items)
  local cells = {}
  local lens = {}
  local gridSize = Config.GRID_SIZE
  local maxIdx = gridSize - 1
  local half = Config.ARENA_HALF_EXTENT
  local invCell = 1.0 / Config.GRID_CELL_SIZE

  for i = 1, #(items or {}) do
    local item = items[i]
    local cx = math.floor((item.x + half) * invCell)
    local cz = math.floor((item.z + half) * invCell)
    if cx < 0 then cx = 0 elseif cx > maxIdx then cx = maxIdx end
    if cz < 0 then cz = 0 elseif cz > maxIdx then cz = maxIdx end
    local key = cx * gridSize + cz
    local bucket = cells[key]
    if not bucket then
      bucket = {}
      cells[key] = bucket
    end
    local nextLen = (lens[key] or 0) + 1
    lens[key] = nextLen
    bucket[nextLen] = item
  end

  return { cells = cells, lens = lens }
end

describe("blade100 AI 12-direction context steering (AiSteering)", function()
  it("FarmIce 破冰切向轨道（Orbit-to-Break）：在理想擦刀距离附近包含显著切向分量而不直冲冰心", function()
    local now = 10.0
    local rng = Rng.new(401)
    local tier = AiConfig.get_tier("elite")
    local bot = make_player({ userId = "__bot_orbit", health = 100 })
    local botSnap = make_snap(bot, 0.0, 0.0)

    -- 冰块位于 +X 方向 2.6m（恰好位于理想擦刀半径 d_opt ≈ 2.55m 附近）
    local ice = { id = 101, kind = Config.ICE_KIND.NORMAL, x = 2.6, z = 0.0, hp = 30, maxHp = 30, radius = Config.ICE_BLOCK_RADIUS }
    local world = {
      playerGrid = build_grid({ botSnap }),
      iceGrid = build_grid({ ice }),
      soulOrbs = {},
    }

    local aiState = AiBrain.create_state("__bot_orbit", "elite", "farmer", rng)
    local pBuf = AiPerception.new_buffer()
    AiPerception.perceive(botSnap, aiState, world, now, 0, pBuf)

    local steerBuf = AiSteering.new_buffer()
    local outMove = {}
    AiSteering.compute_move_vector(bot, INTENT.FARM_ICE, pBuf, aiState, tier, 0, rng, now, steerBuf, outMove)

    assert.is_false(outMove.stop)
    local mag = math.sqrt(outMove.moveX * outMove.moveX + outMove.moveZ * outMove.moveZ)
    assert.is_near(1.0, mag, 1e-4)
    -- 径向为 +X，切向为 ±Z：必须具有显著切向分量（|moveZ| >= 0.45），避免直冲冰心顶死静态刚体
    assert.is_true(math.abs(outMove.moveZ) >= 0.45)
  end)

  it("非目标冰块避障：前方 < 3m 有非目标冰块时，Steering 向量明显绕开障碍方向", function()
    local now = 15.0
    local rng = Rng.new(402)
    local tier = AiConfig.get_tier("elite")
    local bot = make_player({ userId = "__bot_obs", health = 100 })
    local botSnap = make_snap(bot, 0.0, 0.0)

    -- 目标灵魂球在正前方 +X 15m，右前方 (1.8, 0.6) 处（距离 ~1.9m < 3m）有一个非目标静态冰块阻挡
    local blockerIce = { id = 201, kind = Config.ICE_KIND.NORMAL, x = 1.8, z = 0.6, hp = 30, maxHp = 30, radius = Config.ICE_BLOCK_RADIUS }
    local worldBlocked = {
      playerGrid = build_grid({ botSnap }),
      iceGrid = build_grid({ blockerIce }),
      soulOrbs = {
        orb1 = { id = "orb1", x = 15.0, z = 0.0, expireAt = now + 20.0 },
      },
    }

    local aiState = AiBrain.create_state("__bot_obs", "elite", "scavenger", rng)
    local pBuf = AiPerception.new_buffer()
    AiPerception.perceive(botSnap, aiState, worldBlocked, now, 0, pBuf)
    assert.is_true(pBuf.nearObstacleCount >= 1)

    local steerBuf = AiSteering.new_buffer()
    local outMove = {}
    AiSteering.compute_move_vector(bot, INTENT.LOOT_ORB, pBuf, aiState, tier, 0, rng, now, steerBuf, outMove)

    assert.is_false(outMove.stop)
    -- 冰块在 +Z 一侧阻挡，必须向 -Z 侧明显偏转绕开障碍
    assert.is_true(outMove.moveZ < -0.15)
  end)

  it("空气墙折返：处于 x = 195 靠近 +200 边界时，外向 +X 方向被压制并偏向场内（moveX < 0）", function()
    local now = 20.0
    local rng = Rng.new(403)
    local tier = AiConfig.get_tier("elite")
    local bot = make_player({ userId = "__bot_wall", health = 100 })
    local botSnap = make_snap(bot, 195.0, 0.0)

    -- 空气墙测试：场景 A（Roam 处于 x = 195）必向场内折返 moveX < 0
    local worldRoam = {
      playerGrid = build_grid({ botSnap }),
      iceGrid = build_grid({}),
      soulOrbs = {},
    }
    local aiState = AiBrain.create_state("__bot_wall", "elite", "farmer", rng)
    local pBuf = AiPerception.new_buffer()
    AiPerception.perceive(botSnap, aiState, worldRoam, now, 0, pBuf)

    local steerBuf = AiSteering.new_buffer()
    local outMove = {}
    AiSteering.compute_move_vector(bot, INTENT.ROAM, pBuf, aiState, tier, 0, rng, now, steerBuf, outMove)
    assert.is_false(outMove.stop)
    assert.is_true(outMove.moveX < 0.0)

    -- 场景 B：即使外侧 (199, 0) 有灵魂球诱饵，外向 +X 分量也被墙危险场彻底压制（不会直冲 +X 撞墙）
    local worldOrb = {
      playerGrid = build_grid({ botSnap }),
      iceGrid = build_grid({}),
      soulOrbs = {
        orbEdge = { id = "orbEdge", x = 199.0, z = 0.0, expireAt = now + 20.0 },
      },
    }
    AiPerception.perceive(botSnap, aiState, worldOrb, now, 0, pBuf)
    AiSteering.compute_move_vector(bot, INTENT.LOOT_ORB, pBuf, aiState, tier, 0, rng, now, steerBuf, outMove)
    assert.is_false(outMove.stop)
    assert.is_true(outMove.moveX < 0.15)
  end)

  it("敌方刀阵危险排斥：Flee 靠近强敌刀阵外径时，移动向量远离强敌方向", function()
    local now = 25.0
    local rng = Rng.new(404)
    local tier = AiConfig.get_tier("elite")
    local bot = make_player({ userId = "__bot_flee", health = 40, blades = { 0, 0, 0 } })
    local strongEnemy = make_player({
      userId = "p_strong",
      runStats = { lv = 5, cnt = 3, len = 2 },
      health = 100,
    })

    local botSnap = make_snap(bot, 0.0, 0.0)
    -- 强敌在正东 (+X) 6m 处
    local enemySnap = make_snap(strongEnemy, 6.0, 0.0)
    local world = {
      playerGrid = build_grid({ botSnap, enemySnap }),
      iceGrid = build_grid({}),
      soulOrbs = {},
    }

    local aiState = AiBrain.create_state("__bot_flee", "elite", "farmer", rng)
    local pBuf = AiPerception.new_buffer()
    AiPerception.perceive(botSnap, aiState, world, now, 0, pBuf)

    local steerBuf = AiSteering.new_buffer()
    local outMove = {}
    AiSteering.compute_move_vector(bot, INTENT.FLEE, pBuf, aiState, tier, 0, rng, now, steerBuf, outMove)

    assert.is_false(outMove.stop)
    -- 强敌在 +X，逃生合成向量必须远离强敌（moveX < -0.5）
    assert.is_true(outMove.moveX < -0.5)
  end)

  it("防卡死脱困（Anti-Stuck）：非眩晕持续移动 1.0s 原地不动触发偏转脱困，连续第 2 次卡死触发 wantJump = true", function()
    local rng = Rng.new(405)
    local tier = AiConfig.get_tier("elite")
    local bot = make_player({ userId = "__bot_stuck", health = 100 })
    local botSnap = make_snap(bot, 0.0, 0.0)

    -- 设定一个明确在 +X 方向 20m 的灵魂球作为稳定目标
    local world = {
      playerGrid = build_grid({ botSnap }),
      iceGrid = build_grid({}),
      soulOrbs = {
        orbFar = { id = "orbFar", x = 20.0, z = 0.0, expireAt = 100.0 },
      },
    }

    local aiState = AiBrain.create_state("__bot_stuck", "elite", "scavenger", rng)
    local pBuf = AiPerception.new_buffer()
    local steerBuf = AiSteering.new_buffer()
    local outMove = {}

    -- t = 10.0s：初始正常朝向 +X
    AiPerception.perceive(botSnap, aiState, world, 10.0, 0, pBuf)
    AiSteering.compute_move_vector(bot, INTENT.LOOT_ORB, pBuf, aiState, tier, 0, rng, 10.0, steerBuf, outMove)
    local baseX, baseZ = outMove.moveX, outMove.moveZ
    assert.is_true(baseX > 0.85)
    assert.is_false(outMove.wantJump)

    -- 位置始终卡在 (0, 0)，每隔 0.25s 步进一次，在 t = 11.0s~11.25s 触发第 1 次卡死偏转脱困
    local sawEscapeDeflection = false
    local sawSecondStuckJump = false
    for step = 1, 12 do
      local t = 10.0 + step * 0.25
      AiPerception.perceive(botSnap, aiState, world, t, 0, pBuf)
      AiSteering.compute_move_vector(bot, INTENT.LOOT_ORB, pBuf, aiState, tier, 0, rng, t, steerBuf, outMove)
      local dot = outMove.moveX * baseX + outMove.moveZ * baseZ
      if t >= 11.0 and dot < 0.5 then
        sawEscapeDeflection = true
      end
      if outMove.wantJump then
        sawSecondStuckJump = true
      end
    end

    assert.is_true(sawEscapeDeflection)
    assert.is_true(sawSecondStuckJump)
  end)
end)
