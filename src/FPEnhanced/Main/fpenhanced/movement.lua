-----------------------------------------------------------------------
-- FPEnhanced: first person walking, jumping and falling.
--
-- How the game moves you in first person (checked against the Dec 2026
-- build, Components.Cameras.VisitorCamera):
--   * Each step, your new spot is snapped onto the "nav mesh" (paths and
--     terrain that guests can walk on). That snap is the collision.
--   * If the floor under you drops by more than UngroundedThreshold you
--     switch to "Air" and fall with gravity (AirAccelerationY) until you
--     land on the floor again. Jump sets an upward speed (JumpVelocityY).
--   * The Walk key toggles between walking and running. You start walking.
--     Walking speed = Speed.Base x Speed.WalkingMultiplier.
--   * All these numbers are "debug tweakables" the game reads every frame.
--     ACSE lets us change them with api.debug.GetDebugTweakable(name).
--
-- This file sets our tuned values and (for testing) shows a small live
-- readout of what the movement code is doing.
-----------------------------------------------------------------------
local global = _G
---@type Api
---@diagnostic disable-next-line: undefined-field
local api = global.api
local pairs = global.pairs
local pcall = global.pcall
local tostring = global.tostring
local type = global.type
local string = global.string
local math = global.math
local setmetatable = global.setmetatable
local require = global.require

local Collision = require("fpenhanced.collision")

local Movement = {}
Movement.bStepHookFailed = false

-- Tuned values. Game defaults are in the comments.
-- Speeds are metres per second. Jump height = JumpVelocityY^2 / (2 x gravity).
Movement.tTuning = {
    ["Camera.Visitor.Speed.Base"] = 8.0,              -- default 8.0 (running speed)
    ["Camera.Visitor.Speed.WalkingMultiplier"] = 0.5, -- default 0.6 (walk = 4.0 m/s, was 4.8)
    ["Camera.Visitor.JumpVelocityY"] = 5.5,           -- default 4.0 (jump ~1.25 m, was ~0.8 m)
    ["Camera.Visitor.AirAccelerationY"] = 12.0,       -- default 9.8 (gravity, a bit snappier)
    ["Camera.Visitor.AirVelocityCapY"] = 20.0,        -- default 20.0 (max fall speed)
    ["Camera.Visitor.UngroundedThreshold"] = 0.25,    -- default 0.25 (drop before you count as falling)
}

Movement.bApplyTuning = true
Movement.bShowReadout = false -- test builds only (release: false)

-- While you are in the air (after a jump or a fall), path edges no longer
-- hold you back: you land on whatever walkable surface is below you.
-- Walking still stops at edges, so only a deliberate jump takes you off.
Movement.bFreeAirMovement = true

-- Result of the last Apply, for the on-screen marker.
Movement.sLastResult = "not applied yet"

local tCameraData = nil -- the visitor camera's data table, captured each frame
local sAirStatus = "not tried yet" -- for the test readout

local function SetOne(sName, value)
    -- Preferred: ACSE's tweakable table (what the game's GetValue reads).
    local bOk, bDone = pcall(function()
        ---@diagnostic disable-next-line: undefined-field
        local fnGet = api.debug.GetDebugTweakable
        if type(fnGet) ~= "function" then
            return false
        end
        local tTweak = fnGet(sName)
        if tTweak == nil or tTweak.SetValue == nil then
            return false
        end
        tTweak:SetValue(value)
        return tTweak:GetValue() == value
    end)
    if bOk and bDone then
        return "acse"
    end
    -- Fallback: the game's own console command (used by the game's avatar editor).
    local bShell = pcall(function()
        ---@diagnostic disable-next-line: undefined-field
        api.debug.RunShellCommand("SetTweakable " .. sName .. " " .. tostring(value))
    end)
    if bShell then
        return "shell"
    end
    return nil
end

-- Safe to call many times (we call it every time you enter first person).
function Movement.Apply()
    if not Movement.bApplyTuning then
        Movement.sLastResult = "tuning off"
        return
    end
    local nAcse, nShell, nFail = 0, 0, 0
    for sName, value in pairs(Movement.tTuning) do
        local sHow = SetOne(sName, value)
        if sHow == "acse" then
            nAcse = nAcse + 1
        elseif sHow == "shell" then
            nShell = nShell + 1
        else
            nFail = nFail + 1
        end
    end
    if nFail == 0 and nShell == 0 then
        Movement.sLastResult = "tuning ON"
    else
        Movement.sLastResult = string.format("tuning: %d ok, %d console, %d failed", nAcse, nShell, nFail)
    end
end

-- In the air, the game snaps your next step onto the nearest path. Over a
-- path or stairs that is exactly right, so we keep it. Only when that snap
-- pulls you back sideways (you are past an edge, over a gap) do we instead
-- look straight down and use the first walkable surface below you.
Movement.nEdgePullDistance = 0.3 -- metres of sideways pull that means "edge"

local function SidewaysDistance(vA, vB)
    return (vA:WithY(0) - vB:WithY(0)):Length()
end

