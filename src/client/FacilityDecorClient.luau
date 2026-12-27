--!strict
-- FacilityDecorClient: procedurally builds an underwater research & cannery interior
-- around workspace.Facility if workspace.Facility.Interior does not exist yet.
-- Everything is created client-side under workspace.Facility.Interior; nothing is replicated.

local Workspace = game:GetService("Workspace")

local FacilityDecorClient = {}
local started = false

type Bounds = {
	center: Vector3,
	size: Vector3,
	min: Vector3,
	max: Vector3,
}

local PALETTE = {
	Steel = Color3.fromRGB(38, 46, 54),
	SteelDark = Color3.fromRGB(24, 30, 36),
	SteelTrim = Color3.fromRGB(64, 78, 90),
	Glass = Color3.fromRGB(140, 220, 235),
	Glow = Color3.fromRGB(64, 220, 235),
	GlowWarm = Color3.fromRGB(255, 214, 130),
	Bubble = Color3.fromRGB(200, 240, 255),
}

local BUBBLE_TEXTURE = "rbxasset://textures/particles/smoke_main.dds"

local CORNERS = {
	Vector3.new(-0.5, -0.5, -0.5),
	Vector3.new(-0.5, -0.5, 0.5),
	Vector3.new(-0.5, 0.5, -0.5),
	Vector3.new(-0.5, 0.5, 0.5),
	Vector3.new(0.5, -0.5, -0.5),
	Vector3.new(0.5, -0.5, 0.5),
	Vector3.new(0.5, 0.5, -0.5),
	Vector3.new(0.5, 0.5, 0.5),
}

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function computeBounds(root: Instance): Bounds?
	local minX, minY, minZ = math.huge, math.huge, math.huge
	local maxX, maxY, maxZ = -math.huge, -math.huge, -math.huge
	local partCount = 0

	local function include(part: BasePart)
		local cframe = part.CFrame
		local size = part.Size
		for _, corner in ipairs(CORNERS) do
			local world = cframe * Vector3.new(size.X * corner.X, size.Y * corner.Y, size.Z * corner.Z)
			minX = math.min(minX, world.X)
			minY = math.min(minY, world.Y)
			minZ = math.min(minZ, world.Z)
			maxX = math.max(maxX, world.X)
			maxY = math.max(maxY, world.Y)
			maxZ = math.max(maxZ, world.Z)
		end
		partCount += 1
	end

	if root:IsA("BasePart") then
		include(root)
	end
	for _, descendant in ipairs(root:GetDescendants()) do
		if descendant:IsA("BasePart") then
			include(descendant)
		end
	end

	if partCount == 0 then
		return nil
	end

	local minV = Vector3.new(minX, minY, minZ)
	local maxV = Vector3.new(maxX, maxY, maxZ)
	return {
		center = (minV + maxV) * 0.5,
		size = maxV - minV,
		min = minV,
		max = maxV,
	}
end

local function makeFolder(name: string, parent: Instance): Folder
	local folder = Instance.new("Folder")
	folder.Name = name
	folder.Parent = parent
	return folder
end

local function makeDecorPart(name: string, parent: Instance, props: { [string]: any }): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	for key, value in pairs(props) do
		part[key] = value
	end
	part.Parent = parent
	return part
end

