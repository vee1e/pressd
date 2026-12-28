#define PRESSD_TESTING 1
#include "../pressd.m"

static int g_total = 0, g_failed = 0;

#define EXPECT(cond, msg) do { \
    g_total++; \
    if (!(cond)) { g_failed++; fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, msg); } \
} while (0)

#define EXPECT_EQ_INT(a, b, msg) do { \
    long long _a = (long long)(a), _b = (long long)(b); \
    g_total++; \
    if (_a != _b) { g_failed++; fprintf(stderr, "FAIL [%s:%d]: %s — expected %lld, got %lld\n", __FILE__, __LINE__, msg, _b, _a); } \
} while (0)

#define EXPECT_EQ_STR(a, b, msg) do { \
    const char *_a = (a), *_b = (b); \
    g_total++; \
    if (!_a || !_b || strcmp(_a, _b) != 0) { \
        g_failed++; fprintf(stderr, "FAIL [%s:%d]: %s — expected \"%s\", got \"%s\"\n", __FILE__, __LINE__, msg, _b ?: "(null)", _a ?: "(null)"); \
    } \
} while (0)

static bool action_equal(const Action *a, const Action *b) {
    if (a->kind != b->kind || a->delayMs != b->delayMs || a->nxKey != b->nxKey) return false;
    if ((a->s1 == NULL) != (b->s1 == NULL) || (a->s1 && strcmp(a->s1, b->s1) != 0)) return false;
    if ((a->s2 == NULL) != (b->s2 == NULL) || (a->s2 && strcmp(a->s2, b->s2) != 0)) return false;
    if (a->kind == ACT_KEY_COMBO) {
        if (a->combo.keyCode != b->combo.keyCode || a->combo.flags != b->combo.flags || a->combo.modOnly != b->combo.modOnly) return false;
    }
    return true;
}

static void test_key_combo_parser(void) {
    KeyCombo kc;
    EXPECT(parse_key_combo("cmd+shift+v", &kc), "parse cmd+shift+v");
    EXPECT_EQ_INT(kc.keyCode, kVK_ANSI_V, "cmd+shift+v keyCode");
    EXPECT_EQ_INT(kc.flags, kCGEventFlagMaskCommand | kCGEventFlagMaskShift, "cmd+shift+v flags");
    EXPECT_EQ_INT(kc.modOnly, false, "cmd+shift+v modOnly");
    EXPECT_EQ_STR(kc.desc, "cmd+shift+v", "cmd+shift+v desc");

    EXPECT(parse_key_combo("ctrl+opt+space", &kc), "parse ctrl+opt+space");
    EXPECT_EQ_INT(kc.keyCode, kVK_Space, "ctrl+opt+space keyCode");
    EXPECT_EQ_INT(kc.flags, kCGEventFlagMaskControl | kCGEventFlagMaskAlternate, "ctrl+opt+space flags");
    EXPECT_EQ_INT(kc.modOnly, false, "ctrl+opt+space modOnly");

    EXPECT(parse_key_combo("  Command + Control + F ", &kc), "parse spaced command+control+f");
    EXPECT_EQ_INT(kc.keyCode, kVK_ANSI_F, "fullscreen keyCode");
    EXPECT_EQ_INT(kc.flags, kCGEventFlagMaskCommand | kCGEventFlagMaskControl, "fullscreen flags");
    EXPECT_EQ_STR(kc.desc, "cmd+ctrl+f", "fullscreen desc");

    EXPECT(parse_key_combo("fn", &kc), "parse solo fn");
    EXPECT_EQ_INT(kc.keyCode, kVK_Function, "fn keyCode");
    EXPECT_EQ_INT(kc.flags, kCGEventFlagMaskSecondaryFn, "fn flags");
    EXPECT_EQ_INT(kc.modOnly, true, "fn modOnly");
    EXPECT_EQ_STR(kc.desc, "fn", "fn desc");

    EXPECT(parse_key_combo("cmd+opt+left", &kc), "parse cmd+opt+left");
    EXPECT_EQ_INT(kc.keyCode, kVK_LeftArrow, "left arrow keyCode");
    EXPECT_EQ_INT(kc.flags, kCGEventFlagMaskCommand | kCGEventFlagMaskAlternate, "left arrow flags");

    EXPECT(parse_key_combo("shift+f12", &kc), "parse shift+f12");
    EXPECT_EQ_INT(kc.keyCode, kVK_F12, "f12 keyCode");
    EXPECT_EQ_INT(kc.flags, kCGEventFlagMaskShift, "f12 flags");

    EXPECT(parse_key_combo("cmd+shift+4", &kc), "parse digit key cmd+shift+4");
    EXPECT_EQ_INT(kc.keyCode, kVK_ANSI_4, "digit 4 keyCode");

    EXPECT(!parse_key_combo("", &kc), "empty string fails");
    EXPECT(!parse_key_combo("   ", &kc), "whitespace string fails");
    EXPECT(!parse_key_combo("cmd+", &kc), "trailing plus fails");
    EXPECT(!parse_key_combo("cmd+unknownkey", &kc), "unknown token fails");
    EXPECT(!parse_key_combo("cmd+a+b", &kc), "two primary keys fails");
}

