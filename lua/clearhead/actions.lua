local M = {}

-- The plugin's own query over action states. Exported so :checkhealth can
-- compile it against the installed parser and catch grammar drift.
M.STATE_QUERY = [[((state [
  (state_not_started)
  (state_completed)
  (state_in_progress)
  (state_blocked)
  (state_cancelled)
] @val))]]

local state_cycle = { " ", "-", "=", "x", "_" }

--- The parsed root of an actions buffer, or nil when the actions parser is not
--- installed. Neovim 0.12 returns nil for a missing parser where earlier
--- versions threw, so both are handled.
local function actions_root(bufnr)
	local ok, parser = pcall(vim.treesitter.get_parser, bufnr, "actions")
	if not ok or not parser then
		return nil
	end
	return parser:parse()[1]:root()
end

--- Returns the state value node (e.g. state_completed) on the given 0-indexed line,
--- or nil if none found.
local function get_action_state_node(bufnr, linenr)
	local root = actions_root(bufnr)
	if not root then
		return nil
	end
	local query = vim.treesitter.query.parse("actions", M.STATE_QUERY)
	local found = nil
	for _, node in query:iter_captures(root, bufnr, linenr, linenr + 1) do
		found = node
	end
	return found
end

--- Stamps the completion date on the given 0-indexed line; format and placement live here.
--- `existing` nil: appends unless the line text already looks dated.
--- `existing` false: the caller parsed the line and knows it has no date; always appends.
--- `existing` { scol, ecol }: overwrites that parsed date with a fresh one.
local function maybe_add_completion_date(bufnr, linenr, existing)
	local stamp = "%" .. vim.fn.strftime("%Y-%m-%dT%H:%M")
	if existing then
		vim.api.nvim_buf_set_text(bufnr, linenr, existing.scol, linenr, existing.ecol, { stamp })
		return
	end
	local line = vim.api.nvim_buf_get_lines(bufnr, linenr, linenr + 1, false)[1] or ""
	if existing == false or not line:find("%%[0-9]") then
		vim.api.nvim_buf_set_lines(bufnr, linenr, linenr + 1, false, { line .. " " .. stamp })
	end
end

--- Returns the enclosing root_action or depth{N}_action node for the given
--- 0-indexed line, or nil if the cursor is not inside an action.
local function get_enclosing_action_node(bufnr, linenr)
	local root = actions_root(bufnr)
	if not root then
		return nil
	end
	-- Anchor on the line's first non-blank character (the `[` or depth marker).
	-- A whole-line range (col -1 reads as "past the end") is not contained by
	-- an action that ends on this line, so the lookup would climb to its parent.
	local line = vim.api.nvim_buf_get_lines(bufnr, linenr, linenr + 1, false)[1] or ""
	local col = (line:find("%S") or 1) - 1
	local current = root:named_descendant_for_range(linenr, col, linenr, col)
	while current do
		local kind = current:type()
		if kind == "root_action" or kind:match("^depth%d_action$") then
			return current
		end
		current = current:parent()
	end
	return nil
end

--- The id on an action's own line as a URN, or nil.
local function id_of(bufnr, action)
	for _, meta in ipairs(action and action:field("metadata") or {}) do
		local value = meta:type() == "id" and meta:field("value")[1]
		if value and value:type() == "uuid_value" then
			return "urn:uuid:" .. vim.treesitter.get_node_text(value, bufnr)
		end
	end
	return nil
end

--- Canonical id of the action under the cursor as a `urn:uuid:` reference
--- the CLI accepts unquoted, or nil: a clearhead quickfix entry's user_data
--- (already `urn:uuid:`), or the `#uuid` of the enclosing action in an actions
--- buffer. A bare UUID is not a CLI reference (it is read as an alias). Only
--- the action's own metadata is read; children are `child` fields, so a
--- parent never answers with a child's id.
M.id_under_cursor = function()
	if vim.bo.buftype == "quickfix" then
		local entry = vim.fn.getqflist()[vim.fn.line(".")]
		local id = entry and entry.user_data
		return type(id) == "string" and id ~= "" and id or nil
	end
	return id_of(0, get_enclosing_action_node(0, vim.fn.line(".") - 1))
