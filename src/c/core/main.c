#include <lua.h>
#include <lauxlib.h>
#include <lualib.h>
#include <iup.h>
#include <iuplua.h>
#include "host.h"
#include <string.h>
#include <stdio.h>

/* Forward declarations for our custom modules */
int luaopen_lfs(lua_State *L);
int luaopen_cjson(lua_State *L);
int luaopen_socket_core(lua_State *L);
int luaopen_mime_core(lua_State *L);
int luaopen_file_stream(lua_State *L);
int luaopen_logscan(lua_State *L);
int luaopen_compositor(lua_State *L);
int luaopen_iupraw(lua_State *L);
int luaopen_media_native(lua_State *L);
int luaopen_themeapply(lua_State *L);
int luaopen_svgicon(lua_State *L);
int luaopen_pngimage(lua_State *L);
int luaopen_appimages(lua_State *L);
#ifdef LUNAR_HAVE_SCINTILLA
/* IupScintilla for core.ui.CodeView (src/c/libs/scintilla_wrap.c). */
int luaopen_sci(lua_State *L);
#endif

/* LuaSec C core (statically linked TLS transport). Registered so require("ssl")
 * and require("ssl.https") resolve for https:// backends. */
int luaopen_ssl_core(lua_State *L);
int luaopen_ssl_context(lua_State *L);
int luaopen_ssl_x509(lua_State *L);
int luaopen_ssl_config(lua_State *L);

#include "lua_bundle.h"  /* defines LUA_MAIN_SCRIPT */

/* Register a C module as a preloaded Lua package */
static void preload(lua_State *L, const char *name, lua_CFunction fn)
{
    lua_getglobal(L, "package");
    lua_getfield(L, -1, "preload");
    lua_pushcfunction(L, fn);
    lua_setfield(L, -2, name);
    lua_pop(L, 2);
}

/* Show an error message (safe with WIN32/no-console subsystem) */
static void fatal(const char *msg)
{
    IupMessage("Lunar Extension Host - Fatal Error", msg);
}

/* Does `path` end in ".lua" (case-insensitively)? Used to decide whether a
 * command-line argument is a script to run in place of the embedded app. */
static int has_lua_suffix(const char *path)
{
    size_t n = path ? strlen(path) : 0;
    if (n < 4) {
        return 0;
    }
    const char *ext = path + (n - 4);
    return (ext[0] == '.'
        && (ext[1] == 'l' || ext[1] == 'L')
        && (ext[2] == 'u' || ext[2] == 'U')
        && (ext[3] == 'a' || ext[3] == 'A'));
}

/* Populate the standard Lua `arg` table so a harness can read its own options.
 * arg[0] is the script; arg[1..] are the remaining arguments, matching the
 * convention the stand-alone lua interpreter uses. */
static void push_arg_table(lua_State *L, int argc, char **argv)
{
    lua_newtable(L);
    for (int i = 1; i < argc; i++) {
        lua_pushstring(L, argv[i]);
        lua_rawseti(L, -2, i - 1);
    }
    lua_setglobal(L, "arg");
}

/* `Lunar --service <command>`: the background service, with no window and no IUP. It lives
 * in the windowed program because starting LunarCLI at sign-in would open a console. */
static int run_service(int argc, char **argv)
{
    lua_State *L = luaL_newstate();
    if (!L) {
        return 1;
    }
    luaL_openlibs(L);
    host_set_exe_dir_global(L);
    host_set_exe_path_globals(L);
    preload(L, "lfs",          luaopen_lfs);
    preload(L, "cjson",        luaopen_cjson);
    preload(L, "socket.core",  luaopen_socket_core);
    preload(L, "mime.core",    luaopen_mime_core);
    host_preload_modules(L, preload);
    preload(L, "file_stream",  luaopen_file_stream);
    preload(L, "logscan",      luaopen_logscan);
    preload(L, "compositor",   luaopen_compositor);
    preload(L, "ssl.core",     luaopen_ssl_core);
    preload(L, "ssl.context",  luaopen_ssl_context);
    preload(L, "ssl.x509",     luaopen_ssl_x509);
    preload(L, "ssl.config",   luaopen_ssl_config);
    preload_lua_modules(L);

    int code = 1;
    lua_getglobal(L, "require");
    lua_pushstring(L, "core.lib.Service");
    if (lua_pcall(L, 1, 1, 0) == LUA_OK) {
        lua_getfield(L, -1, "main");
        lua_newtable(L);
        for (int i = 2; i < argc; i++) {
            lua_pushstring(L, argv[i]);
            lua_rawseti(L, -2, i - 1);
        }
        if (lua_pcall(L, 1, 1, 0) == LUA_OK && lua_isnumber(L, -1)) {
            code = (int)lua_tointeger(L, -1);
        }
    }
    lua_close(L);
    return code;
}

#include "pack_helper.h"

