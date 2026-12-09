local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local UiStyle = require("client.ui_kit.api").UiStyle
local UiLayout = require("client.ui_kit.api").UiLayout
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives

local UiRespawnShopView = {}
UiRespawnShopView.__index = UiRespawnShopView

local STYLE = UiStyle.STYLE
local GOODS_ID = Config.GOODS_ID

local SHOP_GOODS_ORDER = {
  GOODS_ID.PERM_LV,
  GOODS_ID.PERM_CNT,
  GOODS_ID.PERM_SPD,
  GOODS_ID.PERM_LEN,
  GOODS_ID.PERM_MOVE,
  GOODS_ID.PERM_HP,
  GOODS_ID.RESPAWN_CHARM,
}

local SHOP_ITEM_META = {
  [GOODS_ID.PERM_LV] = {
    title   = "永久刀攻+10",
    permKey = "lv",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_LV],
  },
  [GOODS_ID.PERM_CNT] = {
    title   = "永久刀数+1",
    permKey = "cnt",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_CNT],
  },
  [GOODS_ID.PERM_SPD] = {
    title   = "永久转速+20°",
    permKey = "spd",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_SPD],
  },
  [GOODS_ID.PERM_LEN] = {
    title   = "永久刀长+0.5m",
    permKey = "len",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_LEN],
  },
  [GOODS_ID.PERM_MOVE] = {
    title   = "永久移速+10%",
    permKey = "move",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_MOVE],
  },
  [GOODS_ID.PERM_HP] = {
    title   = "永久血量+30",
    permKey = "hp",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_HP],
  },
  [GOODS_ID.RESPAWN_CHARM] = {
    title   = "减复活(-5s)",
    permKey = "charm",
    cap     = Config.MAX_RESPAWN_CHARMS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.RESPAWN_CHARM],
    isCharm = true,
  },
}

local RUN_LOSS_FIELDS = {
  { key = "lv",   label = "等级" },
  { key = "cnt",  label = "刀数" },
  { key = "spd",  label = "转速" },
  { key = "len",  label = "刀长" },
  { key = "move", label = "移速" },
  { key = "hp",   label = "血量" },
}

local clamp = EuiPrimitives.clamp
local to_int = EuiPrimitives.to_round_int
local scaled_font = EuiPrimitives.scaled_font
local bind_conn = EuiPrimitives.bind_conn
local append_conns = EuiPrimitives.append_conns
local disconnect_all = EuiPrimitives.disconnect_all
local resolve_runtime = EuiPrimitives.resolve_runtime
local set_dirty = EuiPrimitives.set_dirty
local set_dirty_color = EuiPrimitives.set_dirty_color

local function read_run_stats(hudStats)
  local src = (type(hudStats) == "table" and type(hudStats.runStats) == "table") and hudStats.runStats or nil
  if not src then
    return { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }
  end
  return {
    lv   = math.max(0, to_int(src.lv)),
    cnt  = math.max(0, to_int(src.cnt)),
    spd  = math.max(0, to_int(src.spd)),
    len  = math.max(0, to_int(src.len)),
    move = math.max(0, to_int(src.move)),
    hp   = math.max(0, to_int(src.hp)),
  }
end

local function format_combined_vs_cap(permKey, itemCurrent, runSteps, hudStats)
  local hud = hudStats or {}
  local curInt = to_int(itemCurrent)
  local runInt = to_int(runSteps)
  if permKey == "charm" then
    return string.format("累计 -%ds / 上限 %d个", curInt * 5, to_int(Config.MAX_RESPAWN_CHARMS))
  end
  if permKey == "lv" then
    local eff = hud.bladeLevel or clamp(Config.BASE_LEVEL + curInt + runInt, Config.BASE_LEVEL, Config.MAX_LEVEL)
    return string.format("总计 Lv.%d / 上限 Lv.%d", to_int(eff), to_int(Config.MAX_LEVEL))
  end
  if permKey == "cnt" then
    local eff = hud.bladeCount or clamp(Config.BASE_BLADE_COUNT + curInt + runInt, Config.BASE_BLADE_COUNT, Config.MAX_BLADE_COUNT)
    return string.format("总计 %d把 / 上限 %d把", to_int(eff), to_int(Config.MAX_BLADE_COUNT))
  end
  if permKey == "spd" then
    local eff = math.floor((hud.bladeSpeedDeg or clamp(Config.BASE_BLADE_SPEED_DEG + (curInt + runInt) * Config.STEP_BLADE_SPEED_DEG, Config.BASE_BLADE_SPEED_DEG, Config.MAX_BLADE_SPEED_DEG)) + 0.5)
    return string.format("总计 %d°/s / 上限 %d°/s", to_int(eff), to_int(Config.MAX_BLADE_SPEED_DEG))
  end
  if permKey == "len" then
    local eff = hud.bladeLength or clamp(Config.BASE_BLADE_LENGTH + (curInt + runInt) * Config.STEP_BLADE_LENGTH, Config.BASE_BLADE_LENGTH, Config.MAX_BLADE_LENGTH)
    return string.format("总计 %.1fm / 上限 %.1fm", eff, Config.MAX_BLADE_LENGTH)
  end
  if permKey == "move" then
    local maxPct = to_int((Config.MAX_WALK_SPEED_BONUS or 1.2) * 100)
    local stepPct = to_int((Config.STEP_WALK_SPEED_PCT or 0.15) * 100)
    local pct = math.min(maxPct, (curInt + runInt) * stepPct)
    local isSlowed = (hud.isSlowed == true) or ((tonumber(hud.slowRemain) or 0) > 0)
    if hud.walkSpeed and hud.walkSpeed > 0 and not isSlowed then
      pct = math.min(maxPct, math.max(0, math.floor(((hud.walkSpeed / Config.BASE_WALK_SPEED) - 1.0) * 100 + 0.5)))
    end
    return string.format("总计 +%d%% / 上限 +%d%%", to_int(pct), maxPct)
  end
  if permKey == "hp" then
    local maxPct = to_int((Config.MAX_HEALTH_BONUS or 3.0) * 100)
    local stepPct = to_int((Config.STEP_MAX_HEALTH_PCT or 0.30) * 100)
    local pct = math.min(maxPct, (curInt + runInt) * stepPct)
    if hud.maxHealth and hud.maxHealth > 0 then
      pct = math.min(maxPct, math.max(0, math.floor(((hud.maxHealth / Config.BASE_MAX_HEALTH) - 1.0) * 100 + 0.5)))
    end
    return string.format("总计 +%d%% / 上限 +%d%%", to_int(pct), maxPct)
  end
  return ""
