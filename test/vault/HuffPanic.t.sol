// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import {MockERC20} from "forge-std/mocks/MockERC20.sol";
import {IVault} from "./IVault.sol";
import {VaultEquivalence} from "./HuffVault.t.sol";
import {ScriptedBalanceToken} from "./mocks.sol";

/// The reference relies on checked arithmetic in the pull and the credit; the Huff port emits the same
/// Panic(0x11). A ScriptedBalanceToken makes the vault see balances no honest token produces.
contract HuffPanicTest is VaultEquivalence {
    bytes constant PANIC_OVERFLOW = abi.encodeWithSignature("Panic(uint256)", 0x11);

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    ScriptedBalanceToken s;
    uint256 sid;

    function setUp() public {
        _setUpVaults();
        s = new ScriptedBalanceToken();
        sid = uint256(uint160(address(s)));
    }

    function _assertPanic(bytes memory ret) internal pure {
        assertEq(ret, PANIC_OVERFLOW);
    }

    /// The scripted balance is shared by both vaults, so each deposit runs from the same script.
    function _depositWith(address who, uint256 reported, uint256 next, uint256 amount) internal returns (bytes memory) {
        s.script(reported, next);
        bytes memory dataSol = abi.encodeCall(IVault.deposit, (address(s), amount));
        (bool okS, bytes memory retS) = _callAs(address(sol), who, dataSol);
        s.script(reported, next);
        (bool okH, bytes memory retH) = _callAs(address(huff), who, dataSol);
        assertEq(okH, okS, "success differs");
        assertEq(retH, retS, "return or revert data differs");
        return retS;
    }

    function _callAs(address v, address who, bytes memory data) internal returns (bool ok, bytes memory ret) {
        vm.prank(who);
        (ok, ret) = v.call(data);
    }

    // ---- _PULL: the balance after the pull is below the balance before

    function test_pullBalanceDropsPanics() public {
        _assertPanic(_depositWith(alice, 5, 4, 1));
        _assertPanic(_depositWith(alice, 5, 0, 1));
        // equal balances: nothing arrived, InsufficientInputAmount
        assertEq(bytes4(_depositWith(alice, 5, 5, 1)), bytes4(0x098fb561)); // InsufficientInputAmount()
        // it grew: credited
        _depositWith(alice, 5, 6, 1);
        _depositWith(alice, 0, 7, 3);
    }

    function test_walletLiquidityPullBalanceDropsPanics() public {
        MockERC20 plain = new MockERC20();
        plain.initialize("T", "T", 18);
        _fund(address(plain), alice, 1000);
        (address lo, address hi) = address(s) < address(plain) ? (address(s), address(plain)) : (address(plain), address(s));
        s.script(5, 4);
        (bool okS, bytes memory retS) =
            _callAs(address(sol), alice, abi.encodeCall(IVault.addLiquidity, (lo, hi, 1004, 1000, 0, 0, block.timestamp)));
        s.script(5, 4);
        (bool okH, bytes memory retH) =
            _callAs(address(huff), alice, abi.encodeCall(IVault.addLiquidity, (lo, hi, 1004, 1000, 0, 0, block.timestamp)));
        assertFalse(okS);
        assertEq(okH, okS);
        assertEq(retH, retS);
        _assertPanic(retH);
    }

    function test_swapExactInPullBalanceDropsPanics() public {
        MockERC20 plain = new MockERC20();
        plain.initialize("T", "T", 18);
        address[] memory path = new address[](2);
        (path[0], path[1]) = (address(s), address(plain));
        bytes memory data = abi.encodeCall(IVault.swapExactIn, (path, 1, 0, bob, block.timestamp));
        s.script(5, 4);
        (bool okS, bytes memory retS) = _callAs(address(sol), alice, data);
        s.script(5, 4);
        (bool okH, bytes memory retH) = _callAs(address(huff), alice, data);
        assertEq(okH, okS);
        assertEq(retH, retS);
    }

    // ---- _CREDIT: balance + amount overflows

    /// The vault is told 2^256 - 1 arrived for a request of 2^256 - 1, twice for the same account.
    function test_creditOverflowOnDeposit() public {
        uint256 max = type(uint256).max;
        assertEq(abi.decode(_depositWith(alice, 0, max, max), (uint256)), max);
        _assertPanic(_depositWith(alice, 0, max, max)); // alice's credit + max overflows
        assertEq(huff.balanceOf(alice, sid), type(uint256).max);
        assertEq(sol.balanceOf(alice, sid), type(uint256).max);
        // another account is unaffected
        _depositWith(bob, 0, 1, 1);
    }

    function test_creditOverflowOnTransferAndTransferFrom() public {
        _depositWith(alice, 0, type(uint256).max, type(uint256).max); // alice holds the max
        _depositWith(bob, 0, 1, 1); // bob holds 1
        _assertPanic(_same(bob, abi.encodeCall(IVault.transfer, (alice, sid, 1))));
        _same(alice, abi.encodeCall(IVault.setOperator, (bob, true)));
        _same(bob, abi.encodeCall(IVault.setOperator, (alice, true)));
        _assertPanic(_same(alice, abi.encodeCall(IVault.transferFrom, (bob, alice, sid, 1))));
        assertEq(huff.balanceOf(alice, sid), type(uint256).max);
        assertEq(huff.balanceOf(bob, sid), 1);
        assertEq(sol.balanceOf(bob, sid), 1);
    }
}
