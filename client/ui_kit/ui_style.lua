local Kernel = require("common.kernel.api")
local Config = Kernel.Config
local Stats = Kernel.Stats
local EuiPrimitives = require("client.ui_kit.eui_primitives")

local UiStyle = {}

local function make_color(r, g, b, a)
  local alpha = a ~= nil and a or 255
  if _G.Color and _G.Color.New then
    return _G.Color.New(r, g, b, alpha)
  end
  return { r = r, g = g, b = b, a = alpha, _euiKind = "Color" }
end

local function make_vec4(top, bottom, left, right)
  if _G.Vector4 and _G.Vector4.New then
    return _G.Vector4.New(top, bottom, left, right)
  end
  return {
    x = top, y = bottom, z = left, w = right,
    top = top, bottom = bottom, left = left, right = right,
    _euiKind = "Vector4",
  }
end

local resolve_api = EuiPrimitives.resolve_api
local to_vec2     = EuiPrimitives.to_vec2
local to_vec4     = EuiPrimitives.to_vec4
local to_color    = EuiPrimitives.to_color

UiStyle.ResolveApi = resolve_api
UiStyle.ToVector2  = to_vec2
UiStyle.ToVector4  = to_vec4
UiStyle.ToColor    = to_color

UiStyle.BLADE_DUR_MIN_FILL_PX = 2
UiStyle.BLADE_DUR_LOW_RATIO = 0.25
UiStyle.HUD_REFORGE_PULSE_PERIOD_SEC = 1.0
UiStyle.HUD_REFORGE_DEPTH = 0.22
UiStyle.HUD_SELF_HEALTH_BREATH_PERIOD_SEC = 1.0
UiStyle.HUD_SELF_HEALTH_BREATH_DEPTH = 0.28
UiStyle.HUD_SELF_HEALTH_FEEDBACK_SEC = 0.9
UiStyle.HUD_SELF_HEALTH_NEW_BLADE_FX_SEC = 0.55

