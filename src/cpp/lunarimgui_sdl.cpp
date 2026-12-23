// Linux native backend. The Lua/FFI ABI is shared with the Windows backend;
// SDL supplies input and windows, OpenGL3 renders the same owned draw lists.
#include <SDL3/SDL.h>
#include <SDL3/SDL_opengl.h>
#include <fontconfig/fontconfig.h>
#include <gdk-pixbuf/gdk-pixbuf.h>
#include <gio/gio.h>
#include "imgui.h"
#include "imgui_internal.h"
#include "backends/imgui_impl_sdl3.h"
#include "backends/imgui_impl_opengl3.h"
#include "lunarimgui_abi.h"
#include "lunar_glass_draw.h"
extern "C" {
#include <lua.h>
#include <lauxlib.h>
}
#include <algorithm>
#include <cmath>
#include <cfloat>
#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <cctype>
#include <clocale>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace {
struct Window {
    int id = 0, x = 0, y = 0, w = 1, h = 1;
    SDL_Window *native = nullptr;
    SDL_GLContext context = nullptr;
    ImDrawList *lists[2] = {};
    SDL_Surface *capture = nullptr;
    bool visible = false, close = false, drawn = false, positioned = false;
    bool overlay = false;
    bool underlay = false; /* a glass dialog: the main window's lists render under its own */
    int owner = 0;
    uint64_t order = 0;
};
struct Texture { GLuint gl; int refs = 1; };
struct State {
    Window main;
    std::vector<std::unique_ptr<Window>> windows;
    std::vector<ImFont*> fonts;
    std::unordered_map<std::string, int> font_ids;
    std::unordered_map<int, Texture> textures;
    std::vector<GLuint> retired_textures;
    std::vector<LunarUiEvent> pending, events;
    std::vector<std::string> chars, files, frame_chars, frame_files;
    std::vector<const char*> char_ptrs, file_ptrs;
    LunarUiFrame frame = {};
    float mx = -1, my = -1;
    bool down[3] = {}, inside = false, open = false, frame_open = false, wayland = false;
    bool quit = false;   // SDL_EVENT_QUIT: SIGTERM/SIGINT or the session ending, not a window close
    int next_window = 1, next_texture = 1, layer = 0, surface = 0, pointer_window = 0;
    int caption = 0;
    std::vector<SDL_Rect> nodrag;
    SDL_Cursor *cursor = nullptr;
    ImDrawList *scratch = nullptr;
    std::string shot;
    int shot_window = 0;
    bool shot_extend = false;
    uint64_t overlay_order = 0;
    SDL_Surface *icon = nullptr;
    bool icon_read = false;
    SDL_Tray *tray = nullptr;
    bool tray_wanted = false;
    GDBusConnection *bus = nullptr;
} g;

Window *window(int id) {
    if (id == 0) return &g.main;
    for (auto &w : g.windows) if (w->id == id) return w.get();
    return nullptr;
}
Window *from_sdl(SDL_WindowID id) {
    if (g.main.native && SDL_GetWindowID(g.main.native) == id) return &g.main;
    for (auto &w : g.windows) if (SDL_GetWindowID(w->native) == id) return w.get();
    return nullptr;
}
float density(Window *w) { float s = SDL_GetWindowPixelDensity(w->native); return s > 0 ? s : 1; }
float ui_scale(Window *w) { float s=w->native?SDL_GetWindowDisplayScale(w->native):SDL_GetDisplayContentScale(SDL_GetPrimaryDisplay());return s>0?s:1; }
void size(Window *w) { SDL_GetWindowSizeInPixels(w->native, &w->w, &w->h); }
void ensure_gui() {
    if (ImGui::GetCurrentContext()) return;
    IMGUI_CHECKVERSION(); ImGui::CreateContext();
    /* Rounded edges: anti-aliased fills and lines (ImGui's defaults, said here so nothing
       turns them off), and arcs at half ImGui's default error, so corners of 17 px radius
       and more get up to twice the segments instead of visible steps */
    { ImGuiStyle &st = ImGui::GetStyle();
      st.AntiAliasedFill = st.AntiAliasedLines = st.AntiAliasedLinesUseTex = true;
      st.CircleTessellationMaxError = 0.15f; }
    auto &io = ImGui::GetIO(); io.IniFilename = nullptr; io.LogFilename = nullptr;
    io.ConfigFlags |= ImGuiConfigFlags_NoMouseCursorChange;
    io.BackendFlags |= ImGuiBackendFlags_RendererHasTextures;
    g.fonts.push_back(io.Fonts->AddFontDefault());
}
ImFont *font(int id) { ensure_gui(); return id >= 0 && id < (int)g.fonts.size() ? g.fonts[id] : g.fonts[0]; }
ImDrawList *list(int id, int layer) {
    Window *w = window(id); if (!w) w = &g.main;
    int n = layer == 1 ? 1 : 0;
    if (!w->lists[n]) {
        w->lists[n] = IM_NEW(ImDrawList)(ImGui::GetDrawListSharedData());
        w->lists[n]->_ResetForNewFrame();
        w->lists[n]->PushTexture(ImGui::GetIO().Fonts->TexRef);
        w->lists[n]->PushClipRect(ImVec2(-32768,-32768),ImVec2(32768,32768));
    }
    return w->lists[n];
}
ImDrawList *scratch_list(){
    if(!g.scratch)g.scratch=IM_NEW(ImDrawList)(ImGui::GetDrawListSharedData());
    g.scratch->_ResetForNewFrame();g.scratch->PushClipRectFullScreen();return g.scratch;
}
void reset_list(Window *w) {
    for (int n = 0; n < 2; ++n) {
        auto dl = list(w->id, n); dl->_ResetForNewFrame();
        dl->PushTexture(ImGui::GetIO().Fonts->TexRef);
        dl->PushClipRect(ImVec2(-32768, -32768), ImVec2(32768, 32768));
    }
    w->drawn = false;
}
void destroy(Window *w) {
    if(w->capture){SDL_DestroySurface(w->capture);w->capture=nullptr;}
    for (auto &dl : w->lists) { if (dl) IM_DELETE(dl); dl = nullptr; }
    if (w->context) SDL_GL_DestroyContext(w->context);
    if (w->native) SDL_DestroyWindow(w->native);
    w->context = nullptr; w->native = nullptr;
}
int modifiers() {
    auto m = SDL_GetModState();
    return ((m & SDL_KMOD_SHIFT) ? 1 : 0) | ((m & SDL_KMOD_CTRL) ? 2 : 0)
        | ((m & SDL_KMOD_ALT) ? 4 : 0) | ((m & SDL_KMOD_GUI) ? 8 : 0)
        | (g.down[0] ? 16 : 0) | (g.down[1] ? 32 : 0) | (g.down[2] ? 64 : 0);
}
int key(SDL_Keycode k) {
    if (k >= SDLK_F1 && k <= SDLK_F12) return 0xffbe + (int)(k - SDLK_F1);
    switch (k) {
    case SDLK_ESCAPE: return 0xff1b; case SDLK_DELETE: return 0xffff;
    case SDLK_LEFT: return 0xff51; case SDLK_UP: return 0xff52;
    case SDLK_RIGHT: return 0xff53; case SDLK_DOWN: return 0xff54;
    case SDLK_HOME: return 0xff50; case SDLK_END: return 0xff57;
    case SDLK_PAGEUP: return 0xff55; case SDLK_PAGEDOWN: return 0xff56;
    case SDLK_INSERT: return 0xff63; case SDLK_TAB: return 9;
    case SDLK_RETURN: case SDLK_KP_ENTER: return 13; case SDLK_BACKSPACE: return 8;
    default: return k < 128 ? (int)k : 0;
    }
}
void emit(Window *w, int type, int button = 0, int code = 0, float dx = 0, float dy = 0) {
    g.pending.push_back({type, button, modifiers() | ((w ? w->id : 0) << 8), code, g.mx, g.my, dx, dy});
}
void process(const SDL_Event &e) {
    ImGui_ImplSDL3_ProcessEvent(&e);
    Window *w = nullptr;
    // The shared windowID is at the same offset in SDL's window/input events.
    if (e.type >= SDL_EVENT_WINDOW_FIRST && e.type <= SDL_EVENT_WINDOW_LAST) w = from_sdl(e.window.windowID);
    if (e.type == SDL_EVENT_QUIT) { g.quit = true; return; }
    if (e.type == SDL_EVENT_WINDOW_FOCUS_LOST && w && !w->overlay) emit(w, 11);
    if (e.type == SDL_EVENT_WINDOW_CLOSE_REQUESTED && w) { w->close = true; return; }
    if (e.type == SDL_EVENT_WINDOW_MOUSE_LEAVE) {
        if (!g.down[0] && !g.down[1] && !g.down[2]) { g.inside = false; g.mx = g.my = -1; emit(w, 8); }
    } else if (e.type == SDL_EVENT_MOUSE_MOTION || e.type == SDL_EVENT_MOUSE_BUTTON_DOWN || e.type == SDL_EVENT_MOUSE_BUTTON_UP) {
        SDL_WindowID id = e.type == SDL_EVENT_MOUSE_MOTION ? e.motion.windowID : e.button.windowID;
        w = from_sdl(id); if (!w) return;
        float s = density(w);
        g.mx = w->x + (e.type == SDL_EVENT_MOUSE_MOTION ? e.motion.x : e.button.x) * s;
        g.my = w->y + (e.type == SDL_EVENT_MOUSE_MOTION ? e.motion.y : e.button.y) * s;
        g.inside = true; g.pointer_window = w->id;
        if (e.type == SDL_EVENT_MOUSE_MOTION) emit(w, 1);
        else {
            int b = e.button.button == SDL_BUTTON_LEFT ? 1 : e.button.button == SDL_BUTTON_MIDDLE ? 2 : e.button.button == SDL_BUTTON_RIGHT ? 3 : 0;
            if (!b) return;
            bool down = e.type == SDL_EVENT_MOUSE_BUTTON_DOWN; g.down[b-1] = down;
            emit(w, down ? 2 : 3, b + ((down && e.button.clicks == 2) ? 8 : 0));
            SDL_CaptureMouse(down);
        }
    } else if (e.type == SDL_EVENT_MOUSE_WHEEL) {
        w = from_sdl(e.wheel.windowID); float direction = e.wheel.direction == SDL_MOUSEWHEEL_FLIPPED ? -1 : 1;
        emit(w, 4, 0, 0, e.wheel.x * direction, e.wheel.y * direction);
    } else if (e.type == SDL_EVENT_KEY_DOWN || e.type == SDL_EVENT_KEY_UP) {
        w = from_sdl(e.key.windowID); int code = key(e.key.key);
        if (code) emit(w, e.type == SDL_EVENT_KEY_DOWN ? 5 : 6, 0, code);
    } else if (e.type == SDL_EVENT_TEXT_INPUT) {
        w = from_sdl(e.text.windowID);
        g.chars.emplace_back(e.text.text); emit(w, 7, 0, (int)g.chars.size()-1);
    } else if (e.type == SDL_EVENT_DROP_FILE) {
        w = from_sdl(e.drop.windowID);
        g.files.emplace_back(e.drop.data); emit(w, 9, 0, (int)g.files.size()-1);
    }
}
/* What the desktop knows Lunar by, set before SDL connects to it: the X11 window class and
   the Wayland app id match StartupWMClass in the .desktop file, so the panel groups the
   windows under the Lunar launcher. Closing the last window is CLOSE_CB's decision
   (core.ui.BackgroundWindow), so SDL must not turn it into a quit by itself. */
