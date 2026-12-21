local ClientInit = require("client.app.api").Bootstrap
local VisualAssets = require("client.ui_kit.api").VisualAssets
local RelayoutEnv = require("tests.support.relayout_test_env")
local Config = require("common.kernel.api").Config

local FCT_HEAD_OFFSET_Y = VisualAssets.COMBAT_JUICE.FCT_TARGET_HEAD_OFFSET_Y_METERS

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
    if state.cameraUnavailable then
      return nil, false
    end
    return { x = state.sx, y = state.sy, z = state.depth }, state.inScreen ~= false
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

describe("PR #193 投影端口能力：无能力回退屏幕坐标、能力存在但投影失败隐藏", function()
  after_each(function()
    pcall(ClientInit.Destroy)
  end)

  it("CameraService 缺 WorldToScreenPoint 时本地命中飘字回退屏幕坐标并保持可见", function()
    local e = make_projection_env()
    local camera = e.fx.env.game:GetService("CameraService")
    camera.WorldToScreenPoint = nil
    ClientInit.Init({ env = e.fx.env })
    e.fx.fxSignal:Fire({ events = { {
      type = "player_hit", attackerId = "p1", victimId = "e2", serverTime = 10.0,
      damage = 24, maxHealth = 500, x = 30.0, y = 4.0, z = -12.0,
    } } })
    local node = e.fx.byName.label_fct_1
    assert.is_true(node.Visible)
    assert.are.equal("-24", node.Text)
    assert.is_near(e.sw * 0.5, node.Position.x, 1e-6)
    assert.is_near(e.sh * 0.58, node.Position.y, 1e-6)
    assert.are.equal(0, e.state.calls)
    e.fx.set_time(10.1)
    e.fx.frameSignal:Fire()
    assert.is_true(node.Visible)
    assert.are.equal(0, e.state.calls)
  end)

  it("引擎环境缺 Vector3 构造器时同样回退屏幕坐标而非隐藏", function()
    local e = make_projection_env()
    e.fx.env.Vector3.New = nil
    ClientInit.Init({ env = e.fx.env })
    e.fx.fxSignal:Fire({ events = { {
      type = "player_hit", attackerId = "p1", victimId = "e2", serverTime = 10.0,
      damage = 24, maxHealth = 500, x = 30.0, y = 4.0, z = -12.0,
    } } })
    local node = e.fx.byName.label_fct_1
    assert.is_true(node.Visible)
    assert.is_near(e.sw * 0.5, node.Position.x, 1e-6)
    assert.is_near(e.sh * 0.58, node.Position.y, 1e-6)
    assert.are.equal(0, e.state.calls)
  end)

  it("WorldToScreenPoint 存在但返回失败时隐藏而非回退屏幕坐标", function()
    local e = make_projection_env()
    e.state.cameraUnavailable = true
    ClientInit.Init({ env = e.fx.env })
    e.fx.fxSignal:Fire({ events = { {
      type = "player_hit", attackerId = "p1", victimId = "e2", serverTime = 10.0,
      damage = 24, maxHealth = 500, x = 30.0, y = 4.0, z = -12.0,
    } } })
    local node = e.fx.byName.label_fct_1
    assert.is_false(node.Visible)
    assert.are.equal(1, e.state.calls)
  end)
end)

