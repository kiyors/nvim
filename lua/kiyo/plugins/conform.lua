-- lua/kiyo/plugins/conform.lua
return {
  "stevearc/conform.nvim",
  event = { "BufWritePre" },
  cmd = { "ConformInfo" },
  keys = {
    {
      "<leader>cf",
      function()
        require("conform").format({ async = true }, function(err, did_edit)
          if not err and did_edit then
            vim.notify("Code formatted", vim.log.levels.INFO, { title = "Conform" })
          end
        end)
      end,
      mode = { "n", "v" },
      desc = "Format buffer",
    },
  },
  opts = function()
    local pu = require("kiyo.utils.project-utils")

    -- JS/TS: deno LSP > oxfmt > biome > prettier > eslint_d > fallback (oxfmt / prettier)
    local js_formatters = pu.picker("fmt_js", {
      { check = "oxfmt", tool = "oxfmt" },
      { check = "biome", tool = "biome-check" },
      { check = "prettier", tool = "prettier" },
      { check = "eslint", tool = "eslint_d" },
    }, {
      lsp = { denols = { "deno_fmt" } },
      fallback = { "oxfmt", "prettier", stop_after_first = true },
    })

    -- JSON / HTML / CSS: oxfmt > biome > prettier > fallback (oxfmt / prettier)
    local web_formatters = pu.picker("fmt_web", {
      { check = "oxfmt", tool = "oxfmt" },
      { check = "biome", tool = "biome" },
      { check = "prettier", tool = "prettier" },
    }, {
      fallback = { "oxfmt", "prettier", stop_after_first = true },
    })

    -- PHP: pint when Laravel/pint config is present, php_cs_fixer otherwise
    local php_formatters = pu.picker("fmt_php", {
      { check = "pint", tool = "pint" },
    }, {
      fallback = { "php_cs_fixer" },
    })

    return {
      formatters_by_ft = {
        -- JavaScript / TypeScript
        javascript = js_formatters,
        typescript = js_formatters,
        javascriptreact = js_formatters,
        typescriptreact = js_formatters,

        -- Core Web & JSON
        json = web_formatters,
        jsonc = web_formatters,
        html = web_formatters,
        css = web_formatters,

        -- Data, Docs, Styling & Frameworks
        markdown = { "oxfmt" },
        mdx = { "oxfmt" },
        yaml = { "oxfmt" },
        scss = { "oxfmt" },
        less = { "oxfmt" },
        vue = { "oxfmt" },
        graphql = { "oxfmt" },
        handlebars = { "oxfmt" },
        astro = { "oxfmt" },

        -- Systems & Backend
        go = { "goimports", "gofmt" },
        lua = { "stylua" },
        toml = { "taplo" },
        nix = { "nixfmt" },
        python = { "ruff" },
        php = php_formatters,
        blade = { "blade-formatter" },
        sh = { "shfmt" },
        bash = { "shfmt" },
        rust = { "rustfmt" },
        kotlin = { "ktlint" },

        -- Infrastructure
        hcl = { "packer_fmt" },
        terraform = { "terraform_fmt" },
        tf = { "terraform_fmt" },
        ["terraform-vars"] = { "terraform_fmt" },
      },
      format_on_save = function(bufnr)
        if vim.g.disable_autoformat or vim.b[bufnr].disable_autoformat then
          return
        end
        return {
          timeout_ms = 2000,
          lsp_format = "fallback",
        }
      end,
    }
  end,
  init = function()
    vim.o.formatexpr = "v:lua.require'conform'.formatexpr()"

    vim.api.nvim_create_user_command("FormatDisable", function(args)
      if args.bang then
        vim.b.disable_autoformat = true
      else
        vim.g.disable_autoformat = true
      end
    end, { desc = "Disable autoformat-on-save", bang = true })

    vim.api.nvim_create_user_command("FormatEnable", function()
      vim.b.disable_autoformat = false
      vim.g.disable_autoformat = false
    end, { desc = "Re-enable autoformat-on-save" })
  end,
}
