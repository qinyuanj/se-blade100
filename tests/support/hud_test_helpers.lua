local SessionUiTips = require("client.hud.api").SessionUiTips

local M = {}

function M.make_fx_tip_batch(tips, opts)
  local asString = opts and opts.asString == true
  local fxSink = opts and opts.fxSink or nil
  local function collect(ev, localId)
    if fxSink then
      fxSink[#fxSink + 1] = ev
    end
    local msg, dur = SessionUiTips.format_fx_tip(ev, localId)
    if msg then
      tips[#tips + 1] = asString and msg or { msg = msg, dur = dur }
    end
  end
  return function(events, localId)
    for i = 1, #events do
      collect(events[i], localId)
    end
  end
end

return M
