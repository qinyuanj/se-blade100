-- ============================================================================
-- 《百人转刀大比拼》战斗扫视层运行时 HUD 视图（Stage 3 Milestone 2）
-- 拍板锁定：调性 B（浅白底座 + 实木卡）+ 1A（左侧常驻6微标）+ 2B（8分格刀槽+30013重铸环）
--           + 4B（跳跃左上方45°实木主动道具格）+ 3A（右上常驻Top3迷你榜）+ 分层FX防刷屏
-- 约束：
--   1. require 零副作用；支持 UiHudView.new() 实例态与 UiHudView.Init(ctx) 模块态代理；
--   2. Init(ctx) 一次性 CreateUnit 建树并缓存 nodes，刷新全程 0 次 FindFirstChild；
--   3. 全属性 dirty check（Percent >= 0.5% 或整数变化、Position > 1px、Rotation > 0.5°）；
--   4. 严格遵守 EggyUI 白名单（EUITextLabel / EUILoadingBar / EUIProgressTimer / EUIImage / EUIButton / EUIEffect）。
-- ============================================================================

local Config       = require("common.blade100.config")
local Geometry     = require("common.blade100.geometry")
local VisualAssets = require("client.blade100.visual_assets")
local UiStyle      = require("client.blade100.ui_style")
local UiLayout     = require("client.blade100.ui_layout")

local STYLE = UiStyle.STYLE
local COLOR = UiStyle.COLOR
local COMBAT_JUICE = VisualAssets.COMBAT_JUICE or {}

local UiHudView = {}
UiHudView.__index = UiHudView

local BANNER_DURATION = 1.8
local TIP_THROTTLE_SECONDS = 0.8
local MAX_BLADE_SLOTS = math.max(Config.MAX_BLADE_COUNT or 8, 10)
local REFORGE_DURATION = Config.REFORGE_DURATION or 3.0
local MAX_SHIELD_DURATION = Config.MAX_SHIELD_DURATION or 15.0
local HP_FLASH_DURATION = 0.35
local HP_DELTA_DURATION = 0.85

local FCT_POOL_SIZE = COMBAT_JUICE.FCT_POOL_SIZE or 10
local FCT_LIFETIME = COMBAT_JUICE.FCT_LIFETIME or 0.75
local FCT_RISE_PIXELS = COMBAT_JUICE.FCT_RISE_PIXELS or 76.0
local FCT_OFFSET_X = { 0, -54, 54, -92, 92, -30, 30, -76, 76, 0 }
local FCT_OFFSET_Y = { 0, 14, -10, 22, -18, 8, -14, 18, -8, 12 }

local VIGNETTE_DIRS = {
  { biasKey = "top",    nodeKey = "img_hitVignetteTop",    visKey = "vignetteTopVis",    opKey = "vignetteTopOp" },
  { biasKey = "bottom", nodeKey = "img_hitVignetteBottom", visKey = "vignetteBottomVis", opKey = "vignetteBottomOp" },
  { biasKey = "left",   nodeKey = "img_hitVignetteLeft",   visKey = "vignetteLeftVis",   opKey = "vignetteLeftOp" },
  { biasKey = "right",  nodeKey = "img_hitVignetteRight",  visKey = "vignetteRightVis",  opKey = "vignetteRightOp" },
}

local floor = math.floor
local ceil = math.ceil
local abs = math.abs
local max = math.max
local min = math.min
local str_format = string.format

local SLOT_VIS_KEYS = {}
local SLOT_COLOR_KEYS = {}
local SLOT_OP_KEYS = {}
local SLOT_TXT_KEYS = {}
local SLOT_TXTCOLOR_KEYS = {}
local SLOT_NUM_STRS = {}
for i = 1, MAX_BLADE_SLOTS do
  SLOT_VIS_KEYS[i] = "slotVis_" .. i
  SLOT_COLOR_KEYS[i] = "slotColor_" .. i
  SLOT_OP_KEYS[i] = "slotOp_" .. i
  SLOT_TXT_KEYS[i] = "slotTxt_" .. i
  SLOT_TXTCOLOR_KEYS[i] = "slotTxtColor_" .. i
  SLOT_NUM_STRS[i] = tostring(i)
end

local STAT_TEXT_KEYS = {}
local STAT_CAP_KEYS = {}
local STAT_OUTER_KEYS = {}
for _, meta in ipairs(UiStyle.STAT_META) do
  local k = meta.key
  STAT_TEXT_KEYS[k] = "statText_" .. k
  STAT_CAP_KEYS[k] = "statCap_" .. k
  STAT_OUTER_KEYS[k] = "statOuter_" .. k
end

local MINI_ROW_NAMES = { "label_miniRow_1", "label_miniRow_2", "label_miniRow_3" }
local MINI_ROW_COLOR_KEYS = { "label_miniRow_1_color", "label_miniRow_2_color", "label_miniRow_3_color" }
local EMPTY_CAPS = {}

-- 高优事件白名单（走中上方自定义播报条 panel_fxBanner，持续 1.8s）
local HIGH_PRIO_FX_TYPES = {
  blade_reforge         = true,
  leader_bounty         = true,
  player_kill           = true,
  keep_respawn_restored = true,
}

local HELD_CAST_TIPS = UiStyle.HELD_CAST_TIPS
local CONTROL_TIPS = UiStyle.CONTROL_TIPS

local function make_rgba(r, g, b, a)
  return { r = r, g = g, b = b, a = a or 255, _euiKind = "Color" }
end

local BTN_PRESS_TINT = make_rgba(218, 202, 178, 255)
local BTN_WHITE_TINT = make_rgba(255, 255, 255, 255)
local FCT_OUTLINE_COLOR = make_rgba(20, 22, 30, 235)

local function build_api(ctx)
  local raw = {
    Vector2 = (ctx and ctx.api and ctx.api.Vector2) or (ctx and ctx.Vector2) or _G.Vector2,
    Vector4 = (ctx and ctx.api and ctx.api.Vector4) or (ctx and ctx.Vector4) or _G.Vector4,
    Color   = (ctx and ctx.api and ctx.api.Color)   or (ctx and ctx.Color)   or _G.Color,
    Enums   = (ctx and ctx.api and ctx.api.Enums)   or (ctx and ctx.Enums)   or _G.Enums,
  }
  return UiStyle.ResolveApi(raw)
end

local function resolve_resolution(ctx)
  local em = ctx and ctx.euiManager
  if em and em.GetDeviceResolution then
    local ok, res = pcall(function()
      return em:GetDeviceResolution()
    end)
    if ok and res then
      local okDim, w, h = pcall(function()
        return res.x or res.X, res.y or res.Y
      end)
      if okDim and type(w) == "number" and type(h) == "number" and w > 0 and h > 0 then
        return w, h
      end
    end
  end
  if ctx and type(ctx.sw) == "number" and type(ctx.sh) == "number" and ctx.sw > 0 and ctx.sh > 0 then
    return ctx.sw, ctx.sh
  end
  return nil, nil
end

local function scale_font(baseSize, scale)
  local s = scale or 1
  local effBase = math.max(STYLE.FONT_MICRO or 20, baseSize or STYLE.FONT_BODY or 26)
  local fs = math.floor(effBase * s + 0.5)
  local minFs = math.max(12, math.floor((STYLE.FONT_MICRO or 20) * s + 0.5))
  if fs < minFs then
    return minFs
  end
  return fs
end

