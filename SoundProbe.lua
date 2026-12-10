-- Dev only, not in the TOC: to use it, add it inside a do-not-package block at the TOC's end (English, as debug
-- tooling isn't translated). Lists, at each step of ours opening over Blizzard's window, which of the last sound
-- handles are still playing, then the same a moment later, so a sound heard twice can be traced to its source.
-- Handles are consecutive numbers, and a sound played and stopped at once is never heard (in-game probe, 18 Nov), so
-- a marker gives the current handle silently. Markers are only played where nothing counts handles afterwards: inside
-- Core.lua's stopping, the handle it already has is used.
-- Results in TooManyTalentsDB.soundProbe (this login in `current`, the one before in `previous`), written on /reload or
-- logout. It only plays and stops its markers and reads C_Sound.IsPlaying.
local _, ns = ...

if not issecurevariable then return end -- the test harness (frame_checks.py switches it off itself)

local probe
local MAX_LINES = 300
local LOOK_BACK = 8
local FOLLOW_UPS = { 0, 0.25, 1 }

local function Marker()
	local _, handle = PlaySound(SOUNDKIT.UI_CLASS_TALENT_OPEN_WINDOW)
	if type(handle) ~= "number" then return end
	StopSound(handle)
	return handle
end

local function Playing(from, to)
	local list = {}
	for handle = from, to do
		if C_Sound.IsPlaying(handle) then list[#list + 1] = handle end
	end
	return table.concat(list, " ")
end

local function Add(line)
	if not probe then return end
	if #probe.lines >= MAX_LINES then table.remove(probe.lines, 1) end
	probe.lines[#probe.lines + 1] = ("%s %.3f%s %s"):format(date("%H:%M:%S"), GetTime(),
		InCombatLockdown() and " combat" or "", line)
end

function ns.SoundNote(text)
	Add(text)
end

-- The last stopping's marker, so the follow-ups look back from it.
local lastStop

-- A step: `handle` is the caller's own marker, else one is played here. Lists the handles before it still playing.
function ns.SoundStep(label, handle, info)
	if not probe then return end
	handle = handle or Marker()
	if not handle then
		Add(label .. " (no handle)")
		return
	end
	if label:find("^stopping") then lastStop = handle end
	Add(("%s marker=%d playing=[%s]%s"):format(label, handle, Playing(handle - LOOK_BACK, handle - 1),
		info and (" " .. info) or ""))
	if label == "shown" then
		local from = (lastStop or handle) - LOOK_BACK
		for _, delay in ipairs(FOLLOW_UPS) do
			C_Timer.After(delay, function()
				local now = Marker()
				if now then Add(("after %.2fs marker=%d playing=[%s]"):format(delay, now, Playing(from, now - 1))) end
			end)
		end
	end
end

ns.On("PLAYER_LOGIN", function()
	local saved = _G.TooManyTalentsDB
	if type(saved) ~= "table" then return end
	saved.soundProbe = saved.soundProbe or {}
	saved.soundProbe.previous = saved.soundProbe.current
	saved.soundProbe.current = { started = date("%Y-%m-%d %H:%M:%S"), lines = {} }
	probe = saved.soundProbe.current
end)

-- What Core.lua's per-frame check of Blizzard's window costs: its body timed over many runs, less an empty loop's.
ns.On("LOADING_SCREEN_DISABLED", function()
	if not probe or probe.checkCost then return end
	local runs, shown = 100000, false
	local start = debugprofilestop()
	for _ = 1, runs do shown = PlayerSpellsFrame ~= nil and PlayerSpellsFrame:IsShown() end
	local body = debugprofilestop() - start
	start = debugprofilestop()
	for _ = 1, runs do shown = false end
	local empty = debugprofilestop() - start
	probe.checkCost = ("%.3f microseconds a frame (%d runs: %.2f ms, empty loop %.2f ms)"):format(
		(body - empty) * 1000 / runs, runs, body, empty)
	Add("check cost: " .. probe.checkCost)
end)
