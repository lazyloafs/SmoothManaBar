-- SmoothManaBar: Druid Mana Bar with Spirit Tick, Shift Cost, and Cast Preview
local addonName, ns = ...

-- Default settings
local defaults = {
    width = 250,
    height = 20,
    x = 0,
    y = -150,
    locked = false,
    showOutOfForm = true,
    tickAlpha = 0.8,
    healSpellRank = 4, -- Default healing touch rank to track
}

-- Local variables
local frame, manaBar, tickBar, costBar, castBar, tickMarker, shiftCostBar
local lastMana = nil
local lastUpdate = 0
local lastTickTime = 0
local lastCastTime = 0
local isCasting = false
local currentSpellManaCost = 0
local currentSpellManaCostPercent = 0
local smoothMana = 0
local inFSR = false -- Five Second Rule active
local fsrTimer = nil
local tickDuration = 2
local tickExpirationTime = 0

-- Constants
local FSR_DURATION = 5.0 -- Five second rule duration
local TICK_INTERVAL = 2.0 -- Spirit tick every 2 seconds

-- Mana costs for shapeshifting (base mana percentages - Classic Era)
local SHAPESHIFT_COSTS = {
    ["Bear Form"] = 0.25, -- 25% base mana (adjusted by talents)
    ["Dire Bear Form"] = 0.25,
    ["Cat Form"] = 0.35, -- 35% base mana
    ["Travel Form"] = 0.13,
    ["Aquatic Form"] = 0.13,
    ["Moonkin Form"] = 0.13,
}

-- Healing Touch mana costs by rank (Classic Era)
local HEALING_TOUCH_COSTS = {25, 55, 110, 185, 270, 335, 405, 495, 600, 720, 800, 935, 1050}
-- Regrowth mana costs by rank
local REGROWTH_COSTS = {80, 150, 235, 335, 450, 580, 730, 905, 1060}

-- Get player's base mana (level 60 druid)
local function GetBaseMana()
    return UnitPowerMax("player", 0)
end

-- Get current shapeshift form name
local function GetCurrentForm()
    local form = GetShapeshiftForm()
    if form == 0 then return nil end
    
    local formNames = {
        [1] = "Bear Form",
        [2] = "Aquatic Form", 
        [3] = "Cat Form",
        [4] = "Travel Form",
        [5] = "Moonkin Form",
    }
    
    -- Check for Dire Bear Form (level 40+)
    if form == 1 then
        local level = UnitLevel("player")
        if level >= 40 then
            return "Dire Bear Form"
        end
    end
    
    return formNames[form]
end

-- Calculate bear form shift cost
local function GetBearFormCost()
    local baseMana = GetBaseMana()
    local shiftCostPercent = SHAPESHIFT_COSTS["Bear Form"] or 0.25
    
    -- Apply Natural Shapeshifter talent reduction (up to 30% at 3/3)
    -- For now assume 30% reduction (0.7 multiplier) - you can adjust this
    local talentReduction = 0.7
    local shiftCost = baseMana * shiftCostPercent * talentReduction
    
    return math.floor(shiftCost)
end

