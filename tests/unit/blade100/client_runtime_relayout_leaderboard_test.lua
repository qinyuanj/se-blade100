local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local ClientInit = require("client.app.api").Bootstrap
local SePlatformHost = require("client.app.api").SePlatformHost
local UiStyle = require("client.ui_kit.api").UiStyle
local UiLayout = require("client.ui_kit.api").UiLayout
local UiLeaderboardView = require("client.menus.api").UiLeaderboardView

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
  }
end

local function make_relayout_env(opts)
  opts = opts or {}
  local sw = opts.sw or 1922
  local sh = opts.sh or 1080
  local camW = opts.camW or sw
  local camH = opts.camH or sh
  local devResOverride = nil
  local serverTime = opts.startTime or 10.0
  local findCount = 0
  local createCount = 0
  local created = {}
  local byName = {}

  local stateSignal = make_signal()
  local fxSignal = make_signal()
  local frameSignal = make_signal()
  local inputSignal = make_signal()

  local function make_node(className, name, props)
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
    for k, v in pairs(props or {}) do
      raw[k] = v
    end
    local node = {}
    function node:FindFirstChild(targetName, recursive)
      findCount = findCount + 1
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
    function node:RemoveFromParent()
      raw.removed = true
    end
    function node:PlayAnimation() end
    function node:StopAnimation() end
    return setmetatable(node, {
      __index = function(_, k) return raw[k] end,
      __newindex = function(_, k, v) raw[k] = v end,
    })
  end

  local rootNode = make_node("EUILayout", "Root", {
    Visible = true,
    Position = { x = sw * 0.5, y = sh * 0.5 },
    Size = { x = sw, y = sh },
  })

  local localChar = {
    pos = { x = 0.0, y = 2.0, z = 0.0 },
    attrs = {
      B_State = Config.PLAYER_STATE.ALIVE,
      B_AnchorTime = 0.0,
      B_AnchorTheta = 0.0,
      B_Omega = math.rad(90),
      B_Count = 5,
      B_Len = 4.0,
      B_Level = 4,
      B_Mask = 31,
      B_InvulnerableEnd = 0.0,
      B_StunEnd = 0.0,
      B_SlowEnd = 0.0,
      B_ReforgeEnd = 0.0,
      B_IsLeader = false,
    },
    GetPosition = function(self) return self.pos end,
    GetAttribute = function(self, k) return self.attrs[k] end,
    EnableFresnelEffect = function() end,
  }

  local euiManager = {
    GetRootNode = function() return rootNode end,
  }
  if not opts.omitDeviceResolution then
    euiManager.GetDeviceResolution = function()
      if devResOverride ~= nil then
        return devResOverride
      end
      return { x = sw, y = sh }
    end
  end

  local localPlayer = {
    UserId = opts.localUserId or "p1",
    Character = localChar,
    PlayerGui = {
      ScreenGui = { ShowTips = function() end },
      EuiManager = (not opts.omitEuiManager) and euiManager or nil,
    },
  }

  local cameraService = {
    ViewportSize = { x = camW, y = camH },
    WorldToScreenPoint = function() return { x = camW * 0.5, y = camH * 0.5, z = 10 }, true end,
  }

  local services = {
    World = {
      GetServerTime = function() return serverTime end,
      CreateUnit = function(_, className, desc)
        if className == "RenderUnit" then
          return { ModelVisible = false, Scale = nil, PivotTo = function() end }
        end
        createCount = createCount + 1
        local n = make_node(className, desc and desc.Name or className, desc)
        if desc and desc.Parent and desc.Parent.children then
          desc.Parent.children[#desc.Parent.children + 1] = n
        end
        created[#created + 1] = n
        if n.Name then
          byName[n.Name] = n
        end
        return n
      end,
    },
    Players = {
      LocalPlayer = localPlayer,
      GetPlayers = function() return { localPlayer } end,
      GetPlayerByUserId = function(_, uid)
        return uid == localPlayer.UserId and localPlayer or nil
      end,
    },
    CameraService = cameraService,
    StarterGui = { SetCoreGuiEnabled = function() end },
    UserInputService = { InputBegan = inputSignal },
    RunService = {
      FrameUpdate = frameSignal,
      IsStudio = function() return opts.isStudio == true end,
    },
    CommodityService = { ShowGoodsPurchasePanel = function() end },
  }

  local env = {
    Enums = {
      CoreGuiType = { RollButton = 1, RushButton = 2, LiftButton = 3, BattleButton = 4 },
      KeyCode = { E = "E", G = "G" },
      TextFontType = { YUANTI_BOLD = "YUANTI_BOLD", HKXZYT_W9_GB = "HKXZYT_W9_GB" },
      EUITextHorizontalAlignment = { Left = "Left", Center = "Center", Right = "Right" },
      EUITextVerticalAlignment = { Top = "Top", Center = "Center", Bottom = "Bottom" },
      EUIProgressDirection = { Normal = "Normal", Reverse = "Reverse" },
      EUIScrollDirection = { Vertical = "Vertical" },
      EUIListviewGravity = { Left = "Left" },
    },
    Vector2 = { New = function(x, y) return { x = x, y = y } end },
    Vector4 = { New = function(t, b, l, r) return { x = t, y = b, z = l, w = r } end },
    Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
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
        end
        return { OnClientEvent = make_signal(), FireServer = function() end }
      end,
    },
    game = { GetService = function(_, name) return services[name] end },
  }

  return {
    env = env,
    rootNode = rootNode,
    created = created,
    byName = byName,
    stateSignal = stateSignal,
    frameSignal = frameSignal,
    set_time = function(t) serverTime = t end,
    set_device_resolution = function(nw, nh)
      devResOverride = nil
      sw = nw
      sh = nh
    end,
    set_raw_device_resolution = function(rawVal)
      devResOverride = rawVal
    end,
    set_camera_viewport = function(nw, nh)
      camW = nw
      camH = nh
      cameraService.ViewportSize = { x = nw, y = nh }
    end,
    get_create_count = function() return createCount end,
    reset_create_count = function() createCount = 0 end,
    get_find_count = function() return findCount end,
    reset_find_count = function() findCount = 0 end,
  }
end

-- 纯 Lua EUI 屏幕空间包围盒求值器（遵循 SE 引擎 EUI 左下角原点、子节点相对父节点左下角定位与 Scale 级联）
local function compute_screen_rect(node, rootNode)
  if node == nil or node == rootNode then
    return { x1 = 0, y1 = 0, x2 = 0, y2 = 0, w = 0, h = 0, cx = 0, cy = 0, sx = 1, sy = 1 }
  end
  local pRect = compute_screen_rect(node.Parent, rootNode)
  local pos = node.Position or { x = 0, y = 0 }
  local sz = node.Size or { x = 0, y = 0 }
  local anc = node.Anchor or { x = 0.5, y = 0.5 }
  local sc = node.Scale or { x = 1, y = 1 }
  local sx = pRect.sx * (sc.x or 1)
  local sy = pRect.sy * (sc.y or 1)
  local w = (sz.x or 0) * sx
  local h = (sz.y or 0) * sy
  local ax = pRect.x1 + (pos.x or 0) * pRect.sx
  local ay = pRect.y1 + (pos.y or 0) * pRect.sy
  local x1 = ax - w * (anc.x or 0.5)
  local y1 = ay - h * (anc.y or 0.5)
  local x2 = x1 + w
  local y2 = y1 + h
  return { x1 = x1, y1 = y1, x2 = x2, y2 = y2, w = w, h = h, cx = (x1 + x2) * 0.5, cy = (y1 + y2) * 0.5, sx = sx, sy = sy }
end

local function overlap_area(a, b, eps)
  eps = eps or 1e-3
  local ox = math.min(a.x2, b.x2) - math.max(a.x1, b.x1)
  local oy = math.min(a.y2, b.y2) - math.max(a.y1, b.y1)
  if ox <= eps or oy <= eps then
    return 0
  end
  return ox * oy
end

local function assert_inside(inner, outer, label, tol)
  tol = tol or 1e-3
  assert.is_true(inner.x1 >= outer.x1 - tol, label .. " left out of bounds: " .. tostring(inner.x1) .. " < " .. tostring(outer.x1))
  assert.is_true(inner.x2 <= outer.x2 + tol, label .. " right out of bounds: " .. tostring(inner.x2) .. " > " .. tostring(outer.x2))
  assert.is_true(inner.y1 >= outer.y1 - tol, label .. " bottom out of bounds: " .. tostring(inner.y1) .. " < " .. tostring(outer.y1))
  assert.is_true(inner.y2 <= outer.y2 + tol, label .. " top out of bounds: " .. tostring(inner.y2) .. " > " .. tostring(outer.y2))
end

local function make_sample_boards()
  return Protocol.build_room_leaderboards_payload({
    leaderUserId = "p2",
    leader = { userId = "p2", name = "刀王", kills = 18 },
    killBoard = {
      { rank = 1, userId = "p2", name = "刀王", score = 18, isLeader = true },
      { rank = 2, userId = "p1", name = "本机玩家", score = 11 },
      { rank = 3, userId = "p3", name = "阿飞", score = 7 },
    },
    globalKillBoard = {
      { rank = 1, userId = "g1", name = "全服人屠", score = 999 },
      { rank = 2, userId = "p1", name = "本机玩家", score = 123 },
    },
    respawnBoard = {
      { rank = 1, userId = "p3", name = "不死小强", score = 9 },
      { rank = 2, userId = "p1", name = "本机玩家", score = 4 },
    },
    globalRespawnBoard = {
      { rank = 1, userId = "g9", name = "全服复活王", score = 520 },
      { rank = 2, userId = "p1", name = "本机玩家", score = 88 },
    },
  })
end

describe("blade100 runtime relayout pipeline & leaderboard multi-aspect adaptation (#54)", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("A1. 运行期变化 < 2px 零重算零分发；变化 >= 2px 仅重算一次并向全部已初始化视图广播同一 layout", function()
    local fx = make_relayout_env({ sw = 1922, sh = 1080, isStudio = true })
    local rt = ClientInit.Init({ env = fx.env, isStudio = true })
    assert.is_not_nil(rt.views)

    local origCompute = UiLayout.Compute
    local computeCalls = 0
    UiLayout.Compute = function(w, h)
      computeCalls = computeCalls + 1
      return origCompute(w, h)
    end

    local received = { hud = {}, respawn = {}, leaderboard = {}, gm = {} }
    local function spy_view(key, view)
      local orig = view.ApplyLayout
      view.ApplyLayout = function(self, layout, sh)
        received[key][#received[key] + 1] = layout
        if type(orig) == "function" then
          return orig(self, layout, sh)
        end
      end
    end
    spy_view("hud", rt.views.hud)
    spy_view("respawn", rt.views.respawn)
    spy_view("leaderboard", rt.views.leaderboard)
    spy_view("gm", rt.views.gm)

    local ok, err = pcall(function()
      -- 同分辨率帧更新：零重算
      fx.set_time(10.1)
      fx.frameSignal:Fire()
      assert.are.equal(0, computeCalls)

      -- < 2px 抖动（+1.5px / +1px,+1px / -1.9px）：零重算零分发
      fx.set_device_resolution(1923.5, 1080)
      fx.set_time(10.2)
      fx.frameSignal:Fire()
      fx.set_device_resolution(1923, 1081)
      fx.set_time(10.3)
      fx.frameSignal:Fire()
      fx.set_device_resolution(1920.1, 1078.1)
      fx.set_time(10.4)
      fx.frameSignal:Fire()
      assert.are.equal(0, computeCalls)
      assert.are.equal(0, #received.hud)
      assert.are.equal(0, #received.leaderboard)

      -- 非法/非正分辨率（0 / 负数 / NaN / Inf）：零重算零分发
      fx.set_raw_device_resolution({ x = 0, y = 1080 })
      fx.set_time(10.5)
      fx.frameSignal:Fire()
      fx.set_raw_device_resolution({ x = -100, y = 1080 })
      fx.set_time(10.6)
      fx.frameSignal:Fire()
      fx.set_raw_device_resolution({ x = 0 / 0, y = 1080 })
      fx.set_time(10.7)
      fx.frameSignal:Fire()
      fx.set_raw_device_resolution({ x = math.huge, y = 1080 })
      fx.set_time(10.8)
      fx.frameSignal:Fire()
      assert.are.equal(0, computeCalls)
      assert.are.equal(0, #received.leaderboard)

      -- 连续切换 >= 2px（含由 1922 经 1923.5 再至 1925 累计跨过 2px）：每次仅算 1 次并向全部 4 个视图广播同一 layout 引用
      local seq = {
        { 1925, 1080 },
        { 1920, 1441 },
        { 2402, 1080 },
        { 1440, 1080 },
      }
      for idx, dim in ipairs(seq) do
        fx.set_device_resolution(dim[1], dim[2])
        fx.set_time(11.0 + idx * 0.1)
        fx.frameSignal:Fire()
        assert.are.equal(idx, computeCalls)
        local lay = received.leaderboard[idx]
        assert.is_table(lay)
        assert.are.equal(dim[1], lay.sw)
        assert.are.equal(dim[2], lay.sh)
        assert.are.equal(lay, received.hud[idx])
        assert.are.equal(lay, received.respawn[idx])
        assert.are.equal(lay, received.gm[idx])
      end
    end)

    UiLayout.Compute = origCompute
    assert.is_true(ok, tostring(err))
  end)

  it("A2. 缺失 GetDeviceResolution 时兜底监听 CameraService.ViewportSize，且单视图异常不阻断其他视图重排", function()
    local fx = make_relayout_env({ sw = 1920, sh = 1080, camW = 1920, camH = 1080, omitDeviceResolution = true })
    local logged = {}
    local rt = ClientInit.Init({
      env = fx.env,
      logger = { error = function(_, msg) logged[#logged + 1] = msg end },
    })

    rt.views.hud.ApplyLayout = function()
      error("simulated hud relayout failure")
    end

    fx.set_camera_viewport(1921, 1080)
    fx.set_time(10.1)
    fx.frameSignal:Fire()
    assert.are.equal(0, #logged)

    fx.set_camera_viewport(2402, 1080)
    fx.set_time(10.2)
    fx.frameSignal:Fire()
    assert.are.equal(1, #logged)
    local scrimRect = compute_screen_rect(fx.byName.scrim_leaderboards, fx.rootNode)
    assert.is_near(2402, scrimRect.w, 1e-3)
    assert.is_near(1080, scrimRect.h, 1e-3)
  end)

  it("A3. SePlatformHost.poll_viewport_size 优先设备分辨率、回退 CameraService 并在全非法时返回 nil；缺失 EuiManager 时运行期缩放正常触发重排", function()
    assert.is_function(SePlatformHost.poll_viewport_size)

    -- 1) 无 EuiManager 时回退 CameraService.ViewportSize
    local csOnlyEnv = {
      game = {
        GetService = function(_, name)
          if name == "CameraService" then
            return { ViewportSize = { x = 2280, y = 1080 } }
          end
          return nil
        end,
      },
    }
    local pw, ph = SePlatformHost.poll_viewport_size(csOnlyEnv)
    assert.are.equal(2280, pw)
    assert.are.equal(1080, ph)

    -- 2) 回退 LiveCamera / MainCamera.ViewportSize
    local camOnlyEnv = {
      game = {
        GetService = function(_, name)
          if name == "CameraService" then
            return { LiveCamera = { ViewportSize = { x = 1920, y = 1441 } } }
          end
          return nil
        end,
      },
    }
    pw, ph = SePlatformHost.poll_viewport_size(camOnlyEnv)
    assert.are.equal(1920, pw)
    assert.are.equal(1441, ph)

    -- 3) 全部不可用或非法（0/负数/NaN/Inf）时 poll 返回 nil, nil（不伪造 1280x720），get 回退 1280x720
    local badSamples = {
      { x = 0, y = 1080 },
      { x = -10, y = 720 },
      { x = 0 / 0, y = 1080 },
      { x = math.huge, y = 1080 },
    }
    for _, sample in ipairs(badSamples) do
      local badEnv = {
        game = {
          GetService = function(_, name)
            if name == "CameraService" then
              return { ViewportSize = sample }
            end
            return nil
          end,
        },
      }
      local bw, bh = SePlatformHost.poll_viewport_size(badEnv)
      assert.is_nil(bw)
      assert.is_nil(bh)
      local gw, gh = SePlatformHost.get_viewport_size(badEnv)
      assert.are.equal(1280, gw)
      assert.are.equal(720, gh)
    end

    -- 4) 运行期完全缺失 EuiManager（显式传 rootNode）时，CameraService.ViewportSize 变化 >= 2px 触发原地重排
    local fx = make_relayout_env({ sw = 1920, sh = 1080, camW = 1920, camH = 1080, omitEuiManager = true })
    ClientInit.Init({ env = fx.env, rootNode = fx.rootNode })
    fx.reset_create_count()
    fx.reset_find_count()

    fx.set_camera_viewport(2402, 1080)
    fx.set_time(10.2)
    fx.frameSignal:Fire()
    local scrimRect = compute_screen_rect(fx.byName.scrim_leaderboards, fx.rootNode)
    assert.is_near(2402, scrimRect.w, 1e-3)
    assert.is_near(1080, scrimRect.h, 1e-3)
    assert.are.equal(0, fx.get_create_count())
    assert.are.equal(0, fx.get_find_count())
  end)

  it("B1. UiStyle.CreateModalShell.relayout 原地更新遮罩、暗幕、面板、关闭按钮与标题且零新建查找", function()
    local fx = make_relayout_env({ sw = 1922, sh = 1080 })
    local world = fx.env.game:GetService("World")
    local api = UiStyle.ResolveApi(fx.env)
    local layout1 = UiLayout.Compute(1922, 1080)
    local shell = UiStyle.CreateModalShell(world, {
      parent = fx.rootNode,
      name = "demo",
      sw = layout1.sw,
      sh = layout1.sh,
      w = layout1.leaderboard.modalW,
      h = layout1.leaderboard.modalH,
      pad = 18,
      scale = layout1.scale,
      title = "示例弹窗",
      titleFontSize = 32,
    }, api)
    assert.is_function(shell.relayout)

    fx.reset_create_count()
    fx.reset_find_count()

    local layout2 = UiLayout.Compute(1920, 1441)
    shell.relayout(layout2, {
      w = layout2.leaderboard.modalW,
      h = layout2.leaderboard.modalH,
      pad = math.floor(18 * layout2.scale),
      titleFontSize = 36,
    })

    assert.are.equal(0, fx.get_create_count())
    assert.are.equal(0, fx.get_find_count())
    local scrimRect = compute_screen_rect(shell.scrim, fx.rootNode)
    assert.is_near(0, scrimRect.x1, 1e-3)
    assert.is_near(0, scrimRect.y1, 1e-3)
    assert.is_near(1920, scrimRect.x2, 1e-3)
    assert.is_near(1441, scrimRect.y2, 1e-3)
    local panelRect = compute_screen_rect(shell.panel, fx.rootNode)
    assert.is_near(960, panelRect.cx, 1e-3)
    assert.is_near(720.5, panelRect.cy, 1e-3)
    assert.is_near(layout2.leaderboard.modalW, panelRect.w, 1e-3)
    assert.is_near(layout2.leaderboard.modalH, panelRect.h, 1e-3)
    assert.are.equal(36, shell.titleLabel.FontSize)
    local closeRect = compute_screen_rect(shell.btnClose, fx.rootNode)
    local titleRect = compute_screen_rect(shell.titleLabel, fx.rootNode)
    assert_inside(closeRect, panelRect, "btnClose")
    assert.are.equal(0, overlap_area(closeRect, titleRect))
  end)

  it("C1. 全部 5 档固定预设（实机+参考）及 4:3~21:9 连续自由比例下，人屠榜/复活榜暗幕满屏、居中合规、无重叠越界且无声明式 AdaptMode", function()
    local cases = {
      { name = "4:3 real",    sw = 1920, sh = 1441 },
      { name = "4:3 ref",     sw = 1440, sh = 1080 },
      { name = "16:10 real",  sw = 1920, sh = 1199 },
      { name = "16:10 ref",   sw = 1728, sh = 1080 },
      { name = "16:9 real",   sw = 1922, sh = 1080 },
      { name = "16:9 720p",   sw = 1280, sh = 720 },
      { name = "19:9 real",   sw = 2280, sh = 1080 },
      { name = "20:9 real",   sw = 2402, sh = 1080 },
      { name = "free 1920x1254", sw = 1920, sh = 1254 },
      { name = "free 1920x1413", sw = 1920, sh = 1413 },
      { name = "free 2520x1080", sw = 2520, sh = 1080 },
      { name = "free 1600x1000", sw = 1600, sh = 1000 },
      { name = "free 1366x768",  sw = 1366, sh = 768 },
    }

    local fx = make_relayout_env({ sw = 1922, sh = 1080 })
    local rt = ClientInit.Init({ env = fx.env })
    fx.stateSignal:Fire(make_sample_boards())
    rt.views.leaderboard:Open("kill")

    for idx, c in ipairs(cases) do
      fx.set_device_resolution(c.sw, c.sh)
      fx.set_time(20.0 + idx * 0.1)
      fx.frameSignal:Fire()

      local layout = UiLayout.Compute(c.sw, c.sh)
      local tag = c.name .. "(" .. c.sw .. "x" .. c.sh .. ")"

      -- 1) 暗幕 100% 满屏无漏边
      local maskRect = compute_screen_rect(fx.byName.mask_leaderboards, fx.rootNode)
      local scrimRect = compute_screen_rect(fx.byName.scrim_leaderboards, fx.rootNode)
      assert.is_near(0, maskRect.x1, 1e-3, tag)
      assert.is_near(0, maskRect.y1, 1e-3, tag)
      assert.is_near(c.sw, maskRect.x2, 1e-3, tag)
      assert.is_near(c.sh, maskRect.y2, 1e-3, tag)
      assert.is_near(0, scrimRect.x1, 1e-3, tag)
      assert.is_near(0, scrimRect.y1, 1e-3, tag)
      assert.is_near(c.sw, scrimRect.x2, 1e-3, tag)
      assert.is_near(c.sh, scrimRect.y2, 1e-3, tag)

      -- 2) 主面板居中且位于左右安全边距、safeBottom 与 topSafeY 内
      local panelRect = compute_screen_rect(fx.byName.panel_leaderboards, fx.rootNode)
      assert.is_near(c.sw * 0.5, panelRect.cx, 1e-2, tag)
      assert.is_near(c.sh * 0.5, panelRect.cy, 1e-2, tag)
      assert.is_true(panelRect.x1 >= layout.safeX - 1e-2, tag .. " left safeX")
      assert.is_true(panelRect.x2 <= c.sw - layout.safeX + 1e-2, tag .. " right safeX")
      assert.is_true(panelRect.y1 >= layout.safeBottom - 1e-2, tag .. " safeBottom")
      assert.is_true(panelRect.y2 <= layout.topSafeY + 1e-2, tag .. " topSafeY")

      -- 3) 关闭按钮、标题、Tab、Scope、列表容器均在面板内且零重叠
      local closeRect = compute_screen_rect(fx.byName.btn_closeBoards, fx.rootNode)
      local titleRect = compute_screen_rect(fx.byName.label_leaderboards_title, fx.rootNode)
      local tabBarRect = compute_screen_rect(fx.byName.panel_boardTabsBar, fx.rootNode)
      local tabKillRect = compute_screen_rect(fx.byName.btn_tab_kill, fx.rootNode)
      local tabRespawnRect = compute_screen_rect(fx.byName.btn_tab_respawn, fx.rootNode)
      local scopeBarRect = compute_screen_rect(fx.byName.panel_scopeBar, fx.rootNode)
      local scopeRoomRect = compute_screen_rect(fx.byName.btn_scope_room, fx.rootNode)
      local scopeGlobalRect = compute_screen_rect(fx.byName.btn_scope_global, fx.rootNode)
      local scopeHintRect = compute_screen_rect(fx.byName.label_scopeHint, fx.rootNode)
      local listRect = compute_screen_rect(fx.byName.list_boardRows, fx.rootNode)

      assert_inside(closeRect, panelRect, tag .. " btnClose")
      assert_inside(tabBarRect, panelRect, tag .. " tabBar")
      assert_inside(scopeBarRect, panelRect, tag .. " scopeBar")
      assert_inside(listRect, panelRect, tag .. " listView")
      assert_inside(scopeRoomRect, scopeBarRect, tag .. " scopeRoom")
      assert_inside(scopeGlobalRect, scopeBarRect, tag .. " scopeGlobal")
      assert_inside(scopeHintRect, scopeBarRect, tag .. " scopeHint")

      assert.are.equal(0, overlap_area(closeRect, titleRect), tag .. " close vs title")
      assert.are.equal(0, overlap_area(closeRect, tabBarRect), tag .. " close vs tabBar")
      assert.are.equal(0, overlap_area(tabKillRect, tabRespawnRect), tag .. " tabs")
      assert.are.equal(0, overlap_area(tabBarRect, scopeBarRect), tag .. " tabBar vs scopeBar")
      assert.are.equal(0, overlap_area(scopeBarRect, listRect), tag .. " scopeBar vs list")
      assert.are.equal(0, overlap_area(scopeRoomRect, scopeGlobalRect), tag .. " scope btns")
      assert.are.equal(0, overlap_area(scopeGlobalRect, scopeHintRect), tag .. " scopeGlobal vs hint")

      -- 4) 榜行第 1 行 5 列横向严格分离无重叠且在行容器内
      local rowBg = fx.byName.row_boardBg_1
      local rowRect = { x1 = 0, y1 = 0, x2 = rowBg.Size.x, y2 = rowBg.Size.y }
      local function local_rect(n)
        local x1 = n.Position.x - n.Size.x * 0.5
        local y1 = n.Position.y - n.Size.y * 0.5
        return { x1 = x1, y1 = y1, x2 = x1 + n.Size.x, y2 = y1 + n.Size.y }
      end
      local cols = {
        local_rect(fx.byName.img_rowRankIcon_1),
        local_rect(fx.byName.label_rowRank_1),
        local_rect(fx.byName.label_rowName_1),
        local_rect(fx.byName.label_rowScore_1),
        local_rect(fx.byName.label_rowTag_1),
      }
      for k = 1, #cols do
        assert_inside(cols[k], rowRect, tag .. " row col " .. k)
        if k > 1 then
          assert.is_true(cols[k - 1].x2 <= cols[k].x1 + 1e-3, tag .. " row col overlap " .. (k - 1) .. " vs " .. k)
        end
      end
    end

    -- 5) 纯 Lua 原地更新（禁用引擎声明式 AdaptMode）
    for _, node in ipairs(fx.created) do
      assert.is_nil(node.LeftAdaptMode)
      assert.is_nil(node.RightAdaptMode)
      assert.is_nil(node.TopAdaptMode)
      assert.is_nil(node.BottomAdaptMode)
      assert.is_nil(node.AnchorXAdaptMode)
      assert.is_nil(node.AnchorYAdaptMode)
    end
  end)

  it("D1. 弹窗打开且切至 respawn + global 后运行期连续缩放：零新建/销毁/查找、状态与榜行数据完整保留、缩放后切 Tab 不跳回旧坐标", function()
    local fx = make_relayout_env({ sw = 1922, sh = 1080 })
    local rt = ClientInit.Init({ env = fx.env })
    fx.stateSignal:Fire(make_sample_boards())

    rt.views.leaderboard:Open("kill")
    fx.byName.btn_tab_respawn.OnClicked:Fire("p1")
    fx.byName.btn_scope_global.OnClicked:Fire("p1")

    assert.is_true(rt.views.leaderboard:IsOpen())
    assert.are.equal("全服历史排行", fx.byName.label_scopeHint.Text)
    assert.are.equal("全服复活王", fx.byName.label_rowName_1.Text)
    assert.are.equal("520 复活", fx.byName.label_rowScore_1.Text)

    local origTabX = fx.byName.btn_tab_respawn.Position.x
    local origTabY = fx.byName.btn_tab_respawn.Position.y

    fx.reset_create_count()
    fx.reset_find_count()

    local resizeSeq = {
      { 1920, 1441 },
      { 2402, 1080 },
      { 1440, 1080 },
    }
    for i, dim in ipairs(resizeSeq) do
      fx.set_device_resolution(dim[1], dim[2])
      fx.set_time(30.0 + i * 0.1)
      fx.frameSignal:Fire()
    end

    assert.are.equal(0, fx.get_create_count())
    assert.are.equal(0, fx.get_find_count())
    for _, n in ipairs(fx.created) do
      assert.is_false(n.removed)
    end

    -- 弹窗状态、页签、范围与数据完整保留
    assert.is_true(rt.views.leaderboard:IsOpen())
    assert.is_true(fx.byName.mask_leaderboards.Visible)
    assert.are.equal("全服历史排行", fx.byName.label_scopeHint.Text)
    assert.are.equal("全服复活王", fx.byName.label_rowName_1.Text)
    assert.are.equal("520 复活", fx.byName.label_rowScore_1.Text)
    assert.is_true(fx.byName.bar_tabAccent_respawn.Visible)
    assert.is_false(fx.byName.bar_tabAccent_kill.Visible)

    local newRespawnX = fx.byName.btn_tab_respawn.Position.x
    local newRespawnY = fx.byName.btn_tab_respawn.Position.y
    assert.is_true(math.abs(newRespawnX - origTabX) > 5 or math.abs(newRespawnY - origTabY) > 5)

    -- 缩放后再切 Tab（respawn -> kill -> respawn），验证 baseX/baseY 已同步，不会跳回旧 1922x1080 坐标
    fx.byName.btn_tab_kill.OnClicked:Fire("p1")
    assert.are.equal("全服人屠", fx.byName.label_rowName_1.Text)
    assert.is_near(newRespawnX, fx.byName.btn_tab_respawn.Position.x, 1e-3)
    assert.is_near(newRespawnY - 2, fx.byName.btn_tab_respawn.Position.y, 1e-3)

    fx.byName.btn_tab_respawn.OnClicked:Fire("p1")
    assert.are.equal("全服复活王", fx.byName.label_rowName_1.Text)
    assert.is_near(newRespawnX, fx.byName.btn_tab_respawn.Position.x, 1e-3)
    assert.is_near(newRespawnY, fx.byName.btn_tab_respawn.Position.y, 1e-3)
  end)

  it("E1. 极端自由比例（< 4:3 与 > 21:9）以及直接传 (sw, sh) 调用 ApplyLayout 不崩溃且关闭按钮不越屏", function()
    local extremes = {
      { 800, 480 },
      { 640, 640 },
      { 480, 800 },
      { 320, 240 },
      { 3440, 1080 },
      { 2560, 800 },
    }
    local fx = make_relayout_env({ sw = 1922, sh = 1080 })
    local view = UiLeaderboardView.new()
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
    view:Open("kill")

    for _, dim in ipairs(extremes) do
      local sw, sh = dim[1], dim[2]
      assert.is_true(view:ApplyLayout(sw, sh))
      local screenRect = { x1 = 0, y1 = 0, x2 = sw, y2 = sh }
      local scrimRect = compute_screen_rect(fx.byName.scrim_leaderboards, fx.rootNode)
      local panelRect = compute_screen_rect(fx.byName.panel_leaderboards, fx.rootNode)
      local closeRect = compute_screen_rect(fx.byName.btn_closeBoards, fx.rootNode)
      assert.is_near(sw, scrimRect.w, 1e-3)
      assert.is_near(sh, scrimRect.h, 1e-3)
      assert_inside(panelRect, screenRect, sw .. "x" .. sh .. " panel")
      assert_inside(closeRect, screenRect, sw .. "x" .. sh .. " btnClose")
      assert.is_true(closeRect.w >= 16 and closeRect.h >= 16)
    end
    view:Destroy()
  end)

  it("E2. 排行榜打开时压制战斗 HUD 并提供实色列表底板，关闭时按复活商城态决定是否恢复 HUD (#59)", function()
    local fx = make_relayout_env({ sw = 1920, sh = 1440 })
    local rt = ClientInit.start({ env = fx.env, isStudio = false })
    assert.is_true(fx.byName.panel_combatHud.Visible)

    -- 打开排行榜：战斗 HUD 应立即被压制，避免遮挡排行榜右上关闭按钮，且列表实色底板对齐 listView
    rt.views.leaderboard:Open("kill")
    assert.is_true(fx.byName.mask_leaderboards.Visible)
    assert.is_false(fx.byName.panel_combatHud.Visible)
    assert.is_not_nil(fx.byName.panel_boardListBg)
    assert.is_near(fx.byName.list_boardRows.Size.x, fx.byName.panel_boardListBg.Size.x, 1e-2)
    assert.is_near(fx.byName.list_boardRows.Size.y, fx.byName.panel_boardListBg.Size.y, 1e-2)
    assert.is_near(fx.byName.list_boardRows.Position.y, fx.byName.panel_boardListBg.Position.y, 1e-2)

    -- 关闭排行榜（复活商城未打开）：战斗 HUD 立即恢复
    rt.views.leaderboard:Close()
    assert.is_false(fx.byName.mask_leaderboards.Visible)
    assert.is_true(fx.byName.panel_combatHud.Visible)

    -- 复活商城打开期间开/关排行榜：关闭排行榜后战斗 HUD 仍保持压制
    fx.stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 10.0,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 10,
      respawnTotal = 15,
      displaySeconds = 10,
    })
    assert.is_false(fx.byName.panel_combatHud.Visible)
    rt.views.leaderboard:Open("respawn")
    assert.is_false(fx.byName.panel_combatHud.Visible)
    rt.views.leaderboard:Close()
    assert.is_false(fx.byName.panel_combatHud.Visible)
    fx.stateSignal:Fire({
      kind = "respawn_state",
      serverTime = 11.0,
      visible = false,
      state = Config.PLAYER_STATE.ALIVE,
      respawnRemain = 0,
      respawnTotal = 15,
      displaySeconds = 0,
    })
    assert.is_true(fx.byName.panel_combatHud.Visible)
  end)
end)
