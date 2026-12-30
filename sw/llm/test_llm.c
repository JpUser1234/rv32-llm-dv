// test_llm.c: host unit tests for the engine in llm.c (`make llm-unit`).
//
//   test_llm <stories260K.bin>
//
// Each check compares the engine with a reference that does not share its
// code (AGENTS.md rule 3): libm in double precision for exp and sqrt, exact
// double arithmetic for quantization and the matrix-vector product,
// published FNV-1a test vectors, and the float checkpoint itself, read here
// independently of scripts/export_model.py, for the model image. libm is
// allowed here because this file is not part of the engine.

#define LLM_LIBRARY
#include "llm.c"

#include <math.h>

static int failures;

#define CHECK(cond, ...)                                    \
    do {                                                    \
        if (!(cond)) {                                      \
            failures++;                                     \
            printf("  FAIL %s:%d: ", __FILE__, __LINE__);   \
            printf(__VA_ARGS__);                            \
            printf("\n");                                   \
        }                                                   \
    } while (0)

// xorshift32: a fixed pseudo-random sequence, so every run is the same.
static uint32_t rng = 2463534242u;
static uint32_t rnd(void)
{
    rng ^= rng << 13;
    rng ^= rng >> 17;
    rng ^= rng << 5;
    return rng;
}
static double rnd_unit(void) { return (rnd() >> 8) / 16777216.0; }      // [0, 1)

// Distance in ulps between two finite floats of the same sign.
static double ulps(float a, double exact)
{
    const float e = (float)exact;
    const double ulp = (double)nextafterf(fabsf(e), INFINITY) - fabsf(e);
    return fabs((double)a - exact) / ulp;
}

// e^x: relative error against libm's exp() in double precision. Bound: the
// Taylor remainder (1.2e-7) plus about 12 roundings of 6e-8 in the
// polynomial and the scaling, rounded up to 1e-6.
static void test_exp(void)
{
    double worst = 0.0, worst_x = 0.0;
    for (int i = 0; i <= 2000000; i++) {
        const float xv = (float)(-87.3 + 176.0 * i / 2000000.0);
        if (xv > 88.72f) break;
        const double rel = fabs((double)f_exp(xv) - exp((double)xv)) / exp((double)xv);
        if (rel > worst) {
            worst = rel;
            worst_x = xv;
        }
    }
    printf("  exp: max relative error %.3g (at x = %.6g) over [-87.3, 88.7]\n", worst, worst_x);
    CHECK(worst < 1e-6, "exp relative error %.3g at %.9g", worst, worst_x);
    CHECK(f_exp(0.0f) == 1.0f, "exp(0) = %.9g", (double)f_exp(0.0f));
    CHECK(f_exp(-100.0f) == 0.0f, "exp(-100) = %.9g", (double)f_exp(-100.0f));
    CHECK(isinf(f_exp(100.0f)), "exp(100) = %.9g", (double)f_exp(100.0f));
}

// sqrt: at most 1 ulp from the correctly rounded result, over the range that
// rmsnorm meets (its argument is at least 1e-5) and far beyond.
static void test_sqrt(void)
{
    double worst = 0.0, worst_x = 0.0;
    for (int i = 0; i < 1000000; i++) {
        const float xv = (float)pow(10.0, -6.0 + 12.0 * rnd_unit());
        const double u = ulps(f_sqrt(xv), sqrt((double)xv));
        if (u > worst) {
            worst = u;
            worst_x = xv;
        }
    }
    printf("  sqrt: max error %.3g ulp over [1e-6, 1e6]\n", worst);
    CHECK(worst <= 1.0, "sqrt error %.3g ulp at %.9g", worst, worst_x);
}

// quantize: every element within half a step (plus float rounding), the
// largest magnitude maps to +-127, a zero vector to zeros and scale 0.
static void test_quantize(void)
{
    float xv[HIDDEN];
    int8_t qv[HIDDEN];
    double worst = 0.0;
    for (int trial = 0; trial < 20000; trial++) {
        const int n = trial % 2 ? HIDDEN : HEAD_SIZE;
        const double mag = pow(10.0, -4.0 + 8.0 * rnd_unit());
        int imax = 0;
        for (int j = 0; j < n; j++) {
            xv[j] = (float)((rnd_unit() * 2.0 - 1.0) * mag);
            if (trial % 7 == 0 && j % 3 == 0) xv[j] = 0.0f;
            if (fabsf(xv[j]) > fabsf(xv[imax])) imax = j;
        }
        const float s = quantize(qv, xv, n);
        CHECK(s == fabsf(xv[imax]) / 127.0f, "scale");
        CHECK(qv[imax] == (xv[imax] < 0 ? -127 : 127), "largest element -> %d", qv[imax]);
        for (int j = 0; j < n; j++) {
            const double err = fabs((double)xv[j] - (double)qv[j] * s) / s;    // in steps
            if (err > worst) worst = err;
        }
    }
    printf("  quantize: max error %.6f steps (bound 0.5 + rounding)\n", worst);
    CHECK(worst <= 0.5 + 1e-5, "quantization error %.9f steps", worst);
    for (int j = 0; j < HIDDEN; j++) xv[j] = 0.0f;
    CHECK(quantize(qv, xv, HIDDEN) == 0.0f && qv[0] == 0 && qv[HIDDEN - 1] == 0, "zero vector");
}

