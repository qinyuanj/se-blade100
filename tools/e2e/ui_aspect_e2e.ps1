param(
  [Parameter(Mandatory = $true)]
  [string]$EditorInstance,

  [string]$CliPath = (Join-Path $env:USERPROFILE ".eggitor\cli\editor-cli.exe"),

  [string]$OutDir = "",

  [string]$Ratios = "4:3,16:10,16:9,19:9,20:9",

  [string]$Scenes = "hud_full,lb_kill,lb_respawn,shop,shop_paused,dynamic_free,arrow_4q",

  [string]$SyncFrom = "",
  [string]$SyncTarget = "",
  [string]$SyncFiles = "",

  [int]$SettleMs = 400,
  [int]$PlayTimeoutSec = 90,
  [switch]$KeepPlaying
)

$ErrorActionPreference = "Stop"

function Split-CsvParam {
  param([string]$Value)
  if ([string]::IsNullOrWhiteSpace($Value)) { return @() }
  return @($Value -split '[,;]' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" })
}

$RatioList = Split-CsvParam $Ratios
$SceneList = Split-CsvParam $Scenes
$SyncFileList = Split-CsvParam $SyncFiles

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$probePath = Join-Path $scriptDir "ui_aspect_probe.lua"
if (-not (Test-Path $probePath)) {
  throw "Probe file not found: $probePath"
}
if (-not (Test-Path $CliPath)) {
  throw "editor-cli not found: $CliPath"
}
if ([string]::IsNullOrWhiteSpace($OutDir)) {
  $OutDir = Join-Path (Get-Location) "scratch\ui-aspect-e2e"
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class UiE2eWin32 {
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
  public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr hWnd, int X, int Y, int nWidth, int nHeight, bool bRepaint);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)]
  public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

  public static IntPtr FindTopWindowByPid(uint pid) {
    IntPtr best = IntPtr.Zero;
    long bestArea = -1;
    EnumWindows((h, l) => {
      if (!IsWindowVisible(h) || GetParent(h) != IntPtr.Zero) return true;
      uint wp; GetWindowThreadProcessId(h, out wp);
      if (wp != pid) return true;
      RECT r;
      if (GetWindowRect(h, out r)) {
        long area = (long)(r.Right - r.Left) * (long)(r.Bottom - r.Top);
        if (area > bestArea) { bestArea = area; best = h; }
      }
      return true;
    }, IntPtr.Zero);
    return best;
  }
}
"@

function Invoke-EditorCli {
  param([string[]]$CliArgs, [switch]$Json, [switch]$AllowFail)
  $full = @("--editor-instance", $EditorInstance)
  if ($Json) { $full += "--json" }
  $full += $CliArgs
  $out = & $CliPath @full 2>&1
  $code = $LASTEXITCODE
  $txt = ($out | Out-String).Trim()
  if (-not $AllowFail -and $code -ne 0) {
    throw "editor-cli failed (exit=$code): $($full -join ' ')`n$txt"
  }
  if ($Json) {
    $parsed = $null
    try { $parsed = $txt | ConvertFrom-Json } catch { $parsed = $null }
    return [pscustomobject]@{ ExitCode = $code; Raw = $txt; Data = $parsed }
  }
  return [pscustomobject]@{ ExitCode = $code; Raw = $txt }
}

function Get-EditorStatus {
  $res = Invoke-EditorCli -CliArgs @("status") -Json
  $d = $res.Data
  if ($d -and $d.data) { return $d.data }
  return $d
}

function Wait-EditorState {
  param([string]$Target, [int]$TimeoutSec = 90)
  $deadline = (Get-Date).AddSeconds($TimeoutSec)
  while ((Get-Date) -lt $deadline) {
    $d = Get-EditorStatus
    if ($Target -eq "playing" -and $d.in_game_runtime -eq $true) { return $d }
    if ($Target -eq "idle" -and $d.edit_mode -eq $true -and $d.in_game_runtime -eq $false -and $d.editor_state -eq "idle") { return $d }
    Start-Sleep -Milliseconds 700
  }
  throw "Timed out waiting for editor state: $Target"
}

