// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Test} from "forge-std/Test.sol";
import {HuffSwapFactory} from "src/Factory.sol";

contract FactoryGasTest is Test {
    HuffSwapFactory factory;

    function setUp() public {
        factory = new HuffSwapFactory(address(this));
    }

    function test_gas_createPair() public {
        factory.createPair(address(0x1000), address(0x2000));
    }
}
