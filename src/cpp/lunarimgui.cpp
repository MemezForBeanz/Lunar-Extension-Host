/*** The native backend of the ImGui host: one Win32 window, Direct3D 11 (hardware by default with a
 * robust WARP fallback), Dear ImGui's
 * draw lists, fonts and textures, exposed to Lua as `lunarimgui`.
 *
 * Lunar paints everything itself (core.imgui.Runtime walks the widget tree and calls
 * these primitives), so ImGui is used for what it is good at underneath: input
 * plumbing, a dynamic font atlas, texture upload and batched anti-aliased drawing.
 * No ImGui window or widget is ever created.
 *
 * Text is sized the way GDI sized it under IUP: Lua passes the em size in pixels
 * (pt * dpi / 72, what GDI's lfHeight = -px means), and this file converts that to
 * ImGui's size (which is ascender-descender height from `hhea`) per face, reports
 * tmAscent/tmDescent/tmHeight/tmAveCharWidth from the `OS/2` table, and moves the
 * baseline to where GDI puts it. That is what keeps every IUP SIZE unit, natural
 * size and text baseline where it was.
 *
 * The window frame: with `custom_frame` on, WM_NCCALCSIZE gives the caption to the
 * client area and keeps the side and bottom frames, so DWM keeps the shadow, rounded
 * corners and Snap; WM_NCHITTEST reports the bar as HTCAPTION and the three buttons
 * as HTMINBUTTON/HTMAXBUTTON/HTCLOSE (HTMAXBUTTON is what opens Snap Layouts). Mouse
 * input over the buttons arrives as non-client messages and is fed to Lua like
 * client input, so core.imgui.native.winframe draws and handles them.
 *
 * @module lunarimgui
 */
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <windowsx.h>
#include <commdlg.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <dwmapi.h>
#include <d3d11.h>
#include <d3d11_1.h>
#include <dxgi.h>
#include <string>
#include <vector>
#include <unordered_map>
#include <list>
#include <string_view>
#include <memory>
#include <algorithm>
#include <utility>
#include <chrono>
#include <cmath>
#include <cfloat>
#include <climits>
#include <cstdio>
#include <cstring>

extern "C" {
#include <lua.h>
#include <lauxlib.h>
}
#include "imgui.h"
#include "imgui_internal.h"
#include "backends/imgui_impl_win32.h"
#include "backends/imgui_impl_dx11.h"
#include "lunarimgui_gdifont.h"
#include "lunar_texture_backup.h"
#include "lunar_glass_draw.h"
#include "lunar_shaders.h"
extern IMGUI_IMPL_API LRESULT ImGui_ImplWin32_WndProcHandler(HWND, UINT, WPARAM, LPARAM);

#ifndef WM_DPICHANGED
#define WM_DPICHANGED 0x02E0
#endif

/* The frame and its input, read by Lua through LuaJIT's FFI (core.imgui.backend.Native
 * declares the same layout). Input arrives as an ordered list of events, each with the
 * pointer position and modifiers it happened with, so a press and release that land in
 * one frame (a touchpad tap, a quick click) are routed exactly as they happened. */
#include "lunarimgui_abi.h"

namespace {

struct KeyEvent { int code; bool down, shift, ctrl, alt, sys; };

struct Face {
    ImFont *font = nullptr;
    float upm = 2048, hhea_asc = 0, hhea_desc = 0, win_asc = 0, win_desc = 0, avg = 0;
    bool metrics = false;
};

struct Rect { int x = 0, y = 0, w = 0, h = 0; bool contains(int px, int py) const { return w > 0 && px >= x && py >= y && px < x + w && py < y + h; } };

struct Shot { bool pending = false; std::string path; int x = 0, y = 0, w = 0, h = 0; bool ok = false; int popup = 0; bool extend = false; };
struct VideoChild { HWND hwnd = nullptr; HBRUSH brush = nullptr; bool seen = false; Rect at; bool shown = false; };

struct MappedFontSource {
    HANDLE mapping = nullptr; void *view = nullptr; size_t length = 0;
    std::string key;
    ~MappedFontSource() { if(view)UnmapViewOfFile(view);if(mapping)CloseHandle(mapping); }
    unsigned char *data() const { return static_cast<unsigned char*>(view); }
    size_t size() const { return length; }
    const unsigned char &operator[](size_t index) const { return data()[index]; }
};

struct State {
    HWND hwnd = nullptr;
    /* Direct3D 11. Auto selects hardware first and falls back to WARP. */
    ID3D11Device *device = nullptr; ID3D11DeviceContext *ctx = nullptr;
    IDXGISwapChain *swap = nullptr; ID3D11RenderTargetView *rtv = nullptr;
    int sc_w = 0, sc_h = 0; bool warp = false;
    /* The target overlay windows are drawn on, shared by all of them, and its CPU copy. */
    ID3D11Texture2D *ov_tex = nullptr, *ov_copy = nullptr; ID3D11RenderTargetView *ov_rtv = nullptr;
    int ov_w = 0, ov_h = 0; bool ov_bgra = true;
    std::string renderer_requested = "auto", renderer = "uninitialized", renderer_status = "not_open";
    /* Settings > Appearance > Hardware acceleration: "auto" (on) or "warp" (off);
       LUNAR_RENDERER overrides it. `reselect`: apply a changed preference at the next frame. */
    std::string renderer_previous_preference = "auto";
    std::string renderer_preference = "auto"; bool reselect = false, reselecting = false;
    std::string renderer_error; HRESULT device_reason = S_OK;
    std::string adapter_description, fallback_reason;
    int renderer_resets = 0, renderer_fallbacks = 0;
    bool resetting = false;
    bool alive = false, close = false, resized = false;
    bool custom_frame = false, fullscreen = false, nc_tracking = false;
    int min_w = 0, min_h = 0, max_w = 65535, max_h = 65535;
    HWND tracked = nullptr;   /* the window TrackMouseEvent watches (main or a dialog window) */
    bool inside = false, in_sizemove = false, in_callback = false, frame_open = false, ready = false;
    WINDOWPLACEMENT saved_placement = { sizeof(WINDOWPLACEMENT) };
    LONG saved_style = 0;
    Rect caption, btn_min, btn_max, btn_close;
    std::vector<Rect> nodrag;
    std::vector<KeyEvent> keys; std::vector<std::string> chars; std::vector<std::string> files;
    int pressed[3] = {}, released[3] = {}, dbl[3] = {}; bool down[3] = {};
    float wheel_x = 0, wheel_y = 0; int mx = -1, my = -1;
    struct Texture { ID3D11ShaderResourceView *srv = nullptr; int w = 0, h = 0, refs = 1; bool packed = false; std::vector<unsigned char> pixels; };
    std::unordered_map<int, Texture> textures; int next_texture = 1;
    int last_vtx = 0, last_idx = 0;   /* the last frame's main-window vertices and indices (renderer()) */
    uint64_t texture_revision = 0;   /* bumped when a texture is freed or ImGui updates one (core.ui.Glass's cache) */
    std::vector<ID3D11ShaderResourceView*> retired_textures;
    std::vector<Face> faces;
    std::unordered_map<std::string, int> face_by_path;
    // ImGui borrows these immutable bytes. Nodes/payloads stay stable through
    // map rehashes and device resets, for the lifetime of the font context.
    std::unordered_map<std::string, std::unique_ptr<MappedFontSource>> font_sources;
    std::chrono::steady_clock::time_point started = std::chrono::steady_clock::now();
    HCURSOR cursor = nullptr;
    wchar_t high_surrogate = 0;
    lua_State *L = nullptr; int paint_ref = LUA_NOREF;
    int last_w = 0, last_h = 0;
    Shot shot;
    std::vector<ImDrawList*> lists; int layer = 0;
    std::vector<VideoChild> video_children;
    bool tray = false; std::string tray_tip, tray_title; int tray_balloon = 0; std::string tray_icon;
    std::vector<LunarUiEvent> events, frame_events;
    std::vector<std::string> frame_chars, frame_files;
    std::vector<const char*> frame_char_ptrs, frame_file_ptrs;
    LunarUiFrame frame = {};
    /* The frame copy (core.ui.Glass): the main window's background layer, copied before the
     * foreground (overlay) layer is drawn, so floating glass can bend and soften what lies
     * under it. Made and copied only in frames that ask for it (window("frame_copy")). */
    ID3D11Texture2D *frame_tex = nullptr; ID3D11ShaderResourceView *frame_srv = nullptr;
    int frame_w = 0, frame_h = 0; bool frame_want = false;
} g;
/* The texture id window("frame_copy") hands out; never a real id (those count up from 1). */
const int FRAME_TEXTURE = -7;
void release_frame_copy() {
    if (g.frame_srv) {
        if (g.frame_open) g.retired_textures.push_back(g.frame_srv); else g.frame_srv->Release();
        g.frame_srv = nullptr;
    }
    if (g.frame_tex) { g.frame_tex->Release(); g.frame_tex = nullptr; }
    g.frame_w = g.frame_h = 0;
}

void release_retired_textures() {
    for (auto *srv : g.retired_textures) srv->Release();
    g.retired_textures.clear();
}
bool retain_texture(int id) {
    auto it=g.textures.find(id);if(it==g.textures.end())return false;
    ++it->second.refs;return true;
}
void free_texture(int id) {
    auto it=g.textures.find(id);if(it==g.textures.end())return;
    if(--it->second.refs>0)return;
    g.texture_revision++;
    if(it->second.srv) {
        // Already emitted draw commands borrow the SRV until submission.
        if(g.frame_open)g.retired_textures.push_back(it->second.srv);
        else it->second.srv->Release();
    }
    g.textures.erase(it);
}

/* Secondary dialogs as their own windows. Lua keeps a secondary dialog where it always
 * did, at (ox, oy) in the main window's client coordinates; such a dialog gets an owned
 * native window (caption, frame and buttons are Windows', as under IUP) whose client area
 * sits exactly there, with its own swap chain and draw lists. Its mouse input is moved
 * into main-client coordinates, so routing and hit testing in Lua do not change. */
struct Popup {
    int id = 0; HWND hwnd = nullptr; DWORD style = 0, ex = 0;
    IDXGISwapChain *swap = nullptr; ID3D11RenderTargetView *rtv = nullptr; int sc_w = 0, sc_h = 0;
    ImDrawList *lists[2] = {nullptr, nullptr};
    Rect at;   /* the client rect Lua draws it at, main-client coordinates */
    bool visible = false, shown = false, modal = false, close = false, drawn = false;
    bool placing = false;   /* Lua is placing it: it sets the size for the new monitor itself */
    std::string title;
    int min_w = 0, min_h = 0, max_w = 65535, max_h = 65535;
    /* An overlay window (a menu, a dropdown list, a tooltip that left its owner's surface):
     * layered, never active, no swap chain. `owner` is the surface it belongs to (0 main,
     * else a dialog window), `inset` the transparent margin around what it shows, and
     * `bits` the last pixels it was given (premultiplied BGRA, top-down), kept for captures. */
    bool overlay = false, passthrough = false; int owner = 0, inset = 0;
    /* A glass dialog window (core.ui.Glass): the main window's lists are rendered under its
     * own, so its translucent edge shows the workspace it floats over. */
    bool underlay = false;
    /* the window it is stacked directly under (a modal dialog over a scrimmed video), 0 none */
    int under = 0;
    uint64_t order = 0;
    HBITMAP dib = nullptr; unsigned char *bits = nullptr; int dib_w = 0, dib_h = 0, bits_w = 0, bits_h = 0;
};
std::vector<Popup*> popups; int next_popup = 1;
uint64_t overlay_order = 0;
int event_src = 0;   /* the window the message being handled is for: 0 main, else a dialog window id */
void popup_destroy(Popup *p);
const wchar_t *POPUP_CLASS = L"LunarImGuiDialog";
Popup *popup_by_id(int id) { for (Popup *p : popups) if (p->id == id) return p; return nullptr; }
Popup *popup_of(HWND h) { if (!h) return nullptr; for (Popup *p : popups) if (p->hwnd == h) return p; return nullptr; }
bool is_ours(HWND h) { return h && (h == g.hwnd || popup_of(h) != nullptr); }
/* Is the pointer over the client area of another of this host's windows than `from`? */
bool over_other_client(HWND from) {
    POINT p; GetCursorPos(&p);
    HWND w = WindowFromPoint(p);
    if (!w || w == from || !is_ours(w)) return false;
    ScreenToClient(w, &p); RECT r; GetClientRect(w, &r);
    return p.x >= 0 && p.y >= 0 && p.x < r.right && p.y < r.bottom;
}

const UINT LUNAR_TRAY_MESSAGE = WM_APP + 42;
const UINT LUNAR_TRAY_ID = 1;
const wchar_t *VIDEO_CLASS = L"LunarImGuiVideoHost";
std::wstring wide(const char *s);

COLORREF rgb(const char *s) {
    int r = 0, g = 0, b = 0;
    if (s) sscanf_s(s, "%d %d %d", &r, &g, &b);
    return RGB(std::max(0, std::min(255, r)), std::max(0, std::min(255, g)), std::max(0, std::min(255, b)));
}

LRESULT CALLBACK video_wndproc(HWND h, UINT m, WPARAM w, LPARAM l) {
    if (m == WM_ERASEBKGND) return 1;
    if (m == WM_PAINT) {
        PAINTSTRUCT ps; HDC dc = BeginPaint(h, &ps);
        HBRUSH brush = (HBRUSH)GetWindowLongPtrW(h, GWLP_USERDATA);
        FillRect(dc, &ps.rcPaint, brush ? brush : (HBRUSH)(COLOR_WINDOW + 1)); EndPaint(h, &ps);
        return 0;
    }

    return DefWindowProcW(h, m, w, l);
}

void tray_apply(bool add) {
    if (!g.hwnd) return;
    NOTIFYICONDATAW n = {}; n.cbSize = sizeof(n); n.hWnd = g.hwnd; n.uID = LUNAR_TRAY_ID;
    n.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP; n.uCallbackMessage = LUNAR_TRAY_MESSAGE;
    n.hIcon = (HICON)SendMessageW(g.hwnd, WM_GETICON, ICON_SMALL, 0);
    if (!n.hIcon) n.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(1));
    std::wstring tip = wide(g.tray_tip.c_str());
    wcsncpy_s(n.szTip, tip.c_str(), _TRUNCATE);
    Shell_NotifyIconW(add ? (g.tray ? NIM_MODIFY : NIM_ADD) : NIM_DELETE, &n);
    if (add) g.tray = true;
}

void tray_balloon() {
    if (!g.tray || g.tray_balloon <= 0) return;
    NOTIFYICONDATAW n = {}; n.cbSize = sizeof(n); n.hWnd = g.hwnd; n.uID = LUNAR_TRAY_ID;
    n.uFlags = NIF_INFO; n.dwInfoFlags = NIIF_INFO;
    std::wstring tip = wide(g.tray_tip.c_str()), title = wide(g.tray_title.c_str());
    wcsncpy_s(n.szInfo, tip.c_str(), _TRUNCATE); wcsncpy_s(n.szInfoTitle, title.c_str(), _TRUNCATE);
    Shell_NotifyIconW(NIM_MODIFY, &n);
}

/* A frame starts with no video child seen. The ones a visible videohost places during the
   frame stay; at frame end the rest hide (a hidden tab, a zbox page that changed). Hiding
   and showing a child inside one frame would flash the video it shows. */
void video_frame_reset() {
    for (auto &v : g.video_children) v.seen = false;
}
void video_frame_end() {
    for (auto &v : g.video_children)
        if (v.hwnd && !v.seen && v.shown) { ShowWindow(v.hwnd, SW_HIDE); v.shown = false; }
}
void video_hide_all() {
    for (auto &v : g.video_children) if (v.hwnd && v.shown) { ShowWindow(v.hwnd, SW_HIDE); v.shown = false; }
}

ImU32 color(lua_Number n) { return (ImU32)(unsigned long long)n; }
bool key_held(int vk) { return (GetKeyState(vk) & 0x8000) != 0; }

int event_mods() {
    int m = 0;
    if (key_held(VK_SHIFT)) m |= 1;
    if (key_held(VK_CONTROL)) m |= 2;
    if (key_held(VK_MENU)) m |= 4;
    if (key_held(VK_LWIN) || key_held(VK_RWIN)) m |= 8;
    if (g.down[0]) m |= 16;
    if (g.down[1]) m |= 32;
    if (g.down[2]) m |= 64;
    return m;
}

void push_event(int type, int button = 0, int code = 0, float dx = 0, float dy = 0) {
    LunarUiEvent e = {};
    e.type = type; e.button = button; e.code = code; e.mods = event_mods() | (event_src << 8);
    e.x = (float)g.mx; e.y = (float)g.my; e.dx = dx; e.dy = dy;
    /* ImGui's own IO, for code that draws ImGui widgets through cimgui */
    if (ImGui::GetCurrentContext()) {
        ImGuiIO &io = ImGui::GetIO();
        if (type == 1 || type == 2 || type == 3) io.AddMousePosEvent(e.x, e.y);
        if (type == 2 || type == 3) io.AddMouseButtonEvent(((button & 7) - 1) == 1 ? 2 : ((button & 7) - 1) == 2 ? 1 : (button & 7) - 1, type == 2);
        if (type == 4) io.AddMouseWheelEvent(dx, dy);
        if (type == 8) io.AddMousePosEvent(-FLT_MAX, -FLT_MAX);
    }
    /* consecutive moves collapse into one: only the last position matters */
    if (type == 1 && !g.events.empty() && g.events.back().type == 1) { g.events.back() = e; return; }
    g.events.push_back(e);
}

std::wstring wide(const char *s) {
    if (!s) return L"";
    int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, nullptr, 0);
    std::wstring r(n ? n - 1 : 0, L'\0');
    if (n) MultiByteToWideChar(CP_UTF8, 0, s, -1, &r[0], n);
    return r;
}
std::string utf8(const wchar_t *s, int len = -1) {
    int n = WideCharToMultiByte(CP_UTF8, 0, s, len, nullptr, 0, nullptr, nullptr);
    std::string r(n > 0 ? n : 0, '\0');
    if (n > 0) WideCharToMultiByte(CP_UTF8, 0, s, len, &r[0], n, nullptr, nullptr);
    if (len < 0 && !r.empty() && r.back() == '\0') r.pop_back();
    return r;
}

UINT window_dpi(HWND hwnd) {
    typedef UINT (WINAPI *Fn)(HWND);
    static Fn fn = (Fn)(void*)GetProcAddress(GetModuleHandleA("user32.dll"), "GetDpiForWindow");
    if (fn && hwnd) return fn(hwnd);
    HDC dc = GetDC(nullptr); UINT d = (UINT)GetDeviceCaps(dc, LOGPIXELSX); ReleaseDC(nullptr, dc); return d ? d : 96;
}

