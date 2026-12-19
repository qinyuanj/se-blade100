local ClientInit = require("client.app.api").Bootstrap
local VisualAssets = require("client.ui_kit.api").VisualAssets
local UiLayout = require("client.ui_kit.api").UiLayout
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives
local RelayoutEnv = require("tests.support.relayout_test_env")
local Config = require("common.kernel.api").Config

local FCT_HEAD_OFFSET_Y = VisualAssets.COMBAT_JUICE.FCT_TARGET_HEAD_OFFSET_Y

local function make_projection_env(opts)
  opts = opts or {}
  local sw = opts.sw or 2402
  local sh = opts.sh or 1080
  local vpW = opts.vpW or 1254
  local vpH = opts.vpH or 564
  local fx = RelayoutEnv.make_relayout_env({ sw = sw, sh = sh, camW = vpW, camH = vpH })
  local state = { sx = 600.0, sy = 200.0, depth = 15.0, calls = 0, lastX = nil, lastY = nil, lastZ = nil }
  local camera = fx.env.game:GetService("CameraService")
  camera.WorldToScreenPoint = function(_, point)
    state.calls = state.calls + 1
    state.lastX, state.lastY, state.lastZ = point.x, point.y, point.z
    return { x = state.sx, y = state.sy, z = state.depth }, true
  end
  local userInputService = fx.env.game:GetService("UserInputService")
  userInputService.ConvertScreenToUIPosition = function(_, screenPos)
    return {
      x = screenPos.x * (sw / vpW),
      y = (vpH - screenPos.y) * (sh / vpH),
    }
  end
  return { fx = fx, state = state, sw = sw, sh = sh, vpW = vpW, vpH = vpH }
end

local function install_resolution_counters(fx)
  local em = fx.env.game:GetService("Players").LocalPlayer.PlayerGui.EuiManager
  local origGetDeviceResolution = em.GetDeviceResolution
  local counts = { deviceResolution = 0, viewportSize = 0 }
  em.GetDeviceResolution = function()
    counts.deviceResolution = counts.deviceResolution + 1
    return origGetDeviceResolution()
  end
  local camera = fx.env.game:GetService("CameraService")
  local viewportValue = camera.ViewportSize
  camera.ViewportSize = nil
  setmetatable(camera, {
    __index = function(_, key)
      if key == "ViewportSize" then
        counts.viewportSize = counts.viewportSize + 1
        return viewportValue
      end
    end,
  })
  return counts
end

describe("Issue #185 客户端引导投影透传：本地刀阵命中敌人伤害飘字锚定世界坐标", function()
  after_each(function()
    pcall(ClientInit.Destroy)
  end)

  it("引导装配经 HUD 视图与反馈区把共享投影能力送到 CombatJuice2D，本地玩家命中敌人飘字落在真实世界坐标投影", function()
    local e = make_projection_env()
    local rt = ClientInit.Init({ env = e.fx.env })
    local hudView = rt.views.hud
    assert.is_not_nil(hudView)

    hudView:PushFxEvent({
      type = "player_hit", attackerId = "p1", victimId = "e2",
      damage = 24, maxHealth = 500, x = 30.0, y = 4.0, z = -12.0,
    }, "p1", 10.0)

    local node = e.fx.byName.label_fct_1
    assert.is_true(node.Visible)
    assert.are.equal("-24", node.Text)
    assert.are.equal(1, e.state.calls)
    assert.are.equal(30.0, e.state.lastX)
    assert.is_near(4.0 + FCT_HEAD_OFFSET_Y, e.state.lastY, 1e-9)
    assert.are.equal(-12.0, e.state.lastZ)
    assert.is_near(600.0 * (e.sw / e.vpW), node.Position.x, 1e-3)
    assert.is_near((e.vpH - 200.0) * (e.sh / e.vpH), node.Position.y, 1e-3)

    -- 镜头移动后按下一帧重新投影到新的 UI 画布坐标
    e.state.sx = 500.0
    e.state.sy = 100.0
    e.fx.frameSignal:Fire()
    assert.are.equal(2, e.state.calls)
    assert.is_near(500.0 * (e.sw / e.vpW), node.Position.x, 1e-3)
    assert.is_near((e.vpH - 100.0) * (e.sh / e.vpH), node.Position.y, 1e-3)
  end)

  it("测试支撑适配器未配置投影函数（空实现）时回退原屏幕坐标；注入假投影函数后走投影", function()
    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local fx = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080 })
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 10.0,
      local_user_id = "p1",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      local_char_attrs = { B_State = 1, B_Mask = 15 },
    })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false, clientHost = adapter, fxHost = adapter })
    local hudView = renderer.views.hud
    assert.is_not_nil(hudView)

    hudView:PushFxEvent({
      type = "player_hit", attackerId = "p1", victimId = "e2",
      damage = 12, maxHealth = 500, x = 30.0, y = 4.0, z = -12.0,
    }, "p1", 10.0)
    local node = fx.byName.label_fct_1
    assert.is_true(node.Visible)
    assert.is_near(960.0, node.Position.x, 1e-6)
    assert.is_near(1080.0 * 0.58, node.Position.y, 1e-6)

    adapter:set_project_world_to_ui_fn(function(x, y, _z)
      return 111.0 + x, 222.0 + y, 3.0, true
    end)
    hudView:PushFxEvent({
      type = "player_hit", attackerId = "p1", victimId = "e2",
      damage = 12, maxHealth = 500, x = 30.0, y = 4.0, z = -12.0,
    }, "p1", 10.1)
    local projectedNode = fx.byName.label_fct_2
    assert.is_true(projectedNode.Visible)
    assert.is_near(111.0 + 30.0 - 54.0, projectedNode.Position.x, 1e-6)
    assert.is_near(222.0 + 4.0 + FCT_HEAD_OFFSET_Y + 14.0, projectedNode.Position.y, 1e-6)
    adapter.destroy()
  end)
