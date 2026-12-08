-- 模块公开门面（common/protocol）：外部调用方仅允许经本文件引入本模块能力。
local Protocol = require("common.protocol.protocol")
local GmProtocol = require("common.protocol.gm_protocol")

return {
  Protocol = Protocol,
  GmProtocol = GmProtocol,
}
