--- Making a charter and moving actions between charters, through the CLI.
--- A new charter goes under the one you are in: the charter of this actions
--- file or document, or the one a directory belongs to.
local M = {}

local config = require("clearhead.config")
local CLOSED = { closed = true, cancelled = true }

local function warn(message)
	vim.notify("clearhead: " .. message, vim.log.levels.WARN)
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
			("clearhead %s %s failed.\n%s"):format(args[1], args[2] or "", vim.trim(done.stderr or "")),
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
	if cli(place.cwd, args) then
		local hint = charter.state == "new" and "\nIt is New: activate it to work on them" or ""
		vim.notify(("Moved %s to %s%s"):format(plural(#picked), charter.title, hint))
	end
	vim.cmd("silent! checktime")
end

local function pick_charter(place, picked, as_root)
	local choices = vim.tbl_filter(function(charter)
		return charter ~= place.here and not CLOSED[charter.state]
	end, place.charters)
	table.sort(choices, function(a, b)
		return a.title:lower() < b.title:lower()
	end)
	table.insert(choices, 1, { create = true })
	vim.ui.select(choices, {
		prompt = "Move " .. plural(#picked) .. " to: ",
		format_item = function(charter)
			if charter.create then
				return "+ New charter…"
			end
			return charter.title .. (charter.state == "new" and "  (new)" or "")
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
--- a charter you pick or name. Children follow their parent. A child picked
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
