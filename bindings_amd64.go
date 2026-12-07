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

// Both implementations of Keccak-256 need BMI1 and BMI2: the AVX2 one hands a
// last lone chunk over to the one on the general purpose registers.
var supportedKeccak256CPU = cpuid.CPU.Supports(cpuid.BMI1, cpuid.BMI2)
var hasKeccak256AVX2 = supportedKeccak256CPU && cpuid.CPU.Supports(cpuid.AVX2)
