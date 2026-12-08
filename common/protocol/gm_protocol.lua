-- Studio-only 权威 GM 面板声明式白名单协议（零引擎依赖，双端共用）
local Config = require("common.kernel.api").Config

local GmProtocol = {}

GmProtocol.ACTIONS = {
  UPGRADE_STAT = "upgrade_stat",
  MAX_ALL_STATS = "max_all_stats",
  RESET_STATS = "reset_stats",
  APPLY_SHIELD = "apply_shield",
  CLEAR_SHIELD = "clear_shield",
  APPLY_STUN = "apply_stun",
  APPLY_SLOW = "apply_slow",
  CLEAR_CONTROLS = "clear_controls",
  BREAK_ONE_BLADE = "break_one_blade",
  BREAK_ALL_BLADES = "break_all_blades",
  REFILL_BLADES = "refill_blades",
  DAMAGE_SELF_HALF = "damage_self_half",
  KILL_SELF = "kill_self",
  ADD_KILL = "add_kill",
  GIVE_HELD_ITEM = "give_held_item",
  SPAWN_ICE = "spawn_ice",
  SPAWN_SOUL_ORB = "spawn_soul_orb",
  CLEAR_SPAWNED = "clear_spawned",
  SPAWN_DUMMY = "spawn_dummy",
  SPAWN_DUMMY_BATCH = "spawn_dummy_batch",
  DUMMY_ACTION = "dummy_action",
  CLEAR_DUMMIES = "clear_dummies",
  RESET_SANDBOX = "reset_sandbox",
  AI_SET_ENABLED = "ai_set_enabled",
  AI_SET_TARGET = "ai_set_target",
  AI_CLEAR_BOTS = "ai_clear_bots",
  AI_TOGGLE_DUMMY_BRAIN = "ai_toggle_dummy_brain",
}

GmProtocol.MAX_TOTAL_STEPS = {
  lv = Config.MAX_LEVEL - Config.BASE_LEVEL,
  cnt = Config.MAX_BLADE_COUNT - Config.BASE_BLADE_COUNT,
  spd = math.floor((Config.MAX_BLADE_SPEED_DEG - Config.BASE_BLADE_SPEED_DEG) / Config.STEP_BLADE_SPEED_DEG + 0.5),
  len = math.floor((Config.MAX_BLADE_LENGTH - Config.BASE_BLADE_LENGTH) / Config.STEP_BLADE_LENGTH + 0.5),
  move = Config.MAX_MOVE_STEPS,
  hp = Config.MAX_HP_STEPS,
}

GmProtocol.TAB_ORDER = { "self", "items", "range" }
GmProtocol.ACK_KIND = "gm_ack"

GmProtocol.ACK_REASON_LABELS = {
  not_studio = "仅 Studio 试玩模式可用",
  invalid_sender = "发送者无效",
  missing_player = "玩家尚未就绪",
  unknown_action = "未知 GM 指令",
  invalid_payload = "GM 载荷无效",
  invalid_arg = "GM 参数无效",
  player_dead = "死亡状态不可用",
  dummy_limit_reached = "靶场假人已满(" .. tostring(Config.GM_MAX_DUMMIES) .. ")",
  quota_exceeded = "生成物已达上限",
  no_dummy = "场上无在场假人",
  ai_unavailable = "AI 管理器未就绪",
}

