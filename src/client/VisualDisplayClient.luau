--!strict
-- VisualDisplayClient: populates Facility windows with swimming fish cloned from
-- ReplicatedStorage.FishTemplates and swaps the CanDisplay_<TierId> textures as tiers unlock.
-- Tiers come from TycoonConfig.Tiers when present, otherwise from TycoonConfig.Fish
-- (ordered by Value), so Window_Sardine etc. resolve out of the box.

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local TycoonConfig = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("TycoonConfig"))
local Config: any = TycoonConfig

local MAX_WINDOW_FISH = 3
local DEFAULT_LEVELS_PER_TIER = 10

type Tier = {
	id: string,
	index: number,
	unlockLevel: number,
	canTextureId: string?,
	color: Color3,
}

type Bounds = {
	center: Vector3,
	size: Vector3,
}

type Swimmer = {
	instance: Instance,
	origin: Vector3,
	axis: Vector3,
	amplitude: number,
	bobAmplitude: number,
	speed: number,
	bobSpeed: number,
	phase: number,
}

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

local VisualDisplayClient = {}
local started = false
local swimmers: { Swimmer } = {}
local spawnedTiers: { [string]: boolean } = {}
local textureApplied: { [string]: string } = {}
local rng = Random.new()

local function fishColorFor(index: number, tierCount: number): Color3
	local ratio = if tierCount > 1 then (index - 1) / (tierCount - 1) else 0
	-- teal (shallow) -> violet (abyssal)
	local hue = 0.5 + ratio * 0.3
	return Color3.fromHSV(math.clamp(hue, 0, 0.85), 0.55, 0.95)
