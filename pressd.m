#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <IOKit/IOKitLib.h>
#import <ctype.h>
#import <errno.h>
#import <fcntl.h>
#import <os/lock.h>
#import <signal.h>
#import <spawn.h>
#import <stdarg.h>
#import <stdbool.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <sys/time.h>
#import <time.h>
#import <unistd.h>

extern char **environ;

static const int64_t kSynthTag = 0x5052455353440001LL;
static const uint64_t kSwallowWindowNs = 400000000ULL;
static const CGEventField kGestureHIDTypeField = (CGEventField)110;
static const int64_t kHIDTypeForce = 32;

// Logging (inode-deduped, lock-free debug flag)
static volatile bool g_debug = false;
static os_unfair_lock g_logLock = OS_UNFAIR_LOCK_INIT;
static int g_logFd = -1;
static bool g_stdoutIsLog = false, g_stdoutIsTTY = false;

#ifndef PRESSD_TESTING
static void log_open(void) {
    g_stdoutIsTTY = isatty(STDOUT_FILENO) != 0;
    const char *home = getenv("HOME");
    if (!home) return;
    char dir[PATH_MAX], path[PATH_MAX];
    snprintf(dir, sizeof(dir), "%s/Library/Logs", home);
    mkdir(dir, 0755);
    snprintf(path, sizeof(path), "%s/pressd.log", dir);
    int fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) return;
    struct stat a, b;
    if (fstat(STDOUT_FILENO, &a) == 0 && fstat(fd, &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino) {
        int fl = fcntl(STDOUT_FILENO, F_GETFL);
        if (fl >= 0) fcntl(STDOUT_FILENO, F_SETFL, fl | O_APPEND);
        g_stdoutIsLog = true;
        close(fd);
    } else {
        g_logFd = fd;
    }
}

static void write_all(int fd, const char *p, size_t n) {
    while (n > 0) {
        ssize_t w = write(fd, p, n);
        if (w > 0) { p += w; n -= (size_t)w; }
        else if (w < 0 && errno == EINTR) continue;
        else break;
    }
}

