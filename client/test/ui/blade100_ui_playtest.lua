-- client/test/ui/blade100_ui_playtest.lua
-- 《百人转刀大比拼》Stage 4 Studio 动态注入自测脚本
-- 约束：
--   1. 仅在 Studio 环境运行（RunService:IsStudio() 守卫）；
--   2. 严禁修改 client/main.lua，严禁注册到公共 tests/unit 入口；
--   3. 每次运行仅针对单一目标状态（S1_NORMAL / S2_EXTREME / S3_RESPAWN / S4_BOARDS）并保留一个最终视觉检查点。

local RunService = game:GetService("RunService")
if not RunService:IsStudio() then
  return {}
end

local TF = require("client.test.ui.ui_playtest_framework")
local Config = require("common.kernel.api").Config
local ClientInit = require("client.app.api").Bootstrap
local UiLayout = require("client.ui_kit.api").UiLayout
local UiStyle = require("client.ui_kit.api").UiStyle

local M = {}

local function safe_get(obj, key)
  if obj == nil then
    return nil
  end
  local ok, val = pcall(function()
    return obj[key]
  end)
  return ok and val or nil
end

local function node_rect_in_root(node, parentOffsetX, parentOffsetY)
  if not node then
    return nil
  end
  local pos = safe_get(node, "Position")
  local sz = safe_get(node, "Size")
  if not pos or not sz then
    return nil
  end
  local px = (pos.x or pos.X or 0) + (parentOffsetX or 0)
  local py = (pos.y or pos.Y or 0) + (parentOffsetY or 0)
  local w = sz.x or sz.X or 0
  local h = sz.y or sz.Y or 0
  local an = safe_get(node, "Anchor")
  local ax = (an and (an.x or an.X)) or 0.5
  local ay = (an and (an.y or an.Y)) or 0.5
  return {
    x1 = px - w * ax,
    y1 = py - h * ay,
    x2 = px + w * (1 - ax),
    y2 = py + h * (1 - ay),
  }
end

local function rects_overlap(a, b)
  if not a or not b then
    return false
  end
  local eps = 0.5
  return a.x1 < (b.x2 - eps) and a.x2 > (b.x1 + eps)
     and a.y1 < (b.y2 - eps) and a.y2 > (b.y1 + eps)
end

local function core_zone_rect(z)
  return { x1 = z.x1, y1 = z.y1, x2 = z.x2, y2 = z.y2 }
end

local function jump_core_rect(jc)
  return {
    x1 = jc.cx - jc.w * 0.5,
    y1 = jc.cy - jc.h * 0.5,
    x2 = jc.cx + jc.w * 0.5,
    y2 = jc.cy + jc.h * 0.5,
  }
end

