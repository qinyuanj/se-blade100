-- ============================================================================
-- 《百人转刀大比拼》死亡复活与永久成长商城视图（调性 B + 3A 左右分栏 + 必选 2 强引导 A）
-- 说明：
--   1. require 本模块零副作用；同时支持 UiRespawnShopView.new() 实例调用与静态代理调用；
--   2. Init(ctx) 一次性构建全部 EUI 节点并缓存引用，运行期 0 次 FindFirstChild；
--   3. UpdateRespawn(respawnState, hudStats) 内置脏检查，仅在数值/状态变化时写 EUI 属性；
--   4. Destroy() 断开全部信号连接并 RemoveFromParent()，清理缓存表。
-- ============================================================================

local Config = require("common.blade100.config")
local Protocol = require("common.blade100.protocol")
local UiStyle = require("client.blade100.ui_style")
local UiLayout = require("client.blade100.ui_layout")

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
    title   = "永久刀具等级+1",
    permKey = "lv",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_LV],
  },
  [GOODS_ID.PERM_CNT] = {
    title   = "永久刀子数量+1",
    permKey = "cnt",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_CNT],
  },
  [GOODS_ID.PERM_SPD] = {
    title   = "永久刀阵转速+30°",
    permKey = "spd",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_SPD],
  },
  [GOODS_ID.PERM_LEN] = {
    title   = "永久刀身长度+1m",
    permKey = "len",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_LEN],
  },
  [GOODS_ID.PERM_MOVE] = {
    title   = "永久移动速度+15%",
    permKey = "move",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_MOVE],
  },
  [GOODS_ID.PERM_HP] = {
    title   = "永久生命上限+30%",
    permKey = "hp",
    cap     = Config.MAX_PERM_STEPS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.PERM_HP],
  },
  [GOODS_ID.RESPAWN_CHARM] = {
    title   = "减复活道具(-5s)",
    permKey = "charm",
    cap     = Config.MAX_RESPAWN_CHARMS,
    icon    = UiStyle.SHOP_ICON_MAP[GOODS_ID.RESPAWN_CHARM],
  },
}

-- ============================================================================
-- 内部工具函数
-- ============================================================================
local function clamp(val, minVal, maxVal)
  if val < minVal then
    return minVal
  end
  if val > maxVal then
    return maxVal
  end
  return val
end

local function to_int(v)
  return math.floor((tonumber(v) or 0) + 0.5)
end

local function scaled_font(basePx, scale, minPx)
  local v = math.floor(basePx * (scale or 1.0) + 0.5)
  local floorPx = minPx or 11
  if v < floorPx then
    return floorPx
  end
  return v
end