static void log_msg(const char *lvl, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
static void log_msg(const char *lvl, const char *fmt, ...) {
    struct timeval tv; gettimeofday(&tv, NULL);
    struct tm t; localtime_r(&tv.tv_sec, &t);
    char buf[768];
    int p = snprintf(buf, sizeof(buf), "%04d-%02d-%02d %02d:%02d:%02d.%03d [%s] ",
                     t.tm_year + 1900, t.tm_mon + 1, t.tm_mday, t.tm_hour, t.tm_min, t.tm_sec, (int)(tv.tv_usec / 1000), lvl);
    va_list ap; va_start(ap, fmt);
    int m = vsnprintf(buf + p, sizeof(buf) - (size_t)p - 1, fmt, ap);
    va_end(ap);
    size_t len = (size_t)p + (m > 0 ? (size_t)m : 0);
    if (len >= sizeof(buf) - 1) len = sizeof(buf) - 2;
    buf[len++] = '\n';
    os_unfair_lock_lock(&g_logLock);
    if (g_stdoutIsLog) write_all(STDOUT_FILENO, buf, len);
    else {
        if (g_logFd >= 0) write_all(g_logFd, buf, len);
        if (g_stdoutIsTTY) write_all(STDOUT_FILENO, buf, len);
    }
    os_unfair_lock_unlock(&g_logLock);
}
#define LOGI(...) log_msg("INFO", __VA_ARGS__)
#define LOGW(...) log_msg("WARN", __VA_ARGS__)
#define LOGE(...) log_msg("ERROR", __VA_ARGS__)
#define LOGD(...) do { if (__builtin_expect(g_debug, 0)) log_msg("DEBUG", __VA_ARGS__); } while (0)
#endif

// Compact key combo & media key lookup tables
typedef struct { const char *name; uint64_t flag; uint8_t code; const char *canon; } ModSpec;
typedef struct { const char *name; uint8_t code; } KeySpec;

static const uint8_t kAlpha[26] = {0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6};
static const uint8_t kDigit[10] = {29,18,19,20,21,23,22,26,28,25};
static const uint8_t kFKey[20]  = {122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90};

static const ModSpec kMods[] = {
    {"cmd", kCGEventFlagMaskCommand, kVK_Command, "cmd"}, {"command", kCGEventFlagMaskCommand, kVK_Command, "cmd"},
    {"super", kCGEventFlagMaskCommand, kVK_Command, "cmd"}, {"meta", kCGEventFlagMaskCommand, kVK_Command, "cmd"},
    {"\xe2\x8c\x98", kCGEventFlagMaskCommand, kVK_Command, "cmd"},
    {"rcmd", kCGEventFlagMaskCommand, kVK_RightCommand, "rcmd"}, {"rightcmd", kCGEventFlagMaskCommand, kVK_RightCommand, "rcmd"},
    {"rightcommand", kCGEventFlagMaskCommand, kVK_RightCommand, "rcmd"},
    {"shift", kCGEventFlagMaskShift, kVK_Shift, "shift"}, {"\xe2\x87\xa7", kCGEventFlagMaskShift, kVK_Shift, "shift"},
    {"rshift", kCGEventFlagMaskShift, kVK_RightShift, "rshift"}, {"rightshift", kCGEventFlagMaskShift, kVK_RightShift, "rshift"},
    {"ctrl", kCGEventFlagMaskControl, kVK_Control, "ctrl"}, {"control", kCGEventFlagMaskControl, kVK_Control, "ctrl"},
    {"ctl", kCGEventFlagMaskControl, kVK_Control, "ctrl"}, {"\xe2\x8c\x83", kCGEventFlagMaskControl, kVK_Control, "ctrl"},
    {"rctrl", kCGEventFlagMaskControl, kVK_RightControl, "rctrl"}, {"rightctrl", kCGEventFlagMaskControl, kVK_RightControl, "rctrl"},
    {"rightcontrol", kCGEventFlagMaskControl, kVK_RightControl, "rctrl"},
    {"opt", kCGEventFlagMaskAlternate, kVK_Option, "opt"}, {"option", kCGEventFlagMaskAlternate, kVK_Option, "opt"},
    {"alt", kCGEventFlagMaskAlternate, kVK_Option, "opt"}, {"\xe2\x8c\xa5", kCGEventFlagMaskAlternate, kVK_Option, "opt"},
    {"ropt", kCGEventFlagMaskAlternate, kVK_RightOption, "ropt"}, {"ralt", kCGEventFlagMaskAlternate, kVK_RightOption, "ropt"},
    {"rightopt", kCGEventFlagMaskAlternate, kVK_RightOption, "ropt"}, {"rightoption", kCGEventFlagMaskAlternate, kVK_RightOption, "ropt"},
    {"rightalt", kCGEventFlagMaskAlternate, kVK_RightOption, "ropt"},
    {"fn", kCGEventFlagMaskSecondaryFn, kVK_Function, "fn"}, {"function", kCGEventFlagMaskSecondaryFn, kVK_Function, "fn"},
    {"globe", kCGEventFlagMaskSecondaryFn, kVK_Function, "fn"},
    {"caps", kCGEventFlagMaskAlphaShift, kVK_CapsLock, "capslock"}, {"capslock", kCGEventFlagMaskAlphaShift, kVK_CapsLock, "capslock"},
};

static const KeySpec kSpecialKeys[] = {
    {"-", kVK_ANSI_Minus}, {"minus", kVK_ANSI_Minus}, {"hyphen", kVK_ANSI_Minus},
    {"=", kVK_ANSI_Equal}, {"equal", kVK_ANSI_Equal}, {"equals", kVK_ANSI_Equal}, {"plus", kVK_ANSI_Equal},
    {"[", kVK_ANSI_LeftBracket}, {"leftbracket", kVK_ANSI_LeftBracket}, {"lbracket", kVK_ANSI_LeftBracket},
    {"]", kVK_ANSI_RightBracket}, {"rightbracket", kVK_ANSI_RightBracket}, {"rbracket", kVK_ANSI_RightBracket},
    {"\\", kVK_ANSI_Backslash}, {"backslash", kVK_ANSI_Backslash}, {";", kVK_ANSI_Semicolon}, {"semicolon", kVK_ANSI_Semicolon},
    {"'", kVK_ANSI_Quote}, {"quote", kVK_ANSI_Quote}, {",", kVK_ANSI_Comma}, {"comma", kVK_ANSI_Comma},
    {".", kVK_ANSI_Period}, {"period", kVK_ANSI_Period}, {"dot", kVK_ANSI_Period}, {"/", kVK_ANSI_Slash}, {"slash", kVK_ANSI_Slash},
    {"`", kVK_ANSI_Grave}, {"grave", kVK_ANSI_Grave}, {"backtick", kVK_ANSI_Grave},
    {"space", kVK_Space}, {"spacebar", kVK_Space}, {"return", kVK_Return}, {"enter", kVK_Return}, {"kp_enter", kVK_ANSI_KeypadEnter},
    {"tab", kVK_Tab}, {"delete", kVK_Delete}, {"backspace", kVK_Delete},
    {"forwarddelete", kVK_ForwardDelete}, {"fwddelete", kVK_ForwardDelete}, {"del", kVK_ForwardDelete},
    {"esc", kVK_Escape}, {"escape", kVK_Escape}, {"home", kVK_Home}, {"end", kVK_End},
    {"pageup", kVK_PageUp}, {"pgup", kVK_PageUp}, {"pagedown", kVK_PageDown}, {"pgdn", kVK_PageDown},
    {"left", kVK_LeftArrow}, {"leftarrow", kVK_LeftArrow}, {"right", kVK_RightArrow}, {"rightarrow", kVK_RightArrow},
    {"down", kVK_DownArrow}, {"downarrow", kVK_DownArrow}, {"up", kVK_UpArrow}, {"uparrow", kVK_UpArrow}, {"help", kVK_Help},
};

static const KeySpec kMediaKeys[] = {
    {"play", 20}, {"next", 21}, {"previous", 22}, {"fast", 23}, {"rewind", 24},
    {"mute", 7}, {"sound_up", 0}, {"sound_down", 1}, {"brightness_up", 2}, {"brightness_down", 3},
};

typedef struct { CGKeyCode keyCode; CGEventFlags flags; bool modOnly; char desc[64]; } KeyCombo;

static int lookup_key(const char *t) {
    if (t[0] && !t[1]) {
        if (t[0] >= 'a' && t[0] <= 'z') return kAlpha[t[0] - 'a'];
        if (t[0] >= '0' && t[0] <= '9') return kDigit[t[0] - '0'];
    }
    if (t[0] == 'f' && isdigit((unsigned char)t[1])) {
        char *e = NULL; long n = strtol(t + 1, &e, 10);
        if (e && !*e && n >= 1 && n <= 20) return kFKey[n - 1];
    }
    for (size_t i = 0; i < sizeof(kSpecialKeys) / sizeof(kSpecialKeys[0]); i++)
        if (strcmp(t, kSpecialKeys[i].name) == 0) return kSpecialKeys[i].code;
    return -1;
}

static bool parse_key_combo(const char *raw, KeyCombo *out) {
    if (!raw || !*raw) return false;
    char buf[128];
    if (strlcpy(buf, raw, sizeof(buf)) >= sizeof(buf)) return false;
    char *s = buf; while (*s && isspace((unsigned char)*s)) s++;
    char *e = s + strlen(s); while (e > s && isspace((unsigned char)e[-1])) *--e = '\0';
    if (!*s) return false;

    CGEventFlags flags = 0;
    const ModSpec *lastMod = NULL;
    int primary = -1;
    const char *primaryName = NULL;
    char desc[64] = {0}; size_t dlen = 0;

    for (char *p = s;;) {
        char *plus = strchr(p, '+');
        if (plus) *plus = '\0';
        char *tok = p; while (*tok && isspace((unsigned char)*tok)) tok++;
        char *te = tok + strlen(tok); while (te > tok && isspace((unsigned char)te[-1])) *--te = '\0';
        if (!*tok) return false;
        for (char *c = tok; *c; c++) *c = (char)tolower((unsigned char)*c);

        const ModSpec *m = NULL;
        for (size_t i = 0; i < sizeof(kMods) / sizeof(kMods[0]); i++)
            if (strcmp(tok, kMods[i].name) == 0) { m = &kMods[i]; break; }
        if (m) {
            if (!(flags & m->flag)) dlen += (size_t)snprintf(desc + dlen, sizeof(desc) - dlen, "%s%s", dlen ? "+" : "", m->canon);
            flags |= m->flag; lastMod = m;
        } else {
            int kc = lookup_key(tok);
            if (kc < 0 || primary >= 0) return false;
            primary = kc; primaryName = tok;
        }
        if (!plus) break;
        p = plus + 1;
    }

    if (primary >= 0) {
        snprintf(desc + dlen, sizeof(desc) - dlen, "%s%s", dlen ? "+" : "", primaryName);
        *out = (KeyCombo){ (CGKeyCode)primary, flags, false, {0} };
    } else if (lastMod) {
        *out = (KeyCombo){ lastMod->code, flags, true, {0} };
    } else return false;
    strlcpy(out->desc, desc, sizeof(out->desc));
    return true;
}

// Config + pre-hashed O(1)-ish per-app rule lookup (zero allocations on hot path)
typedef enum { ACT_MIDDLE_CLICK, ACT_KEY_COMBO, ACT_SHELL, ACT_APP, ACT_FN_TAP, ACT_MEDIA_KEY, ACT_NONE } ActionKind;
typedef struct { ActionKind kind; KeyCombo combo; int delayMs; int32_t nxKey; char *s1, *s2; } Action;
typedef struct { uint64_t hash; char *lower, *orig; Action act; } AppRule;
typedef struct {
    bool enabled, debug, swallow, showMenuBar;
    uint32_t pressureRawType; int forceStage;
    Action defAct; AppRule *rules; size_t ruleCount;
} PressdConfig;

static inline uint64_t fnv1a_lower(const char *s, char *out, size_t cap) {
    uint64_t h = 14695981039346656037ULL; size_t i = 0;
    for (; *s; s++) {
        unsigned char c = (unsigned char)tolower((unsigned char)*s);
        h = (h ^ c) * 1099511628211ULL;
        if (out && i + 1 < cap) out[i++] = (char)c;
    }
    if (out && cap) out[i] = '\0';
    return h;
}

static void action_free(Action *a) { free(a->s1); free(a->s2); memset(a, 0, sizeof(*a)); }
static void config_free(PressdConfig *c) {
    if (!c) return;
    action_free(&c->defAct);
    for (size_t i = 0; i < c->ruleCount; i++) { free(c->rules[i].lower); free(c->rules[i].orig); action_free(&c->rules[i].act); }
    free(c->rules); free(c);
}

static PressdConfig *config_default(void) {
    PressdConfig *c = calloc(1, sizeof(*c));
    c->enabled = c->swallow = c->showMenuBar = true;
    c->pressureRawType = 29; c->forceStage = 2; c->defAct.kind = ACT_MIDDLE_CLICK;
    return c;
}

static bool strict_bool(id v, bool *o) {
    if (![v isKindOfClass:[NSNumber class]] || CFGetTypeID((__bridge CFTypeRef)v) != CFBooleanGetTypeID()) return false;
    *o = [v boolValue]; return true;
}
static bool strict_int(id v, int *o) {
    if (![v isKindOfClass:[NSNumber class]] || CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID()) return false;
    double d = [v doubleValue]; if (!isfinite(d) || floor(d) != d) return false;
    *o = (int)d; return true;
}
static const char *trim_cstr(id v, char *buf, size_t cap) {
    if (![v isKindOfClass:[NSString class]]) return NULL;
    const char *u = [(NSString *)v UTF8String];
    if (!u) return NULL;
    while (*u && isspace((unsigned char)*u)) u++;
    size_t n = strlen(u);
    while (n > 0 && isspace((unsigned char)u[n - 1])) n--;
    if (!n || n >= cap) return NULL;
    memcpy(buf, u, n); buf[n] = '\0';
    return buf;
}

static bool parse_action(id obj, Action *o) {
    memset(o, 0, sizeof(*o));
    if (![obj isKindOfClass:[NSDictionary class]]) return false;
    NSDictionary *d = obj;
    char t[32], tmp[512];
    if (!trim_cstr(d[@"type"], t, sizeof(t))) return false;
    for (char *c = t; *c; c++) *c = (char)tolower((unsigned char)*c);

    if (!strcmp(t, "middle_click")) { o->kind = ACT_MIDDLE_CLICK; return true; }
    if (!strcmp(t, "none"))         { o->kind = ACT_NONE; return true; }
    if (!strcmp(t, "key_combo")) {
        if (![d[@"keys"] isKindOfClass:[NSString class]]) return false;
        const char *k = [d[@"keys"] UTF8String];
        if (!parse_key_combo(k, &o->combo)) return false;
        o->kind = ACT_KEY_COMBO; o->s1 = strdup(k); return true;
    }
    if (!strcmp(t, "shell")) {
        if (!trim_cstr(d[@"command"], tmp, sizeof(tmp))) return false;
        o->kind = ACT_SHELL; o->s1 = strdup([d[@"command"] UTF8String]); return true;
    }
    if (!strcmp(t, "app")) {
        char bid[256] = {0}, nm[256] = {0}, gen[256] = {0};
        trim_cstr(d[@"bundle_id"], bid, sizeof(bid));
        trim_cstr(d[@"name"], nm, sizeof(nm));
        if (trim_cstr(d[@"app"], gen, sizeof(gen))) {
            if (strchr(gen, '.')) { if (!bid[0]) strlcpy(bid, gen, sizeof(bid)); }
            else if (!nm[0]) strlcpy(nm, gen, sizeof(nm));
        }
        if (!bid[0] && !nm[0]) return false;
        o->kind = ACT_APP;
        if (bid[0]) o->s1 = strdup(bid);
        if (nm[0])  o->s2 = strdup(nm);
        return true;
    }
    if (!strcmp(t, "fn_tap")) {
        int ms = 30;
        if (d[@"delay_ms"] && (!strict_int(d[@"delay_ms"], &ms) || ms < 1 || ms > 2000)) return false;
        o->kind = ACT_FN_TAP; o->delayMs = ms; return true;
    }
    if (!strcmp(t, "media_key")) {
        char mk[32] = "play";
        if (d[@"key"]) {
            if (!trim_cstr(d[@"key"], mk, sizeof(mk))) return false;
            for (char *c = mk; *c; c++) *c = (char)tolower((unsigned char)*c);
        }
        for (size_t i = 0; i < sizeof(kMediaKeys) / sizeof(kMediaKeys[0]); i++) {
            if (!strcmp(mk, kMediaKeys[i].name)) {
                o->kind = ACT_MEDIA_KEY; o->nxKey = kMediaKeys[i].code; o->s1 = strdup(kMediaKeys[i].name); return true;
            }
        }
        return false;
    }
    return false;
}

static PressdConfig *config_parse(NSData *data) {
    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![root isKindOfClass:[NSDictionary class]]) return NULL;
    NSDictionary *d = root;
    PressdConfig *c = config_default();
    int iv = 0;
    if (d[@"enabled"] && !strict_bool(d[@"enabled"], &c->enabled)) goto fail;
    if (d[@"debug"] && !strict_bool(d[@"debug"], &c->debug)) goto fail;
    if (d[@"show_menu_bar"] && !strict_bool(d[@"show_menu_bar"], &c->showMenuBar)) goto fail;
    if (d[@"swallow_force_click"] && !strict_bool(d[@"swallow_force_click"], &c->swallow)) goto fail;
    if (d[@"pressure_raw_type"]) { if (!strict_int(d[@"pressure_raw_type"], &iv) || iv < 1 || iv > 63) goto fail; c->pressureRawType = (uint32_t)iv; }
    if (d[@"force_stage"])       { if (!strict_int(d[@"force_stage"], &iv) || iv < 1 || iv > 2) goto fail; c->forceStage = iv; }
    if (d[@"default_action"] && !parse_action(d[@"default_action"], &c->defAct)) goto fail;
    if (d[@"per_app"]) {
        if (![d[@"per_app"] isKindOfClass:[NSDictionary class]]) goto fail;
        NSDictionary *pa = d[@"per_app"];
        c->rules = calloc(pa.count, sizeof(AppRule));
        for (id key in pa) {
            char kb[256];
            if (!trim_cstr(key, kb, sizeof(kb))) goto fail;
            AppRule *r = &c->rules[c->ruleCount];
            if (!parse_action(pa[key], &r->act)) goto fail;
            size_t n = strlen(kb) + 1;
            r->orig = strdup(kb); r->lower = malloc(n);
            r->hash = fnv1a_lower(kb, r->lower, n);
            c->ruleCount++;
        }
    }
    return c;
fail:
    config_free(c); return NULL;
}

