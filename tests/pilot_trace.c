/* SPDX-License-Identifier: Apache-2.0
 * H02 ownership trace: link with GCC --wrap for cursor open/close.
 * Every path that acquires a cursor must release it exactly once.
 */
#include "holo/sql.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <direct.h>
#include <process.h>
#define make_dir(p) _mkdir(p)
#else
#include <sys/stat.h>
#include <unistd.h>
#define make_dir(p) mkdir((p), 0700)
#endif

int holo_pilot_main(int argc, const char *const *argv);
static int opens = 0, closes = 0;

HoloSqlCursor *__real_holo_sql_cursor_open(const HoloStore *, const HoloSqlTables *,
                                          const char *, char *, size_t);
HoloSqlCursor *__wrap_holo_sql_cursor_open(const HoloStore *s, const HoloSqlTables *t,
                                          const char *sql, char *e, size_t n) {
    opens++;
    return __real_holo_sql_cursor_open(s, t, sql, e, n);
}
void __real_holo_sql_cursor_close(HoloSqlCursor *);
void __wrap_holo_sql_cursor_close(HoloSqlCursor *c) {
    closes++;
    __real_holo_sql_cursor_close(c);
}

static int failures = 0;
static void expect(const char *name, int want_rc, int want_open, int want_close,
                   int argc, const char *const *argv) {
    opens = closes = 0;
    int rc = holo_pilot_main(argc, argv);
    int ok = rc == want_rc && opens == want_open && closes == want_close;
    printf("%s %s rc=%d expected_rc=%d open=%d close=%d expected=%d/%d\n",
           ok ? "PASS" : "FAIL", name, rc, want_rc, opens, closes, want_open, want_close);
    if (!ok) failures++;
}

int main(int argc, char **argv) {
    if (argc != 2) { fprintf(stderr, "usage: pilot_trace <store-dir>\n"); return 2; }
    const char *store = argv[1];
    {
        const char *a[] = {"holotheca","pilot","sql","--mode","pilot",store,
                           "SELECT id FROM nodes ORDER BY id"};
        expect("pilot-array-complete", 0, 1, 1, 7, a);
    }
    {
        const char *a[] = {"holotheca","pilot","sql","--mode","pilot","--lines",
                           "--abort-after","2",store,"SELECT id FROM nodes ORDER BY id"};
        expect("pilot-abort-after-two", 0, 1, 1, 10, a);
    }
    {
        const char *a[] = {"holotheca","pilot","sql","--mode","off",store,
                           "SELECT id FROM nodes ORDER BY id"};
        expect("rollback-original-array", 0, 0, 0, 7, a);
    }
    {
        const char *a[] = {"holotheca","pilot","sql","--mode","off","--lines",store,
                           "SELECT id FROM nodes ORDER BY id"};
        expect("rollback-cursor-lines", 0, 1, 1, 8, a);
    }
    {
        const char *a[] = {"holotheca","pilot","sql","--mode","pilot",store,
                           "SELECT mystery FROM nodes"};
        expect("cursor-invalid-column-open-fails", 1, 1, 0, 7, a);
    }
    {
        const char *a[] = {"holotheca","pilot","sql","--mode","pilot",
                           "absent-pilot-dir", "SELECT id FROM nodes"};
        expect("source-open-error", 1, 0, 0, 7, a);
    }
    {
        char dir[512], path[700];
        const char *tmp = getenv("TEMP"); if (!tmp) tmp = ".";
        snprintf(dir, sizeof(dir), "%s/holo-pilot-big-%d", tmp, (int)_getpid());
        make_dir(dir);
        snprintf(path, sizeof(path), "%s/nodes.jsonl", dir);
        FILE *f = fopen(path, "wb");
        fputs("{\"id\":\"big\",\"type\":\"doc\",\"props\":{\"text\":\"", f);
        for (int i = 0; i < 70000; i++) fputc('x', f);
        fputs("\"}}\n", f);
        fclose(f);
        const char *a[] = {"holotheca","pilot","sql","--mode","pilot",dir,
                           "SELECT prop('text') FROM nodes"};
        expect("cursor-runtime-error", 1, 1, 1, 7, a);
        remove(path);
#ifdef _WIN32
        _rmdir(dir);
#else
        rmdir(dir);
#endif
    }
    printf("pilot trace: %d failure(s)\n", failures);
    return failures ? 1 : 0;
}
