return {
  "OXY2DEV/markview.nvim",
  ft = { "markdown", "mdx", "codecompanion" },
  dependencies = {
    "nvim-treesitter/nvim-treesitter",
  },
  opts = {
    preview = {
      modes = { "n", "i", "no", "c" },
      hybrid_modes = { "i" },
      -- Keep everything rendered except the block currently being edited in insert mode.
      callbacks = {
        on_enable = function(_, win)
          vim.wo[win].conceallevel = 2
          vim.wo[win].concealcursor = "nc"
        end,
      },
    },
    latex = {
      enable = false, -- Prevent currency signs ($0.0018) from triggering phantom math spans
    },
    markdown_inline = {
      checkboxes = {
        checked = { scope_hl = false },
        unchecked = { scope_hl = false },
        ["-"] = { scope_hl = false },
      },
    },
  },
}
