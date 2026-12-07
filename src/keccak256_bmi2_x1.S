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
Keccak-256 (Ethereum's, with Keccak's original 0x01 padding) of 64 byte chunks,
one at a time, on the general purpose registers. It needs BMI1 and BMI2 for
ANDN and RORX.

A chunk and its padding fit in a single 136 byte block, so a digest is one
permutation of the state

    lanes 0..7      the chunk
    lane  8         0x0000000000000001      first padding byte
    lanes 9..15     0
    lane  16        0x8000000000000000      last padding byte
    lanes 17..24    0                       capacity

and the digest is lanes 0..3 after it.

The design is that of the four way hashtree_keccak256_avx2_x4, with a lane in
a 64 bit register where that one has a YMM: a round reads one copy of the state
on the stack and writes the other, a row at a time, and the first and last
rounds are specialized for the lanes that are constant and for the ones that
are never read. There are fifteen registers for the sixteen values of that
one, so only four lanes of the last row stay in registers, K0..K3, and the
pointers and counters live on the stack.
*/

#ifdef __x86_64__
.intel_syntax noprefix
.section .rodata
.align 64
.LRC:
	.quad	0x0000000000000001, 0x0000000000008082
	.quad	0x800000000000808a, 0x8000000080008000
	.quad	0x000000000000808b, 0x0000000080000001
	.quad	0x8000000080008081, 0x8000000000008009
	.quad	0x000000000000008a, 0x0000000000000088
	.quad	0x0000000080008009, 0x000000008000000a
	.quad	0x000000008000808b, 0x800000000000008b
	.quad	0x8000000000008089, 0x8000000000008003
	.quad	0x8000000000008002, 0x8000000000000080
	.quad	0x000000000000800a, 0x800000008000000a
	.quad	0x8000000080008081, 0x8000000000008080
	.quad	0x0000000080000001, 0x8000000080008008

#ifdef __WIN64__
	#define OUTPUT_PTR rcx
	#define DATA_PTR rdx
	#define NUM_BLKS r8
#else
	#define OUTPUT_PTR rdi
	#define DATA_PTR rsi
	#define NUM_BLKS rdx
#endif

// The row being computed, and the column parities before the first one
#define B0 rax
#define B1 rbx
#define B2 rcx
#define B3 rdx
#define B4 rbp

// Theta's effect on each column
#define D0 rsi
#define D1 rdi
#define D2 r8
#define D3 r9
#define D4 r10

// Lanes 20..23 of the state, the only ones that are not on the stack
#define K0 r11
#define K1 r12
#define K2 r13
#define K3 r14

#define TMP r15

#define SZ 8

// The two copies of the state, without lanes 20..23
#define _S0 0
#define _S1 200

#define _OUTPUT_PTR 400
#define _DATA_PTR 408
#define _NUM_BLKS 416
#define _TBL 424
#define _ROUND 432
#define FRAMESZ 440

// The column parities of the state at src, whose lanes 20..23 are K0..K3, into
// B0..B4
.macro PARITY src
	mov	B0, [rsp + \src + 0*SZ]
	mov	B1, [rsp + \src + 1*SZ]
	mov	B2, [rsp + \src + 2*SZ]
	mov	B3, [rsp + \src + 3*SZ]
	mov	B4, [rsp + \src + 4*SZ]
	xor	B0, [rsp + \src + 5*SZ]
	xor	B1, [rsp + \src + 6*SZ]
	xor	B2, [rsp + \src + 7*SZ]
	xor	B3, [rsp + \src + 8*SZ]
	xor	B4, [rsp + \src + 9*SZ]
	xor	B0, [rsp + \src + 10*SZ]
	xor	B1, [rsp + \src + 11*SZ]
	xor	B2, [rsp + \src + 12*SZ]
	xor	B3, [rsp + \src + 13*SZ]
	xor	B4, [rsp + \src + 14*SZ]
	xor	B0, [rsp + \src + 15*SZ]
	xor	B1, [rsp + \src + 16*SZ]
	xor	B2, [rsp + \src + 17*SZ]
	xor	B3, [rsp + \src + 18*SZ]
	xor	B4, [rsp + \src + 19*SZ]
	xor	B0, K0
	xor	B1, K1
	xor	B2, K2
	xor	B3, K3
	xor	B4, [rsp + \src + 24*SZ]
.endm

