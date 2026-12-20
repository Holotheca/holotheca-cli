/* SPDX-License-Identifier: Apache-2.0
 * H04 Table pilot adapter. Locates a real table through table.json (the schema
 * truth), adapts its CSV rows through the existing holo_table_* API, and uses
 * the original SQL engine only as an explicitly declared fallback for
 * unsupported relational operations.
 *
 *   pilot table capabilities
 *   pilot table schema <store-dir> --units <dir> <table>
 *   pilot table scan   <store-dir> --units <dir> <table>
 *                      [--columns a,b,...] [--offset N] [--limit N] [--lines]
 *                      [--abort-after N]
 *   pilot table lookup <store-dir> --units <dir> <table> <column> <value>
 *                      [--columns a,b,...] [--limit N] [--lines]
 */
#include "holo/store.h"
#include "holo/table.h"
#include "holo/sha256.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#include <windows.h>
#define pilot_pause(ms) Sleep((DWORD)(ms))
#else
#include <unistd.h>
#define pilot_pause(ms) usleep((useconds_t)((ms) * 1000))
#endif

#define MAX_COLUMNS 64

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

static int sha256_file(const char *path, char out[65]) {
    FILE *f = fopen(path, "rb");
    if (f == NULL) return -1;
    HoloSha256 ctx; holo_sha256_init(&ctx);
    unsigned char buf[65536]; size_t got;
    while ((got = fread(buf, 1, sizeof(buf), f)) > 0) holo_sha256_update(&ctx, buf, got);
    int bad = ferror(f); fclose(f);
    if (bad) return -1;
    unsigned char d[32]; holo_sha256_final(&ctx, d); holo_sha256_hex_digest(d, out);
    return 0;
}

typedef struct TableAdapter {
    HoloTable *table;
    HoloTableSchema schema;
    char csv_path[2400];
    char snapshot[65];
    char error[1024];
    size_t rows;
    size_t data_rows;
} TableAdapter;

static int locate_table(const char *store_dir, const char *units_dir,
                        const char *wanted, HoloTableSchema *schema,
                        char *csv_path, size_t csv_cap, char *error,
                        size_t error_len) {
    HoloStore *store = holo_store_open(store_dir, error, error_len);
    if (store == NULL) return -1;
    char first_schema_error[512] = {0};
    int found = 0;
    size_t total = holo_store_node_count(store);
    for (size_t i = 0; i < total && !found; i++) {
        const char *type = holo_store_node_type(store, i);
        if (type == NULL || strcmp(type, "table") != 0) continue;
        const char *unit = holo_store_prop_string(store, i, "unit");
        if (unit == NULL || unit[0] == '\0') continue;
        char schema_path[2400], serr[512] = {0};
        int n = snprintf(schema_path, sizeof(schema_path), "%s/%s/payload/table.json", units_dir, unit);
        if (n <= 0 || (size_t)n >= sizeof(schema_path)) continue;
        HoloTableSchema candidate;
        if (holo_table_schema_read(schema_path, &candidate, serr, sizeof(serr)) != 0) {
            if (first_schema_error[0] == '\0') snprintf(first_schema_error, sizeof(first_schema_error), "%s", serr);
            continue;
        }
        if (strcmp(candidate.name, wanted) != 0) continue;
        const char *file = candidate.file[0] != '\0' ? candidate.file : holo_store_prop_string(store, i, "file");
        if (file == NULL || file[0] == '\0') {
            snprintf(error, error_len, "table '%s' has no payload file", wanted);
            holo_store_free(store); return -1;
        }
        n = snprintf(csv_path, csv_cap, "%s/%s/payload/%s", units_dir, unit, file);
        if (n <= 0 || (size_t)n >= csv_cap) {
            snprintf(error, error_len, "table payload path is too long");
            holo_store_free(store); return -1;
        }
        *schema = candidate; found = 1;
    }
    holo_store_free(store);
    if (!found) {
        if (first_schema_error[0] != '\0') snprintf(error, error_len, "%s", first_schema_error);
        else snprintf(error, error_len, "unknown table '%s'", wanted);
        return -1;
    }
    return 0;
}

static int validate_row(TableAdapter *a, size_t row, const uint8_t **data, size_t *len,
                        char *error, size_t error_len) {
    if (holo_table_row_view(a->table, row, data, len) != 0) {
        snprintf(error, error_len, "row %zu cannot be read", row);
        return -1;
    }
    int fields = holo_table_field_count(&a->schema, (const char *)*data, *len);
    if (fields != (int)a->schema.column_count) {
        snprintf(error, error_len, "row %zu is malformed: got %d fields, expected %zu",
                 row, fields, a->schema.column_count);
        return -1;
    }
    return 0;
}

