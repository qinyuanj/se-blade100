local okRunService, RunService = pcall(function()
  return game and game:GetService("RunService")
end)
local okStudio, isStudio = pcall(function()
  return RunService and RunService.IsStudio and RunService:IsStudio()
end)
if not (okRunService and okStudio and isStudio == true) then
  return
end

local Bootstrap = require("client.app.bootstrap")
local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local GmProtocol = require("common.protocol.api").GmProtocol
local UiLayout = require("client.ui_kit.api").UiLayout
local Players = game:GetService("Players")
local CameraService = game:GetService("CameraService")
local UserInputService = game:GetService("UserInputService")

local M = {}

local function get_views()
  local rt = Bootstrap.Init({})
  if not rt or not rt.views then
    return nil, "no_runtime_views"
  end
  return rt, rt.views
end

local function read_res()
  local lp = Players and Players.LocalPlayer
  local em = lp and lp.PlayerGui and lp.PlayerGui.EuiManager
  local dr = em and em.GetDeviceResolution and em:GetDeviceResolution() or nil
  local vp = CameraService and CameraService.ViewportSize or nil
  return {
    drW = dr and math.floor(dr.x + 0.5) or 0,
    drH = dr and math.floor(dr.y + 0.5) or 0,
    vpW = vp and math.floor(vp.x + 0.5) or 0,
    vpH = vp and math.floor(vp.y + 0.5) or 0,
  }
end

local function make_sample_respawn(isPaused)
  local hud = {
    state = Config.PLAYER_STATE.DEAD,
    health = 0,
    maxHealth = 2400,
    bladeLevel = 20,
    bladeCount = 21,
    aliveBladeCount = 0,
    kills = 7,
    respawnCount = 2,
    -- 覆盖 1.2 满级极长文案（Lv.20 360/360°/s, 2400/2400, 12.0/12.0m）与未满级状态（未到 19 次不报已购满）
    permStats = { lv = 19, cnt = 5, spd = 19, len = 8, move = 0, hp = 19 },
    preDeathStats = {
      lv = 20,
      cnt = 21,
      spd = 360,
      len = 12.0,
      movePct = 290,
      maxHealth = 2400,
    },
  }
  local rs = {
    visible = true,
    remain = isPaused and 8.5 or 11.4,
    totalWait = 15.0,
    respawnCount = 2,
    reduceSec = 10,
    permRespawnCharmCount = 2,
    permStats = hud.permStats,
    preDeathStats = hud.preDeathStats,
    isPaused = (isPaused == true),
    pauseRemain = isPaused and 28.5 or 0,
  }
  return rs, hud
end

function M.check_live()
  local _, views = get_views()
  if not views then
    print("[E2E_LIVE] ok=false err=no_runtime_views")
    return
  end
  local r = read_res()
  local ok = (type(views.hud and views.hud.ApplyLayout) == "function")
    and (type(views.leaderboard and views.leaderboard.ApplyLayout) == "function")
    and (type(views.respawn and views.respawn.ApplyLayout) == "function")
    and (type(views.gm and views.gm.ApplyLayout) == "function")
  print(string.format(
    "[E2E_LIVE] ok=%s dr=%dx%d vp=%dx%d hud=%s lb=%s rs=%s gm=%s",
    tostring(ok), r.drW, r.drH, r.vpW, r.vpH,
    type(views.hud and views.hud.ApplyLayout),
    type(views.leaderboard and views.leaderboard.ApplyLayout),
    type(views.respawn and views.respawn.ApplyLayout),
    type(views.gm and views.gm.ApplyLayout)
  ))
end

