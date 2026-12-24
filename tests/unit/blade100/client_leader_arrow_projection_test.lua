local Config = require("common.kernel.api").Config
local UiLayout = require("client.ui_kit.api").UiLayout
local ClientInit = require("client.app.api").Bootstrap

local function make_signal()
  local cbs = {}
  return {
    Connect = function(_, fn)
      cbs[#cbs + 1] = fn
      local idx = #cbs
      return { Disconnect = function() cbs[idx] = nil end }
    end,
    Fire = function(_, ...)
      for _, fn in pairs(cbs) do
        fn(...)
      end
    end,
  }
end

local function make_eui_node(className, props)
  local data = {
    ClassName = className,
    Name = (props and props.Name) or className,
    Visible = true,
    Disabled = false,
    Opacity = 1.0,
    Rotation = 0.0,
    Position = { x = 0, y = 0 },
    Size = { x = 0, y = 0 },
    Text = "",
    FontSize = 14,
    OnClicked = make_signal(),
    OnTouchBegan = make_signal(),
    OnTouchEnded = make_signal(),
  }
  for k, v in pairs(props or {}) do
    data[k] = v
  end
  local node = {}
  function node:RemoveFromParent() data.removed = true end
  function node:PlayAnimation() end
  function node:StopAnimation() end
  return setmetatable(node, {
    __index = function(_, key) return data[key] end,
    __newindex = function(_, key, val) data[key] = val end,
  })
end

local function rect_from_node(node, rotatedSquare)
  local px = node.Position and node.Position.x or 0
  local py = node.Position and node.Position.y or 0
  local w = node.Size and node.Size.x or 0
  local h = node.Size and node.Size.y or 0
  local hw, hh = w * 0.5, h * 0.5
  if rotatedSquare then
    local rad = math.rad(node.Rotation or 0)
    local c = math.abs(math.cos(rad))
    local s = math.abs(math.sin(rad))
    local rw = hw * c + hh * s
    local rh = hw * s + hh * c
    hw, hh = rw, rh
  end
  return { x1 = px - hw, y1 = py - hh, x2 = px + hw, y2 = py + hh }
end

local function rects_overlap(a, b, eps)
  local tol = eps or 1e-3
  return (a.x1 < b.x2 - tol) and (a.x2 > b.x1 + tol)
    and (a.y1 < b.y2 - tol) and (a.y2 > b.y1 + tol)
end

local function circle_to_rect(c)
  return { x1 = c.cx - c.radius, y1 = c.cy - c.radius, x2 = c.cx + c.radius, y2 = c.cy + c.radius }
end

local function make_projection_env(opts)
  opts = opts or {}
  local drW = opts.drW or 1920
  local drH = opts.drH or 1080
  local vpW = opts.vpW or drW
  local vpH = opts.vpH or drH
  local convertMode = opts.convertMode or "engine"
  local convertCalls = 0
  local deviceResolutionCalls = 0
  local viewportSizeReads = 0
  local projectedAtX = {}
  local screenPt = { x = vpW * 0.85, y = vpH * 0.25, z = 12.0 }

  local byName = {}
  local rootNode = make_eui_node("EUILayout", { Name = "Root", Size = { x = drW, y = drH } })
  local frameSignal = make_signal()
  local localChar = {
    pos = { x = 0.0, y = 2.0, z = 0.0 },
    attrs = {
      B_State = Config.PLAYER_STATE.ALIVE, B_AnchorTime = 0.0, B_AnchorTheta = 0.0,
      B_Omega = math.rad(90), B_Count = 3, B_Len = 3.0, B_Level = 1, B_Mask = 7,
      B_InvulnerableEnd = 0.0, B_IsLeader = false,
    },
    GetPosition = function(self) return self.pos end,
    GetAttribute = function(self, k) return self.attrs[k] end,
    EnableFresnelEffect = function() end,
  }
  local leaderChar = {
    pos = { x = 60.0, y = 2.0, z = 0.0 },
    attrs = {
      B_State = Config.PLAYER_STATE.ALIVE, B_AnchorTime = 0.0, B_AnchorTheta = 0.0,
      B_Omega = math.rad(90), B_Count = 3, B_Len = 3.0, B_Level = 1, B_Mask = 7,
      B_InvulnerableEnd = 0.0, B_IsLeader = true,
    },
    GetPosition = function(self) return self.pos end,
    GetAttribute = function(self, k) return self.attrs[k] end,
    EnableFresnelEffect = function() end,
  }
  local euiManager = {
    GetRootNode = function() return rootNode end,
    GetDeviceResolution = function()
      deviceResolutionCalls = deviceResolutionCalls + 1
      return { x = drW, y = drH }
    end,
  }
  local localPlayer = {
    UserId = "p1",
    Character = localChar,
    PlayerGui = { ScreenGui = { ShowTips = function() end }, EuiManager = euiManager },
  }
  local leaderPlayer = { UserId = "leader_1", Character = leaderChar }

  local cameraService = setmetatable({
    WorldToScreenPoint = function(_, point)
      projectedAtX[point.x] = (projectedAtX[point.x] or 0) + 1
      local onScreen = (screenPt.z or 0) > 0
        and screenPt.x >= 0 and screenPt.x <= vpW and screenPt.y >= 0 and screenPt.y <= vpH
      return { x = screenPt.x, y = screenPt.y, z = screenPt.z }, onScreen
    end,
  }, {
    __index = function(_, key)
      if key == "ViewportSize" then
        viewportSizeReads = viewportSizeReads + 1
        return { x = vpW, y = vpH }
      end
      return nil
    end,
  })

  local userInputService = { InputBegan = make_signal() }
  if convertMode == "engine" then
    function userInputService:ConvertScreenToUIPosition(pos)
      convertCalls = convertCalls + 1
      local sx = pos.x or pos.X
      local sy = pos.y or pos.Y
      return { x = sx * (drW / vpW), y = (vpH - sy) * (drH / vpH) }
    end
  elseif convertMode == "error" then
    function userInputService:ConvertScreenToUIPosition()
      convertCalls = convertCalls + 1
      error("ConvertScreenToUIPosition unavailable")
    end
  elseif convertMode == "nan" then
    function userInputService:ConvertScreenToUIPosition()
      convertCalls = convertCalls + 1
      return { x = 0 / 0, y = 0 / 0 }
    end
  end

  local services = {
    World = {
      GetServerTime = function() return 10.0 end,
      CreateUnit = function(_, className, desc)
        if className == "RenderUnit" then
          return { ModelVisible = false, Scale = nil, PivotTo = function() end }
        end
        local node = make_eui_node(className, desc)
        if node.Name then
          byName[node.Name] = node
        end
        return node
      end,
    },
    Players = {
      LocalPlayer = localPlayer,
      GetPlayers = function() return { localPlayer, leaderPlayer } end,
      GetPlayerByUserId = function(_, uid)
        return uid == "p1" and localPlayer or (uid == "leader_1" and leaderPlayer or nil)
      end,
    },
    CameraService = cameraService,
    StarterGui = { SetCoreGuiEnabled = function() end },
    UserInputService = userInputService,
    RunService = { FrameUpdate = frameSignal },
    CommodityService = { ShowGoodsPurchasePanel = function() end },
  }

  local env = {
    Enums = {
      CoreGuiType = { RollButton = 1, RushButton = 2, LiftButton = 3 },
      KeyCode = { E = "E" },
      TextFontType = { YUANTI_BOLD = "YUANTI_BOLD", HKXZYT_W9_GB = "HKXZYT_W9_GB" },
      EUITextHorizontalAlignment = { Left = "Left", Center = "Center", Right = "Right" },
      EUITextVerticalAlignment = { Top = "Top", Center = "Center", Bottom = "Bottom" },
      EUIProgressDirection = { Normal = "Normal", Reverse = "Reverse" },
      EUIScrollDirection = { Vertical = "Vertical" },
      EUIListviewGravity = { Left = "Left" },
    },
    Vector2 = { New = function(x, y) return { x = x, y = y } end },
    Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
    Vector4 = { New = function(x, y, z, w) return { x = x, y = y, z = z, w = w } end },
    Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end },
    CFrame = {
      New = function(p) return { x = p.x, y = p.y, z = p.z } end,
      LookAlong = function(p, d) return { pos = p, dir = d } end,
    },
    game = {
      GetService = function(_, name) return services[name] end,
    },
  }

  return {
    env = env,
    byName = byName,
    frameSignal = frameSignal,
    getConvertCalls = function() return convertCalls end,
    getDeviceResolutionCalls = function() return deviceResolutionCalls end,
    getViewportSizeReads = function() return viewportSizeReads end,
    getProjectionCallsAtX = function(x) return projectedAtX[x] or 0 end,
    resetCounts = function()
      deviceResolutionCalls = 0
      viewportSizeReads = 0
      projectedAtX = {}
    end,
    setScreenPoint = function(sx, sy, sz)
      screenPt.x, screenPt.y, screenPt.z = sx, sy, sz
    end,
    setLeaderPos = function(x, y, z)
      leaderChar.pos.x, leaderChar.pos.y, leaderChar.pos.z = x, y, z
    end,
    setResolutions = function(newDrW, newDrH, newVpW, newVpH)
      drW, drH = newDrW, newDrH
      vpW, vpH = newVpW or newDrW, newVpH or newDrH
    end,
  }
