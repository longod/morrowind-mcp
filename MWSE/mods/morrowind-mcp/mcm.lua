--- @param e modConfigReadyEventData
local function OnModConfigReady(e)
    local config = require("morrowind-mcp.config")
    local disclaimer = require("morrowind-mcp.disclaimer")
    local settings = require("morrowind-mcp.settings")
    local template = mwse.mcm.createTemplate(settings.modName)
    template:saveOnClose(settings.configPath, config)
    template:register()

    local page = template:createSideBarPage({
        label = settings.modName,
    })
    page.sidebar:createInfo({
        label = string.format("%s Version: %s", settings.modName, settings.version),
        text = settings.description,
    })
    page.sidebar:createHyperlink({
        text = "Nexus Mods Page",
        url = settings.metadata.package.homepage,
    })
    page.sidebar:createHyperlink({
        text = "GitHub Repository",
        url = settings.metadata.package.repository,
    })
    page.sidebar:createInfo({
        label = string.format("%s Version: %d", disclaimer.header, disclaimer.version),
        text = disclaimer.text,
    })
    page.sidebar:createHyperlink({
        text = "Full Disclaimer (GitHub)",
        url = settings.metadata.package.repository .. "/blob/main/README.md#disclaimer",
    })
    -- stop, start, restart buttons
    -- port, server status
    -- history

    do
        local server = page:createCategory({
            label = "Server",
            description = "Settings for this MCP server.",
        })
        server:createTextField({
            label = "Address",
            description = "The address this server will listen on.",
            variable = mwse.mcm.createTableVariable({
                id = "address",
                table = config.server,
            }),
            restartRequired = true,
        })
        server:createTextField({
            label = "Port",
            description = "The port this server will listen on.",
            variable = mwse.mcm.createTableVariable({
                id = "port",
                table = config.server,
            }),
            restartRequired = true,
            numbersOnly = true,
            converter = function(text)
                local num = tonumber(text)
                if num then
                    --- clamp to valid port range
                    num = math.max(1024, math.min(65535, num))
                    return num
                end
                return config.server.port
            end,
        })
    end

    do
        local notification = page:createCategory({
            label = "Notification",
            description = "Controls in-game notifications.",
        })
        notification:createOnOffButton({
            label = "Show Subtitles (Recommended)",
            description =
            "Since the agent will be able to capture the speech as text, it will be able to recognize it.",
            variable = mwse.mcm.createTableVariable({
                id = "showSubtitles",
                table = config.notification,
            }),
            restartRequired = true,
        })
        notification:createOnOffButton({
            label = "Navigation",
            description =
            "Shows an in-game notification when navigation starts, ends, or is canceled. Agents may misinterpret this player-facing message.",
            variable = mwse.mcm.createTableVariable({
                id = "navigation",
                table = config.notification,
            }),
        })
        notification:createOnOffButton({
            label = "Tools Call",
            description =
            "Shows an in-game notification when a tool is called. Agents may misinterpret this player-facing message.",
            variable = mwse.mcm.createTableVariable({
                id = "toolsCall",
                table = config.notification,
            }),
        })
        notification:createOnOffButton({
            label = "Resources Read",
            description =
            "Shows an in-game notification when a resource is read. Agents may misinterpret this player-facing message.",
            variable = mwse.mcm.createTableVariable({
                id = "resourcesRead",
                table = config.notification,
            }),
        })
        notification:createOnOffButton({
            label = "Resources Subscribe",
            description =
            "Shows an in-game notification when a resource is subscribed to. Agents may misinterpret this player-facing message.",
            variable = mwse.mcm.createTableVariable({
                id = "resourcesSubscribe",
                table = config.notification,
            }),
        })
        notification:createOnOffButton({
            label = "Resources Unsubscribe",
            description =
            "Shows an in-game notification when a resource is unsubscribed from. Agents may misinterpret this player-facing message.",
            variable = mwse.mcm.createTableVariable({
                id = "resourcesUnsubscribe",
                table = config.notification,
            }),
        })
        notification:createOnOffButton({
            label = "Prompts Get",
            description =
            "Shows an in-game notification when a prompt is retrieved. Agents may misinterpret this player-facing message.",
            variable = mwse.mcm.createTableVariable({
                id = "promptsGet",
                table = config.notification,
            }),
        })
        notification:createOnOffButton({
            label = "HTTP Errors",
            description =
            "Shows an in-game notification when an HTTP transport error occurs without an MCP error.",
            variable = mwse.mcm.createTableVariable({
                id = "httpErrors",
                table = config.notification,
            }),
        })
        notification:createOnOffButton({
            label = "MCP Errors",
            description =
            "Shows an in-game notification when the server encounters an MCP protocol error.",
            variable = mwse.mcm.createTableVariable({
                id = "jsonErrors",
                table = config.notification,
            }),
        })
    end

    do
        local autoplay = page:createCategory({
            label = "Autoplay",
            description = "Features for autoplay support.",
        })
        autoplay:createOnOffButton({
            label = "Disable Vanity Camera (Recommended)",
            description =
            "This is effective in preventing the agent from mistakenly believing that the situation has changed due to its own actions when it transitions to vanity mode.",
            variable = mwse.mcm.createTableVariable({
                id = "vanityDisabled",
                table = config.autoplay,
            }),
            restartRequired = true,
        })
        autoplay:createOnOffButton({
            label = "Automatic Continue",
            description =
            "After launching the game, the main menu will be automatically skipped, and the latest save file will be loaded.\nImportant: If you want to disable this feature, press the ESC key to open the Options menu and navigate to “MOD Settings.” Alternatively, delete this MOD's configuration file (Data Files/MWSE/config/morrowind-mcp.json).",
            variable = mwse.mcm.createTableVariable({
                id = "skipMainMenu",
                table = config.autoplay,
            }),
            restartRequired = true,
        })
    end

    do
        local dev = page:createCategory({
            label = "Development",
            description = "Features for development.",
        })
        dev:createOnOffButton({
            label = "Cell Borders",
            description = "Show cell borders in the world.",
            variable = mwse.mcm.createTableVariable({
                id = "cellBorder",
                table = config.development,
            }),
            callback = function(self)
                if tes3.worldController then
                    if tes3.worldController.menuController then
                        if self.variable.value ~= tes3.worldController.menuController.bordersEnabled then
                            tes3.worldController.menuController.bordersEnabled = self.variable.value
                        end
                    end
                end
            end
        })
        dev:createOnOffButton({
            label = "Collision Boxes",
            description = "Show collision boxes in the world.",
            variable = mwse.mcm.createTableVariable({
                id = "collisionBox",
                table = config.development,
            }),
            callback = function(self)
                if tes3.worldController then
                    if tes3.worldController.menuController then
                        if self.variable.value ~= tes3.worldController.menuController.collisionBoxesEnabled then
                            tes3.worldController.menuController.collisionBoxesEnabled = self.variable.value
                        end
                    end
                end
            end
        })
        dev:createOnOffButton({
            label = "Path Grid",
            description =
            "Show path grids in the world. but there is a bug where only pathgrids that have already been loaded are rendered.",
            variable = mwse.mcm.createTableVariable({
                id = "pathGrid",
                table = config.development,
            }),
            callback = function(self)
                if tes3.worldController then
                    if tes3.worldController.menuController then
                        if self.variable.value ~= tes3.worldController.menuController.pathGridShown then
                            tes3.worldController.menuController.pathGridShown = self.variable.value
                        end
                    end
                end
            end
        })
        dev:createOnOffButton({
            label = "Retain Inactive Terrain Grids",
            description = "Keep completed exterior terrain grids available for navigation after cells become inactive. Increases memory use until loading a save, disabling this option, or stopping the server. Applies without restarting; discarded grids are not restored.",
            variable = mwse.mcm.createTableVariable({
                id = "retainInactiveTerrainGrids",
                table = config.development,
            }),
        })
        dev:createOnOffButton({
            label = "Debug Mode",
            description = "Enable debug mode.",
            variable = mwse.mcm.createTableVariable({
                id = "debug",
                table = config.development,
            }),
            restartRequired = true,
        })
        local navigationVisualizer = dev:createCategory({
            label = "Navigation Visualizer",
            description = "Requires Debug Mode at startup. Display changes apply without restarting.",
        })
        local displayItems = {
            { id = "walkEnabled", label = "Walk Edges", description = "Ordinary connections between pathgrid nodes, including cell-border connections." },
            { id = "waterEnabled", label = "Water Edges", description = "Pathfinding graph connections classified as water." },
            { id = "blockedEnabled", label = "Blocked Edges", description = "Pathfinding graph connections marked as blocked." },
            { id = "travelEnabled", label = "Door Connections", description = "Connections from pathgrid nodes to travel doors." },
            { id = "nodeEnabled", label = "Nodes", description = "Pathgrid node markers." },
            { id = "travelDoorEnabled", label = "Door Positions", description = "Travel door position markers." },
            { id = "terrainEnabled", label = "Terrain Grid", description = "Walkable terrain grid with green interior edges and white cell borders." },
            { id = "staticObstacleEnabled", label = "Static Obstacles", description = "Demand-baked obstacle tiles, blocked samples and blocked connections. Displaying this layer never starts baking." },
        }
        for _, item in ipairs(displayItems) do
            local id = item.id
            navigationVisualizer:createOnOffButton({
                label = item.label,
                description = item.description,
                variable = mwse.mcm.createTableVariable({
                    id = id,
                    table = config.development.navigationVisualizer,
                }),
                callback = function(self)
                    event.trigger(settings.navigationVisualizerChangedEvent, { [id] = self.variable.value })
                end,
            })
        end
        -- createLogLevelOptions happens error when at the required.
        dev:createDropdown({
            label = "Logging Level",
            description = "Set the logging level. TRACE is the most verbose, and NONE will disable logging.",
            options = {
                { label = "TRACE", value = mwse.logLevel.trace },
                { label = "DEBUG", value = mwse.logLevel.debug },
                { label = "INFO",  value = mwse.logLevel.info },
                { label = "WARN",  value = mwse.logLevel.warn },
                { label = "ERROR", value = mwse.logLevel.error },
                { label = "NONE",  value = mwse.logLevel.none },
            },
            variable = mwse.mcm.createTableVariable({
                id = "logLevel",
                table = config.development,
            }),
            callback = function(self)
                local loggerFactory = require("morrowind-mcp.logger")
                loggerFactory.ApplyConfigToAll({ level = self.variable.value })
            end
        })
        dev:createOnOffButton({
            label = "Log to Console",
            description = "Log messages to the console.",
            variable = mwse.mcm.createTableVariable({
                id = "logToConsole",
                table = config.development,
            }),
            callback = function(self)
                local loggerFactory = require("morrowind-mcp.logger")
                loggerFactory.ApplyConfigToAll({ logToConsole = self.variable.value })
            end
        })
        dev:createOnOffButton({
            label = "Unit Test",
            description = "Run unit tests on startup.",
            variable = mwse.mcm.createTableVariable({
                id = "unitTest",
                table = config.development,
            }),
        })
    end
end

event.register(tes3.event.modConfigReady, OnModConfigReady)
