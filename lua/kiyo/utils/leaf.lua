local M = {}

local ns = vim.api.nvim_create_namespace("kiyo_leaf_preview")
local inline_ns = vim.api.nvim_create_namespace("kiyo_leaf_inline")
local reader_ns = vim.api.nvim_create_namespace("kiyo_leaf_reader")
local augroup = vim.api.nvim_create_augroup("KiyoLeafPreview", { clear = true })
local inline_augroup = vim.api.nvim_create_augroup("KiyoLeafInline", { clear = true })
local reader_augroup = vim.api.nvim_create_augroup("KiyoLeafReader", { clear = true })

local state = {
  preview_win = nil,
  preview_buf = nil,
  source_buf = nil,
  source_win = nil,
  timer = nil,
  render_seq = 0,
  hl_cache = {},
}

local inline_state = {
  enabled = true,
  cache = {}, -- [cache_key] = virt_lines
  timers = {}, -- [buf] = uv_timer
  pending = {}, -- [cache_key] = true
}

local reader_state = {
  auto_open = true,
  views = {}, -- [reader_buf] = { source_buf = number, seq = number }
  source_to_reader = {}, -- [source_buf] = reader_buf
}

-- Base Catppuccin Mocha content_bg emitted by leaf's theme; treat as transparent
-- so the preview buffer blends natively with Neovim's transparent background.
local TRANSPARENT_BG = "#1e1e2e"

-- Standard 16 ANSI colors mapped to Catppuccin Mocha palette
local ANSI_16 = {
  [0] = "#45475a",
  [1] = "#f38ba8",
  [2] = "#a6e3a1",
  [3] = "#f9e2af",
  [4] = "#89b4fa",
  [5] = "#f5c2e7",
  [6] = "#94e2d5",
  [7] = "#bac2de",
  [8] = "#585b70",
  [9] = "#f38ba8",
  [10] = "#a6e3a1",
  [11] = "#f9e2af",
  [12] = "#89b4fa",
  [13] = "#f5c2e7",
  [14] = "#94e2d5",
  [15] = "#cdd6f4",
}

local INLINE_LANGS = {
  mermaid = true,
  latex = true,
  tex = true,
}

local function xterm256_to_hex(n)
  if n < 16 then
    return ANSI_16[n]
  elseif n < 232 then
    local idx = n - 16
    local r = math.floor(idx / 36)
    local g = math.floor((idx % 36) / 6)
    local b = idx % 6
    local steps = { 0, 95, 135, 175, 215, 255 }
    return string.format("#%02x%02x%02x", steps[r + 1], steps[g + 1], steps[b + 1])
  else
    local v = 8 + (n - 232) * 10
    return string.format("#%02x%02x%02x", v, v, v)
  end
end

local function get_hl_group(attrs)
  local bg = attrs.bg
  if bg and bg:lower() == TRANSPARENT_BG then
    bg = nil
  end
  if
    not attrs.fg
    and not bg
    and not attrs.bold
    and not attrs.italic
    and not attrs.underline
    and not attrs.strikethrough
    and not attrs.reverse
  then
    return nil
  end

  local key = table.concat({
    attrs.fg or "",
    bg or "",
    attrs.bold and "B" or "",
    attrs.italic and "I" or "",
    attrs.underline and "U" or "",
    attrs.strikethrough and "S" or "",
    attrs.reverse and "R" or "",
  }, "_")

  local group = state.hl_cache[key]
  if group then
    return group
  end

  group = "KiyoLeafAnsi_" .. key:gsub("[^%w_]", "")
  vim.api.nvim_set_hl(0, group, {
    fg = attrs.fg,
    bg = bg,
    bold = attrs.bold or nil,
    italic = attrs.italic or nil,
    underline = attrs.underline or nil,
    strikethrough = attrs.strikethrough or nil,
    reverse = attrs.reverse or nil,
  })
  state.hl_cache[key] = group
  return group
end