GmProtocol.PANEL_ITEMS = {
  -- 自身 (self): 19 项
  { tab = "self", id = "upgrade_lv", label = "刀具Lv+1", action = "upgrade_stat", args = { stat = "lv" }, tone = "primary" },
  { tab = "self", id = "upgrade_cnt", label = "刀数+1", action = "upgrade_stat", args = { stat = "cnt" }, tone = "primary" },
  { tab = "self", id = "upgrade_spd", label = "转速+20°", action = "upgrade_stat", args = { stat = "spd" }, tone = "primary" },
  { tab = "self", id = "upgrade_len", label = "刀长+0.5m", action = "upgrade_stat", args = { stat = "len" }, tone = "primary" },
  { tab = "self", id = "upgrade_move", label = "移速+10%", action = "upgrade_stat", args = { stat = "move" }, tone = "primary" },
  { tab = "self", id = "upgrade_hp", label = "生命+30%", action = "upgrade_stat", args = { stat = "hp" }, tone = "primary" },
  { tab = "self", id = "max_all_stats", label = "一键满配", action = "max_all_stats", args = {}, tone = "gold" },
  { tab = "self", id = "reset_stats", label = "重设属性", action = "reset_stats", args = {}, tone = "neutral" },
  { tab = "self", id = "apply_shield", label = "无敌+10s", action = "apply_shield", args = {}, tone = "gold" },
  { tab = "self", id = "clear_shield", label = "解除无敌", action = "clear_shield", args = {}, tone = "neutral" },
  { tab = "self", id = "apply_stun", label = "眩晕3s", action = "apply_stun", args = {}, tone = "warn" },
  { tab = "self", id = "apply_slow", label = "减速10s", action = "apply_slow", args = {}, tone = "blue" },
  { tab = "self", id = "clear_controls", label = "清除控制", action = "clear_controls", args = {}, tone = "neutral" },
  { tab = "self", id = "break_one_blade", label = "碎1把刀", action = "break_one_blade", args = {}, tone = "warn" },
  { tab = "self", id = "break_all_blades", label = "全碎(重铸)", action = "break_all_blades", args = {}, tone = "danger" },
  { tab = "self", id = "refill_blades", label = "回满刀耐久", action = "refill_blades", args = {}, tone = "primary" },
  { tab = "self", id = "damage_self_half", label = "扣血50%", action = "damage_self_half", args = {}, tone = "warn" },
  { tab = "self", id = "kill_self", label = "自杀(测复活)", action = "kill_self", args = {}, tone = "danger" },
  { tab = "self", id = "add_kill", label = "击杀+1", action = "add_kill", args = {}, tone = "gold" },

  -- 道具 (items): 9 项
  { tab = "items", id = "give_snowball", label = "冰雪球", action = "give_held_item", args = { itemId = "Snowball" }, tone = "blue" },
  { tab = "items", id = "give_flashbang", label = "震撼弹", action = "give_held_item", args = { itemId = "Flashbang" }, tone = "gold" },
  { tab = "items", id = "give_teleport", label = "传送符", action = "give_held_item", args = { itemId = "Teleport" }, tone = "primary" },
  { tab = "items", id = "give_potion", label = "恢复药", action = "give_held_item", args = { itemId = "Potion" }, tone = "primary" },
  { tab = "items", id = "clear_held_item", label = "清空道具", action = "give_held_item", args = { itemId = "" }, tone = "neutral" },
  { tab = "items", id = "spawn_ice_normal", label = "刷普通冰", action = "spawn_ice", args = { kind = "normal" }, tone = "blue" },
  { tab = "items", id = "spawn_ice_rare", label = "刷稀有冰", action = "spawn_ice", args = { kind = "rare" }, tone = "gold" },
  { tab = "items", id = "spawn_soul_orb", label = "刷灵魂球", action = "spawn_soul_orb", args = {}, tone = "gold" },
  { tab = "items", id = "clear_spawned", label = "清生成物", action = "clear_spawned", args = {}, tone = "neutral" },

  -- 靶场 (range): 12 项
  { tab = "range", id = "spawn_dummy_zero", label = "木桩(0刀)", action = "spawn_dummy", args = { preset = "zero_blade" }, tone = "neutral" },
  { tab = "range", id = "spawn_dummy_normal", label = "普通假人", action = "spawn_dummy", args = { preset = "normal" }, tone = "primary" },
  { tab = "range", id = "spawn_dummy_maxed", label = "满配假人", action = "spawn_dummy", args = { preset = "maxed" }, tone = "danger" },
  { tab = "range", id = "clear_dummies", label = "清除假人", action = "clear_dummies", args = {}, tone = "danger" },
  { tab = "range", id = "dummy_shield", label = "假人无敌", action = "dummy_action", args = { op = "shield" }, tone = "gold" },
  { tab = "range", id = "dummy_stun", label = "假人眩晕", action = "dummy_action", args = { op = "stun" }, tone = "warn" },
  { tab = "range", id = "dummy_slow", label = "假人减速", action = "dummy_action", args = { op = "slow" }, tone = "blue" },
  { tab = "range", id = "dummy_break_all", label = "假人全碎", action = "dummy_action", args = { op = "break_all" }, tone = "warn" },
  { tab = "range", id = "dummy_refill", label = "假人回满", action = "dummy_action", args = { op = "refill" }, tone = "primary" },
  { tab = "range", id = "dummy_pull", label = "拉至面前", action = "dummy_action", args = { op = "pull" }, tone = "neutral" },
  { tab = "range", id = "dummy_patrol", label = "巡逻/定身", action = "dummy_action", args = { op = "toggle_patrol" }, tone = "blue" },
  { tab = "range", id = "dummy_leader", label = "设为榜首", action = "dummy_action", args = { op = "make_leader" }, tone = "danger" },
  { tab = "range", id = "ai_enable", label = "开启AI填房", action = "ai_set_enabled", args = { enabled = "on" }, tone = "primary" },
  { tab = "range", id = "ai_disable", label = "暂停AI填房", action = "ai_set_enabled", args = { enabled = "off" }, tone = "neutral" },
  { tab = "range", id = "ai_clear_bots", label = "清空AI Bot", action = "ai_clear_bots", args = {}, tone = "danger" },
  { tab = "range", id = "ai_dummy_brain", label = "假人AI切换", action = "ai_toggle_dummy_brain", args = { enabled = "toggle" }, tone = "blue" },
}

