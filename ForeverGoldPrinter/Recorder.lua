-- Price recorder and per-item statistics.
--
-- Auctionator's Full Scan pages through every item on the auction house. When
-- it finishes we read the same rows (item, lowest price, quantity listed) and
-- fold them into one small summary per item per day. We never query the
-- auction house ourselves.
--
-- History for one item is a string of day entries:
--   "day:price:quantity:turnover:scans;day:price:..."
--   price     mean of the lowest price over that day's scans (copper, 0 = none listed)
--   quantity  quantity listed at the day's last scan
--   turnover  units that left the listings between scans that day
--   scans     scans that day in which the item was listed
-- Turnover mixes sales with expired and cancelled auctions, so sell speed is an
-- estimate, not a count of sales.

local _, ns = ...

local Recorder = {}
ns.Recorder = Recorder

local MIN_FULL_SCAN_ROWS = 1000
local MAX_GAP_HOURS = 36     -- longer gaps tell us nothing about sell speed
local MIN_GAP_HOURS = 10 / 60

Recorder.ownListings = {}

local recording = false
local lastRecorded = 0

local function lastEntry(history)
  if not history then
    return nil
  end
  local day, price, quantity, turnover, scans = history:match("(%d+):(%d+):(%d+):(%d+):(%d+)$")
  if not day then
    return nil
  end
  return tonumber(day), tonumber(price), tonumber(quantity), tonumber(turnover), tonumber(scans)
end

local function prune(history, keepFrom)
  while true do
    local first = tonumber(history:match("^(%d+):"))
    local cut = history:find(";", 1, true)
    if not first or first >= keepFrom or not cut then
      return history
    end
    history = history:sub(cut + 1)
  end
end

local function updateItem(market, itemID, price, quantity, today, measure, keepFrom)
  local history = market.history[itemID]
  local day, oldPrice, oldQuantity, turnover, scans = lastEntry(history)
  local sold = 0
  if measure and day and oldQuantity > quantity then
    sold = oldQuantity - quantity
  end
  if day == today then
    local newPrice, newScans = oldPrice, scans
    if price then
      newPrice = scans > 0 and math.floor((oldPrice * scans + price) / (scans + 1) + 0.5) or price
      newScans = scans + 1
    end
    local entry = string.format("%d:%d:%d:%d:%d", today, newPrice, quantity, turnover + sold, newScans)
    local cut = history:match("^.*();") -- position of the last separator
    market.history[itemID] = cut and (history:sub(1, cut) .. entry) or entry
    return
  end
  if not price and sold == 0 then
    return -- nothing listed and nothing changed: no entry needed
  end
  local entry = string.format("%d:%d:%d:%d:%d", today, price or 0, quantity, sold, price and 1 or 0)
  if history then
    market.history[itemID] = prune(history, keepFrom) .. ";" .. entry
  else
    market.history[itemID] = entry
  end
end

