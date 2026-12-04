-- Item facts that never change (name, vendor price, quality, class), cached in
-- saved data so a scan of thousands of items only has to ask the game once.

local _, ns = ...

local Items = {}
ns.Items = Items

local nameIndex -- lowercase name -> itemID, built on demand

local function getItemInfo(itemID)
  if C_Item and C_Item.GetItemInfo then
    return C_Item.GetItemInfo(itemID)
  end
  return GetItemInfo(itemID)
end

-- Stored as "vendor;quality;classID;name".
local function pack(name, quality, vendor, classID)
  return string.format("%d;%d;%d;%s", vendor or 0, quality or 1, classID or -1, name)
end

function Items.Get(itemID)
  local packed = ns.db.items[itemID]
  if not packed then
    local name, _, quality, _, _, _, _, _, _, _, vendor, classID = getItemInfo(itemID)
    if not name then
      return nil
    end
    packed = pack(name, quality, vendor, classID)
    ns.db.items[itemID] = packed
    if nameIndex then
      nameIndex[name:lower()] = itemID
    end
  end
  local vendor, quality, classID, name = packed:match("^(%-?%d+);(%-?%d+);(%-?%d+);(.*)$")
  if not name then
    ns.db.items[itemID] = nil
    return nil
  end
  return { id = itemID, name = name, vendor = tonumber(vendor), quality = tonumber(quality), classID = tonumber(classID) }
end

function Items.Name(itemID)
  local info = Items.Get(itemID)
  return info and info.name or ("item " .. tostring(itemID))
end

function Items.ColoredName(itemID)
  local info = Items.Get(itemID)
  if not info then
    return "item " .. tostring(itemID)
  end
  local color = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[info.quality]
  if color and color.hex then
    return color.hex .. info.name .. "|r"
  end
  return info.name
end

function Items.FindByName(name)
  if not name then
    return nil
  end
  if not nameIndex then
    nameIndex = {}
    for itemID, packed in pairs(ns.db.items) do
      local itemName = packed:match("^%-?%d+;%-?%d+;%-?%d+;(.*)$")
      if itemName then
        nameIndex[itemName:lower()] = itemID
      end
    end
  end
  return nameIndex[name:lower()]
end

-- Make sure every item in the list is cached. The game only knows items it
-- has seen, and loads the rest from the server when asked, a few hundred at a
-- time. This works through the list in the background: it asks, moves on, and
-- comes back to the ones that had not arrived yet.
local PER_TICK = 80
local TICK_SECONDS = 0.2
local MAX_ATTEMPTS = 10

Items.loading = nil -- { total = n, left = n } while a load is running

local generation = 0

function Items.Ensure(itemIDs, done)
  generation = generation + 1
  local mine = generation
  local queue, attempts = {}, {}
  for _, itemID in ipairs(itemIDs) do
    if not ns.db.items[itemID] then
      queue[#queue + 1] = itemID
    end
  end
  local total = #queue
  local gaveUp = 0
  local requestLoad = C_Item and C_Item.RequestLoadItemDataByID
  local head = 1

  local function finish()
    Items.loading = nil
    ns.Fire("ITEMS_PROGRESS")
    done(gaveUp, total)
  end

  local function tick()
    if mine ~= generation then
      return -- a newer scan started its own load
    end
    local handled = 0
    while handled < PER_TICK and head <= #queue do
      local itemID = queue[head]
      head = head + 1
      handled = handled + 1
      if not Items.Get(itemID) then
        attempts[itemID] = (attempts[itemID] or 0) + 1
        if attempts[itemID] >= MAX_ATTEMPTS then
          gaveUp = gaveUp + 1
        else
          if requestLoad then
            pcall(requestLoad, itemID)
          end
          queue[#queue + 1] = itemID -- look again after the rest
        end
      end
    end
    local left = #queue - head + 1
    if left <= 0 then
      finish()
      return
    end
    Items.loading = { total = total, left = left }
    ns.Fire("ITEMS_PROGRESS")
    C_Timer.After(TICK_SECONDS, tick)
  end

  if total == 0 then
    finish()
  else
    Items.loading = { total = total, left = total }
    tick()
  end
end

-- After a reload, finish loading anything the last session did not get to.
ns.On("PLAYER_LOGIN", function()
  C_Timer.After(5, function()
    local missing = {}
    for itemID in pairs(ns.Market().now) do
      if not ns.db.items[itemID] then
        missing[#missing + 1] = itemID
      end
    end
    if #missing > 0 then
      Items.Ensure(missing, function()
        ns.Strategies.Compute()
      end)
    end
  end)
end)
