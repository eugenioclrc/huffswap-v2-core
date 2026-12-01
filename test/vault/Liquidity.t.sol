// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import {Test} from "forge-std/Test.sol";
import {MockERC20} from "forge-std/mocks/MockERC20.sol";

import {HuffSwapVault} from "src/vault/HuffSwapVault.sol";
import {VaultLedger} from "src/vault/VaultLedger.sol";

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

    function setUp() public {
        vault = new HuffSwapVault();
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
        (,, shares) = vault.addLiquidity(address(t0), address(t1), a0, a1, 0, 0, block.timestamp);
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
            vault.addLiquidity(address(t0), address(t1), 1004, 1000, 0, 0, block.timestamp);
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
        vault.addLiquidity(address(t0), address(t1), 1e18, 1e18, 0, 0, block.timestamp);

        vm.expectEmit(true, true, true, true);
        emit Transfer(alice, alice, address(0), sid, shares);
        vm.prank(alice);
        vault.removeLiquidity(address(t0), address(t1), shares, 0, 0, block.timestamp);
    }

    function test_firstMintTooSmallReverts() public {
        _deposit(alice, t0, 1000);
        _deposit(alice, t1, 1000);
        vm.prank(alice);
        vm.expectRevert(HuffSwapVault.InsufficientLiquidityMinted.selector);
        vault.addLiquidity(address(t0), address(t1), 1000, 1000, 0, 0, block.timestamp);
    }

    function test_addUsesOptimalAmounts() public {
        _add(alice, 1000e18, 2000e18);
        _deposit(bob, t0, 10e18);
        _deposit(bob, t1, 30e18);
        vm.prank(bob);
        (uint256 a0, uint256 a1, uint256 shares) =
            vault.addLiquidity(address(t0), address(t1), 10e18, 30e18, 0, 0, block.timestamp);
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
        (uint256 a0, uint256 a1,) = vault.addLiquidity(address(t0), address(t1), 30e18, 20e18, 0, 0, block.timestamp);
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
        vault.addLiquidity(address(t0), address(t1), 10e18, 30e18, 0, 25e18, block.timestamp);

        deal(address(t0), bob, 0);
        _deposit(bob, t0, 30e18);
        _deposit(bob, t1, 20e18);
        vm.prank(bob);
        vm.expectRevert(HuffSwapVault.InsufficientAmount0.selector);
        vault.addLiquidity(address(t0), address(t1), 30e18, 20e18, 15e18, 0, block.timestamp);
    }

    function test_expiredReverts() public {
        vm.warp(100);
        vm.expectRevert(HuffSwapVault.Expired.selector);
        vault.addLiquidity(address(t0), address(t1), 1, 1, 0, 0, 99);
        vm.expectRevert(HuffSwapVault.Expired.selector);
        vault.removeLiquidity(address(t0), address(t1), 1, 0, 0, 99);
    }

    function test_unsortedReverts() public {
        vm.expectRevert(HuffSwapVault.UnsortedTokens.selector);
        vault.addLiquidity(address(t1), address(t0), 1, 1, 0, 0, block.timestamp);
        vm.expectRevert(HuffSwapVault.UnsortedTokens.selector);
        vault.addLiquidity(address(t0), address(t0), 1, 1, 0, 0, block.timestamp);
        vm.expectRevert(HuffSwapVault.UnsortedTokens.selector);
        vault.addLiquidity(address(0), address(t0), 1, 1, 0, 0, block.timestamp);
        vm.expectRevert(HuffSwapVault.UnsortedTokens.selector);
        vault.removeLiquidity(address(t1), address(t0), 1, 0, 0, block.timestamp);
    }

    function test_removeReturnsProportional() public {
        uint256 shares = _add(alice, 1000e18, 2000e18);
        uint256 supply = vault.totalSupply(sid);
        uint256 burn = shares / 2;
        vm.expectEmit(true, true, false, true);
        emit Burn(pid, alice, burn * 1000e18 / supply, burn * 2000e18 / supply, burn);
        vm.prank(alice);
        (uint256 a0, uint256 a1) = vault.removeLiquidity(address(t0), address(t1), burn, 0, 0, block.timestamp);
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
        vault.removeLiquidity(address(t0), address(t1), shares, 1000e18, 0, block.timestamp);
        vm.expectRevert(HuffSwapVault.InsufficientAmount1.selector);
        vault.removeLiquidity(address(t0), address(t1), shares, 0, 2000e18, block.timestamp);
        vm.expectRevert(HuffSwapVault.InsufficientLiquidityBurned.selector);
        vault.removeLiquidity(address(t0), address(t1), 0, 0, 0, block.timestamp);
        vm.expectRevert(VaultLedger.InsufficientBalance.selector);
        vault.removeLiquidity(address(t0), address(t1), shares + 1, 0, 0, block.timestamp);
        vm.stopPrank();
    }

    function test_sharesAreTransferable() public {
        uint256 shares = _add(alice, 1000e18, 2000e18);
        vm.prank(alice);
        vault.transfer(bob, sid, shares / 2);
        vm.prank(bob);
        (uint256 a0, uint256 a1) = vault.removeLiquidity(address(t0), address(t1), shares / 2, 0, 0, block.timestamp);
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
        vault.addLiquidity(address(t0), address(t1), big, 2 ** 100, 0, 0, block.timestamp);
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
        vault.addLiquidity(address(t0), address(t1), big, big, 0, 0, block.timestamp);
        assertEq(vault.balanceOf(bob, _id(t0)), big);
    }

    function test_removeFromEmptyPoolReverts() public {
        vm.prank(alice);
        vm.expectRevert(HuffSwapVault.InsufficientLiquidityBurned.selector);
        vault.removeLiquidity(address(t0), address(t1), 1, 0, 0, block.timestamp);
    }

    function test_addDesiredAboveUint112Reverts() public {
        uint256 big = uint256(type(uint112).max) + 1;
        _deposit(alice, t0, big);
        _deposit(alice, t1, big);
        vm.startPrank(alice);
        vm.expectRevert(HuffSwapVault.Overflow.selector);
        vault.addLiquidity(address(t0), address(t1), big, 1e18, 0, 0, block.timestamp);
        vm.expectRevert(HuffSwapVault.Overflow.selector);
        vault.addLiquidity(address(t0), address(t1), 1e18, big, 0, 0, block.timestamp);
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
}
