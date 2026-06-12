AHSniper.Algorithm = {}

local SCAN_DAY_0    = time({year=2020, month=1, day=1, hour=0})  -- matches Auctionator's epoch exactly

local RISK_WEIGHTS = { [0] = 2.0, [1] = 1.5, [2] = 1.0, [3] = 0.8, [4] = 0.5, [5] = 0.25 }
local TREND_BONUS = { up = 1.2, stable = 1.0, down = 0.7, ["?"] = 0.9 }
local STALE_PENALTY = { [0] = 1.0, [1] = 0.9, [2] = 0.7 }

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function GetScanDay()
    return math.floor((time() - SCAN_DAY_0) / 86400)
end

local function GetScanWeek()
    return math.floor(GetScanDay() / 7)
end

local function GetScanMonth()
    return math.floor(GetScanDay() / 30)
end

local function GetRawPrices(item, days)
    local today = GetScanDay()
    local prices = {}
    for d = today - days + 1, today do
        local ds = tostring(d)
        local price = (item.l and item.l[ds]) or (item.h and item.h[ds])
        if price then prices[#prices + 1] = price end
    end
    return prices
end

-- Tiered gap threshold based on price level:
--   < 100g  → 2.5x (cheap items, re-listers often spike 5-10x)
--   100-400g → 2.0x (mid items, 2x jump is suspicious)
--   > 400g  → 1.5x (expensive items, even 1.5x jump is likely a re-lister)
local function GetGapThreshold(price_copper)
    if price_copper > 4000000 then      -- > 400g
        return 1.5
    elseif price_copper > 1000000 then  -- > 100g
        return 1.5
    elseif price_copper > 300000 then   -- > 30g
        return 1.65
    else                                -- <= 30g
        return 2.5
    end
end

-- GetAvgPrice: tiered gap-detection average
-- Sorts prices, finds the first gap exceeding the tier threshold
-- Everything above that gap is a re-lister spike — ignored
-- e.g. Flask [40,40,52,417,444,510,630,643]: 52→417 is 8x (threshold 2.5x) → avg 44g
-- e.g. Recipe Flask Titans [275-295,850,920]: 295→850 is 2.88x (threshold 2.0x) → avg 285g
-- e.g. Nightfall [1400,1450,1480,1500,1800]: no gap exceeds 1.5x → avg 1526g
local function GetAvgPrice(item, days)
    local prices = GetRawPrices(item, days)
    local rawCount = #prices
    if rawCount == 0 then return nil, 0, 0 end
    table.sort(prices)

    -- Low prices are real sellers; high prices are manipulators hoping for a fool.
    -- We only remove high-side spikes — low prices are always kept as the true floor.
    local floor = 1

    -- High-side spike detection: everything above the first large upward gap is a
    -- re-lister outlier. Run this on the post-floor slice.
    local cutoff = rawCount
    for i = floor, rawCount - 1 do
        local threshold = GetGapThreshold(prices[i])
        if prices[i + 1] >= prices[i] * threshold then
            cutoff = i
            break
        end
    end

    local total = 0
    for i = floor, cutoff do total = total + prices[i] end
    local cleanCount = cutoff - floor + 1
    -- Returns: gap-detected avg, clean price count (confidence), total raw price count (data sufficiency)
    return math.floor(total / cleanCount), cleanCount, rawCount
end

local GetFloorPrice = GetAvgPrice  -- same algorithm for both
AHSniper.GetAvgPrice = GetAvgPrice  -- exposed for tooltip hook in UI.lua

-- GetBestAvg: returns the most confident average price available.
-- Prefers a 30-day window (>= 20 raw data points = roughly 3 scans/week for a month),
-- falls back to 14-day (>= 10 raw days), then to 7-day.
-- Returns: avg, cleanDays, rawDays, windowDays
local function GetBestAvg(item)
    local a30, a30d, r30 = GetAvgPrice(item, 30)
    if a30 and r30 >= 20 then return a30, a30d, r30, 30 end
    local a14, a14d, r14 = GetAvgPrice(item, 14)
    if a14 and r14 >= 10 then return a14, a14d, r14, 14 end
    local a7, a7d, r7 = GetAvgPrice(item, 7)
    return a7, a7d, r7, 7
end

-- GetConsecutiveStreak: counts how many of the most recent consecutive scanned days
-- had prices within `tolerance` (default 8%) of each other.
-- Days with no scan data are skipped; a divergent scanned price ends the streak.
-- Returns: streakLength, streakAvg
local function GetConsecutiveStreak(item, maxDays, tolerance)
    tolerance = tolerance or 0.08
    maxDays   = maxDays   or 14
    local today  = GetScanDay()
    local prices = {}
    for d = today, today - maxDays + 1, -1 do
        local ds    = tostring(d)
        local price = (item.l and item.l[ds]) or (item.h and item.h[ds])
        if price then prices[#prices + 1] = price end
    end
    if #prices == 0 then return 0, nil  end
    if #prices == 1 then return 1, prices[1] end
    local anchor = prices[1]
    local total  = anchor
    local count  = 1
    for i = 2, #prices do
        if math.abs(prices[i] - anchor) / anchor <= tolerance then
            count  = count + 1
            total  = total + prices[i]
            anchor = total / count
        else
            break
        end
    end
    return count, math.floor(total / count)
end

-- GetWeeklyBreakdown: splits the last 30 days into 4 weekly gap-detected averages.
-- Used to confirm whether a 30-day average reflects a stable market or a trending one.
-- Returns: weekAvgs ([1]=most recent week), accuracyLabel, spread
-- accuracyLabel: "confirmed" | "likely" | "drifting" | "volatile" | "insufficient"
-- spread: max_week_avg / min_week_avg  (1.0 = perfectly stable across all 4 weeks)
local function GetWeeklyBreakdown(item)
    local today    = GetScanDay()
    local weekAvgs = {}
    for w = 0, 3 do
        local weekEnd   = today - w * 7
        local weekStart = weekEnd - 6
        local prices    = {}
        for d = weekStart, weekEnd do
            local ds    = tostring(d)
            local price = (item.l and item.l[ds]) or (item.h and item.h[ds])
            if price then prices[#prices + 1] = price end
        end
        if #prices >= 2 then
            table.sort(prices)
            local cutoff = #prices
            for i = 1, #prices - 1 do
                if prices[i + 1] >= prices[i] * GetGapThreshold(prices[i]) then
                    cutoff = i
                    break
                end
            end
            local total = 0
            for i = 1, cutoff do total = total + prices[i] end
            weekAvgs[w + 1] = math.floor(total / cutoff)
        else
            weekAvgs[w + 1] = false
        end
    end
    local filled = {}
    for _, v in ipairs(weekAvgs) do
        if v then filled[#filled + 1] = v end
    end
    if #filled < 3 then return weekAvgs, "insufficient", nil end
    local minA, maxA = filled[1], filled[1]
    for _, v in ipairs(filled) do
        if v < minA then minA = v end
        if v > maxA then maxA = v end
    end
    local spread = maxA / minA
    local label
    if     spread <= 1.10 then label = "confirmed"
    elseif spread <= 1.20 then label = "likely"
    elseif spread <= 1.35 then label = "drifting"
    else                       label = "volatile"
    end
    return weekAvgs, label, spread
end

-- GetWeeklyAvg: returns gap-detected average across the last numWeeks weekly rollup buckets.
-- Reads item.w[weekStr] values written by Scanner.lua's SetPrice.
-- Returns: avg price (or nil), number of weeks with data
local function GetWeeklyAvg(item, numWeeks)
    numWeeks = numWeeks or 12
    if not item.w then return nil, 0 end
    local week = GetScanWeek()
    local total, count = 0, 0
    for w = week - numWeeks + 1, week do
        local ws = tostring(w)
        if item.w[ws] then
            total = total + item.w[ws]
            count = count + 1
        end
    end
    if count == 0 then return nil, 0 end
    return math.floor(total / count), count
end

-- GetMonthlyAvg: returns average across the last numMonths monthly rollup buckets.
-- Reads item.mo[monthStr] values written by Scanner.lua's SetPrice.
-- Returns: avg price (or nil), number of months with data
local function GetMonthlyAvg(item, numMonths)
    numMonths = numMonths or 12
    if not item.mo then return nil, 0 end
    local month = GetScanMonth()
    local total, count = 0, 0
    for m = month - numMonths + 1, month do
        local ms = tostring(m)
        if item.mo[ms] then
            total = total + item.mo[ms]
            count = count + 1
        end
    end
    if count == 0 then return nil, 0 end
    return math.floor(total / count), count
end

local function GetAvgQuantity(item, days)
    if not item.a then return nil, 0 end
    local today = GetScanDay()
    local total, count = 0, 0
    for d = today - days + 1, today do
        local ds = tostring(d)
        if item.a[ds] then
            total = total + item.a[ds]
            count = count + 1
        end
    end
    if count == 0 then return nil, 0 end
    return math.floor(total / count), count
end

-- GetQtyVelocityFactor: detects whether stock is actively draining (demand
-- outpacing supply) or building up (items not moving).
--
-- Compares a short-term window (last 7 days) against the best available
-- long-term baseline (30d preferred, 14d fallback, 7d last resort).
-- Excludes today from all averages so we're comparing historical trend
-- against the current snapshot rather than mixing the two.
--
-- Returns: factor multiplier, label string
--   "draining" 1.35x  velocity < -30% AND today < recent×0.70  (stock draining fast AND thinner today)
--   "selling"  1.20x  velocity < -15%                           (clear multi-period decline)
--   "mild"     1.10x  velocity <  -5%                           (gentle decline)
--   "stable"   1.00x  no clear direction
--   "building" 0.90x  velocity >  15%                           (stock accumulating)
--   "flooding" 0.80x  velocity >  30%                           (heavy buildup, market not moving)
--   "?"        1.00x  insufficient data
local function GetQtyVelocityFactor(item, currentQty)
    if not item.a or not currentQty then return 1.0, "?" end

    local today = GetScanDay()

    -- Average qty over a window, explicitly excluding today (today = currentQty)
    local function avgQtyWindow(days)
        local total, count = 0, 0
        for d = today - days, today - 1 do
            local v = item.a[tostring(d)]
            if v then total = total + v; count = count + 1 end
        end
        if count == 0 then return nil, 0 end
        return math.floor(total / count), count
    end

    local long30, n30 = avgQtyWindow(30)
    local mid14,  n14 = avgQtyWindow(14)
    local short7, n7  = avgQtyWindow(7)

    -- Pick the deepest reliable baseline
    local baseline
    if     n30 >= 8 then baseline = long30
    elseif n14 >= 5 then baseline = mid14
    elseif n7  >= 3 then baseline = short7
    else                 return 1.0, "?"
    end
    if not baseline or baseline == 0 then return 1.0, "?" end

    -- Recent window: prefer 7d, fall back to 14d
    local recent = (n7 >= 2 and short7) or (n14 >= 3 and mid14)
    if not recent then return 1.0, "?" end

    -- velocity < 0  → stock declining  → items are selling  → bullish
    -- velocity > 0  → stock growing    → items sitting       → bearish
    local velocity = (recent - baseline) / baseline

    -- Extra check: is today even thinner than the recent short avg?
    local todayThin = currentQty < (recent * 0.70)

    if     velocity < -0.30 and todayThin then return 1.35, "draining"
    elseif velocity < -0.15               then return 1.20, "selling"
    elseif velocity < -0.05               then return 1.10, "mild"
    elseif velocity >  0.30               then return 0.80, "flooding"
    elseif velocity >  0.15               then return 0.90, "building"
    else                                       return 1.00, "stable"
    end
end

local function GetDaysWithData(item)
    local count = 0
    if item.h then
        for _ in pairs(item.h) do count = count + 1 end
    end
    return count
end

local function GetCurrentQuantity(item)
    if not item.a then return nil end
    return item.a[tostring(GetScanDay())]
end

local function GetTrend(item)
    local today = GetScanDay()
    local points = {}
    for d = today - 6, today do
        local ds = tostring(d)
        local price = (item.l and item.l[ds]) or (item.h and item.h[ds])
        if price then
            points[#points + 1] = { day = d, price = price }
        end
    end

    if #points < 3 then return "?" end

    table.sort(points, function(a, b) return a.day < b.day end)

    local mid = math.floor(#points / 2)
    local olderTotal, recentTotal = 0, 0

    for i = 1, mid do olderTotal = olderTotal + points[i].price end
    for i = mid + 1, #points do recentTotal = recentTotal + points[i].price end

    local olderAvg = olderTotal / mid
    local recentAvg = recentTotal / (#points - mid)
    local change = (recentAvg - olderAvg) / olderAvg

    if change > 0.10 then return "up"
    elseif change < -0.10 then return "down"
    else return "stable"
    end
end

local function GetLastScanDay(db)
    if not db then return nil end
    local latest = 0
    local checked = 0
    for _, item in pairs(db) do
        if type(item) == "table" and item.h then
            for day in pairs(item.h) do
                local d = tonumber(day)
                if d and d > latest then latest = d end
            end
            checked = checked + 1
            if checked >= 50 then break end
        end
    end
    if latest == 0 then return nil end
    return latest
end

---------------------------------------------------------------------------
-- Per-item analysis
---------------------------------------------------------------------------

local function GetItemName(dbKey)
    local id = tonumber(dbKey)
    if not id then return nil end
    local name = GetItemInfo(id)
    if not name then
        local ok, n = pcall(C_Item.GetItemInfoInstant, id)
        if ok and n then name = n end
    end
    return name
end

local function GetItemQuality(dbKey)
    local id = tonumber(dbKey)
    if not id then return nil end
    local _, _, quality = GetItemInfo(id)
    return quality
end

-- Returns quality and maxStack together to avoid double GetItemInfo calls.
-- maxStack == 1  → non-stackable (gear / BoE)
-- maxStack  > 1  → stackable (material, consumable, reagent)
local function GetItemTypeInfo(dbKey)
    local id = tonumber(dbKey)
    if not id then return nil, nil end
    local _, _, quality, _, _, _, _, maxStack = GetItemInfo(id)
    return quality, maxStack
end

-- Returns a supply multiplier to fold into deal scores.
--
-- Gear (maxStack == 1): quality-aware absolute thresholds.
--   Epic  → <2 best, 3-5 good, 6-10 normal, 10+ flooded
--   Rare  → <5 best, 6-10 good, 11-20 normal, 20+ flooded
--   Unc.  → <10 best, 11-25 normal, 26-50 soft penalty, 50+ flooded
--   Common→ <20 slight bonus, 20-50 normal, 50+ penalty
--
-- Stackables (maxStack > 1): ratio vs. 7-day avg.
--   < 30% of avg  → very thin supply, strong signal
--   30–60%        → below normal
--   60–120%       → normal
--   120%+         → flooding
local function GetSupplyFactor(dbKey, currentQty, avgQty)
    if not currentQty then return 1.0 end

    local quality, maxStack = GetItemTypeInfo(dbKey)

    -- Stackable: ratio-based (absolute numbers are meaningless for mats)
    if maxStack and maxStack > 1 then
        if not avgQty or avgQty == 0 then return 1.0 end
        local ratio = currentQty / avgQty
        if     ratio < 0.30 then return 1.30
        elseif ratio < 0.60 then return 1.15
        elseif ratio < 1.20 then return 1.00
        else                     return 0.85
        end
    end

    -- Non-stackable gear/BoE: quality-aware absolute thresholds.
    -- Boosts (>1.0) only apply when stock is ALSO below 70% of the 7-day avg,
    -- so an item that normally has 3 in stock doesn't get a false thin-market boost.
    -- If no history yet, give benefit of the doubt and apply the boost.
    local thinVsHistory = (not avgQty) or (avgQty == 0) or (currentQty < avgQty * 0.70)
    local q = quality or 2

    if q >= 4 then          -- Epic: <2 thin, 2-5 good, 6-10 normal, 10+ flooded
        if     currentQty <  2 then return thinVsHistory and 1.40 or 1.00
        elseif currentQty <= 5 then return thinVsHistory and 1.20 or 1.00
        elseif currentQty <= 10 then return 1.00
        else                        return 0.80
        end
    elseif q == 3 then      -- Rare: <2 thin, 2-5 below avg, 6-15 normal, 15+ flooded
        if     currentQty <  2 then return thinVsHistory and 1.30 or 1.00
        elseif currentQty <= 5 then return thinVsHistory and 1.10 or 1.00
        elseif currentQty <= 15 then return 1.00
        else                        return 0.80
        end
    elseif q == 2 then      -- Uncommon
        if     currentQty < 10 then return thinVsHistory and 1.20 or 1.00
        elseif currentQty <= 25 then return 1.00
        elseif currentQty <= 50 then return 0.90
        else                        return 0.75
        end
    else                    -- Common
        if     currentQty < 20 then return thinVsHistory and 1.10 or 1.00
        elseif currentQty <= 50 then return 1.00
        else                        return 0.85
        end
    end
end

local function AnalyzeItem(dbKey, item, otherDB, faction, results, otherStaleDays)
    if type(item) ~= "table" or not item.h then return end
    if not item.m or item.m == 0 then return end

    local daysWithData = GetDaysWithData(item)
    if daysWithData < 1 then return end

    local itemName = GetItemName(dbKey)
    -- Skip grey (quality 0) items — vendor trash, never worth AH trading
    local quality = GetItemQuality(dbKey)
    if quality ~= nil and quality == 0 then return end

    -- Check vendor status from VendorDB
    local numericId = tonumber(dbKey) or tonumber(dbKey:match("^gr:(%d+)"))
    local vendorType = AHSniperVendorDB and numericId and AHSniperVendorDB[numericId]
    -- vendorType: nil=not vendor, 1=regular vendor, 2=limited supply

    local minPrice = AHSniper:GetSetting("minPrice")
    local minProfit = AHSniper:GetSetting("minProfit")
    local minProfitPct = AHSniper:GetSetting("minProfitPct")

    local avg7,  avg7Days,  raw7Days  = GetAvgPrice(item, 7)
    if not avg7 or avg7 < minPrice then return end

    local avg14, avg14Days, raw14Days = GetAvgPrice(item, 14)
    local avg30, avg30Days, raw30Days = GetAvgPrice(item, 30)
    local avg3,  avg3Days,  raw3Days  = GetAvgPrice(item, 3)

    -- Weekly aggregate: average of weekly rollup buckets written by SetPrice.
    -- weeklyCount >= 12 means 12+ weeks of price history — most stable reference available.
    local weeklyAvg, weeklyCount = GetWeeklyAvg(item)

    -- Best reference price: Established (12+ weekly avgs) > monthly (30d/20pts) > 14d > 7d.
    local refAvg, refAvgDays, refRaw, refWindow
    if weeklyAvg and weeklyCount >= 12 then
        -- 12 weeks * 7 days/week = 84-day effective window; full weeklyCount means 100% fill
        refAvg, refAvgDays, refRaw, refWindow = weeklyAvg, 84, weeklyCount, 84
    elseif avg30 and raw30Days >= 20 then
        refAvg, refAvgDays, refRaw, refWindow = avg30, avg30Days, raw30Days, 30
    elseif avg14 and raw14Days >= 10 then
        refAvg, refAvgDays, refRaw, refWindow = avg14, avg14Days, raw14Days, 14
    else
        refAvg, refAvgDays, refRaw, refWindow = avg7, avg7Days, raw7Days, 7
    end
    local refConf = refAvgDays / refWindow  -- confidence ratio, 0 to 1

    -- Consecutive price streak: how many of the most recent scanned days had
    -- prices within 8% of each other.  4+ days qualifies for "Solid" even with
    -- fewer total raw days; longer streaks boost scores across all deal types.
    local streak, streakAvg = GetConsecutiveStreak(item, 14)
    local streakBonus = (streak >= 6 and 1.20)
                     or (streak >= 4 and 1.10)
                     or (streak >= 3 and 1.05)
                     or 1.0

    local avgQty7 = GetAvgQuantity(item, 7)
    local currentQty = GetCurrentQuantity(item)
    local supplyFactor = GetSupplyFactor(dbKey, currentQty, avgQty7)
    local qtyVelocityFactor, qtyTrend = GetQtyVelocityFactor(item, currentQty)
    local currentPrice = item.m
    local trend = GetTrend(item)
    local trendBonus = TREND_BONUS[trend] or 0.9

    -- 1. Dump Alert
    -- Uses the best available reference price: Established > monthly > 14-day > 7-day.
    if AHSniper:GetSetting("enableDumpAlerts") and refRaw >= 5 then
        local threshold = AHSniper:GetSetting("dumpThreshold")
        if currentPrice < refAvg * threshold then
            local profit = refAvg - currentPrice
            if profit >= minProfit and (profit / currentPrice) >= minProfitPct then
                local qty = currentQty or 1
                local score = profit * refConf * trendBonus * streakBonus * supplyFactor * qtyVelocityFactor
                -- Derive risk tier from the reference window used
                local dumpRiskTier, dumpRiskLabel
                if weeklyAvg and weeklyCount >= 12 then
                    dumpRiskTier, dumpRiskLabel = 0, "Established"
                elseif refWindow == 30 then
                    dumpRiskTier, dumpRiskLabel = 1, "Confirmed"
                elseif refWindow == 14 then
                    dumpRiskTier, dumpRiskLabel = 2, "Safe Bet"
                else
                    dumpRiskTier, dumpRiskLabel = 3, "Solid"
                end
                table.insert(results.dumps, {
                    dbKey = dbKey,
                    name = itemName,
                    currentPrice = currentPrice,
                    avgPrice = refAvg,
                    avg30 = avg30,
                    profit = profit,
                    buyAllProfit = profit * qty,
                    discount = 1 - (currentPrice / refAvg),
                    quantity = currentQty,
                    avgQty = avgQty7,
                    supplyFactor = supplyFactor,
                    qtyTrend = qtyTrend,
                    dataDays = refAvgDays,
                    trend = trend,
                    streak = streak,
                    score = score,
                    riskTier = dumpRiskTier,
                    riskLabel = dumpRiskLabel,
                })
            end
        end
    end

    -- 2. Cross-Faction Smuggle
    if otherDB and AHSniper:GetSetting("enableSmuggleAlerts") then
        local otherItem = otherDB[dbKey]
        if otherItem and type(otherItem) == "table" and otherItem.m and otherItem.m > 0 then
            -- Wrap in repeat...until true: early exits use break, not return,
            -- so flip and reset sections below still run for every item.
            repeat
                local margin = AHSniper:GetSetting("smuggleMargin")
                local minSmuggle = AHSniper:GetSetting("minSmuggleProfit")

                local otherBest, otherBestDays = GetBestAvg(otherItem)
                if not otherBest or otherBestDays < 2 then break end

                local myBest, myBestDays, _, myBestWindow = GetBestAvg(item)
                if not myBest then break end

                local myAvg    = myBest
                local otherAvg = otherBest

                local allianceAvg, hordeAvg
                if faction == "Alliance" then
                    allianceAvg = myAvg
                    hordeAvg    = otherAvg
                else
                    allianceAvg = otherAvg
                    hordeAvg    = myAvg
                end

                local allianceCurrent = (faction == "Alliance") and currentPrice or otherItem.m
                local hordeCurrent    = (faction == "Horde")    and currentPrice or otherItem.m

                local buyAvg   = math.min(allianceAvg, hordeAvg)
                local sellAvg  = math.max(allianceAvg, hordeAvg)
                local buyFaction  = (buyAvg == allianceAvg) and "Alliance" or "Horde"
                local sellFaction = (buyFaction == "Alliance") and "Horde" or "Alliance"

                local netProfit = math.floor(sellAvg * 0.95) - buyAvg
                local buyCurrentPrice = (buyFaction == "Alliance") and allianceCurrent or hordeCurrent

                local buyQty
                if buyFaction == faction then
                    buyQty = currentQty
                else
                    local otherQty = otherItem.a and otherItem.a[tostring(GetScanDay())]
                    buyQty = otherQty
                end

                if not buyQty or buyQty == 0 then break end
                if sellAvg <= buyAvg * (1 + margin) then break end
                if netProfit > buyAvg * 50 then break end

                if netProfit >= minSmuggle and (netProfit / buyAvg) >= minProfitPct then
                    local dataConf = myBestDays / (myBestWindow or 7)
                    local stalePen = STALE_PENALTY[otherStaleDays] or 0.5
                    local score = netProfit * dataConf * stalePen * trendBonus * streakBonus * supplyFactor * qtyVelocityFactor

                    local buyItem   = (buyFaction == faction) and item or otherItem
                    local avgWeekly = (GetAvgPrice(buyItem, 7))
                    local buyAvg30  = (GetAvgPrice(buyItem, 30))

                    table.insert(results.smuggles, {
                        dbKey           = dbKey,
                        name            = itemName,
                        alliancePrice   = allianceAvg,
                        hordePrice      = hordeAvg,
                        buyPrice        = buyAvg,
                        sellPrice       = sellAvg,
                        allianceCurrent = allianceCurrent,
                        hordeCurrent    = hordeCurrent,
                        buyCurrentPrice = buyCurrentPrice,
                        avgWeekly       = avgWeekly,
                        avg30           = buyAvg30,
                        profit          = netProfit,
                        buyFaction      = buyFaction,
                        sellFaction     = sellFaction,
                        margin          = (sellAvg - buyAvg) / buyAvg,
                        quantity        = buyQty,
                        dataDays        = avg7Days,
                        staleDays       = otherStaleDays,
                        trend           = trend,
                        score           = score,
                    })
                end
            until true
        end
    end

    -- 3. Same-Faction Flip
    if AHSniper:GetSetting("enableFlipAlerts") then
        local flip = nil
        local qty = currentQty or 1

        if weeklyAvg and weeklyCount >= 12 and currentPrice < weeklyAvg * 0.85 and avgQty7 and avgQty7 >= 5 then
            -- Tier 0: Established — 12+ weeks of price history, most reliable reference
            local profit = math.floor(weeklyAvg * 0.95) - currentPrice
            if profit >= minProfit and (profit / currentPrice) >= minProfitPct then
                local score = profit * RISK_WEIGHTS[0] * trendBonus * streakBonus * supplyFactor * qtyVelocityFactor
                flip = {
                    dbKey = dbKey, name = itemName, currentPrice = currentPrice, targetPrice = weeklyAvg,
                    avg30 = avg30,
                    profit = profit, buyAllProfit = profit * qty,
                    discount = 1 - (currentPrice / weeklyAvg),
                    quantity = currentQty, avgQty = avgQty7, supplyFactor = supplyFactor,
                    qtyTrend = qtyTrend,
                    dataDays = weeklyCount,
                    riskTier = 0, riskLabel = "Established",
                    streak = streak,
                    trend = trend, score = score,
                }
            end
        elseif avg30 and raw30Days >= 20 and currentPrice < avg30 * 0.70 and avgQty7 and avgQty7 >= 5 then
            -- Tier 1: Confirmed / Monthly Avg — 30d of scan data with weekly consistency check
            local _, weekLabel, _ = GetWeeklyBreakdown(item)
            local isConfirmed = weekLabel == "confirmed" or weekLabel == "likely"
            local weekBonus   = (weekLabel == "confirmed") and 1.20
                             or (weekLabel == "likely")    and 1.10
                             or 1.0
            local profit = math.floor(avg30 * 0.95) - currentPrice
            if profit >= minProfit and (profit / currentPrice) >= minProfitPct then
                local dataConf = avg30Days / 30
                local score = profit * RISK_WEIGHTS[1] * dataConf * trendBonus * weekBonus * streakBonus * supplyFactor * qtyVelocityFactor
                flip = {
                    dbKey = dbKey, name = itemName, currentPrice = currentPrice, targetPrice = avg30,
                    avg30 = avg30,
                    profit = profit, buyAllProfit = profit * qty,
                    discount = 1 - (currentPrice / avg30),
                    quantity = currentQty, avgQty = avgQty7, supplyFactor = supplyFactor,
                    qtyTrend = qtyTrend,
                    dataDays = avg30Days,
                    riskTier = 1, riskLabel = isConfirmed and "Confirmed" or "Monthly Avg",
                    weeklyLabel = weekLabel,
                    streak = streak,
                    trend = trend, score = score,
                }
            end
        elseif avg14 and raw14Days >= 10 and currentPrice < avg14 * 0.70 and avgQty7 and avgQty7 >= 5 then
            -- Tier 2: Safe Bet — 14d of scan data
            local profit = math.floor(avg14 * 0.95) - currentPrice
            if profit >= minProfit and (profit / currentPrice) >= minProfitPct then
                local dataConf = avg14Days / 14
                local score = profit * RISK_WEIGHTS[2] * dataConf * trendBonus * streakBonus * supplyFactor * qtyVelocityFactor
                flip = {
                    dbKey = dbKey, name = itemName, currentPrice = currentPrice, targetPrice = avg14,
                    avg30 = avg30,
                    profit = profit, buyAllProfit = profit * qty,
                    discount = 1 - (currentPrice / avg14),
                    quantity = currentQty, avgQty = avgQty7, supplyFactor = supplyFactor,
                    qtyTrend = qtyTrend,
                    dataDays = avg14Days,
                    riskTier = 2, riskLabel = "Safe Bet",
                    streak = streak,
                    trend = trend, score = score,
                }
            end
        elseif avg7 and (raw7Days >= 5 or streak >= 3) and currentPrice < avg7 * 0.80 then
            -- Tier 3: Solid — qualifies via 5+ raw days OR 3+ consecutive same-price days
            local profit = math.floor(avg7 * 0.95) - currentPrice
            if profit >= minProfit and (profit / currentPrice) >= minProfitPct then
                local dataConf = math.max(avg7Days, streak) / 7
                local score = profit * RISK_WEIGHTS[3] * dataConf * trendBonus * streakBonus * supplyFactor * qtyVelocityFactor
                flip = {
                    dbKey = dbKey, name = itemName, currentPrice = currentPrice, targetPrice = avg7,
                    avg30 = avg30,
                    profit = profit, buyAllProfit = profit * qty,
                    discount = 1 - (currentPrice / avg7),
                    quantity = currentQty, avgQty = avgQty7, supplyFactor = supplyFactor,
                    qtyTrend = qtyTrend,
                    dataDays = math.max(avg7Days, streak),
                    riskTier = 3, riskLabel = "Solid",
                    streak = streak,
                    trend = trend, score = score,
                }
            end
        elseif avg7 and raw7Days >= 4 and currentPrice < avg7 * 0.85 then
            -- Tier 4: Spec — limited data, needs 4+ days
            local profit = math.floor(avg7 * 0.95) - currentPrice
            if profit >= minProfit and (profit / currentPrice) >= minProfitPct then
                local dataConf = avg7Days / 7
                local score = profit * RISK_WEIGHTS[4] * dataConf * trendBonus * streakBonus * supplyFactor * qtyVelocityFactor
                flip = {
                    dbKey = dbKey, name = itemName, currentPrice = currentPrice, targetPrice = avg7,
                    avg30 = avg30,
                    profit = profit, buyAllProfit = profit * qty,
                    discount = 1 - (currentPrice / avg7),
                    quantity = currentQty, avgQty = avgQty7, supplyFactor = supplyFactor,
                    qtyTrend = qtyTrend,
                    dataDays = avg7Days,
                    riskTier = 4, riskLabel = "Spec",
                    streak = streak,
                    trend = trend, score = score,
                }
            end
        elseif avg3 and raw3Days >= 2 and currentPrice < avg3 * 0.90 then
            -- Tier 5: Risky — minimal data, 2-3 days only
            local profit = math.floor(avg3 * 0.95) - currentPrice
            if profit >= minProfit and (profit / currentPrice) >= minProfitPct then
                local dataConf = avg3Days / 3
                local score = profit * RISK_WEIGHTS[5] * dataConf * trendBonus * streakBonus * supplyFactor * qtyVelocityFactor
                flip = {
                    dbKey = dbKey, name = itemName, currentPrice = currentPrice, targetPrice = avg3,
                    avg30 = avg30,
                    profit = profit, buyAllProfit = profit * qty,
                    discount = 1 - (currentPrice / avg3),
                    quantity = currentQty, avgQty = avgQty7, supplyFactor = supplyFactor,
                    qtyTrend = qtyTrend,
                    dataDays = avg3Days,
                    riskTier = 5, riskLabel = "Risky",
                    streak = streak,
                    trend = trend, score = score,
                }
            end
        end

        if flip then table.insert(results.flips, flip) end
    end

    -- 4. Market Reset
    if AHSniper:GetSetting("enableResetAlerts") and refRaw >= 5 then
        local maxInvestment = AHSniper:GetSetting("maxCornerInvestment")
        -- Minimum avg price of 20g for resets — filters vendor trash like Copper Rod
        if refAvg < 200000 then return end
        if avgQty7 and currentQty and avgQty7 > 0 and currentQty > 0 then
            local supplyRatio = currentQty / avgQty7
            if supplyRatio < 0.30 and refAvg then
                local investment = currentPrice * currentQty
                if investment > 0 and investment <= maxInvestment then
                    local potentialValue = math.floor(refAvg * currentQty * 0.95)
                    local potentialProfit = potentialValue - investment
                    local profitPct = potentialProfit / investment
                    if profitPct > 0.50 and potentialProfit >= minProfit then
                        local score = potentialProfit * 0.6 * refConf * trendBonus * streakBonus * qtyVelocityFactor
                        table.insert(results.resets, {
                            dbKey = dbKey,
                            name = itemName,
                            currentPrice = currentPrice,
                            avgPrice = refAvg,
                            currentSupply = currentQty,
                            avgSupply = avgQty7,
                            investment = investment,
                            potentialProfit = potentialProfit,
                            profitPct = profitPct,
                            dataDays = refAvgDays,
                            trend = trend,
                            score = score,
                        })
                    end
                end
            end
        end
    end
end

---------------------------------------------------------------------------
-- Entry point
---------------------------------------------------------------------------

function AHSniper.Algorithm:Analyze(currentDB, otherDB, faction)
    local results = {
        dumps    = {},
        smuggles = {},
        flips    = {},
        resets   = {},
        resell   = {},  -- combined dumps + flips (non-vendor) for Tab 1
        vendor   = {},  -- vendor items (regular + limited supply) for Tab 3
    }

    local otherStaleDays
    if otherDB then
        local otherLastScan = GetLastScanDay(otherDB)
        if otherLastScan then
            otherStaleDays = GetScanDay() - otherLastScan
        end
    end

    for dbKey, item in pairs(currentDB) do
        AnalyzeItem(dbKey, item, otherDB, faction, results, otherStaleDays)
    end

    local scoreSort = function(a, b) return a.score > b.score end
    table.sort(results.dumps, scoreSort)
    table.sort(results.smuggles, scoreSort)
    table.sort(results.flips, scoreSort)
    table.sort(results.resets, scoreSort)

    -- Build combined lists, routing vendor items to their own tab
    local function makeResellEntry(d, avgPrice, dealType)
        local numId = tonumber(d.dbKey) or tonumber(tostring(d.dbKey):match("^gr:(%d+)"))
        local vType = AHSniperVendorDB and numId and AHSniperVendorDB[numId]
        -- Weekly avg: gap-filtered average of the last 7 days of scan data
        local item       = currentDB[d.dbKey]
        local avgWeekly  = item and (GetAvgPrice(item, 7))
        local qty        = d.quantity or 1
        local entry = {
            dbKey        = d.dbKey,
            name         = d.name,
            quality      = d.quality,
            currentPrice = d.currentPrice,
            avgPrice     = avgPrice,
            avg30        = d.avg30,
            avgWeekly    = avgWeekly,
            sweepCost    = (d.currentPrice or 0) * qty,
            sweepProfit  = (d.profit or 0) * qty,
            profit       = d.profit,
            quantity     = d.quantity or 1,
            scanCount    = d.dataDays or 0,
            score        = d.score,
            dealType     = dealType,
            vendorType   = vType,  -- nil, 1=regular, 2=limited
            riskTier     = d.riskTier or 3,
            riskLabel    = d.riskLabel or "Solid",
            qtyTrend     = d.qtyTrend,
            trend        = d.trend,
            streak       = d.streak,
        }
        if vType then
            table.insert(results.vendor, entry)
        else
            table.insert(results.resell, entry)
        end
    end

    for _, d in ipairs(results.dumps) do makeResellEntry(d, d.avgPrice,    "dump") end
    for _, d in ipairs(results.flips) do makeResellEntry(d, d.targetPrice, "flip") end

    -- Deduplicate resell and vendor lists: same item can qualify as both
    -- dump and flip, producing two entries. Keep the higher-score one.
    local function dedupeByKey(list)
        local best = {}
        for _, e in ipairs(list) do
            if not best[e.dbKey] or e.score > best[e.dbKey].score then
                best[e.dbKey] = e
            end
        end
        local out = {}
        for _, e in pairs(best) do table.insert(out, e) end
        return out
    end
    results.resell = dedupeByKey(results.resell)
    results.vendor = dedupeByKey(results.vendor)

    table.sort(results.resell, scoreSort)
    table.sort(results.vendor, scoreSort)

    -- Tag scanCount and vendor status on smuggles
    for _, d in ipairs(results.smuggles) do
        d.scanCount = d.dataDays or 0
        local numId = tonumber(d.dbKey) or tonumber(tostring(d.dbKey):match("^gr:(%d+)"))
        d.vendorType = AHSniperVendorDB and numId and AHSniperVendorDB[numId]
    end

    return results
end

---------------------------------------------------------------------------
-- Public API: analyze a single item for the Item Tracker tab
-- Returns live price data from the current faction's price DB.
---------------------------------------------------------------------------
function AHSniper.Algorithm:AnalyzeTrackedItem(dbKey)
    if not AHSniper.realm then return nil end
    local db = AHSniper:GetPriceDB()
    if not db then return nil end

    -- Keys are stored as strings; also try numeric for compatibility
    local item = db[dbKey] or db[tonumber(dbKey)]
    if not item or type(item) ~= "table" then return nil end
    if not item.m or item.m == 0 then return nil end

    local avg7,  avg7Days,  raw7Days  = GetAvgPrice(item, 7)
    local avg14, avg14Days, raw14Days = GetAvgPrice(item, 14)
    local avg30, avg30Days, raw30Days = GetAvgPrice(item, 30)
    if not avg7 then return nil end

    -- Best reference price for buy signal and volatility
    local refPrice = (avg30 and raw30Days >= 20 and avg30)
                  or (avg14 and raw14Days >= 10 and avg14)
                  or avg7

    -- Streak and monthly accuracy (used by Item Tracker display)
    local streak, streakAvg                  = GetConsecutiveStreak(item, 14)
    local weeklyAvgs, weeklyLabel, weekSpread = GetWeeklyBreakdown(item)

    local currentPrice = item.m
    local currentQty   = GetCurrentQuantity(item)
    local trend        = GetTrend(item)
    local rawPrices    = GetRawPrices(item, 30)  -- full 30-day history for chart
    local daysWithData = GetDaysWithData(item)

    -- Sorted copy for min/max
    local sorted = {}
    for _, p in ipairs(rawPrices) do sorted[#sorted + 1] = p end
    table.sort(sorted)

    -- Volatility: coefficient of variation (stddev / mean) against best reference price
    local vol = nil
    if refPrice > 0 and #rawPrices >= 3 then
        local sum2 = 0
        for _, p in ipairs(rawPrices) do
            local d = p - refPrice
            sum2 = sum2 + d * d
        end
        vol = math.sqrt(sum2 / #rawPrices) / refPrice
    end

    -- Buy signal: current price vs best available reference average
    local buySignal, buyR, buyG, buyB
    local ratio = currentPrice / refPrice
    if ratio < 0.80 then
        buySignal, buyR, buyG, buyB = "Buy Now",   0.00, 1.00, 0.00
    elseif ratio < 0.93 then
        buySignal, buyR, buyG, buyB = "Good Deal", 0.40, 0.90, 0.20
    elseif ratio < 1.05 then
        buySignal, buyR, buyG, buyB = "Fair",      1.00, 1.00, 0.00
    elseif ratio < 1.20 then
        buySignal, buyR, buyG, buyB = "Hold",      1.00, 0.50, 0.00
    else
        buySignal, buyR, buyG, buyB = "Overpriced",1.00, 0.20, 0.20
    end

    local _, weeklyCount = GetWeeklyAvg(item)

    -- Risk tier: mirrors flip-tier logic so the tracker uses the same scale
    local riskTier, riskLabel
    if weeklyCount and weeklyCount >= 12 then
        riskTier, riskLabel = 0, "Established"
    elseif raw30Days and raw30Days >= 20 then
        riskTier, riskLabel = 1, "Confirmed"
    elseif raw14Days and raw14Days >= 10 then
        riskTier, riskLabel = 2, "Safe Bet"
    elseif raw7Days and (raw7Days >= 5 or streak >= 3) then
        riskTier, riskLabel = 3, "Solid"
    elseif raw7Days and raw7Days >= 4 then
        riskTier, riskLabel = 4, "Spec"
    else
        riskTier, riskLabel = 5, "Risky"
    end

    return {
        currentPrice = currentPrice,
        avg7         = avg7,
        avg7Days     = avg7Days,
        raw7Days     = raw7Days,
        avg14        = avg14,
        avg14Days    = avg14Days,
        raw14Days    = raw14Days,
        avg30        = avg30,
        avg30Days    = avg30Days,
        raw30Days    = raw30Days,
        minPrice     = sorted[1],
        maxPrice     = sorted[#sorted],
        currentQty   = currentQty,
        trend        = trend,
        volatility   = vol,
        daysWithData = daysWithData,
        rawPrices    = rawPrices,
        buySignal    = buySignal,
        buyR         = buyR,
        buyG         = buyG,
        buyB         = buyB,
        riskTier     = riskTier,
        riskLabel    = riskLabel,
        streak       = streak,
        streakAvg    = streakAvg,
        weeklyAvgs   = weeklyAvgs,
        weeklyLabel  = weeklyLabel,
        weekSpread   = weekSpread,
    }
end
