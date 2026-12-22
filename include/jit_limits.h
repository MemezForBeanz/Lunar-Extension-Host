/* LuaJIT's compiled-code limits for a program the size of Lunar.
 *
 * The defaults (about 1,000 traces) are meant for small scripts. Lunar's UI alone needs
 * some 3,000: with the defaults the cache fills, LuaJIT drops all compiled code and starts
 * over, several times a second, which was slower than not compiling at all. Memory is
 * taken as it is needed, 64 KB at a time; the limit is only a ceiling.
 * Measured in docs/imgui-performance-results.md. */
#ifndef LUNAR_JIT_LIMITS_H
#define LUNAR_JIT_LIMITS_H
#include <lua.h>
#include <lauxlib.h>

static void set_jit_limits(lua_State *L)
{
    if (luaL_dostring(L, "require('jit.opt').start('maxtrace=20000', 'maxmcode=65536')"))
        lua_pop(L, 1); /* a LuaJIT built without the compiler */
}
#endif
