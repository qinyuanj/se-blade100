-- ============================================================================
-- 《百人转刀大比拼》运行时 UI 视觉样式与基础构造原语
-- 翻译自：client/blade100/blade100-hud-mock.html (Stage 3 拍板锁定版, 2026-12-04)
-- 拍板方案：调性 B（theme-b · 蛋仔浅白底座 16347/31003 + 星露谷实木卡 11089/11094 融合风）
--           + 1A（左侧常驻6微标）+ 2B（分格刀槽+30013重铸环）+ 3A（左右分栏复活商城）
--           + 4B（跳跃左上方45°主动道具格）+ 5B（混搭材质）+ 分层防刷屏播报
--
-- 说明：
--   1. require 本模块零副作用；离线单测无全局 Color/Vector2/Vector4/Enums 时安全回退为纯表；
--   2. 所有构造函数均支持可选参数 api = { Vector2, Vector4, Color, Enums } 注入，未传时回退全局对象；
--   3. 所有中文 UI 文本与资产 URI 严格遵守 EggyUI 白名单（使用 "EUITextLabel"，不使用 "EUILabel"）。
-- ============================================================================

local Config = require("common.kernel.api").Config

local UiStyle = {}

-- 内部：构造颜色值（优先全局 Color.New，离线单测回退纯表，并在 Create* 中按 api.Color 二次转换）
local function make_color(r, g, b, a)
  local alpha = a ~= nil and a or 255
  if _G.Color and _G.Color.New then
    return _G.Color.New(r, g, b, alpha)
  end
  return { r = r, g = g, b = b, a = alpha, _euiKind = "Color" }
end

-- 内部：构造四维九宫格 StretchArea（top, bottom, left, right）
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

