# code-annotations.nvim

Attach persistent notes to code without touching the source tree. Notes render as virtual text, are stored per-project in a sidecar JSON file, and survive restarts.

Made for reading unfamiliar code: you leave "what is this?" and "check this later" markers where the question came up, instead of putting them in comments that would end up in a commit.

## Features

- Annotate the current line or a visual selection
- **Symbol annotations via LSP** — annotate a variable once and the note appears at *every* reference to it, across files
- Rendered with extmarks, so notes follow the line as you edit above them
- Hover that shows LSP type information and your note in one float
- Resolve / unresolve, so a note can be marked answered without deleting it
- Telescope picker, with a quickfix fallback
- Export unresolved notes with their code snippets — hand the file straight to a coding agent
- Nothing is written into the project, so notes never show up in `git status`

## Requirements

- Neovim 0.10+
- Optional: a language server, for symbol annotations
- Optional: [telescope.nvim](https://github.com/nvim-telescope/telescope.nvim) for the annotation picker

## Installation

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "killinsun/code-annotations.nvim",
  opts = {},
  keys = {
    { "<leader>an", mode = { "n", "v" }, desc = "Add annotation" },
    { "<leader>al", desc = "List annotations" },
  },
}
```

### Local development

```lua
{
  dir = vim.fn.expand("~/src/github.com/killinsun/code-annotations.nvim"),
  name = "code-annotations.nvim",
  opts = {},
}
```

## Annotation kinds

**line** — anchored to a line range in one file.

**symbol** — anchored to an LSP symbol. When the cursor is on a symbol, `textDocument/definition` resolves its definition and `textDocument/references` collects every reference, so one note shows up wherever that symbol appears. Falls back to the definition line alone when no reference-capable client is attached, and to a line annotation when no language server answers.

## Configuration

```lua
require("code-annotations").setup({
  -- Custom storage directory (default: ~/.code-annotations/<project-slug>/)
  store_dir = nil,
  -- Notify on BufEnter when unresolved annotations exist
  notify_unresolved = true,
  -- Debounce for re-rendering after edits
  render_debounce_ms = 200,
})
```

Data is stored at `~/.code-annotations/<project-slug>/annotations.json`, where `<project-slug>` is the absolute project root with `/` replaced by `-`. The file is removed automatically when the last annotation in a project is deleted.

## Suggested mappings

```lua
local ca = require("code-annotations")

vim.keymap.set("n", "<leader>an", ca.add_at_cursor, { desc = "Annotate line / symbol" })

-- Leave visual mode first so '< and '> are set
vim.keymap.set("v", "<leader>an", function()
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "x", false)
  ca.add_visual()
end, { desc = "Annotate selection" })

vim.keymap.set("n", "<leader>ar", ca.toggle_resolve_at_cursor, { desc = "Toggle resolved" })
vim.keymap.set("n", "<leader>ad", ca.delete_at_cursor, { desc = "Delete annotation" })
vim.keymap.set("n", "<leader>al", ca.list, { desc = "List annotations" })
vim.keymap.set("n", "<leader>ax", ca.export_to_file, { desc = "Export" })
vim.keymap.set("n", "<leader>ap", ca.show_path, { desc = "Storage path" })
```

### Hover with annotations

`hover()` shows LSP hover and the note for the current line together. With no note it behaves exactly like `vim.lsp.buf.hover()`, so it works as a drop-in replacement in your `LspAttach` handler:

```lua
vim.keymap.set("n", "<leader>k", function()
  local ok, ca = pcall(require, "code-annotations")
  if ok and ca.hover then
    ca.hover()
  else
    vim.lsp.buf.hover({ border = "single" })
  end
end, { buffer = args.buf, desc = "Hover + annotation" })
```

## API

| Function | Description |
|----------|-------------|
| `add_at_cursor()` | Prompt and annotate current line (symbol when LSP resolves one) |
| `add_visual()` | Prompt and annotate visual selection |
| `delete_at_cursor()` | Remove annotation at cursor |
| `toggle_resolve_at_cursor()` | Toggle resolved state |
| `hover()` | LSP hover + annotation in one float |
| `list()` | Open annotation list (Telescope / quickfix) |
| `export()` | Return unresolved annotations with `code_snippet` |
| `export_to_file()` | Write that list as JSON next to the sidecar file |
| `show_path()` | Show and copy the storage path |
| `get_all()` / `get_for_file()` / `get_unresolved_for_file()` | Queries |

See `:help code-annotations` for the full reference.

## Export for AI review

`export_to_file()` writes every unresolved note, with the code it points at, to `~/.code-annotations/<project-slug>/export.json`. Because the questions carry their own context, the file can be handed straight to a coding agent:

```bash
claude -p "Answer each question in this file" < export.json
```

Together with resolve/unresolve this gives a plain read-code loop: mark what you do not understand, export, get answers, resolve.

## Highlight groups

| Group | Default |
|-------|---------|
| `CodeAnnotationSign` | links to `DiagnosticWarn` |
| `CodeAnnotationText` | links to `DiagnosticWarn` |
| `CodeAnnotationResolved` | links to `Comment` |

## License

MIT