end)

describe("Issue #187 客户端引导投影边界：失效隐藏、锚点冻结与混战过滤", function()
  after_each(function()
    pcall(ClientInit.Destroy)
  end)

  it("镜头深度转负或投影无效时飘字立即隐藏，回到可见视野后按当前进度恢复淡出", function()
    local e = make_projection_env()
    local rt = ClientInit.Init({ env = e.fx.env })
    local hudView = rt.views.hud
    hudView:PushFxEvent({
      type = "player_hit", attackerId = "p1", victimId = "e2",
      damage = 24, maxHealth = 500, x = 30.0, y = 4.0, z = -12.0,
    }, "p1", 10.0)
    local node = e.fx.byName.label_fct_1
    assert.is_true(node.Visible)
    local visibleY = node.Position.y

    e.state.depth = -5.0
    e.fx.frameSignal:Fire()
    assert.is_false(node.Visible)

    e.state.depth = 15.0
    e.fx.set_time(10.3)
    e.fx.frameSignal:Fire()
    assert.is_true(node.Visible)
    assert.is_true(node.Position.y > visibleY, "恢复后按当前进度继续上浮")
    assert.is_near(1.0, node.Opacity, 1e-6)

    e.state.depth = 0 / 0
    e.fx.frameSignal:Fire()
    assert.is_false(node.Visible)

    e.state.depth = 15.0
    e.fx.set_time(10.7)
    e.fx.frameSignal:Fire()
    assert.is_true(node.Visible)
    local p = (10.7 - 10.0) / 0.75
    assert.is_near(1.0 - (p - 0.6) / 0.4, node.Opacity, 1e-3)

    e.fx.set_time(10.9)
    e.fx.frameSignal:Fire()
    assert.is_false(node.Visible)
  end)

  it("同时命中多名敌人各在自己的投影位置；10 槽满时复用最旧槽且不新建节点", function()
    local e = make_projection_env({ sw = 1920, sh = 1080, vpW = 1920, vpH = 1080 })
    local rt = ClientInit.Init({ env = e.fx.env })
    local hudView = rt.views.hud
    local camera = e.fx.env.game:GetService("CameraService")
    camera.WorldToScreenPoint = function(_, point)
      return { x = point.x * 10.0, y = point.y * 10.0, z = 15.0 }, true
    end
    local userInputService = e.fx.env.game:GetService("UserInputService")
    userInputService.ConvertScreenToUIPosition = function(_, sp)
      return { x = sp.x, y = sp.y }
    end
    local baselineCreate = e.fx.get_create_count()

    local targets = {
      { id = "e2", x = 10.0, y = 2.0, dmg = 10 },
      { id = "e3", x = 20.0, y = 3.0, dmg = 20 },
      { id = "e4", x = 30.0, y = 4.0, dmg = 30 },
    }
    for i = 1, #targets do
      local tg = targets[i]
      hudView:PushFxEvent({
        type = "player_hit", attackerId = "p1", victimId = tg.id,
        damage = tg.dmg, maxHealth = 500, x = tg.x, y = tg.y, z = -5.0,
      }, "p1", 10.0)
    end
    assert.is_true(e.fx.byName.label_fct_1.Visible)
    assert.is_near(100.0, e.fx.byName.label_fct_1.Position.x, 1e-3)
    assert.is_near((2.0 + FCT_HEAD_OFFSET_Y) * 10.0, e.fx.byName.label_fct_1.Position.y, 1e-3)
    assert.is_near(200.0 - 54.0, e.fx.byName.label_fct_2.Position.x, 1e-3)
    assert.is_near((3.0 + FCT_HEAD_OFFSET_Y) * 10.0 + 14.0, e.fx.byName.label_fct_2.Position.y, 1e-3)
    assert.is_near(300.0 + 54.0, e.fx.byName.label_fct_3.Position.x, 1e-3)
    assert.are.equal("-10", e.fx.byName.label_fct_1.Text)
    assert.are.equal("-20", e.fx.byName.label_fct_2.Text)
    assert.are.equal("-30", e.fx.byName.label_fct_3.Text)

    for i = 4, 10 do
      hudView:PushFxEvent({
        type = "player_hit", attackerId = "p1", victimId = "e" .. i,
        damage = 10, maxHealth = 500, x = i * 10.0, y = 2.0, z = -5.0,
      }, "p1", 10.0)
    end
    hudView:PushFxEvent({
      type = "player_hit", attackerId = "p1", victimId = "e11",
      damage = 60, maxHealth = 500, x = 50.0, y = 4.0, z = -5.0,
    }, "p1", 10.2)
    assert.are.equal("-60!", e.fx.byName.label_fct_1.Text)
    assert.are.equal(32, e.fx.byName.label_fct_1.FontSize)
    assert.is_near(500.0, e.fx.byName.label_fct_1.Position.x, 1e-3)
    assert.is_near((4.0 + FCT_HEAD_OFFSET_Y) * 10.0, e.fx.byName.label_fct_1.Position.y, 1e-3)
    assert.are.equal(baselineCreate, e.fx.get_create_count())
  end)

  it("命中后目标移动、前扑或阵亡不改变世界锚点，帧更新不查询受击单位位置", function()
    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local fx = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080 })
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 10.0,
      local_user_id = "p1",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      local_char_attrs = { B_State = 1, B_Mask = 15 },
    })
    local seen = {}
    adapter:set_project_world_to_ui_fn(function(x, y, z)
      seen[#seen + 1] = { x = x, y = y, z = z }
      return 30.0 + x, 40.0 + y, 5.0, true
    end)
    local rt = ClientInit.start({ env = fx.env, isStudio = false, clientHost = adapter, fxHost = adapter })
    local hudView = rt.views.hud
    local getPlayerPosCalls = 0
    local origGetPlayerPosition = adapter.world.get_player_position
    adapter.world.get_player_position = function(...)
      getPlayerPosCalls = getPlayerPosCalls + 1
      return origGetPlayerPosition(...)
    end

    hudView:PushFxEvent({
      type = "player_hit", attackerId = "p1", victimId = "e2",
      damage = 24, maxHealth = 500, x = 30.0, y = 4.0, z = -12.0,
    }, "p1", 10.0)
    local node = fx.byName.label_fct_1
    assert.is_true(node.Visible)
    assert.are.equal(1, #seen)

    adapter:set_player_position("e2", 500.0, 9.0, 500.0)
    adapter:set_snapshots({ { userId = "e2", x = 500.0, y = 9.0, z = 500.0, attrs = { B_State = 2 } } })
    hudView:PushFxEvent({ type = "player_kill", killerId = "p1", victimId = "e2", isMutualKill = false }, "p1", 10.05)
    for i = 1, 3 do
      fx.set_time(10.0 + i * 0.1)
      fx.frameSignal:Fire()
    end
    assert.are.equal(0, getPlayerPosCalls)
    assert.are.equal(4, #seen)
    for i = 1, #seen do
      assert.are.equal(30.0, seen[i].x)
      assert.is_near(4.0 + FCT_HEAD_OFFSET_Y, seen[i].y, 1e-9)
      assert.are.equal(-12.0, seen[i].z)
    end
    assert.is_true(node.Visible)
    adapter.destroy()
  end)

  it("房间内其他玩家互砍的命中事件不生成飘字也不调用投影", function()
    local e = make_projection_env()
    ClientInit.Init({ env = e.fx.env })
    e.fx.fxSignal:Fire({ events = { {
      type = "player_hit", attackerId = "p2", victimId = "p3",
      damage = 12, maxHealth = 100, serverTime = 10.0, x = 30.0, y = 4.0, z = -12.0,
    } } })
    assert.is_false(e.fx.byName.label_fct_1.Visible)
    assert.are.equal(0, e.state.calls)
  end)

  it("来源压制的本地命中事件不生成多余飘字", function()
    local e = make_projection_env()
    ClientInit.Init({ env = e.fx.env })
    e.fx.fxSignal:Fire({ events = { {
      type = "player_hit", attackerId = "p1", attackerLifeId = 5, victimId = "e2",
      damage = 12, maxHealth = 100, serverTime = 10.0, x = 30.0, y = 4.0, z = -12.0,
    } } })
    assert.is_true(e.fx.byName.label_fct_1.Visible)
    local callsAfterFirst = e.state.calls
    e.fx.fxSignal:Fire({ events = { {
      type = "player_hit", attackerId = "p1", attackerLifeId = 3, victimId = "e3",
      damage = 12, maxHealth = 100, serverTime = 10.0, x = 40.0, y = 4.0, z = -12.0,
    } } })
    assert.is_false(e.fx.byName.label_fct_2.Visible)
    assert.are.equal(callsAfterFirst, e.state.calls)
  end)

  it("保护状态拦截的本地命中事件不生成多余飘字", function()
    local e = make_projection_env()
    ClientInit.Init({ env = e.fx.env })
    e.fx.stateSignal:Fire({
      kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, lifeId = 1, serverTime = 10.0,
      health = 100, maxHealth = 100, protectedRemain = 5.0, invulnerableRemain = 0.0,
    })
    e.fx.fxSignal:Fire({ events = { {
      type = "player_hit", attackerId = "e9", victimId = "p1",
      damage = 20, maxHealth = 100, serverTime = 10.0, x = 30.0, y = 4.0, z = -12.0,
    } } })
    assert.is_false(e.fx.byName.label_fct_1.Visible)
    assert.are.equal(0, e.state.calls)
  end)

  it("无敌状态拦截的本地命中事件不生成多余飘字", function()
    local e = make_projection_env()
    ClientInit.Init({ env = e.fx.env })
    e.fx.stateSignal:Fire({
      kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, lifeId = 1, serverTime = 10.0,
      health = 100, maxHealth = 100, protectedRemain = 0.0, invulnerableRemain = 5.0,
    })
    e.fx.fxSignal:Fire({ events = { {
      type = "player_hit", attackerId = "e9", victimId = "p1",
      damage = 20, maxHealth = 100, serverTime = 10.0, x = 30.0, y = 4.0, z = -12.0,
    } } })
    assert.is_false(e.fx.byName.label_fct_1.Visible)
    assert.are.equal(0, e.state.calls)
  end)
end)

describe("Issue #188 多画幅、运行期改分辨率与每帧一次分辨率查询：客户端引导投影接缝", function()
  after_each(function()
    pcall(ClientInit.Destroy)
  end)

  it("4:3、16:10、16:9、19:9、20:9 与自由比例画幅下世界锚定伤害飘字精准落在目标 UI 画布投影位置", function()
    local cases = {
      { name = "4:3", sw = 1920, sh = 1441, vpW = 1185, vpH = 889 },
      { name = "16:10", sw = 1920, sh = 1199, vpW = 1254, vpH = 783 },
      { name = "16:9", sw = 1922, sh = 1080, vpW = 1254, vpH = 705 },
      { name = "19:9", sw = 2280, sh = 1080, vpW = 1254, vpH = 594 },
      { name = "20:9", sw = 2402, sh = 1080, vpW = 1254, vpH = 564 },
      { name = "free 1.53", sw = 1920, sh = 1254, vpW = 1362, vpH = 889 },
    }
    for _, cfg in ipairs(cases) do
      local e = make_projection_env(cfg)
      local rt = ClientInit.Init({ env = e.fx.env })
      e.state.sx = e.vpW * 0.25
      e.state.sy = e.vpH * 0.75
      rt.views.hud:PushFxEvent({
        type = "player_hit", attackerId = "p1", victimId = "e2",
        damage = 24, maxHealth = 500, x = 30.0, y = 4.0, z = -12.0,
      }, "p1", 10.0)
      local node = e.fx.byName.label_fct_1
      assert.is_true(node.Visible, cfg.name .. " 可见")
      assert.is_near(cfg.sw * 0.25, node.Position.x, 1e-3, cfg.name .. " 应落在 UI 画布投影 x")
      assert.is_near(cfg.sh * 0.25, node.Position.y, 1e-3, cfg.name .. " 应落在 UI 画布投影 y")
      ClientInit.Destroy()
    end
  end)

  it("运行期切换设备分辨率与视口尺寸后，下一帧立即按新坐标系重投影并按新 scale 更新字号、节点尺寸与散射上浮", function()
    local cfg = { sw = 1280, sh = 720, vpW = 1280, vpH = 720 }
    local e = make_projection_env(cfg)
    local uis = e.fx.env.game:GetService("UserInputService")
    uis.ConvertScreenToUIPosition = function(_, screenPos)
      return {
        x = screenPos.x * (cfg.sw / cfg.vpW),
        y = (cfg.vpH - screenPos.y) * (cfg.sh / cfg.vpH),
      }
    end
    local rt = ClientInit.Init({ env = e.fx.env })
    e.state.sx = cfg.vpW * 0.5
    e.state.sy = cfg.vpH * 0.5
    for i = 1, 2 do
      rt.views.hud:PushFxEvent({
        type = "player_hit", attackerId = "p1", victimId = "e2",
        damage = 12, maxHealth = 500, x = 20.0 + i, y = 4.0, z = -12.0,
      }, "p1", 10.0)
    end
    local node = e.fx.byName.label_fct_2
    local s1 = UiLayout.Compute(cfg.sw, cfg.sh).scale
    assert.is_near(cfg.sw * 0.5 - 54 * s1, node.Position.x, 1e-3)
    local oldFontSize = node.FontSize

    cfg.sw, cfg.sh, cfg.vpW, cfg.vpH = 2402, 1080, 1254, 564
    e.fx.set_device_resolution(cfg.sw, cfg.sh)
    e.fx.set_camera_viewport(cfg.vpW, cfg.vpH)
    e.state.sx = cfg.vpW * 0.5
    e.state.sy = cfg.vpH * 0.5
    e.fx.set_time(10.2)
    e.fx.frameSignal:Fire()

    local s2 = UiLayout.Compute(cfg.sw, cfg.sh).scale
    assert.is_true(s2 > s1)
    local p = 0.2 / 0.75
    local inv = 1.0 - p
    local ease = 1.0 - inv * inv
    local ux = cfg.sw * 0.5
    local uy = cfg.sh * 0.5
    assert.is_near(ux - 54 * s2 - 54 * s2 * 0.25 * p, node.Position.x, 1e-3, "新 scale 散射与 driftX")
    assert.is_near(uy + 14 * s2 + 76 * s2 * ease, node.Position.y, 1e-3, "新 scale 上浮")
    assert.is_true(node.FontSize > oldFontSize)
    assert.are.equal(EuiPrimitives.scaled_font(26, s2), node.FontSize)
    assert.is_near(math.floor(240 * s2 + 0.5), node.Size.x, 1e-6)
    assert.is_near(math.max(24, math.floor(48 * s2 + 0.5)), node.Size.y, 1e-6)
  end)

  it("整帧只查询一次视口尺寸与 EUI 设备分辨率：同帧 3 个活跃世界锚定飘字共享快照，投影调用严格 3 次，空闲帧 0 次", function()
    local e = make_projection_env({ sw = 2402, sh = 1080, vpW = 1254, vpH = 564 })
    local counts = install_resolution_counters(e.fx)
    local rt = ClientInit.Init({ env = e.fx.env })

    counts.deviceResolution = 0
    counts.viewportSize = 0
    e.state.calls = 0
    e.fx.frameSignal:Fire()
    assert.are.equal(0, e.state.calls, "无活跃世界锚定飘字时每帧投影调用次数为 0")
    assert.are.equal(1, counts.deviceResolution, "空闲帧整帧只查询一次设备分辨率")
    assert.are.equal(1, counts.viewportSize, "空闲帧整帧只查询一次视口尺寸")

    for i = 1, 3 do
      rt.views.hud:PushFxEvent({
        type = "player_hit", attackerId = "p1", victimId = "e2",
        damage = 12, maxHealth = 500, x = 20.0 + i, y = 4.0, z = -12.0,
      }, "p1", 10.0)
    end
    counts.deviceResolution = 0
    counts.viewportSize = 0
    e.state.calls = 0
    e.fx.frameSignal:Fire()
    assert.are.equal(3, e.state.calls, "3 个活跃世界锚定飘字恰好 3 次投影")
    assert.are.equal(1, counts.deviceResolution, "同帧 3 个活跃飘字只触发一次设备分辨率查询")
    assert.are.equal(1, counts.viewportSize, "同帧 3 个活跃飘字只触发一次视口尺寸查询")

    e.fx.set_time(10.8)
    counts.deviceResolution = 0
    counts.viewportSize = 0
    e.state.calls = 0
    e.fx.frameSignal:Fire()
    assert.are.equal(0, e.state.calls, "到期后投影调用归零")
    assert.are.equal(1, counts.deviceResolution)
    assert.are.equal(1, counts.viewportSize)
  end)
end)

describe("Issue #186 客户端引导投影透传：冰块命中与破冰回复飘字锚定冰块世界坐标", function()
  after_each(function()
    pcall(ClientInit.Destroy)
  end)

  it("本地玩家砍中冰块的伤害飘字经引导装配锚定冰块世界坐标并逐帧重投影", function()
    local e = make_projection_env()
    local rt = ClientInit.Init({ env = e.fx.env })
    local hudView = rt.views.hud
    assert.is_not_nil(hudView)

    hudView:PushFxEvent({
      type = "ice_hit", iceId = "ice-1", iceKind = "normal",
      attackerId = "p1", damage = 18, hp = 10, maxHp = 28,
      x = 30.0, y = 2.0, z = -12.0,
    }, "p1", 10.0)

    local node = e.fx.byName.label_fct_1
    assert.is_true(node.Visible)
    assert.are.equal("-18", node.Text)
    assert.are.equal(1, e.state.calls)
    assert.are.equal(30.0, e.state.lastX)
    assert.are.equal(2.0, e.state.lastY)
    assert.are.equal(-12.0, e.state.lastZ)
    assert.is_near(600.0 * (e.sw / e.vpW), node.Position.x, 1e-3)
    assert.is_near((e.vpH - 200.0) * (e.sh / e.vpH), node.Position.y, 1e-3)

    -- 镜头移动后按下一帧重新投影到新的 UI 画布坐标
    e.state.sx = 500.0
    e.state.sy = 100.0
    e.fx.frameSignal:Fire()
    assert.are.equal(2, e.state.calls)
    assert.is_near(500.0 * (e.sw / e.vpW), node.Position.x, 1e-3)
    assert.is_near((e.vpH - 100.0) * (e.sh / e.vpH), node.Position.y, 1e-3)
  end)

  it("本地玩家破冰回复飘字经引导装配锚定冰块世界坐标，无回复量不产生多余飘字", function()
    local e = make_projection_env()
    local rt = ClientInit.Init({ env = e.fx.env })
    local hudView = rt.views.hud
    assert.is_not_nil(hudView)

    hudView:PushFxEvent({
      type = "ice_break", iceId = "ice-2", iceKind = "normal", killerId = "p1",
      x = 30.0, y = 2.0, z = -12.0, healAmount = 3.9,
    }, "p1", 10.0)

    local node = e.fx.byName.label_fct_1
    assert.is_true(node.Visible)
    assert.are.equal("+3", node.Text)
    assert.are.equal(1, e.state.calls)
    assert.are.equal(30.0, e.state.lastX)
    assert.are.equal(2.0, e.state.lastY)
    assert.are.equal(-12.0, e.state.lastZ)
    assert.is_near(600.0 * (e.sw / e.vpW), node.Position.x, 1e-3)
    assert.is_near((e.vpH - 200.0) * (e.sh / e.vpH), node.Position.y, 1e-3)

    e.state.sx = 500.0
    e.state.sy = 100.0
    e.fx.frameSignal:Fire()
    assert.are.equal(2, e.state.calls)
    assert.is_near(500.0 * (e.sw / e.vpW), node.Position.x, 1e-3)

    hudView:PushFxEvent({
      type = "ice_break", iceId = "ice-3", iceKind = "normal", killerId = "p1",
      x = 30.0, y = 2.0, z = -12.0, healAmount = 0,
    }, "p1", 10.1)
    assert.is_false(e.fx.byName.label_fct_2.Visible)
    assert.are.equal(2, e.state.calls)
  end)

  it("非本地玩家砍中或打破冰块不生成飘字；拾取掉落物回复保持原屏幕位置", function()
    local e = make_projection_env()
    local rt = ClientInit.Init({ env = e.fx.env })
    local hudView = rt.views.hud
    assert.is_not_nil(hudView)

    hudView:PushFxEvent({
      type = "ice_hit", iceId = "ice-1", iceKind = "normal", attackerId = "p2",
      damage = 18, x = 30.0, y = 2.0, z = -12.0,
    }, "p1", 10.0)
    hudView:PushFxEvent({
      type = "ice_break", iceId = "ice-2", iceKind = "normal", killerId = "p2",
      healAmount = 5, x = 30.0, y = 2.0, z = -12.0,
    }, "p1", 10.1)
    assert.are.equal(0, e.state.calls)
    assert.is_false(e.fx.byName.label_fct_1.Visible)
    assert.is_false(e.fx.byName.label_fct_2.Visible)

    hudView:PushFxEvent({
      type = "loot_drop_pickup", userId = "p1", healAmount = 5,
      x = 30.0, y = 2.0, z = -12.0,
    }, "p1", 10.2)
    local lootNode = e.fx.byName.label_fct_1
    assert.is_true(lootNode.Visible)
    assert.are.equal("+5", lootNode.Text)
    assert.are.equal(0, e.state.calls)
    assert.is_near(e.sw * 0.5, lootNode.Position.x, 1e-3)
    assert.is_near(e.sh * 0.50, lootNode.Position.y, 1e-3)
  end)

  it("测试支撑适配器空实现时冰块命中回退原屏幕位置，注入假投影后锚定冰块世界坐标", function()
    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local fx = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080 })
    local adapter = MemoryWorldFxAdapter.new({
      start_time = 10.0,
      local_user_id = "p1",
      local_pos = { x = 0.0, y = 2.0, z = 0.0 },
      local_char_attrs = { B_State = 1, B_Mask = 15 },
    })
    local renderer = ClientInit.start({ env = fx.env, isStudio = false, clientHost = adapter, fxHost = adapter })
    local hudView = renderer.views.hud
    assert.is_not_nil(hudView)

    hudView:PushFxEvent({
      type = "ice_hit", iceId = "ice-1", iceKind = "normal", attackerId = "p1",
      damage = 18, x = 30.0, y = 4.0, z = -12.0,
    }, "p1", 10.0)
    local node = fx.byName.label_fct_1
    assert.is_true(node.Visible)
    assert.is_near(960.0, node.Position.x, 1e-6)
    assert.is_near(1080.0 * 0.56, node.Position.y, 1e-6)

    adapter:set_project_world_to_ui_fn(function(x, y, _z)
      return 111.0 + x, 222.0 + y, 3.0, true
    end)
    hudView:PushFxEvent({
      type = "ice_hit", iceId = "ice-2", iceKind = "rare", attackerId = "p1",
      damage = 18, x = 30.0, y = 4.0, z = -12.0,
    }, "p1", 10.1)
    local projectedNode = fx.byName.label_fct_2
    assert.is_true(projectedNode.Visible)
    assert.is_near(111.0 + 30.0 - 54.0, projectedNode.Position.x, 1e-6)
    assert.is_near(222.0 + 4.0 + 14.0, projectedNode.Position.y, 1e-6)
    adapter.destroy()
  end)
end)
