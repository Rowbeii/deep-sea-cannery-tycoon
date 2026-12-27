--!strict
-- TycoonServer: authoritative server-side tycoon state for Deep Sea Cannery Tycoon.
-- Implements the contract documented in docs/TycoonServerSpec.md.

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local TycoonConfig = require(ReplicatedStorage.Shared.TycoonConfig)
local Config: any = TycoonConfig

-- Versioned store name: bumping the suffix resets every profile to StartingCash.
local STORE_NAME = "CanneryTycoon_v2"
local DATA_VERSION = 1
local MAX_PRESTIGE_COUNT = 10000
local LOAD_BACKOFF = { 1, 3 }
local SAVE_BACKOFF = { 0.5, 1.5, 3 }
local CLOSE_TIMEOUT = 25
local DEBUG_ADD_CASH = 10_000

type Levels = { [string]: number }

type UpgradeDef = {
	DisplayName: string,
	BaseCost: number,
	CostGrowth: number,
	MaxLevel: number,
	IncomePerLevel: number,
}

type ResearchMap = { [string]: boolean }

type PlayerDocument = {
	Version: number,
	Cash: number,
	Levels: Levels,
	PrestigeCount: number,
	Research: ResearchMap,
	LastLogoutTimestamp: number,
}

type Bucket = {
	tokens: number,
	last: number,
}

type Session = {
	UserId: number,
	Cash: number,
	Levels: Levels,
	PrestigeCount: number,
	PrestigeMultiplier: number,
	Research: ResearchMap,
	ResearchMultiplier: number,
	PendingOfflineEarnings: number,
	IncomeRemainder: number,
	IncomePerSecond: number,
	Dirty: boolean,
	Loaded: boolean,
	PrestigeInFlight: boolean,
	Saving: boolean,
	LastPrestigeAt: number,
	Revision: number,
	Buckets: { [string]: Bucket },
	LeaderstatsCash: IntValue?,
}

type Snapshot = {
	Cash: number,
	Levels: Levels,
	PrestigeCount: number,
	PrestigeMultiplier: number,
	IncomeRemainder: number,
	IncomePerSecond: number,
	Revision: number,
}

local store = DataStoreService:GetDataStore(STORE_NAME)

local TycoonServer = {}

local sessions: { [Player]: Session } = {}
local syncStateEvent: RemoteEvent? = nil
local started = false
local activeSaves = 0

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function asFiniteNumber(value: any): number?
	if typeof(value) ~= "number" then
		return nil
	end
	if value ~= value or value == math.huge or value == -math.huge then
		return nil
	end
	return value
end

local function CopyLevels(levels: Levels): Levels
	local copy: Levels = {}
	for id, level in pairs(levels) do
		copy[id] = level
	end
	return copy
end

local function Round2(value: number): number
	if value ~= value or value == math.huge or value == -math.huge then
		return 0
	end
	return math.floor(value * 100 + 0.5) / 100
end

local function DefaultLevels(): Levels
	local levels: Levels = {}
	for id in pairs(Config.Upgrades) do
		levels[id] = 0
	end
	return levels
end

local function CopyResearch(research: ResearchMap): ResearchMap
	local copy: ResearchMap = {}
	for id, owned in pairs(research) do
		if owned == true then
			copy[id] = true
		end
	end
	return copy
end

local function ComputeResearchMultiplier(research: ResearchMap): number
	local multiplier = 1
	for id, def in pairs(Config.Research) do
		if research[id] == true then
			multiplier *= def.Multiplier
		end
	end
	return multiplier
end

local function ComputePrestigeMultiplier(prestigeCount: number): number
	return 1 + prestigeCount * Config.Prestige.MultiplierPerPrestige
end

local function ComputeCost(def: UpgradeDef, level: number): number
	local cost = def.BaseCost * def.CostGrowth ^ level
	if cost ~= cost or cost >= math.huge then
		return math.huge
	end
	return math.floor(cost)
end

local function ComputeIncomePerSecond(session: Session): number
	local total = 0
	for id, def in pairs(Config.Upgrades) do
		local level = session.Levels[id] or 0
		if level > 0 then
			total += level * def.IncomePerLevel
		end
	end
	return total * session.PrestigeMultiplier * session.ResearchMultiplier
