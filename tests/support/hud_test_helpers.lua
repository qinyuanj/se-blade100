local SessionUiTips = require("client.hud.api").SessionUiTips

local M = {}

function M.make_fx_tip_collector(tips, opts)
  local asString = opts and opts.asString == true
  local fxSink = opts and opts.fxSink or nil
  return function(ev, localId)
    if fxSink then
      fxSink[#fxSink + 1] = ev
    end
    local msg, dur = SessionUiTips.format_fx_tip(ev, localId)
    if msg then
      tips[#tips + 1] = asString and msg or { msg = msg, dur = dur }
    end
  end
end

return M
