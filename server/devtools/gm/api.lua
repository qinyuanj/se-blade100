-- 模块公开门面（server/devtools/gm）：外部调用方仅允许经本文件引入本模块能力。
local GmSandbox = require("server.devtools.gm.gm_sandbox")

return {
  GmSandbox = GmSandbox,
}
