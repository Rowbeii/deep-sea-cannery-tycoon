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

type Layout = {
	centerX: number,
	centerZ: number,
	width: number,
	depth: number,
	floorY: number,
	ceilingY: number,
}

-- Fallback layout if the FacilityFloor part cannot be found.
local DEFAULT_WIDTH = 110
local DEFAULT_DEPTH = 60
local CEILING_HEIGHT = 26
local WALL_THICKNESS = 1.6
local CEILING_THICKNESS = 1.4
local PILLAR_SIZE = 3.4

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

local function readLayout(facility: Instance): Layout
	local floorPart: BasePart? = nil
	for _, descendant in ipairs(facility:GetDescendants()) do
		if descendant:IsA("BasePart") and string.lower(descendant.Name) == "facilityfloor" then
			floorPart = descendant
			break
		end
	end

	local width = DEFAULT_WIDTH
	local depth = DEFAULT_DEPTH
	local centerX = 0
	local centerZ = 0
	local floorY = 0
	if floorPart ~= nil then
		width = floorPart.Size.X
		depth = floorPart.Size.Z
		centerX = floorPart.Position.X
		centerZ = floorPart.Position.Z
		floorY = floorPart.Position.Y + floorPart.Size.Y * 0.5
	end

	return {
		centerX = centerX,
		centerZ = centerZ,
		width = width,
		depth = depth,
		floorY = floorY,
		ceilingY = floorY + CEILING_HEIGHT,
	}
end

local function buildWalls(interior: Folder, layout: Layout): ()
	local wallsFolder = makeFolder("Walls", interior)
	local thickness = WALL_THICKNESS
	local height = layout.ceilingY - layout.floorY
	local centerY = layout.floorY + height * 0.5
	local halfW = layout.width * 0.5
	local halfD = layout.depth * 0.5

	local walls = {
		makeDecorPart("Wall_North", wallsFolder, {
			Size = Vector3.new(layout.width + thickness * 2, height, thickness),
			CFrame = CFrame.new(layout.centerX, centerY, layout.centerZ - halfD - thickness * 0.5),
			Color = PALETTE.Steel,
			Material = Enum.Material.DiamondPlate,
		}),
		makeDecorPart("Wall_South", wallsFolder, {
			Size = Vector3.new(layout.width + thickness * 2, height, thickness),
			CFrame = CFrame.new(layout.centerX, centerY, layout.centerZ + halfD + thickness * 0.5),
			Color = PALETTE.Steel,
			Material = Enum.Material.DiamondPlate,
		}),
		makeDecorPart("Wall_West", wallsFolder, {
			Size = Vector3.new(thickness, height, layout.depth + thickness * 2),
			CFrame = CFrame.new(layout.centerX - halfW - thickness * 0.5, centerY, layout.centerZ),
			Color = PALETTE.SteelDark,
			Material = Enum.Material.DiamondPlate,
		}),
		makeDecorPart("Wall_East", wallsFolder, {
			Size = Vector3.new(thickness, height, layout.depth + thickness * 2),
			CFrame = CFrame.new(layout.centerX + halfW + thickness * 0.5, centerY, layout.centerZ),
			Color = PALETTE.SteelDark,
			Material = Enum.Material.DiamondPlate,
		}),
	}

	-- Trim strips just under the ceiling so the steel reads as industrial panelling.
	for _, wall in ipairs(walls) do
		makeDecorPart(wall.Name .. "_Trim", wallsFolder, {
			Size = Vector3.new(wall.Size.X * 1.002, 0.5, wall.Size.Z * 1.05),
			CFrame = wall.CFrame * CFrame.new(0, wall.Size.Y * 0.5 - 0.5, 0),
			Color = PALETTE.SteelTrim,
			Material = Enum.Material.Metal,
		})
	end
end

local function buildPillars(interior: Folder, layout: Layout): ()
	local pillarsFolder = makeFolder("Pillars", interior)
	local height = layout.ceilingY - layout.floorY
	local centerY = layout.floorY + height * 0.5
	local inset = PILLAR_SIZE * 0.5

	for _, xSign in ipairs({ -1, 1 }) do
		for _, zSign in ipairs({ -1, 1 }) do
			local px = layout.centerX + xSign * (layout.width * 0.5 - inset)
			local pz = layout.centerZ + zSign * (layout.depth * 0.5 - inset)
			makeDecorPart(string.format("Pillar_%d_%d", xSign, zSign), pillarsFolder, {
				Size = Vector3.new(PILLAR_SIZE, height, PILLAR_SIZE),
				CFrame = CFrame.new(px, centerY, pz),
				Color = PALETTE.Steel,
				Material = Enum.Material.DiamondPlate,
			})
		end
	end
end