end

-- Passive income earned while the player was away, from their stored document.
local function ComputeOfflineIncome(document: PlayerDocument): number
	local offline = Config.OfflineEarnings
	local lastLogout = document.LastLogoutTimestamp
	if typeof(lastLogout) ~= "number" or lastLogout <= 0 then
		return 0
	end

	local maxSeconds = math.max(0, offline.MaxHours * 3600)
	local elapsed = math.clamp(os.time() - lastLogout, 0, maxSeconds)
	if elapsed <= 0 then
		return 0
	end

	local base = 0
	for id, def in pairs(Config.Upgrades) do
		local level = document.Levels[id] or 0
		if level > 0 then
			base += level * def.IncomePerLevel
		end
	end
	if base <= 0 then
		return 0
	end

	local perSecond = base * ComputePrestigeMultiplier(document.PrestigeCount) * ComputeResearchMultiplier(document.Research)
	local earned = math.floor(perSecond * elapsed * offline.Efficiency)
	if earned ~= earned or earned <= 0 then
		return 0
	end
	return math.min(earned, Config.CashCap)
end

-- The single place cash is ever written to; keeps it a whole number in [0, CashCap].
local function SetCash(session: Session, value: number): ()
	local safe = value
	if safe ~= safe then
		safe = 0
	elseif safe == math.huge then
		safe = Config.CashCap
	elseif safe == -math.huge then
		safe = 0
	end
	session.Cash = math.clamp(math.floor(safe), 0, Config.CashCap)
end

local function UpdateLeaderstats(session: Session): ()
	local label = session.LeaderstatsCash
	if label ~= nil and label.Parent ~= nil and label.Value ~= session.Cash then
		label.Value = session.Cash
	end
end

local function ConsumeToken(session: Session, name: string, capacity: number, refillPerSecond: number): boolean
	local now = os.clock()
	local bucket = session.Buckets[name]
	if bucket == nil then
		session.Buckets[name] = { tokens = math.max(0, capacity - 1), last = now }
		return capacity >= 1
	end
	bucket.tokens = math.min(capacity, bucket.tokens + (now - bucket.last) * refillPerSecond)
	bucket.last = now
	if bucket.tokens < 1 then
		return false
	end
	bucket.tokens -= 1
	return true
end

local function BuildStatePayload(session: Session): { [string]: any }
	return {
		revision = session.Revision,
		cash = session.Cash,
		levels = CopyLevels(session.Levels),
		prestigeCount = session.PrestigeCount,
		prestigeMultiplier = session.PrestigeMultiplier,
		research = CopyResearch(session.Research),
		researchMultiplier = Round2(session.ResearchMultiplier),
		offlineEarnings = session.PendingOfflineEarnings,
		incomePerSecond = Round2(session.IncomePerSecond),
		cashCap = Config.CashCap,
		serverTime = os.time(),
	}
end

local function BroadcastState(player: Player, session: Session): ()
	local remote = syncStateEvent
	if remote ~= nil and player.Parent ~= nil then
		remote:FireClient(player, BuildStatePayload(session))
		-- Offline earnings are delivered exactly once, on the first broadcast.
		session.PendingOfflineEarnings = 0
	end
end

---------------------------------------------------------------------------
-- Config validation (fail fast at Start)
---------------------------------------------------------------------------

