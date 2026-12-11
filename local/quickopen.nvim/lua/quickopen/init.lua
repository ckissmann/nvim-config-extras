-- quickopen.nvim — VS Code style "Quick Open" (Cmd+P) for Neovim
local M = {}

M.config = {
  -- Keys that open the picker (normal mode). <D-…> = Cmd, works in Neovide,
  -- kitty, WezTerm, Ghostty etc. if the terminal forwards it.
  keymaps = { "<D-p>", "<C-p>" },
  width = 0.6, -- fraction of the editor
  height = 0.6,
  border = "rounded",
  max_results = 300,
  hidden = true, -- include dotfiles
  ignore = { ".git", "node_modules", "target", "dist", "build", ".cache", ".venv", "__pycache__" },
  icons = true, -- uses nvim-web-devicons or mini.icons if installed
  recent_first = true, -- empty query shows recently opened files first
}

local ns = vim.api.nvim_create_namespace("quickopen")
local uv = vim.uv or vim.loop
local cache = {} -- cwd -> file list
local S -- state of the open picker
local PROMPT = "  "

---------------------------------------------------------------------------
-- file listing
---------------------------------------------------------------------------
local function list_cmd()
  local c = M.config
  local fd = vim.fn.executable("fd") == 1 and "fd" or (vim.fn.executable("fdfind") == 1 and "fdfind")
  if fd then
    local cmd = { fd, "--type", "f", "--color", "never", "--strip-cwd-prefix" }
    if c.hidden then table.insert(cmd, "--hidden") end
    for _, i in ipairs(c.ignore) do vim.list_extend(cmd, { "--exclude", i }) end
    return cmd
  end
  if vim.fn.executable("rg") == 1 then
    local cmd = { "rg", "--files", "--color", "never" }
    if c.hidden then table.insert(cmd, "--hidden") end
    for _, i in ipairs(c.ignore) do vim.list_extend(cmd, { "-g", "!" .. i }) end
    return cmd
  end
  if vim.fn.executable("git") == 1 and vim.fn.isdirectory(".git") == 1 then
    return { "git", "ls-files", "--cached", "--others", "--exclude-standard" }
  end
end

