# TycoonServer Technical Specification

Target: `src/server/TycoonServer.luau` (ModuleScript) plus the remotes under `ReplicatedStorage.Remotes`.
Status: specification only — no implementation yet.
Depends on: `src/shared/TycoonConfig.luau`, `src/shared/NumberFormat.luau`.

---

## 0. Review of existing shared modules

### 0.1 `src/shared/TycoonConfig.luau` (current contents)

| Field | Shape | Used by TycoonServer |
| --- | --- | --- |
| `Fish` | `{ [name]: { Value: number, Weight: number } }` | No — client/minigame only |
| `CanneryTiers` | `{ { Name: string, Cost: number, Rate: number } }` array of 4 | No — legacy presentation table |
| `FishSpawnInterval` | `number` (2) | No |
| `ProcessingCycle` | `number` (1) | No |
| `AutoSaveInterval` | `number` (60) | Yes — autosave period |

Gaps the server requires (see §1): there is no per-upgrade definition with level scaling, no prestige parameters, and no cash cap.

### 0.2 `src/shared/NumberFormat.luau` (current contents)

- `NumberFormat.Abbreviate(num: number): string` — pure, no side effects.
- Behaviour: `< 1000` → `tostring(math.floor(num))`; otherwise two decimals with suffix from `{"", "K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No", "Dc"}`, capped at `Dc`; `NaN` → `"NaN"`; `±math.huge` → `"inf"` / `"-inf"`.
- **Server rule:** `TycoonServer` must never call `NumberFormat`. It is a display-only module. The server sends raw numbers; the client formats them.

---

## 1. Required additions to `TycoonConfig.luau`

`TycoonServer.Start()` must **fail fast** (error with a message naming the offending field) if any of these are missing or invalid at startup. Server code reads only these tables — never hard-coded ids, costs or rates.

```luau
Upgrades = {
	-- [upgradeId: string] = definition
	-- id must match ^[%w_]+$ and be 1..64 chars
	Cannery = {
		DisplayName = "Cannery",   -- string
		BaseCost = 100,            -- number, >= 0
		CostGrowth = 1.15,         -- number, >= 1 (cost of level n = floor(BaseCost * CostGrowth ^ n))
		MaxLevel = 50,             -- integer, >= 0
		IncomePerLevel = 1,        -- number, >= 0 (cash/sec added per level)
	},
	-- further upgrades follow the same schema
},

Prestige = {
	CashRequirement = 1_000_000,    -- number, > 0
	MultiplierPerPrestige = 0.25,   -- number, >= 0; multiplier = 1 + PrestigeCount * this
	ResetLevels = true,             -- boolean
	CooldownSeconds = 5,            -- number, >= 0
},

CashCap = 1e15,                     -- number, > 0, <= 9e15 (float-safe integer)
```

Validation performed once at startup (all must hold, otherwise `error()`):

1. `Upgrades` is a table with at least one entry; every id matches `^[%w_]+$` and `#id <= 64`; every definition has the five fields above with the stated types and ranges; `MaxLevel` and `BaseCost` integers.
2. `Prestige` has the four fields with the stated types.
3. `CashCap` is a finite number in `(0, 9e15]`.
4. `AutoSaveInterval` is a finite number `>= 5`.

Existing `Fish`, `CanneryTiers`, `FishSpawnInterval` and `ProcessingCycle` remain untouched and unused by this module.

---

## 2. Shared conventions

- **Cash is a whole number.** `session.Cash` is an integer in `[0, CashCap]`. Fractional income is accumulated in a separate float (`IncomeRemainder`) and only whole units move into `Cash`. No float ever enters the DataStore or a remote payload.
- **All numbers sent to clients are finite.** Before any `FireClient` / return, the payload is run through a `SanitizePayload` step; non-finite numbers are the server's bug, logged with `warn`, and replaced by 0.
- **Deep copies on boundaries.** `Levels` in any payload or DataStore write is a fresh shallow copy; clients never receive a reference to `session.Levels`.
- **Every remote handler returns a table**, never `nil`, never an error. Handlers are wrapped so an unexpected Luau error is caught, logged with `warn` (including `player.Name`, remote name and the error), and answered with `{ ok = false, code = "INTERNAL_ERROR" }`.
- **Yield discipline.** `BuyUpgrade`, `GetState` and the passive loop never yield. Only `PrestigeReset` yields (DataStore write), which is why only it needs the in-flight guard (§7.4).

