# sidemenu.nvim

Erweiterbares Seitenmenü für Neovim: ein Panel rechts (oder links) mit Menüpunkten, Links, Dateien, Befehlen, Lua-Aktionen und aufklappbaren Gruppen. Gedacht als Grundgerüst zum Ausbauen.

```
 Menü

 Projekt
  Neovim-Config          config  c
 󰌹 Neovim Doku
 ──────────────────────────────────
 ▾ Git
    Neogit                       g
    Diffview
   • Branch anzeigen
 ▸ Plugins
```

## Struktur

```
sidemenu.nvim/
├── plugin/sidemenu.lua      Befehle :SideMenu, :SideMenuOpen, :SideMenuClose
└── lua/sidemenu/
    ├── init.lua             öffentliche API, Setup, Menü-Verwaltung
    ├── ui.lua               Fenster, Rendering, Tasten
    ├── types.lua            Item-Typen (hier kommen neue Typen dazu)
    └── notes.lua            Erweiterung: Notizen zu Codezeilen (pro Projekt, mit Gruppen)
```

## Installation (lazy.nvim)

Den Ordner nach `~/.config/nvim/local/sidemenu.nvim` entpacken und in `plugin_specs` eintragen:

```lua
{
  dir = vim.fn.stdpath("config") .. "/local/sidemenu.nvim",
  name = "sidemenu.nvim",
  config = function() require("config.sidemenu") end,
},
```

Deine Menüs schreibst du dann in `~/.config/nvim/lua/config/sidemenu.lua` (Beispiel unten).

## Beispiel-Config

```lua
local sm = require("sidemenu")

sm.setup({
  side = "right",
  width = 36,
  keymap = "<leader>m",
  title = "Menü",
  items = {
    { type = "header", text = "Projekt" },
    { text = "Neovim-Config", file = vim.fn.stdpath("config") .. "/init.lua", key = "c", desc = "config" },
    { text = "Neovim Doku", url = "https://neovim.io/doc/" },
    { type = "separator" },

    { id = "git", text = "Git", children = {
      { text = "Neogit", cmd = "Neogit", key = "g" },
      { text = "Diffview", cmd = "DiffviewOpen" },
      { text = "Branch anzeigen", action = function()
          vim.notify(vim.fn.system("git branch --show-current"))
        end },
    }},

    { id = "plugins", text = "Plugins", expanded = false, children = {
      { text = "Lazy", cmd = "Lazy" },
      { text = "Mason", cmd = "Mason", cond = function() return vim.fn.exists(":Mason") == 2 end },
    }},

    { text = "Tests laufen lassen", shell = "make test" },
  },
})
```

## Notizen zu Codezeilen (`sidemenu.notes`)

Hängt Notizen an Codezeilen, getrennt pro Projekt und in Gruppen sortiert. In der Sidebar erscheinen sie als eigenes Menü, im Code als Zeichen in der Signspalte und als grauer Text am Zeilenende.

```lua
require("sidemenu.notes").setup()   -- nach require("sidemenu").setup(...)
```

```
 Notizen · mein-projekt

 ▾ 󰉋 Bugs (2)
   󰍨 Rückgabewert prüfen       app.lua:4
   󰍨 Race Condition beim Login  auth.ts:88
 ▾ 󰉋 Performance (1)
   󰍨 b() muss gecacht werden   app.lua:7
```

**Im Code**

| Taste / Befehl | Aktion |
|---|---|
| `<leader>na` / `:Note` | Notiz an der Zeile anlegen: Text eingeben, dann Gruppe wählen oder neu anlegen. Im Visual-Modus für den markierten Bereich |
| `:Note text` | Schnell: Notiz direkt mit Text, kommt in die zuletzt benutzte Gruppe |
| `<leader>ne` / `:NoteEdit` | Notiz in dieser Zeile ändern |
| `<leader>nd` / `:NoteDelete` | Notiz in dieser Zeile löschen (`:NoteUndo` holt sie zurück) |
| `]n` / `[n` | Nächste / vorherige Notiz in der Datei |
| `<leader>nn` / `:Notes` | Notizen-Sidebar ein/aus |
| `:NotesVirtToggle` | Text am Zeilenende an/aus |

**In der Notizen-Sidebar**: `<CR>` springt hin, `a` legt eine Notiz an der Cursorzeile im Editor an (in der Gruppe unter dem Cursor), `e` ändert eine Notiz oder benennt eine Gruppe um, `d` löscht, `m` verschiebt in eine andere Gruppe, `G` legt eine neue Gruppe an, `K`/`J` sortieren Gruppen, `u` stellt Gelöschtes wieder her und `<BS>` geht zurück zum Hauptmenü.

**Projekt** = nächster Ordner mit `.git` über dem aktuellen Verzeichnis (`root_markers`), sonst das aktuelle Verzeichnis. Nach `:cd` werden automatisch die Notizen des neuen Projekts angezeigt.

**Zeilen wandern mit**: Beim Editieren folgen die Notizen ihrer Zeile. Ändert sich die Datei außerhalb von Neovim (Git-Pull, anderer Editor), wird die Zeile beim nächsten Öffnen über ihren Inhalt wiedergefunden, bis 300 Zeilen entfernt.

**Speicherort**

- `storage = "data"` (Standard): `~/.local/share/nvim/sidemenu-notes/<projekt>-<hash>.json`, privat
- `storage = "project"`: `<projekt>/.nvim/notes.json`. Kann eingecheckt und mit dem Team geteilt werden, eine Notiz pro Zeile, das gibt saubere Diffs

