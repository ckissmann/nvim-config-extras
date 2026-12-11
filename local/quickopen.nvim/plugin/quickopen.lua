if vim.g.loaded_quickopen then return end
vim.g.loaded_quickopen = true

vim.api.nvim_create_user_command("QuickOpen", function() require("quickopen").open() end,
  { desc = "VS Code style Quick Open" })
vim.api.nvim_create_user_command("QuickOpenClearCache", function() require("quickopen").clear_cache() end,
  { desc = "Quick Open: Dateiliste neu laden" })
vim.api.nvim_create_user_command("QuickOpenStatus", function() require("quickopen").status() end,
  { desc = "Quick Open: Rust-Kern prüfen" })
vim.api.nvim_create_user_command("QuickGrep", function(a)
  require("quickopen").grep({ query = a.args ~= "" and a.args or nil })
end, { nargs = "?", desc = "Quick Open: in allen Dateien suchen" })
