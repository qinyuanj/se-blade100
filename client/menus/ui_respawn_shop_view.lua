local Config = require("common.kernel.api").Config
local Stats = require("common.kernel.api").Stats
local Protocol = require("common.protocol.api").Protocol
local UiStyle = require("client.ui_kit.api").UiStyle
local UiLayout = require("client.ui_kit.api").UiLayout
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives
local PriceDisplay = require("client.ui_kit.api").PriceDisplay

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

local clamp = EuiPrimitives.clamp
local to_int = EuiPrimitives.to_round_int
local scaled_font = EuiPrimitives.scaled_font
local fit_font = EuiPrimitives.fit_font
local bind_conn = EuiPrimitives.bind_conn
local append_conns = EuiPrimitives.append_conns
local disconnect_all = EuiPrimitives.disconnect_all
local resolve_runtime = EuiPrimitives.resolve_runtime
local set_dirty = EuiPrimitives.set_dirty
local set_dirty_color = EuiPrimitives.set_dirty_color
local set_rect = EuiPrimitives.set_rect
local relayout_label = EuiPrimitives.relayout_label
local relayout_color_btn = EuiPrimitives.relayout_color_btn
local relayout_wood_slot = EuiPrimitives.relayout_wood_slot

local function format_wait_seconds(seconds)
  local tenths = math.floor(math.max(0, tonumber(seconds) or 0) * 10 + 0.5)
  if tenths % 10 == 0 then
    return string.format("%d", tenths / 10)
  end
  return string.format("%.1f", tenths / 10)
end

local function fit_text_font(baseFs, boxW, text, minPx)
  local fs = math.max(1, math.floor((tonumber(baseFs) or 0) + 0.5))
  local floorPx = math.max(1, tonumber(minPx) or 8)
  local width = EuiPrimitives.estimate_text_width(text or "", fs)
  if width > 0 and boxW > 0 and width > boxW then
    fs = math.max(floorPx, math.floor(fs * boxW / width))
  end
  return math.max(floorPx, fs)
end

local BASE_LEVEL = Config.BASE_LEVEL or 0
local MAX_LEVEL = Config.MAX_LEVEL or 20
local MAX_ATK_DISPLAY = to_int(Stats.blade_max_dur(MAX_LEVEL))
local MAX_CNT_DISPLAY = to_int(Config.MAX_BLADE_COUNT)
local MAX_SPD_DISPLAY = to_int(Config.MAX_BLADE_SPEED_DEG)
local STEP_MOVE_PCT_DISPLAY = to_int((Config.STEP_WALK_SPEED_PCT or 0.10) * 100)
local BASE_MOVE_PCT_DISPLAY = 100
local MAX_MOVE_PCT_DISPLAY = BASE_MOVE_PCT_DISPLAY + to_int(Config.MAX_MOVE_STEPS or 20) * STEP_MOVE_PCT_DISPLAY
local STEP_HP_DISPLAY = to_int(Config.STEP_MAX_HEALTH or 100)
local MAX_HP_DISPLAY = to_int(
  Config.MAX_HEALTH_CAP or (Config.BASE_MAX_HEALTH + (Config.MAX_HP_STEPS or 20) * STEP_HP_DISPLAY)
)

local function resolve_stat_level_from_step(step)
  return to_int(clamp(BASE_LEVEL + to_int(step), BASE_LEVEL, MAX_LEVEL))
end

local function resolve_cnt_level(bladeCount)
  return resolve_stat_level_from_step(to_int(bladeCount) - to_int(Config.BASE_BLADE_COUNT))
end

local function resolve_spd_level(bladeSpeedDeg)
  local step = (tonumber(bladeSpeedDeg) - Config.BASE_BLADE_SPEED_DEG) / Config.STEP_BLADE_SPEED_DEG
  return resolve_stat_level_from_step(step)
end

local function resolve_len_level(bladeLength)
  local step = (tonumber(bladeLength) - Config.BASE_BLADE_LENGTH) / Config.STEP_BLADE_LENGTH
  return resolve_stat_level_from_step(step)
end

local SHOP_ITEM_META = {
  [GOODS_ID.PERM_LV] = {
    title   = "刀攻",
    effect  = "初始刀攻永久+10",
    permKey = "lv",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_LV],
    formatLines = function(ctx)
      local initStats, pre = ctx.initStats, ctx.preDeathStats
      local initLv = to_int(clamp(initStats.bladeLevel or BASE_LEVEL, BASE_LEVEL, MAX_LEVEL))
      local preLv = to_int(clamp(pre.bladeLevel or BASE_LEVEL, BASE_LEVEL, MAX_LEVEL))
      return
        string.format("初始：Lv.%d %d/%d", initLv, to_int(initStats.bladeMaxDur), MAX_ATK_DISPLAY),
        string.format("阵亡前：Lv.%d %d/%d", preLv, to_int(pre.bladeMaxDur), MAX_ATK_DISPLAY)
    end,
  },
  [GOODS_ID.PERM_CNT] = {
    title   = "刀数",
    effect  = "初始刀数永久+1",
    permKey = "cnt",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_CNT],
    formatLines = function(ctx)
      local initStats, pre = ctx.initStats, ctx.preDeathStats
      local initLv = resolve_cnt_level(initStats.bladeCount)
      local preLv = resolve_cnt_level(pre.bladeCount)
      return
        string.format("初始：Lv.%d %d/%d", initLv, to_int(initStats.bladeCount), MAX_CNT_DISPLAY),
        string.format("阵亡前：Lv.%d %d/%d", preLv, to_int(pre.bladeCount), MAX_CNT_DISPLAY)
    end,
  },
  [GOODS_ID.PERM_SPD] = {
    title   = "转速",
    effect  = "初始转速永久+15°",
    permKey = "spd",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_SPD],
    formatLines = function(ctx)
      local initStats, pre = ctx.initStats, ctx.preDeathStats
      local initLv = resolve_spd_level(initStats.bladeSpeedDeg)
      local preLv = resolve_spd_level(pre.bladeSpeedDeg)
      return
        string.format("初始：Lv.%d %d/%d°/s", initLv, to_int(initStats.bladeSpeedDeg), MAX_SPD_DISPLAY),
        string.format("阵亡前：Lv.%d %d/%d°/s", preLv, to_int(pre.bladeSpeedDeg), MAX_SPD_DISPLAY)
    end,
  },
  [GOODS_ID.PERM_LEN] = {
    title   = "刀长",
    effect  = "初始刀长永久+0.5m",
    permKey = "len",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_LEN],
    formatLines = function(ctx)
      local initStats, pre = ctx.initStats, ctx.preDeathStats
      local initLv = resolve_len_level(initStats.bladeLength)
      local preLv = resolve_len_level(pre.bladeLength)
      return
        string.format("初始：Lv.%d %.1f/%.1fm", initLv, initStats.bladeLength, Config.MAX_BLADE_LENGTH),
        string.format("阵亡前：Lv.%d %.1f/%.1fm", preLv, pre.bladeLength, Config.MAX_BLADE_LENGTH)
    end,
  },
  [GOODS_ID.PERM_MOVE] = {
    title   = "移速",
    effect  = "初始移速永久+10%",
    permKey = "move",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_MOVE],
    formatLines = function(ctx)
      local initStats, pre = ctx.initStats, ctx.preDeathStats
      local initSteps = to_int(initStats.moveSteps)
      local preSteps = to_int(pre.moveSteps)
      local initLv = resolve_stat_level_from_step(initSteps)
      local preLv = resolve_stat_level_from_step(preSteps)
      return
        string.format("初始：Lv.%d %d%%/%d%%", initLv, BASE_MOVE_PCT_DISPLAY + initSteps * STEP_MOVE_PCT_DISPLAY, MAX_MOVE_PCT_DISPLAY),
        string.format("阵亡前：Lv.%d %d%%/%d%%", preLv, BASE_MOVE_PCT_DISPLAY + preSteps * STEP_MOVE_PCT_DISPLAY, MAX_MOVE_PCT_DISPLAY)
    end,
  },
  [GOODS_ID.PERM_HP] = {
    title   = "生命上限",
    effect  = "初始生命永久+100",
    permKey = "hp",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_HP],
    formatLines = function(ctx)
      local initStats, pre = ctx.initStats, ctx.preDeathStats
      local initLv = resolve_stat_level_from_step(initStats.hpSteps)
      local preLv = resolve_stat_level_from_step(pre.hpSteps)
      return
        string.format("初始：Lv.%d %d/%d", initLv, to_int(initStats.maxHealth), MAX_HP_DISPLAY),
        string.format("阵亡前：Lv.%d %d/%d", preLv, to_int(pre.maxHealth), MAX_HP_DISPLAY)
    end,
  },
  [GOODS_ID.RESPAWN_CHARM] = {
    title   = "减时卡",
    effect  = "复活等待永久-5秒",
    permKey = "charm",
    cap     = Config.MAX_RESPAWN_CHARMS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.RESPAWN_CHARM],
    isCharm = true,
    formatLines = function(ctx)
      local baseSec = to_int(Stats.respawn_wait_seconds(ctx.respawnCount, 0))
      return
        string.format("本次等待：%ss（原 %ds）", format_wait_seconds(ctx.waitSeconds), baseSec),
        string.format("已购数量：%d/%d张", ctx.current, to_int(Config.MAX_RESPAWN_CHARMS))
    end,
  },
}

