-- config is the shared substrate: requiring it is inert (a defaults deepcopy,
-- no disk, no CLI), so it stays a top-level require. The CLI-touching feature
-- modules (actions/query/view/tree_view/graph_view/lsp) are pulled in lazily
-- inside the functions that use them, so a missing binary only breaks its own
-- feature instead of the whole plugin.
local config = require("clearhead.config")

local M = {}
local bootstrap_done = false
local config_loaded = false

local function ensure_config_loaded()
	if not config_loaded then
		config.load()
		config_loaded = true
	end
end

-- Re-export the feature APIs so callers only need require("clearhead"). Each
-- entry maps a public name to { module, function }; the generated wrapper
-- requires its module on first call rather than at load, so the module (and
-- anything it shells out to) is only paid for when its feature is used.
local lazy_exports = {
	cycle_state = { "actions", "cycle_state" },
	set_state = { "actions", "set_state" },
	set_state_tree = { "actions", "set_state_tree" },
	smart_new_action = { "actions", "smart_new_action" },
	get_status = { "actions", "get_status" },
	indent_action = { "actions", "indent_action" },
	dedent_action = { "actions", "dedent_action" },
	action_id_under_cursor = { "actions", "id_under_cursor" },
	run_query = { "query", "run_query" },
	open_view = { "view", "open" },
	refresh_view = { "view", "refresh" },
	act_on_entry = { "view", "act" },
	open_tree = { "tree_view", "open" },
	refresh_tree = { "tree_view", "refresh" },
	open_graph = { "graph_view", "open" },
	refresh_graph = { "graph_view", "refresh" },
	preview_graph = { "graph_view", "preview" },
	open_quick_add = { "quick_add", "open" },
	open_cli_output = { "text_view", "open" },
	show_notes = { "notes", "show" },
	new_charter = { "charters", "new" },
	move_actions = { "charters", "move" },
}

