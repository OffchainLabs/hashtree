// +build linux,riscv64

TEXT ·HashtreeHash(SB), 0, $0-24
	MOV	output+0(FP), A0
	MOV	input+8(FP), A1
	MOV	count+16(FP), A2

	CALL	hashtree_hash(SB)
	RET

// Stub implementation - should never be called since supportedKeccak256CPU =
// false here. The generic Go implementation is used instead.
TEXT ·HashtreeKeccak256(SB), 0, $0-24
	UNDEF  // Crash if ever called
	RET