/* The DPI windows get on a monitor (shcore is loaded only for this). */
UINT monitor_dpi(HMONITOR mon, HWND fallback) {
    typedef HRESULT (WINAPI *Fn)(HMONITOR, int, UINT*, UINT*);
    static Fn fn = [] { HMODULE m = LoadLibraryExW(L"shcore.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        return m ? (Fn)(void*)GetProcAddress(m, "GetDpiForMonitor") : nullptr; }();
    UINT x = 0, y = 0;
    if (fn && mon && SUCCEEDED(fn(mon, 0 /* MDT_EFFECTIVE_DPI */, &x, &y)) && x) return x;
    return window_dpi(fallback);
}

/* A client rect grown to the window that has it, at `dpi`. */
void add_frame(RECT &r, DWORD style, DWORD ex, UINT dpi) {
    typedef BOOL (WINAPI *Fn)(LPRECT, DWORD, BOOL, DWORD, UINT);
    static Fn fn = (Fn)(void*)GetProcAddress(GetModuleHandleA("user32.dll"), "AdjustWindowRectExForDpi");
    if (fn) fn(&r, style, FALSE, ex, dpi); else AdjustWindowRectEx(&r, style, FALSE, ex);
}

void enable_dpi() {
    typedef BOOL (WINAPI *Fn)(DPI_AWARENESS_CONTEXT);
    static Fn fn = (Fn)(void*)GetProcAddress(GetModuleHandleA("user32.dll"), "SetProcessDpiAwarenessContext");
    if (fn) fn(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
}

int frame_thickness(HWND h) {
    UINT dpi = window_dpi(h);
    typedef int (WINAPI *Fn)(int, UINT);
    static Fn fn = (Fn)(void*)GetProcAddress(GetModuleHandleA("user32.dll"), "GetSystemMetricsForDpi");
    if (fn) return fn(SM_CXSIZEFRAME, dpi) + fn(SM_CXPADDEDBORDER, dpi);
    return GetSystemMetrics(SM_CXSIZEFRAME) + GetSystemMetrics(SM_CXPADDEDBORDER);
}

/* IUP's key codes for a virtual key, before modifiers (core.imgui.Runtime adds them). */
int key_code(WPARAM vk) {
    if ((vk >= 'A' && vk <= 'Z') || (vk >= '0' && vk <= '9')) return (int)vk;
    if (vk >= VK_F1 && vk <= VK_F24) return 0xFFBE + (int)(vk - VK_F1);
    if (vk >= VK_NUMPAD0 && vk <= VK_NUMPAD9) return '0' + (int)(vk - VK_NUMPAD0);
    switch (vk) {
    case VK_ESCAPE: return 0xFF1B; case VK_LEFT: return 0xFF51; case VK_UP: return 0xFF52;
    case VK_RIGHT: return 0xFF53; case VK_DOWN: return 0xFF54; case VK_HOME: return 0xFF50;
    case VK_PRIOR: return 0xFF55; case VK_NEXT: return 0xFF56; case VK_END: return 0xFF57;
    case VK_INSERT: return 0xFF63; case VK_DELETE: return 0xFFFF; case VK_BACK: return 8;
    case VK_TAB: return 9; case VK_RETURN: return 13; case VK_SPACE: return 32;
    case VK_PAUSE: return 0xFF13; case VK_SNAPSHOT: return 0xFF61; case VK_APPS: return 0xFF67;
    case VK_CLEAR: return 0xFFD2; case VK_HELP: return 0xFFD3;
    case VK_OEM_COMMA: return ','; case VK_OEM_MINUS: return '-'; case VK_OEM_PERIOD: return '.';
    case VK_OEM_PLUS: return '='; case VK_OEM_1: return ';'; case VK_OEM_2: return '/';
    case VK_OEM_3: return '`'; case VK_OEM_4: return '['; case VK_OEM_5: return '\\';
    case VK_OEM_6: return ']'; case VK_OEM_7: return '\'';
    case VK_ADD: return '+'; case VK_SUBTRACT: return '-'; case VK_MULTIPLY: return '*';
    case VK_DIVIDE: return '/'; case VK_DECIMAL: return '.';
    default: return 0;
    }
}

bool is_modifier(WPARAM vk) {
    return vk == VK_SHIFT || vk == VK_CONTROL || vk == VK_MENU || vk == VK_LWIN || vk == VK_RWIN
        || vk == VK_LSHIFT || vk == VK_RSHIFT || vk == VK_LCONTROL || vk == VK_RCONTROL
        || vk == VK_LMENU || vk == VK_RMENU || vk == VK_CAPITAL || vk == VK_NUMLOCK || vk == VK_SCROLL;
}

void add_key(WPARAM vk, bool down) {
    if (is_modifier(vk)) return;
    int code = key_code(vk);
    if (!code) return;
    g.keys.push_back({code, down, key_held(VK_SHIFT), key_held(VK_CONTROL), key_held(VK_MENU),
        key_held(VK_LWIN) || key_held(VK_RWIN)});
    push_event(down ? 5 : 6, 0, code);
}

void call_paint() {
    if (!g.ready || !g.L || g.paint_ref == LUA_NOREF || g.in_callback || g.frame_open) return;
    g.in_callback = true;
    lua_rawgeti(g.L, LUA_REGISTRYINDEX, g.paint_ref);
    if (lua_pcall(g.L, 0, 0, 0) != 0) lua_pop(g.L, 1);
    g.in_callback = false;
}

void mouse_to_client(HWND h, LPARAM l, bool screen) {
    POINT p = {GET_X_LPARAM(l), GET_Y_LPARAM(l)};
    /* a dialog window's points are reported in the main window's client coordinates */
    if (!screen && h != g.hwnd) ClientToScreen(h, &p);
    if (screen || h != g.hwnd) ScreenToClient(g.hwnd, &p);
    g.mx = p.x; g.my = p.y; g.inside = true;
}

int button_index(UINT m) {
    switch (m) {
    case WM_LBUTTONDOWN: case WM_LBUTTONUP: case WM_LBUTTONDBLCLK: return 0;
    case WM_MBUTTONDOWN: case WM_MBUTTONUP: case WM_MBUTTONDBLCLK: return 1;   /* IUP button 2 */
    case WM_RBUTTONDOWN: case WM_RBUTTONUP: case WM_RBUTTONDBLCLK: return 2;   /* IUP button 3 */
    }
    return -1;
}

LRESULT hit_test(HWND h, LPARAM l) {
    POINT p = {GET_X_LPARAM(l), GET_Y_LPARAM(l)};
    ScreenToClient(h, &p);
    RECT r; GetClientRect(h, &r);
    if (!IsZoomed(h) && !g.fullscreen) {
        int e = MulDiv(5, (int)window_dpi(h), 96);
        if (p.y < e) {
            if (p.x < e * 2) return HTTOPLEFT;
            if (p.x >= r.right - e * 2) return HTTOPRIGHT;
            return HTTOP;
        }
    }
    if (g.btn_close.contains(p.x, p.y)) return HTCLOSE;
    if (g.btn_max.contains(p.x, p.y)) return HTMAXBUTTON;
    if (g.btn_min.contains(p.x, p.y)) return HTMINBUTTON;
    if (g.caption.contains(p.x, p.y)) {
        for (const Rect &n : g.nodrag) if (n.contains(p.x, p.y)) return HTCLIENT;
        return HTCAPTION;
    }
    return HTCLIENT;
}

bool is_button_hit(WPARAM ht) { return ht == HTCLOSE || ht == HTMAXBUTTON || ht == HTMINBUTTON; }

/* The wheel is sent to the window with the keyboard, which an overlay window never has:
 * the event is for the one of this host's windows the pointer is over. */
void wheel_source(LPARAM l) {
    POINT pt = {GET_X_LPARAM(l), GET_Y_LPARAM(l)};
    HWND under = WindowFromPoint(pt);
    if (under == g.hwnd) event_src = 0;
    else if (Popup *p = popup_of(under)) event_src = p->id;
}

LRESULT CALLBACK wndproc(HWND h, UINT m, WPARAM w, LPARAM l) {
    /* The mouse is this file's alone: ImGui's own handler would SetCapture/ReleaseCapture
     * and track leaves too, and its ReleaseCapture on button-up arrives here as
     * WM_CAPTURECHANGED before the button-up itself, which read as a second release (every
     * click fired twice). ImGui's IO is fed from the ordered events instead (push_event). */
    { Popup *src = popup_of(h); event_src = src ? src->id : 0; }
    bool mouse_msg = (m >= WM_MOUSEFIRST && m <= WM_MOUSELAST) || (m >= WM_NCMOUSEMOVE && m <= WM_NCXBUTTONDBLCLK)
        || m == WM_MOUSELEAVE || m == WM_NCMOUSELEAVE || m == WM_CAPTURECHANGED || m == WM_SETCURSOR;
    if (!mouse_msg && g.device && ImGui::GetCurrentContext() && ImGui::GetIO().BackendPlatformUserData) ImGui_ImplWin32_WndProcHandler(h, m, w, l);
    switch (m) {
    case WM_GETMINMAXINFO:
        if (!g.fullscreen) {
            auto mm = (MINMAXINFO*)l;
            DefWindowProcW(h, m, w, l);
            mm->ptMinTrackSize = {std::max((int)mm->ptMinTrackSize.x, g.min_w), std::max((int)mm->ptMinTrackSize.y, g.min_h)};
            mm->ptMaxTrackSize = {std::max(g.min_w, g.max_w), std::max(g.min_h, g.max_h)};
            return 0;
        }
        break;
    case LUNAR_TRAY_MESSAGE:
        if (w == LUNAR_TRAY_ID) {
            int button = 0, pressed = 0, dbl = 0;
            switch ((UINT)l) {
            case WM_LBUTTONDOWN: button = 1; pressed = 1; break;
            case WM_LBUTTONUP: button = 1; break;
            case WM_LBUTTONDBLCLK: button = 1; pressed = 1; dbl = 1; break;
            case WM_MBUTTONDOWN: button = 2; pressed = 1; break;
            case WM_MBUTTONUP: button = 2; break;
            case WM_MBUTTONDBLCLK: button = 2; pressed = 1; dbl = 1; break;
            case WM_RBUTTONDOWN: button = 3; pressed = 1; break;
            case WM_RBUTTONUP: button = 3; break;
            case WM_RBUTTONDBLCLK: button = 3; pressed = 1; dbl = 1; break;
            }
            if (button) {
                LunarUiEvent e = {}; e.type = 10; e.button = button + (dbl ? 8 : 0);
                e.dx = (float)pressed; e.dy = (float)dbl; g.events.push_back(e);
            }
        }
        return 0;
    case WM_NCCALCSIZE:
        if (w && g.custom_frame && !g.fullscreen) {
            NCCALCSIZE_PARAMS *p = (NCCALCSIZE_PARAMS*)l;
            LONG top = p->rgrc[0].top;
            LRESULT r = DefWindowProcW(h, m, w, l);
            p->rgrc[0].top = top;                          /* the caption becomes client area */
            if (IsZoomed(h)) p->rgrc[0].top += frame_thickness(h);   /* keep it on screen */
            return r;
        }
        break;
    case WM_NCHITTEST:
        if (g.custom_frame && !g.fullscreen) {
            LRESULT r = DefWindowProcW(h, m, w, l);
            if (r != HTCLIENT) return r;
            return hit_test(h, l);
        }
        break;
    case WM_NCMOUSEMOVE:
        if (g.custom_frame && is_button_hit(w)) {
            mouse_to_client(h, l, true);
            push_event(1);
            if (!g.nc_tracking) {
                TRACKMOUSEEVENT t = {sizeof(t), TME_LEAVE | TME_NONCLIENT, h, 0};
                TrackMouseEvent(&t); g.nc_tracking = true;
            }
            return 0;
        }
        if (g.custom_frame && !g.tracked && g.inside) { g.inside = false; g.mx = g.my = -1; push_event(8); }
        break;
    case WM_NCMOUSELEAVE:
        g.nc_tracking = false;
        if (!g.tracked && g.inside) { g.inside = false; g.mx = g.my = -1; push_event(8); }
        break;
    case WM_NCLBUTTONDOWN: case WM_NCLBUTTONDBLCLK:
        if (g.custom_frame && is_button_hit(w)) {
            mouse_to_client(h, l, true); g.pressed[0]++; g.down[0] = true; push_event(2, 1); return 0;
        }
        push_event(11);   /* a press on the frame or the caption closes open menus */
        break;
    case WM_NCRBUTTONDOWN: case WM_NCMBUTTONDOWN:
        push_event(11);
        break;
    case WM_NCLBUTTONUP:
        if (g.custom_frame && is_button_hit(w)) {
            mouse_to_client(h, l, true); g.released[0]++; g.down[0] = false; push_event(3, 1); return 0;
        }
        break;
    case WM_ERASEBKGND: return 1;
    case WM_CLOSE: g.close = true; return 0;
    case WM_DESTROY: g.alive = false; return 0;
    case WM_ENTERSIZEMOVE: g.in_sizemove = true; push_event(11); SetTimer(h, 1, 16, nullptr); return 0;
    case WM_EXITSIZEMOVE: g.in_sizemove = false; KillTimer(h, 1); return 0;
    case WM_TIMER: if (w == 1) { call_paint(); return 0; } break;
    case WM_SIZE:
        g.resized = true;
        if (w != SIZE_MINIMIZED) call_paint();
        return 0;
    case WM_PAINT: {
        PAINTSTRUCT ps; BeginPaint(h, &ps); EndPaint(h, &ps);
        if (g.in_sizemove) call_paint();
        return 0;
    }
    case WM_DPICHANGED: {
        RECT *r = (RECT*)l;
        SetWindowPos(h, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top, SWP_NOZORDER | SWP_NOACTIVATE);
        g.resized = true;
        return 0;
    }
    case WM_SETCURSOR:
        if (LOWORD(l) == HTCLIENT && g.cursor) { SetCursor(g.cursor); return TRUE; }
        break;
    case WM_KEYDOWN: case WM_SYSKEYDOWN:
        add_key(w, true);
        if (m == WM_SYSKEYDOWN && w == VK_F4) break;   /* Alt+F4 still closes */
        return 0;
    case WM_KEYUP: case WM_SYSKEYUP: add_key(w, false); return 0;
    case WM_SYSCHAR: return 0;                       /* no menu-bar beep on Alt+letter */
    case WM_CHAR: {
        wchar_t c = (wchar_t)w;
        if (c >= 0xD800 && c <= 0xDBFF) { g.high_surrogate = c; return 0; }
        if (c < 32 || c == 127) return 0;
        if (c >= 0xDC00 && c <= 0xDFFF && g.high_surrogate) {
            wchar_t pair[2] = {g.high_surrogate, c}; g.chars.push_back(utf8(pair, 2)); g.high_surrogate = 0;
        } else {
            wchar_t one[1] = {c}; g.chars.push_back(utf8(one, 1));
        }
        push_event(7, 0, (int)g.chars.size() - 1);
        return 0;
    }
    case WM_LBUTTONDOWN: case WM_MBUTTONDOWN: case WM_RBUTTONDOWN:
    case WM_LBUTTONDBLCLK: case WM_MBUTTONDBLCLK: case WM_RBUTTONDBLCLK: {
        int b = button_index(m);
        mouse_to_client(h, l, false);
        g.pressed[b]++; g.down[b] = true;
        bool dbl = m == WM_LBUTTONDBLCLK || m == WM_MBUTTONDBLCLK || m == WM_RBUTTONDBLCLK;
        if (dbl) g.dbl[b]++;
        push_event(2, b + 1 + (dbl ? 8 : 0));
        SetCapture(h);
        return 0;
    }
    case WM_LBUTTONUP: case WM_MBUTTONUP: case WM_RBUTTONUP: {
        int b = button_index(m);
        mouse_to_client(h, l, false);
        g.released[b]++; g.down[b] = false;
        push_event(3, b + 1);
        if (!g.down[0] && !g.down[1] && !g.down[2]) ReleaseCapture();
        return 0;
    }
    case WM_CAPTURECHANGED:
        /* another window took the mouse while a button was held: that is a release (an
           overlay window that hides hands the mouse to its owner, whose button-up follows) */
        if ((HWND)l != h && !is_ours((HWND)l))
            for (int i = 0; i < 3; i++) if (g.down[i]) { g.down[i] = false; g.released[i]++; push_event(3, i + 1); }
        break;
    case WM_ACTIVATEAPP:
        /* another application came forward: open menus and dropdowns close, as Windows' do */
        if (!w) push_event(11);
        break;
    case WM_MOUSEWHEEL: {
        float d = (float)GET_WHEEL_DELTA_WPARAM(w) / WHEEL_DELTA;
        g.wheel_y += d;
        wheel_source(l);
        push_event(4, 0, 0, 0, d);
        return 0;
    }
    case WM_MOUSEHWHEEL: {
        float d = (float)GET_WHEEL_DELTA_WPARAM(w) / WHEEL_DELTA;
        g.wheel_x += d;
        wheel_source(l);
        push_event(4, 0, 0, d, 0);
        return 0;
    }
    case WM_MOUSEMOVE:
        mouse_to_client(h, l, false);
        push_event(1);
        if (g.tracked != h) { TRACKMOUSEEVENT t = {sizeof(t), TME_LEAVE, h, 0}; TrackMouseEvent(&t); g.tracked = h; }
        return 0;
    case WM_MOUSELEAVE:
        if (g.tracked == h) g.tracked = nullptr;
        /* into another of this host's windows: its moves follow, so the pointer never left */
        if (!g.down[0] && !g.down[1] && !g.down[2] && !over_other_client(h)) { g.inside = false; g.mx = g.my = -1; push_event(8); }
        return 0;
    case WM_DROPFILES: {
        HDROP drop = (HDROP)w;
        UINT n = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
        for (UINT i = 0; i < n; i++) {
            wchar_t path[MAX_PATH * 4]; DragQueryFileW(drop, i, path, MAX_PATH * 4);
            g.files.push_back(utf8(path));
            push_event(9, 0, (int)g.files.size() - 1);
        }
        DragFinish(drop);
        return 0;
    }
    }
    return DefWindowProcW(h, m, w, l);
}

/* A dialog window: its own close, size and frame; everything else (keys, characters, the
 * client mouse, cursor, drops, sizing loops) is the main window's handling. */
LRESULT CALLBACK popup_wndproc(HWND h, UINT m, WPARAM w, LPARAM l) {
    Popup *p = popup_of(h);
    switch (m) {
    case WM_GETMINMAXINFO:
        if (p) {
            auto mm = (MINMAXINFO*)l;
            DefWindowProcW(h, m, w, l);
            mm->ptMinTrackSize = {std::max((int)mm->ptMinTrackSize.x, p->min_w), std::max((int)mm->ptMinTrackSize.y, p->min_h)};
            mm->ptMaxTrackSize = {std::max(p->min_w, p->max_w), std::max(p->min_h, p->max_h)};
            return 0;
        }
        break;
    case WM_CLOSE: if (p) p->close = true; return 0;   /* Lua runs CLOSE_CB and hides it */
    case WM_DESTROY: return 0;
    case WM_ERASEBKGND: return 1;
    case WM_SIZE: if (w != SIZE_MINIMIZED) call_paint(); return 0;
    case WM_PAINT: { PAINTSTRUCT ps; BeginPaint(h, &ps); EndPaint(h, &ps); if (g.in_sizemove) call_paint(); return 0; }
    case 0x02E4: /* WM_GETDPISCALEDSIZE */
        /* Lua lays the content out in pixels, at the main window's scale: on a monitor with
           another scale the window keeps its client and only its frame changes. Windows'
           own suggestion scales the client too, which cut fields and buttons off. */
        if (p) {
            RECT r; GetClientRect(h, &r);
            add_frame(r, p->style, p->ex, (UINT)w);
            SIZE *s = (SIZE*)l; s->cx = r.right - r.left; s->cy = r.bottom - r.top;
            return TRUE;
        }
        break;
    case WM_DPICHANGED: {
        if (p && p->placing) return 0;
        RECT *r = (RECT*)l;
        SetWindowPos(h, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top, SWP_NOZORDER | SWP_NOACTIVATE);
        return 0;
    }
    case WM_NCLBUTTONDOWN: case WM_NCRBUTTONDOWN: case WM_NCMBUTTONDOWN:
        event_src = p ? p->id : 0; push_event(11);   /* as the main window's frame does */
        return DefWindowProcW(h, m, w, l);
    case WM_NCHITTEST:
        /* a glass dialog's shadow margin lets the mouse through to the page beneath */
        if (p && p->underlay && p->inset > 0) {
            POINT pt = {GET_X_LPARAM(l), GET_Y_LPARAM(l)}; ScreenToClient(h, &pt);
            RECT c; GetClientRect(h, &c);
            if (pt.x < p->inset || pt.y < p->inset || pt.x >= c.right - p->inset || pt.y >= c.bottom - p->inset)
                return HTTRANSPARENT;
        }
        return DefWindowProcW(h, m, w, l);
    case WM_NCCALCSIZE: case WM_NCMOUSEMOVE: case WM_NCMOUSELEAVE:
    case WM_NCLBUTTONUP: case WM_NCLBUTTONDBLCLK:
        return DefWindowProcW(h, m, w, l);
    }
    return wndproc(h, m, w, l);
}

/* An overlay window: it never takes activation or the keyboard (its owner keeps the caret
 * and the keys), the margin around what it shows lets the mouse through to the window
 * under it, and its client mouse is the main window's handling, like a dialog window's. */
LRESULT CALLBACK overlay_wndproc(HWND h, UINT m, WPARAM w, LPARAM l) {
    Popup *p = popup_of(h);
    switch (m) {
    case WM_MOUSEACTIVATE: return MA_NOACTIVATE;
    case WM_NCHITTEST: {
        if (!p || p->passthrough) return HTTRANSPARENT;
        POINT pt = {GET_X_LPARAM(l), GET_Y_LPARAM(l)}; ScreenToClient(h, &pt);
        RECT c; GetClientRect(h, &c);
        if (pt.x < p->inset || pt.y < p->inset || pt.x >= c.right - p->inset || pt.y >= c.bottom - p->inset) return HTTRANSPARENT;
        return HTCLIENT;
    }
    case WM_ERASEBKGND: return 1;
    case WM_PAINT: { PAINTSTRUCT ps; BeginPaint(h, &ps); EndPaint(h, &ps); return 0; }
    case WM_CLOSE: return 0;
    case WM_DPICHANGED: return 0;   /* its pixels are the main window's, as a dialog window's are */
    case WM_SHOWWINDOW:
        /* the owner is restored: Windows shows again what it hid when the owner was
           minimised, which must not bring back one that was closed in between */
        if (w && l == SW_PARENTOPENING && p && !p->shown) return 0;
        break;
    case WM_NCDESTROY: if (p) p->hwnd = nullptr; break;   /* its owner went: Lua finds it gone */
    case WM_SETCURSOR: case WM_CAPTURECHANGED: case WM_MOUSELEAVE:
        return wndproc(h, m, w, l);
    }
    if (m >= WM_MOUSEFIRST && m <= WM_MOUSELAST) return wndproc(h, m, w, l);
    return DefWindowProcW(h, m, w, l);
}

/* -- Fonts ------------------------------------------------------------------- */

uint16_t be16(const unsigned char *p) { return (uint16_t)((p[0] << 8) | p[1]); }
uint32_t be32(const unsigned char *p) { return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3]; }

bool read_file(const std::wstring &path, std::vector<unsigned char> &out) {
    HANDLE f = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr);
    if (f == INVALID_HANDLE_VALUE) return false;
    LARGE_INTEGER size; GetFileSizeEx(f, &size);
    out.resize((size_t)size.QuadPart);
    DWORD got = 0; BOOL ok = ReadFile(f, out.data(), (DWORD)out.size(), &got, nullptr);
    CloseHandle(f);
    return ok && got == out.size();
}

/* The metrics GDI would report, from the face's own tables. */
void read_metrics(const MappedFontSource &d, Face &face) {
    if (d.size() < 12) return;
    size_t base = 0;
    if (be32(&d[0]) == 0x74746366 /* ttcf */ && d.size() >= 16) base = be32(&d[12]);
    if (base + 12 > d.size()) return;
    uint16_t n = be16(&d[base + 4]);
    const unsigned char *head = nullptr, *hhea = nullptr, *os2 = nullptr;
    for (uint16_t i = 0; i < n; i++) {
        size_t rec = base + 12 + (size_t)i * 16;
        if (rec + 16 > d.size()) return;
        uint32_t tag = be32(&d[rec]), off = be32(&d[rec + 8]), len = be32(&d[rec + 12]);
        if ((size_t)off + len > d.size()) continue;
        if (tag == 0x68656164) head = &d[off];
        else if (tag == 0x68686561) hhea = &d[off];
        else if (tag == 0x4F532F32 && len >= 78) os2 = &d[off];
    }
    if (!head || !hhea) return;
    face.upm = (float)be16(head + 18);
    face.hhea_asc = (float)(int16_t)be16(hhea + 4);
    face.hhea_desc = (float)(int16_t)be16(hhea + 6);
    if (os2) {
        face.avg = (float)(int16_t)be16(os2 + 2);
        face.win_asc = (float)be16(os2 + 74);
        face.win_desc = (float)be16(os2 + 76);
    } else {
        face.win_asc = face.hhea_asc; face.win_desc = -face.hhea_desc; face.avg = face.upm / 2;
    }
    face.metrics = face.upm > 0 && face.hhea_asc - face.hhea_desc > 0;
}

Face &face_of(int id) {
    if (id < 0 || id >= (int)g.faces.size()) id = 0;
    return g.faces[(size_t)id];
}

/* ImGui's size for an em size in pixels. */
float imgui_size(const Face &f, float px) {
    if (!f.metrics) return px * 1.33f;
    return px * (f.hhea_asc - f.hhea_desc) / f.upm;
}

/* GDI places the baseline at tmAscent (usWinAscent); ImGui at the hhea ascender. */
float baseline_shift(const Face &f, float px) {
    if (!f.metrics) return 0;
    return std::round(px * f.win_asc / f.upm) - px * f.hhea_asc / f.upm;
}

MappedFontSource *font_source(const std::string &path) {
    std::wstring full = wide(path.c_str());
    wchar_t resolved[32768];
    DWORD n = GetFullPathNameW(full.c_str(), (DWORD)(sizeof(resolved)/sizeof(*resolved)), resolved, nullptr);
    if (n && n < sizeof(resolved)/sizeof(*resolved)) full.assign(resolved, n);
    CharLowerBuffW(full.data(), (DWORD)full.size());
    std::string key = utf8(full.c_str());
    auto found = g.font_sources.find(key);
    if (found != g.font_sources.end()) return found->second.get();
    HANDLE file=CreateFileW(wide(path.c_str()).c_str(),GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_DELETE,
        nullptr,OPEN_EXISTING,FILE_ATTRIBUTE_NORMAL,nullptr);
    if(file==INVALID_HANDLE_VALUE)return nullptr;
    auto mapped=std::make_unique<MappedFontSource>();
    mapped->key=key;
    LARGE_INTEGER size={};
    if(GetFileSizeEx(file,&size) && size.QuadPart>100 && size.QuadPart<=INT_MAX) {
        mapped->length=(size_t)size.QuadPart;
        mapped->mapping=CreateFileMappingW(file,nullptr,PAGE_READONLY,0,0,nullptr);
        if(mapped->mapping)mapped->view=MapViewOfFile(mapped->mapping,FILE_MAP_READ,0,0,0);
    }
    CloseHandle(file);
    if(!mapped->view)return nullptr;
    auto entry = g.font_sources.emplace(key, std::move(mapped));
    auto *source = entry.first->second.get();
    lunarimgui_gdi_register_font_data(source->data(), path.c_str());
    return source;
}

void merge_fallbacks(float size) {
    wchar_t windir[MAX_PATH]; GetWindowsDirectoryW(windir, MAX_PATH);
    const wchar_t *names[] = {L"\\Fonts\\seguisym.ttf", L"\\Fonts\\segoeui.ttf"};
    for (const wchar_t *name : names) {
        std::wstring p = std::wstring(windir) + name;
        if (GetFileAttributesW(p.c_str()) == INVALID_FILE_ATTRIBUTES) continue;
        ImFontConfig cfg; cfg.MergeMode = true; cfg.PixelSnapH = true;
        auto *bytes = font_source(utf8(p.c_str()));
        if (!bytes) continue;
        cfg.FontDataOwnedByAtlas = false;
        ImGui::GetIO().Fonts->AddFontFromMemoryTTF(bytes->data(), (int)bytes->size(), size, &cfg);
    }
}

int load_face(const std::string &path) {
    auto *bytes = font_source(path);
    if (!bytes) return -1;
    auto hit = g.face_by_path.find(bytes->key);
    if (hit != g.face_by_path.end()) return hit->second;
    Face face;
    read_metrics(*bytes, face);
    ImFontConfig cfg; cfg.PixelSnapH = true; cfg.OversampleH = 1; cfg.OversampleV = 1;
    cfg.RasterizerMultiply = 1.4f;   /* closer to the weight GDI ClearType gave IUP text */
    cfg.FontDataOwnedByAtlas = false;
    ImFont *font = ImGui::GetIO().Fonts->AddFontFromMemoryTTF(bytes->data(), (int)bytes->size(), 16.0f, &cfg);
    if (!font) return -1;
    merge_fallbacks(16.0f);
    face.font = font;
    g.faces.push_back(face);
    int id = (int)g.faces.size() - 1;
    g.face_by_path[bytes->key] = id;
    return id;
}

std::string lower(std::string s) { for (char &c : s) c = (char)tolower((unsigned char)c); return s; }
std::string squash(const std::string &s) {
    std::string r; for (char c : s) if (c != ' ' && c != '-' && c != '_') r += (char)tolower((unsigned char)c); return r;
}

std::string exe_dir() {
    wchar_t path[MAX_PATH * 4]; DWORD n = GetModuleFileNameW(nullptr, path, MAX_PATH * 4);
    std::wstring p(path, n); size_t cut = p.find_last_of(L"\\/");
    return utf8(p.substr(0, cut).c_str());
}

void find_bundled(const std::wstring &dir, const std::string &want, std::string &found) {
    WIN32_FIND_DATAW fd; HANDLE h = FindFirstFileW((dir + L"\\*").c_str(), &fd);
    if (h == INVALID_HANDLE_VALUE) return;
    do {
        std::wstring name = fd.cFileName;
        if (name == L"." || name == L"..") continue;
        std::wstring full = dir + L"\\" + name;
        if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) { find_bundled(full, want, found); }
        else {
            std::string n = utf8(name.c_str());
            size_t dot = n.find_last_of('.');
            std::string ext = dot == std::string::npos ? "" : lower(n.substr(dot));
            if ((ext == ".ttf" || ext == ".otf") && squash(n.substr(0, dot)) == want) found = utf8(full.c_str());
        }
    } while (found.empty() && FindNextFileW(h, &fd));
    FindClose(h);
}

std::string find_font(const std::string &face, bool bold, bool italic) {
    std::string style = bold && italic ? " bold italic" : bold ? " bold" : italic ? " italic" : "";
    std::string want = lower(face) + style;
    /* fonts the themes bundle, e.g. assets/Themes/Carbon/IBMPlexSans-Bold.otf */
    std::string bundled;
    std::string key = squash(face) + squash(style.empty() ? "regular" : style);
    find_bundled(wide((exe_dir() + "\\assets\\Themes").c_str()), key, bundled);
    if (bundled.empty() && style.empty()) find_bundled(wide((exe_dir() + "\\assets\\Themes").c_str()), squash(face), bundled);
    if (!bundled.empty()) return bundled;
    wchar_t windir[MAX_PATH]; GetWindowsDirectoryW(windir, MAX_PATH);
    HKEY roots[2] = {HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE};
    const wchar_t *sub = L"SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Fonts";
    for (HKEY root : roots) {
        HKEY h;
        if (RegOpenKeyExW(root, sub, 0, KEY_READ, &h) != ERROR_SUCCESS) continue;
        for (DWORD i = 0;; i++) {
            wchar_t name[512], val[1024]; DWORD ns = 512, vs = sizeof(val), type;
            if (RegEnumValueW(h, i, name, &ns, nullptr, &type, (LPBYTE)val, &vs) != ERROR_SUCCESS) break;
            std::string n = lower(utf8(name));
            size_t paren = n.find(" (");
            if (paren != std::string::npos) n = n.substr(0, paren);
            /* "Cambria & Cambria Math": any member of a collection name */
            bool match = false;
            size_t start = 0;
            while (start <= n.size()) {
                size_t amp = n.find(" & ", start);
                std::string part = n.substr(start, amp == std::string::npos ? std::string::npos : amp - start);
                if (part == want || (style.empty() && part == want + " regular")) match = true;
                if (amp == std::string::npos) break;
                start = amp + 3;
            }
            if (match) {
                RegCloseKey(h);
                std::wstring v = val;
                if (v.find(L'\\') == std::wstring::npos) v = std::wstring(windir) + L"\\Fonts\\" + v;
                return utf8(v.c_str());
            }
        }
        RegCloseKey(h);
    }
    return "";
}

/* -- Window ------------------------------------------------------------------ */

/* The ImGui context and fonts exist from the moment the module loads: the host measures
 * text (natural sizes, theme probes) long before the first window opens. */
void ensure_imgui() {
    if (ImGui::GetCurrentContext()) return;
    IMGUI_CHECKVERSION();
    ImGui::CreateContext();
    /* Rounded edges: anti-aliased fills and lines (ImGui's defaults, said here so nothing
       turns them off), and arcs at half ImGui's default error, so corners of 17 px radius
       and more get up to twice the segments instead of visible steps */
    { ImGuiStyle &st = ImGui::GetStyle();
      st.AntiAliasedFill = st.AntiAliasedLines = st.AntiAliasedLinesUseTex = true;
      st.CircleTessellationMaxError = 0.15f; }
    ImGuiIO &io = ImGui::GetIO();
    const char *glyphs = getenv("LUNAR_GLYPHS");
    if (!glyphs || strcmp(glyphs, "stb") != 0)
        io.Fonts->SetFontLoader(lunarimgui_gdi_font_loader());
    io.Fonts->TexMinHeight = 512;   /* every start outgrew 128 and 256 and copied the atlas each time */
    io.IniFilename = nullptr; io.LogFilename = nullptr;
    io.ConfigFlags |= ImGuiConfigFlags_NoMouseCursorChange;
    io.DisplaySize = ImVec2(1280, 800);
    /* font 0: Segoe UI when present, else ImGui's own */
    wchar_t windir[MAX_PATH]; GetWindowsDirectoryW(windir, MAX_PATH);
    std::string segoe = utf8((std::wstring(windir) + L"\\Fonts\\segoeui.ttf").c_str());
    if (load_face(segoe) != 0) {
        Face f; f.font = io.Fonts->AddFontDefault(); f.metrics = false;
        g.faces.insert(g.faces.begin(), f);
    }
}