// matvec: the int32 sum is exact; the result is acc * ws * xs with two float
// roundings, so it is within 2^-23 relative of the exact product.
static void test_matvec(void)
{
    static int8_t w[HIDDEN * HIDDEN], xv[HIDDEN];
    float ws[HIDDEN], out[HIDDEN];
    double worst = 0.0;
    for (int trial = 0; trial < 200; trial++) {
        const int n = trial % 2 ? HIDDEN : DIM, d = trial % 3 ? DIM : HIDDEN;
        for (int i = 0; i < n * d; i++) w[i] = (int8_t)((int)(rnd() % 255) - 127);
        for (int j = 0; j < n; j++) xv[j] = (int8_t)((int)(rnd() % 255) - 127);
        if (trial == 0) for (int i = 0; i < n * d; i++) w[i] = xv[i % n] = 127;   // largest sum
        for (int i = 0; i < d; i++) ws[i] = (float)(rnd_unit() * 0.1 + 1e-4);
        const float xs = (float)(rnd_unit() + 1e-3);
        matvec(out, xv, xs, w, ws, n, d);
        for (int i = 0; i < d; i++) {
            long long acc = 0;
            for (int j = 0; j < n; j++) acc += (long long)w[i * n + j] * xv[j];
            const double exact = (double)acc * ws[i] * xs;
            if (exact != 0.0) {
                const double rel = fabs(out[i] - exact) / fabs(exact);
                if (rel > worst) worst = rel;
            } else {
                CHECK(out[i] == 0.0f, "zero row sum");
            }
        }
    }
    printf("  matvec: max relative error %.3g (bound 2^-23 = 1.19e-7)\n", worst);
    CHECK(worst <= 1.0 / 8388608.0, "matvec relative error %.3g", worst);
}

// FNV-1a 32-bit test vectors from its authors (Fowler, Noll, Vo).
static void test_fnv(void)
{
    const struct { const char *s; uint32_t h; } v[] = {
        {"", 0x811c9dc5u}, {"a", 0xe40c292cu}, {"foobar", 0xbf9cf968u},
    };
    for (size_t i = 0; i < sizeof v / sizeof v[0]; i++) {
        uint32_t h = 2166136261u;
        for (const char *c = v[i].s; *c; c++) h = fnv1a_byte(h, (uint8_t)*c);
        CHECK(h == v[i].h, "fnv1a(\"%s\") = %08x, expected %08x", v[i].s, h, v[i].h);
    }
    // a float goes in as its four little-endian bytes: 1.0f is 00 00 80 3f
    const float one = 1.0f;
    uint32_t h = 2166136261u;
    const uint8_t bytes[4] = {0x00, 0x00, 0x80, 0x3f};
    for (int i = 0; i < 4; i++) h = fnv1a_byte(h, bytes[i]);
    CHECK(fnv1a_floats(2166136261u, &one, 1) == h, "fnv1a of 1.0f");
    printf("  fnv1a: published test vectors and byte order\n");
}

static void test_argmax(void)
{
    const float a[5] = {-3.0f, 2.0f, -1.0f, 2.0f, 1.0f};
    CHECK(argmax(a, 5) == 1, "a tie goes to the first index, like sample_argmax");
    const float b[3] = {-5.0f, -4.0f, -6.0f};
    CHECK(argmax(b, 3) == 1, "all negative");
    printf("  argmax: ties go to the first index\n");
}

static char captured[256];
static size_t n_captured;
static void capture(char c)
{
    if (n_captured + 1 < sizeof captured) captured[n_captured++] = c;
    captured[n_captured] = '\0';
}

// The decoded prompt, raw-byte tokens and the leading space after BOS,
// compared with what llama2.c's decode() and safe_printf() print.
static void test_text(void)
{
    out_hook = capture;
    n_captured = 0;
    for (int i = 1; i < N_PROMPT; i++) print_piece(prompt[i - 1], prompt[i]);
    CHECK(!strcmp(captured, "Once upon a time"), "prompt decodes to \"%s\"", captured);

    n_captured = 0;
    print_piece(0, 3 + '\n');            // <0x0A>: byte tokens are ids 3 to 258
    print_piece(0, 3 + 0x01);            // <0x01>: not printable, skipped
    print_piece(0, 3 + 'A');
    CHECK(!strcmp(captured, "\nA"), "raw bytes print as \"%s\"", captured);
    out_hook = NULL;
    printf("  text: prompt \"Once upon a time\", raw-byte tokens\n");
}

