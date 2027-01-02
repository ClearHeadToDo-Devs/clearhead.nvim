# clearhead.nvim

Neovim plugin for the [ClearHead](https://github.com/ClearHeadToDo-Devs/clearhead-cli) action management framework. Provides filetype support, LSP integration, and editor-native commands for working with `.actions` files.

## Requirements

- Neovim 0.10+
- `nvim-treesitter` with the `actions` grammar installed
- `clearhead-lsp` on `PATH` (or set `nvim_lsp_binary_path`) for document intelligence
- `clearhead` CLI v0.4.0+ for query views and mutations such as complete, normalize, archive, and unarchive

During the extraction transition, the plugin can temporarily fall back to `clearhead start lsp` when the standalone server is unavailable.

## Installation

Using [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "ClearHeadToDo-Devs/clearhead.nvim",
  ft = { "actions", "markdown" },
  cmd = "Clearhead",
}
```

The plugin works without calling `setup()`. Commands are registered from `plugin/`, and buffer-local behavior is applied from `ftplugin/`.

Use `:Clearhead add action` for a floating capture outline. Enter a root action, indent any subtasks, and press `<C-s>` to append the whole structure to the default capture file (the root charter's `charters/next.actions`, or `nvim_inbox_file` if set). Blank lines and optional Markdown bullets are ignored.

Use `:Clearhead query tree` for a graph-backed charter/action work map. The read-only view opens source files with `<CR>`, toggles branches with `<Space>`, and re-runs the tree query with `r`. On a charter line, `s` sets its state, `c` adds a charter under it, `C` closes it, `A` archives it and `J` jots a note; each runs one `clearhead` command in the workspace that owns the line and redraws the tree.

Use `:Clearhead jot <text>` to record a note on the current charter, and `:Clearhead debug` to see which workspace the CLI resolved and why.

Use `:Clearhead query graph` for the dependency network as an actual DOT buffer. Press `p` to render it to SVG through Graphviz, `r` to refresh, or edit/copy the DOT with the normal Neovim ecosystem.

## Setup

`setup()` is optional and only needed when you want Lua-side overrides in addition to the shared ClearHead config file and environment variables.

```lua
require("clearhead").setup({
  -- all options are optional; these are the defaults
  default_file          = "next.actions", -- relative to charters/
  additional_workspaces = {},        -- extra workspace roots to surface in pickers/LSP
  nvim_auto_normalize   = true,      -- assign missing UUIDs on save
  nvim_format_on_save   = true,      -- format via LSP on BufWritePre
  nvim_archive_on_save  = false,     -- move fully closed root trees after each save
  nvim_lsp_enable       = true,      -- auto-attach clearhead-lsp
  nvim_lsp_binary_path  = "",        -- explicit clearhead-lsp path (auto-detected)
  nvim_inbox_file       = "",        -- nvim-only capture path override
  nvim_default_mappings = true,      -- enable <localleader> keybindings
  nvim_indent_style     = "spaces", -- buffer-local indent style for .actions
  nvim_indent_width     = 4,         -- buffer-local indent width for .actions
  nvim_root_on_navigate = "lcd",     -- cwd on navigate: "lcd"|"tcd"|"cd"|false
})
```

### Indentation and formatting

`clearhead.nvim` formats through the ClearHead LSP, and the LSP formatter uses the current buffer indent options supplied by Neovim. To keep formatting predictable, the plugin sets buffer-local defaults for `.actions` files:

- `expandtab = true`
- `shiftwidth = 4`
- `tabstop = 4`
- `softtabstop = 4`

You can override that behavior with `nvim_indent_style = "tabs"` or by changing `nvim_indent_width` in `setup()` or `config.json`.

### Workspace discovery

The picker commands combine several sources:

- the user workspace (`data_dir`)
- any ancestor project workspaces discovered by walking up from the current buffer
- direct child repos inside an enclosing higher-order project workspace
- any `additional_workspaces` you configure explicitly

Picker file discovery is recursive under `charters/`, so nested charter hierarchies are included instead of only top-level files.

For root-charter files like `charters/next.actions`, the picker shows the workspace/project name rather than the literal directory name `charters`.

### Working directory

The navigation commands (`:Clearhead open root|project|workspace`) and the pickers set the target window's working directory to the workspace root of what they open, so cwd-scoped tools (telescope, ripgrep, git) stay scoped to that workspace. Resolution follows the two-path rule: a project workspace roots at the project directory (the parent of its `.clearhead/`), while the user workspace (`data_dir`, which holds `charters/` directly, with no `.clearhead/` marker) roots at itself.

`nvim_root_on_navigate` controls how: `"lcd"` (default, window-local — never disturbs other windows), `"tcd"` (tab-local), `"cd"` (global), or `false` to leave the working directory entirely alone. Even when disabled, `require("clearhead").workspace_root(path)` still exposes the resolver so you can wire your own cwd policy.

### Keymaps

Every keymap is a `<Plug>(clearhead-*)` mapping, and the `<localleader>` defaults are buffer-local maps onto those names. To change a key, map its `<Plug>` yourself; that default is then skipped and the others stay:

```lua
vim.keymap.set("n", "<localleader>c", "<Plug>(clearhead-complete)")
```

The full list is in `:h clearhead-mappings`.

### Charter markdown mappings

When you open a charter markdown file (`charters/*.md` or `charters/**/README.md`), charter-scoped mappings are available there too, including:

- `<localleader>g` go to the charter's actions file (`README.md` → `next.actions`, `<name>.md` → `<name>.actions`)
- `<localleader>A` archive current charter
- `<localleader>C` close current charter
- `<localleader>m` move the action, or the selected ones, to another charter or a new one
- `<localleader>c` new charter under this one, also from a directory listing
- `<localleader>s` / `<localleader>S` open the charter pickers
- `<localleader>q` quick-add an indented action outline to the default capture file
- `<localleader>p` / `<localleader>P` workspace navigation

## Closing, reopening, and moving history

Closing changes state in place; it does not archive. In Core v0.4.0, `clearhead complete action <ref>` and `cancel action <ref>` close only the target, while `reopen action <ref>` reopens only the target in the active file. Add `--cascade` to include descendants. A close cascade forces its target to the requested state, but preserves already-closed descendants' states and dates, even when walking through them to reach open grandchildren. A target already in the requested state keeps its date. The editor's `<localleader>X` / `set_state_tree(..., "x")` follows this close-cascade rule; ordinary state mappings edit one line.

A `<ref>` is an alias or a UUID reference: `'#<prefix>'` (4+ hex digits) or `'#<uuid>'`, quoted in a shell because `#` starts a comment, or `urn:uuid:<uuid>`, which needs no quotes. A bare UUID is read as an alias. Inside Neovim, `:Clearhead` takes `#0195a1b2` unquoted.

`clearhead archive action <ref>` moves one fully closed root tree to its `.completed.actions` sibling; `archive actions` sweeps all eligible roots. Neither moves a child on its own, nor a root with open descendants. `<localleader>a` saves and sweeps the current active file.

Use `:Clearhead unarchive action <ref>` to move a whole archived root tree back without changing states or dates. Add `--reopen` to reopen only the root, or `--reopen --cascade` to reopen it and all closed descendants, clearing their completion dates. A non-root is refused with its root named; `--cascade` requires `--reopen`. CLI scoping flags and `--dry-run` are forwarded. Save modified `.actions` buffers first; the command runs synchronously and refreshes clean buffers without saving them.

**Archive-on-save is unchanged:** off by default. With `nvim_archive_on_save = true`, a plain unarchive holds only until the next save of that active file, even if the edit is elsewhere. The fully closed tree is swept back by design, preserving states, dates, and links. Reopen the root before saving (or use `--reopen`) to keep it active. Reopening only the root can produce the normal W003 warning over its still-closed children. Reopening an archived action directly is refused: unarchive its root first.

### Habit files

`<charter>.habits.actions` (or `next.habits.actions` for root/directory charters)
shares the charter's syntax, navigation stem and formatting support. Habit
roots and their template children are not live Actions: the active-file picker
excludes them and archive-on-save never sweeps their lines. Explicit archival
from a habits buffer routes to **archive charter**, moving the habits file with
its charter rather than treating its children as executable work.

## Documentation

Full reference and tutorial in the built-in help:

```vim
:help clearhead
```

Covers setup, all keybindings, commands, LSP capabilities, the `.actions` format, workspace layout, daily workflow, archiving lifecycle, and the Lua API.

## Development

The test suite uses upstream [Busted](https://lunarmodules.github.io/busted/) inside Neovim through `nlua`; it does not depend on Plenary's retired test adapter. Install the Lua 5.1 test dependencies and run the suite with:

```sh
luarocks --lua-version=5.1 install --local busted 2.3.0-1
luarocks --lua-version=5.1 install --local nlua 0.3.2-1
eval "$(luarocks --lua-version=5.1 path)"
busted tests
```

The living-loop integration test runs when `clearhead` is on `PATH`; otherwise Busted reports it as pending. To install the repository's pre-push gate:

```sh
git config core.hooksPath .githooks
```

## License

MIT — see [LICENSE](LICENSE).
