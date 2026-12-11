-- sidemenu.notes — Notizen zu Codezeilen, pro Projekt, in Gruppen.
-- Erweiterung für sidemenu.nvim (eigenes Menü "notes" + Item-Typ "note").
--
--   require("sidemenu.notes").setup({ ... })
--   :Note [text]   :NoteEdit   :NoteDelete   :NoteUndo   :Notes   :NotesVirtToggle
local N = {}

N.config = {
  menu = "notes", -- Name des Sidebar-Menüs (:SideMenu notes)
  storage = "data", -- "data": ~/.local/share/nvim/sidemenu-notes/ | "project": <root>/.nvim/notes.json (teilbar per Git)
  root_markers = { ".git" }, -- woran ein Projekt erkannt wird (sonst: aktueller Ordner)
  default_group = "Allgemein",
  signs = true, -- Zeichen in der Signspalte
  virt_text = true, -- Notiztext grau am Zeilenende
  sign_text = "󰍨",
  keymaps = {
    add = "<leader>na", -- Notiz an Cursor/Markierung
    edit = "<leader>ne",
    delete = "<leader>nd",
    toggle = "<leader>nn", -- Notizen-Sidebar
    next = "]n",
    prev = "[n",
  },
}

local uv = vim.uv or vim.loop
local ns = vim.api.nvim_create_namespace("sidemenu_notes")
local store = { root = nil, groups = {}, notes = {}, last_group = nil }
local marks = {} -- note.id -> { buf, id }
local trash = {} -- zuletzt gelöschte Notizen (für :NoteUndo)
math.randomseed(os.time() + (uv.hrtime() % 100000))

local function sm() return require("sidemenu") end
local function refresh() pcall(sm().refresh) end
local function trim(s) return vim.trim(s or "") end

---------------------------------------------------------------------------
-- Projekt & Speicher
---------------------------------------------------------------------------
function N.root()
  local cwd = uv.cwd()
  if vim.fs.root then
    local r = vim.fs.root(cwd, N.config.root_markers)
    if r then return r end
  else
    local found = vim.fs.find(N.config.root_markers, { upward = true, path = cwd })[1]
    if found then return vim.fs.dirname(found) end
  end
  return cwd
end

local function storage_path(root)
  if N.config.storage == "project" then return root .. "/.nvim/notes.json" end
  local name = vim.fs.basename(root):gsub("[^%w%-_.]", "_")
  return vim.fn.stdpath("data") .. "/sidemenu-notes/" .. name .. "-" .. vim.fn.sha256(root):sub(1, 10) .. ".json"
end