void release_target() { if (g.rtv) { g.rtv->Release(); g.rtv = nullptr; } }

bool create_target() {
    ID3D11Texture2D *back = nullptr;
    if (FAILED(g.swap->GetBuffer(0, __uuidof(ID3D11Texture2D), (void**)&back)) || !back) return false;
    HRESULT hr = g.device->CreateRenderTargetView(back, nullptr, &g.rtv);
    D3D11_TEXTURE2D_DESC d; back->GetDesc(&d); g.sc_w = (int)d.Width; g.sc_h = (int)d.Height;
    back->Release();
    return SUCCEEDED(hr);
}

/* A flip-model swap chain for `hwnd`, or the blit model before Windows 10. */
IDXGISwapChain *create_swap_chain(ID3D11Device *device, HWND hwnd, HRESULT *why = nullptr) {
    IDXGIDevice *dxgi = nullptr; IDXGIAdapter *adapter = nullptr; IDXGIFactory *factory = nullptr;
    IDXGISwapChain *swap = nullptr;
    bool ok = SUCCEEDED(device->QueryInterface(__uuidof(IDXGIDevice), (void**)&dxgi)) && dxgi &&
        SUCCEEDED(dxgi->GetAdapter(&adapter)) && adapter &&
        SUCCEEDED(adapter->GetParent(__uuidof(IDXGIFactory), (void**)&factory)) && factory;
    if (ok) {
        DXGI_SWAP_CHAIN_DESC sd = {};
        sd.BufferCount = 2; sd.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
        sd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT; sd.OutputWindow = hwnd;
        sd.SampleDesc.Count = 1; sd.Windowed = TRUE; sd.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
        if (FAILED(factory->CreateSwapChain(device, &sd, &swap))) {
            sd.SwapEffect = DXGI_SWAP_EFFECT_DISCARD; sd.BufferCount = 1;
            HRESULT hr = factory->CreateSwapChain(device, &sd, &swap);
            if (FAILED(hr)) swap = nullptr;
            if (why) *why = hr;
        }
        /* Alt+Enter is the app's to handle, not DXGI's */
        if (swap) factory->MakeWindowAssociation(hwnd, DXGI_MWA_NO_ALT_ENTER);
    }
    if (factory) factory->Release();
    if (adapter) adapter->Release();
    if (dxgi) dxgi->Release();
    return swap;
}

HRESULT create_d3d_device(D3D_DRIVER_TYPE driver, ID3D11Device **device, ID3D11DeviceContext **ctx) {
    const D3D_FEATURE_LEVEL levels[] = { D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_1, D3D_FEATURE_LEVEL_10_0 };
    return D3D11CreateDevice(nullptr, driver, nullptr, 0, levels, 3, D3D11_SDK_VERSION, device, nullptr, ctx);
}

/* The hardware device, made on a thread of its own while the app starts: the driver takes
   100 ms and more, and needs no window. The first create_device(hardware) takes it. */
struct { HANDLE thread; ID3D11Device *device; ID3D11DeviceContext *ctx; } prewarm;

DWORD WINAPI prewarm_main(LPVOID) {
    if (FAILED(create_d3d_device(D3D_DRIVER_TYPE_HARDWARE, &prewarm.device, &prewarm.ctx))) {
        prewarm.device = nullptr; prewarm.ctx = nullptr;
    }
    return 0;
}

bool prewarm_take(ID3D11Device **device, ID3D11DeviceContext **ctx) {
    if (!prewarm.thread) return false;
    WaitForSingleObject(prewarm.thread, INFINITE);
    CloseHandle(prewarm.thread); prewarm.thread = nullptr;
    *device = prewarm.device; *ctx = prewarm.ctx;
    prewarm.device = nullptr; prewarm.ctx = nullptr;
    return *device != nullptr;
}

/* Unused (WARP is chosen, or no window opened). The thread must end before the process does. */
void prewarm_discard() {
    ID3D11Device *device; ID3D11DeviceContext *ctx;
    if (prewarm_take(&device, &ctx)) { ctx->Release(); device->Release(); }
}

bool create_device(D3D_DRIVER_TYPE driver) {
#ifdef LUNAR_DEV_BUILD
    // Deterministic integration fault injection, absent from packaged builds.
    char test_failure[16] = "";
    GetEnvironmentVariableA("LUNAR_TEST_DEVICE_FAILURE", test_failure, sizeof(test_failure));
    if (!_stricmp(test_failure,"all")
        || (!_stricmp(test_failure,"hardware") && driver==D3D_DRIVER_TYPE_HARDWARE)
        || (!_stricmp(test_failure,"warp") && driver==D3D_DRIVER_TYPE_WARP)) {
        g.renderer_error = "injected_device_creation_failure"; return false;
    }
#endif
    HRESULT hr = S_OK;
    if (driver != D3D_DRIVER_TYPE_HARDWARE || !prewarm_take(&g.device, &g.ctx))
        hr = create_d3d_device(driver, &g.device, &g.ctx);
    if (SUCCEEDED(hr)) {
        g.swap = create_swap_chain(g.device, g.hwnd, &hr);
        if (!g.swap && SUCCEEDED(hr)) hr = E_FAIL;
    }
    if (FAILED(hr)) {
        char error[32]; sprintf_s(error, "0x%08lX", (unsigned long)hr);
        g.renderer_error = error;
        if (g.swap) { g.swap->Release(); g.swap = nullptr; }
        if (g.ctx) { g.ctx->Release(); g.ctx = nullptr; }
        if (g.device) { g.device->Release(); g.device = nullptr; }
        return false;
    }
    g.warp = driver == D3D_DRIVER_TYPE_WARP;
    if (!create_target()) {
        g.renderer_error = "render_target_creation_failed";
        if (g.swap) { g.swap->Release(); g.swap = nullptr; }
        if (g.ctx) { g.ctx->Release(); g.ctx = nullptr; }
        if (g.device) { g.device->Release(); g.device = nullptr; }
        return false;
    }
    g.renderer = g.warp ? "warp" : "hardware";
    IDXGIDevice *dxgi_device = nullptr; IDXGIAdapter *adapter = nullptr;
    if (SUCCEEDED(g.device->QueryInterface(__uuidof(IDXGIDevice),(void**)&dxgi_device)) && dxgi_device) {
        if (SUCCEEDED(dxgi_device->GetAdapter(&adapter)) && adapter) {
            DXGI_ADAPTER_DESC desc = {};
            if (SUCCEEDED(adapter->GetDesc(&desc))) g.adapter_description = utf8(desc.Description);
            adapter->Release();
        }
        dxgi_device->Release();
    }
    return true;
}

bool popup_swap_create(Popup *p);
void popup_hide(Popup *p);
void popup_lists_begin(Popup *p);
std::string lower(std::string s);

void release_overlay_target() {
    if (g.ov_rtv) { g.ov_rtv->Release(); g.ov_rtv = nullptr; }
    if (g.ov_tex) { g.ov_tex->Release(); g.ov_tex = nullptr; }
    if (g.ov_copy) { g.ov_copy->Release(); g.ov_copy = nullptr; }
    g.ov_w = g.ov_h = 0;
}

void glass_release();
void scene_release();
void release_renderer_gpu() {
    release_frame_copy();
    scene_release();
    glass_release();
    release_retired_textures();
    if (g.ctx) { g.ctx->ClearState(); g.ctx->Flush(); }
    release_overlay_target();
    for (Popup *p : popups) {
        if (p->rtv) { p->rtv->Release(); p->rtv = nullptr; }
        if (p->swap) { p->swap->Release(); p->swap = nullptr; }
        p->sc_w = p->sc_h = 0;
    }
    release_target();
    for (auto &t : g.textures) {
        if (t.second.srv) { t.second.srv->Release(); t.second.srv = nullptr; }
    }
    if (ImGui::GetCurrentContext() && ImGui::GetIO().BackendRendererUserData)
        ImGui_ImplDX11_Shutdown();
    // DX11 shutdown destroys viewport platform data too. Recreate the Win32
    // backend with it, otherwise GetWindowDpiScale dereferences a cleared viewport.
    if (ImGui::GetCurrentContext() && ImGui::GetIO().BackendPlatformUserData)
        ImGui_ImplWin32_Shutdown();
    if (g.swap) { g.swap->Release(); g.swap = nullptr; }
    if (g.ctx) { g.ctx->Release(); g.ctx = nullptr; }
    if (g.device) { g.device->Release(); g.device = nullptr; }
}

bool restore_textures() {
    for (auto &entry : g.textures) {
        State::Texture &t = entry.second;
        if (t.pixels.empty()) continue;
        D3D11_TEXTURE2D_DESC d = {};
        d.Width = (UINT)t.w; d.Height = (UINT)t.h; d.MipLevels = 1; d.ArraySize = 1;
        d.Format = DXGI_FORMAT_R8G8B8A8_UNORM; d.SampleDesc.Count = 1;
        d.Usage = D3D11_USAGE_DEFAULT; d.BindFlags = D3D11_BIND_SHADER_RESOURCE;
        std::vector<unsigned char> unpacked;
        if (t.packed && !lunar_backup::unpack(t.pixels,(size_t)t.w*t.h*4,unpacked)) return false;
        D3D11_SUBRESOURCE_DATA init = {};
        init.pSysMem = t.packed ? unpacked.data() : t.pixels.data(); init.SysMemPitch = (UINT)t.w * 4;
        ID3D11Texture2D *texture = nullptr;
        if (FAILED(g.device->CreateTexture2D(&d, &init, &texture)) || !texture) return false;
        HRESULT hr = g.device->CreateShaderResourceView(texture, nullptr, &t.srv);
        texture->Release();
        if (FAILED(hr) || !t.srv) return false;
    }
    return true;
}

#include "lunar_glass_d3d11.inc"
#include "lunar_scene_d3d11.inc"

bool initialize_renderer_backends() {
    if (!ImGui::GetCurrentContext()) return false;
    if (!ImGui::GetIO().BackendPlatformUserData && !ImGui_ImplWin32_Init(g.hwnd)) {
        g.renderer_error = "win32_backend_init_failed"; return false;
    }
#ifdef LUNAR_DEV_BUILD
    char test_failure[32] = "";
    GetEnvironmentVariableA("LUNAR_TEST_DEVICE_FAILURE", test_failure, sizeof(test_failure));
    if (!g.warp && !_stricmp(test_failure,"hardware_pipeline")) {
        g.renderer_error = "injected_hardware_pipeline_failure"; return false;
    }
#endif
    if (!ImGui_ImplDX11_Init(g.device,g.ctx) || !ImGui_ImplDX11_CreateDeviceObjects()) {
        g.renderer_error = "imgui_device_objects_failed"; return false;
    }
    if (!restore_textures()) { g.renderer_error = "texture_restore_failed"; return false; }
    return true;
}

bool restore_renderer(bool reset) {
    if (!g.hwnd || g.resetting) return false;
    g.resetting = true;
    bool was_hardware = g.device && !g.warp;
    g.renderer_status = reset ? "resetting" : "initializing";
    if (reset) {
        g.renderer_resets++;
        g.renderer_status = "resetting";
    }
    release_renderer_gpu();
    char want[32] = "";
    GetEnvironmentVariableA("LUNAR_RENDERER", want, sizeof(want));
    /* Unset: the preference (Settings > Appearance > Hardware acceleration), "auto" by
       default: hardware first, WARP if it cannot start. A GPU driver costs about 30 MiB
       of private memory more than WARP (docs/imgui-port.md, Performance); off is "warp".
       "default" (WARP, the GPU only if WARP cannot start) is still accepted. */
    g.renderer_requested = want[0] ? want : g.renderer_preference;
    std::string requested = lower(g.renderer_requested);
    /* WARP rasterizes on the CPU's cores; on a low-power machine (two logical processors
       or fewer) that would starve the app, so the default takes the GPU there. */
    if (requested == "default" && GetActiveProcessorCount(ALL_PROCESSOR_GROUPS) <= 2) {
        requested = "auto";
        g.fallback_reason = "low_power_cpu_prefers_hardware";
    }
    bool default_warp = requested == "default";
    bool force_warp = requested == "warp";
    bool force_hardware = requested == "hardware" || requested == "gpu";
    /* A removed hardware adapter should not be retried forever: reset directly onto
       WARP, while an initial auto selection remains hardware-first. */
    /* A changed preference chooses afresh using the startup policy. */
    bool first_hardware = !force_warp && !default_warp && (!reset || force_hardware || g.reselecting);
    if (reset && was_hardware && !first_hardware && !g.reselecting) {
        ++g.renderer_fallbacks;
        g.fallback_reason = "hardware_device_recreated_on_warp";
    }
    bool ok = create_device(first_hardware ? D3D_DRIVER_TYPE_HARDWARE : D3D_DRIVER_TYPE_WARP);
    if (!ok && first_hardware) {
        g.fallback_reason = "hardware_creation_failed: " + g.renderer_error;
        g.renderer_fallbacks++;
        g.renderer_status = "hardware_failed_using_warp";
        ok = create_device(D3D_DRIVER_TYPE_WARP);
    } else if (!ok && default_warp && (!reset || g.reselecting)) {
        g.fallback_reason = "warp_creation_failed: " + g.renderer_error;
        g.renderer_fallbacks++;
        g.renderer_status = "warp_failed_using_hardware";
        ok = create_device(D3D_DRIVER_TYPE_HARDWARE);
    } else if (!ok && force_warp) {
        g.renderer_status = "warp_failed";
    }
    if (!ok) {
        g.renderer_status = "unavailable";
        g.resetting = false;
        return false;
    }
    if (!initialize_renderer_backends()) {
        bool retry_warp = !g.warp;
        g.fallback_reason = "hardware_initialization_failed: " + g.renderer_error;
        release_renderer_gpu();
        if (retry_warp) {
            ++g.renderer_fallbacks;
            ok = create_device(D3D_DRIVER_TYPE_WARP) && initialize_renderer_backends();
        } else ok = false;
        if (!ok) {
            release_renderer_gpu(); g.renderer_status="unavailable"; g.resetting=false; return false;
        }
    }
    for (Popup *p : popups) if (p->hwnd && !p->overlay && !popup_swap_create(p)) {
        popup_hide(p);
        g.renderer_error = "popup_swap_chain_restore_failed";
        g.renderer_status = "partial";
    }
    if (g.renderer_status == "resetting" || g.renderer_status == "initializing" || g.renderer_status == "not_open" ||
        g.renderer_status == "hardware_failed_using_warp")
        g.renderer_status = g.warp ? "ready_warp" : "ready_hardware";
    g.device_reason = S_OK;
    g.resetting = false;
    return true;
}

bool popup_swap_create(Popup *p) {
    if (!p || !p->hwnd || !g.device) return false;
    p->swap = create_swap_chain(g.device, p->hwnd);
    return p->swap != nullptr;
}

bool ensure_context() {
    if (g.device) return ImGui::GetIO().BackendRendererUserData != nullptr;
    ensure_imgui();
    if (!ImGui::GetIO().BackendPlatformUserData && !ImGui_ImplWin32_Init(g.hwnd)) return false;
    if (!restore_renderer(false)) return false;
    return true; // restore_renderer initialized the backend against the new device
}

/* The swap chain follows the client size before each present. */
bool fit_target() {
    RECT r; GetClientRect(g.hwnd, &r);
    int w = std::max(1, (int)r.right), h = std::max(1, (int)r.bottom);
    if (w == g.sc_w && h == g.sc_h && g.rtv) return true;
    release_target();
    g.ctx->OMSetRenderTargets(0, nullptr, nullptr);
    HRESULT hr = g.swap->ResizeBuffers(0, (UINT)w, (UINT)h, DXGI_FORMAT_UNKNOWN, 0);
    if (FAILED(hr)) {
        g.device_reason = g.device->GetDeviceRemovedReason();
        if (FAILED(g.device_reason)) g.renderer_status = "device_lost";
        return false;
    }
    return create_target();
}

/* A dialog's RASTERSIZE is its whole window under IUP (iupdrvDialogGetDecoration takes the
 * frame out for the child), so the size Lua asks for is the window's; this is kept for
 * code that has a client size. */
[[maybe_unused]] void client_to_window(int &w, int &h, DWORD style, DWORD ex) {
    if (g.custom_frame) return;   /* the client is the whole window but the side frames */
    RECT r = {0, 0, w, h};
    typedef BOOL (WINAPI *Fn)(LPRECT, DWORD, BOOL, DWORD, UINT);
    static Fn fn = (Fn)(void*)GetProcAddress(GetModuleHandleA("user32.dll"), "AdjustWindowRectExForDpi");
    if (fn) fn(&r, style, FALSE, ex, window_dpi(g.hwnd)); else AdjustWindowRectEx(&r, style, FALSE, ex);
    w = r.right - r.left; h = r.bottom - r.top;
}

void monitor_rects(RECT &work, RECT &full) {
    HMONITOR mon = g.hwnd ? MonitorFromWindow(g.hwnd, MONITOR_DEFAULTTONEAREST)
                          : MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
    MONITORINFO mi = {sizeof(mi)}; GetMonitorInfoW(mon, &mi);
    work = mi.rcWork; full = mi.rcMonitor;
}

void set_fullscreen(bool on) {
    if (on == g.fullscreen) return;
    if (on) {
        GetWindowPlacement(g.hwnd, &g.saved_placement);
        g.saved_style = GetWindowLongW(g.hwnd, GWL_STYLE);
        RECT work, full; monitor_rects(work, full);
        g.fullscreen = true;
        SetWindowLongW(g.hwnd, GWL_STYLE, (g.saved_style & ~WS_OVERLAPPEDWINDOW) | WS_POPUP);
        SetWindowPos(g.hwnd, HWND_TOP, full.left, full.top, full.right - full.left, full.bottom - full.top,
            SWP_FRAMECHANGED | SWP_NOOWNERZORDER);
    } else {
        g.fullscreen = false;
        SetWindowLongW(g.hwnd, GWL_STYLE, g.saved_style);
        SetWindowPlacement(g.hwnd, &g.saved_placement);
        SetWindowPos(g.hwnd, nullptr, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED);
    }
    g.resized = true;
}

Rect rect_field(lua_State *L, int idx, const char *name) {
    Rect r;
    if (name) { lua_getfield(L, idx, name); idx = lua_gettop(L); }
    if (lua_istable(L, idx)) {
        lua_getfield(L, idx, "x"); r.x = (int)lua_tonumber(L, -1); lua_pop(L, 1);
        lua_getfield(L, idx, "y"); r.y = (int)lua_tonumber(L, -1); lua_pop(L, 1);
        lua_getfield(L, idx, "w"); r.w = (int)lua_tonumber(L, -1); lua_pop(L, 1);
        lua_getfield(L, idx, "h"); r.h = (int)lua_tonumber(L, -1); lua_pop(L, 1);
    }
    if (name) lua_pop(L, 1);
    return r;
}

/* The back buffer of the main window, or of a dialog window (screenshot's 6th argument),
 * with the overlay windows that belong to it drawn over it where they are on screen. With
 * `extend` (the 7th) the image grows to hold what of them lies outside the window; the
 * area no window covers is a flat purple. */
void write_shot(IDXGISwapChain *swap = nullptr, HWND hwnd = nullptr) {
    Shot &s = g.shot;
    if (!swap) { swap = g.swap; hwnd = g.hwnd; }
    s.pending = false; s.ok = false;
    RECT rc; GetClientRect(hwnd, &rc);
    int W = rc.right, H = rc.bottom;
    int x = s.w > 0 ? std::max(0, s.x) : 0, y = s.w > 0 ? std::max(0, s.y) : 0;
    int w = s.w > 0 ? std::min(s.w, W - x) : W, h = s.h > 0 ? std::min(s.h, H - y) : H;
    if (w <= 0 || h <= 0) return;
    /* the window's part (wx, wy, w, h) and the image (ix, iy, iw, ih), in its client pixels */
    Popup *self = s.popup ? popup_by_id(s.popup) : nullptr;
    int ox = self ? self->at.x : 0, oy = self ? self->at.y : 0;
    std::vector<Popup*> over;
    for (Popup *p : popups) if (p->overlay && p->visible && p->shown && p->owner == s.popup && p->bits && p->bits_w > 0) over.push_back(p);
    std::sort(over.begin(), over.end(), [](Popup *a, Popup *b) { return a->order < b->order; });
    int wx = x, wy = y, ix = x, iy = y, ix2 = x + w, iy2 = y + h;
    if (s.extend) for (Popup *p : over) {
        ix = std::min(ix, p->at.x - ox); iy = std::min(iy, p->at.y - oy);
        ix2 = std::max(ix2, p->at.x - ox + p->bits_w); iy2 = std::max(iy2, p->at.y - oy + p->bits_h);
    }
    int iw = ix2 - ix, ih = iy2 - iy;
    std::vector<unsigned char> img((size_t)iw * ih * 4);
    for (size_t i = 0; i < img.size(); i += 4) { img[i] = 64; img[i + 1] = 0; img[i + 2] = 64; img[i + 3] = 255; }
    std::vector<unsigned char> px((size_t)w * h * 4);
    /* the back buffer through a CPU-readable copy, rows bottom-up as the BMP wants them */
    ID3D11Texture2D *back = nullptr;
    if (FAILED(swap->GetBuffer(0, __uuidof(ID3D11Texture2D), (void**)&back)) || !back) return;
    D3D11_TEXTURE2D_DESC d; back->GetDesc(&d);
    d.Usage = D3D11_USAGE_STAGING; d.BindFlags = 0; d.CPUAccessFlags = D3D11_CPU_ACCESS_READ; d.MiscFlags = 0;
    ID3D11Texture2D *copy = nullptr;
    if (FAILED(g.device->CreateTexture2D(&d, nullptr, &copy)) || !copy) { back->Release(); return; }
    g.ctx->CopyResource(copy, back);
    D3D11_MAPPED_SUBRESOURCE map;
    if (FAILED(g.ctx->Map(copy, 0, D3D11_MAP_READ, 0, &map))) { copy->Release(); back->Release(); return; }
    for (int row = 0; row < h; row++) {
        const unsigned char *src = (const unsigned char*)map.pData + (size_t)(y + row) * map.RowPitch + (size_t)x * 4;
        memcpy(&px[(size_t)(h - 1 - row) * w * 4], src, (size_t)w * 4);
    }
    g.ctx->Unmap(copy, 0);
    copy->Release(); back->Release();
    /* into the image (bottom-up RGBA, like px), then each overlay window over it: its
       pixels are premultiplied BGRA, top-down */
    for (int row = 0; row < h; row++)
        memcpy(&img[((size_t)(ih - 1 - (wy - iy + (h - 1 - row))) * iw + (size_t)(wx - ix)) * 4], &px[(size_t)row * w * 4], (size_t)w * 4);
    for (Popup *p : over) {
        int px0 = p->at.x - ox, py0 = p->at.y - oy;
        for (int sy = 0; sy < p->bits_h; sy++) {
            int dy = py0 + sy - iy;
            if (dy < 0 || dy >= ih) continue;
            const unsigned char *src = p->bits + (size_t)sy * p->dib_w * 4;
            unsigned char *dst = &img[(size_t)(ih - 1 - dy) * iw * 4];
            for (int sx = 0; sx < p->bits_w; sx++) {
                int dx = px0 + sx - ix;
                if (dx < 0 || dx >= iw) continue;
                const unsigned char *sp = src + (size_t)sx * 4; unsigned char *dp = dst + (size_t)dx * 4;
                int inv = 255 - sp[3];
                dp[0] = (unsigned char)(sp[2] + dp[0] * inv / 255); dp[1] = (unsigned char)(sp[1] + dp[1] * inv / 255);
                dp[2] = (unsigned char)(sp[0] + dp[2] * inv / 255);
            }
        }
    }
    px.swap(img); w = iw; h = ih;
    FILE *f = _wfopen(wide(s.path.c_str()).c_str(), L"wb");
    if (!f) return;
    uint32_t data = (uint32_t)px.size(), file = 54 + data;
    unsigned char hdr[54] = {'B', 'M'};
    memcpy(hdr + 2, &file, 4); uint32_t off = 54; memcpy(hdr + 10, &off, 4);
    uint32_t bih = 40; memcpy(hdr + 14, &bih, 4);
    int32_t bw = w, bh = h; memcpy(hdr + 18, &bw, 4); memcpy(hdr + 22, &bh, 4); /* bottom-up, like GL */
    uint16_t planes = 1, bpp = 32; memcpy(hdr + 26, &planes, 2); memcpy(hdr + 28, &bpp, 2);
    memcpy(hdr + 34, &data, 4);
    fwrite(hdr, 1, 54, f);
    for (size_t i = 0; i < px.size(); i += 4) { std::swap(px[i], px[i + 2]); }
    fwrite(px.data(), 1, px.size(), f);
    fclose(f);
    s.ok = true;
}

ImDrawList *scratch_list() {
    static ImDrawList *list = nullptr;
    if (!list) list = IM_NEW(ImDrawList)(ImGui::GetDrawListSharedData());
    list->_ResetForNewFrame();
    list->PushClipRectFullScreen();
    return list;
}
/* Calls between frames land on a scratch list that is never rendered. */
ImDrawList *draw() { return g.frame_open && !g.lists.empty() ? g.lists[(size_t)g.layer] : scratch_list(); }

/* -- Measuring with GDI ------------------------------------------------------------
 * IUP's Windows driver sizes every piece of text with GDI (iupwin_font.c): the font is
 * CreateFont(-MulDiv(pt, dpi, 72), 0, 0, 0, bold ? FW_BOLD : FW_NORMAL, italic, ...,
 * face), a line is GetTextExtentPoint32 wide, lines are tmHeight apart, and a SIZE unit
 * comes from tmAveCharWidth and tmHeight. Natural sizes, wrap points and ellipses are
 * worked out from those numbers, so this host measures with GDI too and lays out to the
 * pixel the way IUP did; ImGui only draws. */
using GdiSizeLRU = std::list<std::pair<int,int>>;
struct GdiSize { HFONT font = nullptr; TEXTMETRICW tm = {}; GdiSizeLRU::iterator recent; };
struct GdiFont { std::wstring face; bool bold = false, italic = false; std::unordered_map<int, GdiSize> sizes; };
std::vector<GdiFont> gdi_fonts;
HDC gdi_dc = nullptr;
GdiSizeLRU gdi_sizes;
constexpr size_t GDI_SIZE_LIMIT = 256;
void clear_gdi_sizes() {
    for(auto &font:gdi_fonts) { for(auto &size:font.sizes)DeleteObject(size.second.font);font.sizes.clear(); }
    gdi_sizes.clear();if(gdi_dc)DeleteDC(gdi_dc);gdi_dc=nullptr;
}