static inline const Action *config_resolve(const PressdConfig *c, uint64_t h, const char *lower, const char **matched) {
    if (lower && *lower) {
        for (size_t i = 0; i < c->ruleCount; i++) {
            if (c->rules[i].hash == h && strcmp(c->rules[i].lower, lower) == 0) {
                if (matched) *matched = c->rules[i].orig;
                return &c->rules[i].act;
            }
        }
    }
    if (matched) *matched = NULL;
    return &c->defAct;
}

static NSDictionary *action_to_dict(const Action *a) {
    switch (a->kind) {
        case ACT_MIDDLE_CLICK: return @{@"type": @"middle_click"};
        case ACT_KEY_COMBO:    return @{@"type": @"key_combo", @"keys": @(a->s1 ?: "")};
        case ACT_SHELL:        return @{@"type": @"shell", @"command": @(a->s1 ?: "")};
        case ACT_FN_TAP:       return a->delayMs == 30 ? @{@"type": @"fn_tap"} : @{@"type": @"fn_tap", @"delay_ms": @(a->delayMs)};
        case ACT_MEDIA_KEY:    return (!a->s1 || !strcmp(a->s1, "play")) ? @{@"type": @"media_key"} : @{@"type": @"media_key", @"key": @(a->s1)};
        case ACT_NONE:         return @{@"type": @"none"};
        case ACT_APP:          return a->s1 && a->s2 ? @{@"type": @"app", @"bundle_id": @(a->s1), @"name": @(a->s2)}
                                     : a->s1 ? @{@"type": @"app", @"bundle_id": @(a->s1)} : @{@"type": @"app", @"name": @(a->s2 ?: "")};
    }
}

