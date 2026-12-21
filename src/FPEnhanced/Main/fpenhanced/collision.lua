-----------------------------------------------------------------------
-- FPEnhanced 2: solid walls and scenery in first person.
--
-- How it works (checked against the Dec 2026 build):
--   * The game only keeps you on the "nav mesh" (paths and terrain).
--     Scenery, walls and buildings are not part of it, so you walk
--     straight through them.
--   * Scenery does have physics shapes. The game's vehicle camera uses
--     api.physics.SphereSweep(world, vFrom, vTo, nRadius, nFlags, nMax)
--     against "MainPhysicsWorld" to stop at walls. Each result has
--     nEntityID, nDistance (metres along the sweep) and surface info.
--   * Each step we sweep two body-sized spheres (waist and head height)
--     from where you are to where you are going. If one hits, you stop
--     just short of the wall and slide along it.
--   * Low things (kerbs, rugs, rubble) are below the waist sphere, so
--     they don't block you.
--   * Open doors: their collision shape may not move with the animation,
--     so doors that are open (or animating) let you through.
--   * No falling between floors: while you walk, the game may "snap" you
--     onto a path on another floor. We refuse a walking step that would
--     drop or lift you more than nMaxStepDrop metres in one go.
-----------------------------------------------------------------------
local global = _G
---@type Api
---@diagnostic disable-next-line: undefined-field
local api = global.api
local ipairs = global.ipairs
local pcall = global.pcall
local require = global.require
local tostring = global.tostring
local type = global.type
local math = global.math

local Vector3 = require("Vector3")

local Collision = {}

-- Settings
Collision.bEnabled = true
Collision.nRadius = 0.28           -- body radius in metres
Collision.tHeights = { 0.85, 1.45 } -- sphere centres above your feet (waist, head)
Collision.nSkin = 0.06             -- stop this far short of a wall
Collision.bOpenDoorsPassable = true
Collision.bBlockFloorDrops = true
Collision.nMaxStepDrop = 1.0       -- metres: bigger sudden height change while walking is refused
Collision.nMaxResults = 8
Collision.tFlagNames = {
    "Flag_Building", "Flag_Prop", "Flag_Scenery", "Flag_Tree",
    "Flag_TrackScenery", "Flag_FlatRideScenery",
}

-- Set by visitorcamerahooks: function(tWorldAPIs, nEntityID) -> true if an open door.
Collision.fnIsOpenDoor = nil

-- State
local nWorldID = nil
local nFlags = nil
local tStats = { nHits = 0, nDoorPasses = 0, nDropsBlocked = 0, sLast = "no walls yet", sError = nil }

function Collision.Reset()
    nWorldID = nil
    nFlags = nil
    tStats = { nHits = 0, nDoorPasses = 0, nDropsBlocked = 0, sLast = "no walls yet", sError = nil }
end

function Collision.GetWorld()
    if nWorldID == nil then
        local bOk, nID = pcall(api.entity.FindEntityByName, "MainPhysicsWorld")
        if bOk and nID ~= nil and nID ~= api.entity.NullEntityID then
            nWorldID = nID
        end
    end
    return nWorldID
end

function Collision.GetFlags()
    if nFlags == nil then
        local n = 0
        for _, sName in ipairs(Collision.tFlagNames) do
            local v = api.physics[sName]
            if type(v) == "number" then
                n = n + v
            end
        end
        nFlags = n
    end
    return nFlags
end

-- Returns distance to the first solid hit along vFrom -> vFrom + vDir * nLen,
-- and the hit's normal if the game gives one. nil if nothing in the way.
local function Sweep(tWorldAPIs, vFrom, vDir, nLen)
    local world = Collision.GetWorld()
    if world == nil then
        return nil
    end
    local vTo = vFrom + vDir * nLen
    local tResults = api.physics.SphereSweep(world, vFrom, vTo, Collision.nRadius, Collision.GetFlags(), Collision.nMaxResults)
    if type(tResults) ~= "table" then
        return nil
    end
    local nBest, vNormal = nil, nil
    for _, tHit in ipairs(tResults) do
        local nDist = tHit.nDistance
        -- nDistance ~0 means we started inside the shape: ignore it, so you
        -- can always walk out of something you ended up inside.
        if type(nDist) == "number" and nDist > 0.001 and (nBest == nil or nDist < nBest) then
            local bDoor = false
            if Collision.bOpenDoorsPassable and Collision.fnIsOpenDoor ~= nil then
                local bOk, bOpen = pcall(Collision.fnIsOpenDoor, tWorldAPIs, tHit.nEntityID)
                bDoor = bOk and bOpen == true
            end
            if bDoor then
                tStats.nDoorPasses = tStats.nDoorPasses + 1
            else
                nBest = nDist
                vNormal = tHit.vNormal
            end
        end
    end
    return nBest, vNormal
end

-- How far (0..nLen) you can move from vFeet along flat direction vDir.
local function Allowed(tWorldAPIs, vFeet, vDir, nLen)
    local nAllowed = nLen
    local vHitNormal = nil
    for _, nH in ipairs(Collision.tHeights) do
        local vFrom = vFeet:WithY(vFeet:GetY() + nH)
        local nHit, vNormal = Sweep(tWorldAPIs, vFrom, vDir, nLen + Collision.nSkin)
        if nHit ~= nil then
            local nCan = math.max(0, nHit - Collision.nSkin)
            if nCan < nAllowed then
                nAllowed = nCan
                vHitNormal = vNormal
            end
        end
    end
    return nAllowed, vHitNormal
