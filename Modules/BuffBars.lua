-- BuffBarCooldownViewer positioning + ExtraQuestButton anchoring.
--
-- Settings that live here:
--   * anchorBuffBarsToWidgetFrame - park the viewer above the cast bar
--   * anchorExtraQuestButton      - park ExtraQuestButton above the cast bar
--
-- The two share the cast-bar anchor and a single event frame: the old code installed the
-- cast-bar SetPoint hook and the login init twice, once per anchor feature. Repositioning
-- is protected, so every path is guarded by InCombatLockdown and reasserted on
-- PLAYER_REGEN_ENABLED. These settings can't cleanly revert an Edit-Mode-owned frame at
-- runtime, so the settings window asks for a reload on change.
--
-- Tracked bar stacking taint rule
-- -------------------------------
--   * collapseTrackedBarGaps - close the holes inactive bars leave behind
--   * trackedBarGrowth       - "up" or "down", which end of the viewer the stack starts at
--
-- An earlier version of this (removed in 1.1.40) broke the cooldown viewer. In 12.1 it
-- keeps its aura lookup in a table created by CreateSecureAuraInstanceMap
-- (Blizzard_CooldownViewer/CooldownViewerSecure.lua) that is flagged DisallowTaintedAccess,
-- and Blizzard's aura pipeline shows and hides item frames and indexes that map in the same
-- execution. Taint that gets into that execution surfaces as
--
--     attempted to index a table that cannot be accessed while tainted (execution tainted
--     by 'Perskan')
--
-- That version let taint in by writing Lua fields onto the item frames
-- (includeAsLayoutChildWhenHidden, a "hooked" marker), hooking their OnShow/OnHide and the
-- viewer's Layout/RefreshLayout, and calling Layout() itself, which rewrites the viewer's
-- fields. What is here does none of those. A frame of our own polls, reads which bars are
-- shown, and moves them with SetPoint - anchors live in the engine, not in the Lua tables
-- Blizzard's code reads back. Keep it that way: no field writes, no hooks, no scripts, and
-- no calls to Blizzard's Lua methods on the viewer or its item frames.

-- 12.1 removed UIParentBottomManagedFrameContainer; anchor to the player cast bar
-- (the frame this option is named for), falling back to UIParent.
local function GetBottomAnchorFrame()
    return PlayerCastingBarFrame or UIParent
end

local function RepositionBuffBarsAboveWidget()
    if not Perskan.db.profile.anchorBuffBarsToWidgetFrame then return end
    if not BuffBarCooldownViewer then return end
    if InCombatLockdown() then return end

    local anchor, yOffset
    if Perskan.db.profile.anchorExtraQuestButton and ExtraQuestButton and ExtraQuestButton:IsShown() then
        anchor, yOffset = ExtraQuestButton, 15
    else
        anchor, yOffset = GetBottomAnchorFrame(), 20
    end
    if not anchor then return end

    -- The cooldown viewer is an aura-driven Edit Mode system; SetPoint can raise a
    -- forbidden-aspect error under the 12.1 security model, so guard it.
    pcall(function()
        BuffBarCooldownViewer:ClearAllPoints()
        BuffBarCooldownViewer:SetPoint("BOTTOM", anchor, "TOP", 0, yOffset)
    end)

end

local function RepositionExtraQuestButton()
    if not Perskan.db.profile.anchorExtraQuestButton then return end
    if not ExtraQuestButton then return end
    if InCombatLockdown() then return end

    local anchor = GetBottomAnchorFrame()
    if not anchor then return end

    ExtraQuestButton:ClearAllPoints()
    ExtraQuestButton:SetPoint("BOTTOM", anchor, "TOP", 0, 20)

    RepositionBuffBarsAboveWidget()
end

-- Reassert every managed position.
local function RepositionAll()
    RepositionExtraQuestButton()
    RepositionBuffBarsAboveWidget()
end

--------------------------------------------------------------------------------
-- Tracked bar stacking (read the taint rule at the top of the file first)
--------------------------------------------------------------------------------

local function IsSecret(value)
    return issecretvalue ~= nil and issecretvalue(value)
end

local function ByLayoutIndex(a, b)
    return a.layoutIndex < b.layoutIndex
end

