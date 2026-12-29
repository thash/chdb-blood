/* SPDX-License-Identifier: Apache-2.0 */

/* The two structs of the Arrow C Data Interface, written out from its
   specification (https://arrow.apache.org/docs/format/CDataInterface.html).
   chdb.h only forward-declares them, so this header is what the Blood
   declarations of their layout are compared with by check_bindings.sh.
   Nothing links or includes it. */
#include <stdint.h>

struct ArrowSchema {
    const char *format;
    const char *name;
    const char *metadata;
    int64_t flags;
    int64_t n_children;
    struct ArrowSchema **children;
    struct ArrowSchema *dictionary;
    void (*release)(struct ArrowSchema *);
    void *private_data;
};

struct ArrowArray {
    int64_t length;
    int64_t null_count;
    int64_t offset;
    int64_t n_buffers;
    int64_t n_children;
    const void **buffers;
    struct ArrowArray **children;
    struct ArrowArray *dictionary;
    void (*release)(struct ArrowArray *);
    void *private_data;
};
