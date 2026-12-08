-- Strategies: turn the latest scan and the price history into a list of picks.
--
--   vendor      listed below what a vendor pays: buy, sell to any vendor
--   disenchant  gear listed below the value of the materials it disenchants into
--   flip        listed well under its usual price: buy, repost at the usual price
--   cycle       at the low end of a price that swings (raid resets, weekends):
--               buy, hold, sell near the high end
--
-- Only the cheapest listing of each item is known from a scan, so every pick
-- is a lead to check in Auctionator's Shopping tab, not a guaranteed quantity.

local _, ns = ...

local Strategies = {}
ns.Strategies = Strategies

Strategies.results = {}
Strategies.computedAt = 0
Strategies.skippedOverCap = 0

Strategies.LABELS = {
  vendor = "Vendor",
  disenchant = "Disenchant",
  flip = "Flip",
  cycle = "Cycle",
}

Strategies.HELP = {
  vendor = "Listed below the vendor price. Buy it and sell it to any vendor.",
  disenchant = "Listed below the value of its disenchant materials (Auctionator's estimate).",
  flip = "Listed well under a price that has been steady for days. Buy it and repost at the usual price. Weapons, armor and thinly listed items are left out.",
  cycle = "Near the low end of its price swing. Buy, hold, and sell near the high end.",
}

local CLASS_WEAPON, CLASS_ARMOR = 2, 4
local MIN_LISTED = 20 -- average quantity listed before an item counts as traded in volume

local disenchantCache = {}

local function disenchantValue(itemID)
  local cached = disenchantCache[itemID]
  if cached ~= nil then
    return cached or nil
  end
  local value = ns.Safely("disenchant price", Auctionator.API.v1.GetDisenchantPriceByItemID, ns.caller, itemID)
  disenchantCache[itemID] = value or false
  return value
end

local function evaluate(itemID, price, context, out)
  local info = ns.Items.Get(itemID)
  if not info then
    return
  end
  local stats = ns.Stats.Get(itemID)
  local quantity = stats and stats.quantity or 0
  local keep = 1 - context.cut

  -- Below vendor: no auction house cut, no waiting, so a small profit is fine.
  if context.vendor and info.vendor > 0 and price < info.vendor then
    local profit = info.vendor - price
    if profit >= math.max(10, price * 0.05) then
      out[#out + 1] = {
        id = itemID, kind = "vendor", price = price, buyUpTo = info.vendor - 1,
        value = info.vendor, profitEach = profit, quantity = 1, quantityText = "1+",
        total = profit, speed = "instant",
      }
      return
    end
  end

  if price > context.perItemCap then
    context.skipped = context.skipped + 1
    return
  end

  if context.disenchant and (info.classID == CLASS_WEAPON or info.classID == CLASS_ARMOR)
    and info.quality >= 2 and info.quality <= 4 then
    local value = disenchantValue(itemID)
    if value and value > 0 then
      local profit = value * keep - price
      if profit >= context.minProfit and profit >= price * context.minMargin then
        out[#out + 1] = {
          id = itemID, kind = "disenchant", price = price,
          buyUpTo = math.floor(value * keep / (1 + context.minMargin)),
          value = value, profitEach = profit, quantity = 1, quantityText = "1+",
          total = profit, speed = "materials",
        }
        return
      end
    end
  end

  if not stats or not stats.median then
    return
  end
  if stats.turnoverPerDay == 0 then
    return -- its quantity has never dropped between scans: a bargain that never sells
  end
  -- A scan gives one lowest price per item. Weapons and armor come in many
  -- variants under one item, each priced differently, and few are listed, so
  -- their "lowest price" jumps around for reasons that are not bargains.
  -- Flips and cycles are for goods that trade in volume.
  if info.classID == CLASS_WEAPON or info.classID == CLASS_ARMOR or stats.averageQuantity < MIN_LISTED then
    return
  end

  local affordable = math.max(1, math.floor(context.perItemCap / price))
  local suggested = math.min(math.max(quantity, 1), affordable)
  if stats.turnoverPerDay then
    suggested = math.min(suggested, math.max(1, math.ceil(stats.turnoverPerDay * 0.25)))
  end

  local kind, target
  -- A price that swings is judged against its swing first; otherwise against
  -- its usual price.
  if context.cycles and stats.days >= ns.CYCLE_DAYS and stats.low20 > 0
    and stats.high80 >= stats.low20 * 1.3 and price <= stats.low20 * 1.05
    -- The low has to be a real dip below the usual price, not the usual price
    -- of an item that only spikes now and then, and it must have bounced back
    -- from a dip before, so a price that is only sliding does not count.
    and stats.median >= stats.low20 * 1.15
    and stats.recovered then
    kind, target = "cycle", stats.high80
  elseif context.flips and stats.days >= ns.FLIP_DAYS and price <= stats.median * (1 - context.flipDiscount)
    -- "Usual price" only means something if the price has been steady. A
    -- cheapest listing that jumps around (thin gear) or a price that is
    -- sliding day after day would look like a bargain every time.
    and stats.high80 <= stats.low20 * 1.3
    and stats.lastPrice >= stats.median * 0.85 then
    kind, target = "flip", stats.median
  end
  if not kind then
    return
  end
  local profit = target * keep - price
  if profit < price * context.minMargin or profit * suggested < context.minProfit then
    return
  end
  local note
  if kind == "cycle" and stats.dearDay then
    note = "Usually highest on " .. stats.dearDay
  end
  out[#out + 1] = {
    id = itemID, kind = kind, price = price,
    buyUpTo = math.floor(target * keep / (1 + context.minMargin)),
    value = target, profitEach = profit, quantity = suggested, quantityText = tostring(suggested),
    -- Only the cheapest listing is known to be at this price, so the profit
    -- shown is for one. The quantity is how many are worth buying if more
    -- turn out to be listed that low.
    total = profit, speed = ns.Stats.SpeedText(stats), note = note,
  }
