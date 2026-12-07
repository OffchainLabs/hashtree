//go:build arm64
// +build arm64

package hashtree

import (
	"runtime"

	"github.com/klauspost/cpuid/v2"
)

var hasShani = cpuid.CPU.Supports(cpuid.SHA2)
var supportedCPU = true

// The assembly implementation of Keccak-256 needs the SHA3 instructions. cpuid
// does not look for them on darwin, where every CPU has them: they came with
// the M1.
var supportedKeccak256CPU = runtime.GOOS == "darwin" || cpuid.CPU.Supports(cpuid.SHA3)
