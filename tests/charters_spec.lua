local assert = require("luassert")
local clearhead = require("clearhead")
local config = require("clearhead.config")
local mappings = require("clearhead.mappings")

local ID = "01a2ce6f-df73-706b-b1ce-7da144a9575"

-- A stand-in `clearhead`: answers the reads, and records what it is told to do.
local FAKE_CLI = [[#!/bin/sh
case "$1 $2" in
"debug ") echo '{"workspace":{"workspace_name":"proj"}}' ;;
"read charters") echo '{"charters":[
  {"alias":"proj","id":"id-root","title":"Project","state":"active","parent":null},
  {"alias":"work","id":"id-work","title":"Work","state":"active","parent":"proj"},
  {"alias":"later","id":"id-later","title":"Later","state":"new","parent":"proj"},
  {"alias":"old","id":"id-old","title":"Old","state":"closed","parent":"proj"}]}' ;;
"add charter") echo "$*" >>"$0.log"; echo '{"kind":"added","id":"urn:uuid:id-made"}' ;;
"locate id-made") echo "[{\"file\":\"$(dirname "$0")/.clearhead/charters/made.md\"}]" ;;
*) echo "$*" >>"$0.log" ;;
esac
]]

describe("charters", function()
	vim.opt.runtimepath:prepend(vim.fn.getcwd())
	local original_bin, select, input
	local root, script, notified, offered, answers

	local function log()
		return vim.fn.filereadable(script .. ".log") == 1 and vim.fn.readfile(script .. ".log") or {}
	end

	-- False when the parser the plugin needs is not installed.
	local function open(name)
		vim.cmd.edit(root .. "/.clearhead/charters/" .. name)
		return pcall(vim.treesitter.get_parser, 0, "actions") and vim.treesitter.get_parser(0, "actions") ~= nil
	end

	before_each(function()
		root = vim.uv.fs_realpath(vim.fn.tempname():match("^(.*)/")) .. "/charters-" .. math.random(1e9)
		vim.fn.mkdir(root .. "/.clearhead/charters/work", "p")
		vim.fn.writefile({
			"[ ] One #" .. ID .. "1",
			"    >[ ] Kid #" .. ID .. "2",
			"[ ] Two #" .. ID .. "3",
			"[ ] Bare",
		}, root .. "/.clearhead/charters/work.actions")
		vim.fn.writefile({ "[ ] Top #" .. ID .. "4" }, root .. "/.clearhead/charters/next.actions")
		vim.fn.writefile({ "# Work" }, root .. "/.clearhead/charters/work.md")
		script = root .. "/fake"
		vim.fn.writefile(vim.split(FAKE_CLI, "\n", { plain = true }), script)
		vim.fn.setfperm(script, "rwx------")
		original_bin, select, input = config.get_bin_path, vim.ui.select, vim.ui.input
		config.get_bin_path = function()
			return script
		end
		notified, offered, answers = {}, {}, {}
		vim.ui.select = function(items, opts, choose)
			local shown = vim.tbl_map(opts.format_item or tostring, items)
			table.insert(offered, shown)
			local wanted = table.remove(answers, 1)
			for index, text in ipairs(shown) do
				if wanted and text:find(wanted, 1, true) then
					return choose(items[index], index)
				end
			end
			choose(nil)
		end
		vim.ui.input = function(opts, answer)
			table.insert(offered, opts.prompt)
			answer(table.remove(answers, 1))
		end
		stub(vim, "notify", function(message)
			table.insert(notified, message)
		end)
	end)

	after_each(function()
		config.get_bin_path, vim.ui.select, vim.ui.input = original_bin, select, input
		vim.notify:revert()
		vim.cmd("silent! %bwipeout!")
		vim.fn.delete(root, "rf")
	end)

	it("moves the action to the charter you pick, offering a new one first and no closed one", function()
		if not open("work.actions") then
			return pending("actions tree-sitter parser is not installed")
		end
		answers = { "Later" }
		clearhead.move_actions(1)
		assert.are.same({ { "+ New charter…", "Later  (new)", "Project" } }, offered)
		assert.are.same({ "move action --to #id-later -- #" .. ID .. "1" }, log())
		assert.matches("^Moved 1 action to Later", notified[1])
	end)

	it("offers the charters of attached workspaces, from either side, and saves nothing over", function()
		-- An inner project attached to this one: here the CLI sees both, there only its own.
		local inner = root .. "/inner"
		vim.fn.mkdir(inner .. "/.clearhead/charters", "p")
		vim.fn.writefile({ "[ ] Deep #" .. ID .. "5" }, inner .. "/.clearhead/charters/next.actions")
		vim.fn.writefile(
			vim.split(
				([[#!/bin/sh
inner='{"alias":"inner","id":"id-inner","title":"Inner","state":"active"}'
outer='{"alias":"work","id":"id-work","title":"Work","state":"active"},{"alias":"proj","id":"id-root","title":"Project","state":"active"}'
here=$(basename "$PWD")
case "$1 $2" in
"debug ") echo "{\"workspace\":{\"workspace_name\":\"$here\"}}" ;;
"read charters")
  if [ "$here" = inner ]; then echo "{\"charters\":[$inner]}"
  elif [ "$5" = --workspace ]; then echo "{\"charters\":[$outer]}"
  else echo "{\"charters\":[$outer,$inner]}"; fi ;;
"locate id-inner") echo '[{"id":"id-inner","file":"ROOT/inner/.clearhead/charters/next.actions"}]' ;;
"locate id-work") echo '[{"id":"id-work","file":"ROOT/.clearhead/charters/work.md"},{"id":"id-root","file":"ROOT/.clearhead/charters/next.actions"}]' ;;
*) echo "$here: $*" >>"$0.log" ;;
esac]]):gsub("ROOT", root),
				"\n",
				{ plain = true }
			),
			script
		)
		if not open("work.actions") then
			return pending("actions tree-sitter parser is not installed")
		end
		answers = { "[inner] Inner" }
		clearhead.move_actions(1)
		assert.are.same({ "+ New charter…", "Project", "[inner] Inner" }, offered[1])
		vim.cmd.edit(inner .. "/.clearhead/charters/next.actions")
		answers = { "Work" }
		clearhead.move_actions(1)
		local name = vim.fn.fnamemodify(root, ":t")
		assert.are.same({
			name .. ": move action --to #id-inner -- #" .. ID .. "1",
			name .. ": move action --to #id-work -- #" .. ID .. "5",
		}, log())
		local unsaved = vim.fn.bufadd(root .. "/.clearhead/charters/next.actions")
		vim.fn.bufload(unsaved)
		vim.api.nvim_buf_set_lines(unsaved, 0, -1, false, { "[ ] New" })
		answers = { "Work" }
		clearhead.move_actions(1)
		assert.matches("^clearhead: save next.actions in ", notified[#notified])
		assert.are.equal(2, #log())
	end)

	it("makes the charter first when you ask for a new one", function()
		if not open("work.actions") then
			return pending("actions tree-sitter parser is not installed")
		end
		answers = { "+ New", "Fresh start" }
		clearhead.move_actions(1, 3)
		assert.are.equal("New charter under Work: ", offered[2])
		assert.are.same({
			"add charter --parent work -- Fresh start",
			"move action --to #id-made -- #" .. ID .. "1 #" .. ID .. "3",
		}, log())
	end)

	it("asks whether a child goes alone or with its tree", function()
		if not open("work.actions") then
			return pending("actions tree-sitter parser is not installed")
		end
		answers = { "alone", "Project" }
		clearhead.move_actions(2)
		answers = { "All of “One”", "Project" }
		clearhead.move_actions(2)
		assert.are.same({
			"move action --to #id-root --as-root -- #" .. ID .. "2",
			"move action --to #id-root -- #" .. ID .. "1",
		}, log())
	end)

	it("moves nothing when you back out, a file is unsaved, or an action has no id", function()
		if not open("work.actions") then
			return pending("actions tree-sitter parser is not installed")
		end
		clearhead.move_actions(1)
		answers = { "+ New" }
		clearhead.move_actions(1)
		answers = { "Later" }
		clearhead.move_actions(4)
		assert.matches("no id yet", notified[#notified])
		vim.api.nvim_buf_set_lines(0, -1, -1, false, { "[ ] Unsaved" })
		clearhead.move_actions(1)
		assert.matches("save work.actions", notified[#notified])
		assert.are.same({}, log())
	end)

	it("puts a new charter under the one you are in, and opens it", function()
		for path, parent in pairs({
			["work.actions"] = "--parent work ",
			["work.md"] = "--parent work ",
			["work/"] = "--parent work ",
			["next.actions"] = "",
			[""] = "",
			["../"] = "",
			["../../"] = "",
		}) do
			vim.fn.delete(script .. ".log")
			vim.cmd.enew()
			vim.api.nvim_buf_set_name(
				0,
				vim.fs.normalize(root .. "/.clearhead/charters/" .. path) .. (path == "" and "/" or "")
			)
			clearhead.new_charter("A title")
			assert.are.same({ "add charter " .. parent .. "-- A title" }, log(), path)
			assert.are.equal("made.md", vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":t"))
			vim.cmd("silent! %bwipeout!")
		end
	end)

	it("maps the key in a workspace's directory listing and no other", function()
		local function mapped(path)
			local bufnr = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_name(bufnr, path)
			clearhead._setup_directory_buffer(bufnr)
			return vim.api.nvim_buf_call(bufnr, function()
				return vim.fn.maparg("<localleader>c", "n", false, true).rhs
			end)
		end
		assert.are.equal(mappings.plug("new-charter"), mapped(root .. "/.clearhead/charters/work"))
		assert.is_nil(mapped(vim.fn.fnamemodify(root, ":h")))
	end)
end)
