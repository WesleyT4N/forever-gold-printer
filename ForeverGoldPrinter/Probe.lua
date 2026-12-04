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
local MAX_SNAPSHOTS = 4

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

-- One failing check must not hide the others, so run each one guarded.
local function safely(label, fn, ...)
  local ok, err = pcall(fn, ...)
  if not ok then
    log("CHECK FAILED (%s): %s", label, tostring(err))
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
  -- Forever has no classic realms, so find something else to key saved data by.
  local function try(label, fn, ...)
    if not fn then
      log("  %s: function missing", label)
      return
    end
    local ok, a, b = pcall(fn, ...)
    log("  %s: %s, %s", label, ok and tostring(a) or "error", tostring(b))
  end
  try("GetNormalizedRealmName", GetNormalizedRealmName)
  try("GetRealmID", GetRealmID)
  try("UnitFullName", UnitFullName, "player")
  try("GetCurrentRegion", GetCurrentRegion)
  try("C_Seasons.GetActiveSeason", C_Seasons and C_Seasons.GetActiveSeason)
  try("C_GameRules.IsHardcoreActive", C_GameRules and C_GameRules.IsHardcoreActive)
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
    if ok and GetProfessionInfo then
      for _, slot in ipairs({ first, second }) do
        local infoOk, name, _, rank, maxRank, _, _, skillLine = pcall(GetProfessionInfo, slot)
        log("  profession slot %s: %s %s/%s (skill line %s)", tostring(slot), infoOk and tostring(name) or "error", tostring(rank), tostring(maxRank), tostring(skillLine))
      end
    end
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

