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
  GOODS_ID.PERM_LEN,
  GOODS_ID.PERM_SPD,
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

local function format_wait_with_unit(seconds)
  return format_wait_seconds(seconds) .. "s"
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

local STEP_MOVE_PCT_DISPLAY = to_int((Config.STEP_WALK_SPEED_PCT or 0.10) * 100)
local BASE_MOVE_PCT_DISPLAY = 100
local EMPTY_RUN_STATS = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }

local SHOP_ITEM_META = {
  [GOODS_ID.PERM_LV] = {
    title   = "刀具等级",
    effect  = string.format("刀攻永久+%d", to_int(Config.STEP_BLADE_DUR)),
    permKey = "lv",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_LV],
    formatValues = function(s)
      return string.format("Lv.%d（刀攻 %d）", s.bladeLevel, to_int(s.bladeMaxDur))
    end,
  },
  [GOODS_ID.PERM_CNT] = {
    title   = "刀数上限",
    effect  = string.format("刀数永久+%d", 1),
    permKey = "cnt",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_CNT],
    formatValues = function(s)
      return string.format("刀数上限 %d", to_int(s.bladeCount))
    end,
  },
  [GOODS_ID.PERM_SPD] = {
    title   = "转速",
    effect  = string.format("转速永久+%d°/s", to_int(Config.STEP_BLADE_SPEED_DEG)),
    permKey = "spd",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_SPD],
    formatValues = function(s)
      return string.format("转速 %d°/s", to_int(s.bladeSpeedDeg))
    end,
  },
  [GOODS_ID.PERM_LEN] = {
    title   = "刀长",
    effect  = string.format("刀长永久+%.1fm", Config.STEP_BLADE_LENGTH),
    permKey = "len",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_LEN],
    formatValues = function(s)
      return string.format("刀长 %.1fm", s.bladeLength)
    end,
  },
  [GOODS_ID.PERM_MOVE] = {
    title   = "移速",
    effect  = string.format("移速永久+%d%%", STEP_MOVE_PCT_DISPLAY),
    permKey = "move",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_MOVE],
    formatValues = function(s)
      local pct = BASE_MOVE_PCT_DISPLAY + to_int(s.moveSteps) * STEP_MOVE_PCT_DISPLAY
      return string.format("移速 %d%%", pct)
    end,
  },
  [GOODS_ID.PERM_HP] = {
    title   = "生命上限",
    effect  = string.format("生命永久+%d", to_int(Config.STEP_MAX_HEALTH)),
    permKey = "hp",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_HP],
    formatValues = function(s)
      return string.format("生命上限 %d", to_int(s.maxHealth))
    end,
  },
  [GOODS_ID.RESPAWN_CHARM] = {
    title   = "减时卡",
    effect  = string.format("复活等待永久-%ds", to_int(Config.RESPAWN_CHARM_REDUCTION)),
    permKey = "charm",
    cap     = Config.MAX_RESPAWN_CHARMS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.RESPAWN_CHARM],
    isCharm = true,
  },
}

local function compute_change_text(meta, before, after)
  if meta.isCharm then
    return string.format("%s → %s", format_wait_with_unit(before), format_wait_with_unit(after))
  elseif meta.permKey == "lv" then
    return string.format("Lv.%d → Lv.%d", to_int(before.bladeLevel), to_int(after.bladeLevel))
  elseif meta.permKey == "cnt" then
    return string.format("%d → %d", to_int(before.bladeCount), to_int(after.bladeCount))
  elseif meta.permKey == "len" then
    return string.format("%.1fm → %.1fm", before.bladeLength, after.bladeLength)
  elseif meta.permKey == "spd" then
    return string.format("%d → %d°/s", to_int(before.bladeSpeedDeg), to_int(after.bladeSpeedDeg))
  elseif meta.permKey == "move" then
    local beforePct = BASE_MOVE_PCT_DISPLAY + to_int(before.moveSteps) * STEP_MOVE_PCT_DISPLAY
    local afterPct = BASE_MOVE_PCT_DISPLAY + to_int(after.moveSteps) * STEP_MOVE_PCT_DISPLAY
    return string.format("%d%% → %d%%", beforePct, afterPct)
  end
  return string.format("%d → %d", to_int(before.maxHealth), to_int(after.maxHealth))
end

local function compute_charm_values(waitRemain, respawnCount, cur, isCapped)
  local beforeValue = math.max(0, tonumber(waitRemain) or Stats.respawn_wait_seconds(respawnCount, cur))
  local afterValue = math.min(beforeValue, Config.compute_charm_reduced_wait(beforeValue, 1))
  if isCapped then
    afterValue = beforeValue
  end
  return beforeValue, afterValue
end

local function compute_item_benefit(goodsId, meta, perm, charms, respawnCount, byId, waitRemain)
  local item = byId and byId[goodsId] or nil
  local cur = to_int((item and item.current) or (meta.isCharm and charms or perm[meta.permKey]))
  local maxCap = to_int((item and item.max) or meta.cap)
  cur = math.max(0, cur)
  local isCapped = (item and item.capped == true) or (cur >= maxCap)
  local isDisabled = (item and item.disabled == true) or isCapped

  local beforeValue, afterValue, changeText
  if meta.isCharm then
    beforeValue, afterValue = compute_charm_values(waitRemain, respawnCount, cur, isCapped)
    changeText = compute_change_text(meta, beforeValue, afterValue)
  else
    local basePerm = Stats.copy_stats(perm, Config.MAX_PERM_STEPS)
    local nextPerm = Stats.copy_stats(basePerm, Config.MAX_PERM_STEPS)
    local nextSteps = math.min(Config.MAX_PERM_STEPS, cur + 1)
    basePerm[meta.permKey] = math.min(Config.MAX_PERM_STEPS, cur)
    nextPerm[meta.permKey] = nextSteps
    local beforeStats = Stats.compute(basePerm, EMPTY_RUN_STATS, false, false, false)
    local afterStats = Stats.compute(nextPerm, EMPTY_RUN_STATS, false, false, false)
    beforeValue = meta.formatValues(beforeStats)
    afterValue = isCapped and "MAX" or meta.formatValues(afterStats)
    changeText = compute_change_text(meta, beforeStats, afterStats)
  end

  return {
    current = cur,
    max = maxCap,
    capped = isCapped,
    disabled = isDisabled,
    changeText = changeText,
    capText = isCapped and "MAX" or string.format("已购 %d/%d", cur, maxCap),
    detailCapText = isCapped and string.format("MAX %d/%d", cur, maxCap) or string.format("已购 %d/%d", cur, maxCap),
    beforeValue = beforeValue,
    afterValue = afterValue,
  }
