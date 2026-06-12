AHSniper.UI = {}

---------------------------------------------------------------------------
-- Constants
---------------------------------------------------------------------------

local GOLD_CLR    = "|cffffd700"
local GREEN_CLR   = "|cff3ddc3d"
local RED_CLR     = "|cffdd3d3d"
local GREY_CLR    = "|cffc7c7cf"
local WHITE_CLR   = "|cffffffff"

local QUALITY_RGB = {
    [0] = { 0.62, 0.62, 0.62 }, -- poor
    [1] = { 1.00, 1.00, 1.00 }, -- common
    [2] = { 0.12, 1.00, 0.00 }, -- uncommon
    [3] = { 0.00, 0.44, 0.87 }, -- rare
    [4] = { 0.64, 0.21, 0.93 }, -- epic
    [5] = { 1.00, 0.50, 0.00 }, -- legendary
}

local FRAME_W    = 900
local FRAME_H    = 580
local ROW_H      = 22
local NUM_ROWS   = 18
local POPUP_W    = 380
local POPUP_H    = 420

---------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------

local currentTab       = 1   -- 1=resell, 2=smuggles, 3=vendor, 4=tracker
local smuggleSubTab    = "Alliance" -- "Alliance" or "Horde"
local vendorSubTab     = "limited"  -- "limited" or "regular"
local sortField        = "score"
local sortAscending    = false
local currentData      = {}
local selectedDeal     = nil
local trackerGroups    = {}  -- cache of expanded group states
local searchResults    = {}

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function FormatMoney(copper, colored)
    if not copper or copper == 0 then return "0c" end
    local neg = copper < 0
    copper = math.abs(math.floor(copper))
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    local parts = {}
    if g > 0 then parts[#parts + 1] = GOLD_CLR .. g .. "g|r" end
    if s > 0 then parts[#parts + 1] = "|cffc7c7cf" .. s .. "s|r" end
    if c > 0 and g == 0 then parts[#parts + 1] = "|cffeda55f" .. c .. "c|r" end
    if #parts == 0 then return "0c" end
    local out = table.concat(parts, " ")
    return neg and ("-" .. out) or out
end

local function FormatMoneyPlain(copper)
    if not copper or copper == 0 then return "0c" end
    copper = math.abs(math.floor(copper))
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    local parts = {}
    if g > 0 then parts[#parts + 1] = g .. "g" end
    if s > 0 then parts[#parts + 1] = s .. "s" end
    if c > 0 and g == 0 then parts[#parts + 1] = c .. "c" end
    if #parts == 0 then return "0c" end
    return table.concat(parts, " ")
end

local function FormatPct(v)
    return string.format("%.0f%%", (v or 0) * 100)
end

local function GetItemIDFromKey(dbKey)
    if not dbKey then return nil end
    -- Handles: "2589" (plain), "2589:-25" (suffix gear), "gr:2589:Eagle" (Auctionator legacy)
    return tonumber(dbKey:match("^gr:(%d+)") or dbKey:match("^(%d+)"))
end

local function GetItemName(dbKey)
    local id = GetItemIDFromKey(dbKey)
    if not id then return tostring(dbKey or "?") end
    -- For suffix keys like "2589:-25", construct the item string so GetItemInfo
    -- can return the full name ("Harpy Needler of the Eagle") when the item is cached.
    local suffixId = dbKey:match("^%d+:(%-?%d+)$")
    if suffixId then
        local name = GetItemInfo(string.format("item:%d:0:0:0:0:0:%s:0", id, suffixId))
        if name then return name end
    end
    return GetItemInfo(id) or ("Item #" .. id)
end

local function GetItemQualityRGB(quality)
    return unpack(QUALITY_RGB[quality or 1] or QUALITY_RGB[1])
end

local function TimeAgo(ts)
    if not ts or ts == 0 then return "never" end
    local e = time() - ts
    if e < 60 then return "just now" end
    if e < 3600 then return math.floor(e / 60) .. "m ago" end
    if e < 86400 then return math.floor(e / 3600) .. "h ago" end
    return math.floor(e / 86400) .. "d ago"
end

local function TimeDuration(secs)
    if secs < 3600 then return math.floor(secs / 60) .. "m" end
    local h = math.floor(secs / 3600)
    local m = math.floor((secs % 3600) / 60)
    if m > 0 then return h .. "h " .. m .. "m" end
    return h .. "h"
end

-- Returns deals for the current faction.
-- dealsByFaction[faction] is written by every scan so each side keeps its own list.
-- Falls back to the shared AHSniperDB.deals so old saved-variables still work.
local function GetDeals()
    local faction = AHSniper and AHSniper.faction
    if faction and AHSniperDB and AHSniperDB.dealsByFaction then
        local fd = AHSniperDB.dealsByFaction[faction]
        if fd then return fd end
    end
    return AHSniperDB and AHSniperDB.deals
end

local function GetScanStats(realm)
    if AHSniper and AHSniper.GetPriceDBStats then
        return AHSniper:GetPriceDBStats(realm)
    end
    return nil
end

local function GetNoDealText(label)
    local stats = GetScanStats()
    if stats and stats.total and stats.total > 0 then
        local historyReady = (stats.ready2 or 0) + (stats.ready3 or 0) + (stats.ready5 or 0)
        if historyReady == 0 and (stats.seedMatches or 0) == 0 then
            return string.format(
                "Scan data stored: %d items.\nDeal detection needs prices from at least 2 different days.",
                stats.total
            )
        end
        return string.format(
            "No %s found yet.\nScan data stored: %d items.",
            label or "deals",
            stats.total
        )
    end
    return "No scan data yet.\nOpen the Auction House and click Scan AH."
end

local function GetNoSmuggleText()
    local myStats = GetScanStats(AHSniper and AHSniper.realm)
    local otherStats = GetScanStats(AHSniper and AHSniper.otherRealm)
    if myStats and myStats.total and myStats.total > 0 and
       (not otherStats or not otherStats.total or otherStats.total == 0) then
        return "Current faction scan data stored.\nRun a scan on the other faction for smuggle deals."
    end
    return GetNoDealText("smuggle opportunities")
end

local function GetLatestValue(history)
    if type(history) ~= "table" then return nil end
    local latestDay, latestValue
    for day, value in pairs(history) do
        local n = tonumber(day)
        if n and (not latestDay or n > latestDay) then
            latestDay = n
            latestValue = value
        end
    end
    return latestValue
end

local function CountHistoryDays(item)
    local days = 0
    if type(item) == "table" and item.h then
        for _ in pairs(item.h) do days = days + 1 end
    end
    return days
end

local function BuildLatestScanRows()
    local db = AHSniper and AHSniper.GetLocalPriceDB and AHSniper:GetLocalPriceDB()
    local rows = {}
    if not db then return rows end

    for dbKey, item in pairs(db) do
        if type(item) == "table" and item.m and item.m > 0 then
            local id = GetItemIDFromKey(dbKey)
            local quality
            if id and AHSniperItemDB and AHSniperItemDB[id] then
                quality = AHSniperItemDB[id].q
            elseif id then
                local _, _, q = GetItemInfo(id)
                quality = q
            end

            if quality ~= 0 then
                local dayCount = CountHistoryDays(item)
                rows[#rows + 1] = {
                    dbKey        = tostring(dbKey),
                    currentPrice = item.m,
                    avgPrice     = GetLatestValue(item.w) or item.m,
                    avgWeekly    = GetLatestValue(item.w),
                    avg30        = GetLatestValue(item.mo),
                    quantity     = GetLatestValue(item.a),
                    dealType     = "Latest",
                    riskTier     = 5,
                    riskLabel    = "History",
                    scanCount    = dayCount,
                    isScanOnly   = true,
                }
            end
        end
    end

    table.sort(rows, function(a, b)
        return (a.currentPrice or 0) > (b.currentPrice or 0)
    end)
    return rows
end

-- Risk display — uses riskTier/riskLabel from Algorithm when present,
-- falls back to scanCount for smuggles (which don't get a tier from the flip logic).
local RISK_COLORS = {
    [0] = {0.00, 0.85, 1.00},  -- Established  (bright cyan — 12+ weekly avgs)
    [1] = {0.00, 1.00, 0.50},  -- Confirmed / Monthly Avg
    [2] = {0.20, 0.90, 0.20},  -- Safe Bet
    [3] = {0.65, 0.90, 0.10},  -- Solid
    [4] = {1.00, 0.80, 0.10},  -- Spec
    [5] = {1.00, 0.38, 0.08},  -- Risky
}
local function GetRiskDisplay(deal)
    local tier  = deal.riskTier
    local label = deal.riskLabel
    if tier ~= nil and label then
        local c = RISK_COLORS[tier] or RISK_COLORS[3]
        return label, c[1], c[2], c[3]
    end
    -- Fallback for smuggles: derive tier from days of data (no weekly data available)
    local sc = deal.scanCount or 0
    if sc >= 20 then return "Confirmed", 0.00, 1.00, 0.50
    elseif sc >= 10 then return "Safe Bet", 0.20, 0.90, 0.20
    elseif sc >= 5  then return "Solid",    0.65, 0.90, 0.10
    elseif sc >= 3  then return "Spec",     1.00, 0.80, 0.10
    else                 return "Risky",    1.00, 0.38, 0.08
    end
end

local function GetAccentRGB(profit, scans)
    -- green: profit>=100g AND scans>=20, yellow: one of those, orange: neither
    local bigProfit = profit and profit >= 1000000  -- 100g in copper
    local highConf  = scans and scans >= 20
    if bigProfit and highConf then
        return 0.15, 0.85, 0.25
    elseif bigProfit or highConf then
        return 0.95, 0.82, 0.15
    else
        return 0.95, 0.52, 0.10
    end
end

-- Keep backward-compatible alias
local GetDotRGB = GetAccentRGB

---------------------------------------------------------------------------
-- Weighted sort
---------------------------------------------------------------------------

local function ComputeResellScore(deal, maxProfit, field)
    local profit_norm    = maxProfit > 0 and (deal.profit or 0) / maxProfit or 0
    local discount_pct   = (deal.avgPrice and deal.avgPrice > 0)
                           and (deal.avgPrice - deal.currentPrice) / deal.avgPrice or 0
    local sc             = deal.scanCount or 0
    local confidence_val = sc / (sc + 10)
    local qty            = math.max(deal.quantity or 1, 1)
    local urgency        = 1 / qty

    if field == "score" then
        return profit_norm * discount_pct * confidence_val * urgency
    elseif field == "profit" then
        return profit_norm^1.5 * discount_pct^0.5 * confidence_val^0.5
    elseif field == "discount" then
        return discount_pct^1.5 * profit_norm^0.5 * confidence_val^0.5
    elseif field == "confidence" then
        return confidence_val^1.5 * profit_norm^0.5 * discount_pct^0.5
    elseif field == "qty" then
        return (1 / qty) * profit_norm * discount_pct * confidence_val
    end
    return profit_norm * discount_pct * confidence_val * urgency
end

local function ComputeSmuggleScore(deal, maxProfit, field)
    local profit_norm    = maxProfit > 0 and (deal.profit or 0) / maxProfit or 0
    local buyPrice       = math.max(deal.alliancePrice or 0, 1)
    local sellPrice      = deal.hordePrice or 0
    if deal.buyFaction == "Horde" then
        buyPrice  = math.max(deal.hordePrice or 0, 1)
        sellPrice = deal.alliancePrice or 0
    end
    local margin         = (sellPrice - buyPrice) / buyPrice
    local sc             = deal.scanCount or 0
    local confidence_val = sc / (sc + 10)
    local qty            = math.max(deal.quantity or 1, 1)

    if field == "score" then
        return profit_norm * margin * confidence_val * (1 / qty)
    elseif field == "profit" then
        return profit_norm^1.5 * margin^0.5 * confidence_val^0.5
    elseif field == "confidence" then
        return confidence_val^1.5 * profit_norm^0.5 * margin^0.5
    elseif field == "qty" then
        return (1 / qty) * profit_norm * margin * confidence_val
    end
    return profit_norm * margin * confidence_val * (1 / qty)
end

-- Forward-declared so SortResellData (below) can close over them.
-- Assigned (not re-declared local) at their definition sites further down.
local CalcBudgetScore, ComputeSF

local function SortResellData(data, field)
    if field == "score" then
        -- Unified CalcBudgetScore — the same formula used in budget mode
        table.sort(data, function(a, b)
            local function rank(d)
                local roi = (d.currentPrice and d.currentPrice > 0) and (d.profit / d.currentPrice) or 0
                local sf  = ComputeSF(d.quantity or 1, d.supplyFactor, d.dbKey)
                return CalcBudgetScore(roi, d.profit or 0, d.quantity or 1, d.scanCount or 0, d.riskTier, sf)
            end
            return rank(a) > rank(b)
        end)
        return
    end
    table.sort(data, function(a, b)
        if field == "name" then
            local na = GetItemName(a.dbKey):lower()
            local nb = GetItemName(b.dbKey):lower()
            if sortAscending then return na < nb else return na > nb end
        elseif field == "currentPrice" or field == "buyall" then
            local va, vb = a.currentPrice or 0, b.currentPrice or 0
            if sortAscending then return va < vb else return va > vb end
        elseif field == "avgPrice" or field == "avg" then
            local va, vb = a.avgPrice or 0, b.avgPrice or 0
            if sortAscending then return va < vb else return va > vb end
        elseif field == "avgWeekly" then
            local va, vb = a.avgWeekly or 0, b.avgWeekly or 0
            if sortAscending then return va < vb else return va > vb end
        elseif field == "sweepCost" then
            local va, vb = a.sweepCost or 0, b.sweepCost or 0
            if sortAscending then return va < vb else return va > vb end
        elseif field == "sweepProfit" then
            local va, vb = a.sweepProfit or 0, b.sweepProfit or 0
            if sortAscending then return va < vb else return va > vb end
        elseif field == "avg30" then
            local va, vb = a.avg30 or 0, b.avg30 or 0
            if sortAscending then return va < vb else return va > vb end
        elseif field == "roi" then
            local ra = (a.currentPrice and a.currentPrice > 0) and (a.profit / a.currentPrice) or 0
            local rb = (b.currentPrice and b.currentPrice > 0) and (b.profit / b.currentPrice) or 0
            if sortAscending then return ra < rb else return ra > rb end
        elseif field == "type" then
            local ta = (a.dealType or ""):lower()
            local tb = (b.dealType or ""):lower()
            if sortAscending then return ta < tb else return ta > tb end
        elseif field == "profit" then
            local va, vb = a.profit or 0, b.profit or 0
            if sortAscending then return va < vb else return va > vb end
        elseif field == "qty" then
            local va, vb = a.quantity or 0, b.quantity or 0
            if sortAscending then return va < vb else return va > vb end
        elseif field == "risk" then
            local va, vb = a.riskTier or 3, b.riskTier or 3
            if sortAscending then return va < vb else return va > vb end
        else
            -- Fallback for any unrecognised field: use CalcBudgetScore
            local function rank(d)
                local roi = (d.currentPrice and d.currentPrice > 0) and (d.profit / d.currentPrice) or 0
                local sf  = ComputeSF(d.quantity or 1, d.supplyFactor, d.dbKey)
                return CalcBudgetScore(roi, d.profit or 0, d.quantity or 1, d.scanCount or 0, d.riskTier, sf)
            end
            return rank(a) > rank(b)
        end
    end)
end

local function SortSmuggleData(data, field)
    local maxProfit = 0
    for _, d in ipairs(data) do
        if (d.profit or 0) > maxProfit then maxProfit = d.profit end
    end
    table.sort(data, function(a, b)
        if field == "name" then
            local na = GetItemName(a.dbKey):lower()
            local nb = GetItemName(b.dbKey):lower()
            if sortAscending then return na < nb else return na > nb end
        elseif field == "currentPrice" then
            local va, vb = a.buyCurrentPrice or 0, b.buyCurrentPrice or 0
            if sortAscending then return va < vb else return va > vb end
        elseif field == "avgWeekly" then
            local va, vb = a.avgWeekly or 0, b.avgWeekly or 0
            if sortAscending then return va < vb else return va > vb end
        elseif field == "avg30" then
            local va, vb = a.avg30 or 0, b.avg30 or 0
            if sortAscending then return va < vb else return va > vb end
        elseif field == "roi" then
            local ra = (a.buyCurrentPrice and a.buyCurrentPrice > 0) and (a.profit / a.buyCurrentPrice) or 0
            local rb = (b.buyCurrentPrice and b.buyCurrentPrice > 0) and (b.profit / b.buyCurrentPrice) or 0
            if sortAscending then return ra < rb else return ra > rb end
        else
            local sa = ComputeSmuggleScore(a, maxProfit, field)
            local sb = ComputeSmuggleScore(b, maxProfit, field)
            if sortAscending then return sa < sb else return sa > sb end
        end
    end)
end

---------------------------------------------------------------------------
-- Backdrop helper
---------------------------------------------------------------------------

local BACKDROP_MAIN = {
    bgFile   = "Interface/Tooltips/UI-Tooltip-Background",
    edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
    tile = true, tileSize = 16, edgeSize = 16,
    insets = { left = 4, right = 4, top = 4, bottom = 4 },
}

local function ApplyBackdrop(frame, r, g, b, a, er, eg, eb, ea)
    if frame.SetBackdrop then
        frame:SetBackdrop(BACKDROP_MAIN)
        frame:SetBackdropColor(r, g, b, a or 1.0)
        frame:SetBackdropBorderColor(er or 0.85, eg or 0.72, eb or 0.25, ea or 1)
    end
end

---------------------------------------------------------------------------
-- Main frame
---------------------------------------------------------------------------

local mainFrame = CreateFrame("Frame", "AHSniperFrame", UIParent, "BackdropTemplate")
mainFrame:SetSize(FRAME_W, FRAME_H)
mainFrame:SetPoint("CENTER")
mainFrame:SetMovable(true)
mainFrame:EnableMouse(true)
mainFrame:RegisterForDrag("LeftButton")
mainFrame:SetScript("OnDragStart", mainFrame.StartMoving)
mainFrame:SetScript("OnDragStop",  mainFrame.StopMovingOrSizing)
mainFrame:SetFrameStrata("HIGH")
mainFrame:SetClampedToScreen(true)
mainFrame:Hide()
tinsert(UISpecialFrames, "AHSniperFrame")

ApplyBackdrop(mainFrame, 0.04, 0.04, 0.07, 1.0, 0.90, 0.62, 0.18, 1)
-- Hide the tooltip-style edge; a solid wrapper frame provides the visible border
mainFrame:SetBackdropBorderColor(0, 0, 0, 0)

do  -- setup-only decorative locals; freed after this block (Lua 5.1 local limit)
    -- Gold accent border line under header
    local headerLine = mainFrame:CreateTexture(nil, "ARTWORK")
    headerLine:SetPoint("TOPLEFT",  8, -62)
    headerLine:SetPoint("TOPRIGHT", -8, -62)
    headerLine:SetHeight(1)
    headerLine:SetColorTexture(0.90, 0.62, 0.18, 1.0)

    -- Outer frame: solid 4px orange-gold wrapper frame sitting behind mainFrame.
    -- Parented to UIParent in MEDIUM strata so mainFrame (HIGH) always renders on top,
    -- covering the center and leaving only the 4px edge visible; zero corner gaps.
    local _mBorderFrame = CreateFrame("Frame", "AHSniperBorderFrame", UIParent)
    _mBorderFrame:SetFrameStrata("MEDIUM")
    _mBorderFrame:SetPoint("TOPLEFT",     mainFrame, "TOPLEFT",     -4,  4)
    _mBorderFrame:SetPoint("BOTTOMRIGHT", mainFrame, "BOTTOMRIGHT",  4, -4)
    _mBorderFrame:Hide()
    local _mBorderBG = _mBorderFrame:CreateTexture(nil, "BACKGROUND")
    _mBorderBG:SetAllPoints()
    _mBorderBG:SetColorTexture(0.90, 0.62, 0.18, 1.0)
    mainFrame:HookScript("OnShow", function() _mBorderFrame:Show() end)
    mainFrame:HookScript("OnHide", function() _mBorderFrame:Hide() end)

    -- Title
    local titleText = mainFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    titleText:SetPoint("TOPLEFT", 14, -8)
    titleText:SetText(GOLD_CLR .. "AH Sniper|r")

    local versionText = mainFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    versionText:SetPoint("TOPLEFT", titleText, "BOTTOMLEFT", 0, -1)
    versionText:SetTextColor(0.45, 0.45, 0.50)
    versionText:SetText("v1.0")

    -- Close button
    local closeBtn = CreateFrame("Button", nil, mainFrame, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", -2, -2)
    closeBtn:SetScript("OnClick", function() mainFrame:Hide() end)
end

-- Scan info top right
local scanInfo = mainFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
scanInfo:SetPoint("TOPRIGHT", -30, -14)
scanInfo:SetTextColor(0.65, 0.65, 0.65)

-- Register for item info events to refresh when item data arrives
mainFrame:RegisterEvent("GET_ITEM_INFO_RECEIVED")
mainFrame:SetScript("OnEvent", function(self, event)
    if event == "GET_ITEM_INFO_RECEIVED" and self:IsShown() then
        AHSniper.UI:RefreshCurrentTab()
    end
end)

---------------------------------------------------------------------------
-- Main tab bar (4 tabs)
---------------------------------------------------------------------------

local TAB_LABELS = { "Buy & Resell NOW", "Smuggles", "Vendor Items", "Item Tracker" }
local mainTabBtns = {}

local function SetMainTabActive(idx)
    currentTab = idx
    for i, btn in ipairs(mainTabBtns) do
        if i == idx then
            btn.bg:SetColorTexture(0.75, 0.58, 0.08, 1)
            btn.label:SetTextColor(0.05, 0.05, 0.05)
        else
            btn.bg:SetColorTexture(0.10, 0.10, 0.15, 1)
            btn.label:SetTextColor(0.55, 0.55, 0.55)
        end
    end
    if AHSniper.UI and AHSniper.UI.HideDetailStrip then
        AHSniper.UI:HideDetailStrip()
    end
end

for i = 1, 4 do
    local btn = CreateFrame("Button", nil, mainFrame)
    btn:SetSize(215, 30)
    btn:SetPoint("TOPLEFT", 8 + (i - 1) * 220, -30)

    btn.bg = btn:CreateTexture(nil, "BACKGROUND")
    btn.bg:SetAllPoints()

    btn.label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    btn.label:SetPoint("CENTER")
    btn.label:SetText(TAB_LABELS[i])

    local function OnEnter(self)
        if i ~= currentTab then
            self.bg:SetColorTexture(0.18, 0.18, 0.25, 1)
        end
    end
    local function OnLeave(self)
        if i ~= currentTab then
            self.bg:SetColorTexture(0.10, 0.10, 0.15, 1)
        end
    end

    btn:SetScript("OnEnter", OnEnter)
    btn:SetScript("OnLeave", OnLeave)
    btn:SetScript("OnClick", function()
        SetMainTabActive(i)
        sortField = "score"
        sortAscending = false
        AHSniper.UI:RefreshCurrentTab()
    end)

    mainTabBtns[i] = btn
end

SetMainTabActive(1)

---------------------------------------------------------------------------
-- Content area boundaries
---------------------------------------------------------------------------
local CONTENT_TOP    = -65  -- y offset from mainFrame top
local CONTENT_LEFT   = 8
local CONTENT_RIGHT  = -8
local CONTENT_BOTTOM = 8

do  -- content border lines (setup only)
    -- Content area inner border: left / right / bottom lines
    -- (top of the box is the headerLine at y=-62)
    local _cbL = mainFrame:CreateTexture(nil, "ARTWORK")
    _cbL:SetPoint("TOPLEFT",    mainFrame, "TOPLEFT",    CONTENT_LEFT - 1, CONTENT_TOP)
    _cbL:SetPoint("BOTTOMLEFT", mainFrame, "BOTTOMLEFT", CONTENT_LEFT - 1, CONTENT_BOTTOM)
    _cbL:SetWidth(1)
    _cbL:SetColorTexture(0.90, 0.62, 0.18, 0.55)

    local _cbR = mainFrame:CreateTexture(nil, "ARTWORK")
    _cbR:SetPoint("TOPRIGHT",    mainFrame, "TOPRIGHT",    CONTENT_RIGHT + 1, CONTENT_TOP)
    _cbR:SetPoint("BOTTOMRIGHT", mainFrame, "BOTTOMRIGHT", CONTENT_RIGHT + 1, CONTENT_BOTTOM)
    _cbR:SetWidth(1)
    _cbR:SetColorTexture(0.90, 0.62, 0.18, 0.55)

    local _cbBot = mainFrame:CreateTexture(nil, "ARTWORK")
    _cbBot:SetPoint("BOTTOMLEFT",  mainFrame, "BOTTOMLEFT",  CONTENT_LEFT - 1, CONTENT_BOTTOM)
    _cbBot:SetPoint("BOTTOMRIGHT", mainFrame, "BOTTOMRIGHT", CONTENT_RIGHT + 1, CONTENT_BOTTOM)
    _cbBot:SetHeight(1)
    _cbBot:SetColorTexture(0.90, 0.62, 0.18, 0.55)
end

---------------------------------------------------------------------------
-- ============================================================
-- TAB 1 : Buy & Resell  (normal view + integrated budget mode)
-- ============================================================
---------------------------------------------------------------------------

local tab1Frame = CreateFrame("Frame", nil, mainFrame)
tab1Frame:SetPoint("TOPLEFT",     CONTENT_LEFT,   CONTENT_TOP)
tab1Frame:SetPoint("BOTTOMRIGHT", CONTENT_RIGHT,  CONTENT_BOTTOM)

-- Budget input bar (always visible, 34px at top)
local t1BudgetBar = CreateFrame("Frame", nil, tab1Frame)
t1BudgetBar:SetPoint("TOPLEFT",  0, 0)
t1BudgetBar:SetPoint("TOPRIGHT", 0, 0)
t1BudgetBar:SetHeight(34)

do  -- background texture (setup only)
    local t1BudgetBG = t1BudgetBar:CreateTexture(nil, "BACKGROUND")
    t1BudgetBG:SetAllPoints()
    t1BudgetBG:SetColorTexture(0.08, 0.08, 0.12, 1)
end

local t1BudgetLabel = t1BudgetBar:CreateFontString(nil, "OVERLAY", "GameFontNormal")
t1BudgetLabel:SetPoint("LEFT", 8, 0)
t1BudgetLabel:SetText("Budget:")
t1BudgetLabel:SetTextColor(0.85, 0.72, 0.25)

local budgetBox = CreateFrame("EditBox", "AHSniperBudgetBox", t1BudgetBar, "InputBoxTemplate")
budgetBox:SetSize(120, 22)
budgetBox:SetPoint("LEFT", t1BudgetLabel, "RIGHT", 8, 0)
budgetBox:SetAutoFocus(false)
budgetBox:SetMaxLetters(10)
budgetBox:SetTextColor(1, 1, 1)

local findDealsBtn = CreateFrame("Button", nil, t1BudgetBar, "UIPanelButtonTemplate")
findDealsBtn:SetSize(140, 22)
findDealsBtn:SetPoint("LEFT", budgetBox, "RIGHT", 8, 0)
findDealsBtn:SetText("Find Best Deals")

local clearBudgetBtn = CreateFrame("Button", nil, t1BudgetBar, "UIPanelButtonTemplate")
clearBudgetBtn:SetSize(60, 22)
clearBudgetBtn:SetPoint("LEFT", findDealsBtn, "RIGHT", 6, 0)
clearBudgetBtn:SetText("Clear")

-- Columns — same layout for both normal and budget mode.
-- Col 3 header label changes between "Current Price" (normal) and "Buy All" (budget).
local T1_COLS = {
    { label = "Item Name",     x = 22,  w = 155, j = "LEFT",  sf = "name"        },
    { label = "Type",          x = 180, w = 45,  j = "LEFT",  sf = "type"        },
    { label = "Current Price", x = 228, w = 80,  j = "RIGHT", sf = "buyall"      },
    { label = "Weekly Avg",    x = 311, w = 72,  j = "RIGHT", sf = "avgWeekly"   },
    { label = "Monthly Avg",   x = 386, w = 72,  j = "RIGHT", sf = "avg30"       },
    { label = "Profit",        x = 461, w = 70,  j = "RIGHT", sf = "profit"      },
    { label = "ROI%",          x = 534, w = 38,  j = "RIGHT", sf = "roi"         },
    { label = "Stock",         x = 575, w = 32,  j = "RIGHT", sf = "qty"         },
    { label = "Sweep Cost",    x = 610, w = 80,  j = "RIGHT", sf = "sweepCost"   },
    { label = "Sweep Profit",  x = 693, w = 82,  j = "RIGHT", sf = "sweepProfit" },
    { label = "Risk",          x = 778, w = 100, j = "LEFT",  sf = "risk"        },
}

-- Column header (offset -34 to sit below the budget bar)
local t1Header = CreateFrame("Frame", nil, tab1Frame)
t1Header:SetPoint("TOPLEFT",  0, -34)
t1Header:SetPoint("TOPRIGHT", -20, -34)
t1Header:SetHeight(22)

do  -- header background + dot marker (setup only)
    local t1HeaderBG = t1Header:CreateTexture(nil, "BACKGROUND")
    t1HeaderBG:SetAllPoints()
    t1HeaderBG:SetColorTexture(0.12, 0.12, 0.18, 1)

    local t1DotHdr = t1Header:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    t1DotHdr:SetPoint("LEFT", 8, 0)
    t1DotHdr:SetText(" ")
    t1DotHdr:SetTextColor(0.85, 0.72, 0.25)
end

local t1HeaderBtns = {}
for i, col in ipairs(T1_COLS) do
    local hbtn = CreateFrame("Button", nil, t1Header)
    hbtn:SetPoint("LEFT", col.x, 0)
    hbtn:SetSize(col.w, 22)

    hbtn.label = hbtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    hbtn.label:SetAllPoints()
    hbtn.label:SetJustifyH(col.j)
    hbtn.label:SetTextColor(0.85, 0.72, 0.25)
    hbtn.label:SetText(col.label)

    local hl = hbtn:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(0.5, 0.4, 0.1, 0.2)

    hbtn.sortField = col.sf
    hbtn:SetScript("OnClick", function()
        if sortField == col.sf then
            sortAscending = not sortAscending
        else
            sortField = col.sf
            sortAscending = false
        end
        AHSniper.UI:RefreshCurrentTab()
    end)

    t1HeaderBtns[i] = hbtn
end

local function UpdateT1HeaderSortArrows()
    for i, col in ipairs(T1_COLS) do
        local btn = t1HeaderBtns[i]
        if btn then
            local base = col.label
            if sortField == col.sf then
                btn.label:SetText(base .. (sortAscending and " \226\150\178" or " \226\150\180"))
            else
                btn.label:SetText(base)
            end
        end
    end
end

-- Summary bar (34px at bottom)
local t1SummaryBar = CreateFrame("Frame", nil, tab1Frame)
t1SummaryBar:SetPoint("BOTTOMLEFT",  0, 0)
t1SummaryBar:SetPoint("BOTTOMRIGHT", 0, 0)
t1SummaryBar:SetHeight(34)

do  -- summary bar textures (setup only)
    local t1SummaryBG = t1SummaryBar:CreateTexture(nil, "BACKGROUND")
    t1SummaryBG:SetAllPoints()
    t1SummaryBG:SetColorTexture(0.08, 0.08, 0.12, 1)

    local t1SummaryLine = t1SummaryBar:CreateTexture(nil, "ARTWORK")
    t1SummaryLine:SetPoint("TOPLEFT")
    t1SummaryLine:SetPoint("TOPRIGHT")
    t1SummaryLine:SetHeight(1)
    t1SummaryLine:SetColorTexture(0.90, 0.62, 0.18, 0.6)
end

local t1SummaryText = t1SummaryBar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
t1SummaryText:SetPoint("CENTER")
t1SummaryText:SetTextColor(0.85, 0.85, 0.85)
t1SummaryText:SetText("")

-- Scroll frame + row pool
-- Content sits between budget bar (34) and summary bar (34); header is 22px.
-- Rows start at -56 from tab1Frame top (34 budget + 22 header).
local t1Scroll = CreateFrame("ScrollFrame", "AHSniperT1Scroll", tab1Frame, "FauxScrollFrameTemplate")
t1Scroll:SetPoint("TOPLEFT",     0, -56)
t1Scroll:SetPoint("BOTTOMRIGHT", -20, 34)

do  -- scrollbar track textures (setup only)
    -- Scrollbar track: dark bg strip + gold separator so the thumb is visible
    local _t1SBTrack = tab1Frame:CreateTexture(nil, "BACKGROUND")
    _t1SBTrack:SetPoint("TOPRIGHT",    tab1Frame, "TOPRIGHT",    -2,  -56)
    _t1SBTrack:SetPoint("BOTTOMRIGHT", tab1Frame, "BOTTOMRIGHT", -2,   34)
    _t1SBTrack:SetWidth(17)
    _t1SBTrack:SetColorTexture(0.06, 0.06, 0.10, 0.95)

    local _t1SBSep = tab1Frame:CreateTexture(nil, "BACKGROUND")
    _t1SBSep:SetPoint("TOPRIGHT",    tab1Frame, "TOPRIGHT",    -19, -56)
    _t1SBSep:SetPoint("BOTTOMRIGHT", tab1Frame, "BOTTOMRIGHT", -19,  34)
    _t1SBSep:SetWidth(1)
    _t1SBSep:SetColorTexture(0.90, 0.62, 0.18, 0.35)
end

local T1_MAX_ROWS = 18
local t1Rows = {}
for i = 1, T1_MAX_ROWS do
    local row = CreateFrame("Button", nil, tab1Frame)
    row:SetPoint("TOPLEFT",  0, -56 - (i - 1) * ROW_H)
    row:SetPoint("RIGHT",    tab1Frame, "RIGHT", -20, 0)
    row:SetHeight(ROW_H)

    if i % 2 == 0 then
        row.bg = row:CreateTexture(nil, "BACKGROUND")
        row.bg:SetAllPoints()
        row.bg:SetColorTexture(0.08, 0.08, 0.13, 0.9)
    else
        row.bg = row:CreateTexture(nil, "BACKGROUND")
        row.bg:SetAllPoints()
        row.bg:SetColorTexture(0.05, 0.05, 0.09, 0.9)
    end

    row.hlTex = row:CreateTexture(nil, "HIGHLIGHT")
    row.hlTex:SetAllPoints()
    row.hlTex:SetColorTexture(0.25, 0.22, 0.08, 0.4)

    row.accent = row:CreateTexture(nil, "OVERLAY")
    row.accent:SetWidth(3)
    row.accent:SetHeight(ROW_H)
    row.accent:SetPoint("LEFT", row, "LEFT", 0, 0)
    row.accent:SetColorTexture(0.5, 0.5, 0.5)
    row.dot = row.accent  -- backward compat alias

    row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.name:SetPoint("LEFT", T1_COLS[1].x, 0)
    row.name:SetWidth(T1_COLS[1].w)
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)

    row.colFS = {}
    for ci = 2, #T1_COLS do
        local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        local col = T1_COLS[ci]
        fs:SetPoint("LEFT", col.x, 0)
        fs:SetWidth(col.w)
        fs:SetJustifyH(col.j)
        fs:SetWordWrap(false)
        row.colFS[ci] = fs
    end

    row:SetScript("OnEnter", function(self)
        local id = GetItemIDFromKey(self.dbKey)
        if id then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetHyperlink("item:" .. id)
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    row:SetScript("OnClick", function(self)
        AHSniper.UI:ToggleDetailStrip(self, self.dealData)
    end)

    row:Hide()
    t1Rows[i] = row
end

local t1Empty = tab1Frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
t1Empty:SetPoint("CENTER", 0, 0)
t1Empty:SetTextColor(0.35, 0.35, 0.45)
t1Empty:SetText("No scan data yet.\nOpen the Auction House and click Scan AH.")
t1Empty:Hide()

t1Scroll:SetScript("OnVerticalScroll", function(self, offset)
    FauxScrollFrame_OnVerticalScroll(self, offset, ROW_H, function()
        AHSniper.UI:UpdateResellList()
    end)
end)

-- Budget planner state
local budgetResults  = {}
local t1BudgetMode   = false

-- Weighted ranking formula (4 factors, sums to 1.0)
--   ROI        0.40  capital efficiency, most important
--   Profit     0.20  absolute gold gain from sweep (cap = 50g)
--   Risk+Conf  0.25  price history depth x data reliability combined
--   Supply     0.15  thin supply = good signal, flooding = bad
-- Packed into one table (vs 7 separate locals) to stay under Lua 5.1's 200-local limit.
local BP = {
    RW          = { [0]=1.4, [1]=1.2, [2]=1.0, [3]=0.8, [4]=0.5, [5]=0.25 },
    W_ROI       = 0.40, W_PROFIT = 0.20, W_RISK = 0.25, W_SUPPLY = 0.15,
    NORM_ROI    = 4.0,   -- 400% ROI  -> score 1.0
    NORM_PROFIT = 50e4,  -- 50g sweep -> score 1.0 (copper)
}

local function GetAvgStock(dbKey)
    local realm = AHSniper.realm
    local db = AHSniperDB and AHSniperDB.priceDB and realm and AHSniperDB.priceDB[realm]
    if not db or not db[dbKey] or not db[dbKey].a then return nil end
    local aHistory = db[dbKey].a
    local today = math.floor((time() - 1577836800) / 86400)
    local total, count = 0, 0
    for d = today - 1, today - 7, -1 do
        local v = aHistory[tostring(d)]
        if v then total = total + v; count = count + 1 end
    end
    if count == 0 then return nil end
    return math.floor(total / count)
end

local function QtyPenalty(qty)
    if qty <= 1 then return 1.00
    elseif qty <= 2 then return 0.85
    elseif qty <= 3 then return 0.72
    elseif qty <= 5 then return 0.55
    elseif qty <= 8 then return 0.38
    else                  return 0.22
    end
end

-- QtyPenalty is a gear-only heuristic: skip it for stackables (mats/consumables/recipes).
local function GetItemMaxStack(dbKey)
    local id = tonumber(dbKey)
    if not id then return nil end
    local _, _, _, _, _, _, _, ms = GetItemInfo(id)
    return ms
end

ComputeSF = function(qty, supplyFactor, dbKey)
    local ms = GetItemMaxStack(dbKey)
    if ms and ms > 1 then
        return supplyFactor or 1.0
    else
        return QtyPenalty(qty) * (supplyFactor or 1.0)
    end
end

-- THE unified ranking formula used everywhere (normal view + budget mode).
--   ROI        0.40 — capital efficiency
--   Profit     0.20 — absolute sweep gain (cap 50g)
--   Risk+Conf  0.25 — price history depth × data confidence combined
--   Supply     0.15 — thin supply = good signal
-- Budget mode adds a utilization modifier on top (items must actually spend the budget).
CalcBudgetScore = function(roi, profit, sweepQty, scanCount, riskTier, supplyFactor)
    local roiScore    = math.min(roi / BP.NORM_ROI, 1.0)
    local totalProfit = profit * math.min(sweepQty, 20)
    local profitScore = math.min(totalProfit / BP.NORM_PROFIT, 1.0)
    local rw          = BP.RW[riskTier or 3] or 0.5
    local riskNorm    = (rw - 0.25) / (1.4 - 0.25)
    local confSoft    = math.sqrt(scanCount / (scanCount + 10))
    local riskScore   = riskNorm * confSoft
    local sf          = math.max(supplyFactor or 1.0, 0.75)
    local supplyScore = math.min((sf - 0.75) / (1.4 - 0.75), 1.0)
    return BP.W_ROI    * roiScore
         + BP.W_PROFIT * profitScore
         + BP.W_RISK   * riskScore
         + BP.W_SUPPLY * supplyScore
end

local function FindBestDeals()
    local goldText = budgetBox:GetText()
    local gold = tonumber(goldText)
    if not gold or gold <= 0 then
        t1SummaryText:SetText("|cffdd3d3dEnter a valid gold amount.|r")
        return
    end
    local budget = math.floor(gold * 10000)

    local candidates = {}
    local deals = GetDeals()

    for _, d in ipairs(deals and deals.resell or {}) do
        local cost   = d.currentPrice or 0
        local profit = d.profit or 0
        local qty    = d.quantity or 1
        if cost > 0 and profit > 0 and qty > 0 then
            local roi = profit / cost
            local sf  = ComputeSF(qty, d.supplyFactor, d.dbKey)
            table.insert(candidates, {
                dbKey         = d.dbKey,
                name          = d.name,
                dealType      = d.dealType or "Resell",
                costPerUnit   = cost,
                profitPerUnit = profit,
                maxUnits      = qty,
                riskTier      = d.riskTier or 3,
                riskLabel     = d.riskLabel or "Solid",
                supplyFactor  = sf,
                budgetScore   = CalcBudgetScore(roi, profit, qty, d.scanCount or 0, d.riskTier, d.supplyFactor),
            })
        end
    end

    for _, d in ipairs(deals and deals.vendor or {}) do
        local cost   = d.currentPrice or 0
        local profit = d.profit or 0
        local qty    = d.quantity or 1
        if cost > 0 and profit > 0 and qty > 0 then
            local roi    = profit / cost
            local sf     = ComputeSF(qty, d.supplyFactor, d.dbKey)
            local vLabel = (d.vendorType == 2) and "Vendor Ltd" or "Vendor"
            table.insert(candidates, {
                dbKey         = d.dbKey,
                name          = d.name,
                dealType      = vLabel,
                costPerUnit   = cost,
                profitPerUnit = profit,
                maxUnits      = qty,
                riskTier      = d.riskTier or 3,
                riskLabel     = d.riskLabel or "Solid",
                supplyFactor  = sf,
                budgetScore   = CalcBudgetScore(roi, profit, qty, d.scanCount or 0, d.riskTier, d.supplyFactor),
            })
        end
    end

    -- Deduplicate
    local seen = {}
    for _, c in ipairs(candidates) do
        if not seen[c.dbKey] or c.budgetScore > seen[c.dbKey].budgetScore then
            seen[c.dbKey] = c
        end
    end
    candidates = {}
    for _, c in pairs(seen) do table.insert(candidates, c) end

    -- Filter by budget and build results.
    -- Gear (maxStack==1): quality-aware stock cap + sweep cap.
    --   Epic  (q>=4): skip if stock > 3,  sweep = 1
    --   Rare  (q==3): skip if stock > 5,  sweep = 2
    --   Unc.  (q==2): skip if stock > 10, sweep = 3
    --   Other (q<=1): skip if stock > 15, sweep = 3
    -- Stackable (mats/consumables/recipes): no stock filter, sweep = min(rawQty, 10)
    budgetResults = {}
    for _, c in ipairs(candidates) do
        local itemId = tonumber(c.dbKey)
        local _, _, quality, _, _, _, _, maxStack = itemId and GetItemInfo(itemId) or nil
        local rawQty = c.maxUnits
        local sweepQty, skip

        if maxStack and maxStack > 1 then
            -- Stackable: mats, consumables, recipes — no stock filter.
            -- Budget is the real constraint here; sweep whatever fits.
            -- Cap at 20 normally, but floor-limited by what the budget can actually afford
            -- (the totalCost <= budget check below handles the rest).
            sweepQty = math.min(rawQty, 20)
        else
            -- Non-stackable gear/BoE: quality-aware thresholds
            local q = quality or 2
            if q >= 4 then
                skip     = rawQty > 3
                sweepQty = 1
            elseif q == 3 then
                skip     = rawQty > 5
                sweepQty = math.min(rawQty, 2)
            elseif q == 2 then
                skip     = rawQty > 10
                sweepQty = math.min(rawQty, 3)
            else
                skip     = rawQty > 15
                sweepQty = math.min(rawQty, 3)
            end
        end

        if not skip then
            local totalCost = c.costPerUnit * sweepQty
            if totalCost <= budget then
                local avgStock   = GetAvgStock(c.dbKey)
                local thinMarket = avgStock and (sweepQty < avgStock * 0.7)
                -- Budget utilization: an item must actually USE the budget to rank well.
                -- Items using ≥15% of budget get full utilization score; tiny sweeps are penalized.
                -- e.g. 100g budget: recipe sweep at 4.5g → utilScore=0.30; 20g item → utilScore=1.0
                local targetCost = math.max(budget * 0.15, 1)
                local utilScore  = math.min(totalCost / targetCost, 1.0)
                local finalScore = 0.80 * c.budgetScore + 0.20 * utilScore
                table.insert(budgetResults, {
                    dbKey         = c.dbKey,
                    name          = c.name,
                    dealType      = c.dealType,
                    costPerUnit   = c.costPerUnit,
                    totalCost     = totalCost,
                    sellPrice     = c.costPerUnit + c.profitPerUnit,
                    totalProfit   = c.profitPerUnit * sweepQty,
                    profitPerUnit = c.profitPerUnit,
                    roi           = c.profitPerUnit / c.costPerUnit,
                    budgetScore   = finalScore,
                    riskTier      = c.riskTier,
                    riskLabel     = c.riskLabel,
                    quantity      = sweepQty,
                    stockOnAH     = rawQty,
                    avgStock      = avgStock,
                    thinMarket    = thinMarket,
                })
            end
        end
    end
    -- Sort by budgetScore so QtyPenalty actually determines rank.
    -- (Sorting by totalProfit would let high-qty items float to the top despite the penalty.)
    table.sort(budgetResults, function(a, b) return a.budgetScore > b.budgetScore end)

    t1BudgetMode = true
    T1_COLS[3].label = "Buy All"
    AHSniper.UI:UpdateResellList()
end

function AHSniper.UI:UpdateResellList()
    UpdateT1HeaderSortArrows()

    if t1BudgetMode then
        -- Budget mode: show budget planner results
        local n = #budgetResults
        if n == 0 then
            t1Empty:SetText("No deals fit within your budget.")
            t1Empty:Show()
            for i = 1, T1_MAX_ROWS do if t1Rows[i] then t1Rows[i]:Hide() end end
            FauxScrollFrame_Update(t1Scroll, 0, T1_MAX_ROWS, ROW_H)
            t1SummaryText:SetText("")
            return
        end
        t1Empty:Hide()

        -- Re-sort based on the column the user clicked
        if sortField == "name" then
            table.sort(budgetResults, function(a, b)
                if sortAscending then return a.name < b.name else return a.name > b.name end
            end)
        elseif sortField == "type" then
            table.sort(budgetResults, function(a, b)
                local x, y = a.dealType or "", b.dealType or ""
                if sortAscending then return x < y else return x > y end
            end)
        elseif sortField == "buyall" then
            table.sort(budgetResults, function(a, b)
                if sortAscending then return a.totalCost < b.totalCost else return a.totalCost > b.totalCost end
            end)
        elseif sortField == "avgWeekly" or sortField == "avg" then
            table.sort(budgetResults, function(a, b)
                if sortAscending then return a.sellPrice < b.sellPrice else return a.sellPrice > b.sellPrice end
            end)
        elseif sortField == "profit" then
            table.sort(budgetResults, function(a, b)
                if sortAscending then return a.totalProfit < b.totalProfit else return a.totalProfit > b.totalProfit end
            end)
        elseif sortField == "roi" then
            table.sort(budgetResults, function(a, b)
                if sortAscending then return a.roi < b.roi else return a.roi > b.roi end
            end)
        elseif sortField == "qty" then
            table.sort(budgetResults, function(a, b)
                if sortAscending then return a.quantity < b.quantity else return a.quantity > b.quantity end
            end)
        elseif sortField == "risk" then
            table.sort(budgetResults, function(a, b)
                if sortAscending then return a.riskTier < b.riskTier else return a.riskTier > b.riskTier end
            end)
        else
            -- Default / "score": best deal first
            table.sort(budgetResults, function(a, b) return a.budgetScore > b.budgetScore end)
        end

        FauxScrollFrame_Update(t1Scroll, n, T1_MAX_ROWS, ROW_H)
        local offset = FauxScrollFrame_GetOffset(t1Scroll)

        local totalInvest, totalGain = 0, 0
        for _, r in ipairs(budgetResults) do
            totalInvest = totalInvest + r.totalCost
            totalGain   = totalGain   + r.totalProfit
        end
        t1SummaryText:SetText(string.format(
            "%d sweep%s  |  Max invest: %s  |  Expected gain: |cff3ddc3d+%s|r",
            n, n == 1 and "" or "s",
            FormatMoneyPlain(totalInvest),
            FormatMoneyPlain(totalGain)
        ))

        for i = 1, T1_MAX_ROWS do
            local idx = offset + i
            local row = t1Rows[i]
            if not row then break end
            if idx <= n then
                local d = budgetResults[idx]
                row.dbKey    = d.dbKey
                row.dealData = d
                row:Show()

                local ar, ag, ab
                if d.budgetScore > 0.15 then ar, ag, ab = 0.15, 0.85, 0.25
                elseif d.budgetScore > 0.05 then ar, ag, ab = 0.95, 0.82, 0.15
                else ar, ag, ab = 0.95, 0.52, 0.10 end
                row.accent:SetColorTexture(ar, ag, ab)

                local id = GetItemIDFromKey(d.dbKey)
                if id then
                    local name, _, qual = GetItemInfo(id)
                    if name then
                        row.name:SetText(name)
                        local qc = QUALITY_RGB[qual or 1] or QUALITY_RGB[1]
                        row.name:SetTextColor(qc[1], qc[2], qc[3])
                    else
                        row.name:SetText(d.name or ("Item #" .. id))
                        row.name:SetTextColor(0.7, 0.7, 0.7)
                    end
                else
                    row.name:SetText(d.name or tostring(d.dbKey))
                    row.name:SetTextColor(1, 1, 1)
                end

                row.colFS[2]:SetText(d.dealType or "")
                row.colFS[2]:SetTextColor(0.75, 0.75, 0.75)

                row.colFS[3]:SetText(FormatMoney(d.totalCost))
                row.colFS[3]:SetTextColor(1, 0.82, 0.2)

                row.colFS[4]:SetText(FormatMoney(d.sellPrice))
                row.colFS[4]:SetTextColor(0.8, 0.8, 0.8)

                -- col 5 = 30d avg slot (blank in budget mode — sell price already shown in col 4)
                row.colFS[5]:SetText("")

                row.colFS[6]:SetText("|cff3ddc3d+" .. FormatMoneyPlain(d.totalProfit) .. "|r")

                local roi = d.roi or 0
                local roiColor = (roi >= 0.50 and "|cff3ddc3d") or (roi >= 0.20 and "|cffffd700") or "|cffdd3d3d"
                row.colFS[7]:SetText(roiColor .. string.format("%.0f%%", roi * 100) .. "|r")

                -- Stock column: total on AH, color-coded by supply depth.
                local totalQ = d.stockOnAH or d.quantity or 0
                if totalQ >= 9 then
                    row.colFS[8]:SetText("|cffdd3d3d" .. tostring(totalQ) .. "|r")
                elseif totalQ >= 4 then
                    row.colFS[8]:SetText("|cffffd700" .. tostring(totalQ) .. "|r")
                else
                    row.colFS[8]:SetText("|cff3ddc3d" .. tostring(totalQ) .. "|r")
                end

                row.colFS[9]:SetText("")
                row.colFS[10]:SetText("")

                local rlabel, rr, rg, rb = GetRiskDisplay(d)
                row.colFS[11]:SetText(rlabel)
                row.colFS[11]:SetTextColor(rr, rg, rb)
            else
                row:Hide()
            end
        end
    else
        -- Normal mode: all resell deals sorted by score
        local deals = GetDeals()
        local data = (deals and deals.resell) or {}
        currentData = {}
        local scanOnlyMode = false
        for _, d in ipairs(data) do
            -- Filter grey (quality 0) items. Use live GetItemInfo quality when available
            -- so stale nil-quality entries from earlier scans are also caught.
            local id = GetItemIDFromKey(d.dbKey)
            local liveQual
            if id then
                local _, _, q = GetItemInfo(id)
                liveQual = q
            end
            if (liveQual or d.quality) ~= 0 then
                currentData[#currentData + 1] = d
            end
        end

        if #currentData > 0 then
            SortResellData(currentData, sortField)
        else
            currentData = BuildLatestScanRows()
            scanOnlyMode = #currentData > 0
            if scanOnlyMode and sortField ~= "score" then
                SortResellData(currentData, sortField)
            end
        end

        local n = #currentData
        if n > 0 and scanOnlyMode then
            t1SummaryText:SetText(n .. " scanned item" .. (n == 1 and "" or "s") .. " shown  |  Deal history is still building")
        else
            t1SummaryText:SetText(n > 0 and (n .. " deal" .. (n == 1 and "" or "s") .. " found  |  Enter a budget above to find best sweeps") or "")
        end

        if n == 0 then
            t1Empty:SetText(GetNoDealText("resell deals"))
            t1Empty:Show()
            for i = 1, T1_MAX_ROWS do t1Rows[i]:Hide() end
            FauxScrollFrame_Update(t1Scroll, 0, T1_MAX_ROWS, ROW_H)
            return
        end
        t1Empty:Hide()
        FauxScrollFrame_Update(t1Scroll, n, T1_MAX_ROWS, ROW_H)
        local offset = FauxScrollFrame_GetOffset(t1Scroll)

        for i = 1, T1_MAX_ROWS do
            local idx = offset + i
            local row = t1Rows[i]
            if idx <= n then
                local d = currentData[idx]
                row.dbKey    = d.dbKey
                row.dealData = d

                if d.isScanOnly then
                    row.dot:SetColorTexture(0.45, 0.45, 0.55)
                else
                    local dr, dg, db = GetDotRGB(d.profit, d.scanCount)
                    row.dot:SetColorTexture(dr, dg, db)
                end

                local id = GetItemIDFromKey(d.dbKey)
                if id then
                    local name, _, qual = GetItemInfo(id)
                    if name then
                        row.name:SetText(name)
                        local qc = QUALITY_RGB[qual or 1] or QUALITY_RGB[1]
                        row.name:SetTextColor(qc[1], qc[2], qc[3])
                    else
                        row.name:SetText(d.name or "Loading...")
                        row.name:SetTextColor(0.5, 0.5, 0.5)
                    end
                else
                    row.name:SetText(d.name or tostring(d.dbKey or "?"))
                    row.name:SetTextColor(1, 1, 1)
                end

                row.colFS[2]:SetText(d.dealType or "")
                row.colFS[2]:SetTextColor(0.75, 0.75, 0.75)

                row.colFS[3]:SetText(FormatMoney(d.currentPrice))
                row.colFS[3]:SetTextColor(1, 0.82, 0.2)

                -- Weekly avg (last 7 days of scan data)
                if d.avgWeekly then
                    row.colFS[4]:SetText(FormatMoney(d.avgWeekly))
                    row.colFS[4]:SetTextColor(0.8, 0.8, 0.8)
                else
                    row.colFS[4]:SetText(GREY_CLR .. "—|r")
                end

                -- Monthly avg (last 30 days of scan data)
                if d.avg30 then
                    row.colFS[5]:SetText(FormatMoney(d.avg30))
                    row.colFS[5]:SetTextColor(0.60, 0.60, 0.70)
                else
                    row.colFS[5]:SetText(GREY_CLR .. "—|r")
                end

                if d.isScanOnly then
                    row.colFS[6]:SetText(GREY_CLR .. "—|r")
                    row.colFS[7]:SetText(GREY_CLR .. "—|r")
                else
                    row.colFS[6]:SetText(GREEN_CLR .. "+" .. FormatMoneyPlain(d.profit) .. "|r")

                    local roi = d.currentPrice and d.currentPrice > 0 and (d.profit / d.currentPrice) or 0
                    local roiColor = (roi >= 0.50 and "|cff3ddc3d") or (roi >= 0.20 and "|cffffd700") or "|cffdd3d3d"
                    row.colFS[7]:SetText(roiColor .. string.format("%.0f%%", roi * 100) .. "|r")
                end

                row.colFS[8]:SetText(tostring(d.quantity or "-"))
                row.colFS[8]:SetTextColor(1, 1, 1)

                -- Sweep Cost (total to buy all stock)
                if d.sweepCost and d.sweepCost > 0 then
                    row.colFS[9]:SetText(FormatMoney(d.sweepCost))
                    row.colFS[9]:SetTextColor(1, 0.82, 0.2)
                else
                    row.colFS[9]:SetText(GREY_CLR .. "—|r")
                end

                -- Sweep Profit (total profit from buying and reselling all)
                if d.sweepProfit and d.sweepProfit > 0 then
                    row.colFS[10]:SetText(GREEN_CLR .. "+" .. FormatMoneyPlain(d.sweepProfit) .. "|r")
                else
                    row.colFS[10]:SetText(GREY_CLR .. "—|r")
                end

                if d.isScanOnly then
                    row.colFS[11]:SetText((d.scanCount or 0) .. "d data")
                    row.colFS[11]:SetTextColor(0.55, 0.55, 0.65)
                else
                    local rlabel, rr, rg, rb = GetRiskDisplay(d)
                    row.colFS[11]:SetText(rlabel)
                    row.colFS[11]:SetTextColor(rr, rg, rb)
                end

                row:Show()
            else
                row:Hide()
            end
        end
    end
end

-- Wire up budget controls
findDealsBtn:SetScript("OnClick", FindBestDeals)
budgetBox:SetScript("OnEnterPressed", FindBestDeals)
clearBudgetBtn:SetScript("OnClick", function()
    budgetBox:SetText("")
    budgetResults = {}
    t1BudgetMode      = false
    T1_COLS[3].label  = "Current Price"
    t1SummaryText:SetText("")
    AHSniper.UI:UpdateResellList()
end)

tab1Frame:Hide()

---------------------------------------------------------------------------
-- ============================================================
-- TAB 2: Smuggles
-- ============================================================
---------------------------------------------------------------------------

local tab2Frame = CreateFrame("Frame", nil, mainFrame)
tab2Frame:SetPoint("TOPLEFT",     CONTENT_LEFT,  CONTENT_TOP)
tab2Frame:SetPoint("BOTTOMRIGHT", CONTENT_RIGHT, CONTENT_BOTTOM)

-- Stale warning bar
local staleBar = CreateFrame("Frame", nil, tab2Frame)
staleBar:SetPoint("TOPLEFT",  0, 0)
staleBar:SetPoint("TOPRIGHT", -20, 0)
staleBar:SetHeight(22)

staleBar.bg = staleBar:CreateTexture(nil, "BACKGROUND")
staleBar.bg:SetAllPoints()
staleBar.bg:SetColorTexture(0.08, 0.08, 0.12, 1)

staleBar.label = staleBar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
staleBar.label:SetPoint("CENTER")
staleBar.label:SetTextColor(0.35, 0.85, 0.35)
staleBar.label:SetText("No scan data available")

local function UpdateStaleBar()
    local lsf = AHSniperDB and AHSniperDB.lastScanByFaction
    if not lsf then
        staleBar.label:SetText("No scan data available")
        staleBar.bg:SetColorTexture(0.25, 0.15, 0.05, 1)
        staleBar.label:SetTextColor(0.95, 0.70, 0.20)
        return
    end

    local aTs = lsf["Alliance"] or 0
    local hTs = lsf["Horde"]    or 0
    local now = time()

    local aAge = aTs > 0 and (now - aTs) or nil
    local hAge = hTs > 0 and (now - hTs) or nil

    local aStr = aAge and ("Alliance: " .. TimeDuration(aAge) .. " ago") or "Alliance: never"
    local hStr = hAge and ("Horde: "    .. TimeDuration(hAge) .. " ago") or "Horde: never"

    local stale = false
    if aAge and aAge > 7200 then stale = true end
    if hAge and hAge > 7200 then stale = true end

    if stale then
        staleBar.bg:SetColorTexture(0.25, 0.15, 0.05, 1)
        local warnPart = ""
        if aAge and aAge > 7200 then
            warnPart = " | Alliance data is " .. TimeDuration(aAge) .. " old -- prices may be outdated"
        end
        if hAge and hAge > 7200 then
            warnPart = warnPart .. " | Horde data is " .. TimeDuration(hAge) .. " old -- prices may be outdated"
        end
        staleBar.label:SetText(aStr .. "  |  " .. hStr .. warnPart)
        staleBar.label:SetTextColor(0.95, 0.70, 0.20)
    else
        staleBar.bg:SetColorTexture(0.08, 0.08, 0.12, 1)
        staleBar.label:SetText(aStr .. "  |  " .. hStr)
        staleBar.label:SetTextColor(0.35, 0.85, 0.35)
    end
end

-- Smuggle sub-tabs
local smugSubBtns = {}
local function SetSmugSubTab(faction)
    smuggleSubTab = faction
    for _, btn in ipairs(smugSubBtns) do
        if btn.faction == faction then
            btn.bg:SetColorTexture(0.65, 0.50, 0.08, 1)
            btn.label:SetTextColor(0.05, 0.05, 0.05)
        else
            btn.bg:SetColorTexture(0.12, 0.12, 0.18, 1)
            btn.label:SetTextColor(0.55, 0.55, 0.55)
        end
    end
    AHSniper.UI:UpdateSmuggleList()
end

local smugSubLabels = { "Buy on Alliance", "Buy on Horde" }
local smugSubFactions = { "Alliance", "Horde" }
for i = 1, 2 do
    local btn = CreateFrame("Button", nil, tab2Frame)
    btn:SetSize(160, 22)
    btn:SetPoint("TOPLEFT", (i - 1) * 166, -26)

    btn.bg = btn:CreateTexture(nil, "BACKGROUND")
    btn.bg:SetAllPoints()

    btn.label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    btn.label:SetPoint("CENTER")
    btn.label:SetText(smugSubLabels[i])

    btn.faction = smugSubFactions[i]
    btn:SetScript("OnClick", function() SetSmugSubTab(btn.faction) end)
    btn:SetScript("OnEnter", function(self)
        if self.faction ~= smuggleSubTab then
            self.bg:SetColorTexture(0.18, 0.18, 0.25, 1)
        end
    end)
    btn:SetScript("OnLeave", function(self)
        if self.faction ~= smuggleSubTab then
            self.bg:SetColorTexture(0.12, 0.12, 0.18, 1)
        end
    end)

    smugSubBtns[i] = btn
end
-- SetSmugSubTab called after all functions are defined (see AHSniper.UI:Refresh)

-- Smuggle column definitions
local T2_COLS = {
    { label = "Item Name",     x = 22,  w = 210, j = "LEFT",  sf = "name"         },
    { label = "Current Price", x = 235, w = 100, j = "RIGHT", sf = "currentPrice" },
    { label = "Weekly Avg",    x = 338, w = 95,  j = "RIGHT", sf = "avgWeekly"    },
    { label = "Monthly Avg",   x = 436, w = 90,  j = "RIGHT", sf = "avg30"        },
    { label = "Profit",        x = 529, w = 80,  j = "RIGHT", sf = "profit"       },
    { label = "ROI%",          x = 612, w = 45,  j = "RIGHT", sf = "roi"          },
    { label = "Stock",         x = 660, w = 35,  j = "RIGHT", sf = "qty"          },
    { label = "Risk",          x = 698, w = 137, j = "LEFT",  sf = "risk"         },
}

local t2Header = CreateFrame("Frame", nil, tab2Frame)
t2Header:SetPoint("TOPLEFT",  0, -52)
t2Header:SetPoint("TOPRIGHT", -20, -52)
t2Header:SetHeight(22)

do  -- header background + dot marker (setup only)
    local t2HdrBG = t2Header:CreateTexture(nil, "BACKGROUND")
    t2HdrBG:SetAllPoints()
    t2HdrBG:SetColorTexture(0.12, 0.12, 0.18, 1)

    local t2DotHdr = t2Header:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    t2DotHdr:SetPoint("LEFT", 8, 0)
    t2DotHdr:SetText(" ")
    t2DotHdr:SetTextColor(0.85, 0.72, 0.25)
end

for i, col in ipairs(T2_COLS) do
    local hbtn = CreateFrame("Button", nil, t2Header)
    hbtn:SetPoint("LEFT", col.x, 0)
    hbtn:SetSize(col.w, 22)

    hbtn.label = hbtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    hbtn.label:SetAllPoints()
    hbtn.label:SetJustifyH(col.j)
    hbtn.label:SetTextColor(0.85, 0.72, 0.25)
    hbtn.label:SetText(col.label)

    local hl = hbtn:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(0.5, 0.4, 0.1, 0.2)

    local sf = col.sf
    hbtn:SetScript("OnClick", function()
        if sortField == sf then
            sortAscending = not sortAscending
        else
            sortField = sf
            sortAscending = false
        end
        AHSniper.UI:UpdateSmuggleList()
    end)
end

local t2Scroll = CreateFrame("ScrollFrame", "AHSniperT2Scroll", tab2Frame, "FauxScrollFrameTemplate")
t2Scroll:SetPoint("TOPLEFT",     0, -74)
t2Scroll:SetPoint("BOTTOMRIGHT", -20, 0)

local t2Rows = {}
for i = 1, NUM_ROWS do
    local row = CreateFrame("Button", nil, tab2Frame)
    row:SetPoint("TOPLEFT",  0, -74 - (i - 1) * ROW_H)
    row:SetPoint("RIGHT",    tab2Frame, "RIGHT", -20, 0)
    row:SetHeight(ROW_H)

    if i % 2 == 0 then
        row.bg = row:CreateTexture(nil, "BACKGROUND")
        row.bg:SetAllPoints()
        row.bg:SetColorTexture(0.08, 0.08, 0.13, 0.9)
    else
        row.bg = row:CreateTexture(nil, "BACKGROUND")
        row.bg:SetAllPoints()
        row.bg:SetColorTexture(0.05, 0.05, 0.09, 0.9)
    end

    row.hlTex = row:CreateTexture(nil, "HIGHLIGHT")
    row.hlTex:SetAllPoints()
    row.hlTex:SetColorTexture(0.25, 0.22, 0.08, 0.4)

    row.accent = row:CreateTexture(nil, "OVERLAY")
    row.accent:SetWidth(3)
    row.accent:SetHeight(ROW_H)
    row.accent:SetPoint("LEFT", row, "LEFT", 0, 0)
    row.accent:SetColorTexture(0.5, 0.5, 0.5)

    row.dot = row.accent

    row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.name:SetPoint("LEFT", T2_COLS[1].x, 0)
    row.name:SetWidth(T2_COLS[1].w)
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)

    row.colFS = {}
    for ci = 2, #T2_COLS do
        local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        local col = T2_COLS[ci]
        fs:SetPoint("LEFT", col.x, 0)
        fs:SetWidth(col.w)
        fs:SetJustifyH(col.j)
        fs:SetWordWrap(false)
        row.colFS[ci] = fs
    end

    row:SetScript("OnEnter", function(self)
        local id = GetItemIDFromKey(self.dbKey)
        if id then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetHyperlink("item:" .. id)
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    row:SetScript("OnClick", function(self)
        AHSniper.UI:ToggleDetailStrip(self, self.dealData)
    end)

    row:Hide()
    t2Rows[i] = row
end

local t2Empty = tab2Frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
t2Empty:SetPoint("CENTER", 0, 0)
t2Empty:SetTextColor(0.35, 0.35, 0.45)
t2Empty:SetText("No smuggle opportunities found.\nRun scans on both factions.")
t2Empty:Hide()

t2Scroll:SetScript("OnVerticalScroll", function(self, offset)
    FauxScrollFrame_OnVerticalScroll(self, offset, ROW_H, function()
        AHSniper.UI:UpdateSmuggleList()
    end)
end)

function AHSniper.UI:UpdateSmuggleList()
    local deals = GetDeals()
    local allData = (deals and deals.smuggles) or {}

    -- Filter by buyFaction
    currentData = {}
    for _, d in ipairs(allData) do
        if d.buyFaction == smuggleSubTab then
            currentData[#currentData + 1] = d
        end
    end

    SortSmuggleData(currentData, sortField)

    local n = #currentData
    if n == 0 then
        t2Empty:SetText(GetNoSmuggleText())
        t2Empty:Show()
        for i = 1, NUM_ROWS do t2Rows[i]:Hide() end
        FauxScrollFrame_Update(t2Scroll, 0, NUM_ROWS, ROW_H)
        return
    end
    t2Empty:Hide()
    FauxScrollFrame_Update(t2Scroll, n, NUM_ROWS, ROW_H)
    local offset = FauxScrollFrame_GetOffset(t2Scroll)

    for i = 1, NUM_ROWS do
        local idx  = offset + i
        local row  = t2Rows[i]
        if idx <= n then
            local d = currentData[idx]
            row.dbKey    = d.dbKey
            row.dealData = d

            -- Dot
            local dr, dg, db = GetDotRGB(d.profit, d.scanCount)
            row.dot:SetColorTexture(dr, dg, db)

            -- Name
            local id = GetItemIDFromKey(d.dbKey)
            if id then
                local name, _, qual = GetItemInfo(id)
                if name then
                    row.name:SetText(name)
                    local qc = QUALITY_RGB[qual or 1] or QUALITY_RGB[1]
                    row.name:SetTextColor(qc[1], qc[2], qc[3])
                else
                    row.name:SetText(d.name or "Loading...")
                    row.name:SetTextColor(0.5, 0.5, 0.5)
                end
            else
                row.name:SetText(d.name or tostring(d.dbKey or "?"))
                row.name:SetTextColor(1, 1, 1)
            end

            -- Current Price (buy side)
            row.colFS[2]:SetText(FormatMoney(d.buyCurrentPrice))
            row.colFS[2]:SetTextColor(1, 0.82, 0.2)

            -- Weekly Avg (buy side, last 7 days)
            if d.avgWeekly then
                row.colFS[3]:SetText(FormatMoney(d.avgWeekly))
                row.colFS[3]:SetTextColor(0.8, 0.8, 0.8)
            else
                row.colFS[3]:SetText(GREY_CLR .. "—|r")
            end

            -- Monthly Avg (buy side, last 30 days)
            if d.avg30 then
                row.colFS[4]:SetText(FormatMoney(d.avg30))
                row.colFS[4]:SetTextColor(0.60, 0.60, 0.70)
            else
                row.colFS[4]:SetText(GREY_CLR .. "—|r")
            end

            -- Profit
            row.colFS[5]:SetText(GREEN_CLR .. "+" .. FormatMoneyPlain(d.profit) .. "|r")

            -- ROI%
            local roi = d.buyCurrentPrice and d.buyCurrentPrice > 0 and (d.profit / d.buyCurrentPrice) or 0
            local roiColor = (roi >= 0.50 and "|cff3ddc3d") or (roi >= 0.20 and "|cffffd700") or "|cffdd3d3d"
            row.colFS[6]:SetText(roiColor .. string.format("%.0f%%", roi * 100) .. "|r")

            -- Stock
            row.colFS[7]:SetText(tostring(d.quantity or "-"))
            row.colFS[7]:SetTextColor(1, 1, 1)

            -- Risk
            local rlabel, rr, rg, rb = GetRiskDisplay(d)
            row.colFS[8]:SetText(rlabel)
            row.colFS[8]:SetTextColor(rr, rg, rb)

            row:Show()
        else
            row:Hide()
        end
    end
end

tab2Frame:Hide()

---------------------------------------------------------------------------
-- ============================================================
-- TAB 3: Vendor Items
-- ============================================================
---------------------------------------------------------------------------

local tab3Frame = CreateFrame("Frame", nil, mainFrame)
tab3Frame:SetPoint("TOPLEFT",     CONTENT_LEFT,  CONTENT_TOP)
tab3Frame:SetPoint("BOTTOMRIGHT", CONTENT_RIGHT, CONTENT_BOTTOM)

-- Vendor info bar (item counts)
local vendorInfoBar = CreateFrame("Frame", nil, tab3Frame)
vendorInfoBar:SetPoint("TOPLEFT",  0, 0)
vendorInfoBar:SetPoint("TOPRIGHT", -20, 0)
vendorInfoBar:SetHeight(22)

vendorInfoBar.bg = vendorInfoBar:CreateTexture(nil, "BACKGROUND")
vendorInfoBar.bg:SetAllPoints()
vendorInfoBar.bg:SetColorTexture(0.08, 0.08, 0.12, 1)

vendorInfoBar.label = vendorInfoBar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
vendorInfoBar.label:SetPoint("CENTER")
vendorInfoBar.label:SetTextColor(0.35, 0.85, 0.35)
vendorInfoBar.label:SetText("Limited Supply: 0 items  |  Regular Vendor: 0 items")

local function UpdateVendorInfoBar()
    local deals = GetDeals()
    local allData = (deals and deals.vendor) or {}
    local limitedCount = 0
    local regularCount = 0
    for _, d in ipairs(allData) do
        if d.vendorType == 2 then
            limitedCount = limitedCount + 1
        elseif d.vendorType == 1 then
            regularCount = regularCount + 1
        end
    end
    vendorInfoBar.label:SetText("Limited Supply: " .. limitedCount .. " items  |  Regular Vendor: " .. regularCount .. " items")
end

-- Vendor sub-tabs
local vendorSubBtns = {}
local function SetVendorSubTab(subTab)
    vendorSubTab = subTab
    for _, btn in ipairs(vendorSubBtns) do
        if btn.subTab == subTab then
            btn.bg:SetColorTexture(0.65, 0.50, 0.08, 1)
            btn.label:SetTextColor(0.05, 0.05, 0.05)
        else
            btn.bg:SetColorTexture(0.12, 0.12, 0.18, 1)
            btn.label:SetTextColor(0.55, 0.55, 0.55)
        end
    end
    AHSniper.UI:UpdateVendorList()
end

local vendorSubLabels = { "Limited Supply", "Regular Vendor" }
local vendorSubTabs   = { "limited", "regular" }
for i = 1, 2 do
    local btn = CreateFrame("Button", nil, tab3Frame)
    btn:SetSize(160, 22)
    btn:SetPoint("TOPLEFT", (i - 1) * 166, -26)

    btn.bg = btn:CreateTexture(nil, "BACKGROUND")
    btn.bg:SetAllPoints()

    btn.label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    btn.label:SetPoint("CENTER")
    btn.label:SetText(vendorSubLabels[i])

    btn.subTab = vendorSubTabs[i]
    btn:SetScript("OnClick", function() SetVendorSubTab(btn.subTab) end)
    btn:SetScript("OnEnter", function(self)
        if self.subTab ~= vendorSubTab then
            self.bg:SetColorTexture(0.18, 0.18, 0.25, 1)
        end
    end)
    btn:SetScript("OnLeave", function(self)
        if self.subTab ~= vendorSubTab then
            self.bg:SetColorTexture(0.12, 0.12, 0.18, 1)
        end
    end)

    vendorSubBtns[i] = btn
end

-- Vendor column definitions
local T3_COLS = {
    { label = "Item Name",     x = 22,  w = 220, j = "LEFT",   sf = "name"        },
    { label = "Current Price", x = 245, w = 115, j = "RIGHT",  sf = "currentPrice" },
    { label = "Avg Price",     x = 363, w = 110, j = "RIGHT",  sf = "avgPrice"    },
    { label = "Profit",        x = 476, w = 110, j = "RIGHT",  sf = "profit"      },
    { label = "Qty",           x = 589, w = 35,  j = "CENTER", sf = "qty"         },
    { label = "Risk",          x = 627, w = 155, j = "LEFT",   sf = "risk"        },
}

local t3Header = CreateFrame("Frame", nil, tab3Frame)
t3Header:SetPoint("TOPLEFT",  0, -52)
t3Header:SetPoint("TOPRIGHT", -20, -52)
t3Header:SetHeight(22)

do  -- header background + dot marker (setup only)
    local t3HdrBG = t3Header:CreateTexture(nil, "BACKGROUND")
    t3HdrBG:SetAllPoints()
    t3HdrBG:SetColorTexture(0.12, 0.12, 0.18, 1)

    local t3DotHdr = t3Header:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    t3DotHdr:SetPoint("LEFT", 8, 0)
    t3DotHdr:SetText(" ")
    t3DotHdr:SetTextColor(0.85, 0.72, 0.25)
end

for i, col in ipairs(T3_COLS) do
    local hbtn = CreateFrame("Button", nil, t3Header)
    hbtn:SetPoint("LEFT", col.x, 0)
    hbtn:SetSize(col.w, 22)

    hbtn.label = hbtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    hbtn.label:SetAllPoints()
    hbtn.label:SetJustifyH(col.j)
    hbtn.label:SetTextColor(0.85, 0.72, 0.25)
    hbtn.label:SetText(col.label)

    local hl = hbtn:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(0.5, 0.4, 0.1, 0.2)

    local sf = col.sf
    hbtn:SetScript("OnClick", function()
        if sortField == sf then
            sortAscending = not sortAscending
        else
            sortField = sf
            sortAscending = false
        end
        AHSniper.UI:UpdateVendorList()
    end)
end

local t3Scroll = CreateFrame("ScrollFrame", "AHSniperT3Scroll", tab3Frame, "FauxScrollFrameTemplate")
t3Scroll:SetPoint("TOPLEFT",     0, -74)
t3Scroll:SetPoint("BOTTOMRIGHT", -20, 0)

local t3Rows = {}
for i = 1, NUM_ROWS do
    local row = CreateFrame("Button", nil, tab3Frame)
    row:SetPoint("TOPLEFT",  0, -74 - (i - 1) * ROW_H)
    row:SetPoint("RIGHT",    tab3Frame, "RIGHT", -20, 0)
    row:SetHeight(ROW_H)

    if i % 2 == 0 then
        row.bg = row:CreateTexture(nil, "BACKGROUND")
        row.bg:SetAllPoints()
        row.bg:SetColorTexture(0.08, 0.08, 0.13, 0.9)
    else
        row.bg = row:CreateTexture(nil, "BACKGROUND")
        row.bg:SetAllPoints()
        row.bg:SetColorTexture(0.05, 0.05, 0.09, 0.9)
    end

    row.hlTex = row:CreateTexture(nil, "HIGHLIGHT")
    row.hlTex:SetAllPoints()
    row.hlTex:SetColorTexture(0.25, 0.22, 0.08, 0.4)

    row.accent = row:CreateTexture(nil, "OVERLAY")
    row.accent:SetWidth(3)
    row.accent:SetHeight(ROW_H)
    row.accent:SetPoint("LEFT", row, "LEFT", 0, 0)
    row.accent:SetColorTexture(0.5, 0.5, 0.5)

    row.dot = row.accent

    row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.name:SetPoint("LEFT", T3_COLS[1].x, 0)
    row.name:SetWidth(T3_COLS[1].w)
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)

    row.colFS = {}
    for ci = 2, #T3_COLS do
        local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        local col = T3_COLS[ci]
        fs:SetPoint("LEFT", col.x, 0)
        fs:SetWidth(col.w)
        fs:SetJustifyH(col.j)
        fs:SetWordWrap(false)
        row.colFS[ci] = fs
    end

    row:SetScript("OnEnter", function(self)
        local id = GetItemIDFromKey(self.dbKey)
        if id then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetHyperlink("item:" .. id)
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    row:SetScript("OnClick", function(self)
        AHSniper.UI:ToggleDetailStrip(self, self.dealData)
    end)

    row:Hide()
    t3Rows[i] = row
end

local t3Empty = tab3Frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
t3Empty:SetPoint("CENTER", 0, 0)
t3Empty:SetTextColor(0.35, 0.35, 0.45)
t3Empty:SetText("No scan data yet.\nOpen the Auction House and click Scan AH.")
t3Empty:Hide()

t3Scroll:SetScript("OnVerticalScroll", function(self, offset)
    FauxScrollFrame_OnVerticalScroll(self, offset, ROW_H, function()
        AHSniper.UI:UpdateVendorList()
    end)
end)

function AHSniper.UI:UpdateVendorList()
    UpdateVendorInfoBar()

    local deals = GetDeals()
    local allData = (deals and deals.vendor) or {}

    -- Filter by vendorType: 2=limited, 1=regular
    local filterType = (vendorSubTab == "limited") and 2 or 1
    currentData = {}
    for _, d in ipairs(allData) do
        if d.vendorType == filterType then
            currentData[#currentData + 1] = d
        end
    end

    SortResellData(currentData, sortField)

    local n = #currentData
    if n == 0 then
        t3Empty:SetText(GetNoDealText("vendor deals"))
        t3Empty:Show()
        for i = 1, NUM_ROWS do t3Rows[i]:Hide() end
        FauxScrollFrame_Update(t3Scroll, 0, NUM_ROWS, ROW_H)
        return
    end
    t3Empty:Hide()
    FauxScrollFrame_Update(t3Scroll, n, NUM_ROWS, ROW_H)
    local offset = FauxScrollFrame_GetOffset(t3Scroll)

    for i = 1, NUM_ROWS do
        local idx = offset + i
        local row = t3Rows[i]
        if idx <= n then
            local d = currentData[idx]
            row.dbKey    = d.dbKey
            row.dealData = d

            -- Accent color: green if limited(vendorType==2) AND profit>=100g
            --               yellow if limited OR profit>=100g
            --               orange: neither
            local isLimited  = (d.vendorType == 2)
            local bigProfit  = (d.profit or 0) >= 1000000
            local dr, dg, db
            if isLimited and bigProfit then
                dr, dg, db = 0.15, 0.85, 0.25
            elseif isLimited or bigProfit then
                dr, dg, db = 0.95, 0.82, 0.15
            else
                dr, dg, db = 0.95, 0.52, 0.10
            end
            row.dot:SetColorTexture(dr, dg, db)

            -- Item name + quality color
            local id = GetItemIDFromKey(d.dbKey)
            if id then
                local name, _, qual = GetItemInfo(id)
                if name then
                    row.name:SetText(name)
                    local qc = QUALITY_RGB[qual or 1] or QUALITY_RGB[1]
                    row.name:SetTextColor(qc[1], qc[2], qc[3])
                else
                    row.name:SetText(d.name or "Loading...")
                    row.name:SetTextColor(0.5, 0.5, 0.5)
                end
            else
                row.name:SetText(d.name or tostring(d.dbKey or "?"))
                row.name:SetTextColor(1, 1, 1)
            end

            -- Current Price
            row.colFS[2]:SetText(FormatMoney(d.currentPrice))
            row.colFS[2]:SetTextColor(1, 1, 1)

            -- Avg Price
            row.colFS[3]:SetText(FormatMoney(d.avgPrice))
            row.colFS[3]:SetTextColor(0.8, 0.8, 0.8)

            -- Profit
            row.colFS[4]:SetText(GREEN_CLR .. "+" .. FormatMoneyPlain(d.profit) .. "|r")
            row.colFS[4]:SetTextColor(0.24, 0.86, 0.24)

            -- Qty
            row.colFS[5]:SetText(tostring(d.qty or d.quantity or "-"))
            row.colFS[5]:SetTextColor(1, 1, 1)

            -- Risk
            local rlabel, rr, rg, rb = GetRiskDisplay(d)
            row.colFS[6]:SetText(rlabel)
            row.colFS[6]:SetTextColor(rr, rg, rb)

            row:Show()
        else
            row:Hide()
        end
    end
end

tab3Frame:Hide()

---------------------------------------------------------------------------
-- ============================================================
-- TAB 4: Item Tracker
-- ============================================================
---------------------------------------------------------------------------

local tab4Frame = CreateFrame("Frame", nil, mainFrame)
tab4Frame:SetPoint("TOPLEFT",     CONTENT_LEFT,  CONTENT_TOP)
tab4Frame:SetPoint("BOTTOMRIGHT", CONTENT_RIGHT, CONTENT_BOTTOM)

-- Search bar
local searchBox = CreateFrame("EditBox", "AHSniperSearchBox", tab4Frame, "InputBoxTemplate")
searchBox:SetSize(340, 22)
searchBox:SetPoint("TOPLEFT", 4, -4)
searchBox:SetAutoFocus(false)
searchBox:SetMaxLetters(64)

local function ClearSearchHint()
    if searchBox:GetText() == "Search item name..." then
        searchBox:SetText("")
        searchBox:SetTextColor(1, 1, 1)
    end
end
local function RestoreSearchHint()
    if searchBox:GetText() == "" then
        searchBox:SetText("Search item name...")
        searchBox:SetTextColor(0.5, 0.5, 0.5)
    end
end
searchBox:SetText("Search item name...")
searchBox:SetTextColor(0.5, 0.5, 0.5)
searchBox:SetScript("OnEditFocusGained", ClearSearchHint)
searchBox:SetScript("OnEditFocusLost",   RestoreSearchHint)

local searchBtn = CreateFrame("Button", nil, tab4Frame, "UIPanelButtonTemplate")
searchBtn:SetSize(80, 22)
searchBtn:SetPoint("LEFT", searchBox, "RIGHT", 6, 0)
searchBtn:SetText("Search")

-- Search results area
local searchResultsFrame = CreateFrame("Frame", nil, tab4Frame)
searchResultsFrame:SetPoint("TOPLEFT",  0, -30)
searchResultsFrame:SetPoint("TOPRIGHT", 0, -30)
searchResultsFrame:SetHeight(5 * 20)

local searchResultRows = {}
for i = 1, 5 do
    local r = CreateFrame("Frame", nil, searchResultsFrame)
    r:SetPoint("TOPLEFT",  4, -(i - 1) * 20)
    r:SetPoint("TOPRIGHT", -4, -(i - 1) * 20)
    r:SetHeight(20)

    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.bg:SetColorTexture(0.1, 0.1, 0.15, (i % 2 == 0) and 1 or 0.6)

    r.label = r:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    r.label:SetPoint("LEFT", 4, 0)
    r.label:SetWidth(260)
    r.label:SetJustifyH("LEFT")

    r.addBtn = CreateFrame("Button", nil, r, "UIPanelButtonTemplate")
    r.addBtn:SetSize(110, 18)
    r.addBtn:SetPoint("RIGHT", -4, 0)
    r.addBtn:SetText("+ Add to Watchlist")
    r.addBtn:SetNormalFontObject("GameFontNormalSmall")

    r.groupDrop = CreateFrame("Frame", nil, r, "UIDropDownMenuTemplate")
    r.groupDrop:SetPoint("RIGHT", r.addBtn, "LEFT", 4, 0)
    r.groupDrop:SetWidth(120)

    r:Hide()
    searchResultRows[i] = r
end

-- Divider between search and watchlist
local searchDivider = tab4Frame:CreateTexture(nil, "ARTWORK")
searchDivider:SetPoint("TOPLEFT",  0, -132)
searchDivider:SetPoint("TOPRIGHT", 0, -132)
searchDivider:SetHeight(1)
searchDivider:SetColorTexture(0.85, 0.72, 0.25, 0.4)

-- Watchlist scroll area
local watchScroll = CreateFrame("ScrollFrame", "AHSniperWatchScroll", tab4Frame, "FauxScrollFrameTemplate")
watchScroll:SetPoint("TOPLEFT",     0,   -136)
watchScroll:SetPoint("BOTTOMRIGHT", -20, 24)

local watchContent = CreateFrame("Frame", nil, tab4Frame)
watchContent:SetPoint("TOPLEFT",  0,   -136)
watchContent:SetPoint("TOPRIGHT", -20, -136)
watchContent:SetHeight(1)

-- New Group button
local newGroupBtn = CreateFrame("Button", nil, tab4Frame, "UIPanelButtonTemplate")
newGroupBtn:SetSize(120, 22)
newGroupBtn:SetPoint("BOTTOMLEFT", 4, 4)
newGroupBtn:SetText("+ New Group")

-- Track which groups are expanded
local groupExpanded = {}
local itemExpanded  = {}

local function GetWatchlistData()
    if AHSniperDB and AHSniperDB.watchlist and AHSniperDB.watchlist.groups then
        return AHSniperDB.watchlist.groups
    end
    return {}
end

local watchRows = {}  -- reusable frame pool for watchlist rows

local function GetOrCreateWatchRow(idx)
    if not watchRows[idx] then
        local r = CreateFrame("Frame", nil, tab4Frame)
        r:SetPoint("TOPLEFT",  0, 0)
        r:SetPoint("TOPRIGHT", -20, 0)
        watchRows[idx] = r
    end
    return watchRows[idx]
end

local function HideAllWatchRows(fromIdx)
    for i = fromIdx, #watchRows do
        watchRows[i]:Hide()
    end
end

local function GetPositionBuyLabel(pos)
    -- pos: 0-1, where 0=min, 1=max of range
    if pos <= 0.25 then
        return "Buy now", 0, 1, 0
    elseif pos <= 0.5 then
        return "Consider buying", 1, 1, 0
    elseif pos <= 0.75 then
        return "Hold", 1, 0.5, 0
    else
        return "Overpriced", 1, 0.2, 0.2
    end
end

local function GetVolatilityLabel(vol)
    if not vol or vol < 0.1 then
        return "Stable", 0, 1, 0
    elseif vol < 0.25 then
        return "Moderate", 1, 1, 0
    else
        return "Volatile", 1, 0.2, 0.2
    end
end

function AHSniper.UI:RebuildWatchlist()
    local groups  = GetWatchlistData()
    local rowIdx  = 0
    local yOff    = 0
    local ROWY       = 22
    local ITEMROWY   = 22
    local EXPANDROWY = 18

    -- Column X positions for item rows (relative to iRow left edge)
    local COL_ARROW  = 4
    local COL_NAME   = 18   -- width 185, ends ~203
    local COL_SIGNAL = 210  -- width 280 (7 prices), ends ~490
    local COL_AVG    = 495  -- width 100, ends ~595
    local COL_CUR    = 600  -- width 115 (buy signal), ends ~715
    local COL_RISK   = 720  -- width 120

    for gi, group in ipairs(groups) do
        -- ── Group header row ──────────────────────────────────────────
        rowIdx = rowIdx + 1
        local gRow = GetOrCreateWatchRow(rowIdx)
        gRow:SetHeight(ROWY)
        gRow:ClearAllPoints()
        gRow:SetPoint("TOPLEFT",  watchContent, "TOPLEFT",  0, -yOff)
        gRow:SetPoint("TOPRIGHT", watchContent, "TOPRIGHT", 0, -yOff)

        for _, c in ipairs({ gRow:GetChildren() }) do c:Hide() end
        for _, c in ipairs({ gRow:GetRegions() }) do c:Hide() end

        local gbg = gRow:CreateTexture(nil, "BACKGROUND")
        gbg:SetAllPoints()
        gbg:SetColorTexture(0.18, 0.18, 0.28, 1)

        local gAccent = gRow:CreateTexture(nil, "BACKGROUND")
        gAccent:SetWidth(3); gAccent:SetHeight(ROWY)
        gAccent:SetPoint("LEFT", gRow, "LEFT", 0, 0)
        gAccent:SetColorTexture(0.85, 0.72, 0.25, 1)

        local gToggle = gRow:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        gToggle:SetPoint("LEFT", 8, 0)
        gToggle:SetText(groupExpanded[gi] and "▾" or "▸")
        gToggle:SetTextColor(0.85, 0.72, 0.25)

        local gLabel = gRow:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        gLabel:SetPoint("LEFT", 24, 0)
        gLabel:SetText(group.name .. "  |cff666688(" .. #group.items .. ")|r")
        gLabel:SetTextColor(0.92, 0.88, 0.55)

        -- Column headers only when expanded
        if groupExpanded[gi] and #group.items > 0 then
            local HDR_COLOR = "|cff555566"
            local function MakeHdr(x, label)
                local f = gRow:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
                f:SetPoint("LEFT", x, 0)
                f:SetText(HDR_COLOR .. label .. "|r")
                f:SetJustifyH("LEFT")
            end
            MakeHdr(COL_SIGNAL + 16, "Price History")
            MakeHdr(COL_AVG,         "Avg 7d")
            MakeHdr(COL_CUR,         "Signal")
            MakeHdr(COL_RISK,        "Risk")
        end

        gRow:EnableMouse(true)
        gRow:SetScript("OnMouseUp", function()
            groupExpanded[gi] = not groupExpanded[gi]
            AHSniper.UI:RebuildWatchlist()
        end)
        gRow:Show()
        yOff = yOff + ROWY

        if groupExpanded[gi] then
        -- ── Items ─────────────────────────────────────────────────────
        for ii, item in ipairs(group.items) do
            local eKey = gi .. "_" .. ii

            -- Get live price analysis from Algorithm
            local an = AHSniper.Algorithm and
                       AHSniper.Algorithm:AnalyzeTrackedItem(item.dbKey or tostring(item.itemId))

            -- ── Item row ──────────────────────────────────────────────
            rowIdx = rowIdx + 1
            local iRow = GetOrCreateWatchRow(rowIdx)
            iRow:SetHeight(ITEMROWY)
            iRow:ClearAllPoints()
            iRow:SetPoint("TOPLEFT",  watchContent, "TOPLEFT",  16, -yOff)
            iRow:SetPoint("TOPRIGHT", watchContent, "TOPRIGHT",  0, -yOff)

            for _, c in ipairs({ iRow:GetChildren() }) do c:Hide() end
            for _, c in ipairs({ iRow:GetRegions() }) do c:Hide() end

            local ibgColor = (ii % 2 == 0) and {0.07, 0.07, 0.11} or {0.05, 0.05, 0.08}
            local ibg = iRow:CreateTexture(nil, "BACKGROUND")
            ibg:SetAllPoints()
            ibg:SetColorTexture(ibgColor[1], ibgColor[2], ibgColor[3], 1)

            -- Arrow toggle (visual indicator that row is clickable for detail strip)
            local arrowFS = iRow:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            arrowFS:SetPoint("LEFT", COL_ARROW, 0)
            arrowFS:SetText("▸")
            arrowFS:SetTextColor(0.50, 0.50, 0.55)

            -- Item name (quality-colored)
            local nameFS = iRow:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            nameFS:SetPoint("LEFT", COL_NAME, 0)
            nameFS:SetWidth(185)
            nameFS:SetJustifyH("LEFT")
            if item.itemId then
                local name, _, qual = GetItemInfo(item.itemId)
                if name then
                    nameFS:SetText(name)
                    local qc = QUALITY_RGB[qual or 1] or QUALITY_RGB[1]
                    nameFS:SetTextColor(qc[1], qc[2], qc[3])
                else
                    nameFS:SetText(item.name or ("Item #" .. item.itemId))
                    nameFS:SetTextColor(0.6, 0.6, 0.6)
                end
            else
                nameFS:SetText(item.name or "Unknown")
                nameFS:SetTextColor(1, 1, 1)
            end

            -- Last 7 daily prices (compact, oldest → newest)
            local pricesFS = iRow:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            pricesFS:SetPoint("LEFT", COL_SIGNAL, 0)
            pricesFS:SetWidth(280)
            pricesFS:SetJustifyH("LEFT")
            pricesFS:SetWordWrap(false)
            if an and an.rawPrices and #an.rawPrices > 0 then
                local prices = an.rawPrices
                local startIdx = math.max(1, #prices - 6)
                local parts = {}
                for pi = startIdx, #prices do
                    parts[#parts + 1] = GREY_CLR .. FormatMoneyPlain(prices[pi]) .. "|r"
                end
                pricesFS:SetText(table.concat(parts, GREY_CLR .. ", |r"))
            elseif an then
                pricesFS:SetText(GREY_CLR .. "No price history|r")
            else
                pricesFS:SetText(GREY_CLR .. "No data|r")
            end

            -- Overall avg (30d avg, or best available)
            local ovgFS = iRow:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            ovgFS:SetPoint("LEFT", COL_AVG, 0)
            ovgFS:SetWidth(100)
            ovgFS:SetJustifyH("LEFT")
            if an then
                local overallAvg = an.avg30 or an.avg14 or an.avg7
                if overallAvg then
                    ovgFS:SetText("|cff888888avg|r " .. FormatMoney(overallAvg))
                    ovgFS:SetTextColor(1, 1, 1)
                end
            end

            -- Buy signal
            local sigFS = iRow:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            sigFS:SetPoint("LEFT", COL_CUR, 0)
            sigFS:SetWidth(115)
            sigFS:SetJustifyH("LEFT")
            if an then
                sigFS:SetText(an.buySignal)
                sigFS:SetTextColor(an.buyR, an.buyG, an.buyB)
            else
                sigFS:SetText("No data")
                sigFS:SetTextColor(0.35, 0.35, 0.35)
            end

            -- Risk
            local riskFS = iRow:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            riskFS:SetPoint("LEFT", COL_RISK, 0)
            riskFS:SetWidth(120)
            riskFS:SetJustifyH("LEFT")
            if an and an.riskLabel then
                local rlabel, rr, rg, rb = GetRiskDisplay(an)
                riskFS:SetText(rlabel)
                riskFS:SetTextColor(rr, rg, rb)
            else
                riskFS:SetText("No data")
                riskFS:SetTextColor(0.35, 0.35, 0.35)
            end

            -- ✕ Remove button (always visible, far right)
            local removeBtn = CreateFrame("Button", nil, iRow)
            removeBtn:SetSize(20, ITEMROWY)
            removeBtn:SetPoint("RIGHT", iRow, "RIGHT", -4, 0)
            local removeTex = removeBtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            removeTex:SetAllPoints()
            removeTex:SetText("✕")
            removeTex:SetTextColor(0.55, 0.20, 0.20)
            removeBtn:SetScript("OnEnter", function()
                removeTex:SetTextColor(1.0, 0.25, 0.25)
            end)
            removeBtn:SetScript("OnLeave", function()
                removeTex:SetTextColor(0.55, 0.20, 0.20)
            end)
            removeBtn:SetScript("OnClick", function()
                if AHSniperDB and AHSniperDB.watchlist and AHSniperDB.watchlist.groups then
                    table.remove(AHSniperDB.watchlist.groups[gi].items, ii)
                    AHSniper.UI:RebuildWatchlist()
                end
            end)

            -- Click row body → open detail strip
            iRow:EnableMouse(true)
            if item.itemId then
                iRow:SetScript("OnEnter", function(self)
                    ibg:SetColorTexture(0.15, 0.15, 0.22, 1)
                    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                    GameTooltip:SetHyperlink("item:" .. item.itemId)
                    GameTooltip:Show()
                end)
                iRow:SetScript("OnLeave", function(self)
                    ibg:SetColorTexture(ibgColor[1], ibgColor[2], ibgColor[3], 1)
                    GameTooltip:Hide()
                end)
            end
            -- Build a dealData-compatible object for PopulateDetailStrip
            local trackerDealData = an and {
                dbKey        = tostring(item.itemId or item.name),
                currentPrice = an.currentPrice,
                avgPrice     = an.avg30 or an.avg14 or an.avg7,
                avg30        = an.avg30,
                profit       = an.currentPrice and (an.avg30 or an.avg7) and
                               math.floor((an.avg30 or an.avg7) - an.currentPrice) or nil,
                riskLabel    = an.riskLabel,
                riskTier     = an.riskTier,
                trend        = an.trend,
                qtyTrend     = an.qtyTrend,
                streak       = an.streak,
                scanCount    = an.raw30Days or an.raw14Days or an.raw7Days or 0,
            } or { dbKey = tostring(item.itemId or "?") }
            iRow:SetScript("OnMouseUp", function(self, btn)
                if btn == "LeftButton" then
                    AHSniper.UI:ToggleDetailStrip(self, trackerDealData)
                end
            end)
            iRow:Show()
            yOff = yOff + ITEMROWY

        end  -- for ii, item
        end  -- if groupExpanded
    end  -- for gi, group

    HideAllWatchRows(rowIdx + 1)
    watchContent:SetHeight(math.max(yOff, 1))
end

-- Search handler — searches AHSniperItemDB (loaded from ItemDB.lua)
local function DoSearch()
    local query = searchBox:GetText()
    if query == "Search item name..." or query == "" then
        for i = 1, 5 do searchResultRows[i]:Hide() end
        return
    end
    query = query:lower()

    searchResults = {}
    local db = AHSniperItemDB or {}
    for itemId, info in pairs(db) do
        local name = info.n or ""
        if name:lower():find(query, 1, true) then
            searchResults[#searchResults + 1] = {
                itemId  = itemId,
                dbKey   = tostring(itemId),
                name    = name,
                quality = info.q or 1,
            }
            if #searchResults >= 10 then break end
        end
    end

    -- Sort by name length (shorter = more relevant match)
    table.sort(searchResults, function(a, b)
        return #a.name < #b.name
    end)

    for i = 1, 5 do
        local r = searchResultRows[i]
        local res = searchResults[i]
        if res then
            local qc = QUALITY_RGB[res.quality] or QUALITY_RGB[1]
            r.label:SetText(res.name)
            r.label:SetTextColor(qc[1], qc[2], qc[3])
            r.itemData = res

            -- Show WoW tooltip on hover
            r:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetHyperlink("item:" .. self.itemData.itemId)
                GameTooltip:Show()
            end)
            r:SetScript("OnLeave", function() GameTooltip:Hide() end)

            r.addBtn:SetScript("OnClick", function()
                if not AHSniperDB then AHSniperDB = {} end
                if not AHSniperDB.watchlist then AHSniperDB.watchlist = { groups = {} } end
                if not AHSniperDB.watchlist.groups then AHSniperDB.watchlist.groups = {} end
                local grps = AHSniperDB.watchlist.groups
                if #grps == 0 then
                    grps[1] = { name = "My Items", items = {} }
                end
                table.insert(grps[1].items, {
                    itemId = res.itemId,
                    dbKey  = res.dbKey,
                    name   = res.name,
                })
                AHSniper.UI:RebuildWatchlist()
                -- Clear search after adding
                for j = 1, 5 do searchResultRows[j]:Hide() end
                searchBox:SetText("")
                ClearSearchHint()
            end)

            r:Show()
        else
            r:Hide()
        end
    end
end

searchBtn:SetScript("OnClick", DoSearch)
searchBox:SetScript("OnEnterPressed", DoSearch)
-- Live search as you type
searchBox:SetScript("OnTextChanged", function(self, userInput)
    if userInput then DoSearch() end
end)

newGroupBtn:SetScript("OnClick", function()
    if not AHSniperDB then AHSniperDB = {} end
    if not AHSniperDB.watchlist then AHSniperDB.watchlist = { groups = {} } end
    if not AHSniperDB.watchlist.groups then AHSniperDB.watchlist.groups = {} end
    local n = #AHSniperDB.watchlist.groups + 1
    table.insert(AHSniperDB.watchlist.groups, { name = "Group " .. n, items = {} })
    AHSniper.UI:RebuildWatchlist()
end)

watchScroll:SetScript("OnVerticalScroll", function(self, offset)
    FauxScrollFrame_OnVerticalScroll(self, offset, 22, function()
        AHSniper.UI:RebuildWatchlist()
    end)
end)

tab4Frame:Hide()

---------------------------------------------------------------------------
-- ============================================================
-- Detail Popup  (icon · stats · bar chart · scan log)
-- ============================================================
---------------------------------------------------------------------------

local popup = CreateFrame("Frame", "AHSniperPopup", mainFrame, "BackdropTemplate")
popup:SetSize(POPUP_W, POPUP_H)
popup:SetPoint("TOPLEFT", mainFrame, "TOPRIGHT", 4, 0)
ApplyBackdrop(popup, 0.04, 0.04, 0.07, 1.0, 0.85, 0.72, 0.25, 1)
popup:SetFrameStrata("HIGH")
popup:Hide()

local popupClose = CreateFrame("Button", nil, popup, "UIPanelCloseButton")
popupClose:SetPoint("TOPRIGHT", -2, -2)
popupClose:SetScript("OnClick", function() popup:Hide() end)

-- ── Header: icon + name + subtitle ──────────────────────────────────────

local popupIcon = popup:CreateTexture(nil, "ARTWORK")
popupIcon:SetSize(28, 28)
popupIcon:SetPoint("TOPLEFT", 8, -6)

local popupTitle = popup:CreateFontString(nil, "OVERLAY", "GameFontNormal")
popupTitle:SetPoint("TOPLEFT", 42, -8)
popupTitle:SetWidth(POPUP_W - 80)
popupTitle:SetJustifyH("LEFT")
popupTitle:SetWordWrap(false)

local popupSubtitle = popup:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
popupSubtitle:SetPoint("TOPLEFT", 42, -23)
popupSubtitle:SetWidth(POPUP_W - 80)
popupSubtitle:SetJustifyH("LEFT")
popupSubtitle:SetTextColor(0.50, 0.50, 0.62)

-- Utility: horizontal gold rule
local function PopupHRule(yOff, alpha)
    local t = popup:CreateTexture(nil, "ARTWORK")
    t:SetHeight(1)
    t:SetPoint("TOPLEFT",  6, yOff)
    t:SetPoint("TOPRIGHT", -6, yOff)
    t:SetColorTexture(0.85, 0.72, 0.25, alpha or 0.55)
    return t
end

-- Utility: dark section header strip with gold label
local function PopupSectionHeader(label, yOff)
    local bg = popup:CreateTexture(nil, "BACKGROUND")
    bg:SetHeight(18)
    bg:SetPoint("TOPLEFT",  4, yOff)
    bg:SetPoint("TOPRIGHT", -4, yOff)
    bg:SetColorTexture(0.09, 0.09, 0.15, 1)
    local fs = popup:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint("TOPLEFT", 10, yOff - 2)
    fs:SetTextColor(0.85, 0.72, 0.25)
    fs:SetText(label)
end

PopupHRule(-38)

-- ── Stats rows ───────────────────────────────────────────────────────────

local popupStatA = popup:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
popupStatA:SetPoint("TOPLEFT", 8, -44)
popupStatA:SetWidth(POPUP_W - 16)

local popupStatB = popup:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
popupStatB:SetPoint("TOPLEFT", 8, -60)
popupStatB:SetWidth(POPUP_W - 16)

local popupStatC = popup:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
popupStatC:SetPoint("TOPLEFT", 8, -76)
popupStatC:SetWidth(POPUP_W - 16)

-- ── Price history bar chart ───────────────────────────────────────────────

PopupSectionHeader("PRICE HISTORY", -94)
PopupHRule(-112, 0.20)

local NUM_BARS  = 14
local CHART_H   = 72
local CHART_Y   = -116   -- chart top, relative to popup TOPLEFT

local chartAreaW = POPUP_W - 20
local barW       = math.floor((chartAreaW - (NUM_BARS - 1) * 2) / NUM_BARS)

local chartFrame = CreateFrame("Frame", nil, popup)
chartFrame:SetPoint("TOPLEFT", popup, "TOPLEFT", 10, CHART_Y)
chartFrame:SetSize(chartAreaW, CHART_H)

local chartBG = chartFrame:CreateTexture(nil, "BACKGROUND")
chartBG:SetAllPoints()
chartBG:SetColorTexture(0.04, 0.04, 0.08, 1)

-- Avg reference line (y repositioned each open)
local popupAvgLine = chartFrame:CreateTexture(nil, "OVERLAY")
popupAvgLine:SetHeight(1)
popupAvgLine:SetColorTexture(0.85, 0.72, 0.25, 0.80)
popupAvgLine:Hide()

local popupBars = {}
for i = 1, NUM_BARS do
    local xOff = (i - 1) * (barW + 2)
    local bar  = CreateFrame("Frame", nil, chartFrame)
    bar:SetPoint("BOTTOMLEFT", chartFrame, "BOTTOMLEFT", xOff, 1)
    bar:SetSize(barW, 2)

    bar.fill = bar:CreateTexture(nil, "ARTWORK")
    bar.fill:SetAllPoints()
    bar.fill:SetColorTexture(0.16, 0.16, 0.20)

    -- Blue stripe at top of bar = qty signal
    bar.qtyStripe = bar:CreateTexture(nil, "OVERLAY")
    bar.qtyStripe:SetHeight(3)
    bar.qtyStripe:SetPoint("TOPLEFT",  bar, "TOPLEFT",  0, 0)
    bar.qtyStripe:SetPoint("TOPRIGHT", bar, "TOPRIGHT", 0, 0)
    bar.qtyStripe:SetColorTexture(0.22, 0.55, 1.0, 0.75)
    bar.qtyStripe:Hide()

    popupBars[i] = bar
end

-- X-axis edge labels
local popupXLeft = popup:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
popupXLeft:SetPoint("TOPLEFT", 10, CHART_Y - CHART_H - 3)
popupXLeft:SetTextColor(0.38, 0.38, 0.48)
popupXLeft:SetText(string.format("← %dd ago", NUM_BARS - 1))

local popupXRight = popup:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
popupXRight:SetPoint("TOPRIGHT", -10, CHART_Y - CHART_H - 3)
popupXRight:SetTextColor(0.38, 0.38, 0.48)
popupXRight:SetText("today →")

-- ── Scan log ─────────────────────────────────────────────────────────────

local LOG_TOP_Y  = CHART_Y - CHART_H - 20
local LOG_ROW_H  = 17
local MAX_LOG_ROWS = 10

PopupSectionHeader("SCAN LOG", LOG_TOP_Y)
PopupHRule(LOG_TOP_Y - 18, 0.20)

local LOG_COLS = {
    { label = "Day",     x = 8,   w = 72,              j = "LEFT"  },
    { label = "Price",   x = 84,  w = 108,             j = "RIGHT" },
    { label = "Stock",   x = 196, w = 42,              j = "RIGHT" },
    { label = "+/- avg", x = 242, w = POPUP_W - 252,   j = "RIGHT" },
}
local LOG_HDR_Y  = LOG_TOP_Y - 20
local LOG_ROWS_Y = LOG_HDR_Y - 14

for _, col in ipairs(LOG_COLS) do
    local fs = popup:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint("TOPLEFT", col.x, LOG_HDR_Y)
    fs:SetWidth(col.w)
    fs:SetJustifyH(col.j)
    fs:SetTextColor(0.40, 0.40, 0.52)
    fs:SetText(col.label)
end

local popupLogRows = {}
for i = 1, MAX_LOG_ROWS do
    local yOff  = LOG_ROWS_Y - (i - 1) * LOG_ROW_H
    local rowFs = {}
    for ci, col in ipairs(LOG_COLS) do
        local fs = popup:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetPoint("TOPLEFT", col.x, yOff)
        fs:SetWidth(col.w)
        fs:SetJustifyH(col.j)
        fs:SetWordWrap(false)
        fs:Hide()
        rowFs[ci] = fs
    end
    popupLogRows[i] = rowFs
end

-- ── Data helpers ──────────────────────────────────────────────────────────

-- Reads 30-day price + qty history from our scanner DB, newest first.
local function BuildPopupHistory(dbKey)
    local realm = AHSniper.realm
    local db    = AHSniperDB and AHSniperDB.priceDB and realm and AHSniperDB.priceDB[realm]
    if not db or not db[dbKey] then return {} end
    local item  = db[dbKey]
    local today = math.floor((time() - 1577836800) / 86400)
    local rows  = {}
    for daysAgo = 0, 29 do
        local d  = today - daysAgo
        local ds = tostring(d)
        local price = (item.l and item.l[ds]) or (item.h and item.h[ds])
        if price then
            local label
            if     daysAgo == 0 then label = "Today"
            elseif daysAgo == 1 then label = "Yesterday"
            else
                label = date("%m/%d", d * 86400 + 1577836800)
            end
            table.insert(rows, {
                daysAgo = daysAgo,
                label   = label,
                price   = price,
                qty     = item.a and item.a[ds],
            })
        end
    end
    return rows
end

-- Fills the bar chart. Bar 1 = oldest (NUM_BARS-1 days ago), bar 14 = today.
-- Green = below avg (deal), gold = near avg, red = spike. Grey stub = no data.
-- Blue stripe on top of each bar = qty was recorded that day.
local function UpdatePopupChart(history, refAvg)
    local priceByDay = {}
    local qtyByDay   = {}
    for _, h in ipairs(history) do
        priceByDay[h.daysAgo] = h.price
        qtyByDay[h.daysAgo]   = h.qty
    end

    local maxP = 0
    for i = 1, NUM_BARS do
        local ago = NUM_BARS - i
        local p   = priceByDay[ago]
        if p and p > maxP then maxP = p end
    end

    if maxP == 0 then
        for i = 1, NUM_BARS do
            popupBars[i]:SetHeight(2)
            popupBars[i].fill:SetColorTexture(0.12, 0.12, 0.16)
            popupBars[i].qtyStripe:Hide()
        end
        popupAvgLine:Hide()
        return
    end

    local chartMax = maxP * 1.10

    if refAvg and refAvg > 0 then
        local yOff = math.max(1, math.floor((refAvg / chartMax) * (CHART_H - 2)))
        popupAvgLine:ClearAllPoints()
        popupAvgLine:SetPoint("LEFT",  chartFrame, "BOTTOMLEFT",  0, yOff)
        popupAvgLine:SetPoint("RIGHT", chartFrame, "BOTTOMRIGHT", 0, yOff)
        popupAvgLine:Show()
    else
        popupAvgLine:Hide()
    end

    for i = 1, NUM_BARS do
        local ago = NUM_BARS - i
        local p   = priceByDay[ago]
        if p then
            local barH = math.max(2, math.floor((p / chartMax) * (CHART_H - 2)))
            popupBars[i]:SetHeight(barH)
            if refAvg then
                if   p < refAvg * 0.92 then
                    popupBars[i].fill:SetColorTexture(0.12, 0.78, 0.28)   -- green: deal
                elseif p > refAvg * 1.15 then
                    popupBars[i].fill:SetColorTexture(0.78, 0.20, 0.20)   -- red:  spike
                else
                    popupBars[i].fill:SetColorTexture(0.85, 0.72, 0.25)   -- gold: near avg
                end
            else
                popupBars[i].fill:SetColorTexture(0.45, 0.45, 0.55)
            end
            if qtyByDay[ago] then
                popupBars[i].qtyStripe:Show()
            else
                popupBars[i].qtyStripe:Hide()
            end
        else
            popupBars[i]:SetHeight(2)
            popupBars[i].fill:SetColorTexture(0.12, 0.12, 0.16)
            popupBars[i].qtyStripe:Hide()
        end
    end
end

-- ── ShowDetailPopup ───────────────────────────────────────────────────────

function AHSniper.UI:ShowDetailPopup(deal, dealType)
    if not deal then return end

    local itemId = GetItemIDFromKey(deal.dbKey)

    -- Header: icon + name + ilvl
    local name, _, qual, iLevel, _, itemClass, _, _, _, iconTex
    if itemId then
        name, _, qual, iLevel, _, itemClass, _, _, _, iconTex = GetItemInfo(itemId)
    end
    name = name or deal.name or ("Item #" .. tostring(itemId or deal.dbKey))
    local qc = QUALITY_RGB[qual or 1] or QUALITY_RGB[1]
    popupTitle:SetText(name)
    popupTitle:SetTextColor(qc[1], qc[2], qc[3])
    if iconTex then popupIcon:SetTexture(iconTex) popupIcon:Show()
    else             popupIcon:Hide() end
    if iLevel and iLevel > 0 then
        popupSubtitle:SetText("ilvl " .. iLevel .. (itemClass and ("  ·  " .. itemClass) or ""))
    else
        popupSubtitle:SetText(itemClass or "")
    end

    -- Pull full analysis
    local data = AHSniper.Algorithm:AnalyzeTrackedItem(deal.dbKey)

    local cp  = (data and data.currentPrice) or deal.currentPrice or deal.buyPrice
    local a7  = (data and data.avg7)  or deal.avgPrice
    local a14 = (data and data.avg14)
    local a30 = (data and data.avg30)
    local pft = deal.profit or deal.netProfit
    local refAvg = a30 or a14 or a7 or deal.avgPrice or deal.targetPrice

    -- Stat A: prices
    local sa = ""
    if cp  then sa = sa .. "Now: |cffffffff"    .. FormatMoneyPlain(cp)  .. "|r" end
    if a7  then sa = sa .. "   7d: |cffaaaaaa"  .. FormatMoneyPlain(a7)  .. "|r" end
    if a30 then sa = sa .. "   30d: |cff888888" .. FormatMoneyPlain(a30) .. "|r" end
    if pft then sa = sa .. "   |cff3ddc3dProfit: +" .. FormatMoneyPlain(pft) .. "|r" end
    popupStatA:SetText(sa)

    -- Stat B: scan meta
    local sb = ""
    if data then
        sb = "|cffaaaaaa" .. (data.daysWithData or 0) .. "d data|r"
        if data.raw30Days and data.raw30Days > 0 then
            sb = sb .. " (" .. data.raw30Days .. " scans/30d)"
        end
        if data.streak and data.streak >= 2 then
            sb = sb .. "   streak |cffffd700" .. data.streak .. "d|r"
        end
        local tr = data.trend
        sb = sb .. "   " .. ((tr == "up"   and "|cff3ddc3d↑ rising|r")
                          or (tr == "down" and "|cffdd3d3d↓ falling|r")
                          or "|cffaaaaaa→ stable|r")
        if data.weeklyLabel and data.weeklyLabel ~= "insufficient" then
            local wc = (data.weeklyLabel == "confirmed" and "|cff3ddc3d")
                    or (data.weeklyLabel == "likely"    and "|cff88dd44")
                    or (data.weeklyLabel == "drifting"  and "|cffffd700")
                    or "|cffdd3d3d"
            sb = sb .. "   " .. wc .. data.weeklyLabel .. "|r"
        end
    end
    popupStatB:SetText(sb)

    -- Stat C: risk + supply + stock
    local sc = ""
    if deal.riskLabel then
        local rc = deal.riskLabel == "Established"  and "|cff00d9ff"
                or (deal.riskLabel == "Confirmed" or deal.riskLabel == "Monthly Avg") and "|cff3ddc3d"
                or  deal.riskLabel == "Safe Bet" and "|cff88dd44"
                or  deal.riskLabel == "Solid"    and "|cffffd700"
                or  deal.riskLabel == "Spec"     and "|cffdd9922"
                or "|cffdd3d3d"
        sc = "Risk: " .. rc .. deal.riskLabel .. "|r"
    end
    if deal.supplyFactor then
        local sfc = deal.supplyFactor > 1.05 and "|cff3ddc3d"
                 or deal.supplyFactor < 0.95 and "|cffdd3d3d"
                 or "|cffaaaaaa"
        sc = sc .. (sc ~= "" and "   " or "")
                .. "Supply: " .. sfc .. string.format("%.2fx", deal.supplyFactor) .. "|r"
    end
    local nowQty = (data and data.currentQty) or deal.quantity
    if nowQty or deal.avgQty then
        local qs = "Stock: |cffffffff" .. (nowQty or "?") .. "|r"
        if deal.avgQty then qs = qs .. " (7d avg " .. deal.avgQty .. ")" end
        sc = sc .. (sc ~= "" and "   " or "") .. qs
    end
    popupStatC:SetText(sc)

    -- Chart + scan log
    local history = BuildPopupHistory(deal.dbKey)
    UpdatePopupChart(history, refAvg)

    for i = 1, MAX_LOG_ROWS do
        local h   = history[i]
        local row = popupLogRows[i]
        if h and row then
            -- Day label
            if     h.daysAgo == 0 then row[1]:SetText("|cffffd700Today|r")
            elseif h.daysAgo == 1 then row[1]:SetText("|cffccccccYesterday|r")
            else                        row[1]:SetText("|cff777788" .. h.label .. "|r")
            end
            -- Price
            row[2]:SetText(FormatMoneyPlain(h.price))
            row[2]:SetTextColor(1, 1, 1)
            -- Stock
            if h.qty then
                row[3]:SetText(tostring(h.qty))
                row[3]:SetTextColor(0.60, 0.80, 1.0)
            else
                row[3]:SetText("|cff3a3a4a—|r")
            end
            -- Delta vs refAvg
            if refAvg and refAvg > 0 then
                local pct = (h.price - refAvg) / refAvg * 100
                if   pct < -8  then row[4]:SetText(string.format("|cff3ddc3d%.0f%%|r",  pct))
                elseif pct > 12 then row[4]:SetText(string.format("|cffdd3d3d+%.0f%%|r", pct))
                else                 row[4]:SetText(string.format("|cffaaaaaa%+.0f%%|r", pct))
                end
            else
                row[4]:SetText("")
            end
            for ci = 1, 4 do row[ci]:Show() end
        else
            if row then for ci = 1, 4 do row[ci]:Hide() end end
        end
    end

    popup:Show()
end

---------------------------------------------------------------------------
-- Detail strip  (inline expansion panel, anchored below clicked row)
-- Wrapped in do...end to keep its ~44 locals out of the main chunk scope.
---------------------------------------------------------------------------

local function _InitDetailStrip()
local stripCurrentDbKey = nil   -- dbKey of the currently expanded item
local stripCurrentRow   = nil   -- row frame it is anchored below

-- ── Frame ─────────────────────────────────────────────────────────────────

local strip = CreateFrame("Frame", "AHSniperDetailStrip", UIParent, "BackdropTemplate")
strip:SetHeight(244)
strip:SetFrameStrata("DIALOG")
strip:Hide()
ApplyBackdrop(strip, 0.04, 0.04, 0.09, 0.97, 0.65, 0.45, 0.15, 1)

-- gold top-edge line
local stripTopEdge = strip:CreateTexture(nil, "ARTWORK")
stripTopEdge:SetPoint("TOPLEFT",  3, -1)
stripTopEdge:SetPoint("TOPRIGHT", -3, -1)
stripTopEdge:SetHeight(2)
stripTopEdge:SetColorTexture(0.65, 0.45, 0.15, 1)

-- close [X]
local stripX = CreateFrame("Button", nil, strip, "UIPanelCloseButton")
stripX:SetSize(20, 20)
stripX:SetPoint("TOPRIGHT", -4, -4)
stripX:SetScript("OnClick", function()
    strip:Hide()
    stripCurrentDbKey = nil
    stripCurrentRow   = nil
end)

-- ── Section A: header + stats ─────────────────────────────────────────────

local stripIconTex = strip:CreateTexture(nil, "ARTWORK")
stripIconTex:SetSize(24, 24)
stripIconTex:SetPoint("TOPLEFT", 8, -4)

local stripNameFS = strip:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
stripNameFS:SetPoint("TOPLEFT", 38, -4)
stripNameFS:SetWidth(560)
stripNameFS:SetJustifyH("LEFT")

local stripSubFS = strip:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
stripSubFS:SetPoint("TOPLEFT", 38, -19)
stripSubFS:SetWidth(560)
stripSubFS:SetJustifyH("LEFT")
stripSubFS:SetTextColor(0.55, 0.55, 0.65)

local stripPriceFS = strip:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
stripPriceFS:SetPoint("TOPLEFT", 8, -34)
stripPriceFS:SetWidth(860)
stripPriceFS:SetJustifyH("LEFT")

local stripSigFS = strip:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
stripSigFS:SetPoint("TOPLEFT", 8, -48)
stripSigFS:SetWidth(860)
stripSigFS:SetJustifyH("LEFT")

-- ── Divider 1 ─────────────────────────────────────────────────────────────

local stripD1 = strip:CreateTexture(nil, "ARTWORK")
stripD1:SetPoint("TOPLEFT",  8, -62)
stripD1:SetPoint("TOPRIGHT", -8, -62)
stripD1:SetHeight(1)
stripD1:SetColorTexture(0.25, 0.25, 0.35, 0.7)

-- ── Section B: price history chart ───────────────────────────────────────

local SC_NUM_BARS  = 14
local SC_PRICE_H   = 72
local SC_QTY_H     = 40
local SC_CHART_W   = FRAME_W - 60   -- 840px, leaves room for "today →" label
local SC_BAR_W     = math.floor((SC_CHART_W - (SC_NUM_BARS - 1) * 2) / SC_NUM_BARS)

local stripPHdrFS = strip:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
stripPHdrFS:SetPoint("TOPLEFT", 8, -68)
stripPHdrFS:SetTextColor(0.85, 0.72, 0.25)
stripPHdrFS:SetText("PRICE HISTORY")

local SC_PRICE_CHART_Y = -80

local stripPriceChart = CreateFrame("Frame", nil, strip)
stripPriceChart:SetPoint("TOPLEFT", 8, SC_PRICE_CHART_Y)
stripPriceChart:SetSize(SC_CHART_W, SC_PRICE_H)

local sPriceBG = stripPriceChart:CreateTexture(nil, "BACKGROUND")
sPriceBG:SetAllPoints()
sPriceBG:SetColorTexture(0.04, 0.04, 0.08, 1)

local sPriceAvgLine = stripPriceChart:CreateTexture(nil, "OVERLAY")
sPriceAvgLine:SetHeight(1)
sPriceAvgLine:SetColorTexture(0.85, 0.72, 0.25, 0.80)
sPriceAvgLine:Hide()

local stripPriceBars = {}
for i = 1, SC_NUM_BARS do
    local xOff = (i - 1) * (SC_BAR_W + 2)
    local bar  = CreateFrame("Frame", nil, stripPriceChart)
    bar:SetPoint("BOTTOMLEFT", stripPriceChart, "BOTTOMLEFT", xOff, 1)
    bar:SetSize(SC_BAR_W, 2)
    bar:EnableMouse(true)

    bar.fill = bar:CreateTexture(nil, "ARTWORK")
    bar.fill:SetAllPoints()
    bar.fill:SetColorTexture(0.16, 0.16, 0.20)

    -- Blue stripe at bar top = qty was recorded that day (matches popup style)
    bar.qtyStripe = bar:CreateTexture(nil, "OVERLAY")
    bar.qtyStripe:SetHeight(3)
    bar.qtyStripe:SetPoint("TOPLEFT",  bar, "TOPLEFT",  0, 0)
    bar.qtyStripe:SetPoint("TOPRIGHT", bar, "TOPRIGHT", 0, 0)
    bar.qtyStripe:SetColorTexture(0.22, 0.55, 1.0, 0.75)
    bar.qtyStripe:Hide()

    bar:SetScript("OnEnter", function(self)
        if self.tipText then
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:SetText(self.tipText, 1, 1, 1)
            GameTooltip:Show()
        end
    end)
    bar:SetScript("OnLeave", function() GameTooltip:Hide() end)

    stripPriceBars[i] = bar
end

-- X-axis labels: left = oldest date (dynamic), right = "today →" (static)
local SC_PRICE_XLBL_Y = SC_PRICE_CHART_Y - SC_PRICE_H - 3   -- = -155

local stripPXLeft = strip:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
stripPXLeft:SetPoint("TOPLEFT", 8, SC_PRICE_XLBL_Y)
stripPXLeft:SetWidth(150)
stripPXLeft:SetJustifyH("LEFT")
stripPXLeft:SetTextColor(0.35, 0.35, 0.45)

local stripPXRight = strip:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
stripPXRight:SetPoint("TOPRIGHT", -8, SC_PRICE_XLBL_Y)
stripPXRight:SetWidth(70)
stripPXRight:SetJustifyH("RIGHT")
stripPXRight:SetTextColor(0.35, 0.35, 0.45)
stripPXRight:SetText("today →")

-- ── Divider 2 ─────────────────────────────────────────────────────────────

local SC_DIV2_Y = SC_PRICE_XLBL_Y - 12   -- = -167

local stripD2 = strip:CreateTexture(nil, "ARTWORK")
stripD2:SetPoint("TOPLEFT",  8, SC_DIV2_Y)
stripD2:SetPoint("TOPRIGHT", -8, SC_DIV2_Y)
stripD2:SetHeight(1)
stripD2:SetColorTexture(0.25, 0.25, 0.35, 0.7)

-- ── Section C: stock levels chart ─────────────────────────────────────────

local SC_QTY_LBL_Y   = SC_DIV2_Y - 6      -- = -173
local SC_QTY_CHART_Y = SC_QTY_LBL_Y - 12  -- = -185

local stripQHdrFS = strip:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
stripQHdrFS:SetPoint("TOPLEFT", 8, SC_QTY_LBL_Y)
stripQHdrFS:SetTextColor(0.22, 0.55, 0.82)
stripQHdrFS:SetText("STOCK LEVELS")

local stripQtyChart = CreateFrame("Frame", nil, strip)
stripQtyChart:SetPoint("TOPLEFT", 8, SC_QTY_CHART_Y)
stripQtyChart:SetSize(SC_CHART_W, SC_QTY_H)

local sQtyBG = stripQtyChart:CreateTexture(nil, "BACKGROUND")
sQtyBG:SetAllPoints()
sQtyBG:SetColorTexture(0.04, 0.04, 0.08, 1)

local sQtyAvgLine = stripQtyChart:CreateTexture(nil, "OVERLAY")
sQtyAvgLine:SetHeight(1)
sQtyAvgLine:SetColorTexture(0.22, 0.55, 1.0, 0.70)
sQtyAvgLine:Hide()

local stripQtyBars = {}
for i = 1, SC_NUM_BARS do
    local xOff = (i - 1) * (SC_BAR_W + 2)
    local bar  = CreateFrame("Frame", nil, stripQtyChart)
    bar:SetPoint("BOTTOMLEFT", stripQtyChart, "BOTTOMLEFT", xOff, 1)
    bar:SetSize(SC_BAR_W, 2)
    bar:EnableMouse(true)

    bar.fill = bar:CreateTexture(nil, "ARTWORK")
    bar.fill:SetAllPoints()
    bar.fill:SetColorTexture(0.12, 0.12, 0.16)

    bar:SetScript("OnEnter", function(self)
        if self.tipText then
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:SetText(self.tipText, 1, 1, 1)
            GameTooltip:Show()
        end
    end)
    bar:SetScript("OnLeave", function() GameTooltip:Hide() end)

    stripQtyBars[i] = bar
end

local SC_QTY_XLBL_Y = SC_QTY_CHART_Y - SC_QTY_H - 3   -- = -228

local stripQXLeft = strip:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
stripQXLeft:SetPoint("TOPLEFT", 8, SC_QTY_XLBL_Y)
stripQXLeft:SetWidth(150)
stripQXLeft:SetJustifyH("LEFT")
stripQXLeft:SetTextColor(0.35, 0.35, 0.45)

local stripQXRight = strip:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
stripQXRight:SetPoint("TOPRIGHT", -8, SC_QTY_XLBL_Y)
stripQXRight:SetWidth(70)
stripQXRight:SetJustifyH("RIGHT")
stripQXRight:SetTextColor(0.35, 0.35, 0.45)
stripQXRight:SetText("today →")

-- ── Chart update functions ────────────────────────────────────────────────

local function UpdateStripPriceChart(history, refAvg)
    local priceByDay = {}
    local qtyByDay   = {}
    local labelByDay = {}
    for _, h in ipairs(history) do
        priceByDay[h.daysAgo] = h.price
        qtyByDay[h.daysAgo]   = h.qty
        labelByDay[h.daysAgo] = h.label
    end

    local maxP = 0
    for daysAgo = 0, SC_NUM_BARS - 1 do
        local p = priceByDay[daysAgo]
        if p and p > maxP then maxP = p end
    end

    if maxP == 0 then
        for i = 1, SC_NUM_BARS do
            stripPriceBars[i]:SetHeight(2)
            stripPriceBars[i].fill:SetColorTexture(0.12, 0.12, 0.16)
            stripPriceBars[i].qtyStripe:Hide()
            stripPriceBars[i].tipText = nil
        end
        sPriceAvgLine:Hide()
        stripPXLeft:SetText("no price data")
        return
    end

    local chartMax = maxP * 1.10

    if refAvg and refAvg > 0 then
        local yOff = math.max(1, math.floor((refAvg / chartMax) * (SC_PRICE_H - 2)))
        sPriceAvgLine:ClearAllPoints()
        sPriceAvgLine:SetPoint("LEFT",  stripPriceChart, "BOTTOMLEFT",  0, yOff)
        sPriceAvgLine:SetPoint("RIGHT", stripPriceChart, "BOTTOMRIGHT", 0, yOff)
        sPriceAvgLine:Show()
    else
        sPriceAvgLine:Hide()
    end

    local today2 = math.floor((time() - 1577836800) / 86400)
    stripPXLeft:SetText("← " .. date("%b %d", (today2 - SC_NUM_BARS + 1) * 86400 + 1577836800))

    for i = 1, SC_NUM_BARS do
        local daysAgo = SC_NUM_BARS - i   -- bar 1 = oldest, bar SC_NUM_BARS = today
        local p = priceByDay[daysAgo]
        if p then
            local barH = math.max(2, math.floor((p / chartMax) * (SC_PRICE_H - 2)))
            stripPriceBars[i]:SetHeight(barH)
            if refAvg and refAvg > 0 then
                if   p < refAvg * 0.92 then
                    stripPriceBars[i].fill:SetColorTexture(0.12, 0.78, 0.28)   -- green: deal
                elseif p > refAvg * 1.15 then
                    stripPriceBars[i].fill:SetColorTexture(0.78, 0.20, 0.20)   -- red: spike
                else
                    stripPriceBars[i].fill:SetColorTexture(0.85, 0.72, 0.25)   -- gold: near avg
                end
            else
                stripPriceBars[i].fill:SetColorTexture(0.45, 0.45, 0.55)
            end
            if qtyByDay[daysAgo] then
                stripPriceBars[i].qtyStripe:Show()
            else
                stripPriceBars[i].qtyStripe:Hide()
            end
            local tip = (labelByDay[daysAgo] or (daysAgo .. "d ago")) .. ":  " .. FormatMoneyPlain(p)
            if qtyByDay[daysAgo] then tip = tip .. "  (qty " .. qtyByDay[daysAgo] .. ")" end
            if refAvg and refAvg > 0 then
                tip = tip .. string.format("  %+.0f%% vs avg", (p - refAvg) / refAvg * 100)
            end
            stripPriceBars[i].tipText = tip
        else
            stripPriceBars[i]:SetHeight(2)
            stripPriceBars[i].fill:SetColorTexture(0.12, 0.12, 0.16)
            stripPriceBars[i].qtyStripe:Hide()
            stripPriceBars[i].tipText = nil
        end
    end
end

local function UpdateStripQtyChart(history, avgQty)
    local qtyByDay   = {}
    local labelByDay = {}
    for _, h in ipairs(history) do
        qtyByDay[h.daysAgo]   = h.qty
        labelByDay[h.daysAgo] = h.label
    end

    local maxQ = 0
    for daysAgo = 0, SC_NUM_BARS - 1 do
        local q = qtyByDay[daysAgo]
        if q and q > maxQ then maxQ = q end
    end

    if maxQ == 0 then
        for i = 1, SC_NUM_BARS do
            stripQtyBars[i]:SetHeight(2)
            stripQtyBars[i].fill:SetColorTexture(0.12, 0.12, 0.16)
            stripQtyBars[i].tipText = nil
        end
        sQtyAvgLine:Hide()
        stripQXLeft:SetText("no stock data")
        return
    end

    local chartMax = maxQ * 1.10

    if avgQty and avgQty > 0 then
        local yOff = math.max(1, math.floor((avgQty / chartMax) * (SC_QTY_H - 2)))
        sQtyAvgLine:ClearAllPoints()
        sQtyAvgLine:SetPoint("LEFT",  stripQtyChart, "BOTTOMLEFT",  0, yOff)
        sQtyAvgLine:SetPoint("RIGHT", stripQtyChart, "BOTTOMRIGHT", 0, yOff)
        sQtyAvgLine:Show()
    else
        sQtyAvgLine:Hide()
    end

    local today2 = math.floor((time() - 1577836800) / 86400)
    stripQXLeft:SetText("← " .. date("%b %d", (today2 - SC_NUM_BARS + 1) * 86400 + 1577836800))

    for i = 1, SC_NUM_BARS do
        local daysAgo = SC_NUM_BARS - i
        local q = qtyByDay[daysAgo]
        if q then
            local barH = math.max(2, math.floor((q / chartMax) * (SC_QTY_H - 2)))
            stripQtyBars[i]:SetHeight(barH)
            if avgQty and avgQty > 0 then
                if   q < avgQty * 0.60 then
                    stripQtyBars[i].fill:SetColorTexture(0.25, 0.65, 0.95)   -- bright: thin market
                elseif q > avgQty * 1.50 then
                    stripQtyBars[i].fill:SetColorTexture(0.16, 0.30, 0.55)   -- dim: heavy supply
                else
                    stripQtyBars[i].fill:SetColorTexture(0.22, 0.55, 0.82)   -- normal
                end
            else
                stripQtyBars[i].fill:SetColorTexture(0.22, 0.55, 0.82)
            end
            local tip = (labelByDay[daysAgo] or (daysAgo .. "d ago")) .. ":  qty " .. q
            if avgQty and avgQty > 0 then
                tip = tip .. string.format("  (7d avg %d,  %+.0f%%)", avgQty, (q - avgQty) / avgQty * 100)
            end
            stripQtyBars[i].tipText = tip
        else
            stripQtyBars[i]:SetHeight(2)
            stripQtyBars[i].fill:SetColorTexture(0.12, 0.12, 0.16)
            stripQtyBars[i].tipText = nil
        end
    end
end

---------------------------------------------------------------------------
-- GetDetailData — reads raw scan history from priceDB
---------------------------------------------------------------------------

local function GetDetailData(dbKey)
    local realm = AHSniper.realm
    local db    = AHSniperDB and AHSniperDB.priceDB and realm and AHSniperDB.priceDB[realm]
    if not db or not db[dbKey] then return nil end
    local item  = db[dbKey]
    local today = math.floor((time() - 1577836800) / 86400)

    -- Full SC_NUM_BARS days of history for the charts.
    -- Builds {daysAgo, label, price, qty} for every day that has a price reading.
    -- Days without data become grey stub bars in UpdateStripPriceChart.
    local history = {}
    for daysAgo = 0, SC_NUM_BARS - 1 do
        local d  = today - daysAgo
        local ds = tostring(d)
        local price = (item.l and item.l[ds]) or (item.h and item.h[ds])
        if price then
            local lbl
            if     daysAgo == 0 then lbl = "Today"
            elseif daysAgo == 1 then lbl = "Yest."
            else                     lbl = date("%b %d", d * 86400 + 1577836800) end
            table.insert(history, { daysAgo=daysAgo, label=lbl, price=price,
                                     qty = item.a and item.a[ds] })
        end
    end

    -- 7d avg qty (skip today) — drives the reference line in the stock chart
    local q7tot, q7n = 0, 0
    for daysAgo = 1, 7 do
        local q = item.a and item.a[tostring(today - daysAgo)]
        if q then q7tot = q7tot + q; q7n = q7n + 1 end
    end

    return {
        history = history,
        avg7qty = q7n > 0 and math.floor(q7tot / q7n) or nil,
    }
end

---------------------------------------------------------------------------
-- PopulateDetailStrip — fills all strip text for the given deal entry
---------------------------------------------------------------------------

local function PopulateDetailStrip(dealData)
    if not dealData or not dealData.dbKey then return end
    local dbKey  = dealData.dbKey
    local itemId = GetItemIDFromKey(dbKey)

    -- Item metadata (may be nil if not cached yet — handle gracefully)
    local name, qual, iLevel, itemClass, iconTex
    if itemId then
        local n, _, q, il, _, ic, _, _, _, tex = GetItemInfo(itemId)
        name      = n
        qual      = q or 1
        iLevel    = il
        itemClass = ic
        iconTex   = tex
    end
    name = name or dealData.name or ("Item #" .. tostring(dbKey))
    qual = qual or 1

    -- Icon
    if iconTex then
        stripIconTex:SetTexture(iconTex)
        stripIconTex:Show()
    else
        stripIconTex:Hide()
    end

    -- Name in quality color
    local qRGB = QUALITY_RGB[qual] or QUALITY_RGB[1]
    stripNameFS:SetText(name)
    stripNameFS:SetTextColor(qRGB[1], qRGB[2], qRGB[3])

    -- Subtitle: ilvl · class
    local subParts = {}
    if iLevel and iLevel > 0 then subParts[#subParts+1] = "ilvl " .. iLevel end
    if itemClass and itemClass ~= "" then subParts[#subParts+1] = itemClass end
    stripSubFS:SetText(table.concat(subParts, "  ·  "))

    -- ── Stat row 1: prices + profit ────────────────────────────────────────
    -- Field name normalization across deal types
    local cp     = dealData.currentPrice or dealData.costPerUnit or dealData.buyCurrentPrice
    local avgRef = dealData.avgPrice or dealData.avg7 or dealData.avg30
    local profit = dealData.profit or dealData.profitPerUnit or dealData.netProfit or dealData.potentialProfit

    local p1 = {}
    if cp     then p1[#p1+1] = "Now: "     .. WHITE_CLR .. FormatMoneyPlain(cp)     .. "|r" end
    if avgRef then p1[#p1+1] = "Ref avg: " .. GREY_CLR  .. FormatMoneyPlain(avgRef) .. "|r" end
    if profit then
        local sign = profit >= 0 and "+" or ""
        local pc   = profit >= 0 and GREEN_CLR or RED_CLR
        p1[#p1+1] = "Profit: " .. pc .. sign .. FormatMoneyPlain(math.abs(profit)) .. "|r"
    end
    if cp and avgRef and avgRef > 0 then
        local pct = (cp - avgRef) / avgRef * 100
        local pc  = pct <= -5 and GREEN_CLR or (pct >= 10 and RED_CLR or GREY_CLR)
        p1[#p1+1] = pc .. string.format("(%+.0f%%)", pct) .. "|r"
    end
    stripPriceFS:SetText(table.concat(p1, "   "))

    -- ── Stat row 2: signals ─────────────────────────────────────────────────
    local p2 = {}

    -- Risk label (from riskLabel field or from riskTier)
    local riskLbl = dealData.riskLabel
    if not riskLbl and dealData.riskTier ~= nil then
        local RISK_NAMES = { [0]="Established", [1]="Confirmed", [2]="Safe Bet", [3]="Solid", [4]="Spec", [5]="Risky" }
        riskLbl = RISK_NAMES[dealData.riskTier]
    end
    if riskLbl then
        local rc = riskLbl == "Established" and "|cff00d9ff"
               or (riskLbl == "Confirmed" or riskLbl == "Monthly Avg") and GREEN_CLR
               or   riskLbl == "Safe Bet"   and "|cff88dd44"
               or   riskLbl == "Solid"      and GOLD_CLR
               or   riskLbl == "Spec"       and "|cffdd9922"
               or  RED_CLR
        p2[#p2+1] = "Risk: " .. rc .. riskLbl .. "|r"
    end

    -- Price trend
    local tr = dealData.trend
    if tr and tr ~= "?" then
        local arrow = (tr == "up"   and GREEN_CLR .. "▲|r")
                   or (tr == "down" and RED_CLR   .. "▼|r")
                   or                  GREY_CLR   .. "→|r"
        p2[#p2+1] = "Price: " .. arrow .. " " .. tr
    end

    -- Qty trend
    local qt = dealData.qtyTrend
    if qt and qt ~= "?" then
        local qc = (qt == "draining" or qt == "selling") and GREEN_CLR
               or  (qt == "flooding"  or qt == "building") and RED_CLR
               or  GREY_CLR
        p2[#p2+1] = "Stock: " .. qc .. qt .. "|r"
    end

    -- Streak
    if dealData.streak and dealData.streak >= 2 then
        p2[#p2+1] = GOLD_CLR .. "Streak: " .. dealData.streak .. "d|r"
    end

    -- Scan count
    local sc = dealData.scanCount or dealData.dataDays
    if sc and sc > 0 then
        p2[#p2+1] = GREY_CLR .. "Scans: " .. sc .. "|r"
    end

    stripSigFS:SetText(table.concat(p2, "   "))

    -- Charts
    local detail  = GetDetailData(dbKey)
    local history = (detail and detail.history) or {}
    local avg7qty = detail and detail.avg7qty

    UpdateStripPriceChart(history, avgRef)
    UpdateStripQtyChart(history, avg7qty)
end

---------------------------------------------------------------------------
-- ToggleDetailStrip / HideDetailStrip  (public API)
---------------------------------------------------------------------------

function AHSniper.UI:ToggleDetailStrip(rowFrame, dealData)
    if not dealData or not dealData.dbKey then return end
    local dbKey = dealData.dbKey

    -- Same item clicked again → collapse
    if strip:IsShown() and stripCurrentDbKey == dbKey then
        strip:Hide()
        stripCurrentDbKey = nil
        stripCurrentRow   = nil
        return
    end

    -- New item: populate, reposition, show
    PopulateDetailStrip(dealData)
    strip:ClearAllPoints()
    strip:SetPoint("TOPLEFT",  rowFrame, "BOTTOMLEFT",  0, 0)
    strip:SetPoint("TOPRIGHT", rowFrame, "BOTTOMRIGHT", 0, 0)
    stripCurrentDbKey = dbKey
    stripCurrentRow   = rowFrame
    strip:Show()
end

function AHSniper.UI:HideDetailStrip()
    strip:Hide()
    stripCurrentDbKey = nil
    stripCurrentRow   = nil
end

-- Auto-hide strip when the main frame is closed
mainFrame:HookScript("OnHide", function()
    if AHSniper.UI and AHSniper.UI.HideDetailStrip then
        AHSniper.UI:HideDetailStrip()
    end
end)

end  -- _InitDetailStrip
_InitDetailStrip()

---------------------------------------------------------------------------
-- Tab switching logic
---------------------------------------------------------------------------

function AHSniper.UI:RefreshCurrentTab()
    tab1Frame:Hide()
    tab2Frame:Hide()
    tab3Frame:Hide()
    tab4Frame:Hide()
    popup:Hide()
    if self.HideDetailStrip then self:HideDetailStrip() end

    if currentTab == 1 then
        tab1Frame:Show()
        self:UpdateResellList()
    elseif currentTab == 2 then
        tab2Frame:Show()
        UpdateStaleBar()
        self:UpdateSmuggleList()
    elseif currentTab == 3 then
        tab3Frame:Show()
        self:UpdateVendorList()
    elseif currentTab == 4 then
        tab4Frame:Show()
        self:RebuildWatchlist()
    end

    -- Update scan info
    local ls = AHSniperDB and AHSniperDB.lastScan
    if ls and ls.time then
        scanInfo:SetText((ls.faction or "") .. " | " .. TimeAgo(ls.time))
    end
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------

function AHSniper.UI:Refresh()
    if mainFrame:IsShown() then
        self:RefreshCurrentTab()
    end
end

function AHSniper.UI:Toggle()
    if mainFrame:IsShown() then
        mainFrame:Hide()
        popup:Hide()
    else
        local faction = AHSniper.faction
        local hasFactionDeals = AHSniperDB.dealsByFaction and AHSniperDB.dealsByFaction[faction]
        if not hasFactionDeals and faction and AHSniper:GetPriceDB() then
            local db      = AHSniper:GetPriceDB()
            local otherDB = AHSniper:GetOtherFactionDB()
            local fresh   = AHSniper.Algorithm:Analyze(db, otherDB, faction)
            if not AHSniperDB.dealsByFaction then AHSniperDB.dealsByFaction = {} end
            AHSniperDB.dealsByFaction[faction] = fresh
        end
        SetMainTabActive(currentTab)
        self:RefreshCurrentTab()
        mainFrame:Show()
    end
end

-- Initialize sub-tab styling now that all functions are defined
SetSmugSubTab("Alliance")
SetVendorSubTab("limited")

---------------------------------------------------------------------------
-- Toast
---------------------------------------------------------------------------

local toastFrame = CreateFrame("Frame", nil, UIParent)
toastFrame:SetSize(320, 36)
toastFrame:SetPoint("TOP", 0, -80)
toastFrame:SetFrameStrata("TOOLTIP")
toastFrame:Hide()

if toastFrame.SetBackdrop then
    toastFrame:SetBackdrop({
        bgFile   = "Interface/Tooltips/UI-Tooltip-Background",
        edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    toastFrame:SetBackdropColor(0, 0.12, 0.02, 0.92)
    toastFrame:SetBackdropBorderColor(0, 0.6, 0.1, 0.9)
end

local toastText = toastFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
toastText:SetPoint("CENTER")

function AHSniper.UI:ShowToast(text, duration)
    toastText:SetText(text)
    toastFrame:Show()
    C_Timer.After(duration or 5, function() toastFrame:Hide() end)
end

---------------------------------------------------------------------------
-- Chat report
---------------------------------------------------------------------------

function AHSniper.UI:PrintReport()
    local deals = GetDeals()
    if not deals then
        print("|cff00ff00AH Sniper|r: No scan data yet.")
        return
    end

    local ls = AHSniperDB.lastScan
    if ls and ls.time then
        print("|cff00ff00AH Sniper Report|r  " .. (ls.faction or "") .. "  " .. TimeAgo(ls.time))
    end

    local cats = {
        { key = "resell",   label = "Buy & Resell" },
        { key = "smuggles", label = "Smuggles" },
    }

    local anyFound = false
    for _, cat in ipairs(cats) do
        local items = deals[cat.key]
        if items and #items > 0 then
            anyFound = true
            print(GOLD_CLR .. cat.label .. "|r: " .. #items)
            for j = 1, math.min(5, #items) do
                local d = items[j]
                local name = GetItemName(d.dbKey)
                print("  " .. name .. " " .. GREEN_CLR .. "+" .. FormatMoneyPlain(d.profit) .. "|r")
            end
            if #items > 5 then
                print("  ... and " .. (#items - 5) .. " more")
            end
        end
    end

    if not anyFound then
        print("  No deals found yet.")
    end
end

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------

SLASH_AHSNIPER1 = "/sniper"
SlashCmdList["AHSNIPER"] = function(msg)
    msg = (msg or ""):lower():match("^%s*(.-)%s*$")

    if msg == "" or msg == "show" then
        AHSniper.UI:Toggle()
    elseif msg == "report" then
        AHSniper.UI:PrintReport()
    elseif msg == "config" or msg == "settings" then
        print("|cff00ff00AH Sniper|r current settings:")
        print("  Min price:         " .. FormatMoneyPlain(AHSniper:GetSetting("minPrice")))
        print("  Min profit:        " .. FormatMoneyPlain(AHSniper:GetSetting("minProfit")))
        print("  Min profit margin: " .. FormatPct(AHSniper:GetSetting("minProfitPct")))
        print("  Min smuggle profit:" .. FormatMoneyPlain(AHSniper:GetSetting("minSmuggleProfit")))
        print("  Dump threshold:    " .. FormatPct(AHSniper:GetSetting("dumpThreshold")))
        print("  Smuggle margin:    " .. FormatPct(AHSniper:GetSetting("smuggleMargin")))
        print("  Max reset invest:  " .. FormatMoneyPlain(AHSniper:GetSetting("maxCornerInvestment")))
    elseif msg == "scan" then
        if AHSniper.Scanner then
            AHSniper.Scanner:TriggerScan()
        else
            print("|cff00ff00AH Sniper|r: Scanner not loaded.")
        end
    elseif msg == "debug" then
        local realm = AHSniper.realm
        print("|cff00ff00AH Sniper|r: === DEBUG ===")
        print("  Realm:    " .. (realm or "|cffdd3d3dnil — not yet initialized|r"))
        print("  Faction:  " .. (AHSniper.faction or "nil"))

        -- Migration status per realm
        local mig = AHSniperDB.auctionatorMigratedRealms
        if mig then
            local parts = {}
            for r, v in pairs(mig) do parts[#parts+1] = r .. "=" .. tostring(v) end
            print("  Migrated: " .. (#parts > 0 and table.concat(parts, "  |r|cffaaaaaa") or "(none)"))
        else
            print("  Migrated: |cffdd3d3dtable missing|r")
        end

        -- priceDB item counts with day-data breakdown
        local stats = AHSniper.GetPriceDBStats and AHSniper:GetPriceDBStats(realm)
        if stats and stats.total > 0 then
            print(string.format("  priceDB:  %d items  |cff3ddc3d%d 5+d|r  |cff99e65f%d 3-4d|r  |cffffd700%d 2d|r  |cffaaaaaa%d 1d|r  |cffdd3d3d%d empty|r",
                stats.total, stats.ready5 or 0, stats.ready3 or 0, stats.ready2 or 0, stats.thin1 or 0, stats.empty or 0))
            if stats.seedAvailable then
                print(string.format("  SeedData: %d scanned item match(es) have bundled history", stats.seedMatches or 0))
            end
            if ((stats.ready5 or 0) + (stats.ready3 or 0) + (stats.ready2 or 0)) == 0 and (stats.seedMatches or 0) == 0 then
                print("  |cffdd3d3dOnly one scan day is stored, so deal tables can be empty.|r")
                print("  |cffaaaaaa  Scan again on another day, or load AHSniperData history.|r")
            end
        else
            if stats and stats.seedAvailable then
                print("  priceDB:  |cffffd700no local scan data; bundled seed history is available|r")
            else
                print("  priceDB:  |cffdd3d3dno data for this realm/faction|r")
                print("  |cffaaaaaa  Either scan hasn't run yet, or realm key mismatch.|r")
            end
        end

        -- Deals counts (faction-specific via GetDeals())
        local d = GetDeals()
        if d then
            print(string.format("  Deals:    %d dumps  %d flips  %d smuggles  %d resets",
                d.dumps    and #d.dumps    or 0,
                d.flips    and #d.flips    or 0,
                d.smuggles and #d.smuggles or 0,
                d.resets   and #d.resets   or 0))
            if d.resell or d.vendor then
                print(string.format("  Resell:   %d  Vendor: %d",
                    d.resell and #d.resell or 0,
                    d.vendor and #d.vendor or 0))
            end
        else
            print("  Deals:    |cffdd3d3dnot computed yet — run a scan first|r")
        end

        -- Last scan timestamps per faction
        local ls = AHSniperDB.lastScan
        if ls and ls.time then
            local elapsed = time() - ls.time
            print(string.format("  LastScan: %s  %s  %ds ago", ls.realm or "?", ls.faction or "?", elapsed))
        else
            print("  LastScan: |cffdd3d3dnone — scan has not completed yet|r")
        end
        if AHSniperDB.lastScanByFaction then
            for f, t in pairs(AHSniperDB.lastScanByFaction) do
                print(string.format("  Faction %s: scanned %ds ago", f, time() - t))
            end
        end

        -- Auctionator key inspection — prints up to 5 keys so key-format mismatches are visible
        if AUCTIONATOR_PRICE_DATABASE then
            local aKeys, n = {}, 0
            for k in pairs(AUCTIONATOR_PRICE_DATABASE) do
                n = n + 1
                if n <= 5 then aKeys[#aKeys+1] = k end
            end
            print(string.format("  Auctionator: %d realm keys — first %d: %s",
                n, #aKeys, table.concat(aKeys, "  |cffaaaaaa|r")))
        else
            print("  Auctionator: |cffaaaaaa(not present — standalone scanner only)|r")
        end

    elseif msg == "help" then
        print("|cff00ff00AH Sniper|r commands:")
        print("  /sniper         Toggle the deals window")
        print("  /sniper scan    Manually trigger an AH scan")
        print("  /sniper report  Print deal summary to chat")
        print("  /sniper config  Show current settings")
        print("  /sniper debug   Diagnose data / empty tabs issues")
    else
        print("|cff00ff00AH Sniper|r: Unknown command. /sniper help for options.")
    end
end

---------------------------------------------------------------------------
-- Item tooltip price injection
---------------------------------------------------------------------------

local function GetLastScannedPrice(item)
    if not item then return nil end
    local latestDs, latestPrice = -1, nil
    if item.l then
        for ds, price in pairs(item.l) do
            local d = tonumber(ds) or -1
            if d > latestDs then latestDs = d; latestPrice = price end
        end
    end
    return latestPrice
end

GameTooltip:HookScript("OnTooltipSetItem", function(tooltip)
    local _, link = tooltip:GetItem()
    if not link then return end
    local itemID = tonumber(link:match("item:(%d+)"))
    if not itemID then return end

    local db = AHSniperDB and AHSniperDB.items
    if not db then return end

    -- Try plain key first, then suffix gear variants
    local item = db[tostring(itemID)]
    if not item then
        local prefix   = tostring(itemID) .. ":"
        local grPrefix = "gr:" .. tostring(itemID) .. ":"
        for k, v in pairs(db) do
            if k:sub(1, #prefix) == prefix or k:sub(1, #grPrefix) == grPrefix then
                item = v; break
            end
        end
    end
    if not item then return end

    local lastPrice             = GetLastScannedPrice(item)
    local weeklyAvg, weeklyCount = AHSniper.GetAvgPrice(item, 7)
    local monthlyAvg             = AHSniper.GetAvgPrice(item, 30)

    if not lastPrice and not weeklyAvg then return end

    tooltip:AddLine(" ")
    tooltip:AddLine("|cff88aaffAH Sniper|r")

    if lastPrice then
        tooltip:AddDoubleLine("Last Scan:", FormatMoney(lastPrice), 0.7, 0.7, 0.7, 1, 0.82, 0.2)
    end
    if weeklyAvg then
        tooltip:AddDoubleLine("7-day Avg:", FormatMoney(weeklyAvg), 0.7, 0.7, 0.7, 0.75, 0.75, 0.85)
    end
    if monthlyAvg then
        tooltip:AddDoubleLine("30-day Avg:", FormatMoney(monthlyAvg), 0.7, 0.7, 0.7, 0.55, 0.55, 0.65)
    end

    -- vs weekly avg: green>=20% below, orange 10-20% below/above, red>=20% above
    if lastPrice and weeklyAvg and weeklyAvg > 0 then
        local diff = (lastPrice - weeklyAvg) / weeklyAvg
        local label, r, g, b
        if diff <= -0.20 then
            label = string.format("%.0f%% below avg — likely underpriced", math.abs(diff) * 100)
            r, g, b = 0.24, 0.86, 0.24
        elseif diff <= -0.10 then
            label = string.format("%.0f%% below avg", math.abs(diff) * 100)
            r, g, b = 1.0, 0.60, 0.10
        elseif diff >= 0.20 then
            label = string.format("%.0f%% above avg — likely overpriced", diff * 100)
            r, g, b = 0.86, 0.24, 0.24
        elseif diff >= 0.10 then
            label = string.format("%.0f%% above avg", diff * 100)
            r, g, b = 1.0, 0.60, 0.10
        else
            label = string.format("~%.0f%% from avg — fair price", math.abs(diff) * 100)
            r, g, b = 0.65, 0.65, 0.65
        end
        tooltip:AddLine(label, r, g, b)
    end

    -- Trend direction: is the weekly avg moving away from the monthly baseline?
    if weeklyAvg and monthlyAvg and monthlyAvg > 0 then
        local drift = (weeklyAvg - monthlyAvg) / monthlyAvg
        if drift <= -0.10 then
            tooltip:AddLine("Trending down (cheaper this week)", 0.24, 0.86, 0.24)
        elseif drift >= 0.10 then
            tooltip:AddLine("Trending up (more expensive this week)", 0.86, 0.24, 0.24)
        end
    end

    if weeklyCount and weeklyCount > 0 then
        tooltip:AddLine(string.format("|cff555566%d scan day%s of data|r",
            weeklyCount, weeklyCount == 1 and "" or "s"))
    end
end)

---------------------------------------------------------------------------
-- Init on load
---------------------------------------------------------------------------

SetMainTabActive(1)
tab1Frame:Show()
tab3Frame:Hide()