// Theta, from the column parities in B0..B4: D[x] = C[x-1] ^ ROL(C[x+1], 1)
.macro THETA
	rorx	D0, B1, 63
	rorx	D1, B2, 63
	rorx	D2, B3, 63
	rorx	D3, B4, 63
	rorx	D4, B0, 63
	xor	D0, B4
	xor	D1, B0
	xor	D2, B1
	xor	D3, B2
	xor	D4, B3
.endm

// Theta, rho and pi on one lane of the state at src: b = ROL(A[lane] ^ d, rot)
.macro THETA_RHO_PI b, d, src, lane, rot
	mov	\b, [rsp + \src + SZ*\lane]
	xor	\b, \d
.if (\rot) != 0
	rol	\b, \rot
.endif
.endm

// The same on one of the lanes 20..23, which are in a register. No one reads
// the lane again, so the register can be clobbered.
.macro THETA_RHO_PI_K b, d, k, rot
	xor	\k, \d
	rorx	\b, \k, (64-(\rot))
.endm

// The same on a lane that is zero
.macro THETA_RHO_PI_ZERO b, d, rot
	rorx	\b, \d, (64-(\rot))
.endm

// The same on a lane of the padding, whose only bit set is bit
.macro THETA_RHO_PI_PAD b, d, bit, rot
	rorx	\b, \d, (64-(\rot))
	btc	\b, ((\bit)+(\rot))%64
.endm

// Chi and iota on the row B0..B4, into row 0 of the state at dst. There is no
// register for the table of round constants: the constant is added to B0 once
// the two lanes that need B0 as it is are done, with TMP as the pointer.
.macro CHI_IOTA_ROW0 dst, rc
	andn	TMP, B4, B0
	xor	TMP, B3
	mov	[rsp + \dst + 3*SZ], TMP
	andn	TMP, B0, B1
	xor	TMP, B4
	mov	[rsp + \dst + 4*SZ], TMP
	mov	TMP, [rsp + _TBL]
	xor	B0, [TMP + \rc]
	andn	TMP, B1, B2
	xor	TMP, B0
	mov	[rsp + \dst + 0*SZ], TMP
	andn	TMP, B2, B3
	xor	TMP, B1
	mov	[rsp + \dst + 1*SZ], TMP
	andn	TMP, B3, B4
	xor	TMP, B2
	mov	[rsp + \dst + 2*SZ], TMP
.endm

// Chi on the row B0..B4, into row 1, 2 or 3 of the state at dst
.macro CHI_ROW dst, row
	andn	TMP, B1, B2
	xor	TMP, B0
	mov	[rsp + \dst + SZ*(5*\row + 0)], TMP
	andn	TMP, B2, B3
	xor	TMP, B1
	mov	[rsp + \dst + SZ*(5*\row + 1)], TMP
	andn	TMP, B3, B4
	xor	TMP, B2
	mov	[rsp + \dst + SZ*(5*\row + 2)], TMP
	andn	TMP, B4, B0
	xor	TMP, B3
	mov	[rsp + \dst + SZ*(5*\row + 3)], TMP
	andn	TMP, B0, B1
	xor	TMP, B4
	mov	[rsp + \dst + SZ*(5*\row + 4)], TMP
.endm

// Chi on the row B0..B4, into row 4 of the state at dst: K0..K3 and lane 24.
// It is the last row of a round, every one of the previous K0..K3 has been
// read by then.
.macro CHI_ROW4 dst
	andn	K0, B1, B2
	xor	K0, B0
	andn	K1, B2, B3
	xor	K1, B1
	andn	K2, B3, B4
	xor	K2, B2
	andn	K3, B4, B0
	xor	K3, B3
	andn	TMP, B0, B1
	xor	TMP, B4
	mov	[rsp + \dst + 24*SZ], TMP
.endm

// The first round, from the chunk in lanes 0..7 of the state at src, whose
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
	THETA_RHO_PI_PAD	B3, D1, 63, 45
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
	THETA_RHO_PI_PAD	B1, D3, 0, 55
	THETA_RHO_PI_ZERO	B2, D4, 39
	THETA_RHO_PI_ZERO	B3, D0, 41
	THETA_RHO_PI_ZERO	B4, D1, 2
	CHI_ROW4	\dst
.endm