bool init_video() {
    SDL_SetAppMetadataProperty(SDL_PROP_APP_METADATA_NAME_STRING, "Lunar");
    SDL_SetAppMetadataProperty(SDL_PROP_APP_METADATA_IDENTIFIER_STRING, "Lunar");
    SDL_SetHint(SDL_HINT_QUIT_ON_LAST_WINDOW_CLOSE, "0");
    return SDL_Init(SDL_INIT_VIDEO);
}
/* The app icon beside the executable, for every window and the tray; null when missing. */
SDL_Surface *app_icon() {
    if (g.icon_read) return g.icon;
    g.icon_read = true;
    const char *base = SDL_GetBasePath();
    std::string path = std::string(base ? base : "") + "assets/app-icon/lunar-128.png";
    GdkPixbuf *file = gdk_pixbuf_new_from_file(path.c_str(), nullptr);
    if (!file) return nullptr;
    GdkPixbuf *rgba = gdk_pixbuf_add_alpha(file, FALSE, 0, 0, 0);
    g_object_unref(file);
    if (!rgba) return nullptr;
    SDL_Surface *view = SDL_CreateSurfaceFrom(gdk_pixbuf_get_width(rgba), gdk_pixbuf_get_height(rgba),
        SDL_PIXELFORMAT_RGBA32, gdk_pixbuf_get_pixels(rgba), gdk_pixbuf_get_rowstride(rgba));
    if (view) { g.icon = SDL_DuplicateSurface(view); SDL_DestroySurface(view); }
    g_object_unref(rgba);
    return g.icon;
}
/* Is something showing tray icons? Without a StatusNotifier host (plain GNOME, for one) an
   icon can be created but nobody ever sees it. */
bool tray_host() {
    if (!g.bus) {
        g.bus = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, nullptr);
        if (!g.bus) return false;
        g_dbus_connection_set_exit_on_close(g.bus, FALSE);   // GIO's default ends the process
    }
    GVariant *reply = g_dbus_connection_call_sync(g.bus, "org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher",
        "org.freedesktop.DBus.Properties", "Get",
        g_variant_new("(ss)", "org.kde.StatusNotifierWatcher", "IsStatusNotifierHostRegistered"),
        G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NO_AUTO_START, 500, nullptr, nullptr);
    if (!reply) return false;
    GVariant *value = nullptr;
    g_variant_get(reply, "(v)", &value);
    bool registered = g_variant_is_of_type(value, G_VARIANT_TYPE_BOOLEAN) && g_variant_get_boolean(value);
    g_variant_unref(value); g_variant_unref(reply);
    return registered;
}
/* "Open Lunar" is a click on the icon (TRAYCLICK_CB); the user event wakes l_wait. */
void SDLCALL tray_open(void *, SDL_TrayEntry *) {
    emit(&g.main, 10, 1, 0, 1, 0);
    SDL_Event e = {}; e.type = SDL_EVENT_USER; SDL_PushEvent(&e);
}
void SDLCALL tray_quit(void *, SDL_TrayEntry *) {
    SDL_Event e = {}; e.type = SDL_EVENT_QUIT; SDL_PushEvent(&e);
}
void tray_show() {
    if (g.tray || !tray_host()) return;
    // GTK, which SDL loads for the tray, switches the process to the user's locale; Lua
    // reads and writes numbers with the C one.
    std::string locale = std::setlocale(LC_ALL, nullptr);
    g.tray = SDL_CreateTray(app_icon(), "Lunar Extension Host");
    std::setlocale(LC_ALL, locale.c_str());
    if (!g.tray) return;
    SDL_TrayMenu *menu = SDL_CreateTrayMenu(g.tray);
    if (!menu) { SDL_DestroyTray(g.tray); g.tray = nullptr; return; }
    if (auto item = SDL_InsertTrayEntryAt(menu, -1, "Open Lunar", SDL_TRAYENTRY_BUTTON)) SDL_SetTrayEntryCallback(item, tray_open, nullptr);
    SDL_InsertTrayEntryAt(menu, -1, nullptr, SDL_TRAYENTRY_BUTTON);
    if (auto item = SDL_InsertTrayEntryAt(menu, -1, "Quit Lunar", SDL_TRAYENTRY_BUTTON)) SDL_SetTrayEntryCallback(item, tray_quit, nullptr);
}
void tray_hide() { if (g.tray) SDL_DestroyTray(g.tray); g.tray = nullptr; }
// SDL runs one GLib iteration per pump; opening the tray's menu takes several.
void tray_pump() { if (g.tray) for (int i = 0; i < 16 && g_main_context_iteration(nullptr, FALSE); ++i) {} }

