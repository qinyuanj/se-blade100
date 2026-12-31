local Config = require("common.kernel.api").Config
local ProtocolApi = require("common.protocol.api")
local Protocol = ProtocolApi.Protocol
local PresentationRules = ProtocolApi.PresentationRules
local VisualAssets = require("client.ui_kit.api").VisualAssets
local Common = require("client.world_fx.adapter_common")

local VIEW_DIST_SQ = Common.VIEW_DIST_SQ
local extract_cframe_components = Common.extract_cframe_components
local components_near = Common.components_near
local write_pos_prop = Common.write_pos_prop
local safe_get = Common.safe_get
local safe_set = Common.safe_set
local resolve_enum_member = Common.resolve_enum_member
local acquire_slot_map = Common.acquire_slot_map
local get_kind_pool = Common.get_kind_pool
local is_effect_unit_alive = Common.is_effect_unit_alive
local is_target_unit_alive = Common.is_target_unit_alive
local dispose_effect_unit = Common.dispose_effect_unit
local apply_effect_scale = Common.apply_effect_scale
local bind_effect_to_target = Common.bind_effect_to_target

local VisualsPort = {}

local function dispose_render_unit_cache(cache)
  for unit in pairs(cache) do
    if unit ~= nil then
      if unit.Destroy then
        pcall(unit.Destroy, unit)
      else
        pcall(function() unit.ModelVisible = false end)
      end
    end
  end
end