function Set-ViewRatio {
  param([string]$Ratio)
  $lua = "editor:GetService('GameViewService'):SetViewRatio('$Ratio')"
  $res = Invoke-EditorCli -CliArgs @("exec", "--platform", "editor", $lua) -Json
  Start-Sleep -Milliseconds $SettleMs
  return $res
}

function Get-ViewRatio {
  $offset = Get-LogLength $script:LogFilePath
  $lua = "print('[E2E_RATIO]' .. tostring(editor:GetService('GameViewService'):GetViewRatio()))"
  Invoke-EditorCli -CliArgs @("exec", "--platform", "editor", $lua) -Json | Out-Null
  $deadline = (Get-Date).AddMilliseconds(2500)
  while ((Get-Date) -lt $deadline) {
    $chunk = Read-LogSince -Path $script:LogFilePath -Offset $offset
    if ($chunk -match '\[E2E_RATIO\]([0-9:a-zA-Z]+)') {
      return $Matches[1].Trim()
    }
    Start-Sleep -Milliseconds 60
  }
  return "4:3"
}

function Get-LogLength {
  param([string]$Path)
  if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path $Path)) { return [int64]0 }
  return (Get-Item $Path).Length
}

function Read-LogSince {
  param([string]$Path, [int64]$Offset)
  if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path $Path)) { return "" }
  $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
  try {
    if ($Offset -gt $fs.Length) { $Offset = 0 }
    $fs.Seek($Offset, [System.IO.SeekOrigin]::Begin) | Out-Null
    $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8)
    return $sr.ReadToEnd()
  } finally {
    $fs.Dispose()
  }
}

$script:ProbeSeq = 0
$script:LogFilePath = ""

function Invoke-ClientProbe {
  param([string]$Code, [string]$TagPattern = '\[E2E_')
  $script:ProbeSeq++
  $seqTag = "E2E_SEQ=$($script:ProbeSeq)"
  $offset = Get-LogLength $script:LogFilePath
  $wrapped = "$Code; print('[$seqTag]')"
  Invoke-EditorCli -CliArgs @("exec", "--platform", "client", $wrapped) -Json | Out-Null
  $deadline = (Get-Date).AddMilliseconds(3500)
  while ((Get-Date) -lt $deadline) {
    $chunk = Read-LogSince -Path $script:LogFilePath -Offset $offset
    if ($chunk -match "\[$seqTag\]") {
      $lines = @(@($chunk -split "`r?`n") | Where-Object { $_ -match $TagPattern -and $_ -notmatch '\[E2E_SEQ=' })
      if ($lines.Count -gt 0) {
        return ([string]$lines[-1]).Trim()
      }
      return ""
    }
    Start-Sleep -Milliseconds 80
  }
  return ""
}

function Capture-ValidShot {
  param([string]$FileName)
  $dest = Join-Path $OutDir $FileName
  for ($attempt = 1; $attempt -le 3; $attempt++) {
    $res = Invoke-EditorCli -CliArgs @("screenshot", "game", "--output", $dest) -Json -AllowFail
    $v = $null
    if ($res.Data -and $res.Data.validation) { $v = $res.Data.validation }
    elseif ($res.Data -and $res.Data.data -and $res.Data.data.validation) { $v = $res.Data.data.validation }
    if ($v -and $v.valid -eq $true -and $v.reason_code -eq "FRAME_VALID") {
      return [pscustomobject]@{
        file        = $FileName
        path        = $dest
        valid       = $true
        reason_code = [string]$v.reason_code
        attempts    = $attempt
      }
    }
    Start-Sleep -Milliseconds 350
  }
  return [pscustomobject]@{
    file        = $FileName
    path        = $dest
    valid       = $false
    reason_code = "VALIDATION_FAILED"
    attempts    = 3
  }
}

