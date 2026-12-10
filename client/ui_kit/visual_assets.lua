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

VisualAssets.RED_NAME_BADGE = {
  offsetY = 3.0,
  width = 320,
  height = 64,
  fontSize = 36,
  textColor = { r = 230, g = 32, b = 32, a = 255 },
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
}

function VisualAssets.held_item_visual_spec_into(out, itemId, x, y, z)
  local cfg = itemId and itemId ~= "" and VisualAssets.HELD_ITEM_VISUALS[itemId]
  if not cfg then
    return nil
  end
  out.itemId = itemId
  out.meshId = cfg.meshId
  out.skinId = cfg.skinId
  out.x = (x or 0.0) + (cfg.offsetX or 0.0)
  out.y = (y or 0.0) + (cfg.offsetY or VisualAssets.HELD_ITEM_OFFSET_Y)
  out.z = (z or 0.0) + (cfg.offsetZ or 0.0)
  out.scale = cfg.scale or VisualAssets.HELD_ITEM_SCALE
  local c = out.color
  if not c then
    c = { r = cfg.r, g = cfg.g, b = cfg.b }
    out.color = c
  else
    c.r, c.g, c.b = cfg.r, cfg.g, cfg.b
  end
  out.glow = cfg.glow == true
  return out
end

function VisualAssets.held_item_visual_spec(itemId, x, y, z)
  local cfg = itemId and itemId ~= "" and VisualAssets.HELD_ITEM_VISUALS[itemId]
  if not cfg then
    return nil
  end
  return {
    itemId = itemId,
    meshId = cfg.meshId,
    skinId = cfg.skinId,
    x = (x or 0.0) + (cfg.offsetX or 0.0),
    y = (y or 0.0) + (cfg.offsetY or VisualAssets.HELD_ITEM_OFFSET_Y),
    z = (z or 0.0) + (cfg.offsetZ or 0.0),
    scale = cfg.scale or VisualAssets.HELD_ITEM_SCALE,
    color = { r = cfg.r, g = cfg.g, b = cfg.b },
    glow = cfg.glow == true,
  }
end

VisualAssets.FX_ASSETS = {
  ice_break = {
    effectId = "official://effect/320",
    audioId = "official://audio/4876",
    duration = 1.0,
    volume = 90,
  },
  blade_clash = {
    effectId = "official://effect/2276",
    audioId = "official://audio/4880",
    duration = 0.7,
    volume = 75,
    pitchSteps = { 1.0, 0.94, 0.88, 0.97, 0.91 },
  },
  player_hit = {
    effectId = "official://effect/2276",
    victimEffectId = "official://effect/2311",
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
    effectId = "official://effect/2311",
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
    duration = 1.8,
    volume = 100,
  },
  red_name_shutdown = {
    audioId = "official://audio/5150",
    duration = 1.8,
    volume = 100,
    collisionDelaySec = 0.2,
  },
  held_item_used = {
    Snowball = {
      effectId = "official://effect/1228",
      audioId = "official://audio/10744",
      duration = 1.0,
      volume = 90,
    },
    Flashbang = {
      effectId = "official://effect/2264",
      audioId = "official://audio/10774",
      duration = 1.0,
      volume = 95,
    },
    Teleport = {
      departEffectId = "official://effect/2421",
      arriveEffectId = "official://effect/4191",
      audioId = "official://audio/14828",
      duration = 0.9,
      volume = 90,
    },
    Potion = {
      effectId = "official://effect/3292",
      audioId = "official://audio/14855",
      duration = 1.0,
      volume = 90,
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
  DISPLAY_DURATION = 1.4,
  POP_IN_DURATION = 0.16,
  POP_IN_START_SCALE = 0.65,
  TIERS = {
    { englishText = "DOUBLE KILL!", bannerText = "双" .. "杀！", fontSize = 44, color = { r = 110, g = 220, b = 255, a = 255 }, audio = { primaryAudioId = "official://audio/7531" }, cameraShakeMultiplier = 1.05 },
    { englishText = "TRIPLE KILL!", bannerText = "三杀！", fontSize = 52, color = { r = 255, g = 215, b = 72, a = 255 }, audio = { primaryAudioId = "official://audio/7532" }, cameraShakeMultiplier = 1.10 },
    { englishText = "QUADRA KILL!", bannerText = "四杀！", fontSize = 60, color = { r = 255, g = 145, b = 55, a = 255 }, audio = { primaryAudioId = "official://audio/7533" }, cameraShakeMultiplier = 1.15 },
    { englishText = "PENTA KILL!", bannerText = "五杀！", fontSize = 70, color = { r = 255, g = 72, b = 92, a = 255 }, audio = { primaryAudioId = "official://audio/7533", secondaryAudioId = "official://audio/5793" }, cameraShakeMultiplier = 1.15 },
  },
}

function VisualAssets.resolve_multi_kill_presentation(count)
  local numericCount = math.floor(tonumber(count) or 0)
  if numericCount < 2 then
    return nil
  end
  local tier = VisualAssets.MULTI_KILL.TIERS[math.min(4, numericCount - 1)]
  return {
    englishText = numericCount > 5 and (tostring(numericCount) .. " KILL!") or tier.englishText,
    bannerText = numericCount > 5 and (tostring(numericCount) .. "连杀！") or tier.bannerText,
    fontSize = tier.fontSize,
    color = tier.color,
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
  HEAVY_HIT_DAMAGE_THRESHOLD = 25,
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
}

-- 世界掉落悬浮（参考 DOOM 拾取物）：最低点贴地、向上起伏并绕 Y 轴匀速自转；仅客户端本地表现
VisualAssets.LOOT_DROP_HOVER = {
  BOB_AMPLITUDE = 0.35,
  BOB_SPEED = 3.0,
  SPIN_RAD_PER_SEC = math.rad(90),
}

local TWO_PI = math.pi * 2.0

-- 按掉落 key 生成稳定相位，避免满地掉落同步起伏
function VisualAssets.loot_drop_hover_phase(key)
  local s = tostring(key or "")
  local h = 0
  for i = 1, #s do
    h = (h * 31 + string.byte(s, i)) % 1000003
  end
  -- 黄金比例散列：相邻 id（drop_443/444）也能得到明显错开的相位
  return ((h * 0.6180339887) % 1.0) * TWO_PI
end

-- 返回渲染 y 与偏航角（弧度）；groundY 为模型底部（枢轴）应贴住的地面高度
function VisualAssets.loot_drop_hover_pose(groundY, t, phase)
  local cfg = VisualAssets.LOOT_DROP_HOVER
  local p = phase or 0.0
  local y = (groundY or 0.0) + cfg.BOB_AMPLITUDE * (0.5 - 0.5 * math.cos(t * cfg.BOB_SPEED + p))
  local yaw = (t * cfg.SPIN_RAD_PER_SEC + p) % TWO_PI
  return y, yaw
end

return VisualAssets
