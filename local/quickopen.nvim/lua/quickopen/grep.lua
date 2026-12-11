-- Volltextsuche in allen Dateien (wie "In Dateien suchen" in VS Code), läuft im Rust-Kern.
local G = {}

local ns = vim.api.nvim_create_namespace("quickopen_grep")
local uv = vim.uv or vim.loop
local PROMPT_Q, PROMPT_X = "  ", "  "

-- bleibt für die Sitzung erhalten
G.state = { exclude = nil, regex = false, case = "smart", last_query = "" }

local S -- offener Picker

local function cfg() return require("quickopen").config end
local function core() return require("quickopen.native")() end

local function text_of(buf, prompt)
  return ((vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""):sub(#prompt + 1))
end

local function exclude_list(str)
  local out = {}
  for part in (str or ""):gmatch("[^,]+") do
    part = vim.trim(part)
    if part ~= "" then out[#out + 1] = part end
  end
  return out
end

---------------------------------------------------------------------------
-- Rendern
---------------------------------------------------------------------------
local function render(keep_sel)
  if not S then return end
  local lines, marks = {}, {}
  for i, it in ipairs(S.items) do
    local loc = ("%s:%d"):format(it.path, it.line)
    local prefix = " " .. loc .. "  "
    lines[i] = prefix .. it.text
    local slash = it.path:match(".*()/")
    if slash then marks[#marks + 1] = { i - 1, 1, 1 + slash, "QuickOpenDir" } end
    marks[#marks + 1] = { i - 1, 1 + (slash or 0), 1 + #it.path, "QuickOpenGrepFile" }
    marks[#marks + 1] = { i - 1, 1 + #it.path, 1 + #loc, "QuickOpenGrepLine" }
    local off = #prefix
    for k = 1, #it.hl, 2 do
      marks[#marks + 1] = { i - 1, off + it.hl[k], off + it.hl[k + 1], "QuickOpenMatch" }
    end
  end
  if #lines == 0 then
    local msg
    if S.error then msg = "  " .. S.error
    elseif #S.query < (cfg().grep_min_chars or 2) then msg = "  Tippen zum Suchen…"
    elseif S.job then msg = "  Suche…"
    else msg = "  Keine Treffer" end
    lines = { msg }
  end
  vim.api.nvim_buf_set_lines(S.rbuf, 0, -1, false, lines)
  vim.api.nvim_buf_clear_namespace(S.rbuf, ns, 0, -1)
  for _, m in ipairs(marks) do
    if m[3] > m[2] then
      pcall(vim.api.nvim_buf_set_extmark, S.rbuf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4], priority = m[4] == "QuickOpenMatch" and 200 or 100 })
    end
  end
  if not keep_sel then S.sel = 1 end
  S.sel = math.max(1, math.min(S.sel, #S.items))
  pcall(vim.api.nvim_win_set_cursor, S.rwin, { math.max(S.sel, 1), 0 })

  local flags = (G.state.regex and " .*" or "") .. (G.state.case == "sensitive" and " Aa" or G.state.case == "ignore" and " aa" or "")
  local status = S.job and " …" or ""
  pcall(vim.api.nvim_win_set_config, S.rwin, {
    title = (" %d%s Treffer in %d Dateien%s%s "):format(#S.items, S.truncated and "+" or "", S.files or 0, flags, status),
    title_pos = "center",
  })
end

local function sort_items()
  table.sort(S.items, function(a, b)
    if a.path ~= b.path then return a.path < b.path end
    return a.line < b.line
  end)
end

---------------------------------------------------------------------------
-- Suche starten / pollen
---------------------------------------------------------------------------
local function stop_job()
  if S and S.job then core().grep_cancel(S.job); S.job = nil end
  if S and S.poll then S.poll:stop(); S.poll:close(); S.poll = nil end
end

local function run_search()
  if not S then return end
  stop_job()
  S.query = text_of(S.qbuf, PROMPT_Q)
  G.state.last_query = S.query
  G.state.exclude = text_of(S.xbuf, PROMPT_X)
  S.items, S.files, S.truncated, S.error = {}, 0, false, nil

  if #S.query < (cfg().grep_min_chars or 2) then return render() end

  local c = cfg()
  local ok, id = pcall(core().grep_start, S.cwd, S.query, {
    regex = G.state.regex,
    case = G.state.case,
    hidden = c.hidden,
    ignore = c.ignore,
    exclude = exclude_list(G.state.exclude),
    limit = c.grep_limit,
  })
  if not ok then
    local msg = tostring(id)
    S.error = msg:match("\nerror: ([^\n]+)") or msg:match("Glob [^\n]+") or msg:gsub("^runtime error: ", ""):gsub("\n.*", "")
    S.error = "Fehler: " .. S.error
    return render()
  end
  S.job = id
  local offset = 0
  S.poll = uv.new_timer()
  S.poll:start(15, 40, vim.schedule_wrap(function()
    if not S or S.job ~= id then return end
    local r = core().grep_poll(id, offset)
    if #r.items > 0 then
      vim.list_extend(S.items, r.items)
      offset = offset + #r.items
      sort_items()
    end
    S.files, S.truncated = r.files, r.truncated
    if r.done then
      core().grep_cancel(id)
      S.job = nil
      if S.poll then S.poll:stop(); S.poll:close(); S.poll = nil end
    end
    render(true)
  end))
  render()
end

local function schedule_search()
  if not S then return end
  S.debounce = S.debounce or uv.new_timer()
  S.debounce:stop()
  S.debounce:start(cfg().grep_debounce or 60, 0, vim.schedule_wrap(run_search))
end

---------------------------------------------------------------------------
-- Aktionen
---------------------------------------------------------------------------
local function close()
  if not S then return end
  stop_job()
  local s = S
  S = nil
  if s.debounce then s.debounce:stop(); s.debounce:close() end
  pcall(vim.api.nvim_clear_autocmds, { group = "QuickOpenGrep" })
  vim.cmd("stopinsert")
  for _, w in ipairs({ s.qwin, s.xwin, s.rwin }) do
    if vim.api.nvim_win_is_valid(w) then vim.api.nvim_win_close(w, true) end
  end
  for _, b in ipairs({ s.qbuf, s.xbuf, s.rbuf }) do
    if vim.api.nvim_buf_is_valid(b) then vim.api.nvim_buf_delete(b, { force = true }) end
  end
  if vim.api.nvim_win_is_valid(s.origin) then vim.api.nvim_set_current_win(s.origin) end
end

local function accept(cmd)
  if not S then return end
  local it = S.items[S.sel]
  local cwd = S.cwd
  close()
  if not it then return end
  vim.cmd(cmd .. " " .. vim.fn.fnameescape(vim.fn.fnamemodify(cwd .. "/" .. it.path, ":~:.")))
  pcall(vim.api.nvim_win_set_cursor, 0, { it.line, it.col })
  vim.cmd("normal! zz")
end

local function move(d)
  if not S or #S.items == 0 then return end
  S.sel = ((S.sel - 1 + d) % #S.items) + 1
  vim.api.nvim_win_set_cursor(S.rwin, { S.sel, 0 })
end

local function set_exclude(str)
  vim.api.nvim_buf_set_lines(S.xbuf, 0, -1, false, { PROMPT_X .. str })
  run_search()
end

-- Ordner (oder Dateityp) des markierten Treffers ausschließen
local function exclude_selected()
  if not S then return end
  local it = S.items[S.sel]
  if not it then return end
  local choices = {}
  local dir = vim.fn.fnamemodify(it.path, ":h")
  while dir ~= "." and dir ~= "" and dir ~= "/" do
    choices[#choices + 1] = dir .. "/"
    dir = vim.fn.fnamemodify(dir, ":h")
  end
  local ext = it.path:match("%.([%w_]+)$")
  if ext then choices[#choices + 1] = "*." .. ext end
  choices[#choices + 1] = it.path
  local current = text_of(S.xbuf, PROMPT_X)
  local function add(entry)
    if not entry or not S then return end
    local list = exclude_list(current)
    list[#list + 1] = entry
    set_exclude(table.concat(list, ", "))
    vim.api.nvim_set_current_win(S.qwin)
    vim.cmd("startinsert!")
  end
  if #choices == 1 then return add(choices[1]) end
  S.selecting = true
  vim.cmd("stopinsert")
  vim.ui.select(choices, { prompt = "Ausschließen:" }, function(choice)
    if S then S.selecting = false end
    vim.schedule(function() add(choice) end)
  end)
end

local function to_quickfix()
  if not S then return end
  local list = {}
  for _, it in ipairs(S.items) do
    list[#list + 1] = { filename = S.cwd .. "/" .. it.path, lnum = it.line, col = it.col + 1, text = it.text }
  end
  local title = "Suche: " .. S.query
  close()
  vim.fn.setqflist({}, " ", { title = title, items = list })
  vim.cmd("copen")
end

local function toggle_regex()
  G.state.regex = not G.state.regex
  run_search()
end

local function toggle_case()
  local order = { smart = "sensitive", sensitive = "ignore", ignore = "smart" }
  G.state.case = order[G.state.case] or "smart"
  run_search()
end

local function switch_field()
  if not S then return end
  local cur = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(cur == S.qwin and S.xwin or S.qwin)
  vim.cmd("startinsert!")
end

---------------------------------------------------------------------------
-- Öffnen
---------------------------------------------------------------------------
function G.open(opts)
  opts = opts or {}
  if S then return close() end
  local n, err = core()
  if not n then
    vim.notify("quickopen: Volltextsuche braucht den Rust-Kern.\n" .. tostring(err), vim.log.levels.ERROR)
    return
  end
  local c = cfg()
  if G.state.exclude == nil then G.state.exclude = table.concat(c.grep_exclude or {}, ", ") end

  local W, H = vim.o.columns, vim.o.lines - vim.o.cmdheight
  local width = math.max(50, math.floor(W * (c.grep_width or 0.8)))
  local height = math.max(12, math.floor(H * (c.grep_height or 0.7)))
  local row = math.floor((H - height) / 2)
  local col = math.floor((W - width) / 2)

  local function prompt_buf(prompt)
    local b = vim.api.nvim_create_buf(false, true)
    vim.bo[b].buftype = "prompt"
    vim.bo[b].bufhidden = "wipe"
    vim.fn.prompt_setprompt(b, prompt)
    return b
  end
  local qbuf, xbuf = prompt_buf(PROMPT_Q), prompt_buf(PROMPT_X)
  local rbuf = vim.api.nvim_create_buf(false, true)
  vim.bo[rbuf].bufhidden = "wipe"

  local origin = vim.api.nvim_get_current_win()
  local base = { relative = "editor", col = col, width = width, style = "minimal", border = c.border }
  local rwin = vim.api.nvim_open_win(rbuf, false, vim.tbl_extend("force", base, {
    row = row + 6, height = height - 6, focusable = false, zindex = 50, title = " Treffer ", title_pos = "center",
  }))
  local xwin = vim.api.nvim_open_win(xbuf, false, vim.tbl_extend("force", base, {
    row = row + 3, height = 1, zindex = 51,
    title = " Ausschließen: Ordner, Globs (Komma)   <Tab> wechseln ", title_pos = "left",
  }))
  local qwin = vim.api.nvim_open_win(qbuf, true, vim.tbl_extend("force", base, {
    row = row, height = 1, zindex = 51,
    title = " In Dateien suchen ", title_pos = "center",
  }))
  pcall(vim.api.nvim_win_set_config, rwin, {
    footer = " <CR> öffnen  <C-o> Ordner ausschließen  <C-r> Regex  <C-s> Groß/klein  <C-q> Quickfix ",
    footer_pos = "center",
  })
  vim.wo[rwin].cursorline = true
  vim.wo[rwin].winhighlight = "Normal:NormalFloat,CursorLine:QuickOpenSelection"
  for _, w in ipairs({ qwin, xwin }) do vim.wo[w].winhighlight = "Normal:NormalFloat" end

  S = {
    qbuf = qbuf, xbuf = xbuf, rbuf = rbuf, qwin = qwin, xwin = xwin, rwin = rwin,
    origin = origin, cwd = uv.cwd(), items = {}, sel = 1, query = "", files = 0,
  }

  -- Startwerte (Prompt-Buffer brauchen den Prompt im Text)
  local q = opts.query or ""
  vim.api.nvim_buf_set_lines(qbuf, 0, -1, false, { PROMPT_Q .. q })
  vim.api.nvim_buf_set_lines(xbuf, 0, -1, false, { PROMPT_X .. (G.state.exclude or "") })

  for _, b in ipairs({ qbuf, xbuf }) do
    local function map(lhs, fn) vim.keymap.set({ "i", "n" }, lhs, fn, { buffer = b, nowait = true }) end
    map("<CR>", function() accept("edit") end)
    map("<C-v>", function() accept("vsplit") end)
    map("<C-x>", function() accept("split") end)
    map("<C-t>", function() accept("tabedit") end)
    map("<Esc>", close)
    map("<C-c>", close)
    map("<Tab>", switch_field)
    map("<S-Tab>", switch_field)
    map("<C-o>", exclude_selected)
    map("<C-r>", toggle_regex)
    map("<C-s>", toggle_case)
    map("<C-q>", to_quickfix)
    for _, k in ipairs({ "<Down>", "<C-n>", "<C-j>" }) do map(k, function() move(1) end) end
    for _, k in ipairs({ "<Up>", "<C-p>", "<C-k>" }) do map(k, function() move(-1) end) end
    map("<C-d>", function() move(10) end)
    map("<C-u>", function() move(-10) end)
    vim.keymap.set("n", "q", close, { buffer = b, nowait = true })
  end

  local group = vim.api.nvim_create_augroup("QuickOpenGrep", { clear = true })
  vim.api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
    group = group, buffer = qbuf, callback = schedule_search,
  })
  vim.api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
    group = group, buffer = xbuf, callback = schedule_search,
  })
  -- schließen, wenn der Fokus woanders hingeht (aber nicht beim Wechsel zwischen den Feldern)
  vim.api.nvim_create_autocmd("WinLeave", {
    group = group,
    callback = function()
      vim.schedule(function()
        if not S or S.selecting then return end
        local w = vim.api.nvim_get_current_win()
        if w ~= S.qwin and w ~= S.xwin then close() end
      end)
    end,
  })

  vim.cmd("startinsert!")
  run_search()
end

return G