local function buildCeiling(interior: Folder, layout: Layout): ()
	local ceilingFolder = makeFolder("Ceiling", interior)
	local thickness = CEILING_THICKNESS
	local slabWidth = layout.width + WALL_THICKNESS * 2
	local slabDepth = layout.depth + WALL_THICKNESS * 2

	-- Solid, sealed industrial slab: its top face sits exactly at ceilingY.
	makeDecorPart("CeilingSlab", ceilingFolder, {
		Size = Vector3.new(slabWidth, thickness, slabDepth),
		CFrame = CFrame.new(layout.centerX, layout.ceilingY - thickness * 0.5, layout.centerZ),
		Color = PALETTE.SteelDark,
		Material = Enum.Material.DiamondPlate,
	})

	-- Steel cross-ribs under the slab.
	for i = -1, 1 do
		makeDecorPart(string.format("CeilingRib_%d", i + 2), ceilingFolder, {
			Size = Vector3.new(1.0, 0.8, slabDepth - 0.4),
			CFrame = CFrame.new(layout.centerX + i * layout.width * 0.28, layout.ceilingY - thickness - 0.4, layout.centerZ),
			Color = PALETTE.SteelTrim,
			Material = Enum.Material.Metal,
		})
	end

	-- Recessed, flush skylight panel centred in the slab at Y = ceilingY + 0.2.
	local skylightW = layout.width * 0.52
	local skylightD = layout.depth * 0.56
	local skylightY = layout.ceilingY + 0.2
	makeDecorPart("SkylightGlass", ceilingFolder, {
		Size = Vector3.new(skylightW, 0.4, skylightD),
		CFrame = CFrame.new(layout.centerX, skylightY, layout.centerZ),
		Color = PALETTE.Glass,
		Material = Enum.Material.Glass,
		Transparency = 0.62,
		Reflectance = 0.06,
	})

	local rim = 1.1
	local rimH = 0.6
	makeDecorPart("SkylightRim_North", ceilingFolder, {
		Size = Vector3.new(skylightW + rim * 2, rimH, rim),
		CFrame = CFrame.new(layout.centerX, skylightY, layout.centerZ - skylightD * 0.5 - rim * 0.5),
		Color = PALETTE.SteelTrim,
		Material = Enum.Material.Metal,
	})
	makeDecorPart("SkylightRim_South", ceilingFolder, {
		Size = Vector3.new(skylightW + rim * 2, rimH, rim),
		CFrame = CFrame.new(layout.centerX, skylightY, layout.centerZ + skylightD * 0.5 + rim * 0.5),
		Color = PALETTE.SteelTrim,
		Material = Enum.Material.Metal,
	})
	makeDecorPart("SkylightRim_West", ceilingFolder, {
		Size = Vector3.new(rim, rimH, skylightD),
		CFrame = CFrame.new(layout.centerX - skylightW * 0.5 - rim * 0.5, skylightY, layout.centerZ),
		Color = PALETTE.SteelTrim,
		Material = Enum.Material.Metal,
	})
	makeDecorPart("SkylightRim_East", ceilingFolder, {
		Size = Vector3.new(rim, rimH, skylightD),
		CFrame = CFrame.new(layout.centerX + skylightW * 0.5 + rim * 0.5, skylightY, layout.centerZ),
		Color = PALETTE.SteelTrim,
		Material = Enum.Material.Metal,
	})
end

local function getWindowPart(window: Instance): BasePart?
	if window:IsA("BasePart") then
		return window
	end
	local best: BasePart? = nil
	for _, descendant in ipairs(window:GetDescendants()) do
		if descendant:IsA("BasePart") then
			if best == nil or descendant.Size.Magnitude > best.Size.Magnitude then
				best = descendant
			end
		end
	end
	return best
end

local function buildWindowFrame(framesFolder: Folder, window: Instance, index: number): ()
	local part = getWindowPart(window)
	if part == nil then
		return
	end

	local size = part.Size
	local base = part.CFrame
	local bar = math.clamp(math.min(size.X, size.Y, size.Z) * 0.12, 0.7, 1.6)
	local depth = size.Z + bar
	local frameFolder = makeFolder(string.format("Frame_%d_%s", index, part.Name), framesFolder)

	-- Thick top, bottom, left and right perimeter beams flush around the tank's exact Size and CFrame.
	local beams = {
		{
			name = "BeamTop",
			offset = Vector3.new(0, size.Y * 0.5 + bar * 0.5, 0),
			beamSize = Vector3.new(size.X + bar * 2, bar, depth),
		},
		{
			name = "BeamBottom",
			offset = Vector3.new(0, -(size.Y * 0.5 + bar * 0.5), 0),
			beamSize = Vector3.new(size.X + bar * 2, bar, depth),
		},
		{
			name = "BeamLeft",
			offset = Vector3.new(-(size.X * 0.5 + bar * 0.5), 0, 0),
			beamSize = Vector3.new(bar, size.Y + bar * 2, depth),
		},
		{
			name = "BeamRight",
			offset = Vector3.new(size.X * 0.5 + bar * 0.5, 0, 0),
			beamSize = Vector3.new(bar, size.Y + bar * 2, depth),
		},
	}
	for _, beam in ipairs(beams) do
		makeDecorPart(beam.name, frameFolder, {
			Size = beam.beamSize,
			CFrame = base * CFrame.new(beam.offset),
			Color = PALETTE.SteelTrim,
			Material = Enum.Material.Metal,
		})
	end

	-- Corner bolts on both faces of the frame.
	local boltSize = bar * 0.95
	for _, zSign in ipairs({ 1, -1 }) do
		for _, xSign in ipairs({ 1, -1 }) do
			for _, ySign in ipairs({ 1, -1 }) do
				local offset = Vector3.new(
					xSign * (size.X * 0.5 + bar * 0.5),
					ySign * (size.Y * 0.5 + bar * 0.5),
					zSign * (size.Z * 0.5 + bar * 0.35)
				)
				makeDecorPart("Bolt", frameFolder, {
					Shape = Enum.PartType.Ball,
					Size = Vector3.new(boltSize, boltSize, boltSize),
					CFrame = base * CFrame.new(offset),
					Color = PALETTE.GlowWarm,
					Material = Enum.Material.Metal,
				})
			end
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

