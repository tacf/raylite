-- vim.lua
-- Pane-aware, textinput-driven Vim mode for RayLite.
-- Printable Vim commands are handled from textinput.
-- Control keys (mainly Escape, optional Ctrl+R) are handled from keypressed.

local core = require "core"
local command = require "core.command"
local keymap = require "core.keymap"
local style = require "core.style"
local common = require "core.common"
local translate = require "core.doc.translate"
local search = require "core.doc.search"
local DocView = require "core.docview"
local StatusView = require "core.statusview"

local view_translate = DocView.translate or {}

-- ---------------------------------------------------------------------------
-- State
-- ---------------------------------------------------------------------------

local vim = {
  mode = "normal", -- normal | insert | visual | visual_line | command
  count = 0,
  count_str = "",
  pending_op = nil,       -- delete | yank | change
  pending_op_count = nil, -- count captured before operator
  pending_key = nil,      -- g | f | F | t | T | r
  last_f = nil,           -- { key=, char= }
  last_search = nil,      -- { text=, forward=bool, pattern=bool, no_case=bool }
  last_doc_view = nil,
  command_target_view = nil,
}

local command_prompt_active = false

-- ---------------------------------------------------------------------------
-- View / doc resolution
-- ---------------------------------------------------------------------------

local function node_for_view(view)
  return view
      and core.root_view
      and core.root_view.root_node
      and core.root_view.root_node:get_node_for_view(view)
end

local function is_doc_host_view(view)
  return view
      and view:is(DocView)
      and view.accepts_docs
      and node_for_view(view) ~= nil
end

local function remember_doc_view(view)
  if is_doc_host_view(view) then
    vim.last_doc_view = view
  end
end

if not core.__vim_base_set_active_view then
  core.__vim_base_set_active_view = core.set_active_view
  core.set_active_view = function(view)
    remember_doc_view(view)
    return core.__vim_base_set_active_view(view)
  end
end

local function focused_doc_view()
  if is_doc_host_view(core.active_view) then
    remember_doc_view(core.active_view)
    return core.active_view
  end
end

local function current_doc_view()
  if command_prompt_active and is_doc_host_view(vim.command_target_view) then
    return vim.command_target_view
  end

  local view = focused_doc_view()
  if view then return view end

  if is_doc_host_view(vim.last_doc_view) then
    return vim.last_doc_view
  end

  if is_doc_host_view(core.last_active_editor_view) then
    return core.last_active_editor_view
  end

  if core.root_view.get_active_doc_node then
    local node = core.root_view:get_active_doc_node()
    if node and is_doc_host_view(node.active_view) then
      return node.active_view
    end
  end
end

local function editor_has_focus()
  return focused_doc_view() ~= nil
end

local function dv()
  return current_doc_view()
end

local function doc()
  local view = dv()
  return view and view.doc
end

-- ---------------------------------------------------------------------------
-- Basic helpers
-- ---------------------------------------------------------------------------

local function is_command_input_active()
  if command_prompt_active then
    return true
  end

  if core.command_view and core.active_view == core.command_view then
    return true
  end

  if core.root_view and core.root_view.is_overlay_visible and core.command_view then
    local visible = core.root_view:is_overlay_visible(core.command_view)
    return visible
  end

  return false
end

local function line_text(d, line)
  return d.lines[line] or ""
end

local function line_normal_end_col(d, line)
  local text = line_text(d, line)
  local col = #text
  if text:sub(-1) == "\n" then
    col = col - 1
  end
  return math.max(1, col)
end

local function line_insert_end_col(d, line)
  local text = line_text(d, line)
  if text == "" then return 1 end
  return #text
end

local function first_nonblank_col(d, line)
  return line_text(d, line):find("%S") or 1
end

local function sanitize_normal_position(d, line, col)
  line, col = d:sanitize_position(line, col)
  return line, common.clamp(col, 1, line_normal_end_col(d, line))
end

local function set_cursor(d, line, col, keep_insert_col)
  d = d or doc()
  if not d then return end

  if keep_insert_col then
    line, col = d:sanitize_position(line, col)
  else
    line, col = sanitize_normal_position(d, line, col)
  end

  d:set_selection(line, col)

  local view = dv()
  if view and view.scroll_to_make_visible then
    view:scroll_to_make_visible(line, col)
  end
end

local function clear_count()
  vim.count = 0
  vim.count_str = ""
end

local function clear_pending()
  vim.pending_op = nil
  vim.pending_op_count = nil
  vim.pending_key = nil
end

local function effective_count()
  local c = (vim.count > 0) and vim.count or 1
  if vim.pending_op then
    return c * (vim.pending_op_count or 1)
  end
  return c
end

