local Config        = require("common.kernel.api").Config
local Geometry      = require("common.kernel.api").Geometry
local VisualAssets  = require("client.ui_kit.api").VisualAssets
local UiStyle       = require("client.ui_kit.api").UiStyle
local UiLayout      = require("client.ui_kit.api").UiLayout
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives
local CombatJuice2D = require("client.ui_kit.api").CombatJuice2D

local STYLE = UiStyle.STYLE
local COLOR = UiStyle.COLOR

local UiHudView = {}
UiHudView.__index = UiHudView

local BANNER_DURATION = 1.8
local TIP_THROTTLE_SECONDS = 0.8
local MAX_BLADE_SLOTS = math.max(Config.MAX_BLADE_COUNT or 11, 11)
local REFORGE_DURATION = Config.REFORGE_DURATION or 3.0
local MAX_INVULNERABLE_DURATION = Config.MAX_INVULNERABLE_DURATION or 15.0

local FCT_POOL_SIZE = CombatJuice2D.FCT_POOL_SIZE
local FCT_OUTLINE_COLOR = CombatJuice2D.FCT_OUTLINE_COLOR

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

local HIGH_PRIO_FX_TYPES = {
  blade_reforge         = true,
  leader_bounty         = true,
  player_kill           = true,
  red_name_enter        = true,
  red_name_shutdown     = true,
  keep_respawn_restored = true,
}

local HELD_CAST_TIPS = UiStyle.HELD_CAST_TIPS
local CONTROL_TIPS = UiStyle.CONTROL_TIPS

local function make_rgba(r, g, b, a)
  return { r = r, g = g, b = b, a = a or 255, _euiKind = "Color" }
end

local BTN_PRESS_TINT = make_rgba(218, 202, 178, 255)
local BTN_WHITE_TINT = make_rgba(255, 255, 255, 255)

local build_api = EuiPrimitives.build_api
local resolve_resolution = EuiPrimitives.resolve_resolution
local scale_font = EuiPrimitives.scaled_font
local bind_conn = EuiPrimitives.bind_conn
local append_conns = EuiPrimitives.append_conns
local disconnect_all = EuiPrimitives.disconnect_all
local is_finite_number = EuiPrimitives.is_finite_number
local to_int = EuiPrimitives.to_int
local to_round_int = EuiPrimitives.to_round_int
local to_finite = EuiPrimitives.to_finite
local color_key = EuiPrimitives.color_key
local ids_match = EuiPrimitives.ids_match

local set_visible = EuiPrimitives.set_visible
local set_disabled = EuiPrimitives.set_disabled
local set_text = EuiPrimitives.set_text
local set_image = EuiPrimitives.set_image
local set_color = EuiPrimitives.set_color
local set_opacity = EuiPrimitives.set_opacity
local set_percent = EuiPrimitives.set_percent
local set_ghost_percent = EuiPrimitives.set_ghost_percent
local set_position = EuiPrimitives.set_position
local set_rotation = EuiPrimitives.set_rotation
local set_size = EuiPrimitives.set_size
local set_font_size = EuiPrimitives.set_font_size

local function is_for_local(targetId, localId)
  return ids_match(targetId, localId)
end