static NSData *config_serialize(const PressdConfig *c) {
    NSMutableDictionary *pa = [NSMutableDictionary dictionaryWithCapacity:c->ruleCount];
    for (size_t i = 0; i < c->ruleCount; i++) pa[@(c->rules[i].orig)] = action_to_dict(&c->rules[i].act);
    NSData *d = [NSJSONSerialization dataWithJSONObject:@{
        @"enabled": @(c->enabled), @"debug": @(c->debug), @"show_menu_bar": @(c->showMenuBar),
        @"pressure_raw_type": @(c->pressureRawType), @"force_stage": @(c->forceStage),
        @"swallow_force_click": @(c->swallow), @"default_action": action_to_dict(&c->defAct), @"per_app": pa
    } options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    if (!d) return nil;
    NSMutableData *out = [d mutableCopy]; [out appendBytes:"\n" length:1]; return out;
}

// Zero-allocation Force Click state machine (ev: 0=down, 1=up, 2=pressure, 3=drag)
enum { SM_SWALLOW = 1, SM_FIRE = 2, SM_WARN = 4, SM_CANCEL = 8 };
typedef struct { bool enabled, swallow, down, fired, active, everP, warned; int forceStage; uint64_t atNs, winNs; } StateMachine;

static inline void sm_reset(StateMachine *s) { s->down = s->fired = s->active = false; s->atNs = 0; }
static inline uint32_t sm_step(StateMachine *s, int ev, int stage, uint64_t now) {
    if (__builtin_expect(!s->enabled, 0)) { sm_reset(s); return 0; }
    if (s->active && !s->down && (now - s->atNs) > s->winNs) { s->active = false; s->atNs = 0; }
    if (ev == 0) { if (s->active) return s->swallow ? SM_SWALLOW : 0; s->down = true; s->fired = false; return 0; }
    if (ev == 3) { return ((s->active || s->fired) && s->swallow) ? SM_SWALLOW : 0; }
    if (ev == 1) {
        bool was = s->active || s->fired, had = s->down; sm_reset(s);
        uint32_t r = (was && s->swallow) ? SM_SWALLOW : 0;
        if (had && !s->everP && !s->warned) { s->warned = true; r |= SM_WARN; }
        return r;
    }
    s->everP = true;
    if (s->down && stage >= s->forceStage) {
        if (!s->fired) {
            s->fired = s->active = true; s->atNs = now;
            return SM_FIRE | (s->swallow ? (SM_SWALLOW | SM_CANCEL) : 0);
        }
        return ((s->active || s->fired) && s->swallow) ? SM_SWALLOW : 0;
    }
    return (s->active && stage >= s->forceStage && s->swallow) ? SM_SWALLOW : 0;
}

#ifndef PRESSD_TESTING

static PressdConfig *g_cfg = NULL;
static StateMachine g_sm = { .enabled = true, .swallow = true, .forceStage = 2, .winNs = kSwallowWindowNs };
static CFMachPortRef g_tap = NULL;
static CFRunLoopSourceRef g_tapSrc = NULL;
static uint32_t g_tapRaw = 29;
static int g_tapMode = 0;
static dispatch_source_t g_permTimer = NULL, g_fWatch = NULL, g_dWatch = NULL, g_sigSrc[2] = {NULL, NULL};
static dispatch_block_t g_debounce = nil;
static dispatch_queue_t g_actQ = nil, g_watchQ = nil;
static char g_cfgPath[PATH_MAX], g_frontLower[256] = {0};
static uint64_t g_frontHash = 0, g_selfWriteNs = 0;
static pid_t g_frontPid = 0;
static CGEventRef g_lastDown = NULL;
static NSData *g_selfWrite = nil;

static void update_front(NSRunningApplication *app) {
    g_frontPid = app ? app.processIdentifier : 0;
    const char *b = app.bundleIdentifier.UTF8String;
    if (b && *b) g_frontHash = fnv1a_lower(b, g_frontLower, sizeof(g_frontLower));
    else { g_frontLower[0] = '\0'; g_frontHash = 0; }
}

static inline void tag_ev(CGEventRef e) { CGEventSetIntegerValueField(e, kCGEventSourceUserData, kSynthTag); }

static void cancel_pending_mousedown(void) {
    if (!g_lastDown) return;
    pid_t pid = (pid_t)CGEventGetIntegerValueField(g_lastDown, kCGEventTargetUnixProcessID);
    if (pid <= 0) pid = g_frontPid;
    if (pid > 0) {
        CGEventRef up = CGEventCreateCopy(g_lastDown);
        if (up) {
            CGEventSetType(up, kCGEventLeftMouseUp);
            CGEventSetLocation(up, CGPointMake(-10000.0, -10000.0));
            CGEventSetIntegerValueField(up, kCGMouseEventClickState, 0);
            CGEventSetTimestamp(up, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
            tag_ev(up);
            CGEventPostToPid(pid, up);
            CFRelease(up);
            LOGD("cancelled pending leftMouseDown for pid=%d", pid);
        }
    }
    CFRelease(g_lastDown);
    g_lastDown = NULL;
}


static void post_key_pair(CGKeyCode kc, CGEventFlags downFlags, CGEventFlags upFlags, useconds_t delayUs) {
    CGEventSourceRef src = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
    CGEventRef dn = CGEventCreateKeyboardEvent(src, kc, true), up = CGEventCreateKeyboardEvent(src, kc, false);
    if (dn && up) {
        CGEventSetFlags(dn, downFlags); CGEventSetFlags(up, upFlags);
        tag_ev(dn); tag_ev(up);
        CGEventPost(kCGSessionEventTap, dn); usleep(delayUs); CGEventPost(kCGSessionEventTap, up);
    }
    if (dn) CFRelease(dn); if (up) CFRelease(up); if (src) CFRelease(src);
}

static void exec_action(Action a, CGPoint loc) {
    switch (a.kind) {
        case ACT_MIDDLE_CLICK: {
            CGEventRef cur = CGEventCreate(NULL); CGPoint p = cur ? CGEventGetLocation(cur) : loc; if (cur) CFRelease(cur);
            CGEventSourceRef src = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
            CGEventRef dn = CGEventCreateMouseEvent(src, kCGEventOtherMouseDown, p, kCGMouseButtonCenter);
            CGEventRef up = CGEventCreateMouseEvent(src, kCGEventOtherMouseUp, p, kCGMouseButtonCenter);
            if (dn && up) {
                CGEventSetIntegerValueField(dn, kCGMouseEventClickState, 1); CGEventSetIntegerValueField(up, kCGMouseEventClickState, 1);
                tag_ev(dn); tag_ev(up); CGEventPost(kCGSessionEventTap, dn); usleep(45000); CGEventPost(kCGSessionEventTap, up);
            }
            if (dn) CFRelease(dn); if (up) CFRelease(up); if (src) CFRelease(src);
            break;
        }
        case ACT_KEY_COMBO: post_key_pair(a.combo.keyCode, a.combo.flags, a.combo.modOnly ? 0 : a.combo.flags, a.combo.modOnly ? 25000 : 15000); break;
        case ACT_FN_TAP:    post_key_pair(kVK_Function, kCGEventFlagMaskSecondaryFn, 0, (useconds_t)a.delayMs * 1000U); break;
        case ACT_MEDIA_KEY:
            for (int i = 0; i < 2; i++) {
                NSEvent *ev = [NSEvent otherEventWithType:NSEventTypeSystemDefined location:NSZeroPoint modifierFlags:0
                                                timestamp:0 windowNumber:0 context:nil subtype:8
                                                    data1:((NSInteger)a.nxKey << 16) | (i ? 0xB00 : 0xA00) data2:-1];
                if (ev.CGEvent) { tag_ev(ev.CGEvent); CGEventPost(kCGHIDEventTap, ev.CGEvent); }
                if (!i) usleep(10000);
            }
            break;
        case ACT_SHELL:
            if (a.s1) {
                posix_spawn_file_actions_t fa; posix_spawn_file_actions_init(&fa);
                int fd = g_debug ? (g_stdoutIsLog ? STDOUT_FILENO : g_logFd) : -1;
                if (fd >= 0) { posix_spawn_file_actions_adddup2(&fa, fd, 1); posix_spawn_file_actions_adddup2(&fa, fd, 2); }
                else { posix_spawn_file_actions_addopen(&fa, 1, "/dev/null", O_WRONLY, 0); posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0); }
                char *av[] = {"/bin/sh", "-c", a.s1, NULL}; pid_t pid;
                if (posix_spawn(&pid, "/bin/sh", &fa, NULL, av, environ) != 0) LOGE("shell spawn failed");
                posix_spawn_file_actions_destroy(&fa);
            }
            break;
        case ACT_APP: {
            NSWorkspace *ws = NSWorkspace.sharedWorkspace;
            NSString *bid = a.s1 ? @(a.s1) : nil, *nm = a.s2 ? @(a.s2) : nil;
            for (NSRunningApplication *r in ws.runningApplications) {
                if ((bid && r.bundleIdentifier && ![r.bundleIdentifier caseInsensitiveCompare:bid]) ||
                    (nm && r.localizedName && ![r.localizedName caseInsensitiveCompare:nm])) {
                    dispatch_async(dispatch_get_main_queue(), ^{ [r activateWithOptions:0]; });
                    goto done;
                }
            }
            char *av[] = {"/usr/bin/open", bid ? "-b" : "-a", bid ? a.s1 : a.s2, NULL}; pid_t pid;
            posix_spawn(&pid, "/usr/bin/open", NULL, NULL, av, environ);
            break;
        }
        case ACT_NONE: break;
    }
done:
    action_free(&a);
}

static CGEventRef tap_cb(CGEventTapProxy proxy, CGEventType type, CGEventRef ev, void *ctx) {
    (void)proxy; (void)ctx;
    if (__builtin_expect(type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput, 0)) {
        if (g_tap) CGEventTapEnable(g_tap, true);
        sm_reset(&g_sm); return ev;
    }
    if (__builtin_expect(CGEventGetIntegerValueField(ev, kCGEventSourceUserData) == kSynthTag, 0)) return ev;

    uint32_t res = 0;
    if (type == kCGEventLeftMouseDragged) {
        res = sm_step(&g_sm, 3, 0, 0);
    } else if (type == kCGEventLeftMouseDown || type == kCGEventLeftMouseUp) {
        res = sm_step(&g_sm, type == kCGEventLeftMouseDown ? 0 : 1, 0, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
        if (type == kCGEventLeftMouseDown && !(res & SM_SWALLOW)) {
            if (g_lastDown) CFRelease(g_lastDown);
            g_lastDown = CGEventCreateCopy(ev);
        } else if (type == kCGEventLeftMouseUp && g_lastDown) {
            CFRelease(g_lastDown); g_lastDown = NULL;
        }
        if (__builtin_expect(res & SM_WARN, 0)) LOGW("no pressure events received (trackpad may not support Force Touch)");
    } else if ((uint32_t)type == g_tapRaw) {
        if (CGEventGetIntegerValueField(ev, kGestureHIDTypeField) != kHIDTypeForce) return ev;
        if (!g_sm.down && !g_sm.active && g_sm.everP && !g_debug) return ev;
        int stage = -1;
        @autoreleasepool { @try { NSEvent *ns = [NSEvent eventWithCGEvent:ev]; if (ns && ns.type == NSEventTypePressure) stage = (int)ns.stage; } @catch (NSException *ex) { (void)ex; return ev; } }
        if (stage < 0) return ev;
        res = sm_step(&g_sm, 2, stage, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
        LOGD("pressure stage=%d fire=%d swallow=%d", stage, !!(res & SM_FIRE), !!(res & SM_SWALLOW));
        if (__builtin_expect(res & SM_CANCEL, 0) && g_tapMode == 1) cancel_pending_mousedown();
        if (__builtin_expect(res & SM_FIRE, 0)) {
            const char *rule = NULL;
            const Action *src = config_resolve(g_cfg, g_frontHash, g_frontLower, &rule);
            Action copy = *src; copy.s1 = src->s1 ? strdup(src->s1) : NULL; copy.s2 = src->s2 ? strdup(src->s2) : NULL;
            CGPoint loc = CGEventGetLocation(ev);
            LOGI("force click -> kind=%d app=%s rule=%s", copy.kind, g_frontLower[0] ? g_frontLower : "unknown", rule ?: "default");
            dispatch_async(g_actQ, ^{ exec_action(copy, loc); });
        }
    }
    return ((res & SM_SWALLOW) && g_tapMode == 1) ? NULL : ev;
}

static void refresh_ui(void);
static void teardown_tap(void) {
    if (g_tap) { CGEventTapEnable(g_tap, false); CFMachPortInvalidate(g_tap); CFRelease(g_tap); g_tap = NULL; }
    if (g_tapSrc) { CFRunLoopRemoveSource(CFRunLoopGetMain(), g_tapSrc, kCFRunLoopCommonModes); CFRelease(g_tapSrc); g_tapSrc = NULL; }
}
static void install_tap(void) {
    teardown_tap();
    g_tapRaw = g_cfg->pressureRawType;
    CGEventMask mask = (1ULL << g_tapRaw) | (1ULL << kCGEventLeftMouseDown) | (1ULL << kCGEventLeftMouseUp) | (1ULL << kCGEventLeftMouseDragged);
    g_tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault, mask, tap_cb, NULL);
    if (g_tap) {
        g_tapMode = 1;
        if (g_permTimer) { dispatch_source_cancel(g_permTimer); g_permTimer = NULL; }
        LOGI("tap active (mask=0x%llx stage=%d swallow=%d)", mask, g_cfg->forceStage, g_cfg->swallow);
    } else {
        g_tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionListenOnly, mask, tap_cb, NULL);
        g_tapMode = g_tap ? 2 : 0;
        LOGW("tap %s (grant Accessibility to pressd.app)", g_tap ? "listen_only" : "failed");
        if (!g_permTimer) {
            g_permTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            dispatch_source_set_timer(g_permTimer, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), 3 * NSEC_PER_SEC, NSEC_PER_SEC / 2);
            dispatch_source_set_event_handler(g_permTimer, ^{ if ((g_tapMode != 1 && AXIsProcessTrusted()) || !g_tapMode) install_tap(); });
            dispatch_resume(g_permTimer);
        }
    }
    if (g_tap) {
        g_tapSrc = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, g_tap, 0);
        CFRunLoopAddSource(CFRunLoopGetMain(), g_tapSrc, kCFRunLoopCommonModes);
        CGEventTapEnable(g_tap, true);
    }
    refresh_ui();
}