describe("Issue #187 客户端引导投影边界：失效隐藏、锚点冻结与混战过滤", function()
  after_each(function()
    pcall(ClientInit.Destroy)
  end)

  it("相机出生投影无结果时隐藏，恢复后用同一个事件锚点继续淡出", function()
    local e = make_projection_env()
    ClientInit.Init({ env = e.fx.env })
    e.state.cameraUnavailable = true
    e.fx.fxSignal:Fire({ events = { {
      type = "player_hit", attackerId = "p1", victimId = "e2", serverTime = 10.0,
      damage = 24, maxHealth = 500, x = 30.0, y = 4.0, z = -12.0,
    } } })
    local node = e.fx.byName.label_fct_1
    assert.is_false(node.Visible, "真实投影失败不能退回屏幕锚点")
    assert.are.equal(1, e.state.calls)

    e.state.cameraUnavailable = false
    e.fx.set_time(10.6)
    e.fx.frameSignal:Fire()
    assert.is_true(node.Visible)
    assert.are.equal("-24", node.Text)
    assert.are.equal(2, e.state.calls)
    assert.are.equal(30.0, e.state.lastX)
    assert.is_near(4.0 + FCT_HEAD_OFFSET_Y, e.state.lastY, 1e-9)
    assert.are.equal(-12.0, e.state.lastZ)
    assert.is_near(0.5, node.Opacity, 1e-3, "出生后 0.60 秒恢复时应已进入半透明淡出")
  end)

  for _, sample in ipairs({
    { name = "缺深度", depth = false },
    { name = "非有限深度", depth = 0 / 0 },
    { name = "镜头背后", depth = -5.0, inScreen = false },
    { name = "转出屏幕", depth = 15.0, inScreen = false, sx = -20.0 },
    { name = "近裁剪面内", depth = 2.0 },
    { name = "远裁剪面外", depth = 81.0 },
  }) do
    it(sample.name .. "隐藏世界飘字，仍在寿命内回到可见范围时恢复", function()
      local e = make_projection_env()
      local camera = e.fx.env.game:GetService("CameraService")
      camera.LiveCamera = { ClippingRange = { x = 3.0, y = 80.0 } }
      ClientInit.Init({ env = e.fx.env })
      e.fx.fxSignal:Fire({ events = { {
        type = "player_hit", attackerId = "p1", victimId = "e2", serverTime = 10.0,
        damage = 24, maxHealth = 500, x = 30.0, y = 4.0, z = -12.0,
      } } })
      local node = e.fx.byName.label_fct_1
      assert.is_true(node.Visible)
      e.state.depth = sample.depth or nil
      e.state.inScreen = sample.inScreen
      e.state.sx = sample.sx or 600.0
      e.fx.frameSignal:Fire()
      assert.is_false(node.Visible)

      e.state.depth, e.state.inScreen, e.state.sx = 15.0, true, 600.0
      e.fx.frameSignal:Fire()
      assert.is_true(node.Visible)
    end)
  end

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

  for _, defense in ipairs({
    { name = "保护", item = Config.HELD_ITEM.TELEPORT, field = "protectedEnd" },
    { name = "无敌", item = Config.HELD_ITEM.INVULNERABLE_SHIELD, field = "invulnerableEnd" },
  }) do
    it("本地玩家命中处于" .. defense.name .. "的目标时不投影，效果结束后恢复", function()
      local e = make_projection_env()
      ClientInit.Init({ env = e.fx.env })
      e.fx.fxSignal:Fire({ events = { {
        type = "held_item_used", casterId = "e2", itemId = defense.item, lifeId = 1,
        serverTime = 10.0, [defense.field] = 10.5, x = 30, y = 4, z = -12,
      } } })
      local function fire_hit(at)
        e.fx.set_time(at)
        e.fx.fxSignal:Fire({ events = { {
          type = "player_hit", attackerId = "p1", victimId = "e2", lifeId = 1, serverTime = at,
          damage = 20, maxHealth = 100, x = 30, y = 4, z = -12,
        } } })
      end
      fire_hit(10.1)
      local node = e.fx.byName.label_fct_1
      assert.is_false(node.Visible)
      assert.are.equal(0, e.state.calls)
      fire_hit(10.6)
      assert.is_true(node.Visible)
      assert.are.equal(1, e.state.calls)
    end)
  end

  it("保护拦截本地受击飘字", function()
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
  end)

  it("无敌拦截本地受击飘字", function()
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
  end)
end)