// The model image against the float checkpoint, read independently of the
// exporter (llama2.c's layout, run.c memory_map_weights): every int8 weight
// times its row scale is within half a step of the float weight, the RMS
// weights are copied exactly, and the RoPE tables hold cos and sin.
static long compare_matrix(const float *f, const int8_t *qm, const float *qs, int rows, int cols,
                           const char *name, int layer)
{
    long n = 0;
    for (int r = 0; r < rows; r++) {
        for (int c = 0; c < cols; c++, n++) {
            const double deq = (double)qm[r * cols + c] * qs[r];
            if (fabs(deq - f[r * cols + c]) > 0.5 * qs[r] * (1 + 1e-6)) {
                CHECK(0, "%s[%d] row %d col %d: %.9g vs %.9g", name, layer, r, c, deq,
                      (double)f[r * cols + c]);
                return n;
            }
        }
    }
    return n;
}

static void test_image(const char *checkpoint)
{
    FILE *fp = fopen(checkpoint, "rb");
    if (!fp) {
        CHECK(0, "cannot open %s", checkpoint);
        return;
    }
    int cfg[7];
    CHECK(fread(cfg, sizeof cfg, 1, fp) == 1, "header");
    const int expect[7] = {DIM, HIDDEN, N_LAYERS, N_HEADS, N_KV_HEADS, VOCAB, 512};
    for (int i = 0; i < 7; i++) CHECK(cfg[i] == expect[i], "checkpoint header[%d] = %d", i, cfg[i]);
    static float w[300000];
    const size_t nw = fread(w, sizeof(float), sizeof w / sizeof w[0], fp);
    fclose(fp);
    CHECK(nw == 264128, "checkpoint has %zu floats, expected 264128", nw);

    const int L = N_LAYERS;
    const float *emb = w;
    const float *rms_att = emb + VOCAB * DIM, *wq = rms_att + L * DIM;
    const float *wk = wq + L * DIM * DIM, *wv = wk + L * KV_DIM * DIM;
    const float *wo = wv + L * KV_DIM * DIM, *rms_ffn = wo + L * DIM * DIM;
    const float *w1 = rms_ffn + L * DIM, *w2 = w1 + L * HIDDEN * DIM;
    const float *w3 = w2 + L * DIM * HIDDEN, *rms_final = w3 + L * HIDDEN * DIM;

    long n = compare_matrix(emb, M.tok_q, M.tok_s, VOCAB, DIM, "tok_emb", 0);
    for (int l = 0; l < L; l++) {
        const Layer *ly = &M.layer[l];
        n += compare_matrix(wq + l * DIM * DIM, ly->wq, ly->sq, DIM, DIM, "wq", l);
        n += compare_matrix(wk + l * KV_DIM * DIM, ly->wk, ly->sk, KV_DIM, DIM, "wk", l);
        n += compare_matrix(wv + l * KV_DIM * DIM, ly->wv, ly->sv, KV_DIM, DIM, "wv", l);
        n += compare_matrix(wo + l * DIM * DIM, ly->wo, ly->so, DIM, DIM, "wo", l);
        n += compare_matrix(w1 + l * HIDDEN * DIM, ly->w1, ly->s1, HIDDEN, DIM, "w1", l);
        n += compare_matrix(w2 + l * DIM * HIDDEN, ly->w2, ly->s2, DIM, HIDDEN, "w2", l);
        n += compare_matrix(w3 + l * HIDDEN * DIM, ly->w3, ly->s3, HIDDEN, DIM, "w3", l);
        for (int j = 0; j < DIM; j++) {
            CHECK(ly->rms_att[j] == rms_att[l * DIM + j], "rms_att[%d][%d]", l, j);
            CHECK(ly->rms_ffn[j] == rms_ffn[l * DIM + j], "rms_ffn[%d][%d]", l, j);
        }
    }
    for (int j = 0; j < DIM; j++) CHECK(M.rms_final[j] == rms_final[j], "rms_final[%d]", j);

    double worst = 0.0;
    for (int pos = 0; pos < SEQ_LEN; pos++) {
        for (int f = 0; f < HEAD_SIZE / 2; f++) {
            const double angle = pos * pow(10000.0, -2.0 * f / HEAD_SIZE);
            worst = fmax(worst, fabs(M.rope_cos[pos * (HEAD_SIZE / 2) + f] - cos(angle)));
            worst = fmax(worst, fabs(M.rope_sin[pos * (HEAD_SIZE / 2) + f] - sin(angle)));
        }
    }
    CHECK(worst < 1e-7, "RoPE table error %.3g", worst);
    printf("  image: %ld int8 weights within half a step of the checkpoint (%s), "
           "RMS weights exact, RoPE error %.2g\n", n, checkpoint, worst);
}

int main(int argc, char **argv)
{
    if (argc != 2) {
        fprintf(stderr, "usage: test_llm <stories260K.bin>\n");
        return 2;
    }
    printf("test_llm: engine unit tests (host)\n");
    if (!load_model()) {
        printf("TEST FAILED: load_model: the linked image does not match the engine\n");
        return 1;
    }
    test_exp();
    test_sqrt();
    test_quantize();
    test_matvec();
    test_fnv();
    test_argmax();
    test_text();
    test_image(argv[1]);
    if (failures) {
        printf("TEST FAILED: %d check(s)\n", failures);
        return 1;
    }
    printf("TEST PASSED\n");
    return 0;
}