-- The viewer's bars in Cooldown Manager order. Pooled frames that aren't in use have no
-- layoutIndex. Returns nil if visibility is ever secret, which leaves Blizzard's layout be.
local function CollectBars(viewer, includeHidden)
    local bars = {}
    for _, child in ipairs({ viewer:GetChildren() }) do
        if child.layoutIndex and child.Bar and child.Icon then
            local shown = child:IsShown()
            if IsSecret(shown) then return nil end
            if shown or includeHidden then
                bars[#bars + 1] = child
            end
        end
    end
    table.sort(bars, ByLayoutIndex)
    return bars
end

-- Same arithmetic as Blizzard's vertical grid layout: slot 0 on the viewer's own edge, each
-- one after it a bar's height plus the Edit Mode padding further along.
local function PlaceBars(viewer, bars, growUp)
    local point = growUp and "BOTTOMLEFT" or "TOPLEFT"
    local direction = growUp and 1 or -1
    local padding = viewer.childYPadding or 0

    for i, bar in ipairs(bars) do
        local y = direction * (i - 1) * (bar:GetHeight() + padding)
        local curPoint, curRelative, _, curX, curY = bar:GetPoint(1)
        -- Only move what is out of place. Blizzard re-lays the bars out in their fixed
        -- slots now and then, and comparing against the live anchor catches that too.
        if curPoint ~= point or curRelative ~= viewer
            or math.abs(curX) > 0.01 or math.abs(curY - y) > 0.01 then
            bar:ClearAllPoints()
            bar:SetPoint(point, viewer, point, 0, y)
        end
    end
end

-- The viewer, when its bars are ours to stack: shown, and laid out vertically.
local function StackableViewer()
    local viewer = BuffBarCooldownViewer
    if viewer and viewer:IsShown() and not viewer.isHorizontal then
        return viewer
    end
end

local function StackBars()
    local viewer = StackableViewer()
    if not viewer then return end

    local bars = CollectBars(viewer, false)
    if bars then
        PlaceBars(viewer, bars, Perskan.db.profile.trackedBarGrowth ~= "down")
    end
end

-- Back to Blizzard's fixed slots, gaps and all, for when the option is switched off.
local function RestoreBars()
    local viewer = StackableViewer()
    if not viewer then return end

    local bars = CollectBars(viewer, true)
    if bars then
        PlaceBars(viewer, bars, viewer.layoutFramesGoingUp and true or false)
    end
end

local stackFrame

-- Live apply. The poll runs every frame, so a bar never spends a visible moment in its old
-- slot; with the option off there is no poll at all.
function Perskan:ApplyTrackedBarStacking()
    if self:IsForeverClient() then return end

    if self.db.profile.collapseTrackedBarGaps then
        stackFrame = stackFrame or CreateFrame("Frame")
        stackFrame:SetScript("OnUpdate", function() pcall(StackBars) end)
    elseif stackFrame and stackFrame:GetScript("OnUpdate") then
        stackFrame:SetScript("OnUpdate", nil)
        pcall(RestoreBars)
    end
end

Perskan:RegisterModule("BuffBars", function(self)
    self:ApplyTrackedBarStacking()

    -- Nothing below installs unless one of the two anchors is actually on. Both hooks
    -- below run inside somebody else's execution - Blizzard's cast bar layout, the
    -- ExtraQuestButton addon's show/hide - and an addon function that runs there taints
    -- that execution whether or not it does any work. A tainted execution that goes on
    -- to mark a Blizzard frame dirty hands its taint to the deferred update
    -- (DirtiableMixin:MarkDirty -> RunNextFrame), which is how taint from this addon
    -- ends up in layout passes that read secret values - the objective tracker's
    -- ShouldShowMawBuffs aura read being the loud one in 12.1. Both settings are
    -- reload-gated, so reading them once at login is the whole story.
    if not (self.db.profile.anchorBuffBarsToWidgetFrame or self.db.profile.anchorExtraQuestButton) then
        return
    end

    local eventFrame = CreateFrame("Frame")
    eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
    eventFrame:RegisterEvent("ADDON_LOADED")
    eventFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
    eventFrame:RegisterEvent("EDIT_MODE_LAYOUTS_UPDATED")

    local initialized = false
    eventFrame:SetScript("OnEvent", function(_, event)
        if not (BuffBarCooldownViewer or ExtraQuestButton) then return end

        if not initialized then
            initialized = true

            -- Single cast-bar hook re-anchors everything when the bar re-lays-out
            -- (e.g. Edit Mode changes), replacing the two overlapping hooks the old
            -- code installed.
            local castBar = GetBottomAnchorFrame()
            if castBar and castBar ~= UIParent then
                hooksecurefunc(castBar, "SetPoint", function()
                    if not InCombatLockdown() then
                        RepositionAll()
                    end
                end)
            end

            -- ExtraQuestButton visibility affects the buff-bar anchor - but only
            -- when both anchors are on, so the hooks stay off ExtraQuestButton's
            -- frame in every other case.
            if ExtraQuestButton and Perskan.db.profile.anchorExtraQuestButton
                and Perskan.db.profile.anchorBuffBarsToWidgetFrame then
                ExtraQuestButton:HookScript("OnShow", function()
                    if not InCombatLockdown() then RepositionBuffBarsAboveWidget() end
                end)
                ExtraQuestButton:HookScript("OnHide", function()
                    if not InCombatLockdown() then RepositionBuffBarsAboveWidget() end
                end)
            end

            RepositionAll()
        end

        if event == "PLAYER_REGEN_ENABLED" or event == "EDIT_MODE_LAYOUTS_UPDATED" then
            RepositionAll()
        end
    end)
end)
