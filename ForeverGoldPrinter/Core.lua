-- Forever Gold Printer: core.
-- Shared namespace, saved data, settings, helpers and the event dispatcher.
--
-- This addon never buys, bids, posts or cancels. It reads prices after
-- Auctionator's scan, works out what looks worth buying or selling, and hands
-- the picks to Auctionator, where every trade is the player's own click.

local ADDON_NAME, ns = ...
ns = ns or {}
ns.name = ADDON_NAME or "ForeverGoldPrinter"
ns.caller = "Gold Printer" -- the name Auctionator sees for our API calls
ns.version = "0.1.0"

local PREFIX = "|cffffd100Gold Printer|r "

-- ---------------------------------------------------------------------------
-- Settings: every player-tunable number lives here, with its default.
-- ---------------------------------------------------------------------------

-- Days of earlier price history a strategy needs before it can fire. Today
-- never counts: today's price is what gets compared against the history.
ns.FLIP_DAYS = 3
ns.CYCLE_DAYS = 7

ns.DEFAULTS = {
  budgetPercent = 25,    -- share of your gold the picks may use in one visit
  perItemPercent = 5,    -- share of your gold any single pick may use
  ahCutPercent = 5,      -- auction house cut taken from a sale
  minProfitSilver = 10,  -- smallest total profit worth showing (flips, disenchant)
  minMarginPercent = 15, -- smallest profit margin worth showing
  flipDiscountPercent = 20, -- how far under the usual price counts as a flip
  sellTargetPercent = 20,   -- gain on a holding that triggers a sell signal
  historyDays = 30,      -- days of daily price history kept in game
  showVendor = true,
  showDisenchant = true,
  showFlips = true,
  showCycles = true,
  disenchantWithoutEnchanting = false,
  tooltips = true,
  loginSummary = true,
}

-- ---------------------------------------------------------------------------
-- Small helpers
-- ---------------------------------------------------------------------------

function ns.Print(fmt, ...)
  local text = select("#", ...) > 0 and string.format(fmt, ...) or tostring(fmt)
  if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
    DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. text)
  else
    print(PREFIX .. text)
  end
end

-- Run something that touches another addon or an API we are not sure of,
-- without letting an error stop the rest of the addon.
function ns.Safely(label, fn, ...)
  local ok, a, b, c = pcall(fn, ...)
  if not ok then
    ns.lastError = label .. ": " .. tostring(a)
    if ns.db and ns.db.debug then
      ns.Print("|cffff6060%s|r", ns.lastError)
    end
    return nil
  end
  return a, b, c
end

function ns.Money(copper)
  if not copper then
    return "-"
  end
  local negative = copper < 0
  copper = math.floor(math.abs(copper) + 0.5)
  local text
  local coinString = GetCoinTextureString or (C_CurrencyInfo and C_CurrencyInfo.GetCoinTextureString)
  if coinString then
    text = coinString(copper)
  else
    local gold = math.floor(copper / 10000)
    local silver = math.floor(copper / 100) % 100
    local rest = copper % 100
    if gold > 0 then
      text = string.format("%dg %ds", gold, silver)
    elseif silver > 0 then
      text = string.format("%ds %dc", silver, rest)
    else
      text = string.format("%dc", rest)
    end
  end
  return negative and ("-" .. text) or text
end

function ns.Ago(timestamp)
  if not timestamp or timestamp == 0 then
    return "never"
  end
  local seconds = time() - timestamp
  if seconds < 90 then
    return "just now"
  elseif seconds < 5400 then
    return string.format("%d min ago", math.floor(seconds / 60 + 0.5))
  elseif seconds < 172800 then
    return string.format("%d hours ago", math.floor(seconds / 3600 + 0.5))
  end
  return string.format("%d days ago", math.floor(seconds / 86400 + 0.5))
end

-- Day number used for the daily history. A day runs from 4 AM to 4 AM local
-- time, so a late-night session stays on one day.
local function localOffset()
  local now = time()
  local ok, offset = pcall(function()
    return time(date("*t", now)) - time(date("!*t", now))
  end)
  return ok and offset or 0
end

function ns.Today(now)
  now = now or time()
  return math.floor((now + localOffset() - 4 * 3600) / 86400)
end

local WEEKDAYS = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }
function ns.WeekdayName(day)
  return WEEKDAYS[((day + 4) % 7) + 1]
end

