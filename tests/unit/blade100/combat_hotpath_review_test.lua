local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local BodyCombat = require("server.combat_arena.body_combat")
local Tutorial = require("server.app.tutorial")
local Runtime = require("server.app.api").Runtime
local FakeHost = require("tests.support.fake_host")
local VisualsPort = require("client.world_fx.visuals_port").VisualsPort
  or require("client.world_fx.visuals_port")

local function make_fighter(uid, x, z, thetaPrev)
  local player = {
    userId = uid,
    state = Config.PLAYER_STATE.ALIVE,
    health = 1000,
    protectedEnd = 0.0,
    invulnerableEnd = 0.0,
    stunEnd = 0.0,
    blades = { 500 },
    stats = {
      bladeCount = 1,
      bladeMaxDur = 10,
      maxHealth = 1000,
      bodyRadius = Config.BODY_RADIUS,
    },
  }
  local snap = {
    userId = uid,
    player = player,
    x = x,
    y = 4.0,
    z = z,
    thetaPrev = thetaPrev,
    dTheta = 0.2,
    rIn = 0.5,
    rOut = 2.8,
  }
  return player, snap
end

describe("评审修复 战斗结算与客户端热路径分配", function()
  it("默认 BodyCombat.step 返回独立结果不别名且池项结算后释放快照引用", function()
    local bodyState = BodyCombat.new_state()
    local _, sA = make_fighter("pA", 0.0, 40.0, 0.0)
    local pB, sB = make_fighter("pB", 2.0, 40.0, math.pi)
    local now1 = 100.0
    local _, _, hits1 = BodyCombat.step(bodyState, {
      count = 1, a = { sA }, b = { sB }, distSq = { 4.0 },
    }, now1, nil)
    assert.is_not_nil(hits1, "首次交锋应有命中记录")
    assert.is_true(#hits1 >= 1, "首次交锋至少一记有效扣血")
    local firstAttacker = hits1[1].attackerId
    local firstCount = #hits1
    local pendingPool = bodyState._pendingPool
    assert.is_not_nil(pendingPool, "pendingPool 应保存在 bodyState 上复用")
    local snapPoolCount = #pendingPool
    assert.is_true(snapPoolCount > 0, "pendingPool 应保留池对象")
    for i = 1, snapPoolCount do
      local entry = pendingPool[i]
      assert.is_nil(entry.atkSnap, "结算消费后池项不得继续持有 atkSnap")
      assert.is_nil(entry.defSnap, "结算消费后池项不得继续持有 defSnap")
    end
    assert.is_nil(bodyState._damageHits, "bodyState 不得长期持有上次公开 damageHits 内部缓冲")

    local now2 = now1 + Config.HIT_GUARD_DURATION + 0.1
    pB.stunEnd = now2 + 10.0
    pB.blades = { 0 }
    local _, _, hits2 = BodyCombat.step(bodyState, {
      count = 1, a = { sA }, b = { sB }, distSq = { 4.0 },
    }, now2, nil)
    assert.is_not_nil(hits2)
    assert.is_false(rawequal(hits1, hits2), "未传外部缓冲时两次公开结果不得返回同一内部表")
    assert.is_false(rawequal(hits1[1], hits2[1]), "未传外部缓冲时两次公开 hit 记录不得复用同一内部对象")
    assert.are.equal(firstAttacker, hits1[1].attackerId, "第二次结算不得改写第一次结果内容")
    assert.are.equal(firstCount, #hits1, "第二次结算不得截断第一次结果长度")
  end)

  it("传入调用方 damageHitsOut 缓冲时复用外部槽位对象并以 n 标记有效长度", function()
    local bodyState = BodyCombat.new_state()
    local _, sA = make_fighter("pA", 0.0, 40.0, 0.0)
    local pB, sB = make_fighter("pB", 2.0, 40.0, math.pi)
    local callerBuf = {}
    local now1 = 100.0
    local _, _, hits1, count1 = BodyCombat.step(bodyState, {
      count = 1, a = { sA }, b = { sB }, distSq = { 4.0 },
    }, now1, nil, callerBuf)
    assert.is_true(rawequal(callerBuf, hits1), "传入外部缓冲时返回值应直接是该缓冲")
    assert.is_true(count1 >= 1)
    assert.are.equal(count1, callerBuf.n)
    assert.is_true(#callerBuf >= 1)
    local slotOne = callerBuf[1]

    local now2 = now1 + Config.HIT_GUARD_DURATION + 0.1
    pB.stunEnd = now2 + 10.0
    pB.blades = { 0 }
    local _, _, hits2, count2 = BodyCombat.step(bodyState, {
      count = 1, a = { sA }, b = { sB }, distSq = { 4.0 },
    }, now2, nil, callerBuf)
    assert.is_true(rawequal(callerBuf, hits2), "同一外部缓冲跨拍复用时返回同一表是调用方显式契约")
    assert.are.equal(1, count2)
    assert.are.equal(1, hits2.n, "对方眩晕后只剩单向命中，有效长度由 n 标记")
    assert.is_true(rawequal(slotOne, hits2[1]), "复用外部数组自身槽位记录对象")
    assert.are.equal("pA", hits2[1].attackerId)

    local _, _, hits3, count3 = BodyCombat.step(bodyState, {
      count = 0, a = {}, b = {}, distSq = {},
    }, now2 + 1, nil, callerBuf)
    assert.are.equal(0, count3)
    assert.are.equal(0, hits3.n, "空拍有效长度清零且保留槽位容量")
    assert.is_true(rawequal(slotOne, callerBuf[1]))
    assert.is_nil(bodyState._hitRecPool, "外部数组路径不使用内部 _hitRecPool")
  end)

  it("先后传入两份不同外部 damageHits 数组时槽位对象不共享且首次结果不被改写", function()
    local bodyState = BodyCombat.new_state()
    local _, sA = make_fighter("pA", 0.0, 40.0, 0.0)
    local _, sB = make_fighter("pB", 2.0, 40.0, math.pi)
    local _, sC = make_fighter("pC", 20.0, 40.0, 0.0)
    local _, sD = make_fighter("pD", 22.0, 40.0, math.pi)
    local out1, out2 = {}, {}
    local now1 = 100.0

    local _, _, r1, n1 = BodyCombat.step(bodyState, {
      count = 1, a = { sA }, b = { sB }, distSq = { 4.0 },
    }, now1, nil, out1)
    assert.is_true(rawequal(out1, r1))
    assert.is_true(n1 >= 1)
    assert.are.equal(n1, out1.n)
    local rec1 = out1[1]
    local attacker1, victim1, damage1 = rec1.attackerId, rec1.victimId, rec1.damage

    local now2 = now1 + Config.HIT_GUARD_DURATION + 0.1
    local _, _, r2, n2 = BodyCombat.step(bodyState, {
      count = 1, a = { sC }, b = { sD }, distSq = { 4.0 },
    }, now2, nil, out2)
    assert.is_true(rawequal(out2, r2))
    assert.is_true(n2 >= 1)
    assert.is_false(rawequal(out2[1], out1[1]), "不同外部数组绝不共享记录对象")
    assert.is_true(out2[1].attackerId == "pC" or out2[1].attackerId == "pD")

    assert.are.equal(n1, out1.n)
    assert.is_true(rawequal(rec1, out1[1]))
    assert.are.equal(attacker1, out1[1].attackerId)
    assert.are.equal(victim1, out1[1].victimId)
    assert.are.equal(damage1, out1[1].damage)
  end)

  it("拾取预筛排除 AI 与已结束教学者，保留活跃教学与重学", function()
    assert.is_function(Tutorial.needs_drop_pickup, "应提供拾取预筛入口")
    local drop = { id = 1, tutorialOwnerId = nil }
    local activeTut = { status = "active", step = "pickup" }
    assert.is_false(Tutorial.needs_drop_pickup({ userId = "b1", isBot = true, tutorial = activeTut }, drop))
    assert.is_false(Tutorial.needs_drop_pickup({ userId = "d1", isDummy = true, tutorial = activeTut }, drop))
    assert.is_false(Tutorial.needs_drop_pickup({ userId = "pDone", tutorial = { status = "completed", step = "done" } }, drop))
    assert.is_false(Tutorial.needs_drop_pickup({
      userId = "pCap",
      tutorial = { status = "active", step = "pickup", rewardClaimed = true, guaranteeEnded = true },
    }, drop))
    assert.is_true(Tutorial.needs_drop_pickup({ userId = "p1", tutorial = activeTut }, drop))
    assert.is_true(Tutorial.needs_drop_pickup({
      userId = "pRe",
      tutorial = { status = "skipped", step = "move" },
      _tutorialRelearn = { active = true, step = "pickup" },
    }, drop))
  end)

  it("AI 蛋仔真实拾取掉落仍生效且不进入拾取教学回调", function()
    local host = FakeHost.new({ start_time = 100.0, seed = 7711 })
    local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 5 })
    local drop = rt.arena:spawn_drop({
      source = "ice",
      rewardKind = "upgrade",
      rewardId = "blade_level",
      rewardType = Config.UPGRADE_TYPE.BLADE_LEVEL,
      x = 60.0,
      y = Config.SPAWN_DEFAULT_Y,
      z = 60.0,
      pickupLockSec = 0.0,
      ttlSec = 30.0,
    }, host.ports.clock.now())
    assert.is_not_nil(drop)
    local dropId = drop.id
    assert.is_not_nil(dropId)
    local botSnap = rt:spawn_bot({ tier = "standard", archetype = "brawler", x = drop.x, z = drop.z })
    assert.is_not_nil(botSnap)
    local botId = botSnap.userId
    host:set_player_position(botId, drop.x, Config.SPAWN_DEFAULT_Y, drop.z)

    local origOnDrop = Tutorial.on_drop_pickup
    local tutorialCalls = 0
    Tutorial.on_drop_pickup = function(...)
      tutorialCalls = tutorialCalls + 1
      return origOnDrop(...)
    end
    local ok, err = pcall(function()
      host:tick_frames(rt, 5, Config.FIXED_DT)
    end)
    Tutorial.on_drop_pickup = origOnDrop
    assert.is_true(ok, tostring(err))
    assert.is_true(tutorialCalls == 0, "AI 拾取不应分配教学参数表并调用拾取教学入口，实际 " .. tostring(tutorialCalls))
    assert.is_nil(host:get_world_drops()[dropId], "掉落应已被 AI 正常拾取")
    rt:on_close()
  end)

  it("受击血条缺少 Color.New 时跳过创建且不传普通颜色表", function()
    local function build_port(withColor)
      local createdImgs = {}
      local colorCalls = { count = 0 }
      local env = {
        Color = withColor and {
          New = function(r, g, b, a)
            colorCalls.count = colorCalls.count + 1
            return { colorObj = true, r = r, g = g, b = b, a = a }
          end,
        } or nil,
      }
      local rootNode = { children = {} }
      local ctx = {
        env = env,
        World = {
          CreateUnit = function(_, unitType, props)
            if unitType == "EUIImage" then
              createdImgs[#createdImgs + 1] = { unitType = unitType, props = props }
              return { Color = props.Color, Size = props.Size, Visible = true, Opacity = props.Opacity }
            end
            return {}
          end,
        },
        SceneGui = {
          CreateSceneNodeAttachUnit = function()
            return rootNode
          end,
        },
        vec2New = function(x, y) return { x = x, y = y } end,
        vec3New = function(x, y, z) return { x = x, y = y, z = z } end,
      }
      local targetUnit = {}
      local worldBridge = { get_target_unit = function() return targetUnit end }
      local visuals = VisualsPort.create(ctx, worldBridge)
      return visuals, createdImgs, colorCalls
    end

    local noColorPort, noColorImgs = build_port(false)
    assert.is_false(noColorPort.sync_damaged_bar("p1", 0.8, 1.0))
    assert.are.equal(0, #noColorImgs, "缺少 Color.New 时不得用普通表兜底创建 EUIImage")

    local withColorPort, withColorImgs, colorCalls = build_port(true)
    assert.is_true(withColorPort.sync_damaged_bar("p1", 0.8, 1.0))
    assert.are.equal(2, #withColorImgs)
    local callsAfterCreate = colorCalls.count
    assert.is_true(callsAfterCreate >= 2)
    assert.is_true(withColorPort.sync_damaged_bar("p1", 0.5, 0.9))
    assert.are.equal(callsAfterCreate, colorCalls.count, "已有血条更新比例与透明度不应再调用颜色构造")
    for _, img in ipairs(withColorImgs) do
      assert.is_true(img.props.Color.colorObj == true)
    end
  end)
end)
