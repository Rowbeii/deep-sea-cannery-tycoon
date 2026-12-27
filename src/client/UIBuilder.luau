--!strict
-- UIBuilder: procedurally builds the Deep Sea Cannery Tycoon ScreenGui.
-- All UI is created in code; no pre-made Studio GUI objects are required.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local TycoonConfig = require(Shared:WaitForChild("TycoonConfig"))
local NumberFormat = require(Shared:WaitForChild("NumberFormat"))
local Config: any = TycoonConfig

---------------------------------------------------------------------------
-- Presentation constants
---------------------------------------------------------------------------

local PALETTE = {
	Deep = Color3.fromRGB(6, 20, 34),
	Mid = Color3.fromRGB(11, 44, 68),
	Teal = Color3.fromRGB(31, 182, 201),
	TealBright = Color3.fromRGB(88, 230, 232),
	Muted = Color3.fromRGB(140, 175, 196),
	Text = Color3.fromRGB(232, 247, 255),
	Gold = Color3.fromRGB(255, 206, 84),
	Row = Color3.fromRGB(14, 52, 78),
	RowLocked = Color3.fromRGB(10, 34, 52),
	Error = Color3.fromRGB(255, 130, 130),
}

local FONT_BOLD = Font.fromEnum(Enum.Font.GothamBold)
local FONT = Font.fromEnum(Enum.Font.Gotham)

local PANEL_WIDTH = 304
local ROW_HEIGHT = 104

-- Depth is purely presentational and derived from progress.
local DEPTH_BASE = 50
local DEPTH_PER_LEVEL = 10
local DEPTH_PER_PRESTIGE = 100

-- The Prestige button unlocks at this income rate (config may override it).
local DEFAULT_PRESTIGE_INCOME = 100_000

local ERROR_TEXT: { [string]: string } = {
	NOT_LOADED = "Still loading your data…",
	INVALID_REQUEST = "Invalid upgrade request.",
	UNKNOWN_UPGRADE = "That upgrade doesn't exist.",
	MAX_LEVEL = "Already at max level.",
	INSUFFICIENT_CASH = "Not enough cash.",
	RATE_LIMITED = "Slow down a moment.",
	BUSY = "Prestige already in progress.",
	COOLDOWN = "Prestige is on cooldown.",
	SAVE_FAILED = "Save failed, try again.",
	UNKNOWN_RESEARCH = "That research doesn't exist.",
	ALREADY_OWNED = "Already researched.",
	INTERNAL_ERROR = "Server error, try again.",
}

---------------------------------------------------------------------------
-- Small helpers
---------------------------------------------------------------------------

local function new(className: string, props: { [string]: any }, children: { Instance }?): any
	local instance: any = Instance.new(className)
	for key, value in pairs(props) do
		instance[key] = value
	end
	if children ~= nil then
		for _, child in ipairs(children) do
			child.Parent = instance
		end
	end
	return instance
end

local function round2(value: number): number
	if value ~= value or value == math.huge or value == -math.huge then
		return 0
	end
	return math.floor(value * 100 + 0.5) / 100
end

local function computeCost(def: any, level: number): number
	local cost = def.BaseCost * def.CostGrowth ^ level
	if cost ~= cost or cost >= math.huge then
		return math.huge
	end
	return math.floor(cost)
end

local function prestigeIncomeRequirement(): number
	local prestige = Config.Prestige
	if typeof(prestige) == "table" and typeof(prestige.RequiredIncomePerSecond) == "number" then
		return prestige.RequiredIncomePerSecond
	end
	return DEFAULT_PRESTIGE_INCOME
end

local function synergyText(def: any): string
	local synergy = def.Synergy
	if typeof(synergy) == "table" then
		local other = synergy.With and Config.Upgrades[synergy.With]
		local bonus = synergy.BonusPerLevel
		if other ~= nil and typeof(bonus) == "number" and bonus > 0 then
			return string.format("Synergy: +%d%% income per %s level", math.floor(bonus * 100 + 0.5), tostring(other.DisplayName))
		end
		if typeof(synergy.Description) == "string" then
			return "Synergy: " .. synergy.Description
		end
	end
	return "Synergy: none"
end

local function sortedUpgradeIds(): { string }
	local ids: { string } = {}
	for id in pairs(Config.Upgrades) do
		table.insert(ids, id)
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

local function sortedResearchIds(): { string }
	local ids: { string } = {}
	if typeof(Config.Research) ~= "table" then
		return ids
	end
	for id in pairs(Config.Research) do
		table.insert(ids, id)
	end
	table.sort(ids, function(a: string, b: string): boolean
		local defA = Config.Research[a]
		local defB = Config.Research[b]
		if defA.Cost ~= defB.Cost then
			return defA.Cost < defB.Cost
		end
		return a < b
	end)
	return ids
end

local function findRemote(remotes: Instance, name: string, className: string): any
	local child = remotes:WaitForChild(name, 15)
	if child ~= nil and child:IsA(className) then
		return child
	end
	return nil
