local Config = require("common.kernel.api").Config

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

local function resolve_api(api)
  return {
    Vector2 = (api and api.Vector2) or _G.Vector2,
    Vector4 = (api and api.Vector4) or _G.Vector4,
    Color   = (api and api.Color)   or _G.Color,
    Enums   = (api and api.Enums)   or _G.Enums,
  }
end

local function to_vec2(resolved, x, y)
  if resolved.Vector2 and resolved.Vector2.New then
    return resolved.Vector2.New(x, y)
  end
  return { x = x, y = y }
end

local function to_vec4(resolved, v)
  if v == nil then
    return nil
  end
  if resolved.Vector4 and resolved.Vector4.New then
    if type(v) == "table" and v._euiKind == "Vector4" then
      return resolved.Vector4.New(v.top, v.bottom, v.left, v.right)
    end
  end
  return v
end

local function to_color(resolved, c)
  if c == nil then
    return nil
  end
  if type(c) == "table" then
    if c._euiKind == "Color" then
      if resolved.Color and resolved.Color.New then
        return resolved.Color.New(c.r, c.g, c.b, c.a)
      end
      return c
    end
    if c[1] ~= nil then
      local r = c[1] or 255
      local g = c[2] or 255
      local b = c[3] or 255
      local a = c[4] ~= nil and c[4] or 255
      if resolved.Color and resolved.Color.New then
        return resolved.Color.New(r, g, b, a)
      end
      return { r = r, g = g, b = b, a = a, _euiKind = "Color" }
    end
  end
  return c
end

UiStyle.ResolveApi = resolve_api
UiStyle.ToVector2  = to_vec2
UiStyle.ToVector4  = to_vec4
UiStyle.ToColor    = to_color

local STYLE = {
  WOOD_OUTER_COLOR      = make_color(198, 210, 227, 255),
  WOOD_MID_COLOR        = make_color(255, 255, 255, 255),
  WOOD_BEVEL_COLOR      = make_color(220, 230, 244, 255),
  PARCHMENT_BG_COLOR    = make_color(248, 251, 255, 255),
  PARCHMENT_INSET_COLOR = make_color(234, 241, 250, 255),
  SLOT_RECESS_COLOR     = make_color(215, 188, 138, 255),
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
  HP_BG_COLOR           = make_color(207, 217, 232, 255),
  SHIELD_GOLD_COLOR     = make_color(246, 196, 49, 255),
  STUN_AMBER_COLOR      = make_color(240, 138, 36, 255),
  SLOW_ICE_COLOR        = make_color(76, 183, 232, 255),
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
  ROW_SELF_BG_COLOR     = make_color(255, 241, 196, 255),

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
  FONT_BODY             = 26,
  FONT_BADGE            = 22,
  FONT_MICRO            = 20,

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
  ASSET_HP_FILL         = "official://image/30007",
  ASSET_HP_BG           = "official://image/30008",
  ASSET_PROGRESS_FILL   = "official://image/30005",
  ASSET_PROGRESS_BG     = "official://image/30006",
  ASSET_RING_FILL       = "official://image/30013",
  ASSET_RING_BG         = "official://image/30014",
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
  HP_GHOST         = { 255, 226, 168, 225 },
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
}

UiStyle.UPGRADE_LABELS = {
  blade_level  = "刀攻耐久+10",
  blade_count  = "刀数+1",
  blade_speed  = "转速+30°/s",
  blade_length = "刀长+1.0m",
  walk_speed   = "移速+20%",
  max_health   = "生命上限+100%",
  shield       = "护盾+10s",
  heal_all     = "恢复所有生命",
}

UiStyle.HELD_ITEM_LABELS = {
  Snowball  = "冰雪球",
  Flashbang = "震撼弹",
  Teleport  = "传送符",
  Potion    = "恢复药",
}

UiStyle.HELD_CAST_TIPS = {
  Snowball  = "释放冰雪球：30m 内敌人减速",
  Flashbang = "释放震撼弹：30m 内敌人眩晕",
  Teleport  = "使用传送符：向前方瞬移",
  Potion    = "使用恢复药：生命与刀阵已回满",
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
  [Config.UPGRADE_TYPE.SHIELD] = "shield",
  [Config.UPGRADE_TYPE.HEAL_ALL] = "heal_all",
}
UiStyle.UPGRADE_ID_BY_TYPE = UPGRADE_ID_BY_TYPE