static int adapter_open(TableAdapter *a, const char *store_dir, const char *units_dir,
                        const char *table_name) {
    memset(a, 0, sizeof(*a));
    if (locate_table(store_dir, units_dir, table_name, &a->schema, a->csv_path,
                     sizeof(a->csv_path), a->error, sizeof(a->error)) != 0) return -1;
    a->table = holo_table_open(a->csv_path, a->error, sizeof(a->error));
    if (a->table == NULL) return -1;
    a->rows = holo_table_rows(a->table);
    if (a->rows == 0) {
        snprintf(a->error, sizeof(a->error), "table '%s' has no header row", table_name);
        return -1;
    }
    a->data_rows = a->rows - 1;
    if (sha256_file(a->csv_path, a->snapshot) != 0) snprintf(a->snapshot, sizeof(a->snapshot), "unavailable");
    /* The header is schema-controlled; reject a payload whose columns do not
     * line up with table.json instead of silently shifting every field. */
    const uint8_t *hdr = NULL; size_t hlen = 0; char ferr[256];
    if (holo_table_row_view(a->table, 0, &hdr, &hlen) != 0 ||
        holo_table_field_count(&a->schema, (const char *)hdr, hlen) != (int)a->schema.column_count) {
        snprintf(a->error, sizeof(a->error), "header is malformed or disagrees with table.json");
        return -1;
    }
    for (size_t c = 0; c < a->schema.column_count; c++) {
        char field[1024];
        if (holo_table_field(&a->schema, (const char *)hdr, hlen, c, field, sizeof(field)) != 0 ||
            strcmp(field, a->schema.columns[c].name) != 0) {
            snprintf(a->error, sizeof(a->error), "header column %zu disagrees with table.json", c);
            return -1;
        }
    }
    (void)ferr;
    return 0;
}

static void adapter_close(TableAdapter *a) {
    if (a->table != NULL) holo_table_free(a->table);
    a->table = NULL;
}

typedef struct TableCursor {
    TableAdapter *adapter;
    size_t row;       /* next physical row; row 0 header is never emitted */
    size_t end;
    int closed;
} TableCursor;

/* Returns 1 with a validated view, 0 EOF, -1 malformed/bad row. */
static int cursor_next(TableCursor *c, const uint8_t **data, size_t *len) {
    if (c->closed) return -1;
    if (c->row >= c->end) return 0;
    if (validate_row(c->adapter, c->row, data, len, c->adapter->error,
                     sizeof(c->adapter->error)) != 0) return -1;
    c->row++;
    return 1;
}
static void cursor_close(TableCursor *c) { c->closed = 1; }

static int parse_u64(const char *s, unsigned long long *v) {
    if (!s || !*s) return -1;
    char *end = NULL; unsigned long long x = strtoull(s, &end, 10);
    if (*end) return -1; *v = x; return 0;
}

static int parse_columns(const HoloTableSchema *schema, const char *csv,
                         size_t *indexes, size_t *count) {
    *count = 0;
    if (csv == NULL) {
        for (size_t i = 0; i < schema->column_count; i++) indexes[(*count)++] = i;
        return 0;
    }
    const char *p = csv;
    while (*p) {
        const char *comma = strchr(p, ',');
        size_t n = comma ? (size_t)(comma - p) : strlen(p);
        char name[128];
        if (n == 0 || n >= sizeof(name) || *count >= MAX_COLUMNS) return -1;
        memcpy(name, p, n); name[n] = '\0';
        int idx = holo_table_column_index(schema, name);
        if (idx < 0) return -1;
        indexes[(*count)++] = (size_t)idx;
        if (!comma) break;
        p = comma + 1;
    }
    return *count > 0 ? 0 : -1;
}

static int emit_row(FILE *out, const HoloTableSchema *schema, const char *row,
                    size_t len, const size_t *indexes, size_t count) {
    if (count > 1 || len > 0) {}
    fputc('{', out);
    for (size_t i = 0; i < count; i++) {
        if (i) fputc(',', out);
        size_t c = indexes[i];
        json_escape(out, (const unsigned char *)schema->columns[c].name,
                    strlen(schema->columns[c].name));
        fputc(':', out);
        size_t cap = len + 1;
        char *field = (char *)malloc(cap);
        if (field == NULL) return -1;
        if (holo_table_field(schema, row, len, c, field, cap) != 0) { free(field); return -1; }
        if (schema->columns[c].is_integer && field[0] != '\0') {
            char *end = NULL;
            long long v = strtoll(field, &end, 10);
            if (end != field && *end == '\0') fprintf(out, "%lld", v);
            else json_escape(out, (const unsigned char *)field, strlen(field));
        } else {
            json_escape(out, (const unsigned char *)field, strlen(field));
        }
        free(field);
    }
    fputc('}', out);
    return 0;
}

