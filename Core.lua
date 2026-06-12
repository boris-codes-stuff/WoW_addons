local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("PLAYER_LOGIN")

eventFrame:SetScript("OnEvent", function(self, event)
    if event == "PLAYER_LOGIN" then
        AHSniper:Initialize()
    end
end)

function AHSniper:InitDB()
    if not AHSniperDB then
        AHSniperDB = {}
    end
    if not AHSniperDB.settings then
        AHSniperDB.settings = {}
    end
    if not AHSniperDB.deals then
        AHSniperDB.deals = { dumps = {}, smuggles = {}, flips = {}, resets = {} }
    end
    if not AHSniperDB.lastScan then
        AHSniperDB.lastScan = {}
    end
    if not AHSniperDB.lastScanByFaction then
        AHSniperDB.lastScanByFaction = {}
    end
end

---------------------------------------------------------------------------
-- One-time migration from Auctionator
--
-- If the user previously had Auctionator installed, their price history lives
-- in AUCTIONATOR_PRICE_DATABASE. We copy it into our own DB once so no data
-- is lost, then never touch Auctionator globals again.
---------------------------------------------------------------------------

local function MigrateFromAuctionator()
    -- Per-realm flag so Horde and Alliance each get their own migration pass.
    -- (The old global auctionatorMigrated flag only ran once, missing whichever
    -- faction wasn't active at first login.)
    if not AHSniperDB.auctionatorMigratedRealms then
        AHSniperDB.auctionatorMigratedRealms = {}
    end

    local realm = AHSniper.realm
    if not realm then return end
    if AHSniperDB.auctionatorMigratedRealms[realm] then return end

    if not AUCTIONATOR_PRICE_DATABASE then
        AHSniperDB.auctionatorMigratedRealms[realm] = true
        return
    end

    local src = AUCTIONATOR_PRICE_DATABASE[realm]
    if not src or type(src) ~= "table" then
        AHSniperDB.auctionatorMigratedRealms[realm] = true
        return
    end

    if not AHSniperDB.priceDB then AHSniperDB.priceDB = {} end
    if not AHSniperDB.priceDB[realm] then AHSniperDB.priceDB[realm] = {} end
    local dst = AHSniperDB.priceDB[realm]

    local imported = 0
    for dbKey, srcItem in pairs(src) do
        if type(srcItem) == "table" and srcItem.m and srcItem.m > 0 then
            if not dst[dbKey] then
                dst[dbKey] = { l = {}, h = {}, a = {}, m = srcItem.m }
                if srcItem.h then
                    for d, v in pairs(srcItem.h) do dst[dbKey].h[d] = v end
                end
                if srcItem.l then
                    for d, v in pairs(srcItem.l) do dst[dbKey].l[d] = v end
                end
                if srcItem.a then
                    for d, v in pairs(srcItem.a) do dst[dbKey].a[d] = v end
                end
                imported = imported + 1
            else
                -- Item already in our DB — backfill any days we don't have yet
                local dstItem = dst[dbKey]
                if srcItem.h then
                    for d, v in pairs(srcItem.h) do
                        if not dstItem.h[d] then dstItem.h[d] = v end
                    end
                end
                if srcItem.l then
                    for d, v in pairs(srcItem.l) do
                        if not dstItem.l[d] then dstItem.l[d] = v end
                    end
                end
                if srcItem.a then
                    if not dstItem.a then dstItem.a = {} end
                    for d, v in pairs(srcItem.a) do
                        if not dstItem.a[d] then dstItem.a[d] = v end
                    end
                end
            end
        end
    end

    AHSniperDB.auctionatorMigratedRealms[realm] = true
    if imported > 0 then
        print(string.format("|cff00ff00AH Sniper|r: Imported |cffffd700%d|r items from Auctionator history.", imported))
    end
end

function AHSniper:Initialize()
    self:InitDB()

    self.realmName    = GetRealmName()
    self.faction      = UnitFactionGroup("player")
    self.otherFaction = (self.faction == "Alliance") and "Horde" or "Alliance"
    self.realm        = self.realmName .. " " .. self.faction
    self.otherRealm   = self.realmName .. " " .. self.otherFaction

    MigrateFromAuctionator()

    self:CheckAISync()

    print("|cff00ff00AH Sniper|r v" .. self.VERSION .. " loaded. Type |cff00ff00/sniper|r to view deals.")
end

function AHSniper:SavePriceSnapshot(currentDB, faction, realm)
    -- Write a full price snapshot for Python to read
    -- Format: AHSniperDB.priceSnapshot[faction] = { time=..., items={ [key]={m=price, q=qty}, ... } }
    if not AHSniperDB.priceSnapshot then
        AHSniperDB.priceSnapshot = {}
    end
    local today = tostring(math.floor((time() - 1538352000) / 86400))
    local snapshot = { time = time(), realm = realm, items = {} }
    local count = 0
    for dbKey, item in pairs(currentDB) do
        if type(item) == "table" and item.m and item.m > 0 then
            local qty = item.a and item.a[today]
            snapshot.items[tostring(dbKey)] = { m = item.m, q = qty }
            count = count + 1
        end
    end
    AHSniperDB.priceSnapshot[faction] = snapshot
    return count
end

local function CopyTable(src)
    local out = {}
    if not src then return out end
    for k, v in pairs(src) do
        if type(v) == "table" then
            out[k] = CopyTable(v)
        else
            out[k] = v
        end
    end
    return out
end

local function MergePriceItem(historyItem, currentItem)
    local out = CopyTable(historyItem)
    for k, v in pairs(currentItem or {}) do
        if type(v) == "table" then
            if type(out[k]) ~= "table" then out[k] = {} end
            for tk, tv in pairs(v) do
                out[k][tk] = tv
            end
        else
            out[k] = v
        end
    end
    return out
end

function AHSniper:GetLocalPriceDB(realm)
    realm = realm or self.realm
    if not realm or not AHSniperDB or not AHSniperDB.priceDB then return nil end
    local db = AHSniperDB.priceDB[realm]
    if db and next(db) ~= nil then return db end
    return nil
end

function AHSniper:GetSeedPriceDB(realm)
    realm = realm or self.realm
    if AHSniperData and realm and AHSniperData[realm] then
        return AHSniperData[realm]
    end
    return nil
end

function AHSniper:GetPriceDBStats(realm)
    local db = self:GetLocalPriceDB(realm)
    local seedDB = self:GetSeedPriceDB(realm)
    local stats = {
        total = 0,
        ready5 = 0,
        ready3 = 0,
        ready2 = 0,
        thin1 = 0,
        empty = 0,
        latestDay = nil,
        seedAvailable = seedDB ~= nil,
        seedMatches = 0,
    }

    if not db then return stats end

    for dbKey, item in pairs(db) do
        stats.total = stats.total + 1
        if seedDB and (seedDB[dbKey] or seedDB[tostring(dbKey)] or seedDB[tonumber(dbKey)]) then
            stats.seedMatches = stats.seedMatches + 1
        end

        local days = 0
        if type(item) == "table" and item.h then
            for day in pairs(item.h) do
                days = days + 1
                local n = tonumber(day)
                if n and (not stats.latestDay or n > stats.latestDay) then
                    stats.latestDay = n
                end
            end
        end

        if days >= 5 then
            stats.ready5 = stats.ready5 + 1
        elseif days >= 3 then
            stats.ready3 = stats.ready3 + 1
        elseif days >= 2 then
            stats.ready2 = stats.ready2 + 1
        elseif days >= 1 then
            stats.thin1 = stats.thin1 + 1
        else
            stats.empty = stats.empty + 1
        end
    end

    return stats
end

-- GetPriceDB returns the price DB for a realm.
-- Uses current scan data, overlaying it on bundled seed history when available.
function AHSniper:GetPriceDB(realm)
    realm = realm or self.realm
    local currentDB = self:GetLocalPriceDB(realm)
    local seedDB = self:GetSeedPriceDB(realm)

    if currentDB then
        if seedDB then
            local merged = {}
            for dbKey, item in pairs(currentDB) do
                local historyItem = seedDB[dbKey] or seedDB[tostring(dbKey)] or seedDB[tonumber(dbKey)]
                merged[dbKey] = MergePriceItem(historyItem, item)
            end
            return merged
        end
        return currentDB
    end

    if seedDB then return seedDB end
    return nil
end

function AHSniper:OnScanComplete()
    local currentDB = self:GetPriceDB()
    if not currentDB then
        print("|cff00ff00AH Sniper|r: No price data for " .. (self.realm or "?"))
        return
    end

    local otherDB = self:GetOtherFactionDB()
    local deals = AHSniper.Algorithm:Analyze(currentDB, otherDB, self.faction)

    -- Save full price snapshot for Python agent
    local snapshotCount = self:SavePriceSnapshot(currentDB, self.faction, self.realm)

    -- Store deals per faction so a 0-result scan on one faction never clobbers
    -- the other faction's deal list.
    if not AHSniperDB.dealsByFaction then AHSniperDB.dealsByFaction = {} end
    AHSniperDB.dealsByFaction[self.faction] = deals
    AHSniperDB.deals = deals  -- keep in sync for backward compat

    AHSniperDB.lastScan = {
        realm = self.realm,
        faction = self.faction,
        time = time(),
    }
    AHSniperDB.lastScanByFaction[self.faction] = time()

    if AHSniper.UI and AHSniper.UI.Refresh then
        AHSniper.UI:Refresh()
    end

    local total = #deals.dumps + #deals.smuggles + #deals.flips + #deals.resets
    if total > 0 then
        print("|cff00ff00AH Sniper|r: Found |cffffd700" .. total .. "|r deal(s)! /sniper to view.")
        if self:GetSetting("enableToasts") and AHSniper.UI and AHSniper.UI.ShowToast then
            AHSniper.UI:ShowToast("AH Sniper: " .. total .. " deals found!")
        end
    else
        local stats = self:GetPriceDBStats(self.realm)
        if stats.total > 0 and stats.seedMatches == 0 and stats.ready2 == 0 and stats.ready3 == 0 and stats.ready5 == 0 then
            print(string.format("|cff00ff00AH Sniper|r: Stored |cffffd700%d|r item prices. Deals need price history from at least 2 different days.", stats.total))
        else
            print("|cff00ff00AH Sniper|r: Scan complete. No deals met the current profit/history thresholds.")
        end
    end

    if self:GetSetting("enableAISync") then
        self:StartAISync()
    end
end

function AHSniper:GetOtherFactionDB()
    return self:GetPriceDB(self.otherRealm)
end

---------------------------------------------------------------------------
-- AI Sync auto-reload
---------------------------------------------------------------------------

function AHSniper:StartAISync()
    print("|cff00ff00AH Sniper|r: AI sync starting. Reloading in 10s to save scan data...")
    C_Timer.After(10, function()
        if InCombatLockdown() then
            print("|cff00ff00AH Sniper|r: In combat. Type /reload when safe to start AI sync.")
            return
        end
        AHSniperDB.aiSyncPending = time()
        ReloadUI()
    end)
end

function AHSniper:CheckAISync()
    if not AHSniperDB.aiSyncPending then return end

    local startTime = AHSniperDB.aiSyncPending
    local elapsed = time() - startTime
    local wait = 30 - elapsed

    if wait <= 0 then
        AHSniperDB.aiSyncPending = nil
        print("|cff00ff00AH Sniper|r: AI sync timed out. Type /reload if the agent finished later.")
        return
    end

    print("|cff00ff00AH Sniper|r: Waiting " .. math.ceil(wait) .. "s for AI agent...")
    C_Timer.After(wait, function()
        AHSniperDB.aiSyncPending = nil
        if InCombatLockdown() then
            print("|cff00ff00AH Sniper|r: In combat. Type /reload when safe to load AI results.")
            return
        end
        print("|cff00ff00AH Sniper|r: Loading AI results...")
        ReloadUI()
    end)
end
