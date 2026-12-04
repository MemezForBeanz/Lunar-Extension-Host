#ifndef LUNAR_PACK_HELPER_H
#define LUNAR_PACK_HELPER_H

#ifdef _WIN32
#include <windows.h>
#include <wchar.h>

static void pack_error(const char *message)
{
    wchar_t text[4096];
    if (!message || !MultiByteToWideChar(CP_UTF8, 0, message, -1, text, 4096)) {
        wcscpy(text, L"Could not install the organization pack.");
    }
    MessageBoxW(NULL, text, L"Lunar Extension Host", MB_OK | MB_ICONERROR);
}

/* Both Windows GUI builds use this entry before starting the UI, reading any
 * user configuration or loading extensions. The elevated process only loads
 * the bundled helper, regardless of its current directory or environment. */
static int run_pack_helper(int argc, char **argv, lua_CFunction preload_lfs, lua_CFunction preload_cjson)
{
    const int apply = strcmp(argv[1], "--apply-org-pack") == 0;
    if ((apply && argc != 3) || (!apply && argc != 2)) return 1;
    if (!SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32)) return 1;
    lua_State *L = luaL_newstate();
    if (!L) return 1;
    luaL_openlibs(L);
    lua_getglobal(L, "package");
    lua_pushliteral(L, "");
    lua_setfield(L, -2, "path");
    lua_pushliteral(L, "");
    lua_setfield(L, -2, "cpath");
    lua_pop(L, 1);
    lua_pushliteral(L, LUNAR_APP_VERSION);
    lua_setglobal(L, "LUNAR_APP_VERSION");
    preload(L, "lfs", preload_lfs);
    preload(L, "cjson", preload_cjson);
    preload(L, "socket.core", luaopen_socket_core);
    preload(L, "mime.core", luaopen_mime_core);
    host_preload_modules(L, preload);
    preload_lua_modules(L);
    lua_getglobal(L, "require");
    lua_pushliteral(L, "core.lib.PackUpdateHelper");
    int status = lua_pcall(L, 1, 1, 0);
    int code = 1;
    if (status == LUA_OK) {
        lua_getfield(L, -1, apply ? "apply" : "login");
        if (apply) lua_pushstring(L, argv[2]);
        status = lua_pcall(L, apply ? 1 : 0, apply ? 2 : 1, 0);
        if (status == LUA_OK) code = apply ? (lua_toboolean(L, -2) ? 0 : 1) : (int)lua_tointeger(L, -1);
    }
    if (apply && code != 0) pack_error(lua_tostring(L, -1));
    lua_close(L);
    return code;
}
#endif
#endif
