-- ============================================================================
-- 《百人转刀大比拼》Studio-only 权威 GM 调试抽屉视图（调性 B + 停靠 C）
-- 约束：
--   1. require 本模块零副作用；严格守卫 ctx.isStudio == true，非 Studio 零创建节点；
--   2. btn_gmToggle 与 panel_gmDrawer 直接挂载于 ctx.rootNode，LocalZOrder = 70（高于 mask_respawn = 60）；
--   3. 全部布局坐标来自 UiLayout.Compute(sw, sh).gm，全部视觉令牌来自 UiStyle.STYLE；
--   4. 严格遵守 EggyUI 白名单（EUIImage / EUILayout / EUITextLabel / EUIListView），禁用 EUILabel。
-- ============================================================================

local UiStyle  = require("client.blade100.ui_style")
local UiLayout = require("client.blade100.ui_layout")
local Config   = require("common.blade100.config")

local STYLE = UiStyle.STYLE

local BATCH_MIN = Config.GM_BATCH_MIN
local BATCH_MAX = Config.GM_BATCH_MAX
local BATCH_STEP = Config.GM_BATCH_STEP
local BATCH_PRESET_ORDER = Config.GM_BATCH_PRESET_ORDER
local BATCH_PRESET_LABELS = Config.GM_BATCH_PRESET_LABELS
local BATCH_COUNT_SHORTCUTS = { 10, 30, 50, 100 }
local AI_TARGET_SHORTCUTS = { 0, 15, 30, 60, 100 }

local UiGmPanel = {}
UiGmPanel.__index = UiGmPanel

local GM_ZORDER = 70

local TAB_LABELS = {
  self  = "自身",
  items = "道具",
  range = "靶场",
}

local VALID_TABS = {
  self  = true,
  items = true,
  range = true,
}

local FALLBACK_TAB_ORDER = { "self", "items", "range" }

local FALLBACK_PANEL_ITEMS = {
  { tab = "self",  id = "upgrade_lv",       label = "刀具Lv+1",   action = "upgrade_stat",     args = { stat = "lv" },         tone = "primary" },
  { tab = "self",  id = "upgrade_cnt",      label = "刀数+1",     action = "upgrade_stat",     args = { stat = "cnt" },        tone = "primary" },
  { tab = "self",  id = "upgrade_spd",      label = "转速+30°",   action = "upgrade_stat",     args = { stat = "spd" },        tone = "primary" },
  { tab = "self",  id = "upgrade_len",      label = "刀长+1m",    action = "upgrade_stat",     args = { stat = "len" },        tone = "primary" },
  { tab = "self",  id = "upgrade_move",     label = "移速+15%",   action = "upgrade_stat",     args = { stat = "move" },       tone = "primary" },
  { tab = "self",  id = "upgrade_hp",       label = "生命+30%",   action = "upgrade_stat",     args = { stat = "hp" },         tone = "primary" },
  { tab = "self",  id = "max_all_stats",    label = "一键满配",   action = "max_all_stats",    args = {},                    tone = "gold"    },
  { tab = "self",  id = "reset_stats",      label = "重设属性",   action = "reset_stats",      args = {},                    tone = "neutral" },
  { tab = "self",  id = "apply_shield",     label = "无敌+10s",   action = "apply_shield",     args = {},                    tone = "gold"    },
  { tab = "self",  id = "clear_shield",     label = "解除无敌",   action = "clear_shield",     args = {},                    tone = "neutral" },
  { tab = "self",  id = "apply_stun",       label = "眩晕3s",     action = "apply_stun",       args = {},                    tone = "warn"    },
  { tab = "self",  id = "apply_slow",       label = "减速10s",    action = "apply_slow",       args = {},                    tone = "blue"    },
  { tab = "self",  id = "clear_controls",   label = "清除控制",   action = "clear_controls",   args = {},                    tone = "neutral" },
  { tab = "self",  id = "break_one_blade",  label = "碎1把刀",    action = "break_one_blade",  args = {},                    tone = "warn"    },
  { tab = "self",  id = "break_all_blades", label = "全碎(重铸)", action = "break_all_blades", args = {},                    tone = "danger"  },
  { tab = "self",  id = "refill_blades",    label = "回满刀耐久", action = "refill_blades",    args = {},                    tone = "primary" },
  { tab = "self",  id = "damage_self_half", label = "扣血50%",    action = "damage_self_half", args = {},                    tone = "warn"    },
  { tab = "self",  id = "kill_self",        label = "自杀(测复活)", action = "kill_self",      args = {},                    tone = "danger"  },
  { tab = "self",  id = "add_kill",         label = "击杀+1",     action = "add_kill",         args = {},                    tone = "gold"    },

  { tab = "items", id = "give_snowball",    label = "冰雪球",     action = "give_held_item",   args = { itemId = "Snowball" },  tone = "blue"    },
  { tab = "items", id = "give_flashbang",   label = "震撼弹",     action = "give_held_item",   args = { itemId = "Flashbang" }, tone = "gold"    },
  { tab = "items", id = "give_teleport",    label = "传送符",     action = "give_held_item",   args = { itemId = "Teleport" },  tone = "primary" },
  { tab = "items", id = "give_potion",      label = "恢复药",     action = "give_held_item",   args = { itemId = "Potion" },    tone = "primary" },
  { tab = "items", id = "clear_held_item",  label = "清空道具",   action = "give_held_item",   args = { itemId = "" },          tone = "neutral" },
  { tab = "items", id = "spawn_ice_normal", label = "刷普通冰",   action = "spawn_ice",        args = { kind = "normal" },      tone = "blue"    },
  { tab = "items", id = "spawn_ice_rare",   label = "刷稀有冰",   action = "spawn_ice",        args = { kind = "rare" },        tone = "gold"    },
  { tab = "items", id = "spawn_soul_orb",   label = "刷灵魂球",   action = "spawn_soul_orb",   args = {},                    tone = "gold"    },
  { tab = "items", id = "clear_spawned",    label = "清生成物",   action = "clear_spawned",    args = {},                    tone = "neutral" },

  { tab = "range", id = "spawn_dummy_zero",   label = "木桩(0刀)", action = "spawn_dummy",  args = { preset = "zero_blade" }, tone = "neutral" },
  { tab = "range", id = "spawn_dummy_normal", label = "普通假人",  action = "spawn_dummy",  args = { preset = "normal" },     tone = "primary" },
  { tab = "range", id = "spawn_dummy_maxed",  label = "满配假人",  action = "spawn_dummy",  args = { preset = "maxed" },      tone = "danger"  },
  { tab = "range", id = "clear_dummies",      label = "清除假人",  action = "clear_dummies",args = {},                        tone = "danger"  },
  { tab = "range", id = "dummy_shield",       label = "假人无敌",  action = "dummy_action", args = { op = "shield" },         tone = "gold"    },
  { tab = "range", id = "dummy_stun",         label = "假人眩晕",  action = "dummy_action", args = { op = "stun" },           tone = "warn"    },
  { tab = "range", id = "dummy_slow",         label = "假人减速",  action = "dummy_action", args = { op = "slow" },           tone = "blue"    },
  { tab = "range", id = "dummy_break_all",    label = "假人全碎",  action = "dummy_action", args = { op = "break_all" },      tone = "warn"    },
  { tab = "range", id = "dummy_refill",       label = "假人回满",  action = "dummy_action", args = { op = "refill" },         tone = "primary" },
  { tab = "range", id = "dummy_pull",         label = "拉至面前",  action = "dummy_action", args = { op = "pull" },           tone = "neutral" },
  { tab = "range", id = "dummy_patrol",       label = "巡逻/定身", action = "dummy_action", args = { op = "toggle_patrol" },  tone = "blue"    },
  { tab = "range", id = "dummy_leader",       label = "设为榜首",  action = "dummy_action", args = { op = "make_leader" },    tone = "danger"  },
  { tab = "range", id = "ai_enable",          label = "开启AI填房", action = "ai_set_enabled", args = { enabled = "on" },     tone = "primary" },
  { tab = "range", id = "ai_disable",         label = "暂停AI填房", action = "ai_set_enabled", args = { enabled = "off" },    tone = "neutral" },
  { tab = "range", id = "ai_clear_bots",      label = "清空AI Bot", action = "ai_clear_bots",  args = {},                     tone = "danger"  },
  { tab = "range", id = "ai_dummy_brain",     label = "假人AI切换", action = "ai_toggle_dummy_brain", args = { enabled = "toggle" }, tone = "blue" },
}

