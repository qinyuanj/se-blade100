local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local UiStyle = require("client.ui_kit.api").UiStyle
local UiLayout = require("client.ui_kit.api").UiLayout
local ClientInit = require("client.app.api").Bootstrap
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Runtime = require("server.app.api").Runtime
local RelayoutEnv = require("tests.support.relayout_test_env")

local compute_screen_rect = RelayoutEnv.compute_screen_rect
local overlap_area = RelayoutEnv.overlap_area
local assert_inside = RelayoutEnv.assert_inside
local GOODS_ID = Config.GOODS_ID
local CURRENCY_TYPE = RelayoutEnv.CURRENCY_TYPE

local function make_shop_harness(opts)
  opts = opts or {}
  local host = FakeHost.new({
    start_time = opts.startTime or 100.0,
    seed = opts.seed or 24810,
  })
  local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })
  local prices = {}
  local paymentPrompts = {}
  local commodityService = {
    GetGoodsInfo = function(_, goodsId)
      local price = prices[goodsId]
      if type(price) ~= "table" then
        return nil
      end
      return { Price = price }
    end,
    ShowGoodsPurchasePanel = function(_, player, goodsId, showTime)
      paymentPrompts[#paymentPrompts + 1] = {
        goodsId = goodsId,
        userId = player and player.UserId,
        showTime = showTime,
      }
    end,
  }
  local fx = RelayoutEnv.make_relayout_env({
    sw = opts.sw or 1922,
    sh = opts.sh or 1080,
    localUserId = "hero",
    playerState = Config.PLAYER_STATE.DEAD,
    commodityService = commodityService,
  })
  local uiCursor = 0
  local fxCursor = 0
  local function sync_char_attrs()
    local snap = rt:get_player_snapshot("hero")
    local char = fx.env.game:GetService("Players").LocalPlayer.Character
    if snap and char and char.attrs then
      char.attrs[Config.ATTRS.STATE] = snap.state
      if Config.ATTRS.LIFE_ID then
        char.attrs[Config.ATTRS.LIFE_ID] = snap.lifeId
      end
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
    local fxBatches = host:get_fx_batches()
    for i = fxCursor + 1, #fxBatches do
      fx.fxSignal:Fire({ events = fxBatches[i] })
    end
    fxCursor = #fxBatches
  end
  rt:on_player_join("killer", "Killer")
  rt:on_player_join("hero", "Hero")
  CombatTestHelpers.skip_tutorial(rt, "killer")
  CombatTestHelpers.skip_tutorial(rt, "hero")
  ClientInit.Init({
    env = fx.env,
    sendIntent = function(payload)
      return rt:on_intent("hero", payload)
    end,
  })
  pump()
  local function advance(seconds)
    local stepDt = Config.FIXED_DT
    local steps = math.max(1, math.ceil(seconds / stepDt))
    host:tick_frames(rt, steps, stepDt)
    pump()
    fx.set_time(host.ports.clock.now())
    fx.frameSignal:Fire()
  end
  return {
    fx = fx,
    host = host,
    rt = rt,
    prices = prices,
    paymentPrompts = paymentPrompts,
    advance = advance,
    pump = pump,
    set_price = function(goodsId, currencyTypeKey, amount)
      if currencyTypeKey == nil then
        prices[goodsId] = nil
      else
        prices[goodsId] = { [currencyTypeKey] = amount }
      end
    end,
    hero_kill_streak = function(count)
      local snap = CombatTestHelpers.grant_kill_streak(host, rt, "hero", count)
      pump()
      return snap
    end,
    kill_hero = function()
      CombatTestHelpers.gm_kill_self(rt, "hero")
      pump()
    end,
  }
end