local function ValidateConfig(): string?
	if typeof(TycoonConfig) ~= "table" then
		return "TycoonConfig must be a table"
	end

	local upgrades = Config.Upgrades
	if typeof(upgrades) ~= "table" then
		return "TycoonConfig.Upgrades is missing"
	end

	local upgradeCount = 0
	for id, def in pairs(upgrades) do
		if
			typeof(id) ~= "string"
			or #id < 1
			or #id > 64
			or not string.match(id, "^[%w_]+$")
		then
			return string.format("Upgrades has an invalid id: %s", tostring(id))
		end
		if typeof(def) ~= "table" then
			return string.format("Upgrades.%s must be a table", id)
		end
		if typeof(def.DisplayName) ~= "string" then
			return string.format("Upgrades.%s.DisplayName must be a string", id)
		end
		local baseCost = asFiniteNumber(def.BaseCost)
		if baseCost == nil or baseCost < 0 or baseCost ~= math.floor(baseCost) then
			return string.format("Upgrades.%s.BaseCost must be a whole number >= 0", id)
		end
		local costGrowth = asFiniteNumber(def.CostGrowth)
		if costGrowth == nil or costGrowth < 1 then
			return string.format("Upgrades.%s.CostGrowth must be a number >= 1", id)
		end
		local maxLevel = asFiniteNumber(def.MaxLevel)
		if maxLevel == nil or maxLevel < 0 or maxLevel ~= math.floor(maxLevel) or maxLevel > 1e6 then
			return string.format("Upgrades.%s.MaxLevel must be a whole number >= 0", id)
		end
		local income = asFiniteNumber(def.IncomePerLevel)
		if income == nil or income < 0 then
			return string.format("Upgrades.%s.IncomePerLevel must be a number >= 0", id)
		end
		upgradeCount += 1
	end
	if upgradeCount == 0 then
		return "TycoonConfig.Upgrades must have at least one entry"
	end

	local prestige = Config.Prestige
	if typeof(prestige) ~= "table" then
		return "TycoonConfig.Prestige is missing"
	end
	local requirement = asFiniteNumber(prestige.CashRequirement)
	if requirement == nil or requirement <= 0 then
		return "Prestige.CashRequirement must be a number > 0"
	end
	local multiplier = asFiniteNumber(prestige.MultiplierPerPrestige)
	if multiplier == nil or multiplier < 0 then
		return "Prestige.MultiplierPerPrestige must be a number >= 0"
	end
	if typeof(prestige.ResetLevels) ~= "boolean" then
		return "Prestige.ResetLevels must be a boolean"
	end
	local cooldown = asFiniteNumber(prestige.CooldownSeconds)
	if cooldown == nil or cooldown < 0 then
		return "Prestige.CooldownSeconds must be a number >= 0"
	end

	local cashCap = asFiniteNumber(Config.CashCap)
	if cashCap == nil or cashCap <= 0 or cashCap > 9e15 then
		return "CashCap must be a number in (0, 9e15]"
	end
	local startingCash = asFiniteNumber(Config.StartingCash)
	if startingCash == nil or startingCash < 0 then
		return "StartingCash must be a number >= 0"
	end

	local research = Config.Research
	if typeof(research) ~= "table" then
		return "TycoonConfig.Research is missing"
	end
	for id, def in pairs(research) do
		if typeof(id) ~= "string" or #id < 1 or #id > 64 or not string.match(id, "^[%w_]+$") then
			return string.format("Research has an invalid id: %s", tostring(id))
		end
		if typeof(def) ~= "table" then
			return string.format("Research.%s must be a table", id)
		end
		if typeof(def.DisplayName) ~= "string" then
			return string.format("Research.%s.DisplayName must be a string", id)
		end
		if def.Description ~= nil and typeof(def.Description) ~= "string" then
			return string.format("Research.%s.Description must be a string", id)
		end
		local cost = asFiniteNumber(def.Cost)
		if cost == nil or cost < 0 or cost ~= math.floor(cost) then
			return string.format("Research.%s.Cost must be a whole number >= 0", id)
		end
		local mult = asFiniteNumber(def.Multiplier)
		if mult == nil or mult < 1 then
			return string.format("Research.%s.Multiplier must be a number >= 1", id)
		end
	end

	local offline = Config.OfflineEarnings
	if typeof(offline) ~= "table" then
		return "TycoonConfig.OfflineEarnings is missing"
	end
	local maxHours = asFiniteNumber(offline.MaxHours)
	if maxHours == nil or maxHours < 0 then
		return "OfflineEarnings.MaxHours must be a number >= 0"
	end
	local efficiency = asFiniteNumber(offline.Efficiency)
	if efficiency == nil or efficiency < 0 or efficiency > 1 then
		return "OfflineEarnings.Efficiency must be a number in [0, 1]"
	end

	local autoSave = asFiniteNumber(Config.AutoSaveInterval)
	if autoSave == nil or autoSave < 5 then
		return "AutoSaveInterval must be a number >= 5"
	end

	return nil
