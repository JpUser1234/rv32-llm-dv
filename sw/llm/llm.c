// llm.c: int8 inference engine for stories260K (ARCHITECTURE.md 9.2).
//
// One source, two builds (see `make llm`):
//   host    gcc for the machine running the flow; prints to stdout and has
//           options for the quality check (main() at the end)
//   target  rv32im/ilp32 for the core: float32 goes through GCC's soft-float
//           library, text goes out through the UART at 0x1000_0000, and the
//           result through tohost (sw/common/crt0.S)
//
// Numerics, the same in both builds:
//   - weights: int8 with one float32 scale per row (scripts/export_model.py)
//   - activations: quantized per vector before each matrix-vector product,
//     with scale max|x| / 127. The query of each head is quantized the same
//     way, for the int8 dot product with the key cache.
//   - KV cache: int8, one scale per head and position
//   - everything else: float32. exp and sqrt are written here; libm is never
//     called, because its results differ between platforms.
//   - both builds use -ffp-contract=off and no fast-math option, so each float
//     operation in the source is one IEEE-754 single-precision operation,
//     rounded to nearest even, in source order. The host's SSE unit and the
//     soft-float library then produce the same bits.
//
// A run is greedy decoding from a fixed prompt for LLM_POSITIONS positions;
// at each position the model reads one token and predicts the next. The
// text is printed as it is produced, then one line
//     [llm] positions <n> fnv1a <8 hex digits>
// with the FNV-1a hash of the bits of every logit of every position.
//
// Performance markers (`slti x0, x0, <id>`, ARCHITECTURE.md 5.2) split the
// work into regions for the perf harness: 1 embedding (and the start of each
// position), 2 rmsnorm, 3 activation quantization, 4 matrix-vector products,
// 5 RoPE, 6 attention, 7 SwiGLU, 8 residual additions, 9 hash, argmax, text.

#include <stddef.h>
#include <stdint.h>

#ifndef LLM_POSITIONS
#define LLM_POSITIONS 256
#endif

// Model shape: stories260K (ARCHITECTURE.md 9.1). The image must match it.
#define DIM        64
#define HIDDEN     172
#define N_LAYERS   5
#define N_HEADS    8
#define N_KV_HEADS 4
#define VOCAB      512
#define SEQ_LEN    256                        // context limit (ARCHITECTURE.md 9.1)
#define HEAD_SIZE  (DIM / N_HEADS)            // 8
#define KV_DIM     (HEAD_SIZE * N_KV_HEADS)   // 32
#define KV_MUL     (N_HEADS / N_KV_HEADS)     // two query heads share a key/value head
#define BOS        1

#define MODEL_MAGIC   0x384D4C52u             // "RLM8" (scripts/export_model.py)
#define MODEL_VERSION 1u

#if LLM_POSITIONS < 1 || LLM_POSITIONS > SEQ_LEN
#error "LLM_POSITIONS must be between 1 and SEQ_LEN"
#endif
#if DIM % 4 || HIDDEN % 4
#error "matvec() steps through rows 4 bytes at a time"
#endif

// "Once upon a time", encoded by llama2.c's encode() with BOS first:
//   build/llm/ref_float <model> <tokenizer> 0 "Once upon a time" --encode
// `make llm-quality` checks that the encoder still gives these ids.
static const int16_t prompt[] = {1, 403, 407, 261, 378};
#define N_PROMPT ((int)(sizeof(prompt) / sizeof(prompt[0])))

// ---------------------------------------------------------------------------
// Platform
// ---------------------------------------------------------------------------
#ifdef __riscv
#define UART_TX (*(volatile uint8_t *)0x10000000u)
static void out_char(char c) { UART_TX = (uint8_t)c; }
#define MARK(id) __asm__ volatile("slti x0, x0, %0" ::"i"(id) : "memory")
#else
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static void (*out_hook)(char);                // host tests capture the output
static void out_char(char c)
{
    if (out_hook) out_hook(c);
    else putchar(c);
}
#define MARK(id) ((void)0)
#endif

static void out_str(const char *s)
{
    while (*s) out_char(*s++);
}

