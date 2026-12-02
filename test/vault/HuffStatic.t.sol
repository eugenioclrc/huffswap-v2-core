// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import {MockERC20} from "forge-std/mocks/MockERC20.sol";
import {HuffSwapVault} from "src/vault/HuffSwapVault.sol";
import {VaultLedger} from "src/vault/VaultLedger.sol";
import {IVault} from "./IVault.sol";
import {VaultEquivalence} from "./HuffVault.t.sol";

/// transferFrom that makes a STATICCALL into the vault from inside the vault's pull, so the vault is locked
/// and the call is made in a static frame at once.
contract StaticReentrantToken is MockERC20 {
    address public target;
    bytes public data;
    bool public reentered;
    bool public reentrySucceeded;
    bytes public reentryError;

    function arm(address target_, bytes calldata data_) external {
        target = target_;
        data = data_;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (target != address(0) && !reentered) {
            reentered = true;
            (reentrySucceeded, reentryError) = target.staticcall{gas: 1_000_000}(data);
        }
        return super.transferFrom(from, to, amount);
    }
}

/// The reference's nonReentrant always writes the transient lock (TSTORE) right after reading it, and TSTORE in
/// a STATICCALL frame is an exceptional halt: empty returndata, all forwarded gas consumed. The Huff port has to
/// halt at the same point for every mutating function, including the ones that make no external call.
contract HuffStaticTest is VaultEquivalence {
    uint256 constant FUNCTIONS = 14;
    uint256 constant STATIC_GAS = 1_000_000;
    address alice = makeAddr("alice");
    address other = makeAddr("other");
    MockERC20 t0;
    MockERC20 t1;
    address lo;
    address hi;

    function setUp() public {
        _setUpVaults();
        t0 = new MockERC20();
        t0.initialize("A", "A", 18);
        t1 = new MockERC20();
        t1.initialize("B", "B", 18);
        (lo, hi) = address(t0) < address(t1) ? (address(t0), address(t1)) : (address(t1), address(t0));
        for (uint256 k; k < 2; k++) {
            HuffSwapVault v = k == 0 ? sol : huff;
            deal(lo, address(this), 1000e18);
            deal(hi, address(this), 1000e18);
            MockERC20(lo).approve(address(v), type(uint256).max);
            MockERC20(hi).approve(address(v), type(uint256).max);
            v.deposit(lo, 500e18);
            v.deposit(hi, 500e18);
            v.addLiquidityInternal(lo, hi, 100e18, 100e18, 0, 0, block.timestamp);
        }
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

    /// Calldata for mutating function i from this contract: `good` would succeed outside a static frame, the
    /// other one reverts with a custom error (or, for approve and setOperator, with the decoder's empty revert).
    function _calldata(uint256 i, bool good) internal view returns (bytes memory) {
        uint256 id = uint256(uint160(lo));
        uint256 ts = good ? block.timestamp : 0;
        address[] memory path = new address[](2);
        (path[0], path[1]) = (lo, hi);
        if (i == 0) return abi.encodeCall(IVault.transfer, (good ? other : address(0), id, 1e18));
        if (i == 1) return abi.encodeCall(IVault.transferFrom, (good ? address(this) : alice, other, id, 1e18));
        if (i == 2) {
            return good
                ? abi.encodeCall(IVault.approve, (other, id, 1e18))
                : abi.encodePacked(IVault.approve.selector, uint256(1) << 160, id, uint256(1));
        }
        if (i == 3) {
            return good
                ? abi.encodeCall(IVault.setOperator, (other, true))
                : abi.encodePacked(IVault.setOperator.selector, uint256(uint160(other)), uint256(2));
        }
        if (i == 4) return abi.encodeCall(IVault.deposit, (good ? lo : address(0), 1e18));
        if (i == 5) return abi.encodeCall(IVault.withdraw, (lo, good ? 1e18 : type(uint256).max));
        if (i == 6) return abi.encodeCall(IVault.addLiquidity, (lo, hi, 1e18, 1e18, 0, 0, ts));
        if (i == 7) return abi.encodeCall(IVault.addLiquidityInternal, (lo, hi, 1e18, 1e18, 0, 0, ts));
        if (i == 8) return abi.encodeCall(IVault.removeLiquidity, (lo, hi, 1e18, 0, 0, ts));
        if (i == 9) return abi.encodeCall(IVault.removeLiquidityInternal, (lo, hi, 1e18, 0, 0, ts));
        if (i == 10) return abi.encodeCall(IVault.swapInternal, (path, 1e18, 0, ts));
        if (i == 11) return abi.encodeCall(IVault.swapExactIn, (path, 1e18, 0, other, ts));
        if (i == 12) return abi.encodeCall(IVault.swapToInternal, (path, 1e18, 0, ts));
        return abi.encodeCall(IVault.swapFromInternal, (path, 1e18, 0, other, ts));
    }

    function _static(HuffSwapVault v, bytes memory data) internal view returns (bool ok, bytes memory ret) {
        return address(v).staticcall{gas: STATIC_GAS}(data);
    }

    /// The calls below run with the lock clear, in a static frame.
    function _checkStatic(uint256 i, bool good) internal view {
        bytes memory data = _calldata(i, good);
        (bool okS, bytes memory retS) = _static(sol, data);
        (bool okH, bytes memory retH) = _static(huff, data);
        string memory tag = string.concat(_name(i), good ? " (good args)" : " (bad args)");
        assertEq(okH, okS, string.concat(tag, ": success differs"));
        assertEq(retH, retS, string.concat(tag, ": returndata differs"));
        assertFalse(okS, string.concat(tag, ": reference did not halt"));
        assertEq(retS.length, 0, string.concat(tag, ": reference returned data"));
    }

    function test_staticcallHaltsLikeTheReference_goodArgs() public view {
        for (uint256 i; i < FUNCTIONS; i++) {
            _checkStatic(i, true);
        }
    }

    function test_staticcallHaltsLikeTheReference_badArgs() public view {
        for (uint256 i; i < FUNCTIONS; i++) {
            _checkStatic(i, false);
        }
    }

    /// The same calls outside a static frame still work: the lock write must not break the normal path.
    function test_sameCallsOutsideStaticFrameStillMatch() public {
        for (uint256 i; i < FUNCTIONS; i++) {
            _same(address(this), _calldata(i, true));
            _same(address(this), _calldata(i, false));
        }
    }

    /// Lock held (inside a token hook of deposit) and the hook calls in a static frame: both revert Reentrancy()
    /// before reaching the TSTORE, not with a halt.
    function _viaPull(HuffSwapVault v, uint256 i) internal returns (bool reentered, bool ok, bytes memory err) {
        StaticReentrantToken rt = new StaticReentrantToken();
        rt.initialize("R", "R", 18);
        deal(address(rt), address(this), 10);
        rt.approve(address(v), type(uint256).max);
        rt.arm(address(v), _calldata(i, true));
        v.deposit(address(rt), 10);
        return (rt.reentered(), rt.reentrySucceeded(), rt.reentryError());
    }

    function test_staticcallFromHookWhileLockedRevertsReentrancy() public {
        for (uint256 i; i < FUNCTIONS; i++) {
            (bool rS, bool okS, bytes memory eS) = _viaPull(sol, i);
            (bool rH, bool okH, bytes memory eH) = _viaPull(huff, i);
            string memory tag = _name(i);
            assertTrue(rS && rH, string.concat(tag, ": hook ran"));
            assertFalse(okS, string.concat(tag, ": reference allowed reentry"));
            assertFalse(okH, string.concat(tag, ": huff allowed reentry"));
            assertEq(eH, eS, string.concat(tag, ": revert data differs"));
            assertEq(bytes4(eH), VaultLedger.Reentrancy.selector, string.concat(tag, ": not Reentrancy()"));
        }
    }
}
