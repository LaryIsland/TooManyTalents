local addonName, ns = ...

-- Names of things in the addon players see or click are marked {like this} in Locales, and shown in a colour of
-- their own: Blizzard's for links and terms in its own text. Done once every locale file has loaded.
ns.NAME_COLOR = "ff71d5ff"
for key, text in pairs(ns.L) do
	if type(text) == "string" and text:find("{", 1, true) then
		rawset(ns.L, key, (text:gsub("{(.-)}", "|c" .. ns.NAME_COLOR .. "%1|r")))
	end
end

-- Config -3: the sandbox the game uses to show talent links. Templates are shown in it.
ns.VIEW_CONFIG_ID = Constants.TraitConsts.VIEW_TRAIT_CONFIG_ID

-- One spec per class (Blizzard_PlayerSpells/Camelot/ClassTalents/Blizzard_ClassTalentUtil.lua).
ns.SPEC_BY_CLASS = {
	MAGE = 1482,
	DRUID = 1484,
	HUNTER = 1485,
	PALADIN = 1486,
	PRIEST = 1487,
	ROGUE = 1488,
	SHAMAN = 1489,
	WARLOCK = 1490,
	WARRIOR = 1491,
}

ns.PLAYER_CLASS = select(2, UnitClass("player"))

function ns.MaxLevel()
	return GetMaxLevelForPlayerExpansion()
end

function ns.SpecForClass(class)
	if class == ns.PLAYER_CLASS then
		local specID = PlayerUtil.GetCurrentSpecID()
		if specID then return specID end
	end
	return ns.SPEC_BY_CLASS[class]
end

-- Your active spec group (1 without dual spec).
function ns.ActiveSpecGroup()
	return C_SpecializationInfo.GetActiveSpecGroup() or 1
end

function ns.ClassName(class)
	return LOCALIZED_CLASS_NAMES_MALE[class] or class
end

function ns.ClassColoredName(class)
	local color = C_ClassColor.GetClassColor(class)
	local name = ns.ClassName(class)
	return color and color:WrapTextInColorCode(name) or name
end