local STYLE = {
  WOOD_OUTER_COLOR      = make_color(198, 210, 227, 255),
  WOOD_MID_COLOR        = make_color(255, 255, 255, 255),
  WOOD_BEVEL_COLOR      = make_color(220, 230, 244, 255),
  PARCHMENT_BG_COLOR    = make_color(248, 251, 255, 255),
  PARCHMENT_INSET_COLOR = make_color(234, 241, 250, 255),
  -- 原型方案 A CSS 微发光/线性渐变在 EUI 中无直接对应属性，统一以高对比纯色叠色、层叠环图与透明度差近似
  BLADE_DUR_EMPTY_COLOR = make_color(42, 53, 66, 255),
  BLADE_DUR_FILL_COLOR  = make_color(246, 196, 49, 255),
  BLADE_DUR_LOW_COLOR   = make_color(255, 154, 60, 255),
  BLADE_DUR_BROKEN_COLOR = make_color(74, 42, 48, 255),
  HUD_PLATE_BG_COLOR    = make_color(255, 255, 255, 255),
  HUD_PLATE_INNER_COLOR = make_color(242, 226, 190, 255),
  MASK_OVERLAY_COLOR    = make_color(18, 11, 6, 184),
  MASK_OVERLAY_OPACITY  = 0.72,
  APPROX_SHADOW_COLOR   = make_color(20, 12, 6, 115),

  BORDER_DARK_COLOR     = make_color(124, 145, 176, 255),
  BORDER_WARM_COLOR     = make_color(148, 170, 200, 255),
  TAB_BG_DEEP_COLOR     = make_color(223, 231, 243, 255),
  TAB_BG_RISE_COLOR     = make_color(255, 255, 255, 255),
  TAB_ACCENT_BAR_COLOR  = make_color(240, 168, 40, 255),

  TXT_INK_COLOR         = make_color(36, 49, 71, 255),
  TXT_MUTED_COLOR       = make_color(91, 108, 133, 255),
  TXT_ON_DARK_COLOR     = make_color(36, 49, 71, 255),
  TXT_ON_ACCENT_COLOR   = make_color(248, 251, 255, 255),
  HP_FILL_COLOR         = make_color(70, 179, 74, 255),
  HUD_HP_FILL_COLOR     = make_color(255, 66, 75, 255),
  HUD_HP_GHOST_COLOR    = make_color(112, 74, 48, 235),
  HP_RING_BG_COLOR      = make_color(38, 50, 66, 255),
  HUD_SELF_HEALTH_BORDER_COLOR = make_color(8, 16, 28, 255),
  HUD_SELF_HEALTH_TRACK_COLOR  = make_color(20, 45, 82, 255),
  HUD_SELF_HEALTH_GREEN_COLOR  = make_color(81, 232, 132, 255),
  HUD_SELF_HEALTH_YELLOW_COLOR = make_color(255, 211, 78, 255),
  HUD_SELF_HEALTH_RED_COLOR    = make_color(255, 73, 92, 255),
  HUD_SELF_HEALTH_GHOST_COLOR  = make_color(244, 252, 255, 240),
  HUD_SELF_HEALTH_TEXT_COLOR   = make_color(244, 252, 255, 255),
  HUD_SELF_HEALTH_COUNTS_BG_COLOR = make_color(18, 55, 90, 200),
  HUD_CENTER_BG_COLOR   = make_color(14, 22, 32, 224),
  HUD_TXT_STRONG_COLOR  = make_color(234, 246, 255, 255),
  HUD_TXT_DIM_COLOR     = make_color(143, 169, 184, 255),
  HUD_SHIELD_OVERLAY_OPACITY = 0.85,
  SHIELD_GOLD_COLOR     = make_color(246, 196, 49, 255),
  PROTECTED_CYAN_COLOR  = make_color(198, 236, 248, 255),
  STUN_AMBER_COLOR      = make_color(240, 138, 36, 255),
  SLOW_ICE_COLOR        = make_color(76, 183, 232, 255),
  SPEED_BOOST_MINT_COLOR = make_color(72, 224, 152, 255),
  REFORGE_CRIMSON_COLOR = make_color(217, 65, 54, 255),
  LEADER_RED_COLOR      = make_color(214, 54, 44, 255),
  CAP_BADGE_COLOR       = make_color(214, 137, 16, 255),
  CAP_GREEN_COLOR       = make_color(46, 139, 87, 255),
  BTN_CTA_GOLD_COLOR    = make_color(240, 168, 40, 255),
  BTN_CTA_GOLD_PRESS    = make_color(201, 131, 20, 255),
  BTN_CTA_BLUE_COLOR    = make_color(61, 136, 214, 255),
  BTN_CTA_BLUE_PRESS    = make_color(41, 102, 168, 255),
  BTN_DISABLED_BG_COLOR = make_color(140, 125, 107, 255),
  BTN_DISABLED_TXT_COLOR= make_color(213, 202, 184, 255),
  ROW_SELF_BG_COLOR     = make_color(38, 84, 138, 255),

  -- #237 竞技主题色板（深海蓝底、青色亮边、雪白文字与深色描边）
  ICE_DEEP_BG_COLOR         = make_color(20, 45, 82, 255),
  ICE_CARD_BG_COLOR         = make_color(20, 45, 82, 232),
  ICE_DEEP_MID_COLOR        = make_color(32, 70, 118, 255),
  ICE_CARD_PRESS_COLOR      = make_color(32, 70, 118, 245),
  ICE_CYAN_BORDER_COLOR     = make_color(85, 206, 255, 255),
  ICE_SNOW_TEXT_COLOR       = make_color(244, 252, 255, 255),
  ICE_OUTLINE_COLOR         = make_color(8, 20, 40, 255),
  ICE_ORANGE_COLOR          = make_color(255, 145, 61, 255),
  ICE_ORANGE_PRESS_COLOR    = make_color(214, 108, 36, 255),
  ICE_GOLD_COLOR            = make_color(255, 211, 78, 255),
  ICE_LIFE_GREEN_COLOR      = make_color(81, 232, 132, 255),
  ICE_DANGER_RED_COLOR      = make_color(255, 73, 92, 255),
  ICE_ROW_ALT_BG_COLOR      = make_color(30, 62, 108, 255),
  ICE_SCRIM_COLOR           = make_color(10, 26, 52, 255),

  LOSS_CARD_BG_COLOR          = make_color(255, 244, 240, 255),
  LOSS_CARD_BORDER_COLOR      = make_color(224, 107, 92, 255),
  CHARM_CARD_BG_COLOR         = make_color(238, 247, 255, 255),
  CHARM_CARD_BORDER_COLOR     = make_color(92, 156, 230, 255),
  CAPPED_CARD_BG_COLOR        = make_color(234, 247, 239, 255),
  CAPPED_CARD_BORDER_COLOR    = make_color(76, 175, 117, 255),
  PAUSE_BANNER_BG_COLOR       = make_color(255, 243, 223, 255),
  BTN_SHOP_SOFT_BG_COLOR      = make_color(220, 235, 251, 255),
  BTN_SHOP_SOFT_PRESS_COLOR   = make_color(189, 218, 247, 255),
  BTN_SHOP_SOFT_BORDER_COLOR  = make_color(90, 154, 224, 255),
  BTN_SHOP_SOFT_TXT_COLOR     = make_color(28, 92, 163, 255),

  RESPAWN_SCRIM_COLOR           = make_color(7, 11, 18, 255),
  RESPAWN_SCRIM_OPACITY         = 0.96,
  RESPAWN_PANEL_BG_COLOR        = make_color(16, 24, 39, 255),
  RESPAWN_PANEL_BORDER_COLOR    = make_color(45, 63, 94, 255),
  RESPAWN_TOP_BG_COLOR          = make_color(24, 35, 54, 255),
  RESPAWN_MID_BG_COLOR          = make_color(19, 29, 46, 255),
  RESPAWN_TXT_PRIMARY_COLOR     = make_color(244, 248, 255, 255),
  RESPAWN_TXT_MUTED_COLOR       = make_color(180, 197, 220, 255),
  RESPAWN_CD_NORMAL_COLOR       = make_color(255, 107, 99, 255),
  RESPAWN_CD_PAUSED_COLOR       = make_color(255, 180, 67, 255),
  RESPAWN_PROGRESS_BG_COLOR     = make_color(37, 52, 77, 255),
  RESPAWN_PROGRESS_PAUSED_COLOR = make_color(245, 158, 11, 255),
  RESPAWN_PAUSE_BORDER_COLOR    = make_color(245, 158, 11, 255),
  RESPAWN_PAUSE_BG_COLOR        = make_color(58, 39, 16, 255),
  RESPAWN_PAUSE_TXT_COLOR       = make_color(255, 229, 184, 255),
  RESPAWN_CANCEL_BG_COLOR       = make_color(31, 102, 184, 255),
  RESPAWN_CANCEL_PRESS_COLOR    = make_color(22, 77, 143, 255),
  RESPAWN_CARD_BORDER_COLOR     = make_color(51, 72, 107, 255),
  RESPAWN_CARD_BG_COLOR         = make_color(29, 42, 64, 255),
  RESPAWN_CHARM_BORDER_COLOR    = make_color(78, 148, 228, 255),
  RESPAWN_CHARM_BG_COLOR        = make_color(22, 45, 76, 255),
  RESPAWN_CAPPED_BORDER_COLOR   = make_color(52, 168, 110, 255),
  RESPAWN_CAPPED_BG_COLOR       = make_color(20, 48, 37, 255),
  RESPAWN_TOTAL_BG_COLOR        = make_color(18, 27, 43, 255),
  RESPAWN_TOTAL_TXT_COLOR       = make_color(255, 209, 102, 255),
  RESPAWN_BUY_OPEN_BG_COLOR     = make_color(24, 56, 94, 255),
  RESPAWN_BUY_OPEN_PRESS_COLOR  = make_color(18, 43, 74, 255),
  RESPAWN_BUY_OPEN_TXT_COLOR    = make_color(157, 209, 255, 255),
  RESPAWN_BUY_CAPPED_BG_COLOR   = make_color(20, 53, 40, 255),
  RESPAWN_BUY_CAPPED_TXT_COLOR  = make_color(110, 231, 168, 255),
  RESPAWN_LOSS_BORDER_COLOR     = make_color(224, 90, 82, 255),
  RESPAWN_LOSS_BG_COLOR         = make_color(56, 27, 30, 255),
  RESPAWN_LOSS_TITLE_COLOR      = make_color(255, 138, 128, 255),
  RESPAWN_LOSS_BODY_COLOR       = make_color(245, 215, 213, 255),
  RESPAWN_CTA_BLUE_BG_COLOR     = make_color(29, 98, 181, 255),
  RESPAWN_CTA_BLUE_PRESS_COLOR  = make_color(21, 74, 138, 255),
  RESPAWN_CTA_BLUE_TXT_COLOR    = make_color(255, 255, 255, 255),
  RESPAWN_CTA_BLUE_SUB_COLOR    = make_color(232, 243, 255, 255),
  RESPAWN_CTA_GOLD_BG_COLOR     = make_color(245, 176, 39, 255),
  RESPAWN_CTA_GOLD_PRESS_COLOR  = make_color(201, 131, 20, 255),
  RESPAWN_CTA_GOLD_TXT_COLOR    = make_color(28, 20, 6, 255),
  RESPAWN_CTA_GOLD_SUB_COLOR    = make_color(38, 27, 8, 255),
  RESPAWN_CTA_DISABLED_BG_COLOR = make_color(58, 69, 86, 255),

  FONT_HERO             = 52,
  FONT_TITLE            = 38,
  FONT_HUD_NUM          = 32,
  FONT_SUBTITLE         = 30,
  FONT_BODY             = EuiPrimitives.DEFAULT_FONT_BODY,
  FONT_BADGE            = 22,
  FONT_MICRO            = EuiPrimitives.DEFAULT_FONT_MICRO,

  SPACE_XS              = 4,
  SPACE_SM              = 8,
  SPACE_MD              = 14,
  SPACE_PANEL_PAD       = 18,
  WOOD_FRAME_THICK      = 4,
  SA_PANEL              = make_vec4(4, 4, 4, 4),
  SA_CARD               = make_vec4(16, 16, 16, 16),
  SA_BTN                = make_vec4(36, 36, 36, 36),
  SA_MODAL              = make_vec4(60, 60, 60, 60),
  PANEL_RADIUS          = 14,
  SLOT_RADIUS           = 8,
  PILL_RADIUS           = 12,

  ASSET_SOLID           = "official://image/11017",
  ASSET_MASK            = "official://image/14588",
  ASSET_SLOT_WOOD_BG    = "official://image/11089",
  ASSET_SLOT_WOOD_BDR   = "official://image/11094",
  ASSET_MODAL_LIGHT     = "official://image/31003",
  ASSET_MODAL_CONFIRM   = "official://image/16347",
  ASSET_BTN_GOLD        = "official://image/10066",
  ASSET_BTN_BLUE        = "official://image/10067",
  ASSET_BTN_CLOSE       = "official://image/17014",
  ASSET_PROGRESS_FILL   = "official://image/30005",
  ASSET_PROGRESS_BG     = "official://image/30006",
  ASSET_RING_FILL       = "official://image/30011",
  ASSET_ARROW           = "official://image/21553",
  ASSET_CIRCLE          = "official://image/11018",
  ASSET_GOLD_BEAN       = "official://image/15055",
  ASSET_GALLERY_COIN    = "official://image/15056",
  ASSET_CROWN           = "official://image/11000",
  ASSET_TROPHY          = "official://image/11005",
  ASSET_SHOP            = "official://image/11060",
  ASSET_LOCK            = "official://image/30031",
  ASSET_WARN_PANEL      = "official://image/15930",

  AUDIO_TAB             = "official://audio/12203",
  AUDIO_OPEN            = "official://audio/12201",
  AUDIO_CLOSE           = "official://audio/12202",
  AUDIO_CONFIRM         = "official://audio/12166",
  AUDIO_CANCEL          = "official://audio/5152",
  EFFECT_GAIN           = 18,
  EFFECT_LEADER_LOOP    = 2,
  EFFECT_WARN_LOOP      = 4,
}

