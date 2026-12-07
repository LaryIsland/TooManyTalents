local _, ns = ...
local L = ns.L

-- /tmt toggles the window; /tmt options opens it with its options beside it.
SLASH_TOOMANYTALENTS1 = "/tmt"
SLASH_TOOMANYTALENTS2 = "/toomanytalents"
SlashCmdList.TOOMANYTALENTS = function(input)
	local command = strtrim(input or ""):lower()
	if command == "" then
		ns.Toggle()
	elseif command == "options" then
		local frame = ns.GetFrame()
		if not frame or ns.BlizzardShowsOthers() then return end
		frame:GetParent():Show()
		ns.Options.Show(frame)
	else
		--@do-not-package@
		-- Dev-only commands (TaintProbe.lua): "/tmt taint [label]". Stripped from releases by the packager.
		local word, rest = command:match("^(%S+)%s*(.*)$")
		local dev = ns.DevCommands and ns.DevCommands[word]
		if dev then dev(rest) return end
		--@end-do-not-package@
		ns.Print(L.USAGE)
	end
end
