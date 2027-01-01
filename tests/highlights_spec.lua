local assert = require("luassert")

-- What you see of an action: the color and icon each part gets. Needs the real actions parser.
describe("an action's colors", function()
	vim.opt.runtimepath:prepend(vim.fn.getcwd())

	local lines = {
		"[-] Write it =draft $Why it matters.$ !1 *book +desk <outline #01a2ce6f-df73-706b-b1ce-7da144a95758",
		"    >[x] Read it =read $Done already.$ !3 #01a2ce6f-df73-706b-b1ce-7da144a95759",
	}

	-- The capture that wins at the text (the last one, at the highest priority), and the icon shown there instead.
	local function at(row, text)
		local col = assert(lines[row]:find(text, 1, true), text) - 1
		local capture, icon, best = nil, nil, -1
		for _, found in ipairs(vim.treesitter.get_captures_at_pos(0, row - 1, col)) do
			local priority = tonumber(found.metadata.priority) or 100
			local own = found.metadata[found.id] or {}
			icon = own.conceal or found.metadata.conceal or icon
			if vim.startswith(found.capture, "clearhead.") and priority >= best then
				capture, best = found.capture, priority
			end
		end
		return capture, icon
	end

	local function show()
		vim.cmd("enew!")
		vim.bo.filetype = "actions"
		vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
		if not pcall(vim.treesitter.start, 0, "actions") then
			return false
		end
		vim.treesitter.get_parser(0, "actions"):parse()
		return true
	end

	after_each(function()
		vim.cmd("bwipeout!")
	end)

	it("tells an open action's parts apart", function()
		if not show() then
			return pending("actions tree-sitter parser is not installed")
		end
		for text, name in pairs({
			["-]"] = "state.progress",
			["Write"] = "name",
			["draft"] = "alias",
			["Why"] = "description",
			["1 *book"] = "urgent",
			["book"] = "story",
			["desk"] = "context",
			["outline"] = "predecessor",
		}) do
			assert.are.equal("clearhead." .. name, (at(1, text)), text)
		end
	end)

	it("dims every part of a closed action", function()
		if not show() then
			return pending("actions tree-sitter parser is not installed")
		end
		for _, text in ipairs({ "x]", "Read", "read", "Done", "3 #" }) do
			assert.are.equal("clearhead.closed", (at(2, text)), text)
		end
	end)

	it("marks what it waits on with an icon", function()
		if not show() then
			return pending("actions tree-sitter parser is not installed")
		end
		assert.are.equal(vim.fn.nr2char(0xF051F), (select(2, at(1, "<outline"))))
	end)

	it("puts an icon on a mark and leaves its value readable", function()
		if not show() then
			return pending("actions tree-sitter parser is not installed")
		end
		for mark, value in pairs({ ["!1"] = "1 *", ["*book"] = "book", ["+desk"] = "desk", ["<outline"] = "outline" }) do
			assert.is_truthy((select(2, at(1, mark))), mark)
			assert.is_nil((select(2, at(1, value))), value)
		end
	end)

	it("hides the id and the created date, which every action has", function()
		lines[3] = "[ ] Plain ^2026-01-02T09:00 #01a2ce6f-df73-706b-b1ce-7da144a95760"
		if not show() then
			return pending("actions tree-sitter parser is not installed")
		end
		for _, text in ipairs({ "^2026", "2026", "#01a2", "01a2" }) do
			assert.are.equal("", (select(2, at(3, text))), text)
		end
	end)

	it("gives every name a color from the theme, and keeps one you set", function()
		vim.api.nvim_set_hl(0, "@clearhead.alias", { link = "Title" })
		require("clearhead.highlights").setup()
		local query = table.concat(vim.fn.readfile("queries/actions/highlights.scm"), "\n")
		for name in query:gmatch("@clearhead[%w.]+") do
			assert.is_truthy(vim.api.nvim_get_hl(0, { name = name }).link, name .. " has no color")
		end
		assert.are.equal("Title", vim.api.nvim_get_hl(0, { name = "@clearhead.alias" }).link)
	end)
end)
