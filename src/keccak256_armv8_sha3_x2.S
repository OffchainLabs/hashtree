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
two at a time, with the SHA3 instructions of ARMv8.2-A: EOR3, RAX1, XAR and
BCAX, as in the Apple Silicon M1 and every one after it.

A chunk and its padding fit in a single 136 byte block, so a digest is one
permutation of the state

    lanes 0..7      the chunk
    lane  8         0x0000000000000001      first padding byte
    lanes 9..15     0
    lane  16        0x8000000000000000      last padding byte
    lanes 17..24    0                       capacity

and the digest is lanes 0..3 after it. Lane i of the two states shares one
vector register.

The design is that of hashtree_keccak256_avx2_x4, but there are thirty two
vector registers here: the state never leaves A00..A24 and a round is done in
place with the seven that are left, without a single move.

  - Theta: two EOR3 give the parity of a column and a RAX1 gives a D from two
    of them. The parities take five of the seven registers, and three of the
    D take the place of a parity that is not needed anymore, so two registers
    are free again after it.
  - Rho and pi: a XAR adds D to a lane and rotates it. Pi moves the lanes
    along a single cycle of length twenty four, so a lane is written where the
    lane before it in the cycle has just been read from.
  - Chi: a BCAX is one lane of it. A row is done in place too, but its first
    two lanes are still needed once they are overwritten, so rho and pi leave
    these ten lanes somewhere else: two in the registers that theta left
    free, five in the place of a D, each being the last lane that needs it,
    and three in the place of the first two lanes of another row, which is
    free as those are elsewhere too and which chi only writes to later.
  - Iota: the round constant is loaded where D0 was.

That is 66 instructions for a round. What can be hardcoded for a 64 byte chunk
is, as on x86, the first and the last round:

  - seventeen of the lanes entering the first round are constants, so the
    column parities take four instructions instead of ten and the fifteen
    lanes that are zero are just rotations of D. Only the eight lanes of the
    chunk, the two of the padding and one that is zero are ever loaded.
  - only the first four lanes of the first row are read after the last round,
    so it computes that row alone: 25 instructions.

Each of these instructions takes two cycles on any of the four vector units of
Apple's cores, so a round could take 16.5 cycles. It takes about 20: every D
needs every lane of the round before it, so two rounds never overlap and the
units wait while the parities and D, fifteen instructions and three levels
deep, go through. The order of the instructions within a round makes little
difference, the ones that were timed on an M4 are all within 2% of this one.
*/

#ifdef __aarch64__
.text
.arch armv8.2-a+sha3

output		.req x0
input		.req x1
count		.req x2

tbl		.req x3
round		.req x4

// The second chunk is at input + 2*idx and its digest goes to output + idx
idx		.req x5
input2		.req x6
output2		.req x7

// The state
A00		.req v0
A01		.req v1
A02		.req v2
A03		.req v3
A04		.req v4
A05		.req v5
A06		.req v6
A07		.req v7
A08		.req v8
A09		.req v9
A10		.req v10
A11		.req v11
A12		.req v12
A13		.req v13
A14		.req v14
A15		.req v15
A16		.req v16
A17		.req v17
A18		.req v18
A19		.req v19
A20		.req v20
A21		.req v21
A22		.req v22
A23		.req v23
A24		.req v24

// Theta's effect on each column
D0_		.req v25
D1_		.req v26
D2_		.req v27
D3_		.req v28
D4_		.req v29

// The two registers that theta leaves free
T0		.req v30
T1		.req v31

// The column parities: C0, C1 and C3 are overwritten by D0, D2 and D3
C0		.req v25
C1		.req v27
C2		.req v30
C3		.req v28
C4		.req v31

// The first two lanes of each row between rho and pi and chi, the ones that
// are not in their place: B00 is where D0 was, B01 where lane 5 is, and so on
B00_		.req v25
B01_		.req v5
B05_		.req v29
B06_		.req v31
B10_		.req v26
B11_		.req v27
B15_		.req v20
B16_		.req v21
B20_		.req v30
B21_		.req v28

