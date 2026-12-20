/* SPDX-License-Identifier: Apache-2.0 */
/*
 * WP08 source pilot — CLI orchestration only.
 *
 * Argument parsing, source selection, execution and output are separate stages.
 * The pilot entry is private (`holotheca pilot ...`); it does not alter the
 * default `sql` command, plugin ABI 4, or any component C API.
 *
 *   pilot sql [--mode original|pilot|off] [--lines] [--abort-after N]
 *             <store-dir> [--units <dir>] "<SELECT ...>"
 *
 * original/off call holo_sql_run exactly like the default path. pilot opens a
 * cursor and owns exactly one close on success, error or simulated consumer
 * stop. `--mode off` is the rollback switch.
 */
#include "holo/sql.h"
#include "holo/store.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

typedef struct PilotSqlOptions {
    int pilot;
    int lines;
    long abort_after; /* -1 = consume to EOF */
    int backend;      /* -1 = default */
    const char *store_dir;
    const char *units_dir;
    const char *statement;
} PilotSqlOptions;

typedef struct PilotRun {
    HoloStore *store;
    HoloSqlTables *tables;
    HoloSqlCursor *cursor;
    int cursor_closed;
    char error[1024];
} PilotRun;

static int usage(void) {
    fputs("pilot: usage holotheca pilot sql [--mode original|pilot|off] [--lines]\n"
          "       [--abort-after N] [--backend auto|scan|legacy|v1]\n"
          "       <store-dir> [--units <dir>] \"SELECT ...\"\n", stderr);
    return 2;
}

static int parse_backend(const char *s) {
    if (strcmp(s, "auto") == 0) return 0;
    if (strcmp(s, "scan") == 0) return 1;
    if (strcmp(s, "legacy") == 0) return 2;
    if (strcmp(s, "v1") == 0) return 3;
    return -1;
}

/* Stage 1: parse arguments and choose data source. No store is opened here. */
static int parse_sql_options(int argc, const char *const *argv,
                             PilotSqlOptions *opt) {
    memset(opt, 0, sizeof(*opt));
    opt->abort_after = -1;
    opt->backend = -1;
    opt->pilot = 0;
    for (int i = 3; i < argc; i++) {
        const char *a = argv[i];
        if (strcmp(a, "--mode") == 0 && i + 1 < argc) {
            const char *m = argv[++i];
            if (strcmp(m, "pilot") == 0) opt->pilot = 1;
            else if (strcmp(m, "original") == 0 || strcmp(m, "off") == 0) opt->pilot = 0;
            else return -1;
        } else if (strcmp(a, "--lines") == 0) {
            opt->lines = 1;
        } else if (strcmp(a, "--abort-after") == 0 && i + 1 < argc) {
            char *end = NULL;
            long n = strtol(argv[++i], &end, 10);
            if (end == argv[i] || *end != '\0' || n < 0) return -1;
            opt->abort_after = n;
        } else if (strcmp(a, "--units") == 0 && i + 1 < argc) {
            if (opt->units_dir != NULL) return -1;
            opt->units_dir = argv[++i];
        } else if (strcmp(a, "--backend") == 0 && i + 1 < argc) {
            opt->backend = parse_backend(argv[++i]);
            if (opt->backend < 0) return -1;
        } else if (a[0] == '-' && a[1] == '-') {
            return -1;
        } else if (opt->store_dir == NULL) {
            opt->store_dir = a;
        } else if (opt->statement == NULL) {
            opt->statement = a;
        } else {
            return -1;
        }
    }
    if (opt->store_dir == NULL || opt->statement == NULL) return -1;
    if (opt->abort_after >= 0 && !opt->pilot) return -1;
    return 0;
}

/* Stage 2: open exactly one selected source (and its optional table catalog). */
static int open_source(PilotRun *run, const PilotSqlOptions *opt) {
    memset(run, 0, sizeof(*run));
    run->store = holo_store_open(opt->store_dir, run->error, sizeof(run->error));
    if (run->store == NULL) return -1;
    if (opt->backend >= 0) {
        (void)holo_store_set_text_backend(run->store, opt->backend);
    }
    if (opt->units_dir != NULL) {
        run->tables = holo_sql_tables_open(run->store, opt->units_dir,
                                           run->error, sizeof(run->error));
        if (run->tables == NULL) {
            holo_store_free(run->store);
            run->store = NULL;
            return -1;
        }
    }
    return 0;
}

static void close_cursor_once(PilotRun *run) {
    if (run->cursor != NULL && !run->cursor_closed) {
        holo_sql_cursor_close(run->cursor);
        run->cursor = NULL;
        run->cursor_closed = 1;
    }
}

static void close_source(PilotRun *run) {
    close_cursor_once(run);
    if (run->tables != NULL) {
        holo_sql_tables_free(run->tables);
        run->tables = NULL;
    }
    if (run->store != NULL) {
        holo_store_free(run->store);
        run->store = NULL;
    }
}