static void out_uint(uint32_t v)
{
    char digits[10];
    int n = 0;
    do {
        digits[n++] = (char)('0' + v % 10u);
        v /= 10u;
    } while (v);
    while (n) out_char(digits[--n]);
}

static void out_hex(uint32_t v)
{
    for (int shift = 28; shift >= 0; shift -= 4) out_char("0123456789abcdef"[(v >> shift) & 15u]);
}

// ---------------------------------------------------------------------------
// Float helpers: bit access, exp, sqrt
// ---------------------------------------------------------------------------
typedef union {
    float f;
    uint32_t u;
} fbits;

static inline uint32_t f2u(float f)
{
    fbits b;
    b.f = f;
    return b.u;
}

static inline float u2f(uint32_t u)
{
    fbits b;
    b.u = u;
    return b.f;
}

// e^x. Write x = n ln2 + r with n the nearest integer to x / ln2, so that
// |r| <= ln2 / 2; then e^x = 2^n e^r. e^r comes from its Taylor series up to
// r^6 (the first term left out, r^7 / 7!, is at most 1.2e-7 relative: one
// float ulp), and 2^n is built directly in the exponent field. ln2 is split
// into a high part with few mantissa bits, so n * LN2_HI is exact, and a low
// part (Cody and Waite's argument reduction).
static float f_exp(float x)
{
    const float LN2_HI = 0.693359375f;        // 0x3F318000: 9 significant bits
    const float LN2_LO = -2.12194440e-4f;     // ln 2 - LN2_HI
    if (x > 88.72283f) return u2f(0x7F800000u);   // above ln(FLT_MAX): +inf
    if (x < -87.33654f) return 0.0f;              // below ln(FLT_MIN): flush to 0
    const float t = x * 1.44269504f;              // x / ln 2
    const int n = (int)((f2u(t) >> 31) ? t - 0.5f : t + 0.5f);
    const float fn = (float)n;
    float r = x - fn * LN2_HI;
    r = r - fn * LN2_LO;
    const float p = 1.0f + r * (1.0f + r * (0.5f + r * (1.66666672e-1f + r * (4.16666679e-2f
                  + r * (8.33333377e-3f + r * 1.38888892e-3f)))));
    // n is in [-126, 128]; two factors keep each exponent in range.
    const int n1 = n / 2, n2 = n - n1;
    return p * u2f((uint32_t)(n1 + 127) << 23) * u2f((uint32_t)(n2 + 127) << 23);
}

// sqrt(x) for a positive normal x. Halving the exponent bits gives a first
// guess within about 4%; Newton's step y <- (y + x / y) / 2 squares the
// relative error each time (4% -> 1e-3 -> 1e-6 -> 1e-12), so four steps
// reach the float32 rounding limit.
static float f_sqrt(float x)
{
    float y = u2f((f2u(x) >> 1) + 0x1FBD1DF5u);
    for (int i = 0; i < 4; i++) y = 0.5f * (y + x / y);
    return y;
}

// ---------------------------------------------------------------------------
// Model image (scripts/export_model.py writes it, model_blob.S links it in)
// ---------------------------------------------------------------------------
extern const uint8_t model_blob[];
extern const uint8_t model_blob_end[];

typedef struct {
    const float *rms_att, *rms_ffn;
    const int8_t *wq, *wk, *wv, *wo, *w1, *w2, *w3;      // int8, one row per output
    const float *sq, *sk, *sv, *so, *s1, *s2, *s3;       // the scale of each row
} Layer;

static struct {
    const int8_t *tok_q;          // token embedding, also the classifier
    const float *tok_s;
    Layer layer[N_LAYERS];
    const float *rms_final;
    const float *rope_cos, *rope_sin;    // [SEQ_LEN][HEAD_SIZE / 2]
    const uint32_t *vocab_off;           // [VOCAB + 1] offsets into vocab_pool
    const uint8_t *vocab_pool;
} M;

static const uint8_t *cursor;

static const void *take(uint32_t bytes)
{
    const uint8_t *p = cursor;
    cursor += (bytes + 3u) & ~3u;        // every array starts at a multiple of 4
    return p;
}

