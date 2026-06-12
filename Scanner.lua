---------------------------------------------------------------------------
-- Scanner.lua  —  AH price scanner for AH Sniper
--
-- Scans the AH using WoW's native "get all" query.
-- Stores prices in AHSniperDB.priceDB[realm] using the m/l/h/a schema:
--   m = last-seen min price   h[day] = daily high   l[day] = daily low
--   a[day] = max quantity seen that day
---------------------------------------------------------------------------

AHSniper.Scanner = {}
local Scanner = AHSniper.Scanner

local SCAN_COOLDOWN  = 900  -- 15 min — WoW server enforces this
local HISTORY_DAYS   = 30  -- days of price history to keep
local HISTORY_WEEKS  = 52  -- weekly averages to retain (1 year)
local HISTORY_MONTHS = 24  -- monthly averages to retain (2 years)

local isScanning       = false
local UpdateScanButton  -- forward declaration; defined in "Scan button" section below

---------------------------------------------------------------------------
-- Day helpers — must match Algorithm.lua's GetScanDay so history aligns
---------------------------------------------------------------------------

local SCAN_DAY_0 = time({year=2020, month=1, day=1, hour=0})  -- matches Auctionator's epoch exactly

local function GetScanDay()
    return math.floor((time() - SCAN_DAY_0) / 86400)
end

local function GetScanWeek()
    return math.floor(GetScanDay() / 7)
end

local function GetScanMonth()
    return math.floor(GetScanDay() / 30)
end

---------------------------------------------------------------------------
-- DB key extraction
--
-- Item link format (Classic Era):
--   item:itemId:enchantId:gem1:gem2:gem3:gem4:suffixId:uniqueId
-- parts[1]=type  parts[2]=itemId  parts[8]=suffixId (negative = "of the X")
--
-- Non-gear / no suffix  → plain item ID string, e.g. "2589"
-- Suffix gear           → "itemId:suffixId",   e.g. "2589:-25"
-- Battle pets           → "p:petId"
---------------------------------------------------------------------------

local function GetDBKey(itemLink)
    if not itemLink then return nil end
    -- Item link format: |cCOLOR|Hitem:12345:0:0:...|h[Name]|h|r
    local _, _, itemString = string.find(itemLink, "^|c%x+:?|H(.+)|h%[.-%]")
    if not itemString and string.find(itemLink, "^item:") then
        itemString = itemLink
    end
    if not itemString then return nil end
    local parts = { strsplit(":", itemString) }
    local linkType = parts[1]
    local itemId   = parts[2]
    if linkType == "item" and itemId and tonumber(itemId) then
        -- parts[8] is suffixId (randomPropertyId); non-zero means "of the Eagle" etc.
        local suffixId = tonumber(parts[8]) or 0
        if suffixId ~= 0 then
            return itemId .. ":" .. suffixId   -- e.g. "2589:-25"
        end
        return itemId                          -- e.g. "2589"
    elseif linkType == "battlepet" and itemId then
        return "p:" .. itemId
    end
    return nil
end

---------------------------------------------------------------------------
-- Price storage
--
--   m          = last-seen min price (updated every scan)
--   h[dayStr]  = highest price seen on that day
--   l[dayStr]  = lowest price seen on that day (only stored when < h, saves space)
--   a[dayStr]  = max quantity seen on that day
---------------------------------------------------------------------------

local function EnsureRealmDB()
    if not AHSniperDB.priceDB then
        AHSniperDB.priceDB = {}
    end
    local realm = AHSniper.realm
    if not realm then return nil end
    if not AHSniperDB.priceDB[realm] then
        AHSniperDB.priceDB[realm] = {}
    end
    return AHSniperDB.priceDB[realm]
end