--- Parse ANSI SGR output from `leaf --inline ansi:<width>` into plain lines + extmark highlights.
---@param raw string
---@return string[], table[]
local function parse_ansi(raw)
  local cleaned = raw
    :gsub("\r\n", "\n")
    :gsub("\27%]8;[^;\a\27]*;[^\a\27]*\27\\", "")
    :gsub("\27%]8;[^;\a\27]*;[^\a\27]*\7", "")
    :gsub("\27%][^\a\27]*\27\\", "")
    :gsub("\27%][^\a\27]*\7", "")

  local lines = {}
  local marks = {}
  local attrs = {}

  for raw_line in (cleaned .. "\n"):gmatch("(.-)\n") do
    local out = {}
    local line_marks = {}
    local col = 0
    local pos = 1
    local len = #raw_line

    while pos <= len do
      local esc_start, esc_end, codes = raw_line:find("\27%[([0-9;:]*)m", pos)
      if not esc_start then
        local chunk = raw_line:sub(pos)
        if #chunk > 0 then
          local hl = get_hl_group(attrs)
          if hl then
            line_marks[#line_marks + 1] = { col, col + #chunk, hl }
          end
          out[#out + 1] = chunk
          col = col + #chunk
        end
        break
      end

      if esc_start > pos then
        local chunk = raw_line:sub(pos, esc_start - 1)
        local hl = get_hl_group(attrs)
        if hl then
          line_marks[#line_marks + 1] = { col, col + #chunk, hl }
        end
        out[#out + 1] = chunk
        col = col + #chunk
      end

      local params = {}
      if codes == "" then
        params[1] = 0
      else
        for num in codes:gmatch("%d+") do
          params[#params + 1] = tonumber(num)
        end
      end

      local i = 1
      while i <= #params do
        local p = params[i]
        if p == 0 then
          attrs = {}
        elseif p == 1 then
          attrs.bold = true
        elseif p == 3 then
          attrs.italic = true
        elseif p == 4 then
          attrs.underline = true
        elseif p == 7 then
          attrs.reverse = true
        elseif p == 9 then
          attrs.strikethrough = true
        elseif p == 22 then
          attrs.bold = nil
        elseif p == 23 then
          attrs.italic = nil
        elseif p == 24 then
          attrs.underline = nil
        elseif p == 27 then
          attrs.reverse = nil
        elseif p == 29 then
          attrs.strikethrough = nil
        elseif p >= 30 and p <= 37 then
          attrs.fg = ANSI_16[p - 30]
        elseif p == 39 then
          attrs.fg = nil
        elseif p >= 40 and p <= 47 then
          attrs.bg = ANSI_16[p - 40]
        elseif p == 49 then
          attrs.bg = nil
        elseif p >= 90 and p <= 97 then
          attrs.fg = ANSI_16[p - 90 + 8]
        elseif p >= 100 and p <= 107 then
          attrs.bg = ANSI_16[p - 100 + 8]
        elseif p == 38 or p == 48 then
          local target = p == 38 and "fg" or "bg"
          local mode = params[i + 1]
          if mode == 5 and params[i + 2] then
            attrs[target] = xterm256_to_hex(params[i + 2])
            i = i + 2
          elseif mode == 2 and params[i + 4] then
            attrs[target] = string.format("#%02x%02x%02x", params[i + 2], params[i + 3], params[i + 4])
            i = i + 4
          end
        end
        i = i + 1
      end

      pos = esc_end + 1
    end

    lines[#lines + 1] = table.concat(out)
    marks[#marks + 1] = line_marks
  end

  if #lines > 1 and lines[#lines] == "" then
    lines[#lines] = nil
    marks[#marks] = nil
  end

  return lines, marks
end

--- Apply parsed ANSI lines and extmarks into a target scratch buffer.
local function apply_ansi_to_buf(buf, namespace, raw)
  local lines, marks = parse_ansi(raw)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim_buf_clear_namespace(buf, namespace, 0, -1)

  for row, line_marks in ipairs(marks) do
    for _, m in ipairs(line_marks) do
      pcall(vim.api.nvim_buf_set_extmark, buf, namespace, row - 1, m[1], {
        end_col = m[2],
        hl_group = m[3],
      })
    end
  end

  vim.bo[buf].modifiable = false
  return #lines
end

--- Convert `leaf --inline ansi:<width>` output into Neovim extmark `virt_lines`.
---@param raw string
---@return table[]
local function ansi_to_virt_lines(raw)
  local lines, marks = parse_ansi(raw)

  local first, last = 1, #lines
  while first <= last and lines[first]:match("^%s*$") do
    first = first + 1
  end
  while last >= first and lines[last]:match("^%s*$") do
    last = last - 1
  end

  local virt_lines = {}
  for row = first, last do
    local line = lines[row]
    local line_marks = marks[row] or {}
    local chunks = {}
    local cur = 0

    for _, m in ipairs(line_marks) do
      local s, e, hl = m[1], m[2], m[3]
      if s > cur then
        chunks[#chunks + 1] = { line:sub(cur + 1, s), "Normal" }
      end
      if e > s then
        chunks[#chunks + 1] = { line:sub(s + 1, e), hl }
      end
      cur = e
    end

    if cur < #line then
      chunks[#chunks + 1] = { line:sub(cur + 1), "Normal" }
    end
    if #chunks == 0 then
      chunks[1] = { "", "Normal" }
    end

    virt_lines[#virt_lines + 1] = chunks
  end

  return virt_lines
end

local function ensure_leaf(silent)
  if vim.fn.executable("leaf") == 1 then
    return true
  end
  if not silent then
    vim.notify("leaf is not installed (enable `cli.leaf` in your dotfiles)", vim.log.levels.ERROR)
  end
  return false
end

local function style_preview_win(win)
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].statuscolumn = ""
  vim.wo[win].wrap = false
  vim.wo[win].cursorline = false
  vim.wo[win].spell = false
end

local function restore_editor_win(win)
  vim.wo[win].number = vim.o.number
  vim.wo[win].relativenumber = vim.o.relativenumber
  vim.wo[win].signcolumn = vim.o.signcolumn
  vim.wo[win].foldcolumn = vim.o.foldcolumn
  vim.wo[win].wrap = true
  vim.wo[win].spell = true
end

-- ============================================================================
-- Full-window Leaf Reader Mode (auto-opens on .md/.mdx, instant edit on i/a/o/e)
-- ============================================================================

local function render_reader_buf(reader_buf, win)
  local view = reader_state.views[reader_buf]
  if not view or not vim.api.nvim_buf_is_valid(reader_buf) then
    return
  end
  local src = view.source_buf
  if not vim.api.nvim_buf_is_valid(src) then
    return
  end

  local target_win = (win and vim.api.nvim_win_is_valid(win)) and win or vim.fn.bufwinid(reader_buf)
  local width = (target_win ~= -1 and vim.api.nvim_win_is_valid(target_win))
      and math.max(24, vim.api.nvim_win_get_width(target_win) - 2)
    or 100
  local content = table.concat(vim.api.nvim_buf_get_lines(src, 0, -1, false), "\n") .. "\n"

  view.seq = (view.seq or 0) + 1
  local seq = view.seq

  vim.system({ "leaf", "--inline", "ansi:" .. tostring(width) }, {
    stdin = content,
    text = true,
  }, function(res)
    if seq ~= view.seq or res.code ~= 0 then
      return
    end
    vim.schedule(function()
      if not vim.api.nvim_buf_is_valid(reader_buf) then
        return
      end
      local prev_row = (target_win ~= -1 and vim.api.nvim_win_is_valid(target_win) and vim.api.nvim_win_get_buf(target_win) == reader_buf)
          and vim.api.nvim_win_get_cursor(target_win)[1]
        or 1
      local total = apply_ansi_to_buf(reader_buf, reader_ns, res.stdout or "")
      if target_win ~= -1 and vim.api.nvim_win_is_valid(target_win) and vim.api.nvim_win_get_buf(target_win) == reader_buf then
        pcall(vim.api.nvim_win_set_cursor, target_win, { math.min(prev_row, math.max(1, total)), 0 })
      end
    end)
  end)
end

local function switch_reader_to_edit(reader_buf, mode_cmd)
  local view = reader_state.views[reader_buf]
  if not view or not vim.api.nvim_buf_is_valid(view.source_buf) then
    return
  end

  local win = vim.api.nvim_get_current_win()
  local dst_lines = math.max(1, vim.api.nvim_buf_line_count(reader_buf))
  local cursor_row = vim.api.nvim_win_get_cursor(win)[1]
  local ratio = (cursor_row - 1) / math.max(1, dst_lines - 1)

  local src_buf = view.source_buf
  local src_lines = math.max(1, vim.api.nvim_buf_line_count(src_buf))
  local target_row = math.max(1, math.min(src_lines, math.floor(ratio * (src_lines - 1) + 1.5)))

  vim.api.nvim_win_set_buf(win, src_buf)
  restore_editor_win(win)
  pcall(vim.api.nvim_win_set_cursor, win, { target_row, 0 })
  vim.cmd("normal! zz")

  if mode_cmd and mode_cmd ~= "" then
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(mode_cmd, true, false, true), "n", false)
  end
end

local function open_reader_for_buf(src_buf, win)
  if not ensure_leaf(true) then
    return
  end
  if not vim.api.nvim_buf_is_valid(src_buf) or not vim.api.nvim_win_is_valid(win) then
    return
  end

  local reader_buf = reader_state.source_to_reader[src_buf]
  if not reader_buf or not vim.api.nvim_buf_is_valid(reader_buf) then
    reader_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[reader_buf].buftype = "nofile"
    vim.bo[reader_buf].bufhidden = "hide"
    vim.bo[reader_buf].buflisted = false
    vim.bo[reader_buf].swapfile = false
    vim.bo[reader_buf].filetype = "leaf_reader"
    vim.bo[reader_buf].modifiable = false

    reader_state.views[reader_buf] = { source_buf = src_buf, seq = 0 }
    reader_state.source_to_reader[src_buf] = reader_buf

    local map = function(lhs, rhs, desc)
      vim.keymap.set("n", lhs, rhs, { buffer = reader_buf, silent = true, nowait = true, desc = desc })
    end

    -- Instant transition to edit mode on familiar Vim edit keys
    map("i", function() switch_reader_to_edit(reader_buf, "i") end, "Leaf: Edit here (insert)")
    map("a", function() switch_reader_to_edit(reader_buf, "a") end, "Leaf: Edit here (append)")
    map("I", function() switch_reader_to_edit(reader_buf, "I") end, "Leaf: Edit here (line start)")
    map("A", function() switch_reader_to_edit(reader_buf, "A") end, "Leaf: Edit here (line end)")
    map("o", function() switch_reader_to_edit(reader_buf, "o") end, "Leaf: Edit here (open below)")
    map("O", function() switch_reader_to_edit(reader_buf, "O") end, "Leaf: Edit here (open above)")
    map("e", function() switch_reader_to_edit(reader_buf) end, "Leaf: Switch to edit mode")
    map("<CR>", function() switch_reader_to_edit(reader_buf) end, "Leaf: Switch to edit mode")
    map("q", "<cmd>q<CR>", "Leaf: Close reader window")

    vim.api.nvim_create_autocmd("BufWipeout", {
      group = reader_augroup,
      buffer = src_buf,
      callback = function()
        local rb = reader_state.source_to_reader[src_buf]
        reader_state.source_to_reader[src_buf] = nil
        if rb then
          reader_state.views[rb] = nil
          if vim.api.nvim_buf_is_valid(rb) then
            pcall(vim.api.nvim_buf_delete, rb, { force = true })
          end
        end
      end,
    })
  end

  local src_lines = math.max(1, vim.api.nvim_buf_line_count(src_buf))
  local cursor_row = vim.api.nvim_win_get_cursor(win)[1]
  local ratio = (cursor_row - 1) / math.max(1, src_lines - 1)

  vim.api.nvim_win_set_buf(win, reader_buf)
  style_preview_win(win)
  render_reader_buf(reader_buf, win)

  -- Restore proportional position if already populated
  local cur_lines = vim.api.nvim_buf_line_count(reader_buf)
  if cur_lines > 1 then
    local target = math.max(1, math.min(cur_lines, math.floor(ratio * (cur_lines - 1) + 1.5)))
    pcall(vim.api.nvim_win_set_cursor, win, { target, 0 })
    vim.cmd("normal! zz")
  end
end

--- Toggle full-window Leaf reader mode vs editable Markdown buffer in the current window.
function M.read_mode()
  local cur_buf = vim.api.nvim_get_current_buf()
  if reader_state.views[cur_buf] then
    switch_reader_to_edit(cur_buf)
    return
  end
  if not ensure_leaf() then
    return
  end
  open_reader_for_buf(cur_buf, vim.api.nvim_get_current_win())
end

--- Toggle auto-opening Markdown files in full-window Leaf reader mode.
function M.toggle_auto_reader()
  reader_state.auto_open = not reader_state.auto_open
  vim.notify(
    "Leaf auto-reader on .md/.mdx: " .. (reader_state.auto_open and "enabled" or "disabled"),
    vim.log.levels.INFO
  )
end

-- ============================================================================
-- Inline in-buffer Mermaid / LaTeX block rendering via `leaf --inline`
-- ============================================================================

local function find_renderable_blocks(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local blocks = {}
  local i = 1
  local n = #lines

  while i <= n do
    local fence, lang = lines[i]:match("^%s*([`~][`~][`~]+)%s*([%w_%-]+)")
    if fence and lang and INLINE_LANGS[lang:lower()] then
      local fence_char = fence:sub(1, 1)
      local fence_len = #fence
      local start_row = i
      local body = { lines[i] }
      i = i + 1
      while i <= n do
        body[#body + 1] = lines[i]
        local close_fence = lines[i]:match("^%s*(" .. fence_char .. "+)%s*$")
        if close_fence and #close_fence >= fence_len then
          blocks[#blocks + 1] = {
            start_row = start_row,
            end_row = i,
            text = table.concat(body, "\n") .. "\n",
          }
          break
        end
        i = i + 1
      end
    end
    i = i + 1
  end

  return blocks
end

local function stop_inline_timer(buf)
  local t = inline_state.timers[buf]
  if t then
    t:stop()
    t:close()
    inline_state.timers[buf] = nil
  end
end

local function render_inline_blocks(buf)
  if not inline_state.enabled or not ensure_leaf(true) then
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, inline_ns, 0, -1)
    end
    return
  end
  if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_buf_is_loaded(buf) then
    return
  end

  local ft = vim.bo[buf].filetype
  if ft ~= "markdown" and ft ~= "mdx" then
    return
  end

  local win = vim.fn.bufwinid(buf)
  local width = (win ~= -1 and vim.api.nvim_win_is_valid(win)) and math.max(40, vim.api.nvim_win_get_width(win) - 6)
    or 80
  local cursor_row = (win ~= -1 and vim.api.nvim_get_current_win() == win)
      and vim.api.nvim_win_get_cursor(win)[1]
    or -1

  local blocks = find_renderable_blocks(buf)
  vim.api.nvim_buf_clear_namespace(buf, inline_ns, 0, -1)

  for _, block in ipairs(blocks) do
    local cursor_in_block = cursor_row >= block.start_row and cursor_row <= block.end_row
    if not cursor_in_block then
      local key = tostring(width) .. "\0" .. block.text
      local cached = inline_state.cache[key]
      if cached then
        if #cached > 0 then
          pcall(vim.api.nvim_buf_set_extmark, buf, inline_ns, block.end_row - 1, 0, {
            virt_lines = cached,
          })
        end
      elseif not inline_state.pending[key] then
        inline_state.pending[key] = true
        vim.system({ "leaf", "--inline", "ansi:" .. tostring(width) }, {
          stdin = block.text,
          text = true,
        }, function(res)
          inline_state.pending[key] = nil
          if res.code ~= 0 then
            return
          end
          vim.schedule(function()
            inline_state.cache[key] = ansi_to_virt_lines(res.stdout or "")
            if vim.api.nvim_buf_is_valid(buf) then
              render_inline_blocks(buf)
            end
          end)
        end)
      end
    end
  end
end

local function schedule_inline_render(buf, delay_ms)
  stop_inline_timer(buf)
  local t = vim.uv.new_timer()
  inline_state.timers[buf] = t
  t:start(delay_ms or 200, 0, function()
    stop_inline_timer(buf)
    vim.schedule(function()
      render_inline_blocks(buf)
    end)
  end)
end

--- Toggle inline `leaf` rendering of Mermaid & LaTeX blocks inside Markdown buffers.
function M.toggle_inline()
  inline_state.enabled = not inline_state.enabled
  local buf = vim.api.nvim_get_current_buf()
  render_inline_blocks(buf)
  vim.notify(
    "Leaf inline Mermaid/LaTeX: " .. (inline_state.enabled and "enabled" or "disabled"),
    vim.log.levels.INFO
  )
end

-- ============================================================================
-- Native side-by-side live preview split (`<leader>mp`)
-- ============================================================================

local function is_open()
  return state.preview_win ~= nil
    and vim.api.nvim_win_is_valid(state.preview_win)
    and state.preview_buf ~= nil
    and vim.api.nvim_buf_is_valid(state.preview_buf)
end

local function stop_timer()
  if state.timer then
    state.timer:stop()
    state.timer:close()
    state.timer = nil
  end
end

local function sync_scroll()
  if not is_open() then
    return
  end
  if not state.source_win or not vim.api.nvim_win_is_valid(state.source_win) then
    return
  end
  if not state.source_buf or not vim.api.nvim_buf_is_valid(state.source_buf) then
    return
  end

  local src_lines = math.max(1, vim.api.nvim_buf_line_count(state.source_buf))
  local dst_lines = math.max(1, vim.api.nvim_buf_line_count(state.preview_buf))
  local cursor_row = vim.api.nvim_win_get_cursor(state.source_win)[1]
  local ratio = (cursor_row - 1) / math.max(1, src_lines - 1)
  local target_row = math.max(1, math.min(dst_lines, math.floor(ratio * (dst_lines - 1) + 1.5)))

  pcall(vim.api.nvim_win_call, state.preview_win, function()
    vim.api.nvim_win_set_cursor(state.preview_win, { target_row, 0 })
    vim.cmd("normal! zz")
  end)
end

local function close_preview()
  stop_timer()
  vim.api.nvim_clear_autocmds({ group = augroup })

  if state.preview_win and vim.api.nvim_win_is_valid(state.preview_win) then
    pcall(vim.api.nvim_win_close, state.preview_win, true)
  end
  if state.preview_buf and vim.api.nvim_buf_is_valid(state.preview_buf) then
    pcall(vim.api.nvim_buf_delete, state.preview_buf, { force = true })
  end

  state.preview_win = nil
  state.preview_buf = nil
  state.source_buf = nil
  state.source_win = nil
end

local function render_now()
  if not is_open() then
    return
  end
  if not state.source_buf or not vim.api.nvim_buf_is_valid(state.source_buf) then
    close_preview()
    return
  end

  local width = math.max(24, vim.api.nvim_win_get_width(state.preview_win) - 2)
  local content = table.concat(vim.api.nvim_buf_get_lines(state.source_buf, 0, -1, false), "\n") .. "\n"

  state.render_seq = state.render_seq + 1
  local seq = state.render_seq

  vim.system({ "leaf", "--inline", "ansi:" .. tostring(width) }, {
    stdin = content,
    text = true,
  }, function(res)
    if seq ~= state.render_seq then
      return
    end
    vim.schedule(function()
      if not is_open() or res.code ~= 0 then
        return
      end
      apply_ansi_to_buf(state.preview_buf, ns, res.stdout or "")
      sync_scroll()
    end)
  end)
end

local function schedule_render(delay_ms)
  stop_timer()
  state.timer = vim.uv.new_timer()
  state.timer:start(delay_ms or 120, 0, function()
    stop_timer()
    vim.schedule(render_now)
  end)
end

local function is_previewable_buf(buf)
  if not vim.api.nvim_buf_is_valid(buf) or buf == state.preview_buf then
    return false
  end
  if vim.bo[buf].buftype ~= "" then
    return false
  end
  local ft = vim.bo[buf].filetype
  return ft == "markdown" or ft == "mdx"
end

local function attach_autocmds()
  vim.api.nvim_clear_autocmds({ group = augroup })

  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = augroup,
    callback = function(args)
      if args.buf == state.source_buf then
        schedule_render(120)
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufWritePost", {
    group = augroup,
    callback = function(args)
      if args.buf == state.source_buf then
        render_now()
      end
    end,
  })

  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
    group = augroup,
    callback = function(args)
      if args.buf == state.source_buf then
        state.source_win = vim.api.nvim_get_current_win()
        sync_scroll()
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufEnter", {
    group = augroup,
    callback = function(args)
      if is_previewable_buf(args.buf) and args.buf ~= state.source_buf then
        state.source_buf = args.buf
        state.source_win = vim.api.nvim_get_current_win()
        render_now()
      end
    end,
  })

  vim.api.nvim_create_autocmd("WinResized", {
    group = augroup,
    callback = function()
      if is_open() then
        schedule_render(80)
      end
    end,
  })

  vim.api.nvim_create_autocmd("WinClosed", {
    group = augroup,
    callback = function(args)
      if tostring(state.preview_win) == args.match then
        close_preview()
      end
    end,
  })

  vim.api.nvim_create_autocmd("QuitPre", {
    group = augroup,
    callback = function()
      if is_open() and vim.api.nvim_get_current_win() == state.source_win then
        close_preview()
      end
    end,
  })
end

--- Toggle a native Neovim live-preview split rendered by `leaf --inline`.
function M.preview()
  if not ensure_leaf() then
    return
  end

  if is_open() then
    close_preview()
    return
  end

  local cur_buf = vim.api.nvim_get_current_buf()
  if reader_state.views[cur_buf] then
    switch_reader_to_edit(cur_buf)
    cur_buf = vim.api.nvim_get_current_buf()
  end

  state.source_buf = cur_buf
  state.source_win = vim.api.nvim_get_current_win()

  vim.cmd("vertical botright split")
  state.preview_win = vim.api.nvim_get_current_win()
  state.preview_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(state.preview_win, state.preview_buf)

  vim.bo[state.preview_buf].buftype = "nofile"
  vim.bo[state.preview_buf].bufhidden = "wipe"
  vim.bo[state.preview_buf].buflisted = false
  vim.bo[state.preview_buf].swapfile = false
  vim.bo[state.preview_buf].filetype = "leaf_preview"
  vim.bo[state.preview_buf].modifiable = false

  style_preview_win(state.preview_win)
  vim.wo[state.preview_win].winfixbuf = true

  vim.keymap.set(
    "n",
    "q",
    close_preview,
    { buffer = state.preview_buf, silent = true, desc = "Close Leaf preview" }
  )

  if vim.api.nvim_win_is_valid(state.source_win) then
    vim.api.nvim_set_current_win(state.source_win)
  end

  attach_autocmds()
  render_now()
end

local function open_float(cmd, title)
  if not ensure_leaf() then
    return
  end

  local ok, snacks = pcall(require, "snacks")
  if ok and snacks.terminal then
    snacks.terminal.open(cmd, {
      win = {
        position = "float",
        width = 0.9,
        height = 0.9,
        border = "rounded",
        title = title,
        title_pos = "center",
      },
    })
  else
    vim.cmd("tabnew")
    vim.fn.termopen(cmd)
    vim.cmd("startinsert")
  end
end

--- Open Leaf's full interactive TUI (`leaf --watch <file>`) for TOC sidebar, links, and code copy.
function M.tui()
  local cur_buf = vim.api.nvim_get_current_buf()
  local view = reader_state.views[cur_buf]
  local target_buf = view and view.source_buf or cur_buf
  local file = vim.api.nvim_buf_get_name(target_buf)
  if file == "" then
    vim.notify("Leaf: save the buffer before opening TUI", vim.log.levels.WARN)
    return
  end
  if vim.bo[target_buf].modified then
    vim.api.nvim_buf_call(target_buf, function()
      vim.cmd("silent write")
    end)
  end
  open_float({ "leaf", "--watch", file }, " Leaf TUI ")
end

--- Open Leaf's fuzzy Markdown picker (with watch mode enabled for the chosen file).
function M.picker()
  open_float({ "leaf", "--watch" }, " Leaf Picker ")
end

--- Open Leaf's interactive Git diff viewer (`leaf --diff [args...]`).
---@param args? string[]
function M.diff(args)
  local cmd = { "leaf", "--diff" }
  if args then
    vim.list_extend(cmd, args)
  end
  open_float(cmd, " Leaf Diff ")
end

function M.setup()
  vim.api.nvim_create_user_command("LeafPreview", function()
    M.preview()
  end, { desc = "Toggle native Leaf live preview split" })

  vim.api.nvim_create_user_command("LeafReadMode", function()
    M.read_mode()
  end, { desc = "Toggle full-window Leaf reader vs editable Markdown" })

  vim.api.nvim_create_user_command("LeafAutoToggle", function()
    M.toggle_auto_reader()
  end, { desc = "Toggle auto-opening Markdown files in Leaf reader" })

  vim.api.nvim_create_user_command("LeafTui", function()
    M.tui()
  end, { desc = "Open interactive Leaf TUI in floating window" })

  vim.api.nvim_create_user_command("LeafPicker", function()
    M.picker()
  end, { desc = "Open Leaf fuzzy Markdown picker" })

  vim.api.nvim_create_user_command("LeafDiff", function(opts)
    M.diff(opts.fargs)
  end, { nargs = "*", desc = "Open Leaf Git diff viewer" })

  vim.api.nvim_create_user_command("LeafInlineToggle", function()
    M.toggle_inline()
  end, { desc = "Toggle inline Leaf Mermaid/LaTeX block rendering" })

  -- Auto-open existing non-empty Markdown/MDX files in full-window Leaf reader mode
  vim.api.nvim_create_autocmd("BufReadPost", {
    group = reader_augroup,
    pattern = { "*.md", "*.mdx" },
    callback = function(args)
      if not reader_state.auto_open or not ensure_leaf(true) then
        return
      end
      local buf = args.buf
      vim.schedule(function()
        if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then
          return
        end
        local win = vim.fn.bufwinid(buf)
        if win == -1 or not vim.api.nvim_win_is_valid(win) then
          return
        end
        -- Skip floating preview windows (e.g. snacks.picker previews)
        if vim.api.nvim_win_get_config(win).relative ~= "" then
          return
        end
        -- Skip empty files so you can start writing immediately
        local line_count = vim.api.nvim_buf_line_count(buf)
        if line_count <= 1 and vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "" then
          return
        end
        open_reader_for_buf(buf, win)
      end)
    end,
  })

  -- Reflow open Leaf reader buffers on window resize
  vim.api.nvim_create_autocmd("WinResized", {
    group = reader_augroup,
    callback = function()
      for reader_buf, _ in pairs(reader_state.views) do
        local win = vim.fn.bufwinid(reader_buf)
        if win ~= -1 and vim.api.nvim_win_is_valid(win) then
          render_reader_buf(reader_buf, win)
        end
      end
    end,
  })

  -- Auto-render fenced `mermaid`, `latex`, and `tex` blocks inline via `virt_lines`
  vim.api.nvim_create_autocmd("FileType", {
    group = inline_augroup,
    pattern = { "markdown", "mdx" },
    callback = function(args)
      local buf = args.buf
      render_inline_blocks(buf)

      vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "BufEnter" }, {
        group = inline_augroup,
        buffer = buf,
        callback = function()
          render_inline_blocks(buf)
        end,
      })

      vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "BufWritePost", "WinResized" }, {
        group = inline_augroup,
        buffer = buf,
        callback = function()
          schedule_inline_render(buf, 200)
        end,
      })

      vim.api.nvim_create_autocmd("BufWipeout", {
        group = inline_augroup,
        buffer = buf,
        callback = function()
          stop_inline_timer(buf)
        end,
      })
    end,
  })
end

return M