static int cell_matches(const HoloTableSchema *schema, size_t col,
                        const char *row, size_t len, const char *wanted) {
    char *field = (char *)malloc(len + 1);
    if (field == NULL) return -1;
    if (holo_table_field(schema, row, len, col, field, len + 1) != 0) { free(field); return -1; }
    int match;
    if (schema->columns[col].is_integer && wanted[0] != '\0') {
        char *e1 = NULL, *e2 = NULL;
        long long a = strtoll(field, &e1, 10), b = strtoll(wanted, &e2, 10);
        match = field[0] != '\0' && e1 != field && *e1 == '\0' &&
                e2 != wanted && *e2 == '\0' && a == b;
    } else {
        match = strcmp(field, wanted) == 0;
    }
    free(field);
    return match;
}

static void emit_capabilities(void) {
    puts("{\"kind\":\"table\",\"schema_source\":\"table.json\",\"operations\":["
         "{\"name\":\"schema\",\"support\":\"native\"},"
         "{\"name\":\"scan\",\"support\":\"native\",\"ordered\":true},"
         "{\"name\":\"lookup\",\"support\":\"native\",\"access\":\"full_scan\"},"
         "{\"name\":\"cursor\",\"support\":\"native\",\"early_close\":true,\"cancel_flag\":\"--abort-after\"},"
         "{\"name\":\"join\",\"support\":\"fallback-original-engine\"},"
         "{\"name\":\"aggregate\",\"support\":\"fallback-original-engine\"},"
         "{\"name\":\"order_by\",\"support\":\"fallback-original-engine\"},"
         "{\"name\":\"text_match\",\"support\":\"fallback-original-engine\"}],"
         "\"abi_changed\":false}");
}