GdiSize *gdi_size(int id, float px) {
    if (id < 0 || id >= (int)gdi_fonts.size()) return nullptr;
    int height = (int)std::lround(px);
    if (height <= 0) return nullptr;
    GdiFont &f = gdi_fonts[(size_t)id];
    auto it = f.sizes.find(height);
    if (it != f.sizes.end()) { gdi_sizes.splice(gdi_sizes.begin(),gdi_sizes,it->second.recent);return &it->second; }
    if (!gdi_dc) gdi_dc = CreateCompatibleDC(nullptr);
    GdiSize gs;
    gs.font = CreateFontW(-height, 0, 0, 0, f.bold ? FW_BOLD : FW_NORMAL, f.italic, FALSE, FALSE,
        DEFAULT_CHARSET, OUT_TT_PRECIS, CLIP_DEFAULT_PRECIS, DEFAULT_QUALITY, FF_DONTCARE | DEFAULT_PITCH, f.face.c_str());
    if (!gs.font) return nullptr;
    HGDIOBJ old = SelectObject(gdi_dc, gs.font);
    GetTextMetricsW(gdi_dc, &gs.tm);
    SelectObject(gdi_dc, old);
    while(gdi_sizes.size()>=GDI_SIZE_LIMIT) {
        auto key=gdi_sizes.back();auto &old_font=gdi_fonts[(size_t)key.first];
        auto entry=old_font.sizes.find(key.second);
        if(entry!=old_font.sizes.end()){DeleteObject(entry->second.font);old_font.sizes.erase(entry);}
        gdi_sizes.pop_back();
    }
    gdi_sizes.emplace_front(id,height);gs.recent=gdi_sizes.begin();
    return &(f.sizes[height] = gs);
}

/* winFontGetTextSize: the widest line, and tmHeight per line (a last empty line after a
 * final newline does not count). With wrap > 0, DrawText's word breaking at that width. */
bool gdi_text_size(int id, float px, const char *s, size_t len, float wrap, float *out) {
    GdiSize *gs = gdi_size(id, px);
    if (!gs) return false;
    HGDIOBJ old = SelectObject(gdi_dc, gs->font);
    std::wstring w;
    if (len) {
        int n = MultiByteToWideChar(CP_UTF8, 0, s, (int)len, nullptr, 0);
        w.resize((size_t)n);
        MultiByteToWideChar(CP_UTF8, 0, s, (int)len, &w[0], n);
    }
    if (wrap > 0 && !w.empty()) {
        RECT rc = {0, 0, (LONG)wrap, 0};
        DrawTextW(gdi_dc, w.c_str(), (int)w.size(), &rc, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX | DT_EXPANDTABS);
        out[0] = (float)(rc.right - rc.left); out[1] = (float)(rc.bottom - rc.top);
        SelectObject(gdi_dc, old);
        return true;
    }
    LONG max_w = 0; int lines = 1;
    size_t start = 0;
    for (size_t i = 0; i <= w.size(); i++) {
        if (i == w.size() || w[i] == L'\n') {
            size_t end = i;
            if (end > start && w[end - 1] == L'\r') end--;
            if (end > start) {
                SIZE sz = {0, 0};
                GetTextExtentPoint32W(gdi_dc, w.c_str() + start, (int)(end - start), &sz);
                if (sz.cx > max_w) max_w = sz.cx;
            }
            if (i < w.size() && i + 1 < w.size()) lines++;
            start = i + 1;
        }
    }
    SelectObject(gdi_dc, old);
    out[0] = (float)max_w;
    out[1] = (float)(gs->tm.tmHeight * lines);
    return true;
}

/* Where GDI puts each character of a line (GetTextExtentExPoint's cumulative extents),
 * so glyphs are drawn exactly where the measurements say they are: a run of text that
 * Lua placed by measuring continues without a gap, and an ellipsis lands where IUP's
 * did. Cached per font, size and string. */
struct GdiLine { std::vector<uint32_t> cps; std::vector<float> xs; };
using GdiLineEntry = std::pair<std::string, GdiLine>;
using GdiLineList = std::list<GdiLineEntry>;
GdiLineList gdi_lines;
std::unordered_map<std::string_view, GdiLineList::iterator> gdi_line_index;
size_t gdi_line_bytes = 0;
constexpr size_t GDI_LINE_BUDGET = 512 * 1024, GDI_LINE_ENTRIES = 2048;
size_t line_bytes(const GdiLineEntry &entry) {
    return entry.first.capacity() + 1 + entry.second.cps.capacity()*sizeof(uint32_t)
        + entry.second.xs.capacity()*sizeof(float) + sizeof(GdiLineEntry) + 128;
}
void clear_gdi_lines() { gdi_line_index.clear(); gdi_lines.clear(); gdi_line_bytes = 0; }

const GdiLine *gdi_line(int id, float px, const char *s, size_t len, GdiLine &uncached) {
    GdiSize *gs = gdi_size(id, px);
    if (!gs) return nullptr;
    std::string key;
    key.reserve(len + 16);
    key.append((const char*)&id, sizeof(id));
    int height = (int)std::lround(px);
    key.append((const char*)&height, sizeof(height));
    key.append(s, len);
    auto hit = gdi_line_index.find(key);
    if (hit != gdi_line_index.end()) {
        gdi_lines.splice(gdi_lines.begin(), gdi_lines, hit->second);
        return &hit->second->second;
    }
    GdiLine line;
    std::wstring w;
    std::vector<int> start16;
    const char *p = s, *end = s + len;
    while (p < end) {
        unsigned int c = 0;
        int n = ImTextCharFromUtf8(&c, p, end);
        if (n <= 0) { n = 1; c = 0xFFFD; }
        p += n;
        line.cps.push_back(c);
        start16.push_back((int)w.size());
        if (c >= 0x10000) { c -= 0x10000; w += (wchar_t)(0xD800 + (c >> 10)); w += (wchar_t)(0xDC00 + (c & 0x3FF)); }
        else w += (wchar_t)c;
    }
    std::vector<int> dx(w.size() + 1, 0);
    if (!w.empty()) {
        HGDIOBJ old = SelectObject(gdi_dc, gs->font);
        SIZE sz;
        GetTextExtentExPointW(gdi_dc, w.c_str(), (int)w.size(), 0, nullptr, dx.data(), &sz);
        SelectObject(gdi_dc, old);
    }
    for (size_t k = 0; k < line.cps.size(); k++) line.xs.push_back(start16[k] == 0 ? 0.0f : (float)dx[(size_t)start16[k] - 1]);
    GdiLineEntry entry(std::move(key), std::move(line));
    const size_t bytes = line_bytes(entry);
    if (bytes > GDI_LINE_BUDGET) { uncached = std::move(entry.second); return &uncached; }
    while (!gdi_lines.empty() && (gdi_line_bytes + bytes > GDI_LINE_BUDGET || gdi_lines.size() >= GDI_LINE_ENTRIES)) {
        auto &old = gdi_lines.back();
        gdi_line_bytes -= line_bytes(old);
        gdi_line_index.erase(std::string_view(old.first));
        gdi_lines.pop_back();
    }
    gdi_lines.push_front(std::move(entry));
    gdi_line_index.emplace(std::string_view(gdi_lines.front().first), gdi_lines.begin());
    gdi_line_bytes += bytes;
    return &gdi_lines.front().second;
}

/* One line of text with ImGui's glyphs at GDI's positions (ImFont::RenderText's quad and
 * fine-clip code, with the pen moved by GDI instead of by the glyph's own advance). */
bool draw_text_gdi(ImDrawList *dl, int face, int gid, float px, float x, float y, ImU32 col,
                   const char *s, size_t len, const ImVec4 &fine) {
    if ((col & IM_COL32_A_MASK) == 0 || !len) return true;
    GdiLine uncached;
    const GdiLine *line = gdi_line(gid, px, s, len, uncached);
    if (!line) return false;
    Face &f = face_of(face);
    float size = imgui_size(f, px);
    ImFontBaked *baked = f.font->GetFontBaked(size);
    if (!baked) return false;
    float scale = size / baked->Size;
    x = std::round(x); y = std::round(y + baseline_shift(f, px));
    ImVec4 clip = dl->_CmdHeader.ClipRect;
    clip.x = std::max(clip.x, fine.x); clip.y = std::max(clip.y, fine.y);
    clip.z = std::min(clip.z, fine.z); clip.w = std::min(clip.w, fine.w);
    if (clip.x >= clip.z || clip.y >= clip.w) return true;
    const ImU32 col_untinted = col | ~IM_COL32_A_MASK;
    for (size_t k = 0; k < line->cps.size(); k++) {
        unsigned int c = line->cps[k];
        if (c == '\n' || c == '\r' || c == '\t') continue;
        /* ImWchar has 16 bits: a character past them would come out as some other one */
        const ImFontGlyph *glyph = baked->FindGlyph(c > 0xFFFF ? (ImWchar)0xFFFD : (ImWchar)c);
        if (!glyph || !glyph->Visible) continue;
        float pen = x + line->xs[k];
        float x1 = pen + glyph->X0 * scale, x2 = pen + glyph->X1 * scale;
        float y1 = y + glyph->Y0 * scale, y2 = y + glyph->Y1 * scale;
        if (x1 > clip.z || x2 < clip.x || y1 > clip.w || y2 < clip.y) continue;
        float u1 = glyph->U0, v1 = glyph->V0, u2 = glyph->U1, v2 = glyph->V1;
        if (x1 < clip.x) { u1 = u1 + (1.0f - (x2 - clip.x) / (x2 - x1)) * (u2 - u1); x1 = clip.x; }
        if (y1 < clip.y) { v1 = v1 + (1.0f - (y2 - clip.y) / (y2 - y1)) * (v2 - v1); y1 = clip.y; }
        if (x2 > clip.z) { u2 = u1 + ((clip.z - x1) / (x2 - x1)) * (u2 - u1); x2 = clip.z; }
        if (y2 > clip.w) { v2 = v1 + ((clip.w - y1) / (y2 - y1)) * (v2 - v1); y2 = clip.w; }
        if (y1 >= y2 || x1 >= x2) continue;
        dl->PrimReserve(6, 4);
        dl->PrimRectUV(ImVec2(x1, y1), ImVec2(x2, y2), ImVec2(u1, v1), ImVec2(u2, v2), glyph->Colored ? col_untinted : col);
    }
    return true;
}

/* -- Lua --------------------------------------------------------------------- */

int l_open(lua_State *L) {
    luaL_checktype(L, 1, LUA_TTABLE);
    std::string title;
    lua_getfield(L, 1, "title"); if (lua_isstring(L, -1)) title = lua_tostring(L, -1); lua_pop(L, 1);
    int w = 1280, h = 800, x = CW_USEDEFAULT, y = CW_USEDEFAULT;
    lua_getfield(L, 1, "w"); if (lua_isnumber(L, -1)) w = (int)lua_tointeger(L, -1); lua_pop(L, 1);
    lua_getfield(L, 1, "h"); if (lua_isnumber(L, -1)) h = (int)lua_tointeger(L, -1); lua_pop(L, 1);
    bool has_x = false, has_y = false;
    lua_getfield(L, 1, "x"); if (lua_isnumber(L, -1)) { x = (int)lua_tointeger(L, -1); has_x = true; } lua_pop(L, 1);
    lua_getfield(L, 1, "y"); if (lua_isnumber(L, -1)) { y = (int)lua_tointeger(L, -1); has_y = true; } lua_pop(L, 1);
    lua_getfield(L, 1, "maximized"); bool maximized = lua_toboolean(L, -1) != 0; lua_pop(L, 1);
    lua_getfield(L, 1, "borderless"); g.custom_frame = lua_toboolean(L, -1) != 0; lua_pop(L, 1);
    lua_getfield(L, 1, "hidden"); bool hidden = lua_toboolean(L, -1) != 0; lua_pop(L, 1);
    enable_dpi();
    WNDCLASSEXW wc = {sizeof(wc)};
    wc.style = CS_DBLCLKS | CS_OWNDC;
    wc.hInstance = GetModuleHandleW(nullptr); wc.lpfnWndProc = wndproc; wc.lpszClassName = L"LunarImGuiHost";
    wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
    wc.hIcon = LoadIconW(wc.hInstance, MAKEINTRESOURCEW(1));
    RegisterClassExW(&wc);
    DWORD style = WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, ex = WS_EX_APPWINDOW;
    int ww = w, wh = h;
    /* w x h is the window (RASTERSIZE), as IUP sizes a dialog */
    RECT work, full; monitor_rects(work, full);
    if (!has_x) x = work.left + std::max(0, (int)(work.right - work.left - ww) / 2);
    if (!has_y) y = work.top + std::max(0, (int)(work.bottom - work.top - wh) / 2);
    g.hwnd = CreateWindowExW(ex, wc.lpszClassName, wide(title.c_str()).c_str(), style, x, y, ww, wh,
        nullptr, nullptr, wc.hInstance, nullptr);
    if (!g.hwnd) { lua_pushboolean(L, 0); lua_pushstring(L, "CreateWindowExW failed"); return 2; }
    WNDCLASSEXW vc = {sizeof(vc)}; vc.lpfnWndProc = video_wndproc; vc.hInstance = wc.hInstance;
    vc.hCursor = LoadCursor(nullptr, IDC_ARROW); vc.hbrBackground = (HBRUSH)(COLOR_WINDOW + 1);
    vc.lpszClassName = VIDEO_CLASS; RegisterClassExW(&vc);
    DragAcceptFiles(g.hwnd, TRUE);
    BOOL dark = TRUE; DwmSetWindowAttribute(g.hwnd, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &dark, sizeof(dark));
    if (g.custom_frame) SetWindowPos(g.hwnd, nullptr, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED);
    g.alive = true;
    if (!ensure_context()) {
        std::string error = g.renderer_error.empty() ? "renderer_unavailable" : g.renderer_error;
        release_renderer_gpu();
        DestroyWindow(g.hwnd); g.hwnd = nullptr; g.alive = false;
        lua_pushboolean(L, 0); lua_pushstring(L, error.c_str()); return 2;
    }
    if (!hidden) {
        /* The launcher's request wins, as for IUP's first ShowWindow: a process started
           hidden or minimized (STARTUPINFO, e.g. Start-Process -WindowStyle Hidden) stays so. */
        int cmd = maximized ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL;
        STARTUPINFOW si = {}; si.cb = sizeof(si); GetStartupInfoW(&si);
        if (si.dwFlags & STARTF_USESHOWWINDOW) {
            WORD w = si.wShowWindow;
            if (w == SW_HIDE || w == SW_MINIMIZE || w == SW_SHOWMINIMIZED || w == SW_SHOWMINNOACTIVE || w == SW_FORCEMINIMIZE)
                cmd = w;
        }
        ShowWindow(g.hwnd, cmd);
    }
    g.ready = true;
    lua_pushboolean(L, 1);
    return 1;
}

int l_close(lua_State *L) {
    while (!popups.empty()) popup_destroy(popups.back());
    if (g.tray) { tray_apply(false); g.tray = false; }
    for (auto &v : g.video_children) {
        if (v.hwnd) DestroyWindow(v.hwnd);
        if (v.brush) DeleteObject(v.brush);
    }
    g.video_children.clear();
    if (g.paint_ref != LUA_NOREF) { luaL_unref(L, LUA_REGISTRYINDEX, g.paint_ref); g.paint_ref = LUA_NOREF; }
    for (auto &t : g.textures) if (t.second.srv) t.second.srv->Release();
    g.textures.clear();
    release_frame_copy();
    scene_release();
    glass_release();
    release_retired_textures();
    clear_gdi_lines();
    clear_gdi_sizes();
    if (ImGui::GetCurrentContext()) {
        if (ImGui::GetIO().BackendRendererUserData) ImGui_ImplDX11_Shutdown();
        if (ImGui::GetIO().BackendPlatformUserData) ImGui_ImplWin32_Shutdown();
    }
    release_target();
    release_overlay_target();
    if (g.swap) { g.swap->Release(); g.swap = nullptr; }
    if (g.ctx) { g.ctx->Release(); g.ctx = nullptr; }
    if (g.device) { g.device->Release(); g.device = nullptr; }
    if (g.hwnd) { DestroyWindow(g.hwnd); g.hwnd = nullptr; }
    g.alive = false; g.ready = false;
    return 0;
}

int l_alive(lua_State *L) { lua_pushboolean(L, g.alive); return 1; }

int l_now(lua_State *L) {
    lua_pushnumber(L, std::chrono::duration<double>(std::chrono::steady_clock::now() - g.started).count());
    return 1;
}

int l_wait(lua_State *L) {
    double t = luaL_optnumber(L, 1, 0.016);
    /* rounded up: rounding down made the last part of a millisecond before a timer a busy loop */
    DWORD ms = t < 0 ? INFINITE : (DWORD)std::ceil(std::max(0.0, t * 1000.0));
    /* true when a message woke the wait, false when it timed out */
    DWORD r = MsgWaitForMultipleObjectsEx(0, nullptr, ms, QS_ALLINPUT, MWMO_INPUTAVAILABLE);
    lua_pushboolean(L, r == WAIT_OBJECT_0);
    return 1;
}

bool renderer_ready() {
    if (!g.device) return false;
    HRESULT reason = g.device->GetDeviceRemovedReason();
    if (SUCCEEDED(reason)) return true;
    g.device_reason = reason;
    char error[32]; sprintf_s(error, "0x%08lX", (unsigned long)reason);
    g.renderer_error = error;
    g.renderer_status = "device_lost";
    return restore_renderer(true);
}

int l_renderer(lua_State *L) {
    lua_newtable(L);
    lua_pushstring(L, g.renderer_requested.c_str()); lua_setfield(L, -2, "requested");
    lua_pushstring(L, g.device ? g.renderer.c_str() : "unavailable"); lua_setfield(L, -2, "active");
    lua_pushstring(L, g.adapter_description.c_str()); lua_setfield(L, -2, "adapter");
    lua_pushstring(L, g.fallback_reason.c_str()); lua_setfield(L, -2, "fallback_reason");
    lua_pushstring(L, g.renderer_status.c_str()); lua_setfield(L, -2, "status");
    lua_pushstring(L, g.renderer_error.c_str()); lua_setfield(L, -2, "error");
    lua_pushinteger(L, g.renderer_fallbacks); lua_setfield(L, -2, "fallbacks");
    lua_pushinteger(L, g.renderer_resets); lua_setfield(L, -2, "resets");
    lua_pushboolean(L, g.device_reason != S_OK); lua_setfield(L, -2, "device_lost");
    lua_pushinteger(L, (lua_Integer)(long long)g.device_reason); lua_setfield(L, -2, "device_reason");
    lua_pushboolean(L, g.device && g.rtv && ImGui::GetCurrentContext() &&
        ImGui::GetIO().BackendRendererUserData && ImGui::GetIO().BackendPlatformUserData);
    lua_setfield(L, -2, "ready");
    lua_pushstring(L, g.renderer_preference.c_str()); lua_setfield(L, -2, "preference");
    lua_pushstring(L, g.device && !g.warp && gg.ready && !gg.off ? "shader" : "baked"); lua_setfield(L, -2, "glass");
    lua_pushstring(L, gg.error.c_str()); lua_setfield(L, -2, "glass_error");
    lua_pushinteger(L, (lua_Integer)gg.surfaces); lua_setfield(L, -2, "glass_surfaces");
    lua_pushinteger(L, (lua_Integer)gg.copies); lua_setfield(L, -2, "glass_copies");
    lua_pushinteger(L, (lua_Integer)gg.passes); lua_setfield(L, -2, "glass_blur_passes");
    lua_pushinteger(L, (lua_Integer)gg.skips); lua_setfield(L, -2, "glass_skips");
    lua_pushinteger(L, (lua_Integer)gg.live_copies); lua_setfield(L, -2, "glass_live_copies");
    lua_pushinteger(L, (lua_Integer)gg.live_skips); lua_setfield(L, -2, "glass_live_skips");
    lua_pushinteger(L, (lua_Integer)gg.creations); lua_setfield(L, -2, "glass_creations");
    lua_pushnumber(L, gg.hash_us_sum); lua_setfield(L, -2, "glass_cpu_check_us_sum");
    lua_pushboolean(L, gg.timing); lua_setfield(L, -2, "glass_gpu_timing");
    lua_pushinteger(L, (lua_Integer)gg.gpu_frames); lua_setfield(L, -2, "glass_gpu_frames");
    lua_pushnumber(L, gg.gpu_glass_us_sum); lua_setfield(L, -2, "glass_gpu_us_sum");
    lua_pushnumber(L, gg.gpu_glass_us_max); lua_setfield(L, -2, "glass_gpu_us_max");
    lua_pushnumber(L, gg.gpu_glass_us_last); lua_setfield(L, -2, "glass_gpu_us_last");
    lua_pushnumber(L, gg.gpu_frame_us_sum); lua_setfield(L, -2, "gpu_frame_us_sum");
    lua_pushnumber(L, gg.gpu_copy_us_sum); lua_setfield(L, -2, "glass_gpu_copy_us_sum");
    lua_pushnumber(L, gg.gpu_blur_us_sum); lua_setfield(L, -2, "glass_gpu_blur_us_sum");
    lua_pushinteger(L, (lua_Integer)sg.renders); lua_setfield(L, -2, "scene_renders");
    lua_pushinteger(L, (lua_Integer)sg.presents); lua_setfield(L, -2, "scene_presents");
    lua_pushinteger(L, (lua_Integer)sg.refusals); lua_setfield(L, -2, "scene_refusals");
    lua_pushinteger(L, (lua_Integer)sg.creations); lua_setfield(L, -2, "scene_creations");
    lua_pushinteger(L, (lua_Integer)sg.sprites); lua_setfield(L, -2, "scene_sprites");
    lua_pushinteger(L, (lua_Integer)sg.texture_swaps); lua_setfield(L, -2, "scene_texture_swaps");
    lua_pushnumber(L, sg.cpu_us_sum); lua_setfield(L, -2, "scene_present_cpu_us_sum");
    lua_pushnumber(L, gg.gpu_scene_us_sum); lua_setfield(L, -2, "scene_gpu_us_sum");
    lua_pushinteger(L, (lua_Integer)gg.gpu_scene_frames); lua_setfield(L, -2, "scene_gpu_frames");
    lua_pushinteger(L, g.last_vtx); lua_setfield(L, -2, "frame_vertices");
    lua_pushinteger(L, g.last_idx); lua_setfield(L, -2, "frame_indices");
    return 1;
}

/* Hardware acceleration: "auto" (on) or "warp" (off). With `apply`, a live device is
   re-made at the next frame when the choice changes what it would pick. The
   second result stays true until that frame resolves the requested change. */
int l_renderer_preference(lua_State *L) {
    if (lua_isstring(L, 1)) {
        std::string want = lower(lua_tostring(L, 1));
        if (want != "auto" && want != "warp" && want != "hardware" && want != "default") return luaL_error(L, "bad renderer preference");
        bool changed = want != g.renderer_preference;
        if (!g.reselect) g.renderer_previous_preference = g.renderer_preference;
        g.renderer_preference = want;
        char env[32] = "";
        GetEnvironmentVariableA("LUNAR_RENDERER", env, sizeof(env));
        if (changed && lua_toboolean(L, 2) && g.device && !env[0]) {
            bool hw_now = !g.warp, hw_next = want != "warp" && (want != "default" || GetActiveProcessorCount(ALL_PROCESSOR_GROUPS) <= 2);
            if (hw_now != hw_next) { g.reselect = true; if (g.hwnd) PostMessageW(g.hwnd, WM_NULL, 0, 0); }
        }
    }
    lua_pushstring(L, g.renderer_preference.c_str());
    lua_pushboolean(L, g.reselect);
    return 2;
}

int l_renderer_reset(lua_State *L) {
    if (g.frame_open || g.in_callback) return luaL_error(L, "renderer reset must occur between frames");
    lua_pushboolean(L, restore_renderer(true));
    return 1;
}

int l_set_paint_callback(lua_State *L) {
    if (g.paint_ref != LUA_NOREF) luaL_unref(L, LUA_REGISTRYINDEX, g.paint_ref);
    g.paint_ref = LUA_NOREF;
    if (lua_isfunction(L, 1)) { lua_pushvalue(L, 1); g.paint_ref = luaL_ref(L, LUA_REGISTRYINDEX); }
    g.L = L;
    return 0;
}

void set_bool(lua_State *L, int t, const char *k, bool v) { lua_pushboolean(L, v); lua_setfield(L, t, k); }
void set_num(lua_State *L, int t, const char *k, double v) { lua_pushnumber(L, v); lua_setfield(L, t, k); }

void push_counts(lua_State *L, int t, const char *k, const int *v) {
    lua_createtable(L, 3, 0);
    for (int i = 0; i < 3; i++) { lua_pushinteger(L, v[i]); lua_rawseti(L, -2, i + 1); }
    lua_setfield(L, t, k);
}

