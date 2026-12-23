/* nanosvg_impl.c
 *
 * Single translation unit that compiles the header-only NanoSVG parser and
 * rasterizer (vendor/nanosvg/{nanosvg,nanosvgrast}.h) into the host exe.
 *
 * NanoSVG ships as a "STB-style" single-header library: the declarations are
 * always visible, but the implementations only get compiled where the
 * NANOSVG_IMPLEMENTATION / NANOSVGRAST_IMPLEMENTATION macros are defined
 * before inclusion. This is that one place. Everywhere else in the codebase
 * that needs the declarations just includes the headers normally.
 *
 * Lunar exports nsvgParse/nsvgRasterize/etc. (src/LunarImGui.def; --export-dynamic on
 * Linux), so LuaJIT's FFI reaches them without Lua<->C glue (see
 * src/lua/core/ui/VectorIcon.lua).
 */
#define NANOSVG_IMPLEMENTATION
#define NANOSVGRAST_IMPLEMENTATION

#include "nanosvg.h"
#include "nanosvgrast.h"
