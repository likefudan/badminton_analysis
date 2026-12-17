#pragma once
// LiteRT's C API (google-ai-edge/LiteRT v2.4.2, Apache 2.0, headers copied unchanged; build_config.h is
// its config/build_config_gpu_npu.h). The library, libLiteRt.so, comes from the Maven package
// com.google.ai.edge.litert:litert of the same version (app/build.gradle.kts, scripts/android/build_native.sh).
#include "litert/c/litert_common.h"
#include "litert/c/litert_environment.h"
#include "litert/c/litert_model.h"
#include "litert/c/litert_options.h"
#include "litert/c/litert_compiled_model.h"
#include "litert/c/litert_tensor_buffer.h"
#include "litert/c/litert_tensor_buffer_requirements.h"
#include "litert/c/litert_opaque_options.h"

/// num_threads for the CPU (XNNPACK) path; clitert.c.
LiteRtStatus BAAddCpuThreads(LiteRtOptions options, int threads);
