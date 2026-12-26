--!strict
-- NumberFormat: abbreviates large numbers with shorthand suffixes (1.23K, 4.56M, ...).

local SUFFIXES = { "", "K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No", "Dc" }
local MAX_TIER = #SUFFIXES - 1

local NumberFormat = {}

function NumberFormat.Abbreviate(num: number): string
	if num ~= num then
		return "NaN"
	end

	local negative = num < 0
	local value = math.abs(num)

	if value == math.huge then
		return (if negative then "-" else "") .. "inf"
	end

	if value < 1000 then
		return tostring(math.floor(num))
	end

	local tier = math.floor(math.log(value) / math.log(1000) + 1e-9)
	if tier > MAX_TIER then
		tier = MAX_TIER
	end

	local scaled = value / 1000 ^ tier
	-- Guard against rounding up past the next tier (e.g. 999.996K -> 1000.00K).
	if scaled >= 999.995 and tier < MAX_TIER then
		tier += 1
		scaled = value / 1000 ^ tier
	end

	local sign = if negative then "-" else ""
	return string.format("%s%.2f%s", sign, scaled, SUFFIXES[tier + 1])
end

return NumberFormat
