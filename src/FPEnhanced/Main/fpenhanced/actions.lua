-----------------------------------------------------------------------
-- FPEnhanced 2: scripted moves (sitting down, climbing ladders).
--
-- While an action runs we take over the visitor camera's movement:
--   * AdvanceVisitorWASD: instead of reading your keys, we move you along
--     a list of waypoints by setting tDelta.vDisplace (the same field the
--     game uses to move you).
--   * AdvanceFeet: we set your feet height ourselves (so ladders can lift
--     you off the floor) and keep the state "Ground".
--   * AdvanceCrouch (via Footsteps.fnHeightOverride): lower eye height
--     while seated.
-- Sitting ends when you press a movement key, jump, right-click or click.
-----------------------------------------------------------------------
local global = _G
local ipairs = global.ipairs
local pcall = global.pcall
local type = global.type
local math = global.math

local Actions = {}

Actions.nSeatedEyeHeight = 1.15  -- metres above the floor while sitting
Actions.nClimbSpeed = 1.6        -- metres per second up or down a ladder
Actions.nWalkSpeed = 1.8         -- metres per second for the short moves

-- Current action: nil, or { sKind = "sit"|"climb", tPoints = {...}, nIndex, ... }
local tAction = nil
local bSeated = false
local nEyeBlend = 0      -- 0 standing, 1 seated (smoothed)
local vStandPos = nil    -- where you stood before sitting
local nStandYaw = nil

function Actions.Reset()
    tAction = nil
    bSeated = false
    nEyeBlend = 0
    vStandPos = nil
end

function Actions.IsBusy()
    return tAction ~= nil or bSeated
end

function Actions.IsSeated()
    return bSeated
end

-- tPoints: list of Vector3 (feet positions). fnDone called at the end.
local function Start(sKind, tPoints, fnDone, nYaw)
    tAction = { sKind = sKind, tPoints = tPoints, nIndex = 1, fnDone = fnDone, nYaw = nYaw, vPos = nil }
end

function Actions.StartSit(vSeatFloor, nYaw, vFrom)
    vStandPos = vFrom
    bSeated = false
    Start("sit", { vSeatFloor }, function()
        bSeated = true
    end, nYaw)
end

function Actions.StandUp()
    if not bSeated then
        return
    end
    bSeated = false
    if vStandPos ~= nil then
        Start("stand", { vStandPos }, nil, nil)
    end
end

function Actions.StartClimb(tPoints)
    bSeated = false
    Start("climb", tPoints, nil, nil)
end

local function KeyDown(tWorldAPIs, sBinding)
    local bOk, bDown = pcall(function()
        local tKeys = tWorldAPIs.CameraModeManager:GetKeyBindings()
        return tWorldAPIs.InputManager:GetKeyDown(tKeys[sBinding])
    end)
    return bOk and bDown == true
end

local function WantsToStand(tWorldAPIs)
    for _, s in ipairs({ "Forward", "Backward", "Left", "Right" }) do
        if KeyDown(tWorldAPIs, s) then
            return true
        end
    end
    local bOk, bJump = pcall(function()
        return tWorldAPIs.InputManager:GetKeyPressed("VisitorCamera_Jump")
    end)
    return bOk and bJump == true
end

-- Called instead of the game's AdvanceVisitorWASD while busy.
-- Returns true if we handled movement this frame.
function Actions.StepMovement(tData, tWorldAPIs, nDeltaTime)
    if tAction == nil then
        if bSeated then
            if WantsToStand(tWorldAPIs) then
                Actions.StandUp()
            end
            return true -- no walking while seated
        end
        return false
    end
    local vCurrent = tData.tFinal.vCameraPos + tData.tDelta.vDisplace
    if tAction.vPos == nil then
        local nFeetY = tData.tVisitorData.nFeetY
        tAction.vPos = vCurrent:WithY(type(nFeetY) == "number" and nFeetY or vCurrent:GetY())
    end
    local vTarget = tAction.tPoints[tAction.nIndex]
    local vToGo = vTarget - tAction.vPos
    local nDist = vToGo:Length()
    local nFlat = vToGo:WithY(0):Length()
    local nSpeed = (math.abs(vToGo:GetY()) > nFlat) and Actions.nClimbSpeed or Actions.nWalkSpeed
    local nMove = nSpeed * math.max(0, math.min(nDeltaTime, 0.1))
    if nDist <= nMove or nDist < 0.001 then
        tAction.vPos = vTarget
        tAction.nIndex = tAction.nIndex + 1
    else
        tAction.vPos = tAction.vPos + vToGo * (nMove / nDist)
    end

    -- Move: the game adds vDisplace to your ground position.
    tData.tDelta.vDisplace = tData.tDelta.vDisplace + (tAction.vPos - vCurrent)
    tData.tVisitorData.nTargetFloorY = tAction.vPos:GetY()

    if tAction.nYaw ~= nil then
        pcall(function()
            local vYPR = tData.tFinal.vCameraYPR
            local nNow = vYPR:GetX()
            local nDiff = (tAction.nYaw - nNow + math.pi) % (2 * math.pi) - math.pi
            tData.tFinal.vCameraYPR = vYPR:WithX(nNow + nDiff * math.min(1, nDeltaTime * 6))
        end)
    end

    if tAction.nIndex > #tAction.tPoints then
        local fnDone = tAction.fnDone
        tAction = nil
        if fnDone ~= nil then
            fnDone()
        end
    end
    return true
end

-- Called instead of the game's AdvanceFeet while an action moves you.
function Actions.StepFeet(tData)
    if tAction == nil or tAction.vPos == nil then
        return false
    end
    local tV = tData.tVisitorData
    tV.nFeetY = tAction.vPos:GetY()
    tV.sState = "Ground"
    tV.nVelocityY = 0.0
    return true
end

function Actions.HeightOverride(nHeight, nDeltaTime)
    local bLow = bSeated or (tAction ~= nil and tAction.sKind == "sit")
    local nTarget = bLow and 1 or 0
    nEyeBlend = nEyeBlend + (nTarget - nEyeBlend) * math.min(1, (nDeltaTime or 0.016) * 5)
    if nEyeBlend < 0.001 then
        return nHeight
    end
    return nHeight + (Actions.nSeatedEyeHeight - nHeight) * nEyeBlend
end

function Actions.GetReadout()
    if bSeated then
        return "seated (move, jump or right-click to stand)"
    end
    if tAction ~= nil then
        return tAction.sKind .. " " .. tAction.nIndex .. "/" .. #tAction.tPoints
    end
    return nil
end

return Actions
