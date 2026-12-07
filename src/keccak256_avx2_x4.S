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

The four states are interleaved as in the multi-buffer Keccak of Intel's
	https://github.com/intel/intel-ipsec-mb
which is licensed under the BSD 3-Clause License and is
Copyright (c) 2012-2026, Intel Corporation
and as in the KeccakP-1600-times4 of the eXtended Keccak Code Package
	https://github.com/XKCP/XKCP
*/

/*
Keccak-256 (Ethereum's, with Keccak's original 0x01 padding) of 64 byte chunks,
four at a time. A last lone chunk is left to hashtree_keccak256_bmi2_x1.

A chunk and its padding fit in a single 136 byte block, so a digest is one
permutation of the state

    lanes 0..7      the chunk
    lane  8         0x0000000000000001      first padding byte
    lanes 9..15     0
    lane  16        0x8000000000000000      last padding byte
    lanes 17..24    0                       capacity

and the digest is lanes 0..3 after it. Lane i of the four states shares one YMM
register, or 32 bytes of the stack.

A round reads one copy of the state and writes the other, a whole row at a
time: the five lanes that pi sends to the row are loaded with theta's D folded
in and rotated by their rho, then chi writes the row. The last row is not
written to the stack, it stays in K0..K4 for the next round. This keeps exactly
sixteen values live: K0..K4, D0..D4, B0..B4 and a temporary.

What can be hardcoded for a 64 byte chunk, unlike SHA256 where the padding is a
whole block whose schedule is known, is the first and the last round:

  - seventeen of the lanes entering the first round are constants, so the
    column parities take five XORs and the fifteen lanes that are zero are just
    rotations of D. Nothing but the eight lanes of the chunk is written to the
    stack before it.
  - only the first four lanes of the first row are read after the last round,
    so it computes that row alone.

AVX2 has no 64 bit rotation, and the obvious two shifts and an OR are what
limits this code on the processors it was tuned on (AMD Zen 2), where every
vector shift and every vector store wait for the same execution port. So

  - a rotation by a whole number of bytes is a byte shuffle,
  - a rotation by one bit doubles the lane and adds the bit that fell off,
    which a signed comparison with zero gives,
  - a rotation by one more bit than a whole number of bytes is both,
  - four of the rotations by less than 16 bits multiply the 16 bit words of
    the lane by a power of two: the low halves of the products are the words
    shifted left and the high halves are the bits that move to the next word,
  - the last row is kept in registers rather than stored,

which leaves 35 shifts and 20 stores in a round, out of the 58 and 25 that two
shifts for each of the 29 rotations and a store for each lane would take. Five
of those shifts are theta's, which doubles with an addition but still shifts
the top bit down: they are the first thing a round does, when nothing else is
ready for that port. Converting more rotations to multiplications does not pay,
they wait for a single port as well.
*/

#ifdef __x86_64__
.intel_syntax noprefix
.section .rodata
.align 64
.LRC_4:
	.quad	0x0000000000000001, 0x0000000000000001, 0x0000000000000001, 0x0000000000000001
	.quad	0x0000000000008082, 0x0000000000008082, 0x0000000000008082, 0x0000000000008082
	.quad	0x800000000000808a, 0x800000000000808a, 0x800000000000808a, 0x800000000000808a
	.quad	0x8000000080008000, 0x8000000080008000, 0x8000000080008000, 0x8000000080008000
	.quad	0x000000000000808b, 0x000000000000808b, 0x000000000000808b, 0x000000000000808b
	.quad	0x0000000080000001, 0x0000000080000001, 0x0000000080000001, 0x0000000080000001
	.quad	0x8000000080008081, 0x8000000080008081, 0x8000000080008081, 0x8000000080008081
	.quad	0x8000000000008009, 0x8000000000008009, 0x8000000000008009, 0x8000000000008009
	.quad	0x000000000000008a, 0x000000000000008a, 0x000000000000008a, 0x000000000000008a
	.quad	0x0000000000000088, 0x0000000000000088, 0x0000000000000088, 0x0000000000000088
	.quad	0x0000000080008009, 0x0000000080008009, 0x0000000080008009, 0x0000000080008009
	.quad	0x000000008000000a, 0x000000008000000a, 0x000000008000000a, 0x000000008000000a
	.quad	0x000000008000808b, 0x000000008000808b, 0x000000008000808b, 0x000000008000808b
	.quad	0x800000000000008b, 0x800000000000008b, 0x800000000000008b, 0x800000000000008b
	.quad	0x8000000000008089, 0x8000000000008089, 0x8000000000008089, 0x8000000000008089
	.quad	0x8000000000008003, 0x8000000000008003, 0x8000000000008003, 0x8000000000008003
	.quad	0x8000000000008002, 0x8000000000008002, 0x8000000000008002, 0x8000000000008002
	.quad	0x8000000000000080, 0x8000000000000080, 0x8000000000000080, 0x8000000000000080
	.quad	0x000000000000800a, 0x000000000000800a, 0x000000000000800a, 0x000000000000800a
	.quad	0x800000008000000a, 0x800000008000000a, 0x800000008000000a, 0x800000008000000a
	.quad	0x8000000080008081, 0x8000000080008081, 0x8000000080008081, 0x8000000080008081
	.quad	0x8000000000008080, 0x8000000000008080, 0x8000000000008080, 0x8000000000008080
	.quad	0x0000000080000001, 0x0000000080000001, 0x0000000080000001, 0x0000000080000001
	.quad	0x8000000080008008, 0x8000000080008008, 0x8000000080008008, 0x8000000080008008

