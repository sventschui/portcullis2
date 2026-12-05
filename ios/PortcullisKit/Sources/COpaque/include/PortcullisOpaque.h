#ifndef PORTCULLIS_OPAQUE_H
#define PORTCULLIS_OPAQUE_H

/*
 * Client side of OPAQUE (RFC 9807) for the Portcullis app, on top of the vendored libopaque.
 * Plain C types only, so Swift can import this header without the vendored headers.
 *
 * Sizes are those of libopaque with ristretto255 and SHA-512:
 *   KE1 96 bytes, KE2 320 bytes, KE3 64 bytes, session key 64 bytes.
 */

#include <stddef.h>
#include <stdint.h>

#define PORTCULLIS_OPAQUE_KE1_BYTES 96
#define PORTCULLIS_OPAQUE_KE2_BYTES 320
#define PORTCULLIS_OPAQUE_KE3_BYTES 64
#define PORTCULLIS_OPAQUE_SESSION_KEY_BYTES 64
#define PORTCULLIS_OPAQUE_MAX_PASSWORD_BYTES 1024
#define PORTCULLIS_OPAQUE_MAX_ID_BYTES 256

/* Bytes of client state kept between start and finish for a password of the given length. */
size_t portcullis_opaque_state_bytes(size_t password_length);

/* Creates KE1 and the secret client state (which contains the password; wipe it with finish). */
int portcullis_opaque_login_start(const uint8_t *password, size_t password_length,
                                  uint8_t *state, size_t state_length,
                                  uint8_t ke1[PORTCULLIS_OPAQUE_KE1_BYTES]);

/*
 * Verifies the server's KE2 against `context` and the identities, and produces KE3.
 * Returns 0 on success. A non-zero result means the password, a server identity or the
 * context (device and CA fingerprint) did not match; the state is wiped either way.
 */
int portcullis_opaque_login_finish(const uint8_t ke2[PORTCULLIS_OPAQUE_KE2_BYTES],
                                   uint8_t *state, size_t state_length,
                                   const uint8_t *context, size_t context_length,
                                   const uint8_t *id_user, size_t id_user_length,
                                   const uint8_t *id_server, size_t id_server_length,
                                   uint8_t ke3[PORTCULLIS_OPAQUE_KE3_BYTES],
                                   uint8_t session_key[PORTCULLIS_OPAQUE_SESSION_KEY_BYTES]);

#endif