int field(lua_State *L, int table, const char *name, int fallback) {
    lua_getfield(L, table, name); int n = (int)luaL_optinteger(L, -1, fallback); lua_pop(L, 1); return n;
}
bool flag(lua_State *L, int table, const char *name, bool fallback = false) {
    lua_getfield(L, table, name); bool b = lua_isnil(L, -1) ? fallback : lua_toboolean(L, -1); lua_pop(L, 1); return b;
}
std::string strfield(lua_State *L, int table, const char *name, const char *fallback = "") {
    lua_getfield(L, table, name); std::string s = luaL_optstring(L, -1, fallback); lua_pop(L, 1); return s;
}
SDL_HitTestResult hit(SDL_Window *, const SDL_Point *point, void *) {
    int x = (int)(point->x * density(&g.main)), y = (int)(point->y * density(&g.main));
    int edge = 6;
    if (x < edge && y < edge) return SDL_HITTEST_RESIZE_TOPLEFT;
    if (x >= g.main.w-edge && y < edge) return SDL_HITTEST_RESIZE_TOPRIGHT;
    if (x < edge && y >= g.main.h-edge) return SDL_HITTEST_RESIZE_BOTTOMLEFT;
    if (x >= g.main.w-edge && y >= g.main.h-edge) return SDL_HITTEST_RESIZE_BOTTOMRIGHT;
    if (y < edge) return SDL_HITTEST_RESIZE_TOP;
    if (y >= g.main.h-edge) return SDL_HITTEST_RESIZE_BOTTOM;
    if (x < edge) return SDL_HITTEST_RESIZE_LEFT;
    if (x >= g.main.w-edge) return SDL_HITTEST_RESIZE_RIGHT;
    if (y < g.caption) {
        for (auto r : g.nodrag) if (x >= r.x && y >= r.y && x < r.x+r.w && y < r.y+r.h) return SDL_HITTEST_NORMAL;
        return SDL_HITTEST_DRAGGABLE;
    }
    return SDL_HITTEST_NORMAL;
}
int l_open(lua_State *L) {
    ensure_gui();
    if (g.open) { lua_pushboolean(L, true); return 1; }
    if (!init_video()) { lua_pushnil(L); lua_pushstring(L, SDL_GetError()); return 2; }
    g.wayland = std::strcmp(SDL_GetCurrentVideoDriver(), "wayland") == 0;
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_CORE);
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, 3); SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, 3);
    SDL_GL_SetAttribute(SDL_GL_DOUBLEBUFFER, 1);
    auto title = strfield(L, 1, "title", "Lunar");
    SDL_WindowFlags flags = SDL_WINDOW_OPENGL | SDL_WINDOW_RESIZABLE | SDL_WINDOW_HIGH_PIXEL_DENSITY;
    if (flag(L, 1, "hidden")) flags |= SDL_WINDOW_HIDDEN;
    if (flag(L, 1, "maximized")) flags |= SDL_WINDOW_MAXIMIZED;
    if (flag(L, 1, "borderless")) flags |= SDL_WINDOW_BORDERLESS;
    g.main.native = SDL_CreateWindow(title.c_str(), field(L,1,"w",1280), field(L,1,"h",800), flags);
    if (g.main.native) g.main.context = SDL_GL_CreateContext(g.main.native);
    if (!g.main.native || !g.main.context) { destroy(&g.main); lua_pushnil(L); lua_pushstring(L,SDL_GetError()); return 2; }
    if (!ImGui_ImplSDL3_InitForOpenGL(g.main.native, g.main.context) || !ImGui_ImplOpenGL3_Init("#version 330")) {
        destroy(&g.main); lua_pushnil(L); lua_pushliteral(L,"cannot initialise ImGui SDL/OpenGL backends"); return 2;
    }
    if (auto icon = app_icon()) SDL_SetWindowIcon(g.main.native, icon);
    ImGui_ImplSDL3_SetMouseCaptureMode(ImGui_ImplSDL3_MouseCaptureMode_Disabled);
    SDL_GL_SetSwapInterval(std::getenv("LUNAR_VSYNC") && std::strcmp(std::getenv("LUNAR_VSYNC"),"0")==0 ? 0 : 1);
    SDL_StartTextInput(g.main.native);
    g.open = true; g.main.visible = true; size(&g.main);
    lua_pushboolean(L,true); return 1;
}
int l_close(lua_State *) {
    tray_hide(); g.tray_wanted = false;
    if (g.icon) { SDL_DestroySurface(g.icon); g.icon = nullptr; }
    g.icon_read = false;
    if (g.open) {
        SDL_GL_MakeCurrent(g.main.native,g.main.context);
        for (auto &t : g.textures) glDeleteTextures(1,&t.second.gl);
        for (auto t : g.retired_textures) glDeleteTextures(1,&t);
        g.retired_textures.clear();
        g.textures.clear();
        ImGui_ImplOpenGL3_Shutdown(); ImGui_ImplSDL3_Shutdown();
        for (auto &w : g.windows) destroy(w.get());
        g.windows.clear(); destroy(&g.main); g.open=false;
    }
    if (g.cursor) { SDL_DestroyCursor(g.cursor); g.cursor=nullptr; }
    if(g.scratch){IM_DELETE(g.scratch);g.scratch=nullptr;}
    if (ImGui::GetCurrentContext()) ImGui::DestroyContext();
    g.fonts.clear(); g.font_ids.clear(); g.pending.clear(); g.events.clear();
    g.chars.clear(); g.files.clear(); g.down[0]=g.down[1]=g.down[2]=false;
    g.frame_open=false; g.main.close=false; SDL_Quit(); return 0;
}
int l_alive(lua_State *L) { lua_pushboolean(L,g.open); return 1; }
// The app is asked to end (a signal or the session), as opposed to its window closing.
int l_quit_requested(lua_State *L) { lua_pushboolean(L,g.quit); g.quit=false; return 1; }
int l_now(lua_State *L) { lua_pushnumber(L,SDL_GetTicksNS()/1e9); return 1; }
int l_wait(lua_State *L) {
    double left = std::min(60000.0,std::max(0.0,luaL_optnumber(L,1,0.016)*1000));
    SDL_Event e; bool got;
    do {   // the tray's D-Bus traffic does not wake SDL: look at it ten times a second
        double step = g.tray ? std::min(left,100.0) : left;
        got = SDL_WaitEventTimeout(&e,(Sint32)step);
        tray_pump(); left -= step;
    } while (!got && left > 0);
    if (got) process(e);
    lua_pushboolean(L,got); return 1;
}
int l_frame_begin(lua_State *L) {
    SDL_GL_MakeCurrent(g.main.native,g.main.context);
    tray_pump();
    SDL_Event e; while (SDL_PollEvent(&e)) process(e);
    int oldw=g.main.w, oldh=g.main.h; size(&g.main);
    ImGui_ImplOpenGL3_NewFrame(); ImGui_ImplSDL3_NewFrame();
    auto &io=ImGui::GetIO(); io.DisplaySize=ImVec2((float)g.main.w,(float)g.main.h); io.DisplayFramebufferScale=ImVec2(1,1);
    ImGui::NewFrame(); reset_list(&g.main);
    for (auto &w:g.windows) reset_list(w.get());
    g.events.swap(g.pending); g.pending.clear();
    g.frame_chars.swap(g.chars);g.chars.clear();g.frame_files.swap(g.files);g.files.clear();
    g.char_ptrs.clear();for(auto &s:g.frame_chars)g.char_ptrs.push_back(s.c_str());
    g.file_ptrs.clear();for(auto &s:g.frame_files)g.file_ptrs.push_back(s.c_str());
    auto &f=g.frame;f.w=g.main.w;f.h=g.main.h;f.scale=ui_scale(&g.main);
    f.focused=SDL_GetKeyboardFocus()!=nullptr; f.resized=oldw!=f.w||oldh!=f.h;
    f.minimized=(SDL_GetWindowFlags(g.main.native)&SDL_WINDOW_MINIMIZED)!=0;f.close_requested=g.main.close;
    g.main.close=false;f.inside=g.inside;f.mx=g.mx;f.my=g.my;
    f.nevents=(int)g.events.size();f.events=g.events.data();f.nchars=(int)g.char_ptrs.size();f.chars=g.char_ptrs.data();
    f.nfiles=(int)g.file_ptrs.size();f.files=g.file_ptrs.data();
    g.frame_open=true;g.layer=g.surface=0;
    lua_pushlightuserdata(L,&f);return 1;
}
void screenshot(Window *w) {
    if(g.shot.empty()||(g.shot_window!=w->id&&(!w->overlay||w->owner!=g.shot_window)))return;
    SDL_Surface *s=SDL_CreateSurface(w->w,w->h,SDL_PIXELFORMAT_RGBA32);
    if(s){glPixelStorei(GL_PACK_ALIGNMENT,1);glReadPixels(0,0,w->w,w->h,GL_RGBA,GL_UNSIGNED_BYTE,s->pixels);
        std::vector<unsigned char> row((size_t)s->pitch);
        for(int y=0;y<s->h/2;++y){auto a=(unsigned char*)s->pixels+y*s->pitch;auto b=(unsigned char*)s->pixels+(s->h-y-1)*s->pitch;
            std::memcpy(row.data(),a,s->pitch);std::memcpy(a,b,s->pitch);std::memcpy(b,row.data(),s->pitch);}
        if(w->capture)SDL_DestroySurface(w->capture);w->capture=s;}
}
void save_screenshot(){
    if(g.shot.empty())return;
    auto owner=window(g.shot_window);
    if(owner&&owner->capture){
        int x=owner->x,y=owner->y,x2=x+owner->w,y2=y+owner->h;
        if(g.shot_extend)for(auto &p:g.windows)if(p->overlay&&p->visible&&p->owner==owner->id&&p->capture){x=std::min(x,p->x);y=std::min(y,p->y);x2=std::max(x2,p->x+p->w);y2=std::max(y2,p->y+p->h);}
        auto image=SDL_CreateSurface(x2-x,y2-y,SDL_PIXELFORMAT_RGBA32);
        if(image){
            SDL_FillSurfaceRect(image,nullptr,SDL_MapSurfaceRGBA(image,64,0,64,255));
            SDL_Rect dst={owner->x-x,owner->y-y,owner->w,owner->h};SDL_SetSurfaceBlendMode(owner->capture,SDL_BLENDMODE_NONE);SDL_BlitSurface(owner->capture,nullptr,image,&dst);
            std::vector<Window*> overlays;
            for(auto &p:g.windows)if(p->overlay&&p->visible&&p->owner==owner->id&&p->capture)overlays.push_back(p.get());
            std::sort(overlays.begin(),overlays.end(),[](Window *a,Window *b){return a->order<b->order;});
            for(auto p:overlays){
                dst={p->x-x,p->y-y,p->w,p->h};SDL_SetSurfaceBlendMode(p->capture,SDL_BLENDMODE_BLEND_PREMULTIPLIED);SDL_BlitSurface(p->capture,nullptr,image,&dst);
            }
            SDL_SaveBMP(image,g.shot.c_str());SDL_DestroySurface(image);
        }
    }
    if(g.main.capture){SDL_DestroySurface(g.main.capture);g.main.capture=nullptr;}
    for(auto &p:g.windows)if(p->capture){SDL_DestroySurface(p->capture);p->capture=nullptr;}
    g.shot.clear();
}
void render(Window *w) {
    if(!w->visible||(SDL_GetWindowFlags(w->native)&SDL_WINDOW_MINIMIZED))return;
    SDL_GL_MakeCurrent(w->native,w->context);size(w);
    ImDrawData dd;dd.Valid=true;dd.DisplayPos=ImVec2((float)w->x,(float)w->y);
    dd.DisplaySize=ImVec2((float)w->w,(float)w->h);dd.FramebufferScale=ImVec2(1,1);
    dd.Textures=&ImGui::GetPlatformIO().Textures;
    auto append=[&](ImDrawList *dl){if(!dl)return;dl->_PopUnusedDrawCmd();for(auto &cmd:dl->CmdBuffer){cmd.ClipRect.x=std::max(cmd.ClipRect.x,(float)w->x);cmd.ClipRect.y=std::max(cmd.ClipRect.y,(float)w->y);cmd.ClipRect.z=std::min(cmd.ClipRect.z,(float)(w->x+w->w));cmd.ClipRect.w=std::min(cmd.ClipRect.w,(float)(w->y+w->h));}if(dl->CmdBuffer.Size){dd.CmdLists.push_back(dl);dd.TotalVtxCount+=dl->VtxBuffer.Size;dd.TotalIdxCount+=dl->IdxBuffer.Size;}};
    /* under a glass dialog: the main lists as they are (the viewport clips them), unclamped,
       since the main window has already been rendered from the same lists */
    if(w->id!=0&&w->underlay){
        auto borrow=[&](ImDrawList *dl){if(dl&&dl->CmdBuffer.Size){dd.CmdLists.push_back(dl);dd.TotalVtxCount+=dl->VtxBuffer.Size;dd.TotalIdxCount+=dl->IdxBuffer.Size;}};
        borrow(g.main.lists[0]);
        for(auto dl:ImGui::GetDrawData()->CmdLists)borrow(dl);
    }
    append(w->lists[0]);
    if(w->id==0)for(auto dl:ImGui::GetDrawData()->CmdLists)append(dl);
    append(w->lists[1]);
    glViewport(0,0,w->w,w->h);glClearColor(0,0,0,w->overlay?0.0f:1.0f);glClear(GL_COLOR_BUFFER_BIT);
    ImGui_ImplOpenGL3_RenderDrawData(&dd);screenshot(w);SDL_GL_SwapWindow(w->native);
}
int l_frame_end(lua_State *) {
    if(!g.frame_open)return 0;
    ImGui::Render();render(&g.main);for(auto &w:g.windows)if(w->drawn)render(w.get());
    save_screenshot();
    SDL_GL_MakeCurrent(g.main.native,g.main.context);
    for(auto t:g.retired_textures)glDeleteTextures(1,&t);
    g.retired_textures.clear();g.frame_open=false;return 0;
}
int l_font_find(lua_State *L) {
    FcPattern *p=FcPatternCreate();
    FcPatternAddString(p,FC_FAMILY,(FcChar8*)luaL_checkstring(L,1));
    FcPatternAddInteger(p,FC_WEIGHT,lua_toboolean(L,2)?FC_WEIGHT_BOLD:FC_WEIGHT_REGULAR);
    FcPatternAddInteger(p,FC_SLANT,lua_toboolean(L,3)?FC_SLANT_ITALIC:FC_SLANT_ROMAN);
    FcConfigSubstitute(nullptr,p,FcMatchPattern);FcDefaultSubstitute(p);FcResult result;
    FcPattern *match=FcFontMatch(nullptr,p,&result);FcChar8 *path=nullptr;
    if(match&&FcPatternGetString(match,FC_FILE,0,&path)==FcResultMatch)lua_pushstring(L,(char*)path);else lua_pushnil(L);
    if(match)FcPatternDestroy(match);FcPatternDestroy(p);return 1;
}
int l_font_load(lua_State *L) {
    std::string path=luaL_checkstring(L,1);auto found=g.font_ids.find(path);
    if(found!=g.font_ids.end()){lua_pushinteger(L,found->second);return 1;}
    ensure_gui();FILE *f=std::fopen(path.c_str(),"rb");if(!f){lua_pushnil(L);return 1;}std::fclose(f);
    ImFont *face=ImGui::GetIO().Fonts->AddFontFromFileTTF(path.c_str(),13.0f);
    if(!face){lua_pushnil(L);return 1;}int id=(int)g.fonts.size();g.fonts.push_back(face);g.font_ids[path]=id;lua_pushinteger(L,id);return 1;
}
int l_font_metrics(lua_State *L) {
    auto f=font((int)luaL_checkinteger(L,1));float px=(float)luaL_checknumber(L,2);auto b=f->GetFontBaked(px);
    lua_pushnumber(L,b->Ascent);lua_pushnumber(L,-b->Descent);lua_pushnumber(L,b->Ascent-b->Descent);
    lua_pushnumber(L,f->CalcTextSizeA(px,FLT_MAX,0,"x").x);return 4;
}
int l_font_private(lua_State *L){lua_pushboolean(L,FcConfigAppFontAddFile(nullptr,(const FcChar8*)luaL_checkstring(L,1)));return 1;}
int l_font_names(lua_State *L){
    int count=0;FcPattern *p=FcFreeTypeQuery((const FcChar8*)luaL_checkstring(L,1),0,nullptr,&count);
    if(!p){lua_pushnil(L);return 1;}lua_newtable(L);
    const char *keys[]={FC_FAMILY,FC_STYLE,FC_FULLNAME};int ids[]={1,2,4};
    for(int n=0;n<3;n++){FcChar8 *s;if(FcPatternGetString(p,keys[n],0,&s)==FcResultMatch){lua_pushstring(L,(char*)s);lua_rawseti(L,-2,ids[n]);}}
    FcPatternDestroy(p);return 1;
}
int upload(const unsigned char *data,int w,int h) {
    if(!g.open||w<=0||h<=0)return 0;
    SDL_GL_MakeCurrent(g.main.native,g.main.context);
    GLuint gl;glGenTextures(1,&gl);glBindTexture(GL_TEXTURE_2D,gl);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_LINEAR);glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_S,GL_CLAMP_TO_EDGE);glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_T,GL_CLAMP_TO_EDGE);
    glPixelStorei(GL_UNPACK_ALIGNMENT,1);glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA,w,h,0,GL_RGBA,GL_UNSIGNED_BYTE,data);
    int id=g.next_texture++;g.textures.emplace(id,Texture{gl,1});return id;
}
int l_texture(lua_State *L){size_t n;auto p=(const unsigned char*)luaL_checklstring(L,1,&n);int w=(int)luaL_checkinteger(L,2),h=(int)luaL_checkinteger(L,3);
    if(w<=0||h<=0||w>32768||h>32768||n<(size_t)w*h*4){lua_pushnil(L);return 1;}int id=upload(p,w,h);if(id)lua_pushinteger(L,id);else lua_pushnil(L);return 1;}