function VisualsPort.create(ctx, worldBridge)
  local e = ctx.env
  local World = ctx.World
  local SceneGui = ctx.SceneGui
  local enumsLib = ctx.enumsLib
  local vec2New = ctx.vec2New
  local vec3New = ctx.vec3New
  local color3FromRGB = ctx.color3FromRGB
  local cframeLib = ctx.cframeLib
  local cframeNew = ctx.cframeNew
  local cframeLookAlong = ctx.cframeLookAlong

  local bladeStateCache = {}
  local heldStateCache = {}
  local debugMarkerStateCache = {}
  local activeRedNameBadges = {}
  local activeRedNameFrame = {}
  local activeKillCallouts = {}
  local activeKillCalloutFrame = {}
  local activeDamagedBars = {}
  local activeDamagedBarFrame = {}
  local visualFrameId = 0
  local bladePool = {}
  local activeBlades = {}
  local slotMapPool = {}
  local heldPools = {}
  local activeHeld = {}
  local activeHeldKind = {}
  local activeHeldFrame = {}
  local activeSpeedTrails = {}
  local trailDropScratch = {}
  local trailFlagScratch = {}
  local debugMarkerPool = {}
  local debugMarkerActive = {}
  local debugMarkerActiveCount = 0
  local debugMarkerUsed = 0

  local upVec = vec3New and vec3New(0, 1, 0) or nil
  local bladeRotOffset = nil
  if VisualAssets.BLADE_ROTATION_OFFSET and cframeLib and cframeLib.FromEulerAnglesXYZ then
    local rot = VisualAssets.BLADE_ROTATION_OFFSET
    bladeRotOffset = cframeLib.FromEulerAnglesXYZ(rot.x or 0, rot.y or 0, rot.z or 0)
  end

  local useFastBladeCFrame = false
  local b00, b01, b02 = 1.0, 0.0, 0.0
  local b10, b11, b12 = 0.0, 1.0, 0.0
  local b20, b21, b22 = 0.0, 0.0, 1.0
  if cframeNew and cframeLookAlong and vec3New then
    local hasOffsetMatrix = true
    if bladeRotOffset ~= nil then
      local _, _, _, r00, r01, r02, r10, r11, r12, r20, r21, r22 = extract_cframe_components(bladeRotOffset)
      if r00 ~= nil then
        b00, b01, b02 = r00, r01, r02
        b10, b11, b12 = r10, r11, r12
        b20, b21, b22 = r20, r21, r22
      else
        hasOffsetMatrix = false
      end
    end
    if hasOffsetMatrix then
      local okProbe, matched = pcall(function()
        local tx, ty, tz = 1.0, 2.0, 3.0
        local dx, dz = 0.6, 0.8
        local refCf = cframeLookAlong(vec3New(tx, ty, tz), vec3New(dx, 0.0, dz), upVec)
        if bladeRotOffset ~= nil then
          refCf = refCf * bladeRotOffset
        end
        local fastCf = cframeNew(
          tx, ty, tz,
          -dz * b00 - dx * b20, -dz * b01 - dx * b21, -dz * b02 - dx * b22,
          b10, b11, b12,
          dx * b00 - dz * b20, dx * b01 - dz * b21, dx * b02 - dz * b22
        )
        local rx, ry, rz, rr00, rr01, rr02, rr10, rr11, rr12, rr20, rr21, rr22 = extract_cframe_components(refCf)
        local fx, fy, fz, fr00, fr01, fr02, fr10, fr11, fr12, fr20, fr21, fr22 = extract_cframe_components(fastCf)
        if rx == nil or fx == nil then
          return false
        end
        return components_near(
          rx, ry, rz, rr00, rr01, rr02, rr10, rr11, rr12, rr20, rr21, rr22,
          fx, fy, fz, fr00, fr01, fr02, fr10, fr11, fr12, fr20, fr21, fr22
        )
      end)
      if okProbe and matched then
        useFastBladeCFrame = true
      end
    end
  end

  local useFastHeldCFrame = false
  if cframeNew and vec3New then
    local okHeld, matched = pcall(function()
      local refCf = cframeNew(vec3New(1.0, 2.0, 3.0))
      local fastCf = cframeNew(1.0, 2.0, 3.0)
      local rx, ry, rz, rr00, rr01, rr02, rr10, rr11, rr12, rr20, rr21, rr22 = extract_cframe_components(refCf)
      local fx, fy, fz, fr00, fr01, fr02, fr10, fr11, fr12, fr20, fr21, fr22 = extract_cframe_components(fastCf)
      if rx == nil or fx == nil then
        return false
      end
      return components_near(
        rx, ry, rz, rr00, rr01, rr02, rr10, rr11, rr12, rr20, rr21, rr22,
        fx, fy, fz, fr00, fr01, fr02, fr10, fr11, fr12, fr20, fr21, fr22
      )
    end)
    if okHeld and matched then
      useFastHeldCFrame = true
    end
  end

  local isDefaultBladeRot = false
  if useFastBladeCFrame then
    local abs = math.abs
    if abs(b00) < 1e-6 and abs(b01 + 1.0) < 1e-6 and abs(b02) < 1e-6
      and abs(b10) < 1e-6 and abs(b11) < 1e-6 and abs(b12 + 1.0) < 1e-6
      and abs(b20 - 1.0) < 1e-6 and abs(b21) < 1e-6 and abs(b22) < 1e-6 then
      isDefaultBladeRot = true
    end
  end

  local bladeBaseRenderLen = VisualAssets.BLADE_BASE_RENDER_LENGTH
  local bladeRenderHeight = VisualAssets.BLADE_RENDER_HEIGHT
  local bladeRenderThickness = VisualAssets.BLADE_RENDER_THICKNESS

  local function create_blade_unit()
    if ctx.hostDisposed or not World or not World.CreateUnit then
      return nil
    end
    local props = {
      ModelVisible = false,
      CastShadow = false,
    }
    if VisualAssets.BLADE_RENDER_MESH_ID and VisualAssets.BLADE_RENDER_MESH_ID ~= "" then
      props.RenderMeshId = VisualAssets.BLADE_RENDER_MESH_ID
    end
    if VisualAssets.BLADE_RENDER_SKIN_ID and VisualAssets.BLADE_RENDER_SKIN_ID ~= "" then
      props.SkinId = VisualAssets.BLADE_RENDER_SKIN_ID
    end
    local unit = World:CreateUnit("RenderUnit", props)
    if unit ~= nil then
      bladeStateCache[unit] = { visible = false }
    end
    return unit
  end

  local function update_blade_unit(unit, rootX, rootY, rootZ, dirX, dirZ, len, thickScale, r, gVal, b)
    local cache = bladeStateCache[unit]
    if not cache then
      cache = {}
      bladeStateCache[unit] = cache
    end
    if cache.visible ~= true then
      unit.ModelVisible = true
      cache.visible = true
    end
    if cache.length ~= len or cache.thickScale ~= thickScale then
      unit.Scale = vec3New(
        bladeRenderHeight,
        len / bladeBaseRenderLen,
        bladeRenderThickness * thickScale
      )
      cache.length = len
      cache.thickScale = thickScale
    end
    if color3FromRGB and r ~= nil and (cache.r ~= r or cache.g ~= gVal or cache.b ~= b) then
      unit.ModelColor1 = color3FromRGB(r, gVal, b)
      cache.r, cache.g, cache.b = r, gVal, b
    end
    if isDefaultBladeRot then
      unit:PivotTo(cframeNew(
        rootX, rootY, rootZ,
        -dirX, dirZ, 0.0,
        0.0, 0.0, -1.0,
        -dirZ, -dirX, 0.0
      ))
    elseif useFastBladeCFrame then
      unit:PivotTo(cframeNew(
        rootX, rootY, rootZ,
        -dirZ * b00 - dirX * b20, -dirZ * b01 - dirX * b21, -dirZ * b02 - dirX * b22,
        b10, b11, b12,
        dirX * b00 - dirZ * b20, dirX * b01 - dirZ * b21, dirX * b02 - dirZ * b22
      ))
    else
      local cf = cframeLookAlong(vec3New(rootX, rootY, rootZ), vec3New(dirX, 0, dirZ), upVec or vec3New(0, 1, 0))
      if bladeRotOffset ~= nil then
        cf = cf * bladeRotOffset
      end
      unit:PivotTo(cf)
    end
  end

  local function hide_blade_unit(unit)
    local cache = bladeStateCache[unit]
    if cache then
      cache.visible = false
    end
    unit.ModelVisible = false
  end

  local function recycle_blade_slot_map(slots)
    local maxSlot = slots.maxSlot
    for s = 0, maxSlot do
      local unit = slots[s]
      if unit ~= nil then
        hide_blade_unit(unit)
        bladePool[#bladePool + 1] = unit
        slots[s] = nil
      end
    end
    slots.maxSlot = -1
    slots.frame = 0
    slotMapPool[#slotMapPool + 1] = slots
  end

  local heldRotOffsetByItem = {}
  local canMulHeldCFrame = false
  if cframeNew and vec3New and cframeLib and cframeLib.FromEulerAnglesXYZ then
    local okMul = pcall(function()
      local base = useFastHeldCFrame and cframeNew(1.0, 2.0, 3.0) or cframeNew(vec3New(1.0, 2.0, 3.0))
      local rot = cframeLib.FromEulerAnglesXYZ(-math.pi / 2, 0.0, 0.0)
      local combined = base * rot
      return combined ~= nil
    end)
    if okMul then
      canMulHeldCFrame = true
      for itemKey, cfg in pairs(VisualAssets.HELD_ITEM_VISUALS or {}) do
        if cfg and Protocol.is_nonzero_vec3(cfg.rotationOffset) then
          local rot = cfg.rotationOffset
          heldRotOffsetByItem[itemKey] = cframeLib.FromEulerAnglesXYZ(rot.x or 0.0, rot.y or 0.0, rot.z or 0.0)
        end
      end
    end
  end

  local function create_held_unit(itemId)
    if ctx.hostDisposed or not World or not World.CreateUnit or not vec3New then
      return nil
    end
    local cfg = itemId and VisualAssets.HELD_ITEM_VISUALS and VisualAssets.HELD_ITEM_VISUALS[itemId] or nil
    local scale = (cfg and cfg.scale) or VisualAssets.HELD_ITEM_SCALE
    local props = {
      ModelVisible = false,
      CastShadow = false,
      Scale = vec3New(scale, scale, scale),
    }
    if cfg and cfg.meshId and cfg.meshId ~= "" then
      props.RenderMeshId = cfg.meshId
    end
    if cfg and cfg.skinId and cfg.skinId ~= "" then
      props.SkinId = cfg.skinId
    end
    local unit = World:CreateUnit("RenderUnit", props)
    if unit ~= nil then
      if color3FromRGB and cfg then
        unit.ModelColor1 = color3FromRGB(cfg.r, cfg.g, cfg.b)
      end
      heldStateCache[unit] = { visible = false, itemId = itemId }
    end
    return unit
  end

  local function update_held_unit(unit, x, y, z, itemId)
    local cache = heldStateCache[unit]
    if not cache then
      cache = {}
      heldStateCache[unit] = cache
    end
    if cache.visible ~= true then
      unit.ModelVisible = true
      cache.visible = true
    end
    local cf = useFastHeldCFrame and cframeNew(x, y, z) or cframeNew(vec3New(x, y, z))
    if canMulHeldCFrame and itemId ~= nil then
      local rotCf = heldRotOffsetByItem[itemId]
      if rotCf ~= nil then
        cf = cf * rotCf
      end
    end
    unit:PivotTo(cf)
  end

  local function hide_held_unit(unit)
    local cache = heldStateCache[unit]
    if cache then
      cache.visible = false
    end
    unit.ModelVisible = false
  end

  local speedBoostFxCfg = VisualAssets.FX_ASSETS
    and VisualAssets.FX_ASSETS.held_item_used
    and VisualAssets.FX_ASSETS.held_item_used.SpeedBoost
  local speedTrailEffectId = (speedBoostFxCfg and speedBoostFxCfg.trailEffectId) or "official://effect/1986"
  local speedTrailFollow = (speedBoostFxCfg and speedBoostFxCfg.trailFollow) or {
    offsetX = 0.0,
    offsetY = 0.5,
    offsetZ = 0.0,
    scale = 1.0,
    bindType = "POS",
  }

  local function drop_speed_trail(userId)
    local rec = activeSpeedTrails[userId]
    if rec == nil then
      return
    end
    if ctx.is_dock_alive("followed_fx") then
      ctx.drop_dock("followed_fx", rec.key)
    else
      activeSpeedTrails[userId] = nil
      dispose_effect_unit(rec.unit)
    end
  end

  if ctx.on_target_invalidated then
    ctx.on_target_invalidated(function(userId, oldUnit)
      if userId ~= nil then
        local rec = activeSpeedTrails[userId]
        if rec ~= nil and (oldUnit == nil or rec.targetUnit == oldUnit) then
          drop_speed_trail(userId)
        end
      end
      if oldUnit ~= nil then
        local n = 0
        for uid, rec in pairs(activeSpeedTrails) do
          if rec.targetUnit == oldUnit then
            n = n + 1
            trailDropScratch[n] = uid
          end
        end
        for i = 1, n do
          local uid = trailDropScratch[i]
          trailDropScratch[i] = nil
          drop_speed_trail(uid)
        end
      end
    end)
  end

  local function create_speed_trail_unit(targetUnit, x, y, z)
    if ctx.hostDisposed or not World or not World.CreateUnit or not vec3New or not speedTrailEffectId or speedTrailEffectId == "" then
      return nil
    end
    local props = {
      EffectId = speedTrailEffectId,
      Position = vec3New(x, y, z),
      Duration = -1.0,
      ForceLoop = true,
      Visible = true,
      IsMute = true,
    }
    if targetUnit ~= nil then
      props.Parent = targetUnit
    end
    local ok, created = pcall(World.CreateUnit, World, "EffectUnit", props)
    if not ok or not created then
      return nil
    end
    apply_effect_scale(created, speedTrailFollow.scale, vec3New)
    if targetUnit ~= nil then
      bind_effect_to_target(created, targetUnit, speedTrailFollow, vec3New, enumsLib)
    end
    return created
  end

  local function create_debug_marker_unit()
    if ctx.hostDisposed or not World or not World.CreateUnit then
      return nil
    end
    local unit = World:CreateUnit("RenderUnit", {
      ModelVisible = false,
      CastShadow = false,
      ModelAlpha = 0.65,
    })
    if unit ~= nil then
      debugMarkerStateCache[unit] = { visible = false }
    end
    return unit
  end

  local function update_debug_marker_unit(unit, x, y, z, sx, sy, sz, r, gVal, b)
    if unit == nil then
      return
    end
    local cache = debugMarkerStateCache[unit]
    if not cache then
      cache = {}
      debugMarkerStateCache[unit] = cache
    end
    if cache.visible ~= true then
      unit.ModelVisible = true
      cache.visible = true
    end
    if vec3New and (cache.sx ~= sx or cache.sy ~= sy or cache.sz ~= sz) then
      unit.Scale = vec3New(sx, sy, sz)
      cache.sx, cache.sy, cache.sz = sx, sy, sz
    end
    if color3FromRGB and r ~= nil and (cache.r ~= r or cache.g ~= gVal or cache.b ~= b) then
      unit.ModelColor1 = color3FromRGB(r, gVal, b)
      cache.r, cache.g, cache.b = r, gVal, b
    end
    if useFastHeldCFrame then
      unit:PivotTo(cframeNew(x, y, z))
    elseif cframeNew and vec3New then
      unit:PivotTo(cframeNew(vec3New(x, y, z)))
    end
  end

  local function hide_debug_marker_unit(unit)
    if unit == nil then
      return
    end
    local cache = debugMarkerStateCache[unit]
    if cache then
      cache.visible = false
    end
    unit.ModelVisible = false
  end

  local function destroy_scene_badge_record(rec)
    if not rec then
      return
    end
    local label = rec.label
    if label then
      safe_set(label, "Visible", false)
      if safe_get(label, "RemoveFromParent") then
        pcall(label.RemoveFromParent, label)
      end
      if safe_get(label, "Destroy") then
        pcall(label.Destroy, label)
      end
    end
    local root = rec.root
    if root then
      safe_set(root, "Visible", false)
      if safe_get(root, "RemoveFromParent") then
        pcall(root.RemoveFromParent, root)
      end
      if safe_get(root, "Destroy") then
        pcall(root.Destroy, root)
      elseif safe_get(root, "Release") then
        pcall(root.Release, root)
      end
    end
  end

  local function remove_scene_badge(activeMap, frameMap, userId)
    local rec = activeMap[userId]
    if not rec then
      return
    end
    activeMap[userId] = nil
    frameMap[userId] = nil
    destroy_scene_badge_record(rec)
  end

  local function remove_red_name_badge(userId)
    remove_scene_badge(activeRedNameBadges, activeRedNameFrame, userId)
  end

  local function remove_kill_callout(userId)
    remove_scene_badge(activeKillCallouts, activeKillCalloutFrame, userId)
  end

  local function destroy_damaged_bar_record(rec)
    if not rec then
      return
    end
    if rec.fill then
      safe_set(rec.fill, "Visible", false)
    end
    if rec.bg then
      safe_set(rec.bg, "Visible", false)
    end
    if rec.root then
      safe_set(rec.root, "Visible", false)
    end
    local function destroy_child(child)
      if child then
        if safe_get(child, "RemoveFromParent") then
          pcall(child.RemoveFromParent, child)
        end
        if safe_get(child, "Destroy") then
          pcall(child.Destroy, child)
        end
      end
    end
    destroy_child(rec.fill)
    destroy_child(rec.bg)
    local root = rec.root
    if root then
      if safe_get(root, "RemoveFromParent") then
        pcall(root.RemoveFromParent, root)
      end
      if safe_get(root, "Destroy") then
        pcall(root.Destroy, root)
      end
    end
  end

  local function remove_damaged_bar(userId)
    local rec = activeDamagedBars[userId]
    if not rec then
      return
    end
    activeDamagedBars[userId] = nil
    activeDamagedBarFrame[userId] = nil
    destroy_damaged_bar_record(rec)
  end

  if ctx.on_target_invalidated then
    local badgeDropScratch = {}
    local function drop_invalidated_badges(activeMap, removeFn, userId, oldUnit)
      if userId ~= nil then
        local rec = activeMap[userId]
        if rec ~= nil and (oldUnit == nil or rec.unit == oldUnit) then
          removeFn(userId)
        end
      end
      if oldUnit ~= nil then
        local n = 0
        for uid, rec in pairs(activeMap) do
          if rec.unit == oldUnit then
            n = n + 1
            badgeDropScratch[n] = uid
          end
        end
        for i = 1, n do
          local uid = badgeDropScratch[i]
          badgeDropScratch[i] = nil
          removeFn(uid)
        end
      end
    end
    ctx.on_target_invalidated(function(userId, oldUnit)
      drop_invalidated_badges(activeRedNameBadges, remove_red_name_badge, userId, oldUnit)
      drop_invalidated_badges(activeKillCallouts, remove_kill_callout, userId, oldUnit)
      drop_invalidated_badges(activeDamagedBars, remove_damaged_bar, userId, oldUnit)
    end)
  end

  local redNameBadgeChannel = {
    active = activeRedNameBadges,
    frame = activeRedNameFrame,
    remove = remove_red_name_badge,
    labelName = "RedNameBadgeText",
  }

  local killCalloutChannel = {
    active = activeKillCallouts,
    frame = activeKillCalloutFrame,
    remove = remove_kill_callout,
    labelName = "KillCalloutText",
  }

  local function sync_scene_text_badge(channel, userId, spec)
    if ctx.hostDisposed or not SceneGui or not World or not World.CreateUnit or not vec3New then
      return false
    end
    local char = worldBridge.get_target_unit(userId)
    if not char then
      channel.remove(userId)
      return false
    end

    local text = spec.text
    local fontSize = spec.fontSize
    local offsetY = spec.offsetY
    local width = spec.width
    local height = spec.height
    local textColorSpec = spec.textColor
    local outlineColorSpec = spec.outlineColor
    local outlineWidth = spec.outlineWidth or 2
    local activeMap = channel.active
    local frameMap = channel.frame
    local labelName = channel.labelName

    local tr = (textColorSpec and textColorSpec.r) or 255
    local tg = (textColorSpec and textColorSpec.g) or 255
    local tb = (textColorSpec and textColorSpec.b) or 255
    local ta = (textColorSpec and textColorSpec.a) or 255
    local or_ = (outlineColorSpec and outlineColorSpec.r) or 16
    local og = (outlineColorSpec and outlineColorSpec.g) or 18
    local ob = (outlineColorSpec and outlineColorSpec.b) or 24
    local oa = (outlineColorSpec and outlineColorSpec.a) or 255

    local rec = activeMap[userId]
    if rec and rec.unit ~= char then
      channel.remove(userId)
      rec = nil
    end

    local function make_color(r, g, b, a)
      return (e.Color and e.Color.New) and e.Color.New(r, g, b, a) or { r = r, g = g, b = b, a = a }
    end

    if not rec then
      local okRoot, root = pcall(
        SceneGui.CreateSceneNodeAttachUnit,
        SceneGui,
        char,
        "",
        vec3New(0.0, offsetY, 0.0),
        true,
        { MaxVisibleDistance = VisualAssets.CLIENT_VIEW_DISTANCE }
      )
      if not okRoot or not root then
        return false
      end

      local textColor = make_color(tr, tg, tb, ta)
      local outlineColor = make_color(or_, og, ob, oa)
      local size = vec2New and vec2New(width, height) or { x = width, y = height }

      local labelProps = {
        Parent = root,
        Name = labelName,
        Text = text,
        TextColor = textColor,
        FontSize = fontSize,
        Size = size,
        OutlineEnabled = true,
        OutlineWidth = outlineWidth,
        OutlineColor = outlineColor,
      }
      if vec2New then
        labelProps.Anchor = vec2New(0.5, 0.5)
      end
      local hCenter = resolve_enum_member(safe_get(enumsLib, "EUITextHorizontalAlignment"), "Center")
      if hCenter ~= nil then
        labelProps.TextHorizontalAlignment = hCenter
      end
      local vCenter = resolve_enum_member(safe_get(enumsLib, "EUITextVerticalAlignment"), "Center")
      if vCenter ~= nil then
        labelProps.TextVerticalAlignment = vCenter
      end

      local okLabel, label = pcall(World.CreateUnit, World, "EUITextLabel", labelProps)
      if not okLabel or not label then
        destroy_scene_badge_record({ root = root })
        return false
      end

      rec = {
        root = root,
        label = label,
        unit = char,
        offsetY = offsetY,
        text = text,
        fontSize = fontSize,
        width = width,
        height = height,
        tr = tr,
        tg = tg,
        tb = tb,
        ta = ta,
        or_ = or_,
        og = og,
        ob = ob,
        oa = oa,
        outlineWidth = outlineWidth,
      }
      activeMap[userId] = rec
    else
      if rec.text ~= text then
        safe_set(rec.label, "Text", text)
        rec.text = text
      end
      if rec.fontSize ~= fontSize then
        safe_set(rec.label, "FontSize", fontSize)
        rec.fontSize = fontSize
      end
      if rec.width ~= width or rec.height ~= height then
        local size = vec2New and vec2New(width, height) or { x = width, y = height }
        safe_set(rec.label, "Size", size)
        rec.width = width
        rec.height = height
      end
      if rec.tr ~= tr or rec.tg ~= tg or rec.tb ~= tb or rec.ta ~= ta then
        safe_set(rec.label, "TextColor", make_color(tr, tg, tb, ta))
        rec.tr, rec.tg, rec.tb, rec.ta = tr, tg, tb, ta
      end
      if rec.or_ ~= or_ or rec.og ~= og or rec.ob ~= ob or rec.oa ~= oa then
        safe_set(rec.label, "OutlineColor", make_color(or_, og, ob, oa))
        rec.or_, rec.og, rec.ob, rec.oa = or_, og, ob, oa
      end
      if rec.outlineWidth ~= outlineWidth then
        safe_set(rec.label, "OutlineWidth", outlineWidth)
        rec.outlineWidth = outlineWidth
      end
      if rec.offsetY ~= offsetY then
        safe_set(rec.root, "Position", vec3New(0.0, offsetY, 0.0))
        rec.offsetY = offsetY
      end
    end

    frameMap[userId] = visualFrameId
    return true
  end

  local visuals = {}

  function visuals.begin_frame()
    visualFrameId = visualFrameId + 1
    debugMarkerUsed = 0
  end

  function visuals.sync_blade(userId, slot, rootX, rootY, rootZ, dirX, dirZ, len, thickScale, r, gVal, b)
    local slots = activeBlades[userId]
    if slots == nil then
      slots = acquire_slot_map(slotMapPool)
      activeBlades[userId] = slots
    end
    slots.frame = visualFrameId
    local unit = slots[slot]
    if unit == nil then
      local pn = #bladePool
      if pn > 0 then
        unit = bladePool[pn]
        bladePool[pn] = nil
      else
        unit = create_blade_unit()
      end
      if unit == nil then
        return
      end
      slots[slot] = unit
      if slot > slots.maxSlot then
        slots.maxSlot = slot
      end
    end
    slots.f[slot] = visualFrameId
    update_blade_unit(unit, rootX, rootY, rootZ, dirX, dirZ, len, thickScale, r, gVal, b)
  end

  function visuals.sync_held_item(userId, itemId, x, y, z)
    local heldUnit = activeHeld[userId]
    if heldUnit ~= nil and activeHeldKind[userId] ~= itemId then
      hide_held_unit(heldUnit)
      local oldPool = get_kind_pool(heldPools, activeHeldKind[userId] or "_default")
      oldPool[#oldPool + 1] = heldUnit
      heldUnit = nil
    end
    if heldUnit == nil then
      local kindPool = get_kind_pool(heldPools, itemId)
      local pn = #kindPool
      if pn > 0 then
        heldUnit = kindPool[pn]
        kindPool[pn] = nil
      else
        heldUnit = create_held_unit(itemId)
      end
      if heldUnit == nil then
        return
      end
      activeHeld[userId] = heldUnit
      activeHeldKind[userId] = itemId
    end
    activeHeldFrame[userId] = visualFrameId
    update_held_unit(heldUnit, x, y, z, itemId)
  end

  function visuals.drop_speed_boost_trail(userId)
    drop_speed_trail(userId)
  end

  function visuals.sync_speed_boost_trail(userId, x, y, z)
    if ctx.hostDisposed or not ctx.is_dock_alive("followed_fx") then
      return
    end
    local targetUnit = worldBridge.get_target_unit(userId)
    if worldBridge.get_target_attrs then
      local attrs = worldBridge.get_target_attrs(userId, targetUnit)
      local gate = ctx.eventGate
      local tNow = worldBridge.get_server_time and worldBridge.get_server_time() or 0.0
      local flags = nil
      if gate ~= nil and gate.resolve_state_flags then
        flags = gate.resolve_state_flags(userId, attrs, tNow, trailFlagScratch)
      elseif attrs ~= nil then
        flags = PresentationRules.extract_state_flags(attrs, tNow, trailFlagScratch)
      end
      if flags ~= nil then
        if PresentationRules.is_followed_fx_purged("speed_boost_trail", flags) then
          drop_speed_trail(userId)
          return
        end
      end
    end
    local rec = activeSpeedTrails[userId]
    if rec ~= nil then
      local valid = is_effect_unit_alive(rec.unit) and rec.targetUnit == targetUnit
      if valid and rec.targetUnit ~= nil then
        valid = is_target_unit_alive(rec.targetUnit, rec.targetHadParent)
      end
      if valid then
        rec.frame = visualFrameId
        if rec.targetUnit == nil and vec3New then
          pcall(write_pos_prop, rec.unit, vec3New(x, y, z))
        end
        return
      end
      drop_speed_trail(userId)
    end

    local unit = create_speed_trail_unit(targetUnit, x, y, z)
    if unit == nil then
      return
    end
    local dockKey = "trail:" .. tostring(userId)
    local record = {
      key = dockKey,
      unit = unit,
      targetUnit = targetUnit,
      targetHadParent = (targetUnit ~= nil and safe_get(targetUnit, "Parent") ~= nil),
      frame = visualFrameId,
    }
    local mounted = ctx.mount_dock("followed_fx", dockKey, "SpeedTrail:" .. tostring(userId), function(epoch)
      epoch.on_cleanup(function()
        if activeSpeedTrails[userId] == record then
          activeSpeedTrails[userId] = nil
        end
        dispose_effect_unit(unit)
      end)
    end)
    if not mounted then
      dispose_effect_unit(unit)
      return
    end
    activeSpeedTrails[userId] = record
  end

  function visuals.sync_red_name_badge(userId, displayName, killStreak, isRedName)
    local cfg = (isRedName ~= false) and VisualAssets.RED_NAME_BADGE or VisualAssets.KILL_STREAK_BADGE
    local streak = math.floor(tonumber(killStreak) or 0)
    local name = tostring(displayName or userId)
    local text = (streak >= 1) and string.format("%s [%d]", name, streak) or name
    return sync_scene_text_badge(redNameBadgeChannel, userId, {
      text = text,
      fontSize = cfg.fontSize,
      offsetY = cfg.offsetY,
      width = cfg.width,
      height = cfg.height,
      textColor = cfg.textColor,
      outlineColor = cfg.outlineColor,
      outlineWidth = cfg.outlineWidth,
    })
  end

  function visuals.sync_kill_callout(userId, text, fontSize, isRedName)
    local cfg = VisualAssets.KILL_CALLOUT
    return sync_scene_text_badge(killCalloutChannel, userId, {
      text = tostring(text or cfg.singleKillText),
      fontSize = math.floor(tonumber(fontSize) or cfg.singleKillFontSize),
      offsetY = (isRedName == true) and cfg.redNameOffsetY or cfg.offsetY,
      width = cfg.width,
      height = cfg.height,
      textColor = cfg.textColor,
      outlineColor = cfg.outlineColor,
      outlineWidth = cfg.outlineWidth,
    })
  end

  function visuals.sync_damaged_bar(userId, ratio, opacity)
    if ctx.hostDisposed or not SceneGui or not World or not World.CreateUnit or not vec3New or not vec2New then
      return false
    end
    local char = worldBridge.get_target_unit(userId)
    if not char then
      remove_damaged_bar(userId)
      return false
    end

    local cfg = VisualAssets.DAMAGED_BAR
    local r = tonumber(ratio) or 0
    local a = tonumber(opacity) or 0
    if r < 0 then r = 0 elseif r > 1 then r = 1 end
    if a <= 0 then
      remove_damaged_bar(userId)
      return false
    elseif a > 1 then
      a = 1
    end

    local rec = activeDamagedBars[userId]
    if rec and rec.unit ~= char then
      remove_damaged_bar(userId)
      rec = nil
    end

    local function make_color(spec)
      return (e.Color and e.Color.New)
        and e.Color.New(spec.r, spec.g, spec.b, spec.a or 255)
        or { r = spec.r, g = spec.g, b = spec.b, a = spec.a or 255 }
    end

    if not rec then
      local okRoot, root = pcall(
        SceneGui.CreateSceneNodeAttachUnit,
        SceneGui,
        char,
        "",
        vec3New(0.0, cfg.offsetY, 0.0),
        true,
        { MaxVisibleDistance = VisualAssets.CLIENT_VIEW_DISTANCE }
      )
      if not okRoot or not root then
        return false
      end

      local bgW = cfg.width + cfg.borderWidth * 2
      local bgH = cfg.height + cfg.borderWidth * 2
      local function create_img(name, ax, ay, px, w, h, color, zOrder)
        local ok, img = pcall(World.CreateUnit, World, "EUIImage", {
          Parent = root,
          Name = name,
          Image = cfg.image,
          Color = make_color(color),
          Anchor = vec2New(ax, ay),
          Position = vec2New(px, 0.0),
          Size = vec2New(w, h),
          Opacity = a,
          Visible = true,
          LocalZOrder = zOrder,
          TouchEnabled = false,
        })
        if ok and img then
          return img
        end
        return nil
      end

      local bg = create_img("DamagedBarBg", 0.5, 0.5, 0.0, bgW, bgH, cfg.bgColor, 1)
      local fill = bg and create_img("DamagedBarFill", 0.0, 0.5, -cfg.width * 0.5, cfg.width * r, cfg.height, cfg.fillColor, 2) or nil
      if not bg or not fill then
        destroy_damaged_bar_record({ root = root, bg = bg, fill = fill })
        return false
      end

      rec = {
        root = root,
        bg = bg,
        fill = fill,
        unit = char,
        offsetY = cfg.offsetY,
        fillW = cfg.width * r,
        fillVisible = r > 0,
        opacity = a,
      }
      activeDamagedBars[userId] = rec
    else
      local fillW = cfg.width * r
      if math.abs((rec.fillW or -1) - fillW) > 1e-6 then
        safe_set(rec.fill, "Size", vec2New(fillW, cfg.height))
        rec.fillW = fillW
      end
      local fillVisible = r > 0
      if rec.fillVisible ~= fillVisible then
        safe_set(rec.fill, "Visible", fillVisible)
        rec.fillVisible = fillVisible
      end
      if math.abs((rec.opacity or -1) - a) > 1e-4 then
        safe_set(rec.bg, "Opacity", a)
        safe_set(rec.fill, "Opacity", a)
        rec.opacity = a
      end
    end

    activeDamagedBarFrame[userId] = visualFrameId
    return true
  end

  function visuals.remove_damaged_bar(userId)
    remove_damaged_bar(userId)
  end

  function visuals.sync_debug_marker(x, y, z, sx, sy, sz, r, gVal, b)
    debugMarkerUsed = debugMarkerUsed + 1
    local unit = debugMarkerActive[debugMarkerUsed]
    if unit == nil then
      local pn = #debugMarkerPool
      if pn > 0 then
        unit = debugMarkerPool[pn]
        debugMarkerPool[pn] = nil
      else
        unit = create_debug_marker_unit()
      end
      if unit == nil then
        debugMarkerUsed = debugMarkerUsed - 1
        return
      end
      debugMarkerActive[debugMarkerUsed] = unit
    end
    update_debug_marker_unit(unit, x, y, z, sx, sy, sz, r, gVal, b)
  end

  function visuals.clear_debug_markers()
    for i = 1, debugMarkerActiveCount do
      local unit = debugMarkerActive[i]
      if unit ~= nil then
        hide_debug_marker_unit(unit)
        debugMarkerPool[#debugMarkerPool + 1] = unit
        debugMarkerActive[i] = nil
      end
    end
    debugMarkerActiveCount = 0
    debugMarkerUsed = 0
  end

  function visuals.apply_fresnel(userId, mode)
    local char = worldBridge.get_target_unit(userId)
    if not char or not char.EnableFresnelEffect then
      return
    end
    local spec = Protocol.fresnel_spec(mode)
    local c = spec.color or {}
    local r = math.floor(c.r or 255)
    local gVal = math.floor(c.g or 255)
    local b = math.floor(c.b or 255)
    local rgb = r * 65536 + gVal * 256 + b
    pcall(char.EnableFresnelEffect, char, spec.scale, rgb, spec.intensity)
  end

  function visuals.apply_ice_scale(iceId, scaleX, scaleY, scaleZ)
    if iceId == nil then
      return
    end
    local unit = worldBridge.get_ice_unit(tostring(iceId))
    if not unit or not vec3New then
      return
    end
    local nextScale = vec3New(scaleX, scaleY, scaleZ)
    if type(unit) == "table" and getmetatable(unit) == nil then
      unit.Scale = nextScale
    else
      safe_set(unit, "Scale", nextScale)
    end
  end

  local fromEulerXYZ = cframeLib and cframeLib.FromEulerAnglesXYZ or nil
  local composeYawRest = Protocol.compose_yaw_rest_components
  local fastYawSign = nil
  local fastRestSupported = false
  if cframeNew and fromEulerXYZ then
    local okYaw = pcall(function()
      local probeYaw = 0.7
      local c, s = math.cos(probeYaw), math.sin(probeYaw)
      local refCf = cframeNew(1.0, 2.0, 3.0) * fromEulerXYZ(0.0, probeYaw, 0.0)
      local rx, ry, rz, rr00, rr01, rr02, rr10, rr11, rr12, rr20, rr21, rr22 = extract_cframe_components(refCf)
      if rx == nil then
        return
      end
      for _, sign in ipairs({ 1.0, -1.0 }) do
        local fastCf = cframeNew(1.0, 2.0, 3.0, c, 0.0, sign * s, 0.0, 1.0, 0.0, -sign * s, 0.0, c)
        local fx, fy, fz, fr00, fr01, fr02, fr10, fr11, fr12, fr20, fr21, fr22 = extract_cframe_components(fastCf)
        if fx ~= nil and components_near(
          rx, ry, rz, rr00, rr01, rr02, rr10, rr11, rr12, rr20, rr21, rr22,
          fx, fy, fz, fr00, fr01, fr02, fr10, fr11, fr12, fr20, fr21, fr22
        ) then
          fastYawSign = sign
          break
        end
      end
      if fastYawSign ~= nil and composeYawRest then
        local probeRest = fromEulerXYZ(0.3, 0.5, -0.7)
        local _, _, _, a00, a01, a02, a10, a11, a12, a20, a21, a22 = extract_cframe_components(probeRest)
        if a00 ~= nil then
          local refRestCf = cframeNew(1.0, 2.0, 3.0) * fromEulerXYZ(0.0, probeYaw, 0.0) * probeRest * cframeNew(-0.2, -0.4, -0.6)
          local rrx, rry, rrz, rm00, rm01, rm02, rm10, rm11, rm12, rm20, rm21, rm22 = extract_cframe_components(refRestCf)
          local tx, ty, tz, fm00, fm01, fm02, fm10, fm11, fm12, fm20, fm21, fm22 = composeYawRest(
            1.0, 2.0, 3.0, probeYaw, fastYawSign,
            a00, a01, a02, a10, a11, a12, a20, a21, a22,
            0.2, 0.4, 0.6
          )
          local fastRestCf = cframeNew(tx, ty, tz, fm00, fm01, fm02, fm10, fm11, fm12, fm20, fm21, fm22)
          local ffx, ffy, ffz, f00, f01, f02, f10, f11, f12, f20, f21, f22 = extract_cframe_components(fastRestCf)
          if rrx ~= nil and ffx ~= nil and components_near(
            rrx, rry, rrz, rm00, rm01, rm02, rm10, rm11, rm12, rm20, rm21, rm22,
            ffx, ffy, ffz, f00, f01, f02, f10, f11, f12, f20, f21, f22
          ) then
            fastRestSupported = true
          end
        end
      end
    end)
    if not okYaw then
      fastYawSign = nil
      fastRestSupported = false
    end
  end

  local dropRestPoseCache = {}
  local function resolve_drop_rest_pose(rewardId)
    if not rewardId or rewardId == "" then
      return nil
    end
    local cached = dropRestPoseCache[rewardId]
    if cached ~= nil then
      return cached ~= false and cached or nil
    end
    local cfg = Config.LOOT_DROP_VISUALS and Config.LOOT_DROP_VISUALS[rewardId] or nil
    local rot = cfg and cfg.rotationOffset or nil
    local piv = cfg and cfg.pivotOffset or nil
    local hasRot = Protocol.is_nonzero_vec3(rot)
    local hasPiv = Protocol.is_nonzero_vec3(piv)
    if not hasRot and not hasPiv then
      dropRestPoseCache[rewardId] = false
      return nil
    end
    local rx = hasRot and (rot.x or 0.0) or 0.0
    local ry = hasRot and (rot.y or 0.0) or 0.0
    local rz = hasRot and (rot.z or 0.0) or 0.0
    local px = hasPiv and (piv.x or 0.0) or 0.0
    local py = hasPiv and (piv.y or 0.0) or 0.0
    local pz = hasPiv and (piv.z or 0.0) or 0.0
    local restCf = (hasRot and fromEulerXYZ) and fromEulerXYZ(rx, ry, rz) or nil
    local pivotShiftCf = (hasPiv and cframeNew) and (useFastHeldCFrame and cframeNew(-px, -py, -pz) or cframeNew(vec3New(-px, -py, -pz))) or nil
    local a00, a01, a02, a10, a11, a12, a20, a21, a22 = 1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0
    local hasRestMatrix = true
    if restCf ~= nil then
      local _, _, _, r00, r01, r02, r10, r11, r12, r20, r21, r22 = extract_cframe_components(restCf)
      if r00 ~= nil then
        a00, a01, a02, a10, a11, a12, a20, a21, a22 = r00, r01, r02, r10, r11, r12, r20, r21, r22
      else
        hasRestMatrix = false
      end
    end
    local pose = {
      hasRot = hasRot,
      hasPiv = hasPiv,
      px = px,
      py = py,
      pz = pz,
      restCf = restCf,
      pivotShiftCf = pivotShiftCf,
      hasRestMatrix = hasRestMatrix,
      a00 = a00, a01 = a01, a02 = a02,
      a10 = a10, a11 = a11, a12 = a12,
      a20 = a20, a21 = a21, a22 = a22,
    }
    dropRestPoseCache[rewardId] = pose
    return pose
  end

  local function reconcile_drop_anchor_if_needed(dropKey, rec)
    local rewardId = worldBridge.resolve_drop_reward(dropKey, rec)
    if rewardId == nil then
      return
    end
    local pose = resolve_drop_rest_pose(rewardId)
    rec.restPose = pose
    local curCf = rec.initPivotCf
    rec.initPivotCf = nil
    if rec.hasAnchor then
      return
    end
    if curCf == nil and pose and pose.hasPiv and rec.unit and rec.unit.GetPivot then
      local okPiv, fetched = pcall(rec.unit.GetPivot, rec.unit)
      if okPiv and fetched then
        curCf = fetched
      end
    end
    if pose and pose.hasPiv and curCf then
      local cx, cy, cz, r00, r01, r02, r10, r11, r12, r20, r21, r22 = extract_cframe_components(curCf)
      if cx ~= nil then
        local isIdentity = math.abs(r00 - 1.0) <= 1e-3 and math.abs(r11 - 1.0) <= 1e-3 and math.abs(r22 - 1.0) <= 1e-3
          and math.abs(r01) <= 1e-3 and math.abs(r02) <= 1e-3 and math.abs(r10) <= 1e-3
          and math.abs(r12) <= 1e-3 and math.abs(r20) <= 1e-3 and math.abs(r21) <= 1e-3
        if not isIdentity or not pose.hasRot then
          rec.x = cx + (r00 * pose.px + r01 * pose.py + r02 * pose.pz)
          rec.y = cy + (r10 * pose.px + r11 * pose.py + r12 * pose.pz)
          rec.z = cz + (r20 * pose.px + r21 * pose.py + r22 * pose.pz)
        end
      end
    end
  end

  local function build_yaw_cframe(x, y, z, yaw, restPose)
    if restPose == nil then
      if fastYawSign ~= nil then
        local c, s = math.cos(yaw), math.sin(yaw)
        return cframeNew(x, y, z, c, 0.0, fastYawSign * s, 0.0, 1.0, 0.0, -fastYawSign * s, 0.0, c)
      end
      local base = useFastHeldCFrame and cframeNew(x, y, z) or cframeNew(vec3New(x, y, z))
      if fromEulerXYZ then
        return base * fromEulerXYZ(0.0, yaw, 0.0)
      end
      return base
    end

    if fastRestSupported and fastYawSign ~= nil and restPose.hasRestMatrix and composeYawRest then
      local tx, ty, tz, m00, m01, m02, m10, m11, m12, m20, m21, m22 = composeYawRest(
        x, y, z, yaw, fastYawSign,
        restPose.a00, restPose.a01, restPose.a02,
        restPose.a10, restPose.a11, restPose.a12,
        restPose.a20, restPose.a21, restPose.a22,
        restPose.px, restPose.py, restPose.pz
      )
      return cframeNew(tx, ty, tz, m00, m01, m02, m10, m11, m12, m20, m21, m22)
    end

    local cf = useFastHeldCFrame and cframeNew(x, y, z) or cframeNew(vec3New(x, y, z))
    if fromEulerXYZ then
      cf = cf * fromEulerXYZ(0.0, yaw, 0.0)
    end
    if restPose.restCf ~= nil then
      cf = cf * restPose.restCf
    end
    if restPose.pivotShiftCf ~= nil then
      cf = cf * restPose.pivotShiftCf
    end
    return cf
  end

  local hoverPose = VisualAssets.loot_drop_hover_pose

  local function pivot_unit(unit, cf)
    unit:PivotTo(cf)
  end

  function visuals.step_loot_drop_hover(now, lx, lz)
    if not cframeNew then
      return
    end
    local trackedDropByKey = worldBridge.get_tracked_drops()
    local t = now or 0.0
    for dropKey, rec in pairs(trackedDropByKey) do
      if not rec.hidden then
        reconcile_drop_anchor_if_needed(dropKey, rec)
        local inView = true
        if lx ~= nil and lz ~= nil then
          local dx, dz = rec.x - lx, rec.z - lz
          inView = (dx * dx + dz * dz) <= VIEW_DIST_SQ
        end
        if inView then
          local y, yaw = hoverPose(rec.y, t, rec.phase)
          local ok = pcall(pivot_unit, rec.unit, build_yaw_cframe(rec.x, y, rec.z, yaw, rec.restPose))
          if not ok then
            worldBridge.drop_tracked_drop(dropKey)
          end
        end
      end
    end
  end

  function visuals.end_frame()
    for uid, slots in pairs(activeBlades) do
      if slots.frame ~= visualFrameId then
        recycle_blade_slot_map(slots)
        activeBlades[uid] = nil
      else
        local maxSlot = slots.maxSlot
        local slotFrames = slots.f
        local newMax = -1
        for s = 0, maxSlot do
          local unit = slots[s]
          if unit ~= nil then
            if slotFrames[s] ~= visualFrameId then
              hide_blade_unit(unit)
              bladePool[#bladePool + 1] = unit
              slots[s] = nil
            else
              newMax = s
            end
          end
        end
        slots.maxSlot = newMax
        if newMax < 0 then
          slots.frame = 0
          slotMapPool[#slotMapPool + 1] = slots
          activeBlades[uid] = nil
        end
      end
    end

    for uid, unit in pairs(activeHeld) do
      if activeHeldFrame[uid] ~= visualFrameId then
        hide_held_unit(unit)
        local kindPool = get_kind_pool(heldPools, activeHeldKind[uid] or "_default")
        kindPool[#kindPool + 1] = unit
        activeHeld[uid] = nil
        activeHeldKind[uid] = nil
        activeHeldFrame[uid] = nil
      end
    end

    local dropCount = 0
    for uid, rec in pairs(activeSpeedTrails) do
      if rec.frame ~= visualFrameId then
        dropCount = dropCount + 1
        trailDropScratch[dropCount] = uid
      end
    end
    for i = 1, dropCount do
      local uid = trailDropScratch[i]
      trailDropScratch[i] = nil
      drop_speed_trail(uid)
    end

    for uid in pairs(activeRedNameBadges) do
      if activeRedNameFrame[uid] ~= visualFrameId then
        remove_red_name_badge(uid)
      end
    end

    for uid in pairs(activeKillCallouts) do
      if activeKillCalloutFrame[uid] ~= visualFrameId then
        remove_kill_callout(uid)
      end
    end

    for uid in pairs(activeDamagedBars) do
      if activeDamagedBarFrame[uid] ~= visualFrameId then
        remove_damaged_bar(uid)
      end
    end

    for i = debugMarkerUsed + 1, debugMarkerActiveCount do
      local unit = debugMarkerActive[i]
      if unit ~= nil then
        hide_debug_marker_unit(unit)
        debugMarkerPool[#debugMarkerPool + 1] = unit
        debugMarkerActive[i] = nil
      end
    end
    debugMarkerActiveCount = debugMarkerUsed
  end

  local function dispose_active()
    for userId in pairs(activeRedNameBadges) do
      remove_red_name_badge(userId)
    end
    for userId in pairs(activeKillCallouts) do
      remove_kill_callout(userId)
    end
    for userId in pairs(activeDamagedBars) do
      remove_damaged_bar(userId)
    end
    dispose_render_unit_cache(debugMarkerStateCache)
    dispose_render_unit_cache(bladeStateCache)
    dispose_render_unit_cache(heldStateCache)
  end

  local function reset()
    bladeStateCache = {}
    heldStateCache = {}
    debugMarkerStateCache = {}
    activeRedNameBadges = {}
    activeRedNameFrame = {}
    activeKillCallouts = {}
    activeKillCalloutFrame = {}
    activeDamagedBars = {}
    activeDamagedBarFrame = {}
    redNameBadgeChannel.active = activeRedNameBadges
    redNameBadgeChannel.frame = activeRedNameFrame
    killCalloutChannel.active = activeKillCallouts
    killCalloutChannel.frame = activeKillCalloutFrame
    bladePool = {}
    activeBlades = {}
    slotMapPool = {}
    heldPools = {}
    activeHeld = {}
    activeHeldKind = {}
    activeHeldFrame = {}
    activeSpeedTrails = {}
    trailDropScratch = {}
    debugMarkerPool = {}
    debugMarkerActive = {}
    debugMarkerActiveCount = 0
    debugMarkerUsed = 0
  end

  return visuals, {
    dispose_active = dispose_active,
    reset = reset,
  }
end

return VisualsPort
