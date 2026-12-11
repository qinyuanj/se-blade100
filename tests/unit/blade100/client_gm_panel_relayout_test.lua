local Config = require("common.kernel.api").Config
local GmProtocol = require("common.protocol.api").GmProtocol
local ClientInit = require("client.app.api").Bootstrap
local UiLayout = require("client.ui_kit.api").UiLayout
local UiStyle = require("client.ui_kit.api").UiStyle
local UiGmPanel = require("client.devtools.gm.api").UiGmPanel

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
    GetDeviceResolution = function()
      return { x = sw, y = sh }
    end,
  }

  local localPlayer = {
    UserId = opts.localUserId or "p1",
    Character = localChar,
    PlayerGui = {
      ScreenGui = { ShowTips = function() end },
      EuiManager = euiManager,
    },
  }

  local cameraService = {
    ViewportSize = { x = sw, y = sh },
    WorldToScreenPoint = function() return { x = sw * 0.5, y = sh * 0.5, z = 10 }, true end,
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

  local gmEventsSent = {}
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
        elseif name == Config.EVENTS.GM then
          return {
            OnClientEvent = make_signal(),
            FireServer = function(_, payload)
              gmEventsSent[#gmEventsSent + 1] = payload
            end,
          }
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
    gmEventsSent = gmEventsSent,
    set_time = function(t) serverTime = t end,
    set_device_resolution = function(nw, nh)
      sw = nw
      sh = nh
    end,
    get_create_count = function() return createCount end,
    reset_create_count = function() createCount = 0 end,
    get_find_count = function() return findCount end,
    reset_find_count = function() findCount = 0 end,
  }
end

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

local function local_rect(node)
  local x1 = (node.Position and node.Position.x or 0) - (node.Size and node.Size.x or 0) * 0.5
  local y1 = (node.Position and node.Position.y or 0) - (node.Size and node.Size.y or 0) * 0.5
  local w = node.Size and node.Size.x or 0
  local h = node.Size and node.Size.y or 0
  return { x1 = x1, y1 = y1, x2 = x1 + w, y2 = y1 + h, w = w, h = h }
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
  tol = tol or 1e-2
  assert.is_true(inner.w >= 0 and inner.h >= 0, label .. " negative size")
  assert.is_true(inner.x1 >= outer.x1 - tol, label .. " left out: " .. tostring(inner.x1) .. " < " .. tostring(outer.x1))
  assert.is_true(inner.x2 <= outer.x2 + tol, label .. " right out: " .. tostring(inner.x2) .. " > " .. tostring(outer.x2))
  assert.is_true(inner.y1 >= outer.y1 - tol, label .. " bottom out: " .. tostring(inner.y1) .. " < " .. tostring(outer.y1))
  assert.is_true(inner.y2 <= outer.y2 + tol, label .. " top out: " .. tostring(inner.y2) .. " > " .. tostring(outer.y2))
end

local function assert_row_children_packed(rowNode, childNodes, tag)
  local rowRect = { x1 = 0, y1 = 0, x2 = rowNode.Size.x, y2 = rowNode.Size.y, w = rowNode.Size.x, h = rowNode.Size.y }
  assert.is_true(rowRect.w > 0 and rowRect.h > 0, tag .. " row size must be > 0")
  local rects = {}
  for idx, ch in ipairs(childNodes) do
    local r = local_rect(ch)
    assert.is_true(r.w > 0 and r.h > 0, tag .. " child " .. idx .. " non-positive size")
    assert_inside(r, rowRect, tag .. " child " .. idx)
    if idx > 1 then
      assert.are.equal(0, overlap_area(rects[idx - 1], r), tag .. " overlap between " .. (idx - 1) .. " and " .. idx)
      assert.is_true(rects[idx - 1].x2 <= r.x1 + 1e-2, tag .. " order broken at " .. idx)
    end
    rects[idx] = r
  end
end

local function assert_gm_internal_geometry(fx, tag)
  local drawerRect = compute_screen_rect(fx.byName.panel_gmDrawer, fx.rootNode)
  local innerNode = fx.byName.panel_gmDrawerInner
  local innerRect = compute_screen_rect(innerNode, fx.rootNode)
  assert_inside(innerRect, drawerRect, tag .. " drawerInner")

  local titleRect = compute_screen_rect(fx.byName.label_gmTitle, fx.rootNode)
  local statusRect = compute_screen_rect(fx.byName.label_gmStatus, fx.rootNode)
  local closeRect = compute_screen_rect(fx.byName.btn_gmClose, fx.rootNode)
  local tabsRect = compute_screen_rect(fx.byName.panel_gmTabs, fx.rootNode)
  local footerRect = compute_screen_rect(fx.byName.panel_gmFooter, fx.rootNode)
  local resetRect = compute_screen_rect(fx.byName.btn_gmResetAll, fx.rootNode)
  local listSelfRect = compute_screen_rect(fx.byName.list_gmActions_self, fx.rootNode)

  assert_inside(titleRect, innerRect, tag .. " title")
  assert_inside(statusRect, innerRect, tag .. " status")
  assert_inside(closeRect, innerRect, tag .. " close")
  assert_inside(tabsRect, innerRect, tag .. " tabs")
  assert_inside(footerRect, innerRect, tag .. " footer")
  assert_inside(resetRect, footerRect, tag .. " resetBtn")
  assert_inside(listSelfRect, innerRect, tag .. " listSelf")

  assert.are.equal(0, overlap_area(titleRect, statusRect), tag .. " title vs status")
  assert.are.equal(0, overlap_area(statusRect, closeRect), tag .. " status vs close")
  assert.are.equal(0, overlap_area(titleRect, tabsRect), tag .. " title vs tabs")
  assert.are.equal(0, overlap_area(closeRect, tabsRect), tag .. " close vs tabs")
  assert.are.equal(0, overlap_area(tabsRect, listSelfRect), tag .. " tabs vs list")
  assert.are.equal(0, overlap_area(listSelfRect, footerRect), tag .. " list vs footer")

  local tabNodes = {
    fx.byName.btn_gmTab_self,
    fx.byName.btn_gmTab_items,
    fx.byName.btn_gmTab_range,
  }
  assert_row_children_packed(fx.byName.panel_gmTabs, tabNodes, tag .. " tabBar")

  -- range 页签批量预设行、步进行、快捷数量行、AI 水位行与双列动作行均不溢出且零重叠
  local presetBtns = {}
  for _, key in ipairs(Config.GM_BATCH_PRESET_ORDER) do
    presetBtns[#presetBtns + 1] = fx.byName["btn_gmBatchPreset_" .. key]
  end
  assert_row_children_packed(fx.byName.row_gm_batchPresets, presetBtns, tag .. " batchPresets")
  assert_row_children_packed(fx.byName.row_gm_batchStep, {
    fx.byName.btn_gmBatchMinus,
    fx.byName.label_gmBatchCount,
    fx.byName.btn_gmBatchPlus,
    fx.byName.btn_gmBatchSpawn,
  }, tag .. " batchStep")
  assert_row_children_packed(fx.byName.row_gm_batchShortcuts, {
    fx.byName.btn_gmBatchCount_10,
    fx.byName.btn_gmBatchCount_30,
    fx.byName.btn_gmBatchCount_50,
    fx.byName.btn_gmBatchCount_100,
  }, tag .. " batchShortcuts")
  assert_row_children_packed(fx.byName.row_gm_aiTargets, {
    fx.byName.btn_gmAiTarget_0,
    fx.byName.btn_gmAiTarget_15,
    fx.byName.btn_gmAiTarget_30,
    fx.byName.btn_gmAiTarget_60,
    fx.byName.btn_gmAiTarget_100,
  }, tag .. " aiTargets")
  local firstRow = fx.byName.row_gm_self_1
  assert_row_children_packed(firstRow, firstRow.children, tag .. " actionRow1")
end

describe("blade100 Studio GM 调试抽屉多画幅适配与窄屏保底原地重排 (#57)", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("A. 非 Studio 环境下不挂载 GM 面板，运行期缩放与直接调用 ApplyLayout 均安全无报错", function()
    local fx = make_relayout_env({ sw = 1922, sh = 1080, isStudio = false })
    local rt = ClientInit.Init({ env = fx.env, isStudio = false })
    assert.is_nil(rt.views.gm)
    assert.is_nil(fx.byName.btn_gmToggle)
    assert.is_nil(fx.byName.panel_gmDrawer)

    -- 运行期多次缩放不会报错
    local dims = { { 1920, 1441 }, { 2402, 1080 }, { 500, 480 } }
    for idx, dim in ipairs(dims) do
      fx.set_device_resolution(dim[1], dim[2])
      fx.set_time(11.0 + idx * 0.1)
      fx.frameSignal:Fire()
    end
    assert.is_nil(fx.byName.btn_gmToggle)
    assert.is_nil(fx.byName.panel_gmDrawer)

    -- 直接实例化并尝试非 Studio Init + ApplyLayout：安全无操作返回 false
    local standalone = UiGmPanel.new()
    assert.is_false(standalone:Init({
      world = fx.env.game:GetService("World"),
      rootNode = fx.rootNode,
      isStudio = false,
    }))
    assert.is_false(standalone:ApplyLayout(1440, 1080))
    assert.is_false(standalone:ApplyLayout(UiLayout.Compute(500, 480)))
  end)

  it("B. Studio 模式下全 5 档固定预设（实机+参考）与 4:3~21:9 连续横屏：位于左上安全区、不侵入 centerClear、内部零溢出零重叠且无声明式 AdaptMode", function()
    local cases = {
      { name = "4:3 real",       sw = 1920, sh = 1441 },
      { name = "4:3 ref",        sw = 1440, sh = 1080 },
      { name = "16:10 real",     sw = 1920, sh = 1199 },
      { name = "16:10 ref",      sw = 1728, sh = 1080 },
      { name = "16:9 real",      sw = 1922, sh = 1080 },
      { name = "16:9 720p",      sw = 1280, sh = 720 },
      { name = "19:9 real",      sw = 2280, sh = 1080 },
      { name = "20:9 real",      sw = 2402, sh = 1080 },
      { name = "free 1920x1254", sw = 1920, sh = 1254 },
      { name = "free 1920x1413", sw = 1920, sh = 1413 },
      { name = "free 2520x1080", sw = 2520, sh = 1080 },
      { name = "free 1600x1000", sw = 1600, sh = 1000 },
      { name = "free 1024x768",  sw = 1024, sh = 768 },
    }

    local fx = make_relayout_env({ sw = 1922, sh = 1080, isStudio = true })
    local rt = ClientInit.Init({ env = fx.env, isStudio = true })
    assert.is_not_nil(rt.views.gm)
    rt.views.gm:SetExpanded(true)
    rt.views.gm:SelectTab("range")

    for idx, c in ipairs(cases) do
      fx.set_device_resolution(c.sw, c.sh)
      fx.set_time(20.0 + idx * 0.1)
      fx.frameSignal:Fire()

      local layout = UiLayout.Compute(c.sw, c.sh)
      local tag = c.name .. "(" .. c.sw .. "x" .. c.sh .. ")"
      local toggleRect = compute_screen_rect(fx.byName.btn_gmToggle, fx.rootNode)
      local drawerRect = compute_screen_rect(fx.byName.panel_gmDrawer, fx.rootNode)

      -- 1) 开关与抽屉均在左上安全区：safeX 内、topLeftSafeY 下、joystick 上
      assert.is_true(toggleRect.x1 >= layout.safeX - 1e-2, tag .. " toggle left safeX")
      assert.is_true(toggleRect.y2 <= layout.topLeftSafeY + 1e-2, tag .. " toggle topLeftSafeY")
      assert.is_true(toggleRect.y1 >= layout.zones.joystick.y2 - 1e-2, tag .. " toggle above joystick")
      assert.is_true(toggleRect.h >= 44 - 1e-2, tag .. " toggle clickable h")

      assert.is_true(drawerRect.x1 >= layout.safeX - 1e-2, tag .. " drawer left safeX")
      assert.is_true(drawerRect.y2 <= layout.topLeftSafeY + 1e-2, tag .. " drawer topLeftSafeY")
      assert.is_true(drawerRect.y1 >= layout.zones.joystick.y2 - 1e-2, tag .. " drawer above joystick")

      -- 2) 常规 5 档与横屏连续比例不侵入 centerClear 且不与摇杆/左上系统栏重叠
      assert.are.equal(0, overlap_area(toggleRect, layout.zones.centerClear), tag .. " toggle vs centerClear")
      assert.are.equal(0, overlap_area(drawerRect, layout.zones.centerClear), tag .. " drawer vs centerClear")
      assert.are.equal(0, overlap_area(drawerRect, layout.zones.joystick), tag .. " drawer vs joystick")
      assert.are.equal(0, overlap_area(drawerRect, layout.zones.topLeftSys), tag .. " drawer vs topLeftSys")

      -- 3) 抽屉内部节点全部在边界内且零重叠
      assert_gm_internal_geometry(fx, tag)
    end

    -- 4) 纯 Lua 原地更新（禁止声明式 AdaptMode）
    for _, node in ipairs(fx.created) do
      assert.is_nil(node.LeftAdaptMode)
      assert.is_nil(node.RightAdaptMode)
      assert.is_nil(node.TopAdaptMode)
      assert.is_nil(node.BottomAdaptMode)
      assert.is_nil(node.AnchorXAdaptMode)
      assert.is_nil(node.AnchorYAdaptMode)
    end
  end)

  it("C. 极端窄自由比例下抽屉维持最小可用宽保底不坍塌不越屏、内部按钮零溢出零重叠，收起态开关仍在左上安全区内可点击", function()
    local extremes = {
      { name = "narrow 500x480",  sw = 500,  sh = 480 },
      { name = "square 640x640",  sw = 640,  sh = 640 },
      { name = "portrait 720x1280", sw = 720, sh = 1280 },
      { name = "small 800x480",   sw = 800,  sh = 480 },
      { name = "tiny 320x240",    sw = 320,  sh = 240 },
    }

    local fx = make_relayout_env({ sw = 1922, sh = 1080, isStudio = true })
    local rt = ClientInit.Init({ env = fx.env, isStudio = true })
    rt.views.gm:SetExpanded(true)

    for idx, c in ipairs(extremes) do
      fx.set_device_resolution(c.sw, c.sh)
      fx.set_time(30.0 + idx * 0.1)
      fx.frameSignal:Fire()

      local layout = UiLayout.Compute(c.sw, c.sh)
      local safeInnerW = math.max(1, c.sw - 2 * layout.safeX)
      local minExpectedW = math.min(240 * layout.scale, safeInnerW)
      local screenRect = { x1 = 0, y1 = 0, x2 = c.sw, y2 = c.sh, w = c.sw, h = c.sh }
      local tag = c.name .. "(" .. c.sw .. "x" .. c.sh .. ")"

      local toggleRect = compute_screen_rect(fx.byName.btn_gmToggle, fx.rootNode)
      local drawerRect = compute_screen_rect(fx.byName.panel_gmDrawer, fx.rootNode)

      -- 不越屏
      assert_inside(toggleRect, screenRect, tag .. " toggle screen")
      assert_inside(drawerRect, screenRect, tag .. " drawer screen")

      -- 展开态抽屉维持最小可用宽度保底，且不超过安全区
      if c.sw == 500 and c.sh == 480 then
        assert.is_true(layout.gm.isCompactFallback, tag .. " expected compact fallback")
      end
      assert.is_true(drawerRect.w >= minExpectedW - 1e-2, tag .. " min usable width")
      assert.is_true(drawerRect.x1 >= layout.safeX - 1e-2, tag .. " drawer left safeX")
      assert.is_true(drawerRect.x2 <= c.sw - layout.safeX + 1e-2, tag .. " drawer right safeX")

      -- 收起态开关始终处于左上安全区内清晰可点击
      assert.is_true(toggleRect.x1 >= layout.safeX - 1e-2, tag .. " toggle left safeX")
      assert.is_true(toggleRect.y2 <= layout.topLeftSafeY + 1e-2, tag .. " toggle topLeftSafeY")
      assert.is_true(toggleRect.w >= math.min(120, safeInnerW) - 1e-2, tag .. " toggle clickable w")
      assert.is_true(toggleRect.h >= math.min(44, layout.topLeftSafeY) - 1e-2, tag .. " toggle clickable h")

      -- 抽屉内部所有控件零溢出零负宽零重叠
      assert_gm_internal_geometry(fx, tag)
    end
  end)

  it("D. 展开并切至 range 页签修改批量假人/AI 水位与状态后连续缩放：零新建/销毁/查找，全部调试态完整保留且几何同步更新", function()
    local fx = make_relayout_env({ sw = 1922, sh = 1080, isStudio = true })
    local rt = ClientInit.Init({ env = fx.env, isStudio = true })
    local gm = rt.views.gm

    -- 展开抽屉并切换至 range 页签，修改批量参数、AI 水位并注入状态与 Ack
    fx.byName.btn_gmToggle.OnClicked:Fire("p1")
    fx.byName.btn_gmTab_range.OnClicked:Fire("p1")
    fx.byName.btn_gmBatchPreset_maxed.OnClicked:Fire("p1")
    fx.byName.btn_gmBatchCount_50.OnClicked:Fire("p1")
    fx.byName.btn_gmBatchPlus.OnClicked:Fire("p1")
    local expectedBatchCount = 50 + Config.GM_BATCH_STEP
    fx.byName.btn_gmAiTarget_60.OnClicked:Fire("p1")

    gm:UpdateState({
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 7,
      aliveBladeCount = 12,
      bladeCount = 12,
      killCount = 9,
    })
    gm:OnAck({ kind = "gm_ack", ok = true, action = "ai_set_target", target = 60 })

    local origDrawerW = fx.byName.panel_gmDrawer.Size.x
    local origDrawerY = fx.byName.panel_gmDrawer.Position.y
    local origStatusTxt = fx.byName.label_gmStatus.Text
    assert.are.equal("AI 目标人数: 60", origStatusTxt)
    assert.are.equal(tostring(expectedBatchCount), fx.byName.label_gmBatchCount.Text)

    fx.reset_create_count()
    fx.reset_find_count()

    local resizeSeq = {
      { 1920, 1441 },
      { 500,  480 },
      { 2402, 1080 },
      { 1440, 1080 },
    }
    for i, dim in ipairs(resizeSeq) do
      fx.set_device_resolution(dim[1], dim[2])
      fx.set_time(40.0 + i * 0.1)
      fx.frameSignal:Fire()
    end

    -- 零新建、零查找、零销毁
    assert.are.equal(0, fx.get_create_count())
    assert.are.equal(0, fx.get_find_count())
    for _, n in ipairs(fx.created) do
      assert.is_false(n.removed)
    end

    -- 全部运行态保留
    assert.is_true(gm:GetExpanded())
    assert.is_false(fx.byName.btn_gmToggle.Visible)
    assert.is_true(fx.byName.panel_gmDrawer.Visible)
    assert.are.equal("range", gm:GetActiveTab())
    assert.is_true(fx.byName.list_gmActions_range.Visible)
    assert.is_false(fx.byName.list_gmActions_self.Visible)
    assert.is_true(fx.byName.bar_gmTabAccent_range.Visible)
    assert.are.equal(tostring(expectedBatchCount), fx.byName.label_gmBatchCount.Text)
    assert.are.equal(origStatusTxt, fx.byName.label_gmStatus.Text)
    local style = UiStyle.STYLE
    assert.are.equal(style.BTN_CTA_BLUE_COLOR.r, fx.byName.btn_gmAiTarget_60.Color.r)
    assert.are.equal(style.PARCHMENT_INSET_COLOR.r, fx.byName.btn_gmAiTarget_0.Color.r)

    -- 几何确实同步到最终画幅 1440x1080（区别于初始 1922x1080）
    local finalLayout = UiLayout.Compute(1440, 1080)
    assert.is_true(math.abs(fx.byName.panel_gmDrawer.Size.x - origDrawerW) > 5 or math.abs(fx.byName.panel_gmDrawer.Position.y - origDrawerY) > 5)
    assert.is_near(finalLayout.gm.drawerSize.w, fx.byName.panel_gmDrawer.Size.x, 1e-2)
    assert.is_near(finalLayout.gm.drawerSize.h, fx.byName.panel_gmDrawer.Size.y, 1e-2)
    assert.is_near(finalLayout.gm.toggleCenter.x, fx.byName.btn_gmToggle.Position.x, 1e-2)
    assert.is_near(finalLayout.gm.toggleCenter.y, fx.byName.btn_gmToggle.Position.y, 1e-2)
    assert_gm_internal_geometry(fx, "after resize 1440x1080")

    -- 点击「清空AI蛋仔」并收到 target=0 ACK 后高亮切回 AI:0，且再次缩放仍保留 AI:0 高亮且零新建/零查找
    local clearBefore = #fx.gmEventsSent
    fx.byName.btn_gmAct_ai_clear_bots.OnClicked:Fire("p1")
    assert.are.equal(clearBefore + 1, #fx.gmEventsSent)
    assert.are.equal("ai_clear_bots", fx.gmEventsSent[#fx.gmEventsSent].action)
    gm:OnAck({ kind = "gm_ack", ok = true, action = "ai_clear_bots", target = 0 })
    assert.are.equal("已执行: 清空AI蛋仔", fx.byName.label_gmStatus.Text)
    assert.are.equal(style.BTN_CTA_BLUE_COLOR.r, fx.byName.btn_gmAiTarget_0.Color.r)
    assert.are.equal(style.PARCHMENT_INSET_COLOR.r, fx.byName.btn_gmAiTarget_60.Color.r)
    assert.is_true(gm:ApplyLayout(1920, 1080))
    assert.are.equal(style.BTN_CTA_BLUE_COLOR.r, fx.byName.btn_gmAiTarget_0.Color.r)
    assert.are.equal(style.PARCHMENT_INSET_COLOR.r, fx.byName.btn_gmAiTarget_60.Color.r)
    assert.are.equal(0, fx.get_create_count())
    assert.are.equal(0, fx.get_find_count())

    -- 缩放后点击“批量铺”仍沿用保留的 preset="maxed" 与 count
    local sentBefore = #fx.gmEventsSent
    fx.byName.btn_gmBatchSpawn.OnClicked:Fire("p1")
    assert.are.equal(sentBefore + 1, #fx.gmEventsSent)
    local lastCmd = fx.gmEventsSent[#fx.gmEventsSent]
    assert.are.equal("spawn_dummy_batch", lastCmd.action)
    assert.are.equal("maxed", lastCmd.preset)
    assert.are.equal(expectedBatchCount, lastCmd.count)
    assert.is_true(GmProtocol.validate_command(lastCmd))

    -- 收起后再次运行期缩放（并验证直接传 (sw, sh) 调用 ApplyLayout）：保持收起态且开关同步到新安全区
    fx.byName.btn_gmClose.OnClicked:Fire("p1")
    assert.is_false(gm:GetExpanded())
    assert.is_true(gm:ApplyLayout(2280, 1080))
    assert.is_false(gm:GetExpanded())
    assert.is_true(fx.byName.btn_gmToggle.Visible)
    assert.is_false(fx.byName.panel_gmDrawer.Visible)
    local layout19 = UiLayout.Compute(2280, 1080)
    assert.is_near(layout19.gm.toggleCenter.x, fx.byName.btn_gmToggle.Position.x, 1e-2)
    assert.is_near(layout19.gm.toggleCenter.y, fx.byName.btn_gmToggle.Position.y, 1e-2)
    assert.are.equal(0, fx.get_create_count())
    assert.are.equal(0, fx.get_find_count())
  end)

  it("E. 顶栏标题与状态在五档下使用紧凑单行字号与精简格式，避免裁切与折行 (#59)", function()
    local fx = make_relayout_env({ sw = 1922, sh = 1080 })
    local rt = ClientInit.start({ env = fx.env, isStudio = true })
    local gm = rt.views.gm
    gm:SetExpanded(true)
    gm:UpdateState({
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 3,
      aliveBladeCount = 5,
      bladeCount = 5,
      kills = 0,
      invulnerableRemain = 3.5,
    })

    assert.are.equal("Lv.3 刀5/5 杀0 [无敌]", fx.byName.label_gmStatus.Text)
    local presets = {
      { name = "4:3", sw = 1920, sh = 1440 },
      { name = "16:10", sw = 1920, sh = 1200 },
      { name = "16:9", sw = 1922, sh = 1080 },
      { name = "19:9", sw = 2280, sh = 1080 },
      { name = "20:9", sw = 2402, sh = 1080 },
    }
    for _, preset in ipairs(presets) do
      local layout = UiLayout.Compute(preset.sw, preset.sh)
      assert.is_true(gm:ApplyLayout(preset.sw, preset.sh))
      assert.is_true(fx.byName.label_gmTitle.FontSize <= math.ceil(17 * layout.scale), preset.name .. " title font")
      assert.is_true(fx.byName.label_gmStatus.FontSize <= math.ceil(14 * layout.scale), preset.name .. " status font")
      assert.is_true(fx.byName.label_gmStatus.Size.x > fx.byName.label_gmTitle.Size.x, preset.name .. " status wider than title")
    end
  end)
end)