local function char_class(ch)
  if not ch or ch == "" then return "space" end
  if ch:match("%s") then return "space" end
  if ch:match("[%w_]") then return "word" end
  return "punct"
end

local function sort_positions(l1, c1, l2, c2)
  if l1 > l2 or (l1 == l2 and c1 > c2) then
    return l2, c2, l1, c1
  end
  return l1, c1, l2, c2
end

local function motion(line, col, opts)
  opts = opts or {}
  return {
    line = line,
    col = col,
    inclusive = opts.inclusive or false,
    linewise = opts.linewise or false,
  }
end

-- ---------------------------------------------------------------------------
-- Status
-- ---------------------------------------------------------------------------

local mode_colors = {
  normal      = { common.color "#519fdf" },
  insert      = { common.color "#6aaf6a" },
  visual      = { common.color "#d4a054" },
  visual_line = { common.color "#d4a054" },
  command     = { common.color "#c678dd" },
}

local mode_labels = {
  normal      = " NORMAL ",
  insert      = " INSERT ",
  visual      = " VISUAL ",
  visual_line = " V-LINE ",
  command     = " COMMAND ",
}

local function update_status_mode()
  local color = mode_colors[vim.mode] or style.text
  local label = mode_labels[vim.mode] or (" " .. tostring(vim.mode):upper() .. " ")

  local left = { color, style.font, label }

  if vim.pending_op then
    table.insert(left, style.dim)
    table.insert(left, style.font)
    table.insert(left, StatusView.separator2)
    table.insert(left, style.text)
    table.insert(left, "-- " .. vim.pending_op:upper() .. " --")
  end

  if vim.count_str ~= "" then
    table.insert(left, style.dim)
    table.insert(left, style.font)
    table.insert(left, StatusView.separator2)
    table.insert(left, style.text)
    table.insert(left, vim.count_str)
  end

  core.status_view:set_extra_items(left, nil)
end

-- ---------------------------------------------------------------------------
-- Mode transitions
-- ---------------------------------------------------------------------------

local function set_mode(mode)
  vim.mode = mode
  clear_count()
  clear_pending()
  update_status_mode()
  core.redraw = true
end

local function enter_normal(from_insert)
  command_prompt_active = false
  vim.command_target_view = nil
  set_mode("normal")

  local d = doc()
  if d then
    local line, col = d:get_selection()
    if from_insert and col > 1 then
      col = col - 1
    end
    set_cursor(d, line, col, false)
  end
end

local function enter_insert()
  set_mode("insert")
end

local function enter_visual(line_mode)
  set_mode(line_mode and "visual_line" or "visual")
end

local function enter_command_prompt(label, on_submit)
  local target = dv()
  if not target then
    return false
  end

  vim.command_target_view = target
  command_prompt_active = true
  vim.mode = "command"
  clear_count()
  clear_pending()
  update_status_mode()

  core.command_view:enter(label, function(text, item)
    command_prompt_active = false
    on_submit(text, item, target)
    if vim.mode ~= "insert" then
      enter_normal(false)
    end
  end, nil, function()
    command_prompt_active = false
    enter_normal(false)
  end)

  return true
end

-- ---------------------------------------------------------------------------
-- Motions
-- ---------------------------------------------------------------------------

local function move_h()
  local d = doc()
  if not d then return end
  local line, col = d:get_selection()

  for _ = 1, effective_count() do
    line, col = translate.previous_char(d, line, col)
  end

  line, col = sanitize_normal_position(d, line, col)
  return motion(line, col)
end

local function move_l()
  local d = doc()
  if not d then return end
  local line, col = d:get_selection()

  for _ = 1, effective_count() do
    if col < line_normal_end_col(d, line) then
      line, col = translate.next_char(d, line, col)
    end
  end

  line, col = sanitize_normal_position(d, line, col)
  return motion(line, col)
end

local function move_j()
  local d = doc()
  local view = dv()
  if not d or not view or not view_translate.next_line then return end

  local line, col = d:get_selection()
  for _ = 1, effective_count() do
    line, col = view_translate.next_line(d, line, col, view)
  end

  line, col = sanitize_normal_position(d, line, col)
  return motion(line, col, { linewise = vim.pending_op ~= nil })
end

local function move_k()
  local d = doc()
  local view = dv()
  if not d or not view or not view_translate.previous_line then return end

  local line, col = d:get_selection()
  for _ = 1, effective_count() do
    line, col = view_translate.previous_line(d, line, col, view)
  end

  line, col = sanitize_normal_position(d, line, col)
  return motion(line, col, { linewise = vim.pending_op ~= nil })
end

local function move_0()
  local d = doc()
  if not d then return end
  local line = d:get_selection()
  return motion(line, 1)
end

