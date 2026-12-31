local VisualAssets = {}

VisualAssets.CLIENT_VIEW_DISTANCE = 60.0
VisualAssets.BLADE_BASE_RENDER_LENGTH = 7.0
VisualAssets.BLADE_RENDER_THICKNESS = 0.25
VisualAssets.BLADE_RENDER_HEIGHT = 0.35
VisualAssets.BLADE_ROTATION_OFFSET = {
  x = math.pi / 2,
  y = 0.0,
  z = math.pi / 2,
}
VisualAssets.BLADE_RENDER_MESH_ID = "official://mesh/57363"
VisualAssets.BLADE_RENDER_SKIN_ID = "official://skin/57363_0"
VisualAssets.PROTECTED_BLADE = {
  THICKNESS_SCALE = 0.55,
  PULSE_WINDOW_SEC = 0.8,
  PULSE_NORMAL_THICKNESS_SCALE = 0.85,
  PULSE_HALF_PERIOD_SEC = 0.10,
}

VisualAssets.KILL_STREAK_BADGE = {
  offsetY = 3.15,
  width = 300,
  height = 56,
  fontSize = 28,
  textColor = { r = 255, g = 255, b = 255, a = 255 },
  outlineColor = { r = 16, g = 18, b = 24, a = 255 },
  outlineWidth = 2,
}

VisualAssets.RED_NAME_BADGE = {
  offsetY = 3.0,
  width = 320,
  height = 64,
  fontSize = 36,
  textColor = { r = 230, g = 32, b = 32, a = 255 },
  outlineColor = { r = 20, g = 10, b = 12, a = 255 },
  outlineWidth = 2,
}

VisualAssets.KILL_CALLOUT = {
  offsetY = 3.90,
  redNameOffsetY = 3.55,
  width = 480,
  height = 112,
  duration = 3.0,
  popInDuration = 0.16,
  popInStartScale = 0.72,
  popInPeakScale = 1.18,
  singleKillText = "击杀！",
  singleKillFontSize = 56,
  textColor = { r = 255, g = 42, b = 42, a = 255 },
  outlineColor = { r = 24, g = 8, b = 10, a = 255 },
  outlineWidth = 3,
}

VisualAssets.DAMAGED_BAR = {
  offsetY = 2.72,
  width = 120,
  height = 14,
  borderWidth = 2,
  image = "official://image/11017",
  bgColor = { r = 20, g = 45, b = 82, a = 255 },
  fillColor = { r = 255, g = 73, b = 92, a = 255 },
  nearDistance = 15.0,
  maxCount = 6,
  holdDuration = 3.0,
  fadeDuration = 0.5,
}

VisualAssets.HELD_ITEM_OFFSET_Y = 2.55
VisualAssets.HELD_ITEM_SCALE = 0.55
VisualAssets.HELD_ITEM_VISUALS = {
  Snowball = {
    meshId = "official://mesh/40246",
    skinId = "official://skin/40246_0",
    scale = 0.55,
    offsetX = 0.0,
    offsetY = 2.55,
    offsetZ = 0.0,
    r = 135, g = 225, b = 255, glow = true,
  },
  Flashbang = {
    meshId = "official://mesh/400833",
    skinId = "official://skin/400833_0",
    scale = 0.65,
    offsetX = 0.13,
    offsetY = 2.55,
    offsetZ = 0.0,
    r = 255, g = 220, b = 70, glow = true,
  },
  Teleport = {
    meshId = "official://mesh/50729",
    skinId = "official://skin/50729_0",
    scale = 0.10,
    offsetX = 0.0,
    offsetY = 2.65,
    offsetZ = 0.0,
    r = 185, g = 100, b = 255, glow = true,
  },
  Potion = {
    meshId = "official://mesh/55887",
    skinId = "official://skin/55887_0",
    scale = 0.10,
    offsetX = 0.0,
    offsetY = 2.25,
    offsetZ = 0.0,
    r = 90, g = 235, b = 130, glow = false,
  },
  SpeedBoost = {
    meshId = "official://mesh/59482",
    skinId = "official://skin/59482_0",
    scale = 0.12,
    offsetX = 0.0,
    offsetY = 2.85,
    offsetZ = 0.0,
    rotationOffset = { x = -math.pi / 2, y = 0.0, z = 0.0 },
    r = 64, g = 255, b = 176, glow = true,
  },
  InvulnerableShield = {
    meshId = "official://mesh/57362",
    skinId = "official://skin/57362_0",
    scale = 0.38,
    offsetX = 0.0,
    offsetY = 2.35,
    offsetZ = 0.0,
    r = 255, g = 215, b = 65, glow = true,
  },
}

