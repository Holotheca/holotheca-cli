/* SPDX-License-Identifier: Apache-2.0
 * H03 Store pilot adapter. Reads one Store handle through existing public C
 * APIs; no component ABI, Store format or plugin surface is changed.
 *
 *   pilot store schema <dir>
 *   pilot store scan <dir> [--props a,b] [--offset N] [--limit N] [--lines]
 *   pilot store lookup <dir> <property> <value> [--props a,b] [--limit N] [--lines]
 *   pilot store capabilities
 */
#include "holo/store.h"
#include "holo/sha256.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#include <windows.h>
#define pilot_pause(ms) Sleep((DWORD)(ms))
#else
#include <unistd.h>
#define pilot_pause(ms) usleep((useconds_t)((ms) * 1000))
#endif

#define MAX_PROPS 32

typedef struct PilotStoreCursor {
    HoloStore *store;
    size_t position;
    size_t end;
    char props[MAX_PROPS][128];
    size_t prop_count;
    int closed;
} PilotStoreCursor;

typedef struct StoreAdapter {
    HoloStore *store;
    char error[1024];
    char snapshot[65];
    size_t total;
} StoreAdapter;

static void json_escape(FILE *out, const unsigned char *s, size_t n) {
    fputc('"', out);
    for (size_t i = 0; i < n; i++) {
        unsigned c = s[i];
        if (c == '"' || c == '\\') { fputc('\\', out); fputc((int)c, out); }
        else if (c == '\n') fputs("\\n", out);
        else if (c == '\r') fputs("\\r", out);
        else if (c == '\t') fputs("\\t", out);
        else if (c < 0x20) fprintf(out, "\\u%04x", c);
        else fputc((int)c, out);
    }
    fputc('"', out);
}

static int adapter_open(StoreAdapter *a, const char *dir) {
    memset(a, 0, sizeof(*a));
    a->store = holo_store_open(dir, a->error, sizeof(a->error));
    if (a->store == NULL) return -1;
    a->total = holo_store_node_count(a->store);
    /* The handle pins either an ordinary directory's bytes or the resolved
     * managed generation at open. Report that pinned identity, never CURRENT
     * re-resolved later (which may already point at another generation). */
    if (holo_store_content_digest(a->store, a->snapshot) != 0)
        snprintf(a->snapshot, sizeof(a->snapshot), "%s", "unavailable");
    return 0;
}
static void adapter_close(StoreAdapter *a) {
    if (a->store != NULL) holo_store_free(a->store);
    a->store = NULL;
}

static int parse_props(const char *csv, PilotStoreCursor *c) {
    if (csv == NULL) return 0;
    const char *p = csv;
    while (*p && c->prop_count < MAX_PROPS) {
        const char *comma = strchr(p, ',');
        size_t n = comma ? (size_t)(comma - p) : strlen(p);
        if (n == 0 || n >= sizeof(c->props[0])) return -1;
        memcpy(c->props[c->prop_count], p, n);
        c->props[c->prop_count][n] = '\0';
        c->prop_count++;
        if (!comma) break;
        p = comma + 1;
    }
    return *p && c->prop_count >= MAX_PROPS ? -1 : 0;
}

static void emit_prop(FILE *out, HoloStore *store, size_t index, const char *key) {
    HoloPropType type = holo_store_prop_type(store, index, key);
    if (type == HOLO_PROP_STRING) {
        const char *s = holo_store_prop_string(store, index, key);
        json_escape(out, (const unsigned char *)s, strlen(s));
    } else if (type == HOLO_PROP_INTEGER) {
        long long n = 0;
        if (holo_store_prop_integer(store, index, key, &n)) fprintf(out, "%lld", n);
        else fputs("null", out);
    } else {
        /* Public Store API exposes OTHER (includes JSON null, bools and
         * containers) as absent to typed scalar readers; baseline SQL emits
         * null for this class, so the adapter must not invent a string. */
        fputs("null", out);
    }
}

static void emit_row(FILE *out, PilotStoreCursor *c, size_t index) {
    const char *id = holo_store_node_id(c->store, index);
    const char *type = holo_store_node_type(c->store, index);
    fputs("{\"id\":", out);
    if (id) json_escape(out, (const unsigned char *)id, strlen(id)); else fputs("null", out);
    fputs(",\"type\":", out);
    if (type) json_escape(out, (const unsigned char *)type, strlen(type)); else fputs("null", out);
    for (size_t i = 0; i < c->prop_count; i++) {
        char keybuf[160];
        snprintf(keybuf, sizeof(keybuf), "prop:%s", c->props[i]);
        fputc(',', out);
        json_escape(out, (const unsigned char *)keybuf, strlen(keybuf));
        fputc(':', out);
        emit_prop(out, c->store, index, c->props[i]);
    }
    fputc('}', out);
}

