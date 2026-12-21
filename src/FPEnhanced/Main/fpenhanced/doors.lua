-----------------------------------------------------------------------
-- FPEnhanced: open and close doors and gates from first person.
--
-- How it works (checked against the Dec 2026 build):
--   * The game's animated doors (and gates) are "trigger target" scenery.
--     Their info panel has an Activation setting: Loop, Open, Closed,
--     Open for X seconds, or On trigger only. The game calls this the
--     door's trigger type (sequence API: TriggerType_Opened / _Closed).
--   * The first person interaction code (Helpers.VisitorCameraTargetUtils)
--     only looks at rides, flume stairs and sequencer triggers. We add
--     doors: look at a door within reach and click to open or close it.
--     Clicking simply flips the door's Activation between Open and Closed.
--   * A door set to "On trigger only" is controlled by your event
--     sequencer, so we show it as locked and leave it alone. That lets a
--     story decide when a door opens.
-----------------------------------------------------------------------
local global = _G
---@type Api
---@diagnostic disable-next-line: undefined-field
local api = global.api
local ipairs = global.ipairs
local pcall = global.pcall
local tostring = global.tostring
local type = global.type
local math = global.math

local Doors = {}

Doors.bEnabled = true
Doors.nReach = 4.0        -- metres from your eyes to the door's middle
Doors.nMaxAngle = 35.0    -- degrees off the centre of your view
Doors.nMaxResults = 80    -- safety cap on how many nearby objects we check
Doors.bShowOtherAnimated = false -- test builds: name other animated scenery you look at

-- Called with a short message to show on screen (set by visitorcamerahooks).
Doors.fnNotify = nil