static void apply_config(PressdConfig *nc, const char *why) {
    bool rawChg = g_cfg && (nc->pressureRawType != g_cfg->pressureRawType);
    bool wasEn = g_cfg ? g_cfg->enabled : true;
    config_free(g_cfg); g_cfg = nc; g_debug = nc->debug;
    g_sm.enabled = nc->enabled; g_sm.swallow = nc->swallow; g_sm.forceStage = nc->forceStage;
    if (wasEn && !nc->enabled) sm_reset(&g_sm);
    LOGI("config %s: enabled=%d debug=%d menu=%d stage=%d swallow=%d rules=%zu",
         why, nc->enabled, nc->debug, nc->showMenuBar, nc->forceStage, nc->swallow, nc->ruleCount);
    if (rawChg || !g_tap) install_tap();
    refresh_ui();
}

static void reload_config(const char *why, bool watch) {
    NSData *d = [NSData dataWithContentsOfFile:@(g_cfgPath)];
    if (!d) return;
    if (watch && g_selfWrite && [d isEqualToData:g_selfWrite] && (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - g_selfWriteNs) < NSEC_PER_SEC) return;
    PressdConfig *nc = config_parse(d);
    if (!nc) { LOGE("invalid config (%s), keeping previous", why); return; }
    dispatch_async(dispatch_get_main_queue(), ^{ apply_config(nc, why); });
}