local function build_controlled_session(mode, sentIntents, sentGmCommands)
  local Players = game:GetService("Players")
  local localPlayer = Players.LocalPlayer
  local localUid = safe_get(localPlayer, "UserId") or "local_studio"
  local baseTime = 1000.0

  local attrOverrides = {
    [Config.ATTRS.MASK] = (mode == "S2_EXTREME") and 0 or 23, -- S1: 0b10111 槽位 3 缺口；S2: 0 刀
    [Config.ATTRS.COUNT] = (mode == "S2_EXTREME") and 8 or 5,
    [Config.ATTRS.LEVEL] = (mode == "S2_EXTREME") and 10 or 4,
    [Config.ATTRS.SHIELD_END] = (mode == "S1_NORMAL") and (baseTime + 3.2) or 0.0,
    [Config.ATTRS.STUN_END] = (mode == "S2_EXTREME") and (baseTime + 2.4) or 0.0,
    [Config.ATTRS.SLOW_END] = (mode == "S2_EXTREME") and (baseTime + 7.8) or 0.0,
    [Config.ATTRS.REFORGE_END] = (mode == "S2_EXTREME") and (baseTime + 2.1) or 0.0,
    [Config.ATTRS.STATE] = (mode == "S3_RESPAWN") and Config.PLAYER_STATE.DEAD or Config.PLAYER_STATE.ALIVE,
  }

  local realChar = safe_get(localPlayer, "Character")
  local wrappedChar = {
    GetPosition = function()
      if realChar and realChar.GetPosition then
        return realChar:GetPosition()
      end
      return Vector3.New(0, 2, 0)
    end,
    GetAttribute = function(_, k)
      if attrOverrides[k] ~= nil then
        return attrOverrides[k]
      end
      if realChar and realChar.GetAttribute then
        return realChar:GetAttribute(k)
      end
      return nil
    end,
    EnableFresnelEffect = function(_, ...)
      if realChar and realChar.EnableFresnelEffect then
        pcall(realChar.EnableFresnelEffect, realChar, ...)
      end
    end,
  }

  local wrappedLocalPlayer = setmetatable({
    UserId = localUid,
    Character = wrappedChar,
    PlayerGui = safe_get(localPlayer, "PlayerGui"),
  }, {
    __index = function(_, k)
      return safe_get(localPlayer, k)
    end,
  })

  local wrappedPlayers = setmetatable({
    LocalPlayer = wrappedLocalPlayer,
    GetPlayers = function() return { wrappedLocalPlayer } end,
    GetPlayerByUserId = function(_, uid)
      if tostring(uid) == tostring(localUid) then
        return wrappedLocalPlayer
      end
      return nil
    end,
  }, {
    __index = function(_, k)
      return safe_get(Players, k)
    end,
  })

  local wrappedGame = {
    GetService = function(_, name)
      if name == "Players" then
        return wrappedPlayers
      end
      return game:GetService(name)
    end,
  }

  local function make_dummy_signal()
    local cbs = {}
    return {
      Connect = function(_, fn)
        cbs[#cbs + 1] = fn
        return { Disconnect = function() end }
      end,
      Fire = function(_, ...)
        for _, fn in ipairs(cbs) do fn(...) end
      end,
    }
  end

  local wrappedEnv = {
    game = wrappedGame,
    Vector2 = Vector2,
    Vector4 = Vector4,
    Vector3 = Vector3,
    CFrame = CFrame,
    Color = Color,
    Color3 = Color3,
    Enums = Enums,
    RemoteEvent = {
      New = function(name)
        if name == Config.EVENTS.INTENT then
          return {
            FireServer = function(_, payload)
              sentIntents[#sentIntents + 1] = payload
            end,
            OnClientEvent = make_dummy_signal(),
          }
        elseif Config.EVENTS.GM and name == Config.EVENTS.GM then
          return {
            FireServer = function(_, payload)
              if sentGmCommands then
                sentGmCommands[#sentGmCommands + 1] = payload
              end
            end,
            OnClientEvent = make_dummy_signal(),
          }
        end
        return {
          FireServer = function() end,
          OnClientEvent = make_dummy_signal(),
        }
      end,
    },
  }

  local fakeClientHost = {
    localUserId = localUid,
    get_server_time = function()
      return baseTime
    end,
    get_local_position = function()
      return 0.0, 2.0, 0.0
    end,
    get_player_render_inputs = function()
      return {}
    end,
    create_blade_unit = function() return { ModelVisible = false, PivotTo = function() end } end,
    update_blade_unit = function() end,
    hide_blade_unit = function() end,
    create_held_unit = function() return { ModelVisible = false, PivotTo = function() end } end,
    update_held_unit = function() end,
    hide_held_unit = function() end,
    apply_fresnel = function() end,
    get_leader_view_params = function() return nil end,
  }

  local initOpts = {
    env = wrappedEnv,
    clientHost = fakeClientHost,
    bindRemoteEvents = function() end,
    sendIntent = function(payload)
      sentIntents[#sentIntents + 1] = payload
    end,
  }
  if sentGmCommands then
    initOpts.sendGmCommand = function(payload)
      sentGmCommands[#sentGmCommands + 1] = payload
    end
  end
  local renderer = ClientInit.start(initOpts)

  return renderer, localUid, baseTime
end

local function make_sample_boards(localUid, mode)
  local lx, lz = 52.4258, -36.7089 -- 64m, screenAngle = +35 deg
  if mode == "S2_EXTREME" then
    lx, lz = -83.4386, 83.4386 -- 118m, screenAngle = -135 deg（指向左下摇杆区方向）
  end
  return {
    kind = "room_leaderboards",
    serverTime = 1000.0,
    leaderUserId = "leader_1",
    leader = { userId = "leader_1", name = "KingEggy", killCount = 15, state = Config.PLAYER_STATE.ALIVE, x = lx, y = 2, z = lz },
    killBoard = {
      { rank = 1, userId = "leader_1", name = "KingEggy", score = 15, isLeader = true },
      { rank = 2, userId = localUid, name = "我方蛋仔", score = 9 },
      { rank = 3, userId = "u_3", name = "冰原剑圣", score = 6 },
    },
    respawnBoard = {
      { rank = 1, userId = localUid, name = "我方蛋仔", score = 4 },
      { rank = 2, userId = "u_3", name = "冰原剑圣", score = 2 },
    },
    globalKillBoard = {
      { rank = 1, userId = "global_9001", score = 99 },
      { rank = 2, userId = "leader_1", score = 45 },
    },
    globalRespawnBoard = {
      { rank = 1, userId = "global_777", score = 30 },
    },
    platformBoards = Config.PLATFORM_BOARDS,
  }
end

local function inject_state(mode, renderer, localUid, baseTime)
  local hud = renderer.hud
  local boards = make_sample_boards(localUid, mode)
  hud:on_state_message(boards)

  if mode == "S1_NORMAL" then
    hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 4,
      bladeMaxDur = 27,
      bladeCount = 5,
      aliveBladeCount = 4,
      bladeSpeedDeg = 150,
      bladeLength = 4.0,
      walkSpeed = 7.8,
      health = 115,
      maxHealth = 130,
      shieldRemain = 3.2,
      stunRemain = 0,
      slowRemain = 0,
      reforgeRemain = 0,
      isShielded = true,
      heldItem = Config.HELD_ITEM.TELEPORT,
      canUseHeldItem = true,
      killCount = 4,
      isLeader = false,
      caps = { bladeLevel = false, bladeCount = false, bladeSpeed = false, bladeLength = false, walkSpeed = false, maxHealth = false },
    })
    hud:set_leader_arrow({
      visible = true,
      alpha = 1.0,
      distance = 64,
      normX = 0.72,
      normY = 0.58,
      screenAngleDeg = 35,
    })
  elseif mode == "S2_EXTREME" then
    hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 10,
      bladeMaxDur = 207,
      bladeCount = 8,
      aliveBladeCount = 0,
      bladeSpeedDeg = 270,
      bladeLength = 7.0,
      walkSpeed = 6.6,
      health = 142,
      maxHealth = 400,
      shieldRemain = 0,
      stunRemain = 2.4,
      slowRemain = 7.8,
      reforgeRemain = 2.1,
      isStunned = true,
      isSlowed = true,
      heldItem = Config.HELD_ITEM.FLASHBANG,
      canUseHeldItem = false,
      killCount = 11,
      isLeader = false,
      caps = { bladeLevel = true, bladeCount = true, bladeSpeed = true, bladeLength = true, walkSpeed = true, maxHealth = true },
    })
    hud:set_leader_arrow({
      visible = true,
      alpha = 1.0,
      distance = 118,
      edgeX = 10,
      edgeY = 10,
      screenAngleDeg = 148,
    })
    hud:on_fx_message({
      events = {
        { type = "control_applied", targetId = localUid, controlKind = "stun" },
      },
    })
  elseif mode == "S3_RESPAWN" then
    local permStats = { lv = 2, cnt = 2, spd = 1, len = 0, move = 2, hp = 0 }
    hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.DEAD,
      bladeLevel = 7,
      bladeMaxDur = 76,
      bladeCount = 8,
      aliveBladeCount = 0,
      bladeSpeedDeg = 210,
      bladeLength = 5.0,
      walkSpeed = 9.6,
      health = 0,
      maxHealth = 220,
      heldItem = Config.HELD_ITEM.SNOWBALL,
      canUseHeldItem = false,
      permStats = permStats,
      runStats = { lv = 4, cnt = 3, spd = 3, len = 2, move = 4, hp = 4 },
    })
    hud:on_state_message({
      kind = "respawn_state",
      serverTime = baseTime,
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 14.0,
      respawnTotal = 20.0,
      displaySeconds = 14,
      respawnCount = 6,
      permRespawnCharmCount = 12,
      permStats = permStats,
      isPaused = true,
      pauseRemain = 11.4,
      canAutoRespawn = true,
    })
  elseif mode == "S4_BOARDS" then
    hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 3,
      bladeCount = 4,
      aliveBladeCount = 4,
      health = 100,
      maxHealth = 100,
      killCount = 9,
      caps = {},
    })
    renderer.views.leaderboard:Open("kill")
  elseif mode == "S5_GM_COLLAPSED" or mode == "S6_GM_EXPANDED_TABS" or mode == "S7_GM_LIVE_RANGE" then
    hud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = (mode == "S7_GM_LIVE_RANGE") and 6 or 4,
      bladeMaxDur = (mode == "S7_GM_LIVE_RANGE") and 54 or 27,
      bladeCount = 5,
      aliveBladeCount = (mode == "S7_GM_LIVE_RANGE") and 3 or 5,
      bladeSpeedDeg = 150,
      bladeLength = 4.0,
      walkSpeed = 7.8,
      health = (mode == "S7_GM_LIVE_RANGE") and 110 or 130,
      maxHealth = 130,
      shieldRemain = (mode == "S5_GM_COLLAPSED") and 3.2 or 0.0,
      stunRemain = 0.0,
      slowRemain = (mode == "S7_GM_LIVE_RANGE") and 6.5 or 0.0,
      reforgeRemain = 0.0,
      isShielded = (mode == "S5_GM_COLLAPSED"),
      isSlowed = (mode == "S7_GM_LIVE_RANGE"),
      heldItem = Config.HELD_ITEM.TELEPORT,
      canUseHeldItem = true,
      killCount = (mode == "S7_GM_LIVE_RANGE") and 3 or 1,
      isLeader = false,
      caps = { bladeLevel = false, bladeCount = false, bladeSpeed = false, bladeLength = false, walkSpeed = false, maxHealth = false },
    })
  end