end

---------------------------------------------------------------------------
-- Persistence
---------------------------------------------------------------------------

-- Starting cash for brand-new documents; existing saves keep their stored value.
local function startingCash(): number
	local value = asFiniteNumber(Config.StartingCash)
	if value == nil or value < 0 then
		return 0
	end
	return math.min(math.floor(value), Config.CashCap)
end

local function SanitizeDocument(old: any): PlayerDocument
	local levels = DefaultLevels()
	local cash = startingCash()
	local prestigeCount = 0
	local research: ResearchMap = {}
	local lastLogoutTimestamp = 0

	if typeof(old) == "table" then
		local storedCash = asFiniteNumber(old.Cash)
		if storedCash ~= nil then
			cash = math.clamp(math.floor(storedCash), 0, Config.CashCap)
		end

		if typeof(old.Levels) == "table" then
			local storedLevels = old.Levels
			for id, def in pairs(Config.Upgrades) do
				local storedLevel = asFiniteNumber(storedLevels[id])
				if storedLevel ~= nil then
					levels[id] = math.clamp(math.floor(storedLevel), 0, def.MaxLevel)
				end
			end
		end

		local storedPrestige = asFiniteNumber(old.PrestigeCount)
		if storedPrestige ~= nil then
			prestigeCount = math.clamp(math.floor(storedPrestige), 0, MAX_PRESTIGE_COUNT)
		end

		if typeof(old.Research) == "table" then
			for id in pairs(Config.Research) do
				if old.Research[id] == true then
					research[id] = true
				end
			end
		end

		local storedLogout = asFiniteNumber(old.LastLogoutTimestamp)
		if storedLogout ~= nil and storedLogout > 0 then
			lastLogoutTimestamp = math.floor(storedLogout)
		end
	elseif old ~= nil then
		warn(string.format("[TycoonServer] Discarding non-table stored document (%s)", typeof(old)))
	end

	return {
		Version = DATA_VERSION,
		Cash = cash,
		Levels = levels,
		PrestigeCount = prestigeCount,
		Research = research,
		LastLogoutTimestamp = lastLogoutTimestamp,
	}
end

local function LoadDocument(userId: number): PlayerDocument?
	local key = tostring(userId)
	for attempt = 1, 3 do
		local ok, result = pcall(function()
			return store:UpdateAsync(key, function(old: any)
				return SanitizeDocument(old)
			end)
		end)
		if ok then
			return SanitizeDocument(result)
		end
		warn(string.format("[TycoonServer] Load attempt %d failed for %d: %s", attempt, userId, tostring(result)))
		if attempt < 3 then
			task.wait(LOAD_BACKOFF[attempt])
		end
	end
	return nil
end

local function NewSession(userId: number, document: PlayerDocument): Session
	local session: Session = {
		UserId = userId,
		Cash = document.Cash,
		Levels = CopyLevels(document.Levels),
		PrestigeCount = document.PrestigeCount,
		PrestigeMultiplier = ComputePrestigeMultiplier(document.PrestigeCount),
		Research = CopyResearch(document.Research),
		ResearchMultiplier = 1,
		PendingOfflineEarnings = 0,
		IncomeRemainder = 0,
		IncomePerSecond = 0,
		Dirty = false,
		Loaded = true,
		PrestigeInFlight = false,
		Saving = false,
		LastPrestigeAt = -math.huge,
		Revision = 0,
		Buckets = {},
		LeaderstatsCash = nil,
	}
	session.ResearchMultiplier = ComputeResearchMultiplier(session.Research)
	session.IncomePerSecond = ComputeIncomePerSecond(session)
	return session
end

