/* Taken from https://github.com/djpohly/dwl/issues/466 */
#define COLOR(hex)    { ((hex >> 24) & 0xFF) / 255.0f, \
                        ((hex >> 16) & 0xFF) / 255.0f, \
                        ((hex >> 8) & 0xFF) / 255.0f, \
                        (hex & 0xFF) / 255.0f }
/* appearance */
static const int sloppyfocus               = 1;  /* focus follows mouse */
static const int bypass_surface_visibility = 0;  /* 1 means idle inhibitors will disable idle tracking even if it's surface isn't visible  */
static const unsigned int borderpx         = 0;  /* border pixel of windows */
static const unsigned int snap             = 32; /* snap pixel */
/* The colours are in eight-theme.h, generated from theme/theme.toml: change
 * them there and run tools/patches theme. */
#include "eight-theme.h"
static const float rootcolor[]             = COLOR(EIGHT_ROOT);
static const float bordercolor[]           = COLOR(EIGHT_BORDER);
static const float focuscolor[]            = COLOR(EIGHT_FOCUS);
/* Fills an X11 window's new area while it is resized */
static const float resizecolor[]           = COLOR(EIGHT_RESIZE);
static const float urgentcolor[]           = COLOR(EIGHT_URGENT);
/* This conforms to the xdg-protocol. Set the alpha to zero to restore the old behavior */
static const float fullscreen_bg[]         = {0.0f, 0.0f, 0.0f, 1.0f}; /* You can also use glsl colors */

/* tagging - TAGCOUNT must be no greater than 31 */
#define TAGCOUNT (5)

/* logging */
static int log_level = WLR_ERROR;

static const Rule rules[] = {
	/* app_id             title       tags mask     isfloating   monitor */
	{ "Gimp_EXAMPLE",     NULL,       0,            1,           -1 }, /* Start on currently visible tags floating, not tiled */
	{ "eight-wallpaper", NULL,     0,            1,           -1 }, /* nsxiv wallpaper picker floats */
	{ NULL,     "Picture-in-Picture", 0,            1,           -1 }, /* LibreWolf and Firefox video windows float */
	{ "pinentry",         NULL,       0,            1,           -1 }, /* passphrase dialogs float, centred */
	{ "rmpc-cover",       NULL,       0,            1,           -1 }, /* the mini player (only the cover) floats, centred */
    /* default/example rule: can be changed but cannot be eliminated; at least one rule must exist */
};

/* layout(s) */
static const Layout layouts[] = {
	/* symbol     arrange function */
	{ "[]=",      tile },
	{ "><>",      NULL },    /* no layout function means floating behavior */
	{ "[M]",      monocle },
};

/* monitors */
/* (x=-1, y=-1) is reserved as an "autoconfigure" monitor position indicator
 * WARNING: negative values other than (-1, -1) cause problems with Xwayland clients due to
 * https://gitlab.freedesktop.org/xorg/xserver/-/issues/899 */
static const MonitorRule monrules[] = {
   /* name        mfact  nmaster scale layout       rotate/reflect                x    y
    * example of a HiDPI laptop monitor:
    { "eDP-1",    0.5f,  1,      2,    &layouts[0], WL_OUTPUT_TRANSFORM_NORMAL,   -1,  -1 }, */
	{ NULL,       0.55f, 1,      1,    &layouts[0], WL_OUTPUT_TRANSFORM_NORMAL,   -1,  -1 },
	/* default monitor rule: can be changed but cannot be eliminated; at least one monitor rule must exist */
};

/* keyboard */
static const struct xkb_rule_names xkb_rules = {
	/* can specify fields: rules, model, layout, variant, options */
	/* example:
	.options = "ctrl:nocaps",
	*/
	.options = NULL,
};

static const int repeat_rate = 40;
static const int repeat_delay = 300;

/* Trackpad */
static const int tap_to_click = 1;
static const int tap_and_drag = 1;
static const int drag_lock = 1;
static const int natural_scrolling = 0;
static const int disable_while_typing = 1;
static const int left_handed = 0;
static const int middle_button_emulation = 0;
/* You can choose between:
LIBINPUT_CONFIG_SCROLL_NO_SCROLL
LIBINPUT_CONFIG_SCROLL_2FG
LIBINPUT_CONFIG_SCROLL_EDGE
LIBINPUT_CONFIG_SCROLL_ON_BUTTON_DOWN
*/
static const enum libinput_config_scroll_method scroll_method = LIBINPUT_CONFIG_SCROLL_2FG;