.LPAD_FIRST_4:
	.quad	0x0000000000000001, 0x0000000000000001, 0x0000000000000001, 0x0000000000000001
.LPAD_LAST_4:
	.quad	0x8000000000000000, 0x8000000000000000, 0x8000000000000000, 0x8000000000000000

// Rotations of every lane by a whole number of bytes
.LROL8_MASK:
	.quad	0x0605040302010007, 0x0e0d0c0b0a09080f
	.quad	0x0605040302010007, 0x0e0d0c0b0a09080f
.LROL16_MASK:
	.quad	0x0504030201000706, 0x0d0c0b0a09080f0e
	.quad	0x0504030201000706, 0x0d0c0b0a09080f0e
.LROL24_MASK:
	.quad	0x0403020100070605, 0x0c0b0a09080f0e0d
	.quad	0x0403020100070605, 0x0c0b0a09080f0e0d
.LROL40_MASK:
	.quad	0x0201000706050403, 0x0a09080f0e0d0c0b
	.quad	0x0201000706050403, 0x0a09080f0e0d0c0b
.LROL56_MASK:
	.quad	0x0007060504030201, 0x080f0e0d0c0b0a09
	.quad	0x0007060504030201, 0x080f0e0d0c0b0a09

// Powers of two in every 16 bit word
.LPOW2_3_16:
	.quad	0x0008000800080008, 0x0008000800080008, 0x0008000800080008, 0x0008000800080008
.LPOW2_10_16:
	.quad	0x0400040004000400, 0x0400040004000400, 0x0400040004000400, 0x0400040004000400
.LPOW2_14_16:
	.quad	0x4000400040004000, 0x4000400040004000, 0x4000400040004000, 0x4000400040004000
.LPOW2_15_16:
	.quad	0x8000800080008000, 0x8000800080008000, 0x8000800080008000, 0x8000800080008000

#ifdef __WIN64__
	#define OUTPUT_PTR rcx
	#define DATA_PTR rdx
	#define NUM_BLKS r8
	#define TBL rsi
	#define IDX1 r9
	#define IDX2 r10
	#define IDX3 r11
#else
	#define OUTPUT_PTR rdi
	#define DATA_PTR rsi
	#define NUM_BLKS rdx
	#define TBL rcx
	#define IDX1 r8
	#define IDX2 r9
	#define IDX3 r10
#endif

#define ROUND rax

// Lanes 20..24 of the state, the only ones that are not on the stack
#define K0 ymm0
#define K1 ymm1
#define K2 ymm2
#define K3 ymm3
#define K4 ymm4

// Theta's effect on each column
#define D0 ymm5
#define D1 ymm6
#define D2 ymm7
#define D3 ymm8
#define D4 ymm9

// The row being computed, and the column parities before the first one
#define B0 ymm10
#define B1 ymm11
#define B2 ymm12
#define B3 ymm13
#define B4 ymm14

#define TMP ymm15

// Aliases to transpose the chunks and the digests
#define TT0 ymm5
#define TT1 ymm6
#define TT2 ymm7
#define TT3 ymm8
#define XTT0 xmm5
#define XTT1 xmm6
#define XTT2 xmm7
#define XTT3 xmm8

#define SZ4 32

