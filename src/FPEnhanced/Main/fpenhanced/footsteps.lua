-----------------------------------------------------------------------
-- FPEnhanced 2: head bob, footsteps, landing impact, running feel.
--
-- How we change the camera (checked against the Dec 2026 build):
--   * eye height = feet + VisitorCamera.AdvanceCrouch(...) every frame;
--     we wrap AdvanceCrouch and add our offsets to the height it returns.
--   * CameraLogic.ApplyFinal adds tFinal.vShakeYPR to the view angles;
--     we use it for the roll.
--   * VisitorCamera.AdvanceVisitorZoom sets tFinal.nCameraFOV every frame;
--     we widen it a little while running.
--
-- Sounds are normal audio files in your UserAudio folder:
--   "FPE Step <Set> <n>"   footsteps (Concrete, Tile, Wood, Metal, Dirt, ...)
--   "FPE Land <Set> <n>"   heavier landing after a jump or fall
--   "FPE Breath <n>"       out-of-breath loop after a long run
-- The game plays them with its speaker "preview" call
-- (gameaudio:ListenToSpeakerEvent). That call loops the sound until
-- StopSpeakerEvent, and only one plays at a time, so we stop each sound
-- ourselves after its length.
-----------------------------------------------------------------------
local global = _G
---@type Api
---@diagnostic disable-next-line: undefined-field
local api = global.api
local ipairs = global.ipairs
local pairs = global.pairs
local pcall = global.pcall
local require = global.require
local tostring = global.tostring
local type = global.type
local math = global.math
local string = global.string

local Collision = require("fpenhanced.collision")
local Vector3 = require("Vector3")

local Footsteps = {}

-- Head bob settings (metres, steps per second)
Footsteps.bHeadBob = true
Footsteps.nBobScale = 1.0       -- changed by the settings keys
Footsteps.tBobAmount = { walk = 0.07, run = 0.11, crouch = 0.035 } -- dip-to-peak height
Footsteps.tStepLength = { walk = 2.2, run = 2.8, crouch = 1.3 }   -- metres per step at your tuned speeds
Footsteps.nMinStepRate = 0.8
Footsteps.nMaxStepRate = 3.2
Footsteps.nMinSpeed = 0.8       -- slower than this counts as standing still
Footsteps.nBobFade = 6.0        -- how quickly the bob fades in/out
Footsteps.bRoll = true
Footsteps.nRollAmount = 0.006   -- side-to-side tilt (radians, about a third of a degree)

-- Landing impact
Footsteps.bLanding = true
Footsteps.nLandMinSpeed = 3.0    -- m/s falling speed before landing counts as a "hit"
Footsteps.nLandHeavySpeed = 6.0  -- above this: heavy landing sound
Footsteps.nLandDipPerSpeed = 0.022 -- metres of camera dip per m/s of falling speed
Footsteps.nLandMaxDip = 0.28
Footsteps.nLandRecover = 9.0     -- spring stiffness of the dip recovery

-- Running feel
Footsteps.bRunFOV = true
Footsteps.nRunFOVScale = 1.07    -- view 7% wider at full run
Footsteps.nRunFOVSpeed = 5.0     -- m/s where the widening starts
Footsteps.bBreathing = true
Footsteps.nBreathAfterRun = 6.0  -- seconds of running before you get out of breath
Footsteps.nBreathMax = 8.0       -- longest breathing after stopping

-- Footstep sound settings
Footsteps.bSounds = true
Footsteps.tKindSounds = {           -- what you stand on -> sound set
    path = "concrete",
    scenery = "wood",
    terrain = "dirt",
}
-- Physics surface type number -> sound set. Filled in once we know which
-- numbers the game uses for wood, metal, etc. (shown on the test readout).
Footsteps.tSurfaceTypeSounds = {}
Footsteps.sWaterSound = "water"
Footsteps.sFallbackSound = "concrete"
Footsteps.nClipSeconds = 0.42
Footsteps.nWaterClipSeconds = 0.6
Footsteps.nLandClipSeconds = 0.7

