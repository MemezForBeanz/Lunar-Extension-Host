/* The compositor's platform half: no overlay windows. Rendering and
 * snapshots-from-pixels work without them, and the app draws its overlays through
 * ImGui (core.imgui.native.compositor). */

#include <lua.h>
#include "compositor_internal.h"

static int supported(lua_State *L)
{
    lua_pushboolean(L, 0);
    lua_pushliteral(L, "no compositor backend in this host");
    return 2;
}

void compositor_backend_register(lua_State *L)
{
    lua_pushcfunction(L, supported);
    lua_setfield(L, -2, "supported");
}