VisualAssets.FX_ASSETS = {
  blade_expand = {
    waveEffectId = "official://effect/2032",
    trailEffectId = "official://effect/1986",
    sparkEffectId = "official://effect/2073",
    audioId = "official://audio/10757",
    duration = 1.2,
    trailDuration = 2.0,
    volume = 92,
    nearDistance = 22.0,
    sparkCooldown = 0.06,
    sparkDuration = 0.5,
    sparkScale = 1.1,
    waveScale = 1.6,
    bladeColor = { r = 255, g = 158, b = 36 },
    trailFollow = { offsetX = 0.0, offsetY = 0.55, offsetZ = 0.0, scale = 1.35, bindType = "POS" },
  },
  blade_defense = {
    ringEffectId = "official://effect/3290",
    crystalEffectId = "official://effect/1228",
    shardEffectId = "official://effect/320",
    audioId = "official://audio/10744",
    clashAudioId = "official://audio/12203",
    duration = 0.9,
    crystalDuration = 2.0,
    shardDuration = 0.8,
    volume = 95,
    nearDistance = 22.0,
    ringScale = 1.2,
    shardScale = 1.0,
    clashCooldown = 0.08,
    bladeColor = { r = 85, g = 206, b = 255 },
    crystalFollow = { offsetX = 0.0, offsetY = 0.55, offsetZ = 0.0, scale = 1.15, bindType = "POS" },
  },
  ice_break = {
    effectId = "official://effect/320",
    audioId = "official://audio/4876",
    duration = 1.0,
    volume = 90,
  },
  blade_clash = {
    effectId = "official://effect/3966",
    audioId = "official://audio/4880",
    duration = 0.7,
    volume = 75,
    pitchSteps = { 1.0, 0.94, 0.88, 0.97, 0.91 },
  },
  player_hit = {
    effectId = "official://effect/3966",
    victimEffectId = "official://effect/5879",
    audioId = "official://audio/12166",
    attackAudioVariants = { "official://audio/12166", "official://audio/4880", "official://audio/12203" },
    victimAudioVariants = { "official://audio/14850", "official://audio/5152" },
    duration = 0.6,
    volume = 85,
    victimVolume = 92,
    ambientVolume = 45,
    attackPitchSteps = { 1.0, 0.95, 0.90, 0.97, 0.92 },
    victimPitchSteps = { 0.86, 0.82, 0.89, 0.84 },
  },
  ice_hit = {
    effectId = "official://effect/320",
    audioId = "official://audio/4876",
    audioVariants = { "official://audio/4876", "official://audio/4880" },
    pitchSteps = { 0.98, 0.92, 0.87, 0.95, 0.89 },
    duration = 0.55,
    volume = 72,
    ambientVolume = 38,
  },
  blade_break = {
    effectId = "official://effect/3000",
    audioId = "official://audio/14850",
    duration = 0.9,
    volume = 90,
  },
  player_kill = {
    effectId = "official://effect/2032",
    mutualKillEffectId = "official://effect/2073",
    audioId = "official://audio/5331",
    duration = 1.0,
    volume = 100,
  },
  red_name_enter = {
    audioId = "official://audio/5793",
    duration = 1.53,
    volume = 100,
  },
  red_name_shutdown = {
    audioId = "official://audio/5150",
    duration = 3.56,
    volume = 100,
  },
  held_item_used = {
    Snowball = {
      effectId = "official://effect/1228",
      audioId = "official://audio/10744",
      duration = 1.0,
      volume = 90,
      follow = { offsetX = 0.0, offsetY = 0.5, offsetZ = 0.0, scale = 1.0, bindType = "POS" },
    },
    Flashbang = {
      effectId = "official://effect/2264",
      audioId = "official://audio/10774",
      duration = 1.0,
      volume = 95,
      follow = { offsetX = 0.0, offsetY = 0.5, offsetZ = 0.0, scale = 1.0, bindType = "POS" },
    },
    Teleport = {
      departEffectId = "official://effect/2421",
      arriveEffectId = "official://effect/4191",
      audioId = "official://audio/14828",
      duration = 0.9,
      volume = 90,
      arriveFollow = { offsetX = 0.0, offsetY = 0.5, offsetZ = 0.0, scale = 1.0, bindType = "POS" },
    },
    Potion = {
      effectId = "official://effect/3292",
      audioId = "official://audio/14855",
      duration = 1.0,
      volume = 90,
      follow = { offsetX = 0.0, offsetY = 0.5, offsetZ = 0.0, scale = 1.0, bindType = "POS" },
    },
    SpeedBoost = {
      effectId = "official://effect/2423",
      trailEffectId = "official://effect/1986",
      audioId = "official://audio/10757",
      duration = 1.0,
      volume = 92,
      follow = { offsetX = 0.0, offsetY = 0.5, offsetZ = 0.0, scale = 1.0, bindType = "POS" },
      trailFollow = { offsetX = 0.0, offsetY = 0.5, offsetZ = 0.0, scale = 1.0, bindType = "POS" },
    },
    InvulnerableShield = {
      effectId = "official://effect/3290",
      audioId = "official://audio/14847",
      duration = 1.2,
      volume = 95,
      follow = { offsetX = 0.0, offsetY = 0.55, offsetZ = 0.0, scale = 1.15, bindType = "POS" },
    },
  },
}