end

---------------------------------------------------------------------------
-- Shared visual pieces
---------------------------------------------------------------------------

local function stylePanel(frame: any): ()
	frame.BackgroundColor3 = PALETTE.Deep
	frame.BackgroundTransparency = 0.08
	frame.BorderSizePixel = 0

	new("UICorner", { CornerRadius = UDim.new(0, 18), Parent = frame })
	new("UIStroke", {
		Color = PALETTE.Teal,
		Thickness = 1,
		Transparency = 0.7,
		Parent = frame,
	})
	new("UIGradient", {
		Color = ColorSequence.new(PALETTE.Mid, PALETTE.Deep),
		Rotation = 90,
		Parent = frame,
	})
end

local function buildTopBar(parent: Instance): (any, any, any, any)
	local bar = new("Frame", {
		Name = "TopBar",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 12),
		Size = UDim2.new(1, -24, 0, 68),
		Parent = parent,
	})
	stylePanel(bar)

	local stats: { any } = {}
	local titles = { "CASH", "CASH / SEC", "DEPTH" }
	for index, title in ipairs(titles) do
		local column = new("Frame", {
			Name = title,
			Position = UDim2.new((index - 1) / 3, 0, 0, 0),
			Size = UDim2.new(1 / 3, 0, 1, 0),
			BackgroundTransparency = 1,
			Parent = bar,
		})
		new("UIPadding", {
			PaddingLeft = UDim.new(0, 14),
			PaddingRight = UDim.new(0, 14),
			PaddingTop = UDim.new(0, 10),
			PaddingBottom = UDim.new(0, 10),
			Parent = column,
		})
		new("TextLabel", {
			Name = "Title",
			BackgroundTransparency = 1,
			Position = UDim2.new(0, 0, 0, 0),
			Size = UDim2.new(1, 0, 0, 16),
			FontFace = FONT_BOLD,
			TextSize = 11,
			TextColor3 = PALETTE.Muted,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = title,
			Parent = column,
		})
		local value = new("TextLabel", {
			Name = "Value",
			BackgroundTransparency = 1,
			Position = UDim2.new(0, 0, 0, 20),
			Size = UDim2.new(1, 0, 0, 26),
			FontFace = FONT_BOLD,
			TextSize = 22,
			TextColor3 = PALETTE.TealBright,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Text = "0",
			Parent = column,
		})
		table.insert(stats, value)
	end

	return bar, stats[1], stats[2], stats[3]
end

local function buildTierRow(parent: Instance, id: string, def: any, order: number): any
	local frame = new("Frame", {
		Name = id,
		LayoutOrder = order,
		Size = UDim2.new(1, 0, 0, ROW_HEIGHT),
		BackgroundColor3 = PALETTE.Row,
		BorderSizePixel = 0,
		Parent = parent,
	})
	new("UICorner", { CornerRadius = UDim.new(0, 12), Parent = frame })
	new("UIStroke", {
		Color = PALETTE.Teal,
		Thickness = 1,
		Transparency = 0.85,
		Parent = frame,
	})

	local nameLabel = new("TextLabel", {
		Name = "Name",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 12, 0, 10),
		Size = UDim2.new(1, -108, 0, 20),
		FontFace = FONT_BOLD,
		TextSize = 15,
		TextColor3 = PALETTE.Text,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Text = def.DisplayName,
		Parent = frame,
	})
	local levelLabel = new("TextLabel", {
		Name = "Level",
		BackgroundTransparency = 1,
		Position = UDim2.new(1, -96, 0, 10),
		Size = UDim2.new(0, 84, 0, 20),
		FontFace = FONT_BOLD,
		TextSize = 12,
		TextColor3 = PALETTE.Muted,
		TextXAlignment = Enum.TextXAlignment.Right,
		Text = "Lv 0 / 0",
		Parent = frame,
	})
	local incomeLabel = new("TextLabel", {
		Name = "Income",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 12, 0, 34),
		Size = UDim2.new(1, -124, 0, 18),
		FontFace = FONT,
		TextSize = 13,
		TextColor3 = PALETTE.TealBright,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "+0/s",
		Parent = frame,
	})
	local costLabel = new("TextLabel", {
		Name = "Cost",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 12, 0, 54),
		Size = UDim2.new(1, -124, 0, 18),
		FontFace = FONT,
		TextSize = 13,
		TextColor3 = PALETTE.Gold,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "Next: 0",
		Parent = frame,
	})
	local synergyLabel = new("TextLabel", {
		Name = "Synergy",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 12, 0, 76),
		Size = UDim2.new(1, -124, 0, 16),
		FontFace = FONT,
		TextSize = 11,
		TextColor3 = PALETTE.Muted,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Text = synergyText(def),
		Parent = frame,
	})

	local button = new("TextButton", {
		Name = "Buy",
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -12, 0.5, 0),
		Size = UDim2.new(0, 84, 0, 38),
		BackgroundColor3 = PALETTE.RowLocked,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		FontFace = FONT_BOLD,
		TextSize = 14,
		TextColor3 = PALETTE.Muted,
		Text = "Buy",
		Parent = frame,
	})
	new("UICorner", { CornerRadius = UDim.new(0, 10), Parent = button })
	new("UIStroke", {
		Color = PALETTE.Teal,
		Thickness = 1,
		Transparency = 0.8,
		Parent = button,
	})

	return {
		id = id,
		frame = frame,
		nameLabel = nameLabel,
		levelLabel = levelLabel,
		incomeLabel = incomeLabel,
		costLabel = costLabel,
		synergyLabel = synergyLabel,
		button = button,
	}
