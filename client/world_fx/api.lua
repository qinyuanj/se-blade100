-- 模块公开门面（client/world_fx）：外部调用方仅允许经本文件引入本模块能力。
local BladeRenderer = require("client.world_fx.blade_renderer")
local FxPlayer = require("client.world_fx.fx_player")
local SeWorldAdapter = require("client.world_fx.se_world_adapter")

return {
  BladeRenderer = BladeRenderer,
  FxPlayer = FxPlayer,
  SeWorldAdapter = SeWorldAdapter,
}