/* You can choose between:
LIBINPUT_CONFIG_CLICK_METHOD_NONE
LIBINPUT_CONFIG_CLICK_METHOD_BUTTON_AREAS
LIBINPUT_CONFIG_CLICK_METHOD_CLICKFINGER
*/
static const enum libinput_config_click_method click_method = LIBINPUT_CONFIG_CLICK_METHOD_BUTTON_AREAS;

/* You can choose between:
LIBINPUT_CONFIG_SEND_EVENTS_ENABLED
LIBINPUT_CONFIG_SEND_EVENTS_DISABLED
LIBINPUT_CONFIG_SEND_EVENTS_DISABLED_ON_EXTERNAL_MOUSE
*/
static const uint32_t send_events_mode = LIBINPUT_CONFIG_SEND_EVENTS_ENABLED;

/* You can choose between:
LIBINPUT_CONFIG_ACCEL_PROFILE_FLAT
LIBINPUT_CONFIG_ACCEL_PROFILE_ADAPTIVE
*/
static const enum libinput_config_accel_profile accel_profile = LIBINPUT_CONFIG_ACCEL_PROFILE_ADAPTIVE;
static const double accel_speed = 0.0;

/* You can choose between:
LIBINPUT_CONFIG_TAP_MAP_LRM -- 1/2/3 finger tap maps to left/right/middle
LIBINPUT_CONFIG_TAP_MAP_LMR -- 1/2/3 finger tap maps to left/middle/right
*/
static const enum libinput_config_tap_button_map button_map = LIBINPUT_CONFIG_TAP_MAP_LRM;

/* If you want to use the windows key for MODKEY, use WLR_MODIFIER_LOGO */
/* Eight: the Super (Windows) key, so Alt stays with the applications. */
#define MODKEY WLR_MODIFIER_LOGO

#define TAGKEYS(KEY,TAG) \
	{ MODKEY,                    KEY,            view,            {.ui = 1 << TAG} }, \
	{ MODKEY|WLR_MODIFIER_CTRL,  KEY,            toggleview,      {.ui = 1 << TAG} }, \
	{ MODKEY|WLR_MODIFIER_SHIFT, KEY,            tag,             {.ui = 1 << TAG} }, \
	{ MODKEY|WLR_MODIFIER_CTRL|WLR_MODIFIER_SHIFT,KEY,toggletag,  {.ui = 1 << TAG} }

/* helper for spawning shell commands in the pre dwm-5.0 fashion */
#define SHCMD(cmd) { .v = (const char*[]){ "/bin/sh", "-c", cmd, NULL } }

/* commands */
static const char *termcmd[] = { "foot", NULL };
/* A new window of the focused app; dwl adds its app id (~/.local/bin/new-window). */
static const char *newwindowcmd[] = { "new-window", NULL };
/* The music player: its window's app id, then the command that opens it. */
static const char *musiccmd[] = { "rmpc", "foot", "--app-id=rmpc", "--title=Music", "rmpc", NULL };
/* The mini player: only the cover, floating (~/.local/bin/music-cover). */
static const char *covercmd[] = { "rmpc-cover", "music-cover", NULL };
static const char *menucmd[] = { "wmenu-run", "-i", NULL };

