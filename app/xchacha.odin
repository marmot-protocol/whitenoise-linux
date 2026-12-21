package main

import "core:crypto/chacha20"
import "core:crypto/chacha20poly1305"

// Odin 84bc3fc at -o:none leaves calls from AVX2 code to baseline helpers
// that return only half of the last 256-bit vector. Keep optimized dispatch.
@(private = "file")
XCHACHA_IMPL ::
	chacha20.Implementation.Simd128 when ODIN_ARCH == .amd64 &&
	ODIN_OPTIMIZATION_MODE == .None else chacha20.DEFAULT_IMPLEMENTATION

@(private)
xchacha_seal :: proc(key, ciphertext, tag, nonce, aad, plain: []u8) {
	ctx: chacha20poly1305.Context
	chacha20poly1305.init_xchacha(&ctx, key, XCHACHA_IMPL)
	chacha20poly1305.seal(&ctx, ciphertext, tag, nonce, aad, plain)
}

@(private)
xchacha_open :: proc(key, plain, nonce, aad, ciphertext, tag: []u8) -> bool {
	ctx: chacha20poly1305.Context
	chacha20poly1305.init_xchacha(&ctx, key, XCHACHA_IMPL)
	return chacha20poly1305.open(&ctx, plain, nonce, aad, ciphertext, tag)
}
