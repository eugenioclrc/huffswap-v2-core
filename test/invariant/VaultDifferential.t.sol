// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {MockERC20} from "forge-std/mocks/MockERC20.sol";
import {ILPToken} from "src/interfaces/ILPToken.sol";
import {HuffSwapVault} from "src/vault/HuffSwapVault.sol";

contract UniFactoryStubNoFee {
    address public feeTo; // address(0): no protocol-fee shares, so share counts stay comparable
}

/// Runs every pool action on one vault pool (v0/v1) and on a UniswapV2Pair (u0/u1) and records the
/// first difference. The handler plays the V2 router for the pair: it computes the optimal
/// liquidity amounts itself, so the vault's own choice is checked too. Also tracks the ghost
/// state the solvency invariant needs (tokens sent straight to the vault).
contract VaultHandler is Test {
    HuffSwapVault public vault;
    ILPToken public uni;
    MockERC20 public v0;
    MockERC20 public v1;
    MockERC20 public u0;
    MockERC20 public u1;
    bytes32 public pid;
    address[3] public actors = [makeAddr("A"), makeAddr("B"), makeAddr("C")];

    string[4] internal SWAP_OPS = ["swapInternal", "swapExactIn", "swapToInternal", "swapFromInternal"];

    string public failure;
    mapping(bytes32 => uint256) public calls;
    mapping(address => uint256) public donated;

    constructor(HuffSwapVault vault_) {
        vault = vault_;
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        (v0, v1) = address(a) < address(b) ? (a, b) : (b, a);
        u0 = new MockERC20();
        u1 = new MockERC20();
        v0.initialize("v0", "v0", 18);
        v1.initialize("v1", "v1", 18);
        u0.initialize("u0", "u0", 18);
        u1.initialize("u1", "u1", 18);
        pid = vault.poolId(address(v0), address(v1));
        UniFactoryStubNoFee stub = new UniFactoryStubNoFee();
        vm.startPrank(address(stub));
        uni = ILPToken(deployCode("test/UniswapV2Pair.json"));
        (bool s,) = address(uni).call(abi.encodeWithSignature("initialize(address,address)", address(u0), address(u1)));
        require(s);
        vm.stopPrank();
        for (uint256 i; i < 3; i++) {
            vm.startPrank(actors[i]);
            v0.approve(address(vault), type(uint256).max);
            v1.approve(address(vault), type(uint256).max);
            vm.stopPrank();
        }
    }

    // ------------------------------------------------------------ helpers

    function _fail(string memory why) internal {
        if (bytes(failure).length == 0) failure = why;
    }

    function _give(MockERC20 t, address to, uint256 amount) internal {
        deal(address(t), to, t.balanceOf(to) + amount);
    }

    function _tid(MockERC20 t) internal pure returns (uint256) {
        return uint256(uint160(address(t)));
    }

    function _vault(address who, bytes memory data) internal returns (bool ok, bytes memory ret) {
        vm.prank(who);
        (ok, ret) = address(vault).call(data);
    }

    function _reserves() internal view returns (uint256 r0, uint256 r1) {
        (uint112 a, uint112 b,) = vault.pools(pid);
        (r0, r1) = (a, b);
    }

    function _sameOutcome(string memory op, bool okV, bool okU) internal {
        calls[keccak256(abi.encode(op, okV))]++;
        if (okV != okU) _fail(string.concat(op, okV ? ": only the vault succeeded" : ": only UniswapV2 succeeded"));
    }

    /// full pool state comparison after every action
    function _compare(string memory op) internal {
        (uint112 a0, uint112 a1, uint32 at) = vault.pools(pid);
        (uint112 b0, uint112 b1, uint32 bt) = uni.getReserves();
        if (a0 != b0 || a1 != b1 || at != bt) _fail(string.concat(op, ": reserves differ"));
        if (vault.totalSupply(uint256(pid)) != uni.totalSupply()) _fail(string.concat(op, ": totalSupply differs"));
        (uint256 p0, uint256 p1) = vault.oracles(pid);
        if (p0 != uni.price0CumulativeLast()) _fail(string.concat(op, ": price0Cumulative differs"));
        if (p1 != uni.price1CumulativeLast()) _fail(string.concat(op, ": price1Cumulative differs"));
        if (vault.balanceOf(address(0), uint256(pid)) != uni.balanceOf(address(0))) {
            _fail(string.concat(op, ": locked liquidity differs"));
        }
        for (uint256 i; i < 3; i++) {
            if (vault.balanceOf(actors[i], uint256(pid)) != uni.balanceOf(actors[i])) {
                _fail(string.concat(op, ": actor shares differ"));
            }
        }
    }

    /// V2 router _addLiquidity: what the pair gets, so the vault's own choice is checked against it
    function _optimal(uint256 d0, uint256 d1) internal view returns (uint256, uint256) {
        (uint256 r0, uint256 r1) = _reserves();
        if (vault.totalSupply(uint256(pid)) == 0) return (d0, d1);
        uint256 o1 = d0 * r1 / r0;
        if (o1 <= d1) return (d0, o1);
        return (d1 * r0 / r1, d1);
    }

    // ------------------------------------------------------------ pool actions (differential)

    function addLiquidity(uint256 d0, uint256 d1, uint8 who, bool fromWallet) external {
        d0 = bound(d0, 1, 1e27);
        d1 = bound(d1, 1, 1e27);
        address a = actors[who % 3];
        (uint256 o0, uint256 o1) = _optimal(d0, d1);
        _give(v0, a, d0);
        _give(v1, a, d1);
        if (!fromWallet) {
            vm.startPrank(a);
            vault.deposit(address(v0), d0);
            vault.deposit(address(v1), d1);
            vm.stopPrank();
        }
        (bool okV, bytes memory rV) = _vaultAdd(a, d0, d1, o0, o1, fromWallet);
        string memory op = fromWallet ? "addWallet" : "addInternal";
        _give(u0, address(uni), o0);
        _give(u1, address(uni), o1);
        (bool okU, bytes memory rU) = address(uni).call(abi.encodeWithSignature("mint(address)", a));
        if (!okU) {
            // the pair keeps what it was sent on a revert-free path only; undo the transfer for parity
            deal(address(u0), address(uni), u0.balanceOf(address(uni)) - o0);
            deal(address(u1), address(uni), u1.balanceOf(address(uni)) - o1);
        }
        _sameOutcome(op, okV, okU);
        if (okV && okU) {
            (uint256 x0, uint256 x1, uint256 shares) = abi.decode(rV, (uint256, uint256, uint256));
            if (x0 != o0 || x1 != o1) _fail(string.concat(op, ": amounts differ from the V2 router"));
            if (shares != abi.decode(rU, (uint256))) _fail(string.concat(op, ": shares differ"));
        }
        _compare(op);
    }

    function _vaultAdd(address a, uint256 d0, uint256 d1, uint256 o0, uint256 o1, bool fromWallet)
        internal
        returns (bool ok, bytes memory ret)
    {
        uint256 w0 = v0.balanceOf(a);
        uint256 w1 = v1.balanceOf(a);
        bytes4 sel = fromWallet ? vault.addLiquidity.selector : vault.addLiquidityInternal.selector;
        (ok, ret) = _vault(a, abi.encodeWithSelector(sel, address(v0), address(v1), d0, d1, 0, 0, block.timestamp));
        if (ok && fromWallet && (w0 - v0.balanceOf(a) != o0 || w1 - v1.balanceOf(a) != o1)) {
            _fail("addWallet: wallet pulled the wrong amounts");
        }
    }

    function removeLiquidity(uint256 pct, uint8 who, bool toWallet) external {
        address a = actors[who % 3];
        uint256 shares = vault.balanceOf(a, uint256(pid)) * bound(pct, 1, 100) / 100;
        uint256 b0 = toWallet ? v0.balanceOf(a) : vault.balanceOf(a, _tid(v0));
        uint256 b1 = toWallet ? v1.balanceOf(a) : vault.balanceOf(a, _tid(v1));
        (bool okV,) = _vault(
            a,
            toWallet
                ? abi.encodeCall(vault.removeLiquidity, (address(v0), address(v1), shares, 0, 0, block.timestamp))
                : abi.encodeCall(
                        vault.removeLiquidityInternal, (address(v0), address(v1), shares, 0, 0, block.timestamp)
                    )
        );
        string memory op = toWallet ? "removeWallet" : "removeInternal";
        uint256 c0 = u0.balanceOf(a);
        uint256 c1 = u1.balanceOf(a);
        vm.prank(a);
        uni.transfer(address(uni), shares);
        (bool okU,) = address(uni).call(abi.encodeWithSignature("burn(address)", a));
        if (!okU) {
            vm.prank(address(uni));
            uni.transfer(a, shares);
        }
        _sameOutcome(op, okV, okU);
        uint256 e0 = toWallet ? v0.balanceOf(a) : vault.balanceOf(a, _tid(v0));
        uint256 e1 = toWallet ? v1.balanceOf(a) : vault.balanceOf(a, _tid(v1));
        if (e0 - b0 != u0.balanceOf(a) - c0) _fail(string.concat(op, ": amount0 differs"));
        if (e1 - b1 != u1.balanceOf(a) - c1) _fail(string.concat(op, ": amount1 differs"));
        _compare(op);
    }

    /// V2 amountOut for the pair's current reserves
    function _quote(bool zeroForOne, uint256 amountIn) internal view returns (uint256) {
        (uint112 r0, uint112 r1,) = uni.getReserves();
        (uint256 rIn, uint256 rOut) = zeroForOne ? (uint256(r0), uint256(r1)) : (uint256(r1), uint256(r0));
        return amountIn * 997 * rOut / (rIn * 1000 + amountIn * 997);
    }

    /// one of the four swap variants on the vault, router-style swap on the pair
    function swap(uint256 amountIn, bool zeroForOne, uint8 variant, uint8 who) external {
        (uint112 r0, uint112 r1,) = uni.getReserves();
        if (r0 == 0 || r1 == 0) return;
        amountIn = bound(amountIn, 1, 1e27);
        address a = actors[who % 3];
        uint256 out = _quote(zeroForOne, amountIn);
        variant %= 4;
        string memory op = SWAP_OPS[variant];
        uint256 before = _held(a, zeroForOne, variant);
        (bool okV, bytes memory rV) = _vaultSwap(a, zeroForOne, variant, amountIn);
        bool okU = _uniSwap(a, zeroForOne, amountIn, out);
        _sameOutcome(op, okV, okU);
        if (okV && okU) {
            if (abi.decode(rV, (uint256)) != out) _fail(string.concat(op, ": amountOut differs"));
            if (_held(a, zeroForOne, variant) - before != out) {
                _fail(string.concat(op, ": receiver balance moved by the wrong amount"));
            }
        }
        _compare(op);
    }

    /// the actor's balance of the output token where this variant delivers it: internal for 0 and 2, wallet for 1 and 3
    function _held(address a, bool zeroForOne, uint8 variant) internal view returns (uint256) {
        MockERC20 tOut = zeroForOne ? v1 : v0;
        return variant == 0 || variant == 2 ? vault.balanceOf(a, _tid(tOut)) : tOut.balanceOf(a);
    }

    /// 0 swapInternal, 1 swapExactIn (wallet to wallet), 2 swapToInternal, 3 swapFromInternal
    function _vaultSwap(address a, bool zeroForOne, uint8 variant, uint256 amountIn)
        internal
        returns (bool, bytes memory)
    {
        address[] memory path = new address[](2);
        (path[0], path[1]) = zeroForOne ? (address(v0), address(v1)) : (address(v1), address(v0));
        _give(MockERC20(path[0]), a, amountIn);
        bool inputInternal = variant == 0 || variant == 3;
        if (inputInternal) {
            vm.prank(a);
            vault.deposit(path[0], amountIn);
        }
        if (variant == 0) return _vault(a, abi.encodeCall(vault.swapInternal, (path, amountIn, 0, block.timestamp)));
        if (variant == 1) {
            return _vault(a, abi.encodeCall(vault.swapExactIn, (path, amountIn, 0, a, block.timestamp)));
        }
        if (variant == 2) return _vault(a, abi.encodeCall(vault.swapToInternal, (path, amountIn, 0, block.timestamp)));
        return _vault(a, abi.encodeCall(vault.swapFromInternal, (path, amountIn, 0, a, block.timestamp)));
    }

    function _uniSwap(address a, bool zeroForOne, uint256 amountIn, uint256 out) internal returns (bool ok) {
        MockERC20 tIn = zeroForOne ? u0 : u1;
        _give(tIn, address(uni), amountIn);
        (ok,) = address(uni)
            .call(
                zeroForOne
                    ? abi.encodeWithSignature("swap(uint256,uint256,address,bytes)", 0, out, a, "")
                    : abi.encodeWithSignature("swap(uint256,uint256,address,bytes)", out, 0, a, "")
            );
        if (!ok) deal(address(tIn), address(uni), tIn.balanceOf(address(uni)) - amountIn);
    }

    // ------------------------------------------------------------ ledger actions (vault only)

    function deposit(uint256 amount, bool token0, uint8 who) external {
        amount = bound(amount, 1, 1e27);
        MockERC20 t = token0 ? v0 : v1;
        address a = actors[who % 3];
        _give(t, a, amount);
        vm.prank(a);
        vault.deposit(address(t), amount);
    }

    function withdraw(uint256 pct, bool token0, uint8 who) external {
        MockERC20 t = token0 ? v0 : v1;
        address a = actors[who % 3];
        uint256 amount = vault.balanceOf(a, _tid(t)) * bound(pct, 0, 100) / 100;
        vm.prank(a);
        vault.withdraw(address(t), amount);
    }

    /// moves token balances or pool shares between actors; the pair mirrors share moves
    function transfer(uint8 from, uint8 to, uint256 pct, uint8 kind) external {
        address f = actors[from % 3];
        address r = actors[to % 3];
        uint256 id = kind % 3 == 0 ? _tid(v0) : kind % 3 == 1 ? _tid(v1) : uint256(pid);
        uint256 amount = vault.balanceOf(f, id) * bound(pct, 0, 100) / 100;
        vm.prank(f);
        vault.transfer(r, id, amount);
        if (id == uint256(pid)) {
            vm.prank(f);
            uni.transfer(r, amount);
        }
        _compare("transfer");
    }

    /// tokens sent straight to the vault belong to nobody and must not move any balance or reserve
    function donate(uint256 amount, bool token0) external {
        amount = bound(amount, 0, 1e24);
        MockERC20 t = token0 ? v0 : v1;
        (uint256 r0, uint256 r1) = _reserves();
        _give(t, address(vault), amount);
        donated[address(t)] += amount;
        (uint256 s0, uint256 s1) = _reserves();
        if (r0 != s0 || r1 != s1) _fail("donate: reserves moved");
    }

    function warp(uint256 dt) external {
        vm.warp(block.timestamp + bound(dt, 0, 3 days));
    }
}