describe("Issue #188 多画幅、运行期改分辨率与每帧一次分辨率查询：客户端引导投影接缝", function()
  after_each(function()
    pcall(ClientInit.Destroy)
  end)

  it("运行期切换分辨率当帧只投影各活跃槽一次，按新画布和缩放定位", function()
    local e = make_projection_env({ sw = 1280, sh = 720, vpW = 1280, vpH = 720 })
    e.fx.env.game:GetService("UserInputService").ConvertScreenToUIPosition = nil
    local counts = install_resolution_counters(e.fx)
    ClientInit.Init({ env = e.fx.env })
    e.state.sx, e.state.sy = 640, 360
    e.fx.fxSignal:Fire({ events = {
      { type = "player_hit", attackerId = "p1", victimId = "e2", serverTime = 10.0,
        damage = 12, maxHealth = 500, x = 21.0, y = 4.0, z = -12.0 },
      { type = "player_hit", attackerId = "p1", victimId = "e3", serverTime = 10.0,
        damage = 13, maxHealth = 500, x = 22.0, y = 4.0, z = -12.0 },
    } })
    local first, second = e.fx.byName.label_fct_1, e.fx.byName.label_fct_2
    assert.is_true(first.Visible)
    assert.is_true(second.Visible)
    assert.is_true(second.FontSize < 26)

    e.fx.set_device_resolution(2402, 1080)
    e.fx.set_camera_viewport(1254, 564)
    e.state.sx, e.state.sy = 627, 282
    e.state.calls, counts.deviceResolution = 0, 0
    e.fx.set_time(10.2)
    e.fx.frameSignal:Fire()

    assert.are.equal(2, e.state.calls, "resize 当帧两个活跃世界锚各投影一次")
    assert.are.equal(1, counts.deviceResolution)
    assert.is_near(1201, first.Position.x, 1e-3, "首槽新画布中心，无散射")
    assert.is_near(1143.4, second.Position.x, 1e-3, "次槽在 0.20 秒的散射和横移（画布像素）")
    assert.is_near(589.129, second.Position.y, 1e-3, "次槽在 0.20 秒的散射和抬升（画布像素）")
    assert.are.equal(26, second.FontSize)
    assert.are.equal(240, second.Size.x)
    assert.are.equal(48, second.Size.y)
  end)

  it("帧外一批本地命中在出生投影时只采样一次尺寸", function()
    local e = make_projection_env()
    local counts = install_resolution_counters(e.fx)
    ClientInit.Init({ env = e.fx.env })
    counts.deviceResolution, counts.viewportSize = 0, 0
    e.fx.fxSignal:Fire({ events = {
      { type = "player_hit", attackerId = "p1", victimId = "e2", serverTime = 10.0,
        damage = 12, maxHealth = 500, x = 21.0, y = 4.0, z = -12.0 },
      { type = "player_hit", attackerId = "p1", victimId = "e3", serverTime = 10.0,
        damage = 13, maxHealth = 500, x = 22.0, y = 4.0, z = -12.0 },
      { type = "player_hit", attackerId = "p1", victimId = "e4", serverTime = 10.0,
        damage = 14, maxHealth = 500, x = 23.0, y = 4.0, z = -12.0 },
    } })
    assert.are.equal(3, e.state.calls)
    assert.is_true(e.fx.byName.label_fct_3.Visible)
    assert.are.equal(1, counts.deviceResolution)
    assert.are.equal(1, counts.viewportSize)
  end)

  it("渲染端口抛错后下一批 FX 仍独立采样尺寸", function()
    local e = make_projection_env()
    local counts = install_resolution_counters(e.fx)
    local adapter = require("client.world_fx.api").WorldAdapter.new({ env = e.fx.env })
    adapter.visuals.begin_frame = function() error("render boundary failure") end
    ClientInit.Init({ env = e.fx.env, clientHost = adapter })
    local ok, err = pcall(e.fx.frameSignal.Fire, e.fx.frameSignal)
    counts.deviceResolution = 0
    e.fx.fxSignal:Fire({ events = { {
      type = "player_hit", attackerId = "p1", victimId = "e2", serverTime = 10.0,
      damage = 12, maxHealth = 500, x = 21.0, y = 4.0, z = -12.0,
    } } })
    ClientInit.Destroy()
    adapter.destroy()
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("render boundary failure", 1, true))
    assert.are.equal(1, counts.deviceResolution, "异常后的 FX 不得沿用失败帧的快照")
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
    ClientInit.Init({ env = e.fx.env })
    e.fx.fxSignal:Fire({ events = { {
      type = "ice_hit", iceId = "ice-1", iceKind = "normal",
      attackerId = "p1", damage = 18, hp = 10, maxHp = 28,
      x = 30.0, y = 2.0, z = -12.0,
    } } })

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

  it("忽略非本地玩家的冰块命中；本地破冰后拾取 ice 掉落物回复锚定冰块世界坐标并逐帧重投影", function()
    local e = make_projection_env()
    ClientInit.Init({ env = e.fx.env })
    e.fx.fxSignal:Fire({ events = {
      { type = "ice_hit", iceId = "ice-1", iceKind = "normal", attackerId = "p2",
        damage = 18, hp = 10, maxHp = 28, x = 30, y = 2, z = -12 },
      { type = "ice_break", iceId = "ice-2", iceKind = "normal", killerId = "p1",
        x = 30, y = 2, z = -12, dropId = "drop-1", dropX = 45, dropZ = -25 },
    } })
    assert.are.equal(0, e.state.calls)
    assert.is_false(e.fx.byName.label_fct_1.Visible)

    e.fx.fxSignal:Fire({ events = { {
      type = "loot_drop_pickup", userId = "p1", dropId = "drop-1", source = "ice",
      rewardKind = "upgrade", overflow = true, healAmount = 5, x = 45, y = 1, z = -25,
    } } })
    local lootNode = e.fx.byName.label_fct_1
    assert.is_true(lootNode.Visible)
    assert.are.equal("+5", lootNode.Text)
    assert.are.equal(1, e.state.calls)
    assert.are.equal(30.0, e.state.lastX)
    assert.are.equal(2.0, e.state.lastY)
    assert.are.equal(-12.0, e.state.lastZ)
    assert.is_near(600.0 * (e.sw / e.vpW), lootNode.Position.x, 1e-3)
    assert.is_near((e.vpH - 200.0) * (e.sh / e.vpH), lootNode.Position.y, 1e-3)

    -- 镜头移动后按下一帧重新投影到新的 UI 画布坐标
    e.state.sx = 500.0
    e.state.sy = 100.0
    e.fx.frameSignal:Fire()
    assert.are.equal(2, e.state.calls)
    assert.is_near(500.0 * (e.sw / e.vpW), lootNode.Position.x, 1e-3)
    assert.is_near((e.vpH - 100.0) * (e.sh / e.vpH), lootNode.Position.y, 1e-3)
  end)

  it("非 ice 来源或无锚点的拾取回复保持原屏幕坐标，不调用投影", function()
    local e = make_projection_env()
    ClientInit.Init({ env = e.fx.env })
    e.fx.fxSignal:Fire({ events = { {
      type = "loot_drop_pickup", userId = "p1", dropId = "drop-unknown", source = "ice",
      rewardKind = "upgrade", overflow = true, healAmount = 5, x = 45, y = 1, z = -25,
    } } })
    local noAnchorNode = e.fx.byName.label_fct_1
    assert.is_true(noAnchorNode.Visible)
    assert.are.equal("+5", noAnchorNode.Text)
    assert.are.equal(0, e.state.calls)
    assert.is_near(e.sw * 0.5, noAnchorNode.Position.x, 1e-3)
    assert.is_near(e.sh * 0.5, noAnchorNode.Position.y, 1e-3)

    e.fx.fxSignal:Fire({ events = {
      { type = "ice_break", iceId = "ice-3", iceKind = "normal", killerId = "p1",
        x = 30, y = 2, z = -12, dropId = "drop-2", dropX = 45, dropZ = -25 },
      { type = "loot_drop_pickup", userId = "p1", dropId = "drop-2", source = "kill",
        rewardKind = "upgrade", overflow = true, healAmount = 5, x = 45, y = 1, z = -25 },
    } })
    local otherSourceNode = e.fx.byName.label_fct_2
    assert.is_true(otherSourceNode.Visible)
    assert.are.equal("+5", otherSourceNode.Text)
    assert.are.equal(0, e.state.calls)
    assert.is_near(e.sw * 0.5 - 54, otherSourceNode.Position.x, 1e-3)
    assert.is_near(e.sh * 0.5 + 14, otherSourceNode.Position.y, 1e-3)
  end)

  it("非本地玩家破冰不记录锚点，本地拾取同一 dropId 的回复仍在屏幕原位", function()
    local e = make_projection_env()
    local rt = ClientInit.Init({ env = e.fx.env })
    rt.views.hud:PushFxEvent({
      type = "ice_break", iceId = "ice-9", iceKind = "normal", killerId = "p2",
      x = 30, y = 2, z = -12, dropId = "drop-9", dropX = 45, dropZ = -25,
    }, "p1", 10.0)
    assert.are.equal(0, e.state.calls)
    rt.views.hud:PushFxEvent({
      type = "loot_drop_pickup", userId = "p1", dropId = "drop-9", source = "ice",
      rewardKind = "upgrade", overflow = true, healAmount = 5, x = 45, y = 1, z = -25,
    }, "p1", 10.1)
    local node = e.fx.byName.label_fct_1
    assert.is_true(node.Visible)
    assert.are.equal("+5", node.Text)
    assert.are.equal(0, e.state.calls)
    assert.is_near(e.sw * 0.5, node.Position.x, 1e-3)
    assert.is_near(e.sh * 0.5, node.Position.y, 1e-3)
  end)
end)
