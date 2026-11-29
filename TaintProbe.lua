-- Dev only (the TOC's do-not-package block; English, as debug tooling isn't translated). Finds what leaves Blizzard's
-- action bars and spells window tainted by us: "MultiBarBottomLeft:ShowBase()" and "StanceButton1:SetShown()" blocked in
-- combat, and the spellbook refusing secret cooldowns (BugGrabber, 26 and 28 Nov). Those stacks start at an event or a
-- key press with none of our code under them, so something of ours tainted a value earlier and Blizzard's code read it
-- later. This finds that value and when it turned tainted.
--   Watch (always on): every second, and just after each event or action logged below, every field of the action bars,
--   their buttons and the spells window is checked with issecurevariable. The first time a field reads tainted it's
--   recorded with the last actions before it. New taint of ours is also said in chat.
--   /tmt taint [label]: a sweep of every Blizzard global table, one level down, for fields we tainted.
-- Results are kept in TooManyTalentsDB.taintProbe (this login in `current`, the one before in `previous`), written on
-- /reload or logout. It only reads (issecurevariable) and post-hooks our own functions and frames.
local addonName, ns = ...

if not issecurevariable then return end -- the test harness

local probe            -- this login's record in the saved variables
local seen = {}        -- "path.key" -> true, once recorded
local recent = {}      -- the last actions and events, oldest first
local watching = false
local MAX_RECENT = 40
local MAX_FINDINGS = 400

local function Stamp()
	return ("%s %.2f%s"):format(date("%H:%M:%S"), GetTime(), InCombatLockdown() and " combat" or "")
end