-- The player's class first, then the rest by name.
function ns.ClassesInMenuOrder()
	local others = {}
	for class in pairs(ns.SPEC_BY_CLASS) do
		if class ~= ns.PLAYER_CLASS then
			others[#others + 1] = class
		end
	end
	table.sort(others, function(a, b) return ns.ClassName(a) < ns.ClassName(b) end)
	if ns.SPEC_BY_CLASS[ns.PLAYER_CLASS] then
		table.insert(others, 1, ns.PLAYER_CLASS)
	end
	return others
end

-- Chat output has no addon prefix, so it's easy to skim.
function ns.Print(text, ...)
	if select("#", ...) > 0 then
		text = text:format(...)
	end
	DEFAULT_CHAT_FRAME:AddMessage(text)
end

-- Events ------------------------------------------------------------------------------------------------------------

local handlers = {}
local eventFrame = CreateFrame("Frame")
eventFrame:SetScript("OnEvent", function(_, event, ...)
	for _, handler in ipairs(handlers[event]) do
		handler(...)
	end
end)

function ns.On(event, handler)
	if not handlers[event] then
		handlers[event] = {}
		eventFrame:RegisterEvent(event)
	end
	table.insert(handlers[event], handler)
end

-- Saved data --------------------------------------------------------------------------------------------------------

-- The options, kept in AceDB profiles (UI/Options.lua). All off, so the window looks like Blizzard's unless chosen.
local DEFAULTS = {
	oldIcons = false,
	oldPoints = false,
	oldArrows = false,
	hideBottomBar = false,
	hideSearch = false,
	pointsInTabRow = false,
	templateLevel = false,
}

-- Templates, the window's position and the two layout sliders are account-wide.
-- templates[class][name] = { class, name, ranks = { [nodeID] = rank }, choices = { [nodeID] = entryID }, targets }
-- treeGap and talentSpacing are percentages of Blizzard's spacing, 100 being Blizzard's own.
ns.On("ADDON_LOADED", function(name)
	if name ~= addonName then return end
	local db = LibStub("AceDB-3.0"):New("TooManyTalentsDB", {
		profile = DEFAULTS,
		global = { templates = {}, window = {}, treeGap = 100, talentSpacing = 100 },
	}, true)
	ns.saved = db.global
	ns.settings = db.profile
	for _, event in ipairs({ "OnProfileChanged", "OnProfileCopied", "OnProfileReset" }) do
		db.RegisterCallback(ns, event, function()
			ns.settings = db.profile
			if ns.frame then ns.frame:ApplySettings() end
		end)
	end
end)

-- Opening -----------------------------------------------------------------------------------------------------------

-- The window is built the first time it's opened, not in the loading screen. An error in its OnLoad goes to the error
-- handler rather than out of CreateFrame, so a build counts only if both OnLoads ran to their end (they set
-- tmtLoaded). If it fails out of combat, it isn't tried again this session: Blizzard's window is used, and chat says
-- so once. A failure in combat is retried (see Build).
local buildFailed

local function Build()
	if ns.frame then return true end
	if buildFailed then return false end
	local inCombat = InCombatLockdown()
	local ok, window = pcall(CreateFrame, "Frame", "TooManyTalentsFrame", UIParent, "TooManyTalentsWindowTemplate")
	local talents = ok and window and window.TalentsFrame
	if type(talents) == "table" and window.tmtLoaded and talents.tmtLoaded then
		ns.frame = talents
		tinsert(UISpecialFrames, "TooManyTalentsFrame")
		window:HookScript("OnHide", ns.OnWindowHidden)
		return true
	end
	if ok and window then window:Hide() end
	-- In combat the cause may be combat itself (something protected), so it isn't held against the window: it's tried
	-- again the next time it's needed. Out of combat the failure is the window's own and would repeat every time.
	if inCombat then return false end
	buildFailed = true
	ns.Print(ns.L.WINDOW_FAILED)
	-- A game update that changed what the window is built on (UI/Contract.lua): say what, for a bug report.
	if ns.contractMissing then
		ns.Print(ns.L.WINDOW_FAILED_MISSING, table.concat(ns.contractMissing, ", "))
	end
	return false
end

-- Our window, or nil if it can't be built.
function ns.GetFrame()
	Build()
	return ns.frame
end

-- Whether our window can open on a class's talents (yours if nil): built, and the class's tree readable. Asked before
-- Blizzard's window is touched, so when ours can't open Blizzard's simply opens or stays, and
-- nothing is hidden for a window that then doesn't come.
function ns.CanOpen(class)
	if ns.BlizzardShowsOthers() then return false end
	if not Build() then return false end
	local ok, model = pcall(ns.Tree.Get, class or ns.PLAYER_CLASS)
	return ok and model ~= nil
end

function ns.Toggle()
	local frame = ns.GetFrame()
	if not frame then return end
	local window = frame:GetParent()
	if not window:IsShown() and ns.BlizzardShowsOthers() then return end
	window:SetShown(not window:IsShown())
end

-- Whether Blizzard's window is showing someone else's build: Inspect Talents or a talent link, opened in combat
-- (Blizzard's window can't be hidden then) or one we couldn't read. Ours stays shut until Blizzard's closes: opening it
-- could load the view config under Blizzard's window, the action bar taint OpenBuildInOurs avoids. Showing it from the
-- talent key in combat gives the game's "not in combat" message. (Its own window, when it opens, closes ours: it's a
-- center panel.)
function ns.BlizzardShowsOthers()
	local blizzard = PlayerSpellsFrame
	if not (blizzard and blizzard:IsShown() and blizzard.IsInspecting) then return false end
	return blizzard:IsInspecting() and true or false
end

-- When our window last closed. On Forever, Blizzard's talent window is a "center" UI panel
-- (Camelot Blizzard_PlayerSpellsFrame.lua AreaAttributeForTab), and showing one closes every UISpecialFrames window,
-- ours included (UIParentPanelManager.lua: CloseWindows, CloseSpecialWindows), before the hooks below run. GetTime()
-- is the same all through one frame, so a window closed at this GetTime() was closed by the same click.
local windowHiddenAt

function ns.OnWindowHidden()
	windowHiddenAt = GetTime()
end

-- The window's own sounds, as Blizzard's window plays them (UI/Frame.lua OnShow/OnHide). Quiet while ns.quietOpen is
-- set; the close sound's handle is kept so ShowAfterBlizzard can stop it.
local closeSoundHandle

function ns.WindowSound(shown)
	if shown then
		if not ns.quietOpen then
			local _, handle = PlaySound(SOUNDKIT.UI_CLASS_TALENT_OPEN_WINDOW)
			--@do-not-package@
			if ns.SoundStep then ns.SoundStep("our open sound", handle) end
			--@end-do-not-package@
		end
	else
		local _, handle = PlaySound(SOUNDKIT.UI_CLASS_TALENT_CLOSE_WINDOW)
		closeSoundHandle = handle
		--@do-not-package@
		if ns.SoundStep then ns.SoundStep("our close sound", handle) end
		--@end-do-not-package@
	end