void free_texture(int id){auto t=g.textures.find(id);if(t!=g.textures.end()&&--t->second.refs==0){
    if(g.frame_open)g.retired_textures.push_back(t->second.gl);
    else{SDL_GL_MakeCurrent(g.main.native,g.main.context);glDeleteTextures(1,&t->second.gl);}
    g.textures.erase(t);}}
int l_texture_free(lua_State *L){free_texture((int)luaL_checkinteger(L,1));return 0;}
int l_texture_retain(lua_State *L){auto t=g.textures.find((int)luaL_checkinteger(L,1));if(t!=g.textures.end())++t->second.refs;return 0;}
int l_clipboard_get(lua_State *L){char *s=SDL_GetClipboardText();lua_pushstring(L,s?s:"");SDL_free(s);return 1;}
int l_clipboard_set(lua_State *L){SDL_SetClipboardText(luaL_checkstring(L,1));return 0;}
int l_cursor_pos(lua_State *L){
    float x=0,y=0;
    if(g.wayland){x=g.mx;y=g.my;}else SDL_GetGlobalMouseState(&x,&y);
    lua_pushnumber(L,x);lua_pushnumber(L,y);return 2;
}
int l_cursor(lua_State *L){std::string name=luaL_checkstring(L,1);for(auto &ch:name)ch=(char)std::tolower((unsigned char)ch);const char *s=name.c_str();SDL_SystemCursor c=SDL_SYSTEM_CURSOR_DEFAULT;
    if(name=="none"){SDL_HideCursor();return 0;}SDL_ShowCursor();
    if(!std::strcmp(s,"text")||name=="ibeam")c=SDL_SYSTEM_CURSOR_TEXT;
    else if(name=="hand")c=SDL_SYSTEM_CURSOR_POINTER;
    else if(name=="resize_ew"||name=="sizewe")c=SDL_SYSTEM_CURSOR_EW_RESIZE;
    else if(name=="resize_ns"||name=="sizens")c=SDL_SYSTEM_CURSOR_NS_RESIZE;
    else if(name=="resize_all"||name=="sizeall"||name=="move")c=SDL_SYSTEM_CURSOR_MOVE;
    else if(name=="sizenwse")c=SDL_SYSTEM_CURSOR_NWSE_RESIZE;
    else if(name=="sizenesw")c=SDL_SYSTEM_CURSOR_NESW_RESIZE;
    else if(name=="wait")c=SDL_SYSTEM_CURSOR_WAIT;
    else if(name=="no")c=SDL_SYSTEM_CURSOR_NOT_ALLOWED;
    else if(name=="cross")c=SDL_SYSTEM_CURSOR_CROSSHAIR;
    static SDL_SystemCursor previous=SDL_SYSTEM_CURSOR_COUNT;
    if(c!=previous){auto next=SDL_CreateSystemCursor(c);if(next){SDL_SetCursor(next);if(g.cursor)SDL_DestroyCursor(g.cursor);g.cursor=next;previous=c;}}return 0;
}
int l_renderer(lua_State *L){lua_newtable(L);lua_pushliteral(L,"opengl3");lua_setfield(L,-2,"backend");lua_pushstring(L,SDL_GetCurrentVideoDriver());lua_setfield(L,-2,"video_driver");
    if(g.open){lua_pushstring(L,(const char*)glGetString(GL_RENDERER));lua_setfield(L,-2,"adapter");}return 1;}
