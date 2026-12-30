// ref_float.c: the float32 reference for the quality check
// (ARCHITECTURE.md 9.3, step 1). Host only.
//
// It includes llama2.c's run.c, unmodified (third_party/llama2.c, AGENTS.md
// rule 7), and drives its forward() with the same loop as sw/llm/llm.c:
// a fixed number of positions, the prompt tokens forced, then the argmax of
// the logits (run.c's own greedy choice, sample_argmax). Unlike run.c's CLI it
// does not stop at the BOS token that separates two stories, so that both
// models are compared over the same number of positions.
//
//   ref_float <model.bin> <tokenizer.bin> <positions> <prompt> [--trace <file>]
//   ref_float <model.bin> <tokenizer.bin> 0 <prompt> --encode
//
// Output: the text on stdout, as run.c prints it. --trace writes one line per
// position: "<position> <input token> <argmax token>". --encode prints the
// prompt's token ids (BOS first) and exits.

#define TESTING
#include "run.c"

static void usage(void)
{
    fprintf(stderr, "usage: ref_float <model.bin> <tokenizer.bin> <positions> <prompt> "
                    "[--trace <file>] [--encode]\n");
    exit(EXIT_FAILURE);
}

int main(int argc, char *argv[])
{
    if (argc < 5) usage();
    char *model_path = argv[1], *tokenizer_path = argv[2], *prompt = argv[4];
    int positions = atoi(argv[3]);
    const char *trace_path = NULL;
    int encode_only = 0;
    for (int i = 5; i < argc; i++) {
        if (!strcmp(argv[i], "--trace") && i + 1 < argc) trace_path = argv[++i];
        else if (!strcmp(argv[i], "--encode")) encode_only = 1;
        else usage();
    }

    Transformer transformer;
    build_transformer(&transformer, model_path);
    Tokenizer tokenizer;
    build_tokenizer(&tokenizer, tokenizer_path, transformer.config.vocab_size);

    int n_prompt = 0;
    int *prompt_ids = malloc((strlen(prompt) + 3) * sizeof(int));
    encode(&tokenizer, prompt, 1, 0, prompt_ids, &n_prompt);
    if (encode_only) {
        for (int i = 0; i < n_prompt; i++) printf("%s%d", i ? " " : "", prompt_ids[i]);
        printf("\n");
        return 0;
    }
    if (positions < 1 || positions > transformer.config.seq_len) {
        fprintf(stderr, "ref_float: positions must be 1 to %d\n", transformer.config.seq_len);
        return EXIT_FAILURE;
    }

    FILE *trace = NULL;
    if (trace_path && !(trace = fopen(trace_path, "w"))) {
        fprintf(stderr, "ref_float: cannot write %s\n", trace_path);
        return EXIT_FAILURE;
    }

    int token = prompt_ids[0];
    for (int pos = 0; pos < positions; pos++) {
        float *logits = forward(&transformer, token, pos);
        int best = sample_argmax(logits, transformer.config.vocab_size);
        int next = pos + 1 < n_prompt ? prompt_ids[pos + 1] : best;
        if (trace) fprintf(trace, "%d %d %d\n", pos, token, best);
        safe_printf(decode(&tokenizer, token, next));
        token = next;
    }
    printf("\n");

    if (trace) fclose(trace);
    free(prompt_ids);
    free_tokenizer(&tokenizer);
    free_transformer(&transformer);
    return 0;
}