UiStyle.STYLE = STYLE

UiStyle.ASSET = {
  WHITE_PIXEL = STYLE.ASSET_SOLID,
}

UiStyle.COLOR = {
  HP_FLASH_DAMAGE  = { 235, 64, 54, 255 },
  HP_FLASH_HEAL    = { 62, 208, 108, 255 },
  HIT_VIGNETTE     = { 220, 32, 32, 255 },
  FCT_ATTACK       = { 255, 238, 120, 255 },
  FCT_ATTACK_HEAVY = { 255, 168, 48, 255 },
  FCT_VICTIM       = { 255, 86, 86, 255 },
  FCT_ICE          = { 130, 225, 255, 255 },
  FCT_HEAL         = { 100, 245, 145, 255 },
  FCT_KILL         = { 255, 215, 72, 255 },
  FCT_BREAK        = { 255, 145, 64, 255 },
}

UiStyle.HELD_ITEM_META = {
  Snowball = {
    key   = "Snowball",
    label = "冰雪球",
    icon  = "official://image/14058",
    desc  = "30m 内敌人减速 10s",
    color = STYLE.SLOW_ICE_COLOR,
  },
  Flashbang = {
    key   = "Flashbang",
    label = "震撼弹",
    icon  = "official://image/15569",
    desc  = "30m 内敌人眩晕 3s",
    color = STYLE.STUN_AMBER_COLOR,
  },
  Teleport = {
    key   = "Teleport",
    label = "传送符",
    icon  = "official://image/14954",
    desc  = "向前方瞬移 10m",
    color = STYLE.BTN_CTA_BLUE_COLOR,
  },
  Potion = {
    key   = "Potion",
    label = "恢复药",
    icon  = "official://image/15580",
    desc  = "生命与刀阵回满",
    color = STYLE.HP_FILL_COLOR,
  },
  SpeedBoost = {
    key   = "SpeedBoost",
    label = "加速符",
    icon  = "official://image/14100",
    desc  = "移速 ×2 持续 10s",
    color = STYLE.SPEED_BOOST_MINT_COLOR,
  },
  InvulnerableShield = {
    key   = "InvulnerableShield",
    label = "无敌盾",
    icon  = "official://image/14076",
    desc  = "自身无敌 10s",
    color = STYLE.SHIELD_GOLD_COLOR,
  },
}