end

-- Whether Blizzard's talent window was up as of the last frame, read by our own frame's OnUpdate. Nothing of Blizzard's
-- notes its opening for us: its XML OnShow script binds the method at load, so a post-hook on the method never runs
-- (sound probe, 10 Dec), and a script hook on Blizzard's window is what we stay off.
local blizzardShownLastFrame = false
CreateFrame("Frame"):SetScript("OnUpdate", function()
	blizzardShownLastFrame = PlayerSpellsFrame ~= nil and PlayerSpellsFrame:IsShown()
end)

-- After one of the hooks below has hidden Blizzard's window again: its sounds (its OnShow and OnHide play them
-- unconditionally) are the last ones started, so they're stopped. That's its close sound, and its open sound only if it
-- opened in this same moment: it didn't if it was already open (on the spellbook, say), as ShowUIPanel then returns
-- early. Sound handles are consecutive numbers, and a sound stopped in the frame it started is never heard (both
-- confirmed in game); the current handle comes from a sound played and stopped at once.
local function StopBlizzardSounds()
	local count = blizzardShownLastFrame and 1 or 2
	local _, handle = PlaySound(SOUNDKIT.UI_CLASS_TALENT_OPEN_WINDOW)
	if type(handle) ~= "number" then return end
	StopSound(handle)
	--@do-not-package@
	if ns.SoundStep then
		ns.SoundStep("stopping " .. count, handle, "shownLastFrame=" .. tostring(blizzardShownLastFrame))
	end
	--@end-do-not-package@
	for previous = handle - count, handle - 1 do
		if C_Sound.IsPlaying(previous) then StopSound(previous) end
	end
	--@do-not-package@
	if ns.SoundStep then ns.SoundStep("stopped", handle) end
	--@end-do-not-package@
end

-- Set while an inspect that waited opens ours: Blizzard's window opened frames earlier, and its open sound was heard.
local blizzardOpenHeard

-- Shows ours after a hook below has hidden Blizzard's window again (Blizzard's sounds stopped): with its own open
-- sound, or with none if Blizzard's opening had just closed it (Inspect Talents or a link with ours open: to the
-- player it never closed, so its close sound is stopped too) or Blizzard's open sound was already heard.
local function ShowAfterBlizzard(window)
	StopBlizzardSounds()
	if windowHiddenAt == GetTime() or blizzardOpenHeard then
		if closeSoundHandle and C_Sound.IsPlaying(closeSoundHandle) then StopSound(closeSoundHandle) end
		ns.quietOpen = true
		window:Show()
		ns.quietOpen = nil
	else
		window:Show()
	end
	--@do-not-package@
	if ns.SoundStep then
		ns.SoundStep("shown", nil, ("hiddenNow=%s openHeard=%s"):format(tostring(windowHiddenAt == GetTime()),
			tostring(blizzardOpenHeard)))
	end
	--@end-do-not-package@
end

--@do-not-package@
-- Dev build only: ns.TaintStep checks Blizzard's window for our taint after each step (TaintProbe.lua). This and every
-- Step call are in do-not-package blocks, so the packager strips them from releases.
local function Step(label)
	if ns.TaintStep then ns.TaintStep(label) end
end
--@end-do-not-package@

-- Anything that opens Blizzard's talents through TogglePlayerSpellsFrame (other addons, macros) opens ours in place of
-- Blizzard's; the talent key and micro button go straight to ours (below). This runs after
-- Blizzard's own toggle, so Blizzard's code stays untainted. In combat Blizzard's window is left alone, as hiding a UI
-- panel then isn't safe. Opening someone else's talents is too.
local function AfterBlizzardToggle(suggestedTab, inspectUnit)
	if inspectUnit or suggestedTab ~= PlayerSpellsUtil.FrameTabs.ClassTalents or InCombatLockdown() then return end
	if not ns.CanOpen() then return end
	local blizzard = PlayerSpellsFrame
	local blizzardShown = blizzard and blizzard:IsShown() and blizzard:IsFrameTabActive(suggestedTab)
	if blizzardShown then
		--@do-not-package@
		Step("toggle hook: before HideUIPanel")
		--@end-do-not-package@
		HideUIPanel(blizzard)
		--@do-not-package@
		Step("toggle hook: after HideUIPanel")
		--@end-do-not-package@
		-- Blizzard's opening just closed ours if it was open (above): then the call was to close it, so it stays
		-- closed, with its own close sound. Toggling here would reopen it.
		if windowHiddenAt == GetTime() then
			StopBlizzardSounds()
		else
			ShowAfterBlizzard(ns.GetFrame():GetParent())
		end
	elseif not (blizzard and blizzard:IsShown()) then
		-- Blizzard refused to open (below the talent level), or it was open and this toggle closed it while ours
		-- was showing. Either way, toggle ours.
		ns.Toggle()
	end