-- Get healing touch cost for configured rank (defaults to max rank)
local function GetHealingTouchCost(rank)
    rank = rank or SmoothManaBarDB.healSpellRank or #HEALING_TOUCH_COSTS -- Default to max rank
    rank = math.min(rank, #HEALING_TOUCH_COSTS)
    return HEALING_TOUCH_COSTS[rank] or 1050
end

-- Get total cost for powershift + heal combo
local function GetPowershiftHealCost()
    local bearCost = GetBearFormCost()
    local healCost = GetHealingTouchCost()
    return bearCost + healCost, bearCost, healCost
end

-- Create the main frame
local function CreateManaBarFrame()
    frame = CreateFrame("Frame", "SmoothManaBarFrame", UIParent, "BackdropTemplate")
    frame:SetSize(defaults.width + 4, defaults.height + 4)
    frame:SetPoint("CENTER", UIParent, "CENTER", 0, defaults.y)
    frame:SetBackdrop({
        bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 12,
        insets = { left = 2, right = 2, top = 2, bottom = 2 }
    })
    frame:SetBackdropColor(0, 0, 0, 0.9)
    frame:SetBackdropBorderColor(0.3, 0.3, 0.3, 1)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetClampedToScreen(true)
    
    frame:SetScript("OnDragStart", function(self)
        if not SmoothManaBarDB.locked then
            self:StartMoving()
        end
    end)
    
    frame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        
        -- Get frame's bottom position and calculate offset from UI center
        local bottom = self:GetBottom()
        local uiHeight = UIParent:GetHeight()
        local frameHeight = self:GetHeight()
        
        -- Calculate Y offset: where the center of the frame is relative to UI center
        local frameCenterY = bottom + (frameHeight / 2)
        local uiCenterY = uiHeight / 2
        local yOffset = frameCenterY - uiCenterY
        
        -- Save Y position
        SmoothManaBarDB.y = yOffset
        
        -- Reposition: keep Y where user dragged, but snap X to center
        self:ClearAllPoints()
        self:SetPoint("CENTER", UIParent, "CENTER", 0, yOffset)
    end)
    
    -- Background bar (dark)
    local bgBar = frame:CreateTexture(nil, "BACKGROUND")
    bgBar:SetPoint("TOPLEFT", frame, "TOPLEFT", 2, -2)
    bgBar:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -2, 2)
    bgBar:SetColorTexture(0.05, 0.05, 0.05, 1)
    
    -- BLACK cost bar for Bear Form + Heal cost (shows required mana threshold from RIGHT)
    shiftCostBar = frame:CreateTexture(nil, "ARTWORK", nil, 1)
    shiftCostBar:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -2, -2)
    shiftCostBar:SetHeight(defaults.height)
    shiftCostBar:SetColorTexture(0, 0, 0, 0.95) -- Pure black
    shiftCostBar:SetWidth(0)
    
    -- Main mana bar (smooth blue)
    manaBar = frame:CreateTexture(nil, "ARTWORK", nil, 2)
    manaBar:SetPoint("TOPLEFT", frame, "TOPLEFT", 2, -2)
    manaBar:SetHeight(defaults.height)
    manaBar:SetColorTexture(0.0, 0.45, 0.9, 1)
    
    -- Cast preview bar (WHITE - shows mana cost as "missing piece" inside the mana bar)
    castBar = frame:CreateTexture(nil, "ARTWORK", nil, 3)
    castBar:SetHeight(defaults.height)
    castBar:SetColorTexture(0.85, 0.85, 0.85, 0.95) -- White/light gray
    castBar:SetWidth(0)
    
    -- Spirit tick prediction bar (shows next tick amount)
    tickBar = frame:CreateTexture(nil, "ARTWORK", nil, 4)
    tickBar:SetHeight(defaults.height)
    tickBar:SetWidth(0)
    
    -- Tick marker line (white vertical line at tick position)
    tickMarker = frame:CreateTexture(nil, "OVERLAY")
    tickMarker:SetSize(2, defaults.height)
    tickMarker:SetColorTexture(1, 1, 1, 0.9)
    
    -- Cost threshold line (white vertical line showing bear + heal cost)
    local costLine = frame:CreateTexture(nil, "OVERLAY")
    costLine:SetSize(2, defaults.height + 6)
    costLine:SetColorTexture(1, 1, 1, 1) -- White
    frame.costLine = costLine
    
    -- Spirit tick timer line (green, moves LEFT to RIGHT)
    local spiritLine = frame:CreateTexture(nil, "OVERLAY")
    spiritLine:SetSize(3, defaults.height + 4)
    spiritLine:SetColorTexture(0.3, 1, 0.3, 1) -- Green
    frame.spiritLine = spiritLine
    
    -- FSR timer line (red, moves LEFT to RIGHT)
    local fsrLine = frame:CreateTexture(nil, "OVERLAY")
    fsrLine:SetSize(3, defaults.height + 4)
    fsrLine:SetColorTexture(1, 0.3, 0.3, 1) -- Red
    frame.fsrLine = fsrLine
    
    -- Spark effect on the mana bar edge
    local spark = frame:CreateTexture(nil, "OVERLAY")
    spark:SetSize(16, defaults.height + 8)
    spark:SetBlendMode("ADD")
    spark:SetTexture("Interface\\CastingBar\\UI-CastingBar-Spark")
    frame.spark = spark
    
    -- Main text display (center - shows mana values)
    local text = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    text:SetPoint("CENTER", frame, "CENTER", 0, 0)
    text:SetTextColor(1, 1, 1, 1)
    frame.text = text
    
    return frame