-- Find Auctionator's real frame names instead of guessing them.
local function listAuctionatorFrames()
  local names = {}
  for key, value in pairs(_G) do
    if type(key) == "string" and key:find("^Auctionator") and type(value) == "table" and type(value.GetObjectType) == "function" then
      local ok, objectType = pcall(value.GetObjectType, value)
      local shown = ok and value.IsShown and value:IsShown()
      names[#names + 1] = string.format("%s(%s%s)", key, ok and tostring(objectType) or "?", shown and ",shown" or "")
    end
  end
  table.sort(names)
  log("Auctionator frames in the global table: %d", #names)
  -- Chat lines have a length limit, so print in small groups.
  for first = 1, math.min(#names, 120), 6 do
    log("  %s", table.concat(names, ", ", first, math.min(first + 5, #names)))
  end
end

local function listTabs(frame)
  local tabs = frame.Tabs
  if type(tabs) ~= "table" then
    log("AH tabs: frame.Tabs is %s", type(tabs))
    return
  end
  local labels = {}
  for index, tab in ipairs(tabs) do
    if type(tab) ~= "table" then
      tab = {}
    end
    local text = tab.GetText and tab:GetText() or (tab.Text and tab.Text.GetText and tab.Text:GetText())
    labels[#labels + 1] = string.format("%d=%s[%s]", index, tostring(text), tostring(tab.GetName and tab:GetName()))
  end
  log("AH tabs (Blizzard list): %s", table.concat(labels, ", "))
end

local testPanel

local function checkAuctionHouseFrame()
  local frame = AuctionHouseFrame or AuctionFrame
  if not frame then
    log("AH window: neither AuctionHouseFrame nor AuctionFrame exists")
    return
  end
  log("AH window: %s, %s x %s, %s Blizzard tabs", frame:GetName() or "?", math.floor(frame:GetWidth()), math.floor(frame:GetHeight()), tostring(frame.Tabs and #frame.Tabs or frame.numTabs))

  safely("tabs", listTabs, frame)
  -- Auctionator adds its tabs a moment after the window opens.
  C_Timer.After(1, function() safely("auctionator frames", listAuctionatorFrames) end)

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
-- Check 6: how does Auctionator's Full Scan actually fetch data?
--
-- The first probe saw Auctionator's price database update with no
-- REPLICATE_ITEM_LIST_UPDATE event. So we watch which query functions get
-- called and which auction house events fire, and try to build the same
-- per-item snapshot from browse results.
-- ---------------------------------------------------------------------------

local WATCHED_CALLS = {
  "ReplicateItems", "SendBrowseQuery", "RequestMoreBrowseResults", "SendSearchQuery",
  "SendSellSearchQuery", "SearchForFavorites", "QueryOwnedAuctions",
}
local WATCHED_EVENTS = {
  "REPLICATE_ITEM_LIST_UPDATE", "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED",
  "AUCTION_HOUSE_BROWSE_RESULTS_ADDED", "AUCTION_HOUSE_BROWSE_FAILURE",
  "COMMODITY_SEARCH_RESULTS_UPDATED", "COMMODITY_SEARCH_RESULTS_ADDED",
  "ITEM_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_ADDED",
  "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED",
  "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT", "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE",
  "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", "OWNED_AUCTIONS_UPDATED",
  "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_HOUSE_PURCHASE_COMPLETED",
  "AUCTION_HOUSE_SHOW_NOTIFICATION", "AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION",
  "AUCTION_HOUSE_CLOSED",
}

local activity = { calls = {}, events = {} }
local activityTimer = 0
local hooksInstalled = false

local function takeBrowseSnapshot(isFullScan)
  if not (C_AuctionHouse and C_AuctionHouse.GetBrowseResults) then
    return
  end
  local ok, results = pcall(C_AuctionHouse.GetBrowseResults)
  if not ok or type(results) ~= "table" then
    log("Browse results: could not read (%s)", tostring(results))
    return
  end
  log("Browse results: %d item rows available", #results)
  if #results == 0 then
    return
  end
  local sample = results[1]
  local keyFields = sample.itemKey and table.concat(sortedKeys(sample.itemKey), ",") or "no itemKey"
  log("  row fields: %s; itemKey fields: %s", table.concat(sortedKeys(sample), ","), keyFields)
  for index = 1, math.min(3, #results) do
    local row = results[index]
    local itemID = row.itemKey and row.itemKey.itemID
    log("  sample: %s, quantity %s, lowest %s", tostring(itemID and GetItemInfo(itemID) or itemID), tostring(row.totalQuantity), formatMoney(row.minPrice))
  end
  -- Auctionator's Full Scan pages through every item with many
  -- RequestMoreBrowseResults calls. A normal search does not, and must not be
  -- saved as a snapshot or the comparison between scans is meaningless.
  if not isFullScan then
    log("  (normal search, not a full scan; not saved as a snapshot)")
    return
  end
  local snapshot = { time = time(), rows = #results, items = {}, unresolved = 0, source = "browse" }
  for _, row in ipairs(results) do
    local itemID = row.itemKey and row.itemKey.itemID
    if itemID and row.totalQuantity then
      local entry = snapshot.items[itemID]
      if not entry then
        entry = { quantity = 0, auctions = 0, minPrice = nil }
        snapshot.items[itemID] = entry
      end
      entry.quantity = entry.quantity + row.totalQuantity
      entry.auctions = entry.auctions + 1 -- here: number of item variants, not listings
      if row.minPrice and row.minPrice > 0 and (not entry.minPrice or row.minPrice < entry.minPrice) then
        entry.minPrice = row.minPrice
      end
    else
      snapshot.unresolved = snapshot.unresolved + 1
    end
  end
  local snapshots = db.snapshots
  snapshots[#snapshots + 1] = snapshot
  while #snapshots > MAX_SNAPSHOTS do
    table.remove(snapshots, 1)
  end
  log("Browse snapshot saved: %d rows, %d unreadable", #results, snapshot.unresolved)
  if #snapshots >= 2 then
    printDiff()
  end
end

local function flushActivity(token)
  if token ~= activityTimer then
    return -- more activity arrived; a later timer will report
  end
  local parts = {}
  for _, name in ipairs(WATCHED_CALLS) do
    if activity.calls[name] then
      parts[#parts + 1] = string.format("%s x%d", name, activity.calls[name])
    end
  end
  log("Query calls in the last burst: %s", #parts > 0 and table.concat(parts, ", ") or "none")
  parts = {}
  for _, name in ipairs(WATCHED_EVENTS) do
    if activity.events[name] then
      parts[#parts + 1] = string.format("%s x%d", name, activity.events[name])
    end
  end
  log("AH events in the last burst: %s", #parts > 0 and table.concat(parts, ", ") or "none")
  local sawBrowse = activity.events.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED or activity.events.AUCTION_HOUSE_BROWSE_RESULTS_ADDED
  local isFullScan = (activity.calls.RequestMoreBrowseResults or 0) >= 10
  activity = { calls = {}, events = {} }
  if sawBrowse then
    safely("browse snapshot", takeBrowseSnapshot, isFullScan)
  end
end

local function noteActivity(kind, name)
  activity[kind][name] = (activity[kind][name] or 0) + 1
  activityTimer = activityTimer + 1
  local token = activityTimer
  -- Report once things have been quiet for five seconds.
  C_Timer.After(5, function() flushActivity(token) end)
end

local function installCallHooks()
  if hooksInstalled or not C_AuctionHouse then
    return
  end
  hooksInstalled = true
  local hooked, failed = {}, {}
  for _, name in ipairs(WATCHED_CALLS) do
    local ok = C_AuctionHouse[name] and pcall(hooksecurefunc, C_AuctionHouse, name, function()
      noteActivity("calls", name)
    end)
    local list = ok and hooked or failed
    list[#list + 1] = name
  end
  log("Watching query calls: %s", table.concat(hooked, ", "))
  if #failed > 0 then
    log("Could not watch: %s", table.concat(failed, ", "))
  end
end

-- ---------------------------------------------------------------------------
-- Wiring
-- ---------------------------------------------------------------------------

local function runGeneralChecks()
  log("---- Forever Gold Printer probe ----")
  safely("client", checkClient)
  safely("blizzard apis", checkBlizzardApis)
  safely("professions", checkProfessions)
  safely("auctionator", checkAuctionator)
  log("Next: open the auction house, then press Auctionator's Full Scan")
end

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")

-- These may not exist on every client flavour, so register them defensively.
local unavailableEvents = {}
local watchedEventSet = {}
local function registerSafely(eventName)
  if not pcall(events.RegisterEvent, events, eventName) then
    unavailableEvents[#unavailableEvents + 1] = eventName
  end
end
registerSafely("AUCTION_HOUSE_SHOW")
for _, eventName in ipairs(WATCHED_EVENTS) do
  watchedEventSet[eventName] = true
  registerSafely(eventName)
end

events:SetScript("OnEvent", function(_, event, argument)
  if event == "ADDON_LOADED" and argument == ADDON_NAME then
    ForeverGoldPrinterDB = ForeverGoldPrinterDB or {}
    db = ForeverGoldPrinterDB
    db.log = db.log or {}
    db.snapshots = db.snapshots or {}
    -- An earlier probe build saved a normal 500-row search as a snapshot.
    -- Drop anything that small so scans are only compared with real scans.
    for index = #db.snapshots, 1, -1 do
      if (db.snapshots[index].rows or 0) < 1000 then
        table.remove(db.snapshots, index)
      end
    end
    checkSavedVariables()
    installCallHooks()
  elseif event == "PLAYER_LOGIN" then
    -- Wait a moment so Auctionator has finished loading.
    C_Timer.After(3, runGeneralChecks)
  elseif event == "AUCTION_HOUSE_SHOW" then
    log("---- Auction house opened ----")
    safely("ah frame", checkAuctionHouseFrame)
    safely("auctionator", checkAuctionator)
    if C_AuctionHouse and C_AuctionHouse.IsThrottledMessageSystemReady then
      log("Throttle ready right now: %s", yesno(C_AuctionHouse.IsThrottledMessageSystemReady()))
    end
    if #unavailableEvents > 0 then
      log("Events this client does not have: %s", table.concat(unavailableEvents, ", "))
    end
  elseif watchedEventSet[event] then
    noteActivity("events", event)
    if event == "REPLICATE_ITEM_LIST_UPDATE" then
      safely("replicate rows", readReplicateRows)
    end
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
