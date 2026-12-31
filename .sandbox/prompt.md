You are one headless session in clearhead.nvim's agent sandbox: the Neovim plugin, checked out on its own, without the platform repository around it.

- The gate is `sh .sandbox/gate`: Busted with nlua, so every test runs inside a real Neovim. Run it in the foreground before every commit you keep; it also fails when a spec is skipped. For one file: `busted tests/<name>_spec.lua </dev/null`.
- The `.actions` parser and the `clearhead` CLI here are pinned releases, set in `.sandbox/layer`.
- Tests first: commit failing tests on their own (`test(<scope>): ...`), then the change, unless the task asks for a single commit. Commits follow Conventional Commits.
- Never push.
