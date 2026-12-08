"""Offline test: loads the addon into Lua 5.1 with a stubbed game client.

    pip install lupa
    python3 tests/run.py

It simulates ten days of Auctionator full scans, mailbox invoices and the
window, and fails loudly on any Lua error or wrong result.
"""
import os
import sys
from lupa import lua51 as L

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "ForeverGoldPrinter")
lua = L.LuaRuntime()

STUB = r'''
local clock = 1796000000
function time(t) if t then return os.time(t) end return clock end
function Advance(seconds) clock = clock + seconds end
date = function(fmt, t) return os.date(fmt, t or clock) end
function GetBuildInfo() return "1.60.1", "71139", "x", 16001 end
function GetRealmName() return "" end
function GetCurrentRegion() return 1 end
function UnitFactionGroup() return "Alliance" end
function UnitName() return "Tester" end
function UnitFullName() return "Tester", "Pale" end
function GetMoney() return 5000000 end -- 500g
function GetProfessions() return 7, 8 end
function GetProfessionInfo(slot) return slot == 7 and "Tailoring" or "Enchanting" end
ITEM_QUALITY_COLORS = {}
for q = 0, 5 do ITEM_QUALITY_COLORS[q] = { hex = "|cffffffff" } end

Errors = {}
local realPcall = pcall
function pcall(f, ...)
  local r = { realPcall(f, ...) }
  if not r[1] then Errors[#Errors + 1] = tostring(r[2]) end
  return unpack(r)
end
function QuietPcall(f, ...) return realPcall(f, ...) end

-- item facts: name, link, quality, ..., vendor price (11), classID (12)
ItemFacts = {}
ItemAsks = {}
C_Item = { RequestLoadItemDataByID = function(id) Requested = (Requested or 0) + 1 end }
function GetItemInfo(id)
  -- like the real client: an item it has not seen answers nil the first two times
  ItemAsks[id] = (ItemAsks[id] or 0) + 1
  if id >= 100 and ItemAsks[id] <= 2 then return nil end
  local f = ItemFacts[id]
  if not f then return "Item " .. id, "|Hitem:" .. id .. "|h", 1, 1, 1, "", "", 1, "", 0, 0, 7 end
  return f.name, "|Hitem:" .. id .. "|h", f.quality or 1, 1, 1, "", "", 1, "", 0, f.vendor or 0, f.classID or 7
end

local timers = {}
C_Timer = { After = function(_, f) timers[#timers + 1] = f end }
function RunTimers() local guard = 0 while #timers > 0 and guard < 100000 do guard = guard + 1 local f = table.remove(timers, 1); f() end end

AllFrames, Texts = {}, {}
local function widget(kind, name, parent)
  local w = { kind = kind, name = name, parent = parent, shown = true, scripts = {}, events = {} }
  function w:Show() local was = self.shown self.shown = true if not was and self.scripts.OnShow then self.scripts.OnShow(self) end end
  function w:Hide() local was = self.shown self.shown = false if was and self.scripts.OnHide then self.scripts.OnHide(self) end end
  function w:IsShown() return self.shown end
  function w:SetScript(n, f) self.scripts[n] = f end
  function w:GetScript(n) return self.scripts[n] end
  function w:HookScript(n, f) local old = self.scripts[n] self.scripts[n] = function(...) if old then old(...) end f(...) end end
  function w:RegisterEvent(e) self.events[e] = true end
  function w:SetText(t) self.text = t end
  function w:GetText() return self.text or "" end
  function w:SetChecked(c) self.checked = c end
  function w:GetChecked() return self.checked end
  function w:Click(b) if self.scripts.OnClick then self.scripts.OnClick(self, b or "LeftButton") end end
  function w:CreateFontString() local fs = widget("FontString", nil, self) Texts[#Texts + 1] = fs return fs end
  function w:GetParent() return self.parent end
  function w:Enable() self.disabled = false end
  function w:Disable() self.disabled = true end
  setmetatable(w, { __index = function(_, key)
    if type(key) == "string" and key:match("^[A-Z]") and not key:match("^Title") then
      return function() end
    end
  end })
  AllFrames[#AllFrames + 1] = w
  return w
end
function CreateFrame(kind, name, parent, template)
  assert(type(kind) == "string")
  local w = widget(kind, name, parent)
  w.template = template
  if template == "BasicFrameTemplateWithInset" then w.TitleText = w:CreateFontString() end
  if name then _G[name] = w end
  return w
end
UIParent = widget("Frame", "UIParent")
UISpecialFrames = {}
GameTooltip = widget("GameTooltip", "GameTooltip")
GameTooltip.lines = {}
function GameTooltip:AddLine(t) self.lines[#self.lines + 1] = t end
function GameTooltip:AddDoubleLine(a, b) self.lines[#self.lines + 1] = a .. " " .. b end
function GameTooltip:SetHyperlink(l) self.lines = { l } end
function GameTooltip:GetItem() return "x", self.link end
DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) Chat[#Chat + 1] = m end }
Chat = {}
SlashCmdList = {}
function hooksecurefunc(t, n, h) local o = t[n]; t[n] = function(...) local r = o(...); h(...); return r end end
function Fire(e, ...) for _, f in ipairs(AllFrames) do if f.scripts.OnEvent and f.events[e] then f.scripts.OnEvent(f, e, ...) end end end

C_AuctionHouse = {
  RequestMoreBrowseResults = function() end,
  GetBrowseResults = function() return BrowseRows or {} end,
}
AuctionHouseFrame = widget("Frame", "AuctionHouseFrame")
AuctionatorSellingFrame = widget("Frame", "AuctionatorSellingFrame")
AuctionatorSellingFrame.shown = false

-- Auctionator, as far as we use it
local bus = { listeners = {} }
function bus:Register(listener, names) for _, n in ipairs(names) do self.listeners[n] = self.listeners[n] or {} table.insert(self.listeners[n], listener) end return self end
function bus:Fire(name, ...) for _, l in ipairs(self.listeners[name] or {}) do l:ReceiveEvent(name, ...) end end
Sent = {}
Auctionator = {
  EventBus = bus,
  IncrementalScan = { Events = { ScanComplete = "full_incremental_scan_complete" } },
  Selling = { Events = { BagItemClicked = "bag_item_clicked", ClearBagItem = "clear_bag_item" } },
  API = { v1 = {
    GetDisenchantPriceByItemID = function(caller, id) assert(type(caller) == "string") local f = ItemFacts[id] return f and f.de or nil end,
    MultiSearchAdvanced = function(caller, terms) assert(AuctionHouseFrame:IsShown(), "AH closed") Sent.search = terms end,
    ConvertToSearchString = function(caller, term) return '"' .. term.searchString .. '";' .. tostring(term.maxPrice) end,
    CreateShoppingList = function(caller, name, strings) Sent.list = { name = name, strings = strings } end,
  } },
}

-- mailbox
Inbox = {}
function GetInboxNumItems() return #Inbox end
function GetInboxInvoiceInfo(i) local m = Inbox[i] return m.type, m.name, "Someone", m.bid, m.bid, m.deposit or 0, m.cut or 0 end
function GetInboxHeaderInfo(i) local m = Inbox[i] return nil, nil, "Auction House", m.subject, 0, 0, m.daysLeft or 29.5 end
function GetInboxItem(i) local m = Inbox[i] if m.type == "buyer" then return m.name, m.id, nil, m.count end end
'''
lua.execute(STUB)