// The round constant, once B00 has been read
RC		.req v25
RCQ		.req q25

// A lane that is zero before the first round, and that nothing is written to
// until its row's chi
ZERO		.req v10

// The padding, in its lanes
PADQ_FIRST	.req q8
PADQ_LAST	.req q16

// Aliases to transpose the chunks and the digests
TT0		.req v25
TT1		.req v26
TT2		.req v27
TT3		.req v28
TQ0		.req q25
TQ1		.req q26
TQ2		.req q27
TQ3		.req q28

#define SZ2 16

// The padding follows the round constants
#define _PAD 24*SZ2

// Loads lanes i..i+3 of the two chunks into r0..r3, i = offset / 8
//
// r0 = {b0 a0}
// r1 = {b1 a1}
// r2 = {b2 a2}
// r3 = {b3 a3}
.macro TRANSPOSE2_U64_LOAD4 r0, r1, r2, r3, offset
	ldp	TQ0, TQ1, [input, #\offset]		// TT0 = {a1 a0}, TT1 = {a3 a2}
	ldp	TQ2, TQ3, [input2, #\offset]		// TT2 = {b1 b0}, TT3 = {b3 b2}
	zip1	\r0\().2d, TT0.2d, TT2.2d
	zip2	\r1\().2d, TT0.2d, TT2.2d
	zip1	\r2\().2d, TT1.2d, TT3.2d
	zip2	\r3\().2d, TT1.2d, TT3.2d
.endm

// The column parities of the state, into C0..C4. Lane 0 is the last one that
// the round before writes to.
.macro PARITY
	eor3	C0.16b, A05.16b, A10.16b, A15.16b
	eor3	C1.16b, A01.16b, A06.16b, A11.16b
	eor3	C2.16b, A02.16b, A07.16b, A12.16b
	eor3	C3.16b, A03.16b, A08.16b, A13.16b
	eor3	C4.16b, A04.16b, A09.16b, A14.16b
	eor3	C0.16b, C0.16b, A20.16b, A00.16b
	eor3	C1.16b, C1.16b, A16.16b, A21.16b
	eor3	C2.16b, C2.16b, A17.16b, A22.16b
	eor3	C3.16b, C3.16b, A18.16b, A23.16b
	eor3	C4.16b, C4.16b, A19.16b, A24.16b
.endm

// d = c_prev ^ ROL(c_next, 1)
.macro THETA_D d, c_prev, c_next
	rax1	\d\().2d, \c_prev\().2d, \c_next\().2d
.endm

// Theta, from the column parities in C0..C3 and c4: D[x] = C[x-1] ^ ROL(C[x+1], 1).
// D1 and D4 go first, to the two registers that hold no parity.
.macro THETA c4
	THETA_D	D1_, C0, C2
	THETA_D	D4_, C3, C0
	THETA_D	D0_, \c4, C1
	THETA_D	D2_, C1, C3
	THETA_D	D3_, C2, \c4
.endm

// Theta, rho and pi on one lane: dst = ROL(src ^ d, rot)
.macro THETA_RHO_PI dst, src, d, rot
.if (\rot) == 0
	eor	\dst\().16b, \src\().16b, \d\().16b
.else
	xar	\dst\().2d, \src\().2d, \d\().2d, #(64-(\rot))
.endif
.endm

// The same on a lane that is zero
.macro THETA_RHO_PI_ZERO dst, d, rot
	xar	\dst\().2d, \d\().2d, ZERO.2d, #(64-(\rot))
.endm

// Chi on a row, into its place a0..a4. Its first two lanes are in b0 and b1,
// the other three are in place.
.macro CHI_ROW a0, a1, a2, a3, a4, b0, b1
	bcax	\a0\().16b, \b0\().16b, \a2\().16b, \b1\().16b
	bcax	\a1\().16b, \b1\().16b, \a3\().16b, \a2\().16b
	bcax	\a2\().16b, \a2\().16b, \a4\().16b, \a3\().16b
	bcax	\a3\().16b, \a3\().16b, \b0\().16b, \a4\().16b
	bcax	\a4\().16b, \a4\().16b, \b1\().16b, \b0\().16b
.endm

// Chi and iota on row 0
.macro CHI_IOTA_ROW0
	CHI_ROW	A00, A01, A02, A03, A04, B00_, B01_
	ldr	RCQ, [tbl], #SZ2
	eor	A00.16b, A00.16b, RC.16b
.endm

// Chi on rows 1 to 4, in this order: row 1 is written over B01 and row 4 over
// B15 and B16
.macro CHI_ROWS
	CHI_ROW	A05, A06, A07, A08, A09, B05_, B06_
	CHI_ROW	A10, A11, A12, A13, A14, B10_, B11_
	CHI_ROW	A15, A16, A17, A18, A19, B15_, B16_
	CHI_ROW	A20, A21, A22, A23, A24, B20_, B21_
.endm

// The first round, from the chunks in lanes 0..7 and the padding in lanes 8
// and 16, every other lane being zero. The lanes are the ones of KECCAK_ROUND,
// in the same order.
.macro FIRST_ROUND
	// Column parities of the padded block: lanes 9..15 and 17..24 are zero
	eor	C0.16b, A00.16b, A05.16b		// C0 = lane 0 ^ lane 5
	eor3	C1.16b, A01.16b, A06.16b, A16.16b	// C1 = lane 1 ^ lane 6 ^ lane 16
	eor	C2.16b, A02.16b, A07.16b		// C2 = lane 2 ^ lane 7
	eor	C3.16b, A03.16b, A08.16b		// C3 = lane 3 ^ lane 8
							// C4 = lane 4
	THETA	A04

	THETA_RHO_PI		B20_, A02, D2_, 62
	THETA_RHO_PI_ZERO	A02, D2_, 43
	THETA_RHO_PI_ZERO	A12, D3_, 25
	THETA_RHO_PI_ZERO	A13, D4_, 8
	THETA_RHO_PI_ZERO	A19, D3_, 56
	THETA_RHO_PI_ZERO	A23, D0_, 41

	THETA_RHO_PI_ZERO	B06_, D4_, 20
	THETA_RHO_PI_ZERO	A09, D2_, 61
	THETA_RHO_PI_ZERO	A22, D4_, 39
	THETA_RHO_PI_ZERO	A14, D0_, 18

	THETA_RHO_PI		B15_, A04, D4_, 27
	THETA_RHO_PI_ZERO	A04, D4_, 14
	THETA_RHO_PI_ZERO	A24, D1_, 2

	THETA_RHO_PI		B05_, A03, D3_, 28
	THETA_RHO_PI_ZERO	A03, D3_, 21
	THETA_RHO_PI_ZERO	A18, D2_, 15
	THETA_RHO_PI_ZERO	A17, D1_, 10

	THETA_RHO_PI		B16_, A05, D0_, 36

	THETA_RHO_PI		B21_, A08, D3_, 55	// the first padding byte
	THETA_RHO_PI		A08, A16, D1_, 45	// the last one

	THETA_RHO_PI		B11_, A07, D2_, 6
	THETA_RHO_PI_ZERO	A07, D0_, 3

	THETA_RHO_PI		B01_, A06, D1_, 44
	THETA_RHO_PI		B10_, A01, D1_, 1
	THETA_RHO_PI		B00_, A00, D0_, 0

	CHI_IOTA_ROW0
	CHI_ROWS
.endm

// A round. Rho and pi follow the cycle of pi, a lane goes where the one before
// was read from, and stop at each lane that is not left in its place: the next
// one would be written over it. They go on from another of these lanes then,
// which only has to find its register free.
.macro KECCAK_ROUND
	PARITY
	THETA	C4

	THETA_RHO_PI	B20_, A02, D2_, 62	// in T0
	THETA_RHO_PI	A02, A12, D2_, 43
	THETA_RHO_PI	A12, A13, D3_, 25
	THETA_RHO_PI	A13, A19, D4_, 8
	THETA_RHO_PI	A19, A23, D3_, 56
	THETA_RHO_PI	A23, A15, D0_, 41

	THETA_RHO_PI	B06_, A09, D4_, 20	// in T1
	THETA_RHO_PI	A09, A22, D2_, 61
	THETA_RHO_PI	A22, A14, D4_, 39
	THETA_RHO_PI	A14, A20, D0_, 18

	THETA_RHO_PI	B15_, A04, D4_, 27	// where lane 20 was
	THETA_RHO_PI	A04, A24, D4_, 14
	THETA_RHO_PI	A24, A21, D1_, 2

	THETA_RHO_PI	B05_, A03, D3_, 28	// where D4 was
	THETA_RHO_PI	A03, A18, D3_, 21
	THETA_RHO_PI	A18, A17, D2_, 15
	THETA_RHO_PI	A17, A11, D1_, 10

	THETA_RHO_PI	B16_, A05, D0_, 36	// where lane 21 was

	THETA_RHO_PI	B21_, A08, D3_, 55	// where D3 was
	THETA_RHO_PI	A08, A16, D1_, 45

	THETA_RHO_PI	B11_, A07, D2_, 6	// where D2 was
	THETA_RHO_PI	A07, A10, D0_, 3

	THETA_RHO_PI	B01_, A06, D1_, 44	// where lane 5 was
	THETA_RHO_PI	B10_, A01, D1_, 1	// where D1 was
	THETA_RHO_PI	B00_, A00, D0_, 0	// where D0 was

	CHI_IOTA_ROW0
	CHI_ROWS
.endm

// The last round: only lanes 0..3 are computed. The row takes the place of
// D0..D4.
.macro LAST_ROUND
	PARITY
	THETA	C4

	THETA_RHO_PI	D0_, A00, D0_, 0
	THETA_RHO_PI	D1_, A06, D1_, 44
	THETA_RHO_PI	D2_, A12, D2_, 43
	THETA_RHO_PI	D3_, A18, D3_, 21
	THETA_RHO_PI	D4_, A24, D4_, 14

	bcax	A00.16b, D0_.16b, D2_.16b, D1_.16b
	bcax	A01.16b, D1_.16b, D3_.16b, D2_.16b
	bcax	A02.16b, D2_.16b, D4_.16b, D3_.16b
	bcax	A03.16b, D3_.16b, D0_.16b, D4_.16b
	ldr	RCQ, [tbl], #SZ2
	eor	A00.16b, A00.16b, RC.16b
.endm

#ifdef __APPLE__
.global _hashtree_keccak256_sha3_x2
#else
.global hashtree_keccak256_sha3_x2
.type   hashtree_keccak256_sha3_x2,%function
#endif
.align 5
#ifdef __APPLE__
_hashtree_keccak256_sha3_x2:
#else
hashtree_keccak256_sha3_x2:
#endif
	cbnz	count, .Lstart_routine
	ret
.Lstart_routine:
	// d8-d15 are callee saved
	sub	sp, sp, #64
	stp	d8, d9, [sp]
	stp	d10, d11, [sp, #16]
	stp	d12, d13, [sp, #32]
	stp	d14, d15, [sp, #48]

#ifdef __APPLE__
	adrp	tbl, .LRC_2@PAGE
	add	tbl, tbl, .LRC_2@PAGEOFF
#else
	adrp	tbl, .LRC_2
	add	tbl, tbl, #:lo12:.LRC_2
#endif
	mov	idx, #32

	cmp	count, #2
	b.lo	.Lkeccak256_2_sha3_last

.Lkeccak256_2_sha3_loop:
	add	input2, input, idx, lsl #1
	add	output2, output, idx

	// Transpose the chunks and load the padding
	TRANSPOSE2_U64_LOAD4 A00, A01, A02, A03, 0
	TRANSPOSE2_U64_LOAD4 A04, A05, A06, A07, 32
	ldp	PADQ_FIRST, PADQ_LAST, [tbl, #_PAD]
	movi	ZERO.2d, #0

	// Round 0
	FIRST_ROUND

	// Rounds 1 to 22
	mov	round, #22
.Lkeccak256_2_sha3_rounds:
	KECCAK_ROUND
	subs	round, round, #1
	b.ne	.Lkeccak256_2_sha3_rounds

	// Round 23
	LAST_ROUND
	sub	tbl, tbl, #(24*SZ2)

	// transpose the digests
	//
	// A00 = {b0 a0}
	// A01 = {b1 a1}
	// A02 = {b2 a2}
	// A03 = {b3 a3}
	zip1	TT0.2d, A00.2d, A01.2d		// TT0 = {a1 a0}
	zip1	TT1.2d, A02.2d, A03.2d		// TT1 = {a3 a2}
	zip2	TT2.2d, A00.2d, A01.2d		// TT2 = {b1 b0}
	zip2	TT3.2d, A02.2d, A03.2d		// TT3 = {b3 b2}

	// write to output

	stp	TQ2, TQ3, [output2]
	stp	TQ0, TQ1, [output]

	// update pointers and loop

	add	input, input, #64*2
	add	output, output, #32*2
	sub	count, count, #2
	cmp	count, #2
	b.hs	.Lkeccak256_2_sha3_loop

.Lkeccak256_2_sha3_last:
	cbz	count, .Lkeccak256_2_sha3_epilog

	// A single chunk is left: the second state hashes it again and writes
	// its digest again.
	mov	idx, #0
	mov	count, #2
	b	.Lkeccak256_2_sha3_loop

.Lkeccak256_2_sha3_epilog:
	ldp	d8, d9, [sp]
	ldp	d10, d11, [sp, #16]
	ldp	d12, d13, [sp, #32]
	ldp	d14, d15, [sp, #48]
	add	sp, sp, #64
	ret

#ifdef __linux__
.size hashtree_keccak256_sha3_x2,.-hashtree_keccak256_sha3_x2
#endif

#ifdef __APPLE__
.const
#else
.section .rodata,"a"
#endif
.align 4
.LRC_2:
	.quad	0x0000000000000001, 0x0000000000000001
	.quad	0x0000000000008082, 0x0000000000008082
	.quad	0x800000000000808a, 0x800000000000808a
	.quad	0x8000000080008000, 0x8000000080008000
	.quad	0x000000000000808b, 0x000000000000808b
	.quad	0x0000000080000001, 0x0000000080000001
	.quad	0x8000000080008081, 0x8000000080008081
	.quad	0x8000000000008009, 0x8000000000008009
	.quad	0x000000000000008a, 0x000000000000008a
	.quad	0x0000000000000088, 0x0000000000000088
	.quad	0x0000000080008009, 0x0000000080008009
	.quad	0x000000008000000a, 0x000000008000000a
	.quad	0x000000008000808b, 0x000000008000808b
	.quad	0x800000000000008b, 0x800000000000008b
	.quad	0x8000000000008089, 0x8000000000008089
	.quad	0x8000000000008003, 0x8000000000008003
	.quad	0x8000000000008002, 0x8000000000008002
	.quad	0x8000000000000080, 0x8000000000000080
	.quad	0x000000000000800a, 0x000000000000800a
	.quad	0x800000008000000a, 0x800000008000000a
	.quad	0x8000000080008081, 0x8000000080008081
	.quad	0x8000000000008080, 0x8000000000008080
	.quad	0x0000000080000001, 0x0000000080000001
	.quad	0x8000000080008008, 0x8000000080008008

// The first and the last byte of the padding: lanes 8 and 16
.LPAD_2:
	.quad	0x0000000000000001, 0x0000000000000001
	.quad	0x8000000000000000, 0x8000000000000000

#ifdef __linux__
.section .note.GNU-stack,"",%progbits
#endif
#endif
