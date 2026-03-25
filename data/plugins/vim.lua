-- modkey: vim-style modal editing for lite
-- Provides Normal, Insert, Visual, Visual Line, and Command modes.

local core = require "core"
local command = require "core.command"
local keymap = require "core.keymap"
local config = require "core.config"
local style = require "core.style"
local common = require "core.common"
local translate = require "core.doc.translate"
local DocView = require "core.docview"
local StatusView = require "core.statusview"
local RootView = require "core.rootview"

-- ---------------------------------------------------------------------------
-- State
-- ---------------------------------------------------------------------------

local vim = {
  mode = "normal",  -- normal | insert | visual | visual_line
  count = 0,        -- accumulated count prefix (e.g. 3 in "3w")
  count_str = "",
  pending_op = nil, -- "delete" | "yank" | "change"
  last_f = nil,     -- { key=, char= } for ; and ,
}

local command_prompt_active = false

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

local function dv()
  local v = core.active_view
  if v:is(DocView) then return v end
end

local function doc()
  local v = dv()
  return v and v.doc
end

local function is_word_char(ch)
  return ch and ch:match("[%w_]")
end

local function clamp_col(d, line, col)
  return d:sanitize_position(line, col)
end

-- Move cursor, collapsing selection
local function cursor(d, line, col)
  d = d or doc()
  if not d then return end
  line, col = d:sanitize_position(line, col)
  d:set_selection(line, col)
end

-- Apply a translate function, optionally repeating count times
local function apply_motion(fn, view)
  local d = doc()
  if not d then return 1, 1 end
  local line, col = d:get_selection()
  local n = math.max(1, vim.count)
  for i = 1, n do
    if fn == translate.next_line or fn == translate.previous_line
        or fn == translate.next_page or fn == translate.previous_page then
      line, col = fn(d, line, col, view or dv())
    else
      line, col = fn(d, line, col)
    end
    if not line then break end
  end
  return d:sanitize_position(line or 1, col or 1)
end

-- Custom w motion: move to start of next word
local function motion_word_forward()
  local d = doc()
  if not d then return 1, 1 end
  local line, col = d:get_selection()
  local n = math.max(1, vim.count)
  for _ = 1, n do
    local text = d.lines[line]
    if not text then return d:sanitize_position(line, col) end
    local i = col
    while i <= #text and is_word_char(text:sub(i, i)) do
      i = i + 1
    end
    while i <= #text and text:sub(i, i):match("%s") do
      i = i + 1
    end
    if i <= #text then
      col = i
    else
      if line < #d.lines then
        line = line + 1
        col = 1
      end
    end
  end
  return d:sanitize_position(line, col)
end

-- Custom e motion: move to end of current/next word
local function motion_word_end()
  local d = doc()
  if not d then return 1, 1 end
  local line, col = d:get_selection()
  local n = math.max(1, vim.count)
  for _ = 1, n do
    local text = d.lines[line]
    if not text then return d:sanitize_position(line, col) end
    local i = col
    if i <= #text and is_word_char(text:sub(i, i)) then
      while i <= #text and is_word_char(text:sub(i, i)) do
        i = i + 1
      end
      col = math.max(i - 1, col)
    else
      while i <= #text and not is_word_char(text:sub(i, i)) do
        i = i + 1
      end
      if i <= #text then
        while i <= #text and is_word_char(text:sub(i, i)) do
          i = i + 1
        end
        col = i - 1
      else
        if line < #d.lines then
          line = line + 1
          col = 1
        end
      end
    end
  end
  return d:sanitize_position(line, col)
end

