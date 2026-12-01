package hashtree

import (
	"errors"
	"fmt"
	"unsafe"
)

var (
	// ErrOddChunks is returned when the number of chunks is odd.
	ErrOddChunks = errors.New("odd number of chunks")
	// ErrNotEnoughDigests is returned when the number of digests is not enough.
	ErrNotEnoughDigests = errors.New("not enough digest length")
	// ErrChunksNotMultipleOf64 is returned when the chunks are not multiple of 64 bytes.
	ErrChunksNotMultipleOf64 = errors.New("chunks not multiple of 64 bytes")
	// ErrDigestsNotMultipleOf32 is returned when the digests are not multiple of 32 bytes.
	ErrDigestsNotMultipleOf32 = errors.New("digests not multiple of 32 bytes")
)

//go:noescape
func HashtreeHash(output *byte, input *byte, count uint64)

const (
	chunksPerAsmIter = 32 // widest dispatch path (AVX-512), so no path is left a scalar tail
	maxAsmIters      = 64
	maxAsmChunks     = chunksPerAsmIter * maxAsmIters
)

// hashChunked bounds one HashtreeHash call: the assembly is not asynchronously
// preemptible, so a whole layer in one call blocks every GC for its duration.
func hashChunked(digests [][32]byte, chunks [][32]byte) {
	for len(chunks) > maxAsmChunks {
		HashtreeHash(&digests[0][0], &chunks[0][0], maxAsmChunks/2)
		chunks = chunks[maxAsmChunks:]
		digests = digests[maxAsmChunks/2:]
	}
	n := len(chunks) / 2
	if r := n % 8; (r == 2 || r == 3 || r > 4) && padsTail() {
		hashPaddedTail(digests, chunks, n, r)
		return
	}
	if n > 0 {
		HashtreeHash(&digests[0][0], &chunks[0][0], uint64(n))
	}
}

// hashPaddedTail hashes the first n-r pairs as they are and the last r from a
// copy padded with zero pairs to 4 or 8, so the tail takes one wide call.
func hashPaddedTail(digests, chunks [][32]byte, n, r int) {
	var in [16][32]byte
	var out [8][32]byte
	w := 8
	if r < 4 {
		w = 4
	}
	m := n - r
	copy(in[:], chunks[2*m:2*n])
	if m > 0 {
		HashtreeHash(&digests[0][0], &chunks[0][0], uint64(m))
	}
	HashtreeHash(&out[0][0], &in[0][0], uint64(w))
	copy(digests[m:n], out[:r])
}

// Hash hashes the chunks two at the time and outputs the digests on the first
// argument. It does check for lengths on the inputs.
func Hash(digests [][32]byte, chunks [][32]byte) error {
	if len(chunks) == 0 {
		return nil
	}

	if len(chunks)%2 == 1 {
		return ErrOddChunks
	}
	if len(digests) < len(chunks)/2 {
		return fmt.Errorf("%w: need at least %v, got %v", ErrNotEnoughDigests, len(chunks)/2, len(digests))
	}
	if supportedCPU {
		hashChunked(digests, chunks)
	} else {
		sha256_1_generic(digests, chunks)
	}
	return nil
}

// HashByteSlice is the same as hash but it takes byte slices instead of slices of arrays.
func HashByteSlice(digests []byte, chunks []byte) error {
	if len(chunks) == 0 {
		return nil
	}

	if len(chunks)%64 != 0 {
		return ErrChunksNotMultipleOf64
	}

	if len(digests)%32 != 0 {
		return ErrDigestsNotMultipleOf32
	}

	if len(digests) < len(chunks)/2 {
		return fmt.Errorf("%w: need at least %v, got %v", ErrNotEnoughDigests, len(chunks)/2, len(digests))
	}
	// We use an unsafe pointer to cast []byte to [][32]byte. The length and
	// capacity of the slice need to be divided accordingly by 32.
	sizeChunks := (len(chunks) >> 5)
	chunkedChunks := unsafe.Slice((*[32]byte)(unsafe.Pointer(&chunks[0])), sizeChunks)

	sizeDigests := (len(digests) >> 5)
	chunkedDigest := unsafe.Slice((*[32]byte)(unsafe.Pointer(&digests[0])), sizeDigests)
	if supportedCPU {
		Hash(chunkedDigest, chunkedChunks)
	} else {
		sha256_1_generic(chunkedDigest, chunkedChunks)
	}
	return nil
}
