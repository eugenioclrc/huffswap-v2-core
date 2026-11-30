// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Test, Vm} from "forge-std/Test.sol";
import {compile} from "./Deploy.sol";
import {HuffSwapFactory} from "src/Factory.sol";

using {compile} for Vm;

/// Fails when the pair bytecode pasted in Factory.sol drifts from src/LPToken.huff.
contract FactoryBytecodeTest is Test {
    function test_factoryPairMatchesHuffSource() public {
        HuffSwapFactory factory = new HuffSwapFactory(address(this));
        address token0 = address(0x1000);
        address token1 = address(0x2000);
        address pair = factory.createPair(token0, token1);

        bytes memory initcode = abi.encodePacked(vm.compile("src/LPToken.huff"), abi.encode(address(factory), token0, token1));
        address fresh;
        assembly {
            fresh := create(0, add(initcode, 0x20), mload(initcode))
        }
        assertEq(pair.code, fresh.code, "Factory.sol pair bytecode is stale: re-run create-bytecode-pair.sh and paste it");
    }
}