local LONGEST_TIER_TEXT, LONGEST_STRIP_TEXT
do
  local function pick_longest(candidates)
    local bestText, bestWidth = "", -1
    for _, text in ipairs(candidates) do
      local width = EuiPrimitives.estimate_text_width(text, 100)
      if width > bestWidth then
        bestText, bestWidth = text, width
      end
    end
    return bestText
  end
  local tierCandidates = {}
  for _, meta in pairs(SHOP_ITEM_META) do
    tierCandidates[#tierCandidates + 1] = meta.effect or ""
  end
  LONGEST_TIER_TEXT = pick_longest(tierCandidates)
  LONGEST_STRIP_TEXT = pick_longest({
    "阵亡前：Lv.20 360/360°/s",
    "阵亡前：Lv.20 290%/300%",
    "阵亡前：Lv.20 2500/2500",
    "阵亡前：Lv.20 22/22",
    "阵亡前：Lv.20 12.0/12.0m",
    "本次等待：60s（原 60s）",
    "已购数量：9/9张",
  })
end

local RUN_LOSS_FIELDS = {
  { key = "lv",   label = "等级" },
  { key = "cnt",  label = "刀数" },
  { key = "spd",  label = "转速" },
  { key = "len",  label = "刀长" },
  { key = "move", label = "移速" },
  { key = "hp",   label = "血量" },
}

local function read_run_stats(hudStats, respawnState)
  local src = (type(hudStats) == "table" and type(hudStats.runStats) == "table") and hudStats.runStats
    or ((type(respawnState) == "table" and type(respawnState.runStats) == "table") and respawnState.runStats or nil)
    or ((type(respawnState) == "table" and type(respawnState.preDeathStats) == "table" and type(respawnState.preDeathStats.runStats) == "table") and respawnState.preDeathStats.runStats or nil)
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


local function freeze_pre_death_stats(hudStats, permStats, runStats)
  return Protocol.normalize_pre_death_stats(hudStats, permStats, runStats)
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
    return false, 0, "局内成长均为 0 · 无道具\n无需保级，等待倒计时或立即复活"
  end

  local growthLine = (growthCount > 0)
    and ("将清零：" .. table.concat(parts, " · "))
    or "将清零：无局内成长"
  local itemLine = heldMeta and ("丢失道具：【" .. heldMeta.label .. "】") or nil
  local body = itemLine and (growthLine .. "\n" .. itemLine) or growthLine
  return true, growthCount, body
end

function UiRespawnShopView.new()
  local self = setmetatable({}, UiRespawnShopView)
  self.ctx = nil
  self.nodes = nil
  self.cache = nil
  self._layoutCache = nil
  self.conns = nil
  self._api = nil
  self._shell = nil
  self._layout = nil
  self._metrics = nil
  self._lastHudStats = nil
  self._lastRespawnState = nil
  self._frozenPreDeathStats = nil
  self._frozenPreDeathKey = nil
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

local function compute_cta_metrics(btnW, btnH, scale, baseTitleFs, baseSubFs)
  local padX = math.min(20 * scale, math.max(2, btnW * 0.05))
  local padY = math.min(12 * scale, math.max(1, btnH * 0.08))
  local rowGap = math.min(10 * scale, math.max(1, btnH * 0.06))
  local availH = math.max(2, btnH - 2 * padY - rowGap)

  local topRowH = math.min(math.floor(48 * scale), math.max(2, math.floor(availH * 0.56)))
  local botRowH = math.min(math.floor(38 * scale), math.max(2, math.floor(availH - topRowH)))
  if topRowH + botRowH > availH then
    topRowH = math.max(1, math.floor(availH * 0.56))
    botRowH = math.max(1, availH - topRowH)
  end
  local blockH = topRowH + rowGap + botRowH
  local blockBottom = (btnH - blockH) * 0.5
  local botRowY = blockBottom + botRowH * 0.5
  local topRowY = blockBottom + botRowH + rowGap + topRowH * 0.5

  local iconSz = math.max(4, math.min(math.floor(38 * scale), topRowH, math.floor(btnW * 0.16)))
  local iconGap = math.min(10 * scale, math.max(1, btnW * 0.03))
  local iconX = padX + iconSz * 0.5
  local titleLeft = padX + iconSz + iconGap
  local titleW = math.max(4, btnW - titleLeft - padX)
  local titleX = titleLeft + titleW * 0.5
  local subW = math.max(4, btnW - 2 * padX)

  return {
    iconX   = iconX,
    iconY   = topRowY,
    iconSz  = iconSz,
    titleX  = titleX,
    titleY  = topRowY,
    titleW  = titleW,
    titleH  = topRowH,
    titleFs = fit_font(baseTitleFs, topRowH),
    subX    = btnW * 0.5,
    subY    = botRowY,
    subW    = subW,
    subH    = botRowH,
    subFs   = fit_font(baseSubFs, botRowH),
  }
end

local function compute_card_metrics(cellW, cellH, scale)
  local cardInset = math.min(3, math.max(1, math.floor(math.min(cellW, cellH) * 0.08)))
  local cW = math.max(4, cellW - 2 * cardInset)
  local cH = math.max(4, cellH - 2 * cardInset)
  local cardPadX = math.min(5 * scale, math.max(2, cW * 0.03))
  local cardPadY = math.min(10 * scale, math.max(1, cH * 0.045))
  local cardRowGap = math.min(8 * scale, math.max(1, cH * 0.03))
  local availCardH = math.max(4, cH - 2 * cardPadY - 2 * cardRowGap)
  local targetBuyH = math.max(24, math.floor(56 * scale))
  local targetHeaderH = math.max(28, math.floor(78 * scale))
  local targetStripH = math.max(24, math.floor(82 * scale))
  local buyBtnH, totalStripH, headerH, stripGap
  if targetBuyH + targetStripH + targetHeaderH <= availCardH then
    buyBtnH = targetBuyH
    headerH = targetHeaderH
    local extraH = availCardH - buyBtnH - headerH - targetStripH
    totalStripH = targetStripH + math.floor(extraH * 0.65)
    stripGap = math.min(math.floor(12 * scale), math.max(cardRowGap, availCardH - buyBtnH - totalStripH - headerH))
  else
    local sumH = targetBuyH + targetStripH + targetHeaderH
    buyBtnH = math.max(6, math.floor(availCardH * (targetBuyH / sumH)))
    local remH = math.max(2, availCardH - buyBtnH)
    local nonBuySum = targetStripH + targetHeaderH
    totalStripH = math.max(4, math.min(remH - 2, math.floor(remH * (targetStripH / nonBuySum))))
    headerH = math.max(2, remH - totalStripH)
    stripGap = cardRowGap
  end

  local buyBtnY = cardPadY + buyBtnH * 0.5
  local totalStripY = cardPadY + buyBtnH + stripGap + totalStripH * 0.5
  local headerTopY = cH - cardPadY
  local headerBottomY = headerTopY - headerH
  local slotSz = math.max(4, math.min(math.floor(50 * scale), math.floor(headerH), math.floor(cW * 0.22)))
  local slotCenterX = cardPadX + slotSz * 0.5
  local slotCenterY = headerBottomY + headerH * 0.5
  local infoColGap = math.min(8 * scale, math.max(1, cW * 0.03))
  local infoX = cardPadX + slotSz + infoColGap
  local infoW = math.max(4, cW - infoX - cardPadX)
  local infoCenterX = infoX + infoW * 0.5
  local tierGap = (headerH >= 5) and math.max(1, math.min(math.floor(4 * scale), headerH - 4)) or 0
  local availHeaderH = math.max(2, headerH - tierGap)
  local nameH = math.max(1, math.min(availHeaderH - 1, math.floor(availHeaderH * 0.56)))
  local tierH = math.max(1, availHeaderH - nameH)
  local nameY = headerTopY - nameH * 0.5
  local tierY = headerBottomY + tierH * 0.5
  local totalStripW = math.max(4, cW - 2 * cardPadX)
  local totalLabelW = math.max(4, totalStripW)
  local stripPadY = math.min(math.floor(6 * scale), math.max(1, math.floor(totalStripH * 0.08)))
  local stripRowGap = (totalStripH >= 8) and math.min(math.floor(4 * scale), math.max(1, math.floor(totalStripH * 0.05))) or 0
  local stripInnerH = math.max(2, totalStripH - 2 * stripPadY - stripRowGap)
  local stripRowH = math.max(1, math.floor(stripInnerH * 0.5))
  local stripTopRowY = totalStripH - stripPadY - stripRowH * 0.5
  local stripBotRowY = stripPadY + stripRowH * 0.5

  local fsCardName = fit_text_font(
    fit_font(scaled_font(36, scale, 22), nameH),
    infoW,
    "生命上限",
    10
  )
  local fsCardTier = fit_text_font(
    fit_font(scaled_font(26, scale, 18), tierH),
    infoW,
    LONGEST_TIER_TEXT,
    10
  )
  local fsCardTotal = fit_text_font(
    fit_font(scaled_font(27, scale, 16), stripRowH),
    totalLabelW,
    LONGEST_STRIP_TEXT,
    10
  )
  local fsCardBuy = fit_text_font(
    fit_font(scaled_font(30, scale, 20), buyBtnH),
    totalStripW,
    "已购满",
    10
  )

  return {
    cW = cW,
    cH = cH,
    slotSz = slotSz,
    slotCenterX = slotCenterX,
    slotCenterY = slotCenterY,
    infoCenterX = infoCenterX,
    infoW = infoW,
    nameY = nameY,
    nameH = nameH,
    tierY = tierY,
    tierH = tierH,
    totalStripW = totalStripW,
    totalStripH = totalStripH,
    totalStripY = totalStripY,
    totalLabelW = totalLabelW,
    stripRowH = stripRowH,
    stripTopRowY = stripTopRowY,
    stripBotRowY = stripBotRowY,
    buyBtnW = totalStripW,
    buyBtnH = buyBtnH,
    buyBtnY = buyBtnY,
    fsCardName = fsCardName,
    fsCardTier = fsCardTier,
    fsCardTotal = fsCardTotal,
    fsCardBuy = fsCardBuy,
  }
end

local function compute_loss_metrics(cardW, cardH, scale)
  local padX = math.min(12 * scale, math.max(2, cardW * 0.05))
  local padY = math.min(10 * scale, math.max(2, cardH * 0.06))
  local gap = math.min(6 * scale, math.max(1, cardH * 0.04))
  local titleH = math.min(math.floor(34 * scale), math.max(4, math.floor((cardH - 2 * padY - gap) * 0.32)))
  local bodyH = math.max(4, cardH - 2 * padY - titleH - gap)
  local titleY = cardH - padY - titleH * 0.5
  local bodyY = padY + bodyH * 0.5
  local textW = math.max(4, cardW - 2 * padX)
  local fsTitle = fit_text_font(fit_font(scaled_font(28, scale, 15), titleH), textW, "免费复活将清零", 8)
  local fsBody = fit_font(scaled_font(22, scale, 11), bodyH * 0.48)
  return {
    titleH = titleH,
    bodyH = bodyH,
    titleY = titleY,
    bodyY = bodyY,
    textW = textW,
    fsTitle = fsTitle,
    fsBody = fsBody,
  }
end

local function compute_respawn_metrics(layout)
  local scale = layout.scale or 1.0
  local resp = layout.respawn
  local w = resp.modalW
  local h = resp.modalH
  local pad = resp.pad
  local innerW = math.max(16, w - 2 * pad)

  local fsHero = scaled_font(STYLE.FONT_HERO, scale, 22)
  local fsTitle = scaled_font(STYLE.FONT_TITLE, scale, 18)
  local fsSub = scaled_font(STYLE.FONT_SUBTITLE, scale, 15)
  local fsBody = scaled_font(STYLE.FONT_BODY, scale, 13)
  local fsBadge = scaled_font(STYLE.FONT_BADGE, scale, 12)

  local lp = resp.leftPanel
  local rp = resp.rightPanel
  local lw = math.max(4, lp.w)
  local lh = math.max(4, lp.h)
  local rw = math.max(4, rp.w)
  local rh = math.max(4, rp.h)

  local lpad = math.min(12 * scale, math.max(2, lw * 0.04), lh * 0.02)
  local luw = math.max(8, lw - 2 * lpad)
  local luh = math.max(8, lh - 2 * lpad)
  local lgap = math.min(8 * scale, math.max(1, luh * 0.012))

  local headerH = math.min(38 * scale, math.max(8, luh * 0.06))
  local statsH = math.min(132 * scale, math.max(18, luh * 0.16))
  local countH = math.min(138 * scale, math.max(20, luh * 0.19))
  local progH = math.min(16 * scale, math.max(4, luh * 0.014))
  local pauseH = math.min(46 * scale, math.max(10, luh * 0.06))
  local gapCount = 6
  local ctaTotal = luh - (headerH + statsH + countH + progH + pauseH) - gapCount * lgap
  local minCtaTotal = 18
  if ctaTotal < minCtaTotal then
    local nonCtaH = headerH + statsH + countH + progH + pauseH
    local targetNonCta = math.max(1, luh - gapCount * lgap - minCtaTotal)
    local ratio = targetNonCta / math.max(1, nonCtaH)
    headerH = headerH * ratio
    statsH = statsH * ratio
    countH = countH * ratio
    progH = math.max(2, progH * ratio)
    pauseH = math.max(4, pauseH * ratio)
    ctaTotal = math.max(2, luh - (headerH + statsH + countH + progH + pauseH) - gapCount * lgap)
  end
  local coinH = math.max(4, math.floor(ctaTotal * 0.44))
  local keepH = math.max(4, ctaTotal - coinH)

  local top = lpad + luh
  local headerY = top - headerH * 0.5
  top = top - headerH - lgap

  local statsTop = top
  local statsY = top - statsH * 0.5
  local timesH = math.min(24 * scale, math.max(6, statsH * 0.18))
  local mainStatsH = math.max(4, statsH - timesH)
  local statGap = math.min(8 * scale, math.max(1, luw * 0.03))
  local statCellW = math.max(4, (luw - statGap) * 0.5)
  local leftStatX = lpad + statCellW * 0.5
  local rightStatX = lpad + statCellW + statGap + statCellW * 0.5
  local statValueH = math.max(4, mainStatsH * 0.56)
  local statCaptionH = math.max(4, mainStatsH - statValueH)
  local statValueY = statsTop - statValueH * 0.5
  local statCaptionY = statsTop - statValueH - statCaptionH * 0.5
  local timesY = statsTop - statsH + timesH * 0.5
  top = top - statsH - lgap

  local countTop = top
  local countLabelH = math.max(4, countH * 0.58)
  local countSubH = math.max(4, countH - countLabelH)
  local cdY = countTop - countLabelH * 0.5
  local cdSubY = countTop - countLabelH - countSubH * 0.5
  top = top - countH - lgap

  local progY = top - progH * 0.5
  top = top - progH - lgap
  local pauseY = top - pauseH * 0.5
  top = top - pauseH - lgap
  local coinY = top - coinH * 0.5
  top = top - coinH - lgap
  local keepY = top - keepH * 0.5

  local pauseInset = (pauseH >= 14) and math.min(2, math.max(1, math.floor(pauseH * 0.12))) or 0
  local pInW = math.max(4, luw - 2 * pauseInset)
  local pInH = math.max(4, pauseH - 2 * pauseInset)
  local lockPadL = math.min(10 * scale, pInW * 0.03)
  local cancelPadR = math.min(8 * scale, pInW * 0.025)
  local pauseInnerGap = math.min(6 * scale, pInW * 0.02)
  local lockSize = math.max(4, math.min(math.floor(24 * scale), math.max(4, pInH - 2), math.floor(pInW * 0.1)))
  local cancelW = math.max(20, math.min(math.floor(180 * scale), math.floor(pInW * 0.42)))
  cancelW = math.min(cancelW, math.max(8, pInW - lockSize - lockPadL - cancelPadR - 2 * pauseInnerGap - 4))
  local cancelH = math.max(4, math.min(pInH - 2, math.max(18, math.floor(30 * scale))))
  local pauseTxtLeft = lockPadL + lockSize + pauseInnerGap
  local pauseTxtRight = pInW - cancelPadR - cancelW - pauseInnerGap
  local pauseTxtW = math.max(4, pauseTxtRight - pauseTxtLeft)
  local pauseTxtX = pauseTxtLeft + pauseTxtW * 0.5
  local cancelX = pInW - cancelPadR - cancelW * 0.5

  local rpad = math.min(10 * scale, math.max(2, rw * 0.02), rh * 0.02)
  local rtitleH = math.min(38 * scale, math.max(1, rh * 0.05))
  local rgap = math.min(10 * scale, math.max(2, rw * 0.015), rh * 0.015)
  local rcontentTop = rh - rpad - rtitleH - rgap
  local rcontentBottom = rpad
  local rcontentH = math.max(4, rcontentTop - rcontentBottom)
  local rbottomRowH = math.max(4, rcontentH * 0.25)
  local rpermGridH = math.max(4, rcontentH - rbottomRowH - 2 * rgap)
  local rrowH = math.max(4, (rpermGridH - rgap) / 2)
  local rcellW = math.max(4, (rw - 2 * rpad - 2 * rgap) / 3)
  local rtitleY = rh - rpad - rtitleH * 0.5
  local rrow0Y = rcontentTop - rrowH * 0.5
  local rrow1Y = rcontentTop - rrowH - rgap - rrowH * 0.5
  local rbottomRowY = rcontentBottom + rbottomRowH * 0.5
  local permCard = compute_card_metrics(rcellW, rrowH, scale)
  local charmCard = compute_card_metrics(rcellW, rbottomRowH, scale)

  local rightLossW = math.max(4, 2 * rcellW + rgap)
  local rightLossInset = math.min(3, math.max(1, math.floor(math.min(rightLossW, rbottomRowH) * 0.05)))
  local rightLossCardW = math.max(4, rightLossW - 2 * rightLossInset)
  local rightLossCardH = math.max(4, rbottomRowH - 2 * rightLossInset)
  local rightLoss = compute_loss_metrics(rightLossCardW, rightLossCardH, scale)

  local pauseTitleH = math.max(4, pInH - 2)
  local fsPause = fit_font(fsBadge, math.min(pauseTitleH, cancelH))

  return {
    scale = scale,
    w = w,
    h = h,
    pad = pad,
    innerW = innerW,
    leftPanel = lp,
    rightPanel = rp,
    leftW = lw,
    leftH = lh,
    leftPad = lpad,
    leftUsableW = luw,
    leftUsableH = luh,
    headerY = headerY,
    headerH = headerH,
    statsY = statsY,
    statsH = statsH,
    leftStatX = leftStatX,
    rightStatX = rightStatX,
    statCellW = statCellW,
    statValueY = statValueY,
    statValueH = statValueH,
    statCaptionY = statCaptionY,
    statCaptionH = statCaptionH,
    timesY = timesY,
    timesH = timesH,
    cdY = cdY,
    cdH = countLabelH,
    cdSubY = cdSubY,
    cdSubH = countSubH,
    progY = progY,
    progW = luw,
    progH = progH,
    pauseY = pauseY,
    pauseH = pauseH,
    pauseW = luw,
    pInW = pInW,
    pInH = pInH,
    lockX = lockPadL + lockSize * 0.5,
    lockSize = lockSize,
    pauseTxtX = pauseTxtX,
    pauseTxtW = pauseTxtW,
    cancelX = cancelX,
    cancelW = cancelW,
    cancelH = cancelH,
    coinY = coinY,
    coinH = coinH,
    coinW = luw,
    keepY = keepY,
    keepH = keepH,
    keepW = luw,
    coinCta = compute_cta_metrics(luw, coinH, scale, fsSub, fsBadge),
    keepCta = compute_cta_metrics(luw, keepH, scale, fsTitle, fsBody),
    fsTitle = fit_text_font(fsTitle, luw, "本局战绩", 10),
    fsStatValue = fit_text_font(fit_font(fsHero, statValueH), statCellW, "999 击杀", 10),
    fsStatCaption = fit_text_font(fit_font(fsBadge, statCaptionH), statCellW, "本局累计击杀", 8),
    fsTimes = fit_text_font(fit_font(fsBadge, timesH), luw, "本局已复活 99 次", 8),
    fsCountdown = fit_text_font(fit_font(fsHero, countLabelH), luw, "99s", 10),
    fsCdSub = fit_text_font(fit_font(fsBadge, countSubH), luw, "后免费复活（总 60s）", 8),
    fsPause = fsPause,
    rpad = rpad,
    rtitleH = rtitleH,
    rtitleY = rtitleY,
    rgap = rgap,
    rrowH = rrowH,
    rcellW = rcellW,
    rrow0Y = rrow0Y,
    rrow1Y = rrow1Y,
    rbottomRowH = rbottomRowH,
    rbottomRowY = rbottomRowY,
    permCard = permCard,
    charmCard = charmCard,
    rightLossX = rpad + (rcellW + rgap) + rightLossW * 0.5,
    rightLossY = rbottomRowY,
    rightLossW = rightLossW,
    rightLossH = rbottomRowH,
    rightLossInset = rightLossInset,
    rightLossCardW = rightLossCardW,
    rightLossCardH = rightLossCardH,
    rightLoss = rightLoss,
    fsRightTitle = fit_text_font(fit_font(fsSub, rtitleH), rw - 2 * rpad, "永久强化", 10),
  }
end

local apply_cta_price_row
local apply_card_price_row

local function apply_left_layout(nodes, m, api, layoutCache)
  local lp = m.leftPanel
  set_rect(layoutCache, "leftPanel", nodes.leftPanel, lp.x, lp.y, lp.w, lp.h, api)

  relayout_label(layoutCache, "titleLabel", nodes.titleLabel, m.leftW * 0.5, m.headerY, m.leftUsableW, m.headerH, m.fsTitle, api)
  relayout_label(layoutCache, "killCaption", nodes.killCaptionLabel, m.leftStatX, m.statCaptionY, m.statCellW, m.statCaptionH, m.fsStatCaption, api)
  relayout_label(layoutCache, "summaryLabel", nodes.summaryLabel, m.leftStatX, m.statValueY, m.statCellW, m.statValueH, m.fsStatValue, api)
  relayout_label(layoutCache, "streakCaption", nodes.streakCaptionLabel, m.rightStatX, m.statCaptionY, m.statCellW, m.statCaptionH, m.fsStatCaption, api)
  relayout_label(layoutCache, "preDeathStreakLabel", nodes.preDeathStreakLabel, m.rightStatX, m.statValueY, m.statCellW, m.statValueH, m.fsStatValue, api)
  relayout_label(layoutCache, "respawnTimesLabel", nodes.respawnTimesLabel, m.leftW * 0.5, m.timesY, m.leftUsableW, m.timesH, m.fsTimes, api)

  relayout_label(layoutCache, "countdownLabel", nodes.countdownLabel, m.leftW * 0.5, m.cdY, m.leftUsableW, m.cdH, m.fsCountdown, api)
  relayout_label(layoutCache, "countdownSubLabel", nodes.countdownSubLabel, m.leftW * 0.5, m.cdSubY, m.leftUsableW, m.cdSubH, m.fsCdSub, api)

  set_rect(layoutCache, "progressBg", nodes.progressBg, m.leftW * 0.5, m.progY, m.progW, m.progH, api)
  set_rect(layoutCache, "progressBar", nodes.progressBar, 0, 0, m.progW, m.progH, api)

  set_rect(layoutCache, "pauseBanner", nodes.pauseBanner, m.leftW * 0.5, m.pauseY, m.pauseW, m.pauseH, api)
  set_rect(layoutCache, "pauseInner", nodes.pauseInner, m.pauseW * 0.5, m.pauseH * 0.5, m.pInW, m.pInH, api)
  set_rect(layoutCache, "pauseLockIcon", nodes.pauseLockIcon, m.lockX, m.pInH * 0.5, m.lockSize, m.lockSize, api)
  relayout_label(layoutCache, "pauseLockLabel", nodes.pauseLockLabel, m.pauseTxtX, m.pInH * 0.5, m.pauseTxtW, math.max(4, m.pInH - 2), m.fsPause, api)
  relayout_color_btn(layoutCache, "cancelPauseHandle", nodes.cancelPauseHandle, m.cancelX, m.pInH * 0.5, m.cancelW, m.cancelH, m.fsPause, api)

  relayout_color_btn(layoutCache, "coinHandle", nodes.coinHandle, m.leftW * 0.5, m.coinY, m.coinW, m.coinH, nil, api)
  apply_cta_price_row(layoutCache, "coinCta", nodes.coinTitleLabel, nodes.coinPrice, m.coinW, m.coinCta, nodes.autoRespawnLabel, api)
  relayout_color_btn(layoutCache, "keepHandle", nodes.keepHandle, m.leftW * 0.5, m.keepY, m.keepW, m.keepH, nil, api)
  apply_cta_price_row(layoutCache, "keepCta", nodes.keepTitleLabel, nodes.keepPrice, m.keepW, m.keepCta, nodes.keepDescLabel, api)
end

apply_cta_price_row = function(layoutCache, keyPrefix, titleNode, priceHandle, btnW, cm, subNode, api)
  local rowLayout = PriceDisplay.compute_row_layout(titleNode.Text or "", priceHandle.quote, {
    w = btnW,
    h = cm.titleH,
    y = cm.titleY,
    fontSize = cm.titleFs,
  })
  relayout_label(
    layoutCache,
    keyPrefix .. "_title",
    titleNode,
    rowLayout.titleX,
    rowLayout.titleY,
    rowLayout.titleW,
    rowLayout.titleH,
    rowLayout.titleFontSize,
    api
  )
  priceHandle:relayout(rowLayout, api)
  local subFs = fit_text_font(cm.subFs, cm.subW, subNode.Text or "", 8)
  relayout_label(layoutCache, keyPrefix .. "_sub", subNode, cm.subX, cm.subY, cm.subW, cm.subH, subFs, api)
end

apply_card_price_row = function(layoutCache, keyPrefix, card, m, api)
  local rowLayout = PriceDisplay.compute_row_layout(card.buyLabel.Text or "", card.priceHandle.quote, {
    w = m.buyBtnW,
    h = m.buyBtnH,
    y = m.buyBtnH * 0.5,
    fontSize = m.fsCardBuy,
  })
  relayout_label(
    layoutCache,
    keyPrefix .. "_buyLbl",
    card.buyLabel,
    rowLayout.titleX,
    rowLayout.titleY,
    rowLayout.titleW,
    rowLayout.titleH,
    rowLayout.titleFontSize,
    api
  )
  card.priceHandle:relayout(rowLayout, api)
end

local function apply_right_layout(nodes, m, api, layoutCache)
  local rp = m.rightPanel
  set_rect(layoutCache, "rightPanel", nodes.rightPanel, rp.x, rp.y, rp.w, rp.h, api)
  relayout_label(layoutCache, "rightTitleLabel", nodes.rightTitleLabel, m.rightPanel.w * 0.5, m.rtitleY, m.rightPanel.w - 2 * m.rpad, m.rtitleH, m.fsRightTitle, api)

  for idx, goodsId in ipairs(SHOP_GOODS_ORDER) do
    local card = nodes.shopCards[goodsId]
    if card then
      local isCharm = (goodsId == GOODS_ID.RESPAWN_CHARM)
      local cm = isCharm and m.charmCard or m.permCard
      local cellX, cellY, cellH
      if isCharm then
        cellX = m.rpad + m.rcellW * 0.5
        cellY = m.rbottomRowY
        cellH = m.rbottomRowH
      else
        local colIdx = (idx - 1) % 3
        local rowIdx = math.floor((idx - 1) / 3)
        cellX = m.rpad + colIdx * (m.rcellW + m.rgap) + m.rcellW * 0.5
        cellY = (rowIdx == 0) and m.rrow0Y or m.rrow1Y
        cellH = m.rrowH
      end
      local kp = "card_" .. tostring(goodsId)

      set_rect(layoutCache, kp .. "_border", card.border, cellX, cellY, m.rcellW, cellH, api)
      set_rect(layoutCache, kp .. "_bg", card.bg, m.rcellW * 0.5, cellH * 0.5, cm.cW, cm.cH, api)

      relayout_wood_slot(layoutCache, kp .. "_slot", card.woodSlot, cm.slotCenterX, cm.slotCenterY, cm.slotSz, api)
      relayout_label(layoutCache, kp .. "_name", card.nameLabel, cm.infoCenterX, cm.nameY, cm.infoW, cm.nameH, cm.fsCardName, api)
      relayout_label(layoutCache, kp .. "_tier", card.tierLabel, cm.infoCenterX, cm.tierY, cm.infoW, cm.tierH, cm.fsCardTier, api)

      set_rect(layoutCache, kp .. "_totalStrip", card.totalStrip, cm.cW * 0.5, cm.totalStripY, cm.totalStripW, cm.totalStripH, api)
      relayout_label(layoutCache, kp .. "_totalLbl", card.totalLabel, cm.totalStripW * 0.5, cm.stripTopRowY, cm.totalLabelW, cm.stripRowH, cm.fsCardTotal, api)
      relayout_label(layoutCache, kp .. "_preDeathLbl", card.preDeathLabel, cm.totalStripW * 0.5, cm.stripBotRowY, cm.totalLabelW, cm.stripRowH, cm.fsCardTotal, api)
      set_rect(layoutCache, kp .. "_buy_root", card.buyHandle.root, cm.cW * 0.5, cm.buyBtnY, cm.buyBtnW, cm.buyBtnH, api)
      apply_card_price_row(layoutCache, kp, card, cm, api)
    end
  end

  set_rect(layoutCache, "lossBorder", nodes.lossBorder, m.rightLossX, m.rightLossY, m.rightLossW, m.rightLossH, api)
  set_rect(layoutCache, "lossCard", nodes.lossCard, m.rightLossW * 0.5, m.rightLossH * 0.5, m.rightLossCardW, m.rightLossCardH, api)
  local lm = m.rightLoss
  relayout_label(layoutCache, "lossTitleLabel", nodes.lossTitleLabel, m.rightLossCardW * 0.5, lm.titleY, lm.textW, lm.titleH, lm.fsTitle, api)
  relayout_label(layoutCache, "keepLossLabel", nodes.keepLossLabel, m.rightLossCardW * 0.5, lm.bodyY, lm.textW, lm.bodyH, lm.fsBody, api)
end

local function apply_layout_to_nodes(self, layout)
  local nodes = self.nodes
  local api = self._api
  local layoutCache = self._layoutCache
  local m = compute_respawn_metrics(layout)

  if self._shell and self._shell.relayout then
    self._shell.relayout(layout, {
      w      = m.w,
      h      = m.h,
      pad    = m.pad,
      scale  = m.scale,
      panelX = layout.respawn.modalCenter.x,
      panelY = layout.respawn.modalCenter.y,
    })
  end
  if nodes.btnClose then
    set_dirty(layoutCache, "btnCloseVisible", false, nodes.btnClose, "Visible")
    set_dirty(layoutCache, "btnCloseTouch", false, nodes.btnClose, "TouchEnabled")
  end

  apply_left_layout(nodes, m, api, layoutCache)
  apply_right_layout(nodes, m, api, layoutCache)
  self._layout = layout
  self._metrics = m
end

local function is_pause_active(self)
  local rs = self._lastRespawnState
  return type(rs) == "table" and rs.visible == true and rs.isPaused == true
end

local function try_cancel_pause(self, isExplicit)
  if not is_pause_active(self) then
    return
  end
  if not isExplicit then
    if self._autoCancelSent then
      return
    end
    self._autoCancelSent = true
  end
  if self.ctx and self.ctx.onCancelPause then
    self.ctx.onCancelPause()
  end
end

local function build_view(self, ctx)
  ctx = ctx or {}
  self.ctx = ctx
  self.nodes = { shopCards = {} }
  self.cache = { shop = {} }
  self._layoutCache = {}
  self.conns = {}

  local world, rootNode, _, sw, sh, api = resolve_runtime(ctx)
  assert(world and world.CreateUnit, "UiRespawnShopView.Init requires ctx.world with CreateUnit")
  assert(rootNode, "UiRespawnShopView.Init requires ctx.rootNode")

  local layout = ctx.layout
  if not (type(layout) == "table" and layout.respawn and layout.sw and layout.sh) then
    layout = UiLayout.Compute(sw, sh)
  end
  sw = layout.sw
  sh = layout.sh
  local m = compute_respawn_metrics(layout)
  local w = m.w
  local h = m.h
  local pad = m.pad

  local enums = api.Enums
  local hLeft = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Left or nil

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
    panelX        = layout.respawn.modalCenter.x,
    panelY        = layout.respawn.modalCenter.y,
    pad           = pad,
    scale         = m.scale,
    zOrder        = 60,
    visible       = false,
    title         = nil,
  }, api)
  append_conns(self.conns, shell.conns)
  self._shell = shell
  if shell.btnClose then
    shell.btnClose.Visible = false
    shell.btnClose.TouchEnabled = false
  end

  local panel = shell.panel
  self.nodes.mask = shell.mask
  self.nodes.scrim = shell.scrim
  self.nodes.panel = panel
  self.nodes.btnClose = shell.btnClose

  -- SE 引擎原生商品购买弹窗无取消回调：弹窗打开时会全屏吞掉触摸，
  -- 玩家关闭原生弹窗后对复活面板或暗幕的任意触摸即自动解除支付暂停。
  bind_conn(self.conns, panel.OnTouchBegan, function()
    try_cancel_pause(self, false)
  end)
  bind_conn(self.conns, shell.scrim.OnTouchBegan, function()
    try_cancel_pause(self, false)
  end)

  local leftPanel = world:CreateUnit("EUIImage", {
    Parent       = panel,
    Name         = "panel_respawnLeftSection",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_TOP_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, m.leftPanel.x, m.leftPanel.y),
    Size         = UiStyle.ToVector2(api, m.leftPanel.w, m.leftPanel.h),
    TouchEnabled = false,
    LocalZOrder  = 2,
  })
  self.nodes.leftPanel = leftPanel
  self.nodes.statusBar = leftPanel

  self.nodes.titleLabel = UiStyle.CreateLabel(world, {
    parent       = leftPanel,
    name         = "label_respawn_title",
    text         = "本局战绩",
    x            = m.leftW * 0.5,
    y            = m.headerY,
    w            = m.leftUsableW,
    h            = m.headerH,
    fontSize     = m.fsTitle,
    textColor    = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
    touchEnabled = false,
  }, api)

  self.nodes.killCaptionLabel = UiStyle.CreateLabel(world, {
    parent       = leftPanel,
    name         = "label_respawnKillCaption",
    text         = "本局累计击杀",
    x            = m.leftStatX,
    y            = m.statCaptionY,
    w            = m.statCellW,
    h            = m.statCaptionH,
    fontSize     = m.fsStatCaption,
    textColor    = STYLE.RESPAWN_TXT_MUTED_COLOR,
    touchEnabled = false,
  }, api)

  self.nodes.summaryLabel = UiStyle.CreateLabel(world, {
    parent       = leftPanel,
    name         = "label_respawnSummary",
    text         = "0 击杀",
    x            = m.leftStatX,
    y            = m.statValueY,
    w            = m.statCellW,
    h            = m.statValueH,
    fontSize     = m.fsStatValue,
    textColor    = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
    touchEnabled = false,
  }, api)

  self.nodes.streakCaptionLabel = UiStyle.CreateLabel(world, {
    parent       = leftPanel,
    name         = "label_respawnPreDeathStreakCaption",
    text         = "阵亡前连杀",
    x            = m.rightStatX,
    y            = m.statCaptionY,
    w            = m.statCellW,
    h            = m.statCaptionH,
    fontSize     = m.fsStatCaption,
    textColor    = STYLE.RESPAWN_TXT_MUTED_COLOR,
    touchEnabled = false,
  }, api)

  self.nodes.preDeathStreakLabel = UiStyle.CreateLabel(world, {
    parent       = leftPanel,
    name         = "label_respawnPreDeathStreak",
    text         = "0 连杀",
    x            = m.rightStatX,
    y            = m.statValueY,
    w            = m.statCellW,
    h            = m.statValueH,
    fontSize     = m.fsStatValue,
    textColor    = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
    touchEnabled = false,
  }, api)

  self.nodes.respawnTimesLabel = UiStyle.CreateLabel(world, {
    parent       = leftPanel,
    name         = "label_respawnTimes",
    text         = "本局已复活 0 次",
    x            = m.leftW * 0.5,
    y            = m.timesY,
    w            = m.leftUsableW,
    h            = m.timesH,
    fontSize     = m.fsTimes,
    textColor    = STYLE.RESPAWN_TXT_MUTED_COLOR,
    touchEnabled = false,
  }, api)

  self.nodes.countdownLabel = UiStyle.CreateLabel(world, {
    parent       = leftPanel,
    name         = "label_respawnCountdown",
    text         = "0s",
    x            = m.leftW * 0.5,
    y            = m.cdY,
    w            = m.leftUsableW,
    h            = m.cdH,
    fontSize     = m.fsCountdown,
    textColor    = STYLE.RESPAWN_CD_NORMAL_COLOR,
    touchEnabled = false,
  }, api)

  self.nodes.countdownSubLabel = UiStyle.CreateLabel(world, {
    parent       = leftPanel,
    name         = "label_respawnCountdownSub",
    text         = "后免费复活",
    x            = m.leftW * 0.5,
    y            = m.cdSubY,
    w            = m.leftUsableW,
    h            = m.cdSubH,
    fontSize     = m.fsCdSub,
    textColor    = STYLE.RESPAWN_TXT_MUTED_COLOR,
    touchEnabled = false,
  }, api)

  local progBg = world:CreateUnit("EUIImage", {
    Parent       = leftPanel,
    Name         = "img_respawnProgressBg",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_PROGRESS_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, m.leftW * 0.5, m.progY),
    Size         = UiStyle.ToVector2(api, m.progW, m.progH),
    TouchEnabled = false,
  })
  local progBar = world:CreateUnit("EUILoadingBar", {
    Parent       = progBg,
    Name         = "bar_respawnProgress",
    Image        = STYLE.ASSET_PROGRESS_FILL,
    Anchor       = UiStyle.ToVector2(api, 0, 0),
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, m.progW, m.progH),
    Percent      = 100,
    Direction    = enums and enums.EUIProgressDirection and enums.EUIProgressDirection.Normal or nil,
    Color        = UiStyle.ToColor(api, STYLE.HP_FILL_COLOR),
    TouchEnabled = false,
  })
  self.nodes.progressBg = progBg
  self.nodes.progressBar = progBar

  local pauseBanner = world:CreateUnit("EUIImage", {
    Parent              = leftPanel,
    Name                = "panel_pauseLockBanner",
    Image               = STYLE.ASSET_SOLID,
    Color               = UiStyle.ToColor(api, STYLE.RESPAWN_PAUSE_BORDER_COLOR),
    StretchArea         = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position            = UiStyle.ToVector2(api, m.leftW * 0.5, m.pauseY),
    Size                = UiStyle.ToVector2(api, m.pauseW, m.pauseH),
    Visible             = false,
    TouchEnabled        = true,
    SwallowTouchEnabled = true,
    LocalZOrder         = 5,
  })
  bind_conn(self.conns, pauseBanner.OnClicked, function()
    try_cancel_pause(self, true)
  end)
  local pauseInner = world:CreateUnit("EUIImage", {
    Parent       = pauseBanner,
    Name         = "panel_pauseLockInner",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_PAUSE_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, m.pauseW * 0.5, m.pauseH * 0.5),
    Size         = UiStyle.ToVector2(api, m.pInW, m.pInH),
    TouchEnabled = false,
  })
  self.nodes.pauseBanner = pauseBanner
  self.nodes.pauseInner = pauseInner

  self.nodes.pauseLockIcon = world:CreateUnit("EUIImage", {
    Parent       = pauseInner,
    Name         = "img_pauseLockIcon",
    Image        = STYLE.ASSET_LOCK,
    Position     = UiStyle.ToVector2(api, m.lockX, m.pInH * 0.5),
    Size         = UiStyle.ToVector2(api, m.lockSize, m.lockSize),
    TouchEnabled = false,
  })

  self.nodes.pauseLockLabel = UiStyle.CreateLabel(world, {
    parent       = pauseInner,
    name         = "label_pauseLockText",
    text         = "支付中已暂停（0.0s）· 已取消请点任意处恢复",
    x            = m.pauseTxtX,
    y            = m.pInH * 0.5,
    w            = m.pauseTxtW,
    h            = math.max(4, m.pInH - 2),
    fontSize     = m.fsPause,
    textColor    = STYLE.RESPAWN_PAUSE_TXT_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  local cancelHandle = UiStyle.CreateColorBtn(world, {
    parent        = pauseInner,
    name          = "btn_cancelPause",
    labelName     = "label_cancelPause",
    x             = m.cancelX,
    y             = m.pInH * 0.5,
    w             = m.cancelW,
    h             = m.cancelH,
    color         = STYLE.RESPAWN_CANCEL_BG_COLOR,
    pressColor    = STYLE.RESPAWN_CANCEL_PRESS_COLOR,
    disabledColor = STYLE.RESPAWN_CTA_DISABLED_BG_COLOR,
    text          = "取消支付恢复",
    textColor     = STYLE.RESPAWN_CTA_BLUE_TXT_COLOR,
    fontSize      = m.fsPause,
    onClick       = function()
      if self.ctx and self.ctx.onCancelPause then
        self.ctx.onCancelPause()
      end
    end,
  }, api)
  append_conns(self.conns, cancelHandle.conns)
  self.nodes.cancelPauseBtn = cancelHandle.root
  self.nodes.cancelPauseHandle = cancelHandle

  local rightPanel = world:CreateUnit("EUIImage", {
    Parent       = panel,
    Name         = "panel_respawnRightSection",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_MID_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, m.rightPanel.x, m.rightPanel.y),
    Size         = UiStyle.ToVector2(api, m.rightPanel.w, m.rightPanel.h),
    TouchEnabled = false,
    LocalZOrder  = 2,
  })
  self.nodes.rightPanel = rightPanel

  self.nodes.rightTitleLabel = UiStyle.CreateLabel(world, {
    parent       = rightPanel,
    name         = "label_respawnRightTitle",
    text         = "永久强化",
    x            = m.rightPanel.w * 0.5,
    y            = m.rtitleY,
    w            = m.rightPanel.w - 2 * m.rpad,
    h            = m.rtitleH,
    fontSize     = m.fsRightTitle,
    textColor    = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
    touchEnabled = false,
  }, api)

  for idx, goodsId in ipairs(SHOP_GOODS_ORDER) do
    local meta = SHOP_ITEM_META[goodsId]
    local isCharm = (goodsId == GOODS_ID.RESPAWN_CHARM)
    local cm = isCharm and m.charmCard or m.permCard
    local cellX, cellY, cellH
    if isCharm then
      cellX = m.rpad + m.rcellW * 0.5
      cellY = m.rbottomRowY
      cellH = m.rbottomRowH
    else
      local colIdx = (idx - 1) % 3
      local rowIdx = math.floor((idx - 1) / 3)
      cellX = m.rpad + colIdx * (m.rcellW + m.rgap) + m.rcellW * 0.5
      cellY = (rowIdx == 0) and m.rrow0Y or m.rrow1Y
      cellH = m.rrowH
    end

    local defaultBorder = meta.isCharm and STYLE.RESPAWN_CHARM_BORDER_COLOR or STYLE.RESPAWN_CARD_BORDER_COLOR
    local defaultBg = meta.isCharm and STYLE.RESPAWN_CHARM_BG_COLOR or STYLE.RESPAWN_CARD_BG_COLOR

    local cardBorder = world:CreateUnit("EUIImage", {
      Parent       = rightPanel,
      Name         = "panel_shopCardBorder_" .. goodsId,
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, defaultBorder),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, cellX, cellY),
      Size         = UiStyle.ToVector2(api, m.rcellW, cellH),
      TouchEnabled = false,
    })
    local cardBg = world:CreateUnit("EUIImage", {
      Parent       = cardBorder,
      Name         = "panel_shopCard_" .. goodsId,
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, defaultBg),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, m.rcellW * 0.5, cellH * 0.5),
      Size         = UiStyle.ToVector2(api, cm.cW, cm.cH),
      TouchEnabled = false,
    })

    local woodSlot = UiStyle.CreateWoodSlot(world, {
      parent       = cardBg,
      name         = "slot_shop_" .. goodsId,
      x            = cm.slotCenterX,
      y            = cm.slotCenterY,
      size         = cm.slotSz,
      iconImage    = meta.icon,
      touchEnabled = false,
    }, api)
    append_conns(self.conns, woodSlot.conns)

    local nameLabel = UiStyle.CreateLabel(world, {
      parent       = cardBg,
      name         = "label_shopName_" .. goodsId,
      text         = meta.title,
      x            = cm.infoCenterX,
      y            = cm.nameY,
      w            = cm.infoW,
      h            = cm.nameH,
      fontSize     = cm.fsCardName,
      textColor    = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)

    local tierLabel = UiStyle.CreateLabel(world, {
      parent       = cardBg,
      name         = "label_shopTier_" .. goodsId,
      text         = meta.effect or "",
      x            = cm.infoCenterX,
      y            = cm.tierY,
      w            = cm.infoW,
      h            = cm.tierH,
      fontSize     = cm.fsCardTier,
      textColor    = STYLE.RESPAWN_TXT_MUTED_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)

    local totalStrip = world:CreateUnit("EUIImage", {
      Parent       = cardBg,
      Name         = "panel_shopTotal_" .. goodsId,
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, STYLE.RESPAWN_TOTAL_BG_COLOR),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, cm.cW * 0.5, cm.totalStripY),
      Size         = UiStyle.ToVector2(api, cm.totalStripW, cm.totalStripH),
      TouchEnabled = false,
    })
    local totalLabel = UiStyle.CreateLabel(world, {
      parent       = totalStrip,
      name         = "label_shopTotal_" .. goodsId,
      text         = "",
      x            = cm.totalStripW * 0.5,
      y            = cm.stripTopRowY,
      w            = cm.totalLabelW,
      h            = cm.stripRowH,
      fontSize     = cm.fsCardTotal,
      textColor    = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)
    local preDeathLabel = UiStyle.CreateLabel(world, {
      parent       = totalStrip,
      name         = "label_shopPreDeath_" .. goodsId,
      text         = "",
      x            = cm.totalStripW * 0.5,
      y            = cm.stripBotRowY,
      w            = cm.totalLabelW,
      h            = cm.stripRowH,
      fontSize     = cm.fsCardTotal,
      textColor    = STYLE.RESPAWN_TOTAL_TXT_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)

    local buyHandle = UiStyle.CreateColorBtn(world, {
      parent        = cardBg,
      name          = "btn_shop_" .. goodsId,
      labelName     = "label_shopBtn_" .. goodsId,
      x             = cm.cW * 0.5,
      y             = cm.buyBtnY,
      w             = cm.buyBtnW,
      h             = cm.buyBtnH,
      color         = STYLE.RESPAWN_BUY_OPEN_BG_COLOR,
      pressColor    = STYLE.RESPAWN_BUY_OPEN_PRESS_COLOR,
      disabledColor = STYLE.RESPAWN_BUY_CAPPED_BG_COLOR,
      text          = "购买",
      textColor     = STYLE.RESPAWN_BUY_OPEN_TXT_COLOR,
      fontSize      = cm.fsCardBuy,
      onClick       = function()
        if self.ctx and self.ctx.onBuyShopItem then
          self.ctx.onBuyShopItem(goodsId)
        end
      end,
    }, api)
    append_conns(self.conns, buyHandle.conns)
    local priceHandle = PriceDisplay.create(world, {
      parent = buyHandle.root,
      namePrefix = "price_shop_" .. goodsId,
      iconName = "img_priceIcon_" .. goodsId,
      amountLabelName = "label_priceAmount_" .. goodsId,
      fontSize = cm.fsCardBuy,
      textColor = STYLE.RESPAWN_BUY_OPEN_TXT_COLOR,
    }, api)

    self.nodes.shopCards[goodsId] = {
      border         = cardBorder,
      bg             = cardBg,
      woodSlot       = woodSlot,
      nameLabel      = nameLabel,
      tierLabel      = tierLabel,
      totalStrip     = totalStrip,
      totalLabel     = totalLabel,
      preDeathLabel  = preDeathLabel,
      buyBtn         = buyHandle.root,
      buyLabel       = buyHandle.label,
      buyHandle      = buyHandle,
      priceHandle    = priceHandle,
      priceIcon      = priceHandle.icon,
      priceLabel     = priceHandle.amountLabel,
      defaultBorder  = defaultBorder,
      defaultBg      = defaultBg,
    }
    self.cache.shop[goodsId] = {}
  end

  local lossBorder = world:CreateUnit("EUIImage", {
    Parent       = rightPanel,
    Name         = "panel_lossCompareBorder",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_LOSS_BORDER_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, m.rightLossX, m.rightLossY),
    Size         = UiStyle.ToVector2(api, m.rightLossW, m.rightLossH),
    TouchEnabled = false,
  })
  local lossCard = world:CreateUnit("EUIImage", {
    Parent       = lossBorder,
    Name         = "panel_lossCompareCard",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_LOSS_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, m.rightLossW * 0.5, m.rightLossH * 0.5),
    Size         = UiStyle.ToVector2(api, m.rightLossCardW, m.rightLossCardH),
    TouchEnabled = false,
  })
  self.nodes.lossBorder = lossBorder
  self.nodes.lossCard = lossCard

  local lm = m.rightLoss
  self.nodes.lossTitleLabel = UiStyle.CreateLabel(world, {
    parent       = lossCard,
    name         = "label_lossCompareTitle",
    text         = "免费复活将清零",
    x            = m.rightLossCardW * 0.5,
    y            = lm.titleY,
    w            = lm.textW,
    h            = lm.titleH,
    fontSize     = lm.fsTitle,
    textColor    = STYLE.RESPAWN_LOSS_TITLE_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  self.nodes.keepLossLabel = UiStyle.CreateLabel(world, {
    parent       = lossCard,
    name         = "label_keepLossSummary",
    text         = "将清零局内成长与道具",
    x            = m.rightLossCardW * 0.5,
    y            = lm.bodyY,
    w            = lm.textW,
    h            = lm.bodyH,
    fontSize     = lm.fsBody,
    textColor    = STYLE.RESPAWN_LOSS_BODY_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  local coinHandle = UiStyle.CreateColorBtn(world, {
    parent        = leftPanel,
    name          = "btn_shop_" .. GOODS_ID.COIN_RESPAWN,
    x             = m.leftW * 0.5,
    y             = m.coinY,
    w             = m.coinW,
    h             = m.coinH,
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

  local cm = m.coinCta
  local coinPrice = PriceDisplay.create(world, {
    parent = coinBtn,
    namePrefix = "price_coin_respawn",
    iconName = "img_priceIcon_" .. GOODS_ID.COIN_RESPAWN,
    amountLabelName = "label_priceAmount_" .. GOODS_ID.COIN_RESPAWN,
    fontSize = cm.titleFs,
    textColor = STYLE.RESPAWN_CTA_BLUE_TXT_COLOR,
  }, api)
  self.nodes.coinPrice = coinPrice
  self.nodes.coinIcon = coinPrice.icon
  self.nodes.coinPriceLabel = coinPrice.amountLabel
  self.nodes.coinTitleLabel = UiStyle.CreateLabel(world, {
    parent       = coinBtn,
    name         = "label_coinCardTitle",
    text         = "立即复活",
    x            = cm.subX,
    y            = cm.titleY,
    w            = cm.subW,
    h            = cm.titleH,
    fontSize     = cm.titleFs,
    textColor    = STYLE.RESPAWN_CTA_BLUE_TXT_COLOR,
    touchEnabled = false,
  }, api)
  self.nodes.autoRespawnLabel = UiStyle.CreateLabel(world, {
    parent       = coinBtn,
    name         = "label_autoRespawnStatus",
    text         = "跳过 0s 等待 · 局内成长与道具清零",
    x            = cm.subX,
    y            = cm.subY,
    w            = cm.subW,
    h            = cm.subH,
    fontSize     = cm.subFs,
    textColor    = STYLE.RESPAWN_CTA_BLUE_SUB_COLOR,
    touchEnabled = false,
  }, api)

  local keepHandle = UiStyle.CreateColorBtn(world, {
    parent        = leftPanel,
    name          = "btn_shop_" .. GOODS_ID.KEEP_RESPAWN,
    x             = m.leftW * 0.5,
    y             = m.keepY,
    w             = m.keepW,
    h             = m.keepH,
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

  local km = m.keepCta
  local keepPrice = PriceDisplay.create(world, {
    parent = keepBtn,
    namePrefix = "price_keep_respawn",
    iconName = "img_priceIcon_" .. GOODS_ID.KEEP_RESPAWN,
    amountLabelName = "label_priceAmount_" .. GOODS_ID.KEEP_RESPAWN,
    fontSize = km.titleFs,
    textColor = STYLE.RESPAWN_CTA_GOLD_TXT_COLOR,
  }, api)
  self.nodes.keepPrice = keepPrice
  self.nodes.keepIcon = keepPrice.icon
  self.nodes.keepPriceLabel = keepPrice.amountLabel
  self.nodes.keepTitleLabel = UiStyle.CreateLabel(world, {
    parent       = keepBtn,
    name         = "label_keepCardTitle",
    text         = "保级复活",
    x            = km.subX,
    y            = km.titleY,
    w            = km.subW,
    h            = km.titleH,
    fontSize     = km.titleFs,
    textColor    = STYLE.RESPAWN_CTA_GOLD_TXT_COLOR,
    touchEnabled = false,
  }, api)
  self.nodes.keepDescLabel = UiStyle.CreateLabel(world, {
    parent       = keepBtn,
    name         = "label_keepCardDesc",
    text         = "100% 保留局内成长与道具 · 满血满刀立即重返",
    x            = km.subX,
    y            = km.subY,
    w            = km.subW,
    h            = km.subH,
    fontSize     = km.subFs,
    textColor    = STYLE.RESPAWN_CTA_GOLD_SUB_COLOR,
    touchEnabled = false,
  }, api)

  self._api = api
  self._layout = layout
  self._metrics = m
end

function UiRespawnShopView:ApplyLayout(layoutOrSw, sh)
  if not self.nodes then
    return false
  end
  local layout
  if type(layoutOrSw) == "table" and layoutOrSw.sw and layoutOrSw.sh and layoutOrSw.respawn then
    layout = layoutOrSw
  else
    layout = UiLayout.Compute(layoutOrSw, sh)
  end
  apply_layout_to_nodes(self, layout)
  return true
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
  self._layoutCache = nil
  self.conns = nil
  self.ctx = nil
  self._api = nil
  self._shell = nil
  self._layout = nil
  self._metrics = nil
  self._lastHudStats = nil
  self._lastRespawnState = nil
  self._frozenPreDeathStats = nil
  self._frozenPreDeathKey = nil
  self._frozenPreDeathKillStreak = nil
  self._frozenPreDeathKillStreakKey = nil
  self._autoCancelSent = nil
  self._lastIsPaused = nil
  self._lastPauseRemain = nil
end

function UiRespawnShopView:UpdateRespawn(respawnState, hudStats)
  self._lastRespawnState = respawnState
  if hudStats ~= nil then
    self._lastHudStats = hudStats
  end
  if not self.nodes then
    return
  end
  local rs = respawnState
  local cache = self.cache
  local nodes = self.nodes
  local api = self._api

  if not rs then
    self._frozenPreDeathStats = nil
    self._frozenPreDeathKey = nil
    self._frozenPreDeathKillStreak = nil
    self._frozenPreDeathKillStreakKey = nil
    self._autoCancelSent = false
    self._lastIsPaused = false
    self._lastPauseRemain = 0.0
    set_dirty(cache, "visible", false, nodes.mask, "Visible")
    return
  end

  local isVisible = (rs.visible == true)
  set_dirty(cache, "visible", isVisible, nodes.mask, "Visible")
  if not isVisible then
    self._frozenPreDeathStats = nil
    self._frozenPreDeathKey = nil
    self._frozenPreDeathKillStreak = nil
    self._frozenPreDeathKillStreakKey = nil
    self._autoCancelSent = false
    self._lastIsPaused = false
    self._lastPauseRemain = 0.0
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
  if (not isPaused)
    or (not self._lastIsPaused)
    or (pauseRemain > (self._lastPauseRemain or 0.0) + 0.05) then
    self._autoCancelSent = false
  end
  self._lastIsPaused = isPaused
  self._lastPauseRemain = pauseRemain
  local isDead = (rs.state == nil) or (rs.state == Config.PLAYER_STATE.DEAD)
  local perm = rs.permStats or hud.permStats or {}
  local run = read_run_stats(hud, rs)

  local preDeathStats
  local preDeathKillStreak
  if not isDead then
    self._frozenPreDeathStats = nil
    self._frozenPreDeathKey = nil
    self._frozenPreDeathKillStreak = nil
    self._frozenPreDeathKillStreakKey = nil
    preDeathStats = freeze_pre_death_stats(hud, perm, run)
    preDeathKillStreak = to_int(hud.killStreak or rs.killStreak or 0)
  elseif type(rs.preDeathStats) == "table" then
    self._frozenPreDeathKey = respawnCount
    self._frozenPreDeathStats = freeze_pre_death_stats(rs.preDeathStats, perm, run)
    preDeathStats = self._frozenPreDeathStats
    if rs.preDeathStats.killStreak ~= nil then
      preDeathKillStreak = to_int(rs.preDeathStats.killStreak)
    elseif rs.preDeathKillStreak ~= nil then
      preDeathKillStreak = to_int(rs.preDeathKillStreak)
    elseif self._frozenPreDeathKillStreakKey == respawnCount and self._frozenPreDeathKillStreak ~= nil then
      preDeathKillStreak = to_int(self._frozenPreDeathKillStreak)
    else
      preDeathKillStreak = to_int(hud.killStreak or rs.killStreak or 0)
    end
    self._frozenPreDeathKillStreak = preDeathKillStreak
    self._frozenPreDeathKillStreakKey = respawnCount
  else
    if self._frozenPreDeathStats == nil or self._frozenPreDeathKey ~= respawnCount then
      self._frozenPreDeathKey = respawnCount
      self._frozenPreDeathStats = freeze_pre_death_stats(hud, perm, run)
    end
    preDeathStats = self._frozenPreDeathStats
    if rs.preDeathKillStreak ~= nil then
      preDeathKillStreak = to_int(rs.preDeathKillStreak)
      self._frozenPreDeathKillStreak = preDeathKillStreak
      self._frozenPreDeathKillStreakKey = respawnCount
    elseif self._frozenPreDeathKillStreakKey == respawnCount and self._frozenPreDeathKillStreak ~= nil then
      preDeathKillStreak = to_int(self._frozenPreDeathKillStreak)
    else
      preDeathKillStreak = to_int(hud.killStreak or rs.killStreak or 0)
      self._frozenPreDeathKillStreak = preDeathKillStreak
      self._frozenPreDeathKillStreakKey = respawnCount
    end
  end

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
    cdSubText = string.format("后免费复活（总 %ss）", format_wait_seconds(total))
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
  local summaryText = string.format("%d 击杀", killCnt)
  set_dirty(cache, "summaryText", summaryText, nodes.summaryLabel, "Text")
  local streakText = string.format("%d 连杀", preDeathKillStreak)
  set_dirty(cache, "preDeathStreakText", streakText, nodes.preDeathStreakLabel, "Text")

  local timesText = string.format("本局已复活 %d 次", respawnCount)
  set_dirty(cache, "timesText", timesText, nodes.respawnTimesLabel, "Text")

  set_dirty(cache, "isPaused", isPaused, nodes.pauseBanner, "Visible")
  if isPaused then
    local pauseText = string.format("支付中已暂停（%.1fs）· 已取消请点任意处恢复", pauseRemain)
    set_dirty(cache, "pauseText", pauseText, nodes.pauseLockLabel, "Text")
    set_dirty_disabled(cache, "cancelDisabled", false, nodes.cancelPauseHandle)
  end

  local heldKey = hud.heldItem or (type(rs.preDeathStats) == "table" and rs.preDeathStats.heldItem) or ""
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
      keepDescText = string.format("100%% 保留 %d 项局内成长%s · 满血满刀立即重返", growthCount, itemPart)
    else
      keepDescText = string.format("100%% 保留道具【%s】· 满血满刀立即重返", heldMeta.label)
    end
  else
    keepDescText = "100% 保留局内成长与道具 · 满血满刀立即重返（本局暂无损失）"
  end
  set_dirty(cache, "keepDescText", keepDescText, nodes.keepDescLabel, "Text")

  local autoText = string.format(
    "跳过 %ds 等待 · 局内成长与道具清零",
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

  local getQuote = self.ctx and self.ctx.getGoodsQuote or nil
  local function resolve_quote(goodsId)
    if type(getQuote) ~= "function" then
      return nil
    end
    local ok, quote = pcall(getQuote, goodsId)
    if not ok or type(quote) ~= "table" then
      return nil
    end
    return PriceDisplay.normalize_quote(quote)
  end

  local layoutCache = self._layoutCache
  local metrics = self._metrics
  local function update_respawn_cta(prefix, goodsId, baseTitle, handle, priceHandle, titleNode, btnW, cm)
    local item = byId[goodsId]
    local disabled = (item and item.disabled == true) or (not isDead)
    set_dirty_disabled(cache, prefix .. "Disabled", disabled, handle)
    local quote = resolve_quote(goodsId)
    set_dirty(cache, prefix .. "Title", baseTitle, titleNode, "Text")
    local textColor = (goodsId == GOODS_ID.COIN_RESPAWN) and STYLE.RESPAWN_CTA_BLUE_TXT_COLOR or STYLE.RESPAWN_CTA_GOLD_TXT_COLOR
    priceHandle:update(quote, textColor)
    if cm and btnW and layoutCache then
      local subNode = (goodsId == GOODS_ID.COIN_RESPAWN) and nodes.autoRespawnLabel or nodes.keepDescLabel
      apply_cta_price_row(layoutCache, prefix .. "Cta", titleNode, priceHandle, btnW, cm, subNode, api)
    end
  end

  update_respawn_cta("keep", GOODS_ID.KEEP_RESPAWN, "保级复活", nodes.keepHandle, nodes.keepPrice, nodes.keepTitleLabel, metrics and metrics.keepW or nil, metrics and metrics.keepCta or nil)
  update_respawn_cta("coin", GOODS_ID.COIN_RESPAWN, "立即复活", nodes.coinHandle, nodes.coinPrice, nodes.coinTitleLabel, metrics and metrics.coinW or nil, metrics and metrics.coinCta or nil)

  local effectivePerm = {
    lv   = to_int((byId[GOODS_ID.PERM_LV] and byId[GOODS_ID.PERM_LV].current) or perm.lv),
    cnt  = to_int((byId[GOODS_ID.PERM_CNT] and byId[GOODS_ID.PERM_CNT].current) or perm.cnt),
    spd  = to_int((byId[GOODS_ID.PERM_SPD] and byId[GOODS_ID.PERM_SPD].current) or perm.spd),
    len  = to_int((byId[GOODS_ID.PERM_LEN] and byId[GOODS_ID.PERM_LEN].current) or perm.len),
    move = to_int((byId[GOODS_ID.PERM_MOVE] and byId[GOODS_ID.PERM_MOVE].current) or perm.move),
    hp   = to_int((byId[GOODS_ID.PERM_HP] and byId[GOODS_ID.PERM_HP].current) or perm.hp),
  }
  local initStats = Protocol.normalize_pre_death_stats(nil, effectivePerm, nil)
  local waitSeconds = (isDead and total > 0) and total or Stats.respawn_wait_seconds(respawnCount, charms)
  local cardCtx = {
    current = 0,
    initStats = initStats,
    preDeathStats = preDeathStats,
    respawnCount = respawnCount,
    waitSeconds = waitSeconds,
  }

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

      set_dirty(cCache, "tierText", meta.effect or "", card.tierLabel, "Text")

      cardCtx.current = math.max(0, cur)
      local topLine, bottomLine = meta.formatLines(cardCtx)
      set_dirty(cCache, "totalText", topLine, card.totalLabel, "Text")
      set_dirty(cCache, "preDeathText", bottomLine, card.preDeathLabel, "Text")

      local capStateKey
      local buyText
      local quote = resolve_quote(goodsId)
      local visibleQuote = quote
      if isCapped then
        capStateKey = "capped"
        buyText = "已购满"
        visibleQuote = nil
      elseif isDisabled then
        capStateKey = "disabled"
        buyText = "不可购买"
        visibleQuote = nil
      elseif visibleQuote then
        capStateKey = "open"
        buyText = "购买"
      else
        capStateKey = "open"
        buyText = "购买"
      end
      set_dirty_disabled(cCache, "disabled", isDisabled, card.buyHandle)
      set_dirty(cCache, "btnText", buyText, card.buyLabel, "Text")

      local borderColor = isCapped and STYLE.RESPAWN_CAPPED_BORDER_COLOR or card.defaultBorder
      local bgColor = isCapped and STYLE.RESPAWN_CAPPED_BG_COLOR or card.defaultBg
      local btnTxtColor = isCapped and STYLE.RESPAWN_BUY_CAPPED_TXT_COLOR
        or (isDisabled and STYLE.RESPAWN_TXT_MUTED_COLOR or STYLE.RESPAWN_BUY_OPEN_TXT_COLOR)

      set_dirty_color(
        cCache, "cardBorder",
        borderColor,
        capStateKey, card.border, "Color", api
      )
      set_dirty_color(
        cCache, "cardBg",
        bgColor,
        capStateKey, card.bg, "Color", api
      )
      set_dirty_color(
        cCache, "btnTxtColor",
        btnTxtColor,
        capStateKey, card.buyLabel, "TextColor", api
      )
      card.priceHandle:update(visibleQuote, btnTxtColor)
      if metrics and layoutCache then
        local cardMetrics = meta.isCharm and metrics.charmCard or metrics.permCard
        apply_card_price_row(layoutCache, "card_" .. tostring(goodsId), card, cardMetrics, api)
      end
    end
  end
end

return UiRespawnShopView