local TONE_COLORS = {
  primary = { normal = STYLE.PARCHMENT_INSET_COLOR, press = STYLE.WOOD_BEVEL_COLOR,   text = STYLE.TXT_INK_COLOR },
  gold    = { normal = STYLE.BTN_CTA_GOLD_COLOR,    press = STYLE.BTN_CTA_GOLD_PRESS, text = STYLE.TXT_INK_COLOR },
  blue    = { normal = STYLE.BTN_CTA_BLUE_COLOR,    press = STYLE.BTN_CTA_BLUE_PRESS, text = STYLE.TXT_ON_ACCENT_COLOR },
  warn    = { normal = STYLE.STUN_AMBER_COLOR,      press = STYLE.BTN_CTA_GOLD_PRESS, text = STYLE.TXT_INK_COLOR },
  danger  = { normal = STYLE.REFORGE_CRIMSON_COLOR, press = STYLE.BORDER_WARM_COLOR,  text = STYLE.TXT_ON_ACCENT_COLOR },
  neutral = { normal = STYLE.TAB_BG_DEEP_COLOR,     press = STYLE.WOOD_OUTER_COLOR,   text = STYLE.TXT_INK_COLOR },
}

local ACK_REASON_LABELS = {
  not_studio          = "仅 Studio 可用",
  invalid_sender      = "发送者无效",
  missing_player      = "玩家未就绪",
  unknown_action      = "未知指令",
  invalid_payload     = "载荷无效",
  invalid_arg         = "参数无效",
  player_dead         = "死亡态不可用",
  dummy_limit_reached = "假人已满(" .. tostring(Config.GM_MAX_DUMMIES) .. ")",
  quota_exceeded      = "生成物已达上限",
  no_dummy            = "场上无在场假人",
  ai_unavailable      = "AI 管理器未就绪",
}

local function resolve_gm_protocol()
  local ok, mod = pcall(require, "common.blade100.gm_protocol")
  if ok and type(mod) == "table" and type(mod.PANEL_ITEMS) == "table" then
    return mod
  end
  return {
    TAB_ORDER   = FALLBACK_TAB_ORDER,
    PANEL_ITEMS = FALLBACK_PANEL_ITEMS,
  }
end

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
    local ok, res = pcall(em.GetDeviceResolution, em)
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

local function scaled_font(basePx, scale, minPx)
  local s = scale or 1.0
  local effBase = math.max(STYLE.FONT_MICRO or 20, basePx or STYLE.FONT_BODY or 26)
  local v = math.floor(effBase * s + 0.5)
  local floorPx = math.max(minPx or 12, math.floor((STYLE.FONT_MICRO or 20) * s + 0.5))
  if v < floorPx then
    return floorPx
  end
  return v
end

