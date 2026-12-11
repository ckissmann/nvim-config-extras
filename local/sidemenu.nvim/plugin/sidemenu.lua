if vim.g.loaded_sidemenu then return end
vim.g.loaded_sidemenu = true

local function menu_names()
  return vim.tbl_keys(require("sidemenu").menus)
end

vim.api.nvim_create_user_command("SideMenu", function(a)
  require("sidemenu").toggle(a.args ~= "" and a.args or nil)
end, { nargs = "?", complete = menu_names, desc = "Seitenmenü umschalten" })

vim.api.nvim_create_user_command("SideMenuOpen", function(a)
  require("sidemenu").open(a.args ~= "" and a.args or nil)
end, { nargs = "?", complete = menu_names, desc = "Seitenmenü öffnen" })

vim.api.nvim_create_user_command("SideMenuClose", function()
  require("sidemenu").close()
end, { desc = "Seitenmenü schließen" })
