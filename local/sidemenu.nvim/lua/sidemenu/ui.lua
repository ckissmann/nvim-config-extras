-- Fenster, Rendering und Tasten der Sidebar
local types = require("sidemenu.types")

local U = {}
local ns = vim.api.nvim_create_namespace("sidemenu")

-- Zustand
U.buf, U.win, U.origin = nil, nil, nil
U.menu = "default"
U.expanded = {} -- path -> bool
U.rows = {} -- zeile (1-basiert) -> { item, path, parent, type }
U.path_row = {} -- path -> zeile
U.item_keys = {} -- per Item/Menü gesetzte Tasten (zum Aufräumen)

local function core() return require("sidemenu") end
local function cfg() return core().config end

local function resolve(v, ...)
  if type(v) == "function" then return v(...) end
  return v
end

local function visible(item)
  if item.cond == nil then return true end
  return resolve(item.cond, item) and true or false
end

function U.is_open() return U.win ~= nil and vim.api.nvim_win_is_valid(U.win) end

---------------------------------------------------------------------------
-- Kontext, der an run()/action() übergeben wird
---------------------------------------------------------------------------
local function make_ctx(row)
  local ctx = { menu = U.menu, path = row.path, item = row.item, type = row.type }
  function ctx.focus_origin()
    if U.origin and vim.api.nvim_win_is_valid(U.origin) and U.origin ~= U.win then
      vim.api.nvim_set_current_win(U.origin)
    else
      -- kein Ursprungsfenster mehr: links von der Sidebar eins aufmachen
      vim.cmd((cfg().side == "right" and "topleft" or "botright") .. " vnew")
      U.origin = vim.api.nvim_get_current_win()
    end
  end
  ctx.close = U.close
  ctx.refresh = U.render
  ctx.open = U.open
  ctx.focus_menu = function() if U.is_open() then vim.api.nvim_set_current_win(U.win) end end
  return ctx
end