local function relpath(abs)
  if not abs or abs == "" or not store.root then return nil end
  abs = vim.fn.fnamemodify(abs, ":p")
  local prefix = store.root:gsub("/$", "") .. "/"
  if abs:sub(1, #prefix) == prefix then return abs:sub(#prefix + 1) end
  return nil
end

local function load(root)
  store = { root = root, groups = {}, notes = {} }
  marks = {}
  local f = io.open(storage_path(root), "r")
  if not f then return end
  local ok, data = pcall(vim.json.decode, f:read("*a"))
  f:close()
  if ok and type(data) == "table" then
    store.groups = data.groups or {}
    store.notes = data.notes or {}
    store.last_group = data.last_group
  end
end

local function ensure_loaded()
  local r = N.root()
  if store.root ~= r then load(r) end
end

-- Positionen aus den Extmarks übernehmen (Zeilen verschieben sich beim Editieren)
local function sync()
  for _, n in ipairs(store.notes) do
    local m = marks[n.id]
    if m and vim.api.nvim_buf_is_valid(m.buf) then
      local ok, pos = pcall(vim.api.nvim_buf_get_extmark_by_id, m.buf, ns, m.id, {})
      if ok and pos and pos[1] then
        local line = pos[1] + 1
        if line ~= n.line then
          n.end_line = line + ((n.end_line or n.line) - n.line)
          n.line = line
        end
        n.context = trim(vim.api.nvim_buf_get_lines(m.buf, pos[1], pos[1] + 1, false)[1])
      end
    end
  end
end

local function save()
  if not store.root then return end
  sync()
  local path = storage_path(store.root)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  -- eine Notiz pro Zeile -> gut lesbare Git-Diffs bei storage = "project"
  local parts = {}
  for _, n in ipairs(store.notes) do parts[#parts + 1] = "  " .. vim.json.encode(n) end
  local out = table.concat({
    "{",
    ' "version": 1,',
    ' "root": ' .. vim.json.encode(store.root) .. ",",
    ' "last_group": ' .. vim.json.encode(store.last_group or vim.NIL) .. ",",
    ' "groups": ' .. vim.json.encode(store.groups) .. ",",
    ' "notes": [',
    table.concat(parts, ",\n"),
    " ]",
    "}",
  }, "\n")
  if #store.groups == 0 then out = out:gsub('"groups": {}', '"groups": []') end
  local f = io.open(path, "w")
  if f then f:write(out .. "\n"); f:close() end
end

---------------------------------------------------------------------------
-- Gruppen
---------------------------------------------------------------------------
local function find_group(name)
  for i, g in ipairs(store.groups) do if g.name == name then return g, i end end
end

local function ensure_group(name)
  if not find_group(name) then table.insert(store.groups, { name = name }) end
end

local function group_notes(name)
  local out = {}
  for _, n in ipairs(store.notes) do if n.group == name then out[#out + 1] = n end end
  table.sort(out, function(a, b)
    if a.file ~= b.file then return a.file < b.file end
    return a.line < b.line
  end)
  return out
end

local function pick_group(cb, prompt)
  local names = {}
  for _, g in ipairs(store.groups) do names[#names + 1] = g.name end
  local NEW = "＋ Neue Gruppe…"
  local function ask_new()
    vim.ui.input({ prompt = "Gruppenname: ", default = #names == 0 and N.config.default_group or "" }, function(name)
      name = trim(name)
      if name ~= "" then cb(name) end
    end)
  end
  if #names == 0 then return ask_new() end
  -- zuletzt benutzte Gruppe nach oben
  if store.last_group then
    for i, n in ipairs(names) do
      if n == store.last_group then table.remove(names, i); table.insert(names, 1, n) break end
    end
  end
  names[#names + 1] = NEW
  vim.ui.select(names, { prompt = prompt or "Gruppe:" }, function(choice)
    if not choice then return end
    if choice == NEW then return vim.schedule(ask_new) end
    cb(choice)
  end)
end

---------------------------------------------------------------------------
-- Markierungen im Buffer (Sign + Text am Zeilenende)
---------------------------------------------------------------------------
-- Notiz wiederfinden, falls die Datei außerhalb geändert wurde (Zeileninhalt vergleichen)
local function relocate(buf, n)
  local count = vim.api.nvim_buf_line_count(buf)
  local function text(l) return trim(vim.api.nvim_buf_get_lines(buf, l - 1, l, false)[1]) end
  if not n.context or n.context == "" then return end
  if n.line <= count and text(n.line) == n.context then return end
  for d = 1, 300 do
    for _, l in ipairs({ n.line - d, n.line + d }) do
      if l >= 1 and l <= count and text(l) == n.context then
        n.end_line = l + ((n.end_line or n.line) - n.line)
        n.line = l
        return
      end
    end
  end
end

function N.place(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then return end
  local rel = relpath(vim.api.nvim_buf_get_name(buf))
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for id, m in pairs(marks) do if m.buf == buf then marks[id] = nil end end
  if not rel then return end
  local c = N.config
  local count = vim.api.nvim_buf_line_count(buf)
  for _, n in ipairs(store.notes) do
    if n.file == rel then
      relocate(buf, n)
      local row = math.max(0, math.min(n.line, count) - 1)
      local opts = { priority = 20 }
      if c.signs then opts.sign_text, opts.sign_hl_group = c.sign_text, "SideMenuNoteSign" end
      if c.virt_text then
        local first = (n.text or ""):gsub("\n.*", "")
        opts.virt_text = { { "  " .. c.sign_text .. " " .. first, "SideMenuNoteVirt" } }
        opts.virt_text_pos = "eol"
      end
      local ok, id = pcall(vim.api.nvim_buf_set_extmark, buf, ns, row, 0, opts)
      if ok then marks[n.id] = { buf = buf, id = id } end
    end
  end
end

local function place_all()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) then N.place(b) end
  end
end

local function buf_of(n)
  local m = marks[n.id]
  if m and vim.api.nvim_buf_is_valid(m.buf) then return m.buf end
end

---------------------------------------------------------------------------
-- Notizen bearbeiten
---------------------------------------------------------------------------
local function new_id() return string.format("%x%04x", os.time(), math.random(0, 0xffff)) end

--- Notiz an der aktuellen Zeile (oder Bereich) anlegen.
--- opts = { text, group, line1, line2 }
function N.add(opts)
  opts = opts or {}
  ensure_loaded()
  local buf = vim.api.nvim_get_current_buf()
  local file = vim.api.nvim_buf_get_name(buf)
  if vim.bo[buf].buftype ~= "" or file == "" then
    return vim.notify("Notizen gehen nur in Dateien.", vim.log.levels.WARN)
  end
  local rel = relpath(file)
  if not rel then
    return vim.notify("Datei liegt nicht im Projekt " .. store.root, vim.log.levels.WARN)
  end
  local l1 = opts.line1 or vim.api.nvim_win_get_cursor(0)[1]
  local l2 = opts.line2 or l1
  local context = trim(vim.api.nvim_buf_get_lines(buf, l1 - 1, l1, false)[1])

  local function finish(text, group)
    local n = {
      id = new_id(), file = rel, line = l1, end_line = l2, text = text,
      group = group, context = context, created = os.time(),
    }
    table.insert(store.notes, n)
    ensure_group(group)
    store.last_group = group
    N.place(buf)
    save()
    refresh()
  end

  local function with_text(text)
    text = trim(text)
    if text == "" then return end
    if opts.group then return finish(text, opts.group) end
    if opts.quick and (store.last_group or #store.groups == 0) then
      return finish(text, store.last_group or N.config.default_group)
    end
    vim.schedule(function() pick_group(function(g) finish(text, g) end) end)
  end

  if opts.text then return with_text(opts.text) end
  vim.ui.input({ prompt = ("Notiz %s:%d: "):format(vim.fs.basename(rel), l1) }, with_text)
end

-- Notizen an der Cursorzeile des aktuellen Buffers
local function notes_at_cursor()
  ensure_loaded()
  sync()
  local buf = vim.api.nvim_get_current_buf()
  local rel = relpath(vim.api.nvim_buf_get_name(buf))
  local line = vim.api.nvim_win_get_cursor(0)[1]
  local out = {}
  for _, n in ipairs(store.notes) do
    if n.file == rel and line >= n.line and line <= (n.end_line or n.line) then out[#out + 1] = n end
  end
  return out
end

local function with_note(list, cb)
  if #list == 0 then return vim.notify("Keine Notiz in dieser Zeile.", vim.log.levels.INFO) end
  if #list == 1 then return cb(list[1]) end
  vim.ui.select(list, { prompt = "Welche Notiz?", format_item = function(n) return n.text end }, function(n)
    if n then cb(n) end
  end)
end

function N.edit_note(n)
  vim.ui.input({ prompt = "Notiz: ", default = n.text }, function(text)
    text = trim(text)
    if text == "" then return end
    n.text = text
    n.updated = os.time()
    local b = buf_of(n)
    if b then N.place(b) end
    save()
    refresh()
  end)
end

function N.delete_note(n)
  for i, x in ipairs(store.notes) do
    if x.id == n.id then
      table.remove(store.notes, i)
      table.insert(trash, n)
      break
    end
  end
  local b = buf_of(n)
  marks[n.id] = nil
  if b then N.place(b) end
  save()
  refresh()
  vim.notify("Notiz gelöscht (:NoteUndo stellt sie wieder her)")
end

function N.move_note(n)
  pick_group(function(g)
    n.group = g
    ensure_group(g)
    store.last_group = g
    save()
    refresh()
  end, "In Gruppe verschieben:")
end

function N.undo()
  local n = table.remove(trash)
  if not n then return vim.notify("Nichts zum Wiederherstellen.") end
  ensure_loaded()
  table.insert(store.notes, n)
  ensure_group(n.group)
  place_all()
  save()
  refresh()
end

function N.edit() with_note(notes_at_cursor(), N.edit_note) end
function N.delete() with_note(notes_at_cursor(), N.delete_note) end

function N.jump(n)
  local path = store.root .. "/" .. n.file
  vim.cmd("edit " .. vim.fn.fnameescape(vim.fn.fnamemodify(path, ":~:.")))
  local count = vim.api.nvim_buf_line_count(0)
  pcall(vim.api.nvim_win_set_cursor, 0, { math.min(n.line, count), 0 })
  vim.cmd("normal! zz")
end

-- nächste/vorherige Notiz im aktuellen Buffer
function N.goto_next(dir)
  ensure_loaded()
  sync()
  local rel = relpath(vim.api.nvim_buf_get_name(0))
  local cur = vim.api.nvim_win_get_cursor(0)[1]
  local lines = {}
  for _, n in ipairs(store.notes) do if n.file == rel then lines[#lines + 1] = n.line end end
  table.sort(lines)
  local target
  if dir > 0 then
    for _, l in ipairs(lines) do if l > cur then target = l break end end
    target = target or lines[1]
  else
    for i = #lines, 1, -1 do if lines[i] < cur then target = lines[i] break end end
    target = target or lines[#lines]
  end
  if target then vim.api.nvim_win_set_cursor(0, { target, 0 }) end
end

-- Gruppen ---------------------------------------------------------------
function N.add_group()
  ensure_loaded()
  vim.ui.input({ prompt = "Neue Gruppe: " }, function(name)
    name = trim(name)
    if name == "" or find_group(name) then return end
    table.insert(store.groups, { name = name })
    save()
    refresh()
  end)
end

function N.rename_group(name)
  vim.ui.input({ prompt = "Gruppe umbenennen: ", default = name }, function(new)
    new = trim(new)
    if new == "" or new == name or find_group(new) then return end
    find_group(name).name = new
    for _, n in ipairs(store.notes) do if n.group == name then n.group = new end end
    if store.last_group == name then store.last_group = new end
    save()
    refresh()
  end)
end

function N.delete_group(name)
  local list = group_notes(name)
  if #list > 0 then
    local ok = vim.fn.confirm(("Gruppe '%s' mit %d Notiz(en) löschen?"):format(name, #list), "&Ja\n&Nein", 2)
    if ok ~= 1 then return end
  end
  local _, i = find_group(name)
  if i then table.remove(store.groups, i) end
  for k = #store.notes, 1, -1 do
    if store.notes[k].group == name then table.insert(trash, table.remove(store.notes, k)) end
  end
  place_all()
  save()
  refresh()
end

function N.move_group(name, d)
  local _, i = find_group(name)
  local j = i and i + d
  if not j or j < 1 or j > #store.groups then return end
  store.groups[i], store.groups[j] = store.groups[j], store.groups[i]
  save()
  refresh()
end

---------------------------------------------------------------------------
-- Sidebar
---------------------------------------------------------------------------
function N.items()
  ensure_loaded()
  sync()
  local items = {}
  for _, g in ipairs(store.groups) do
    local children = {}
    for _, n in ipairs(group_notes(g.name)) do
      local first = (n.text or ""):gsub("\n.*", "")
      children[#children + 1] = {
        id = "n:" .. n.id, type = "note", text = first, note = n,
        desc = vim.fs.basename(n.file) .. ":" .. n.line,
      }
    end
    if #children == 0 then children = { { text = "(leer)", hl = "Comment" } } end
    items[#items + 1] = {
      id = "g:" .. g.name, text = ("%s (%d)"):format(g.name, #group_notes(g.name)),
      icon = g.icon or "󰉋", group_name = g.name, children = children,
    }
  end
  if #items == 0 then
    items[#items + 1] = { text = "Noch keine Notizen.", hl = "Comment" }
    items[#items + 1] = { text = "In einer Datei: <leader>na", hl = "Comment" }
  end
  items[#items + 1] = { type = "separator" }
  items[#items + 1] = { text = "a Notiz  G Gruppe  e ändern  d löschen", hl = "Comment" }
  items[#items + 1] = { text = "m verschieben  K/J Gruppe hoch/runter", hl = "Comment" }
  return items
end

--- Gruppe für ein anderes Menü (z. B. im Standardmenü einbinden)
function N.group_item(opts)
  return vim.tbl_extend("force", {
    text = "Notizen", icon = N.config.sign_text,
    children = function()
      local out = {}
      for _, it in ipairs(N.items()) do
        if it.type == "separator" then break end
        out[#out + 1] = it
      end
      return out
    end,
  }, opts or {})
end

local function current_note(ctx) return ctx.item and ctx.item.note end
local function current_group(ctx)
  if not ctx.item then return end
  if ctx.item.group_name then return ctx.item.group_name end
  if ctx.item.note then return ctx.item.note.group end
end

local function menu_mappings()
  return {
    a = function(ctx)
      ctx.focus_origin()
      local g = current_group(ctx)
      N.add(g and { group = g } or nil)
    end,
    e = function(ctx)
      local n = current_note(ctx)
      if n then return N.edit_note(n) end
      if ctx.item and ctx.item.group_name then N.rename_group(ctx.item.group_name) end
    end,
    d = function(ctx)
      local n = current_note(ctx)
      if n then return N.delete_note(n) end
      if ctx.item and ctx.item.group_name then N.delete_group(ctx.item.group_name) end
    end,
    m = function(ctx)
      local n = current_note(ctx)
      if n then N.move_note(n) end
    end,
    G = function() N.add_group() end,
    u = function() N.undo() end,
    K = function(ctx) local g = current_group(ctx); if g then N.move_group(g, -1) end end,
    J = function(ctx) local g = current_group(ctx); if g then N.move_group(g, 1) end end,
    ["<BS>"] = function(ctx) ctx.open("default") end,
  }
end

function N.toggle_virt()
  N.config.virt_text = not N.config.virt_text
  place_all()
end

---------------------------------------------------------------------------
-- Setup
---------------------------------------------------------------------------
function N.setup(opts)
  N.config = vim.tbl_deep_extend("force", N.config, opts or {})
  local c = N.config

  vim.api.nvim_set_hl(0, "SideMenuNoteSign", { link = "DiagnosticInfo", default = true })
  vim.api.nvim_set_hl(0, "SideMenuNoteVirt", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "SideMenuNote", { link = "Normal", default = true })

  sm().register_type("note", {
    icon = c.sign_text,
    hl = "SideMenuNote",
    run = function(item, ctx)
      ctx.focus_origin()
      N.jump(item.note)
    end,
  })

  sm().set_menu(c.menu, N.items, {
    title = function()
      ensure_loaded()
      return "Notizen · " .. vim.fs.basename(store.root)
    end,
    mappings = menu_mappings(),
  })

  local group = vim.api.nvim_create_augroup("SideMenuNotes", { clear = true })
  vim.api.nvim_create_autocmd({ "BufReadPost", "BufNewFile" }, {
    group = group,
    callback = function(a) ensure_loaded(); N.place(a.buf) end,
  })
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    callback = function(a)
      if store.root and relpath(vim.api.nvim_buf_get_name(a.buf)) then save(); refresh() end
    end,
  })
  vim.api.nvim_create_autocmd("BufUnload", {
    group = group,
    callback = function(a)
      local had = false
      for _, m in pairs(marks) do if m.buf == a.buf then had = true break end end
      if had then
        save()
        for id, m in pairs(marks) do if m.buf == a.buf then marks[id] = nil end end
      end
    end,
  })
  vim.api.nvim_create_autocmd("DirChanged", {
    group = group,
    callback = function()
      if store.root then save() end
      ensure_loaded()
      place_all()
      refresh()
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function() if store.root then save() end end,
  })

  -- Befehle
  vim.api.nvim_create_user_command("Note", function(a)
    N.add({
      text = a.args ~= "" and a.args or nil, quick = a.args ~= "",
      line1 = a.range > 0 and a.line1 or nil, line2 = a.range > 0 and a.line2 or nil,
    })
  end, { nargs = "?", range = true, desc = "Notiz an Zeile/Bereich" })
  vim.api.nvim_create_user_command("NoteEdit", N.edit, { desc = "Notiz in dieser Zeile ändern" })
  vim.api.nvim_create_user_command("NoteDelete", N.delete, { desc = "Notiz in dieser Zeile löschen" })
  vim.api.nvim_create_user_command("NoteUndo", N.undo, { desc = "Zuletzt gelöschte Notiz zurückholen" })
  vim.api.nvim_create_user_command("Notes", function() sm().toggle(c.menu) end, { desc = "Notizen-Sidebar" })
  vim.api.nvim_create_user_command("NotesVirtToggle", N.toggle_virt, { desc = "Notiztext am Zeilenende an/aus" })

  -- Tasten
  local k = c.keymaps or {}
  local function map(mode, lhs, fn, desc) if lhs then vim.keymap.set(mode, lhs, fn, { desc = desc }) end end
  map("n", k.add, function() N.add() end, "Notiz hinzufügen")
  map("x", k.add, function()
    local a, b = vim.fn.line("v"), vim.fn.line(".")
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
    N.add({ line1 = math.min(a, b), line2 = math.max(a, b) })
  end, "Notiz für Markierung")
  map("n", k.edit, N.edit, "Notiz ändern")
  map("n", k.delete, N.delete, "Notiz löschen")
  map("n", k.toggle, function() sm().toggle(c.menu) end, "Notizen-Sidebar")
  map("n", k.next, function() N.goto_next(1) end, "Nächste Notiz")
  map("n", k.prev, function() N.goto_next(-1) end, "Vorherige Notiz")

  -- schon offene Buffer markieren
  ensure_loaded()
  place_all()
end

-- für Tests/Erweiterungen
N._store = function() return store end
N._save = save

return N
