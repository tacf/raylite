#include "lib/lua52/lauxlib.h"
#include "lib/lua52/lua.h"
#include "raylib.h"

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "api.h"
#include "rencache.h"

#ifdef _WIN32
#include <windows.h>
#endif

#define EVENT_QUEUE_CAP 512

#ifndef MAX_KEYBOARD_KEYS
#define MAX_KEYBOARD_KEYS 512
#endif

#define MAX_KEY_TRACK MAX_KEYBOARD_KEYS
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))

typedef struct {
  const char *type;
  char text[1024];
  double a, b, c, d;
  int nargs;
} SystemEvent;

typedef struct {
  int key;
  const char *name;
} KeyMap;

typedef enum {
  MOUSE_SLOT_LEFT = 0,
  MOUSE_SLOT_MIDDLE,
  MOUSE_SLOT_RIGHT,
  MOUSE_SLOT_COUNT
} MouseSlot;

enum { WIN_NORMAL, WIN_MAXIMIZED, WIN_FULLSCREEN };

static SystemEvent event_queue[EVENT_QUEUE_CAP];
static int event_queue_len = 0;
static int event_queue_pos = 0;
static bool event_queue_built = false;

static bool key_down[MAX_KEY_TRACK];
static bool mouse_down[MOUSE_SLOT_COUNT];

static bool window_close_sent = false;
static bool prev_focus = true;
static int prev_render_width = -1;
static int prev_render_height = -1;
static double last_event_time = 0.0;

static const KeyMap keymap[] = {
    {KEY_APOSTROPHE, "'"},
    {KEY_COMMA, ","},
    {KEY_MINUS, "-"},
    {KEY_PERIOD, "."},
    {KEY_SLASH, "/"},
    {KEY_ZERO, "0"},
    {KEY_ONE, "1"},
    {KEY_TWO, "2"},
    {KEY_THREE, "3"},
    {KEY_FOUR, "4"},
    {KEY_FIVE, "5"},
    {KEY_SIX, "6"},
    {KEY_SEVEN, "7"},
    {KEY_EIGHT, "8"},
    {KEY_NINE, "9"},
    {KEY_SEMICOLON, ";"},
    {KEY_EQUAL, "="},
    {KEY_A, "a"},
    {KEY_B, "b"},
    {KEY_C, "c"},
    {KEY_D, "d"},
    {KEY_E, "e"},
    {KEY_F, "f"},
    {KEY_G, "g"},
    {KEY_H, "h"},
    {KEY_I, "i"},
    {KEY_J, "j"},
    {KEY_K, "k"},
    {KEY_L, "l"},
    {KEY_M, "m"},
    {KEY_N, "n"},
    {KEY_O, "o"},
    {KEY_P, "p"},
    {KEY_Q, "q"},
    {KEY_R, "r"},
    {KEY_S, "s"},
    {KEY_T, "t"},
    {KEY_U, "u"},
    {KEY_V, "v"},
    {KEY_W, "w"},
    {KEY_X, "x"},
    {KEY_Y, "y"},
    {KEY_Z, "z"},
    {KEY_LEFT_BRACKET, "["},
    {KEY_BACKSLASH, "\\"},
    {KEY_RIGHT_BRACKET, "]"},
    {KEY_GRAVE, "`"},
    {KEY_SPACE, "space"},
    {KEY_ESCAPE, "escape"},
    {KEY_ENTER, "return"},
    {KEY_TAB, "tab"},
    {KEY_BACKSPACE, "backspace"},
    {KEY_INSERT, "insert"},
    {KEY_DELETE, "delete"},
    {KEY_RIGHT, "right"},
    {KEY_LEFT, "left"},
    {KEY_DOWN, "down"},
    {KEY_UP, "up"},
    {KEY_PAGE_UP, "pageup"},
    {KEY_PAGE_DOWN, "pagedown"},
    {KEY_HOME, "home"},
    {KEY_END, "end"},
    {KEY_CAPS_LOCK, "caps lock"},
    {KEY_SCROLL_LOCK, "scroll lock"},
    {KEY_NUM_LOCK, "num lock"},
    {KEY_PRINT_SCREEN, "print screen"},
    {KEY_PAUSE, "pause"},
    {KEY_F1, "f1"},
    {KEY_F2, "f2"},
    {KEY_F3, "f3"},
    {KEY_F4, "f4"},
    {KEY_F5, "f5"},
    {KEY_F6, "f6"},
    {KEY_F7, "f7"},
    {KEY_F8, "f8"},
    {KEY_F9, "f9"},
    {KEY_F10, "f10"},
    {KEY_F11, "f11"},
    {KEY_F12, "f12"},
    {KEY_LEFT_SHIFT, "left shift"},
    {KEY_LEFT_CONTROL, "left ctrl"},
    {KEY_LEFT_ALT, "left alt"},
    {KEY_LEFT_SUPER, "left super"},
    {KEY_RIGHT_SHIFT, "right shift"},
    {KEY_RIGHT_CONTROL, "right ctrl"},
    {KEY_RIGHT_ALT, "right alt"},
    {KEY_RIGHT_SUPER, "right super"},
    {KEY_KB_MENU, "menu"},
    {KEY_KP_0, "keypad 0"},
    {KEY_KP_1, "keypad 1"},
    {KEY_KP_2, "keypad 2"},
    {KEY_KP_3, "keypad 3"},
    {KEY_KP_4, "keypad 4"},
    {KEY_KP_5, "keypad 5"},
    {KEY_KP_6, "keypad 6"},
    {KEY_KP_7, "keypad 7"},
    {KEY_KP_8, "keypad 8"},
    {KEY_KP_9, "keypad 9"},
    {KEY_KP_DECIMAL, "keypad ."},
    {KEY_KP_DIVIDE, "keypad /"},
    {KEY_KP_MULTIPLY, "keypad *"},
    {KEY_KP_SUBTRACT, "keypad -"},
    {KEY_KP_ADD, "keypad +"},
    {KEY_KP_ENTER, "keypad enter"},
    {KEY_KP_EQUAL, "keypad ="},
};

