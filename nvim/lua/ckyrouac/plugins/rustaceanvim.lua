return {
  {
    "mrcjkb/rustaceanvim",
    cond = true,
    lazy = false,
    version = "^7",
    ft = { "rust" },
    init = function()
      local capabilities = vim.lsp.protocol.make_client_capabilities()
      local ok, blink = pcall(require, "blink.cmp")
      if ok and blink.get_lsp_capabilities then
        capabilities = blink.get_lsp_capabilities(capabilities)
      end

      vim.g.rustaceanvim = {
        server = {
          capabilities = capabilities,
          status_notify_level = "warn",
          settings = {
            ["rust-analyzer"] = {
              check = { workspace = false },
            },
          },
        },
        tools = {
          float_win_config = { border = "rounded" },
        },
      }
    end,
  },
}
