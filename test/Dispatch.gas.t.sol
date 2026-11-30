// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Test} from "forge-std/Test.sol";
import {compile, deployPair} from "./Deploy.sol";
import {Vm} from "forge-std/Vm.sol";

using {compile} for Vm;

/// Gas of each selector through the dispatcher (function bodies are shared, so deltas between
/// dispatcher variants are pure dispatch cost). PAIR_SRC selects the Huff entry point.
contract DispatchGasTest is Test {
    function test_dispatchGas() public {
        string memory src = vm.envOr("PAIR_SRC", string("src/LPToken.huff"));
        address pair = deployPair(vm, src, address(0xc0ffee), address(0x1000), address(0x2000));
        emit log_named_uint("codesize", pair.code.length);
        string[29] memory sigs = [
            "swap(uint256,uint256,address,bytes)", "getReserves()", "transfer(address,uint256)",
            "transferFrom(address,address,uint256)", "approve(address,uint256)", "balanceOf(address)",
            "mint(address)", "burn(address)", "token0()", "token1()", "totalSupply()", "allowance(address,address)",
            "kLast()", "price0CumulativeLast()", "price1CumulativeLast()", "factory()", "skim(address)", "sync()",
            "name()", "symbol()", "decimals()", "supportsInterface(bytes4)", "MINIMUM_LIQUIDITY()",
            "transferAndCall(address,uint256)", "transferAndCall(address,uint256,bytes)",
            "transferFromAndCall(address,address,uint256)", "transferFromAndCall(address,address,uint256,bytes)",
            "approveAndCall(address,uint256)", "approveAndCall(address,uint256,bytes)"
        ];
        for (uint256 i; i < sigs.length; i++) {
            bytes memory data = abi.encodePacked(bytes4(keccak256(bytes(sigs[i]))), new bytes(0xa0));
            uint256 g = gasleft();
            (, bytes memory ret) = pair.call(data);
            emit log_named_uint(sigs[i], g - gasleft());
            // every known selector must reach its body, never the not-found path
            assertTrue(keccak256(ret) != keccak256(abi.encodeWithSignature("SelectorNotFound()")), sigs[i]);
        }
    }
}