static void emit_degraded(HoloStore *store) {
    if (store != NULL && holo_store_last_query_status(store) == 1) {
        fprintf(stderr, "sql: degraded: %s\n",
                holo_store_last_query_reason(store));
    }
}

/* Original/rollback path. Default CLI and pilot share this exact C call. */
static int execute_original(PilotRun *run, const PilotSqlOptions *opt) {
    if (opt->lines) {
        run->cursor = holo_sql_cursor_open(run->store, run->tables, opt->statement,
                                           run->error, sizeof(run->error));
        if (run->cursor == NULL) return -1;
        char row[65536];
        long emitted = 0;
        while (1) {
            int step = holo_sql_cursor_next(run->cursor, row, sizeof(row),
                                            run->error, sizeof(run->error));
            if (step < 0) {
                close_cursor_once(run);
                return -1;
            }
            if (step == 0) break;
            fputs(row, stdout);
            fputc('\n', stdout);
            emitted++;
        }
        close_cursor_once(run);
        (void)emitted;
        emit_degraded(run->store);
        return 0;
    }
    char *out = (char *)malloc(1024 * 1024);
    if (out == NULL) {
        snprintf(run->error, sizeof(run->error), "out of memory");
        return -1;
    }
    int rc = holo_sql_run_with_tables(run->store, run->tables, opt->statement,
                                      out, 1024 * 1024, run->error,
                                      sizeof(run->error));
    if (rc == 0) {
        fputs(out, stdout);
        emit_degraded(run->store);
    }
    free(out);
    return rc;
}

/* Pilot path: a cursor-only output pipeline with exactly one owning close. */
static int execute_pilot(PilotRun *run, const PilotSqlOptions *opt) {
    const char *p = opt->statement;
    while (*p && isspace((unsigned char)*p)) p++;
    if (strlen(p) >= 7) {
        static const char word[] = "explain";
        int match = 1;
        for (int i = 0; i < 7; i++)
            if (tolower((unsigned char)p[i]) != word[i]) { match = 0; break; }
        if (match && (p[7] == '\0' || isspace((unsigned char)p[7]))) {
            /* EXPLAIN is a plan document, not a cursor result.  Pilot mode
             * explicitly falls back to the original planner/output path so
             * it cannot silently execute an EXPLAIN query as SELECT. */
            PilotSqlOptions plan = *opt;
            plan.lines = 0;
            plan.abort_after = -1;
            return execute_original(run, &plan);
        }
    }
    run->cursor = holo_sql_cursor_open(run->store, run->tables, opt->statement,
                                       run->error, sizeof(run->error));
    if (run->cursor == NULL) return -1;
    char row[65536];
    long emitted = 0;
    int rc = 0;
    if (!opt->lines) fputc('[', stdout);
    while (1) {
        if (opt->abort_after >= 0 && emitted >= opt->abort_after) {
            close_cursor_once(run);
            fprintf(stderr, "pilot: consumer closed cursor after %ld row(s)\n", emitted);
            break;
        }
        int step = holo_sql_cursor_next(run->cursor, row, sizeof(row),
                                        run->error, sizeof(run->error));
        if (step < 0) {
            rc = -1;
            break;
        }
        if (step == 0) break;
        if (opt->lines) {
            fputs(row, stdout);
            fputc('\n', stdout);
        } else {
            if (emitted > 0) fputc(',', stdout);
            fputs(row, stdout);
        }
        emitted++;
    }
    if (!opt->lines) fputs("]\n", stdout);
    /* close_cursor_once is idempotent: normal EOF, error and early abort all
     * converge here and release the cursor exactly once. */
    close_cursor_once(run);
    if (rc == 0) emit_degraded(run->store);
    return rc;
}

int holo_pilot_main(int argc, const char *const *argv) {
#ifdef _WIN32
    _setmode(_fileno(stdout), _O_BINARY);
    _setmode(_fileno(stderr), _O_BINARY);
#endif
    extern int holo_pilot_store_main(int, const char *const *);
    extern int holo_pilot_table_main(int, const char *const *);
    if (argc >= 3 && strcmp(argv[2], "store") == 0)
        return holo_pilot_store_main(argc, argv);
    if (argc >= 3 && strcmp(argv[2], "table") == 0)
        return holo_pilot_table_main(argc, argv);
    if (argc < 4 || strcmp(argv[2], "sql") != 0) return usage();
    PilotSqlOptions opt;
    if (parse_sql_options(argc, argv, &opt) != 0) return usage();
    PilotRun run;
    if (open_source(&run, &opt) != 0) {
        fprintf(stderr, "pilot sql: %s\n", run.error);
        close_source(&run);
        return 1;
    }
    int rc = opt.pilot ? execute_pilot(&run, &opt) : execute_original(&run, &opt);
    if (rc != 0) fprintf(stderr, "pilot sql: %s\n", run.error);
    close_source(&run);
    return rc == 0 ? 0 : 1;
}