local FX_FORMATTERS = {
  blade_reforge = function(ev, localId)
    if is_for_local(ev.userId, localId) then
      return ev.msg or "重铸完成：获得 1 把满耐久刀", 1.8, true, "重铸"
    end
  end,
  leader_bounty = function(ev, localId)
    if is_for_local(ev.killerId, localId) then
      if ev.msg then
        return ev.msg, 1.8, true, "悬赏"
      end
      if ev.overflow then
        return "击杀榜首悬赏！已满血满刀（属性已满回复）", 1.8, true, "悬赏"
      end
      local label = UiStyle.ResolveRewardLabel(ev, "upgrade")
      return "击杀榜首悬赏！满血满刀 + " .. label, 1.8, true, "悬赏"
    end
  end,
  player_kill = function(ev, localId)
    if is_for_local(ev.killerId, localId) then
      if ev.isMutualKill then
        return ev.msg or "同归于尽！击杀对手", 1.8, true, "击杀"
      end
      if ev.suppressMultiKillPresentation then
        return nil
      end
      local multiKill = VisualAssets.resolve_multi_kill_presentation(ev.multiKillCount)
      if multiKill then
        return ev.msg or multiKill.bannerText, 1.8, true, "多杀"
      end
      return ev.msg or "击杀对手！", 1.8, true, "击杀"
    elseif is_for_local(ev.victimId, localId) then
      return ev.msg or (ev.isMutualKill and "同归于尽！已阵亡" or "已阵亡！"), 1.8, true, "阵亡"
    end
  end,
  red_name_enter = function(ev)
    local nickname = ev.nickname or ev.killerName or tostring(ev.userId or "")
    return ev.msg or str_format("红名降临：%s 达成5连杀！", nickname), 1.8, true, "红名"
  end,
  red_name_shutdown = function(ev)
    local killerName = ev.killerName or tostring(ev.killerId or "")
    local victimName = ev.victimName or tostring(ev.victimId or "")
    return ev.msg or str_format("%s终结了红名玩家：%s，特此嘉奖", killerName, victimName), 1.8, true, "终结"
  end,
  keep_respawn_restored = function(ev, localId)
    if is_for_local(ev.userId, localId) then
      return ev.msg or "保级复活成功：已恢复局内成长与满血满刀", 1.8, true, "保级"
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
        return "刀阵全部碎裂，3秒后重铸", 1.5, false, nil
      end
      return str_format("碎刀，剩余 %d 把", to_int(ev.remainingBlades, 0)), 1.0, false, nil
    end
  end,
  player_respawn = function(ev, localId)
    if is_for_local(ev.userId, localId) then
      if ev.msg then
        return ev.msg, 1.8, false, nil
      end
      if ev.mode == Config.RESPAWN_MODE.KEEP then
        return "保级复活：已保留局内成长并恢复满血满刀！", 1.8, false, nil
      elseif ev.mode == Config.RESPAWN_MODE.COIN then
        return "乐园币复活：已重返战场（5秒无敌）！", 1.8, false, nil
      end
      return "免费复活：已重返战场（5秒无敌）！", 1.8, false, nil
    end
  end,
  perm_item_purchased = function(ev, localId)
    if is_for_local(ev.userId, localId) then
      if ev.msg then
        return ev.msg, 1.5, false, nil
      end
      if ev.category == "respawn_charm" then
        return str_format("购买减时卡成功（%d/%d），倒计时缩短 5s", to_int(ev.newValue, 0), to_int(Config.MAX_RESPAWN_CHARMS, 12)), 1.5, false, nil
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

UiHudView.FormatFxTip = format_fx_message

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
  self._statsExpanded = false
  self._juice = nil
  self._metrics = nil
  self.lastHudStats = nil
  return self
end

local function set_node_rect(node, x, y, w, h, api)
  if not node then
    return
  end
  node.Position = UiStyle.ToVector2(api, x, y)
  node.Size = UiStyle.ToVector2(api, w, h)
end

local function fit_font(basePx, scale, rowH, minPx)
  local target = scale_font(basePx, scale)
  if not is_finite_number(rowH) or rowH <= 0 then
    return target
  end
  local maxFs = max(minPx or 11, floor(rowH * 0.85))
  return min(target, maxFs)
end

local function compute_hud_metrics(layout)
  local scale = layout.scale
  local hud = layout.hud
  local sw, sh = layout.sw, layout.sh

  local topW, topH = hud.topPanelSize.w, hud.topPanelSize.h
  local topBorder = min(6 * scale, max(0, min(topW, topH) * 0.12))
  local topInnerW = max(1, topW - topBorder)
  local topInnerH = max(1, topH - topBorder)
  local hpW = max(1, min(hud.hpBarSize.w, topInnerW - 4))
  local hpH = max(1, min(hud.hpBarSize.h, topInnerH * 0.58))
  local hpTopPad = min(8 * scale, max(2, (topInnerH - hpH) * 0.22))
  local hpCenterY = topInnerH - hpH * 0.5 - hpTopPad
  local hpBottomY = hpCenterY - hpH * 0.5
  local subAreaH = max(1, hpBottomY - 2)
  local subCenterY = subAreaH * 0.5 + 1
  local subRowH = min(30 * scale, subAreaH)
  local leaderW = min(96 * scale, topInnerW * 0.28)
  local leaderPadR = min(8 * scale, topInnerW * 0.03)
  local leaderX = topInnerW - leaderW * 0.5 - leaderPadR
  local summaryW = max(1, topInnerW - leaderW - leaderPadR * 2 - 4 * scale)
  local summaryX = leaderPadR + summaryW * 0.5

  local bw, bh = hud.bladeSlotsSize.w, hud.bladeSlotsSize.h
  local bBorder = min(6 * scale, max(0, min(bw, bh) * 0.12))
  local bInnerW = max(1, bw - bBorder)
  local bInnerH = max(1, bh - bBorder)
  local aliveLblW = min(156 * scale, max(40, bInnerW * 0.28))
  local alivePadR = min(8 * scale, bInnerW * 0.02)
  local availSlotsW = max(20, bInnerW - aliveLblW - alivePadR - 12 * scale)
  local slotStep = min(floor(42 * scale), max(6, floor(availSlotsW / MAX_BLADE_SLOTS)))
  local slotH = max(8, min(floor(38 * scale), max(8, floor(bInnerH - 4))))
  local slotW = max(6, min(floor(38 * scale), max(6, slotStep - 2)))
  local slotStartX
  if slotStep >= floor(42 * scale) and (28 * scale + (MAX_BLADE_SLOTS - 1) * slotStep + slotW * 0.5) <= (bInnerW - aliveLblW - alivePadR) then
    slotStartX = 28 * scale
  else
    slotStartX = 6 * scale + slotW * 0.5
  end

  local ringSize = hud.reforgeRingSize
  local reforgeW = max(36, min(128 * scale, bw * 0.5))
  local reforgeH = max(bh + 6 * scale, ringSize + 8 * scale)
  local reforgeLblW = max(16, reforgeW - ringSize - 12 * scale)

  local ctrlGap = min(10 * scale, max(2, topW * 0.02))
  local maxCtrlW = max(1, (topW - 2 * ctrlGap) / 3)
  local ctrlW = max(1, min(196 * scale, maxCtrlW))
  local ctrlH = max(12, min(40 * scale, sh * 0.08))
  local ctrlStepX = ctrlW + ctrlGap

  return {
    scale = scale,
    sw = sw,
    sh = sh,
    fsHudNum = scale_font(STYLE.FONT_HUD_NUM, scale),
    fsBody   = scale_font(STYLE.FONT_BODY, scale),
    fsBadge  = scale_font(STYLE.FONT_BADGE, scale),
    fsMicro  = scale_font(STYLE.FONT_MICRO, scale),
    topW = topW, topH = topH, topInnerW = topInnerW, topInnerH = topInnerH,
    hpW = hpW, hpH = hpH, hpCenterY = hpCenterY,
    subCenterY = subCenterY, subRowH = subRowH,
    leaderW = leaderW, leaderX = leaderX, summaryW = summaryW, summaryX = summaryX,
    bw = bw, bh = bh, bInnerW = bInnerW, bInnerH = bInnerH,
    aliveLblW = aliveLblW, alivePadR = alivePadR,
    slotW = slotW, slotH = slotH, slotStep = slotStep, slotStartX = slotStartX,
    ringSize = ringSize, reforgeW = reforgeW, reforgeH = reforgeH, reforgeLblW = reforgeLblW,
    ctrlW = ctrlW, ctrlH = ctrlH, ctrlStepX = ctrlStepX,
  }
end

local function build_control_pill(world, api, parent, name, meta, x, y, w, h, scale)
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

local apply_layout_instance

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
  self._bannerPriority = 0
  self._pendingMultiKillBanner = nil
  self._statsExpanded = false
  self._juice = nil
  self.lastHudStats = nil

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
  local imgLeaderCrown = create_image(world, api, {
    parent       = badgeLeaderTop,
    name         = "img_leaderCrown",
    image        = STYLE.ASSET_CROWN,
    x            = 16 * scale,
    y            = 15 * scale,
    w            = 20 * scale,
    h            = 20 * scale,
    touchEnabled = false,
  })
  local labelLeaderTag = UiStyle.CreateLabel(world, {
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
  self.nodes.img_hpBg = imgHpBg
  self.nodes.bar_hpGhost = barHpGhost
  self.nodes.bar_hp = barHp
  self.nodes.bar_shieldOverlay = barShield
  self.nodes.label_hp = labelHp
  self.nodes.label_hpDelta = labelHpDelta
  self.nodes.label_topSummary = labelTopSummary
  self.nodes.badge_leaderTop = badgeLeaderTop
  self.nodes.img_leaderCrown = imgLeaderCrown
  self.nodes.label_leaderTag = labelLeaderTag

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

  local bm = compute_hud_metrics(layout)
  local bw, bh = bm.bw, bm.bh
  local bInnerW, bInnerH = bm.bInnerW, bm.bInnerH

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
  self.nodes.panel_bladeSlotsOuter = panelBladeOuter
  self.nodes.panel_bladeSlots = panelBladeSlots
  self.nodes.bladeSlots = {}
  self.nodes.bladeSlotLabels = {}

  local slotW = bm.slotW
  local slotH = bm.slotH
  local slotStep = bm.slotStep
  local slotStartX = bm.slotStartX
  local initBladeCount = Config.BASE_BLADE_COUNT or 2
  for i = 1, MAX_BLADE_SLOTS do
    local slotName = "img_bladeSlot_" .. tostring(i)
    local isInitVisible = (i <= initBladeCount)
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

  local initBladeAliveText = str_format("刀数 %d/%d", initBladeCount, initBladeCount)
  local labelBladeAlive = UiStyle.CreateLabel(world, {
    parent       = panelBladeSlots,
    name         = "label_bladeAlive",
    text         = initBladeAliveText,
    x            = bInnerW - bm.alivePadR - bm.aliveLblW * 0.5,
    y            = bInnerH * 0.5,
    w            = bm.aliveLblW,
    h            = bInnerH,
    fontSize     = bm.fsBadge,
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hAlignRight,
    touchEnabled = false,
  }, api)
  self.nodes.label_bladeAlive = labelBladeAlive
  self.cache.bladeAliveText = initBladeAliveText
  self.cache.bladeAliveVisible = true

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
  local imgReforgeIcon = create_image(world, api, {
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
  self.nodes.img_reforgeRingBg = ringBg
  self.nodes.ring_reforge = ringReforge
  self.nodes.img_reforgeIcon = imgReforgeIcon
  self.nodes.label_reforge = labelReforge
  self.nodes.fx_reforgeWarn = fxReforge
  self.cache.reforgeVisible = false
  self.cache.reforgePercent = 0
  self.cache.reforgeText = "3.0s"

  local ctrlW = 196 * scale
  local ctrlH = 40 * scale
  local ctrlY = hud.statusRowCenter.y
  local ctrlShield = build_control_pill(world, api, panelCombatHud, "panel_ctrlShield", UiStyle.CONTROL_META.shield, hud.statusRowCenter.x - ctrlW - 10 * scale, ctrlY, ctrlW, ctrlH, scale)
  local ctrlStun   = build_control_pill(world, api, panelCombatHud, "panel_ctrlStun",   UiStyle.CONTROL_META.stun,   hud.statusRowCenter.x,                     ctrlY, ctrlW, ctrlH, scale)
  local ctrlSlow   = build_control_pill(world, api, panelCombatHud, "panel_ctrlSlow",   UiStyle.CONTROL_META.slow,   hud.statusRowCenter.x + ctrlW + 10 * scale, ctrlY, ctrlW, ctrlH, scale)

  self.nodes.ctrlShield       = ctrlShield
  self.nodes.ctrlStun         = ctrlStun
  self.nodes.ctrlSlow         = ctrlSlow
  self.nodes.panel_ctrlShield = ctrlShield.root
  self.nodes.label_ctrlShield = ctrlShield.label
  self.nodes.panel_ctrlStun   = ctrlStun.root
  self.nodes.label_ctrlStun   = ctrlStun.label
  self.nodes.panel_ctrlSlow   = ctrlSlow.root
  self.nodes.label_ctrlSlow   = ctrlSlow.label
  self.cache.ctrlShieldVisible = false
  self.cache.ctrlStunVisible = false
  self.cache.ctrlSlowVisible = false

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
    text         = "属性面板 ▼",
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
  append_conns(self.conns, statsToggleHandle.conns)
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
    visible      = false,
    touchEnabled = false,
    zOrder       = 11,
  })
  self.nodes.panel_statsGrid = panelStatsGrid
  self.cache.statsExpanded = false
  self.cache.statsToggleText = "属性面板 ▼"

  self.nodes.statPanels = {}
  self.nodes.statInners = {}
  self.nodes.statIcons = {}
  self.nodes.statNameLabels = {}
  self.nodes.statLabels = {}
  self.nodes.statCapBadges = {}
  self.nodes.statCapLabels = {}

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
    local statIcon = create_image(world, api, {
      parent       = inner,
      name         = "img_statIcon_" .. meta.key,
      image        = meta.icon,
      x            = iconSz * 0.5 + 8 * scale,
      y            = innerH - iconSz * 0.5 - 6 * scale,
      w            = iconSz,
      h            = iconSz,
      touchEnabled = false,
    })
    local statNameLabel = UiStyle.CreateLabel(world, {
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
    local statCapLabel = UiStyle.CreateLabel(world, {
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
    self.nodes[pName .. "_inner"] = inner
    self.nodes.statPanels[meta.key] = outer
    self.nodes.statInners[meta.key] = inner
    self.nodes.statIcons[meta.key] = statIcon
    self.nodes.statNameLabels[meta.key] = statNameLabel
    self.nodes.statLabels[meta.key] = valLabel
    self.nodes.statCapBadges[meta.key] = capBadge
    self.nodes.statCapLabels[meta.key] = statCapLabel
    self.cache["statText_" .. meta.key] = meta.shortLabel
    self.cache["statCap_" .. meta.key] = false
    self.cache["statOuter_" .. meta.key] = color_key(STYLE.WOOD_OUTER_COLOR)
  end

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
  local imgHeldItemBorder = create_image(world, api, {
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
  local keyBadgeW, keyBadgeH = 28 * scale, 22 * scale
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
    opacity      = 0.72,
    touchEnabled = false,
    zOrder       = 4,
  })
  local labelHeldKey = UiStyle.CreateLabel(world, {
    parent       = badgeHeldKey,
    name         = "label_heldKey",
    text         = "E",
    x            = keyBadgeW * 0.5,
    y            = keyBadgeH * 0.5,
    w            = keyBadgeW,
    h            = keyBadgeH,
    fontSize     = scale_font(STYLE.FONT_MICRO, scale),
    textColor    = STYLE.TXT_ON_ACCENT_COLOR,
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
  local labelHeldLock = UiStyle.CreateLabel(world, {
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

  bind_conn(self.conns, btnUseHeldItem.OnClicked, function(player)
    if self.ctx and self.ctx.onUseHeldItem then
      pcall(self.ctx.onUseHeldItem, player)
    end
  end)

  self.nodes.btn_useHeldItem = btnUseHeldItem
  self.nodes.img_heldItemBorder = imgHeldItemBorder
  self.nodes.img_heldItemIcon = imgHeldItemIcon
  self.nodes.label_heldItem = labelHeldItem
  self.nodes.badge_heldKey = badgeHeldKey
  self.nodes.label_heldKey = labelHeldKey
  self.nodes.badge_heldLock = badgeHeldLock
  self.nodes.label_heldLock = labelHeldLock
  self.cache.useItemDisabled = true
  self.cache.useItemOpacity = 0.78
  self.cache.heldItemIconVisible = false
  self.cache.heldItemIconUri = ""
  self.cache.heldItemIconOpacity = 0.45
  self.cache.heldItemText = "无道具"
  self.cache.heldItemTextColor = color_key(STYLE.BTN_DISABLED_TXT_COLOR)
  self.cache.heldLockVisible = false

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
  append_conns(self.conns, openBoardsBtnHandle.conns)
  local btnOpenBoards = openBoardsBtnHandle.root

  local imgMiniTrophy = create_image(world, api, {
    parent       = btnOpenBoards,
    name         = "img_miniTrophy",
    image        = STYLE.ASSET_TROPHY,
    x            = 18 * scale,
    y            = mbInnerH - 18 * scale,
    w            = 22 * scale,
    h            = 22 * scale,
    touchEnabled = false,
  })
  local labelMiniTitle = UiStyle.CreateLabel(world, {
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
  local labelMiniOpenHint = UiStyle.CreateLabel(world, {
    parent       = btnOpenBoards,
    name         = "label_miniOpenHint",
    text         = "榜单 ▶",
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
  self.nodes.img_miniTrophy = imgMiniTrophy
  self.nodes.label_miniTitle = labelMiniTitle
  self.nodes.label_miniOpenHint = labelMiniOpenHint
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
  self.nodes.bg_miniSelf = bgMiniSelf
  self.nodes.label_miniSelf = labelMiniSelf
  self.cache.miniSelfText = "我的排名: 暂无"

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
  -- 保留标签节点句柄供兼容引用，默认隐藏避免与横幅正文前缀重复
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
    visible      = false,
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
    x            = (fxW - 6 * scale) * 0.5,
    y            = (fxH - 6 * scale) * 0.5,
    w            = fxW - 24 * scale,
    h            = fxH - 8 * scale,
    fontSize     = scale_font(STYLE.FONT_BADGE, scale),
    textColor    = STYLE.TXT_INK_COLOR,
    touchEnabled = false,
  }, api)
  self.nodes.panel_fxBanner = panelFxBanner
  self.nodes.panel_fxBannerInner = fxInner
  self.nodes.badge_fxBannerTag = badgeFxTag
  self.nodes.label_fxBannerTag = labelFxTag
  self.nodes.label_fxBanner = labelFxBanner
  self.cache.fxBannerVisible = false
  self.cache.fxBannerText = ""
  self.cache.fxBannerTag = "播报"
  self.cache.fxBannerTagColor = color_key(STYLE.CAP_BADGE_COLOR)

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
  self.nodes.label_multiKill = UiStyle.CreateLabel(world, {
    parent         = panelCombatHud,
    name           = "label_multiKill",
    text           = "",
    x              = fullW * 0.5,
    y              = fullH * 0.30,
    w              = math.max(480, floor(900 * scale + 0.5)),
    h              = math.max(72, floor(120 * scale + 0.5)),
    anchor         = { x = 0.5, y = 0.5 },
    fontSize       = scale_font(44, scale),
    textColor      = COLOR.FCT_KILL,
    outlineEnabled = true,
    outlineColor   = FCT_OUTLINE_COLOR,
    outlineWidth   = 3,
    visible        = false,
    opacity        = 0.0,
    touchEnabled   = false,
    zOrder         = 50,
  }, api)

  self.nodes.fctLabels = {}
  local fctW = math.max(120, floor(240 * scale + 0.5))
  local fctH = math.max(24, floor(48 * scale + 0.5))
  local fctInitFs = scale_font(26, scale)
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
  end

  self._juice = CombatJuice2D.new({
    nodes       = self.nodes,
    api         = api,
    layout      = layout,
    localUserId = ctx.localUserId,
  })

  self.initialized = true
  apply_layout_instance(self, layout)
  return true
end

local function destroy_instance(self)
  disconnect_all(self.conns)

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
  self._statsExpanded = true
  self._juice = nil
  self._metrics = nil
  self._arrowLayout = nil
  self._lastArrowSpec = nil
  self._lastArrowScale = nil
  self.lastHudStats = nil
end

local function apply_ctrl_pill_inner(pill, ctrlW, ctrlH, scale, fsMicro, api)
  if not pill then
    return
  end
  if pill.root then
    pill.root.Size = UiStyle.ToVector2(api, ctrlW, ctrlH)
  end
  local iconSize = max(8, floor(ctrlH * 0.72))
  local padL = min(6 * scale, max(2, ctrlW * 0.04))
  set_node_rect(pill.icon, iconSize * 0.5 + padL, ctrlH * 0.5, iconSize, iconSize, api)
  local lblLeft = padL + iconSize + max(2, 4 * scale)
  local lblW = max(1, ctrlW - lblLeft - padL)
  UiStyle.RelayoutLabel(pill.label, lblLeft + lblW * 0.5, ctrlH * 0.5, lblW, ctrlH, fsMicro, nil, nil, api)
end

local function apply_bottom_hud_layout(self, layout, m)
  local nodes = self.nodes
  local cache = self.cache
  local api = self.api
  local hud = layout.hud
  local scale = m.scale

  set_node_rect(nodes.panel_topBarOuter, hud.topCenterPos.x, hud.topCenterPos.y, m.topW, m.topH, api)
  set_node_rect(nodes.panel_topBarInner, m.topW * 0.5, m.topH * 0.5, m.topInnerW, m.topInnerH, api)
  set_node_rect(nodes.img_hpBg, m.topInnerW * 0.5, m.hpCenterY, m.hpW, m.hpH, api)

  local hpSize = UiStyle.ToVector2(api, m.hpW, m.hpH)
  if nodes.bar_hpGhost then nodes.bar_hpGhost.Size = hpSize end
  if nodes.bar_hp then nodes.bar_hp.Size = hpSize end
  if nodes.bar_shieldOverlay then nodes.bar_shieldOverlay.Size = hpSize end
  UiStyle.RelayoutLabel(nodes.label_hp, m.hpW * 0.5, m.hpH * 0.5, m.hpW, m.hpH, m.fsHudNum, nil, nil, api)

  local deltaW = min(144 * scale, m.topW * 0.5)
  local deltaH = min(36 * scale, m.topH * 0.5)
  UiStyle.RelayoutLabel(nodes.label_hpDelta, m.topW - deltaW * 0.5, m.topH + 14 * scale, deltaW, deltaH, m.fsBody, nil, nil, api)
  UiStyle.RelayoutLabel(nodes.label_topSummary, m.summaryX, m.subCenterY, m.summaryW, m.subRowH, m.fsMicro, nil, nil, api)

  set_node_rect(nodes.badge_leaderTop, m.leaderX, m.subCenterY, m.leaderW, m.subRowH, api)
  local crownSz = max(8, min(20 * scale, m.subRowH * 0.72, m.leaderW * 0.28))
  local crownPad = min(6 * scale, m.leaderW * 0.08)
  set_node_rect(nodes.img_leaderCrown, crownPad + crownSz * 0.5, m.subRowH * 0.5, crownSz, crownSz, api)
  local tagLeft = crownPad + crownSz + max(2, 3 * scale)
  local tagW = max(1, m.leaderW - tagLeft - crownPad)
  UiStyle.RelayoutLabel(nodes.label_leaderTag, tagLeft + tagW * 0.5, m.subRowH * 0.5, tagW, m.subRowH, m.fsMicro, nil, nil, api)

  set_node_rect(nodes.panel_bladeSlotsOuter, hud.bladeSlotsCenter.x, hud.bladeSlotsCenter.y, m.bw, m.bh, api)
  set_node_rect(nodes.panel_bladeSlots, m.bw * 0.5, m.bh * 0.5, m.bInnerW, m.bInnerH, api)
  for i = 1, MAX_BLADE_SLOTS do
    local sx = m.slotStartX + (i - 1) * m.slotStep
    set_node_rect(nodes.bladeSlots[i], sx, m.bInnerH * 0.5, m.slotW, m.slotH, api)
    UiStyle.RelayoutLabel(nodes.bladeSlotLabels[i], m.slotW * 0.5, m.slotH * 0.5, m.slotW, m.slotH, m.fsMicro, nil, nil, api)
  end
  UiStyle.RelayoutLabel(nodes.label_bladeAlive, m.bInnerW - m.alivePadR - m.aliveLblW * 0.5, m.bInnerH * 0.5, m.aliveLblW, m.bInnerH, m.fsBadge, nil, nil, api)

  set_node_rect(nodes.panel_reforge, hud.reforgeRingCenter.x, hud.reforgeRingCenter.y, m.reforgeW, m.reforgeH, api)
  local ringPad = min(8 * scale, m.reforgeW * 0.08)
  local ringCx = m.ringSize * 0.5 + ringPad
  set_node_rect(nodes.img_reforgeRingBg, ringCx, m.reforgeH * 0.5, m.ringSize, m.ringSize, api)
  if nodes.ring_reforge then
    nodes.ring_reforge.Size = UiStyle.ToVector2(api, m.ringSize, m.ringSize)
  end
  set_node_rect(nodes.img_reforgeIcon, m.ringSize * 0.5, m.ringSize * 0.5, m.ringSize * 0.56, m.ringSize * 0.56, api)
  local refLblLeft = ringPad + m.ringSize + max(2, 4 * scale)
  local refLblW = max(1, m.reforgeW - refLblLeft - ringPad * 0.5)
  UiStyle.RelayoutLabel(nodes.label_reforge, refLblLeft + refLblW * 0.5, m.reforgeH * 0.5, refLblW, m.reforgeH, m.fsBadge, nil, nil, api)
  set_node_rect(nodes.fx_reforgeWarn, ringCx, m.reforgeH * 0.5, m.ringSize * 1.25, m.ringSize * 1.25, api)

  apply_ctrl_pill_inner(nodes.ctrlShield, m.ctrlW, m.ctrlH, scale, m.fsMicro, api)
  apply_ctrl_pill_inner(nodes.ctrlStun, m.ctrlW, m.ctrlH, scale, m.fsMicro, api)
  apply_ctrl_pill_inner(nodes.ctrlSlow, m.ctrlW, m.ctrlH, scale, m.fsMicro, api)

  local baseX = hud.statusRowCenter.x
  local ctrlY = hud.statusRowCenter.y
  local defaults = {
    { vis = cache.ctrlShieldVisible == true, key = "ctrlShieldPos", node = nodes.panel_ctrlShield, dx = -m.ctrlStepX },
    { vis = cache.ctrlStunVisible == true,   key = "ctrlStunPos",   node = nodes.panel_ctrlStun,   dx = 0 },
    { vis = cache.ctrlSlowVisible == true,   key = "ctrlSlowPos",   node = nodes.panel_ctrlSlow,   dx = m.ctrlStepX },
  }
  local activeList = {}
  for i = 1, 3 do
    local item = defaults[i]
    if item.vis then
      activeList[#activeList + 1] = item
    elseif item.node then
      local px = baseX + item.dx
      item.node.Position = UiStyle.ToVector2(api, px, ctrlY)
      cache[item.key] = { x = px, y = ctrlY }
    end
  end
  local activeCnt = #activeList
  local halfSpan = (activeCnt + 1) * 0.5
  for i = 1, activeCnt do
    local item = activeList[i]
    if item.node then
      local px = baseX + (i - halfSpan) * m.ctrlStepX
      item.node.Position = UiStyle.ToVector2(api, px, ctrlY)
      cache[item.key] = { x = px, y = ctrlY }
    end
  end
end

local function apply_right_hud_layout(self, layout, m)
  local nodes = self.nodes
  local api = self.api
  local hud = layout.hud
  local scale = m.scale

  -- 属性折叠开关与 2x3 属性面板
  local toggleW, toggleH = hud.statsToggleSize.w, hud.statsToggleSize.h
  set_node_rect(nodes.btn_statsToggle, hud.statsToggleCenter.x, hud.statsToggleCenter.y, toggleW, toggleH, api)
  UiStyle.RelayoutLabel(nodes.label_statsToggle, toggleW * 0.5, toggleH * 0.5, toggleW, toggleH, m.fsMicro, nil, nil, api)

  local gridW, gridH = hud.statsPanelSize.w, hud.statsPanelSize.h
  local gridPad = hud.statsGridPad or (8 * scale)
  local gridGapX = hud.statsGridGapX or (8 * scale)
  local gridGapY = hud.statsGridGapY or (8 * scale)
  local statW, statH = hud.statsItemSize.w, hud.statsItemSize.h
  set_node_rect(nodes.panel_statsGrid, hud.statsPanelCenter.x, hud.statsPanelCenter.y, gridW, gridH, api)

  local borderPad = min(4 * scale, max(0, min(statW, statH) * 0.12))
  local innerW = max(1, statW - borderPad)
  local innerH = max(1, statH - borderPad)
  local topRowH = max(1, innerH * 0.44)
  local topRowY = innerH * 0.76
  local valRowH = max(1, innerH * 0.48)
  local valRowY = innerH * 0.26
  local padX = min(6 * scale, innerW * 0.06)
  local iconSz = max(6, min(floor(26 * scale), floor(topRowH), floor(innerW * 0.24)))
  local capW = max(1, min(54 * scale, innerW * 0.36))
  local capH = max(1, min(24 * scale, topRowH))
  local nameLeft = padX + iconSz + max(2, 4 * scale)
  local nameW = max(1, innerW - nameLeft - padX)
  local statNameFs = fit_font(STYLE.FONT_MICRO, scale, topRowH, 11)
  local statValFs = fit_font(STYLE.FONT_BADGE, scale, valRowH, 11)
  local statCapFs = fit_font(STYLE.FONT_MICRO, scale, capH, 11)

  for idx, meta in ipairs(UiStyle.STAT_META) do
    local k = meta.key
    local colIdx = (idx - 1) % 2
    local rowIdx = floor((idx - 1) / 2)
    local sx = gridPad + colIdx * (statW + gridGapX) + statW * 0.5
    local sy = gridH - gridPad - rowIdx * (statH + gridGapY) - statH * 0.5
    set_node_rect(nodes.statPanels[k], sx, sy, statW, statH, api)
    set_node_rect(nodes.statInners[k], statW * 0.5, statH * 0.5, innerW, innerH, api)
    set_node_rect(nodes.statIcons[k], padX + iconSz * 0.5, topRowY, iconSz, iconSz, api)
    UiStyle.RelayoutLabel(nodes.statNameLabels[k], nameLeft + nameW * 0.5, topRowY, nameW, topRowH, statNameFs, nil, nil, api)
    UiStyle.RelayoutLabel(nodes.statLabels[k], innerW * 0.5 + min(4 * scale, padX * 0.5), valRowY, max(1, innerW - padX * 2), valRowH, statValFs, nil, nil, api)
    set_node_rect(nodes.statCapBadges[k], innerW - capW * 0.5 - padX * 0.5, topRowY, capW, capH, api)
    UiStyle.RelayoutLabel(nodes.statCapLabels[k], capW * 0.5, capH * 0.5, capW, capH, statCapFs, nil, nil, api)
  end

  -- 右上迷你榜（标题行 + 3 榜单行 + 我的排名底条，严格零垂直重叠）
  local mbW, mbH = hud.miniBoardSize.w, hud.miniBoardSize.h
  local mbBorder = min(6 * scale, max(0, min(mbW, mbH) * 0.10))
  local mbInnerW = max(1, mbW - mbBorder)
  local mbInnerH = max(1, mbH - mbBorder)
  set_node_rect(nodes.panel_miniBoard, hud.miniBoardCenter.x, hud.miniBoardCenter.y, mbW, mbH, api)
  set_node_rect(nodes.btn_openBoards, mbW * 0.5, mbH * 0.5, mbInnerW, mbInnerH, api)

  local mbPadX = min(8 * scale, mbInnerW * 0.04)
  local mbPadY = min(4 * scale, mbInnerH * 0.04)
  local headerH = max(1, min(26 * scale, mbInnerH * 0.20))
  local headerY = mbInnerH - mbPadY - headerH * 0.5
  local trophySz = max(6, min(22 * scale, headerH * 0.85, mbInnerW * 0.14))
  local hintW = max(1, min(80 * scale, mbInnerW * 0.30))
  local titleLeft = mbPadX + trophySz + max(2, 4 * scale)
  local titleRight = mbInnerW - mbPadX - hintW - max(2, 4 * scale)
  local titleW = max(1, titleRight - titleLeft)
  set_node_rect(nodes.img_miniTrophy, mbPadX + trophySz * 0.5, headerY, trophySz, trophySz, api)
  UiStyle.RelayoutLabel(nodes.label_miniTitle, titleLeft + titleW * 0.5, headerY, titleW, headerH, m.fsMicro, nil, nil, api)
  UiStyle.RelayoutLabel(nodes.label_miniOpenHint, mbInnerW - mbPadX - hintW * 0.5, headerY, hintW, headerH, m.fsMicro, nil, nil, api)

  local selfH = max(1, min(30 * scale, mbInnerH * 0.22))
  local selfW = max(1, mbInnerW - mbPadX * 1.25)
  local selfY = mbPadY + selfH * 0.5
  set_node_rect(nodes.bg_miniSelf, mbInnerW * 0.5, selfY, selfW, selfH, api)
  UiStyle.RelayoutLabel(nodes.label_miniSelf, selfW * 0.5, selfH * 0.5, max(1, selfW - mbPadX), max(1, selfH - 2), m.fsMicro, nil, nil, api)

  local rowGap = min(2 * scale, mbInnerH * 0.02)
  local rowsTop = headerY - headerH * 0.5 - rowGap
  local rowsBottom = selfY + selfH * 0.5 + rowGap
  local rowsSpan = max(3, rowsTop - rowsBottom)
  local rowStep = rowsSpan / 3
  local rowH = max(1, min(25 * scale, rowStep - 0.5))
  local rowW = max(1, mbInnerW - mbPadX * 2)
  for i = 1, 3 do
    local rowY = rowsTop - (i - 0.5) * rowStep
    UiStyle.RelayoutLabel(nodes[MINI_ROW_NAMES[i]], mbInnerW * 0.5, rowY, rowW, rowH, m.fsMicro, nil, nil, api)
  end
end

local function apply_item_and_banner_layout(self, layout, m)
  local nodes = self.nodes
  local api = self.api
  local hud = layout.hud
  local scale = m.scale

  local itemW, itemH = hud.useItemSize.w, hud.useItemSize.h
  set_node_rect(nodes.btn_useHeldItem, hud.useItemCenter.x, hud.useItemCenter.y, itemW, itemH, api)
  set_node_rect(nodes.img_heldItemBorder, itemW * 0.5, itemH * 0.5, itemW, itemH, api)
  set_node_rect(nodes.img_heldItemIcon, itemW * 0.5, itemH * 0.58, itemW * 0.52, itemH * 0.52, api)
  UiStyle.RelayoutLabel(nodes.label_heldItem, itemW * 0.5, itemH * 0.19, max(1, itemW - min(10 * scale, itemW * 0.12)), min(34 * scale, itemH * 0.34), m.fsBody, nil, nil, api)

  local keyPad = min(6 * scale, itemW * 0.08)
  local keyW = max(1, min(28 * scale, itemW * 0.32))
  local keyH = max(1, min(22 * scale, itemH * 0.26))
  set_node_rect(nodes.badge_heldKey, itemW - keyW * 0.5 - keyPad, itemH - keyH * 0.5 - keyPad, keyW, keyH, api)
  UiStyle.RelayoutLabel(nodes.label_heldKey, keyW * 0.5, keyH * 0.5, keyW, keyH, m.fsMicro, nil, nil, api)

  local lockW = max(1, min(112 * scale, itemW - 4))
  local lockH = max(1, min(28 * scale, itemH * 0.28))
  local lockY = max(lockH * 0.5, min(6 * scale, itemH - lockH * 0.5))
  set_node_rect(nodes.badge_heldLock, itemW * 0.5, lockY, lockW, lockH, api)
  UiStyle.RelayoutLabel(nodes.label_heldLock, lockW * 0.5, lockH * 0.5, lockW, lockH, m.fsMicro, nil, nil, api)

  local fxW, fxH = hud.fxBannerSize.w, hud.fxBannerSize.h
  local fxBorder = min(6 * scale, max(0, min(fxW, fxH) * 0.15))
  local fxInnerW = max(1, fxW - fxBorder)
  local fxInnerH = max(1, fxH - fxBorder)
  set_node_rect(nodes.panel_fxBanner, hud.fxBannerCenter.x, hud.fxBannerCenter.y, fxW, fxH, api)
  set_node_rect(nodes.panel_fxBannerInner, fxW * 0.5, fxH * 0.5, fxInnerW, fxInnerH, api)
  local fxTagW = max(1, min(54 * scale, fxInnerW * 0.25))
  local fxTagH = max(1, min(24 * scale, fxInnerH * 0.72))
  local fxTagPad = min(8 * scale, fxInnerW * 0.04)
  set_node_rect(nodes.badge_fxBannerTag, fxTagW * 0.5 + fxTagPad, fxInnerH * 0.5, fxTagW, fxTagH, api)
  UiStyle.RelayoutLabel(nodes.label_fxBannerTag, fxTagW * 0.5, fxTagH * 0.5, fxTagW, fxTagH, m.fsMicro, nil, nil, api)
  UiStyle.RelayoutLabel(nodes.label_fxBanner, fxInnerW * 0.5, fxInnerH * 0.5, max(1, fxW - min(24 * scale, fxW * 0.12)), max(1, fxH - min(8 * scale, fxH * 0.18)), m.fsBadge, nil, nil, api)
end

local function apply_leader_arrow_layout(self, layout, oldSw, oldSh)
  local nodes = self.nodes
  local cache = self.cache
  local api = self.api
  local scale = layout.scale

  self._arrowLayout = nil
  self._lastArrowScale = scale

  local arrowSz = 42 * scale
  local distPillW, distPillH = 68 * scale, 22 * scale
  set_size(cache, "arrowSize", nodes.img_leaderArrow, arrowSz, arrowSz, api)
  set_size(cache, "arrowDistSize", nodes.bg_leaderArrowDist, distPillW, distPillH, api)
  set_size(cache, "arrowDistLabelSize", nodes.label_leaderArrowDist, distPillW, distPillH, api)
  if nodes.label_leaderArrowDist then
    nodes.label_leaderArrowDist.Position = UiStyle.ToVector2(api, distPillW * 0.5, distPillH * 0.5)
    cache.arrowDistLabelPos = { x = distPillW * 0.5, y = distPillH * 0.5 }
  end
  set_font_size(cache, "arrowDistFontSize", nodes.label_leaderArrowDist, scale_font(STYLE.FONT_MICRO, scale))

  local spec = self._lastArrowSpec
  if type(spec) == "table" then
    local nextSpec = {}
    for k, v in pairs(spec) do
      nextSpec[k] = v
    end
    local edgeX = is_finite_number(spec.rawEdgeX) and spec.rawEdgeX or spec.edgeX
    local edgeY = is_finite_number(spec.rawEdgeY) and spec.rawEdgeY or spec.edgeY
    if is_finite_number(edgeX) and is_finite_number(edgeY) then
      local refW = (is_finite_number(spec.viewportWidth) and spec.viewportWidth > 0) and spec.viewportWidth or oldSw
      local refH = (is_finite_number(spec.viewportHeight) and spec.viewportHeight > 0) and spec.viewportHeight or oldSh
      if is_finite_number(refW) and refW > 0 and is_finite_number(refH) and refH > 0 then
        edgeX = edgeX * (layout.sw / refW)
        edgeY = edgeY * (layout.sh / refH)
      end
      nextSpec.edgeX = edgeX
      nextSpec.edgeY = edgeY
      nextSpec.rawEdgeX = edgeX
      nextSpec.rawEdgeY = edgeY
    end
    nextSpec.clamped = nil
    nextSpec.clampedX = nil
    nextSpec.clampedY = nil
    nextSpec.distY = nil
    nextSpec.viewportWidth = layout.sw
    nextSpec.viewportHeight = layout.sh
    self._lastArrowSpec = nextSpec

    if self._combatHudSuppressed ~= true and nextSpec.visible == true then
      local renderX, renderY = edgeX, edgeY
      if not (is_finite_number(renderX) and is_finite_number(renderY)) then
        local nx = to_finite(nextSpec.normX, 0)
        local ny = to_finite(nextSpec.normY, 0)
        renderX = layout.sw * 0.5 + nx * max(1.0, layout.sw * 0.5 - 48 * scale)
        renderY = layout.sh * 0.5 + ny * max(1.0, layout.sh * 0.5 - 48 * scale)
      end
      local cx, cy = UiLayout.ClampLeaderArrow(renderX, renderY, layout, 46 * scale)
      local distY = max((layout.safeBottom or 0) + 11 * scale, cy - 28 * scale)
      if nodes.img_leaderArrow then
        nodes.img_leaderArrow.Position = UiStyle.ToVector2(api, cx, cy)
        cache.arrowPos = { x = cx, y = cy }
      end
      if nodes.bg_leaderArrowDist then
        nodes.bg_leaderArrowDist.Position = UiStyle.ToVector2(api, cx, distY)
        cache.arrowDistPos = { x = cx, y = distY }
      end
    end
  end
end

function apply_layout_instance(self, layoutOrSw, sh)
  if not self.initialized then
    return false
  end
  local layout
  if type(layoutOrSw) == "table" and layoutOrSw.hud and is_finite_number(layoutOrSw.sw) and is_finite_number(layoutOrSw.sh) then
    layout = layoutOrSw
  elseif is_finite_number(layoutOrSw) and is_finite_number(sh) then
    layout = UiLayout.Compute(layoutOrSw, sh)
  else
    return false
  end

  local oldLayout = self.layout
  local oldSw = oldLayout and oldLayout.sw or layout.sw
  local oldSh = oldLayout and oldLayout.sh or layout.sh

  self.layout = layout
  local m = compute_hud_metrics(layout)
  self._metrics = m

  set_node_rect(self.nodes.panel_combatHud, layout.sw * 0.5, layout.sh * 0.5, layout.sw, layout.sh, self.api)
  apply_bottom_hud_layout(self, layout, m)
  apply_right_hud_layout(self, layout, m)
  apply_item_and_banner_layout(self, layout, m)
  apply_leader_arrow_layout(self, layout, oldSw, oldSh)
  if self._juice and self._juice.Relayout then
    self._juice:Relayout(layout)
  end
  return true
end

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

  local hpPct, hpCurInt, hpMaxInt
  if self._juice then
    hpPct, hpCurInt, hpMaxInt = self._juice:sync_hp(hudStats.health, hudStats.maxHealth, now)
  else
    local health = max(0, to_finite(hudStats.health, 0))
    local maxHealth = max(1, to_finite(hudStats.maxHealth, 100))
    hpPct = max(0, min(100, (health / maxHealth) * 100))
    hpCurInt = to_int(ceil(health), 0)
    hpMaxInt = to_int(ceil(maxHealth), 100)
  end
  set_percent(cache, "hpPercent", nodes.bar_hp, hpPct)

  if cache._hpCur ~= hpCurInt or cache._hpMax ~= hpMaxInt then
    cache._hpCur = hpCurInt
    cache._hpMax = hpMaxInt
    set_text(cache, "hpText", nodes.label_hp, str_format("HP %d/%d", hpCurInt, hpMaxInt))
  end

  local invulnerableRemain = max(0, to_finite(hudStats.invulnerableRemain, 0))
  local invulBarVisible = invulnerableRemain > 0
  set_visible(cache, "shieldBarVisible", nodes.bar_shieldOverlay, invulBarVisible)
  if invulBarVisible then
    local invulPct = max(0, min(100, (invulnerableRemain / MAX_INVULNERABLE_DURATION) * 100))
    set_percent(cache, "shieldBarPercent", nodes.bar_shieldOverlay, invulPct)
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

  local maxBlades = math.min(Config.MAX_BLADE_COUNT or MAX_BLADE_SLOTS, MAX_BLADE_SLOTS)
  local bladeCount = max(0, min(maxBlades, to_int(hudStats.bladeCount, 0)))
  local mask = maskOverride
  if mask == nil then
    mask = hudStats.mask
  end
  local aliveBladeCount
  if maskOverride ~= nil then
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

  local stunRemain = max(0, to_finite(hudStats.stunRemain, 0))
  local slowRemain = max(0, to_finite(hudStats.slowRemain, 0))
  local ctrlCount = 0
  local c1k, c1n, c2k, c2n, c3k, c3n

  if invulnerableRemain > 0 then
    set_visible(cache, "ctrlShieldVisible", nodes.panel_ctrlShield, true)
    local st = floor(invulnerableRemain * 10 + 0.5)
    if cache._shieldTenths ~= st then
      cache._shieldTenths = st
      set_text(cache, "ctrlShieldText", nodes.label_ctrlShield, str_format("无敌 %.1fs", invulnerableRemain))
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
    local stepX = (self._metrics and self._metrics.ctrlStepX) or (206 * scale)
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
  local spdInt = to_round_int(hudStats.bladeSpeedDeg, Config.BASE_BLADE_SPEED_DEG)
  if cache._statSpd ~= spdInt then
    cache._statSpd = spdInt
    set_text(cache, STAT_TEXT_KEYS.spd, statLabels.spd, str_format("%d°", spdInt))
  end
  local lenVal = to_finite(hudStats.bladeLength, Config.BASE_BLADE_LENGTH)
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

  self._lastArrowSpec = arrowSpec
  if self._combatHudSuppressed == true or type(arrowSpec) ~= "table" or arrowSpec.visible ~= true then
    if cache.arrowVisible ~= false or cache.arrowDistVisible ~= false then
      set_visible(cache, "arrowVisible", nodes.img_leaderArrow, false)
      set_opacity(cache, "arrowOpacity", nodes.img_leaderArrow, 0.0)
      set_visible(cache, "arrowDistVisible", nodes.bg_leaderArrowDist, false)
      set_opacity(cache, "arrowDistOpacity", nodes.bg_leaderArrowDist, 0.0)
    end
    return
  end

  local specW = arrowSpec.viewportWidth
  local specH = arrowSpec.viewportHeight
  if is_finite_number(specW) and specW > 0 and is_finite_number(specH) and specH > 0 then
    if abs(specW - layout.sw) >= 1 or abs(specH - layout.sh) >= 1 then
      local cached = self._arrowLayout
      if not cached or abs(specW - cached.sw) >= 1 or abs(specH - cached.sh) >= 1 then
        cached = UiLayout.Compute(specW, specH)
        self._arrowLayout = cached
      end
      layout = cached
    else
      self._arrowLayout = nil
    end
  end
  local scale = layout.scale

  local prevArrowScale = self._lastArrowScale or self.layout.scale
  if abs(scale - prevArrowScale) > 1e-4 then
    self._lastArrowScale = scale
    local arrowSz = 42 * scale
    local distPillW, distPillH = 68 * scale, 22 * scale
    EuiPrimitives.set_size(cache, "arrowSize", nodes.img_leaderArrow, arrowSz, arrowSz, api)
    EuiPrimitives.set_size(cache, "arrowDistSize", nodes.bg_leaderArrowDist, distPillW, distPillH, api)
    EuiPrimitives.set_size(cache, "arrowDistLabelSize", nodes.label_leaderArrowDist, distPillW, distPillH, api)
    set_position(cache, "arrowDistLabelPos", nodes.label_leaderArrowDist, distPillW * 0.5, distPillH * 0.5, api)
    EuiPrimitives.set_font_size(cache, "arrowDistFontSize", nodes.label_leaderArrowDist, scale_font(STYLE.FONT_MICRO, scale))
  end

  local cx, cy, distY
  if arrowSpec.clamped == true
    and is_finite_number(arrowSpec.clampedX)
    and is_finite_number(arrowSpec.clampedY)
  then
    cx = arrowSpec.clampedX
    cy = arrowSpec.clampedY
    if is_finite_number(arrowSpec.distY) then
      distY = arrowSpec.distY
    else
      local distHalfH = 11 * scale
      distY = max((layout.safeBottom or 0) + distHalfH, cy - 28 * scale)
    end
  else
    local edgeX = arrowSpec.edgeX
    local edgeY = arrowSpec.edgeY
    if not is_finite_number(edgeX) or not is_finite_number(edgeY) then
      local nx = to_finite(arrowSpec.normX, 0)
      local ny = to_finite(arrowSpec.normY, 0)
      edgeX = layout.sw * 0.5 + nx * max(1.0, layout.sw * 0.5 - 48 * scale)
      edgeY = layout.sh * 0.5 + ny * max(1.0, layout.sh * 0.5 - 48 * scale)
    end
    local pad = 46 * scale
    cx, cy = UiLayout.ClampLeaderArrow(edgeX, edgeY, layout, pad)
    local distHalfH = 11 * scale
    distY = max((layout.safeBottom or 0) + distHalfH, cy - 28 * scale)
  end

  local alpha = arrowSpec.alpha ~= nil and max(0, min(1, to_finite(arrowSpec.alpha, 1.0))) or 1.0
  local angleDeg = to_finite(arrowSpec.screenAngleDeg or arrowSpec.angleDeg, 0)
  local distMeters = is_finite_number(arrowSpec.distMeters)
    and to_round_int(max(0, arrowSpec.distMeters), 0)
    or to_round_int(max(0, to_finite(arrowSpec.distance, 0)), 0)

  set_visible(cache, "arrowVisible", nodes.img_leaderArrow, true)
  set_opacity(cache, "arrowOpacity", nodes.img_leaderArrow, alpha)
  set_rotation(cache, "arrowRotation", nodes.img_leaderArrow, angleDeg)
  set_position(cache, "arrowPos", nodes.img_leaderArrow, cx, cy, api)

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
      text = str_format("#%d %s · %d杀", to_int(row.rank, i), name, to_int(row.score, 0))
      if localUidStr and uidStr == localUidStr then
        textColor = STYLE.CAP_BADGE_COLOR
      elseif i == 1 then
        textColor = STYLE.LEADER_RED_COLOR
      end
    elseif i == 1 and type(leaderState) == "table" and leaderState.userId ~= nil then
      local uidStr = tostring(leaderState.userId)
      local name = (leaderState.name ~= nil and leaderState.name ~= "") and tostring(leaderState.name) or ("UID:" .. uidStr)
      text = str_format("#1 %s · %d杀", name, to_int(leaderState.killCount, 0))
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

local function present_fx_banner(self, ev, msg, tagLabel, bannerPriority, tNow)
  local tagColor = STYLE.CAP_BADGE_COLOR
  if ev.type == "blade_reforge" then
    tagColor = STYLE.REFORGE_CRIMSON_COLOR
  elseif ev.type == "leader_bounty" or ev.type == "player_kill" or ev.type == "red_name_enter" or ev.type == "red_name_shutdown" then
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
  self._bannerPriority = bannerPriority
end

local function expire_fx_banner(self, tNow)
  set_visible(self.cache, "fxBannerVisible", self.nodes.panel_fxBanner, false)
  self._bannerExpireAt = nil
  self._bannerRemain = 0
  self._bannerPriority = 0

  local pending = self._pendingMultiKillBanner
  self._pendingMultiKillBanner = nil
  if pending then
    present_fx_banner(self, pending.event, pending.msg, pending.tagLabel, pending.priority, tNow)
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

  if self._juice then
    self._juice:push_fx_event(ev, effLocalId, tNow)
  end

  local msg, dur, isHighPrio, tagLabel = format_fx_message(ev, effLocalId)
  if not msg or msg == "" then
    return
  end

  if isHighPrio then
    local bannerPriority = 10
    if ev.type == "red_name_enter" then
      bannerPriority = 100
    elseif ev.type == "red_name_shutdown" then
      bannerPriority = 110
    end
    if self.cache.fxBannerVisible and (self._bannerPriority or 0) > bannerPriority then
      if ev.type == "player_kill" and VisualAssets.resolve_multi_kill_presentation(ev.multiKillCount) then
        self._pendingMultiKillBanner = {
          event = ev,
          msg = msg,
          tagLabel = tagLabel,
          priority = bannerPriority,
        }
      end
      return
    end
    present_fx_banner(self, ev, msg, tagLabel, bannerPriority, tNow)
    return
  end

  local throttleKey
  if ev.type == "loot_drop_pickup" then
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
      expire_fx_banner(self, now)
    end
  elseif effDt > 0 then
    tNow = (prevNow or 0) + effDt
    self._lastNow = tNow
    if self.cache.fxBannerVisible then
      self._bannerRemain = max(0, (self._bannerRemain or 0) - effDt)
      if self._bannerRemain <= 0 then
        expire_fx_banner(self, tNow)
      end
    end
  else
    tNow = prevNow or 0
  end

  if self._juice then
    self._juice:step(now, dt)
  end
end

function UiHudView:Init(ctx)
  return init_instance(self, ctx)
end

function UiHudView:Destroy()
  return destroy_instance(self)
end

function UiHudView:SetLocalUserId(localUserId)
  self._localUserId = localUserId
  if self._juice then
    self._juice:set_local_user_id(localUserId)
  end
end

function UiHudView:UpdateHud(stats, bMask, now)
  return update_hud_instance(self, stats, bMask, now)
end

UiHudView.UpdateStats = UiHudView.UpdateHud

function UiHudView:UpdateLeaderArrow(spec)
  return update_leader_arrow_instance(self, spec)
end

function UiHudView:UpdateMiniBoard(leader, boards, localUserId)
  return update_mini_board_instance(self, leader, boards, localUserId)
end

function UiHudView:PushFxEvent(ev, localUserId, now)
  return push_fx_event_instance(self, ev, localUserId, now)
end

UiHudView.OnCombatFx = UiHudView.PushFxEvent

function UiHudView:SetStatsExpanded(expanded)
  if not self.initialized then
    return false
  end
  local flag = (expanded == true)
  self._statsExpanded = flag
  set_visible(self.cache, "statsExpanded", self.nodes.panel_statsGrid, flag)
  set_text(self.cache, "statsToggleText", self.nodes.label_statsToggle, flag and "属性面板 ▲" or "属性面板 ▼")
  return flag
end

function UiHudView:ToggleStatsExpanded()
  return self:SetStatsExpanded(not (self._statsExpanded == true))
end

function UiHudView:IsStatsExpanded()
  return self._statsExpanded == true
end

function UiHudView:SetCombatHudSuppressed(suppressed)
  if not self.initialized then
    return false
  end
  local flag = (suppressed == true)
  self._combatHudSuppressed = flag
  set_visible(self.cache, "combatHudVisible", self.nodes.panel_combatHud, not flag)
  if flag then
    set_visible(self.cache, "arrowVisible", self.nodes.img_leaderArrow, false)
    set_opacity(self.cache, "arrowOpacity", self.nodes.img_leaderArrow, 0.0)
    set_visible(self.cache, "arrowDistVisible", self.nodes.bg_leaderArrowDist, false)
    set_opacity(self.cache, "arrowDistOpacity", self.nodes.bg_leaderArrowDist, 0.0)
  elseif self._lastArrowSpec ~= nil then
    update_leader_arrow_instance(self, self._lastArrowSpec)
  end
  return flag
end

function UiHudView:IsCombatHudSuppressed()
  return self._combatHudSuppressed == true
end

function UiHudView.ComputeLayout(sw, sh)
  return UiLayout.Compute(sw, sh)
end

function UiHudView:ApplyLayout(layoutOrSw, sh)
  return apply_layout_instance(self, layoutOrSw, sh)
end

UiHudView.Relayout = UiHudView.ApplyLayout

function UiHudView:Step(now, dt)
  return step_instance(self, now, dt)
end

return UiHudView
