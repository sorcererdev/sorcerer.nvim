# sorcerer.nvim

[scry](https://github.com/sorcererdev/sorcerer) in Neovim. Save a file and scry reviews what
changed; each verified finding sits on its line, as a sign and a diagnostic. When there is
nothing to say, nothing is shown.

This plugin is thin: it starts `scry lsp` on the files you open and draws what the server
publishes. It needs Neovim 0.10 or newer and the `scry` binary:

```sh
# macOS and Linux
curl --proto '=https' --tlsv1.2 -LsSf https://github.com/sorcererdev/sorcerer/releases/latest/download/sorcerer-scry-installer.sh | sh
```

```powershell
# Windows
powershell -ExecutionPolicy ByPass -c "irm https://github.com/sorcererdev/sorcerer/releases/latest/download/sorcerer-scry-installer.ps1 | iex"
```

With Rust: `cargo install sorcerer-scry`. The installers put `scry` in `~/.local/bin` and need
neither Rust nor a C compiler. Neovim started from a terminal finds it there once your shell
has `~/.local/bin` on PATH; started from a launcher, it may need `scry = { cmd = { "/full/path/to/scry", "lsp" } }` in `setup()`.

scry reads its API keys (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `JEV_API_KEY`) from the
environment Neovim starts in. `scry doctor` in a project checks them.

## Install (lazy.nvim)

```lua
{
  "sorcererdev/sorcerer.nvim",
  opts = {},
}
```

scry is on by default, the other tools off. **Here for lackey only?** Turn scry off, or every
start says `scry` is not on the path:

```lua
{
  "sorcererdev/sorcerer.nvim",
  opts = {
    scry = { enabled = false },   -- drop this line if you installed scry too
    lackey = { enabled = true },
  },
}
```

Then see [Lackey](#lackey) below for what it needs (`claude`, a Jev key) and what to write.

## Setup

These are the defaults; pass only what you change.

```lua
require("sorcerer").setup({
  scry = {
    enabled = true,
    cmd = { "scry", "lsp" },
    -- a glyph per issue type (any other type gets •); false leaves scry's
    -- diagnostics to Neovim's own signs and virtual text
    signs = { bug = "!", assumption = "?", convention = "§", design = "~" },
    -- every finding's first sentence at the end of its line, in its own highlight
    -- per type (SorcererBugText, SorcererAssumptionText, SorcererConventionText,
    -- SorcererText); false turns them all off
    text = true,
    -- false drops the words of bugs only (older option; `text` covers every type)
    bug_text = true,
  },
  -- conjure (below) is off until you turn it on
  conjure = { enabled = false, cmd = { "conjure", "lsp" } },
  -- lackey (below) too
  lackey = { enabled = false, cmd = { "lackey", "lsp" } },
})
```

## What you see

- Save a file in a project (a folder with `.sorcerer/`, else a git repository) and scry
  reviews the changed units. A finding is a diagnostic on its line (source `scry`, errors for
  bugs, warnings for the rest), with a sign and a tinted line number per issue type. Each
  finding also says its first sentence at the end of its line, in a highlight of its own per
  type, drawn by sorcerer so another tool's message on the same line cannot replace it. A finding whose code changed since the
  review is dimmed.
- The first time a project's own config asks for something that runs code, scry asks whether
  to trust the project. Answer in the prompt Neovim shows.
- `:checkhealth sorcerer` checks that `scry` is found (with `scry = { enabled = false }` it says
  scry is off instead). If it is missing, Neovim says so once
  a session (not on every file) and starts no server.
- Tip: `vim.diagnostic.config({ float = { source = true } })` makes the diagnostic float show
  which tool (`scry`) said it.

## Status line

`require("sorcerer").status()` returns `"scry: reviewing 2 units"` while scry reviews and
`""` otherwise; while lackey runs a task, its sentence (`lackey: rename Order · 5 of 16 ·
writing invoice.py · $0.61 · 4m12s`). For example, in lualine: `lualine_x = {
require("sorcerer").status }`. A failed review ends with `review failed, see "scry log"`, shown
by your own progress display (fidget, `vim.lsp.status()`). You need none of this for lackey's
task: the corner line below says it without a status line.

## Work in progress

While scry reviews, conjure writes or lackey researches a question or runs a task, grey text
sits at the end of the line being worked on: `⟳ scry: reviewing…`, `⟳ conjure: writing…`,
`⟳ lackey: researching…`. Its `⟳` spins (one 90 ms timer while anything is drawn, redrawing
only buffers a window shows); `working = { animate = false }` in setup keeps it still. It is drawn from the server's
`sorcerer/working` notification (the plugin tells the server at start that it draws it), moves
with the line as you edit, and goes when the work ends or the server exits. Its highlight is
`SorcererWorking` (linked to `Comment`; set your own to change it). The status line stays.

While lackey runs a task, or the task waits for you, the **corner line** says what it does, in
one line at the bottom right of the editor, wherever you are working:

```
⟳ lackey: rename Order to Purchase · 5 of 16 · writing invoice.py (212 lines) · $0.61 · 4m12s · <leader>mlt
```

The server writes the sentence (the step count, what it does, the spend) and sends it as
`sorcerer/task`; the plugin adds the clock, ticked once a second while the agent runs (a resumed
task's counts its earlier runs; one waiting on its question stands still), and the key that shows
the task. The line never takes the cursor, is cut on the left when the editor is narrow, turns to
`SorcererCornerWaiting` (linked to `WarningMsg`) while the task waits for your answer, and is
gone when the task ends; its own highlight is `SorcererCorner` (linked to `Comment`). `working
= { corner = false }` in setup turns it off. A click on the line opens the task buffer (the click also reaches
the window under the line).

**The task buffer** (`<leader>mlt`, or a click on the corner line) opens the task in a read-only
window at the bottom, drawn from the same `sorcerer/task`: the title, state, clock and spend; the
**Steps** (`✔ ◐ ○`, the waiting ones after the next folded into `○ …11 more`); the **Question**
and where it is; the **Files** with `●` on those not saved and the lines added and taken (a file
closed without saving says its change is lost); and the **Journal**, every entry, the older ones
folded when they do not fit. Nothing is cut off: `zo` opens a fold and `J` opens the whole
journal file. Keys: `<CR>` open the file at its first changed line, `d` its diff, `s` save it,
`S` save every file not saved, `a` go to the question (the same jump as `<leader>mlr`: the cursor on the answer line where you type, in the window that shows code), `J` the journal, `x` stop the task, `q` close.
`s` and `S` write as **Keep this task** does (the same `save`): only buffers with unsaved text,
never a file closed unsaved, and a task waiting on its question keeps waiting. It is redrawn on every change and keeps the cursor on the same file or step.

## Keys

sorcerer binds its keys under one prefix, `<leader>m`, for the tools you turned on. The keys
you use most sit right under it; the rest are grouped by product, one letter each: `s` scry,
`c` conjure, `b` spellbook, `l` lackey. With which-key installed, each group shows under its
product's name.

| key | does | tool |
|---|---|---|
| `<leader>ma` | do this: lackey's offer on the line (whatever its price); on a question of lackey's or the answer you typed under it, it sends the answer (`lackey: send this answer`); on text lackey took for the answer to its open question, `lackey: send this as your answer to "…"`; where an instruction may continue a finished task it asks which of the two offers (`continues "…"` or `as a new task`); with no offer there, it says so | lackey |
| `<leader>mf` | fix this: the line's spellbook fix, else the line's preferred quick fix (any server's) | any |
| `<leader>mg` | generate…: `:Spellbook new`, a generator's files | spellbook |
| `<leader>mm` | the status buffer: where each aggregate's steps stand (`:Spellbook status`) | spellbook |
| `<leader>mn` | conjure (do the next step): conjure writes one change here (normal and visual) | conjure |
| `<leader>mu` | undo the last change, whichever tool made it, and say which | conjure, lackey, spellbook |
| `<leader>mw` | why is this flagged? scry's explanation of the finding on the line | scry |
| `<leader>mq` | stop the running task | lackey |
| `<leader>mt` | run the tests for the code under the cursor (the same as the code action **spellbook: Test here**) | spellbook |
| `<leader>mT` | run this file's tests (**spellbook: Test this file**) | spellbook |
| `<leader>mj` | go to the tests, and back: from code to its tests, from a test to its code (a list to pick from when there are several, a new buffer when the file is not there yet) | spellbook |
| `<leader>mr` | show or hide the test results (`:Spellbook test results`) | spellbook |
| **scry** | | |
| `<leader>msw` | why is this flagged? (**scry: Show why**) | scry |
| `<leader>msr` | review this file now (a file with unsaved changes is saved, which reviews it) | scry |
| `<leader>msx` | dismiss the finding: pick here or everywhere | scry |
| `<leader>msl` | list findings: scry's findings in the open files, in the quickfix list | scry |
| `<leader>msc` | show the code the finding cites (**scry: Show code**) | scry |
| **conjure** | | |
| `<leader>mcn` | conjure (do the next step) (**Conjure here**, normal and visual) | conjure |
| `<leader>mct` | try the change again with more effort (**conjure: Try harder**) | conjure |
| `<leader>mcu` | undo conjure's change on this line (**conjure: Undo**) | conjure |
| `<leader>mcw` | why conjure made this change (**conjure: Show why**) | conjure |
| **spellbook** | | |
| `<leader>mbg` | generate… (`:Spellbook new`) | spellbook |
| `<leader>mbf` | fix: the first spellbook fix on the line | spellbook |
| `<leader>mbk` | check this file: `:Spellbook check <file>` into the quickfix list | spellbook |
| `<leader>mbs` | sync regions (`:Spellbook sync`) | spellbook |
| `<leader>mbh` | list holes: `:Spellbook holes`, the open holes into the quickfix list | spellbook |
| `<leader>mbm` | the status buffer (`:Spellbook status`), as `<leader>mm` | spellbook |
| `<leader>mbn` | the next step of the aggregate in this file: the same as the code lens's first line (needs the 0.17 server) | spellbook |
| `<leader>mbt` `<leader>mbT` `<leader>mbj` `<leader>mbr` | run the tests here, run this file's tests, go to the tests, show or hide the results: as `<leader>mt` `mT` `mj` `mr` | spellbook |
| **lackey** | | |
| `<leader>mla` | do this, or send your answer to a question (as `<leader>ma`) | lackey |
| `<leader>mlr` | go to lackey's question: the cursor lands on the answer line under it (saving never sends; `<leader>ma` does) | lackey |
| `<leader>mlq` | stop the task | lackey |
| `<leader>mld` | show the diff of the task in this file | lackey |
| `<leader>mlz` | undo the task | lackey |
| `<leader>mlj` | the task's journal | lackey |
| `<leader>mlo` | open the answer: the note Jev placed an answer in, beside your code | lackey |
| `<leader>mlx` | dismiss lackey's answer or verdict on the line | lackey |
| `<leader>mll` | label what you wrote: a question, a claim, an instruction, or nothing | lackey |
| `<leader>mlt` | the task buffer: the running task (or the last one still marked), or `lackey: no task` | lackey |

A key that names an action runs that code action on the cursor's line, so a line offers what it
always did. **Undo the last change** remembers what conjure, lackey and spellbook changed (each
lands its change through `workspace/applyEdit`) and takes back the latest: conjure's through
**conjure: Undo** on its mark, lackey's task through **lackey: Undo this task** on the task's
mark, spellbook's with Neovim's own undo in each file it changed (while it is still that file's
last edit). It says whose change it undid: `undo: conjure's last change (a.py:12)`.

Change a key, or set one to `false` to skip it, by its name: `keys = { prefix = "<leader>m",
undo = false, spellbook_check = "bc" }`; `keys = false` binds none. The names are `do`, `fix`,
`generate`, `status`, `next_step`, `undo`, `why`, `stop`, `scry_why`, `scry_review`, `scry_dismiss`,
`scry_list`, `scry_code`, `conjure_next`, `conjure_try_again`, `conjure_undo`, `conjure_why`,
`spellbook_generate`, `spellbook_fix`, `spellbook_check`, `spellbook_sync`, `spellbook_holes`,
`spellbook_status`, `spellbook_next`,
`lackey_do`, `lackey_question`, `lackey_stop`, `lackey_diff`, `lackey_undo`, `lackey_journal`, `lackey_open_answer`,
`lackey_dismiss`, `lackey_label` and `lackey_task`. A key you have already mapped is never overwritten: it is
skipped and `:checkhealth sorcerer` lists it, as it lists a name that is not one of these (the
names changed when the keys were grouped by product; the sorcerer CHANGELOG has the old → new
table).

**The next step, on the aggregate's own line.** In a file that holds an aggregate root, a code lens
sits on the line of the root's type and says where the root stands in its sequence (`Aggregate:
2 of 4 done · Persistence: 2 holes open`). A second lens, `steps`, opens the status buffer. Run the
lens (with the cursor on its line, `vim.lsp.codelens.run()`) or press `<leader>mbn` anywhere in the
file: the plugin asks the server's status again and does what it says comes next: the generator's
form with the root filled in, the file or the first open hole, the step's check (the lens is
drawn again after it), or a sentence. The first light-bulb action of the line does the same. A form
you open this way that leaves holes is remembered: the next save checks the step once its holes
are filled (a save of anything else never runs a check), and when the apply leaves no hole in a
trusted project the check runs at once. Neovim 0.12 switches the lens on with
`vim.lsp.codelens.enable`; on 0.10 and 0.11 the plugin asks for it on entering a buffer, on a save
and on leaving insert mode. It all needs the spellbook 0.17 server (an older one gets no lens, and
`<leader>mbn` says `spellbook: this needs spellbook 0.17`). The generator list also says where each
generator stands (`Aggregate step 2`, `starts Aggregate (3 steps)`), and a plan's notes
(`This starts Aggregate`) show above its files.

`:Spellbook check [file…]` runs `spellbook check --json` in the project root (on the named
files, or the whole project) and fills the quickfix list (opened when there are findings, else
it says `spellbook: conventions hold`).

## Three looks

Holes, rule findings and conjured changes each have their own mark, apart from scry's and from
each other. Each is a glyph in the sign column drawn by the plugin (`false` gives Neovim's own
display back):

| mark | glyph (setting) | groups (all `default = true` links) |
|---|---|---|
| a hole | `◇` (`spellbook.signs.hole`), and the placeholder itself underlined | `SorcererHole` (`Special`), `SorcererHolePlaceholder` (`DiagnosticUnderlineHint`) |
| a rule finding | `≡` (`spellbook.signs.rule`) | `SorcererRuleError`, `SorcererRuleWarn`, `SorcererRuleHint` by severity (`DiagnosticSign*`) |
| a conjured change | `✦` (`conjure.sign`), its line number tinted; not underlined, as it is a record of what conjure wrote, not a problem | `SorcererConjured` (`DiagnosticSignOk`) |

The plan float from `:Spellbook new` also colours each new file as its language, with the
tree-sitter parser you have for it (a file whose language has no parser stays plain).

## Actions

Show why, Show code and Dismiss come through your own code-action key
(`vim.lsp.buf.code_action()`, usually `gra`) on a finding's line, and through the scry keys
above (`<leader>mw`, `<leader>msc`, `<leader>msx`). The `<leader>m` keys are the plugin's only
maps.

## Conjure

[conjure](https://github.com/sorcererdev/sorcerer) writes one small change where you ask, in
your buffers, and marks it so you can read it, undo it or ask for a stronger attempt. It is
off by default (a scry user without it installed sees no error). Install it as you did scry
(`sorcerer-conjure-installer`, or `cargo install sorcerer-conjure`), then turn it on:

```lua
require("sorcerer").setup({ conjure = { enabled = true } })
```

It needs a project (a folder with `.sorcerer/`, else a git repository) that you have trusted
(`conjure trust` in it), and either `claude` on your PATH or an `ANTHROPIC_API_KEY` in your environment. The next-step key (`<leader>mn`) runs it; no code-action key is needed.

Put the cursor in a function (or select lines) and run the code action **Conjure here**; on a
line with a scry finding, **Conjure for this finding**. A progress line says `conjuring a
change`; the change appears in the buffers of every file it touched, unsaved. A **mark** (a
diagnostic, source `conjure`, on the first changed line of each file) says what it did and what
it cost, and carries the actions **conjure: Undo**, **conjure: Try harder**, **conjure: Show
why** and **conjure: Show &lt;file&gt;** for each other file. The marks clear when you save,
undo or take the next change.

The plugin starts conjure with `debounce_text_changes = 0` (Neovim reports each edit at once,
so a change never lands over what you type meanwhile) and attaches it to every buffer under
the project root, including files the change opens. `require("sorcerer").status()` joins the
two: `scry: reviewing 2 units  conjure: conjuring a change`. `:checkhealth sorcerer` checks
that `conjure` is found when it is enabled.

## Spellbook

[spellbook](https://github.com/sorcererdev/sorcerer) keeps a project's conventions as
generators: `:Spellbook new` writes every file of one (a command and its test, say) after a
preview, and leaves each **hole** (code that parses and says what belongs there) marked on its
line. It is off by default, calls no model and needs no key. Install it as you did scry
(`sorcerer-spellbook-installer`, or `cargo install sorcerer-spellbook`). Then:

```lua
require("sorcerer").setup({ spellbook = { enabled = true } })
```

`:Spellbook new [generator] [input=value…]` opens **the spellbook window**: the generators across
the top, the form and the plan side by side under them, and a key line at the bottom that lists
only the keys that work on what the cursor is on.

```
╭ generators ─────────────────────────────────────────────────────────────────────────────────╮
│> cr                                                                                         │
│▸ crud       A whole resource from its fields: domain type, migration, …                     │
╰─────────────────────────────────────────────────────────────────────────────────────────────╯
╭ CRUD ──────────────────────────────────────────────────╮╭ preview ───────────────────────────╮
│Feature    projects ▾  new · will be created            ││+ src/features/projects/…          │
│Model      project                                      ││~ src/app.rs (+3 −0)                │
│Plural     projects  follows model                      ││1 hole to fill                      │
│Fields     Name   Kind       Points to  Unique  Optional││                                    │
│           title  text                  [x]     [ ]     ││                                    │
│           owner  reference                     [ ]     ││                                    │
│           + add a row (a)                            ││                                    │
│Page size  50                                           ││                                    │
│                                                        ││                                    │
│Problem: Choose what "owner" points to.                 ││                                    │
╰────────────────────────────────────────────────────────╯╰────────────────────────────────────╯
 i/Enter edit · c clear · Tab/h/l next cell · j/k row · a add a row · dd remove · C-s apply · …
```

- **Generators.** The project's generators, the ones you applied lately in this project first
  (kept in `stdpath("state")/sorcerer/recent.json`, a sort order only). Type on the `>` line to
  narrow them (`<C-n>`/`<C-p>` or the arrows move the `▸`), `<CR>` picks one. Naming the
  generator skips this.
- **The form**, as spellbook describes it (sorcerer 0.10's `spellbook.form`): one line per input,
  its label left and its value right. The control comes from the input's type. The cursor moves
  field to field, never a character at a time, and the field it is on is highlighted:
  `<Tab>`/`<S-Tab>`, `j`/`k` and the arrows move (`<S-Tab>` from the first field goes to the
  generators). Under the form is the focused field's help, or `Problem: <sentence>` when it has a
  problem.
  - A **text field** is typed in place, but only on an explicit key, as in a normal buffer: `<CR>`
    or `i` types after the value (so does `A`), `c`, `cc` or `S` clears it and types. Any other
    printable key does nothing. Arriving at a text cell that wants a value leaves it in normal
    mode: press `i` or `<CR>`. `<CR>` or `<Tab>` keeps it and moves on;
    `<Esc>` keeps it and stays.
  - A **menu** opens `vim.ui.select` on `<CR>`, `<Space>` or `i`, showing each choice's label.
    Arriving at a menu by finishing the field before it opens it. When it takes a new name its
    last item is `new…`, and a new value shows `new · will be created`. A Kind cell shows its
    label's word (`reference`); the text gets the value (`ref`).
  - A **root** (a generator input that names an aggregate, sorcerer 0.11) is a menu whose
    choices read `workouts · Workout`, preselected from the file you are in. Under it, dimmed,
    is what spellbook read of the chosen aggregate (its fields, owned types, references,
    methods). Those lines are not a field: `<Tab>` and `j`/`k` pass over them. A root whose file
    does not read as an aggregate shows the reason on the Problem line, and the plan waits.
  - A **suggested cell** (Points to) opens `vim.ui.select` over what spellbook suggests (the
    features the project has) and `other…`, which asks for any other name. `<CR>`, `<Space>` or
    `i` open it, and so does arriving at an empty one.
  - A **list** (the fields of a model) is a table: a column per part, then a checkbox column per
    flag, in the pack's words (`Name  Kind  Points to  Unique  Optional`). A cell that does not
    apply to its row (Points to on a text field, Unique on a reference) is blank and skipped.
    `<Tab>`, `h`/`l` and the arrows move cell to cell, then to the next row, then to
    `+ add a row`, then to the next input; `j`/`k` move row to row. `<Space>` or `<CR>` toggles
    a checkbox. `a` anywhere in the table, or `<CR>` on `+ add a row`, adds a row and walks it:
    type its Name, `<CR>` opens Kind, picking `reference` opens Points to's picker, and the cursor
    then waits on `+ add a row` for the next one (`<CR>` again). Finishing an empty Name on a
    new row removes it and leaves the table. `dd` removes the row under the cursor. A row with a
    problem has its Name underlined. Columns are as wide as their widest cell and change only
    when you finish a cell.
  - The table and the comma text are one value: `title:text:unique,project:ref:projects,notes:text?`,
    the same as `fields="…"` on the command line. Picking a kind clears a cell that stops
    applying. A cell takes no `,`, `:` or `?`, which would split the text. Leaving the form while
    you type (a click in another pane) keeps what you typed.
  - A default that reads an earlier input (`plural` from `model`) shows `follows model` and
    changes with it until you type over it; `input=value` words you gave count as typed. An input
    you empty (or set to `(none)`) is sent empty: an optional one stays empty over its default, a
    required one is missing.
- **The plan**, made again 250 ms after each change: each file as `+ path (N lines)` or `~ path
  (+3 −1)` and the holes to fill. While an input has a problem (a required one empty, a row with
  no kind) or the plan stops, the preview shows that sentence instead, and `<C-s>` says it rather
  than applying. A `<C-s>` that waits for the plan is dropped by any change you make meanwhile.

`<C-s>` in the form (or `<CR>` in the preview) applies, `<C-o>` opens the plan in the full review
float (every new file's text, every hunk) on top of the form, to apply from there with `<CR>` or
go back to the form with `q`, `<Esc>` or `q` closes. (`<CR>` in
the form edits, so applying has its own key there.) On a screen under 110 columns, with
`spellbook.window = false`, or with a spellbook older than 0.9, `:Spellbook new` asks each input
with `vim.ui.select` and `vim.ui.input` instead (so your picker plugin shows them; an enum that
takes new names offers `new…`, or asks the name when there is no choice yet) and shows the
plan in that float (`<CR>` applies, `q` cancels).

The apply writes the new files and every changed file you do not have open; a changed file you
have open gets the edit in its buffer (one `u` takes it back), and the plugin saves it when it
had no unsaved edits before, so the project builds at once. A buffer with edits of yours is left
as it is and named: `spellbook: wrote 26 files · changed 10 files · app.rs has unsaved edits:
save it to build`. Then it opens the first new file on its first hole and marks
every hole (an Information diagnostic, source `spellbook`; `]d` walks them). The marks follow the
file on disk: save a file with a placeholder replaced and its mark goes. When conjure is on, a
hole's line already offers **Conjure here**, and the end line says `<leader>mn to conjure the
first`; with `conjure_holes = true` the plugin runs conjure on the first hole for you.

**Fixes.** A rule can name the generator that repairs its finding. On a finding's line,
`vim.lsp.buf.code_action()` lists `spellbook: Use a port the service has` first (the preferred one)
and the others after, above other servers' rewrites: the plugin orders the code-action menu with
each server's quick fixes together, its preferred one first and the servers with a preferred fix
before the others, then the rest, so another server's fix (Ruff's `Organize imports`) never sits
between spellbook's two (`fixes_first = false` keeps
Neovim's order, which follows whichever server answers first); `<leader>mf` (or `:Spellbook fix [input=value…]`) runs the first without the
menu. Save the file first (`spellbook: save close_table.py first; a fix is planned against the
file on disk`). It asks only the inputs the finding does not settle, then shows the plan in the
float: a changed file is `~ path (+3 −1)` with its hunks below, `+` lines in `DiffAdd` and `-` lines
in `DiffDelete`; a new file is `+ path` as in `new`. `<CR>` applies: the server's own
`workspace/applyEdit` lands through Neovim's handler, so `u` in each buffer takes it back (the
changed buffers are left modified; `:wa` saves them), and the new files are written. The end line
says `spellbook: fixed commands-use-ports in close_table.py · changed 2 files · wrote 4 files`; a
changed file no window shows is named (`· close_table__test.py not shown, unsaved`). If
the file changed since the plan, nothing is applied and you are told.

**Owned regions.** A project's `.sorcerer/spellbook/regions.toml` names the lists spellbook
keeps (a `mod.rs`'s `pub mod` lines, an `__init__.py`'s re-exports), each between two marker
comments. Write or delete a file such a list names and save: the block is refreshed, in its
buffer when the file is open (left modified, `u` takes it back), on disk when it is not, and the
message line says `spellbook: synced region modules in src/booking/commands/mod.rs (+1 −0)`.
With `[spellbook] sync_on_save = false` in `.sorcerer/config.toml` a stale block is a
`region-stale` error on its opening marker instead, whose quick fix (`<leader>mf`) is
`spellbook: Sync region modules`. `:Spellbook sync` (`<leader>mbs`) refreshes every region: the
float shows each file as `~ path (region modules: +1 −0)` with its hunks, `<CR>` lands it as a
fix does, and nothing to do says `spellbook: regions up to date`.

**What spellbook read in an aggregate.** In a project whose pack declares its domain model
(`.sorcerer/spellbook/model.toml`; it needs a spellbook that serves `spellbook.model`), a file where an aggregate lives lists a code
action, `Spellbook: what I read in Workout` (`vim.lsp.buf.code_action()`). It opens a float, ` spellbook:
what I read in Workout `, with the root, its fields, its owner, what it owns and refers to, and its
public methods; anything spellbook could not understand follows under `problems:`, each as
`Type.field: why`. `q` or `<Esc>` closes it. In a file under the roots that does not read as an
aggregate, the action is `Spellbook: why workout.rs is not read as an aggregate`, and the reason
is said on the message line (`spellbook: holds two roots, Workout and Plan: keep one aggregate per
file`). `:Spellbook model` does the same for the current file; `:Spellbook model Workout` (or
`workouts::Workout`, when two features have a `Workout`) reads an aggregate by name from any file.
It is read from the buffer as it is now, saved or not.

In the same file the next steps are listed too, one action per generator that takes an aggregate as
its root (`Spellbook: Persistence for Workout`). It opens the spellbook window on that generator
with the root filled in, as `:Spellbook new persistence root=Workout` does; on a screen narrower
than 110 columns it asks the prompts instead. (A spellbook that offers these actions is one that
serves `spellbook.open`.)

**The status buffer.** `:Spellbook status [Root]` (or `<leader>mm`) opens one read-only buffer,
`spellbook://status`, in a split along the bottom (15 lines; `spellbook.status` moves or resizes
it). It is where an aggregate's steps stand, drawn from the server's `spellbook.status` and
nothing else: every sentence in it is the server's.

```
workouts · Workout                                      2 of 4 steps done

  ✔ 1  Domain model   workout.rs · workout_test.rs
  ✔ 2  Persistence    workout_repo.rs · workout_rows.rs
  ◐ 3  Use cases      find_workout.rs · list_workouts.rs
         check not run
         refuse_log_set    log_set_workout_test.rs:219
  ○ 4  Routes and pages
         waits for step 3

  ⏎ open   r check   s switch   n new Aggregate root   R refresh   q close
```

- `<CR>` on a step does what the server says it does: opens the generator's form with the root
  given, opens the step's file, or says why there is nothing to do. On a hole line it opens the
  hole's file at the placeholder (in the window you came from) and starts the hole session.
- `r` checks the step under the cursor (a hole line counts as its step), after each earlier step
  whose check has not run or whose files changed, and stops at the first failure. The step says
  `checking…` meanwhile. A failed check's last lines (at most 40) stay dimmed under it until it
  is checked again.
- `s` picks another root (each with its mark, label and progress); `n` opens the form that
  makes a new root (shown only when the server names one); `R` asks again; `q` closes the window
  and keeps the buffer.
- The buffer stays on its root while you save files of other roots. The command, run from another
  root's file, switches to it. It redraws after a save in the project, an apply, a check, and
  when the cursor enters it, keeping the cursor on the same step by number and name.
- An apply started from the status opens no file and starts no hole session: focus comes back to
  the status on the step it applied, or on its first hole. A step that left no hole is checked at
  once in a trusted project. Needs a spellbook that serves `spellbook.status`.

**Tests.** spellbook runs a project's tests (with the runner the project's packs name) and
this plugin draws the run. `<leader>mt` runs the tests of the code under the cursor,
`<leader>mT` those of the file, `:Spellbook test [here|file|all|last|failed|stop|results|quickfix]`
the same and more (`here` is the default). A key that runs tests first saves the current
buffer, and only it (`spellbook.save_before_test = false` turns that off); when a file the run
covers has unsaved changes the results header says so. The server offers the same as code
actions on every line of a file with tests (**spellbook: Test here**, **Test this file**,
**Go to tests**, in a test file **Go to the code**).

The run is drawn in `spellbook://tests` (filetype `sorcerer-tests`), a read-only buffer made on
a project's first run and kept when its window closes (`<leader>mr` shows or hides it; the
first time after a restart it is filled from the server's last run). It opens in a split like
the status buffer's (`spellbook.tests`) when a run starts, without taking the cursor from your
code, and fills as the run goes. Every sentence in it is the server's; the colours are its
roles' highlight groups:

| group | by default | |
|---|---|---|
| `SorcererTestPassed` `SorcererTestFailed` `SorcererTestBroken` | `DiagnosticOk` `DiagnosticError` `DiagnosticWarn` | the mark of a test that passed, failed, or could not run |
| `SorcererTestSkipped` `SorcererTestOutput` `SorcererTestDim` | `Comment` | skipped tests, a test's output, quiet text |
| `SorcererTestName` | `Bold` | a test's name |
| `SorcererTestMessage` | `DiagnosticError`'s colour, bold | a failure's message |
| `SorcererTestLocation` `SorcererTestKey` | `Underlined` `Special` | a place a line goes to, a key named in the text |

Define one yourself to change it; they are set again after a colourscheme. Long output is
folded under the test it belongs to (closed; `zo` opens it). Keys in the buffer: `<CR>` goes to
the line's place, in the window the run came from; `r` runs the last run again; `f` runs only
what failed; `x` stops the run; `q` closes the window. Failures also arrive as ordinary
diagnostics (source `spellbook test`) on the lines that failed, and
`:Spellbook test quickfix` lists the failed tests of the last run, each with its place, in the
quickfix list. Needs sorcerer 0.16.1 or newer.

**Holes work like snippet placeholders.** After the apply you land on the first hole's
placeholder, selected (select mode): type and it is replaced. `<Tab>` moves to the next hole,
`<S-Tab>` back; the message line says where you are, `hole 1 of 3 · field: its first input · type
to replace · <Tab> next · <leader>mn conjure` (the conjure part when conjure is on). A hole grows
with what you type, so `<S-Tab>` selects your whole answer again. `<Tab>` on the last hole ends
it (`spellbook: holes done`), and so does closing the buffer. The session walks the holes of the
file it opened; a hole in another file (the test, say) stays marked, and the end line names it:
`spellbook: holes done · 1 more in command__test.py, marked (]d)`. The placeholders stay code
that parses while you walk them. The keys are that buffer's own, in insert and select mode only:
normal-mode `<Tab>` and your global maps (a completion plugin's `<Tab>`) are never touched, and a
buffer-local map you had on those keys is put back at the end. No session runs with
`conjure_holes = true` (conjure fills the first hole) or `hole_keys = false`.

| setting | default | |
|---|---|---|
| `spellbook.enabled` | `false` | start `spellbook lsp` for the files you open |
| `spellbook.cmd` | `{ "spellbook", "lsp" }` | the program, if not on your PATH |
| `spellbook.conjure_holes` | `false` | conjure the first hole after `:Spellbook new` |
| `spellbook.hole_keys` | `{ next = "<Tab>", prev = "<S-Tab>" }` | the keys between holes after `:Spellbook new`; `false` = no session |
| `spellbook.status` | `{ position = "bottom", size = 15 }` | where `:Spellbook status` opens: a split along the `"bottom"` (`size` lines high), at the `"right"` (`size` columns wide) or in a `"tab"` |
| `spellbook.tests` | `{ position = "bottom", size = 15 }` | where the test results open, as `spellbook.status` |
| `spellbook.save_before_test` | `true` | the keys that run tests (`<leader>mt`, `<leader>mT`) first save the current buffer |
| `spellbook.window` | `true` | `:Spellbook new` opens the window on a screen of 110 columns or more; `false` = the pickers, one input at a time |
| `fixes_first` | `true` | the code-action menu lists each server's quick fixes together (preferred first, servers with a preferred fix first), then the rest; `false` = Neovim's order |

The project must be trusted (`spellbook trust`) when its own config runs code.
`:checkhealth sorcerer` checks that `spellbook` is found when it is enabled.

## Lackey

[lackey](https://github.com/sorcererdev/sorcerer) is a coding agent whose whole interface is
your editor: no chat. The whole first-time path is
[Getting started](https://github.com/sorcererdev/sorcerer/blob/main/book/user/src/lackey.md#getting-started)
in the user book; in short:

1. Install it as you would scry (`sorcerer-lackey-installer.sh` / `.ps1` from the
   [release](https://github.com/sorcererdev/sorcerer/releases/latest), or
   `cargo install sorcerer-lackey`).
2. It runs Claude Code (`claude -p`) on your own subscription: install
   [Claude Code](https://docs.anthropic.com/en/docs/claude-code), run `claude` once in a
   terminal and log in.
3. Jev reads what you write: sign up at [typesafe.ai](https://typesafe.ai) (free) and
   `export JEV_API_KEY=…` in your shell profile, then restart Neovim from a new terminal.
   Without it only empty function bodies are offered.
4. `lackey doctor` in a project: every row `ok` (`warn` says what lackey will not do).
5. Turn it on (scry off unless you installed it):

```lua
require("sorcerer").setup({
  scry = { enabled = false },   -- drop this line if you installed scry too
  lackey = { enabled = true },
})
```

**Your first offer.** In a Python file of a git repository (or any code language sorcerer ships,
in its own comment), on a line of its own at the end (not inside a function), write `# Add a
median(prices) function that returns the middle price.` and stop typing. About two seconds later a faint `lackey: I can do this · ~$0.50 ·
sonnet` hint appears; `<leader>ma` (do this) runs it. A comment inside a function that describes a change
may be read as an aside and get no offer: `<leader>ma` then says `lackey: no offer on this
line`; put the request above the function, start it with what to do, or label the line
(`<leader>mll`).

Write in your code: a comment, a sentence in a docstring, an empty body. On idle lackey asks
Jev what it is; on save it answers a question (written under it, or in a note that opens
beside your code with the cursor left where it was, as Jev places it) or checks a claim, in
the margin (source `lackey`), and an instruction is offered as the code action `lackey: do this · ~$0.50 ·
sonnet`. Accepting runs a task: its changes land in your buffers (unsaved, `u` undoes them), the
status line says what it does, a question it asks is choices on a line or a list, and at the end
a `✦ lackey changed this line in task "…"` mark on each changed file offers **Show diff** (the file before the task
against now, side by side in diff mode in a tab of its own; `:tabclose` ends it), **Undo this task**, **Keep this task (save its N files)** and **Show journal**. Saving every
file it changed keeps the task, and **Keep this task** saves them for you when you ask: lackey sends
`sorcerer/save` and the plugin writes each listed buffer that has unsaved text, and no other (lackey
never saves by itself). A file you closed without saving has lost the task's change: the action's
title and a message say so, and it is not listed.

lackey's marks say what they mean without a `lackey: ` in front (the source is `lackey`); where Neovim draws them (inline text, virtual lines, the float) sorcerer puts `lackey: ` before them, unless your own config of that display sets `source` (to `true`, `false` or `"if_many"`: then Neovim decides). A plugin that replaces Neovim's inline-text or virtual-lines handler after sorcerer's setup draws without the label.

The plugin starts `lackey lsp` with `debounce_text_changes = 0` and on every buffer under the
root, as for conjure, and draws what the server sends only to it: grey suggested lines under a
line (`SorcererGhost`, linked to `Comment`; gone at your next edit of the line), notes (a
task's, an answer's) in a vertical split beside your code, your cursor left where it was (a
note already in a window is read again from the disk, not split a second time), and
the diff view. Its keys are the
`<leader>ml` group in [Keys](#keys); do this (`<leader>ma`) and stop the running task
(`<leader>mq`) sit right under the prefix too.

`require("sorcerer").status()` says `lackey: <task> · <what it does> · $0.12` while a task
runs.

## Tests

`make test` runs the specs with plenary.nvim (found in lazy.nvim's directory, or set `DEPS`).
A Python stand-in for `scry lsp` (`tests/fake-lsp`) plays any of the servers.

## License

Apache-2.0.
