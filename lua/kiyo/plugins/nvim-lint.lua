-- lua/kiyo/plugins/nvim-lint.lua
return {
  "mfussenegger/nvim-lint",
  event = { "BufReadPre", "BufNewFile" },
  config = function()
    local lint = require("lint")
    local pu = require("kiyo.utils.project-utils")

    -- Inject a fallback `--config` flag from `rules/` when no project config exists
    local function with_default_config(name, pos)
      local linter = vim.deepcopy(require("lint.linters." .. name))
      table.insert(linter.args, pos or 1, function()
        return pu.default_config_arg(name, vim.fn.expand("%:p:h"))
      end)
      lint.linters[name] = linter
    end

    with_default_config("selene", 1)

    -- shellcheck has no --rcfile flag: pass default flags when no project .shellcheckrc exists
    local shellcheck = vim.deepcopy(require("lint.linters.shellcheck"))
    local function sc_default(flag)
      return function()
        local has_rc = pu.cached(0, "has_shellcheckrc", function()
          return pu.has_config("shellcheck", vim.fn.expand("%:p:h"))
        end)
        return not has_rc and flag or nil
      end
    end
    shellcheck.args = vim.list_extend({
      sc_default("--external-sources"),
      sc_default("--source-path=SCRIPTDIR"),
      sc_default("--exclude=SC1090,SC1091"),
    }, shellcheck.args)
    lint.linters.shellcheck = shellcheck

    -- JS/TS: oxlint > biome > eslint_d > fallback (oxlint)
    local js_linters = pu.picker("lint_js", {
      { check = "oxlint", tool = "oxlint" },
      { check = "biome", tool = "biomejs" },
      { check = "eslint", tool = "eslint_d" },
    }, {
      fallback = { "oxlint" },
    })

    -- JSON: only lint when project configures biome
    local json_linters = pu.picker("lint_json", {
      { check = "biome", tool = "biomejs" },
    })

    -- Shell: skip .env files
    local sh_linters = pu.picker("lint_sh", {}, {
      skip = function(bufnr)
        return vim.fn.fnamemodify(vim.api.nvim_buf_get_name(bufnr), ":t"):match("^%.env") ~= nil
      end,
      fallback = { "shellcheck" },
    })

    lint.linters_by_ft = {
      javascript = js_linters,
      typescript = js_linters,
      javascriptreact = js_linters,
      typescriptreact = js_linters,

      json = json_linters,
      jsonc = json_linters,

      go = { "golangcilint" },
      -- python linting is handled live by the ruff LSP
      rust = {},
      lua = { "selene" },
      kotlin = { "ktlint" },
      astro = { "oxlint" },
      nix = { "statix" },

      sh = sh_linters,
      bash = sh_linters,
      zsh = sh_linters,

      toml = { "tombi" },

      terraform = { "terraform_validate" },
      tf = { "terraform_validate" },
    }

    local function resolve_linters(ft)
      local linters = lint.linters_by_ft[ft]
      return type(linters) == "function" and linters() or linters
    end

    -- Auto-lint on write: run the first executable linter for the filetype
    vim.api.nvim_create_autocmd("BufWritePost", {
      group = vim.api.nvim_create_augroup("lint", { clear = true }),
      callback = function()
        local linters = resolve_linters(vim.bo.filetype)
        if not linters or #linters == 0 then
          return
        end
        for _, name in ipairs(linters) do
          local linter = lint.linters[name]
          if type(linter) == "function" then
            linter = linter()
          end
          local cmd = linter and (type(linter.cmd) == "function" and linter.cmd() or linter.cmd)
          if cmd and vim.fn.executable(cmd) == 1 then
            lint.try_lint(name)
            break
          end
        end
      end,
    })

    vim.keymap.set("n", "<leader>cl", function()
      local linters = resolve_linters(vim.bo.filetype)
      if linters and #linters > 0 then
        lint.try_lint(linters)
      else
        lint.try_lint()
      end
    end, { desc = "Trigger linting for current file" })

    vim.keymap.set("n", "<leader>cL", function()
      local ft = vim.bo.filetype
      local linters = resolve_linters(ft)
      if linters and #linters > 0 then
        vim.notify("Linters for " .. ft .. ": " .. table.concat(linters, ", "), vim.log.levels.INFO)
      else
        vim.notify("No linters configured for " .. ft, vim.log.levels.WARN)
      end
    end, { desc = "Show configured linters" })
  end,
}
