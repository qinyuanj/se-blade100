-- 客户端独占渲染、网格、特效、音效与 Combat Juice 表现配置（纯客户端模块，服务端禁止引用）
local VisualAssets = {}

-- 视距与刀阵网格几何校准常量
VisualAssets.CLIENT_VIEW_DISTANCE = 60.0
VisualAssets.BLADE_BASE_RENDER_LENGTH = 7.0
VisualAssets.BLADE_RENDER_THICKNESS = 0.25
VisualAssets.BLADE_RENDER_HEIGHT = 0.35
VisualAssets.BLADE_ROTATION_OFFSET = {
  x = math.pi / 2,
  y = 0.0,
  z = math.pi / 2,
}
-- 编辑器官方资产 ID（拍板 1A/2A/3A/4A/5A）：刀阵“哥特长剑”
VisualAssets.BLADE_RENDER_MESH_ID = "official://mesh/57363"
VisualAssets.BLADE_RENDER_SKIN_ID = "official://skin/57363_0"

-- 头顶持有道具挂件渲染配置（R-035，拍板 4A 具象四池方案）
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

---计算头顶持有道具挂件渲染规格并写入复用表 out（零分配；无持有道具时返回 nil）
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

---计算头顶持有道具挂件渲染规格（无持有道具时返回 nil）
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

-- P0 核心战斗特效与音效配置（拍板 5A 竞技克制型，SoundUnit.Volume 刻度为 0~100）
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
    doubleKillEffectId = "official://effect/2073",
    audioId = "official://audio/5331",
    duration = 1.0,
    volume = 100,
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

-- 百人同屏 VFX/SFX 对象池与限流阈值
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

-- 战斗特效与音效分级重要度（近身优先）
VisualAssets.FX_IMPORTANCE = {
  AMBIENT = 1,
  NEARBY = 2,
  SELF = 3,
}

-- 战斗打击感反馈参数单一真源（纯客户端表现与 HUD 清晰度）
VisualAssets.COMBAT_JUICE = {
  -- 角色瞬态白闪
  HIT_FLASH_DURATION = 0.09,
  HIT_FLASH_COOLDOWN = 0.18,
  -- 冰块纯视觉 Squash & Stretch
  ICE_SQUASH_DURATION = 0.18,
  ICE_SQUASH_COMPRESS_END = 0.05,
  ICE_SQUASH_OVERSHOOT_END = 0.12,
  ICE_SQUASH_MIN_Y = 0.72,
  ICE_SQUASH_MAX_XZ = 1.18,
  ICE_SQUASH_OVERSHOOT_Y = 1.09,
  ICE_SQUASH_OVERSHOOT_XZ = 0.95,
  -- 纯客户端 Local Hitstop（40-50ms）
  HITSTOP_DURATION = 0.045,
  HITSTOP_COOLDOWN = 0.25,
  HEAVY_HIT_DAMAGE_THRESHOLD = 25,
  HEAVY_HIT_HP_RATIO = 0.25,
  -- Trauma 相机震屏（trauma in [0, 1], shake = trauma^2）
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
  -- HUD 清晰度（边缘红晕、Ghost Bar、FCT 池）
  VIGNETTE_BASE_ALPHA = 0.42,
  VIGNETTE_MAX_ALPHA = 0.78,
  VIGNETTE_DECAY_PER_SEC = 1.8,
  GHOST_BAR_HOLD_SECONDS = 0.28,
  GHOST_BAR_CATCHUP_SPEED = 55.0,
  FCT_POOL_SIZE = 10,
  FCT_LIFETIME = 0.75,
  FCT_RISE_PIXELS = 76.0,
}

return VisualAssets
