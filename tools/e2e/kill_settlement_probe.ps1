param(
  [string]$CliPath = (Join-Path $env:USERPROFILE ".eggitor\cli\editor-cli.exe"),
  [int]$SampleSeconds = 15,
  [int]$WarmupSeconds = 5,
  [switch]$KeepPlaySession
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path $CliPath)) {
  Write-Error "editor-cli.exe not found at $CliPath"
  exit 3
}

$probePath = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) "kill_settlement_probe.lua"
if (-not (Test-Path $probePath)) {
  Write-Error "probe not found: $probePath"
  exit 3
}

$baseArgs = @("--timeout", "30")

function Get-EditorStatus {
  return (& $CliPath @baseArgs status --json) | ConvertFrom-Json
}

function Wait-EditorState {
  param(
    [scriptblock]$Predicate,
    [int]$Attempts = 30,
    [int]$IntervalSeconds = 2
  )
  for ($i = 0; $i -lt $Attempts; $i++) {
    $status = Get-EditorStatus
    if (& $Predicate $status) {
      return $status
    }
    Start-Sleep -Seconds $IntervalSeconds
  }
  return $null
}

$status = Get-EditorStatus
if (-not $status.running) {
  Write-Error "Editor instance is not running."
  exit 3
}

$startedPlay = $false
if ($status.in_game_runtime -ne $true) {
  Write-Output "PROBE_STAGE=start_play"
  & $CliPath @baseArgs play start --json | Out-Null
  $startedPlay = $true
  $ready = Wait-EditorState { param($s) $s.in_game_runtime -eq $true }
  if ($null -eq $ready) {
    Write-Error "Play session did not reach in_game_runtime."
    exit 1
  }
}

Start-Sleep -Seconds $WarmupSeconds

$failed = $false
try {
  foreach ($platform in @("server", "client")) {
    $arm = (& $CliPath @baseArgs exec --platform $platform --file $probePath --json) | ConvertFrom-Json
    if (-not $arm.success) {
      Write-Error ("Probe arm failed on " + $platform + ": " + ($arm | ConvertTo-Json -Compress))
      $failed = $true
      break
    }
    Write-Output ("=== " + $platform.ToUpper() + " ARMED ===")
  }

  if (-not $failed) {
    Start-Sleep -Seconds $SampleSeconds
    foreach ($platform in @("server", "client")) {
      $res = (& $CliPath @baseArgs exec --platform $platform --file $probePath --json) | ConvertFrom-Json
      if (-not $res.success) {
        Write-Error ("Probe report failed on " + $platform + ": " + ($res | ConvertTo-Json -Compress))
        $failed = $true
        continue
      }
      Write-Output ("=== " + $platform.ToUpper() + " REPORT ===")
      Write-Output ([string]$res.result)
    }
  }
} finally {
  if ($startedPlay -and -not $KeepPlaySession) {
    Write-Output "PROBE_STAGE=stop_play"
    & $CliPath @baseArgs play stop --json | Out-Null
    $restored = Wait-EditorState {
      param($s) $s.edit_mode -eq $true -and $s.in_game_runtime -eq $false -and $s.editor_state -eq "idle"
    }
    if ($null -eq $restored) {
      Write-Error "Editor did not return to idle edit mode after play stop."
      $failed = $true
    }
  }
}

if ($failed) { exit 1 }
exit 0
