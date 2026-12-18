local Config = require("common.kernel.api").Config
local VisualAssets = require("client.ui_kit.api").VisualAssets

local Common = {}

Common.GM_DUMMY_CONTAINER_NAME = Config.GM_DUMMY_CONTAINER_NAME or "Blade100_SandboxDummies"
Common.GM_DUMMY_PREFIX = Config.GM_DUMMY_PREFIX or "__gm_dummy_"
Common.BOT_CONTAINER_NAME = Config.BOT_CONTAINER_NAME or "Blade100_Bots"
Common.BOT_USER_PREFIX = Config.BOT_USER_PREFIX or "__bot_"
Common.ATTR_DUMMY_ID = (Config.ATTRS and Config.ATTRS.DUMMY_ID) or "B_DummyId"
Common.ATTR_UNIT_ID = (Config.ATTRS and Config.ATTRS.UNIT_ID) or "B_UnitId"
Common.ATTR_IS_DUMMY = (Config.ATTRS and Config.ATTRS.IS_DUMMY) or "B_IsDummy"
Common.ATTR_IS_BOT = (Config.ATTRS and Config.ATTRS.IS_BOT) or "B_IsBot"
Common.ATTR_IS_LEADER = Config.ATTRS.IS_LEADER
Common.ATTR_DROP_REWARD_ID = (Config.ATTRS and Config.ATTRS.DROP_REWARD_ID) or "B_DropRewardId"

Common.ATTR_KEYS = {
  Config.ATTRS.ANCHOR_TIME,
  Config.ATTRS.ANCHOR_THETA,
  Config.ATTRS.OMEGA,
  Config.ATTRS.COUNT,
  Config.ATTRS.LENGTH,
  Config.ATTRS.LEVEL,
  Config.ATTRS.MASK,
  Config.ATTRS.INVULNERABLE_END,
  Config.ATTRS.PROTECTED_END,
  Config.ATTRS.STUN_END,
  Config.ATTRS.SLOW_END,
  Config.ATTRS.SPEED_BOOST_END,
  Config.ATTRS.HELD_ITEM,
  Config.ATTRS.IS_LEADER,
  Config.ATTRS.STATE,
  Config.ATTRS.REFORGE_END,
  Config.ATTRS.KILL_STREAK,
  Config.ATTRS.IS_RED_NAME,
  Config.ATTRS.BODY_RADIUS,
  Config.ATTRS.DISPLAY_NAME,
}

Common.DEFAULT_VIEWPORT_W = 1280
Common.DEFAULT_VIEWPORT_H = 720
Common.VIEW_DIST_SQ = VisualAssets.CLIENT_VIEW_DISTANCE * VisualAssets.CLIENT_VIEW_DISTANCE
Common.EMPTY_ATTRS = {}

function Common.extract_cframe_components(cf)
  if not cf then
    return nil
  end
  local okGc, getComp = pcall(function()
    return cf.GetComponents
  end)
  if okGc and type(getComp) == "function" then
    local ok, x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22 = pcall(getComp, cf)
    if ok and type(x) == "number" and type(r22) == "number" then
      return x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22
    end
  end
  if type(cf) == "table" and type(cf.x) == "number" and type(cf.r00) == "number" and type(cf.r22) == "number" then
    return cf.x, cf.y, cf.z, cf.r00, cf.r01, cf.r02, cf.r10, cf.r11, cf.r12, cf.r20, cf.r21, cf.r22
  end
  return nil
end

function Common.components_near(
  ax, ay, az, ar00, ar01, ar02, ar10, ar11, ar12, ar20, ar21, ar22,
  bx, by, bz, br00, br01, br02, br10, br11, br12, br20, br21, br22
)
  local abs = math.abs
  local eps = 1e-4
  return abs(ax - bx) <= eps and abs(ay - by) <= eps and abs(az - bz) <= eps
    and abs(ar00 - br00) <= eps and abs(ar01 - br01) <= eps and abs(ar02 - br02) <= eps
    and abs(ar10 - br10) <= eps and abs(ar11 - br11) <= eps and abs(ar12 - br12) <= eps
    and abs(ar20 - br20) <= eps and abs(ar21 - br21) <= eps and abs(ar22 - br22) <= eps
