#include "TLQRC.h"

#include <stdlib.h>
#include <string.h>
#include <zlib.h>

// Port of the QRC decoder used by lx-music-desktop (qrcDecode.js), which in
// turn mirrors QQ Music's native qrc_decode.node. QRC's DES is *not* standard
// DES: S2[23] and S4[53] differ from the FIPS tables, so CommonCrypto/OpenSSL
// 3DES cannot be used here.
//
// Modified for TransLyric Enhanced: adapted to the local C API and error
// handling. See THIRD_PARTY_NOTICES.md and licenses/Apache-2.0.txt.

enum {
    TLDESEncrypt = 1,
    TLDESDecrypt = 0,
};

static const uint8_t kSBox[8][64] = {
    {
        14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7,
        0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
        4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0,
        15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13,
    },
    {
        15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10,
        3, 13, 4, 7, 15, 2, 8, 15, 12, 0, 1, 10, 6, 9, 11, 5,
        0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15,
        13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9,
    },
    {
        10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8,
        13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
        13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7,
        1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12,
    },
    {
        7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15,
        13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
        10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4,
        3, 15, 0, 6, 10, 10, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14,
    },
    {
        2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9,
        14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
        4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14,
        11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3,
    },
    {
        12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11,
        10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
        9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6,
        4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13,
    },
    {
        4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1,
        13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
        1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2,
        6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12,
    },
    {
        13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7,
        1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
        7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8,
        2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11,
    },
};

static const uint8_t kKeyRoundShift[16] = {
    1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1,
};

static const uint8_t kKeyPermC[28] = {
    56, 48, 40, 32, 24, 16, 8, 0, 57, 49, 41, 33, 25, 17, 9, 1,
    58, 50, 42, 34, 26, 18, 10, 2, 59, 51, 43, 35,
};

static const uint8_t kKeyPermD[28] = {
    62, 54, 46, 38, 30, 22, 14, 6, 61, 53, 45, 37, 29, 21, 13, 5,
    60, 52, 44, 36, 28, 20, 12, 4, 27, 19, 11, 3,
};

static const uint8_t kKeyCompression[48] = {
    13, 16, 10, 23, 0, 4, 2, 27, 14, 5, 20, 9, 22, 18, 11, 3,
    25, 7, 15, 6, 26, 19, 12, 1, 40, 51, 30, 36, 46, 54, 29, 39,
    50, 44, 32, 47, 43, 48, 38, 55, 33, 52, 45, 41, 49, 35, 28, 31,
};

typedef uint8_t TLDESSchedule[16][6];
typedef uint8_t TL3DESSchedule[3][16][6];

static uint32_t TLBitNum(const uint8_t *bytes, int bit, int shift) {
    int index = ((bit / 32) | 0) * 4 + 3 - (((bit % 32) / 8) | 0);
    return (uint32_t)(((bytes[index] >> (7 - (bit % 8))) & 1) << shift);
}

static uint32_t TLBitNumIntr(uint32_t value, int bit, int shift) {
    return (uint32_t)(((value >> (31 - bit)) & 1) << shift);
}

static uint32_t TLBitNumIntl(uint32_t value, int bit, int shift) {
    return (uint32_t)(((value << bit) & 0x80000000u) >> shift);
}

static uint8_t TLSBoxBit(uint8_t value) {
    return (uint8_t)((value & 32) | ((value & 31) >> 1) | ((value & 1) << 4));
}