```lua
require("sidemenu.notes").setup({
  storage = "data",
  root_markers = { ".git" },
  default_group = "Allgemein",
  signs = true,
  virt_text = true,
  sign_text = "󰍨",
  keymaps = { add = "<leader>na", edit = "<leader>ne", delete = "<leader>nd", toggle = "<leader>nn", next = "]n", prev = "[n" },
})
```

Die Notizen auch im Hauptmenü als aufklappbare Gruppe zeigen:

```lua
items = { require("sidemenu.notes").group_item(), ... }
```

## Item-Felder

| Feld | Bedeutung |
|---|---|
| `text` | Anzeigetext (String oder `function(item) -> string`) |
| `id` | Optionale ID, nötig für `add`/`remove`/`update` und `parent` |
| `icon`, `icon_hl` | Eigenes Icon und Highlight |
| `hl` | Highlight-Gruppe für den Text |
| `desc` | Grauer Text rechts (String oder Funktion) |
| `key` | Taste, die den Punkt im Menü direkt auslöst (wird rechts angezeigt) |
| `cond` | `function(item) -> bool`, Punkt nur anzeigen, wenn true |
| `close` | Menü nach dem Ausführen schließen (überschreibt `close_on_select`) |
| `refresh` | Menü nach dem Ausführen neu zeichnen |

Der Typ ergibt sich aus den Feldern, du kannst ihn aber auch mit `type = "..."` festlegen:

| Typ | Feld | Tut |
|---|---|---|
| `group` | `children = {...}` oder `function() -> {...}` | Aufklappbar, `expanded = false` für zugeklappt |
| `url` | `url = "https://…"` | Im Browser öffnen |
| `file` | `file = "~/pfad"` | Im Editorfenster öffnen |
| `cmd` | `cmd = "Neogit"` | Vim-Befehl ausführen |
| `shell` | `shell = "make test"` | Im Terminal-Split ausführen |
| `fn` | `action = function(item, ctx) end` | Eigene Lua-Funktion |
| `header` | `type = "header"` | Überschrift (nicht auswählbar) |
| `separator` | `type = "separator"` | Trennlinie |

## Erweitern

**Eigenen Typ registrieren**, zum Beispiel SSH-Hosts:

```lua
sm.register_type("ssh", {
  icon = "󰣀",
  hl = "String",
  run = function(item, ctx)
    ctx.focus_origin()
    vim.cmd("botright 15split | terminal ssh " .. item.host)
  end,
})

sm.add({ type = "ssh", text = "Proxmox", host = "root@proxmox.lan" }, { parent = "server" })
```

**Dynamische Punkte**: `children` als Funktion wird bei jedem Zeichnen neu ausgewertet (aktualisieren mit `R`):

```lua
{ text = "Offene Buffer", children = function()
    local out = {}
    for _, b in ipairs(vim.fn.getbufinfo({ buflisted = 1 })) do
      if b.name ~= "" then
        out[#out + 1] = { text = vim.fn.fnamemodify(b.name, ":t"), file = b.name }
      end
    end
    return out
  end },
```

**Mehrere Menüs**:

```lua
sm.set_menu("git", { ... })
-- :SideMenu git   oder   require("sidemenu").toggle("git")
```

**API**

```lua
sm.open(menu?, { focus = false })   sm.close()   sm.toggle(menu?)   sm.refresh()
sm.add(item, { menu?, parent?, pos? })
sm.remove(id, menu?)
sm.update(id, { text = "neu" }, menu?)
sm.find(id, menu?)
sm.set_menu(name, items, { title = "…" | function(name), mappings = { [lhs] = function(ctx) end } })
sm.current_menu()
sm.register_type(name, { icon, hl, run = function(item, ctx) end, selectable })
```

`ctx` in `run`/`action`/Menü-Tasten: `ctx.focus_origin()`, `ctx.focus_menu()`, `ctx.close()`, `ctx.refresh()`, `ctx.open(menu)`, `ctx.item`, `ctx.type`, `ctx.menu`.

**Eigene Tasten pro Menü**: Sie gelten nur, solange dieses Menü angezeigt wird. `notes.lua` nutzt das für `a`/`e`/`d`/`m`/…, als Vorlage für eigene Erweiterungen:

```lua
sm.set_menu("todo", function() return build_items() end, {
  title = "Todos",
  mappings = { x = function(ctx) mark_done(ctx.item) ; ctx.refresh() end },
})
```

**Eigene Tasten im Menü**:

```lua
sm.setup({ mappings = { ["y"] = function(ctx) vim.fn.setreg("+", ctx.item and ctx.item.url or "") end } })
```

## Tasten im Menü

| Taste | Aktion |
|---|---|
| `<CR>` / `o` / Doppelklick | Ausführen bzw. Gruppe umschalten |
| `l` / `h` | Aufklappen / zuklappen bzw. zur Gruppe springen |
| `<Tab>` / `za` | Gruppe umschalten |
| `j` / `k` | Nächster / vorheriger Punkt (überspringt Überschriften) |
| `R` | Neu zeichnen |
| `q` | Schließen |
| `?` | Hilfe |

## Highlights

`SideMenuNormal`, `SideMenuCursorLine`, `SideMenuTitle`, `SideMenuHeader`, `SideMenuSeparator`, `SideMenuGroup`, `SideMenuIcon`, `SideMenuText`, `SideMenuLink`, `SideMenuFile`, `SideMenuCmd`, `SideMenuFn`, `SideMenuDesc`, `SideMenuKey`
