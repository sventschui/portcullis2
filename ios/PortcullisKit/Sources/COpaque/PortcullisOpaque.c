#include "PortcullisOpaque.h"

#include <sodium.h>
#include <string.h>

#include "opaque.h"

size_t portcullis_opaque_state_bytes(size_t password_length) {
    return OPAQUE_USER_SESSION_SECRET_LEN + password_length;
}

int portcullis_opaque_login_start(const uint8_t *password, size_t password_length,
                                  uint8_t *state, size_t state_length,
                                  uint8_t ke1[PORTCULLIS_OPAQUE_KE1_BYTES]) {
    if (sodium_init() < 0) return -1;
    if (password == NULL || password_length == 0 || password_length > PORTCULLIS_OPAQUE_MAX_PASSWORD_BYTES) return -1;
    if (state == NULL || state_length != portcullis_opaque_state_bytes(password_length)) return -1;
    return opaque_CreateCredentialRequest(password, (uint16_t)password_length, state, ke1);
}

int portcullis_opaque_login_finish(const uint8_t ke2[PORTCULLIS_OPAQUE_KE2_BYTES],
                                   uint8_t *state, size_t state_length,
                                   const uint8_t *context, size_t context_length,
                                   const uint8_t *id_user, size_t id_user_length,
                                   const uint8_t *id_server, size_t id_server_length,
                                   uint8_t ke3[PORTCULLIS_OPAQUE_KE3_BYTES],
                                   uint8_t session_key[PORTCULLIS_OPAQUE_SESSION_KEY_BYTES]) {
    int result = -1;
    uint8_t export_key[crypto_hash_sha512_BYTES];
    Opaque_Ids ids;
    if (sodium_init() < 0 || state == NULL || state_length <= OPAQUE_USER_SESSION_SECRET_LEN) goto done;
    if (context == NULL || context_length == 0 || context_length > UINT16_MAX) goto done;
    if (id_user == NULL || id_user_length == 0 || id_user_length > PORTCULLIS_OPAQUE_MAX_ID_BYTES) goto done;
    if (id_server == NULL || id_server_length == 0 || id_server_length > PORTCULLIS_OPAQUE_MAX_ID_BYTES) goto done;

    ids.idU_len = (uint16_t)id_user_length;
    ids.idU = (uint8_t *)id_user;
    ids.idS_len = (uint16_t)id_server_length;
    ids.idS = (uint8_t *)id_server;
    result = opaque_RecoverCredentials(ke2, state, context, (uint16_t)context_length, &ids,
                                       session_key, ke3, export_key);
done:
    if (result != 0) {
        sodium_memzero(ke3, PORTCULLIS_OPAQUE_KE3_BYTES);
        sodium_memzero(session_key, PORTCULLIS_OPAQUE_SESSION_KEY_BYTES);
    }
    sodium_memzero(export_key, sizeof export_key);
    if (state != NULL) sodium_memzero(state, state_length);
    return result;
}
