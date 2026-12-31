local UiStyle = require("client.ui_kit.ui_style")
local EuiPrimitives = require("client.ui_kit.eui_primitives")

local STYLE = UiStyle.STYLE
local CURRENCY_META = UiStyle.CURRENCY_META
local ICON_TO_FONT_RATIO = 1.15
local MIN_FONT_SIZE = 8

local PriceDisplay = {}

-- 统一校验并规范化商品报价，仅接受正数金额与已知币种（gold/gallery）
function PriceDisplay.normalize_quote(quote)
  if type(quote) ~= "table" then
    return nil
  end
  local rawAmount = quote.amount
  if type(rawAmount) ~= "number" or not EuiPrimitives.is_finite_number(rawAmount) or rawAmount <= 0 then
    return nil
  end
  local amount = math.floor(rawAmount + 0.5)
  local meta = CURRENCY_META[quote.currency]
  if amount <= 0 or meta == nil then
    return nil
  end
  return {
    amount = amount,
    currency = quote.currency,
    icon = meta.icon,
    label = meta.label,
  }
end

-- 返回纯数字金额字符串，无有效报价时返回 nil
function PriceDisplay.format_amount(quote)
  local norm = PriceDisplay.normalize_quote(quote)
  return norm and tostring(norm.amount) or nil
end

local function fit_font_width(text, fontSize, maxW)
  local est = EuiPrimitives.estimate_text_width(text or "", fontSize)
  if est > maxW and est > 0 then
    return math.max(MIN_FONT_SIZE, math.floor(fontSize * maxW / est))
  end
  return math.max(MIN_FONT_SIZE, math.floor(fontSize + 0.5))
end

-- 计算「标题 + 图标 + 金额」整组居中的行内布局；无报价时标题全宽居中
function PriceDisplay.compute_row_layout(titleText, quote, box)
  local w = math.max(4, tonumber(box and box.w) or 4)
  local h = math.max(4, tonumber(box and box.h) or 4)
  local cy = tonumber(box and box.y) or (h * 0.5)
  local padX = math.min(12, math.max(2, w * 0.03))
  local availW = math.max(4, w - 2 * padX)
  local norm = PriceDisplay.normalize_quote(quote)
  local text = tostring(titleText or "")

  if not norm then
    local titleFs = fit_font_width(text, EuiPrimitives.fit_font(box and box.fontSize or STYLE.FONT_BODY, h), availW)
    return {
      hasQuote = false,
      titleX = w * 0.5,
      titleY = cy,
      titleW = availW,
      titleH = h,
      titleFontSize = titleFs,
      iconX = w * 0.5,
      iconY = cy,
      iconSize = 0,
      amountX = w * 0.5,
      amountY = cy,
      amountW = 0,
      amountH = h,
      fontSize = titleFs,
    }
  end

  local fs = EuiPrimitives.fit_font(box and box.fontSize or STYLE.FONT_BODY, h)
  local function measure(fontSize)
    local iconSize = math.max(MIN_FONT_SIZE, math.min(math.floor(h), math.floor(fontSize * ICON_TO_FONT_RATIO + 0.5)))
    local gapIconText = math.max(2, math.floor(fontSize * 0.18))
    local gapTitlePrice = math.max(4, math.floor(fontSize * 0.45))
    local titleW = math.max(fontSize, EuiPrimitives.estimate_text_width(text, fontSize) + math.max(2, fontSize * 0.15))
    local amountText = tostring(norm.amount)
    local amountW = EuiPrimitives.estimate_text_width(amountText, fontSize) + math.max(2, fontSize * 0.2)
    local groupW = titleW + gapTitlePrice + iconSize + gapIconText + amountW
    return {
      iconSize = iconSize,
      gapIconText = gapIconText,
      gapTitlePrice = gapTitlePrice,
      titleW = titleW,
      amountW = amountW,
      groupW = groupW,
    }
  end

  local m = measure(fs)
  while m.groupW > availW and fs > MIN_FONT_SIZE do
    fs = fs - 1
    m = measure(fs)
  end
  if m.groupW > availW then
    local priceW = m.iconSize + m.gapIconText + m.amountW
    m.titleW = math.max(4, availW - m.gapTitlePrice - priceW)
    m.groupW = m.titleW + m.gapTitlePrice + priceW
  end

  local titleTextW = math.max(1, m.titleW - 2)
  local titleFs = fit_font_width(text, fs, titleTextW)
  local amountText = tostring(norm.amount)
  local amountFs = fit_font_width(amountText, fs, m.amountW)
  local labelH = math.min(h, math.max(m.iconSize, math.floor(fs * 1.2 + 0.5)))
  local startX = math.max(0, (w - m.groupW) * 0.5)
  local titleLeft = startX
  local iconLeft = titleLeft + m.titleW + m.gapTitlePrice
  local amountLeft = iconLeft + m.iconSize + m.gapIconText

  return {
    hasQuote = true,
    titleX = titleLeft + m.titleW * 0.5,
    titleY = cy,
    titleW = m.titleW,
    titleH = h,
    titleFontSize = titleFs,
    iconX = iconLeft + m.iconSize * 0.5,
    iconY = cy,
    iconSize = m.iconSize,
    amountX = amountLeft + m.amountW * 0.5,
    amountY = cy,
    amountW = m.amountW,
    amountH = labelH,
    fontSize = amountFs,
  }
