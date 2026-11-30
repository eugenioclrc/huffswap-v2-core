// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {MockERC20} from "forge-std/mocks/MockERC20.sol";
import {deployPair, PairDeployer} from "./Deploy.sol";
import {ILPToken} from "src/interfaces/ILPToken.sol";
import {IERC20} from "src/interfaces/IERC20.sol";

/// snapshotState/revertToState (not in this forge-std's Vm interface yet)
interface VmState {
    function snapshotState() external returns (uint256);
    function revertToState(uint256) external returns (bool);
}

/// Token that can return false from transfer or nothing from balanceOf
contract OddToken {
    mapping(address => uint256) public bal;
    bool public falseOnTransfer;
    bool public emptyBalanceOf;

    function set(address a, uint256 v) external {
        bal[a] = v;
    }

    function setModes(bool _falseOnTransfer, bool _emptyBalanceOf) external {
        falseOnTransfer = _falseOnTransfer;
        emptyBalanceOf = _emptyBalanceOf;
    }

    function balanceOf(address a) external view returns (uint256 v) {
        v = bal[a];
        if (emptyBalanceOf) assembly { return(0, 0) }
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (falseOnTransfer) return false;
        bal[msg.sender] -= amount;
        bal[to] += amount;
        return true;
    }
}

/// Accepts every ERC1363 callback
contract AcceptingReceiver {
    function onTransferReceived(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return this.onTransferReceived.selector;
    }

    function onApprovalReceived(address, uint256, bytes calldata) external pure returns (bytes4) {
        return this.onApprovalReceived.selector;
    }
}

/// uniswapV2Call receiver: records the arguments each pair passed and repays with the 0.3% fee
contract FlashRecorder {
    mapping(address => bytes32) public seen;

    function uniswapV2Call(address sender, uint256 a0, uint256 a1, bytes calldata data) external {
        seen[msg.sender] = keccak256(abi.encode(sender, a0, a1, data));
        if (a0 > 0) IERC20(ILPToken(msg.sender).token0()).transfer(msg.sender, a0 * 1004 / 1000 + 1);
        if (a1 > 0) IERC20(ILPToken(msg.sender).token1()).transfer(msg.sender, a1 * 1004 / 1000 + 1);
    }
}