end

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
    "100% → 110%",
    "60 → 75°/s",
    "2.0m → 2.5m",
    "12.0m → 12.0m",
    "60s → 60s",
    "已购 20/20",
    "已购 12/12",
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
  self._detailGoodsId = nil
  self._purchasePromptGoodsId = nil
  self._shopContext = nil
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

local function compute_detail_metrics(rw, rh, scale)
  local dw = math.max(120, math.min(rw * 0.78, 780 * scale))
  dw = math.min(dw, math.max(120, rw - 4))
  local dh = math.max(140, math.min(rh * 0.86, 540 * scale))
  dh = math.min(dh, math.max(140, rh - 4))
  local padX = math.min(18 * scale, dw * 0.04)
  padX = math.max(6, padX)
  local padY = math.max(6, math.min(14 * scale, dh * 0.04))
  local gap = math.max(2, math.min(8 * scale, dh * 0.014))

  local headerH = math.max(24, math.min(48 * scale, dh * 0.14))
  local capH = math.max(20, math.min(34 * scale, dh * 0.11))
  local lineH = math.max(20, math.min(36 * scale, dh * 0.12))
  local closeSz = math.min(headerH, math.max(20, math.min(36 * scale, dw * 0.12)))

  local top = dh - padY
  local headerY = top - headerH * 0.5
  local iconSz = math.min(headerH, math.max(16, math.min(38 * scale, headerH * 0.86)))
  local iconX = padX + iconSz * 0.5
  local closeX = dw - padX - closeSz * 0.5
  local nameLeft = padX + iconSz + gap
  local nameRight = closeX - closeSz * 0.5 - gap
  local nameW = math.max(8, nameRight - nameLeft)
  local nameX = nameLeft + nameW * 0.5

  local cursor = top - headerH - gap
  local capY = cursor - capH * 0.5
  local prevW = math.max(22, math.min(capH * 1.5, dw * 0.12))
  local prevX = padX + prevW * 0.5
  local nextX = dw - padX - prevW * 0.5
  local capLabelW = math.max(8, dw - 2 * padX - 2 * prevW - 2 * gap)
  local capLabelX = padX + prevW + gap + capLabelW * 0.5

  cursor = cursor - capH - gap
  local beforeY = cursor - lineH * 0.5
  cursor = cursor - lineH - gap
  local afterY = cursor - lineH * 0.5
  cursor = cursor - lineH - gap

  local btnAreaH = math.max(16, cursor - padY)
  local btnH = math.max(16, math.min(48 * scale, btnAreaH))
  local btnY = padY + btnAreaH * 0.5
  local innerBtnW = math.max(16, dw - 2 * padX - gap)
  local confirmW = math.max(8, innerBtnW * 0.64)
  local cancelW = math.max(8, innerBtnW - confirmW)
  local confirmX = padX + confirmW * 0.5
  local cancelX = padX + confirmW + gap + cancelW * 0.5
  local labelW = math.max(8, dw - 2 * padX)
  local labelX = dw * 0.5

  return {
    w = dw,
    h = dh,
    innerW = math.max(8, dw - 4),
    innerH = math.max(8, dh - 4),
    headerY = headerY,
    headerH = headerH,
    iconX = iconX,
    iconSz = iconSz,
    nameX = nameX,
    nameW = nameW,
    closeX = closeX,
    closeSz = closeSz,
    capY = capY,
    capH = capH,
    prevX = prevX,
    prevW = prevW,
    nextX = nextX,
    capLabelX = capLabelX,
    capLabelW = capLabelW,
    beforeY = beforeY,
    afterY = afterY,
    lineH = lineH,
    labelX = labelX,
    labelW = labelW,
    btnY = btnY,
    btnH = btnH,
    confirmX = confirmX,
    confirmW = confirmW,
    cancelX = cancelX,
    cancelW = cancelW,
    fsName = fit_text_font(fit_font(scaled_font(30, scale, 18), headerH), nameW, "生命上限", 10),
    fsCap = fit_text_font(fit_font(scaled_font(24, scale, 16), capH), capLabelW, "已购 20/20", 10),
    fsLine = fit_text_font(fit_font(scaled_font(24, scale, 15), lineH), labelW, "购买前 Lv.20（刀攻 210）", 10),
    fsBtn = fit_text_font(fit_font(scaled_font(25, scale, 16), btnH), confirmW, "确认购买", 10),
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
  local cancelH = math.max(4, math.min(pInH - 2, math.max(18, math.floor(30 * scale))))
  local pauseTitleH = math.max(4, pInH - 2)
  local fsPause = fit_font(fsBadge, math.min(pauseTitleH, cancelH))
  local cancelLabelW = EuiPrimitives.estimate_text_width("取消", fsPause)
  local cancelW = math.max(24, math.ceil(cancelLabelW + math.max(10, 16 * scale)))
  cancelW = math.min(cancelW, math.max(24, math.floor(pInW * 0.3)))
  cancelW = math.min(cancelW, math.max(8, pInW - lockSize - lockPadL - cancelPadR - 2 * pauseInnerGap - 4))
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
    detail = compute_detail_metrics(rw, rh, scale),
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

local function fit_pause_label_font(m, label)
  return fit_text_font(m.fsPause, m.pauseTxtW, (label and label.Text) or "", 9)
end

local function fit_cancel_pause_font(m, handle)
  local label = handle and handle.label
  return fit_text_font(m.fsPause, m.cancelW - 4, (label and label.Text) or "", 8)
end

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
  relayout_label(layoutCache, "pauseLockLabel", nodes.pauseLockLabel, m.pauseTxtX, m.pInH * 0.5, m.pauseTxtW, math.max(4, m.pInH - 2), fit_pause_label_font(m, nodes.pauseLockLabel), api)
  relayout_color_btn(layoutCache, "cancelPauseHandle", nodes.cancelPauseHandle, m.cancelX, m.pInH * 0.5, m.cancelW, m.cancelH, fit_cancel_pause_font(m, nodes.cancelPauseHandle), api)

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

local function apply_detail_layout(self, m, api, layoutCache)
  local nodes = self.nodes
  if not (nodes and nodes.detailPanel) then
    return
  end
  local dm = m.detail
  local rp = m.rightPanel
  set_rect(layoutCache, "detailPanel", nodes.detailPanel, rp.x, rp.y, dm.w, dm.h, api)
  set_rect(layoutCache, "detailBg", nodes.detailBg, dm.w * 0.5, dm.h * 0.5, dm.innerW, dm.innerH, api)
  set_rect(layoutCache, "detailIcon", nodes.detailIcon, dm.iconX, dm.headerY, dm.iconSz, dm.iconSz, api)
  relayout_label(
    layoutCache, "detailName", nodes.detailName,
    dm.nameX, dm.headerY, dm.nameW, dm.headerH,
    fit_text_font(dm.fsName, dm.nameW, nodes.detailName.Text or "", 10), api
  )
  relayout_label(
    layoutCache, "detailCap", nodes.detailCap,
    dm.capLabelX, dm.capY, dm.capLabelW, dm.capH,
    fit_text_font(dm.fsCap, dm.capLabelW, nodes.detailCap.Text or "", 10), api
  )
  relayout_label(
    layoutCache, "detailBefore", nodes.detailBefore,
    dm.labelX, dm.beforeY, dm.labelW, dm.lineH,
    fit_text_font(dm.fsLine, dm.labelW, nodes.detailBefore.Text or "", 10), api
  )
  relayout_label(
    layoutCache, "detailAfter", nodes.detailAfter,
    dm.labelX, dm.afterY, dm.labelW, dm.lineH,
    fit_text_font(dm.fsLine, dm.labelW, nodes.detailAfter.Text or "", 10), api
  )
  relayout_color_btn(layoutCache, "detailPrev", self._detailPrevHandle, dm.prevX, dm.capY, dm.prevW, dm.capH, dm.fsCap, api)
  relayout_color_btn(layoutCache, "detailNext", self._detailNextHandle, dm.nextX, dm.capY, dm.prevW, dm.capH, dm.fsCap, api)
  relayout_color_btn(layoutCache, "detailClose", self._detailCloseHandle, dm.closeX, dm.headerY, dm.closeSz, dm.closeSz, dm.fsName, api)
  relayout_color_btn(layoutCache, "detailCancel", self._detailCancelHandle, dm.cancelX, dm.btnY, dm.cancelW, dm.btnH, dm.fsBtn, api)

  if self._detailConfirmHandle and self._detailPriceHandle then
    local confirmLabel = self._detailConfirmHandle.label
    set_rect(layoutCache, "detailConfirmRoot", self._detailConfirmHandle.root, dm.confirmX, dm.btnY, dm.confirmW, dm.btnH, api)
    local rowLayout = PriceDisplay.compute_row_layout(confirmLabel and confirmLabel.Text or "确认购买", self._detailPriceHandle.quote, {
      w = dm.confirmW,
      h = dm.btnH,
      y = dm.btnH * 0.5,
      fontSize = dm.fsBtn,
    })
    relayout_label(
      layoutCache, "detailConfirmLabel", confirmLabel,
      rowLayout.titleX, rowLayout.titleY, rowLayout.titleW, rowLayout.titleH, rowLayout.titleFontSize, api
    )
    self._detailPriceHandle:relayout(rowLayout, api)
  end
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
  apply_detail_layout(self, m, api, layoutCache)
  self._layout = layout
  self._metrics = m
end

local function is_pause_active(self)
  local rs = self._lastRespawnState
  return type(rs) == "table" and rs.visible == true and rs.isPaused == true
end

local function refresh_detail_cancel_label(self)
  local handle = self._detailCancelHandle
  if handle and handle.label then
    local text = self._paymentPromptActive and "取消支付" or "关闭详情"
    set_dirty(self.cache, "detailCancelLabelText", text, handle.label, "Text")
  end
end

local function try_cancel_pause(self, isExplicit)
  if not is_pause_active(self) then
    return
  end
  if isExplicit then
    self._paymentPromptActive = false
    self._purchasePromptGoodsId = nil
    self:CloseDetail()
  elseif self:IsDetailOpen() then
    if not self._paymentPromptActive or self._autoCancelSent then
      return
    end
    self._autoCancelSent = true
    self._paymentPromptActive = false
    self._purchasePromptGoodsId = nil
    self:CloseDetail()
  else
    if self._autoCancelSent then
      return
    end
    self._autoCancelSent = true
    self._paymentPromptActive = false
  end
  if self.ctx and self.ctx.onCancelPause then
    self.ctx.onCancelPause()
  end
  refresh_detail_cancel_label(self)
end

local function resolve_view_quote(self, goodsId)
  local getQuote = self.ctx and self.ctx.getGoodsQuote or nil
  if type(getQuote) ~= "function" or goodsId == nil then
    return nil
  end
  local ok, quote = pcall(getQuote, goodsId)
  if not ok or type(quote) ~= "table" then
    return nil
  end
  return PriceDisplay.normalize_quote(quote)
end

local function refresh_detail(self, precomputedQuote)
  local goodsId = self._detailGoodsId
  local nodes = self.nodes
  if goodsId == nil or not (nodes and nodes.detailPanel) then
    return
  end
  local meta = SHOP_ITEM_META[goodsId]
  if not meta then
    return
  end
  local shopCtx = self._shopContext
  local rs = self._lastRespawnState or {}
  local perm = (shopCtx and shopCtx.perm) or rs.permStats or {}
  local charms = (shopCtx and shopCtx.charms) or to_int(rs.permRespawnCharmCount)
  local respawnCount = (shopCtx and shopCtx.respawnCount) or to_int(rs.respawnCount)
  local byId = shopCtx and shopCtx.byId or nil
  local waitRemain = (shopCtx and shopCtx.remain) or tonumber(rs.respawnRemain)
  local benefit = compute_item_benefit(goodsId, meta, perm, charms, respawnCount, byId, waitRemain)

  local cache = self.cache
  EuiPrimitives.set_image(cache, "detailIconImage", nodes.detailIcon, meta.icon)
  set_dirty(cache, "detailNameText", meta.title, nodes.detailName, "Text")
  set_dirty(cache, "detailCapText", benefit.detailCapText, nodes.detailCap, "Text")
  local beforeVal = meta.isCharm and ("复活等待 " .. format_wait_with_unit(benefit.beforeValue)) or benefit.beforeValue
  local afterVal = meta.isCharm and ("复活等待 " .. format_wait_with_unit(benefit.afterValue)) or benefit.afterValue
  set_dirty(cache, "detailBeforeText", "购买前 " .. tostring(beforeVal), nodes.detailBefore, "Text")
  set_dirty(cache, "detailAfterText", benefit.capped and "购买后 MAX" or ("购买后 " .. tostring(afterVal)), nodes.detailAfter, "Text")

  local quote
  if precomputedQuote ~= nil then
    quote = precomputedQuote
  else
    quote = resolve_view_quote(self, goodsId)
  end
  local isDisabled = benefit.disabled
  local visibleQuote = (not isDisabled) and quote or nil
  local confirmText = benefit.capped and "MAX" or (isDisabled and "不可购买" or "确认购买")
  set_dirty(cache, "detailConfirmText", confirmText, self._detailConfirmHandle.label, "Text")
  set_dirty_disabled(cache, "detailConfirmDisabled", isDisabled, self._detailConfirmHandle)
  local txtColor = isDisabled and STYLE.RESPAWN_BUY_CAPPED_TXT_COLOR or (STYLE.ICE_SNOW_TEXT_COLOR or STYLE.RESPAWN_BUY_OPEN_TXT_COLOR)
  self._detailPriceHandle:update(visibleQuote, txtColor)

  if self._metrics and self._layoutCache then
    apply_detail_layout(self, self._metrics, self._api, self._layoutCache)
  end
end

local function set_detail_goods(self, goodsId, skipNotify)
  if goodsId ~= nil and SHOP_ITEM_META[goodsId] == nil then
    return false
  end
  local prev = self._detailGoodsId
  self._detailGoodsId = goodsId
  if self.nodes and self.nodes.detailPanel then
    set_dirty(self.cache, "detailVisible", goodsId ~= nil, self.nodes.detailPanel, "Visible")
    set_dirty(self.cache, "detailTouch", goodsId ~= nil, self.nodes.detailPanel, "TouchEnabled")
    set_dirty(self.cache, "detailSwallow", goodsId ~= nil, self.nodes.detailPanel, "SwallowTouchEnabled")
  end
  if prev ~= goodsId then
    self._paymentPromptActive = false
    self._purchasePromptGoodsId = nil
    local cb = self.ctx and self.ctx.onDetailGoodsChanged
    if not skipNotify and type(cb) == "function" then
      pcall(cb, goodsId)
    end
  end
  if goodsId == nil then
    self._paymentPromptActive = false
    self._purchasePromptGoodsId = nil
  end
  self._lastPauseMode = nil
  self._charmTickBefore = nil
  refresh_detail_cancel_label(self)
  if goodsId ~= nil then
    refresh_detail(self)
  end
  return true
end

local function build_view(self, ctx)
  ctx = ctx or {}
  self.ctx = ctx
  self.nodes = { shopCards = {} }
  self.cache = { shop = {} }
  self._lastCdDisplaySec = nil
  self._lastCdPaused = nil
  self._lastCdTotal = nil
  self._lastPauseTenths = nil
  self._lastPauseMode = nil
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
    scrimTouchEnabled = false,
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

  -- SE 引擎原生商品购买弹窗无取消回调：玩家关闭弹窗后点面板空白或恢复按钮解除支付暂停。
  -- 暗幕 scrim 已关闭 TouchEnabled，不绑定触摸回调，避免吞两侧原生栏热区。
  bind_conn(self.conns, panel.OnTouchBegan, function()
    try_cancel_pause(self, false)
  end)

  local leftPanel = EuiPrimitives.create_unit(world, "EUIImage", {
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

  local progBg = EuiPrimitives.create_unit(world, "EUIImage", {
    Parent       = leftPanel,
    Name         = "img_respawnProgressBg",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_PROGRESS_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, m.leftW * 0.5, m.progY),
    Size         = UiStyle.ToVector2(api, m.progW, m.progH),
    TouchEnabled = false,
  })
  local progBar = EuiPrimitives.create_unit(world, "EUILoadingBar", {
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

  local pauseBanner = EuiPrimitives.create_unit(world, "EUIImage", {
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
  local pauseInner = EuiPrimitives.create_unit(world, "EUIImage", {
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

  self.nodes.pauseLockIcon = EuiPrimitives.create_unit(world, "EUIImage", {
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
    text         = "支付暂停 · 点面板空白或恢复按钮",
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
    text          = "恢复",
    textColor     = STYLE.RESPAWN_CTA_BLUE_TXT_COLOR,
    fontSize      = m.fsPause,
    onClick       = function()
      self._paymentPromptActive = false
      self:CloseDetail()
      if self.ctx and self.ctx.onCancelPause then
        self.ctx.onCancelPause()
      end
    end,
  }, api)
  append_conns(self.conns, cancelHandle.conns)
  self.nodes.cancelPauseBtn = cancelHandle.root
  self.nodes.cancelPauseHandle = cancelHandle

  local rightPanel = EuiPrimitives.create_unit(world, "EUIImage", {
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

    local cardBorder = EuiPrimitives.create_unit(world, "EUIImage", {
      Parent       = rightPanel,
      Name         = "panel_shopCardBorder_" .. goodsId,
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, defaultBorder),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, cellX, cellY),
      Size         = UiStyle.ToVector2(api, m.rcellW, cellH),
      TouchEnabled = true,
      SwallowTouchEnabled = false,
    })
    bind_conn(self.conns, cardBorder.OnClicked, function()
      self:OpenDetail(goodsId)
    end)
    local cardBg = EuiPrimitives.create_unit(world, "EUIImage", {
      Parent       = cardBorder,
      Name         = "panel_shopCard_" .. goodsId,
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, defaultBg),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, m.rcellW * 0.5, cellH * 0.5),
      Size         = UiStyle.ToVector2(api, cm.cW, cm.cH),
      TouchEnabled = true,
      SwallowTouchEnabled = false,
    })
    bind_conn(self.conns, cardBg.OnClicked, function()
      self:OpenDetail(goodsId)
    end)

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

    local totalStrip = EuiPrimitives.create_unit(world, "EUIImage", {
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
        self:OpenDetail(goodsId)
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
      cardHotspot    = cardBg,
      woodSlot       = woodSlot,
      nameLabel      = nameLabel,
      tierLabel      = tierLabel,
      totalStrip     = totalStrip,
      totalLabel     = totalLabel,
      preDeathLabel  = preDeathLabel,
      changeLabel    = totalLabel,
      capLabel       = preDeathLabel,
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

  local lossBorder = EuiPrimitives.create_unit(world, "EUIImage", {
    Parent       = rightPanel,
    Name         = "panel_lossCompareBorder",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_LOSS_BORDER_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, m.rightLossX, m.rightLossY),
    Size         = UiStyle.ToVector2(api, m.rightLossW, m.rightLossH),
    TouchEnabled = false,
  })
  local lossCard = EuiPrimitives.create_unit(world, "EUIImage", {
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
        local ok = self.ctx.onBuyShopItem(GOODS_ID.COIN_RESPAWN)
        if ok ~= false then
          self._paymentPromptActive = true
        end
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
        local ok = self.ctx.onBuyShopItem(GOODS_ID.KEEP_RESPAWN)
        if ok ~= false then
          self._paymentPromptActive = true
        end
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

  local dm = m.detail
  local detailPanel = EuiPrimitives.create_unit(world, "EUIImage", {
    Parent              = panel,
    Name                = "panel_shopGoodsDetail",
    Image               = STYLE.ASSET_SOLID,
    Color               = UiStyle.ToColor(api, STYLE.ICE_CYAN_BORDER_COLOR or STYLE.RESPAWN_CARD_BORDER_COLOR),
    StretchArea         = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position            = UiStyle.ToVector2(api, m.rightPanel.x, m.rightPanel.y),
    Size                = UiStyle.ToVector2(api, dm.w, dm.h),
    Visible             = false,
    TouchEnabled        = false,
    SwallowTouchEnabled = false,
    LocalZOrder         = 30,
  })
  bind_conn(self.conns, detailPanel.OnTouchBegan, function()
    try_cancel_pause(self, false)
  end)
  local detailBg = UiStyle.CreateImage(world, {
    parent       = detailPanel,
    name         = "panel_shopGoodsDetailBg",
    image        = STYLE.ASSET_SOLID,
    color        = STYLE.RESPAWN_TOP_BG_COLOR,
    stretchArea  = STYLE.SA_PANEL,
    x            = dm.w * 0.5,
    y            = dm.h * 0.5,
    w            = dm.innerW,
    h            = dm.innerH,
    touchEnabled = false,
    zOrder       = 0,
  }, api)
  local detailIcon = UiStyle.CreateImage(world, {
    parent       = detailPanel,
    name         = "img_shopDetailIcon",
    image        = SHOP_ITEM_META[GOODS_ID.PERM_LV].icon,
    x            = dm.iconX,
    y            = dm.headerY,
    w            = dm.iconSz,
    h            = dm.iconSz,
    touchEnabled = false,
    zOrder       = 2,
  }, api)
  local detailName = UiStyle.CreateLabel(world, {
    parent       = detailPanel,
    name         = "label_shopDetailName",
    text         = SHOP_ITEM_META[GOODS_ID.PERM_LV].title,
    x            = dm.nameX,
    y            = dm.headerY,
    w            = dm.nameW,
    h            = dm.headerH,
    fontSize     = dm.fsName,
    textColor    = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
    touchEnabled = false,
    zOrder       = 2,
  }, api)
  local detailCap = UiStyle.CreateLabel(world, {
    parent       = detailPanel,
    name         = "label_shopDetailCap",
    text         = "已购 0/20",
    x            = dm.capLabelX,
    y            = dm.capY,
    w            = dm.capLabelW,
    h            = dm.capH,
    fontSize     = dm.fsCap,
    textColor    = STYLE.RESPAWN_TOTAL_TXT_COLOR,
    touchEnabled = false,
    zOrder       = 2,
  }, api)
  local detailBefore = UiStyle.CreateLabel(world, {
    parent       = detailPanel,
    name         = "label_shopDetailBefore",
    text         = "",
    x            = dm.labelX,
    y            = dm.beforeY,
    w            = dm.labelW,
    h            = dm.lineH,
    fontSize     = dm.fsLine,
    textColor    = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
    touchEnabled = false,
    zOrder       = 2,
  }, api)
  local detailAfter = UiStyle.CreateLabel(world, {
    parent       = detailPanel,
    name         = "label_shopDetailAfter",
    text         = "",
    x            = dm.labelX,
    y            = dm.afterY,
    w            = dm.labelW,
    h            = dm.lineH,
    fontSize     = dm.fsLine,
    textColor    = STYLE.ICE_LIFE_GREEN_COLOR or STYLE.RESPAWN_TOTAL_TXT_COLOR,
    touchEnabled = false,
    zOrder       = 2,
  }, api)

  local function step_detail(delta)
    local current = self._detailGoodsId
    local idx = 1
    for i, gid in ipairs(SHOP_GOODS_ORDER) do
      if gid == current then
        idx = i
        break
      end
    end
    local nextIdx = (idx - 1 + delta) % #SHOP_GOODS_ORDER + 1
    self:OpenDetail(SHOP_GOODS_ORDER[nextIdx])
  end

  local prevHandle = UiStyle.CreateColorBtn(world, {
    parent        = detailPanel,
    name          = "btn_shopDetailPrev",
    labelName     = "label_shopDetailPrev",
    x             = dm.prevX,
    y             = dm.capY,
    w             = dm.prevW,
    h             = dm.capH,
    color         = STYLE.RESPAWN_BUY_OPEN_BG_COLOR,
    pressColor    = STYLE.RESPAWN_BUY_OPEN_PRESS_COLOR,
    text          = "<",
    textColor     = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
    fontSize      = dm.fsCap,
    zOrder        = 3,
    onClick       = function() step_detail(-1) end,
  }, api)
  local nextHandle = UiStyle.CreateColorBtn(world, {
    parent        = detailPanel,
    name          = "btn_shopDetailNext",
    labelName     = "label_shopDetailNext",
    x             = dm.nextX,
    y             = dm.capY,
    w             = dm.prevW,
    h             = dm.capH,
    color         = STYLE.RESPAWN_BUY_OPEN_BG_COLOR,
    pressColor    = STYLE.RESPAWN_BUY_OPEN_PRESS_COLOR,
    text          = ">",
    textColor     = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
    fontSize      = dm.fsCap,
    zOrder        = 3,
    onClick       = function() step_detail(1) end,
  }, api)
  local closeHandle = UiStyle.CreateColorBtn(world, {
    parent        = detailPanel,
    name          = "btn_shopDetailClose",
    labelName     = "label_shopDetailClose",
    x             = dm.closeX,
    y             = dm.headerY,
    w             = dm.closeSz,
    h             = dm.closeSz,
    color         = STYLE.RESPAWN_CANCEL_BG_COLOR,
    pressColor    = STYLE.RESPAWN_CANCEL_PRESS_COLOR,
    text          = "X",
    textColor     = STYLE.RESPAWN_CTA_BLUE_TXT_COLOR,
    fontSize      = dm.fsName,
    zOrder        = 3,
    onClick       = function() self:CloseDetail() end,
  }, api)
  append_conns(self.conns, prevHandle.conns)
  append_conns(self.conns, nextHandle.conns)
  append_conns(self.conns, closeHandle.conns)

  local confirmHandle = UiStyle.CreateColorBtn(world, {
    parent        = detailPanel,
    name          = "btn_shopDetailConfirm",
    labelName     = "label_shopDetailConfirm",
    x             = dm.confirmX,
    y             = dm.btnY,
    w             = dm.confirmW,
    h             = dm.btnH,
    color         = STYLE.ICE_ORANGE_COLOR or STYLE.RESPAWN_CTA_GOLD_BG_COLOR,
    pressColor    = STYLE.RESPAWN_CTA_GOLD_PRESS_COLOR,
    disabledColor = STYLE.RESPAWN_BUY_CAPPED_BG_COLOR,
    text          = "确认购买",
    textColor     = STYLE.ICE_SNOW_TEXT_COLOR or STYLE.RESPAWN_CTA_BLUE_TXT_COLOR,
    fontSize      = dm.fsBtn,
    zOrder        = 3,
    onClick       = function()
      self:ConfirmDetailPurchase()
    end,
  }, api)
  local detailCancelHandle = UiStyle.CreateColorBtn(world, {
    parent        = detailPanel,
    name          = "btn_shopDetailCancel",
    labelName     = "label_shopDetailCancel",
    x             = dm.cancelX,
    y             = dm.btnY,
    w             = dm.cancelW,
    h             = dm.btnH,
    color         = STYLE.RESPAWN_CANCEL_BG_COLOR,
    pressColor    = STYLE.RESPAWN_CANCEL_PRESS_COLOR,
    text          = "关闭详情",
    textColor     = STYLE.RESPAWN_CTA_BLUE_TXT_COLOR,
    fontSize      = dm.fsBtn,
    zOrder        = 3,
    onClick       = function()
      if self._paymentPromptActive then
        try_cancel_pause(self, true)
      else
        self:CloseDetail()
      end
    end,
  }, api)
  append_conns(self.conns, confirmHandle.conns)
  append_conns(self.conns, detailCancelHandle.conns)
  local detailPriceHandle = PriceDisplay.create(world, {
    parent = confirmHandle.root,
    namePrefix = "price_shopDetail",
    iconName = "img_shopDetailPriceIcon",
    amountLabelName = "label_shopDetailPriceAmount",
    fontSize = dm.fsBtn,
    textColor = STYLE.ICE_SNOW_TEXT_COLOR or STYLE.RESPAWN_CTA_BLUE_TXT_COLOR,
    zOrder = 4,
  }, api)

  self.nodes.detailPanel = detailPanel
  self.nodes.detailBg = detailBg
  self.nodes.detailIcon = detailIcon
  self.nodes.detailName = detailName
  self.nodes.detailCap = detailCap
  self.nodes.detailBefore = detailBefore
  self.nodes.detailAfter = detailAfter
  self.nodes.detailPrevBtn = prevHandle.root
  self.nodes.detailNextBtn = nextHandle.root
  self.nodes.detailCloseBtn = closeHandle.root
  self.nodes.detailConfirmBtn = confirmHandle.root
  self.nodes.detailCancelBtn = detailCancelHandle.root
  self._detailPrevHandle = prevHandle
  self._detailNextHandle = nextHandle
  self._detailCloseHandle = closeHandle
  self._detailConfirmHandle = confirmHandle
  self._detailCancelHandle = detailCancelHandle
  self._detailPriceHandle = detailPriceHandle
  self._detailGoodsId = nil
  self._purchasePromptGoodsId = nil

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

-- 打开或切换具体商品详情；切换时直接回调新 goodsId（不经过 nil），供 #251 接管详情暂停额度。
function UiRespawnShopView:OpenDetail(goodsId)
  if not self.nodes then
    return false
  end
  return set_detail_goods(self, goodsId)
end

function UiRespawnShopView:CloseDetail()
  return set_detail_goods(self, nil)
end

-- 只读详情状态查询：未打开为 nil，打开期间为当前商品 goodsId。
function UiRespawnShopView:GetDetailGoodsId()
  return self._detailGoodsId or nil
end

function UiRespawnShopView:IsDetailOpen()
  return self._detailGoodsId ~= nil
end

local refresh_countdown_widgets

function UiRespawnShopView:ConfirmDetailPurchase()
  local goodsId = self._detailGoodsId
  if goodsId == nil or not self.nodes or not self.ctx then
    return false
  end
  local onBuy = self.ctx.onBuyShopItem
  if type(onBuy) ~= "function" then
    return false
  end
  local meta = SHOP_ITEM_META[goodsId]
  local shopCtx = self._shopContext or {}
  if meta and shopCtx.perm and shopCtx.byId then
    local benefit = compute_item_benefit(
      goodsId, meta, shopCtx.perm, shopCtx.charms or 0, shopCtx.respawnCount or 0, shopCtx.byId, shopCtx.remain
    )
    if benefit.disabled then
      return false
    end
  end
  local ok, accepted = pcall(onBuy, goodsId)
  if not ok then
    return false
  end
  if accepted ~= false then
    self._paymentPromptActive = true
    self._purchasePromptGoodsId = goodsId
    refresh_detail_cancel_label(self)
    if self._lastRespawnState then
      self._lastPauseMode = nil
      refresh_countdown_widgets(self, self._lastRespawnState)
    end
    self._purchaseBaselineCharms = shopCtx.charms or tonumber(self._lastRespawnState and self._lastRespawnState.permRespawnCharmCount) or 0
    local basePerm = shopCtx.perm or (self._lastRespawnState and self._lastRespawnState.permStats) or {}
    self._purchaseBaselinePerm = meta and meta.permKey and tonumber(basePerm[meta.permKey]) or nil
  end
  return accepted ~= false
end

function UiRespawnShopView:Init(ctx)
  self:Destroy()
  build_view(self, ctx)
end

function UiRespawnShopView:Destroy()
  if self._detailGoodsId ~= nil and self.ctx and type(self.ctx.onDetailGoodsChanged) == "function" then
    pcall(self.ctx.onDetailGoodsChanged, nil)
  end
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
  self._frozenPreDeathKillStreak = nil
  self._frozenPreDeathKillStreakKey = nil
  self._autoCancelSent = nil
  self._paymentPromptActive = nil
  self._lastIsPaused = nil
  self._lastPauseRemain = nil
  self._detailGoodsId = nil
  self._purchasePromptGoodsId = nil
  self._purchaseBaselineCharms = nil
  self._purchaseBaselinePerm = nil
  self._shopContext = nil
  self._detailPrevHandle = nil
  self._detailNextHandle = nil
  self._detailCloseHandle = nil
  self._detailConfirmHandle = nil
  self._detailCancelHandle = nil
  self._detailPriceHandle = nil
end

local function pause_banner_mode(self)
  if self:IsDetailOpen() then
    return self._paymentPromptActive and "prompt" or "detail"
  end
  return "pay"
end

refresh_countdown_widgets = function(self, rs)
  local nodes, cache, api = self.nodes, self.cache, self._api
  local remain = math.max(0.0, tonumber(rs.respawnRemain) or 0.0)
  local total = math.max(0.0, tonumber(rs.respawnTotal) or 0.0)
  local displaySec = to_int(rs.displaySeconds or ((remain > 1e-9) and math.ceil(remain - 1e-9) or 0))
  local isPaused = (rs.isPaused == true)
  local pauseRemain = math.max(0.0, tonumber(rs.pauseRemain) or 0.0)

  if self._lastCdDisplaySec ~= displaySec then
    self._lastCdDisplaySec = displaySec
    set_dirty(cache, "cdText", string.format("%ds", displaySec), nodes.countdownLabel, "Text")
    set_dirty(cache, "autoText", string.format("跳过 %ds 等待 · 局内成长与道具清零", displaySec), nodes.autoRespawnLabel, "Text")
  end
  set_dirty_color(
    cache,
    "cdColor",
    isPaused and STYLE.RESPAWN_CD_PAUSED_COLOR or STYLE.RESPAWN_CD_NORMAL_COLOR,
    isPaused and "paused" or "normal",
    nodes.countdownLabel,
    "TextColor",
    api
  )

  if isPaused ~= self._lastCdPaused or total ~= self._lastCdTotal then
    self._lastCdPaused = isPaused
    self._lastCdTotal = total
    local cdSubText
    if isPaused then
      cdSubText = "倒计时已冻结"
    elseif total > 0 then
      cdSubText = string.format("后免费复活（总 %ss）", format_wait_seconds(total))
    else
      cdSubText = "后免费复活"
    end
    set_dirty(cache, "cdSubText", cdSubText, nodes.countdownSubLabel, "Text")
  end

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

  set_dirty(cache, "isPaused", isPaused, nodes.pauseBanner, "Visible")
  set_dirty(cache, "pauseBannerTouch", isPaused, nodes.pauseBanner, "TouchEnabled")
  local pauseTenths = math.floor(pauseRemain * 10 + 0.5)
  local pauseMode = pause_banner_mode(self)
  if isPaused and (pauseTenths ~= self._lastPauseTenths or pauseMode ~= self._lastPauseMode) then
    self._lastPauseTenths = pauseTenths
    self._lastPauseMode = pauseMode
    local pauseText
    if pauseMode == "detail" then
      pauseText = string.format("详情暂停（%.1fs）· 关闭详情恢复倒计时", pauseRemain)
    else
      pauseText = string.format("支付暂停（%.1fs）· 点面板空白或恢复按钮", pauseRemain)
    end
    set_dirty(cache, "pauseText", pauseText, nodes.pauseLockLabel, "Text")
  end
  refresh_detail_cancel_label(self)
  if isPaused then
    local m = self._metrics
    if m then
      EuiPrimitives.set_font_size(self._layoutCache, "pauseLockLabel_fs", nodes.pauseLockLabel, fit_pause_label_font(m, nodes.pauseLockLabel))
      if nodes.cancelPauseHandle and nodes.cancelPauseHandle.label then
        EuiPrimitives.set_font_size(self._layoutCache, "cancelPauseHandle_lbl_fs", nodes.cancelPauseHandle.label, fit_cancel_pause_font(m, nodes.cancelPauseHandle))
      end
    end
    set_dirty_disabled(cache, "cancelDisabled", false, nodes.cancelPauseHandle)
  end
end

local function refresh_charm_widgets(self, remain)
  local meta = SHOP_ITEM_META[GOODS_ID.RESPAWN_CHARM]
  local shopCtx = self._shopContext
  local byId = shopCtx and shopCtx.byId or nil
  local item = byId and byId[GOODS_ID.RESPAWN_CHARM]
  local charms = (shopCtx and shopCtx.charms) or 0
  local cur = to_int((item and item.current) or charms)
  local maxCap = to_int((item and item.max) or meta.cap)
  local capped = (item and item.capped == true) or (cur >= maxCap)
  local respawnCount = (shopCtx and shopCtx.respawnCount) or 0
  local beforeValue, afterValue = compute_charm_values(remain, respawnCount, cur, capped)
  local beforeTenths = math.floor(beforeValue * 10 + 0.5)
  local afterTenths = math.floor(afterValue * 10 + 0.5)
  if self._charmTickBefore == beforeTenths and self._charmTickAfter == afterTenths
    and self._charmTickCapped == capped
  then
    return
  end
  self._charmTickBefore = beforeTenths
  self._charmTickAfter = afterTenths
  self._charmTickCapped = capped
  local beforeUnit = format_wait_with_unit(beforeValue)
  local afterUnit = format_wait_with_unit(afterValue)
  self._charmTickBeforeText = beforeUnit
  self._charmTickAfterText = afterUnit

  local card = self.nodes.shopCards and self.nodes.shopCards[GOODS_ID.RESPAWN_CHARM]
  local cardCache = self.cache.shop and self.cache.shop[GOODS_ID.RESPAWN_CHARM]
  if card and card.totalLabel and cardCache then
    set_dirty(cardCache, "totalText", beforeUnit .. " → " .. afterUnit, card.totalLabel, "Text")
  end
  if self._detailGoodsId ~= GOODS_ID.RESPAWN_CHARM then
    return
  end
  if self._shopContext then
    self._shopContext.remain = beforeValue
  end
  set_dirty(self.cache, "detailBeforeText", "购买前 复活等待 " .. beforeUnit, self.nodes.detailBefore, "Text")
  local afterText = capped
    and "购买后 MAX"
    or ("购买后 复活等待 " .. afterUnit)
  set_dirty(self.cache, "detailAfterText", afterText, self.nodes.detailAfter, "Text")
end

function UiRespawnShopView:UpdateRespawnTick(respawnState, hudStats)
  self._lastRespawnState = respawnState
  if hudStats ~= nil then
    self._lastHudStats = hudStats
  end
  if not self.nodes or type(respawnState) ~= "table" or respawnState.visible ~= true then
    return
  end
  local rs = respawnState
  refresh_countdown_widgets(self, rs)
  local remain = math.max(0.0, tonumber(rs.respawnRemain) or 0.0)
  if self._shopContext then
    self._shopContext.remain = remain
  end
  refresh_charm_widgets(self, remain)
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
    self._paymentPromptActive = false
    set_detail_goods(self, nil)
    self._frozenPreDeathKillStreak = nil
    self._frozenPreDeathKillStreakKey = nil
    self._autoCancelSent = false
    self._lastIsPaused = false
    self._lastPauseRemain = 0.0
    set_dirty(cache, "visible", false, nodes.mask, "Visible")
    set_dirty(cache, "isPaused", false, nodes.pauseBanner, "Visible")
    set_dirty(cache, "pauseBannerTouch", false, nodes.pauseBanner, "TouchEnabled")
    return
  end

  local isVisible = (rs.visible == true)
  set_dirty(cache, "visible", isVisible, nodes.mask, "Visible")
  if not isVisible then
    self._paymentPromptActive = false
    set_detail_goods(self, nil)
    self._frozenPreDeathKillStreak = nil
    self._frozenPreDeathKillStreakKey = nil
    self._autoCancelSent = false
    self._lastIsPaused = false
    self._lastPauseRemain = 0.0
    set_dirty(cache, "isPaused", false, nodes.pauseBanner, "Visible")
    set_dirty(cache, "pauseBannerTouch", false, nodes.pauseBanner, "TouchEnabled")
    return
  end

  local hud = hudStats or rs.hudStats or self._lastHudStats or {}
  local remain = math.max(0.0, tonumber(rs.respawnRemain) or 0.0)
  local respawnCount = to_int(rs.respawnCount)
  local charms = to_int(clamp(tonumber(rs.permRespawnCharmCount) or 0, 0, Config.MAX_RESPAWN_CHARMS))
  local isPaused = (rs.isPaused == true)
  local pauseRemain = math.max(0.0, tonumber(rs.pauseRemain) or 0.0)
  if not isPaused then
    self._paymentPromptActive = false
  end
  if (not isPaused)
    or (not self._lastIsPaused)
    or (pauseRemain > (self._lastPauseRemain or 0.0) + 0.05) then
    self._autoCancelSent = false
  end
  self._lastIsPaused = isPaused
  self._lastPauseRemain = pauseRemain
  local isDead = (rs.state == nil) or (rs.state == Config.PLAYER_STATE.DEAD)
  if not isDead then
    self._paymentPromptActive = false
    set_detail_goods(self, nil)
  end
  if rs.closedDetailGoodsId ~= nil and rs.closedDetailGoodsId == self._detailGoodsId then
    set_detail_goods(self, nil, true)
  end
  local perm = rs.permStats or hud.permStats or {}
  local pendingPurchase = self._purchasePromptGoodsId
  if pendingPurchase ~= nil and pendingPurchase == self._detailGoodsId and not isPaused then
    local meta = SHOP_ITEM_META[pendingPurchase]
    local purchased = false
    if meta and meta.isCharm then
      purchased = charms > (self._purchaseBaselineCharms or charms)
    elseif meta and meta.permKey and self._purchaseBaselinePerm ~= nil then
      purchased = (tonumber(perm[meta.permKey]) or 0) > self._purchaseBaselinePerm
    end
    if purchased or not isDead then
      set_detail_goods(self, nil)
    end
  end
  local run = read_run_stats(hud, rs)

  local preDeathKillStreak
  if not isDead then
    self._frozenPreDeathKillStreak = nil
    self._frozenPreDeathKillStreakKey = nil
    preDeathKillStreak = to_int(hud.killStreak or rs.killStreak or 0)
  elseif type(rs.preDeathStats) == "table" then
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

  refresh_countdown_widgets(self, rs)

  local killCnt = rs.killCount ~= nil and to_int(rs.killCount) or to_int(hud.killCount)
  if rs.killCount ~= nil and rs.lifeId ~= nil and hud.lifeId ~= nil and rs.lifeId == hud.lifeId then
    local rsTime = tonumber(rs.serverTime)
    local hudTime = tonumber(hud.serverTime)
    local hudKill = to_int(hud.killCount)
    local hudSeq = tonumber(hud.stateSeq)
    local rsSeq = tonumber(rs.stateSeq)
    local isFreshHud = (rsTime and hudTime and hudTime >= rsTime)
      or (hudSeq ~= nil and rsSeq ~= nil and hudSeq > rsSeq)
    if isFreshHud and hudKill > killCnt then
      killCnt = hudKill
    end
  end
  local summaryText = string.format("%d 击杀", killCnt)
  set_dirty(cache, "summaryText", summaryText, nodes.summaryLabel, "Text")
  local streakText = string.format("%d 连杀", preDeathKillStreak)
  set_dirty(cache, "preDeathStreakText", streakText, nodes.preDeathStreakLabel, "Text")

  local timesText = string.format("本局已复活 %d 次", respawnCount)
  set_dirty(cache, "timesText", timesText, nodes.respawnTimesLabel, "Text")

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
  local quotes = {}
  for _, goodsId in ipairs(SHOP_GOODS_ORDER) do
    local card = nodes.shopCards[goodsId]
    local cCache = cache.shop[goodsId]
    local meta = SHOP_ITEM_META[goodsId]

    if card and meta then
      local quote = resolve_quote(goodsId)
      quotes[goodsId] = quote
      local benefit = compute_item_benefit(goodsId, meta, effectivePerm, charms, respawnCount, byId, remain)
      local isCapped = benefit.capped
      local isDisabled = benefit.disabled

      set_dirty(cCache, "tierText", meta.effect or "", card.tierLabel, "Text")

      set_dirty(cCache, "totalText", benefit.changeText, card.totalLabel, "Text")
      set_dirty(cCache, "preDeathText", benefit.capText, card.preDeathLabel, "Text")

      local capStateKey
      local buyText
      local visibleQuote = quote
      if isCapped then
        capStateKey = "capped"
        buyText = "MAX"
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

  self._shopContext = {
    perm = effectivePerm,
    charms = charms,
    respawnCount = respawnCount,
    remain = remain,
    byId = byId,
  }
  if self._detailGoodsId ~= nil then
    refresh_detail(self, quotes[self._detailGoodsId])
  end
  self._charmTickBefore = nil
  refresh_charm_widgets(self, remain)
end

return UiRespawnShopView