-- Matches every tank object by name prefix only (Window_Mackerel, Window_Bluefin,
-- Window_Oarfish, Window_Sardine, ...) — deliberately not filtered by TycoonConfig ids.
local function isWindowObject(instance: Instance): boolean
	return string.sub(instance.Name, 1, 7) == "Window_"
end

local function decorateWindow(interior: Folder, candidate: Instance): ()
	if not isWindowObject(candidate) then
		return
	end
	if decoratedWindows[candidate] then
		return
	end
	if getWindowPart(candidate) == nil then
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

	buildWindowFrame(framesFolder :: Folder, candidate, windowIndex)
	buildWindowLights(lightsFolder :: Folder, candidate, windowBounds, windowIndex)
	buildWindowBubbles(bubblesFolder :: Folder, candidate, windowBounds, windowIndex)
end

local function findWindowAncestor(instance: Instance, facility: Instance): Instance?
	local current = instance.Parent
	while current ~= nil and current ~= facility do
		if isWindowObject(current) then
			return current
		end
		current = current.Parent
	end
	return nil
end

local function decorateFacilityWindows(facility: Instance, interior: Folder): ()
	for _, child in ipairs(facility:GetChildren()) do
		if isWindowObject(child) then
			decorateWindow(interior, child)
		end
	end
end

local function watchFacility(facility: Instance, interior: Folder): ()
	facility.DescendantAdded:Connect(function(descendant: Instance)
		if isWindowObject(descendant) then
			decorateWindow(interior, descendant)
		elseif descendant:IsA("BasePart") then
			local window = findWindowAncestor(descendant, facility)
			if window ~= nil then
				decorateWindow(interior, window)
			end
		end
	end)

	-- Safety net for tanks whose parts arrive in an unusual order: re-check the
	-- direct children periodically; decorateWindow is idempotent.
	task.spawn(function()
		while true do
			task.wait(1)
			if facility.Parent == nil then
				return
			end
			decorateFacilityWindows(facility, interior)
		end
	end)
end

---------------------------------------------------------------------------
-- Hide loose imported meshes (Sardine, Mackerel, Bluefin, Oarfish, can_mesh)
---------------------------------------------------------------------------

local RAW_MESH_NAMES: { [string]: boolean } = {
	sardine = true,
	mackerel = true,
	bluefin = true,
	oarfish = true,
	can_mesh = true,
}

local hiddenRawMeshes: { [Instance]: boolean } = {}

local function hideRawMesh(instance: Instance): ()
	if hiddenRawMeshes[instance] then
		return
	end
	hiddenRawMeshes[instance] = true

	local function hidePart(part: BasePart)
		if part:GetAttribute("RawTransparency") == nil then
			part:SetAttribute("RawTransparency", part.Transparency)
		end
		part.Anchored = true
		part.CanCollide = false
		part.CanQuery = false
		part.CanTouch = false
		part.CastShadow = false
		part.Transparency = 1
	end

	if instance:IsA("BasePart") then
		hidePart(instance)
	end
	for _, descendant in ipairs(instance:GetDescendants()) do
		if descendant:IsA("BasePart") then
			hidePart(descendant)
		end
	end
end

local function hideRawWorkspaceMeshes(): ()
	for _, descendant in ipairs(Workspace:GetDescendants()) do
		if (descendant:IsA("Model") or descendant:IsA("BasePart")) and RAW_MESH_NAMES[string.lower(descendant.Name)] == true then
			hideRawMesh(descendant)
		end
	end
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

	local layout = readLayout(facility)

	local interior = Instance.new("Folder")
	interior.Name = "Interior"

	buildWalls(interior, layout)
	buildPillars(interior, layout)
	buildCeiling(interior, layout)
	makeFolder("WindowFrames", interior)
	makeFolder("TankLights", interior)
	makeFolder("AirBubbles", interior)

	interior.Parent = facility

	-- Frame, spotlight and bubble-emitter every direct Window_* child of the facility,
	-- whatever it is called (Window_Mackerel, Window_Bluefin, Window_Oarfish, ...).
	decorateFacilityWindows(facility, interior)

	hideRawWorkspaceMeshes()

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
