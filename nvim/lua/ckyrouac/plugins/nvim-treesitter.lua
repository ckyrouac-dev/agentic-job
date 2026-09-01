local parsers = {
  "c", "cpp", "go", "lua", "python", "rust",
  "tsx", "javascript", "typescript", "vimdoc", "vim",
  "bash", "markdown", "markdown_inline", "nu",
}

local function select_textobject(query)
  return function()
    require("nvim-treesitter-textobjects.select").select_textobject(query, "textobjects")
  end
end

local function move_textobject(method, query)
  return function()
    require("nvim-treesitter-textobjects.move")[method](query, "textobjects")
  end
end

return {
  {
    -- Highlight, edit, and navigate code
    "nvim-treesitter/nvim-treesitter",
    branch = "main",
    cond = true,
    lazy = false,
    dependencies = {
      {
        "nvim-treesitter/nvim-treesitter-textobjects",
        branch = "main",
      },
      "nushell/tree-sitter-nu",
    },
    build = ":TSUpdate",
    config = function()
      require("nvim-treesitter").setup({})
      require("nvim-treesitter").install(parsers)

      vim.api.nvim_create_autocmd("FileType", {
        pattern = parsers,
        callback = function()
          vim.treesitter.start()
          vim.bo.indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
        end,
      })

      require("nvim-treesitter-textobjects").setup({
        select = { lookahead = true },
        move = { set_jumps = true },
      })

      for _, mapping in ipairs({
        { "aa", "@parameter.outer", "outer parameter" },
        { "ia", "@parameter.inner", "inner parameter" },
        { "af", "@function.outer", "outer function" },
        { "if", "@function.inner", "inner function" },
        { "ac", "@class.outer", "outer class" },
        { "ic", "@class.inner", "inner class" },
      }) do
        vim.keymap.set({ "x", "o" }, mapping[1], select_textobject(mapping[2]), { desc = mapping[3] })
      end

      for _, mapping in ipairs({
        { "]m", "goto_next_start", "@function.outer", "Next function start" },
        { "]]", "goto_next_start", "@class.outer", "Next class start" },
        { "]M", "goto_next_end", "@function.outer", "Next function end" },
        { "][", "goto_next_end", "@class.outer", "Next class end" },
        { "[m", "goto_previous_start", "@function.outer", "Prev function start" },
        { "[[", "goto_previous_start", "@class.outer", "Prev class start" },
        { "[M", "goto_previous_end", "@function.outer", "Prev function end" },
        { "[]", "goto_previous_end", "@class.outer", "Prev class end" },
      }) do
        vim.keymap.set({ "n", "x", "o" }, mapping[1], move_textobject(mapping[2], mapping[3]), { desc = mapping[4] })
      end

      vim.keymap.set("n", "<leader>a", function()
        require("nvim-treesitter-textobjects.swap").swap_next("@parameter.inner")
      end, { desc = "Swap next parameter" })
      vim.keymap.set("n", "<leader>A", function()
        require("nvim-treesitter-textobjects.swap").swap_previous("@parameter.inner")
      end, { desc = "Swap previous parameter" })
    end,
  },
}