local function Note(what)
	recent[#recent + 1] = Stamp() .. " " .. what
	if #recent > MAX_RECENT then table.remove(recent, 1) end
end

local function RecentCopy(count)
	local copy = {}
	for i = math.max(1, #recent - count + 1), #recent do copy[#copy + 1] = recent[i] end
	return copy
end

-- Scanning ----------------------------------------------------------------------------------------------------------

local function IsFrame(value)
	return type(rawget(value, 0)) == "userdata"
end

-- Each string key of a table whose variable isn't secure, and who tainted it. Plain tables under it (not frames) are
-- followed `depth` levels down.
local function ScanTable(path, t, out, depth, visited)
	if visited[t] then return end
	visited[t] = true
	pcall(function()
		for key, value in pairs(t) do
			if type(key) == "string" then
				local secure, by = issecurevariable(t, key)
				if not secure then out[#out + 1] = { path .. "." .. key, by or "?" } end
				-- A table another addon put there (SpellActivationOverlay's __sao on every action button) isn't followed.
				local foreign = not secure and by ~= addonName
				if depth > 0 and type(value) == "table" and not IsFrame(value) and not foreign then
					ScanTable(path .. "." .. key, value, out, depth - 1, visited)
				end
			end
		end
	end)
end

local BARS = {
	"MainActionBar", "MultiBarBottomLeft", "MultiBarBottomRight", "MultiBarRight", "MultiBarLeft", "MultiBar5",
	"MultiBar6", "MultiBar7", "StanceBar", "PetActionBar", "PossessActionBar", "OverrideActionBar",
}

local OTHERS = {
	"ActionBarController", "EditModeManagerFrame", "PlayerSpellsFrame", "TalentMicroButton", "SpellbookMicroButton",
	"PlayerSpellsMicroButton", "MicroMenu", "VIEWABLE_ACTION_BAR_PAGES", "PlayerSpellsUtil", "ActionButtonUtil",
	"ClassTalentUtil", "SpellSearchUtil", "C_ClassTalents", "C_SpecializationInfo", "C_Traits",
}

local function LightTargets()
	local list = {}
	local function Add(path, t)
		if type(t) == "table" then list[#list + 1] = { path, t } end
	end
	for _, name in ipairs(BARS) do
		local bar = _G[name]
		Add(name, bar)
		local buttons = type(bar) == "table" and rawget(bar, "actionButtons")
		if type(buttons) == "table" then
			for i, button in pairs(buttons) do Add(("%s.actionButtons[%s]"):format(name, tostring(i)), button) end
		end
	end
	for _, name in ipairs(OTHERS) do Add(name, _G[name]) end
	local spells = PlayerSpellsFrame
	if type(spells) == "table" then
		local book = rawget(spells, "SpellBookFrame")
		Add("PlayerSpellsFrame.SpellBookFrame", book)
		Add("PlayerSpellsFrame.TalentsFrame", rawget(spells, "TalentsFrame"))
		if type(book) == "table" then
			Add("PlayerSpellsFrame.SpellBookFrame.PagedSpellsFrame", rawget(book, "PagedSpellsFrame"))
			local categories = rawget(book, "categoryMixins")
			if type(categories) == "table" then
				for i, category in ipairs(categories) do
					Add(("PlayerSpellsFrame.SpellBookFrame.categoryMixins[%d]"):format(i), category)
				end
			end
		end
	end
	return list
end

-- Every frame under Blizzard's spells window (spell items, talent buttons): too many for every second.
local function DeepTargets()
	local list, count = {}, 0
	local function Walk(path, frame, depth)
		if count > 3000 or depth > 8 then return end
		local ok, children = pcall(function() return { frame:GetChildren() } end)
		if not ok then return end
		for i, child in ipairs(children) do
			count = count + 1
			local name = child.GetName and child:GetName()
			local childPath = name or (path .. "/" .. i)
			list[#list + 1] = { childPath, child }
			Walk(childPath, child, depth + 1)
		end
	end
	if type(PlayerSpellsFrame) == "table" then Walk("PlayerSpellsFrame", PlayerSpellsFrame, 1) end
	return list
end

local function Record(kind, where, by)
	if seen[where] or not probe then return end
	seen[where] = true
	-- Other addons' taint is only counted, with a few examples: on 29 Nov SpellActivationOverlay's fields filled all
	-- 400 findings at login, so nothing of ours could be recorded or said in chat all session.
	if by ~= addonName then
		local other = probe.others[by] or { count = 0, examples = {} }
		probe.others[by] = other
		other.count = other.count + 1
		if #other.examples < 5 then other.examples[#other.examples + 1] = where end
		return
	end
	if kind ~= "baseline" then
		ns.Print("Taint: %s tainted by %s (last: %s)", where, by, recent[#recent] or "nothing logged")
	end
	if #probe.findings >= MAX_FINDINGS then return end
	probe.findings[#probe.findings + 1] = { kind = kind, at = Stamp(), where = where, by = by, recent = RecentCopy(12) }
end

local function Scan(targets, kind, depth)
	local out, visited = {}, {}
	for _, target in ipairs(targets) do ScanTable(target[1], target[2], out, depth, visited) end
	for _, item in ipairs(out) do Record(kind, item[1], item[2]) end
	return #out
end

local function LightScan()
	if watching then Scan(LightTargets(), "new", 1) end
end

local function DeepScan()
	if watching then Scan(DeepTargets(), "new", 1) end
end

local function SoonScan(deep)
	C_Timer.After(0, deep and DeepScan or LightScan)
end

-- What happened (the action log) --------------------------------------------------------------------------------------

local EVENTS = {
	"PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "PLAYER_SPECIALIZATION_CHANGED", "ACTIVE_TALENT_GROUP_CHANGED",
	"ACTIVE_COMBAT_CONFIG_CHANGED", "TRAIT_CONFIG_UPDATED", "TRAIT_CONFIG_LIST_UPDATED", "CONFIG_COMMIT_FAILED",
	"PLAYER_TALENT_UPDATE", "SPELLS_CHANGED", "LEARNED_SPELL_IN_SKILL_LINE", "UPDATE_SHAPESHIFT_FORMS",
	"UPDATE_BONUS_ACTIONBAR", "ACTIONBAR_PAGE_CHANGED", "EDIT_MODE_LAYOUTS_UPDATED", "CURSOR_CHANGED",
	"ACTIONBAR_SHOWGRID", "ACTIONBAR_HIDEGRID",
}
local UNIT_EVENTS = { "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_INTERRUPTED" }

local function Readable(value)
	if canaccessvalue and not canaccessvalue(value) then return "<secret>" end
	return tostring(value)
end

local eventFrame = CreateFrame("Frame")
eventFrame:SetScript("OnEvent", function(_, event, ...)
	if event == "CURSOR_CHANGED" then
		local cursor = GetCursorInfo()
		if not cursor then return end
		Note(event .. " " .. Readable(cursor))
	else
		local first, second = ...
		Note(event .. (first ~= nil and (" " .. Readable(first)) or "") .. (second ~= nil and (" " .. Readable(second)) or ""))
	end
	SoonScan(false)
end)

local function HookFrameMethods(frame)
	if not frame or frame.tmtProbeHooked then return end
	frame.tmtProbeHooked = true
	for _, method in ipairs({ "ActivateShownSpecGroup", "ApplyConfig", "RollbackConfig", "ShowTemplate",
			"ShowPlayerTalents", "ShowLastScreen" }) do
		if type(frame[method]) == "function" then
			hooksecurefunc(frame, method, function() Note("TMT " .. method); SoonScan(false) end)
		end
	end
	local window = frame:GetParent()
	window:HookScript("OnShow", function() Note("TMT window shown"); SoonScan(false) end)
	window:HookScript("OnHide", function() Note("TMT window hidden"); SoonScan(false) end)
end

local function HookActions()
	for _, event in ipairs(EVENTS) do pcall(eventFrame.RegisterEvent, eventFrame, event) end
	for _, event in ipairs(UNIT_EVENTS) do pcall(eventFrame.RegisterUnitEvent, eventFrame, event, "player") end

	hooksecurefunc(ns, "GetFrame", function() HookFrameMethods(ns.frame) end)
	HookFrameMethods(ns.frame)
	if ns.Apply then
		hooksecurefunc(ns.Apply, "Start", function() Note("TMT Apply template (asked)"); SoonScan(false) end)
	end
	if PlayerSpellsUtil then
		for _, name in ipairs({ "TogglePlayerSpellsFrame", "ToggleSpellBookFrame", "OpenToClassTalentsTab",
				"InspectLoadout", "OpenToSpellBookTab" }) do
			if type(PlayerSpellsUtil[name]) == "function" then
				hooksecurefunc(PlayerSpellsUtil, name, function(arg) Note("Blizzard " .. name .. " " .. Readable(arg)) end)
			end
		end
	end
	if PlayerSpellsFrame then
		PlayerSpellsFrame:HookScript("OnShow", function() Note("Blizzard spells window shown"); SoonScan(true) end)
		PlayerSpellsFrame:HookScript("OnHide", function() Note("Blizzard spells window hidden"); SoonScan(true) end)
	end
	if TooManyTalentsKeyButton then
		TooManyTalentsKeyButton:HookScript("OnClick", function(_, _, down) Note("talent key " .. (down and "down" or "up")) end)
	end
	if TalentMicroButton then
		TalentMicroButton:HookScript("OnClick", function() Note("talent micro button") end)
	end
end

-- Starting ----------------------------------------------------------------------------------------------------------

ns.On("PLAYER_LOGIN", function()
	local saved = _G.TooManyTalentsDB
	if type(saved) ~= "table" then return end
	saved.taintProbe = saved.taintProbe or {}
	saved.taintProbe.previous = saved.taintProbe.current
	saved.taintProbe.current = { started = date("%Y-%m-%d %H:%M:%S"), findings = {}, others = {}, sweeps = {} }
	probe = saved.taintProbe.current
	HookActions()
	Note("login")
end)

-- What's already tainted once the loading screen goes is the baseline (from loading, before anything was clicked).
ns.On("LOADING_SCREEN_DISABLED", function()
	if watching or not probe then return end
	Scan(LightTargets(), "baseline", 1)
	Scan(DeepTargets(), "baseline", 1)
	watching = true
	C_Timer.NewTicker(1, LightScan)
	ns.Print("Taint probe watching (dev build; /tmt taint for a full sweep)")
end)

-- /tmt taint [label] ------------------------------------------------------------------------------------------------

-- Every global table of Blizzard's (a secure global), one level down, plus every frame under the spells window: the
-- fields tainted by us. Takes a moment, so not in combat.
local function Sweep(label)
	if not probe then return end
	if InCombatLockdown() then ns.Print("Taint sweep: not in combat") return end
	local found, visited = {}, {}
	for name, value in pairs(_G) do
		if type(name) == "string" then
			local secure, by = issecurevariable(name)
			if not secure then
				if by == addonName then found[#found + 1] = "_G." .. name end
			elseif type(value) == "table" and value ~= _G and not visited[value] then
				visited[value] = true
				pcall(function()
					for key in pairs(value) do
						if type(key) == "string" then
							local fieldSecure, fieldBy = issecurevariable(value, key)
							if not fieldSecure and fieldBy == addonName then found[#found + 1] = name .. "." .. key end
						end
					end
				end)
			end
		end
	end
	local deep = {}
	for _, target in ipairs(DeepTargets()) do ScanTable(target[1], target[2], deep, 1, {}) end
	for _, item in ipairs(deep) do
		if item[2] == addonName then found[#found + 1] = item[1] end
	end
	table.sort(found)
	probe.sweeps[#probe.sweeps + 1] = { at = Stamp(), label = label ~= "" and label or nil, found = found,
		recent = RecentCopy(20) }
	ns.Print("Taint sweep: %d field(s) tainted by %s; saved for /reload", #found, addonName)
	for i = 1, math.min(#found, 8) do ns.Print("  %s", found[i]) end
end

ns.DevCommands = ns.DevCommands or {}
ns.DevCommands.taint = Sweep
