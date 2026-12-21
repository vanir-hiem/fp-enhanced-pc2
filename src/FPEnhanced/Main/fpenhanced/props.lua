-----------------------------------------------------------------------
-- FPEnhanced 2: things you can use in first person - seats and ladders.
--
-- How we recognise them (checked against the Dec 2026 build): every placed
-- piece has a resource name, read with placement:GetPartResourceName(part),
-- e.g. "AQ_Bench_01", "AQ_PicnicBench_02", "AQ_Wall_Bevelled_Ladder_01_4m",
-- "PoolLadder". We match words in that name:
--   seats:   bench, seat, chair, stool, sofa, couch, throne, picnic
--   tables:  table (sit at the side of the table facing you)
--   ladders: ladder
-- Look at one within reach and click: Sit / Climb up / Climb down.
-----------------------------------------------------------------------
local global = _G
---@type Api
---@diagnostic disable-next-line: undefined-field
local api = global.api
local ipairs = global.ipairs
local pcall = global.pcall
local require = global.require
local string = global.string
local tostring = global.tostring
local type = global.type
local math = global.math

local Actions = require("fpenhanced.actions")
local CameraUtils = require("Components.Cameras.CameraUtils")

local Props = {}

Props.bSeats = true
Props.bLadders = true
Props.nReach = 3.5
Props.nMaxAngle = 30.0
Props.nMaxResults = 80
Props.bFlipBenchFacing = false -- if you end up facing the backrest, set true

Props.tSeatWords = { "bench", "seat", "chair", "stool", "sofa", "couch", "throne" }
Props.tTableWords = { "table" }
Props.tIgnoreWords = { "coral", "tabletop", "timetable", "signpost", "parasol", "canop", "umbrella", "stable", "vegetable" }
Props.tLadderWords = { "ladder" }

Props.SIT = "FPESit"
Props.CLIMB_UP = "FPEClimbUp"
Props.CLIMB_DOWN = "FPEClimbDown"
Props.STAND = "FPEStand"
Props.NO_CLIMB = "FPENoClimb"
Props.TARGET = "FPEProp"

-- Supplied by visitorcamerahooks: function(tWorldAPIs, nEntityID) -> partID
Props.fnPartIDForEntity = nil
-- The visitor camera's own APIs (volumes etc.), saved each frame.
Props.tCameraAPIs = nil
Props.tCameraData = nil

local tKindCache = {} -- partID -> "seat"|"table"|"ladder"|false
local tLastName = nil

function Props.ResetCache()
    tKindCache = {}
end

local function HasWord(sName, tWords)
    for _, s in ipairs(tWords) do
        if string.find(sName, s, 1, true) then
            return true
        end
    end
    return false
end

local function KindForPart(tWorldAPIs, nPartID)
    local cached = tKindCache[nPartID]
    if cached ~= nil then
        return cached or nil
    end
    local sKind = false
    local bOk, sName = pcall(tWorldAPIs.placement.GetPartResourceName, tWorldAPIs.placement, nPartID)
    if bOk and type(sName) == "string" then
        local sLower = string.lower(sName)
        tLastName = sName
        if not HasWord(sLower, Props.tIgnoreWords) then
            if Props.bLadders and HasWord(sLower, Props.tLadderWords) then
                sKind = "ladder"
            elseif Props.bSeats and string.find(sLower, "picnic", 1, true) then
                sKind = "picnic"
            elseif Props.bSeats and HasWord(sLower, Props.tTableWords) then
                sKind = "table"
            elseif Props.bSeats and HasWord(sLower, Props.tSeatWords) then
                sKind = "seat"
            end
        end
    end
    tKindCache[nPartID] = sKind
    return sKind or nil
end

local function GetXYZ(v)
    return v:GetX(), v:GetY(), v:GetZ()
end