int l_frame_begin(lua_State *L) {
    if (!g.hwnd || !g.device) return luaL_error(L, "frame_begin before open");
    if (!g.in_callback) {
        MSG m;
        while (PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE)) { TranslateMessage(&m); DispatchMessageW(&m); }
    }
    if (g.reselect && !g.resetting) {
        /* Hardware acceleration changed: the device reset path, between frames */
        g.reselect = false; g.reselecting = true;
        bool previous_warp = g.warp;
        if (!restore_renderer(true)) {
            std::string error = g.renderer_error;
            g.renderer_preference = previous_warp ? "warp" : "hardware";
            bool restored = restore_renderer(true);
            g.renderer_preference = g.renderer_previous_preference;
            g.renderer_requested = g.renderer_preference;
            g.renderer_error = "preference_change_failed: " + error;
            if (restored) g.renderer_status = "preference_not_applied";
        }
        g.reselecting = false;
    }
    if (!renderer_ready()) return luaL_error(L, "renderer unavailable: %s", g.renderer_error.c_str());
    RECT r; GetClientRect(g.hwnd, &r);
    int w = r.right, h = r.bottom;
    bool minimized = IsIconic(g.hwnd) || w <= 0 || h <= 0;
    if (minimized) { w = g.last_w; h = g.last_h; } else { g.last_w = w; g.last_h = h; }
    ImGuiIO &io = ImGui::GetIO();
    ImGui_ImplDX11_NewFrame(); ImGui_ImplWin32_NewFrame();
    io.DisplaySize = ImVec2((float)std::max(w, 1), (float)std::max(h, 1));
    ImGui::NewFrame();
    g.lists.clear();
    g.lists.push_back(ImGui::GetBackgroundDrawList());
    g.lists.push_back(ImGui::GetForegroundDrawList());
    g.layer = 0;
    for (Popup *p : popups) popup_lists_begin(p);
    g.frame_open = true;

    /* This frame's input moves to the frame_* buffers, which stay valid until the next
     * frame_begin while Lua reads them through the FFI. */
    g.frame_events.swap(g.events); g.events.clear();
    g.frame_chars.swap(g.chars); g.chars.clear();
    g.frame_files.swap(g.files); g.files.clear();
    g.frame_char_ptrs.clear(); for (auto &c : g.frame_chars) g.frame_char_ptrs.push_back(c.c_str());
    g.frame_file_ptrs.clear(); for (auto &f : g.frame_files) g.frame_file_ptrs.push_back(f.c_str());
    LunarUiFrame &f = g.frame;
    f.w = w; f.h = h;
    f.scale = (float)window_dpi(g.hwnd) / 96.0f;
    f.focused = is_ours(GetForegroundWindow());
    f.resized = g.resized; f.minimized = minimized; f.close_requested = g.close;
    f.inside = g.inside && !(g.mx == -1 && g.my == -1);   /* a dialog window may lie left of or above */
    f.mx = (float)g.mx; f.my = (float)g.my;
    f.nevents = (int32_t)g.frame_events.size(); f.events = g.frame_events.data();
    f.nchars = (int32_t)g.frame_char_ptrs.size(); f.chars = g.frame_char_ptrs.data();
    f.nfiles = (int32_t)g.frame_file_ptrs.size(); f.files = g.frame_file_ptrs.data();

    g.keys.clear();
    g.wheel_x = g.wheel_y = 0; g.resized = false; g.close = false;
    for (int i = 0; i < 3; i++) g.pressed[i] = g.released[i] = g.dbl[i] = 0;
    lua_pushlightuserdata(L, &g.frame);
    return 1;
}

/* The dialog window's swap chain follows its client size. */
void popup_fit(Popup *p) {
    RECT r; GetClientRect(p->hwnd, &r);
    int w = std::max(1, (int)r.right), h = std::max(1, (int)r.bottom);
    if (w == p->sc_w && h == p->sc_h && p->rtv) return;
    if (p->rtv) { p->rtv->Release(); p->rtv = nullptr; }
    g.ctx->OMSetRenderTargets(0, nullptr, nullptr);
    p->swap->ResizeBuffers(0, (UINT)w, (UINT)h, DXGI_FORMAT_UNKNOWN, 0);
    ID3D11Texture2D *back = nullptr;
    if (SUCCEEDED(p->swap->GetBuffer(0, __uuidof(ID3D11Texture2D), (void**)&back)) && back) {
        g.device->CreateRenderTargetView(back, nullptr, &p->rtv);
        D3D11_TEXTURE2D_DESC d; back->GetDesc(&d); p->sc_w = (int)d.Width; p->sc_h = (int)d.Height;
        back->Release();
    }
}

/* Its lists, drawn in main-client coordinates, rendered with the client's origin as the
 * display origin. The atlas was brought up to date by the main window's render. */
void popup_render(Popup *p) {
    if (!p->visible || !p->swap || !p->drawn || IsIconic(p->hwnd)) return;
    popup_fit(p);
    if (!p->rtv) return;
    ImDrawData dd;
    dd.Valid = true;
    for (ImDrawList *dl : p->lists) {
        dl->_PopUnusedDrawCmd();
        if (dl->CmdBuffer.Size == 0) continue;
        dd.CmdLists.push_back(dl);
        dd.TotalVtxCount += dl->VtxBuffer.Size; dd.TotalIdxCount += dl->IdxBuffer.Size;
    }
    if (p->underlay) {
        /* both are in main-client coordinates: the main lists go first, clipped by the
           viewport to what lies under this window */
        ImDrawData *main = ImGui::GetDrawData();
        ImVector<ImDrawList*> own = dd.CmdLists;
        dd.CmdLists.clear();
        /* not the foreground layer: floating UI drawn there must not show under a dialog */
        ImDrawList *front = g.lists.size() > 1 ? g.lists[1] : nullptr;
        if (main) for (ImDrawList *dl : main->CmdLists) {
            if (dl == front) continue;
            dd.CmdLists.push_back(dl);
            dd.TotalVtxCount += dl->VtxBuffer.Size; dd.TotalIdxCount += dl->IdxBuffer.Size;
        }
        for (ImDrawList *dl : own) dd.CmdLists.push_back(dl);
    }
    dd.DisplayPos = ImVec2((float)p->at.x, (float)p->at.y);
    dd.DisplaySize = ImVec2((float)p->sc_w, (float)p->sc_h);
    dd.FramebufferScale = ImVec2(1, 1);
    dd.Textures = nullptr;
    const float black[4] = {0, 0, 0, 1};
    g.ctx->OMSetRenderTargets(1, &p->rtv, nullptr);
    g.ctx->ClearRenderTargetView(p->rtv, black);
    gg.origin = dd.DisplayPos;
    if (dd.CmdLists.Size > 0) ImGui_ImplDX11_RenderDrawData(&dd);
    if (g.shot.pending && g.shot.popup == p->id) write_shot(p->swap, p->hwnd);
    HRESULT hr = p->swap->Present(0, 0);
    if (FAILED(hr)) {
        g.device_reason = g.device->GetDeviceRemovedReason();
        if (FAILED(g.device_reason)) g.renderer_status = "device_lost";
    }
    /* shown once it has a frame to show (IupShow activates it) */
    if (!p->shown) { ShowWindow(p->hwnd, SW_SHOW); p->shown = true; }
}

/* IupPopup: the main window takes no input while a modal dialog window is up. */
void popup_update_modal() {
    if (!g.hwnd) return;
    bool any = false;
    for (Popup *p : popups) if (p->visible && p->modal) any = true;
    bool enabled = IsWindowEnabled(g.hwnd) != 0;
    if (enabled == any) EnableWindow(g.hwnd, any ? FALSE : TRUE);
}

void popup_hide(Popup *p) {
    p->visible = false;
    popup_update_modal();   /* the owner first, so activation returns to it */
    if (p->shown && p->hwnd) {
        /* An overlay closed by the press it is handling: its owner takes the mouse, so the
           button-up arrives there as the one release, not as a lost capture and a stray one. */
        if (p->overlay && GetCapture() == p->hwnd) {
            Popup *o = popup_by_id(p->owner);
            SetCapture(o && o->hwnd ? o->hwnd : g.hwnd);
        }
        ShowWindow(p->hwnd, SW_HIDE);
    }
    p->shown = false;
}

void popup_destroy(Popup *p) {
    popup_hide(p);
    if (p->rtv) p->rtv->Release();
    if (p->swap) p->swap->Release();
    if (p->dib) DeleteObject(p->dib);
    /* its overlay windows go with it (Windows destroys what a window owns) */
    if (!p->overlay) for (Popup *o : popups) if (o->overlay && o->owner == p->id) o->visible = o->shown = false;
    if (p->hwnd) DestroyWindow(p->hwnd);
    for (ImDrawList *dl : p->lists) if (dl) IM_DELETE(dl);
    popups.erase(std::remove(popups.begin(), popups.end(), p), popups.end());
    delete p;
}

/* The client rect in main-client coordinates. */
Rect popup_client(Popup *p) {
    POINT o = {0, 0}; ClientToScreen(p->hwnd, &o);
    POINT m = {0, 0}; ClientToScreen(g.hwnd, &m);
    RECT c; GetClientRect(p->hwnd, &c);
    Rect r; r.x = o.x - m.x; r.y = o.y - m.y; r.w = c.right; r.h = c.bottom;
    return r;
}

Popup *popup_create(lua_State *L, int t) {
    auto flag = [&](const char *k) { lua_getfield(L, t, k); bool v = lua_toboolean(L, -1) != 0; lua_pop(L, 1); return v; };
    std::string title;
    lua_getfield(L, t, "title"); if (lua_isstring(L, -1)) title = lua_tostring(L, -1); lua_pop(L, 1);
    /* iupwin_dialog.c winDialogMapMethod: RESIZE a sizing frame, MENUBOX/MAXBOX/MINBOX their
     * boxes; with a native parent a popup with a caption (or a border), without one an
     * overlapped window (or a popup that never activates); TASKBARBUTTON, TOOLBOX and
     * DIALOGFRAME the extended styles. Lua passes caption = has_titlebar, border = has_border. */
    bool caption = flag("caption"), border = flag("border"), owned = flag("owned");
    DWORD style = WS_CLIPSIBLINGS | WS_CLIPCHILDREN, ex = 0;
    if (flag("resize")) style |= WS_THICKFRAME;
    if (flag("menubox")) style |= WS_SYSMENU;
    if (flag("maxbox")) style |= WS_MAXIMIZEBOX;
    if (flag("minbox")) style |= WS_MINIMIZEBOX;
    if (owned) {
        style |= WS_POPUP;
        if (caption) style |= WS_CAPTION; else if (border) style |= WS_BORDER;
    } else if (caption) {
        style |= WS_OVERLAPPED;
    } else {
        style |= WS_POPUP; if (border) style |= WS_BORDER;
        ex |= WS_EX_NOACTIVATE;
    }
    lua_getfield(L, t, "taskbar");
    if (lua_isstring(L, -1)) {
        if (!_stricmp(lua_tostring(L, -1), "SHOW")) ex |= WS_EX_APPWINDOW;
        else if (!_stricmp(lua_tostring(L, -1), "HIDE")) ex |= WS_EX_TOOLWINDOW;
    }
    lua_pop(L, 1);
    if (flag("toolbox") && owned) ex |= WS_EX_TOOLWINDOW | WS_EX_WINDOWEDGE;
    if (flag("dialogframe") && owned) ex |= WS_EX_DLGMODALFRAME;
    HWND owner = nullptr;
    if (owned) {
        lua_getfield(L, t, "parent"); int pid = (int)lua_tointeger(L, -1); lua_pop(L, 1);
        Popup *pp = pid ? popup_by_id(pid) : nullptr;
        owner = pp ? pp->hwnd : g.hwnd;
    }
    static bool registered = false;
    HINSTANCE hi = GetModuleHandleW(nullptr);
    if (!registered) {
        WNDCLASSEXW wc = {sizeof(wc)};
        wc.style = CS_DBLCLKS | CS_OWNDC; wc.hInstance = hi; wc.lpfnWndProc = popup_wndproc;
        wc.lpszClassName = POPUP_CLASS; wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
        wc.hIcon = LoadIconW(hi, MAKEINTRESOURCEW(1));
        RegisterClassExW(&wc); registered = true;
    }
    HWND h = CreateWindowExW(ex, POPUP_CLASS, wide(title.c_str()).c_str(), style, 0, 0, 100, 100, owner, nullptr, hi, nullptr);
    if (!h) return nullptr;
    /* the caption stays the system's until the app themes it (core.ui.WindowChrome), as on IUP */
    /* what Windows made of it (an overlapped window gains its caption), for the frame maths */
    style = (DWORD)GetWindowLongW(h, GWL_STYLE) & ~WS_VISIBLE; ex = (DWORD)GetWindowLongW(h, GWL_EXSTYLE);
    if (flag("dropfiles")) DragAcceptFiles(h, TRUE);
    Popup candidate;
    candidate.hwnd = h;
    if (!popup_swap_create(&candidate)) { DestroyWindow(h); return nullptr; }
    Popup *p = new Popup;
    p->id = next_popup++; p->hwnd = h; p->style = style; p->ex = ex; p->swap = candidate.swap; p->title = title;
    popups.push_back(p);
    return p;
}

/* -- Overlay windows -----------------------------------------------------------------
 * A menu, a dropdown list or a tooltip that does not fit its owner's surface, or that lies
 * over a native video child, is drawn in a window of its own: WS_POPUP, layered, owned by
 * the window it belongs to (so above it and its child windows, and minimised with it), and
 * never activated. Lua draws it as it draws on any surface, in main-client coordinates;
 * the lists are rendered to one shared target with a transparent background, read back
 * and handed to the window with UpdateLayeredWindow, so the shadow and the rounded
 * corners it draws blend with what is behind as they do inside the owner. No swap chain
 * is made per window: opening one costs a window and a bitmap of its size. */
const wchar_t *OVERLAY_CLASS = L"LunarImGuiOverlay";

void popup_lists_begin(Popup *p) {
    for (ImDrawList *&dl : p->lists) {
        if (!dl) dl = IM_NEW(ImDrawList)(ImGui::GetDrawListSharedData());
        dl->_ResetForNewFrame();
        dl->PushTexture(ImGui::GetIO().Fonts->TexRef);
        dl->PushClipRect(ImVec2(-32768, -32768), ImVec2(32768, 32768), false);
    }
    p->drawn = false;
}

Popup *overlay_create(int owner, bool passthrough, int under) {
    Popup *op = owner ? popup_by_id(owner) : nullptr;
    if (owner && (!op || op->overlay || !op->hwnd)) return nullptr;
    static bool registered = false;
    HINSTANCE hi = GetModuleHandleW(nullptr);
    if (!registered) {
        WNDCLASSEXW wc = {sizeof(wc)};
        wc.style = CS_DBLCLKS; wc.hInstance = hi; wc.lpfnWndProc = overlay_wndproc;
        wc.lpszClassName = OVERLAY_CLASS; wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
        RegisterClassExW(&wc); registered = true;
    }
    /* a tooltip takes no mouse at all, as the Win32 tooltip control does not */
    DWORD ex = WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | (passthrough ? WS_EX_TRANSPARENT : 0);
    HWND h = CreateWindowExW(ex, OVERLAY_CLASS, L"", WS_POPUP, 0, 0, 1, 1, op ? op->hwnd : g.hwnd, nullptr, hi, nullptr);
    if (!h) return nullptr;
    Popup *p = new Popup;
    p->id = next_popup++; p->hwnd = h; p->style = WS_POPUP; p->ex = ex;
    p->overlay = true; p->passthrough = passthrough; p->owner = owner; p->under = under;
    /* made while a frame is being drawn: it is drawn in this one */
    if (g.frame_open) popup_lists_begin(p);
    popups.push_back(p);
    return p;
}

bool overlay_target(int w, int h) {
    if (g.ov_rtv && g.ov_copy && g.ov_w >= w && g.ov_h >= h) return true;
    int tw = std::max(g.ov_w, (w + 63) & ~63), th = std::max(g.ov_h, (h + 63) & ~63);
    release_overlay_target();
    D3D11_TEXTURE2D_DESC d = {};
    d.Width = (UINT)tw; d.Height = (UINT)th; d.MipLevels = 1; d.ArraySize = 1; d.SampleDesc.Count = 1;
    d.Usage = D3D11_USAGE_DEFAULT; d.BindFlags = D3D11_BIND_RENDER_TARGET;
    d.Format = DXGI_FORMAT_B8G8R8A8_UNORM; g.ov_bgra = true;   /* the order GDI wants */
    if (FAILED(g.device->CreateTexture2D(&d, nullptr, &g.ov_tex)) || !g.ov_tex) {
        d.Format = DXGI_FORMAT_R8G8B8A8_UNORM; g.ov_bgra = false; g.ov_tex = nullptr;
        if (FAILED(g.device->CreateTexture2D(&d, nullptr, &g.ov_tex)) || !g.ov_tex) { g.ov_tex = nullptr; return false; }
    }
    if (FAILED(g.device->CreateRenderTargetView(g.ov_tex, nullptr, &g.ov_rtv)) || !g.ov_rtv) { release_overlay_target(); return false; }
    d.Usage = D3D11_USAGE_STAGING; d.BindFlags = 0; d.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    if (FAILED(g.device->CreateTexture2D(&d, nullptr, &g.ov_copy)) || !g.ov_copy) { release_overlay_target(); return false; }
    g.ov_w = tw; g.ov_h = th;
    return true;
}

bool overlay_dib(Popup *p, int w, int h) {
    if (p->dib && p->dib_w >= w && p->dib_h >= h) return true;
    if (p->dib) { DeleteObject(p->dib); p->dib = nullptr; p->bits = nullptr; }
    int dw = (w + 31) & ~31, dh = (h + 31) & ~31;
    BITMAPINFO bi = {}; bi.bmiHeader.biSize = sizeof(bi.bmiHeader);
    bi.bmiHeader.biWidth = dw; bi.bmiHeader.biHeight = -dh; bi.bmiHeader.biPlanes = 1;
    bi.bmiHeader.biBitCount = 32; bi.bmiHeader.biCompression = BI_RGB;
    void *bits = nullptr;
    p->dib = CreateDIBSection(nullptr, &bi, DIB_RGB_COLORS, &bits, nullptr, 0);
    if (!p->dib) return false;
    p->bits = (unsigned char*)bits; p->dib_w = dw; p->dib_h = dh; p->bits_w = p->bits_h = 0;
    return true;
}

/* The CPU's time in l_frame_end per frame (us), for window("frame_spans_take"): the main
   window's lists, the overlay and popup windows, the overlay windows' staging readback
   alone (the Map that waits for the GPU), Present, and all of it. Up to N frames, kept
   until taken. Kept only with LUNAR_GPU_TIMING=1 (made on the first frame end): otherwise
   no arrays and no clock reads in the frame path. */
struct FrameSpans {
    static const int N = 4096;
    float main[N], windows[N], readback[N], present[N], total[N];
    int n = 0; double readback_us = 0;
};
std::unique_ptr<FrameSpans> frame_spans;
FrameSpans *spans() {
    static int on = -1;
    if (on < 0) {
        char v[8] = ""; GetEnvironmentVariableA("LUNAR_GPU_TIMING", v, sizeof(v));
        on = v[0] == '1';
        if (on) frame_spans.reset(new FrameSpans());
    }
    return frame_spans.get();
}