end

-- Update the mana bar visuals
local function UpdateManaBar()
    local currentMana = UnitPower("player", 0)
    local maxMana = UnitPowerMax("player", 0)
    
    if maxMana == 0 then return end
    
    local barWidth = defaults.width
    local currentTime = GetTime()
    
    -- Smooth the mana bar animation
    local diff = currentMana - smoothMana
    if math.abs(diff) > 1 then
        smoothMana = smoothMana + diff * 0.2
    else
        smoothMana = currentMana
    end
    
    local manaPercent = smoothMana / maxMana
    local manaWidth = barWidth * manaPercent
    
    -- Update main mana bar width
    manaBar:SetWidth(math.max(1, manaWidth))
    
    -- Update spark position at edge of mana bar
    frame.spark:SetPoint("CENTER", manaBar, "RIGHT", 0, 0)
    
    -- ========== BLACK BAR: Bear Form + Heal Cost ==========
    local totalCost, bearCost, healCost = GetPowershiftHealCost()
    local costPercent = totalCost / maxMana
    local costWidth = barWidth * costPercent
    
    -- Black bar shows the threshold - if mana is below this, you can't shift+heal
    shiftCostBar:SetWidth(math.max(1, costWidth))
    
    -- ========== COST THRESHOLD LINE ==========
    -- Vertical line at the bear + heal cost position (from right side)
    frame.costLine:ClearAllPoints()
    frame.costLine:SetPoint("RIGHT", frame, "RIGHT", -2 - costWidth, 0)
    
    -- Color the line based on whether you have enough mana
    if currentMana >= totalCost then
        frame.costLine:SetColorTexture(0.3, 1, 0.3, 1) -- Green - enough mana
    else
        frame.costLine:SetColorTexture(1, 0.3, 0.3, 1) -- Red - not enough
    end
    
    -- ========== CAST PREVIEW BAR (WHITE) ==========
    -- Shows as a white section inside the mana bar indicating how much will be consumed
    if isCasting and currentSpellManaCost > 0 then
        local castCostPercent = currentSpellManaCost / maxMana
        local castWidth = barWidth * castCostPercent
        
        -- Clamp to not exceed current mana display
        castWidth = math.min(castWidth, manaWidth)
        
        castBar:SetWidth(math.max(1, castWidth))
        -- Position from the right edge of the mana bar going left (shows deficit)
        castBar:ClearAllPoints()
        castBar:SetPoint("TOPRIGHT", manaBar, "TOPRIGHT", 0, 0)
        castBar:Show()
    else
        castBar:Hide()
    end
    
    -- ========== SPIRIT TICK BAR ==========
    -- Calculate time until next tick
    local timeUntilTick = 0
    if tickExpirationTime > currentTime then
        timeUntilTick = tickExpirationTime - currentTime
    end
    
    -- Show tick prediction if not at full mana
    if currentMana < maxMana then
        -- Estimate next tick amount based on spirit (simplified)
        local spirit = UnitStat("player", 5)
        local estimatedTickAmount = 15 + (spirit / 5) * 0.4 -- Rough estimate
        
        if inFSR then
            -- During 5-second rule, show reduced/no regen
            estimatedTickAmount = estimatedTickAmount * 0.15 -- Reflection talent estimate
            tickBar:SetColorTexture(0.6, 0.2, 0.2, 0.6) -- Red - limited regen
        else
            tickBar:SetColorTexture(0.2, 0.8, 0.4, 0.7) -- Green - full regen
        end
        
        local tickPercent = estimatedTickAmount / maxMana
        local tickWidth = math.min(barWidth * tickPercent, barWidth - manaWidth)
        
        tickBar:ClearAllPoints()
        tickBar:SetPoint("TOPLEFT", manaBar, "TOPRIGHT", 0, 0)
        tickBar:SetWidth(math.max(0, tickWidth))
        tickBar:Show()
        
        -- Position tick marker at where mana will be after tick
        tickMarker:ClearAllPoints()
        tickMarker:SetPoint("LEFT", manaBar, "RIGHT", tickWidth, 0)
        tickMarker:Show()
    else
        tickBar:Hide()
        tickMarker:Hide()
    end
    
    -- ========== TEXT UPDATES ==========
    -- Center: Current mana / max mana
    frame.text:SetText(string.format("%d / %d", math.floor(currentMana), maxMana))
    
    -- ========== ANIMATED TIMER LINES ==========
    -- Spirit tick line: moves LEFT to RIGHT over 2 seconds (tick interval)
    if currentMana < maxMana and not inFSR then
        local tickProgress = 1 - (timeUntilTick / TICK_INTERVAL)
        tickProgress = math.max(0, math.min(1, tickProgress))
        local lineX = tickProgress * barWidth
        
        frame.spiritLine:ClearAllPoints()
        frame.spiritLine:SetPoint("LEFT", frame, "LEFT", 2 + lineX, 0)
        frame.spiritLine:Show()
    else
        frame.spiritLine:Hide()
    end
    
    -- FSR line: moves LEFT to RIGHT over 5 seconds after casting
    if inFSR then
        local fsrTimeRemaining = (lastCastTime + FSR_DURATION) - currentTime
        local fsrProgress = 1 - (fsrTimeRemaining / FSR_DURATION)
        fsrProgress = math.max(0, math.min(1, fsrProgress))
        local lineX = fsrProgress * barWidth -- Start left, move right
        
        frame.fsrLine:ClearAllPoints()
        frame.fsrLine:SetPoint("LEFT", frame, "LEFT", 2 + lineX, 0)
        frame.fsrLine:Show()
    else
        frame.fsrLine:Hide()
    end
