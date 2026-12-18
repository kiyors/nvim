return {
  "neovim/nvim-lspconfig",
  event = { "BufReadPost", "BufNewFile" },
  dependencies = {
    { "folke/neoconf.nvim", cmd = "Neoconf", config = false },
    "mason-org/mason.nvim",
    "mason-org/mason-lspconfig.nvim",
  },
  config = function()
    -- Initialize neoconf before lspconfig to support project-local .neoconf.json / .vscode/settings.json
    local has_neoconf, neoconf = pcall(require, "neoconf")
    if has_neoconf then
      neoconf.setup()
    end

    -- Set LSP log level to WARN to prevent huge 100MB+ logs and disk I/O bottlenecks
    vim.lsp.log.set_level(vim.log.levels.WARN)

    -- Diagnostic Configuration
    vim.diagnostic.config({
      -- Show diagnostic signs in the sign column
      signs = {
        text = {
          [vim.diagnostic.severity.ERROR] = " ",
          [vim.diagnostic.severity.WARN] = " ",
          [vim.diagnostic.severity.INFO] = " ",
          [vim.diagnostic.severity.HINT] = " ",
        },
        numhl = {
          [vim.diagnostic.severity.ERROR] = "ErrorMsg",
          [vim.diagnostic.severity.WARN] = "WarningMsg",
        },
        linehl = {
          [vim.diagnostic.severity.ERROR] = "Error",
          [vim.diagnostic.severity.WARN] = "Warn",
          [vim.diagnostic.severity.INFO] = "Info",
          [vim.diagnostic.severity.HINT] = "Hint",
        },
      },

      -- Update diagnostics while typing
      update_in_insert = false,

      -- Underline diagnostics
      underline = true,

      -- Sort diagnostics by severity
      severity_sort = true,

      -- Floating window configuration
      float = {
        border = "rounded",
        source = true,
        header = "",
        prefix = "",
      },
    })

    -- Enable LSP Servers (Native Neovim 0.11+ API)
    -- Note: rust_analyzer is EXCLUDED because it's handled by rustaceanvim.
    vim.lsp.enable({
      "ts_ls",
      "html",
      "cssls",
      -- oxfmt/oxlint/eslint are managed per-project by conform.lua and nvim-lint.lua
      "tailwindcss",
      "emmet_language_server",
      "lua_ls",
      "astro",
      "pyright",
      "gopls",
      "zls",
      "ruff",
      "nixd",
      "intelephense",
      "volar", -- Correct name for Vue/Vite
      "jsonls",
      "yamlls",
      "dockerls",
      "docker_compose_language_service",
      "terraformls",
      -- "opentofu_ls", -- Enable instead of terraformls for OpenTofu-only projects
      "elmls",
      "harper_ls",
      "markdown_oxide",
      "laravel_ls",
      "kotlin_language_server",
    })

    -- LSP Attach Configuration
    vim.api.nvim_create_autocmd("LspAttach", {
      group = vim.api.nvim_create_augroup("UserLspConfig", { clear = true }),
      callback = function(event)
        -- Workaround for LSP servers (e.g. markdown-oxide via lsp-types) sending null for file operation filter scheme,
        -- which Neovim decodes as vim.NIL (userdata) and crashes mini.files concatenation
        local client = vim.lsp.get_client_by_id(event.data.client_id)
        if client and client.server_capabilities and client.server_capabilities.workspace then
          local file_ops = client.server_capabilities.workspace.fileOperations
          if type(file_ops) == "table" then
            for _, op in pairs(file_ops) do
              if type(op) == "table" and type(op.filters) == "table" then
                for _, filter in ipairs(op.filters) do
                  if
                    filter.scheme == vim.NIL
                    or (filter.scheme ~= nil and type(filter.scheme) ~= "string")
                  then
                    filter.scheme = nil
                  end
                end
              end
            end
          end
        end

        local map = function(keys, func, desc)
          vim.keymap.set("n", keys, func, { buffer = event.buf, desc = "LSP: " .. desc })
        end

        map("gl", vim.diagnostic.open_float, "Open Diagnostic Float")
        map("<leader>d", vim.diagnostic.open_float, "Open Diagnostic Float")
        map("K", vim.lsp.buf.hover, "Hover Documentation")
        map("gs", vim.lsp.buf.signature_help, "Signature Documentation")
        map("gD", vim.lsp.buf.declaration, "Goto Declaration")
        map("gi", vim.lsp.buf.implementation, "Goto Implementation")
        map("[d", function()
          vim.diagnostic.jump({ count = -1 })
        end, "Prev Diagnostic")
        map("]d", function()
          vim.diagnostic.jump({ count = 1 })
        end, "Next Diagnostic")

        map(
          "<leader>v",
          "<cmd>vsplit | lua vim.lsp.buf.definition()<cr>",
          "Goto Definition in Vertical Split"
        )

        local wk = require("which-key")
        wk.add({
          buffer = event.buf,
          { "<leader>la", vim.lsp.buf.code_action, desc = "Code Action", mode = { "n", "v" } },
          {
            "<leader>ls",
            vim.lsp.buf.signature_help,
            desc = "Display Signature Information",
          },
          {
            "<leader>lr",
            vim.lsp.buf.rename,
            desc = "Rename all references",
          },
          { "<leader>lf", vim.lsp.buf.format, desc = "Format" },
          {
            "<leader>Wa",
            vim.lsp.buf.add_workspace_folder,
            desc = "Workspace Add Folder",
          },
          {
            "<leader>Wr",
            vim.lsp.buf.remove_workspace_folder,
            desc = "Workspace Remove Folder",
          },
          {
            "<leader>Wl",
            function()
              print(vim.inspect(vim.lsp.buf.list_workspace_folders()))
            end,
            desc = "Workspace List Folders",
          },
        })

        -- Disable semantic tokens for tsgo to prevent it from overriding treesitter highlighting
        if client and client.name == "tsgo" then
          client.server_capabilities.semanticTokensProvider = nil
        end

        if
          client
          and client:supports_method(
            vim.lsp.protocol.Methods.textDocument_documentHighlight,
            event.buf
          )
        then
          local highlight_augroup = vim.api.nvim_create_augroup("lsp-highlight", { clear = false })
          vim.api.nvim_create_autocmd({ "CursorHold", "CursorHoldI" }, {
            buffer = event.buf,
            group = highlight_augroup,
            callback = vim.lsp.buf.document_highlight,
          })

          vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
            buffer = event.buf,
            group = highlight_augroup,
            callback = vim.lsp.buf.clear_references,
          })

          vim.api.nvim_create_autocmd("LspDetach", {
            group = vim.api.nvim_create_augroup("lsp-detach-" .. event.buf, { clear = true }),
            buffer = event.buf,
            callback = function(event2)
              vim.lsp.buf.clear_references(event2.buf)
              vim.api.nvim_clear_autocmds({ group = "lsp-highlight", buffer = event2.buf })
            end,
          })
        end

        if
          client
          and client:supports_method(vim.lsp.protocol.Methods.textDocument_inlayHint, event.buf)
        then
          -- Enable inlay hints initially
          vim.lsp.inlay_hint.enable(true, { bufnr = event.buf })

          map("<leader>th", function()
            local current = vim.lsp.inlay_hint.is_enabled({ bufnr = event.buf })
            vim.lsp.inlay_hint.enable(not current, { bufnr = event.buf })
          end, "[T]oggle Inlay [H]ints")
        end

        if
          client
          and client:supports_method(
            vim.lsp.protocol.Methods.textDocument_linkedEditingRange,
            event.buf
          )
        then
          vim.lsp.linked_editing_range.enable(true, { bufnr = event.buf })
        end

        if
          client
          and client:supports_method(vim.lsp.protocol.Methods.textDocument_foldingRange, event.buf)
        then
          for _, win in ipairs(vim.fn.win_findbuf(event.buf)) do
            vim.wo[win][0].foldmethod = "expr"
            vim.wo[win][0].foldexpr = vim.lsp.foldexpr
            vim.wo[win][0].foldtext = vim.lsp.foldtext
          end
        end
      end,
    })
  end,
}