static void test_config_and_resolution(void) {
    const char *sample =
        "{"
        "  \"enabled\": true,"
        "  \"debug\": false,"
        "  \"pressure_raw_type\": 29,"
        "  \"force_stage\": 2,"
        "  \"swallow_force_click\": true,"
        "  \"default_action\": { \"type\": \"middle_click\" },"
        "  \"per_app\": {"
        "    \"com.google.Chrome\": { \"type\": \"key_combo\", \"keys\": \"cmd+ctrl+f\" },"
        "    \"com.apple.Terminal\": { \"type\": \"fn_tap\" },"
        "    \"com.apple.finder\": { \"type\": \"shell\", \"command\": \"echo hello\" },"
        "    \"com.apple.Safari\": { \"type\": \"app\", \"bundle_id\": \"com.apple.Notes\" },"
        "    \"com.apple.Music\": { \"type\": \"media_key\", \"key\": \"next\" },"
        "    \"com.apple.Preview\": { \"type\": \"none\" }"
        "  }"
        "}";

    PressdConfig *cfg = config_parse([NSData dataWithBytes:sample length:strlen(sample)]);
    EXPECT(cfg != NULL, "parse sample config");
    EXPECT_EQ_INT(cfg->enabled, true, "enabled");
    EXPECT_EQ_INT(cfg->debug, false, "debug");
    EXPECT_EQ_INT(cfg->pressureRawType, 29, "pressureRawType");
    EXPECT_EQ_INT(cfg->forceStage, 2, "forceStage");
    EXPECT_EQ_INT(cfg->swallow, true, "swallow");
    EXPECT_EQ_INT(cfg->defAct.kind, ACT_MIDDLE_CLICK, "defaultAction");
    EXPECT_EQ_INT(cfg->ruleCount, 6, "perApp count");

    char lower[256];
    const char *matched = NULL;
    uint64_t h = fnv1a_lower("com.google.Chrome", lower, sizeof(lower));
    const Action *act = config_resolve(cfg, h, lower, &matched);
    EXPECT_EQ_STR(matched, "com.google.Chrome", "chrome matchedBundleId");
    EXPECT_EQ_INT(act->kind, ACT_KEY_COMBO, "chrome action kind");
    EXPECT_EQ_INT(act->combo.keyCode, kVK_ANSI_F, "chrome keyCode");
    EXPECT_EQ_INT(act->combo.flags, kCGEventFlagMaskCommand | kCGEventFlagMaskControl, "chrome flags");

    h = fnv1a_lower("COM.APPLE.TERMINAL", lower, sizeof(lower));
    act = config_resolve(cfg, h, lower, &matched);
    EXPECT_EQ_INT(act->kind, ACT_FN_TAP, "case-insensitive terminal kind");
    EXPECT_EQ_INT(act->delayMs, 30, "default fn_tap delayMs");

    h = fnv1a_lower("com.apple.Music", lower, sizeof(lower));
    act = config_resolve(cfg, h, lower, &matched);
    EXPECT_EQ_INT(act->kind, ACT_MEDIA_KEY, "music media_key kind");
    EXPECT_EQ_STR(act->s1, "next", "music media_key name");
    EXPECT_EQ_INT(act->nxKey, 21, "music media_key NX code");

    Action mediaDef;
    EXPECT(parse_action(@{@"type": @"media_key"}, &mediaDef), "default media_key parses");
    EXPECT_EQ_INT(mediaDef.kind, ACT_MEDIA_KEY, "default media_key kind");
    EXPECT_EQ_STR(mediaDef.s1, "play", "default media_key defaults to play");
    NSDictionary *serMedia = action_to_dict(&mediaDef);
    EXPECT([serMedia isEqualToDictionary:@{@"type": @"media_key"}], "media_key play serializes cleanly");
    action_free(&mediaDef);

    Action mediaBad;
    EXPECT(!parse_action(@{@"type": @"media_key", @"key": @"bogus"}, &mediaBad), "unknown media_key rejected");

    h = fnv1a_lower("com.unknown.App", lower, sizeof(lower));
    act = config_resolve(cfg, h, lower, &matched);
    EXPECT_EQ_INT(act->kind, ACT_MIDDLE_CLICK, "unknown app falls back to default");
    EXPECT(matched == NULL, "unknown app matched is NULL");

    act = config_resolve(cfg, 0, NULL, &matched);
    EXPECT_EQ_INT(act->kind, ACT_MIDDLE_CLICK, "NULL frontmost falls back to default");

    // Round-trip serialization
    NSData *ser = config_serialize(cfg);
    EXPECT(ser != NULL, "config_serialize succeeds");
    PressdConfig *rep = config_parse(ser);
    EXPECT(rep != NULL, "round-trip reparse succeeds");
    EXPECT_EQ_INT(rep->enabled, cfg->enabled, "rt enabled");
    EXPECT_EQ_INT(rep->pressureRawType, cfg->pressureRawType, "rt pressureRawType");
    EXPECT_EQ_INT(rep->forceStage, cfg->forceStage, "rt forceStage");
    EXPECT_EQ_INT(rep->ruleCount, cfg->ruleCount, "rt ruleCount");
    EXPECT(action_equal(&rep->defAct, &cfg->defAct), "rt defaultAction");
    for (size_t i = 0; i < cfg->ruleCount; i++) {
        const Action *ra = config_resolve(rep, cfg->rules[i].hash, cfg->rules[i].lower, NULL);
        EXPECT(action_equal(ra, &cfg->rules[i].act), "rt per_app rule equal");
    }
    config_free(rep);
    config_free(cfg);

    // Empty JSON -> defaults
    PressdConfig *min = config_parse([NSData dataWithBytes:"{}" length:2]);
    EXPECT(min != NULL, "empty JSON parses");
    EXPECT_EQ_INT(min->enabled, true, "default enabled");
    EXPECT_EQ_INT(min->pressureRawType, 29, "default pressureRawType");
    EXPECT_EQ_INT(min->forceStage, 2, "default forceStage");
    EXPECT_EQ_INT(min->defAct.kind, ACT_MIDDLE_CLICK, "default middle_click");
    config_free(min);

    // Validation failures
    const char *bad1 = "{ \"pressure_raw_type\": 99 }";
    const char *bad2 = "{ \"force_stage\": 0 }";
    const char *bad3 = "{ \"default_action\": { \"type\": \"key_combo\", \"keys\": \"cmd+notakey\" } }";
    const char *bad4 = "{ \"default_action\": { \"type\": \"shell\", \"command\": \"   \" } }";
    const char *bad5 = "{ \"enabled\": 1 }";
    EXPECT(config_parse([NSData dataWithBytes:bad1 length:strlen(bad1)]) == NULL, "out-of-range pressure_raw_type rejected");
    EXPECT(config_parse([NSData dataWithBytes:bad2 length:strlen(bad2)]) == NULL, "invalid force_stage 0 rejected");
    EXPECT(config_parse([NSData dataWithBytes:bad3 length:strlen(bad3)]) == NULL, "invalid key_combo rejected");
    EXPECT(config_parse([NSData dataWithBytes:bad4 length:strlen(bad4)]) == NULL, "empty shell command rejected");
    EXPECT(config_parse([NSData dataWithBytes:bad5 length:strlen(bad5)]) == NULL, "non-bool enabled rejected");
}

