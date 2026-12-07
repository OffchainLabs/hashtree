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

//go:noescape
func HashtreeKeccak256(output *byte, input *byte, count uint64)

const (
	chunksPerAsmIter = 32 // widest dispatch path (AVX-512), so no path is left a scalar tail
	maxAsmIters      = 64
	maxAsmChunks     = chunksPerAsmIter * maxAsmIters

	// A Keccak-256 digest takes longer than a SHA256 one, so fewer of them
	// go in one call.
	keccak256ChunksPerAsmIter = 8 // four digests, the width of the AVX2 path, so no call but the last is left a tail
	keccak256MaxAsmIters      = 128
	keccak256MaxAsmChunks     = keccak256ChunksPerAsmIter * keccak256MaxAsmIters
)

// hashChunked bounds one HashtreeHash call: the assembly is not asynchronously
// preemptible, so a whole layer in one call blocks every GC for its duration.
func hashChunked(digests [][32]byte, chunks [][32]byte) {
	for len(chunks) > maxAsmChunks {
		HashtreeHash(&digests[0][0], &chunks[0][0], maxAsmChunks/2)
		chunks = chunks[maxAsmChunks:]
		digests = digests[maxAsmChunks/2:]
	}
	if len(chunks) > 1 {
		HashtreeHash(&digests[0][0], &chunks[0][0], uint64(len(chunks)/2))
	}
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

// keccak256Chunked bounds one HashtreeKeccak256 call, for the same reason as
// hashChunked.
func keccak256Chunked(digests [][32]byte, chunks [][32]byte) {
	for len(chunks) > keccak256MaxAsmChunks {
		HashtreeKeccak256(&digests[0][0], &chunks[0][0], keccak256MaxAsmChunks/2)
		chunks = chunks[keccak256MaxAsmChunks:]
		digests = digests[keccak256MaxAsmChunks/2:]
	}
	if len(chunks) > 1 {
		HashtreeKeccak256(&digests[0][0], &chunks[0][0], uint64(len(chunks)/2))
	}
}

// HashKeccak256 is Hash with Keccak-256, the one used in Ethereum, in place of
// SHA256: it hashes the chunks two at the time and outputs the digests on the
// first argument. It does check for lengths on the inputs.
func HashKeccak256(digests [][32]byte, chunks [][32]byte) error {
	if len(chunks) == 0 {
		return nil
	}

	if len(chunks)%2 == 1 {
		return ErrOddChunks
	}
	if len(digests) < len(chunks)/2 {
		return fmt.Errorf("%w: need at least %v, got %v", ErrNotEnoughDigests, len(chunks)/2, len(digests))
	}
	if supportedKeccak256CPU {
		keccak256Chunked(digests, chunks)
	} else {
		keccak256_1_generic(digests, chunks)
	}
	return nil
}

// HashKeccak256ByteSlice is the same as HashKeccak256 but it takes byte slices
// instead of slices of arrays.
func HashKeccak256ByteSlice(digests []byte, chunks []byte) error {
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
	return HashKeccak256(chunkedDigest, chunkedChunks)
}
