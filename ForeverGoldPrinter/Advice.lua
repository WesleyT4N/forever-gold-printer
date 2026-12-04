-- Selling advice beside Auctionator's Selling tab, and a line in item tooltips.
-- Auctionator still picks the undercut price and posts; this panel only says
-- whether today is a good day to sell the item you clicked.

local _, ns = ...

local Advice = {}
ns.Advice = Advice

local panel
local currentItem

local function adviceFor(itemID)
  local info = ns.Items.Get(itemID)
  local stats = ns.Stats.Get(itemID)
  local lines = {}
  local function add(title, value)
    lines[#lines + 1] = string.format("|cffffd100%s|r %s", title, value)
  end
  local keep = 1 - ns.Setting("ahCutPercent") / 100
  local now = stats and stats.now
  if now then
    add("Lowest now:", string.format("%s (%d listed)", ns.Money(now), stats.quantity or 0))
  else
    add("Lowest now:", "none listed at the last scan")
  end
  if stats and stats.median then
    add(string.format("Usual price (%d days):", stats.days), ns.Money(stats.median))
    add("Usual range:", ns.Money(stats.low20) .. " to " .. ns.Money(stats.high80))
  end
  add("Sells:", ns.Stats.SpeedText(stats))
  if info and info.vendor > 0 then
    add("Vendor pays:", ns.Money(info.vendor))
  end
  local cost, held = ns.Ledger.AverageCost(itemID)
  if cost then
    add("You paid:", string.format("%s each (%d held)", ns.Money(cost), held))
    add("Break-even price:", ns.Money(cost / keep))
  end

  local verdict
  if not stats or not stats.median then
    verdict = "No price history yet. Auctionator's suggested price is your best guide."
  elseif not now then
    verdict = "None listed, so you set the price. The usual price is a fair start."
  elseif info and info.vendor > 0 and now * keep < info.vendor then
    verdict = "The lowest listing pays less than a vendor after the cut. Vendor it instead."
  elseif now <= stats.median * 0.8 then
    verdict = string.format("Price is low today, %d%% under usual. Hold it if you can wait.",
      math.floor((1 - now / stats.median) * 100 + 0.5))
    if stats.dearDay then
      verdict = verdict .. " It is usually highest on " .. stats.dearDay .. "."
    end
  elseif now >= stats.high80 then
    verdict = "Price is high today. Good time to sell."
  else
    verdict = "Price is normal today. Fine to sell."
  end
  if stats and stats.speed == "slow" then
    verdict = verdict .. " It sells slowly, so post a few at a time."
  end
  return lines, verdict
end

local function refresh()
  if not panel then
    return
  end
  local selling = AuctionatorSellingFrame
  local visible = selling and selling.IsShown and selling:IsShown() and currentItem ~= nil
  if not visible then
    panel:Hide()
    return
  end
  local lines, verdict = adviceFor(currentItem)
  panel.item:SetText(ns.Items.ColoredName(currentItem))
  panel.facts:SetText(table.concat(lines, "\n"))
  panel.verdict:SetText(verdict)
  panel:Show()
end

local function createPanel()
  panel = CreateFrame("Frame", "ForeverGoldPrinterAdvice", AuctionHouseFrame, "BasicFrameTemplateWithInset")
  panel:SetSize(260, 300)
  panel:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", 2, 0)
  local title = panel.TitleText or (panel.TitleContainer and panel.TitleContainer.TitleText)
  if title then
    title:SetText("Gold Printer")
  end
  panel.item = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  panel.item:SetPoint("TOPLEFT", panel, "TOPLEFT", 14, -34)
  panel.item:SetWidth(232)
  panel.item:SetJustifyH("LEFT")
  panel.facts = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  panel.facts:SetPoint("TOPLEFT", panel.item, "BOTTOMLEFT", 0, -8)
  panel.facts:SetWidth(232)
  panel.facts:SetJustifyH("LEFT")
  if panel.facts.SetSpacing then
    panel.facts:SetSpacing(3)
  end
  panel.verdict = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  panel.verdict:SetPoint("TOPLEFT", panel.facts, "BOTTOMLEFT", 0, -12)
  panel.verdict:SetWidth(232)
  panel.verdict:SetJustifyH("LEFT")
  panel:Hide()
end

local hooked = false

ns.On("AUCTION_HOUSE_SHOW", function()
  if hooked or not ns.HasAuctionator() or not AuctionHouseFrame then
    return
  end
  hooked = true
  ns.Safely("advice panel", function()
    createPanel()
    local events = Auctionator.Selling and Auctionator.Selling.Events
    if Auctionator.EventBus and events and events.BagItemClicked then
      Auctionator.EventBus:Register({
        ReceiveEvent = function(_, eventName, info)
          if eventName == events.BagItemClicked and type(info) == "table" then
            currentItem = info.itemID or ns.ItemIDFromLink(info.itemLink)
          else
            currentItem = nil
          end
          ns.Safely("advice refresh", refresh)
        end,
      }, { events.BagItemClicked, events.ClearBagItem })
    end
    if AuctionatorSellingFrame and AuctionatorSellingFrame.HookScript then
      AuctionatorSellingFrame:HookScript("OnShow", refresh)
      AuctionatorSellingFrame:HookScript("OnHide", refresh)
    end
  end)
end)

ns.On("AUCTION_HOUSE_CLOSED", function()
  currentItem = nil
end)
ns.On("SCAN_RECORDED", function()
  ns.Safely("advice refresh", refresh)
end)

-- ---------------------------------------------------------------------------
-- Tooltip line
-- ---------------------------------------------------------------------------

local function addTooltipLine(tooltip, itemID)
  if not itemID or not ns.db or not ns.Setting("tooltips") then
    return
  end
  local stats = ns.Stats.Get(itemID)
  if not stats or not stats.median then
    return
  end
  tooltip:AddDoubleLine("Gold Printer: usual price", ns.Money(stats.median), 1, 0.82, 0, 1, 1, 1)
  local detail = string.format("%d days of history, sells %s", stats.days, ns.Stats.SpeedText(stats))
  if stats.dearDay then
    detail = detail .. ", highest on " .. stats.dearDay .. "s"
  end
  tooltip:AddLine(detail, 0.7, 0.7, 0.7)
end

ns.On("LOADED", function()
  ns.Safely("tooltip hook", function()
    if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
      TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
        if tooltip == GameTooltip and data then
          ns.Safely("tooltip", addTooltipLine, tooltip, data.id)
        end
      end)
    elseif GameTooltip and GameTooltip.HookScript then
      GameTooltip:HookScript("OnTooltipSetItem", function(tooltip)
        local _, link = tooltip:GetItem()
        ns.Safely("tooltip", addTooltipLine, tooltip, ns.ItemIDFromLink(link))
      end)
    end
  end)
end)