static const char *window_opts[] = {"normal", "maximized", "fullscreen", NULL};
static const char *cursor_opts[] = {"arrow", "ibeam", "sizeh", "sizev", "hand", NULL};

static const int cursor_enums[] = {MOUSE_CURSOR_ARROW, MOUSE_CURSOR_IBEAM, MOUSE_CURSOR_RESIZE_EW,
                                   MOUSE_CURSOR_RESIZE_NS, MOUSE_CURSOR_POINTING_HAND};

static const int mouse_buttons[MOUSE_SLOT_COUNT] = {MOUSE_BUTTON_LEFT, MOUSE_BUTTON_MIDDLE,
                                                    MOUSE_BUTTON_RIGHT};

static const char *button_name(int button) {
  switch (button) {
  case MOUSE_BUTTON_LEFT:
    return "left";
  case MOUSE_BUTTON_MIDDLE:
    return "middle";
  case MOUSE_BUTTON_RIGHT:
    return "right";
  default:
    return "?";
  }
}

static bool is_tracked_key(int key) { return key >= 0 && key < MAX_KEY_TRACK; }

static float screen_to_render_scale_x(void) {
  int screen_width = GetScreenWidth();
  int render_width = GetRenderWidth();
  return (screen_width > 0) ? (float)render_width / (float)screen_width : 1.0f;
}

static float screen_to_render_scale_y(void) {
  int screen_height = GetScreenHeight();
  int render_height = GetRenderHeight();
  return (screen_height > 0) ? (float)render_height / (float)screen_height : 1.0f;
}

static Vector2 get_app_mouse_position(void) {
  Vector2 pos = GetMousePosition();
  pos.x *= screen_to_render_scale_x();
  pos.y *= screen_to_render_scale_y();
  return pos;
}

static Vector2 get_app_mouse_delta(void) {
  Vector2 delta = GetMouseDelta();
  delta.x *= screen_to_render_scale_x();
  delta.y *= screen_to_render_scale_y();
  return delta;
}

static void invalidate_render_state(void) {
  rencache_invalidate();
  prev_render_width = -1;
  prev_render_height = -1;
}

static void maybe_reset_stale_render_state(void) {
  double now = GetTime();
  if (last_event_time > 0.0 && (now - last_event_time) > 0.2) {
    invalidate_render_state();
  }
  last_event_time = now;
}

static void clear_event_queue(void) {
  event_queue_len = 0;
  event_queue_pos = 0;
}

static SystemEvent *push_event_base(const char *type, int nargs) {
  if (event_queue_len >= EVENT_QUEUE_CAP) {
    return NULL;
  }

  SystemEvent *event = &event_queue[event_queue_len++];
  memset(event, 0, sizeof(*event));
  event->type = type;
  event->nargs = nargs;
  return event;
}

static void push_event0(const char *type) { (void)push_event_base(type, 1); }