function M.scene(name)
  local rt, views = get_views()
  if not views then
    print("[E2E_SCENE] ok=false scene=" .. tostring(name) .. " err=no_runtime_views")
    return
  end
  local r = read_res()
  local layout = UiLayout.Compute(r.drW, r.drH)
  local hud, lb, rs, gm = views.hud, views.leaderboard, views.respawn, views.gm

  if name == "hud_full" then
    if lb then lb:Close() end
    if rs and rs.nodes and rs.nodes.mask then rs.nodes.mask.Visible = false end
    if hud then
      hud:SetCombatHudSuppressed(false)
      if hud.SetStatsExpanded then hud:SetStatsExpanded(true) end
    end
    if gm then gm:SetExpanded(true) end
    local combatVis = hud and hud.nodes and hud.nodes.panel_combatHud and hud.nodes.panel_combatHud.Visible
    local statsExp = hud and hud.IsStatsExpanded and hud:IsStatsExpanded() == true
    local gmExp = gm and gm:GetExpanded() == true
    print(string.format(
      "[E2E_SCENE] ok=true scene=hud_full dr=%dx%d vp=%dx%d combatVis=%s statsExp=%s gmExp=%s gmStatus=%s",
      r.drW, r.drH, r.vpW, r.vpH, tostring(combatVis), tostring(statsExp), tostring(gmExp),
      tostring(gm and gm.nodes and gm.nodes.label_gmStatus and gm.nodes.label_gmStatus.Text or "")
    ))
    return
  end

  if name == "lb_kill" or name == "lb_respawn" then
    if rs and rs.nodes and rs.nodes.mask then rs.nodes.mask.Visible = false end
    if gm then gm:SetExpanded(false) end
    if lb then
      lb:Open(name == "lb_kill" and "kill" or "respawn")
      if name == "lb_respawn" then
        lb._activeScope = "global"
        lb:UpdateLeaderboards(lb._lastBoardState, lb._lastLocalUserId)
      else
        lb._activeScope = "room"
        lb:UpdateLeaderboards(lb._lastBoardState, lb._lastLocalUserId)
      end
    end
    local combatVis = hud and hud.nodes and hud.nodes.panel_combatHud and hud.nodes.panel_combatHud.Visible
    local lbVis = lb and lb.nodes and lb.nodes.mask and lb.nodes.mask.Visible
    local hasBg = lb and lb.nodes and lb.nodes.listBg ~= nil
    local ok = (lbVis == true) and (combatVis == false) and (hasBg == true)
    print(string.format(
      "[E2E_SCENE] ok=%s scene=%s dr=%dx%d vp=%dx%d lbVis=%s combatVis=%s hasListBg=%s tab=%s scope=%s",
      tostring(ok), name, r.drW, r.drH, r.vpW, r.vpH,
      tostring(lbVis), tostring(combatVis), tostring(hasBg),
      tostring(lb and lb._activeTab), tostring(lb and lb._activeScope)
    ))
    return
  end

  if name == "shop" or name == "shop_paused" then
    if lb then lb:Close() end
    if gm then gm:SetExpanded(false) end
    local sampleRs, sampleHud = make_sample_respawn(name == "shop_paused")
    if hud then hud:SetCombatHudSuppressed(true) end
    if rs then rs:UpdateRespawn(sampleRs, sampleHud) end
    local panel = rs and rs.nodes and rs.nodes.panel
    local topY = panel and (panel.Position.y + panel.Size.y * 0.5) or -1
    local botY = panel and (panel.Position.y - panel.Size.y * 0.5) or -1
    local topClear = (topY > 0) and (topY <= r.drH + 1.0) and (botY >= -1.0)
    print(string.format(
      "[E2E_SCENE] ok=%s scene=%s dr=%dx%d vp=%dx%d topY=%.1f drH=%d botY=%.1f clear=%s",
      tostring(topClear), name, r.drW, r.drH, r.vpW, r.vpH, topY, r.drH, botY, tostring(topClear)
    ))
    return
  end

  if name == "dynamic_setup" then
    if lb then lb:Close() end
    if rs and rs.nodes and rs.nodes.mask then rs.nodes.mask.Visible = false end
    if hud then
      hud:SetCombatHudSuppressed(false)
      if hud.SetStatsExpanded then hud:SetStatsExpanded(true) end
    end
    if gm then
      gm:SetExpanded(true)
      gm:SelectTab("range")
      gm:OnAck(GmProtocol.build_ack(true, "ai_set_target", nil, { target = 60 }))
    end
    print(string.format("[E2E_SCENE] ok=true scene=dynamic_setup dr=%dx%d vp=%dx%d", r.drW, r.drH, r.vpW, r.vpH))
    return
  end

  if name == "cleanup" then
    if lb then lb:Close() end
    if rs then rs:UpdateRespawn({ visible = false, remain = 0, totalWait = 15 }, nil) end
    if hud then hud:SetCombatHudSuppressed(false) end
    if gm then gm:SetExpanded(false) end
    print(string.format("[E2E_SCENE] ok=true scene=cleanup dr=%dx%d", r.drW, r.drH))
    return
  end

  print("[E2E_SCENE] ok=false scene=" .. tostring(name) .. " err=unknown_scene")
