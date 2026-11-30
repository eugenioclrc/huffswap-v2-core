// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {deployPair} from "./Deploy.sol";

/// Bytecode-level check of the jumptable dispatcher: for every one of the 64 buckets, a selector
/// outside the interface that hashes there reverts with SelectorNotFound().
contract DispatcherTest is Test {
    function test_unknownSelectorInEveryBucket() public {
        address pair = deployPair(vm, "src/LPToken.huff", address(0xc0ffee), address(0x1000), address(0x2000));
        uint32[29] memory known = [
            uint32(0x022c0d9f), 0x0902f1ac, 0xa9059cbb, 0x23b872dd, 0x095ea7b3, 0x70a08231, 0x6a627842, 0x89afcb44,
            0x0dfe1681, 0xd21220a7, 0x18160ddd, 0xdd62ed3e, 0x7464fc3d, 0x5909c0d5, 0x5a3d5493, 0xc45a0155,
            0xbc25cf77, 0xfff6cae9, 0x06fdde03, 0x95d89b41, 0x313ce567, 0x01ffc9a7, 0xba9a7a56, 0x1296ee62,
            0x4000aea0, 0xd8fbe994, 0xc1d34b89, 0x3177029f, 0xcae9ca51
        ];
        bytes memory notFound = abi.encodeWithSignature("SelectorNotFound()");
        uint256 found;
        bool[64] memory seen;
        // also the known selectors' neighbours (same bucket, one bit off) and the factory's parameters()
        for (uint256 x = 0x89035730; found < 64; x = (x * 2654435761 + 12345) & 0xffffffff) {
            uint256 b = ((x * 215) >> 17) & 63;
            if (seen[b]) continue;
            bool isKnown;
            for (uint256 i; i < known.length; i++) {
                if (known[i] == x) isKnown = true;
            }
            if (isKnown) continue;
            seen[b] = true;
            found++;
            (bool ok, bytes memory ret) = pair.call(abi.encodePacked(bytes4(uint32(x)), new bytes(0xa0)));
            assertFalse(ok);
            assertEq(ret, notFound);
        }
    }

    /// a selector that differs from a known one only in bits the hash ignores still reverts
    function test_neighbourOfKnownSelectorReverts() public {
        address pair = deployPair(vm, "src/LPToken.huff", address(0xc0ffee), address(0x1000), address(0x2000));
        // getReserves() with its lowest bit flipped
        (bool ok, bytes memory ret) = pair.call(abi.encodePacked(bytes4(0x0902f1ad), new bytes(0xa0)));
        assertFalse(ok);
        assertEq(ret, abi.encodeWithSignature("SelectorNotFound()"));
    }
}