int l_screenshot(lua_State *L){g.shot=luaL_checkstring(L,1);g.shot_window=(int)luaL_optinteger(L,6,0);g.shot_extend=lua_toboolean(L,7);lua_pushboolean(L,true);return 1;}

/* What a file dialog answers. SDL calls back from the event pump (the desktop portal) or from
   a thread of its own (zenity), possibly after Lunar stopped waiting: both sides own it. */
struct Dialog {
    std::mutex lock;
    bool done = false, failed = false;
    std::string error;
    std::vector<std::string> files;
};
void SDLCALL dialog_done(void *user, const char *const *files, int) {
    auto owner = static_cast<std::shared_ptr<Dialog>*>(user);
    {
        auto &d = **owner; std::lock_guard<std::mutex> hold(d.lock);
        if (!files) { d.failed = true; d.error = SDL_GetError(); }
        else for (; *files; ++files) if (**files) d.files.emplace_back(*files);   // zenity cancels with ""
        d.done = true;
    }
    delete owner;
}
/* "Text files|*.txt;*.md|All files|*.*|" as SDL's { name, "txt;md" } pairs; a pattern that is
   not a plain extension becomes "*", which SDL accepts. */
std::vector<std::pair<std::string, std::string>> dialog_filters(const std::string &spec) {
    std::vector<std::string> parts;
    for (size_t from = 0; from < spec.size();) {
        size_t bar = spec.find('|', from); if (bar == std::string::npos) bar = spec.size();
        parts.push_back(spec.substr(from, bar - from)); from = bar + 1;
    }
    std::vector<std::pair<std::string, std::string>> out;
    for (size_t n = 0; n + 1 < parts.size(); n += 2) {
        std::string list;
        const std::string &patterns = parts[n + 1];
        for (size_t from = 0; from < patterns.size() && list != "*";) {
            size_t end = patterns.find(';', from); if (end == std::string::npos) end = patterns.size();
            std::string one = patterns.substr(from, end - from); from = end + 1;
            if (one.empty()) continue;
            bool plain = one.size() > 2 && one.compare(0, 2, "*.") == 0;
            for (size_t i = 2; plain && i < one.size(); ++i)
                plain = std::isalnum((unsigned char)one[i]) || std::strchr("-_.", one[i]);
            list = plain ? (list.empty() ? "" : list + ";") + one.substr(2) : "*";
        }
        out.emplace_back(parts[n], list.empty() ? "*" : list);
    }
    return out;
}
/* file_dialog(options) -> path | { path, ... } | nil when cancelled | nil, why it can't be shown.
   Waits like the Windows dialog does; Lunar's windows ignore input meanwhile. */