UiStyle.UPGRADE_LABELS = {
  blade_level  = "刀攻耐久+10",
  blade_count  = "刀数+1",
  blade_speed  = "转速+15°/s",
  blade_length = "刀长+0.5m",
  walk_speed   = "移速+10%",
  max_health   = "生命上限+100",
}

UiStyle.HELD_ITEM_LABELS = {
  Snowball           = "冰雪球",
  Flashbang          = "震撼弹",
  Teleport           = "传送符",
  Potion             = "恢复药",
  SpeedBoost         = "加速符",
  InvulnerableShield = "无敌盾",
}

UiStyle.HELD_CAST_TIPS = {
  Snowball           = "释放冰雪球：30m 内敌人减速",
  Flashbang          = "释放震撼弹：30m 内敌人眩晕",
  Teleport           = "使用传送符：向前方瞬移",
  Potion             = "使用恢复药：生命与刀阵已回满",
  SpeedBoost         = "使用加速符：移速 ×2 持续 10s",
  InvulnerableShield = "使用无敌盾：自身无敌 10s",
}

UiStyle.CONTROL_TIPS = {
  stun = "被震撼弹眩晕",
  slow = "被冰雪球减速",
}

local UPGRADE_ID_BY_TYPE = {
  [Config.UPGRADE_TYPE.BLADE_LEVEL] = "blade_level",
  [Config.UPGRADE_TYPE.BLADE_COUNT] = "blade_count",
  [Config.UPGRADE_TYPE.BLADE_SPEED] = "blade_speed",
  [Config.UPGRADE_TYPE.BLADE_LENGTH] = "blade_length",
  [Config.UPGRADE_TYPE.WALK_SPEED] = "walk_speed",
  [Config.UPGRADE_TYPE.MAX_HEALTH] = "max_health",
}
UiStyle.UPGRADE_ID_BY_TYPE = UPGRADE_ID_BY_TYPE

UiStyle.STAT_META = {
  {
    key        = "lv",
    capKey     = "bladeLevel",
    permKey    = "lv",
    goodsId    = Config.GOODS_ID.PERM_LV,
    label      = "刀攻",
    shortLabel = "刀攻",
    icon       = "official://image/14003",
    maxLabel   = string.format("%d", EuiPrimitives.to_round_int(Stats.blade_max_dur(Config.MAX_LEVEL))),
  },
  {
    key        = "cnt",
    capKey     = "bladeCount",
    permKey    = "cnt",
    goodsId    = Config.GOODS_ID.PERM_CNT,
    label      = "刀数上限",
    shortLabel = "刀数",
    icon       = "official://image/15156",
    maxLabel   = string.format("%d把", Config.MAX_BLADE_COUNT),
  },
  {
    key        = "spd",
    capKey     = "bladeSpeed",
    permKey    = "spd",
    goodsId    = Config.GOODS_ID.PERM_SPD,
    label      = "转速",
    shortLabel = "转速",
    icon       = "official://image/14225",
    maxLabel   = string.format("%d°/s", Config.MAX_BLADE_SPEED_DEG),
  },
  {
    key        = "len",
    capKey     = "bladeLength",
    permKey    = "len",
    goodsId    = Config.GOODS_ID.PERM_LEN,
    label      = "刀长",
    shortLabel = "刀长",
    icon       = "official://image/14048",
    maxLabel   = string.format("%.1fm", Config.MAX_BLADE_LENGTH),
  },
  {
    key        = "move",
    capKey     = "walkSpeed",
    permKey    = "move",
    goodsId    = Config.GOODS_ID.PERM_MOVE,
    label      = "移速",
    shortLabel = "移速",
    icon       = "official://image/14050",
    maxLabel   = string.format("Lv.%d", Config.BASE_LEVEL + Config.MAX_MOVE_STEPS),
  },
  {
    key        = "hp",
    capKey     = "maxHealth",
    permKey    = "hp",
    goodsId    = Config.GOODS_ID.PERM_HP,
    label      = "生命上限",
    shortLabel = "血量",
    icon       = "official://image/14141",
    maxLabel   = string.format("%dHP", Config.MAX_HEALTH_CAP),
  },
}