---

## 3. Player session state

`sessions: { [Player]: Session }`, keyed by the `Player` instance, populated on `PlayerAdded`, emptied on `PlayerRemoving`.

```luau
type Levels = { [string]: number } -- every key in TycoonConfig.Upgrades, values are integers 0..MaxLevel

type Session = {
	UserId: number,
	Cash: number,               -- integer, 0..CashCap
	Levels: Levels,             -- always contains every upgrade id, even at level 0
	PrestigeCount: number,      -- integer >= 0
	PrestigeMultiplier: number, -- derived: 1 + PrestigeCount * Prestige.MultiplierPerPrestige; never persisted
	IncomeRemainder: number,    -- float in [0, 1); unrevealed fraction of a cash unit
	IncomePerSecond: number,    -- cached result of ComputeIncomePerSecond(session)
	Dirty: boolean,             -- true when state differs from last successful save
	Loaded: boolean,            -- true only after a successful load; all remotes reject while false
	PrestigeInFlight: boolean,  -- true while PrestigeReset is awaiting the DataStore
	LastPrestigeAt: number,     -- os.clock() of last successful prestige; -math.huge initially
	Revision: number,           -- monotonic integer, incremented on every mutation that is broadcast
	Buckets: { [string]: { tokens: number, last: number } }, -- rate limiters, §7.6
	LeaderstatsCash: IntValue?, -- reference to leaderstats.Cash, if created
}
```

Derived-value rules, each implemented as a single pure function and called at every mutation:

| Function | Definition |
| --- | --- |
| `ComputePrestigeMultiplier(count)` | `1 + count * TycoonConfig.Prestige.MultiplierPerPrestige` |
| `ComputeCost(upgradeId, currentLevel)` | `math.floor(def.BaseCost * def.CostGrowth ^ currentLevel)` |
| `ComputeIncomePerSecond(session)` | `(Σ over all upgrade ids of session.Levels[id] * def.IncomePerLevel) * session.PrestigeMultiplier` |
| `DefaultLevels()` | new table with `Levels[id] = 0` for every id in `TycoonConfig.Upgrades` |
| `NewSession(userId, data)` | builds a `Session` from validated persisted data; sets `Loaded = true`, `Dirty = false` |

`PrestigeMultiplier` and `IncomePerSecond` are recomputed (not incremented) immediately after any change to `PrestigeCount` or `Levels`, and `Revision` is incremented at the same time.

---

## 4. Persistence (DataStoreService)

- **Store:** `DataStoreService:GetDataStore("CanneryTycoon_v2")` (versioned suffix; bumping it resets every profile to `StartingCash`).
- **Key:** `tostring(player.UserId)`.
- **Persisted document (exact schema, version 1):**

```luau
type PlayerDocument = {
	Version: number,      -- always 1
	Cash: number,         -- integer, 0..CashCap
	Levels: Levels,       -- every upgrade id present, integers clamped to 0..MaxLevel
	PrestigeCount: number,-- integer >= 0
}
```

Nothing else is persisted. Unknown fields read from the store are dropped on the next write.

### 4.1 Loading (on `PlayerAdded`) — uses `UpdateAsync`

```
attempt = 0
repeat
  attempt += 1
  ok, result = pcall(function()
    return store:UpdateAsync(key, function(old)
      local sanitized = SanitizeDocument(old)   -- nil -> default document
      return sanitized                          -- returning a table writes the sanitized copy back
    end)
  end)
  if not ok then task.wait(backoff[attempt]) end  -- backoff: 1s, 3s
until ok or attempt == 3
```