VisualAssets.FX_LIMITS = {
  VIEW_DISTANCE = VisualAssets.CLIENT_VIEW_DISTANCE,
  CLASH_EFFECT_POOL_MAX = 16,
  CLASH_EFFECT_MAX_PER_FRAME = 2,
  CLASH_EFFECT_COOLDOWN = 0.10,
  CLASH_SOUND_POOL_MAX = 4,
  CLASH_SOUND_MIN_INTERVAL = 0.08,
  GENERAL_EFFECT_POOL_MAX = 12,
  GENERAL_SOUND_POOL_MAX = 6,
  NEARBY_THREAT_DISTANCE = 18.0,
  LOCAL_EFFECT_POOL_MAX = 8,
  LOCAL_SOUND_POOL_MAX = 4,
  LOCAL_EFFECT_MAX_PER_FRAME = 6,
  PLAYER_HIT_EFFECT_COOLDOWN = 0.04,
  ICE_HIT_EFFECT_COOLDOWN = 0.06,
  ICE_HIT_SOUND_MIN_INTERVAL = 0.06,
  AMBIENT_HIT_SOUND_MIN_INTERVAL = 0.10,
}

VisualAssets.FX_IMPORTANCE = {
  AMBIENT = 1,
  NEARBY = 2,
  SELF = 3,
}

VisualAssets.MULTI_KILL = {
  TIERS = {
    { bannerText = "双" .. "杀！", fontSize = 60, audio = { primaryAudioId = "official://audio/7531" }, cameraShakeMultiplier = 1.05 },
    { bannerText = "三杀！", fontSize = 64, audio = { primaryAudioId = "official://audio/7532" }, cameraShakeMultiplier = 1.10 },
    { bannerText = "四杀！", fontSize = 68, audio = { primaryAudioId = "official://audio/7533" }, cameraShakeMultiplier = 1.15 },
    { bannerText = "五杀！", fontSize = 74, audio = { primaryAudioId = "official://audio/7533", secondaryAudioId = "official://audio/5793" }, cameraShakeMultiplier = 1.15 },
  },
}

VisualAssets.ANNOUNCER = {
  gapSec = 0.10,
  releaseSec = 0.06,
  watchdogPadSec = 0.50,
  dedupWindowSec = 1.5,
  -- 固定资产规则（模块加载期读取，不支持运行期热切换）：仅对本地 5+ 杀与红名降临共用的 5793 去重
  dedupAudioId = "official://audio/5793",
  dedupMinMultiKillCount = 5,
  ttlSec = {
    multi_kill = 3.2,
    red_name_enter = 2.5,
    red_name_shutdown = 3.0,
  },
  -- 仲裁不变式：仅全房事件可抢占或跳过 gapSec，全房作用域始终高于本地多杀，默认对齐 HUD 110 > 100 > 50
  priority = {
    red_name_shutdown = 110,
    red_name_enter = 100,
    multi_kill = 50,
  },
}

