return {
  {
    -- Highlight, edit, and navigate code
    "nvim-treesitter/nvim-treesitter",
    cond = true,
    lazy = false,
    dependencies = {
      "nvim-treesitter/nvim-treesitter-textobjects",
      "nushell/tree-sitter-nu",
    },
    build = ":TSUpdate",
    config = function()
      -- nvim-treesitter was rewritten for Neovim 0.12+.
      -- The old require("nvim-treesitter.configs").setup() no longer exists.
      -- Parsers are installed via :TSInstall or TSUpdate; highlighting is
      -- enabled per-filetype via vim.treesitter.start() (built into Neovim).
      -- Enable treesitter highlighting for common filetypes
      local langs = {
        "c", "cpp", "go", "lua", "python", "rust",
        "tsx", "javascript", "typescript", "vimdoc", "vim",
        "bash", "markdown", "markdown_inline", "nu",
      }

      require("nvim-treesitter").setup({
        ensure_installed = langs,
      })

      vim.api.nvim_create_autocmd("FileType", {
        pattern = langs,
        callback = function()
          pcall(vim.treesitter.start)
        end,
      })

      -- Textobjects: select
      local select = require("nvim-treesitter.textobjects.select")
      local keymaps_select = {
        ["aa"] = { query = "@parameter.outer", desc = "outer parameter" },
        ["ia"] = { query = "@parameter.inner", desc = "inner parameter" },
        ["af"] = { query = "@function.outer",  desc = "outer function" },
        ["if"] = { query = "@function.inner",  desc = "inner function" },
        ["ac"] = { query = "@class.outer",     desc = "outer class" },
        ["ic"] = { query = "@class.inner",     desc = "inner class" },
      }
      for key, opts in pairs(keymaps_select) do
        vim.keymap.set({ "x", "o" }, key, function()
          select.select_textobject(opts.query, "textobjects")
        end, { desc = "TS select " .. opts.desc })
      end

      -- Textobjects: move
      local move = require("nvim-treesitter.textobjects.move")
      vim.keymap.set({ "n", "x", "o" }, "]m", function() move.goto_next_start("@function.outer", "textobjects") end, { desc = "Next function start" })
      vim.keymap.set({ "n", "x", "o" }, "]]", function() move.goto_next_start("@class.outer",    "textobjects") end, { desc = "Next class start" })
      vim.keymap.set({ "n", "x", "o" }, "]M", function() move.goto_next_end("@function.outer",   "textobjects") end, { desc = "Next function end" })
      vim.keymap.set({ "n", "x", "o" }, "][", function() move.goto_next_end("@class.outer",      "textobjects") end, { desc = "Next class end" })
      vim.keymap.set({ "n", "x", "o" }, "[m", function() move.goto_previous_start("@function.outer", "textobjects") end, { desc = "Prev function start" })
      vim.keymap.set({ "n", "x", "o" }, "[[", function() move.goto_previous_start("@class.outer",    "textobjects") end, { desc = "Prev class start" })
      vim.keymap.set({ "n", "x", "o" }, "[M", function() move.goto_previous_end("@function.outer",   "textobjects") end, { desc = "Prev function end" })
      vim.keymap.set({ "n", "x", "o" }, "[]", function() move.goto_previous_end("@class.outer",      "textobjects") end, { desc = "Prev class end" })

      -- Textobjects: swap
      local swap = require("nvim-treesitter.textobjects.swap")
      vim.keymap.set("n", "<leader>a", function() swap.swap_next("@parameter.inner") end, { desc = "Swap next parameter" })
      vim.keymap.set("n", "<leader>A", function() swap.swap_previous("@parameter.inner") end, { desc = "Swap prev parameter" })
    end,
  },
}