---------------------------------------------------------------------------
-- Rendern
---------------------------------------------------------------------------
function U.render()
  if not (U.buf and vim.api.nvim_buf_is_valid(U.buf)) then return end
  local c = cfg()
  local width = U.is_open() and vim.api.nvim_win_get_width(U.win) or c.width

  local cur_path
  if U.is_open() then
    local r = U.rows[vim.api.nvim_win_get_cursor(U.win)[1]]
    cur_path = r and r.path
  end

  local lines, marks = {}, {}
  U.rows, U.path_row = {}, {}

  local function push(text, row, hls, virt)
    lines[#lines + 1] = text
    local n = #lines
    if row then
      U.rows[n] = row
      U.path_row[row.path] = n
    end
    for _, h in ipairs(hls or {}) do marks[#marks + 1] = { n - 1, h[1], h[2], h[3] } end
    if virt then marks[#marks + 1] = { n - 1, "virt", virt } end
  end

  -- Titel (pro Menü überschreibbar)
  local mopts = core().menu_opts[U.menu] or {}
  local title = resolve(mopts.title or c.title, U.menu)
  if title and title ~= "" then
    push(" " .. title, nil, { { 0, -1, "SideMenuTitle" } })
    push("")
  end

  local function walk(list, depth, parent)
    for i, item in ipairs(resolve(list) or {}) do
      if visible(item) then
        local t = types.detect(item)
        local def = types.get(t)
        local path = (parent or "") .. "/" .. tostring(item.id or i)
        local indent = " " .. string.rep("  ", depth)
        local text = resolve(item.text, item) or ""
        local row = { item = item, path = path, parent = parent, type = t }

        if t == "separator" then
          local n = math.max(1, width - #indent - 1)
          push(indent .. string.rep("─", n), nil, { { 0, -1, def.hl } })
        elseif t == "header" then
          push(indent .. text, nil, { { 0, -1, item.hl or def.hl } })
        else
          local icon
          local open
          if t == "group" then
            open = U.expanded[path]
            if open == nil then open = item.expanded ~= false end
            icon = (open and c.icons.expanded or c.icons.collapsed)
            if item.icon then icon = icon .. " " .. item.icon end
          else
            icon = item.icon or def.icon or " "
          end
          local prefix = indent .. icon .. " "
          local virt = {}
          if item.desc then virt[#virt + 1] = { " " .. resolve(item.desc, item), "SideMenuDesc" } end
          if item.key then virt[#virt + 1] = { " " .. item.key .. " ", "SideMenuKey" } end
          push(prefix .. text, row, {
            { #indent, #prefix, item.icon_hl or "SideMenuIcon" },
            { #prefix, -1, item.hl or def.hl },
          }, #virt > 0 and virt or nil)

          if t == "group" and open then walk(item.children, depth + 1, path) end
        end
      end
    end
  end

  walk(core().menus[U.menu] or {}, 0, nil)
  if #lines == 0 then lines = { " (leer)" } end

  vim.bo[U.buf].modifiable = true
  vim.api.nvim_buf_set_lines(U.buf, 0, -1, false, lines)
  vim.bo[U.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(U.buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    if m[2] == "virt" then
      vim.api.nvim_buf_set_extmark(U.buf, ns, m[1], 0, { virt_text = m[3], virt_text_pos = "right_align" })
    else
      local e = m[3] == -1 and #lines[m[1] + 1] or m[3]
      if e > m[2] then
        vim.api.nvim_buf_set_extmark(U.buf, ns, m[1], m[2], { end_col = e, hl_group = m[4] })
      end
    end
  end

  U.apply_item_keys()

  -- Cursor wiederherstellen bzw. auf ersten Punkt
  if U.is_open() then
    local target = cur_path and U.path_row[cur_path]
    if not target then
      for n = 1, #lines do if U.rows[n] then target = n break end end
    end
    pcall(vim.api.nvim_win_set_cursor, U.win, { target or 1, 0 })
  end
end

---------------------------------------------------------------------------
-- Aktionen
---------------------------------------------------------------------------
local function current_row()
  if not U.is_open() then return end
  return U.rows[vim.api.nvim_win_get_cursor(U.win)[1]]
end
U.current_row = current_row

function U.toggle_group(row, state)
  row = row or current_row()
  if not row or row.type ~= "group" then return false end
  local open = U.expanded[row.path]
  if open == nil then open = row.item.expanded ~= false end
  if state == nil then state = not open end
  U.expanded[row.path] = state
  U.render()
  return true
end

function U.activate(row)
  row = row or current_row()
  if not row then return end
  if row.type == "group" then return U.toggle_group(row) end
  local def = types.get(row.type)
  if not def.run then return end
  local ctx = make_ctx(row)
  local ok, err = pcall(def.run, row.item, ctx)
  if not ok then vim.notify("sidemenu: " .. tostring(err), vim.log.levels.ERROR) end
  local close = row.item.close
  if close == nil then close = cfg().close_on_select end
  if close then U.close() elseif row.item.refresh then U.render() end
end

-- zum nächsten auswählbaren Punkt springen (j/k überspringen Header etc.)
function U.move(dir)
  if not U.is_open() then return end
  local n = vim.api.nvim_win_get_cursor(U.win)[1]
  local count = vim.api.nvim_buf_line_count(U.buf)
  for _ = 1, vim.v.count1 do
    local i = n + dir
    while i >= 1 and i <= count and not U.rows[i] do i = i + dir end
    if i >= 1 and i <= count then n = i end
  end
  vim.api.nvim_win_set_cursor(U.win, { n, 0 })
end

function U.collapse_or_parent()
  local row = current_row()
  if not row then return end
  if row.type == "group" then
    local open = U.expanded[row.path]
    if open == nil then open = row.item.expanded ~= false end
    if open then return U.toggle_group(row, false) end
  end
  local p = row.parent and U.path_row[row.parent]
  if p then vim.api.nvim_win_set_cursor(U.win, { p, 0 }) end
end

function U.expand_or_run()
  local row = current_row()
  if not row then return end
  if row.type == "group" then return U.toggle_group(row, true) end
  U.activate(row)
end

---------------------------------------------------------------------------
-- Tasten
---------------------------------------------------------------------------
function U.apply_item_keys()
  for _, k in ipairs(U.item_keys) do pcall(vim.keymap.del, "n", k, { buffer = U.buf }) end
  U.item_keys = {}
  for _, row in pairs(U.rows) do
    if row.item.key then
      local r = row
      vim.keymap.set("n", r.item.key, function() U.activate(r) end,
        { buffer = U.buf, nowait = true, desc = "sidemenu: " .. tostring(r.item.text) })
      U.item_keys[#U.item_keys + 1] = r.item.key
    end
  end
  -- Tasten des aktuellen Menüs
  local mopts = core().menu_opts[U.menu] or {}
  for lhs, fn in pairs(mopts.mappings or {}) do
    vim.keymap.set("n", lhs, function()
      local ok, err = pcall(fn, make_ctx(current_row() or {}))
      if not ok then vim.notify("sidemenu: " .. tostring(err), vim.log.levels.ERROR) end
    end, { buffer = U.buf, nowait = true, silent = true })
    U.item_keys[#U.item_keys + 1] = lhs
  end
end

local function help()
  vim.notify(table.concat({
    "sidemenu",
    "  <CR> / o / Doppelklick  ausführen / auf-zuklappen",
    "  l / h                   aufklappen / zuklappen bzw. zur Gruppe",
    "  <Tab> / za              Gruppe umschalten",
    "  j / k                   nächster / vorheriger Punkt",
    "  R                       neu laden",
    "  q                       schließen",
  }, "\n"))
end

local function setup_buffer_keys(buf)
  local function map(lhs, fn) vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, silent = true }) end
  map("<CR>", function() U.activate() end)
  map("o", function() U.activate() end)
  map("<2-LeftMouse>", function() U.activate() end)
  map("l", U.expand_or_run)
  map("h", U.collapse_or_parent)
  map("<Tab>", function() U.toggle_group() end)
  map("za", function() U.toggle_group() end)
  map("j", function() U.move(1) end)
  map("k", function() U.move(-1) end)
  map("<Down>", function() U.move(1) end)
  map("<Up>", function() U.move(-1) end)
  map("R", U.render)
  map("q", U.close)
  map("?", help)
  for lhs, fn in pairs(cfg().mappings or {}) do
    map(lhs, function() fn(make_ctx(current_row() or {})) end)
  end
end

---------------------------------------------------------------------------
-- Fenster
---------------------------------------------------------------------------
local function ensure_buf()
  if U.buf and vim.api.nvim_buf_is_valid(U.buf) then return U.buf end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = "sidemenu"
  pcall(vim.api.nvim_buf_set_name, buf, "sidemenu://menu")
  setup_buffer_keys(buf)
  U.buf = buf
  return buf
end

function U.open(menu, opts)
  opts = opts or {}
  if menu then U.menu = menu end
  local c = cfg()
  if not U.is_open() then
    U.origin = vim.api.nvim_get_current_win()
    local buf = ensure_buf()
    vim.cmd((c.side == "left" and "topleft" or "botright") .. " vertical " .. c.width .. "split")
    U.win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(U.win, buf)
    local wo = vim.wo[U.win]
    wo.number, wo.relativenumber = false, false
    wo.signcolumn, wo.foldcolumn = "no", "0"
    wo.wrap, wo.list, wo.spell = false, false, false
    wo.cursorline, wo.winfixwidth = true, true
    wo.statuscolumn = ""
    wo.winbar = ""
    wo.winhighlight = "Normal:SideMenuNormal,CursorLine:SideMenuCursorLine"
    vim.api.nvim_create_autocmd("WinClosed", {
      pattern = tostring(U.win), once = true,
      callback = function() U.win = nil end,
    })
    if opts.focus == false and vim.api.nvim_win_is_valid(U.origin) then
      U.render()
      vim.api.nvim_set_current_win(U.origin)
      return
    end
  else
    vim.api.nvim_set_current_win(U.win)
  end
  U.render()
end

function U.close()
  if U.is_open() then
    -- letztes Fenster? Dann nicht schließen, sondern leeren Buffer zeigen
    if #vim.api.nvim_tabpage_list_wins(0) == 1 then
      vim.cmd("enew")
    else
      vim.api.nvim_win_close(U.win, true)
    end
  end
  U.win = nil
  if U.origin and vim.api.nvim_win_is_valid(U.origin) then vim.api.nvim_set_current_win(U.origin) end
end

function U.toggle(menu)
  if U.is_open() and (menu == nil or menu == U.menu) then return U.close() end
  U.open(menu)
end

return U
