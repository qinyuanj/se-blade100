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
  it("命中缓冲跨拍复用表与记录对象且只保留本拍有效命中", function()
    local bodyState = BodyCombat.new_state()
    local _, sA = make_fighter("pA", 0.0, 40.0, 0.0)
    local pB, sB = make_fighter("pB", 2.0, 40.0, math.pi)
    local now1 = 100.0
    local _, _, hits1 = BodyCombat.step(bodyState, {
      count = 1, a = { sA }, b = { sB }, distSq = { 4.0 },
    }, now1, nil)
    assert.is_not_nil(hits1, "首次交锋应有命中记录")
    assert.is_true(#hits1 >= 1, "首次交锋至少一记有效扣血")
    local prevRecRefs = { [hits1[1]] = true }
    if hits1[2] then prevRecRefs[hits1[2]] = true end

    local now2 = now1 + Config.HIT_GUARD_DURATION + 0.1
    pB.stunEnd = now2 + 10.0
    pB.blades = { 0 }
    local _, _, hits2 = BodyCombat.step(bodyState, {
      count = 1, a = { sA }, b = { sB }, distSq = { 4.0 },
    }, now2, nil)
    assert.is_not_nil(hits2)
    assert.is_true(rawequal(hits1, hits2), "命中缓冲数组应跨拍复用同一表")
    assert.are.equal(1, #hits2, "对方眩晕后只剩单向命中，旧命中尾项必须清掉")
    assert.is_nil(hits2[2])
    assert.are.equal("pA", hits2[1].attackerId)
    assert.is_true(prevRecRefs[hits2[1]] == true, "槽位记录表也应复用")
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
