# quickopen.nvim

Quick Open wie in VS Code (Cmd+P) für Neovim: ein schwebendes Fenster, tippen und per Fuzzy-Suche alle Dateien im Projekt durchsuchen.

- **Rust-Kern** (`rust/`): Neovim lädt ihn direkt als Lua-Modul. Er indexiert die Dateien parallel im Hintergrund, beachtet `.gitignore` (über die `ignore`-Crate von ripgrep) und macht das Fuzzy-Matching auf allen Kernen (`nucleo-matcher` aus Helix).
- Ohne gebauten Rust-Kern läuft es trotzdem: Dann holt es die Dateiliste über `fd` → `rg --files` → `git ls-files` → reines Lua und sucht mit Neovims `matchfuzzypos`.
- Hebt die Trefferbuchstaben hervor, Ordnerpfade werden gedimmt
- Bei leerer Suche stehen die zuletzt geöffneten Dateien des Projekts oben
- Icons, wenn `nvim-web-devicons` oder `mini.icons` installiert ist
- Neovim ≥ 0.9

## Volltextsuche (In Dateien suchen)

Öffnen mit `Cmd+Shift+F` oder `<leader>/`, Befehl `:QuickGrep [text]`. Ist im Visual-Modus Text markiert, wird direkt danach gesucht. Die Suche läuft im Rust-Kern mit den Bibliotheken von ripgrep (`grep-searcher` und `grep-regex`), parallel und abbrechbar. Ergebnisse erscheinen schon während der Suche.

```
╭──────────── In Dateien suchen ─────────────╮
│  getUser                                  │
╰────────────────────────────────────────────╯
╭ Ausschließen: Ordner, Globs (Komma) ───────╮
│  legacy, *.min.js, docs/api/              │
╰────────────────────────────────────────────╯
╭──────── 12 Treffer in 4 Dateien ───────────╮
│ src/main.ts:1  const user = getUser()      │
│ src/api/user.ts:8  export function getUser │
```

**Ausschließen-Feld**, Einträge durch Komma getrennt:
- `legacy`: ein reiner Name schließt jeden Ordner oder jede Datei mit diesem Namen aus, egal wo
- `src/legacy/`: ein Pfad gilt relativ zum Projekt
- `*.min.js`, `**/fixtures/**`: Globs wie in `.gitignore`

Zusätzlich gelten immer `.gitignore` und die `ignore`-Liste aus der Config. Das Feld bleibt für die ganze Sitzung erhalten. Den Startwert legst du mit `grep_exclude` fest.

| Taste | Aktion |
|---|---|
| `<Tab>` | Zwischen Suche und Ausschließen wechseln |
| `<C-o>` | Ordner, Dateityp oder Datei des markierten Treffers ausschließen (Auswahlmenü) |
| `<C-r>` | Regex an/aus (Standard: Text wörtlich suchen) |
| `<C-s>` | Groß/klein: smart → exakt → ignorieren |
| `<C-q>` | Alle Treffer in die Quickfix-Liste |
| `<CR>` / `<C-v>` / `<C-x>` / `<C-t>` | Öffnen und an die Stelle springen / vsplit / split / Tab |
| `↑↓` `<C-n>/<C-p>` `<C-d>/<C-u>` | Bewegen |

Geschwindigkeit: 56 MB Rust-Quellcode (2.555 Dateien) durchsucht es in 25–80 ms, auf 2 Kernen und mit warmem Dateicache.

## Installation (lazy.nvim)

```lua
{
  dir = vim.fn.stdpath("config") .. "/local/quickopen.nvim",
  name = "quickopen.nvim",
  build = "cd rust && cargo build --release",
  opts = {},
}
```

Rust braucht man nur zum Bauen (`rustup`). lazy führt `build` bei der Installation und bei Updates aus. Von Hand geht es so:

```bash
cd ~/.config/nvim/local/quickopen.nvim/rust && cargo build --release
```

Prüfen: `:QuickOpenStatus`. Steht im Fenstertitel ein ⚡, ist der Rust-Kern aktiv.

## Suchsyntax (mit Rust-Kern)

Leerzeichen trennen Suchbegriffe, die alle passen müssen. Außerdem gilt die fzf-Syntax: `'exakt`, `^anfang`, `ende$`, `!ausschließen`. Beispiel: `comp vue !test`. Treffer im Dateinamen zählen mehr als im Pfad, zuletzt geöffnete Dateien bekommen einen kleinen Bonus.

## Geschwindigkeit

Gemessen mit 100.000 Dateien auf 2 CPU-Kernen: Das Indexieren dauert etwa 100 ms. Eine Suche dauert 6–20 ms mit dem Rust-Kern und 25–100 ms mit `matchfuzzypos`.

## Rust-API (Lua)

```lua
local core = require("quickopen.native")()
core.index(root, { hidden = true, ignore = { ".git" }, max_depth = nil, follow = false, force = false })
core.status(root)                 --> { count, scanning, generation }
core.files(root, limit)           --> { "pfad", ... }
core.query(root, "q", { limit = 300, boost = { "pfad" } })
                                  --> { { path, score, hl = { start, ende, ... } }, ... }  -- Byte-Bereiche, 0-basiert
core.forget(root)
local id = core.grep_start(root, "text", { regex = false, case = "smart", exclude = { "legacy", "*.min.js" }, limit = 2000 })
core.grep_poll(id, offset)        --> { items = { { path, line, col, text, hl }, ... }, done, total, files, truncated }
core.grep_cancel(id)
```

Ohne Plugin-Manager: Ordner in den `runtimepath` aufnehmen und `require("quickopen").setup()` aufrufen.

## Tasten

| Taste | Aktion |
|---|---|
| `Cmd+P` / `Ctrl+P` | Öffnen (Standard, konfigurierbar) |
| `↓` `Ctrl+N` `Ctrl+J` `Tab` | Nächster Treffer |
| `↑` `Ctrl+P` `Ctrl+K` `Shift+Tab` | Vorheriger Treffer |
| `Enter` | Öffnen |
| `Ctrl+V` / `Ctrl+X` / `Ctrl+T` | In vsplit / split / neuem Tab öffnen |
| `Esc` / `Ctrl+C` | Schließen |

Befehle: `:QuickOpen`, `:QuickGrep`, `:QuickOpenClearCache`, `:QuickOpenStatus`

> `Cmd` (`<D-…>`) kommt nur an, wenn die GUI bzw. das Terminal ihn weiterreicht (Neovide, kitty, WezTerm, Ghostty usw.). `Cmd+Leertaste` belegt macOS mit Spotlight. Willst du eine Leertasten-Variante, nimm z. B. `<leader><space>`.

## Konfiguration (Standardwerte)

```lua
require("quickopen").setup({
  keymaps = { "<D-p>", "<C-p>" },
  width = 0.6,
  height = 0.6,
  border = "rounded",
  max_results = 300,
  hidden = true,
  ignore = { ".git", "node_modules", "target", "dist", "build", ".cache", ".venv", "__pycache__" },
  icons = true,
  recent_first = true,
  native = true, -- Rust-Kern benutzen, wenn gebaut
  grep_keymaps = { "<D-F>", "<leader>/" },
  grep_exclude = {}, -- Startwert fürs Ausschließen-Feld
  grep_limit = 2000,
  grep_min_chars = 2,
  grep_debounce = 60,
})
```

Highlight-Gruppen: `QuickOpenMatch`, `QuickOpenDir`, `QuickOpenSelection`, `QuickOpenGrepFile`, `QuickOpenGrepLine`.