/* One row per next; returns 1 row, 0 EOF, -1 error. */
static int cursor_next(PilotStoreCursor *c, FILE *out) {
    if (c->closed) return -1;
    if (c->position >= c->end) return 0;
    emit_row(out, c, c->position++);
    return 1;
}
/* Idempotent release of the cursor's Store handle. */
static void cursor_close(PilotStoreCursor *c) {
    if (c->closed) return;
    if (c->store != NULL) holo_store_free(c->store);
    c->store = NULL;
    c->closed = 1;
}

static int parse_u64(const char *s, unsigned long long *v) {
    if (!s || !*s) return -1;
    char *end = NULL; unsigned long long x = strtoull(s, &end, 10);
    if (*end) return -1; *v = x; return 0;
}

static void emit_capabilities(void) {
    puts("{\"kind\":\"store\",\"operations\":["
         "{\"name\":\"scan\",\"support\":\"native\",\"ordered\":true},"
         "{\"name\":\"lookup\",\"support\":\"native\",\"indexed_or_scan\":true},"
         "{\"name\":\"schema\",\"support\":\"native\",\"dynamic_props\":true},"
         "{\"name\":\"cursor\",\"support\":\"native\",\"early_close\":true,\"cancel_flag\":\"--abort-after\"},"
         "{\"name\":\"join\",\"support\":\"fallback-original-engine\"},"
         "{\"name\":\"aggregate\",\"support\":\"fallback-original-engine\"},"
         "{\"name\":\"order_by\",\"support\":\"fallback-original-engine\"},"
         "{\"name\":\"text_match\",\"support\":\"fallback-original-engine\"}],"
         "\"abi_changed\":false}");
}

