-- Item-Typen. Jeder Typ hat ein Icon, eine Highlight-Gruppe und optional run().
-- Eigene Typen: require("sidemenu").register_type("name", { icon = "", hl = "...", run = function(item, ctx) end })
local T = {}

T.registry = {}

function T.register(name, def)
  T.registry[name] = vim.tbl_extend("force", T.registry[name] or {}, def)
end

-- Welcher Typ ist ein Item? Explizit über `type`, sonst anhand der Felder.
function T.detect(item)
  if item.type then return item.type end
  if item.children then return "group" end
  if item.url then return "url" end
  if item.file then return "file" end
  if item.cmd then return "cmd" end
  if item.shell then return "shell" end
  if item.action then return "fn" end
  return "text"
end

function T.get(name) return T.registry[name] or T.registry.text end

local function open_url(url)
  if vim.ui.open then return vim.ui.open(url) end
  local opener = vim.fn.has("mac") == 1 and "open" or (vim.fn.has("win32") == 1 and "explorer" or "xdg-open")
  vim.fn.jobstart({ opener, url }, { detach = true })
end

-- eingebaute Typen ---------------------------------------------------------
T.register("text", { icon = " ", hl = "SideMenuText" })
T.register("header", { hl = "SideMenuHeader", selectable = false })
T.register("separator", { hl = "SideMenuSeparator", selectable = false })
T.register("group", { hl = "SideMenuGroup" })

T.register("url", {
  icon = "󰌹",
  hl = "SideMenuLink",
  run = function(item) open_url(item.url) end,
})

T.register("file", {
  icon = "",
  hl = "SideMenuFile",
  run = function(item, ctx)
    ctx.focus_origin()
    vim.cmd("edit " .. vim.fn.fnameescape(vim.fn.expand(item.file)))
  end,
})

T.register("cmd", {
  icon = "",
  hl = "SideMenuCmd",
  run = function(item, ctx)
    ctx.focus_origin()
    vim.cmd(item.cmd)
  end,
})

T.register("shell", {
  icon = "",
  hl = "SideMenuCmd",
  run = function(item, ctx)
    ctx.focus_origin()
    vim.cmd("botright 15split | terminal " .. item.shell)
  end,
})

T.register("fn", {
  icon = "•",
  hl = "SideMenuFn",
  run = function(item, ctx) item.action(item, ctx) end,
})

return T
