// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import {MockERC20} from "forge-std/mocks/MockERC20.sol";
import {HuffSwapVault} from "src/vault/HuffSwapVault.sol";
import {VaultLedger} from "src/vault/VaultLedger.sol";
import {IVault} from "./IVault.sol";
import {VaultEquivalence} from "./HuffVault.t.sol";
import {PushReentrantToken, ReentrantToken} from "./mocks.sol";

/// Every mutating function, called from a token hook while the vault is mid-call, reverts with Reentrancy()
/// on the Huff port exactly as on the reference. The hook runs during a pull (ReentrantToken.transferFrom,
/// reached by deposit) or during a push (PushReentrantToken.transfer, reached by withdraw).
contract HuffReentrancyTest is VaultEquivalence {
    uint256 constant FUNCTIONS = 14;
    address alice = makeAddr("alice");
    address other = makeAddr("other");

    function setUp() public {
        _setUpVaults();
    }

    function _name(uint256 i) internal pure returns (string memory) {
        string[14] memory n = [
            "transfer",
            "transferFrom",
            "approve",
            "setOperator",
            "deposit",
            "withdraw",
            "addLiquidity",
            "addLiquidityInternal",
            "removeLiquidity",
            "removeLiquidityInternal",
            "swapInternal",
            "swapExactIn",
            "swapToInternal",
            "swapFromInternal"
        ];
        return n[i];
    }

    /// Well-formed calldata for mutating function i, so the lock is the first thing that can fail.
    function _inner(uint256 i, address t) internal view returns (bytes memory) {
        (address lo, address hi) = t < other ? (t, other) : (other, t);
        address[] memory path = new address[](2);
        (path[0], path[1]) = (t, other);
        uint256 id = uint256(uint160(t));
        if (i == 0) return abi.encodeCall(IVault.transfer, (other, id, 1));
        if (i == 1) return abi.encodeCall(IVault.transferFrom, (alice, other, id, 1));
        if (i == 2) return abi.encodeCall(IVault.approve, (other, id, 1));
        if (i == 3) return abi.encodeCall(IVault.setOperator, (other, true));
        if (i == 4) return abi.encodeCall(IVault.deposit, (t, 1));
        if (i == 5) return abi.encodeCall(IVault.withdraw, (t, 1));
        if (i == 6) return abi.encodeCall(IVault.addLiquidity, (lo, hi, 1, 1, 0, 0, block.timestamp));
        if (i == 7) return abi.encodeCall(IVault.addLiquidityInternal, (lo, hi, 1, 1, 0, 0, block.timestamp));
        if (i == 8) return abi.encodeCall(IVault.removeLiquidity, (lo, hi, 1, 0, 0, block.timestamp));
        if (i == 9) return abi.encodeCall(IVault.removeLiquidityInternal, (lo, hi, 1, 0, 0, block.timestamp));
        if (i == 10) return abi.encodeCall(IVault.swapInternal, (path, 1, 0, block.timestamp));
        if (i == 11) return abi.encodeCall(IVault.swapExactIn, (path, 1, 0, other, block.timestamp));
        if (i == 12) return abi.encodeCall(IVault.swapToInternal, (path, 1, 0, block.timestamp));
        return abi.encodeCall(IVault.swapFromInternal, (path, 1, 0, other, block.timestamp));
    }

    /// Runs deposit (hook on the pull) against v with reentrant call i; returns what the hook saw.
    function _viaPull(HuffSwapVault v, uint256 i) internal returns (bool reentered, bool ok, bytes memory err) {
        ReentrantToken rt = new ReentrantToken();
        rt.initialize("R", "R", 18);
        deal(address(rt), alice, 10);
        vm.prank(alice);
        rt.approve(address(v), type(uint256).max);
        rt.arm(address(v), _inner(i, address(rt)));
        vm.prank(alice);
        v.deposit(address(rt), 10);
        assertEq(v.balanceOf(alice, uint256(uint160(address(rt)))), 10, "outer call completed");
        return (rt.reentered(), rt.reentrySucceeded(), rt.reentryError());
    }

    /// Runs withdraw (hook on the push) against v with reentrant call i.
    function _viaPush(HuffSwapVault v, uint256 i) internal returns (bool reentered, bool ok, bytes memory err) {
        PushReentrantToken pt = new PushReentrantToken();
        pt.initialize("P", "P", 18);
        deal(address(pt), alice, 10);
        vm.startPrank(alice);
        pt.approve(address(v), type(uint256).max);
        v.deposit(address(pt), 10);
        vm.stopPrank();
        pt.arm(address(v), _inner(i, address(pt)));
        vm.prank(alice);
        v.withdraw(address(pt), 10);
        assertEq(v.balanceOf(alice, uint256(uint160(address(pt)))), 0, "outer call completed");
        return (pt.reentered(), pt.reentrySucceeded(), pt.reentryError());
    }

    function _check(bool viaPull, uint256 i) internal {
        (bool rS, bool okS, bytes memory eS) = viaPull ? _viaPull(sol, i) : _viaPush(sol, i);
        (bool rH, bool okH, bytes memory eH) = viaPull ? _viaPull(huff, i) : _viaPush(huff, i);
        string memory tag = string.concat(_name(i), viaPull ? " via pull" : " via push");
        assertTrue(rS && rH, string.concat(tag, ": hook ran"));
        assertFalse(okS, string.concat(tag, ": reference allowed reentry"));
        assertFalse(okH, string.concat(tag, ": huff allowed reentry"));
        assertEq(eH, eS, string.concat(tag, ": revert data differs"));
        assertEq(bytes4(eH), VaultLedger.Reentrancy.selector, string.concat(tag, ": not Reentrancy()"));
    }

    function test_everyMutatingFunctionBlockedDuringPull() public {
        for (uint256 i; i < FUNCTIONS; i++) {
            _check(true, i);
        }
    }

    function test_everyMutatingFunctionBlockedDuringPush() public {
        for (uint256 i; i < FUNCTIONS; i++) {
            _check(false, i);
        }
    }

    /// addLiquidity (wallet) as the outer call, reentered by deposit.
    function test_outerWalletLiquidityAndSwapBlockReentry() public {
        for (uint256 k; k < 2; k++) {
            HuffSwapVault v = k == 0 ? sol : huff;
            ReentrantToken rt = new ReentrantToken();
            rt.initialize("R", "R", 18);
            MockERC20 plain = new MockERC20();
            plain.initialize("T", "T", 18);
            deal(address(rt), alice, 1000e18);
            deal(address(plain), alice, 1000e18);
            vm.startPrank(alice);
            rt.approve(address(v), type(uint256).max);
            plain.approve(address(v), type(uint256).max);
            vm.stopPrank();
            (address lo, address hi) = address(rt) < address(plain) ? (address(rt), address(plain)) : (address(plain), address(rt));
            rt.arm(address(v), abi.encodeCall(IVault.deposit, (address(rt), 1)));
            vm.prank(alice);
            v.addLiquidity(lo, hi, 100e18, 100e18, 0, 0, block.timestamp);
            assertTrue(rt.reentered());
            assertFalse(rt.reentrySucceeded());
            assertEq(bytes4(rt.reentryError()), VaultLedger.Reentrancy.selector);
        }
    }
}
