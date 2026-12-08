-- The Gold Printer window. Stock Blizzard frame, buttons, checkboxes and fonts
-- only, so it sits beside Auctionator without looking like a different game.

local _, ns = ...

local UI = {}
ns.UI = UI

local WIDTH, HEIGHT = 820, 500
local ROW_HEIGHT = 18
local ROWS = 16

-- ---------------------------------------------------------------------------
-- Widgets
-- ---------------------------------------------------------------------------

local function label(parent, text, font)
  local fontString = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
  fontString:SetJustifyH("LEFT")
  if text then
    fontString:SetText(text)
  end
  return fontString
end

local function button(parent, text, width, onClick)
  local widget = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  widget:SetSize(width, 22)
  widget:SetText(text)
  widget:SetScript("OnClick", onClick)
  return widget
end

local function checkbox(parent, text, onClick)
  local widget = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
  widget:SetSize(24, 24)
  widget.label = label(parent, text)
  widget.label:SetPoint("LEFT", widget, "RIGHT", 2, 0)
  widget:SetScript("OnClick", function(self)
    onClick(self:GetChecked() and true or false)
  end)
  return widget
end

local function showItemTooltip(owner, itemID, extraLines)
  if not GameTooltip then
    return
  end
  GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
  local ok = itemID and pcall(GameTooltip.SetHyperlink, GameTooltip, "item:" .. itemID)
  if not ok then
    GameTooltip:SetText(itemID and ns.Items.Name(itemID) or "Unknown item")
  end
  for _, line in ipairs(extraLines or {}) do
    GameTooltip:AddLine(line, 1, 0.82, 0, true)
  end
  GameTooltip:Show()
end