static void push_event1s(const char *type, const char *text) {
  SystemEvent *event = push_event_base(type, 2);
  if (!event) {
    return;
  }

  strncpy(event->text, text ? text : "", sizeof(event->text) - 1);
}

static void push_event1n(const char *type, double a) {
  SystemEvent *event = push_event_base(type, 2);
  if (!event) {
    return;
  }

  event->a = a;
}

static void push_event2n(const char *type, double a, double b) {
  SystemEvent *event = push_event_base(type, 3);
  if (!event) {
    return;
  }

  event->a = a;
  event->b = b;
}

static void push_event_mousemove(double x, double y, double dx, double dy) {
  SystemEvent *event = push_event_base("mousemoved", 5);
  if (!event) {
    return;
  }

  event->a = x;
  event->b = y;
  event->c = dx;
  event->d = dy;
}

static void push_event_button(const char *type, const char *button, double x, double y,
                              double clicks) {
  SystemEvent *event = push_event_base(type, strcmp(type, "mousepressed") == 0 ? 5 : 4);
  if (!event) {
    return;
  }

  strncpy(event->text, button ? button : "?", sizeof(event->text) - 1);
  event->a = x;
  event->b = y;
  event->c = clicks;
}

static void push_event_drop(const char *path, double x, double y) {
  SystemEvent *event = push_event_base("filedropped", 4);
  if (!event) {
    return;
  }

  strncpy(event->text, path ? path : "", sizeof(event->text) - 1);
  event->a = x;
  event->b = y;
}

static int utf8_encode(char *dst, int codepoint) {
  if (codepoint < 0x80) {
    dst[0] = (char)codepoint;
    dst[1] = '\0';
    return 1;
  }

  if (codepoint < 0x800) {
    dst[0] = 0xc0 | (codepoint >> 6);
    dst[1] = 0x80 | (codepoint & 0x3f);
    dst[2] = '\0';
    return 2;
  }

  if (codepoint < 0x10000) {
    dst[0] = 0xe0 | (codepoint >> 12);
    dst[1] = 0x80 | ((codepoint >> 6) & 0x3f);
    dst[2] = 0x80 | (codepoint & 0x3f);
    dst[3] = '\0';
    return 3;
  }

  dst[0] = 0xf0 | (codepoint >> 18);
  dst[1] = 0x80 | ((codepoint >> 12) & 0x3f);
  dst[2] = 0x80 | ((codepoint >> 6) & 0x3f);
  dst[3] = 0x80 | (codepoint & 0x3f);
  dst[4] = '\0';
  return 4;
}

static void sync_key_state(void) {
  for (size_t i = 0; i < ARRAY_SIZE(keymap); i++) {
    int key = keymap[i].key;
    if (!is_tracked_key(key)) {
      continue;
    }
    key_down[key] = IsKeyDown(key);
  }
}

static void collect_window_events(void) {
  if (!window_close_sent && WindowShouldClose()) {
    window_close_sent = true;
    push_event0("quit");
  }

  bool focused = IsWindowFocused();
  if (focused && !prev_focus) {
    rencache_invalidate();
    push_event0("exposed");
    sync_key_state();
  }
  prev_focus = focused;

  if (IsWindowMinimized()) {
    return;
  }

  int render_width = GetRenderWidth();
  int render_height = GetRenderHeight();
  if (render_width != prev_render_width || render_height != prev_render_height) {
    prev_render_width = render_width;
    prev_render_height = render_height;
    rencache_invalidate();
    push_event2n("resized", render_width, render_height);
  }
}

static void collect_keyboard_events(void) {
  for (size_t i = 0; i < ARRAY_SIZE(keymap); i++) {
    int key = keymap[i].key;
    if (!is_tracked_key(key)) {
      continue;
    }

    bool down = IsKeyDown(key);
    if (down != key_down[key]) {
      push_event1s(down ? "keypressed" : "keyreleased", keymap[i].name);
      key_down[key] = down;
    }
  }
}

static void collect_text_input_events(void) {
  for (;;) {
    int codepoint = GetCharPressed();
    if (codepoint == 0) {
      break;
    }

    char buf[8];
    utf8_encode(buf, codepoint);
    push_event1s("textinput", buf);
  }
}

