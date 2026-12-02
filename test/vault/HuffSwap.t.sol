// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import {MockERC20} from "forge-std/mocks/MockERC20.sol";
import {HuffSwapVault} from "src/vault/HuffSwapVault.sol";
import {VaultLedger} from "src/vault/VaultLedger.sol";
import {IVault} from "./IVault.sol";
import {deployVault} from "../Deploy.sol";
import {SwapTest} from "./Swap.t.sol";
import {VaultGasTest} from "./Vault.gas.t.sol";
import {VaultDifferentialTest} from "../invariant/VaultDifferential.t.sol";
import {VaultEquivalence} from "./HuffVault.t.sol";
import {FeeOnTransferToken} from "./mocks.sol";

/// The whole Swap suite on the Huff port.
contract SwapTestHuff is SwapTest {
    function _deployVault() internal override returns (HuffSwapVault) {
        return HuffSwapVault(deployVault(vm));
    }
}

/// The Huff vault against UniswapV2Pair under random call sequences.
contract VaultDifferentialTestHuff is VaultDifferentialTest {
    function _deployVault() internal override returns (HuffSwapVault) {
        return HuffSwapVault(deployVault(vm));
    }
}

/// Gas of the Huff vault (forge test --mc VaultGasTestHuff -vv).
contract VaultGasTestHuff is VaultGasTest {
    function _deployVault() internal override returns (HuffSwapVault) {
        return HuffSwapVault(deployVault(vm));
    }
}