int holo_pilot_table_main(int argc, const char *const *argv) {
#ifdef _WIN32
    _setmode(_fileno(stdout), _O_BINARY);
#endif
    if (argc < 4) goto usage;
    const char *sub = argv[3];
    if (strcmp(sub, "capabilities") == 0 && argc == 4) { emit_capabilities(); return 0; }
    if (argc < 8) goto usage;
    const char *store_dir = argv[4];
    if (strcmp(argv[5], "--units") != 0) goto usage;
    const char *units_dir = argv[6];
    const char *table_name = argv[7];
    const char *lookup_col = NULL, *lookup_val = NULL, *cols_csv = NULL;
    int lines = 0; unsigned long long offset = 0, limit = (unsigned long long)-1;
    unsigned long long abort_after = (unsigned long long)-1;
    unsigned long long pause_ms = 0;
    int start = 8;
    if (strcmp(sub, "lookup") == 0) {
        if (argc < 10) goto usage;
        lookup_col = argv[8]; lookup_val = argv[9]; start = 10;
    }
    for (int i = start; i < argc; i++) {
        if (strcmp(argv[i], "--lines") == 0) lines = 1;
        else if (strcmp(argv[i], "--columns") == 0 && i + 1 < argc) cols_csv = argv[++i];
        else if (strcmp(argv[i], "--offset") == 0 && i + 1 < argc) { if (parse_u64(argv[++i], &offset)) goto usage; }
        else if (strcmp(argv[i], "--limit") == 0 && i + 1 < argc) { if (parse_u64(argv[++i], &limit)) goto usage; }
        else if (strcmp(argv[i], "--abort-after") == 0 && i + 1 < argc) { if (parse_u64(argv[++i], &abort_after)) goto usage; }
        else if (strcmp(argv[i], "--pause-ms") == 0 && i + 1 < argc) { if (parse_u64(argv[++i], &pause_ms)) goto usage; }
        else goto usage;
    }
    if (strcmp(sub, "schema") != 0 && strcmp(sub, "scan") != 0 && strcmp(sub, "lookup") != 0) goto usage;
    TableAdapter a;
    if (adapter_open(&a, store_dir, units_dir, table_name) != 0) {
        fprintf(stderr, "pilot table: %s\n", a.error); adapter_close(&a); return 1;
    }
    int rc = 1;
    if (strcmp(sub, "schema") == 0) {
        printf("{\"kind\":\"table\",\"table\":");
        json_escape(stdout, (const unsigned char *)a.schema.name, strlen(a.schema.name));
        printf(",\"snapshot_sha256\":\"%s\",\"rows\":%zu,\"header_rows\":1,"
               "\"delimiter\":", a.snapshot, a.data_rows);
        char d[2] = {a.schema.delimiter, 0}; json_escape(stdout, (const unsigned char *)d, 1);
        fputs(",\"columns\":[", stdout);
        for (size_t c = 0; c < a.schema.column_count; c++) {
            if (c) fputc(',', stdout);
            fputs("{\"name\":", stdout);
            json_escape(stdout, (const unsigned char *)a.schema.columns[c].name,
                        strlen(a.schema.columns[c].name));
            printf(",\"type\":\"%s\",\"nullable_by_empty\":true}",
                   a.schema.columns[c].is_integer ? "integer" : "text");
        }
        fputs("]}\n", stdout); rc = 0;
    } else {
        size_t indexes[MAX_COLUMNS], count = 0;
        if (parse_columns(&a.schema, cols_csv, indexes, &count) != 0) {
            fprintf(stderr, "pilot table: unknown or invalid projection column\n");
            adapter_close(&a); return 1;
        }
        if (strcmp(sub, "lookup") == 0) {
            int col = holo_table_column_index(&a.schema, lookup_col);
            if (col < 0) { fprintf(stderr, "pilot table: unknown lookup column '%s'\n", lookup_col); adapter_close(&a); return 1; }
            TableCursor c = {&a, 1, a.rows, 0};
            size_t cap = 64, matched = 0;
            size_t *hits = (size_t *)malloc(cap * sizeof(size_t));
            if (hits == NULL) { fprintf(stderr, "pilot table: out of memory\n"); adapter_close(&a); return 1; }
            const uint8_t *data = NULL; size_t len = 0;
            int step;
            while ((step = cursor_next(&c, &data, &len)) == 1) {
                int m = cell_matches(&a.schema, (size_t)col, (const char *)data, len, lookup_val);
                if (m < 0) { step = -1; break; }
                if (m) {
                    if (matched == cap) {
                        cap *= 2;
                        size_t *grown = (size_t *)realloc(hits, cap * sizeof(size_t));
                        if (grown == NULL) { step = -1; break; }
                        hits = grown;
                    }
                    hits[matched++] = c.row - 1;
                }
            }
            if (step < 0) {
                fprintf(stderr, "pilot table: %s\n", a.error);
            } else {
                printf("{\"kind\":\"table\",\"operation\":\"lookup\",\"table\":");
                json_escape(stdout, (const unsigned char *)a.schema.name, strlen(a.schema.name));
                fputs(",\"snapshot_sha256\":\"", stdout); fputs(a.snapshot, stdout);
                fputs("\",\"column\":", stdout);
                json_escape(stdout, (const unsigned char *)lookup_col, strlen(lookup_col));
                fputs(",\"value\":", stdout); json_escape(stdout, (const unsigned char *)lookup_val, strlen(lookup_val));
                printf(",\"access\":\"full_scan\",\"matched\":%zu,\"rows\":[", matched);
                int emitted = 0;
                int output_error = 0;
                for (size_t i = 0; i < matched; i++) {
                    if ((unsigned long long)i < offset) continue;
                    if ((unsigned long long)emitted >= limit) break;
                    if (validate_row(&a, hits[i], &data, &len, a.error, sizeof(a.error)) != 0) {
                        fprintf(stderr, "pilot table: %s\n", a.error); output_error = 1; break;
                    }
                    if (emitted) fputc(',', stdout);
                    if (emit_row(stdout, &a.schema, (const char *)data, len, indexes, count) != 0) {
                        fprintf(stderr, "pilot table: field decoding failed\n"); output_error = 1; break;
                    }
                    emitted++;
                }
                fputs("]}\n", stdout);
                rc = output_error ? 1 : 0;
            }
            free(hits);
        } else {
            size_t first = offset >= (unsigned long long)a.data_rows ? a.rows : (size_t)offset + 1;
            size_t remaining = a.rows - first;
            size_t end = limit < remaining ? first + (size_t)limit : a.rows;
            TableCursor c = {&a, first, end, 0};
            int emitted = 0;
            if (!lines) fputc('[', stdout);
            while (1) {
                const uint8_t *data = NULL; size_t len = 0;
                int step = cursor_next(&c, &data, &len);
                if (step < 0) { fprintf(stderr, "pilot table: %s\n", a.error); rc = 1; break; }
                if (step == 0) { rc = 0; break; }
                if (lines) {
                    if (emit_row(stdout, &a.schema, (const char *)data, len, indexes, count) != 0) { rc = 1; break; }
                    fputc('\n', stdout);
                } else {
                    if (emitted) fputc(',', stdout);
                    if (emit_row(stdout, &a.schema, (const char *)data, len, indexes, count) != 0) { rc = 1; break; }
                }
                emitted++;
                if (pause_ms) pilot_pause(pause_ms);
                if ((unsigned long long)emitted >= abort_after && c.row < c.end) {
                    fprintf(stderr, "pilot table: consumer closed cursor after %d row(s)\n", emitted);
                    rc = 0; break;
                }
            }
            if (!lines) fputs("]\n", stdout);
            cursor_close(&c);
        }
    }
    adapter_close(&a);
    return rc;
usage:
    fputs("usage: holotheca pilot table schema|scan|lookup <store> --units <units> <table> ...\n", stderr);
    return 2;
}
