-- Forever Gold Printer: probe build.
--
-- This build makes no trades. It only checks what the WoW: Forever client and
-- Auctionator expose, so the real addon is built on facts. It never buys,
-- bids, posts or cancels, and it never starts an auction house scan itself.
--
-- Everything it finds is printed to chat and saved to ForeverGoldPrinterDB.log
-- (written to disk on logout or /reload).
--
-- Commands:
--   /fgp            run the general checks again
--   /fgp price      shift-click an item after the command to test price calls
--   /fgp diff       compare the last two scan snapshots
--   /fgp clear      wipe the saved log and snapshots

local ADDON_NAME = ...
local PREFIX = "|cffffd100FGP|r "
local MAX_LOG_LINES = 800
local ROWS_PER_FRAME = 2000
local MAX_SNAPSHOTS = 2

local db -- set on ADDON_LOADED

local function log(fmt, ...)
  local line = select("#", ...) > 0 and string.format(fmt, ...) or tostring(fmt)
  print(PREFIX .. line)
  if db then
    local entries = db.log
    entries[#entries + 1] = date("%Y-%m-%d %H:%M:%S") .. " " .. line
    while #entries > MAX_LOG_LINES do
      table.remove(entries, 1)
    end
  end
end

local function yesno(value)
  return value and "yes" or "NO"
end

local function sortedKeys(tbl)
  local keys = {}
  for key in pairs(tbl) do
    keys[#keys + 1] = tostring(key)
  end
  table.sort(keys)
  return keys
end

local function formatMoney(copper)
  if type(copper) ~= "number" then
    return tostring(copper)
  end
  local gold = math.floor(copper / 10000)
  local silver = math.floor((copper % 10000) / 100)
  local rest = copper % 100
  return string.format("%dg %ds %dc", gold, silver, rest)
end

-- ---------------------------------------------------------------------------
-- Check 1: client and saved data
-- ---------------------------------------------------------------------------

local function checkClient()
  local version, build, buildDate, interface = GetBuildInfo()
  log("Client %s build %s, interface %s, project id %s", tostring(version), tostring(build), tostring(interface), tostring(WOW_PROJECT_ID))
  log("Realm '%s', faction %s", tostring(GetRealmName and GetRealmName()), tostring(UnitFactionGroup and UnitFactionGroup("player")))
end

local function checkSavedVariables()
  db.loads = (db.loads or 0) + 1
  if db.loads > 1 then
    log("Saved data: OK. This is load #%d; previous load was at %s", db.loads, tostring(db.lastLoad))
  else
    log("Saved data: first load. /reload once, then check that this line says load #2")
  end
  db.lastLoad = date("%Y-%m-%d %H:%M:%S")
end

-- ---------------------------------------------------------------------------
-- Check 2: Blizzard auction house and profession APIs
-- ---------------------------------------------------------------------------

local AH_FUNCTIONS = {
  "ReplicateItems", "GetNumReplicateItems", "GetReplicateItemInfo", "GetReplicateItemLink",
  "GetReplicateItemTimeLeft", "SendBrowseQuery", "SendSearchQuery", "GetBrowseResults",
  "GetItemSearchResultInfo", "GetCommoditySearchResultInfo", "QueryOwnedAuctions",
  "GetNumOwnedAuctions", "GetOwnedAuctionInfo", "IsThrottledMessageSystemReady",
}

local OTHER_GLOBALS = {
  "C_AuctionHouse", "AuctionHouseFrame", "AuctionFrame", "QueryAuctionItems",
  "C_TradeSkillUI", "GetProfessions", "GetNumSkillLines", "GetSkillLineInfo",
  "C_Timer", "C_Item", "GetItemInfo", "GetCoinTextureString", "Settings",
}

local function checkBlizzardApis()
  local present, missing = {}, {}
  for _, name in ipairs(OTHER_GLOBALS) do
    local list = _G[name] ~= nil and present or missing
    list[#list + 1] = name
  end
  log("Globals present: %s", table.concat(present, ", "))
  log("Globals missing: %s", #missing > 0 and table.concat(missing, ", ") or "none")

  if C_AuctionHouse then
    present, missing = {}, {}
    for _, name in ipairs(AH_FUNCTIONS) do
      local list = C_AuctionHouse[name] ~= nil and present or missing
      list[#list + 1] = name
    end
    log("C_AuctionHouse has: %s", table.concat(present, ", "))
    log("C_AuctionHouse lacks: %s", #missing > 0 and table.concat(missing, ", ") or "none")
  end
end

local function checkProfessions()
  -- Classic-style skill list: works without opening a profession window.
  if GetNumSkillLines and GetSkillLineInfo then
    local found = {}
    for index = 1, GetNumSkillLines() do
      local name, isHeader, _, rank, _, _, maxRank = GetSkillLineInfo(index)
      if name and not isHeader and maxRank and maxRank > 1 then
        found[#found + 1] = string.format("%s %s/%s", name, tostring(rank), tostring(maxRank))
      end
    end
    log("Skill lines (classic API): %s", #found > 0 and table.concat(found, "; ") or "none read")
  end
  if GetProfessions then
    local ok, first, second = pcall(GetProfessions)
    log("GetProfessions: ok=%s, slots %s and %s", tostring(ok), tostring(first), tostring(second))
  end
end

-- ---------------------------------------------------------------------------
-- Check 3: Auctionator's public API
-- ---------------------------------------------------------------------------

local function auctionatorApi()
  return Auctionator and Auctionator.API and Auctionator.API.v1
end

local dbUpdateRegistered = false

local function checkAuctionator()
  if not Auctionator then
    log("Auctionator: NOT loaded. Install and enable it, then /reload")
    return
  end
  local api = auctionatorApi()
  if not api then
    log("Auctionator is loaded but Auctionator.API.v1 is missing")
    return
  end
  log("Auctionator.API.v1 functions: %s", table.concat(sortedKeys(api), ", "))

  if api.RegisterForDBUpdate and not dbUpdateRegistered then
    local ok, err = pcall(api.RegisterForDBUpdate, ADDON_NAME, function()
      log("Auctionator price database updated (RegisterForDBUpdate callback fired)")
    end)
    dbUpdateRegistered = ok
    log("RegisterForDBUpdate: %s", ok and "registered" or ("failed: " .. tostring(err)))
  end
end

local PRICE_CALLS_BY_LINK = {
  "GetAuctionPriceByItemLink", "GetAuctionAgeByItemLink", "GetVendorPriceByItemLink",
  "GetDisenchantPriceByItemLink",
}
local PRICE_CALLS_BY_ID = {
  "GetAuctionPriceByItemID", "GetAuctionAgeByItemID", "GetVendorPriceByItemID",
  "GetDisenchantPriceByItemID",
}

local function testPriceCalls(itemLink)
  local api = auctionatorApi()
  if not api then
    log("Price test: Auctionator API not available")
    return
  end
  local itemID = tonumber(itemLink:match("item:(%d+)"))
  log("Price test for %s (item id %s)", itemLink, tostring(itemID))
  local function try(name, argument)
    local fn = api[name]
    if not fn then
      log("  %s: not in this Auctionator build", name)
      return
    end
    local ok, result = pcall(fn, ADDON_NAME, argument)
    if not ok then
      log("  %s: error %s", name, tostring(result))
    elseif name:find("Age") then
      log("  %s: %s (days since last seen)", name, tostring(result))
    else
      log("  %s: %s", name, result and formatMoney(result) or "nil")
    end
  end
  for _, name in ipairs(PRICE_CALLS_BY_LINK) do
    try(name, itemLink)
  end
  if itemID then
    for _, name in ipairs(PRICE_CALLS_BY_ID) do
      try(name, itemID)
    end
    local sellPrice = select(11, GetItemInfo(itemID))
    log("  GetItemInfo vendor sell price: %s", sellPrice and formatMoney(sellPrice) or "nil")
  end
end

-- ---------------------------------------------------------------------------
-- Check 4: can we attach our own UI to the auction house window?
-- ---------------------------------------------------------------------------

local AUCTIONATOR_FRAMES = {
  "AuctionatorShoppingFrame", "AuctionatorSellingFrame", "AuctionatorCancellingFrame",
  "AuctionatorConfigFrame", "AuctionatorAHTabsContainer", "AuctionatorTabs_Shopping",
  "AuctionatorTabs_Selling",
}

local testPanel

local function checkAuctionHouseFrame()
  local frame = AuctionHouseFrame or AuctionFrame
  if not frame then
    log("AH window: neither AuctionHouseFrame nor AuctionFrame exists")
    return
  end
  log("AH window: %s, %s x %s, %s Blizzard tabs", frame:GetName() or "?", math.floor(frame:GetWidth()), math.floor(frame:GetHeight()), tostring(frame.Tabs and #frame.Tabs or frame.numTabs))

  local present, missing = {}, {}
  for _, name in ipairs(AUCTIONATOR_FRAMES) do
    local list = _G[name] ~= nil and present or missing
    list[#list + 1] = name
  end
  log("Auctionator frames found: %s", #present > 0 and table.concat(present, ", ") or "none")
  log("Auctionator frames not found: %s", #missing > 0 and table.concat(missing, ", ") or "none")

  if not testPanel then
    local ok, err = pcall(function()
      testPanel = CreateFrame("Frame", "ForeverGoldPrinterProbePanel", frame, "BasicFrameTemplateWithInset")
      testPanel:SetSize(220, 120)
      testPanel:SetPoint("TOPLEFT", frame, "TOPRIGHT", 4, 0)
      local title = testPanel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
      title:SetPoint("TOP", 0, -6)
      title:SetText("Gold Printer probe")
      local body = testPanel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      body:SetPoint("TOPLEFT", 14, -34)
      body:SetWidth(190)
      body:SetJustifyH("LEFT")
      body:SetText("If you can read this beside the auction house, we can dock our advice panel here.")
    end)
    log("Docked test panel: %s", ok and "created to the right of the AH window. Can you see it?" or ("failed: " .. tostring(err)))
  end
end

-- ---------------------------------------------------------------------------
-- Check 5: reading listing rows after someone else's full scan
--
-- We never call ReplicateItems ourselves. When Auctionator's Full Scan
-- finishes, the client fires REPLICATE_ITEM_LIST_UPDATE and the rows are
-- readable by any addon. We summarise them per item so two snapshots can be
-- compared (the basis of the sell-speed estimate).
-- ---------------------------------------------------------------------------

local scanInProgress = false

local function printDiff()
  local snapshots = db.snapshots
  if #snapshots < 2 then
    log("Diff: need two scan snapshots, have %d. Run Auctionator's Full Scan again later (15 minute cooldown)", #snapshots)
    return
  end
  local older, newer = snapshots[#snapshots - 1], snapshots[#snapshots]
  local minutes = (newer.time - older.time) / 60
  local dropped, grew, gone, appeared = {}, 0, 0, 0
  for itemID, old in pairs(older.items) do
    local new = newer.items[itemID]
    if not new then
      gone = gone + 1
    elseif new.quantity < old.quantity then
      dropped[#dropped + 1] = { itemID = itemID, delta = old.quantity - new.quantity, old = old, new = new }
    elseif new.quantity > old.quantity then
      grew = grew + 1
    end
  end
  for itemID in pairs(newer.items) do
    if not older.items[itemID] then
      appeared = appeared + 1
    end
  end
  log("Diff over %.0f minutes: %d items lost stock, %d gained, %d vanished, %d new", minutes, #dropped, grew, gone, appeared)
  table.sort(dropped, function(a, b) return a.delta > b.delta end)
  for index = 1, math.min(10, #dropped) do
    local entry = dropped[index]
    local name = GetItemInfo(entry.itemID) or ("item " .. entry.itemID)
    log("  %s: %d -> %d listed (-%d), lowest %s -> %s", name, entry.old.quantity, entry.new.quantity, entry.delta, formatMoney(entry.old.minPrice), formatMoney(entry.new.minPrice))
  end
end

local function readReplicateRows()
  if scanInProgress then
    return
  end
  if not (C_AuctionHouse and C_AuctionHouse.GetNumReplicateItems and C_AuctionHouse.GetReplicateItemInfo) then
    log("Scan rows: replicate functions missing, cannot read listings")
    return
  end
  local total = C_AuctionHouse.GetNumReplicateItems()
  log("Scan rows: full scan finished with %d listing rows. Reading them...", total)
  if total == 0 then
    return
  end

  scanInProgress = true
  local startedAt = GetTime()
  local snapshot = { time = time(), rows = total, items = {}, unresolved = 0 }
  local index = 0 -- replicate rows are zero-based
  local sampleLogged = 0

  local function step()
    local stopAt = math.min(index + ROWS_PER_FRAME, total)
    while index < stopAt do
      local ok, name, _, count, _, _, _, _, _, _, buyoutPrice, _, _, _, _, _, _, itemID = pcall(C_AuctionHouse.GetReplicateItemInfo, index)
      if ok and itemID and itemID > 0 and count and count > 0 then
        local entry = snapshot.items[itemID]
        if not entry then
          entry = { quantity = 0, auctions = 0, minPrice = nil }
          snapshot.items[itemID] = entry
        end
        entry.quantity = entry.quantity + count
        entry.auctions = entry.auctions + 1
        if buyoutPrice and buyoutPrice > 0 then
          local unitPrice = math.floor(buyoutPrice / count)
          if not entry.minPrice or unitPrice < entry.minPrice then
            entry.minPrice = unitPrice
          end
        end
        if sampleLogged < 3 then
          sampleLogged = sampleLogged + 1
          local timeLeft = C_AuctionHouse.GetReplicateItemTimeLeft and C_AuctionHouse.GetReplicateItemTimeLeft(index)
          log("  sample row %d: %s x%d, buyout %s, time left bucket %s", index, tostring(name), count, formatMoney(buyoutPrice), tostring(timeLeft))
        end
      else
        snapshot.unresolved = snapshot.unresolved + 1
      end
      index = index + 1
    end
    if index < total then
      C_Timer.After(0, step)
      return
    end

    local distinct = 0
    for _ in pairs(snapshot.items) do
      distinct = distinct + 1
    end
    local snapshots = db.snapshots
    snapshots[#snapshots + 1] = snapshot
    while #snapshots > MAX_SNAPSHOTS do
      table.remove(snapshots, 1)
    end
    scanInProgress = false
    log("Scan rows: read %d rows in %.1fs, %d distinct items, %d rows unreadable", total, GetTime() - startedAt, distinct, snapshot.unresolved)
    if #snapshots >= 2 then
      printDiff()
    else
      log("Snapshot 1 saved. Scan again in a few hours (or after 15 minutes) and I will compare the two")
    end
  end

  step()
end

-- ---------------------------------------------------------------------------
-- Wiring
-- ---------------------------------------------------------------------------

local function runGeneralChecks()
  log("---- Forever Gold Printer probe ----")
  checkClient()
  checkBlizzardApis()
  checkProfessions()
  checkAuctionator()
  log("Next: open the auction house, then press Auctionator's Full Scan")
end

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")

-- These may not exist on every client flavour, so register them defensively.
for _, eventName in ipairs({ "AUCTION_HOUSE_SHOW", "REPLICATE_ITEM_LIST_UPDATE" }) do
  local ok = pcall(events.RegisterEvent, events, eventName)
  if not ok then
    print(PREFIX .. "event not available on this client: " .. eventName)
  end
end

events:SetScript("OnEvent", function(_, event, argument)
  if event == "ADDON_LOADED" and argument == ADDON_NAME then
    ForeverGoldPrinterDB = ForeverGoldPrinterDB or {}
    db = ForeverGoldPrinterDB
    db.log = db.log or {}
    db.snapshots = db.snapshots or {}
    checkSavedVariables()
  elseif event == "PLAYER_LOGIN" then
    -- Wait a moment so Auctionator has finished loading.
    C_Timer.After(3, runGeneralChecks)
  elseif event == "AUCTION_HOUSE_SHOW" then
    log("---- Auction house opened ----")
    checkAuctionHouseFrame()
    checkAuctionator()
    if C_AuctionHouse and C_AuctionHouse.IsThrottledMessageSystemReady then
      log("Throttle ready right now: %s", yesno(C_AuctionHouse.IsThrottledMessageSystemReady()))
    end
  elseif event == "REPLICATE_ITEM_LIST_UPDATE" then
    readReplicateRows()
  end
end)

SLASH_FOREVERGOLDPRINTER1 = "/fgp"
SlashCmdList["FOREVERGOLDPRINTER"] = function(message)
  message = message or ""
  local command, rest = message:match("^(%S*)%s*(.-)$")
  command = (command or ""):lower()
  if command == "price" then
    if rest and rest:find("item:") then
      testPriceCalls(rest)
    else
      log("Usage: type /fgp price, then shift-click an item so its link is added, then press Enter")
    end
  elseif command == "diff" then
    printDiff()
  elseif command == "clear" then
    db.log = {}
    db.snapshots = {}
    log("Saved log and snapshots cleared")
  else
    runGeneralChecks()
  end
end
