// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import {Test} from "forge-std/Test.sol";
import {MockERC20} from "forge-std/mocks/MockERC20.sol";
import {HuffSwapVault} from "src/vault/HuffSwapVault.sol";
import {IVault} from "./IVault.sol";
import {deployVault} from "../Deploy.sol";
import {LiquidityTest} from "./Liquidity.t.sol";
import {VaultEquivalence} from "./HuffVault.t.sol";
import {FeeOnTransferToken, ExtraInflowToken, FailingPushToken} from "./mocks.sol";

/// The whole Liquidity suite on the Huff port.
contract LiquidityTestHuff is LiquidityTest {
    function _deployVault() internal override returns (HuffSwapVault) {
        return HuffSwapVault(deployVault(vm));
    }
}

/// addLiquidity / removeLiquidity (wallet and internal) on both implementations: same return or revert data,
/// same logs, same views afterwards.
contract HuffVaultLiquidityTest is VaultEquivalence {
    MockERC20 t0;
    MockERC20 t1;
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    function setUp() public {
        _setUpVaults();
        (t0, t1) = _plainPair();
    }

    // ---- helpers

    function _token() internal returns (MockERC20 t) {
        t = new MockERC20();
        t.initialize("T", "T", 18);
    }

    function _plainPair() internal returns (MockERC20 lo, MockERC20 hi) {
        MockERC20 a = _token();
        MockERC20 b = _token();
        (lo, hi) = address(a) < address(b) ? (a, b) : (b, a);
    }

    /// A fee-on-transfer token and a plain one, with the fee token as token0 or token1.
    function _feePair(bool feeIsToken0) internal returns (MockERC20 lo, MockERC20 hi) {
        while (true) {
            FeeOnTransferToken f = new FeeOnTransferToken();
            f.initialize("F", "F", 18);
            MockERC20 n = _token();
            if ((address(f) < address(n)) == feeIsToken0) {
                return feeIsToken0 ? (MockERC20(address(f)), n) : (n, MockERC20(address(f)));
            }
        }
    }

    function _pid(MockERC20 a, MockERC20 b) internal view returns (bytes32) {
        return sol.poolId(address(a), address(b));
    }

    function _id(MockERC20 t) internal pure returns (uint256) {
        return uint256(uint160(address(t)));
    }

    function _addW(address who, MockERC20 a, MockERC20 b, uint256 d0, uint256 d1, uint256 m0, uint256 m1)
        internal
        returns (bytes memory ret)
    {
        ret = _same(
            who, abi.encodeCall(IVault.addLiquidity, (address(a), address(b), d0, d1, m0, m1, block.timestamp))
        );
        _views(a, b);
    }

    function _addI(address who, MockERC20 a, MockERC20 b, uint256 d0, uint256 d1, uint256 m0, uint256 m1)
        internal
        returns (bytes memory ret)
    {
        ret = _same(
            who, abi.encodeCall(IVault.addLiquidityInternal, (address(a), address(b), d0, d1, m0, m1, block.timestamp))
        );
        _views(a, b);
    }

    function _remW(address who, MockERC20 a, MockERC20 b, uint256 shares, uint256 m0, uint256 m1)
        internal
        returns (bytes memory ret)
    {
        ret = _same(
            who, abi.encodeCall(IVault.removeLiquidity, (address(a), address(b), shares, m0, m1, block.timestamp))
        );
        _views(a, b);
    }

    function _remI(address who, MockERC20 a, MockERC20 b, uint256 shares, uint256 m0, uint256 m1)
        internal
        returns (bytes memory ret)
    {
        ret = _same(
            who,
            abi.encodeCall(IVault.removeLiquidityInternal, (address(a), address(b), shares, m0, m1, block.timestamp))
        );
        _views(a, b);
    }

    /// Internal balances for both vaults (and the wallet allowance), so the internal variants can run.
    function _deposit(address who, MockERC20 t, uint256 amount) internal {
        _fund(address(t), who, amount);
        _same(who, abi.encodeCall(IVault.deposit, (address(t), amount)));
    }

    function _walletFunds(address who, MockERC20 a, MockERC20 b, uint256 a0, uint256 a1) internal {
        _fund(address(a), who, a0);
        _fund(address(b), who, a1);
    }

    /// pools, oracles, totalSupply and the relevant balances agree between both vaults.
    function _views(MockERC20 a, MockERC20 b) internal view {
        bytes32 pid = _pid(a, b);
        _poolViews(pid);
        _balanceViews(a, b, pid);
    }

    function _poolViews(bytes32 pid) internal view {
        (uint112 s0, uint112 s1, uint32 st) = sol.pools(pid);
        (uint112 h0, uint112 h1, uint32 ht) = huff.pools(pid);
        assertEq(h0, s0, "reserve0");
        assertEq(h1, s1, "reserve1");
        assertEq(ht, st, "timestamp");
        (uint256 sp0, uint256 sp1) = sol.oracles(pid);
        (uint256 hp0, uint256 hp1) = huff.oracles(pid);
        assertEq(hp0, sp0, "price0");
        assertEq(hp1, sp1, "price1");
        assertEq(huff.totalSupply(uint256(pid)), sol.totalSupply(uint256(pid)), "supply");
    }

    function _balanceViews(MockERC20 a, MockERC20 b, bytes32 pid) internal view {
        address[6] memory who = [alice, bob, address(0), address(this), address(a), address(b)];
        for (uint256 i; i < 6; i++) {
            assertEq(huff.balanceOf(who[i], uint256(pid)), sol.balanceOf(who[i], uint256(pid)), "shares");
            assertEq(huff.balanceOf(who[i], _id(a)), sol.balanceOf(who[i], _id(a)), "bal0");
            assertEq(huff.balanceOf(who[i], _id(b)), sol.balanceOf(who[i], _id(b)), "bal1");
        }
        assertEq(a.balanceOf(address(huff)), a.balanceOf(address(sol)), "vault token0");
        assertEq(b.balanceOf(address(huff)), b.balanceOf(address(sol)), "vault token1");
    }

    // ---- first mint

    function test_firstMintWallet() public {
        _walletFunds(alice, t0, t1, 1004, 1000);
        (uint256 a0, uint256 a1, uint256 shares) = abi.decode(_addW(alice, t0, t1, 1004, 1000, 0, 0), (uint256, uint256, uint256));
        assertEq(a0, 1004);
        assertEq(a1, 1000);
        assertEq(shares, 1);
        assertEq(huff.balanceOf(address(0), uint256(_pid(t0, t1))), 1000);
        _views(t0, t1);
    }

    function test_firstMintInternal() public {
        _deposit(alice, t0, 1004);
        _deposit(alice, t1, 1000);
        (,, uint256 shares) = abi.decode(_addI(alice, t0, t1, 1004, 1000, 0, 0), (uint256, uint256, uint256));
        assertEq(shares, 1);
        _views(t0, t1);
    }

    function test_firstMintTooSmall() public {
        _walletFunds(alice, t0, t1, 2000, 2000);
        _addW(alice, t0, t1, 1000, 1000, 0, 0); // sqrt = 1000: not above MINIMUM_LIQUIDITY
        _addW(alice, t0, t1, 1, 1, 0, 0);
        _addW(alice, t0, t1, 0, 0, 0, 0);
        _deposit(alice, t0, 2000);
        _deposit(alice, t1, 2000);
        _addI(alice, t0, t1, 1000, 1000, 0, 0);
        _addI(alice, t0, t1, 0, 0, 0, 0);
        _views(t0, t1);
    }

    // ---- optimal amounts, mins, deadline, sorting, overflow

    function _seed(MockERC20 a, MockERC20 b) internal {
        _walletFunds(alice, a, b, 1000e18, 1000e18);
        _addW(alice, a, b, 100e18, 400e18, 0, 0);
    }

    function test_optimalAmountsBothBranches() public {
        _seed(t0, t1);
        _deposit(bob, t0, 500e18);
        _deposit(bob, t1, 500e18);
        _addI(bob, t0, t1, 10e18, 100e18, 0, 0); // token1 side limited by token0: 40e18
        _addI(bob, t0, t1, 100e18, 10e18, 0, 0); // token0 side limited by token1: 2.5e18
        _addI(bob, t0, t1, 7, 7, 0, 0); // rounding
        _addW(alice, t0, t1, 10e18, 100e18, 0, 0);
        _addW(alice, t0, t1, 100e18, 10e18, 0, 0);
        _addW(alice, t0, t1, 3, 100e18, 0, 0); // 3 * 4 = 12
        _addW(alice, t0, t1, 1, 1, 0, 0); // shares round to zero
        _views(t0, t1);
    }

    function test_mins() public {
        _seed(t0, t1);
        _walletFunds(bob, t0, t1, 500e18, 500e18);
        _deposit(bob, t0, 500e18);
        _deposit(bob, t1, 500e18);
        _addI(bob, t0, t1, 10e18, 100e18, 10e18 + 1, 0); // InsufficientAmount0
        _addI(bob, t0, t1, 10e18, 100e18, 0, 40e18 + 1); // InsufficientAmount1
        _addI(bob, t0, t1, 10e18, 100e18, 10e18, 40e18); // exact
        _addW(bob, t0, t1, 10e18, 100e18, 10e18 + 1, 0);
        _addW(bob, t0, t1, 10e18, 100e18, 0, 40e18 + 1);
        _addW(bob, t0, t1, 10e18, 100e18, 10e18, 40e18);
        _addW(bob, t0, t1, 100e18, 10e18, 25e17 + 1, 0); // second branch
        _addW(bob, t0, t1, 100e18, 10e18, 25e17, 10e18);
        _addW(bob, t0, t1, 1e18, 1e18, type(uint256).max, type(uint256).max); // both fail, amount0 first
        _views(t0, t1);
    }

    function test_deadline() public {
        _seed(t0, t1);
        vm.warp(1000);
        bytes memory a = abi.encodeCall(IVault.addLiquidity, (address(t0), address(t1), 1e18, 4e18, 0, 0, 999));
        _same(alice, a);
        a = abi.encodeCall(IVault.addLiquidityInternal, (address(t0), address(t1), 1e18, 4e18, 0, 0, 999));
        _same(alice, a);
        a = abi.encodeCall(IVault.removeLiquidity, (address(t0), address(t1), 1, 0, 0, 999));
        _same(alice, a);
        a = abi.encodeCall(IVault.removeLiquidityInternal, (address(t0), address(t1), 1, 0, 0, 999));
        _same(alice, a);
        // deadline == block.timestamp is on time
        a = abi.encodeCall(IVault.addLiquidity, (address(t0), address(t1), 1e18, 4e18, 0, 0, 1000));
        _same(alice, a);
        // the deadline is checked before the sorting and the overflow
        a = abi.encodeCall(IVault.addLiquidity, (address(t1), address(t0), type(uint256).max, 0, 0, 0, 999));
        _same(alice, a);
        _views(t0, t1);
    }

    function test_unsortedTokens() public {
        _seed(t0, t1);
        _addW(alice, t1, t0, 1e18, 1e18, 0, 0);
        _addW(alice, t0, t0, 1e18, 1e18, 0, 0);
        _addI(alice, t1, t0, 1e18, 1e18, 0, 0);
        _addI(alice, t0, t0, 1e18, 1e18, 0, 0);
        _same(alice, abi.encodeCall(IVault.addLiquidity, (address(0), address(t1), 1, 1, 0, 0, block.timestamp)));
        _same(alice, abi.encodeCall(IVault.addLiquidityInternal, (address(0), address(t1), 1, 1, 0, 0, block.timestamp)));
        _remW(alice, t1, t0, 1, 0, 0);
        _remI(alice, t0, t0, 1, 0, 0);
        _same(alice, abi.encodeCall(IVault.removeLiquidity, (address(0), address(t1), 1, 0, 0, block.timestamp)));
        _same(alice, abi.encodeCall(IVault.removeLiquidityInternal, (address(0), address(t1), 1, 0, 0, block.timestamp)));
        _views(t0, t1);
    }

    function test_overflowOnDesiredComesBeforeSorting() public {
        uint256 big = uint256(type(uint112).max) + 1;
        _addW(alice, t0, t1, big, 1, 0, 0);
        _addW(alice, t0, t1, 1, big, 0, 0);
        _addW(alice, t1, t0, big, 1, 0, 0); // unsorted too: Overflow wins
        _addI(alice, t0, t1, type(uint256).max, 1, 0, 0);
        _addI(alice, t1, t0, 1, big, 0, 0);
    }

    function test_overflowOnUpdate() public {
        uint256 max = type(uint112).max;
        _deposit(alice, t0, max);
        _deposit(alice, t1, max);
        _addI(alice, t0, t1, max, max, 0, 0); // fits exactly
        _deposit(bob, t0, 10);
        _deposit(bob, t1, 10);
        _addI(bob, t0, t1, 10, 10, 0, 0); // reserves would pass uint112
        _walletFunds(bob, t0, t1, 10, 10);
        _addW(bob, t0, t1, 10, 10, 0, 0);
        _views(t0, t1);
    }

    // ---- wallet pulls with odd tokens

    function _feeAddScenario(bool feeIsToken0) internal {
        (MockERC20 a, MockERC20 b) = _feePair(feeIsToken0);
        _walletFunds(alice, a, b, 1000e18, 1000e18);
        _addW(alice, a, b, 100e18, 100e18, 0, 0); // first mint: the received amounts are the pool
        _addW(alice, a, b, 10e18, 10e18, 0, 0); // the fee side shrinks, the other side's rest is credited
        _addW(alice, a, b, 10e18, 50e18, 0, 0);
        _addW(alice, a, b, 50e18, 10e18, 0, 0);
        _addW(alice, a, b, 10e18, 10e18, 10e18, 0); // min applies to the paired amounts after the pull
        _addW(alice, a, b, 10e18, 10e18, 0, 10e18);
        _addW(alice, a, b, 10e18, 10e18, 9e18, 9e18);
        _views(a, b);
        _remW(alice, a, b, 5e18, 0, 0);
        _remI(alice, a, b, 5e18, 0, 0);
        _views(a, b);
    }

    function test_walletFeeOnToken0() public {
        _feeAddScenario(true);
    }

    function test_walletFeeOnToken1() public {
        _feeAddScenario(false);
    }

    function test_walletExtraInflow() public {
        ExtraInflowToken x = new ExtraInflowToken();
        x.initialize("X", "X", 18);
        MockERC20 n = _token();
        (MockERC20 a, MockERC20 b) = address(x) < address(n) ? (MockERC20(address(x)), n) : (n, MockERC20(address(x)));
        _walletFunds(alice, a, b, 1000e18, 1000e18);
        _addW(alice, a, b, 100e18, 100e18, 0, 0);
        x.setExtra(5e18);
        _addW(alice, a, b, 10e18, 10e18, 0, 0);
        _views(a, b);
    }

    /// A first mint pairs nothing: the mins were checked on the desired amounts, not on what arrived.
    function test_firstMintWithFeeIgnoresMinsAfterPull() public {
        (MockERC20 a, MockERC20 b) = _feePair(true);
        _walletFunds(alice, a, b, 1000e18, 1000e18);
        _addW(alice, a, b, 100e18, 100e18, 100e18, 100e18);
        _views(a, b);
    }

    function test_walletTransferFailsAndEoaToken() public {
        _addW(alice, t0, t1, 1004, 1000, 0, 0); // no tokens: TransferFromFailed
        address eoa = makeAddr("eoa");
        (address lo, address hi) = eoa < address(t1) ? (eoa, address(t1)) : (address(t1), eoa);
        _same(alice, abi.encodeCall(IVault.addLiquidity, (lo, hi, 1004, 1000, 0, 0, block.timestamp)));
    }

    /// Both tokens of the pair take a fee on transfer.
    function test_walletFeeOnBothTokens() public {
        FeeOnTransferToken x = new FeeOnTransferToken();
        FeeOnTransferToken y = new FeeOnTransferToken();
        x.initialize("X", "X", 18);
        y.initialize("Y", "Y", 18);
        (MockERC20 a, MockERC20 b) = address(x) < address(y)
            ? (MockERC20(address(x)), MockERC20(address(y)))
            : (MockERC20(address(y)), MockERC20(address(x)));
        _walletFunds(alice, a, b, 1000e18, 1000e18);
        _addW(alice, a, b, 100e18, 100e18, 0, 0);
        _addW(alice, a, b, 10e18, 10e18, 0, 0);
        _addW(alice, a, b, 10e18, 50e18, 0, 0);
        _addW(alice, a, b, 50e18, 10e18, 0, 0);
        _addW(alice, a, b, 10e18, 10e18, 10e18, 0); // the pull fell short of the min
        _remW(alice, a, b, 5e18, 0, 0);
        _remI(alice, a, b, 5e18, 0, 0);
    }

    /// The wallet remove pushes both tokens out; a push that reverts bubbles up as TransferFailed.
    function test_walletRemovePushFails() public {
        FailingPushToken f = new FailingPushToken();
        f.initialize("P", "P", 18);
        MockERC20 n = _token();
        (MockERC20 a, MockERC20 b) = address(f) < address(n) ? (MockERC20(address(f)), n) : (n, MockERC20(address(f)));
        _walletFunds(alice, a, b, 1000e18, 1000e18);
        _addW(alice, a, b, 100e18, 100e18, 0, 0);
        f.setFailPush(true);
        bytes memory ret = _same(alice, abi.encodeCall(IVault.removeLiquidity, (address(a), address(b), 5e18, 0, 0, block.timestamp)));
        assertEq(bytes4(ret), bytes4(0x90b8ec18)); // TransferFailed()
        _remI(alice, a, b, 5e18, 0, 0); // internal credit does not push: succeeds
        _same(alice, abi.encodeCall(IVault.withdraw, (address(f), 1e18)));
        f.setFailPush(false);
        _remW(alice, a, b, 5e18, 0, 0);
    }

    // ---- remove

    function test_removeWalletAndInternal() public {
        _seed(t0, t1);
        _walletFunds(bob, t0, t1, 500e18, 500e18);
        _addW(bob, t0, t1, 50e18, 200e18, 0, 0);
        uint256 shares = huff.balanceOf(bob, uint256(_pid(t0, t1)));
        assertGt(shares, 0);
        (uint256 a0, uint256 a1) = abi.decode(_remW(bob, t0, t1, shares / 2, 0, 0), (uint256, uint256));
        assertGt(a0, 0);
        assertGt(a1, 0);
        _views(t0, t1);
        _remI(bob, t0, t1, shares / 4, 0, 0);
        assertGt(huff.balanceOf(bob, _id(t0)), 0);
        _views(t0, t1);
        _remW(bob, t0, t1, shares, 0, 0); // more than the rest: InsufficientBalance
        _remI(bob, t0, t1, shares, 0, 0);
        _remW(bob, t0, t1, shares / 4, a0 * 10, 0); // InsufficientAmount0
        _remW(bob, t0, t1, shares / 4, 0, a1 * 10);
        _remI(bob, t0, t1, shares / 4, a0 * 10, 0);
        _remI(bob, t0, t1, shares / 4, 0, a1 * 10);
        _remW(bob, t0, t1, 0, 0, 0); // zero shares: amounts are 0
        _remI(bob, t0, t1, 1, 0, 0); // rounds to 0
        _remW(bob, t0, t1, type(uint256).max, 0, 0); // shares * reserve overflows: Panic
        _remI(bob, t0, t1, type(uint256).max, 0, 0);
        _remW(bob, t0, t1, shares / 4, 0, 0);
        _remI(bob, t0, t1, shares - shares / 2 - shares / 4 - shares / 4, 0, 0);
        _views(t0, t1);
    }

    function test_removeRoundingToZeroOnOneSide() public {
        _walletFunds(alice, t0, t1, 1e18, 2000);
        _addW(alice, t0, t1, 1e18, 2000, 0, 0); // reserve1 is tiny next to reserve0
        _remW(alice, t0, t1, 1e7, 0, 0); // amount0 > 0, amount1 rounds to 0
        _remI(alice, t0, t1, 1e7, 0, 0);
        (MockERC20 a, MockERC20 b) = _plainPair();
        _walletFunds(alice, a, b, 2000, 1e18);
        _addW(alice, a, b, 2000, 1e18, 0, 0);
        _remW(alice, a, b, 1e7, 0, 0); // amount0 rounds to 0
        _remI(alice, a, b, 1e7, 0, 0);
        _views(a, b);
    }

    function test_removeEverythingButMinimumLiquidity() public {
        _seed(t0, t1);
        uint256 shares = huff.balanceOf(alice, uint256(_pid(t0, t1)));
        _remW(alice, t0, t1, shares, 0, 0);
        (uint112 r0, uint112 r1,) = huff.pools(_pid(t0, t1));
        assertGt(r0, 0);
        assertGt(r1, 0);
        _views(t0, t1);
        // the pool still prices after everything is out
        _walletFunds(bob, t0, t1, 10e18, 10e18);
        _addW(bob, t0, t1, 1e18, 1e18, 0, 0);
        _views(t0, t1);
    }

    function test_removeFromEmptyPool() public {
        _remW(alice, t0, t1, 1, 0, 0);
        _remI(alice, t0, t1, 0, 0, 0);
        _remW(alice, t0, t1, 1, 0, 0);
    }

    // ---- oracle

    function test_twap() public {
        vm.warp(3_000_000_000); // above 2^31: every timestamp bit is stored
        _seed(t0, t1);
        vm.warp(block.timestamp + 100);
        _walletFunds(bob, t0, t1, 500e18, 500e18);
        _addW(bob, t0, t1, 50e18, 200e18, 0, 0);
        _views(t0, t1);
        (uint256 p0, uint256 p1) = huff.oracles(_pid(t0, t1));
        assertGt(p0, 0);
        assertGt(p1, 0);
        _addW(bob, t0, t1, 5e18, 20e18, 0, 0); // same block: no accumulation
        vm.warp(block.timestamp + 7);
        _remW(bob, t0, t1, 1e18, 0, 0);
        vm.warp(block.timestamp + 3600);
        _remI(bob, t0, t1, 1e18, 0, 0);
        _views(t0, t1);
        // the timestamp is uint32: elapsed time wraps
        vm.warp(uint256(type(uint32).max) + 1000);
        _addW(bob, t0, t1, 5e18, 20e18, 0, 0);
        vm.warp(block.timestamp + 5);
        _addW(bob, t0, t1, 5e18, 20e18, 0, 0);
        _views(t0, t1);
    }

    // ---- calldata and storage layout

    function test_malformedCalldata() public {
        _seed(t0, t1);
        uint256 dirty = uint256(1) << 160 | uint160(address(t0));
        _same(alice, abi.encodeWithSelector(IVault.addLiquidity.selector, dirty, address(t1), 1, 1, 0, 0, block.timestamp));
        _same(alice, abi.encodeWithSelector(IVault.addLiquidity.selector, address(t0), dirty, 1, 1, 0, 0, block.timestamp));
        _same(alice, abi.encodeWithSelector(IVault.addLiquidityInternal.selector, dirty, address(t1), 1, 1, 0, 0, block.timestamp));
        _same(alice, abi.encodeWithSelector(IVault.removeLiquidity.selector, dirty, address(t1), 1, 0, 0, block.timestamp));
        _same(alice, abi.encodeWithSelector(IVault.removeLiquidityInternal.selector, address(t0), dirty, 1, 0, 0, block.timestamp));
        // short calldata
        bytes memory ok = abi.encodeCall(IVault.addLiquidity, (address(t0), address(t1), 1e18, 4e18, 0, 0, block.timestamp));
        bytes memory shortAdd = new bytes(ok.length - 1);
        for (uint256 i; i < shortAdd.length; i++) shortAdd[i] = ok[i];
        _same(alice, shortAdd);
        bytes memory okR = abi.encodeCall(IVault.removeLiquidityInternal, (address(t0), address(t1), 1, 0, 0, block.timestamp));
        bytes memory shortRem = new bytes(okR.length - 1);
        for (uint256 i; i < shortRem.length; i++) shortRem[i] = okR[i];
        _same(alice, shortRem);
        // trailing bytes are ignored
        _same(alice, bytes.concat(okR, hex"1234"));
    }

    /// poolId = keccak(token0, token1) and a balance slot keccak(owner, id) have the same shape: the tag keeps
    /// balanceOf[token0][uint160(token1)] away from the pool record.
    function test_slotFamilyCollision() public {
        _seed(t0, t1);
        bytes32 pid = _pid(t0, t1);
        (uint112 r0, uint112 r1, uint32 ts) = huff.pools(pid);
        (uint256 p0, uint256 p1) = huff.oracles(pid);
        uint256 supply = huff.totalSupply(uint256(pid));

        // the account that is token0 holds an internal balance of token1, and the other way around
        _deposit(address(t0), t1, 123);
        _deposit(address(t1), t0, 456);
        assertEq(huff.balanceOf(address(t0), _id(t1)), 123);
        assertEq(huff.balanceOf(address(t1), _id(t0)), 456);
        _same(address(t0), abi.encodeCall(IVault.transfer, (address(t1), _id(t1), 23)));
        _same(address(t1), abi.encodeCall(IVault.transfer, (address(t0), _id(t0), 56)));
        _same(address(t0), abi.encodeCall(IVault.approve, (address(t1), _id(t1), 7)));
        _same(address(t0), abi.encodeCall(IVault.setOperator, (address(t1), true)));

        (uint112 q0, uint112 q1, uint32 qts) = huff.pools(pid);
        assertEq(q0, r0);
        assertEq(q1, r1);
        assertEq(qts, ts);
        (uint256 o0, uint256 o1) = huff.oracles(pid);
        assertEq(o0, p0);
        assertEq(o1, p1);
        assertEq(huff.totalSupply(uint256(pid)), supply);
        _views(t0, t1);

        // and the pool still works
        _walletFunds(bob, t0, t1, 10e18, 10e18);
        _addW(bob, t0, t1, 1e18, 4e18, 0, 0);
        _views(t0, t1);
    }
}
