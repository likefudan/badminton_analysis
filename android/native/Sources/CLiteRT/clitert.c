#include "CLiteRT.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// CPU options as LiteRT's own (header-only) LrtCpuOptions would make them: opaque options with the
// identifier "xnnpack" and a TOML payload (litert/c/options/litert_cpu_options.cc, v2.4.2).
LiteRtStatus BAAddCpuThreads(LiteRtOptions options, int threads) {
    char text[64];
    snprintf(text, sizeof text, "num_threads = %d\n", threads);
    char *payload = strdup(text);
    LiteRtOpaqueOptions opaque = NULL;
    LiteRtStatus s = LiteRtCreateOpaqueOptions("xnnpack", payload, free, &opaque);
    if (s != kLiteRtStatusOk) { free(payload); return s; }
    return LiteRtAddOpaqueOptions(options, opaque);
}
