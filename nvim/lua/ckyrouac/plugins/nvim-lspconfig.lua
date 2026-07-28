return {
  {
    -- LSP Configuration & Plugins
    "neovim/nvim-lspconfig",
    cond = true,
    event = { "BufReadPre", "BufNewFile" },
    dependencies = {
      -- Automatically install LSPs to stdpath for neovim
      "williamboman/mason.nvim",
      "williamboman/mason-lspconfig.nvim",
      "saghen/blink.cmp",

      -- Useful status updates for LSP
      { "j-hui/fidget.nvim", opts = {} },

      -- Additional lua configuration, makes nvim stuff amazing!
      "folke/neodev.nvim",
    },
    config = function()
      vim.lsp.inlay_hint.enable(false)

      -- neovim lua configuration
      require("neodev").setup({
        library = { plugins = { "nvim-dap-ui" }, types = true },
      })

      -- Per-server settings (merged on top of nvim-lspconfig's bundled lsp/*.lua defaults)
      local server_settings = {
        gopls = {
          settings = {
            gopls = { semanticTokens = true },
          },
        },
        lua_ls = {
          settings = {
            Lua = {
              workspace = { checkThirdParty = false },
              telemetry = { enable = false },
              diagnostics = {
                disable = { "missing-fields" },
                globals = { "vim" },
              },
            },
          },
        },
        clangd = {
          cmd = { "clangd", "--offset-encoding=utf-16" },
        },
        yamlls = {
          settings = {
            yaml = {
              schemas = {
                ["https://json.schemastore.org/github-workflow.json"] = "/.github/workflows/*",
              },
            },
          },
        },
      }

      -- Inject blink.cmp capabilities into every server config
      local capabilities = require("blink.cmp").get_lsp_capabilities()
      for server, cfg in pairs(server_settings) do
        cfg.capabilities = capabilities
        vim.lsp.config(server, cfg)
      end

      -- Servers with no extra settings still need capabilities
      local plain_servers = { "pyright", "nushell" }
      for _, server in ipairs(plain_servers) do
        vim.lsp.config(server, { capabilities = capabilities })
      end

      -- Enable all servers (mason-lspconfig also auto-enables installed ones)
      local all_servers = vim.list_extend(vim.tbl_keys(server_settings), plain_servers)
      vim.lsp.enable(all_servers)

      -- Ensure the servers above are installed via Mason
      require("mason-lspconfig").setup({
        ensure_installed = { "lua_ls", "gopls", "pyright", "yamlls", "clangd" },
      })

      -- rustaceanvim handles rust_analyzer; configure it before the plugin loads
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

      -- LSP keymaps via LspAttach autocmd
      vim.api.nvim_create_autocmd("LspAttach", {
        group = vim.api.nvim_create_augroup("UserLspConfig", {}),
        callback = function(ev)
          local bufnr = ev.buf
          local client = vim.lsp.get_client_by_id(ev.data.client_id)

          local nmap = function(keys, func, desc)
            vim.keymap.set("n", keys, func, { buffer = bufnr, desc = desc, silent = true, noremap = true })
          end

          nmap("<leader>cr", vim.lsp.buf.rename, "Rename")
          nmap("<leader>ca", require("actions-preview").code_actions, "Action")

          nmap("gr", require("telescope.builtin").lsp_references, "Goto References")
          nmap(
            "<C-MiddleMouse>",
            "<LeftMouse><LeftRelease><cmd>:lua require('telescope.builtin').lsp_references()<CR>",
            "Goto References"
          )

          nmap("gd", vim.lsp.buf.definition, "Goto definition")
          nmap("gD", vim.lsp.buf.declaration, "Goto Declaration")
          nmap("gt", vim.lsp.buf.type_definition, "Goto Type definition")

          nmap(
            "<C-LeftMouse>",
            "<LeftMouse><LeftRelease><cmd>:lua require('telescope.builtin').lsp_definitions()<CR>",
            "Goto Definition"
          )

          nmap("gI", require("telescope.builtin").lsp_implementations, "Goto Implementation")
          nmap(
            "<C-RightMouse>",
            "<LeftMouse><LeftRelease><cmd>:lua require('telescope.builtin').lsp_implementations()<CR>",
            "Goto References"
          )

          nmap("<leader>D", require("telescope.builtin").lsp_type_definitions, "Type Definition")
          nmap("K", vim.lsp.buf.hover, "Hover Documentation")
          nmap("<leader>wa", vim.lsp.buf.add_workspace_folder, "Workspace Add Folder")
          nmap("<leader>wr", vim.lsp.buf.remove_workspace_folder, "Workspace Remove Folder")

          -- gopls semantic tokens fix
          if client and client.name == "gopls" and not client.server_capabilities.semanticTokensProvider then
            local semantic = client.config.capabilities.textDocument.semanticTokens
            client.server_capabilities.semanticTokensProvider = {
              full = true,
              legend = { tokenModifiers = semantic.tokenModifiers, tokenTypes = semantic.tokenTypes },
              range = true,
            }
          end
        end,
      })

      -- Diagnostics config
      vim.diagnostic.config({
        signs = true,
        update_in_insert = false,
        severity_sort = true,
        underline = {
          severity = { max = vim.diagnostic.severity.INFO },
        },
        virtual_text = false,
      })

      -- Document highlight on cursor hold
      vim.api.nvim_create_autocmd({ "CursorHold", "CursorHoldI" }, {
        pattern = { "*" },
        callback = function()
          if vim.bo.filetype == "nu" then return end
          for _, client in pairs(vim.lsp.get_clients({ bufnr = 0 })) do
            if client.server_capabilities.documentHighlightProvider then
              vim.lsp.buf.document_highlight()
              return
            end
          end
        end,
      })

      vim.api.nvim_create_autocmd({ "CursorMoved" }, {
        pattern = { "*" },
        callback = function()
          vim.lsp.buf.clear_references()
        end,
      })
    end,
  },
}