- `SanitizeDocument(old)`:
  - `old == nil` → `{ Version = 1, Cash = TycoonConfig.StartingCash, Levels = DefaultLevels(), PrestigeCount = 0 }`.
  - Non-table `old` → same default (logged with `warn`).
  - `Cash`: finite number → `math.floor`, clamped to `[0, CashCap]`; otherwise 0.
  - `Levels`: for each id in `TycoonConfig.Upgrades`, take `old.Levels[id]` if it is a finite number, `math.floor`, clamped to `[0, def.MaxLevel]`, else 0. Ids not in `TycoonConfig.Upgrades` are dropped; missing ids become 0.
  - `PrestigeCount`: finite number → `math.floor`, clamped to `[0, 10000]`; otherwise 0.
  - Always returns `Version = 1`.
- The transform always returns a table, so it never cancels the write (this is intentional: it repairs corrupt or legacy documents in place).
- **On three failed attempts:** kick the player with `"Your data could not be loaded. Please rejoin."`, log the error, and create no session. The player's saved data is never overwritten with defaults after a failed load.
- Sessions are created and `Loaded = true` only from the `UpdateAsync` return value, never from the `old` argument.

### 4.2 Saving — uses `UpdateAsync`

```
SaveAsync(session):
  if not session.Loaded then return false end
  snapshot = { Version = 1, Cash = session.Cash, Levels = Copy(session.Levels), PrestigeCount = session.PrestigeCount }
  for attempt = 1, 3 do
    ok = pcall(store.UpdateAsync, store, key, function(_old)
      return snapshot   -- session state is authoritative; old is ignored
    end)
    if ok then session.Dirty = false; return true end
    task.wait(backoff[attempt])   -- 0.5s, 1.5s, 3s
  end
  warn(...)          -- session.Dirty stays true
  return false
```

- The transaction function returns the pre-built `snapshot` and does not mutate it, so a failed attempt cannot corrupt the next one.
- Save triggers:
  1. Autosave: every `TycoonConfig.AutoSaveInterval` seconds (60), each session with `Dirty == true`.
  2. `PrestigeReset` success: awaited inside the handler before it returns (see §7.4).
  3. `PlayerRemoving`: attempted once in a `task.spawn`ed thread; the session is removed from `sessions` only after the attempt finishes.
  4. `game:BindToClose`: all loaded sessions are saved; the callback waits up to 25 seconds for the in-flight saves to finish before returning.
- A session is never saved concurrently with itself: a `Saving` boolean (or the single-threaded save path) guards against overlap between autosave and `PlayerRemoving`.
- Overwrite policy: this server is the sole writer while the player is present. Two-server concurrency (session locking) is explicitly out of scope for this spec.

---

## 5. Passive income loop (1 second)

- Started once in `TycoonServer.Start()` in a `task.spawn`ed loop; runs for the life of the server.

```
last = os.clock()
while true do
  task.wait(1)
  now = os.clock()
  dt = math.clamp(now - last, 0, 2)   -- clamp catches server hitches; income never jumps
  last = now
  for player, session in sessions do
    if session.Loaded and player.Parent ~= nil then
      TickSession(player, session, dt)
    end
  end
end
```

- `TickSession(player, session, dt)`:
  1. `gross = session.IncomePerSecond * dt` (a float; 0 when every level is 0).
  2. `session.IncomeRemainder += gross`; `whole = math.floor(session.IncomeRemainder)`; `session.IncomeRemainder -= whole`.
  3. If `whole > 0` and `session.Cash < CashCap`: `session.Cash = math.min(CashCap, session.Cash + whole)`; `session.Dirty = true`; `session.Revision += 1`.
  4. `session.LeaderstatsCash.Value = session.Cash` whenever the value differs (leaderstats is cosmetic; the session is authoritative).
  5. `SyncState:FireClient(player, BuildStatePayload(session))` — **every tick, even when nothing changed**, so the client always has a fresh heartbeat.
