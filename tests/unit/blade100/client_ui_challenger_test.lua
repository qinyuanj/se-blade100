local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local Geometry = require("common.kernel.api").Geometry
local UiLayout = require("client.ui_kit.api").UiLayout
local UiStyle = require("client.ui_kit.api").UiStyle
local HudController = require("client.hud.api").HudController
local ClientInit = require("client.app.api").Bootstrap
local RelayoutEnv = require("tests.support.relayout_test_env")

local function make_signal()
  local cbs = {}
  local nextId = 0
  return {
    Connect = function(_, fn)
      nextId = nextId + 1
      local id = nextId
      cbs[id] = fn
      return {
        Disconnect = function()
          cbs[id] = nil
        end,
      }
    end,
    Fire = function(_, ...)
      for _, fn in pairs(cbs) do
        fn(...)
      end
    end,
    activeCount = function()
      local cnt = 0
      for _ in pairs(cbs) do
        cnt = cnt + 1
      end
      return cnt
    end,
  }
end

local function make_challenger_env(opts)
  opts = opts or {}
  local sw = opts.sw or 1920
  local sh = opts.sh or 1080
  local runtimeTracking = false
  local runtimeFindCount = 0
  local totalFindCount = 0
  local createdUnits = {}
  local tips = {}
  local intents = {}
  local purchasePanels = {}
  local coreGuiCalls = {}
  local stateSignal = make_signal()
  local fxSignal = make_signal()
  local frameSignal = make_signal()
  local inputSignal = make_signal()

  local function make_node(className, name, initProps)
    local raw = {
      ClassName = className,
      Name = name or className,
      Visible = true,
      TouchEnabled = false,
      children = {},
      removed = false,
      OnClicked = make_signal(),
      OnTouchBegan = make_signal(),
      OnTouchEnded = make_signal(),
    }
    for k, v in pairs(initProps or {}) do
      raw[k] = v
    end
    local node = {}
    function node:FindFirstChild(targetName, recursive)
      totalFindCount = totalFindCount + 1
      if runtimeTracking then
        runtimeFindCount = runtimeFindCount + 1
      end
      for _, ch in ipairs(raw.children) do
        if ch.Name == targetName then
          return ch
        end
        if recursive then
          local found = ch:FindFirstChild(targetName, true)
          if found then
            return found
          end
        end
      end
      return nil
    end
    function node:AddChild(child)
      raw.children[#raw.children + 1] = child
      child.Parent = node
      return child
    end
    function node:RemoveFromParent()
      raw.removed = true
      local p = raw.Parent
      if p and p.children then
        for i, c in ipairs(p.children) do
          if c == node then
            table.remove(p.children, i)
            break
          end
        end
      end
    end
    function node:PlayAnimation()
      raw.playing = true
    end
    function node:StopAnimation()
      raw.playing = false
    end
    setmetatable(node, {
      __index = function(_, k)
        return raw[k]
      end,
      __newindex = function(_, k, v)
        raw[k] = v
      end,
    })
    return node
  end

  local rootNode = make_node("EUILayout", "Root", { Size = { x = sw, y = sh } })

  local now = opts.startTime or 100.0
  local localChar = {
    pos = { x = 0.0, y = 2.0, z = 0.0 },
    attrs = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_AnchorTime = 0.0,
      B_AnchorTheta = 0.0,
      B_Omega = math.rad(90),
      B_Count = 5,
      B_Len = 4.0,
      B_Level = 3,
      B_Mask = 31,
    },
    GetPosition = function(self) return self.pos end,
    GetAttribute = function(self, k) return self.attrs[k] end,
    EnableFresnelEffect = function() end,
  }
  local lp = {
    UserId = opts.localUserId or "p1",
    Character = localChar,
    PlayerGui = {
      ScreenGui = {
        ShowTips = function(_, msg, dur)
          tips[#tips + 1] = { msg = msg, dur = dur }
        end,
      },
      EuiManager = {
        GetRootNode = function() return rootNode end,
        GetDeviceResolution = (not opts.omitDeviceResolution) and function()
          return { x = sw, y = sh }
        end or nil,
      },
    },
  }

  local services = {
    World = {
      GetServerTime = function() return now end,
      CreateUnit = function(_, cls, desc)
        if cls == "RenderUnit" then
          return { ModelVisible = false, Scale = nil, PivotTo = function() end }
        end
        local n = make_node(cls, desc and desc.Name or cls, desc)
        if desc and desc.Parent and desc.Parent.AddChild then
          desc.Parent:AddChild(n)
        end
        createdUnits[#createdUnits + 1] = n
        return n
      end,
    },
    Players = {
      LocalPlayer = lp,
      GetPlayers = function() return { lp } end,
      GetPlayerByUserId = function(_, uid) return uid == lp.UserId and lp or nil end,
    },
    CameraService = { ViewportSize = { x = opts.viewportW or sw, y = opts.viewportH or sh } },
    StarterGui = {
      SetCoreGuiEnabled = function(_, ct, enabled)
        coreGuiCalls[#coreGuiCalls + 1] = { ct = ct, enabled = enabled }
      end,
    },
    UserInputService = { InputBegan = inputSignal },
    RunService = { FrameUpdate = frameSignal },
    CommodityService = {
      ShowGoodsPurchasePanel = function(_, player, goodsId)
        purchasePanels[#purchasePanels + 1] = { userId = player.UserId, goodsId = goodsId }
      end,
    },
  }

  local coreGuiType = { RollButton = 1, RushButton = 2, LiftButton = 3 }
  if not opts.omitBattleButton then
    coreGuiType.BattleButton = 4
  end

  local env = {
    Enums = {
      CoreGuiType = coreGuiType,
      KeyCode = { E = "E" },
      TextFontType = { YUANTI_BOLD = 1 },
      EUITextHorizontalAlignment = { Left = 0, Center = 1, Right = 2 },
      EUITextVerticalAlignment = { Top = 0, Center = 1, Bottom = 2 },
      EUIProgressDirection = { Normal = 0 },
      EUIScrollDirection = { Vertical = 0 },
      EUIListviewGravity = { Left = 0 },
    },
    Vector2 = { New = function(x, y) return { x = x, y = y } end },
    Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
    Vector4 = { New = function(t, b, l, r) return { top = t, bottom = b, left = l, right = r } end },
    CFrame = {
      New = function(v) return { pos = v } end,
      LookAlong = function(pos, dir) return { pos = pos, dir = dir } end,
    },
    Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end },
    Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
    RemoteEvent = {
      New = function(name)
        if name == Config.EVENTS.STATE then
          return { OnClientEvent = stateSignal }
        elseif name == Config.EVENTS.FX then
          return { OnClientEvent = fxSignal }
        elseif name == Config.EVENTS.INTENT then
          return {
            FireServer = function(_, payload)
              intents[#intents + 1] = payload
            end,
          }
        end
        return { OnClientEvent = make_signal() }
      end,
    },
    game = {
      GetService = function(_, name)
        return services[name]
      end,
    },
  }

  return {
    env = env,
    rootNode = rootNode,
    services = services,
    stateSignal = stateSignal,
    fxSignal = fxSignal,
    frameSignal = frameSignal,
    tips = tips,
    intents = intents,
    purchasePanels = purchasePanels,
    coreGuiCalls = coreGuiCalls,
    createdUnits = createdUnits,
    setNow = function(t) now = t end,
    startRuntimeTracking = function()
      runtimeFindCount = 0
      runtimeTracking = true
    end,
    getRuntimeFindCount = function()
      return runtimeFindCount
    end,
  }
end

local function rect_from_node(node)
  local ax = (node.Anchor and node.Anchor.x) or 0.5
  local ay = (node.Anchor and node.Anchor.y) or 0.5
  local x1 = node.Position.x - ax * node.Size.x
  local y1 = node.Position.y - ay * node.Size.y
  return { x1 = x1, y1 = y1, x2 = x1 + node.Size.x, y2 = y1 + node.Size.y, name = node.Name }
end

local function rects_overlap(a, b)
  return (a.x1 < b.x2 - 1e-4) and (a.x2 > b.x1 + 1e-4) and (a.y1 < b.y2 - 1e-4) and (a.y2 > b.y1 + 1e-4)
end

describe("blade100 client UI Gate2 challenger boundary probes", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("1a. 多分辨率（1920x1080 / 1280x720 / 2340x1080 / 2532x1170 / 800x600 / 0x0 / NaN）下 HUD 零越界、零内部重叠与 360° ClampLeaderArrow 安全裁剪", function()
    local cases = {
      { sw = 1920, sh = 1080, expectW = 1920, expectH = 1080 },
      { sw = 1280, sh = 720,  expectW = 1280, expectH = 720 },
      { sw = 2340, sh = 1080, expectW = 2340, expectH = 1080 },
      { sw = 2532, sh = 1170, expectW = 2532, expectH = 1170 },
      { sw = 800,  sh = 600,  expectW = 800,  expectH = 600 },
      { sw = 0,    sh = 0,    expectW = 1280, expectH = 720 },
      { sw = 0 / 0, sh = 0 / 0, expectW = 1280, expectH = 720 },
    }

    for _, c in ipairs(cases) do
      local layout = UiLayout.Compute(c.sw, c.sh)
      assert.are.equal(c.expectW, layout.sw)
      assert.are.equal(c.expectH, layout.sh)

      local e = make_challenger_env({ sw = layout.sw, sh = layout.sh })
      local r = ClientInit.start({ env = e.env })
      assert.is_not_nil(r.views)

      local hv = r.views.hud
      hv:UpdateHud({
        state = Config.PLAYER_STATE.ALIVE,
        bladeLevel = 5,
        bladeMaxDur = 38,
        bladeCount = 8,
        aliveBladeCount = 4,
        health = 100,
        maxHealth = 200,
        invulnerableRemain = 0.0,
        stunRemain = 2.0,
        slowRemain = 4.0,
        heldItem = Config.HELD_ITEM.POTION,
        canUseHeldItem = false,
        killCount = 3,
      }, 170, 100.0)

      for _, u in ipairs(e.createdUnits) do
        if u.Size then
          assert.is_true(u.Size.x > 0 and u.Size.y > 0, "控件尺寸非正: " .. tostring(u.Name))
        end
      end

      local hudNodes = {
        hv.nodes.panel_hudRing,
        hv.nodes.panel_ctrlShield,
        hv.nodes.panel_ctrlProtected,
        hv.nodes.panel_ctrlSpeedBoost,
        hv.nodes.panel_ctrlStun,
        hv.nodes.panel_ctrlSlow,
        hv.nodes.btn_useHeldItem,
        hv.nodes.panel_miniBoard,
        hv.nodes.panel_fxBanner,
        hv.nodes.btn_statsToggle,
        hv.nodes.panel_statsGrid,
      }

      local z = layout.zones
      local jumpCoreRect = {
        x1 = z.jumpCore.cx - z.jumpCore.w * 0.5,
        x2 = z.jumpCore.cx + z.jumpCore.w * 0.5,
        y1 = z.jumpCore.cy - z.jumpCore.h * 0.5,
        y2 = z.jumpCore.cy + z.jumpCore.h * 0.5,
      }
      local rollCoreRect = {
        x1 = z.rollCore.cx - z.rollCore.w * 0.5,
        x2 = z.rollCore.cx + z.rollCore.w * 0.5,
        y1 = z.rollCore.cy - z.rollCore.h * 0.5,
        y2 = z.rollCore.cy + z.rollCore.h * 0.5,
      }
      local rects = {}
      for _, n in ipairs(hudNodes) do
        local rc = rect_from_node(n)
        assert.is_true(rc.x1 >= -1e-4 and rc.x2 <= layout.sw + 1e-4, "HUD 控件越界 X: " .. tostring(rc.name))
        assert.is_true(rc.y1 >= -1e-4 and rc.y2 <= layout.sh + 1e-4, "HUD 控件越界 Y: " .. tostring(rc.name))
        assert.is_false(rects_overlap(rc, z.joystick), "侵入左下摇杆: " .. tostring(rc.name))
        assert.is_false(rects_overlap(rc, jumpCoreRect), "侵入跳跃核心键: " .. tostring(rc.name))
        assert.is_false(rects_overlap(rc, rollCoreRect), "侵入 Roll 核心键: " .. tostring(rc.name))
        assert.is_false(rects_overlap(rc, z.topLeftSys), "侵入左上系统栏: " .. tostring(rc.name))
        assert.is_false(rects_overlap(rc, z.topRightSys), "侵入右上系统栏: " .. tostring(rc.name))
        rects[#rects + 1] = rc
      end
      for i = 1, #rects do
        for j = i + 1, #rects do
          assert.is_false(rects_overlap(rects[i], rects[j]), "HUD 控件重叠: " .. rects[i].name .. " vs " .. rects[j].name)
        end
      end

      local margin = 36 * layout.scale
      for deg = 0, 355, 5 do
        local rad = math.rad(deg)
        for _, dist in ipairs({ 0, 10, 24.9, 25.0, 60, 150, 250 }) do
          local spec = Protocol.compute_leader_arrow(
            { x = 0, y = 2, z = 0 },
            { userId = "leader", state = Config.PLAYER_STATE.ALIVE, x = math.cos(rad) * dist, y = 2, z = math.sin(rad) * dist },
            { localUserId = "p1", viewportWidth = layout.sw, viewportHeight = layout.sh }
          )
          if dist >= 25.0 then
            local cx, cy = UiLayout.ClampLeaderArrow(spec.edgeX, spec.edgeY, layout)
            assert.is_true(cx >= layout.safeX + margin - 1e-4 and cx <= layout.sw - layout.safeX - margin + 1e-4)
            assert.is_true(cy >= margin - 1e-4 and cy <= layout.topSafeY - margin + 1e-4)
            assert.is_false(cx < z.joystick.x2 + margin - 1e-4 and cy < z.joystick.y2 + margin - 1e-4)
            assert.is_false(cx > z.jump.x1 - margin + 1e-4 and cy < z.jump.y2 + margin - 1e-4)
          end
        end
      end

      ClientInit.Destroy()
    end
  end)

  it("1b. [Bug 复现] 缺失 EuiManager.GetDeviceResolution 仅提供 CameraService.ViewportSize=1920x1080 时，弹窗遮罩须与 HUD 分辨率一致", function()
    local e = make_challenger_env({
      sw = 1920,
      sh = 1080,
      omitDeviceResolution = true,
    })
    local r = ClientInit.start({ env = e.env })
    assert.are.equal(1920, r.views.hud.layout.sw)
    assert.are.equal(1920, r.views.respawn.nodes.mask.Size.x)
    assert.are.equal(1080, r.views.respawn.nodes.mask.Size.y)
    assert.are.equal(1920, r.views.leaderboard.nodes.mask.Size.x)
    assert.are.equal(1080, r.views.leaderboard.nodes.mask.Size.y)
    ClientInit.Destroy()
  end)

  it("1c. [Bug 回归] PC 窗口缩放导致 ViewportSize(1185x889) 与 GetDeviceResolution(1920x1441) 不一致时，弹窗须以 EUI 画布分辨率居中", function()
    local e = make_challenger_env({
      sw = 1920,
      sh = 1441,
      viewportW = 1185,
      viewportH = 889,
    })
    local r = ClientInit.start({ env = e.env })
    local expectedLayout = UiLayout.Compute(1920, 1441)
    assert.are.equal(1920, r.views.respawn.nodes.mask.Size.x)
    assert.are.equal(1441, r.views.respawn.nodes.mask.Size.y)
    assert.are.equal(960, r.views.respawn.nodes.mask.Position.x)
    assert.are.equal(720.5, r.views.respawn.nodes.mask.Position.y)
    assert.is_near(expectedLayout.respawn.modalCenter.x, r.views.respawn.nodes.panel.Position.x, 1e-4)
    assert.is_near(expectedLayout.respawn.modalCenter.y, r.views.respawn.nodes.panel.Position.y, 1e-4)
    assert.are.equal(1920, r.views.leaderboard.nodes.mask.Size.x)
    assert.are.equal(1441, r.views.leaderboard.nodes.mask.Size.y)
    assert.are.equal(960, r.views.leaderboard.nodes.panel.Position.x)
    assert.are.equal(720.5, r.views.leaderboard.nodes.panel.Position.y)
    ClientInit.Destroy()
  end)

  it("2. B_Mask 0..255 全边界、bladeCount 越界钳制与全碎重铸状态切换", function()
    local e = make_challenger_env({ sw = 1920, sh = 1080 })
    local r = ClientInit.start({ env = e.env })
    local hv = r.views.hud

    for bladeCount = 3, 8 do
      for mask = 0, 255 do
        local alive = 0
        for s = 0, bladeCount - 1 do
          if Geometry.is_slot_alive(mask, s) then
            alive = alive + 1
          end
        end
        hv:UpdateHud({
          state = Config.PLAYER_STATE.ALIVE,
          bladeCount = bladeCount,
          aliveBladeCount = alive,
          reforgeRemain = (alive == 0) and 2.4 or 0.0,
        }, mask, 100.0)

        for i = 1, 8 do
          local slot = hv.nodes.bladeSlots[i]
          local fill = hv.nodes.bladeSlotFills[i]
          if i <= bladeCount then
            assert.is_true(slot.Visible)
            if Geometry.is_slot_alive(mask, i - 1) then
              assert.is_true(fill.Visible)
              assert.is_near(1.0, slot.Opacity, 1e-6)
            else
              assert.is_false(fill.Visible)
              assert.is_true(slot.Opacity < 0.8)
            end
          else
            assert.is_false(slot.Visible)
            assert.is_false(fill.Visible)
          end
        end
        assert.are.equal(alive == 0, hv.nodes.panel_reforge.Visible)
        assert.are.equal(alive ~= 0, hv.nodes.label_bladeAlive.Visible)
      end
    end

    hv:UpdateHud({
      state = Config.PLAYER_STATE.ALIVE,
      bladeCount = 22,
      aliveBladeCount = 0,
      reforgeRemain = 0.0,
    }, 0, 101.0)
    assert.is_false(hv.nodes.panel_reforge.Visible)
    assert.is_true(hv.nodes.label_bladeAlive.Visible)
    assert.are.equal("刀数 0/22", hv.nodes.label_bladeAlive.Text)

    hv:UpdateHud({
      state = Config.PLAYER_STATE.DEAD,
      bladeCount = 5,
      aliveBladeCount = 0,
      reforgeRemain = 2.5,
    }, 0, 102.0)
    assert.is_false(hv.nodes.panel_reforge.Visible)
  end)

  it("3a. 15s 支付暂停竞态与连续 600+ 帧 dt=1/60 step 数值稳定性", function()
    local respawnUpdates = 0
    local hud = HudController.new({ localUserId = "p1" })
    hud.signals.respawnState:subscribe(function()
      respawnUpdates = respawnUpdates + 1
    end)
    hud.signals.respawnTick:subscribe(function()
      respawnUpdates = respawnUpdates + 1
    end)

    hud:on_state_message({
      kind = "respawn_state",
      serverTime = 10.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 14.0,
      respawnTotal = 20.0,
      isPaused = true,
      pauseRemain = 15.0,
    })
    respawnUpdates = 0

    for _ = 1, 600 do
      hud:step(1 / 60)
    end
    local rs = hud.signals.respawnState:now()
    assert.is_near(5.0, rs.pauseRemain, 1e-4)
    assert.are.equal(14.0, rs.respawnRemain)
    assert.is_true(respawnUpdates > 0 and respawnUpdates <= 105)

    for _ = 1, 400 do
      hud:step(1 / 60)
    end
    assert.are.equal(0.0, rs.pauseRemain)
    assert.are.equal(14.0, rs.respawnRemain)
    local settledCount = respawnUpdates
    for _ = 1, 100 do
      hud:step(1 / 60)
    end
    assert.are.equal(settledCount, respawnUpdates)

    hud:on_state_message({
      kind = "respawn_state",
      serverTime = 25.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 2.0,
      respawnTotal = 20.0,
      isPaused = false,
      pauseRemain = 0.0,
    })
    respawnUpdates = 0
    for _ = 1, 180 do
      hud:step(1 / 60)
    end
    assert.are.equal(0.0, hud.signals.respawnState:now().respawnRemain)
    local afterZeroCount = respawnUpdates
    for _ = 1, 60 do
      hud:step(1 / 60)
    end
    assert.are.equal(afterZeroCount, respawnUpdates)

    local e = make_challenger_env()
    local r = ClientInit.start({ env = e.env })
    local hv = r.views.hud
    hv:PushFxEvent({ type = "red_name_enter", userId = "p1", nickname = "Hero" }, "p1", nil)
    assert.is_true(hv.nodes.panel_fxBanner.Visible)
    for _ = 1, 600 do
      hv:Step(nil, 1 / 60)
    end
    assert.is_false(hv.nodes.panel_fxBanner.Visible)
  end)

  it("3b. [Bug 复现] HudController:step 收到 NaN dt 时不得将复活与支付暂停倒计时清零", function()
    local hud = HudController.new({ localUserId = "p1" })
    hud:on_state_message({
      kind = "respawn_state",
      serverTime = 10.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 12.0,
      respawnTotal = 20.0,
      isPaused = true,
      pauseRemain = 15.0,
    })
    hud:step(0 / 0)
    local pausedSnap = hud.signals.respawnState:now()
    assert.is_near(15.0, pausedSnap.pauseRemain, 1e-6)
    assert.is_near(12.0, pausedSnap.respawnRemain, 1e-6)

    hud:on_state_message({
      kind = "respawn_state",
      serverTime = 11.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 12.0,
      respawnTotal = 20.0,
      isPaused = false,
      pauseRemain = 0.0,
    })
    hud:step(0 / 0)
    assert.is_near(12.0, hud.signals.respawnState:now().respawnRemain, 1e-6)
  end)

  it("4a. FX 防刷屏（100次碎刀/破冰 & 50次击杀）与全服榜大整数/nil/特殊字符/Destroy重建零残留", function()
    local e = make_challenger_env({ sw = 1920, sh = 1080, localUserId = 9007199254740993 })
    local r = ClientInit.start({
      env = e.env,
      showTips = function(msg, dur)
        e.tips[#e.tips + 1] = { msg = msg, dur = dur }
      end,
    })
    local hv = r.views.hud
    local lv = r.views.leaderboard
    local rv = r.views.respawn

    for i = 1, 100 do
      hv:PushFxEvent({ type = "blade_break", ownerId = 9007199254740993, remainingBlades = (i % 6) + 1 }, 9007199254740993, 10.0 + i * 0.007)
    end
    assert.are.equal(1, #e.tips)
    hv:PushFxEvent({ type = "blade_break", ownerId = 9007199254740993, remainingBlades = 2 }, 9007199254740993, 10.81)
    assert.are.equal(2, #e.tips)

    local baseTips = #e.tips
    for i = 1, 100 do
      hv:PushFxEvent({ type = "ice_break", killerId = 9007199254740993, rewardKind = "upgrade", rewardId = "blade_level" }, 9007199254740993, 20.0 + i * 0.005)
    end
    assert.are.equal(0, #e.tips - baseTips)

    baseTips = #e.tips
    for i = 1, 50 do
      hv:PushFxEvent({ type = "loot_drop_pickup", userId = 9007199254740993, rewardKind = "upgrade", rewardId = "blade_speed" }, 9007199254740993, 30.0 + i * 0.005)
      hv:PushFxEvent({ type = "loot_drop_pickup", userId = 9007199254740993, rewardKind = "held", rewardId = "Snowball" }, 9007199254740993, 30.0 + i * 0.005)
    end
    assert.are.equal(2, #e.tips - baseTips)

    baseTips = #e.tips
    for i = 1, 50 do
      hv:PushFxEvent({ type = "player_kill", killerId = 9007199254740993, isMutualKill = (i == 50) }, 9007199254740993, 40.0 + i * 0.01)
    end
    assert.are.equal(baseTips, #e.tips)
    assert.is_true(hv.nodes.panel_fxBanner.Visible)
    assert.are.equal("同归于尽！击杀对手", hv.nodes.label_fxBanner.Text)
    hv:Step(43.99, 1 / 60)
    assert.is_true(hv.nodes.panel_fxBanner.Visible)
    hv:Step(44.01, 1 / 60)
    assert.is_false(hv.nodes.panel_fxBanner.Visible)

    lv:Open("kill")
    lv:UpdateLeaderboards(Protocol.build_room_leaderboards_payload({
      killBoard = {},
      globalKillBoard = {},
    }), 9007199254740993)
    assert.is_true(lv.nodes.emptyHintLabel.Visible)
    assert.is_false(lv.nodes.listView.Visible)

    lv:UpdateLeaderboards(Protocol.build_room_leaderboards_payload({
      killBoard = {
        { rank = 1, userId = 9007199254740993, name = "Eggy%s%d\n<Boss>", score = 25, isLeader = true },
        { rank = 2, userId = nil, name = nil, score = 0 },
      },
      globalKillBoard = {
        { rank = 1, userId = 9007199254740993, score = 999 },
        { rank = 2, userId = 8888888888888888, score = 100 },
      },
    }), 9007199254740993)
    assert.is_true(lv.nodes.listView.Visible)
    assert.matches("Eggy%%s%%d", lv.nodes.rows[1].nameLabel.Text)
    assert.matches("%(你%)", lv.nodes.rows[1].nameLabel.Text)
    assert.are.equal("未知玩家", lv.nodes.rows[2].nameLabel.Text)

    lv:Open("respawn")
    local oldTabBtn = lv.nodes.tabs.kill.btn.root
    rv:UpdateRespawn({ visible = true, state = "Dead", respawnRemain = 5, respawnTotal = 10 }, { heldItem = "Snowball" })
    assert.is_true(rv.nodes.mask.Visible)

    ClientInit.Destroy()
    local r2 = ClientInit.start({ env = e.env })
    assert.is_false(r2.views.leaderboard:IsOpen())
    assert.are.equal("kill", r2.views.leaderboard._activeTab)
    assert.are.equal("room", r2.views.leaderboard._activeScope)
    assert.is_nil(r2.views.leaderboard._lastBoardState)
    assert.is_false(r2.views.respawn.nodes.mask.Visible)
    assert.is_nil(r2.views.respawn._lastHudStats)
    assert.is_false(r2.views.hud.nodes.panel_fxBanner.Visible)
    oldTabBtn.OnClicked:Fire("p1")
    assert.are.equal("kill", r2.views.leaderboard._activeTab)
  end)

  it("4b. [Bug 复现] 榜单出现非整数 score 时 UpdateLeaderboards 与 UpdateMiniBoard 不得因 %d 格式化崩溃", function()
    local e = make_challenger_env({ sw = 1280, sh = 720, localUserId = "u1" })
    local r = ClientInit.start({ env = e.env })
    r.views.leaderboard:Open("kill")
    local boardPayload = Protocol.build_room_leaderboards_payload({
      killBoard = {
        { rank = 1, userId = "u1", name = "Alpha", score = 12.5, isLeader = true },
      },
    })
    r.views.leaderboard:UpdateLeaderboards(boardPayload, "u1")
    r.views.hud:UpdateMiniBoard(nil, boardPayload, "u1")
    assert.matches("12", r.views.leaderboard.nodes.rows[1].scoreLabel.Text)
  end)

  it("5. 无 Destroy 连续多次 Init.start（多分辨率模块化宿主热切换）互不污染、缺失 BattleButton 兼容且每帧 0 次 FindFirstChild", function()
    local eFirst = make_challenger_env({ omitBattleButton = true, sw = 1920, sh = 1080 })
    local rFirst = ClientInit.start({ env = eFirst.env })
    assert.is_not_nil(rFirst.views)
    assert.are.equal(1, #eFirst.coreGuiCalls)

    eFirst.startRuntimeTracking()
    eFirst.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 4,
      bladeCount = 5,
      aliveBladeCount = 4,
      health = 100,
      maxHealth = 120,
      heldItem = Config.HELD_ITEM.SNOWBALL,
      canUseHeldItem = true,
      caps = {},
    })
    eFirst.frameSignal:Fire()
    assert.are.equal(0, eFirst.getRuntimeFindCount())

    local eMod = make_challenger_env({ omitBattleButton = true, sw = 2340, sh = 1080 })
    local rMod = ClientInit.start({ env = eMod.env })
    assert.is_not_nil(rMod.views)
    assert.are.equal(0, #eFirst.rootNode.children)
    assert.are.equal(0, eFirst.stateSignal.activeCount())
    assert.are.equal(0, eFirst.fxSignal.activeCount())
    assert.are.equal(0, eFirst.frameSignal.activeCount())

    eFirst.stateSignal:Fire({ kind = "hud_stats", bladeLevel = 9 })
    assert.is_nil(rMod.hud.signals.hudStats:now())

    eMod.startRuntimeTracking()
    eMod.stateSignal:Fire({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 6,
      bladeCount = 7,
      aliveBladeCount = 5,
      health = 150,
      maxHealth = 200,
      heldItem = Config.HELD_ITEM.TELEPORT,
      canUseHeldItem = true,
      caps = {},
    })
    for f = 1, 60 do
      eMod.setNow(100.0 + f / 60)
      eMod.frameSignal:Fire()
    end
    assert.are.equal(0, eMod.getRuntimeFindCount())

    local eThird = make_challenger_env({ sw = 1280, sh = 720 })
    local rThird = ClientInit.start({ env = eThird.env })
    assert.is_not_nil(rThird.views)
    assert.are.equal(0, #eMod.rootNode.children)
    assert.are.equal(0, eMod.stateSignal.activeCount())
    assert.are.equal(0, eMod.frameSignal.activeCount())
  end)

  it("6. 11 把满配刀数 HUD 在 4:3/16:10/16:9/19:9/20:9 及运行期自由比例缩放下零重叠、零裁剪、零动态新建节点", function()
    local function assert_11_slots_clean(hv, tag)
      local panel = hv.nodes.panel_hudRing
      local innerW = panel.Size.x
      local innerH = panel.Size.y
      assert.are.equal("刀数 11/11", hv.nodes.label_bladeAlive.Text)
      assert.is_true(hv.nodes.label_bladeAlive.Visible)

      local centerPanel = hv.nodes.panel_hudCenter
      local centerRc = rect_from_node(centerPanel)
      assert.is_true(centerRc.x1 >= -1e-4 and centerRc.x2 <= innerW + 1e-4, tag .. " panel_hudCenter X 越界")
      assert.is_true(centerRc.y1 >= -1e-4 and centerRc.y2 <= innerH + 1e-4, tag .. " panel_hudCenter Y 越界")
      local aliveRc = rect_from_node(hv.nodes.label_bladeAlive)
      assert.is_true(aliveRc.x1 >= -1e-4 and aliveRc.x2 <= centerPanel.Size.x + 1e-4, tag .. " label_bladeAlive X 越界")
      assert.is_true(aliveRc.y1 >= -1e-4 and aliveRc.y2 <= centerPanel.Size.y + 1e-4, tag .. " label_bladeAlive Y 越界")

      local half = innerW * 0.5
      for i = 1, 11 do
        local slot = hv.nodes.bladeSlots[i]
        assert.is_not_nil(slot, tag .. " 缺少刀槽 " .. tostring(i))
        assert.is_true(slot.Visible, tag .. " 刀槽未显示 " .. tostring(i))
        local radius = math.sqrt((slot.Position.x - half)^2 + (slot.Position.y - half)^2)
        local innerRadius = radius - slot.Size.y * 0.5
        local outerCorner = math.sqrt((radius + slot.Size.y * 0.5)^2 + (slot.Size.x * 0.5)^2)
        assert.is_true(slot.Size.x > 0 and slot.Size.y > 0, tag .. " 刀槽尺寸非正 " .. tostring(i))
        assert.is_true(outerCorner <= half + 1e-4, tag .. " 旋转外角越界 " .. i)
        assert.is_true(innerRadius > hv.nodes.bar_hp.Size.x * 0.5, tag .. " 刻度侵入生命环 " .. i)
        assert.is_near((i - 1) * 360 / 11, slot.Rotation, 0.001)
        assert.is_true(slot.Size.x < 2 * innerRadius * math.sin(math.pi / 11), tag .. " 相邻刻度重叠 " .. i)
      end
    end

    local maxHudStats = {
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 11,
      bladeMaxDur = 110,
      bladeCount = 11,
      aliveBladeCount = 11,
      bladeLength = 11.0,
      bladeSpeedDeg = 330,
      walkSpeed = 16.8,
      health = 1000,
      maxHealth = 1000,
      killCount = 5,
    }

    local ratios = {
      { name = "4:3",   sw = 1024, sh = 768 },
      { name = "16:10", sw = 1440, sh = 900 },
      { name = "16:9",  sw = 1920, sh = 1080 },
      { name = "19:9",  sw = 2280, sh = 1080 },
      { name = "20:9",  sw = 2400, sh = 1080 },
    }
    for _, rSpec in ipairs(ratios) do
      local e = make_challenger_env({ sw = rSpec.sw, sh = rSpec.sh })
      local r = ClientInit.start({ env = e.env })
      local countAfterInit = #e.createdUnits
      r.views.hud:UpdateHud(maxHudStats, 2047, 100.0)
      assert.are.equal(countAfterInit, #e.createdUnits, rSpec.name .. " UpdateHud 不得动态新建节点")
      assert_11_slots_clean(r.views.hud, rSpec.name)
    end

    local eDyn = make_challenger_env({ sw = 1920, sh = 1080 })
    local rDyn = ClientInit.start({ env = eDyn.env })
    local countBeforeResize = #eDyn.createdUnits
    rDyn.views.hud:UpdateHud(maxHudStats, 2047, 100.0)
    local freeSizes = {
      { 1024, 768 },
      { 1366, 768 },
      { 1440, 900 },
      { 2280, 1080 },
      { 2400, 1080 },
      { 1180, 820 },
    }
    for _, sz in ipairs(freeSizes) do
      rDyn.views.hud:ApplyLayout(sz[1], sz[2])
      assert.are.equal(countBeforeResize, #eDyn.createdUnits, "自由比例缩放不得动态新建节点")
      assert_11_slots_clean(rDyn.views.hud, tostring(sz[1]) .. "x" .. tostring(sz[2]))
    end
  end)

  it("7. 商城永久强化条目、步进文案与上限状态准确反映 v1.2 数值", function()
    local e = make_challenger_env({ sw = 1920, sh = 1080 })
    local r = ClientInit.start({ env = e.env })
    local shop = r.views.respawn
    assert.is_not_nil(shop)

    shop:UpdateRespawn({
      visible = true,
      state = Config.PLAYER_STATE.ALIVE,
      respawnRemain = 8.0,
      gold = 500,
      permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
      shopItems = {},
    }, {
      bladeLevel = 0,
      bladeCount = 2,
      bladeSpeedDeg = 60,
      bladeLength = 2.0,
      walkSpeed = Config.BASE_WALK_SPEED,
      maxHealth = 500,
    })
    local baseCards = shop.nodes.shopCards
    assert.are.equal("初始：Lv.0 10/210", baseCards[Config.GOODS_ID.PERM_LV].totalLabel.Text)
    assert.are.equal("初始：Lv.0 2/22", baseCards[Config.GOODS_ID.PERM_CNT].totalLabel.Text)
    assert.are.equal("初始：Lv.0 60/360°/s", baseCards[Config.GOODS_ID.PERM_SPD].totalLabel.Text)
    assert.are.equal("初始：Lv.0 2.0/12.0m", baseCards[Config.GOODS_ID.PERM_LEN].totalLabel.Text)
    assert.are.equal("初始：Lv.0 100%/300%", baseCards[Config.GOODS_ID.PERM_MOVE].totalLabel.Text)
    assert.are.equal("初始：Lv.0 500/2500", baseCards[Config.GOODS_ID.PERM_HP].totalLabel.Text)
    assert.are.equal("本局战绩：0 击杀 · Lv.0 · 2 把刀", shop.nodes.summaryLabel.Text)

    shop:UpdateRespawn({
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      gold = 500,
      permStats = { lv = 1, cnt = 1, spd = 1, len = 1, move = 1, hp = 1 },
      runStats = { lv = 2, cnt = 2, spd = 2, len = 2, move = 2, hp = 2 },
      shopItems = {},
    }, {
      bladeLevel = 4,
      bladeCount = 5,
      bladeSpeedDeg = 120,
      bladeLength = 4.0,
      walkSpeed = 7.8,
      maxHealth = 800,
    })

    local cards = shop.nodes.shopCards
    assert.are.equal("刀攻", cards[Config.GOODS_ID.PERM_LV].nameLabel.Text)
    assert.are.equal("刀数", cards[Config.GOODS_ID.PERM_CNT].nameLabel.Text)
    assert.are.equal("转速", cards[Config.GOODS_ID.PERM_SPD].nameLabel.Text)
    assert.are.equal("刀长", cards[Config.GOODS_ID.PERM_LEN].nameLabel.Text)
    assert.are.equal("移速", cards[Config.GOODS_ID.PERM_MOVE].nameLabel.Text)
    assert.are.equal("生命上限", cards[Config.GOODS_ID.PERM_HP].nameLabel.Text)
    assert.are.equal("减时卡", cards[Config.GOODS_ID.RESPAWN_CHARM].nameLabel.Text)

    assert.are.equal("初始刀数永久+1", cards[Config.GOODS_ID.PERM_CNT].tierLabel.Text)
    assert.are.equal("初始转速永久+15°", cards[Config.GOODS_ID.PERM_SPD].tierLabel.Text)
    assert.are.equal("初始刀长永久+0.5m", cards[Config.GOODS_ID.PERM_LEN].tierLabel.Text)
    assert.are.equal("初始移速永久+10%", cards[Config.GOODS_ID.PERM_MOVE].tierLabel.Text)
    assert.are.equal("初始生命永久+100", cards[Config.GOODS_ID.PERM_HP].tierLabel.Text)

    assert.are.equal("初始：Lv.1 20/210", cards[Config.GOODS_ID.PERM_LV].totalLabel.Text)
    assert.are.equal("阵亡前：Lv.4 50/210", cards[Config.GOODS_ID.PERM_LV].preDeathLabel.Text)
    assert.are.equal("初始：Lv.1 3/22", cards[Config.GOODS_ID.PERM_CNT].totalLabel.Text)
    assert.are.equal("阵亡前：Lv.3 5/22", cards[Config.GOODS_ID.PERM_CNT].preDeathLabel.Text)
    assert.are.equal("初始：Lv.1 75/360°/s", cards[Config.GOODS_ID.PERM_SPD].totalLabel.Text)
    assert.are.equal("阵亡前：Lv.4 120/360°/s", cards[Config.GOODS_ID.PERM_SPD].preDeathLabel.Text)
    assert.are.equal("初始：Lv.1 2.5/12.0m", cards[Config.GOODS_ID.PERM_LEN].totalLabel.Text)
    assert.are.equal("阵亡前：Lv.4 4.0/12.0m", cards[Config.GOODS_ID.PERM_LEN].preDeathLabel.Text)
    assert.are.equal("初始：Lv.1 110%/300%", cards[Config.GOODS_ID.PERM_MOVE].totalLabel.Text)
    assert.are.equal("阵亡前：Lv.3 130%/300%", cards[Config.GOODS_ID.PERM_MOVE].preDeathLabel.Text)
    assert.are.equal("初始：Lv.1 600/2500", cards[Config.GOODS_ID.PERM_HP].totalLabel.Text)
    assert.are.equal("阵亡前：Lv.3 800/2500", cards[Config.GOODS_ID.PERM_HP].preDeathLabel.Text)

    shop.ctx.getGoodsQuote = function(goodsId)
      if goodsId == Config.GOODS_ID.PERM_CNT then return { amount = 60, currency = "gold" } end
      if goodsId == Config.GOODS_ID.KEEP_RESPAWN then return { amount = 100, currency = "gold" } end
      if goodsId == Config.GOODS_ID.COIN_RESPAWN then return { amount = 20, currency = "gallery" } end
      return nil
    end
    shop:UpdateRespawn({
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 7.0,
      permStats = { lv = Config.MAX_PERM_STEPS, cnt = Config.MAX_PERM_STEPS - 1, spd = 1, len = 1, move = 1, hp = 1 },
      runStats = { lv = 2, cnt = 2, spd = 2, len = 2, move = 2, hp = 2 },
      shopItems = {},
    })
    assert.are.equal("初始：Lv.20 210/210", cards[Config.GOODS_ID.PERM_LV].totalLabel.Text)
    assert.are.equal("阵亡前：Lv.4 50/210", cards[Config.GOODS_ID.PERM_LV].preDeathLabel.Text)
    assert.are.equal("已购满", cards[Config.GOODS_ID.PERM_LV].buyLabel.Text)
    assert.are.equal("购买", cards[Config.GOODS_ID.PERM_CNT].buyLabel.Text)
    assert.is_true(cards[Config.GOODS_ID.PERM_CNT].priceLabel.Visible)
    assert.are.equal("60", cards[Config.GOODS_ID.PERM_CNT].priceLabel.Text)
    assert.are.equal(UiStyle.STYLE.ASSET_GOLD_BEAN, cards[Config.GOODS_ID.PERM_CNT].priceIcon.Image)
    assert.is_false(cards[Config.GOODS_ID.PERM_LV].priceIcon.Visible)
    assert.are.equal("保级复活", shop.nodes.keepTitleLabel.Text)
    assert.are.equal("立即复活", shop.nodes.coinTitleLabel.Text)
    assert.are.equal("100", shop.nodes.keepPriceLabel.Text)
    assert.are.equal("20", shop.nodes.coinPriceLabel.Text)
    assert.are.equal(UiStyle.STYLE.ASSET_GALLERY_COIN, shop.nodes.coinIcon.Image)
    assert.are.equal(UiStyle.STYLE.ASSET_GOLD_BEAN, shop.nodes.keepIcon.Image)
  end)

  it("Bootstrap 复活商城价格查询失败后进入 10 次退避冷却，恢复读取后支持报价切换即时更新", function()
    local targetGoodsId = Config.GOODS_ID.PERM_LV
    local targetInfoCalls = 0
    local goodsCalls = 0
    local ready = false
    local useGallery = false
    local CurrencyType = RelayoutEnv.CURRENCY_TYPE
    local cs = {
      GetGoodsInfo = function(_, id)
        if id == targetGoodsId then
          targetInfoCalls = targetInfoCalls + 1
          if ready then
            if useGallery then
              return { Price = { [CurrencyType.GALLERY] = 7 } }
            end
            return { Price = { [CurrencyType.GOLD] = 5 } }
          end
          return nil
        end
        return { Price = { [CurrencyType.GOLD] = 10 } }
      end,
      GetGoods = function(_)
        goodsCalls = goodsCalls + 1
        return {}
      end,
    }

    local fx = RelayoutEnv.make_relayout_env({
      sw = 1922,
      sh = 1080,
      playerState = Config.PLAYER_STATE.DEAD,
      commodityService = cs,
    })
    ClientInit.Init({ env = fx.env })

    local zeroPerm = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }
    local preDeath = Protocol.normalize_pre_death_stats(nil, zeroPerm, nil)
    local stepIdx = 0
    local function push_respawn_update()
      stepIdx = stepIdx + 1
      fx.stateSignal:Fire({
        kind = "respawn_state",
        serverTime = 100.0 + stepIdx * 0.1,
        visible = true,
        state = Config.PLAYER_STATE.DEAD,
        respawnRemain = 20.0 - stepIdx * 0.5,
        respawnTotal = 20.0,
        displaySeconds = math.max(1, 20 - stepIdx),
        respawnCount = 1,
        permRespawnCharmCount = 0,
        permStats = zeroPerm,
        preDeathStats = preDeath,
      })
    end

    local ok, err = pcall(function()
      push_respawn_update()
      assert.are.equal("购买", fx.byName["label_shopBtn_" .. targetGoodsId].Text)
      assert.are.equal(1, targetInfoCalls)
      assert.are.equal(1, goodsCalls)

      for _ = 1, 10 do
        push_respawn_update()
        assert.are.equal("购买", fx.byName["label_shopBtn_" .. targetGoodsId].Text)
      end
      assert.are.equal(1, targetInfoCalls)
      assert.are.equal(1, goodsCalls)

      ready = true
      push_respawn_update()
      assert.are.equal("购买", fx.byName["label_shopBtn_" .. targetGoodsId].Text)
      assert.is_true(fx.byName["label_priceAmount_" .. targetGoodsId].Visible)
      assert.are.equal("5", fx.byName["label_priceAmount_" .. targetGoodsId].Text)
      assert.are.equal(UiStyle.STYLE.ASSET_GOLD_BEAN, fx.byName["img_priceIcon_" .. targetGoodsId].Image)
      assert.are.equal(2, targetInfoCalls)

      useGallery = true
      push_respawn_update()
      assert.are.equal("7", fx.byName["label_priceAmount_" .. targetGoodsId].Text)
      assert.are.equal(UiStyle.STYLE.ASSET_GALLERY_COIN, fx.byName["img_priceIcon_" .. targetGoodsId].Image)
      assert.are.equal(3, targetInfoCalls)
    end)

    ClientInit.Destroy()
    assert.is_true(ok, tostring(err))
  end)

  it("Bootstrap 复活商城按 GoodsInfo.Price 的 CurrencyType 键显示编辑器配置的币种", function()
    local CurrencyType = RelayoutEnv.CURRENCY_TYPE
    local cs = {
      GetGoodsInfo = function(_, id)
        if id == Config.GOODS_ID.COIN_RESPAWN then
          return { Price = { [CurrencyType.GOLD] = 100 } }
        elseif id == Config.GOODS_ID.KEEP_RESPAWN then
          return { Price = { [CurrencyType.GALLERY] = 5 } }
        end
        return nil
      end,
    }
    local fx = RelayoutEnv.make_relayout_env({
      sw = 1922,
      sh = 1080,
      playerState = Config.PLAYER_STATE.DEAD,
      commodityService = cs,
    })
    ClientInit.Init({ env = fx.env })

    local zeroPerm = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }
    local ok, err = pcall(function()
      fx.stateSignal:Fire({
        kind = "respawn_state",
        serverTime = 120.0,
        visible = true,
        state = Config.PLAYER_STATE.DEAD,
        respawnRemain = 12.0,
        respawnTotal = 12.0,
        displaySeconds = 12,
        respawnCount = 1,
        permRespawnCharmCount = 0,
        permStats = zeroPerm,
        preDeathStats = Protocol.normalize_pre_death_stats(nil, zeroPerm, nil),
      })

      local coinIconName = "img_priceIcon_" .. Config.GOODS_ID.COIN_RESPAWN
      local keepIconName = "img_priceIcon_" .. Config.GOODS_ID.KEEP_RESPAWN
      assert.are.equal("立即复活", fx.byName.label_coinCardTitle.Text)
      assert.are.equal("保级复活", fx.byName.label_keepCardTitle.Text)
      assert.are.equal(UiStyle.STYLE.ASSET_GOLD_BEAN, fx.byName[coinIconName].Image)
      assert.are.equal(UiStyle.STYLE.ASSET_GALLERY_COIN, fx.byName[keepIconName].Image)
      assert.is_true(fx.byName[coinIconName].Visible)
      assert.is_true(fx.byName[keepIconName].Visible)
      assert.are.equal("100", fx.byName["label_priceAmount_" .. Config.GOODS_ID.COIN_RESPAWN].Text)
      assert.are.equal("5", fx.byName["label_priceAmount_" .. Config.GOODS_ID.KEEP_RESPAWN].Text)
    end)

    ClientInit.Destroy()
    assert.is_true(ok, tostring(err))
  end)
end)
