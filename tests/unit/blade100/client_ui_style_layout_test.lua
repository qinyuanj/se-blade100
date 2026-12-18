local Config = require("common.kernel.api").Config
local UiStyle = require("client.ui_kit.api").UiStyle
local UiLayout = require("client.ui_kit.api").UiLayout
local SessionUiTips = require("client.hud.api").SessionUiTips

local function make_signal()
  local cbs = {}
  return {
    Connect = function(_, fn)
      local idx = #cbs + 1
      cbs[idx] = fn
      return {
        Disconnect = function()
          cbs[idx] = nil
        end,
      }
    end,
    Fire = function(_, ...)
      for _, fn in pairs(cbs) do
        fn(...)
      end
    end,
  }
end

local function make_mock_api()
  return {
    Vector2 = {
      New = function(x, y)
        return { x = x, y = y, _kind = "Vector2" }
      end,
    },
    Vector4 = {
      New = function(t, b, l, r)
        return { x = t, y = b, z = l, w = r, top = t, bottom = b, left = l, right = r, _kind = "Vector4" }
      end,
    },
    Color = {
      New = function(r, g, b, a)
        return { r = r, g = g, b = b, a = a, _kind = "Color" }
      end,
    },
    Enums = {
      TextFontType = {
        YUANTI_BOLD = "Enum_YUANTI_BOLD",
        HKXZYT_W9_GB = "Enum_HKXZYT_W9_GB",
      },
      EUITextHorizontalAlignment = {
        Left = "HAlign_Left",
        Center = "HAlign_Center",
        Right = "HAlign_Right",
      },
      EUITextVerticalAlignment = {
        Top = "VAlign_Top",
        Center = "VAlign_Center",
        Bottom = "VAlign_Bottom",
      },
    },
  }
end

