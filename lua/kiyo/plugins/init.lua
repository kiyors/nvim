local function navigate(tmux_cmd, vim_dir, rex_dir)
  if vim.env.TMUX ~= nil and vim.env.TMUX ~= "" then
    vim.cmd(tmux_cmd)
    return
  end
  local prev = vim.api.nvim_get_current_win()
  vim.cmd.wincmd(vim_dir)
  if vim.api.nvim_get_current_win() == prev and vim.env.REX_BLOCK ~= nil and vim.env.REX_BLOCK ~= "" then
    local rex_bin = (vim.env.REX_BIN_DIR and vim.env.REX_BIN_DIR ~= "") and (vim.env.REX_BIN_DIR .. "/rex") or "rex"
    if vim.fn.executable(rex_bin) == 1 then
      vim.system({ rex_bin, "focus", rex_dir }, { detach = true })
    end
  end
end

return {
  -- ui components
  { "MunifTanjim/nui.nvim", lazy = true },
  {
    "christoomey/vim-tmux-navigator",
    init = function()
      vim.g.tmux_navigator_no_mappings = 1
    end,
    cmd = {
      "TmuxNavigateLeft",
      "TmuxNavigateDown",
      "TmuxNavigateUp",
      "TmuxNavigateRight",
      "TmuxNavigatePrevious",
      "TmuxNavigatorProcessList",
    },
    keys = {
      { "<c-h>", function() navigate("TmuxNavigateLeft", "h", "left") end, desc = "Navigate left" },
      { "<c-j>", function() navigate("TmuxNavigateDown", "j", "down") end, desc = "Navigate down" },
      { "<c-k>", function() navigate("TmuxNavigateUp", "k", "up") end, desc = "Navigate up" },
      {
        "<c-l>",
        function()
          local mc_ns = vim.api.nvim_create_namespace("nvim.multicursor")
          if #vim.api.nvim_buf_get_extmarks(0, mc_ns, 0, -1, { limit = 1 }) > 0 then
            vim.api.nvim_buf_clear_namespace(0, mc_ns, 0, -1)
          else
            navigate("TmuxNavigateRight", "l", "right")
          end
        end,
        desc = "Clear multicursors or navigate right",
      },
      { "<c-\\>", "<cmd>TmuxNavigatePrevious<cr>" },
    },
  },
  -- search/replace in multiple files
  {
    "MagicDuck/grug-far.nvim",
    opts = { headerMaxWidth = 80 },
    cmd = "GrugFar",
    keys = {
      {
        "<leader>sr",
        function()
          local grug = require("grug-far")
          local ext = vim.bo.buftype == "" and vim.fn.expand("%:e")
          grug.open({
            transient = true,
            prefills = {
              filesFilter = ext and ext ~= "" and "*." .. ext or nil,
            },
          })
        end,
        mode = { "n", "v" },
        desc = "Search and Replace",
      },
    },
  },
  -- Flash enhances the built-in search functionality by showing labels
  -- at the end of each match, letting you quickly jump to a specific
  -- location.
  {
    "folke/flash.nvim",
    event = { "BufReadPre", "BufNewFile" },
    vscode = true,
    ---@type Flash.Config
    opts = {},
    -- stylua: ignore
    keys = {
      { "s", mode = { "n", "x", "o" }, function() require("flash").jump() end, desc = "Flash" },
      { "S", mode = { "n", "o", "x" }, function() require("flash").treesitter() end, desc = "Flash Treesitter" },
      { "r", mode = "o", function() require("flash").remote() end, desc = "Remote Flash" },
      { "R", mode = { "o", "x" }, function() require("flash").treesitter_search() end, desc = "Treesitter Search" },
      { "<c-s>", mode = { "c" }, function() require("flash").toggle() end, desc = "Toggle Flash Search" },
    },
  },
  {
    "nvim-lua/plenary.nvim",
    lazy = true,
  },
}