local function buildWalls(interior: Folder, bounds: Bounds): ()
	local wallsFolder = makeFolder("Walls", interior)
	local thickness = math.clamp(math.min(bounds.size.X, bounds.size.Z) * 0.02, 0.4, 1.2)
	local height = bounds.size.Y + 6

	local north = makeDecorPart("Wall_North", wallsFolder, {
		Size = Vector3.new(bounds.size.X + thickness * 2, height, thickness),
		CFrame = CFrame.new(bounds.center.X, bounds.min.Y + height * 0.5, bounds.min.Z - thickness * 0.5),
		Color = PALETTE.Steel,
		Material = Enum.Material.DiamondPlate,
	})
	local south = makeDecorPart("Wall_South", wallsFolder, {
		Size = Vector3.new(bounds.size.X + thickness * 2, height, thickness),
		CFrame = CFrame.new(bounds.center.X, bounds.min.Y + height * 0.5, bounds.max.Z + thickness * 0.5),
		Color = PALETTE.Steel,
		Material = Enum.Material.DiamondPlate,
	})
	local west = makeDecorPart("Wall_West", wallsFolder, {
		Size = Vector3.new(thickness, height, bounds.size.Z + thickness * 2),
		CFrame = CFrame.new(bounds.min.X - thickness * 0.5, bounds.min.Y + height * 0.5, bounds.center.Z),
		Color = PALETTE.SteelDark,
		Material = Enum.Material.DiamondPlate,
	})
	local east = makeDecorPart("Wall_East", wallsFolder, {
		Size = Vector3.new(thickness, height, bounds.size.Z + thickness * 2),
		CFrame = CFrame.new(bounds.max.X + thickness * 0.5, bounds.min.Y + height * 0.5, bounds.center.Z),
		Color = PALETTE.SteelDark,
		Material = Enum.Material.DiamondPlate,
	})

	-- Trim strips along the wall tops so the steel reads as industrial panelling.
	for _, wall in ipairs({ north, south, west, east }) do
		makeDecorPart(wall.Name .. "_Trim", wallsFolder, {
			Size = Vector3.new(wall.Size.X * 1.01, 0.35, wall.Size.Z * 1.06),
			CFrame = wall.CFrame * CFrame.new(0, wall.Size.Y * 0.5 - 0.2, 0),
			Color = PALETTE.SteelTrim,
			Material = Enum.Material.Metal,
		})
	end
end

local function buildDome(interior: Folder, bounds: Bounds): ()
	local domeFolder = makeFolder("Dome", interior)
	local diameter = math.max(bounds.size.X, bounds.size.Z) * 1.18
	local baseY = bounds.min.Y + bounds.size.Y + 6

	makeDecorPart("ObservationDome", domeFolder, {
		Shape = Enum.PartType.Ball,
		Size = Vector3.new(diameter, diameter * 0.45, diameter),
		CFrame = CFrame.new(bounds.center.X, baseY, bounds.center.Z),
		Color = PALETTE.Glass,
		Material = Enum.Material.Glass,
		Transparency = 0.78,
		Reflectance = 0.08,
	})

	-- Ribbed steel ring where the dome meets the walls.
	local ringRadius = math.max(bounds.size.X, bounds.size.Z) * 0.5 + 0.9
	makeDecorPart("DomeRing", domeFolder, {
		Shape = Enum.PartType.Ball,
		Size = Vector3.new(ringRadius * 2, 0.5, ringRadius * 2),
		CFrame = CFrame.new(bounds.center.X, baseY - 0.1, bounds.center.Z),
		Color = PALETTE.SteelTrim,
		Material = Enum.Material.Metal,
	})

	-- A single neon work light inside the dome so the glass catches a highlight.
	local domeLightPart = makeDecorPart("DomeLight", domeFolder, {
		Size = Vector3.new(3, 0.3, 3),
		CFrame = CFrame.new(bounds.center.X, baseY + diameter * 0.34, bounds.center.Z),
		Color = PALETTE.Glow,
		Material = Enum.Material.Neon,
		Transparency = 0.15,
	})
	local light = Instance.new("PointLight")
	light.Color = PALETTE.Glow
	light.Brightness = 1.6
	light.Range = diameter * 0.6
	light.Shadows = false
	light.Parent = domeLightPart
end