end

local function assert_arrow_and_dist_safe(arrowNode, distNode, layout, tag)
  local arrowRect = rect_from_node(arrowNode, true)
  local distRect = rect_from_node(distNode, false)
  local z = layout.zones
  local jumpCoreRect = circle_to_rect(z.jumpCore)
  local rollCoreRect = circle_to_rect(z.rollCore)
  local safeBottom = layout.safeBottom or 0
  for _, pair in ipairs({ { "arrow", arrowRect }, { "dist", distRect } }) do
    local name, rc = pair[1], pair[2]
    assert.is_true(rc.x1 >= layout.safeX - 1e-3, tag .. " " .. name .. " 左越安全边距")
    assert.is_true(rc.x2 <= layout.sw - layout.safeX + 1e-3, tag .. " " .. name .. " 右越安全边距")
    assert.is_true(rc.y2 <= layout.topSafeY + 1e-3, tag .. " " .. name .. " 上越顶部安全线")
    assert.is_true(rc.y1 >= safeBottom - 1e-3, tag .. " " .. name .. " 下越底部安全边距")
    assert.is_false(rects_overlap(rc, z.joystick), tag .. " " .. name .. " 重叠左下摇杆")
    assert.is_false(rects_overlap(rc, z.jump), tag .. " " .. name .. " 重叠右下操作凹角")
    assert.is_false(rects_overlap(rc, jumpCoreRect), tag .. " " .. name .. " 重叠跳跃键")
    assert.is_false(rects_overlap(rc, rollCoreRect), tag .. " " .. name .. " 重叠滚动键")
    assert.is_false(rects_overlap(rc, z.topLeftSys), tag .. " " .. name .. " 重叠左上系统栏")
    assert.is_false(rects_overlap(rc, z.topRightSys), tag .. " " .. name .. " 重叠右上系统栏")
  end