-- ============================================================================
-- STYLE：与 blade100-hud-mock.html :root（锁定 theme-b）1:1 机械翻译
-- ============================================================================
local STYLE = {
  -- [2] 调性 B 浅白底座 + 星露谷实木/羊皮纸阶梯
  -- ⚠️ approximation: 原型使用 CSS 多层底板与边框模拟星露谷框体；EUI 侧用 31003/16347 浅白圆角底 + 11017 三层矩形叠色或 11089/11094 实木格近似
  WOOD_OUTER_COLOR      = make_color(198, 210, 227, 255), -- --wood-outer: #c6d2e3
  WOOD_MID_COLOR        = make_color(255, 255, 255, 255), -- --wood-mid: #ffffff
  WOOD_BEVEL_COLOR      = make_color(220, 230, 244, 255), -- --wood-bevel: #dce6f4
  PARCHMENT_BG_COLOR    = make_color(248, 251, 255, 255), -- --parchment-bg: #f8fbff
  PARCHMENT_INSET_COLOR = make_color(234, 241, 250, 255), -- --parchment-inset: #eaf1fa
  SLOT_RECESS_COLOR     = make_color(215, 188, 138, 255), -- --slot-recess: #d7bc8a
  HUD_PLATE_BG_COLOR    = make_color(255, 255, 255, 255), -- --hud-plate-bg: #ffffff
  HUD_PLATE_INNER_COLOR = make_color(242, 226, 190, 255), -- --hud-plate-inner: #f2e2be
  MASK_OVERLAY_COLOR    = make_color(18, 11, 6, 184),     -- --mask-overlay: rgba(18,11,6,0.72)
  MASK_OVERLAY_OPACITY  = 0.72,                           -- 14588 半透遮罩透明度
  -- ⚠️ approximation: EUI 不支持 CSS box-shadow，使用下层偏置半透深色 11017 矩形模拟投影
  APPROX_SHADOW_COLOR   = make_color(20, 12, 6, 115),     -- --approx-shadow-color: rgba(20,12,6,0.45)

  -- [3] 双层描边与书签 Tab 状态色
  BORDER_DARK_COLOR     = make_color(124, 145, 176, 255), -- --border-dark: #7c91b0
  BORDER_WARM_COLOR     = make_color(166, 114, 65, 255),  -- --border-warm: #a67241
  -- ⚠️ approximation: EUI 不支持 CSS clip-path 斜切书签，用深/浅两色差 + 4px 顶高亮条 + 4px 尺寸微凸模拟书签咬合
  TAB_BG_DEEP_COLOR     = make_color(223, 231, 243, 255), -- --tab-bg-deep: #dfe7f3
  TAB_BG_RISE_COLOR     = make_color(255, 255, 255, 255), -- --tab-bg-rise: #ffffff
  TAB_ACCENT_BAR_COLOR  = make_color(240, 168, 40, 255),  -- --tab-accent-bar: #f0a828

  -- [4] 语义与战斗状态色
  TXT_INK_COLOR         = make_color(36, 49, 71, 255),    -- --txt-ink: #243147
  TXT_MUTED_COLOR       = make_color(91, 108, 133, 255),  -- --txt-muted: #5b6c85
  TXT_ON_DARK_COLOR     = make_color(36, 49, 71, 255),    -- --txt-on-dark: #243147（深底徽章用 PARCHMENT_BG_COLOR）
  TXT_ON_ACCENT_COLOR   = make_color(248, 251, 255, 255), -- 深色/红蓝绿高饱和底板上的亮白文字
  HP_FILL_COLOR         = make_color(70, 179, 74, 255),   -- --hp-fill: #46b34a
  HP_BG_COLOR           = make_color(207, 217, 232, 255), -- --hp-bg: #cfd9e8
  SHIELD_GOLD_COLOR     = make_color(246, 196, 49, 255),  -- --shield-gold: #f6c431
  STUN_AMBER_COLOR      = make_color(240, 138, 36, 255),  -- --stun-amber: #f08a24
  SLOW_ICE_COLOR        = make_color(76, 183, 232, 255),  -- --slow-ice: #4cb7e8
  REFORGE_CRIMSON_COLOR = make_color(217, 65, 54, 255),   -- --reforge-crimson: #d94136
  LEADER_RED_COLOR      = make_color(214, 54, 44, 255),   -- --leader-red: #d6362c
  CAP_BADGE_COLOR       = make_color(214, 137, 16, 255),  -- --cap-badge: #d68910
  CAP_GREEN_COLOR       = make_color(46, 139, 87, 255),   -- --cap-green: #2e8b57
  BTN_CTA_GOLD_COLOR    = make_color(240, 168, 40, 255),  -- --btn-cta-gold: #f0a828
  -- ⚠️ approximation: EUI 无 :hover 且 EUIImage 无 OnPressed/OnReleased，使用 OnTouchBegan/OnTouchEnded 切换按压色近似交互反馈
  BTN_CTA_GOLD_PRESS    = make_color(201, 131, 20, 255),  -- --btn-cta-gold-press: #c98314
  BTN_CTA_BLUE_COLOR    = make_color(61, 136, 214, 255),  -- --btn-cta-blue: #3d88d6
  BTN_CTA_BLUE_PRESS    = make_color(41, 102, 168, 255),  -- --btn-cta-blue-press: #2966a8
  BTN_DISABLED_BG_COLOR = make_color(140, 125, 107, 255), -- --btn-disabled-bg: #8c7d6b
  BTN_DISABLED_TXT_COLOR= make_color(213, 202, 184, 255), -- --btn-disabled-txt: #d5cab8
  ROW_SELF_BG_COLOR     = make_color(255, 241, 196, 255), -- --row-self-bg: #fff1c4

  -- [4b] 死亡后全屏复活界面语义扩展色（翻译自 client/menus/respawn-shop-mock.html :root）
  LOSS_CARD_BG_COLOR          = make_color(255, 244, 240, 255), -- --loss-card-bg: #fff4f0
  LOSS_CARD_BORDER_COLOR      = make_color(224, 107, 92, 255),  -- --loss-card-border: #e06b5c
  CHARM_CARD_BG_COLOR         = make_color(238, 247, 255, 255), -- --charm-card-bg: #eef7ff
  CHARM_CARD_BORDER_COLOR     = make_color(92, 156, 230, 255),  -- --charm-card-border: #5c9ce6
  CAPPED_CARD_BG_COLOR        = make_color(234, 247, 239, 255), -- --capped-card-bg: #eaf7ef
  CAPPED_CARD_BORDER_COLOR    = make_color(76, 175, 117, 255),  -- --capped-card-border: #4caf75
  PAUSE_BANNER_BG_COLOR       = make_color(255, 243, 223, 255), -- --stun-amber-bg: #fff3df
  BTN_SHOP_SOFT_BG_COLOR      = make_color(220, 235, 251, 255), -- --btn-shop-soft-bg: #dcebfb
  BTN_SHOP_SOFT_PRESS_COLOR   = make_color(189, 218, 247, 255), -- 浅蓝轻操作按压态
  BTN_SHOP_SOFT_BORDER_COLOR  = make_color(90, 154, 224, 255),  -- --btn-shop-soft-border: #5a9ae0
  BTN_SHOP_SOFT_TXT_COLOR     = make_color(28, 92, 163, 255),   -- --btn-shop-soft-txt: #1c5ca3

  -- [6] 移动端大字阶（基于 1080p 画布，全界面严格 >= 20px 底线）
  FONT_HERO             = 52, -- --fs-hero
  FONT_TITLE            = 38, -- --fs-title
  FONT_HUD_NUM          = 32, -- --fs-hud-num
  FONT_SUBTITLE         = 30, -- --fs-subtitle
  FONT_BODY             = 26, -- --fs-body
  FONT_BADGE            = 22, -- --fs-badge
  FONT_MICRO            = 20, -- --fs-micro

  -- [7] 间距与九宫格 StretchArea（top, bottom, left, right）
  SPACE_XS              = 4,  -- --space-xs
  SPACE_SM              = 8,  -- --space-sm
  SPACE_MD              = 14, -- --space-md
  SPACE_PANEL_PAD       = 18, -- --space-panel-pad
  WOOD_FRAME_THICK      = 4,  -- --wood-frame-thick（三层 11017 每层内缩 4px）
  SA_PANEL              = make_vec4(4, 4, 4, 4),     -- --sa-panel
  SA_CARD               = make_vec4(16, 16, 16, 16), -- --sa-card
  SA_BTN                = make_vec4(36, 36, 36, 36), -- --sa-btn
  SA_MODAL              = make_vec4(60, 60, 60, 60), -- --sa-modal（31003/16347 官方大弹窗）
  -- ⚠️ approximation: 11017 为纯直角无法任意改 border-radius；仅官方贴图 31003/16347/11089/10066 自带固定圆角
  PANEL_RADIUS          = 14, -- --panel-radius
  SLOT_RADIUS           = 8,  -- --slot-radius
  PILL_RADIUS           = 12, -- --pill-radius

  -- [8] 官方资产 URI 映射（禁止裸 ID/路径）
  -- ⚠️ approximation: EUI 不支持 CSS linear-gradient，渐变质感仅依赖已有渐变官方资产（10066/10067/14588）或 11017 多层纯色叠层近似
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

  -- 官方音效与 UI 粒子特效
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

-- 基础图元与 Combat Juice 语义配色表（纯 RGBA 四元组，避免破坏 STYLE 的 CSS 1:1 契约）
UiStyle.ASSET = {
  WHITE_PIXEL = STYLE.ASSET_SOLID,
}

UiStyle.COLOR = {
  HP_GHOST         = { 255, 226, 168, 225 }, -- 暖金白色延迟追赶血条
  HP_FLASH_DAMAGE  = { 235, 64, 54, 255 },   -- 受击血条边框闪红
  HP_FLASH_HEAL    = { 62, 208, 108, 255 },  -- 回血血条边框闪绿
  HIT_VIGNETTE     = { 220, 32, 32, 255 },   -- 受击边缘红晕主色
  FCT_ATTACK       = { 255, 238, 120, 255 }, -- 本地命中对手飘字：明黄
  FCT_ATTACK_HEAVY = { 255, 168, 48, 255 },  -- 重击命中飘字：亮橙金
  FCT_VICTIM       = { 255, 86, 86, 255 },   -- 本地受击掉血飘字：醒目红
  FCT_ICE          = { 130, 225, 255, 255 }, -- 本地敲冰飘字：冰蓝
  FCT_HEAL         = { 100, 245, 145, 255 }, -- 本地回血飘字：翠绿
  FCT_KILL         = { 255, 215, 72, 255 },  -- 本地击杀飘字：耀金
  FCT_BREAK        = { 255, 145, 64, 255 },  -- 本地断刀飘字：橙红
}

-- ============================================================================
-- 业务元数据映射表（道具 / 6项成长属性 / 9项商城图标 / 控制与重铸状态）
-- ============================================================================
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

-- HUD 提示文案单一真源（由 hud_controller 与 ui_hud_view 共用，禁止双写）
UiStyle.UPGRADE_LABELS = {
  blade_level  = "刀攻耐久+10",
  blade_count  = "刀子数量+1",
  blade_speed  = "刀子转速+20°/s",
  blade_length = "刀子长度+0.5m",
  walk_speed   = "移动速度+10%",
  max_health   = "生命上限+30",
  shield       = "无敌保护罩+10s",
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
  stun = "受到震撼弹眩晕，无法移动跳跃或使用道具！",
  slow = "受到冰雪球减速，移动速度降低 50%！",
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

-- 解析掉落/破冰/拾取事件的正式中文道具名（消费唯一规范协议字段 rewardKind / rewardId / dropType）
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
    return "主动道具"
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
    return "强化道具"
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
    return string.format("属性满配溢出补偿：全刀修复 + 回复 %d 生命", to_int_heal(ev.healAmount))
  end
  local kind = ev.rewardKind
  if kind == "held" then
    local label = UiStyle.ResolveRewardLabel(ev, "held")
    if ev.replacedHeldItem and ev.replacedHeldItem ~= "" then
      local prevLabel = UiStyle.HELD_ITEM_LABELS[ev.replacedHeldItem] or tostring(ev.replacedHeldItem)
      return "获得持有道具：" .. label .. "（替换" .. prevLabel .. "）"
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
    return string.format("属性满配溢出补偿：全刀修复 + 回复 %d 生命", to_int_heal(ev.healAmount))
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

-- 6 项成长属性有序表（严格按 lv/cnt/spd/len/move/hp 顺序，maxLabel 由 Config 单源派生）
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
    label      = "刀子数量",
    shortLabel = "刀数",
    icon       = "official://image/15156",
    maxLabel   = string.format("%d把", Config.MAX_BLADE_COUNT),
  },
  {
    key        = "spd",
    capKey     = "bladeSpeed",
    permKey    = "spd",
    label      = "刀阵转速",
    shortLabel = "转速",
    icon       = "official://image/14225",
    maxLabel   = string.format("%d°/s", Config.MAX_BLADE_SPEED_DEG),
  },
  {
    key        = "len",
    capKey     = "bladeLength",
    permKey    = "len",
    label      = "刀身长度",
    shortLabel = "刀长",
    icon       = "official://image/14048",
    maxLabel   = string.format("%.1fm", Config.MAX_BLADE_LENGTH),
  },
  {
    key        = "move",
    capKey     = "walkSpeed",
    permKey    = "move",
    label      = "移动速度",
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

-- 全部 9 个 goodsId 的官方图标 URI 映射（绑定 Config.GOODS_ID，随真实商品 raw_id 同步）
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

-- 战斗控制/重铸状态徽标元数据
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

-- ============================================================================
-- 基础 EUI 构造原语（强制使用 EUITextLabel，支持 api 注入与全局回退）
-- ============================================================================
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

---创建统一规范的文本标签（使用 EUITextLabel，非 EUILabel）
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

---创建基于 11017 纯色块的可点击染色按钮（eui-fact-check.md fact-2/3）
-- ⚠️ approximation: 使用 EUIImage(11017) + TouchEnabled + OnTouchBegan/OnTouchEnded 切换 pressColor 近似按压/悬停反馈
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

  -- ⚠️ approximation: 无 :hover，按压瞬间切为 pressColor，抬起还原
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

---创建统一弹窗外壳：14588 全屏半透遮罩 + 31003 蛋仔浅白圆角弹窗 + 17014 关闭按钮
function UiStyle.CreateModalShell(world, opts, api)
  opts = opts or {}
  local resolved = resolve_api(api)
  local sw = opts.sw or 1280
  local sh = opts.sh or 720
  local w  = opts.w or 960
  local h  = opts.h or 680
  local baseName = opts.name or "modal"
  local pad = opts.pad or STYLE.SPACE_PANEL_PAD
  local closeSize = opts.closeBtnSize or math.floor(48 * (sh / 1080))
  if closeSize < 36 then
    closeSize = 36
  end

  local mask = world:CreateUnit("EUIImage", {
    Parent              = opts.parent,
    Name                = opts.maskName or ("mask_" .. baseName),
    Image               = STYLE.ASSET_MASK,
    Color               = to_color(resolved, STYLE.MASK_OVERLAY_COLOR),
    StretchArea         = to_vec4(resolved, STYLE.SA_PANEL),
    Position            = to_vec2(resolved, sw * 0.5, sh * 0.5),
    Size                = to_vec2(resolved, sw, sh),
    Opacity             = STYLE.MASK_OVERLAY_OPACITY,
    TouchEnabled        = true,
    SwallowTouchEnabled = true,
    LocalZOrder         = opts.zOrder or 50,
    Visible             = (opts.visible ~= false),
  })

  local panel = world:CreateUnit("EUIImage", {
    Parent              = mask,
    Name                = opts.panelName or ("panel_" .. baseName),
    Image               = opts.modalImage or STYLE.ASSET_MODAL_LIGHT,
    StretchArea         = to_vec4(resolved, opts.stretchArea or STYLE.SA_MODAL),
    Position            = to_vec2(resolved, sw * 0.5, sh * 0.5),
    Size                = to_vec2(resolved, w, h),
    TouchEnabled        = true,
    SwallowTouchEnabled = true,
  })

  local btnClose = world:CreateUnit("EUIButton", {
    Parent       = panel,
    Name         = opts.closeBtnName or ("btn_close_" .. baseName),
    NormalImage  = STYLE.ASSET_BTN_CLOSE,
    PressImage   = STYLE.ASSET_BTN_CLOSE,
    Position     = to_vec2(resolved, w - closeSize * 0.5 - pad * 0.6, h - closeSize * 0.5 - pad * 0.6),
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
      y            = h - pad - 18,
      w            = w - closeSize * 2 - pad * 2,
      h            = 40,
      fontSize     = opts.titleFontSize or STYLE.FONT_TITLE,
      textColor    = STYLE.TXT_INK_COLOR,
      touchEnabled = false,
    }, resolved)
  end

  return {
    mask       = mask,
    panel      = panel,
    btnClose   = btnClose,
    titleLabel = titleLabel,
    conns      = conns,
  }
end

---创建星露谷实木物品格（11089 实木底图 + 11094 实木边框 + 内嵌图标）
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

return UiStyle
