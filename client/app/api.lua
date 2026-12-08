-- 模块公开门面（client/app）：外部调用方仅允许经本文件引入本模块能力。
local Bootstrap = require("client.app.bootstrap")

return {
  start = Bootstrap.start,
  Bootstrap = Bootstrap,
}