int l_file_dialog(lua_State *L) {
    luaL_checktype(L, 1, LUA_TTABLE);
    auto type = strfield(L, 1, "type"), title = strfield(L, 1, "title"), folder = strfield(L, 1, "directory");
    for (auto &ch : type) ch = (char)std::tolower((unsigned char)ch);
    if (folder.empty()) {   // FILE may name one; SDL has no way to pass a suggested file name on
        auto file = strfield(L, 1, "file"); auto slash = file.rfind('/');
        if (slash != std::string::npos) folder = file.substr(0, slash);
    }
    if (!folder.empty() && folder.back() != '/') folder += '/';
    auto names = dialog_filters(strfield(L, 1, "filter"));
    std::vector<SDL_DialogFileFilter> filters;
    for (auto &f : names) filters.push_back({f.first.c_str(), f.second.c_str()});
    auto kind = type == "save" ? SDL_FILEDIALOG_SAVEFILE : type == "dir" ? SDL_FILEDIALOG_OPENFOLDER : SDL_FILEDIALOG_OPENFILE;

    Window *parent = nullptr;
    if (auto focused = SDL_GetKeyboardFocus()) parent = from_sdl(SDL_GetWindowID(focused));
    if (parent && parent->overlay) parent = window(parent->owner);
    if (!parent && g.open && !(SDL_GetWindowFlags(g.main.native) & SDL_WINDOW_HIDDEN)) parent = &g.main;

    SDL_PropertiesID props = SDL_CreateProperties();
    if (parent) SDL_SetPointerProperty(props, SDL_PROP_FILE_DIALOG_WINDOW_POINTER, parent->native);
    if (!title.empty()) SDL_SetStringProperty(props, SDL_PROP_FILE_DIALOG_TITLE_STRING, title.c_str());
    if (!folder.empty()) SDL_SetStringProperty(props, SDL_PROP_FILE_DIALOG_LOCATION_STRING, folder.c_str());
    SDL_SetBooleanProperty(props, SDL_PROP_FILE_DIALOG_MANY_BOOLEAN, flag(L, 1, "multiple"));
    if (kind != SDL_FILEDIALOG_OPENFOLDER && !filters.empty()) {
        SDL_SetPointerProperty(props, SDL_PROP_FILE_DIALOG_FILTERS_POINTER, filters.data());
        SDL_SetNumberProperty(props, SDL_PROP_FILE_DIALOG_NFILTERS_NUMBER, (Sint64)filters.size());
    }
    auto dialog = std::make_shared<Dialog>();
    SDL_ShowFileDialogWithProperties(kind, dialog_done, new std::shared_ptr<Dialog>(dialog), props);
    SDL_DestroyProperties(props);

    for (;;) {
        { std::lock_guard<std::mutex> hold(dialog->lock); if (dialog->done) break; }
        SDL_PumpEvents(); tray_pump();
        SDL_FlushEvents(SDL_EVENT_KEY_DOWN, SDL_EVENT_MOUSE_REMOVED);
        // Asked to end, or the user gave up on a dialog that never came: stop waiting.
        if (SDL_HasEvent(SDL_EVENT_QUIT)) break;
        if (SDL_HasEvent(SDL_EVENT_WINDOW_CLOSE_REQUESTED)) { SDL_FlushEvent(SDL_EVENT_WINDOW_CLOSE_REQUESTED); break; }
        SDL_Delay(10);
    }
    g.down[0] = g.down[1] = g.down[2] = false;   // their releases went to the dialog
    SDL_CaptureMouse(false);

    std::lock_guard<std::mutex> hold(dialog->lock);
    if (dialog->failed) { lua_pushnil(L); lua_pushstring(L, dialog->error.c_str()); return 2; }
    if (dialog->files.empty()) { lua_pushnil(L); return 1; }
    if (dialog->files.size() == 1) { lua_pushstring(L, dialog->files[0].c_str()); return 1; }
    lua_newtable(L);
    for (size_t n = 0; n < dialog->files.size(); ++n) { lua_pushstring(L, dialog->files[n].c_str()); lua_rawseti(L, -2, (int)n + 1); }
    return 1;
}

