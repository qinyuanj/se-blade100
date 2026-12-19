local CombatJuice2D = require("client.ui_kit.api").CombatJuice2D
local UiStyle = require("client.ui_kit.api").UiStyle
local VisualAssets = require("client.ui_kit.api").VisualAssets

local FCT_HEAD_OFFSET_Y = VisualAssets.COMBAT_JUICE.FCT_TARGET_HEAD_OFFSET_Y

local function make_projection_recorder(fn)
  local calls = {}
  local function projector(x, y, z)
    calls[#calls + 1] = { x = x, y = y, z = z }
    return fn(x, y, z)
  end
  return projector, calls
end

local function make_fake_node(initial)
  local n = {
    Visible = false,
    Opacity = 0.0,
    Text = "",
    Percent = 100,
    FontSize = 24,
    Position = { x = 0, y = 0 },
  }
  if initial then
    for k, v in pairs(initial) do
      n[k] = v
    end
  end
  return n
end

local function make_minimal_nodes(fctCount)
  local fctLabels = {}
  for i = 1, (fctCount or 3) do
    fctLabels[i] = make_fake_node({ Visible = false, Opacity = 0.0, Text = "" })
  end
  return {
    bar_hpGhost = make_fake_node({ Percent = 100 }),
    panel_topBarOuter = make_fake_node({ Color = { r = 0, g = 0, b = 0, a = 255 } }),
    label_hpDelta = make_fake_node({ Visible = false, Opacity = 0.0, Text = "" }),
    img_hitVignetteTop = make_fake_node(),
    img_hitVignetteBottom = make_fake_node(),
    img_hitVignetteLeft = make_fake_node(),
    img_hitVignetteRight = make_fake_node(),
    fctLabels = fctLabels,
  }
end

describe("CombatJuice2D", function()
  it("is_heavy_hit 按绝对伤害与生命占比统一判定", function()
    assert.is_false(CombatJuice2D.is_heavy_hit(nil))
    assert.is_false(CombatJuice2D.is_heavy_hit({ damage = 0, maxHealth = 500 }))
    assert.is_false(CombatJuice2D.is_heavy_hit({ damage = 30, maxHealth = 500 }))
    assert.is_false(CombatJuice2D.is_heavy_hit({ damage = 59, maxHealth = 500 }))
    assert.is_true(CombatJuice2D.is_heavy_hit({ damage = 60, maxHealth = 500 }))
    assert.is_true(CombatJuice2D.is_heavy_hit({ damage = 20, maxHealth = 80 }))
    assert.is_true(CombatJuice2D.is_heavy_hit({ damage = 20 }, 80))
  end)

  it("Ghost HP 受伤滞留后平滑追赶，回血立即追平，边框闪色与跳字按时归零", function()
    local nodes = make_minimal_nodes(2)
    local juice = CombatJuice2D.new({ nodes = nodes, localUserId = "p1" })

    juice:sync_hp(100, 100, 1.0)
    assert.are.equal(100, nodes.bar_hpGhost.Percent)

    juice:sync_hp(60, 100, 1.1)
    assert.are.equal(100, nodes.bar_hpGhost.Percent)
    assert.is_true(nodes.label_hpDelta.Visible)
    assert.are.equal("-40", nodes.label_hpDelta.Text)

    juice:step(1.2, 0.1)
    assert.are.equal(100, nodes.bar_hpGhost.Percent)

    juice:step(1.6, 0.4)
    assert.is_true(nodes.bar_hpGhost.Percent < 100)
    juice:step(3.0, 1.4)
    assert.are.equal(60, nodes.bar_hpGhost.Percent)
    assert.is_false(nodes.label_hpDelta.Visible)

    juice:sync_hp(85, 100, 3.1)
    assert.are.equal(85, nodes.bar_hpGhost.Percent)
    assert.are.equal("+25", nodes.label_hpDelta.Text)
  end)

  it("受击边缘红晕按方向加权并在衰减归零后强制隐藏", function()
    local nodes = make_minimal_nodes(2)
    local juice = CombatJuice2D.new({ nodes = nodes, localUserId = "p1" })

    juice:push_fx_event({
      type = "player_hit",
      attackerId = "p2",
      victimId = "p1",
      damage = 30,
      maxHealth = 100,
      hitDirX = -1,
      hitDirZ = 0,
    }, "p1", 1.0)

    assert.is_true(nodes.img_hitVignetteRight.Visible)
    assert.is_true(nodes.img_hitVignetteRight.Opacity > nodes.img_hitVignetteLeft.Opacity)

    juice:step(2.5, 1.5)
    assert.is_false(nodes.img_hitVignetteRight.Visible)
    assert.are.equal(0.0, nodes.img_hitVignetteRight.Opacity)
  end)

  it("FCT 定长对象池满时淘汰最老槽位，忽略路人事件，到期自动回收", function()
    local nodes = make_minimal_nodes(2)
    local juice = CombatJuice2D.new({ nodes = nodes, localUserId = "p1" })

    juice:push_fx_event({ type = "player_hit", attackerId = "p2", victimId = "p3", damage = 30, maxHealth = 100 }, "p1", 1.0)
    assert.is_false(nodes.fctLabels[1].Visible)
    assert.is_false(nodes.fctLabels[2].Visible)

    juice:push_fx_event({ type = "player_hit", attackerId = "p1", victimId = "p2", damage = 12, maxHealth = 500 }, "p1", 1.0)
    juice:push_fx_event({ type = "player_hit", attackerId = "p1", victimId = "p2", damage = 60, maxHealth = 500 }, "p1", 1.1)
    assert.are.equal("-12", nodes.fctLabels[1].Text)
    assert.are.equal("-60!", nodes.fctLabels[2].Text)

    juice:push_fx_event({ type = "player_kill", killerId = "p1", isMutualKill = true }, "p1", 1.2)
    assert.are.equal("同归于尽!", nodes.fctLabels[1].Text)
    assert.are.equal("-60!", nodes.fctLabels[2].Text)

    juice:step(2.5, 1.3)
    assert.is_false(nodes.fctLabels[1].Visible)
    assert.is_false(nodes.fctLabels[2].Visible)
  end)

  it("本地玩家刀阵命中敌人：飘字锚定受击敌人世界坐标（含头部高度偏移）并每帧重投影", function()
    local nodes = make_minimal_nodes(4)
    local layout = { sw = 1920, sh = 1080, scale = 1.0 }
    local projector, calls = make_projection_recorder(function(x, y, _z)
      return x * 4.0, y * 6.0, 12.5, true
    end)
    local juice = CombatJuice2D.new({ nodes = nodes, layout = layout, localUserId = "p1", projectWorldToUi = projector })

    juice:push_fx_event({
      type = "player_hit", attackerId = "p1", victimId = "e2",
      damage = 12, maxHealth = 500, x = 20.0, y = 3.0, z = -8.0,
    }, "p1", 1.0)

    assert.are.equal(1, #calls)
    assert.are.equal(20.0, calls[1].x)
    assert.is_near(3.0 + FCT_HEAD_OFFSET_Y, calls[1].y, 1e-9)
    assert.are.equal(-8.0, calls[1].z)
    local node = nodes.fctLabels[1]
    assert.is_true(node.Visible)
    assert.is_near(20.0 * 4.0, node.Position.x, 1e-6)
    assert.is_near((3.0 + FCT_HEAD_OFFSET_Y) * 6.0, node.Position.y, 1e-6)
    assert.are.equal("-12", node.Text)
    assert.are.equal(26, node.FontSize)

    juice:step(1.05, 0.05)
    assert.are.equal(2, #calls)
    assert.are.equal(20.0, calls[2].x)
    assert.is_near(3.0 + FCT_HEAD_OFFSET_Y, calls[2].y, 1e-9)
    local baseY = (3.0 + FCT_HEAD_OFFSET_Y) * 6.0
    local p = 0.05 / 0.75
    local eased = 1.0 - (1.0 - p) * (1.0 - p)
    assert.is_near(baseY + 76.0 * eased, node.Position.y, 1e-3)
    assert.is_true(node.Position.y > baseY)
    assert.is_near(1.0, node.Opacity, 1e-6)

    juice:step(1.6, 0.55)
    assert.are.equal(3, #calls)
    assert.is_near(0.5, node.Opacity, 1e-3)
    juice:step(1.8, 0.2)
    assert.is_false(node.Visible)
    assert.are.equal(3, #calls)
  end)

  it("重击与普通伤害沿用字号、感叹号文案与颜色，散射序列叠加到投影位置", function()
    local nodes = make_minimal_nodes(4)
    local layout = { sw = 1920, sh = 1080, scale = 1.0 }
    local projector = make_projection_recorder(function(x, y, _z)
      return x * 4.0, y * 6.0, 5.0, true
    end)
    local juice = CombatJuice2D.new({ nodes = nodes, layout = layout, localUserId = "p1", projectWorldToUi = projector })

    juice:push_fx_event({
      type = "player_hit", attackerId = "p1", victimId = "e2",
      damage = 12, maxHealth = 500, x = 20.0, y = 3.0, z = 0.0,
    }, "p1", 1.0)
    juice:push_fx_event({
      type = "player_hit", attackerId = "p1", victimId = "e3",
      damage = 60, maxHealth = 500, x = 20.0, y = 3.0, z = 0.0,
    }, "p1", 1.1)

    local normal = nodes.fctLabels[1]
    local heavy = nodes.fctLabels[2]
    assert.are.equal("-12", normal.Text)
    assert.are.equal(26, normal.FontSize)
    assert.are.equal(UiStyle.COLOR.FCT_ATTACK[1], normal.TextColor.r)
    assert.are.equal(UiStyle.COLOR.FCT_ATTACK[2], normal.TextColor.g)
    assert.are.equal(UiStyle.COLOR.FCT_ATTACK[3], normal.TextColor.b)
    assert.are.equal("-60!", heavy.Text)
    assert.are.equal(32, heavy.FontSize)
    assert.are.equal(UiStyle.COLOR.FCT_ATTACK_HEAVY[1], heavy.TextColor.r)
    assert.are.equal(UiStyle.COLOR.FCT_ATTACK_HEAVY[2], heavy.TextColor.g)
    assert.are.equal(UiStyle.COLOR.FCT_ATTACK_HEAVY[3], heavy.TextColor.b)

    assert.is_near(20.0 * 4.0 - 54, heavy.Position.x, 1e-6)
    assert.is_near((3.0 + FCT_HEAD_OFFSET_Y) * 6.0 + 14, heavy.Position.y, 1e-6)
  end)

  it("远距离屏幕边缘与高台/低层跨高度命中按事件世界坐标投影到 UI 画布不同高度", function()
    local layout = { sw = 2402, sh = 1080, scale = 1.0 }
    local cases = {
      { x = 35.0, y = 2.0, z = -30.0 },
      { x = 20.0, y = 10.0, z = -30.0 },
    }
    local projectedY = {}
    for i = 1, #cases do
      local c = cases[i]
      local nodes = make_minimal_nodes(2)
      local projector, calls = make_projection_recorder(function(x, y, _z)
        return 960.0 + x * 40.0, 540.0 + y * 30.0, 10.0, true
      end)
      local juice = CombatJuice2D.new({ nodes = nodes, layout = layout, localUserId = "p1", projectWorldToUi = projector })
      juice:push_fx_event({
        type = "player_hit", attackerId = "p1", victimId = "e2",
        damage = 10, maxHealth = 500, x = c.x, y = c.y, z = c.z,
      }, "p1", 1.0)
      local node = nodes.fctLabels[1]
      assert.are.equal(c.x, calls[1].x)
      assert.is_near(c.y + FCT_HEAD_OFFSET_Y, calls[1].y, 1e-9)
      assert.is_near(960.0 + c.x * 40.0, node.Position.x, 1e-6)
      assert.is_near(540.0 + (c.y + FCT_HEAD_OFFSET_Y) * 30.0, node.Position.y, 1e-6)
      projectedY[i] = node.Position.y
    end
    assert.is_near(540.0 + (2.0 + FCT_HEAD_OFFSET_Y) * 30.0, projectedY[1], 1e-6)
    assert.is_near(540.0 + (10.0 + FCT_HEAD_OFFSET_Y) * 30.0, projectedY[2], 1e-6)
    assert.is_true(projectedY[2] > projectedY[1], "高台目标投影应高于低层目标")
  end)

  it("本地玩家自身受击时飘字留在自身屏幕原位且不触发世界投影，边缘红晕照旧", function()
    local nodes = make_minimal_nodes(3)
    local layout = { sw = 1920, sh = 1080, scale = 1.0 }
    local projector, calls = make_projection_recorder(function()
      return 1.0, 2.0, 3.0, true
    end)
    local juice = CombatJuice2D.new({ nodes = nodes, layout = layout, localUserId = "p1", projectWorldToUi = projector })

    juice:push_fx_event({
      type = "player_hit", attackerId = "e9", victimId = "p1",
      damage = 20, maxHealth = 100, hitDirX = -1, hitDirZ = 0, x = 40.0, y = 2.0, z = 0.0,
    }, "p1", 1.0)

    assert.are.equal(0, #calls)
    local node = nodes.fctLabels[1]
    assert.is_true(node.Visible)
    assert.is_near(960.0, node.Position.x, 1e-6)
    assert.is_near(1080.0 * 0.42, node.Position.y, 1e-6)
    assert.is_true(nodes.img_hitVignetteRight.Visible)
  end)

  it("未注入投影函数、投影空实现或事件缺少有限世界坐标时回退原有屏幕坐标", function()
    local layout = { sw = 1920, sh = 1080, scale = 1.0 }
    local ev = {
      type = "player_hit", attackerId = "p1", victimId = "e2",
      damage = 12, maxHealth = 500, x = 20.0, y = 3.0, z = -8.0,
    }

    local nodesNoProjector = make_minimal_nodes(1)
    local juiceNoProjector = CombatJuice2D.new({ nodes = nodesNoProjector, layout = layout, localUserId = "p1" })
    juiceNoProjector:push_fx_event(ev, "p1", 1.0)
    assert.is_true(nodesNoProjector.fctLabels[1].Visible)
    assert.is_near(960.0, nodesNoProjector.fctLabels[1].Position.x, 1e-6)
    assert.is_near(1080.0 * 0.58, nodesNoProjector.fctLabels[1].Position.y, 1e-6)

    local emptyCalls = 0
    local nodesEmpty = make_minimal_nodes(1)
    local juiceEmpty = CombatJuice2D.new({
      nodes = nodesEmpty, layout = layout, localUserId = "p1",
      projectWorldToUi = function()
        emptyCalls = emptyCalls + 1
        return nil, nil, nil, false
      end,
    })
    juiceEmpty:push_fx_event(ev, "p1", 1.0)
    assert.are.equal(1, emptyCalls)
    assert.is_true(nodesEmpty.fctLabels[1].Visible)
    assert.is_near(960.0, nodesEmpty.fctLabels[1].Position.x, 1e-6)
    assert.is_near(1080.0 * 0.58, nodesEmpty.fctLabels[1].Position.y, 1e-6)

    local nodesNoCoords = make_minimal_nodes(1)
    local projector, calls = make_projection_recorder(function()
      return 1.0, 2.0, 3.0, true
    end)
    local juiceNoCoords = CombatJuice2D.new({ nodes = nodesNoCoords, layout = layout, localUserId = "p1", projectWorldToUi = projector })
    juiceNoCoords:push_fx_event({
      type = "player_hit", attackerId = "p1", victimId = "e2", damage = 12, maxHealth = 500,
    }, "p1", 1.0)
    assert.are.equal(0, #calls)
    assert.is_true(nodesNoCoords.fctLabels[1].Visible)
    assert.is_near(960.0, nodesNoCoords.fctLabels[1].Position.x, 1e-6)

    local nodesNan = make_minimal_nodes(1)
    local juiceNan = CombatJuice2D.new({ nodes = nodesNan, layout = layout, localUserId = "p1", projectWorldToUi = projector })
    juiceNan:push_fx_event({
      type = "player_hit", attackerId = "p1", victimId = "e2", damage = 12, maxHealth = 500,
      x = 0 / 0, y = 3.0, z = -8.0,
    }, "p1", 1.0)
    assert.are.equal(0, #calls)
    assert.is_true(nodesNan.fctLabels[1].Visible)
  end)

  it("出生时世界投影不可见则隐藏节点但槽位保持活跃，回到可见后恢复显示", function()
    local nodes = make_minimal_nodes(2)
    local layout = { sw = 1920, sh = 1080, scale = 1.0 }
    local visible = false
    local projector = function()
      if visible then
        return 100.0, 200.0, 5.0, true
      end
      return 100.0, 200.0, -1.0, false
    end
    local juice = CombatJuice2D.new({ nodes = nodes, layout = layout, localUserId = "p1", projectWorldToUi = projector })

    juice:push_fx_event({
      type = "player_hit", attackerId = "p1", victimId = "e2",
      damage = 12, maxHealth = 500, x = 20.0, y = 3.0, z = -8.0,
    }, "p1", 1.0)
    local node = nodes.fctLabels[1]
    assert.is_false(node.Visible)

    visible = true
    juice:step(1.1, 0.1)
    assert.is_true(node.Visible)
    assert.is_near(100.0, node.Position.x, 1e-6)

    visible = false
    juice:step(1.2, 0.1)
    assert.is_false(node.Visible)
  end)

  it("本地玩家砍中普通冰块：飘字锚定冰块世界坐标并每帧重投影，字号颜色与上浮淡出照旧", function()
    local nodes = make_minimal_nodes(3)
    local layout = { sw = 1920, sh = 1080, scale = 1.0 }
    local projector, calls = make_projection_recorder(function(x, y, _z)
      return x * 4.0, y * 6.0, 12.5, true
    end)
    local juice = CombatJuice2D.new({ nodes = nodes, layout = layout, localUserId = "p1", projectWorldToUi = projector })

    juice:push_fx_event({
      type = "ice_hit", iceId = "ice-1", iceKind = "normal",
      attackerId = "p1", damage = 18, hp = 10, maxHp = 28,
      x = 24.0, y = 2.5, z = -9.0,
    }, "p1", 1.0)

    assert.are.equal(1, #calls)
    assert.are.equal(24.0, calls[1].x)
    assert.are.equal(2.5, calls[1].y)
    assert.are.equal(-9.0, calls[1].z)
    local node = nodes.fctLabels[1]
    assert.is_true(node.Visible)
    assert.are.equal("-18", node.Text)
    assert.are.equal(24, node.FontSize)
    assert.are.equal(UiStyle.COLOR.FCT_ICE[1], node.TextColor.r)
    assert.are.equal(UiStyle.COLOR.FCT_ICE[2], node.TextColor.g)
    assert.are.equal(UiStyle.COLOR.FCT_ICE[3], node.TextColor.b)
    local baseX = 24.0 * 4.0
    local baseY = 2.5 * 6.0
    assert.is_near(baseX, node.Position.x, 1e-6)
    assert.is_near(baseY, node.Position.y, 1e-6)
    assert.is_near(1.0, node.Opacity, 1e-6)

    juice:step(1.05, 0.05)
    assert.are.equal(2, #calls)
    local p = 0.05 / 0.75
    local eased = 1.0 - (1.0 - p) * (1.0 - p)
    assert.is_near(baseY + 76.0 * eased, node.Position.y, 1e-3)
    assert.is_true(node.Position.y > baseY)
    assert.is_near(baseX, node.Position.x, 1e-3)

    juice:step(1.6, 0.55)
    assert.are.equal(3, #calls)
    assert.is_near(0.5, node.Opacity, 1e-3)
    juice:step(1.8, 0.2)
    assert.is_false(node.Visible)
  end)

  it("本地玩家破冰触发回复：回复飘字锚定冰块世界坐标并每帧重投影，无回复量不产生多余飘字", function()
    local nodes = make_minimal_nodes(3)
    local layout = { sw = 1920, sh = 1080, scale = 1.0 }
    local projector, calls = make_projection_recorder(function(x, y, _z)
      return x * 4.0 + 10.0, y * 6.0 + 20.0, 8.0, true
    end)
    local juice = CombatJuice2D.new({ nodes = nodes, layout = layout, localUserId = "p1", projectWorldToUi = projector })

    juice:push_fx_event({
      type = "ice_break", iceId = "ice-2", iceKind = "normal", killerId = "p1",
      x = 30.0, y = 2.0, z = -9.0, healAmount = 3.9,
    }, "p1", 1.0)

    assert.are.equal(1, #calls)
    assert.are.equal(30.0, calls[1].x)
    assert.are.equal(2.0, calls[1].y)
    assert.are.equal(-9.0, calls[1].z)
    local node = nodes.fctLabels[1]
    assert.is_true(node.Visible)
    assert.are.equal("+3", node.Text)
    assert.are.equal(26, node.FontSize)
    assert.are.equal(UiStyle.COLOR.FCT_HEAL[1], node.TextColor.r)
    assert.are.equal(UiStyle.COLOR.FCT_HEAL[2], node.TextColor.g)
    assert.are.equal(UiStyle.COLOR.FCT_HEAL[3], node.TextColor.b)
    assert.is_near(30.0 * 4.0 + 10.0, node.Position.x, 1e-6)
    assert.is_near(2.0 * 6.0 + 20.0, node.Position.y, 1e-6)

    juice:step(1.05, 0.05)
    assert.are.equal(2, #calls)
    assert.are.equal(30.0, calls[2].x)
    assert.are.equal(2.0, calls[2].y)

    juice:push_fx_event({
      type = "ice_break", iceId = "ice-3", iceKind = "normal", killerId = "p1",
      x = 30.0, y = 2.0, z = -9.0, healAmount = 0.4,
    }, "p1", 1.1)
    juice:push_fx_event({
      type = "ice_break", iceId = "ice-4", iceKind = "normal", killerId = "p1",
      x = 30.0, y = 2.0, z = -9.0,
    }, "p1", 1.2)
    assert.are.equal(2, #calls)
    assert.is_false(nodes.fctLabels[2].Visible)
    assert.is_false(nodes.fctLabels[3].Visible)
  end)

  it("本地玩家砍中稀有冰块同样锚定冰块世界坐标且不叠加头部偏移", function()
    local nodes = make_minimal_nodes(2)
    local layout = { sw = 1920, sh = 1080, scale = 1.0 }
    local projector, calls = make_projection_recorder(function(x, y, _z)
      return x * 2.0, y * 3.0, 7.0, true
    end)
    local juice = CombatJuice2D.new({ nodes = nodes, layout = layout, localUserId = "p1", projectWorldToUi = projector })

    juice:push_fx_event({
      type = "ice_hit", iceId = "ice-rare", iceKind = "rare",
      attackerId = "p1", damage = 30, hp = 10, maxHp = 60,
      x = 12.0, y = 4.5, z = -18.0,
    }, "p1", 1.0)

    assert.are.equal(1, #calls)
    assert.are.equal(12.0, calls[1].x)
    assert.are.equal(4.5, calls[1].y)
    assert.are.equal(-18.0, calls[1].z)
    local node = nodes.fctLabels[1]
    assert.is_true(node.Visible)
    assert.are.equal("-30", node.Text)
    assert.are.equal(24, node.FontSize)
    assert.is_near(24.0, node.Position.x, 1e-6)
    assert.is_near(13.5, node.Position.y, 1e-6)
  end)

  it("连续冰块命中沿用原横向散射错位序列", function()
    local nodes = make_minimal_nodes(3)
    local layout = { sw = 1920, sh = 1080, scale = 1.0 }
    local projector = make_projection_recorder(function(x, y, _z)
      return x * 4.0, y * 6.0, 12.5, true
    end)
    local juice = CombatJuice2D.new({ nodes = nodes, layout = layout, localUserId = "p1", projectWorldToUi = projector })

    juice:push_fx_event({ type = "ice_hit", attackerId = "p1", damage = 18, x = 24.0, y = 2.5, z = -9.0 }, "p1", 1.0)
    juice:push_fx_event({ type = "ice_hit", attackerId = "p1", damage = 18, x = 24.0, y = 2.5, z = -9.0 }, "p1", 1.1)
    assert.is_near(24.0 * 4.0, nodes.fctLabels[1].Position.x, 1e-6)
    assert.is_near(2.5 * 6.0, nodes.fctLabels[1].Position.y, 1e-6)
    assert.is_near(24.0 * 4.0 - 54.0, nodes.fctLabels[2].Position.x, 1e-6)
    assert.is_near(2.5 * 6.0 + 14.0, nodes.fctLabels[2].Position.y, 1e-6)
  end)

  it("非本地玩家砍中或打破冰块不生成飘字", function()
    local nodes = make_minimal_nodes(2)
    local layout = { sw = 1920, sh = 1080, scale = 1.0 }
    local projector, calls = make_projection_recorder(function()
      return 10.0, 20.0, 5.0, true
    end)
    local juice = CombatJuice2D.new({ nodes = nodes, layout = layout, localUserId = "p1", projectWorldToUi = projector })

    juice:push_fx_event({
      type = "ice_hit", iceId = "ice-1", iceKind = "normal", attackerId = "p2", damage = 18,
      x = 24.0, y = 2.5, z = -9.0,
    }, "p1", 1.0)
    juice:push_fx_event({
      type = "ice_break", iceId = "ice-2", iceKind = "normal", killerId = "p2", healAmount = 5,
      x = 24.0, y = 2.5, z = -9.0,
    }, "p1", 1.1)
    assert.are.equal(0, #calls)
    assert.is_false(nodes.fctLabels[1].Visible)
    assert.is_false(nodes.fctLabels[2].Visible)
  end)

  it("冰块命中与破冰回复未注入投影函数或缺少有效坐标时回退原有屏幕位置", function()
    local layout = { sw = 1920, sh = 1080, scale = 1.0 }
    local iceHit = { type = "ice_hit", attackerId = "p1", damage = 18, x = 24.0, y = 2.5, z = -9.0 }
    local iceBreak = { type = "ice_break", killerId = "p1", healAmount = 4, x = 24.0, y = 2.5, z = -9.0 }

    local nodesHit = make_minimal_nodes(1)
    local juiceHit = CombatJuice2D.new({ nodes = nodesHit, layout = layout, localUserId = "p1" })
    juiceHit:push_fx_event(iceHit, "p1", 1.0)
    assert.is_true(nodesHit.fctLabels[1].Visible)
    assert.is_near(960.0, nodesHit.fctLabels[1].Position.x, 1e-6)
    assert.is_near(1080.0 * 0.56, nodesHit.fctLabels[1].Position.y, 1e-6)

    local nodesBreak = make_minimal_nodes(1)
    local juiceBreak = CombatJuice2D.new({ nodes = nodesBreak, layout = layout, localUserId = "p1" })
    juiceBreak:push_fx_event(iceBreak, "p1", 1.0)
    assert.is_true(nodesBreak.fctLabels[1].Visible)
    assert.are.equal("+4", nodesBreak.fctLabels[1].Text)
    assert.is_near(960.0, nodesBreak.fctLabels[1].Position.x, 1e-6)
    assert.is_near(1080.0 * 0.50, nodesBreak.fctLabels[1].Position.y, 1e-6)

    local projector, calls = make_projection_recorder(function() return 1.0, 2.0, 3.0, true end)
    local nodesNoCoordsHit = make_minimal_nodes(1)
    local juiceNoCoordsHit = CombatJuice2D.new({ nodes = nodesNoCoordsHit, layout = layout, localUserId = "p1", projectWorldToUi = projector })
    juiceNoCoordsHit:push_fx_event({ type = "ice_hit", attackerId = "p1", damage = 18 }, "p1", 1.0)
    assert.is_true(nodesNoCoordsHit.fctLabels[1].Visible)
    assert.is_near(960.0, nodesNoCoordsHit.fctLabels[1].Position.x, 1e-6)
    assert.is_near(1080.0 * 0.56, nodesNoCoordsHit.fctLabels[1].Position.y, 1e-6)

    local nodesNoCoordsBreak = make_minimal_nodes(1)
    local juiceNoCoordsBreak = CombatJuice2D.new({ nodes = nodesNoCoordsBreak, layout = layout, localUserId = "p1", projectWorldToUi = projector })
    juiceNoCoordsBreak:push_fx_event({
      type = "ice_break", killerId = "p1", healAmount = 4, x = 0 / 0, y = 2.5, z = -9.0,
    }, "p1", 1.0)
    assert.is_true(nodesNoCoordsBreak.fctLabels[1].Visible)
    assert.is_near(960.0, nodesNoCoordsBreak.fctLabels[1].Position.x, 1e-6)
    assert.is_near(1080.0 * 0.50, nodesNoCoordsBreak.fctLabels[1].Position.y, 1e-6)
    assert.are.equal(0, #calls)
  end)

  it("非破冰类回复（拾取掉落物）带世界坐标也保持原有屏幕位置", function()
    local nodes = make_minimal_nodes(2)
    local layout = { sw = 1920, sh = 1080, scale = 1.0 }
    local projector, calls = make_projection_recorder(function() return 1.0, 2.0, 3.0, true end)
    local juice = CombatJuice2D.new({ nodes = nodes, layout = layout, localUserId = "p1", projectWorldToUi = projector })

    juice:push_fx_event({
      type = "loot_drop_pickup", userId = "p1", healAmount = 5, x = 40.0, y = 1.0, z = -12.0,
    }, "p1", 1.0)
    assert.are.equal(0, #calls)
    assert.is_true(nodes.fctLabels[1].Visible)
    assert.are.equal("+5", nodes.fctLabels[1].Text)
    assert.is_near(960.0, nodes.fctLabels[1].Position.x, 1e-6)
    assert.is_near(1080.0 * 0.50, nodes.fctLabels[1].Position.y, 1e-6)
  end)
end)

describe("Issue #188 多画幅、运行期改分辨率与每帧一次分辨率查询", function()
  it("空闲帧零投影；N 个活跃世界锚定槽位每帧严格 N 次投影且不扫描空闲槽位", function()
    local nodes = make_minimal_nodes(6)
    local layout = { sw = 1920, sh = 1080, scale = 1.0 }
    local projector, calls = make_projection_recorder(function(x, y, _z)
      return x * 2.0, y * 3.0, 10.0, true
    end)
    local juice = CombatJuice2D.new({ nodes = nodes, layout = layout, localUserId = "p1", projectWorldToUi = projector })

    juice:step(1.0, 0.1)
    assert.are.equal(0, #calls, "无活跃世界锚定飘字时每帧投影调用次数为 0")

    for i = 1, 2 do
      juice:push_fx_event({
        type = "player_hit", attackerId = "p1", victimId = "e2",
        damage = 12, maxHealth = 500, x = 20.0 + i, y = 3.0, z = -8.0,
      }, "p1", 1.0)
    end
    assert.are.equal(2, #calls, "出生当帧每个世界锚定飘字各投影一次")

    juice:step(1.05, 0.05)
    assert.are.equal(4, #calls, "2 个活跃槽位每帧恰好 2 次投影，不扫描其余 4 个空闲槽位")

    juice:step(1.1, 0.05)
    assert.are.equal(6, #calls, "仍为 2 个活跃槽位")

    juice:step(1.75, 0.65)
    assert.are.equal(6, #calls, "到期帧不投影")
    juice:step(1.9, 0.15)
    assert.are.equal(6, #calls, "全部空闲后投影为 0")
  end)

  it("快速转镜头：同一帧 step 立即用新投影坐标重算世界锚定飘字位置", function()
    local nodes = make_minimal_nodes(2)
    local layout = { sw = 1920, sh = 1080, scale = 1.0 }
    local state = { ux = 100.0, uy = 200.0 }
    local projector = make_projection_recorder(function(_x, _y, _z)
      return state.ux, state.uy, 10.0, true
    end)
    local juice = CombatJuice2D.new({ nodes = nodes, layout = layout, localUserId = "p1", projectWorldToUi = projector })
    juice:push_fx_event({
      type = "player_hit", attackerId = "p1", victimId = "e2",
      damage = 12, maxHealth = 500, x = 20.0, y = 3.0, z = -8.0,
    }, "p1", 1.0)
    local node = nodes.fctLabels[1]
    assert.is_near(100.0, node.Position.x, 1e-6)

    state.ux, state.uy = 500.0, 600.0
    juice:step(1.05, 0.05)
    local p = 0.05 / 0.75
    local eased = 1.0 - (1.0 - p) * (1.0 - p)
    assert.is_near(500.0, node.Position.x, 1e-6)
    assert.is_near(600.0 + 76.0 * eased, node.Position.y, 1e-6)
  end)

  it("运行期 Relayout：世界锚定飘字按新 scale 重算散射、driftX、riseY、字号与节点尺寸并立即重投影", function()
    local UiLayout = require("client.ui_kit.api").UiLayout
    local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives
    local OFFSET2_X = -54
    local OFFSET2_Y = 14
    local RISE_PIXELS = 76.0
    local nodes = make_minimal_nodes(4)
    local layout1 = UiLayout.Compute(1920, 1080)
    local layout2 = UiLayout.Compute(1280, 720)
    local state = { ox = 100.0, oy = 200.0 }
    local projector, calls = make_projection_recorder(function(x, y, _z)
      return state.ox + x, state.oy + y, 10.0, true
    end)
    local juice = CombatJuice2D.new({ nodes = nodes, layout = layout1, localUserId = "p1", projectWorldToUi = projector })
    for _ = 1, 2 do
      juice:push_fx_event({
        type = "player_hit", attackerId = "p1", victimId = "e2",
        damage = 12, maxHealth = 500, x = 20.0, y = 3.0, z = -8.0,
      }, "p1", 1.0)
    end
    juice:step(1.15, 0.15)

    local node = nodes.fctLabels[2]
    local s1 = layout1.scale
    local p = 0.15 / 0.75
    local inv = 1.0 - p
    local ease = 1.0 - inv * inv
    assert.is_near(state.ox + 20.0 + OFFSET2_X * s1 + OFFSET2_X * s1 * 0.25 * p, node.Position.x, 1e-6)
    assert.is_near(state.oy + 4.8 + OFFSET2_Y * s1 + RISE_PIXELS * s1 * ease, node.Position.y, 1e-6)
    local oldFontSize = node.FontSize

    state.ox, state.oy = 1000.0, 500.0
    local callsBeforeRelayout = #calls
    juice:Relayout(layout2)

    local s2 = layout2.scale
    assert.is_true(s2 < s1, "1280x720 的 scale 应小于 1920x1080")
    assert.is_near(state.ox + 20.0 + OFFSET2_X * s2 + OFFSET2_X * s2 * 0.25 * p, node.Position.x, 1e-6,
      "散射与 driftX 按新 scale 重算并叠加新投影")
    assert.is_near(state.oy + 4.8 + OFFSET2_Y * s2 + RISE_PIXELS * s2 * ease, node.Position.y, 1e-6,
      "上升距离按新 scale 重算")
    assert.is_true(node.FontSize < oldFontSize)
    assert.are.equal(EuiPrimitives.scaled_font(26, s2), node.FontSize)
    assert.is_near(math.floor(240 * s2 + 0.5), node.Size.x, 1e-6)
    assert.is_near(math.max(24, math.floor(48 * s2 + 0.5)), node.Size.y, 1e-6)
    assert.is_true(#calls > callsBeforeRelayout, "Relayout 当帧立即重投影")

    local p2 = 0.30 / 0.75
    local inv2 = 1.0 - p2
    local ease2 = 1.0 - inv2 * inv2
    juice:step(1.3, 0.15)
    assert.is_near(state.ox + 20.0 + OFFSET2_X * s2 + OFFSET2_X * s2 * 0.25 * p2, node.Position.x, 1e-6)
    assert.is_near(state.oy + 4.8 + OFFSET2_Y * s2 + RISE_PIXELS * s2 * ease2, node.Position.y, 1e-6)
  end)

  it("混合池 Relayout：纯屏幕锚定飘字仍按 rx/ry 平滑重映射，不被世界锚定分支串扰", function()
    local UiLayout = require("client.ui_kit.api").UiLayout
    local nodes = make_minimal_nodes(4)
    local layout1 = UiLayout.Compute(1920, 1080)
    local layout2 = UiLayout.Compute(1280, 720)
    local projector = make_projection_recorder(function(x, y, _z)
      return x * 2.0, y * 2.0, 10.0, true
    end)
    local juice = CombatJuice2D.new({ nodes = nodes, layout = layout1, localUserId = "p1", projectWorldToUi = projector })
    juice:push_fx_event({
      type = "player_hit", attackerId = "p9", victimId = "p1",
      damage = 20, maxHealth = 100, hitDirX = -1, hitDirZ = 0,
    }, "p1", 1.0)
    juice:step(1.15, 0.15)
    local node = nodes.fctLabels[1]
    local oldX, oldY = node.Position.x, node.Position.y
    juice:Relayout(layout2)
    assert.is_true(node.Visible)
    assert.is_near(oldX * (1280 / 1920), node.Position.x, 1.5)
    assert.is_near(oldY * (720 / 1080), node.Position.y, 1.5)
  end)
end)
