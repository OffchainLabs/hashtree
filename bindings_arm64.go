//go:build arm64
// +build arm64

package hashtree

import (
	"github.com/klauspost/cpuid/v2"
)

var hasShani = cpuid.CPU.Supports(cpuid.SHA2)
var supportedCPU = true

// padsTail reports whether short tails are padded to a wider call; only the
// amd64 AVX2 and AVX-512 dispatch gains from it.
func padsTail() bool { return false }