// A round from the state at src into the state at dst
.macro KECCAK_ROUND src, dst, rc
	PARITY	\src
	THETA

	THETA_RHO_PI	B0, D0, \src, 0, 0
	THETA_RHO_PI	B1, D1, \src, 6, 44
	THETA_RHO_PI	B2, D2, \src, 12, 43
	THETA_RHO_PI	B3, D3, \src, 18, 21
	THETA_RHO_PI	B4, D4, \src, 24, 14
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
	CHI_ROW4	\dst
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
	THETA_RHO_PI	B4, D4, \src, 24, 14

	mov	TMP, [rsp + _TBL]
	andn	K0, B1, B2
	andn	K1, B2, B3
	andn	K2, B3, B4
	andn	K3, B4, B0
	xor	K0, B0
	xor	K1, B1
	xor	K2, B2
	xor	K3, B3
	xor	K0, [TMP + \rc]
.endm

.text
.global hashtree_keccak256_bmi2_x1
#ifndef __WIN64__
.type   hashtree_keccak256_bmi2_x1,%function
#endif
.align 16
hashtree_keccak256_bmi2_x1:
        endbr64
        cmp     NUM_BLKS, 0
        jne     .Lstart_routine
        ret
.Lstart_routine:
	push	rbx
	push	rbp
#ifdef __WIN64__
	push	rdi
	push	rsi
#endif
	push	r12
	push	r13
	push	r14
	push	r15
	sub	rsp, FRAMESZ

	// every register is needed for the state
	mov	[rsp + _OUTPUT_PTR], OUTPUT_PTR
	mov	[rsp + _DATA_PTR], DATA_PTR
	mov	[rsp + _NUM_BLKS], NUM_BLKS

.Lkeccak256_1_bmi2_loop:
	// Lanes 0..4 go straight to the column parities, and D0..D2 hold lanes
	// 5..7 until they are added to them
	mov	TMP, [rsp + _DATA_PTR]
	mov	B0, [TMP + 0*8]
	mov	B1, [TMP + 1*8]
	mov	B2, [TMP + 2*8]
	mov	B3, [TMP + 3*8]
	mov	B4, [TMP + 4*8]
	mov	D0, [TMP + 5*8]
	mov	D1, [TMP + 6*8]
	mov	D2, [TMP + 7*8]
	add	TMP, 64
	mov	[rsp + _DATA_PTR], TMP

	mov	[rsp + _S0 + 0*SZ], B0
	mov	[rsp + _S0 + 1*SZ], B1
	mov	[rsp + _S0 + 2*SZ], B2
	mov	[rsp + _S0 + 3*SZ], B3
	mov	[rsp + _S0 + 4*SZ], B4
	mov	[rsp + _S0 + 5*SZ], D0
	mov	[rsp + _S0 + 6*SZ], D1
	mov	[rsp + _S0 + 7*SZ], D2

	// Column parities of the padded block: lanes 9..15 and 17..24 are zero
	xor	B0, D0				// C0 = lane 0 ^ lane 5
	xor	B1, D1				// C1 = lane 1 ^ lane 6 ^ lane 16
	btc	B1, 63
	xor	B2, D2				// C2 = lane 2 ^ lane 7
	xor	B3, 1				// C3 = lane 3 ^ lane 8
						// C4 = lane 4

	lea	TMP, [rip + .LRC]
	mov	[rsp + _TBL], TMP

	FIRST_ROUND _S0, _S1, 0

	mov	dword ptr [rsp + _ROUND], 11
.align 16
.Lkeccak256_1_bmi2_rounds:
	KECCAK_ROUND _S1, _S0, 1*SZ
	KECCAK_ROUND _S0, _S1, 2*SZ
	add	qword ptr [rsp + _TBL], 2*SZ
	dec	dword ptr [rsp + _ROUND]
	jnz	.Lkeccak256_1_bmi2_rounds

	LAST_ROUND _S1, 1*SZ

	// write to output
	mov	TMP, [rsp + _OUTPUT_PTR]
	mov	[TMP + 0*8], K0
	mov	[TMP + 1*8], K1
	mov	[TMP + 2*8], K2
	mov	[TMP + 3*8], K3
	add	TMP, 32
	mov	[rsp + _OUTPUT_PTR], TMP

	dec	qword ptr [rsp + _NUM_BLKS]
	jnz	.Lkeccak256_1_bmi2_loop

	add	rsp, FRAMESZ
	pop	r15
	pop	r14
	pop	r13
	pop	r12
#ifdef __WIN64__
	pop	rsi
	pop	rdi
#endif
	pop	rbp
	pop	rbx
	ret

#ifdef __linux__
.size hashtree_keccak256_bmi2_x1,.-hashtree_keccak256_bmi2_x1
.section .note.GNU-stack,"",@progbits
#endif
#endif