-- File groups: prefix -> table key
local tPrefixes = { { "fpe step ", "step" }, { "fpe land ", "land" }, { "fpe breath", "breath" } }

-- State
local nPhase = 0
local nAmount = 0
local vLastPos = nil
local sLastState = nil
local nLastVelocityY = 0
local nLandOffset = 0
local nLandVelocity = 0
local nFOVScale = 1.0
local nRunTime = 0
local tSounds = nil  -- tSounds.step[set], tSounds.land[set], tSounds.breath.any
local tLastPick = {}
local nSeed = 12345
local nStopTimer = nil -- seconds until the playing sound is stopped
local sPlaying = nil   -- "step", "land" or "breath"
local nRetryTimer = 0
local tStatus = { sSurface = "-", sSound = "no steps yet", nFiles = 0, nAllFiles = 0 }

Footsteps.nRetrySeconds = 10

function Footsteps.Reset()
    nPhase = 0
    nAmount = 0
    vLastPos = nil
    sLastState = nil
    nLastVelocityY = 0
    nLandOffset = 0
    nLandVelocity = 0
    nFOVScale = 1.0
    nRunTime = 0
    tSounds = nil
    tLastPick = {}
    sPlaying = nil
    nStopTimer = nil
    tStatus = { sSurface = "-", sSound = "no steps yet", nFiles = 0, nAllFiles = 0 }
end

local function GetGameAudio()
    local bOk, tAPIs = pcall(api.world.GetWorldAPIs)
    if bOk and type(tAPIs) == "table" then
        return tAPIs.gameaudio
    end
    return nil
end