/* IUP's Windows libiup.a provides WinMain which calls main(); POSIX enters here directly. */
int main(int argc, char **argv)
{
#ifdef _WIN32
    if (argc > 1 && (strcmp(argv[1], "--apply-org-pack") == 0 || strcmp(argv[1], "--org-pack-login") == 0)) {
        return run_pack_helper(argc, argv, luaopen_lfs, luaopen_cjson);
    }
#endif
    if (argc > 1 && argv[1] && strcmp(argv[1], "--service") == 0) {
        return run_service(argc, argv);
    }

    /* Make bundled custom fonts available before any UI is created */
    host_pre_iup_open();
    host_register_bundled_fonts();

    /* IUP must be opened before any IUP calls (including iuplua_open) */
    IupOpen(NULL, NULL);

    /* Create Lua VM */
    lua_State *L = luaL_newstate();
    if (!L) {
        fatal("Failed to create Lua VM.");
        IupClose();
        return 1;
    }
    luaL_openlibs(L);

    /* Expose the executable directory before running the app script */
    host_set_exe_dir_global(L);
    host_set_exe_path_globals(L);

    /* LUNAR_DEV_BUILD (CMake option, ON for local builds, OFF when packaged)
     * tells main.lua whether it may prefer the repo's plugins/ and keep the
     * default module paths. A build-time flag, not a filesystem guess: a stray
     * folder next to an installed copy must not relax its protections. */
#ifdef LUNAR_DEV_BUILD
    lua_pushboolean(L, 1);
#else
    lua_pushboolean(L, 0);
#endif
    lua_setglobal(L, "LUNAR_DEV_BUILD");
#ifdef LUNAR_SOURCE_DIR
    lua_pushstring(L, LUNAR_SOURCE_DIR);
    lua_setglobal(L, "LUNAR_SOURCE_DIR");
#endif

    /* Register IUP Lua binding (official libiuplua51.a) */
    iuplua_open(L);

    /* Make require("iup") work for embedded scripts and plugins */
    lua_getglobal(L, "package");
    lua_getfield(L, -1, "loaded");
    lua_getglobal(L, "iup");
    lua_setfield(L, -2, "iup");
    lua_pop(L, 2);

    /* Preload custom C modules so require() finds them */
    preload(L, "lfs",          luaopen_lfs);
    preload(L, "cjson",        luaopen_cjson);
    preload(L, "socket.core",  luaopen_socket_core);
    preload(L, "mime.core",    luaopen_mime_core);
    host_preload_modules(L, preload);
    preload(L, "file_stream", luaopen_file_stream);
    preload(L, "logscan",      luaopen_logscan);
    preload(L, "compositor",   luaopen_compositor);
    preload(L, "iupraw",       luaopen_iupraw);
    preload(L, "media_native", luaopen_media_native);
    preload(L, "themeapply",   luaopen_themeapply);
    preload(L, "svgicon",      luaopen_svgicon);
    preload(L, "pngimage",     luaopen_pngimage);
    preload(L, "appimages",    luaopen_appimages);
#ifdef LUNAR_HAVE_SCINTILLA
    /* Opened on first require, so a session that never shows code never
     * creates the Scintilla window class. */
    preload(L, "sci",          luaopen_sci);
#endif

    /* LuaSec TLS transport C modules (ssl.lua/https.lua glue is embedded). */
    preload(L, "ssl.core",     luaopen_ssl_core);
    preload(L, "ssl.context",  luaopen_ssl_context);
    preload(L, "ssl.x509",     luaopen_ssl_x509);
    preload(L, "ssl.config",   luaopen_ssl_config);

    /* Preload the embedded Lua modules (core and vendored pure-Lua libraries) */
    preload_lua_modules(L);

    /* A .lua path on the command line runs INSTEAD of the embedded application.
     *
     * This exists for the GUI diagnostic harnesses under scripts\ (see
     * scripts\motion_check.lua). Parts of the UI layer -- the layered motion
     * overlay, GDI snapshot capture -- need a real dialog and a real window
     * handle, so they cannot be reached from the busted suite, and the CLI
     * executable deliberately has no IUP at all.
     *
     * Everything above this point has already run, so a harness executes in
     * exactly the environment the shipped application does: same IUP, same
     * LuaJIT, same native modules, same embedded Lua tree. That is the whole
     * value -- a harness that ran in a different environment would not tell us
     * anything about production. */
    int status;
    if (argc > 1 && argv[1] && has_lua_suffix(argv[1])) {
        push_arg_table(L, argc, argv);
        status = luaL_dofile(L, argv[1]);
    } else {
        status = luaL_dostring(L, LUA_MAIN_SCRIPT);
    }

    if (status != LUA_OK) {
        const char *err = lua_tostring(L, -1);
        fatal(err ? err : "(unknown Lua error)");
    }

    /* Order matters: IupClose BEFORE lua_close. IupClose destroys every dialog
     * still alive, and iuplua's destroy callback (ldestroy_cb) reaches into the
     * lua_State to release each handle's callback references. Closing Lua first
     * left that callback dereferencing a freed state, and every exit ended in an
     * access violation (0xC0000005). The only Lua finalisers left to run after
     * this (MotionOverlay's snapshot guards) release GDI objects, not IUP ones. */
    IupClose();
    lua_close(L);
    return status == LUA_OK ? 0 : 1;
}

