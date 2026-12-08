-- 模块公开门面（server/app）：外部调用方仅允许经本文件引入本模块能力。
local Runtime = require("server.app.runtime")
local SeHost = require("server.app.se_host")

return {
  start = SeHost.start,
  Runtime = Runtime,
  SeHost = SeHost,
}
