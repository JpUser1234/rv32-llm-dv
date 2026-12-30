// model_blob.S: links the int8 model image into the program, for the host
// and for the target. MODEL_BLOB is the path of the image that
// scripts/export_model.py wrote; the Makefile passes it with -D.

    .section .rodata.model, "a"
    .balign 16
    .globl model_blob
model_blob:
    .incbin MODEL_BLOB
    .globl model_blob_end
model_blob_end:

#if defined(__linux__) && defined(__ELF__)
    .section .note.GNU-stack, "", @progbits
#endif