end

--- The actions on lines first..last (0-indexed), without those whose ancestor
--- is there too: { id, name, root }, where `root` is the top action of its tree
--- (itself when it is one). `id` is nil when the line has none.
M.picked = function(bufnr, first, last)
	local nodes, order = {}, {}
	for linenr = first, last do
		local node = get_enclosing_action_node(bufnr, linenr)
		if node and not nodes[node:id()] then
			nodes[node:id()] = true
			order[#order + 1] = node
		end
	end
	local picked = {}
	for _, node in ipairs(order) do
		local function describe(action)
			local name = action:field("name")[1]
			return {
				id = id_of(bufnr, action),
				name = name and vim.trim(vim.treesitter.get_node_text(name, bufnr)) or "",
			}
		end
		local top, covered = node, false
		while top:type() ~= "root_action" and top:parent() do
			top = top:parent()
			covered = covered or nodes[top:id()] ~= nil
		end
		if not covered then
			local action = describe(node)
			action.root = top:id() == node:id() and action or describe(top)
			picked[#picked + 1] = action
		end
	end
	return picked
end

--- Cycle the action state on the given 0-indexed line.
--- bufnr: buffer number (0 = current)
--- linenr: 0-indexed line number
M.cycle_state = function(bufnr, linenr)
	local node = get_action_state_node(bufnr, linenr)
	if not node then
		vim.notify("No action state found on this line", vim.log.levels.WARN)
		return
	end

	local current = vim.treesitter.get_node_text(node, bufnr)
	local next_state = state_cycle[1]
	for i, state in ipairs(state_cycle) do
		if state == current then
			next_state = state_cycle[(i % #state_cycle) + 1]
			break
		end
	end

	local srow, scol, erow, ecol = node:range()
	vim.api.nvim_buf_set_text(bufnr, srow, scol, erow, ecol, { next_state })

	if next_state == "x" then
		maybe_add_completion_date(bufnr, linenr)
	end
end

--- Set the action state on the given 0-indexed line.
--- bufnr: buffer number (0 = current)
--- linenr: 0-indexed line number
--- state: one of " ", "-", "=", "x", "_"
M.set_state = function(bufnr, linenr, state)
	local node = get_action_state_node(bufnr, linenr)
	if not node then
		vim.notify("No action state found on this line", vim.log.levels.WARN)
		return
	end

	local srow, scol, erow, ecol = node:range()
	vim.api.nvim_buf_set_text(bufnr, srow, scol, erow, ecol, { state })

	if state == "x" then
		maybe_add_completion_date(bufnr, linenr)
	end
end

--- Set the target state, closing open descendants without overwriting closed ones.
--- bufnr: buffer number (0 = current)
--- linenr: 0-indexed line number of the parent action
--- state: one of " ", "-", "=", "x", "_"
M.set_state_tree = function(bufnr, linenr, state)
	local action_node = get_enclosing_action_node(bufnr, linenr)
	if not action_node then
		vim.notify("No action found on this line", vim.log.levels.WARN)
		return
	end

	-- Query the already-parsed subtree, walking through closed members too.
	local srow, _, erow, _ = action_node:range()
	local closing = state == "x" or state == "_"
	local query = vim.treesitter.query.parse("actions", M.STATE_QUERY .. "\n(completed_date) @date")
	local changes, dates = {}, {}
	for capture, node in query:iter_captures(action_node, bufnr, srow, erow + 1) do
		local ns, nc, _, nec = node:range()
		if query.captures[capture] == "date" then
			dates[ns] = { scol = nc, ecol = nec }
		else
			local current = vim.treesitter.get_node_text(node, bufnr)
			local closed = current == "x" or current == "_"
			if current ~= state and (not closing or ns == srow or not closed) then
				table.insert(changes, { row = ns, scol = nc, ecol = nec })
			end
		end
	end

	-- All state values are single characters — no position shifts between edits.
	for _, c in ipairs(changes) do
		vim.api.nvim_buf_set_text(bufnr, c.row, c.scol, c.row, c.ecol, { state })
		if closing then
			-- A forced target changing closed state gets a fresh date, just as
			-- an open member does. Unchanged closed actions never enter changes.
			maybe_add_completion_date(bufnr, c.row, dates[c.row] or false)
		end
	end
end

--- Insert a new action below the given 0-indexed line, at the same depth.
--- bufnr: buffer number (0 = current)
--- linenr: 0-indexed line number
M.smart_new_action = function(bufnr, linenr)
	local root = actions_root(bufnr)
	local node = root and root:named_descendant_for_range(linenr, 0, linenr, -1)

	local depth_markers = ""
	local current = node
	while current do
		local kind = current:type()
		if kind:find("depth(%d)_action") then
			depth_markers = string.rep(">", tonumber(kind:match("depth(%d)_action")))
			break
		end
		current = current:parent()
	end

	local line = vim.api.nvim_buf_get_lines(bufnr, linenr, linenr + 1, false)[1] or ""
	local indent = line:match("^(%s*)")
	local prefix = indent .. depth_markers .. (depth_markers ~= "" and " " or "")

	vim.api.nvim_buf_set_lines(bufnr, linenr + 1, linenr + 1, false, {
		prefix .. "[ ]  ^" .. vim.fn.strftime("%Y-%m-%dT%H:%M"),
	})
	vim.fn.cursor(linenr + 2, #(prefix .. "[ ] ") + 1)
	vim.cmd("startinsert!")
end

--- Increase the depth of the action on the given 0-indexed line by one.
--- Prepends a '>' marker immediately before the state bracket.
--- bufnr: buffer number (0 = current)
--- linenr: 0-indexed line number
M.indent_action = function(bufnr, linenr)
	bufnr = bufnr or vim.api.nvim_get_current_buf()
	local line = vim.api.nvim_buf_get_lines(bufnr, linenr, linenr + 1, false)[1]
	if not line then
		return
	end
	-- Capture: leading whitespace | zero or more '>' markers | rest (includes state bracket)
	local ws, markers, rest = line:match("^(%s*)(>*)(.*)$")
	if not rest then
		return
	end
	vim.api.nvim_buf_set_lines(bufnr, linenr, linenr + 1, false, { ws .. markers .. ">" .. rest })
end

--- Decrease the depth of the action on the given 0-indexed line by one.
--- Removes one '>' marker. Notifies and does nothing on root-level actions.
--- bufnr: buffer number (0 = current)
--- linenr: 0-indexed line number
M.dedent_action = function(bufnr, linenr)
	bufnr = bufnr or vim.api.nvim_get_current_buf()
	local line = vim.api.nvim_buf_get_lines(bufnr, linenr, linenr + 1, false)[1]
	if not line then
		return
	end
	local ws, markers, rest = line:match("^(%s*)(>*)(.*)$")
	if not rest then
		return
	end
	if markers == "" then
		vim.notify("Already at root depth.", vim.log.levels.WARN)
		return
	end
	vim.api.nvim_buf_set_lines(bufnr, linenr, linenr + 1, false, { ws .. markers:sub(1, -2) .. rest })
end

--- Return a summary string like "✓ 2/5" for the given buffer, or "" if no actions.
--- bufnr: buffer number (0 = current)
M.get_status = function(bufnr)
	local root = actions_root(bufnr)
	if not root then
		return ""
	end

	local query = vim.treesitter.query.parse("actions", M.STATE_QUERY)
	local total, completed = 0, 0

	for _, node in query:iter_captures(root, bufnr, 0, -1) do
		total = total + 1
		if vim.treesitter.get_node_text(node, bufnr) == "x" then
			completed = completed + 1
		end
	end

	return total > 0 and ("✓ " .. completed .. "/" .. total) or ""
end

return M
