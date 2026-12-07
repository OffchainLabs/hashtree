# hashtree nim bindings
# Copyright (c) 2024 Status Research & Development GmbH
# Licensed and distributed under
#   * MIT license (license terms in the root directory or at https://opensource.org/licenses/MIT).
# This file may not be copied, modified, or distributed except according to those terms.

import ../hashtree_abi

func test() {.raises: [].} =
  var data: array[64, byte]
  hashtree_hash(addr data[0], addr data[0], 1)

  doAssert data[0] == 245

  var chunks: array[5 * 64, byte]
  var digests: array[5 * 32, byte]
  hashtree_keccak256_hash(addr digests[0], addr chunks[0], 5)

  # 0xad3228b6..5fb5 is the Keccak-256 of 64 zero bytes
  for i in 0 ..< 5:
    doAssert digests[32 * i] == 0xad
    doAssert digests[32 * i + 1] == 0x32
    doAssert digests[32 * i + 30] == 0x5f
    doAssert digests[32 * i + 31] == 0xb5

when isMainModule:
  test()
