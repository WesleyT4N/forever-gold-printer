-- Ledger: what you spent and earned on the auction house.
--
-- The game attaches an invoice to every "auction won" and "auction successful"
-- mail. We read those invoices whenever the mailbox is open; nothing is
-- collected or clicked for you. Purchases and sales made while this addon was
-- not installed, or mail deleted before the mailbox was opened with it, are
-- not in the ledger.

local _, ns = ...

local Ledger = {}
ns.Ledger = Ledger

local MAX_ENTRIES = 3000
local SAME_MAIL_SECONDS = 90

local function parseCount(subject)
  local count = subject and subject:match("%((%d+)%)%s*$")
  return tonumber(count) or 1
end

local function readInbox()
  if not (GetInboxNumItems and GetInboxInvoiceInfo and GetInboxHeaderInfo) then
    return
  end
  local market = ns.Market()
  local now = time()
  -- Forget invoices whose mail has expired.
  local kept = {}
  for _, seen in ipairs(market.seenMail) do
    if seen.expires > now - 86400 then
      kept[#kept + 1] = seen
    end
  end
  market.seenMail = kept

  local matchedThisPass = {}
  local added = 0
  for index = 1, GetInboxNumItems() do
    local invoiceType, itemName, _, bid, _, deposit, consignment = GetInboxInvoiceInfo(index)
    if (invoiceType == "buyer" or invoiceType == "seller") and itemName and bid then
      local _, _, _, subject, _, _, daysLeft = GetInboxHeaderInfo(index)
      local expires = now + (daysLeft or 30) * 86400
      local quantity, itemID
      if invoiceType == "buyer" then
        if GetInboxItem then
          local _, attachedID, _, count = GetInboxItem(index, 1)
          itemID = attachedID
          quantity = count
        end
      end
      quantity = quantity and quantity > 0 and quantity or parseCount(subject)
      local amount
      if invoiceType == "buyer" then
        amount = -bid
      else
        amount = bid + (deposit or 0) - (consignment or 0)
      end
      local key = invoiceType .. "|" .. itemName .. "|" .. tostring(bid) .. "|" .. tostring(quantity)

      -- Several identical mails can exist, so count how many of this exact
      -- invoice are in the inbox now against how many were counted before.
      local group
      for _, seen in ipairs(market.seenMail) do
        if seen.key == key and math.abs(seen.expires - expires) < SAME_MAIL_SECONDS then
          group = seen
          break
        end
      end
      if not group then
        group = { key = key, expires = expires, count = 0 }
        table.insert(market.seenMail, group)
      end
      matchedThisPass[group] = (matchedThisPass[group] or 0) + 1
      if matchedThisPass[group] > group.count then
        group.count = group.count + 1
        table.insert(market.ledger, {
          t = now,
          kind = invoiceType == "buyer" and "buy" or "sell",
          name = itemName,
          id = itemID or ns.Items.FindByName(itemName),
          qty = quantity,
          amount = amount,
        })
        added = added + 1
      end
    end
  end
  while #market.ledger > MAX_ENTRIES do
    table.remove(market.ledger, 1)
  end
  if added > 0 then
    ns.Fire("LEDGER_CHANGED", added)
  end
end

local pending = false
local function scheduleRead()
  if pending then
    return
  end
  pending = true
  C_Timer.After(0.3, function()
    pending = false
    ns.Safely("read mailbox", readInbox)
  end)
end

ns.On("MAIL_SHOW", scheduleRead)
ns.On("MAIL_INBOX_UPDATE", scheduleRead)

-- ---------------------------------------------------------------------------
-- Views
-- ---------------------------------------------------------------------------

function Ledger.Entries()
  return ns.Market().ledger
end

-- Net gold over the last `days` days (nil = everything): spent, earned, net.
function Ledger.Totals(days)
  local since = days and (time() - days * 86400) or 0
  local spent, earned = 0, 0
  for _, entry in ipairs(ns.Market().ledger) do
    if entry.t >= since then
      if entry.kind == "buy" then
        spent = spent - entry.amount
      elseif entry.kind == "sell" then
        earned = earned + entry.amount
      end
    end
  end
  return spent, earned, earned - spent
end

-- Items bought through the auction house and not yet sold there.
function Ledger.Holdings()
  local byName, order = {}, {}
  for _, entry in ipairs(ns.Market().ledger) do
    local holding = byName[entry.name]
    if not holding then
      holding = { name = entry.name, id = entry.id, held = 0, cost = 0 }
      byName[entry.name] = holding
      order[#order + 1] = holding
    end
    holding.id = holding.id or entry.id
    if entry.kind == "buy" then
      holding.held = holding.held + entry.qty
      holding.cost = holding.cost - entry.amount
    elseif entry.kind == "sell" then
      -- Sales of things you farmed or crafted do not count against holdings.
      local removed = math.min(holding.held, entry.qty)
      if removed > 0 then
        holding.cost = holding.cost * (holding.held - removed) / holding.held
        holding.held = holding.held - removed
      end
    elseif entry.kind == "clear" then
      -- The player said these are gone (used, vendored, disenchanted).
      holding.held, holding.cost = 0, 0
    end
  end
  local list = {}
  for _, holding in ipairs(order) do
    if holding.held > 0 then
      holding.id = holding.id or ns.Items.FindByName(holding.name)
      holding.averageCost = holding.cost / holding.held
      list[#list + 1] = holding
    end
  end
  return list
end

function Ledger.ClearHolding(name)
  table.insert(ns.Market().ledger, { t = time(), kind = "clear", name = name, qty = 0, amount = 0 })
  ns.Fire("LEDGER_CHANGED", 0)
end

function Ledger.AverageCost(itemID)
  for _, holding in ipairs(Ledger.Holdings()) do
    if holding.id == itemID then
      return holding.averageCost, holding.held
    end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Watchlist: items you are tracking as longer-term investments.
-- ---------------------------------------------------------------------------

local function watchCommand(add)
  return function(rest)
    local itemID = ns.ItemIDFromLink(rest) or tonumber(rest) or ns.Items.FindByName(rest)
    if not itemID then
      ns.Print("Type /fgp %s and shift-click an item to add its link.", add and "watch" or "unwatch")
      return
    end
    ns.Market().watch[itemID] = add or nil
    ns.Print("%s %s the watchlist.", ns.Items.ColoredName(itemID), add and "added to" or "removed from")
    ns.Fire("WATCH_CHANGED")
  end
end

ns.commands.watch = watchCommand(true)
ns.commands.unwatch = watchCommand(false)

function Ledger.Watchlist()
  local list = {}
  for itemID in pairs(ns.Market().watch) do
    local stats = ns.Stats.Get(itemID)
    list[#list + 1] = { id = itemID, stats = stats, name = ns.Items.Name(itemID) }
  end
  table.sort(list, function(a, b)
    return a.name < b.name
  end)
  return list
end

-- ---------------------------------------------------------------------------
-- Login summary: what is worth doing on this visit.
-- ---------------------------------------------------------------------------

ns.On("PLAYER_LOGIN", function()
  if not ns.Setting("loginSummary") then
    return
  end
  C_Timer.After(8, function()
    ns.Safely("login summary", function()
      local market = ns.Market()
      if (market.scans or 0) == 0 then
        ns.Print("No scan recorded yet. At the auction house, press Full Scan on the Auctionator tab; picks appear when it finishes.")
        return
      end
      local sells = ns.Strategies.SellSignalCount()
      local _, _, week = Ledger.Totals(7)
      ns.Print("Last scan %s. %s. Auction house net over 7 days: %s. Type /fgp for the plan.",
        ns.Ago(market.lastScan),
        sells > 0 and string.format("%d holdings look ready to sell", sells) or "No holdings ready to sell",
        ns.Money(week))
    end)
  end)
end)