local function SaveAsync(session: Session): boolean
	if not session.Loaded then
		return false
	end

	-- Wait for any save already in flight for this session (bounded).
	local waited = 0
	while session.Saving and waited < 10 do
		task.wait(0.05)
		waited += 0.05
	end

	session.Saving = true
	activeSaves += 1

	local snapshot: PlayerDocument = {
		Version = DATA_VERSION,
		Cash = session.Cash,
		Levels = CopyLevels(session.Levels),
		PrestigeCount = session.PrestigeCount,
		Research = CopyResearch(session.Research),
		LastLogoutTimestamp = os.time(),
	}
	local revisionAtStart = session.Revision
	local key = tostring(session.UserId)

	local saved = false
	for attempt = 1, 3 do
		local ok, err = pcall(function()
			store:UpdateAsync(key, function(_old: any)
				return snapshot
			end)
		end)
		if ok then
			saved = true
			break
		end
		warn(string.format("[TycoonServer] Save attempt %d failed for %d: %s", attempt, session.UserId, tostring(err)))
		if attempt < 3 then
			task.wait(SAVE_BACKOFF[attempt])
		end
	end

	activeSaves -= 1
	session.Saving = false

	if saved and session.Revision == revisionAtStart then
		session.Dirty = false
	end
	return saved
end

---------------------------------------------------------------------------
-- Passive income
---------------------------------------------------------------------------

local function TickSession(player: Player, session: Session, dt: number): ()
	if not session.Loaded or session.PrestigeInFlight then
		return
	end

	if session.IncomePerSecond > 0 then
		session.IncomeRemainder += session.IncomePerSecond * dt
		local whole = math.floor(session.IncomeRemainder)
		if whole > 0 then
			session.IncomeRemainder -= whole
			if session.Cash < Config.CashCap then
				local newCash = math.min(Config.CashCap, session.Cash + whole)
				if newCash ~= session.Cash then
					SetCash(session, newCash)
					session.Dirty = true
					session.Revision += 1
				end
			end
		end
	end

	UpdateLeaderstats(session)
	BroadcastState(player, session)
end

local function StartPassiveIncomeLoop(): ()
	task.spawn(function()
		local last = os.clock()
		while true do
			task.wait(1)
			local now = os.clock()
			local dt = math.clamp(now - last, 0, 2)
			last = now
			for player, session in sessions do
				if session.Loaded and player.Parent ~= nil then
					TickSession(player, session, dt)
				end
			end
		end
	end)
end

local function StartAutosaveLoop(): ()
	task.spawn(function()
		while true do
			task.wait(Config.AutoSaveInterval)
			local toSave: { Session } = {}
			for _, session in sessions do
				if session.Loaded and session.Dirty and not session.Saving then
					table.insert(toSave, session)
				end
			end
			for _, session in toSave do
				SaveAsync(session)
			end
		end
	end)
end

---------------------------------------------------------------------------
-- Remote handlers
---------------------------------------------------------------------------

local function HandleRequest(player: Player, remoteName: string, handler: () -> { [string]: any }): { [string]: any }
	local ok, result = pcall(handler)
	if not ok then
		warn(string.format("[TycoonServer] %s failed for %s: %s", remoteName, player.Name, tostring(result)))
		return { ok = false, code = "INTERNAL_ERROR" }
	end
	return result
end

local function GetStateImpl(player: Player): { [string]: any }
	local session = sessions[player]
	if session == nil or not session.Loaded then
		return { ok = false, code = "NOT_LOADED" }
	end
	if not ConsumeToken(session, "GetState", 2, 1) then
		return { ok = false, code = "RATE_LIMITED" }
	end
	return { ok = true, state = BuildStatePayload(session) }
end

