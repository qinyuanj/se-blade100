param(
  [string]$EditorInstance = "",
  [ValidateSet("auto", "editor", "play")]
  [string]$Mode = "auto"
)

$ErrorActionPreference = "Stop"
$cli = Join-Path $env:USERPROFILE ".eggitor\cli\editor-cli.exe"
if (-not (Test-Path $cli)) {
  Write-Error "editor-cli.exe not found at $cli"
  exit 3
}

$baseArgs = @("--timeout", "15")
if ($EditorInstance -ne "") {
  $baseArgs += @("--editor-instance", $EditorInstance)
}

$status = (& $cli @baseArgs status --json) | ConvertFrom-Json
if (-not $status.running) {
  Write-Error "Editor instance is not running."
  exit 3
}

$effectiveMode = $Mode
if ($effectiveMode -eq "auto") {
  $effectiveMode = if ($status.in_game_runtime -eq $true) { "play" } else { "editor" }
}

Write-Output ("AUDIT_MODE=" + $effectiveMode + " STATE=" + $status.editor_state + " MAP=" + $status.map_name + " SESSION=" + $status.play_session)

if ($effectiveMode -eq "editor") {
  if ($status.in_game_runtime -eq $true) {
    Write-Error "Requested editor mode audit while editor is in play mode."
    exit 2
  }
  $lua = @'
local services = { 'World', 'ReplicatedStorage', 'ReplicatedFirst', 'Lighting', 'SoundService' }
local found = {}
local total = 0
local function walk(node, path)
  total = total + 1
  local okT, t = pcall(function() return node:GetUnitType() end)
  local ut = okT and tostring(t) or ''
  local okN, nm = pcall(function() return node:GetName() end)
  local name = okN and tostring(nm) or ''
  local cur = path .. '/' .. name
  if ut == 'EffectUnit' or ut == 'LinkEffectUnit' then
    local okU, uid = pcall(function() return node:GetUnitId() end)
    local okE, eid = pcall(function() return node:GetProperty('EffectId') end)
    local okP, pos = pcall(function() return node:GetPosition() end)
    found[#found + 1] = string.format('STATIC_FX|%s|type=%s|uid=%s|eid=%s|pos=(%.1f,%.1f,%.1f)',
      cur, ut, tostring(okU and uid or '?'), tostring(okE and eid or ''),
      (okP and pos and pos.x) or 0, (okP and pos and pos.y) or 0, (okP and pos and pos.z) or 0)
  end
  local okC, ch = pcall(function() return node:GetChildren() end)
  if okC and ch then
    for i = 1, #ch do walk(ch[i], cur) end
  end
end
for _, svcName in ipairs(services) do
  local okS, svc = pcall(function() return editor:GetService(svcName) end)
  if okS and svc then walk(svc, '') end
end
local out = { 'TOTAL_NODES=' .. total, 'STATIC_EFFECT_COUNT=' .. #found }
for i = 1, #found do out[#out + 1] = found[i] end
return table.concat(out, ' ; ')
'@
  $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("blade100_fx_audit_" + [guid]::NewGuid().ToString("N") + ".lua")
  try {
    Set-Content -Path $tmp -Value $lua -Encoding UTF8
    $res = (& $cli @baseArgs exec --platform editor --file $tmp --json) | ConvertFrom-Json
    if (-not $res.success) { Write-Error ("Editor audit exec failed: " + ($res | ConvertTo-Json -Compress)); exit 1 }
    $text = [string]$res.result
    Write-Output $text
    if ($text -notmatch "STATIC_EFFECT_COUNT=0\b") { exit 1 }
    exit 0
  } finally {
    Remove-Item $tmp -ErrorAction SilentlyContinue
  }
}

if ($status.in_game_runtime -ne $true) {
  Write-Error "Requested play mode audit while editor is not in play mode."
  exit 2
}

$playLua = @'
local W = game:GetService('World')
local banned = {
  [''] = true,
  ['official://effect/2125'] = true,
  ['official://effect/2200'] = true,
  ['official://effect/2206'] = true,
  ['official://effect/2276'] = true,
  ['official://effect/2311'] = true,
}
local counts = {}
local violations = {}
local totalFx = 0
local function walk(n, path)
  local okE, eid = pcall(function() return n.EffectId end)
  local okT, tp = pcall(function() return n.Type end)
  local isFx = (okT and (tostring(tp) == 'EffectUnit' or tostring(tp) == 'LinkEffectUnit'))
    or (okE and eid ~= nil and tostring(eid) ~= '4')
  if isFx then
    totalFx = totalFx + 1
    local eidStr = okE and tostring(eid or '') or ''
    counts[eidStr] = (counts[eidStr] or 0) + 1
    local okU, uid = pcall(function() return n.UnitId end)
    local okP, pos = pcall(function() return n.Position end)
    local okPar, par = pcall(function() return n.Parent and n.Parent.Name end)
    local px, py, pz = (okP and pos and pos.x) or 0, (okP and pos and pos.y) or 0, (okP and pos and pos.z) or 0
    if banned[eidStr] then
      violations[#violations + 1] = string.format('BANNED_FX|uid=%s|par=%s|eid=%s|pos=(%.1f,%.1f,%.1f)',
        tostring(okU and uid or '?'), tostring(okPar and par or ''), eidStr, px, py, pz)
    elseif eidStr ~= 'official://effect/432' and py > 12.0 then
      violations[#violations + 1] = string.format('HIGH_ALT_FX|uid=%s|par=%s|eid=%s|pos=(%.1f,%.1f,%.1f)',
        tostring(okU and uid or '?'), tostring(okPar and par or ''), eidStr, px, py, pz)
    end
  end
  local okC, ch = pcall(function() return n:GetChildren() end)
  if okC and ch then
    local okN, nm = pcall(function() return n.Name end)
    for i = 1, #ch do walk(ch[i], path .. '/' .. tostring(okN and nm or '')) end
  end
end
walk(W, '')
local summary = {}
for k, v in pairs(counts) do summary[#summary + 1] = string.format('%s=%d', k, v) end
table.sort(summary)
local out = {
  'RUNTIME_FX_TOTAL=' .. totalFx,
  'RUNTIME_FX_BY_ID=' .. table.concat(summary, ', '),
  'VIOLATIONS=' .. #violations
}
for i = 1, #violations do out[#out + 1] = violations[i] end
return table.concat(out, '\n')
'@

$tmpPlay = Join-Path ([System.IO.Path]::GetTempPath()) ("blade100_fx_audit_play_" + [guid]::NewGuid().ToString("N") + ".lua")
$failed = $false
try {
  Set-Content -Path $tmpPlay -Value $playLua -Encoding UTF8
  foreach ($plat in @("server", "client")) {
    $res = (& $cli @baseArgs exec --platform $plat --file $tmpPlay --json) | ConvertFrom-Json
    Write-Output ("=== PLATFORM: " + $plat + " ===")
    if (-not $res.success) {
      Write-Error ("Play audit failed on " + $plat + ": " + ($res | ConvertTo-Json -Compress))
      $failed = $true
    } else {
      $text = [string]$res.result
      Write-Output $text
      if ($text -notmatch "VIOLATIONS=0\b") { $failed = $true }
    }
  }
} finally {
  Remove-Item $tmpPlay -ErrorAction SilentlyContinue
}
if ($failed) { exit 1 }
exit 0