local function move_caret()
  local d = doc()
  if not d then return end
  local line = d:get_selection()
  return motion(line, first_nonblank_col(d, line))
end

local function move_dollar()
  local d = doc()
  if not d then return end
  local line = d:get_selection()
  local target = common.clamp(line + effective_count() - 1, 1, #d.lines)
  return motion(target, line_normal_end_col(d, target), { inclusive = true })
end

local function move_gg()
  local d = doc()
  if not d then return end
  local target = (vim.count > 0) and common.clamp(vim.count, 1, #d.lines) or 1
  return motion(target, first_nonblank_col(d, target), { linewise = vim.pending_op ~= nil })
end

local function move_G()
  local d = doc()
  if not d then return end
  local target = (vim.count > 0) and common.clamp(vim.count, 1, #d.lines) or #d.lines
  return motion(target, first_nonblank_col(d, target), { linewise = vim.pending_op ~= nil })
end

local function move_block_prev()
  local d = doc()
  if not d then return end
  local line, col = d:get_selection()
  line, col = translate.previous_block_start(d, line, col)
  line, col = sanitize_normal_position(d, line, col)
  return motion(line, col, { linewise = vim.pending_op ~= nil })
end

local function move_block_next()
  local d = doc()
  if not d then return end
  local line, col = d:get_selection()
  line, col = translate.next_block_end(d, line, col)
  line, col = sanitize_normal_position(d, line, col)
  return motion(line, col, { linewise = vim.pending_op ~= nil })
end

local function move_w()
  local d = doc()
  if not d then return end
  local line, col = d:get_selection()

  for _ = 1, effective_count() do
    local ch = d:get_char(line, col)
    local klass = char_class(ch)

    while true do
      local l2, c2 = translate.next_char(d, line, col)
      if l2 == line and c2 == col then break end
      line, col = l2, c2
      local next_class = char_class(d:get_char(line, col))

      if klass == "space" then
        if next_class ~= "space" then
          break
        end
      else
        if next_class ~= klass then
          while char_class(d:get_char(line, col)) == "space" do
            local l3, c3 = translate.next_char(d, line, col)
            if l3 == line and c3 == col then break end
            line, col = l3, c3
          end
          break
        end
      end
    end
  end

  line, col = sanitize_normal_position(d, line, col)
  return motion(line, col)
end

local function move_e()
  local d = doc()
  if not d then return end
  local line, col = d:get_selection()

  for _ = 1, effective_count() do
    local klass = char_class(d:get_char(line, col))

    while klass == "space" do
      local l2, c2 = translate.next_char(d, line, col)
      if l2 == line and c2 == col then break end
      line, col = l2, c2
      klass = char_class(d:get_char(line, col))
    end

    while true do
      local l2, c2 = translate.next_char(d, line, col)
      if l2 == line and c2 == col then break end
      local next_class = char_class(d:get_char(l2, c2))
      if next_class ~= klass then break end
      line, col = l2, c2
    end
  end

  line, col = sanitize_normal_position(d, line, col)
  return motion(line, col, { inclusive = true })
end

local function move_b()
  local d = doc()
  if not d then return end
  local line, col = d:get_selection()

  for _ = 1, effective_count() do
    line, col = translate.previous_char(d, line, col)

    while char_class(d:get_char(line, col)) == "space" do
      local l2, c2 = translate.previous_char(d, line, col)
      if l2 == line and c2 == col then break end
      line, col = l2, c2
    end

    local klass = char_class(d:get_char(line, col))
    while true do
      local l2, c2 = translate.previous_char(d, line, col)
      if l2 == line and c2 == col then break end
      if char_class(d:get_char(l2, c2)) ~= klass then break end
      line, col = l2, c2
    end
  end

  line, col = sanitize_normal_position(d, line, col)
  return motion(line, col)
end

local function move_ge()
  local d = doc()
  if not d then return end
  local line, col = d:get_selection()

  for _ = 1, effective_count() do
    line, col = translate.previous_char(d, line, col)

    while char_class(d:get_char(line, col)) == "space" do
      local l2, c2 = translate.previous_char(d, line, col)
      if l2 == line and c2 == col then break end
      line, col = l2, c2
    end

    local klass = char_class(d:get_char(line, col))
    while true do
      local l2, c2 = translate.previous_char(d, line, col)
      if l2 == line and c2 == col then break end
      if char_class(d:get_char(l2, c2)) ~= klass then break end
      line, col = l2, c2
    end

    while true do
      local l2, c2 = translate.next_char(d, line, col)
      if l2 == line and c2 == col then break end
      if char_class(d:get_char(l2, c2)) ~= klass then break end
      line, col = l2, c2
    end
  end

  line, col = sanitize_normal_position(d, line, col)
  return motion(line, col, { inclusive = true })
end

local function move_match_bracket()
  local d = doc()
  if not d then return end

  local line, col = d:get_selection()
  local ch = d:get_char(line, col)
  local match = ({
    ["("] = ")",
    [")"] = "(",
    ["["] = "]",
    ["]"] = "[",
    ["{"] = "}",
    ["}"] = "{",
  })[ch]

  if not match then return end

  local dir = ({ ["("] = 1, ["["] = 1, ["{"] = 1 })[ch] and 1 or -1
  local depth = 0

  if dir == 1 then
    for l = line, #d.lines do
      local text = line_text(d, l)
      local start_col = (l == line) and col or 1
      for j = start_col, #text do
        local c = text:sub(j, j)
        if c == ch then depth = depth + 1 end
        if c == match then depth = depth - 1 end
        if depth == 0 then
          l, j = sanitize_normal_position(d, l, j)
          return motion(l, j)
        end
      end
    end
  else
    for l = line, 1, -1 do
      local text = line_text(d, l)
      local start_col = (l == line) and col or #text
      for j = start_col, 1, -1 do
        local c = text:sub(j, j)
        if c == ch then depth = depth + 1 end
        if c == match then depth = depth - 1 end
        if depth == 0 then
          l, j = sanitize_normal_position(d, l, j)
          return motion(l, j)
        end
      end
    end
  end
end

local function move_char_find(kind, target)
  local d = doc()
  if not d or not target or target == "" then return end

  local line, col = d:get_selection()
  local text = line_text(d, line)
  local found = 0

  if kind == "f" or kind == "t" then
    for i = col + 1, #text do
      if text:sub(i, i) == target then
        found = found + 1
        if found >= effective_count() then
          local c = (kind == "t") and math.max(i - 1, 1) or i
          line, c = sanitize_normal_position(d, line, c)
          return motion(line, c, { inclusive = (kind == "f") })
        end
      end
    end
  else
    for i = col - 1, 1, -1 do
      if text:sub(i, i) == target then
        found = found + 1
        if found >= effective_count() then
          local c = (kind == "T") and math.min(i + 1, line_normal_end_col(d, line)) or i
          line, c = sanitize_normal_position(d, line, c)
          return motion(line, c, { inclusive = (kind == "F") })
        end
      end
    end
  end
end

local function eval_motion(ch)
  if ch == "h" then return move_h() end
  if ch == "j" then return move_j() end
  if ch == "k" then return move_k() end
  if ch == "l" then return move_l() end
  if ch == "0" then return move_0() end
  if ch == "^" then return move_caret() end
  if ch == "$" then return move_dollar() end
  if ch == "w" then
    if vim.pending_op == "change" then
      return move_e()
    end
    return move_w()
  end
  if ch == "e" then return move_e() end
  if ch == "b" then return move_b() end
  if ch == "{" then return move_block_prev() end
  if ch == "}" then return move_block_next() end
  if ch == "G" then return move_G() end
  if ch == "%" then return move_match_bracket() end
end

-- ---------------------------------------------------------------------------
-- Search
-- ---------------------------------------------------------------------------

local function search_find_backward(d, line, col, text, opt)
  opt = opt or {}
  local patt = text
  local plain = not opt.pattern

  if opt.no_case and plain then
    patt = patt:lower()
  end

  local function find_last_in_line(s, limit)
    local source = s
    if opt.no_case then
      source = source:lower()
    end

    local init = 1
    local best_s, best_e

    while true do
      local s1, e1 = source:find(patt, init, plain)
      if not s1 or s1 >= limit then break end
      best_s, best_e = s1, e1 + 1
      init = s1 + 1
    end

    return best_s, best_e
  end

  for l = line, 1, -1 do
    local limit = (l == line) and col or math.huge
    local s1, e1 = find_last_in_line(line_text(d, l), limit)
    if s1 then
      return l, s1, l, e1
    end
  end

  if opt.wrap then
    for l = #d.lines, line, -1 do
      local limit = (l == line) and col or math.huge
      local s1, e1 = find_last_in_line(line_text(d, l), limit)
      if s1 then
        return l, s1, l, e1
      end
    end
  end
end

local function perform_search(forward, text, opt)
  local d = doc()
  if not d or not text or text == "" then return end

  local line, col = d:get_selection()
  local rl, rc

  if forward then
    local sl, sc = d:position_offset(line, col, 1)
    rl, rc = search.find(d, sl, sc, text, opt)
  else
    rl, rc = search_find_backward(d, line, col, text, opt)
  end

  if rl then
    set_cursor(d, rl, rc, false)
    vim.last_search = {
      text = text,
      forward = forward,
      pattern = opt and opt.pattern or false,
      no_case = opt and opt.no_case or false,
    }
  else
    core.log("Pattern not found: %s", text)
  end
end

local function repeat_search(same_direction)
  local s = vim.last_search
  if not s then return true end

  local forward = same_direction and s.forward or not s.forward
  perform_search(forward, s.text, {
    wrap = true,
    pattern = s.pattern,
    no_case = s.no_case,
  })
  return true
end

local function search_current_word(forward)
  local d = doc()
  if not d then return true end

  local line, col = d:get_selection()
  if char_class(d:get_char(line, col)) ~= "word" then
    return true
  end

  local sl, sc = translate.start_of_word(d, line, col)
  local el, ec = translate.end_of_word(d, line, col)
  local l2, c2 = d:position_offset(el, ec, 1)
  local word = d:get_text(sl, sc, l2, c2)
  perform_search(forward, word, { wrap = true, pattern = false, no_case = false })
  return true
end

-- ---------------------------------------------------------------------------
-- Operators
-- ---------------------------------------------------------------------------

local function linewise_end(d, last)
  if last < #d.lines then
    return last + 1, 1
  end
  return last, line_insert_end_col(d, last)
end

local function apply_operator_to_motion(op, m)
  local d = doc()
  if not d or not m then return end

  local line, col = d:get_selection()

  if m.linewise then
    local first = math.min(line, m.line)
    local last = math.max(line, m.line)
    local end_line, end_col = linewise_end(d, last)
    local text = d:get_text(first, 1, end_line, end_col)

    if op == "delete" or op == "change" then
      d:remove(first, 1, end_line, end_col)
      system.set_clipboard(text)
      set_cursor(d, math.min(first, #d.lines), 1, false)
      if op == "change" then enter_insert() end
    elseif op == "yank" then
      system.set_clipboard(text)
      set_cursor(d, first, 1, false)
    end
    return
  end

  local l1, c1 = line, col
  local l2, c2 = m.line, m.col

  if m.inclusive then
    l2, c2 = d:position_offset(l2, c2, 1)
  end

  l1, c1, l2, c2 = sort_positions(l1, c1, l2, c2)

  if op == "delete" or op == "change" then
    local text = d:get_text(l1, c1, l2, c2)
    d:remove(l1, c1, l2, c2)
    system.set_clipboard(text)
    set_cursor(d, l1, c1, false)
    if op == "change" then enter_insert() end
  elseif op == "yank" then
    local text = d:get_text(l1, c1, l2, c2)
    system.set_clipboard(text)
    set_cursor(d, l1, c1, false)
  end
end

local function apply_line_operator(op, count)
  local d = doc()
  if not d then return end

  local line = d:get_selection()
  local n = math.max(1, count or 1)
  local last = math.min(line + n - 1, #d.lines)
  local end_line, end_col = linewise_end(d, last)
  local text = d:get_text(line, 1, end_line, end_col)

  if op == "delete" or op == "change" then
    d:remove(line, 1, end_line, end_col)
    system.set_clipboard(text)
    set_cursor(d, math.min(line, #d.lines), 1, false)
    if op == "change" then enter_insert() end
  elseif op == "yank" then
    system.set_clipboard(text)
    set_cursor(d, line, 1, false)
  end
end

-- ---------------------------------------------------------------------------
-- Visual mode helpers
-- ---------------------------------------------------------------------------

local function update_visual_selection(m)
  local d = doc()
  if not d or not m then return end

  local a_line, a_col = d:get_selection()
  if vim.mode == "visual_line" then
    d:set_selection(a_line, 1, m.line, line_insert_end_col(d, m.line))
  else
    d:set_selection(a_line, a_col, m.line, m.col)
  end
end

local function swap_visual_ends()
  local d = doc()
  if not d then return end
  local l1, c1, l2, c2 = d:get_selection()
  d:set_selection(l2, c2, l1, c1)
end

local function get_visual_text()
  local d = doc()
  if not d then return "" end

  local l1, c1, l2, c2 = d:get_selection(true)

  if vim.mode == "visual_line" then
    local end_line, end_col = linewise_end(d, l2)
    return d:get_text(l1, 1, end_line, end_col)
  end

  l2, c2 = d:position_offset(l2, c2, 1)
  return d:get_text(l1, c1, l2, c2)
end

local function delete_visual()
  local d = doc()
  if not d then return "" end

  local l1, c1, l2, c2 = d:get_selection(true)

  if vim.mode == "visual_line" then
    local end_line, end_col = linewise_end(d, l2)
    local text = d:get_text(l1, 1, end_line, end_col)
    d:remove(l1, 1, end_line, end_col)
    set_cursor(d, math.min(l1, #d.lines), 1, false)
    return text
  end

  l2, c2 = d:position_offset(l2, c2, 1)
  local text = d:get_text(l1, c1, l2, c2)
  d:remove(l1, c1, l2, c2)
  set_cursor(d, l1, c1, false)
  return text
end

-- ---------------------------------------------------------------------------
-- Insert helpers
-- ---------------------------------------------------------------------------

local function insert_at(kind)
  local d = doc()
  if not d then return end

  local line, col = d:get_selection()

  if kind == "i" then
    -- no-op
  elseif kind == "a" then
    col = math.min(col + 1, line_insert_end_col(d, line))
  elseif kind == "I" then
    col = first_nonblank_col(d, line)
  elseif kind == "A" then
    col = line_insert_end_col(d, line)
  elseif kind == "o" then
    local indent = line_text(d, line):match("^(%s*)") or ""
    d:insert(line, line_insert_end_col(d, line), "\n" .. indent)
    line, col = line + 1, #indent + 1
  elseif kind == "O" then
    local indent = line_text(d, line):match("^(%s*)") or ""
    d:insert(line, 1, indent .. "\n")
    col = #indent + 1
  end

  set_cursor(d, line, col, true)
  enter_insert()
end

local function paste(text, before)
  local d = doc()
  if not d or not text or text == "" then return end

  local line, col = d:get_selection()
  local n = math.max(1, vim.count)

  if text:sub(-1) == "\n" then
    local insert_line = before and line or math.min(line + 1, #d.lines)
    for _ = 1, n do
      d:insert(insert_line, 1, text)
      if not before then
        insert_line = insert_line + 1
      end
    end
    set_cursor(d, insert_line, 1, false)
  else
    local insert_col = before and col or math.min(col + 1, line_insert_end_col(d, line))
    for _ = 1, n do
      d:insert(line, insert_col, text)
      insert_col = insert_col + #text
    end
    if before then
      set_cursor(d, line, col, false)
    else
      set_cursor(d, line, insert_col - 1, false)
    end
  end
end

local function substitute_chars()
  local d = doc()
  if not d then return true end

  local line, col = d:get_selection()
  local n = math.max(1, vim.count)
  local last = math.min(col + n - 1, line_normal_end_col(d, line))

  if last >= col then
    system.set_clipboard(d:get_text(line, col, line, last + 1))
    d:remove(line, col, line, last + 1)
    set_cursor(d, line, col, true)
    enter_insert()
  end

  clear_count()
  return true
end

-- ---------------------------------------------------------------------------
-- Commands
-- ---------------------------------------------------------------------------

local function vim_exec_command(text)
  local d = doc()
  if not d then return end

  if text:match("^%%s/") or text:match("^s/") then
    local pat, repl, flags = text:match("^%%?s/(.-)/(.-)/(%a*)")
    if pat then
      local count = 0
      d:replace(function(old)
        local new, n
        if flags:find("g") then
          new, n = old:gsub(pat, repl)
        else
          new, n = old:gsub(pat, repl, 1)
        end
        count = count + n
        return new, n
      end)
      core.log("Substituted %d occurrence(s)", count)
    end
    return
  end

  if text == "w" or text == "write" then
    command.perform("doc:save")
    return
  end

  if text == "q" or text == "quit" or text == "q!" then
    command.perform("root:close")
    return
  end

  if text == "wq" then
    command.perform("doc:save")
    command.perform("root:close")
    return
  end

  local num = tonumber(text)
  if num then
    set_cursor(d, num, 1, false)
    local view = dv()
    if view and view.scroll_to_line then
      view:scroll_to_line(num, false, true)
    end
    return
  end

  core.log("Unknown vim command: %s", text)
end

-- ---------------------------------------------------------------------------
-- Dispatch helpers
-- ---------------------------------------------------------------------------

local function consume_motion(m)
  local d = doc()
  if not d or not m then return true end

  if vim.mode == "visual" or vim.mode == "visual_line" then
    update_visual_selection(m)
  else
    set_cursor(d, m.line, m.col, false)
  end

  clear_count()
  update_status_mode()
  return true
end

local function handle_pending_text(ch)
  if vim.pending_key == "g" then
    vim.pending_key = nil
    if ch == "g" then
      return consume_motion(move_gg())
    elseif ch == "e" then
      return consume_motion(move_ge())
    end
    update_status_mode()
    return true
  end

  if vim.pending_key == "f" or vim.pending_key == "F"
      or vim.pending_key == "t" or vim.pending_key == "T" then
    local kind = vim.pending_key
    vim.pending_key = nil
    vim.last_f = { key = kind, char = ch }
    update_status_mode()
    return consume_motion(move_char_find(kind, ch))
  end

  if vim.pending_key == "r" then
    local d = doc()
    vim.pending_key = nil
    if not d then
      update_status_mode()
      return true
    end

    local line, col = d:get_selection()
    local n = math.max(1, vim.count)
    local last = math.min(col + n - 1, line_normal_end_col(d, line))
    if last >= col then
      d:remove(line, col, line, last + 1)
      d:insert(line, col, string.rep(ch, n))
      set_cursor(d, line, col, false)
    end
    clear_count()
    update_status_mode()
    return true
  end
end

-- ---------------------------------------------------------------------------
-- Printable Vim input (textinput)
-- ---------------------------------------------------------------------------

local function handle_vim_text(ch)
  local d = doc()
  if not d or not ch or ch == "" then
    return false
  end

  if vim.pending_key then
    return handle_pending_text(ch)
  end

  if ch == ":" then
    enter_command_prompt(":", function(text)
      vim_exec_command(text)
    end)
    return true
  end

  if ch == "/" then
    enter_command_prompt("Find", function(text)
      perform_search(true, text, { wrap = true, pattern = false, no_case = false })
    end)
    return true
  end

  if ch == "?" then
    enter_command_prompt("Find Backward", function(text)
      perform_search(false, text, { wrap = true, pattern = false, no_case = false })
    end)
    return true
  end

  if ch == "n" then
    return repeat_search(true)
  end

  if ch == "N" then
    return repeat_search(false)
  end

  if ch == "*" then
    return search_current_word(true)
  end

  if ch == "#" then
    return search_current_word(false)
  end

  if ch == ";" and vim.last_f then
    return consume_motion(move_char_find(vim.last_f.key, vim.last_f.char))
  end

  if ch == "," and vim.last_f then
    local rev = ({ f = "F", F = "f", t = "T", T = "t" })[vim.last_f.key]
    return consume_motion(move_char_find(rev, vim.last_f.char))
  end

  if ch == "g" then
    vim.pending_key = "g"
    update_status_mode()
    return true
  end

  if ch == "f" or ch == "F" or ch == "t" or ch == "T" then
    vim.pending_key = ch
    update_status_mode()
    return true
  end

  if ch == "r" then
    vim.pending_key = "r"
    update_status_mode()
    return true
  end

  if ch:match("^[1-9]$") or (ch == "0" and vim.count > 0) then
    vim.count_str = vim.count_str .. ch
    vim.count = tonumber(vim.count_str) or 0
    update_status_mode()
    return true
  end

  if vim.mode == "normal" and ch == "v" then
    enter_visual(false)
    return true
  end

  if vim.mode == "normal" and ch == "V" then
    enter_visual(true)
    return true
  end

  if vim.mode == "visual" or vim.mode == "visual_line" then
    if ch == "o" then
      swap_visual_ends()
      return true
    end

    if ch == "d" or ch == "x" then
      system.set_clipboard(delete_visual())
      enter_normal(false)
      return true
    end

    if ch == "y" then
      system.set_clipboard(get_visual_text())
      enter_normal(false)
      return true
    end

    if ch == "c" or ch == "s" then
      system.set_clipboard(delete_visual())
      enter_insert()
      return true
    end

    if ch == "p" or ch == "P" then
      local text = system.get_clipboard()
      if text then
        delete_visual()
        paste(text, ch == "P")
      end
      enter_normal(false)
      return true
    end

    local m = eval_motion(ch)
    if m then
      return consume_motion(m)
    end

    return true
  end

  if vim.pending_op then
    local op = vim.pending_op

    if (op == "delete" and ch == "d")
        or (op == "yank" and ch == "y")
        or (op == "change" and ch == "c") then
      local total = (vim.pending_op_count or 1) * ((vim.count > 0) and vim.count or 1)
      apply_line_operator(op, total)
      clear_count()
      clear_pending()
      update_status_mode()
      return true
    end

    local m = eval_motion(ch)
    if m then
      apply_operator_to_motion(op, m)
      clear_count()
      clear_pending()
      update_status_mode()
      return true
    end

    clear_pending()
    update_status_mode()
    return true
  end

  if ch == "u" then
    d:undo()
    return true
  end

  if ch == "p" then
    paste(system.get_clipboard(), false)
    clear_count()
    update_status_mode()
    return true
  end

  if ch == "P" then
    paste(system.get_clipboard(), true)
    clear_count()
    update_status_mode()
    return true
  end

  if ch == "x" then
    local line, col = d:get_selection()
    local n = math.max(1, vim.count)
    local last = math.min(col + n - 1, line_normal_end_col(d, line))
    if last >= col then
      system.set_clipboard(d:get_text(line, col, line, last + 1))
      d:remove(line, col, line, last + 1)
      set_cursor(d, line, col, false)
    end
    clear_count()
    update_status_mode()
    return true
  end

  if ch == "X" then
    local line, col = d:get_selection()
    local n = math.max(1, vim.count)
    local start_col = math.max(col - n, 1)
    if col > 1 then
      system.set_clipboard(d:get_text(line, start_col, line, col))
      d:remove(line, start_col, line, col)
      set_cursor(d, line, start_col, false)
    end
    clear_count()
    update_status_mode()
    return true
  end

  if ch == "s" then
    return substitute_chars()
  end

  if ch == "D" then
    apply_operator_to_motion("delete", move_dollar())
    return true
  end

  if ch == "C" then
    apply_operator_to_motion("change", move_dollar())
    return true
  end

  if ch == "Y" then
    apply_line_operator("yank", (vim.count > 0) and vim.count or 1)
    clear_count()
    update_status_mode()
    return true
  end

  if ch == "J" then
    local line = d:get_selection()
    local n = math.max(1, vim.count)
    for _ = 1, n do
      if line < #d.lines then
        local this = line_text(d, line):gsub("\n$", "")
        local nxt = line_text(d, line + 1):gsub("^%s+", " ")
        d:remove(line, 1, line + 1, line_insert_end_col(d, line + 1))
        d:insert(line, 1, this .. nxt)
        set_cursor(d, line, math.min(#this + 1, line_normal_end_col(d, line)), false)
      end
    end
    clear_count()
    update_status_mode()
    return true
  end

  if ch == "~" then
    local line, col = d:get_selection()
    local c = d:get_char(line, col)
    if c and c:match("%a") then
      local new_c = c:match("%l") and c:upper() or c:lower()
      d:remove(line, col, line, col + 1)
      d:insert(line, col, new_c)
      set_cursor(d, line, math.min(col + 1, line_normal_end_col(d, line)), false)
    end
    return true
  end

  if ch == "." then
    local text = system.get_clipboard()
    if text then
      paste(text, false)
    end
    return true
  end

  if ch == "d" or ch == "y" or ch == "c" then
    vim.pending_op = ({ d = "delete", y = "yank", c = "change" })[ch]
    vim.pending_op_count = (vim.count > 0) and vim.count or 1
    clear_count()
    update_status_mode()
    return true
  end

  if ch == "i" then
    insert_at("i"); return true
  end
  if ch == "a" then
    insert_at("a"); return true
  end
  if ch == "I" then
    insert_at("I"); return true
  end
  if ch == "A" then
    insert_at("A"); return true
  end
  if ch == "o" then
    insert_at("o"); return true
  end
  if ch == "O" then
    insert_at("O"); return true
  end
  if ch == "R" then
    enter_insert(); return true
  end

  local m = eval_motion(ch)
  if m then
    return consume_motion(m)
  end

  return true
end

-- ---------------------------------------------------------------------------
-- Control keys (keypressed)
-- ---------------------------------------------------------------------------

local function handle_vim_key(key)
  local d = doc()
  if not d then
    return false
  end

  if key == "escape" then
    if vim.mode == "insert" then
      enter_normal(true)
    else
      enter_normal(false)
    end
    return true
  end

  if vim.mode ~= "insert" and key == "r" and keymap.modkeys.ctrl then
    d:redo()
    return true
  end

  return false
end

-- ---------------------------------------------------------------------------
-- Event interception
-- ---------------------------------------------------------------------------

if not core.__vim_base_on_event then
  core.__vim_base_on_event = core.on_event
end

core.on_event = function(type, ...)
  if is_command_input_active() then
    return core.__vim_base_on_event(type, ...)
  end

  if not editor_has_focus() then
    return core.__vim_base_on_event(type, ...)
  end

  if type == "keypressed" then
    local key = ...
    remember_doc_view(core.active_view)

    local handled = handle_vim_key(key)
    if handled then
      return true
    end

    return core.__vim_base_on_event(type, ...)
  end

  if type == "textinput" then
    local ch = ...

    if vim.mode ~= "insert" then
      local handled = handle_vim_text(ch)
      if handled then
        return true
      end
    end

    return core.__vim_base_on_event(type, ...)
  end

  return core.__vim_base_on_event(type, ...)
end

-- ---------------------------------------------------------------------------
-- Text input safety net
-- ---------------------------------------------------------------------------

if not core.root_view.__vim_base_on_text_input then
  core.root_view.__vim_base_on_text_input = core.root_view.on_text_input
end

core.root_view.on_text_input = function(self, ...)
  if is_command_input_active() or vim.mode == "insert" then
    return self.__vim_base_on_text_input(self, ...)
  end
end

-- ---------------------------------------------------------------------------
-- Init
-- ---------------------------------------------------------------------------

update_status_mode()
core.log_quiet("Vim mode plugin loaded")