- `IncomeRemainder` is discarded on prestige (reset to 0) and never persisted.
- While `PrestigeInFlight` is true, the tick still runs; `Cash` is 0 after the prestige mutation, and the success path saves at the final value. To avoid saving a pre-mutation or post-mutation value inconsistently, `TickSession` skips the session entirely while `PrestigeInFlight` is true (income for those 1–3 ticks is forfeited; acceptable and deterministic).

### 5.1 `BuildStatePayload(session)` — the only state shape sent to clients

```luau
type StatePayload = {
	revision: number,            -- session.Revision
	cash: number,                -- integer, 0..CashCap
	levels: Levels,              -- fresh copy, integers
	prestigeCount: number,       -- integer
	prestigeMultiplier: number,  -- derived, e.g. 1.25
	research: { [string]: boolean }, -- owned research ids
	researchMultiplier: number,  -- compounded product of owned research multipliers
	offlineEarnings: number,     -- offline income granted on join (sent once, then 0)
	incomePerSecond: number,     -- rounded to 2 decimals
	cashCap: number,             -- TycoonConfig.CashCap
	serverTime: number,          -- os.time() at payload construction
}
```

Numbers are sent raw; the client formats them with `NumberFormat.Abbreviate`. `revision` increases by exactly 1 on every state mutation, so the client can discard any payload whose `revision` is not greater than the last one it applied.

---

## 6. Remotes: `ReplicatedStorage.Remotes`

Created by `TycoonServer.Start()` **before** the first `PlayerAdded` can fire, by destroying any existing folder of that name (there are no clients yet) and building it fresh:

| Instance | Class | Direction | Purpose |
| --- | --- | --- | --- |
| `ReplicatedStorage.Remotes` | `Folder` | — | Container |
| `ReplicatedStorage.Remotes.SyncState` | `RemoteEvent` | server → client | State broadcast, every tick and after every mutation |
| `ReplicatedStorage.Remotes.GetState` | `RemoteFunction` | client → server → client | One-shot state fetch (UI init/resync) |
| `ReplicatedStorage.Remotes.BuyUpgrade` | `RemoteFunction` | client → server → client | Purchase one upgrade level |
| `ReplicatedStorage.Remotes.PrestigeReset` | `RemoteFunction` | client → server → client | Prestige the player |
| `ReplicatedStorage.Remotes.BuyResearch` | `RemoteFunction` | client → server → client | Buy a one-time research upgrade (permanent income multiplier) |
| `ReplicatedStorage.Remotes.DebugAddCash` | `RemoteEvent` | client → server | Studio-only: adds 10,000 cash; only created and handled when `RunService:IsStudio()` |

Names are exact and case-sensitive. Each `OnServerInvoke` is assigned exactly once, inside `Start()`. No other remotes are defined by this module.

### 6.1 Error codes (exhaustive)

| Code | Meaning |
| --- | --- |
| `NOT_LOADED` | No session for this player, or `session.Loaded == false` (e.g. still loading or leaving) |
| `INVALID_REQUEST` | Argument has the wrong type or fails the shape checks in §7 |
| `UNKNOWN_UPGRADE` | `upgradeId` is not a key of `TycoonConfig.Upgrades` |
| `MAX_LEVEL` | Upgrade already at `MaxLevel` |
| `INSUFFICIENT_CASH` | `session.Cash < ComputeCost(upgradeId, level)` |
| `RATE_LIMITED` | Token bucket empty |
| `BUSY` | `session.PrestigeInFlight == true` |
| `COOLDOWN` | Prestige cooldown not elapsed |
| `SAVE_FAILED` | DataStore write failed after retries; state was rolled back |
| `INTERNAL_ERROR` | Uncaught server error in the handler (logged) |

Clients must treat any unknown future code as a generic failure and re-fetch state with `GetState`.

