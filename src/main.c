#include "api/api.h"
#include "lib/lua52/lauxlib.h"
#include "lib/lua52/lua.h"
#include "lib/lua52/lualib.h"
#include "raylib.h"
#include "renderer.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <windows.h>
#elif defined(__linux__)
#include <unistd.h>
#elif defined(__APPLE__)
#include <mach-o/dyld.h>
#endif

static double get_scale(void) {
  Vector2 dpi = GetWindowScaleDPI();
  return (dpi.x > 0.0f) ? dpi.x : 1.0;
}

static const char *get_platform_name(void) {
#if defined(_WIN32)
  return "Windows";
#elif defined(__APPLE__)
  return "macOS";
#elif defined(__linux__)
  return "Linux";
#else
  return "Unknown";
#endif
}

static void get_exe_filename(char *buf, int sz) {
#if defined(_WIN32)
  int len = GetModuleFileNameA(NULL, buf, sz - 1);
  buf[len] = '\0';
#elif defined(__linux__)
  char path[512];
  snprintf(path, sizeof(path), "/proc/%d/exe", getpid());
  int len = readlink(path, buf, sz - 1);
  if (len < 0) {
    len = 0;
  }
  buf[len] = '\0';
#elif defined(__APPLE__)
  unsigned size = (unsigned)sz;
  _NSGetExecutablePath(buf, &size);
#else
  strncpy(buf, "./lite", sz - 1);
  buf[sz - 1] = '\0';
#endif
}

static void init_window_icon(void) {
#ifndef _WIN32
#include "../icon.inl"
  (void)icon_rgba_len; /* unused */
  Image image = {.data = icon_rgba,
                 .width = 64,
                 .height = 64,
                 .mipmaps = 1,
                 .format = PIXELFORMAT_UNCOMPRESSED_R8G8B8A8};
  SetWindowIcon(image);
#endif
}

int main(int argc, char **argv) {
#ifdef _WIN32
  HINSTANCE lib = LoadLibraryA("user32.dll");
  if (lib) {
    int (*SetProcessDPIAwareFn)(void) = (void *)GetProcAddress(lib, "SetProcessDPIAware");
    if (SetProcessDPIAwareFn) {
      SetProcessDPIAwareFn();
    }
    FreeLibrary(lib);
  }
#endif

  int width = (int)(GetMonitorWidth(0) * 0.8f);
  int height = (int)(GetMonitorHeight(0) * 0.8f);

  SetConfigFlags(FLAG_WINDOW_RESIZABLE | FLAG_VSYNC_HINT);
  InitWindow(width, height, "");
  SetExitKey(KEY_NULL);
  SetWindowMinSize(320, 240);

  ClearWindowState(FLAG_WINDOW_UNDECORATED);
#ifdef FLAG_BORDERLESS_WINDOWED_MODE
  ClearWindowState(FLAG_BORDERLESS_WINDOWED_MODE);
#endif
  ClearWindowState(FLAG_FULLSCREEN_MODE);

#if !defined(__linux__)
  SetWindowPosition((GetMonitorWidth(0) - width) / 2, (GetMonitorHeight(0) - height) / 2);
#endif

  init_window_icon();
  ren_init();

  lua_State *L = luaL_newstate();
  luaL_openlibs(L);
  api_load_libs(L);

  lua_newtable(L);
  for (int i = 0; i < argc; i++) {
    lua_pushstring(L, argv[i]);
    lua_rawseti(L, -2, i + 1);
  }
  lua_setglobal(L, "ARGS");

  lua_pushstring(L, "1.11-raylib");
  lua_setglobal(L, "VERSION");

  lua_pushstring(L, get_platform_name());
  lua_setglobal(L, "PLATFORM");

  lua_pushnumber(L, get_scale());
  lua_setglobal(L, "SCALE");

  char exename[2048];
  get_exe_filename(exename, sizeof(exename));
  lua_pushstring(L, exename);
  lua_setglobal(L, "EXEFILE");

  (void)luaL_dostring(L, "local core\n"
                         "xpcall(function()\n"
                         "  SCALE = tonumber(os.getenv(\"LITE_SCALE\")) or SCALE\n"
                         "  PATHSEP = package.config:sub(1, 1)\n"
                         "  EXEDIR = EXEFILE:match(\"^(.+)[/\\\\].*$\")\n"
                         "  package.path = EXEDIR .. '/data/?.lua;' .. package.path\n"
                         "  package.path = EXEDIR .. '/data/?/init.lua;' .. package.path\n"
                         "  core = require('core')\n"
                         "  core.init()\n"
                         "  core.run()\n"
                         "end, function(err)\n"
                         "  print('Error: ' .. tostring(err))\n"
                         "  print(debug.traceback(nil, 2))\n"
                         "  if core and core.on_error then\n"
                         "    pcall(core.on_error, err)\n"
                         "  end\n"
                         "  os.exit(1)\n"
                         "end)");

  lua_close(L);
  CloseWindow();
  return EXIT_SUCCESS;
}