int l_window(lua_State *L) {
    std::string op=luaL_checkstring(L,1);Window *w=&g.main;
    if(op=="overlay_open"){
        auto owner=window(field(L,2,"owner",0));if(!owner)return 0;
        SDL_GL_MakeCurrent(g.main.native,g.main.context);SDL_GL_SetAttribute(SDL_GL_SHARE_WITH_CURRENT_CONTEXT,1);
        auto p=std::make_unique<Window>();p->id=g.next_window++;p->overlay=true;p->owner=owner->id;
        auto kind=flag(L,2,"passthrough")?SDL_WINDOW_TOOLTIP:SDL_WINDOW_POPUP_MENU;
        p->native=SDL_CreatePopupWindow(owner->native,0,0,1,1,SDL_WINDOW_OPENGL|SDL_WINDOW_HIDDEN|SDL_WINDOW_TRANSPARENT|kind);
        if(p->native){SDL_SetWindowFocusable(p->native,false);p->context=SDL_GL_CreateContext(p->native);}
        if(!p->native||!p->context){destroy(p.get());return 0;}
        int id=p->id;g.windows.push_back(std::move(p));SDL_GL_MakeCurrent(g.main.native,g.main.context);
        lua_pushinteger(L,id);return 1;
    }
    if(op=="overlay_close")op="popup_close";
    if(op=="overlay_place"){
        w=window((int)luaL_checkinteger(L,2));
        if(!w||!w->overlay){lua_pushboolean(L,false);return 1;}
        auto owner=window(w->owner);if(!owner){lua_pushboolean(L,false);return 1;}
        int x=(int)luaL_checknumber(L,3),y=(int)luaL_checknumber(L,4);
        float s=density(owner);
        SDL_SetWindowPosition(w->native,(int)((x-owner->x)/s),(int)((y-owner->y)/s));
        SDL_SetWindowSize(w->native,std::max(1,(int)std::ceil(luaL_checknumber(L,5)/s)),std::max(1,(int)std::ceil(luaL_checknumber(L,6)/s)));
        w->x=x;w->y=y;bool visible=lua_toboolean(L,7);
        w->order=++g.overlay_order;
        if(visible&&!w->visible)SDL_ShowWindow(w->native);else if(!visible&&w->visible)SDL_HideWindow(w->native);
        w->visible=visible;lua_pushboolean(L,true);return 1;
    }
    if(op=="monitor"){
        SDL_Point p={(int)luaL_optnumber(L,2,0),(int)luaL_optnumber(L,3,0)};int mx=0,my=0;
        if(!g.wayland)SDL_GetWindowPosition(g.main.native,&mx,&my);
        float s=density(&g.main);p.x=mx+(int)(p.x/s);p.y=my+(int)(p.y/s);
        auto display=g.wayland?SDL_GetDisplayForWindow(g.main.native):SDL_GetDisplayForPoint(&p);
        SDL_Rect work={},full={};SDL_GetDisplayUsableBounds(display,&work);SDL_GetDisplayBounds(display,&full);
        for(auto r:{work,full}){lua_pushnumber(L,(r.x-mx)*s);lua_pushnumber(L,(r.y-my)*s);lua_pushnumber(L,r.w*s);lua_pushnumber(L,r.h*s);}return 8;
    }
    if((op=="screen"||op=="full"||op=="dpi"||op=="capabilities")&&!SDL_WasInit(SDL_INIT_VIDEO)){
        if(init_video()){const char *driver=SDL_GetCurrentVideoDriver();g.wayland=driver&&std::strcmp(driver,"wayland")==0;}
    }
    /* the frame copy (core.ui.Glass) is a D3D11 host feature: glass falls back to its tint */
    if(op=="frame_copy")return 0;
    if(op=="popup_underlay"){auto p=window((int)luaL_checkinteger(L,2));if(p&&p->id!=0&&!p->overlay)p->underlay=lua_toboolean(L,3)!=0;return 0;}
    if(op=="popup_open"){
        SDL_GL_MakeCurrent(g.main.native,g.main.context);SDL_GL_SetAttribute(SDL_GL_SHARE_WITH_CURRENT_CONTEXT,1);
        auto p=std::make_unique<Window>();p->id=g.next_window++;
        SDL_WindowFlags flags=SDL_WINDOW_OPENGL|SDL_WINDOW_HIGH_PIXEL_DENSITY|SDL_WINDOW_HIDDEN;
        if(flag(L,2,"resize",true))flags|=SDL_WINDOW_RESIZABLE;
        if(!flag(L,2,"caption",true))flags|=SDL_WINDOW_BORDERLESS;
        p->native=SDL_CreateWindow(strfield(L,2,"title","Lunar").c_str(),640,480,flags);
        if(p->native)p->context=SDL_GL_CreateContext(p->native);
        if(!p->native||!p->context){destroy(p.get());lua_pushnil(L);return 1;}
        int parent=field(L,2,"parent",0);auto owner=window(parent);
        if(flag(L,2,"owned")&&owner)SDL_SetWindowParent(p->native,owner->native);
        if(auto icon=app_icon())SDL_SetWindowIcon(p->native,icon);
        SDL_StartTextInput(p->native);int id=p->id;g.windows.push_back(std::move(p));
        SDL_GL_MakeCurrent(g.main.native,g.main.context);lua_pushinteger(L,id);return 1;
    }
    if(op.rfind("popup_",0)==0){w=window((int)luaL_checkinteger(L,2));if(!w)return 0;}
    if(op=="popup_close"){
        for(auto &p:g.windows)if(p->overlay&&p->owner==w->id){destroy(p.get());p->visible=false;}
        g.windows.erase(std::remove_if(g.windows.begin(),g.windows.end(),[](auto &p){return !p->native;}),g.windows.end());
        int id=w->id;destroy(w);g.windows.erase(std::remove_if(g.windows.begin(),g.windows.end(),[&](auto &p){return p->id==id;}),g.windows.end());
        SDL_GL_MakeCurrent(g.main.native,g.main.context);return 0;
    }
    if(op=="popup_ready"){lua_pushboolean(L,w->context!=nullptr);return 1;}
    if(op=="popup_place"){
        int x=(int)luaL_checkinteger(L,3),y=(int)luaL_checkinteger(L,4),width=(int)luaL_checkinteger(L,5),height=(int)luaL_checkinteger(L,6);
        bool visible=lua_toboolean(L,7);float s=density(w);
        int desiredw=std::max(1,(int)std::lround(width/s)),desiredh=std::max(1,(int)std::lround(height/s));
        int ow,oh;SDL_GetWindowSize(w->native,&ow,&oh);
        if(ow!=desiredw||oh!=desiredh)SDL_SetWindowSize(w->native,desiredw,desiredh);
        if(!g.wayland&&(!w->positioned||x!=w->x||y!=w->y)){
            int mx,my;SDL_GetWindowPosition(g.main.native,&mx,&my);SDL_SetWindowPosition(w->native,mx+(int)(x/s),my+(int)(y/s));w->positioned=true;
        }
        w->x=x;w->y=y;
        if(visible&&!w->visible){SDL_ShowWindow(w->native);SDL_RaiseWindow(w->native);}else if(!visible&&w->visible)SDL_HideWindow(w->native);
        w->visible=visible;
        if(!lua_isnoneornil(L,9))SDL_SetWindowTitle(w->native,lua_tostring(L,9));
        SDL_SetWindowModal(w->native,lua_toboolean(L,8));return 0;
    }
    if(op=="popup_state"){
        size(w);if(!g.wayland){int mx,my,x,y;SDL_GetWindowPosition(g.main.native,&mx,&my);SDL_GetWindowPosition(w->native,&x,&y);w->x=(int)((x-mx)*density(w));w->y=(int)((y-my)*density(w));}
        lua_pushinteger(L,w->x);lua_pushinteger(L,w->y);lua_pushinteger(L,w->w);lua_pushinteger(L,w->h);lua_pushboolean(L,w->close);w->close=false;
        lua_pushboolean(L,(SDL_GetWindowFlags(w->native)&SDL_WINDOW_MINIMIZED)!=0);lua_pushboolean(L,SDL_GetKeyboardFocus()==w->native);return 7;
    }
    if(op=="limits"){
        w=window((int)luaL_optinteger(L,3,0));if(!w)return 0;
        float s=density(w);int minw=field(L,2,"min_w",0),minh=field(L,2,"min_h",0),maxw=field(L,2,"max_w",65535),maxh=field(L,2,"max_h",65535);
        SDL_SetWindowMinimumSize(w->native,(int)std::ceil(minw/s),(int)std::ceil(minh/s));SDL_SetWindowMaximumSize(w->native,(int)(maxw/s),(int)(maxh/s));return 0;
    }
    if(op=="tray"){g.tray_wanted=lua_toboolean(L,2);if(g.tray_wanted)tray_show();else tray_hide();lua_pushboolean(L,g.tray!=nullptr);return 1;}
    // asked when the window closes: the panel may have started, or gone, since "tray"
    if(op=="tray_available"){if(g.tray_wanted)tray_show();lua_pushboolean(L,g.tray&&tray_host());return 1;}
    if(op=="capabilities"){lua_newtable(L);lua_pushboolean(L,!g.wayland);lua_setfield(L,-2,"global_coordinates");lua_pushboolean(L,true);lua_setfield(L,-2,"custom_frame");return 1;}
    if(op=="caption"){g.caption=field(L,2,"h",0);g.nodrag.clear();
        if(lua_istable(L,3)){
            for(const char *name:{"min","max","close"}){lua_getfield(L,3,name);if(lua_istable(L,-1))g.nodrag.push_back({field(L,-1,"x",0),field(L,-1,"y",0),field(L,-1,"w",0),field(L,-1,"h",0)});lua_pop(L,1);}
            lua_getfield(L,3,"nodrag");int rects=lua_gettop(L);
            if(lua_istable(L,rects))for(size_t n=1;n<=lua_objlen(L,rects);n++){lua_rawgeti(L,rects,(int)n);g.nodrag.push_back({field(L,-1,"x",0),field(L,-1,"y",0),field(L,-1,"w",0),field(L,-1,"h",0)});lua_pop(L,1);}lua_pop(L,1);
        }
        SDL_SetWindowHitTest(g.main.native,hit,nullptr);return 0;}
    if(op=="custom_frame"){SDL_SetWindowBordered(w->native,false);lua_pushboolean(L,true);return 1;}
    if(op=="title"){if(lua_gettop(L)>1)SDL_SetWindowTitle(w->native,luaL_checkstring(L,2));lua_pushstring(L,SDL_GetWindowTitle(w->native));return 1;}
    if(op=="size"){if(lua_gettop(L)>2)SDL_SetWindowSize(w->native,(int)luaL_checkinteger(L,2),(int)luaL_checkinteger(L,3));size(w);lua_pushinteger(L,w->w);lua_pushinteger(L,w->h);return 2;}
    if(op=="dpi"){lua_pushnumber(L,ui_scale(w));return 1;}
    if(op=="pos"||op=="client_origin"){
        int x=0,y=0;if(!g.wayland){if(lua_gettop(L)>2)SDL_SetWindowPosition(w->native,(int)luaL_checkinteger(L,2),(int)luaL_checkinteger(L,3));SDL_GetWindowPosition(w->native,&x,&y);}
        lua_pushinteger(L,x);lua_pushinteger(L,y);return 2;
    }
    if(op=="screen"||op=="full"){
        SDL_Rect r={0,0,1280,800};auto display=w->native?SDL_GetDisplayForWindow(w->native):SDL_GetPrimaryDisplay();
        if(op=="screen")SDL_GetDisplayUsableBounds(display,&r);else SDL_GetDisplayBounds(display,&r);
        lua_pushinteger(L,r.w);lua_pushinteger(L,r.h);return 2;
    }
    if(op=="window_size"){int width,height;SDL_GetWindowSize(w->native,&width,&height);lua_pushinteger(L,width);lua_pushinteger(L,height);return 2;}
    if(op=="show")SDL_ShowWindow(w->native);
    else if(op=="hide")SDL_HideWindow(w->native);
    else if(op=="focus"||op=="popup_focus")SDL_RaiseWindow(w->native);
    else if(op=="maximize")SDL_MaximizeWindow(w->native);
    else if(op=="minimize")SDL_MinimizeWindow(w->native);
    else if(op=="restore")SDL_RestoreWindow(w->native);
    else if(op=="fullscreen")SDL_SetWindowFullscreen(w->native,lua_toboolean(L,2));
    else if(op=="is_active"){lua_pushboolean(L,SDL_GetKeyboardFocus()==w->native);return 1;}
    else if(op=="is_maximized"||op=="is_minimized"){lua_pushboolean(L,(SDL_GetWindowFlags(w->native)&(op=="is_maximized"?SDL_WINDOW_MAXIMIZED:SDL_WINDOW_MINIMIZED))!=0);return 1;}
    else if(op=="hwnd"||op=="popup_hwnd"){lua_pushnil(L);return 1;}
    return 0;
}
} // namespace

