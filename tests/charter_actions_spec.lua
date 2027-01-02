local assert = require("luassert")

describe("jumping from a charter document to its actions file", function()
	local clearhead = require("clearhead")
	local config = require("clearhead.config")
	local mappings = require("clearhead.mappings")
	local charters, saved, warned, notify

	before_each(function()
		saved = config.values
		config.values = vim.tbl_extend("force", saved, { nvim_lsp_enable = false, nvim_default_mappings = true })
		clearhead._plugin_init()
		charters = vim.fn.tempname() .. "/proj/.clearhead/charters"
		vim.fn.mkdir(charters .. "/work", "p")
		for _, file in ipairs({ "README.md", "next.actions", "health.md", "health.actions", "work/README.md", "work/next.actions", "work/obs.md" }) do
			vim.fn.writefile({ "x" }, charters .. "/" .. file)
		end
		warned, notify = {}, vim.notify
		vim.notify = function(msg)
			table.insert(warned, msg)
		end
	end)

	after_each(function()
		config.values = saved
		vim.notify = notify
	end)

	local function jump_from(file)
		vim.cmd.edit(vim.fn.fnameescape(charters .. "/" .. file))
		clearhead.open_charter_actions(0)
		return vim.fn.resolve(vim.api.nvim_buf_get_name(0))
	end

	local function real(file)
		return vim.fn.resolve(charters .. "/" .. file)
	end

	it("goes from the root README to next.actions", function()
		assert.are.equal(real("next.actions"), jump_from("README.md"))
	end)

	it("goes from a charter's README to the next.actions beside it", function()
		assert.are.equal(real("work/next.actions"), jump_from("work/README.md"))
	end)

	it("goes from <name>.md to <name>.actions", function()
		assert.are.equal(real("health.actions"), jump_from("health.md"))
	end)

	it("warns and stays put when the charter has no actions file", function()
		assert.are.equal(real("work/obs.md"), jump_from("work/obs.md"))
		assert.are.equal(1, #warned)
	end)

	it("maps <localleader>g in charter documents", function()
		vim.cmd.edit(vim.fn.fnameescape(charters .. "/health.md"))
		clearhead._setup_markdown_buffer(0)
		assert.are.equal("<Plug>(clearhead-charter-actions)", vim.fn.maparg("<localleader>g", "n", false, true).rhs)
		assert.is_function(vim.fn.maparg(mappings.plug("charter-actions"), "n", false, true).callback)
	end)
end)