static void arm_watch(const char *path, __strong dispatch_source_t *slot);
static void sched_reload(void) {
    if (g_debounce) dispatch_block_cancel(g_debounce);
    g_debounce = dispatch_block_create(0, ^{ reload_config("file_watch", true); arm_watch(g_cfgPath, &g_fWatch); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), g_watchQ, g_debounce);
}
static void arm_watch(const char *path, __strong dispatch_source_t *slot) {
    if (*slot) { dispatch_source_cancel(*slot); *slot = NULL; }
    int fd = open(path, O_EVTONLY); if (fd < 0) return;
    *slot = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, (uintptr_t)fd,
                                   DISPATCH_VNODE_WRITE | DISPATCH_VNODE_EXTEND | DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME, g_watchQ);
    dispatch_source_set_event_handler(*slot, ^{ sched_reload(); });
    dispatch_source_set_cancel_handler(*slot, ^{ close(fd); });
    dispatch_resume(*slot);
}

@interface PressdApp : NSObject <NSApplicationDelegate>
@property (strong) NSStatusItem *item;
@property (strong) NSMenuItem *hdr, *en, *dbg, *ax;
@end
static PressdApp *g_app = nil;

static void refresh_ui(void) {
    if (!g_app || !g_cfg) return;
    g_app.item.visible = g_cfg->showMenuBar;
    g_app.en.state = g_cfg->enabled ? NSControlStateValueOn : NSControlStateValueOff;
    g_app.dbg.state = g_cfg->debug ? NSControlStateValueOn : NSControlStateValueOff;
    g_app.ax.hidden = (g_tapMode == 1) || AXIsProcessTrusted();
    g_app.hdr.title = !g_cfg->enabled ? @"pressd - Paused" : (g_tapMode == 1 ? @"pressd - Active" : @"pressd - Accessibility Required");
    NSStatusBarButton *b = g_app.item.button;
    if (b) {
        NSImage *img = [NSImage imageWithSystemSymbolName:g_cfg->enabled ? @"dot.circle.and.hand.point.up.left.fill" : @"hand.point.up.left" accessibilityDescription:@"pressd"];
        img.template = YES; b.image = img; b.appearsDisabled = !g_cfg->enabled || g_tapMode != 1; b.toolTip = g_app.hdr.title;
    }
}