UiStyle.SHOP_ICON_MAP = {
  [Config.GOODS_ID.PERM_LV]       = "official://image/14003",
  [Config.GOODS_ID.PERM_CNT]      = "official://image/15156",
  [Config.GOODS_ID.PERM_SPD]      = "official://image/14225",
  [Config.GOODS_ID.PERM_LEN]      = "official://image/14048",
  [Config.GOODS_ID.PERM_MOVE]     = "official://image/14050",
  [Config.GOODS_ID.PERM_HP]       = "official://image/14141",
  [Config.GOODS_ID.RESPAWN_CHARM] = "official://image/16307",
  [Config.GOODS_ID.COIN_RESPAWN]  = "official://image/15056",
  [Config.GOODS_ID.KEEP_RESPAWN]  = "official://image/15055",
}

UiStyle.CURRENCY_META = {
  gold = { label = "金豆", icon = STYLE.ASSET_GOLD_BEAN },
  gallery = { label = "乐园币", icon = STYLE.ASSET_GALLERY_COIN },
}

UiStyle.CONTROL_META = {
  shield = {
    key   = "shield",
    label = "无敌",
    icon  = "official://image/14076",
    color = STYLE.SHIELD_GOLD_COLOR,
  },
  protected = {
    key   = "protected",
    label = "保护",
    icon  = "official://image/14076",
    color = STYLE.PROTECTED_CYAN_COLOR,
  },
  stun = {
    key   = "stun",
    label = "眩晕",
    icon  = "official://image/14769",
    color = STYLE.STUN_AMBER_COLOR,
  },
  slow = {
    key   = "slow",
    label = "减速",
    icon  = "official://image/14018",
    color = STYLE.SLOW_ICE_COLOR,
  },
  speedBoost = {
    key   = "speedBoost",
    label = "加速",
    icon  = "official://image/14100",
    color = STYLE.SPEED_BOOST_MINT_COLOR,
  },
}

