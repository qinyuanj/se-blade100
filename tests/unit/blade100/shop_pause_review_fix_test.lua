local Config = require("common.kernel.api").Config
local ClientInit = require("client.app.api").Bootstrap
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime
local RelayoutEnv = require("tests.support.relayout_test_env")

local GOODS_ID = Config.GOODS_ID

local function make_harness()
  local host = FakeHost.new({ start_time = 100.0, seed = 25199 })
  local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
  local quoteCalls = 0
  local commodityService = {
    GetGoodsInfo = function()
      quoteCalls = quoteCalls + 1
      return { Price = { [RelayoutEnv.CURRENCY_TYPE.GOLD] = 100 } }
    end,
    ShowGoodsPurchasePanel = function()
      return true
    end,
  }
  local fx = RelayoutEnv.make_relayout_env({
    sw = 1920,
    sh = 1080,
    localUserId = "hero",
    playerState = Config.PLAYER_STATE.ALIVE,
    commodityService = commodityService,
  })
  local uiCursor, fxCursor = 0, 0
  local function sync_char_attrs()
    local snap = rt:get_player_snapshot("hero")
    local char = fx.env.game:GetService("Players").LocalPlayer.Character
    if snap and char and char.attrs then
      char.attrs[Config.ATTRS.STATE] = snap.state
      char.attrs[Config.ATTRS.LIFE_ID] = snap.lifeId
    end
  end
  local function pump()
    local messages = host:get_ui_messages()
    for i = uiCursor + 1, #messages do
      local msg = messages[i]
      if msg.target == "hero" or msg.target == "all" then
        fx.set_time(host.ports.clock.now())
        sync_char_attrs()
        fx.stateSignal:Fire(msg.payload)
      end
    end
    uiCursor = #messages
    local batches = host:get_fx_batches()
    for i = fxCursor + 1, #batches do
      fx.fxSignal:Fire({ events = batches[i] })
    end
    fxCursor = #batches
  end
  rt:on_player_join("hero", "Hero")
  local client = ClientInit.Init({
    env = fx.env,
    sendIntent = function(payload)
      return rt:on_intent("hero", payload)
    end,
  })
  pump()
  local function advance(seconds)
    local dt = Config.FIXED_DT
    local steps = math.max(1, math.floor(seconds / dt + 1e-6))
    host:tick_frames(rt, steps, dt)
    pump()
    fx.set_time(host.ports.clock.now())
    fx.frameSignal:Fire()
  end
  return {
    fx = fx,
    host = host,
    rt = rt,
    client = client,
    advance = advance,
    pump = pump,
    snapshot = function()
      return rt:get_player_snapshot("hero")
    end,
    quote_calls = function()
      return quoteCalls
    end,
    reset_quote_calls = function()
      quoteCalls = 0
    end,
    kill_hero = function()
      CombatTestHelpers.gm_kill_self(rt, "hero")
      pump()
    end,
    click_card = function(gid)
      fx.byName["panel_shopCard_" .. gid].OnClicked:Fire("hero")
      pump()
    end,
    click_confirm = function()
      fx.byName.btn_shopDetailConfirm.OnClicked:Fire("hero")
      pump()
    end,
  }
end

