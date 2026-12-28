# markdown-modern

[![CI](https://github.com/rjprins/markdown-modern/actions/workflows/ci.yml/badge.svg)](https://github.com/rjprins/markdown-modern/actions/workflows/ci.yml)

Modern visual styling for Markdown buffers in Emacs.

![markdown-modern walking through bold and italic text, adding a list item, and resizing a table as a cell is edited](images/demo.gif)

Move into text to reveal its markup, edit it, then move away to render it again.
Continue a list with `M-RET` and edit table cells while the grid adjusts as you type.

markdown-modern renders Markdown inline — headings, emphasis, code, tables, images — using text properties and overlays, in the spirit of [org-modern](https://github.com/minad/org-modern). It reveals the raw markup of the element under the cursor for editing, rather than showing raw syntax or a split-pane preview.

markdown-modern is a fork of [mark-graf](https://github.com/hyperZphere/mark-graf) by Marc Ansset.

## Features

**markdown-modern's own rendering and editing:**

- **Inline rendering** — headings, bold, italic, inline code, links and images shown in place, via text properties and overlays
- **Reveal-at-point editing** — the element under the cursor shows its raw markup (styling preserved) for editing, and re-renders when you move away; a single view mode, no source/rendered toggle
- **Viewport-driven** — built on `jit-lock`, so routine rendering follows the visible region (see [Performance](#performance))
- **GFM constructs** — tables, task lists, fenced code blocks, strikethrough, blockquotes, lists, horizontal rules
- **Mermaid diagrams** — rendered inline by a built-in, pure-Elisp SVG renderer
  (no Node or external CLI). It supports common flowchart, sequence, state,
  class and ER syntax. A diagram it cannot draw shows its source. HTML export
  shows Mermaid blocks as code.
- **Diagram viewer** — click a Mermaid diagram to zoom, pan and fit it to the
  window, then press `q` to go back.
- **LaTeX math** — inline and display math via a built-in LaTeX → Unicode converter
- **HTML export** — built in, with no external dependencies

**Wired up from Emacs built-ins or external tools:**

- **Code-block syntax highlighting** — uses the language's own major mode (`python-mode`, `rust-ts-mode`, …); requires that mode to be installed
- **Inline image display** — Emacs's built-in image support, with scaling
- **SVG math** — optional, via the external `tex2svg` (MathJax-node)
- **PDF / DOCX / other export** — optional, via the external `pandoc`

Keybindings mirror markdown-mode's `C-c C-s …` conventions for familiarity — though markdown-modern is its own major mode (derived from `text-mode`), not built on markdown-mode.

## Performance

Rendering is driven by `jit-lock`, which requests visible regions as you open,
scroll and edit. After the initial parse, rendering a screenful takes about
**4 ms** across synthetic files of 500 to 25,000 lines (~600 KB at the largest
size), and reveal-at-point is sub-millisecond. The initial Tree-sitter parse and
a full-buffer render still grow with file size. Run `make bench` to measure on
your machine.

## Requirements

- Emacs 30.1 or later
- An Emacs build with Tree-sitter support
- The `markdown` and `markdown-inline` grammars (see [setup](#tree-sitter-setup))
- Git and a C compiler, to build the grammars

### Optional Dependencies

- `pandoc` - For PDF/DOCX export

## Installation

markdown-modern is not on MELPA; install it directly from this repository.

The VC and manual examples below install the latest code from the `main` branch.
To install a fixed release, use a release tarball.

### With `package-vc-install` (Emacs 30.1+, recommended)

Evaluate this in Emacs, or add it to your init file:

```elisp
(package-vc-install
 '(markdown-modern
   :url "https://github.com/rjprins/markdown-modern"
   :lisp-dir "lisp"))
```

With `use-package` (Emacs 30+):

```elisp
(use-package markdown-modern
  :vc (:url "https://github.com/rjprins/markdown-modern"
       :lisp-dir "lisp"
       :rev :newest)
  :mode ("\\.md\\'" . markdown-modern-mode))
```

`package-vc-install` follows the latest commits by default. The `:rev :newest`
setting makes `use-package` do the same. To update an existing VC installation,
run `M-x package-vc-upgrade` and select `markdown-modern`.

### From a release tarball

Download `markdown-modern-VERSION.tar` from the
[GitHub releases](https://github.com/rjprins/markdown-modern/releases).
Run `M-x package-install-file` and select the downloaded file.

### Manual

```elisp
(add-to-list 'load-path "/path/to/markdown-modern/lisp")
(require 'markdown-modern)
```

## Usage

Enable markdown-modern for markdown files by adding to your init file:

```elisp
(add-to-list 'auto-mode-alist '("\\.md\\'" . markdown-modern-mode))
```

Or activate manually with `M-x markdown-modern-mode` in any markdown buffer.

### Tree-sitter setup

After installing the package, run `M-x markdown-modern-install-grammars` once.
It installs missing `markdown` and `markdown-inline` grammars and keeps any
already installed ones that work. It replaces an incompatible grammar of the
same name, such as an older tree-sitter-markdown; restart Emacs after that. The
installer needs Git and a C compiler, and your Emacs build must include
Tree-sitter support.

On Windows, GNU's Emacs build includes Tree-sitter but no C compiler. Install
GCC first, for example with MSYS2: run `pacman -S mingw-w64-ucrt-x86_64-gcc`,
add `C:\msys64\ucrt64\bin` to your `PATH` and restart Emacs. You also need Git,
for example Git for Windows.

The installer builds version 0.4.1 of both grammars. This version works with
Tree-sitter libraries older than 0.25. Emacs 31's `markdown-ts-mode` installs
the same version. Newer grammar versions also work if your Tree-sitter library
supports them.

```elisp
(require 'markdown-modern)
(markdown-modern-install-grammars)
```

Then open a Markdown buffer or run `M-x markdown-modern-mode` again. Tree-sitter
is used automatically. Prebuilt grammars supplied by your system also work if
Emacs can find them.

Opening a buffer never downloads grammars. If one is missing or
incompatible, mode activation stops with a message naming the grammar and the
installer command. If Emacs lacks Tree-sitter support, use an Emacs build that
includes it. If you upgrade from 1.x, run the installer once and remove any old
`markdown-modern-ts--use-tree-sitter` setting from your init file.

### Quick Start

| Key | Command | Description |
|-----|---------|-------------|
| `C-c C-s b` | `markdown-modern-insert-bold` | Insert/toggle **bold** |
| `C-c C-s i` | `markdown-modern-insert-italic` | Insert/toggle *italic* |
| `C-c C-s c` | `markdown-modern-insert-code` | Insert/toggle `code` |
| `C-c C-t 2` | `markdown-modern-insert-heading-2` | Insert ## heading |
| `C-c C-l` | `markdown-modern-insert-link` | Insert link |
| `C-c C-i` | `markdown-modern-insert-image` | Insert image |
| `C-c C-e h` | `markdown-modern-export-html` | Export to HTML |

### Editing Model

markdown-modern has a single view mode. Markdown is always rendered inline; when the
cursor enters the scope of a markup element, that element's raw markup is
revealed so you can edit it in place, and re-rendered once the cursor leaves:

- On a heading line, the `#` markers appear (at the heading's size).
- Inside (or right next to) emphasis, a code span, or a link, that element's
  delimiters appear.
- On a list item or blockquote, the leading marker (`- `, `1. `, `> `) appears.
- Inside a fenced code block, the raw block is shown.
- Inside a table, the table stays a rendered grid: only the row under the cursor
  becomes editable, with its borders kept aligned to the box and re-flowing live
  as you type. The rest of the box stays drawn.

Paragraphs show their lines as written, so line commands such as `C-k` act on
what you see. Text wraps at the reading width (`markdown-modern-text-width`, 80
columns), so a long line flows like rendered Markdown and a file wrapped at a
fixed width keeps its lines.

To display single newlines in a paragraph as spaces, as a Markdown renderer
does, set `markdown-modern-join-paragraph-lines` to `t`. You can also set it for
one file, as a file-local variable. A paragraph then flows to the reading width
even when the source is wrapped across several lines. The file's text stays
unchanged. When you type in a paragraph, it shows its source lines, so a new
line you type stays on its own line. A `↵` marks each newline that will display
as a space. Once you leave the paragraph and pause, its lines join again. To
also show the source lines of the paragraph the cursor rests in, set
`markdown-modern-paragraph-reveal-delay` to a number of seconds. Two trailing
spaces or an unescaped backslash keep an explicit Markdown hard break. Blank
lines keep paragraphs separate.

Task checkboxes are the exception: they are treated as interactive widgets, not
markup to reveal. Point on a checkbox keeps the rendered `☐`/`☑`; `SPC` toggles
it, and `Backspace`/`Delete` on it removes the checkbox, leaving a plain list
item.

Plain prose is never disturbed, so moving the cursor through ordinary text does
no work. There is no source/rendered toggle to manage.

You can also reveal the element at point on demand with
`markdown-modern-toggle-element-at-point` (`C-c C-v e`).

Inside a fenced code block, `C-c '` opens a copy of the block's code in a
buffer of its own, in the language's major mode when available, as `org-mode`
does. In a list item or quote, the indentation or `>` in front of each line is
left out while you edit. Press `C-c '` again to write the code back, or
`C-c C-k` to leave the block as it was.

Click a rendered Mermaid diagram, or press `C-c C-v d`
(`markdown-modern-focus-diagram`) anywhere in its source block, to open a
focused viewer in the current window. It starts fitted to the window.

| Viewer control | Action |
|----------------|--------|
| `+` / `=` and `-` | Zoom in and out |
| `Ctrl` + mouse wheel | Zoom in and out |
| Arrow keys, mouse wheel, or left-button drag | Pan around the diagram |
| `f` | Fit the whole diagram to the window |
| `0` | Show actual size (100%) |
| `q` | Close the viewer and return to the document |

The viewer requires graphical Emacs with SVG support. Zooming and panning
leave the Markdown and its inline diagram unchanged; reopening the viewer
renders the current source.

Click a link label to follow it, or use `C-c C-o` with point anywhere in
the link, including its revealed source. Moving point into a link with the
keyboard still reveals its markup for editing.

Local file links open in the current Emacs window, with relative paths resolved
against the Markdown file's directory. For example,
`[Source](pkg/core/static_autoscaler.go#L352)` opens that file at line 352.
Line ranges such as `#L352-L365` jump to the first line; heading fragments such
as `notes.md#installation` still work. Absolute paths, local `file:` URLs and
percent-encoded filenames are supported. Missing files report an error.
Use `M-,` (`xref-go-back`) to return to the Markdown buffer.

### Navigation

| Key | Command | Description |
|-----|---------|-------------|
| `C-c C-n` | `markdown-modern-next-heading` | Next heading |
| `C-c C-p` | `markdown-modern-prev-heading` | Previous heading |
| `C-c C-u` | `markdown-modern-up-heading` | Parent heading |
| `TAB` | Context-sensitive | Fold a heading, nest a list item, next table cell |
| `S-TAB` | Context-sensitive | Fold all headings, un-nest a list item, previous table cell |

### Lists

| Key | Command | Description |
|-----|---------|-------------|
| `M-RET` | `markdown-modern-insert-list-item` | New item after the item at point and its nested items |
| `C-c <up/down>` | Move item | Swap an item, with its nested items, with the one above or below |
| `C-c <left/right>` | Promote/demote | Change an item's level, with its nested items |
| `C-c C-x C-b` | `markdown-modern-toggle-checkbox` | Toggle task checkbox |
| `SPC` (on a checkbox) | `markdown-modern-space-or-toggle-checkbox` | Toggle the checkbox under point |
| `Backspace`/`Delete` (on a checkbox) | `markdown-modern-checkbox-delete-{backward,forward}` | Remove the checkbox, keep the list item |

### Tables

Tables render as a box-drawing grid that stays drawn while you edit: the row
under the cursor becomes editable in place, its `│` borders kept pixel-aligned
to the rest of the box and re-flowing live as the cell text grows or shrinks.
Tables are sized to fit the window, so they never wrap the buffer: columns are
narrowed to fit (down to `markdown-modern-table-min-column-width`, or further
in a narrow window) and cells whose content still doesn't fit wrap onto
multiple lines. If the buffer shows in more than one window, tables fit the
narrowest one. Raise `markdown-modern-table-max-width` for natural width
instead.

| Key | Command | Description |
|-----|---------|-------------|
| `C-c \|` | `markdown-modern-insert-table` | Insert new table |
| `TAB` | `markdown-modern-table-next-cell` | Next cell; in the last cell, add a row |
| `S-TAB` | `markdown-modern-table-prev-cell` | Previous cell |

### Export

```elisp
;; Built-in HTML export (no dependencies)
M-x markdown-modern-export-html

;; Preview in browser
M-x markdown-modern-preview-html

;; Export via Pandoc (requires pandoc)
M-x markdown-modern-export-pdf
M-x markdown-modern-export-docx
```

## Customization

All options are under `M-x customize-group RET markdown-modern RET`. The faces
(`markdown-modern-heading-1` … `-6`, `-bold`, `-italic`, `-inline-code`,
`-code-block`, `-table`, …) are under `markdown-modern-faces`.

### Appearance

| Variable | Default | Description |
|----------|---------|-------------|
| `markdown-modern-heading-scale` | `(1.8 1.5 1.3 1.1 1.05 1.0)` | Height scale factors for heading levels 1–6 |
| `markdown-modern-heading-use-variable-pitch` | `t` | Headings use a variable-pitch font |
| `markdown-modern-variable-pitch` | `t` | Enable `variable-pitch-mode` (proportional prose; code/tables stay fixed-pitch) |
| `markdown-modern-visual-line` | `t` | Enable `visual-line-mode` (soft word-wrap) |
| `markdown-modern-left-margin` | `4` | Left margin width, in characters |
| `markdown-modern-join-paragraph-lines` | `nil` | Display single newlines in a paragraph as spaces, as Markdown renders them; `nil` = show lines as written |
| `markdown-modern-paragraph-reveal-delay` | `nil` | Seconds the cursor rests in a paragraph before it shows its source lines; `nil` = only while you edit it |

### Reading width

| Variable | Default | Description |
|----------|---------|-------------|
| `markdown-modern-text-width` | `80` | Maximum reading width, in columns of the buffer's default font (proportional characters under `variable-pitch-mode`, as in writeroom-mode). Text wraps there instead of at the window edge; `nil` = full window width. Left alone while `visual-fill-column-mode` or `olivetti-mode` is on |
| `markdown-modern-advise-window-splittable-p` | `t` | Advise `window-splittable-p` so new windows (`*Help*`, Magit) still open beside a wide markdown-modern window despite its reading margin; `nil` = leave `window-splittable-p` alone |
| `markdown-modern-table-max-width` | `nil` | Cap rendered table width; `nil` = fit to the narrowest window that shows the buffer (over-wide columns wrap onto multiple lines so they never wrap the buffer). Set a large number for natural width + horizontal scroll (`C-c C-v t`) |
| `markdown-modern-table-min-column-width` | `8` | Narrowest a column is shrunk to before its content wraps onto multiple lines; a narrow window can shrink it further |
| `markdown-modern-table-max-cell-lines` | `nil` | Max wrapped lines per cell (`nil` = unlimited); content past the cap ends with `…` |
| `markdown-modern-table-ascii-punctuation` | `nil` | Fold wide glyphs (`—`, `→`, `…`, …) to ASCII inside table cells. Enable if your terminal font draws them wider than one monospace cell and misaligns the box; a graphical display lines them up by itself |

### Code blocks

| Variable | Default | Description |
|----------|---------|-------------|
| `markdown-modern-code-block-syntax-highlight` | `t` | Syntax-highlight code blocks via the language's major mode |
| `markdown-modern-code-block-full-width` | `t` | Extend the code-block background to the window edge |

### Images & diagrams

| Variable | Default | Description |
|----------|---------|-------------|
| `markdown-modern-display-images` | `t` | Display images inline |
| `markdown-modern-image-max-width` | `600` | Maximum inline-image width, in pixels |
| `markdown-modern-image-max-height` | `400` | Maximum inline-image height, in pixels |
| `markdown-modern-cache-directory` | `~/.cache/markdown-modern` | Directory for cached rendered diagrams |

### Math

| Variable | Default | Description |
|----------|---------|-------------|
| `markdown-modern-math-renderer` | `text` | How to render LaTeX math: `text` (Unicode) or `svg` (via tex2svg) |
| `markdown-modern-math-block-scale` | `1.4` | Scale of display-math text relative to normal |
| `markdown-modern-tex2svg-executable` | `"tex2svg"` | Path to `tex2svg` (MathJax-node), for SVG math |

### Export

| Variable | Default | Description |
|----------|---------|-------------|
| `markdown-modern-use-pandoc` | `nil` | Use Pandoc for export when available |
| `markdown-modern-pandoc-executable` | `"pandoc"` | Path to the Pandoc executable |
| `markdown-modern-export-embed-images` | `nil` | Embed images as base64 in HTML export |
| `markdown-modern-export-html-template` | _(built-in)_ | HTML template used by the built-in HTML export |
| `markdown-modern-export-html-css` | _(built-in)_ | CSS used by the built-in HTML export |

### Example configuration

```elisp
(use-package markdown-modern
  :vc (:url "https://github.com/rjprins/markdown-modern"
       :lisp-dir "lisp")
  :mode ("\\.\\(md\\|markdown\\)\\'" . markdown-modern-mode)
  :custom
  ;; A wider reading column (default 80; nil = full window width):
  (markdown-modern-text-width 100)
  :config
  (set-face-attribute 'markdown-modern-heading-1 nil :foreground "#2aa198"))
```

## Keybinding Reference

### Style Insertion (C-c C-s prefix)

| Key | Command |
|-----|---------|
| `C-c C-s b` | Bold |
| `C-c C-s i` | Italic |
| `C-c C-s c` | Inline code |
| `C-c C-s s` | Strikethrough |
| `C-c C-s q` | Blockquote |
| `C-c C-s p` | Code block |
| `C-c C-s k` | `<kbd>` tag |

### Headings (C-c C-t prefix)

| Key | Command |
|-----|---------|
| `C-c C-t h` | Insert heading (prompts for level) |
| `C-c C-t 1-6` | Insert heading level 1-6 |
| `C-c C-t !` | Promote heading |
| `C-c C-t @` | Demote heading |

### Reveal (C-c C-v prefix)

| Key | Command |
|-----|---------|
| `C-c C-v e` | Reveal raw markup for the element at point |
| `C-c C-v t` | Toggle horizontal-scroll view (for tables wider than the window) |
| `C-c C-v d` | Open the Mermaid diagram at point in the diagram viewer |

### Export (C-c C-e prefix)

| Key | Command |
|-----|---------|
| `C-c C-e h` | Export to HTML |
| `C-c C-e p` | Export to PDF (Pandoc) |
| `C-c C-e d` | Export to DOCX (Pandoc) |
| `C-c C-c p` | Preview in browser |

## Known Limitations

- Setext-style headings (underlines) are not supported
- Math rendering requires external tools for SVG output
- Display math must stay within one paragraph; blank lines inside `$$` blocks
  are not recognized by the Markdown grammar.
- Footnotes show as plain text
  ([#13](https://github.com/rjprins/markdown-modern/issues/13)).
- Some complex nested structures may not render perfectly

## How this fork differs from mark-graf

The main changes are in editing, rendering and parser setup:

- **One editing model.** Reveal just the markup under the cursor while keeping
  its styling and nearby content rendered. This replaces mark-graf's line,
  block and hybrid modes and its source/rendered toggles.
- **Rendering follows the viewport.** `jit-lock` renders visible regions and
  invalidates edited blocks, keeping large files responsive.
- **Tables stay rendered while editing.** Only the active row becomes editable,
  with its borders aligned to the surrounding grid. Columns fit the window and
  long cells wrap inside the table.
- **Task checkboxes act as widgets.** `SPC` toggles the checkbox under the cursor;
  `Backspace` or `Delete` removes it and leaves a plain list item.
- **Paragraphs keep their source lines.** A Markdown renderer shows single
  newlines in a paragraph as spaces; markdown-modern shows them as written, so
  line commands act on what you see. Set `markdown-modern-join-paragraph-lines`
  to `t` to join them. A paragraph you type in then shows its real lines, with a
  `↵` where they will join.
- **Tree-sitter is required.** Both Markdown grammars drive buffer parsing.
  There is no regex parser fallback or opt-in switch. A dedicated command installs
  missing grammars and setup errors explain what is needed.

The core inline rendering, Mermaid renderer, math conversion and export commands
come from mark-graf. Built-in HTML export still uses its own text conversion;
the Tree-sitter requirement applies to editing and rendering Markdown buffers.

Commands, faces and settings use the `markdown-modern-` prefix. When migrating
an init file, use `markdown-modern-mode` and the settings in
[Customization](#customization). The old `mark-graf-edit-style`,
`mark-graf-update-delay` and view-toggle commands no longer apply. This fork also
maintains checks for Emacs 30.1 and 31.1 and fresh package installations.

## Development

Install both Markdown grammars first; parser tests require them. Then run these
commands from the repository root:

```sh
make test          # Run all eight suites
make test-count    # Count tests by suite
make check-syntax  # Fail on byte-compilation warnings
make lint          # Install package-lint locally, then check all libraries
make test-package  # Build, install and load the release tarball
make ci            # Run the complete set of checks
make bench         # Measure rendering speed
make demo          # Record the README animation (graphical session)
```

Lint tools are installed under `.build/`. Tarballs go in `dist/`. Run
`make clean` to remove compiled libraries and tarballs.

CI checks Emacs 30.1 and 31.1. Each job first checks loading and the setup error
without grammars, then installs both grammars and runs all suites without parser
skips. Setup tests also cover an Emacs build without Tree-sitter support. CI runs
on pushes, pull requests, manual requests and the first day of each month.
Monthly and manual runs also test the newest upstream grammars, so we know when
it is safe to update the pinned version.

### Demo GIF and screenshot

Run `make demo` (or `scripts/record-demo.sh`) to regenerate `images/demo.gif`.
This requires FFmpeg, an X display (`DISPLAY`, or run under `xvfb-run`), and
graphical Emacs with PNG frame export support and both Markdown grammars.
Install JetBrains Mono and Noto Sans to match the checked-in recording.

The recorder opens a separate Emacs window that cannot take keyboard focus,
reads the first three sections of `images/demo.md` into a temporary buffer,
and runs cursor movements and edits through Emacs's command loop. It exports
real frames and encodes a looping GIF with an optimized palette. The source
document stays unchanged, and temporary frames are removed when the script
exits. Review the animation before committing it. Use
`EMACS=/path/to/emacs make demo` to select another Emacs build.

Run `emacs -Q -L lisp -l scripts/screenshot.el` in a graphical session to
render `images/demo.md` and replace `images/screenshot.png`. Review the image
before committing it. The script places the cursor inside `**bold text**` to
show reveal-at-point.

### MELPA recipe

Run `make melpa` to build `recipes/markdown-modern` with MELPA's
`package-build` tool. Run `MELPA_CHANNEL=stable make melpa` to check the
latest release tag. The recipe uses the default file selection, which
includes `lisp/*.el` and excludes tests.

To submit it, copy the recipe into a MELPA checkout, run
`make recipes/markdown-modern`, and open a pull request there. Follow the
[MELPA contribution guide](https://github.com/melpa/melpa/blob/master/CONTRIBUTING.org).
The package is not listed on MELPA until that review is complete.

## License

GPL-3.0-or-later

## Credits

markdown-modern is a fork of [mark-graf](https://github.com/hyperZphere/mark-graf) by Marc Ansset; thanks for the original work.

Inspired by:
- [org-modern](https://github.com/minad/org-modern) - Modern org-mode styling
- [markdown-mode](https://jblevins.org/projects/markdown-mode/) - The standard Emacs markdown mode
