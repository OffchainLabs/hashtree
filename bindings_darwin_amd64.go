//go:build darwin && amd64

package hashtree

// supportedCPU is false on darwin/amd64 because there is no native
// assembly implementation. The generic Go implementation will be used.
var supportedCPU = false

// padsTail reports whether short tails are padded to a wider call; only the
// amd64 AVX2 and AVX-512 dispatch gains from it.
func padsTail() bool { return false }