-- A paged list: fixed rows, mouse wheel and Prev / Next buttons.
-- columns: { { title, width, justify, sortValue } }. A column with a sortValue
-- function sorts the list when its header is clicked; a second click reverses
-- it. options.checks adds a tick box.
local function createList(parent, columns, options)
  options = options or {}
  local list = { rows = {}, data = {}, offset = 0, columns = columns }
  local rowCount = options.rows or ROWS
  local left = options.checks and 26 or 4

  local holder = CreateFrame("Frame", nil, parent)
  list.frame = holder
  local totalWidth = left
  for _, column in ipairs(columns) do
    totalWidth = totalWidth + column[2]
  end
  holder:SetSize(totalWidth, (rowCount + 1) * ROW_HEIGHT + 4)

  list.headers = {}
  local x = left
  for columnIndex, column in ipairs(columns) do
    local headerButton = CreateFrame("Button", nil, holder)
    headerButton:SetSize(column[2] - 6, ROW_HEIGHT)
    headerButton:SetPoint("TOPLEFT", holder, "TOPLEFT", x, 2)
    local header = label(headerButton, column[1], "GameFontNormalSmall")
    header:SetPoint("LEFT", headerButton, "LEFT", 0, 0)
    header:SetWidth(column[2] - 6)
    header:SetJustifyH(column[3] or "LEFT")
    if header.SetWordWrap then
      header:SetWordWrap(false)
    end
    list.headers[columnIndex] = header
    if column[4] then
      headerButton:SetScript("OnClick", function()
        if list.sortColumn == columnIndex then
          list.sortDescending = not list.sortDescending
        else
          list.sortColumn = columnIndex
          list.sortDescending = true
        end
        list.offset = 0
        list:ApplySort()
        list:Refresh()
      end)
      headerButton:SetScript("OnEnter", function(self)
        if GameTooltip then
          GameTooltip:SetOwner(self, "ANCHOR_TOP")
          GameTooltip:SetText("Click to sort. Click again to reverse.")
          GameTooltip:Show()
        end
      end)
      headerButton:SetScript("OnLeave", function()
        if GameTooltip then
          GameTooltip:Hide()
        end
      end)
    end
    x = x + column[2]
  end

  function list:ApplySort()
    for columnIndex, header in ipairs(self.headers) do
      local mark = ""
      if columnIndex == self.sortColumn then
        mark = self.sortDescending and " |cffffffffv|r" or " |cffffffff^|r"
      end
      header:SetText(columns[columnIndex][1] .. mark)
    end
    local column = self.sortColumn and columns[self.sortColumn]
    if not column or not column[4] then
      return
    end
    -- Work out each row's value once, and keep the old order between equals.
    local keyed = {}
    for index, item in ipairs(self.data) do
      local ok, value = pcall(column[4], item)
      if not ok then
        value = nil
      end
      if type(value) == "string" then
        value = value:lower()
      end
      keyed[index] = { item = item, value = value, index = index }
    end
    local descending = self.sortDescending
    table.sort(keyed, function(a, b)
      local av, bv = a.value, b.value
      if av ~= bv then
        if av == nil or bv == nil then
          return bv == nil -- rows with no value go last either way
        end
        if type(av) ~= type(bv) then
          av, bv = tostring(av), tostring(bv)
        end
        if descending then
          return av > bv
        end
        return av < bv
      end
      return a.index < b.index
    end)
    for index, entry in ipairs(keyed) do
      self.data[index] = entry.item
    end
  end

  for index = 1, rowCount do
    local row = CreateFrame("Button", nil, holder)
    row:SetSize(totalWidth, ROW_HEIGHT)
    row:SetPoint("TOPLEFT", holder, "TOPLEFT", 0, -index * ROW_HEIGHT - 2)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    pcall(row.SetHighlightTexture, row, "Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    row.cells = {}
    local cellX = left
    for columnIndex, column in ipairs(columns) do
      local cell = label(row)
      cell:SetPoint("LEFT", row, "LEFT", cellX, 0)
      cell:SetWidth(column[2] - 6)
      cell:SetJustifyH(column[3] or "LEFT")
      if cell.SetWordWrap then
        cell:SetWordWrap(false)
      end
      row.cells[columnIndex] = cell
      cellX = cellX + column[2]
    end
    if options.checks then
      row.check = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
      row.check:SetSize(20, 20)
      row.check:SetPoint("LEFT", row, "LEFT", 2, 0)
      row.check:SetScript("OnClick", function(self)
        if row.item then
          row.item.selected = self:GetChecked() and true or false
          if options.onCheck then
            options.onCheck(row.item)
          end
        end
      end)
    end
    row:SetScript("OnEnter", function(self)
      if self.item and options.onEnter then
        options.onEnter(self, self.item)
      end
    end)
    row:SetScript("OnLeave", function()
      if GameTooltip then
        GameTooltip:Hide()
      end
    end)
    row:SetScript("OnClick", function(self, mouseButton)
      if self.item and options.onClick then
        options.onClick(self.item, mouseButton)
      end
    end)
    list.rows[index] = row
  end

  list.pageText = label(holder, "")
  list.pageText:SetPoint("TOPRIGHT", holder, "BOTTOMRIGHT", -170, -6)
  list.pageText:SetJustifyH("RIGHT")
  list.emptyText = label(holder, "", "GameFontDisable")
  list.emptyText:SetPoint("TOPLEFT", holder, "TOPLEFT", left, -ROW_HEIGHT - 12)
  list.emptyText:SetWidth(totalWidth - left - 20)

  function list:Refresh()
    local count = #self.data
    local maxOffset = math.max(0, count - rowCount)
    self.offset = math.max(0, math.min(self.offset, maxOffset))
    for index, row in ipairs(self.rows) do
      local item = self.data[self.offset + index]
      row.item = item
      if item then
        local texts = options.render(item)
        for columnIndex, cell in ipairs(row.cells) do
          cell:SetText(texts[columnIndex] or "")
        end
        if row.check then
          row.check:SetChecked(item.selected and true or false)
        end
        row:Show()
      else
        row:Hide()
      end
    end
    if count == 0 then
      self.pageText:SetText("")
      self.emptyText:SetText(self.emptyMessage or "")
      self.emptyText:Show()
    else
      self.emptyText:Hide()
      self.pageText:SetText(string.format("%d-%d of %d", self.offset + 1, math.min(self.offset + rowCount, count), count))
    end
  end

  function list:SetData(data, emptyMessage)
    self.data = data or {}
    self.emptyMessage = emptyMessage
    self:ApplySort()
    self:Refresh()
  end

  function list:Scroll(rowsDelta)
    self.offset = self.offset + rowsDelta
    self:Refresh()
  end

  holder:EnableMouseWheel(true)
  holder:SetScript("OnMouseWheel", function(_, delta)
    list:Scroll(-delta * 3)
  end)
  local nextButton = button(holder, "Next", 76, function()
    list:Scroll(rowCount)
  end)
  nextButton:SetPoint("TOPRIGHT", holder, "BOTTOMRIGHT", -4, 0)
  local prevButton = button(holder, "Prev", 76, function()
    list:Scroll(-rowCount)
  end)
  prevButton:SetPoint("RIGHT", nextButton, "LEFT", -4, 0)
  return list
end

-- ---------------------------------------------------------------------------
-- Tabs
-- ---------------------------------------------------------------------------

local tabs, tabOrder = {}, {}
local frame

local function addTab(key, title, build, refresh)
  tabs[key] = { key = key, title = title, build = build, refresh = refresh }
  tabOrder[#tabOrder + 1] = key
end

local function selectTab(key)
  UI.current = key
  for _, tabKey in ipairs(tabOrder) do
    local tab = tabs[tabKey]
    if tabKey == key then
      if not tab.panel then
        tab.panel = CreateFrame("Frame", nil, frame)
        tab.panel:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -62)
        tab.panel:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 12)
        tab.build(tab.panel, tab)
      end
      tab.panel:Show()
      tab.button:Disable()
      ns.Safely("refresh " .. key, tab.refresh, tab)
    else
      if tab.panel then
        tab.panel:Hide()
      end
      tab.button:Enable()
    end
  end