local function bind_conn(conns, signal, fn)
  if signal and signal.Connect then
    local conn = signal:Connect(fn)
    if conn then
      conns[#conns + 1] = conn
    end
    return conn
  end
  return nil
end

local function append_conns(dst, src)
  if not src then
    return
  end
  for i = 1, #src do
    dst[#dst + 1] = src[i]
  end
end

local function disconnect_all(conns)
  if not conns then
    return
  end
  for i = 1, #conns do
    local c = conns[i]
    if c then
      if type(c) == "table" or type(c) == "userdata" then
        if c.Disconnect then
          pcall(c.Disconnect, c)
        elseif c.disconnect then
          pcall(c.disconnect, c)
        end
      end
    end
  end
end

local function resolve_runtime(ctx)
  local g = _G.game
  local world = ctx.world
  if not world and g and g.GetService then
    local ok, w = pcall(g.GetService, g, "World")
    if ok then
      world = w
    end
  end

  local euiManager = ctx.euiManager
  local rootNode = ctx.rootNode
  if (not euiManager or not rootNode) and g and g.GetService then
    local okP, players = pcall(g.GetService, g, "Players")
    local lp = okP and players and players.LocalPlayer or nil
    local pg = lp and lp.PlayerGui or nil
    if pg then
      euiManager = euiManager or pg.EuiManager
      if not rootNode and euiManager and euiManager.GetRootNode then
        local okR, rn = pcall(euiManager.GetRootNode, euiManager)
        if okR then
          rootNode = rn
        end
      end
    end
  end

  local sw, sh = nil, nil
  if euiManager and euiManager.GetDeviceResolution then
    local okRes, res = pcall(euiManager.GetDeviceResolution, euiManager)
    if okRes and res then
      local rx = res.x or res.X
      local ry = res.y or res.Y
      if type(rx) == "number" and type(ry) == "number" and rx > 0 and ry > 0 then
        sw, sh = rx, ry
      end
    end
  end
  if (not sw or not sh) and type(ctx.sw) == "number" and type(ctx.sh) == "number" and ctx.sw > 0 and ctx.sh > 0 then
    sw, sh = ctx.sw, ctx.sh
  end
  if not sw or not sh then
    if g and g.GetService then
      local okC, cs = pcall(g.GetService, g, "CameraService")
      if okC and cs then
        local okV, vs = pcall(function()
          return cs.ViewportSize
        end)
        if okV and vs then
          local vx = vs.x or vs.X
          local vy = vs.y or vs.Y
          if type(vx) == "number" and type(vy) == "number" and vx > 0 and vy > 0 then
            sw, sh = vx, vy
          end
        end
      end
    end
  end
  if not sw or not sh then
    sw, sh = 1280, 720
  end

  local api = UiStyle.ResolveApi(ctx)
  return world, rootNode, euiManager, sw, sh, api
end

local function set_dirty(cache, key, val, node, prop)
  if cache[key] == val then
    return false
  end
  cache[key] = val
  if node then
    node[prop] = val
  end
  return true
end

local function set_dirty_color(cache, key, colorVal, tag, node, prop, api)
  if cache[key] == tag then
    return false
  end
  cache[key] = tag
  if node then
    node[prop] = UiStyle.ToColor(api, colorVal)
  end
  return true
end

-- 从 hudStats 推导当前局内额外加成档位（兼容直接传 runStats 或标准 protocol.hud_stats）
local function derive_run_stats(hudStats, permStats)
  local hud = hudStats or {}
  if type(hud.runStats) == "table" then
    return {
      lv   = math.max(0, to_int(hud.runStats.lv)),
      cnt  = math.max(0, to_int(hud.runStats.cnt)),
      spd  = math.max(0, to_int(hud.runStats.spd)),
      len  = math.max(0, to_int(hud.runStats.len)),
      move = math.max(0, to_int(hud.runStats.move)),
      hp   = math.max(0, to_int(hud.runStats.hp)),
    }
  end

  local perm = permStats or hud.permStats or {}
  local isSlowed = (hud.isSlowed == true) or ((tonumber(hud.slowRemain) or 0) > 0)
  local rawWalk = hud.walkSpeed or Config.BASE_WALK_SPEED
  local effectiveWalk = (isSlowed and rawWalk > 0) and (rawWalk / Config.SLOW_SPEED_MULTIPLIER) or rawWalk
  local totalMoveSteps = math.max(0, math.floor(((effectiveWalk / Config.BASE_WALK_SPEED) - 1.0) / Config.STEP_WALK_SPEED_PCT + 0.5))
  local totalHpSteps = math.max(0, math.floor((((hud.maxHealth or Config.BASE_MAX_HEALTH) / Config.BASE_MAX_HEALTH) - 1.0) / Config.STEP_MAX_HEALTH_PCT + 0.5))

  return {
    lv   = math.max(0, to_int((hud.bladeLevel or Config.BASE_LEVEL) - Config.BASE_LEVEL - (perm.lv or 0))),
    cnt  = math.max(0, to_int((hud.bladeCount or Config.BASE_BLADE_COUNT) - Config.BASE_BLADE_COUNT - (perm.cnt or 0))),
    spd  = math.max(0, math.floor(((hud.bladeSpeedDeg or Config.BASE_BLADE_SPEED_DEG) - Config.BASE_BLADE_SPEED_DEG) / Config.STEP_BLADE_SPEED_DEG + 0.5) - to_int(perm.spd)),
    len  = math.max(0, math.floor(((hud.bladeLength or Config.BASE_BLADE_LENGTH) - Config.BASE_BLADE_LENGTH) / Config.STEP_BLADE_LENGTH + 0.5) - to_int(perm.len)),
    move = math.max(0, totalMoveSteps - to_int(perm.move)),
    hp   = math.max(0, totalHpSteps - to_int(perm.hp)),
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
    local pct = math.min(120, (curInt + runInt) * 15)
    local isSlowed = (hud.isSlowed == true) or ((tonumber(hud.slowRemain) or 0) > 0)
    if hud.walkSpeed and hud.walkSpeed > 0 and not isSlowed then
      pct = math.min(120, math.max(0, math.floor(((hud.walkSpeed / Config.BASE_WALK_SPEED) - 1.0) * 100 + 0.5)))
    end
    return string.format("总计 +%d%% / 上限 +120%%", to_int(pct))
  end
  if permKey == "hp" then
    local pct = math.min(300, (curInt + runInt) * 30)
    if hud.maxHealth and hud.maxHealth > 0 then
      pct = math.min(300, math.max(0, math.floor(((hud.maxHealth / Config.BASE_MAX_HEALTH) - 1.0) * 100 + 0.5)))
    end
    return string.format("总计 +%d%% / 上限 +300%%", to_int(pct))
  end
  return ""
end

-- ============================================================================
-- 实例生命周期：new / Init / UpdateRespawn / Destroy
-- ============================================================================
function UiRespawnShopView.new()
  local self = setmetatable({}, UiRespawnShopView)
  self.ctx = nil
  self.nodes = nil
  self.cache = nil
  self.conns = nil
  self._lastHudStats = nil
  return self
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
  local w = layout.respawn.modalW
  local h = layout.respawn.modalH
  local pad = layout.respawn.pad
  local colGap = layout.respawn.colGap
  local leftW = layout.respawn.leftColW
  local rightW = layout.respawn.rightColW

  local shell = UiStyle.CreateModalShell(world, {
    parent        = rootNode,
    name          = "respawn",
    maskName      = "mask_respawn",
    panelName     = "panel_respawnShop",
    closeBtnName  = "btn_closeRespawn",
    sw            = sw,
    sh            = sh,
    w             = w,
    h             = h,
    pad           = pad,
    zOrder        = 60,
    visible       = false,
    title         = "本局已阵亡 · 复活与永久成长商城",
    titleFontSize = scaled_font(STYLE.FONT_TITLE, scale, 18),
  }, api)
  append_conns(self.conns, shell.conns)
  if shell.btnClose then
    shell.btnClose.Visible = false
    shell.btnClose.TouchEnabled = false
  end

  local panel = shell.panel
  self.nodes.mask = shell.mask
  self.nodes.panel = panel
  self.nodes.titleLabel = shell.titleLabel

  -- 1) 顶部共用状态条（倒计时 + 进度条 + 本局复活次数）
  local statusW = w - 2 * pad
  local statusH = math.floor(54 * scale)
  local statusTopY = h - pad - math.floor(42 * scale)
  local statusCenterY = statusTopY - statusH * 0.5

  local statusBar = world:CreateUnit("EUIImage", {
    Parent       = panel,
    Name         = "panel_respawnStatusBar",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.PARCHMENT_INSET_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, w * 0.5, statusCenterY),
    Size         = UiStyle.ToVector2(api, statusW, statusH),
    TouchEnabled = false,
    LocalZOrder  = 2,
  })
  self.nodes.statusBar = statusBar

  local fsBody = scaled_font(STYLE.FONT_BODY, scale, 13)
  local fsBadge = scaled_font(STYLE.FONT_BADGE, scale, 12)
  local fsMicro = scaled_font(STYLE.FONT_MICRO, scale, 11)
  local fsSub = scaled_font(STYLE.FONT_SUBTITLE, scale, 15)

  local enums = api.Enums
  local hLeft = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Left or nil
  local hRight = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Right or nil

  self.nodes.countdownLabel = UiStyle.CreateLabel(world, {
    parent       = statusBar,
    name         = "label_respawnCountdown",
    text         = "自动复活: 0s",
    x            = statusW * 0.25 + 10 * scale,
    y            = statusH * 0.68,
    w            = statusW * 0.48,
    h            = 24 * scale,
    fontSize     = fsBody,
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  self.nodes.respawnCountLabel = UiStyle.CreateLabel(world, {
    parent       = statusBar,
    name         = "label_respawnCount",
    text         = "本局复活 0 次 · 减复活 0/12",
    x            = statusW * 0.74 - 10 * scale,
    y            = statusH * 0.68,
    w            = statusW * 0.48,
    h            = 24 * scale,
    fontSize     = fsBadge,
    textColor    = STYLE.TXT_MUTED_COLOR,
    hAlign       = hRight,
    touchEnabled = false,
  }, api)

  local progW = statusW - 24 * scale
  local progH = math.max(10, math.floor(14 * scale))
  local progBg = world:CreateUnit("EUIImage", {
    Parent       = statusBar,
    Name         = "img_respawnProgressBg",
    Image        = STYLE.ASSET_PROGRESS_BG,
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, statusW * 0.5, statusH * 0.24),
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

  -- 2) 15s 支付暂停锁横幅（仅 isPaused == true 时显示）
  local pauseH = math.floor(42 * scale)
  local pauseCenterY = statusTopY - statusH - math.floor(6 * scale) - pauseH * 0.5
  local pauseBanner = world:CreateUnit("EUIImage", {
    Parent       = panel,
    Name         = "panel_pauseLockBanner",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.STUN_AMBER_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, w * 0.5, pauseCenterY),
    Size         = UiStyle.ToVector2(api, statusW, pauseH),
    Visible      = false,
    TouchEnabled = false,
    LocalZOrder  = 3,
  })
  self.nodes.pauseBanner = pauseBanner

  local lockSize = math.floor(26 * scale)
  self.nodes.pauseLockIcon = world:CreateUnit("EUIImage", {
    Parent       = pauseBanner,
    Name         = "img_pauseLockIcon",
    Image        = STYLE.ASSET_LOCK,
    Position     = UiStyle.ToVector2(api, 12 * scale + lockSize * 0.5, pauseH * 0.5),
    Size         = UiStyle.ToVector2(api, lockSize, lockSize),
    TouchEnabled = false,
  })

  local cancelW = math.floor(176 * scale)
  local cancelH = math.max(30, math.floor(34 * scale))
  local pauseTxtW = statusW - lockSize - cancelW - 44 * scale
  self.nodes.pauseLockLabel = UiStyle.CreateLabel(world, {
    parent       = pauseBanner,
    name         = "label_pauseLockText",
    text         = "支付暂停锁 0.0s · 自动复活已冻结",
    x            = 18 * scale + lockSize + pauseTxtW * 0.5,
    y            = pauseH * 0.5,
    w            = pauseTxtW,
    h            = pauseH - 6,
    fontSize     = fsBadge,
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  local cancelBtn = world:CreateUnit("EUIButton", {
    Parent             = pauseBanner,
    Name               = "btn_cancelPause",
    NormalImage        = STYLE.ASSET_BTN_BLUE,
    PressImage         = STYLE.ASSET_BTN_BLUE,
    DisableImage       = STYLE.ASSET_BTN_BLUE,
    ButtonNormalColor  = UiStyle.ToColor(api, STYLE.BTN_CTA_BLUE_COLOR),
    ButtonPressColor   = UiStyle.ToColor(api, STYLE.BTN_CTA_BLUE_PRESS),
    ButtonDisableColor = UiStyle.ToColor(api, STYLE.BTN_DISABLED_BG_COLOR),
    StretchArea        = UiStyle.ToVector4(api, STYLE.SA_BTN),
    Position           = UiStyle.ToVector2(api, statusW - cancelW * 0.5 - 10 * scale, pauseH * 0.5),
    Size               = UiStyle.ToVector2(api, cancelW, cancelH),
    ButtonText         = "取消支付恢复",
    ButtonTextColor    = UiStyle.ToColor(api, STYLE.TXT_ON_ACCENT_COLOR),
    ButtonTextFontSize = fsBadge,
    TouchEnabled       = true,
  })
  self.nodes.cancelPauseBtn = cancelBtn
  bind_conn(self.conns, cancelBtn.OnClicked, function()
    if self.ctx and self.ctx.onCancelPause then
      self.ctx.onCancelPause()
    end
  end)

  -- 3) 3A 左右分栏主体区域
  local bodyTopY = pauseCenterY - pauseH * 0.5 - math.floor(8 * scale)
  local bodyH = math.max(180, bodyTopY - pad)
  local bodyCenterY = pad + bodyH * 0.5

  local leftCenterX = pad + leftW * 0.5
  local leftPanel = world:CreateUnit("EUIImage", {
    Parent       = panel,
    Name         = "panel_respawnLeft",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.PARCHMENT_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, leftCenterX, bodyCenterY),
    Size         = UiStyle.ToVector2(api, leftW, bodyH),
    TouchEnabled = false,
  })
  self.nodes.leftPanel = leftPanel

  local rightCenterX = pad + leftW + colGap + rightW * 0.5
  local rightPanel = world:CreateUnit("EUIImage", {
    Parent       = panel,
    Name         = "panel_respawnRight",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.PARCHMENT_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, rightCenterX, bodyCenterY),
    Size         = UiStyle.ToVector2(api, rightW, bodyH),
    TouchEnabled = false,
  })
  self.nodes.rightPanel = rightPanel

  -- ============================================================================
  -- 左栏（强引导 A：置顶大金卡 + 乐园币次卡 + 底部自动复活状态条）
  -- ============================================================================
  local colPad = math.floor(10 * scale)
  local leftInnerW = leftW - 2 * colPad
  local headerLabelH = math.floor(26 * scale)

  UiStyle.CreateLabel(world, {
    parent       = leftPanel,
    name         = "label_respawnLeftTitle",
    text         = "复活方式抉择 · 强引导",
    x            = leftW * 0.5,
    y            = bodyH - colPad - headerLabelH * 0.5,
    w            = leftInnerW,
    h            = headerLabelH,
    fontSize     = fsSub,
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  local availLeftH = bodyH - 2 * colPad - headerLabelH - math.floor(16 * scale)
  local keepCardH = math.floor(availLeftH * 0.48)
  local coinCardH = math.floor(availLeftH * 0.31)
  local autoBarH = math.max(52, availLeftH - keepCardH - coinCardH - math.floor(16 * scale))

  local keepTopY = bodyH - colPad - headerLabelH - math.floor(6 * scale)
  local keepCenterY = keepTopY - keepCardH * 0.5

  -- 金边强调外框（⚠️ approximation: 11017 矩形色块描边）
  local keepBorder = world:CreateUnit("EUIImage", {
    Parent       = leftPanel,
    Name         = "panel_keepRespawnBorder",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.BTN_CTA_GOLD_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, leftW * 0.5, keepCenterY),
    Size         = UiStyle.ToVector2(api, leftInnerW, keepCardH),
    TouchEnabled = false,
  })
  local keepCard = world:CreateUnit("EUIImage", {
    Parent       = keepBorder,
    Name         = "panel_keepRespawnCard",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.ROW_SELF_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, leftInnerW * 0.5, keepCardH * 0.5),
    Size         = UiStyle.ToVector2(api, leftInnerW - 6, keepCardH - 6),
    TouchEnabled = false,
  })
  self.nodes.keepCard = keepCard

  local kcW = leftInnerW - 6
  local kcH = keepCardH - 6
  local iconSz = math.floor(26 * scale)
  world:CreateUnit("EUIImage", {
    Parent       = keepCard,
    Name         = "img_keepBeanIcon",
    Image        = STYLE.ASSET_GOLD_BEAN,
    Position     = UiStyle.ToVector2(api, 12 * scale + iconSz * 0.5, kcH - 18 * scale),
    Size         = UiStyle.ToVector2(api, iconSz, iconSz),
    TouchEnabled = false,
  })

  UiStyle.CreateLabel(world, {
    parent       = keepCard,
    name         = "label_keepCardTitle",
    text         = "金豆保级复活 · 100%保留成长",
    x            = 18 * scale + iconSz + (kcW - 28 * scale - iconSz) * 0.5,
    y            = kcH - 18 * scale,
    w            = kcW - 28 * scale - iconSz,
    h            = 26 * scale,
    fontSize     = fsBody,
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  local keepBtnH = math.max(38, math.floor(48 * scale))
  local lossBoxH = math.max(54, kcH - keepBtnH - 44 * scale)
  self.nodes.keepLossLabel = UiStyle.CreateLabel(world, {
    parent       = keepCard,
    name         = "label_keepLossSummary",
    text         = "若自动复活将清零局内成长与道具\n含 3s 支付竞态快照补恢复保障",
    x            = kcW * 0.5,
    y            = keepBtnH + 10 * scale + lossBoxH * 0.5,
    w            = kcW - 20 * scale,
    h            = lossBoxH,
    fontSize     = fsMicro,
    textColor    = STYLE.REFORGE_CRIMSON_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  local keepBtn = world:CreateUnit("EUIButton", {
    Parent             = keepCard,
    Name               = "btn_shop_" .. GOODS_ID.KEEP_RESPAWN,
    NormalImage        = STYLE.ASSET_BTN_GOLD,
    PressImage         = STYLE.ASSET_BTN_GOLD,
    DisableImage       = STYLE.ASSET_BTN_GOLD,
    ButtonNormalColor  = UiStyle.ToColor(api, STYLE.BTN_CTA_GOLD_COLOR),
    ButtonPressColor   = UiStyle.ToColor(api, STYLE.BTN_CTA_GOLD_PRESS),
    ButtonDisableColor = UiStyle.ToColor(api, STYLE.BTN_DISABLED_BG_COLOR),
    StretchArea        = UiStyle.ToVector4(api, STYLE.SA_BTN),
    Position           = UiStyle.ToVector2(api, kcW * 0.5, keepBtnH * 0.5 + 8 * scale),
    Size               = UiStyle.ToVector2(api, kcW - 20 * scale, keepBtnH),
    ButtonText         = "金豆保级复活（保留全部成长）",
    ButtonTextColor    = UiStyle.ToColor(api, STYLE.TXT_INK_COLOR),
    ButtonTextFontSize = fsBody,
    TouchEnabled       = true,
  })
  self.nodes.keepBtn = keepBtn
  bind_conn(self.conns, keepBtn.OnClicked, function()
    if self.ctx and self.ctx.onBuyShopItem then
      self.ctx.onBuyShopItem(GOODS_ID.KEEP_RESPAWN)
    end
  end)

  -- 次卡：乐园币立即复活
  local coinTopY = keepTopY - keepCardH - math.floor(8 * scale)
  local coinCenterY = coinTopY - coinCardH * 0.5
  local coinBorder = world:CreateUnit("EUIImage", {
    Parent       = leftPanel,
    Name         = "panel_coinRespawnBorder",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.BORDER_WARM_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, leftW * 0.5, coinCenterY),
    Size         = UiStyle.ToVector2(api, leftInnerW, coinCardH),
    TouchEnabled = false,
  })
  local coinCard = world:CreateUnit("EUIImage", {
    Parent       = coinBorder,
    Name         = "panel_coinRespawnCard",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.PARCHMENT_INSET_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, leftInnerW * 0.5, coinCardH * 0.5),
    Size         = UiStyle.ToVector2(api, leftInnerW - 4, coinCardH - 4),
    TouchEnabled = false,
  })
  self.nodes.coinCard = coinCard

  local ccW = leftInnerW - 4
  local ccH = coinCardH - 4
  world:CreateUnit("EUIImage", {
    Parent       = coinCard,
    Name         = "img_coinGalleryIcon",
    Image        = STYLE.ASSET_GALLERY_COIN,
    Position     = UiStyle.ToVector2(api, 12 * scale + iconSz * 0.5, ccH - 18 * scale),
    Size         = UiStyle.ToVector2(api, iconSz, iconSz),
    TouchEnabled = false,
  })

  UiStyle.CreateLabel(world, {
    parent       = coinCard,
    name         = "label_coinCardTitle",
    text         = "乐园币立即复活（跳过等待）",
    x            = 18 * scale + iconSz + (ccW - 28 * scale - iconSz) * 0.5,
    y            = ccH - 18 * scale,
    w            = ccW - 28 * scale - iconSz,
    h            = 24 * scale,
    fontSize     = fsBadge,
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  local coinBtnH = math.max(36, math.floor(44 * scale))
  UiStyle.CreateLabel(world, {
    parent       = coinCard,
    name         = "label_coinCardDesc",
    text         = "立即复活并获 5s 无敌保护；重置局内属性（保留永久属性）",
    x            = ccW * 0.5,
    y            = coinBtnH + 8 * scale + (ccH - coinBtnH - 38 * scale) * 0.5,
    w            = ccW - 20 * scale,
    h            = math.max(24, ccH - coinBtnH - 38 * scale),
    fontSize     = fsMicro,
    textColor    = STYLE.TXT_MUTED_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  local coinBtn = world:CreateUnit("EUIButton", {
    Parent             = coinCard,
    Name               = "btn_shop_" .. GOODS_ID.COIN_RESPAWN,
    NormalImage        = STYLE.ASSET_BTN_BLUE,
    PressImage         = STYLE.ASSET_BTN_BLUE,
    DisableImage       = STYLE.ASSET_BTN_BLUE,
    ButtonNormalColor  = UiStyle.ToColor(api, STYLE.BTN_CTA_BLUE_COLOR),
    ButtonPressColor   = UiStyle.ToColor(api, STYLE.BTN_CTA_BLUE_PRESS),
    ButtonDisableColor = UiStyle.ToColor(api, STYLE.BTN_DISABLED_BG_COLOR),
    StretchArea        = UiStyle.ToVector4(api, STYLE.SA_BTN),
    Position           = UiStyle.ToVector2(api, ccW * 0.5, coinBtnH * 0.5 + 6 * scale),
    Size               = UiStyle.ToVector2(api, ccW - 20 * scale, coinBtnH),
    ButtonText         = "乐园币立即复活",
    ButtonTextColor    = UiStyle.ToColor(api, STYLE.TXT_ON_ACCENT_COLOR),
    ButtonTextFontSize = fsBody,
    TouchEnabled       = true,
  })
  self.nodes.coinBtn = coinBtn
  bind_conn(self.conns, coinBtn.OnClicked, function()
    if self.ctx and self.ctx.onBuyShopItem then
      self.ctx.onBuyShopItem(GOODS_ID.COIN_RESPAWN)
    end
  end)

  -- 底部自动复活状态条
  local autoTopY = coinTopY - coinCardH - math.floor(8 * scale)
  local autoCenterY = math.max(colPad + autoBarH * 0.5, autoTopY - autoBarH * 0.5)
  local autoBar = world:CreateUnit("EUIImage", {
    Parent       = leftPanel,
    Name         = "panel_autoRespawnBar",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.PARCHMENT_INSET_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, leftW * 0.5, autoCenterY),
    Size         = UiStyle.ToVector2(api, leftInnerW, autoBarH),
    TouchEnabled = false,
  })
  self.nodes.autoBar = autoBar
  self.nodes.autoRespawnLabel = UiStyle.CreateLabel(world, {
    parent       = autoBar,
    name         = "label_autoRespawnStatus",
    text         = "自动复活等待 0s（到期免费复活，局内属性清零）",
    x            = leftInnerW * 0.5,
    y            = autoBarH * 0.5,
    w            = leftInnerW - 16 * scale,
    h            = autoBarH - 8,
    fontSize     = fsMicro,
    textColor    = STYLE.TXT_MUTED_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  -- ============================================================================
  -- 右栏（永久成长商城：6 项永久属性 + 减复活道具共 7 张实木商品卡）
  -- ============================================================================
  local rightInnerW = rightW - 2 * colPad
  UiStyle.CreateLabel(world, {
    parent       = rightPanel,
    name         = "label_respawnRightTitle",
    text         = "永久强化商店（金豆购买 · 跨局永久保留）",
    x            = rightW * 0.5,
    y            = bodyH - colPad - headerLabelH * 0.5,
    w            = rightInnerW,
    h            = headerLabelH,
    fontSize     = fsSub,
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)

  local gridGap = math.floor(8 * scale)
  local gridTopY = bodyH - colPad - headerLabelH - math.floor(6 * scale)
  local gridH = math.max(120, gridTopY - colPad)
  local rowCount = 4
  local cardH = math.floor((gridH - (rowCount - 1) * gridGap) / rowCount)
  local halfCardW = math.floor((rightInnerW - gridGap) * 0.5)

  for idx, goodsId in ipairs(SHOP_GOODS_ORDER) do
    local meta = SHOP_ITEM_META[goodsId]
    local isFullRow = (idx == 7)
    local rowIdx = math.floor((idx - 1) / 2)
    local colIdx = (idx - 1) % 2
    local cW = isFullRow and rightInnerW or halfCardW
    local cX = isFullRow and (rightW * 0.5) or (colPad + colIdx * (halfCardW + gridGap) + halfCardW * 0.5)
    local cY = gridTopY - rowIdx * (cardH + gridGap) - cardH * 0.5

    local cardBorder = world:CreateUnit("EUIImage", {
      Parent       = rightPanel,
      Name         = "panel_shopCardBorder_" .. goodsId,
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, STYLE.BORDER_WARM_COLOR),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, cX, cY),
      Size         = UiStyle.ToVector2(api, cW, cardH),
      TouchEnabled = false,
    })
    local cardBg = world:CreateUnit("EUIImage", {
      Parent       = cardBorder,
      Name         = "panel_shopCard_" .. goodsId,
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, STYLE.PARCHMENT_INSET_COLOR),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, cW * 0.5, cardH * 0.5),
      Size         = UiStyle.ToVector2(api, cW - 4, cardH - 4),
      TouchEnabled = false,
    })

    local innerW = cW - 4
    local innerH = cardH - 4
    local slotSz = math.min(math.floor(56 * scale), innerH - 12)
    local woodSlot = UiStyle.CreateWoodSlot(world, {
      parent       = cardBg,
      name         = "slot_shop_" .. goodsId,
      x            = 8 * scale + slotSz * 0.5,
      y            = innerH * 0.5,
      size         = slotSz,
      iconImage    = meta.icon,
      touchEnabled = false,
    }, api)
    append_conns(self.conns, woodSlot.conns)

    local buyBtnW = math.floor(82 * scale)
    local buyBtnH = math.min(math.floor(42 * scale), innerH - 12)
    local infoX = 14 * scale + slotSz
    local infoW = math.max(60, innerW - infoX - buyBtnW - 12 * scale)
    local infoCenterX = infoX + infoW * 0.5

    local nameLabel = UiStyle.CreateLabel(world, {
      parent       = cardBg,
      name         = "label_shopName_" .. goodsId,
      text         = meta.title,
      x            = infoCenterX,
      y            = innerH * 0.75,
      w            = infoW,
      h            = 22 * scale,
      fontSize     = fsBadge,
      textColor    = STYLE.TXT_INK_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)

    local tierLabel = UiStyle.CreateLabel(world, {
      parent       = cardBg,
      name         = "label_shopTier_" .. goodsId,
      text         = string.format("永久 0/%d", to_int(meta.cap)),
      x            = infoCenterX,
      y            = innerH * 0.48,
      w            = infoW,
      h            = 18 * scale,
      fontSize     = fsMicro,
      textColor    = STYLE.TXT_MUTED_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)

    local totalLabel = UiStyle.CreateLabel(world, {
      parent       = cardBg,
      name         = "label_shopTotal_" .. goodsId,
      text         = "",
      x            = infoCenterX,
      y            = innerH * 0.22,
      w            = infoW,
      h            = 18 * scale,
      fontSize     = fsMicro,
      textColor    = STYLE.CAP_BADGE_COLOR,
      hAlign       = hLeft,
      touchEnabled = false,
    }, api)

    local buyBtnX = innerW - buyBtnW * 0.5 - 8 * scale
    local buyBtn = world:CreateUnit("EUIButton", {
      Parent             = cardBg,
      Name               = "btn_shop_" .. goodsId,
      NormalImage        = STYLE.ASSET_BTN_GOLD,
      PressImage         = STYLE.ASSET_BTN_GOLD,
      DisableImage       = STYLE.ASSET_BTN_GOLD,
      ButtonNormalColor  = UiStyle.ToColor(api, STYLE.BTN_CTA_GOLD_COLOR),
      ButtonPressColor   = UiStyle.ToColor(api, STYLE.BTN_CTA_GOLD_PRESS),
      ButtonDisableColor = UiStyle.ToColor(api, STYLE.BTN_DISABLED_BG_COLOR),
      StretchArea        = UiStyle.ToVector4(api, STYLE.SA_BTN),
      Position           = UiStyle.ToVector2(api, buyBtnX, innerH * 0.5),
      Size               = UiStyle.ToVector2(api, buyBtnW, buyBtnH),
      ButtonText         = "购买",
      ButtonTextColor    = UiStyle.ToColor(api, STYLE.TXT_INK_COLOR),
      ButtonTextFontSize = fsMicro,
      TouchEnabled       = true,
    })

    local lockBadgeSz = math.floor(18 * scale)
    local cappedBadge = world:CreateUnit("EUIImage", {
      Parent       = cardBg,
      Name         = "img_shopCapped_" .. goodsId,
      Image        = STYLE.ASSET_LOCK,
      Position     = UiStyle.ToVector2(api, buyBtnX - buyBtnW * 0.5 + lockBadgeSz * 0.4, innerH * 0.5 + buyBtnH * 0.4),
      Size         = UiStyle.ToVector2(api, lockBadgeSz, lockBadgeSz),
      Visible      = false,
      TouchEnabled = false,
      LocalZOrder  = 4,
    })

    bind_conn(self.conns, buyBtn.OnClicked, function()
      if self.ctx and self.ctx.onBuyShopItem then
        self.ctx.onBuyShopItem(goodsId)
      end
    end)

    self.nodes.shopCards[goodsId] = {
      bg          = cardBg,
      nameLabel   = nameLabel,
      tierLabel   = tierLabel,
      totalLabel  = totalLabel,
      buyBtn      = buyBtn,
      cappedBadge = cappedBadge,
    }
    self.cache.shop[goodsId] = {}
  end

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

  -- 1) 顶部共用状态条脏检查刷新
  local cdText = string.format("自动复活: %ds", displaySec)
  if total > 0 then
    cdText = string.format("自动复活: %ds / %ds", displaySec, to_int(math.ceil(total)))
  end
  set_dirty(cache, "cdText", cdText, nodes.countdownLabel, "Text")

  local pct = (total > 0) and clamp((remain / total) * 100, 0, 100) or 0
  local roundedPct = math.floor(pct * 2 + 0.5) * 0.5
  set_dirty(cache, "progressPct", roundedPct, nodes.progressBar, "Percent")
  set_dirty_color(
    cache,
    "progressColor",
    isPaused and STYLE.REFORGE_CRIMSON_COLOR or STYLE.HP_FILL_COLOR,
    isPaused and "paused" or "normal",
    nodes.progressBar,
    "Color",
    api
  )

  local countText = string.format("本局复活 %d 次 · 减复活 %d/%d (-%ds)", respawnCount, charms, to_int(Config.MAX_RESPAWN_CHARMS), charms * 5)
  set_dirty(cache, "countText", countText, nodes.respawnCountLabel, "Text")

  -- 2) 15s 支付暂停锁横幅与取消按钮
  set_dirty(cache, "isPaused", isPaused, nodes.pauseBanner, "Visible")
  if isPaused then
    local pauseText = string.format("支付暂停锁 %.1fs · 自动复活已冻结 (%ds)", pauseRemain, displaySec)
    set_dirty(cache, "pauseText", pauseText, nodes.pauseLockLabel, "Text")
    set_dirty(cache, "cancelDisabled", false, nodes.cancelPauseBtn, "Disabled")
  end

  -- 3) 左栏强引导金卡：动态对比清零的局内属性与持有道具
  local perm = rs.permStats or hud.permStats or {}
  local run = derive_run_stats(hud, perm)
  local heldKey = hud.heldItem or ""
  local heldMeta = (heldKey ~= "") and UiStyle.HELD_ITEM_META[heldKey] or nil
  local heldPart = heldMeta and (" + 持有道具【" .. heldMeta.label .. "】") or ""
  local lossSummary = string.format(
    "若自动复活将清零局内：等级+%d / 刀数+%d / 转速+%d / 刀长+%d / 移速+%d / 血量+%d%s\n含 3s 支付竞态快照补恢复保障 · 满血满刀复活",
    run.lv, run.cnt, run.spd, run.len, run.move, run.hp, heldPart
  )
  set_dirty(cache, "lossSummary", lossSummary, nodes.keepLossLabel, "Text")

  local autoText = string.format(
    "自动复活倒计时 %ds（基础8s + 2s×%d次 - 减复活%d×5s，下限1s；到期清零局内属性）",
    displaySec, respawnCount, charms
  )
  set_dirty(cache, "autoText", autoText, nodes.autoRespawnLabel, "Text")

  -- 4) 商城条目（7 张右栏永久卡 + 2 张左栏付费复活卡）
  local items = rs.shopItems or Protocol.build_shop_items(perm, charms, isDead)
  local byId = {}
  for _, item in ipairs(items) do
    if item and item.goodsId then
      byId[item.goodsId] = item
    end
  end

  local keepItem = byId[GOODS_ID.KEEP_RESPAWN]
  local keepDisabled = (keepItem and keepItem.disabled == true) or (not isDead)
  set_dirty(cache, "keepDisabled", keepDisabled, nodes.keepBtn, "Disabled")

  local coinItem = byId[GOODS_ID.COIN_RESPAWN]
  local coinDisabled = (coinItem and coinItem.disabled == true) or (not isDead)
  set_dirty(cache, "coinDisabled", coinDisabled, nodes.coinBtn, "Disabled")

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

      set_dirty(cCache, "disabled", isDisabled, card.buyBtn, "Disabled")
      set_dirty(cCache, "btnText", (isCapped or isDisabled) and "已满档" or "购买", card.buyBtn, "ButtonText")
      set_dirty(cCache, "cappedVisible", isCapped or isDisabled, card.cappedBadge, "Visible")
      set_dirty_color(
        cCache,
        "cardBg",
        (isCapped or isDisabled) and STYLE.SLOT_RECESS_COLOR or STYLE.PARCHMENT_INSET_COLOR,
        (isCapped or isDisabled) and "capped" or "open",
        card.bg,
        "Color",
        api
      )
    end
  end
end

-- ============================================================================
-- 静态代理支持（同时兼容 UiRespawnShopView.Init(ctx) / :Init(ctx) 与实例调用）
-- ============================================================================
local defaultInstance = nil

local function get_default_instance()
  if not defaultInstance then
    defaultInstance = UiRespawnShopView.new()
  end
  return defaultInstance
end

local origInit = UiRespawnShopView.Init
function UiRespawnShopView.Init(arg1, arg2)
  if arg1 == UiRespawnShopView then
    return origInit(get_default_instance(), arg2)
  elseif getmetatable(arg1) == UiRespawnShopView then
    return origInit(arg1, arg2)
  end
  return origInit(get_default_instance(), arg1)
end

local origDestroy = UiRespawnShopView.Destroy
function UiRespawnShopView.Destroy(arg1)
  if arg1 == UiRespawnShopView or arg1 == nil then
    if defaultInstance then
      origDestroy(defaultInstance)
      defaultInstance = nil
    end
    return
  end
  if getmetatable(arg1) == UiRespawnShopView then
    return origDestroy(arg1)
  end
  if defaultInstance then
    origDestroy(defaultInstance)
    defaultInstance = nil
  end
end

local origUpdate = UiRespawnShopView.UpdateRespawn
function UiRespawnShopView.UpdateRespawn(arg1, arg2, arg3)
  if arg1 == UiRespawnShopView then
    return origUpdate(get_default_instance(), arg2, arg3)
  elseif getmetatable(arg1) == UiRespawnShopView then
    return origUpdate(arg1, arg2, arg3)
  end
  return origUpdate(get_default_instance(), arg1, arg2)
end

return UiRespawnShopView
