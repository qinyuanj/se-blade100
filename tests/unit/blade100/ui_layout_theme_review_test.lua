local Config = require("common.kernel.api").Config
local ClientInit = require("client.app.api").Bootstrap
local UiStyle = require("client.ui_kit.api").UiStyle
local UiLayout = require("client.ui_kit.api").UiLayout
local RelayoutEnv = require("tests.support.relayout_test_env")

local STYLE = UiStyle.STYLE
local GOODS_ID = Config.GOODS_ID
local compute_screen_rect = RelayoutEnv.compute_screen_rect
local overlap_area = RelayoutEnv.overlap_area

local VIEWPORTS = {
  { 1920, 1440, "4比3" },
  { 1920, 1200, "16比10" },
  { 1920, 1080, "16比9" },
  { 2280, 1080, "19比9" },
  { 2402, 1080, "20比9" },
  { 2560, 1080, "超宽自由" },
  { 1024, 640, "1024乘640" },
  { 1024, 576, "1024乘576" },
}

describe("issue 236 评审修复：画幅布局与主题配色", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("硬3 双招提示与展开属性网格及属性详情在各画幅零重叠", function()
    local fx = RelayoutEnv.make_relayout_env({
      sw = 1920,
      sh = 1080,
      localUserId = "p1",
      syncCameraOnResize = true,
    })
    local client = ClientInit.Init({ env = fx.env })
    local hudView = client.views.hud
    hudView:UpdateHud({ canUseExpand = true, canUseDefense = true, expandCdRemain = 0, defenseCdRemain = 0 }, nil, 1.0)
    hudView:UpdateTutorial({ active = false, skillHint = { kind = "expand", text = "按 Q 使用刀阵扩张" } }, 1.0)
    assert.is_true(hudView:SetStatsExpanded(true))
    fx.byName.btn_statPlus_len.OnClicked:Fire("p1")

    for _, vp in ipairs(VIEWPORTS) do
      fx.set_device_resolution(vp[1], vp[2])
      fx.frameSignal:Fire()
      local panel = fx.byName.panel_skillHint
      assert.is_true(panel.Visible, vp[3] .. " 提示应可见")
      assert.is_true(fx.byName.panel_statsGrid.Visible, vp[3] .. " 属性网格应展开")
      assert.is_true(fx.byName.panel_statDetail.Visible, vp[3] .. " 属性详情应可见")
      local hintRect = compute_screen_rect(panel, fx.rootNode)
      local gridRect = compute_screen_rect(fx.byName.panel_statsGrid, fx.rootNode)
      local detailRect = compute_screen_rect(fx.byName.panel_statDetail, fx.rootNode)
      assert.is_true(hintRect.h >= 20, vp[3] .. " 提示高度保持可读")
      assert.are.equal(0.0, overlap_area(hintRect, gridRect), vp[3] .. " 提示不压属性网格")
      assert.are.equal(0.0, overlap_area(hintRect, detailRect), vp[3] .. " 提示不压属性详情")
    end
  end)

  it("S-4 复活商城面板与按钮热区避让完整局部原生栏且暗幕不吞两侧触摸", function()
    local prompts = {}
    local fx = RelayoutEnv.make_relayout_env({
      sw = 1920,
      sh = 1080,
      localUserId = "p1",
      commodityService = {
        GetGoodsInfo = function()
          return nil
        end,
        ShowGoodsPurchasePanel = function(_, player, goodsId)
          prompts[#prompts + 1] = { userId = player and player.UserId, goodsId = goodsId }
        end,
      },
    })
    ClientInit.Init({ env = fx.env, sendIntent = function()
      return true
    end })
    local rs = {
      kind = "respawn_state",
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 16.0,
      displaySeconds = 8,
      respawnCount = 0,
      killCount = 7,
      permRespawnCharmCount = 0,
      permStats = {},
      isPaused = false,
      pauseRemain = 0,
    }
    local scrim = fx.byName.scrim_respawn
    for _, vp in ipairs(VIEWPORTS) do
      fx.set_device_resolution(vp[1], vp[2])
      fx.stateSignal:Fire(rs)
      fx.frameSignal:Fire()
      local layout = UiLayout.Compute(vp[1], vp[2])
      local panelRect = compute_screen_rect(fx.byName.panel_respawnShop, fx.rootNode)
      assert.is_false(scrim.TouchEnabled, vp[3] .. " 暗幕不开启触摸")
      assert.is_false(scrim.SwallowTouchEnabled, vp[3] .. " 暗幕不吞触摸")
      assert.are.equal(0.0, overlap_area(panelRect, layout.zones.topLeftSys), vp[3] .. " 面板避开左上原生包络")
      assert.are.equal(0.0, overlap_area(panelRect, layout.zones.topRightSys), vp[3] .. " 面板避开右上原生包络")
      for _, btnName in ipairs({
        "btn_shop_" .. GOODS_ID.KEEP_RESPAWN,
        "btn_shop_" .. GOODS_ID.COIN_RESPAWN,
        "panel_shopCard_" .. GOODS_ID.PERM_CNT,
      }) do
        local btnRect = compute_screen_rect(fx.byName[btnName], fx.rootNode)
        assert.are.equal(0.0, overlap_area(btnRect, layout.zones.topLeftSys), vp[3] .. " " .. btnName .. " 避开左栏")
        assert.are.equal(0.0, overlap_area(btnRect, layout.zones.topRightSys), vp[3] .. " " .. btnName .. " 避开右栏")
      end
    end
    assert.are.equal("7 击杀", fx.byName.label_respawnSummary.Text, "累计击杀优先读 respawn_state")
    local beforePrompts = #prompts
    fx.byName["btn_shop_" .. GOODS_ID.KEEP_RESPAWN].OnClicked:Fire("p1")
    assert.is_true(#prompts > beforePrompts, "面板内按钮仍可触发")
  end)

  it("L-2 详情取消节点绑定详情按钮本身", function()
    local fx = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080, localUserId = "p1" })
    local client = ClientInit.Init({ env = fx.env })
    local view = client.views.respawn
    assert.are.equal(fx.byName.btn_shopDetailCancel, view.nodes.detailCancelBtn)
    assert.are_not.equal(fx.byName.btn_cancelPause, view.nodes.detailCancelBtn)
  end)

  it("M-5 属性内卡、道具槽与双招圆钮应用深海蓝主题、文字描边与按压缩放", function()
    local fx = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080, localUserId = "p1" })
    local client = ClientInit.Init({ env = fx.env })
    local hudView = client.views.hud
    local heldKey = next(UiStyle.HELD_ITEM_META)
    hudView:UpdateHud({ heldItem = heldKey, canUseHeldItem = true, canUseExpand = true, canUseDefense = true }, nil, 1.0)

    for _, meta in ipairs(UiStyle.STAT_META) do
      local inner = fx.byName["panel_stat_" .. meta.key .. "_inner"]
      assert.are.equal(STYLE.ICE_CARD_BG_COLOR.r, inner.Color.r, meta.key .. " 内卡深海蓝底")
      assert.is_true((inner.Color.a or 255) < 255, meta.key .. " 内卡半透明底")
      local nameLabel = fx.byName["label_statName_" .. meta.key]
      local valLabel = fx.byName["label_stat_" .. meta.key]
      assert.are.equal(STYLE.ICE_SNOW_TEXT_COLOR.r, nameLabel.TextColor.r, meta.key .. " 名称雪白文字")
      assert.are.equal(STYLE.ICE_SNOW_TEXT_COLOR.r, valLabel.TextColor.r, meta.key .. " 数值雪白文字")
      assert.is_true(nameLabel.OutlineEnabled, meta.key .. " 名称描边")
      assert.is_true(valLabel.OutlineEnabled, meta.key .. " 数值描边")
    end

    local itemBtn = fx.byName.btn_useHeldItem
    assert.is_false(itemBtn.Disabled)
    assert.are_not.equal(STYLE.ASSET_SLOT_WOOD_BG, itemBtn.NormalImage)
    for _, lname in ipairs({ "label_heldItem", "label_heldKey", "label_heldLock" }) do
      assert.is_true(fx.byName[lname].OutlineEnabled, lname .. " 开启描边")
    end
    itemBtn.OnTouchBegan:Fire("p1")
    assert.is_not_nil(itemBtn.Scale)
    assert.is_true(itemBtn.Scale.x < 1.0, "道具按钮按下缩放")
    itemBtn.OnTouchEnded:Fire("p1")
    assert.is_near(1.0, itemBtn.Scale.x, 1e-6, "道具按钮松开恢复")

    for _, prefix in ipairs({ "Expand", "Defense" }) do
      local btn = fx.byName["btn_skill" .. prefix]
      for _, suffix in ipairs({ "Key", "Title", "Cd", "Reason" }) do
        assert.is_true(fx.byName["label_skill" .. prefix .. suffix].OutlineEnabled, prefix .. suffix .. " 开启描边")
      end
      btn.OnTouchBegan:Fire("p1")
      assert.is_not_nil(btn.Scale)
      assert.is_true(btn.Scale.x < 1.0, prefix .. " 按下缩放")
      btn.OnTouchEnded:Fire("p1")
      assert.is_near(1.0, btn.Scale.x, 1e-6, prefix .. " 松开恢复")
    end
  end)

  it("高7 属性详情在无关计时字段变化时不重复算值与查询报价", function()
    local fx = RelayoutEnv.make_relayout_env({
      sw = 1920,
      sh = 1080,
      localUserId = "p1",
      commodityService = {
        GetGoodsInfo = function()
          return { Price = { [RelayoutEnv.CURRENCY_TYPE.GOLD] = 100 } }
        end,
      },
    })
    local client = ClientInit.Init({ env = fx.env })
    local hudView = client.views.hud
    local baseStats = { permStats = { len = 2 }, runStats = {}, canUseExpand = true }
    hudView:UpdateHud(baseStats, nil, 100.0)
    fx.byName.btn_statPlus_len.OnClicked:Fire("p1")
    assert.is_true(fx.byName.panel_statDetail.Visible)
    local priceHandle = hudView._stats._detailPriceHandle
    assert.is_not_nil(priceHandle.quote)
    local refreshCount = 0
    local origRefresh = hudView._stats._refresh_detail
    hudView._stats._refresh_detail = function(selfView, ...)
      refreshCount = refreshCount + 1
      return origRefresh(selfView, ...)
    end
    for i = 1, 5 do
      hudView:UpdateHud({ permStats = { len = 2 }, runStats = {}, serverTime = 100.0 + i * 0.1, health = 500 - i }, nil, 100.0 + i * 0.1)
    end
    hudView._stats._refresh_detail = origRefresh
    assert.are.equal(0, refreshCount, "属性与报价未变时无关计时刷新不触发全量详情重算")
  end)

  it("高7 属性详情报价节流按当前可控时间推进并在报价变化时更新金额", function()
    local price = 100
    local quoteCalls = 0
    local fx = RelayoutEnv.make_relayout_env({
      sw = 1920,
      sh = 1080,
      localUserId = "p1",
      commodityService = {
        GetGoodsInfo = function()
          quoteCalls = quoteCalls + 1
          return { Price = { [RelayoutEnv.CURRENCY_TYPE.GOLD] = price } }
        end,
      },
    })
    local client = ClientInit.Init({ env = fx.env })
    local hudView = client.views.hud
    hudView:UpdateHud({ permStats = { len = 2 }, runStats = {} }, nil, 100.0)
    fx.byName.btn_statPlus_len.OnClicked:Fire("p1")
    assert.is_true(fx.byName.panel_statDetail.Visible)
    assert.are.equal("100", fx.byName.label_statDetailPriceAmount.Text)

    local callsAfterOpen = quoteCalls
    price = 137
    hudView:UpdateHud({ permStats = { len = 2 }, runStats = {}, serverTime = 100.0 }, nil, 100.4)
    assert.are.equal(callsAfterOpen, quoteCalls, "未达 1s 门限不重复查报价")
    hudView:UpdateHud({ permStats = { len = 2 }, runStats = {}, serverTime = 100.0 }, nil, 101.2)
    assert.is_true(quoteCalls > callsAfterOpen, "serverTime 不变但当前时间已过时仍刷新报价")
    assert.are.equal("137", fx.byName.label_statDetailPriceAmount.Text)
  end)

  it("属性详情打开后闲置不调 UpdateHud 仅泵帧 tick 也在报价变化 1 秒后刷新金额", function()
    local price = 100
    local fx = RelayoutEnv.make_relayout_env({
      sw = 1920,
      sh = 1080,
      localUserId = "p1",
      commodityService = {
        GetGoodsInfo = function()
          return { Price = { [RelayoutEnv.CURRENCY_TYPE.GOLD] = price } }
        end,
      },
    })
    local client = ClientInit.Init({ env = fx.env })
    local hudView = client.views.hud
    hudView:UpdateHud({ permStats = { len = 2 }, runStats = {} }, nil, 100.0)
    fx.byName.btn_statPlus_len.OnClicked:Fire("p1")
    assert.is_true(fx.byName.panel_statDetail.Visible)
    assert.are.equal("100", fx.byName.label_statDetailPriceAmount.Text)

    price = 158
    fx.set_time(100.5)
    fx.frameSignal:Fire(0.5)
    assert.are.equal("100", fx.byName.label_statDetailPriceAmount.Text, "未达 1 秒桶不刷新")

    fx.set_time(101.2)
    fx.frameSignal:Fire(0.7)
    assert.are.equal("158", fx.byName.label_statDetailPriceAmount.Text, "帧 tick 达 1 秒刷新报价")
    ClientInit.Destroy()
  end)

  it("M-5 与 高6 Q/R 键标深底白字深描边且冷却整秒未变不重复 tostring", function()
    local fx = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080, localUserId = "p1" })
    local client = ClientInit.Init({ env = fx.env })
    local hudView = client.views.hud
    local stats = {
      expandCdRemain = 9.4,
      defenseCdRemain = 12.2,
      canUseExpand = false,
      canUseDefense = false,
    }
    hudView:UpdateHud(stats, nil, 100.0)

    for _, pair in ipairs({
      { key = "label_skillExpandKey", badge = "badge_skillExpandKey" },
      { key = "label_skillDefenseKey", badge = "badge_skillDefenseKey" },
    }) do
      local lbl = fx.byName[pair.key]
      local badge = fx.byName[pair.badge]
      assert.is_true(lbl.OutlineEnabled == true)
      assert.is_near(STYLE.ICE_SNOW_TEXT_COLOR.r, lbl.TextColor.r, 1e-6, pair.key .. " 文字须为雪白")
      assert.is_near(STYLE.ICE_SNOW_TEXT_COLOR.g, lbl.TextColor.g, 1e-6, pair.key .. " 文字须为雪白")
      assert.is_near(STYLE.ICE_OUTLINE_COLOR.r, lbl.OutlineColor.r, 1e-6, pair.key .. " 描边须为深色")
      assert.is_near(STYLE.ICE_OUTLINE_COLOR.g, lbl.OutlineColor.g, 1e-6, pair.key .. " 描边须为深色")
      assert.is_near(STYLE.ICE_DEEP_BG_COLOR.r, badge.Color.r, 1e-6, pair.badge .. " 徽标底须为深色")
    end

    local origToString = tostring
    local numToStringCalls = 0
    _G.tostring = function(v, ...)
      if type(v) == "number" then
        numToStringCalls = numToStringCalls + 1
      end
      return origToString(v, ...)
    end
    local ok, err = pcall(function()
      for i = 1, 5 do
        hudView._skill:update({
          expandCdRemain = 9.4,
          defenseCdRemain = 12.2,
          canUseExpand = false,
          canUseDefense = false,
        }, 100.0 + i * 0.01, hudView.api)
      end
    end)
    _G.tostring = origToString
    assert.is_true(ok, err)
    assert.are.equal(0, numToStringCalls, "冷却整数桶未变时平台帧不得重复 tostring")
  end)

  it("高 左上 Top3 面板与第 2/3 行避让完整左上原生栏及帽子图标实测包络", function()
    local fx = RelayoutEnv.make_relayout_env({
      sw = 1920,
      sh = 1080,
      localUserId = "p1",
      syncCameraOnResize = true,
    })
    local client = ClientInit.Init({ env = fx.env })
    local hudView = client.views.hud
    hudView:UpdateMiniBoard({
      entries = {
        { name = "甲", kills = 10 },
        { name = "乙", kills = 8 },
        { name = "丙", kills = 6 },
      },
      myRank = 4,
      myKills = 3,
    })

    for _, vp in ipairs(VIEWPORTS) do
      fx.set_device_resolution(vp[1], vp[2])
      fx.frameSignal:Fire()
      local sw, sh = vp[1], vp[2]
      local layout = UiLayout.Compute(sw, sh)
      assert.is_table(layout.zones.topLeftHat, vp[3] .. " 须提供左上帽子原生局部避让区")
      local coreScale = math.min(sh / 1080, sw / 1920, 1.0)
      local measuredHat = {
        x1 = 264 * coreScale,
        x2 = 351 * coreScale,
        y1 = sh - 159 * coreScale,
        y2 = sh - 70 * coreScale,
      }
      for _, nodeName in ipairs({ "panel_miniBoard", "label_miniRow_2", "label_miniRow_3", "btn_openBoards" }) do
        local rect = compute_screen_rect(fx.byName[nodeName], fx.rootNode)
        assert.are.equal(0.0, overlap_area(rect, layout.zones.topLeftSys), vp[3] .. " " .. nodeName .. " vs topLeftSys")
        assert.are.equal(0.0, overlap_area(rect, layout.zones.topLeftHat), vp[3] .. " " .. nodeName .. " vs topLeftHat")
        assert.are.equal(0.0, overlap_area(rect, measuredHat), vp[3] .. " " .. nodeName .. " vs 实测帽子图标")
      end
    end
  end)

  it("一般1/6 ADR-0001 登记机械扫描动态 UI 清单且重学起点文档与代码一致", function()
    local function read_doc(path)
      local f = assert(io.open(path, "rb"))
      local txt = f:read("*a")
      f:close()
      return txt
    end
    local adr1 = read_doc("docs/adr/0001-ui-multi-aspect-adaptation.md")
    for _, path in ipairs({
      "client/hud/ui_hud_view.lua",
      "client/hud/hud_survival_section.lua",
      "client/hud/hud_stats_section.lua",
      "client/hud/hud_item_miniboard_section.lua",
      "client/hud/hud_feedback_arrow_section.lua",
      "client/hud/hud_tutorial_section.lua",
      "client/hud/hud_skill_section.lua",
      "client/ui_kit/price_display.lua",
      "client/menus/ui_respawn_shop_view.lua",
      "client/menus/ui_leaderboard_view.lua",
      "client/devtools/gm/ui_gm_panel.lua",
    }) do
      assert.is_true(adr1:find(path, 1, true) ~= nil, "ADR-0001 动态 UI 清单须登记 " .. path)
    end
    local adr2 = read_doc("docs/adr/0002-combat-status-semantics.md")
    local glossary = read_doc("GLOSSARY.md")
    assert.is_true(adr2:find("按存档适用步骤起步", 1, true) ~= nil, "ADR-0002 重学起点按存档适用步骤")
    assert.is_true(glossary:find("按存档适用步骤起步", 1, true) ~= nil, "GLOSSARY 重学起点按存档适用步骤")
  end)

  it("商城面板与详情及取消确认按钮全画幅对左上帽区包络与左右原生栏零重叠", function()
    local fx = RelayoutEnv.make_relayout_env({
      sw = 1920,
      sh = 1080,
      localUserId = "p1",
      syncCameraOnResize = true,
    })
    local client = ClientInit.Init({ env = fx.env })
    local respawnView = client.views.respawn
    respawnView:UpdateRespawn({
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 10.0,
      respawnTotal = 16.0,
      displaySeconds = 10,
      respawnCount = 0,
      permRespawnCharmCount = 0,
      permStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
    }, nil)
    respawnView:OpenDetail(GOODS_ID.PERM_CNT)

    for _, vp in ipairs(VIEWPORTS) do
      fx.set_device_resolution(vp[1], vp[2])
      fx.frameSignal:Fire()
      local sw, sh = vp[1], vp[2]
      local layout = UiLayout.Compute(sw, sh)
      local coreScale = math.min(sh / 1080, sw / 1920, 1.0)
      local measuredHat = {
        x1 = 264 * coreScale,
        x2 = 351 * coreScale,
        y1 = sh - 159 * coreScale,
        y2 = sh - 70 * coreScale,
      }
      local names = {
        "panel_respawnShop", "panel_shopGoodsDetail",
        "btn_cancelPause", "btn_shopDetailConfirm", "btn_shopDetailCancel",
      }
      for _, nodeName in ipairs(names) do
        local node = fx.byName[nodeName]
        assert.is_not_nil(node, vp[3] .. " 节点存在 " .. nodeName)
        local rect = compute_screen_rect(node, fx.rootNode)
        assert.are.equal(0.0, overlap_area(rect, layout.zones.topLeftHat), vp[3] .. " " .. nodeName .. " vs topLeftHat")
        assert.are.equal(0.0, overlap_area(rect, measuredHat), vp[3] .. " " .. nodeName .. " vs 实测帽图标")
        assert.are.equal(0.0, overlap_area(rect, layout.zones.leftSysRail), vp[3] .. " " .. nodeName .. " vs leftSysRail")
        assert.are.equal(0.0, overlap_area(rect, layout.zones.rightSysRail), vp[3] .. " " .. nodeName .. " vs rightSysRail")
        assert.is_true(rect.x1 >= -0.01 and rect.y1 >= -0.01 and rect.x2 <= sw + 0.01 and rect.y2 <= sh + 0.01,
          vp[3] .. " " .. nodeName .. " 不超出屏幕边界")
        assert.is_true(rect.w > 16 and rect.h > 8, vp[3] .. " " .. nodeName .. " 按钮/面板尺寸不挤爆")
      end
    end
  end)
end)