static int load_model(void)
{
    const uint32_t *h = (const uint32_t *)(const void *)model_blob;
    static const uint32_t expect[9] = {MODEL_MAGIC, MODEL_VERSION, DIM, HIDDEN, N_LAYERS,
                                       N_HEADS, N_KV_HEADS, VOCAB, SEQ_LEN};
    for (int i = 0; i < 9; i++)
        if (h[i] != expect[i]) return 0;
    if (h[9] != (uint32_t)(model_blob_end - model_blob)) return 0;

    cursor = model_blob + 40;
    M.tok_q = take(VOCAB * DIM);
    M.tok_s = take(VOCAB * 4);
    for (int l = 0; l < N_LAYERS; l++) {
        Layer *L = &M.layer[l];
        L->rms_att = take(DIM * 4);
        L->wq = take(DIM * DIM);         L->sq = take(DIM * 4);
        L->wk = take(KV_DIM * DIM);      L->sk = take(KV_DIM * 4);
        L->wv = take(KV_DIM * DIM);      L->sv = take(KV_DIM * 4);
        L->wo = take(DIM * DIM);         L->so = take(DIM * 4);
        L->rms_ffn = take(DIM * 4);
        L->w1 = take(HIDDEN * DIM);      L->s1 = take(HIDDEN * 4);
        L->w2 = take(DIM * HIDDEN);      L->s2 = take(DIM * 4);
        L->w3 = take(HIDDEN * DIM);      L->s3 = take(HIDDEN * 4);
    }
    M.rms_final = take(DIM * 4);
    M.rope_cos = take(SEQ_LEN * HEAD_SIZE / 2 * 4);
    M.rope_sin = take(SEQ_LEN * HEAD_SIZE / 2 * 4);
    M.vocab_off = take((VOCAB + 1) * 4);
    M.vocab_pool = take(M.vocab_off[VOCAB]);
    return cursor == model_blob_end && M.vocab_off[0] == 0;
}

// ---------------------------------------------------------------------------
// Kernels
// ---------------------------------------------------------------------------
// o = weight * x / rms(x), as in llama2.c's rmsnorm(); o may be x.
static void rmsnorm(float *o, const float *x, const float *weight)
{
    float ss = 0.0f;
    for (int j = 0; j < DIM; j++) ss += x[j] * x[j];
    ss = ss / (float)DIM;
    ss = ss + 1e-5f;
    ss = 1.0f / f_sqrt(ss);
    for (int j = 0; j < DIM; j++) o[j] = weight[j] * (ss * x[j]);
}

// q = round(x / scale) with scale = max|x| / 127; returns the scale.
static float quantize(int8_t *q, const float *x, int n)
{
    // For floats of the same sign, the bit patterns order like the values,
    // so max|x| is an integer maximum over the bits without the sign.
    uint32_t amax_bits = 0;
    for (int j = 0; j < n; j++) {
        const uint32_t a = f2u(x[j]) & 0x7FFFFFFFu;
        if (a > amax_bits) amax_bits = a;
    }
    if (amax_bits == 0) {
        for (int j = 0; j < n; j++) q[j] = 0;
        return 0.0f;
    }
    const float amax = u2f(amax_bits);
    const float inv = 127.0f / amax;
    for (int j = 0; j < n; j++) {
        const float v = x[j] * inv;
        int r = (int)((f2u(v) >> 31) ? v - 0.5f : v + 0.5f);   // round half away from 0
        if (r > 127) r = 127;
        if (r < -127) r = -127;
        q[j] = (int8_t)r;
    }
    return amax / 127.0f;
}

// out[i] = (sum_j w[i][j] * xq[j]) * ws[i] * xs, for i < d: an int8 matrix
// with d rows of n, times a quantized vector. The sum is exact in int32
// (at most 172 * 127 * 127 < 2^22, so its float conversion is exact too).
static void matvec(float *out, const int8_t *xq, float xs, const int8_t *w, const float *ws,
                   int n, int d)
{
    for (int i = 0; i < d; i++) {
        const int8_t *row = w + i * n;
        int32_t acc = 0;
        for (int j = 0; j < n; j += 4)
            acc += row[j] * xq[j] + row[j + 1] * xq[j + 1] + row[j + 2] * xq[j + 2]
                 + row[j + 3] * xq[j + 3];
        out[i] = (float)acc * ws[i] * xs;
    }
}