end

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
		local textureId: string? = nil
		if typeof(entry.data.CanTextureId) == "string" then
			textureId = entry.data.CanTextureId
		end
		table.insert(tiers, {
			id = entry.id,
			index = index,
			unlockLevel = unlockLevel,
			canTextureId = textureId,
			color = fishColorFor(index, #entries),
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

---------------------------------------------------------------------------
-- Bounding boxes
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

	local center = Vector3.new((minX + maxX) * 0.5, (minY + maxY) * 0.5, (minZ + maxZ) * 0.5)
	local size = Vector3.new(maxX - minX, maxY - minY, maxZ - minZ)
	return { center = center, size = size }
end

---------------------------------------------------------------------------
-- Fish templates
---------------------------------------------------------------------------

-- Config tier ids that differ from the imported Blender model names map onto a template here.
-- A tier entry in TycoonConfig may also set `Template` or `ModelName` to override this.
local FISH_TEMPLATE_FALLBACK: { [string]: string } = {
	Sardine = "Sardine",
	Tuna = "Mackerel",
	Swordfish = "Bluefin",
	DeepSeaEel = "Oarfish",
}

local function templateNameFor(tier: Tier): string
	local fish = Config.Fish
	if typeof(fish) == "table" and typeof(fish[tier.id]) == "table" then
		local data = fish[tier.id]
		if typeof(data.Template) == "string" then
			return data.Template
		end
		if typeof(data.ModelName) == "string" then
			return data.ModelName
		end
	end
	return FISH_TEMPLATE_FALLBACK[tier.id] or tier.id
end

local function findFishTemplate(tier: Tier): Instance?
	local templates = ReplicatedStorage:FindFirstChild("FishTemplates")
	if templates == nil then
		return nil
	end
	local wanted = templateNameFor(tier)
	local direct = templates:FindFirstChild(wanted)
	if direct ~= nil then
		return direct
	end
	local lowered = string.lower(wanted)
	for _, child in ipairs(templates:GetChildren()) do
		if string.lower(child.Name) == lowered then
			return child
		end
	end
	return nil
end

local function prepareClone(template: Instance): Instance
	local clone = template:Clone()
	if clone:IsA("BasePart") then
		clone.Anchored = true
		clone.CanCollide = false
		clone.CanQuery = false
		clone.CanTouch = false
	end
	for _, descendant in ipairs(clone:GetDescendants()) do
		if descendant:IsA("BasePart") then
			descendant.Anchored = true
			descendant.CanCollide = false
			descendant.CanQuery = false
			descendant.CanTouch = false
		end
	end
	return clone
end

local function setPose(instance: Instance, pose: CFrame): ()
	if instance:IsA("Model") then
		instance:PivotTo(pose)
	elseif instance:IsA("BasePart") then
		instance.CFrame = pose
	end
end

local function makePlaceholderPart(tier: Tier, fishLength: number, index: number): BasePart
	local part = Instance.new("Part")
	part.Name = string.format("PlaceholderFish_%s_%d", tier.id, index)
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Material = Enum.Material.SmoothPlastic
	part.Transparency = 0.2
	part.Color = tier.color
	-- Long axis on Z so the part points along +Z like the imported fish templates.
	part.Size = Vector3.new(fishLength * 0.22, fishLength * 0.32, fishLength)
	return part
end

---------------------------------------------------------------------------
-- Swimming fish
---------------------------------------------------------------------------

local function spawnFish(tier: Tier, window: Instance, bounds: Bounds): ()
	local size = bounds.size
	local span = math.max(size.X, size.Z)
	if span < 0.4 or size.Y < 0.2 then
		return
	end

	local axis = if size.X >= size.Z then Vector3.xAxis else Vector3.zAxis
	local depthAxis = if axis == Vector3.xAxis then Vector3.zAxis else Vector3.xAxis
	local depthSpan = math.min(size.X, size.Z)

	local targetLength = math.clamp(span * 0.18, 0.45, 2.4)
	targetLength = math.min(targetLength, math.max(span - 0.2, 0.2))
	local bobAmplitude = math.clamp(size.Y * 0.18, 0.05, 0.4)

	local container: Instance = window
	if not window:IsA("Model") and not window:IsA("Folder") then
		container = window.Parent or Workspace
	end

	local template = findFishTemplate(tier)
	local templateBounds: Bounds? = nil
	local scale = 1.0
	if template ~= nil then
		templateBounds = computeBounds(template)
	else
		warn(
			string.format(
				"[VisualDisplayClient] No fish template for %s in ReplicatedStorage.FishTemplates, using placeholder",
				tier.id
			)
		)
	end
	if templateBounds ~= nil then
		local templateLength = math.max(templateBounds.size.X, templateBounds.size.Z, 0.01)
		local templateWidth = math.max(math.min(templateBounds.size.X, templateBounds.size.Z), 0.01)
		local lengthScale = targetLength / templateLength
		local depthScale = (depthSpan * 0.4) / templateWidth
		local heightScale = (size.Y * 0.6) / math.max(templateBounds.size.Y, 0.01)
		scale = math.clamp(math.min(lengthScale, depthScale, heightScale), 0.05, 10.0)
	end

	local fishLength = targetLength
	if templateBounds ~= nil then
		fishLength = math.max(templateBounds.size.X, templateBounds.size.Z) * scale
	end
	local amplitude = math.max(0.05, span * 0.5 - fishLength * 0.5 - 0.1)

	for index = 1, MAX_WINDOW_FISH do
		local instance: Instance
		if template ~= nil then
			instance = prepareClone(template)
			if scale ~= 1.0 then
				if instance:IsA("Model") then
					instance:ScaleTo(scale)
				elseif instance:IsA("BasePart") then
					instance.Size = instance.Size * scale
				end
			end
			instance.Name = string.format("%s_%d", template.Name, index)
		else
			instance = makePlaceholderPart(tier, targetLength, index)
		end

		local origin = bounds.center
			+ axis * rng:NextNumber(-amplitude * 0.3, amplitude * 0.3)
			+ depthAxis * rng:NextNumber(-depthSpan * 0.2, depthSpan * 0.2)
			+ Vector3.new(0, rng:NextNumber(-size.Y * 0.2, size.Y * 0.2), 0)
		-- Templates face +Z, so aim the look vector (-Z) opposite to the swim direction.
		setPose(instance, CFrame.lookAt(origin, origin - axis))
		instance.Parent = container

		table.insert(swimmers, {
			instance = instance,
			origin = origin,
			axis = axis,
			amplitude = amplitude,
			bobAmplitude = bobAmplitude,
			speed = rng:NextNumber(0.6, 1.4),
			bobSpeed = rng:NextNumber(1.2, 2.4),
			phase = rng:NextNumber(0, math.pi * 2),
		})
	end
end

local function stepSwimmers(): ()
	local now = os.clock()
	for _, swimmer in ipairs(swimmers) do
		local instance = swimmer.instance
		if instance.Parent ~= nil then
			local swing = math.sin(now * swimmer.speed + swimmer.phase)
			local velocity = math.cos(now * swimmer.speed + swimmer.phase)
			local bob = math.sin(now * swimmer.bobSpeed + swimmer.phase) * swimmer.bobAmplitude
			local position = swimmer.origin + swimmer.axis * (swing * swimmer.amplitude) + Vector3.new(0, bob, 0)
			local direction = swimmer.axis * (if velocity >= 0 then 1 else -1)
			setPose(instance, CFrame.lookAt(position, position - direction))
		end
	end
end

---------------------------------------------------------------------------
-- CanDisplay textures
---------------------------------------------------------------------------

local function applyTexture(target: Instance, textureId: string): boolean
	if target:IsA("Decal") then
		target.Texture = textureId
		return true
	end
	if target:IsA("Texture") then
		target.Texture = textureId
		return true
	end
	if target:IsA("MeshPart") then
		target.TextureID = textureId
		return true
	end
	if target:IsA("ImageLabel") then
		target.Image = textureId
		return true
	end
	if target:IsA("ImageButton") then
		target.Image = textureId
		return true
	end

	local existing = target:FindFirstChildWhichIsA("Decal") or target:FindFirstChildWhichIsA("Texture")
	if existing ~= nil then
		if existing:IsA("Decal") then
			existing.Texture = textureId
			return true
		elseif existing:IsA("Texture") then
			existing.Texture = textureId
			return true
		end
	end

	if target:IsA("BasePart") then
		local decal = Instance.new("Decal")
		decal.Name = "CanDisplay"
		decal.Face = Enum.NormalId.Front
		decal.Texture = textureId
		decal.Parent = target
		return true
	end

	return false
end

local function updateCanTextures(tier: Tier): ()
	local textureId = tier.canTextureId
	if textureId == nil then
		return
	end
	if textureApplied[tier.id] == textureId then
		return
	end

	local tag = "CanDisplay_" .. tier.id
	local applied = false
	for _, instance in ipairs(CollectionService:GetTagged(tag)) do
		if applyTexture(instance, textureId) then
			applied = true
		end
	end
	if applied then
		textureApplied[tier.id] = textureId
	end
end

---------------------------------------------------------------------------
-- Update loop
---------------------------------------------------------------------------

local function update(tiers: { Tier }, total: number): ()
	local facility = Workspace:FindFirstChild("Facility")

	for _, tier in ipairs(tiers) do
		if total >= tier.unlockLevel then
			updateCanTextures(tier)

			if facility ~= nil and spawnedTiers[tier.id] ~= true then
				local window = facility:FindFirstChild("Window_" .. tier.id)
				if window ~= nil then
					local bounds = computeBounds(window)
					if bounds ~= nil then
						spawnFish(tier, window, bounds)
						spawnedTiers[tier.id] = true
					end
				end
			end
		end
	end
end

function VisualDisplayClient.Start(): ()
	if started then
		return
	end
	started = true

	local tiers = resolveTiers()
	if #tiers == 0 then
		warn("[VisualDisplayClient] No tiers found in TycoonConfig.Tiers or TycoonConfig.Fish")
		return
	end

	RunService.Heartbeat:Connect(stepSwimmers)

	local remotes = ReplicatedStorage:WaitForChild("Remotes", 20)
	if remotes == nil then
		warn("[VisualDisplayClient] ReplicatedStorage.Remotes never appeared")
		return
	end
	local syncState = remotes:WaitForChild("SyncState", 15)
	if syncState == nil or not syncState:IsA("RemoteEvent") then
		warn("[VisualDisplayClient] Remotes.SyncState is missing")
		return
	end

	syncState.OnClientEvent:Connect(function(payload: any)
		if typeof(payload) ~= "table" then
			return
		end
		update(tiers, totalLevels(payload.levels))
	end)
end

return VisualDisplayClient