/// forge test --mc VaultDifferentialTest (FOUNDRY_INVARIANT_RUNS / FOUNDRY_INVARIANT_DEPTH to scale)
contract VaultDifferentialTest is Test {
    VaultHandler h;

    /// The implementation under test: the Solidity reference here, the Huff port in the *Huff subclass.
    function _deployVault() internal virtual returns (HuffSwapVault) {
        return new HuffSwapVault();
    }

    function setUp() public {
        h = new VaultHandler(_deployVault());
        targetContract(address(h));
    }

    /// how often each action succeeded on both sides, to see that the campaign reaches every path
    function afterInvariant() public {
        string[8] memory ops = [
            "addWallet",
            "addInternal",
            "removeWallet",
            "removeInternal",
            "swapInternal",
            "swapExactIn",
            "swapToInternal",
            "swapFromInternal"
        ];
        for (uint256 i; i < ops.length; i++) {
            emit log_named_uint(string.concat(ops[i], " ok"), h.calls(keccak256(abi.encode(ops[i], true))));
            emit log_named_uint(string.concat(ops[i], " reverted"), h.calls(keccak256(abi.encode(ops[i], false))));
        }
    }

    /// the vault pool and UniswapV2Pair stay identical: amounts, shares, reserves, TWAP
    /// forge-config: default.invariant.runs = 32
    /// forge-config: default.invariant.depth = 100
    function invariant_parity() public view {
        assertEq(h.failure(), "");
    }

    /// every token the vault holds belongs to an actor, a reserve, or was donated (and is stuck)
    /// forge-config: default.invariant.runs = 32
    /// forge-config: default.invariant.depth = 100
    function invariant_solvency() public view {
        HuffSwapVault v = h.vault();
        (uint112 r0, uint112 r1,) = v.pools(h.pid());
        _solvent(v, address(h.v0()), r0);
        _solvent(v, address(h.v1()), r1);
    }

    /// sum of share balances == totalSupply (actors and the locked MINIMUM_LIQUIDITY are every holder)
    /// forge-config: default.invariant.runs = 32
    /// forge-config: default.invariant.depth = 100
    function invariant_sharesSumToSupply() public view {
        HuffSwapVault v = h.vault();
        uint256 id = uint256(h.pid());
        uint256 sum = v.balanceOf(address(0), id);
        for (uint256 i; i < 3; i++) {
            sum += v.balanceOf(h.actors(i), id);
        }
        assertEq(sum, v.totalSupply(id));
    }

    function _solvent(HuffSwapVault v, address token, uint256 reserve) internal view {
        uint256 owed = reserve;
        for (uint256 i; i < 3; i++) {
            owed += v.balanceOf(h.actors(i), uint256(uint160(token)));
        }
        uint256 held = MockERC20(token).balanceOf(address(v));
        assertGe(held, owed, "vault holds less than it owes");
        assertEq(held, owed + h.donated(token), "unaccounted tokens");
    }
}