local function buildWindowFrame(framesFolder: Folder, window: Instance, bounds: Bounds, index: number): ()
	local bar = math.clamp(math.min(bounds.size.X, bounds.size.Y, bounds.size.Z) * 0.08, 0.18, 0.65)
	local minV = bounds.min - Vector3.new(bar * 0.5, bar * 0.5, bar * 0.5)
	local maxV = bounds.max + Vector3.new(bar * 0.5, bar * 0.5, bar * 0.5)
	local center = (minV + maxV) * 0.5
	local size = maxV - minV

	local frameFolder = makeFolder(string.format("Frame_%d_%s", index, window.Name), framesFolder)

	-- 12 edges of a box frame enclosing the observation window.
	for _, y in ipairs({ minV.Y + bar * 0.5, maxV.Y - bar * 0.5 }) do
		for _, z in ipairs({ minV.Z + bar * 0.5, maxV.Z - bar * 0.5 }) do
			makeDecorPart("RailX", frameFolder, {
				Size = Vector3.new(size.X, bar, bar),
				CFrame = CFrame.new(center.X, y, z),
				Color = PALETTE.SteelTrim,
				Material = Enum.Material.Metal,
			})
		end
	end
	for _, x in ipairs({ minV.X + bar * 0.5, maxV.X - bar * 0.5 }) do
		for _, z in ipairs({ minV.Z + bar * 0.5, maxV.Z - bar * 0.5 }) do
			makeDecorPart("RailY", frameFolder, {
				Size = Vector3.new(bar, size.Y, bar),
				CFrame = CFrame.new(x, center.Y, z),
				Color = PALETTE.SteelTrim,
				Material = Enum.Material.Metal,
			})
		end
	end
	for _, x in ipairs({ minV.X + bar * 0.5, maxV.X - bar * 0.5 }) do
		for _, y in ipairs({ minV.Y + bar * 0.5, maxV.Y - bar * 0.5 }) do
			makeDecorPart("RailZ", frameFolder, {
				Size = Vector3.new(bar, bar, size.Z),
				CFrame = CFrame.new(x, y, center.Z),
				Color = PALETTE.SteelTrim,
				Material = Enum.Material.Metal,
			})
		end
	end
end

local function buildWindowLights(lightsFolder: Folder, window: Instance, bounds: Bounds, index: number): ()
	local fixture = makeDecorPart(string.format("TankSpotlight_%d_%s", index, window.Name), lightsFolder, {
		Size = Vector3.new(math.clamp(bounds.size.X * 0.12, 0.5, 2.0), 0.25, math.clamp(bounds.size.Z * 0.12, 0.5, 2.0)),
		CFrame = CFrame.new(bounds.center.X, bounds.max.Y - 0.2, bounds.center.Z),
		Color = PALETTE.Glow,
		Material = Enum.Material.Neon,
		Transparency = 0.1,
	})

	local spot = Instance.new("Spotlight")
	spot.Face = Enum.NormalId.Bottom
	spot.Angle = 70
	spot.Range = math.clamp(bounds.size.Y * 2.2, 12, 60)
	spot.Brightness = 2.4
	spot.Color = PALETTE.Glow
	spot.Shadows = false
	spot.Parent = fixture
end

local function buildWindowBubbles(bubblesFolder: Folder, window: Instance, bounds: Bounds, index: number): ()
	local emitterPart = makeDecorPart(string.format("Bubbles_%d_%s", index, window.Name), bubblesFolder, {
		Size = Vector3.new(0.2, 0.2, 0.2),
		CFrame = CFrame.new(bounds.center.X, bounds.min.Y + bounds.size.Y * 0.15, bounds.center.Z),
		Transparency = 1,
	})

	local emitter = Instance.new("ParticleEmitter")
	emitter.Name = "RisingBubbles"
	emitter.Texture = BUBBLE_TEXTURE
	emitter.Rate = math.clamp(bounds.size.X * bounds.size.Z * 0.012, 2, 8)
	emitter.Lifetime = NumberRange.new(2.5, 4.5)
	emitter.Speed = NumberRange.new(0.5, 1.3)
	emitter.SpreadAngle = Vector2.new(18, 18)
	emitter.Acceleration = Vector3.new(0, 1.6, 0)
	emitter.EmissionDirection = Enum.NormalId.Top
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.12),
		NumberSequenceKeypoint.new(0.5, 0.32),
		NumberSequenceKeypoint.new(1, 0.4),
	})
	emitter.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.95),
		NumberSequenceKeypoint.new(0.2, 0.55),
		NumberSequenceKeypoint.new(0.8, 0.45),
		NumberSequenceKeypoint.new(1, 1),
	})
	emitter.Color = ColorSequence.new(PALETTE.Bubble)
	emitter.LightEmission = 0.45
	emitter.LightInfluence = 0.6
	emitter.ZOffset = 0.4
	emitter.Parent = emitterPart