end

-- Handle mana tick detection (like the WeakAura)
local function OnManaChanged(currentMana)
    local currentTime = GetTime()
    
    -- Initialize lastMana if needed
    if lastMana == nil then
        lastMana = currentMana
        return
    end
    
    -- Mana increased = tick occurred
    if currentMana > lastMana then
        lastTickTime = currentTime
        
        -- If we're outside the FSR pause, start the tick timer
        if not inFSR or currentTime >= lastCastTime + FSR_DURATION then
            tickExpirationTime = currentTime + TICK_INTERVAL
        end
    -- Mana decreased = spell cast, start 5 second rule
    elseif currentMana < lastMana then
        lastCastTime = currentTime
        inFSR = true
        
        -- Cancel existing FSR timer
        if fsrTimer then
            fsrTimer:Cancel()
        end
        
        -- Set FSR expiration timer
        fsrTimer = C_Timer.NewTimer(FSR_DURATION, function()
            local now = GetTime()
            -- Check if another spell was cast since timer started
            if now >= lastCastTime + FSR_DURATION then
                inFSR = false
                -- Calculate time until next tick
                local timeSinceLastTick = now - (lastTickTime or 0)
                local timeUntilNextTick = TICK_INTERVAL - (timeSinceLastTick % TICK_INTERVAL)
                if timeUntilNextTick <= 0 then
                    timeUntilNextTick = TICK_INTERVAL
                end
                tickExpirationTime = now + timeUntilNextTick
            end
        end)
    end
    
    lastMana = currentMana