describe("blade100 #248 复活商城左右分栏与三复活语义", function()
  it("跨两条命累计击杀并保留阵亡前连杀，免费与立即复活后连杀清零", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 24801 })
    local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })

    rt:on_player_join("hero", "Hero")
    rt:on_player_join("killer", "Killer")
    CombatTestHelpers.skip_tutorial(rt, "hero")
    CombatTestHelpers.skip_tutorial(rt, "killer")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 9)

    local firstLife = CombatTestHelpers.grant_kill_streak(host, rt, "hero", 2)
    assert.are.equal(2, firstLife.killCount)
    assert.are.equal(2, firstLife.killStreak)

    CombatTestHelpers.kill_by_pvp(host, rt, "killer", "hero", { breakVictimBlades = true })
    local dead1 = rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.DEAD, dead1.state)
    assert.are.equal(2, dead1.killCount)
    assert.are.equal(0, dead1.killStreak)
    assert.are.equal(2, dead1.deathSnapshot.killStreak)

    local rs1 = Protocol.build_respawn_payload(rt.players.hero, host.ports.clock.now())
    assert.are.equal(2, rs1.killCount)
    assert.are.equal(0, rs1.killStreak)
    assert.are.equal(2, rs1.preDeathKillStreak)
    assert.is_table(rs1.preDeathStats)
    assert.are.equal(2, rs1.preDeathStats.killStreak)

    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 240, 1 / 30)
    local alive1 = rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, alive1.state)
    assert.are.equal(1, alive1.respawnCount)
    assert.are.equal(0, alive1.killStreak)
    assert.are.equal(2, alive1.killCount)

    local secondLife = CombatTestHelpers.grant_kill_streak(host, rt, "hero", 1)
    assert.are.equal(3, secondLife.killCount)
    assert.are.equal(1, secondLife.killStreak)

    CombatTestHelpers.kill_by_pvp(host, rt, "killer", "hero", { breakVictimBlades = true })
    local dead2 = rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.DEAD, dead2.state)
    assert.are.equal(3, dead2.killCount)
    assert.are.equal(0, dead2.killStreak)
    assert.are.equal(1, dead2.deathSnapshot.killStreak)

    local rs2 = Protocol.build_respawn_payload(rt.players.hero, host.ports.clock.now())
    assert.are.equal(3, rs2.killCount)
    assert.are.equal(0, rs2.killStreak)
    assert.are.equal(1, rs2.preDeathKillStreak)

    local coinRes = CombatTestHelpers.purchase_respawn(rt, "hero", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_coin_248")
    assert.is_true(coinRes.ok)
    assert.are.equal(Config.RESPAWN_MODE.COIN, coinRes.mode)
    local alive2 = rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, alive2.state)
    assert.are.equal(2, alive2.respawnCount)
    assert.are.equal(3, alive2.killCount)
    assert.are.equal(0, alive2.killStreak)
  end)

  it("免费与立即复活清空局内成长和道具，保级复活恢复阵亡快照且三种复活均清零连杀", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 24802 })
    local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })

    rt:on_player_join("killer", "Killer")
    rt:on_player_join("free", "Free")
    rt:on_player_join("coin", "Coin")
    rt:on_player_join("keep", "Keep")
    CombatTestHelpers.skip_tutorial(rt, "killer")
    CombatTestHelpers.skip_tutorial(rt, "free")
    CombatTestHelpers.skip_tutorial(rt, "coin")
    CombatTestHelpers.skip_tutorial(rt, "keep")
    CombatTestHelpers.gm_upgrade(rt, "killer", "lv", 9)

    for _, uid in ipairs({ "free", "coin", "keep" }) do
      CombatTestHelpers.gm_upgrade(rt, uid, "lv", 2)
      CombatTestHelpers.gm_upgrade(rt, uid, "cnt", 1)
      CombatTestHelpers.gm_upgrade(rt, uid, "spd", 1)
      CombatTestHelpers.gm_upgrade(rt, uid, "len", 1)
      CombatTestHelpers.gm_upgrade(rt, uid, "move", 1)
      CombatTestHelpers.gm_upgrade(rt, uid, "hp", 1)
      CombatTestHelpers.gm_give_item(rt, uid, Config.HELD_ITEM.POTION)
      local streakSnap = CombatTestHelpers.grant_kill_streak(host, rt, uid, 1)
      assert.are.equal(1, streakSnap.killStreak)
    end

    CombatTestHelpers.kill_by_pvp(host, rt, "killer", "free", { breakVictimBlades = true })
    local freeDead = rt:get_player_snapshot("free")
    assert.are.equal(Config.PLAYER_STATE.DEAD, freeDead.state)
    assert.are.equal(1, freeDead.deathSnapshot.killStreak)
    assert.are.equal(2, freeDead.deathSnapshot.runStats.lv)
    assert.are.equal(Config.HELD_ITEM.POTION, freeDead.deathSnapshot.heldItem)
    assert.is_near(8.0, freeDead.respawnRemain, 1e-9)

    host:set_player_position("killer", -160.0, 2.0, 160.0)
    host:tick_frames(rt, 239, 1 / 30)
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("free").state)
    host:tick_frames(rt, 1, 1 / 30)
    local freeAlive = rt:get_player_snapshot("free")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, freeAlive.state)
    assert.are.equal(1, freeAlive.respawnCount)
    assert.are.equal(0, freeAlive.killStreak)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, freeAlive.runStats)
    assert.are.equal("", freeAlive.heldItem)
    assert.are.equal(Config.BASE_LEVEL, freeAlive.stats.bladeLevel)
    assert.are.equal(Config.BASE_BLADE_COUNT, freeAlive.stats.bladeCount)
    assert.are.equal(Config.BASE_MAX_HEALTH, freeAlive.stats.maxHealth)

    CombatTestHelpers.kill_by_pvp(host, rt, "killer", "coin", { breakVictimBlades = true })
    local coinDead = rt:get_player_snapshot("coin")
    assert.are.equal(Config.PLAYER_STATE.DEAD, coinDead.state)
    assert.are.equal(1, coinDead.deathSnapshot.killStreak)
    local coinRes = CombatTestHelpers.purchase_respawn(rt, "coin", Config.GOODS_ID.COIN_RESPAWN, 1, "tx_coin_248b")
    assert.is_true(coinRes.ok)
    assert.are.equal(Config.RESPAWN_MODE.COIN, coinRes.mode)
    local coinAlive = rt:get_player_snapshot("coin")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, coinAlive.state)
    assert.are.equal(1, coinAlive.respawnCount)
    assert.are.equal(0, coinAlive.killStreak)
    assert.same({ lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 }, coinAlive.runStats)
    assert.are.equal("", coinAlive.heldItem)
    assert.are.equal(Config.BASE_LEVEL, coinAlive.stats.bladeLevel)
    assert.are.equal(Config.BASE_BLADE_COUNT, coinAlive.stats.bladeCount)
    assert.are.equal(Config.BASE_MAX_HEALTH, coinAlive.stats.maxHealth)

    CombatTestHelpers.kill_by_pvp(host, rt, "killer", "keep", { breakVictimBlades = true })
    local keepDead = rt:get_player_snapshot("keep")
    assert.are.equal(Config.PLAYER_STATE.DEAD, keepDead.state)
    assert.are.equal(1, keepDead.deathSnapshot.killStreak)
    assert.are.equal(1, keepDead.killCount)
    assert.are.equal(0, keepDead.killStreak)

    local permRes = rt:on_purchase_completed("keep", Config.GOODS_ID.PERM_LV, 1, "tx_perm_248")
    assert.is_true(permRes.ok)
    local rsFrozen = Protocol.build_respawn_payload(rt.players.keep, host.ports.clock.now())
    assert.are.equal(1, rsFrozen.killCount)
    assert.are.equal(1, rsFrozen.preDeathKillStreak)
    assert.are.equal(1, rsFrozen.preDeathStats.killStreak)
    assert.are.equal(1, rt:get_player_snapshot("keep").deathSnapshot.killStreak)

    local keepRes = CombatTestHelpers.purchase_respawn(rt, "keep", Config.GOODS_ID.KEEP_RESPAWN, 1, "tx_keep_248b")
    assert.is_true(keepRes.ok)
    assert.are.equal(Config.RESPAWN_MODE.KEEP, keepRes.mode)
    local keepAlive = rt:get_player_snapshot("keep")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, keepAlive.state)
    assert.are.equal(1, keepAlive.respawnCount)
    assert.are.equal(0, keepAlive.killStreak)
    assert.are.equal(1, keepAlive.killCount)
    assert.same({ lv = 2, cnt = 1, spd = 1, len = 1, move = 1, hp = 1 }, keepAlive.runStats)
    assert.are.equal(Config.HELD_ITEM.POTION, keepAlive.heldItem)
    assert.are.equal(3, keepAlive.stats.bladeLevel)
    assert.are.equal(3, keepAlive.stats.bladeCount)
    assert.are.equal(600, keepAlive.stats.maxHealth)
  end)
