// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Test, Vm} from "forge-std/Test.sol";
import {compile} from "../Deploy.sol";

using {compile} for Vm;

interface IMathMock {
    function sqrt(uint256) external view returns (uint256);
}

/// SQRT at its hardest inputs (perfect squares and one below, where the Babylonian iteration can
/// cycle), complementing the random differential fuzz in test/Math.t.sol
contract MathEdgesTest is Test {
    IMathMock math;

    function setUp() public {
        bytes memory code = vm.compile("src/mocks/MathMock.huff");
        IMathMock m;
        assembly {
            m := create(0, add(code, 0x20), mload(code))
        }
        math = m;
    }

    function test_sqrtPerfectSquares(uint128 r) public view {
        uint256 sq = uint256(r) * r;
        assertEq(math.sqrt(sq), r);
        if (r > 0) assertEq(math.sqrt(sq - 1), uint256(r) - 1);
        if (r < type(uint128).max) assertEq(math.sqrt(sq + 2 * uint256(r)), r); // (r+1)^2 - 1
    }

    function test_sqrtSmallExhaustive() public view {
        for (uint256 x; x < 4096; x++) {
            uint256 r = math.sqrt(x);
            assertTrue(r * r <= x && (r + 1) * (r + 1) > x);
        }
        assertEq(math.sqrt(type(uint256).max), type(uint128).max);
    }
}