end

function Common.get_env(rawEnv)
  if rawEnv then
    return rawEnv
  end
  return {
    game = _G.game,
    Vector2 = _G.Vector2,
    Vector4 = _G.Vector4,
    Vector3 = _G.Vector3,
    CFrame = _G.CFrame,
    Color = _G.Color,
    Color3 = _G.Color3,
    Enums = _G.Enums,
    RemoteEvent = _G.RemoteEvent,
  }
end

local function raw_index(obj, key)
  return obj[key]
end
Common.raw_index = raw_index

local function raw_newindex(obj, key, val)
  obj[key] = val
end
Common.raw_newindex = raw_newindex

local function call_get_service(g, name)
  return g:GetService(name)
end
Common.call_get_service = call_get_service

function Common.read_character_prop(lp)
  return lp.Character
end

function Common.read_get_position_prop(unit)
  return unit.GetPosition
end

function Common.read_parent(unit)
  return unit.Parent
end

function Common.write_pos_prop(unit, pos)
  unit.Position = pos
end

function Common.write_effect_props(unit, duration)
  unit.Duration = duration
  unit.Visible = true
end

function Common.is_effect_unit_alive(unit)
  if unit == nil then
    return false
  end
  if type(unit) == "table" then
    if rawget(unit, "destroyed") == true then
      return false
    end
    local raw = rawget(unit, "_raw")
    if type(raw) == "table" and raw.destroyed == true then
      return false
    end
  end
  local ok, parent = pcall(Common.read_parent, unit)
  return ok and parent ~= nil
end

function Common.is_target_unit_alive(unit, hadParent)
  if unit == nil then
    return false
  end
  if type(unit) == "table" then
    if rawget(unit, "destroyed") == true then
      return false
    end
    local raw = rawget(unit, "_raw")
    if type(raw) == "table" and raw.destroyed == true then
      return false
    end
    if hadParent then
      local okP, parent = pcall(Common.read_parent, unit)
      if not okP or parent == nil then
        return false
      end
    end
    return true
  end
  local okP, parent = pcall(Common.read_parent, unit)
  return okP and parent ~= nil
end

function Common.dispose_effect_unit(unit)
  if unit == nil then
    return
  end
  Common.safe_set(unit, "Visible", false)
  Common.safe_set(unit, "EffectBindData", nil)
  local destroyFn = Common.safe_get(unit, "Destroy")
  if type(destroyFn) == "function" then
    pcall(destroyFn, unit)
  end
end

function Common.apply_effect_scale(unit, scale, vec3New)
  if unit == nil or not vec3New then
    return
  end
  local s = (type(scale) == "number" and scale > 0.0) and scale or 1.0
  Common.safe_set(unit, "Scale", vec3New(s, s, s))
end

function Common.bind_effect_to_target(unit, targetUnit, followSpec, vec3New, enumsLib)
  if unit == nil or targetUnit == nil or not vec3New then
    return false
  end
  local setBindFn = Common.safe_get(unit, "SetBindData")
  if type(setBindFn) ~= "function" then
    return false
  end
  local spec = followSpec or {}
  local offset = vec3New(spec.offsetX or 0.0, spec.offsetY or 0.5, spec.offsetZ or 0.0)
  local bindEnumTbl = Common.safe_get(enumsLib, "EffectBindType")
  local bindType = Common.resolve_enum_member(bindEnumTbl, spec.bindType or "POS", "POS")
  if bindType == nil then
    bindType = 1
  end
  local ok = pcall(setBindFn, unit, targetUnit, "", offset, bindType)
  return ok == true
end

function Common.write_vol_prop(unit, volume)
  unit.Volume = volume
end

function Common.write_speed_prop(unit, speed)
  unit.Speed = speed
end

