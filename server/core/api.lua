-- 模块公开门面（server/core）：外部调用方仅允许经本文件引入本模块能力。
local Rng = require("server.core.rng")
local SpatialGrid = require("server.core.spatial_grid")
local StateMatrix = require("server.core.state_matrix")

return {
  Rng = Rng,
  SpatialGrid = SpatialGrid,
  StateMatrix = StateMatrix,
}
