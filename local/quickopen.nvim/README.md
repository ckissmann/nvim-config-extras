# quickopen.nvim

Quick Open wie in VS Code (Cmd+P) für Neovim: ein schwebendes Fenster, tippen und per Fuzzy-Suche alle Dateien im Projekt durchsuchen.

- Keine Abhängigkeiten (nutzt Neovims eingebautes `matchfuzzypos`)
- Holt die Dateiliste schnell über `fd` → `rg --files` → `git ls-files` → reines Lua (Fallback)
- Hebt die Trefferbuchstaben hervor, Ordnerpfade werden gedimmt
- Bei leerer Suche stehen die zuletzt geöffneten Dateien des Projekts oben
- Icons, wenn `nvim-web-devicons` oder `mini.icons` installiert ist
- Neovim ≥ 0.9

## Installation (lazy.nvim)

```lua
{
  dir = "~/pfad/zu/quickopen.nvim", -- oder "dein-user/quickopen.nvim" nach dem Push
  opts = {},
}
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

Befehle: `:QuickOpen`, `:QuickOpenClearCache`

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
})
```

Highlight-Gruppen: `QuickOpenMatch`, `QuickOpenDir`, `QuickOpenSelection`.