// Rotate each pair (v[i], v[i+1]) by the angle pos * theta_f, f = (i mod
// HEAD_SIZE) / 2; queries in all heads, keys in the key/value heads.
static void rotate(float *v, float c, float s)
{
    const float v0 = v[0], v1 = v[1];
    v[0] = v0 * c - v1 * s;
    v[1] = v0 * s + v1 * c;
}

static void rope(float *q, float *k, int pos)
{
    const float *c = M.rope_cos + pos * (HEAD_SIZE / 2);
    const float *s = M.rope_sin + pos * (HEAD_SIZE / 2);
    for (int i = 0; i < DIM; i += 2) {
        const int f = (i % HEAD_SIZE) / 2;
        rotate(&q[i], c[f], s[f]);
        if (i < KV_DIM) rotate(&k[i], c[f], s[f]);
    }
}

// ---------------------------------------------------------------------------
// The transformer
// ---------------------------------------------------------------------------
static struct {                          // activations of the current position
    float x[DIM], xb[DIM], xb2[DIM], q[DIM], k[KV_DIM], v[KV_DIM];
    float hb[HIDDEN], hb2[HIDDEN], att[SEQ_LEN], logits[VOCAB];
    int8_t xq[HIDDEN];                    // the quantized input of a matvec
} S;

// KV cache: int8, one scale per head and position. Position t is written
// before any read of positions up to t, so the cache needs no clearing: on
// the target it goes to .noinit, which crt0.S leaves alone (123 KB that
// would otherwise cost about 130,000 instructions of start-up).
#ifdef __riscv
#define NOINIT __attribute__((section(".noinit")))
#else
#define NOINIT
#endif
static NOINIT struct {
    int8_t key_q[N_LAYERS][SEQ_LEN][KV_DIM], val_q[N_LAYERS][SEQ_LEN][KV_DIM];
    float key_s[N_LAYERS][SEQ_LEN][N_KV_HEADS], val_s[N_LAYERS][SEQ_LEN][N_KV_HEADS];
} KV;

static float inv_sqrt_head;              // 1 / sqrt(HEAD_SIZE)

// Multi-head attention of layer l at position pos; the result goes to S.xb.
static void attention(int l, int pos)
{
    // This position's keys and values enter the cache, one scale per head.
    for (int h = 0; h < N_KV_HEADS; h++) {
        KV.key_s[l][pos][h] = quantize(&KV.key_q[l][pos][h * HEAD_SIZE], &S.k[h * HEAD_SIZE],
                                       HEAD_SIZE);
        KV.val_s[l][pos][h] = quantize(&KV.val_q[l][pos][h * HEAD_SIZE], &S.v[h * HEAD_SIZE],
                                       HEAD_SIZE);
    }
    for (int h = 0; h < N_HEADS; h++) {
        const int kvh = h / KV_MUL;
        int8_t qq[HEAD_SIZE];
        const float qscale = quantize(qq, &S.q[h * HEAD_SIZE], HEAD_SIZE) * inv_sqrt_head;

        // scores q.k / sqrt(head_size) for every position up to this one
        float max_score = 0.0f;
        for (int t = 0; t <= pos; t++) {
            const int8_t *kt = &KV.key_q[l][t][kvh * HEAD_SIZE];
            int32_t dot = 0;
            for (int i = 0; i < HEAD_SIZE; i++) dot += qq[i] * kt[i];
            const float score = (float)dot * (KV.key_s[l][t][kvh] * qscale);
            S.att[t] = score;
            if (t == 0 || score > max_score) max_score = score;
        }

        // softmax: exp(score - max) and the sum of those
        float sum = 0.0f;
        for (int t = 0; t <= pos; t++) {
            const float e = f_exp(S.att[t] - max_score);
            S.att[t] = e;
            sum += e;
        }

        // the values weighted by the softmax numerators, divided by the sum once
        float acc[HEAD_SIZE];
        for (int i = 0; i < HEAD_SIZE; i++) acc[i] = 0.0f;
        for (int t = 0; t <= pos; t++) {
            const float w = S.att[t] * KV.val_s[l][t][kvh];
            const int8_t *vt = &KV.val_q[l][t][kvh * HEAD_SIZE];
            for (int i = 0; i < HEAD_SIZE; i++) acc[i] += w * (float)vt[i];
        }
        const float inv_sum = 1.0f / sum;
        for (int i = 0; i < HEAD_SIZE; i++) S.xb[h * HEAD_SIZE + i] = acc[i] * inv_sum;
    }
}

