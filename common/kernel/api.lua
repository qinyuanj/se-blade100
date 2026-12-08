-- 模块公开门面（common/kernel）：外部调用方仅允许经本文件引入本模块能力。
local Config = require("common.kernel.config")
local Geometry = require("common.kernel.geometry")
local Stats = require("common.kernel.stats")

return {
  Config = Config,
  Geometry = Geometry,
  Stats = Stats,
}
