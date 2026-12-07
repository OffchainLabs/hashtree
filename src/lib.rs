//! Hasthree rust bindings
//!
//! hashtree is a SHA256 library highly optimized for Merkle tree computations. It is based on
//! Intel's implementation (intel-ipsec-mb) with a few modifications like hardcoding the scheduled
//! words. This library exposes a single function that takes an input slice of bytes to be
//! considered as chunks of 64 bytes each, and another slice where the digests of each chunk will
//! be written consecutively
//!
//! The same is exposed for Keccak-256, the hash used in Ethereum, where a chunk and its padding
//! fit in a single block: see `hash_keccak256`
//!

/*
MIT License

Copyright (c) 2021-2024 Prysmatic Labs

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
*/

extern crate libc;
use libc::c_int;
use std::ptr;

type HashFunction = extern "C" fn(*mut u8, *const u8, u64);

extern "C" {
    fn hashtree_init(override_: *const HashFunction) -> c_int;
    fn hashtree_hash(output: *mut u8, input: *const u8, count: u64);
    fn hashtree_keccak256_init(override_: *const HashFunction);
    fn hashtree_keccak256_hash(output: *mut u8, input: *const u8, count: u64);
}

/// init is used to initialize the hashtree library. It automatically chooses the best
/// implementation.
pub fn init() -> i32 {
    unsafe { hashtree_init(ptr::null()) }
}

/// hash takes a mutable slice where the digests will be stored (overwritten), a slice with the
/// chunks to merkleize and the number of chunks to merkleize
pub fn hash(out: &mut [u8], chunks: &[u8], count: usize) {
    unsafe { hashtree_hash(out.as_mut_ptr(), chunks.as_ptr(), count as u64) }
}

/// init_keccak256 is used to initialize the Keccak-256 side of the hashtree library. It
/// automatically chooses the best implementation.
pub fn init_keccak256() {
    unsafe { hashtree_keccak256_init(ptr::null()) }
}

/// hash_keccak256 is the same as hash with Keccak-256, the one used in Ethereum, in place of
/// SHA256: it takes a mutable slice where the digests will be stored (overwritten), a slice with
/// the chunks to hash and the number of chunks to hash
pub fn hash_keccak256(out: &mut [u8], chunks: &[u8], count: usize) {
    unsafe { hashtree_keccak256_hash(out.as_mut_ptr(), chunks.as_ptr(), count as u64) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_init() {
        init(); // test passes if this doesn't panic
    }

    #[test]
    fn test_hash() {
        let chunks: [u8; 64] = [0xAB; 64];
        let mut out = [0u8; 32];

        hash(&mut out, &chunks, 1);

        let expected_hash: [u8; 32] = [
            0xec, 0x65, 0xc8, 0x79, 0x8e, 0xcf, 0x95, 0x90, 0x24, 0x13, 0xc4, 0x0f, 0x7b, 0x9e,
            0x6d, 0x4b, 0x00, 0x68, 0x88, 0x5f, 0x5f, 0x32, 0x4a, 0xba, 0x1f, 0x9b, 0xa1, 0xc8,
            0xe1, 0x4a, 0xea, 0x61,
        ];

        assert_eq!(
            out, expected_hash,
            "The generated hash did not match the expected hash."
        );
    }

    #[test]
    fn test_init_keccak256() {
        init_keccak256(); // test passes if this doesn't panic
    }

    #[test]
    fn test_hash_keccak256() {
        let chunks: [u8; 64] = [0xAB; 64];
        let mut out = [0u8; 32];

        hash_keccak256(&mut out, &chunks, 1);

        let expected_hash: [u8; 32] = [
            0x13, 0x26, 0xa3, 0xab, 0xf3, 0xdc, 0xdd, 0xf6, 0x71, 0x52, 0x25, 0x49, 0xda, 0xab,
            0xcd, 0x80, 0x61, 0x31, 0xee, 0x54, 0x6c, 0x4a, 0x03, 0x53, 0x0f, 0xa3, 0x07, 0x5b,
            0x3e, 0xf5, 0xa3, 0x99,
        ];

        assert_eq!(
            out, expected_hash,
            "The generated hash did not match the expected hash."
        );
    }

    #[test]
    fn test_hash_keccak256_many() {
        // The digest of 64 zero bytes: the parent of two zero leaves in a tree of Ethereum's
        let expected_hash: [u8; 32] = [
            0xad, 0x32, 0x28, 0xb6, 0x76, 0xf7, 0xd3, 0xcd, 0x42, 0x84, 0xa5, 0x44, 0x3f, 0x17,
            0xf1, 0x96, 0x2b, 0x36, 0xe4, 0x91, 0xb3, 0x0a, 0x40, 0xb2, 0x40, 0x58, 0x49, 0xe5,
            0x97, 0xba, 0x5f, 0xb5,
        ];

        // Every count that the implementations which hash several chunks at a time split
        // differently
        for count in 1..=17 {
            let chunks = vec![0u8; 64 * count];
            let mut out = vec![0xa5u8; 32 * count + 32];

            hash_keccak256(&mut out, &chunks, count);

            for digest in out[..32 * count].chunks(32) {
                assert_eq!(
                    digest, expected_hash,
                    "The generated hash did not match the expected hash."
                );
            }
            assert_eq!(
                out[32 * count..],
                [0xa5u8; 32],
                "Wrote past the end of the digests."
            );
        }
    }
}
