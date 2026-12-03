//go:build linux && riscv64
// +build linux,riscv64

package hashtree

var supportedCPU = true

// padsTail reports whether short tails are padded to a wider call; only the
// amd64 AVX2 and AVX-512 dispatch gains from it.
func padsTail() bool { return false }