-- Work through a long list a slice per frame so the game never hitches.
function ns.Batch(list, perFrame, each, done)
  local index = 1
  local function step()
    local last = math.min(index + perFrame - 1, #list)
    for i = index, last do
      each(list[i], i)
    end
    index = last + 1
    if index > #list then
      if done then
        done()
      end
    else
      C_Timer.After(0, step)
    end
  end
  step()
end

function ns.ItemIDFromLink(link)
  if type(link) ~= "string" then
    return nil
  end
  return tonumber(link:match("item:(%d+)"))
end

-- ---------------------------------------------------------------------------
-- Saved data
-- ---------------------------------------------------------------------------

local function playerKey()
  local name = UnitName and UnitName("player") or "Unknown"
  return tostring(name)
end

-- Forever has rulesets instead of realms and no API we have found reports the
-- ruleset, so the label is a per-character setting. The default is the second
-- return of UnitFullName when the client gives one.
local function defaultRuleset()
  local label
  if UnitFullName then
    local _, second = UnitFullName("player")
    label = second
  end
  if not label or label == "" then
    label = GetRealmName and GetRealmName() or ""
  end
  if not label or label == "" then
    label = "Forever"
  end
  return label
end

function ns.Setting(key)
  local value = ns.db and ns.db.settings[key]
  if value == nil then
    return ns.DEFAULTS[key]
  end
  return value
end

function ns.SetSetting(key, value)
  ns.db.settings[key] = value
  ns.Fire("SETTINGS_CHANGED", key)
end

function ns.Char()
  return ns.db.chars[playerKey()]
end

function ns.MarketKey()
  local region = GetCurrentRegion and GetCurrentRegion() or 0
  local faction = UnitFactionGroup and UnitFactionGroup("player") or "Neutral"
  return string.format("%s-%s-%s", tostring(region), tostring(ns.Char().ruleset), tostring(faction))
end

-- Change this character's ruleset label. The label names the auction house
-- this character already uses, so its recorded data moves to the new name
-- unless that name already has data of its own (another character's ruleset).
function ns.SetRuleset(label)
  local char = ns.Char()
  if not label or label == "" or label == char.ruleset then
    return false
  end
  local oldKey = ns.MarketKey()
  char.ruleset = label
  local newKey = ns.MarketKey()
  local moved = false
  if ns.db.markets[oldKey] and not ns.db.markets[newKey] then
    ns.db.markets[newKey] = ns.db.markets[oldKey]
    ns.db.markets[oldKey] = nil
    moved = true
  end
  ns.Fire("MARKET_CHANGED")
  return true, moved
end

-- The market is one auction house: region + ruleset + faction.
function ns.Market()
  local key = ns.MarketKey()
  local market = ns.db.markets[key]
  if not market then
    market = {
      history = {},  -- [itemID] = "day:price:quantity:turnover:scans;..."
      now = {},      -- [itemID] = lowest price in the latest scan
      cover = {},    -- [day] = hours between scans that turnover was measured over
      ledger = {},   -- list of { t, kind, name, id, qty, amount }
      seenMail = {}, -- invoices already counted
      watch = {},    -- [itemID] = true
      lastScan = 0,
      scans = 0,
    }
    ns.db.markets[key] = market
  end
  return market
end

local function initDB()
  ForeverGoldPrinterDB = ForeverGoldPrinterDB or {}
  local db = ForeverGoldPrinterDB
  -- Drop what the probe build left behind.
  db.log, db.snapshots, db.probe, db.reloads = nil, nil, nil, nil
  db.version = 1
  db.settings = db.settings or {}
  db.settings.minProfitGold = nil -- 0.1.0 kept this in gold; it is silver now
  db.chars = db.chars or {}
  db.items = db.items or {}
  db.markets = db.markets or {}
  ns.db = db
  local key = playerKey()
  db.chars[key] = db.chars[key] or {}
  local char = db.chars[key]
  if not char.ruleset or char.ruleset == "" then
    char.ruleset = defaultRuleset()
  end
  -- Drop markets left under a ruleset label no character uses any more.
  local used = {}
  for _, entry in pairs(db.chars) do
    if entry.ruleset then
      used[entry.ruleset] = true
    end
  end
  for marketKey in pairs(db.markets) do
    local ruleset = marketKey:match("^[^-]*%-(.*)%-[^-]*$")
    if ruleset and not used[ruleset] then
      db.markets[marketKey] = nil
    end
  end
end

-- ---------------------------------------------------------------------------
-- Internal messages between our own files
-- ---------------------------------------------------------------------------

local listeners = {}

function ns.On(message, fn)
  listeners[message] = listeners[message] or {}
  table.insert(listeners[message], fn)
end

function ns.Fire(message, ...)
  local list = listeners[message]
  if not list then
    return
  end
  for _, fn in ipairs(list) do
    ns.Safely(message, fn, ...)
  end
end

-- ---------------------------------------------------------------------------
-- Player facts
-- ---------------------------------------------------------------------------

function ns.HasProfession(wanted)
  if not (GetProfessions and GetProfessionInfo) then
    return false
  end
  local slots = { GetProfessions() }
  for index = 1, 6 do
    local slot = slots[index]
    if slot then
      local name = GetProfessionInfo(slot)
      if name == wanted then
        return true
      end
    end
  end
  return false
end

function ns.CanDisenchant()
  return ns.Setting("disenchantWithoutEnchanting") or ns.HasProfession("Enchanting")
end

function ns.Gold()
  return GetMoney and GetMoney() or 0
end

function ns.HasAuctionator()
  return type(Auctionator) == "table" and type(Auctionator.API) == "table" and type(Auctionator.API.v1) == "table"
end

function ns.IsAuctionHouseOpen()
  return AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown() or false
end

-- ---------------------------------------------------------------------------
-- Game events
-- ---------------------------------------------------------------------------

local frame = CreateFrame("Frame")
ns.eventFrame = frame

local GAME_EVENTS = {
  "ADDON_LOADED", "PLAYER_LOGIN", "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED",
  "MAIL_SHOW", "MAIL_INBOX_UPDATE", "MAIL_CLOSED", "GET_ITEM_INFO_RECEIVED",
}
for _, eventName in ipairs(GAME_EVENTS) do
  pcall(frame.RegisterEvent, frame, eventName)
end

local loaded = false

frame:SetScript("OnEvent", function(_, event, arg1, arg2)
  if event == "ADDON_LOADED" then
    if arg1 == ns.name and not loaded then
      loaded = true
      initDB()
      ns.Fire("LOADED")
    end
    return
  end
  if not loaded then
    return
  end
  ns.Fire(event, arg1, arg2)
end)

-- ---------------------------------------------------------------------------
-- Slash command
-- ---------------------------------------------------------------------------

local commands = {}
ns.commands = commands

SLASH_FOREVERGOLDPRINTER1 = "/fgp"
SLASH_FOREVERGOLDPRINTER2 = "/goldprinter"
SlashCmdList = SlashCmdList or {}
SlashCmdList["FOREVERGOLDPRINTER"] = function(message)
  message = message or ""
  local word, rest = message:match("^%s*(%S*)%s*(.-)%s*$")
  word = (word or ""):lower()
  local handler = commands[word]
  if handler then
    ns.Safely("/fgp " .. word, handler, rest or "")
  elseif word == "" then
    ns.Fire("TOGGLE_WINDOW")
  else
    ns.Print("Commands: /fgp (open the window), /fgp watch <item link>, /fgp unwatch <item link>, /fgp ruleset <name>, /fgp status, /fgp debug")
  end
end

commands.status = function()
  local market = ns.Market()
  local items = 0
  for _ in pairs(market.now) do
    items = items + 1
  end
  ns.Print("Version %s. Market: %s. Last scan: %s, %d scans recorded, %d items listed.",
    ns.version, ns.MarketKey(), ns.Ago(market.lastScan), market.scans or 0, items)
  ns.Print("Auctionator: %s. Enchanting: %s.", ns.HasAuctionator() and "found" or "|cffff6060missing|r",
    ns.HasProfession("Enchanting") and "yes" or "no")
  if ns.lastError then
    ns.Print("Last problem: %s", ns.lastError)
  end
end

commands.debug = function()
  ns.db.debug = not ns.db.debug
  ns.Print("Debug messages %s.", ns.db.debug and "on" or "off")
end

commands.ruleset = function(rest)
  if rest == "" then
    ns.Print("Ruleset label for this character: %s. Change it with /fgp ruleset <name>.", ns.Char().ruleset)
    return
  end
  local changed, moved = ns.SetRuleset(rest)
  if not changed then
    ns.Print("Ruleset label is already %s.", ns.Char().ruleset)
  elseif moved then
    ns.Print("Ruleset label set to %s. Your recorded prices and ledger moved with it.", rest)
  else
    ns.Print("Ruleset label set to %s. Price history is kept separately per ruleset and faction.", rest)
  end
end

ns.On("PLAYER_LOGIN", function()
  if not ns.HasAuctionator() then
    ns.Print("|cffff6060Auctionator is not loaded.|r This addon needs it: Auctionator does the scanning, buying and posting.")
  end
end)
