-- What each part of an action looks like. queries/actions/highlights.scm marks the parts with these names; here each
-- borrows a group that every colorscheme sets, so it follows the theme. Set one yourself to change it, for example
--   vim.api.nvim_set_hl(0, "@clearhead.alias", { link = "Special" })
local M = {}

M.links = {
	["@clearhead.name"] = "@markup.strong",
	["@clearhead.description"] = "Comment",
	["@clearhead.closed"] = "Comment", -- all of a completed or cancelled action
	["@clearhead.alias"] = "Label",
	["@clearhead.predecessor"] = "Special",
	["@clearhead.context"] = "Function",
	["@clearhead.story"] = "Type",
	["@clearhead.priority"] = "Number",
	["@clearhead.urgent"] = "DiagnosticError", -- priority 1
	["@clearhead.date"] = "Number",
	["@clearhead.state.open"] = "Normal",
	["@clearhead.state.progress"] = "DiagnosticWarn",
	["@clearhead.state.blocked"] = "DiagnosticError",
}

function M.setup()
	for name, link in pairs(M.links) do
		vim.api.nvim_set_hl(0, name, { link = link, default = true })
	end
end

return M
