--!strict
-- AmbianceClient: shifts Lighting ambiance to match the deepest unlocked tier.
-- Tiers come from TycoonConfig.Tiers when present, otherwise from TycoonConfig.Fish
-- (ordered by Value), so both the tier list and the fish table work.

local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local TycoonConfig = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("TycoonConfig"))
local Config: any = TycoonConfig

local TWEEN_TIME = 2.5
local DEFAULT_LEVELS_PER_TIER = 10

type Atmosphere = {
	Ambient: Color3,
	FogColor: Color3,
	FogEnd: number,
	Brightness: number,
}

type Tier = {
	id: string,
	index: number,
	unlockLevel: number,
}

-- Shallow water -> abyssal trench. Interpolated by tier progress.
local ATMOSPHERE_STOPS: { Atmosphere } = {
	{ Ambient = Color3.fromRGB(110, 130, 140), FogColor = Color3.fromRGB(140, 185, 195), FogEnd = 900, Brightness = 2.2 },
	{ Ambient = Color3.fromRGB(75, 115, 135), FogColor = Color3.fromRGB(85, 145, 165), FogEnd = 650, Brightness = 1.8 },
	{ Ambient = Color3.fromRGB(45, 85, 115), FogColor = Color3.fromRGB(40, 105, 135), FogEnd = 420, Brightness = 1.4 },
	{ Ambient = Color3.fromRGB(20, 50, 85), FogColor = Color3.fromRGB(12, 65, 100), FogEnd = 240, Brightness = 1.0 },
}

local AmbianceClient = {}
local started = false
local currentTween: Tween? = nil
local deepestAppliedIndex = 0

local function resolveTiers(): { Tier }
	local source = Config.Tiers
	if typeof(source) ~= "table" then
		source = Config.Fish
	end

	local entries: { { id: string, data: any } } = {}
	if typeof(source) == "table" then
		for id, data in pairs(source) do
			if typeof(id) == "string" and typeof(data) == "table" then
				table.insert(entries, { id = id, data = data })
			end
		end
	end
	table.sort(entries, function(a, b)
		local valueA = typeof(a.data.Value) == "number" and a.data.Value or 0
		local valueB = typeof(b.data.Value) == "number" and b.data.Value or 0
		if valueA ~= valueB then
			return valueA < valueB
		end
		return a.id < b.id
	end)

	local tiers: { Tier } = {}
	for index, entry in ipairs(entries) do
		local unlockLevel = DEFAULT_LEVELS_PER_TIER * (index - 1)
		if typeof(entry.data.UnlockLevel) == "number" then
			unlockLevel = entry.data.UnlockLevel
		end
		table.insert(tiers, {
			id = entry.id,
			index = index,
			unlockLevel = unlockLevel,
		})
	end
	return tiers
end

local function totalLevels(levels: any): number
	local total = 0
	if typeof(levels) == "table" then
		for _, level in pairs(levels) do
			if typeof(level) == "number" then
				total += level
			end
		end
	end
	return total
end

local function atmosphereFor(progress: number): Atmosphere
	local scaled = math.clamp(progress, 0, 1) * (#ATMOSPHERE_STOPS - 1)
	local lowIndex = math.floor(scaled) + 1
	local highIndex = math.min(lowIndex + 1, #ATMOSPHERE_STOPS)
	local alpha = scaled - (lowIndex - 1)
	local low = ATMOSPHERE_STOPS[lowIndex]
	local high = ATMOSPHERE_STOPS[highIndex]
	return {
		Ambient = low.Ambient:Lerp(high.Ambient, alpha),
		FogColor = low.FogColor:Lerp(high.FogColor, alpha),
		FogEnd = low.FogEnd + (high.FogEnd - low.FogEnd) * alpha,
		Brightness = low.Brightness + (high.Brightness - low.Brightness) * alpha,
	}
end

local function applyDeepestTier(tiers: { Tier }, payload: any): ()
	if typeof(payload) ~= "table" then
		return
	end

	local total = totalLevels(payload.levels)
	local deepest: Tier? = nil
	for _, tier in ipairs(tiers) do
		if total >= tier.unlockLevel then
			deepest = tier
		end
	end
	if deepest == nil or deepest.index <= deepestAppliedIndex then
		return
	end
	deepestAppliedIndex = deepest.index

	local progress = if #tiers > 1 then (deepest.index - 1) / (#tiers - 1) else 0
	local target = atmosphereFor(progress)

	if currentTween ~= nil then
		currentTween:Cancel()
		currentTween = nil
	end

	local tween = TweenService:Create(
		Lighting,
		TweenInfo.new(TWEEN_TIME, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut),
		{
			Ambient = target.Ambient,
			FogColor = target.FogColor,
			FogEnd = target.FogEnd,
			Brightness = target.Brightness,
		}
	)
	currentTween = tween
	tween:Play()
end

function AmbianceClient.Start(): ()
	if started then
		return
	end
	started = true

	local tiers = resolveTiers()
	if #tiers == 0 then
		warn("[AmbianceClient] No tiers found in TycoonConfig.Tiers or TycoonConfig.Fish")
		return
	end

	local remotes = ReplicatedStorage:WaitForChild("Remotes", 20)
	if remotes == nil then
		warn("[AmbianceClient] ReplicatedStorage.Remotes never appeared")
		return
	end
	local syncState = remotes:WaitForChild("SyncState", 15)
	if syncState == nil or not syncState:IsA("RemoteEvent") then
		warn("[AmbianceClient] Remotes.SyncState is missing")
		return
	end

	syncState.OnClientEvent:Connect(function(payload: any)
		applyDeepestTier(tiers, payload)
	end)
end

return AmbianceClient