function Format-RatioSlug {
  param([string]$Ratio)
  return ($Ratio -replace ':', 'x')
}

$stInit = Get-EditorStatus
$script:LogFilePath = [string]$stInit.log_file
$editorPid = [uint32]0
if ($stInit.editor_pid) {
  $editorPid = [uint32]$stInit.editor_pid
} elseif ($stInit.log_file -and ([string]$stInit.log_file -match 'editor_(\d+)\.log')) {
  $editorPid = [uint32]$Matches[1]
}
$origRatio = Get-ViewRatio
$topHwnd = [UiE2eWin32]::FindTopWindowByPid($editorPid)
$origRect = New-Object UiE2eWin32+RECT
$hasOrigRect = $false
if ($topHwnd -ne [IntPtr]::Zero) {
  $hasOrigRect = [UiE2eWin32]::GetWindowRect($topHwnd, [ref]$origRect)
}

Write-Host "[E2E] instance=$EditorInstance pid=$editorPid origRatio=$origRatio hwnd=$($topHwnd.ToInt64()) out=$OutDir"

$report = [ordered]@{
  editor_instance = $EditorInstance
  editor_pid      = $editorPid
  orig_ratio      = $origRatio
  play_session    = $null
  synced_files    = @()
  live_check      = $null
  captures        = @()
  dynamic_steps   = @()
  arrow_4q        = $null
  logs            = $null
  all_passed      = $true
}

