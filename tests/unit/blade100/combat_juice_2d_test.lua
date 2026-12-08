-- CombatJuice2D 深模块独立单测（不依赖完整 HUD 节点树）
local CombatJuice2D = require("client.blade100.combat_juice_2d")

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
    assert.is_false(CombatJuice2D.is_heavy_hit({ damage = 0, maxHealth = 100 }))
    assert.is_false(CombatJuice2D.is_heavy_hit({ damage = 10, maxHealth = 100 }))
    assert.is_true(CombatJuice2D.is_heavy_hit({ damage = 25, maxHealth = 200 }))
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

    -- 滞留期内不追赶
    juice:step(1.2, 0.1)
    assert.are.equal(100, nodes.bar_hpGhost.Percent)

    -- 超过滞留期开始追赶，并最终追平至 60%
    juice:step(1.6, 0.4)
    assert.is_true(nodes.bar_hpGhost.Percent < 100)
    juice:step(3.0, 1.4)
    assert.are.equal(60, nodes.bar_hpGhost.Percent)
    assert.is_false(nodes.label_hpDelta.Visible)

    -- 回血立即拉齐 Ghost HP 并显示正向跳字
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

    -- 路人事件不占用 FCT 槽位
    juice:push_fx_event({ type = "player_hit", attackerId = "p2", victimId = "p3", damage = 30, maxHealth = 100 }, "p1", 1.0)
    assert.is_false(nodes.fctLabels[1].Visible)
    assert.is_false(nodes.fctLabels[2].Visible)

    -- 连续产生 3 条本地飘字，2 槽位对象池淘汰第 1 条
    juice:push_fx_event({ type = "player_hit", attackerId = "p1", victimId = "p2", damage = 12, maxHealth = 100 }, "p1", 1.0)
    juice:push_fx_event({ type = "player_hit", attackerId = "p1", victimId = "p2", damage = 30, maxHealth = 100 }, "p1", 1.1)
    assert.are.equal("-12", nodes.fctLabels[1].Text)
    assert.are.equal("-30!", nodes.fctLabels[2].Text)

    juice:push_fx_event({ type = "player_kill", killerId = "p1", isDoubleKill = true }, "p1", 1.2)
    assert.are.equal("双杀!", nodes.fctLabels[1].Text)
    assert.are.equal("-30!", nodes.fctLabels[2].Text)

    -- 到期后全部回收隐藏
    juice:step(2.5, 1.3)
    assert.is_false(nodes.fctLabels[1].Visible)
    assert.is_false(nodes.fctLabels[2].Visible)
  end)
end)