// SwiGLU: hb = silu(hb) * hb2, silu(x) = x * sigmoid(x), as in llama2.c.
static void swiglu(void)
{
    for (int i = 0; i < HIDDEN; i++) {
        float val = S.hb[i];
        val *= 1.0f / (1.0f + f_exp(-val));
        val *= S.hb2[i];
        S.hb[i] = val;
    }
}

// One position: reads `token`, leaves the logits of the next token in S.logits.
static void forward(int token, int pos)
{
    MARK(1);
    const int8_t *e = M.tok_q + token * DIM;
    const float es = M.tok_s[token];
    for (int i = 0; i < DIM; i++) S.x[i] = (float)e[i] * es;

    for (int l = 0; l < N_LAYERS; l++) {
        const Layer *L = &M.layer[l];
        float xs;

        MARK(2); rmsnorm(S.xb, S.x, L->rms_att);
        MARK(3); xs = quantize(S.xq, S.xb, DIM);
        MARK(4); matvec(S.q, S.xq, xs, L->wq, L->sq, DIM, DIM);
                 matvec(S.k, S.xq, xs, L->wk, L->sk, DIM, KV_DIM);
                 matvec(S.v, S.xq, xs, L->wv, L->sv, DIM, KV_DIM);
        MARK(5); rope(S.q, S.k, pos);
        MARK(6); attention(l, pos);
        MARK(3); xs = quantize(S.xq, S.xb, DIM);
        MARK(4); matvec(S.xb2, S.xq, xs, L->wo, L->so, DIM, DIM);
        MARK(8); for (int i = 0; i < DIM; i++) S.x[i] += S.xb2[i];

        MARK(2); rmsnorm(S.xb, S.x, L->rms_ffn);
        MARK(3); xs = quantize(S.xq, S.xb, DIM);
        MARK(4); matvec(S.hb, S.xq, xs, L->w1, L->s1, DIM, HIDDEN);
                 matvec(S.hb2, S.xq, xs, L->w3, L->s3, DIM, HIDDEN);
        MARK(7); swiglu();
        MARK(3); xs = quantize(S.xq, S.hb, HIDDEN);
        MARK(4); matvec(S.xb, S.xq, xs, L->w2, L->s2, HIDDEN, DIM);
        MARK(8); for (int i = 0; i < DIM; i++) S.x[i] += S.xb[i];
    }

    MARK(2); rmsnorm(S.x, S.x, M.rms_final);
    MARK(3); const float xs = quantize(S.xq, S.x, DIM);
    MARK(4); matvec(S.logits, S.xq, xs, M.tok_q, M.tok_s, DIM, VOCAB);
    MARK(9);
}

// ---------------------------------------------------------------------------
// Decoding and output
// ---------------------------------------------------------------------------
// The first index of the largest value, like llama2.c's sample_argmax().
static int argmax(const float *a, int n)
{
    int best = 0;
    for (int i = 1; i < n; i++)
        if (a[i] > a[best]) best = i;
    return best;
}

static uint32_t fnv1a_byte(uint32_t h, uint8_t b)
{
    return (h ^ b) * 16777619u;
}

// FNV-1a over the little-endian bytes of each float's bit pattern.
static uint32_t fnv1a_floats(uint32_t h, const float *a, int n)
{
    for (int i = 0; i < n; i++) {
        const uint32_t u = f2u(a[i]);
        for (int b = 0; b < 32; b += 8) h = fnv1a_byte(h, (uint8_t)(u >> b));
    }
    return h;
}

