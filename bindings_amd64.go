//go:build amd64 && !darwin
// +build amd64,!darwin

package hashtree

import (
	"github.com/klauspost/cpuid/v2"
)

var hasAVX512 = cpuid.CPU.Supports(cpuid.AVX512F, cpuid.AVX512VL)
var hasAVX2 = cpuid.CPU.Supports(cpuid.AVX2, cpuid.BMI2)
var hasShani = cpuid.CPU.Supports(cpuid.SHA, cpuid.AVX)
var supportedCPU = hasAVX2 || hasShani || hasAVX512

// padsTail reports whether the dispatch hashes the pairs left after its groups
// of 8 in fours and then one at a time, so that a tail of 2-3 pairs is cheaper
// hashed as 4 and one of 5-7 as 8.
func padsTail() bool { return !hasShani && (hasAVX512 || hasAVX2) }
