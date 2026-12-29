// SPDX-License-Identifier: Apache-2.0

// Stage 1 baseline: the same calls, in the same order, as
// examples/select1/main.blood. If this prints "1" and the Blood program does
// not, the problem is on the Blood side; if this fails too, it is chDB or the
// installation.
//
// Build: cc -Wall -Wextra -o select1 c/select1.c -lchdb

#define _DEFAULT_SOURCE // for usleep() when compiling with -std=c11

#include <chdb.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(void)
{
    const char * sql = "SELECT 1";
    const char * format = "CSV";
    int code = 1;

    chdb_database db = NULL;
    chdb_connection conn = NULL;
    chdb_result * result = NULL;

    chdb_state opened = chdb_open(NULL, NULL, &db);
    if (db == NULL)
    {
        fprintf(stderr, "select1: chdb_open failed with state %d\n", (int)opened);
        goto done;
    }

    chdb_state connected = chdb_connect_database(db, NULL, &conn);
    if (conn == NULL)
    {
        fprintf(stderr, "select1: chdb_connect_database failed with state %d\n", (int)connected);
        goto done;
    }

    result = chdb_query_n(conn, sql, strlen(sql), format, strlen(format));
    if (result == NULL)
    {
        fprintf(stderr, "select1: chdb_query_n returned NULL\n");
        goto done;
    }

    const char * error = chdb_result_error(result);
    if (error != NULL)
    {
        fprintf(stderr, "select1: %s\n", error);
        goto done;
    }

    // The buffer is not NUL-terminated, so write exactly `length` bytes.
    fwrite(chdb_result_buffer(result), 1, chdb_result_length(result), stdout);
    code = 0;

done:
    // Release only what was created, in reverse order of creation.
    if (result != NULL)
        chdb_destroy_query_result(result);
    if (conn != NULL)
        chdb_close_conn(&conn);
    if (db != NULL)
        chdb_close_database(&db);
    // Every connection is closed by now, so the engine's threads can be joined.
    // chDB refuses while a background job of the connection that was just
    // closed is still finishing, so try again after a short pause.
    for (int attempt = 0; attempt < 8 && chdb_shutdown() != CHDBSuccess; attempt++)
        usleep(1000u << attempt);
    return code;
}