// Print `token`, read after `prev`, the way llama2.c's decode() and
// safe_printf() do: after BOS, drop a leading space; skip a piece that is a
// single byte other than a printable character or white space.
static void print_piece(int prev, int token)
{
    const uint8_t *p = M.vocab_pool + M.vocab_off[token];
    uint32_t n = M.vocab_off[token + 1] - M.vocab_off[token];
    if (prev == BOS && n > 0 && p[0] == ' ') {
        p++;
        n--;
    }
    if (n == 0) return;
    if (n == 1) {
        const uint8_t c = p[0];
        const int printable = c >= 0x20 && c <= 0x7E;
        const int space = c == ' ' || (c >= '\t' && c <= '\r');
        if (!printable && !space) return;
    }
    for (uint32_t i = 0; i < n; i++) out_char((char)p[i]);
}

#ifndef __riscv
static FILE *trace_file;                 // host: one line per position
#endif

// The whole run. `forced` (host only, NULL on the target) replaces the
// prompt and the model's own choices with a given token sequence, to compare
// the predictions of two models on the same input (`make llm-quality`).
#ifdef LLM_LIBRARY
__attribute__((unused))                  // the unit tests do not run the whole model
#endif
static int run(const int *forced, int n_forced)
{
    if (!load_model()) {
        out_str("[llm] the model image does not match this engine\n");
        return 2;
    }
    inv_sqrt_head = 1.0f / f_sqrt((float)HEAD_SIZE);

    uint32_t hash = 2166136261u;         // FNV-1a offset basis
    int token = forced ? forced[0] : prompt[0];
    for (int pos = 0; pos < LLM_POSITIONS; pos++) {
        forward(token, pos);
        hash = fnv1a_floats(hash, S.logits, VOCAB);
        const int best = argmax(S.logits, VOCAB);
        int next;
        if (forced) next = pos + 1 < n_forced ? forced[pos + 1] : best;
        else next = pos + 1 < N_PROMPT ? prompt[pos + 1] : best;
#ifndef __riscv
        if (trace_file) fprintf(trace_file, "%d %d %d\n", pos, token, best);
#endif
        print_piece(token, next);
        token = next;
    }
    out_str("\n[llm] positions ");
    out_uint(LLM_POSITIONS);
    out_str(" fnv1a ");
    out_hex(hash);
    out_char('\n');
    return 0;
}

// ---------------------------------------------------------------------------
// Entry points (LLM_LIBRARY: the host unit tests include this file)
// ---------------------------------------------------------------------------
#ifndef LLM_LIBRARY
#ifdef __riscv
int main(void)
{
    return run(NULL, 0);
}
#else
// llm [--trace <file>] [--force <file>] [--prompt-ids]
//   --trace       write "<position> <input token> <argmax token>" per position
//   --force       read whitespace-separated token ids and feed them as the
//                 input sequence instead of the prompt and the argmax
//   --prompt-ids  print the fixed prompt's token ids and exit
int main(int argc, char **argv)
{
    static int forced[SEQ_LEN + 1];
    int n_forced = 0, use_forced = 0;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--prompt-ids")) {
            for (int j = 0; j < N_PROMPT; j++) printf("%s%d", j ? " " : "", prompt[j]);
            printf("\n");
            return 0;
        } else if (!strcmp(argv[i], "--trace") && i + 1 < argc) {
            if (!(trace_file = fopen(argv[++i], "w"))) {
                fprintf(stderr, "llm: cannot write %s\n", argv[i]);
                return 1;
            }
        } else if (!strcmp(argv[i], "--force") && i + 1 < argc) {
            FILE *f = fopen(argv[++i], "r");
            if (!f) {
                fprintf(stderr, "llm: cannot read %s\n", argv[i]);
                return 1;
            }
            while (n_forced <= SEQ_LEN && fscanf(f, "%d", &forced[n_forced]) == 1) {
                if (forced[n_forced] < 0 || forced[n_forced] >= VOCAB) {
                    fprintf(stderr, "llm: token %d out of range\n", forced[n_forced]);
                    return 1;
                }
                n_forced++;
            }
            fclose(f);
            if (n_forced == 0) {
                fprintf(stderr, "llm: no tokens in %s\n", argv[i]);
                return 1;
            }
            use_forced = 1;
        } else {
            fprintf(stderr, "usage: llm [--trace <file>] [--force <file>] [--prompt-ids]\n");
            return 1;
        }
    }
    const int rc = run(use_forced ? forced : NULL, n_forced);
    if (trace_file) fclose(trace_file);
    return rc;
}
#endif
#endif
