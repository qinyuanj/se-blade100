local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local ClientInit = require("client.app.api").Bootstrap
local UiLayout = require("client.ui_kit.api").UiLayout
local CombatJuice2D = require("client.ui_kit.api").CombatJuice2D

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

local function make_hud_env(opts)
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
    GetDeviceResolution = function() return { x = sw, y = sh } end,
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
    WorldToScreenPoint = function()
      return { x = sw * 0.95, y = sh * 0.05, z = 10 }, false
    end,
  }

  local services = {
    World = {
      GetServerTime = function() return serverTime end,
      CreateUnit = function(_, className, desc)
        if className == "RenderUnit" or className == "EffectUnit" or className == "SoundUnit" then
          return { ModelVisible = false, Scale = nil, PivotTo = function() end, Destroy = function() end }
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
    UserInputService = {
      InputBegan = inputSignal,
      ConvertScreenToUIPosition = function(_, sp)
        return { x = sp.x, y = sh - sp.y }
      end,
    },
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
    fxSignal = fxSignal,
    frameSignal = frameSignal,
    set_time = function(t) serverTime = t end,
    set_device_resolution = function(nw, nh)
      sw = nw
      sh = nh
      cameraService.ViewportSize = { x = nw, y = nh }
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
  return { x1 = x1, y1 = y1, x2 = x1 + w, y2 = y1 + h, w = w, h = h, cx = x1 + w * 0.5, cy = y1 + h * 0.5, sx = sx, sy = sy }
end

local function overlap_area(a, b, eps)
  eps = eps or 1e-2
  local ox = math.min(a.x2, b.x2) - math.max(a.x1, b.x1)
  local oy = math.min(a.y2, b.y2) - math.max(a.y1, b.y1)
  if ox <= eps or oy <= eps then
    return 0
  end
  return ox * oy
end

local function assert_inside(inner, outer, label, tol)
  tol = tol or 1e-2
  assert.is_true(inner.x1 >= outer.x1 - tol, label .. " left out: " .. tostring(inner.x1) .. " < " .. tostring(outer.x1))
  assert.is_true(inner.x2 <= outer.x2 + tol, label .. " right out: " .. tostring(inner.x2) .. " > " .. tostring(outer.x2))
  assert.is_true(inner.y1 >= outer.y1 - tol, label .. " bottom out: " .. tostring(inner.y1) .. " < " .. tostring(outer.y1))
  assert.is_true(inner.y2 <= outer.y2 + tol, label .. " top out: " .. tostring(inner.y2) .. " > " .. tostring(outer.y2))
end

local function assert_vignette_full_screen(byName, rootNode, sw, sh, tag)
  local topR = compute_screen_rect(byName.img_hitVignetteTop, rootNode)
  local botR = compute_screen_rect(byName.img_hitVignetteBottom, rootNode)
  local leftR = compute_screen_rect(byName.img_hitVignetteLeft, rootNode)
  local rightR = compute_screen_rect(byName.img_hitVignetteRight, rootNode)

  assert.is_near(0, topR.x1, 0.5, tag .. " vignette top x1")
  assert.is_near(sw, topR.x2, 0.5, tag .. " vignette top x2")
  assert.is_near(sh, topR.y2, 0.5, tag .. " vignette top y2")
  assert.is_true(topR.h >= 1, tag .. " vignette top h")

  assert.is_near(0, botR.x1, 0.5, tag .. " vignette bot x1")
  assert.is_near(sw, botR.x2, 0.5, tag .. " vignette bot x2")
  assert.is_near(0, botR.y1, 0.5, tag .. " vignette bot y1")
  assert.is_true(botR.h >= 1, tag .. " vignette bot h")

  assert.is_near(0, leftR.x1, 0.5, tag .. " vignette left x1")
  assert.is_near(0, leftR.y1, 0.5, tag .. " vignette left y1")
  assert.is_near(sh, leftR.y2, 0.5, tag .. " vignette left y2")
  assert.is_true(leftR.w >= 1, tag .. " vignette left w")

  assert.is_near(sw, rightR.x2, 0.5, tag .. " vignette right x2")
  assert.is_near(0, rightR.y1, 0.5, tag .. " vignette right y1")
  assert.is_near(sh, rightR.y2, 0.5, tag .. " vignette right y2")
  assert.is_true(rightR.w >= 1, tag .. " vignette right w")
end

local function make_full_combat_stats()
  return {
    state = Config.PLAYER_STATE.ALIVE,
    bladeLevel = 6,
    bladeMaxDur = 54,
    bladeCount = 6,
    aliveBladeCount = 0,
    bladeSpeedDeg = 180,
    bladeLength = 5.0,
    walkSpeed = 7.8,
    health = 140,
    maxHealth = 200,
    invulnerableRemain = 4.2,
    stunRemain = 2.1,
    slowRemain = 6.5,
    reforgeRemain = 1.8,
    heldItem = "Flashbang",
    isStunned = true,
    canUseHeldItem = false,
    killCount = 9,
    isLeader = true,
    permStats = { lv = 2, cnt = 1, spd = 1, len = 0, move = 2, hp = 1 },
    runStats = { lv = 3, cnt = 2, spd = 2, len = 2, move = 1, hp = 2 },
    caps = {
      bladeLevel = true,
      bladeCount = false,
      bladeSpeed = true,
      bladeLength = false,
      walkSpeed = true,
      maxHealth = false,
    },
  }
end

local function assert_no_adapt_mode(created)
  local adaptKeys = {
    "LeftAdaptMode", "RightAdaptMode", "TopAdaptMode", "BottomAdaptMode",
    "AnchorXAdaptMode", "AnchorYAdaptMode",
  }
  for _, n in ipairs(created) do
    for _, k in ipairs(adaptKeys) do
      local v = n[k]
      assert.is_true(v == nil or v == 0, "禁止声明式 AdaptMode 冲突: " .. tostring(n.Name) .. "." .. k)
    end
  end
end

local function assert_hud_geometry_compliant(byName, rootNode, sw, sh, tag)
  local layout = UiLayout.Compute(sw, sh)
  local screenRect = { x1 = 0, y1 = 0, x2 = sw, y2 = sh }

  local regions = {
    { key = "topBar",      node = byName.panel_topBarOuter },
    { key = "bladeSlots",  node = byName.panel_bladeSlotsOuter },
    { key = "ctrlShield",  node = byName.panel_ctrlShield },
    { key = "ctrlStun",    node = byName.panel_ctrlStun },
    { key = "ctrlSlow",    node = byName.panel_ctrlSlow },
    { key = "miniBoard",   node = byName.panel_miniBoard },
    { key = "statsToggle", node = byName.btn_statsToggle },
    { key = "statsGrid",   node = byName.panel_statsGrid },
    { key = "useItem",     node = byName.btn_useHeldItem },
    { key = "fxBanner",    node = byName.panel_fxBanner },
  }

  local rects = {}
  for _, r in ipairs(regions) do
    assert.is_not_nil(r.node, tag .. " missing node " .. r.key)
    local rc = compute_screen_rect(r.node, rootNode)
    assert_inside(rc, screenRect, tag .. " " .. r.key)
    rects[r.key] = rc
  end

  for i = 1, #regions do
    for j = i + 1, #regions do
      local a, b = regions[i], regions[j]
      assert.are.equal(0, overlap_area(rects[a.key], rects[b.key]),
        tag .. " HUD overlap: " .. a.key .. " vs " .. b.key)
    end
  end

  local coreZones = {
    { name = "joystick",    rect = layout.zones.joystick },
    { name = "jump",        rect = layout.zones.jump },
    { name = "topLeftSys",  rect = layout.zones.topLeftSys },
    { name = "topRightSys", rect = layout.zones.topRightSys },
    { name = "centerClear", rect = layout.zones.centerClear },
  }
  local jumpCoreRect = {
    x1 = layout.zones.jumpCore.cx - layout.zones.jumpCore.radius,
    y1 = layout.zones.jumpCore.cy - layout.zones.jumpCore.radius,
    x2 = layout.zones.jumpCore.cx + layout.zones.jumpCore.radius,
    y2 = layout.zones.jumpCore.cy + layout.zones.jumpCore.radius,
  }
  local rollCoreRect = {
    x1 = layout.zones.rollCore.cx - layout.zones.rollCore.radius,
    y1 = layout.zones.rollCore.cy - layout.zones.rollCore.radius,
    x2 = layout.zones.rollCore.cx + layout.zones.rollCore.radius,
    y2 = layout.zones.rollCore.cy + layout.zones.rollCore.radius,
  }
  coreZones[#coreZones + 1] = { name = "jumpCore", rect = jumpCoreRect }
  coreZones[#coreZones + 1] = { name = "rollCore", rect = rollCoreRect }

  for _, r in ipairs(regions) do
    for _, cz in ipairs(coreZones) do
      if not (r.key == "useItem" and cz.name == "jump") then
        assert.are.equal(0, overlap_area(rects[r.key], cz.rect),
          tag .. " " .. r.key .. " overlaps " .. cz.name)
      end
    end
  end

  local jdx = rects.useItem.cx - layout.zones.jumpCore.cx
  local jdy = rects.useItem.cy - layout.zones.jumpCore.cy
  assert.is_true(math.sqrt(jdx * jdx + jdy * jdy) >= 160 * layout.scale,
    tag .. " useItem vs jumpCore center distance >= 160*scale")

  -- 三枚控制胶囊居中、有序、零重叠
  assert.is_true(rects.ctrlShield.x2 <= rects.ctrlStun.x1 + 1e-2, tag .. " ctrl shield/stun gap")
  assert.is_true(rects.ctrlStun.x2 <= rects.ctrlSlow.x1 + 1e-2, tag .. " ctrl stun/slow gap")
  assert.is_near(sw * 0.5, rects.ctrlStun.cx, 1.0, tag .. " ctrl center")

  -- 顶部横幅居中且不撞迷你榜
  assert.is_near(sw * 0.5, rects.fxBanner.cx, 1.0, tag .. " banner center")
  assert.is_true(rects.fxBanner.x2 <= rects.miniBoard.x1 + 1e-2, tag .. " banner vs miniBoard")

  -- 4:3 与 720p 下道具按钮 >= 80x80
  if sw >= 1024 and sh >= 720 then
    assert.is_true(rects.useItem.w >= 80 - 1e-3 and rects.useItem.h >= 80 - 1e-3,
      tag .. " useItem touch >= 80x80, got " .. tostring(rects.useItem.w) .. "x" .. tostring(rects.useItem.h))
  end

  -- 内部子组件无溢出且无垂直重叠：迷你榜 3 行与底条、属性格上下行、道具锁印
  local miniBtnRect = compute_screen_rect(byName.btn_openBoards, rootNode)
  local miniRow3Rect = compute_screen_rect(byName.label_miniRow_3, rootNode)
  local miniSelfRect = compute_screen_rect(byName.bg_miniSelf, rootNode)
  assert_inside(miniRow3Rect, miniBtnRect, tag .. " miniRow3 inside")
  assert_inside(miniSelfRect, miniBtnRect, tag .. " miniSelf inside")
  assert.are.equal(0, overlap_area(miniRow3Rect, miniSelfRect), tag .. " miniRow3 vs miniSelf")

  local statInnerRect = compute_screen_rect(byName.panel_stat_lv_inner, rootNode)
  local statNameRect = compute_screen_rect(byName.label_statName_lv, rootNode)
  local statValRect = compute_screen_rect(byName.label_stat_lv, rootNode)
  assert_inside(statNameRect, statInnerRect, tag .. " statName inside")
  assert_inside(statValRect, statInnerRect, tag .. " statVal inside")
  assert.are.equal(0, overlap_area(statNameRect, statValRect), tag .. " statName vs statVal")

  local lockRect = compute_screen_rect(byName.badge_heldLock, rootNode)
  assert_inside(lockRect, rects.useItem, tag .. " heldLock inside useItem")

  assert_vignette_full_screen(byName, rootNode, sw, sh, tag)
end

describe("blade100 combat HUD & CombatJuice2D multi-aspect relayout (#55)", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("A1. 5 档固定预设与 4:3~21:9 连续自由比例：全功能区零重叠、退出中心净空、无 AdaptMode 冲突", function()
    local fx = make_hud_env({ sw = 1922, sh = 1080 })
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud
    assert.is_function(hudView.ApplyLayout)

    hudView:SetStatsExpanded(true)
    hudView:UpdateHud(make_full_combat_stats(), 0, 10.0)
    hudView:PushFxEvent({ type = "red_name_enter", userId = "p2", nickname = "刀王" }, "p1", 10.0)
    assert_no_adapt_mode(fx.created)

    local aspects = {
      { "4:3 real",   1920, 1441 },
      { "4:3 ref",    1440, 1080 },
      { "4:3 small",  1024, 768  },
      { "16:10 real", 1920, 1199 },
      { "16:10 ref",  1728, 1080 },
      { "16:10 sm",   1280, 800  },
      { "16:9 real",  1922, 1080 },
      { "16:9 ref",   1920, 1080 },
      { "16:9 720p",  1280, 720  },
      { "19:9 real",  2280, 1080 },
      { "20:9 real",  2402, 1080 },
      { "20:9 ref",   2400, 1080 },
      { "free 1.45",  1920, 1324 },
      { "free 1.50",  1920, 1280 },
      { "free 1.85",  2000, 1080 },
      { "free 2.33",  2520, 1080 },
    }

    fx.reset_create_count()
    fx.reset_find_count()
    local t = 10.1
    for _, item in ipairs(aspects) do
      local tag, w, h = item[1], item[2], item[3]
      fx.set_device_resolution(w, h)
      t = t + 0.05
      fx.set_time(t)
      fx.frameSignal:Fire(0.05)
      assert_hud_geometry_compliant(fx.byName, fx.rootNode, w, h, tag)
    end

    assert.are.equal(0, fx.get_create_count(), "运行期多画幅重排不得新建节点")
    assert.are.equal(0, fx.get_find_count(), "运行期多画幅重排不得调用 FindFirstChild")
  end)

  it("A2. 极端自由比例 (<4:3 与 >21:9) 不崩溃、核心交互按钮不越屏且暗角满屏无漏边", function()
    local fx = make_hud_env({ sw = 1922, sh = 1080 })
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud
    hudView:SetStatsExpanded(true)
    hudView:UpdateHud(make_full_combat_stats(), 0, 10.0)

    local extremes = {
      { "narrow 800x480",    800,  480  },
      { "square 900x900",    900,  900  },
      { "portrait 600x800",  600,  800  },
      { "ultrawide 3440",    3440, 1080 },
      { "ultrawide 2560x800",2560, 800  },
    }

    fx.reset_create_count()
    fx.reset_find_count()
    local t = 10.1
    for _, item in ipairs(extremes) do
      local tag, w, h = item[1], item[2], item[3]
      fx.set_device_resolution(w, h)
      t = t + 0.05
      fx.set_time(t)
      fx.frameSignal:Fire(0.05)

      local screenRect = { x1 = 0, y1 = 0, x2 = w, y2 = h }
      for _, key in ipairs({ "btn_useHeldItem", "btn_statsToggle", "btn_openBoards", "panel_topBarOuter", "panel_bladeSlotsOuter" }) do
        local rc = compute_screen_rect(fx.byName[key], fx.rootNode)
        assert_inside(rc, screenRect, tag .. " " .. key)
        assert.is_true(rc.w > 0 and rc.h > 0, tag .. " " .. key .. " positive size")
      end
      assert_vignette_full_screen(fx.byName, fx.rootNode, w, h, tag)
    end

    assert.are.equal(0, fx.get_create_count())
    assert.are.equal(0, fx.get_find_count())
  end)

  it("B1. 战斗中运行期连续缩放：零新建/销毁/Find，完整保留属性展开、道具、重铸、控制胶囊、横幅、压制态与在播 2D 动效", function()
    local fx = make_hud_env({ sw = 1922, sh = 1080 })
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud

    hudView:SetLocalUserId("p1")
    hudView:SetStatsExpanded(true)
    hudView:UpdateHud(make_full_combat_stats(), 0, 10.0)
    hudView:UpdateMiniBoard({ userId = "p2", name = "刀王", killCount = 12 }, Protocol.build_room_leaderboards_payload({
      killBoard = {
        { rank = 1, userId = "p2", name = "刀王", score = 12, isLeader = true },
        { rank = 2, userId = "p1", name = "我", score = 9 },
      },
    }), "p1")
    hudView:UpdateLeaderArrow({ visible = true, edgeX = 1880, edgeY = 900, alpha = 1.0, distance = 42, screenAngleDeg = 45 })

    -- 触发高优横幅、受击红晕、FCT 飘字与多杀大字
    hudView:PushFxEvent({ type = "red_name_enter", userId = "p2", nickname = "刀王" }, "p1", 10.0)
    hudView:PushFxEvent({
      type = "player_hit", attackerId = "p2", victimId = "p1",
      damage = 36, maxHealth = 200, hitDirX = -1, hitDirZ = 0,
    }, "p1", 10.0)
    hudView:PushFxEvent({ type = "player_kill", killerId = "p1", victimId = "p3", multiKillCount = 3 }, "p1", 10.0)

    local fctNode = fx.byName.label_fct_1
    local mkNode = fx.byName.label_multiKill
    assert.is_true(fctNode.Visible)
    assert.is_true(mkNode.Visible)
    assert.is_true(fx.byName.img_hitVignetteRight.Visible)
    local vignetteOpBefore = fx.byName.img_hitVignetteRight.Opacity

    fx.reset_create_count()
    fx.reset_find_count()

    -- 推进一帧并连续缩放画幅（1922x1080 -> 1920x1441 -> 1280x720 -> 2402x1080）
    local resizeSeq = {
      { 1920, 1441 },
      { 1280, 720  },
      { 2402, 1080 },
    }
    local now = 10.0
    for _, dim in ipairs(resizeSeq) do
      fx.set_device_resolution(dim[1], dim[2])
      now = now + 0.05
      fx.set_time(now)
      fx.frameSignal:Fire(0.05)

      assert.are.equal(0, fx.get_create_count())
      assert.are.equal(0, fx.get_find_count())
      for _, n in ipairs(fx.created) do
        assert.is_false(n.removed, "运行期重排不得销毁节点: " .. tostring(n.Name))
      end

      -- 运行态完整保留
      assert.is_true(hudView:IsStatsExpanded())
      assert.is_true(fx.byName.panel_statsGrid.Visible)
      assert.are.equal("属性面板 ▲", fx.byName.btn_statsToggle_label.Text)
      assert.are.equal("Lv.6", fx.byName.label_stat_lv.Text)
      assert.is_true(fx.byName.badge_statCap_lv.Visible)
      assert.are.equal("震撼弹", fx.byName.label_heldItem.Text)
      assert.is_true(fx.byName.badge_heldLock.Visible)
      assert.is_true(fx.byName.panel_reforge.Visible)
      assert.are.equal("1.8s", fx.byName.label_reforge.Text)
      assert.is_true(fx.byName.panel_ctrlShield.Visible)
      assert.is_true(fx.byName.panel_ctrlStun.Visible)
      assert.is_true(fx.byName.panel_ctrlSlow.Visible)
      assert.is_true(fx.byName.panel_fxBanner.Visible)
      assert.matches("刀王", fx.byName.label_fxBanner.Text)

      -- 在播 2D 动效未被中断且已映射到新画幅
      assert.is_true(fctNode.Visible)
      assert.is_true(mkNode.Visible)
      assert.is_near(dim[1] * 0.5, mkNode.Position.x, 1.5)
      assert.is_near(dim[2] * 0.30, mkNode.Position.y, 1.5)
      assert.is_true(fx.byName.img_hitVignetteRight.Visible)
      assert.is_true(fx.byName.img_hitVignetteRight.Opacity > 0 and fx.byName.img_hitVignetteRight.Opacity <= vignetteOpBefore)
      assert_vignette_full_screen(fx.byName, fx.rootNode, dim[1], dim[2], dim[1] .. "x" .. dim[2])
    end

    -- 压制态在运行期缩放时完整保留
    hudView:SetCombatHudSuppressed(true)
    assert.is_false(fx.byName.panel_combatHud.Visible)
    fx.set_device_resolution(1920, 1199)
    fx.set_time(now + 0.05)
    fx.frameSignal:Fire(0.05)
    assert.is_true(hudView:IsCombatHudSuppressed())
    assert.is_false(fx.byName.panel_combatHud.Visible)
    assert.is_near(1920, fx.byName.panel_combatHud.Size.x, 0.5)
    assert.is_near(1199, fx.byName.panel_combatHud.Size.y, 0.5)

    -- 支持直接 ApplyLayout(sw, sh) 双参数签名，且重排后横幅队列正常续播
    hudView:SetCombatHudSuppressed(false)
    hudView:ApplyLayout(1440, 1080)
    assert.is_near(1440, fx.byName.panel_combatHud.Size.x, 0.5)
    assert.is_near(1080, fx.byName.panel_combatHud.Size.y, 0.5)
    assert.are.equal(0, fx.get_create_count())
    assert.are.equal(0, fx.get_find_count())
    fx.set_time(14.0)
    fx.frameSignal:Fire(0.1)
    assert.is_true(fx.byName.panel_fxBanner.Visible)
    assert.matches("三杀", fx.byName.label_fxBanner.Text)
  end)

  it("B2. 弹窗压制期间缩放后解除压制，榜首箭头立即以新画布安全区落位且无单帧回弹", function()
    local fx = make_hud_env({ sw = 1922, sh = 1080 })
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud

    -- 1) 在 1922x1080 下显示榜首箭头（靠近右缘）
    hudView:UpdateLeaderArrow({
      visible = true,
      edgeX = 1880,
      edgeY = 620,
      angleDeg = 15,
      distance = 42,
      viewportWidth = 1922,
      viewportHeight = 1080,
    })
    assert.is_true(fx.byName.img_leaderArrow.Visible)

    -- 2) 打开弹窗压制战斗 HUD -> 运行期切换到 1280x720
    hudView:SetCombatHudSuppressed(true)
    assert.is_false(fx.byName.img_leaderArrow.Visible)

    assert.is_true(hudView:ApplyLayout(1280, 720))

    -- 3) 关闭弹窗解除压制 -> 当帧立即断言箭头位置与尺寸已处于 1280x720 新画布安全区，绝不回弹到旧坐标
    hudView:SetCombatHudSuppressed(false)
    assert.is_true(fx.byName.img_leaderArrow.Visible)
    local newLayout = UiLayout.Compute(1280, 720)
    local arrowPos = fx.byName.img_leaderArrow.Position
    local arrowSize = fx.byName.img_leaderArrow.Size
    local expectedEdge = 42 * newLayout.scale
    local pad = 46 * newLayout.scale
    assert.is_near(expectedEdge, arrowSize.x, 1.0, "解除压制后箭头尺寸应为新画布尺度")
    assert.is_near(expectedEdge, arrowSize.y, 1.0, "解除压制后箭头高度应为新画布尺度")
    assert.is_true(arrowPos.x >= newLayout.safeX + pad - 1.0 and arrowPos.x <= 1280 - newLayout.safeX - pad + 1.0,
      "解除压制后箭头 x 须在 1280x720 安全区内，实际=" .. tostring(arrowPos.x))
    assert.is_true(arrowPos.y >= newLayout.safeBottom + pad - 1.0 and arrowPos.y <= newLayout.topSafeY - pad + 1.0,
      "解除压制后箭头 y 须在 1280x720 安全区内，实际=" .. tostring(arrowPos.y))
  end)

  it("B3. 1080p 与五档实机分辨率下属性展开面板名称/数值/封顶标签字号不超过各自子行高度", function()
    local fx = make_hud_env({ sw = 1920, sh = 1080 })
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud
    hudView:SetStatsExpanded(true)
    hudView:UpdateHud(make_full_combat_stats(), 0, 10.0)

    local presets = {
      { "16:9 ref",   1920, 1080 },
      { "16:9 real",  1922, 1080 },
      { "19:9 real",  2280, 1080 },
      { "20:9 real",  2402, 1080 },
      { "4:3 real",   1920, 1441 },
    }
    local statKeys = { "lv", "cnt", "spd", "len", "move", "hp" }
    local t = 10.1
    for _, p in ipairs(presets) do
      local tag, w, h = p[1], p[2], p[3]
      fx.set_device_resolution(w, h)
      t = t + 0.05
      fx.set_time(t)
      fx.frameSignal:Fire(0.05)
      for _, k in ipairs(statKeys) do
        local nameLbl = fx.byName["label_statName_" .. k]
        local valLbl = fx.byName["label_stat_" .. k]
        local capLbl = fx.byName["label_statCap_" .. k]
        assert.is_not_nil(nameLbl)
        assert.is_not_nil(valLbl)
        assert.is_not_nil(capLbl)
        assert.is_true(nameLbl.FontSize >= 11 and nameLbl.FontSize <= nameLbl.Size.y + 1e-4,
          string.format("%s statName_%s FontSize=%s 超过行高=%s", tag, k, tostring(nameLbl.FontSize), tostring(nameLbl.Size.y)))
        assert.is_true(valLbl.FontSize >= 11 and valLbl.FontSize <= valLbl.Size.y + 1e-4,
          string.format("%s stat_%s FontSize=%s 超过行高=%s", tag, k, tostring(valLbl.FontSize), tostring(valLbl.Size.y)))
        assert.is_true(capLbl.FontSize >= 11 and capLbl.FontSize <= capLbl.Size.y + 1e-4,
          string.format("%s statCap_%s FontSize=%s 超过行高=%s", tag, k, tostring(capLbl.FontSize), tostring(capLbl.Size.y)))
      end
    end
  end)

  it("C1. CombatJuice2D:Relayout 独立验证：在播 FCT 与多杀按比例平滑重映射且自然结束", function()
    local function mk_node()
      return { Visible = false, Opacity = 0, Text = "", Percent = 100, FontSize = 24, Position = { x = 0, y = 0 }, Size = { x = 10, y = 10 } }
    end
    local nodes = {
      bar_hpGhost = mk_node(),
      panel_topBarOuter = mk_node(),
      label_hpDelta = mk_node(),
      img_hitVignetteTop = mk_node(),
      img_hitVignetteBottom = mk_node(),
      img_hitVignetteLeft = mk_node(),
      img_hitVignetteRight = mk_node(),
      label_multiKill = mk_node(),
      fctLabels = { mk_node(), mk_node() },
    }
    local l1 = UiLayout.Compute(1920, 1080)
    local l2 = UiLayout.Compute(1280, 720)
    local juice = CombatJuice2D.new({ nodes = nodes, layout = l1, localUserId = "p1" })
    assert.is_function(juice.Relayout)

    juice:push_fx_event({ type = "player_hit", attackerId = "p1", victimId = "e1", damage = 28, maxHealth = 100 }, "p1", 1.0)
    juice:push_fx_event({ type = "player_kill", killerId = "p1", victimId = "e1", multiKillCount = 3 }, "p1", 1.0)
    juice:step(1.2, 0.2)
    local oldX, oldY = nodes.fctLabels[1].Position.x, nodes.fctLabels[1].Position.y
    local oldFs = nodes.fctLabels[1].FontSize

    juice:Relayout(l2)
    assert.is_true(nodes.fctLabels[1].Visible)
    assert.is_true(nodes.label_multiKill.Visible)
    assert.is_near(oldX * (1280 / 1920), nodes.fctLabels[1].Position.x, 1.5)
    assert.is_near(oldY * (720 / 1080), nodes.fctLabels[1].Position.y, 1.5)
    assert.is_true(nodes.fctLabels[1].FontSize < oldFs)
    assert.is_near(640, nodes.label_multiKill.Position.x, 1.0)
    assert.is_near(720 * 0.30, nodes.label_multiKill.Position.y, 1.0)

    juice:step(3.0, 1.8)
    assert.is_false(nodes.fctLabels[1].Visible)
    assert.is_false(nodes.label_multiKill.Visible)
  end)

  it("C2. 保护态状态胶囊在多宽高比与运行期重排中界内、居中、零重叠且零节点重建", function()
    local resolutions = {
      { "16:9", 1920, 1080 },
      { "21:9", 2402, 1080 },
      { "4:3",  1920, 1441 },
      { "720p", 1280, 720  },
    }
    local fx = make_hud_env({ sw = 1920, sh = 1080 })
    local rt = ClientInit.Init({ env = fx.env })
    local hudView = rt.views.hud

    local stats = make_full_combat_stats()
    stats.invulnerableRemain = 0.0
    stats.protectedRemain = 4.6
    hudView:UpdateHud(stats, 0, 10.0)
    fx.reset_create_count()
    fx.reset_find_count()

    local t = 10.1
    for _, res in ipairs(resolutions) do
      local tag, sw, sh = res[1], res[2], res[3]
      fx.set_device_resolution(sw, sh)
      t = t + 0.05
      fx.set_time(t)
      fx.frameSignal:Fire(0.05)

      assert.are.equal(0, fx.get_create_count(), tag .. " 重排不得重建节点")
      assert.are.equal(0, fx.get_find_count(), tag .. " 重排不得调用 FindFirstChild")
      assert_no_adapt_mode(fx.created)

      assert.is_not_nil(fx.byName.panel_ctrlProtected, tag .. " missing panel_ctrlProtected")
      local screenRect = { x1 = 0, y1 = 0, x2 = sw, y2 = sh }
      local rProt = compute_screen_rect(fx.byName.panel_ctrlProtected, fx.rootNode)
      local rStun = compute_screen_rect(fx.byName.panel_ctrlStun, fx.rootNode)
      local rSlow = compute_screen_rect(fx.byName.panel_ctrlSlow, fx.rootNode)
      local rTop  = compute_screen_rect(fx.byName.panel_topBarOuter, fx.rootNode)

      assert.is_true(fx.byName.panel_ctrlProtected.Visible, tag .. " protected visible")
      assert.is_false(fx.byName.panel_ctrlShield.Visible, tag .. " shield hidden")
      assert_inside(rProt, screenRect, tag .. " ctrlProtected inside")
      assert.are.equal(0, overlap_area(rProt, rStun), tag .. " prot vs stun")
      assert.are.equal(0, overlap_area(rProt, rSlow), tag .. " prot vs slow")
      assert.are.equal(0, overlap_area(rProt, rTop), tag .. " prot vs topBar")
      assert.is_true(rProt.x2 <= rStun.x1 + 1e-2, tag .. " prot left of stun")
      assert.is_true(rStun.x2 <= rSlow.x1 + 1e-2, tag .. " stun left of slow")
      assert.is_near(sw * 0.5, rStun.cx, 1.0, tag .. " 3-pill row centered")
    end

    ClientInit.Destroy()
  end)
end)