describe("issue 236 评审修复：详情暂停闭环与商城热路径", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("M-1 详情内拉起官方弹窗后触摸详情空白同步关闭详情且预算只扣一次", function()
    local h = make_harness()
    h.kill_hero()
    local view = h.client.views.respawn
    h.click_card(GOODS_ID.PERM_CNT)
    h.advance(2.0)
    h.click_confirm()
    assert.is_true(view:IsDetailOpen())
    assert.is_true(h.snapshot().respawnPaused)

    h.fx.byName.panel_shopGoodsDetail.OnTouchBegan:Fire("hero")
    h.pump()
    local snap = h.snapshot()
    assert.is_false(snap.respawnPaused, "支付取消后恢复倒计时")
    assert.is_false(view:IsDetailOpen(), "支付取消后详情同步关闭")
    assert.is_false(h.fx.byName.panel_shopGoodsDetail.Visible)
    assert.is_near(13.0, snap.respawnPauseBudget, 0.15, "只扣实际暂停经过时间")
    h.advance(1.0)
    assert.is_near(snap.respawnPauseBudget, h.snapshot().respawnPauseBudget, 1e-5, "后续不再重复扣预算")
    assert.is_true(h.snapshot().respawnRemain < snap.respawnRemain - 0.5)
  end)

  it("M-1 详情内普通商品购买成功后同步关闭详情并恢复倒计时", function()
    local h = make_harness()
    h.kill_hero()
    local view = h.client.views.respawn
    h.click_card(GOODS_ID.PERM_CNT)
    h.advance(2.0)
    h.click_confirm()
    local res = h.rt:on_purchase_completed("hero", GOODS_ID.PERM_CNT, 1, "tx-review-m1-perm")
    assert.is_true(res.ok)
    h.pump()
    local snap = h.snapshot()
    assert.is_false(snap.respawnPaused)
    assert.is_false(view:IsDetailOpen(), "购买成功后详情同步关闭")
    assert.is_false(h.fx.byName.panel_shopGoodsDetail.Visible)
    assert.is_near(13.0, snap.respawnPauseBudget, 0.15)
    h.advance(1.0)
    assert.is_near(snap.respawnPauseBudget, h.snapshot().respawnPauseBudget, 1e-5, "购买关闭后服务端不重复扣预算")
  end)

  it("一般10 纯详情暂停横幅写明关闭详情恢复而非点任意处恢复", function()
    local h = make_harness()
    h.kill_hero()
    h.click_card(GOODS_ID.PERM_CNT)
    h.advance(0.5)
    local txt = h.fx.byName.label_pauseLockText.Text
    assert.is_true(txt:find("关闭详情恢复倒计时", 1, true) ~= nil, txt)
    assert.is_nil(txt:find("支付中已暂停", 1, true), txt)
    assert.is_nil(txt:find("点任意处恢复", 1, true), txt)

    h.fx.byName.btn_cancelPause.OnClicked:Fire("hero")
    h.pump()
    assert.is_false(h.snapshot().respawnPaused)
    assert.is_false(h.client.views.respawn:IsDetailOpen())
  end)

  it("暂停横幅文案在各画幅下自适应宽度不超出标签框且不与按钮重叠", function()
    local EuiPrimitives = require("client.ui_kit.eui_primitives")
    local compute_screen_rect = RelayoutEnv.compute_screen_rect
    local overlap_area = RelayoutEnv.overlap_area
    local dims = {
      { 1920, 1080, "16:9" },
      { 1920, 1200, "16:10" },
      { 1920, 1440, "4:3" },
      { 1920, 928, "19:9" },
      { 1920, 864, "20:9" },
      { 1024, 640, "free-1024x640" },
      { 1024, 576, "free-1024x576" },
    }
    local modes = {
      {
        tag = "detail",
        text = "关闭详情恢复",
        enter = function(h)
          h.click_card(GOODS_ID.PERM_CNT)
        end,
      },
      {
        tag = "prompt",
        text = "点面板空白或恢复按钮",
        enter = function(h)
          h.click_card(GOODS_ID.PERM_CNT)
          h.click_confirm()
        end,
      },
      {
        tag = "pay",
        text = "点面板空白或恢复按钮",
        enter = function(h)
          h.fx.byName["btn_shop_" .. GOODS_ID.KEEP_RESPAWN].OnClicked:Fire("hero")
          h.pump()
        end,
      },
    }

    for _, mode in ipairs(modes) do
      local h = make_harness()
      h.kill_hero()
      mode.enter(h)
      for _, dim in ipairs(dims) do
        local sw, sh, tag = dim[1], dim[2], dim[3]
        h.fx.set_device_resolution(sw, sh)
        h.advance(0.11)
        h.pump()

        local lbl = h.fx.byName.label_pauseLockText
        local btn = h.fx.byName.btn_cancelPause
        assert.is_true(h.fx.byName.panel_pauseLockBanner.Visible, tag .. " " .. mode.tag .. " banner visible")
        assert.is_true(tostring(lbl.Text):find(mode.text, 1, true) ~= nil, tag .. " " .. mode.tag .. " text=" .. tostring(lbl.Text))
        local est = EuiPrimitives.estimate_text_width(lbl.Text or "", lbl.FontSize or 0)
        assert.is_true((lbl.FontSize or 0) >= 9, tag .. " " .. mode.tag .. " readable font size: " .. tostring(lbl.FontSize))
        assert.is_true(
          est <= lbl.Size.x + 1,
          string.format("%s %s text overflow: est=%.1f boxW=%.1f btnW=%.1f bannerW=%.1f fs=%s text=%s", tag, mode.tag, est, lbl.Size.x, btn.Size.x, h.fx.byName.panel_pauseLockBanner.Size.x, tostring(lbl.FontSize), tostring(lbl.Text))
        )
        local lblRect = compute_screen_rect(lbl, h.fx.rootNode)
        local btnRect = compute_screen_rect(btn, h.fx.rootNode)
        assert.are.equal(0, overlap_area(lblRect, btnRect), tag .. " " .. mode.tag .. " label vs cancel btn")
      end
      ClientInit.Destroy()
    end
  end)

  it("高7 本地倒计时轻量 tick 不重复查询报价仍更新进度与倒计时", function()
    local h = make_harness()
    h.kill_hero()
    h.advance(0.1)
    h.reset_quote_calls()
    local progressNode = h.fx.byName.progress_respawn or h.client.views.respawn.nodes.progressBar
    local beforePct = progressNode.Percent
    for _ = 1, 10 do
      h.advance(0.05)
    end
    assert.are.equal(0, h.quote_calls(), "0.5s 本地 tick 不得重新查询全部商品报价")
    assert.is_true(progressNode.Percent < beforePct, "进度条仍随剩余等待更新")
    assert.is_not_nil(h.fx.byName.label_respawnCountdown.Text:match("^%d+s$"))
  end)

  it("一般9 商城详情状态只保留单一内部真源与公开查询方法", function()
    local h = make_harness()
    local view = h.client.views.respawn
    view:OpenDetail(GOODS_ID.PERM_LEN)
    assert.are.equal(GOODS_ID.PERM_LEN, view:GetDetailGoodsId())
    assert.is_nil(rawget(view, "detailGoodsId"))
    assert.is_nil(view.open_detail)
    assert.is_nil(view.close_detail)
    assert.is_nil(view.confirm_detail_purchase)
    view:CloseDetail()
    assert.is_nil(view:GetDetailGoodsId())
  end)
end)
