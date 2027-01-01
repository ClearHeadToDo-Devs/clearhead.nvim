; extends

; Name each link's destination for gx, as Neovim's own markdown queries do.
; The grammar conceals a titled link's URL, so the cursor sits on the label and
; gx would otherwise open the word under it. `#set! @capture url @capture` is a
; Neovim directive the tree-sitter CLI rejects, so it lives here, not in
; tree-sitter-actions.
((link
  text: (link_text) @_label
  url: (link_url) @_url)
  (#set! @_label url @_url))

((link
  url: (link_url) @_url)
  (#set! @_url url @_url))

; Colors, over the plain ones in tree-sitter-actions. lua/clearhead/highlights.lua
; says what each name looks like.
(name) @clearhead.name
(description) @clearhead.description
(alias) @clearhead.alias
(context) @clearhead.context
(story) @clearhead.story
(predecessor) @clearhead.predecessor
(predecessor "<" @clearhead.predecessor (#set! conceal "󰔟"))
(priority) @clearhead.priority
((priority value: (priority_level) @_level) @clearhead.urgent (#eq? @_level "1"))
(do_date (datetime) @clearhead.date)
(do_date (duration) @clearhead.date)
(due_date (datetime) @clearhead.date)

; An icon takes the color of the capture that sets it, so these repeat the icons
(context "+" @clearhead.context (#set! conceal "󰓹"))
(story "*" @clearhead.story (#set! conceal "󰙨"))
(priority "!" @clearhead.priority (#set! conceal "󰀦"))
((priority "!" @clearhead.urgent value: (priority_level) @_level)
  (#eq? @_level "1")
  (#set! @clearhead.urgent conceal "󰀦"))
((state_not_started) @clearhead.state.open (#set! conceal "󰄱"))
((state_in_progress) @clearhead.state.progress (#set! conceal "󰄳"))
((state_blocked) @clearhead.state.blocked (#set! conceal "󰅙"))
((state_completed) @clearhead.closed (#set! conceal "󰄵"))
((state_cancelled) @clearhead.closed (#set! conceal "󰪑"))

; A completed or cancelled action recedes as a whole, over its parts' colors
((_
  state: (state value: [(state_completed) (state_cancelled)])
  name: (name) @clearhead.closed)
  (#set! priority 101))

((_
  state: (state value: [(state_completed) (state_cancelled)])
  metadata: (_) @clearhead.closed)
  (#set! priority 101))

; Every action has these, so they tell you nothing: show neither. Insert mode
; on the line still shows them.
(created_date "^" @conceal (#set! conceal ""))
(id icon: (id_hash) @conceal (#set! conceal ""))
