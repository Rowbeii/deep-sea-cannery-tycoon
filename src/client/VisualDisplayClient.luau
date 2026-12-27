--!strict
-- VisualDisplayClient: populates Facility windows with swimming fish cloned from
-- ReplicatedStorage.FishTemplates and swaps the CanDisplay_<TierId> textures as tiers unlock.
-- Tiers come from TycoonConfig.Tiers when present, otherwise from TycoonConfig.Fish
-- (ordered by Value), so Window_Sardine etc. resolve out of the box.

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local TycoonConfig = require(Shared:WaitForChild("TycoonConfig"))
local NumberFormat = require(Shared:WaitForChild("NumberFormat"))
local Config: any = TycoonConfig

local MAX_WINDOW_FISH = 3
local DEFAULT_LEVELS_PER_TIER = 10
local FONT_BOLD = Font.fromEnum(Enum.Font.GothamBold)
local FONT = Font.fromEnum(Enum.Font.Gotham)

type Tier = {
	id: string,
	displayName: string,
	index: number,
	unlockLevel: number,
	canTextureId: string?,
	upgradeId: string?,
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

type DisplayPedestal = {
	instance: Instance,
	base: CFrame,
	bobAmplitude: number,
	bobSpeed: number,
	rotateSpeed: number,
	phase: number,
	nameLabel: any,
	levelLabel: any,
	incomeLabel: any,
	upgradeId: string?,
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

local displays: { DisplayPedestal } = {}
local discoveredDisplays: { [Instance]: boolean } = {}
local tiersById: { [string]: Tier } = {}
local upgradeIds: { string } = {}
local latestLevels: { [string]: number } = {}
local latestPrestigeMultiplier = 1
local latestResearchMultiplier = 1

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
		local upgradeId: string? = nil
		if typeof(entry.data.UpgradeId) == "string" then
			upgradeId = entry.data.UpgradeId
		end
		local displayName = if typeof(entry.data.DisplayName) == "string" then entry.data.DisplayName else entry.id
		table.insert(tiers, {
			id = entry.id,
			displayName = displayName,
			index = index,
			unlockLevel = unlockLevel,
			canTextureId = textureId,
			upgradeId = upgradeId,
			color = fishColorFor(index, #entries),
		})
	end
	return tiers
end

local function sortedUpgradeIds(): { string }
	local ids: { string } = {}
	if typeof(Config.Upgrades) == "table" then
		for id in pairs(Config.Upgrades) do
			table.insert(ids, id)
		end
	end
	table.sort(ids, function(a: string, b: string): boolean
		local defA = Config.Upgrades[a]
		local defB = Config.Upgrades[b]
		if defA.BaseCost ~= defB.BaseCost then
			return defA.BaseCost < defB.BaseCost
		end
		return a < b
	end)
	return ids
end

local function round2(value: number): number
	if value ~= value or value == math.huge or value == -math.huge then
		return 0
	end
	return math.floor(value * 100 + 0.5) / 100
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

-- A clean clone kept before a loose workspace mesh is hidden, so later spawns stay visible.
local pristineCache: { [Instance]: Instance } = {}
local hiddenRawModels: { [Instance]: boolean } = {}

local function pristineSource(template: Instance): Instance
	local cached = pristineCache[template]
	if cached == nil then
		cached = template:Clone()
		pristineCache[template] = cached
	end
	return cached
end

local function hideRawModel(instance: Instance): ()
	if hiddenRawModels[instance] then
		return
	end
	hiddenRawModels[instance] = true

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

-- Breadth-first search of Workspace for an imported Blender model by name.
local function findInWorkspace(wantedName: string): Instance?
	local lowered = string.lower(wantedName)
	local queue: { Instance } = {}
	for _, child in ipairs(Workspace:GetChildren()) do
		table.insert(queue, child)
	end
	local head = 1
	local visited = 0
	while head <= #queue and visited < 6000 do
		local current = queue[head]
		head += 1
		visited += 1
		if (current:IsA("Model") or current:IsA("BasePart")) and string.lower(current.Name) == lowered then
			return current
		end
		for _, child in ipairs(current:GetChildren()) do
			table.insert(queue, child)
		end
	end
	return nil
end

local function findFishTemplate(tier: Tier): Instance?
	local wanted = templateNameFor(tier)
	local templates = ReplicatedStorage:FindFirstChild("FishTemplates")
	if templates ~= nil then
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
	end

	-- FishTemplates is missing or incomplete on the server: fall back to the
	-- imported Blender model still sitting loose in Workspace.
	return findInWorkspace(wanted)
end

local function findCanTemplate(): Instance?
	local direct = ReplicatedStorage:FindFirstChild("CanTemplate")
	if direct ~= nil then
		return direct
	end
	return findInWorkspace("can_mesh") or findInWorkspace("CanTemplate")
end

local function restoreVisibility(part: BasePart)
	local raw = part:GetAttribute("RawTransparency")
	if typeof(raw) == "number" then
		part.Transparency = raw
	end
end

local function prepareClone(template: Instance): Instance
	local clone = template:Clone()
	if clone:IsA("BasePart") then
		clone.Anchored = true
		clone.CanCollide = false
		clone.CanQuery = false
		clone.CanTouch = false
		restoreVisibility(clone)
	end
	for _, descendant in ipairs(clone:GetDescendants()) do
		if descendant:IsA("BasePart") then
			descendant.Anchored = true
			descendant.CanCollide = false
			descendant.CanQuery = false
			descendant.CanTouch = false
			restoreVisibility(descendant)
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
	local source: Instance? = nil
	local templateBounds: Bounds? = nil
	local scale = 1.0
	if template ~= nil then
		source = pristineSource(template)
		templateBounds = computeBounds(source)
	else
		warn(
			string.format(
				"[VisualDisplayClient] No fish template for %s in ReplicatedStorage.FishTemplates or Workspace, using placeholder",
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
		if source ~= nil then
			instance = prepareClone(source)
			if scale ~= 1.0 then
				if instance:IsA("Model") then
					instance:ScaleTo(scale)
				elseif instance:IsA("BasePart") then
					instance.Size = instance.Size * scale
				end
			end
			instance.Name = string.format("%s_%d", source.Name, index)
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

	-- Hide the original imported mesh once its clones exist.
	if template ~= nil and source ~= nil and template:IsDescendantOf(Workspace) then
		hideRawModel(template)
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
-- CanDisplay pedestals: slow rotation, gentle bob, and info billboards
---------------------------------------------------------------------------

local function upgradeIdForTier(tier: Tier): string?
	if tier.upgradeId ~= nil and typeof(Config.Upgrades) == "table" and Config.Upgrades[tier.upgradeId] ~= nil then
		return tier.upgradeId
	end
	if #upgradeIds == 0 then
		return nil
	end
	-- Fall back to the upgrade at the same position in BaseCost order.
	return upgradeIds[math.min(tier.index, #upgradeIds)]
end

local function discoverCanDisplays(facility: Instance?): { { instance: Instance, tier: Tier } }
	local found: { { instance: Instance, tier: Tier } } = {}
	local seen: { [Instance]: boolean } = {}

	local function add(instance: Instance, tier: Tier)
		if seen[instance] then
			return
		end
		seen[instance] = true
		table.insert(found, { instance = instance, tier = tier })
	end

	for id, tier in pairs(tiersById) do
		for _, tagged in ipairs(CollectionService:GetTagged("CanDisplay_" .. id)) do
			add(tagged, tier)
		end
	end
	if facility ~= nil then
		for _, descendant in ipairs(facility:GetDescendants()) do
			local suffix = string.match(descendant.Name, "^CanDisplay_(.+)$")
			if suffix ~= nil and tiersById[suffix] ~= nil then
				add(descendant, tiersById[suffix])
			end
		end
	end
	return found
end

local function createBillboard(container: Instance, position: Vector3, tier: Tier): { [string]: any }
	local anchor = Instance.new("Part")
	anchor.Name = "CanLabelAnchor_" .. tier.id
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.CastShadow = false
	anchor.Transparency = 1
	anchor.Size = Vector3.new(0.2, 0.2, 0.2)
	anchor.CFrame = CFrame.new(position)
	anchor.Parent = container

	local billboard = Instance.new("BillboardGui")
	billboard.Name = "TierInfo"
	billboard.Size = UDim2.fromOffset(176, 62)
	billboard.AlwaysOnTop = false
	billboard.MaxDistance = 90
	billboard.Adornee = anchor
	billboard.Parent = anchor

	local frame = Instance.new("Frame")
	frame.Name = "Card"
	frame.Size = UDim2.fromScale(1, 1)
	frame.BackgroundColor3 = Color3.fromRGB(6, 20, 34)
	frame.BackgroundTransparency = 0.18
	frame.BorderSizePixel = 0
	frame.Parent = billboard

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = frame

	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.fromRGB(31, 182, 201)
	stroke.Thickness = 1
	stroke.Transparency = 0.45
	stroke.Parent = frame

	local nameLabel = Instance.new("TextLabel")
	nameLabel.Name = "Name"
	nameLabel.BackgroundTransparency = 1
	nameLabel.Position = UDim2.new(0, 8, 0, 6)
	nameLabel.Size = UDim2.new(1, -16, 0, 18)
	nameLabel.FontFace = FONT_BOLD
	nameLabel.TextSize = 14
	nameLabel.TextColor3 = Color3.fromRGB(232, 247, 255)
	nameLabel.TextXAlignment = Enum.TextXAlignment.Center
	nameLabel.TextTruncate = Enum.TextTruncate.AtEnd
	nameLabel.Text = tier.displayName
	nameLabel.Parent = frame

	local levelLabel = Instance.new("TextLabel")
	levelLabel.Name = "Level"
	levelLabel.BackgroundTransparency = 1
	levelLabel.Position = UDim2.new(0, 8, 0, 24)
	levelLabel.Size = UDim2.new(1, -16, 0, 16)
	levelLabel.FontFace = FONT
	levelLabel.TextSize = 12
	levelLabel.TextColor3 = Color3.fromRGB(140, 175, 196)
	levelLabel.TextXAlignment = Enum.TextXAlignment.Center
	levelLabel.Text = "Lv 0 / 0"
	levelLabel.Parent = frame

	local incomeLabel = Instance.new("TextLabel")
	incomeLabel.Name = "Income"
	incomeLabel.BackgroundTransparency = 1
	incomeLabel.Position = UDim2.new(0, 8, 0, 40)
	incomeLabel.Size = UDim2.new(1, -16, 0, 16)
	incomeLabel.FontFace = FONT_BOLD
	incomeLabel.TextSize = 12
	incomeLabel.TextColor3 = Color3.fromRGB(120, 255, 160)
	incomeLabel.TextXAlignment = Enum.TextXAlignment.Center
	incomeLabel.Text = "+0/s"
	incomeLabel.Parent = frame

	return { nameLabel = nameLabel, levelLabel = levelLabel, incomeLabel = incomeLabel }
end

local function isPlaceholderDisplay(instance: Instance): boolean
	if not (instance:IsA("BasePart") or instance:IsA("Model")) then
		return false
	end
	if instance:IsA("MeshPart") then
		return false
	end
	for _, descendant in ipairs(instance:GetDescendants()) do
		if descendant:IsA("MeshPart") or descendant:IsA("SpecialMesh") then
			return false
		end
	end
	return true
end

local function hidePlaceholder(instance: Instance): ()
	if instance:IsA("BasePart") then
		instance.Transparency = 1
		instance.CanCollide = false
	end
	for _, descendant in ipairs(instance:GetDescendants()) do
		if descendant:IsA("BasePart") then
			descendant.Transparency = 1
			descendant.CanCollide = false
		end
	end
end

-- Clones the imported can mesh onto a placeholder pedestal and registers it to spin.
local function spawnPedestalCan(pedestal: Instance, pedestalBounds: Bounds): boolean
	local template = findCanTemplate()
	if template == nil then
		return false
	end

	local source = pristineSource(template)
	local sourceBounds = computeBounds(source)
	if sourceBounds == nil then
		return false
	end

	local clone = prepareClone(source)
	local targetHeight = math.clamp(
		math.min(pedestalBounds.size.Y * 0.9, math.min(pedestalBounds.size.X, pedestalBounds.size.Z) * 0.7),
		0.3,
		3.0
	)
	local scale = math.clamp(targetHeight / math.max(sourceBounds.size.Y, 0.01), 0.05, 25.0)
	if clone:IsA("Model") then
		clone:ScaleTo(scale)
	elseif clone:IsA("BasePart") then
		clone.Size = clone.Size * scale
	end

	local scaledBounds = computeBounds(clone)
	if scaledBounds == nil then
		clone:Destroy()
		return false
	end

	local desiredCenter = Vector3.new(
		pedestalBounds.center.X,
		pedestalBounds.max.Y + scaledBounds.size.Y * 0.5 + 0.05,
		pedestalBounds.center.Z
	)
	local delta = desiredCenter - scaledBounds.center
	local basePose: CFrame
	if clone:IsA("Model") then
		basePose = clone:GetPivot() + delta
		clone:PivotTo(basePose)
	elseif clone:IsA("BasePart") then
		basePose = clone.CFrame + delta
		clone.CFrame = basePose
	else
		clone:Destroy()
		return false
	end

	clone.Name = string.format("PedestalCan_%s", pedestal.Name)
	clone.Parent = pedestal.Parent or Workspace

	local direction = if (#displays % 2 == 0) then 1 else -1
	table.insert(displays, {
		instance = clone,
		base = basePose,
		bobAmplitude = math.clamp(scaledBounds.size.Y * 0.04, 0.03, 0.15),
		bobSpeed = rng:NextNumber(1.2, 1.7),
		rotateSpeed = direction * rng:NextNumber(0.45, 0.8),
		phase = rng:NextNumber(0, math.pi * 2),
		nameLabel = nil,
		levelLabel = nil,
		incomeLabel = nil,
		upgradeId = nil,
	})

	if template:IsDescendantOf(Workspace) then
		hideRawModel(template)
	end
	return true
end

local function registerDisplay(instance: Instance, tier: Tier): ()
	local bounds = computeBounds(instance)
	if bounds == nil then
		return
	end

	local basePose: CFrame
	if instance:IsA("Model") then
		basePose = instance:GetPivot()
	elseif instance:IsA("BasePart") then
		basePose = instance.CFrame
	else
		return
	end

	local container: Instance = instance.Parent or Workspace
	local labelPosition = Vector3.new(
		bounds.center.X,
		bounds.max.Y + math.max(2.0, bounds.size.Y * 0.25),
		bounds.center.Z
	)
	local labels = createBillboard(container, labelPosition, tier)

	local direction = if (#displays % 2 == 0) then 1 else -1
	table.insert(displays, {
		instance = instance,
		base = basePose,
		bobAmplitude = math.clamp(bounds.size.Y * 0.05, 0.08, 0.35),
		bobSpeed = rng:NextNumber(1.1, 1.8),
		rotateSpeed = direction * rng:NextNumber(0.2, 0.35),
		phase = rng:NextNumber(0, math.pi * 2),
		nameLabel = labels.nameLabel,
		levelLabel = labels.levelLabel,
		incomeLabel = labels.incomeLabel,
		upgradeId = upgradeIdForTier(tier),
	})

	-- A bare placeholder pedestal gets a spinning clone of the imported can mesh.
	if isPlaceholderDisplay(instance) then
		if spawnPedestalCan(instance, bounds) then
			hidePlaceholder(instance)
		end
	end
end

local function ensureCanDisplays(facility: Instance?): ()
	for _, entry in ipairs(discoverCanDisplays(facility)) do
		if not discoveredDisplays[entry.instance] then
			discoveredDisplays[entry.instance] = true
			registerDisplay(entry.instance, entry.tier)
		end
	end
end

local function refreshDisplayLabels(): ()
	for _, display in ipairs(displays) do
		local level = 0
		local maxLevel = 0
		local income = 0
		local upgradeId = display.upgradeId
		if upgradeId ~= nil then
			local def = Config.Upgrades[upgradeId]
			if def ~= nil then
				maxLevel = def.MaxLevel
				level = latestLevels[upgradeId] or 0
				income = level * def.IncomePerLevel * latestPrestigeMultiplier * latestResearchMultiplier
			end
		end
		if display.levelLabel ~= nil then
			display.levelLabel.Text = string.format("Lv %d / %d", level, maxLevel)
		end
		if display.incomeLabel ~= nil then
			display.incomeLabel.Text = string.format("+%s/s", NumberFormat.Abbreviate(round2(income)))
		end
	end
end

local function stepDisplays(): ()
	local now = os.clock()
	for _, display in ipairs(displays) do
		if display.instance.Parent ~= nil then
			local bob = math.sin(now * display.bobSpeed + display.phase) * display.bobAmplitude
			local angle = now * display.rotateSpeed
			local pose = display.base * CFrame.new(0, bob, 0) * CFrame.Angles(0, angle, 0)
			setPose(display.instance, pose)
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

local function update(tiers: { Tier }, payload: any): ()
	local total = totalLevels(payload.levels)

	latestLevels = {}
	latestPrestigeMultiplier = 1
	latestResearchMultiplier = 1
	if typeof(payload.levels) == "table" then
		for id, level in pairs(payload.levels) do
			if typeof(id) == "string" and typeof(level) == "number" then
				latestLevels[id] = level
			end
		end
	end
	if typeof(payload.prestigeMultiplier) == "number" then
		latestPrestigeMultiplier = payload.prestigeMultiplier
	end
	if typeof(payload.researchMultiplier) == "number" then
		latestResearchMultiplier = payload.researchMultiplier
	end

	local facility = Workspace:FindFirstChild("Facility")
	ensureCanDisplays(facility)
	refreshDisplayLabels()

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

	tiersById = {}
	for _, tier in ipairs(tiers) do
		tiersById[tier.id] = tier
	end
	upgradeIds = sortedUpgradeIds()

	RunService.Heartbeat:Connect(function()
		stepSwimmers()
		stepDisplays()
	end)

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
		update(tiers, payload)
	end)
end

return VisualDisplayClient