/* Its lists (drawn after the main window's, so the atlas is up to date) to its window. */
void overlay_render(Popup *p) {
    if (!p->overlay || !p->visible || !p->hwnd || !p->drawn) return;
    int w = p->at.w, h = p->at.h;
    if (w <= 0 || h <= 0 || !overlay_target(w, h) || !overlay_dib(p, w, h)) return;
    ImDrawData dd;
    dd.Valid = true;
    for (ImDrawList *dl : p->lists) {
        if (!dl) continue;
        dl->_PopUnusedDrawCmd();
        if (dl->CmdBuffer.Size == 0) continue;
        dd.CmdLists.push_back(dl);
        dd.TotalVtxCount += dl->VtxBuffer.Size; dd.TotalIdxCount += dl->IdxBuffer.Size;
    }
    dd.DisplayPos = ImVec2((float)p->at.x, (float)p->at.y);
    dd.DisplaySize = ImVec2((float)w, (float)h);
    dd.FramebufferScale = ImVec2(1, 1);
    dd.Textures = nullptr;
    /* ImGui blends colour by source alpha and adds alpha: over transparent black the
       result is premultiplied, which is what a layered window takes */
    const float clear[4] = {0, 0, 0, 0};
    g.ctx->OMSetRenderTargets(1, &g.ov_rtv, nullptr);
    g.ctx->ClearRenderTargetView(g.ov_rtv, clear);
    gg.origin = dd.DisplayPos;
    if (dd.CmdLists.Size > 0) ImGui_ImplDX11_RenderDrawData(&dd);
    D3D11_BOX box = {0, 0, 0, (UINT)w, (UINT)h, 1};
    g.ctx->CopySubresourceRegion(g.ov_copy, 0, 0, 0, 0, g.ov_tex, 0, &box);
    D3D11_MAPPED_SUBRESOURCE map;
    FrameSpans *fs = spans();
    std::chrono::steady_clock::time_point map_t0;
    if (fs) map_t0 = std::chrono::steady_clock::now();
    HRESULT map_hr = g.ctx->Map(g.ov_copy, 0, D3D11_MAP_READ, 0, &map);
    if (fs) fs->readback_us += std::chrono::duration<double, std::micro>(std::chrono::steady_clock::now() - map_t0).count();
    if (FAILED(map_hr)) {
        g.device_reason = g.device->GetDeviceRemovedReason();
        if (FAILED(g.device_reason)) g.renderer_status = "device_lost";
        return;
    }
    for (int row = 0; row < h; row++) {
        const unsigned char *src = (const unsigned char*)map.pData + (size_t)row * map.RowPitch;
        unsigned char *dst = p->bits + (size_t)row * p->dib_w * 4;
        if (g.ov_bgra) memcpy(dst, src, (size_t)w * 4);
        else for (int i = 0; i < w * 4; i += 4) { dst[i] = src[i + 2]; dst[i + 1] = src[i + 1]; dst[i + 2] = src[i]; dst[i + 3] = src[i + 3]; }
    }
    g.ctx->Unmap(g.ov_copy, 0);
    p->bits_w = w; p->bits_h = h;
    POINT o = {0, 0}; ClientToScreen(g.hwnd, &o);
    POINT dst = {o.x + p->at.x, o.y + p->at.y}, src = {0, 0}; SIZE size = {w, h};
    BLENDFUNCTION bf = {AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
    HDC mem = CreateCompatibleDC(nullptr);
    HGDIOBJ old = SelectObject(mem, p->dib);
    UpdateLayeredWindow(p->hwnd, nullptr, &dst, &size, mem, &src, 0, &bf, ULW_ALPHA);
    SelectObject(mem, old); DeleteDC(mem);
    /* shown once it has pixels, above the overlay windows opened before it (a submenu
       over its menu), and without taking activation from its owner */
    if (!p->shown) {
        /* `under`: directly below that window (hWndInsertAfter), so a scrim over native
           video never covers the modal dialog it dims the page for */
        Popup *u = p->under ? popup_by_id(p->under) : nullptr;
        HWND after = (u && u->hwnd) ? u->hwnd : HWND_TOP;
        SetWindowPos(p->hwnd, after, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW | SWP_NOOWNERZORDER);
        p->shown = true;
    }
}

int l_frame_end(lua_State *) {
    if (!g.frame_open) return 0;
    g.frame_open = false;
    FrameSpans *fs = spans();   /* null unless LUNAR_GPU_TIMING=1 */
    std::chrono::steady_clock::time_point span_t0, span_t1, span_t2, span_t3;
    auto span_now = [fs](std::chrono::steady_clock::time_point &t) { if (fs) t = std::chrono::steady_clock::now(); };
    auto span_us = [](std::chrono::steady_clock::time_point a, std::chrono::steady_clock::time_point b) {
        return (float)std::chrono::duration<double, std::micro>(b - a).count();
    };
    span_now(span_t0);
    if (fs) fs->readback_us = 0;
    video_frame_end();
    ImGui::Render();
    if (!fit_target()) {
        renderer_ready();
        // The current draw lists can refer to SRVs from the old device. Submit
        // nothing until a fresh frame has rebuilt those references.
        PostMessageW(g.hwnd, WM_NULL, 0, 0);
        sg.reusable = false;
        gg.used = false; gg.fl.clear(); gg.npts = 0; gg.fl_strong = false; gg.fl_ok = false;
        gg.pending_dl = nullptr; gg.pending_pt = -1;
        release_retired_textures();
        return 0;
    }
    const float black[4] = {0, 0, 0, 1};
    g.ctx->OMSetRenderTargets(1, &g.rtv, nullptr);
    g.ctx->ClearRenderTargetView(g.rtv, black);
    ImDrawData *all = ImGui::GetDrawData();
    g.last_vtx = all->TotalVtxCount; g.last_idx = all->TotalIdxCount;
    ID3D11Texture2D *back = nullptr;
    /* GPU glass: its textures follow the target (made only when it outgrows them), and
       only frames with floating or live glass need them (chrome samples the floor) */
    bool glass = gg.used && gg.ready && !g.warp && !(gg.fl.empty() && gg.npts == 0) && glass_levels(g.sc_w, g.sc_h);
    bool copy = g.frame_want && g.frame_tex && g.frame_w == g.sc_w && g.frame_h == g.sc_h;
    gg.origin = ImVec2(0, 0);
    /* a texture ImGui made, updated or dropped (the font atlas) can change what is under the glass */
    if (all->Textures) for (ImTextureData *t : *all->Textures) if (t->Status != ImTextureStatus_OK) g.texture_revision++;
    glass_timing_begin();   /* LUNAR_GPU_TIMING only: every frame, so glass on and off compare */
    /* the background scene (core.ui.Background), when Lua re-emitted it: before the lists that
       draw it and before the glass plan, whose hashes it invalidates */
    if (sg.emitted) {
        scene_render(all->Textures);
        g.ctx->OMSetRenderTargets(1, &g.rtv, nullptr);
    }
    if (glass) glass_plan(g.lists.empty() ? nullptr : g.lists[0]);
    bool floating_ok = false;
    gg.rendering_main = true;
    if ((copy || (glass && !gg.fl.empty() && !gg.skip))
        && SUCCEEDED(g.swap->GetBuffer(0, __uuidof(ID3D11Texture2D), (void**)&back)) && back) {
        /* the background layer, the copy, then the foreground (the floating glass) */
        ImDrawData lower = *all, upper = *all;
        lower.CmdLists.clear(); upper.CmdLists.clear();
        lower.TotalVtxCount = lower.TotalIdxCount = upper.TotalVtxCount = upper.TotalIdxCount = 0;
        upper.Textures = nullptr;
        /* frame_begin kept the layers' lists (asking ImGui after Render() has no window) */
        ImDrawList *bg = g.lists.empty() ? nullptr : g.lists[0];
        for (ImDrawList *dl : all->CmdLists) {
            ImDrawData &to = dl == bg ? lower : upper;
            to.CmdLists.push_back(dl); to.TotalVtxCount += dl->VtxBuffer.Size; to.TotalIdxCount += dl->IdxBuffer.Size;
        }
        ImGui_ImplDX11_RenderDrawData(&lower);
        g.ctx->OMSetRenderTargets(0, nullptr, nullptr);
        if (copy) g.ctx->CopyResource(g.frame_tex, back);
        if (glass) floating_ok = glass_floating_copy(back);
        g.ctx->OMSetRenderTargets(1, &g.rtv, nullptr);
        if (upper.CmdLists.Size > 0) ImGui_ImplDX11_RenderDrawData(&upper);
    } else {
        ImGui_ImplDX11_RenderDrawData(all);
    }
    gg.rendering_main = false;
    if (back) back->Release();
    g.frame_want = false;
    /* overlay windows before the shots (a capture of a window includes them) and before
       the presents (one that just left a surface is up before that surface drops it) */
    span_now(span_t1);
    std::vector<Popup*> overlays;
    for (Popup *p : popups) if (p->overlay && p->visible) overlays.push_back(p);
    std::sort(overlays.begin(), overlays.end(), [](Popup *a, Popup *b) { return a->order < b->order; });
    for (Popup *p : overlays) overlay_render(p);
    if (g.shot.pending && g.shot.popup == 0) write_shot();
    for (Popup *p : popups) popup_render(p);
    span_now(span_t2);
    glass_frame_done(glass, floating_ok);   /* what a later frame may reuse */
    /* a scene-only frame may present these lists again: nothing in them holds a copy of
       this frame, and no other window shows it */
    sg.reusable = !sg.emitted && g.retired_textures.empty() && !copy && gg.fl.empty() && overlays.empty() && !g.shot.pending;
    for (Popup *p : popups) if (p->visible) sg.reusable = false;
    sg.replay_revision = g.texture_revision;
    sg.points = glass ? gg.npts : 0;   /* in-window copies (the transport) a scene-only frame redoes */
    glass_probe_frame();    /* LUNAR_GPU_TIMING probe only: inside its own span, out of the others */
    glass_timing_end();
    gg.used = false; gg.fl.clear(); gg.npts = 0; gg.fl_strong = false; gg.fl_ok = false;
    gg.pending_dl = nullptr; gg.pending_pt = -1;
    /* LUNAR_VSYNC=0 presents at once (frame timing in scripts/imgui_perf.lua) */
    static int vsync = -1;
    if (vsync < 0) { char v[8] = ""; GetEnvironmentVariableA("LUNAR_VSYNC", v, sizeof(v)); vsync = v[0] == '0' ? 0 : 1; }
    span_now(span_t3);
    HRESULT hr = g.swap->Present((UINT)vsync, 0);
    if (fs) {
        auto span_t4 = std::chrono::steady_clock::now();
        FrameSpans &f = *fs;
        if (f.n < FrameSpans::N) {
            f.main[f.n] = span_us(span_t0, span_t1); f.windows[f.n] = span_us(span_t1, span_t2);
            f.readback[f.n] = (float)f.readback_us; f.present[f.n] = span_us(span_t3, span_t4);
            f.total[f.n] = span_us(span_t0, span_t4); f.n++;
        }
    }
    if (FAILED(hr)) {
        g.device_reason = g.device->GetDeviceRemovedReason();
        if (FAILED(g.device_reason)) {
            g.renderer_status = "device_lost";
            char error[32]; sprintf_s(error, "0x%08lX", (unsigned long)g.device_reason);
            g.renderer_error = error;
            restore_renderer(true);
            PostMessageW(g.hwnd, WM_NULL, 0, 0);
        }
    }
    release_retired_textures();
    return 0;
}

int l_rect(lua_State *L) {
    draw()->AddRect(ImVec2((float)luaL_checknumber(L, 1), (float)luaL_checknumber(L, 2)),
        ImVec2((float)luaL_checknumber(L, 3), (float)luaL_checknumber(L, 4)), color(luaL_checknumber(L, 5)),
        (float)luaL_optnumber(L, 6, 0), (float)luaL_optnumber(L, 7, 1), (ImDrawFlags)luaL_optinteger(L, 8, 0));
    return 0;
}
int l_rect_filled(lua_State *L) {
    draw()->AddRectFilled(ImVec2((float)luaL_checknumber(L, 1), (float)luaL_checknumber(L, 2)),
        ImVec2((float)luaL_checknumber(L, 3), (float)luaL_checknumber(L, 4)), color(luaL_checknumber(L, 5)),
        (float)luaL_optnumber(L, 6, 0), (ImDrawFlags)luaL_optinteger(L, 7, 0));
    return 0;
}
int l_rect_gradient(lua_State *L) {
    draw()->AddRectFilledMultiColor(ImVec2((float)luaL_checknumber(L, 1), (float)luaL_checknumber(L, 2)),
        ImVec2((float)luaL_checknumber(L, 3), (float)luaL_checknumber(L, 4)),
        color(luaL_checknumber(L, 5)), color(luaL_checknumber(L, 6)), color(luaL_checknumber(L, 7)), color(luaL_checknumber(L, 8)));
    return 0;
}
int l_line(lua_State *L) {
    draw()->AddLine(ImVec2((float)luaL_checknumber(L, 1), (float)luaL_checknumber(L, 2)),
        ImVec2((float)luaL_checknumber(L, 3), (float)luaL_checknumber(L, 4)), color(luaL_checknumber(L, 5)),
        (float)luaL_optnumber(L, 6, 1));
    return 0;
}
int l_circle(lua_State *L) {
    ImVec2 c((float)luaL_checknumber(L, 1), (float)luaL_checknumber(L, 2));
    float r = (float)luaL_checknumber(L, 3); ImU32 col = color(luaL_checknumber(L, 4));
    float thick = (float)luaL_optnumber(L, 5, 1); int seg = (int)luaL_optinteger(L, 6, 0);
    if (thick <= 0) draw()->AddCircleFilled(c, r, col, seg); else draw()->AddCircle(c, r, col, seg, thick);
    return 0;
}
int l_poly(lua_State *L) {
    luaL_checktype(L, 1, LUA_TTABLE);
    std::vector<ImVec2> p;
    size_t n = lua_objlen(L, 1);
    for (size_t i = 1; i + 1 <= n; i += 2) {
        lua_rawgeti(L, 1, (int)i); float x = (float)lua_tonumber(L, -1); lua_pop(L, 1);
        lua_rawgeti(L, 1, (int)i + 1); float y = (float)lua_tonumber(L, -1); lua_pop(L, 1);
        p.push_back(ImVec2(x, y));
    }
    if (p.size() < 2) return 0;
    ImU32 c = color(luaL_checknumber(L, 2));
    if (lua_toboolean(L, 3)) draw()->AddConvexPolyFilled(p.data(), (int)p.size(), c);
    else draw()->AddPolyline(p.data(), (int)p.size(), c, (float)luaL_optnumber(L, 4, 1), ImDrawFlags_Closed);
    return 0;
}

int l_text(lua_State *L) {
    Face &f = face_of((int)luaL_checkinteger(L, 1));
    float px = (float)luaL_checknumber(L, 2);
    size_t len; const char *s = luaL_checklstring(L, 6, &len);
    ImVec4 clip((float)luaL_optnumber(L, 8, -FLT_MAX), (float)luaL_optnumber(L, 9, -FLT_MAX),
        (float)luaL_optnumber(L, 10, FLT_MAX), (float)luaL_optnumber(L, 11, FLT_MAX));
    float x = (float)luaL_checknumber(L, 3), y = (float)luaL_checknumber(L, 4) + baseline_shift(f, px);
    draw()->AddText(f.font, imgui_size(f, px), ImVec2(std::round(x), std::round(y)), color(luaL_checknumber(L, 5)),
        s, s + len, (float)luaL_optnumber(L, 7, 0), &clip);
    return 0;
}

int l_text_size(lua_State *L) {
    Face &f = face_of((int)luaL_checkinteger(L, 1));
    float px = (float)luaL_checknumber(L, 2);
    size_t len; const char *s = luaL_checklstring(L, 3, &len);
    ImVec2 v = f.font->CalcTextSizeA(imgui_size(f, px), FLT_MAX, (float)luaL_optnumber(L, 4, 0), s, s + len);
    /* lines are tmHeight apart, as GDI lays them out */
    int lines = 1; for (size_t i = 0; i < len; i++) if (s[i] == '\n') lines++;
    float line = f.metrics ? std::round(px * f.win_asc / f.upm) + std::round(px * f.win_desc / f.upm) : v.y / lines;
    lua_pushnumber(L, v.x);
    lua_pushnumber(L, line * (v.y / std::max(1.0f, imgui_size(f, px))));
    return 2;
}

int l_font_metrics(lua_State *L) {
    Face &f = face_of((int)luaL_checkinteger(L, 1));
    float px = (float)luaL_checknumber(L, 2);
    if (!f.metrics) { lua_pushnumber(L, px); lua_pushnumber(L, px * 0.25); lua_pushnumber(L, std::ceil(px * 1.25)); lua_pushnumber(L, px / 2); return 4; }
    float asc = std::round(px * f.win_asc / f.upm), desc = std::round(px * f.win_desc / f.upm);
    lua_pushnumber(L, asc); lua_pushnumber(L, desc); lua_pushnumber(L, asc + desc);
    lua_pushnumber(L, std::round(px * f.avg / f.upm));
    return 4;
}

int l_font_load(lua_State *L) {
    int id = load_face(luaL_checkstring(L, 1));
    if (id < 0) { lua_pushnil(L); return 1; }
    lua_pushinteger(L, id);
    return 1;
}


/* The names a font file calls itself (OpenType `name` table): family (1), subfamily (2),
 * full name (4), typographic family (16) and subfamily (17). Lua maps a font a process
 * registers (ctx:registerFont) to the face names IUP font strings use. */
int l_font_names(lua_State *L) {
    std::vector<unsigned char> d;
    if (!read_file(wide(luaL_checkstring(L, 1)), d) || d.size() < 12) { lua_pushnil(L); return 1; }
    size_t base = 0;
    if (be32(&d[0]) == 0x74746366 && d.size() >= 16) base = be32(&d[12]);
    if (base + 12 > d.size()) { lua_pushnil(L); return 1; }
    uint16_t n = be16(&d[base + 4]);
    const unsigned char *name = nullptr; size_t name_len = 0;
    for (uint16_t i = 0; i < n; i++) {
        size_t rec = base + 12 + (size_t)i * 16;
        if (rec + 16 > d.size()) break;
        if (be32(&d[rec]) == 0x6E616D65) {
            uint32_t off = be32(&d[rec + 8]), len = be32(&d[rec + 12]);
            if ((size_t)off + len <= d.size()) { name = &d[off]; name_len = len; }
        }
    }
    if (!name || name_len < 6) { lua_pushnil(L); return 1; }
    uint16_t count = be16(name + 2), storage = be16(name + 4);
    lua_newtable(L);
    for (uint16_t i = 0; i < count; i++) {
        size_t r = 6 + (size_t)i * 12;
        if (r + 12 > name_len) break;
        uint16_t platform = be16(name + r), id = be16(name + r + 6), len = be16(name + r + 8), off = be16(name + r + 10);
        if (!(id == 1 || id == 2 || id == 4 || id == 16 || id == 17)) continue;
        size_t at = (size_t)storage + off;
        if (at + len > name_len) continue;
        std::string value;
        if (platform == 3 || platform == 0) {
            std::wstring w;
            for (size_t k = 0; k + 1 < len; k += 2) w += (wchar_t)((name[at + k] << 8) | name[at + k + 1]);
            value = utf8(w.c_str());
        } else if (platform == 1) {
            value.assign((const char*)name + at, len);
        } else continue;
        lua_rawgeti(L, -1, id);
        bool have = !lua_isnil(L, -1);
        lua_pop(L, 1);
        if (!have || platform == 3) { lua_pushstring(L, value.c_str()); lua_rawseti(L, -2, id); }
    }
    return 1;
}

int l_font_find(lua_State *L) {
    std::string p = find_font(luaL_checkstring(L, 1), lua_toboolean(L, 2) != 0, lua_toboolean(L, 3) != 0);
    if (p.empty()) lua_pushnil(L); else lua_pushstring(L, p.c_str());
    return 1;
}

int l_texture(lua_State *L) {
    size_t n; const unsigned char *p = (const unsigned char*)luaL_checklstring(L, 1, &n);
    int w = (int)luaL_checkinteger(L, 2), h = (int)luaL_checkinteger(L, 3);
    if (w <= 0 || h <= 0 || n < (size_t)w * h * 4) { lua_pushnil(L); return 1; }
    D3D11_TEXTURE2D_DESC d = {};
    d.Width = (UINT)w; d.Height = (UINT)h; d.MipLevels = 1; d.ArraySize = 1;
    d.Format = DXGI_FORMAT_R8G8B8A8_UNORM; d.SampleDesc.Count = 1;
    d.Usage = D3D11_USAGE_DEFAULT; d.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    D3D11_SUBRESOURCE_DATA init = {}; init.pSysMem = p; init.SysMemPitch = (UINT)w * 4;
    ID3D11Texture2D *texture = nullptr;
    ID3D11ShaderResourceView *tex = nullptr;
    if (!g.device || FAILED(g.device->CreateTexture2D(&d, &init, &texture)) || !texture) { lua_pushnil(L); return 1; }
    HRESULT hr = g.device->CreateShaderResourceView(texture, nullptr, &tex);
    texture->Release();
    if (FAILED(hr) || !tex) { lua_pushnil(L); return 1; }
    int id = g.next_texture++;
    State::Texture stored; stored.srv = tex; stored.w = w; stored.h = h;
    stored.pixels = lunar_backup::pack((const unsigned char*)p,(size_t)w*h*4,stored.packed);
    g.textures[id] = std::move(stored);
    lua_pushinteger(L, id);
    return 1;
}

int l_texture_free(lua_State *L) {
    free_texture((int)luaL_checkinteger(L, 1));
    return 0;
}
int l_texture_retain(lua_State *L) {
    lua_pushboolean(L,retain_texture((int)luaL_checkinteger(L,1)));return 1;
}

int l_image(lua_State *L) {
    auto it = g.textures.find((int)luaL_checkinteger(L, 1));
    if (it == g.textures.end()) return 0;
    if (!it->second.srv) return 0;
    draw()->AddImage(ImTextureRef((ImTextureID)(intptr_t)it->second.srv),
        ImVec2((float)luaL_checknumber(L, 2), (float)luaL_checknumber(L, 3)),
        ImVec2((float)luaL_checknumber(L, 4), (float)luaL_checknumber(L, 5)),
        ImVec2((float)luaL_optnumber(L, 6, 0), (float)luaL_optnumber(L, 7, 0)),
        ImVec2((float)luaL_optnumber(L, 8, 1), (float)luaL_optnumber(L, 9, 1)),
        color(luaL_optnumber(L, 10, 0xFFFFFFFF)));
    return 0;
}

int l_clip_push(lua_State *L) {
    draw()->PushClipRect(ImVec2((float)luaL_checknumber(L, 1), (float)luaL_checknumber(L, 2)),
        ImVec2((float)luaL_checknumber(L, 3), (float)luaL_checknumber(L, 4)), true);
    return 0;
}
int l_clip_pop(lua_State *) { if (draw()->_ClipRectStack.Size > 1) draw()->PopClipRect(); return 0; }
int l_layer(lua_State *L) { int n = (int)luaL_optinteger(L, 1, 0); g.layer = (n == 1 && g.lists.size() > 1) ? 1 : 0; return 0; }

int l_cursor(lua_State *L) {
    const char *n = luaL_checkstring(L, 1);
    LPCSTR id = IDC_ARROW;
    if (!_stricmp(n, "HAND")) id = IDC_HAND;
    else if (!_stricmp(n, "IBEAM")) id = IDC_IBEAM;
    else if (!_stricmp(n, "WAIT")) id = IDC_WAIT;
    else if (!_stricmp(n, "SIZEWE")) id = IDC_SIZEWE;
    else if (!_stricmp(n, "SIZENS")) id = IDC_SIZENS;
    else if (!_stricmp(n, "SIZEALL")) id = IDC_SIZEALL;
    else if (!_stricmp(n, "SIZENWSE")) id = IDC_SIZENWSE;
    else if (!_stricmp(n, "SIZENESW")) id = IDC_SIZENESW;
    else if (!_stricmp(n, "NO")) id = IDC_NO;
    else if (!_stricmp(n, "CROSS")) id = IDC_CROSS;
    else if (!_stricmp(n, "UPARROW")) id = IDC_UPARROW;
    HCURSOR c = !_stricmp(n, "NONE") ? nullptr : LoadCursorA(nullptr, id);
    if (c != g.cursor) {
        g.cursor = c;
        POINT p; GetCursorPos(&p);
        if (g.hwnd && is_ours(WindowFromPoint(p)) && g.inside) SetCursor(c);
    }
    return 0;
}

int l_clipboard_get(lua_State *L) {
    std::string s;
    if (OpenClipboard(g.hwnd)) {
        HANDLE h = GetClipboardData(CF_UNICODETEXT);
        if (h) { const wchar_t *p = (const wchar_t*)GlobalLock(h); if (p) s = utf8(p); GlobalUnlock(h); }
        CloseClipboard();
    }
    /* CRLF -> LF, as IUP hands text to Lua */
    std::string out; out.reserve(s.size());
    for (size_t i = 0; i < s.size(); i++) if (!(s[i] == '\r' && i + 1 < s.size() && s[i + 1] == '\n')) out += s[i];
    lua_pushlstring(L, out.data(), out.size());
    return 1;
}

int l_clipboard_set(lua_State *L) {
    std::string in = luaL_checkstring(L, 1), crlf;
    for (char c : in) { if (c == '\n') crlf += '\r'; crlf += c; }
    std::wstring s = wide(crlf.c_str());
    if (!OpenClipboard(g.hwnd)) return 0;
    EmptyClipboard();
    HGLOBAL h = GlobalAlloc(GMEM_MOVEABLE, (s.size() + 1) * sizeof(wchar_t));
    if (h) { memcpy(GlobalLock(h), s.c_str(), (s.size() + 1) * sizeof(wchar_t)); GlobalUnlock(h); SetClipboardData(CF_UNICODETEXT, h); }
    CloseClipboard();
    return 0;
}

int l_cursor_pos(lua_State *L) {
    POINT p; GetCursorPos(&p);
    lua_pushinteger(L, p.x); lua_pushinteger(L, p.y);
    return 2;
}

int l_screenshot(lua_State *L) {
    g.shot.pending = true;
    g.shot.path = luaL_checkstring(L, 1);
    g.shot.x = (int)luaL_optinteger(L, 2, 0); g.shot.y = (int)luaL_optinteger(L, 3, 0);
    g.shot.w = (int)luaL_optinteger(L, 4, 0); g.shot.h = (int)luaL_optinteger(L, 5, 0);
    g.shot.popup = (int)luaL_optinteger(L, 6, 0);
    g.shot.extend = lua_toboolean(L, 7) != 0;
    lua_pushboolean(L, 1);
    return 1;
}

int l_window(lua_State *L) {
    const char *op = luaL_checkstring(L, 1);
    HWND h = g.hwnd;
    auto is = [&](const char *name) { return _stricmp(op, name) == 0; };
    if (is("is_active")) { lua_pushboolean(L, GetForegroundWindow() == h); return 1; }
    if (is("limits")) {
        luaL_checktype(L, 2, LUA_TTABLE);
        int id = (int)luaL_optinteger(L, 3, 0);
        Popup *p = id ? popup_by_id(id) : nullptr;
        if (id && !p) return 0;
        auto n = [&](const char *key, int fallback) {
            lua_getfield(L, 2, key); int v = (int)luaL_optinteger(L, -1, fallback); lua_pop(L, 1); return std::max(0, v);
        };
        int minw = n("min_w", 0), minh = n("min_h", 0);
        int maxw = std::max(minw, n("max_w", 65535)), maxh = std::max(minh, n("max_h", 65535));
        if (p) { p->min_w = minw; p->min_h = minh; p->max_w = maxw; p->max_h = maxh; h = p->hwnd; }
        else { g.min_w = minw; g.min_h = minh; g.max_w = maxw; g.max_h = maxh; }
        if (h && !IsZoomed(h) && !IsIconic(h) && (p || !g.fullscreen)) {
            RECT r; GetWindowRect(h, &r);
            int w = std::max(minw, std::min(maxw, (int)(r.right-r.left)));
            int ht = std::max(minh, std::min(maxh, (int)(r.bottom-r.top)));
            if (w != r.right-r.left || ht != r.bottom-r.top)
                SetWindowPos(h, nullptr, 0, 0, w, ht, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
        }
        return 0;
    }
    if (is("screen") || is("full")) {
        RECT work, full; monitor_rects(work, full);
        RECT &r = is("screen") ? work : full;
        lua_pushinteger(L, r.right - r.left); lua_pushinteger(L, r.bottom - r.top);
        return 2;
    }
    if (is("dpi")) { lua_pushnumber(L, (double)window_dpi(h) / 96.0); return 1; }
    if (!h) return 0;
    if (is("title")) {
        if (lua_isstring(L, 2)) SetWindowTextW(h, wide(lua_tostring(L, 2)).c_str());
        wchar_t buf[1024]; GetWindowTextW(h, buf, 1024); lua_pushstring(L, utf8(buf).c_str()); return 1;
    }
    if (is("tray")) {
        bool on = lua_toboolean(L, 2) != 0;
        if (on && !g.tray) tray_apply(true);
        else if (!on && g.tray) { tray_apply(false); g.tray = false; }
        return 0;
    }
    if (is("traytip")) {
        g.tray_tip = luaL_optstring(L, 2, "");
        if (g.tray) tray_apply(true);
        return 0;
    }
    if (is("tray_image")) { g.tray_icon = luaL_optstring(L, 2, ""); return 0; }
    if (is("tray_balloon_title")) { g.tray_title = luaL_optstring(L, 2, ""); return 0; }
    if (is("tray_balloon_icon")) return 0;
    if (is("tray_balloon")) {
        g.tray_balloon = (int)luaL_optinteger(L, 2, 0);
        if (g.tray_balloon > 0) tray_balloon();
        return 0;
    }
    if (is("videohost_frame")) { video_frame_reset(); return 0; }
    if (is("videohost_create")) {
        VideoChild child;
        child.hwnd = CreateWindowExW(0, VIDEO_CLASS, L"", WS_CHILD | WS_CLIPSIBLINGS,
            0, 0, 0, 0, h, nullptr, GetModuleHandleW(nullptr), nullptr);
        if (!child.hwnd) { lua_pushinteger(L, 0); return 1; }
        child.brush = CreateSolidBrush(rgb(luaL_optstring(L, 2, "0 0 0")));
        SetWindowLongPtrW(child.hwnd, GWLP_USERDATA, (LONG_PTR)child.brush);
        EnableWindow(child.hwnd, FALSE);
        g.video_children.push_back(child);
        lua_pushnumber(L, (lua_Number)(uintptr_t)child.hwnd); return 1;
    }
    if (is("videohost_destroy")) {
        HWND child = (HWND)(uintptr_t)luaL_checknumber(L, 2);
        for (auto it = g.video_children.begin(); it != g.video_children.end(); ++it) {
            if (it->hwnd == child) {
                DestroyWindow(it->hwnd); if (it->brush) DeleteObject(it->brush);
                g.video_children.erase(it); break;
            }
        }
        return 0;
    }
    if (is("videohost")) {
        HWND child = (HWND)(uintptr_t)luaL_checknumber(L, 2);
        Rect r = rect_field(L, 3, nullptr); bool visible = lua_toboolean(L, 4) != 0;
        for (auto &v : g.video_children) if (v.hwnd == child) {
            v.seen = visible;
            bool moved = r.x != v.at.x || r.y != v.at.y || r.w != v.at.w || r.h != v.at.h;
            if (moved) {
                SetWindowPos(child, HWND_TOP, r.x, r.y, std::max(0, r.w), std::max(0, r.h),
                    SWP_NOACTIVATE | SWP_NOOWNERZORDER);
                v.at = r;
            }
            if (visible != v.shown) { ShowWindow(child, visible ? SW_SHOWNA : SW_HIDE); v.shown = visible; }
            break;
        }
        return 0;
    }
    if (is("popup_open")) {
        if (!g.device || !lua_istable(L, 2)) return 0;
        Popup *p = popup_create(L, 2);
        if (!p) return 0;
        lua_pushinteger(L, p->id); return 1;
    }
    /* timing probes (LUNAR_GPU_TIMING) */
    if (is("glass_force_copy")) { gg.force = lua_toboolean(L, 2) != 0; return 0; }
    if (is("glass_shader")) { gg.off = !lua_toboolean(L, 2); return 0; }
    if (is("glass_flush_probe")) { gg.flush_probe = lua_toboolean(L, 2) != 0; return 0; }
    if (is("glass_fail")) {   /* "texture", "map" or nil: the failure paths, for a capture */
        const char *what = luaL_optstring(L, 2, "");
        gg.fail = !gg.timing ? 0 : strcmp(what, "texture") == 0 ? 1 : strcmp(what, "map") == 0 ? 2 : 0;
        lua_pushboolean(L, gg.fail != 0); return 1;
    }
    if (is("circle_error")) {   /* ImGui's arc tessellation error (px), for measuring its cost */
        ImGui::GetStyle().CircleTessellationMaxError = std::max(0.05f, (float)luaL_checknumber(L, 2)); return 0;
    }
    if (is("glass_probe_load")) { gg.probe_load = std::max(0, std::min(400, (int)luaL_optinteger(L, 2, 0))); return 0; }
    if (is("frame_spans_take")) {   /* the CPU's spans in l_frame_end, per frame (us), then cleared */
        FrameSpans *fp = spans();
        if (!fp) return 0;   /* LUNAR_GPU_TIMING=1 only */
        FrameSpans &f = *fp;
        lua_createtable(L, 0, 5);
        const char *names[5] = {"main", "windows", "readback", "present", "total"};
        float *arrays[5] = {f.main, f.windows, f.readback, f.present, f.total};
        for (int k = 0; k < 5; k++) {
            lua_createtable(L, f.n, 0);
            for (int i = 0; i < f.n; i++) { lua_pushnumber(L, arrays[k][i]); lua_rawseti(L, -2, i + 1); }
            lua_setfield(L, -2, names[k]);
        }
        f.n = 0;
        return 1;
    }
    if (is("glass_timing_take")) {
        lua_createtable(L, 0, 7);
        const char *names[7] = {"glass", "copy", "frame", "copy_only", "blur", "load", "scene"};
        float *arrays[7] = {gg.sample_glass, gg.sample_copy, gg.sample_frame, gg.sample_copy_only, gg.sample_blur, gg.sample_load,
            gg.sample_scene};
        for (int k = 0; k < 7; k++) {
            lua_createtable(L, gg.samples, 0);
            for (int i = 0; i < gg.samples; i++) { lua_pushnumber(L, arrays[k][i]); lua_rawseti(L, -2, i + 1); }
            lua_setfield(L, -2, names[k]);
        }
        gg.samples = 0;
        return 1;
    }
    if (is("frame_copy")) {
        /* This frame copies its background layer; the texture is (re)made now, at the
           target's size, so the lists drawn this frame refer to the one that is filled. */
        if (!g.device || !g.frame_open || g.sc_w <= 0 || g.sc_h <= 0) return 0;
        // Do not hand out last size's image while this frame will resize the target.
        RECT client; GetClientRect(g.hwnd, &client);
        if (client.right != g.sc_w || client.bottom != g.sc_h) return 0;
        if (!g.frame_tex || g.frame_w != g.sc_w || g.frame_h != g.sc_h) {
            release_frame_copy();
            D3D11_TEXTURE2D_DESC d = {};
            d.Width = (UINT)g.sc_w; d.Height = (UINT)g.sc_h; d.MipLevels = 1; d.ArraySize = 1;
            d.Format = DXGI_FORMAT_R8G8B8A8_UNORM; d.SampleDesc.Count = 1;
            d.Usage = D3D11_USAGE_DEFAULT; d.BindFlags = D3D11_BIND_SHADER_RESOURCE;
            if (FAILED(g.device->CreateTexture2D(&d, nullptr, &g.frame_tex)) || !g.frame_tex) { g.frame_tex = nullptr; return 0; }
            if (FAILED(g.device->CreateShaderResourceView(g.frame_tex, nullptr, &g.frame_srv)) || !g.frame_srv) {
                release_frame_copy(); return 0;
            }
            g.frame_w = g.sc_w; g.frame_h = g.sc_h;
        }
        g.frame_want = true;
        lua_pushinteger(L, FRAME_TEXTURE); lua_pushinteger(L, g.frame_w); lua_pushinteger(L, g.frame_h);
        return 3;
    }
    if (is("popup_underlay")) {
        Popup *p = popup_by_id((int)luaL_checkinteger(L, 2));
        if (p && !p->overlay) {
            p->underlay = lua_toboolean(L, 3) != 0;
            p->inset = p->underlay ? (int)luaL_optinteger(L, 4, 0) : 0;   /* the click-through shadow margin */
            /* glass draws its own rounded edge: Windows 11's 1 px border and 8 px corner
               rounding would add a second, differently shaped contour round it */
            if (p->hwnd) {
                COLORREF border = p->underlay ? 0xFFFFFFFE /* DWMWA_COLOR_NONE */ : 0xFFFFFFFF /* DWMWA_COLOR_DEFAULT */;
                DwmSetWindowAttribute(p->hwnd, 34 /* DWMWA_BORDER_COLOR */, &border, sizeof(border));
                int corner = p->underlay ? 1 /* DWMWCP_DONOTROUND */ : 0 /* DWMWCP_DEFAULT */;
                DwmSetWindowAttribute(p->hwnd, 33 /* DWMWA_WINDOW_CORNER_PREFERENCE */, &corner, sizeof(corner));
            }
        }
        return 0;
    }
    if (is("popup_ready")) {
        Popup *p = popup_by_id((int)luaL_checkinteger(L, 2));
        lua_pushboolean(L, p && p->swap && IsWindow(p->hwnd)); return 1;
    }
    if (is("popup_place")) {
        /* id, x, y, w, h (the client, main-client coordinates), visible, modal, title */
        Popup *p = popup_by_id((int)luaL_checkinteger(L, 2));
        if (!p) return 0;
        Rect r; r.x = (int)luaL_checknumber(L, 3); r.y = (int)luaL_checknumber(L, 4);
        r.w = std::max(1, (int)luaL_checknumber(L, 5)); r.h = std::max(1, (int)luaL_checknumber(L, 6));
        bool visible = lua_toboolean(L, 7) != 0;
        p->modal = lua_toboolean(L, 8) != 0;
        if (lua_isstring(L, 9)) {
            std::string t = lua_tostring(L, 9);
            if (t != p->title) { p->title = t; SetWindowTextW(p->hwnd, wide(t.c_str()).c_str()); }
        }
        if (!visible) { popup_hide(p); return 0; }
        if (!IsIconic(p->hwnd)) {
            Rect cur = popup_client(p);
            if (cur.x != r.x || cur.y != r.y || cur.w != r.w || cur.h != r.h) {
                POINT o = {0, 0}; ClientToScreen(g.hwnd, &o);
                const RECT client = {o.x + r.x, o.y + r.y, o.x + r.x + r.w, o.y + r.y + r.h};
                /* the frame is the one it has on the monitor it goes to; should Windows
                   settle on another DPI, the second pass uses that */
                UINT dpi = monitor_dpi(MonitorFromRect(&client, MONITOR_DEFAULTTONEAREST), p->hwnd);
                for (int pass = 0; pass < 2; pass++) {
                    RECT wr = client;
                    add_frame(wr, p->style, p->ex, dpi);
                    p->placing = true;
                    SetWindowPos(p->hwnd, nullptr, wr.left, wr.top, wr.right - wr.left, wr.bottom - wr.top,
                        SWP_NOACTIVATE | SWP_NOZORDER | SWP_NOOWNERZORDER);
                    p->placing = false;
                    UINT now = window_dpi(p->hwnd);
                    if (now == dpi) break;
                    dpi = now;
                }
            }
        }
        p->at = r; p->visible = true;
        popup_update_modal();
        return 0;
    }
    if (is("popup_state")) {
        /* where the user left it: x, y, w, h (main-client), close asked, minimized, active */
        Popup *p = popup_by_id((int)luaL_checkinteger(L, 2));
        if (!p) return 0;
        Rect c = popup_client(p);
        lua_pushinteger(L, c.x); lua_pushinteger(L, c.y); lua_pushinteger(L, c.w); lua_pushinteger(L, c.h);
        lua_pushboolean(L, p->close); p->close = false;
        lua_pushboolean(L, IsIconic(p->hwnd));
        lua_pushboolean(L, GetForegroundWindow() == p->hwnd);
        lua_pushboolean(L, g.in_sizemove);
        lua_pushboolean(L, IsZoomed(p->hwnd));
        return 9;
    }
    if (is("popup_frame")) {
        /* what its frame adds around the client on the monitor at (x, y) */
        Popup *p = popup_by_id((int)luaL_checkinteger(L, 2));
        if (!p) return 0;
        POINT pt = {0, 0}; ClientToScreen(g.hwnd, &pt);
        pt.x += (int)luaL_optnumber(L, 3, 0); pt.y += (int)luaL_optnumber(L, 4, 0);
        RECT r = {0, 0, 0, 0};
        add_frame(r, p->style, p->ex, monitor_dpi(MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST), p->hwnd));
        lua_pushinteger(L, -r.left); lua_pushinteger(L, -r.top); lua_pushinteger(L, r.right); lua_pushinteger(L, r.bottom);
        return 4;
    }
    if (is("popup_hwnd")) {
        Popup *p = popup_by_id((int)luaL_checkinteger(L, 2));
        if (!p) return 0;
        lua_pushnumber(L, (lua_Number)(uintptr_t)p->hwnd); return 1;
    }
    if (is("popup_focus")) {
        Popup *p = popup_by_id((int)luaL_checkinteger(L, 2));
        if (p && p->shown) SetForegroundWindow(p->hwnd);
        return 0;
    }
    if (is("popup_close")) {
        Popup *p = popup_by_id((int)luaL_checkinteger(L, 2));
        if (p) popup_destroy(p);
        return 0;
    }
    if (is("overlay_open")) {
        /* { owner = the surface it belongs to (0 the main window), passthrough } -> id */
        if (!g.device || !lua_istable(L, 2)) return 0;
        lua_getfield(L, 2, "owner"); int owner = (int)lua_tointeger(L, -1); lua_pop(L, 1);
        lua_getfield(L, 2, "passthrough"); bool pass = lua_toboolean(L, -1) != 0; lua_pop(L, 1);
        lua_getfield(L, 2, "under"); int under = (int)lua_tointeger(L, -1); lua_pop(L, 1);
        Popup *p = overlay_create(owner, pass, under);
        if (!p) return 0;
        lua_pushinteger(L, p->id); return 1;
    }
    if (is("overlay_place")) {
        /* id, x, y, w, h (main-client coordinates), visible, inset -> false when it is gone */
        Popup *p = popup_by_id((int)luaL_checkinteger(L, 2));
        if (!p || !p->overlay || !p->hwnd) { lua_pushboolean(L, 0); return 1; }
        if (!lua_toboolean(L, 7)) { popup_hide(p); lua_pushboolean(L, 1); return 1; }
        p->at.x = (int)std::floor(luaL_checknumber(L, 3)); p->at.y = (int)std::floor(luaL_checknumber(L, 4));
        p->at.w = std::max(1, (int)std::ceil(luaL_checknumber(L, 5))); p->at.h = std::max(1, (int)std::ceil(luaL_checknumber(L, 6)));
        p->inset = std::max(0, (int)luaL_optinteger(L, 8, 0));
        p->order = ++overlay_order;
        p->visible = true;
        lua_pushboolean(L, 1); return 1;
    }
    if (is("overlay_close")) {
        Popup *p = popup_by_id((int)luaL_checkinteger(L, 2));
        if (p && p->overlay) popup_destroy(p);
        bool any = false;
        for (Popup *q : popups) if (q->overlay) any = true;
        if (!any) release_overlay_target();
        return 0;
    }
    if (is("monitor")) {
        /* the monitor at (x, y): its work area and its whole area, main-client coordinates */
        POINT o = {0, 0}; ClientToScreen(h, &o);
        POINT pt = {o.x + (int)luaL_optnumber(L, 2, 0), o.y + (int)luaL_optnumber(L, 3, 0)};
        MONITORINFO mi = {sizeof(mi)};
        if (!GetMonitorInfoW(MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST), &mi)) return 0;
        const RECT *rs[2] = {&mi.rcWork, &mi.rcMonitor};
        for (const RECT *r : rs) {
            lua_pushinteger(L, r->left - o.x); lua_pushinteger(L, r->top - o.y);
            lua_pushinteger(L, r->right - r->left); lua_pushinteger(L, r->bottom - r->top);
        }
        return 8;
    }
    if (is("show")) { if (!IsWindowVisible(h)) ShowWindow(h, SW_SHOW); return 0; }
    if (is("hide")) { ShowWindow(h, SW_HIDE); return 0; }
    if (is("focus")) { if (IsIconic(h)) ShowWindow(h, SW_RESTORE); SetForegroundWindow(h); lua_pushboolean(L, 1); return 1; }
    if (is("maximize")) { ShowWindow(h, SW_MAXIMIZE); return 0; }
    if (is("minimize")) { ShowWindow(h, SW_MINIMIZE); return 0; }
    if (is("restore")) { if (g.fullscreen) set_fullscreen(false); ShowWindow(h, SW_RESTORE); return 0; }
    if (is("is_maximized")) { lua_pushboolean(L, IsZoomed(h)); return 1; }
    if (is("is_minimized")) { lua_pushboolean(L, IsIconic(h)); return 1; }
    if (is("fullscreen")) { set_fullscreen(lua_toboolean(L, 2) != 0); return 0; }
    if (is("hwnd")) { lua_pushnumber(L, (lua_Number)(uintptr_t)h); return 1; }
    if (is("size")) {
        if (lua_isnumber(L, 2)) {
            int w = (int)lua_tointeger(L, 2), hh = (int)luaL_checkinteger(L, 3);
            SetWindowPos(h, nullptr, 0, 0, w, hh, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
        }
        RECT r; GetClientRect(h, &r); lua_pushinteger(L, r.right); lua_pushinteger(L, r.bottom); return 2;
    }
    if (is("pos")) {
        if (lua_isnumber(L, 2)) SetWindowPos(h, nullptr, (int)lua_tointeger(L, 2), (int)luaL_checkinteger(L, 3), 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
        RECT r; GetWindowRect(h, &r); lua_pushinteger(L, r.left); lua_pushinteger(L, r.top); return 2;
    }
    if (is("window_size")) { RECT r; GetWindowRect(h, &r); lua_pushinteger(L, r.right - r.left); lua_pushinteger(L, r.bottom - r.top); return 2; }
    if (is("client_origin")) { POINT p = {0, 0}; ClientToScreen(h, &p); lua_pushinteger(L, p.x); lua_pushinteger(L, p.y); return 2; }
    if (is("custom_frame")) {
        g.custom_frame = lua_toboolean(L, 2) != 0;
        SetWindowPos(h, nullptr, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED);
        return 0;
    }
    if (is("caption")) {
        g.caption = rect_field(L, 2, nullptr);
        g.btn_min = Rect(); g.btn_max = Rect(); g.btn_close = Rect(); g.nodrag.clear();
        if (lua_istable(L, 3)) {
            g.btn_min = rect_field(L, 3, "min"); g.btn_max = rect_field(L, 3, "max"); g.btn_close = rect_field(L, 3, "close");
            lua_getfield(L, 3, "nodrag");
            if (lua_istable(L, -1)) {
                int nt = lua_gettop(L);
                for (size_t i = 1; i <= lua_objlen(L, nt); i++) { lua_rawgeti(L, nt, (int)i); g.nodrag.push_back(rect_field(L, lua_gettop(L), nullptr)); lua_pop(L, 1); }
            }
            lua_pop(L, 1);
        }
        return 0;
    }
    if (is("icon")) {
        size_t n; const unsigned char *px = (const unsigned char*)luaL_checklstring(L, 2, &n);
        int w = (int)luaL_checkinteger(L, 3), hh = (int)luaL_checkinteger(L, 4);
        if (n < (size_t)w * hh * 4) return 0;
        BITMAPV5HEADER bi = {}; bi.bV5Size = sizeof(bi); bi.bV5Width = w; bi.bV5Height = -hh; bi.bV5Planes = 1;
        bi.bV5BitCount = 32; bi.bV5Compression = BI_BITFIELDS;
        bi.bV5RedMask = 0x00FF0000; bi.bV5GreenMask = 0x0000FF00; bi.bV5BlueMask = 0x000000FF; bi.bV5AlphaMask = 0xFF000000;
        void *bits = nullptr; HDC dc = GetDC(nullptr);
        HBITMAP color_bm = CreateDIBSection(dc, (BITMAPINFO*)&bi, DIB_RGB_COLORS, &bits, nullptr, 0);
        ReleaseDC(nullptr, dc);
        if (!color_bm) return 0;
        unsigned char *dst = (unsigned char*)bits;
        for (int i = 0; i < w * hh; i++) { dst[i*4] = px[i*4+2]; dst[i*4+1] = px[i*4+1]; dst[i*4+2] = px[i*4]; dst[i*4+3] = px[i*4+3]; }
        HBITMAP mask = CreateBitmap(w, hh, 1, 1, nullptr);
        ICONINFO ii = {TRUE, 0, 0, mask, color_bm};
        HICON icon = CreateIconIndirect(&ii);
        DeleteObject(mask); DeleteObject(color_bm);
        if (icon) { SendMessageW(h, WM_SETICON, ICON_SMALL, (LPARAM)icon); SendMessageW(h, WM_SETICON, ICON_BIG, (LPARAM)icon); }
        return 0;
    }
    return 0;
}

/* "Text|*.txt|All|*.*|" (IUP EXTFILTER) -> "Text\0*.txt\0All\0*.*\0\0" */
std::wstring win_filter(const char *f) {
    std::wstring w = wide(f ? f : "All files|*.*|");
    if (w.empty()) w = L"All files|*.*|";
    if (w.back() != L'|') w += L'|';
    for (wchar_t &c : w) if (c == L'|') c = L'\0';
    w += L'\0';
    return w;
}

int pick_folder(lua_State *L, const std::wstring &title, const std::wstring &start) {
    HRESULT co = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    IFileOpenDialog *dlg = nullptr; std::string result;
    if (SUCCEEDED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_ALL, IID_IFileOpenDialog, (void**)&dlg))) {
        DWORD opts; dlg->GetOptions(&opts); dlg->SetOptions(opts | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM);
        if (!title.empty()) dlg->SetTitle(title.c_str());
        if (!start.empty()) {
            IShellItem *item = nullptr;
            if (SUCCEEDED(SHCreateItemFromParsingName(start.c_str(), nullptr, IID_IShellItem, (void**)&item))) { dlg->SetFolder(item); item->Release(); }
        }
        if (SUCCEEDED(dlg->Show(g.hwnd))) {
            IShellItem *item = nullptr;
            if (SUCCEEDED(dlg->GetResult(&item))) {
                PWSTR path = nullptr;
                if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &path))) { result = utf8(path); CoTaskMemFree(path); }
                item->Release();
            }
        }
        dlg->Release();
    }
    if (SUCCEEDED(co)) CoUninitialize();
    if (result.empty()) lua_pushnil(L); else lua_pushstring(L, result.c_str());
    return 1;
}

