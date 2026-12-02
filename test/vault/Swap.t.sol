// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import {Test, Vm} from "forge-std/Test.sol";
import {MockERC20} from "forge-std/mocks/MockERC20.sol";

import {HuffSwapVault} from "src/vault/HuffSwapVault.sol";
import {VaultLedger} from "src/vault/VaultLedger.sol";
import {FeeOnTransferToken, FullFeeToken, ReentrantToken} from "./mocks.sol";

contract SwapTest is Test {
    HuffSwapVault vault;
    MockERC20 a;
    MockERC20 b;
    MockERC20 c;
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    event Swap(
        bytes32 indexed poolId,
        address indexed sender,
        uint256 amount0In,
        uint256 amount1In,
        uint256 amount0Out,
        uint256 amount1Out
    );

    /// The implementation under test: the Solidity reference here, the Huff port in the *Huff subclass.
    function _deployVault() internal virtual returns (HuffSwapVault) {
        return new HuffSwapVault();
    }

    function setUp() public {
        vault = _deployVault();
        a = _token("A");
        b = _token("B");
        c = _token("C");
    }

    function _token(string memory n) internal returns (MockERC20 t) {
        t = new MockERC20();
        t.initialize(n, n, 18);
    }

    function _sorted(MockERC20 x, MockERC20 y) internal pure returns (MockERC20, MockERC20) {
        return address(x) < address(y) ? (x, y) : (y, x);
    }

    function _deposit(address who, MockERC20 t, uint256 amount) internal {
        deal(address(t), who, amount);
        vm.startPrank(who);
        t.approve(address(vault), amount);
        vault.deposit(address(t), amount);
        vm.stopPrank();
    }

    function _seed(MockERC20 x, MockERC20 y, uint256 ax, uint256 ay) internal {
        (MockERC20 t0, MockERC20 t1) = _sorted(x, y);
        (uint256 a0, uint256 a1) = t0 == x ? (ax, ay) : (ay, ax);
        _deposit(bob, t0, a0);
        _deposit(bob, t1, a1);
        vm.prank(bob);
        vault.addLiquidityInternal(address(t0), address(t1), a0, a1, 0, 0, block.timestamp);
    }

    function _reserves(MockERC20 x, MockERC20 y) internal view returns (uint256 rx, uint256 ry) {
        (MockERC20 t0, MockERC20 t1) = _sorted(x, y);
        (uint112 r0, uint112 r1,) = vault.pools(vault.poolId(address(t0), address(t1)));
        (rx, ry) = t0 == x ? (r0, r1) : (r1, r0);
    }

    function _path(MockERC20 x, MockERC20 y) internal pure returns (address[] memory p) {
        p = new address[](2);
        p[0] = address(x);
        p[1] = address(y);
    }

    function _id(MockERC20 t) internal pure returns (uint256) {
        return uint256(uint160(address(t)));
    }

    function _out(uint256 amountIn, uint256 rIn, uint256 rOut) internal pure returns (uint256) {
        return amountIn * 997 * rOut / (rIn * 1000 + amountIn * 997);
    }

    function test_swapInternalMatchesV2Formula() public {
        _seed(a, b, 100e18, 50e18);
        _deposit(alice, a, 3e18);
        uint256 expected = _out(3e18, 100e18, 50e18);

        vm.recordLogs();
        vm.prank(alice);
        uint256 out = vault.swapInternal(_path(a, b), 3e18, 0, block.timestamp);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(out, expected);
        assertEq(vault.balanceOf(alice, _id(a)), 0);
        assertEq(vault.balanceOf(alice, _id(b)), expected);
        (uint256 ra, uint256 rb) = _reserves(a, b);
        assertEq(ra, 103e18);
        assertEq(rb, 50e18 - expected);
        // only Swap + Sync: no ERC-6909 or ERC-20 Transfer
        assertEq(logs.length, 2);
        assertEq(logs[0].topics[0], HuffSwapVault.Sync.selector);
        assertEq(logs[1].topics[0], HuffSwapVault.Swap.selector);
    }

    function test_swapEmitsSwapEvent() public {
        _seed(a, b, 100e18, 50e18);
        _deposit(alice, a, 1e18);
        (MockERC20 t0,) = _sorted(a, b);
        uint256 expected = _out(1e18, 100e18, 50e18);
        bytes32 pid = vault.poolId(address(_min(a, b)), address(_max(a, b)));
        vm.expectEmit(true, true, false, true);
        if (t0 == a) emit Swap(pid, alice, 1e18, 0, 0, expected);
        else emit Swap(pid, alice, 0, 1e18, expected, 0);
        vm.prank(alice);
        vault.swapInternal(_path(a, b), 1e18, 0, block.timestamp);
    }

    function test_swapEmitsSwapEventReverseDirection() public {
        _seed(a, b, 100e18, 50e18);
        _deposit(alice, b, 1e18);
        (MockERC20 t0,) = _sorted(a, b);
        uint256 expected = _out(1e18, 50e18, 100e18);
        bytes32 pid = vault.poolId(address(_min(a, b)), address(_max(a, b)));
        vm.expectEmit(true, true, false, true);
        if (t0 == b) emit Swap(pid, alice, 1e18, 0, 0, expected);
        else emit Swap(pid, alice, 0, 1e18, expected, 0);
        vm.prank(alice);
        vault.swapInternal(_path(b, a), 1e18, 0, block.timestamp);
    }

    function test_swapZeroAmountReverts() public {
        _seed(a, b, 100e18, 50e18);
        vm.prank(alice);
        vm.expectRevert(VaultLedger.InsufficientInputAmount.selector);
        vault.swapInternal(_path(a, b), 0, 0, block.timestamp);
    }

    function test_swapAmountAboveUint112Reverts() public {
        _seed(a, b, 100e18, 50e18);
        uint256 big = uint256(type(uint112).max) + 1;
        _deposit(alice, a, big);
        vm.prank(alice);
        vm.expectRevert(HuffSwapVault.Overflow.selector);
        vault.swapInternal(_path(a, b), big, 0, block.timestamp);
    }

    function test_swapExactInFullFeeTokenReverts() public {
        FullFeeToken f = new FullFeeToken();
        f.initialize("F", "F", 18);
        deal(address(f), alice, 1e18);
        vm.startPrank(alice);
        f.approve(address(vault), 1e18);
        vm.expectRevert(VaultLedger.InsufficientInputAmount.selector);
        vault.swapExactIn(_path(MockERC20(address(f)), b), 1e18, 0, alice, block.timestamp);
        vm.stopPrank();
    }

    function test_swapExactInToVaultReverts() public {
        _seed(a, b, 100e18, 50e18);
        deal(address(a), alice, 1e18);
        vm.startPrank(alice);
        a.approve(address(vault), 1e18);
        vm.expectRevert(VaultLedger.InvalidReceiver.selector);
        vault.swapExactIn(_path(a, b), 1e18, 0, address(vault), block.timestamp);
        vm.stopPrank();
    }

    function _min(MockERC20 x, MockERC20 y) internal pure returns (MockERC20 r) {
        (r,) = _sorted(x, y);
    }

    function _max(MockERC20 x, MockERC20 y) internal pure returns (MockERC20 r) {
        (, r) = _sorted(x, y);
    }

    function test_multiHopInternal() public {
        _seed(a, b, 100e18, 100e18);
        _seed(b, c, 100e18, 100e18);
        _deposit(alice, a, 1e18);
        uint256 mid = _out(1e18, 100e18, 100e18);
        uint256 expected = _out(mid, 100e18, 100e18);
        address[] memory p = new address[](3);
        p[0] = address(a);
        p[1] = address(b);
        p[2] = address(c);
        vm.prank(alice);
        uint256 out = vault.swapInternal(p, 1e18, 0, block.timestamp);
        assertEq(out, expected);
        assertEq(vault.balanceOf(alice, _id(c)), expected);
        assertEq(vault.balanceOf(alice, _id(b)), 0);
    }

    function test_roundTripSamePool() public {
        _seed(a, b, 100e18, 100e18);
        _deposit(alice, a, 1e18);
        uint256 mid = _out(1e18, 100e18, 100e18);
        uint256 expected = _out(mid, 100e18 - mid, 101e18);
        address[] memory p = new address[](3);
        p[0] = address(a);
        p[1] = address(b);
        p[2] = address(a);
        vm.prank(alice);
        uint256 out = vault.swapInternal(p, 1e18, 0, block.timestamp);
        assertEq(out, expected);
        assertLt(out, 1e18);
    }

    function test_invalidPathReverts() public {
        address[] memory p = new address[](1);
        p[0] = address(a);
        vm.expectRevert(HuffSwapVault.InvalidPath.selector);
        vault.swapInternal(p, 1, 0, block.timestamp);
        vm.expectRevert(HuffSwapVault.InvalidPath.selector);
        vault.swapExactIn(p, 1, 0, alice, block.timestamp);
    }

    function test_minOutReverts() public {
        _seed(a, b, 100e18, 50e18);
        _deposit(alice, a, 1e18);
        uint256 expected = _out(1e18, 100e18, 50e18);
        vm.prank(alice);
        vm.expectRevert(HuffSwapVault.InsufficientOutputAmount.selector);
        vault.swapInternal(_path(a, b), 1e18, expected + 1, block.timestamp);
    }

    function test_expiredReverts() public {
        vm.expectRevert(HuffSwapVault.Expired.selector);
        vault.swapInternal(_path(a, b), 1, 0, block.timestamp - 1);
        vm.expectRevert(HuffSwapVault.Expired.selector);
        vault.swapExactIn(_path(a, b), 1, 0, alice, block.timestamp - 1);
    }

    function test_noPoolReverts() public {
        _deposit(alice, a, 1e18);
        vm.prank(alice);
        vm.expectRevert(HuffSwapVault.InsufficientLiquidity.selector);
        vault.swapInternal(_path(a, b), 1e18, 0, block.timestamp);
    }

    function test_swapInternalWithoutBalanceReverts() public {
        _seed(a, b, 100e18, 50e18);
        vm.prank(alice);
        vm.expectRevert(VaultLedger.InsufficientBalance.selector);
        vault.swapInternal(_path(a, b), 1e18, 0, block.timestamp);
    }

    function test_swapExactInPullsAndPushes() public {
        _seed(a, b, 100e18, 50e18);
        deal(address(a), alice, 2e18);
        vm.startPrank(alice);
        a.approve(address(vault), 2e18);
        uint256 out = vault.swapExactIn(_path(a, b), 2e18, 0, bob, block.timestamp);
        vm.stopPrank();
        assertEq(out, _out(2e18, 100e18, 50e18));
        assertEq(b.balanceOf(bob), out);
        assertEq(a.balanceOf(alice), 0);
        assertEq(vault.balanceOf(alice, _id(a)), 0);
        assertEq(vault.balanceOf(alice, _id(b)), 0);
        assertEq(a.balanceOf(address(vault)), 102e18);
    }

    function test_swapExactInFeeOnTransferUsesReceived() public {
        FeeOnTransferToken fot = new FeeOnTransferToken();
        fot.initialize("F", "F", 18);
        // the seeding deposit loses 1%: only 99e18 is credited and pooled
        _deposit(bob, MockERC20(address(fot)), 100e18);
        _deposit(bob, b, 50e18);
        (address t0, address t1) = address(fot) < address(b) ? (address(fot), address(b)) : (address(b), address(fot));
        (uint256 a0, uint256 a1) = t0 == address(fot) ? (99e18, 50e18) : (50e18, 99e18);
        vm.prank(bob);
        vault.addLiquidityInternal(t0, t1, a0, a1, 0, 0, block.timestamp);
        (uint256 rf, uint256 rb) = _reserves(MockERC20(address(fot)), b);
        assertEq(rf, 99e18);
        deal(address(fot), alice, 10e18);
        vm.startPrank(alice);
        fot.approve(address(vault), 10e18);
        uint256 out = vault.swapExactIn(_path(MockERC20(address(fot)), b), 10e18, 0, alice, block.timestamp);
        vm.stopPrank();
        assertEq(out, _out(9.9e18, rf, rb));
        assertEq(b.balanceOf(alice), out);
    }

    function test_reentrantSwapExactInBlocked() public {
        ReentrantToken rt = new ReentrantToken();
        rt.initialize("R", "R", 18);
        _seed(MockERC20(address(rt)), b, 100e18, 50e18);
        deal(address(rt), alice, 1e18);
        rt.arm(
            address(vault),
            abi.encodeCall(vault.swapExactIn, (_path(MockERC20(address(rt)), b), 1, 0, alice, block.timestamp))
        );
        vm.startPrank(alice);
        rt.approve(address(vault), 1e18);
        vault.swapExactIn(_path(MockERC20(address(rt)), b), 1e18, 0, alice, block.timestamp);
        vm.stopPrank();
        assertTrue(rt.reentered());
        assertFalse(rt.reentrySucceeded());
        assertEq(bytes4(rt.reentryError()), VaultLedger.Reentrancy.selector);
    }
    // ------------------------------------------------------------ mixed variants

    function _fundWallet(address who, MockERC20 t, uint256 amount) internal {
        deal(address(t), who, amount);
        vm.prank(who);
        t.approve(address(vault), amount);
    }

    function test_swapToInternalPullsWalletCreditsInternal() public {
        _seed(a, b, 100e18, 50e18);
        _fundWallet(alice, a, 3e18);
        uint256 expected = _out(3e18, 100e18, 50e18);
        vm.recordLogs();
        vm.prank(alice);
        uint256 out = vault.swapToInternal(_path(a, b), 3e18, 0, block.timestamp);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(out, expected);
        assertEq(a.balanceOf(alice), 0);
        assertEq(vault.balanceOf(alice, _id(a)), 0);
        assertEq(vault.balanceOf(alice, _id(b)), expected);
        assertEq(b.balanceOf(alice), 0);
        (uint256 ra, uint256 rb) = _reserves(a, b);
        assertEq(ra, 103e18);
        assertEq(rb, 50e18 - expected);
        // the ERC-20 Transfer of the pull comes from the token, the vault emits only Swap + Sync
        uint256 vaultLogs;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter == address(vault)) vaultLogs++;
        }
        assertEq(vaultLogs, 2);
    }

    function test_swapToInternalFeeOnTransferUsesReceived() public {
        FeeOnTransferToken fot = new FeeOnTransferToken();
        fot.initialize("F", "F", 18);
        MockERC20 f = MockERC20(address(fot));
        // the seeding deposit loses 1%: 99e18 is credited and pooled
        _deposit(bob, f, 100e18);
        _deposit(bob, b, 50e18);
        (address t0, address t1) = address(f) < address(b) ? (address(f), address(b)) : (address(b), address(f));
        (uint256 s0, uint256 s1) = t0 == address(f) ? (99e18, 50e18) : (50e18, 99e18);
        vm.prank(bob);
        vault.addLiquidityInternal(t0, t1, s0, s1, 0, 0, block.timestamp);
        (uint256 rf, uint256 rb) = _reserves(f, b);
        assertEq(rf, 99e18);
        _fundWallet(alice, f, 10e18);
        vm.prank(alice);
        uint256 out = vault.swapToInternal(_path(f, b), 10e18, 0, block.timestamp);
        assertEq(out, _out(9.9e18, rf, rb));
        assertEq(vault.balanceOf(alice, _id(b)), out);
    }

    function test_swapToInternalErrors() public {
        _seed(a, b, 100e18, 50e18);
        _fundWallet(alice, a, 1e18);
        uint256 expected = _out(1e18, 100e18, 50e18);
        vm.startPrank(alice);
        vm.expectRevert(HuffSwapVault.InsufficientOutputAmount.selector);
        vault.swapToInternal(_path(a, b), 1e18, expected + 1, block.timestamp);
        vm.expectRevert(HuffSwapVault.Expired.selector);
        vault.swapToInternal(_path(a, b), 1e18, 0, block.timestamp - 1);
        address[] memory p = new address[](1);
        p[0] = address(a);
        vm.expectRevert(HuffSwapVault.InvalidPath.selector);
        vault.swapToInternal(p, 1e18, 0, block.timestamp);
        vm.stopPrank();
        FullFeeToken f = new FullFeeToken();
        f.initialize("X", "X", 18);
        deal(address(f), alice, 1e18);
        vm.startPrank(alice);
        f.approve(address(vault), 1e18);
        vm.expectRevert(VaultLedger.InsufficientInputAmount.selector);
        vault.swapToInternal(_path(MockERC20(address(f)), b), 1e18, 0, block.timestamp);
        vm.stopPrank();
    }

    function test_swapFromInternalDebitsInternalPushesToWallet() public {
        _seed(a, b, 100e18, 50e18);
        _deposit(alice, a, 2e18);
        vm.prank(alice);
        uint256 out = vault.swapFromInternal(_path(a, b), 2e18, 0, bob, block.timestamp);
        assertEq(out, _out(2e18, 100e18, 50e18));
        assertEq(vault.balanceOf(alice, _id(a)), 0);
        assertEq(vault.balanceOf(alice, _id(b)), 0);
        assertEq(vault.balanceOf(bob, _id(b)), 0);
        assertEq(b.balanceOf(bob), out);
        assertEq(a.balanceOf(address(vault)), 102e18);
    }

    function test_swapFromInternalErrors() public {
        _seed(a, b, 100e18, 50e18);
        _deposit(alice, a, 1e18);
        uint256 expected = _out(1e18, 100e18, 50e18);
        vm.startPrank(alice);
        vm.expectRevert(VaultLedger.InvalidReceiver.selector);
        vault.swapFromInternal(_path(a, b), 1e18, 0, address(vault), block.timestamp);
        vm.expectRevert(VaultLedger.InsufficientBalance.selector);
        vault.swapFromInternal(_path(a, b), 1e18 + 1, 0, alice, block.timestamp);
        vm.expectRevert(HuffSwapVault.InsufficientOutputAmount.selector);
        vault.swapFromInternal(_path(a, b), 1e18, expected + 1, alice, block.timestamp);
        vm.expectRevert(HuffSwapVault.Expired.selector);
        vault.swapFromInternal(_path(a, b), 1e18, 0, alice, block.timestamp - 1);
        address[] memory p = new address[](1);
        p[0] = address(a);
        vm.expectRevert(HuffSwapVault.InvalidPath.selector);
        vault.swapFromInternal(p, 1e18, 0, alice, block.timestamp);
        vm.stopPrank();
    }

    function test_multiHopToAndFromInternal() public {
        _seed(a, b, 100e18, 100e18);
        _seed(b, c, 100e18, 100e18);
        address[] memory p = new address[](3);
        p[0] = address(a);
        p[1] = address(b);
        p[2] = address(c);
        uint256 mid = _out(1e18, 100e18, 100e18);
        uint256 expected = _out(mid, 100e18, 100e18);

        _fundWallet(alice, a, 1e18);
        vm.prank(alice);
        uint256 out = vault.swapToInternal(p, 1e18, 0, block.timestamp);
        assertEq(out, expected);
        assertEq(vault.balanceOf(alice, _id(c)), expected);
        assertEq(vault.balanceOf(alice, _id(b)), 0);
        assertEq(a.balanceOf(alice), 0);

        // back through the pools from the internal balance, out to the wallet
        address[] memory q = new address[](3);
        q[0] = address(c);
        q[1] = address(b);
        q[2] = address(a);
        vm.prank(alice);
        uint256 back = vault.swapFromInternal(q, expected, 0, alice, block.timestamp);
        assertEq(vault.balanceOf(alice, _id(c)), 0);
        assertEq(a.balanceOf(alice), back);
        // reserves after the forward trip: a/b = (101, 100 - mid), b/c = (100 + mid, 100 - expected)
        uint256 mid2 = _out(expected, 100e18 - expected, 100e18 + mid);
        assertEq(back, _out(mid2, 100e18 - mid, 101e18));
    }
}
