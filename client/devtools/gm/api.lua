-- 模块公开门面（client/devtools/gm）：外部调用方仅允许经本文件引入本模块能力。
local UiGmPanel = require("client.devtools.gm.ui_gm_panel")

return {
  UiGmPanel = UiGmPanel,
}