-- Find our sounds among the user audio files. The game only scans the
-- UserAudio folder when asked (its speaker panel calls
-- RefreshUserAudioFiles first), so we do the same.
local function LoadSounds()
    tSounds = { step = {}, land = {}, breath = {} }
    tStatus.nFiles = 0
    tStatus.nAllFiles = 0
    tStatus.sFirst = nil
    nRetryTimer = Footsteps.nRetrySeconds
    local gameaudio = GetGameAudio()
    if gameaudio == nil then
        tStatus.sSound = "no game audio"
        return
    end
    pcall(gameaudio.RefreshUserAudioFiles, gameaudio)
    local bOk, tFiles = pcall(gameaudio.ListUserAudioFiles, gameaudio)
    if not bOk or type(tFiles) ~= "table" then
        tStatus.sSound = "can't list UserAudio: " .. tostring(tFiles)
        return
    end
    for _, tItem in pairs(tFiles) do
        local sEvent, sName = nil, nil
        if type(tItem) == "table" then
            sEvent = tItem.sEvent
            sName = tItem.sDisplayName or tItem.sEvent
        elseif type(tItem) == "string" then
            sEvent = tItem
            sName = tItem
        end
        tStatus.nAllFiles = tStatus.nAllFiles + 1
        if tStatus.sFirst == nil then
            tStatus.sFirst = tostring(sName) .. " = " .. tostring(sEvent)
        end
        if type(sEvent) == "string" then
            local bDone = false
            for _, sTry in ipairs({ sName, sEvent }) do
                if bDone then
                    break
                end
                if type(sTry) == "string" then
                    local sLower = string.lower(sTry):gsub("\\", "/"):gsub("_", " ")
                    sLower = sLower:match("([^/]*)$") or sLower
                    for _, tP in ipairs(tPrefixes) do
                        local sPrefix, sGroup = tP[1], tP[2]
                        if string.find(sLower, sPrefix, 1, true) == 1 then
                            local sSet = sLower:sub(#sPrefix + 1):match("^%s*(%a+)") or "any"
                            if sGroup == "breath" then
                                sSet = "any"
                            end
                            local tGroup = tSounds[sGroup]
                            tGroup[sSet] = tGroup[sSet] or {}
                            tGroup[sSet][#tGroup[sSet] + 1] = sEvent
                            tStatus.nFiles = tStatus.nFiles + 1
                            bDone = true
                            break
                        end
                    end
                end
            end
        end
    end
    if tStatus.nFiles == 0 then
        tStatus.sSound = "no 'FPE Step' files among " .. tStatus.nAllFiles .. " UserAudio files (first: "
            .. tostring(tStatus.sFirst) .. ")"
    else
        tStatus.sSound = "found sounds"
    end
end

local function PickFrom(sGroup, sSet, sFallback)
    local tGroup = tSounds[sGroup]
    local tList = tGroup[sSet]
    if (tList == nil or #tList == 0) and sFallback ~= nil then
        sSet = sFallback
        tList = tGroup[sSet]
    end
    if tList == nil or #tList == 0 then
        return nil, sSet
    end
    nSeed = (nSeed * 1103515245 + 12345) % 2147483648
    local n = (nSeed % #tList) + 1
    local sKey = sGroup .. "/" .. sSet
    if #tList > 1 and n == tLastPick[sKey] then
        n = (n % #tList) + 1
    end
    tLastPick[sKey] = n
    return tList[n], sSet
end

function Footsteps.StopSound()
    nStopTimer = nil
    sPlaying = nil
    local gameaudio = GetGameAudio()
    if gameaudio ~= nil then
        pcall(gameaudio.StopSpeakerEvent, gameaudio)
    end
end

local function Play(sEvent, sKind, nSeconds)
    local gameaudio = GetGameAudio()
    if gameaudio == nil then
        tStatus.sSound = "no game audio"
        return false
    end
    pcall(gameaudio.StopSpeakerEvent, gameaudio)
    local bOk, sErr = pcall(gameaudio.ListenToSpeakerEvent, gameaudio, sEvent, false, true)
    if not bOk then
        tStatus.sSound = "play error " .. tostring(sErr)
        return false
    end
    sPlaying = sKind
    nStopTimer = nSeconds
    return true
end

-- What set of sounds fits the floor under you?
local function SurfaceSet(tData, vFeet)
    local tV = tData.tVisitorData
    if tV.sState == "Water" or tV.tPool then
        tStatus.sSurface = "water"
        return Footsteps.sWaterSound
    end
    local bOk, sKind, nType, nGroup = pcall(Collision.ProbeFloor, vFeet)
    if not bOk then
        tStatus.sSurface = "probe error " .. tostring(sKind)
        sKind = nil
    else
        tStatus.sSurface = tostring(sKind) .. " (type " .. tostring(nType) .. " group " .. tostring(nGroup) .. ")"
    end
    return (nType ~= nil and Footsteps.tSurfaceTypeSounds[nType])
        or (sKind ~= nil and Footsteps.tKindSounds[sKind])
        or Footsteps.sFallbackSound
end

local function EnsureSounds()
    if tSounds == nil then
        LoadSounds()
    end
end

local function PlayStep(tData, vFeet)
    if not Footsteps.bSounds then
        return
    end
    EnsureSounds()
    local sSet = SurfaceSet(tData, vFeet)
    local sEvent, sUsed = PickFrom("step", sSet, Footsteps.sFallbackSound)
    if sEvent == nil then
        if tStatus.nFiles > 0 then
            tStatus.sSound = "no '" .. sSet .. "' sounds"
        end
        return
    end
    local nSeconds = (sUsed == Footsteps.sWaterSound) and Footsteps.nWaterClipSeconds or Footsteps.nClipSeconds
    if Play(sEvent, "step", nSeconds) then
        tStatus.sSound = sUsed .. " played"
    end
end
Footsteps.PlayStep = PlayStep

local function PlayLanding(tData, vFeet, nSpeed)
    if not Footsteps.bSounds then
        return
    end
    EnsureSounds()
    if nSpeed >= Footsteps.nLandHeavySpeed then
        local sSet = SurfaceSet(tData, vFeet)
        local sEvent, sUsed = PickFrom("land", sSet, Footsteps.sFallbackSound)
        if sEvent ~= nil then
            if Play(sEvent, "land", Footsteps.nLandClipSeconds) then
                tStatus.sSound = "landing (" .. sUsed .. ") played"
            end
            return
        end
    end
    PlayStep(tData, vFeet)
end

local function StartBreathing(nSeconds)
    if not Footsteps.bSounds or not Footsteps.bBreathing then
        return
    end
    EnsureSounds()
    local sEvent = PickFrom("breath", "any", nil)
    if sEvent == nil then
        return
    end
    if Play(sEvent, "breath", nSeconds) then
        tStatus.sSound = "breathing"
    end
end

local function Clamp(n, nMin, nMax)
    return math.max(nMin, math.min(nMax, n))
end

-- Set by actions: while seated or climbing, no bob, steps or breathing.
Footsteps.fnIsBusy = nil
-- Set by actions: function(nHeight, nDeltaTime) -> eye height to use.
Footsteps.fnHeightOverride = nil

-- Called every frame from the AdvanceCrouch wrapper. Returns the height
-- offset (metres) to add to your eyes.
function Footsteps.Update(tData, nDeltaTime)
    if type(tData) ~= "table" or type(tData.tVisitorData) ~= "table" or type(tData.tFinal) ~= "table" then
        return 0
    end
    local tV = tData.tVisitorData
    local vPos = tData.tFinal.vCameraPos
    if vPos == nil or type(nDeltaTime) ~= "number" or nDeltaTime <= 0 then
        return 0
    end
    local nFeetY = (type(tV.nFeetY) == "number") and tV.nFeetY or vPos:GetY()
    local vFeet = vPos:WithY(nFeetY)

    local nSpeed = 0
    if vLastPos ~= nil then
        local nDist = (vPos:WithY(0) - vLastPos:WithY(0)):Length()
        if nDist < 3.0 then -- bigger means a teleport (ride exit, flume stairs)
            nSpeed = nDist / nDeltaTime
        end
    end
    vLastPos = vPos

    if tSounds ~= nil and tStatus.nFiles == 0 then
        nRetryTimer = nRetryTimer - nDeltaTime
        if nRetryTimer <= 0 then
            pcall(LoadSounds)
        end
    end
    if nStopTimer ~= nil then
        nStopTimer = nStopTimer - nDeltaTime
        if nStopTimer <= 0 then
            Footsteps.StopSound()
        end
    end

    local bBusy = Footsteps.fnIsBusy ~= nil and Footsteps.fnIsBusy() == true

    -- Landing from a jump or fall.
    if sLastState == "Air" and tV.sState == "Ground" and not bBusy then
        local nFall = math.max(0, -(nLastVelocityY or 0))
        if Footsteps.bLanding and nFall >= Footsteps.nLandMinSpeed then
            local nDip = math.min(Footsteps.nLandMaxDip, nFall * Footsteps.nLandDipPerSpeed)
            nLandVelocity = -nDip * Footsteps.nLandRecover * 2.7
        end
        pcall(PlayLanding, tData, vFeet, nFall)
        nPhase = 0
    end
    sLastState = tV.sState
    if type(tV.nVelocityY) == "number" then
        nLastVelocityY = tV.nVelocityY
    end

    -- Landing dip: a critically damped spring back to 0.
    local k = Footsteps.nLandRecover
    local nStep = math.min(nDeltaTime, 0.05)
    nLandVelocity = nLandVelocity + (-k * k * nLandOffset - 2 * k * nLandVelocity) * nStep
    nLandOffset = nLandOffset + nLandVelocity * nStep
    if math.abs(nLandOffset) < 0.0005 and math.abs(nLandVelocity) < 0.005 then
        nLandOffset, nLandVelocity = 0, 0
    end

    local sGait = tV.bCrouching and "crouch" or (tV.bWalking and "walk" or "run")
    local bMoving = (not bBusy) and (tV.sState == "Ground" or tV.sState == "Water") and nSpeed > Footsteps.nMinSpeed
    local nTarget = bMoving and Footsteps.tBobAmount[sGait] * Footsteps.nBobScale or 0
    nAmount = nAmount + (nTarget - nAmount) * Clamp(nDeltaTime * Footsteps.nBobFade, 0, 1)

    -- Running: wider view, and out of breath after a long run.
    local bRunning = bMoving and sGait == "run" and nSpeed > Footsteps.nRunFOVSpeed
    local nFOVTarget = 1.0
    if Footsteps.bRunFOV and bRunning then
        nFOVTarget = Footsteps.nRunFOVScale
    end
    nFOVScale = nFOVScale + (nFOVTarget - nFOVScale) * Clamp(nDeltaTime * 3.0, 0, 1)
    if bRunning then
        nRunTime = nRunTime + nDeltaTime
        if sPlaying == "breath" then
            Footsteps.StopSound()
        end
    elseif bMoving then
        nRunTime = math.max(0, nRunTime - nDeltaTime * 0.5)
        if sPlaying == "breath" then
            Footsteps.StopSound()
        end
    elseif tV.sState == "Ground" then
        if nRunTime >= Footsteps.nBreathAfterRun and not bBusy then
            pcall(StartBreathing, math.min(Footsteps.nBreathMax, nRunTime * 0.5))
        end
        nRunTime = 0
    end

    if bMoving then
        local nRate = Clamp(nSpeed / Footsteps.tStepLength[sGait], Footsteps.nMinStepRate, Footsteps.nMaxStepRate)
        local nOldStep = math.floor(nPhase / math.pi)
        nPhase = nPhase + nDeltaTime * nRate * math.pi
        if math.floor(nPhase / math.pi) ~= nOldStep then
            pcall(PlayStep, tData, vFeet)
        end
        if nPhase > 1000 then
            nPhase = nPhase - 200 * math.pi
        end
    end

    local nOffset = nLandOffset
    if Footsteps.bHeadBob then
        local nSin = math.sin(nPhase)
        -- Lowest at each footfall, highest mid-stride.
        nOffset = nOffset + nAmount * (math.abs(nSin) - 0.5)
        if Footsteps.bRoll and Footsteps.nRollAmount ~= 0 then
            pcall(function()
                local nFull = Footsteps.tBobAmount[sGait] or 0.07
                local nRoll = Footsteps.nRollAmount * nSin * (nFull > 0 and (nAmount / nFull) or 0)
                tData.tFinal.vShakeYPR = Vector3:new(0, 0, nRoll)
            end)
        end
    end
    return nOffset
end

function Footsteps.PatchCamera(tModule)
    local fnCrouch = tModule.AdvanceCrouch
    tModule.AdvanceCrouch = function(_tData, _tWorldAPIs, _nDeltaTime, ...)
        local nHeight = fnCrouch(_tData, _tWorldAPIs, _nDeltaTime, ...)
        if type(nHeight) ~= "number" or Footsteps.bFailed then
            return nHeight
        end
        if Footsteps.fnHeightOverride ~= nil then
            local bOkH, nNew = pcall(Footsteps.fnHeightOverride, nHeight, _nDeltaTime)
            if bOkH and type(nNew) == "number" then
                nHeight = nNew
            end
        end
        local bOk, nOffset = pcall(Footsteps.Update, _tData, _nDeltaTime)
        if not bOk then
            Footsteps.bFailed = true
            tStatus.sSound = "bob error " .. tostring(nOffset)
            return nHeight
        end
        return nHeight + (nOffset or 0)
    end

    local fnZoom = tModule.AdvanceVisitorZoom
    tModule.AdvanceVisitorZoom = function(_tData, ...)
        local result = fnZoom(_tData, ...)
        if nFOVScale ~= 1.0 then
            pcall(function()
                _tData.tFinal.nCameraFOV = _tData.tFinal.nCameraFOV * nFOVScale
            end)
        end
        return result
    end
end

function Footsteps.GetReadout()
    return "floor " .. tStatus.sSurface .. " | sound " .. tStatus.sSound .. " (" .. tStatus.nFiles .. " files)"
end

return Footsteps
