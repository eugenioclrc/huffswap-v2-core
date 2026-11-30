// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {compile} from "./Deploy.sol";
import {HuffSwapFactory} from "src/Factory.sol";
import {ILPToken} from "src/interfaces/ILPToken.sol";

using {compile} for Vm;

contract FactoryBytecodeTest is Test {
    uint256 constant CTOR_SIZE = 0x38; // src/LPToken.huff

    HuffSwapFactory factory;
    address token0 = address(0x1000);
    address token1 = address(0x2000);

    function setUp() public {
        factory = new HuffSwapFactory(address(this));
    }

    /// Fails when the pair bytecode embedded in Factory.sol drifts from src/LPToken.huff.
    function test_factoryPairMatchesHuffSource() public {
        bytes memory initcode = vm.compile("src/LPToken.huff");
        assertEq(factory.pairCodeHash(), keccak256(initcode), "Factory.sol pair bytecode is stale: run ./build.sh");

        address pair = factory.createPair(token1, token0);

        // runtime = initcode after the constructor, with factory, token0 and token1 appended
        bytes memory runtime = new bytes(initcode.length - CTOR_SIZE);
        for (uint256 i; i < runtime.length; i++) {
            runtime[i] = initcode[i + CTOR_SIZE];
        }
        assertEq(pair.code, abi.encodePacked(runtime, abi.encode(address(factory), token0, token1)));
        assertEq(ILPToken(pair).factory(), address(factory));
        assertEq(ILPToken(pair).token0(), token0);
        assertEq(ILPToken(pair).token1(), token1);
    }

    /// Same address formula as UniswapV2Library.pairFor, with pairCodeHash() as INIT_CODE_HASH.
    function test_pairAddressFollowsUniswapV2PairFor() public {
        address pair = factory.createPair(token1, token0);
        bytes32 h = keccak256(
            abi.encodePacked(hex"ff", address(factory), keccak256(abi.encodePacked(token0, token1)), factory.pairCodeHash())
        );
        assertEq(pair, address(uint160(uint256(h))));
    }

    function test_getPairBothOrders() public {
        address pair = factory.createPair(token0, token1);
        assertEq(factory.getPair(token0, token1), pair);
        assertEq(factory.getPair(token1, token0), pair);
        assertEq(factory.getOrCreatePair(token1, token0), pair);
        assertEq(factory.allPairsLength(), 1);
        vm.expectRevert(HuffSwapFactory.ErrPairExists.selector);
        factory.createPair(token1, token0);
    }

    /// parameters() is only set while the pair is being created
    function test_parametersClearedAfterCreate() public {
        factory.createPair(token0, token1);
        (address a, address b) = factory.parameters();
        assertEq(a, address(0));
        assertEq(b, address(0));
    }

    /// Deployed by something without parameters() (this test has none), the constructor reverts.
    function test_pairConstructorRevertsWithoutParameters() public {
        bytes memory initcode = vm.compile("src/LPToken.huff");
        address pair;
        assembly {
            pair := create(0, add(initcode, 0x20), mload(initcode))
        }
        assertEq(pair, address(0));
    }
}