static void collect_mouse_events(void) {
  Vector2 pos = get_app_mouse_position();
  Vector2 delta = get_app_mouse_delta();

  if (delta.x != 0 || delta.y != 0) {
    push_event_mousemove(pos.x, pos.y, delta.x, delta.y);
  }

  for (int i = 0; i < MOUSE_SLOT_COUNT; i++) {
    int button = mouse_buttons[i];
    bool down = IsMouseButtonDown(button);

    if (down != mouse_down[i]) {
      push_event_button(down ? "mousepressed" : "mousereleased", button_name(button), pos.x, pos.y,
                        down ? 1 : 0);
      mouse_down[i] = down;
    }
  }

  float wheel = GetMouseWheelMove();
  if (wheel != 0.0f) {
    push_event1n("mousewheel", wheel);
  }
}

static void collect_drop_events(void) {
  if (!IsFileDropped()) {
    return;
  }

  Vector2 pos = get_app_mouse_position();
  FilePathList files = LoadDroppedFiles();

  for (unsigned int i = 0; i < files.count; i++) {
    push_event_drop(files.paths[i], pos.x, pos.y);
  }

  UnloadDroppedFiles(files);
}

static void rebuild_event_queue(void) {
  maybe_reset_stale_render_state();
  clear_event_queue();

  collect_window_events();
  collect_keyboard_events();
  collect_text_input_events();
  collect_mouse_events();
  collect_drop_events();
}

static bool event_type_uses_text(const SystemEvent *event) {
  return strcmp(event->type, "keypressed") == 0 || strcmp(event->type, "keyreleased") == 0 ||
         strcmp(event->type, "textinput") == 0;
}

static int push_event_to_lua(lua_State *L, const SystemEvent *event) {
  lua_pushstring(L, event->type);

  switch (event->nargs) {
  case 1:
    return 1;

  case 2:
    if (event_type_uses_text(event)) {
      lua_pushstring(L, event->text);
    } else {
      lua_pushnumber(L, event->a);
    }
    return 2;

  case 3:
    lua_pushnumber(L, event->a);
    lua_pushnumber(L, event->b);
    return 3;

  case 4:
    lua_pushstring(L, event->text);
    lua_pushnumber(L, event->a);
    lua_pushnumber(L, event->b);
    return 4;

  case 5:
    if (strcmp(event->type, "mousemoved") == 0) {
      lua_pushnumber(L, event->a);
      lua_pushnumber(L, event->b);
      lua_pushnumber(L, event->c);
      lua_pushnumber(L, event->d);
    } else {
      lua_pushstring(L, event->text);
      lua_pushnumber(L, event->a);
      lua_pushnumber(L, event->b);
      lua_pushnumber(L, event->c);
    }
    return 5;

  default:
    return 0;
  }
}

static int f_poll_event(lua_State *L) {
  if (!event_queue_built) {
    rebuild_event_queue();
    event_queue_built = true;
  }

  if (event_queue_pos >= event_queue_len) {
    event_queue_built = false;
    return 0;
  }

  return push_event_to_lua(L, &event_queue[event_queue_pos++]);
}

static int f_wait_event(lua_State *L) {
  double seconds = luaL_checknumber(L, 1);
  if (seconds > 0) {
    WaitTime(seconds);
  }

  lua_pushboolean(L, 1);
  return 1;
}

static int f_set_cursor(lua_State *L) {
  int opt = luaL_checkoption(L, 1, "arrow", cursor_opts);
  SetMouseCursor(cursor_enums[opt]);
  return 0;
}

static int f_set_window_title(lua_State *L) {
  SetWindowTitle(luaL_checkstring(L, 1));
  return 0;
}

static int f_set_window_mode(lua_State *L) {
  int mode = luaL_checkoption(L, 1, "normal", window_opts);

  if (mode == WIN_FULLSCREEN) {
    if (!IsWindowState(FLAG_FULLSCREEN_MODE)) {
      ToggleFullscreen();
    }
    return 0;
  }

  if (IsWindowState(FLAG_FULLSCREEN_MODE)) {
    ToggleFullscreen();
  }

  RestoreWindow();

  if (mode == WIN_MAXIMIZED) {
    MaximizeWindow();
  }

  return 0;
}

static int f_window_has_focus(lua_State *L) {
  lua_pushboolean(L, IsWindowFocused());
  return 1;
}

static int f_chdir(lua_State *L) {
  const char *path = luaL_checkstring(L, 1);
  int err = chdir(path);
  if (err) {
    luaL_error(L, "chdir() failed");
  }
  return 0;
}

