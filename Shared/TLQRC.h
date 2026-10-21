#ifndef TLQRC_H
#define TLQRC_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Decrypts a QQ Music QRC payload.
///
/// QRC uses a non-standard DES variant (two S-box entries differ from
/// standard DES) followed by a zlib stream. `input` must already be the
/// hex-decoded bytes returned by the QQ lyric API. On success, `*output`
/// points at a malloc'd buffer that the caller must free with `free()`.
bool TLQRCDecryptBytes(const uint8_t *input, size_t inputLength,
                       uint8_t **output, size_t *outputLength);

/// Same as above, accepting the hexadecimal string returned by the API.
bool TLQRCDecryptHex(const char *hex, uint8_t **output, size_t *outputLength);

#ifdef __cplusplus
}
#endif

#endif /* TLQRC_H */
