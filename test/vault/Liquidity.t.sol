// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import {Test, Vm} from "forge-std/Test.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {MockERC20} from "forge-std/mocks/MockERC20.sol";

import {HuffSwapVault} from "src/vault/HuffSwapVault.sol";
import {VaultLedger} from "src/vault/VaultLedger.sol";
import {FeeOnTransferToken, PushReentrantToken, ReentrantToken} from "./mocks.sol";

/// snapshotState/revertToState (the deprecated snapshot/revertTo warn)
interface VmState {
    function snapshotState() external returns (uint256);
    function revertToState(uint256) external returns (bool);
}

contract LiquidityTest is Test {
    HuffSwapVault vault;
    MockERC20 t0;
    MockERC20 t1;
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    bytes32 pid;
    uint256 sid;

    event Transfer(
        address caller, address indexed sender, address indexed receiver, uint256 indexed id, uint256 amount
    );
    event Mint(bytes32 indexed poolId, address indexed sender, uint256 amount0, uint256 amount1, uint256 shares);
    event Burn(bytes32 indexed poolId, address indexed sender, uint256 amount0, uint256 amount1, uint256 shares);
    event Sync(bytes32 indexed poolId, uint112 reserve0, uint112 reserve1);

    /// The implementation under test: the Solidity reference here, the Huff port in the *Huff subclass.
    function _deployVault() internal virtual returns (HuffSwapVault) {
        return new HuffSwapVault();
    }

    function setUp() public {
        vault = _deployVault();
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        a.initialize("A", "A", 18);
        b.initialize("B", "B", 18);
        (t0, t1) = address(a) < address(b) ? (a, b) : (b, a);
        pid = vault.poolId(address(t0), address(t1));
        sid = uint256(pid);
    }

    function _deposit(address who, MockERC20 t, uint256 amount) internal {
        deal(address(t), who, amount);
        vm.startPrank(who);
        t.approve(address(vault), amount);
        vault.deposit(address(t), amount);
        vm.stopPrank();
    }

    function _add(address who, uint256 a0, uint256 a1) internal returns (uint256 shares) {
        _deposit(who, t0, a0);
        _deposit(who, t1, a1);
        vm.prank(who);
        (,, shares) = vault.addLiquidityInternal(address(t0), address(t1), a0, a1, 0, 0, block.timestamp);
    }

    function _id(MockERC20 t) internal pure returns (uint256) {
        return uint256(uint160(address(t)));
    }

    function test_firstMintLocksMinimumLiquidity() public {
        _deposit(alice, t0, 1004);
        _deposit(alice, t1, 1000);
        vm.expectEmit(true, true, false, true);
        emit Mint(pid, alice, 1004, 1000, 1);
        vm.prank(alice);
        (uint256 a0, uint256 a1, uint256 shares) =
            vault.addLiquidityInternal(address(t0), address(t1), 1004, 1000, 0, 0, block.timestamp);
        assertEq(shares, 1);
        assertEq(a0, 1004);
        assertEq(a1, 1000);
        assertEq(vault.balanceOf(alice, sid), 1);
        assertEq(vault.balanceOf(address(0), sid), 1000);
        assertEq(vault.totalSupply(sid), 1001);
        assertEq(vault.balanceOf(alice, _id(t0)), 0);
        (uint112 r0, uint112 r1,) = vault.pools(pid);
        assertEq(r0, 1004);
        assertEq(r1, 1000);
    }

    function test_sharesEmitErc6909Transfers() public {
        _deposit(alice, t0, 1e18);
        _deposit(alice, t1, 1e18);
        uint256 shares = 1e18 - 1000;
        vm.expectEmit(true, true, true, true);
        emit Transfer(alice, address(0), address(0), sid, 1000);
        vm.expectEmit(true, true, true, true);
        emit Transfer(alice, address(0), alice, sid, shares);
        vm.prank(alice);
        vault.addLiquidityInternal(address(t0), address(t1), 1e18, 1e18, 0, 0, block.timestamp);

        vm.expectEmit(true, true, true, true);
        emit Transfer(alice, alice, address(0), sid, shares);
        vm.prank(alice);
        vault.removeLiquidityInternal(address(t0), address(t1), shares, 0, 0, block.timestamp);
    }

    function test_firstMintTooSmallReverts() public {
        _deposit(alice, t0, 1000);
        _deposit(alice, t1, 1000);
        vm.prank(alice);
        vm.expectRevert(HuffSwapVault.InsufficientLiquidityMinted.selector);
        vault.addLiquidityInternal(address(t0), address(t1), 1000, 1000, 0, 0, block.timestamp);
    }

    function test_addUsesOptimalAmounts() public {
        _add(alice, 1000e18, 2000e18);
        _deposit(bob, t0, 10e18);
        _deposit(bob, t1, 30e18);
        vm.prank(bob);
        (uint256 a0, uint256 a1, uint256 shares) =
            vault.addLiquidityInternal(address(t0), address(t1), 10e18, 30e18, 0, 0, block.timestamp);
        assertEq(a0, 10e18);
        assertEq(a1, 20e18);
        assertGt(shares, 0);
        assertEq(vault.balanceOf(bob, _id(t0)), 0);
        assertEq(vault.balanceOf(bob, _id(t1)), 10e18);
    }

    function test_addUsesOptimalAmountsToken0Side() public {
        _add(alice, 1000e18, 2000e18);
        _deposit(bob, t0, 30e18);
        _deposit(bob, t1, 20e18);
        vm.prank(bob);
        (uint256 a0, uint256 a1,) =
            vault.addLiquidityInternal(address(t0), address(t1), 30e18, 20e18, 0, 0, block.timestamp);
        assertEq(a0, 10e18);
        assertEq(a1, 20e18);
        assertEq(vault.balanceOf(bob, _id(t0)), 20e18);
    }

    function test_addBelowMinReverts() public {
        _add(alice, 1000e18, 2000e18);
        _deposit(bob, t0, 10e18);
        _deposit(bob, t1, 30e18);
        vm.prank(bob);
        vm.expectRevert(HuffSwapVault.InsufficientAmount1.selector);
        vault.addLiquidityInternal(address(t0), address(t1), 10e18, 30e18, 0, 25e18, block.timestamp);

        deal(address(t0), bob, 0);
        _deposit(bob, t0, 30e18);
        _deposit(bob, t1, 20e18);
        vm.prank(bob);
        vm.expectRevert(HuffSwapVault.InsufficientAmount0.selector);
        vault.addLiquidityInternal(address(t0), address(t1), 30e18, 20e18, 15e18, 0, block.timestamp);
    }

    function test_expiredReverts() public {
        vm.warp(100);
        vm.expectRevert(HuffSwapVault.Expired.selector);
        vault.addLiquidityInternal(address(t0), address(t1), 1, 1, 0, 0, 99);
        vm.expectRevert(HuffSwapVault.Expired.selector);
        vault.removeLiquidityInternal(address(t0), address(t1), 1, 0, 0, 99);
    }

    function test_unsortedReverts() public {
        vm.expectRevert(HuffSwapVault.UnsortedTokens.selector);
        vault.addLiquidityInternal(address(t1), address(t0), 1, 1, 0, 0, block.timestamp);
        vm.expectRevert(HuffSwapVault.UnsortedTokens.selector);
        vault.addLiquidityInternal(address(t0), address(t0), 1, 1, 0, 0, block.timestamp);
        vm.expectRevert(HuffSwapVault.UnsortedTokens.selector);
        vault.addLiquidityInternal(address(0), address(t0), 1, 1, 0, 0, block.timestamp);
        vm.expectRevert(HuffSwapVault.UnsortedTokens.selector);
        vault.removeLiquidityInternal(address(t1), address(t0), 1, 0, 0, block.timestamp);
    }

    function test_removeReturnsProportional() public {
        uint256 shares = _add(alice, 1000e18, 2000e18);
        uint256 supply = vault.totalSupply(sid);
        uint256 burn = shares / 2;
        vm.expectEmit(true, true, false, true);
        emit Burn(pid, alice, burn * 1000e18 / supply, burn * 2000e18 / supply, burn);
        vm.prank(alice);
        (uint256 a0, uint256 a1) = vault.removeLiquidityInternal(address(t0), address(t1), burn, 0, 0, block.timestamp);
        assertEq(a0, burn * 1000e18 / supply);
        assertEq(a1, burn * 2000e18 / supply);
        assertApproxEqAbs(a0, 500e18, 1e3);
        assertApproxEqAbs(a1, 1000e18, 2e3);
        assertEq(vault.balanceOf(alice, _id(t0)), a0);
        assertEq(vault.balanceOf(alice, _id(t1)), a1);
        assertEq(vault.balanceOf(alice, sid), shares - burn);
        assertEq(vault.totalSupply(sid), supply - burn);
        (uint112 r0, uint112 r1,) = vault.pools(pid);
        assertEq(r0, 1000e18 - a0);
        assertEq(r1, 2000e18 - a1);
    }

    function test_removeBelowMinOrZeroReverts() public {
        uint256 shares = _add(alice, 1000e18, 2000e18);
        vm.startPrank(alice);
        vm.expectRevert(HuffSwapVault.InsufficientAmount0.selector);
        vault.removeLiquidityInternal(address(t0), address(t1), shares, 1000e18, 0, block.timestamp);
        vm.expectRevert(HuffSwapVault.InsufficientAmount1.selector);
        vault.removeLiquidityInternal(address(t0), address(t1), shares, 0, 2000e18, block.timestamp);
        vm.expectRevert(HuffSwapVault.InsufficientLiquidityBurned.selector);
        vault.removeLiquidityInternal(address(t0), address(t1), 0, 0, 0, block.timestamp);
        vm.expectRevert(VaultLedger.InsufficientBalance.selector);
        vault.removeLiquidityInternal(address(t0), address(t1), shares + 1, 0, 0, block.timestamp);
        vm.stopPrank();
    }

    function test_sharesAreTransferable() public {
        uint256 shares = _add(alice, 1000e18, 2000e18);
        vm.prank(alice);
        vault.transfer(bob, sid, shares / 2);
        vm.prank(bob);
        (uint256 a0, uint256 a1) =
            vault.removeLiquidityInternal(address(t0), address(t1), shares / 2, 0, 0, block.timestamp);
        assertGt(a0, 0);
        assertGt(a1, 0);
        assertEq(vault.balanceOf(bob, _id(t0)), a0);
        assertEq(vault.balanceOf(bob, _id(t1)), a1);
    }

    function test_reserveOverflowReverts() public {
        uint256 big = 2 ** 112;
        _deposit(alice, t0, big);
        _deposit(alice, t1, 2 ** 100);
        vm.prank(alice);
        vm.expectRevert(HuffSwapVault.Overflow.selector);
        vault.addLiquidityInternal(address(t0), address(t1), big, 2 ** 100, 0, 0, block.timestamp);
        assertEq(vault.balanceOf(alice, _id(t0)), big);
        assertEq(vault.balanceOf(alice, _id(t1)), 2 ** 100);
        assertEq(vault.totalSupply(sid), 0);
        (uint112 r0, uint112 r1,) = vault.pools(pid);
        assertEq(r0, 0);
        assertEq(r1, 0);
    }

    function test_reserveOverflowOnSecondAddReverts() public {
        _add(alice, 1000e18, 1000e18);
        uint256 big = 2 ** 112;
        _deposit(bob, t0, big);
        _deposit(bob, t1, big);
        vm.prank(bob);
        vm.expectRevert(HuffSwapVault.Overflow.selector);
        vault.addLiquidityInternal(address(t0), address(t1), big, big, 0, 0, block.timestamp);
        assertEq(vault.balanceOf(bob, _id(t0)), big);
    }

    function test_removeFromEmptyPoolReverts() public {
        vm.prank(alice);
        vm.expectRevert(HuffSwapVault.InsufficientLiquidityBurned.selector);
        vault.removeLiquidityInternal(address(t0), address(t1), 1, 0, 0, block.timestamp);
    }

    function test_addDesiredAboveUint112Reverts() public {
        uint256 big = uint256(type(uint112).max) + 1;
        _deposit(alice, t0, big);
        _deposit(alice, t1, big);
        vm.startPrank(alice);
        vm.expectRevert(HuffSwapVault.Overflow.selector);
        vault.addLiquidityInternal(address(t0), address(t1), big, 1e18, 0, 0, block.timestamp);
        vm.expectRevert(HuffSwapVault.Overflow.selector);
        vault.addLiquidityInternal(address(t0), address(t1), 1e18, big, 0, 0, block.timestamp);
        vm.stopPrank();
    }

    function test_twapAccumulates() public {
        vm.warp(1000);
        _add(alice, 1000e18, 2000e18);
        vm.warp(1012);
        _add(bob, 10e18, 20e18);
        (uint256 p0, uint256 p1) = vault.oracles(pid);
        assertEq(p0, (uint256(2000e18) << 112) / 1000e18 * 12);
        assertEq(p1, (uint256(1000e18) << 112) / 2000e18 * 12);
        (,, uint32 ts) = vault.pools(pid);
        assertEq(ts, 1012);
    }
    // ------------------------------------------------------------ wallet variants

    function _fund(address who, MockERC20 t, uint256 amount) internal {
        deal(address(t), who, amount);
        vm.prank(who);
        t.approve(address(vault), amount);
    }

    function test_walletAddPullsTokensAndLeavesInternalBalanceAtZero() public {
        _fund(alice, t0, 1000e18);
        _fund(alice, t1, 2000e18);
        vm.recordLogs();
        vm.prank(alice);
        (uint256 a0, uint256 a1, uint256 shares) =
            vault.addLiquidity(address(t0), address(t1), 1000e18, 2000e18, 0, 0, block.timestamp);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(a0, 1000e18);
        assertEq(a1, 2000e18);
        assertGt(shares, 0);
        assertEq(t0.balanceOf(alice), 0);
        assertEq(t1.balanceOf(alice), 0);
        assertEq(t0.balanceOf(address(vault)), 1000e18);
        assertEq(t1.balanceOf(address(vault)), 2000e18);
        assertEq(vault.balanceOf(alice, _id(t0)), 0);
        assertEq(vault.balanceOf(alice, _id(t1)), 0);
        assertEq(vault.balanceOf(alice, sid), shares);
        // no token-id ERC-6909 Transfer: only the two share Transfers appear
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter == address(vault) && logs[i].topics[0] == Transfer.selector) {
                assertEq(uint256(logs[i].topics[3]), sid);
            }
        }
    }

    function test_walletAddOptimalAmountsLeavesRestInWallet() public {
        _add(alice, 1000e18, 2000e18);
        _fund(bob, t0, 10e18);
        _fund(bob, t1, 30e18);
        vm.prank(bob);
        (uint256 a0, uint256 a1,) = vault.addLiquidity(address(t0), address(t1), 10e18, 30e18, 0, 0, block.timestamp);
        assertEq(a0, 10e18);
        assertEq(a1, 20e18);
        assertEq(t0.balanceOf(bob), 0);
        assertEq(t1.balanceOf(bob), 10e18);
    }

    function test_walletAddFeeOnTransferMintsOnReceivedAmounts() public {
        FeeOnTransferToken fot = new FeeOnTransferToken();
        fot.initialize("F", "F", 18);
        (address x, address y) = address(fot) < address(t1) ? (address(fot), address(t1)) : (address(t1), address(fot));
        bytes32 id = vault.poolId(x, y);
        deal(address(fot), alice, 100e18);
        deal(address(t1), alice, 100e18);
        vm.startPrank(alice);
        fot.approve(address(vault), type(uint256).max);
        t1.approve(address(vault), type(uint256).max);
        (uint256 a0, uint256 a1, uint256 shares) = vault.addLiquidity(x, y, 100e18, 100e18, 0, 0, block.timestamp);
        vm.stopPrank();
        // returned amounts are the received ones, 99e18 for the taxed token
        (uint256 rf, uint256 rb) = x == address(fot) ? (a0, a1) : (a1, a0);
        assertEq(rf, 99e18);
        assertEq(rb, 100e18);
        (uint112 r0, uint112 r1,) = vault.pools(id);
        assertEq(r0, a0);
        assertEq(r1, a1);
        assertEq(shares, FixedPointMathLib.sqrt(a0 * a1) - 1000);
        assertEq(fot.balanceOf(address(vault)), 99e18);
    }

    function test_walletAddFeeOnTransferSecondAddUsesReceived() public {
        FeeOnTransferToken fot = new FeeOnTransferToken();
        fot.initialize("F", "F", 18);
        (address x, address y) = address(fot) < address(t1) ? (address(fot), address(t1)) : (address(t1), address(fot));
        bytes32 id = vault.poolId(x, y);
        deal(address(fot), alice, 1000e18);
        deal(address(t1), alice, 1000e18);
        vm.startPrank(alice);
        fot.approve(address(vault), type(uint256).max);
        t1.approve(address(vault), type(uint256).max);
        vault.addLiquidity(x, y, 100e18, 100e18, 0, 0, block.timestamp);
        (uint112 r0, uint112 r1,) = vault.pools(id);
        uint256 supply = vault.totalSupply(uint256(id));
        (,, uint256 shares) = vault.addLiquidity(x, y, 100e18, 100e18, 0, 0, block.timestamp);
        vm.stopPrank();
        (uint112 s0, uint112 s1,) = vault.pools(id);
        uint256 got0 = s0 - r0;
        uint256 got1 = s1 - r1;
        assertEq(shares, FixedPointMathLib.min(got0 * supply / r0, got1 * supply / r1));
        // the pool never owes more than it holds
        assertEq(fot.balanceOf(address(vault)), x == address(fot) ? uint256(s0) : uint256(s1));
    }

    /// Pool of (fot, t1) seeded with 990e18 of each (1000e18 deposited into the taxed side, net 99%).
    function _fotPool() internal returns (FeeOnTransferToken fot, address x, address y, bytes32 id) {
        fot = new FeeOnTransferToken();
        fot.initialize("F", "F", 18);
        (x, y) = address(fot) < address(t1) ? (address(fot), address(t1)) : (address(t1), address(fot));
        id = vault.poolId(x, y);
        deal(address(fot), alice, 1000e18);
        deal(address(t1), alice, 990e18);
        vm.startPrank(alice);
        fot.approve(address(vault), type(uint256).max);
        t1.approve(address(vault), type(uint256).max);
        vault.deposit(address(fot), 1000e18);
        vault.deposit(address(t1), 990e18);
        vault.addLiquidityInternal(x, y, 990e18, 990e18, 0, 0, block.timestamp);
        vm.stopPrank();
    }

    function test_walletAddFeeOnTransferCreditsUnpairedExcess() public {
        (FeeOnTransferToken fot, address x, address y, bytes32 id) = _fotPool();
        uint256 supply = vault.totalSupply(uint256(id));
        deal(address(fot), bob, 100e18);
        deal(address(t1), bob, 100e18);
        vm.startPrank(bob);
        fot.approve(address(vault), type(uint256).max);
        t1.approve(address(vault), type(uint256).max);
        // fot side arrives as 99e18, so only 99e18 of t1 is paired and 1e18 is unpaired
        vm.expectEmit(true, true, true, true);
        emit Transfer(bob, address(0), bob, _id(t1), 1e18);
        (uint256 a0, uint256 a1, uint256 shares) = vault.addLiquidity(x, y, 100e18, 100e18, 0, 0, block.timestamp);
        assertEq(a0, 99e18);
        assertEq(a1, 99e18);
        assertEq(shares, 99e18 * supply / 990e18);
        (uint112 r0, uint112 r1,) = vault.pools(id);
        assertEq(r0, 990e18 + 99e18);
        assertEq(r1, 990e18 + 99e18);
        assertEq(vault.balanceOf(bob, _id(t1)), 1e18);
        assertEq(vault.balanceOf(bob, _id(fot)), 0);
        assertEq(t1.balanceOf(bob), 0);
        // the vault holds exactly what the pools and balances owe
        assertEq(t1.balanceOf(address(vault)), 990e18 + 99e18 + 1e18);

        // leaving costs nothing beyond rounding: wallet (redeemed) + internal t1 covers what was paid
        vault.removeLiquidity(x, y, shares, 0, 0, block.timestamp);
        vm.stopPrank();
        assertGe(t1.balanceOf(bob) + vault.balanceOf(bob, _id(t1)), 100e18 - 1);
    }

    function test_walletAddMinsCheckedOnPairedAmounts() public {
        (FeeOnTransferToken fot, address x, address y,) = _fotPool();
        deal(address(fot), bob, 100e18);
        deal(address(t1), bob, 100e18);
        vm.startPrank(bob);
        fot.approve(address(vault), type(uint256).max);
        t1.approve(address(vault), type(uint256).max);
        bool fotIs0 = x == address(fot);
        // the pre-pull optimal amount is 100e18 on both sides, the paired one is 99e18
        vm.expectRevert(
            fotIs0 ? HuffSwapVault.InsufficientAmount0.selector : HuffSwapVault.InsufficientAmount1.selector
        );
        vault.addLiquidity(x, y, 100e18, 100e18, fotIs0 ? 99e18 + 1 : 0, fotIs0 ? 0 : 99e18 + 1, block.timestamp);
        vm.expectRevert(
            fotIs0 ? HuffSwapVault.InsufficientAmount1.selector : HuffSwapVault.InsufficientAmount0.selector
        );
        vault.addLiquidity(x, y, 100e18, 100e18, fotIs0 ? 0 : 99e18 + 1, fotIs0 ? 99e18 + 1 : 0, block.timestamp);
        // the paired amount itself passes
        vault.addLiquidity(x, y, 100e18, 100e18, 99e18, 99e18, block.timestamp);
        vm.stopPrank();
    }

    function test_walletAddNormalTokensCreditNoExcess() public {
        _add(alice, 1000e18, 2000e18);
        _fund(bob, t0, 30e18);
        _fund(bob, t1, 20e18);
        vm.recordLogs();
        vm.prank(bob);
        vault.addLiquidity(address(t0), address(t1), 30e18, 20e18, 0, 0, block.timestamp);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(vault.balanceOf(bob, _id(t0)), 0);
        assertEq(vault.balanceOf(bob, _id(t1)), 0);
        assertEq(t0.balanceOf(bob), 20e18);
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter == address(vault) && logs[i].topics[0] == Transfer.selector) {
                assertEq(uint256(logs[i].topics[3]), sid);
            }
        }
    }

    function test_walletAddMatchesInternalAddOnIdenticalPool() public {
        uint256[3] memory wallet;
        uint256[3] memory internal_;
        uint256 snap = VmState(address(vm)).snapshotState();
        _add(alice, 1000e18, 2000e18);
        _fund(bob, t0, 30e18);
        _fund(bob, t1, 20e18);
        vm.prank(bob);
        (wallet[0], wallet[1], wallet[2]) =
            vault.addLiquidity(address(t0), address(t1), 30e18, 20e18, 0, 0, block.timestamp);
        (uint112 w0, uint112 w1,) = vault.pools(pid);
        VmState(address(vm)).revertToState(snap);
        _add(alice, 1000e18, 2000e18);
        _deposit(bob, t0, 30e18);
        _deposit(bob, t1, 20e18);
        vm.prank(bob);
        (internal_[0], internal_[1], internal_[2]) =
            vault.addLiquidityInternal(address(t0), address(t1), 30e18, 20e18, 0, 0, block.timestamp);
        (uint112 i0, uint112 i1,) = vault.pools(pid);
        assertEq(wallet[0], internal_[0]);
        assertEq(wallet[1], internal_[1]);
        assertEq(wallet[2], internal_[2]);
        assertEq(w0, i0);
        assertEq(w1, i1);
    }

    function test_walletAddMinsAndDeadline() public {
        _add(alice, 1000e18, 2000e18);
        _fund(bob, t0, 10e18);
        _fund(bob, t1, 30e18);
        vm.startPrank(bob);
        vm.expectRevert(HuffSwapVault.InsufficientAmount1.selector);
        vault.addLiquidity(address(t0), address(t1), 10e18, 30e18, 0, 25e18, block.timestamp);
        vm.expectRevert(HuffSwapVault.InsufficientAmount0.selector);
        vault.addLiquidity(address(t0), address(t1), 10e18, 30e18, 11e18, 0, block.timestamp);
        vm.warp(100);
        vm.expectRevert(HuffSwapVault.Expired.selector);
        vault.addLiquidity(address(t0), address(t1), 1, 1, 0, 0, 99);
        vm.expectRevert(HuffSwapVault.UnsortedTokens.selector);
        vault.addLiquidity(address(t1), address(t0), 1, 1, 0, 0, block.timestamp);
        vm.stopPrank();
        assertEq(t0.balanceOf(bob), 10e18);
    }

    function test_walletAddWithoutAllowanceReverts() public {
        deal(address(t0), alice, 1e18);
        deal(address(t1), alice, 1e18);
        vm.prank(alice);
        vm.expectRevert();
        vault.addLiquidity(address(t0), address(t1), 1e18, 1e18, 0, 0, block.timestamp);
    }

    function test_walletRemoveSendsTokensToWalletAndLeavesInternalAtZero() public {
        _fund(alice, t0, 1000e18);
        _fund(alice, t1, 2000e18);
        vm.prank(alice);
        (,, uint256 shares) = vault.addLiquidity(address(t0), address(t1), 1000e18, 2000e18, 0, 0, block.timestamp);
        uint256 supply = vault.totalSupply(sid);
        uint256 burn = shares / 2;
        vm.expectEmit(true, true, false, true);
        emit Burn(pid, alice, burn * 1000e18 / supply, burn * 2000e18 / supply, burn);
        vm.prank(alice);
        (uint256 a0, uint256 a1) = vault.removeLiquidity(address(t0), address(t1), burn, 0, 0, block.timestamp);
        assertEq(a0, burn * 1000e18 / supply);
        assertEq(a1, burn * 2000e18 / supply);
        assertEq(t0.balanceOf(alice), a0);
        assertEq(t1.balanceOf(alice), a1);
        assertEq(vault.balanceOf(alice, _id(t0)), 0);
        assertEq(vault.balanceOf(alice, _id(t1)), 0);
        assertEq(vault.balanceOf(alice, sid), shares - burn);
        assertEq(t0.balanceOf(address(vault)), 1000e18 - a0);
        (uint112 r0, uint112 r1,) = vault.pools(pid);
        assertEq(r0, 1000e18 - a0);
        assertEq(r1, 2000e18 - a1);
    }

    function test_walletRemoveMinsAndDeadline() public {
        uint256 shares = _add(alice, 1000e18, 2000e18);
        vm.startPrank(alice);
        vm.expectRevert(HuffSwapVault.InsufficientAmount0.selector);
        vault.removeLiquidity(address(t0), address(t1), shares, 1000e18, 0, block.timestamp);
        vm.expectRevert(HuffSwapVault.InsufficientAmount1.selector);
        vault.removeLiquidity(address(t0), address(t1), shares, 0, 2000e18, block.timestamp);
        vm.expectRevert(HuffSwapVault.InsufficientLiquidityBurned.selector);
        vault.removeLiquidity(address(t0), address(t1), 0, 0, 0, block.timestamp);
        vm.expectRevert(VaultLedger.InsufficientBalance.selector);
        vault.removeLiquidity(address(t0), address(t1), shares + 1, 0, 0, block.timestamp);
        vm.warp(100);
        vm.expectRevert(HuffSwapVault.Expired.selector);
        vault.removeLiquidity(address(t0), address(t1), 1, 0, 0, 99);
        vm.stopPrank();
    }

    function test_walletRemoveMatchesInternalRemove() public {
        uint256 shares = _add(alice, 1000e18, 2000e18);
        uint256 snap = VmState(address(vm)).snapshotState();
        vm.prank(alice);
        (uint256 w0, uint256 w1) = vault.removeLiquidity(address(t0), address(t1), shares, 0, 0, block.timestamp);
        VmState(address(vm)).revertToState(snap);
        vm.prank(alice);
        (uint256 i0, uint256 i1) =
            vault.removeLiquidityInternal(address(t0), address(t1), shares, 0, 0, block.timestamp);
        assertEq(w0, i0);
        assertEq(w1, i1);
    }

    function test_walletAddReentrancyBlocked() public {
        ReentrantToken rt = new ReentrantToken();
        rt.initialize("R", "R", 18);
        (address x, address y) = address(rt) < address(t1) ? (address(rt), address(t1)) : (address(t1), address(rt));
        deal(address(rt), alice, 1000e18);
        deal(address(t1), alice, 1000e18);
        vm.startPrank(alice);
        rt.approve(address(vault), type(uint256).max);
        t1.approve(address(vault), type(uint256).max);
        (,, uint256 shares) = vault.addLiquidity(x, y, 1000e18, 1000e18, 0, 0, block.timestamp);
        vm.stopPrank();
        rt.arm(address(vault), abi.encodeCall(vault.removeLiquidity, (x, y, 1, 0, 0, block.timestamp)));
        deal(address(rt), bob, 1e18);
        deal(address(t1), bob, 1e18);
        vm.startPrank(bob);
        rt.approve(address(vault), 1e18);
        t1.approve(address(vault), 1e18);
        vault.addLiquidity(x, y, 1e18, 1e18, 0, 0, block.timestamp);
        vm.stopPrank();
        assertTrue(rt.reentered());
        assertFalse(rt.reentrySucceeded());
        assertEq(bytes4(rt.reentryError()), VaultLedger.Reentrancy.selector);
        assertGt(shares, 0);
    }

    function test_walletRemoveReentrancyBlockedOnPush() public {
        PushReentrantToken rt = new PushReentrantToken();
        rt.initialize("R", "R", 18);
        (address x, address y) = address(rt) < address(t1) ? (address(rt), address(t1)) : (address(t1), address(rt));
        deal(address(rt), alice, 1000e18);
        deal(address(t1), alice, 1000e18);
        vm.startPrank(alice);
        rt.approve(address(vault), type(uint256).max);
        t1.approve(address(vault), type(uint256).max);
        (,, uint256 shares) = vault.addLiquidity(x, y, 1000e18, 1000e18, 0, 0, block.timestamp);
        rt.arm(address(vault), abi.encodeCall(vault.removeLiquidity, (x, y, 1, 0, 0, block.timestamp)));
        vault.removeLiquidity(x, y, shares, 0, 0, block.timestamp);
        vm.stopPrank();
        assertTrue(rt.reentered());
        assertFalse(rt.reentrySucceeded());
        assertEq(bytes4(rt.reentryError()), VaultLedger.Reentrancy.selector);
    }
}
