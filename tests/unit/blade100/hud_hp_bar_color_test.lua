local Config = require("common.kernel.api").Config
local UiStyle = require("client.ui_kit.api").UiStyle
local UiHudView = require("client.hud.api").UiHudView
local UiRespawnShopView = require("client.menus.api").UiRespawnShopView
local RelayoutEnv = require("tests.support.relayout_test_env")

local HP_FILL_ASSET = "official://image/30011"
local RESPAWN_PROGRESS_ASSET = "official://image/30005"
local RING_TEXTURE_SAMPLE = { 250, 248, 245 }

local function assert_rgba(color, r, g, b, a, label)
  assert.is_not_nil(color, label .. " 缺少 Color")
  assert.are.equal(r, color.r, label .. ".r")
  assert.are.equal(g, color.g, label .. ".g")
  assert.are.equal(b, color.b, label .. ".b")
  assert.are.equal(a, color.a, label .. ".a")
end

local function multiply_tint(texture, tint)
  return {
    r = texture[1] * (tint.r / 255),
    g = texture[2] * (tint.g / 255),
    b = texture[3] * (tint.b / 255),
  }
end

local function make_hud_env(sw, sh)
  local fx = RelayoutEnv.make_relayout_env({ sw = sw, sh = sh })
  local view = UiHudView.new()
  assert.is_true(view:Init({
    world = fx.env.game:GetService("World"),
    rootNode = fx.rootNode,
    env = fx.env,
    sw = sw,
    sh = sh,
  }))
  return fx, view
end

describe("blade100 HUD 血条配色", function()
  it("实血环红色主导、扣血缓冲环暗暖棕，顶层闪色环独立反馈且不改变常态环色", function()
    local fx, view = make_hud_env(1920, 1080)
    view:UpdateHud({
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 2,
      bladeMaxDur = 18,
      bladeCount = 3,
      aliveBladeCount = 3,
      health = 80,
      maxHealth = 200,
      invulnerableRemain = 0.0,
      stunRemain = 0.0,
      slowRemain = 0.0,
      reforgeRemain = 0.0,
      heldItem = "",
      canUseHeldItem = false,
      caps = {},
    }, 7, 10.0)

    local fill = fx.byName.bar_hp
    local ghost = fx.byName.bar_hpGhost
    assert.are.equal("EUIProgressTimer", fill.ClassName)
    assert.are.equal("EUIProgressTimer", ghost.ClassName)
    assert.are.equal(HP_FILL_ASSET, fill.Image)
    assert.are.equal(HP_FILL_ASSET, ghost.Image)
    assert.is_true(fill.LocalZOrder > ghost.LocalZOrder, "实血条须叠在扣血缓冲条之上")
    local flash = fx.byName.bar_hpFlash
    assert.is_true(flash.LocalZOrder > fill.LocalZOrder, "顶层闪色环须位于实血环之上")
    assert.is_false(flash.Visible)

    assert_rgba(fill.Color, 255, 66, 75, 255, "bar_hp")
    assert_rgba(ghost.Color, 112, 74, 48, 235, "bar_hpGhost")

    local fill_out = multiply_tint(RING_TEXTURE_SAMPLE, fill.Color)
    local ghost_out = multiply_tint(RING_TEXTURE_SAMPLE, ghost.Color)
    assert.is_true(fill_out.r >= 200 and fill_out.g < fill_out.r * 0.3 and fill_out.b < fill_out.r * 0.3,
      "实血叠色后须保持红色主导")
    assert.is_true(ghost_out.r > ghost_out.g and ghost_out.g > ghost_out.b,
      "扣血缓冲叠色后须呈暖棕色（红>绿>蓝）")
    assert.is_true(ghost_out.r < fill_out.r * 0.5,
      "扣血缓冲段须明显暗于实血段")

    view:UpdateHud({ health = 60, maxHealth = 200 }, 7, 10.1)
    assert.is_true(flash.Visible)
    assert_rgba(flash.Color, 235, 64, 54, 255, "受击闪色环")
    assert_rgba(fill.Color, 255, 66, 75, 255, "闪色期间实血环")
    view:Step(10.6, 0.5)
    assert.is_false(flash.Visible, "闪色结束恢复隐藏")
    assert_rgba(fill.Color, 255, 66, 75, 255, "闪色结束后实血环")
    assert_rgba(ghost.Color, 112, 74, 48, 235, "闪色结束后缓冲环")

    view:Destroy()
  end)

  it("复活进度条与恢复药道具保持原绿色配色，不受 HUD 血条配色调整影响", function()
    local fx = RelayoutEnv.make_relayout_env({ sw = 1922, sh = 1080, startTime = 10.0 })
    local view = UiRespawnShopView.new()
    view:Init({
      world = fx.env.game:GetService("World"),
      rootNode = fx.rootNode,
      euiManager = fx.env.game:GetService("Players").LocalPlayer.PlayerGui.EuiManager,
      sw = 1922,
      sh = 1080,
      Vector2 = fx.env.Vector2,
      Vector4 = fx.env.Vector4,
      Color = fx.env.Color,
      Enums = fx.env.Enums,
    })
    assert.is_not_nil(fx.byName.bar_respawnProgress)

    local permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }
    local rs = {
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 8.0,
      displaySeconds = 8,
      permStats = permStats,
      permRespawnCharmCount = 0,
    }
    local hud = {
      state = Config.PLAYER_STATE.DEAD,
      health = 0,
      maxHealth = 130,
      killCount = 0,
      bladeLevel = 1,
      bladeCount = 2,
      permStats = permStats,
      runStats = permStats,
    }

    view:UpdateRespawn(rs, hud)
    local bar = fx.byName.bar_respawnProgress
    assert.are.equal(RESPAWN_PROGRESS_ASSET, bar.Image)
    assert_rgba(bar.Color, 70, 179, 74, 255, "bar_respawnProgress")

    rs.isPaused = true
    rs.pauseRemain = 5.0
    view:UpdateRespawn(rs, hud)
    assert_rgba(bar.Color, 245, 158, 11, 255, "bar_respawnProgress paused")

    assert_rgba(UiStyle.STYLE.HP_FILL_COLOR, 70, 179, 74, 255, "STYLE.HP_FILL_COLOR")
    assert_rgba(UiStyle.HELD_ITEM_META.Potion.color, 70, 179, 74, 255, "HELD_ITEM_META.Potion.color")
    view:Destroy()
  end)
end)