// The two copies of lanes 0..19 of the state
#define _S0 0
#define _S1 640

#ifdef __WIN64__
	#define _XMM_SAVE 1280
	#define FRAMESZ 1440
#else
	#define FRAMESZ 1280
#endif

// reg = ROL(src, 1) without a shift, reg may be src
.macro PROLQ_1_nd reg, src
	vpxor	TMP, TMP, TMP
	vpcmpgtq	TMP, TMP, \src		// -1 if the top bit is set
	vpaddq	\reg, \src, \src
	vpsubq	\reg, \reg, TMP
.endm

// reg = ROL(src, imm) for imm < 16 without a shift, reg may be src. pow2 is
// 1 << imm in every 16 bit word.
.macro PROLQ_MUL_nd reg, src, pow2
	vpmulhuw	TMP, \src, [rip + \pow2]	// the bits leaving each word
	vpmullw	\reg, \src, [rip + \pow2]
	vpshufb	TMP, TMP, [rip + .LROL16_MASK]	// enter the next one
	vpor	\reg, \reg, TMP
.endm

// reg = ROL(src, imm), reg may be src
.macro PROLQ_nd reg, src, imm
.if (\imm) == 1
	PROLQ_1_nd	\reg, \src
.elseif (\imm) == 3
	PROLQ_MUL_nd	\reg, \src, .LPOW2_3_16
.elseif (\imm) == 8
	vpshufb	\reg, \src, [rip + .LROL8_MASK]
.elseif (\imm) == 10
	PROLQ_MUL_nd	\reg, \src, .LPOW2_10_16
.elseif (\imm) == 14
	PROLQ_MUL_nd	\reg, \src, .LPOW2_14_16
.elseif (\imm) == 15
	PROLQ_MUL_nd	\reg, \src, .LPOW2_15_16
.elseif (\imm) == 25
	vpshufb	\reg, \src, [rip + .LROL24_MASK]
	PROLQ_1_nd	\reg, \reg
.elseif (\imm) == 41
	vpshufb	\reg, \src, [rip + .LROL40_MASK]
	PROLQ_1_nd	\reg, \reg
.elseif (\imm) == 56
	vpshufb	\reg, \src, [rip + .LROL56_MASK]
.else
	vpsllq	TMP, \src, \imm
	vpsrlq	\reg, \src, (64-(\imm))
	vpor	\reg, \reg, TMP
.endif
.endm

// reg = ROL(reg, imm)
.macro PROLQ reg, imm
.if (\imm) != 0
	PROLQ_nd	\reg, \reg, \imm
.endif
.endm

// Loads lanes i and i+1 of the four chunks, i = offset / 8. The chunks are at
// DATA_PTR + {0, 2*IDX1, 2*IDX2, 2*IDX3}
//
// r0 = {d0 c0 b0 a0}
// r1 = {d1 c1 b1 a1}
.macro TRANSPOSE2_U64_LOAD4 r0, r1, t0, xt0, t1, xt1, offset
	vmovdqu	\xt0, [DATA_PTR + \offset]
	vmovdqu	\xt1, [DATA_PTR + 2*IDX1 + \offset]
	vinserti128	\t0, \t0, [DATA_PTR + 2*IDX2 + \offset], 0x01	// t0 = {c1 c0 a1 a0}
	vinserti128	\t1, \t1, [DATA_PTR + 2*IDX3 + \offset], 0x01	// t1 = {d1 d0 b1 b0}
	vpunpcklqdq	\r0, \t0, \t1
	vpunpckhqdq	\r1, \t0, \t1
.endm

