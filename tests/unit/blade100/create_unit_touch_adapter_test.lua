local Config = require("common.kernel.api").Config
local ClientInit = require("client.app.api").Bootstrap
local UiStyle = require("client.ui_kit.api").UiStyle
local UiLayout = require("client.ui_kit.api").UiLayout
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives
local RelayoutEnv = require("tests.support.relayout_test_env")

local compute_screen_rect = RelayoutEnv.compute_screen_rect

-- 模拟 SE CreateUnit 忽略参数表中的 TouchEnabled / SwallowTouchEnabled（构造后统一变为 true）
local function make_hostile_world()
  return {
    CreateUnit = function(_, className, desc)
      local node = {
        className = className,
        Name = desc and desc.Name or className,
        Parent = desc and desc.Parent or nil,
        TouchEnabled = true,
        SwallowTouchEnabled = true,
        Visible = true,
        Position = desc and desc.Position or { x = 0, y = 0 },
        Size = desc and desc.Size or { x = 10, y = 10 },
      }
      if className == "EUIButton" and desc and desc.Disabled == true then
        node.Disabled = true
        node.TouchEnabled = false
      end
      return node
    end,
  }
end

local function attach_hostile_create_unit(fx)
  local worldService = fx.env.game:GetService("World")
  local origCreateUnit = worldService.CreateUnit
  worldService.CreateUnit = function(self, className, desc)
    local node = origCreateUnit(self, className, desc)
    if node ~= nil and className ~= "RenderUnit" and className ~= "EffectUnit" and className ~= "SoundUnit" then
      node.TouchEnabled = true
      node.SwallowTouchEnabled = true
    end
    return node
  end
end

describe("第二轮评审 18：CreateUnit 表内 TouchEnabled 不生效连带面", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("EuiPrimitives.create_unit 在创建后显式写回 TouchEnabled 且不受构造 Disabled 覆盖", function()
    local world = make_hostile_world()
    local bg = EuiPrimitives.create_unit(world, "EUIImage", {
      Name = "bg", TouchEnabled = false, SwallowTouchEnabled = false,
    })
    assert.is_false(bg.TouchEnabled)
    assert.is_false(bg.SwallowTouchEnabled)

    local label = EuiPrimitives.create_unit(world, "EUITextLabel", {
      Name = "lbl", TouchEnabled = false,
    })
    assert.is_false(label.TouchEnabled)

    local disabledBtn = EuiPrimitives.create_unit(world, "EUIButton", {
      Name = "btnDis", TouchEnabled = true, Disabled = true,
    })
    assert.is_true(disabledBtn.TouchEnabled, "创建后显式赋值应在构造 Disabled 清触摸之后生效")
  end)

  it("UiStyle 标签、图片、木槽与弹窗壳创建后 TouchEnabled 与请求一致", function()
    local world = make_hostile_world()
    local lbl = UiStyle.CreateLabel(world, { name = "tLbl", text = "hi", touchEnabled = false })
    assert.is_false(lbl.TouchEnabled)

    local img = UiStyle.CreateImage(world, { name = "tImg", touchEnabled = false })
    assert.is_false(img.TouchEnabled)

    local slot = UiStyle.CreateWoodSlot(world, { name = "tSlot", touchEnabled = false })
    assert.is_not_nil(slot.border)
    assert.is_not_nil(slot.icon)
    assert.is_false(slot.border.TouchEnabled)
    assert.is_false(slot.icon.TouchEnabled)

    local shell = UiStyle.CreateModalShell(world, {
      name = "testModal", scrimTouchEnabled = false, sw = 1920, sh = 1080,
    })
    assert.is_false(shell.mask.TouchEnabled)
    assert.is_false(shell.scrim.TouchEnabled)
    assert.is_false(shell.scrim.SwallowTouchEnabled)
    assert.is_true(shell.panel.TouchEnabled)
    assert.is_true(shell.btnClose.TouchEnabled)
  end)

  it("敌对 CreateUnit 下商城暗幕不可点不吞原生栏热区且双招按钮保持可点", function()
    local fx = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080, localUserId = "p1" })
    attach_hostile_create_unit(fx)
    ClientInit.Init({
      env = fx.env,
      sendIntent = function()
        return true
      end,
      commodityService = {
        GetGoodsInfo = function() return nil end,
        ShowGoodsPurchasePanel = function() end,
      },
    })
    fx.stateSignal:Fire({
      kind = "respawn_state",
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 16.0,
      displaySeconds = 8,
      respawnCount = 0,
      killCount = 3,
      permRespawnCharmCount = 0,
      permStats = {},
      isPaused = false,
      pauseRemain = 0,
    })
    fx.frameSignal:Fire()

    local scrim = fx.byName.scrim_respawn
    local mask = fx.byName.mask_respawn
    assert.is_not_nil(scrim)
    assert.is_true(scrim.Visible, "商城弹窗须已打开才能检验暗幕")
    assert.is_false(scrim.TouchEnabled, "商城 scrim 创建后显式 TouchEnabled 必须为 false")
    assert.is_false(scrim.SwallowTouchEnabled, "商城 scrim 不得吞触摸")
    assert.is_false(mask.TouchEnabled, "商城 mask 容器不得开启触摸")

    local layout = UiLayout.Compute(1920, 1080)
    for _, zone in ipairs({ layout.zones.topLeftSys, layout.zones.topRightSys }) do
      local px = (zone.x1 + zone.x2) * 0.5
      local py = (zone.y1 + zone.y2) * 0.5
      local hitScrimOrMask = false
      for _, node in pairs(fx.byName) do
        if (node == scrim or node == mask) and node.Visible ~= false and node.TouchEnabled == true then
          local r = compute_screen_rect(node, fx.rootNode)
          if px >= r.x1 and px <= r.x2 and py >= r.y1 and py <= r.y2 then
            hitScrimOrMask = true
          end
        end
      end
      assert.is_false(hitScrimOrMask, "两侧原生系统栏热区内暗幕/scrim 不得参与触摸命中")
    end

    local btnE = fx.byName.btn_skillExpand
    local btnR = fx.byName.btn_skillDefense
    assert.is_true(btnE.TouchEnabled)
    assert.is_true(btnR.TouchEnabled)
    local cache = {}
    EuiPrimitives.set_disabled(cache, "e", btnE, true)
    EuiPrimitives.set_disabled(cache, "e", btnE, false)
    assert.is_true(btnE.TouchEnabled, "Disabled 往返后双招按钮 TouchEnabled 仍为 true")
  end)
end)