static int f_list_dir(lua_State *L) {
  const char *path = luaL_checkstring(L, 1);

  DIR *dir = opendir(path);
  if (!dir) {
    lua_pushnil(L);
    lua_pushstring(L, strerror(errno));
    return 2;
  }

  lua_newtable(L);
  int i = 1;
  struct dirent *entry;
  while ((entry = readdir(dir))) {
    if (strcmp(entry->d_name, ".") == 0) {
      continue;
    }
    if (strcmp(entry->d_name, "..") == 0) {
      continue;
    }
    lua_pushstring(L, entry->d_name);
    lua_rawseti(L, -2, i);
    i++;
  }

  closedir(dir);
  return 1;
}

#ifdef _WIN32
#define realpath(x, y) _fullpath((y), (x), MAX_PATH)
#endif

static int f_absolute_path(lua_State *L) {
  const char *path = luaL_checkstring(L, 1);
  char *resolved = realpath(path, NULL);

  if (!resolved) {
    return 0;
  }

  lua_pushstring(L, resolved);
  free(resolved);
  return 1;
}

static int f_get_file_info(lua_State *L) {
  const char *path = luaL_checkstring(L, 1);
  struct stat st;

  if (stat(path, &st) < 0) {
    lua_pushnil(L);
    lua_pushstring(L, strerror(errno));
    return 2;
  }

  lua_newtable(L);

  lua_pushnumber(L, st.st_mtime);
  lua_setfield(L, -2, "modified");

  lua_pushnumber(L, st.st_size);
  lua_setfield(L, -2, "size");

  if (S_ISREG(st.st_mode)) {
    lua_pushstring(L, "file");
  } else if (S_ISDIR(st.st_mode)) {
    lua_pushstring(L, "dir");
  } else {
    lua_pushnil(L);
  }
  lua_setfield(L, -2, "type");

  return 1;
}

static int f_get_clipboard(lua_State *L) {
  const char *text = GetClipboardText();
  if (!text || !*text) {
    return 0;
  }

  lua_pushstring(L, text);
  return 1;
}

static int f_set_clipboard(lua_State *L) {
  SetClipboardText(luaL_checkstring(L, 1));
  return 0;
}

static int f_get_time(lua_State *L) {
  lua_pushnumber(L, GetTime());
  return 1;
}

static int f_sleep(lua_State *L) {
  double seconds = luaL_checknumber(L, 1);
  if (seconds > 0) {
    WaitTime(seconds);
  }
  return 0;
}

static int f_exec(lua_State *L) {
  size_t len = 0;
  const char *cmd = luaL_checklstring(L, 1, &len);
  char *buf = malloc(len + 32);

  if (!buf) {
    luaL_error(L, "buffer allocation failed");
  }

#if defined(_WIN32)
  snprintf(buf, len + 32, "cmd /c \"%s\"", cmd);
  WinExec(buf, SW_HIDE);
#else
  snprintf(buf, len + 32, "%s &", cmd);
  (void)system(buf);
#endif

  free(buf);
  return 0;
}

static int f_fuzzy_match(lua_State *L) {
  const char *str = luaL_checkstring(L, 1);
  const char *ptn = luaL_checkstring(L, 2);
  int score = 0;
  int run = 0;

  while (*str && *ptn) {
    while (*str == ' ') {
      str++;
    }
    while (*ptn == ' ') {
      ptn++;
    }

    if (tolower((unsigned char)*str) == tolower((unsigned char)*ptn)) {
      score += run * 10 - (*str != *ptn);
      run++;
      ptn++;
    } else {
      score -= 10;
      run = 0;
    }

    str++;
  }

  if (*ptn) {
    return 0;
  }

  lua_pushnumber(L, score - (int)strlen(str));
  return 1;
}

static const luaL_Reg lib[] = {{"poll_event", f_poll_event},
                               {"wait_event", f_wait_event},
                               {"set_cursor", f_set_cursor},
                               {"set_window_title", f_set_window_title},
                               {"set_window_mode", f_set_window_mode},
                               {"window_has_focus", f_window_has_focus},
                               {"chdir", f_chdir},
                               {"list_dir", f_list_dir},
                               {"absolute_path", f_absolute_path},
                               {"get_file_info", f_get_file_info},
                               {"get_clipboard", f_get_clipboard},
                               {"set_clipboard", f_set_clipboard},
                               {"get_time", f_get_time},
                               {"sleep", f_sleep},
                               {"exec", f_exec},
                               {"fuzzy_match", f_fuzzy_match},
                               {NULL, NULL}};

int luaopen_system(lua_State *L) {
  luaL_newlib(L, lib);
  return 1;
}