-- Both the wrappers and the distinct module set below are projections of the
-- single lazy_exports table, so there is no second hand-kept list to drift.
-- _feature_modules is consumed by the health check to load-test each module.
M._feature_modules = {}
local seen_module = {}
for name, target in pairs(lazy_exports) do
	local module_name, fn_name = target[1], target[2]
	M[name] = function(...)
		return require("clearhead." .. module_name)[fn_name](...)
	end
	local module_path = "clearhead." .. module_name
	if not seen_module[module_path] then
		seen_module[module_path] = true
		M._feature_modules[#M._feature_modules + 1] = module_path
	end
end
-- lsp is lazily required from _setup_actions_buffer rather than re-exported, so
-- it isn't in lazy_exports — add it to the load-test set explicitly.
M._feature_modules[#M._feature_modules + 1] = "clearhead.lsp"
table.sort(M._feature_modules)

-- ---------------------------------------------------------------------------
-- Private helpers
-- ---------------------------------------------------------------------------

local function on_output(prefix)
	return function(_, data)
		if not (data and #data > 0) then
			return
		end
		local msg = table.concat(data, "\n")
		if msg == "" or msg:find("^%s*$") then
			return
		end
		if prefix then
			vim.notify(prefix .. msg, vim.log.levels.ERROR)
		else
			vim.notify(msg)
		end
	end
end

--- Run a clearhead CLI command and notify on completion.
--- error_label is the human verb phrase used in failure messages, e.g. "Close charter".
--- cwd is optional; when provided the CLI subprocess is launched from that directory
--- so find_project_data_dir() walks up from the correct project root.
local function run_charter_cmd(cmd, success_msg, error_label, cwd)
	vim.fn.jobstart(cmd, {
		cwd = cwd,
		on_exit = function(_, exit_code)
			vim.schedule(function()
				if exit_code == 0 then
					vim.notify(success_msg)
				else
					vim.notify(error_label .. " failed (exit " .. exit_code .. ").", vim.log.levels.ERROR)
				end
			end)
		end,
		on_stdout = on_output(nil),
		on_stderr = on_output(error_label .. " error: "),
	})
end

--- Open a file path in the given window without changing global window focus.
--- winnr: window handle (0 = current window)
--- path: absolute file path
local function open_file_in_win(winnr, path)
	local buf = vim.fn.bufadd(path)
	-- Do not call bufload manually — nvim_win_set_buf will trigger the load
	-- sequence in the correct context, avoiding re-entrant autocmd firing.
	vim.api.nvim_win_set_buf(winnr, buf)
end

--- A buffer or cwd path with / separators, so it compares with workspace roots
--- on Windows too. Environment variables are left alone: a file name is literal.
local function slashed(path)
	return (path and path ~= "") and vim.fs.normalize(path, { expand_env = false }) or path
end

local function is_directory(path)
	local stat = path and vim.uv.fs_stat(path) or nil
	return stat and stat.type == "directory"
end

--- Accept a workspace root, a project root containing .clearhead/, or a
--- charters/ directory and normalize it to the workspace root.
local function normalize_workspace_root(path)
	path = config.expand_path(path)
	if not (path and path ~= "") then
		return nil
	end
	if is_directory(path .. "/charters") then
		return path
	end
	if is_directory(path .. "/.clearhead/charters") then
		return path .. "/.clearhead"
	end
	if vim.fn.fnamemodify(path, ":t") == ".clearhead" and is_directory(path .. "/charters") then
		return path
	end
	if vim.fn.fnamemodify(path, ":t") == "charters" and is_directory(path) then
		return vim.fn.fnamemodify(path, ":h")
	end
	return nil
end

local function workspace_label(workspace_root)
	if vim.fn.fnamemodify(workspace_root, ":t") == ".clearhead" then
		return vim.fn.fnamemodify(workspace_root, ":h:t")
	end
	return vim.fn.fnamemodify(workspace_root, ":t")
end

local function add_workspace_root(roots, seen, workspace_root, label)
	workspace_root = normalize_workspace_root(workspace_root)
	if not workspace_root then
		return
	end

	local charters_path = workspace_root .. "/charters"
	if not seen[charters_path] then
		seen[charters_path] = true
		roots[#roots + 1] = { charters = charters_path, label = label or workspace_label(workspace_root) }
	end
end

local function collect_ancestor_workspaces(start_path, roots, seen, project_roots, project_seen)
	if not (start_path and start_path ~= "") then
		return
	end

	local stat = vim.uv.fs_stat(start_path)
	local dir = (stat and stat.type == "directory") and start_path or vim.fn.fnamemodify(start_path, ":h")
	while dir and dir ~= "" do
		local candidate = dir .. "/.clearhead"
		if is_directory(candidate) then
			add_workspace_root(roots, seen, candidate)
			if not project_seen[candidate] then
				project_seen[candidate] = true
				project_roots[#project_roots + 1] = candidate
			end
		end
		local parent = vim.fn.fnamemodify(dir, ":h")
		if parent == dir then
			break
		end
		dir = parent
	end
end

local function collect_child_project_workspaces(workspace_root, roots, seen)
	if vim.fn.fnamemodify(workspace_root, ":t") ~= ".clearhead" then
		return
	end

	local project_root = vim.fn.fnamemodify(workspace_root, ":h")
	for name, kind in vim.fs.dir(project_root) do
		if kind == "directory" and name ~= ".clearhead" and name:sub(1, 1) ~= "." then
			local candidate = project_root .. "/" .. name .. "/.clearhead"
			if is_directory(candidate) then
				add_workspace_root(roots, seen, candidate, name)
			end
		end
	end
end

local function current_picker_start(opts)
	opts = opts or {}
	if opts.current_file and opts.current_file ~= "" then
		return opts.current_file
	end
	local buf_path = vim.api.nvim_buf_get_name(0)
	if buf_path ~= "" then
		return buf_path
	end
	return opts.cwd or vim.fn.getcwd()
end

--- Return list of { charters=path, label=scope } for all ancestor project
--- workspaces from the current buffer/cwd, direct child repos inside any
--- enclosing higher-order project workspace, and any configured
--- additional_workspaces. Deduped. When no project workspace is found from the
--- current location, falls back to the global/user workspace (labelled "~").
--- Inside a project that global workspace is excluded, so pickers stay
--- project-scoped rather than always appending the user directory.
local function collect_workspace_roots(opts)
	opts = opts or {}
	local roots = {}
	local seen = {}
	local project_roots = {}
	local project_seen = {}

	local starts = { current_picker_start(opts), opts.cwd or vim.fn.getcwd() }
	local start_seen = {}
	for _, start in ipairs(starts) do
		if start and start ~= "" and not start_seen[start] then
			start_seen[start] = true
			collect_ancestor_workspaces(start, roots, seen, project_roots, project_seen)
		end
	end

	for _, workspace_root in ipairs(project_roots) do
		collect_child_project_workspaces(workspace_root, roots, seen)
	end

	for _, path in ipairs(config.values.additional_workspaces or {}) do
		add_workspace_root(roots, seen, path)
	end

	-- No project workspace discovered from where we are: fall back to the
	-- global/user workspace as the default home base. This is a fallback, not an
	-- unconditional member — inside any project the pickers stay project-scoped.
	if #project_roots == 0 then
		local data_dir = normalize_workspace_root(config.values.data_dir)
		if data_dir then
			add_workspace_root(roots, seen, data_dir, "~")
		end
	end

	return roots
end

local function workspace_root_for_charter_path(path)
	if not (path and path ~= "") then
		return nil
	end

	local dir = vim.fn.fnamemodify(slashed(path), ":h")
	while dir and dir ~= "" do
		if vim.fn.fnamemodify(dir, ":t") == "charters" then
			local workspace_root = normalize_workspace_root(vim.fn.fnamemodify(dir, ":h"))
			if workspace_root and dir == workspace_root .. "/charters" then
				return workspace_root
			end
		end
		local parent = vim.fn.fnamemodify(dir, ":h")
		if parent == dir then
			break
		end
		dir = parent
	end

	return nil
end

--- Resolve the workspace root for a path, honoring the two-path split: a project
--- workspace roots at the project directory (the parent of its .clearhead/); a
--- bare / user workspace — data_dir holds charters/ directly with no .clearhead/
--- marker — roots at the workspace directory itself. Returns nil when the path
--- is outside any recognized workspace. This is the single resolver used for
--- BOTH window cwd (navigation) and the CLI subprocess cwd (charter mutations).
local function workspace_cwd_for_path(path)
	local ws_root = workspace_root_for_charter_path(path)
	if not ws_root then
		return nil
	end
	if vim.fn.fnamemodify(ws_root, ":t") == ".clearhead" then
		return vim.fn.fnamemodify(ws_root, ":h")
	end
	return ws_root
end

--- The directory a charter mutation should run the CLI from. Same resolver as
--- window rooting — one definition of "the workspace root for this file", so the
--- CLI cwd can't drift from where the editor thinks the workspace is.
local project_root_for_path = workspace_cwd_for_path

--- Public: the workspace root directory for a path — the dir the plugin would
--- localize cwd into. Exposed so users who set nvim_root_on_navigate = false can
--- wire their own cwd policy on top of our resolver.
M.workspace_root = workspace_cwd_for_path

--- Set a window's working directory so cwd-scoped tools (telescope, rg, git)
--- operate inside the workspace. Policy comes from nvim_root_on_navigate:
--- "lcd" (default, window-local — least invasive) | "tcd" (tab) | "cd" (global)
--- | false / "none" to leave cwd entirely to the user. No-op when dir isn't a
--- directory.
local function set_window_cwd(winnr, dir)
	local mode = config.values.nvim_root_on_navigate
	if mode == false or mode == "none" or mode == "off" or mode == nil then
		return
	end
	if not (dir and is_directory(dir)) then
		return
	end
	local cmd = (mode == "cd" and "cd") or (mode == "tcd" and "tcd") or "lcd"
	local win = (winnr == 0) and vim.api.nvim_get_current_win() or winnr
	vim.api.nvim_win_call(win, function()
		vim.cmd[cmd]({ args = { dir } })
	end)
end

--- Classify the complete actions suffix before deriving a charter stem.
local function action_file_role(path)
	local tail = vim.fn.fnamemodify(path, ":t")
	for _, role in ipairs({ "habits", "completed", "upcoming" }) do
		local stem = tail:match("^(.*)%." .. role .. "%.actions$")
		if stem then return role, stem end
	end
	local stem = tail:match("^(.*)%.actions$")
	if stem then return "actions", stem end
end

local function live_action_file(path)
	path = slashed(path)
	local role = action_file_role(path)
	if role ~= "actions" then return false end
	if not path:match("/") then return true end

	-- Discover project .clearhead roots exactly as the pickers do. Bare/user
	-- workspaces come from configured roots, not a directory-name substring.
	local roots, seen = {}, {}
	collect_ancestor_workspaces(path, roots, seen, {}, {})
	add_workspace_root(roots, seen, config.values.data_dir)
	for _, root in ipairs(config.values.additional_workspaces or {}) do
		add_workspace_root(roots, seen, root)
	end
	local absolute = slashed(vim.fn.fnamemodify(path, ":p"))
	for _, root in ipairs(roots) do
		local prefix = slashed(vim.fn.fnamemodify(root.charters, ":p")) .. "/"
		if absolute:sub(1, #prefix) == prefix then return true end
	end
	return false
end

--- Derive a human-readable charter name from a file path inside charters/.
--- next.actions / README.md use the parent name, except root-charter files,
--- which use the workspace/project name rather than the literal "charters".
local function charter_stem(path)
	local tail = vim.fn.fnamemodify(path, ":t")
	local _, action_stem = action_file_role(path)
	if action_stem == "next" or tail == "README.md" then
		local parent = vim.fn.fnamemodify(path, ":h:t")
		if parent == "charters" then
			local workspace_root = workspace_root_for_charter_path(path)
			if workspace_root then
				return workspace_label(workspace_root)
			end
		end
		return parent
	end
	return action_stem or vim.fn.fnamemodify(path, ":t:r")
end

local function charter_workspace_root(path)
	if not (path and path ~= "" and path:match("%.md$")) then
		return nil
	end
	return workspace_root_for_charter_path(path)
end

local function find_charter_files(charters_root, predicate)
	if not is_directory(charters_root) then
		return {}
	end

	local files = vim.fs.find(function(name)
		if name:sub(1, 1) == "." then
			return false
		end
		return predicate(name)
	end, {
		path = charters_root,
		type = "file",
		limit = math.huge,
	})
	table.sort(files)
	return files
end

--- Where a file or directory sits among the charters: { cwd, root, stem }, the
--- root charter or the one named `stem`. A directory belongs to the charter
--- whose children it holds; the project and its .clearhead/ are the root's. Nil
--- for anything else.
M._charter_place = function(path)
	path = slashed(path)
	if not path then
		return nil
	end
	path = path:gsub("(.)/+$", "%1")
	local directory = is_directory(path)
	local workspace_root = directory and normalize_workspace_root(path)
		or workspace_root_for_charter_path(directory and path .. "/." or path)
	if not workspace_root then
		return nil
	end
	local charters = workspace_root .. "/charters"
	local tail = vim.fn.fnamemodify(path, ":t")
	local _, action_stem = action_file_role(path)
	local root
	if directory then
		root = not vim.startswith(path, charters .. "/")
	else
		root = vim.fn.fnamemodify(path, ":h") == charters and (action_stem == "next" or tail == "README.md")
	end
	return {
		cwd = workspace_cwd_for_path(charters .. "/next.actions"),
		root = root,
		stem = directory and tail or charter_stem(path),
	}
end

--- The directory the CLI runs from for the workspace at `cwd`, then for each
--- project around it, nearest first.
M._workspaces_around = function(cwd)
	local around = { cwd }
	for dir in vim.fs.parents(cwd) do
		if is_directory(dir .. "/.clearhead/charters") then
			around[#around + 1] = dir
		end
	end
	return around
end

-- ---------------------------------------------------------------------------
-- Setup / bootstrap
-- ---------------------------------------------------------------------------

M.setup = function(opts)
	config.load(opts)
	config_loaded = true
	M._plugin_init()
	return config.values
end

M._plugin_init = function()
	if bootstrap_done then
		return
	end
	-- Entry point: guarantees defaults (and any config.json/env overlay) are
	-- resolved even when the user never calls setup().
	ensure_config_loaded()
	require("clearhead.highlights").setup()

	local group = vim.api.nvim_create_augroup("clearhead", { clear = true })

	vim.api.nvim_create_autocmd("BufWritePre", {
		pattern = "*.actions",
		group = group,
		callback = function(args)
			if config.values.nvim_format_on_save then
				M.format(args.buf)
			end
		end,
	})

	vim.api.nvim_create_autocmd("BufWritePost", {
		pattern = "*.actions",
		group = group,
		callback = function(args)
			if config.values.nvim_archive_on_save then
				M.archive_saved(args.buf)
			end
		end,
	})

	vim.api.nvim_create_autocmd({ "FocusGained", "BufEnter", "CursorHold", "CursorHoldI" }, {
		pattern = "*.actions",
		group = group,
		callback = function()
			if vim.fn.mode() == "n" and vim.fn.bufname() ~= "" then
				vim.cmd("checktime")
			end
		end,
	})

	vim.api.nvim_create_autocmd("FileChangedShellPost", {
		pattern = "*.actions",
		group = group,
		callback = function()
			vim.notify("File updated from disk.", vim.log.levels.INFO)
		end,
	})

	require("clearhead.mappings").define()
	require("clearhead.command").register()

	bootstrap_done = true
end

M._setup_actions_buffer = function(bufnr)
	bufnr = bufnr or vim.api.nvim_get_current_buf()
	if vim.b[bufnr].clearhead_actions_initialized then
		return
	end
	ensure_config_loaded()

	require("clearhead.lsp").setup()
	vim.api.nvim_buf_call(bufnr, function()
		vim.opt_local.autoread = true
		vim.opt_local.conceallevel = 2
		vim.opt_local.concealcursor = "nc"

		local indent_width = tonumber(config.values.nvim_indent_width) or 4
		local indent_style = config.values.nvim_indent_style == "tabs" and "tabs" or "spaces"
		vim.opt_local.shiftwidth = indent_width
		vim.opt_local.tabstop = indent_width
		vim.opt_local.softtabstop = indent_width
		vim.opt_local.expandtab = (indent_style == "spaces")
	end)

	if config.values.nvim_default_mappings then
		local mappings = require("clearhead.mappings")
		mappings.apply_defaults(bufnr, mappings.actions)
		mappings.apply_defaults(bufnr, mappings.charter)
	end

	vim.b[bufnr].clearhead_actions_initialized = true
end

M._setup_markdown_buffer = function(bufnr)
	bufnr = bufnr or vim.api.nvim_get_current_buf()
	if vim.b[bufnr].clearhead_markdown_initialized then
		return
	end
	ensure_config_loaded()
	if not config.values.nvim_default_mappings then
		return
	end

	local path = vim.api.nvim_buf_get_name(bufnr)
	if charter_workspace_root(path) then
		local mappings = require("clearhead.mappings")
		mappings.apply_defaults(bufnr, mappings.charter)
		vim.b[bufnr].clearhead_markdown_initialized = true
	end
end

--- A directory listing (:help dir) of a workspace gets the one key that fits it.
M._setup_directory_buffer = function(bufnr)
	ensure_config_loaded()
	if config.values.nvim_default_mappings and M._charter_place(vim.api.nvim_buf_get_name(bufnr)) then
		local mappings = require("clearhead.mappings")
		mappings.apply_defaults(bufnr, mappings.directory)
	end
end

-- ---------------------------------------------------------------------------
-- File operations
-- ---------------------------------------------------------------------------

--- Archive terminal actions immediately after an active action file is saved.
--- This path is synchronous by design: allowing edits while the CLI moves
--- lines on disk could let a later write resurrect the archived actions.
M.archive_saved = function(bufnr)
	bufnr = bufnr or vim.api.nvim_get_current_buf()
	local filename = vim.api.nvim_buf_get_name(bufnr)
	if not live_action_file(filename) then
		return
	end

	local bin = config.get_bin_path()
	if not bin then
		vim.notify("Cannot archive on save: clearhead CLI not found.", vim.log.levels.ERROR)
		return
	end
	local before = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)

	local result = vim.system(
		{ bin, "archive", "actions", "--file", filename },
		{ cwd = project_root_for_path(filename), text = true }
	):wait()
	if result.code ~= 0 then
		local detail = vim.trim(result.stderr or "")
		vim.notify("Archive on save failed" .. (detail ~= "" and ": " .. detail or "."), vim.log.levels.ERROR)
		return
	end

	if vim.api.nvim_buf_is_valid(bufnr) and not vim.deep_equal(before, vim.fn.readfile(filename)) then
		vim.api.nvim_buf_call(bufnr, function()
			vim.cmd("silent edit!")
		end)
	end
end

--- Move an archived root tree back via Core, forwarding action arguments.
--- Synchronous so no edits can race the move; never save (and sweep) here.
M.unarchive = function(args)
	local bin = config.get_bin_path()
	if not bin then
		vim.notify("clearhead binary not found.", vim.log.levels.ERROR)
		return
	end
	-- Explicit targets and CLI scopes can select either file in any workspace.
	-- Require clean action buffers so neither half of the move can be lost.
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		local path = vim.api.nvim_buf_get_name(buf)
		if vim.api.nvim_buf_is_loaded(buf) and path:match("%.actions$") and vim.bo[buf].modified then
			vim.notify("clearhead: save " .. path .. " first.", vim.log.levels.WARN)
			return
		end
	end
	local path = vim.api.nvim_buf_get_name(0)
	local cmd = vim.list_extend({ bin, "unarchive", "action" }, args or {})
	local result = vim.system(cmd, { cwd = project_root_for_path(path) or vim.fn.getcwd(), text = true }):wait()
	if result.code ~= 0 then
		vim.notify("Unarchive failed: " .. vim.trim(result.stderr or ""), vim.log.levels.ERROR)
		return
	end
	-- Reload clean buffers without writing: plain unarchive must not trigger
	-- archive-on-save until the user actually saves the active file again.
	vim.cmd("silent! checktime")
	vim.notify(vim.trim(result.stdout or ""))
	return true
end

M.archive = function(bufnr)
	bufnr = bufnr or vim.api.nvim_get_current_buf()
	local filename = vim.api.nvim_buf_get_name(bufnr)
	local bin = config.get_bin_path()
	if filename == "" or not bin then
		vim.notify("Cannot archive: buffer has no file or CLI not found.", vim.log.levels.ERROR)
		return
	end

	-- .completed.actions files belong to closed-charter archival. Route them to
	-- `archive charter --file` so the CLI can infer root `next` charters too.
	local tail = vim.fn.fnamemodify(filename, ":t")
	local role = action_file_role(tail)
	if role == "completed" or role == "habits" then
		vim.api.nvim_buf_call(bufnr, function()
			vim.cmd("write")
		end)
		vim.fn.jobstart({ bin, "archive", "charter", "--file", filename }, {
			cwd = project_root_for_path(filename),
			on_exit = function(_, exit_code)
				vim.schedule(function()
					if exit_code == 0 then
						if vim.api.nvim_buf_is_valid(bufnr) then
							vim.api.nvim_buf_delete(bufnr, { force = true })
						end
						vim.notify("Current charter archived.")
					else
						vim.notify(
							"Current charter must have 'state: Closed' in its .md file. "
								.. "Set it, then use <localleader>A.",
							vim.log.levels.WARN
						)
					end
				end)
			end,
			on_stdout = on_output(nil),
			on_stderr = on_output("Archive charter error: "),
		})
		return
	end

	-- Saving is the one entry point for active-file archival. When automatic
	-- archival is enabled, BufWritePost invokes archive_saved synchronously.
	-- Otherwise the manual mapping invokes that same primitive after the write.
	vim.api.nvim_buf_call(bufnr, function()
		vim.cmd("write")
	end)
	if not config.values.nvim_archive_on_save then
		M.archive_saved(bufnr)
	end
end

--- Archive the current charter (requires state: Closed in its frontmatter).
--- Infers the charter from the currently open buffer's file path.
--- Pass force=true to sweep even if open actions remain.
--- Close the charter inferred from the current buffer (sets state to Closed,
--- creates the .md file if it doesn't exist yet).
M.close_charter = function(opts)
	opts = opts or {}
	local buf_path = vim.api.nvim_buf_get_name(vim.api.nvim_get_current_buf())
	if buf_path == "" then
		vim.notify("No file in current buffer.", vim.log.levels.ERROR)
		return
	end
	local bin = config.get_bin_path()
	if not bin then
		vim.notify("clearhead binary not found.", vim.log.levels.ERROR)
		return
	end
	local cmd = { bin, "close", "charter", "--file", buf_path }
	if opts.dry_run then
		table.insert(cmd, "--dry-run")
	end
	run_charter_cmd(cmd, "Charter closed.", "Close charter", project_root_for_path(buf_path))
end

--- Run `clearhead jot` with `args` from `cwd` and show the CLI's reply,
--- which names where it wrote. With no `text`, ask for it first; an empty
--- answer jots nothing.
local function run_jot(args, text, cwd)
	local bin = config.get_bin_path()
	if not bin then
		vim.notify("clearhead binary not found.", vim.log.levels.ERROR)
		return
	end
	if text == nil then
		vim.ui.input({ prompt = "Note: " }, function(answer)
			if answer and vim.trim(answer) ~= "" then
				run_jot(args, answer, cwd)
			end
		end)
		return
	end
	local cmd = vim.list_extend({ bin, "jot" }, args)
	vim.list_extend(cmd, { "--", text })
	vim.system(cmd, { cwd = cwd, text = true }, function(done)
		vim.schedule(function()
			if done.code ~= 0 then
				vim.notify("clearhead jot failed.\n" .. vim.trim(done.stderr or ""), vim.log.levels.ERROR)
				return
			end
			vim.notify(vim.trim(done.stdout or ""))
			vim.cmd("silent! checktime")
		end)
	end)
end

--- Jot a note on a charter via `clearhead jot charter`. The charter is
--- opts.charter, else the current buffer's charter when the buffer is a
--- charter document or one of its actions files. The note goes to the
--- charter's sidecar, never its document. With no `text`, ask for it.
M.jot = function(text, opts)
	opts = opts or {}
	local path = vim.api.nvim_buf_get_name(0)
	local in_charter = workspace_root_for_charter_path(path) ~= nil
	local charter = opts.charter or (in_charter and charter_stem(path)) or nil
	if not charter then
		vim.notify("clearhead: name a charter to jot on, or jot from a charter file.", vim.log.levels.WARN)
		return
	end
	local cwd = in_charter and project_root_for_path(path) or vim.fn.getcwd()
	run_jot({ "charter", charter }, text, cwd)
end

--- Jot a note on the action under the cursor via `clearhead jot <id>`. Works
--- on a quickfix entry too, run from that action's own workspace. With no
--- `text`, ask for it.
M.jot_action = function(text)
	local id = M.action_id_under_cursor()
	if not id then
		vim.notify("clearhead: no action under the cursor.", vim.log.levels.WARN)
		return
	end
	run_jot({ id }, text, require("clearhead.notes").cursor_cwd())
end

--- Peek at the notes of the current buffer's charter: a charter document, or
--- an actions file under charters/ (whose charter it is). opts as for
--- notes.show.
M.show_charter_notes = function(opts)
	local path = vim.api.nvim_buf_get_name(0)
	if not workspace_root_for_charter_path(path) then
		vim.notify("clearhead: not a charter file.", vim.log.levels.WARN)
		return
	end
	opts = vim.tbl_extend("force", opts or {}, { what = "charter" })
	require("clearhead.notes").show(charter_stem(path), opts)
end

M.archive_charter = function(opts)
	opts = opts or {}
	local bufnr = vim.api.nvim_get_current_buf()
	local buf_path = vim.api.nvim_buf_get_name(bufnr)
	if buf_path == "" then
		vim.notify("No file in current buffer.", vim.log.levels.ERROR)
		return
	end

	local bin = config.get_bin_path()
	if not bin then
		vim.notify("clearhead binary not found.", vim.log.levels.ERROR)
		return
	end

	vim.api.nvim_buf_call(bufnr, function()
		vim.cmd("write")
	end)

	local cmd = { bin, "archive", "charter", "--file", buf_path }
	if opts.force then
		table.insert(cmd, "--force")
	end
	if opts.dry_run then
		table.insert(cmd, "--dry-run")
	end
	vim.fn.jobstart(cmd, {
		cwd = project_root_for_path(buf_path),
		on_exit = function(_, exit_code)
			vim.schedule(function()
				if exit_code == 0 then
					if not opts.dry_run and vim.api.nvim_buf_is_valid(bufnr) then
						vim.api.nvim_buf_delete(bufnr, { force = true })
					end
					vim.notify(opts.dry_run and "Charter archive dry run complete." or "Charter archived.")
				else
					vim.notify("Archive charter failed (exit " .. exit_code .. ").", vim.log.levels.ERROR)
				end
			end)
		end,
		on_stdout = on_output(nil),
		on_stderr = on_output("Archive charter error: "),
	})
end

--- Archive all charters whose frontmatter carries `state: Closed`.
--- This is the workspace-wide sweep hotkey.
M.archive_workspace = function(opts)
	opts = opts or {}
	local bin = config.get_bin_path()
	if not bin then
		vim.notify("clearhead binary not found.", vim.log.levels.ERROR)
		return
	end

	local cmd = { bin, "archive", "charter", "--closed" }
	if opts.force then
		table.insert(cmd, "--force")
	end
	if opts.dry_run then
		table.insert(cmd, "--dry-run")
	end

	vim.fn.jobstart(cmd, {
		on_exit = function(_, exit_code)
			vim.schedule(function()
				if exit_code == 0 then
					vim.notify("Workspace archive complete.")
				else
					vim.notify("Workspace archive failed (exit " .. exit_code .. ").", vim.log.levels.ERROR)
				end
			end)
		end,
		on_stdout = on_output(nil),
		on_stderr = on_output("Archive workspace error: "),
	})
end

M.format = function(bufnr)
	bufnr = bufnr or vim.api.nvim_get_current_buf()
	local attached = vim.lsp.get_clients({ name = "clearhead-lsp", bufnr = bufnr })

	if #attached > 0 then
		vim.lsp.buf.format({ name = "clearhead-lsp", bufnr = bufnr, async = false, timeout_ms = 5000 })
		return
	end

	-- LSP not attached to this buffer — can't do synchronous pre-write formatting.
	-- Fall through to normalize so the file is corrected on the post-write pass.
	if config.values.nvim_auto_normalize then
		M.normalize(bufnr)
	end
end

M.normalize = function(bufnr)
	bufnr = bufnr or vim.api.nvim_get_current_buf()
	local filename = vim.api.nvim_buf_get_name(bufnr)
	local bin = config.get_bin_path()
	if filename == "" or not bin then
		return
	end

	vim.fn.jobstart({ bin, "normalize", "file", filename, "--write" }, {
		on_exit = function(_, exit_code)
			if exit_code == 0 then
				vim.schedule(function()
					vim.api.nvim_buf_call(bufnr, function()
						vim.api.nvim_command("checktime")
					end)
				end)
			end
		end,
		on_stderr = on_output("clearhead normalize error: "),
	})
end

-- ---------------------------------------------------------------------------
-- Navigation
-- ---------------------------------------------------------------------------

--- Open the default capture file (see config.capture_path) in the given window.
--- The name predates the root charter becoming the default target.
--- winnr: window handle (0 = current window)
M.open_inbox = function(winnr)
	local path = config.capture_path()
	local data_dir = config.expand_path(config.values.data_dir)
	-- The user workspace roots at data_dir itself; an override may live inside a
	-- project, so root to that file's workspace instead.
	local root = vim.startswith(path, data_dir .. "/charters/") and data_dir or workspace_cwd_for_path(path)
	open_file_in_win(winnr, path)
	set_window_cwd(winnr, root)
end

--- From a charter document, open the actions file that belongs to it:
--- `README.md` goes to the `next.actions` beside it, `<name>.md` to `<name>.actions`.
--- winnr: window handle (0 = current window)
M.open_charter_actions = function(winnr)
	local path = vim.api.nvim_buf_get_name(0)
	if not charter_workspace_root(path) then
		vim.notify("clearhead: not a charter document", vim.log.levels.WARN)
		return
	end
	local dir = vim.fn.fnamemodify(path, ":h")
	local tail = vim.fn.fnamemodify(path, ":t")
	local target = dir .. "/" .. (tail == "README.md" and "next" or vim.fn.fnamemodify(tail, ":r")) .. ".actions"
	if vim.fn.filereadable(target) == 0 then
		vim.notify("clearhead: no actions file for this charter (" .. vim.fn.fnamemodify(target, ":t") .. ")", vim.log.levels.WARN)
		return
	end
	open_file_in_win(winnr, target)
end

--- Open the workspace data directory in the given window.
--- winnr: window handle (0 = current window)
M.open_workspace = function(winnr)
	local root = config.expand_path(config.values.data_dir)
	open_file_in_win(winnr, root)
	set_window_cwd(winnr, root)
end

--- Walk upward from the window's working directory to find the nearest
--- .clearhead/ subdirectory, then open next.actions inside it. The cwd, not
--- the buffer path, so it works from oil, terminal and scratch buffers.
--- Falls back to open_inbox if no project root is found.
--- winnr: window handle (0 = current window)
M.open_project_root = function(winnr)
	local dir = vim.fn.getcwd(winnr)
	while true do
		local candidate = dir .. "/.clearhead"
		local stat = vim.uv.fs_stat(candidate)
		if stat and stat.type == "directory" then
			open_file_in_win(winnr, candidate .. "/charters/next.actions")
			set_window_cwd(winnr, dir)
			return
		end
		local parent = vim.fn.fnamemodify(dir, ":h")
		if parent == dir then
			break
		end
		dir = parent
	end

	vim.notify("No .clearhead/ directory found, opening the default capture file instead.", vim.log.levels.WARN)
	M.open_inbox(winnr)
end

--- Pick an active action file across all workspace roots using vim.ui.select.
--- Active = *.actions excluding *.completed.actions and *.upcoming.actions.
--- Integrates with telescope/fzf-lua/snacks automatically via vim.ui.select.
M.pick_action_file = function()
	local roots = collect_workspace_roots()
	local items = {}
	local multi_scope = #roots > 1

	for _, root in ipairs(roots) do
		local files = find_charter_files(root.charters, function(name)
			return live_action_file(name)
		end)

		for _, path in ipairs(files) do
			items[#items + 1] = {
				path = path,
				name = charter_stem(path),
				scope = root.label,
				multi_scope = multi_scope,
			}
		end
	end

	if #items == 0 then
		vim.notify("No active action files found.", vim.log.levels.WARN)
		return
	end

	table.sort(items, function(a, b)
		if a.scope ~= b.scope then
			return a.scope < b.scope
		end
		return a.name < b.name
	end)

	vim.ui.select(items, {
		prompt = "Action file: ",
		format_item = function(item)
			if item.multi_scope then
				return "[" .. item.scope .. "] " .. item.name
			end
			return item.name
		end,
	}, function(choice)
		if choice then
			open_file_in_win(0, choice.path)
			set_window_cwd(0, workspace_cwd_for_path(choice.path))
		end
	end)
end

--- Pick a markdown charter document across all workspace roots using vim.ui.select.
--- Matches *.md at the top level and */README.md for directory-form charters.
M.pick_charter_doc = function()
	local roots = collect_workspace_roots()
	local items = {}
	local multi_scope = #roots > 1

	for _, root in ipairs(roots) do
		local files = find_charter_files(root.charters, function(name)
			return name:match("%.md$")
		end)

		for _, path in ipairs(files) do
			items[#items + 1] = {
				path = path,
				name = charter_stem(path),
				scope = root.label,
				multi_scope = multi_scope,
			}
		end
	end

	if #items == 0 then
		vim.notify("No charter documents found.", vim.log.levels.WARN)
		return
	end

	table.sort(items, function(a, b)
		if a.scope ~= b.scope then
			return a.scope < b.scope
		end
		return a.name < b.name
	end)

	vim.ui.select(items, {
		prompt = "Charter doc: ",
		format_item = function(item)
			if item.multi_scope then
				return "[" .. item.scope .. "] " .. item.name
			end
			return item.name
		end,
	}, function(choice)
		if choice then
			open_file_in_win(0, choice.path)
			set_window_cwd(0, workspace_cwd_for_path(choice.path))
		end
	end)
end

-- ---------------------------------------------------------------------------
-- conform.nvim integration helper
-- ---------------------------------------------------------------------------

M.get_conform_opts = function()
	return {
		formatters_by_ft = { actions = { "clearhead" } },
		formatters = {
			clearhead = {
				command = "clearhead",
				args = { "format", "file", "$FILENAME" },
				stdin = false,
			},
		},
	}
end

-- ---------------------------------------------------------------------------
-- Testing hooks
-- ---------------------------------------------------------------------------

M._testing = {
	["load-config-internal"] = function(opts)
		config_loaded = true
		return { config = config.load(opts) }
	end,
	["plugin-init"] = function()
		M._plugin_init()
	end,
	["setup-actions-buffer"] = function(bufnr)
		M._setup_actions_buffer(bufnr)
	end,
	["setup-markdown-buffer"] = function(bufnr)
		M._setup_markdown_buffer(bufnr)
	end,
	["collect-workspace-roots"] = function(opts)
		return collect_workspace_roots(opts)
	end,
	["charter-workspace-root"] = function(path)
		return charter_workspace_root(path)
	end,
	["workspace-cwd-for-path"] = function(path)
		return workspace_cwd_for_path(path)
	end,
	["find-charter-files"] = find_charter_files,
	["live-action-file"] = live_action_file,
	["action-file-role"] = action_file_role,
	["charter-stem"] = function(path)
		return charter_stem(path)
	end,
}

return M
