local core = require "core"
local common = require "core.common"
local style = require "core.style"
local Doc = require "core.doc"
local DocView = require "core.docview"
local View = require "core.view"


local SingleLineDoc = Doc:extend()

function SingleLineDoc:insert(line, col, text)
  SingleLineDoc.super.insert(self, line, col, text:gsub("\n", ""))
end

local CommandView = DocView:extend()

local max_suggestions = 10

local noop = function() end

local default_state = {
  submit = noop,
  suggest = noop,
  cancel = noop,
}


function CommandView:new()
  CommandView.super.new(self, SingleLineDoc())
  self.suggestion_idx = 1
  self.suggestions = {}
  self.suggestions_height = 0
  self.last_change_id = 0
  self.gutter_width = 0
  self.gutter_text_brightness = 0
  self.selection_offset = 0
  self.state = default_state
  self.font = "font"
  self.label = ""

  self.pane_role = "overlay"
  self.accepts_docs = false
  self.is_editor = false
end

function CommandView:get_name()
  return View.get_name(self)
end

function CommandView:get_input_height()
  return style.font:get_height() + style.padding.y * 2
end

function CommandView:get_palette_width(root)
  return math.floor(math.min(root.size.x * 0.66, 760))
end

function CommandView:get_palette_height()
  local row_h = self:get_suggestion_line_height()
  local rows = math.min(#self.suggestions, max_suggestions)
  local body_h = rows * row_h
  local input_h = self:get_input_height()
  local dh = style.divider_size
  return input_h + (rows > 0 and (dh + body_h) or 0)
end

function CommandView:get_overlay_rect(root)
  local w = self:get_palette_width(root)
  local h = self:get_palette_height()
  local x = math.floor((root.size.x - w) / 2)
  local y = math.floor(root.size.y * 0.10)
  return x, y, w, h
end

function CommandView:get_line_screen_position()
  local x = CommandView.super.get_line_screen_position(self, 1)
  local _, y = self:get_content_offset()
  local lh = self:get_line_height()
  local input_h = self:get_input_height()
  return x, y + (input_h - lh) / 2
end

function CommandView:get_scrollable_size()
  return 0
end

function CommandView:scroll_to_make_visible()
  -- no-op function to disable this functionality
end

function CommandView:get_text()
  return self.doc:get_text(1, 1, 1, math.huge)
end

function CommandView:set_text(text, select)
  self.doc:remove(1, 1, math.huge, math.huge)
  self.doc:text_input(text)
  if select then
    self.doc:set_selection(math.huge, math.huge, 1, 1)
  end
end

function CommandView:move_suggestion_idx(dir)
  local n = self.suggestion_idx - dir
  self.suggestion_idx = common.clamp(n, 1, #self.suggestions)
  self:complete()
  self.last_change_id = self.doc:get_change_id()
end

function CommandView:complete()
  if #self.suggestions > 0 then
    self:set_text(self.suggestions[self.suggestion_idx].text)
  end
end

function CommandView:submit()
  local suggestion = self.suggestions[self.suggestion_idx]
  local text = self:get_text()
  local submit = self.state.submit
  self:exit(true)
  submit(text, suggestion)
end

function CommandView:enter(text, submit, suggest, cancel)
  if self.state ~= default_state then
    return
  end

  self.state = {
    submit = submit or noop,
    suggest = suggest or noop,
    cancel = cancel or noop,
  }

  self.label = text .. ": "
  self.gutter_text_brightness = 100
  self:update_suggestions()

  core.root_view:show_overlay(self, {
    modal = true,
    dim = true,
    close_on_click_outside = true,
    layout = function(root, view)
      return view:get_overlay_rect(root)
    end
  })
end

function CommandView:exit(submitted, inexplicit)
  core.root_view:hide_overlay(self)

  if core.active_view == self then
    local fallback = core.last_active_editor_view or core.last_active_view
    if fallback and fallback ~= self then
      core.set_active_view(fallback)
    end
  end

  local cancel = self.state.cancel
  self.state = default_state
  self.doc:reset()
  self.suggestions = {}
  self.suggestion_idx = 1
  self.last_change_id = 0

  if not submitted then
    cancel(not inexplicit)
  end
end

function CommandView:get_gutter_width()
  return self.gutter_width
end

function CommandView:get_suggestion_line_height()
  return self:get_font():get_height() + style.padding.y
end

function CommandView:update_suggestions()
  local t = self.state.suggest(self:get_text()) or {}
  local res = {}
  for i, item in ipairs(t) do
    if i == max_suggestions then
      break
    end
    if type(item) == "string" then
      item = { text = item }
    end
    res[i] = item
  end
  self.suggestions = res
  self.suggestion_idx = 1
end

function CommandView:update()
  CommandView.super.update(self)

  if self.state ~= default_state and core.active_view ~= self then
    self:exit(false, true)
    return
  end

  if self.last_change_id ~= self.doc:get_change_id() then
    self:update_suggestions()
    self.last_change_id = self.doc:get_change_id()
  end

  self:move_towards("gutter_text_brightness", 0, 0.1)

  local dest = self:get_font():get_width(self.label) + style.padding.x
  if self.gutter_width == 0 then
    self.gutter_width = dest
  else
    self:move_towards("gutter_width", dest)
  end

  local lh = self:get_suggestion_line_height()
  local visible = math.min(#self.suggestions, max_suggestions)
  self:move_towards("suggestions_height", visible * lh)

  local dest_sel = math.max(0, self.suggestion_idx - 1) * lh
  self:move_towards("selection_offset", dest_sel)
end

function CommandView:draw_line_highlight()
  -- no-op function to disable this functionality
end

function CommandView:draw_line_gutter(idx, x, y)
  local yoffset = self:get_line_text_y_offset()
  local pos = self.position
  local color = common.lerp(style.text, style.accent, self.gutter_text_brightness / 100)
  core.push_clip_rect(pos.x, pos.y, self:get_gutter_width(), self.size.y)
  x = x + style.padding.x
  renderer.draw_text(self:get_font(), self.label, x, y + yoffset, color)
  core.pop_clip_rect()
end

local function draw_suggestions_box(self)
  if #self.suggestions == 0 then
    return
  end

  local lh = self:get_suggestion_line_height()
  local dh = style.divider_size
  local input_h = self:get_input_height()
  local x, _ = self:get_line_screen_position()

  local h = math.ceil(self.suggestions_height)
  local rx = self.position.x
  local ry = self.position.y + input_h + dh
  local rw = self.size.x
  local rh = h

  renderer.draw_rect(rx, self.position.y + input_h, rw, dh, style.divider)
  renderer.draw_rect(rx, ry, rw, rh, style.background3)

  local highlight_y = ry + self.selection_offset
  renderer.draw_rect(rx, highlight_y, rw, lh, style.line_highlight)

  core.push_clip_rect(rx, ry, rw, rh)
  for i, item in ipairs(self.suggestions) do
    local color = (i == self.suggestion_idx) and style.accent or style.text
    local item_y = ry + (i - 1) * lh
    common.draw_text(self:get_font(), color, item.text, nil, x, item_y, 0, lh)

    if item.info then
      local w = self.size.x - x - style.padding.x
      common.draw_text(self:get_font(), style.dim, item.info, "right", x, item_y, w, lh)
    end
  end
  core.pop_clip_rect()
end


function CommandView:draw()
  CommandView.super.draw(self)
  core.root_view:defer_draw(draw_suggestions_box, self)
end

return CommandView
