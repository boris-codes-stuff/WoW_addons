AHSniper = {}
AHSniper.VERSION = "1.0"

AHSniper.defaults = {
    minPrice = 50000,           -- 5g: ignore items cheaper than this
    minProfit = 50000,          -- 5g: minimum profit to flag a deal
    minProfitPct = 0.15,        -- 15%: minimum profit margin to flag a deal (floor-calibrated)
    minSmuggleProfit = 10000,   -- 1g: minimum profit for cross-faction
    dumpThreshold = 0.85,       -- current price < 85% of floor avg = dump (floor-calibrated)
    smuggleMargin = 0.25,       -- 25% price gap needed for smuggle
    maxCornerInvestment = 2000000, -- 200g: max spend on a market reset
    enableToasts = true,
    enableDumpAlerts = true,
    enableSmuggleAlerts = true,
    enableFlipAlerts = true,
    enableResetAlerts = true,
    enableAISync = false,
}

function AHSniper:GetSetting(key)
    if AHSniperDB and AHSniperDB.settings and AHSniperDB.settings[key] ~= nil then
        return AHSniperDB.settings[key]
    end
    return self.defaults[key]
end

function AHSniper:SetSetting(key, value)
    if not AHSniperDB then AHSniperDB = {} end
    if not AHSniperDB.settings then AHSniperDB.settings = {} end
    AHSniperDB.settings[key] = value
end