static void test_state_machine(void) {
    StateMachine sm = { .enabled = true, .swallow = true, .forceStage = 2, .winNs = 400000000ULL };
    const uint64_t MS = 1000000ULL;

    // 1. Normal click passes untouched
    uint32_t r = sm_step(&sm, 0, 0, 1000 * MS);
    EXPECT_EQ_INT(r, 0, "normal mouseDown passThrough");
    r = sm_step(&sm, 2, 1, 1020 * MS);
    EXPECT_EQ_INT(r, 0, "normal stage 1 passThrough");
    r = sm_step(&sm, 1, 0, 1090 * MS);
    EXPECT_EQ_INT(r, 0, "normal mouseUp passThrough no warning");

    // 2. Force Click fires ONCE, swallows stage 2, secondary mouseDown, and mouseUp within 400ms
    EXPECT_EQ_INT(sm_step(&sm, 0, 0, 2000 * MS), 0, "fc mouseDown passThrough");
    EXPECT_EQ_INT(sm_step(&sm, 2, 1, 2030 * MS), 0, "fc stage 1 passThrough");
    r = sm_step(&sm, 2, 2, 2100 * MS);
    EXPECT_EQ_INT(r, SM_FIRE | SM_SWALLOW | SM_CANCEL, "first stage 2 fires, swallows, and cancels pending mouseDown");
    EXPECT_EQ_INT(sm_step(&sm, 3, 0, 2120 * MS), SM_SWALLOW, "leftMouseDragged swallowed while forceActive");
    EXPECT_EQ_INT(sm.active, true, "forceActive true");

    r = sm_step(&sm, 2, 2, 2150 * MS);
    EXPECT_EQ_INT(r, SM_SWALLOW, "second stage 2 swallows without re-firing");

    r = sm_step(&sm, 0, 0, 2180 * MS);
    EXPECT_EQ_INT(r, SM_SWALLOW, "spurious mouseDown while forceActive swallowed");

    r = sm_step(&sm, 1, 0, 2320 * MS);
    EXPECT_EQ_INT(r, SM_SWALLOW, "mouseUp within 400ms swallowed");
    EXPECT_EQ_INT(sm.active, false, "forceActive cleared on mouseUp");

    // Immediate next normal click passes through
    EXPECT_EQ_INT(sm_step(&sm, 0, 0, 2400 * MS), 0, "next normal mouseDown");
    EXPECT_EQ_INT(sm_step(&sm, 1, 0, 2460 * MS), 0, "next normal mouseUp");

    // 3. Long deep press (> 400ms) does not double-fire; mouseUp after 400ms passes through
    EXPECT_EQ_INT(sm_step(&sm, 0, 0, 5000 * MS), 0, "long fc mouseDown");
    EXPECT_EQ_INT(sm_step(&sm, 2, 2, 5050 * MS), SM_FIRE | SM_SWALLOW | SM_CANCEL, "long fc fires and cancels");
    r = sm_step(&sm, 2, 2, 5600 * MS);
    EXPECT_EQ_INT(r, SM_SWALLOW, "held stage 2 stays swallowed without re-firing");
    EXPECT_EQ_INT(sm_step(&sm, 3, 0, 5620 * MS), SM_SWALLOW, "held drag stays swallowed until release");
    EXPECT_EQ_INT(sm_step(&sm, 1, 0, 5650 * MS), SM_SWALLOW, "matching mouseUp swallowed cleanly");
    EXPECT_EQ_INT(sm.active, false, "forceActive cleared on mouseUp");
    // Normal drag (without Force Click) passes through untouched
    EXPECT_EQ_INT(sm_step(&sm, 0, 0, 6000 * MS), 0, "normal drag down");
    EXPECT_EQ_INT(sm_step(&sm, 3, 0, 6020 * MS), 0, "normal drag passes through");
    EXPECT_EQ_INT(sm_step(&sm, 1, 0, 6080 * MS), 0, "normal drag up");

    // 4. Non-Force-Touch warning fires exactly once
    StateMachine mouseOnly = { .enabled = true, .swallow = true, .forceStage = 2, .winNs = 400000000ULL };
    sm_step(&mouseOnly, 0, 0, 10000 * MS);
    r = sm_step(&mouseOnly, 1, 0, 10050 * MS);
    EXPECT_EQ_INT(r, SM_WARN, "first click without pressure warns once");
    sm_step(&mouseOnly, 0, 0, 11000 * MS);
    r = sm_step(&mouseOnly, 1, 0, 11050 * MS);
    EXPECT_EQ_INT(r, 0, "second click does not repeat warning");

    // 5. Disabled state resets cleanly
    StateMachine dis = { .enabled = false, .swallow = true, .forceStage = 2, .winNs = 400000000ULL };
    EXPECT_EQ_INT(sm_step(&dis, 0, 0, 100 * MS), 0, "disabled mouseDown");
    EXPECT_EQ_INT(sm_step(&dis, 2, 2, 120 * MS), 0, "disabled stage 2");
}

int main(void) {
    @autoreleasepool {
        test_key_combo_parser();
        test_config_and_resolution();
        test_state_machine();
    }
    if (g_failed > 0) {
        fprintf(stderr, "FAILED: %d of %d assertions failed.\n", g_failed, g_total);
        return 1;
    }
    printf("PASSED: all %d assertions succeeded.\n", g_total);
    return 0;
}