local function scan_lua(cwd)
  local ignored = {}
  for _, i in ipairs(M.config.ignore) do ignored[i] = true end
  local out = {}
  local ok = pcall(function()
    for name, type in vim.fs.dir(cwd, {
      depth = 25,
      skip = function(dir)
        local base = vim.fs.basename(dir)
        return not ignored[base] and (M.config.hidden or base:sub(1, 1) ~= ".")
      end,
    }) do
      if type == "file" then out[#out + 1] = name end
      if #out > 200000 then break end
    end
  end)
  return ok and out or {}
end

local function load_files(cwd, done)
  local cmd = list_cmd()
  if not cmd then return done(scan_lua(cwd)) end
  local lines = {}
  local job = vim.fn.jobstart(cmd, {
    cwd = cwd,
    stdout_buffered = true,
    on_stdout = function(_, data) lines = data or {} end,
    on_exit = function()
      if lines[#lines] == "" then lines[#lines] = nil end
      for i, l in ipairs(lines) do lines[i] = l:gsub("^%./", ""):gsub("\r$", "") end
      vim.schedule(function() done(lines) end)
    end,
  })
  if job <= 0 then done(scan_lua(cwd)) end
end

---------------------------------------------------------------------------
-- helpers
---------------------------------------------------------------------------
local devicons
local function icon_for(path)
  if not M.config.icons then return nil end
  if devicons == nil then
    local ok, mi = pcall(require, "mini.icons")
    if ok and _G.MiniIcons then
      devicons = function(p) return mi.get("file", p) end
    else
      local ok2, di = pcall(require, "nvim-web-devicons")
      devicons = ok2 and function(p)
        local name = vim.fs.basename(p)
        return di.get_icon(name, name:match("%.([^.]+)$"), { default = true })
      end or false
    end
  end
  if devicons then return devicons(path) end
end

local function recent_files(cwd)
  local res, seen = {}, {}
  local prefix = cwd:gsub("/$", "") .. "/"
  for _, f in ipairs(vim.v.oldfiles) do
    if f:sub(1, #prefix) == prefix then
      local rel = f:sub(#prefix + 1)
      if not seen[rel] and uv.fs_stat(f) then
        seen[rel] = true
        res[#res + 1] = rel
      end
    end
  end
  return res, seen
end

local function query() return (vim.api.nvim_buf_get_lines(S.ibuf, 0, 1, false)[1] or ""):sub(#PROMPT + 1) end

---------------------------------------------------------------------------
-- rendering
---------------------------------------------------------------------------
local function render()
  local items, pos = S.items, S.positions
  local lines, pfx = {}, {}
  for i, f in ipairs(items) do
    local icon, hl = icon_for(f)
    pfx[i] = { icon and (icon .. " ") or "", hl }
    lines[i] = " " .. pfx[i][1] .. f
  end
  if #lines == 0 then lines = { S.loading and "  Lade Dateien…" or "  Keine Treffer" } end
  vim.api.nvim_buf_set_lines(S.rbuf, 0, -1, false, lines)
  vim.api.nvim_buf_clear_namespace(S.rbuf, ns, 0, -1)

  for i, f in ipairs(items) do
    local row = i - 1
    local ic, ihl = pfx[i][1], pfx[i][2]
    if ic ~= "" and ihl then
      vim.api.nvim_buf_set_extmark(S.rbuf, ns, row, 1, { end_col = 1 + #ic, hl_group = ihl })
    end
    local off = 1 + #ic
    local slash = f:match(".*()/")
    if slash then
      vim.api.nvim_buf_set_extmark(S.rbuf, ns, row, off, { end_col = off + slash, hl_group = "QuickOpenDir" })
    end
    for _, p in ipairs(pos[i] or {}) do
      local b = vim.fn.byteidx(f, p)
      local e = vim.fn.byteidx(f, p + 1)
      if b >= 0 and e > b then
        vim.api.nvim_buf_set_extmark(S.rbuf, ns, row, off + b,
          { end_col = off + e, hl_group = "QuickOpenMatch", priority = 200 })
      end
    end
  end

  S.sel = math.max(1, math.min(S.sel, #items))
  vim.api.nvim_win_set_cursor(S.rwin, { math.max(S.sel, 1), 0 })
  pcall(vim.api.nvim_win_set_config, S.rwin, {
    title = (" %d / %d "):format(#items, #(S.files or {})),
    title_pos = "center",
  })
end

local function refilter()
  if not S then return end
  local q = query():gsub("%s+", "") -- VS Code ignores spaces in the query
  local files = S.files or {}
  local max = M.config.max_results
  if q == "" then
    local items = {}
    local recent, seen = {}, {}
    if M.config.recent_first then recent, seen = recent_files(S.cwd) end
    for _, f in ipairs(recent) do
      if #items >= max then break end
      items[#items + 1] = f
    end
    for _, f in ipairs(files) do
      if #items >= max then break end
      if not seen[f] then items[#items + 1] = f end
    end
    S.items, S.positions = items, {}
  else
    local ok, res = pcall(vim.fn.matchfuzzypos, files, q, { limit = max })
    if ok then
      S.items, S.positions = res[1], res[2]
    else
      S.items, S.positions = {}, {}
    end
  end
  S.sel = 1
  render()
end

---------------------------------------------------------------------------
-- actions
---------------------------------------------------------------------------
local function close()
  if not S then return end
  local s = S
  S = nil
  vim.cmd("stopinsert")
  for _, w in ipairs({ s.iwin, s.rwin }) do
    if vim.api.nvim_win_is_valid(w) then vim.api.nvim_win_close(w, true) end
  end
  for _, b in ipairs({ s.ibuf, s.rbuf }) do
    if vim.api.nvim_buf_is_valid(b) then vim.api.nvim_buf_delete(b, { force = true }) end
  end
  if vim.api.nvim_win_is_valid(s.origin) then vim.api.nvim_set_current_win(s.origin) end
end

local function accept(cmd)
  if not S then return end
  local file = S.items[S.sel]
  local cwd = S.cwd
  close()
  if not file then return end
  local path = file:sub(1, 1) == "/" and file or (cwd .. "/" .. file)
  vim.cmd(cmd .. " " .. vim.fn.fnameescape(vim.fn.fnamemodify(path, ":~:.")))
end

local function move(d)
  if not S or #S.items == 0 then return end
  S.sel = ((S.sel - 1 + d) % #S.items) + 1
  vim.api.nvim_win_set_cursor(S.rwin, { S.sel, 0 })
end

---------------------------------------------------------------------------
-- open
---------------------------------------------------------------------------
function M.open()
  if S then return close() end
  local c = M.config
  local cwd = uv.cwd()
  local W, H = vim.o.columns, vim.o.lines - vim.o.cmdheight
  local width = math.max(40, math.floor(W * c.width))
  local height = math.max(8, math.floor(H * c.height))
  local row = math.floor((H - height) / 2)
  local col = math.floor((W - width) / 2)

  local ibuf = vim.api.nvim_create_buf(false, true)
  local rbuf = vim.api.nvim_create_buf(false, true)
  vim.bo[ibuf].buftype = "prompt"
  vim.bo[ibuf].bufhidden = "wipe"
  vim.bo[rbuf].bufhidden = "wipe"
  vim.fn.prompt_setprompt(ibuf, PROMPT)

  local origin = vim.api.nvim_get_current_win()
  local rwin = vim.api.nvim_open_win(rbuf, false, {
    relative = "editor", row = row + 3, col = col, width = width, height = height - 3,
    style = "minimal", border = c.border, title = " Dateien ", title_pos = "center",
    focusable = false, zindex = 50,
  })
  local iwin = vim.api.nvim_open_win(ibuf, true, {
    relative = "editor", row = row, col = col, width = width, height = 1,
    style = "minimal", border = c.border, title = " Quick Open ", title_pos = "center", zindex = 51,
  })
  vim.wo[rwin].cursorline = true
  vim.wo[rwin].winhighlight = "Normal:NormalFloat,CursorLine:QuickOpenSelection"
  vim.wo[iwin].winhighlight = "Normal:NormalFloat"

  S = {
    ibuf = ibuf, rbuf = rbuf, iwin = iwin, rwin = rwin, origin = origin, cwd = cwd,
    files = cache[cwd], items = {}, positions = {}, sel = 1, loading = cache[cwd] == nil,
  }

  -- keymaps inside the picker
  local function map(lhs, fn) vim.keymap.set({ "i", "n" }, lhs, fn, { buffer = ibuf, nowait = true }) end
  map("<CR>", function() accept("edit") end)
  map("<C-v>", function() accept("vsplit") end)
  map("<C-x>", function() accept("split") end)
  map("<C-t>", function() accept("tabedit") end)
  map("<Esc>", close)
  map("<C-c>", close)
  for _, k in ipairs({ "<Down>", "<C-n>", "<C-j>", "<Tab>" }) do map(k, function() move(1) end) end
  for _, k in ipairs({ "<Up>", "<C-p>", "<C-k>", "<S-Tab>" }) do map(k, function() move(-1) end) end
  vim.keymap.set("n", "q", close, { buffer = ibuf, nowait = true })

  local group = vim.api.nvim_create_augroup("QuickOpenPicker", { clear = true })
  vim.api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, { group = group, buffer = ibuf, callback = refilter })
  vim.api.nvim_create_autocmd("BufLeave", {
    group = group, buffer = ibuf, once = true,
    callback = function() vim.schedule(close) end,
  })

  vim.cmd("startinsert!")
  refilter()

  -- (re)load file list in the background; cached list is shown instantly
  load_files(cwd, function(files)
    cache[cwd] = files
    if S and S.cwd == cwd then
      S.files, S.loading = files, false
      refilter()
    end
  end)
end

function M.clear_cache() cache = {} end

---------------------------------------------------------------------------
-- setup
---------------------------------------------------------------------------
local function set_hl()
  local function def(name, link) vim.api.nvim_set_hl(0, name, { link = link, default = true }) end
  def("QuickOpenMatch", "Special")
  def("QuickOpenDir", "Comment")
  def("QuickOpenSelection", "PmenuSel")
  def("QuickOpenPrompt", "Title")
end

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
  if opts and opts.keymaps then M.config.keymaps = opts.keymaps end -- replace, don't merge lists
  set_hl()
  vim.api.nvim_create_autocmd("ColorScheme", { callback = set_hl })
  for _, k in ipairs(M.config.keymaps or {}) do
    vim.keymap.set("n", k, M.open, { desc = "Quick Open (Dateien suchen)" })
  end
end

return M