// The column parities of the state at src, whose lanes 20..24 are K0..K4, into
// B0..B4. The row that was written last is read last.
.macro PARITY src
	vmovdqa	B0, [rsp + \src + 0*SZ4]
	vmovdqa	B1, [rsp + \src + 1*SZ4]
	vmovdqa	B2, [rsp + \src + 2*SZ4]
	vmovdqa	B3, [rsp + \src + 3*SZ4]
	vmovdqa	B4, [rsp + \src + 4*SZ4]
	vpxor	B0, B0, [rsp + \src + 5*SZ4]
	vpxor	B1, B1, [rsp + \src + 6*SZ4]
	vpxor	B2, B2, [rsp + \src + 7*SZ4]
	vpxor	B3, B3, [rsp + \src + 8*SZ4]
	vpxor	B4, B4, [rsp + \src + 9*SZ4]
	vpxor	B0, B0, [rsp + \src + 10*SZ4]
	vpxor	B1, B1, [rsp + \src + 11*SZ4]
	vpxor	B2, B2, [rsp + \src + 12*SZ4]
	vpxor	B3, B3, [rsp + \src + 13*SZ4]
	vpxor	B4, B4, [rsp + \src + 14*SZ4]
	vpxor	B0, B0, [rsp + \src + 15*SZ4]
	vpxor	B1, B1, [rsp + \src + 16*SZ4]
	vpxor	B2, B2, [rsp + \src + 17*SZ4]
	vpxor	B3, B3, [rsp + \src + 18*SZ4]
	vpxor	B4, B4, [rsp + \src + 19*SZ4]
	vpxor	B0, B0, K0
	vpxor	B1, B1, K1
	vpxor	B2, B2, K2
	vpxor	B3, B3, K3
	vpxor	B4, B4, K4
.endm

// d = c_prev ^ ROL(c_next, 1). These shifts cost nothing, see above.
.macro THETA_D d, c_prev, c_next
	vpsrlq	TMP, \c_next, 63
	vpaddq	\d, \c_next, \c_next
	vpor	\d, \d, TMP
	vpxor	\d, \d, \c_prev
.endm

// Theta, from the column parities in B0..B4: D[x] = C[x-1] ^ ROL(C[x+1], 1)
.macro THETA
	THETA_D	D0, B4, B1
	THETA_D	D1, B0, B2
	THETA_D	D2, B1, B3
	THETA_D	D3, B2, B4
	THETA_D	D4, B3, B0
.endm

// Theta, rho and pi on one lane of the state at src: b = ROL(A[lane] ^ d, rot)
.macro THETA_RHO_PI b, d, src, lane, rot
	vpxor	\b, \d, [rsp + \src + SZ4*\lane]
	PROLQ	\b, \rot
.endm

// The same on one of the lanes 20..24, which are in a register
.macro THETA_RHO_PI_K b, d, k, rot
	vpxor	\b, \d, \k
	PROLQ	\b, \rot
.endm

// The same on a lane that is zero
.macro THETA_RHO_PI_ZERO b, d, rot
	PROLQ_nd	\b, \d, \rot
.endm

// The same on a lane of the padding
.macro THETA_RHO_PI_PAD b, d, pad, rot
	vpxor	\b, \d, [rip + \pad]
	PROLQ	\b, \rot
.endm

// Chi and iota on the row B0..B4, into row 0 of the state at dst
.macro CHI_IOTA_ROW0 dst, rc
	vpandn	TMP, B1, B2
	vpxor	TMP, TMP, B0
	vpxor	TMP, TMP, [TBL + \rc]
	vmovdqa	[rsp + \dst + 0*SZ4], TMP
	vpandn	TMP, B2, B3
	vpxor	TMP, TMP, B1
	vmovdqa	[rsp + \dst + 1*SZ4], TMP
	vpandn	TMP, B3, B4
	vpxor	TMP, TMP, B2
	vmovdqa	[rsp + \dst + 2*SZ4], TMP
	vpandn	TMP, B4, B0
	vpxor	TMP, TMP, B3
	vmovdqa	[rsp + \dst + 3*SZ4], TMP
	vpandn	TMP, B0, B1
	vpxor	TMP, TMP, B4
	vmovdqa	[rsp + \dst + 4*SZ4], TMP
.endm

// Chi on the row B0..B4, into row 1, 2 or 3 of the state at dst
.macro CHI_ROW dst, row
	vpandn	TMP, B1, B2
	vpxor	TMP, TMP, B0
	vmovdqa	[rsp + \dst + SZ4*(5*\row + 0)], TMP
	vpandn	TMP, B2, B3
	vpxor	TMP, TMP, B1
	vmovdqa	[rsp + \dst + SZ4*(5*\row + 1)], TMP
	vpandn	TMP, B3, B4
	vpxor	TMP, TMP, B2
	vmovdqa	[rsp + \dst + SZ4*(5*\row + 2)], TMP
	vpandn	TMP, B4, B0
	vpxor	TMP, TMP, B3
	vmovdqa	[rsp + \dst + SZ4*(5*\row + 3)], TMP
	vpandn	TMP, B0, B1
	vpxor	TMP, TMP, B4
	vmovdqa	[rsp + \dst + SZ4*(5*\row + 4)], TMP
.endm