local VALID_STATS = {
  lv = true,
  cnt = true,
  spd = true,
  len = true,
  move = true,
  hp = true,
}

local VALID_HELD_ITEMS = {
  [Config.HELD_ITEM.SNOWBALL] = true,
  [Config.HELD_ITEM.FLASHBANG] = true,
  [Config.HELD_ITEM.TELEPORT] = true,
  [Config.HELD_ITEM.POTION] = true,
  [""] = true,
}

local VALID_ICE_KINDS = {
  [Config.ICE_KIND.NORMAL] = true,
  [Config.ICE_KIND.RARE] = true,
}

local VALID_DUMMY_PRESETS = {
  zero_blade = true,
  normal = true,
  maxed = true,
}

-- mixed 仅用于批量撒点，单点生成不接受
local VALID_BATCH_PRESETS = {
  zero_blade = true,
  normal = true,
  maxed = true,
  mixed = true,
}

local VALID_DUMMY_OPS = {
  shield = true,
  stun = true,
  slow = true,
  break_all = true,
  refill = true,
  pull = true,
  toggle_patrol = true,
  make_leader = true,
}

local VALID_AI_ENABLED = {
  on = true,
  off = true,
}

local VALID_AI_TOGGLE_ENABLED = {
  on = true,
  off = true,
  toggle = true,
}

local VALID_AI_TIERS = {
  novice = true,
  standard = true,
  elite = true,
}

local ACTION_SCHEMA = {
  upgrade_stat = { argKey = "stat", enum = VALID_STATS },
  max_all_stats = {},
  reset_stats = {},
  apply_shield = {},
  clear_shield = {},
  apply_stun = {},
  apply_slow = {},
  clear_controls = {},
  break_one_blade = {},
  break_all_blades = {},
  refill_blades = {},
  damage_self_half = {},
  kill_self = {},
  add_kill = {},
  give_held_item = { argKey = "itemId", enum = VALID_HELD_ITEMS },
  spawn_ice = { argKey = "kind", enum = VALID_ICE_KINDS },
  spawn_soul_orb = {},
  clear_spawned = {},
  spawn_dummy = { argKey = "preset", enum = VALID_DUMMY_PRESETS },
  spawn_dummy_batch = {
    argKey = "preset",
    enum = VALID_BATCH_PRESETS,
    intArgKey = "count",
    intMin = Config.GM_BATCH_MIN,
    intMax = Config.GM_BATCH_MAX,
  },
  dummy_action = { argKey = "op", enum = VALID_DUMMY_OPS },
  clear_dummies = {},
  reset_sandbox = {},
  ai_set_enabled = { argKey = "enabled", enum = VALID_AI_ENABLED, boolToOnOff = true },
  ai_set_target = {
    intArgKey = "count",
    intMin = 0,
    intMax = Config.AI_MAX_POPULATION or 100,
  },
  ai_clear_bots = {},
  ai_toggle_dummy_brain = {
    optionalEnums = {
      enabled = VALID_AI_TOGGLE_ENABLED,
      tier = VALID_AI_TIERS,
    },
    boolToOnOffKeys = {
      enabled = true,
    },
  },
}

local function normalize_enum_arg(val, enumSet, allowBool)
  if allowBool and type(val) == "boolean" then
    val = val and "on" or "off"
  end
  if type(val) ~= "string" or not enumSet[val] then
    return nil
  end
  return val
end

