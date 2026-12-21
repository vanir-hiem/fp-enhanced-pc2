-----------------------------------------------------------------------
-- FPEnhanced: hooks on the game's first person ("Visitor Camera") mode.
--
-- How the game handles leaving first person (checked against the
-- Dec 2026 build):
--   * Esc and right-click both go through Helpers.EscapeHandler, which
--     calls VisitorCameraUIMode:TryHandleEscape(tInfo). tInfo says which
--     key it was (bIsEscapeKey, bIsMouseRightClick, bIsGamepadB, ...).
--   * Gamepad B is also bound inside VisitorCameraUIMode and calls
--     ExitMode() directly.
--   * When the camera switches mode, the old camera's Exit(tModeData) runs,
--     then the new camera's Init(tModeData) moves to tModeData.vReturnPos.
--     The free-look camera fills vReturnPos in its Exit; the visitor camera
--     doesn't, which is why you snap back to where you were before.
--
-- What we change:
-- 1. Right-click (and gamepad B) no longer leave first person. Esc still does.
-- 2. Leaving first person puts the overview camera where you were standing,
--    by filling vReturnPos/vReturnYPR in the visitor camera's Exit.
-- 3. Tuned walking, jumping and falling (see fpenhanced.movement).
-- 4. Doors and gates: look at one and click to open/close (fpenhanced.doors).
-- 5. Test marker: shows a short message when you enter first person, and a
--    note when a right-click exit is blocked.
--
-- We patch the game module tables directly, and re-apply on every park
-- load (see managers.fpenhancedmanager).
-----------------------------------------------------------------------
local global = _G
---@type Api
---@diagnostic disable-next-line: undefined-field
local api = global.api
local pcall = global.pcall
local require = global.require
local tostring = global.tostring
local type = global.type
local math = global.math

local logger = require("forgeutils.logger").Get("FPEnhanced.VisitorCamera", "INFO")
local Movement = require("fpenhanced.movement")
local Doors = require("fpenhanced.doors")
local Collision = require("fpenhanced.collision")
local Footsteps = require("fpenhanced.footsteps")
local Actions = require("fpenhanced.actions")
local Props = require("fpenhanced.props")
local Settings = require("fpenhanced.settings")

Collision.fnIsOpenDoor = Doors.IsPassableDoorEntity
Footsteps.fnIsBusy = Actions.IsBusy
Footsteps.fnHeightOverride = Actions.HeightOverride
Doors.tExtra = Props
Props.fnPartIDForEntity = Doors.PartIDForEntity
Movement.fnExtraReadout = function()
    local s = Collision.GetReadout() .. " | " .. Footsteps.GetReadout() .. " | " .. Settings.GetReadout()
    local sAction = Actions.GetReadout()
    if sAction ~= nil then
        s = s .. " | " .. sAction
    end
    return s
end

local UI_MODULE = "Editors.Cameras.VisitorCameraUIMode"
local CAMERA_MODULE = "Components.Cameras.VisitorCamera"
local REPORT_MODULE = "Components.UI.DataStore.ParkOpenCloseDatastoreUIContext"
local TARGET_MODULE = "Helpers.VisitorCameraTargetUtils"

local Hooks = {}
Settings.tHooks = Hooks

-- Settings (will move to an options file later)
Hooks.bBlockRightClickExit = true
Hooks.bExitAtCurrentPosition = true
Hooks.bShowTestMarker = false -- release: false (no on-screen test messages)
Hooks.sMarker = "FPEnhanced 2.0"

-- The first time you enter first person after loading a park, start at
-- the park entrance (the game's own Camera.Visitor.SpawnAtParkEntrance
-- option, which VisitorCamera.Init checks). Later entries start where you
-- point, as normal.
Hooks.bStartAtEntranceFirstTime = true
local bFirstEntry = true

local function SetSpawnAtEntrance(bOn)
    pcall(function()
        ---@diagnostic disable-next-line: undefined-field
        local tTweak = api.debug.GetDebugTweakable("Camera.Visitor.SpawnAtParkEntrance")
        if tTweak ~= nil and tTweak.SetValue ~= nil then
            tTweak:SetValue(bOn)
        end
    end)
end

-- A second right-click within this many frames always lets you out
-- (safety hatch for any game window that needs the mouse).
Hooks.nDoubleClickFrames = 30

