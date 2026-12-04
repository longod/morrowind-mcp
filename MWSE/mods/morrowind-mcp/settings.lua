local this = {}
this.metadata = toml.loadFile("Data Files\\morrowind-mcp-metadata.toml") ---@type MWSE.Metadata?
this.modName = this.metadata.package.name
this.version = this.metadata.package.version
this.description = this.metadata.package.description
this.repository = this.metadata.package.repository

this.shortModName = "morrowind-mcp"
this.configPath = "morrowind-mcp"
this.dataFiles = "Data Files\\"
this.modDirRelative = "MWSE\\mods\\morrowind-mcp\\"
this.modDir = this.dataFiles .. this.modDirRelative
-- Runtime-generated mod data is written under the mod directory so MO2/USVFS can redirect it to the overwrite target.
this.modDataDirRelative = this.modDirRelative
this.modDataDir = this.modDir
this.resourceRootDir = this.modDataDir .. "temp\\"
this.memoryDebugDumpDir = this.modDataDir .. "memory-dump\\"
this.uriScheme = "morrowind://"
this.navigationVisualizerChangedEvent = "MorrowindMCP:NavigationVisualizerChanged"
this.name_prefix = "mw-"
this.title_prefix = "[Morrowind] "
this.description_prefix = "[Morrowind] "

---@class MCP.MWSEConfig
this.defaultConfig = {
    disclaimer = 0, -- 0 is not accepted, 1 and above is accepted version.
    server = {
        address = "localhost",
        port = 33427, -- 3E427
    },

    notification = {
        showSubtitles = true,
        navigation = false,
        toolsCall = false,
        resourcesRead = false,
        resourcesSubscribe = false,
        resourcesUnsubscribe = false,
        promptsGet = false,
        httpErrors = false,
        jsonErrors = false,
        -- TODO tools and prompts errors? (isError)
    },

    autoplay = {
        vanityDisabled = true,
        skipMainMenu = false,
        -- ok modal dialog?
    },

    development = {
        -- if option is useful for agents, then it should be in the other menu.
        cellBorder = false,
        collisionBox = false,
        pathGrid = false,
        retainInactiveTerrainGrids = false,
        navigationVisualizer = {
            walkEnabled = true,
            waterEnabled = true,
            blockedEnabled = true,
            travelEnabled = true,
            nodeEnabled = true,
            travelDoorEnabled = true,
            terrainEnabled = true,
            staticObstacleEnabled = true,
        },
        logLevel = mwse.logLevel.info, ---@type mwseLogger.logLevel
        logToConsole = false,
        unitTest = false,
        debug = false,
    },
}

return this