static void TLInitialPermutation(const uint8_t input[8], uint32_t *out0,
                                 uint32_t *out1) {
    uint32_t s0 =
        TLBitNum(input, 57, 31) | TLBitNum(input, 49, 30) |
        TLBitNum(input, 41, 29) | TLBitNum(input, 33, 28) |
        TLBitNum(input, 25, 27) | TLBitNum(input, 17, 26) |
        TLBitNum(input, 9, 25) | TLBitNum(input, 1, 24) |
        TLBitNum(input, 59, 23) | TLBitNum(input, 51, 22) |
        TLBitNum(input, 43, 21) | TLBitNum(input, 35, 20) |
        TLBitNum(input, 27, 19) | TLBitNum(input, 19, 18) |
        TLBitNum(input, 11, 17) | TLBitNum(input, 3, 16) |
        TLBitNum(input, 61, 15) | TLBitNum(input, 53, 14) |
        TLBitNum(input, 45, 13) | TLBitNum(input, 37, 12) |
        TLBitNum(input, 29, 11) | TLBitNum(input, 21, 10) |
        TLBitNum(input, 13, 9) | TLBitNum(input, 5, 8) |
        TLBitNum(input, 63, 7) | TLBitNum(input, 55, 6) |
        TLBitNum(input, 47, 5) | TLBitNum(input, 39, 4) |
        TLBitNum(input, 31, 3) | TLBitNum(input, 23, 2) |
        TLBitNum(input, 15, 1) | TLBitNum(input, 7, 0);
    uint32_t s1 =
        TLBitNum(input, 56, 31) | TLBitNum(input, 48, 30) |
        TLBitNum(input, 40, 29) | TLBitNum(input, 32, 28) |
        TLBitNum(input, 24, 27) | TLBitNum(input, 16, 26) |
        TLBitNum(input, 8, 25) | TLBitNum(input, 0, 24) |
        TLBitNum(input, 58, 23) | TLBitNum(input, 50, 22) |
        TLBitNum(input, 42, 21) | TLBitNum(input, 34, 20) |
        TLBitNum(input, 26, 19) | TLBitNum(input, 18, 18) |
        TLBitNum(input, 10, 17) | TLBitNum(input, 2, 16) |
        TLBitNum(input, 60, 15) | TLBitNum(input, 52, 14) |
        TLBitNum(input, 44, 13) | TLBitNum(input, 36, 12) |
        TLBitNum(input, 28, 11) | TLBitNum(input, 20, 10) |
        TLBitNum(input, 12, 9) | TLBitNum(input, 4, 8) |
        TLBitNum(input, 62, 7) | TLBitNum(input, 54, 6) |
        TLBitNum(input, 46, 5) | TLBitNum(input, 38, 4) |
        TLBitNum(input, 30, 3) | TLBitNum(input, 22, 2) |
        TLBitNum(input, 14, 1) | TLBitNum(input, 6, 0);
    *out0 = s0;
    *out1 = s1;
}

static void TLInversePermutation(uint32_t s0, uint32_t s1, uint8_t out[8]) {
    out[3] = (uint8_t)((TLBitNumIntr(s1, 7, 7) | TLBitNumIntr(s0, 7, 6) |
                        TLBitNumIntr(s1, 15, 5) | TLBitNumIntr(s0, 15, 4) |
                        TLBitNumIntr(s1, 23, 3) | TLBitNumIntr(s0, 23, 2) |
                        TLBitNumIntr(s1, 31, 1) | TLBitNumIntr(s0, 31, 0)) & 0xff);
    out[2] = (uint8_t)((TLBitNumIntr(s1, 6, 7) | TLBitNumIntr(s0, 6, 6) |
                        TLBitNumIntr(s1, 14, 5) | TLBitNumIntr(s0, 14, 4) |
                        TLBitNumIntr(s1, 22, 3) | TLBitNumIntr(s0, 22, 2) |
                        TLBitNumIntr(s1, 30, 1) | TLBitNumIntr(s0, 30, 0)) & 0xff);
    out[1] = (uint8_t)((TLBitNumIntr(s1, 5, 7) | TLBitNumIntr(s0, 5, 6) |
                        TLBitNumIntr(s1, 13, 5) | TLBitNumIntr(s0, 13, 4) |
                        TLBitNumIntr(s1, 21, 3) | TLBitNumIntr(s0, 21, 2) |
                        TLBitNumIntr(s1, 29, 1) | TLBitNumIntr(s0, 29, 0)) & 0xff);
    out[0] = (uint8_t)((TLBitNumIntr(s1, 4, 7) | TLBitNumIntr(s0, 4, 6) |
                        TLBitNumIntr(s1, 12, 5) | TLBitNumIntr(s0, 12, 4) |
                        TLBitNumIntr(s1, 20, 3) | TLBitNumIntr(s0, 20, 2) |
                        TLBitNumIntr(s1, 28, 1) | TLBitNumIntr(s0, 28, 0)) & 0xff);
    out[7] = (uint8_t)((TLBitNumIntr(s1, 3, 7) | TLBitNumIntr(s0, 3, 6) |
                        TLBitNumIntr(s1, 11, 5) | TLBitNumIntr(s0, 11, 4) |
                        TLBitNumIntr(s1, 19, 3) | TLBitNumIntr(s0, 19, 2) |
                        TLBitNumIntr(s1, 27, 1) | TLBitNumIntr(s0, 27, 0)) & 0xff);
    out[6] = (uint8_t)((TLBitNumIntr(s1, 2, 7) | TLBitNumIntr(s0, 2, 6) |
                        TLBitNumIntr(s1, 10, 5) | TLBitNumIntr(s0, 10, 4) |
                        TLBitNumIntr(s1, 18, 3) | TLBitNumIntr(s0, 18, 2) |
                        TLBitNumIntr(s1, 26, 1) | TLBitNumIntr(s0, 26, 0)) & 0xff);
    out[5] = (uint8_t)((TLBitNumIntr(s1, 1, 7) | TLBitNumIntr(s0, 1, 6) |
                        TLBitNumIntr(s1, 9, 5) | TLBitNumIntr(s0, 9, 4) |
                        TLBitNumIntr(s1, 17, 3) | TLBitNumIntr(s0, 17, 2) |
                        TLBitNumIntr(s1, 25, 1) | TLBitNumIntr(s0, 25, 0)) & 0xff);
    out[4] = (uint8_t)((TLBitNumIntr(s1, 0, 7) | TLBitNumIntr(s0, 0, 6) |
                        TLBitNumIntr(s1, 8, 5) | TLBitNumIntr(s0, 8, 4) |
                        TLBitNumIntr(s1, 16, 3) | TLBitNumIntr(s0, 16, 2) |
                        TLBitNumIntr(s1, 24, 1) | TLBitNumIntr(s0, 24, 0)) & 0xff);
}