local function BuyUpgradeImpl(player: Player, upgradeId: any): { [string]: any }
	local session = sessions[player]
	if session == nil or not session.Loaded then
		return { ok = false, code = "NOT_LOADED" }
	end
	if not ConsumeToken(session, "BuyUpgrade", 10, 10) then
		return { ok = false, code = "RATE_LIMITED" }
	end
	if session.PrestigeInFlight then
		return { ok = false, code = "BUSY" }
	end

	if typeof(upgradeId) ~= "string" then
		return { ok = false, code = "INVALID_REQUEST" }
	end
	if #upgradeId < 1 or #upgradeId > 64 or not string.match(upgradeId, "^[%w_]+$") then
		return { ok = false, code = "INVALID_REQUEST" }
	end

	local def: UpgradeDef? = rawget(Config.Upgrades, upgradeId)
	if def == nil then
		return { ok = false, code = "UNKNOWN_UPGRADE" }
	end

	local level = session.Levels[upgradeId] or 0
	if level >= def.MaxLevel then
		return { ok = false, code = "MAX_LEVEL" }
	end

	local cost = ComputeCost(def, level)
	if cost < 0 or session.Cash < cost then
		return { ok = false, code = "INSUFFICIENT_CASH" }
	end

	SetCash(session, session.Cash - cost)
	session.Levels[upgradeId] = level + 1
	session.IncomePerSecond = ComputeIncomePerSecond(session)
	session.Dirty = true
	session.Revision += 1

	UpdateLeaderstats(session)
	BroadcastState(player, session)

	return {
		ok = true,
		upgradeId = upgradeId,
		level = level + 1,
		cost = cost,
		cash = session.Cash,
		levels = CopyLevels(session.Levels),
		incomePerSecond = Round2(session.IncomePerSecond),
		revision = session.Revision,
	}
end

local function BuyResearchImpl(player: Player, researchId: any): { [string]: any }
	local session = sessions[player]
	if session == nil or not session.Loaded then
		return { ok = false, code = "NOT_LOADED" }
	end
	if not ConsumeToken(session, "BuyResearch", 10, 10) then
		return { ok = false, code = "RATE_LIMITED" }
	end
	if session.PrestigeInFlight then
		return { ok = false, code = "BUSY" }
	end

	if typeof(researchId) ~= "string" then
		return { ok = false, code = "INVALID_REQUEST" }
	end
	if #researchId < 1 or #researchId > 64 or not string.match(researchId, "^[%w_]+$") then
		return { ok = false, code = "INVALID_REQUEST" }
	end

	local def = rawget(Config.Research, researchId)
	if def == nil then
		return { ok = false, code = "UNKNOWN_RESEARCH" }
	end
	if session.Research[researchId] == true then
		return { ok = false, code = "ALREADY_OWNED" }
	end

	local cost = math.floor(def.Cost)
	if cost < 0 or session.Cash < cost then
		return { ok = false, code = "INSUFFICIENT_CASH" }
	end

	SetCash(session, session.Cash - cost)
	session.Research[researchId] = true
	session.ResearchMultiplier = ComputeResearchMultiplier(session.Research)
	session.IncomePerSecond = ComputeIncomePerSecond(session)
	session.Dirty = true
	session.Revision += 1

	UpdateLeaderstats(session)
	BroadcastState(player, session)

	return {
		ok = true,
		researchId = researchId,
		cost = cost,
		cash = session.Cash,
		research = CopyResearch(session.Research),
		researchMultiplier = Round2(session.ResearchMultiplier),
		incomePerSecond = Round2(session.IncomePerSecond),
		revision = session.Revision,
	}
end

local function RestoreSnapshot(session: Session, snapshot: Snapshot): ()
	session.Cash = snapshot.Cash
	session.Levels = snapshot.Levels
	session.PrestigeCount = snapshot.PrestigeCount
	session.PrestigeMultiplier = snapshot.PrestigeMultiplier
	session.IncomeRemainder = snapshot.IncomeRemainder
	session.IncomePerSecond = snapshot.IncomePerSecond
	session.Revision = snapshot.Revision
	session.Dirty = true
end

