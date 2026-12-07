<#
.SYNOPSIS
  SE 编辑器真机百人场景端到端性能压测工具（只读注入，可重复执行）。
.DESCRIPTION
  自动启动试玩 -> 采样 1P 空载基线 -> 通过 GM 生成 100 名满配假人 ->
  采样 100P 全图巡逻（服务端 + 客户端） -> 聚集 100 名假人至玩家周围 9~26m 环带 ->
  采样 100P 同屏聚集密集混战（服务端 + 客户端） -> 停止试玩并输出结构化摘要。
#>
param(
  [int]$DummyCount = 100,
  [int]$WarmupSeconds = 3,
  [int]$SampleFrames = 45,
  [string]$EditorInstance = "百人转刀大比拼",
  [switch]$SkipPlayStop
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$TmpDir = Join-Path $RepoRoot "tmp"
if (-not (Test-Path $TmpDir)) { New-Item -ItemType Directory -Path $TmpDir | Out-Null }

$CliIdleFile = Join-Path $TmpDir "_e2e_cli_idle.lua"
$SrvRoamFile = Join-Path $TmpDir "_e2e_srv_roam.lua"
$CliRoamFile = Join-Path $TmpDir "_e2e_cli_roam.lua"
$SrvClusterFile = Join-Path $TmpDir "_e2e_srv_cluster.lua"
$CliClusterFile = Join-Path $TmpDir "_e2e_cli_cluster.lua"

@"
local World = game:GetService("World")
local RunService = game:GetService("RunService")
local Config = require("common.blade100.config")

local dts = {}
local lastT = World:GetServerTime()
local mem0 = collectgarbage("count")
local conn
conn = RunService.FrameUpdate:Connect(function()
  local now = World:GetServerTime()
  dts[#dts + 1] = (now - lastT) * 1000
  lastT = now
  if #dts >= $SampleFrames then
    conn:Disconnect()
    table.sort(dts)
    local sum = 0
    for i = 1, #dts do sum = sum + dts[i] end
    local med = dts[math.ceil(#dts * 0.5)]
    local p95 = dts[math.ceil(#dts * 0.95)]
    print(string.format("[E2E_1P_IDLE] n=%d med=%.2fms avg=%.2fms p95=%.2fms fps=%.1f mem=%.0f->%.0fKB",
      #dts, med, sum / #dts, p95, 1000 / math.max(0.01, med), mem0, collectgarbage("count")))
    local gm = RemoteEvent.New((Config.EVENTS and Config.EVENTS.GM) or "Blade100_GM")
    gm:FireServer({ action = "spawn_dummy_batch", preset = "maxed", count = $DummyCount })
    print("[E2E_SPAWN_SENT] count=$DummyCount")
  end
end)
"@ | Set-Content -Encoding UTF8 $CliIdleFile

@"
local World = game:GetService("World")
local RunService = game:GetService("RunService")
local Runtime = require("server.blade100.runtime")

local keys = { "_step_tick", "_step_ice_combat", "_step_pvp_combat", "_step_soul_orbs", "_step_dummy_patrol", "_step_status_timers" }
local orig, stats = {}, {}
for _, k in ipairs(keys) do
  if type(Runtime[k]) == "function" then
    orig[k] = Runtime[k]
    stats[k] = { sum = 0, max = 0, n = 0 }
    local fn = orig[k]
    Runtime[k] = function(self, ...)
      local t0 = World:GetServerTime()
      local r1, r2, r3 = fn(self, ...)
      local dt = (World:GetServerTime() - t0) * 1000
      local st = stats[k]
      st.sum = st.sum + dt
      if dt > st.max then st.max = dt end
      st.n = st.n + 1
      return r1, r2, r3
    end
  end
end

local startT = World:GetServerTime()
local mem0 = collectgarbage("count")
local hbDts = {}
local lastT = startT
local conn
conn = RunService.Heartbeat:Connect(function()
  local now = World:GetServerTime()
  hbDts[#hbDts + 1] = (now - lastT) * 1000
  lastT = now
  if now - startT >= 3.0 then
    conn:Disconnect()
    for k, fn in pairs(orig) do Runtime[k] = fn end
    table.sort(hbDts)
    local parts = {}
    for _, k in ipairs(keys) do
      local st = stats[k]
      if st and st.n > 0 then
        parts[#parts + 1] = string.format("%s=%.3fms(max=%.2f)", k, st.sum / st.n, st.max)
      end
    end
    local hbMed = #hbDts > 0 and hbDts[math.ceil(#hbDts * 0.5)] or 0
    local hbMax = #hbDts > 0 and hbDts[#hbDts] or 0
    print(string.format("[E2E_ROAM_SRV] ticks=%d hbMed=%.2fms hbMax=%.2fms mem=%.0f->%.0fKB | %s",
      #hbDts, hbMed, hbMax, mem0, collectgarbage("count"), table.concat(parts, " | ")))
  end
end)
"@ | Set-Content -Encoding UTF8 $SrvRoamFile

@"
local World = game:GetService("World")
local RunService = game:GetService("RunService")
local BladeRenderer = require("client.blade100.blade_renderer")

local origOnFrame = BladeRenderer.on_frame
local onSum, onMax, onN, giSum, giN, activeLast, activePlayersLast = 0, 0, 0, 0, 0, 0, 0
local hookedHost, origGI, refRenderer = false, nil, nil

BladeRenderer.on_frame = function(self, ...)
  if not hookedHost and self and self.host and self.host.get_player_render_inputs then
    hookedHost = true
    refRenderer = self
    origGI = self.host.get_player_render_inputs
    self.host.get_player_render_inputs = function(...)
      local t0 = World:GetServerTime()
      local res = origGI(...)
      giSum = giSum + (World:GetServerTime() - t0) * 1000
      giN = giN + 1
      return res
    end
  end
  local t0 = World:GetServerTime()
  local r = origOnFrame(self, ...)
  local dt = (World:GetServerTime() - t0) * 1000
  onSum = onSum + dt
  if dt > onMax then onMax = dt end
  onN = onN + 1
  if self and self.active then
    local c, pc = 0, 0
    for _, v in pairs(self.active) do
      if type(v) == "table" and v.maxSlot ~= nil then
        pc = pc + 1
        for s = 0, v.maxSlot do
          if v[s] ~= nil then c = c + 1 end
        end
      elseif v ~= nil then
        c = c + 1
      end
    end
    activeLast = c
    activePlayersLast = pc
  end
  return r
end

local dts = {}
local lastT = World:GetServerTime()
local mem0 = collectgarbage("count")
local conn
conn = RunService.FrameUpdate:Connect(function()
  local now = World:GetServerTime()
  dts[#dts + 1] = (now - lastT) * 1000
  lastT = now
  if #dts >= $SampleFrames then
    conn:Disconnect()
    BladeRenderer.on_frame = origOnFrame
    if refRenderer and refRenderer.host and origGI then
      refRenderer.host.get_player_render_inputs = origGI
    end
    table.sort(dts)
    local sum = 0
    for i = 1, #dts do sum = sum + dts[i] end
    local med = dts[math.ceil(#dts * 0.5)]
    local p95 = dts[math.ceil(#dts * 0.95)]
    print(string.format("[E2E_ROAM_CLI] n=%d med=%.2fms avg=%.2fms p95=%.2fms fps=%.1f | onFrame=%.2fms(max=%.2f) getInputs=%.2fms activeBlades=%d activePlayers=%d mem=%.0f->%.0fKB",
      #dts, med, sum / #dts, p95, 1000 / math.max(0.01, med),
      onN > 0 and (onSum / onN) or -1, onMax, giN > 0 and (giSum / giN) or -1,
      activeLast, activePlayersLast, mem0, collectgarbage("count")))
  end
end)
"@ | Set-Content -Encoding UTF8 $CliRoamFile

@"
local World = game:GetService("World")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Runtime = require("server.blade100.runtime")

local px, py, pz = 0, 2, 0
for _, p in pairs(Players:GetPlayers()) do
  if p.Character and p.Character.GetPosition then
    local pos = p.Character:GetPosition()
    px, py, pz = pos.x, pos.y, pos.z
    break
  end
end
local container = World:FindFirstChild("Blade100_SandboxDummies")
local dummies = {}
if container then
  for _, c in ipairs(container:GetChildren()) do dummies[#dummies + 1] = c end
end
if #dummies == 0 then
  for _, c in ipairs(World:GetChildren()) do
    if tostring(c.Name or ""):sub(1, 6) == "Dummy_" then dummies[#dummies + 1] = c end
  end
end
local n = #dummies
for i = 1, n do
  local ring = (i % 4)
  local r = 9.0 + ring * 5.5
  local ang = (i / math.max(1, n)) * math.pi * 2 * 4 + ring * 0.4
  pcall(function()
    dummies[i]:SetPosition(Vector3.New(px + math.cos(ang) * r, py, pz + math.sin(ang) * r))
  end)
end

local keys = { "_step_tick", "_step_ice_combat", "_step_pvp_combat", "_step_soul_orbs", "_step_dummy_patrol", "_step_status_timers" }
local orig, stats = {}, {}
for _, k in ipairs(keys) do
  if type(Runtime[k]) == "function" then
    orig[k] = Runtime[k]
    stats[k] = { sum = 0, max = 0, n = 0 }
    local fn = orig[k]
    Runtime[k] = function(self, ...)
      local t0 = World:GetServerTime()
      local r1, r2, r3 = fn(self, ...)
      local dt = (World:GetServerTime() - t0) * 1000
      local st = stats[k]
      st.sum = st.sum + dt
      if dt > st.max then st.max = dt end
      st.n = st.n + 1
      return r1, r2, r3
    end
  end
end

local startT = World:GetServerTime()
local hbDts = {}
local lastT = startT
local conn
conn = RunService.Heartbeat:Connect(function()
  local now = World:GetServerTime()
  if now - startT >= 1.5 then
    hbDts[#hbDts + 1] = (now - lastT) * 1000
  end
  lastT = now
  if now - startT >= 4.5 then
    conn:Disconnect()
    for k, fn in pairs(orig) do Runtime[k] = fn end
    table.sort(hbDts)
    local parts = {}
    for _, k in ipairs(keys) do
      local st = stats[k]
      if st and st.n > 0 then
        parts[#parts + 1] = string.format("%s=%.3fms(max=%.2f)", k, st.sum / st.n, st.max)
      end
    end
    local hbMed = #hbDts > 0 and hbDts[math.ceil(#hbDts * 0.5)] or 0
    local hbMax = #hbDts > 0 and hbDts[#hbDts] or 0
    print(string.format("[E2E_CLUSTER_SRV] moved=%d ticks=%d hbMed=%.2fms hbMax=%.2fms | %s",
      n, #hbDts, hbMed, hbMax, table.concat(parts, " | ")))
  end
end)
"@ | Set-Content -Encoding UTF8 $SrvClusterFile

@"
local World = game:GetService("World")
local RunService = game:GetService("RunService")
local BladeRenderer = require("client.blade100.blade_renderer")

local origOnFrame = BladeRenderer.on_frame
local onSum, onMax, onN, activeMax, activePlayersMax = 0, 0, 0, 0, 0
local startT = World:GetServerTime()
local collecting = false

BladeRenderer.on_frame = function(self, ...)
  if not collecting then return origOnFrame(self, ...) end
  local t0 = World:GetServerTime()
  local r = origOnFrame(self, ...)
  local dt = (World:GetServerTime() - t0) * 1000
  onSum = onSum + dt
  if dt > onMax then onMax = dt end
  onN = onN + 1
  if self and self.active then
    local c, pc = 0, 0
    for _, v in pairs(self.active) do
      if type(v) == "table" and v.maxSlot ~= nil then
        pc = pc + 1
        for s = 0, v.maxSlot do
          if v[s] ~= nil then c = c + 1 end
        end
      elseif v ~= nil then
        c = c + 1
      end
    end
    if c > activeMax then activeMax = c end
    if pc > activePlayersMax then activePlayersMax = pc end
  end
  return r
end

local dts = {}
local lastT = startT
local conn
conn = RunService.FrameUpdate:Connect(function()
  local now = World:GetServerTime()
  local dt = (now - lastT) * 1000
  lastT = now
  if now - startT < 1.5 then return end
  collecting = true
  dts[#dts + 1] = dt
  if #dts >= $SampleFrames then
    conn:Disconnect()
    BladeRenderer.on_frame = origOnFrame
    table.sort(dts)
    local sum = 0
    for i = 1, #dts do sum = sum + dts[i] end
    local med = dts[math.ceil(#dts * 0.5)]
    local p95 = dts[math.ceil(#dts * 0.95)]
    print(string.format("[E2E_CLUSTER_CLI] n=%d med=%.2fms avg=%.2fms p95=%.2fms fps=%.1f | onFrame=%.2fms(max=%.2f) activeBlades=%d activePlayers=%d",
      #dts, med, sum / #dts, p95, 1000 / math.max(0.01, med),
      onN > 0 and (onSum / onN) or -1, onMax, activeMax, activePlayersMax))
  end
end)
"@ | Set-Content -Encoding UTF8 $CliClusterFile

$instArgs = @("--editor-instance", $EditorInstance)
$startJson = editor-cli play start @instArgs --json | ConvertFrom-Json
if (-not $startJson.success) {
  throw "play start failed: $($startJson | ConvertTo-Json -Compress)"
}
$sid = $startJson.playtest_id
Write-Host "Playtest started: $sid"

try {
  $ready = $false
  for ($try = 0; $try -lt 20; $try++) {
    Start-Sleep -Seconds 1
    $probe = editor-cli exec "local _ = 1" @instArgs --runtime client 2>&1
    if ($LASTEXITCODE -eq 0) {
      $ready = $true
      break
    }
  }
  if (-not $ready) {
    throw "Client VM did not become ready within 20s"
  }
  Start-Sleep -Seconds 1
  editor-cli exec @instArgs --runtime client --file $CliIdleFile | Out-Null
  Start-Sleep -Seconds ($WarmupSeconds + 4)

  editor-cli exec @instArgs --runtime server --file $SrvRoamFile | Out-Null
  editor-cli exec @instArgs --runtime client --file $CliRoamFile | Out-Null
  Start-Sleep -Seconds 6

  editor-cli exec @instArgs --runtime server --file $SrvClusterFile | Out-Null
  editor-cli exec @instArgs --runtime client --file $CliClusterFile | Out-Null
  Start-Sleep -Seconds 8

  Write-Host "=== E2E RESULTS ($sid) ==="
  editor-cli log grep @instArgs "E2E_" --play-session $sid
  Write-Host "=== ERRORS ($sid) ==="
  editor-cli log grep @instArgs "\[error/" --play-session $sid
}
finally {
  if (-not $SkipPlayStop) {
    editor-cli play stop @instArgs --json | Out-Null
    Write-Host "Playtest stopped: $sid"
  }
}