### 6.2 `SyncState` (RemoteEvent, server → client)

- Invocation: `SyncState:FireClient(player, payload)` where `payload` is exactly a `StatePayload` (§5.1).
- Receivers on the client must be connected before any request and must drop payloads with `revision <= lastAppliedRevision`.
- Sent: every tick (§5), immediately after a successful `BuyUpgrade`, immediately after a successful `PrestigeReset`, and once immediately after the session becomes loaded.

### 6.3 `GetState` (RemoteFunction)

- Signature: `GetState:InvokeServer()` — takes no arguments; any arguments are ignored.
- Rate limit: bucket `GetState`, capacity 2, refill 1 token/sec.
- Returns, always a table:

```luau
{ ok = true,  state = StatePayload }
{ ok = false, code = "NOT_LOADED" | "RATE_LIMITED" | "INTERNAL_ERROR" }
```

- Never mutates state, never yields on DataStore.

### 6.4 `BuyUpgrade` (RemoteFunction)

- Signature: `BuyUpgrade:InvokeServer(upgradeId)` — exactly one argument, expected to be a `string`. Extra fields, tables, numbers, `nil` are `INVALID_REQUEST`.
- Rate limit: bucket `BuyUpgrade`, capacity 10, refill 10 tokens/sec.
- Argument validation, in order, before any lookup:
  1. `typeof(upgradeId) == "string"`
  2. `#upgradeId` between 1 and 64
  3. `string.match(upgradeId, "^[%w_]+$") ~= nil`
  Failure of any check → `{ ok = false, code = "INVALID_REQUEST" }`.
- Handler algorithm (no yields — atomic once started):
  1. `session = sessions[player]`; if none or not `session.Loaded` → `NOT_LOADED`.
  2. Consume one token from the `BuyUpgrade` bucket; empty → `RATE_LIMITED`.
  3. If `session.PrestigeInFlight` → `BUSY`.
  4. Validate the argument (§6.4 checks 1–3); failure → `INVALID_REQUEST`.
  5. `def = rawget(TycoonConfig.Upgrades, upgradeId)`; `nil` → `UNKNOWN_UPGRADE`.
  6. `level = session.Levels[upgradeId] or 0`; if `level >= def.MaxLevel` → `MAX_LEVEL`.
  7. `cost = ComputeCost(upgradeId, level)`; if `session.Cash < cost` → `INSUFFICIENT_CASH`.
  8. Apply: `session.Cash -= cost`; `session.Levels[upgradeId] = level + 1`; recompute `IncomePerSecond`; `session.Dirty = true`; `session.Revision += 1`.
  9. Update leaderstats; `SyncState:FireClient(player, BuildStatePayload(session))`.
  10. Return:

```luau
{
	ok = true,
	upgradeId = upgradeId,
	level = level + 1,
	cost = cost,
	cash = session.Cash,
	levels = Copy(session.Levels),
	incomePerSecond = session.IncomePerSecond,  -- rounded to 2 decimals
	revision = session.Revision,
}
{ ok = false, code = "NOT_LOADED" | "RATE_LIMITED" | "BUSY" | "INVALID_REQUEST" | "UNKNOWN_UPGRADE" | "MAX_LEVEL" | "INSUFFICIENT_CASH" | "INTERNAL_ERROR" }
```

- The client never sends cost, level, cash or quantity. All four are derived server-side from `TycoonConfig` and the session. No saving happens in this handler; the change is picked up by autosave or `PlayerRemoving`.

### 6.5 `PrestigeReset` (RemoteFunction)

