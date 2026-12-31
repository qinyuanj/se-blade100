local Config = require("common.kernel.api").Config

local M = {}

M.CURRENCY_TYPE = { GALLERY = 0, GOLD = 1 }

function M.make_signal()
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

function M.make_relayout_env(opts)
  opts = opts or {}
  local sw = opts.sw or 1922
  local sh = opts.sh or 1080
  local camW = opts.camW or sw
  local camH = opts.camH or sh
  local devResOverride = nil
  local serverTime = opts.startTime or 10.0
  local findCount = 0
  local createCount = 0
  local writeTracking = false
  local nodeWriteCounts = setmetatable({}, { __mode = "k" })
  local totalWriteCounts = {}
  local created = {}
  local byName = {}
  local promptedGoods = {}
  local sentIntents = {}
  local gmEventsSent = {}

  local stateSignal = M.make_signal()
  local fxSignal = M.make_signal()
  local frameSignal = M.make_signal()
  local inputSignal = M.make_signal()

  local function make_node(className, name, props)
    local raw = {
      ClassName = className,
      Name = name or className,
      Visible = true,
      TouchEnabled = false,
      children = {},
      removed = false,
      OnClicked = M.make_signal(),
      OnTouchBegan = M.make_signal(),
      OnTouchEnded = M.make_signal(),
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
      __newindex = function(_, k, v)
        raw[k] = v
        if writeTracking then
          local counts = nodeWriteCounts[node]
          if counts == nil then
            counts = {}
            nodeWriteCounts[node] = counts
          end
          counts[k] = (counts[k] or 0) + 1
          totalWriteCounts[k] = (totalWriteCounts[k] or 0) + 1
        end
      end,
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
      B_State = opts.playerState or Config.PLAYER_STATE.ALIVE,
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

  local initialCameraViewport = { x = camW, y = camH }
  if opts.cameraViewport == false then
    initialCameraViewport = nil
  elseif opts.cameraViewport ~= nil then
    initialCameraViewport = opts.cameraViewport
  end

  local cameraService = {
    ViewportSize = initialCameraViewport,
    LiveCamera = opts.liveCameraViewport and { ViewportSize = opts.liveCameraViewport } or nil,
    MainCamera = opts.mainCameraViewport and { ViewportSize = opts.mainCameraViewport } or nil,
    WorldToScreenPoint = function(...)
      if opts.worldToScreenPoint then
        return opts.worldToScreenPoint(sw, sh, camW, camH, ...)
      end
      return { x = camW * 0.5, y = camH * 0.5, z = 10 }, true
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
    CommodityService = opts.commodityService or {
      ShowGoodsPurchasePanel = function(_, _player, goodsId)
        promptedGoods[#promptedGoods + 1] = goodsId
      end,
    },
  }

  local env = {
    Enums = {
      CoreGuiType = { RollButton = 1, RushButton = 2, LiftButton = 3, BattleButton = 4 },
      KeyCode = { E = "E", G = "G", Q = "Q", R = "R" },
      TextFontType = { YUANTI_BOLD = "YUANTI_BOLD", HKXZYT_W9_GB = "HKXZYT_W9_GB" },
      EUITextHorizontalAlignment = { Left = "Left", Center = "Center", Right = "Right" },
      EUITextVerticalAlignment = { Top = "Top", Center = "Center", Bottom = "Bottom" },
      EUIProgressDirection = { Normal = "Normal", Reverse = "Reverse" },
      EUIScrollDirection = { Vertical = "Vertical" },
      EUIListviewGravity = { Left = "Left" },
      CurrencyType = M.CURRENCY_TYPE,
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
            OnClientEvent = M.make_signal(),
            FireServer = function(_, payload)
              gmEventsSent[#gmEventsSent + 1] = payload
            end,
          }
        end
        return {
          OnClientEvent = M.make_signal(),
          FireServer = function(_, payload)
            sentIntents[#sentIntents + 1] = payload
          end,
        }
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
    promptedGoods = promptedGoods,
    sentIntents = sentIntents,
    gmEventsSent = gmEventsSent,
    set_time = function(t) serverTime = t end,
    set_device_resolution = function(nw, nh)
      devResOverride = nil
      sw = nw
      sh = nh
      if opts.syncCameraOnResize then
        camW = nw
        camH = nh
        cameraService.ViewportSize = { x = nw, y = nh }
      end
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
    set_write_tracking = function(enabled)
      writeTracking = enabled == true
    end,
    reset_write_counts = function()
      for node in pairs(nodeWriteCounts) do
        nodeWriteCounts[node] = nil
      end
      for key in pairs(totalWriteCounts) do
        totalWriteCounts[key] = nil
      end
    end,
    get_node_write_count = function(node, prop)
      local counts = node and nodeWriteCounts[node]
      if counts == nil then
        return 0
      end
      if prop == nil then
        local sum = 0
        for _, n in pairs(counts) do sum = sum + n end
        return sum
      end
      return counts[prop] or 0
    end,
    get_total_write_count = function(prop)
      if prop ~= nil then
        return totalWriteCounts[prop] or 0
      end
      local sum = 0
      for _, n in pairs(totalWriteCounts) do sum = sum + n end
      return sum
    end,
  }
end

function M.compute_screen_rect(node, rootNode)
  if node == nil or node == rootNode then
    return { x1 = 0, y1 = 0, x2 = 0, y2 = 0, w = 0, h = 0, cx = 0, cy = 0, sx = 1, sy = 1 }
  end
  local pRect = M.compute_screen_rect(node.Parent, rootNode)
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

function M.overlap_area(a, b, eps)
  eps = eps or 1e-3
  local ox = math.min(a.x2, b.x2) - math.max(a.x1, b.x1)
  local oy = math.min(a.y2, b.y2) - math.max(a.y1, b.y1)
  if ox <= eps or oy <= eps then
    return 0
  end
  return ox * oy
end

function M.estimate_line_px(text, fontSize)
  local units = 0
  local i = 1
  local n = #text
  while i <= n do
    local b = string.byte(text, i)
    if b >= 240 then
      units = units + 1.0
      i = i + 4
    elseif b >= 224 then
      units = units + 1.0
      i = i + 3
    elseif b >= 192 then
      units = units + 0.85
      i = i + 2
    elseif b == 37 then
      units = units + 0.95
      i = i + 1
    else
      units = units + 0.60
      i = i + 1
    end
  end
  return units * fontSize
end

function M.assert_inside(inner, outer, label, tol)
  tol = tol or 1e-2
  assert(inner.x2 >= inner.x1 - tol and inner.y2 >= inner.y1 - tol, label .. " negative size")
  assert(inner.x1 >= outer.x1 - tol, label .. " left out: " .. tostring(inner.x1) .. " < " .. tostring(outer.x1))
  assert(inner.x2 <= outer.x2 + tol, label .. " right out: " .. tostring(inner.x2) .. " > " .. tostring(outer.x2))
  assert(inner.y1 >= outer.y1 - tol, label .. " bottom out: " .. tostring(inner.y1) .. " < " .. tostring(outer.y1))
  assert(inner.y2 <= outer.y2 + tol, label .. " top out: " .. tostring(inner.y2) .. " > " .. tostring(outer.y2))
end

return M
