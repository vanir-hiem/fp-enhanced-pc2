-----------------------------------------------------------------------
-- FPEnhanced 2: in-game settings with two keys, no files to edit.
--
--   "Next setting" key: opens the settings line / moves to the next one.
--   "Change" key:       changes the shown setting.
-- The line hides itself after a few seconds. Settings last until you quit
-- the game.
--
-- The game reads keys by "logical button" names. Mods can't add new ones.
-- First person turns on its own small key set, so the editor buttons we
-- tried in build 4 never reached us. Now we turn on our own small key set
-- too (the same way the game's first-person camera does), holding:
--   Next   = "Decrease Brush Size" button
--   Change = "Increase Brush Size" button
-- Their physical keys are shown/rebindable in the game's Controls menu.
-- Backup that always works: double-tap Crouch (next) or double-tap
-- Walk/Run (change). Both are on/off switches, so a double-tap leaves
-- you as you were. (Build 6 used Crouch held + Walk, but holding one key
-- seems to stop the other registering.)
-----------------------------------------------------------------------
local global = _G
local ipairs = global.ipairs
local pcall = global.pcall
local require = global.require
local tostring = global.tostring
local table = global.table

local Footsteps = require("fpenhanced.footsteps")
local Collision = require("fpenhanced.collision")

local Settings = {}

-- Our own key set: lookup name -> game logical button.
Settings.sContextName = "FPEnhanced_Settings"
Settings.nContextPriority = 36 -- just under first person's own set (37)
Settings.tContextButtons = {
    FPE_Next = "Editors_DecreaseBrushSize",
    FPE_Change = "Editors_IncreaseBrushSize",
    FPE_ProbeRotate = "Editors_RotateObject",
    FPE_ProbeTorch = "GameCamera_Torch",
}
Settings.tNextKeys = { "FPE_Next" }
Settings.tChangeKeys = { "FPE_Change" }
-- Names we only listen to, to learn what works (test readout).
Settings.tProbeKeys = { "FPE_ProbeRotate", "FPE_ProbeTorch" }
-- Backup: double-taps of first person's own on/off buttons.
Settings.sTapNext = "VisitorCamera_Crouch"
Settings.sTapChange = "VisitorCamera_Walk"
Settings.nDoubleTapSeconds = 0.45
Settings.nShowSeconds = 5.0

-- Set by visitorcamerahooks: function(sText, nSeconds)
Settings.fnShow = nil

local tBobLevels = { { "off", 0 }, { "low", 0.5 }, { "normal", 1.0 }, { "strong", 1.5 } }
local nBobLevel = 3

local tItems = {
    {
        sName = "Head bob",
        fnGet = function() return tBobLevels[nBobLevel][1] end,
        fnChange = function()
            nBobLevel = (nBobLevel % #tBobLevels) + 1
            Footsteps.nBobScale = tBobLevels[nBobLevel][2]
            Footsteps.bHeadBob = Footsteps.nBobScale > 0
        end,
    },
    {
        sName = "Footstep sounds",
        fnGet = function() return Footsteps.bSounds and "on" or "off" end,
        fnChange = function()
            Footsteps.bSounds = not Footsteps.bSounds
            if not Footsteps.bSounds then
                Footsteps.StopSound()
            end
        end,
    },
    {
        sName = "Solid walls",
        fnGet = function() return Collision.bEnabled and "on" or "off" end,
        fnChange = function() Collision.bEnabled = not Collision.bEnabled end,
    },
    {
        sName = "Running effects (wider view, breathing)",
        fnGet = function() return Footsteps.bRunFOV and "on" or "off" end,
        fnChange = function()
            Footsteps.bRunFOV = not Footsteps.bRunFOV
            Footsteps.bBreathing = Footsteps.bRunFOV
        end,
    },
    {
        sName = "Start at park entrance after loading",
        fnGet = function() return Settings.tHooks and Settings.tHooks.bStartAtEntranceFirstTime and "on" or "off" end,
        fnChange = function()
            if Settings.tHooks then
                Settings.tHooks.bStartAtEntranceFirstTime = not Settings.tHooks.bStartAtEntranceFirstTime
            end
        end,
    },
    {
        sName = "Landing dip",
        fnGet = function() return Footsteps.bLanding and "on" or "off" end,
        fnChange = function() Footsteps.bLanding = not Footsteps.bLanding end,
    },
}

local nItem = 1
local nOpenTimer = 0
local tBadNames = {}
local tSeen = {} -- names that have fired at least once
local sLastSeen = nil

local function Pressed(tInput, sName)
    if tBadNames[sName] then
        return false
    end
    local bOk, bDown = pcall(tInput.GetKeyPressed, tInput, sName)
    if not bOk then
        tBadNames[sName] = true
        return false
    end
    if bDown == true then
        tSeen[sName] = true
        sLastSeen = sName
        return true
    end
    return false
end

local function AnyPressed(tInput, tNames)
    local bAny = false
    for _, s in ipairs(tNames) do
        if Pressed(tInput, s) then
            bAny = true
        end
    end
    return bAny
end

local function Show()
    local t = tItems[nItem]
    local sText = "FPEnhanced settings " .. nItem .. "/" .. #tItems .. ": " .. t.sName .. " = "
        .. t.fnGet() .. "   (double-tap Crouch: next, double-tap Walk/Run: change)"
    if Settings.fnShow ~= nil then
        pcall(Settings.fnShow, sText, Settings.nShowSeconds)
    end
end

local tContextInput = nil -- InputManager that holds our key set
local sContextError = nil

local function EnsureContext(tInput)
    if tContextInput ~= nil or sContextError ~= nil then
        return
    end
    local bOk, sErr = pcall(function()
        local bActive = false
        if tInput.IsKeyboardTemporaryContextActive ~= nil then
            bActive = tInput:IsKeyboardTemporaryContextActive(Settings.sContextName) == true
        end
        if not bActive then
            tInput:CreateKeyboardTemporaryContext(Settings.sContextName,
                { tButtons = Settings.tContextButtons }, Settings.nContextPriority)
        end
    end)
    if bOk then
        tContextInput = tInput
    else
        sContextError = tostring(sErr)
    end
end

-- Called when leaving first person: give the keys back to the game.
function Settings.Release()
    if tContextInput ~= nil then
        local tInput = tContextInput
        tContextInput = nil
        pcall(tInput.RemoveKeyboardTemporaryContext, tInput, Settings.sContextName)
    end
    sContextError = nil
end

local nClock = 0
local tLastTap = {}

-- True on the second press within nDoubleTapSeconds.
local function DoubleTap(tInput, sName)
    if not Pressed(tInput, sName) then
        return false
    end
    local nLast = tLastTap[sName]
    if nLast ~= nil and nClock - nLast <= Settings.nDoubleTapSeconds then
        tLastTap[sName] = nil
        return true
    end
    tLastTap[sName] = nClock
    return false
end

-- Called every frame in first person with the camera's InputManager.
function Settings.Poll(tInput, nDeltaTime)
    if tInput == nil then
        return
    end
    EnsureContext(tInput)
    local bNext = AnyPressed(tInput, Settings.tNextKeys)
    local bChange = AnyPressed(tInput, Settings.tChangeKeys)
    nClock = nClock + (nDeltaTime or 0.016)
    if DoubleTap(tInput, Settings.sTapNext) then
        bNext = true
    end
    if DoubleTap(tInput, Settings.sTapChange) then
        bChange = true
    end
    Pressed(tInput, "VisitorCamera_Jump") -- readout only
    AnyPressed(tInput, Settings.tProbeKeys)
    local bOpen = nOpenTimer > 0
    nOpenTimer = nOpenTimer - (nDeltaTime or 0.016)
    if bNext then
        if bOpen then
            nItem = (nItem % #tItems) + 1
        end
        nOpenTimer = Settings.nShowSeconds
        Show()
    elseif bChange then
        if bOpen then
            pcall(tItems[nItem].fnChange)
        end
        nOpenTimer = Settings.nShowSeconds
        Show()
    end
end

function Settings.GetReadout()
    local tNames = {}
    for s in global.pairs(tSeen) do
        tNames[#tNames + 1] = s
    end
    table.sort(tNames)
    local sSet = tContextInput ~= nil and "keyset on" or ("keyset FAILED " .. tostring(sContextError))
    if #tNames == 0 then
        return sSet .. ", keys seen: none yet"
    end
    return sSet .. ", keys seen: " .. table.concat(tNames, ",") .. " (last " .. tostring(sLastSeen) .. ")"
end

return Settings
