//go:build arm64
// +build arm64

package hashtree

import (
	"github.com/klauspost/cpuid/v2"
)

var hasShani = cpuid.CPU.Supports(cpuid.SHA2)
var supportedCPU = true

// supportedKeccak256CPU is false because there is no native assembly
// implementation of Keccak-256. The generic Go implementation will be used.
var supportedKeccak256CPU = false
