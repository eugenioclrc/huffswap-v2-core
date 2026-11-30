// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {SymTest} from "halmos-cheatcodes/SymTest.sol";
import {Test} from "forge-std/Test.sol";
import {deployPair} from "../Deploy.sol";

interface IPair {
    function transfer(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
    function allowance(address, address) external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function transferAndCall(address, uint256) external returns (bool);
    function approveAndCall(address, uint256) external returns (bool);
    function mint(address) external returns (uint256);
    function burn(address) external returns (uint256, uint256);
    function swap(uint256, uint256, address, bytes calldata) external;
    function skim(address) external;
    function sync() external;
    function getReserves() external view returns (uint112, uint112, uint32);
}

/// Standard ERC20 whose behavior the checks can bend: return false, re-enter the pair, or
/// return nothing from balanceOf.
contract SymToken {
    mapping(address => uint256) internal _bal;
    bool public returnFalse;
    bool public reenter;
    bool public reentered;
    bool public shortBalanceOf;
    bytes public reenterCall = abi.encodeWithSignature("sync()");

    function set(address a, uint256 v) external {
        _bal[a] = v;
    }

    function setReenterCall(bytes calldata data) external {
        reenterCall = data;
    }

    function setFlags(bool _returnFalse, bool _reenter, bool _short) external {
        returnFalse = _returnFalse;
        reenter = _reenter;
        shortBalanceOf = _short;
    }

    function balanceOf(address a) external view returns (uint256 v) {
        v = _bal[a];
        if (shortBalanceOf) assembly { return(0, 0) }
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (reenter) {
            (bool ok,) = msg.sender.call(reenterCall);
            reentered = ok;
        }
        if (returnFalse) return false;
        _bal[msg.sender] -= amount;
        _bal[to] += amount;
        return true;
    }
}

/// Accepts every ERC1363 callback
contract Receiver1363 {
    function onTransferReceived(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return this.onTransferReceived.selector;
    }

    function onApprovalReceived(address, uint256, bytes calldata) external pure returns (bytes4) {
        return this.onApprovalReceived.selector;
    }
}

/// Symbolic checks on the real pair (src/LPToken.huff). Every check starts from a symbolic state
/// (storage written with symbolic values that satisfy the stated invariants) and runs one call, so a
/// PASS is an inductive step: the invariant holds after any single call from any such state.
/// check_* must PASS; cex_* are the counterexamples found (they FAIL until fixed); slow_* need z3.
/// Run through formal-verification.sh.
contract PairHalmosTest is Test, SymTest {
    uint256 constant TS = 1 << 160;
    uint256 constant KLAST = TS + 1;
    uint256 constant PACKED = TS + 2;
    uint256 constant P0 = TS + 3;
    uint256 constant P1 = TS + 4;
    uint256 constant MAX112 = (1 << 112) - 1;
    uint256 constant MINLIQ = 1000;
    address constant FACTORY = address(0xFAC);

    SymToken t0;
    SymToken t1;
    address pair;
    Receiver1363 receiver;

    struct S {
        uint256 r0;
        uint256 r1;
        uint256 tsl;
        uint256 ts;
        uint256 kl;
        uint256 c0;
        uint256 c1;
        uint256 b0;
        uint256 b1;
    }

    function setUp() public virtual {
        t0 = new SymToken();
        t1 = new SymToken();
        pair = _deploy(address(t0), address(t1));
        receiver = new Receiver1363();
    }

    function _deploy(address a, address b) internal virtual returns (address) {
        return deployPair(vm, "src/LPToken.huff", FACTORY, a, b);
    }

    // ---------------------------------------------------------------- helpers

    function _st(uint256 slot, uint256 v) internal {
        vm.store(pair, bytes32(slot), bytes32(v));
    }

    function _ld(uint256 slot) internal view returns (uint256) {
        return uint256(vm.load(pair, bytes32(slot)));
    }

    function _a(address a) internal pure returns (uint256) {
        return uint256(uint160(a));
    }

    function _sym(string memory n) internal returns (uint256) {
        return svm.createUint256(n);
    }

    function _allowSlot(address owner, address spender) internal pure returns (uint256) {
        return uint256(keccak256(abi.encode(spender, owner)));
    }

    /// an arbitrary slot with an arbitrary value; written first so later writes win on aliasing
    function _frame() internal returns (uint256 s, uint256 v) {
        s = _sym("frameSlot");
        v = _sym("frameValue");
        _st(s, v);
    }

    function _isFixed(uint256 s) internal pure returns (bool) {
        return s >= TS && s <= P1;
    }

    /// symbolic AMM state; assumes the reachable-state invariants (Inv) it states
    function _amm() internal returns (S memory x) {
        x.r0 = svm.createUint(112, "r0");
        x.r1 = svm.createUint(112, "r1");
        x.tsl = svm.createUint(32, "blockTimestampLast");
        _st(PACKED, x.r0 | (x.r1 << 112) | (x.tsl << 224));
        x.ts = _sym("totalSupply");
        x.kl = _sym("kLast");
        x.c0 = _sym("price0Cumulative");
        x.c1 = _sym("price1Cumulative");
        _st(TS, x.ts);
        _st(KLAST, x.kl);
        _st(P0, x.c0);
        _st(P1, x.c1);
        x.b0 = _sym("token0.balanceOf(pair)");
        x.b1 = _sym("token1.balanceOf(pair)");
        t0.set(pair, x.b0);
        t1.set(pair, x.b1);
        vm.warp(svm.createUint(64, "timestamp"));
        // Inv: standard tokens, so the pair holds at least its reserves
        vm.assume(x.b0 >= x.r0 && x.b1 >= x.r1);
        // Inv: no supply means no kLast; supply means locked liquidity and non-empty reserves
        if (x.ts == 0) vm.assume(x.kl == 0);
        else vm.assume(x.ts >= MINLIQ && x.r0 > 0 && x.r1 > 0);
    }

    /// LP balances of a set of accounts, each counted once; assumes they fit in totalSupply (Inv)
    function _lpSum(address[] memory who, uint256 ts) internal view returns (uint256 sum) {
        for (uint256 i; i < who.length; i++) {
            bool dup;
            for (uint256 j; j < i; j++) {
                if (who[j] == who[i]) dup = true;
            }
            if (dup) continue;
            uint256 b = _ld(_a(who[i]));
            vm.assume(b <= ts - sum);
            sum += b;
        }
    }

    function _lpSumPost(address[] memory who) internal view returns (uint256 sum) {
        for (uint256 i; i < who.length; i++) {
            bool dup;
            for (uint256 j; j < i; j++) {
                if (who[j] == who[i]) dup = true;
            }
            if (!dup) {
                unchecked {
                    sum += _ld(_a(who[i]));
                }
            }
        }
    }

    function _reservesMatchBalances() internal view {
        (uint112 r0, uint112 r1, uint32 t) = IPair(pair).getReserves();
        assert(r0 == t0.balanceOf(pair) && r1 == t1.balanceOf(pair));
        assert(t == uint32(block.timestamp));
    }

    // ---------------------------------------------------------------- LP token

    /// transfer conserves totalSupply, moves exactly amount, touches no other slot, reverts iff
    /// the balance is too low; the to address may carry dirty upper bits
    function check_transfer(address from, uint256 rawTo, uint256 amount) public {
        address to = address(uint160(rawTo));
        (uint256 s, uint256 v) = _frame();
        vm.assume(s != _a(from) && s != _a(to) && s != TS);
        uint256 ts = _sym("ts");
        uint256 bt = _sym("bt");
        uint256 bf = _sym("bf");
        _st(TS, ts);
        _st(_a(to), bt);
        _st(_a(from), bf);
        if (from == to) bt = bf;
        vm.assume(bf <= ts && bt <= ts);
        if (from != to) vm.assume(bf <= ts - bt);

        vm.prank(from);
        (bool ok,) = pair.call(abi.encodeWithSelector(IPair.transfer.selector, rawTo, amount));
        assert(ok == (amount <= bf));
        if (!ok) return;
        assert(_ld(TS) == ts);
        assert(_ld(s) == v);
        if (from == to) {
            assert(_ld(_a(from)) == bf);
        } else {
            assert(_ld(_a(from)) == bf - amount);
            assert(_ld(_a(to)) == bt + amount);
        }
    }

    /// transferFrom: same as transfer plus allowance spent unless infinite
    function check_transferFrom(address spender, uint256 rawFrom, uint256 rawTo, uint256 amount) public {
        address from = address(uint160(rawFrom));
        address to = address(uint160(rawTo));
        uint256 aslot = _allowSlot(from, spender);
        // hash assumption: an allowance slot is neither an address nor a fixed slot
        vm.assume(aslot > P1);
        (uint256 s, uint256 v) = _frame();
        vm.assume(s != _a(from) && s != _a(to) && s != TS && s != aslot);
        uint256 ts = _sym("ts");
        uint256 al = _sym("allowance");
        uint256 bt = _sym("bt");
        uint256 bf = _sym("bf");
        _st(TS, ts);
        _st(aslot, al);
        _st(_a(to), bt);
        _st(_a(from), bf);
        if (from == to) bt = bf;
        vm.assume(bf <= ts && bt <= ts);
        if (from != to) vm.assume(bf <= ts - bt);

        vm.prank(spender);
        (bool ok,) = pair.call(abi.encodeWithSelector(IPair.transferFrom.selector, rawFrom, rawTo, amount));
        assert(ok == (amount <= bf && (al == type(uint256).max || amount <= al)));
        if (!ok) return;
        assert(_ld(aslot) == (al == type(uint256).max ? al : al - amount));
        assert(_ld(TS) == ts);
        assert(_ld(s) == v);
        if (from == to) {
            assert(_ld(_a(from)) == bf);
        } else {
            assert(_ld(_a(from)) == bf - amount);
            assert(_ld(_a(to)) == bt + amount);
        }
    }

    /// approve writes exactly one slot
    function check_approveFrame(address owner, address spender, uint256 amount) public {
        uint256 aslot = _allowSlot(owner, spender);
        (uint256 s, uint256 v) = _frame();
        vm.assume(s != aslot);
        vm.prank(owner);
        assert(IPair(pair).approve(spender, amount));
        assert(_ld(aslot) == amount);
        assert(_ld(s) == v);
    }

    /// ERC1363 transferAndCall / transferFromAndCall to an accepting receiver: same accounting and
    /// frame as transfer / transferFrom
    function check_transferAndCall(address from, uint256 amount, bool withData) public {
        address to = address(receiver);
        (uint256 s, uint256 v) = _frame();
        vm.assume(s != _a(from) && s != _a(to) && s != TS);
        uint256 ts = _sym("ts");
        uint256 bt = _sym("bt");
        uint256 bf = _sym("bf");
        _st(TS, ts);
        _st(_a(to), bt);
        _st(_a(from), bf);
        if (from == to) bt = bf;
        vm.assume(bf <= ts && bt <= ts);
        if (from != to) vm.assume(bf <= ts - bt);
        vm.prank(from);
        (bool ok,) = withData
            ? pair.call(abi.encodeWithSignature("transferAndCall(address,uint256,bytes)", to, amount, hex"1234"))
            : pair.call(abi.encodeWithSignature("transferAndCall(address,uint256)", to, amount));
        assert(ok == (amount <= bf));
        if (!ok) return;
        assert(_ld(TS) == ts);
        assert(_ld(s) == v);
        if (from != to) {
            assert(_ld(_a(from)) == bf - amount);
            assert(_ld(_a(to)) == bt + amount);
        }
    }

    function check_transferFromAndCall(address spender, address from, uint256 amount) public {
        address to = address(receiver);
        uint256 aslot = _allowSlot(from, spender);
        vm.assume(aslot > P1);
        (uint256 s, uint256 v) = _frame();
        vm.assume(s != _a(from) && s != _a(to) && s != TS && s != aslot);
        uint256 ts = _sym("ts");
        uint256 al = _sym("allowance");
        uint256 bt = _sym("bt");
        uint256 bf = _sym("bf");
        _st(TS, ts);
        _st(aslot, al);
        _st(_a(to), bt);
        _st(_a(from), bf);
        if (from == to) bt = bf;
        vm.assume(bf <= ts && bt <= ts);
        if (from != to) vm.assume(bf <= ts - bt);
        vm.prank(spender);
        (bool ok,) = pair.call(abi.encodeWithSignature("transferFromAndCall(address,address,uint256)", from, to, amount));
        assert(ok == (amount <= bf && (al == type(uint256).max || amount <= al)));
        if (!ok) return;
        assert(_ld(aslot) == (al == type(uint256).max ? al : al - amount));
        assert(_ld(TS) == ts);
        assert(_ld(s) == v);
        if (from != to) {
            assert(_ld(_a(from)) == bf - amount);
            assert(_ld(_a(to)) == bt + amount);
        }
    }

    function check_approveAndCall(address owner, uint256 amount) public {
        address spender = address(receiver);
        uint256 aslot = _allowSlot(owner, spender);
        (uint256 s, uint256 v) = _frame();
        vm.assume(s != aslot);
        vm.prank(owner);
        (bool ok,) = pair.call(abi.encodeWithSignature("approveAndCall(address,uint256)", spender, amount));
        assert(ok);
        assert(_ld(aslot) == amount);
        assert(_ld(s) == v);
    }

    /// transferFromAndCall to an address without code reverts for every caller
    function check_transferFromAndCallToNoCode(address from, address to, uint256 amount) public {
        vm.assume(to.code.length == 0 && uint160(to) > 0xffff);
        _st(TS, type(uint256).max);
        _st(_a(from), amount);
        _st(_allowSlot(from, address(this)), type(uint256).max);
        (bool ok,) = pair.call(abi.encodeWithSignature("transferFromAndCall(address,address,uint256)", from, to, amount));
        assert(!ok);
    }

    /// Solidity (and UniswapV2Pair) clean address arguments: approve(spender) with dirty upper
    /// bits sets the allowance of address(uint160(spender))
    function cex_approveCleansSpender(address owner, uint256 rawSpender, uint256 amount) public {
        vm.prank(owner);
        (bool ok,) = pair.call(abi.encodeWithSelector(IPair.approve.selector, rawSpender, amount));
        assert(ok);
        assert(IPair(pair).allowance(owner, address(uint160(rawSpender))) == amount);
    }

    /// balanceOf(owner) with dirty upper bits reads the balance of address(uint160(owner))
    function cex_balanceOfCleansOwner(uint256 rawOwner) public {
        _st(TS, _sym("ts"));
        _st(KLAST, _sym("kLast"));
        _st(PACKED, _sym("packed"));
        uint256 b = _sym("b");
        _st(_a(address(uint160(rawOwner))), b);
        (bool ok, bytes memory ret) = pair.staticcall(abi.encodeWithSelector(IPair.balanceOf.selector, rawOwner));
        assert(ok && abi.decode(ret, (uint256)) == b);
    }

    /// ERC1363: transferAndCall to an address without code must revert (it cannot accept)
    function cex_transferAndCallToNoCode(address from, address to, uint256 amount) public {
        vm.assume(to.code.length == 0 && uint160(to) > 0xffff);
        _st(TS, type(uint256).max);
        _st(_a(from), amount);
        vm.prank(from);
        (bool ok,) = pair.call(abi.encodeWithSelector(IPair.transferAndCall.selector, to, amount));
        assert(!ok);
    }

    /// same, for callers that can exist (the stale-memory compare only passes for caller < 2^32)
    function check_transferAndCallToNoCodeRealCaller(address from, address to, uint256 amount) public {
        vm.assume(uint160(from) > type(uint32).max);
        cex_transferAndCallToNoCode(from, to, amount);
    }

    function check_approveAndCallToNoCodeRealCaller(address owner, address spender, uint256 amount) public {
        vm.assume(uint160(owner) > type(uint32).max);
        cex_approveAndCallToNoCode(owner, spender, amount);
    }

    /// ERC1363: approveAndCall to an address without code must revert
    function cex_approveAndCallToNoCode(address owner, address spender, uint256 amount) public {
        vm.assume(spender.code.length == 0 && uint160(spender) > 0xffff);
        vm.prank(owner);
        (bool ok,) = pair.call(abi.encodeWithSelector(IPair.approveAndCall.selector, spender, amount));
        assert(!ok);
    }

    // ---------------------------------------------------------------- dispatcher

    /// any call with value reverts with NonPayable() (unknown selectors: see test/Dispatcher.t.sol,
    /// halmos cannot follow the jumptable's symbolic JUMP)
    function check_nonPayable(bytes4 sel, uint256 value) public {
        vm.assume(value > 0);
        vm.deal(address(this), value);
        (bool ok, bytes memory ret) = pair.call{value: value}(abi.encodePacked(sel, new bytes(0xa0)));
        assert(!ok && keccak256(ret) == keccak256(abi.encodeWithSignature("NonPayable()")));
    }

    // ---------------------------------------------------------------- AMM

    /// sync: reserves = balances, timestamp = now, accumulators follow UniswapV2's _update
    /// exactly (including the skip when no time elapsed and when a reserve is 0), nothing else
    /// changes, the lock is released
    function check_sync() public {
        (uint256 s, uint256 v) = _frame();
        vm.assume(!_isFixed(s));
        S memory x = _amm();
        (bool ok,) = pair.call(abi.encodeWithSelector(IPair.sync.selector));
        assert(ok == (x.b0 > 0 && x.b1 > 0 && x.b0 <= MAX112 && x.b1 <= MAX112));
        if (!ok) return;
        _reservesMatchBalances();
        unchecked {
            uint32 elapsed = uint32(block.timestamp) - uint32(x.tsl);
            uint256 e0;
            uint256 e1;
            if (elapsed > 0 && x.r0 != 0 && x.r1 != 0) {
                e0 = ((x.r1 << 112) / x.r0) * elapsed;
                e1 = ((x.r0 << 112) / x.r1) * elapsed;
            }
            assert(_ld(P0) == x.c0 + e0);
            assert(_ld(P1) == x.c1 + e1);
        }
        assert(_ld(TS) == x.ts && _ld(KLAST) == x.kl);
        assert(_ld(s) == v);
        (ok,) = pair.call(abi.encodeWithSelector(IPair.sync.selector));
        assert(ok);
    }

    /// skim: sends exactly the excess, leaves balances = reserves, writes no storage
    function check_skim(uint256 rawTo) public {
        address to = address(uint160(rawTo));
        vm.assume(to != address(t0) && to != address(t1));
        (uint256 s, uint256 v) = _frame();
        vm.assume(!_isFixed(s));
        S memory x = _amm();
        uint256 to0 = to == pair ? x.b0 : t0.balanceOf(to);
        (bool ok,) = pair.call(abi.encodeWithSelector(IPair.skim.selector, rawTo));
        if (!ok) return;
        if (to != pair) {
            assert(t0.balanceOf(pair) == x.r0 && t1.balanceOf(pair) == x.r1);
            assert(t0.balanceOf(to) == to0 + (x.b0 - x.r0));
        }
        assert(_ld(s) == v);
        assert(_ld(PACKED) == (x.r0 | (x.r1 << 112) | (x.tsl << 224)));
        assert(_ld(TS) == x.ts && _ld(KLAST) == x.kl && _ld(P0) == x.c0 && _ld(P1) == x.c1);
    }

    /// mint: totalSupply grows by exactly what the touched accounts receive, MINIMUM_LIQUIDITY
    /// stays locked, reserves = balances, kLast = reserve0 * reserve1, Inv holds afterwards, and
    /// no other slot is written (the to address may carry dirty upper bits)
    function check_mint(uint256 rawTo) public {
        address to = address(uint160(rawTo));
        (uint256 s, uint256 v) = _frame();
        vm.assume(!_isFixed(s) && s != _a(to) && s != _a(FACTORY) && s != 0);
        S memory x = _amm();
        _st(0, _sym("lp[0]"));
        _st(_a(FACTORY), _sym("lp[factory]"));
        _st(_a(to), _sym("lp[to]"));
        address[] memory who = new address[](3);
        who[0] = address(0);
        who[1] = FACTORY;
        who[2] = to;
        uint256 pre = _lpSum(who, x.ts);
        uint256 z0 = _ld(0);
        if (x.ts == 0) vm.assume(pre == 0);
        else vm.assume(z0 >= MINLIQ);
        uint256 t0Pre = _ld(_a(to));

        (bool ok, bytes memory ret) = pair.call(abi.encodeWithSelector(IPair.mint.selector, rawTo));
        if (!ok) return;
        uint256 liq = abi.decode(ret, (uint256));
        uint256 ts2 = _ld(TS);
        unchecked {
            assert(ts2 - x.ts == _lpSumPost(who) - pre);
        }
        assert(ts2 > x.ts && ts2 >= MINLIQ);
        assert(_ld(0) >= MINLIQ && _ld(0) >= z0);
        if (to != address(0) && to != FACTORY) assert(_ld(_a(to)) == t0Pre + liq);
        _reservesMatchBalances();
        assert(x.b0 > 0 && x.b1 > 0);
        assert(_ld(KLAST) == x.b0 * x.b1);
        assert(_ld(s) == v);
    }

    /// check_mint restricted to a pair that already has supply and no protocol fee due (no SQRT),
    /// so it also finishes on the pre-review bytecode
    function check_mintFrame(uint256 rawTo) public {
        address to = address(uint160(rawTo));
        (uint256 s, uint256 v) = _frame();
        vm.assume(!_isFixed(s) && s != _a(to) && s != 0);
        S memory x = _amm();
        vm.assume(x.ts > 0 && x.kl == 0);
        uint256 bt = _sym("lp[to]");
        _st(_a(to), bt);
        vm.assume(bt <= x.ts);
        (bool ok,) = pair.call(abi.encodeWithSelector(IPair.mint.selector, rawTo));
        if (!ok) return;
        unchecked {
            assert(_ld(TS) - x.ts == _ld(_a(to)) - bt);
        }
        assert(_ld(s) == v);
    }

    /// burn: burns exactly the pair's own LP (plus the fee mint to the factory), never touches
    /// the locked liquidity, pays out less than the whole pool, reserves = balances,
    /// kLast = reserve0 * reserve1
    function check_burn(uint256 rawTo) public {
        address to = address(uint160(rawTo));
        vm.assume(to != pair && to != address(t0) && to != address(t1));
        (uint256 s, uint256 v) = _frame();
        vm.assume(!_isFixed(s) && s != _a(pair) && s != _a(FACTORY) && s != 0);
        S memory x = _amm();
        vm.assume(x.ts > 0);
        _st(0, _sym("lp[0]"));
        _st(_a(FACTORY), _sym("lp[factory]"));
        _st(_a(pair), _sym("lp[pair]"));
        address[] memory who = new address[](3);
        who[0] = address(0);
        who[1] = FACTORY;
        who[2] = pair;
        _lpSum(who, x.ts);
        uint256 z0 = _ld(0);
        uint256 lp = _ld(_a(pair));
        uint256 fac = _ld(_a(FACTORY));
        vm.assume(z0 >= MINLIQ);

        (bool ok, bytes memory ret) = pair.call(abi.encodeWithSelector(IPair.burn.selector, rawTo));
        if (!ok) return;
        (uint256 a0, uint256 a1) = abi.decode(ret, (uint256, uint256));
        assert(_ld(_a(pair)) == 0);
        assert(_ld(0) == z0);
        uint256 fee = _ld(_a(FACTORY)) - fac;
        assert(_ld(TS) + lp == x.ts + fee);
        assert(a0 > 0 && a1 > 0);
        assert(t0.balanceOf(pair) == x.b0 - a0 && t1.balanceOf(pair) == x.b1 - a1);
        _reservesMatchBalances();
        assert(_ld(TS) >= MINLIQ);
        assert(_ld(s) == v);
    }

    /// swap: reserves = balances afterwards, LP state untouched, and the UniswapV2 fee-adjusted
    /// K inequality holds (balance0Adjusted * balance1Adjusted >= reserve0 * reserve1 * 1000^2)
    function check_swap(uint256 a0o, uint256 a1o, uint256 rawTo) public {
        address to = address(uint160(rawTo));
        vm.assume(to != pair);
        (uint256 s, uint256 v) = _frame();
        vm.assume(!_isFixed(s));
        S memory x = _amm();
        (bool ok,) = pair.call(abi.encodeWithSelector(IPair.swap.selector, a0o, a1o, rawTo, ""));
        if (!ok) return;
        _reservesMatchBalances();
        assert(a0o < x.r0 && a1o < x.r1);
        assert(_ld(TS) == x.ts && _ld(KLAST) == x.kl);
        assert(_ld(s) == v);
    }

    /// the K inequality alone (nonlinear): reserves bounded to 2^bits so the solver can finish
    function slow_swapK(uint256 a0o, uint256 a1o) public {
        S memory x = _amm();
        vm.assume(x.b0 < 1 << 48 && x.b1 < 1 << 48);
        (bool ok,) = pair.call(abi.encodeWithSelector(IPair.swap.selector, a0o, a1o, address(0xBEEF), ""));
        if (!ok) return;
        uint256 n0 = t0.balanceOf(pair);
        uint256 n1 = t1.balanceOf(pair);
        uint256 in0 = n0 > x.r0 - a0o ? n0 - (x.r0 - a0o) : 0;
        uint256 in1 = n1 > x.r1 - a1o ? n1 - (x.r1 - a1o) : 0;
        assert(in0 > 0 || in1 > 0);
        assert((n0 * 1000 - in0 * 3) * (n1 * 1000 - in1 * 3) >= x.r0 * x.r1 * 1_000_000);
    }

    /// a token transfer that returns false makes the pair call revert
    function check_skimFalseReturningToken(uint256 rawTo) public {
        address to = address(uint160(rawTo));
        vm.assume(to != pair && to != address(t0) && to != address(t1));
        S memory x = _amm();
        vm.assume(x.b0 > x.r0);
        t0.setFlags(true, false, false);
        (bool ok,) = pair.call(abi.encodeWithSelector(IPair.skim.selector, rawTo));
        assert(!ok);
    }

    /// none of mint/burn/swap/skim/sync can be re-entered from the token transfer made inside
    /// skim, swap or burn (the lock is shared)
    function check_reentrancyFromToken(uint8 op, uint8 inner, uint256 a0o) public {
        S memory x = _amm();
        vm.assume(x.b0 > x.r0);
        address me = address(0xBEEF);
        bytes memory call_;
        if (inner == 0) call_ = abi.encodeWithSelector(IPair.sync.selector);
        else if (inner == 1) call_ = abi.encodeWithSelector(IPair.skim.selector, me);
        else if (inner == 2) call_ = abi.encodeWithSelector(IPair.mint.selector, me);
        else if (inner == 3) call_ = abi.encodeWithSelector(IPair.burn.selector, me);
        else call_ = abi.encodeWithSelector(IPair.swap.selector, 0, 1, me, "");
        t0.setReenterCall(call_);
        t0.setFlags(false, true, false);
        address to = address(0xBEEF);
        if (op == 0) pair.call(abi.encodeWithSelector(IPair.skim.selector, to));
        else if (op == 1) pair.call(abi.encodeWithSelector(IPair.swap.selector, a0o, 0, to, ""));
        else {
            _st(_a(pair), _sym("lp[pair]"));
            pair.call(abi.encodeWithSelector(IPair.burn.selector, to));
        }
        assert(!t0.reentered());
    }

    /// a token whose balanceOf returns no data (or has no code) makes every pair call that reads
    /// balances revert, like UniswapV2's abi decoding does
    function cex_shortBalanceOfReverts(uint8 op, uint256 rawTo) public {
        address to = address(uint160(rawTo));
        vm.assume(to != pair && to != address(t0) && to != address(t1));
        S memory x = _amm();
        x;
        t0.setFlags(false, false, true);
        bool ok;
        if (op == 0) (ok,) = pair.call(abi.encodeWithSelector(IPair.sync.selector));
        else if (op == 1) (ok,) = pair.call(abi.encodeWithSelector(IPair.skim.selector, rawTo));
        else if (op == 2) (ok,) = pair.call(abi.encodeWithSelector(IPair.mint.selector, rawTo));
        else if (op == 3) (ok,) = pair.call(abi.encodeWithSelector(IPair.burn.selector, rawTo));
        else (ok,) = pair.call(abi.encodeWithSelector(IPair.swap.selector, 0, 1, rawTo, ""));
        assert(!ok);
    }
}

/// The same checks against the pair before this review (commit b9c2d9b): the harness must find
/// the bugs fixed since then (dirty to in mint, false-returning tokens).
contract PairHalmosOldTest is PairHalmosTest {
    function _deploy(address a, address b) internal override returns (address p) {
        string[] memory cmd = new string[](3);
        cmd[0] = "bash";
        cmd[1] = "-c";
        cmd[2] = "git show b9c2d9b:pair.bytecode | grep -o '[0-9a-f]\\{100,\\}'";
        bytes memory code = abi.encodePacked(vm.ffi(cmd), abi.encode(FACTORY, a, b));
        assembly {
            p := create(0, add(code, 0x20), mload(code))
        }
        require(p != address(0));
    }
}