int l_file_dialog(lua_State *L) {
    luaL_checktype(L, 1, LUA_TTABLE);
    auto str = [&](const char *k) { std::string s; lua_getfield(L, 1, k); if (lua_isstring(L, -1)) s = lua_tostring(L, -1); lua_pop(L, 1); return s; };
    auto flag = [&](const char *k) { lua_getfield(L, 1, k); bool b = lua_toboolean(L, -1) != 0; lua_pop(L, 1); return b; };
    std::string type = lower(str("type"));
    std::wstring title = wide(str("title").c_str()), dir = wide(str("directory").c_str());
    for (wchar_t &c : dir) if (c == L'/') c = L'\\';
    if (type == "dir") return pick_folder(L, title, dir);
    std::vector<wchar_t> file(65536, L'\0');
    std::wstring initial = wide(str("file").c_str());
    for (wchar_t &c : initial) if (c == L'/') c = L'\\';
    wcsncpy(file.data(), initial.c_str(), file.size() - 1);
    std::wstring filter = win_filter(str("filter").empty() ? nullptr : str("filter").c_str());
    OPENFILENAMEW ofn = {}; ofn.lStructSize = sizeof(ofn);
    ofn.hwndOwner = g.hwnd; ofn.lpstrFile = file.data(); ofn.nMaxFile = (DWORD)file.size();
    ofn.lpstrFilter = filter.c_str(); ofn.nFilterIndex = 1;
    ofn.lpstrTitle = title.empty() ? nullptr : title.c_str();
    ofn.lpstrInitialDir = dir.empty() ? nullptr : dir.c_str();
    ofn.Flags = OFN_EXPLORER | OFN_NOCHANGEDIR | OFN_HIDEREADONLY;
    bool save = type == "save";
    if (save) { if (flag("overwrite_prompt")) ofn.Flags |= OFN_OVERWRITEPROMPT; }
    else { if (!flag("allownew")) ofn.Flags |= OFN_FILEMUSTEXIST; if (flag("multiple")) ofn.Flags |= OFN_ALLOWMULTISELECT; }
    BOOL ok = save ? GetSaveFileNameW(&ofn) : GetOpenFileNameW(&ofn);
    if (!ok) { lua_pushnil(L); return 1; }
    if (!save && (ofn.Flags & OFN_ALLOWMULTISELECT) && file[wcslen(file.data()) + 1] != L'\0') {
        std::wstring folder = file.data();
        lua_newtable(L); int i = 1;
        for (const wchar_t *p = file.data() + folder.size() + 1; *p; p += wcslen(p) + 1) {
            lua_pushstring(L, utf8((folder + L"\\" + p).c_str()).c_str()); lua_rawseti(L, -2, i++);
        }
        return 1;
    }
    lua_pushstring(L, utf8(file.data()).c_str());
    return 1;
}

int l_message_box(lua_State *L) {
    const char *kind = luaL_optstring(L, 3, "");
    UINT type = MB_OK;
    if (!_stricmp(kind, "ERROR")) type |= MB_ICONERROR;
    else if (!_stricmp(kind, "WARNING")) type |= MB_ICONWARNING;
    else if (!_stricmp(kind, "QUESTION")) type = MB_YESNO | MB_ICONQUESTION;
    else if (!_stricmp(kind, "INFORMATION")) type |= MB_ICONINFORMATION;
    int r = MessageBoxW(g.hwnd, wide(luaL_checkstring(L, 2)).c_str(), wide(luaL_checkstring(L, 1)).c_str(), type);
    lua_pushinteger(L, r == IDYES || r == IDOK ? 1 : 2);
    return 1;
}

} // namespace

/* -- FFI --------------------------------------------------------------------------
 * The per-primitive calls, for LuaJIT's FFI (core.imgui.backend.Native declares them).
 * Scalars only: LuaJIT compiles calls with scalar arguments into its traces, and would
 * fall back to the interpreter for ImVec2 passed by value, which is why the hot path
 * does not call cimgui's ImDrawList_* directly. None of these pumps messages, so none
 * can re-enter Lua (which a function called through the FFI must never do). */
#define LUNAR_FFI extern "C" __declspec(dllexport)

LUNAR_FFI ImDrawList *lunar_ui_draw_list(int layer) {
    if (!g.frame_open || g.lists.empty()) return scratch_list();
    return g.lists[(size_t)((layer == 1 && g.lists.size() > 1) ? 1 : 0)];
}
/* A dialog window's list (id from window("popup_open")); 0 is the main window. */
LUNAR_FFI ImDrawList *lunar_ui_popup_list(int id, int layer) {
    if (id == 0) return lunar_ui_draw_list(layer);
    Popup *p = popup_by_id(id);
    if (!g.frame_open || !p || !p->lists[0]) return scratch_list();
    p->drawn = true;
    return p->lists[layer == 1 ? 1 : 0];
}
/* `flags` may carry lunar_glass::FINE_ARC (finer arcs for this shape) besides ImGui's corners */
LUNAR_FFI void lunar_ui_rect(ImDrawList *dl, float x1, float y1, float x2, float y2, uint32_t col, float rounding, float thick, int flags) {
    lunar_glass::FineArcs fine(dl, (flags & lunar_glass::FINE_ARC) != 0);
    dl->AddRect(ImVec2(x1, y1), ImVec2(x2, y2), col, rounding, thick, (ImDrawFlags)(flags & ~lunar_glass::FINE_ARC));
}
LUNAR_FFI void lunar_ui_rect_filled(ImDrawList *dl, float x1, float y1, float x2, float y2, uint32_t col, float rounding, int flags) {
    lunar_glass::FineArcs fine(dl, (flags & lunar_glass::FINE_ARC) != 0);
    dl->AddRectFilled(ImVec2(x1, y1), ImVec2(x2, y2), col, rounding, (ImDrawFlags)(flags & ~lunar_glass::FINE_ARC));
}
LUNAR_FFI void lunar_ui_rect_gradient(ImDrawList *dl, float x1, float y1, float x2, float y2, uint32_t a, uint32_t b, uint32_t c, uint32_t d) {
    dl->AddRectFilledMultiColor(ImVec2(x1, y1), ImVec2(x2, y2), a, b, c, d);
}
LUNAR_FFI void lunar_ui_line(ImDrawList *dl, float x1, float y1, float x2, float y2, uint32_t col, float thick) {
    dl->AddLine(ImVec2(x1, y1), ImVec2(x2, y2), col, thick);
}
LUNAR_FFI void lunar_ui_circle(ImDrawList *dl, float cx, float cy, float r, uint32_t col, float thick, int segments) {
    if (thick <= 0) dl->AddCircleFilled(ImVec2(cx, cy), r, col, segments);
    else dl->AddCircle(ImVec2(cx, cy), r, col, segments, thick);
}
LUNAR_FFI void lunar_ui_poly(ImDrawList *dl, const float *xy, int n, uint32_t col, int filled, float thick) {
    if (n < 2) return;
    const ImVec2 *p = (const ImVec2*)xy;   /* ImVec2 is two packed floats */
    if (filled) dl->AddConvexPolyFilled(p, n, col);
    else dl->AddPolyline(p, n, col, thick, ImDrawFlags_Closed);
}
LUNAR_FFI void lunar_ui_text(ImDrawList *dl, int face, float px, float x, float y, uint32_t col, const char *s, size_t len,
                             float wrap, float cx1, float cy1, float cx2, float cy2, int gid) {
    Face &f = face_of(face);
    ImVec4 clip(cx1, cy1, cx2, cy2);
    /* one line at GDI's character positions when the font has a GDI twin */
    if (gid >= 0 && wrap <= 0 && draw_text_gdi(dl, face, gid, px, x, y, col, s, len, clip)) return;
    y += baseline_shift(f, px);
    dl->AddText(f.font, imgui_size(f, px), ImVec2(std::round(x), std::round(y)), col, s, s + len, wrap, &clip);
}
/* out[0] width, out[1] height with lines tmHeight apart, as GDI lays them out */
LUNAR_FFI void lunar_ui_text_size(int face, float px, const char *s, size_t len, float wrap, float *out) {
    Face &f = face_of(face);
    ImVec2 v = f.font->CalcTextSizeA(imgui_size(f, px), FLT_MAX, wrap, s, s + len);
    int lines = 1; for (size_t i = 0; i < len; i++) if (s[i] == '\n') lines++;
    float line = f.metrics ? std::round(px * f.win_asc / f.upm) + std::round(px * f.win_desc / f.upm) : v.y / lines;
    out[0] = v.x;
    out[1] = line * (v.y / std::max(1.0f, imgui_size(f, px)));
}
/* The list's vertex count, and one colour for vertices [from, to) already on it: a sprite
   drawn before the frame knew its opacity (core.ui.Background, the direct-draw floor). */
LUNAR_FFI int lunar_ui_vtx_count(ImDrawList *dl) { return dl ? dl->VtxBuffer.Size : 0; }
LUNAR_FFI void lunar_ui_vtx_color(ImDrawList *dl, int from, int to, uint32_t col) {
    if (!dl) return;
    if (from < 0) from = 0;
    if (to > dl->VtxBuffer.Size) to = dl->VtxBuffer.Size;
    for (int i = from; i < to; i++) dl->VtxBuffer[i].col = col;
}
LUNAR_FFI int lunar_ui_image(ImDrawList *dl, int tex, float x1, float y1, float x2, float y2,
                             float u1, float v1, float u2, float v2, uint32_t col) {
    if (tex == FRAME_TEXTURE) {
        if (!g.frame_srv) return 0;
        dl->AddImage(ImTextureRef((ImTextureID)(intptr_t)g.frame_srv), ImVec2(x1, y1), ImVec2(x2, y2), ImVec2(u1, v1), ImVec2(u2, v2), col);
        return 1;
    }
    if (tex == SCENE_SHARP || tex == SCENE_BLUR) {
        ID3D11ShaderResourceView *srv = scene_srv(tex);
        if (!srv) return 0;
        dl->AddImage(ImTextureRef((ImTextureID)(intptr_t)srv), ImVec2(x1, y1), ImVec2(x2, y2), ImVec2(u1, v1), ImVec2(u2, v2), col);
        return 1;
    }
    auto it = g.textures.find(tex);
    if (it == g.textures.end()) return 0;
    if (!it->second.srv) return 0;
    dl->AddImage(ImTextureRef((ImTextureID)(intptr_t)it->second.srv), ImVec2(x1, y1), ImVec2(x2, y2), ImVec2(u1, v1), ImVec2(u2, v2), col);
    return 1;
}
/* ---- pixels from a provider (iupdrvDrawBits) ------------------------------------------
   The fork's flat grid and rows draw 32-bit BGRA pixels that stay with the Lua provider,
   top row first, `stride` bytes per row, alpha premultiplied. The renderer blends straight
   alpha, so the upload converts. Returns a texture id for lunar_ui_image, or 0. */