end

-- Someone else's talents, in two steps (see OpenBuildInOurs). First what they've bought, read from the inspect config
-- alone (config -1) while Blizzard's window still shows it, not through the class's tree model. Nil if it can't be read.
local INSPECT_CONFIG_ID = Constants.TraitConsts.INSPECT_TRAIT_CONFIG_ID

function ns.SnapshotInspected(unit)
	local _, class = UnitClass(unit)
	local name = GetUnitName(unit, true)
	if not canaccessvalue(class) or not canaccessvalue(name) then return end
	if not class or not ns.SPEC_BY_CLASS[class] or not name or name == "" then return end
	-- Below the first talent level they can have no talents, so there's nothing to read or wait for: an empty build,
	-- marked so the wait below doesn't take it for talents not arrived yet.
	local level = UnitLevel(unit)
	if canaccessvalue(level) and level and level > 0 and level < ns.FIRST_TALENT_LEVEL then
		return { class = class, name = name, bought = {}, unspent = 0, noTalents = true }
	end
	if not C_Traits.HasValidInspectData() then return end
	local treeID = C_ClassTalents.GetTraitTreeForSpec(ns.SpecForClass(class))
	if not treeID then return end
	local bought = {}
	for _, nodeID in ipairs(C_Traits.GetTreeNodes(treeID) or {}) do
		local info = C_Traits.GetNodeInfo(INSPECT_CONFIG_ID, nodeID)
		local rank = info and info.ranksPurchased or 0
		if rank > 0 then bought[nodeID] = info end
	end
	-- Their own unspent points, as Blizzard's inspect view shows them, not the level cap's.
	local currencies = C_Traits.GetTreeCurrencyInfo(INSPECT_CONFIG_ID, treeID, false)
	local unspent = currencies and currencies[1] and currencies[1].quantity
	return { class = class, name = name, bought = bought, unspent = unspent }
end

-- Then, once Blizzard's window has gone, the build shaped like a template but never saved, with `inspected` set so the
-- window shows it read-only: the ranks the class's tree model knows, as Templates.ReadConfig reads yours. Nil if the
-- class's tree can't be read.
function ns.ReadInspected(snapshot)
	local model = ns.Tree.Get(snapshot.class)
	if not model then return end
	local ranks, choices = ns.Templates.ReadRanks(model, function(nodeID) return snapshot.bought[nodeID] end)
	return { class = snapshot.class, name = snapshot.name, ranks = ranks, choices = choices, unspent = snapshot.unspent,
		inspected = true }
end

-- A talent link's build: the link's options are "specID:level:string", the string in Blizzard's loadout format,
-- read with Blizzard's own reader (Blizzard_ClassTalentImportExport.lua ReadLoadoutHeader, ReadLoadoutContent: a few
-- bits per node, in C_Traits.GetTreeNodes order). Shaped like Inspect's snapshot, with the points the link's level
-- would leave unspent. Nil if it can't be read (another serialisation version, a spec we don't know, a bad string).
local CLASS_BY_SPEC = {}
for class, specID in pairs(ns.SPEC_BY_CLASS) do CLASS_BY_SPEC[specID] = class end

-- A link's header, read without the view config: its class and level, and the stream left just past the header. Nil
-- if it isn't a link we can read.
local function ReadLinkHeader(linkOptions)
	local reader, export = ClassTalentImportExportMixin, ExportUtil
	if not (reader and reader.ReadLoadoutHeader and reader.ReadLoadoutContent and export and export.MakeImportDataStream) then
		return
	end
	local level, importText = (linkOptions or ""):match("^[^:]*:([^:]*):([^:]*)$")
	level = tonumber(level)
	if not level or not importText or importText == "" then return end
	local ok, stream = pcall(export.MakeImportDataStream, importText)
	if not ok or not stream then return end
	local valid, version, specID
	ok, valid, version, specID = pcall(reader.ReadLoadoutHeader, reader, stream)
	if not ok or not valid or version ~= C_Traits.GetLoadoutSerializationVersion() then return end
	local class = CLASS_BY_SPEC[specID]
	if not class then return end
	return class, level, stream
