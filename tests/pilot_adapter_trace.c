/* SPDX-License-Identifier: Apache-2.0
 * H03/H04 adapter ownership trace. Link with GCC --wrap=holo_store_free and
 * --wrap=holo_table_free. Successful scan/abort/schema/lookup must release
 * each acquired handle exactly once; failed open acquires none.
 */
#include <stdio.h>
#include <string.h>

int holo_pilot_store_main(int argc, const char *const *argv);
int holo_pilot_table_main(int argc, const char *const *argv);
static int store_frees = 0, table_frees = 0, failures = 0;

struct HoloStore;
struct HoloTable;
void __real_holo_store_free(struct HoloStore *store);
void __wrap_holo_store_free(struct HoloStore *store) {
    store_frees++;
    __real_holo_store_free(store);
}
void __real_holo_table_free(struct HoloTable *table);
void __wrap_holo_table_free(struct HoloTable *table) {
    table_frees++;
    __real_holo_table_free(table);
}

static void expect(const char *name, int want_rc, int want_store, int want_table,
                   int argc, const char *const *argv, int table_adapter) {
    store_frees = table_frees = 0;
    int rc = table_adapter ? holo_pilot_table_main(argc, argv)
                           : holo_pilot_store_main(argc, argv);
    int ok = rc == want_rc && store_frees == want_store && table_frees == want_table;
    printf("%s %s rc=%d store_free=%d table_free=%d expected=%d/%d/%d\n",
           ok ? "PASS" : "FAIL", name, rc, store_frees, table_frees,
           want_rc, want_store, want_table);
    if (!ok) failures++;
}

int main(int argc, char **argv) {
    if (argc != 4) { fprintf(stderr, "usage: pilot_adapter_trace <store> <table-store> <units>\n"); return 2; }
    const char *store = argv[1], *ts = argv[2], *units = argv[3];
    {
        const char *a[] = {"holotheca","pilot","store","scan",store,"--limit","3","--abort-after","1"};
        expect("store-scan-abort", 0, 1, 0, 9, a, 0);
    }
    {
        const char *a[] = {"holotheca","pilot","store","lookup",store,"v","42","--abort-after","1"};
        expect("store-lookup-abort", 0, 1, 0, 9, a, 0);
    }
    {
        const char *a[] = {"holotheca","pilot","store","schema",store};
        expect("store-schema", 0, 1, 0, 5, a, 0);
    }
    {
        const char *a[] = {"holotheca","pilot","store","scan","absent-adapter-store"};
        expect("store-open-fails-no-free", 1, 0, 0, 5, a, 0);
    }
    {
        const char *a[] = {"holotheca","pilot","table","schema",ts,"--units",units,"demo"};
        expect("table-schema", 0, 1, 1, 8, a, 1);
    }
    {
        const char *a[] = {"holotheca","pilot","table","scan",ts,"--units",units,"demo","--abort-after","2"};
        expect("table-scan-abort", 0, 1, 1, 10, a, 1);
    }
    {
        const char *a[] = {"holotheca","pilot","table","scan",ts,"--units",units,"demo","--lines","--abort-after","1"};
        expect("table-lines-abort", 0, 1, 1, 11, a, 1);
    }
    {
        const char *a[] = {"holotheca","pilot","table","lookup",ts,"--units",units,"demo","时代","宋"};
        expect("table-lookup", 0, 1, 1, 10, a, 1);
    }
    {
        const char *a[] = {"holotheca","pilot","table","schema",ts,"--units",units,"absent"};
        expect("table-unknown-releases-store", 1, 1, 0, 8, a, 1);
    }
    printf("adapter trace: %d failure(s)\n", failures);
    return failures ? 1 : 0;
}
