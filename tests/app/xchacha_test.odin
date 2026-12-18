package main

import "core:encoding/hex"
import "core:testing"

@(test)
xchacha_known_answer :: proc(t: ^testing.T) {
	// libsodium crypto_aead_xchacha20poly1305_ietf_encrypt, no associated
	// data. Three full blocks and a tail exercise both AVX2 return paths.
	expected ::
		"9ec30d7c94d78ba93b4d2cc5c75fa6e75b563ab6e9c30bfc670325ad21b0eb46" +
		"7e2794c765422f43fdbc8472e30c7d4d418bd06a7341cd2e3fa2a906b3da7acb" +
		"f261bdf04cdc22c264166c8a172847ed09514ec9e7506bce0ec9672ced4c2d13" +
		"0e65172f737516ac8d6457bc5f6c3333404ebd88922e0d13b10824541bf4a796" +
		"9224e0ce4f32cd5d0a11bdd88a3c730c66d5fb139e01b9963e2b97e1157a517f" +
		"80102eb108b865523fd0f2e8f80c2bb6641b5a4ce738e980b76aca15b180ef6d" +
		"3aa0576e39dedb25bbca54d9e80672c46aa20fbb454c5877fa55501b350d4d90" +
		"3913ce80"
	key: [32]u8
	nonce: [24]u8
	message: [212]u8
	for &v, i in key {v = u8(i)}
	for &v, i in nonce {v = u8(i)}
	for &v, i in message {v = u8(i)}
	fixture, err := hex.decode(transmute([]u8)string(expected), context.temp_allocator)
	if !testing.expect(t, err == nil && len(fixture) == len(message) + 16) {return}
	ciphertext, tag := fixture[:len(message)], fixture[len(message):]
	sealed, opened: [len(message)]u8
	mac: [16]u8
	xchacha_seal(key[:], sealed[:], mac[:], nonce[:], nil, message[:])
	testing.expect(t, string(sealed[:]) == string(ciphertext), "Ciphertext differs from libsodium")
	testing.expect(t, string(mac[:]) == string(tag), "Tag differs from libsodium")
	if !testing.expect(t, xchacha_open(key[:], opened[:], nonce[:], nil, ciphertext, tag)) {return}
	testing.expect(t, opened == message, "Authenticated plaintext differs from the original")
}