---校验客户端发来的 GM 指令载荷，禁止透传任意数值、函数、userdata 或未知键
function GmProtocol.validate_command(payload)
  if type(payload) ~= "table" then
    return false, "invalid_payload"
  end

  local action = payload.action
  if type(action) ~= "string" then
    return false, "invalid_payload"
  end

  local schema = ACTION_SCHEMA[action]
  if not schema then
    return false, "unknown_action"
  end

  local allowedArgKey = schema.argKey
  local intArgKey = schema.intArgKey
  local optionalEnums = schema.optionalEnums
  local boolToOnOffKeys = schema.boolToOnOffKeys
  for k, v in pairs(payload) do
    local optEnum = optionalEnums and optionalEnums[k] or nil
    if k ~= "action" and k ~= allowedArgKey and k ~= intArgKey and optEnum == nil then
      return false, "invalid_arg"
    end
    if k == intArgKey then
      if type(v) ~= "number" or v ~= math.floor(v) then
        return false, "invalid_arg"
      end
      if v < schema.intMin or v > schema.intMax then
        return false, "invalid_arg"
      end
    elseif k == allowedArgKey then
      if normalize_enum_arg(v, schema.enum, schema.boolToOnOff == true) == nil then
        return false, "invalid_arg"
      end
    elseif optEnum ~= nil then
      local allowBool = (boolToOnOffKeys ~= nil and boolToOnOffKeys[k] == true)
      if normalize_enum_arg(v, optEnum, allowBool) == nil then
        return false, "invalid_arg"
      end
    else
      local vt = type(v)
      if vt ~= "string" then
        return false, "invalid_arg"
      end
    end
  end

  local out = { action = action }
  if allowedArgKey then
    local normVal = normalize_enum_arg(payload[allowedArgKey], schema.enum, schema.boolToOnOff == true)
    if normVal == nil then
      return false, "invalid_arg"
    end
    out[allowedArgKey] = normVal
  end
  if intArgKey then
    local intVal = payload[intArgKey]
    if type(intVal) ~= "number" then
      return false, "invalid_arg"
    end
    out[intArgKey] = intVal
  end
  if optionalEnums then
    for optKey, optEnum in pairs(optionalEnums) do
      local rawVal = payload[optKey]
      if rawVal ~= nil then
        local allowBool = (boolToOnOffKeys ~= nil and boolToOnOffKeys[optKey] == true)
        local normVal = normalize_enum_arg(rawVal, optEnum, allowBool)
        if normVal == nil then
          return false, "invalid_arg"
        end
        out[optKey] = normVal
      end
    end
  end

  return true, out
end

-- 动作中文标签单一真源（由 PANEL_ITEMS 与扩展动作共同派生）
GmProtocol.ACTION_LABELS = {}
for _, item in ipairs(GmProtocol.PANEL_ITEMS) do
  if item.action and not GmProtocol.ACTION_LABELS[item.action] then
    GmProtocol.ACTION_LABELS[item.action] = item.label
  end
end
GmProtocol.ACTION_LABELS.reset_sandbox = "一键重置战场"
GmProtocol.ACTION_LABELS.spawn_dummy_batch = "批量铺假人"
GmProtocol.ACTION_LABELS.ai_set_enabled = "AI填房开关"
GmProtocol.ACTION_LABELS.ai_set_target = "AI目标水位"
GmProtocol.ACTION_LABELS.ai_clear_bots = "清空AI Bot"
GmProtocol.ACTION_LABELS.ai_toggle_dummy_brain = "假人AI切换"

---构造规范的 gm_ack 跨端回执载荷（禁止裸表散落发送）
function GmProtocol.build_ack(ok, action, reason, extra)
  local ack = {
    kind = GmProtocol.ACK_KIND,
    ok = (ok == true),
    action = type(action) == "string" and action or nil,
    reason = type(reason) == "string" and reason or nil,
  }
  if type(extra) == "table" then
    if type(extra.spawned) == "number" then
      ack.spawned = extra.spawned
    end
    if type(extra.requested) == "number" then
      ack.requested = extra.requested
    end
    if type(extra.target) == "number" then
      ack.target = extra.target
    end
  end
  return ack
end

---判断载荷是否为规范的 gm_ack 回执
function GmProtocol.validate_ack(payload)
  if type(payload) ~= "table" or payload.kind ~= GmProtocol.ACK_KIND then
    return false, "invalid_ack"
  end
  if type(payload.ok) ~= "boolean" then
    return false, "invalid_ack"
  end
  if payload.action ~= nil and type(payload.action) ~= "string" then
    return false, "invalid_ack"
  end
  if payload.reason ~= nil and type(payload.reason) ~= "string" then
    return false, "invalid_ack"
  end
  return true, payload
end

---快捷判断载荷是否为 gm_ack 回执
function GmProtocol.is_ack(payload)
  local ok = GmProtocol.validate_ack(payload)
  return ok
end

---统一格式化 GM 失败提示文本（ui_gm_panel 与 client/init 共用单一真源）
function GmProtocol.format_ack_error(reason)
  local key = tostring(reason or "unknown")
  return GmProtocol.ACK_REASON_LABELS[key] or key
end

return GmProtocol