#define LUNAR_FFI extern "C" __attribute__((visibility("default")))
LUNAR_FFI ImDrawList *lunar_ui_draw_list(int layer){return g.frame_open?list(0,layer):scratch_list();}
LUNAR_FFI ImDrawList *lunar_ui_popup_list(int id,int layer){auto w=window(id);if(!g.frame_open||!w)return scratch_list();w->drawn=true;return list(id,layer);}
LUNAR_FFI void lunar_ui_rect(ImDrawList *d,float a,float b,float c,float e,uint32_t color,float radius,float thick,int flags){lunar_glass::FineArcs fine(d,(flags&lunar_glass::FINE_ARC)!=0);d->AddRect({a,b},{c,e},color,radius,thick,(ImDrawFlags)(flags&~lunar_glass::FINE_ARC));}
LUNAR_FFI void lunar_ui_rect_filled(ImDrawList *d,float a,float b,float c,float e,uint32_t color,float radius,int flags){lunar_glass::FineArcs fine(d,(flags&lunar_glass::FINE_ARC)!=0);d->AddRectFilled({a,b},{c,e},color,radius,(ImDrawFlags)(flags&~lunar_glass::FINE_ARC));}
LUNAR_FFI void lunar_ui_rect_gradient(ImDrawList *d,float a,float b,float c,float e,uint32_t c1,uint32_t c2,uint32_t c3,uint32_t c4){d->AddRectFilledMultiColor({a,b},{c,e},c1,c2,c3,c4);}
LUNAR_FFI void lunar_ui_line(ImDrawList *d,float a,float b,float c,float e,uint32_t color,float thick){d->AddLine({a,b},{c,e},color,thick);}
LUNAR_FFI void lunar_ui_circle(ImDrawList *d,float x,float y,float r,uint32_t color,float thick,int seg){if(thick<=0)d->AddCircleFilled({x,y},r,color,seg);else d->AddCircle({x,y},r,color,seg,thick);}
LUNAR_FFI void lunar_ui_poly(ImDrawList *d,const float *xy,int n,uint32_t color,int fill,float thick){std::vector<ImVec2> p;for(int k=0;k<n;k++)p.emplace_back(xy[2*k],xy[2*k+1]);if(fill)d->AddConvexPolyFilled(p.data(),n,color);else d->AddPolyline(p.data(),n,color,thick,ImDrawFlags_Closed);}
LUNAR_FFI void lunar_ui_text(ImDrawList *d,int face,float px,float x,float y,uint32_t color,const char *s,size_t n,float wrap,float x1,float y1,float x2,float y2,int){ImVec4 clip(x1,y1,x2,y2);d->AddText(font(face),px,{x,y},color,s,s+n,wrap,&clip);}
LUNAR_FFI void lunar_ui_text_size(int face,float px,const char *s,size_t n,float wrap,float *out){auto sz=font(face)->CalcTextSizeA(px,FLT_MAX,wrap,s,s+n);out[0]=sz.x;out[1]=sz.y;}
/* the list's vertex count; one colour for vertices [from, to) already on it (core.ui.Background) */
LUNAR_FFI int lunar_ui_vtx_count(ImDrawList *d){return d?d->VtxBuffer.Size:0;}
LUNAR_FFI void lunar_ui_vtx_color(ImDrawList *d,int from,int to,uint32_t color){if(!d)return;if(from<0)from=0;if(to>d->VtxBuffer.Size)to=d->VtxBuffer.Size;for(int i=from;i<to;i++)d->VtxBuffer[i].col=color;}
LUNAR_FFI int lunar_ui_image(ImDrawList *d,int id,float x1,float y1,float x2,float y2,float u1,float v1,float u2,float v2,uint32_t color){auto t=g.textures.find(id);if(t==g.textures.end())return 0;d->AddImage((ImTextureID)t->second.gl,{x1,y1},{x2,y2},{u1,v1},{u2,v2},color);return 1;}
LUNAR_FFI int lunar_ui_texture_bits(const unsigned char *p,int w,int h,int stride,int premultiplied){
    if(!p||w<=0||h<=0||w>32768||h>32768||stride<w*4)return 0;
    std::vector<unsigned char> rgba((size_t)w*h*4);
    for(int y=0;y<h;y++)for(int x=0;x<w;x++){const auto s=p+(size_t)y*stride+x*4;auto d=rgba.data()+((size_t)y*w+x)*4;unsigned a=s[3];for(int c=0;c<3;c++){unsigned v=s[2-c];d[c]=(unsigned char)(premultiplied&&a?std::min(255u,v*255/a):v);}d[3]=(unsigned char)a;}
    return upload(rgba.data(),w,h);
}
LUNAR_FFI void lunar_ui_texture_free(int id){free_texture(id);}
LUNAR_FFI int lunar_ui_image_rounded(ImDrawList *d,int id,float x1,float y1,float x2,float y2,uint32_t color,float radius){auto t=g.textures.find(id);if(t==g.textures.end())return 0;lunar_glass::FineArcs fine(d,true);d->AddImageRounded((ImTextureID)t->second.gl,{x1,y1},{x2,y2},{0,0},{1,1},color,radius);return 1;}
LUNAR_FFI int lunar_ui_image_rounded_uv(ImDrawList *d,int id,float x1,float y1,float x2,float y2,float u1,float v1,float u2,float v2,uint32_t color,float radius,int flags){auto t=g.textures.find(id);if(t==g.textures.end())return 0;lunar_glass::image_rounded_uv(d,(ImTextureID)t->second.gl,x1,y1,x2,y2,u1,v1,u2,v2,color,radius,flags);return 1;}
LUNAR_FFI int lunar_ui_image_nine(ImDrawList *d,int id,float x1,float y1,float x2,float y2,float bx,float by,float ub,float vb,uint32_t color){auto t=g.textures.find(id);if(t==g.textures.end())return 0;lunar_glass::image_nine(d,(ImTextureID)t->second.gl,x1,y1,x2,y2,bx,by,ub,vb,color);return 1;}
LUNAR_FFI void lunar_ui_rim(ImDrawList *d,float x1,float y1,float x2,float y2,float r,uint32_t hi,uint32_t lo,uint32_t inner,int flags,float thick){lunar_glass::rim(d,x1,y1,x2,y2,r,hi,lo,inner,flags,thick);}
LUNAR_FFI void lunar_ui_clip_push(ImDrawList *d,float x1,float y1,float x2,float y2){d->PushClipRect({x1,y1},{x2,y2},true);}
LUNAR_FFI void lunar_ui_clip_pop(ImDrawList *d){if(d->_ClipRectStack.Size>1)d->PopClipRect();}
LUNAR_FFI ImFont *lunar_ui_face_font(int id){return font(id);}
LUNAR_FFI int lunar_ui_gdi_text_size(int,float,const char*,size_t,float,float*){return 0;}
LUNAR_FFI int lunar_ui_sizeof(int which){switch(which){case 0:return sizeof(LunarUiEvent);case 1:return sizeof(LunarUiFrame);case 2:return sizeof(ImGuiIO);case 3:return sizeof(ImDrawList);case 4:return sizeof(ImFont);case 5:return sizeof(ImGuiStyle);}return -1;}

extern "C" int luaopen_lunarimgui(lua_State *L){
    ensure_gui();
    const luaL_Reg api[]={
        {"open",l_open},{"close",l_close},{"alive",l_alive},{"quit_requested",l_quit_requested},{"now",l_now},{"wait",l_wait},
        {"frame_begin",l_frame_begin},{"frame_end",l_frame_end},{"window",l_window},
        {"font_find",l_font_find},{"font_load",l_font_load},{"font_metrics",l_font_metrics},{"font_names",l_font_names},{"font_private",l_font_private},
        {"texture",l_texture},{"texture_free",l_texture_free},{"texture_retain",l_texture_retain},
        {"clipboard_get",l_clipboard_get},{"clipboard_set",l_clipboard_set},{"cursor",l_cursor},{"cursor_pos",l_cursor_pos},
        {"renderer",l_renderer},{"screenshot",l_screenshot},{"file_dialog",l_file_dialog},{nullptr,nullptr}};
    luaL_newlib(L,api);lua_pushboolean(L,true);lua_setfield(L,-2,"overlay_windows");return 1;
}

LUNAR_FFI int lunar_ui_image_quad(ImDrawList *d,int id,float x1,float y1,float x2,float y2,float x3,float y3,float x4,float y4,uint32_t color){auto t=g.textures.find(id);if(!d||t==g.textures.end())return 0;d->AddImageQuad((ImTextureID)t->second.gl,{x1,y1},{x2,y2},{x3,y3},{x4,y4},{0,0},{1,0},{1,1},{0,1},color);return 1;}
