// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import {Test, Vm} from "forge-std/Test.sol";
import {MockERC20} from "forge-std/mocks/MockERC20.sol";
import {HuffSwapVault} from "src/vault/HuffSwapVault.sol";
import {IVault} from "../vault/IVault.sol";
import {FeeOnTransferToken} from "../vault/mocks.sol";
import {deployVault} from "../Deploy.sol";

/// Performs the SAME random action on the Solidity reference and on the Huff port and records the first
/// difference in success, return or revert data, or vault logs (the handler never reverts: a mismatch
/// is only visible through `failure`). Both vaults share the tokens, so every wallet pull is funded twice.
/// Four tokens: three plain ones and a fee-on-transfer one; pools exist for every pair of them.
contract EquivalenceHandler is Test {
    HuffSwapVault public sol;
    HuffSwapVault public huff;
    MockERC20[4] public tokens;
    address[3] public actors = [makeAddr("A"), makeAddr("B"), makeAddr("C")];
    uint256[6] internal pairLo;
    uint256[6] internal pairHi;

    string public failure;
    mapping(bytes32 => uint256) public calls;
    /// tokens sent straight to a vault belong to nobody, and are the same for both
    mapping(address => uint256) public donated;

    constructor(HuffSwapVault sol_, HuffSwapVault huff_) {
        (sol, huff) = (sol_, huff_);
        for (uint256 i; i < 4; i++) {
            MockERC20 t = i == 3 ? MockERC20(address(new FeeOnTransferToken())) : new MockERC20();
            t.initialize("T", "T", 18);
            tokens[i] = t;
        }
        uint256 k;
        for (uint256 i; i < 4; i++) {
            for (uint256 j = i + 1; j < 4; j++) {
                (pairLo[k], pairHi[k]) = address(tokens[i]) < address(tokens[j]) ? (i, j) : (j, i);
                k++;
            }
        }
        for (uint256 a; a < 3; a++) {
            vm.startPrank(actors[a]);
            for (uint256 i; i < 4; i++) {
                tokens[i].approve(address(sol), type(uint256).max);
                tokens[i].approve(address(huff), type(uint256).max);
            }
            vm.stopPrank();
        }
        _seed();
    }

    /// Every actor starts with internal balances and the first two actors with shares of every pool, so
    /// the campaign reaches the successful paths of liquidity and swaps instead of reverting on empty pools.
    function _seed() internal {
        for (uint256 a; a < 3; a++) {
            for (uint256 i; i < 4; i++) {
                _fund(actors[a], tokens[i], 1e25);
                _both("seed", actors[a], abi.encodeCall(IVault.deposit, (address(tokens[i]), 1e25)));
            }
        }
        for (uint256 k; k < 6; k++) {
            (address lo, address hi) = (address(tokens[pairLo[k]]), address(tokens[pairHi[k]]));
            _both("seed", actors[0], abi.encodeCall(IVault.addLiquidityInternal, (lo, hi, 3e23, 3e23, 0, 0, block.timestamp)));
            _both("seed", actors[1], abi.encodeCall(IVault.addLiquidityInternal, (lo, hi, 1e23, 1e23, 0, 0, block.timestamp)));
        }
    }

    // ------------------------------------------------------------ views for the invariants

    function poolIdAt(uint256 k) public view returns (bytes32) {
        return sol.poolId(address(tokens[pairLo[k]]), address(tokens[pairHi[k]]));
    }

    /// the 4 token ids followed by the 6 pool (LP) ids
    function ids() external view returns (uint256[] memory out) {
        out = new uint256[](10);
        for (uint256 i; i < 4; i++) {
            out[i] = uint256(uint160(address(tokens[i])));
        }
        for (uint256 k; k < 6; k++) {
            out[4 + k] = uint256(poolIdAt(k));
        }
    }

    function poolTokens(uint256 k) external view returns (address, address) {
        return (address(tokens[pairLo[k]]), address(tokens[pairHi[k]]));
    }

    // ------------------------------------------------------------ comparison

    function _fail(string memory op, string memory why) internal {
        if (bytes(failure).length == 0) failure = string.concat(op, ": ", why);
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

    /// The same call on both vaults; records success, return data and vault logs differences.
    function _both(string memory op, address from, bytes memory data) internal {
        (bool okS, bytes memory retS, Vm.Log[] memory logsS) = _call(sol, from, data);
        (bool okH, bytes memory retH, Vm.Log[] memory logsH) = _call(huff, from, data);
        calls[keccak256(abi.encode(op, okS))]++;
        if (okS != okH) return _fail(op, "success differs");
        if (keccak256(retS) != keccak256(retH)) return _fail(op, "return or revert data differs");
        if (logsS.length != logsH.length) return _fail(op, "log count differs");
        for (uint256 i; i < logsS.length; i++) {
            if (logsS[i].emitter != address(sol)) continue;
            if (logsH[i].emitter != address(huff)) return _fail(op, "log emitter differs");
            if (keccak256(abi.encode(logsS[i].topics, logsS[i].data)) != keccak256(abi.encode(logsH[i].topics, logsH[i].data))) {
                return _fail(op, "log differs");
            }
        }
    }

    // ------------------------------------------------------------ helpers

    function _actor(uint8 i) internal view returns (address) {
        return actors[i % 3];
    }

    function _tid(uint256 i) internal view returns (uint256) {
        return uint256(uint160(address(tokens[i % 4])));
    }

    /// any id the vault knows: a token or a pool
    function _anyId(uint256 i) internal view returns (uint256) {
        i %= 10;
        return i < 4 ? _tid(i) : uint256(poolIdAt(i - 4));
    }

    /// wallet funds for both vaults: every pull runs twice
    function _fund(address who, MockERC20 t, uint256 amount) internal {
        deal(address(t), who, t.balanceOf(who) + 2 * amount);
    }

    /// an amount to spend from the owner's internal balance of id: a round number, a share of the balance
    /// (up to 120%, so some calls overdraw), or any bounded number (dust and edge values included)
    function _amount(uint256 raw, address owner, uint256 id) internal view returns (uint256) {
        uint256 kind = raw % 4;
        if (kind == 0) return _round(raw);
        if (kind == 3) return bound(raw >> 8, 0, 1e24);
        return sol.balanceOf(owner, id) * ((raw >> 8) % (kind == 1 ? 101 : 121)) / 100;
    }

    /// an amount to pull from a wallet
    function _pull(uint256 raw) internal pure returns (uint256) {
        return raw % 4 == 3 ? bound(raw >> 8, 0, 1e24) : _round(raw);
    }

    /// 1 to 1e6 whole tokens
    function _round(uint256 raw) internal pure returns (uint256) {
        return ((raw >> 8) % 1e6 + 1) * 1e18;
    }

    /// no limit most of the time, otherwise a limit that the trade may or may not meet
    function _min(uint256 raw) internal pure returns (uint256) {
        return raw % 4 == 0 ? ((raw >> 8) % 1e6) * 1e17 : 0;
    }

    function _deadline(uint256 raw) internal view returns (uint256) {
        return raw % 16 == 7 ? block.timestamp - 1 : block.timestamp;
    }

    /// a path of 2 to 4 elements: hops between different tokens, except one path in eight, which is drawn
    /// freely (repeated tokens, so hops without a pool)
    function _path(uint256 seed) internal view returns (address[] memory path) {
        path = new address[](2 + seed % 3);
        bool free = (seed >> 4) % 8 == 0;
        uint256 at = (seed >> 8) % 4;
        for (uint256 i; i < path.length; i++) {
            path[i] = address(tokens[at]);
            at = free ? (seed >> (16 + 8 * i)) % 4 : (at + 1 + (seed >> (16 + 8 * i)) % 3) % 4;
        }
    }

    // ------------------------------------------------------------ ledger actions

    function deposit(uint8 who, uint8 tok, uint256 raw) external {
        address a = _actor(who);
        uint256 amount = _pull(raw);
        _fund(a, tokens[tok % 4], amount);
        _both("deposit", a, abi.encodeCall(IVault.deposit, (address(tokens[tok % 4]), amount)));
    }

    function withdraw(uint8 who, uint256 id, uint256 raw) external {
        address a = _actor(who);
        _both("withdraw", a, abi.encodeCall(IVault.withdraw, (address(tokens[id % 4]), _amount(raw, a, _tid(id)))));
    }

    function transfer(uint8 from, uint8 to, uint256 idSeed, uint256 raw) external {
        address f = _actor(from);
        uint256 id = _anyId(idSeed);
        address r = to % 4 == 3 ? address(0) : _actor(to);
        _both("transfer", f, abi.encodeCall(IVault.transfer, (r, id, _amount(raw, f, id))));
    }

    function transferFrom(uint8 caller, uint8 owner, uint8 to, uint256 idSeed, uint256 raw) external {
        address o = _actor(owner);
        uint256 id = _anyId(idSeed);
        _both(
            "transferFrom",
            _actor(caller),
            abi.encodeCall(IVault.transferFrom, (o, to % 4 == 3 ? address(0) : _actor(to), id, _amount(raw, o, id)))
        );
    }

    function approve(uint8 owner, uint8 spender, uint256 idSeed, uint256 raw) external {
        uint256 amount = raw % 5 == 0 ? type(uint256).max : bound(raw >> 8, 0, 1e24);
        _both("approve", _actor(owner), abi.encodeCall(IVault.approve, (_actor(spender), _anyId(idSeed), amount)));
    }

    function setOperator(uint8 owner, uint8 spender, bool approved) external {
        _both("setOperator", _actor(owner), abi.encodeCall(IVault.setOperator, (_actor(spender), approved)));
    }

    // ------------------------------------------------------------ liquidity

    function addLiquidity(uint8 who, uint8 pair, uint256 raw0, uint256 raw1, uint256 minRaw, bool wallet, uint8 flip)
        external
    {
        address a = _actor(who);
        (MockERC20 t0, MockERC20 t1) = _pair(pair, flip);
        uint256 d0 = _amount(raw0, a, uint256(uint160(address(t0))));
        uint256 d1 = _amount(raw1, a, uint256(uint160(address(t1))));
        if (wallet) {
            _fund(a, t0, d0);
            _fund(a, t1, d1);
        }
        bytes memory data = _addData(wallet, t0, t1, d0, d1, minRaw);
        _both(wallet ? "addLiquidity" : "addLiquidityInternal", a, data);
    }

    function _addData(bool wallet, MockERC20 t0, MockERC20 t1, uint256 d0, uint256 d1, uint256 minRaw)
        internal
        view
        returns (bytes memory)
    {
        uint256 m0 = minRaw % 4 == 0 ? d0 * ((minRaw >> 8) % 60) / 100 : 0;
        uint256 m1 = minRaw % 4 == 1 ? d1 * ((minRaw >> 8) % 60) / 100 : 0;
        uint256 dl = _deadline(minRaw >> 16);
        return wallet
            ? abi.encodeCall(IVault.addLiquidity, (address(t0), address(t1), d0, d1, m0, m1, dl))
            : abi.encodeCall(IVault.addLiquidityInternal, (address(t0), address(t1), d0, d1, m0, m1, dl));
    }

    function removeLiquidity(uint8 who, uint8 pair, uint256 raw, bool wallet, uint8 flip) external {
        address a = _actor(who);
        (MockERC20 t0, MockERC20 t1) = _pair(pair, flip);
        uint256 shares = _amount(raw, a, uint256(sol.poolId(address(t0), address(t1))));
        bytes memory data = _removeData(wallet, t0, t1, shares, raw);
        _both(wallet ? "removeLiquidity" : "removeLiquidityInternal", a, data);
    }

    function _removeData(bool wallet, MockERC20 t0, MockERC20 t1, uint256 shares, uint256 raw)
        internal
        view
        returns (bytes memory)
    {
        uint256 m = _min(raw >> 16);
        uint256 dl = _deadline(raw >> 32);
        return wallet
            ? abi.encodeCall(IVault.removeLiquidity, (address(t0), address(t1), shares, m, 0, dl))
            : abi.encodeCall(IVault.removeLiquidityInternal, (address(t0), address(t1), shares, m, 0, dl));
    }

    /// the pair in sorted order, or flipped one time in eight (the reference then reverts, and so must Huff)
    function _pair(uint8 pair, uint8 flip) internal view returns (MockERC20 t0, MockERC20 t1) {
        uint256 k = pair % 6;
        (t0, t1) = (tokens[pairLo[k]], tokens[pairHi[k]]);
        if (flip % 8 == 0) (t0, t1) = (t1, t0);
    }

    // ------------------------------------------------------------ swaps

    function swapInternal(uint8 who, uint256 pathSeed, uint256 raw, uint256 minOut) external {
        address[] memory path = _path(pathSeed);
        address a = _actor(who);
        _both(
            "swapInternal",
            a,
            abi.encodeCall(
                IVault.swapInternal,
                (path, _amount(raw, a, uint256(uint160(path[0]))), _min(minOut), _deadline(raw >> 64))
            )
        );
    }

    function swapExactIn(uint8 who, uint8 to, uint256 pathSeed, uint256 raw, uint256 minOut) external {
        address[] memory path = _path(pathSeed);
        address a = _actor(who);
        uint256 amount = _pull(raw);
        _fund(a, MockERC20(path[0]), amount);
        _both(
            "swapExactIn",
            a,
            abi.encodeCall(
                IVault.swapExactIn,
                (path, amount, _min(minOut), to % 4 == 3 ? address(0) : _actor(to), _deadline(raw >> 64))
            )
        );
    }

    function swapToInternal(uint8 who, uint256 pathSeed, uint256 raw, uint256 minOut) external {
        address[] memory path = _path(pathSeed);
        address a = _actor(who);
        uint256 amount = _pull(raw);
        _fund(a, MockERC20(path[0]), amount);
        _both(
            "swapToInternal",
            a,
            abi.encodeCall(
                IVault.swapToInternal, (path, amount, _min(minOut), _deadline(raw >> 64))
            )
        );
    }

    function swapFromInternal(uint8 who, uint8 to, uint256 pathSeed, uint256 raw, uint256 minOut) external {
        address[] memory path = _path(pathSeed);
        address a = _actor(who);
        _both(
            "swapFromInternal",
            a,
            abi.encodeCall(
                IVault.swapFromInternal,
                (
                    path,
                    _amount(raw, a, uint256(uint160(path[0]))),
                    _min(minOut),
                    to % 4 == 3 ? address(0) : _actor(to),
                    _deadline(raw >> 64)
                )
            )
        );
    }

    // ------------------------------------------------------------ environment

    /// tokens sent straight to both vaults: nobody owns them
    function donate(uint8 tok, uint256 raw) external {
        MockERC20 t = tokens[tok % 4];
        uint256 amount = bound(raw, 0, 1e24);
        deal(address(t), address(sol), t.balanceOf(address(sol)) + amount);
        deal(address(t), address(huff), t.balanceOf(address(huff)) + amount);
        donated[address(t)] += amount;
    }

    function warp(uint256 dt) external {
        vm.warp(block.timestamp + bound(dt, 0, 3 days));
    }
}

/// Every action runs on the reference and the Huff port; every view of both stays identical.
/// forge test --mc VaultEquivalenceInvariant
contract VaultEquivalenceInvariant is Test {
    EquivalenceHandler h;
    HuffSwapVault sol;
    HuffSwapVault huff;

    function setUp() public {
        sol = new HuffSwapVault();
        huff = HuffSwapVault(deployVault(vm));
        h = new EquivalenceHandler(sol, huff);
        targetContract(address(h));
    }

    /// how often each action succeeded and reverted, to see that the campaign reaches every path
    function afterInvariant() public {
        string[14] memory ops = [
            "deposit",
            "withdraw",
            "transfer",
            "transferFrom",
            "approve",
            "setOperator",
            "addLiquidity",
            "addLiquidityInternal",
            "removeLiquidity",
            "removeLiquidityInternal",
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

    /// same success, return or revert data and vault logs for every action
    /// forge-config: default.invariant.runs = 32
    /// forge-config: default.invariant.depth = 100
    function invariant_everyActionAgrees() public view {
        assertEq(h.failure(), "");
    }

    /// balances (actors and address(0)), allowances, operators, pools, oracles and supplies agree
    /// forge-config: default.invariant.runs = 32
    /// forge-config: default.invariant.depth = 100
    function invariant_everyViewAgrees() public view {
        uint256[] memory ids = h.ids();
        address[4] memory holders = [h.actors(0), h.actors(1), h.actors(2), address(0)];
        for (uint256 i; i < ids.length; i++) {
            assertEq(huff.totalSupply(ids[i]), sol.totalSupply(ids[i]), "totalSupply");
            for (uint256 x; x < 4; x++) {
                assertEq(huff.balanceOf(holders[x], ids[i]), sol.balanceOf(holders[x], ids[i]), "balanceOf");
            }
            for (uint256 x; x < 3; x++) {
                for (uint256 y; y < 3; y++) {
                    assertEq(
                        huff.allowance(holders[x], holders[y], ids[i]),
                        sol.allowance(holders[x], holders[y], ids[i]),
                        "allowance"
                    );
                }
            }
        }
        for (uint256 x; x < 3; x++) {
            for (uint256 y; y < 3; y++) {
                assertEq(huff.isOperator(holders[x], holders[y]), sol.isOperator(holders[x], holders[y]), "isOperator");
            }
        }
        for (uint256 k; k < 6; k++) {
            bytes32 pid = h.poolIdAt(k);
            (uint112 s0, uint112 s1, uint32 st) = sol.pools(pid);
            (uint112 h0, uint112 h1, uint32 ht) = huff.pools(pid);
            assertEq(h0, s0, "reserve0");
            assertEq(h1, s1, "reserve1");
            assertEq(ht, st, "timestamp");
            (uint256 sp0, uint256 sp1) = sol.oracles(pid);
            (uint256 hp0, uint256 hp1) = huff.oracles(pid);
            assertEq(hp0, sp0, "price0");
            assertEq(hp1, sp1, "price1");
        }
    }

    /// each vault holds exactly what it owes: internal balances, reserves, plus what was donated to it
    /// forge-config: default.invariant.runs = 32
    /// forge-config: default.invariant.depth = 100
    function invariant_bothVaultsExactlySolvent() public view {
        _solvent(sol);
        _solvent(huff);
    }

    function _solvent(HuffSwapVault v) internal view {
        for (uint256 i; i < 4; i++) {
            MockERC20 t = h.tokens(i);
            uint256 owed = h.donated(address(t));
            for (uint256 a; a < 3; a++) {
                owed += v.balanceOf(h.actors(a), uint256(uint160(address(t))));
            }
            for (uint256 k; k < 6; k++) {
                (address lo, address hi) = h.poolTokens(k);
                (uint112 r0, uint112 r1,) = v.pools(h.poolIdAt(k));
                if (lo == address(t)) owed += r0;
                if (hi == address(t)) owed += r1;
            }
            assertEq(t.balanceOf(address(v)), owed, "vault balance != owed");
        }
    }
}
