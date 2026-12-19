local ClientInit = require("client.app.api").Bootstrap
local VisualAssets = require("client.ui_kit.api").VisualAssets
local RelayoutEnv = require("tests.support.relayout_test_env")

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