local function SetPrice(db, dbKey, minPrice, totalQty)
    if not db[dbKey] then
        db[dbKey] = { l = {}, h = {}, a = {}, m = 0 }
    end
    local entry  = db[dbKey]
    local dayStr = tostring(GetScanDay())

    entry.m = minPrice

    local currentH = entry.h[dayStr]
    if currentH == nil or minPrice > currentH then
        entry.h[dayStr] = minPrice
        currentH = minPrice
    end
    -- Only store l when it differs from h (saves space — most days have a single price)
    if minPrice < currentH and (entry.l[dayStr] == nil or minPrice < entry.l[dayStr]) then
        entry.l[dayStr] = minPrice
    end

    if totalQty then
        if not entry.a then entry.a = {} end
        local prev = entry.a[dayStr]
        entry.a[dayStr] = prev and math.max(prev, totalQty) or totalQty
    end

    -- Weekly rollup: recompute this week's average from all daily prices in the week.
    -- w[weekStr] = average of daily low (or high) prices seen this week.
    -- wq[weekStr] = average of daily quantities seen this week.
    local weekStr   = tostring(GetScanWeek())
    local weekStart = GetScanWeek() * 7
    local wPrices, wQtys = {}, {}
    for d = weekStart, weekStart + 6 do
        local ds = tostring(d)
        local p = (entry.l and entry.l[ds]) or (entry.h and entry.h[ds])
        if p then wPrices[#wPrices + 1] = p end
        if entry.a and entry.a[ds] then wQtys[#wQtys + 1] = entry.a[ds] end
    end
    if #wPrices > 0 then
        if not entry.w  then entry.w  = {} end
        if not entry.wq then entry.wq = {} end
        local wTotal = 0
        for _, p in ipairs(wPrices) do wTotal = wTotal + p end
        entry.w[weekStr] = math.floor(wTotal / #wPrices)
        if #wQtys > 0 then
            local wqTotal = 0
            for _, q in ipairs(wQtys) do wqTotal = wqTotal + q end
            entry.wq[weekStr] = math.floor(wqTotal / #wQtys)
        end
    end

    -- Monthly rollup: recompute this month's average from daily prices in the month.
    local monthStr   = tostring(GetScanMonth())
    local monthStart = GetScanMonth() * 30
    local mPrices, mQtys = {}, {}
    for d = monthStart, monthStart + 29 do
        local ds = tostring(d)
        local p = (entry.l and entry.l[ds]) or (entry.h and entry.h[ds])
        if p then mPrices[#mPrices + 1] = p end
        if entry.a and entry.a[ds] then mQtys[#mQtys + 1] = entry.a[ds] end
    end
    if #mPrices > 0 then
        if not entry.mo then entry.mo = {} end
        if not entry.mq then entry.mq = {} end
        local mTotal = 0
        for _, p in ipairs(mPrices) do mTotal = mTotal + p end
        entry.mo[monthStr] = math.floor(mTotal / #mPrices)
        if #mQtys > 0 then
            local mqTotal = 0
            for _, q in ipairs(mQtys) do mqTotal = mqTotal + q end
            entry.mq[monthStr] = math.floor(mqTotal / #mQtys)
        end
    end

    -- Prune daily entries older than HISTORY_DAYS
    local dayCutoff = GetScanDay() - HISTORY_DAYS
    for day in pairs(entry.h) do
        if tonumber(day) <= dayCutoff then entry.h[day] = nil end
    end
    for day in pairs(entry.l) do
        if tonumber(day) <= dayCutoff then entry.l[day] = nil end
    end
    if entry.a then
        for day in pairs(entry.a) do
            if tonumber(day) <= dayCutoff then entry.a[day] = nil end
        end
    end

    -- Prune weekly entries older than HISTORY_WEEKS
    if entry.w then
        local wCutoff = GetScanWeek() - HISTORY_WEEKS
        for w in pairs(entry.w) do if tonumber(w) <= wCutoff then entry.w[w] = nil end end
    end
    if entry.wq then
        local wCutoff = GetScanWeek() - HISTORY_WEEKS
        for w in pairs(entry.wq) do if tonumber(w) <= wCutoff then entry.wq[w] = nil end end
    end

    -- Prune monthly entries older than HISTORY_MONTHS
    if entry.mo then
        local moCutoff = GetScanMonth() - HISTORY_MONTHS
        for m in pairs(entry.mo) do if tonumber(m) <= moCutoff then entry.mo[m] = nil end end
    end
    if entry.mq then
        local moCutoff = GetScanMonth() - HISTORY_MONTHS
        for m in pairs(entry.mq) do if tonumber(m) <= moCutoff then entry.mq[m] = nil end end
    end
end

---------------------------------------------------------------------------
-- Scan processing
---------------------------------------------------------------------------

local function ProcessScanResults(db)
    local numItems = GetNumAuctionItems("list")
    local grouped  = {}   -- dbKey -> { minPrice, totalQty }

    for i = 1, numItems do
        local info   = { GetAuctionItemInfo("list", i) }
        local link   = GetAuctionItemLink("list", i)
        local buyout = info[10]
        local qty    = info[3]

        if buyout and buyout > 0 and qty and qty > 0 and link then
            local perItem = math.ceil(buyout / qty)
            local key = GetDBKey(link)
            if key then
                local g = grouped[key]
                if not g then
                    grouped[key] = { minPrice = perItem, totalQty = qty }
                else
                    if perItem < g.minPrice then g.minPrice = perItem end
                    g.totalQty = g.totalQty + qty
                end
            end
        end
    end

    -- Write to DB
    local uniqueCount = 0
    for key, info in pairs(grouped) do
        SetPrice(db, key, info.minPrice, info.totalQty)
        uniqueCount = uniqueCount + 1
    end

    return numItems, uniqueCount
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------

-- Cooldown is tracked per faction so Horde and Alliance scans don't block each other.
-- (AHSniperDB is a shared SavedVariable; keying by faction keeps the timestamps separate.)
local function GetFactionKey()
    return AHSniper.faction or "Unknown"
end

local function GetLastOwnScan()
    if not AHSniperDB.lastOwnScanByFaction then return nil end
    return AHSniperDB.lastOwnScanByFaction[GetFactionKey()]
end

local function SetLastOwnScan()
    if not AHSniperDB.lastOwnScanByFaction then
        AHSniperDB.lastOwnScanByFaction = {}
    end
    AHSniperDB.lastOwnScanByFaction[GetFactionKey()] = time()
end

function Scanner:CanScan()
    local last = GetLastOwnScan()
    if not last then return true end
    return (time() - last) >= SCAN_COOLDOWN
end

function Scanner:GetCooldownRemaining()
    local last = GetLastOwnScan()
    if not last then return 0 end
    return math.max(0, SCAN_COOLDOWN - (time() - last))
end

-- Trigger a full AH "get all" scan.  Returns true if scan was started.
function Scanner:TriggerScan()
    if isScanning then
        print("|cff00ff00AH Sniper|r: Scan already in progress...")
        return false
    end

    local _, canGetAll = CanSendAuctionQuery()
    if not canGetAll then
        local r = self:GetCooldownRemaining()
        if r > 0 then
            print(string.format("|cff00ff00AH Sniper|r: Scan cooldown — %d:%02d remaining.",
                math.floor(r / 60), r % 60))
        else
            print("|cff00ff00AH Sniper|r: AH not ready. Open the Auction House first.")
        end
        return false
    end

    isScanning = true
    SetLastOwnScan()  -- record NOW, per faction — server cooldown begins at query time
    UpdateScanButton()
    print("|cff00ff00AH Sniper|r: Scanning AH...")
    QueryAuctionItems("", nil, nil, 0, nil, nil, true, false, nil)
    return true
end

---------------------------------------------------------------------------
-- Scan button
--
-- Sits in the AH title bar (TOPRIGHT, clear of the X button and all content).
-- Parented to AuctionFrame so it shows/hides with the AH automatically.
-- Visible on all tabs; the title bar is above every content frame.
-- States: "Scan AH" (ready) | "0:32" countdown (cooldown) | "Scanning..." (busy)
---------------------------------------------------------------------------

local scanBtn = nil  -- Button frame; nil until first AH open

UpdateScanButton = function()
    if not scanBtn then return end
    if isScanning then
        scanBtn:SetText("Scanning...")
        scanBtn:Disable()
        return
    end
    local r = Scanner:GetCooldownRemaining()
    if r > 0 then
        scanBtn:SetText(string.format("%d:%02d", math.floor(r / 60), r % 60))
        scanBtn:Disable()
    else
        scanBtn:SetText("Scan AH")
        scanBtn:Enable()
    end
end

local function EnsureScanButton()
    if not AuctionFrame then return end

    if not scanBtn then
        local btn = CreateFrame("Button", "AHSniperScanButton", AuctionFrame, "UIPanelButtonTemplate")
        btn:SetSize(80, 22)
        -- Title bar: right-center area, clear of the X close button (32px wide at far right)
        btn:SetPoint("TOPRIGHT", AuctionFrame, "TOPRIGHT", -120, -4)

        local tick = 0
        btn:SetScript("OnUpdate", function(self, elapsed)
            tick = tick + elapsed
            if tick >= 1 then
                tick = 0
                UpdateScanButton()
            end
        end)

        btn:SetScript("OnClick", function()
            Scanner:TriggerScan()
        end)

        scanBtn = btn
    end

    UpdateScanButton()
end

local function SetupBrowseHook() end  -- no longer needed; kept for event handler reference

---------------------------------------------------------------------------
-- Event handlers
---------------------------------------------------------------------------

local scanFrame = CreateFrame("Frame")
scanFrame:RegisterEvent("AUCTION_ITEM_LIST_UPDATE")
scanFrame:RegisterEvent("AUCTION_HOUSE_SHOW")
scanFrame:RegisterEvent("AUCTION_HOUSE_CLOSED")

scanFrame:SetScript("OnEvent", function(self, event)
    if event == "AUCTION_ITEM_LIST_UPDATE" then
        -- Only act on updates WE triggered
        if not isScanning then return end
        isScanning = false
        UpdateScanButton()

        local db = EnsureRealmDB()
        if not db then
            print("|cff00ff00AH Sniper|r: Error — realm unknown, cannot store scan data.")
            return
        end

        local listings, unique = ProcessScanResults(db)
        UpdateScanButton()

        print(string.format(
            "|cff00ff00AH Sniper|r: Scan complete — |cffffd700%d|r listings, |cffffd700%d|r unique items.",
            listings, unique))

        -- Kick off deal analysis with fresh data
        if AHSniper.OnScanComplete then
            AHSniper:OnScanComplete()
        end

    elseif event == "AUCTION_HOUSE_SHOW" then
        EnsureScanButton() -- AuctionFrame always exists here; button created on first AH open

    elseif event == "AUCTION_HOUSE_CLOSED" then
        -- Reset scan state in case the AH was closed mid-scan
        if isScanning then
            isScanning = false
            print("|cff00ff00AH Sniper|r: Scan cancelled — AH closed.")
        end
    end
end)
