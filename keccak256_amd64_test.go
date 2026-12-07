//go:build amd64 && !darwin

package hashtree

import (
	"reflect"
	"testing"
)

// The assembly on the general purpose registers, which a CPU with AVX2 only
// runs for a last lone chunk.
func TestHashKeccak256BMI(t *testing.T) {
	if !supportedKeccak256CPU {
		t.Skip("CPU does not support BMI1 and BMI2")
	}
	defer func(saved bool) { hasKeccak256AVX2 = saved }(hasKeccak256AVX2)
	hasKeccak256AVX2 = false

	for count := 1; count <= 32; count++ {
		digests := make([][32]byte, count)
		if err := HashKeccak256(digests, _test_32_block[:2*count]); err != nil {
			t.Fatal(err)
		}
		if !reflect.DeepEqual(digests, _test_keccak256_32_digests[:count]) {
			t.Fatalf("Digests are different\n Expected: %x\n Produced: %x\n",
				_test_keccak256_32_digests[:count], digests)
		}
	}
}

func BenchmarkHashKeccak256BMI_1(b *testing.B) {
	if !supportedKeccak256CPU {
		b.Skip("CPU does not support BMI1 and BMI2")
	}
	defer func(saved bool) { hasKeccak256AVX2 = saved }(hasKeccak256AVX2)
	hasKeccak256AVX2 = false

	chunks := make([][32]byte, 2)
	digests := make([][32]byte, 1)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		HashKeccak256(digests, chunks)
	}
}