-- rows: browse result rows { itemKey = { itemID = n }, totalQuantity = n, minPrice = n }
function Recorder.Record(rows, source)
  if type(rows) ~= "table" then
    return false
  end
  if recording and time() - lastRecorded < 120 then
    return false
  end
  if #rows < MIN_FULL_SCAN_ROWS then
    return false
  end
  if time() - lastRecorded < 60 then
    return false -- the same scan reported twice
  end
  recording = true
  lastRecorded = time()

  local market = ns.Market()
  local now = time()
  local today = ns.Today(now)
  local keepFrom = today - ns.Setting("historyDays")
  local gapHours = (now - (market.lastScan or 0)) / 3600
  local measure = (market.lastScan or 0) > 0 and gapHours <= MAX_GAP_HOURS and gapHours >= MIN_GAP_HOURS

  -- One entry per item: variants of the same item (random suffixes) are merged.
  local merged, order = {}, {}
  local own = {}
  Recorder.ownListings = own -- items you have auctions up for (this session only)
  for _, row in ipairs(rows) do
    if row.containsOwnerItem and row.itemKey and row.itemKey.itemID then
      own[row.itemKey.itemID] = true
    end
    local itemID = row.itemKey and row.itemKey.itemID
    local quantity = row.totalQuantity
    if itemID and quantity and quantity > 0 then
      local entry = merged[itemID]
      if not entry then
        entry = { quantity = 0 }
        merged[itemID] = entry
        order[#order + 1] = itemID
      end
      entry.quantity = entry.quantity + quantity
      local price = row.minPrice
      if price and price > 0 and (not entry.price or price < entry.price) then
        entry.price = price
      end
    end
  end
  local listed = #order
  -- Items that were listed last time and are gone now sold out (or expired).
  for itemID in pairs(market.now) do
    if not merged[itemID] then
      order[#order + 1] = itemID
    end
  end

  ns.Batch(order, 400, function(itemID)
    local entry = merged[itemID]
    if entry then
      updateItem(market, itemID, entry.price, entry.quantity, today, measure, keepFrom)
    else
      updateItem(market, itemID, nil, 0, today, measure, keepFrom)
    end
  end, function()
    local nowPrices = {}
    for itemID, entry in pairs(merged) do
      if entry.price then
        nowPrices[itemID] = entry.price
      end
    end
    market.now = nowPrices
    market.lastScan = now
    market.scans = (market.scans or 0) + 1
    if measure then
      market.cover[today] = (market.cover[today] or 0) + gapHours
    end
    for day in pairs(market.cover) do
      if day < keepFrom then
        market.cover[day] = nil
      end
    end
    ns.Stats.Reset()
    local ids = {}
    for index = 1, listed do
      ids[index] = order[index]
    end
    recording = false
    Recorder.lastListed = listed
    ns.Items.Ensure(ids, function(unknown, loaded)
      ns.Fire("SCAN_RECORDED", listed, unknown, loaded)
    end)
  end)
  return true
end

-- ---------------------------------------------------------------------------
-- Hooking Auctionator's scan
-- ---------------------------------------------------------------------------

local browseCalls = 0
local burstToken = 0

-- Fallback: read the browse results ourselves once a long paged query has
-- gone quiet. Only used if Auctionator's own "scan complete" message is not
-- available.
local function recordFromBrowseResults()
  if not (C_AuctionHouse and C_AuctionHouse.GetBrowseResults) then
    return
  end
  local results = ns.Safely("browse results", C_AuctionHouse.GetBrowseResults)
  if type(results) == "table" then
    Recorder.Record(results, "browse results")
  end
end

local function noteBrowseCall()
  browseCalls = browseCalls + 1
  burstToken = burstToken + 1
  local token = burstToken
  C_Timer.After(6, function()
    if token ~= burstToken then
      return
    end
    local wasFullScan = browseCalls >= 10
    browseCalls = 0
    if wasFullScan and time() - lastRecorded > 60 then
      recordFromBrowseResults()
    end
  end)
end

local hooked = false

local function hookAuctionator()
  if hooked then
    return
  end
  hooked = true
  -- Preferred: Auctionator announces a finished full scan and passes the rows.
  ns.Safely("auctionator scan hook", function()
    local scanEvents = Auctionator.IncrementalScan and Auctionator.IncrementalScan.Events
    if Auctionator.EventBus and scanEvents and scanEvents.ScanComplete then
      Auctionator.EventBus:Register({
        ReceiveEvent = function(_, _, rows)
          -- The game still holds every row of the scan; Auctionator's own
          -- copy can be cut short, so use whichever is larger.
          local all = C_AuctionHouse and C_AuctionHouse.GetBrowseResults
            and ns.Safely("browse results", C_AuctionHouse.GetBrowseResults)
          if type(all) == "table" and (type(rows) ~= "table" or #all > #rows) then
            rows = all
          end
          ns.Safely("record scan", Recorder.Record, rows, "Auctionator full scan")
        end,
      }, { scanEvents.ScanComplete })
    end
  end)
  -- Fallback: watch for the long run of paging calls a full scan makes.
  if C_AuctionHouse and C_AuctionHouse.RequestMoreBrowseResults and hooksecurefunc then
    pcall(hooksecurefunc, C_AuctionHouse, "RequestMoreBrowseResults", noteBrowseCall)
  end
end

ns.On("AUCTION_HOUSE_SHOW", function()
  if ns.HasAuctionator() then
    hookAuctionator()
  end
end)

-- ---------------------------------------------------------------------------
-- Statistics
-- ---------------------------------------------------------------------------

local Stats = {}
ns.Stats = Stats

local cache = {}

local historyDays

function Stats.Reset()
  cache = {}
  historyDays = nil
end

-- How many earlier days (not today) have a recorded scan. Read from a sample
-- of items, since every scan touches nearly every item.
function Stats.HistoryDays()
  if historyDays then
    return historyDays
  end
  local today = ns.Today()
  local days, sampled = {}, 0
  for _, history in pairs(ns.Market().history) do
    for day in history:gmatch("(%d+):%d+:%d+:%d+:%d+") do
      day = tonumber(day)
      if day < today then
        days[day] = true
      end
    end
    sampled = sampled + 1
    if sampled >= 400 then
      break
    end
  end
  local count = 0
  for _ in pairs(days) do
    count = count + 1
  end
  historyDays = count
  return count
end
ns.On("MARKET_CHANGED", Stats.Reset)

local function percentile(sorted, fraction)
  local count = #sorted
  if count == 0 then
    return nil
  end
  local position = 1 + (count - 1) * fraction
  local lower = math.floor(position)
  local upper = math.min(lower + 1, count)
  local weight = position - lower
  return math.floor(sorted[lower] * (1 - weight) + sorted[upper] * weight + 0.5)
end

-- Returns nil for an item with no history. Fields:
--   now, quantity          latest scan: lowest price (nil if none) and quantity listed
--   days                   earlier days with a price (today is left out of "usual")
--   median, low20, high80, low, high   usual price range over those days
--   lastPrice              price on the most recent of those days
--   turnoverPerDay, speed  estimated units leaving per day; "fast" / "medium" / "slow" / nil
--   cheapDay, dearDay      weekday names, once two weeks of history exist
function Stats.Get(itemID)
  local cached = cache[itemID]
  if cached ~= nil then
    return cached or nil
  end
  local market = ns.Market()
  local history = market.history[itemID]
  if not history then
    cache[itemID] = false
    return nil
  end
  local today = ns.Today()
  local prices, quantitySum, entries, turnover, firstDay = {}, 0, 0, 0, nil
  local lastDay, lastQuantity, lastPrice
  local weekdaySum, weekdayCount = {}, {}
  for day, price, quantity, sold, scans in history:gmatch("(%d+):(%d+):(%d+):(%d+):(%d+)") do
    day, price, quantity, sold, scans = tonumber(day), tonumber(price), tonumber(quantity), tonumber(sold), tonumber(scans)
    firstDay = firstDay or day
    entries = entries + 1
    quantitySum = quantitySum + quantity
    turnover = turnover + sold
    lastDay, lastQuantity = day, quantity
    if price > 0 and scans > 0 and day < today then
      prices[#prices + 1] = price
      lastPrice = price
      local weekday = (day + 4) % 7
      weekdaySum[weekday] = (weekdaySum[weekday] or 0) + price
      weekdayCount[weekday] = (weekdayCount[weekday] or 0) + 1
    end
  end
  local stats = {
    now = market.now[itemID],
    quantity = market.now[itemID] and lastQuantity or 0,
    days = #prices,
    averageQuantity = entries > 0 and quantitySum / entries or 0,
    lastDay = lastDay,
  }
  stats.lastPrice = lastPrice -- the most recent earlier day's price
  local inOrder = {}
  for index, price in ipairs(prices) do
    inOrder[index] = price
  end
  if #prices > 0 then
    table.sort(prices)
    stats.low, stats.high = prices[1], prices[#prices]
    stats.median = percentile(prices, 0.5)
    stats.low20 = percentile(prices, 0.2)
    stats.high80 = percentile(prices, 0.8)
    -- Has the price ever dipped to its low range and come back to its usual
    -- level afterwards? A price that only ever went down has not.
    local dipped = false
    for _, price in ipairs(inOrder) do
      if price <= stats.low20 * 1.1 then
        dipped = true
      elseif dipped and price >= stats.median then
        stats.recovered = true
        break
      end
    end
  end
  local coverHours = 0
  for day, hours in pairs(market.cover) do
    if firstDay and day >= firstDay then
      coverHours = coverHours + hours
    end
  end
  if coverHours >= 1 then
    stats.turnoverPerDay = turnover / (coverHours / 24)
    local ratio = stats.turnoverPerDay / math.max(stats.averageQuantity, 1)
    stats.speed = ratio >= 0.5 and "fast" or (ratio >= 0.15 and "medium" or "slow")
  end
  if #prices >= 14 then
    local cheap, dear
    for weekday, count in pairs(weekdayCount) do
      if count >= 2 then
        local mean = weekdaySum[weekday] / count
        if not cheap or mean < cheap.mean then
          cheap = { mean = mean, weekday = weekday }
        end
        if not dear or mean > dear.mean then
          dear = { mean = mean, weekday = weekday }
        end
      end
    end
    if cheap and dear and dear.mean >= cheap.mean * 1.1 then
      stats.cheapDay = ns.WeekdayName(cheap.weekday - 4)
      stats.dearDay = ns.WeekdayName(dear.weekday - 4)
    end
  end
  cache[itemID] = stats
  return stats
end

function Stats.SpeedText(stats)
  if not stats then
    return "?"
  end
  if stats.speed then
    return stats.speed
  end
  -- No two scans close enough together yet: fall back to market depth.
  return string.format("? (%d listed)", stats.quantity or 0)
end
