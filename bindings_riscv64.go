//go:build linux && riscv64
// +build linux,riscv64

package hashtree

var supportedCPU = true

// supportedKeccak256CPU is false because there is no native assembly
// implementation of Keccak-256. The generic Go implementation will be used.
var supportedKeccak256CPU = false