end

-- Handle spell cast (starts 5-second rule) - backup trigger
local function OnSpellCast()
    local currentTime = GetTime()
    local currentMana = UnitPower("player", 0)
    
    -- Trigger FSR on any successful cast that costs mana
    if currentSpellManaCost and currentSpellManaCost > 0 then
        lastCastTime = currentTime
        inFSR = true
        
        -- Cancel existing FSR timer
        if fsrTimer then
            fsrTimer:Cancel()
        end
        
        -- Set FSR expiration
        fsrTimer = C_Timer.NewTimer(FSR_DURATION, function()
            local now = GetTime()
            -- Check if another spell was cast since timer started
            if now >= lastCastTime + FSR_DURATION then
                inFSR = false
                -- Calculate time until next tick
                local timeSinceLastTick = now - (lastTickTime or 0)
                local timeUntilNextTick = TICK_INTERVAL - (timeSinceLastTick % TICK_INTERVAL)
                if timeUntilNextTick <= 0 then
                    timeUntilNextTick = TICK_INTERVAL
                end
                tickExpirationTime = now + timeUntilNextTick
            end
        end)
    end
end

-- Main update function
local function OnUpdate(self, elapsed)
    lastUpdate = lastUpdate + elapsed
    
    -- Update at ~30 FPS for smoothness
    if lastUpdate >= 0.033 then
        lastUpdate = 0
        UpdateManaBar()
    end
end

-- Handle events
local function OnEvent(self, event, ...)
    if event == "PLAYER_LOGIN" then
        -- Initialize saved variables
        if not SmoothManaBarDB then
            SmoothManaBarDB = CopyTable(defaults)
        end
        
        -- Merge any missing defaults
        for k, v in pairs(defaults) do
            if SmoothManaBarDB[k] == nil then
                SmoothManaBarDB[k] = v
            end
        end
        
        -- Apply saved position (only Y, X is always centered)
        if SmoothManaBarDB.y then
            frame:ClearAllPoints()
            frame:SetPoint("CENTER", UIParent, "CENTER", 0, SmoothManaBarDB.y)
        end
        
        smoothMana = UnitPower("player", 0)
        lastMana = smoothMana
        lastTickTime = GetTime()
        tickExpirationTime = GetTime() + TICK_INTERVAL
        
    elseif event == "UNIT_POWER_FREQUENT" or event == "UNIT_POWER_UPDATE" then
        local unit, powerType = ...
        if unit == "player" and powerType == "MANA" then
            local currentMana = UnitPower("player", 0)
            OnManaChanged(currentMana)
        end
        
    elseif event == "UNIT_SPELLCAST_START" then
        local unit, _, spellID = ...
        if unit == "player" then
            isCasting = true
            -- Get mana cost of the spell being cast
            local costTable = GetSpellPowerCost(spellID)
            if costTable then
                for _, costInfo in pairs(costTable) do
                    if costInfo.type == 0 then -- Mana
                        currentSpellManaCost = costInfo.cost or 0
                        local maxMana = UnitPowerMax("player", 0)
                        currentSpellManaCostPercent = (currentSpellManaCost / maxMana) * 100
                        break
                    end
                end
            else
                currentSpellManaCost = 0
                currentSpellManaCostPercent = 0
            end
        end
        
    elseif event == "UNIT_SPELLCAST_STOP" or event == "UNIT_SPELLCAST_FAILED" 
        or event == "UNIT_SPELLCAST_INTERRUPTED" then
        local unit = ...
        if unit == "player" then
            isCasting = false
            currentSpellManaCost = 0
            currentSpellManaCostPercent = 0
        end
        
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        local unit = ...
        if unit == "player" then
            OnSpellCast()
            isCasting = false
            currentSpellManaCost = 0
            currentSpellManaCostPercent = 0
        end
        
    elseif event == "UPDATE_SHAPESHIFT_FORM" then
        -- Form changed - update display
        
    elseif event == "PLAYER_REGEN_DISABLED" then
        -- Entered combat
        
    elseif event == "PLAYER_REGEN_ENABLED" then
        -- Left combat
    end