-- Interaction names we add (the game's own are BoardTrain, PlaySequence, ...)
Doors.OPEN = "FPEDoorOpen"
Doors.CLOSE = "FPEDoorClose"
Doors.LOCKED = "FPEDoorLocked"
Doors.OTHER = "FPEAnimatedOther"
Doors.TARGET = "FPEDoor"
Doors.TARGET_OTHER = "FPEAnimated"

local tModeNames = {
    "TriggerUIMode_Door", "TriggerUIMode_Continuous", "TriggerUIMode_ContinuousAllowStrobe",
    "TriggerUIMode_Single", "TriggerUIMode_SingleAllowLoop", "TriggerUIMode_Screen",
    "TriggerUIMode_Light", "TriggerUIMode_ShootableTarget", "TriggerUIMode_Speaker",
    "TriggerUIMode_Hidden",
}

-- entity ID -> placement part ID (or false), so we don't re-check every frame
local tPartCache = {}
local nCacheSize = 0

function Doors.ResetCache()
    tPartCache = {}
    nCacheSize = 0
end

local function Literal(sText)
    return "[STRING_LITERAL:Value=|" .. sText .. "|]"
end

local function Notify(sText)
    if Doors.fnNotify ~= nil then
        pcall(Doors.fnNotify, sText)
    end
end

local function PartIDForEntity(tWorldAPIs, nEntityID)
    local cached = tPartCache[nEntityID]
    if cached ~= nil then
        return cached or nil
    end
    local placement = tWorldAPIs.placement
    local nID = nEntityID
    local nPartID = nil
    for _ = 1, 6 do
        if nID == nil or nID == api.entity.NullEntityID then
            break
        end
        local bOk, nPart = pcall(placement.EntityIDToPlacementID, placement, nID)
        if bOk and nPart then
            nPartID = nPart
            break
        end
        local bOkParent, nParent = pcall(api.transform.GetParent, nID)
        if not bOkParent then
            break
        end
        nID = nParent
    end
    if nCacheSize > 4000 then
        Doors.ResetCache()
    end
    tPartCache[nEntityID] = nPartID or false
    nCacheSize = nCacheSize + 1
    return nPartID
end

-- Returns the trigger UI mode of a placed part, or nil if it has none.
local function GetUIMode(sequence, nPartID)
    local bOk, nMode = pcall(sequence.GetTriggerUIMode, sequence, nPartID)
    if bOk then
        return nMode
    end
    return nil
end

local function GetModeName(sequence, nMode)
    for _, sName in ipairs(tModeNames) do
        local bOk, nValue = pcall(function() return sequence[sName] end)
        if bOk and nValue ~= nil and nValue == nMode then
            return (sName:gsub("TriggerUIMode_", ""))
        end
    end
    return tostring(nMode)
end

-- Current state of a door: bLocked, bOpen, nType
function Doors.GetState(tWorldAPIs, nPartID)
    local sequence = tWorldAPIs.sequence
    local tState = { bLocked = false, bOpen = false, nType = nil }
    local bOkC, bControlled = pcall(sequence.GetPartTriggerControlled, sequence, nPartID)
    if bOkC and bControlled == true then
        tState.bLocked = true
    end
    local bOkD, tData = pcall(sequence.GetTriggerTargetPropData, sequence, nPartID)
    if bOkD and type(tData) == "table" then
        tState.nType = tData.nType
    end
    tState.bOpen = (tState.nType ~= nil and tState.nType == sequence.TriggerType_Opened)
    return tState
end

-- For wall collision: is this physics entity part of a door you can walk
-- through right now? Doors set to Open, Loop or "open for X seconds" let
-- you through; Closed doors and "On trigger only" doors stay solid.
function Doors.IsPassableDoorEntity(_tCameraAPIs, nEntityID)
    if nEntityID == nil then
        return false
    end
    local tWorldAPIs = api.world.GetWorldAPIs()
    if tWorldAPIs == nil or tWorldAPIs.sequence == nil or tWorldAPIs.placement == nil then
        return false
    end
    local sequence = tWorldAPIs.sequence
    local nPartID = PartIDForEntity(tWorldAPIs, nEntityID)
    if nPartID == nil or GetUIMode(sequence, nPartID) ~= sequence.TriggerUIMode_Door then
        return false
    end
    local tState = Doors.GetState(tWorldAPIs, nPartID)
    if tState.bLocked or tState.nType == nil then
        return false
    end
    return tState.nType ~= sequence.TriggerType_Closed
end

local function GetXYZ(v)
    return v:GetX(), v:GetY(), v:GetZ()
end

-- Find the door (or other animated scenery) you are looking at.
function Doors.Find(vCameraPos, vForwards, tWorldAPIs)
    if not Doors.bEnabled or tWorldAPIs == nil or tWorldAPIs.sequence == nil then
        return nil
    end
    local sequence = tWorldAPIs.sequence
    local nDoorMode = sequence.TriggerUIMode_Door

    local tSeen = {}
    local tBest = nil
    local nBestScore = nil
    local nChecked = 0
    local fx, fy, fz = GetXYZ(vForwards)
    local cx, cy, cz = GetXYZ(vCameraPos)

    for _, sFlag in ipairs({ "Flag_Scenery", "Flag_Prop", "Flag_Building" }) do
        local nFlag = api.spatial[sFlag]
        if nFlag ~= nil then
            local bOk, tResults = pcall(api.spatial.SphereQuery, vCameraPos, Doors.nReach + 2.0, nFlag)
            if bOk and type(tResults) == "table" then
                for _, nEntityID in ipairs(tResults) do
                    if nChecked >= Doors.nMaxResults then
                        break
                    end
                    if not tSeen[nEntityID] then
                        tSeen[nEntityID] = true
                        nChecked = nChecked + 1
                        local nPartID = PartIDForEntity(tWorldAPIs, nEntityID)
                        local nMode = nPartID and GetUIMode(sequence, nPartID) or nil
                        if nMode ~= nil and (nMode == nDoorMode or Doors.bShowOtherAnimated) then
                            local bOkBox, vMin, vMax = pcall(api.spatial.GetShapeAABB, nEntityID)
                            if bOkBox and vMin ~= nil and vMax ~= nil then
                                local vCentre = (vMin + vMax) * 0.5
                                local px, py, pz = GetXYZ(vCentre)
                                -- Aim at the door at eye height, like the game does for ride gates.
                                local nLow, nHigh = vMin:GetY(), vMax:GetY()
                                local nEye = math.max(nLow, math.min(nHigh, cy))
                                py = nEye
                                vCentre = vCentre:WithY(nEye)
                                local dx, dy, dz = px - cx, py - cy, pz - cz
                                local nDist = math.sqrt(dx * dx + dy * dy + dz * dz)
                                if nDist <= Doors.nReach and nDist > 0.01 then
                                    local nCos = (dx * fx + dy * fy + dz * fz) / nDist
                                    nCos = math.max(-1.0, math.min(1.0, nCos))
                                    local nAngle = math.deg(math.acos(nCos))
                                    if nAngle <= Doors.nMaxAngle then
                                        -- Prefer doors over other animated things, then what's
                                        -- closest to the centre of view.
                                        local nScore = nAngle + nDist * 2.0
                                        if nMode ~= nDoorMode then
                                            nScore = nScore + 1000.0
                                        end
                                        if nBestScore == nil or nScore < nBestScore then
                                            nBestScore = nScore
                                            tBest = {
                                                sType = (nMode == nDoorMode) and Doors.TARGET or Doors.TARGET_OTHER,
                                                nEntityID = nEntityID,
                                                nPartID = nPartID,
                                                nUIMode = nMode,
                                                vPosition = vCentre,
                                                nDistanceSq = nDist * nDist,
                                            }
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return tBest
end

function Doors.IsOurs(tTarget)
    return type(tTarget) == "table" and (tTarget.sType == Doors.TARGET or tTarget.sType == Doors.TARGET_OTHER)
end

function Doors.TestInteraction(tTarget, tWorldAPIs)
    if tTarget.sType == Doors.TARGET_OTHER then
        return { sInteraction = Doors.OTHER }
    end
    local tState = Doors.GetState(tWorldAPIs, tTarget.nPartID)
    if tState.bLocked then
        return { sInteraction = Doors.LOCKED }
    end
    if tState.bOpen then
        return { sInteraction = Doors.CLOSE }
    end
    return { sInteraction = Doors.OPEN }
end

function Doors.GetInteractionString(tTarget, tTestResult, tWorldAPIs)
    local s = tTestResult.sInteraction
    if s == Doors.OPEN then
        return Literal("Open")
    elseif s == Doors.CLOSE then
        return Literal("Close")
    elseif s == Doors.LOCKED then
        return Literal("Locked")
    elseif s == Doors.OTHER then
        return Literal("FP test: animated scenery (" .. GetModeName(tWorldAPIs.sequence, tTarget.nUIMode) .. "), not a door")
    end
    return nil
end

-- Returns a result table if handled (the game treats that as "done"),
-- or nil if nothing happened.
function Doors.TriggerInteraction(tTarget, tTestResult, tWorldAPIs)
    local s = tTestResult.sInteraction
    if s ~= Doors.OPEN and s ~= Doors.CLOSE then
        return nil
    end
    local sequence = tWorldAPIs.sequence
    local nNewType = (s == Doors.OPEN) and sequence.TriggerType_Opened or sequence.TriggerType_Closed
    local bOk, sErr = pcall(sequence.SetTriggerType, sequence, tTarget.nPartID, nNewType)
    if not bOk then
        Notify("FPEnhanced: door error: " .. tostring(sErr))
        return nil
    end
    local tAfter = Doors.GetState(tWorldAPIs, tTarget.nPartID)
    if tAfter.nType ~= nNewType then
        Notify("FPEnhanced: the door ignored us (type is " .. tostring(tAfter.nType) .. ")")
    end
    return {}
end

-- Other things you can use (seats, ladders): set by visitorcamerahooks to
-- fpenhanced.props. Same functions as Doors: Find, IsOurs, TestInteraction,
-- GetInteractionString, TriggerInteraction.
Doors.tExtra = nil

-- Which of our providers owns this target (Doors, the extra one, or nil)?
local function Owner(tTarget)
    if Doors.IsOurs(tTarget) then
        return Doors
    end
    if Doors.tExtra ~= nil and Doors.tExtra.IsOurs(tTarget) then
        return Doors.tExtra
    end
    return nil
end

-- Wrap the game's interaction helpers so doors (and seats, ladders) join
-- rides and sequencers.
function Doors.PatchTargetUtils(tModule)
    local fnFind = tModule.FindInteractionTarget
    local fnTest = tModule.TestInteraction
    local fnString = tModule.GetInteractionString
    local fnBlocker = tModule.GetBlockerString
    local fnTrigger = tModule.TriggerInteraction

    tModule.FindInteractionTarget = function(vCameraPos, vForwards, tWorldAPIs, ...)
        local tTarget = fnFind(vCameraPos, vForwards, tWorldAPIs, ...)
        local bOk, tDoor = pcall(Doors.Find, vCameraPos, vForwards, tWorldAPIs)
        if bOk and tDoor ~= nil then
            if tTarget == nil then
                tTarget = tDoor
            elseif tDoor.sType == Doors.TARGET and tDoor.nDistanceSq < (tTarget.nDistanceSq or 1e9) then
                -- A ride gate or sequencer wins unless a real door is clearly closer.
                tTarget = tDoor
            end
        end
        if Doors.tExtra ~= nil then
            local bOkX, tProp = pcall(Doors.tExtra.Find, vCameraPos, vForwards, tWorldAPIs)
            if bOkX and tProp ~= nil then
                if tProp.sKind == "stand" or tTarget == nil
                    or tProp.nDistanceSq < (tTarget.nDistanceSq or 1e9) then
                    tTarget = tProp
                end
            end
        end
        return tTarget
    end

    tModule.TestInteraction = function(tTarget, tWorldAPIs, ...)
        local tOwner = Owner(tTarget)
        if tOwner ~= nil then
            local bOk, tResult = pcall(tOwner.TestInteraction, tTarget, tWorldAPIs)
            if bOk then
                return tResult
            end
            Notify("FPEnhanced: " .. tostring(tResult))
            return nil
        end
        return fnTest(tTarget, tWorldAPIs, ...)
    end

    tModule.GetInteractionString = function(tTarget, tTestResult, tWorldAPIs, ...)
        local tOwner = Owner(tTarget)
        if tOwner ~= nil then
            if tTestResult == nil then
                return nil
            end
            local bOk, sText = pcall(tOwner.GetInteractionString, tTarget, tTestResult, tWorldAPIs)
            if bOk then
                return sText
            end
            return nil
        end
        return fnString(tTarget, tTestResult, tWorldAPIs, ...)
    end

    tModule.GetBlockerString = function(tTarget, tTestResult, tWorldAPIs, ...)
        if Owner(tTarget) ~= nil then
            return nil
        end
        return fnBlocker(tTarget, tTestResult, tWorldAPIs, ...)
    end

    tModule.TriggerInteraction = function(tTarget, tTestResult, tWorldAPIs, ...)
        local tOwner = Owner(tTarget)
        if tOwner ~= nil then
            if tTestResult == nil then
                return nil
            end
            local bOk, tResult = pcall(tOwner.TriggerInteraction, tTarget, tTestResult, tWorldAPIs)
            if bOk then
                return tResult
            end
            Notify("FPEnhanced: error: " .. tostring(tResult))
            return nil
        end
        return fnTrigger(tTarget, tTestResult, tWorldAPIs, ...)
    end
end

-- Exposed for props.lua.
Doors.PartIDForEntity = PartIDForEntity

return Doors
