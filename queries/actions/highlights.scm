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
