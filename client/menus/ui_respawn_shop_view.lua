local Config = require("common.kernel.api").Config
local Stats = require("common.kernel.api").Stats
local Protocol = require("common.protocol.api").Protocol
local UiStyle = require("client.ui_kit.api").UiStyle
local UiLayout = require("client.ui_kit.api").UiLayout
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives

local UiRespawnShopView = {}
UiRespawnShopView.__index = UiRespawnShopView

local STYLE = UiStyle.STYLE
local GOODS_ID = Config.GOODS_ID
local CURRENCY_META = UiStyle.CURRENCY_META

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

local BASE_LEVEL = Config.BASE_LEVEL or 1
local MAX_LEVEL = Config.MAX_LEVEL or 20
local MAX_ATK_DISPLAY = to_int(Stats.blade_max_dur(MAX_LEVEL))
local MAX_CNT_DISPLAY = to_int(Config.MAX_BLADE_COUNT)
local MAX_SPD_DISPLAY = to_int(Config.MAX_BLADE_SPEED_DEG)
local STEP_MOVE_PCT_DISPLAY = to_int((Config.STEP_WALK_SPEED_PCT or 0.10) * 100)
local BASE_MOVE_PCT_DISPLAY = 100
local MAX_MOVE_PCT_DISPLAY = BASE_MOVE_PCT_DISPLAY + to_int(Config.MAX_MOVE_STEPS or 19) * STEP_MOVE_PCT_DISPLAY
local STEP_HP_DISPLAY = to_int(Config.STEP_MAX_HEALTH or 100)
local MAX_HP_DISPLAY = to_int(
  Config.MAX_HEALTH_CAP or (Config.BASE_MAX_HEALTH + (Config.MAX_HP_STEPS or 19) * STEP_HP_DISPLAY)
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

-- 商城消费字段的不可变值指纹：零临时表分配，区分 nil/空串/缺省表/全零表，
-- 并覆盖阵亡快照缺失或存活态下归一化回退所依赖的阵亡序号、六项属性与临时移速标记。
-- 商城新增消费字段时须同步维护此投影与 HudController 的离线兜底投影。
local function build_respawn_hud_memo(hs)
  if type(hs) ~= "table" then
    return ""
  end
  local hasRun = type(hs.runStats) == "table"
  local run = hasRun and hs.runStats or false
  local hasPerm = type(hs.permStats) == "table"
  local perm = hasPerm and hs.permStats or false
  local hasTempSpeedMod = (hs.isSlowed == true)
    or ((tonumber(hs.slowRemain) or 0) > 0)
    or (hs.isSpeedBoosted == true)
    or ((tonumber(hs.speedBoostRemain) or 0) > 0)
  local heldToken = (hs.heldItem == nil) and "<nil>" or tostring(hs.heldItem)
  local charmToken = (hs.permRespawnCharmCount == nil) and "<nil>" or tostring(hs.permRespawnCharmCount)
  return string.format(
    "%s|%s|%d:%s,%s,%s,%s,%s,%s|%d:%s,%s,%s,%s,%s,%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%d",
    tostring(hs.killCount or 0),
    heldToken,
    hasRun and 1 or 0,
    tostring(run and run.lv or 0), tostring(run and run.cnt or 0), tostring(run and run.spd or 0),
    tostring(run and run.len or 0), tostring(run and run.move or 0), tostring(run and run.hp or 0),
    hasPerm and 1 or 0,
    tostring(perm and perm.lv or 0), tostring(perm and perm.cnt or 0), tostring(perm and perm.spd or 0),
    tostring(perm and perm.len or 0), tostring(perm and perm.move or 0), tostring(perm and perm.hp or 0),
    charmToken,
    tostring(hs.deathId or ""),
    tostring(hs.bladeLevel or ""),
    tostring(hs.bladeMaxDur or ""),
    tostring(hs.bladeCount or ""),
    tostring(hs.bladeSpeedDeg or ""),
    tostring(hs.bladeLength or ""),
    tostring(hs.walkSpeed or ""),
    tostring(hs.moveSteps or ""),
    tostring(hs.maxHealth or ""),
    tostring(hs.hpSteps or ""),
    hasTempSpeedMod and 1 or 0
  )
end

UiRespawnShopView.respawn_hud_memo = build_respawn_hud_memo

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
  local padX = math.min(20 * scale, math.max(4, btnW * 0.05))
  local padY = math.min(12 * scale, math.max(2, btnH * 0.08))
  local rowGap = math.min(10 * scale, math.max(2, btnH * 0.06))
  local availH = math.max(12, btnH - 2 * padY - rowGap)

  local topRowH = math.min(math.floor(48 * scale), math.max(8, math.floor(availH * 0.56)))
  local botRowH = math.min(math.floor(38 * scale), math.max(6, math.floor(availH - topRowH)))
  local blockH = topRowH + rowGap + botRowH
  local blockBottom = (btnH - blockH) * 0.5
  local botRowY = blockBottom + botRowH * 0.5
  local topRowY = blockBottom + botRowH + rowGap + topRowH * 0.5

  local iconSz = math.max(8, math.min(math.floor(38 * scale), topRowH, math.floor(btnW * 0.16)))
  local iconGap = math.min(10 * scale, math.max(2, btnW * 0.03))
  local iconX = padX + iconSz * 0.5
  local titleLeft = padX + iconSz + iconGap
  local titleW = math.max(8, btnW - titleLeft - padX)
  local titleX = titleLeft + titleW * 0.5
  local subW = math.max(8, btnW - 2 * padX)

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

  local topSec = resp.topSection
  local topH = topSec.h
  local topScale = math.min(scale, topH / 148)
  local railInset = math.max(0, (layout.leftSysRailX or 0) - (resp.safeSide or 0) - pad)
  local topPadX = math.min(math.max(18 * scale, railInset), math.max(4, innerW * 0.10))
  local colGap = math.min(16 * scale, math.max(4, innerW * 0.018))
  local usableTopW = math.max(12, innerW - 2 * topPadX)
  local leftColW = math.max(4, math.floor((usableTopW - 2 * colGap) * 0.36))
  local midColW = math.max(4, math.floor((usableTopW - 2 * colGap) * 0.28))
  local rightColW = math.max(4, usableTopW - 2 * colGap - leftColW - midColW)
  local leftCenterX = topPadX + leftColW * 0.5
  local midCenterX = topPadX + leftColW + colGap + midColW * 0.5
  local rightCenterX = innerW - topPadX - rightColW * 0.5

  local pausePadB = math.max(2, math.floor(8 * topScale))
  local pauseH = math.max(14, math.min(math.floor(44 * topScale), math.max(14, math.floor(topH * 0.28))))
  local pauseY = pausePadB + pauseH * 0.5
  local progGap = math.max(2, math.floor(7 * topScale))
  local progH = math.max(6, math.min(math.floor(18 * topScale), math.max(6, math.floor(topH * 0.14))))
  local progW = usableTopW
  local progY = pausePadB + pauseH + progGap + progH * 0.5
  local progTopY = progY + progH * 0.5

  local infoGap = math.max(2, math.floor(6 * topScale))
  local topPadT = math.max(2, math.floor(6 * topScale))
  local infoBottomY = progTopY + infoGap
  local infoTopY = math.max(infoBottomY + 12, topH - topPadT)
  local infoAreaH = math.max(12, infoTopY - infoBottomY)

  local sideRowGap = math.max(2, math.floor(6 * topScale))
  local sideRow1H = math.max(5, math.floor((infoAreaH - sideRowGap) * 0.52))
  local sideRow2H = math.max(5, infoAreaH - sideRowGap - sideRow1H)
  local row1Y = infoTopY - sideRow1H * 0.5
  local row2Y = infoBottomY + sideRow2H * 0.5

  local midRowGap = math.max(2, math.floor(4 * topScale))
  local cdH = math.max(6, math.floor((infoAreaH - midRowGap) * 0.66))
  local cdSubH = math.max(4, infoAreaH - midRowGap - cdH)
  local cdY = infoTopY - cdH * 0.5
  local cdSubY = infoBottomY + cdSubH * 0.5

  local pauseInset = math.min(2, math.max(1, math.floor(pauseH * 0.12)))
  local pInW = math.max(4, progW - 2 * pauseInset)
  local pInH = math.max(4, pauseH - 2 * pauseInset)
  local lockPadL = math.min(12 * scale, pInW * 0.03)
  local cancelPadR = math.min(8 * scale, pInW * 0.025)
  local pauseInnerGap = math.min(8 * scale, pInW * 0.02)
  local lockSize = math.max(6, math.min(math.floor(26 * scale), math.max(6, pInH - 2), math.floor(pInW * 0.12)))
  local cancelW = math.max(36, math.min(math.floor(216 * scale), math.floor(pInW * 0.42)))
  local cancelH = math.max(8, math.min(pInH - 2, math.max(24, math.floor(34 * topScale))))
  local pauseTxtLeft = lockPadL + lockSize + pauseInnerGap
  local pauseTxtRight = pInW - cancelPadR - cancelW - pauseInnerGap
  local pauseTxtW = math.max(8, pauseTxtRight - pauseTxtLeft)

  local midSec = resp.midSection
  local cols = midSec.cols or 4
  local rows = midSec.rows or 2
  local gridPad = math.min(math.floor(14 * scale), math.max(2, math.floor(innerW * 0.02)), math.max(2, math.floor(midSec.h * 0.04)))
  local gridGap = math.min(math.floor(midSec.gap or (14 * scale)), math.max(2, math.floor(innerW * 0.02)), math.max(2, math.floor(midSec.h * 0.04)))
  local cellW = math.max(16, math.floor((innerW - 2 * gridPad - (cols - 1) * gridGap) / cols))
  local cellH = math.max(16, math.floor((midSec.h - 2 * gridPad - (rows - 1) * gridGap) / rows))
  local cardInset = math.min(3, math.max(1, math.floor(math.min(cellW, cellH) * 0.08)))
  local cW = math.max(10, cellW - 2 * cardInset)
  local cH = math.max(10, cellH - 2 * cardInset)

  local cardPadX = math.min(10 * scale, math.max(2, cW * 0.035))
  local cardPadY = math.min(12 * scale, math.max(1, cH * 0.045))
  local cardRowGap = math.min(8 * scale, math.max(1, cH * 0.03))
  local availCardH = math.max(6, cH - 2 * cardPadY - 2 * cardRowGap)
  local targetBuyH = math.max(46, math.floor(64 * scale))
  local targetHeaderH = math.max(54, math.floor(86 * scale))
  local targetStripH = math.max(44, math.floor(96 * scale))
  local buyBtnH, totalStripH, headerH, stripGap
  if targetBuyH + targetStripH + targetHeaderH <= availCardH then
    buyBtnH = targetBuyH
    headerH = targetHeaderH
    local extraH = availCardH - buyBtnH - headerH - targetStripH
    totalStripH = targetStripH + math.floor(extraH * 0.65)
    stripGap = math.min(math.floor(14 * scale), math.max(cardRowGap, availCardH - buyBtnH - totalStripH - headerH))
  else
    local sumH = targetBuyH + targetStripH + targetHeaderH
    local minBuyH = math.min(8, math.max(1, availCardH - 2))
    buyBtnH = math.max(minBuyH, math.floor(availCardH * (targetBuyH / sumH)))
    local remH = math.max(2, availCardH - buyBtnH)
    local nonBuySum = targetStripH + targetHeaderH
    totalStripH = math.max(2, math.min(remH - 1, math.floor(remH * (targetStripH / nonBuySum))))
    headerH = math.max(1, remH - totalStripH)
    stripGap = cardRowGap
  end

  local buyBtnY = cardPadY + buyBtnH * 0.5
  local totalStripY = cardPadY + buyBtnH + stripGap + totalStripH * 0.5
  local headerTopY = cH - cardPadY
  local headerBottomY = headerTopY - headerH
  local slotSz = math.max(6, math.min(math.floor(68 * scale), math.floor(headerH), math.floor(cW * 0.24)))
  local slotCenterX = cardPadX + slotSz * 0.5
  local slotCenterY = headerBottomY + headerH * 0.5
  local infoColGap = math.min(10 * scale, math.max(2, cW * 0.03))
  local infoX = cardPadX + slotSz + infoColGap
  local infoW = math.max(8, cW - infoX - cardPadX)
  local infoCenterX = infoX + infoW * 0.5
  local tierGap = (headerH >= 5) and math.max(1, math.min(math.floor(4 * scale), headerH - 4)) or 0
  local availHeaderH = math.max(2, headerH - tierGap)
  local nameH = math.max(1, math.min(availHeaderH - 1, math.floor(availHeaderH * 0.56)))
  local tierH = math.max(1, availHeaderH - nameH)
  local nameY = headerTopY - nameH * 0.5
  local tierY = headerBottomY + tierH * 0.5
  local totalStripW = math.max(8, cW - 2 * cardPadX)
  local totalLabelW = math.max(6, totalStripW - math.min(6 * scale, totalStripW * 0.03))
  local stripPadY = math.min(math.floor(6 * scale), math.max(1, math.floor(totalStripH * 0.08)))
  local stripRowGap = (totalStripH >= 8) and math.min(math.floor(4 * scale), math.max(1, math.floor(totalStripH * 0.05))) or 0
  local stripInnerH = math.max(2, totalStripH - 2 * stripPadY - stripRowGap)
  local stripRowH = math.max(1, math.floor(stripInnerH * 0.5))
  local stripTopRowY = totalStripH - stripPadY - stripRowH * 0.5
  local stripBotRowY = stripPadY + stripRowH * 0.5

  local lossPadX = math.min(14 * scale, math.max(2, cW * 0.05))
  local lossPadY = math.min(12 * scale, math.max(2, cH * 0.05))
  local lossGap = math.min(8 * scale, math.max(1, cH * 0.04))
  local lossTitleH = math.min(math.floor(44 * scale), math.max(6, math.floor((cH - 2 * lossPadY - lossGap) * 0.30)))
  local lossTitleY = cH - lossPadY - lossTitleH * 0.5
  local lossBodyH = math.max(6, cH - 2 * lossPadY - lossTitleH - lossGap)
  local lossBodyY = lossPadY + lossBodyH * 0.5
  local lossTextW = math.max(8, cW - 2 * lossPadX)

  local botSec = resp.bottomSection
  local ctaGap = botSec.ctaGap or (20 * scale)
  local leftCtaW = botSec.leftCtaW or botSec.ctaW or math.floor((innerW - ctaGap) * 0.42)
  local rightCtaW = botSec.rightCtaW or (innerW - ctaGap - leftCtaW)
  local ctaH = botSec.h

  return {
    scale         = scale,
    w             = w,
    h             = h,
    pad           = pad,
    innerW        = innerW,
    topSec        = topSec,
    leftColW      = leftColW,
    midColW       = midColW,
    rightColW     = rightColW,
    leftCenterX   = leftCenterX,
    midCenterX    = midCenterX,
    rightCenterX  = rightCenterX,
    sideRow1H     = sideRow1H,
    sideRow2H     = sideRow2H,
    row1Y         = row1Y,
    row2Y         = row2Y,
    cdH           = cdH,
    cdSubH        = cdSubH,
    cdY           = cdY,
    cdSubY        = cdSubY,
    progW         = progW,
    progH         = progH,
    progY         = progY,
    pauseH        = pauseH,
    pauseY        = pauseY,
    pInW          = pInW,
    pInH          = pInH,
    lockX         = lockPadL + lockSize * 0.5,
    lockSize      = lockSize,
    pauseTxtX     = pauseTxtLeft + pauseTxtW * 0.5,
    pauseTxtW     = pauseTxtW,
    cancelX       = pInW - cancelPadR - cancelW * 0.5,
    cancelW       = cancelW,
    cancelH       = cancelH,
    midSec        = midSec,
    cols          = cols,
    rows          = rows,
    gridPad       = gridPad,
    gridGap       = gridGap,
    cellW         = cellW,
    cellH         = cellH,
    cW            = cW,
    cH            = cH,
    slotSz        = slotSz,
    slotCenterX   = slotCenterX,
    slotCenterY   = slotCenterY,
    infoCenterX   = infoCenterX,
    infoW         = infoW,
    nameY         = nameY,
    nameH         = nameH,
    tierY         = tierY,
    tierH         = tierH,
    totalStripW   = totalStripW,
    totalStripH   = totalStripH,
    totalStripY   = totalStripY,
    totalLabelW   = totalLabelW,
    stripRowH     = stripRowH,
    stripTopRowY  = stripTopRowY,
    stripBotRowY  = stripBotRowY,
    buyBtnW       = totalStripW,
    buyBtnH       = buyBtnH,
    buyBtnY       = buyBtnY,
    lossTitleY    = lossTitleY,
    lossTitleH    = lossTitleH,
    lossBodyY     = lossBodyY,
    lossBodyH     = lossBodyH,
    lossTextW     = lossTextW,
    botSec        = botSec,
    ctaGap        = ctaGap,
    leftCtaW      = leftCtaW,
    rightCtaW     = rightCtaW,
    ctaH          = ctaH,
    coinCta       = compute_cta_metrics(leftCtaW, ctaH, scale, fsSub, fsBadge),
    keepCta       = compute_cta_metrics(rightCtaW, ctaH, scale, fsTitle, fsBody),
    fsHero        = fit_font(fsHero, cdH),
    fsTitle       = fsTitle,
    fsSub         = fit_font(fsSub, sideRow1H),
    fsSideBody    = fit_font(fsBody, sideRow2H),
    fsCdSub       = fit_font(fsBadge, cdSubH),
    fsPause       = fit_font(fsBadge, math.min(pInH - 2, cancelH)),
    fsCardName    = fit_font(scaled_font(36, scale, 22), nameH),
    fsCardTier    = math.min(fit_font(scaled_font(26, scale, 18), tierH), math.max(12, math.floor(infoW / 9.2))),
    fsCardTotal   = math.min(fit_font(scaled_font(27, scale, 16), stripRowH), math.max(10, math.floor(totalLabelW / 14.8))),
    fsCardBuy     = fit_font(scaled_font(30, scale, 20), buyBtnH),
    fsLossTitle   = fit_font(scaled_font(32, scale, 19), lossTitleH),
    fsLossBody    = fit_font(scaled_font(26, scale, 17), lossBodyH),
  }
end

local function apply_top_layout(nodes, m, api, layoutCache)
  set_rect(layoutCache, "topSection", nodes.topSection, m.w * 0.5, m.topSec.y, m.innerW, m.topSec.h, api)

  relayout_label(layoutCache, "titleLabel", nodes.titleLabel, m.leftCenterX, m.row1Y, m.leftColW, m.sideRow1H, m.fsSub, api)
  relayout_label(layoutCache, "summaryLabel", nodes.summaryLabel, m.leftCenterX, m.row2Y, m.leftColW, m.sideRow2H, m.fsSideBody, api)
  relayout_label(layoutCache, "countdownLabel", nodes.countdownLabel, m.midCenterX, m.cdY, m.midColW, m.cdH, m.fsHero, api)
  relayout_label(layoutCache, "countdownSubLabel", nodes.countdownSubLabel, m.midCenterX, m.cdSubY, m.midColW, m.cdSubH, m.fsCdSub, api)
  relayout_label(layoutCache, "respawnTimesLabel", nodes.respawnTimesLabel, m.rightCenterX, m.row1Y, m.rightColW, m.sideRow1H, m.fsSideBody, api)

  set_rect(layoutCache, "progressBg", nodes.progressBg, m.innerW * 0.5, m.progY, m.progW, m.progH, api)
  set_rect(layoutCache, "progressBar", nodes.progressBar, 0, 0, m.progW, m.progH, api)

  set_rect(layoutCache, "pauseBanner", nodes.pauseBanner, m.innerW * 0.5, m.pauseY, m.progW, m.pauseH, api)
  set_rect(layoutCache, "pauseInner", nodes.pauseInner, m.progW * 0.5, m.pauseH * 0.5, m.pInW, m.pInH, api)
  set_rect(layoutCache, "pauseLockIcon", nodes.pauseLockIcon, m.lockX, m.pInH * 0.5, m.lockSize, m.lockSize, api)
  relayout_label(layoutCache, "pauseLockLabel", nodes.pauseLockLabel, m.pauseTxtX, m.pInH * 0.5, m.pauseTxtW, math.max(4, m.pInH - 2), m.fsPause, api)
  relayout_color_btn(layoutCache, "cancelPauseHandle", nodes.cancelPauseHandle, m.cancelX, m.pInH * 0.5, m.cancelW, m.cancelH, m.fsPause, api)
end

local function apply_cta_title_layout(layoutCache, keyPrefix, titleNode, cm, hasIcon, api)
  local titleX = hasIcon and cm.titleX or cm.subX
  local titleW = hasIcon and cm.titleW or cm.subW
  relayout_label(layoutCache, keyPrefix .. "_title", titleNode, titleX, cm.titleY, titleW, cm.titleH, cm.titleFs, api)
end

local function apply_cta_inner_layout(layoutCache, keyPrefix, iconNode, titleNode, subNode, cm, api)
  local hasIcon = iconNode and iconNode.Visible ~= false
  set_rect(layoutCache, keyPrefix .. "_icon", iconNode, cm.iconX, cm.iconY, cm.iconSz, cm.iconSz, api)
  apply_cta_title_layout(layoutCache, keyPrefix, titleNode, cm, hasIcon, api)
  relayout_label(layoutCache, keyPrefix .. "_sub", subNode, cm.subX, cm.subY, cm.subW, cm.subH, cm.subFs, api)
end

local function apply_mid_layout(nodes, m, api, layoutCache)
  set_rect(layoutCache, "midSection", nodes.midSection, m.w * 0.5, m.midSec.y, m.innerW, m.midSec.h, api)

  for idx, goodsId in ipairs(SHOP_GOODS_ORDER) do
    local card = nodes.shopCards[goodsId]
    if card then
      local colIdx = (idx - 1) % m.cols
      local rowIdx = math.floor((idx - 1) / m.cols)
      local cX = m.gridPad + colIdx * (m.cellW + m.gridGap) + m.cellW * 0.5
      local cY = m.midSec.h - m.gridPad - rowIdx * (m.cellH + m.gridGap) - m.cellH * 0.5
      local kp = "card_" .. tostring(goodsId)

      set_rect(layoutCache, kp .. "_border", card.border, cX, cY, m.cellW, m.cellH, api)
      set_rect(layoutCache, kp .. "_bg", card.bg, m.cellW * 0.5, m.cellH * 0.5, m.cW, m.cH, api)

      relayout_wood_slot(layoutCache, kp .. "_slot", card.woodSlot, m.slotCenterX, m.slotCenterY, m.slotSz, api)
      relayout_label(layoutCache, kp .. "_name", card.nameLabel, m.infoCenterX, m.nameY, m.infoW, m.nameH, m.fsCardName, api)
      relayout_label(layoutCache, kp .. "_tier", card.tierLabel, m.infoCenterX, m.tierY, m.infoW, m.tierH, m.fsCardTier, api)

      set_rect(layoutCache, kp .. "_totalStrip", card.totalStrip, m.cW * 0.5, m.totalStripY, m.totalStripW, m.totalStripH, api)
      relayout_label(layoutCache, kp .. "_totalLbl", card.totalLabel, m.totalStripW * 0.5, m.stripTopRowY, m.totalLabelW, m.stripRowH, m.fsCardTotal, api)
      relayout_label(layoutCache, kp .. "_preDeathLbl", card.preDeathLabel, m.totalStripW * 0.5, m.stripBotRowY, m.totalLabelW, m.stripRowH, m.fsCardTotal, api)
      relayout_color_btn(layoutCache, kp .. "_buy", card.buyHandle, m.cW * 0.5, m.buyBtnY, m.buyBtnW, m.buyBtnH, m.fsCardBuy, api)
    end
  end

  local lossX = m.gridPad + 3 * (m.cellW + m.gridGap) + m.cellW * 0.5
  local lossY = m.midSec.h - m.gridPad - 1 * (m.cellH + m.gridGap) - m.cellH * 0.5
  set_rect(layoutCache, "lossBorder", nodes.lossBorder, lossX, lossY, m.cellW, m.cellH, api)
  set_rect(layoutCache, "lossCard", nodes.lossCard, m.cellW * 0.5, m.cellH * 0.5, m.cW, m.cH, api)
  relayout_label(layoutCache, "lossTitleLabel", nodes.lossTitleLabel, m.cW * 0.5, m.lossTitleY, m.lossTextW, m.lossTitleH, m.fsLossTitle, api)
  relayout_label(layoutCache, "keepLossLabel", nodes.keepLossLabel, m.cW * 0.5, m.lossBodyY, m.lossTextW, m.lossBodyH, m.fsLossBody, api)
end

local function apply_bottom_layout(nodes, m, api, layoutCache)
  set_rect(layoutCache, "bottomSection", nodes.bottomSection, m.w * 0.5, m.botSec.y, m.innerW, m.botSec.h, api)

  relayout_color_btn(layoutCache, "coinHandle", nodes.coinHandle, m.leftCtaW * 0.5, m.ctaH * 0.5, m.leftCtaW, m.ctaH, nil, api)
  apply_cta_inner_layout(layoutCache, "coinCta", nodes.coinIcon, nodes.coinTitleLabel, nodes.autoRespawnLabel, m.coinCta, api)

  local keepX = m.leftCtaW + m.ctaGap + m.rightCtaW * 0.5
  relayout_color_btn(layoutCache, "keepHandle", nodes.keepHandle, keepX, m.ctaH * 0.5, m.rightCtaW, m.ctaH, nil, api)
  apply_cta_inner_layout(layoutCache, "keepCta", nodes.keepIcon, nodes.keepTitleLabel, nodes.keepDescLabel, m.keepCta, api)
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

  apply_top_layout(nodes, m, api, layoutCache)
  apply_mid_layout(nodes, m, api, layoutCache)
  apply_bottom_layout(nodes, m, api, layoutCache)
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
  local innerW = m.innerW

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

  local topPanel = world:CreateUnit("EUIImage", {
    Parent       = panel,
    Name         = "panel_respawnTopSection",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_TOP_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, w * 0.5, m.topSec.y),
    Size         = UiStyle.ToVector2(api, innerW, m.topSec.h),
    TouchEnabled = false,
    LocalZOrder  = 2,
  })
  self.nodes.topSection = topPanel
  self.nodes.statusBar = topPanel

  self.nodes.titleLabel = UiStyle.CreateLabel(world, {
    parent       = topPanel,
    name         = "label_respawn_title",
    text         = "商城",
    x            = m.leftCenterX,
    y            = m.row1Y,
    w            = m.leftColW,
    h            = m.sideRow1H,
    fontSize     = m.fsSub,
    textColor    = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  self.nodes.summaryLabel = UiStyle.CreateLabel(world, {
    parent       = topPanel,
    name         = "label_respawnSummary",
    text         = string.format("本局战绩：0 击杀 · Lv.%d · %d 把刀", BASE_LEVEL, to_int(Config.BASE_BLADE_COUNT)),
    x            = m.leftCenterX,
    y            = m.row2Y,
    w            = m.leftColW,
    h            = m.sideRow2H,
    fontSize     = m.fsSideBody,
    textColor    = STYLE.RESPAWN_TXT_MUTED_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  self.nodes.countdownLabel = UiStyle.CreateLabel(world, {
    parent       = topPanel,
    name         = "label_respawnCountdown",
    text         = "0s",
    x            = m.midCenterX,
    y            = m.cdY,
    w            = m.midColW,
    h            = m.cdH,
    fontSize     = m.fsHero,
    textColor    = STYLE.RESPAWN_CD_NORMAL_COLOR,
    touchEnabled = false,
  }, api)

  self.nodes.countdownSubLabel = UiStyle.CreateLabel(world, {
    parent       = topPanel,
    name         = "label_respawnCountdownSub",
    text         = "后免费复活",
    x            = m.midCenterX,
    y            = m.cdSubY,
    w            = m.midColW,
    h            = m.cdSubH,
    fontSize     = m.fsCdSub,
    textColor    = STYLE.RESPAWN_TXT_MUTED_COLOR,
    touchEnabled = false,
  }, api)

  self.nodes.respawnTimesLabel = UiStyle.CreateLabel(world, {
    parent       = topPanel,
    name         = "label_respawnTimes",
    text         = "本局已复活 0 次",
    x            = m.rightCenterX,
    y            = m.row1Y,
    w            = m.rightColW,
    h            = m.sideRow1H,
    fontSize     = m.fsSideBody,
    textColor    = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
    hAlign       = hRight,
    touchEnabled = false,
  }, api)

  local progBg = world:CreateUnit("EUIImage", {
    Parent       = topPanel,
    Name         = "img_respawnProgressBg",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_PROGRESS_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, innerW * 0.5, m.progY),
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
    Parent              = topPanel,
    Name                = "panel_pauseLockBanner",
    Image               = STYLE.ASSET_SOLID,
    Color               = UiStyle.ToColor(api, STYLE.RESPAWN_PAUSE_BORDER_COLOR),
    StretchArea         = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position            = UiStyle.ToVector2(api, innerW * 0.5, m.pauseY),
    Size                = UiStyle.ToVector2(api, m.progW, m.pauseH),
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
    Position     = UiStyle.ToVector2(api, m.progW * 0.5, m.pauseH * 0.5),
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

  local midPanel = world:CreateUnit("EUIImage", {
    Parent       = panel,
    Name         = "panel_respawnMidSection",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_MID_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, w * 0.5, m.midSec.y),
    Size         = UiStyle.ToVector2(api, innerW, m.midSec.h),
    TouchEnabled = false,
    LocalZOrder  = 2,
  })
  self.nodes.midSection = midPanel
  self.nodes.rightPanel = midPanel

  for idx, goodsId in ipairs(SHOP_GOODS_ORDER) do
    local meta = SHOP_ITEM_META[goodsId]
    local colIdx = (idx - 1) % m.cols
    local rowIdx = math.floor((idx - 1) / m.cols)
    local cX = m.gridPad + colIdx * (m.cellW + m.gridGap) + m.cellW * 0.5
    local cY = m.midSec.h - m.gridPad - rowIdx * (m.cellH + m.gridGap) - m.cellH * 0.5

    local defaultBorder = meta.isCharm and STYLE.RESPAWN_CHARM_BORDER_COLOR or STYLE.RESPAWN_CARD_BORDER_COLOR
    local defaultBg = meta.isCharm and STYLE.RESPAWN_CHARM_BG_COLOR or STYLE.RESPAWN_CARD_BG_COLOR

    local cardBorder = world:CreateUnit("EUIImage", {
      Parent       = midPanel,
      Name         = "panel_shopCardBorder_" .. goodsId,
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, defaultBorder),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, cX, cY),
      Size         = UiStyle.ToVector2(api, m.cellW, m.cellH),
      TouchEnabled = false,
    })
    local cardBg = world:CreateUnit("EUIImage", {
      Parent       = cardBorder,
      Name         = "panel_shopCard_" .. goodsId,
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, defaultBg),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, m.cellW * 0.5, m.cellH * 0.5),
      Size         = UiStyle.ToVector2(api, m.cW, m.cH),
      TouchEnabled = false,
    })

    local woodSlot = UiStyle.CreateWoodSlot(world, {
      parent       = cardBg,
      name         = "slot_shop_" .. goodsId,
      x            = m.slotCenterX,
      y            = m.slotCenterY,
      size         = m.slotSz,
      iconImage    = meta.icon,
      touchEnabled = false,
    }, api)
    append_conns(self.conns, woodSlot.conns)

    local nameLabel = UiStyle.CreateLabel(world, {
      parent       = cardBg,
      name         = "label_shopName_" .. goodsId,
      text         = meta.title,
      x            = m.infoCenterX,
      y            = m.nameY,
      w            = m.infoW,
      h            = m.nameH,
      fontSize     = m.fsCardName,
      textColor    = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)

    local tierLabel = UiStyle.CreateLabel(world, {
      parent       = cardBg,
      name         = "label_shopTier_" .. goodsId,
      text         = meta.effect or "",
      x            = m.infoCenterX,
      y            = m.tierY,
      w            = m.infoW,
      h            = m.tierH,
      fontSize     = m.fsCardTier,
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
      Position     = UiStyle.ToVector2(api, m.cW * 0.5, m.totalStripY),
      Size         = UiStyle.ToVector2(api, m.totalStripW, m.totalStripH),
      TouchEnabled = false,
    })
    local totalLabel = UiStyle.CreateLabel(world, {
      parent       = totalStrip,
      name         = "label_shopTotal_" .. goodsId,
      text         = "",
      x            = m.totalStripW * 0.5,
      y            = m.stripTopRowY,
      w            = m.totalLabelW,
      h            = m.stripRowH,
      fontSize     = m.fsCardTotal,
      textColor    = STYLE.RESPAWN_TXT_PRIMARY_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)
    local preDeathLabel = UiStyle.CreateLabel(world, {
      parent       = totalStrip,
      name         = "label_shopPreDeath_" .. goodsId,
      text         = "",
      x            = m.totalStripW * 0.5,
      y            = m.stripBotRowY,
      w            = m.totalLabelW,
      h            = m.stripRowH,
      fontSize     = m.fsCardTotal,
      textColor    = STYLE.RESPAWN_TOTAL_TXT_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)

    local buyHandle = UiStyle.CreateColorBtn(world, {
      parent        = cardBg,
      name          = "btn_shop_" .. goodsId,
      labelName     = "label_shopBtn_" .. goodsId,
      x             = m.cW * 0.5,
      y             = m.buyBtnY,
      w             = m.buyBtnW,
      h             = m.buyBtnH,
      color         = STYLE.RESPAWN_BUY_OPEN_BG_COLOR,
      pressColor    = STYLE.RESPAWN_BUY_OPEN_PRESS_COLOR,
      disabledColor = STYLE.RESPAWN_BUY_CAPPED_BG_COLOR,
      text          = "购买",
      textColor     = STYLE.RESPAWN_BUY_OPEN_TXT_COLOR,
      fontSize      = m.fsCardBuy,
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
      woodSlot       = woodSlot,
      nameLabel      = nameLabel,
      tierLabel      = tierLabel,
      totalStrip     = totalStrip,
      totalLabel     = totalLabel,
      preDeathLabel  = preDeathLabel,
      buyBtn         = buyHandle.root,
      buyLabel       = buyHandle.label,
      buyHandle      = buyHandle,
      defaultBorder  = defaultBorder,
      defaultBg      = defaultBg,
    }
    self.cache.shop[goodsId] = {}
  end

  local lossX = m.gridPad + 3 * (m.cellW + m.gridGap) + m.cellW * 0.5
  local lossY = m.midSec.h - m.gridPad - 1 * (m.cellH + m.gridGap) - m.cellH * 0.5
  local lossBorder = world:CreateUnit("EUIImage", {
    Parent       = midPanel,
    Name         = "panel_lossCompareBorder",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_LOSS_BORDER_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, lossX, lossY),
    Size         = UiStyle.ToVector2(api, m.cellW, m.cellH),
    TouchEnabled = false,
  })
  local lossCard = world:CreateUnit("EUIImage", {
    Parent       = lossBorder,
    Name         = "panel_lossCompareCard",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.RESPAWN_LOSS_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, m.cellW * 0.5, m.cellH * 0.5),
    Size         = UiStyle.ToVector2(api, m.cW, m.cH),
    TouchEnabled = false,
  })
  self.nodes.lossBorder = lossBorder
  self.nodes.lossCard = lossCard

  self.nodes.lossTitleLabel = UiStyle.CreateLabel(world, {
    parent       = lossCard,
    name         = "label_lossCompareTitle",
    text         = "免费复活将清零",
    x            = m.cW * 0.5,
    y            = m.lossTitleY,
    w            = m.lossTextW,
    h            = m.lossTitleH,
    fontSize     = m.fsLossTitle,
    textColor    = STYLE.RESPAWN_LOSS_TITLE_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  self.nodes.keepLossLabel = UiStyle.CreateLabel(world, {
    parent       = lossCard,
    name         = "label_keepLossSummary",
    text         = "将清零局内成长与道具",
    x            = m.cW * 0.5,
    y            = m.lossBodyY,
    w            = m.lossTextW,
    h            = m.lossBodyH,
    fontSize     = m.fsLossBody,
    textColor    = STYLE.RESPAWN_LOSS_BODY_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  local botPanel = world:CreateUnit("EUILayout", {
    Parent       = panel,
    Name         = "panel_respawnBottomSection",
    Position     = UiStyle.ToVector2(api, w * 0.5, m.botSec.y),
    Size         = UiStyle.ToVector2(api, innerW, m.botSec.h),
    TouchEnabled = false,
    LocalZOrder  = 2,
  })
  self.nodes.bottomSection = botPanel
  self.nodes.leftPanel = botPanel

  local coinHandle = UiStyle.CreateColorBtn(world, {
    parent        = botPanel,
    name          = "btn_shop_" .. GOODS_ID.COIN_RESPAWN,
    x             = m.leftCtaW * 0.5,
    y             = m.ctaH * 0.5,
    w             = m.leftCtaW,
    h             = m.ctaH,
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
  self.nodes.coinIcon = world:CreateUnit("EUIImage", {
    Parent       = coinBtn,
    Name         = "img_coinGalleryIcon",
    Image        = STYLE.ASSET_GALLERY_COIN,
    Position     = UiStyle.ToVector2(api, cm.iconX, cm.iconY),
    Size         = UiStyle.ToVector2(api, cm.iconSz, cm.iconSz),
    Visible      = false,
    TouchEnabled = false,
  })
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
    parent        = botPanel,
    name          = "btn_shop_" .. GOODS_ID.KEEP_RESPAWN,
    x             = m.leftCtaW + m.ctaGap + m.rightCtaW * 0.5,
    y             = m.ctaH * 0.5,
    w             = m.rightCtaW,
    h             = m.ctaH,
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
  self.nodes.keepIcon = world:CreateUnit("EUIImage", {
    Parent       = keepBtn,
    Name         = "img_keepBeanIcon",
    Image        = STYLE.ASSET_GOLD_BEAN,
    Position     = UiStyle.ToVector2(api, km.iconX, km.iconY),
    Size         = UiStyle.ToVector2(api, km.iconSz, km.iconSz),
    Visible      = false,
    TouchEnabled = false,
  })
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
  if not isDead then
    self._frozenPreDeathStats = nil
    self._frozenPreDeathKey = nil
    preDeathStats = freeze_pre_death_stats(hud, perm, run)
  elseif type(rs.preDeathStats) == "table" then
    self._frozenPreDeathKey = respawnCount
    self._frozenPreDeathStats = freeze_pre_death_stats(rs.preDeathStats, perm, run)
    preDeathStats = self._frozenPreDeathStats
  else
    if self._frozenPreDeathStats == nil or self._frozenPreDeathKey ~= respawnCount then
      self._frozenPreDeathKey = respawnCount
      self._frozenPreDeathStats = freeze_pre_death_stats(hud, perm, run)
    end
    preDeathStats = self._frozenPreDeathStats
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
  local bladeLv = math.max(1, to_int(preDeathStats.bladeLevel or hud.bladeLevel or Config.BASE_LEVEL))
  local bladeCnt = math.max(0, to_int(preDeathStats.bladeCount or hud.bladeCount or Config.BASE_BLADE_COUNT))
  local summaryText = string.format("本局战绩：%d 击杀 · Lv.%d · %d 把刀", killCnt, bladeLv, bladeCnt)
  set_dirty(cache, "summaryText", summaryText, nodes.summaryLabel, "Text")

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
    keepDescText = "满血满刀立即重返战场（本局暂无局内成长可损失）"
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
    local amount = to_int(quote.amount)
    local meta = CURRENCY_META[quote.currency]
    if amount <= 0 or meta == nil then
      return nil
    end
    return { amount = amount, label = meta.label, icon = meta.icon }
  end

  local layoutCache = self._layoutCache
  local metrics = self._metrics
  local function update_respawn_cta(prefix, goodsId, baseTitle, handle, iconNode, titleNode, cm)
    local item = byId[goodsId]
    local disabled = (item and item.disabled == true) or (not isDead)
    set_dirty_disabled(cache, prefix .. "Disabled", disabled, handle)
    local quote = resolve_quote(goodsId)
    local hasQuote = (quote ~= nil)
    local titleText = hasQuote and string.format("%s（%d%s）", baseTitle, quote.amount, quote.label) or baseTitle
    set_dirty(cache, prefix .. "Title", titleText, titleNode, "Text")
    if hasQuote then
      set_dirty(cache, prefix .. "IconImage", quote.icon, iconNode, "Image")
    end
    set_dirty(cache, prefix .. "IconVisible", hasQuote, iconNode, "Visible")
    if cm and layoutCache then
      apply_cta_title_layout(layoutCache, prefix .. "Cta", titleNode, cm, hasQuote, api)
    end
  end

  update_respawn_cta("keep", GOODS_ID.KEEP_RESPAWN, "保级复活", nodes.keepHandle, nodes.keepIcon, nodes.keepTitleLabel, metrics and metrics.keepCta or nil)
  update_respawn_cta("coin", GOODS_ID.COIN_RESPAWN, "立即复活", nodes.coinHandle, nodes.coinIcon, nodes.coinTitleLabel, metrics and metrics.coinCta or nil)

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
      if isCapped then
        capStateKey = "capped"
        buyText = "已购满"
      elseif isDisabled then
        capStateKey = "disabled"
        buyText = "不可购买"
      elseif quote then
        capStateKey = "open"
        buyText = string.format("%d %s购买", quote.amount, quote.label)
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
    end
  end
end

return UiRespawnShopView