end

-- Visibility check - show when in form or based on settings
local function CheckVisibility()
    local _, class = UnitClass("player")
    if class ~= "DRUID" then
        frame:Hide()
        return
    end
    
    frame:Show()
end

-- Slash commands
SLASH_SMOOTHMANABAR1 = "/smb"
SLASH_SMOOTHMANABAR2 = "/smoothmanabar"
SlashCmdList["SMOOTHMANABAR"] = function(msg)
    local cmd, arg = string.match(msg, "^(%S+)%s*(.*)$")
    cmd = string.lower(cmd or msg or "")
    
    if cmd == "lock" then
        SmoothManaBarDB.locked = true
        print("|cff00ff00SmoothManaBar:|r Frame locked")
    elseif cmd == "unlock" then
        SmoothManaBarDB.locked = false
        print("|cff00ff00SmoothManaBar:|r Frame unlocked - drag to move")
    elseif cmd == "reset" then
        SmoothManaBarDB = CopyTable(defaults)
        frame:ClearAllPoints()
        frame:SetPoint("CENTER", UIParent, "CENTER", defaults.x, defaults.y)
        print("|cff00ff00SmoothManaBar:|r Position reset")
    elseif cmd == "toggle" then
        if frame:IsShown() then
            frame:Hide()
            print("|cff00ff00SmoothManaBar:|r Hidden")
        else
            frame:Show()
            print("|cff00ff00SmoothManaBar:|r Shown")
        end
    elseif cmd == "rank" then
        local rank = tonumber(arg)
        if rank and rank >= 1 and rank <= 13 then
            SmoothManaBarDB.healSpellRank = rank
            print("|cff00ff00SmoothManaBar:|r Healing Touch rank set to " .. rank)
        else
            print("|cff00ff00SmoothManaBar:|r Current HT rank: " .. (SmoothManaBarDB.healSpellRank or 4))
            print("  Usage: /smb rank [1-13]")
        end
    elseif cmd == "cost" then
        local totalCost, bearCost, healCost = GetPowershiftHealCost()
        print("|cff00ff00SmoothManaBar:|r Cost breakdown:")
        print(string.format("  Bear Form: %d mana", bearCost))
        print(string.format("  Healing Touch (Rank %d): %d mana", SmoothManaBarDB.healSpellRank or 4, healCost))
        print(string.format("  Total: %d mana", totalCost))
    else
        print("|cff00ff00SmoothManaBar Commands:|r")
        print("  /smb lock - Lock the frame position")
        print("  /smb unlock - Unlock to allow dragging")
        print("  /smb reset - Reset to default position")
        print("  /smb toggle - Toggle visibility")
        print("  /smb rank [1-13] - Set Healing Touch rank for cost display")
        print("  /smb cost - Show current cost breakdown")
    end
end

-- Initialize
local function Initialize()
    CreateManaBarFrame()
    
    frame:RegisterEvent("PLAYER_LOGIN")
    frame:RegisterEvent("UNIT_POWER_UPDATE")
    frame:RegisterEvent("UNIT_POWER_FREQUENT")
    frame:RegisterEvent("UNIT_SPELLCAST_START")
    frame:RegisterEvent("UNIT_SPELLCAST_STOP")
    frame:RegisterEvent("UNIT_SPELLCAST_FAILED")
    frame:RegisterEvent("UNIT_SPELLCAST_INTERRUPTED")
    frame:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
    frame:RegisterEvent("UPDATE_SHAPESHIFT_FORM")
    frame:RegisterEvent("PLAYER_REGEN_DISABLED")
    frame:RegisterEvent("PLAYER_REGEN_ENABLED")
    
    frame:SetScript("OnEvent", OnEvent)
    frame:SetScript("OnUpdate", OnUpdate)
    
    -- Initial visibility check
    C_Timer.After(1, CheckVisibility)
end

Initialize()