end

local function assert_layout_safety(r)
  local em = TF.euiManager
  local sw, sh = 1280, 720
  if em and em.GetDeviceResolution then
    local ok, res = pcall(em.GetDeviceResolution, em)
    if ok and res then
      sw = res.x or res.X or sw
      sh = res.y or res.Y or sh
    end
  end

  local layout = UiLayout.Compute(sw, sh)
  local joyRect = core_zone_rect(layout.zones.joystick)
  local jumpCoreRect = jump_core_rect(layout.zones.jumpCore)
  local topLeftRect = core_zone_rect(layout.zones.topLeftSys)
  local topRightRect = core_zone_rect(layout.zones.topRightSys)

  local checkNames = {
    "panel_topBarOuter",
    "panel_bladeSlotsOuter",
    "btn_useHeldItem",
    "panel_miniBoard",
  }
  for _, meta in ipairs(UiStyle.STAT_META) do
    checkNames[#checkNames + 1] = "panel_stat_" .. meta.key
  end

  for _, name in ipairs(checkNames) do
    local node = TF.findNodeOrFail(r, name, name)
    local rect = node_rect_in_root(node, 0, 0)
    r:assertNotNil(name .. "_rect", rect)
    if rect then
      local inBounds = (rect.x1 >= -1) and (rect.x2 <= sw + 1) and (rect.y1 >= -1) and (rect.y2 <= sh + 1)
      r:assert(name .. "_in_screen", inBounds,
        string.format("rect=(%.1f,%.1f,%.1f,%.1f) screen=(%d,%d)", rect.x1, rect.y1, rect.x2, rect.y2, sw, sh))
      r:assert(name .. "_no_joy", not rects_overlap(rect, joyRect), "overlaps joystick")
      r:assert(name .. "_no_jumpCore", not rects_overlap(rect, jumpCoreRect), "overlaps jumpCore")
      r:assert(name .. "_no_topLeft", not rects_overlap(rect, topLeftRect), "overlaps topLeftSys")
      r:assert(name .. "_no_topRight", not rects_overlap(rect, topRightRect), "overlaps topRightSys")
    end
  end

  local arrow = TF.findNode("img_leaderArrow")
  if arrow and arrow.Visible == true then
    local aRect = node_rect_in_root(arrow, 0, 0)
    if aRect then
      r:assert("arrow_in_screen", aRect.x1 >= -1 and aRect.x2 <= sw + 1 and aRect.y1 >= -1 and aRect.y2 <= sh + 1, "arrow out of bounds")
      r:assert("arrow_no_topLeft", not rects_overlap(aRect, topLeftRect), "arrow overlaps topLeftSys")
      r:assert("arrow_no_topRight", not rects_overlap(aRect, topRightRect), "arrow overlaps topRightSys")
    end
  end
end

local function is_gm_mode(mode)
  return mode == "S5_GM_COLLAPSED" or mode == "S6_GM_EXPANDED_TABS" or mode == "S7_GM_LIVE_RANGE"
end

local function assert_gm_layout_safety(r, activeNodeName)
  local em = TF.euiManager
  local sw, sh = 1280, 720
  if em and em.GetDeviceResolution then
    local ok, res = pcall(em.GetDeviceResolution, em)
    if ok and res then
      sw = res.x or res.X or sw
      sh = res.y or res.Y or sh
    end
  end

  local layout = UiLayout.Compute(sw, sh)
  local joyRect = core_zone_rect(layout.zones.joystick)
  local jumpRect = core_zone_rect(layout.zones.jump)
  local jumpCoreRect = jump_core_rect(layout.zones.jumpCore)
  local topLeftRect = core_zone_rect(layout.zones.topLeftSys)
  local topRightRect = core_zone_rect(layout.zones.topRightSys)
  local centerRect = core_zone_rect(layout.zones.centerClear)

  local node = TF.findNodeOrFail(r, activeNodeName, "gm_" .. activeNodeName)
  r:assertEqual(activeNodeName .. "_zorder_70", safe_get(node, "LocalZOrder"), 70)

  local rect = node_rect_in_root(node, 0, 0)
  r:assertNotNil(activeNodeName .. "_rect", rect)
  if rect then
    local inBounds = (rect.x1 >= -1) and (rect.x2 <= sw + 1) and (rect.y1 >= -1) and (rect.y2 <= layout.topSafeY + 1)
    r:assert(activeNodeName .. "_in_safe_bounds", inBounds,
      string.format("rect=(%.1f,%.1f,%.1f,%.1f) screen=(%d,%d) topSafeY=%.1f",
        rect.x1, rect.y1, rect.x2, rect.y2, sw, sh, layout.topSafeY))
    r:assert(activeNodeName .. "_no_joy", not rects_overlap(rect, joyRect), "overlaps joystick")
    r:assert(activeNodeName .. "_no_jump", not rects_overlap(rect, jumpRect), "overlaps jump")
    r:assert(activeNodeName .. "_no_jumpCore", not rects_overlap(rect, jumpCoreRect), "overlaps jumpCore")
    r:assert(activeNodeName .. "_no_topLeft", not rects_overlap(rect, topLeftRect), "overlaps topLeftSys")
    r:assert(activeNodeName .. "_no_topRight", not rects_overlap(rect, topRightRect), "overlaps topRightSys")
    r:assert(activeNodeName .. "_no_centerClear", not rects_overlap(rect, centerRect), "overlaps centerClear")

    local hudNames = {
      "panel_topBarOuter",
      "panel_bladeSlotsOuter",
      "btn_useHeldItem",
      "panel_miniBoard",
    }
    for _, meta in ipairs(UiStyle.STAT_META) do
      hudNames[#hudNames + 1] = "panel_stat_" .. meta.key
    end
    for _, hudName in ipairs(hudNames) do
      local hudNode = TF.findNode(hudName)
      if hudNode and safe_get(hudNode, "Visible") == true then
        local hudRect = node_rect_in_root(hudNode, 0, 0)
        r:assert(activeNodeName .. "_no_" .. hudName, not rects_overlap(rect, hudRect), "overlaps " .. hudName)
      end
    end
  end

  if activeNodeName == "btn_gmToggle" and rect then
    r:assert("gm_toggle_min_height", (rect.y2 - rect.y1) >= 43.5, "height=" .. tostring(rect.y2 - rect.y1))
  elseif activeNodeName == "panel_gmDrawer" and rect then
    local drawerW = rect.x2 - rect.x1
    local drawerH = rect.y2 - rect.y1
    r:assert("gm_drawer_positive_size", drawerW >= 179 and drawerH > 0,
      string.format("w=%.1f h=%.1f", drawerW, drawerH))
    local requiredChildren = {
      "label_gmTitle",
      "btn_gmClose",
      "panel_gmTabs",
      "btn_gmTab_self",
      "btn_gmTab_items",
      "btn_gmTab_range",
      "panel_gmFooter",
      "btn_gmResetAll",
    }
    for _, childName in ipairs(requiredChildren) do
      local ch = TF.findNodeOrFail(r, childName, "gm_child_" .. childName)
      local sz = safe_get(ch, "Size")
      if sz then
        local cw = sz.x or sz.X or 0
        local chH = sz.y or sz.Y or 0
        r:assert("gm_child_" .. childName .. "_no_clip", cw <= drawerW + 2 and chH <= drawerH + 2,
          string.format("child=(%.1f,%.1f) drawer=(%.1f,%.1f)", cw, chH, drawerW, drawerH))
      end
    end
  end
end

function M.run(mode)
  mode = mode or "S1_NORMAL"
  local suiteName = "blade100_ui_" .. tostring(mode)
  local runner = TF.createRunner(suiteName)
  print("[TEST:START] " .. suiteName)

  local sentIntents = {}
  local sentGmCommands = is_gm_mode(mode) and {} or nil
  local ctx = {}

  local steps = {
    TF.scene("启动态原生挂载核验"),
    {
      name = "verify_boot_nodes",
      delay = 0.2,
      fn = function(r)
        TF.findNodeOrFail(r, "panel_combatHud", "boot_panel_combatHud")
        TF.findNodeOrFail(r, "panel_topBarOuter", "boot_panel_topBarOuter")
        TF.findNodeOrFail(r, "panel_bladeSlots", "boot_panel_bladeSlots")
        TF.findNodeOrFail(r, "btn_useHeldItem", "boot_btn_useHeldItem")
        TF.findNodeOrFail(r, "panel_miniBoard", "boot_panel_miniBoard")
        TF.findNodeOrFail(r, "mask_respawn", "boot_mask_respawn")
        TF.findNodeOrFail(r, "mask_leaderboards", "boot_mask_leaderboards")
        TF.findNodeOrFail(r, "img_leaderArrow", "boot_img_leaderArrow")
      end,
    },

    TF.scene("注入目标状态_" .. tostring(mode)),
    {
      name = "setup_and_inject_" .. tostring(mode),
      delay = 0.2,
      fn = function(r)
        local renderer, localUid, baseTime = build_controlled_session(mode, sentIntents, sentGmCommands)
        ctx.renderer = renderer
        ctx.localUid = localUid
        ctx.baseTime = baseTime
        inject_state(mode, renderer, localUid, baseTime)
      end,
    },

    TF.scene("断言UI状态与交互_" .. tostring(mode)),
    {
      name = "assert_state_" .. tostring(mode),
      delay = 0.5,
      fn = function(r)
        assert_layout_safety(r)

        if mode == "S1_NORMAL" then
          local barHp = TF.findNodeOrFail(r, "bar_hp", "s1_bar_hp")
          r:assertInRange("s1_hp_pct", barHp.Percent, (115 / 130) * 100, 1.5)
          r:assertText("s1_hp_text", TF.findNodeOrFail(r, "label_hp", "s1_label_hp"), "HP 115/130")
          r:assertVisible("s1_shield_bar", TF.findNodeOrFail(r, "bar_shieldOverlay", "s1_shield"))
          r:assertHidden("s1_reforge_hidden", TF.findNodeOrFail(r, "panel_reforge", "s1_reforge"))
          r:assertOpacity("s1_slot3_alive_opacity", TF.findNodeOrFail(r, "img_bladeSlot_3", "s1_slot3"), 1.0, 0.08)
          r:assertOpacity("s1_slot4_broken_opacity", TF.findNodeOrFail(r, "img_bladeSlot_4", "s1_slot4"), 0.55, 0.1)

          local heldLbl = TF.findNodeOrFail(r, "label_heldItem", "s1_heldLbl")
          r:assertText("s1_held_label", heldLbl, "传送符")
          local useBtn = TF.findNodeOrFail(r, "btn_useHeldItem", "s1_useBtn")
          r:assertEqual("s1_useBtn_enabled", useBtn.Disabled, false)

          local arrow = TF.findNodeOrFail(r, "img_leaderArrow", "s1_arrow")
          r:assertVisible("s1_arrow_visible", arrow)
          r:assertInRange("s1_arrow_rot", arrow.Rotation, 35, 1.0)
          r:assertText("s1_arrow_dist", TF.findNodeOrFail(r, "label_leaderArrowDist", "s1_arrow_dist"), "64m")

          local beforeIntents = #sentIntents
          TF.safeClick(r, "btn_useHeldItem")
          r:assertEqual("s1_use_item_intent_sent", #sentIntents, beforeIntents + 1)
          if sentIntents[#sentIntents] then
            r:assertEqual("s1_use_item_kind", sentIntents[#sentIntents].kind, Config.INTENT_KIND.USE_HELD_ITEM)
          end

        elseif mode == "S2_EXTREME" then
          r:assertVisible("s2_reforge_visible", TF.findNodeOrFail(r, "panel_reforge", "s2_reforge"))
          local ring = TF.findNodeOrFail(r, "ring_reforge", "s2_ring")
          r:assertInRange("s2_ring_pct", ring.Percent, 70.0, 2.0)
          r:assertText("s2_reforge_txt", TF.findNodeOrFail(r, "label_reforge", "s2_reforge_txt"), "2.1s")

          r:assertVisible("s2_ctrl_stun", TF.findNodeOrFail(r, "panel_ctrlStun", "s2_ctrlStun"))
          r:assertVisible("s2_ctrl_slow", TF.findNodeOrFail(r, "panel_ctrlSlow", "s2_ctrlSlow"))
          r:assertVisible("s2_cap_lv", TF.findNodeOrFail(r, "badge_statCap_lv", "s2_cap_lv"))
          r:assertVisible("s2_cap_hp", TF.findNodeOrFail(r, "badge_statCap_hp", "s2_cap_hp"))

          local useBtn = TF.findNodeOrFail(r, "btn_useHeldItem", "s2_useBtn")
          r:assertEqual("s2_useBtn_disabled", useBtn.Disabled, true)
          r:assertVisible("s2_held_lock", TF.findNodeOrFail(r, "badge_heldLock", "s2_heldLock"))

          local arrow = TF.findNodeOrFail(r, "img_leaderArrow", "s2_arrow")
          r:assertVisible("s2_arrow_visible", arrow)
          r:assertInRange("s2_arrow_rot", arrow.Rotation, -135, 1.5)
          r:assertText("s2_arrow_dist", TF.findNodeOrFail(r, "label_leaderArrowDist", "s2_arrow_dist"), "118m")
          r:assertVisible("s2_fx_banner", TF.findNodeOrFail(r, "panel_fxBanner", "s2_fxBanner"))

        elseif mode == "S3_RESPAWN" then
          r:assertVisible("s3_mask_respawn", TF.findNodeOrFail(r, "mask_respawn", "s3_mask"))
          local cdLbl = TF.findNodeOrFail(r, "label_respawnCountdown", "s3_cd")
          r:assert("s3_cd_has_14s", string.find(tostring(cdLbl.Text), "14s", 1, true) ~= nil, cdLbl.Text)
          r:assertInRange("s3_prog_pct", TF.findNodeOrFail(r, "bar_respawnProgress", "s3_prog").Percent, 70.0, 2.0)

          r:assertVisible("s3_pause_banner", TF.findNodeOrFail(r, "panel_pauseLockBanner", "s3_pauseBanner"))
          local permLvBtn = TF.findNodeOrFail(r, "btn_shop_" .. Config.GOODS_ID.PERM_LV, "s3_permLv")
          r:assertEqual("s3_permLv_disabled", permLvBtn.Disabled, true)
          r:assertVisible("s3_permLv_capped_badge", TF.findNodeOrFail(r, "img_shopCapped_" .. Config.GOODS_ID.PERM_LV, "s3_permLv_cap"))
          local permSpdBtn = TF.findNodeOrFail(r, "btn_shop_" .. Config.GOODS_ID.PERM_SPD, "s3_permSpd")
          r:assertEqual("s3_permSpd_enabled", permSpdBtn.Disabled, false)

          -- 点击满档商品被本地拦截；点击取消暂停锁发 CancelRespawnPause
          local beforeIntents = #sentIntents
          TF.safeClick(r, "btn_shop_" .. Config.GOODS_ID.PERM_LV)
          r:assertEqual("s3_capped_shop_blocked", #sentIntents, beforeIntents)

          TF.safeClick(r, "btn_cancelPause")
          r:assertEqual("s3_cancel_pause_sent", #sentIntents, beforeIntents + 1)
          if sentIntents[#sentIntents] then
            r:assertEqual("s3_cancel_pause_kind", sentIntents[#sentIntents].kind, Config.INTENT_KIND.CANCEL_RESPAWN_PAUSE)
          end

          -- 恢复定格状态以供最终截屏展示 15s 暂停锁横幅
          inject_state("S3_RESPAWN", ctx.renderer, ctx.localUid, ctx.baseTime)

        elseif mode == "S4_BOARDS" then
          r:assertVisible("s4_mask_boards", TF.findNodeOrFail(r, "mask_leaderboards", "s4_mask"))
          r:assertVisible("s4_scope_bar", TF.findNodeOrFail(r, "panel_scopeBar", "s4_scopeBar"))
          r:assertText("s4_row1_name", TF.findNodeOrFail(r, "label_rowName_1", "s4_row1"), "KingEggy")

          -- 切换全服榜验证缺省昵称兜底
          TF.safeClick(r, "btn_scope_global")
          r:assertText("s4_global_row1", TF.findNodeOrFail(r, "label_rowName_1", "s4_g_row1"), "global_9001")
          r:assertText("s4_global_row2", TF.findNodeOrFail(r, "label_rowName_2", "s4_g_row2"), "KingEggy")

          -- 切至贡献榜、投币榜验证平台引导卡，最后切回人屠榜房间实时展示
          TF.safeClick(r, "btn_tab_contribution")
          r:assertVisible("s4_plat_hint", TF.findNodeOrFail(r, "panel_platformBoardHint", "s4_plat"))
          r:assertHidden("s4_scope_hidden_on_plat", TF.findNodeOrFail(r, "panel_scopeBar", "s4_scopeBar_hide"))

          TF.safeClick(r, "btn_tab_coin")
          r:assertVisible("s4_coin_accent", TF.findNodeOrFail(r, "bar_tabAccent_coin", "s4_coin_accent"))

          TF.safeClick(r, "btn_tab_kill")
          TF.safeClick(r, "btn_scope_room")
          r:assertVisible("s4_list_rows", TF.findNodeOrFail(r, "list_boardRows", "s4_list"))

        elseif mode == "S5_GM_COLLAPSED" then
          local gmToggle = TF.findNodeOrFail(r, "btn_gmToggle", "s5_gm_toggle")
          local gmDrawer = TF.findNodeOrFail(r, "panel_gmDrawer", "s5_gm_drawer")
          r:assertVisible("s5_gm_toggle_visible", gmToggle)
          r:assertHidden("s5_gm_drawer_hidden", gmDrawer)
          assert_gm_layout_safety(r, "btn_gmToggle")

        elseif mode == "S6_GM_EXPANDED_TABS" then
          local gmToggle = TF.findNodeOrFail(r, "btn_gmToggle", "s6_gm_toggle")
          local gmDrawer = TF.findNodeOrFail(r, "panel_gmDrawer", "s6_gm_drawer")
          r:assertVisible("s6_init_toggle_visible", gmToggle)
          TF.safeClick(r, "btn_gmToggle")
          r:assertHidden("s6_toggle_hidden_after_open", gmToggle)
          r:assertVisible("s6_drawer_visible_after_open", gmDrawer)
          assert_gm_layout_safety(r, "panel_gmDrawer")

          -- 校验 3 Tab 切换与对应动作按钮派发
          local listSelf = TF.findNodeOrFail(r, "list_gmActions_self", "s6_list_self")
          local listItems = TF.findNodeOrFail(r, "list_gmActions_items", "s6_list_items")
          local listRange = TF.findNodeOrFail(r, "list_gmActions_range", "s6_list_range")
          r:assertVisible("s6_self_tab_default", listSelf)
          r:assertHidden("s6_items_tab_hidden", listItems)
          r:assertHidden("s6_range_tab_hidden", listRange)

          local beforeCmds = #sentGmCommands
          TF.safeClick(r, "btn_gmAct_upgrade_lv")
          r:assertEqual("s6_cmd_upgrade_lv_sent", #sentGmCommands, beforeCmds + 1)
          if sentGmCommands[#sentGmCommands] then
            r:assertEqual("s6_cmd_upgrade_lv_action", sentGmCommands[#sentGmCommands].action, "upgrade_stat")
            r:assertEqual("s6_cmd_upgrade_lv_stat", sentGmCommands[#sentGmCommands].stat, "lv")
          end

          TF.safeClick(r, "btn_gmTab_items")
          r:assertHidden("s6_self_hidden_on_items", listSelf)
          r:assertVisible("s6_items_visible_on_items", listItems)
          TF.safeClick(r, "btn_gmAct_give_snowball")
          if sentGmCommands[#sentGmCommands] then
            r:assertEqual("s6_cmd_snowball_action", sentGmCommands[#sentGmCommands].action, "give_held_item")
          end

          TF.safeClick(r, "btn_gmTab_range")
          r:assertHidden("s6_items_hidden_on_range", listItems)
          r:assertVisible("s6_range_visible_on_range", listRange)
          TF.safeClick(r, "btn_gmAct_spawn_dummy_normal")
          if sentGmCommands[#sentGmCommands] then
            r:assertEqual("s6_cmd_dummy_action", sentGmCommands[#sentGmCommands].action, "spawn_dummy")
          end

          -- 批量撒点：预设选择 + 档位 + 步进 + 生成
          TF.safeClick(r, "btn_gmBatchPreset_mixed")
          TF.safeClick(r, "btn_gmBatchCount_30")
          TF.safeClick(r, "btn_gmBatchPlus")
          TF.safeClick(r, "btn_gmBatchSpawn")
          local lastBatchCmd = sentGmCommands[#sentGmCommands]
          if lastBatchCmd then
            r:assertEqual("s6_cmd_batch_action", lastBatchCmd.action, "spawn_dummy_batch")
            r:assertEqual("s6_cmd_batch_preset", lastBatchCmd.preset, "mixed")
            r:assertEqual("s6_cmd_batch_count", lastBatchCmd.count, 35)
          end

          TF.safeClick(r, "btn_gmResetAll")
          if sentGmCommands[#sentGmCommands] then
            r:assertEqual("s6_cmd_reset_all", sentGmCommands[#sentGmCommands].action, "reset_sandbox")
          end

          -- 关闭按钮折叠互斥 + 重新展开保留截图检查点
          TF.safeClick(r, "btn_gmClose")
          r:assertVisible("s6_toggle_restored_after_close", gmToggle)
          r:assertHidden("s6_drawer_hidden_after_close", gmDrawer)
          TF.safeClick(r, "btn_gmToggle")
          TF.safeClick(r, "btn_gmTab_self")
          r:assertVisible("s6_drawer_reopened_for_ss", gmDrawer)

        elseif mode == "S7_GM_LIVE_RANGE" then
          local gmToggle = TF.findNodeOrFail(r, "btn_gmToggle", "s7_gm_toggle")
          local gmDrawer = TF.findNodeOrFail(r, "panel_gmDrawer", "s7_gm_drawer")
          if gmToggle.Visible == true then
            TF.safeClick(r, "btn_gmToggle")
          end
          r:assertVisible("s7_drawer_visible", gmDrawer)
          assert_gm_layout_safety(r, "panel_gmDrawer")
          TF.safeClick(r, "btn_gmTab_range")
          r:assertVisible("s7_range_list", TF.findNodeOrFail(r, "list_gmActions_range", "s7_list_range"))

          local beforeCmds = #sentGmCommands
          TF.safeClick(r, "btn_gmAct_spawn_dummy_normal")
          TF.safeClick(r, "btn_gmAct_dummy_break_all")
          TF.safeClick(r, "btn_gmResetAll")
          r:assertEqual("s7_range_cmds_dispatched", #sentGmCommands, beforeCmds + 3)
          if sentGmCommands[#sentGmCommands] then
            r:assertEqual("s7_last_cmd_reset", sentGmCommands[#sentGmCommands].action, "reset_sandbox")
          end
        end
      end,
    },

    TF.screenshotStep(mode),
  }

  TF.runSteps(runner, steps)
  return runner
end

---实机联调辅助：直接驱动当前真实运行中的 Studio GM 面板（不替换服务端/客户端会话）
function M.runLiveGmCheck(opts)
  opts = opts or {}
  local suiteName = "blade100_ui_GM_LIVE"
  local runner = TF.createRunner(suiteName)
  print("[TEST:START] " .. suiteName)

  local steps = {
    TF.scene("实机 GM 面板折叠态检查"),
    {
      name = "live_gm_collapsed",
      delay = 0.2,
      fn = function(r)
        assert_layout_safety(r)
        local gmToggle = TF.findNodeOrFail(r, "btn_gmToggle", "live_toggle")
        local gmDrawer = TF.findNodeOrFail(r, "panel_gmDrawer", "live_drawer")
        r:assertVisible("live_toggle_visible", gmToggle)
        r:assertHidden("live_drawer_hidden", gmDrawer)
        assert_gm_layout_safety(r, "btn_gmToggle")
      end,
    },
    TF.screenshotStep("LIVE_GM_COLLAPSED"),

    TF.scene("实机 GM 面板展开态与 Tab 切换"),
    {
      name = "live_gm_expand_and_tabs",
      delay = 0.3,
      fn = function(r)
        TF.safeClick(r, "btn_gmToggle")
        r:assertVisible("live_drawer_open", TF.findNodeOrFail(r, "panel_gmDrawer", "live_drawer_open"))
        assert_gm_layout_safety(r, "panel_gmDrawer")
        TF.safeClick(r, "btn_gmTab_items")
        r:assertVisible("live_items_tab", TF.findNodeOrFail(r, "list_gmActions_items", "live_list_items"))
        TF.safeClick(r, "btn_gmTab_range")
        r:assertVisible("live_range_tab", TF.findNodeOrFail(r, "list_gmActions_range", "live_list_range"))
      end,
    },
    TF.screenshotStep("LIVE_GM_EXPANDED"),

    TF.scene("实机生成带刀假人与状态验证"),
    {
      name = "live_gm_spawn_dummy",
      delay = 0.4,
      fn = function(r)
        TF.safeClick(r, "btn_gmAct_spawn_dummy_normal")
        if opts.breakDummy ~= false then
          TF.safeClick(r, "btn_gmAct_dummy_slow")
        end
      end,
    },
    TF.screenshotStep("LIVE_GM_RANGE"),
  }

  if opts.resetAtEnd ~= false then
    steps[#steps + 1] = TF.scene("实机一键重置清理残留")
    steps[#steps + 1] = {
      name = "live_gm_reset_sandbox",
      delay = 0.5,
      fn = function(r)
        TF.safeClick(r, "btn_gmResetAll")
      end,
    }
  end

  TF.runSteps(runner, steps)
  return runner
end

return M
