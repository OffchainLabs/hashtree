/*
MIT License

Copyright (c) 2021-2026 Prysmatic Labs

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
*/

/*
Keccak-256 as used in Ethereum: the 256-bit sponge of FIPS 202 over
Keccak-f[1600] with rate 136 bytes and Keccak's original padding, whose first
byte is 0x01 where SHA3-256 has 0x06.

A chunk is 64 bytes and the rate is 136, so the message and its padding fit in
a single block and every digest costs exactly one permutation. With the state
as 25 little endian 64 bit lanes, lane x + 5y holding A[x, y], the block is

    lanes 0..7      the chunk
    lane  8         0x0000000000000001      the first padding byte
    lanes 9..15     0
    lane  16        0x8000000000000000      the last padding byte
    lanes 17..24    0                       the capacity

and the digest is lanes 0..3 after the permutation. Seventeen of the twenty
five lanes that enter the first round are thus constants, and only the first
row of the last round is ever read. The first and last rounds below are
specialized accordingly, this is all there is to hardcode: unlike SHA256 there
is no second block made only of padding.
*/

#include <stdint.h>

static const uint64_t RC[] = {
    0x0000000000000001, 0x0000000000008082, 0x800000000000808a, 0x8000000080008000, 0x000000000000808b,
    0x0000000080000001, 0x8000000080008081, 0x8000000000008009, 0x000000000000008a, 0x0000000000000088,
    0x0000000080008009, 0x000000008000000a, 0x000000008000808b, 0x800000000000008b, 0x8000000000008089,
    0x8000000000008003, 0x8000000000008002, 0x8000000000000080, 0x000000000000800a, 0x800000008000000a,
    0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008,
};

#define PAD_FIRST 0x0000000000000001ULL
#define PAD_LAST 0x8000000000000000ULL

static inline uint64_t rotl(uint64_t x, int r) { return (x << r) | (x >> (64 - r)); }

static inline uint64_t le64(const unsigned char* b) {
    return ((uint64_t)b[0]) | ((uint64_t)b[1] << 8) | ((uint64_t)b[2] << 16) | ((uint64_t)b[3] << 24) |
           ((uint64_t)b[4] << 32) | ((uint64_t)b[5] << 40) | ((uint64_t)b[6] << 48) | ((uint64_t)b[7] << 56);
}

static inline void put_le64(unsigned char* b, uint64_t x) {
    b[0] = x;
    b[1] = x >> 8;
    b[2] = x >> 16;
    b[3] = x >> 24;
    b[4] = x >> 32;
    b[5] = x >> 40;
    b[6] = x >> 48;
    b[7] = x >> 56;
}

/* Theta: the effect d[x] on every lane of column x, from the column parities */
#define THETA()               \
    d0 = c4 ^ rotl(c1, 1);    \
    d1 = c0 ^ rotl(c2, 1);    \
    d2 = c1 ^ rotl(c3, 1);    \
    d3 = c2 ^ rotl(c4, 1);    \
    d4 = c3 ^ rotl(c0, 1)

/* Chi on the row b0..b4, into lanes r0..r4 */
#define CHI(r0, r1, r2, r3, r4) \
    r0 = b0 ^ (~b1 & b2);       \
    r1 = b1 ^ (~b2 & b3);       \
    r2 = b2 ^ (~b3 & b4);       \
    r3 = b3 ^ (~b4 & b0);       \
    r4 = b4 ^ (~b0 & b1)

/* A round from the state s##00..s##24 into the state t##00..t##24, one row of
 * the latter at a time: the five lanes that pi sends to it, with theta folded
 * in and rotated by their rho, then chi */