end

-- The link's options if it looks readable, from its header alone (see OpenBuildInOurs); nil if not.
function ns.LinkReadable(linkOptions)
	if ReadLinkHeader(linkOptions) then return linkOptions end
end

function ns.ReadLink(linkOptions)
	local reader = ClassTalentImportExportMixin
	local class, level, stream = ReadLinkHeader(linkOptions)
	if not class then return end
	local model = ns.Tree.Get(class)
	if not model then return end
	local ok, content = pcall(reader.ReadLoadoutContent, reader, stream, model.treeID)
	if not ok or type(content) ~= "table" then return end
	local nodeIDs = C_Traits.GetTreeNodes(model.treeID) or {}
	local ranks, choices, spent = {}, {}, 0
	for index, result in ipairs(content) do
		local nodeID = nodeIDs[index]
		local node = nodeID and model.nodes[nodeID]
		-- Granted talents come free; only bought ranks are part of a build.
		if node and result.isNodeSelected and not result.isNodeGranted then
			local rank = result.isPartiallyRanked and math.min(result.partialRanksPurchased or 0, node.maxRanks) or node.maxRanks
			if rank > 0 then
				ranks[nodeID] = rank
				spent = spent + rank
				if result.isChoiceNode then choices[nodeID] = node.entryIDs[result.choiceNodeSelection] end
			end
		end
	end
	-- The points at the link's level: one a level from the first talent level to the cap.
	local atLevel = math.max(0, model.cap - (ns.MaxLevel() - math.min(level, ns.MaxLevel())))
	return {
		class = class, name = ns.L.LINKED_BUILD_NAME:format(ns.ClassName(class)), ranks = ranks, choices = choices,
		unspent = math.max(0, atLevel - spent), inspected = true,
	}
end