end)

describe("blade100 #248 复活商城左右分栏客户端", function()
  after_each(function()
    ClientInit.Destroy()
  end)

  it("左右分栏左侧约三分之一展示战绩、倒计时与蓝橙复活，右侧商品仍可浏览购买", function()
    local h = make_shop_harness()
    h.set_price(GOODS_ID.PERM_CNT, CURRENCY_TYPE.GOLD, 60)
    h.set_price(GOODS_ID.COIN_RESPAWN, CURRENCY_TYPE.GOLD, 20)
    h.set_price(GOODS_ID.KEEP_RESPAWN, CURRENCY_TYPE.GALLERY, 100)
    h.hero_kill_streak(2)
    h.kill_hero()

    local fx = h.fx
    local panelRect = compute_screen_rect(fx.byName.panel_respawnShop, fx.rootNode)
    local leftRect = compute_screen_rect(fx.byName.panel_respawnLeftSection, fx.rootNode)
    local rightRect = compute_screen_rect(fx.byName.panel_respawnRightSection, fx.rootNode)
    assert_inside(leftRect, panelRect, "left panel in modal")
    assert_inside(rightRect, panelRect, "right panel in modal")
    assert.is_true(leftRect.x2 <= rightRect.x1 + 1e-2, "left column must be left of right column")
    assert.are.equal(0, overlap_area(leftRect, rightRect), "left/right columns must not overlap")
    assert.is_true(leftRect.w / panelRect.w >= 0.28 and leftRect.w / panelRect.w <= 0.40, "left column about one third")
    assert.is_true(rightRect.w > leftRect.w, "right goods column wider than left revive column")

    assert.matches("本局累计击杀", fx.byName.label_respawnKillCaption.Text)
    assert.matches("2", fx.byName.label_respawnSummary.Text)
    assert.matches("阵亡前连杀", fx.byName.label_respawnPreDeathStreakCaption.Text)
    assert.matches("2", fx.byName.label_respawnPreDeathStreak.Text)
    assert.matches("8s", fx.byName.label_respawnCountdown.Text)

    local killCaptionRect = compute_screen_rect(fx.byName.label_respawnKillCaption, fx.rootNode)
    local killValueRect = compute_screen_rect(fx.byName.label_respawnSummary, fx.rootNode)
    local streakCaptionRect = compute_screen_rect(fx.byName.label_respawnPreDeathStreakCaption, fx.rootNode)
    local streakValueRect = compute_screen_rect(fx.byName.label_respawnPreDeathStreak, fx.rootNode)
    for _, item in ipairs({
      { killCaptionRect, "killCaption" }, { killValueRect, "killValue" },
      { streakCaptionRect, "streakCaption" }, { streakValueRect, "streakValue" },
      { compute_screen_rect(fx.byName.label_respawnCountdown, fx.rootNode), "countdown" },
    }) do
      assert_inside(item[1], leftRect, "left " .. item[2])
    end
    assert.are.equal(0, overlap_area(killValueRect, killCaptionRect), "kill value vs caption")
    assert.are.equal(0, overlap_area(streakValueRect, streakCaptionRect), "streak value vs caption")
    assert.are.equal(0, overlap_area(killValueRect, streakValueRect), "kill value vs streak value")
    assert.are.equal(0, overlap_area(killCaptionRect, streakCaptionRect), "kill caption vs streak caption")

    local coinRect = compute_screen_rect(fx.byName["btn_shop_" .. GOODS_ID.COIN_RESPAWN], fx.rootNode)
    local keepRect = compute_screen_rect(fx.byName["btn_shop_" .. GOODS_ID.KEEP_RESPAWN], fx.rootNode)
    assert_inside(coinRect, leftRect, "coin cta in left")
    assert_inside(keepRect, leftRect, "keep cta in left")
    assert.are.equal(0, overlap_area(coinRect, keepRect), "coin vs keep")
    assert.is_true(coinRect.y1 >= keepRect.y2 - 1e-2, "blue coin cta stacked above orange keep cta")
    assert.are.equal(UiStyle.STYLE.RESPAWN_CTA_BLUE_BG_COLOR.r, fx.byName["btn_shop_" .. GOODS_ID.COIN_RESPAWN].Color.r)
    assert.are.equal(UiStyle.STYLE.RESPAWN_CTA_GOLD_BG_COLOR.r, fx.byName["btn_shop_" .. GOODS_ID.KEEP_RESPAWN].Color.r)
    assert.matches("保留", fx.byName.label_keepCardDesc.Text)
    assert.matches("清零", fx.byName.label_autoRespawnStatus.Text)

    local permOrder = {
      GOODS_ID.PERM_LV, GOODS_ID.PERM_CNT, GOODS_ID.PERM_LEN,
      GOODS_ID.PERM_SPD, GOODS_ID.PERM_MOVE, GOODS_ID.PERM_HP,
    }
    local cardRects = {}
    for _, gid in ipairs(permOrder) do
      local r = compute_screen_rect(fx.byName["panel_shopCardBorder_" .. gid], fx.rootNode)
      assert_inside(r, rightRect, "perm card " .. gid .. " in right")
      cardRects[gid] = r
    end
    assert.is_near(cardRects[GOODS_ID.PERM_LV].cy, cardRects[GOODS_ID.PERM_CNT].cy, 1e-2, "perm row 0 aligned")
    assert.is_near(cardRects[GOODS_ID.PERM_CNT].cy, cardRects[GOODS_ID.PERM_LEN].cy, 1e-2, "perm row 0 aligned")
    assert.is_near(cardRects[GOODS_ID.PERM_SPD].cy, cardRects[GOODS_ID.PERM_MOVE].cy, 1e-2, "perm row 1 aligned")
    assert.is_near(cardRects[GOODS_ID.PERM_MOVE].cy, cardRects[GOODS_ID.PERM_HP].cy, 1e-2, "perm row 1 aligned")
    assert.is_true(cardRects[GOODS_ID.PERM_SPD].y2 <= cardRects[GOODS_ID.PERM_LV].y1 + 1e-2, "perm row 1 below row 0")
    assert.is_true(cardRects[GOODS_ID.PERM_LV].x1 < cardRects[GOODS_ID.PERM_CNT].x1
      and cardRects[GOODS_ID.PERM_CNT].x1 < cardRects[GOODS_ID.PERM_LEN].x1, "perm columns left to right")
    assert.is_true(cardRects[GOODS_ID.PERM_SPD].x1 < cardRects[GOODS_ID.PERM_MOVE].x1
      and cardRects[GOODS_ID.PERM_MOVE].x1 < cardRects[GOODS_ID.PERM_HP].x1, "perm row 1 columns left to right")
    local charmRect = compute_screen_rect(fx.byName["panel_shopCardBorder_" .. GOODS_ID.RESPAWN_CHARM], fx.rootNode)
    assert_inside(charmRect, rightRect, "charm card in right")
    assert.is_true(charmRect.y2 <= cardRects[GOODS_ID.PERM_HP].y1 + 1e-2, "charm card separately below six perm cards")

    local cntBtn = fx.byName["btn_shop_" .. GOODS_ID.PERM_CNT]
    cntBtn.OnClicked:Fire()
    fx.byName.btn_shopDetailConfirm.OnClicked:Fire()
    assert.are.equal(1, #h.paymentPrompts)
    assert.are.equal(GOODS_ID.PERM_CNT, h.paymentPrompts[1].goodsId)
    h.advance(0.6)
    fx.byName["btn_shop_" .. GOODS_ID.COIN_RESPAWN].OnClicked:Fire()
    assert.are.equal(2, #h.paymentPrompts)
    assert.are.equal(GOODS_ID.COIN_RESPAWN, h.paymentPrompts[2].goodsId)
  end)

  it("六种画幅原地重排避让系统栏与安全区，保留倒计时、支付暂停与交互状态", function()
    local h = make_shop_harness()
    h.set_price(GOODS_ID.KEEP_RESPAWN, CURRENCY_TYPE.GALLERY, 100)
    h.set_price(GOODS_ID.PERM_CNT, CURRENCY_TYPE.GOLD, 60)
    h.kill_hero()

    local fx = h.fx
    fx.byName["btn_shop_" .. GOODS_ID.KEEP_RESPAWN].OnClicked:Fire()
    h.advance(0.05)
    assert.is_true(fx.byName.panel_pauseLockBanner.Visible, "支付暂停横幅可见")
    local frozenCountdown = fx.byName.label_respawnCountdown.Text
    assert.matches("^8s$", frozenCountdown)

    local cases = {
      { 1920, 1440, "4:3" },
      { 1920, 1200, "16:10" },
      { 1920, 1080, "16:9" },
      { 2280, 1080, "19:9" },
      { 2400, 1080, "20:9" },
      { 1024, 640, "自由比例" },
    }
    for idx, item in ipairs(cases) do
      local sw, sh, label = item[1], item[2], item[3]
      fx.reset_create_count()
      fx.reset_find_count()
      fx.set_device_resolution(sw, sh)
      fx.set_time(h.host.ports.clock.now() + idx * 0.05)
      fx.frameSignal:Fire()

      assert.are.equal(0, fx.get_create_count(), label .. " 原地重排不得新建节点")
      assert.are.equal(0, fx.get_find_count(), label .. " 原地重排不得查找节点")

      local layout = UiLayout.Compute(sw, sh)
      local panelRect = compute_screen_rect(fx.byName.panel_respawnShop, fx.rootNode)
      assert.is_true(panelRect.x1 >= layout.leftSysRailX - 1e-2, label .. " 避让左系统栏")
      assert.is_true(panelRect.x2 <= layout.rightSysRailX + 1e-2, label .. " 避让右系统栏")
      assert.is_true(panelRect.y1 >= layout.safeBottom - 1e-2, label .. " 避让底部热区")
      assert.is_true(panelRect.y2 <= layout.topSafeY + 1e-2, label .. " 避让顶部热区")
      assert.are.equal(0, overlap_area(panelRect, layout.zones.leftSysRail), label .. " 不与左系统栏重叠")
      assert.are.equal(0, overlap_area(panelRect, layout.zones.rightSysRail), label .. " 不与右系统栏重叠")

      local leftRect = compute_screen_rect(fx.byName.panel_respawnLeftSection, fx.rootNode)
      local rightRect = compute_screen_rect(fx.byName.panel_respawnRightSection, fx.rootNode)
      assert_inside(leftRect, panelRect, label .. " 左栏在面板内")
      assert_inside(rightRect, panelRect, label .. " 右栏在面板内")
      assert.is_true(leftRect.x2 <= rightRect.x1 + 1e-2, label .. " 左右分栏")
      assert.are.equal(0, overlap_area(leftRect, rightRect), label .. " 左右栏不重叠")
      assert.is_true(leftRect.w / panelRect.w >= 0.28 and leftRect.w / panelRect.w <= 0.42, label .. " 左栏约三分之一")

      assert.is_true(fx.byName.panel_pauseLockBanner.Visible, label .. " 重排后保留支付暂停横幅")
      assert.matches("支付暂停", fx.byName.label_pauseLockText.Text)
      assert.matches("点面板空白或恢复按钮", fx.byName.label_pauseLockText.Text)
      assert.are.equal(frozenCountdown, fx.byName.label_respawnCountdown.Text, label .. " 重排后保留冻结倒计时")
      assert.are.equal("保级复活", fx.byName.label_keepCardTitle.Text)
      assert.is_true(fx.byName["img_priceIcon_" .. GOODS_ID.KEEP_RESPAWN].Visible)
      assert.are.equal("100", fx.byName["label_priceAmount_" .. GOODS_ID.KEEP_RESPAWN].Text)
      local coinRect = compute_screen_rect(fx.byName["btn_shop_" .. GOODS_ID.COIN_RESPAWN], fx.rootNode)
      local keepRect = compute_screen_rect(fx.byName["btn_shop_" .. GOODS_ID.KEEP_RESPAWN], fx.rootNode)
      assert_inside(coinRect, leftRect, label .. " 立即复活在左栏")
      assert_inside(keepRect, leftRect, label .. " 保级复活在左栏")
    end

    fx.byName.btn_cancelPause.OnClicked:Fire()
    h.advance(0.05)
    assert.is_false(fx.byName.panel_pauseLockBanner.Visible, "取消支付后恢复倒计时")
    local remainBefore = h.rt:get_player_snapshot("hero").respawnRemain
    h.advance(0.3)
    local remainAfter = h.rt:get_player_snapshot("hero").respawnRemain
    assert.is_true(remainAfter < remainBefore - 0.1, "取消暂停后倒计时继续推进")

    local promptsBefore = #h.paymentPrompts
    fx.byName["btn_shop_" .. GOODS_ID.PERM_CNT].OnClicked:Fire()
    fx.byName.btn_shopDetailConfirm.OnClicked:Fire()
    assert.are.equal(promptsBefore + 1, #h.paymentPrompts, "重排后商品按钮仍可交互")
    assert.are.equal(GOODS_ID.PERM_CNT, h.paymentPrompts[#h.paymentPrompts].goodsId)
  end)

  it("倒计时结束免费复活并关闭商城，跨两条命累计击杀与阵亡前连杀继续刷新", function()
    local h = make_shop_harness()
    h.set_price(GOODS_ID.KEEP_RESPAWN, CURRENCY_TYPE.GALLERY, 100)
    h.hero_kill_streak(2)
    h.kill_hero()

    local fx = h.fx
    assert.is_true(fx.byName.mask_respawn.Visible)
    assert.matches("2 击杀", fx.byName.label_respawnSummary.Text)
    assert.matches("2 连杀", fx.byName.label_respawnPreDeathStreak.Text)

    h.advance(7.9)
    assert.are.equal(Config.PLAYER_STATE.DEAD, h.rt:get_player_snapshot("hero").state)
    assert.is_true(fx.byName.mask_respawn.Visible)

    h.advance(0.2)
    local alive = h.rt:get_player_snapshot("hero")
    assert.are.equal(Config.PLAYER_STATE.ALIVE, alive.state)
    assert.are.equal(1, alive.respawnCount)
    assert.are.equal(2, alive.killCount)
    assert.are.equal(0, alive.killStreak)
    assert.is_false(fx.byName.mask_respawn.Visible, "免费复活后关闭复活商城")

    h.hero_kill_streak(1)
    h.kill_hero()
    assert.is_true(fx.byName.mask_respawn.Visible)
    assert.matches("3 击杀", fx.byName.label_respawnSummary.Text)
    assert.matches("1 连杀", fx.byName.label_respawnPreDeathStreak.Text)
  end)
end)
