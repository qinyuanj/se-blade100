local Config = require("common.kernel.api").Config
local PresentationRules = require("common.protocol.presentation_rules")
local FxPlayer = require("client.world_fx.fx_player")
local VisualAssets = require("client.ui_kit.api").VisualAssets
local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")

describe("issue 236 评审修复：招式与防御表现门控", function()
  it("M-3 属性未过期但扩张结束时间未同步时仍合并 HUD 缓存", function()
    local gate = PresentationRules.new_event_gate()
    local now = 100.0
    assert.is_true(gate.observe_hud("p1", {
      state = Config.PLAYER_STATE.ALIVE,
      lifeId = 7,
      serverTime = now,
      expandRemain = 2.0,
      defenseRemain = 0.0,
    }))
    local flags = gate.resolve_state_flags("p1", {
      [Config.ATTRS.LIFE_ID] = 7,
    }, now + 0.01)
    assert.is_true(flags.blade_expand, "非 stale 分支必须合并 hud.expandEnd")
  end)

  it("M-4 近处他人防御拼刀使用通用特效池与空间音且不占用本人冷却", function()
    local now = 100.0
    local attrsByUid = {
      p2 = { [Config.ATTRS.SKILL_DEFENSE_END] = now + 1.0 },
      p3 = { [Config.ATTRS.SKILL_DEFENSE_END] = now + 1.0 },
      p1 = { [Config.ATTRS.SKILL_DEFENSE_END] = now + 1.0 },
    }
    local adapter = MemoryWorldFxAdapter.new({
      start_time = now,
      local_user_id = "p1",
      local_pos = { x = 0, y = 2, z = 0 },
      player_positions = {
        p1 = { x = 0, y = 2, z = 0 },
        p2 = { x = 5, y = 2, z = 0 },
        p3 = { x = 6, y = 2, z = 0 },
      },
      get_player_attrs = function(uid)
        return attrsByUid[uid]
      end,
    })
    local player = FxPlayer.new(adapter, nil, function()
      return "p1"
    end)
    local cfg = VisualAssets.FX_ASSETS.blade_defense

    player:handle_event({
      type = "blade_clash",
      playerA = "p2",
      playerB = "p3",
      defendA = true,
      x = 5.5,
      y = 2,
      z = 0,
    }, now)

    assert.are.equal(0, #player.localEffectPool, "他人拼刀不得占用本人特效池")
    local shardInGeneral = false
    for _, slot in ipairs(player.generalEffectPool) do
      if slot.assetId == cfg.shardEffectId and slot.importance == VisualAssets.FX_IMPORTANCE.NEARBY then
        shardInGeneral = true
      end
    end
    assert.is_true(shardInGeneral, "近处他人碎冰晶屑应进入通用特效池")
    assert.are_not.equal(now, player.lastDefenseClashSoundTime, "他人拼刀不得写入本人碰撞声限流时间")

    local ownSoundBefore = #adapter:get_created_sounds_3d()
    player:handle_event({
      type = "blade_clash",
      playerA = "p1",
      playerB = "p3",
      defendA = true,
      x = 2,
      y = 2,
      z = 0,
    }, now + 0.01)
    assert.are.equal(now + 0.01, player.lastDefenseClashSoundTime, "紧邻他人拼刀后本人真实防御拼刀音效不得被吞")
    assert.is_true(#adapter:get_created_sounds_3d() > ownSoundBefore or #player.localSoundPool > 0)
    player:destroy()
  end)
end)