function Props.Find(vCameraPos, vForwards, tWorldAPIs)
    if not (Props.bSeats or Props.bLadders) or tWorldAPIs == nil or tWorldAPIs.placement == nil then
        return nil
    end
    if Actions.IsSeated() then
        return { sType = Props.TARGET, sKind = "stand", vPosition = vCameraPos, nDistanceSq = 0 }
    end
    if Actions.IsBusy() then
        return nil
    end
    local fx, fy, fz = GetXYZ(vForwards)
    local cx, cy, cz = GetXYZ(vCameraPos)
    local tSeen = {}
    local nChecked = 0
    local tBest, nBestScore = nil, nil
    for _, sFlag in ipairs({ "Flag_Scenery", "Flag_Prop", "Flag_Building" }) do
        local nFlag = api.spatial[sFlag]
        if nFlag ~= nil then
            local bOk, tResults = pcall(api.spatial.SphereQuery, vCameraPos, Props.nReach + 2.0, nFlag)
            if bOk and type(tResults) == "table" then
                for _, nEntityID in ipairs(tResults) do
                    if nChecked >= Props.nMaxResults then
                        break
                    end
                    if not tSeen[nEntityID] then
                        tSeen[nEntityID] = true
                        nChecked = nChecked + 1
                        local nPartID = Props.fnPartIDForEntity and Props.fnPartIDForEntity(tWorldAPIs, nEntityID)
                        local sKind = nPartID and KindForPart(tWorldAPIs, nPartID) or nil
                        if sKind ~= nil then
                            local bOkBox, vMin, vMax = pcall(api.spatial.GetShapeAABB, nEntityID)
                            if bOkBox and vMin ~= nil and vMax ~= nil then
                                local vCentre = (vMin + vMax) * 0.5
                                local nAimY = math.max(vMin:GetY(), math.min(vMax:GetY(), cy))
                                local px, py, pz = vCentre:GetX(), nAimY, vCentre:GetZ()
                                local dx, dy, dz = px - cx, py - cy, pz - cz
                                local nDist = math.sqrt(dx * dx + dy * dy + dz * dz)
                                if nDist <= Props.nReach and nDist > 0.01 then
                                    local nCos = math.max(-1, math.min(1, (dx * fx + dy * fy + dz * fz) / nDist))
                                    local nAngle = math.deg(math.acos(nCos))
                                    if nAngle <= Props.nMaxAngle then
                                        local nScore = nAngle + nDist * 2.0
                                        if nBestScore == nil or nScore < nBestScore then
                                            nBestScore = nScore
                                            tBest = {
                                                sType = Props.TARGET,
                                                sKind = sKind,
                                                nEntityID = nEntityID,
                                                nPartID = nPartID,
                                                vMin = vMin,
                                                vMax = vMax,
                                                vPosition = vCentre:WithY(nAimY),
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

function Props.IsOurs(tTarget)
    return type(tTarget) == "table" and tTarget.sType == Props.TARGET
end

local function FeetPos()
    local tData = Props.tCameraData
    if tData == nil or tData.tFinal == nil then
        return nil
    end
    local v = tData.tFinal.vCameraPos
    local nFeetY = tData.tVisitorData and tData.tVisitorData.nFeetY
    if type(nFeetY) == "number" then
        v = v:WithY(nFeetY)
    end
    return v
end

local function NavBelow(vFrom)
    local volumes = Props.tCameraAPIs and Props.tCameraAPIs.volumes
    if volumes == nil then
        return nil
    end
    local bOk, tPart, vHit = pcall(function()
        local vDown = vFrom - vFrom:WithY(vFrom:GetY() + 1)
        return volumes:GetNavPartFromRay(vFrom, vDown)
    end)
    if bOk and tPart ~= nil and vHit ~= nil then
        return vHit
    end
    return nil
end

-- Work out the climb: returns list of waypoints or nil.
local function PlanClimb(tTarget, vFeet)
    local vCentre = (tTarget.vMin + tTarget.vMax) * 0.5
    local vAway = (vCentre - vFeet):WithY(0)
    local nLen = vAway:Length()
    if nLen < 0.01 then
        return nil
    end
    vAway = vAway * (1.0 / nLen)
    local nTop, nBottom = tTarget.vMax:GetY(), tTarget.vMin:GetY()
    local bUp = vFeet:GetY() < (nTop + nBottom) * 0.5
    local vFlatCentre = vCentre:WithY(0)
    for _, nOut in ipairs({ 0.8, 1.2, 0.5, 1.6 }) do
        local vLand = vFlatCentre + vAway * nOut
        local vHit
        if bUp then
            vHit = NavBelow(vLand:WithY(nTop + 1.0))
            if vHit ~= nil and vHit:GetY() < vFeet:GetY() + 1.0 then
                vHit = nil
            end
        else
            vHit = NavBelow(vLand:WithY(vFeet:GetY() - 0.4))
            if vHit ~= nil and vHit:GetY() > vFeet:GetY() - 1.0 then
                vHit = nil
            end
        end
        if vHit ~= nil then
            local nSide = bUp and -0.45 or 0.45
            local vNear = vFlatCentre + vAway * nSide
            return {
                vNear:WithY(vFeet:GetY()),
                vNear:WithY(vHit:GetY()),
                vHit,
            }, bUp
        end
    end
    return nil, bUp
end

local function PlanSeat(tTarget, vFeet)
    local vMin, vMax = tTarget.vMin, tTarget.vMax
    local vCentre = (vMin + vMax) * 0.5
    local nFloorY = vFeet:GetY()
    if tTarget.sKind == "seat" then
        local vDir = nil
        pcall(function()
            local tT = api.transform.CalculateWorldTransform(tTarget.nEntityID)
            vDir = tT:GetOr():GetF():WithY(0)
        end)
        if vDir == nil or vDir:Length() < 0.01 then
            vDir = (vFeet - vCentre):WithY(0)
        end
        if Props.bFlipBenchFacing then
            vDir = vDir * -1
        end
        return vCentre:WithY(nFloorY), vDir
    end
    -- Tables: sit on the side facing you. Picnic tables have their benches
    -- inside the box, ordinary tables need a chair just outside it.
    local vToMe = (vFeet - vCentre):WithY(0)
    local nLen = vToMe:Length()
    if nLen < 0.01 then
        return nil
    end
    vToMe = vToMe * (1.0 / nLen)
    local hx = (vMax:GetX() - vMin:GetX()) * 0.5
    local hz = (vMax:GetZ() - vMin:GetZ()) * 0.5
    local ax, az = math.abs(vToMe:GetX()), math.abs(vToMe:GetZ())
    local nEdge = math.min(ax > 0.001 and hx / ax or 1e9, az > 0.001 and hz / az or 1e9)
    local nOut = (tTarget.sKind == "picnic") and math.max(0, nEdge - 0.25) or (nEdge + 0.35)
    local vSeat = vCentre:WithY(nFloorY) + vToMe * nOut
    return vSeat, vToMe * -1
end

local function YawFromDir(vDir)
    local bOk, vYPR = pcall(CameraUtils.YPRFromDir, vDir)
    if bOk and vYPR ~= nil then
        return vYPR:GetX()
    end
    return math.atan(vDir:GetX(), vDir:GetZ())
end

function Props.TestInteraction(tTarget)
    if tTarget.sKind == "stand" then
        return { sInteraction = Props.STAND }
    end
    local vFeet = FeetPos()
    if vFeet == nil then
        return nil
    end
    if tTarget.sKind == "ladder" then
        local tPoints, bUp = PlanClimb(tTarget, vFeet)
        if tPoints == nil then
            return { sInteraction = Props.NO_CLIMB }
        end
        return { sInteraction = bUp and Props.CLIMB_UP or Props.CLIMB_DOWN, tPoints = tPoints }
    end
    local vSeat, vFace = PlanSeat(tTarget, vFeet)
    if vSeat == nil then
        return nil
    end
    return { sInteraction = Props.SIT, vSeat = vSeat, vFace = vFace }
end

local function Literal(sText)
    return "[STRING_LITERAL:Value=|" .. sText .. "|]"
end

function Props.GetInteractionString(_tTarget, tTestResult)
    local s = tTestResult.sInteraction
    if s == Props.SIT then
        return Literal("Sit")
    elseif s == Props.STAND then
        return Literal("Stand up")
    elseif s == Props.CLIMB_UP then
        return Literal("Climb up")
    elseif s == Props.CLIMB_DOWN then
        return Literal("Climb down")
    elseif s == Props.NO_CLIMB then
        return Literal("Ladder (no floor found at the other end)")
    end
    return nil
end

function Props.TriggerInteraction(_tTarget, tTestResult)
    local s = tTestResult.sInteraction
    if s == Props.STAND then
        Actions.StandUp()
        return {}
    elseif s == Props.SIT then
        Actions.StartSit(tTestResult.vSeat, YawFromDir(tTestResult.vFace), FeetPos())
        return {}
    elseif s == Props.CLIMB_UP or s == Props.CLIMB_DOWN then
        Actions.StartClimb(tTestResult.tPoints)
        return {}
    end
    return nil
end

function Props.GetLastName()
    return tostring(tLastName)
end

return Props
