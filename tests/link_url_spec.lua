local assert = require("luassert")

-- gx reads the destination from the highlight query's url metadata
-- (queries/actions/highlights.scm). Needs the real actions parser.
describe("gx on a link", function()
	vim.opt.runtimepath:prepend(vim.fn.getcwd())

	local function urls_at(line, col)
		vim.cmd("enew!")
		vim.bo.filetype = "actions"
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { line })
		local ok = pcall(vim.treesitter.start, 0, "actions")
		if not ok then
			return nil
		end
		-- A running editor parses on redraw; a headless test parses by hand.
		vim.treesitter.get_parser(0, "actions"):parse()
		vim.api.nvim_win_set_cursor(0, { 1, col })
		return vim.ui._get_urls()
	end

	after_each(function()
		vim.cmd("bwipeout!")
	end)

	it("opens a titled link's URL, not the word under the cursor", function()
		local line = "[ ] Read $See [[refund draft|file:///home/me/My%20Docs/a%20file.pdf]] now$"
		local urls = urls_at(line, line:find("draft", 1, true))
		if not urls then
			pending("actions tree-sitter parser is not installed")
			return
		end
		assert.are.same({ "file:///home/me/My%20Docs/a%20file.pdf" }, urls)
	end)

	it("opens a shorthand link's URL", function()
		local line = "[ ] Read [[https://example.com/a]]"
		local urls = urls_at(line, line:find("example", 1, true))
		if not urls then
			pending("actions tree-sitter parser is not installed")
			return
		end
		assert.are.same({ "https://example.com/a" }, urls)
	end)
end)
