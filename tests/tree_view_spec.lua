local assert = require("luassert")
local query = require("clearhead.query")
local tree_view = require("clearhead.tree_view")

describe("tree view", function()
	local original_run_tree
	local root
	local data_root
	local charter_root
	local tree

	before_each(function()
		root = vim.fn.tempname()
		data_root = root .. "/.clearhead"
		charter_root = data_root .. "/charters"
		vim.fn.mkdir(charter_root .. "/work", "p")
		vim.fn.writefile({ "# Work" }, charter_root .. "/work/README.md")
		vim.fn.writefile({ "[ ] Ship" }, charter_root .. "/work/next.actions")

		tree = {
			{
				id = "urn:uuid:charter",
				kind = "charter",
				name = "Work",
				data_root = data_root,
				source_file = "charters/work/README.md",
				children = {
					{
						id = "urn:uuid:action",
						kind = "action",
						name = "Ship",
						status = "NotStarted",
						data_root = data_root,
						source_file = "charters/work/next.actions",
						source_line = 1,
					},
				},
			},
		}

		original_run_tree = query.run_tree
		---@diagnostic disable-next-line: duplicate-set-field
		query.run_tree = function(name, callback)
			assert.are.equal("work-map", name)
			callback(tree)
		end
	end)

	after_each(function()
		query.run_tree = original_run_tree
		vim.fn.delete(root, "rf")
	end)

	it("renders, toggles, jumps to sources, and reuses its buffer", function()
		tree_view.open("work-map")
		local tree_buf = vim.api.nvim_get_current_buf()
		local tree_win = vim.api.nvim_get_current_win()
		local lines = vim.api.nvim_buf_get_lines(tree_buf, 0, -1, false)
		assert.are.equal(2, #lines)
		assert.is_truthy(lines[1]:find("Work", 1, true))
		assert.is_truthy(lines[2]:find("Ship", 1, true))

		vim.api.nvim_win_set_cursor(tree_win, { 1, 0 })
		tree_view.toggle(tree_buf)
		assert.are.equal(1, #vim.api.nvim_buf_get_lines(tree_buf, 0, -1, false))
		tree_view.toggle(tree_buf)

		vim.api.nvim_win_set_cursor(tree_win, { 1, 0 })
		tree_view.jump(tree_buf)
		assert.are.equal(charter_root .. "/work/README.md", vim.api.nvim_buf_get_name(0))

		vim.api.nvim_set_current_win(tree_win)
		vim.api.nvim_win_set_cursor(tree_win, { 2, 0 })
		tree_view.jump(tree_buf)
		assert.are.equal(charter_root .. "/work/next.actions", vim.api.nvim_buf_get_name(0))

		tree_view.open("work-map")
		assert.are.equal(tree_buf, vim.api.nvim_get_current_buf())
	end)
end)

describe("tree view charter management", function()
	local config = require("clearhead.config")
	local original_bin, original_run_tree, root, log, runs

	before_each(function()
		root = vim.fn.tempname()
		local data_root = root .. "/.clearhead"
		vim.fn.mkdir(data_root .. "/charters/work", "p")
		vim.fn.writefile({ "# Work" }, data_root .. "/charters/work/README.md")
		log = root .. "/calls.log"
		vim.fn.writefile({ "#!/bin/sh", 'echo "$PWD|$*" >> ' .. log }, root .. "/fake", "")
		vim.fn.setfperm(root .. "/fake", "rwxr-xr-x")
		original_bin = config.get_bin_path
		config.get_bin_path = function()
			return root .. "/fake"
		end
		runs = 0
		original_run_tree = query.run_tree
		query.run_tree = function(_, callback)
			runs = runs + 1
			callback({
				{
					id = "urn:uuid:aaaa",
					kind = "charter",
					name = "Work",
					data_root = data_root,
					source_file = "charters/work/README.md",
					children = {
						{ id = "urn:uuid:bbbb", kind = "action", name = "Ship", status = "NotStarted" },
					},
				},
			})
		end
		tree_view.open("work-map")
		runs = 0
	end)

	after_each(function()
		query.run_tree = original_run_tree
		config.get_bin_path = original_bin
		vim.cmd("silent! bwipeout!")
		vim.fn.delete(root, "rf")
	end)

	local function calls()
		return vim.fn.filereadable(log) == 1 and vim.fn.readfile(log) or {}
	end
	local function at(line)
		vim.api.nvim_win_set_cursor(0, { line, 0 })
	end
	local cwd = function()
		return vim.uv.fs_realpath(root)
	end

	it("sets a charter's state from its line, in its workspace, and redraws", function()
		at(1)
		tree_view.set_state(0, "active")
		assert.are.same({ cwd() .. "|update charter #aaaa --state active" }, calls())
		assert.are.equal(1, runs)
	end)

	it("closes, archives and jots on the charter under the cursor", function()
		at(1)
		tree_view.close(0)
		tree_view.archive(0)
		tree_view.jot(0, "hello there")
		assert.are.same({
			cwd() .. "|close charter #aaaa",
			cwd() .. "|archive charter #aaaa",
			cwd() .. "|jot charter #aaaa -- hello there",
		}, calls())
		assert.are.equal(3, runs)
	end)

	it("adds a charter under the one on the line", function()
		at(1)
		tree_view.new_charter(0, "Fresh")
		assert.are.same({ cwd() .. "|add charter --parent #aaaa -- Fresh" }, calls())
		assert.are.equal(1, runs)
	end)

	it("refuses action lines without running anything", function()
		at(2)
		tree_view.close(0)
		tree_view.set_state(0, "active")
		assert.are.same({}, calls())
		assert.are.equal(0, runs)
	end)

	it("maps the keys in the tree buffer", function()
		local function has(lhs)
			return vim.fn.maparg(lhs, "n", false, true).buffer == 1
		end
		for _, key in ipairs({ "s", "c", "C", "A", "J" }) do
			assert.is_true(has(key), key)
		end
	end)
end)
