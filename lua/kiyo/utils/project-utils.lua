-- lua/kiyo/utils/project-utils.lua
-- Declarative, tool-agnostic project config detection & cached tool resolution.

local M = {}

-- Registry of tools, their project config markers, and optional fallback rules in config/nvim/rules/
M.TOOLS = {
  oxfmt = {
    configs = {
      ".oxfmtrc.json",
      ".oxfmtrc.jsonc",
      "oxfmt.json",
      ".oxfmt.json",
      ".oxlintrc.json",
      ".oxlintrc.jsonc",
      "oxlint.config.ts",
      "oxlint.config.mts",
    },
  },
  oxlint = {
    configs = {
      ".oxlintrc.json",
      ".oxlintrc.jsonc",
      "oxlint.config.ts",
      "oxlint.config.mts",
      "oxlint.json",
      ".oxlintrc",
    },
  },
  biome = {
    configs = { "biome.json", "biome.jsonc" },
    default = "biome.jsonc",
    flag = "--config-path=",
    flag_dir = true,
  },
  eslint = {
    configs = {
      "eslint.config.js",
      "eslint.config.mjs",
      "eslint.config.cjs",
      "eslint.config.ts",
      "eslint.config.mts",
      "eslint.config.cts",
      ".eslintrc",
      ".eslintrc.js",
      ".eslintrc.cjs",
      ".eslintrc.json",
      ".eslintrc.yaml",
      ".eslintrc.yml",
    },
  },
  prettier = {
    configs = {
      ".prettierrc",
      ".prettierrc.json",
      ".prettierrc.json5",
      ".prettierrc.yml",
      ".prettierrc.yaml",
      ".prettierrc.js",
      ".prettierrc.cjs",
      ".prettierrc.mjs",
      "prettier.config.js",
      "prettier.config.cjs",
      "prettier.config.mjs",
    },
  },
  pint = {
    configs = { "artisan", "pint.json" },
  },
  selene = {
    configs = { "selene.toml", ".selene.toml" },
    default = "selene.toml",
    flag = "--config=",
  },
  ruff = {
    configs = { "pyproject.toml", "ruff.toml", ".ruff.toml" },
    default = "ruff.toml",
    flag = "--config=",
  },
  stylua = {
    configs = { "stylua.toml", ".stylua.toml" },
    default = "stylua.toml",
    flag = "--config-path=",
  },
  shellcheck = {
    configs = { ".shellcheckrc" },
    default = ".shellcheckrc",
  },
}

local function buf_dir(bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr or 0)
  return name ~= "" and vim.fn.fnamemodify(name, ":h") or vim.fn.getcwd()
end

function M.file_exists(path)
  local stat = path and vim.uv.fs_stat(path)
  return stat ~= nil and stat.type == "file"
end

function M.get_default_config_dir()
  return vim.fn.stdpath("config") .. "/rules"
end

function M.find_config_file(filenames, start_path)
  if type(filenames) == "string" then
    filenames = { filenames }
  end
  local found = vim.fs.find(filenames, {
    upward = true,
    path = start_path or vim.fn.getcwd(),
    limit = 1,
  })
  return found[1]
end

function M.find_config(tool, dirname)
  local spec = M.TOOLS[tool]
  if not spec or not spec.configs then
    return nil
  end
  return M.find_config_file(spec.configs, dirname)
end

function M.has_config(tool, dirname)
  return M.find_config(tool, dirname) ~= nil
end

--- Return a CLI flag pointing to `rules/<default>` ONLY when no project config exists.
function M.default_config_arg(tool, dirname)
  local spec = M.TOOLS[tool]
  if not spec or not spec.default or not spec.flag then
    return nil
  end
  if M.has_config(tool, dirname) then
    return nil
  end
  local default_path = M.get_default_config_dir() .. "/" .. spec.default
  if not M.file_exists(default_path) then
    return nil
  end
  local target = spec.flag_dir and vim.fn.fnamemodify(default_path, ":h") or default_path
  return spec.flag .. target
end

-- Per-buffer memoization with auto-invalidation on rename/wipeout/cwd change
M._buffer_cache = {}

function M.cached(bufnr, key, compute)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local cache = M._buffer_cache[bufnr]
  if not cache then
    cache = {}
    M._buffer_cache[bufnr] = cache
  end
  if cache[key] ~= nil then
    return cache[key]
  end
  local result = compute()
  cache[key] = result
  return result
end

function M.setup_cache_invalidation()
  local group = vim.api.nvim_create_augroup("project-utils-cache", { clear = true })
  local function clear_buf(args)
    M._buffer_cache[args.buf] = nil
  end

  vim.api.nvim_create_autocmd({ "BufFilePost", "BufWipeout" }, {
    group = group,
    callback = clear_buf,
  })
  vim.api.nvim_create_autocmd("DirChanged", {
    group = group,
    callback = function()
      M._buffer_cache = {}
    end,
  })
end

--- Build a cached per-buffer tool resolver usable in conform.nvim and nvim-lint.
--- @param key string Cache key per buffer
--- @param candidates { check: string, tool: string|string[] }[] Ordered priority list
--- @param opts? { fallback?: string[], lsp?: table<string, string[]>, skip?: fun(bufnr: integer): boolean }
function M.picker(key, candidates, opts)
  opts = opts or {}
  return function(bufnr)
    bufnr = bufnr or vim.api.nvim_get_current_buf()

    if opts.skip and opts.skip(bufnr) then
      return {}
    end

    -- LSP overrides are not cached because client attachment is async
    if opts.lsp then
      for _, client in ipairs(vim.lsp.get_clients({ bufnr = bufnr })) do
        if opts.lsp[client.name] then
          return opts.lsp[client.name]
        end
      end
    end

    return M.cached(bufnr, key, function()
      local dirname = buf_dir(bufnr)
      for _, entry in ipairs(candidates) do
        if M.has_config(entry.check, dirname) then
          return type(entry.tool) == "table" and entry.tool or { entry.tool }
        end
      end
      return opts.fallback or {}
    end)
  end
end

function M.setup_commands()
  vim.api.nvim_create_user_command("ProjectInfo", function()
    local dirname = buf_dir(0)
    local names = vim.tbl_keys(M.TOOLS)
    table.sort(names)

    local lines = {
      "=== Project Detection Info ===",
      "",
      "Directory: " .. dirname,
      "Default rules: " .. M.get_default_config_dir(),
      "",
      "Detected configs:",
    }

    for _, name in ipairs(names) do
      local cfg = M.find_config(name, dirname)
      local status = cfg and ("✓ " .. vim.fn.fnamemodify(cfg, ":~:.")) or "✗"
      table.insert(lines, string.format("  %-12s %s", name .. ":", status))
    end

    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    vim.bo[buf].buftype = "nofile"

    local width = 64
    local height = #lines
    vim.api.nvim_open_win(buf, true, {
      relative = "editor",
      width = width,
      height = height,
      col = math.floor((vim.o.columns - width) / 2),
      row = math.floor((vim.o.lines - height) / 2),
      style = "minimal",
      border = "rounded",
      title = " Project Info ",
      title_pos = "center",
    })

    vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = buf, silent = true })
    vim.keymap.set("n", "<Esc>", "<cmd>close<cr>", { buffer = buf, silent = true })
  end, { desc = "Show project configuration detection info" })
end

return M