-- Custom ge motion: move to end of previous word
local function motion_word_end_backward()
  local d = doc()
  if not d then return 1, 1 end
  local line, col = d:get_selection()
  local n = math.max(1, vim.count)
  for _ = 1, n do
    local i = col - 1
    local text = d.lines[line]
    while i >= 1 and not is_word_char(text:sub(i, i)) do
      i = i - 1
    end
    while i >= 1 and is_word_char(text:sub(i, i)) do
      i = i - 1
    end
    col = i + 1
    if col < 1 then
      if line > 1 then
        line = line - 1
        text = d.lines[line]
        i = #text
        while i >= 1 and not is_word_char(text:sub(i, i)) do
          i = i - 1
        end
        while i >= 1 and is_word_char(text:sub(i, i)) do
          i = i - 1
        end
        col = i + 1
      else
        col = 1
      end
    end
  end
  return d:sanitize_position(line, col)
end

-- Eval a motion key to (line, col)
local function eval_motion(key)
  local d = doc()
  local v = dv()
  if not d or not v then return end

  -- standard translate functions
  local map = {
    h = translate.previous_char,
    l = translate.next_char,
    j = translate.next_line,
    k = translate.previous_line,
    b = translate.previous_word_start,
    ["0"] = translate.start_of_line,
    ["$"] = translate.end_of_line,
    ["{"] = translate.previous_block_start,
    ["}"] = translate.next_block_end,
    gg = translate.start_of_doc,
    G = translate.end_of_doc,
  }

  -- motions that need special handling
  if key == "w" then
    if vim.pending_op == "change" then
      -- cw is treated as ce
      return apply_motion(translate.next_word_end, v)
    end
    return motion_word_forward()
  elseif key == "e" then
    return motion_word_end()
  elseif key == "ge" then
    return motion_word_end_backward()
  elseif key == "f" or key == "F" or key == "t" or key == "T" then
    -- these require a follow-up key; handled by pending_key
    return
  elseif map[key] then
    return apply_motion(map[key], v)
  end
end