// Chi on the row B0..B4, into row 4 of the state: K0..K4. It is the last row
// of a round, every lane of the previous K0..K4 has been read by then.
.macro CHI_ROW4
	vpandn	TMP, B1, B2
	vpxor	K0, TMP, B0
	vpandn	TMP, B2, B3
	vpxor	K1, TMP, B1
	vpandn	TMP, B3, B4
	vpxor	K2, TMP, B2
	vpandn	TMP, B4, B0
	vpxor	K3, TMP, B3
	vpandn	TMP, B0, B1
	vpxor	K4, TMP, B4
.endm

// The first round, from the chunks in lanes 0..7 of the state at src, whose
// column parities are in B0..B4, into the state at dst. Lanes 8 and 16 are the
// padding, every other lane is zero.
.macro FIRST_ROUND src, dst, rc
	THETA

	THETA_RHO_PI		B0, D0, \src, 0, 0
	THETA_RHO_PI		B1, D1, \src, 6, 44
	THETA_RHO_PI_ZERO	B2, D2, 43
	THETA_RHO_PI_ZERO	B3, D3, 21
	THETA_RHO_PI_ZERO	B4, D4, 14
	CHI_IOTA_ROW0	\dst, \rc

	THETA_RHO_PI		B0, D3, \src, 3, 28
	THETA_RHO_PI_ZERO	B1, D4, 20
	THETA_RHO_PI_ZERO	B2, D0, 3
	THETA_RHO_PI_PAD	B3, D1, .LPAD_LAST_4, 45
	THETA_RHO_PI_ZERO	B4, D2, 61
	CHI_ROW	\dst, 1

	THETA_RHO_PI		B0, D1, \src, 1, 1
	THETA_RHO_PI		B1, D2, \src, 7, 6
	THETA_RHO_PI_ZERO	B2, D3, 25
	THETA_RHO_PI_ZERO	B3, D4, 8
	THETA_RHO_PI_ZERO	B4, D0, 18
	CHI_ROW	\dst, 2

	THETA_RHO_PI		B0, D4, \src, 4, 27
	THETA_RHO_PI		B1, D0, \src, 5, 36
	THETA_RHO_PI_ZERO	B2, D1, 10
	THETA_RHO_PI_ZERO	B3, D2, 15
	THETA_RHO_PI_ZERO	B4, D3, 56
	CHI_ROW	\dst, 3

	THETA_RHO_PI		B0, D2, \src, 2, 62
	THETA_RHO_PI_PAD	B1, D3, .LPAD_FIRST_4, 55
	THETA_RHO_PI_ZERO	B2, D4, 39
	THETA_RHO_PI_ZERO	B3, D0, 41
	THETA_RHO_PI_ZERO	B4, D1, 2
	CHI_ROW4
.endm

// A round from the state at src into the state at dst
.macro KECCAK_ROUND src, dst, rc
	PARITY	\src
	THETA

	THETA_RHO_PI	B0, D0, \src, 0, 0
	THETA_RHO_PI	B1, D1, \src, 6, 44
	THETA_RHO_PI	B2, D2, \src, 12, 43
	THETA_RHO_PI	B3, D3, \src, 18, 21
	THETA_RHO_PI_K	B4, D4, K4, 14
	CHI_IOTA_ROW0	\dst, \rc

	THETA_RHO_PI	B0, D3, \src, 3, 28
	THETA_RHO_PI	B1, D4, \src, 9, 20
	THETA_RHO_PI	B2, D0, \src, 10, 3
	THETA_RHO_PI	B3, D1, \src, 16, 45
	THETA_RHO_PI_K	B4, D2, K2, 61
	CHI_ROW	\dst, 1

	THETA_RHO_PI	B0, D1, \src, 1, 1
	THETA_RHO_PI	B1, D2, \src, 7, 6
	THETA_RHO_PI	B2, D3, \src, 13, 25
	THETA_RHO_PI	B3, D4, \src, 19, 8
	THETA_RHO_PI_K	B4, D0, K0, 18
	CHI_ROW	\dst, 2

	THETA_RHO_PI	B0, D4, \src, 4, 27
	THETA_RHO_PI	B1, D0, \src, 5, 36
	THETA_RHO_PI	B2, D1, \src, 11, 10
	THETA_RHO_PI	B3, D2, \src, 17, 15
	THETA_RHO_PI_K	B4, D3, K3, 56
	CHI_ROW	\dst, 3

	THETA_RHO_PI	B0, D2, \src, 2, 62
	THETA_RHO_PI	B1, D3, \src, 8, 55
	THETA_RHO_PI	B2, D4, \src, 14, 39
	THETA_RHO_PI	B3, D0, \src, 15, 41
	THETA_RHO_PI_K	B4, D1, K1, 2
	CHI_ROW4