local function append_conns(dst, src)
  if not src then
    return
  end
  for i = 1, #src do
    dst[#dst + 1] = src[i]
  end
end

local function is_object_like(v)
  local t = type(v)
  return t == "table" or (t ~= "nil" and t ~= "boolean" and t ~= "number" and t ~= "string" and t ~= "function" and t ~= "thread")
end

local function disconnect_all(conns)
  if not conns then
    return
  end
  for i = #conns, 1, -1 do
    local c = conns[i]
    conns[i] = nil
    if c and is_object_like(c) then
      local okGet, discFn = pcall(function()
        return c.Disconnect or c.disconnect
      end)
      if okGet and discFn then
        pcall(discFn, c)
      end
    end
  end
end

local function build_command_payload(item)
  local payload = { action = item.action }
  if type(item.args) == "table" then
    for k, v in pairs(item.args) do
      payload[k] = v
    end
  end
  return payload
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

local function dispatch_command(self, payload)
  if not self.ctx or type(self.ctx.onCommand) ~= "function" then
    return false
  end
  local ok, res = pcall(self.ctx.onCommand, payload)
  return ok and res ~= false
end

local function clamp_batch_count(value)
  local v = math.floor(tonumber(value) or 10)
  if v < BATCH_MIN then
    return BATCH_MIN
  end
  if v > BATCH_MAX then
    return BATCH_MAX
  end
  return v
end

local function refresh_batch_count_label(self)
  if not self.nodes then
    return
  end
  local txt = tostring(self._batchCount)
  if self.cache.batchCount == txt then
    return
  end
  self.cache.batchCount = txt
  local node = self.nodes.label_gmBatchCount
  if node then
    node.Text = txt
  end
end

local function refresh_batch_preset_buttons(self)
  if not self.nodes then
    return
  end
  local btns = self.nodes.batchPresetBtns
  if not btns then
    return
  end
  for _, key in ipairs(BATCH_PRESET_ORDER) do
    local handle = btns[key]
    if handle then
      local active = (key == self._batchPreset)
      handle.setColor(
        active and STYLE.BTN_CTA_GOLD_COLOR or STYLE.PARCHMENT_INSET_COLOR,
        active and STYLE.BTN_CTA_GOLD_PRESS or STYLE.WOOD_BEVEL_COLOR
      )
      if handle.label then
        handle.label.TextColor = UiStyle.ToColor(
          self.api,
          active and STYLE.TXT_INK_COLOR or STYLE.TXT_MUTED_COLOR
        )
      end
    end
  end
end

---创建批量撒点行内的按钮：统一触控开关与连接收集，仅暴露差异字段
local function create_batch_btn(self, world, parent, api, spec)
  local handle = UiStyle.CreateColorBtn(world, {
    parent       = parent,
    name         = spec.name,
    labelName    = spec.labelName,
    x            = spec.x,
    y            = spec.y,
    w            = spec.w,
    h            = spec.h,
    color        = spec.color,
    pressColor   = spec.pressColor,
    text         = spec.text,
    textColor    = STYLE.TXT_INK_COLOR,
    fontSize     = spec.fontSize,
    touchEnabled = true,
    swallowTouch = true,
    onClick      = spec.onClick,
  }, api)
  append_conns(self.conns, handle.conns)
  return handle
end

---在靶场列表首部插入批量撒点控制行：预设四选一 + 步进/生成 + 常用档位
local function build_batch_rows(self, world, parent, rowW, btnH, rowH, colGap, api, fsMicro)
  local nodes = self.nodes

  -- 行 1：预设四选一
  local presetRow = world:CreateUnit("EUILayout", {
    Parent       = parent,
    Name         = "row_gm_batchPresets",
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, rowW, rowH),
    TouchEnabled = false,
  })
  nodes.rows[#nodes.rows + 1] = presetRow
  nodes.batchPresetBtns = {}

  local presetCount = math.max(1, #BATCH_PRESET_ORDER)
  local presetGap = math.max(3, colGap)
  local presetW = math.max(20, math.floor((rowW - presetGap * (presetCount - 1)) / presetCount))
  for idx, key in ipairs(BATCH_PRESET_ORDER) do
    local px = presetW * (idx - 0.5) + presetGap * (idx - 1)
    local handle = create_batch_btn(self, world, presetRow, api, {
      name      = "btn_gmBatchPreset_" .. tostring(key),
      labelName = "label_gmBatchPreset_" .. tostring(key),
      x         = px,
      y         = rowH * 0.5,
      w         = presetW,
      h         = btnH,
      color     = STYLE.PARCHMENT_INSET_COLOR,
      pressColor = STYLE.WOOD_BEVEL_COLOR,
      text      = BATCH_PRESET_LABELS[key] or tostring(key),
      fontSize  = fsMicro,
      onClick   = function()
        self._batchPreset = key
        refresh_batch_preset_buttons(self)
      end,
    })
    nodes.batchPresetBtns[key] = handle
    nodes["btn_gmBatchPreset_" .. tostring(key)] = handle.root
  end

  -- 行 2：[-5] [数量] [+5] [批量铺]
  local stepRow = world:CreateUnit("EUILayout", {
    Parent       = parent,
    Name         = "row_gm_batchStep",
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, rowW, rowH),
    TouchEnabled = false,
  })
  nodes.rows[#nodes.rows + 1] = stepRow

  local gapW = math.max(3, colGap)
  local minusW = math.max(28, math.floor(rowW * 0.16))
  local countW = math.max(40, math.floor(rowW * 0.22))
  local plusW = minusW
  local spawnW = math.max(40, rowW - minusW - countW - plusW - gapW * 3)
  local xMinus = minusW * 0.5
  local xCount = minusW + gapW + countW * 0.5
  local xPlus = minusW + gapW + countW + gapW + plusW * 0.5
  local xSpawn = minusW + gapW + countW + gapW + plusW + gapW + spawnW * 0.5

  local minusBtn = create_batch_btn(self, world, stepRow, api, {
    name      = "btn_gmBatchMinus",
    labelName = "label_gmBatchMinus",
    x         = xMinus,
    y         = rowH * 0.5,
    w         = minusW,
    h         = btnH,
    color     = STYLE.TAB_BG_DEEP_COLOR,
    pressColor = STYLE.WOOD_OUTER_COLOR,
    text      = "-" .. tostring(BATCH_STEP),
    fontSize  = fsMicro,
    onClick   = function()
      self._batchCount = clamp_batch_count(self._batchCount - BATCH_STEP)
      refresh_batch_count_label(self)
    end,
  })
  nodes.btn_gmBatchMinus = minusBtn.root

  local countLabel = UiStyle.CreateLabel(world, {
    parent       = stepRow,
    name         = "label_gmBatchCount",
    text         = tostring(self._batchCount),
    x            = xCount,
    y            = rowH * 0.5,
    w            = countW,
    h            = btnH,
    fontSize     = fsMicro,
    textColor    = STYLE.TXT_INK_COLOR,
    touchEnabled = false,
  }, api)
  nodes.label_gmBatchCount = countLabel

  local plusBtn = create_batch_btn(self, world, stepRow, api, {
    name      = "btn_gmBatchPlus",
    labelName = "label_gmBatchPlus",
    x         = xPlus,
    y         = rowH * 0.5,
    w         = plusW,
    h         = btnH,
    color     = STYLE.TAB_BG_DEEP_COLOR,
    pressColor = STYLE.WOOD_OUTER_COLOR,
    text      = "+" .. tostring(BATCH_STEP),
    fontSize  = fsMicro,
    onClick   = function()
      self._batchCount = clamp_batch_count(self._batchCount + BATCH_STEP)
      refresh_batch_count_label(self)
    end,
  })
  nodes.btn_gmBatchPlus = plusBtn.root

  local spawnBtn = create_batch_btn(self, world, stepRow, api, {
    name      = "btn_gmBatchSpawn",
    labelName = "label_gmBatchSpawn",
    x         = xSpawn,
    y         = rowH * 0.5,
    w         = spawnW,
    h         = btnH,
    color     = STYLE.BTN_CTA_GOLD_COLOR,
    pressColor = STYLE.BTN_CTA_GOLD_PRESS,
    text      = "批量铺",
    fontSize  = fsMicro,
    onClick   = function()
      dispatch_command(self, {
        action = "spawn_dummy_batch",
        preset = self._batchPreset,
        count  = self._batchCount,
      })
    end,
  })
  nodes.btn_gmBatchSpawn = spawnBtn.root

  -- 行 3：常用档位 10 / 30 / 50 / 100
  local shortcutRow = world:CreateUnit("EUILayout", {
    Parent       = parent,
    Name         = "row_gm_batchShortcuts",
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, rowW, rowH),
    TouchEnabled = false,
  })
  nodes.rows[#nodes.rows + 1] = shortcutRow

  local shortcutCount = #BATCH_COUNT_SHORTCUTS
  local shortcutW = math.max(20, math.floor((rowW - presetGap * (shortcutCount - 1)) / shortcutCount))
  for idx, value in ipairs(BATCH_COUNT_SHORTCUTS) do
    local sx = shortcutW * (idx - 0.5) + presetGap * (idx - 1)
    local handle = create_batch_btn(self, world, shortcutRow, api, {
      name      = "btn_gmBatchCount_" .. tostring(value),
      labelName = "label_gmBatchCount_" .. tostring(value),
      x         = sx,
      y         = rowH * 0.5,
      w         = shortcutW,
      h         = btnH,
      color     = STYLE.PARCHMENT_INSET_COLOR,
      pressColor = STYLE.WOOD_BEVEL_COLOR,
      text      = tostring(value),
      fontSize  = fsMicro,
      onClick   = function()
        self._batchCount = clamp_batch_count(value)
        refresh_batch_count_label(self)
      end,
    })
    nodes["btn_gmBatchCount_" .. tostring(value)] = handle.root
  end

  refresh_batch_preset_buttons(self)
  refresh_batch_count_label(self)
end

local function refresh_ai_target_buttons(self)
  if not self.nodes then
    return
  end
  local btns = self.nodes.aiTargetBtns
  if not btns then
    return
  end
  for _, value in ipairs(AI_TARGET_SHORTCUTS) do
    local handle = btns[value]
    if handle then
      local active = (value == self._aiTarget)
      handle.setColor(
        active and STYLE.BTN_CTA_BLUE_COLOR or STYLE.PARCHMENT_INSET_COLOR,
        active and STYLE.BTN_CTA_BLUE_PRESS or STYLE.WOOD_BEVEL_COLOR
      )
      if handle.label then
        handle.label.TextColor = UiStyle.ToColor(
          self.api,
          active and STYLE.TXT_ON_ACCENT_COLOR or STYLE.TXT_INK_COLOR
        )
      end
    end
  end
end

---在靶场列表内插入 AI 目标人数水位快捷行（0 / 15 / 30 / 60 / 100）
local function build_ai_rows(self, world, parent, rowW, btnH, rowH, colGap, api, fsMicro)
  local nodes = self.nodes
  local aiRow = world:CreateUnit("EUILayout", {
    Parent       = parent,
    Name         = "row_gm_aiTargets",
    Position     = UiStyle.ToVector2(api, 0, 0),
    Size         = UiStyle.ToVector2(api, rowW, rowH),
    TouchEnabled = false,
  })
  nodes.rows[#nodes.rows + 1] = aiRow
  nodes.aiTargetBtns = {}

  local count = #AI_TARGET_SHORTCUTS
  local gap = math.max(3, colGap)
  local itemW = math.max(20, math.floor((rowW - gap * (count - 1)) / count))
  for idx, value in ipairs(AI_TARGET_SHORTCUTS) do
    local tx = itemW * (idx - 0.5) + gap * (idx - 1)
    local handle = create_batch_btn(self, world, aiRow, api, {
      name       = "btn_gmAiTarget_" .. tostring(value),
      labelName  = "label_gmAiTarget_" .. tostring(value),
      x          = tx,
      y          = rowH * 0.5,
      w          = itemW,
      h          = btnH,
      color      = STYLE.PARCHMENT_INSET_COLOR,
      pressColor = STYLE.WOOD_BEVEL_COLOR,
      text       = "AI:" .. tostring(value),
      fontSize   = fsMicro,
      onClick    = function()
        self._aiTarget = value
        refresh_ai_target_buttons(self)
        dispatch_command(self, {
          action = "ai_set_target",
          count  = value,
        })
      end,
    })
    nodes.aiTargetBtns[value] = handle
    nodes["btn_gmAiTarget_" .. tostring(value)] = handle.root
  end

  refresh_ai_target_buttons(self)
end

local function refresh_tabs_and_lists(self)
  if not self.initialized or not self.nodes then
    return
  end
  local activeTab = self._activeTab or "self"
  local api = self.api
  local nodes = self.nodes
  local cache = self.cache

  for _, tabKey in ipairs(self._tabOrder or FALLBACK_TAB_ORDER) do
    local isActive = (tabKey == activeTab)
    local tNode = nodes.tabs[tabKey]
    local tCache = cache.tabs[tabKey]
    if tNode and tCache and tCache.active ~= isActive then
      tCache.active = isActive
      tNode.btn.setColor(
        isActive and STYLE.TAB_BG_RISE_COLOR or STYLE.TAB_BG_DEEP_COLOR,
        STYLE.TAB_BG_RISE_COLOR
      )
      if tNode.btn.label then
        tNode.btn.label.TextColor = UiStyle.ToColor(api, isActive and STYLE.TXT_INK_COLOR or STYLE.TXT_MUTED_COLOR)
      end
      if tNode.accentBar then
        tNode.accentBar.Visible = isActive
      end
    end

    local listNode = nodes.lists[tabKey]
    if listNode then
      set_dirty(cache, "listVis_" .. tabKey, isActive, listNode, "Visible")
    end
  end
end

local function format_hud_summary(hudStats)
  if type(hudStats) ~= "table" then
    return "Studio 就绪"
  end
  local lv = math.floor(tonumber(hudStats.bladeLevel) or 1)
  local alive = math.floor(tonumber(hudStats.aliveBladeCount) or 0)
  local cnt = math.floor(tonumber(hudStats.bladeCount) or 0)
  local kills = math.floor(tonumber(hudStats.killCount) or 0)
  local tag = ""
  if hudStats.state == "Dead" then
    tag = " [阵亡]"
  elseif (hudStats.reforgeRemain or 0) > 0 then
    tag = " [重铸]"
  elseif hudStats.isStunned or (hudStats.stunRemain or 0) > 0 then
    tag = " [眩晕]"
  elseif hudStats.isSlowed or (hudStats.slowRemain or 0) > 0 then
    tag = " [减速]"
  elseif hudStats.isShielded or (hudStats.shieldRemain or 0) > 0 then
    tag = " [无敌]"
  end
  return string.format("Lv.%d · 刀%d/%d · 杀%d%s", lv, alive, cnt, kills, tag)
end

-- ============================================================================
-- 构造函数 & 实例生命周期
-- ============================================================================
function UiGmPanel.new()
  local self = setmetatable({}, UiGmPanel)
  self.initialized = false
  self.ctx = nil
  self.api = nil
  self.layout = nil
  self.nodes = nil
  self.cache = nil
  self.conns = nil
  self._expanded = false
  self._activeTab = "self"
  self._tabOrder = FALLBACK_TAB_ORDER
  self._actionLabelByAction = {}
  self._lastHudStats = nil
  self._lastAck = nil
  self._batchPreset = "normal"
  self._batchCount = 10
  self._aiTarget = Config.AI_DEFAULT_TARGET_POPULATION or 30
  return self
end

function UiGmPanel:Init(ctx)
  if self.initialized then
    self:Destroy()
  end

  if type(ctx) ~= "table" or ctx.isStudio ~= true or not ctx.world or not ctx.world.CreateUnit or not ctx.rootNode then
    return false
  end

  local world = ctx.world
  local rootNode = ctx.rootNode
  local api = build_api(ctx)
  local sw, sh = resolve_resolution(ctx)
  local layout = UiLayout.Compute(sw, sh)
  local scale = layout.scale or 1.0
  local gm = layout.gm
  local enums = api.Enums

  local gmProto = resolve_gm_protocol()
  local tabOrder = gmProto.TAB_ORDER or FALLBACK_TAB_ORDER
  local panelItems = gmProto.PANEL_ITEMS or FALLBACK_PANEL_ITEMS

  self.ctx = ctx
  self.api = api
  self.layout = layout
  self._tabOrder = tabOrder
  self._expanded = false
  self._activeTab = VALID_TABS[self._activeTab] and self._activeTab or (tabOrder[1] or "self")
  self._actionLabelByAction = {}
  for _, item in ipairs(panelItems) do
    if item.action and not self._actionLabelByAction[item.action] then
      self._actionLabelByAction[item.action] = item.label
    end
  end
  self._actionLabelByAction.reset_sandbox = "一键重置战场"
  self._actionLabelByAction.spawn_dummy_batch = "批量铺假人"
  self._actionLabelByAction.ai_set_enabled = "AI填房开关"
  self._actionLabelByAction.ai_set_target = "AI目标水位"
  self._actionLabelByAction.ai_clear_bots = "清空AI Bot"
  self._actionLabelByAction.ai_toggle_dummy_brain = "假人AI切换"

  self.nodes = {
    tabs    = {},
    lists   = {},
    rows    = {},
    buttons = {},
  }
  self.cache = {
    tabs = {},
  }
  self.conns = {}

  local fsBody = scaled_font(STYLE.FONT_BODY, scale, 13)
  local fsBadge = scaled_font(STYLE.FONT_BADGE, scale, 12)
  local fsMicro = scaled_font(STYLE.FONT_MICRO, scale, 11)
  local hLeft = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Left or nil
  local hRight = enums and enums.EUITextHorizontalAlignment and enums.EUITextHorizontalAlignment.Right or nil

  -- 1. 左侧悬浮开关按钮 btn_gmToggle（直接挂载于 rootNode，LocalZOrder = 70）
  local toggleHandle = UiStyle.CreateColorBtn(world, {
    parent       = rootNode,
    name         = "btn_gmToggle",
    labelName    = "label_gmToggle",
    x            = gm.toggleCenter.x,
    y            = gm.toggleCenter.y,
    w            = gm.toggleSize.w,
    h            = gm.toggleSize.h,
    color        = STYLE.BTN_CTA_GOLD_COLOR,
    pressColor   = STYLE.BTN_CTA_GOLD_PRESS,
    text         = "GM 面板",
    textColor    = STYLE.TXT_INK_COLOR,
    fontSize     = fsBadge,
    visible      = true,
    touchEnabled = true,
    swallowTouch = true,
    zOrder       = GM_ZORDER,
    onClick      = function()
      self:ToggleExpanded()
    end,
  }, api)
  append_conns(self.conns, toggleHandle.conns)
  self.nodes.btn_gmToggle = toggleHandle.root
  self.nodes.label_gmToggle = toggleHandle.label
  self.nodes.toggleBtnHandle = toggleHandle

  -- 2. 左侧独立安全带抽屉主框 panel_gmDrawer（直接挂载于 rootNode，LocalZOrder = 70）
  local drawerW = math.max(0, gm.drawerSize.w)
  local drawerH = math.max(0, gm.drawerSize.h)
  local frameThick = math.min(
    math.max(1, math.floor(STYLE.WOOD_FRAME_THICK * scale)),
    math.floor(math.min(drawerW, drawerH) * 0.1)
  )
  local innerW = math.max(0, drawerW - frameThick * 2)
  local innerH = math.max(0, drawerH - frameThick * 2)

  local headerH = gm.headerH
  local tabBarH = gm.tabBarH
  local footerH = gm.footerH
  local scrollH = gm.scrollH
  local totalFixed = headerH + tabBarH + footerH
  if totalFixed + scrollH > innerH and innerH > 0 then
    local availScale = innerH / math.max(1, totalFixed + scrollH)
    headerH = math.floor(headerH * availScale)
    tabBarH = math.floor(tabBarH * availScale)
    footerH = math.floor(footerH * availScale)
    scrollH = math.max(0, innerH - headerH - tabBarH - footerH)
  end

  local drawer = world:CreateUnit("EUIImage", {
    Parent              = rootNode,
    Name                = "panel_gmDrawer",
    Image               = STYLE.ASSET_SOLID,
    Color               = UiStyle.ToColor(api, STYLE.WOOD_OUTER_COLOR),
    StretchArea         = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position            = UiStyle.ToVector2(api, gm.drawerCenter.x, gm.drawerCenter.y),
    Size                = UiStyle.ToVector2(api, drawerW, drawerH),
    Visible             = false,
    TouchEnabled        = true,
    SwallowTouchEnabled = true,
    LocalZOrder         = GM_ZORDER,
  })
  self.nodes.panel_gmDrawer = drawer

  local drawerInner = world:CreateUnit("EUIImage", {
    Parent       = drawer,
    Name         = "panel_gmDrawerInner",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.PARCHMENT_BG_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, drawerW * 0.5, drawerH * 0.5),
    Size         = UiStyle.ToVector2(api, innerW, innerH),
    TouchEnabled = false,
  })
  self.nodes.panel_gmDrawerInner = drawerInner

  -- 3. 抽屉顶栏（标题 + 状态摘要 + 折叠按钮 ×）
  local headerCenterY = innerH - headerH * 0.5
  local closeSize = math.max(16, math.min(math.max(16, headerH - 2), math.floor(headerH - 4 * scale)))
  local closeBtn = UiStyle.CreateColorBtn(world, {
    parent       = drawerInner,
    name         = "btn_gmClose",
    labelName    = "label_gmClose",
    x            = innerW - closeSize * 0.5 - 6 * scale,
    y            = headerCenterY,
    w            = closeSize,
    h            = closeSize,
    color        = STYLE.TAB_BG_DEEP_COLOR,
    pressColor   = STYLE.WOOD_OUTER_COLOR,
    text         = "×",
    textColor    = STYLE.TXT_INK_COLOR,
    fontSize     = fsBody,
    touchEnabled = true,
    swallowTouch = true,
    onClick      = function()
      self:SetExpanded(false)
    end,
  }, api)
  append_conns(self.conns, closeBtn.conns)
  self.nodes.btn_gmClose = closeBtn.root

  local titleW = math.max(40, math.floor((innerW - closeSize - 18 * scale) * 0.36))
  local statusW = math.max(40, innerW - closeSize - titleW - 22 * scale)
  local labelTitle = UiStyle.CreateLabel(world, {
    parent       = drawerInner,
    name         = "label_gmTitle",
    text         = "GM 调试台",
    x            = 8 * scale + titleW * 0.5,
    y            = headerCenterY,
    w            = titleW,
    h            = headerH,
    fontSize     = fsBadge,
    textColor    = STYLE.TXT_INK_COLOR,
    hAlign       = hLeft,
    touchEnabled = false,
  }, api)
  self.nodes.label_gmTitle = labelTitle

  local labelStatus = UiStyle.CreateLabel(world, {
    parent       = drawerInner,
    name         = "label_gmStatus",
    text         = "Studio 就绪",
    x            = 10 * scale + titleW + statusW * 0.5,
    y            = headerCenterY,
    w            = statusW,
    h            = headerH,
    fontSize     = fsMicro,
    textColor    = STYLE.TXT_MUTED_COLOR,
    hAlign       = hRight,
    touchEnabled = false,
  }, api)
  self.nodes.label_gmStatus = labelStatus

  -- 4. 3 书签 Tab 栏（自身 / 道具 / 靶场）
  local tabsW = math.max(0, innerW - 8 * scale)
  local tabBarCenterY = innerH - headerH - tabBarH * 0.5 - 1
  local panelTabs = world:CreateUnit("EUIImage", {
    Parent       = drawerInner,
    Name         = "panel_gmTabs",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.WOOD_OUTER_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, innerW * 0.5, tabBarCenterY),
    Size         = UiStyle.ToVector2(api, tabsW, tabBarH),
    TouchEnabled = false,
  })
  self.nodes.panel_gmTabs = panelTabs

  local tabCount = math.max(1, #tabOrder)
  local tabGap = math.max(3, math.floor(4 * scale))
  local tabW = math.max(20, math.floor((tabsW - tabGap * (tabCount + 1)) / tabCount))
  local tabH = math.max(14, tabBarH - math.min(math.floor(6 * scale), math.floor(tabBarH * 0.25)))

  for idx, tabKey in ipairs(tabOrder) do
    local tabX = tabGap * idx + tabW * (idx - 0.5)
    local isActive = (tabKey == self._activeTab)
    local btnTab = UiStyle.CreateColorBtn(world, {
      parent       = panelTabs,
      name         = "btn_gmTab_" .. tostring(tabKey),
      labelName    = "label_gmTab_" .. tostring(tabKey),
      x            = tabX,
      y            = tabBarH * 0.5,
      w            = tabW,
      h            = tabH,
      color        = isActive and STYLE.TAB_BG_RISE_COLOR or STYLE.TAB_BG_DEEP_COLOR,
      pressColor   = STYLE.TAB_BG_RISE_COLOR,
      text         = TAB_LABELS[tabKey] or tostring(tabKey),
      textColor    = isActive and STYLE.TXT_INK_COLOR or STYLE.TXT_MUTED_COLOR,
      fontSize     = fsMicro,
      touchEnabled = true,
      swallowTouch = true,
      onClick      = function()
        self:SelectTab(tabKey)
      end,
    }, api)
    append_conns(self.conns, btnTab.conns)

    local accentBar = world:CreateUnit("EUIImage", {
      Parent       = btnTab.root,
      Name         = "bar_gmTabAccent_" .. tostring(tabKey),
      Image        = STYLE.ASSET_SOLID,
      Color        = UiStyle.ToColor(api, STYLE.TAB_ACCENT_BAR_COLOR),
      StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
      Position     = UiStyle.ToVector2(api, tabW * 0.5, tabH - 2),
      Size         = UiStyle.ToVector2(api, tabW, 3),
      Visible      = isActive,
      TouchEnabled = false,
      LocalZOrder  = 2,
    })

    self.nodes["btn_gmTab_" .. tostring(tabKey)] = btnTab.root
    self.nodes["bar_gmTabAccent_" .. tostring(tabKey)] = accentBar
    self.nodes.tabs[tabKey] = {
      btn       = btnTab,
      accentBar = accentBar,
    }
    self.cache.tabs[tabKey] = { active = isActive }
  end

  -- 5. 常驻底栏 panel_gmFooter + btn_gmResetAll
  local footerCenterY = footerH * 0.5 + 1
  local panelFooter = world:CreateUnit("EUIImage", {
    Parent       = drawerInner,
    Name         = "panel_gmFooter",
    Image        = STYLE.ASSET_SOLID,
    Color        = UiStyle.ToColor(api, STYLE.PARCHMENT_INSET_COLOR),
    StretchArea  = UiStyle.ToVector4(api, STYLE.SA_PANEL),
    Position     = UiStyle.ToVector2(api, innerW * 0.5, footerCenterY),
    Size         = UiStyle.ToVector2(api, tabsW, footerH),
    TouchEnabled = false,
  })
  self.nodes.panel_gmFooter = panelFooter

  local resetBtn = UiStyle.CreateColorBtn(world, {
    parent       = panelFooter,
    name         = "btn_gmResetAll",
    labelName    = "label_gmResetAll",
    x            = tabsW * 0.5,
    y            = footerH * 0.5,
    w            = math.max(40, tabsW - 12 * scale),
    h            = math.max(16, footerH - math.min(math.floor(8 * scale), math.floor(footerH * 0.25))),
    color        = STYLE.REFORGE_CRIMSON_COLOR,
    pressColor   = STYLE.BORDER_WARM_COLOR,
    text         = "一键重置战场",
    textColor    = STYLE.TXT_ON_ACCENT_COLOR,
    fontSize     = fsBadge,
    touchEnabled = true,
    swallowTouch = true,
    onClick      = function()
      dispatch_command(self, { action = "reset_sandbox" })
    end,
  }, api)
  append_conns(self.conns, resetBtn.conns)
  self.nodes.btn_gmResetAll = resetBtn.root
  self.nodes.resetBtnHandle = resetBtn

  -- 6. 分组滚动容器 list_gmActions_<tab> 与双列动作按钮 btn_gmAct_<id>
  local listBottom = footerH + 2
  local listTop = innerH - headerH - tabBarH - 2
  local availListH = math.max(0, listTop - listBottom)
  local listH = math.min(scrollH, availListH)
  local listCenterY = listBottom + availListH * 0.5
  local listW = math.max(0, innerW - 10 * scale)
  local rowW = math.max(40, listW - 4)
  local colGap = math.max(4, math.floor(6 * scale))
  local btnW = math.max(20, math.floor((rowW - colGap) * 0.5))
  local btnH = math.max(24, math.floor(38 * scale))
  local rowH = btnH + math.max(2, math.floor(4 * scale))

  local itemsByTab = {}
  for _, tabKey in ipairs(tabOrder) do
    itemsByTab[tabKey] = {}
  end
  for _, item in ipairs(panelItems) do
    local bucket = itemsByTab[item.tab]
    if bucket then
      bucket[#bucket + 1] = item
    end
  end

  for _, tabKey in ipairs(tabOrder) do
    local isVis = (tabKey == self._activeTab)
    local listDesc = {
      Parent              = drawerInner,
      Name                = "list_gmActions_" .. tostring(tabKey),
      BackgroundImage     = STYLE.ASSET_SOLID,
      BackgroundOpacity   = 0,
      Position            = UiStyle.ToVector2(api, innerW * 0.5, listCenterY),
      Size                = UiStyle.ToVector2(api, listW, listH),
      ItemsMargin         = math.max(3, math.floor(4 * scale)),
      BounceEnabled       = true,
      ClippingEnabled     = true,
      ScrollEnabled       = true,
      SwallowTouchEnabled = true,
      Visible             = isVis,
    }
    if enums and enums.EUIScrollDirection then
      listDesc.ScrollDirection = enums.EUIScrollDirection.Vertical
    end
    if enums and enums.EUIListviewGravity then
      listDesc.ListviewGravity = enums.EUIListviewGravity.Left
    end

    local listView = world:CreateUnit("EUIListView", listDesc)
    self.nodes["list_gmActions_" .. tostring(tabKey)] = listView
    self.nodes.lists[tabKey] = listView
    self.cache["listVis_" .. tabKey] = isVis

    if tabKey == "range" then
      build_batch_rows(self, world, listView, rowW, btnH, rowH, colGap, api, fsMicro)
      build_ai_rows(self, world, listView, rowW, btnH, rowH, colGap, api, fsMicro)
    end

    local tabItems = itemsByTab[tabKey] or {}
    local rowCount = math.ceil(#tabItems / 2)
    for rowIdx = 1, rowCount do
      local rowNode = world:CreateUnit("EUILayout", {
        Parent       = listView,
        Name         = string.format("row_gm_%s_%d", tostring(tabKey), rowIdx),
        Position     = UiStyle.ToVector2(api, 0, 0),
        Size         = UiStyle.ToVector2(api, rowW, rowH),
        TouchEnabled = false,
      })
      self.nodes.rows[#self.nodes.rows + 1] = rowNode

      for colIdx = 1, 2 do
        local itemIdx = (rowIdx - 1) * 2 + colIdx
        local item = tabItems[itemIdx]
        if item then
          local tone = TONE_COLORS[item.tone] or TONE_COLORS.primary
          local btnX = (colIdx == 1) and (btnW * 0.5) or (btnW * 1.5 + colGap)
          local actBtn = UiStyle.CreateColorBtn(world, {
            parent       = rowNode,
            name         = "btn_gmAct_" .. tostring(item.id),
            labelName    = "label_gmAct_" .. tostring(item.id),
            x            = btnX,
            y            = rowH * 0.5,
            w            = btnW,
            h            = btnH,
            color        = tone.normal,
            pressColor   = tone.press,
            text         = item.label,
            textColor    = tone.text,
            fontSize     = fsMicro,
            touchEnabled = true,
            swallowTouch = true,
            onClick      = function()
              dispatch_command(self, build_command_payload(item))
            end,
          }, api)
          append_conns(self.conns, actBtn.conns)
          self.nodes["btn_gmAct_" .. tostring(item.id)] = actBtn.root
          self.nodes.buttons[item.id] = actBtn
        end
      end
    end
  end

  self.initialized = true
  self.cache.expanded = false
  if self._lastHudStats then
    self:UpdateState(self._lastHudStats)
  end
  return true
end

function UiGmPanel:Destroy()
  if self.conns then
    disconnect_all(self.conns)
  end
  if self.nodes then
    if self.nodes.btn_gmToggle and self.nodes.btn_gmToggle.RemoveFromParent then
      pcall(self.nodes.btn_gmToggle.RemoveFromParent, self.nodes.btn_gmToggle)
    end
    if self.nodes.panel_gmDrawer and self.nodes.panel_gmDrawer.RemoveFromParent then
      pcall(self.nodes.panel_gmDrawer.RemoveFromParent, self.nodes.panel_gmDrawer)
    end
  end
  self.initialized = false
  self._expanded = false
  self.nodes = nil
  self.cache = nil
  self.conns = nil
  self.ctx = nil
  self.api = nil
  self.layout = nil
end

function UiGmPanel:SetExpanded(expanded)
  local nextExpanded = (expanded == true)
  self._expanded = nextExpanded
  if not self.initialized or not self.nodes then
    return
  end
  if self.cache.expanded ~= nextExpanded then
    self.cache.expanded = nextExpanded
    if self.nodes.btn_gmToggle then
      self.nodes.btn_gmToggle.Visible = not nextExpanded
    end
    if self.nodes.panel_gmDrawer then
      self.nodes.panel_gmDrawer.Visible = nextExpanded
    end
  end
end

function UiGmPanel:ToggleExpanded()
  self:SetExpanded(not self._expanded)
  return self._expanded
end

function UiGmPanel:GetExpanded()
  return self._expanded == true
end

function UiGmPanel:SelectTab(tabKey)
  if not VALID_TABS[tabKey] then
    return false
  end
  self._activeTab = tabKey
  refresh_tabs_and_lists(self)
  return true
end

function UiGmPanel:GetActiveTab()
  return self._activeTab
end

function UiGmPanel:UpdateState(hudStats)
  self._lastHudStats = hudStats
  if not self.initialized or not self.nodes or type(hudStats) ~= "table" then
    return
  end
  local txt = format_hud_summary(hudStats)
  local isDead = (hudStats.state == "Dead")
  local color = isDead and STYLE.REFORGE_CRIMSON_COLOR or STYLE.TXT_MUTED_COLOR
  local colorTag = isDead and "dead" or "muted"
  set_dirty(self.cache, "statusText", txt, self.nodes.label_gmStatus, "Text")
  set_dirty_color(self.cache, "statusColor", color, colorTag, self.nodes.label_gmStatus, "TextColor", self.api)
end

function UiGmPanel:OnAck(ackPayload)
  self._lastAck = ackPayload
  if not self.initialized or not self.nodes or type(ackPayload) ~= "table" then
    return
  end
  local txt
  local color
  local colorTag
  if ackPayload.ok == false then
    local reason = tostring(ackPayload.reason or "unknown")
    local reasonLabel = ACK_REASON_LABELS[reason] or reason
    txt = "失败: " .. reasonLabel
    color = STYLE.REFORGE_CRIMSON_COLOR
    colorTag = "err"
  else
    local actLabel = self._actionLabelByAction[ackPayload.action] or tostring(ackPayload.action or "完成")
    if ackPayload.action == "spawn_dummy_batch" and ackPayload.spawned ~= nil then
      txt = string.format("已铺 %d / 目标 %d", ackPayload.spawned, ackPayload.requested or ackPayload.spawned)
    elseif ackPayload.action == "ai_set_target" and ackPayload.target ~= nil then
      txt = string.format("AI目标水位: %d", ackPayload.target)
    else
      txt = "已执行: " .. actLabel
    end
    color = STYLE.CAP_GREEN_COLOR
    colorTag = "ok"
  end
  set_dirty(self.cache, "statusText", txt, self.nodes.label_gmStatus, "Text")
  set_dirty_color(self.cache, "statusColor", color, colorTag, self.nodes.label_gmStatus, "TextColor", self.api)
end

return UiGmPanel