-- f/F/t/T character search
local function motion_char_search(key, ch)
  local d = doc()
  if not d or not ch then return end
  local line, col = d:get_selection()
  local text = d.lines[line] or ""
  local n = math.max(1, vim.count)
  local found = 0

  if key == "f" or key == "t" then
    for i = col + 1, #text do
      if text:sub(i, i) == ch then
        found = found + 1
        if found >= n then
          col = (key == "t") and math.max(i - 1, 1) or i
          break
        end
      end
    end
  else -- F or T
    for i = col - 1, 1, -1 do
      if text:sub(i, i) == ch then
        found = found + 1
        if found >= n then
          col = (key == "T") and math.min(i + 1, #text) or i
          break
        end
      end
    end
  end
  return d:sanitize_position(line, col)
end

-- % bracket matching
local function motion_match_bracket()
  local d = doc()
  if not d then return end
  local line, col = d:get_selection()
  local ch = d:get_char(line, col)
  local pairs_map = {
    ["("] = ")",
    [")"] = "(",
    ["["] = "]",
    ["]"] = "[",
    ["{"] = "}",
    ["}"] = "{"
  }
  local match = pairs_map[ch]
  if not match then return end

  local dir = ({ ["("] = 1, ["["] = 1, ["{"] = 1 })[ch] and 1 or -1
  local depth = 0
  local text = d.lines[line]

  if dir == 1 then
    for i = col, #text * #d.lines do -- search forward
      local l2 = line
      local t = d.lines[l2]
      if not t then break end
      for j = (l2 == line) and col or 1, #t do
        local c = t:sub(j, j)
        if c == ch then
          depth = depth + 1
        elseif c == match then
          depth = depth - 1
        end
        if depth == 0 then return l2, j end
      end
      line = line + 1
      col = 1
    end
  else
    for i = col, 1, -1 do -- search backward
      local l2 = line
      local t = d.lines[l2]
      if not t then break end
      for j = (l2 == line) and col or #t, 1, -1 do
        local c = t:sub(j, j)
        if c == ch then
          depth = depth + 1
        elseif c == match then
          depth = depth - 1
        end
        if depth == 0 then return l2, j end
      end
      line = line - 1
      if line < 1 then break end
      col = #d.lines[line]
    end
  end
end

-- ---------------------------------------------------------------------------
-- Update Status on StatusView
-- ---------------------------------------------------------------------------

local mode_colors = {
  normal      = { common.color "#519fdf" },
  insert      = { common.color "#6aaf6a" },
  visual      = { common.color "#d4a054" },
  visual_line = { common.color "#d4a054" },
}

local mode_labels = {
  normal      = " NORMAL ",
  insert      = " INSERT ",
  visual      = " VISUAL ",
  visual_line = " V-LINE ",
}

local function update_status_mode()
  local color = mode_colors[vim.mode] or style.text
  local label = mode_labels[vim.mode] or (" " .. vim.mode:upper() .. " ")

  local left = {
    color, style.font, label
  }

  if vim.pending_op then
    table.insert(left, style.dim)
    table.insert(left, style.font)
    table.insert(left, StatusView.separator2)
    table.insert(left, style.text)
    table.insert(left, "-- " .. vim.pending_op:upper() .. " --")
  end

  core.status_view:set_extra_items(left, nil)
end

-- ---------------------------------------------------------------------------
-- Mode management
-- ---------------------------------------------------------------------------

local function set_mode(m)
  vim.mode = m
  vim.pending_op = nil
  vim.count = 0
  vim.count_str = ""
  update_status_mode()
  core.redraw = true
end

local function enter_normal()
  set_mode("normal")
  -- collapse selection to cursor (vim doesn't keep selection in normal mode)
  local d = doc()
  if d then
    local line, col = d:get_selection()
    d:set_selection(line, col)
  end
end

local function enter_insert()
  set_mode("insert")
end

local function enter_visual(line_mode)
  set_mode(line_mode and "visual_line" or "visual")
end

local function enter_command()
  command_prompt_active = true
  core.command_view:enter(":", function(text)
    command_prompt_active = false
    vim_exec_command(text)
    enter_normal()
  end, nil, function()
    command_prompt_active = false
    enter_normal()
  end)
end

-- ---------------------------------------------------------------------------
-- Operators
-- ---------------------------------------------------------------------------

local get_range
local sort_positions

-- Get text range for an operator + motion
function get_range(motion_line, motion_col)
  local d = doc()
  local line, col = d:get_selection()
  return sort_positions(line, col, motion_line, motion_col)
end

function sort_positions(l1, c1, l2, c2)
  if l1 > l2 or (l1 == l2 and c1 > c2) then
    return l2, c2, l1, c1
  end
  return l1, c1, l2, c2
end

-- Delete text in range, return deleted text
local function delete_range(d, l1, c1, l2, c2)
  local text = d:get_text(l1, c1, l2, c2)
  d:remove(l1, c1, l2, c2)
  cursor(d, l1, c1)
  return text
end

-- Apply operator to a motion result
local function apply_operator(op, ml, mc)
  local d = doc()
  if not d then return end
  local line, col = d:get_selection()
  local l1, c1, l2, c2 = sort_positions(line, col, ml, mc)

  if op == "delete" then
    local text = delete_range(d, l1, c1, l2, c2)
    system.set_clipboard(text)
  elseif op == "yank" then
    local text = d:get_text(l1, c1, l2, c2)
    system.set_clipboard(text)
    cursor(d, l1, l2 == l1 and c1 or c2)
  elseif op == "change" then
    local text = delete_range(d, l1, c1, l2, c2)
    system.set_clipboard(text)
    enter_insert()
  end
end

-- Line-based operators (dd, yy, cc)
local function apply_line_operator(op)
  local d = doc()
  if not d then return end
  local line, col = d:get_selection()
  local n = math.max(1, vim.count)
  local last = math.min(line + n - 1, #d.lines)
  local last_text = d.lines[last]
  local end_col = #last_text + 1
  local has_newline = last_text:sub(-1) == "\n"
  if not has_newline and last < #d.lines then
    end_col = 1 -- include newline from next line
    last = last + 1
  end

  if op == "delete" then
    local text = d:get_text(line, 1, last, math.huge)
    d:remove(line, 1, last, math.min(end_col, #d.lines[last] + 1))
    system.set_clipboard(text)
    cursor(d, math.min(line, #d.lines), 1)
  elseif op == "yank" then
    local text = d:get_text(line, 1, last, math.huge)
    system.set_clipboard(text)
    cursor(d, line, 1)
  elseif op == "change" then
    local text = d:get_text(line, 1, last, math.huge)
    d:remove(line, 1, last, math.min(end_col, #d.lines[last] + 1))
    system.set_clipboard(text)
    cursor(d, line, 1)
    enter_insert()
  end
end

-- ---------------------------------------------------------------------------
-- Visual mode selection management
-- ---------------------------------------------------------------------------

local function update_visual_selection(ml, mc)
  local d = doc()
  if not d then return end
  if vim.mode == "visual_line" then
    -- expand to full lines
    local _, _, line2, col2 = d:get_selection()
    d:set_selection(ml, 1, mc, math.huge)
  else
    local line, col = d:get_selection()
    d:set_selection(line, col, ml, mc)
  end
end

local function get_visual_text()
  local d = doc()
  if not d then return "" end
  local l1, c1, l2, c2, swap = d:get_selection(true)
  if vim.mode == "visual_line" then
    l1, c1, l2, c2 = l1, 1, l2, #d.lines[l2]
  end
  return d:get_text(l1, c1, l2, c2 + 1)
end

local function delete_visual()
  local d = doc()
  if not d then return "" end
  local l1, c1, l2, c2 = d:get_selection(true)
  if vim.mode == "visual_line" then
    local last = l2
    if last < #d.lines then
      last = last + 1
      c2 = 1
    else
      c2 = #d.lines[l2] + 1
    end
    local text = d:get_text(l1, 1, l2, math.huge)
    d:remove(l1, 1, last, 1)
    cursor(d, math.min(l1, #d.lines), 1)
    return text
  else
    c2 = c2 + 1
    local text = d:get_text(l1, c1, l2, c2)
    d:remove(l1, c1, l2, c2)
    cursor(d, l1, c1)
    return text
  end
end

-- ---------------------------------------------------------------------------
-- Insert mode helpers
-- ---------------------------------------------------------------------------

local function insert_at(mode)
  local d = doc()
  if not d then return end
  local line, col = d:get_selection()
  local text = d.lines[line] or ""

  if mode == "i" then
    -- insert before cursor (already correct position)
  elseif mode == "a" then
    if col < #text then
      cursor(d, line, col + 1)
    end
  elseif mode == "I" then
    local first = text:find("%S") or 1
    cursor(d, line, first)
  elseif mode == "A" then
    local end_col = #text
    if text:sub(-1) == "\n" then end_col = end_col - 1 end
    cursor(d, line, end_col + 1)
  elseif mode == "o" then
    local indent = text:match("^(%s*)")
    local end_col = #text
    if text:sub(-1) == "\n" then end_col = end_col - 1 end
    d:insert(line, end_col + 1, "\n" .. indent)
    cursor(d, line + 1, #indent + 1)
  elseif mode == "O" then
    local indent = text:match("^(%s*)")
    d:insert(line, 1, indent .. "\n")
    cursor(d, line, #indent + 1)
  end
  enter_insert()
end

-- ---------------------------------------------------------------------------
-- Vim command-line execution
-- ---------------------------------------------------------------------------

local vim_exec_command

function vim_exec_command(text)
  local d = doc()
  if not d then return end

  -- line range: %s/pattern/repl/flags  (substitute)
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

  -- :w  save
  if text == "w" or text == "write" then
    command.perform("doc:save")
    return
  end

  -- :q  close
  if text == "q" or text == "quit" then
    command.perform("root:close")
    return
  end

  -- :wq  save and close
  if text == "wq" then
    command.perform("doc:save")
    command.perform("root:close")
    return
  end

  -- :q!  force close
  if text == "q!" then
    -- close without saving: reset doc then close
    command.perform("root:close")
    return
  end

  -- :number  go to line
  local num = tonumber(text)
  if num then
    cursor(d, num, 1)
    local v = dv()
    if v then v:scroll_to_line(num, false, true) end
    return
  end

  core.log("Unknown vim command: %s", text)
end

-- ---------------------------------------------------------------------------
-- Key handling
-- ---------------------------------------------------------------------------

local pending_key = nil -- waiting for argument (f, F, t, T, g, etc.)

local function handle_key(key)
  core.log("vim key=%s mode=%s active=%s",
    tostring(key),
    tostring(vim.mode),
    core.active_view and core.active_view:get_name() or "nil")
  -- escape always returns to normal mode
  if key == "escape" then
    enter_normal()
    return true
  end

  -- while not in insert mode, swallow modified shortcuts unless you
  -- explicitly want to support them
  if vim.mode ~= "insert" and (keymap.modkeys.ctrl or keymap.modkeys.alt or keymap.modkeys.super) then
    return true
  end

  local d = doc()
  local v = dv()
  if not d or not v then return false end

  -- enter command mode
  if key == ":" then
    enter_command()
    return true
  end

  -- search integration
  if key == "/" then
    set_mode("command")
    core.command_view:enter("Find", function(text)
      set_mode("normal")
      local sl, sc = d:get_selection()
      local search = require "core.doc.search"
      local rl, rs, _, re = search.find(d, sl, sc + 1, text, { wrap = true })
      if rl then
        cursor(d, rl, rs)
      else
        core.log("Pattern not found: %s", text)
      end
    end, nil, function()
      set_mode("normal")
    end)
    return true
  end

  -- handle pending key argument (from g, f, F, t, T)
  if pending_key then
    local pk = pending_key
    pending_key = nil

    if pk == "g" then
      if key == "g" then
        local ml, mc = apply_motion(translate.start_of_doc, v)
        if vim.mode == "visual" or vim.mode == "visual_line" then
          update_visual_selection(ml, mc)
        else
          cursor(d, ml, mc)
        end
      end
    elseif pk == "f" or pk == "F" or pk == "t" or pk == "T" then
      vim.last_f = { key = pk, char = key }
      local ml, mc = motion_char_search(pk, key)
      if ml then
        if vim.mode == "visual" or vim.mode == "visual_line" then
          update_visual_selection(ml, mc)
        else
          cursor(d, ml, mc)
        end
      end
    end
    return true
  end

  -- repeat last f/F/t/T
  if key == ";" and vim.last_f then
    local ml, mc = motion_char_search(vim.last_f.key, vim.last_f.char)
    if ml then
      if vim.mode == "visual" or vim.mode == "visual_line" then
        update_visual_selection(ml, mc)
      else
        cursor(d, ml, mc)
      end
    end
    return true
  end

  if key == "," and vim.last_f then
    local rev = ({ f = "F", F = "f", t = "T", T = "t" })[vim.last_f.key]
    local ml, mc = motion_char_search(rev, vim.last_f.char)
    if ml then
      if vim.mode == "visual" or vim.mode == "visual_line" then
        update_visual_selection(ml, mc)
      else
        cursor(d, ml, mc)
      end
    end
    return true
  end

  -- g prefix: gg, ge
  if key == "g" then
    pending_key = "g"
    return true
  end

  -- f/F/t/T prefix: wait for character
  if key == "f" or key == "F" or key == "t" or key == "T" then
    pending_key = key
    return true
  end

  -- % bracket match
  if key == "%" then
    local ml, mc = motion_match_bracket()
    if ml then
      if vim.mode == "visual" or vim.mode == "visual_line" then
        update_visual_selection(ml, mc)
      else
        cursor(d, ml, mc)
      end
    end
    return true
  end

  -- count digits (1-9 start count, 0 is motion only if count > 0)
  if key:match("^[1-9]$") or (key == "0" and vim.count > 0) then
    vim.count_str = vim.count_str .. key
    vim.count = tonumber(vim.count_str)
    return true
  end

  -- visual mode
  if vim.mode == "normal" and key == "v" then
    enter_visual(false)
    return true
  end
  if vim.mode == "normal" and key == "V" then
    enter_visual(true)
    return true
  end

  -- exit visual to normal
  if (vim.mode == "visual" or vim.mode == "visual_line") and key == "escape" then
    enter_normal()
    return true
  end

  -- visual mode operators (d, y, c, x on selection)
  if (vim.mode == "visual" or vim.mode == "visual_line") then
    if key == "d" or key == "x" then
      local text = delete_visual()
      system.set_clipboard(text)
      enter_normal()
      return true
    end
    if key == "y" then
      local text = get_visual_text()
      system.set_clipboard(text)
      enter_normal()
      return true
    end
    if key == "c" or key == "s" then
      local text = delete_visual()
      system.set_clipboard(text)
      enter_insert()
      return true
    end
    if key == "p" or key == "P" then
      local text = system.get_clipboard()
      if text then
        local deleted = delete_visual()
        d:insert(text)
      end
      enter_normal()
      return true
    end
    -- visual motions: move selection end
    local ml, mc = eval_motion(key)
    if ml then
      update_visual_selection(ml, mc)
      return true
    end
    return true -- swallow unknown keys in visual mode
  end

  -- -- NORMAL MODE OPERATORS --

  -- operator pending state
  if vim.pending_op then
    local op = vim.pending_op
    local want_insert = (op == "change")

    -- double key for line operator (dd, yy, cc)
    if (op == "delete" and key == "d")
        or (op == "yank" and key == "y")
        or (op == "change" and key == "c") then
      apply_line_operator(op)
      vim.pending_op = nil
      vim.count = 0
      vim.count_str = ""
      update_status_mode()
      core.redraw = true
      return true
    end

    -- apply motion
    local ml, mc = eval_motion(key)
    if ml then
      apply_operator(op, ml, mc)
      vim.pending_op = nil
      vim.count = 0
      vim.count_str = ""
      if not want_insert then
        if vim.mode ~= "insert" then -- already in normal or was changed by operator
          -- stay in normal mode
        end
      end
      return true
    end

    -- unknown key while operator pending: cancel
    vim.pending_op = nil
    return true
  end

  -- -- NORMAL MODE COMMANDS --

  -- undo / redo
  if key == "u" then
    d:undo()
    return true
  end
  if key == "U" then
    -- vim U is "undo all changes on line" - we'll use redo instead
    d:redo()
    return true
  end
  if key == "r" and keymap.modkeys.ctrl then
    d:redo()
    return true
  end

  -- paste
  if key == "p" then
    local text = system.get_clipboard()
    if text then
      local line, col = d:get_selection()
      local n = math.max(1, vim.count)
      if text:sub(-1) == "\n" then
        -- paste after current line
        local indent = (d.lines[line] or ""):match("^(%s*)")
        for _ = 1, n do
          d:insert(line, #d.lines[line] + 1, text)
        end
        cursor(d, line + 1, #indent + 1)
      else
        -- paste after cursor
        for _ = 1, n do
          d:insert(line, col + 1, text)
        end
        cursor(d, line, col + #text)
      end
    end
    return true
  end

  if key == "P" then
    local text = system.get_clipboard()
    if text then
      local line, col = d:get_selection()
      local n = math.max(1, vim.count)
      if text:sub(-1) == "\n" then
        for _ = 1, n do
          d:insert(line, 1, text)
        end
      else
        for _ = 1, n do
          d:insert(line, col, text)
        end
        cursor(d, line, col + #text - 1)
      end
    end
    return true
  end

  -- x = delete char under cursor
  if key == "x" then
    local line, col = d:get_selection()
    local n = math.max(1, vim.count)
    local text = d.lines[line] or ""
    local end_col = math.min(col + n, #text)
    if col <= #text and end_col >= col then
      local deleted = text:sub(col, end_col)
      system.set_clipboard(deleted)
      d:remove(line, col, line, end_col + 1)
      cursor(d, line, math.min(col, #d.lines[line]))
    end
    return true
  end

  -- X = delete char before cursor
  if key == "X" then
    local line, col = d:get_selection()
    local n = math.max(1, vim.count)
    local start_col = math.max(col - n, 1)
    if col > 1 then
      local text = d.lines[line] or ""
      local deleted = text:sub(start_col, col - 1)
      system.set_clipboard(deleted)
      d:remove(line, start_col, line, col)
      cursor(d, line, start_col)
    end
    return true
  end

  -- J = join lines
  if key == "J" then
    local line, col = d:get_selection()
    local n = math.max(1, vim.count)
    for _ = 1, n do
      if line < #d.lines then
        local text = d.lines[line] or ""
        local next_text = d.lines[line + 1] or ""
        -- remove newline and extra spaces
        local trimmed = text:gsub("\n$", "")
        local next_trimmed = next_text:gsub("^%s+", " ")
        d:remove(line, 1, line + 1, #next_text + 1)
        d:insert(line, 1, trimmed .. next_trimmed)
        cursor(d, line, #trimmed + 1)
      end
    end
    return true
  end

  -- ~ = toggle case of char under cursor
  if key == "~" then
    local line, col = d:get_selection()
    local ch = d:get_char(line, col)
    if ch and ch:match("%a") then
      local new_ch = ch:match("%l") and ch:upper() or ch:lower()
      d:remove(line, col, line, col + 1)
      d:insert(line, col, new_ch)
      cursor(d, line, col + 1)
    end
    return true
  end

  -- . = repeat last change (basic: re-insert last deleted text)
  if key == "." then
    -- simple repeat: paste clipboard
    local text = system.get_clipboard()
    if text then
      local line, col = d:get_selection()
      d:insert(line, col + 1, text)
    end
    return true
  end

  -- operators: d, y, c, s
  if key == "d" or key == "y" or key == "c" or key == "s" then
    local op_map = { d = "delete", y = "yank", c = "change", s = "change" }
    vim.pending_op = op_map[key]
    vim.count = 0
    vim.count_str = ""
    return true
  end

  -- insert mode entry
  if key == "i" then
    insert_at("i"); return true
  end
  if key == "a" then
    insert_at("a"); return true
  end
  if key == "I" then
    insert_at("I"); return true
  end
  if key == "A" then
    insert_at("A"); return true
  end
  if key == "o" then
    insert_at("o"); return true
  end
  if key == "O" then
    insert_at("O"); return true
  end

  -- R = replace mode (treated as insert)
  if key == "R" then
    enter_insert()
    return true
  end

  -- motions in normal mode
  local ml, mc = eval_motion(key)
  if ml then
    cursor(d, ml, mc)
    vim.count = 0
    vim.count_str = ""
    return true
  end

  -- unknown key in normal mode: swallow
  return true
end

-- ---------------------------------------------------------------------------
-- Event interception
-- ---------------------------------------------------------------------------

local on_event = core.on_event
core.on_event = function(type, ...)
  if command_prompt_active then
    return on_event(type, ...)
  end

  if type == "keypressed" then
    local key = ...

    if key == "escape" then
      if command_prompt_active then
        local res = on_event(type, ...)
        command_prompt_active = false
        enter_normal()
        return res or true
      end
      enter_normal()
      return true
    end

    if vim.mode ~= "insert" then
      local handled = handle_key(key)
      if handled then
        return true
      end
    end
  end

  return on_event(type, ...)
end

-- ---------------------------------------------------------------------------
-- Override on_text_input as safety net to suppress in non-insert modes
-- (The event interception handles this normally by returning true for
--  keypressed, which suppresses the following textinput. This override is
--  a fallback in case textinput arrives through another path.)
-- ---------------------------------------------------------------------------

local root_text_input = RootView.on_text_input
RootView.on_text_input = function(self, ...)
  if command_prompt_active or vim.mode == "insert" then
    root_text_input(self, ...)
  end
end

-- ---------------------------------------------------------------------------
-- Initialize
-- ---------------------------------------------------------------------------

core.log_quiet("Vim mode plugin loaded (use Escape for normal mode)")