static uint32_t TLDESF(uint32_t state, const uint8_t key[6]) {
    uint32_t t1 =
        TLBitNumIntl(state, 31, 0) | ((state & 0xF0000000u) >> 1) |
        TLBitNumIntl(state, 4, 5) | TLBitNumIntl(state, 3, 6) |
        ((state & 0x0F000000u) >> 3) | TLBitNumIntl(state, 8, 11) |
        TLBitNumIntl(state, 7, 12) | ((state & 0x00F00000u) >> 5) |
        TLBitNumIntl(state, 12, 17) | TLBitNumIntl(state, 11, 18) |
        ((state & 0x000F0000u) >> 7) | TLBitNumIntl(state, 16, 23);
    uint32_t t2 =
        TLBitNumIntl(state, 15, 0) | ((state & 0x0000F000u) << 15) |
        TLBitNumIntl(state, 20, 5) | TLBitNumIntl(state, 19, 6) |
        ((state & 0x00000F00u) << 13) | TLBitNumIntl(state, 24, 11) |
        TLBitNumIntl(state, 23, 12) | ((state & 0x000000F0u) << 11) |
        TLBitNumIntl(state, 28, 17) | TLBitNumIntl(state, 27, 18) |
        ((state & 0x0000000Fu) << 9) | TLBitNumIntl(state, 0, 23);

    uint8_t lrgstate[6] = {
        (uint8_t)((t1 >> 24) & 0xFF), (uint8_t)((t1 >> 16) & 0xFF),
        (uint8_t)((t1 >> 8) & 0xFF), (uint8_t)((t2 >> 24) & 0xFF),
        (uint8_t)((t2 >> 16) & 0xFF), (uint8_t)((t2 >> 8) & 0xFF),
    };
    for (int i = 0; i < 6; i++) {
        lrgstate[i] ^= key[i];
    }

    uint32_t s =
        ((uint32_t)kSBox[0][TLSBoxBit(lrgstate[0] >> 2)] << 28) |
        ((uint32_t)kSBox[1][TLSBoxBit((uint8_t)(((lrgstate[0] & 0x03) << 4) |
                                                (lrgstate[1] >> 4)))] << 24) |
        ((uint32_t)kSBox[2][TLSBoxBit((uint8_t)(((lrgstate[1] & 0x0F) << 2) |
                                                (lrgstate[2] >> 6)))] << 20) |
        ((uint32_t)kSBox[3][TLSBoxBit((uint8_t)(lrgstate[2] & 0x3F))] << 16) |
        ((uint32_t)kSBox[4][TLSBoxBit(lrgstate[3] >> 2)] << 12) |
        ((uint32_t)kSBox[5][TLSBoxBit((uint8_t)(((lrgstate[3] & 0x03) << 4) |
                                                (lrgstate[4] >> 4)))] << 8) |
        ((uint32_t)kSBox[6][TLSBoxBit((uint8_t)(((lrgstate[4] & 0x0F) << 2) |
                                                (lrgstate[5] >> 6)))] << 4) |
        ((uint32_t)kSBox[7][TLSBoxBit((uint8_t)(lrgstate[5] & 0x3F))]);

    return TLBitNumIntl(s, 15, 0) | TLBitNumIntl(s, 6, 1) |
           TLBitNumIntl(s, 19, 2) | TLBitNumIntl(s, 20, 3) |
           TLBitNumIntl(s, 28, 4) | TLBitNumIntl(s, 11, 5) |
           TLBitNumIntl(s, 27, 6) | TLBitNumIntl(s, 16, 7) |
           TLBitNumIntl(s, 0, 8) | TLBitNumIntl(s, 14, 9) |
           TLBitNumIntl(s, 22, 10) | TLBitNumIntl(s, 25, 11) |
           TLBitNumIntl(s, 4, 12) | TLBitNumIntl(s, 17, 13) |
           TLBitNumIntl(s, 30, 14) | TLBitNumIntl(s, 9, 15) |
           TLBitNumIntl(s, 1, 16) | TLBitNumIntl(s, 7, 17) |
           TLBitNumIntl(s, 23, 18) | TLBitNumIntl(s, 13, 19) |
           TLBitNumIntl(s, 31, 20) | TLBitNumIntl(s, 26, 21) |
           TLBitNumIntl(s, 2, 22) | TLBitNumIntl(s, 8, 23) |
           TLBitNumIntl(s, 18, 24) | TLBitNumIntl(s, 12, 25) |
           TLBitNumIntl(s, 29, 26) | TLBitNumIntl(s, 5, 27) |
           TLBitNumIntl(s, 21, 28) | TLBitNumIntl(s, 10, 29) |
           TLBitNumIntl(s, 3, 30) | TLBitNumIntl(s, 24, 31);
}