end

function UI.Refresh()
  if frame and frame:IsShown() and UI.current then
    local tab = tabs[UI.current]
    ns.Safely("refresh " .. UI.current, tab.refresh, tab)
  end
end

-- ----- Opportunities --------------------------------------------------------

local SPEED_RANK = { instant = 5, materials = 4, fast = 3, medium = 2, slow = 1 }

local function scanLine()
  local market = ns.Market()
  local loading = ns.Items.loading
  if loading then
    return string.format("Scan recorded. Loading item details from the game: %d of %d. Picks appear when this finishes.",
      loading.total - loading.left, loading.total)
  end
  if (market.scans or 0) == 0 then
    return "No scan yet. At the auction house, open the Auctionator tab and press Full Scan. Picks appear here when it finishes."
  end
  local age = time() - market.lastScan
  local advice = age > 3 * 3600 and " Prices may have moved: run a Full Scan on the Auctionator tab first." or ""
  local days = ns.Stats.HistoryDays()
  local function progress(title, needed, ready)
    if days >= needed then
      return string.format("%s: |cff40ff40on|r (%s)", title, ready)
    end
    return string.format("%s: |cffffd100warming up, %d of %d days|r", title, days, needed)
  end
  local warmup = progress("Flips", ns.FLIP_DAYS, string.format("%d%% or more under a steady price", ns.Setting("flipDiscountPercent")))
    .. ". " .. progress("Price cycles", ns.CYCLE_DAYS, "near the low of a 30% swing") .. "."
  return string.format("Last scan %s (%d scans recorded).%s\n%s A day counts once it has a scan and is over.",
    ns.Ago(market.lastScan), market.scans, advice, warmup)
end