end

local function Flat(v)
    return v:WithY(0)
end

-- Main entry: given where you stand (vFeet) and where the game wants to
-- move you (vTarget), return a target that doesn't go through walls.
function Collision.Resolve(tWorldAPIs, vFeet, vTarget)
    if not Collision.bEnabled then
        return vTarget
    end
    local vMove = Flat(vTarget - vFeet)
    local nLen = vMove:Length()
    if nLen < 0.0005 then
        return vTarget
    end
    local vDir = vMove * (1.0 / nLen)
    local nCan, vNormal = Allowed(tWorldAPIs, vFeet, vDir, nLen)
    if nCan >= nLen - 0.0001 then
        return vTarget
    end
    tStats.nHits = tStats.nHits + 1
    local vResult = vFeet + vDir * nCan

    -- Slide along the wall with whatever movement is left.
    local vLeft = vMove - vDir * nCan
    local tTries = {}
    if vNormal ~= nil then
        local vN = Flat(vNormal)
        local nNLen = vN:Length()
        if nNLen > 0.01 then
            vN = vN * (1.0 / nNLen)
            local nDot = vLeft:GetX() * vN:GetX() + vLeft:GetZ() * vN:GetZ()
            tTries[#tTries + 1] = vLeft - vN * nDot
        end
        tStats.sLast = "wall (slide on normal)"
    else
        tStats.sLast = "wall (slide on axes)"
    end
    -- No normal from the game: try the two flat axes, keep the better one.
    tTries[#tTries + 1] = Vector3:new(vLeft:GetX(), 0, 0)
    tTries[#tTries + 1] = Vector3:new(0, 0, vLeft:GetZ())

    local vBest, nBestLen = nil, 0.0005
    for _, vTry in ipairs(tTries) do
        local nTryLen = vTry:Length()
        if nTryLen > nBestLen then
            local vTryDir = vTry * (1.0 / nTryLen)
            local nTryCan = Allowed(tWorldAPIs, vResult, vTryDir, nTryLen)
            if nTryCan > nBestLen then
                nBestLen = nTryCan
                vBest = vTryDir * nTryCan
            end
        end
    end
    if vBest ~= nil then
        vResult = vResult + vBest
    end
    return vResult:WithY(vTarget:GetY())
end

-- Walking only: refuse a snap that moves you to another floor.
-- Returns true if the step should be cancelled.
function Collision.IsFloorJump(nFromY, nToY)
    if not Collision.bBlockFloorDrops then
        return false
    end
    if math.abs(nToY - nFromY) > Collision.nMaxStepDrop then
        tStats.nDropsBlocked = tStats.nDropsBlocked + 1
        return true
    end
    return false
end

function Collision.NoteError(sErr)
    tStats.sError = tostring(sErr)
end

function Collision.GetReadout()
    if tStats.sError ~= nil then
        return "walls ERROR " .. tStats.sError
    end
    local sWorld = (nWorldID ~= nil) and "" or " (no physics world yet)"
    return "walls hit " .. tStats.nHits .. ", door passes " .. tStats.nDoorPasses
        .. ", floor drops stopped " .. tStats.nDropsBlocked .. sWorld
end

-- Downward probe for footsteps: what are you standing on?
-- Returns sKind ("path", "scenery", "terrain" or nil), nSurfaceType, nSurfaceGroup.
local tProbeKinds = {
    { sKind = "path", tFlags = { "Flag_Path", "Flag_PathExtra" } },
    { sKind = "scenery", tFlags = { "Flag_Building", "Flag_Prop", "Flag_Scenery", "Flag_TrackScenery", "Flag_FlatRideScenery" } },
    { sKind = "terrain", tFlags = { "Flag_Landscape" } },
}

function Collision.ProbeFloor(vFeet)
    local world = Collision.GetWorld()
    if world == nil then
        return nil
    end
    local vFrom = vFeet:WithY(vFeet:GetY() + 0.4)
    local vTo = vFeet:WithY(vFeet:GetY() - 0.4)
    local sBestKind, nBestDist, tBestHit = nil, nil, nil
    for _, tKind in ipairs(tProbeKinds) do
        local n = 0
        for _, sName in ipairs(tKind.tFlags) do
            local v = api.physics[sName]
            if type(v) == "number" then
                n = n + v
            end
        end
        if n ~= 0 then
            local bOk, tResults = pcall(api.physics.SphereSweep, world, vFrom, vTo, 0.08, n, 4)
            if bOk and type(tResults) == "table" then
                for _, tHit in ipairs(tResults) do
                    local nDist = tHit.nDistance
                    if type(nDist) == "number" and (nBestDist == nil or nDist < nBestDist) then
                        nBestDist = nDist
                        sBestKind = tKind.sKind
                        tBestHit = tHit
                    end
                end
            end
        end
    end
    if tBestHit == nil then
        return nil
    end
    return sBestKind, tBestHit.nSurfaceType, tBestHit.nSurfaceGroup
end

return Collision