LUNAR_FFI int lunar_ui_texture_bits(const unsigned char *bgra, int w, int h, int stride, int premultiplied) {
    if (!bgra || w <= 0 || h <= 0 || !g.device) return 0;
    if (stride < w * 4) stride = w * 4;
    std::vector<unsigned char> rgba((size_t)w * h * 4);
    for (int y = 0; y < h; y++) {
        const unsigned char *s = bgra + (size_t)y * stride;
        unsigned char *d = rgba.data() + (size_t)y * w * 4;
        for (int x = 0; x < w; x++, s += 4, d += 4) {
            unsigned a = s[3];
            if (premultiplied && a && a < 255) {
                d[0] = (unsigned char)std::min(255u, (s[2] * 255u + a / 2) / a);
                d[1] = (unsigned char)std::min(255u, (s[1] * 255u + a / 2) / a);
                d[2] = (unsigned char)std::min(255u, (s[0] * 255u + a / 2) / a);
            } else { d[0] = s[2]; d[1] = s[1]; d[2] = s[0]; }
            d[3] = (unsigned char)a;
        }
    }
    D3D11_TEXTURE2D_DESC d = {};
    d.Width = (UINT)w; d.Height = (UINT)h; d.MipLevels = 1; d.ArraySize = 1;
    d.Format = DXGI_FORMAT_R8G8B8A8_UNORM; d.SampleDesc.Count = 1;
    d.Usage = D3D11_USAGE_DEFAULT; d.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    D3D11_SUBRESOURCE_DATA init = {}; init.pSysMem = rgba.data(); init.SysMemPitch = (UINT)w * 4;
    ID3D11Texture2D *texture = nullptr;
    ID3D11ShaderResourceView *tex = nullptr;
    if (FAILED(g.device->CreateTexture2D(&d, &init, &texture)) || !texture) return 0;
    HRESULT hr = g.device->CreateShaderResourceView(texture, nullptr, &tex);
    texture->Release();
    if (FAILED(hr) || !tex) return 0;
    int id = g.next_texture++;
    State::Texture stored; stored.srv = tex; stored.w = w; stored.h = h;
    stored.pixels = lunar_backup::pack(rgba.data(),rgba.size(),stored.packed);
    g.textures[id] = std::move(stored);
    return id;
}
LUNAR_FFI void lunar_ui_texture_free(int id) {
    free_texture(id);
}
/* An image with rounded corners: what the grid's corner tiles (grid_draw_corners) paint. */
LUNAR_FFI int lunar_ui_image_rounded(ImDrawList *dl, int tex, float x1, float y1, float x2, float y2,
                                     uint32_t col, float rounding) {
    auto it = g.textures.find(tex);
    if (it == g.textures.end()) return 0;
    if (!it->second.srv) return 0;
    ImTextureRef image((ImTextureID)(intptr_t)it->second.srv);
    /* posters and artwork: on a hardware device the shared rounded mask (analytic coverage,
       no polygon steps on small radii); elsewhere ImGui's rounded image at finer arcs */
    if (rounding > 0 && g.device && !g.warp && glass_ensure() && gg.mask && x2 > x1 && y2 > y1) {
        MaskCmd d = {{x1, y1, x2, y2}, rounding};
        dl->AddCallback(glass_cb_mask, &d, sizeof(d));
        /* 1 px past the rect for the coverage band; the uv runs on past 0..1 (clamped) */
        float du = 1.0f / (x2 - x1), dv = 1.0f / (y2 - y1);
        dl->AddImage(image, ImVec2(x1 - 1, y1 - 1), ImVec2(x2 + 1, y2 + 1), ImVec2(-du, -dv), ImVec2(1 + du, 1 + dv), col);
        dl->AddCallback(ImGui::GetPlatformIO().DrawCallback_ResetRenderState, nullptr);
        return 1;
    }
    lunar_glass::FineArcs fine(dl, true);
    dl->AddImageRounded(image, ImVec2(x1, y1), ImVec2(x2, y2), ImVec2(0, 0), ImVec2(1, 1), col, rounding);
    return 1;
}
/* Glass (core.ui.Glass): one call per primitive whatever the surface's size or radius. */
static ImTextureRef glass_tex(int tex) {
    if (tex == FRAME_TEXTURE) return g.frame_srv ? ImTextureRef((ImTextureID)(intptr_t)g.frame_srv) : ImTextureRef();
    if (tex == SCENE_SHARP || tex == SCENE_BLUR) {
        ID3D11ShaderResourceView *srv = scene_srv(tex);
        return srv ? ImTextureRef((ImTextureID)(intptr_t)srv) : ImTextureRef();
    }
    auto it = g.textures.find(tex);
    if (it == g.textures.end() || !it->second.srv) return ImTextureRef();
    return ImTextureRef((ImTextureID)(intptr_t)it->second.srv);
}
LUNAR_FFI int lunar_ui_image_rounded_uv(ImDrawList *dl, int tex, float x1, float y1, float x2, float y2,
                                        float u1, float v1, float u2, float v2, uint32_t col, float rounding, int flags) {
    ImTextureRef t = glass_tex(tex);
    if (t.GetTexID() == ImTextureID_Invalid) return 0;
    lunar_glass::image_rounded_uv(dl, t, x1, y1, x2, y2, u1, v1, u2, v2, col, rounding, flags);
    return 1;
}
LUNAR_FFI int lunar_ui_image_nine(ImDrawList *dl, int tex, float x1, float y1, float x2, float y2,
                                  float bx, float by, float ub, float vb, uint32_t col) {
    ImTextureRef t = glass_tex(tex);
    if (t.GetTexID() == ImTextureID_Invalid) return 0;
    lunar_glass::image_nine(dl, t, x1, y1, x2, y2, bx, by, ub, vb, col);
    return 1;
}
/* GPU glass (core.ui.Glass): 1 while the live device can draw it (hardware, shader made). */
LUNAR_FFI int lunar_ui_glass_ready() {
    return g.device && !g.warp && glass_ensure() && !gg.off ? 1 : 0;
}
/* A glass surface's copy point, before anything of its own is drawn (a floating surface's
   shadow): in the main window's background layer, the copy of what is under it is taken
   here, so it never samples its own shadow; the next lunar_ui_glass on `dl` uses it. In a
   later list the shared copy is taken after the background layer anyway: nothing to do. */
static void glass_add_point(ImDrawList *dl, float x1, float y1, float x2, float y2, int kind, float lip, float radius, bool strong) {
    if (gg.npts == gg.pts.size()) gg.pts.emplace_back();
    GlassGpu::Point &pt = gg.pts[gg.npts++];
    pt.rects.clear();
    GlassRect r = {(int)std::floor(x1), (int)std::floor(y1), (int)std::ceil(x2), (int)std::ceil(y2)};
    glass_regions(r, kind == GLASS_FLOATING ? lip : 0.0f, radius, pt.rects);
    pt.strong = strong; pt.skip = pt.done = pt.ok = false;
    dl->AddCallback(glass_cb_copy, (void*)(intptr_t)(gg.npts - 1));
    dl->AddCallback(ImGui::GetPlatformIO().DrawCallback_ResetRenderState, nullptr);
    gg.pending_dl = dl; gg.pending_pt = (int)gg.npts - 1;
}
LUNAR_FFI int lunar_ui_glass_copy(ImDrawList *dl, float x1, float y1, float x2, float y2, int kind, float lip, float radius, int soft) {
    if (!dl || !g.frame_open || !gg.ready || g.warp || x2 <= x1 || y2 <= y1 || kind == GLASS_CHROME) return 0;
    if (g.lists.empty() || dl != g.lists[0]) return 1;
    glass_add_point(dl, x1, y1, x2, y2, kind, lip, radius, kind != GLASS_FLOATING || soft);
    return 1;
}
/* One glass surface (kinds in lunar_glass_d3d11.inc: 0 floating, 1 chrome, 2 live, 3 frost).
   Chrome samples the floor's images (texture ids sharp, blur) mapped by (ku, kv) per px, as
   core.ui.Glass maps the backdrop; the others sample this frame's copy. Colours are packed
   RGBA; `fade`'s alpha is the surface's opacity. `well` is the opaque well's colour the
   glass eases into over its last 3 px before `lip` (0: no well), `chroma` the split per
   channel in px, `angle` the light's turn from the upper left (radians), `lum_max` and
   `lum_min` bound the lit result's luminance (1 and 0: unbounded), `rim_floor` the specular
   rim's alpha away from the light, `rim_blur` the blur's share at the rim (< 0: chrome's
   sharp rim) reaching all blur `blur_depth` px in; `soft`: a floating surface samples the
   strong blur, not the light one (its edges lie over text); `well_ease` the px over which a
   floating surface's glass eases into its well (0: 3). 0 when the shader path is not
   available. */
LUNAR_FFI int lunar_ui_glass(ImDrawList *dl, float x1, float y1, float x2, float y2, float radius, int kind,
                             uint32_t tint, uint32_t rim, uint32_t inner, float band, float thickness,
                             float lift, uint32_t fade, int sharp, int blur, float ku, float kv,
                             uint32_t well, float lip, float chroma, float angle, float lum_max, float lum_min,
                             float rim_floor, float rim_blur, float blur_depth, int soft, float well_ease) {
    if (!dl || !g.frame_open || !gg.ready || g.warp || x2 <= x1 || y2 <= y1 || kind < 0 || kind > GLASS_FROST) return 0;
    GlassCmd d = {};
    d.kind = kind;
    d.rect[0] = x1; d.rect[1] = y1; d.rect[2] = x2; d.rect[3] = y2;
    d.radius = radius; d.band = band; d.thickness = thickness; d.lift = lift;
    d.alpha = ((fade >> IM_COL32_A_SHIFT) & 0xFF) / 255.0f;
    d.chroma = chroma; d.rim_floor = rim_floor;
    /* chrome over the floor is sharp at the rim; everything over the live frame is mostly
       blurred there (text-heavy edges) */
    d.rim_blur = kind == GLASS_CHROME ? -1.0f : std::min(1.0f, rim_blur);
    d.blur_depth = blur_depth > 0 ? blur_depth : 3.0f;
    d.lum_max = lum_max > 0 && lum_max < 1 ? lum_max : 1.0f; d.lum_min = lum_min > 0 ? lum_min : 0.0f;
    /* the light, from the upper left turned by `angle` */
    const float base = -2.35619449f;   /* atan2(-1, -1) */
    d.light[0] = std::cos(base + angle); d.light[1] = std::sin(base + angle);
    glass_unpack(tint, d.tint); glass_unpack(rim, d.rim); glass_unpack(inner, d.inner);
    bool hollow = kind == GLASS_FLOATING && lip > 0;
    if (hollow) {
        d.hollow = lip;
        glass_unpack(well, d.well);
        d.well[3] = (well >> IM_COL32_A_SHIFT) & 0xFF ? std::min(well_ease > 0 ? well_ease : 3.0f, lip) : 0.0f;
    }
    d.point = -1;
    d.soft = kind == GLASS_FLOATING && soft ? 1 : 0;
    bool strong = kind != GLASS_FLOATING || d.soft;
    if (kind == GLASS_CHROME) { d.floor_sharp = sharp; d.floor_blur = blur; d.ku = ku; d.kv = kv; }
    else if (!g.lists.empty() && dl == g.lists[0]) {
        /* in the main window's background layer: the copy of what was drawn under it so far,
           taken at its copy point (lunar_ui_glass_copy, before its shadow), or here */
        if (!(gg.pending_dl == dl && gg.pending_pt >= 0 && (size_t)gg.pending_pt < gg.npts))
            glass_add_point(dl, x1, y1, x2, y2, kind, d.hollow, radius, strong);
        d.point = gg.pending_pt;
    } else {
        GlassRect r = {(int)std::floor(x1), (int)std::floor(y1), (int)std::ceil(x2), (int)std::ceil(y2)};
        glass_regions(r, d.hollow, radius, gg.fl);
        if (strong) gg.fl_strong = true;
    }
    gg.pending_dl = nullptr; gg.pending_pt = -1;
    gg.used = true;
    dl->AddCallback(glass_cb_bind, &d, sizeof(d));
    /* transparent, so it is invisible if the shader is not bound (AddRectFilled would drop it) */
    const ImU32 clear = IM_COL32(255, 255, 255, 0);
    float e = std::max(d.hollow + 1, radius) + 1;   /* floating: only the ring round the opaque well */
    if (hollow && 2 * e < x2 - x1 && 2 * e < y2 - y1) {
        dl->PrimReserve(24, 16);
        dl->PrimRect(ImVec2(x1 - 1, y1 - 1), ImVec2(x2 + 1, y1 + e), clear);
        dl->PrimRect(ImVec2(x1 - 1, y2 - e), ImVec2(x2 + 1, y2 + 1), clear);
        float side = d.hollow + 2;
        dl->PrimRect(ImVec2(x1 - 1, y1 + e), ImVec2(x1 + side, y2 - e), clear);
        dl->PrimRect(ImVec2(x2 - side, y1 + e), ImVec2(x2 + 1, y2 - e), clear);
    } else {
        dl->PrimReserve(6, 4);
        dl->PrimRect(ImVec2(x1 - 1, y1 - 1), ImVec2(x2 + 1, y2 + 1), clear);
    }
    if (gg.timing) dl->AddCallback(glass_cb_stamp, nullptr);
    dl->AddCallback(ImGui::GetPlatformIO().DrawCallback_ResetRenderState, nullptr);
    gg.surfaces++;
    return 1;
}
/* core.ui.Background (lunar_scene_d3d11.inc): the scene list for a w x h window, emptied; null
   without a device. out[0], out[1]: the target's size (a sprite's uv there is px / size). */
LUNAR_FFI ImDrawList *lunar_ui_scene_begin(int w, int h, float *out) {
    if (!g.device || !g.ctx || w <= 0 || h <= 0 || sg.open) return nullptr;
    if (!g.warp) glass_ensure();
    if (!scene_levels(w, h)) return nullptr;
    if (!sg.list) sg.list = IM_NEW(ImDrawList)(ImGui::GetDrawListSharedData());
    sg.list->_ResetForNewFrame();
    sg.list->PushTexture(ImGui::GetIO().Fonts->TexRef);
    sg.list->PushClipRect(ImVec2(0, 0), ImVec2((float)w, (float)h), false);
    sg.vw = w; sg.vh = h; sg.open = true;
    if (out) { out[0] = (float)sg.tw; out[1] = (float)sg.th; }
    return sg.list;
}
/* The list is complete: the next frame end (or scene_present) renders it. */
LUNAR_FFI void lunar_ui_scene_end(int sprites) {
    if (!sg.open) return;
    sg.open = false; sg.emitted = true; sg.sprites = sprites;
}
/* 1 while the target holds a finished scene (a device reset or a grown window empties it). */
LUNAR_FFI int lunar_ui_scene_valid(void) { return sg.valid && sg.lv[0].srv ? 1 : 0; }
/* A frame whose only change is the scene: render it, draw the last frame's lists again and
   present. 0 when that frame cannot be presented again (the caller draws a full frame). */
LUNAR_FFI int lunar_ui_scene_present(void) {
    ImDrawData *all = ImGui::GetCurrentContext() ? ImGui::GetDrawData() : nullptr;
    RECT r = {};
    if (g.hwnd) GetClientRect(g.hwnd, &r);
    if (g.texture_revision != sg.replay_revision || g.frame_open || !sg.reusable || !sg.emitted || !g.swap || !g.rtv || !g.ctx || g.resetting || !all || !all->Valid
        || IsIconic(g.hwnd) || r.right != g.sc_w || r.bottom != g.sc_h) {
        sg.refusals++;
        return 0;
    }
    auto t0 = std::chrono::steady_clock::now();
    glass_timing_begin();
    if (!scene_render(nullptr)) { glass_timing_end(); sg.refusals++; return 0; }
    /* in-window glass (the transport) copies what is under it at its callback: the scene
       under it changed, so its points are planned again (the texture revision the scene
       bumped fails their hashes) and copied as the lists draw */
    bool points = sg.points > 0 && gg.ready && !g.warp && gg.lv[0].tex && sg.points <= gg.pts.size();
    if (points) {
        gg.npts = sg.points;
        for (size_t i = 0; i < gg.npts; i++) { gg.pts[i].done = gg.pts[i].ok = false; }
        glass_plan(g.lists.empty() ? nullptr : g.lists[0]);
    }
    const float black[4] = {0, 0, 0, 1};
    g.ctx->OMSetRenderTargets(1, &g.rtv, nullptr);
    g.ctx->ClearRenderTargetView(g.rtv, black);
    ImVector<ImTextureData*> *textures = all->Textures;
    all->Textures = nullptr;   /* already up to date: the frame that made these lists did it */
    gg.origin = ImVec2(0, 0);
    gg.rendering_main = true;
    if (all->CmdLists.Size > 0) ImGui_ImplDX11_RenderDrawData(all);
    gg.rendering_main = false;
    all->Textures = textures;
    if (points) { glass_frame_done(true, false); gg.npts = 0; }
    glass_timing_end();
    static int vsync = -1;
    if (vsync < 0) { char v[8] = ""; GetEnvironmentVariableA("LUNAR_VSYNC", v, sizeof(v)); vsync = v[0] == '0' ? 0 : 1; }
    HRESULT hr = g.swap->Present((UINT)vsync, 0);
    sg.cpu_us_sum += std::chrono::duration<double, std::micro>(std::chrono::steady_clock::now() - t0).count();
    if (FAILED(hr)) { sg.reusable = false; PostMessageW(g.hwnd, WM_NULL, 0, 0); return 0; }
    sg.presents++;
    return 1;
}
/* A textured quad with four corners (a turned sprite), uv the whole texture. */
LUNAR_FFI int lunar_ui_image_quad(ImDrawList *dl, int tex, float x1, float y1, float x2, float y2,
                                  float x3, float y3, float x4, float y4, uint32_t col) {
    if (!dl) return 0;
    ImTextureRef ref = glass_tex(tex);
    if (ref.GetTexID() == ImTextureID_Invalid) return 0;
    dl->AddImageQuad(ref, ImVec2(x1, y1), ImVec2(x2, y2), ImVec2(x3, y3), ImVec2(x4, y4),
        ImVec2(0, 0), ImVec2(1, 0), ImVec2(1, 1), ImVec2(0, 1), col);
    return 1;
}
LUNAR_FFI void lunar_ui_rim(ImDrawList *dl, float x1, float y1, float x2, float y2, float rounding,
                            uint32_t hi, uint32_t lo, uint32_t inner, int flags, float thick) {
    lunar_glass::rim(dl, x1, y1, x2, y2, rounding, hi, lo, inner, flags, thick);
}
LUNAR_FFI void lunar_ui_clip_push(ImDrawList *dl, float x1, float y1, float x2, float y2) {
    dl->PushClipRect(ImVec2(x1, y1), ImVec2(x2, y2), true);
}
LUNAR_FFI void lunar_ui_clip_pop(ImDrawList *dl) { if (dl->_ClipRectStack.Size > 1) dl->PopClipRect(); }
/* GDI's size of a string (see gdi_text_size); returns 0 when the font cannot be made. */
LUNAR_FFI int lunar_ui_gdi_text_size(int id, float px, const char *s, size_t len, float wrap, float *out) {
    return gdi_text_size(id, px, s, len, wrap, out) ? 1 : 0;
}
/* The ImFont behind a face, for extensions that draw with cimgui directly. */
LUNAR_FFI ImFont *lunar_ui_face_font(int face) { return face_of(face).font; }
/* Struct sizes, so the Lua side can refuse a cdef that does not match this build. */
LUNAR_FFI int lunar_ui_sizeof(int which) {
    switch (which) {
    case 0: return (int)sizeof(LunarUiEvent);
    case 1: return (int)sizeof(LunarUiFrame);
    case 2: return (int)sizeof(ImGuiIO);
    case 3: return (int)sizeof(ImDrawList);
    case 4: return (int)sizeof(ImFont);
    case 5: return (int)sizeof(ImGuiStyle);
    }
    return -1;
}

namespace {

int l_gdi_font(lua_State *L) {
    std::wstring face = wide(luaL_checkstring(L, 1));
    bool bold = lua_toboolean(L, 2) != 0, italic = lua_toboolean(L, 3) != 0;
    for (size_t i = 0; i < gdi_fonts.size(); i++)
        if (gdi_fonts[i].face == face && gdi_fonts[i].bold == bold && gdi_fonts[i].italic == italic) {
            lua_pushinteger(L, (lua_Integer)i); return 1;
        }
    GdiFont f; f.face = face; f.bold = bold; f.italic = italic;
    gdi_fonts.push_back(f);
    lua_pushinteger(L, (lua_Integer)gdi_fonts.size() - 1);
    return 1;
}

/* tmAscent, tmDescent, tmHeight, tmAveCharWidth: what IUP's charsize and baselines use */
int l_gdi_metrics(lua_State *L) {
    GdiSize *gs = gdi_size((int)luaL_checkinteger(L, 1), (float)luaL_checknumber(L, 2));
    if (!gs) return 0;
    lua_pushnumber(L, gs->tm.tmAscent); lua_pushnumber(L, gs->tm.tmDescent);
    lua_pushnumber(L, gs->tm.tmHeight); lua_pushnumber(L, gs->tm.tmAveCharWidth);
    return 4;
}

int l_gdi_text_size(lua_State *L) {
    size_t len; const char *s = luaL_checklstring(L, 3, &len);
    float out[2];
    if (!gdi_text_size((int)luaL_checkinteger(L, 1), (float)luaL_checknumber(L, 2), s, len, (float)luaL_optnumber(L, 4, 0), out)) return 0;
    lua_pushnumber(L, out[0]); lua_pushnumber(L, out[1]);
    return 2;
}

int l_memory_stats(lua_State *L) {
    lua_newtable(L);
    auto number=[&](const char *key,size_t value){lua_pushnumber(L,(lua_Number)value);lua_setfield(L,-2,key);};
    size_t sources=0,reference_bytes=0,backups=0,rgba=0,atlas=0,refs=0,packed=0,draw_bytes=0;
    for(const auto &source:g.font_sources)sources+=source.second->size();
    if(ImGui::GetCurrentContext()) {
        auto *fonts=ImGui::GetIO().Fonts;
        for(const auto &source:fonts->Sources)reference_bytes+=(size_t)source.FontDataSize;
        for(const auto *texture:fonts->TexList)if(texture->Pixels)atlas+=(size_t)texture->GetSizeInBytes();
    }
    for(const auto &entry:g.textures) {
        const auto &t=entry.second;backups+=t.pixels.capacity();rgba+=(size_t)t.w*t.h*4;refs+=(size_t)t.refs;
        if(t.packed)++packed;
    }
    auto draw_size=[&](const ImDrawList *dl){if(dl)draw_bytes+=(size_t)dl->VtxBuffer.Capacity*sizeof(ImDrawVert)
        +(size_t)dl->IdxBuffer.Capacity*sizeof(ImDrawIdx)+(size_t)dl->CmdBuffer.Capacity*sizeof(ImDrawCmd);};
    for(const auto *dl:g.lists)draw_size(dl);
    for(const auto *popup:popups)for(const auto *dl:popup->lists)draw_size(dl);
    number("font_source_bytes",sources);number("font_reference_bytes",reference_bytes);
    number("font_mapped_bytes",sources);number("font_source_private_bytes",0);
    number("font_source_files",g.font_sources.size());number("font_faces",g.faces.size());
    number("glyph_line_bytes",gdi_line_bytes);number("glyph_line_budget",GDI_LINE_BUDGET);number("glyph_line_entries",gdi_lines.size());
    number("gdi_font_sizes",gdi_sizes.size());number("gdi_font_size_limit",GDI_SIZE_LIMIT);
    number("texture_backup_bytes",backups);number("texture_rgba_bytes",rgba);number("textures",g.textures.size());
    number("texture_references",refs);number("packed_textures",packed);number("retired_textures",g.retired_textures.size());
    size_t overlay_windows=0,overlay_bytes=(size_t)g.ov_w*g.ov_h*8;
    for(const auto *popup:popups)if(popup->overlay){++overlay_windows;overlay_bytes+=(size_t)popup->dib_w*popup->dib_h*4;}
    number("overlay_windows",overlay_windows);number("overlay_bytes",overlay_bytes);
    number("atlas_cpu_bytes",atlas);number("draw_buffer_bytes",draw_bytes);return 1;
}

/* A font file this process uses (ctx:registerFont): GDI must know it to measure it. */
int l_font_private(lua_State *L) {
    lua_pushboolean(L, AddFontResourceExW(wide(luaL_checkstring(L, 1)).c_str(), FR_PRIVATE, nullptr) > 0);
    return 1;
}

const luaL_Reg api[] = {
    {"open", l_open}, {"close", l_close}, {"alive", l_alive}, {"now", l_now}, {"wait", l_wait},
    {"renderer", l_renderer}, {"renderer_reset", l_renderer_reset}, {"renderer_preference", l_renderer_preference},
    {"set_paint_callback", l_set_paint_callback},
    {"frame_begin", l_frame_begin}, {"frame_end", l_frame_end},
    {"rect", l_rect}, {"rect_filled", l_rect_filled}, {"rect_gradient", l_rect_gradient},
    {"line", l_line}, {"circle", l_circle}, {"poly", l_poly},
    {"text", l_text}, {"text_size", l_text_size}, {"font_metrics", l_font_metrics},
    {"font_load", l_font_load}, {"font_find", l_font_find}, {"font_names", l_font_names},
    {"texture", l_texture}, {"texture_free", l_texture_free}, {"texture_retain", l_texture_retain}, {"image", l_image},
    {"memory_stats", l_memory_stats},
    {"clip_push", l_clip_push}, {"clip_pop", l_clip_pop}, {"layer", l_layer},
    {"cursor", l_cursor}, {"clipboard_get", l_clipboard_get}, {"clipboard_set", l_clipboard_set},
    {"cursor_pos", l_cursor_pos}, {"window", l_window}, {"screenshot", l_screenshot},
    {"file_dialog", l_file_dialog}, {"message_box", l_message_box},
    {"gdi_font", l_gdi_font}, {"gdi_metrics", l_gdi_metrics}, {"gdi_text_size", l_gdi_text_size},
    {"font_private", l_font_private},
    {nullptr, nullptr}};

} // namespace

/* Called first thing in main(), when this run is going to open a window. */
extern "C" void lunar_ui_prewarm(void) {
    char want[16] = "";
    GetEnvironmentVariableA("LUNAR_RENDERER", want, sizeof(want));
    if (prewarm.thread || !_stricmp(want, "warp")) return;
    prewarm.thread = CreateThread(nullptr, 0, prewarm_main, nullptr, 0, nullptr);
    if (prewarm.thread) atexit(prewarm_discard);
}

extern "C" int luaopen_lunarimgui(lua_State *L) {
    ensure_imgui();
    lua_newtable(L);
    luaL_register(L, nullptr, api);
    lua_pushboolean(L, 1); lua_setfield(L, -2, "overlay_windows");   /* window("overlay_*") */
    return 1;
}