local function bind_signal(signal, fn, conns)
  if signal and signal.Connect then
    local conn = signal:Connect(fn)
    if conns and conn then
      conns[#conns + 1] = conn
    end
    return conn
  end
  return nil
end

function UiStyle.CreateLabel(world, opts, api)
  opts = opts or {}
  local resolved = resolve_api(api)
  local enums = resolved.Enums

  local desc = {
    Parent       = opts.parent,
    Name         = opts.name or "label_text",
    Text         = opts.text ~= nil and tostring(opts.text) or "",
    Position     = to_vec2(resolved, opts.x or 0, opts.y or 0),
    Size         = to_vec2(resolved, opts.w or 120, opts.h or 32),
    FontSize     = opts.fontSize or STYLE.FONT_BODY,
    TextColor    = to_color(resolved, opts.textColor or opts.color or STYLE.TXT_INK_COLOR),
    TouchEnabled = (opts.touchEnabled == true),
  }

  if opts.anchor then
    desc.Anchor = to_vec2(resolved, opts.anchor.x or 0.5, opts.anchor.y or 0.5)
  end
  if opts.visible ~= nil then
    desc.Visible = opts.visible
  end
  if opts.opacity ~= nil then
    desc.Opacity = opts.opacity
  end
  if opts.zOrder ~= nil then
    desc.LocalZOrder = opts.zOrder
  end

  local font = opts.font
  if not font and enums and enums.TextFontType then
    font = enums.TextFontType.YUANTI_BOLD or enums.TextFontType.HKXZYT_W9_GB
  end
  if font ~= nil then
    desc.Font = font
  end

  local hAlign = opts.hAlign
  if hAlign == nil and enums and enums.EUITextHorizontalAlignment then
    hAlign = enums.EUITextHorizontalAlignment.Center
  end
  if hAlign ~= nil then
    desc.TextHorizontalAlignment = hAlign
  end

  local vAlign = opts.vAlign
  if vAlign == nil and enums and enums.EUITextVerticalAlignment then
    vAlign = enums.EUITextVerticalAlignment.Center
  end
  if vAlign ~= nil then
    desc.TextVerticalAlignment = vAlign
  end

  if opts.outlineEnabled then
    desc.OutlineEnabled = true
    desc.OutlineColor = to_color(resolved, opts.outlineColor or STYLE.BORDER_DARK_COLOR)
    desc.OutlineWidth = opts.outlineWidth or 2
    if opts.outlineOpacity ~= nil then
      desc.OutlineOpacity = opts.outlineOpacity
    end
  end
  if opts.shadowEnabled then
    desc.ShadowEnabled = true
    desc.ShadowColor = to_color(resolved, opts.shadowColor or STYLE.APPROX_SHADOW_COLOR)
    if opts.shadowOffset then
      desc.ShadowOffset = to_vec2(resolved, opts.shadowOffset.x or 2, opts.shadowOffset.y or -2)
    end
  end

  return EuiPrimitives.create_unit(world, "EUITextLabel", desc)
end

function UiStyle.CreateColorBtn(world, opts, api)
  opts = opts or {}
  local resolved = resolve_api(api)
  local w = opts.w or 120
  local h = opts.h or 44

  local normalColor   = to_color(resolved, opts.color or STYLE.BTN_CTA_GOLD_COLOR)
  local pressColor    = to_color(resolved, opts.pressColor or opts.color or STYLE.BTN_CTA_GOLD_PRESS)
  local disabledColor = to_color(resolved, opts.disabledColor or STYLE.BTN_DISABLED_BG_COLOR)
  local isDisabled    = (opts.disabled == true)

  local desc = {
    Parent              = opts.parent,
    Name                = opts.name or "btn_color",
    Image               = opts.image or STYLE.ASSET_SOLID,
    Color               = isDisabled and disabledColor or normalColor,
    StretchArea         = to_vec4(resolved, opts.stretchArea or STYLE.SA_PANEL),
    Position            = to_vec2(resolved, opts.x or 0, opts.y or 0),
    Size                = to_vec2(resolved, w, h),
    TouchEnabled        = (opts.touchEnabled ~= false),
    SwallowTouchEnabled = (opts.swallowTouch ~= false),
  }
  if opts.visible ~= nil then
    desc.Visible = opts.visible
  end
  if opts.opacity ~= nil then
    desc.Opacity = opts.opacity
  end
  if opts.zOrder ~= nil then
    desc.LocalZOrder = opts.zOrder
  end

  local root = EuiPrimitives.create_unit(world, "EUIImage", desc)
  local label = nil
  if opts.text ~= nil then
    label = UiStyle.CreateLabel(world, {
      parent       = root,
      name         = opts.labelName or ((opts.name or "btn_color") .. "_label"),
      text         = opts.text,
      x            = w * 0.5,
      y            = h * 0.5,
      w            = w,
      h            = h,
      fontSize     = opts.fontSize or STYLE.FONT_BODY,
      textColor    = opts.textColor or STYLE.TXT_INK_COLOR,
      font         = opts.font,
      hAlign       = opts.hAlign,
      vAlign       = opts.vAlign,
      touchEnabled = false,
      outlineEnabled = opts.outlineEnabled,
      outlineColor   = opts.outlineColor,
      outlineWidth   = opts.outlineWidth,
    }, resolved)
  end

  local conns = {}
  local pressScale = type(opts.pressScale) == "number" and opts.pressScale or nil
  local state = { disabled = isDisabled, normal = normalColor, press = pressColor, dis = disabledColor }

  local function set_press_scale(scaleVal)
    if not pressScale then
      return
    end
    pcall(function()
      local vec3Api = resolved.Vector3
      if vec3Api and vec3Api.New then
        root.Scale = vec3Api.New(scaleVal, scaleVal, 1)
      end
    end)
  end

  bind_signal(root.OnTouchBegan, function()
    if not state.disabled then
      root.Color = state.press
      set_press_scale(pressScale)
    end
  end, conns)
  bind_signal(root.OnTouchEnded, function()
    root.Color = state.disabled and state.dis or state.normal
    set_press_scale(1)
  end, conns)

  if opts.onClick then
    bind_signal(root.OnClicked, function(player)
      if not state.disabled then
        pcall(opts.onClick, player)
      end
    end, conns)
  end

  local handle = {
    root  = root,
    label = label,
    conns = conns,
  }
  function handle.setColor(newNormal, newPress)
    state.normal = to_color(resolved, newNormal or state.normal)
    state.press  = to_color(resolved, newPress or newNormal or state.press)
    if not state.disabled then
      root.Color = state.normal
    end
  end
  function handle.setDisabled(disabled)
    state.disabled = (disabled == true)
    root.Color = state.disabled and state.dis or state.normal
    if state.disabled then
      set_press_scale(1)
    end
  end
  return handle
end

function UiStyle.BindPressScale(node, conns, api, pressScale)
  if not node or type(pressScale) ~= "number" then
    return
  end
  local resolved = resolve_api(api)
  local function applyScale(scaleVal)
    pcall(function()
      local vec3Api = resolved.Vector3
      if vec3Api and vec3Api.New then
        node.Scale = vec3Api.New(scaleVal, scaleVal, 1)
      end
    end)
  end
  bind_signal(node.OnTouchBegan, function()
    if not node.Disabled then
      applyScale(pressScale)
    end
  end, conns)
  bind_signal(node.OnTouchEnded, function()
    applyScale(1)
  end, conns)
end

local function compute_modal_close_geom(w, h, pad, scale, explicitSize)
  local closeSize = explicitSize or math.floor(48 * scale)
  if closeSize < 36 then
    closeSize = 36
  end
  local minSide = math.min(w, h)
  if minSide < closeSize + pad * 1.2 then
    closeSize = math.max(16, math.min(closeSize, math.floor(minSide * 0.45)))
  end
  local closePad = math.min(pad * 0.6, math.max(0, (minSide - closeSize) * 0.5))
  local closeX = w - closeSize * 0.5 - closePad
  local closeY = h - closeSize * 0.5 - closePad
  return closeSize, closePad, closeX, closeY
end

function UiStyle.CreateModalShell(world, opts, api)
  opts = opts or {}
  local resolved = resolve_api(api)
  local sw = opts.sw or 1280
  local sh = opts.sh or 720
  local w  = opts.w or 960
  local h  = opts.h or 680
  local baseName = opts.name or "modal"
  local pad = opts.pad or STYLE.SPACE_PANEL_PAD
  local initScale = opts.scale or (sh / 1080)
  local closeSize, _, closeX, closeY = compute_modal_close_geom(w, h, pad, initScale, opts.closeBtnSize)
  local titleH = opts.titleH or math.max(24, math.floor(40 * initScale))
  local titleY = opts.titleY or (h - pad - math.max(12, math.floor(18 * initScale)))
  local titleW = math.max(1, w - closeSize * 2 - pad * 2)

  -- 根节点使用不透明 EUILayout，将半透明 scrim 与实体 panel 拆为兄弟节点，避免父节点 Opacity 级联透底
  local mask = EuiPrimitives.create_unit(world, "EUILayout", {
    Parent              = opts.parent,
    Name                = opts.maskName or ("mask_" .. baseName),
    Position            = to_vec2(resolved, sw * 0.5, sh * 0.5),
    Size                = to_vec2(resolved, sw, sh),
    Opacity             = 1.0,
    TouchEnabled        = false,
    SwallowTouchEnabled = false,
    LocalZOrder         = opts.zOrder or 50,
    Visible             = (opts.visible ~= false),
  })

  local scrimOpacity = opts.scrimOpacity ~= nil and opts.scrimOpacity or STYLE.MASK_OVERLAY_OPACITY
  local scrimTouch = (opts.scrimTouchEnabled ~= false)
  local scrim = EuiPrimitives.create_unit(world, "EUIImage", {
    Parent              = mask,
    Name                = opts.scrimName or ("scrim_" .. baseName),
    Image               = opts.scrimImage or STYLE.ASSET_MASK,
    Color               = to_color(resolved, opts.scrimColor or STYLE.MASK_OVERLAY_COLOR),
    StretchArea         = to_vec4(resolved, STYLE.SA_PANEL),
    Position            = to_vec2(resolved, sw * 0.5, sh * 0.5),
    Size                = to_vec2(resolved, sw, sh),
    Opacity             = scrimOpacity,
    TouchEnabled        = scrimTouch,
    SwallowTouchEnabled = scrimTouch,
    LocalZOrder         = 0,
  })

  local panelX = opts.panelX or (sw * 0.5)
  local panelY = opts.panelY or (sh * 0.5)
  local panelDesc = {
    Parent              = mask,
    Name                = opts.panelName or ("panel_" .. baseName),
    Image               = opts.modalImage or STYLE.ASSET_MODAL_LIGHT,
    StretchArea         = to_vec4(resolved, opts.stretchArea or STYLE.SA_MODAL),
    Position            = to_vec2(resolved, panelX, panelY),
    Size                = to_vec2(resolved, w, h),
    Opacity             = 1.0,
    TouchEnabled        = true,
    SwallowTouchEnabled = true,
    LocalZOrder         = 1,
  }
  if opts.panelColor ~= nil then
    panelDesc.Color = to_color(resolved, opts.panelColor)
  end
  local panel = EuiPrimitives.create_unit(world, "EUIImage", panelDesc)

  local btnClose = EuiPrimitives.create_unit(world, "EUIButton", {
    Parent       = panel,
    Name         = opts.closeBtnName or ("btn_close_" .. baseName),
    NormalImage  = STYLE.ASSET_BTN_CLOSE,
    PressImage   = STYLE.ASSET_BTN_CLOSE,
    Position     = to_vec2(resolved, closeX, closeY),
    Size         = to_vec2(resolved, closeSize, closeSize),
    TouchEnabled = true,
    LocalZOrder  = 5,
  })
  -- SE EUIButton 切 Disabled 会清空 TouchEnabled 且不自动还原，显式开启并配合 set_disabled 保持
  btnClose.TouchEnabled = true

  local conns = {}
  if opts.onClose then
    bind_signal(btnClose.OnClicked, function(player)
      pcall(opts.onClose, player)
    end, conns)
  end

  local titleLabel = nil
  if opts.title then
    titleLabel = UiStyle.CreateLabel(world, {
      parent       = panel,
      name         = "label_" .. baseName .. "_title",
      text         = opts.title,
      x            = w * 0.5,
      y            = titleY,
      w            = titleW,
      h            = titleH,
      fontSize     = opts.titleFontSize or STYLE.FONT_TITLE,
      textColor    = STYLE.TXT_INK_COLOR,
      touchEnabled = false,
    }, resolved)
  end

  local initTitleFs = math.max(1, math.floor((opts.titleFontSize or STYLE.FONT_TITLE) + 0.5))
  local curSw, curSh, curW, curH, curPad = sw, sh, w, h, pad
  local relayoutCache = {
    mask_pos  = { x = sw * 0.5, y = sh * 0.5 },
    mask_sz   = { w = sw, h = sh },
    scrim_pos = { x = sw * 0.5, y = sh * 0.5 },
    scrim_sz  = { w = sw, h = sh },
    panel_pos = { x = panelX, y = panelY },
    panel_sz  = { w = w, h = h },
    close_pos = { x = closeX, y = closeY },
    close_sz  = { w = closeSize, h = closeSize },
  }
  if titleLabel then
    relayoutCache.title_pos = { x = w * 0.5, y = titleY }
    relayoutCache.title_sz = { w = titleW, h = titleH }
    relayoutCache.title_fs = initTitleFs
  end

  local function relayout(layout, relayoutOpts)
    relayoutOpts = relayoutOpts or {}
    local nSw = relayoutOpts.sw or (layout and layout.sw) or curSw
    local nSh = relayoutOpts.sh or (layout and layout.sh) or curSh
    local nW = relayoutOpts.w or curW
    local nH = relayoutOpts.h or curH
    local nPad = relayoutOpts.pad ~= nil and relayoutOpts.pad or curPad
    local nScale = relayoutOpts.scale or (layout and layout.scale) or (nSh / 1080)
    local nextPanelX = relayoutOpts.panelX or (nSw * 0.5)
    local nextPanelY = relayoutOpts.panelY or (nSh * 0.5)

    curSw, curSh, curW, curH, curPad = nSw, nSh, nW, nH, nPad

    EuiPrimitives.set_rect(relayoutCache, "mask", mask, nSw * 0.5, nSh * 0.5, nSw, nSh, resolved)
    EuiPrimitives.set_rect(relayoutCache, "scrim", scrim, nSw * 0.5, nSh * 0.5, nSw, nSh, resolved)
    EuiPrimitives.set_rect(relayoutCache, "panel", panel, nextPanelX, nextPanelY, nW, nH, resolved)

    local nCloseSize, nClosePad, nCloseX, nCloseY = compute_modal_close_geom(
      nW, nH, nPad, nScale, relayoutOpts.closeBtnSize
    )
    EuiPrimitives.set_rect(relayoutCache, "close", btnClose, nCloseX, nCloseY, nCloseSize, nCloseSize, resolved)

    if titleLabel then
      local nTitleX = nW * 0.5
      local nTitleH = relayoutOpts.titleH or math.max(24, math.floor(40 * nScale))
      local nTitleW = math.max(1, nW - nCloseSize * 2 - nPad * 2)
      local nTitleY = relayoutOpts.titleY or (nH - nPad - math.max(12, math.floor(18 * nScale)))
      EuiPrimitives.relayout_label(
        relayoutCache, "title", titleLabel, nTitleX, nTitleY, nTitleW, nTitleH, relayoutOpts.titleFontSize, resolved
      )
    end

    return {
      sw        = nSw,
      sh        = nSh,
      w         = nW,
      h         = nH,
      pad       = nPad,
      closeSize = nCloseSize,
      closePad  = nClosePad,
      panelX    = nextPanelX,
      panelY    = nextPanelY,
    }
  end

  return {
    mask       = mask,
    scrim      = scrim,
    panel      = panel,
    btnClose   = btnClose,
    titleLabel = titleLabel,
    conns      = conns,
    relayout   = relayout,
  }
end

function UiStyle.CreateWoodSlot(world, opts, api)
  opts = opts or {}
  local resolved = resolve_api(api)
  local w = opts.w or opts.size or 96
  local h = opts.h or opts.size or 96
  local slotName = opts.name or "slot_wood"
  local iconScale = opts.iconScale or 0.68

  local root = EuiPrimitives.create_unit(world, "EUIImage", {
    Parent              = opts.parent,
    Name                = slotName,
    Image               = STYLE.ASSET_SLOT_WOOD_BG,
    StretchArea         = to_vec4(resolved, STYLE.SA_CARD),
    Position            = to_vec2(resolved, opts.x or 0, opts.y or 0),
    Size                = to_vec2(resolved, w, h),
    TouchEnabled        = (opts.touchEnabled == true),
    SwallowTouchEnabled = (opts.swallowTouch ~= false),
    LocalZOrder         = opts.zOrder or 1,
    Visible             = (opts.visible ~= false),
  })

  local border = EuiPrimitives.create_unit(world, "EUIImage", {
    Parent       = root,
    Name         = slotName .. "_border",
    Image        = STYLE.ASSET_SLOT_WOOD_BDR,
    StretchArea  = to_vec4(resolved, STYLE.SA_CARD),
    Position     = to_vec2(resolved, w * 0.5, h * 0.5),
    Size         = to_vec2(resolved, w, h),
    TouchEnabled = false,
    LocalZOrder  = 2,
  })

  local hasIcon = (opts.iconImage ~= nil and opts.iconImage ~= "")
  local icon = EuiPrimitives.create_unit(world, "EUIImage", {
    Parent       = root,
    Name         = slotName .. "_icon",
    Image        = hasIcon and opts.iconImage or STYLE.ASSET_SOLID,
    Position     = to_vec2(resolved, w * 0.5, h * 0.5),
    Size         = to_vec2(resolved, w * iconScale, h * iconScale),
    Visible      = hasIcon,
    TouchEnabled = false,
    LocalZOrder  = 1,
  })

  local conns = {}
  if opts.onClick and opts.touchEnabled ~= false then
    root.TouchEnabled = true
    bind_signal(root.OnClicked, function(player)
      pcall(opts.onClick, player)
    end, conns)
  end

  return {
    root   = root,
    border = border,
    icon   = icon,
    conns  = conns,
  }
end

function UiStyle.CreateImage(world, opts, api)
  opts = opts or {}
  local resolved = resolve_api(api)
  local desc = {
    Parent              = opts.parent,
    Name                = opts.name or "img_node",
    Image               = opts.image or STYLE.ASSET_SOLID,
    Position            = to_vec2(resolved, opts.x or 0, opts.y or 0),
    Size                = to_vec2(resolved, opts.w or 32, opts.h or 32),
    TouchEnabled        = (opts.touchEnabled == true),
    SwallowTouchEnabled = (opts.swallowTouch == true),
  }
  if opts.color ~= nil then
    desc.Color = to_color(resolved, opts.color)
  end
  if opts.stretchArea ~= nil then
    desc.StretchArea = to_vec4(resolved, opts.stretchArea)
  end
  if opts.anchor ~= nil then
    desc.Anchor = to_vec2(resolved, opts.anchor.x or 0.5, opts.anchor.y or 0.5)
  end
  if opts.visible ~= nil then
    desc.Visible = opts.visible
  end
  if opts.opacity ~= nil then
    desc.Opacity = opts.opacity
  end
  if opts.rotation ~= nil then
    desc.Rotation = opts.rotation
  end
  if opts.zOrder ~= nil then
    desc.LocalZOrder = opts.zOrder
  end
  return EuiPrimitives.create_unit(world, "EUIImage", desc)
end

return UiStyle
