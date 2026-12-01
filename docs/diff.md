# Read-only comparisons

Extensions can open a comparison beside their own page in the host's Code tab:

```lua
local diff, err = ctx:openDiff {
    title = "Review inflate.c",
    left = { path = "C:/project/inflate.c" },
    right = { text = reference_source, name = "inflate.c" },
    left_label = "Ours: inflate.c",
    right_label = "zlib 1.3.1: inflate.c:120-180",
    mode = "split",
    ranges = { right = { 1, 61 } },
    focus = { side = "right", line = 1 },
}
```

`openDiff(spec)` returns a comparison handle or `nil, reason`. In headless mode
it returns `nil, "no UI"`. Each side supplies an absolute `path`, or both `text`
and `name`. The name determines language detection for supplied text. File
sources use the Code tab's 32 MB and binary-file checks. Supplied text has the
same size limit. Sources are snapshots; neither side can be edited or saved.

`title`, `left_label`, and `right_label` are optional strings. `mode` defaults to
`"split"`; `"inline"` shows removed lines followed by added lines, with both
source line numbers in the gutter. Split mode inserts empty alignment rows and
keeps vertical scrolling synchronized. The change count counts changed hunks.

`ranges.left` and `ranges.right` are inclusive, one-based `{from, to}` pairs
(named `from`/`to` fields are also accepted). They mark the region of interest.
The initial viewport reveals the right range, then the left range if only that
one is present. An explicit `focus = {side="left"|"right", line=n}` takes
precedence. Focus expands any hidden context containing its destination.

The handle offers `setMode("split"|"inline")`, `jump(1)` / `jump(-1)`, and
`focus(side, line)`. Closing the Code subtab releases both language documents.

Two file sources can also be opened through an address:

```text
lunar://code/diff?left=C%3A%2Fproject%2Fold.c&right=C%3A%2Fproject%2Fnew.c&mode=inline
```

Use `core.lib.RouteUri.serialize` to encode paths containing spaces, ampersands,
or other query punctuation. File addresses can be copied and reopened; supplied
text has no persistent address.

The toolbar provides Previous change, Next change, Split / inline, Open left,
and Open right. Open actions apply to real file sides. F7 and Shift+F7 navigate
changes and wrap at the ends. Unchanged runs longer than six lines show three
lines at each end and an “N unchanged lines” summary. Click that summary or move
the caret there and press Enter to expand it. Both code surfaces remain keyboard
focusable, with textual labels and the Code tab's read-only selection behaviour.

Each side has its own language binding, selected by its path or supplied name.
Syntax is lexed from the complete original source before visible rows are
projected, so hidden context does not break multiline syntax. Semantic tokens
from capable servers overlay each side's syntax. Hover, F12,
Ctrl+click definitions, and diagnostics use original source coordinates.
Supplied text uses a unique `untitled:` URI. A file snapshot also moves to a
private URI if an open editor has different contents, preserving both documents.
Some servers accept only file URIs;
the side's quiet language notice explains the virtual-document limitation and
syntax colouring stays available. Definition destinations in real files open
normally in Code. Available features depend on the installed server and its
capabilities.

The pure `core.lib.Diff` module exposes `split(text)`, `lines(a_lines, b_lines)`
and `words(a, b)`. Line hunks have `kind`, `a_from`, `a_to`, `b_from`, `b_to`;
indices are inclusive and one-based, with an empty side represented by `to < from`.
Kinds are `equal`, `insert`, `delete`, and `change`. Patience anchors partition
the input; ambiguous regions become replacements rather than allocating a
quadratic edit matrix. Word results contain `left` and `right` lists of
zero-based byte `{start, length}` spans. CRLF and LF compare equally; a final
newline remains a distinct final empty line.