-- State
local bExitAllowed = false
local bReportOpen = false -- end-of-day park report is on screen
local nFrame = 0
local nLastRightClickFrame = -1000
local nMarkerFrames = 0
local sMarkerText = nil
local bMarkerAlways = false

-- bAlways: show even in release builds (settings line).
local function SetMarker(sText, nFrames, bAlways)
    sMarkerText = sText
    nMarkerFrames = nFrames
    bMarkerAlways = bAlways == true
end

Settings.fnShow = function(sText, nSeconds)
    SetMarker(sText, math.floor(nSeconds * 60), true)
end

Doors.fnNotify = function(sText)
    SetMarker(sText, 240)
end

local function ShouldBlock(tInfo)
    if not Hooks.bBlockRightClickExit or type(tInfo) ~= "table" then
        return false
    end
    if not (tInfo.bIsMouseRightClick == true or tInfo.bIsGamepadB == true) then
        return false
    end
    -- A game window that needs the mouse is open: let right-click leave
    -- first person like the normal game does, so you can close it.
    if bReportOpen then
        return false
    end
    -- Double right-click: always let it through.
    local bDouble = (nFrame - nLastRightClickFrame) <= Hooks.nDoubleClickFrames
    nLastRightClickFrame = nFrame
    if bDouble then
        return false
    end
    return true
end

local function PatchUIMode(tModule)
    local fnTryHandleEscape = tModule.TryHandleEscape
    local fnExitMode = tModule.ExitMode
    local fnTransitionIn = tModule.TransitionIn
    local fnUpdateTooltip = tModule.UpdateTooltip

    -- Esc / right-click / gamepad B all arrive here from the EscapeHandler.
    tModule.TryHandleEscape = function(self, tInfo, ...)
        if type(tInfo) == "table" and tInfo.bIsMouseRightClick == true and Actions.IsSeated() then
            Actions.StandUp()
            return true
        end
        if ShouldBlock(tInfo) then
            SetMarker("FPEnhanced: right-click exit blocked. Esc or double right-click to leave.", 150)
            return true -- "handled": the game does nothing else
        end
        bExitAllowed = true
        local bOk, result = pcall(fnTryHandleEscape, self, tInfo, ...)
        bExitAllowed = false
        if not bOk then
            logger:Error("TryHandleEscape failed: ", tostring(result))
            return true
        end
        return result
    end

    -- Gamepad B calls ExitMode directly (not through TryHandleEscape).
    tModule.ExitMode = function(self, ...)
        if Hooks.bBlockRightClickExit and not bExitAllowed then
            SetMarker("FPEnhanced: exit blocked. Press Esc / Start menu to leave.", 150)
            return
        end
        return fnExitMode(self, ...)
    end

    tModule.TransitionIn = function(self, ...)
        pcall(Movement.Apply)
        Doors.ResetCache()
        Collision.Reset()
        pcall(Footsteps.StopSound)
        Footsteps.Reset()
        Actions.Reset()
        Props.ResetCache()
        bReportOpen = false
        local result = fnTransitionIn(self, ...)
        SetMarker(Hooks.sMarker .. ", " .. Movement.sLastResult, 240)
        return result
    end

    -- Show the test marker when the game isn't showing its own tooltip.
    tModule.UpdateTooltip = function(self, tTarget, tTestResult, ...)
        nFrame = nFrame + 1
        local sText = nil
        if (Hooks.bShowTestMarker or bMarkerAlways) and nMarkerFrames > 0 then
            nMarkerFrames = nMarkerFrames - 1
            sText = sMarkerText
        else
            sText = Movement.GetReadout()
        end
        if sText ~= nil and tTarget == nil and self.uiHUD ~= nil then
            local bOk = pcall(function()
                self.uiHUD:ShowHelperTooltip({
                    type = "LocString",
                    value = "[STRING_LITERAL:Value=|" .. sText .. "|]",
                    posX = 0.5,
                    posY = 0.6,
                })
            end)
            if bOk then
                return
            end
        end
        return fnUpdateTooltip(self, tTarget, tTestResult, ...)
    end
end