static void save_cfg(const char *why) {
    NSData *d = config_serialize(g_cfg); if (!d) return;
    g_selfWrite = d; g_selfWriteNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    [d writeToFile:@(g_cfgPath) atomically:YES]; LOGI("config saved (%s)", why);
}

@implementation PressdApp
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    (void)n; log_open(); signal(SIGCHLD, SIG_IGN);
    const char *env = getenv("PRESSD_CONFIG_PATH");
    if (env && *env) strlcpy(g_cfgPath, [(@(env)) stringByExpandingTildeInPath].UTF8String, sizeof(g_cfgPath));
    else snprintf(g_cfgPath, sizeof(g_cfgPath), "%s/.config/pressd/config.json", getenv("HOME") ?: "");
    char dir[PATH_MAX], lockP[PATH_MAX];
    strlcpy(dir, g_cfgPath, sizeof(dir));
    char *sl = strrchr(dir, '/'); if (sl) *sl = '\0';
    [NSFileManager.defaultManager createDirectoryAtPath:@(dir) withIntermediateDirectories:YES attributes:nil error:nil];

    snprintf(lockP, sizeof(lockP), "%s/pressd.lock", dir);
    int lfd = open(lockP, O_CREAT | O_RDWR, 0644);
    if (lfd >= 0 && flock(lfd, LOCK_EX | LOCK_NB) != 0) exit(0);

    if (access(g_cfgPath, F_OK) != 0) {
        NSString *ex = [NSBundle.mainBundle pathForResource:@"config.example" ofType:@"json"];
        NSData *seed = ex ? [NSData dataWithContentsOfFile:ex] : config_serialize(config_default());
        [seed writeToFile:@(g_cfgPath) atomically:YES];
    }

    g_actQ = dispatch_queue_create("com.local.pressd.act", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    g_watchQ = dispatch_queue_create("com.local.pressd.watch", DISPATCH_QUEUE_SERIAL);
    update_front(NSWorkspace.sharedWorkspace.frontmostApplication);
    [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { update_front(note.userInfo[NSWorkspaceApplicationKey]); }];

    self.item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    NSMenu *m = [[NSMenu alloc] init];
    self.hdr = [[NSMenuItem alloc] initWithTitle:@"pressd" action:nil keyEquivalent:@""]; self.hdr.enabled = NO;
    self.en  = [[NSMenuItem alloc] initWithTitle:@"Enabled" action:@selector(tEn) keyEquivalent:@""];
    self.dbg = [[NSMenuItem alloc] initWithTitle:@"Debug Logging" action:@selector(tDbg) keyEquivalent:@""];
    NSMenuItem *rel = [[NSMenuItem alloc] initWithTitle:@"Reload Config" action:@selector(doRel) keyEquivalent:@"r"];
    self.ax  = [[NSMenuItem alloc] initWithTitle:@"Grant Accessibility Permission..." action:@selector(doAX) keyEquivalent:@""];
    NSMenuItem *qt = [[NSMenuItem alloc] initWithTitle:@"Quit pressd" action:@selector(doQt) keyEquivalent:@"q"];
    for (NSMenuItem *i in @[self.en, self.dbg, rel, self.ax, qt]) i.target = self;
    [m addItem:self.hdr]; [m addItem:NSMenuItem.separatorItem];
    [m addItem:self.en]; [m addItem:self.dbg]; [m addItem:rel]; [m addItem:self.ax];
    [m addItem:NSMenuItem.separatorItem]; [m addItem:qt];
    self.item.menu = m;

    for (int i = 0; i < 2; i++) {
        int s = i ? SIGTERM : SIGINT; signal(s, SIG_IGN);
        g_sigSrc[i] = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, (uintptr_t)s, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(g_sigSrc[i], ^{ [NSApp terminate:nil]; }); dispatch_resume(g_sigSrc[i]);
    }

    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleMultitouchDevice"), &it) == KERN_SUCCESS) {
        if (!IOIteratorNext(it)) { LOGW("no Force Touch device in IORegistry"); g_sm.warned = true; }
        IOObjectRelease(it);
    }
    LOGI("pressd started (pid=%d)", getpid());
    NSData *d = [NSData dataWithContentsOfFile:@(g_cfgPath)];
    apply_config((d ? config_parse(d) : NULL) ?: config_default(), "startup");
    arm_watch(g_cfgPath, &g_fWatch); arm_watch(dir, &g_dWatch);
}
- (void)applicationWillTerminate:(NSNotification *)n { (void)n; teardown_tap(); }
- (void)tEn  { g_cfg->enabled = !g_cfg->enabled; g_sm.enabled = g_cfg->enabled; if (!g_cfg->enabled) sm_reset(&g_sm); save_cfg("menu"); refresh_ui(); }
- (void)tDbg { g_cfg->debug = !g_cfg->debug; g_debug = g_cfg->debug; save_cfg("menu"); refresh_ui(); }
- (void)doRel { reload_config("menu", false); }
- (void)doAX  { AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge id)kAXTrustedCheckOptionPrompt: @YES}); [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]]; }
- (void)doQt  { [NSApp terminate:nil]; }
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        app.delegate = (g_app = [[PressdApp alloc] init]);
        app.activationPolicy = NSApplicationActivationPolicyAccessory;
        [app run];
    }
    return 0;
}
#endif
