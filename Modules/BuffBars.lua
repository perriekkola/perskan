-- BuffBarCooldownViewer positioning + ExtraQuestButton anchoring.
--
-- Settings that live here:
--   * anchorBuffBarsToWidgetFrame - park the viewer above the cast bar
--   * anchorExtraQuestButton      - park ExtraQuestButton above the cast bar
--
-- The anchors are held by a slow poll on a frame of our own that puts a frame back only when
-- it has drifted. Events alone can't do it: Edit Mode re-anchors the viewer, and the
-- ExtraQuestButton addon re-applies its own saved position, both in response to the same
-- EDIT_MODE_LAYOUTS_UPDATED we would be reacting to, so whoever handles it last wins. The
-- poll also replaces hooks that ran inside Blizzard's execution. Repositioning is protected,
-- so it waits out combat, and it stands aside while Edit Mode is open. These settings can't
-- cleanly revert an Edit-Mode-owned frame at runtime, so the settings window asks for a
-- reload on change.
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

-- Until the first cast after a reload, the cast bar isn't where it belongs. Edit Mode's
-- initSystemAnchor parks every system at UIParent's TOPLEFT 0,0, and a cast bar left in its
-- default position is then handed to BottomManagedFrameContainer, whose AddManagedFrame
-- ignores frames that aren't shown. The hidden cast bar sits in the corner until a cast
-- shows it, and anything anchored to it goes there too.
local function CastBarIsParked(castBar)
    if castBar:GetNumPoints() == 0 then return true end

    local point, relativeTo, _, x, y = castBar:GetPoint(1)
    return point == "TOPLEFT" and relativeTo == UIParent
        and math.abs(x) < 0.1 and math.abs(y) < 0.1
end

local CONTAINER_SPACING = 10    -- ManagedFrameContainer's spacing
local standIn

-- A frame of our own in the slot the cast bar will take when it first shows: centred, on top
-- of whatever the managed container already holds above the action bars.
local function GetCastBarStandIn(castBar)
    standIn = standIn or CreateFrame("Frame", nil, UIParent)

    local scale = castBar:GetScale()
    standIn:SetSize(castBar:GetWidth() * scale, castBar:GetHeight() * scale)

    -- Read the container's offset rather than anchoring to it: empty, it has no height.
    local y = castBar.bottomPadding or 0
    local container = BottomManagedFrameContainer
    if container then
        y = y + (select(5, container:GetPoint(1)) or 0)
        local height = container:GetHeight()
        if height > 1 then
            y = y + height + CONTAINER_SPACING
        end
    end

    standIn:ClearAllPoints()
    standIn:SetPoint("BOTTOM", UIParent, "BOTTOM", 0, y)
    return standIn
end

-- What "the cast bar" means for the anchors right now.
local function GetBottomAnchorFrame()
    local castBar = PlayerCastingBarFrame
    if not castBar then return UIParent end
    if CastBarIsParked(castBar) then return GetCastBarStandIn(castBar) end
    return castBar
end

-- Put frame's BOTTOM yOffset above anchor's TOP, unless it is there already.
local function HoldAbove(frame, anchor, yOffset)
    local point, relativeTo, relativePoint, x, y = frame:GetPoint(1)
    if frame:GetNumPoints() == 1 and point == "BOTTOM" and relativeTo == anchor
        and relativePoint == "TOP" and math.abs(x) < 0.1 and math.abs(y - yOffset) < 0.1 then
        return
    end

    frame:ClearAllPoints()
    frame:SetPoint("BOTTOM", anchor, "TOP", 0, yOffset)
end

-- Each frame gets its own pcall: SetPoint can raise under the 12.1 security model, and one
-- frame refusing to move must not stop the other from being anchored.
local function HoldAnchors()
    if InCombatLockdown() then return end
    if EditModeManagerFrame and EditModeManagerFrame:IsShown() then return end

    local profile = Perskan.db.profile
    local castBar = GetBottomAnchorFrame()
    local questButton = profile.anchorExtraQuestButton and ExtraQuestButton

    if questButton then
        pcall(HoldAbove, questButton, castBar, 20)
    end

    if profile.anchorBuffBarsToWidgetFrame and BuffBarCooldownViewer then
        if questButton and questButton:IsShown() then
            pcall(HoldAbove, BuffBarCooldownViewer, questButton, 15)
        else
            pcall(HoldAbove, BuffBarCooldownViewer, castBar, 20)
        end
    end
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

local ANCHOR_INTERVAL = 0.2

Perskan:RegisterModule("BuffBars", function(self)
    -- Both settings are reload-gated, so reading them once at login is the whole story.
    if not (self.db.profile.anchorBuffBarsToWidgetFrame or self.db.profile.anchorExtraQuestButton) then
        return
    end

    local elapsedSince = 0
    CreateFrame("Frame"):SetScript("OnUpdate", function(_, elapsed)
        elapsedSince = elapsedSince + elapsed
        if elapsedSince < ANCHOR_INTERVAL then return end
        elapsedSince = 0
        HoldAnchors()
    end)
end)

-- Registered apart from the anchoring so neither can take the other down.
Perskan:RegisterModule("TrackedBarStacking", function(self)
    self:ApplyTrackedBarStacking()
end)