local function to_int_heal(v)
  local n = tonumber(v)
  if not n or n ~= n or n == math.huge or n == -math.huge then
    return 0
  end
  return math.floor(n)
end

function UiStyle.ResolveRewardLabel(ev, kindOverride)
  if type(ev) ~= "table" then
    return "道具"
  end
  local kind = kindOverride or ev.rewardKind
  local rewardId = ev.rewardId
  local typeId = ev.dropType ~= nil and UPGRADE_ID_BY_TYPE[ev.dropType] or nil

  if kind == "held" then
    local label = rewardId ~= nil and UiStyle.HELD_ITEM_LABELS[rewardId] or nil
    if label then
      return label
    end
    if type(rewardId) == "string" and rewardId ~= "" then
      return rewardId
    end
    return "道具"
  end

  if kind == "upgrade" then
    local label = (rewardId ~= nil and UiStyle.UPGRADE_LABELS[rewardId])
      or (typeId ~= nil and UiStyle.UPGRADE_LABELS[typeId])
    if label then
      return label
    end
    if type(rewardId) == "string" and rewardId ~= "" then
      return rewardId
    end
    return "强化"
  end

  return (rewardId ~= nil and (UiStyle.HELD_ITEM_LABELS[rewardId] or UiStyle.UPGRADE_LABELS[rewardId]))
    or (typeId ~= nil and UiStyle.UPGRADE_LABELS[typeId])
    or "道具"
end

function UiStyle.FormatIceBreakTip(ev)
  if type(ev) ~= "table" then
    return nil
  end
  if ev.overflow then
    return string.format("属性已满：修复 1 把刀 + 回复 %d 生命", to_int_heal(ev.healAmount))
  end
  local kind = ev.rewardKind
  if kind == "held" then
    local label = UiStyle.ResolveRewardLabel(ev, "held")
    if ev.replacedHeldItem and ev.replacedHeldItem ~= "" then
      local prevLabel = UiStyle.HELD_ITEM_LABELS[ev.replacedHeldItem] or tostring(ev.replacedHeldItem)
      return "获得道具：" .. label .. "（替换" .. prevLabel .. "）"
    end
    return "破冰掉落：" .. label
  end
  if kind == "upgrade" then
    local label = UiStyle.ResolveRewardLabel(ev, "upgrade")
    return "破冰掉落：" .. label
  end
  return nil
end

function UiStyle.FormatLootPickupTip(ev)
  if type(ev) ~= "table" then
    return nil
  end
  if ev.overflow then
    return string.format("属性已满：修复 1 把刀 + 回复 %d 生命", to_int_heal(ev.healAmount))
  end
  local kind = ev.rewardKind
  if kind == "held" then
    local label = UiStyle.ResolveRewardLabel(ev, "held")
    if ev.replacedHeldItem and ev.replacedHeldItem ~= "" then
      local prevLabel = UiStyle.HELD_ITEM_LABELS[ev.replacedHeldItem] or tostring(ev.replacedHeldItem)
      return "拾取道具：" .. label .. "（替换" .. prevLabel .. "）"
    end
    return "拾取道具：" .. label
  end
  if kind == "upgrade" then
    local label = UiStyle.ResolveRewardLabel(ev, "upgrade")
    return "拾取强化：" .. label
  end
  return nil
end