toc = open(os.path.join(ROOT, "ForeverGoldPrinter.toc"), encoding="utf-8").read()
assert "## Interface: 16001" in toc and "## SavedVariables: ForeverGoldPrinterDB" in toc, "toc is damaged"
files = [line.strip() for line in toc.splitlines() if line.strip().endswith(".lua")]
assert files, "toc lists no files"
lua.execute("NS = {}")
for name in files:
    path = os.path.join(ROOT, name)
    assert os.path.exists(path), f"toc lists a missing file: {name}"
    lua.globals().SRC = open(path, encoding="utf-8").read()
    lua.globals().SRCNAME = name
    lua.execute('local chunk = assert(loadstring(SRC, "@" .. SRCNAME)); chunk("ForeverGoldPrinter", NS)')

SCENARIO = r'''
local function check(condition, message) if not condition then error("CHECK FAILED: " .. message, 2) end end

ItemFacts[1] = { name = "Linen Scrap", vendor = 500 }                                -- listed below vendor
ItemFacts[2] = { name = "Green Blade", quality = 2, classID = 2, vendor = 100, de = 90000 }  -- cheap to disenchant
ItemFacts[3] = { name = "Steady Ore", vendor = 10 }                                   -- drops 50% on the last day
ItemFacts[4] = { name = "Raid Flask", vendor = 10 }                                   -- swings 100 <-> 160 silver
ItemFacts[5] = { name = "Pricey Gem", vendor = 10 }                                   -- costs more than the per-item cap

Fire("ADDON_LOADED", "SomethingElse")
Fire("ADDON_LOADED", "ForeverGoldPrinter")
Fire("PLAYER_LOGIN"); RunTimers()
check(ForeverGoldPrinterDB.chars.Tester.ruleset == "Pale", "ruleset default")
check(NS.MarketKey() == "1-Pale-Alliance", "market key " .. NS.MarketKey())
Fire("AUCTION_HOUSE_SHOW"); RunTimers()

local function scan(day, final, second)
  local rows = {}
  for id = 100, 1700 do
    rows[#rows + 1] = { itemKey = { itemID = id }, totalQuantity = 20 + (id % 7), minPrice = 1000 + id }
  end
  local function add(id, quantity, price) rows[#rows + 1] = { itemKey = { itemID = id }, totalQuantity = quantity, minPrice = price } end
  add(1, 5, 300)
  add(2, 1, 20000); add(2, 1, 30000) -- two variants of the same item
  add(3, second and 100 or 160, final and 25000 or 50000) -- restocked daily, 60 sell between scans
  add(4, second and 60 or 100, (day % 7 < 3 or final) and 10000 or 16000)
  add(5, 3, final and 2000000 or 9000000)
  add(6, second and 4 or 8, final and 5000 or ((day % 3 == 0) and 400000 or 30000)) -- cheapest listing jumps around
  add(7, second and 40 or 90, final and 30000 or (100000 - day * 6000))              -- price slides a little every day
  BrowseRows = rows
  Auctionator.EventBus:Fire("full_incremental_scan_complete", rows)
  RunTimers()
end

for day = 1, 10 do
  scan(day, false)
  Advance(3 * 3600)
  scan(day, false, true) -- a second scan the same day
  Advance(21 * 3600)
end
scan(11, true)

check(Requested and Requested >= 1601, "unknown items were requested from the game")
local known = 0
for _ in pairs(ForeverGoldPrinterDB.items) do known = known + 1 end
check(known == 1608 and NS.Items.loading == nil, "every item ends up cached, got " .. known)
local market = NS.Market()
check(market.scans == 21, "scan count " .. tostring(market.scans))
local history = market.history[3]
local _, entries = history:gsub(";", ";")
check(entries == 10, "one entry per day, got " .. (entries + 1) .. ": " .. history)
check(market.now[2] == 20000, "variants merged to the lowest price")
local stats = NS.Stats.Get(3)
check(stats.days == 10 and stats.median == 50000, "median " .. tostring(stats.median) .. " days " .. tostring(stats.days))
check(stats.turnoverPerDay and stats.turnoverPerDay > 0, "turnover measured")
check(stats.speed ~= nil, "speed rated")
check(NS.Stats.Get(100).speed == "slow", "an item whose quantity never drops is slow")

local byKind = {}
for _, pick in ipairs(NS.Strategies.results) do byKind[pick.id] = pick end
check(byKind[1] and byKind[1].kind == "vendor" and byKind[1].profitEach == 200, "below-vendor pick")
check(byKind[2] and byKind[2].kind == "disenchant", "disenchant pick")
check(byKind[3] and byKind[3].kind == "flip", "flip pick: " .. tostring(byKind[3] and byKind[3].kind))
check(byKind[4] and byKind[4].kind == "cycle", "cycle pick: " .. tostring(byKind[4] and byKind[4].kind))
check(not byKind[5], "item over the per-item cap is left out")
check(not byKind[100], "ordinary item is not a pick")
check(not byKind[6], "an item whose cheapest listing jumps around is not a flip")
check(not byKind[7], "an item whose price keeps sliding is not a flip")
check(#NS.Strategies.results == 4, "exactly four picks, got " .. #NS.Strategies.results)
check(byKind[3].quantity * byKind[3].price <= 5000000 * 0.05, "suggested quantity respects the per-item cap")
check(byKind[3].total == byKind[3].profitEach, "profit is shown for one item")

-- the window
SlashCmdList.FOREVERGOLDPRINTER("")
check(ForeverGoldPrinterFrame:IsShown(), "window opens")
local function clickButton(text)
  for _, f in ipairs(AllFrames) do
    if f.kind == "Button" and f.text == text and not f.disabled then f:Click() return true end
  end
  error("no button " .. text)
end
for _, title in ipairs({ "Holdings", "Ledger", "Watchlist", "Settings", "Opportunities" }) do clickButton(title) end
-- sort by Profit %: highest first, then reversed
local picksList
for _, f in ipairs(AllFrames) do
  if f.kind == "Button" and f.scripts.OnClick and not f.text then
    for _, fs in ipairs(Texts) do
      if fs.parent == f and fs.text == "Profit %" then picksList = f end
    end
  end
end
check(picksList, "Profit % header exists")
local function percent(pick) return pick.profitEach / pick.price end
picksList:Click()
local sorted = NS.Strategies.results
check(percent(sorted[1]) >= percent(sorted[2]) and percent(sorted[2]) >= percent(sorted[4]), "sorted by profit %, highest first")
picksList:Click()
sorted = NS.Strategies.results
check(percent(sorted[1]) <= percent(sorted[2]) and percent(sorted[2]) <= percent(sorted[4]), "second click reverses")
clickButton("Tick within budget")
clickButton("Search ticked in Auctionator")
check(Sent.search and #Sent.search == 4, "search sent to Auctionator")
check(Sent.search[1].isExact and Sent.search[1].maxPrice, "search terms are exact with a price cap")
check(ForeverGoldPrinterFrame:IsShown(), "window stays open after sending")
AuctionHouseFrame.shown = false
clickButton("Search ticked in Auctionator")
check(Sent.list and Sent.list.name == "Gold Printer picks" and #Sent.list.strings == 4, "shopping list saved away from the auction house")
AuctionHouseFrame.shown = true

-- mailbox: two identical purchases, one sale, one non-auction mail
Inbox = {
  { type = "buyer", name = "Steady Ore", id = 3, bid = 250000, count = 10, subject = "Auction won: Steady Ore" },
  { type = "buyer", name = "Steady Ore", id = 3, bid = 250000, count = 10, subject = "Auction won: Steady Ore" },
  { type = "seller", name = "Raid Flask", bid = 160000, deposit = 500, cut = 8000, subject = "Auction successful: Raid Flask (10)" },
  { name = "Hello", subject = "Hi" },
}
Fire("MAIL_SHOW"); RunTimers()
Fire("MAIL_INBOX_UPDATE"); RunTimers()
Advance(600)
for _, mail in ipairs(Inbox) do mail.daysLeft = 29.5 - 600 / 86400 end -- the mail's time left runs down
Fire("MAIL_INBOX_UPDATE"); RunTimers()
check(#NS.Ledger.Entries() == 3, "three ledger entries, got " .. #NS.Ledger.Entries())
local spent, earned, net = NS.Ledger.Totals()
check(spent == 500000 and earned == 152500 and net == -347500, "totals " .. spent .. " " .. earned)
local holdings = NS.Strategies.Holdings()
check(#holdings == 1 and holdings[1].held == 20 and holdings[1].averageCost == 25000, "holding of 20 at 2g50s")
-- price recovers: the holding becomes a sell signal
Advance(86400)
BrowseRows = nil
local rows = {}
for id = 100, 1700 do rows[#rows + 1] = { itemKey = { itemID = id }, totalQuantity = 20, minPrice = 1000 + id } end
rows[#rows + 1] = { itemKey = { itemID = 3 }, totalQuantity = 80, minPrice = 50000 }
Auctionator.EventBus:Fire("full_incremental_scan_complete", rows); RunTimers()
holdings = NS.Strategies.Holdings()
check(holdings[1].signal:find("^Sell"), "sell signal: " .. holdings[1].signal)
check(NS.Stats.Get(1).now == nil, "sold-out item has no current price")
clickButton("Holdings"); clickButton("Ledger")

-- selling advice and tooltip
AuctionatorSellingFrame:Show()
Auctionator.EventBus:Fire("bag_item_clicked", { itemID = 3, itemLink = "|Hitem:3|h" })
check(ForeverGoldPrinterAdvice:IsShown(), "advice panel shows")
Auctionator.EventBus:Fire("clear_bag_item")
check(not ForeverGoldPrinterAdvice:IsShown(), "advice panel hides")
GameTooltip.link = "|Hitem:3|h"; GameTooltip.lines = {}
GameTooltip.scripts.OnTooltipSetItem(GameTooltip)
check(#GameTooltip.lines == 2, "tooltip lines")

-- commands
SlashCmdList.FOREVERGOLDPRINTER("watch |Hitem:4|h")
check(market.watch[4], "watchlist add")
clickButton("Watchlist")
SlashCmdList.FOREVERGOLDPRINTER("status")
SlashCmdList.FOREVERGOLDPRINTER("ruleset Other")
check(NS.MarketKey() == "1-Other-Alliance" and NS.Market().scans == 22, "renaming the ruleset keeps the recorded data")
check(ForeverGoldPrinterDB.markets["1-Pale-Alliance"] == nil, "old market name is gone")
ForeverGoldPrinterDB.markets["1-Elsewhere-Alliance"] = { history = {}, now = {}, cover = {}, ledger = {}, seenMail = {}, watch = {}, lastScan = 0, scans = 0 }
SlashCmdList.FOREVERGOLDPRINTER("ruleset Elsewhere")
check(NS.Market().scans == 0 and ForeverGoldPrinterDB.markets["1-Other-Alliance"].scans == 22, "a name with its own data is not overwritten")
SlashCmdList.FOREVERGOLDPRINTER("ruleset Other")
SlashCmdList.FOREVERGOLDPRINTER("ruleset Pale")
clickButton("Opportunities")

-- fallback path: no scan-complete message, only a long run of paging calls
Advance(7200)
for _ = 1, 30 do C_AuctionHouse.RequestMoreBrowseResults() end
BrowseRows = rows
RunTimers()
check(NS.Market().scans == 23, "fallback recorded a scan, scans = " .. NS.Market().scans)
-- a normal search must not be recorded
Advance(7200)
for _ = 1, 3 do C_AuctionHouse.RequestMoreBrowseResults() end
RunTimers()
check(NS.Market().scans == 23, "a short search is not a scan")
'''
try:
    lua.execute(SCENARIO)
except Exception as error:  # noqa: BLE001
    print("FAILED:", error)
    for line in list(lua.globals().Chat.values())[-8:]:
        print("  chat:", line)
    sys.exit(1)

errors = list(lua.globals().Errors.values())
if lua.eval("NS.lastError"):
    errors.append(lua.eval("NS.lastError"))
if errors:
    print("FAILED: Lua errors were caught and hidden:")
    for error in errors:
        print("  ", error)
    sys.exit(1)

if "-v" in sys.argv:
    for line in lua.globals().Chat.values():
        print("chat:", line)
    for fs in lua.globals().Texts.values():
        if fs.text and fs.parent.shown:
            print("text:", fs.text)
print("ok: %d files loaded, all checks passed" % len(files))
