local core = require "core"
local common = require "core.common"
local command = require "core.command"
local config = require "core.config"
local style = require "core.style"
local DocView = require "core.docview"
local LogView = require "core.logview"
local View = require "core.view"

local StatusView = View:extend()

StatusView.separator = "      "
StatusView.separator2 = "   |   "

function StatusView:new()
  StatusView.super.new(self)
  self.message_timeout = 0
  self.message = nil
  self.extra_left_items = {}
  self.extra_right_items = {}

  self.pane_role = "overlay"
  self.accepts_docs = false
  self.is_editor = false
end

function StatusView:on_mouse_pressed()
  core.set_active_view(core.last_active_view)
  if system.get_time() < self.message_timeout
      and not core.active_view:is(LogView) then
    command.perform("core:open-log")
  end
end

function StatusView:show_message(icon, icon_color, text)
  self.message = {
    icon_color, style.icon_font, icon,
    style.dim, style.font, StatusView.separator2,
    style.text, text
  }
  self.message_timeout = system.get_time() + config.message_timeout
end

function StatusView:update()
  self.size.y = style.font:get_height() + style.padding.y * 2

  if system.get_time() < self.message_timeout then
    self.scroll.to.y = self.size.y
  else
    self.scroll.to.y = 0
  end

  StatusView.super.update(self)
end

local function draw_items(self, items, x, y, draw_fn)
  local font = style.font
  local color = style.text

  for _, item in ipairs(items) do
    if type(item) == "userdata" then
      font = item
    elseif type(item) == "table" then
      color = item
    else
      x = draw_fn(font, color, tostring(item), nil, x, y, 0, self.size.y)
    end
  end

  return x
end

local function measure_text(font, _, text, _, x)
  return x + font:get_width(tostring(text))
end

function StatusView:measure_items(items)
  return draw_items(self, items, 0, 0, measure_text)
end

function StatusView:draw_items(items, right_align, yoffset, max_width)
  local x, y = self:get_content_offset()
  y = y + (yoffset or 0)

  if right_align then
    local w = self:measure_items(items)
    x = x + self.size.x - w - style.padding.x
    if max_width then
      core.push_clip_rect(x, y, max_width, self.size.y)
    end
    draw_items(self, items, x, y, common.draw_text)
    if max_width then
      core.pop_clip_rect()
    end
    return w
  else
    x = x + style.padding.x
    if max_width then
      core.push_clip_rect(x, y, max_width, self.size.y)
    end
    local final_x = draw_items(self, items, x, y, common.draw_text)
    if max_width then
      core.pop_clip_rect()
    end
    return final_x - x
  end
end

local function append_items(dst, src)
  for _, item in ipairs(src or {}) do
    table.insert(dst, item)
  end
end

function StatusView:get_core_items()
  if getmetatable(core.active_view) == DocView then
    local dv = core.active_view
    local line, col = dv.doc:get_selection()
    local dirty = dv.doc:is_dirty()

    local left = {
      dirty and style.accent or style.text, style.icon_font, "f",
      style.dim, style.font, self.separator2,
      dv.doc.filename and style.text or style.dim, dv.doc:get_name(),
      style.text, self.separator,
      "line: ", line,
      self.separator,
      col > config.line_limit and style.accent or style.text, "col: ", col,
      style.text, self.separator,
      string.format("%d%%", line / math.max(#dv.doc.lines, 1) * 100),
    }

    local right = {
      style.icon_font, "g",
      style.font, style.dim, self.separator2, style.text,
      #dv.doc.lines, " lines",
      self.separator,
      dv.doc.crlf and "CRLF" or "LF"
    }

    return left, right
  end

  return {}, {
    style.icon_font, "g",
    style.font, style.dim, self.separator2,
    #core.docs, style.text, " / ",
    #core.project_files, " files"
  }
end

function StatusView:get_items()
  local left, right = self:get_core_items()

  local full_left = {}
  local full_right = {}

  append_items(full_left, self.extra_left_items)
  if #self.extra_left_items > 0 and #left > 0 then
    table.insert(full_left, style.dim)
    table.insert(full_left, style.font)
    table.insert(full_left, self.separator2)
  end
  append_items(full_left, left)

  append_items(full_right, right)
  if #self.extra_right_items > 0 and #right > 0 then
    table.insert(full_right, style.dim)
    table.insert(full_right, style.font)
    table.insert(full_right, self.separator2)
  end
  append_items(full_right, self.extra_right_items)

  return full_left, full_right
end

function StatusView:set_extra_items(left, right)
  self.extra_left_items = left or {}
  self.extra_right_items = right or {}
end

function StatusView:draw()
  self:draw_background(style.background2)

  if self.message then
    self:draw_items(self.message, false, self.size.y)
  end

  local left, right = self:get_items()
  local right_w = self:measure_items(right)
  local padding = style.padding.x
  local left_max = math.max(0, self.size.x - right_w - padding * 3)

  self:draw_items(left, false, 0, left_max)
  self:draw_items(right, true)
end

return StatusView