end

describe("Issue #58 榜首追踪箭头 3D->UI 坐标系统一与多画幅凹角裁剪", function()
  after_each(function()
    pcall(ClientInit.Destroy)
  end)

  it("分叉分辨率下优先使用 ConvertScreenToUIPosition，四象限/主轴/相机背后(z<0)方位与旋转精准无漂移", function()
    local drW, drH, vpW, vpH = 2402, 1080, 1254, 564
    local fx = make_projection_env({ drW = drW, drH = drH, vpW = vpW, vpH = vpH, convertMode = "engine" })
    ClientInit.start({ env = fx.env })

    local arrow = fx.byName.img_leaderArrow
    local distBg = fx.byName.bg_leaderArrowDist
    local distLabel = fx.byName.label_leaderArrowDist
    local layout = UiLayout.Compute(drW, drH)

    fx.setLeaderPos(0.0, 2.0, -60.0)
    fx.setScreenPoint(vpW * 0.5, 20.0, 15.0)
    fx.frameSignal:Fire()
    assert.is_true(fx.getConvertCalls() >= 1)
    assert.is_true(arrow.Visible)
    assert.is_near(drW * 0.5, arrow.Position.x, 1.5)
    assert.is_true(arrow.Position.y > drH * 0.5)
    assert.is_near(-90.0, arrow.Rotation, 1.0)
    assert.are.equal("60m", distLabel.Text)
    assert_arrow_and_dist_safe(arrow, distBg, layout, "20:9_top")

    fx.setScreenPoint(vpW * 0.5, vpH - 20.0, 15.0)
    fx.frameSignal:Fire()
    local survival = layout.hud.statusCapsuleArea
    local pad = 46 * layout.scale
    assert.is_true(arrow.Position.x <= survival.x1 - pad + 1.5 or arrow.Position.x >= survival.x2 + pad - 1.5)
    assert.is_true(arrow.Position.y < layout.zones.centerClear.y1)
    assert.is_near(90.0, arrow.Rotation, 1.0)
    assert_arrow_and_dist_safe(arrow, distBg, layout, "20:9_bottom")

    fx.setScreenPoint(1500.0, -80.0, 20.0)
    fx.frameSignal:Fire()
    assert.is_true(arrow.Position.x > drW * 0.5)
    assert.is_true(arrow.Position.y > drH * 0.5)
    assert.is_true(arrow.Rotation < 0 and arrow.Rotation > -90)
    assert_arrow_and_dist_safe(arrow, distBg, layout, "20:9_topRight_offscreen")

    fx.setScreenPoint(vpW * 0.85, vpH * 0.2, -12.0)
    fx.frameSignal:Fire()
    assert.is_true(arrow.Position.x < drW * 0.5)
    assert.is_true(arrow.Position.y < drH * 0.5)
    assert.is_true(arrow.Rotation > 90 and arrow.Rotation < 180)
    assert_arrow_and_dist_safe(arrow, distBg, layout, "20:9_behind_camera")
  end)

  it("ConvertScreenToUIPosition 缺失或抛错时按比例缩放与 Y 轴翻转兜底，与引擎路径像素级一致", function()
    local cases = {
      { drW = 2402, drH = 1080, vpW = 1280, vpH = 720 },
      { drW = 1920, drH = 1441, vpW = 1185, vpH = 889 },
    }
    local samplePoints = {
      { 0.90, 0.15, 10.0 },
      { 0.10, 0.15, 10.0 },
      { 0.90, 0.85, 10.0 },
      { 0.10, 0.85, 10.0 },
      { 0.50, 0.05, 10.0 },
      { 0.50, 0.95, 10.0 },
      { 1.25, -0.15, 10.0 },
      { -0.20, 1.20, 10.0 },
      { 0.80, 0.25, -8.0 },
      { 0.20, 0.75, -8.0 },
    }

    for _, cfg in ipairs(cases) do
      local function collect(mode)
        local fx = make_projection_env({
          drW = cfg.drW, drH = cfg.drH, vpW = cfg.vpW, vpH = cfg.vpH, convertMode = mode,
        })
        ClientInit.start({ env = fx.env })
        local out = {}
        for i, sp in ipairs(samplePoints) do
          fx.setScreenPoint(cfg.vpW * sp[1], cfg.vpH * sp[2], sp[3])
          fx.frameSignal:Fire()
          out[i] = {
            ax = fx.byName.img_leaderArrow.Position.x,
            ay = fx.byName.img_leaderArrow.Position.y,
            rot = fx.byName.img_leaderArrow.Rotation,
            dx = fx.byName.bg_leaderArrowDist.Position.x,
            dy = fx.byName.bg_leaderArrowDist.Position.y,
          }
        end
        local calls = fx.getConvertCalls()
        ClientInit.Destroy()
        return out, calls
      end

      local engineOut, engineCalls = collect("engine")
      local missingOut, missingCalls = collect("missing")
      local errorOut, errorCalls = collect("error")
      local nanOut, nanCalls = collect("nan")
      assert.is_true(engineCalls >= #samplePoints)
      assert.are.equal(0, missingCalls)
      assert.is_true(errorCalls >= #samplePoints)
      assert.is_true(nanCalls >= #samplePoints)

      for i = 1, #samplePoints do
        for _, fallback in ipairs({ missingOut[i], errorOut[i], nanOut[i] }) do
          assert.is_near(engineOut[i].ax, fallback.ax, 1e-3)
          assert.is_near(engineOut[i].ay, fallback.ay, 1e-3)
          assert.is_near(engineOut[i].rot, fallback.rot, 1e-3)
          assert.is_near(engineOut[i].dx, fallback.dx, 1e-3)
          assert.is_near(engineOut[i].dy, fallback.dy, 1e-3)
        end
      end
    end
  end)

  it("全五档固定预设（实机+参考）与连续横屏比例 360° 扫描：箭头与距离胶囊严格在安全区内且与摇杆/跳跃/滚动键零重叠", function()
    local resolutions = {
      { name = "4:3_real",    drW = 1920, drH = 1441, vpW = 1185, vpH = 889 },
      { name = "16:10_real",  drW = 1920, drH = 1199, vpW = 1254, vpH = 783 },
      { name = "16:9_real",   drW = 1922, drH = 1080, vpW = 1254, vpH = 705 },
      { name = "19:9_real",   drW = 2280, drH = 1080, vpW = 1254, vpH = 594 },
      { name = "20:9_real",   drW = 2402, drH = 1080, vpW = 1254, vpH = 564 },
      { name = "4:3_ref",     drW = 1440, drH = 1080, vpW = 1024, vpH = 768 },
      { name = "4:3_1024",    drW = 1024, drH = 768,  vpW = 1024, vpH = 768 },
      { name = "16:10_ref",   drW = 1728, drH = 1080, vpW = 1280, vpH = 800 },
      { name = "16:9_720",    drW = 1280, drH = 720,  vpW = 960,  vpH = 540 },
      { name = "20:9_ref",    drW = 2400, drH = 1080, vpW = 1200, vpH = 540 },
      { name = "free_153",    drW = 1920, drH = 1254, vpW = 1362, vpH = 889 },
      { name = "free_136",    drW = 1920, drH = 1413, vpW = 855,  vpH = 629 },
      { name = "ultrawide",   drW = 2560, drH = 1080, vpW = 1280, vpH = 540 },
    }

    for _, cfg in ipairs(resolutions) do
      local fx = make_projection_env({
        drW = cfg.drW, drH = cfg.drH, vpW = cfg.vpW, vpH = cfg.vpH, convertMode = "engine",
      })
      ClientInit.start({ env = fx.env })
      local layout = UiLayout.Compute(cfg.drW, cfg.drH)
      local arrow = fx.byName.img_leaderArrow
      local distBg = fx.byName.bg_leaderArrowDist

      for deg = 0, 355, 5 do
        local rad = math.rad(deg)
        local sx = cfg.vpW * (0.5 + 0.95 * math.cos(rad))
        local sy = cfg.vpH * (0.5 - 0.95 * math.sin(rad))
        fx.setScreenPoint(sx, sy, 15.0)
        fx.frameSignal:Fire()
        assert.is_true(arrow.Visible, cfg.name .. "@" .. deg)
        assert.is_true(distBg.Visible, cfg.name .. "@" .. deg)
        assert_arrow_and_dist_safe(arrow, distBg, layout, cfg.name .. "@" .. deg)
      end

      ClientInit.Destroy()
    end
  end)

  it("运行期动态变更 GetDeviceResolution 与 ViewportSize 后，下一帧立即按新坐标系投影、缩放与凹角裁剪", function()
    local fx = make_projection_env({
      drW = 1280, drH = 720, vpW = 1280, vpH = 720, convertMode = "missing",
    })
    ClientInit.start({ env = fx.env })

    local arrow = fx.byName.img_leaderArrow
    local distBg = fx.byName.bg_leaderArrowDist

    fx.setScreenPoint(1240, 360, 10.0)
    fx.frameSignal:Fire()
    assert.is_true(arrow.Position.x > 1100 and arrow.Position.x < 1280)
    assert.is_near(0.0, arrow.Rotation, 1.0)
    assert_arrow_and_dist_safe(arrow, distBg, UiLayout.Compute(1280, 720), "dyn_init_720p")

    fx.setResolutions(2402, 1080, 1254, 564)
    fx.setScreenPoint(1200, 282, 10.0)
    fx.frameSignal:Fire()
    local layout20 = UiLayout.Compute(2402, 1080)
    assert.is_true(arrow.Position.x > 2150, "切至 20:9 后应立即落在新右安全边，实得 x=" .. tostring(arrow.Position.x))
    assert.is_near(42 * layout20.scale, arrow.Size.x, 1.0)
    assert.is_near(68 * layout20.scale, distBg.Size.x, 1.0)
    assert_arrow_and_dist_safe(arrow, distBg, layout20, "dyn_20x9_right")

    fx.setResolutions(1920, 1441, 1185, 889)
    fx.setScreenPoint(592.5, 10.0, 10.0)
    fx.frameSignal:Fire()
    local layout43 = UiLayout.Compute(1920, 1441)
    assert.is_true(arrow.Position.y > 1100, "切至 4:3 后顶部箭头应落在新顶安全线附近，实得 y=" .. tostring(arrow.Position.y))
    assert.is_near(-90.0, arrow.Rotation, 1.0)
    assert.is_near(42 * layout43.scale, arrow.Size.x, 1.0)
    assert_arrow_and_dist_safe(arrow, distBg, layout43, "dyn_4x3_top")

    fx.setResolutions(1920, 1413, 855, 629)
    fx.setScreenPoint(820.0, 580.0, 10.0)
    fx.frameSignal:Fire()
    assert_arrow_and_dist_safe(arrow, distBg, UiLayout.Compute(1920, 1413), "dyn_free_br_corner")

    fx.setResolutions(1280, 720, 1280, 720)
    fx.setScreenPoint(1240, 360, 10.0)
    fx.frameSignal:Fire()
    assert.is_true(arrow.Position.x <= 1280)
    assert_arrow_and_dist_safe(arrow, distBg, UiLayout.Compute(1280, 720), "dyn_back_720p")
  end)

  it("榜首屏幕点缺失或无效深度时保留 xy 方位，负深度仍反转", function()
    local fx = make_projection_env({})
    ClientInit.start({ env = fx.env })
    local arrow = fx.byName.img_leaderArrow
    for _, depth in ipairs({ false, 0 / 0, math.huge }) do
      -- 世界方位在右侧，屏幕点在正上方；缺深度不能退回世界方位。
      fx.setScreenPoint(960, 100, depth or nil)
      fx.frameSignal:Fire()
      assert.is_true(arrow.Visible)
      assert.is_near(-90.0, arrow.Rotation, 1.0)
    end
    fx.setScreenPoint(960, 100, -12.0)
    fx.frameSignal:Fire()
    assert.is_true(arrow.Visible)
    assert.is_near(90.0, arrow.Rotation, 1.0)
  end)

  it("Issue #188 同帧活跃世界锚定伤害飘字与榜首投影共享一次设备分辨率与视口尺寸查询", function()
    local fx = make_projection_env({ drW = 2402, drH = 1080, vpW = 1254, vpH = 564 })
    local rt = ClientInit.start({ env = fx.env })
    fx.resetCounts()
    fx.frameSignal:Fire()
    assert.are.equal(1, fx.getDeviceResolutionCalls())
    assert.are.equal(1, fx.getViewportSizeReads())

    rt.views.hud:PushFxEvent({
      type = "player_hit", attackerId = "p1", victimId = "e2",
      damage = 24, maxHealth = 500, x = 30.0, y = 4.0, z = -12.0,
    }, "p1", 10.0)
    fx.resetCounts()
    fx.frameSignal:Fire()
    assert.are.equal(1, fx.getDeviceResolutionCalls(), "同帧飘字与榜首投影共用一次设备分辨率查询")
    assert.are.equal(1, fx.getViewportSizeReads(), "同帧飘字与榜首投影共用一次视口尺寸查询")
    assert.are.equal(1, fx.getProjectionCallsAtX(30.0), "受击目标世界 x=30 米的飘字只投影一次")
    assert.are.equal(1, fx.getProjectionCallsAtX(60.0), "榜首世界 x=60 米只投影一次")
  end)
end)
