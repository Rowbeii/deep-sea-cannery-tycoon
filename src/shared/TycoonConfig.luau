--!strict
-- TycoonConfig: shared tuning values for Deep Sea Cannery Tycoon.

local TycoonConfig = {
	-- Fish that can be caught and their base sale value.
	Fish = {
		Sardine = { Value = 5, Weight = 40 },
		Tuna = { Value = 25, Weight = 20 },
		Swordfish = { Value = 60, Weight = 8 },
		DeepSeaEel = { Value = 150, Weight = 2 },
	},

	-- Cannery upgrade tiers. Cost is in cash, Rate is fish processed per second.
	CanneryTiers = {
		{ Name = "Rowboat Cannery", Cost = 0, Rate = 1 },
		{ Name = "Dockside Plant", Cost = 500, Rate = 3 },
		{ Name = "Offshore Factory", Cost = 5000, Rate = 10 },
		{ Name = "Abyssal Cannery", Cost = 50000, Rate = 30 },
	},

	-- Upgrades purchasable with cash. Cost of level n = floor(BaseCost * CostGrowth ^ n).
	Upgrades = {
		Cannery = {
			DisplayName = "Cannery",
			BaseCost = 100,
			CostGrowth = 1.15,
			MaxLevel = 50,
			IncomePerLevel = 1,
		},
		Fleet = {
			DisplayName = "Fishing Fleet",
			BaseCost = 500,
			CostGrowth = 1.2,
			MaxLevel = 50,
			IncomePerLevel = 4,
		},
		Processing = {
			DisplayName = "Canning Line",
			BaseCost = 2500,
			CostGrowth = 1.25,
			MaxLevel = 50,
			IncomePerLevel = 15,
		},
	},

	-- One-time research upgrades. Each permanently multiplies ALL upgrade income;
	-- multipliers compound (x1.5 then x2 = x3 total).
	Research = {
		PressurizedHulls = {
			DisplayName = "Pressurized Hulls",
			Description = "Deeper tanks keep the catch fresher, longer.",
			Cost = 25_000,
			Multiplier = 1.5,
		},
		SonarFishFinders = {
			DisplayName = "Sonar Fish Finders",
			Description = "Never miss a shoal again.",
			Cost = 250_000,
			Multiplier = 1.5,
		},
		AutomatedTinning = {
			DisplayName = "Automated Tinning",
			Description = "Robotic canning lines run around the clock.",
			Cost = 2_500_000,
			Multiplier = 2,
		},
		DeepSeaBranding = {
			DisplayName = "Deep-Sea Branding",
			Description = "Premium labels double every can's value.",
			Cost = 25_000_000,
			Multiplier = 2,
		},
	},

	-- Offline earnings: up to 2 hours of passive income at 50% efficiency while away.
	OfflineEarnings = {
		MaxHours = 2,
		Efficiency = 0.5,
	},

	-- Prestige tuning.
	Prestige = {
		CashRequirement = 1_000_000,
		MultiplierPerPrestige = 0.25,
		ResetLevels = true,
		CooldownSeconds = 5,
	},

	-- New players start with enough cash to buy the cheapest upgrade immediately.
	StartingCash = 100,

	-- Cash is capped to stay inside the float-safe integer range.
	CashCap = 1e15,

	-- Timing
	FishSpawnInterval = 2,
	ProcessingCycle = 1,
	AutoSaveInterval = 60,
}

return TycoonConfig