int holo_pilot_store_main(int argc, const char *const *argv) {
#ifdef _WIN32
    _setmode(_fileno(stdout), _O_BINARY);
#endif
    if (argc < 4) goto usage;
    const char *sub = argv[3];
    if (strcmp(sub, "capabilities") == 0 && argc == 4) { emit_capabilities(); return 0; }
    if (argc < 5) goto usage;
    const char *dir = argv[4];
    StoreAdapter a;
    if (adapter_open(&a, dir) != 0) { fprintf(stderr, "pilot store: %s\n", a.error); return 1; }
    int rc = 1;
    if (strcmp(sub, "schema") == 0 && argc == 5) {
        printf("{\"kind\":\"store\",\"snapshot_sha256\":\"%s\",\"nodes\":%zu,"
               "\"fields\":[{\"name\":\"id\",\"type\":\"text\"},"
               "{\"name\":\"type\",\"type\":\"text\"}],"
               "\"properties\":\"dynamic\",\"indexed\":%s,\"text_indexed\":%s,"
               "\"text_index_state\":\"%s\",\"text_index_v1_state\":\"%s\"}\n",
               a.snapshot, a.total, holo_store_has_index(a.store) ? "true" : "false",
               holo_store_has_text_index(a.store) ? "true" : "false",
               holo_store_text_index_state(a.store) == HOLO_TEXT_INDEX_VALID ? "valid" :
                   (holo_store_text_index_state(a.store) == HOLO_TEXT_INDEX_STALE ? "stale" : "none"),
               holo_store_index_v1_state_name(a.store));
        rc = 0;
    } else if ((strcmp(sub, "scan") == 0 || strcmp(sub, "lookup") == 0) && argc >= 5) {
        const char *key = NULL, *value = NULL, *props = NULL;
        int lines = 0; unsigned long long offset = 0, limit = (unsigned long long)-1;
        unsigned long long abort_after = (unsigned long long)-1;
        unsigned long long pause_ms = 0;
        int start = 5;
        if (strcmp(sub, "lookup") == 0) {
            if (argc < 7) { adapter_close(&a); goto usage; }
            key = argv[5]; value = argv[6]; start = 7;
        }
        int ok = 1;
        for (int i = start; i < argc; i++) {
            if (strcmp(argv[i], "--lines") == 0) lines = 1;
            else if (strcmp(argv[i], "--props") == 0 && i + 1 < argc) props = argv[++i];
            else if (strcmp(argv[i], "--offset") == 0 && i + 1 < argc) { if (parse_u64(argv[++i], &offset)) ok = 0; }
            else if (strcmp(argv[i], "--limit") == 0 && i + 1 < argc) { if (parse_u64(argv[++i], &limit)) ok = 0; }
            else if (strcmp(argv[i], "--abort-after") == 0 && i + 1 < argc) { if (parse_u64(argv[++i], &abort_after)) ok = 0; }
            else if (strcmp(argv[i], "--pause-ms") == 0 && i + 1 < argc) { if (parse_u64(argv[++i], &pause_ms)) ok = 0; }
            else ok = 0;
        }
        PilotStoreCursor c;
        memset(&c, 0, sizeof(c));
        c.store = a.store;
        if (!ok || parse_props(props, &c) != 0) { fprintf(stderr, "pilot store: invalid arguments\n"); adapter_close(&a); return 2; }
        size_t *hits = NULL;
        if (strcmp(sub, "lookup") == 0) {
            hits = (size_t *)malloc((a.total == 0 ? 1 : a.total) * sizeof(size_t));
            if (hits == NULL) { fprintf(stderr, "pilot store: out of memory\n"); adapter_close(&a); return 1; }
            size_t found = holo_store_find_prop(a.store, key, value, hits, a.total);
            if (found > a.total) found = a.total;
            /* Store's persisted index groups integer and string postings;
             * canonical adapter order is ascending source row index so a
             * lookup returns the same sequence with a valid or stale index. */
            for (size_t i = 1; i < found; i++) {
                size_t v = hits[i], j = i;
                while (j > 0 && hits[j - 1] > v) { hits[j] = hits[j - 1]; j--; }
                hits[j] = v;
            }
            printf("{\"kind\":\"store\",\"operation\":\"lookup\",\"snapshot_sha256\":\"%s\","
                   "\"key\":", a.snapshot);
            json_escape(stdout, (const unsigned char *)key, strlen(key));
            fputs(",\"value\":", stdout); json_escape(stdout, (const unsigned char *)value, strlen(value));
            printf(",\"access\":\"%s\",\"matched\":%zu,\"rows\":",
                   holo_store_has_index(a.store) ? "index" : "full_scan", found);
            fputc('[', stdout);
            unsigned long long emitted = 0;
            for (size_t i = 0; i < found; i++)
                if ((unsigned long long)i < offset + limit) {
                    if (emitted >= abort_after) {
                        fprintf(stderr, "pilot store: consumer closed cursor after %llu row(s)\n", emitted);
                        break;
                    }
                    if (i > offset) fputc(',', stdout);
                    emit_row(stdout, &c, hits[i]);
                    emitted++;
                }
            fputs("]}\n", stdout);
            free(hits); rc = 0; adapter_close(&a); return rc;
        }
        c.position = offset > a.total ? a.total : (size_t)offset;
        size_t remain = a.total - c.position;
        c.end = limit < remain ? c.position + (size_t)limit : a.total;
        if (lines) {
            unsigned long long emitted = 0;
            while (1) {
                int step = cursor_next(&c, stdout);
                if (step < 0) { fprintf(stderr, "pilot store: cursor rejected\n"); rc = 1; break; }
                if (step == 0) { rc = 0; break; }
                fputc('\n', stdout);
                emitted++;
                if (pause_ms) pilot_pause(pause_ms);
                if (emitted >= abort_after && c.position < c.end) {
                    fprintf(stderr, "pilot store: consumer closed cursor after %llu row(s)\n", emitted);
                    rc = 0; break;
                }
            }
        } else {
            fputc('[', stdout);
            int emitted = 0;
            while (1) {
                if (c.position >= c.end) { rc = 0; break; }
                if (emitted) fputc(',', stdout);
                int step = cursor_next(&c, stdout);
                if (step < 0) { fprintf(stderr, "pilot store: cursor rejected\n"); rc = 1; break; }
                emitted++;
                if (pause_ms) pilot_pause(pause_ms);
                if ((unsigned long long)emitted >= abort_after && c.position < c.end) {
                    fprintf(stderr, "pilot store: consumer closed cursor after %d row(s)\n", emitted);
                    rc = 0; break;
                }
            }
            fputs("]\n", stdout);
        }
        cursor_close(&c);
        a.store = NULL; /* cursor_close owned the single release */
        adapter_close(&a);
    } else { adapter_close(&a); goto usage; }
    /* schema and scan converge here; scan already cleared a.store after the
     * cursor's owner closed it, schema still owns the handle. */
    adapter_close(&a);
    return rc;
usage:
    fputs("usage: holotheca pilot store schema|scan|lookup|capabilities ...\n", stderr);
    return 2;
}