.endm

// The last round, from the state at src: only lanes 0..3 are computed, into
// K0..K3
.macro LAST_ROUND src, rc
	PARITY	\src
	THETA

	THETA_RHO_PI	B0, D0, \src, 0, 0
	THETA_RHO_PI	B1, D1, \src, 6, 44
	THETA_RHO_PI	B2, D2, \src, 12, 43
	THETA_RHO_PI	B3, D3, \src, 18, 21
	THETA_RHO_PI_K	B4, D4, K4, 14

	vpandn	TMP, B1, B2
	vpxor	K0, TMP, B0
	vpxor	K0, K0, [TBL + \rc]
	vpandn	TMP, B2, B3
	vpxor	K1, TMP, B1
	vpandn	TMP, B3, B4
	vpxor	K2, TMP, B2
	vpandn	TMP, B4, B0
	vpxor	K3, TMP, B3
.endm

.text
.global hashtree_keccak256_avx2_x4
#ifndef __WIN64__
.type   hashtree_keccak256_avx2_x4,%function
#endif
.align 16
hashtree_keccak256_avx2_x4:
        endbr64
        cmp     NUM_BLKS, 0
        jne     .Lstart_routine
        ret
.Lstart_routine:
	push	rbp
#ifdef __WIN64__
	push	rsi
#endif
	mov	rbp, rsp
	and	rsp, ~31
	sub	rsp, FRAMESZ
#ifdef __WIN64__
	vmovdqa	[rsp + _XMM_SAVE + 0*16], xmm6
	vmovdqa	[rsp + _XMM_SAVE + 1*16], xmm7
	vmovdqa	[rsp + _XMM_SAVE + 2*16], xmm8
	vmovdqa	[rsp + _XMM_SAVE + 3*16], xmm9
	vmovdqa	[rsp + _XMM_SAVE + 4*16], xmm10
	vmovdqa	[rsp + _XMM_SAVE + 5*16], xmm11
	vmovdqa	[rsp + _XMM_SAVE + 6*16], xmm12
	vmovdqa	[rsp + _XMM_SAVE + 7*16], xmm13
	vmovdqa	[rsp + _XMM_SAVE + 8*16], xmm14
	vmovdqa	[rsp + _XMM_SAVE + 9*16], xmm15
#endif

	// The chunk of state i is at DATA_PTR + 2*IDXi and its digest goes to
	// OUTPUT_PTR + IDXi
	mov	IDX1, 1*32
	mov	IDX2, 2*32
	mov	IDX3, 3*32

	cmp	NUM_BLKS, 4
	jb	.Lkeccak256_4_avx2_last

.align 16
.Lkeccak256_4_avx2_loop:
	// Transpose the chunks: lanes 0..4 go straight to the column parities
	TRANSPOSE2_U64_LOAD4 B0, B1, TT0, XTT0, TT1, XTT1, 0
	TRANSPOSE2_U64_LOAD4 B2, B3, TT2, XTT2, TT3, XTT3, 16
	TRANSPOSE2_U64_LOAD4 B4, K0, TT0, XTT0, TT1, XTT1, 32
	TRANSPOSE2_U64_LOAD4 K1, K2, TT2, XTT2, TT3, XTT3, 48

	vmovdqa	[rsp + _S0 + 0*SZ4], B0
	vmovdqa	[rsp + _S0 + 1*SZ4], B1
	vmovdqa	[rsp + _S0 + 2*SZ4], B2
	vmovdqa	[rsp + _S0 + 3*SZ4], B3
	vmovdqa	[rsp + _S0 + 4*SZ4], B4
	vmovdqa	[rsp + _S0 + 5*SZ4], K0
	vmovdqa	[rsp + _S0 + 6*SZ4], K1
	vmovdqa	[rsp + _S0 + 7*SZ4], K2

	// Column parities of the padded block: lanes 9..15 and 17..24 are zero
	vpxor	B0, B0, K0			// C0 = lane 0 ^ lane 5
	vpxor	B1, B1, K1			// C1 = lane 1 ^ lane 6 ^ lane 16
	vpxor	B1, B1, [rip + .LPAD_LAST_4]
	vpxor	B2, B2, K2			// C2 = lane 2 ^ lane 7
	vpxor	B3, B3, [rip + .LPAD_FIRST_4]	// C3 = lane 3 ^ lane 8
						// C4 = lane 4

	lea	TBL, [rip + .LRC_4]

	// Round 0
	FIRST_ROUND _S0, _S1, 0

	// Rounds 1 to 22
	mov	ROUND, 11