end

-- 在按钮下预创建图标与金额标签，运行期通过 handle:update 与 handle:relayout 原地更新
function PriceDisplay.create(world, opts, api)
  opts = opts or {}
  local resolvedApi = api or EuiPrimitives.build_api(opts)
  local namePrefix = opts.namePrefix or "price"
  local fontSize = opts.fontSize or STYLE.FONT_BODY
  local textColor = opts.textColor or STYLE.RESPAWN_BUY_OPEN_TXT_COLOR

  local icon = UiStyle.CreateImage(world, {
    parent = opts.parent,
    name = opts.iconName or (namePrefix .. "_icon"),
    image = STYLE.ASSET_GOLD_BEAN,
    x = 0,
    y = 0,
    w = 16,
    h = 16,
    visible = false,
    touchEnabled = false,
    zOrder = opts.zOrder,
  }, resolvedApi)
  local amountLabel = UiStyle.CreateLabel(world, {
    parent = opts.parent,
    name = opts.amountLabelName or (namePrefix .. "_amount"),
    text = "",
    x = 0,
    y = 0,
    w = 32,
    h = fontSize,
    fontSize = fontSize,
    textColor = textColor,
    touchEnabled = false,
    zOrder = opts.zOrder,
  }, resolvedApi)

  local handle = {
    icon = icon,
    amountLabel = amountLabel,
    label = amountLabel,
    quote = nil,
    _cache = {},
    _rectCache = {},
    _api = resolvedApi,
  }

  function handle:update(quote, nextTextColor)
    local norm = PriceDisplay.normalize_quote(quote)
    self.quote = norm
    local cache = self._cache
    if norm then
      EuiPrimitives.set_image(cache, "iconImage", self.icon, norm.icon)
      EuiPrimitives.set_dirty(cache, "amountText", tostring(norm.amount), self.amountLabel, "Text")
      EuiPrimitives.set_dirty(cache, "iconVisible", true, self.icon, "Visible")
      EuiPrimitives.set_dirty(cache, "amountVisible", true, self.amountLabel, "Visible")
    else
      EuiPrimitives.set_dirty(cache, "amountText", "", self.amountLabel, "Text")
      EuiPrimitives.set_dirty(cache, "iconVisible", false, self.icon, "Visible")
      EuiPrimitives.set_dirty(cache, "amountVisible", false, self.amountLabel, "Visible")
    end
    EuiPrimitives.set_color(cache, "amountColor", self.amountLabel, nextTextColor or textColor, self._api, "TextColor")
  end

  function handle:relayout(rowLayout, nextApi)
    local resolved = nextApi or self._api
    local cache = self._rectCache
    EuiPrimitives.set_rect(
      cache,
      "icon",
      self.icon,
      rowLayout.iconX,
      rowLayout.iconY,
      rowLayout.iconSize,
      rowLayout.iconSize,
      resolved
    )
    EuiPrimitives.relayout_label(
      cache,
      "amount",
      self.amountLabel,
      rowLayout.amountX,
      rowLayout.amountY,
      rowLayout.amountW,
      rowLayout.amountH,
      rowLayout.fontSize,
      resolved
    )
  end

  handle:update(nil)
  return handle
end

return PriceDisplay