function Common.write_playback_speed_prop(unit, speed)
  unit.PlaybackSpeed = speed
end

local function safe_get(obj, key)
  if obj == nil then
    return nil
  end
  if type(obj) == "table" and getmetatable(obj) == nil then
    return obj[key]
  end
  local ok, val = pcall(raw_index, obj, key)
  if ok then
    return val
  end
  return nil
end
Common.safe_get = safe_get

function Common.safe_set(obj, key, val)
  if not obj then
    return false
  end
  return pcall(raw_newindex, obj, key, val)
end

function Common.safe_get_attr(char, key)
  if not char or not char.GetAttribute then
    return nil
  end
  local ok, val = pcall(char.GetAttribute, char, key)
  if ok then
    return val
  end
  return nil
end

function Common.get_service_safe(g, name)
  if not g or not g.GetService then
    return nil
  end
  local ok, svc = pcall(call_get_service, g, name)
  if ok then
    return svc
  end
  return nil
end

function Common.resolve_enum_member(enumTable, requested, fallbackA, fallbackB)
  if not enumTable then
    return nil
  end
  if requested ~= nil then
    if type(requested) == "string" then
      local val = safe_get(enumTable, requested)
      if val ~= nil then
        return val
      end
    else
      return requested
    end
  end
  local a = fallbackA and safe_get(enumTable, fallbackA) or nil
  if a ~= nil then
    return a
  end
  local b = fallbackB and safe_get(enumTable, fallbackB) or nil
  if b ~= nil then
    return b
  end
  return nil
end

local function is_finite_number(v)
  return type(v) == "number" and v == v and v > -math.huge and v < math.huge
end
Common.is_finite_number = is_finite_number

local function read_xy_props(v)
  return v.x or v.X, v.y or v.Y
end
Common.read_xy_props = read_xy_props

local function read_xyz_props(v)
  return v.x or v.X, v.y or v.Y, v.z or v.Z
end
Common.read_xyz_props = read_xyz_props

function Common.call_get_device_resolution(em)
  return em:GetDeviceResolution()
end

function Common.read_vec2_positive(v)
  if not v then
    return nil, nil
  end
  local ok, x, y = pcall(read_xy_props, v)
  if ok and is_finite_number(x) and is_finite_number(y) and x > 0 and y > 0 then
    return x, y
  end
  return nil, nil
end

function Common.read_vec2_finite(v)
  if not v then
    return nil, nil
  end
  local ok, x, y = pcall(read_xy_props, v)
  if ok and is_finite_number(x) and is_finite_number(y) then
    return x, y
  end
  return nil, nil
end

function Common.read_vec3_finite(v)
  if not v then
    return nil, nil, nil
  end
  local ok, x, y, z = pcall(read_xyz_props, v)
  if ok and is_finite_number(x) and is_finite_number(y) then
    return x, y, is_finite_number(z) and z or 1.0
  end
  return nil, nil, nil
end

local function is_object_like(v)
  local t = type(v)
  return t == "table" or (t ~= "nil" and t ~= "boolean" and t ~= "number" and t ~= "string" and t ~= "function" and t ~= "thread")
end
Common.is_object_like = is_object_like

function Common.disconnect_handle(conn)
  if conn == nil then
    return
  end
  if is_object_like(conn) then
    local okGet, discFn = pcall(function()
      return conn.Disconnect or conn.disconnect
    end)
    if okGet and discFn then
      pcall(discFn, conn)
    end
  elseif type(conn) == "function" then
    pcall(conn)
  end
end

function Common.acquire_slot_map(slotMapPool)
  local n = #slotMapPool
  if n > 0 then
    local sm = slotMapPool[n]
    slotMapPool[n] = nil
    sm.maxSlot = -1
    sm.frame = 0
    return sm
  end
  return {
    f = {},
    maxSlot = -1,
    frame = 0,
  }
end

function Common.get_kind_pool(pools, kind)
  local pool = pools[kind]
  if not pool then
    pool = {}
    pools[kind] = pool
  end
  return pool
end

return Common
