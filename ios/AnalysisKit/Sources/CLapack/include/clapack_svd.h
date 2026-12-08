#pragma once

/// The right singular vector of the smallest singular value of an m x 2 matrix (row-major `q`),
/// as numpy.linalg.svd(q, full_matrices=False)[2][-1] gives it on macOS and iOS, where numpy
/// calls Accelerate's dgesdd: same routine, same sign. Returns 0 where Accelerate is missing
/// (Linux), and the caller then uses its own eigenvector.
int ak_svd_last_vector_2col(const double *q, long m, double *out);
