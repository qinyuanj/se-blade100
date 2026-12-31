local Config = require("common.kernel.api").Config
local ClientInit = require("client.app.api").Bootstrap
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime
local Economy = require("server.shop_rank.economy")
local RelayoutEnv = require("tests.support.relayout_test_env")

local GOODS_ID = Config.GOODS_ID
local INTENT_KIND = Config.INTENT_KIND

local function make_harness()
  local host = FakeHost.new({ start_time = 100.0, seed = 23621 })
  local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
  local commodityService = {
    GetGoodsInfo = function()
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
  local uiCursor = 0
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
    fx.frameSignal:Fire(dt)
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
  }
end

describe("第二轮评审商城闭环：暂停归属、离房待写与轻量刷新", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("M-1 A 详情取消后打开 B，A 的迟到成交不释放 B 暂停也不耗 B 预算", function()
    local h = make_harness()
    CombatTestHelpers.gm_kill_self(h.rt, "hero")
    h.pump()
    local fx = h.fx
    local view = h.client.views.respawn

    fx.byName["panel_shopCard_" .. GOODS_ID.PERM_CNT].OnClicked:Fire("hero")
    h.pump()
    h.advance(1.0)
    fx.byName.btn_shopDetailConfirm.OnClicked:Fire("hero")
    h.pump()
    assert.is_true(view:IsDetailOpen())
    assert.is_true(h.snapshot().respawnPaused)
    local aToken = h.snapshot() and h.rt.players.hero.respawnPauseToken or nil

    fx.byName.panel_shopGoodsDetail.OnTouchBegan:Fire("hero")
    h.pump()
    assert.is_false(view:IsDetailOpen(), "取消 A 应关闭 A 详情")
    assert.is_false(h.snapshot().respawnPaused, "取消 A 后服务端已释放旧暂停")

    fx.byName["panel_shopCard_" .. GOODS_ID.PERM_LEN].OnClicked:Fire("hero")
    h.pump()
    h.advance(0.5)
    assert.are.equal(GOODS_ID.PERM_LEN, view:GetDetailGoodsId())
    local pausedB = h.snapshot()
    assert.is_true(pausedB.respawnPaused)
    local pauseEndB = pausedB.respawnPauseEnd
    local remainB = pausedB.respawnRemain
    local budgetB = pausedB.respawnPauseBudget

    local lateA = h.rt:on_purchase_completed("hero", GOODS_ID.PERM_CNT, 1, "tx-late-A-round2")
    assert.is_true(lateA.ok, "A 已实际付费成交仍应发放 A 商品")
    h.pump()
    local afterLateA = h.snapshot()
    assert.are.equal(GOODS_ID.PERM_LEN, view:GetDetailGoodsId(), "A 迟到成交不得关闭 B 详情")
    assert.is_true(afterLateA.respawnPaused, "A 迟到成交不得释放 B 的暂停")
    assert.is_true(fx.byName.panel_pauseLockBanner.Visible)
    assert.is_near(pauseEndB, afterLateA.respawnPauseEnd, 1e-6, "B 暂停截止时间不被重置或提前")
    assert.is_near(remainB, afterLateA.respawnRemain, 1e-5, "B 倒计时保持冻结")
    assert.is_near(budgetB, afterLateA.respawnPauseBudget, 0.1, "B 暂停预算不重复扣减")

    local staleCancel = h.rt:on_intent("hero", {
      kind = INTENT_KIND.CANCEL_RESPAWN_PAUSE,
      goodsId = GOODS_ID.PERM_CNT,
      pauseToken = aToken,
    })
    assert.is_false(staleCancel.ok, "带旧持有者标识的取消不得释放 B 暂停")
    assert.is_true(h.snapshot().respawnPaused)

    h.advance(1.0)
    assert.is_true(h.snapshot().respawnPaused, "B 剩余共享预算内仍保持暂停")
    fx.byName.btn_shopDetailCancel.OnClicked:Fire("hero")
    h.pump()
    assert.is_false(view:IsDetailOpen(), "B 自身取消正常关闭 B 详情")
    assert.is_false(h.snapshot().respawnPaused, "B 自身取消正常释放 B 暂停")
    assert.is_true(h.snapshot().respawnPauseBudget < budgetB - 1.2, "B 取消只扣 B 实际暂停段时长")

    -- B 重新打开详情并走 B 自身成交正常释放
    fx.byName["panel_shopCard_" .. GOODS_ID.PERM_LEN].OnClicked:Fire("hero")
    h.pump()
    fx.byName.btn_shopDetailConfirm.OnClicked:Fire("hero")
    h.pump()
    assert.is_true(h.snapshot().respawnPaused, "B 再次发起购买后重新持有暂停")
    local bGoods = GOODS_ID.PERM_LEN
    local resB = h.rt:on_purchase_completed("hero", bGoods, 1, "tx-b-self-round2")
    assert.is_true(resB.ok)
    h.pump()
    assert.is_false(h.snapshot().respawnPaused, "B 自身成交正常释放暂停")
    assert.is_false(view:IsDetailOpen(), "B 自身成交按裁决同步关闭 B 详情")
  end)

  it("一般10 暂停文案绑定真实可点区域且详情取消按钮按模式显示", function()
    local h = make_harness()
    CombatTestHelpers.gm_kill_self(h.rt, "hero")
    h.pump()
    local fx = h.fx
    fx.byName["panel_shopCard_" .. GOODS_ID.PERM_CNT].OnClicked:Fire("hero")
    h.pump()
    h.advance(0.2)
    assert.are.equal("关闭详情", fx.byName.label_shopDetailCancel.Text)

    fx.byName.btn_shopDetailConfirm.OnClicked:Fire("hero")
    h.pump()
    assert.are.equal("取消支付", fx.byName.label_shopDetailCancel.Text)
    local promptTxt = fx.byName.label_pauseLockText.Text
    assert.is_true(promptTxt:find("点面板空白或恢复按钮", 1, true) ~= nil, promptTxt)
    assert.is_nil(promptTxt:find("点任意处", 1, true), promptTxt)

    fx.byName.btn_cancelPause.OnClicked:Fire("hero")
    h.pump()
    fx.byName["btn_shop_" .. GOODS_ID.KEEP_RESPAWN].OnClicked:Fire("hero")
    h.pump()
    h.advance(0.2)
    local payTxt = fx.byName.label_pauseLockText.Text
    assert.is_true(payTxt:find("点面板空白或恢复按钮", 1, true) ~= nil, payTxt)
    assert.is_nil(payTxt:find("点任意处", 1, true), payTxt)
  end)

  it("M-1 客户端在 A 取消回包晚于 B 暂停请求到达时不丢 B 的暂停请求与后续释放", function()
    local HudController = require("client.hud.hud_controller").HudController
      or require("client.hud.hud_controller")
    local sent = {}
    local hudWithHost = HudController.new({
      localUserId = "hero",
      send_intent = function(payload)
        sent[#sent + 1] = payload
      end,
    })
    local base = {
      kind = "respawn_state",
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 10.0,
      respawnTotal = 10.0,
      lifeId = 1,
      serverTime = 100.0,
      killCount = 0,
      respawnPauseBudget = 15.0,
    }
    local function push(extra)
      local p = {}
      for k, v in pairs(base) do p[k] = v end
      for k, v in pairs(extra or {}) do p[k] = v end
      hudWithHost:on_state_message(p, nil, 100.0)
    end
    push({ isPaused = false })
    hudWithHost:on_detail_goods_changed(GOODS_ID.PERM_CNT)
    push({ isPaused = true, pauseGoodsId = GOODS_ID.PERM_CNT, pauseToken = 7, pauseRemain = 15.0 })
    hudWithHost:cancel_paid_respawn()

    hudWithHost:on_detail_goods_changed(GOODS_ID.PERM_LEN)
    -- A 的迟到取消释放回包在 B 已发暂停请求但 B 回包未到前到达
    push({ isPaused = false, releasedGoodsId = GOODS_ID.PERM_CNT, releasedPauseToken = 7, serverTime = 100.2 })
    sent = {}
    -- 关闭 B 时必须仍发送 CANCEL（若迟到 A 回包误清 pauseRequested，这里就不会发）
    hudWithHost:on_detail_goods_changed(nil)
    local cancelSent = false
    for _, intent in ipairs(sent) do
      if intent.kind == INTENT_KIND.CANCEL_RESPAWN_PAUSE then
        cancelSent = true
      end
    end
    assert.is_true(cancelSent, "A 迟到释放回包不得吞掉 B 的后续释放请求")
    hudWithHost:destroy()
  end)

  it("高4 写端口缺失时离房先把最新快照放入重入缓存且离房只构建一次记录", function()
    local host = FakeHost.new({ start_time = 50.0, seed = 23622, perm_storage = {} })
    local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
    assert.is_true(rt:on_player_join("p1", "OfflineSave"))
    assert.is_true(rt:on_purchase_completed("p1", GOODS_ID.PERM_LV, 2, "tx-r2-lv1").ok)
    assert.is_true(rt:on_purchase_completed("p1", GOODS_ID.RESPAWN_CHARM, 1, "tx-r2-charm1").ok)

    local storagePort = host.ports.storage
    local realSave = storagePort.save_perm
    storagePort.save_perm = nil
    rt:on_player_leave("p1")
    storagePort.save_perm = realSave

    assert.is_true(rt:on_player_join("p1", "OfflineSave"))
    local rejoined = rt:get_player_snapshot("p1")
    assert.are.equal(2, rejoined.permStats.lv, "同房重进读取离房缓存中的最新等级")
    assert.are.equal(1, rejoined.permRespawnCharmCount, "同房重进读取离房缓存中的最新减时卡")

    assert.is_true(rt:on_purchase_completed("p1", GOODS_ID.PERM_HP, 1, "tx-r2-hp1").ok)
    local buildCount = 0
    local origBuild = Economy.build_perm_record
    Economy.build_perm_record = function(player)
      buildCount = buildCount + 1
      return origBuild(player)
    end
    local okLeave, errLeave = pcall(rt.on_player_leave, rt, "p1")
    Economy.build_perm_record = origBuild
    assert.is_true(okLeave, tostring(errLeave))
    assert.are.equal(1, buildCount, "一次离房写入只构建一次永久记录")
  end)

  it("高7 减时轻量 tick 同时刷新右栏减时卡与已打开详情且不查询报价", function()
    local quoteCalls = 0
    local fx = RelayoutEnv.make_relayout_env({
      sw = 1920,
      sh = 1080,
      localUserId = "p1",
      commodityService = {
        GetGoodsInfo = function()
          quoteCalls = quoteCalls + 1
          return { Price = { [RelayoutEnv.CURRENCY_TYPE.GOLD] = 100 } }
        end,
      },
    })
    local client = ClientInit.Init({ env = fx.env, sendIntent = function() end })
    local view = client.views.respawn
    local rs = {
      kind = "respawn_state",
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 8.0,
      respawnCount = 0,
      permRespawnCharmCount = 1,
      permStats = {},
      isPaused = false,
    }
    view:UpdateRespawn(rs, { killCount = 0 })
    local charmCardLabel = fx.byName["label_shopTotal_" .. GOODS_ID.RESPAWN_CHARM]
    assert.are.equal("8s → 3s", charmCardLabel.Text)
    view:OpenDetail(GOODS_ID.RESPAWN_CHARM)

    quoteCalls = 0
    local rsNext = {
      kind = "respawn_state",
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 4.0,
      respawnTotal = 8.0,
      respawnCount = 0,
      permRespawnCharmCount = 1,
      permStats = {},
      isPaused = false,
    }
    view:UpdateRespawnTick(rsNext, { killCount = 0 })
    assert.are.equal("4s → 0.5s", charmCardLabel.Text)
    assert.are.equal("购买前 复活等待 4s", fx.byName.label_shopDetailBefore.Text)
    assert.are.equal("购买后 复活等待 0.5s", fx.byName.label_shopDetailAfter.Text)
    assert.are.equal(0, quoteCalls)
  end)

  it("L-3 击杀数按 rs 优先与同命新鲜度守卫合并并正确处理重开清零", function()
    local fx = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080, localUserId = "p1" })
    local client = ClientInit.Init({ env = fx.env })
    local view = client.views.respawn
    local baseRs = {
      kind = "respawn_state",
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 8.0,
      respawnCount = 1,
      lifeId = 12,
      serverTime = 50.0,
      killCount = 5,
      permStats = {},
    }
    local summary = fx.byName.label_respawnSummary
    view:UpdateRespawn(baseRs, { lifeId = 12, serverTime = 49.0, killCount = 99 })
    assert.are.equal("5 击杀", summary.Text, "旧时间戳 HUD 不覆盖更新的 rs")

    view:UpdateRespawn(baseRs, { lifeId = 11, serverTime = 60.0, killCount = 99 })
    assert.are.equal("5 击杀", summary.Text, "跨命 HUD 不得串入当前命")

    view:UpdateRespawn(baseRs, { lifeId = 12, serverTime = 50.5, killCount = 6 })
    assert.are.equal("6 击杀", summary.Text, "同命更新鲜的 HUD 可补同拍互杀领先计数")

    local resetRs = {
      kind = "respawn_state",
      visible = true,
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 8.0,
      respawnTotal = 8.0,
      respawnCount = 0,
      lifeId = 13,
      serverTime = 60.0,
      killCount = 0,
      permStats = {},
    }
    view:UpdateRespawn(resetRs, { lifeId = 12, serverTime = 50.5, killCount = 6 })
    assert.are.equal("0 击杀", summary.Text, "沙盒重开后旧命高计数不得弹回")
    view:UpdateRespawn(resetRs, { lifeId = 13, serverTime = 60.5, killCount = 0 })
    assert.are.equal("0 击杀", summary.Text, "重开清零后同房新 HUD 保持 0")
  end)
end)