UiStyle.STAT_META = {
  {
    key        = "lv",
    capKey     = "bladeLevel",
    permKey    = "lv",
    label      = "刀具等级",
    shortLabel = "等级",
    icon       = "official://image/14003",
    maxLabel   = string.format("Lv.%d", Config.MAX_LEVEL),
  },
  {
    key        = "cnt",
    capKey     = "bladeCount",
    permKey    = "cnt",
    label      = "刀数上限",
    shortLabel = "刀数",
    icon       = "official://image/15156",
    maxLabel   = string.format("%d把", Config.MAX_BLADE_COUNT),
  },
  {
    key        = "spd",
    capKey     = "bladeSpeed",
    permKey    = "spd",
    label      = "转速",
    shortLabel = "转速",
    icon       = "official://image/14225",
    maxLabel   = string.format("%d°/s", Config.MAX_BLADE_SPEED_DEG),
  },
  {
    key        = "len",
    capKey     = "bladeLength",
    permKey    = "len",
    label      = "刀长",
    shortLabel = "刀长",
    icon       = "official://image/14048",
    maxLabel   = string.format("%.1fm", Config.MAX_BLADE_LENGTH),
  },
  {
    key        = "move",
    capKey     = "walkSpeed",
    permKey    = "move",
    label      = "移速",
    shortLabel = "移速",
    icon       = "official://image/14050",
    maxLabel   = string.format("Lv.%d", Config.BASE_LEVEL + Config.MAX_MOVE_STEPS),
  },
  {
    key        = "hp",
    capKey     = "maxHealth",
    permKey    = "hp",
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

UiStyle.CONTROL_META = {
  shield = {
    key   = "shield",
    label = "无敌",
    icon  = "official://image/14076",
    color = STYLE.SHIELD_GOLD_COLOR,
  },
  stun = {
    key   = "stun",
    label = "眩晕禁动",
    icon  = "official://image/14769",
    color = STYLE.STUN_AMBER_COLOR,
  },
  slow = {
    key   = "slow",
    label = "减速-50%",
    icon  = "official://image/14018",
    color = STYLE.SLOW_ICE_COLOR,
  },
  reforge = {
    key   = "reforge",
    label = "重铸",
    icon  = "official://image/14118",
    color = STYLE.REFORGE_CRIMSON_COLOR,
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

  return world:CreateUnit("EUITextLabel", desc)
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

  local root = world:CreateUnit("EUIImage", desc)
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
    }, resolved)
  end

  local conns = {}
  local state = { disabled = isDisabled, normal = normalColor, press = pressColor, dis = disabledColor }

  bind_signal(root.OnTouchBegan, function()
    if not state.disabled then
      root.Color = state.press
    end
  end, conns)
  bind_signal(root.OnTouchEnded, function()
    root.Color = state.disabled and state.dis or state.normal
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
  end
  return handle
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
  local mask = world:CreateUnit("EUILayout", {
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
  local scrim = world:CreateUnit("EUIImage", {
    Parent              = mask,
    Name                = opts.scrimName or ("scrim_" .. baseName),
    Image               = opts.scrimImage or STYLE.ASSET_MASK,
    Color               = to_color(resolved, opts.scrimColor or STYLE.MASK_OVERLAY_COLOR),
    StretchArea         = to_vec4(resolved, STYLE.SA_PANEL),
    Position            = to_vec2(resolved, sw * 0.5, sh * 0.5),
    Size                = to_vec2(resolved, sw, sh),
    Opacity             = scrimOpacity,
    TouchEnabled        = true,
    SwallowTouchEnabled = true,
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
  local panel = world:CreateUnit("EUIImage", panelDesc)

  local btnClose = world:CreateUnit("EUIButton", {
    Parent       = panel,
    Name         = opts.closeBtnName or ("btn_close_" .. baseName),
    NormalImage  = STYLE.ASSET_BTN_CLOSE,
    PressImage   = STYLE.ASSET_BTN_CLOSE,
    Position     = to_vec2(resolved, closeX, closeY),
    Size         = to_vec2(resolved, closeSize, closeSize),
    TouchEnabled = true,
    LocalZOrder  = 5,
  })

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

  local curSw, curSh, curW, curH, curPad = sw, sh, w, h, pad
  local function relayout(layout, relayoutOpts)
    relayoutOpts = relayoutOpts or {}
    local nSw = relayoutOpts.sw or (layout and layout.sw) or curSw
    local nSh = relayoutOpts.sh or (layout and layout.sh) or curSh
    local nW = relayoutOpts.w or curW
    local nH = relayoutOpts.h or curH
    local nPad = relayoutOpts.pad ~= nil and relayoutOpts.pad or curPad
    local nScale = relayoutOpts.scale or (layout and layout.scale) or (nSh / 1080)
    local panelX = relayoutOpts.panelX or (nSw * 0.5)
    local panelY = relayoutOpts.panelY or (nSh * 0.5)

    curSw, curSh, curW, curH, curPad = nSw, nSh, nW, nH, nPad

    mask.Position = to_vec2(resolved, nSw * 0.5, nSh * 0.5)
    mask.Size = to_vec2(resolved, nSw, nSh)
    scrim.Position = to_vec2(resolved, nSw * 0.5, nSh * 0.5)
    scrim.Size = to_vec2(resolved, nSw, nSh)
    panel.Position = to_vec2(resolved, panelX, panelY)
    panel.Size = to_vec2(resolved, nW, nH)

    local nCloseSize, nClosePad, nCloseX, nCloseY = compute_modal_close_geom(
      nW, nH, nPad, nScale, relayoutOpts.closeBtnSize
    )
    btnClose.Position = to_vec2(resolved, nCloseX, nCloseY)
    btnClose.Size = to_vec2(resolved, nCloseSize, nCloseSize)

    if titleLabel then
      local nTitleH = relayoutOpts.titleH or math.max(24, math.floor(40 * nScale))
      local nTitleW = math.max(1, nW - nCloseSize * 2 - nPad * 2)
      local nTitleY = relayoutOpts.titleY or (nH - nPad - math.max(12, math.floor(18 * nScale)))
      titleLabel.Position = to_vec2(resolved, nW * 0.5, nTitleY)
      titleLabel.Size = to_vec2(resolved, nTitleW, nTitleH)
      if relayoutOpts.titleFontSize ~= nil then
        titleLabel.FontSize = math.max(1, math.floor(relayoutOpts.titleFontSize + 0.5))
      end
    end

    return {
      sw        = nSw,
      sh        = nSh,
      w         = nW,
      h         = nH,
      pad       = nPad,
      closeSize = nCloseSize,
      closePad  = nClosePad,
      panelX    = panelX,
      panelY    = panelY,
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

  local root = world:CreateUnit("EUIImage", {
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

  local border = world:CreateUnit("EUIImage", {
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
  local icon = world:CreateUnit("EUIImage", {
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

local function is_finite_num(v)
  return type(v) == "number" and v == v and v > -math.huge and v < math.huge
end

local function apply_node_rect_cached(node, x, y, w, h, cache, keyPrefix, resolved)
  if is_finite_num(x) and is_finite_num(y) then
    if cache and keyPrefix then
      local pk = keyPrefix .. "_pos"
      local prev = cache[pk]
      if not prev or math.abs(x - prev.x) > 0.5 or math.abs(y - prev.y) > 0.5 then
        if not prev then
          prev = {}
          cache[pk] = prev
        end
        prev.x = x
        prev.y = y
        node.Position = to_vec2(resolved, x, y)
      end
    else
      node.Position = to_vec2(resolved, x, y)
    end
  end
  if is_finite_num(w) and is_finite_num(h) and w > 0 and h > 0 then
    if cache and keyPrefix then
      local sk = keyPrefix .. "_sz"
      local prev = cache[sk]
      if not prev or math.abs(w - prev.x) > 0.5 or math.abs(h - prev.y) > 0.5 then
        if not prev then
          prev = {}
          cache[sk] = prev
        end
        prev.x = w
        prev.y = h
        node.Size = to_vec2(resolved, w, h)
      end
    else
      node.Size = to_vec2(resolved, w, h)
    end
  end
end

local function apply_font_size_cached(label, fontSize, cache, keyPrefix)
  if not is_finite_num(fontSize) or fontSize <= 0 then
    return
  end
  local rounded = math.max(1, math.floor(fontSize + 0.5))
  if cache and keyPrefix then
    local fk = keyPrefix .. "_fs"
    if cache[fk] == rounded then
      return
    end
    cache[fk] = rounded
  end
  label.FontSize = rounded
end

function UiStyle.RelayoutLabel(label, x, y, w, h, fontSize, cache, keyPrefix, api)
  if not label then
    return
  end
  local resolved = resolve_api(api)
  apply_node_rect_cached(label, x, y, w, h, cache, keyPrefix, resolved)
  apply_font_size_cached(label, fontSize, cache, keyPrefix)
end

function UiStyle.RelayoutColorBtn(btnHandle, x, y, w, h, fontSize, cache, keyPrefix, api)
  if not btnHandle or not btnHandle.root then
    return
  end
  local resolved = resolve_api(api)
  local rootPrefix = keyPrefix and (keyPrefix .. "_root") or nil
  apply_node_rect_cached(btnHandle.root, x, y, w, h, cache, rootPrefix, resolved)
  if btnHandle.label then
    local lblPrefix = keyPrefix and (keyPrefix .. "_lbl") or nil
    local lx = is_finite_num(w) and (w * 0.5) or nil
    local ly = is_finite_num(h) and (h * 0.5) or nil
    apply_node_rect_cached(btnHandle.label, lx, ly, w, h, cache, lblPrefix, resolved)
    apply_font_size_cached(btnHandle.label, fontSize, cache, lblPrefix)
  end
end

return UiStyle
