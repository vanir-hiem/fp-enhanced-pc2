-----------------------------------------------------------------------
-- FPEnhanced: Enhanced First Person Mode for Planet Coaster 2
-- Entry point. ACSE finds this file by its "...LuaDatabase" name and
-- calls Init() while the game starts up.
-- Requires ACSE and ForgeUtils.
-----------------------------------------------------------------------
local global = _G
---@type Api
---@diagnostic disable-next-line: undefined-field
local api = global.api
local table = global.table
local pairs = global.pairs
local pcall = global.pcall
local require = global.require

local logger = require("forgeutils.logger").Get("FPEnhanced", "INFO")

local FPEnhancedLuaDatabase = {}

function FPEnhancedLuaDatabase.AddContentToCall(_tContentToCall)
    ---@diagnostic disable-next-line: undefined-field
    if not api.acse or api.acse.versionNumber < 0.7 then
        return
    end
    table.insert(_tContentToCall, require("database.fpenhancedluadatabase"))
end

-- Version, shown under the game version text on the start screen.
FPEnhancedLuaDatabase.sBuild = "1.0"

function FPEnhancedLuaDatabase.Init()
    logger:Info("FPEnhanced Init() ", FPEnhancedLuaDatabase.sBuild)

    -- Loading check: "FPEnhanced 1.0" is added under the game's
    -- version text (next to "ACSE 0.729").
    pcall(function()
        ---@diagnostic disable-next-line: undefined-field
        table.insert(api.acse.tAppendToVersionString, {
            text = "FPEnhanced " .. FPEnhancedLuaDatabase.sBuild,
            sep = "\n",
        })
    end)

    -- Try early; the park manager tries again on every park load.
    pcall(function()
        require("fpenhanced.visitorcamerahooks").Apply("startup")
    end)
end

-- Run our manager in the park environment (same as other PC2 mods).
FPEnhancedLuaDatabase.tManagers = {
    ["Environments.CPTEnvironment"] = {
        ["managers.fpenhancedmanager"] = {},
    },
}

function FPEnhancedLuaDatabase.AddLuaManagers(_fnAdd)
    for sEnvironmentName, tParams in pairs(FPEnhancedLuaDatabase.tManagers) do
        _fnAdd(sEnvironmentName, tParams)
    end
end

return FPEnhancedLuaDatabase
