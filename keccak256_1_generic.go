/*
MIT License

# Copyright (c) 2021-2026 Prysmatic Labs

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
package hashtree

import (
	"encoding/binary"
	"math/bits"
)

// Keccak-256 as used in Ethereum: the 256-bit sponge of FIPS 202 over
// Keccak-f[1600] with rate 136 bytes and Keccak's original padding, whose
// first byte is 0x01 where SHA3-256 has 0x06.
//
// A chunk is 64 bytes and the rate is 136, so the message and its padding fit
// in a single block and every digest costs exactly one permutation. With the
// state as 25 little endian 64 bit lanes, lane x + 5y holding A[x, y], the
// block is
//
//	lanes 0..7      the chunk
//	lane  8         0x0000000000000001      the first padding byte
//	lanes 9..15     0
//	lane  16        0x8000000000000000      the last padding byte
//	lanes 17..24    0                       the capacity
//
// and the digest is lanes 0..3 after the permutation. Seventeen of the twenty
// five lanes that enter the first round are thus constants, and only the first
// row of the last round is ever read: the first and last rounds below are
// specialized accordingly.

var _keccakRC = [24]uint64{
	0x0000000000000001, 0x0000000000008082, 0x800000000000808a, 0x8000000080008000,
	0x000000000000808b, 0x0000000080000001, 0x8000000080008081, 0x8000000000008009,
	0x000000000000008a, 0x0000000000000088, 0x0000000080008009, 0x000000008000000a,
	0x000000008000808b, 0x800000000000008b, 0x8000000000008089, 0x8000000000008003,
	0x8000000000008002, 0x8000000000000080, 0x000000000000800a, 0x800000008000000a,
	0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008,
}

const (
	keccakPadFirst = uint64(0x0000000000000001)
	keccakPadLast  = uint64(0x8000000000000000)
)

// keccak256Round is a round of Keccak-f[1600] from the state a into the state
// e, one row of the latter at a time: the five lanes that pi sends to it, with
// theta folded in and rotated by their rho, then chi.
func keccak256Round(e, a *[25]uint64, rc uint64) {
	c0 := a[0] ^ a[5] ^ a[10] ^ a[15] ^ a[20]
	c1 := a[1] ^ a[6] ^ a[11] ^ a[16] ^ a[21]
	c2 := a[2] ^ a[7] ^ a[12] ^ a[17] ^ a[22]
	c3 := a[3] ^ a[8] ^ a[13] ^ a[18] ^ a[23]
	c4 := a[4] ^ a[9] ^ a[14] ^ a[19] ^ a[24]
	d0 := c4 ^ bits.RotateLeft64(c1, 1)
	d1 := c0 ^ bits.RotateLeft64(c2, 1)
	d2 := c1 ^ bits.RotateLeft64(c3, 1)
	d3 := c2 ^ bits.RotateLeft64(c4, 1)
	d4 := c3 ^ bits.RotateLeft64(c0, 1)

	b0 := a[0] ^ d0
	b1 := bits.RotateLeft64(a[6]^d1, 44)
	b2 := bits.RotateLeft64(a[12]^d2, 43)
	b3 := bits.RotateLeft64(a[18]^d3, 21)
	b4 := bits.RotateLeft64(a[24]^d4, 14)
	e[0] = b0 ^ (b2 &^ b1) ^ rc
	e[1] = b1 ^ (b3 &^ b2)
	e[2] = b2 ^ (b4 &^ b3)
	e[3] = b3 ^ (b0 &^ b4)
	e[4] = b4 ^ (b1 &^ b0)

	b0 = bits.RotateLeft64(a[3]^d3, 28)
	b1 = bits.RotateLeft64(a[9]^d4, 20)
	b2 = bits.RotateLeft64(a[10]^d0, 3)
	b3 = bits.RotateLeft64(a[16]^d1, 45)
	b4 = bits.RotateLeft64(a[22]^d2, 61)
	e[5] = b0 ^ (b2 &^ b1)
	e[6] = b1 ^ (b3 &^ b2)
	e[7] = b2 ^ (b4 &^ b3)
	e[8] = b3 ^ (b0 &^ b4)
	e[9] = b4 ^ (b1 &^ b0)

	b0 = bits.RotateLeft64(a[1]^d1, 1)
	b1 = bits.RotateLeft64(a[7]^d2, 6)
	b2 = bits.RotateLeft64(a[13]^d3, 25)
	b3 = bits.RotateLeft64(a[19]^d4, 8)
	b4 = bits.RotateLeft64(a[20]^d0, 18)
	e[10] = b0 ^ (b2 &^ b1)
	e[11] = b1 ^ (b3 &^ b2)
	e[12] = b2 ^ (b4 &^ b3)
	e[13] = b3 ^ (b0 &^ b4)
	e[14] = b4 ^ (b1 &^ b0)

	b0 = bits.RotateLeft64(a[4]^d4, 27)
	b1 = bits.RotateLeft64(a[5]^d0, 36)
	b2 = bits.RotateLeft64(a[11]^d1, 10)
	b3 = bits.RotateLeft64(a[17]^d2, 15)
	b4 = bits.RotateLeft64(a[23]^d3, 56)
	e[15] = b0 ^ (b2 &^ b1)
	e[16] = b1 ^ (b3 &^ b2)
	e[17] = b2 ^ (b4 &^ b3)
	e[18] = b3 ^ (b0 &^ b4)
	e[19] = b4 ^ (b1 &^ b0)

	b0 = bits.RotateLeft64(a[2]^d2, 62)
	b1 = bits.RotateLeft64(a[8]^d3, 55)
	b2 = bits.RotateLeft64(a[14]^d4, 39)
	b3 = bits.RotateLeft64(a[15]^d0, 41)
	b4 = bits.RotateLeft64(a[21]^d1, 2)
	e[20] = b0 ^ (b2 &^ b1)
	e[21] = b1 ^ (b3 &^ b2)
	e[22] = b2 ^ (b4 &^ b3)
	e[23] = b3 ^ (b0 &^ b4)
	e[24] = b4 ^ (b1 &^ b0)
}

func keccak256_1_generic(digests [][32]byte, p [][32]byte) {
	var a, e [25]uint64
	for k := 0; k < len(p)/2; k++ {
		m0 := binary.LittleEndian.Uint64(p[2*k][0:])
		m1 := binary.LittleEndian.Uint64(p[2*k][8:])
		m2 := binary.LittleEndian.Uint64(p[2*k][16:])
		m3 := binary.LittleEndian.Uint64(p[2*k][24:])
		m4 := binary.LittleEndian.Uint64(p[2*k+1][0:])
		m5 := binary.LittleEndian.Uint64(p[2*k+1][8:])
		m6 := binary.LittleEndian.Uint64(p[2*k+1][16:])
		m7 := binary.LittleEndian.Uint64(p[2*k+1][24:])

		// Round 0: lanes 8 and 16 are the padding and lanes 9..15 and
		// 17..24 are zero
		c0 := m0 ^ m5
		c1 := m1 ^ m6 ^ keccakPadLast
		c2 := m2 ^ m7
		c3 := m3 ^ keccakPadFirst
		c4 := m4
		d0 := c4 ^ bits.RotateLeft64(c1, 1)
		d1 := c0 ^ bits.RotateLeft64(c2, 1)
		d2 := c1 ^ bits.RotateLeft64(c3, 1)
		d3 := c2 ^ bits.RotateLeft64(c4, 1)
		d4 := c3 ^ bits.RotateLeft64(c0, 1)

		b0 := m0 ^ d0
		b1 := bits.RotateLeft64(m6^d1, 44)
		b2 := bits.RotateLeft64(d2, 43)
		b3 := bits.RotateLeft64(d3, 21)
		b4 := bits.RotateLeft64(d4, 14)
		a[0] = b0 ^ (b2 &^ b1) ^ _keccakRC[0]
		a[1] = b1 ^ (b3 &^ b2)
		a[2] = b2 ^ (b4 &^ b3)
		a[3] = b3 ^ (b0 &^ b4)
		a[4] = b4 ^ (b1 &^ b0)

		b0 = bits.RotateLeft64(m3^d3, 28)
		b1 = bits.RotateLeft64(d4, 20)
		b2 = bits.RotateLeft64(d0, 3)
		b3 = bits.RotateLeft64(keccakPadLast^d1, 45)
		b4 = bits.RotateLeft64(d2, 61)
		a[5] = b0 ^ (b2 &^ b1)
		a[6] = b1 ^ (b3 &^ b2)
		a[7] = b2 ^ (b4 &^ b3)
		a[8] = b3 ^ (b0 &^ b4)
		a[9] = b4 ^ (b1 &^ b0)

		b0 = bits.RotateLeft64(m1^d1, 1)
		b1 = bits.RotateLeft64(m7^d2, 6)
		b2 = bits.RotateLeft64(d3, 25)
		b3 = bits.RotateLeft64(d4, 8)
		b4 = bits.RotateLeft64(d0, 18)
		a[10] = b0 ^ (b2 &^ b1)
		a[11] = b1 ^ (b3 &^ b2)
		a[12] = b2 ^ (b4 &^ b3)
		a[13] = b3 ^ (b0 &^ b4)
		a[14] = b4 ^ (b1 &^ b0)

		b0 = bits.RotateLeft64(m4^d4, 27)
		b1 = bits.RotateLeft64(m5^d0, 36)
		b2 = bits.RotateLeft64(d1, 10)
		b3 = bits.RotateLeft64(d2, 15)
		b4 = bits.RotateLeft64(d3, 56)
		a[15] = b0 ^ (b2 &^ b1)
		a[16] = b1 ^ (b3 &^ b2)
		a[17] = b2 ^ (b4 &^ b3)
		a[18] = b3 ^ (b0 &^ b4)
		a[19] = b4 ^ (b1 &^ b0)

		b0 = bits.RotateLeft64(m2^d2, 62)
		b1 = bits.RotateLeft64(keccakPadFirst^d3, 55)
		b2 = bits.RotateLeft64(d4, 39)
		b3 = bits.RotateLeft64(d0, 41)
		b4 = bits.RotateLeft64(d1, 2)
		a[20] = b0 ^ (b2 &^ b1)
		a[21] = b1 ^ (b3 &^ b2)
		a[22] = b2 ^ (b4 &^ b3)
		a[23] = b3 ^ (b0 &^ b4)
		a[24] = b4 ^ (b1 &^ b0)

		// Rounds 1..22, two at a time: a -> e -> a
		for i := 1; i < 23; i += 2 {
			keccak256Round(&e, &a, _keccakRC[i])
			keccak256Round(&a, &e, _keccakRC[i+1])
		}

		// Round 23: the digest is the first four lanes of the first row
		c0 = a[0] ^ a[5] ^ a[10] ^ a[15] ^ a[20]
		c1 = a[1] ^ a[6] ^ a[11] ^ a[16] ^ a[21]
		c2 = a[2] ^ a[7] ^ a[12] ^ a[17] ^ a[22]
		c3 = a[3] ^ a[8] ^ a[13] ^ a[18] ^ a[23]
		c4 = a[4] ^ a[9] ^ a[14] ^ a[19] ^ a[24]
		d0 = c4 ^ bits.RotateLeft64(c1, 1)
		d1 = c0 ^ bits.RotateLeft64(c2, 1)
		d2 = c1 ^ bits.RotateLeft64(c3, 1)
		d3 = c2 ^ bits.RotateLeft64(c4, 1)
		d4 = c3 ^ bits.RotateLeft64(c0, 1)

		b0 = a[0] ^ d0
		b1 = bits.RotateLeft64(a[6]^d1, 44)
		b2 = bits.RotateLeft64(a[12]^d2, 43)
		b3 = bits.RotateLeft64(a[18]^d3, 21)
		b4 = bits.RotateLeft64(a[24]^d4, 14)

		binary.LittleEndian.PutUint64(digests[k][0:], b0^(b2&^b1)^_keccakRC[23])
		binary.LittleEndian.PutUint64(digests[k][8:], b1^(b3&^b2))
		binary.LittleEndian.PutUint64(digests[k][16:], b2^(b4&^b3))
		binary.LittleEndian.PutUint64(digests[k][24:], b3^(b0&^b4))
	}
}