/// One property per bug ever fixed in the pair, as a fuzz test over the inputs that triggered it.
/// Most compare HuffSwap against UniswapV2Pair: same outcome, return data, logs and state.
///
/// To see a property catch its bug, point the suite at an older pair:
///   REGRESSION_REV=b9c2d9b REGRESSION_CTOR_ARGS=true forge test --mc RegressionsTest   (bugs fixed in 6fbe75f)
///   REGRESSION_REV=6b62870 forge test --mc RegressionsTest                             (C1-C3)
contract RegressionsTest is Test {
    address constant FACTORY = 0xc00FFEC00ffEc00FfEC00fFeC00fFEc00ffeC00f;
    address constant TOKEN0 = 0xBEeFbeefbEefbeEFbeEfbEEfBEeFbeEfBeEfBeef;
    address constant TOKEN1 = 0xC0Dec0dec0DeC0Dec0dEc0DEC0DEC0DEC0DEC0dE;
    VmState constant vmState = VmState(address(uint160(uint256(keccak256("hevm cheat code")))));

    ILPToken huff;
    ILPToken uni;
    address factoryUni = makeAddr("FACTORY_UNI");
    address lp = makeAddr("LP");
    address alice = makeAddr("ALICE");
    AcceptingReceiver receiver = new AcceptingReceiver();
    FlashRecorder recorder = new FlashRecorder();

    struct Out {
        bool ok;
        bytes ret;
        Vm.Log[] logs;
    }

    function setUp() public {
        huff = ILPToken(_deployHuff(TOKEN0, TOKEN1));
        vm.mockCall(factoryUni, abi.encodeWithSignature("feeTo()"), abi.encode(factoryUni));
        vm.startPrank(factoryUni);
        uni = ILPToken(deployCode("test/UniswapV2Pair.json"));
        (bool s,) = address(uni).call(abi.encodeWithSignature("initialize(address,address)", TOKEN0, TOKEN1));
        require(s);
        vm.stopPrank();

        address mock = address(new MockERC20());
        vm.etch(TOKEN0, mock.code);
        vm.etch(TOKEN1, mock.code);
        MockERC20(TOKEN0).initialize("Token 0", "tkn0", 18);
        MockERC20(TOKEN1).initialize("Token 1", "tkn1", 18);
        deal(TOKEN0, address(this), type(uint128).max);
        deal(TOKEN1, address(this), type(uint128).max);
        deal(TOKEN0, address(recorder), type(uint112).max);
        deal(TOKEN1, address(recorder), type(uint112).max);

        _fund(1000 ether, 1000 ether);
        (Out memory u, Out memory h) = _both(abi.encodeWithSignature("mint(address)", lp));
        require(u.ok && h.ok);
        vm.warp(block.timestamp + 12);
    }

    // ------------------------------------------------------------ helpers

    /// the pair under test: this tree, or REGRESSION_REV's pair.bytecode
    function _deployHuff(address t0, address t1) internal returns (address p) {
        string memory rev = vm.envOr("REGRESSION_REV", string(""));
        if (bytes(rev).length == 0) return deployPair(vm, "src/LPToken.huff", FACTORY, t0, t1);
        string[] memory cmd = new string[](3);
        cmd[0] = "bash";
        cmd[1] = "-c";
        cmd[2] = string.concat("git show ", rev, ":pair.bytecode | grep -o '[0-9a-f]\\{100,\\}'");
        bytes memory init = vm.ffi(cmd);
        if (vm.envOr("REGRESSION_CTOR_ARGS", false)) {
            bytes memory code = abi.encodePacked(init, abi.encode(FACTORY, t0, t1));
            assembly {
                p := create(0, add(code, 0x20), mload(code))
            }
        } else {
            if (FACTORY.code.length == 0) vm.etch(FACTORY, address(new PairDeployer()).code);
            p = PairDeployer(FACTORY).deploy(init, t0, t1);
        }
        require(p != address(0), "deploy");
    }

    function _fund(uint256 a0, uint256 a1) internal {
        if (a0 > 0) {
            IERC20(TOKEN0).transfer(address(uni), a0);
            IERC20(TOKEN0).transfer(address(huff), a0);
        }
        if (a1 > 0) {
            IERC20(TOKEN1).transfer(address(uni), a1);
            IERC20(TOKEN1).transfer(address(huff), a1);
        }
    }

    function _call(address p, bytes memory data) internal returns (Out memory o) {
        vm.recordLogs();
        (o.ok, o.ret) = p.call(data);
        o.logs = vm.getRecordedLogs();
    }

    function _both(bytes memory data) internal returns (Out memory u, Out memory h) {
        u = _call(address(uni), data);
        h = _call(address(huff), data);
    }

    function _map(bytes32 t) internal view returns (bytes32) {
        if (t == bytes32(uint256(uint160(address(uni))))) return bytes32(uint256(uint160(address(huff))));
        if (t == bytes32(uint256(uint160(factoryUni)))) return bytes32(uint256(uint160(FACTORY)));
        return t;
    }

    function _assertSameLogs(Vm.Log[] memory u, Vm.Log[] memory h) internal view {
        assertEq(h.length, u.length, "log count");
        for (uint256 i; i < u.length; i++) {
            assertEq(bytes32(uint256(uint160(h[i].emitter))), _map(bytes32(uint256(uint160(u[i].emitter)))), "emitter");
            assertEq(h[i].topics.length, u[i].topics.length, "topic count");
            for (uint256 j; j < u[i].topics.length; j++) {
                assertEq(h[i].topics[j], _map(u[i].topics[j]), "topic");
            }
            assertEq(h[i].data, u[i].data, "log data");
        }
    }

    function _assertSameState() internal view {
        (uint112 ur0, uint112 ur1, uint32 ut) = uni.getReserves();
        (uint112 hr0, uint112 hr1, uint32 ht) = huff.getReserves();
        assertEq(hr0, ur0, "reserve0");
        assertEq(hr1, ur1, "reserve1");
        assertEq(ht, ut, "blockTimestampLast");
        assertEq(huff.kLast(), uni.kLast(), "kLast");
        assertEq(huff.price0CumulativeLast(), uni.price0CumulativeLast(), "price0CumulativeLast");
        assertEq(huff.price1CumulativeLast(), uni.price1CumulativeLast(), "price1CumulativeLast");
        assertEq(huff.totalSupply(), uni.totalSupply(), "totalSupply");
        assertEq(huff.balanceOf(FACTORY), uni.balanceOf(factoryUni), "protocol fee");
        assertEq(huff.balanceOf(lp), uni.balanceOf(lp), "lp balance");
        assertEq(huff.balanceOf(address(0)), uni.balanceOf(address(0)), "locked liquidity");
        assertEq(IERC20(TOKEN0).balanceOf(address(huff)), IERC20(TOKEN0).balanceOf(address(uni)), "token0 held");
        assertEq(IERC20(TOKEN1).balanceOf(address(huff)), IERC20(TOKEN1).balanceOf(address(uni)), "token1 held");
    }

    /// same outcome as UniswapV2Pair; on success also the same return data, logs and state
    /// (revert reasons differ by design: custom errors)
    function _assertParity(Out memory u, Out memory h) internal view {
        assertEq(h.ok, u.ok, "outcome");
        if (!u.ok) return;
        assertEq(h.ret, u.ret, "return data");
        _assertSameLogs(u.logs, h.logs);
        _assertSameState();
    }

    /// router quote: the largest amountOut UniswapV2 accepts for amountIn
    function _maxOut(uint256 amountIn, uint256 rIn, uint256 rOut) internal pure returns (uint256) {
        return amountIn * 997 * rOut / (rIn * 1000 + amountIn * 997);
    }

    function _swapData(uint256 out0, uint256 out1, address to, bytes memory data) internal pure returns (bytes memory) {
        return abi.encodeWithSignature("swap(uint256,uint256,address,bytes)", out0, out1, to, data);
    }

    // ------------------------------------------------------------ properties

    /// [6fbe75f, C1] An address argument with dirty upper bits acts exactly like the clean address:
    /// same outcome, return data, logs and state, for every entry point that takes an address.
    /// Bugs: mint(to) wrote storage slot `to` unmasked (to = 2^160 inflated totalSupply); burn/skim/
    /// swap used the raw `to` (Swap event topic); approve/allowance/balanceOf/approveAndCall used it.
    function test_dirtyAddressActsLikeClean(uint8 fn, uint96 dirt, uint256 k, uint256 amount) public {
        dirt = uint96(bound(dirt, 1, type(uint96).max));
        // half the runs aim at the fixed storage slots 2^160 + 0..4
        address who = k % 2 == 0 ? address(uint160(bound(k, 0, 4))) : alice;
        if (k % 2 == 0) dirt = 1;
        fn = fn % 10;
        if (fn == 7 || fn == 8) who = address(receiver);
        uint256 raw = (uint256(dirt) << 160) | uint160(who);
        amount = bound(amount, 1, 10 ether);
        _prepare(fn, amount);

        uint256 snap = vmState.snapshotState();
        (Out memory dirtyOut, bytes32 dirtyState) = _run(fn, raw, amount);
        vmState.revertToState(snap);
        (Out memory cleanOut, bytes32 cleanState) = _run(fn, uint160(who), amount);

        assertEq(dirtyOut.ok, cleanOut.ok, "outcome");
        assertEq(dirtyOut.ret, cleanOut.ret, "return data");
        assertEq(keccak256(abi.encode(dirtyOut.logs)), keccak256(abi.encode(cleanOut.logs)), "logs");
        assertEq(dirtyState, cleanState, "state");
    }

    function _prepare(uint8 fn, uint256 amount) internal {
        if (fn == 0) _fund(amount, amount); // mint
        if (fn == 1) {
            vm.prank(lp);
            huff.transfer(address(huff), amount); // burn
        }
        if (fn == 2) _fund(amount, 0); // skim
        if (fn == 3) _fund(amount, 0); // swap
        if (fn == 5) {
            vm.prank(lp);
            huff.approve(alice, type(uint256).max); // transferFrom
        }
    }

    function _run(uint8 fn, uint256 a, uint256 amount) internal returns (Out memory o, bytes32 state) {
        bytes memory data;
        address caller = address(this);
        if (fn == 0) data = abi.encodeWithSignature("mint(address)", a);
        else if (fn == 1) data = abi.encodeWithSignature("burn(address)", a);
        else if (fn == 2) data = abi.encodeWithSignature("skim(address)", a);
        else if (fn == 3) data = abi.encodeWithSignature("swap(uint256,uint256,address,bytes)", 0, amount / 2, a, "");
        else if (fn == 4) (data, caller) = (abi.encodeWithSignature("transfer(address,uint256)", a, amount), lp);
        else if (fn == 5) (data, caller) = (abi.encodeWithSignature("transferFrom(address,address,uint256)", uint256(uint160(lp)) | (a >> 160 << 160), a, amount), alice);
        else if (fn == 6) (data, caller) = (abi.encodeWithSignature("approve(address,uint256)", a, amount), lp);
        else if (fn == 7) (data, caller) = (abi.encodeWithSignature("approveAndCall(address,uint256)", a, amount), lp);
        else if (fn == 8) (data, caller) = (abi.encodeWithSignature("transferAndCall(address,uint256)", a, amount), lp);
        else data = abi.encodeWithSignature("balanceOf(address)", a);
        vm.prank(caller);
        o = _call(address(huff), data);
        if (fn == 9) {
            (bool ok, bytes memory ret) = address(huff).call(abi.encodeWithSignature("allowance(address,address)", a, a));
            o.ret = abi.encode(o.ret, ok, ret);
        }
        state = keccak256(abi.encode(_pairState(), _accountState(address(uint160(a)))));
    }

    function _pairState() internal view returns (bytes32) {
        (uint112 r0, uint112 r1, uint32 t) = huff.getReserves();
        return keccak256(
            abi.encode(
                r0, r1, t, huff.totalSupply(), huff.kLast(), huff.price0CumulativeLast(), huff.price1CumulativeLast()
            )
        );
    }

    function _accountState(address clean) internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                huff.balanceOf(lp), huff.balanceOf(clean), huff.balanceOf(address(huff)), huff.balanceOf(FACTORY),
                huff.balanceOf(address(0)), huff.allowance(lp, clean), huff.allowance(lp, alice),
                IERC20(TOKEN0).balanceOf(clean), IERC20(TOKEN1).balanceOf(clean)
            )
        );
    }

    /// [6fbe75f] A token whose transfer returns false makes burn, swap and skim revert.
    /// Bug: SafeERC20 checked or(success, returned == 1), so false passed as success.
    function test_tokenReturningFalseMakesPairRevert(uint8 op, uint256 amount) public {
        OddToken odd = new OddToken();
        ILPToken p = ILPToken(_deployHuff(address(odd), TOKEN1));
        odd.set(address(p), 1000 ether);
        IERC20(TOKEN1).transfer(address(p), 1000 ether);
        p.mint(lp);
        amount = bound(amount, 1 ether, 10 ether);
        odd.setModes(true, false);
        bool ok;
        if (op % 3 == 0) {
            vm.prank(lp);
            p.transfer(address(p), amount);
            (ok,) = address(p).call(abi.encodeWithSignature("burn(address)", alice));
        } else if (op % 3 == 1) {
            IERC20(TOKEN1).transfer(address(p), amount);
            (ok,) = address(p).call(_swapData(amount / 2, 0, alice, ""));
        } else {
            odd.set(address(p), odd.bal(address(p)) + amount);
            (ok,) = address(p).call(abi.encodeWithSignature("skim(address)", alice));
        }
        assertFalse(ok);
    }

    /// [6fbe75f, d70efdc] mint -> swap -> mint -> burn emits the same events in the same order with
    /// the same data as UniswapV2, and leaves the same state, including the protocol fee.
    /// Bugs: Swap event amount0Out overwritten in memory; Burn topic was keccak("Burn"); mint emitted
    /// Sync/Mint before the Transfers; a fee rounding to 0 still minted (Transfer(0, factory, 0));
    /// _MINT_FEE_CALCULATE took the wrong argument.
    function test_eventsAndStateMatchUniswap(uint256 a0, uint256 a1, uint256 swapIn, bool zeroForOne, uint256 pct, uint256 dt) public {
        a0 = bound(a0, 1e3, 1e30);
        a1 = bound(a1, 1e3, 1e30);
        _fund(a0, a1);
        (Out memory u, Out memory h) = _both(abi.encodeWithSignature("mint(address)", alice));
        _assertParity(u, h);

        vm.warp(block.timestamp + bound(dt, 0, 30 days));
        (uint112 r0, uint112 r1,) = huff.getReserves();
        swapIn = bound(swapIn, 1, zeroForOne ? r0 : r1);
        if (zeroForOne) _fund(swapIn, 0);
        else _fund(0, swapIn);
        uint256 out = zeroForOne ? _maxOut(swapIn, r0, r1) : _maxOut(swapIn, r1, r0);
        (u, h) = _both(zeroForOne ? _swapData(0, out, alice, "") : _swapData(out, 0, alice, ""));
        _assertParity(u, h);

        _fund(1e6, 1e6);
        (u, h) = _both(abi.encodeWithSignature("mint(address)", alice));
        _assertParity(u, h);

        uint256 burnAmount = huff.balanceOf(alice) * bound(pct, 1, 100) / 100;
        vm.startPrank(alice);
        huff.transfer(address(huff), burnAmount);
        uni.transfer(address(uni), burnAmount);
        vm.stopPrank();
        (u, h) = _both(abi.encodeWithSignature("burn(address)", alice));
        _assertParity(u, h);
    }

    /// [6fbe75f, 3ad91b3, 7f71dd7, 213c54e] swap succeeds exactly when UniswapV2's does, around the
    /// K boundary and with outputs at or above the reserves, with the same result.
    /// Bugs: K check used > instead of >=; amountIn used the wrong branch; InsufficientInputAmount
    /// required one input to be 0; InsufficientLiquidity used or instead of and.
    function test_swapSucceedsIffUniswap(uint256 in0, uint256 in1, uint256 out0, uint256 out1, uint8 mode) public {
        (uint112 r0, uint112 r1,) = huff.getReserves();
        if (mode % 4 == 3) {
            // K exactly equal after the swap: with reserve1 = 1000 * reserve0 + 997 * in0,
            // (1000 * reserve0 + 997 * in0) * (reserve1 - 997 * in0) == 1000 * reserve0 * reserve1
            in0 = bound(in0, 1, 1e21);
            _fund(0, 1000 * uint256(r0) + 997 * in0 - r1);
            (Out memory su, Out memory sh) = _both(abi.encodeWithSignature("sync()"));
            _assertParity(su, sh);
            _fund(in0, 0);
            (su, sh) = _both(_swapData(0, 997 * in0 + (mode / 4) % 2, alice, ""));
            _assertParity(su, sh);
            return;
        }
        in0 = bound(in0, 0, r0);
        in1 = bound(in1, 0, r1);
        if (mode % 3 == 0) {
            // exactly at the K boundary, or one unit past it
            out0 = 0;
            out1 = _maxOut(in0, r0, r1) + (mode % 2);
            in1 = 0;
        } else if (mode % 3 == 1) {
            // outputs near or past the reserves on either side
            out0 = bound(out0, 0, uint256(r0) + 2);
            out1 = bound(out1, 0, uint256(r1) + 2);
        } else {
            out0 = bound(out0, 0, r0 / 10);
            out1 = bound(out1, 0, r1 / 10);
        }
        _fund(in0, in1);
        (Out memory u, Out memory h) = _both(_swapData(out0, out1, alice, ""));
        _assertParity(u, h);
    }

    /// [6fbe75f] burn succeeds exactly when UniswapV2's does when one side rounds to 0.
    /// Bug: burn required amount0 > 0 || amount1 > 0 instead of both.
    function test_burnSucceedsIffUniswap(uint256 skew, uint256 amount) public {
        skew = bound(skew, 1e30, 1e33);
        _fund(0, skew);
        (Out memory u, Out memory h) = _both(abi.encodeWithSignature("sync()"));
        _assertParity(u, h);
        amount = bound(amount, 1, 1e9);
        vm.startPrank(lp);
        huff.transfer(address(huff), amount);
        uni.transfer(address(uni), amount);
        vm.stopPrank();
        (u, h) = _both(abi.encodeWithSignature("burn(address)", alice));
        _assertParity(u, h);
    }

    /// [45fc6d1, 9dce016] A flash swap calls uniswapV2Call(sender, amount0Out, amount1Out, data)
    /// with the same arguments as UniswapV2, for any data.
    /// Bug: the hook call used the wrong memory offsets.
    function test_flashCallbackArgumentsMatchUniswap(uint256 out, bool side, bytes calldata data) public {
        vm.assume(data.length > 0 && data.length < 300);
        out = bound(out, 1, 100 ether);
        (Out memory u, Out memory h) =
            _both(side ? _swapData(out, 0, address(recorder), data) : _swapData(0, out, address(recorder), data));
        _assertParity(u, h);
        assertTrue(u.ok);
        assertEq(recorder.seen(address(huff)), recorder.seen(address(uni)), "callback arguments");
    }

    /// [42c8e51, 1dcae3d, fc42fd7, 7e02a1c] Every interface selector reaches its function, any other
    /// selector reverts with SelectorNotFound(), and any call with value reverts with NonPayable().
    /// Bugs: selectors placed in the wrong branch of the old binary dispatcher; the callvalue check
    /// was inverted.
    function test_dispatcher(bytes4 sel, uint256 value, bool known, uint8 k) public {
        bytes4[29] memory ifc = [
            bytes4(0x022c0d9f), 0x0902f1ac, 0xa9059cbb, 0x23b872dd, 0x095ea7b3, 0x70a08231, 0x6a627842, 0x89afcb44,
            0x0dfe1681, 0xd21220a7, 0x18160ddd, 0xdd62ed3e, 0x7464fc3d, 0x5909c0d5, 0x5a3d5493, 0xc45a0155,
            0xbc25cf77, 0xfff6cae9, 0x06fdde03, 0x95d89b41, 0x313ce567, 0x01ffc9a7, 0xba9a7a56, 0x1296ee62,
            0x4000aea0, 0xd8fbe994, 0xc1d34b89, 0x3177029f, 0xcae9ca51
        ];
        bool isKnown;
        if (known) sel = ifc[k % 29];
        for (uint256 i; i < 29; i++) {
            if (ifc[i] == sel) isKnown = true;
        }
        value = bound(value, 0, 1);
        vm.deal(address(this), value);
        (, bytes memory ret) = address(huff).call{value: value}(abi.encodePacked(sel, new bytes(0xa0)));
        bytes32 notFound = keccak256(abi.encodeWithSignature("SelectorNotFound()"));
        if (value > 0) assertEq(ret, abi.encodeWithSignature("NonPayable()"));
        else if (isKnown) assertTrue(keccak256(ret) != notFound, "known selector not dispatched");
        else assertEq(keccak256(ret), notFound);
    }

    /// [C2] transferAndCall / transferFromAndCall / approveAndCall to an address without code revert
    /// for every caller.
    /// Bug: with no returndata the hook compared stale memory (selector + the caller's top bytes),
    /// which matched for callers below 2^32.
    function test_erc1363ToNoCodeReverts(uint8 fn, uint32 low, bool useLow, address high, address to, uint256 amount) public {
        address caller = useLow ? address(uint160(low)) : high;
        vm.assume(to.code.length == 0 && uint160(to) > 0xffff && to != caller);
        vm.assume(caller.code.length == 0 && caller != address(huff) && caller != lp);
        amount = bound(amount, 0, 1 ether);
        vm.prank(lp);
        huff.transfer(caller, amount);
        vm.prank(lp);
        huff.approve(caller, type(uint256).max);
        bytes memory data;
        fn = fn % 6;
        if (fn == 0) data = abi.encodeWithSignature("transferAndCall(address,uint256)", to, amount);
        else if (fn == 1) data = abi.encodeWithSignature("transferAndCall(address,uint256,bytes)", to, amount, hex"01");
        else if (fn == 2) data = abi.encodeWithSignature("transferFromAndCall(address,address,uint256)", lp, to, amount);
        else if (fn == 3) data = abi.encodeWithSignature("transferFromAndCall(address,address,uint256,bytes)", lp, to, amount, hex"01");
        else if (fn == 4) data = abi.encodeWithSignature("approveAndCall(address,uint256)", to, amount);
        else data = abi.encodeWithSignature("approveAndCall(address,uint256,bytes)", to, amount, hex"01");
        vm.prank(caller);
        (bool ok,) = address(huff).call(data);
        assertFalse(ok);
    }

    /// [C3] A token whose balanceOf returns no data, or that has no code, makes every pair call that
    /// reads balances revert, as UniswapV2's abi decoding does.
    /// Bug: the pair read the stale balanceOf selector left in memory; skim went through with it.
    function test_tokenWithoutBalanceOfDataMakesPairRevert(uint8 op, bool noCode, uint256 amount) public {
        OddToken odd = new OddToken();
        address t0 = noCode ? makeAddr("NO_CODE_TOKEN") : address(odd);
        ILPToken p = ILPToken(_deployHuff(t0, TOKEN1));
        amount = bound(amount, 1 ether, 10 ether);
        if (!noCode) {
            odd.set(address(p), 1000 ether);
            IERC20(TOKEN1).transfer(address(p), 1000 ether);
            p.mint(lp);
            odd.set(address(p), odd.bal(address(p)) + amount);
            odd.setModes(false, true);
        }
        IERC20(TOKEN1).transfer(address(p), amount);
        bytes memory data;
        op = op % 5;
        if (op == 0) data = abi.encodeWithSignature("sync()");
        else if (op == 1) data = abi.encodeWithSignature("skim(address)", alice);
        else if (op == 2) data = abi.encodeWithSignature("mint(address)", alice);
        else if (op == 3) data = abi.encodeWithSignature("burn(address)", alice);
        else data = _swapData(1, 0, alice, "");
        (bool ok,) = address(p).call(data);
        assertFalse(ok);
    }
}