local function PatchCamera(tModule)
    local fnExit = tModule.Exit
    local fnInit = tModule.Init
    tModule.Init = function(...)
        local bEntrance = bFirstEntry and Hooks.bStartAtEntranceFirstTime
        bFirstEntry = false
        if bEntrance then
            SetSpawnAtEntrance(true)
        end
        local bOk, result = pcall(fnInit, ...)
        if bEntrance then
            SetSpawnAtEntrance(false)
        end
        if not bOk then
            global.error(result, 0)
        end
        return result
    end
    Movement.PatchCamera(tModule)
    Footsteps.PatchCamera(tModule)

    -- Outer layer on the movement step: settings keys, then sitting and
    -- climbing (which replace normal walking while they run).
    local fnWASD = tModule.AdvanceVisitorWASD
    tModule.AdvanceVisitorWASD = function(_tData, _tWorldAPIs, _nDeltaTime, ...)
        Props.tCameraData = _tData
        Props.tCameraAPIs = _tWorldAPIs
        if type(_tWorldAPIs) == "table" then
            pcall(Settings.Poll, _tWorldAPIs.InputManager, _nDeltaTime)
        end
        local bOk, bHandled = pcall(Actions.StepMovement, _tData, _tWorldAPIs, _nDeltaTime)
        if bOk and bHandled then
            return
        end
        if not bOk then
            Actions.Reset()
            SetMarker("FPEnhanced: action error " .. tostring(bHandled), 300)
        end
        return fnWASD(_tData, _tWorldAPIs, _nDeltaTime, ...)
    end

    local fnFeet = tModule.AdvanceFeet
    tModule.AdvanceFeet = function(_tData, ...)
        local bOk, bHandled = pcall(Actions.StepFeet, _tData)
        if bOk and bHandled then
            return
        end
        return fnFeet(_tData, ...)
    end

    -- Remember where we stood, so the next camera starts there
    -- (same thing the game's free-look camera does on exit).
    tModule.Exit = function(tModeData, ...)
        Movement.ForgetCamera()
        pcall(Footsteps.StopSound)
        pcall(Settings.Release)
        Actions.Reset()
        local result = fnExit(tModeData, ...)
        if Hooks.bExitAtCurrentPosition then
            local bOk, sErr = pcall(function()
                local tFinal = tModeData.tFinal
                if tFinal and tFinal.vCameraPos and tFinal.vCameraYPR then
                    tModeData.vReturnPos = tFinal.vCameraPos
                    tModeData.vReturnYPR = tFinal.vCameraYPR
                end
            end)
            if not bOk then
                logger:Warn("Could not save exit position: ", tostring(sErr))
            end
        end
        return result
    end
end

local function ApplyOne(sModule, fnPatch, sWhere)
    local bOk, tModule = pcall(require, sModule)
    if not bOk or type(tModule) ~= "table" then
        logger:Warn("Could not load ", sModule, " (", sWhere, "): ", tostring(tModule))
        return false
    end
    if tModule.__FPEnhancedPatched then
        return true
    end
    local bPatched, sErr = pcall(fnPatch, tModule)
    if not bPatched then
        logger:Error("Patching ", sModule, " failed (", sWhere, "): ", tostring(sErr))
        return false
    end
    tModule.__FPEnhancedPatched = true
    logger:Info("Patched ", sModule, " (", sWhere, ")")
    return true
end

-- The end-of-day park report needs the mouse to close. Track when it is
-- on screen so right-click can take you out of first person to close it.
local function PatchReport(tModule)
    local fnAdvance = tModule.Advance
    local fnClosed = tModule.OnParkReportClosed
    tModule.Advance = function(self, ...)
        local bWasPending = type(self) == "table" and self.bShouldShowParkSummary
        local result = fnAdvance(self, ...)
        if bWasPending and not self.bShouldShowParkSummary then
            bReportOpen = true
        end
        return result
    end
    tModule.OnParkReportClosed = function(self, ...)
        bReportOpen = false
        return fnClosed(self, ...)
    end
end

-- Safe to call many times. Patches each module once.
function Hooks.Apply(sWhere)
    if sWhere == "park init" then
        bFirstEntry = true
    end
    local bUI = ApplyOne(UI_MODULE, PatchUIMode, sWhere)
    local bCam = ApplyOne(CAMERA_MODULE, PatchCamera, sWhere)
    ApplyOne(REPORT_MODULE, PatchReport, sWhere)
    ApplyOne(TARGET_MODULE, Doors.PatchTargetUtils, sWhere)
    return bUI and bCam
end

return Hooks
