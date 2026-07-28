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
      ---@diagnostic disable-next-line: missing-fields
      require("nvim-treesitter.configs").setup({
        ensure_installed = {
          "c", "cpp", "go", "lua", "python", "rust",
          "tsx", "javascript", "typescript", "vimdoc", "vim",
          "bash", "markdown", "markdown_inline", "nu",
        },
        highlight = { enable = true },
        indent = { enable = true },
        textobjects = {
          select = {
            enable = true,
            lookahead = true,
            keymaps = {
              ["aa"] = { query = "@parameter.outer", desc = "outer parameter" },
              ["ia"] = { query = "@parameter.inner", desc = "inner parameter" },
              ["af"] = { query = "@function.outer",  desc = "outer function" },
              ["if"] = { query = "@function.inner",  desc = "inner function" },
              ["ac"] = { query = "@class.outer",     desc = "outer class" },
              ["ic"] = { query = "@class.inner",     desc = "inner class" },
            },
          },
          move = {
            enable = true,
            set_jumps = true,
            goto_next_start = {
              ["]m"] = { query = "@function.outer", desc = "Next function start" },
              ["]]"] = { query = "@class.outer",    desc = "Next class start" },
            },
            goto_next_end = {
              ["]M"] = { query = "@function.outer", desc = "Next function end" },
              ["]["] = { query = "@class.outer",    desc = "Next class end" },
            },
            goto_previous_start = {
              ["[m"] = { query = "@function.outer", desc = "Prev function start" },
              ["[["] = { query = "@class.outer",    desc = "Prev class start" },
            },
            goto_previous_end = {
              ["[M"] = { query = "@function.outer", desc = "Prev function end" },
              ["[]"] = { query = "@class.outer",    desc = "Prev class end" },
            },
          },
          swap = {
            enable = true,
            swap_next = {
              ["<leader>a"] = "@parameter.inner",
            },
            swap_previous = {
              ["<leader>A"] = "@parameter.inner",
            },
          },
        },
      })
    end,
  },
}