-- Builds a stand-in for the game's "volumes" API for one movement step.
-- The game calls SnapPositionToNavPart(current + input) to find your next
-- spot. We get in first: walls cut the move short (fpenhanced.collision),
-- then the air rules below, then the "don't change floors" check.
local function MakeStepVolumes(tRealVolumes, tWorldAPIs, tStep)
    local tProxy = {}
    tProxy.SnapPositionToNavPart = function(_self, vTarget, ...)
        -- 1. Walls
        if tStep.vCurrent ~= nil then
            local bOk, vResolved = pcall(Collision.Resolve, tWorldAPIs, tStep.vFeet, vTarget:WithY(tStep.vFeet:GetY()))
            if bOk and vResolved ~= nil then
                vTarget = vResolved:WithY(vTarget:GetY())
            elseif not bOk then
                Collision.NoteError(vResolved)
            end
        end

        local vSnap, tSnapPart = tRealVolumes:SnapPositionToNavPart(vTarget, ...)

        -- 2. In the air: over a gap, look straight down instead of being
        -- pulled back to the edge.
        if tStep.bAir then
            local bOverSurface = false
            if vSnap ~= nil then
                local bOk, nDist = pcall(SidewaysDistance, vSnap, vTarget)
                bOverSurface = (not bOk) or nDist <= Movement.nEdgePullDistance
            end
            if not bOverSurface then
                local bOk, tPart, vHit = pcall(function()
                    local vDown = vTarget - vTarget:WithY(vTarget:GetY() + 1) -- (0, -1, 0)
                    return tRealVolumes:GetNavPartFromRay(vTarget, vDown)
                end)
                if bOk and vHit ~= nil and tPart ~= nil then
                    return vTarget:WithY(vHit:GetY()), tPart
                end
            end
            return vSnap, tSnapPart
        end

        -- 3. Walking: don't let the snap jump you to another floor.
        if tStep.bGround and vSnap ~= nil and tStep.vCurrent ~= nil
            and Collision.IsFloorJump(tStep.vCurrent:GetY(), vSnap:GetY()) then
            return tRealVolumes:SnapPositionToNavPart(tStep.vCurrent, ...)
        end
        return vSnap, tSnapPart
    end
    return setmetatable(tProxy, {
        __index = function(_t, sKey)
            local value = tRealVolumes[sKey]
            if type(value) == "function" then
                return function(_self, ...)
                    return value(tRealVolumes, ...)
                end
            end
            return value
        end,
    })
end

-- Wrap the camera's per-frame functions.
function Movement.PatchCamera(tModule)
    local fnAdvance = tModule.Advance
    tModule.Advance = function(_tData, ...)
        tCameraData = _tData
        return fnAdvance(_tData, ...)
    end

    local fnWASD = tModule.AdvanceVisitorWASD
    tModule.AdvanceVisitorWASD = function(_tData, _tWorldAPIs, ...)
        local bUsable = type(_tData) == "table"
            and type(_tData.tVisitorData) == "table"
            and type(_tWorldAPIs) == "table"
            and _tWorldAPIs.volumes ~= nil
        if not bUsable or Movement.bStepHookFailed then
            return fnWASD(_tData, _tWorldAPIs, ...)
        end
        local tV = _tData.tVisitorData
        local tStep = {
            bAir = Movement.bFreeAirMovement and tV.sState == "Air",
            bGround = tV.sState == "Ground",
        }
        sAirStatus = tStep.bAir and "used" or sAirStatus
        -- Where the game will move you from (same sum the game makes).
        pcall(function()
            local vCurrent = _tData.tFinal.vCameraPos + _tData.tDelta.vDisplace
            tStep.vCurrent = vCurrent
            local nFeetY = tV.nFeetY
            if type(nFeetY) ~= "number" then
                nFeetY = vCurrent:GetY()
            end
            tStep.vFeet = vCurrent:WithY(nFeetY)
        end)
        local tRealVolumes = _tWorldAPIs.volumes
        _tWorldAPIs.volumes = MakeStepVolumes(tRealVolumes, _tWorldAPIs, tStep)
        local bOk, sErr = pcall(fnWASD, _tData, _tWorldAPIs, ...)
        _tWorldAPIs.volumes = tRealVolumes
        if not bOk then
            -- Something in our step code failed: turn it off and carry on normally.
            Movement.bStepHookFailed = true
            sAirStatus = "failed: " .. tostring(sErr)
            Collision.NoteError(sErr)
            return fnWASD(_tData, _tWorldAPIs, ...)
        end
    end
end

function Movement.ForgetCamera()
    tCameraData = nil
end

-- One line describing what the movement code is doing right now, or nil.
function Movement.GetReadout()
    if not Movement.bShowReadout or tCameraData == nil then
        return nil
    end
    local bOk, sText = pcall(function()
        local tV = tCameraData.tVisitorData
        if tV == nil then
            return nil
        end
        local sState = tostring(tV.sState)
        local sMode = tV.bWalking and "walking" or "running"
        if tV.bCrouching then
            sMode = "crouching"
        end
        local sFloor = "?"
        if type(tV.nFeetY) == "number" and type(tV.nTargetFloorY) == "number" then
            sFloor = string.format("%.1f m", math.max(0, tV.nFeetY - tV.nTargetFloorY))
        end
        local sExtra = ""
        if Movement.fnExtraReadout ~= nil then
            local bOkX, sX = pcall(Movement.fnExtraReadout)
            if bOkX and sX ~= nil then
                sExtra = " | " .. sX
            end
        end
        return string.format("FP test: %s | %s | above floor %s%s", sState, sMode, sFloor, sExtra)
    end)
    if bOk then
        return sText
    end
    return nil
end

return Movement
