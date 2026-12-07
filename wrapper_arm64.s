// +build arm64

TEXT ·HashtreeHash(SB), 0, $2048-24
		    MOVD output+0(FP), R0
		    MOVD input+8(FP), R1
		    MOVD count+16(FP), R2


#define check_shani R19
		    MOVBU ·hasShani(SB), check_shani
		    ADD  $2048, RSP, RSP
		    CBNZ  check_shani, shani

		    BL hashtree_sha256_neon_x4(SB)
		    JMP  done

shani:
		    BL hashtree_sha256_sha_x1(SB)

done:
		    SUB  $2048, RSP, RSP
		    RET

// The kernel saves d8-d15 in the 64 bytes under its SP, which is moved so that
// they are inside this frame.
TEXT ·HashtreeKeccak256(SB), 0, $128-24
		    MOVD output+0(FP), R0
		    MOVD input+8(FP), R1
		    MOVD count+16(FP), R2

		    ADD  $128, RSP, RSP
		    BL hashtree_keccak256_sha3_x2(SB)
		    SUB  $128, RSP, RSP
		    RET
