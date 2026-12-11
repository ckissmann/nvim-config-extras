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
    └── types.lua            Item-Typen (hier kommen neue Typen dazu)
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
sm.set_menu(name, items)
sm.register_type(name, { icon, hl, run = function(item, ctx) end, selectable })
```

`ctx` in `run`/`action`: `ctx.focus_origin()`, `ctx.focus_menu()`, `ctx.close()`, `ctx.refresh()`, `ctx.item`, `ctx.menu`.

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