-- Inspect Talents and talent links open Blizzard's window on someone else's build; these run after it and open ours on
-- that build in its place. In combat, a Blizzard window that did open stays (hiding a UI panel then isn't safe). If
-- Blizzard's was refused (its ShowUIPanel needs secure code in combat), ours opens on the build instead: ours isn't a
-- UI panel, so Show works then, as for the talent key.
-- Nothing that can load the view config runs while Blizzard's window is up: reading the build through the class's tree
-- (Tree.Get, the first time a class is read) does, and with Blizzard's window on that tree (a link shows through the
-- view config itself; Inspect on the same class's tree, 29 Nov) Blizzard's window rebuilds itself inside our call.
-- Closing it afterwards carries that taint into every action bar (its OnHide reads the rebuilt state, then writes the
-- bars' showAllButtons), so a bar changing in combat later is blocked (BugGrabber and in-game probes, 18 and 29 Nov).
-- So `prepare` reads what it can without the view config (nil if the build can't be read: Blizzard's window stays),
-- our window is built (it touches no config; if it can't be, Blizzard's stays), Blizzard's is closed, and only then is
-- the build read through the tree; if it then can't be shown, `failed` (the game's error message) says so, as
-- Blizzard's window has gone.
local function OpenBuildInOurs(prepare, read, failed, ...)
	--@do-not-package@
	Step("open build: start")
	--@end-do-not-package@
	local blizzard = PlayerSpellsFrame
	local blizzardShown = blizzard and blizzard:IsShown()
	if blizzardShown and InCombatLockdown() then return end
	local prepared = prepare(...)
	--@do-not-package@
	Step("open build: after prepare")
	--@end-do-not-package@
	if not prepared or not ns.GetFrame() then return end
	--@do-not-package@
	Step("open build: after GetFrame")
	--@end-do-not-package@
	if blizzardShown then
		HideUIPanel(blizzard)
		--@do-not-package@
		Step("open build: after HideUIPanel")
		--@end-do-not-package@
	end
	-- Blizzard's window has gone by now, so an error reading the build still ends in the message, and is reported.
	local ok, build = pcall(read, prepared)
	--@do-not-package@
	Step("open build: after read")
	--@end-do-not-package@
	if not ok then
		geterrorhandler()(build)
		build = nil
	end
	if not build or not ns.CanOpen(build.class) then
		if blizzardShown then UIErrorsFrame:AddExternalErrorMessage(failed) end
		return
	end
	local window = ns.GetFrame():GetParent()
	-- Opening, the window shows the build in place of its last screen (Frame:OnShow), so the tree loads once.
	ns.openingBuild = build
	if blizzardShown then
		ShowAfterBlizzard(window)
	else
		window:Show()
	end
	-- Already open (no OnShow): shown in place.
	if ns.openingBuild then
		ns.openingBuild = nil
		ns.GetFrame():ShowTemplate(build)
	end
	--@do-not-package@
	Step("open build: after show")
	--@end-do-not-package@
end

-- Inspect Talents (right-click a player, Interact) waits for the inspect data, then calls
-- PlayerSpellsUtil.OpenToClassTalentsTab(unit); the build is read while the inspect data is still there.
-- On Forever that INSPECT_READY can come before their talents do: Blizzard's window first shows whatever the inspect
-- config last held (nothing on the first inspect of a session, the last player inspected after that) and reloads when
-- the talents arrive with a later INSPECT_READY (Camelot Blizzard_ClassTalentsFrame.lua OnEvent). Hiding Blizzard's
-- window ends the inspect (PlayerSpellsFrame OnHide, ClearInspectPlayer), so nothing more would come. So when the
-- inspect config doesn't look like theirs yet, ours waits, with Blizzard's window kept (ours stays shut behind it,
-- ns.BlizzardShowsOthers): on their INSPECT_READY and every INSPECT_POLL seconds it looks again, and after INSPECT_WAIT
-- it reads the build as it is. Someone else's INSPECT_READY first (another addon inspecting in the background) means
-- the inspect config now holds their talents, so it gives up and leaves it to Blizzard's window.
local INSPECT_POLL, INSPECT_WAIT = 0.1, 3
local lastInspect -- { guid, fingerprint }: whose build was last read, and what it was
local pendingInspect -- { unit, guid, blizzardShown }: the inspect being waited for

local function Fingerprint(snapshot)
	local parts = {}
	for nodeID, info in pairs(snapshot.bought) do
		local entry = info.activeEntry and info.activeEntry.entryID
		parts[#parts + 1] = nodeID .. ":" .. (info.ranksPurchased or 0) .. ":" .. tostring(entry)
	end
	table.sort(parts)
	return table.concat(parts, ",") .. "/" .. tostring(snapshot.unspent)
end

-- `snapshot` is the one InspectArrived just read, if any, so it isn't read twice.
local function PrepareInspected(unit, snapshot)
	snapshot = snapshot or ns.SnapshotInspected(unit)
	if snapshot then
		local guid = UnitGUID(unit)
		lastInspect = { guid = canaccessvalue(guid) and guid or nil, fingerprint = Fingerprint(snapshot) }
	end
	return snapshot
end

local function OpenInspected(unit, snapshot)
	OpenBuildInOurs(PrepareInspected, ns.ReadInspected, ns.L.INSPECT_FAILED, unit, snapshot)
end

-- Whether the inspect config holds their talents: no inspect data, nothing bought (a tree that isn't their class's
-- reads empty), or exactly the build last read for someone else means not yet. A build that can't be read for
-- another reason (a secret name, a class we don't know) won't change by waiting, so it counts as arrived, as does a
-- player below the first talent level (nothing to arrive). Also returns the snapshot read, when arrived.
local function InspectArrived(unit, guid)
	local snapshot = ns.SnapshotInspected(unit)
	if snapshot and snapshot.noTalents then return true, snapshot end
	if not C_Traits.HasValidInspectData() then return false end
	if not snapshot then return true end
	if not next(snapshot.bought) then return false end
	if lastInspect and lastInspect.guid ~= guid and lastInspect.fingerprint == Fingerprint(snapshot) then return false end
	return true, snapshot
end

-- Whether the inspect waited for is still the one asked for: the same player in that unit, and Blizzard's window (if
-- it opened) still up on them.
local function StillWanted(pending)
	local guid = UnitGUID(pending.unit)
	if not canaccessvalue(guid) or guid ~= pending.guid then return false end
	if not pending.blizzardShown then return true end
	local blizzard = PlayerSpellsFrame
	return blizzard:IsShown() and blizzard.GetInspectUnit ~= nil and blizzard:GetInspectUnit() == pending.unit
end

local function TryPendingInspect(timedOut)
	local pending = pendingInspect
	if not pending then return end
	if not StillWanted(pending) then
		pendingInspect = nil
		return
	end
	local arrived, snapshot = InspectArrived(pending.unit, pending.guid)
	if arrived or timedOut then
		pendingInspect = nil
		blizzardOpenHeard = pending.blizzardShown
		OpenInspected(pending.unit, snapshot)
		blizzardOpenHeard = nil
	end
end

local function AfterBlizzardInspect(inspectUnit)
	--@do-not-package@
	Step("inspect hook: start")
	--@end-do-not-package@
	pendingInspect = nil
	--@do-not-package@
	if ns.SoundNote then
		ns.SoundNote(("inspect hook: InspectFrame shown=%s, ours shown=%s"):format(
			tostring(InspectFrame ~= nil and InspectFrame:IsShown()), tostring(ns.frame ~= nil and ns.frame:IsVisible())))
	end
	--@end-do-not-package@
	if not inspectUnit then return end
	local blizzard = PlayerSpellsFrame
	local blizzardShown = blizzard ~= nil and blizzard:IsShown()
	local guid = UnitGUID(inspectUnit)
	-- In combat Blizzard's window stays anyway (OpenBuildInOurs), and without a readable GUID there's nothing to wait on.
	if (blizzardShown and InCombatLockdown()) or not guid or not canaccessvalue(guid) then
		OpenInspected(inspectUnit)
		return
	end
	local arrived, snapshot = InspectArrived(inspectUnit, guid)
	if arrived then
		OpenInspected(inspectUnit, snapshot)
		return
	end
	local pending = { unit = inspectUnit, guid = guid, blizzardShown = blizzardShown }
	pendingInspect = pending
	--@do-not-package@
	if ns.SoundStep then ns.SoundStep("waiting", nil, "blizzardShown=" .. tostring(blizzardShown)) end
	--@end-do-not-package@
	-- By the clock, not a count of polls: each poll reads their whole tree, and timers only fire on a frame, so 30
	-- polls of 0.1 s took well over 3 s in game (5 to 10 s for a player below level 10, 6 Dec).
	local deadline = GetTime() + INSPECT_WAIT
	local function Poll()
		if pendingInspect ~= pending then return end
		TryPendingInspect(GetTime() >= deadline)
		if pendingInspect == pending then C_Timer.After(INSPECT_POLL, Poll) end
	end
	C_Timer.After(INSPECT_POLL, Poll)
end

ns.On("INSPECT_READY", function(guid)
	-- A secret GUID can't be told apart; the polling still looks.
	if not pendingInspect or not canaccessvalue(guid) then return end
	if guid == pendingInspect.guid then
		TryPendingInspect(false)
	else
		pendingInspect = nil
	end
end)

-- A talent link clicked in chat calls PlayerSpellsUtil.InspectLoadout(linkOptions) (ItemRefHandlers.lua). Blizzard
-- allows one handler per link type, so this is a post-hook too. Its header is read without the view config.
local function AfterBlizzardLink(linkOptions)
	OpenBuildInOurs(ns.LinkReadable, ns.ReadLink, ns.L.LINK_FAILED, linkOptions)
end

ns.On("PLAYER_LOGIN", function()
	if PlayerSpellsUtil and PlayerSpellsUtil.TogglePlayerSpellsFrame then
		hooksecurefunc(PlayerSpellsUtil, "TogglePlayerSpellsFrame", AfterBlizzardToggle)
	end
	if PlayerSpellsUtil and PlayerSpellsUtil.OpenToClassTalentsTab then
		hooksecurefunc(PlayerSpellsUtil, "OpenToClassTalentsTab", AfterBlizzardInspect)
	end
	if PlayerSpellsUtil and PlayerSpellsUtil.InspectLoadout then
		hooksecurefunc(PlayerSpellsUtil, "InspectLoadout", AfterBlizzardLink)
	end
	-- The view config is shared with the game's talent links (Tree.viewHolds): note when it's loaded by
	-- anything but us. Post-hooks on the game's API, so its callers run as before.
	hooksecurefunc(C_ClassTalents, "InitializeViewLoadout", ns.Tree.OnViewLoadedElsewhere)
	hooksecurefunc(C_ClassTalents, "ViewLoadout", ns.Tree.OnViewLoadedElsewhere)
end)

-- The talent key itself: bound (an override binding, as addons' own keys are) to a button that toggles our window, so
-- Blizzard's window never opens and closes behind it (closing ours through the hook above doesn't work: Blizzard's
-- opening closes ours first). The binding stays through combat: a binding may click an addon's own button then, and
-- our window is shown with Show, not Blizzard's panel system, so the key opens ours in combat too, with your talents
-- locked as in Blizzard's panel (Frame:IsLocked). Bindings can't change in combat, so a rebinding made then is picked
-- up when it ends.
local keyButton = CreateFrame("Button", "TooManyTalentsKeyButton", UIParent)
keyButton:Hide()
-- Ours, or Blizzard's when ours can't open, opened from our code, which only happens in that failure. Not in
-- combat: opening Blizzard's panel from addon code then isn't safe, so the game's "not in combat" message instead.
local function KeyToggle()
	local window = ns.frame and ns.frame:GetParent()
	if (window and window:IsShown()) or ns.CanOpen() then
		ns.Toggle()
	elseif InCombatLockdown() then
		UIErrorsFrame:AddExternalErrorMessage(ERR_NOT_IN_COMBAT)
	elseif PlayerSpellsUtil and PlayerSpellsUtil.TogglePlayerSpellsFrame then
		PlayerSpellsUtil.TogglePlayerSpellsFrame(PlayerSpellsUtil.FrameTabs.ClassTalents)
	end
end

-- Acts on the key going down; on the key coming up only if no "down" click arrived for it.
keyButton:RegisterForClicks("AnyDown", "AnyUp")
keyButton:SetScript("OnClick", function(self, _, down)
	if down then
		self.pressed = true
		KeyToggle()
	elseif self.pressed then
		self.pressed = nil
	else
		KeyToggle()
	end
end)

local keyOwner = CreateFrame("Frame")
local armedKeys

local function ArmTalentKey()
	if InCombatLockdown() then return end
	local keys = table.concat({ GetBindingKey("TOGGLETALENTS") }, " ")
	-- Our own override fires UPDATE_BINDINGS too: only re-arm when the player's keys changed.
	if keys == armedKeys then return end
	armedKeys = keys
	ClearOverrideBindings(keyOwner)
	for key in keys:gmatch("%S+") do
		SetOverrideBindingClick(keyOwner, false, key, keyButton:GetName())
	end
end

-- The talents micro button does what the talent key does, so Blizzard's window doesn't open and close first (playing
-- its open and close sounds on top of ours), as it would through the toggle hook above. Its click script is replaced;
-- its tooltip, highlight and alerts stay Blizzard's. That taints only this button's clicks, so Blizzard's toggle is
-- never called from here in combat: as with the key, ours opens then, or the game's "not in combat" message if ours
-- can't. Blizzard's click script (QuickKeybindButtonTemplate's, with PlayerSpellsMicroButtonMixin:OnClick appended,
-- MainMenuBarMicroButtons.xml) still runs in quick keybind mode (out of combat only), where it binds the clicked mouse
-- button and toggles nothing.
local microButton

local function TakeOverMicroButton()
	microButton = TalentMicroButton
	if not microButton then return end
	local blizzardClick = microButton:GetScript("OnClick")
	microButton:SetScript("OnClick", function(self, mouseButton, down)
		if KeybindFrames_InQuickKeybindMode and KeybindFrames_InQuickKeybindMode() then
			if blizzardClick then blizzardClick(self, mouseButton, down) end
			return
		end
		KeyToggle()
		ns.UpdateMicroButton()
	end)
	hooksecurefunc(microButton, "UpdateMicroButton", ns.UpdateMicroButton)
end

-- The micro button looks pressed while our window is open, as it does for Blizzard's
-- (PlayerSpellsMicroButtonMixin:UpdateMicroButton). Blizzard's update only knows its own window, and pressing the
-- button leaves it pressed (its OnMouseDown calls SetPushed, which only Blizzard's window opening or closing put right,
-- and that window doesn't open here), so this runs after Blizzard's update, after a click, and when our window shows or
-- hides (UI/Frame.lua). Left alone while it's disabled (below the talent level), as Blizzard's update disables it.
function ns.UpdateMicroButton()
	if not microButton or not microButton:IsEnabled() then return end
	local window = ns.frame and ns.frame:GetParent()
	if window and window:IsShown() then
		microButton:SetPushed()
	else
		microButton:SetNormal()
	end
end

ns.On("PLAYER_LOGIN", ArmTalentKey)
ns.On("PLAYER_LOGIN", TakeOverMicroButton)
ns.On("UPDATE_BINDINGS", ArmTalentKey)
ns.On("PLAYER_REGEN_ENABLED", ArmTalentKey)
