-- ~/.config/nvim/lua/config/sidemenu.lua
local sm = require("sidemenu")

sm.setup {
  side = "right",
  width = 36,
  keymap = "<leader>m",
  title = "Menü",
  items = {
    {
      text = "Notizen",
      icon = "󰍨",
      key = "n",
      desc = "pro Projekt",
      action = function(_, ctx)
        ctx.open("notes")
      end,
    },
    { type = "header", text = "Projekt" },
    { text = "Neovim-Config", file = vim.fn.stdpath("config") .. "/init.lua", key = "c", desc = "config" },
    { text = "Plugin-Liste", file = vim.fn.stdpath("config") .. "/lua/plugin_specs.lua", key = "p" },
    { text = "Neovim Doku", url = "https://neovim.io/doc/" },
    { type = "separator" },

    {
      id = "git",
      text = "Git",
      children = {
        { text = "Neogit", cmd = "Neogit", key = "g" },
        { text = "Diffview", cmd = "DiffviewOpen" },
        {
          text = "Branch anzeigen",
          action = function()
            vim.notify(vim.fn.system("git branch --show-current"))
          end,
        },
      },
    },

    {
      id = "plugins",
      text = "Plugins",
      expanded = false,
      children = {
        { text = "Lazy", cmd = "Lazy" },
        { text = "Lazy Update", cmd = "Lazy update" },
      },
    },
  },
}

-- Notizen zu Codezeilen (pro Projekt, mit Gruppen)
require("sidemenu.notes").setup {
  storage = "data", -- "project" = <projekt>/.nvim/notes.json (teilbar per Git)
}
