/* Host-only test adapter. Build against the real headers rather than repeating
 * the layout of sayo_identity/sayo_sign_options in the Python test driver. */
#include "sayo.h"

int sign_fixture(const char *app, const uint8_t *profile, size_t profile_len,
                 const uint8_t *leaf, size_t leaf_len, sayo_rsa_sign_fn sign) {
    sayo_identity id = {.cert_der = leaf, .cert_len = leaf_len, .sign = sign};
    sayo_sign_options opts = {.bundle_id = "org.example.fixture", .compression_level = 1};
    return sayo_sign_app(app, profile, profile_len, &id, &opts, NULL, NULL);
}
