-----------------------------------------------------------------------
-- FPEnhanced park manager. The game creates this every time a park
-- loads, which is our chance to (re)apply the first person patches.
-----------------------------------------------------------------------
local global = _G
local require = global.require

local Mutators = require("Environment.ModuleMutators")
local Hooks = require("fpenhanced.visitorcamerahooks")

---@diagnostic disable-next-line: deprecated
local module = global.module
local FPEnhancedManager = module(..., Mutators.Manager())

function FPEnhancedManager.Init(self, _tProperties, _tEnvironment)
    Hooks.Apply("park init")
end

function FPEnhancedManager.Activate(self)
    Hooks.Apply("park activate")
end

function FPEnhancedManager.Shutdown(self)
end

Mutators.VerifyManagerModule(FPEnhancedManager)