end

function M.check_state(tag)
  local _, views = get_views()
  if not views then
    print("[E2E_STATE] ok=false tag=" .. tostring(tag) .. " err=no_runtime_views")
    return
  end
  local r = read_res()
  local hud, gm, lb = views.hud, views.gm, views.leaderboard
  local statsExp = hud and hud.IsStatsExpanded and hud:IsStatsExpanded() == true
  local gmExp = gm and gm:GetExpanded() == true
  local gmTab = gm and gm:GetActiveTab() or ""
  local gmAiTarget = gm and gm._aiTarget or 0
  local lbOpen = lb and lb:IsOpen() == true
  local lbTab = lb and lb._activeTab or ""
  local lbScope = lb and lb._activeScope or ""
  local aspect = (r.drH > 0) and (r.drW / r.drH) or 0
  print(string.format(
    "[E2E_STATE] ok=true tag=%s dr=%dx%d vp=%dx%d aspect=%.3f statsExp=%s gmExp=%s gmTab=%s gmAiTarget=%d lbOpen=%s lbTab=%s lbScope=%s",
    tostring(tag or ""), r.drW, r.drH, r.vpW, r.vpH, aspect,
    tostring(statsExp), tostring(gmExp), tostring(gmTab), tonumber(gmAiTarget) or 0,
    tostring(lbOpen), tostring(lbTab), tostring(lbScope)
  ))
end

function M.arrow_4q()
  local r = read_res()
  local layout = UiLayout.Compute(r.drW, r.drH)
  local z = layout.zones
  local function in_rect(x, y, rect)
    return rect and x >= rect.x1 and x <= rect.x2 and y >= rect.y1 and y <= rect.y2
  end
  local function in_circle(x, y, c)
    if not c then return false end
    local dx, dy = x - c.cx, y - c.cy
    return (dx * dx + dy * dy) < (c.radius * c.radius)
  end

  local cases = {
    { name = "BL_joy",  sx = -150,         sy = r.vpH + 150, dx = -80, dz = -80 },
    { name = "BR_jump", sx = r.vpW + 150,  sy = r.vpH + 150, dx =  80, dz = -80 },
    { name = "TL_sys",  sx = -150,         sy = -150,        dx = -80, dz =  80 },
    { name = "TR_menu", sx = r.vpW + 150,  sy = -150,        dx =  80, dz =  80 },
  }
  local allOk = true
  local parts = {}
  for _, c in ipairs(cases) do
    local uiPos = UserInputService:ConvertScreenToUIPosition(Vector2.New(c.sx, c.sy))
    local spec = Protocol.compute_leader_arrow(
      { x = 0, z = 0, state = Config.PLAYER_STATE.ALIVE },
      { x = c.dx, z = c.dz, name = "Leader", userId = "leader_1", kills = 10 },
      {
        screenPoint = { x = uiPos.x, y = uiPos.y, z = 1.0 },
        viewportWidth = r.drW,
        viewportHeight = r.drH,
      }
    )
    local cx, cy = UiLayout.ClampLeaderArrow(spec.edgeX, spec.edgeY, layout)
    local bad = in_rect(cx, cy, z.joystick)
      or in_rect(cx, cy, z.jump)
      or in_circle(cx, cy, z.rollCore)
      or in_rect(cx, cy, z.topLeftSys)
      or in_rect(cx, cy, z.topRightSys)
      or cx < 0 or cx > r.drW or cy < 0 or cy > r.drH
    local ok = (not bad) and (spec.visible == true)
    if not ok then allOk = false end
    parts[#parts + 1] = string.format(
      "%s=(%.0f,%.0f->%.0f,%.0f,ok=%s)",
      c.name, spec.edgeX or -1, spec.edgeY or -1, cx, cy, tostring(ok)
    )
  end
  print(string.format(
    "[E2E_ARROW_4Q] ok=%s dr=%dx%d vp=%dx%d %s",
    tostring(allOk), r.drW, r.drH, r.vpW, r.vpH, table.concat(parts, " ")
  ))
end

_G.__UI_E2E = M
print("[E2E_PROBE] ready=true")