static void TLDESCrypt(const uint8_t input[8], const TLDESSchedule schedule,
                       uint8_t output[8]) {
    uint32_t s0, s1;
    TLInitialPermutation(input, &s0, &s1);
    for (int i = 0; i < 15; i++) {
        uint32_t previous = s1;
        s1 = TLDESF(s1, schedule[i]) ^ s0;
        s0 = previous;
    }
    s0 = TLDESF(s1, schedule[15]) ^ s0;
    TLInversePermutation(s0, s1, output);
}

static void TLKeySchedule(const uint8_t key[8], int mode,
                          TLDESSchedule schedule) {
    memset(schedule, 0, sizeof(TLDESSchedule));
    uint32_t c = 0;
    uint32_t d = 0;
    for (int i = 0; i < 28; i++) {
        c |= TLBitNum(key, kKeyPermC[i], 31 - i);
        d |= TLBitNum(key, kKeyPermD[i], 31 - i);
    }
    for (int i = 0; i < 16; i++) {
        int shift = kKeyRoundShift[i];
        c = (((c << shift) | (c >> (28 - shift))) & 0xFFFFFFF0u);
        d = (((d << shift) | (d >> (28 - shift))) & 0xFFFFFFF0u);
        int target = mode == TLDESDecrypt ? 15 - i : i;
        for (int j = 0; j < 24; j++) {
            schedule[target][j / 8] |=
                (uint8_t)TLBitNumIntr(c, kKeyCompression[j], 7 - (j % 8));
        }
        for (int j = 24; j < 48; j++) {
            schedule[target][j / 8] |=
                (uint8_t)TLBitNumIntr(d, kKeyCompression[j] - 27,
                                      7 - (j % 8));
        }
    }
}

static void TL3DESKeySetup(const uint8_t key[24], int mode,
                           TL3DESSchedule schedule) {
    if (mode == TLDESEncrypt) {
        TLKeySchedule(key, TLDESEncrypt, schedule[0]);
        TLKeySchedule(key + 8, TLDESDecrypt, schedule[1]);
        TLKeySchedule(key + 16, TLDESEncrypt, schedule[2]);
    } else {
        TLKeySchedule(key + 16, TLDESDecrypt, schedule[0]);
        TLKeySchedule(key + 8, TLDESEncrypt, schedule[1]);
        TLKeySchedule(key, TLDESDecrypt, schedule[2]);
    }
}