/// The four swaps on both implementations: same return or revert data, same logs, same state afterwards.
contract HuffVaultSwapTest is VaultEquivalence {
    enum V {
        Internal,
        ExactIn,
        ToInternal,
        FromInternal
    }

    uint256 constant ADDRESS_MASK = type(uint160).max;
    uint256 constant BALANCE_TAG = 1 << 160;

    MockERC20 a;
    MockERC20 b;
    MockERC20 c;
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");

    function setUp() public {
        _setUpVaults();
        a = _token();
        b = _token();
        c = _token();
        _deposit(bob, a, 2000e18);
        _deposit(bob, b, 4000e18);
        _deposit(bob, c, 2000e18);
        _seedPool(a, b, 1000e18, 1000e18);
        _seedPool(b, c, 1000e18, 1000e18);
        MockERC20[3] memory ts = [a, b, c];
        for (uint256 i; i < 3; i++) {
            _deposit(alice, ts[i], 500e18);
            _fund(address(ts[i]), alice, 500e18);
        }
        vm.warp(block.timestamp + 12);
    }

    // ---- helpers

    function _token() internal returns (MockERC20 t) {
        t = new MockERC20();
        t.initialize("T", "T", 18);
    }

    function _deposit(address who, MockERC20 t, uint256 amount) internal {
        _fund(address(t), who, amount);
        _same(who, abi.encodeCall(IVault.deposit, (address(t), amount)));
    }

    function _seedPool(MockERC20 x, MockERC20 y, uint256 ax, uint256 ay) internal {
        (MockERC20 t0, MockERC20 t1) = address(x) < address(y) ? (x, y) : (y, x);
        (uint256 a0, uint256 a1) = t0 == x ? (ax, ay) : (ay, ax);
        _same(bob, abi.encodeCall(IVault.addLiquidityInternal, (address(t0), address(t1), a0, a1, 0, 0, block.timestamp)));
    }

    function _sel(V v) internal pure returns (bytes4) {
        if (v == V.Internal) return IVault.swapInternal.selector;
        if (v == V.ExactIn) return IVault.swapExactIn.selector;
        if (v == V.ToInternal) return IVault.swapToInternal.selector;
        return IVault.swapFromInternal.selector;
    }

    function _hasTo(V v) internal pure returns (bool) {
        return v == V.ExactIn || v == V.FromInternal;
    }

    function _p(address x, address y) internal pure returns (uint256[] memory p) {
        p = new uint256[](2);
        (p[0], p[1]) = (uint256(uint160(x)), uint256(uint160(y)));
    }

    function _p(address x, address y, address z) internal pure returns (uint256[] memory p) {
        p = new uint256[](3);
        (p[0], p[1], p[2]) = (uint256(uint160(x)), uint256(uint160(y)), uint256(uint160(z)));
    }

    function _enc(V v, uint256[] memory path, uint256 amountIn, uint256 minOut, address to, uint256 deadline)
        internal
        pure
        returns (bytes memory)
    {
        if (_hasTo(v)) return abi.encodeWithSelector(_sel(v), path, amountIn, minOut, to, deadline);
        return abi.encodeWithSelector(_sel(v), path, amountIn, minOut, deadline);
    }

    function _swap(V v, uint256[] memory path, uint256 amountIn) internal returns (bytes memory) {
        return _same(alice, _enc(v, path, amountIn, 0, carol, block.timestamp));
    }

    /// pools, oracles, supplies and every balance agree between both vaults.
    function _agree() internal view {
        MockERC20[3] memory ts = [a, b, c];
        for (uint256 i; i < 3; i++) {
            for (uint256 j = i + 1; j < 3; j++) {
                _agreePool(sol.poolId(address(ts[i]), address(ts[j])));
            }
            _agreeToken(ts[i]);
        }
    }

    function _agreePool(bytes32 pid) internal view {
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
        _agreeBalances(uint256(pid));
    }

    function _agreeToken(MockERC20 t) internal view {
        _agreeBalances(uint256(uint160(address(t))));
        assertEq(t.balanceOf(address(huff)), t.balanceOf(address(sol)), "vault tokens");
    }

    function _agreeBalances(uint256 id) internal view {
        address[5] memory who = [alice, bob, carol, address(0), address(this)];
        for (uint256 k; k < 5; k++) {
            assertEq(huff.balanceOf(who[k], id), sol.balanceOf(who[k], id), "balance");
        }
    }

    // ---- the four swaps

    function test_oneHop() public {
        for (uint256 i; i < 4; i++) {
            V v = V(i);
            bytes memory ret = _swap(v, _p(address(a), address(b)), 10e18);
            assertGt(abi.decode(ret, (uint256)), 0);
            _swap(v, _p(address(b), address(a)), 7e18); // other orientation
            _swap(v, _p(address(c), address(b)), 3e18);
            vm.warp(block.timestamp + 5);
        }
        _agree();
    }

    function test_twoHops() public {
        for (uint256 i; i < 4; i++) {
            V v = V(i);
            _swap(v, _p(address(a), address(b), address(c)), 10e18);
            _swap(v, _p(address(c), address(b), address(a)), 10e18);
            vm.warp(block.timestamp + 5);
        }
        _agree();
    }

    function test_roundTripSeesTheFirstHopsWrite() public {
        for (uint256 i; i < 4; i++) {
            V v = V(i);
            _swap(v, _p(address(a), address(b), address(a)), 50e18);
            _swap(v, _p(address(b), address(a), address(b)), 50e18);
        }
        _agree();
    }

    function test_longPath() public {
        uint256[] memory p = new uint256[](5);
        (p[0], p[1], p[2], p[3], p[4]) = (
            uint256(uint160(address(a))),
            uint256(uint160(address(b))),
            uint256(uint160(address(c))),
            uint256(uint160(address(b))),
            uint256(uint160(address(a)))
        );
        for (uint256 i; i < 4; i++) {
            _swap(V(i), p, 5e18);
        }
        _agree();
    }

    function test_samePoolEveryBlockAndOracle() public {
        for (uint256 i; i < 4; i++) {
            _swap(V(i), _p(address(a), address(b)), 1e18);
            _swap(V(i), _p(address(a), address(b)), 1e18); // same timestamp: no second TWAP step
        }
        _agree();
    }

    function test_emptyPoolAndSameToken() public {
        for (uint256 i; i < 4; i++) {
            V v = V(i);
            _swap(v, _p(address(a), address(c)), 1e18); // no pool: InsufficientLiquidity
            _swap(v, _p(address(a), address(a)), 1e18); // same token twice
            _swap(v, _p(address(a), address(b), address(c)), 1e18); // second hop fine, then
            _swap(v, _p(address(a), address(c), address(b)), 1e18); // first hop empty
            _swap(v, _p(address(a), makeAddr("nobody")), 1e18);
            _swap(v, _p(address(0), address(a)), 1e18);
        }
        _agree();
    }

    function test_amountEdges() public {
        _deposit(alice, a, 2 ** 112);
        _fund(address(a), alice, 2 ** 112);
        for (uint256 i; i < 4; i++) {
            V v = V(i);
            _swap(v, _p(address(a), address(b)), 0); // InsufficientInputAmount
            _swap(v, _p(address(a), address(b)), 1); // dust: InsufficientOutputAmount
            _swap(v, _p(address(a), address(b)), 2 ** 112); // Overflow
            _swap(v, _p(address(a), address(b)), 2 ** 112 - 1); // Overflow in _update
            _swap(v, _p(address(a), address(b)), type(uint256).max);
            _swap(v, _p(address(a), address(b)), 1000e18);
        }
        _agree();
    }

    function test_minOut() public {
        for (uint256 i; i < 4; i++) {
            V v = V(i);
            uint256 out = abi.decode(_same(alice, _enc(v, _p(address(a), address(b)), 10e18, 0, carol, block.timestamp)), (uint256));
            // the pool moved: price the next swap by hand through the reference itself
            uint256[] memory p = _p(address(a), address(b));
            _same(alice, _enc(v, p, 10e18, type(uint256).max, carol, block.timestamp));
            _same(alice, _enc(v, p, 10e18, out, carol, block.timestamp)); // moved pool pays less: InsufficientOutputAmount
            _same(alice, _enc(v, p, 10e18, 1, carol, block.timestamp));
        }
        _agree();
    }

    function test_deadline() public {
        for (uint256 i; i < 4; i++) {
            V v = V(i);
            uint256[] memory p = _p(address(a), address(b));
            _same(alice, _enc(v, p, 10e18, 0, carol, block.timestamp - 1));
            _same(alice, _enc(v, p, 10e18, 0, carol, 0));
            _same(alice, _enc(v, p, 10e18, 0, carol, block.timestamp));
            _same(alice, _enc(v, p, 10e18, 0, carol, type(uint256).max));
            // the deadline outranks the path length and a malformed element
            _same(alice, _enc(v, new uint256[](1), 10e18, 0, carol, block.timestamp - 1));
        }
        _agree();
    }

    function test_pathLength() public {
        for (uint256 i; i < 4; i++) {
            V v = V(i);
            _swap(v, new uint256[](0), 1e18);
            uint256[] memory one = new uint256[](1);
            one[0] = uint256(uint160(address(a)));
            _swap(v, one, 1e18);
            one[0] = BALANCE_TAG | uint160(address(a)); // dirty, but InvalidPath comes first
            _swap(v, one, 1e18);
        }
        _agree();
    }

    function test_insufficientInternalBalance() public {
        address nobody = makeAddr("nobody");
        _same(nobody, _enc(V.Internal, _p(address(a), address(b)), 1e18, 0, carol, block.timestamp));
        _same(nobody, _enc(V.FromInternal, _p(address(a), address(b)), 1e18, 0, carol, block.timestamp));
        _same(alice, _enc(V.Internal, _p(address(a), address(b)), 501e18, 0, carol, block.timestamp));
        _same(alice, _enc(V.FromInternal, _p(address(a), address(b)), 501e18, 0, carol, block.timestamp));
        _same(nobody, _enc(V.ToInternal, _p(address(a), address(b)), 1e18, 0, carol, block.timestamp)); // no wallet funds
        _same(nobody, _enc(V.ExactIn, _p(address(a), address(b)), 1e18, 0, carol, block.timestamp));
        _agree();
    }

    function test_receivers() public {
        _swap(V.ExactIn, _p(address(a), address(b)), 1e18);
        _same(alice, _enc(V.ExactIn, _p(address(a), address(b)), 1e18, 0, address(0), block.timestamp));
        _same(alice, _enc(V.FromInternal, _p(address(a), address(b)), 1e18, 0, address(0), block.timestamp));
        _same(alice, _enc(V.ExactIn, _p(address(a), address(b)), 1e18, 0, alice, block.timestamp));
        // each vault rejects itself as receiver, with the same revert data
        for (uint256 i; i < 2; i++) {
            HuffSwapVault v = i == 0 ? sol : huff;
            address[] memory path = new address[](2);
            (path[0], path[1]) = (address(a), address(b));
            vm.startPrank(alice);
            vm.expectRevert(VaultLedger.InvalidReceiver.selector);
            v.swapExactIn(path, 1e18, 0, address(v), block.timestamp);
            vm.expectRevert(VaultLedger.InvalidReceiver.selector);
            v.swapFromInternal(path, 1e18, 0, address(v), block.timestamp);
            vm.stopPrank();
        }
        // the receiver check comes after the deadline and path checks
        for (uint256 i; i < 2; i++) {
            HuffSwapVault v = i == 0 ? sol : huff;
            address[] memory one = new address[](1);
            one[0] = address(a);
            vm.startPrank(alice);
            vm.expectRevert(HuffSwapVault.InvalidPath.selector);
            v.swapExactIn(one, 1e18, 0, address(v), block.timestamp);
            vm.expectRevert(HuffSwapVault.Expired.selector);
            v.swapFromInternal(one, 1e18, 0, address(v), block.timestamp - 1);
            vm.stopPrank();
        }
        _agree();
    }

    function test_feeOnTransferInput() public {
        FeeOnTransferToken f = new FeeOnTransferToken();
        f.initialize("F", "F", 18);
        _deposit(bob, MockERC20(address(f)), 2000e18);
        _deposit(bob, a, 1000e18);
        _seedPool(MockERC20(address(f)), a, 900e18, 900e18);
        _fund(address(f), alice, 200e18);
        uint256[] memory p = _p(address(f), address(a));
        uint256[] memory p2 = _p(address(f), address(a), address(b));
        _swap(V.ExactIn, p, 100e18); // routes the received 99e18
        _swap(V.ToInternal, p, 100e18);
        _swap(V.ExactIn, p2, 50e18);
        _swap(V.ToInternal, p2, 50e18);
        _swap(V.ExactIn, _p(address(a), address(f)), 10e18); // fee on the output leg: pool pays, receiver gets less
        _swap(V.FromInternal, _p(address(a), address(f)), 10e18);
        // the pull is checked against the requested amount, not the allowance
        _same(alice, _enc(V.ExactIn, p, 0, 0, carol, block.timestamp));
        _agree();
        _agreeToken(MockERC20(address(f)));
        _agreePool(sol.poolId(address(f), address(a)));
    }

    // ---- malformed calldata

    function test_dirtyPathElements() public {
        uint256[3] memory dirt = [BALANCE_TAG | uint160(address(a)), uint256(1) << 255, type(uint256).max];
        for (uint256 i; i < 4; i++) {
            for (uint256 d; d < 3; d++) {
                for (uint256 pos; pos < 3; pos++) {
                    uint256[] memory p = _p(address(a), address(b), address(c));
                    p[pos] = dirt[d] | p[pos];
                    _swap(V(i), p, 1e18);
                    _swap(V(i), p, 0);
                }
            }
        }
        _agree();
    }

    /// path[i + 1] is read before hop i runs: a dirty tail wins over that hop's own errors, and a dirty
    /// element past it only matters once the earlier hops passed.
    function test_dirtyElementOrdering() public {
        for (uint256 i; i < 4; i++) {
            V v = V(i);
            uint256[] memory p = _p(address(a), address(c), address(b)); // a/c has no pool
            p[1] |= BALANCE_TAG;
            _swap(v, p, 1e18); // dirty path[1]: empty revert
            p[1] = uint256(uint160(address(c)));
            p[2] |= BALANCE_TAG;
            _swap(v, p, 1e18); // hop 0 fails first: InsufficientLiquidity
            _swap(v, p, 0); // zero amount fails first, path[1] was clean
            uint256[] memory q = _p(address(a), address(b), address(c));
            q[2] |= BALANCE_TAG;
            _same(alice, _enc(v, q, 1e18, type(uint256).max, carol, block.timestamp)); // dirty before the minOut check
        }
        _agree();
    }

    /// A path element with bits above 160 can make keccak(token0 . token1) equal the preimage of a balance
    /// slot (owner | BALANCE_TAG . id). It must revert before it is hashed.
    function test_dirtyElementNeverReachesStorage() public {
        (MockERC20 lo, MockERC20 hi) = address(a) < address(b) ? (a, b) : (b, a);
        uint256 lpId = uint256(sol.poolId(address(lo), address(hi)));
        uint256 token0Slot = BALANCE_TAG | uint160(bob); // first word of a bob balance preimage
        uint256 shares = huff.balanceOf(bob, lpId);
        assertGt(shares, 0);
        assertGt(lpId, token0Slot);
        uint256 balA = huff.balanceOf(bob, uint256(uint160(address(a))));
        uint256 balAlice = huff.balanceOf(alice, uint256(uint160(address(a))));

        uint256[] memory crafted = new uint256[](2);
        (crafted[0], crafted[1]) = (token0Slot, lpId); // both dirty: hashed unchecked, this pair would hit bob's shares slot
        uint256[] memory craftedTail = _p(address(a), address(b));
        craftedTail[1] = lpId; // clean first element, dirty second
        for (uint256 i; i < 4; i++) {
            V v = V(i);
            for (uint256 k; k < 2; k++) {
                bytes memory data = _enc(v, k == 0 ? crafted : craftedTail, 1e18, 0, carol, block.timestamp);
                vm.prank(alice);
                (bool ok, bytes memory ret) = address(huff).call(data);
                assertFalse(ok, "dirty path must revert");
                assertEq(ret.length, 0, "the empty revert is what proves nothing was hashed");
                _same(alice, data);
            }
        }
        assertEq(huff.balanceOf(bob, lpId), shares, "shares untouched");
        assertEq(huff.balanceOf(bob, uint256(uint160(address(a)))), balA);
        assertEq(huff.balanceOf(alice, uint256(uint160(address(a)))), balAlice);
        _agree();
    }

    function _raw(V v, uint256 offset, uint256 amountIn, address to, bytes memory tail)
        internal
        pure
        returns (bytes memory)
    {
        if (_hasTo(v)) return abi.encodePacked(_sel(v), offset, amountIn, uint256(0), uint256(uint160(to)), type(uint256).max, tail);
        return abi.encodePacked(_sel(v), offset, amountIn, uint256(0), type(uint256).max, tail);
    }

    function _headSize(V v) internal pure returns (uint256) {
        return _hasTo(v) ? 0xa0 : 0x80;
    }

    function test_malformedOffsetsAndLengths() public {
        bytes memory ok2 = abi.encode(uint256(2), address(a), address(b));
        for (uint256 i; i < 4; i++) {
            V v = V(i);
            uint256 h = _headSize(v);
            _same(alice, _raw(v, h, 1e18, carol, ok2)); // well formed
            _same(alice, _raw(v, h + 0x20, 1e18, carol, bytes.concat(bytes32(0), ok2))); // gap before the array
            _same(alice, _raw(v, h, 1e18, carol, bytes.concat(ok2, hex"deadbeef"))); // trailing bytes
            _same(alice, _raw(v, h, 1e18, carol, abi.encode(uint256(2), address(a)))); // one element short
            _same(alice, _raw(v, h, 1e18, carol, abi.encode(uint256(3), address(a), address(b)))); // two short
            _same(alice, _raw(v, h, 1e18, carol, hex"")); // offset at calldatasize
            _same(alice, _raw(v, h, 1e18, carol, new bytes(31)));
            _same(alice, _raw(v, h, 1e18, carol, new bytes(32))); // length 0
            _same(alice, _raw(v, h, 1e18, carol, bytes.concat(bytes32(uint256(1)), bytes32(uint256(uint160(address(a)))))));
            _same(alice, _raw(v, 1 << 64, 1e18, carol, ok2));
            _same(alice, _raw(v, (1 << 64) - 1, 1e18, carol, ok2));
            _same(alice, _raw(v, type(uint256).max, 1e18, carol, ok2));
            _same(alice, _raw(v, h - 0x20, 1e18, carol, ok2)); // offset into the head
            _same(alice, _raw(v, 0x20, 2, carol, ok2)); // the array is the head: length = amountIn
            _same(alice, _raw(v, 0, 1e18, carol, ok2));
            _same(alice, _raw(v, h, 1e18, carol, abi.encode(uint256(1) << 64, address(a), address(b))));
            _same(alice, _raw(v, h, 1e18, carol, abi.encode((uint256(1) << 64) - 1, address(a), address(b))));
            _same(alice, _raw(v, h, 1e18, carol, abi.encode(uint256(1) << 255, address(a), address(b))));
            _same(alice, _raw(v, h, 1e18, carol, abi.encode(type(uint256).max, address(a), address(b))));
        }
        _agree();
    }

    function test_shortCalldata() public {
        for (uint256 i; i < 4; i++) {
            V v = V(i);
            bytes memory full = _raw(v, _headSize(v), 1e18, carol, abi.encode(uint256(2), address(a), address(b)));
            for (uint256 n = 0; n <= 4 + _headSize(v) + 0x20; n++) {
                bytes memory cut = new bytes(n);
                for (uint256 k; k < n; k++) {
                    cut[k] = full[k];
                }
                _same(alice, cut);
            }
        }
        _agree();
    }

    function test_dirtyReceiverRevertsEmpty() public {
        uint256 dirty = (uint256(1) << 160) | uint160(carol);
        uint256[] memory p = _p(address(a), address(b));
        bytes memory good = _enc(V.ExactIn, p, 1e18, 0, carol, block.timestamp);
        bytes memory data = abi.encodeWithSelector(IVault.swapExactIn.selector, p, 1e18, 0, dirty, block.timestamp);
        assertEq(data.length, good.length);
        _same(alice, data);
        data = abi.encodeWithSelector(IVault.swapFromInternal.selector, p, 1e18, 0, dirty, block.timestamp);
        _same(alice, data);
        // decode errors outrank the path length
        data = abi.encodeWithSelector(IVault.swapFromInternal.selector, new uint256[](1), 1e18, 0, dirty, 0);
        _same(alice, data);
        _agree();
    }

    function test_valueAndReentrancy() public {
        vm.deal(alice, 1 ether);
        for (uint256 i; i < 4; i++) {
            vm.prank(alice);
            (bool ok, bytes memory ret) =
                address(huff).call{value: 1}(_enc(V(i), _p(address(a), address(b)), 1e18, 0, carol, block.timestamp));
            assertFalse(ok);
            assertEq(ret.length, 0);
        }
    }
}