end

local function build_loss_summary(run, heldMeta)
  local parts = {}
  for i = 1, #RUN_LOSS_FIELDS do
    local f = RUN_LOSS_FIELDS[i]
    local val = run[f.key] or 0
    if val > 0 then
      parts[#parts + 1] = string.format("%s+%d", f.label, val)
    end
  end
  local growthCount = #parts
  local hasLoss = (growthCount > 0) or (heldMeta ~= nil)
  if not hasLoss then
    return false, 0, "局内成长均为 0 · 无持有道具\n无需保级，等待倒计时或直接快速复活"
  end

  local growthLine = (growthCount > 0)
    and ("将清零：" .. table.concat(parts, " · "))
    or "将清零：无局内属性成长"
  local itemLine = heldMeta and ("丢失道具：【" .. heldMeta.label .. "】") or nil
  local body = itemLine and (growthLine .. "\n" .. itemLine) or growthLine
  return true, growthCount, body
end

function UiRespawnShopView.new()
  local self = setmetatable({}, UiRespawnShopView)
  self.ctx = nil
  self.nodes = nil
  self.cache = nil
  self.conns = nil
  self._lastHudStats = nil
  return self
end

local function set_dirty_disabled(cache, key, disabled, btnHandle)
  local flag = (disabled == true)
  if cache[key] == flag then
    return false
  end
  cache[key] = flag
  if btnHandle and btnHandle.setDisabled then
    btnHandle.setDisabled(flag)
  end
  return true
end

local function build_view(self, ctx)
  ctx = ctx or {}
  self.ctx = ctx
  self.nodes = { shopCards = {} }
  self.cache = { shop = {} }
  self.conns = {}

  local world, rootNode, _, sw, sh, api = resolve_runtime(ctx)
  assert(world and world.CreateUnit, "UiRespawnShopView.Init requires ctx.world with CreateUnit")
  assert(rootNode, "UiRespawnShopView.Init requires ctx.rootNode")

  local layout = UiLayout.Compute(sw, sh)
  local scale = layout.scale or 1.0
  local resp = layout.respawn
  local w = resp.modalW
  local h = resp.modalH
  local pad = resp.pad
  local innerW = w - 2 * pad

  local fsHero = scaled_font(STYLE.FONT_HERO, scale, 28)
  local fsTitle = scaled_font(STYLE.FONT_TITLE, scale, 22)
  local fsSub = scaled_font(STYLE.FONT_SUBTITLE, scale, 18)
  local fsBody = scaled_font(STYLE.FONT_BODY, scale, 16)
  local fsBadge = scaled_font(STYLE.FONT_BADGE, scale, 14)

  local enums = api.Enums
  local hLeft = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Left or nil
  local hRight = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Right or nil

  local shell = UiStyle.CreateModalShell(world, {
    parent        = rootNode,
    name          = "respawn",
    maskName      = "mask_respawn",
    scrimName     = "scrim_respawn",
    panelName     = "panel_respawnShop",
    closeBtnName  = "btn_closeRespawn",
    scrimImage    = STYLE.ASSET_SOLID,
    scrimColor    = STYLE.RESPAWN_SCRIM_COLOR,
    scrimOpacity  = STYLE.RESPAWN_SCRIM_OPACITY,
    modalImage    = STYLE.ASSET_SOLID,
    panelColor    = STYLE.RESPAWN_PANEL_BG_COLOR,
    stretchArea   = STYLE.SA_PANEL,
    sw            = sw,
    sh            = sh,
    w             = w,
    h             = h,
    pad           = pad,
    zOrder        = 60,
    visible       = false,
    title         = nil,
  }, api)
  append_conns(self.conns, shell.conns)
  if shell.btnClose then
    shell.btnClose.Visible = false
    shell.btnClose.TouchEnabled = false
  end

  local panel = shell.panel
  self.nodes.mask = shell.mask
  self.nodes.scrim = shell.scrim
  self.nodes.panel = panel

  local topSec = resp.topSection
  local topPanel = world:CreateUnit("EUIImage", {
    Parent       = panel,
    Name         = "panel_respawnTopSection",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_TOP_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, w * 0.5, topSec.y),
    Size         = UiStyle.ToVector2(api, innerW, topSec.h),
    TouchEnabled = false,
    LocalZOrder  = 2,
  })
  self.nodes.topSection = topPanel
  self.nodes.statusBar = topPanel

  local topH = topSec.h
  local topPadX = 18 * scale
  local colGap = 16 * scale
  local usableTopW = innerW - 2 * topPadX
  local leftColW = math.floor((usableTopW - 2 * colGap) * 0.36)
  local midColW = math.floor((usableTopW - 2 * colGap) * 0.28)
  local rightColW = usableTopW - 2 * colGap - leftColW - midColW

  local leftStartX = topPadX
  local midCenterX = leftStartX + leftColW + colGap + midColW * 0.5
  local rightCenterX = innerW - topPadX - rightColW * 0.5

  local row1Y = topH - 28 * scale
  local row2Y = topH - 70 * scale

  self.nodes.titleLabel = UiStyle.CreateLabel(world, {
    parent       = topPanel,
    name         = "label_respawn_title",
    text         = "复活商店",
    x            = leftStartX + leftColW * 0.5,
    y            = row1Y,
    w            = leftColW,
    h            = 36 * scale,
    fontSize     = fsSub,
    textColor    = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  self.nodes.summaryLabel = UiStyle.CreateLabel(world, {
    parent       = topPanel,
    name         = "label_respawnSummary",
    text         = "本局战绩：0 击杀 · Lv.1 · 3 把刀",
    x            = leftStartX + leftColW * 0.5,
    y            = row2Y,
    w            = leftColW,
    h            = 34 * scale,
    fontSize     = fsBody,
    textColor    = STYLE.RESPAWN_TXT_MUTED_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  self.nodes.countdownLabel = UiStyle.CreateLabel(world, {
    parent       = topPanel,
    name         = "label_respawnCountdown",
    text         = "0s",
    x            = midCenterX,
    y            = topH - 36 * scale,
    w            = midColW,
    h            = 58 * scale,
    fontSize     = fsHero,
    textColor    = STYLE.RESPAWN_CD_NORMAL_COLOR,
    touchEnabled = false,
  }, api)

  self.nodes.countdownSubLabel = UiStyle.CreateLabel(world, {
    parent       = topPanel,
    name         = "label_respawnCountdownSub",
    text         = "后免费复活",
    x            = midCenterX,
    y            = topH - 76 * scale,
    w            = midColW,
    h            = 28 * scale,
    fontSize     = fsBadge,
    textColor    = STYLE.RESPAWN_TXT_MUTED_COLOR,
    touchEnabled = false,
  }, api)

  self.nodes.respawnTimesLabel = UiStyle.CreateLabel(world, {
    parent       = topPanel,
    name         = "label_respawnTimes",
    text         = "本局已复活 0 次",
    x            = rightCenterX,
    y            = row1Y,
    w            = rightColW,
    h            = 36 * scale,
    fontSize     = fsBody,
    textColor    = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
    hAlign       = hRight,
    touchEnabled = false,
  }, api)

  self.nodes.respawnCountLabel = UiStyle.CreateLabel(world, {
    parent       = topPanel,
    name         = "label_respawnCount",
    text         = "减复活符 0/12（已减少 0s）",
    x            = rightCenterX,
    y            = row2Y,
    w            = rightColW,
    h            = 32 * scale,
    fontSize     = fsBadge,
    textColor    = STYLE.RESPAWN_TXT_MUTED_COLOR,
    hAlign       = hRight,
    touchEnabled = false,
  }, api)

  local progW = innerW - 2 * topPadX
  local progH = math.max(14, math.floor(18 * scale))
  local progY = math.floor(68 * scale)
  local progBg = world:CreateUnit("EUIImage", {
    Parent       = topPanel,
    Name         = "img_respawnProgressBg",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_PROGRESS_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, innerW * 0.5, progY),
    Size         = UiStyle.ToVector2(api, progW, progH),
    TouchEnabled = false,
  })
  local progBar = world:CreateUnit("EUILoadingBar", {
    Parent       = progBg,
    Name         = "bar_respawnProgress",
    Image        = STYLE.ASSET_PROGRESS_FILL,
    Anchor       = UiStyle.ToVector2(api, 0, 0),
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, progW, progH),
    Percent      = 100,
    Direction    = enums and enums.EUIProgressDirection and enums.EUIProgressDirection.Normal or nil,
    Color        = UiStyle.ToColor(api, STYLE.HP_FILL_COLOR),
    TouchEnabled = false,
  })
  self.nodes.progressBg = progBg
  self.nodes.progressBar = progBar

  local pauseH = math.floor(44 * scale)
  local pauseBanner = world:CreateUnit("EUIImage", {
    Parent       = topPanel,
    Name         = "panel_pauseLockBanner",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_PAUSE_BORDER_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, innerW * 0.5, pauseH * 0.5 + 8 * scale),
    Size         = UiStyle.ToVector2(api, progW, pauseH),
    Visible      = false,
    TouchEnabled = false,
    LocalZOrder  = 5,
  })
  local pauseInner = world:CreateUnit("EUIImage", {
    Parent       = pauseBanner,
    Name         = "panel_pauseLockInner",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_PAUSE_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, progW * 0.5, pauseH * 0.5),
    Size         = UiStyle.ToVector2(api, progW - 4, pauseH - 4),
    TouchEnabled = false,
  })
  self.nodes.pauseBanner = pauseBanner

  local pInW = progW - 4
  local pInH = pauseH - 4
  local lockSize = math.floor(26 * scale)
  self.nodes.pauseLockIcon = world:CreateUnit("EUIImage", {
    Parent       = pauseInner,
    Name         = "img_pauseLockIcon",
    Image        = STYLE.ASSET_LOCK,
    Position     = UiStyle.ToVector2(api, 12 * scale + lockSize * 0.5, pInH * 0.5),
    Size         = UiStyle.ToVector2(api, lockSize, lockSize),
    TouchEnabled = false,
  })

  local cancelW = math.floor(216 * scale)
  local cancelH = math.max(32, math.floor(34 * scale))
  local pauseTxtW = math.max(120, pInW - lockSize - cancelW - 44 * scale)
  self.nodes.pauseLockLabel = UiStyle.CreateLabel(world, {
    parent       = pauseInner,
    name         = "label_pauseLockText",
    text         = "支付中，倒计时已暂停（0.0s）",
    x            = 18 * scale + lockSize + pauseTxtW * 0.5,
    y            = pInH * 0.5,
    w            = pauseTxtW,
    h            = pInH - 4,
    fontSize     = fsBadge,
    textColor    = STYLE.RESPAWN_PAUSE_TXT_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  local cancelHandle = UiStyle.CreateColorBtn(world, {
    parent        = pauseInner,
    name          = "btn_cancelPause",
    labelName     = "label_cancelPause",
    x             = pInW - cancelW * 0.5 - 8 * scale,
    y             = pInH * 0.5,
    w             = cancelW,
    h             = cancelH,
    color         = STYLE.RESPAWN_CANCEL_BG_COLOR,
    pressColor    = STYLE.RESPAWN_CANCEL_PRESS_COLOR,
    disabledColor = STYLE.RESPAWN_CTA_DISABLED_BG_COLOR,
    text          = "取消支付恢复",
    textColor     = STYLE.RESPAWN_CTA_BLUE_TXT_COLOR,
    fontSize      = fsBadge,
    onClick       = function()
      if self.ctx and self.ctx.onCancelPause then
        self.ctx.onCancelPause()
      end
    end,
  }, api)
  append_conns(self.conns, cancelHandle.conns)
  self.nodes.cancelPauseBtn = cancelHandle.root
  self.nodes.cancelPauseHandle = cancelHandle

  local midSec = resp.midSection
  local midPanel = world:CreateUnit("EUIImage", {
    Parent       = panel,
    Name         = "panel_respawnMidSection",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_MID_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, w * 0.5, midSec.y),
    Size         = UiStyle.ToVector2(api, innerW, midSec.h),
    TouchEnabled = false,
    LocalZOrder  = 2,
  })
  self.nodes.midSection = midPanel
  self.nodes.rightPanel = midPanel

  local gridPad = math.floor(14 * scale)
  local gridGap = math.floor(midSec.gap or (14 * scale))
  local cols = midSec.cols or 4
  local rows = midSec.rows or 2
  local gridInnerW = innerW - 2 * gridPad
  local gridInnerH = midSec.h - 2 * gridPad
  local cellW = math.floor((gridInnerW - (cols - 1) * gridGap) / cols)
  local cellH = math.floor((gridInnerH - (rows - 1) * gridGap) / rows)

  local buyBtnH = math.max(42, math.floor(52 * scale))

  for idx, goodsId in ipairs(SHOP_GOODS_ORDER) do
    local meta = SHOP_ITEM_META[goodsId]
    local colIdx = (idx - 1) % cols
    local rowIdx = math.floor((idx - 1) / cols)
    local cX = gridPad + colIdx * (cellW + gridGap) + cellW * 0.5
    local cY = midSec.h - gridPad - rowIdx * (cellH + gridGap) - cellH * 0.5

    local defaultBorder = meta.isCharm and STYLE.RESPAWN_CHARM_BORDER_COLOR or STYLE.RESPAWN_CARD_BORDER_COLOR
    local defaultBg = meta.isCharm and STYLE.RESPAWN_CHARM_BG_COLOR or STYLE.RESPAWN_CARD_BG_COLOR

    local cardBorder = world:CreateUnit("EUIImage", {
      Parent       = midPanel,
      Name         = "panel_shopCardBorder_" .. goodsId,
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, defaultBorder),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, cX, cY),
      Size         = UiStyle.ToVector2(api, cellW, cellH),
      TouchEnabled = false,
    })
    local cardBg = world:CreateUnit("EUIImage", {
      Parent       = cardBorder,
      Name         = "panel_shopCard_" .. goodsId,
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, defaultBg),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, cellW * 0.5, cellH * 0.5),
      Size         = UiStyle.ToVector2(api, cellW - 6, cellH - 6),
      TouchEnabled = false,
    })

    local cW = cellW - 6
    local cH = cellH - 6
    local slotSz = math.min(math.floor(62 * scale), math.floor(cH * 0.34))
    local woodSlot = UiStyle.CreateWoodSlot(world, {
      parent       = cardBg,
      name         = "slot_shop_" .. goodsId,
      x            = 12 * scale + slotSz * 0.5,
      y            = cH - 12 * scale - slotSz * 0.5,
      size         = slotSz,
      iconImage    = meta.icon,
      touchEnabled = false,
    }, api)
    append_conns(self.conns, woodSlot.conns)

    local infoX = 18 * scale + slotSz
    local infoW = math.max(80, cW - infoX - 12 * scale)
    local infoCenterX = infoX + infoW * 0.5

    local nameLabel = UiStyle.CreateLabel(world, {
      parent       = cardBg,
      name         = "label_shopName_" .. goodsId,
      text         = meta.title,
      x            = infoCenterX,
      y            = cH - 26 * scale,
      w            = infoW,
      h            = 34 * scale,
      fontSize     = fsBody,
      textColor    = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)

    local tierLabel = UiStyle.CreateLabel(world, {
      parent       = cardBg,
      name         = "label_shopTier_" .. goodsId,
      text         = string.format("永久 0/%d", to_int(meta.cap)),
      x            = infoCenterX,
      y            = cH - 60 * scale,
      w            = infoW,
      h            = 28 * scale,
      fontSize     = fsBadge,
      textColor    = STYLE.RESPAWN_TXT_MUTED_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)

    local totalStripW = cW - 22 * scale
    local totalStripH = math.floor(32 * scale)
    local totalStrip = world:CreateUnit("EUIImage", {
      Parent       = cardBg,
      Name         = "panel_shopTotal_" .. goodsId,
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, STYLE.RESPAWN_TOTAL_BG_COLOR),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, cW * 0.5, buyBtnH + 30 * scale),
      Size         = UiStyle.ToVector2(api, totalStripW, totalStripH),
      TouchEnabled = false,
    })
    local totalLabel = UiStyle.CreateLabel(world, {
      parent       = totalStrip,
      name         = "label_shopTotal_" .. goodsId,
      text         = "",
      x            = totalStripW * 0.5,
      y            = totalStripH * 0.5,
      w            = totalStripW - 14 * scale,
      h            = totalStripH,
      fontSize     = fsBadge,
      textColor    = STYLE.RESPAWN_TOTAL_TXT_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)

    local btnOuterW = cW - 22 * scale
    local buyHandle = UiStyle.CreateColorBtn(world, {
      parent        = cardBg,
      name          = "btn_shop_" .. goodsId,
      labelName     = "label_shopBtn_" .. goodsId,
      x             = cW * 0.5,
      y             = buyBtnH * 0.5 + 10 * scale,
      w             = btnOuterW,
      h             = buyBtnH,
      color         = STYLE.RESPAWN_BUY_OPEN_BG_COLOR,
      pressColor    = STYLE.RESPAWN_BUY_OPEN_PRESS_COLOR,
      disabledColor = STYLE.RESPAWN_BUY_CAPPED_BG_COLOR,
      text          = "+1 永久强化",
      textColor     = STYLE.RESPAWN_BUY_OPEN_TXT_COLOR,
      fontSize      = fsBody,
      onClick       = function()
        if self.ctx and self.ctx.onBuyShopItem then
          self.ctx.onBuyShopItem(goodsId)
        end
      end,
    }, api)
    append_conns(self.conns, buyHandle.conns)

    self.nodes.shopCards[goodsId] = {
      border         = cardBorder,
      bg             = cardBg,
      nameLabel      = nameLabel,
      tierLabel      = tierLabel,
      totalLabel     = totalLabel,
      buyBtn         = buyHandle.root,
      buyLabel       = buyHandle.label,
      buyHandle      = buyHandle,
      defaultBorder  = defaultBorder,
      defaultBg      = defaultBg,
    }
    self.cache.shop[goodsId] = {}
  end

  local lossCol = 3
  local lossRow = 1
  local lossX = gridPad + lossCol * (cellW + gridGap) + cellW * 0.5
  local lossY = midSec.h - gridPad - lossRow * (cellH + gridGap) - cellH * 0.5
  local lossBorder = world:CreateUnit("EUIImage", {
    Parent       = midPanel,
    Name         = "panel_lossCompareBorder",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_LOSS_BORDER_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, lossX, lossY),
    Size         = UiStyle.ToVector2(api, cellW, cellH),
    TouchEnabled = false,
  })
  local lossCard = world:CreateUnit("EUIImage", {
    Parent       = lossBorder,
    Name         = "panel_lossCompareCard",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_LOSS_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, cellW * 0.5, cellH * 0.5),
    Size         = UiStyle.ToVector2(api, cellW - 6, cellH - 6),
    TouchEnabled = false,
  })
  self.nodes.lossBorder = lossBorder
  self.nodes.lossCard = lossCard

  local lcW = cellW - 6
  local lcH = cellH - 6

  self.nodes.lossTitleLabel = UiStyle.CreateLabel(world, {
    parent       = lossCard,
    name         = "label_lossCompareTitle",
    text         = "免费复活将清零",
    x            = lcW * 0.5,
    y            = lcH - 26 * scale,
    w            = lcW - 24 * scale,
    h            = 34 * scale,
    fontSize     = fsBody,
    textColor    = STYLE.RESPAWN_LOSS_TITLE_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  self.nodes.keepLossLabel = UiStyle.CreateLabel(world, {
    parent       = lossCard,
    name         = "label_keepLossSummary",
    text         = "将清零局内成长与持有道具",
    x            = lcW * 0.5,
    y            = (lcH - 44 * scale) * 0.5,
    w            = lcW - 24 * scale,
    h            = math.max(60, lcH - 54 * scale),
    fontSize     = fsBadge,
    textColor    = STYLE.RESPAWN_LOSS_BODY_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  local botSec = resp.bottomSection
  local botPanel = world:CreateUnit("EUILayout", {
    Parent       = panel,
    Name         = "panel_respawnBottomSection",
    Position     = UiStyle.ToVector2(api, w * 0.5, botSec.y),
    Size         = UiStyle.ToVector2(api, innerW, botSec.h),
    TouchEnabled = false,
    LocalZOrder  = 2,
  })
  self.nodes.bottomSection = botPanel
  self.nodes.leftPanel = botPanel

  local ctaGap = botSec.ctaGap or (20 * scale)
  local leftCtaW = botSec.leftCtaW or botSec.ctaW or math.floor((innerW - ctaGap) * 0.42)
  local rightCtaW = botSec.rightCtaW or (innerW - ctaGap - leftCtaW)
  local ctaH = botSec.h
  local iconSz = math.floor(38 * scale)

  local coinHandle = UiStyle.CreateColorBtn(world, {
    parent        = botPanel,
    name          = "btn_shop_" .. GOODS_ID.COIN_RESPAWN,
    x             = leftCtaW * 0.5,
    y             = ctaH * 0.5,
    w             = leftCtaW,
    h             = ctaH,
    color         = STYLE.RESPAWN_CTA_BLUE_BG_COLOR,
    pressColor    = STYLE.RESPAWN_CTA_BLUE_PRESS_COLOR,
    disabledColor = STYLE.RESPAWN_CTA_DISABLED_BG_COLOR,
    stretchArea   = STYLE.SA_BTN,
    onClick       = function()
      if self.ctx and self.ctx.onBuyShopItem then
        self.ctx.onBuyShopItem(GOODS_ID.COIN_RESPAWN)
      end
    end,
  }, api)
  append_conns(self.conns, coinHandle.conns)
  local coinBtn = coinHandle.root
  self.nodes.coinCard = coinBtn
  self.nodes.autoBar = coinBtn
  self.nodes.coinBtn = coinBtn
  self.nodes.coinHandle = coinHandle

  local coinBtnW = leftCtaW
  local coinBtnH = ctaH
  world:CreateUnit("EUIImage", {
    Parent       = coinBtn,
    Name         = "img_coinGalleryIcon",
    Image        = STYLE.ASSET_GALLERY_COIN,
    Position     = UiStyle.ToVector2(api, 28 * scale + iconSz * 0.5, coinBtnH * 0.64),
    Size         = UiStyle.ToVector2(api, iconSz, iconSz),
    TouchEnabled = false,
  })
  UiStyle.CreateLabel(world, {
    parent       = coinBtn,
    name         = "label_coinCardTitle",
    text         = "快速复活",
    x            = coinBtnW * 0.5 + 18 * scale,
    y            = coinBtnH * 0.64,
    w            = coinBtnW - 88 * scale,
    h            = 44 * scale,
    fontSize     = fsSub,
    textColor    = STYLE.RESPAWN_CTA_BLUE_TXT_COLOR,
    touchEnabled = false,
  }, api)
  self.nodes.autoRespawnLabel = UiStyle.CreateLabel(world, {
    parent       = coinBtn,
    name         = "label_autoRespawnStatus",
    text         = "跳过 0s 等待 · 清空局内成长，保留全部永久强化",
    x            = coinBtnW * 0.5,
    y            = coinBtnH * 0.27,
    w            = coinBtnW - 32 * scale,
    h            = 36 * scale,
    fontSize     = fsBadge,
    textColor    = STYLE.RESPAWN_CTA_BLUE_SUB_COLOR,
    touchEnabled = false,
  }, api)

  local keepHandle = UiStyle.CreateColorBtn(world, {
    parent        = botPanel,
    name          = "btn_shop_" .. GOODS_ID.KEEP_RESPAWN,
    x             = leftCtaW + ctaGap + rightCtaW * 0.5,
    y             = ctaH * 0.5,
    w             = rightCtaW,
    h             = ctaH,
    color         = STYLE.RESPAWN_CTA_GOLD_BG_COLOR,
    pressColor    = STYLE.RESPAWN_CTA_GOLD_PRESS_COLOR,
    disabledColor = STYLE.RESPAWN_CTA_DISABLED_BG_COLOR,
    stretchArea   = STYLE.SA_BTN,
    onClick       = function()
      if self.ctx and self.ctx.onBuyShopItem then
        self.ctx.onBuyShopItem(GOODS_ID.KEEP_RESPAWN)
      end
    end,
  }, api)
  append_conns(self.conns, keepHandle.conns)
  local keepBtn = keepHandle.root
  self.nodes.keepCard = keepBtn
  self.nodes.keepBtn = keepBtn
  self.nodes.keepHandle = keepHandle

  local keepBtnW = rightCtaW
  local keepBtnH = ctaH
  world:CreateUnit("EUIImage", {
    Parent       = keepBtn,
    Name         = "img_keepBeanIcon",
    Image        = STYLE.ASSET_GOLD_BEAN,
    Position     = UiStyle.ToVector2(api, 34 * scale + iconSz * 0.5, keepBtnH * 0.64),
    Size         = UiStyle.ToVector2(api, iconSz, iconSz),
    TouchEnabled = false,
  })
  UiStyle.CreateLabel(world, {
    parent       = keepBtn,
    name         = "label_keepCardTitle",
    text         = "金豆保级复活",
    x            = keepBtnW * 0.5 + 16 * scale,
    y            = keepBtnH * 0.64,
    w            = keepBtnW - 100 * scale,
    h            = 48 * scale,
    fontSize     = fsTitle,
    textColor    = STYLE.RESPAWN_CTA_GOLD_TXT_COLOR,
    touchEnabled = false,
  }, api)
  self.nodes.keepDescLabel = UiStyle.CreateLabel(world, {
    parent       = keepBtn,
    name         = "label_keepCardDesc",
    text         = "100% 保留局内成长与持有道具 · 满血满刀立即重返",
    x            = keepBtnW * 0.5,
    y            = keepBtnH * 0.27,
    w            = keepBtnW - 36 * scale,
    h            = 38 * scale,
    fontSize     = fsBody,
    textColor    = STYLE.RESPAWN_CTA_GOLD_SUB_COLOR,
    touchEnabled = false,
  }, api)

  self._api = api
end

function UiRespawnShopView:Init(ctx)
  self:Destroy()
  build_view(self, ctx)
end

function UiRespawnShopView:Destroy()
  if self.conns then
    disconnect_all(self.conns)
  end
  if self.nodes and self.nodes.mask and self.nodes.mask.RemoveFromParent then
    pcall(self.nodes.mask.RemoveFromParent, self.nodes.mask)
  end
  self.nodes = nil
  self.cache = nil
  self.conns = nil
  self.ctx = nil
  self._api = nil
  self._lastHudStats = nil
end

function UiRespawnShopView:UpdateRespawn(respawnState, hudStats)
  if not self.nodes then
    return
  end
  if hudStats ~= nil then
    self._lastHudStats = hudStats
  end
  local rs = respawnState
  local cache = self.cache
  local nodes = self.nodes
  local api = self._api

  if not rs then
    set_dirty(cache, "visible", false, nodes.mask, "Visible")
    return
  end

  local isVisible = (rs.visible == true)
  set_dirty(cache, "visible", isVisible, nodes.mask, "Visible")
  if not isVisible then
    return
  end

  local hud = hudStats or rs.hudStats or self._lastHudStats or {}
  local remain = math.max(0.0, tonumber(rs.respawnRemain) or 0.0)
  local total = math.max(0.0, tonumber(rs.respawnTotal) or 0.0)
  local displaySec = to_int(rs.displaySeconds or ((remain > 1e-9) and math.ceil(remain - 1e-9) or 0))
  local respawnCount = to_int(rs.respawnCount)
  local charms = to_int(clamp(tonumber(rs.permRespawnCharmCount) or 0, 0, Config.MAX_RESPAWN_CHARMS))
  local isPaused = (rs.isPaused == true)
  local pauseRemain = math.max(0.0, tonumber(rs.pauseRemain) or 0.0)
  local isDead = (rs.state == nil) or (rs.state == Config.PLAYER_STATE.DEAD)

  local cdText = string.format("%ds", displaySec)
  set_dirty(cache, "cdText", cdText, nodes.countdownLabel, "Text")
  set_dirty_color(
    cache,
    "cdColor",
    isPaused and STYLE.RESPAWN_CD_PAUSED_COLOR or STYLE.RESPAWN_CD_NORMAL_COLOR,
    isPaused and "paused" or "normal",
    nodes.countdownLabel,
    "TextColor",
    api
  )

  local cdSubText
  if isPaused then
    cdSubText = "倒计时已冻结"
  elseif total > 0 then
    cdSubText = string.format("后免费复活（总 %ds）", to_int(math.ceil(total)))
  else
    cdSubText = "后免费复活"
  end
  set_dirty(cache, "cdSubText", cdSubText, nodes.countdownSubLabel, "Text")

  local pct = (total > 0) and clamp((remain / total) * 100, 0, 100) or 0
  local roundedPct = math.floor(pct * 2 + 0.5) * 0.5
  set_dirty(cache, "progressPct", roundedPct, nodes.progressBar, "Percent")
  set_dirty_color(
    cache,
    "progressColor",
    isPaused and STYLE.RESPAWN_PROGRESS_PAUSED_COLOR or STYLE.HP_FILL_COLOR,
    isPaused and "paused" or "normal",
    nodes.progressBar,
    "Color",
    api
  )

  local killCnt = to_int(hud.killCount)
  local bladeLv = math.max(1, to_int(hud.bladeLevel or Config.BASE_LEVEL))
  local bladeCnt = math.max(0, to_int(hud.bladeCount or Config.BASE_BLADE_COUNT))
  local summaryText = string.format("本局战绩：%d 击杀 · Lv.%d · %d 把刀", killCnt, bladeLv, bladeCnt)
  set_dirty(cache, "summaryText", summaryText, nodes.summaryLabel, "Text")

  local timesText = string.format("本局已复活 %d 次", respawnCount)
  set_dirty(cache, "timesText", timesText, nodes.respawnTimesLabel, "Text")

  local countText = string.format("减复活符 %d/%d（已减少 %ds）", charms, to_int(Config.MAX_RESPAWN_CHARMS), charms * 5)
  set_dirty(cache, "countText", countText, nodes.respawnCountLabel, "Text")

  set_dirty(cache, "isPaused", isPaused, nodes.pauseBanner, "Visible")
  if isPaused then
    local pauseText = string.format("支付中，倒计时已暂停（%.1fs，剩余 %ds）", pauseRemain, displaySec)
    set_dirty(cache, "pauseText", pauseText, nodes.pauseLockLabel, "Text")
    set_dirty_disabled(cache, "cancelDisabled", false, nodes.cancelPauseHandle)
  end

  local perm = rs.permStats or hud.permStats or {}
  local run = read_run_stats(hud)
  local heldKey = hud.heldItem or ""
  local heldMeta = (heldKey ~= "") and UiStyle.HELD_ITEM_META[heldKey] or nil
  local hasLoss, growthCount, lossSummary = build_loss_summary(run, heldMeta)

  set_dirty(cache, "lossSummary", lossSummary, nodes.keepLossLabel, "Text")
  set_dirty(cache, "lossTitle", hasLoss and "免费复活将清零" or "本局暂无局内损失", nodes.lossTitleLabel, "Text")

  local lossToneKey = hasLoss and "loss" or "zero"
  set_dirty_color(
    cache, "lossBorderColor",
    hasLoss and STYLE.RESPAWN_LOSS_BORDER_COLOR or STYLE.RESPAWN_CAPPED_BORDER_COLOR,
    lossToneKey, nodes.lossBorder, "Color", api
  )
  set_dirty_color(
    cache, "lossBgColor",
    hasLoss and STYLE.RESPAWN_LOSS_BG_COLOR or STYLE.RESPAWN_CAPPED_BG_COLOR,
    lossToneKey, nodes.lossCard, "Color", api
  )
  set_dirty_color(
    cache, "lossTitleColor",
    hasLoss and STYLE.RESPAWN_LOSS_TITLE_COLOR or STYLE.RESPAWN_BUY_CAPPED_TXT_COLOR,
    lossToneKey, nodes.lossTitleLabel, "TextColor", api
  )
  set_dirty_color(
    cache, "lossBodyColor",
    hasLoss and STYLE.RESPAWN_LOSS_BODY_COLOR or STYLE.RESPAWN_TXT_MUTED_COLOR,
    lossToneKey, nodes.keepLossLabel, "TextColor", api
  )

  local keepDescText
  if hasLoss then
    local itemPart = heldMeta and ("与【" .. heldMeta.label .. "】") or ""
    if growthCount > 0 then
      keepDescText = string.format("100%% 保留本局 %d 项成长%s · 满血满刀立即重返", growthCount, itemPart)
    else
      keepDescText = string.format("100%% 保留持有道具【%s】· 满血满刀立即重返", heldMeta.label)
    end
  else
    keepDescText = "满血满刀立即重返战场（本局暂无局内成长可损失）"
  end
  set_dirty(cache, "keepDescText", keepDescText, nodes.keepDescLabel, "Text")

  local autoText = string.format(
    "跳过 %ds 等待 · 清空局内成长，保留全部永久强化",
    displaySec
  )
  set_dirty(cache, "autoText", autoText, nodes.autoRespawnLabel, "Text")

  local items = rs.shopItems or Protocol.build_shop_items(perm, charms, isDead)
  local byId = {}
  for _, item in ipairs(items) do
    if item and item.goodsId then
      byId[item.goodsId] = item
    end
  end

  local keepItem = byId[GOODS_ID.KEEP_RESPAWN]
  local keepDisabled = (keepItem and keepItem.disabled == true) or (not isDead)
  set_dirty_disabled(cache, "keepDisabled", keepDisabled, nodes.keepHandle)

  local coinItem = byId[GOODS_ID.COIN_RESPAWN]
  local coinDisabled = (coinItem and coinItem.disabled == true) or (not isDead)
  set_dirty_disabled(cache, "coinDisabled", coinDisabled, nodes.coinHandle)

  for _, goodsId in ipairs(SHOP_GOODS_ORDER) do
    local card = nodes.shopCards[goodsId]
    local cCache = cache.shop[goodsId]
    local meta = SHOP_ITEM_META[goodsId]
    local item = byId[goodsId]

    if card and meta then
      local cur = to_int((item and item.current) or (meta.permKey == "charm" and charms or (perm[meta.permKey] or 0)))
      local maxCap = to_int((item and item.max) or meta.cap)
      local isCapped = (item and item.capped == true) or (cur >= maxCap)
      local isDisabled = (item and item.disabled == true) or isCapped

      local tierText = (meta.permKey == "charm")
        and string.format("已购 %d/%d（-%ds）", cur, maxCap, cur * 5)
        or string.format("永久 %d/%d · 局内+%d", cur, maxCap, to_int(run[meta.permKey]))
      set_dirty(cCache, "tierText", tierText, card.tierLabel, "Text")

      local totalText = format_combined_vs_cap(meta.permKey, cur, run[meta.permKey] or 0, hud)
      set_dirty(cCache, "totalText", totalText, card.totalLabel, "Text")

      local capStateKey = (isCapped or isDisabled) and "capped" or "open"
      set_dirty_disabled(cCache, "disabled", isDisabled, card.buyHandle)
      set_dirty(cCache, "btnText", (isCapped or isDisabled) and "已满档" or "+1 永久强化", card.buyLabel, "Text")

      set_dirty_color(
        cCache, "cardBorder",
        (isCapped or isDisabled) and STYLE.RESPAWN_CAPPED_BORDER_COLOR or card.defaultBorder,
        capStateKey, card.border, "Color", api
      )
      set_dirty_color(
        cCache, "cardBg",
        (isCapped or isDisabled) and STYLE.RESPAWN_CAPPED_BG_COLOR or card.defaultBg,
        capStateKey, card.bg, "Color", api
      )
      set_dirty_color(
        cCache, "btnTxtColor",
        (isCapped or isDisabled) and STYLE.RESPAWN_BUY_CAPPED_TXT_COLOR or STYLE.RESPAWN_BUY_OPEN_TXT_COLOR,
        capStateKey, card.buyLabel, "TextColor", api
      )
    end
  end
end

return UiRespawnShopView
