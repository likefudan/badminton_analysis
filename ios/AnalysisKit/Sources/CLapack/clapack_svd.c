#include "clapack_svd.h"

#ifdef __APPLE__
#include <Accelerate/Accelerate.h>
#include <stdlib.h>

int ak_svd_last_vector_2col(const double *q, long m, double *out) {
    // numpy's _umath_linalg: a Fortran-order copy, jobz 'S', a workspace query first.
    __LAPACK_int M = m, N = 2, K = m < 2 ? m : 2, lda = m > 1 ? m : 1, ldu = lda, ldvt = 2, info = 0, lwork = -1;
    double *a = malloc(sizeof(double) * (size_t)(2 * m));
    double *s = malloc(sizeof(double) * 2), *u = malloc(sizeof(double) * (size_t)(ldu * K)), vt[4];
    __LAPACK_int *iwork = malloc(sizeof(__LAPACK_int) * 8 * 2);
    for (long i = 0; i < m; i++) { a[i] = q[2 * i]; a[m + i] = q[2 * i + 1]; }
    double query = 0;
    dgesdd_("S", &M, &N, a, &lda, s, u, &ldu, vt, &ldvt, &query, &lwork, iwork, &info);
    lwork = (__LAPACK_int)query;
    double *work = malloc(sizeof(double) * (size_t)(lwork > 1 ? lwork : 1));
    if (info == 0) dgesdd_("S", &M, &N, a, &lda, s, u, &ldu, vt, &ldvt, work, &lwork, iwork, &info);
    int ok = info == 0 && K == 2;
    if (ok) { out[0] = vt[1]; out[1] = vt[3]; }  // row 1 of the 2 x 2 column-major vt
    free(a); free(s); free(u); free(iwork); free(work);
    return ok;
}
#else
int ak_svd_last_vector_2col(const double *q, long m, double *out) { (void)q; (void)m; (void)out; return 0; }
#endif