static const Key keys[] = {
	/* Eight's keys: Super plus one key (Shift: the stronger or second one),
	 * all reachable on a 60% keyboard without Fn. home/.local/bin/keys lists
	 * the same shortcuts: keep the two in step. */
	/* modifier                  key                  function          argument */
	/* Apps and menus */
	{ MODKEY,                      XKB_KEY_space,       spawn,            {.v = menucmd} },
	{ MODKEY,                      XKB_KEY_Return,      spawn,            {.v = termcmd} },
	{ MODKEY|WLR_MODIFIER_CTRL,    XKB_KEY_n,           spawnfocused,     {.v = newwindowcmd} },
	{ MODKEY|WLR_MODIFIER_CTRL,    XKB_KEY_m,           focusorspawn,     {.v = musiccmd} },
	{ MODKEY|WLR_MODIFIER_CTRL|WLR_MODIFIER_SHIFT, XKB_KEY_m, focusorspawn, {.v = covercmd} },
	{ MODKEY,                      XKB_KEY_b,           spawn,            SHCMD("gtk-launch librewolf") },
	{ MODKEY|WLR_MODIFIER_SHIFT,   XKB_KEY_b,           spawn,            SHCMD("helium-browser") },
	{ MODKEY,                      XKB_KEY_e,           spawn,            SHCMD("pcmanfm") },
	{ MODKEY,                      XKB_KEY_z,           spawn,            SHCMD("zeditor") },
	{ MODKEY,                      XKB_KEY_v,           spawn,            SHCMD("clipboard") },
	{ MODKEY|WLR_MODIFIER_SHIFT,    XKB_KEY_v,           spawn,            SHCMD("clipboard manage") },
	{ MODKEY,                      XKB_KEY_period,      spawn,            SHCMD("emoji") },
	{ MODKEY,                      XKB_KEY_p,           spawn,            SHCMD("password") },
	{ MODKEY,                      XKB_KEY_o,           spawn,            SHCMD("otp") },
	{ MODKEY,                      XKB_KEY_c,           spawn,            SHCMD("calc") },
	{ MODKEY|WLR_MODIFIER_SHIFT,   XKB_KEY_c,           spawn,            SHCMD("colorpick") },
	{ MODKEY,                      XKB_KEY_w,           spawn,            SHCMD("wallpaper") },
	{ MODKEY,                      XKB_KEY_a,           spawn,            SHCMD("audioswitch") },
	{ MODKEY|WLR_MODIFIER_SHIFT,   XKB_KEY_a,           spawn,            SHCMD("pavucontrol") },
	{ MODKEY,                      XKB_KEY_d,           spawn,            SHCMD("drives") },
	{ MODKEY,                      XKB_KEY_slash,       spawn,            SHCMD("keys") },
	/* Volume (minus, equals = plus, Shift+M mute); volume shows the level and
	 * refreshes the bar's volume block */
	{ MODKEY,                      XKB_KEY_minus,       spawn,            SHCMD("volume down") },
	{ MODKEY,                      XKB_KEY_equal,       spawn,            SHCMD("volume up") },
	{ MODKEY|WLR_MODIFIER_SHIFT,   XKB_KEY_m,           spawn,            SHCMD("volume mute") },
	/* Screenshots and recording */
	{ MODKEY|WLR_MODIFIER_SHIFT,   XKB_KEY_s,           spawn,            SHCMD("\"$HOME/.local/bin/capture\" region") },
	{ MODKEY|WLR_MODIFIER_CTRL,    XKB_KEY_s,           spawn,            SHCMD("\"$HOME/.local/bin/capture\" screen") },
	{ MODKEY|WLR_MODIFIER_SHIFT,   XKB_KEY_r,           spawn,            SHCMD("\"$HOME/.local/bin/record\"") },
	/* Windows */
	{ MODKEY|WLR_MODIFIER_SHIFT,   XKB_KEY_q,           killclient,       {0} },
	{ MODKEY,                      XKB_KEY_j,           focusstack,       {.i = +1} },
	{ MODKEY,                      XKB_KEY_k,           focusstack,       {.i = -1} },
	{ MODKEY|WLR_MODIFIER_SHIFT,   XKB_KEY_j,           movestack,        {.i = +1} },
	{ MODKEY|WLR_MODIFIER_SHIFT,   XKB_KEY_k,           movestack,        {.i = -1} },
	{ MODKEY|WLR_MODIFIER_SHIFT,   XKB_KEY_Return,      zoom,             {0} },
	{ MODKEY,                      XKB_KEY_bracketleft, setmfact,         {.f = -0.05f} },
	{ MODKEY,                      XKB_KEY_bracketright, setmfact,         {.f = +0.05f} },
	{ MODKEY,                      XKB_KEY_i,           incnmaster,       {.i = +1} },
	{ MODKEY|WLR_MODIFIER_SHIFT,   XKB_KEY_i,           incnmaster,       {.i = -1} },
	{ MODKEY,                      XKB_KEY_f,           togglefullscreen, {0} },
	{ MODKEY,                      XKB_KEY_t,           setlayout,        {.v = &layouts[0]} },
	{ MODKEY,                      XKB_KEY_m,           setlayout,        {.v = &layouts[2]} },
	{ MODKEY|WLR_MODIFIER_SHIFT,   XKB_KEY_space,       togglefloating,   {0} },
	{ MODKEY|WLR_MODIFIER_SHIFT,   XKB_KEY_t,           togglealwaysontop, {0} },
	{ MODKEY,                      XKB_KEY_s,           togglesticky,     {0} },
	/* Tags (TAGKEYS: Super, Shift moves the window, Ctrl also shows) and monitors */
	{ MODKEY,                      XKB_KEY_Tab,         view,             {0} },
	{ MODKEY,                      XKB_KEY_0,           view,             {.ui = ~0} },
	{ MODKEY|WLR_MODIFIER_SHIFT,   XKB_KEY_0,           tag,              {.ui = ~0} },
	{ MODKEY,                      XKB_KEY_comma,       focusmon,         {.i = WLR_DIRECTION_RIGHT} },
	{ MODKEY|WLR_MODIFIER_SHIFT,   XKB_KEY_comma,       tagmon,           {.i = WLR_DIRECTION_RIGHT} },
	TAGKEYS(                     XKB_KEY_1,           0),
	TAGKEYS(                     XKB_KEY_2,           1),
	TAGKEYS(                     XKB_KEY_3,           2),
	TAGKEYS(                     XKB_KEY_4,           3),
	TAGKEYS(                     XKB_KEY_5,           4),
	/* System */
	{ MODKEY,                      XKB_KEY_l,           spawn,            SHCMD("voidlock") },
	{ MODKEY,                      XKB_KEY_x,           spawn,            SHCMD("powermenu") },
	{ MODKEY,                      XKB_KEY_n,           spawn,            SHCMD("makoctl dismiss --all") },
	{ MODKEY|WLR_MODIFIER_SHIFT,    XKB_KEY_n,           spawn,            SHCMD("makoctl restore") },
	/* Keys a full-size keyboard has: Print, volume and media keys */
	{ 0,                         XKB_KEY_Print,       spawn, SHCMD("\"$HOME/.local/bin/capture\" screen") },
	{ WLR_MODIFIER_SHIFT,        XKB_KEY_Print,       spawn, SHCMD("\"$HOME/.local/bin/capture\" region") },
	{ WLR_MODIFIER_CTRL,         XKB_KEY_Print,       spawn, SHCMD("\"$HOME/.local/bin/record\"") },
	{ 0, XKB_KEY_XF86AudioRaiseVolume, spawn, SHCMD("volume up") },
	{ 0, XKB_KEY_XF86AudioLowerVolume, spawn, SHCMD("volume down") },
	{ 0, XKB_KEY_XF86AudioMute,        spawn, SHCMD("volume mute") },
	{ 0, XKB_KEY_XF86AudioMicMute,     spawn, SHCMD("volume mic") },
	{ 0, XKB_KEY_XF86AudioPlay,        spawn, SHCMD("playerctl play-pause") },
	{ 0, XKB_KEY_XF86AudioPause,       spawn, SHCMD("playerctl play-pause") },
	{ 0, XKB_KEY_XF86AudioNext,        spawn, SHCMD("playerctl next") },
	{ 0, XKB_KEY_XF86AudioPrev,        spawn, SHCMD("playerctl previous") },
	{ 0, XKB_KEY_XF86AudioStop,        spawn, SHCMD("playerctl stop") },

	/* Ctrl-Alt-Backspace and Ctrl-Alt-Fx used to be handled by X server */
	{ WLR_MODIFIER_CTRL|WLR_MODIFIER_ALT,XKB_KEY_BackSpace, quit, {0} },
	/* Ctrl-Alt-Fx is used to switch to another VT, if you don't know what a VT is
	 * do not remove them.
	 */
#define CHVT(n) { WLR_MODIFIER_CTRL|WLR_MODIFIER_ALT,XKB_KEY_F##n, chvt, {.ui = (n)} }
	CHVT(1), CHVT(2), CHVT(3), CHVT(4), CHVT(5), CHVT(6),
	CHVT(7), CHVT(8), CHVT(9), CHVT(10), CHVT(11), CHVT(12),
};

static const Button buttons[] = {
	{ MODKEY, BTN_LEFT,   moveresize,     {.ui = CurMove} },
	{ MODKEY, BTN_MIDDLE, togglefloating, {0} },
	{ MODKEY, BTN_RIGHT,  moveresize,     {.ui = CurResize} },
};

static const Axis axes[] = {
	{ MODKEY, AxisUp,   spawn, SHCMD("volume up") },
	{ MODKEY, AxisDown, spawn, SHCMD("volume down") },
};