-- 播报音频实测时长（秒）：由真实引擎 Ended 事件多次采样得出，取观测上界加余量，
-- 作为队列"自然完成时刻"的判据；watchdog 只能在此之后介入，避免截断仍在播放的播报。
VisualAssets.ANNOUNCER_AUDIO_DURATION = {
  ["official://audio/7531"] = 2.92,
  ["official://audio/7532"] = 3.04,
  ["official://audio/7533"] = 3.07,
  ["official://audio/5793"] = 1.53, -- 实测 1.5010~1.5022
  ["official://audio/5150"] = 3.56, -- 实测 3.5145~3.5365
}

function VisualAssets.resolve_kill_callout(multiKillCount)
  local cfg = VisualAssets.KILL_CALLOUT
  local numericCount = math.floor(tonumber(multiKillCount) or 0)
  if numericCount >= 2 then
    local tier = VisualAssets.MULTI_KILL.TIERS[math.min(4, numericCount - 1)]
    return {
      text = numericCount > 5 and (tostring(numericCount) .. "连杀！") or tier.bannerText,
      fontSize = tier.fontSize,
      duration = cfg.duration,
    }
  end
  return {
    text = cfg.singleKillText,
    fontSize = cfg.singleKillFontSize,
    duration = cfg.duration,
  }
end

VisualAssets.COMBAT_JUICE = {
  HIT_FLASH_DURATION = 0.09,
  HIT_FLASH_COOLDOWN = 0.18,
  ICE_SQUASH_DURATION = 0.18,
  ICE_SQUASH_COMPRESS_END = 0.05,
  ICE_SQUASH_OVERSHOOT_END = 0.12,
  ICE_SQUASH_MIN_Y = 0.72,
  ICE_SQUASH_MAX_XZ = 1.18,
  ICE_SQUASH_OVERSHOOT_Y = 1.09,
  ICE_SQUASH_OVERSHOOT_XZ = 0.95,
  HITSTOP_DURATION = 0.045,
  HITSTOP_COOLDOWN = 0.25,
  HEAVY_HIT_DAMAGE_THRESHOLD = 60,
  HEAVY_HIT_HP_RATIO = 0.25,
  TRAUMA_DECAY_PER_SEC = 1.6,
  TRAUMA_MIN_SHAKE = 0.04,
  TRAUMA_RETRIGGER_INTERVAL = 0.06,
  TRAUMA_MAX_AMPLITUDE = 1.2,
  TRAUMA_SHAKE_DURATION = 0.14,
  TRAUMA_GAIN = {
    player_kill = 0.65,
    blade_break = 0.35,
    player_hit_victim_base = 0.30,
    player_hit_victim_heavy = 0.48,
    player_hit_attacker = 0.14,
    player_hit_attacker_heavy = 0.24,
    ice_break = 0.24,
    ice_hit = 0.08,
    blade_clash = 0.10,
  },
  VIGNETTE_BASE_ALPHA = 0.42,
  VIGNETTE_MAX_ALPHA = 0.78,
  VIGNETTE_DECAY_PER_SEC = 1.8,
  GHOST_BAR_HOLD_SECONDS = 0.28,
  GHOST_BAR_CATCHUP_SPEED = 55.0,
  FCT_POOL_SIZE = 10,
  FCT_LIFETIME = 0.75,
  FCT_RISE_PIXELS = 76.0,
  FCT_TARGET_HEAD_OFFSET_Y_METERS = 1.8, -- 命中的受击目标世界坐标到头部锚点的向上偏移。
}

VisualAssets.LOOT_DROP_HOVER = {
  BOB_AMPLITUDE = 0.35,
  BOB_SPEED = 3.0,
  SPIN_RAD_PER_SEC = math.rad(90),
}

local TWO_PI = math.pi * 2.0

function VisualAssets.loot_drop_hover_phase(key)
  local s = tostring(key or "")
  local h = 0
  for i = 1, #s do
    h = (h * 31 + string.byte(s, i)) % 1000003
  end
  return ((h * 0.6180339887) % 1.0) * TWO_PI
end

function VisualAssets.loot_drop_hover_pose(groundY, t, phase)
  local cfg = VisualAssets.LOOT_DROP_HOVER
  local p = phase or 0.0
  local y = (groundY or 0.0) + cfg.BOB_AMPLITUDE * (0.5 - 0.5 * math.cos(t * cfg.BOB_SPEED + p))
  local yaw = (t * cfg.SPIN_RAD_PER_SEC + p) % TWO_PI
  return y, yaw
end

return VisualAssets