end

local function buildResearchRow(parent: Instance, id: string, def: any, order: number): any
	local frame = new("Frame", {
		Name = id,
		LayoutOrder = order,
		Size = UDim2.new(1, 0, 0, 96),
		BackgroundColor3 = PALETTE.RowLocked,
		BorderSizePixel = 0,
		Parent = parent,
	})
	new("UICorner", { CornerRadius = UDim.new(0, 12), Parent = frame })
	new("UIStroke", {
		Color = PALETTE.Gold,
		Thickness = 1,
		Transparency = 0.85,
		Parent = frame,
	})

	local nameLabel = new("TextLabel", {
		Name = "Name",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 12, 0, 10),
		Size = UDim2.new(1, -100, 0, 20),
		FontFace = FONT_BOLD,
		TextSize = 15,
		TextColor3 = PALETTE.Text,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Text = def.DisplayName,
		Parent = frame,
	})
	local multLabel = new("TextLabel", {
		Name = "Multiplier",
		BackgroundTransparency = 1,
		Position = UDim2.new(1, -88, 0, 10),
		Size = UDim2.new(0, 76, 0, 20),
		FontFace = FONT_BOLD,
		TextSize = 14,
		TextColor3 = PALETTE.Gold,
		TextXAlignment = Enum.TextXAlignment.Right,
		Text = string.format("×%s", tostring(def.Multiplier)),
		Parent = frame,
	})
	local descLabel = new("TextLabel", {
		Name = "Description",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 12, 0, 32),
		Size = UDim2.new(1, -24, 0, 16),
		FontFace = FONT,
		TextSize = 11,
		TextColor3 = PALETTE.Muted,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Text = if typeof(def.Description) == "string" then def.Description else "Permanent global income bonus.",
		Parent = frame,
	})
	local costLabel = new("TextLabel", {
		Name = "Cost",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 12, 0, 56),
		Size = UDim2.new(1, -124, 0, 18),
		FontFace = FONT,
		TextSize = 13,
		TextColor3 = PALETTE.Gold,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "Cost: 0",
		Parent = frame,
	})

	local button = new("TextButton", {
		Name = "Buy",
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -12, 0.5, 0),
		Size = UDim2.new(0, 84, 0, 38),
		BackgroundColor3 = PALETTE.RowLocked,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		FontFace = FONT_BOLD,
		TextSize = 13,
		TextColor3 = PALETTE.Muted,
		Text = "Research",
		Parent = frame,
	})
	new("UICorner", { CornerRadius = UDim.new(0, 10), Parent = button })
	new("UIStroke", {
		Color = PALETTE.Gold,
		Thickness = 1,
		Transparency = 0.8,
		Parent = button,
	})

	return {
		id = id,
		frame = frame,
		nameLabel = nameLabel,
		multLabel = multLabel,
		descLabel = descLabel,
		costLabel = costLabel,
		button = button,
	}
end

---------------------------------------------------------------------------
-- Builder
---------------------------------------------------------------------------

local UIBuilder = {}

