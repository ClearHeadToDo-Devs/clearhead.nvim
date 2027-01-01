--- Making a charter and moving actions between charters, through the CLI.
--- A new charter goes under the one you are in: the charter of this actions
--- file or document, or the one a directory belongs to.
local M = {}

local config = require("clearhead.config")
local CLOSED = { closed = true, cancelled = true }

local function warn(message)
	vim.notify("clearhead: " .. message, vim.log.levels.WARN)
end

--- Notification windows cut long lines off, and a refusal's reason comes last.
local function wrapped(text)
	local lines, line = {}, ""
	for word in text:gmatch("%S+") do
		if line ~= "" and #line + #word >= 46 then
			lines[#lines + 1], line = line, ""
		end
		line = line == "" and word or line .. " " .. word
	end
	return table.concat(lines, "\n") .. (#lines > 0 and "\n" or "") .. line
end

--- Run the CLI from the workspace at `cwd`. Returns its output, or nil after
--- showing why it failed.
local function cli(cwd, args)
	local bin = config.get_bin_path()
	if not bin then
		vim.notify("clearhead binary not found.", vim.log.levels.ERROR)
		return nil
	end
	local done = vim.system(vim.list_extend({ bin }, args), { cwd = cwd, text = true }):wait()
	if done.code ~= 0 then
		vim.notify(
			("clearhead %s %s failed.\n%s"):format(
				args[1],
				args[2] or "",
				wrapped(((done.stderr or ""):gsub("^Error: ", ""):gsub("^Actions error: ", "")))
			),
			vim.log.levels.ERROR
		)
		return nil
	end
	return done.stdout or ""
end

local function cli_json(cwd, args)
	local out = cli(cwd, args)
	if not out then
		return nil
	end
	local ok, doc = pcall(vim.json.decode, out, { luanil = { object = true, array = true } })
	if not ok or type(doc) ~= "table" then
		warn("could not read the output of clearhead " .. table.concat(args, " "))
		return nil
	end
	return doc
end

local function ref(id)
	return "#" .. id:gsub("^urn:uuid:", "")
end

--- Where the current buffer is: { cwd, charters, here }, the workspace's own
--- charters (not those of its additional workspaces) and the one you are in.
local function look()
	local place = require("clearhead")._charter_place(vim.api.nvim_buf_get_name(0))
	if not place then
		warn("not in a clearhead workspace.")
		return nil
	end
	local debug = cli_json(place.cwd, { "debug" })
	local name = debug and debug.workspace and debug.workspace.workspace_name
	if not debug then
		return nil
	end
	local args = { "read", "charters", "--format", "json" }
	if name then
		vim.list_extend(args, { "--workspace", name })
	end
	local doc = cli_json(place.cwd, args)
	if not doc then
		return nil
	end
	place.charters = doc.charters or {}
	for _, charter in ipairs(place.charters) do
		if place.root and not charter.parent or not place.root and charter.alias == place.stem then
			place.here = charter
		end
	end
	return place
end

--- Ask for a title and make the charter, then call done(charter).
local function create(place, title, done)
	if not place.here then
		warn("no charter here to put a new one under.")
		return
	end
	local function add(answer)
		answer = vim.trim(answer or "")
		if answer == "" then
			return
		end
		local args = { "add", "charter" }
		if not place.root then
			vim.list_extend(args, { "--parent", place.here.alias })
		end
		local added = cli_json(place.cwd, vim.list_extend(args, { "--", answer }))
		if added then
			done({ id = added.id, title = answer, state = "new" })
		end
	end
	if title and title ~= "" then
		add(title)
	else
		vim.ui.input({ prompt = "New charter under " .. place.here.title .. ": " }, add)
	end
end

--- The charters of other workspaces a move can reach: those attached to this
--- one by `additional_workspaces`, and, when this one is attached to a project
--- around it, that project and its others. Each has `cwd`, a workspace that sees
--- both ends, and `workspace`, where it lives.
local function elsewhere(place)
	local own, found = {}, {}
	for _, charter in ipairs(place.charters) do
		own[charter.id] = true
	end
	for _, cwd in ipairs(require("clearhead")._workspaces_around(place.cwd)) do
		local doc = cli_json(cwd, { "read", "charters", "--format", "json" }) or {}
		local sees_this, others = false, {}
		for _, charter in ipairs(doc.charters or {}) do
			if own[charter.id] then
				sees_this = true
			elseif not found[charter.id] then
				others[#others + 1] = charter
			end
		end
		if sees_this and #others > 0 then
			local ids = vim.tbl_map(function(charter)
				return charter.id
			end, others)
			local files = {}
			for _, entry in ipairs(cli_json(cwd, vim.list_extend({ "locate" }, ids)) or {}) do
				files[entry.id] = entry.file
			end
			for _, charter in ipairs(others) do
				local home = files[charter.id] and require("clearhead")._charter_place(files[charter.id])
				if home then
					found[charter.id] = true
					charter.cwd, charter.home = cwd, home.cwd
					charter.workspace = vim.fn.fnamemodify(home.cwd, ":t")
					table.insert(found, charter)
				end
			end
		end
	end
	return found
end

--- Make a charter under the one you are in, and open its document.
M.new = function(title)
	local place = look()
	if not place then
		return
	end
	create(place, title, function(charter)
		local found = cli_json(place.cwd, { "locate", (charter.id:gsub("^urn:uuid:", "")) })
		if found and found[1] then
			vim.cmd.edit(vim.fn.fnameescape(found[1].file))
		end
	end)
end

--- An actions file of this workspace with unsaved changes, if there is one: the
--- CLI works on what is on disk.
local function unsaved(cwd)
	for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
		local path = vim.api.nvim_buf_get_name(bufnr)
		if vim.bo[bufnr].modified and path:match("%.actions$") then
			local place = require("clearhead")._charter_place(path)
			if place and place.cwd == cwd then
				return vim.fn.fnamemodify(path, ":t")
			end
		end
	end
end

local function plural(count)
	return count .. (count == 1 and " action" or " actions")
end

local function move(place, picked, as_root, charter)
	local args = { "move", "action", "--to", ref(charter.id) }
	if as_root then
		table.insert(args, "--as-root")
	end
	table.insert(args, "--")
	for _, action in ipairs(picked) do
		table.insert(args, ref(action.id))
	end
	local file = charter.home and unsaved(charter.home)
	if file then
		warn("save " .. file .. " in " .. charter.workspace .. " before moving actions there.")
		return
	end
	if cli(charter.cwd or place.cwd, args) then
		local hint = charter.state == "new" and "\nIt is New: activate it to work on them" or ""
		local where = charter.workspace and " in " .. charter.workspace or ""
		vim.notify(("Moved %s to %s%s%s"):format(plural(#picked), charter.title, where, hint))
	end
	vim.cmd("silent! checktime")
end

local function pick_charter(place, picked, as_root)
	local choices = vim.tbl_filter(function(charter)
		return charter ~= place.here and not CLOSED[charter.state]
	end, vim.list_extend(vim.list_slice(place.charters), elsewhere(place)))
	table.sort(choices, function(a, b)
		if a.workspace ~= b.workspace then
			return (a.workspace or "") < (b.workspace or "")
		end
		return a.title:lower() < b.title:lower()
	end)
	table.insert(choices, 1, { create = true })
	vim.ui.select(choices, {
		prompt = "Move " .. plural(#picked) .. " to: ",
		format_item = function(charter)
			if charter.create then
				return "+ New charter…"
			end
			local where = charter.workspace and "[" .. charter.workspace .. "] " or ""
			return where .. charter.title .. (charter.state == "new" and "  (new)" or "")
		end,
	}, function(choice)
		if choice and choice.create then
			create(place, nil, function(charter)
				move(place, picked, as_root, charter)
			end)
		elseif choice then
			move(place, picked, as_root, choice)
		end
	end)
end

--- Move the actions on lines first..last (1-indexed; default the cursor's) to
--- a charter you pick, here or in an attached workspace, or name. Children follow their parent. A child picked
--- without its parent can become a root there, or bring its whole tree.
M.move = function(first, last)
	first = first or vim.fn.line(".")
	local picked = require("clearhead.actions").picked(0, first - 1, (last or first) - 1)
	if #picked == 0 then
		warn("no action here to move.")
		return
	end
	local place = look()
	if not place then
		return
	end
	local file = unsaved(place.cwd)
	if file then
		warn("save " .. file .. " before moving actions.")
		return
	end
	local child, roots, seen = nil, {}, {}
	for _, action in ipairs(picked) do
		if not action.id or not action.root.id then
			warn("“" .. action.name .. "” has no id yet; format the file first.")
			return
		end
		child = child or action ~= action.root and action
		if not seen[action.root.id] then
			seen[action.root.id] = true
			table.insert(roots, action.root)
		end
	end
	if not child then
		pick_charter(place, picked, false)
		return
	end
	local alone = #picked == 1 and "“" .. child.name .. "” alone, as a root" or "Only these, as roots"
	local whole = #roots == 1 and "All of “" .. roots[1].name .. "”" or "The whole trees they are in"
	vim.ui.select({ alone, whole }, { prompt = "This is part of a larger action. Move: " }, function(choice)
		if choice then
			pick_charter(place, choice == alone and picked or roots, choice == alone)
		end
	end)
end

return M