local function make_mock_world()
  local created = {}
  local world = { created = created }
  function world:CreateUnit(className, desc)
    local node = {
      ClassName = className,
      children = {},
      OnClicked = make_signal(),
      OnTouchBegan = make_signal(),
      OnTouchEnded = make_signal(),
    }
    for k, v in pairs(desc or {}) do
      node[k] = v
    end
    if desc and desc.Parent and desc.Parent.children then
      desc.Parent.children[#desc.Parent.children + 1] = node
    end
    created[#created + 1] = node
    return node
  end
  return world
end

local function rect_from_center(cx, cy, w, h)
  return {
    x1 = cx - w * 0.5,
    y1 = cy - h * 0.5,
    x2 = cx + w * 0.5,
    y2 = cy + h * 0.5,
  }
end

local function rects_overlap(a, b, eps)
  eps = eps or 1e-6
  return a.x1 < (b.x2 - eps) and a.x2 > (b.x1 + eps)
     and a.y1 < (b.y2 - eps) and a.y2 > (b.y1 + eps)
end

describe("blade100 client UiStyle", function()
  it("STYLE 资源 URI 与数值格式合规，字号不低于 20px", function()
    local S = UiStyle.STYLE
    local counts = { asset = 0, audio = 0, effect = 0, font = 0, color = 0, opacity = 0, stretch = 0, spacing = 0 }
    for k, v in pairs(S) do
      if k:match("^ASSET_") then
        counts.asset = counts.asset + 1
        assert.are.equal("string", type(v), k)
        assert.is_truthy(v:match("^official://image/%d+$"), k .. "=" .. tostring(v))
      elseif k:match("^AUDIO_") then
        counts.audio = counts.audio + 1
        assert.are.equal("string", type(v), k)
        assert.is_truthy(v:match("^official://audio/%d+$"), k .. "=" .. tostring(v))
      elseif k:match("^EFFECT_") then
        counts.effect = counts.effect + 1
        assert.are.equal("number", type(v), k)
        assert.are.equal(math.floor(v), v, k)
        assert.is_true(v > 0, k .. " must be positive")
      elseif k:match("^FONT_") then
        counts.font = counts.font + 1
        assert.are.equal("number", type(v), k)
        assert.are.equal(math.floor(v), v, k)
        assert.is_true(v >= 20, k .. " must be >= 20px")
      elseif k:match("^SA_") then
        counts.stretch = counts.stretch + 1
        assert.are.equal("table", type(v), k)
        for _, side in ipairs({ "top", "bottom", "left", "right" }) do
          assert.are.equal("number", type(v[side]), k .. "." .. side)
          assert.is_true(v[side] >= 0, k .. "." .. side)
        end
      elseif k:match("^SPACE_") or k:match("_RADIUS$") or k == "WOOD_FRAME_THICK" then
        counts.spacing = counts.spacing + 1
        assert.are.equal("number", type(v), k)
        assert.is_true(v >= 0, k .. " must be >= 0")
      elseif k:match("_OPACITY$") then
        counts.opacity = counts.opacity + 1
        assert.are.equal("number", type(v), k)
        assert.is_true(v >= 0 and v <= 1, k .. " must be within 0..1")
      elseif type(v) == "table" and v.r ~= nil then
        counts.color = counts.color + 1
        for _, ch in ipairs({ "r", "g", "b", "a" }) do
          local cv = v[ch]
          assert.are.equal("number", type(cv), k .. "." .. ch)
          assert.are.equal(math.floor(cv), cv, k .. "." .. ch .. " must be integer")
          assert.is_true(cv >= 0 and cv <= 255, k .. "." .. ch .. " must be within 0..255")
        end
      else
        error("STYLE 未分类常量：" .. tostring(k) .. "=" .. tostring(v))
      end
    end
    for name, n in pairs(counts) do
      assert.is_true(n > 0, "STYLE 缺少 " .. name .. " 常量")
    end
  end)

  it("STYLE 关键精确值与 CONTROL_TIPS 文案保持锁定", function()
    local S = UiStyle.STYLE
    assert.is_table(S.TXT_ON_ACCENT_COLOR)
    assert.are.equal(148, S.BORDER_WARM_COLOR.r)
    assert.are.equal(170, S.BORDER_WARM_COLOR.g)
    assert.are.equal(200, S.BORDER_WARM_COLOR.b)
    assert.are.equal(255, S.BORDER_WARM_COLOR.a)
    assert.are.equal("被震撼弹眩晕", UiStyle.CONTROL_TIPS.stun)
    assert.are.equal("被冰雪球减速", UiStyle.CONTROL_TIPS.slow)
    assert.are.equal("属性已满：修复 1 把刀 + 回复 30 生命", SessionUiTips.format_loot_pickup_tip({ overflow = true, healAmount = 30 }))
  end)

  it("HELD_ITEM_META / STAT_META / SHOP_ICON_MAP / CURRENCY_META / CONTROL_META 与 Config 契约完整", function()
    for _, itemId in pairs(Config.HELD_ITEM) do
      local meta = UiStyle.HELD_ITEM_META[itemId]
      assert.is_table(meta, "缺少 HELD_ITEM_META[" .. tostring(itemId) .. "]")
      assert.are.equal(itemId, meta.key)
      assert.is_string(meta.label)
      assert.is_true(#meta.label > 0)
      assert.matches("^official://image/%d+$", meta.icon)
      assert.is_string(meta.desc)
      assert.is_table(meta.color)
    end

    assert.are.equal(6, #UiStyle.STAT_META)
    local expectedKeys = { "lv", "cnt", "spd", "len", "move", "hp" }
    local expectedCaps = { "bladeLevel", "bladeCount", "bladeSpeed", "bladeLength", "walkSpeed", "maxHealth" }
    for idx, meta in ipairs(UiStyle.STAT_META) do
      assert.are.equal(expectedKeys[idx], meta.key)
      assert.are.equal(expectedKeys[idx], meta.permKey)
      assert.are.equal(expectedCaps[idx], meta.capKey)
      assert.is_string(meta.label)
      assert.is_string(meta.shortLabel)
      assert.is_string(meta.maxLabel)
      assert.matches("^official://image/%d+$", meta.icon)
    end

    assert.are.equal(9, #Config.SHOP_CATALOG)
    for _, entry in ipairs(Config.SHOP_CATALOG) do
      local iconUri = UiStyle.SHOP_ICON_MAP[entry.goodsId]
      assert.is_string(iconUri, "缺少 SHOP_ICON_MAP[" .. tostring(entry.goodsId) .. "]")
      assert.matches("^official://image/%d+$", iconUri)
    end

    local currencyCount = 0
    for currencyKey, meta in pairs(UiStyle.CURRENCY_META) do
      currencyCount = currencyCount + 1
      assert.is_true(currencyKey == "gold" or currencyKey == "gallery", "未知货币键: " .. tostring(currencyKey))
      assert.is_string(meta.label)
      assert.is_true(#meta.label > 0)
      assert.matches("^official://image/%d+$", meta.icon)
    end
    assert.are.equal(2, currencyCount)

    for _, ctrlKey in ipairs({ "shield", "protected", "stun", "slow", "reforge" }) do
      local meta = UiStyle.CONTROL_META[ctrlKey]
      assert.is_table(meta, "缺少 CONTROL_META[" .. ctrlKey .. "]")
      assert.are.equal(ctrlKey, meta.key)
      assert.is_string(meta.label)
      assert.matches("^official://image/%d+$", meta.icon)
      assert.is_table(meta.color)
    end
    local shieldColor = UiStyle.CONTROL_META.shield.color
    local protColor = UiStyle.CONTROL_META.protected.color
    assert.are.equal("保护", UiStyle.CONTROL_META.protected.label)
    assert.is_true(protColor.b > protColor.r, "保护态状态胶囊应为银白/浅青色")
    assert.is_false(
      shieldColor.r == protColor.r and shieldColor.g == protColor.g and shieldColor.b == protColor.b,
      "保护态状态胶囊配色必须明显区别于无敌金色"
    )
  end)

  it("CreateLabel / CreateColorBtn / CreateModalShell / CreateWoodSlot 遵守 EUITextLabel 规范并支持交互与回退", function()
    local world = make_mock_world()
    local api = make_mock_api()
    local root = { Name = "Root", children = {} }

    local lbl = UiStyle.CreateLabel(world, {
      parent = root,
      name = "label_title",
      text = "百人转刀",
      x = 100,
      y = 200,
      w = 300,
      h = 48,
      fontSize = UiStyle.STYLE.FONT_TITLE,
      outlineEnabled = true,
      shadowEnabled = true,
      shadowOffset = { x = 3, y = -3 },
    }, api)
    assert.are.equal("EUITextLabel", lbl.ClassName)
    assert.is_false(lbl.TouchEnabled)
    assert.are.equal("百人转刀", lbl.Text)
    assert.are.equal(api.Enums.TextFontType.YUANTI_BOLD, lbl.Font)
    assert.are.equal(api.Enums.EUITextHorizontalAlignment.Center, lbl.TextHorizontalAlignment)
    assert.are.equal(api.Enums.EUITextVerticalAlignment.Center, lbl.TextVerticalAlignment)
    assert.is_true(lbl.OutlineEnabled)
    assert.is_true(lbl.ShadowEnabled)
    assert.are.equal(3, lbl.ShadowOffset.x)

    local clickedPlayers = {}
    local btnHandle = UiStyle.CreateColorBtn(world, {
      parent = root,
      name = "btn_buy_test",
      x = 240,
      y = 120,
      w = 180,
      h = 56,
      color = UiStyle.STYLE.BTN_CTA_GOLD_COLOR,
      pressColor = UiStyle.STYLE.BTN_CTA_GOLD_PRESS,
      text = "立即购买",
      onClick = function(player)
        clickedPlayers[#clickedPlayers + 1] = player
      end,
    }, api)
    assert.are.equal("EUIImage", btnHandle.root.ClassName)
    assert.are.equal(UiStyle.STYLE.ASSET_SOLID, btnHandle.root.Image)
    assert.is_true(btnHandle.root.TouchEnabled)
    assert.is_true(btnHandle.root.SwallowTouchEnabled)
    assert.are.equal("EUITextLabel", btnHandle.label.ClassName)
    assert.is_false(btnHandle.label.TouchEnabled)

    local function assert_rgba_equal(expected, actual)
      assert.are.equal(expected.r, actual.r)
      assert.are.equal(expected.g, actual.g)
      assert.are.equal(expected.b, actual.b)
      assert.are.equal(expected.a, actual.a)
    end

    btnHandle.root.OnTouchBegan:Fire()
    assert_rgba_equal(UiStyle.STYLE.BTN_CTA_GOLD_PRESS, btnHandle.root.Color)
    btnHandle.root.OnTouchEnded:Fire()
    assert_rgba_equal(UiStyle.STYLE.BTN_CTA_GOLD_COLOR, btnHandle.root.Color)
    btnHandle.root.OnClicked:Fire("p1")
    assert.are.equal(1, #clickedPlayers)
    assert.are.equal("p1", clickedPlayers[1])

    btnHandle.setDisabled(true)
    assert.are.equal(UiStyle.STYLE.BTN_DISABLED_BG_COLOR.r, btnHandle.root.Color.r)
    btnHandle.root.OnTouchBegan:Fire()
    assert.are.equal(UiStyle.STYLE.BTN_DISABLED_BG_COLOR.r, btnHandle.root.Color.r)
    btnHandle.root.OnClicked:Fire("p1")
    assert.are.equal(1, #clickedPlayers)

    btnHandle.setDisabled(false)
    btnHandle.setColor(UiStyle.STYLE.BTN_CTA_BLUE_COLOR, UiStyle.STYLE.BTN_CTA_BLUE_PRESS)
    assert.are.equal(UiStyle.STYLE.BTN_CTA_BLUE_COLOR.r, btnHandle.root.Color.r)
    btnHandle.root.OnClicked:Fire("p2")
    assert.are.equal(2, #clickedPlayers)

    local closedCount = 0
    local shell = UiStyle.CreateModalShell(world, {
      parent = root,
      name = "shop",
      sw = 1920,
      sh = 480,
      w = 960,
      h = 400,
      title = "永久强化商城",
      onClose = function()
        closedCount = closedCount + 1
      end,
    }, api)
    assert.are.equal("EUILayout", shell.mask.ClassName)
    assert.are.equal("mask_shop", shell.mask.Name)
    assert.is_near(1.0, shell.mask.Opacity, 1e-6)
    assert.are.equal("EUIImage", shell.scrim.ClassName)
    assert.are.equal("scrim_shop", shell.scrim.Name)
    assert.are.equal(UiStyle.STYLE.ASSET_MASK, shell.scrim.Image)
    assert.is_near(UiStyle.STYLE.MASK_OVERLAY_OPACITY, shell.scrim.Opacity, 1e-6)
    assert.is_true(shell.scrim.TouchEnabled)
    assert.is_true(shell.scrim.SwallowTouchEnabled)
    assert.are.equal(shell.mask, shell.scrim.Parent)
    assert.are.equal("panel_shop", shell.panel.Name)
    assert.are.equal(UiStyle.STYLE.ASSET_MODAL_LIGHT, shell.panel.Image)
    assert.is_near(1.0, shell.panel.Opacity, 1e-6)
    assert.are.equal(shell.mask, shell.panel.Parent)
    assert.are_not.equal(shell.scrim, shell.panel.Parent)
    assert.are.equal("EUIButton", shell.btnClose.ClassName)
    assert.are.equal(UiStyle.STYLE.ASSET_BTN_CLOSE, shell.btnClose.NormalImage)
    assert.is_true(shell.btnClose.Size.x >= 36)
    assert.are.equal("EUITextLabel", shell.titleLabel.ClassName)
    assert.are.equal("永久强化商城", shell.titleLabel.Text)
    shell.btnClose.OnClicked:Fire("p1")
    assert.are.equal(1, closedCount)

    local slotWithIcon = UiStyle.CreateWoodSlot(world, {
      parent = root,
      name = "slot_item",
      x = 300,
      y = 300,
      size = 96,
      iconImage = UiStyle.HELD_ITEM_META.Teleport.icon,
      onClick = function()
        closedCount = closedCount + 10
      end,
    }, api)
    assert.are.equal(UiStyle.STYLE.ASSET_SLOT_WOOD_BG, slotWithIcon.root.Image)
    assert.are.equal(UiStyle.STYLE.ASSET_SLOT_WOOD_BDR, slotWithIcon.border.Image)
    assert.is_false(slotWithIcon.border.TouchEnabled)
    assert.is_true(slotWithIcon.icon.Visible)
    assert.are.equal(UiStyle.HELD_ITEM_META.Teleport.icon, slotWithIcon.icon.Image)
    assert.is_false(slotWithIcon.icon.TouchEnabled)
    assert.is_true(slotWithIcon.root.TouchEnabled)
    slotWithIcon.root.OnClicked:Fire("p1")
    assert.are.equal(11, closedCount)

    local slotEmpty = UiStyle.CreateWoodSlot(world, {
      parent = root,
      name = "slot_empty",
      size = 80,
    }, nil)
    assert.is_false(slotEmpty.icon.Visible)
    assert.is_false(slotEmpty.root.TouchEnabled)

    for _, node in ipairs(world.created) do
      assert.are_not.equal("EUILabel", node.ClassName)
    end
  end)
end)

describe("blade100 client UiLayout", function()
  local function assert_safe_layout(layout)
    local z = layout.zones
    local h = layout.hud

    local statsTotalH = 5 * h.statsItemStepY + h.statsItemSize.h
    local statsRect = rect_from_center(h.statsColCenter.x, h.statsColCenter.y, h.statsItemSize.w, statsTotalH)
    assert.is_true(statsRect.x1 >= layout.safeX - 1e-6)
    assert.is_false(rects_overlap(statsRect, z.joystick), "左侧属性列不得与左下摇杆重叠")
    assert.is_false(rects_overlap(statsRect, z.topLeftSys), "左侧属性列不得与左上系统栏重叠")
    assert.is_false(rects_overlap(statsRect, z.centerClear), "左侧属性列不得侵入中心净空区")

    local useRect = rect_from_center(h.useItemCenter.x, h.useItemCenter.y, h.useItemSize.w, h.useItemSize.h)
    local jumpCoreRect = rect_from_center(z.jumpCore.cx, z.jumpCore.cy, z.jumpCore.w, z.jumpCore.h)
    assert.is_true(useRect.x2 <= layout.sw - layout.safeX + 1e-6)
    assert.is_false(rects_overlap(useRect, jumpCoreRect), "主动道具按钮不得与原生跳跃核心键重叠")
    assert.is_false(rects_overlap(useRect, z.joystick), "主动道具按钮不得与左下摇杆重叠")
    assert.is_false(rects_overlap(useRect, z.topRightSys), "主动道具按钮不得与右上系统栏重叠")
    assert.is_false(rects_overlap(useRect, z.centerClear), "主动道具按钮不得侵入中心净空区")

    local dx = h.useItemCenter.x - z.jumpCore.cx
    local dy = h.useItemCenter.y - z.jumpCore.cy
    local centerDist = math.sqrt(dx * dx + dy * dy)
    assert.is_true(centerDist >= 160 * layout.scale, "主动道具与跳跃键中心距须 >= 160*scale")

    local topRect = rect_from_center(h.topCenterPos.x, h.topCenterPos.y, h.topPanelSize.w, h.topPanelSize.h)
    local slotsRect = rect_from_center(h.bladeSlotsCenter.x, h.bladeSlotsCenter.y, h.bladeSlotsSize.w, h.bladeSlotsSize.h)
    local bannerRect = rect_from_center(h.fxBannerCenter.x, h.fxBannerCenter.y, h.fxBannerSize.w, h.fxBannerSize.h)
    local miniRect = rect_from_center(h.miniBoardCenter.x, h.miniBoardCenter.y, h.miniBoardSize.w, h.miniBoardSize.h)

    for _, r in ipairs({ topRect, slotsRect, bannerRect, miniRect }) do
      assert.is_false(rects_overlap(r, z.topLeftSys), "HUD 元素不得侵入左上系统栏")
      assert.is_false(rects_overlap(r, z.topRightSys), "HUD 元素不得侵入右上系统栏")
      assert.is_false(rects_overlap(r, z.centerClear), "HUD 元素不得侵入中心净空区")
    end

    assert.is_true(miniRect.y2 <= layout.topSafeY + 1e-6, "迷你榜须处于 topSafeY 之下")
    assert.is_true(miniRect.x2 <= layout.sw - layout.safeX + 1e-6, "迷你榜须保留右侧安全距")
    assert.is_false(rects_overlap(miniRect, topRect), "迷你榜与顶部血条面板不得重叠")
    assert.is_false(rects_overlap(miniRect, useRect), "迷你榜与主动道具格不得重叠")
    assert.is_false(rects_overlap(miniRect, z.jump), "迷你榜不得落入右下跳跃区")

    assert.is_true(layout.respawn.modalW <= layout.rightSysRailX - layout.leftSysRailX + 1e-6)
    assert.is_true(layout.respawn.modalW <= layout.sw - 2 * layout.safeX + 1e-6)
    assert.is_true(layout.respawn.modalH <= layout.sh + 1e-6)
    assert.are.equal(
      layout.respawn.modalW,
      layout.respawn.leftColW + layout.respawn.rightColW + 2 * layout.respawn.pad + layout.respawn.colGap
    )
    assert.is_true(layout.leaderboard.modalW <= layout.sw - 2 * layout.safeX + 1e-6)
    assert.is_true(layout.leaderboard.modalH <= layout.sh + 1e-6)
  end

  it("ClampLeaderArrow 在多画幅下将越界点裁剪出顶部系统栏、左右系统栏/刘海、左下摇杆与右下跳跃热区", function()
    local resolutions = {
      { 1920, 1080, nil },
      { 2340, 1080, 40 },
      { 2400, 1080, nil },
      { 1280, 720, nil },
    }

    for _, res in ipairs(resolutions) do
      local sw, sh, customPad = res[1], res[2], res[3]
      local layout = UiLayout.Compute(sw, sh)
      local margin = customPad or (36 * layout.scale)
      local joy = layout.zones.joystick
      local jump = layout.zones.jump

      local probes = {
        { 40, sh - 10 },
        { sw - 40, sh - 10 },
        { sw * 0.5, sh - 5 },
        { -50, sh * 0.6 },
        { sw + 50, sh * 0.6 },
        { 90, sh - 364 },
        { sw - 80, sh * 0.55 },
        { 0, 0 },
        { 10, 10 },
        { joy.x2 - 5, joy.y2 - 5 },
        { joy.x2 * 0.5, joy.y2 * 0.9 },
        { sw, 0 },
        { sw - 10, 10 },
        { jump.x1 + 5, jump.y2 - 5 },
        { sw - 50, jump.y2 * 0.9 },
        { nil, 0 / 0 },
      }

      for _, pt in ipairs(probes) do
        local cx, cy = UiLayout.ClampLeaderArrow(pt[1], pt[2], layout, customPad)
        assert.is_true(type(cx) == "number" and cx == cx and cx < math.huge)
        assert.is_true(type(cy) == "number" and cy == cy and cy < math.huge)

        assert.is_true(cx >= layout.leftSysRailX + margin - 1e-5)
        assert.is_true(cx <= layout.rightSysRailX - margin + 1e-5)
        assert.is_true(cy >= margin - 1e-5)
        assert.is_true(cy <= layout.topSafeY - margin + 1e-5)

        local inJoy = (cx < joy.x2 + margin - 1e-4) and (cy < joy.y2 + margin - 1e-4)
        local inJump = (cx > jump.x1 - margin + 1e-4) and (cy < jump.y2 + margin - 1e-4)
        assert.is_false(inJoy, string.format("(%s,%s) 裁剪后仍侵入左下摇杆区: (%f,%f)", tostring(pt[1]), tostring(pt[2]), cx, cy))
        assert.is_false(inJump, string.format("(%s,%s) 裁剪后仍侵入右下跳跃区: (%f,%f)", tostring(pt[1]), tostring(pt[2]), cx, cy))
      end

      local safeInX, safeInY = sw * 0.5, sh * 0.72
      local outX, outY = UiLayout.ClampLeaderArrow(safeInX, safeInY, layout, customPad)
      assert.is_near(safeInX, outX, 1e-6)
      assert.is_near(safeInY, outY, 1e-6)
    end
  end)

  it("移动端 16:9 与 20:9 布局：底部血条距摇杆/RollButton 留足净距、右侧属性板与主动键零重叠、GM 左迁、全屏三段复活", function()
    local function rect_from_center(cx, cy, w, h)
      return { x1 = cx - w * 0.5, x2 = cx + w * 0.5, y1 = cy - h * 0.5, y2 = cy + h * 0.5 }
    end
    local function overlap(a, b)
      return not (a.x2 <= b.x1 + 1e-4 or b.x2 <= a.x1 + 1e-4 or a.y2 <= b.y1 + 1e-4 or b.y2 <= a.y1 + 1e-4)
    end

    for _, res in ipairs({ { 1920, 1080 }, { 2400, 1080 } }) do
      local sw, sh = res[1], res[2]
      local l = UiLayout.Compute(sw, sh)
      local h = l.hud
      local z = l.zones

      assert.is_near(640, h.topPanelSize.w, 1e-4)
      assert.is_near(44, h.hpBarSize.h, 1e-4)
      local hpRect = rect_from_center(h.topCenterPos.x, h.topCenterPos.y, h.topPanelSize.w, h.topPanelSize.h)
      local rollRect = rect_from_center(z.rollCore.cx, z.rollCore.cy, z.rollCore.w, z.rollCore.h)
      local jumpRect = rect_from_center(z.jumpCore.cx, z.jumpCore.cy, z.jumpCore.w, z.jumpCore.h)
      assert.is_true(hpRect.x1 - z.joystick.x2 >= 210 - 1e-4)
      assert.is_true(rollRect.x1 - hpRect.x2 >= 160 - 1e-4)

      assert.is_true(h.useItemSize.w >= 120 - 1e-4)
      assert.is_true(h.useItemSize.h >= 120 - 1e-4)
      local itemRect = rect_from_center(h.useItemCenter.x, h.useItemCenter.y, h.useItemSize.w, h.useItemSize.h)
      local statsRect = rect_from_center(h.statsPanelCenter.x, h.statsPanelCenter.y, h.statsPanelSize.w, h.statsPanelSize.h)
      local toggleRect = rect_from_center(h.statsToggleCenter.x, h.statsToggleCenter.y, h.statsToggleSize.w, h.statsToggleSize.h)
      assert.is_true(h.statsToggleSize.w >= 184 - 1e-4 and h.statsToggleSize.h >= 40 - 1e-4)
      assert.is_false(overlap(itemRect, jumpRect))
      assert.is_false(overlap(itemRect, rollRect))
      assert.is_false(overlap(itemRect, statsRect))
      assert.is_false(overlap(toggleRect, statsRect))

      assert.are.equal("left", l.gm.side)
      local gmRect = rect_from_center(l.gm.drawerCenter.x, l.gm.drawerCenter.y, l.gm.drawerSize.w, l.gm.drawerSize.h)
      assert.is_false(overlap(gmRect, z.joystick))
      assert.is_false(overlap(gmRect, z.centerClear))
      assert.is_false(overlap(gmRect, statsRect))

      local respawnRect = rect_from_center(l.respawn.modalCenter.x, l.respawn.modalCenter.y, l.respawn.modalW, l.respawn.modalH)
      assert.is_true(respawnRect.x1 >= l.leftSysRailX - 1e-4)
      assert.is_true(respawnRect.x2 <= l.rightSysRailX + 1e-4)
      assert.is_true(l.respawn.modalH >= sh * 0.85 - 1e-4)
      assert.is_true(l.respawn.topSection.y > l.respawn.midSection.y)
      assert.is_true(l.respawn.midSection.y > l.respawn.bottomSection.y)
      assert.is_near(138, l.respawn.bottomSection.h, 1e-4)
    end
  end)
end)
