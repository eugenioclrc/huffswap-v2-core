pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";

/// Stands in for HuffSwapFactory when a test deploys a pair: the pair constructor reads the
/// tokens from parameters() and takes msg.sender as its factory.
contract PairDeployer {
    function parameters() external view returns (address token0, address token1) {
        assembly {
            token0 := tload(0)
            token1 := tload(1)
        }
    }

    function deploy(bytes memory initcode, address token0, address token1) external returns (address pair) {
        assembly {
            tstore(0, token0)
            tstore(1, token1)
            pair := create(0, add(initcode, 0x20), mload(initcode))
            tstore(0, 0)
            tstore(1, 0)
        }
        require(pair != address(0), "pair deploy failed");
    }
}

/// Deploys the Huff pair `src` with `factory` as its factory (a PairDeployer is etched there if it has no code).
function deployPair(Vm vm, string memory src, address factory, address token0, address token1) returns (address) {
    if (factory.code.length == 0) vm.etch(factory, address(new PairDeployer()).code);
    return PairDeployer(factory).deploy(compile(vm, src), token0, token1);
}

/// Deploys the Huff vault (src/Vault.huff, no constructor arguments).
function deployVault(Vm vm) returns (address vault) {
    bytes memory initcode = compile(vm, "src/Vault.huff");
    assembly {
        vault := create(0, add(initcode, 0x20), mload(initcode))
    }
    require(vault != address(0), "vault deploy failed");
}

function compile(Vm vm, string memory _file) returns (bytes memory) {
    string[] memory cmd = new string[](5);
    cmd[0] = "hnc";
    cmd[1] = "-e";
    cmd[2] = "cancun";
    cmd[3] = "--bytecode";
    cmd[4] = _file;

    return vm.ffi(cmd);
}

function bytes32ToString(bytes32 x) pure returns (string memory) {
    string memory result;
    for (uint256 j = 0; j < x.length; j++) {
        result = string.concat(result, string(abi.encodePacked((uint8(x[j]) % 26) + 97)));
    }
    return result;
}

function bytesToString(bytes memory data) pure returns (string memory) {
    bytes memory alphabet = "0123456789abcdef";

    bytes memory str = new bytes(2 + data.length * 2);
    str[0] = "0";
    str[1] = "x";
    for (uint256 i = 0; i < data.length; i++) {
        str[2 + i * 2] = alphabet[uint256(uint8(data[i] >> 4))];
        str[3 + i * 2] = alphabet[uint256(uint8(data[i] & 0x0f))];
    }
    return string(str);
}
