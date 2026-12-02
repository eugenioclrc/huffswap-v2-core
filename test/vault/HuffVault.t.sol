// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import {Test, Vm} from "forge-std/Test.sol";
import {MockERC20} from "forge-std/mocks/MockERC20.sol";
import {HuffSwapVault} from "src/vault/HuffSwapVault.sol";
import {VaultLedger} from "src/vault/VaultLedger.sol";
import {IVault} from "./IVault.sol";
import {deployVault} from "../Deploy.sol";
import {FeeOnTransferToken, FlakyBalanceToken, FullFeeToken, ExtraInflowToken} from "./mocks.sol";

/// Same call on the Solidity reference and on the Huff port: same success, same return or revert data, same
/// vault logs. Each vault holds its own tokens, so token-side logs only match in count.
abstract contract VaultEquivalence is Test {
    HuffSwapVault sol;
    HuffSwapVault huff;

    function _setUpVaults() internal {
        sol = new HuffSwapVault();
        huff = HuffSwapVault(deployVault(vm));
    }

    function _same(address from, bytes memory data) internal returns (bytes memory ret) {
        (bool okS, bytes memory retS, Vm.Log[] memory logsS) = _call(sol, from, data);
        (bool okH, bytes memory retH, Vm.Log[] memory logsH) = _call(huff, from, data);
        assertEq(okH, okS, "success differs");
        assertEq(retH, retS, "return or revert data differs");
        assertEq(logsH.length, logsS.length, "log count differs");
        for (uint256 i; i < logsS.length; i++) {
            if (logsS[i].emitter != address(sol)) continue;
            assertEq(logsH[i].emitter, address(huff), "log emitter differs");
            assertEq(logsH[i].topics, logsS[i].topics, "log topics differ");
            assertEq(logsH[i].data, logsS[i].data, "log data differs");
        }
        return retS;
    }

    function _call(HuffSwapVault v, address from, bytes memory data)
        private
        returns (bool ok, bytes memory ret, Vm.Log[] memory logs)
    {
        vm.recordLogs();
        vm.prank(from);
        (ok, ret) = address(v).call(data);
        logs = vm.getRecordedLogs();
    }

    /// `amount` for each vault: every call runs twice, once per implementation.
    function _fund(address token, address who, uint256 amount) internal {
        deal(token, who, MockERC20(token).balanceOf(who) + 2 * amount);
        vm.startPrank(who);
        MockERC20(token).approve(address(sol), type(uint256).max);
        MockERC20(token).approve(address(huff), type(uint256).max);
        vm.stopPrank();
    }
}

contract HuffVaultSliceTest is VaultEquivalence {
    MockERC20 token;
    address alice = makeAddr("alice");

    function setUp() public {
        _setUpVaults();
        token = new MockERC20();
        token.initialize("T", "T", 18);
    }

    function _deposit(address who, address t, uint256 amount) internal returns (bytes memory) {
        return _same(who, abi.encodeCall(IVault.deposit, (t, amount)));
    }

    function test_depositAndViews() public {
        _fund(address(token), alice, 100e18);
        assertEq(abi.decode(_deposit(alice, address(token), 40e18), (uint256)), 40e18);
        _same(alice, abi.encodeCall(IVault.balanceOf, (alice, uint256(uint160(address(token))))));
        assertEq(huff.balanceOf(alice, uint256(uint160(address(token)))), 40e18);
        assertEq(token.balanceOf(address(huff)), 40e18);
        _same(alice, abi.encodeCall(IVault.allowance, (alice, address(this), 1)));
        _same(alice, abi.encodeCall(IVault.isOperator, (alice, address(this))));
        _same(alice, abi.encodeCall(IVault.totalSupply, (1)));
        _same(alice, abi.encodeCall(IVault.pools, (bytes32(uint256(7)))));
        _same(alice, abi.encodeCall(IVault.oracles, (bytes32(uint256(7)))));
        _same(alice, abi.encodeCall(IVault.poolId, (address(1), address(2))));
        _same(alice, abi.encodeCall(IVault.MINIMUM_LIQUIDITY, ()));
        _same(alice, abi.encodeCall(IVault.supportsInterface, (0x0f632fb3)));
        _same(alice, abi.encodeCall(IVault.supportsInterface, (0x01ffc9a7)));
        _same(alice, abi.encodeCall(IVault.supportsInterface, (0xdeadbeef)));
    }

    function test_withdraw() public {
        _fund(address(token), alice, 100e18);
        _deposit(alice, address(token), 100e18);
        _same(alice, abi.encodeCall(IVault.withdraw, (address(token), 30e18)));
        assertEq(token.balanceOf(alice), 30e18 * 2); // 30e18 back from each vault
        _same(alice, abi.encodeCall(IVault.withdraw, (address(token), 71e18))); // InsufficientBalance
    }

    function test_depositEdgeTokens() public {
        FeeOnTransferToken fot = new FeeOnTransferToken();
        fot.initialize("F", "F", 18);
        _fund(address(fot), alice, 100e18);
        _deposit(alice, address(fot), 100e18);

        FullFeeToken full = new FullFeeToken();
        full.initialize("Z", "Z", 18);
        _fund(address(full), alice, 10e18);
        _deposit(alice, address(full), 10e18); // InsufficientInputAmount

        _deposit(alice, makeAddr("eoa"), 1); // BalanceReadFailed

        ExtraInflowToken extra = new ExtraInflowToken();
        extra.initialize("X", "X", 18);
        _fund(address(extra), alice, 10e18);
        _deposit(alice, address(extra), 10e18); // credit capped at the requested amount

        _deposit(alice, address(token), 1); // TransferFromFailed: no balance
    }

    function test_malformedCallsRevertEmpty() public {
        bytes memory dirty = abi.encodeWithSelector(IVault.deposit.selector, uint256(1) << 160 | 1, 1);
        _same(alice, dirty);
        _same(alice, abi.encodeWithSelector(IVault.supportsInterface.selector, bytes32(uint256(1))));
        _same(alice, hex"deadbeef");
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool ok, bytes memory ret) = address(huff).call{value: 1}(abi.encodeCall(IVault.MINIMUM_LIQUIDITY, ()));
        assertFalse(ok);
        assertEq(ret.length, 0);
    }
}