end

---------------------------------------------------------------------------
-- Window decoration (also runs incrementally as tanks stream in)
---------------------------------------------------------------------------

local decoratedWindows: { [Instance]: boolean } = {}
local windowIndex = 0

local function decorateWindow(interior: Folder, candidate: Instance): ()
	if string.match(candidate.Name, "^Window_") == nil then
		return
	end
	if decoratedWindows[candidate] then
		return
	end
	local windowBounds = computeBounds(candidate)
	if windowBounds == nil then
		return
	end
	decoratedWindows[candidate] = true
	windowIndex += 1

	local framesFolder = interior:FindFirstChild("WindowFrames") or makeFolder("WindowFrames", interior)
	local lightsFolder = interior:FindFirstChild("TankLights") or makeFolder("TankLights", interior)
	local bubblesFolder = interior:FindFirstChild("AirBubbles") or makeFolder("AirBubbles", interior)

	buildWindowFrame(framesFolder :: Folder, candidate, windowBounds, windowIndex)
	buildWindowLights(lightsFolder :: Folder, candidate, windowBounds, windowIndex)
	buildWindowBubbles(bubblesFolder :: Folder, candidate, windowBounds, windowIndex)
end

local function findWindowAncestor(instance: Instance, facility: Instance): Instance?
	local current = instance.Parent
	while current ~= nil and current ~= facility do
		if string.match(current.Name, "^Window_") ~= nil then
			return current
		end
		current = current.Parent
	end
	return nil
end

local function watchFacility(facility: Instance, interior: Folder): ()
	facility.DescendantAdded:Connect(function(descendant: Instance)
		if string.match(descendant.Name, "^Window_") ~= nil then
			decorateWindow(interior, descendant)
		elseif descendant:IsA("BasePart") then
			local window = findWindowAncestor(descendant, facility)
			if window ~= nil then
				decorateWindow(interior, window)
			end
		end
	end)
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------

function FacilityDecorClient.BuildInterior(facility: Instance): Folder?
	local existing = facility:FindFirstChild("Interior")
	if existing ~= nil then
		return existing :: Folder
	end

	local bounds = computeBounds(facility)
	if bounds == nil then
		return nil
	end

	local interior = Instance.new("Folder")
	interior.Name = "Interior"

	buildWalls(interior, bounds)
	buildDome(interior, bounds)
	makeFolder("WindowFrames", interior)
	makeFolder("TankLights", interior)
	makeFolder("AirBubbles", interior)

	interior.Parent = facility

	-- Decorate every Window_<TierId> tank that is already present.
	for _, descendant in ipairs(facility:GetDescendants()) do
		decorateWindow(interior, descendant)
	end

	return interior
end

function FacilityDecorClient.Start(): ()
	if started then
		return
	end
	started = true

	-- workspace.Facility may load before or after the player joins, and its parts
	-- may stream in later, so keep checking until the interior has been built.
	task.spawn(function()
		while true do
			local facility = Workspace:FindFirstChild("Facility")
			if facility ~= nil then
				local interior = FacilityDecorClient.BuildInterior(facility)
				if interior ~= nil then
					watchFacility(facility, interior)
					return
				end
			end
			task.wait(0.5)
		end
	end)
end

return FacilityDecorClient