local function PrestigeResetImpl(player: Player): { [string]: any }
	local session = sessions[player]
	if session == nil or not session.Loaded then
		return { ok = false, code = "NOT_LOADED" }
	end
	if not ConsumeToken(session, "PrestigeReset", 2, 1) then
		return { ok = false, code = "RATE_LIMITED" }
	end
	if session.PrestigeInFlight then
		return { ok = false, code = "BUSY" }
	end

	local prestige = Config.Prestige
	if os.clock() - session.LastPrestigeAt < prestige.CooldownSeconds then
		return { ok = false, code = "COOLDOWN" }
	end
	if session.Cash < prestige.CashRequirement then
		return { ok = false, code = "INSUFFICIENT_CASH" }
	end

	local snapshot: Snapshot = {
		Cash = session.Cash,
		Levels = CopyLevels(session.Levels),
		PrestigeCount = session.PrestigeCount,
		PrestigeMultiplier = session.PrestigeMultiplier,
		IncomeRemainder = session.IncomeRemainder,
		IncomePerSecond = session.IncomePerSecond,
		Revision = session.Revision,
	}

	session.PrestigeInFlight = true

	local ok, saved = pcall(function()
		session.PrestigeCount += 1
		session.PrestigeMultiplier = ComputePrestigeMultiplier(session.PrestigeCount)
		SetCash(session, 0)
		session.IncomeRemainder = 0
		if prestige.ResetLevels then
			session.Levels = DefaultLevels()
		end
		session.IncomePerSecond = ComputeIncomePerSecond(session)
		session.Dirty = true
		session.Revision += 1
		return SaveAsync(session)
	end)

	session.PrestigeInFlight = false

	if not ok then
		warn(string.format("[TycoonServer] PrestigeReset failed for %s: %s", player.Name, tostring(saved)))
		RestoreSnapshot(session, snapshot)
		UpdateLeaderstats(session)
		return { ok = false, code = "INTERNAL_ERROR" }
	end
	if not saved then
		RestoreSnapshot(session, snapshot)
		UpdateLeaderstats(session)
		return { ok = false, code = "SAVE_FAILED" }
	end

	session.Dirty = false
	session.LastPrestigeAt = os.clock()
	UpdateLeaderstats(session)
	BroadcastState(player, session)

	return {
		ok = true,
		prestigeCount = session.PrestigeCount,
		prestigeMultiplier = session.PrestigeMultiplier,
		cash = session.Cash,
		levels = CopyLevels(session.Levels),
		incomePerSecond = Round2(session.IncomePerSecond),
		revision = session.Revision,
	}
end

---------------------------------------------------------------------------
-- Remotes
---------------------------------------------------------------------------

-- Studio-only debug helper: adds a fixed amount of cash to the calling player's
-- session. The remote is only created and handled when running in Studio, so a
-- live server never exposes it.
local function HandleDebugAddCash(player: Player): ()
	if not RunService:IsStudio() then
		return
	end
	local session = sessions[player]
	if session == nil or not session.Loaded then
		return
	end
	if not ConsumeToken(session, "DebugAddCash", 5, 5) then
		return
	end

	SetCash(session, session.Cash + DEBUG_ADD_CASH)
	session.Dirty = true
	session.Revision += 1
	UpdateLeaderstats(session)
	BroadcastState(player, session)
end

local function EnsureInstance(parent: Instance, name: string, className: string): Instance
	local existing = parent:FindFirstChild(name)
	if existing ~= nil and existing.ClassName == className then
		return existing
	end
	if existing ~= nil then
		existing:Destroy()
	end
	local instance = Instance.new(className)
	instance.Name = name
	instance.Parent = parent
	return instance
end

local function SetupRemotes(): ()
	local remotes = EnsureInstance(ReplicatedStorage, "Remotes", "Folder") :: Folder

	local getState = EnsureInstance(remotes, "GetState", "RemoteFunction") :: RemoteFunction
	local buyUpgrade = EnsureInstance(remotes, "BuyUpgrade", "RemoteFunction") :: RemoteFunction
	local buyResearch = EnsureInstance(remotes, "BuyResearch", "RemoteFunction") :: RemoteFunction
	local prestigeReset = EnsureInstance(remotes, "PrestigeReset", "RemoteFunction") :: RemoteFunction
	local syncState = EnsureInstance(remotes, "SyncState", "RemoteEvent") :: RemoteEvent

	getState.OnServerInvoke = function(player: Player, ...: any): any
		return HandleRequest(player, "GetState", function()
			return GetStateImpl(player)
		end)
	end

	buyUpgrade.OnServerInvoke = function(player: Player, ...: any): any
		local upgradeId = ...
		return HandleRequest(player, "BuyUpgrade", function()
			return BuyUpgradeImpl(player, upgradeId)
		end)
	end

	buyResearch.OnServerInvoke = function(player: Player, ...: any): any
		local researchId = ...
		return HandleRequest(player, "BuyResearch", function()
			return BuyResearchImpl(player, researchId)
		end)
	end

	prestigeReset.OnServerInvoke = function(player: Player, ...: any): any
		return HandleRequest(player, "PrestigeReset", function()
			return PrestigeResetImpl(player)
		end)
	end

	if RunService:IsStudio() then
		local debugAddCash = EnsureInstance(remotes, "DebugAddCash", "RemoteEvent") :: RemoteEvent
		debugAddCash.OnServerEvent:Connect(function(player: Player, ...: any)
			local ok, err = pcall(HandleDebugAddCash, player)
			if not ok then
				warn(string.format("[TycoonServer] DebugAddCash failed for %s: %s", player.Name, tostring(err)))
			end
		end)
	end

	syncStateEvent = syncState