.align 16
.Lkeccak256_4_avx2_rounds:
	KECCAK_ROUND _S1, _S0, 1*SZ4
	KECCAK_ROUND _S0, _S1, 2*SZ4
	add	TBL, 2*SZ4
	dec	ROUND
	jnz	.Lkeccak256_4_avx2_rounds

	// Round 23
	LAST_ROUND _S1, 1*SZ4

	// transpose the digests
	//
	// K0 = {d0 c0 b0 a0}
	// K1 = {d1 c1 b1 a1}
	// K2 = {d2 c2 b2 a2}
	// K3 = {d3 c3 b3 a3}
	vpunpcklqdq	TT0, K0, K1		// TT0 = {c1 c0 a1 a0}
	vpunpckhqdq	TT1, K0, K1		// TT1 = {d1 d0 b1 b0}
	vpunpcklqdq	TT2, K2, K3		// TT2 = {c3 c2 a3 a2}
	vpunpckhqdq	TT3, K2, K3		// TT3 = {d3 d2 b3 b2}

	// write to output

	vmovdqu	[OUTPUT_PTR + 0*16], XTT0
	vmovdqu	[OUTPUT_PTR + 1*16], XTT2
	vmovdqu	[OUTPUT_PTR + IDX1 + 0*16], XTT1
	vmovdqu	[OUTPUT_PTR + IDX1 + 1*16], XTT3
	vextracti128	[OUTPUT_PTR + IDX2 + 0*16], TT0, 0x01
	vextracti128	[OUTPUT_PTR + IDX2 + 1*16], TT2, 0x01
	vextracti128	[OUTPUT_PTR + IDX3 + 0*16], TT1, 0x01
	vextracti128	[OUTPUT_PTR + IDX3 + 1*16], TT3, 0x01

	// update pointers and loop

	add	DATA_PTR, 64*4
	add	OUTPUT_PTR, 32*4
	sub	NUM_BLKS, 4
	cmp	NUM_BLKS, 4
	jae	.Lkeccak256_4_avx2_loop

.Lkeccak256_4_avx2_last:
	// Fewer than four chunks are left. None or a single one are for
	// hashtree_keccak256_bmi2_x1, which is faster on a lone chunk.
	cmp	NUM_BLKS, 2
	jb	.Lkeccak256_4_avx2_epilog

	// Two or three are hashed here: the states without a chunk hash the
	// first one again and write its digest again.
	xor	IDX3, IDX3
	cmp	NUM_BLKS, 3
	cmovb	IDX2, IDX3
	mov	NUM_BLKS, 4
	jmp	.Lkeccak256_4_avx2_loop

.Lkeccak256_4_avx2_epilog:
#ifdef __WIN64__
	vmovdqa	xmm6,[rsp + _XMM_SAVE + 0*16]
	vmovdqa	xmm7,[rsp + _XMM_SAVE + 1*16]
	vmovdqa	xmm8,[rsp + _XMM_SAVE + 2*16]
	vmovdqa	xmm9,[rsp + _XMM_SAVE + 3*16]
	vmovdqa	xmm10,[rsp + _XMM_SAVE + 4*16]
	vmovdqa	xmm11,[rsp + _XMM_SAVE + 5*16]
	vmovdqa	xmm12,[rsp + _XMM_SAVE + 6*16]
	vmovdqa	xmm13,[rsp + _XMM_SAVE + 7*16]
	vmovdqa	xmm14,[rsp + _XMM_SAVE + 8*16]
	vmovdqa	xmm15,[rsp + _XMM_SAVE + 9*16]
#endif
	vzeroupper

	mov     rsp,rbp
#ifdef __WIN64__
	pop rsi
#endif
	pop     rbp
        jmp     hashtree_keccak256_bmi2_x1

#ifdef __linux__
.size hashtree_keccak256_avx2_x4,.-hashtree_keccak256_avx2_x4
.section .note.GNU-stack,"",@progbits
#endif
#endif
