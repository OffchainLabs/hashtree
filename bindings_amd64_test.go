//go:build amd64 && !darwin
// +build amd64,!darwin

package hashtree

import (
	"crypto/sha256"
	"runtime"
	"testing"
)

// dispatchPaths are the kernels HashtreeHash picks from, with the flags that
// select each one and whether the package detected it on the host.
var dispatchPaths = []struct {
	name                string
	shani, avx512, avx2 bool
	supported           bool
	wantPadded          bool
}{
	{"shani", true, false, false, hasShani, false},
	{"avx512", false, true, false, hasAVX512, true},
	{"avx2", false, false, true, hasAVX2, true},
}

// forcePath selects one kernel for the rest of the test.
func forcePath(t *testing.T, shani, avx512, avx2 bool) {
	saved := [3]bool{hasShani, hasAVX512, hasAVX2}
	hasShani, hasAVX512, hasAVX2 = shani, avx512, avx2
	t.Cleanup(func() { hasShani, hasAVX512, hasAVX2 = saved[0], saved[1], saved[2] })
}

func TestPadsTail(t *testing.T) {
	for _, p := range dispatchPaths {
		forcePath(t, p.shani, p.avx512, p.avx2)
		if got := padsTail(); got != p.wantPadded {
			t.Errorf("%s: padsTail() = %v, want %v", p.name, got, p.wantPadded)
		}
	}
	// SHA-NI is picked first whatever else the CPU has.
	forcePath(t, true, true, true)
	if padsTail() {
		t.Error("padsTail() = true with SHA-NI")
	}
	forcePath(t, false, false, false)
	if padsTail() {
		t.Error("padsTail() = true without a batching kernel")
	}
}

// skipForcedOnWindows skips forcing a kernel other than SHA-NI on windows,
// whose wrapper runs the kernels on a stack it has not reserved.
func skipForcedOnWindows(t *testing.T, shani bool) {
	if runtime.GOOS == "windows" && !shani {
		t.Skip("the windows wrapper frame is smaller than the kernels' stack use")
	}
}

// TestHashTails hashes every tail size, also behind the per-call chunk bound,
// on every kernel the host can run: into a separate buffer, in place, and with
// the digests one chunk before the chunks.
func TestHashTails(t *testing.T) {
	for _, p := range dispatchPaths {
		t.Run(p.name, func(t *testing.T) {
			if !p.supported {
				t.Skipf("the host has no %s kernel", p.name)
			}
			skipForcedOnWindows(t, p.shani)
			forcePath(t, p.shani, p.avx512, p.avx2)
			for _, base := range []int{0, maxAsmChunks / 2} {
				for n := base; n <= base+17; n++ {
					chunks := make([][32]byte, 2*n)
					for i := range chunks {
						chunks[i][0], chunks[i][1], chunks[i][31] = byte(i), byte(i>>8), byte(n)
					}
					want := make([][32]byte, n)
					for i := 0; i < n; i++ {
						want[i] = sha256.Sum256(append(chunks[2*i][:], chunks[2*i+1][:]...))
					}
					got := make([][32]byte, n)
					if err := Hash(got, chunks); err != nil {
						t.Fatal(err)
					}
					inPlace := append([][32]byte(nil), chunks...)
					if err := Hash(inPlace[:n], inPlace); err != nil {
						t.Fatal(err)
					}
					shifted := append([][32]byte{{}}, chunks...)
					if err := Hash(shifted[:n], shifted[1:]); err != nil {
						t.Fatal(err)
					}
					for i := 0; i < n; i++ {
						if got[i] != want[i] || inPlace[i] != want[i] || shifted[i] != want[i] {
							t.Fatalf("%d pairs, pair %d: got %x, in place %x, shifted %x, want %x", n, i, got[i], inPlace[i], shifted[i], want[i])
						}
					}
				}
			}
		})
	}
}

func TestHashTailsAllocFree(t *testing.T) {
	for _, p := range dispatchPaths {
		t.Run(p.name, func(t *testing.T) {
			if !p.supported {
				t.Skipf("the host has no %s kernel", p.name)
			}
			skipForcedOnWindows(t, p.shani)
			forcePath(t, p.shani, p.avx512, p.avx2)
			for n := 1; n <= 17; n++ {
				chunks := make([][32]byte, 2*n)
				digests := make([][32]byte, n)
				if a := testing.AllocsPerRun(20, func() { _ = Hash(digests, chunks) }); a != 0 {
					t.Errorf("%d pairs: %v allocations per call, want 0", n, a)
				}
			}
		})
	}
}