function UIBuilder.Build(player: Player?): ScreenGui
	local localPlayer = player or Players.LocalPlayer
	if localPlayer == nil then
		error("UIBuilder.Build requires a player", 2)
	end

	local playerGui = localPlayer:WaitForChild("PlayerGui") :: PlayerGui

	local existing = playerGui:FindFirstChild("TycoonUI")
	if existing ~= nil then
		existing:Destroy()
	end

	local gui = new("ScreenGui", {
		Name = "TycoonUI",
		ResetOnSpawn = false,
		DisplayOrder = 5,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = playerGui,
	}) :: ScreenGui

	-- State mirrored from the server (revision-guarded) ----------------------------------

	local state = {
		revision = -1,
		cash = 0,
		incomePerSecond = 0,
		prestigeCount = 0,
		prestigeMultiplier = 1,
		researchMultiplier = 1,
		levels = {} :: { [string]: number },
		research = {} :: { [string]: boolean },
	}
	for id in pairs(Config.Upgrades) do
		state.levels[id] = 0
	end
	if typeof(Config.Research) == "table" then
		for id in pairs(Config.Research) do
			state.research[id] = false
		end
	end

	local rows: { [string]: any } = {}
	local pendingBuy: { [string]: boolean } = {}
	local researchRows: { [string]: any } = {}
	local pendingResearch: { [string]: boolean } = {}
	local prestigePending = false

	-- Remotes (created by TycoonServer at runtime) --------------------------------------

	local remotes = ReplicatedStorage:WaitForChild("Remotes", 20)
	local buyRemote: any = nil
	local researchRemote: any = nil
	local prestigeRemote: any = nil
	local getStateRemote: any = nil
	local syncEvent: any = nil
	local debugAddCashRemote: any = nil
	if remotes ~= nil then
		buyRemote = findRemote(remotes, "BuyUpgrade", "RemoteFunction")
		researchRemote = findRemote(remotes, "BuyResearch", "RemoteFunction")
		prestigeRemote = findRemote(remotes, "PrestigeReset", "RemoteFunction")
		getStateRemote = findRemote(remotes, "GetState", "RemoteFunction")
		syncEvent = findRemote(remotes, "SyncState", "RemoteEvent")
		if RunService:IsStudio() then
			debugAddCashRemote = findRemote(remotes, "DebugAddCash", "RemoteEvent")
		end
	end

	-- Top bar ---------------------------------------------------------------------------

	local _, cashLabel, incomeLabel, depthLabel = buildTopBar(gui)

	-- Toast -----------------------------------------------------------------------------

	local toast = new("TextLabel", {
		Name = "Toast",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -18),
		Size = UDim2.new(0, 320, 0, 34),
		BackgroundColor3 = PALETTE.Deep,
		BackgroundTransparency = 0.15,
		BorderSizePixel = 0,
		FontFace = FONT_BOLD,
		TextSize = 13,
		TextColor3 = PALETTE.Text,
		Visible = false,
		ZIndex = 20,
		Parent = gui,
	})
	new("UICorner", { CornerRadius = UDim.new(0, 10), Parent = toast })
	new("UIStroke", {
		Color = PALETTE.Teal,
		Thickness = 1,
		Transparency = 0.5,
		Parent = toast,
	})
	local toastToken = 0

	local function showToast(message: string, isError: boolean?): ()
		toastToken += 1
		local token = toastToken
		toast.Text = message
		toast.TextColor3 = if isError then PALETTE.Error else PALETTE.Text
		toast.Visible = true
		task.delay(2, function()
			if toastToken == token then
				toast.Visible = false
			end
		end)
	end

	-- Sound effects & floating cash pop-ups ---------------------------------------------

	-- Built-in sounds; swap the ids for uploaded assets if you add your own audio.
	local SOUND_DEFS = {
		Click = { id = "rbxasset://sounds/electronicpingshort.wav", volume = 0.16, speed = 2.1 },
		Purchase = { id = "rbxasset://sounds/electronicpingshort.wav", volume = 0.28, speed = 1.25 },
		Prestige = { id = "rbxasset://sounds/unsheath.wav", volume = 0.4, speed = 0.85 },
	}
	local sounds: { [string]: Sound } = {}
	for soundName, def in pairs(SOUND_DEFS) do
		local sound = new("Sound", {
			Name = soundName,
			SoundId = def.id,
			Volume = def.volume,
			PlaybackSpeed = def.speed,
			Parent = gui,
		})
		sounds[soundName] = sound
	end

	local function playSound(soundName: string): ()
		local sound = sounds[soundName]
		if sound ~= nil then
			sound.TimePosition = 0
			sound:Play()
		end
	end

	local hasState = false
	local lastPopupAt = 0

	local function spawnCashPopup(delta: number): ()
		if delta <= 0 then
			return
		end
		local now = os.clock()
		if now - lastPopupAt < 0.1 then
			return
		end
		lastPopupAt = now

		local anchorPos = cashLabel.AbsolutePosition
		local anchorSize = cashLabel.AbsoluteSize
		local startPos = UDim2.fromOffset(anchorPos.X + anchorSize.X * 0.5, anchorPos.Y + anchorSize.Y + 10)
		local popup = new("TextLabel", {
			Name = "CashPopup",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = startPos,
			Size = UDim2.new(0, 180, 0, 24),
			BackgroundTransparency = 1,
			FontFace = FONT_BOLD,
			TextSize = 16,
			TextColor3 = Color3.fromRGB(120, 255, 160),
			TextStrokeColor3 = PALETTE.Deep,
			TextStrokeTransparency = 0.55,
			Text = "+$" .. NumberFormat.Abbreviate(delta),
			ZIndex = 15,
			Parent = gui,
		})
		local tween = TweenService:Create(
			popup,
			TweenInfo.new(0.9, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{
				Position = startPos + UDim2.fromOffset(0, -44),
				TextTransparency = 1,
				TextStrokeTransparency = 1,
			}
		)
		tween.Completed:Connect(function()
			popup:Destroy()
		end)
		tween:Play()
	end

	-- Welcome Back popup (offline earnings) ---------------------------------------------

	local function showWelcomeBack(earned: number): ()
		local existingWelcome = gui:FindFirstChild("WelcomeBack")
		if existingWelcome ~= nil then
			existingWelcome:Destroy()
		end

		local card = new("Frame", {
			Name = "WelcomeBack",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.new(0.5, 0, 0.42, 0),
			Size = UDim2.new(0, 310, 0, 156),
			BackgroundColor3 = PALETTE.Deep,
			BackgroundTransparency = 0.05,
			BorderSizePixel = 0,
			ZIndex = 30,
			Parent = gui,
		})
		new("UICorner", { CornerRadius = UDim.new(0, 16), Parent = card })
		new("UIStroke", {
			Color = PALETTE.Gold,
			Thickness = 1.5,
			Transparency = 0.3,
			Parent = card,
		})
		new("TextLabel", {
			Name = "Title",
			BackgroundTransparency = 1,
			Position = UDim2.new(0, 16, 0, 14),
			Size = UDim2.new(1, -32, 0, 22),
			FontFace = FONT_BOLD,
			TextSize = 17,
			TextColor3 = PALETTE.Gold,
			TextXAlignment = Enum.TextXAlignment.Center,
			Text = "WELCOME BACK",
			Parent = card,
		})
		new("TextLabel", {
			Name = "Amount",
			BackgroundTransparency = 1,
			Position = UDim2.new(0, 16, 0, 40),
			Size = UDim2.new(1, -32, 0, 30),
			FontFace = FONT_BOLD,
			TextSize = 24,
			TextColor3 = PALETTE.TealBright,
			TextXAlignment = Enum.TextXAlignment.Center,
			Text = "+$" .. NumberFormat.Abbreviate(earned),
			Parent = card,
		})
		new("TextLabel", {
			Name = "Subtitle",
			BackgroundTransparency = 1,
			Position = UDim2.new(0, 16, 0, 72),
			Size = UDim2.new(1, -32, 0, 30),
			FontFace = FONT,
			TextSize = 12,
			TextColor3 = PALETTE.Muted,
			TextWrapped = true,
			TextXAlignment = Enum.TextXAlignment.Center,
			Text = "Your crew kept the cannery running while you were away.",
			Parent = card,
		})
		local collectButton = new("TextButton", {
			Name = "Collect",
			Position = UDim2.new(0, 16, 1, -48),
			Size = UDim2.new(1, -32, 0, 34),
			BackgroundColor3 = PALETTE.Gold,
			BorderSizePixel = 0,
			AutoButtonColor = true,
			FontFace = FONT_BOLD,
			TextSize = 14,
			TextColor3 = PALETTE.Deep,
			Text = "COLLECT",
			Parent = card,
		})
		new("UICorner", { CornerRadius = UDim.new(0, 10), Parent = collectButton })
		collectButton.Activated:Connect(function()
			playSound("Purchase")
			card:Destroy()
		end)

		task.delay(12, function()
			if card.Parent ~= nil then
				card:Destroy()
			end
		end)
	end

	-- Side panel ------------------------------------------------------------------------

	local panel = new("Frame", {
		Name = "UpgradePanel",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -12, 0, 88),
		Size = UDim2.new(0, PANEL_WIDTH, 1, -100),
		Parent = gui,
	})
	stylePanel(panel)

	new("TextLabel", {
		Name = "Header",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 16, 0, 10),
		Size = UDim2.new(1, -32, 0, 18),
		FontFace = FONT_BOLD,
		TextSize = 14,
		TextColor3 = PALETTE.Text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "CANNERY OPERATIONS",
		Parent = panel,
	})

	local tabBar = new("Frame", {
		Name = "Tabs",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 12, 0, 34),
		Size = UDim2.new(1, -24, 0, 26),
		Parent = panel,
	})

	local function makeTab(tabName: string, labelText: string, position: UDim2): any
		local tab = new("TextButton", {
			Name = tabName,
			Position = position,
			Size = UDim2.new(0.5, -4, 1, 0),
			BackgroundColor3 = PALETTE.RowLocked,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			FontFace = FONT_BOLD,
			TextSize = 12,
			TextColor3 = PALETTE.Muted,
			Text = labelText,
			Parent = tabBar,
		})
		new("UICorner", { CornerRadius = UDim.new(0, 8), Parent = tab })
		return tab
	end

	local tiersTab = makeTab("TiersTab", "UPGRADES", UDim2.new(0, 0, 0, 0))
	local researchTab = makeTab("ResearchTab", "RESEARCH", UDim2.new(0.5, 4, 0, 0))

	local function makeScroller(scrollerName: string): any
		local list = new("ScrollingFrame", {
			Name = scrollerName,
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			Position = UDim2.new(0, 8, 0, 68),
			Size = UDim2.new(1, -16, 1, -68 - 68),
			CanvasSize = UDim2.new(0, 0, 0, 0),
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			ScrollBarThickness = 3,
			ScrollBarImageColor3 = PALETTE.Teal,
			ScrollBarImageTransparency = 0.3,
			Parent = panel,
		})
		new("UIListLayout", {
			Padding = UDim.new(0, 8),
			SortOrder = Enum.SortOrder.LayoutOrder,
			Parent = list,
		})
		new("UIPadding", {
			PaddingLeft = UDim.new(0, 4),
			PaddingRight = UDim.new(0, 4),
			PaddingBottom = UDim.new(0, 8),
			Parent = list,
		})
		return list
	end

	local scroller = makeScroller("Tiers")
	local researchScroller = makeScroller("Research")
	researchScroller.Visible = false

	local function setActiveTab(tab: string): ()
		scroller.Visible = tab == "tiers"
		researchScroller.Visible = tab == "research"
		tiersTab.BackgroundColor3 = if tab == "tiers" then PALETTE.Teal else PALETTE.RowLocked
		tiersTab.TextColor3 = if tab == "tiers" then PALETTE.Deep else PALETTE.Muted
		researchTab.BackgroundColor3 = if tab == "research" then PALETTE.Teal else PALETTE.RowLocked
		researchTab.TextColor3 = if tab == "research" then PALETTE.Deep else PALETTE.Muted
	end

	tiersTab.Activated:Connect(function()
		playSound("Click")
		setActiveTab("tiers")
	end)
	researchTab.Activated:Connect(function()
		playSound("Click")
		setActiveTab("research")
	end)
	setActiveTab("tiers")

	-- Prestige button -------------------------------------------------------------------

	local footer = new("Frame", {
		Name = "Footer",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 0, 1, -60),
		Size = UDim2.new(1, 0, 0, 60),
		Parent = panel,
	})
	new("UIPadding", {
		PaddingLeft = UDim.new(0, 12),
		PaddingRight = UDim.new(0, 12),
		PaddingTop = UDim.new(0, 8),
		PaddingBottom = UDim.new(0, 8),
		Parent = footer,
	})
	local prestigeButton = new("TextButton", {
		Name = "Prestige",
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundColor3 = PALETTE.RowLocked,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		FontFace = FONT_BOLD,
		TextSize = 14,
		TextColor3 = PALETTE.Muted,
		Text = "PRESTIGE",
		Parent = footer,
	})
	new("UICorner", { CornerRadius = UDim.new(0, 12), Parent = prestigeButton })
	new("UIStroke", {
		Color = PALETTE.Gold,
		Thickness = 1,
		Transparency = 0.85,
		Parent = prestigeButton,
	})

	-- Refresh logic ---------------------------------------------------------------------

	local refreshTopBar: () -> ()
	local refreshRow: (string) -> ()
	local refreshResearchRow: (string) -> ()
	local refreshPrestigeButton: () -> ()
	local refreshAll: () -> ()

	refreshTopBar = function()
		cashLabel.Text = NumberFormat.Abbreviate(state.cash)
		incomeLabel.Text = NumberFormat.Abbreviate(round2(state.incomePerSecond)) .. "/s"

		local totalLevels = 0
		for _, level in pairs(state.levels) do
			totalLevels += level
		end
		local depth = DEPTH_BASE + totalLevels * DEPTH_PER_LEVEL + state.prestigeCount * DEPTH_PER_PRESTIGE
		depthLabel.Text = NumberFormat.Abbreviate(depth) .. " m"
	end

	refreshRow = function(id: string)
		local row = rows[id]
		local def = Config.Upgrades[id]
		if row == nil or def == nil then
			return
		end

		local level = state.levels[id] or 0
		local maxed = level >= def.MaxLevel
		local cost = computeCost(def, level)
		local income = level * def.IncomePerLevel * state.prestigeMultiplier

		row.levelLabel.Text = string.format("Lv %d / %d", level, def.MaxLevel)
		row.incomeLabel.Text = string.format("+%s/s", NumberFormat.Abbreviate(round2(income)))
		row.costLabel.Text = if maxed then "Fully upgraded" else "Next: " .. NumberFormat.Abbreviate(cost)

		local pending = pendingBuy[id] == true
		local affordable = not maxed and not pending and buyRemote ~= nil and state.cash >= cost

		row.button.Text = if pending then "…" else "Buy"
		row.button.Active = affordable
		row.button.AutoButtonColor = affordable
		row.button.BackgroundColor3 = if affordable then PALETTE.Teal else PALETTE.RowLocked
		row.button.TextColor3 = if affordable then PALETTE.Deep else PALETTE.Muted
		row.frame.BackgroundColor3 = if affordable then PALETTE.Row else PALETTE.RowLocked
		row.costLabel.TextColor3 = if (not maxed and state.cash >= cost) then PALETTE.Gold else PALETTE.Muted
	end

	refreshResearchRow = function(id: string)
		local row = researchRows[id]
		local def = Config.Research[id]
		if row == nil or def == nil then
			return
		end

		local owned = state.research[id] == true
		local pending = pendingResearch[id] == true
		local cost = math.floor(def.Cost)
		local affordable = not owned and not pending and researchRemote ~= nil and state.cash >= cost

		row.costLabel.Text = if owned then "Permanent bonus active" else "Cost: " .. NumberFormat.Abbreviate(cost)
		row.costLabel.TextColor3 = if owned
			then PALETTE.TealBright
			elseif state.cash >= cost then PALETTE.Gold
			else PALETTE.Muted

		if pending then
			row.button.Text = "…"
		elseif owned then
			row.button.Text = "OWNED"
		else
			row.button.Text = "Research"
		end
		row.button.Active = affordable
		row.button.AutoButtonColor = affordable
		row.button.BackgroundColor3 = if affordable then PALETTE.Teal else PALETTE.RowLocked
		row.button.TextColor3 = if affordable
			then PALETTE.Deep
			elseif owned then PALETTE.TealBright
			else PALETTE.Muted
		row.frame.BackgroundColor3 = if affordable then PALETTE.Row else PALETTE.RowLocked
	end

	refreshPrestigeButton = function()
		local required = prestigeIncomeRequirement()
		local unlocked = state.incomePerSecond >= required

		prestigeButton.Text = if unlocked
			then string.format("PRESTIGE  ×%.2f INCOME", state.prestigeMultiplier)
			else string.format("PRESTIGE · REACH %s/s", NumberFormat.Abbreviate(required))

		local clickable = unlocked and not prestigePending and prestigeRemote ~= nil
		prestigeButton.Active = clickable
		prestigeButton.AutoButtonColor = clickable
		prestigeButton.BackgroundColor3 = if unlocked then PALETTE.Gold else PALETTE.RowLocked
		prestigeButton.TextColor3 = if unlocked then PALETTE.Deep else PALETTE.Muted
		if prestigePending then
			prestigeButton.Text = "RESETTING…"
		end
	end

	refreshAll = function()
		refreshTopBar()
		for id in pairs(rows) do
			refreshRow(id)
		end
		for id in pairs(researchRows) do
			refreshResearchRow(id)
		end
		refreshPrestigeButton()
	end

	-- State ingestion -------------------------------------------------------------------

	local function applyState(payload: any): ()
		if typeof(payload) ~= "table" then
			return
		end
		local revision = payload.revision
		if typeof(revision) ~= "number" or revision <= state.revision then
			return
		end
		state.revision = revision

		local previousCash = state.cash
		if typeof(payload.cash) == "number" then
			state.cash = payload.cash
		end
		if typeof(payload.incomePerSecond) == "number" then
			state.incomePerSecond = payload.incomePerSecond
		end
		if typeof(payload.prestigeCount) == "number" then
			state.prestigeCount = payload.prestigeCount
		end
		if typeof(payload.prestigeMultiplier) == "number" then
			state.prestigeMultiplier = payload.prestigeMultiplier
		end
		if typeof(payload.levels) == "table" then
			for id in pairs(Config.Upgrades) do
				local level = payload.levels[id]
				state.levels[id] = if typeof(level) == "number" then level else 0
			end
		end
		if typeof(payload.researchMultiplier) == "number" then
			state.researchMultiplier = payload.researchMultiplier
		end
		if typeof(payload.research) == "table" then
			for id in pairs(Config.Research) do
				state.research[id] = payload.research[id] == true
			end
		end

		if hasState and state.cash > previousCash then
			spawnCashPopup(state.cash - previousCash)
		end
		hasState = true
		if typeof(payload.offlineEarnings) == "number" and payload.offlineEarnings > 0 then
			showWelcomeBack(payload.offlineEarnings)
		end
		refreshAll()
	end

	local function applyMutationResult(result: any): ()
		if typeof(result.revision) == "number" and result.revision > state.revision then
			state.revision = result.revision
		end
		if typeof(result.cash) == "number" then
			state.cash = result.cash
		end
		if typeof(result.incomePerSecond) == "number" then
			state.incomePerSecond = result.incomePerSecond
		end
		if typeof(result.prestigeCount) == "number" then
			state.prestigeCount = result.prestigeCount
		end
		if typeof(result.prestigeMultiplier) == "number" then
			state.prestigeMultiplier = result.prestigeMultiplier
		end
		if typeof(result.levels) == "table" then
			for id in pairs(Config.Upgrades) do
				local level = result.levels[id]
				if typeof(level) == "number" then
					state.levels[id] = level
				end
			end
		end
		if typeof(result.researchMultiplier) == "number" then
			state.researchMultiplier = result.researchMultiplier
		end
		if typeof(result.research) == "table" then
			for id in pairs(Config.Research) do
				state.research[id] = result.research[id] == true
			end
		end
		refreshAll()
	end

	-- Request handlers ------------------------------------------------------------------

	local requestBuy: (string) -> ()
	local requestBuyResearch: (string) -> ()
	local requestPrestige: () -> ()

	requestBuy = function(id: string)
		if pendingBuy[id] == true then
			return
		end
		if buyRemote == nil then
			showToast("Connecting to server…", true)
			return
		end

		pendingBuy[id] = true
		playSound("Click")
		refreshRow(id)

		task.spawn(function()
			local ok, result = pcall(function()
				return buyRemote:InvokeServer(id)
			end)
			pendingBuy[id] = nil

			if not ok or typeof(result) ~= "table" then
				showToast("Purchase failed, try again.", true)
				refreshAll()
				return
			end

			if result.ok then
				playSound("Purchase")
				applyMutationResult(result)
			else
				local code = typeof(result.code) == "string" and result.code or "INTERNAL_ERROR"
				showToast(ERROR_TEXT[code] or "Purchase failed.", true)
				refreshAll()
			end
		end)
	end

	requestBuyResearch = function(id: string)
		if pendingResearch[id] == true then
			return
		end
		if researchRemote == nil then
			showToast("Connecting to server…", true)
			return
		end

		pendingResearch[id] = true
		playSound("Click")
		refreshResearchRow(id)

		task.spawn(function()
			local ok, result = pcall(function()
				return researchRemote:InvokeServer(id)
			end)
			pendingResearch[id] = nil

			if not ok or typeof(result) ~= "table" then
				showToast("Research failed, try again.", true)
				refreshAll()
				return
			end

			if result.ok then
				playSound("Prestige")
				applyMutationResult(result)
				showToast("Research complete!", false)
			else
				local code = typeof(result.code) == "string" and result.code or "INTERNAL_ERROR"
				showToast(ERROR_TEXT[code] or "Research failed.", true)
				refreshAll()
			end
		end)
	end

	requestPrestige = function()
		if prestigePending then
			return
		end
		if prestigeRemote == nil then
			showToast("Connecting to server…", true)
			return
		end

		prestigePending = true
		playSound("Click")
		refreshPrestigeButton()

		task.spawn(function()
			local ok, result = pcall(function()
				return prestigeRemote:InvokeServer()
			end)
			prestigePending = false

			if not ok or typeof(result) ~= "table" then
				showToast("Prestige failed, try again.", true)
				refreshAll()
				return
			end

			if result.ok then
				playSound("Prestige")
				applyMutationResult(result)
				showToast("Prestige complete!", false)
			else
				local code = typeof(result.code) == "string" and result.code or "INTERNAL_ERROR"
				showToast(ERROR_TEXT[code] or "Prestige failed.", true)
				refreshAll()
			end
		end)
	end

	-- Rows ------------------------------------------------------------------------------

	local order = 0
	for _, id in ipairs(sortedUpgradeIds()) do
		order += 1
		local def = Config.Upgrades[id]
		local row = buildTierRow(scroller, id, def, order)
		rows[id] = row
		row.button.Activated:Connect(function()
			requestBuy(id)
		end)
	end

	local researchOrder = 0
	for _, id in ipairs(sortedResearchIds()) do
		researchOrder += 1
		local def = Config.Research[id]
		local row = buildResearchRow(researchScroller, id, def, researchOrder)
		researchRows[id] = row
		row.button.Activated:Connect(function()
			requestBuyResearch(id)
		end)
	end

	prestigeButton.Activated:Connect(function()
		if prestigeButton.Active then
			requestPrestige()
		end
	end)

	-- Studio-only cash test button -------------------------------------------------------

	if RunService:IsStudio() and debugAddCashRemote ~= nil then
		local debugPending = false
		local debugButton = new("TextButton", {
			Name = "DebugAddCash",
			AnchorPoint = Vector2.new(0, 1),
			Position = UDim2.new(0, 12, 1, -12),
			Size = UDim2.new(0, 172, 0, 36),
			BackgroundColor3 = PALETTE.Deep,
			BackgroundTransparency = 0.1,
			BorderSizePixel = 0,
			AutoButtonColor = true,
			FontFace = FONT_BOLD,
			TextSize = 13,
			TextColor3 = PALETTE.Gold,
			Text = "+$10K (Studio Test)",
			Parent = gui,
		})
		new("UICorner", { CornerRadius = UDim.new(0, 10), Parent = debugButton })
		new("UIStroke", {
			Color = PALETTE.Gold,
			Thickness = 1,
			Transparency = 0.5,
			Parent = debugButton,
		})
		debugButton.Activated:Connect(function()
			if debugPending then
				return
			end
			debugPending = true
			local ok = pcall(function()
				debugAddCashRemote:FireServer()
			end)
			if not ok then
				showToast("Studio cash button failed.", true)
			end
			task.delay(0.25, function()
				debugPending = false
			end)
		end)
	end

	-- Remote wiring ---------------------------------------------------------------------

	if syncEvent ~= nil then
		syncEvent.OnClientEvent:Connect(function(payload: any)
			applyState(payload)
		end)
	end

	if getStateRemote ~= nil then
		task.spawn(function()
			local ok, result = pcall(function()
				return getStateRemote:InvokeServer()
			end)
			if ok and typeof(result) == "table" and result.ok == true then
				applyState(result.state)
			end
		end)
	end

	refreshAll()
	return gui
end

return UIBuilder
