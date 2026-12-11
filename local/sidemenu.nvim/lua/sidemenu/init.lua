-- sidemenu.nvim — erweiterbares Seitenmenü für Neovim
local M = {}

M.config = {
  side = "right", -- "right" | "left"
  width = 36,
  keymap = "<leader>m", -- Toggle (false = keine Taste)
  title = "Menü", -- String oder function(menu_name) -> string
  close_on_select = false, -- nach Ausführen schließen (pro Item mit `close = true/false` überschreibbar)
  icons = { expanded = "▾", collapsed = "▸" },
  mappings = {}, -- eigene Tasten in der Sidebar: { ["x"] = function(ctx) ... end }
  items = nil, -- Punkte des Standardmenüs
  menus = nil, -- weitere benannte Menüs: { git = { ... }, projekt = { ... } }
}

-- name -> Liste von Items (oder function() -> Liste)
M.menus = { default = {} }
-- name -> { title = string|function, mappings = { [lhs] = function(ctx) end } }
M.menu_opts = {}

local types = require("sidemenu.types")
local ui = require("sidemenu.ui")

---------------------------------------------------------------------------
-- Öffentliche API
---------------------------------------------------------------------------
function M.open(menu, opts) ui.open(menu, opts) end
function M.close() ui.close() end
function M.toggle(menu) ui.toggle(menu) end
function M.refresh() if ui.is_open() then ui.render() end end
function M.is_open() return ui.is_open() end

--- Eigenen Item-Typ registrieren.
--- def = { icon = "", hl = "HlGroup", run = function(item, ctx) end }
function M.register_type(name, def) types.register(name, def) end

--- Ein ganzes Menü setzen/ersetzen.
--- opts = { title = "..."|function(name), mappings = { [lhs] = function(ctx) end } }
--- Menü-Tasten wirken nur, solange dieses Menü angezeigt wird; ctx.item ist der Punkt unter dem Cursor.
function M.set_menu(name, items, opts)
  M.menus[name] = items
  if opts then M.menu_opts[name] = opts end
  M.refresh()
end

--- Welches Menü wird gerade angezeigt?
function M.current_menu() return ui.menu end

-- Item mit id suchen (rekursiv). Gibt item, liste, index zurück.
local function find(list, id)
  if type(list) ~= "table" then return end
  for i, item in ipairs(list) do
    if item.id == id then return item, list, i end
    if type(item.children) == "table" then
      local a, b, c = find(item.children, id)
      if a then return a, b, c end
    end
  end
end

function M.find(id, menu) return find(M.menus[menu or "default"], id) end

--- Item hinzufügen.
--- opts = { menu = "default", parent = "<id einer Gruppe>", pos = <index> }
function M.add(item, opts)
  opts = opts or {}
  local name = opts.menu or "default"
  M.menus[name] = M.menus[name] or {}
  local list = M.menus[name]
  if type(list) == "function" then
    error("sidemenu.add: Menü '" .. name .. "' ist dynamisch (function), add() geht dort nicht")
  end
  if opts.parent then
    local parent = find(list, opts.parent)
    if not parent then error("sidemenu.add: Gruppe '" .. opts.parent .. "' nicht gefunden") end
    parent.children = parent.children or {}
    list = parent.children
  end
  if opts.pos then table.insert(list, opts.pos, item) else table.insert(list, item) end
  M.refresh()
  return item
end

--- Item per id entfernen.
function M.remove(id, menu)
  local _, list, i = find(M.menus[menu or "default"], id)
  if list then table.remove(list, i) end
  M.refresh()
end

--- Item per id ändern (Felder werden übernommen).
function M.update(id, fields, menu)
  local item = find(M.menus[menu or "default"], id)
  if item then
    for k, v in pairs(fields) do item[k] = v end
    M.refresh()
  end
  return item
end

---------------------------------------------------------------------------
-- Setup
---------------------------------------------------------------------------
local function set_hl()
  local function def(name, link) vim.api.nvim_set_hl(0, name, { link = link, default = true }) end
  def("SideMenuNormal", "NormalFloat")
  def("SideMenuCursorLine", "CursorLine")
  def("SideMenuTitle", "Title")
  def("SideMenuHeader", "Special")
  def("SideMenuSeparator", "WinSeparator")
  def("SideMenuGroup", "Directory")
  def("SideMenuIcon", "Special")
  def("SideMenuText", "Normal")
  def("SideMenuLink", "Underlined")
  def("SideMenuFile", "Normal")
  def("SideMenuCmd", "Function")
  def("SideMenuFn", "Normal")
  def("SideMenuDesc", "Comment")
  def("SideMenuKey", "SpecialKey")
end

function M.setup(opts)
  opts = opts or {}
  M.config = vim.tbl_deep_extend("force", M.config, opts)
  if opts.items then M.menus.default = opts.items end
  for name, items in pairs(opts.menus or {}) do M.menus[name] = items end
  M.config.items, M.config.menus = nil, nil

  set_hl()
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = vim.api.nvim_create_augroup("SideMenuHl", { clear = true }),
    callback = set_hl,
  })

  if M.config.keymap then
    vim.keymap.set("n", M.config.keymap, function() M.toggle() end, { desc = "Seitenmenü umschalten" })
  end
end

return M