local function connect_signal(sig, fn, conns)
  if sig and sig.Connect then
    local conn = sig:Connect(fn)
    if conn then
      conns[#conns + 1] = conn
    end
    return conn
  end
  return nil
end

local function is_finite_number(v)
  return type(v) == "number" and v == v and v > -math.huge and v < math.huge
end

local function to_int(v, defaultVal)
  local n = tonumber(v)
  if not is_finite_number(n) then
    return defaultVal or 0
  end
  return math.floor(n)
end

local function to_round_int(v, defaultVal)
  local n = tonumber(v)
  if not is_finite_number(n) then
    return defaultVal or 0
  end
  return math.floor(n + 0.5)
end

local function to_finite(v, defaultVal)
  local n = tonumber(v)
  if not is_finite_number(n) then
    return defaultVal or 0
  end
  return n
end

local function color_key(c)
  if type(c) == "table" then
    if c.r ~= nil then
      return to_int(c.r, 0) * 16777216 + to_int(c.g, 0) * 65536 + to_int(c.b, 0) * 256 + to_int(c.a, 255)
    elseif c[1] ~= nil then
      return to_int(c[1], 0) * 16777216 + to_int(c[2], 0) * 65536 + to_int(c[3], 0) * 256 + to_int(c[4], 255)
    end
  end
  return tostring(c)
end

local function ids_match(a, b)
  if a == nil or b == nil then
    return false
  end
  if a == b then
    return true
  end
  return type(a) ~= type(b) and tostring(a) == tostring(b)
end

-- ============================================================================
-- 脏检查写入原语（避免无意义的 C++ 属性跨越）
-- ============================================================================
local function set_visible(cache, key, node, visible)
  local v = (visible == true)
  if node and cache[key] ~= v then
    cache[key] = v
    node.Visible = v
  end
end

local function set_disabled(cache, key, node, disabled)
  local v = (disabled == true)
  if node and cache[key] ~= v then
    cache[key] = v
    node.Disabled = v
  end
end

local function set_text(cache, key, node, text)
  local s = text ~= nil and tostring(text) or ""
  if node and cache[key] ~= s then
    cache[key] = s
    node.Text = s
  end
end

local function set_image(cache, key, node, uri)
  local s = uri ~= nil and tostring(uri) or ""
  if node and cache[key] ~= s then
    cache[key] = s
    node.Image = s
  end
end

local function set_color(cache, key, node, c, api, propName)
  if not node or c == nil then
    return
  end
  local tag = color_key(c)
  if cache[key] ~= tag then
    cache[key] = tag
    node[propName or "Color"] = UiStyle.ToColor(api, c)
  end
end

local function set_opacity(cache, key, node, opacity)
  if not node or not is_finite_number(opacity) then
    return
  end
  local prev = cache[key]
  if prev == nil or math.abs(opacity - prev) > 0.01 or (opacity == 0 and prev ~= 0) or (opacity == 1 and prev ~= 1) then
    cache[key] = opacity
    node.Opacity = opacity
  end
end

local function set_percent(cache, key, node, pct)
  if not node or not is_finite_number(pct) then
    return
  end
  local clamped = math.max(0, math.min(100, pct))
  local prev = cache[key]
  local boundaryDiff = prev == nil
    or ((clamped <= 0) ~= (prev <= 0))
    or ((clamped >= 100) ~= (prev >= 100))
  if boundaryDiff or math.abs(clamped - prev) >= 0.5 or math.floor(clamped) ~= math.floor(prev) then
    cache[key] = clamped
    node.Percent = clamped
  end
end

-- Ghost Bar 专用脏检查：保留 1 位小数防浮点微抖，追平时可精确收口且静态 0 冗余写
local function set_ghost_percent(cache, key, node, pct, forceExact)
  if not node or not is_finite_number(pct) then
    return
  end
  local clamped = max(0, min(100, pct))
  local targetVal = forceExact and clamped or (floor(clamped * 10 + 0.5) * 0.1)
  local prev = cache[key]
  local boundaryDiff = prev == nil
    or ((clamped <= 0) ~= (prev <= 0))
    or ((clamped >= 100) ~= (prev >= 100))
  if boundaryDiff or (forceExact and abs(clamped - prev) > 1e-6) or abs(targetVal - prev) >= 0.1 then
    cache[key] = targetVal
    node.Percent = targetVal
  end
end

local function set_position(cache, key, node, x, y, api)
  if not node or not is_finite_number(x) or not is_finite_number(y) then
    return
  end
  local prev = cache[key]
  if not prev then
    cache[key] = { x = x, y = y }
    node.Position = UiStyle.ToVector2(api, x, y)
  elseif abs(x - prev.x) > 1 or abs(y - prev.y) > 1 then
    prev.x = x
    prev.y = y
    node.Position = UiStyle.ToVector2(api, x, y)
  end
end

local function set_rotation(cache, key, node, deg)
  if not node or not is_finite_number(deg) then
    return
  end
  local prev = cache[key]
  if prev == nil or math.abs(deg - prev) > 0.5 then
    cache[key] = deg
    node.Rotation = deg
  end
end

-- ============================================================================
-- FX 文案格式化与分层归类
-- ============================================================================
local function is_for_local(targetId, localId)
  return ids_match(targetId, localId)
end

local FX_FORMATTERS = {
  blade_reforge = function(ev, localId)
    if is_for_local(ev.userId, localId) then
      return ev.msg or "保底重铸完成：获得 1 把满耐久刀", 1.8, true, "重铸"
    end
  end,
  leader_bounty = function(ev, localId)
    if is_for_local(ev.killerId, localId) then
      if ev.msg then
        return ev.msg, 1.8, true, "悬赏"
      end
      if ev.overflow then
        return "击杀榜首悬赏！已满血满刀（溢出属性补偿）", 1.8, true, "悬赏"
      end
      local label = UiStyle.ResolveRewardLabel(ev, "upgrade")
      return "击杀榜首悬赏！满血满刀 + " .. label, 1.8, true, "悬赏"
    end
  end,
  player_kill = function(ev, localId)
    if is_for_local(ev.killerId, localId) then
      return ev.msg or (ev.isDoubleKill and "同帧双杀！击杀对手" or "击杀对手！"), 1.8, true, "击杀"
    elseif is_for_local(ev.victimId, localId) then
      return ev.msg or (ev.isDoubleKill and "同帧双杀！已被击败" or "已被击败！"), 1.8, true, "阵亡"
    end
  end,
  keep_respawn_restored = function(ev, localId)
    if is_for_local(ev.userId, localId) then
      return ev.msg or "网络延迟保级补恢复：已从死亡快照恢复局内属性与满血满刀！", 1.8, true, "保级"
    end
  end,
  control_applied = function(ev, localId)
    if is_for_local(ev.targetId, localId) then
      local isStun = ev.controlKind == "stun"
      local msg = ev.msg or CONTROL_TIPS[ev.controlKind]
      if msg then
        return msg, isStun and 1.8 or 1.5, isStun, isStun and "眩晕" or nil
      end
    end
  end,
  ice_break = function(ev, localId)
    if is_for_local(ev.killerId, localId) then
      if ev.msg then
        return ev.msg, 1.5, false, nil
      end
      local msg = UiStyle.FormatIceBreakTip(ev)
      if msg then
        return msg, 1.5, false, nil
      end
    end
  end,
  loot_drop_pickup = function(ev, localId)
    if is_for_local(ev.userId, localId) then
      if ev.msg then
        return ev.msg, 1.5, false, nil
      end
      local msg = UiStyle.FormatLootPickupTip(ev)
      if msg then
        return msg, 1.5, false, nil
      end
    end
  end,
  held_item_used = function(ev, localId)
    if is_for_local(ev.casterId, localId) then
      local msg = ev.msg
      if not msg then
        if ev.itemId == Config.HELD_ITEM.SNOWBALL then
          local hitCount = type(ev.affected) == "table" and #ev.affected or 0
          if hitCount > 0 then
            msg = str_format("释放冰雪球：命中 %d 名敌人（减速 10s）", hitCount)
          else
            msg = "释放冰雪球：范围内无有效目标"
          end
        elseif ev.itemId == Config.HELD_ITEM.FLASHBANG then
          local hitCount = type(ev.affected) == "table" and #ev.affected or 0
          if hitCount > 0 then
            msg = str_format("释放震撼弹：命中 %d 名敌人（眩晕 3s）", hitCount)
          else
            msg = "释放震撼弹：范围内无有效目标"
          end
        else
          msg = HELD_CAST_TIPS[ev.itemId]
        end
      end
      if msg then
        return msg, 1.5, false, nil
      end
    end
  end,
  blade_break = function(ev, localId)
    if is_for_local(ev.ownerId, localId) then
      if ev.msg then
        return ev.msg, 1.2, false, nil
      end
      if ev.remainingBlades == 0 then
        return "刀阵全部碎裂，3秒后保底重铸", 1.5, false, nil
      end
      return str_format("刀子碎裂，剩余 %d 把", to_int(ev.remainingBlades, 0)), 1.0, false, nil
    end
  end,
  soul_orb_pickup = function(ev, localId)
    if is_for_local(ev.userId, localId) then
      if ev.msg then
        return ev.msg, 1.5, false, nil
      end
      if ev.overflow then
        return str_format("灵魂球溢出补偿：全刀修复 + 回复 %d 生命", to_int(ev.healAmount, 0)), 1.5, false, nil
      end
      local label = UiStyle.ResolveRewardLabel(ev, "upgrade")
      return "拾取灵魂强化球：" .. label, 1.5, false, nil
    end
  end,
  player_respawn = function(ev, localId)
    if is_for_local(ev.userId, localId) then
      if ev.msg then
        return ev.msg, 1.8, false, nil
      end
      if ev.mode == Config.RESPAWN_MODE.KEEP then
        return "保级复活：已保留局内属性并恢复满血满刀！", 1.8, false, nil
      elseif ev.mode == Config.RESPAWN_MODE.COIN then
        return "乐园币复活：已重返战场（5秒无敌保护）！", 1.8, false, nil
      end
      return "自动复活：已重返战场（5秒无敌保护）！", 1.8, false, nil
    end
  end,
  perm_item_purchased = function(ev, localId)
    if is_for_local(ev.userId, localId) then
      if ev.msg then
        return ev.msg, 1.5, false, nil
      end
      if ev.category == "respawn_charm" then
        return str_format("购买减复活道具成功（%d/%d），倒计时缩短 5s", to_int(ev.newValue, 0), to_int(Config.MAX_RESPAWN_CHARMS, 12)), 1.5, false, nil
      end
      return str_format("购买成功：%s（%d/%d）", ev.label or tostring(ev.goodsId), to_int(ev.newValue, 0), to_int(Config.MAX_PERM_STEPS, 2)), 1.5, false, nil
    end
  end,
}

local function format_fx_message(ev, localId)
  if type(ev) ~= "table" then
    return nil, 1.2, false, nil
  end
  local evType = ev.type
  local formatter = FX_FORMATTERS[evType]
  if formatter then
    local msg, dur, isHighPrio, tagLabel = formatter(ev, localId)
    if msg ~= nil then
      return msg, dur, isHighPrio, tagLabel
    end
  end
  if ev.msg then
    return ev.msg, 1.2, HIGH_PRIO_FX_TYPES[evType] == true, nil
  end
  return nil, 1.2, false, nil
end

local function create_image(world, api, opts)
  local desc = {
    Parent              = opts.parent,
    Name                = opts.name or "img_node",
    Image               = opts.image or STYLE.ASSET_SOLID,
    Position            = UiStyle.ToVector2(api, opts.x or 0, opts.y or 0),
    Size                = UiStyle.ToVector2(api, opts.w or 32, opts.h or 32),
    TouchEnabled        = (opts.touchEnabled == true),
    SwallowTouchEnabled = (opts.swallowTouch == true),
  }
  if opts.color ~= nil then
    desc.Color = UiStyle.ToColor(api, opts.color)
  end
  if opts.stretchArea ~= nil then
    desc.StretchArea = UiStyle.ToVector4(api, opts.stretchArea)
  end
  if opts.anchor ~= nil then
    desc.Anchor = UiStyle.ToVector2(api, opts.anchor.x or 0.5, opts.anchor.y or 0.5)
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
  return world:CreateUnit("EUIImage", desc)
end

-- ============================================================================
-- 构造函数 & 实例方法：Init / Destroy
-- ============================================================================
function UiHudView.new()
  local self = setmetatable({}, UiHudView)
  self.initialized = false
  self.ctx = nil
  self.api = nil
  self.layout = nil
  self.nodes = {}
  self.cache = {}
  self.conns = {}
  self._tipLastAt = {}
  self._lastNow = nil
  self._localUserId = nil
  self._bannerExpireAt = nil
  self._bannerRemain = 0
  self._hpTargetPct = 100
  self._hpGhostPct = 100
  self._hpGhostHoldUntil = 0.0
  self._hpGhostInitialized = false
  self._lastHealthVal = nil
  self._hpFlashRemain = 0.0
  self._hpFlashKind = nil
  self._hpDeltaRemain = 0.0
  self._statsExpanded = true
  self._vignetteAlpha = 0.0
  self._vignetteBias = { top = 1.0, bottom = 1.0, left = 1.0, right = 1.0 }
  self._fctSlots = {}
  self._fctSeq = 0
  self.lastHudStats = nil
  return self
end

local function build_control_pill(world, api, parent, name, meta, x, y, w, h, scale)
  -- ⚠️ approximation: 使用 11017 纯色矩形 + 边框底条模拟圆角状态胶囊
  local pill = create_image(world, api, {
    parent       = parent,
    name         = name,
    image        = STYLE.ASSET_SOLID,
    color        = meta.color,
    stretchArea  = STYLE.SA_PANEL,
    x            = x,
    y            = y,
    w            = w,
    h            = h,
    visible      = false,
    touchEnabled = false,
    zOrder       = 12,
  })
  local iconSize = math.floor(h * 0.72)
  local icon = create_image(world, api, {
    parent       = pill,
    name         = name .. "_icon",
    image        = meta.icon,
    x            = iconSize * 0.5 + 6 * scale,
    y            = h * 0.5,
    w            = iconSize,
    h            = iconSize,
    touchEnabled = false,
  })
  local hAlignLeft = api.Enums and api.Enums.EUITextHorizontalAlignment and api.Enums.EUITextHorizontalAlignment.Left
  local label = UiStyle.CreateLabel(world, {
    parent       = pill,
    name         = name .. "_label",
    text         = meta.label,
    x            = w * 0.5 + iconSize * 0.4,
    y            = h * 0.5,
    w            = w - iconSize - 10 * scale,
    h            = h,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hAlignLeft,
    touchEnabled = false,
  }, api)
  return { root = pill, icon = icon, label = label }
end

local function init_instance(self, ctx)
  if self.initialized then
    self:Destroy()
  end

  if type(ctx) ~= "table" or not ctx.world or not ctx.rootNode then
    return false
  end

  local world = ctx.world
  local rootNode = ctx.rootNode
  local api = build_api(ctx)
  local sw, sh = resolve_resolution(ctx)
  local layout = UiLayout.Compute(sw, sh)
  local scale = layout.scale
  local hud = layout.hud

  local enums = api.Enums
  local hAlignLeft = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Left
  local hAlignRight = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Right
  local progressNormal = enums and enums.EUIProgressDirection and enums.EUIProgressDirection.Normal

  self.ctx = ctx
  self.api = api
  self.layout = layout
  self.nodes = {}
  self.cache = {}
  self.conns = {}
  self._tipLastAt = {}
  self._lastNow = nil
  self._localUserId = ctx.localUserId
  self._bannerExpireAt = nil
  self._bannerRemain = 0
  self._hpTargetPct = 100
  self._hpGhostPct = 100
  self._hpGhostHoldUntil = 0.0
  self._hpGhostInitialized = false
  self._lastHealthVal = nil
  self._hpFlashRemain = 0.0
  self._hpFlashKind = nil
  self._hpDeltaRemain = 0.0
  self._statsExpanded = true
  self._vignetteAlpha = 0.0
  self._vignetteBias = { top = 1.0, bottom = 1.0, left = 1.0, right = 1.0 }
  self._fctSlots = {}
  self._fctSeq = 0
  self.lastHudStats = nil

  -- 1. 战斗 HUD 根容器（全屏透传触摸，不阻挡摇杆/跳跃/相机）
  local panelCombatHud = world:CreateUnit("EUILayout", {
    Parent              = rootNode,
    Name                = "panel_combatHud",
    Position            = UiStyle.ToVector2(api, layout.sw * 0.5, layout.sh * 0.5),
    Size                = UiStyle.ToVector2(api, layout.sw, layout.sh),
    Visible             = true,
    TouchEnabled        = false,
    SwallowTouchEnabled = false,
    LocalZOrder         = 10,
  })
  self.nodes.panel_combatHud = panelCombatHud

  -- 2. 顶部中央：主血条 + 无敌护盾叠加条 + 等级/击杀/榜首摘要
  local topW, topH = hud.topPanelSize.w, hud.topPanelSize.h
  local topInnerW, topInnerH = topW - 6 * scale, topH - 6 * scale
  local hpW, hpH = hud.hpBarSize.w, hud.hpBarSize.h

  local panelTopOuter = create_image(world, api, {
    parent       = panelCombatHud,
    name         = "panel_topBarOuter",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.WOOD_OUTER_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = hud.topCenterPos.x,
    y            = hud.topCenterPos.y,
    w            = topW,
    h            = topH,
    touchEnabled = false,
    zOrder       = 10,
  })
  local panelTopInner = create_image(world, api, {
    parent       = panelTopOuter,
    name         = "panel_topBarInner",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.WOOD_MID_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = topW * 0.5,
    y            = topH * 0.5,
    w            = topInnerW,
    h            = topInnerH,
    touchEnabled = false,
  })
  local imgHpBg = create_image(world, api, {
    parent       = panelTopInner,
    name         = "img_hpBg",
    image        = STYLE.ASSET_HP_BG,
    color        = STYLE.HP_BG_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = topInnerW * 0.5,
    y            = topInnerH - hpH * 0.5 - 8 * scale,
    w            = hpW,
    h            = hpH,
    touchEnabled = false,
  })

  -- Ghost Bar：严格位于实血条下方，只露出扣血残影部分
  local barHpGhostDesc = {
    Parent       = imgHpBg,
    Name         = "bar_hpGhost",
    Image        = STYLE.ASSET_HP_FILL,
    Anchor       = UiStyle.ToVector2(api, 0, 0),
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, hpW, hpH),
    Percent      = 100,
    Color        = UiStyle.ToColor(api, COLOR.HP_GHOST),
    TouchEnabled = false,
    LocalZOrder  = 1,
  }
  if progressNormal ~= nil then
    barHpGhostDesc.Direction = progressNormal
  end
  local barHpGhost = world:CreateUnit("EUILoadingBar", barHpGhostDesc)

  local barHpDesc = {
    Parent       = imgHpBg,
    Name         = "bar_hp",
    Image        = STYLE.ASSET_HP_FILL,
    Anchor       = UiStyle.ToVector2(api, 0, 0),
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, hpW, hpH),
    Percent      = 100,
    Color        = UiStyle.ToColor(api, STYLE.HP_FILL_COLOR),
    TouchEnabled = false,
    LocalZOrder  = 2,
  }
  if progressNormal ~= nil then
    barHpDesc.Direction = progressNormal
  end
  local barHp = world:CreateUnit("EUILoadingBar", barHpDesc)

  local barShieldDesc = {
    Parent       = imgHpBg,
    Name         = "bar_shieldOverlay",
    Image        = STYLE.ASSET_HP_FILL,
    Anchor       = UiStyle.ToVector2(api, 0, 0),
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, hpW, hpH),
    Percent      = 0,
    Color        = UiStyle.ToColor(api, STYLE.SHIELD_GOLD_COLOR),
    Opacity      = 0.55,
    Visible      = false,
    TouchEnabled = false,
    LocalZOrder  = 3,
  }
  if progressNormal ~= nil then
    barShieldDesc.Direction = progressNormal
  end
  local barShield = world:CreateUnit("EUILoadingBar", barShieldDesc)

  local labelHp = UiStyle.CreateLabel(world, {
    parent         = imgHpBg,
    name           = "label_hp",
    text           = "HP 100/100",
    x              = hpW * 0.5,
    y              = hpH * 0.5,
    w              = hpW,
    h              = hpH,
    fontSize       = scale_font(STYLE.FONT_HUD_NUM, scale),
    textColor      = STYLE.PARCHMENT_BG_COLOR,
    outlineEnabled = true,
    outlineColor   = STYLE.BORDER_DARK_COLOR,
    outlineWidth   = 2,
    touchEnabled   = false,
    zOrder         = 4,
  }, api)

  -- 血量增减跳字提示（固定在血条右上角，受击显示 -XX 红字，回血显示 +XX 绿字）
  local labelHpDelta = UiStyle.CreateLabel(world, {
    parent         = panelTopOuter,
    name           = "label_hpDelta",
    text           = "",
    x              = topW - 72 * scale,
    y              = topH + 14 * scale,
    w              = 144 * scale,
    h              = 36 * scale,
    fontSize       = scale_font(STYLE.FONT_BODY, scale),
    textColor      = COLOR.FCT_VICTIM,
    hAlign         = hAlignRight,
    outlineEnabled = true,
    outlineColor   = FCT_OUTLINE_COLOR,
    outlineWidth   = 2,
    visible        = false,
    opacity        = 0.0,
    touchEnabled   = false,
    zOrder         = 8,
  }, api)

  local labelTopSummary = UiStyle.CreateLabel(world, {
    parent       = panelTopInner,
    name         = "label_topSummary",
    text         = "Lv.1 (10攻/耐) · 击杀 0",
    x            = topInnerW * 0.5 - 46 * scale,
    y            = 20 * scale,
    w            = topInnerW - 116 * scale,
    h            = 30 * scale,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hAlignLeft,
    touchEnabled = false,
  }, api)

  local badgeLeaderTop = create_image(world, api, {
    parent       = panelTopInner,
    name         = "badge_leaderTop",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.LEADER_RED_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = topInnerW - 56 * scale,
    y            = 20 * scale,
    w            = 96 * scale,
    h            = 30 * scale,
    visible      = false,
    touchEnabled = false,
    zOrder       = 2,
  })
  create_image(world, api, {
    parent       = badgeLeaderTop,
    name         = "img_leaderCrown",
    image        = STYLE.ASSET_CROWN,
    x            = 16 * scale,
    y            = 15 * scale,
    w            = 20 * scale,
    h            = 20 * scale,
    touchEnabled = false,
  })
  UiStyle.CreateLabel(world, {
    parent       = badgeLeaderTop,
    name         = "label_leaderTag",
    text         = "榜首",
    x            = 60 * scale,
    y            = 15 * scale,
    w            = 60 * scale,
    h            = 28 * scale,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.PARCHMENT_BG_COLOR,
    touchEnabled = false,
  }, api)

  self.nodes.panel_topBarOuter = panelTopOuter
  self.nodes.panel_topBarInner = panelTopInner
  self.nodes.bar_hpGhost = barHpGhost
  self.nodes.bar_hp = barHp
  self.nodes.bar_shieldOverlay = barShield
  self.nodes.label_hp = labelHp
  self.nodes.label_hpDelta = labelHpDelta
  self.nodes.label_topSummary = labelTopSummary
  self.nodes.badge_leaderTop = badgeLeaderTop

  self.cache.hpGhostPercent = 100
  self.cache.hpPercent = 100
  self.cache.hpText = "HP 100/100"
  self.cache.hpOuterColor = color_key(STYLE.WOOD_OUTER_COLOR)
  self.cache.hpDeltaVisible = false
  self.cache.hpDeltaText = ""
  self.cache.hpDeltaOpacity = 0.0
  self.cache.hpDeltaColor = color_key(COLOR.FCT_VICTIM)
  self.cache.shieldBarVisible = false
  self.cache.shieldBarPercent = 0
  self.cache.topSummaryText = "Lv.1 (10攻/耐) · 击杀 0"
  self.cache.leaderBadgeVisible = false

  -- 3. Exp 2 = 2B：中上主血条下方 8 个独立刀槽灯 + 0 刀 3s 扇形重铸环
  local bw, bh = hud.bladeSlotsSize.w, hud.bladeSlotsSize.h
  local bInnerW, bInnerH = bw - 6 * scale, bh - 6 * scale

  local panelBladeOuter = create_image(world, api, {
    parent       = panelCombatHud,
    name         = "panel_bladeSlotsOuter",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.WOOD_OUTER_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = hud.bladeSlotsCenter.x,
    y            = hud.bladeSlotsCenter.y,
    w            = bw,
    h            = bh,
    touchEnabled = false,
    zOrder       = 10,
  })
  local panelBladeSlots = create_image(world, api, {
    parent       = panelBladeOuter,
    name         = "panel_bladeSlots",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.WOOD_MID_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = bw * 0.5,
    y            = bh * 0.5,
    w            = bInnerW,
    h            = bInnerH,
    touchEnabled = false,
  })
  self.nodes.panel_bladeSlots = panelBladeSlots
  self.nodes.bladeSlots = {}
  self.nodes.bladeSlotLabels = {}

  local slotW = math.floor(38 * scale)
  local slotH = math.floor(38 * scale)
  local slotStep = math.floor(42 * scale)
  local slotStartX = 28 * scale
  for i = 1, MAX_BLADE_SLOTS do
    local slotName = "img_bladeSlot_" .. tostring(i)
    local isInitVisible = (i <= 3)
    local sx = slotStartX + (i - 1) * slotStep
    local slotImg = create_image(world, api, {
      parent       = panelBladeSlots,
      name         = slotName,
      image        = STYLE.ASSET_SOLID,
      color        = STYLE.SHIELD_GOLD_COLOR,
      stretchArea  = STYLE.SA_PANEL,
      x            = sx,
      y            = bInnerH * 0.5,
      w            = slotW,
      h            = slotH,
      visible      = isInitVisible,
      opacity      = 1.0,
      touchEnabled = false,
    })
    local slotLabel = UiStyle.CreateLabel(world, {
      parent       = slotImg,
      name         = "label_bladeSlot_" .. tostring(i),
      text         = tostring(i),
      x            = slotW * 0.5,
      y            = slotH * 0.5,
      w            = slotW,
      h            = slotH,
      fontSize     = scale_font(STYLE.FONT_MICRO, scale),
      textColor    = STYLE.TXT_INK_COLOR,
      touchEnabled = false,
    }, api)
    self.nodes[slotName] = slotImg
    self.nodes.bladeSlots[i] = slotImg
    self.nodes.bladeSlotLabels[i] = slotLabel
    self.cache["slotVis_" .. i] = isInitVisible
    self.cache["slotColor_" .. i] = color_key(STYLE.SHIELD_GOLD_COLOR)
    self.cache["slotOp_" .. i] = 1.0
    self.cache["slotTxt_" .. i] = tostring(i)
    self.cache["slotTxtColor_" .. i] = color_key(STYLE.TXT_INK_COLOR)
  end

  local labelBladeAlive = UiStyle.CreateLabel(world, {
    parent       = panelBladeSlots,
    name         = "label_bladeAlive",
    text         = "刀数 3/3",
    x            = bInnerW - 84 * scale,
    y            = bInnerH * 0.5,
    w            = 156 * scale,
    h            = bInnerH,
    fontSize     = scale_font(STYLE.FONT_BADGE, scale),
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hAlignRight,
    touchEnabled = false,
  }, api)
  self.nodes.label_bladeAlive = labelBladeAlive
  self.cache.bladeAliveText = "刀数 3/3"
  self.cache.bladeAliveVisible = true

  -- 0 刀保底重铸读条面板（30013 扇形进度 + 14118 维修图标 + 倒计时秒数）
  local ringSize = hud.reforgeRingSize
  local reforgeW = 128 * scale
  local reforgeH = math.max(bh + 6 * scale, ringSize + 8 * scale)
  local panelReforge = create_image(world, api, {
    parent       = panelCombatHud,
    name         = "panel_reforge",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.REFORGE_CRIMSON_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = hud.reforgeRingCenter.x,
    y            = hud.reforgeRingCenter.y,
    w            = reforgeW,
    h            = reforgeH,
    visible      = false,
    touchEnabled = false,
    zOrder       = 14,
  })
  local ringBg = create_image(world, api, {
    parent       = panelReforge,
    name         = "img_reforgeRingBg",
    image        = STYLE.ASSET_RING_BG,
    x            = ringSize * 0.5 + 8 * scale,
    y            = reforgeH * 0.5,
    w            = ringSize,
    h            = ringSize,
    touchEnabled = false,
  })
  local ringDesc = {
    Parent       = ringBg,
    Name         = "ring_reforge",
    Image        = STYLE.ASSET_RING_FILL,
    Anchor       = UiStyle.ToVector2(api, 0, 0),
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, ringSize, ringSize),
    Percent      = 0,
    Color        = UiStyle.ToColor(api, STYLE.SHIELD_GOLD_COLOR),
    TouchEnabled = false,
    LocalZOrder  = 1,
  }
  if progressNormal ~= nil then
    ringDesc.Direction = progressNormal
  end
  local ringReforge = world:CreateUnit("EUIProgressTimer", ringDesc)
  create_image(world, api, {
    parent       = ringBg,
    name         = "img_reforgeIcon",
    image        = UiStyle.CONTROL_META.reforge.icon,
    x            = ringSize * 0.5,
    y            = ringSize * 0.5,
    w            = ringSize * 0.56,
    h            = ringSize * 0.56,
    touchEnabled = false,
    zOrder       = 2,
  })
  local labelReforge = UiStyle.CreateLabel(world, {
    parent       = panelReforge,
    name         = "label_reforge",
    text         = "3.0s",
    x            = ringSize + 40 * scale,
    y            = reforgeH * 0.5,
    w            = reforgeW - ringSize - 12 * scale,
    h            = reforgeH,
    fontSize     = scale_font(STYLE.FONT_BADGE, scale),
    textColor    = STYLE.PARCHMENT_BG_COLOR,
    touchEnabled = false,
    zOrder       = 2,
  }, api)
  -- 循环危机提醒特效（整数 EffectId = 4）
  local fxReforge = world:CreateUnit("EUIEffect", {
    Parent   = panelReforge,
    Name     = "fx_reforgeWarn",
    Position = UiStyle.ToVector2(api, ringSize * 0.5 + 8 * scale, reforgeH * 0.5),
    Size     = UiStyle.ToVector2(api, ringSize * 1.25, ringSize * 1.25),
    EffectId = STYLE.EFFECT_WARN_LOOP,
    LoopPlay = true,
    Visible  = false,
  })
  self.nodes.panel_reforge = panelReforge
  self.nodes.ring_reforge = ringReforge
  self.nodes.label_reforge = labelReforge
  self.nodes.fx_reforgeWarn = fxReforge
  self.cache.reforgeVisible = false
  self.cache.reforgePercent = 0
  self.cache.reforgeText = "3.0s"

  -- 4. 控制状态独立倒计时徽标：panel_ctrlShield / panel_ctrlStun / panel_ctrlSlow
  local ctrlW = 196 * scale
  local ctrlH = 40 * scale
  local ctrlY = hud.statusRowCenter.y
  local ctrlShield = build_control_pill(world, api, panelCombatHud, "panel_ctrlShield", UiStyle.CONTROL_META.shield, hud.statusRowCenter.x - ctrlW - 10 * scale, ctrlY, ctrlW, ctrlH, scale)
  local ctrlStun   = build_control_pill(world, api, panelCombatHud, "panel_ctrlStun",   UiStyle.CONTROL_META.stun,   hud.statusRowCenter.x,                     ctrlY, ctrlW, ctrlH, scale)
  local ctrlSlow   = build_control_pill(world, api, panelCombatHud, "panel_ctrlSlow",   UiStyle.CONTROL_META.slow,   hud.statusRowCenter.x + ctrlW + 10 * scale, ctrlY, ctrlW, ctrlH, scale)

  self.nodes.panel_ctrlShield = ctrlShield.root
  self.nodes.label_ctrlShield = ctrlShield.label
  self.nodes.panel_ctrlStun   = ctrlStun.root
  self.nodes.label_ctrlStun   = ctrlStun.label
  self.nodes.panel_ctrlSlow   = ctrlSlow.root
  self.nodes.label_ctrlSlow   = ctrlSlow.label
  self.cache.ctrlShieldVisible = false
  self.cache.ctrlStunVisible = false
  self.cache.ctrlSlowVisible = false

  -- 5. 右侧可收放技能板（迷你榜下方 2x3 网格 + 独立收起/展开按钮，默认展开 D6=A）
  local toggleW = hud.statsToggleSize.w
  local toggleH = hud.statsToggleSize.h
  local statsToggleHandle = UiStyle.CreateColorBtn(world, {
    parent       = panelCombatHud,
    name         = "btn_statsToggle",
    x            = hud.statsToggleCenter.x,
    y            = hud.statsToggleCenter.y,
    w            = toggleW,
    h            = toggleH,
    color        = STYLE.WOOD_MID_COLOR,
    pressColor   = STYLE.PARCHMENT_INSET_COLOR,
    text         = "属性面板 ▲",
    textColor    = STYLE.TXT_INK_COLOR,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    stretchArea  = STYLE.SA_PANEL,
    touchEnabled = true,
    swallowTouch = true,
    zOrder       = 12,
    onClick      = function()
      self:ToggleStatsExpanded()
    end,
  }, api)
  for _, c in ipairs(statsToggleHandle.conns) do
    self.conns[#self.conns + 1] = c
  end
  self.nodes.btn_statsToggle = statsToggleHandle.root
  self.nodes.label_statsToggle = statsToggleHandle.label

  local gridW = hud.statsPanelSize.w
  local gridH = hud.statsPanelSize.h
  local gridPad = hud.statsGridPad or (8 * scale)
  local gridGapX = hud.statsGridGapX or (8 * scale)
  local gridGapY = hud.statsGridGapY or (8 * scale)
  local statW = hud.statsItemSize.w
  local statH = hud.statsItemSize.h

  local panelStatsGrid = create_image(world, api, {
    parent       = panelCombatHud,
    name         = "panel_statsGrid",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.WOOD_OUTER_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = hud.statsPanelCenter.x,
    y            = hud.statsPanelCenter.y,
    w            = gridW,
    h            = gridH,
    visible      = true,
    touchEnabled = false,
    zOrder       = 11,
  })
  self.nodes.panel_statsGrid = panelStatsGrid
  self.cache.statsExpanded = true
  self.cache.statsToggleText = "属性面板 ▲"

  self.nodes.statPanels = {}
  self.nodes.statLabels = {}
  self.nodes.statCapBadges = {}

  for idx, meta in ipairs(UiStyle.STAT_META) do
    local colIdx = (idx - 1) % 2
    local rowIdx = math.floor((idx - 1) / 2)
    local sx = gridPad + colIdx * (statW + gridGapX) + statW * 0.5
    local sy = gridH - gridPad - rowIdx * (statH + gridGapY) - statH * 0.5
    local pName = "panel_stat_" .. meta.key
    local outer = create_image(world, api, {
      parent       = panelStatsGrid,
      name         = pName,
      image        = STYLE.ASSET_SOLID,
      color        = STYLE.WOOD_OUTER_COLOR,
      stretchArea  = STYLE.SA_PANEL,
      x            = sx,
      y            = sy,
      w            = statW,
      h            = statH,
      touchEnabled = false,
      zOrder       = 1,
    })
    local innerW = statW - 4 * scale
    local innerH = statH - 4 * scale
    local inner = create_image(world, api, {
      parent       = outer,
      name         = pName .. "_inner",
      image        = STYLE.ASSET_SOLID,
      color        = STYLE.PARCHMENT_BG_COLOR,
      stretchArea  = STYLE.SA_PANEL,
      x            = statW * 0.5,
      y            = statH * 0.5,
      w            = innerW,
      h            = innerH,
      touchEnabled = false,
    })
    local iconSz = math.floor(26 * scale)
    create_image(world, api, {
      parent       = inner,
      name         = "img_statIcon_" .. meta.key,
      image        = meta.icon,
      x            = iconSz * 0.5 + 8 * scale,
      y            = innerH - iconSz * 0.5 - 6 * scale,
      w            = iconSz,
      h            = iconSz,
      touchEnabled = false,
    })
    UiStyle.CreateLabel(world, {
      parent       = inner,
      name         = "label_statName_" .. meta.key,
      text         = meta.shortLabel,
      x            = iconSz + 52 * scale,
      y            = innerH - iconSz * 0.5 - 6 * scale,
      w            = innerW - iconSz - 16 * scale,
      h            = 26 * scale,
      fontSize     = scale_font(STYLE.FONT_MICRO, scale),
      textColor    = STYLE.TXT_MUTED_COLOR,
      hAlign       = hAlignLeft,
      touchEnabled = false,
    }, api)
    local valLabel = UiStyle.CreateLabel(world, {
      parent       = inner,
      name         = "label_stat_" .. meta.key,
      text         = meta.shortLabel,
      x            = innerW * 0.5 + 4 * scale,
      y            = 20 * scale,
      w            = innerW - 14 * scale,
      h            = 30 * scale,
      fontSize     = scale_font(STYLE.FONT_BADGE, scale),
      textColor    = STYLE.TXT_INK_COLOR,
      hAlign       = hAlignLeft,
      touchEnabled = false,
    }, api)
    local capW = 54 * scale
    local capH = 24 * scale
    local capBadge = create_image(world, api, {
      parent       = inner,
      name         = "badge_statCap_" .. meta.key,
      image        = STYLE.ASSET_SOLID,
      color        = STYLE.CAP_BADGE_COLOR,
      stretchArea  = STYLE.SA_PANEL,
      x            = innerW - capW * 0.5 - 4 * scale,
      y            = innerH - capH * 0.5 - 4 * scale,
      w            = capW,
      h            = capH,
      visible      = false,
      touchEnabled = false,
      zOrder       = 2,
    })
    UiStyle.CreateLabel(world, {
      parent       = capBadge,
      name         = "label_statCap_" .. meta.key,
      text         = "MAX",
      x            = capW * 0.5,
      y            = capH * 0.5,
      w            = capW,
      h            = capH,
      fontSize     = scale_font(STYLE.FONT_MICRO, scale),
      textColor    = STYLE.PARCHMENT_BG_COLOR,
      touchEnabled = false,
    }, api)

    self.nodes[pName] = outer
    self.nodes.statPanels[meta.key] = outer
    self.nodes.statLabels[meta.key] = valLabel
    self.nodes.statCapBadges[meta.key] = capBadge
    self.cache["statText_" .. meta.key] = meta.shortLabel
    self.cache["statCap_" .. meta.key] = false
    self.cache["statOuter_" .. meta.key] = color_key(STYLE.WOOD_OUTER_COLOR)
  end

  -- 6. 放大主动道具实木格（164x164px，避开跳跃键、RollButton 与展开态技能板）
  local itemW, itemH = hud.useItemSize.w, hud.useItemSize.h
  local btnUseHeldItem = world:CreateUnit("EUIButton", {
    Parent              = panelCombatHud,
    Name                = "btn_useHeldItem",
    NormalImage         = STYLE.ASSET_SLOT_WOOD_BG,
    PressImage          = STYLE.ASSET_SLOT_WOOD_BG,
    DisableImage        = STYLE.ASSET_SLOT_WOOD_BG,
    StretchArea         = UiStyle.ToVector4(api, STYLE.SA_CARD),
    ButtonNormalColor   = UiStyle.ToColor(api, BTN_WHITE_TINT),
    ButtonPressColor    = UiStyle.ToColor(api, BTN_PRESS_TINT),
    ButtonDisableColor  = UiStyle.ToColor(api, STYLE.BTN_DISABLED_BG_COLOR),
    Disabled            = true,
    Position            = UiStyle.ToVector2(api, hud.useItemCenter.x, hud.useItemCenter.y),
    Size                = UiStyle.ToVector2(api, itemW, itemH),
    Opacity             = 0.78,
    TouchEnabled        = true,
    SwallowTouchEnabled = true,
    LocalZOrder         = 15,
  })
  create_image(world, api, {
    parent       = btnUseHeldItem,
    name         = "img_heldItemBorder",
    image        = STYLE.ASSET_SLOT_WOOD_BDR,
    stretchArea  = STYLE.SA_CARD,
    x            = itemW * 0.5,
    y            = itemH * 0.5,
    w            = itemW,
    h            = itemH,
    touchEnabled = false,
    zOrder       = 2,
  })
  local imgHeldItemIcon = create_image(world, api, {
    parent       = btnUseHeldItem,
    name         = "img_heldItemIcon",
    image        = STYLE.ASSET_SOLID,
    x            = itemW * 0.5,
    y            = itemH * 0.58,
    w            = itemW * 0.52,
    h            = itemH * 0.52,
    visible      = false,
    opacity      = 0.45,
    touchEnabled = false,
    zOrder       = 1,
  })
  local labelHeldItem = UiStyle.CreateLabel(world, {
    parent       = btnUseHeldItem,
    name         = "label_heldItem",
    text         = "无道具",
    x            = itemW * 0.5,
    y            = itemH * 0.19,
    w            = itemW - 10 * scale,
    h            = 34 * scale,
    fontSize     = scale_font(STYLE.FONT_BODY, scale),
    textColor    = STYLE.BTN_DISABLED_TXT_COLOR,
    touchEnabled = false,
    zOrder       = 3,
  }, api)
  local keyBadgeW, keyBadgeH = 48 * scale, 28 * scale
  local badgeHeldKey = create_image(world, api, {
    parent       = btnUseHeldItem,
    name         = "badge_heldKey",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.BORDER_DARK_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = itemW - keyBadgeW * 0.5 - 6 * scale,
    y            = itemH - keyBadgeH * 0.5 - 6 * scale,
    w            = keyBadgeW,
    h            = keyBadgeH,
    touchEnabled = false,
    zOrder       = 4,
  })
  UiStyle.CreateLabel(world, {
    parent       = badgeHeldKey,
    name         = "label_heldKey",
    text         = "[E]",
    x            = keyBadgeW * 0.5,
    y            = keyBadgeH * 0.5,
    w            = keyBadgeW,
    h            = keyBadgeH,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.SHIELD_GOLD_COLOR,
    touchEnabled = false,
  }, api)

  local lockBadgeW, lockBadgeH = 112 * scale, 28 * scale
  local badgeHeldLock = create_image(world, api, {
    parent       = btnUseHeldItem,
    name         = "badge_heldLock",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.REFORGE_CRIMSON_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = itemW * 0.5,
    y            = 6 * scale,
    w            = lockBadgeW,
    h            = lockBadgeH,
    visible      = false,
    touchEnabled = false,
    zOrder       = 5,
  })
  UiStyle.CreateLabel(world, {
    parent       = badgeHeldLock,
    name         = "label_heldLock",
    text         = "眩晕禁用",
    x            = lockBadgeW * 0.5,
    y            = lockBadgeH * 0.5,
    w            = lockBadgeW,
    h            = lockBadgeH,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.PARCHMENT_BG_COLOR,
    touchEnabled = false,
  }, api)

  connect_signal(btnUseHeldItem.OnClicked, function(player)
    if self.ctx and self.ctx.onUseHeldItem then
      pcall(self.ctx.onUseHeldItem, player)
    end
  end, self.conns)

  self.nodes.btn_useHeldItem = btnUseHeldItem
  self.nodes.img_heldItemIcon = imgHeldItemIcon
  self.nodes.label_heldItem = labelHeldItem
  self.nodes.badge_heldLock = badgeHeldLock
  self.cache.useItemDisabled = true
  self.cache.useItemOpacity = 0.78
  self.cache.heldItemIconVisible = false
  self.cache.heldItemIconUri = ""
  self.cache.heldItemIconOpacity = 0.45
  self.cache.heldItemText = "无道具"
  self.cache.heldItemTextColor = color_key(STYLE.BTN_DISABLED_TXT_COLOR)
  self.cache.heldLockVisible = false

  -- 7. 必选 3 = A：右上角常驻迷你前 3 名榜 + 本人排名/击杀摘要（整卡可点击唤起四榜）
  local mbW, mbH = hud.miniBoardSize.w, hud.miniBoardSize.h
  local mbInnerW, mbInnerH = mbW - 6 * scale, mbH - 6 * scale
  local panelMiniBoard = create_image(world, api, {
    parent       = panelCombatHud,
    name         = "panel_miniBoard",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.WOOD_OUTER_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = hud.miniBoardCenter.x,
    y            = hud.miniBoardCenter.y,
    w            = mbW,
    h            = mbH,
    touchEnabled = false,
    zOrder       = 12,
  })

  local openBoardsBtnHandle = UiStyle.CreateColorBtn(world, {
    parent       = panelMiniBoard,
    name         = "btn_openBoards",
    x            = mbW * 0.5,
    y            = mbH * 0.5,
    w            = mbInnerW,
    h            = mbInnerH,
    color        = STYLE.WOOD_MID_COLOR,
    pressColor   = STYLE.PARCHMENT_INSET_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    touchEnabled = true,
    swallowTouch = true,
    onClick      = function()
      if self.ctx and self.ctx.onOpenLeaderboards then
        pcall(self.ctx.onOpenLeaderboards)
      end
    end,
  }, api)
  for _, c in ipairs(openBoardsBtnHandle.conns) do
    self.conns[#self.conns + 1] = c
  end
  local btnOpenBoards = openBoardsBtnHandle.root

  create_image(world, api, {
    parent       = btnOpenBoards,
    name         = "img_miniTrophy",
    image        = STYLE.ASSET_TROPHY,
    x            = 18 * scale,
    y            = mbInnerH - 18 * scale,
    w            = 22 * scale,
    h            = 22 * scale,
    touchEnabled = false,
  })
  UiStyle.CreateLabel(world, {
    parent       = btnOpenBoards,
    name         = "label_miniTitle",
    text         = "人屠榜 Top3",
    x            = 118 * scale,
    y            = mbInnerH - 18 * scale,
    w            = 168 * scale,
    h            = 26 * scale,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hAlignLeft,
    touchEnabled = false,
  }, api)
  UiStyle.CreateLabel(world, {
    parent       = btnOpenBoards,
    name         = "label_miniOpenHint",
    text         = "四榜 ▶",
    x            = mbInnerW - 44 * scale,
    y            = mbInnerH - 18 * scale,
    w            = 80 * scale,
    h            = 26 * scale,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.BTN_CTA_BLUE_COLOR,
    hAlign       = hAlignRight,
    touchEnabled = false,
  }, api)

  self.nodes.panel_miniBoard = panelMiniBoard
  self.nodes.btn_openBoards = btnOpenBoards
  for i = 1, 3 do
    local rowName = "label_miniRow_" .. tostring(i)
    local initText = (i == 1) and "#1 暂无榜首" or ("#" .. tostring(i) .. " --")
    local rowLabel = UiStyle.CreateLabel(world, {
      parent       = btnOpenBoards,
      name         = rowName,
      text         = initText,
      x            = mbInnerW * 0.5,
      y            = mbInnerH - (22 + i * 26) * scale,
      w            = mbInnerW - 16 * scale,
      h            = 25 * scale,
      fontSize     = scale_font(STYLE.FONT_MICRO, scale),
      textColor    = STYLE.TXT_INK_COLOR,
      hAlign       = hAlignLeft,
      touchEnabled = false,
    }, api)
    self.nodes[rowName] = rowLabel
    self.cache[rowName] = initText
    self.cache[rowName .. "_color"] = color_key(STYLE.TXT_INK_COLOR)
  end

  local bgMiniSelf = create_image(world, api, {
    parent       = btnOpenBoards,
    name         = "bg_miniSelf",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.ROW_SELF_BG_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = mbInnerW * 0.5,
    y            = 18 * scale,
    w            = mbInnerW - 10 * scale,
    h            = 30 * scale,
    touchEnabled = false,
  })
  local labelMiniSelf = UiStyle.CreateLabel(world, {
    parent       = bgMiniSelf,
    name         = "label_miniSelf",
    text         = "我的排名: 暂无",
    x            = (mbInnerW - 10 * scale) * 0.5,
    y            = 15 * scale,
    w            = mbInnerW - 18 * scale,
    h            = 28 * scale,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hAlignLeft,
    touchEnabled = false,
  }, api)
  self.nodes.label_miniSelf = labelMiniSelf
  self.cache.miniSelfText = "我的排名: 暂无"

  -- 8. 高优 FX 轻播报条（panel_fxBanner / label_fxBanner，初始隐藏）
  local fxW, fxH = hud.fxBannerSize.w, hud.fxBannerSize.h
  local panelFxBanner = create_image(world, api, {
    parent       = panelCombatHud,
    name         = "panel_fxBanner",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.WOOD_OUTER_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = hud.fxBannerCenter.x,
    y            = hud.fxBannerCenter.y,
    w            = fxW,
    h            = fxH,
    visible      = false,
    touchEnabled = false,
    zOrder       = 30,
  })
  local fxInner = create_image(world, api, {
    parent       = panelFxBanner,
    name         = "panel_fxBannerInner",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.PARCHMENT_BG_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = fxW * 0.5,
    y            = fxH * 0.5,
    w            = fxW - 6 * scale,
    h            = fxH - 6 * scale,
    touchEnabled = false,
  })
  local fxTagW = 54 * scale
  local badgeFxTag = create_image(world, api, {
    parent       = fxInner,
    name         = "badge_fxBannerTag",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.CAP_BADGE_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = fxTagW * 0.5 + 8 * scale,
    y            = (fxH - 6 * scale) * 0.5,
    w            = fxTagW,
    h            = 24 * scale,
    touchEnabled = false,
  })
  local labelFxTag = UiStyle.CreateLabel(world, {
    parent       = badgeFxTag,
    name         = "label_fxBannerTag",
    text         = "播报",
    x            = fxTagW * 0.5,
    y            = 12 * scale,
    w            = fxTagW,
    h            = 22 * scale,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.PARCHMENT_BG_COLOR,
    touchEnabled = false,
  }, api)
  local labelFxBanner = UiStyle.CreateLabel(world, {
    parent       = fxInner,
    name         = "label_fxBanner",
    text         = "",
    x            = (fxW - 6 * scale + fxTagW + 10 * scale) * 0.5,
    y            = (fxH - 6 * scale) * 0.5,
    w            = fxW - fxTagW - 28 * scale,
    h            = fxH - 8 * scale,
    fontSize     = scale_font(STYLE.FONT_BADGE, scale),
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hAlignLeft,
    touchEnabled = false,
  }, api)
  self.nodes.panel_fxBanner = panelFxBanner
  self.nodes.badge_fxBannerTag = badgeFxTag
  self.nodes.label_fxBannerTag = labelFxTag
  self.nodes.label_fxBanner = labelFxBanner
  self.cache.fxBannerVisible = false
  self.cache.fxBannerText = ""
  self.cache.fxBannerTag = "播报"
  self.cache.fxBannerTagColor = color_key(STYLE.CAP_BADGE_COLOR)

  -- 9. 榜首追踪方向箭（挂在 rootNode 上，避免父节点影响旋转与生命周期清理）
  local arrowSz = 42 * scale
  local imgLeaderArrow = create_image(world, api, {
    parent       = rootNode,
    name         = "img_leaderArrow",
    image        = STYLE.ASSET_ARROW,
    color        = STYLE.LEADER_RED_COLOR,
    x            = layout.sw * 0.5,
    y            = layout.topSafeY - 36 * scale,
    w            = arrowSz,
    h            = arrowSz,
    visible      = false,
    opacity      = 0.0,
    rotation     = 0,
    touchEnabled = false,
    zOrder       = 25,
  })
  local distPillW, distPillH = 68 * scale, 22 * scale
  local bgLeaderArrowDist = create_image(world, api, {
    parent       = rootNode,
    name         = "bg_leaderArrowDist",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.LEADER_RED_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = layout.sw * 0.5,
    y            = layout.topSafeY - 64 * scale,
    w            = distPillW,
    h            = distPillH,
    visible      = false,
    opacity      = 0.0,
    touchEnabled = false,
    zOrder       = 25,
  })
  local labelLeaderArrowDist = UiStyle.CreateLabel(world, {
    parent       = bgLeaderArrowDist,
    name         = "label_leaderArrowDist",
    text         = "0m",
    x            = distPillW * 0.5,
    y            = distPillH * 0.5,
    w            = distPillW,
    h            = distPillH,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.PARCHMENT_BG_COLOR,
    touchEnabled = false,
  }, api)

  self.nodes.img_leaderArrow = imgLeaderArrow
  self.nodes.bg_leaderArrowDist = bgLeaderArrowDist
  self.nodes.label_leaderArrowDist = labelLeaderArrowDist
  self.cache.arrowVisible = false
  self.cache.arrowOpacity = 0.0
  self.cache.arrowRotation = 0
  self.cache.arrowPos = { x = layout.sw * 0.5, y = layout.topSafeY - 36 * scale }
  self.cache.arrowDistPos = { x = layout.sw * 0.5, y = layout.topSafeY - 64 * scale }
  self.cache.arrowDistText = "0m"

  -- 10. 受击边缘红晕（4 条贴边全非交互纯色 EUIImage，不挡屏幕中央）
  local vignetteImg = (UiStyle.ASSET and UiStyle.ASSET.WHITE_PIXEL) or STYLE.ASSET_SOLID
  local vThick = math.max(16, floor(56 * scale + 0.5))
  local fullW, fullH = layout.sw, layout.sh
  self.nodes.img_hitVignetteTop = create_image(world, api, {
    parent       = panelCombatHud,
    name         = "img_hitVignetteTop",
    image        = vignetteImg,
    color        = COLOR.HIT_VIGNETTE,
    stretchArea  = STYLE.SA_PANEL,
    x            = fullW * 0.5,
    y            = fullH - vThick * 0.5,
    w            = fullW,
    h            = vThick,
    visible      = false,
    opacity      = 0.0,
    touchEnabled = false,
    zOrder       = 40,
  })
  self.nodes.img_hitVignetteBottom = create_image(world, api, {
    parent       = panelCombatHud,
    name         = "img_hitVignetteBottom",
    image        = vignetteImg,
    color        = COLOR.HIT_VIGNETTE,
    stretchArea  = STYLE.SA_PANEL,
    x            = fullW * 0.5,
    y            = vThick * 0.5,
    w            = fullW,
    h            = vThick,
    visible      = false,
    opacity      = 0.0,
    touchEnabled = false,
    zOrder       = 40,
  })
  self.nodes.img_hitVignetteLeft = create_image(world, api, {
    parent       = panelCombatHud,
    name         = "img_hitVignetteLeft",
    image        = vignetteImg,
    color        = COLOR.HIT_VIGNETTE,
    stretchArea  = STYLE.SA_PANEL,
    x            = vThick * 0.5,
    y            = fullH * 0.5,
    w            = vThick,
    h            = fullH,
    visible      = false,
    opacity      = 0.0,
    touchEnabled = false,
    zOrder       = 40,
  })
  self.nodes.img_hitVignetteRight = create_image(world, api, {
    parent       = panelCombatHud,
    name         = "img_hitVignetteRight",
    image        = vignetteImg,
    color        = COLOR.HIT_VIGNETTE,
    stretchArea  = STYLE.SA_PANEL,
    x            = fullW - vThick * 0.5,
    y            = fullH * 0.5,
    w            = vThick,
    h            = fullH,
    visible      = false,
    opacity      = 0.0,
    touchEnabled = false,
    zOrder       = 40,
  })
  for i = 1, #VIGNETTE_DIRS do
    local d = VIGNETTE_DIRS[i]
    self.cache[d.visKey] = false
    self.cache[d.opKey] = 0.0
  end

  -- 11. 定长对象池 Floating Combat Text (FCT)，Init 期一次性预建，运行期零 CreateUnit
  self.nodes.fctLabels = {}
  local fctW = math.max(120, floor(240 * scale + 0.5))
  local fctH = math.max(24, floor(48 * scale + 0.5))
  local fctInitFs = scale_font(26, scale)
  local fctInitColorKey = color_key(COLOR.FCT_ATTACK)
  local initX, initY = fullW * 0.5, fullH * 0.5
  for i = 1, FCT_POOL_SIZE do
    local fctName = "label_fct_" .. tostring(i)
    local fctNode = UiStyle.CreateLabel(world, {
      parent         = panelCombatHud,
      name           = fctName,
      text           = "",
      x              = initX,
      y              = initY,
      w              = fctW,
      h              = fctH,
      anchor         = { x = 0.5, y = 0.5 },
      fontSize       = fctInitFs,
      textColor      = COLOR.FCT_ATTACK,
      outlineEnabled = true,
      outlineColor   = FCT_OUTLINE_COLOR,
      outlineWidth   = 2,
      visible        = false,
      opacity        = 1.0,
      touchEnabled   = false,
      zOrder         = 45,
    }, api)
    self.nodes[fctName] = fctNode
    self.nodes.fctLabels[i] = fctNode
    self._fctSlots[i] = {
      node      = fctNode,
      active    = false,
      visible   = false,
      seq       = 0,
      spawnTime = 0.0,
      duration  = FCT_LIFETIME,
      baseX     = initX,
      baseY     = initY,
      driftX    = 0.0,
      riseY     = FCT_RISE_PIXELS * scale,
      posX      = initX,
      posY      = initY,
      opacity   = 1.0,
      text      = "",
      fontSize  = fctInitFs,
      colorKey  = fctInitColorKey,
    }
  end

  self.initialized = true
  return true
end

local function destroy_instance(self)
  if self.conns then
    for _, conn in ipairs(self.conns) do
      if conn and conn.Disconnect then
        pcall(function()
          conn:Disconnect()
        end)
      end
    end
  end

  local nodes = self.nodes
  if nodes then
    local topNodes = {
      nodes.panel_combatHud,
      nodes.img_leaderArrow,
      nodes.bg_leaderArrowDist,
    }
    for _, n in ipairs(topNodes) do
      if n and n.RemoveFromParent then
        pcall(function()
          n:RemoveFromParent()
        end)
      end
    end
  end

  self.initialized = false
  self.ctx = nil
  self.api = nil
  self.layout = nil
  self.nodes = {}
  self.cache = {}
  self.conns = {}
  self._tipLastAt = {}
  self._lastNow = nil
  self._localUserId = nil
  self._bannerExpireAt = nil
  self._bannerRemain = 0
  self._hpTargetPct = 100
  self._hpGhostPct = 100
  self._hpGhostHoldUntil = 0.0
  self._hpGhostInitialized = false
  self._lastHealthVal = nil
  self._hpFlashRemain = 0.0
  self._hpFlashKind = nil
  self._hpDeltaRemain = 0.0
  self._statsExpanded = true
  self._vignetteAlpha = 0.0
  self._vignetteBias = { top = 1.0, bottom = 1.0, left = 1.0, right = 1.0 }
  self._fctSlots = {}
  self._fctSeq = 0
  self.lastHudStats = nil
end

-- ============================================================================
-- 实例方法：UpdateHud / UpdateLeaderArrow / UpdateMiniBoard / PushFxEvent / Step
-- ============================================================================
local function update_hud_instance(self, hudStats, maskOverride, now)
  if not self.initialized or type(hudStats) ~= "table" then
    return
  end
  if is_finite_number(now) then
    self._lastNow = now
  end
  self.lastHudStats = hudStats

  local nodes = self.nodes
  local cache = self.cache
  local api = self.api
  local layout = self.layout
  local scale = layout.scale

  -- 1. 血条、Ghost Bar 延迟追赶与无敌护盾叠加条
  local health = max(0, to_finite(hudStats.health, 0))
  local maxHealth = max(1, to_finite(hudStats.maxHealth, 100))
  local hpPct = max(0, min(100, (health / maxHealth) * 100))
  set_percent(cache, "hpPercent", nodes.bar_hp, hpPct)

  local holdSeconds = COMBAT_JUICE.GHOST_BAR_HOLD_SECONDS or 0.28
  if not self._hpGhostInitialized then
    self._hpGhostInitialized = true
    self._hpTargetPct = hpPct
    self._hpGhostPct = hpPct
    self._hpGhostHoldUntil = self._lastNow or 0.0
    set_ghost_percent(cache, "hpGhostPercent", nodes.bar_hpGhost, hpPct, true)
  elseif hpPct < self._hpTargetPct then
    if self._hpGhostPct < self._hpTargetPct then
      self._hpGhostPct = self._hpTargetPct
      set_ghost_percent(cache, "hpGhostPercent", nodes.bar_hpGhost, self._hpGhostPct, true)
    end
    self._hpGhostHoldUntil = (self._lastNow or 0.0) + holdSeconds
    self._hpTargetPct = hpPct
  else
    self._hpTargetPct = hpPct
    if hpPct >= self._hpGhostPct then
      self._hpGhostPct = hpPct
      set_ghost_percent(cache, "hpGhostPercent", nodes.bar_hpGhost, hpPct, true)
    end
  end

  local hpCurInt = to_int(ceil(health), 0)
  local hpMaxInt = to_int(ceil(maxHealth), 100)
  if self._lastHealthVal ~= nil and hpCurInt ~= self._lastHealthVal then
    local diff = hpCurInt - self._lastHealthVal
    if diff < 0 then
      self._hpFlashRemain = HP_FLASH_DURATION
      self._hpFlashKind = "damage"
      self._hpDeltaRemain = HP_DELTA_DURATION
      set_color(cache, "hpOuterColor", nodes.panel_topBarOuter, COLOR.HP_FLASH_DAMAGE, api)
      set_text(cache, "hpDeltaText", nodes.label_hpDelta, str_format("-%d", -diff))
      set_color(cache, "hpDeltaColor", nodes.label_hpDelta, COLOR.FCT_VICTIM, api, "TextColor")
      set_opacity(cache, "hpDeltaOpacity", nodes.label_hpDelta, 1.0)
      set_visible(cache, "hpDeltaVisible", nodes.label_hpDelta, true)
    elseif diff > 0 then
      self._hpFlashRemain = HP_FLASH_DURATION
      self._hpFlashKind = "heal"
      self._hpDeltaRemain = HP_DELTA_DURATION
      set_color(cache, "hpOuterColor", nodes.panel_topBarOuter, COLOR.HP_FLASH_HEAL, api)
      set_text(cache, "hpDeltaText", nodes.label_hpDelta, str_format("+%d", diff))
      set_color(cache, "hpDeltaColor", nodes.label_hpDelta, COLOR.FCT_HEAL, api, "TextColor")
      set_opacity(cache, "hpDeltaOpacity", nodes.label_hpDelta, 1.0)
      set_visible(cache, "hpDeltaVisible", nodes.label_hpDelta, true)
    end
  end
  self._lastHealthVal = hpCurInt

  if cache._hpCur ~= hpCurInt or cache._hpMax ~= hpMaxInt then
    cache._hpCur = hpCurInt
    cache._hpMax = hpMaxInt
    set_text(cache, "hpText", nodes.label_hp, str_format("HP %d/%d", hpCurInt, hpMaxInt))
  end

  local shieldRemain = max(0, to_finite(hudStats.shieldRemain, 0))
  local shieldBarVisible = shieldRemain > 0
  set_visible(cache, "shieldBarVisible", nodes.bar_shieldOverlay, shieldBarVisible)
  if shieldBarVisible then
    local shieldPct = max(0, min(100, (shieldRemain / MAX_SHIELD_DURATION) * 100))
    set_percent(cache, "shieldBarPercent", nodes.bar_shieldOverlay, shieldPct)
  end

  local bladeLevel = to_int(hudStats.bladeLevel, 1)
  local bladeMaxDur = to_int(hudStats.bladeMaxDur, 10)
  local killCount = to_int(hudStats.killCount, 0)
  if cache._sumLv ~= bladeLevel or cache._sumDur ~= bladeMaxDur or cache._sumKill ~= killCount then
    cache._sumLv = bladeLevel
    cache._sumDur = bladeMaxDur
    cache._sumKill = killCount
    set_text(
      cache,
      "topSummaryText",
      nodes.label_topSummary,
      str_format("Lv.%d (%d攻/耐) · 击杀 %d", bladeLevel, bladeMaxDur, killCount)
    )
  end
  set_visible(cache, "leaderBadgeVisible", nodes.badge_leaderTop, hudStats.isLeader == true)

  -- 2. 2B 独立刀槽灯（1..10）与 0 刀 3s 扇形重铸读条
  local maxBlades = math.min(Config.MAX_BLADE_COUNT or MAX_BLADE_SLOTS, MAX_BLADE_SLOTS)
  local bladeCount = max(0, min(maxBlades, to_int(hudStats.bladeCount, 0)))
  local mask = maskOverride
  if mask == nil then
    mask = hudStats.mask
  end
  local aliveBladeCount
  if maskOverride ~= nil then
    -- 显式传入 maskOverride（如实时 B_Mask）时，优先按 maskOverride 逐位重算 aliveBladeCount
    local cnt = 0
    for slot = 0, bladeCount - 1 do
      if Geometry.is_slot_alive(mask, slot) then
        cnt = cnt + 1
      end
    end
    aliveBladeCount = cnt
  elseif hudStats.aliveBladeCount ~= nil then
    aliveBladeCount = max(0, min(bladeCount, to_int(hudStats.aliveBladeCount, 0)))
  elseif mask ~= nil then
    local cnt = 0
    for slot = 0, bladeCount - 1 do
      if Geometry.is_slot_alive(mask, slot) then
        cnt = cnt + 1
      end
    end
    aliveBladeCount = cnt
  else
    aliveBladeCount = bladeCount
  end
  if mask == nil then
    mask = (aliveBladeCount > 0) and Geometry.full_mask(aliveBladeCount) or 0
  end

  if cache._lastBladeCount ~= bladeCount or cache._lastBladeMask ~= mask then
    cache._lastBladeCount = bladeCount
    cache._lastBladeMask = mask
    local bladeSlots = nodes.bladeSlots
    local bladeSlotLabels = nodes.bladeSlotLabels
    for i = 1, MAX_BLADE_SLOTS do
      local slotNode = bladeSlots[i]
      local slotLbl = bladeSlotLabels[i]
      if i <= bladeCount then
        set_visible(cache, SLOT_VIS_KEYS[i], slotNode, true)
        local alive = Geometry.is_slot_alive(mask, i - 1)
        if alive then
          set_color(cache, SLOT_COLOR_KEYS[i], slotNode, STYLE.SHIELD_GOLD_COLOR, api)
          set_opacity(cache, SLOT_OP_KEYS[i], slotNode, 1.0)
          set_text(cache, SLOT_TXT_KEYS[i], slotLbl, SLOT_NUM_STRS[i])
          set_color(cache, SLOT_TXTCOLOR_KEYS[i], slotLbl, STYLE.TXT_INK_COLOR, api, "TextColor")
        else
          set_color(cache, SLOT_COLOR_KEYS[i], slotNode, STYLE.SLOT_RECESS_COLOR, api)
          set_opacity(cache, SLOT_OP_KEYS[i], slotNode, 0.55)
          set_text(cache, SLOT_TXT_KEYS[i], slotLbl, "✕")
          set_color(cache, SLOT_TXTCOLOR_KEYS[i], slotLbl, STYLE.TXT_MUTED_COLOR, api, "TextColor")
        end
      else
        set_visible(cache, SLOT_VIS_KEYS[i], slotNode, false)
      end
    end
  end

  local isDead = (hudStats.state == Config.PLAYER_STATE.DEAD)
  local reforgeRemain = max(0, to_finite(hudStats.reforgeRemain, 0))
  local showReforge = (not isDead) and (aliveBladeCount == 0) and (reforgeRemain > 0)
  local prevReforgeVisible = cache.reforgeVisible == true
  set_visible(cache, "reforgeVisible", nodes.panel_reforge, showReforge)
  if nodes.fx_reforgeWarn and showReforge ~= prevReforgeVisible then
    nodes.fx_reforgeWarn.Visible = showReforge
    if showReforge and nodes.fx_reforgeWarn.PlayAnimation then
      pcall(nodes.fx_reforgeWarn.PlayAnimation, nodes.fx_reforgeWarn)
    elseif (not showReforge) and nodes.fx_reforgeWarn.StopAnimation then
      pcall(nodes.fx_reforgeWarn.StopAnimation, nodes.fx_reforgeWarn)
    end
  end

  if showReforge then
    local ringPct = max(0, min(100, (reforgeRemain / REFORGE_DURATION) * 100))
    set_percent(cache, "reforgePercent", nodes.ring_reforge, ringPct)
    local refTenths = floor(reforgeRemain * 10 + 0.5)
    if cache._reforgeTenths ~= refTenths then
      cache._reforgeTenths = refTenths
      set_text(cache, "reforgeText", nodes.label_reforge, str_format("%.1fs", reforgeRemain))
    end
    set_visible(cache, "bladeAliveVisible", nodes.label_bladeAlive, false)
  else
    set_visible(cache, "bladeAliveVisible", nodes.label_bladeAlive, true)
    if cache._aliveBladeCnt ~= aliveBladeCount or cache._aliveBladeTot ~= bladeCount then
      cache._aliveBladeCnt = aliveBladeCount
      cache._aliveBladeTot = bladeCount
      set_text(cache, "bladeAliveText", nodes.label_bladeAlive, str_format("刀数 %d/%d", aliveBladeCount, bladeCount))
    end
  end

  -- 3. 控制状态独立倒计时（shield / stun / slow，零表分配）
  local stunRemain = max(0, to_finite(hudStats.stunRemain, 0))
  local slowRemain = max(0, to_finite(hudStats.slowRemain, 0))
  local ctrlCount = 0
  local c1k, c1n, c2k, c2n, c3k, c3n

  if shieldRemain > 0 then
    set_visible(cache, "ctrlShieldVisible", nodes.panel_ctrlShield, true)
    local st = floor(shieldRemain * 10 + 0.5)
    if cache._shieldTenths ~= st then
      cache._shieldTenths = st
      set_text(cache, "ctrlShieldText", nodes.label_ctrlShield, str_format("无敌 %.1fs", shieldRemain))
    end
    ctrlCount = 1
    c1k, c1n = "ctrlShieldPos", nodes.panel_ctrlShield
  else
    set_visible(cache, "ctrlShieldVisible", nodes.panel_ctrlShield, false)
  end

  if stunRemain > 0 then
    set_visible(cache, "ctrlStunVisible", nodes.panel_ctrlStun, true)
    local st = floor(stunRemain * 10 + 0.5)
    if cache._stunTenths ~= st then
      cache._stunTenths = st
      set_text(cache, "ctrlStunText", nodes.label_ctrlStun, str_format("眩晕禁动 %.1fs", stunRemain))
    end
    ctrlCount = ctrlCount + 1
    if ctrlCount == 1 then
      c1k, c1n = "ctrlStunPos", nodes.panel_ctrlStun
    else
      c2k, c2n = "ctrlStunPos", nodes.panel_ctrlStun
    end
  else
    set_visible(cache, "ctrlStunVisible", nodes.panel_ctrlStun, false)
  end

  if slowRemain > 0 then
    set_visible(cache, "ctrlSlowVisible", nodes.panel_ctrlSlow, true)
    local st = floor(slowRemain * 10 + 0.5)
    if cache._slowTenths ~= st then
      cache._slowTenths = st
      set_text(cache, "ctrlSlowText", nodes.label_ctrlSlow, str_format("减速-50%% %.1fs", slowRemain))
    end
    ctrlCount = ctrlCount + 1
    if ctrlCount == 1 then
      c1k, c1n = "ctrlSlowPos", nodes.panel_ctrlSlow
    elseif ctrlCount == 2 then
      c2k, c2n = "ctrlSlowPos", nodes.panel_ctrlSlow
    else
      c3k, c3n = "ctrlSlowPos", nodes.panel_ctrlSlow
    end
  else
    set_visible(cache, "ctrlSlowVisible", nodes.panel_ctrlSlow, false)
  end

  if ctrlCount > 0 then
    local stepX = 206 * scale
    local baseCenterX = layout.hud.statusRowCenter.x
    local ctrlY = layout.hud.statusRowCenter.y
    local halfSpan = (ctrlCount + 1) * 0.5
    set_position(cache, c1k, c1n, baseCenterX + (1 - halfSpan) * stepX, ctrlY, api)
    if ctrlCount >= 2 then
      set_position(cache, c2k, c2n, baseCenterX + (2 - halfSpan) * stepX, ctrlY, api)
    end
    if ctrlCount == 3 then
      set_position(cache, c3k, c3n, baseCenterX + (3 - halfSpan) * stepX, ctrlY, api)
    end
  end

  -- 4. 1A 左侧常驻 6 项成长微标（按数值脏检，零表/零冗余 string.format）
  local caps = hudStats.caps or EMPTY_CAPS
  local statLabels = nodes.statLabels
  local statCapBadges = nodes.statCapBadges
  local statPanels = nodes.statPanels

  if cache._statLv ~= bladeLevel then
    cache._statLv = bladeLevel
    set_text(cache, STAT_TEXT_KEYS.lv, statLabels.lv, str_format("Lv.%d", bladeLevel))
  end
  if cache._statCnt ~= bladeCount then
    cache._statCnt = bladeCount
    set_text(cache, STAT_TEXT_KEYS.cnt, statLabels.cnt, str_format("%d/%d", bladeCount, Config.MAX_BLADE_COUNT or MAX_BLADE_SLOTS))
  end
  local spdInt = to_round_int(hudStats.bladeSpeedDeg, 90)
  if cache._statSpd ~= spdInt then
    cache._statSpd = spdInt
    set_text(cache, STAT_TEXT_KEYS.spd, statLabels.spd, str_format("%d°", spdInt))
  end
  local lenVal = to_finite(hudStats.bladeLength, 3.0)
  local lenTenths = floor(lenVal * 10 + 0.5)
  if cache._statLen ~= lenTenths then
    cache._statLen = lenTenths
    set_text(cache, STAT_TEXT_KEYS.len, statLabels.len, str_format("%.1fm", lenVal))
  end
  local moveVal = to_finite(hudStats.walkSpeed, 6.0)
  local moveTenths = floor(moveVal * 10 + 0.5)
  if cache._statMove ~= moveTenths then
    cache._statMove = moveTenths
    set_text(cache, STAT_TEXT_KEYS.move, statLabels.move, str_format("%.1fm/s", moveVal))
  end
  if cache._statHp ~= hpMaxInt then
    cache._statHp = hpMaxInt
    set_text(cache, STAT_TEXT_KEYS.hp, statLabels.hp, tostring(hpMaxInt))
  end

  local statMeta = UiStyle.STAT_META
  for i = 1, #statMeta do
    local meta = statMeta[i]
    local k = meta.key
    local isCapped = caps[meta.capKey] == true
    set_visible(cache, STAT_CAP_KEYS[k], statCapBadges[k], isCapped)
    set_color(
      cache,
      STAT_OUTER_KEYS[k],
      statPanels[k],
      isCapped and STYLE.CAP_BADGE_COLOR or STYLE.WOOD_OUTER_COLOR,
      api
    )
  end

  -- 5. 4B 主动道具实木格（中文名 + 官方图标 + 眩晕/空置灰）
  local heldKey = hudStats.heldItem or ""
  local heldMeta = (heldKey ~= "") and UiStyle.HELD_ITEM_META[heldKey] or nil
  local isStunned = (hudStats.isStunned == true) or (stunRemain > 0)
  local canUse
  if hudStats.canUseHeldItem ~= nil then
    canUse = (hudStats.canUseHeldItem == true) and (not isDead)
  else
    canUse = (not isDead) and (heldKey ~= "") and (not isStunned)
  end

  if heldMeta then
    set_text(cache, "heldItemText", nodes.label_heldItem, heldMeta.label)
    set_image(cache, "heldItemIconUri", nodes.img_heldItemIcon, heldMeta.icon)
    set_visible(cache, "heldItemIconVisible", nodes.img_heldItemIcon, true)
  elseif heldKey ~= "" then
    set_text(cache, "heldItemText", nodes.label_heldItem, tostring(heldKey))
    set_visible(cache, "heldItemIconVisible", nodes.img_heldItemIcon, false)
  else
    set_text(cache, "heldItemText", nodes.label_heldItem, "无道具")
    set_visible(cache, "heldItemIconVisible", nodes.img_heldItemIcon, false)
  end

  set_disabled(cache, "useItemDisabled", nodes.btn_useHeldItem, not canUse)
  set_opacity(cache, "useItemOpacity", nodes.btn_useHeldItem, canUse and 1.0 or 0.78)
  set_opacity(cache, "heldItemIconOpacity", nodes.img_heldItemIcon, canUse and 1.0 or 0.45)
  set_color(
    cache,
    "heldItemTextColor",
    nodes.label_heldItem,
    canUse and STYLE.TXT_INK_COLOR or STYLE.BTN_DISABLED_TXT_COLOR,
    api,
    "TextColor"
  )
  set_visible(cache, "heldLockVisible", nodes.badge_heldLock, heldKey ~= "" and isStunned)
end

local function update_leader_arrow_instance(self, arrowSpec)
  if not self.initialized then
    return
  end
  local nodes = self.nodes
  local cache = self.cache
  local api = self.api
  local layout = self.layout
  local scale = layout.scale

  if type(arrowSpec) ~= "table" or arrowSpec.visible ~= true then
    if cache.arrowVisible ~= false or cache.arrowDistVisible ~= false then
      set_visible(cache, "arrowVisible", nodes.img_leaderArrow, false)
      set_opacity(cache, "arrowOpacity", nodes.img_leaderArrow, 0.0)
      set_visible(cache, "arrowDistVisible", nodes.bg_leaderArrowDist, false)
      set_opacity(cache, "arrowDistOpacity", nodes.bg_leaderArrowDist, 0.0)
    end
    return
  end

  local edgeX = arrowSpec.edgeX
  local edgeY = arrowSpec.edgeY
  if not is_finite_number(edgeX) or not is_finite_number(edgeY) then
    local nx = to_finite(arrowSpec.normX, 0)
    local ny = to_finite(arrowSpec.normY, 0)
    edgeX = layout.sw * 0.5 + nx * max(1.0, layout.sw * 0.5 - 48 * scale)
    edgeY = layout.sh * 0.5 + ny * max(1.0, layout.sh * 0.5 - 48 * scale)
  end

  local pad = 46 * scale
  local cx, cy = UiLayout.ClampLeaderArrow(edgeX, edgeY, layout, pad)
  local alpha = arrowSpec.alpha ~= nil and max(0, min(1, to_finite(arrowSpec.alpha, 1.0))) or 1.0
  local angleDeg = to_finite(arrowSpec.screenAngleDeg or arrowSpec.angleDeg, 0)
  local distMeters = to_round_int(max(0, to_finite(arrowSpec.distance, 0)), 0)

  set_visible(cache, "arrowVisible", nodes.img_leaderArrow, true)
  set_opacity(cache, "arrowOpacity", nodes.img_leaderArrow, alpha)
  set_rotation(cache, "arrowRotation", nodes.img_leaderArrow, angleDeg)
  set_position(cache, "arrowPos", nodes.img_leaderArrow, cx, cy, api)

  local distY = max(16 * scale, cy - 28 * scale)
  set_visible(cache, "arrowDistVisible", nodes.bg_leaderArrowDist, true)
  set_opacity(cache, "arrowDistOpacity", nodes.bg_leaderArrowDist, alpha)
  set_position(cache, "arrowDistPos", nodes.bg_leaderArrowDist, cx, distY, api)
  if cache._arrowDistMeters ~= distMeters then
    cache._arrowDistMeters = distMeters
    set_text(cache, "arrowDistText", nodes.label_leaderArrowDist, distMeters .. "m")
  end
end

local function update_mini_board_instance(self, leaderState, boardState, localUserId)
  if not self.initialized then
    return
  end
  if localUserId ~= nil and self._localUserId == nil then
    self._localUserId = localUserId
  end
  local nodes = self.nodes
  local cache = self.cache
  local api = self.api

  local killRows = {}
  if type(boardState) == "table" then
    if type(boardState.boards) == "table" and type(boardState.boards.kill) == "table" and type(boardState.boards.kill.room) == "table" then
      killRows = boardState.boards.kill.room
    end
    if not leaderState and boardState.leader then
      leaderState = boardState.leader
    end
  end

  local localUidStr = localUserId ~= nil and tostring(localUserId) or nil
  local selfRow = nil
  for _, r in ipairs(killRows) do
    if localUidStr and r and r.userId ~= nil and tostring(r.userId) == localUidStr then
      selfRow = r
      break
    end
  end

  for i = 1, 3 do
    local rowName = MINI_ROW_NAMES[i]
    local row = killRows[i]
    local text
    local textColor = STYLE.TXT_INK_COLOR
    if row then
      local uidStr = tostring(row.userId or "")
      local name = (row.name ~= nil and row.name ~= "") and tostring(row.name) or ("UID:" .. uidStr)
      local crown = (row.isLeader or i == 1) and "👑 " or ""
      text = str_format("#%d %s%s · %d杀", to_int(row.rank, i), crown, name, to_int(row.score, 0))
      if localUidStr and uidStr == localUidStr then
        textColor = STYLE.CAP_BADGE_COLOR
      elseif i == 1 then
        textColor = STYLE.LEADER_RED_COLOR
      end
    elseif i == 1 and type(leaderState) == "table" and leaderState.userId ~= nil then
      local uidStr = tostring(leaderState.userId)
      local name = (leaderState.name ~= nil and leaderState.name ~= "") and tostring(leaderState.name) or ("UID:" .. uidStr)
      text = str_format("#1 👑 %s · %d杀", name, to_int(leaderState.killCount, 0))
      textColor = STYLE.LEADER_RED_COLOR
    else
      text = str_format("#%d --", i)
      textColor = STYLE.TXT_MUTED_COLOR
    end
    set_text(cache, rowName, nodes[rowName], text)
    set_color(cache, MINI_ROW_COLOR_KEYS[i], nodes[rowName], textColor, api, "TextColor")
  end

  local selfText
  if selfRow then
    selfText = string.format("我的排名 #%d · %d杀", to_int(selfRow.rank, 0), to_int(selfRow.score, 0))
  elseif self.lastHudStats then
    selfText = string.format("我的战绩: %d杀", to_int(self.lastHudStats.killCount, 0))
  else
    selfText = "我的排名: 暂无"
  end
  set_text(cache, "miniSelfText", nodes.label_miniSelf, selfText)
end

local function trigger_damage_vignette(self, ev)
  local nodes = self.nodes
  local cache = self.cache
  local maxHp = to_finite(ev.maxHealth, 0)
  if maxHp <= 0 and self.lastHudStats then
    maxHp = to_finite(self.lastHudStats.maxHealth, 0)
  end
  maxHp = max(1, maxHp)
  local dmg = max(0, to_finite(ev.damage, 0))
  local ratio = max(0, min(1, dmg / maxHp))

  local baseA = COMBAT_JUICE.VIGNETTE_BASE_ALPHA or 0.42
  local maxA = COMBAT_JUICE.VIGNETTE_MAX_ALPHA or 0.78
  local heavyRatio = max(0.05, COMBAT_JUICE.HEAVY_HIT_HP_RATIO or 0.25)
  local intensity = min(1.0, ratio / heavyRatio)
  local targetAlpha = baseA + (maxA - baseA) * intensity

  self._vignetteAlpha = max(self._vignetteAlpha or 0.0, targetAlpha)

  local dx = ev.hitDirX
  local dz = ev.hitDirZ
  if not is_finite_number(dx) or not is_finite_number(dz) then
    if is_finite_number(ev.x) and is_finite_number(ev.z) and is_finite_number(ev.attackerX) and is_finite_number(ev.attackerZ) then
      dx = ev.x - ev.attackerX
      dz = ev.z - ev.attackerZ
    end
  end

  local bias = self._vignetteBias
  if is_finite_number(dx) and is_finite_number(dz) then
    local len = math.sqrt(dx * dx + dz * dz)
    if len > 1e-6 then
      local nx = dx / len
      local nz = dz / len
      -- hitDir 由攻击者指向受击者，来向取反；EggyUI 屏幕 +X 向右、+Y 向上（对应世界 -Z）
      local inScreenX = -nx
      local inScreenY = nz
      bias.right  = 0.65 + 0.35 * max(0, inScreenX)
      bias.left   = 0.65 + 0.35 * max(0, -inScreenX)
      bias.top    = 0.65 + 0.35 * max(0, inScreenY)
      bias.bottom = 0.65 + 0.35 * max(0, -inScreenY)
    else
      bias.top, bias.bottom, bias.left, bias.right = 1.0, 1.0, 1.0, 1.0
    end
  else
    bias.top, bias.bottom, bias.left, bias.right = 1.0, 1.0, 1.0, 1.0
  end

  local alpha = self._vignetteAlpha
  for i = 1, #VIGNETTE_DIRS do
    local d = VIGNETTE_DIRS[i]
    local node = nodes[d.nodeKey]
    local op = max(0.0, min(1.0, alpha * (bias[d.biasKey] or 1.0)))
    set_visible(cache, d.visKey, node, true)
    set_opacity(cache, d.opKey, node, op)
  end
end

local function spawn_fct(self, text, colorRgb, fontSize, originX, originY, spawnNow)
  local slots = self._fctSlots
  if not slots or #slots == 0 then
    return
  end

  local chosen = nil
  for i = 1, #slots do
    if not slots[i].active then
      chosen = slots[i]
      break
    end
  end
  if not chosen then
    -- 对象池满时按 (spawnTime, seq) 淘汰最老槽位，避免创建新节点或频繁跳过同槽
    local oldest = slots[1]
    for i = 2, #slots do
      local s = slots[i]
      if s.spawnTime < oldest.spawnTime or (s.spawnTime == oldest.spawnTime and s.seq < oldest.seq) then
        oldest = s
      end
    end
    chosen = oldest
  end

  local scale = (self.layout and self.layout.scale) or 1.0
  self._fctSeq = (self._fctSeq or 0) + 1
  local offsetIdx = ((self._fctSeq - 1) % #FCT_OFFSET_X) + 1
  local offX = FCT_OFFSET_X[offsetIdx] * scale
  local offY = FCT_OFFSET_Y[offsetIdx] * scale
  local baseX = originX + offX
  local baseY = originY + offY

  chosen.active = true
  chosen.seq = self._fctSeq
  chosen.spawnTime = spawnNow
  chosen.duration = FCT_LIFETIME
  chosen.baseX = baseX
  chosen.baseY = baseY
  chosen.driftX = offX * 0.25
  chosen.riseY = FCT_RISE_PIXELS * scale

  local node = chosen.node
  if not node then
    return
  end

  local api = self.api
  local s = tostring(text)
  if chosen.text ~= s then
    chosen.text = s
    node.Text = s
  end

  local cKey = color_key(colorRgb)
  if chosen.colorKey ~= cKey then
    chosen.colorKey = cKey
    node.TextColor = UiStyle.ToColor(api, colorRgb)
  end

  local fs = scale_font(fontSize, scale)
  if chosen.fontSize ~= fs then
    chosen.fontSize = fs
    node.FontSize = fs
  end

  if abs(baseX - chosen.posX) > 0.5 or abs(baseY - chosen.posY) > 0.5 then
    chosen.posX = baseX
    chosen.posY = baseY
    node.Position = UiStyle.ToVector2(api, baseX, baseY)
  end

  if chosen.opacity ~= 1.0 then
    chosen.opacity = 1.0
    node.Opacity = 1.0
  end

  if chosen.visible ~= true then
    chosen.visible = true
    node.Visible = true
  end
end

local function process_combat_juice(self, ev, localId, tNow)
  -- 仅针对本地参与事件触发红晕与 FCT，旁观/路人事件绝不占用槽位
  if localId == nil then
    return
  end
  local layout = self.layout
  if not layout then
    return
  end
  local sw, sh = layout.sw, layout.sh
  local cx = sw * 0.5
  local evType = ev.type

  if evType == "player_hit" then
    local dmg = to_round_int(max(0, to_finite(ev.damage, 0)), 0)
    local maxHp = to_finite(ev.maxHealth, 0)
    if maxHp <= 0 and self.lastHudStats then
      maxHp = to_finite(self.lastHudStats.maxHealth, 0)
    end
    local heavyDmg = COMBAT_JUICE.HEAVY_HIT_DAMAGE_THRESHOLD or 25
    local heavyRatio = COMBAT_JUICE.HEAVY_HIT_HP_RATIO or 0.25
    local isHeavy = (dmg >= heavyDmg) or (maxHp > 0 and (dmg / maxHp) >= heavyRatio)

    if ids_match(ev.attackerId, localId) then
      local txt = isHeavy and str_format("-%d!", dmg) or str_format("-%d", dmg)
      local clr = isHeavy and COLOR.FCT_ATTACK_HEAVY or COLOR.FCT_ATTACK
      local fs = isHeavy and 32 or 26
      spawn_fct(self, txt, clr, fs, cx, sh * 0.58, tNow)
    end
    if ids_match(ev.victimId, localId) then
      spawn_fct(self, str_format("-%d", dmg), COLOR.FCT_VICTIM, 28, cx, sh * 0.42, tNow)
      trigger_damage_vignette(self, ev)
    end
  elseif evType == "ice_hit" then
    if ids_match(ev.attackerId, localId) then
      local dmg = to_round_int(max(0, to_finite(ev.damage, 0)), 0)
      spawn_fct(self, str_format("-%d", dmg), COLOR.FCT_ICE, 24, cx, sh * 0.56, tNow)
    end
  elseif evType == "blade_break" then
    if ids_match(ev.ownerId, localId) then
      spawn_fct(self, "断刀!", COLOR.FCT_BREAK, 28, cx, sh * 0.46, tNow)
    end
  elseif evType == "player_kill" then
    if ids_match(ev.killerId, localId) then
      local txt = ev.isDoubleKill and "双杀!" or "击杀!"
      spawn_fct(self, txt, COLOR.FCT_KILL, 34, cx, sh * 0.62, tNow)
    end
  elseif evType == "ice_break" then
    if ids_match(ev.killerId, localId) then
      local healAmt = floor(to_finite(ev.healAmount, 0))
      if healAmt > 0 then
        spawn_fct(self, str_format("+%d", healAmt), COLOR.FCT_HEAL, 26, cx, sh * 0.50, tNow)
      end
    end
  elseif evType == "loot_drop_pickup" then
    if ids_match(ev.userId, localId) then
      local healAmt = floor(to_finite(ev.healAmount, 0))
      if healAmt > 0 then
        spawn_fct(self, str_format("+%d", healAmt), COLOR.FCT_HEAL, 26, cx, sh * 0.50, tNow)
      end
    end
  end
end

local function push_fx_event_instance(self, ev, localUserId, now)
  if not self.initialized or type(ev) ~= "table" then
    return
  end
  local tNow = is_finite_number(now) and now or (self._lastNow or 0)
  if is_finite_number(now) then
    self._lastNow = now
  end

  local effLocalId = localUserId
  if effLocalId ~= nil then
    self._localUserId = effLocalId
  else
    effLocalId = self._localUserId
  end

  process_combat_juice(self, ev, effLocalId, tNow)

  local msg, dur, isHighPrio, tagLabel = format_fx_message(ev, effLocalId)
  if not msg or msg == "" then
    return
  end

  if isHighPrio then
    local tagColor = STYLE.CAP_BADGE_COLOR
    if ev.type == "blade_reforge" then
      tagColor = STYLE.REFORGE_CRIMSON_COLOR
    elseif ev.type == "leader_bounty" or ev.type == "player_kill" then
      tagColor = STYLE.LEADER_RED_COLOR
    elseif ev.type == "control_applied" then
      tagColor = STYLE.STUN_AMBER_COLOR
    end

    set_visible(self.cache, "fxBannerVisible", self.nodes.panel_fxBanner, true)
    set_text(self.cache, "fxBannerTag", self.nodes.label_fxBannerTag, tagLabel or "播报")
    set_color(self.cache, "fxBannerTagColor", self.nodes.badge_fxBannerTag, tagColor, self.api)
    set_text(self.cache, "fxBannerText", self.nodes.label_fxBanner, msg)

    self._bannerRemain = BANNER_DURATION
    self._bannerExpireAt = tNow + BANNER_DURATION
    return
  end

  -- 低优/高频事件：0.8s 同类节流（ice_break / loot_drop_pickup 按 type:rewardKind）
  local throttleKey
  if ev.type == "ice_break" then
    throttleKey = "ice_break:" .. tostring(ev.rewardKind)
  elseif ev.type == "loot_drop_pickup" then
    throttleKey = "loot_drop_pickup:" .. tostring(ev.rewardKind)
  elseif ev.type == "blade_break" and ev.remainingBlades == 0 then
    throttleKey = "blade_break:zero"
  else
    throttleKey = tostring(ev.type)
  end

  local lastSent = self._tipLastAt[throttleKey]
  if lastSent == nil or (tNow - lastSent) >= (TIP_THROTTLE_SECONDS - 1e-9) then
    self._tipLastAt[throttleKey] = tNow
    if self.ctx and self.ctx.showTipsFn then
      pcall(self.ctx.showTipsFn, msg, dur or 1.5)
    end
  end
end

local function step_instance(self, now, dt)
  if not self.initialized then
    return
  end
  local hasNow = is_finite_number(now)
  local hasDt = is_finite_number(dt) and dt > 0
  local prevNow = self._lastNow
  local effDt = 0
  if hasDt then
    effDt = dt
  elseif hasNow and prevNow ~= nil then
    effDt = max(0, now - prevNow)
  end

  local tNow
  if hasNow then
    tNow = now
    self._lastNow = now
    if self.cache.fxBannerVisible and self._bannerExpireAt ~= nil and now >= self._bannerExpireAt then
      set_visible(self.cache, "fxBannerVisible", self.nodes.panel_fxBanner, false)
      self._bannerExpireAt = nil
      self._bannerRemain = 0
    end
  elseif effDt > 0 then
    tNow = (prevNow or 0) + effDt
    self._lastNow = tNow
    if self.cache.fxBannerVisible then
      self._bannerRemain = max(0, (self._bannerRemain or 0) - effDt)
      if self._bannerRemain <= 0 then
        set_visible(self.cache, "fxBannerVisible", self.nodes.panel_fxBanner, false)
        self._bannerExpireAt = nil
      end
    end
  else
    tNow = prevNow or 0
  end

  local nodes = self.nodes
  local cache = self.cache
  local api = self.api

  -- 1. 血条 Ghost Bar 延迟追赶与增减动效衰减
  if self._hpGhostInitialized and self._hpGhostPct > self._hpTargetPct and effDt > 0 and tNow >= (self._hpGhostHoldUntil or 0) then
    local speed = COMBAT_JUICE.GHOST_BAR_CATCHUP_SPEED or 55.0
    self._hpGhostPct = max(self._hpTargetPct, self._hpGhostPct - speed * effDt)
    local reached = (self._hpGhostPct <= self._hpTargetPct + 1e-6)
    if reached then
      self._hpGhostPct = self._hpTargetPct
    end
    set_ghost_percent(cache, "hpGhostPercent", nodes.bar_hpGhost, self._hpGhostPct, reached)
  end

  if (self._hpFlashRemain or 0) > 0 and effDt > 0 then
    self._hpFlashRemain = max(0.0, self._hpFlashRemain - effDt)
    if self._hpFlashRemain <= 0 then
      self._hpFlashKind = nil
      set_color(cache, "hpOuterColor", nodes.panel_topBarOuter, STYLE.WOOD_OUTER_COLOR, api)
    end
  end

  if (self._hpDeltaRemain or 0) > 0 and effDt > 0 then
    self._hpDeltaRemain = max(0.0, self._hpDeltaRemain - effDt)
    if self._hpDeltaRemain <= 0 then
      set_visible(cache, "hpDeltaVisible", nodes.label_hpDelta, false)
      set_opacity(cache, "hpDeltaOpacity", nodes.label_hpDelta, 0.0)
    else
      local ratio = self._hpDeltaRemain / HP_DELTA_DURATION
      local op = (ratio < 0.4) and max(0.0, min(1.0, ratio / 0.4)) or 1.0
      set_opacity(cache, "hpDeltaOpacity", nodes.label_hpDelta, op)
    end
  end

  -- 2. 受击边缘红晕衰减（归零时强制 Visible = false）
  if (self._vignetteAlpha or 0) > 0 and effDt > 0 then
    local decay = COMBAT_JUICE.VIGNETTE_DECAY_PER_SEC or 1.8
    self._vignetteAlpha = max(0.0, self._vignetteAlpha - decay * effDt)
    if self._vignetteAlpha <= 0 then
      self._vignetteAlpha = 0.0
      for i = 1, #VIGNETTE_DIRS do
        local d = VIGNETTE_DIRS[i]
        local node = nodes[d.nodeKey]
        set_visible(cache, d.visKey, node, false)
        set_opacity(cache, d.opKey, node, 0.0)
      end
    else
      local bias = self._vignetteBias
      local alpha = self._vignetteAlpha
      for i = 1, #VIGNETTE_DIRS do
        local d = VIGNETTE_DIRS[i]
        local node = nodes[d.nodeKey]
        set_opacity(cache, d.opKey, node, max(0.0, min(1.0, alpha * (bias[d.biasKey] or 1.0))))
      end
    end
  end

  -- 3. 定长 FCT 对象池步进（EggyUI +Y 向上，缓出上浮 + 尾段 40% 淡出）
  local slots = self._fctSlots
  if slots then
    for i = 1, #slots do
      local slot = slots[i]
      if slot.active then
        local dur = slot.duration
        local progress = (dur > 0) and ((tNow - slot.spawnTime) / dur) or 1.0
        if progress < 0 then
          progress = 0
        end
        if progress >= 1.0 then
          slot.active = false
          if slot.visible ~= false then
            slot.visible = false
            slot.node.Visible = false
          end
          if slot.opacity ~= 0 then
            slot.opacity = 0
            slot.node.Opacity = 0
          end
        else
          local inv = 1.0 - progress
          local easeOut = 1.0 - inv * inv
          local newX = slot.baseX + slot.driftX * progress
          local newY = slot.baseY + slot.riseY * easeOut
          if abs(newX - slot.posX) > 0.5 or abs(newY - slot.posY) > 0.5 then
            slot.posX = newX
            slot.posY = newY
            slot.node.Position = UiStyle.ToVector2(api, newX, newY)
          end
          local newOp = 1.0
          if progress >= 0.6 then
            newOp = max(0.0, min(1.0, 1.0 - (progress - 0.6) / 0.4))
          end
          if abs(newOp - slot.opacity) > 0.01 or (newOp == 0 and slot.opacity ~= 0) or (newOp == 1 and slot.opacity ~= 1) then
            slot.opacity = newOp
            slot.node.Opacity = newOp
          end
        end
      end
    end
  end
end

-- ============================================================================
-- 双形态导出：既支持 inst:Method(...) 也支持 UiHudView.Method(...) 静态调用
-- ============================================================================
local _defaultInstance = nil

local function get_default_instance()
  if not _defaultInstance then
    _defaultInstance = UiHudView.new()
  end
  return _defaultInstance
end

local function is_instance(obj)
  return type(obj) == "table" and getmetatable(obj) == UiHudView
end

function UiHudView.Init(selfOrCtx, maybeCtx)
  if is_instance(selfOrCtx) then
    return init_instance(selfOrCtx, maybeCtx)
  elseif selfOrCtx == UiHudView then
    return init_instance(get_default_instance(), maybeCtx)
  end
  return init_instance(get_default_instance(), selfOrCtx)
end

function UiHudView.Destroy(maybeSelf)
  if is_instance(maybeSelf) then
    return destroy_instance(maybeSelf)
  end
  if _defaultInstance then
    return destroy_instance(_defaultInstance)
  end
end

function UiHudView.SetLocalUserId(selfOrId, maybeId)
  if is_instance(selfOrId) then
    selfOrId._localUserId = maybeId
  elseif selfOrId == UiHudView then
    get_default_instance()._localUserId = maybeId
  else
    get_default_instance()._localUserId = selfOrId
  end
end

function UiHudView.UpdateHud(selfOrStats, a, b, c)
  if is_instance(selfOrStats) then
    return update_hud_instance(selfOrStats, a, b, c)
  elseif selfOrStats == UiHudView then
    return update_hud_instance(get_default_instance(), a, b, c)
  end
  return update_hud_instance(get_default_instance(), selfOrStats, a, b)
end

UiHudView.UpdateStats = UiHudView.UpdateHud

function UiHudView.UpdateLeaderArrow(selfOrSpec, maybeSpec)
  if is_instance(selfOrSpec) then
    return update_leader_arrow_instance(selfOrSpec, maybeSpec)
  elseif selfOrSpec == UiHudView then
    return update_leader_arrow_instance(get_default_instance(), maybeSpec)
  end
  return update_leader_arrow_instance(get_default_instance(), selfOrSpec)
end

function UiHudView.UpdateMiniBoard(selfOrLeader, a, b, c)
  if is_instance(selfOrLeader) then
    return update_mini_board_instance(selfOrLeader, a, b, c)
  elseif selfOrLeader == UiHudView then
    return update_mini_board_instance(get_default_instance(), a, b, c)
  end
  return update_mini_board_instance(get_default_instance(), selfOrLeader, a, b)
end

function UiHudView.PushFxEvent(selfOrEv, a, b, c)
  if is_instance(selfOrEv) then
    return push_fx_event_instance(selfOrEv, a, b, c)
  elseif selfOrEv == UiHudView then
    return push_fx_event_instance(get_default_instance(), a, b, c)
  end
  return push_fx_event_instance(get_default_instance(), selfOrEv, a, b)
end

UiHudView.OnCombatFx = UiHudView.PushFxEvent

local function set_stats_expanded_instance(self, expanded)
  if not self.initialized then
    return false
  end
  local flag = (expanded == true)
  self._statsExpanded = flag
  set_visible(self.cache, "statsExpanded", self.nodes.panel_statsGrid, flag)
  set_text(self.cache, "statsToggleText", self.nodes.label_statsToggle, flag and "属性面板 ▲" or "属性面板 ▼")
  return flag
end

function UiHudView.SetStatsExpanded(selfOrFlag, maybeFlag)
  if is_instance(selfOrFlag) then
    return set_stats_expanded_instance(selfOrFlag, maybeFlag)
  elseif selfOrFlag == UiHudView then
    return set_stats_expanded_instance(get_default_instance(), maybeFlag)
  end
  return set_stats_expanded_instance(get_default_instance(), selfOrFlag)
end

function UiHudView.ToggleStatsExpanded(maybeSelf)
  local inst = is_instance(maybeSelf) and maybeSelf or get_default_instance()
  return set_stats_expanded_instance(inst, not (inst._statsExpanded == true))
end

function UiHudView.IsStatsExpanded(maybeSelf)
  local inst = is_instance(maybeSelf) and maybeSelf or get_default_instance()
  return inst._statsExpanded == true
end

function UiHudView.Step(selfOrNow, a, b)
  if is_instance(selfOrNow) then
    return step_instance(selfOrNow, a, b)
  elseif selfOrNow == UiHudView then
    return step_instance(get_default_instance(), a, b)
  end
  return step_instance(get_default_instance(), selfOrNow, a)
end

return UiHudView