try {
  if ($SyncFileList.Count -gt 0) {
    if ([string]::IsNullOrWhiteSpace($SyncFrom) -or [string]::IsNullOrWhiteSpace($SyncTarget)) {
      throw "SyncFiles requires both -SyncFrom and -SyncTarget"
    }
    if ($stInit.in_game_runtime -eq $true) {
      Write-Host "[E2E] Stopping active play session before code sync..."
      Invoke-EditorCli -CliArgs @("play", "stop") -Json | Out-Null
      Wait-EditorState -Target "idle" -TimeoutSec $PlayTimeoutSec | Out-Null
    }
    foreach ($rel in $SyncFileList) {
      $src = Join-Path $SyncFrom $rel
      $dst = Join-Path $SyncTarget $rel
      if (-not (Test-Path $src)) { throw "Sync source missing: $src" }
      $dstDir = Split-Path -Parent $dst
      New-Item -ItemType Directory -Force -Path $dstDir | Out-Null
      Copy-Item -Force -Path $src -Destination $dst
      $report.synced_files += $rel
    }
    Write-Host "[E2E] Validating & pushing $($SyncFileList.Count) synced files..."
    Push-Location $SyncTarget
    try {
      Invoke-EditorCli -CliArgs @("code", "validate", "--strict") -Json | Out-Null
      Invoke-EditorCli -CliArgs @("code", "push") -Json | Out-Null
    } finally {
      Pop-Location
    }
  }

  $stNow = Get-EditorStatus
  $justStarted = $false
  if ($stNow.in_game_runtime -ne $true) {
    Write-Host "[E2E] Starting play session..."
    Invoke-EditorCli -CliArgs @("play", "start") -Json | Out-Null
    $stNow = Wait-EditorState -Target "playing" -TimeoutSec $PlayTimeoutSec
    $justStarted = $true
  }
  $report.play_session = [string]$stNow.play_session
  Write-Host "[E2E] Playing session=$($report.play_session)"

  if ($justStarted) {
    Start-Sleep -Milliseconds 3500
  }
  $probeLoaded = $false
  for ($attempt = 1; $attempt -le 8; $attempt++) {
    $probeOffset = Get-LogLength $script:LogFilePath
    Invoke-EditorCli -CliArgs @("exec", "--platform", "client", "--file", $probePath) -Json -AllowFail | Out-Null
    $probeDeadline = (Get-Date).AddMilliseconds(2500)
    while ((Get-Date) -lt $probeDeadline) {
      $chunk = Read-LogSince -Path $script:LogFilePath -Offset $probeOffset
      if ($chunk -match '\[E2E_PROBE\]\s+ready=true') {
        $probeLoaded = $true
        break
      }
      Start-Sleep -Milliseconds 120
    }
    if ($probeLoaded) { break }
    Start-Sleep -Milliseconds 800
  }
  if (-not $probeLoaded) {
    throw "Failed to load client E2E probe ($probePath) after retries"
  }
  $liveOut = Invoke-ClientProbe "_G.__UI_E2E.check_live()"
  $report.live_check = $liveOut
  Write-Host "  $liveOut"
  if ($liveOut -notmatch "ok=true") { $report.all_passed = $false }

  $matrixScenes = @("hud_full", "lb_kill", "lb_respawn", "shop", "shop_paused")
  foreach ($scene in $matrixScenes) {
    if ($SceneList -notcontains $scene) { continue }
    $sceneRatios = $RatioList
    if ($scene -eq "shop_paused") {
      $sceneRatios = @($RatioList[0], $RatioList[$RatioList.Count - 1]) | Select-Object -Unique
    }
    foreach ($ratio in $sceneRatios) {
      Set-ViewRatio -Ratio $ratio | Out-Null
      $probeLine = Invoke-ClientProbe "_G.__UI_E2E.scene('$scene')"
      Start-Sleep -Milliseconds $SettleMs
      $slug = Format-RatioSlug $ratio
      $shot = Capture-ValidShot -FileName "${scene}_${slug}.png"
      $probeOk = ($probeLine -match "ok=true")
      if (-not $shot.valid -or -not $probeOk) { $report.all_passed = $false }
      $entry = [ordered]@{
        scene       = $scene
        ratio       = $ratio
        file        = $shot.file
        path        = $shot.path
        valid       = $shot.valid
        reason_code = $shot.reason_code
        probe_ok    = $probeOk
        probe       = $probeLine
      }
      $report.captures += [pscustomobject]$entry
      Write-Host ("  [{0,-11}] {1,-5} shot={2} probeOk={3}" -f $scene, $ratio, $shot.reason_code, $probeOk)
    }
  }

  if ($SceneList -contains "dynamic_free") {
    Set-ViewRatio -Ratio "4:3" | Out-Null
    Invoke-ClientProbe "_G.__UI_E2E.scene('dynamic_setup')" | Out-Null
    Start-Sleep -Milliseconds $SettleMs
    foreach ($ratio in @("4:3", "16:10", "16:9", "19:9", "20:9", "free")) {
      Set-ViewRatio -Ratio $ratio | Out-Null
      $stLine = Invoke-ClientProbe "_G.__UI_E2E.check_state('dyn_$ratio')"
      $preserved = ($stLine -match "statsExp=true") -and ($stLine -match "gmExp=true") -and ($stLine -match "gmTab=range") -and ($stLine -match "gmAiTarget=60")
      if (-not $preserved) { $report.all_passed = $false }
      $report.dynamic_steps += [pscustomobject]@{ step = "ratio:$ratio"; preserved = $preserved; probe = $stLine; file = $null; valid = $true }
      Write-Host ("  [dynamic   ] {0,-6} preserved={1}" -f $ratio, $preserved)
    }

    if ($hasOrigRect) {
      $origW = $origRect.Right - $origRect.Left
      $origH = $origRect.Bottom - $origRect.Top
      $dragCases = @(
        @{ name = "free_narrow";    w = 1120;   h = 960 },
        @{ name = "free_ultrawide"; w = $origW; h = 620 },
        @{ name = "free_restored";  w = $origW; h = $origH }
      )
      foreach ($dc in $dragCases) {
        [UiE2eWin32]::MoveWindow($topHwnd, $origRect.Left, $origRect.Top, $dc.w, $dc.h, $true) | Out-Null
        Start-Sleep -Milliseconds ($SettleMs + 250)
        $stLine = Invoke-ClientProbe "_G.__UI_E2E.check_state('$($dc.name)')"
        $shot = Capture-ValidShot -FileName "$($dc.name).png"
        $preserved = ($stLine -match "statsExp=true") -and ($stLine -match "gmExp=true") -and ($stLine -match "gmTab=range") -and ($stLine -match "gmAiTarget=60")
        if (-not $preserved -or -not $shot.valid) { $report.all_passed = $false }
        $report.dynamic_steps += [pscustomobject]@{
          step = $dc.name; preserved = $preserved; probe = $stLine; file = $shot.file; path = $shot.path; valid = $shot.valid
        }
        Write-Host ("  [free-drag ] {0,-14} shot={1} preserved={2}" -f $dc.name, $shot.reason_code, $preserved)
      }
    }
  }

  if ($SceneList -contains "arrow_4q") {
    Set-ViewRatio -Ratio "4:3" | Out-Null
    $arrowLine = Invoke-ClientProbe "_G.__UI_E2E.arrow_4q()"
    $arrowOk = ($arrowLine -match "ok=true")
    if (-not $arrowOk) { $report.all_passed = $false }
    $report.arrow_4q = [pscustomobject]@{ ok = $arrowOk; probe = $arrowLine }
    Write-Host "  [arrow_4q  ] ok=$arrowOk $arrowLine"
  }

  Invoke-ClientProbe "_G.__UI_E2E.scene('cleanup')" | Out-Null

  $traceRes = Invoke-EditorCli -CliArgs @("log", "trace", "--play-session", $report.play_session, "--text") -AllowFail
  $sessionLogRes = Invoke-EditorCli -CliArgs @("log", "latest", "--play-session", $report.play_session, "--level", "error") -AllowFail
  $errLines = @()
  if (-not [string]::IsNullOrWhiteSpace($sessionLogRes.Raw)) {
    $errLines = @(($sessionLogRes.Raw -split "`r?`n") | Where-Object { $_ -match "\[error/" })
  }
  $clientErrors = @($errLines | Where-Object { $_ -match "\[error/client\]" })
  $serverErrors = @($errLines | Where-Object { $_ -match "\[error/server\]" })
  if ($clientErrors.Count -gt 0) { $report.all_passed = $false }
  $report.logs = [ordered]@{
    play_session       = $report.play_session
    trace_summary      = $traceRes.Raw
    client_error_count = $clientErrors.Count
    server_error_count = $serverErrors.Count
    client_errors      = $clientErrors
    server_errors      = $serverErrors
  }
  Write-Host ("[E2E] logs session={0} clientErrors={1} serverErrors={2}" -f $report.play_session, $clientErrors.Count, $serverErrors.Count)
}
finally {
  if ($hasOrigRect) {
    $origW = $origRect.Right - $origRect.Left
    $origH = $origRect.Bottom - $origRect.Top
    [UiE2eWin32]::MoveWindow($topHwnd, $origRect.Left, $origRect.Top, $origW, $origH, $true) | Out-Null
  }
  try { Set-ViewRatio -Ratio $origRatio | Out-Null } catch {}
  if (-not $KeepPlaying) {
    try {
      $stEnd = Get-EditorStatus
      if ($stEnd -and $stEnd.in_game_runtime -eq $true) {
        Write-Host "[E2E] Stopping play session and waiting for idle..."
        Invoke-EditorCli -CliArgs @("play", "stop") -Json -AllowFail | Out-Null
        Wait-EditorState -Target "idle" -TimeoutSec $PlayTimeoutSec | Out-Null
      }
    } catch {
      Write-Warning "Failed to cleanly stop play session: $_"
    }
  }
}

$summaryPath = Join-Path $OutDir "summary.json"
$report | ConvertTo-Json -Depth 8 | Set-Content -Encoding UTF8 -Path $summaryPath
Write-Host "[E2E] summary=$summaryPath all_passed=$($report.all_passed)"
if (-not $report.all_passed) { exit 1 }