end

local computing = false
local computeStarted = 0

function Strategies.Compute(done)
  if computing and time() - computeStarted < 30 then
    return
  end
  if not ns.HasAuctionator() then
    return
  end
  computing = true
  computeStarted = time()
  local market = ns.Market()
  local gold = ns.Gold()
  local context = {
    cut = ns.Setting("ahCutPercent") / 100,
    minProfit = ns.Setting("minProfitSilver") * 100,
    minMargin = ns.Setting("minMarginPercent") / 100,
    flipDiscount = ns.Setting("flipDiscountPercent") / 100,
    perItemCap = gold > 0 and gold * ns.Setting("perItemPercent") / 100 or math.huge,
    vendor = ns.Setting("showVendor"),
    disenchant = ns.Setting("showDisenchant") and ns.CanDisenchant(),
    flips = ns.Setting("showFlips"),
    cycles = ns.Setting("showCycles"),
    skipped = 0,
  }
  local ids = {}
  for itemID in pairs(market.now) do
    ids[#ids + 1] = itemID
  end
  local out = {}
  ns.Batch(ids, 250, function(itemID)
    local price = market.now[itemID]
    if price and price > 0 then
      ns.Safely("evaluate", evaluate, itemID, price, context, out)
    end
  end, function()
    for _, pick in ipairs(out) do
      if ns.Recorder.ownListings[pick.id] then
        pick.own = true
      end
    end
    table.sort(out, function(a, b)
      if a.total ~= b.total then
        return a.total > b.total
      end
      return a.id < b.id
    end)
    Strategies.results = out
    Strategies.computedAt = time()
    Strategies.skippedOverCap = context.skipped
    computing = false
    ns.Fire("OPPORTUNITIES_READY")
    if done then
      done(out)
    end
  end)
end

function Strategies.Budget()
  local gold = ns.Gold()
  return gold * ns.Setting("budgetPercent") / 100, gold * ns.Setting("perItemPercent") / 100
end

-- Tick picks from the most profitable down until the visit budget is used.
function Strategies.SelectWithinBudget(list)
  local budget = Strategies.Budget()
  local spent = 0
  for _, pick in ipairs(list) do
    local cost = pick.price
    if spent + cost <= budget or ns.Gold() == 0 then
      pick.selected = true
      spent = spent + cost
    else
      pick.selected = false
    end
  end
  return spent
end

-- Hand picks to Auctionator. At the auction house this opens its Shopping tab
-- and searches right away; elsewhere it saves a shopping list for later.
-- Buying is still one click per purchase in Auctionator.
function Strategies.SendToAuctionator(picks)
  if not ns.HasAuctionator() then
    ns.Print("Auctionator is not loaded, so there is nowhere to send the picks.")
    return false
  end
  local terms, strings, seen = {}, {}, {}
  for _, pick in ipairs(picks) do
    local name = ns.Items.Name(pick.id)
    if not seen[name] and not name:find("[;^]") then
      seen[name] = true
      local term = { searchString = name, isExact = true, categoryKey = "" }
      if pick.buyUpTo and pick.buyUpTo > 0 then
        term.maxPrice = pick.buyUpTo
      end
      terms[#terms + 1] = term
    end
  end
  if #terms == 0 then
    ns.Print("Nothing is ticked. Tick the picks you want first.")
    return false
  end
  local api = Auctionator.API.v1
  if ns.IsAuctionHouseOpen() then
    local ok = pcall(api.MultiSearchAdvanced, ns.caller, terms)
    if ok then
      ns.Print("Searching %d picks in Auctionator's Shopping tab. Check the real listings before you buy.", #terms)
      return true
    end
  end
  for index, term in ipairs(terms) do
    strings[index] = ns.Safely("search string", api.ConvertToSearchString, ns.caller, term)
  end
  local listName = "Gold Printer picks"
  local ok, problem = pcall(api.CreateShoppingList, ns.caller, listName, strings)
  if not ok then
    ns.Print("Could not create the Auctionator shopping list: %s", tostring(problem))
    return false
  end
  ns.Print("Saved %d picks to the Auctionator shopping list \"%s\". Open it in the Shopping tab at the auction house.", #terms, listName)
  return true
end

-- ---------------------------------------------------------------------------
-- Holdings: what the ledger says you bought and have not sold yet, with a
-- sell signal from the latest scan.
-- ---------------------------------------------------------------------------

function Strategies.Holdings()
  local keep = 1 - ns.Setting("ahCutPercent") / 100
  local target = ns.Setting("sellTargetPercent") / 100
  local list = {}
  for _, holding in ipairs(ns.Ledger.Holdings()) do
    local stats = holding.id and ns.Stats.Get(holding.id)
    local now = stats and stats.now
    holding.now = now
    if now and holding.averageCost > 0 then
      local net = now * keep
      holding.gain = (net - holding.averageCost) / holding.averageCost
      if holding.gain >= target then
        holding.signal = "Sell"
        holding.rank = 1
      elseif stats.high80 and now >= stats.high80 and holding.gain > 0 then
        holding.signal = "Sell (near its high)"
        holding.rank = 1
      elseif holding.gain < 0 then
        holding.signal = "Below cost: hold"
        holding.rank = 3
      else
        holding.signal = "Hold"
        holding.rank = 2
      end
      if stats.dearDay and holding.rank > 1 then
        holding.signal = holding.signal .. " (high on " .. stats.dearDay .. "s)"
      end
    else
      holding.signal = now and "Hold" or "None listed"
      holding.rank = 2
    end
    list[#list + 1] = holding
  end
  table.sort(list, function(a, b)
    if a.rank ~= b.rank then
      return a.rank < b.rank
    end
    return a.cost > b.cost
  end)
  return list
end

function Strategies.SellSignalCount()
  local count = 0
  for _, holding in ipairs(Strategies.Holdings()) do
    if holding.rank == 1 then
      count = count + 1
    end
  end
  return count
end

-- Recompute after every recorded scan and tell the player what was found.
ns.On("SCAN_RECORDED", function(listed, unknown)
  Strategies.Compute(function(out)
    local sells = Strategies.SellSignalCount()
    ns.Print("Scan recorded: %d items. %d picks%s. Type /fgp or press the Gold Printer button.",
      listed or 0, #out, sells > 0 and string.format(", %d holdings ready to sell", sells) or "")
    if unknown and unknown > 0 then
      ns.Print("The game could not load details for %d items, so those were not checked.", unknown)
    end
  end)
end)

ns.On("SETTINGS_CHANGED", function()
  disenchantCache = {}
end)