#define ROUND(s, t, rc)                                        \
    c0 = s##00 ^ s##05 ^ s##10 ^ s##15 ^ s##20;                \
    c1 = s##01 ^ s##06 ^ s##11 ^ s##16 ^ s##21;                \
    c2 = s##02 ^ s##07 ^ s##12 ^ s##17 ^ s##22;                \
    c3 = s##03 ^ s##08 ^ s##13 ^ s##18 ^ s##23;                \
    c4 = s##04 ^ s##09 ^ s##14 ^ s##19 ^ s##24;                \
    THETA();                                                   \
                                                               \
    b0 = s##00 ^ d0;                                           \
    b1 = rotl(s##06 ^ d1, 44);                                 \
    b2 = rotl(s##12 ^ d2, 43);                                 \
    b3 = rotl(s##18 ^ d3, 21);                                 \
    b4 = rotl(s##24 ^ d4, 14);                                 \
    CHI(t##00, t##01, t##02, t##03, t##04);                    \
    t##00 ^= rc;                                               \
                                                               \
    b0 = rotl(s##03 ^ d3, 28);                                 \
    b1 = rotl(s##09 ^ d4, 20);                                 \
    b2 = rotl(s##10 ^ d0, 3);                                  \
    b3 = rotl(s##16 ^ d1, 45);                                 \
    b4 = rotl(s##22 ^ d2, 61);                                 \
    CHI(t##05, t##06, t##07, t##08, t##09);                    \
                                                               \
    b0 = rotl(s##01 ^ d1, 1);                                  \
    b1 = rotl(s##07 ^ d2, 6);                                  \
    b2 = rotl(s##13 ^ d3, 25);                                 \
    b3 = rotl(s##19 ^ d4, 8);                                  \
    b4 = rotl(s##20 ^ d0, 18);                                 \
    CHI(t##10, t##11, t##12, t##13, t##14);                    \
                                                               \
    b0 = rotl(s##04 ^ d4, 27);                                 \
    b1 = rotl(s##05 ^ d0, 36);                                 \
    b2 = rotl(s##11 ^ d1, 10);                                 \
    b3 = rotl(s##17 ^ d2, 15);                                 \
    b4 = rotl(s##23 ^ d3, 56);                                 \
    CHI(t##15, t##16, t##17, t##18, t##19);                    \
                                                               \
    b0 = rotl(s##02 ^ d2, 62);                                 \
    b1 = rotl(s##08 ^ d3, 55);                                 \
    b2 = rotl(s##14 ^ d4, 39);                                 \
    b3 = rotl(s##15 ^ d0, 41);                                 \
    b4 = rotl(s##21 ^ d1, 2);                                  \
    CHI(t##20, t##21, t##22, t##23, t##24)

void hashtree_keccak256_generic(unsigned char* output, const unsigned char* input, uint64_t count) {
    uint64_t a00, a01, a02, a03, a04, a05, a06, a07, a08, a09, a10, a11, a12;
    uint64_t a13, a14, a15, a16, a17, a18, a19, a20, a21, a22, a23, a24;
    uint64_t e00, e01, e02, e03, e04, e05, e06, e07, e08, e09, e10, e11, e12;
    uint64_t e13, e14, e15, e16, e17, e18, e19, e20, e21, e22, e23, e24;
    uint64_t b0, b1, b2, b3, b4, c0, c1, c2, c3, c4, d0, d1, d2, d3, d4;

    for (uint64_t k = 0; k < count; k++) {
        const unsigned char* in = &input[k * 64];
        unsigned char* out = &output[k * 32];

        uint64_t m0 = le64(in);
        uint64_t m1 = le64(in + 8);
        uint64_t m2 = le64(in + 16);
        uint64_t m3 = le64(in + 24);
        uint64_t m4 = le64(in + 32);
        uint64_t m5 = le64(in + 40);
        uint64_t m6 = le64(in + 48);
        uint64_t m7 = le64(in + 56);

        /* Round 0: lanes 8 and 16 are the padding and lanes 9..15 and 17..24 are zero */
        c0 = m0 ^ m5;
        c1 = m1 ^ m6 ^ PAD_LAST;
        c2 = m2 ^ m7;
        c3 = m3 ^ PAD_FIRST;
        c4 = m4;
        THETA();

        b0 = m0 ^ d0;
        b1 = rotl(m6 ^ d1, 44);
        b2 = rotl(d2, 43);
        b3 = rotl(d3, 21);
        b4 = rotl(d4, 14);
        CHI(a00, a01, a02, a03, a04);
        a00 ^= RC[0];

        b0 = rotl(m3 ^ d3, 28);
        b1 = rotl(d4, 20);
        b2 = rotl(d0, 3);
        b3 = rotl(PAD_LAST ^ d1, 45);
        b4 = rotl(d2, 61);
        CHI(a05, a06, a07, a08, a09);

        b0 = rotl(m1 ^ d1, 1);
        b1 = rotl(m7 ^ d2, 6);
        b2 = rotl(d3, 25);
        b3 = rotl(d4, 8);
        b4 = rotl(d0, 18);
        CHI(a10, a11, a12, a13, a14);

        b0 = rotl(m4 ^ d4, 27);
        b1 = rotl(m5 ^ d0, 36);
        b2 = rotl(d1, 10);
        b3 = rotl(d2, 15);
        b4 = rotl(d3, 56);
        CHI(a15, a16, a17, a18, a19);

        b0 = rotl(m2 ^ d2, 62);
        b1 = rotl(PAD_FIRST ^ d3, 55);
        b2 = rotl(d4, 39);
        b3 = rotl(d0, 41);
        b4 = rotl(d1, 2);
        CHI(a20, a21, a22, a23, a24);

        /* Rounds 1..22, two at a time: a -> e -> a */
        for (int i = 1; i < 23; i += 2) {
            ROUND(a, e, RC[i]);
            ROUND(e, a, RC[i + 1]);
        }

        /* Round 23: the digest is the first four lanes of the first row */
        c0 = a00 ^ a05 ^ a10 ^ a15 ^ a20;
        c1 = a01 ^ a06 ^ a11 ^ a16 ^ a21;
        c2 = a02 ^ a07 ^ a12 ^ a17 ^ a22;
        c3 = a03 ^ a08 ^ a13 ^ a18 ^ a23;
        c4 = a04 ^ a09 ^ a14 ^ a19 ^ a24;
        THETA();

        b0 = a00 ^ d0;
        b1 = rotl(a06 ^ d1, 44);
        b2 = rotl(a12 ^ d2, 43);
        b3 = rotl(a18 ^ d3, 21);
        b4 = rotl(a24 ^ d4, 14);

        put_le64(out, b0 ^ (~b1 & b2) ^ RC[23]);
        put_le64(out + 8, b1 ^ (~b2 & b3));
        put_le64(out + 16, b2 ^ (~b3 & b4));
        put_le64(out + 24, b3 ^ (~b4 & b0));
    }
}
