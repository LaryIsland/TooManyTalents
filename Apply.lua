local _, ns = ...
local L = ns.L

-- Applying a template to the player's talents. Only ever adds: buys ranks on the active config
-- in tier order, repeating passes until nothing more can be bought, then commits. If anything can't be bought it rolls
-- back, so nothing changes (Talented/forever.lua:546-617, 676-730).

local Apply = {}
ns.Apply = Apply

-- Blizzard's own backup timer is 6 s (Camelot ClassTalentsFrame.xml); this one only catches a commit that never ends.
local COMMIT_TIMEOUT = 30

local committing, commitTimer

-- Whether a commit is under way. Not called by the addon itself; kept for testing.
function Apply.IsBusy()
	return committing ~= nil
end

local function Unspent(configID, treeID)
	local currencies = C_Traits.GetTreeCurrencyInfo(configID, treeID, true)
	local currency = currencies and currencies[1]
	return currency and currency.quantity or 0
end

-- Short of points, the picks that reach the template's deepest talents soonest. Trees go most template points first.
-- In each, a row gets only what opens the next, talents a later pick needs going first, and the deepest row gets all
-- it wants; then the rest of the tree in tier order.
local function Trim(model, plan, points, spent)
	local wanted, picked = plan.wanted, {}
	local function Take(nodeID, limit)
		local take = math.min(wanted[nodeID] - (picked[nodeID] or 0), points, limit or points)
		if take <= 0 then return 0 end
		picked[nodeID] = (picked[nodeID] or 0) + take
		points = points - take
		return take
	end

	-- Talents that a later one in the template needs, through any chain of arrows.
	local leadsOn = {}
	local function Mark(nodeID)
		local node = model.nodes[nodeID]
		for _, sources in ipairs({ node.required, node.sufficient }) do
			for _, sourceID in ipairs(sources) do
				if model.nodes[sourceID] and not leadsOn[sourceID] then
					leadsOn[sourceID] = true
					Mark(sourceID)
				end
			end
		end
	end
	for nodeID in pairs(wanted) do Mark(nodeID) end

	local perTree, trees = {}, {}
	for nodeID, rank in pairs(plan.template.ranks) do
		local node = model.nodes[nodeID]
		if node then perTree[node.tree] = (perTree[node.tree] or 0) + rank end
	end
	for tree in pairs(model.trees) do trees[#trees + 1] = tree end
	table.sort(trees, function(a, b)
		local pa, pb = perTree[a] or 0, perTree[b] or 0
		if pa ~= pb then return pa > pb end
		return a < b
	end)

	for _, tree in ipairs(trees) do
		local rows, tiers = {}, {}
		for _, nodeID in ipairs(plan.order) do
			local node = model.nodes[nodeID]
			if node.tree == tree then
				if not rows[node.tier] then
					rows[node.tier] = {}
					tiers[#tiers + 1] = node.tier
				end
				table.insert(rows[node.tier], nodeID)
			end
		end

		local inTree = spent[tree]
		for i, tier in ipairs(tiers) do
			if points <= 0 then break end
			for _, nodeID in ipairs(rows[tier]) do
				if leadsOn[nodeID] then inTree = inTree + Take(nodeID) end
			end
			local nextTier = tiers[i + 1]
			if nextTier then
				-- From this row, then the ones above it if this row can't open the next by itself.
				for j = i, 1, -1 do
					for _, nodeID in ipairs(rows[tiers[j]]) do
						if inTree < nextTier then inTree = inTree + Take(nodeID, nextTier - inTree) end
					end
				end
			else
				for _, nodeID in ipairs(rows[tier]) do Take(nodeID) end
			end
		end

		for _, tier in ipairs(tiers) do
			for _, nodeID in ipairs(rows[tier]) do Take(nodeID) end
		end
	end

	-- Run's passes buy in tier order, whatever the order things were picked in.
	local order = {}
	for _, nodeID in ipairs(plan.order) do
		if picked[nodeID] then order[#order + 1] = nodeID end
	end
	plan.order, plan.wanted, plan.total, plan.count = order, picked, plan.count, 0
	for _, take in pairs(picked) do plan.count = plan.count + take end
end

-- Whether the template can be applied now. Returns the plan, or nil and why not and whether that's a real problem
-- (shown in red) rather than just "not now". Short of points, the plan learns what they cover (plan.total is the
-- template's whole count then).
function Apply.Check(model, template)
	if template.class ~= ns.PLAYER_CLASS then return nil end
	if committing then return nil, L.APPLY_BUSY end
	local configID = C_ClassTalents.GetActiveConfigID()
	if not configID then return nil, L.APPLY_CANT_CHANGE end

	-- Before comparing ranks: staged points count as yours, and would read as the template removing them.
	if C_Traits.ConfigHasStagedChanges(configID) then return nil, L.APPLY_UNSAVED end

	local wanted, order, count, fewer, spent = {}, {}, 0, 0, {}
	for _, nodeID in ipairs(model.order) do
		local info = C_Traits.GetNodeInfo(configID, nodeID)
		local current = info and info.ranksPurchased or 0
		local target = template.ranks[nodeID] or 0
		local tree = model.nodes[nodeID].tree
		spent[tree] = (spent[tree] or 0) + current
		if ns.Templates.HasMoreThan(template, nodeID, info) then
			fewer = fewer + 1
		elseif target > current then
			wanted[nodeID] = target - current
			order[#order + 1] = nodeID
			count = count + target - current
		end
	end
	if fewer > 0 then return nil, L.APPLY_WOULD_REMOVE:format(fewer), true end
	if count == 0 then return nil, L.APPLY_NOTHING end

	local canChange, canAdd, changeError = C_ClassTalents.CanChangeTalents()
	if not (canChange or canAdd) then
		return nil, changeError and changeError ~= "" and changeError or L.APPLY_CANT_CHANGE
	end
	local unspent = Unspent(configID, model.treeID)
	if unspent <= 0 then return nil, L.APPLY_NO_POINTS end

	local plan = { configID = configID, wanted = wanted, order = order, count = count, template = template }
	if count > unspent then Trim(model, plan, unspent, spent) end
	return plan
end

local function Finish(message)
	if commitTimer then
		commitTimer:Cancel()
		commitTimer = nil
	end
	committing = nil
	if message then ns.Print(message) end
	if ns.frame then ns.frame:OnApplyFinished() end
end

-- Buys one rank (or the choice) at a time, in passes, so prerequisites and tiers are met in order.
local function Run(plan)
	local configID = plan.configID
	local remaining = plan.count
	local choices = plan.template.choices
	-- Passes over the plan (one rank per talent each) until everything is bought. A pass that spends nothing ends it (a
	-- refused rank, or a choice the game accepted without its rank showing), so there are never more passes than points.
	for _ = 1, plan.count + 1 do
		local before = remaining
		for _, nodeID in ipairs(plan.order) do
			if plan.wanted[nodeID] > 0 then
				local info = C_Traits.GetNodeInfo(configID, nodeID)
				if info and info.type == Enum.TraitNodeType.Selection and (info.ranksPurchased or 0) == 0 then
					local choice = choices[nodeID] or (info.entryIDs and info.entryIDs[1])
					if choice and C_Traits.SetSelection(configID, nodeID, choice) then
						local now = C_Traits.GetNodeInfo(configID, nodeID)
						local gained = now and now.ranksPurchased or 0
						remaining = remaining - gained
						plan.wanted[nodeID] = plan.wanted[nodeID] - gained
					end
				elseif C_Traits.PurchaseRank(configID, nodeID) then
					plan.wanted[nodeID] = plan.wanted[nodeID] - 1
					remaining = remaining - 1
				end
			end
		end
		if remaining <= 0 or remaining >= before then break end
	end

	if remaining > 0 then
		C_Traits.RollbackConfig(configID)
		ns.Print(L.APPLY_FAILED_STAGE, remaining)
		return
	end

	-- The panel's visuals first: if they error, nothing is left marked as committing (Apply would stay greyed as busy
	-- all session) and the staged ranks stay for Undo.
	if ns.frame then ns.frame:OnApplyStarted() end
	committing = configID
	if not C_ClassTalents.CommitConfig(nil) then
		C_Traits.RollbackConfig(configID)
		Finish(L.APPLY_REJECTED)
		return
	end
	commitTimer = C_Timer.NewTimer(COMMIT_TIMEOUT, function()
		commitTimer = nil
		Finish(L.APPLY_SLOW)
	end)
end

-- Checks again, then asks before learning anything.
function Apply.Start(model, template)
	local plan, reason = Apply.Check(model, template)
	if not plan then
		if reason then UIErrorsFrame:AddExternalErrorMessage(reason) end
		return
	end
	-- The dialog takes two format arguments: the counts go in here, as a name holding a % mustn't be formatted twice.
	local text, arg1, arg2 = L.APPLY_CONFIRM, plan.count, template.name
	if plan.total then
		text, arg1, arg2 = L.APPLY_CONFIRM_PART:format(plan.count, plan.total, "%s"), template.name, nil
	end
	StaticPopup_ShowCustomGenericConfirmation({
		text = text,
		text_arg1 = arg1,
		text_arg2 = arg2,
		acceptText = YES,
		cancelText = NO,
		callback = function()
			-- Things may have changed while the question was up; a different count (a level gained) asks again.
			local fresh = Apply.Check(model, template)
			if fresh and fresh.count ~= plan.count then
				Apply.Start(model, template)
			elseif fresh then
				Run(fresh)
			end
		end,
	})
end

ns.On("TRAIT_CONFIG_UPDATED", function(configID)
	if committing and configID == committing and not C_Traits.ConfigHasStagedChanges(configID) then
		Finish()
	end
end)

ns.On("CONFIG_COMMIT_FAILED", function(configID)
	if committing and configID == committing then
		if C_Traits.ConfigHasStagedChanges(configID) then
			C_Traits.RollbackConfig(configID)
		end
		Finish(L.APPLY_INTERRUPTED)
	end
end)