end

---------------------------------------------------------------------------
-- Player lifecycle
---------------------------------------------------------------------------

local function CreateLeaderstats(player: Player, cash: number): IntValue
	local leaderstats: Folder
	local existingFolder = player:FindFirstChild("leaderstats")
	if existingFolder ~= nil and existingFolder:IsA("Folder") then
		leaderstats = existingFolder
	else
		if existingFolder ~= nil then
			existingFolder:Destroy()
		end
		local folder = Instance.new("Folder")
		folder.Name = "leaderstats"
		folder.Parent = player
		leaderstats = folder
	end

	local existing = leaderstats:FindFirstChild("Cash")
	local cashValue: IntValue
	if existing ~= nil and existing:IsA("IntValue") then
		cashValue = existing
	else
		if existing ~= nil then
			existing:Destroy()
		end
		local intValue = Instance.new("IntValue")
		intValue.Name = "Cash"
		intValue.Parent = leaderstats
		cashValue = intValue
	end

	cashValue.Value = cash
	return cashValue
end

local function OnPlayerAdded(player: Player): ()
	if sessions[player] ~= nil then
		return
	end

	local document = LoadDocument(player.UserId)
	if document == nil then
		player:Kick("Your data could not be loaded. Please rejoin.")
		return
	end

	if sessions[player] ~= nil or player.Parent == nil then
		return
	end

	local session = NewSession(player.UserId, document)

	-- Grant offline passive income (capped) and flag it for the first sync.
	local offlineEarnings = ComputeOfflineIncome(document)
	if offlineEarnings > 0 then
		SetCash(session, session.Cash + offlineEarnings)
		session.PendingOfflineEarnings = offlineEarnings
		session.Dirty = true
		session.Revision += 1
	end

	session.LeaderstatsCash = CreateLeaderstats(player, session.Cash)
	sessions[player] = session
	BroadcastState(player, session)
end

local function OnPlayerRemoving(player: Player): ()
	local session = sessions[player]
	if session == nil then
		return
	end

	task.spawn(function()
		SaveAsync(session)
		if sessions[player] == session then
			sessions[player] = nil
		end
	end)
end

local function OnBindToClose(): ()
	local pending: { Session } = {}
	for _, session in sessions do
		if session.Loaded and (session.Dirty or session.Saving) and not session.Saving then
			table.insert(pending, session)
		end
	end
	for _, session in pending do
		task.spawn(function()
			SaveAsync(session)
		end)
	end

	local deadline = os.clock() + CLOSE_TIMEOUT
	while activeSaves > 0 and os.clock() < deadline do
		task.wait(0.1)
	end
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------

function TycoonServer.Start(): ()
	if started then
		return
	end
	started = true

	local configError = ValidateConfig()
	if configError ~= nil then
		error("[TycoonServer] Invalid TycoonConfig: " .. configError, 0)
	end

	SetupRemotes()

	Players.PlayerAdded:Connect(function(player: Player)
		task.spawn(OnPlayerAdded, player)
	end)
	Players.PlayerRemoving:Connect(OnPlayerRemoving)
	game:BindToClose(OnBindToClose)

	StartAutosaveLoop()
	StartPassiveIncomeLoop()

	for _, player in Players:GetPlayers() do
		task.spawn(OnPlayerAdded, player)
	end
end

return TycoonServer