addTab("picks", "Opportunities", function(panel, tab)
  tab.status = label(panel, "")
  tab.status:SetPoint("TOPLEFT", panel, "TOPLEFT", 4, 0)
  tab.status:SetWidth(WIDTH - 50)

  tab.budget = label(panel, "")
  tab.budget:SetPoint("TOPLEFT", tab.status, "BOTTOMLEFT", 0, -4)
  tab.budget:SetWidth(WIDTH - 50)

  local filters = {
    { "showVendor", "Below vendor" }, { "showDisenchant", "Disenchant" },
    { "showFlips", "Flips" }, { "showCycles", "Price cycles" },
  }
  tab.filters = {}
  local previous
  for _, filter in ipairs(filters) do
    local box = checkbox(panel, filter[2], function(checked)
      ns.SetSetting(filter[1], checked)
      ns.Strategies.Compute()
    end)
    if previous then
      box:SetPoint("LEFT", previous.label, "RIGHT", 14, 0)
    else
      box:SetPoint("TOPLEFT", tab.budget, "BOTTOMLEFT", -4, -2)
    end
    box.key = filter[1]
    tab.filters[#tab.filters + 1] = box
    previous = box
  end

  tab.list = createList(panel, {
    { "Item", 170, nil, function(pick) return ns.Items.Name(pick.id) end },
    { "Type", 66, nil, function(pick) return pick.kind end },
    { "Lowest now", 88, "RIGHT", function(pick) return pick.price end },
    { "Buy up to", 88, "RIGHT", function(pick) return pick.buyUpTo end },
    { "Worth", 88, "RIGHT", function(pick) return pick.value end },
    { "Profit each", 88, "RIGHT", function(pick) return pick.total end },
    { "Profit %", 56, "RIGHT", function(pick) return pick.profitEach / pick.price end },
    { "Up to", 40, "RIGHT", function(pick) return pick.quantity end },
    { "Sells", 80, "RIGHT", function(pick) return SPEED_RANK[pick.speed] or 0 end },
  }, {
    checks = true,
    rows = 15,
    render = function(pick)
      return {
        ns.Items.ColoredName(pick.id), ns.Strategies.LABELS[pick.kind], ns.Money(pick.price),
        ns.Money(pick.buyUpTo), ns.Money(pick.value), ns.Money(pick.total),
        string.format("%d%%", math.floor(pick.profitEach / pick.price * 100 + 0.5)), pick.quantityText, pick.speed,
      }
    end,
    onEnter = function(row, pick)
      local lines = { " ", ns.Strategies.HELP[pick.kind] }
      if pick.note then
        lines[#lines + 1] = pick.note
      end
      if pick.own then
        lines[#lines + 1] = "You have auctions of this item up. The cheap listing may be your own."
      end
      lines[#lines + 1] = "Only the cheapest listing is known, so profit is shown for one. \"Up to\" is how many are worth buying if more are listed that low. Check the real listings in Auctionator before you buy."
      lines[#lines + 1] = "Right-click: add to the watchlist."
      showItemTooltip(row, pick.id, lines)
    end,
    onClick = function(pick, mouseButton)
      if mouseButton == "RightButton" then
        ns.Market().watch[pick.id] = true
        ns.Print("%s added to the watchlist.", ns.Items.ColoredName(pick.id))
        ns.Fire("WATCH_CHANGED")
      else
        pick.selected = not pick.selected
        tab.list:Refresh()
        tab.updateSpend()
      end
    end,
    onCheck = function()
      tab.updateSpend()
    end,
  })
  tab.list.frame:SetPoint("TOPLEFT", tab.filters[1], "BOTTOMLEFT", 0, -4)

  function tab.updateSpend()
    local cost, profit, count = 0, 0, 0
    for _, pick in ipairs(ns.Strategies.results) do
      if pick.selected then
        cost = cost + pick.price
        profit = profit + pick.total
        count = count + 1
      end
    end
    local budget, perItem = ns.Strategies.Budget()
    tab.budget:SetText(string.format("Budget this visit: %s (most on one item: %s). Ticked: %d picks, about %s to buy one of each, about %s profit if each sells at its usual price.",
      ns.Money(budget), ns.Money(perItem), count, ns.Money(cost), ns.Money(profit)))
  end

  local search = button(panel, "Search ticked in Auctionator", 210, function()
    local picked = {}
    for _, pick in ipairs(ns.Strategies.results) do
      if pick.selected then
        picked[#picked + 1] = pick
      end
    end
    ns.Strategies.SendToAuctionator(picked)
  end)
  search:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 0, 0)
  local within = button(panel, "Tick within budget", 140, function()
    ns.Strategies.SelectWithinBudget(ns.Strategies.results)
    tab.list:Refresh()
    tab.updateSpend()
  end)
  within:SetPoint("LEFT", search, "RIGHT", 6, 0)
  local clear = button(panel, "Untick all", 90, function()
    for _, pick in ipairs(ns.Strategies.results) do
      pick.selected = false
    end
    tab.list:Refresh()
    tab.updateSpend()
  end)
  clear:SetPoint("LEFT", within, "RIGHT", 6, 0)
end, function(tab)
  tab.status:SetText(scanLine())
  for _, box in ipairs(tab.filters) do
    box:SetChecked(ns.Setting(box.key) and true or false)
  end
  local market = ns.Market()
  local empty
  if ns.Items.loading then
    empty = "Loading item details. Picks appear in a few seconds."
  elseif (market.scans or 0) == 0 then
    empty = "Nothing to show until the first Full Scan."
  else
    empty = "No picks from the last scan."
    if ns.Strategies.skippedOverCap > 0 then
      empty = empty .. string.format(" %d items were left out because one costs more than your per-item limit.", ns.Strategies.skippedOverCap)
    end
  end
  tab.list:SetData(ns.Strategies.results, empty)
  tab.updateSpend()
end)

-- ----- Holdings -------------------------------------------------------------

addTab("holdings", "Holdings", function(panel, tab)
  tab.hint = label(panel, "Bought on the auction house and not sold there yet, from your mailbox invoices. Right-click a row to remove items you used, vendored or disenchanted.")
  tab.hint:SetPoint("TOPLEFT", panel, "TOPLEFT", 4, 0)
  tab.hint:SetWidth(WIDTH - 50)
  tab.list = createList(panel, {
    { "Item", 210, nil, function(holding) return holding.name end },
    { "Held", 50, "RIGHT", function(holding) return holding.held end },
    { "Paid each", 96, "RIGHT", function(holding) return holding.averageCost end },
    { "Lowest now", 96, "RIGHT", function(holding) return holding.now end },
    { "After cut", 70, "RIGHT", function(holding) return holding.gain end },
    { "What to do", 250, nil, function(holding) return -holding.rank end },
  }, {
    render = function(holding)
      local gain = holding.gain and string.format("%s%d%%", holding.gain >= 0 and "|cff40ff40+" or "|cffff6060", math.floor(holding.gain * 100 + 0.5)) .. "|r" or "-"
      return {
        holding.id and ns.Items.ColoredName(holding.id) or holding.name, tostring(holding.held),
        ns.Money(holding.averageCost), ns.Money(holding.now), gain, "  " .. holding.signal,
      }
    end,
    onEnter = function(row, holding)
      showItemTooltip(row, holding.id, { " ", "Right-click: remove from holdings." })
    end,
    onClick = function(holding, mouseButton)
      if mouseButton == "RightButton" then
        ns.Ledger.ClearHolding(holding.name)
      end
    end,
  })
  tab.list.frame:SetPoint("TOPLEFT", tab.hint, "BOTTOMLEFT", -4, -10)
end, function(tab)
  tab.list:SetData(ns.Strategies.Holdings(), "No holdings yet. Purchases appear here after you open your mailbox with the auction mail in it.")
end)

-- ----- Ledger ---------------------------------------------------------------

addTab("ledger", "Ledger", function(panel, tab)
  tab.totals = label(panel, "")
  tab.totals:SetPoint("TOPLEFT", panel, "TOPLEFT", 4, 0)
  tab.totals:SetWidth(WIDTH - 50)
  tab.list = createList(panel, {
    { "When", 130, nil, function(entry) return entry.t end },
    { "What", 70, nil, function(entry) return entry.kind end },
    { "Item", 300, nil, function(entry) return entry.name end },
    { "Qty", 60, "RIGHT", function(entry) return entry.qty end },
    { "Gold", 130, "RIGHT", function(entry) return entry.amount end },
  }, {
    render = function(entry)
      local kind = entry.kind == "buy" and "Bought" or (entry.kind == "sell" and "Sold" or "Removed")
      return {
        date("%b %d %H:%M", entry.t), kind, entry.id and ns.Items.ColoredName(entry.id) or entry.name,
        entry.kind ~= "clear" and tostring(entry.qty) or "", entry.kind ~= "clear" and ns.Money(entry.amount) or "",
      }
    end,
    onEnter = function(row, entry)
      if entry.id then
        showItemTooltip(row, entry.id)
      end
    end,
  })
  tab.list.frame:SetPoint("TOPLEFT", tab.totals, "BOTTOMLEFT", -4, -10)
end, function(tab)
  local function line(title, days)
    local spent, earned, net = ns.Ledger.Totals(days)
    return string.format("%s: spent %s, earned %s, net %s", title, ns.Money(spent), ns.Money(earned), ns.Money(net))
  end
  tab.totals:SetText(line("Today", 1) .. "\n" .. line("7 days", 7) .. "\n" .. line("All time", nil)
    .. "\nMoney spent on things you still hold counts as spent until they sell.")
  local entries, newestFirst = ns.Ledger.Entries(), {}
  for index = #entries, 1, -1 do
    newestFirst[#newestFirst + 1] = entries[index]
  end
  tab.list:SetData(newestFirst, "Empty. Open your mailbox when auction mail arrives and purchases and sales are logged from the invoices.")
end)

-- ----- Watchlist ------------------------------------------------------------

addTab("watch", "Watchlist", function(panel, tab)
  tab.hint = label(panel, "Items you are tracking as longer-term buys. Add one with /fgp watch and a shift-clicked item link, or right-click a pick. Right-click a row here to remove it.")
  tab.hint:SetPoint("TOPLEFT", panel, "TOPLEFT", 4, 0)
  tab.hint:SetWidth(WIDTH - 50)
  tab.list = createList(panel, {
    { "Item", 200, nil, function(entry) return entry.name end },
    { "Lowest now", 96, "RIGHT", function(entry) return entry.stats.now end },
    { "Usual", 96, "RIGHT", function(entry) return entry.stats.median end },
    { "Low", 96, "RIGHT", function(entry) return entry.stats.low end },
    { "High", 96, "RIGHT", function(entry) return entry.stats.high end },
    { "Days", 44, "RIGHT", function(entry) return entry.stats.days end },
    { "Sells", 90, "RIGHT", function(entry) return SPEED_RANK[entry.stats.speed] end },
    { "Note", 60 },
  }, {
    render = function(entry)
      local stats = entry.stats
      if not stats then
        return { ns.Items.ColoredName(entry.id), "-", "-", "-", "-", "0", "?", "" }
      end
      local note = ""
      if stats.now and stats.low20 and stats.now <= stats.low20 then
        note = "  |cff40ff40Low|r"
      elseif stats.now and stats.high80 and stats.now >= stats.high80 then
        note = "  |cffff6060High|r"
      end
      return {
        ns.Items.ColoredName(entry.id), ns.Money(stats.now), ns.Money(stats.median), ns.Money(stats.low),
        ns.Money(stats.high), tostring(stats.days), ns.Stats.SpeedText(stats), note,
      }
    end,
    onEnter = function(row, entry)
      local lines = { " " }
      if entry.stats and entry.stats.cheapDay then
        lines[#lines + 1] = string.format("Usually cheapest on %s, highest on %s.", entry.stats.cheapDay, entry.stats.dearDay)
      end
      lines[#lines + 1] = "Right-click: remove from the watchlist."
      showItemTooltip(row, entry.id, lines)
    end,
    onClick = function(entry, mouseButton)
      if mouseButton == "RightButton" then
        ns.Market().watch[entry.id] = nil
        ns.Fire("WATCH_CHANGED")
      end
    end,
  })
  tab.list.frame:SetPoint("TOPLEFT", tab.hint, "BOTTOMLEFT", -4, -10)
end, function(tab)
  tab.list:SetData(ns.Ledger.Watchlist(), "Nothing watched yet.")
end)

-- ----- Settings -------------------------------------------------------------

local NUMBER_SETTINGS = {
  { "budgetPercent", "Budget per visit, % of your gold", 1, 100 },
  { "perItemPercent", "Most on one item, % of your gold", 1, 100 },
  { "minProfitSilver", "Smallest profit worth showing, silver", 0, 10000000 },
  { "minMarginPercent", "Smallest profit margin, %", 0, 1000 },
  { "flipDiscountPercent", "Flip: % under the usual price", 5, 95 },
  { "sellTargetPercent", "Holdings: sell signal at % gain", 1, 1000 },
  { "ahCutPercent", "Auction house cut, %", 0, 50 },
  { "historyDays", "Days of price history kept in game", 7, 90 },
}

local TOGGLE_SETTINGS = {
  { "tooltips", "Show usual price and sell speed in item tooltips" },
  { "loginSummary", "Print a short summary in chat at login" },
  { "disenchantWithoutEnchanting", "Show disenchant picks even without Enchanting on this character" },
}

addTab("settings", "Settings", function(panel, tab)
  tab.boxes, tab.toggles = {}, {}
  local y = -4
  for _, setting in ipairs(NUMBER_SETTINGS) do
    local key, text, low, high = setting[1], setting[2], setting[3], setting[4]
    local box = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
    box:SetSize(60, 20)
    box:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, y)
    box:SetAutoFocus(false)
    local function save(self)
      local value = tonumber(self:GetText())
      if value then
        value = math.max(low, math.min(high, value))
        ns.SetSetting(key, value)
      end
      self:SetText(tostring(ns.Setting(key)))
      self:ClearFocus()
    end
    box:SetScript("OnEnterPressed", save)
    box:SetScript("OnEditFocusLost", save)
    box:SetScript("OnEscapePressed", function(self)
      self:SetText(tostring(ns.Setting(key)))
      self:ClearFocus()
    end)
    local text1 = label(panel, text)
    text1:SetPoint("LEFT", box, "RIGHT", 10, 0)
    box.key = key
    tab.boxes[#tab.boxes + 1] = box
    y = y - 26
  end

  local x = 400
  y = -4
  for _, setting in ipairs(TOGGLE_SETTINGS) do
    local key = setting[1]
    local box = checkbox(panel, setting[2], function(checked)
      ns.SetSetting(key, checked)
    end)
    box:SetPoint("TOPLEFT", panel, "TOPLEFT", x, y)
    box.label:SetWidth(340)
    box.key = key
    tab.toggles[#tab.toggles + 1] = box
    y = y - 34
  end

  tab.ruleset = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
  tab.ruleset:SetSize(120, 20)
  tab.ruleset:SetPoint("TOPLEFT", panel, "TOPLEFT", x + 6, y - 6)
  tab.ruleset:SetAutoFocus(false)
  local function saveRuleset(self)
    ns.SetRuleset(self:GetText())
    self:SetText(ns.Char().ruleset)
    self:ClearFocus()
  end
  tab.ruleset:SetScript("OnEnterPressed", saveRuleset)
  tab.ruleset:SetScript("OnEditFocusLost", saveRuleset)
  local rulesetLabel = label(panel, "Ruleset of this character")
  rulesetLabel:SetPoint("LEFT", tab.ruleset, "RIGHT", 10, 0)
  tab.market = label(panel, "", "GameFontDisable")
  tab.market:SetPoint("TOPLEFT", tab.ruleset, "BOTTOMLEFT", -6, -8)
  tab.market:SetWidth(380)

  tab.note = label(panel, "Gold limits use the gold on this character. Changes apply to the next list of picks. This addon never buys, posts or cancels: every trade is your own click in Auctionator.", "GameFontDisable")
  tab.note:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 4, 34)
  tab.note:SetWidth(WIDTH - 50)

  local recompute = button(panel, "Recalculate picks", 150, function()
    ns.Strategies.Compute(function(out)
      ns.Print("%d picks from the last scan.", #out)
    end)
  end)
  recompute:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 0, 0)
end, function(tab)
  for _, box in ipairs(tab.boxes) do
    box:SetText(tostring(ns.Setting(box.key)))
  end
  for _, box in ipairs(tab.toggles) do
    box:SetChecked(ns.Setting(box.key) and true or false)
  end
  tab.ruleset:SetText(ns.Char().ruleset)
  tab.market:SetText("Price history and the ledger are kept per region, ruleset and faction. This character uses: " .. ns.MarketKey())
end)

-- ---------------------------------------------------------------------------
-- The window
-- ---------------------------------------------------------------------------

local function createWindow()
  frame = CreateFrame("Frame", "ForeverGoldPrinterFrame", UIParent, "BasicFrameTemplateWithInset")
  frame:SetSize(WIDTH, HEIGHT)
  local saved = ns.db.windowPosition
  if saved and saved.point then
    frame:SetPoint(saved.point, UIParent, saved.relativePoint or saved.point, saved.x or 0, saved.y or 0)
  else
    frame:SetPoint("CENTER")
  end
  frame:SetFrameStrata("HIGH")
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:SetClampedToScreen(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    -- Remember where the window was dragged to.
    local point, _, relativePoint, x, y = self:GetPoint(1)
    if point then
      ns.db.windowPosition = { point = point, relativePoint = relativePoint, x = x, y = y }
    end
  end)
  local title = frame.TitleText or (frame.TitleContainer and frame.TitleContainer.TitleText)
  if not title then
    title = label(frame, nil, "GameFontNormal")
    title:SetPoint("TOP", frame, "TOP", 0, -5)
  end
  title:SetText("Forever Gold Printer")
  if UISpecialFrames then
    table.insert(UISpecialFrames, "ForeverGoldPrinterFrame")
  end

  local previous
  for _, key in ipairs(tabOrder) do
    local tab = tabs[key]
    tab.button = button(frame, tab.title, 120, function()
      selectTab(key)
    end)
    if previous then
      tab.button:SetPoint("LEFT", previous, "RIGHT", 4, 0)
    else
      tab.button:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -32)
    end
    previous = tab.button
  end
  frame:Hide()
  frame:SetScript("OnShow", function()
    if #ns.Strategies.results == 0 and next(ns.Market().now) and ns.Strategies.computedAt == 0 then
      ns.Strategies.Compute()
    end
    selectTab(UI.current or "picks")
  end)
end

function UI.Toggle()
  if not frame then
    createWindow()
  end
  if frame:IsShown() then
    frame:Hide()
  else
    frame:Show()
  end
end

ns.On("TOGGLE_WINDOW", UI.Toggle)

ns.On("OPPORTUNITIES_READY", function()
  ns.Strategies.SelectWithinBudget(ns.Strategies.results)
  UI.Refresh()
  if UI.ahButton then
    UI.ahButton:SetText(string.format("Gold Printer (%d)", #ns.Strategies.results))
  end
end)
ns.On("LEDGER_CHANGED", UI.Refresh)
ns.On("ITEMS_PROGRESS", function()
  if frame and frame:IsShown() and UI.current == "picks" and tabs.picks.status then
    tabs.picks.status:SetText(scanLine())
  end
end)
ns.On("WATCH_CHANGED", UI.Refresh)
ns.On("MARKET_CHANGED", function()
  ns.Strategies.results = {}
  ns.Strategies.computedAt = 0
  UI.Refresh()
  if next(ns.Market().now) then
    ns.Strategies.Compute()
  end
end)

-- A button above the auction house window opens the Gold Printer.
ns.On("AUCTION_HOUSE_SHOW", function()
  if UI.ahButton or not AuctionHouseFrame then
    return
  end
  local opener = button(AuctionHouseFrame, "Gold Printer", 150, UI.Toggle)
  opener:SetPoint("BOTTOMRIGHT", AuctionHouseFrame, "TOPRIGHT", -2, 1)
  UI.ahButton = opener
  if #ns.Strategies.results > 0 then
    opener:SetText(string.format("Gold Printer (%d)", #ns.Strategies.results))
  end
end)