- Signature: `PrestigeReset:InvokeServer()` — takes no arguments; any arguments are ignored.
- Rate limit: bucket `PrestigeReset`, capacity 2, refill 1 token/sec; in addition, `os.clock() - session.LastPrestigeAt >= TycoonConfig.Prestige.CooldownSeconds` must hold.
- Handler algorithm:
  1. `session = sessions[player]`; if none or not `session.Loaded` → `NOT_LOADED`.
  2. Consume a token from the `PrestigeReset` bucket; empty → `RATE_LIMITED`.
  3. If `session.PrestigeInFlight` → `BUSY`.
  4. If `os.clock() - session.LastPrestigeAt < Prestige.CooldownSeconds` → `COOLDOWN`.
  5. Required cash is exactly `TycoonConfig.Prestige.CashRequirement` (does not scale with prestige count). If `session.Cash < requiredCash` → `INSUFFICIENT_CASH`.
  6. `session.PrestigeInFlight = true`.
  7. Snapshot `{ Cash, Levels = Copy(session.Levels), PrestigeCount, PrestigeMultiplier, IncomeRemainder, IncomePerSecond, Revision }`.
  8. Mutate: `PrestigeCount += 1`; `PrestigeMultiplier = ComputePrestigeMultiplier(PrestigeCount)`; `Cash = 0`; `IncomeRemainder = 0`; if `Prestige.ResetLevels` then `Levels = DefaultLevels()`; recompute `IncomePerSecond`; `Dirty = true`; `Revision += 1`.
  9. `saved = SaveAsync(session)` (yields — the `PrestigeInFlight` guard is what makes the yield safe).
  10. If `not saved`: restore every snapshot field exactly (including `Revision` and `IncomePerSecond`), leave `Dirty = true`, set `PrestigeInFlight = false`, return `{ ok = false, code = "SAVE_FAILED" }`.
  11. If saved: `LastPrestigeAt = os.clock()`; `Dirty = false` (already set by `SaveAsync`); `PrestigeInFlight = false`; update leaderstats; `SyncState:FireClient(player, BuildStatePayload(session))`; return success.
  12. `PrestigeInFlight` is always cleared before returning, on every path (use a single exit point or a `finally`-style helper around the pcall-protected body).
- Return shapes:

```luau
{
	ok = true,
	prestigeCount = session.PrestigeCount,
	prestigeMultiplier = session.PrestigeMultiplier,
	cash = session.Cash,             -- 0
	levels = Copy(session.Levels),
	incomePerSecond = session.IncomePerSecond,
	revision = session.Revision,
}
{ ok = false, code = "NOT_LOADED" | "RATE_LIMITED" | "BUSY" | "COOLDOWN" | "INSUFFICIENT_CASH" | "SAVE_FAILED" | "INTERNAL_ERROR" }
```

### 6.6 Rate limiter (shared implementation)

Token bucket per session per remote name, stored in `session.Buckets[remoteName]`:

- Initial state `{ tokens = capacity, last = os.clock() }`.
- On each attempt: `tokens = math.min(capacity, tokens + (os.clock() - last) * refillPerSecond)`; `last = os.clock()`; if `tokens < 1` → reject, else `tokens -= 1` and allow.
- Purely in-memory, never persisted, no yielding. Capacities: `BuyUpgrade` 10 (10/s), `PrestigeReset` 2 (1/s), `GetState` 2 (1/s).

---

## 7. Lifecycle

### 7.1 `TycoonServer.Start()` — order is fixed

1. Validate `TycoonConfig` (§1); on failure, `error()` and stop.
2. Build `ReplicatedStorage.Remotes` and its four instances (§6).
3. Assign `OnServerInvoke` for `GetState`, `BuyUpgrade`, `PrestigeReset`.
4. Connect `Players.PlayerAdded` and `Players.PlayerRemoving`.
5. Connect `game:BindToClose` (§4.2).
6. Start the autosave loop and the 1-second passive income loop (§5).
7. Handle players already present (`Players:GetPlayers()`, relevant in Studio play-solo restarts) through the same join path.

`Start()` returns immediately; it must not yield. It is called exactly once from `src/server/init.server.luau`:

```luau
local TycoonServer = require(script.TycoonServer)
TycoonServer.Start()
```

### 7.2 Join (`PlayerAdded`)