static void TL3DESCrypt(const uint8_t input[8], const TL3DESSchedule schedule,
                        uint8_t output[8]) {
    uint8_t buffer[8];
    TLDESCrypt(input, schedule[0], buffer);
    TLDESCrypt(buffer, schedule[1], output);
    TLDESCrypt(output, schedule[2], buffer);
    memcpy(output, buffer, 8);
}

static const uint8_t kQRCKey[24] = {
    0x21, 0x40, 0x23, 0x29, 0x28, 0x2a, 0x24, 0x25,
    0x31, 0x32, 0x33, 0x5a, 0x58, 0x43, 0x21, 0x40,
    0x21, 0x40, 0x23, 0x29, 0x28, 0x4e, 0x48, 0x4c,
};

static int TLHexValue(char c) {
    if (c >= '0' && c <= '9') {
        return c - '0';
    }
    if (c >= 'a' && c <= 'f') {
        return c - 'a' + 10;
    }
    if (c >= 'A' && c <= 'F') {
        return c - 'A' + 10;
    }
    return -1;
}

bool TLQRCDecryptBytes(const uint8_t *input, size_t inputLength,
                       uint8_t **output, size_t *outputLength) {
    if (!input || !output || !outputLength || inputLength < 8) {
        return false;
    }
    size_t blockBytes = (inputLength / 8) * 8;
    uint8_t *decrypted = (uint8_t *)malloc(blockBytes);
    if (!decrypted) {
        return false;
    }

    TL3DESSchedule schedule;
    TL3DESKeySetup(kQRCKey, TLDESDecrypt, schedule);
    for (size_t offset = 0; offset < blockBytes; offset += 8) {
        TL3DESCrypt(input + offset, schedule, decrypted + offset);
    }

    size_t capacity = blockBytes * 8 + 64 * 1024;
    uint8_t *result = NULL;
    size_t produced = 0;
    for (int attempt = 0; attempt < 4; attempt++) {
        uint8_t *buffer = (uint8_t *)malloc(capacity);
        if (!buffer) {
            free(decrypted);
            return false;
        }
        z_stream stream;
        memset(&stream, 0, sizeof(stream));
        if (inflateInit(&stream) != Z_OK) {
            free(buffer);
            free(decrypted);
            return false;
        }
        stream.next_in = decrypted;
        stream.avail_in = (uInt)blockBytes;
        stream.next_out = buffer;
        stream.avail_out = (uInt)capacity;
        int status = inflate(&stream, Z_SYNC_FLUSH);
        produced = capacity - stream.avail_out;
        uInt remaining = stream.avail_in;
        inflateEnd(&stream);

        bool complete = (status == Z_STREAM_END) ||
                        (status == Z_OK && remaining == 0);
        if (complete ||
            (status == Z_BUF_ERROR && produced > 0 && produced < capacity)) {
            result = buffer;
            break;
        }
        free(buffer);
        if ((status == Z_OK || status == Z_BUF_ERROR) && produced == capacity) {
            capacity *= 2;
            continue;
        }
        free(decrypted);
        return false;
    }

    free(decrypted);
    if (!result || produced == 0) {
        free(result);
        return false;
    }
    *output = result;
    *outputLength = produced;
    return true;
}

bool TLQRCDecryptHex(const char *hex, uint8_t **output, size_t *outputLength) {
    if (!hex) {
        return false;
    }
    size_t length = strlen(hex);
    if (length == 0 || (length % 2) != 0) {
        return false;
    }
    uint8_t *bytes = (uint8_t *)malloc(length / 2);
    if (!bytes) {
        return false;
    }
    for (size_t i = 0; i < length; i += 2) {
        int high = TLHexValue(hex[i]);
        int low = TLHexValue(hex[i + 1]);
        if (high < 0 || low < 0) {
            free(bytes);
            return false;
        }
        bytes[i / 2] = (uint8_t)((high << 4) | low);
    }
    bool ok = TLQRCDecryptBytes(bytes, length / 2, output, outputLength);
    free(bytes);
    return ok;
}
