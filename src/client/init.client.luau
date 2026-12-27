--!strict
-- Main client entry point. Runs as a LocalScript in StarterPlayerScripts.

local UIBuilder = require(script.UIBuilder)
local AmbianceClient = require(script.AmbianceClient)
local VisualDisplayClient = require(script.VisualDisplayClient)
local FacilityDecorClient = require(script.FacilityDecorClient)

UIBuilder.Build()
AmbianceClient.Start()
FacilityDecorClient.Start()
VisualDisplayClient.Start()
