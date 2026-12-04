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

-- Make sure every item in the list is cached. The game loads unknown items in
-- the background, so we ask, wait and ask again a few times.
function Items.Ensure(itemIDs, done)
  local missing = {}
  local pass = 0
  local function sweep(list)
    pass = pass + 1
    missing = {}
    ns.Batch(list, 250, function(itemID)
      if not ns.db.items[itemID] and not Items.Get(itemID) then
        missing[#missing + 1] = itemID
      end
    end, function()
      if #missing == 0 or pass >= 4 then
        done(#missing)
      else
        local again = missing
        C_Timer.After(1.5, function()
          sweep(again)
        end)
      end
    end)
  end
  sweep(itemIDs)
end