1. Ignore if a session already exists for the player.
2. Load via §4.1. On failure, kick and return.
3. Create `NewSession(player.UserId, document)`; store in `sessions[player]`.
4. Create `leaderstats` folder with an `IntValue` named `Cash` set to `session.Cash`; keep the reference in `session.LeaderstatsCash`.
5. `SyncState:FireClient(player, BuildStatePayload(session))`.

### 7.3 Leave (`PlayerRemoving`)

1. Look up the session; if none, return.
2. `task.spawn` a final `SaveAsync(session)`; on completion remove `sessions[player]` (whether the save succeeded or not — the player is gone and cannot retry; the warn from `SaveAsync` is the record).
3. Requests arriving after the session is removed return `NOT_LOADED`.

---

## 8. Trust boundary / client contract

- The client sends only: nothing (`GetState`, `PrestigeReset`) or one validated `upgradeId` string (`BuyUpgrade`).
- The client may read `TycoonConfig` from `ReplicatedStorage.Shared` to render costs and previews, using the same `ComputeCost` formula; every figure the server sends in a result or payload is authoritative and replaces any local prediction.
- The client displays all large numbers through `NumberFormat.Abbreviate`; it never parses the formatted strings back.
- `leaderstats.Cash` is a convenience mirror only; nothing in the server reads it.

---

## 9. Acceptance checklist

1. A fresh player joins → gets `Cash = 0`, every upgrade id at level 0, `PrestigeMultiplier = 1`, `leaderstats.Cash` present, and one `SyncState` within the next second carrying `Cash = 0`.
2. With `IncomePerSecond > 0`, `Cash` increases by whole units at `IncomePerSecond × dt`; two consecutive ticks 1 second apart with no other activity show a `Cash` delta of `floor` of the income plus any carried remainder; `Revision` increments only on ticks that raised `Cash`.
3. `BuyUpgrade("Bogus")` → `UNKNOWN_UPGRADE`; `BuyUpgrade(5)` / `BuyUpgrade({})` / `BuyUpgrade("")` / `BuyUpgrade("a b")` → `INVALID_REQUEST`; none of them change `Cash`, `Levels` or `Revision`.
4. `BuyUpgrade` at exactly `cost` leaves `Cash = 0` and level + 1; at `cost - 1` → `INSUFFICIENT_CASH` with no mutation; at `MaxLevel` → `MAX_LEVEL` — and the successful purchase fires exactly one `SyncState` and one return value with matching `revision`.
5. Calling `BuyUpgrade` 11 times in the same millisecond yields 10 processed responses and one `RATE_LIMITED`, with at most 10 purchases applied.
6. `PrestigeReset` below `CashRequirement` → `INSUFFICIENT_CASH`, state unchanged, `Revision` unchanged; at or above → `Cash = 0`, `PrestigeCount + 1`, `PrestigeMultiplier = 1 + count × MultiplierPerPrestige`, levels reset to 0 when `ResetLevels` is true, saved before the return.
7. A second `PrestigeReset` immediately after a successful one → `COOLDOWN` until `CooldownSeconds` have passed.
8. With the DataStore forced to error on write, `PrestigeReset` returns `SAVE_FAILED` and every field (`Cash`, `Levels`, `PrestigeCount`, `PrestigeMultiplier`, `IncomeRemainder`, `IncomePerSecond`, `Revision`) equals its pre-call value.
9. Kill the server (`BindToClose` path): rejoining restores the same `Cash`, `Levels`, `PrestigeCount`; a stored document with a negative `Cash`, an out-of-range level, an unknown upgrade id, or a string `PrestigeCount` is repaired on load to valid values without erroring.
10. `NumberFormat` is not required anywhere in `src/server/`; `TycoonServer.luau` contains no hard-coded upgrade ids, costs, or prestige numbers — only values read from `TycoonConfig`.
11. `PrestigeReset` invoked concurrently twice: one returns `BUSY`, one completes; the completed one's saved document matches its returned `prestigeCount`.
