// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {MockERC20} from "forge-std/mocks/MockERC20.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {deployPair} from "../Deploy.sol";
import {ILPToken} from "src/interfaces/ILPToken.sol";

contract UniFactoryStub {
    address public feeTo;

    constructor(address _feeTo) {
        feeTo = _feeTo;
    }
}

/// uniswapV2Call receiver: repays what the handler tells it and tries to re-enter the pair
contract FlashBorrower is Test {
    bool public reentered;

    function uniswapV2Call(address, uint256, uint256, bytes calldata data) external {
        (address tokenIn, uint256 repay) = abi.decode(data, (address, uint256));
        (bool ok,) = msg.sender.call(abi.encodeWithSignature("sync()"));
        if (ok) reentered = true;
        deal(tokenIn, msg.sender, MockERC20(tokenIn).balanceOf(msg.sender) + repay);
    }
}

/// Runs every action on HuffSwap and on UniswapV2Pair (each with its own pair of tokens) and
/// records the first difference. Also tracks invariants that need history: K never drops on a
/// swap, and the value of an LP share (sqrt(reserve0 * reserve1) / totalSupply) never drops.
contract DifferentialHandler is Test {
    address constant FACTORY = 0xc00FFEC00ffEc00FfEC00fFeC00fFEc00ffeC00f;

    ILPToken public huff;
    ILPToken public uni;
    MockERC20 public h0;
    MockERC20 public h1;
    MockERC20 public u0;
    MockERC20 public u1;
    address public feeUni = makeAddr("FEE_TO");
    address[3] public actors = [makeAddr("A"), makeAddr("B"), makeAddr("C")];

    FlashBorrower public borrower = new FlashBorrower();
    string public failure;
    mapping(bytes32 => uint256) public calls;

    constructor() {
        h0 = new MockERC20();
        h1 = new MockERC20();
        u0 = new MockERC20();
        u1 = new MockERC20();
        h0.initialize("h0", "h0", 18);
        h1.initialize("h1", "h1", 18);
        u0.initialize("u0", "u0", 18);
        u1.initialize("u1", "u1", 18);
        huff = ILPToken(deployPair(vm, "src/LPToken.huff", FACTORY, address(h0), address(h1)));
        UniFactoryStub stub = new UniFactoryStub(feeUni);
        vm.startPrank(address(stub));
        uni = ILPToken(deployCode("test/UniswapV2Pair.json"));
        (bool s,) = address(uni).call(abi.encodeWithSignature("initialize(address,address)", address(u0), address(u1)));
        require(s);
        vm.stopPrank();
    }

    // ------------------------------------------------------------ helpers

    function _fail(string memory why) internal {
        if (bytes(failure).length == 0) failure = why;
    }

    function _give(MockERC20 t, address to, uint256 amount) internal {
        deal(address(t), to, t.balanceOf(to) + amount);
    }

    function _both(bytes memory data) internal returns (bool okH, bool okU, bytes memory rH, bytes memory rU) {
        (okH, rH) = address(huff).call(data);
        (okU, rU) = address(uni).call(data);
    }

    function _shareValue(ILPToken p) internal view returns (uint256 sqrtK, uint256 ts) {
        (uint112 r0, uint112 r1,) = p.getReserves();
        sqrtK = FixedPointMathLib.sqrt(uint256(r0) * r1);
        ts = p.totalSupply();
    }

    function _k(ILPToken p) internal view returns (uint256) {
        (uint112 r0, uint112 r1,) = p.getReserves();
        return uint256(r0) * r1;
    }

    /// full state comparison after every action
    function _compare(string memory op) internal {
        (uint112 a0, uint112 a1, uint32 at) = huff.getReserves();
        (uint112 b0, uint112 b1, uint32 bt) = uni.getReserves();
        if (a0 != b0 || a1 != b1 || at != bt) _fail(string.concat(op, ": reserves differ"));
        if (huff.totalSupply() != uni.totalSupply()) _fail(string.concat(op, ": totalSupply differs"));
        if (huff.kLast() != uni.kLast()) _fail(string.concat(op, ": kLast differs"));
        if (huff.price0CumulativeLast() != uni.price0CumulativeLast()) _fail(string.concat(op, ": price0Cumulative differs"));
        if (huff.price1CumulativeLast() != uni.price1CumulativeLast()) _fail(string.concat(op, ": price1Cumulative differs"));
        if (huff.balanceOf(FACTORY) != uni.balanceOf(feeUni)) _fail(string.concat(op, ": protocol fee differs"));
        if (huff.balanceOf(address(0)) != uni.balanceOf(address(0))) _fail(string.concat(op, ": locked liquidity differs"));
        if (huff.balanceOf(address(huff)) != uni.balanceOf(address(uni))) _fail(string.concat(op, ": pair LP differs"));
        if (h0.balanceOf(address(huff)) != u0.balanceOf(address(uni))) _fail(string.concat(op, ": token0 balance differs"));
        if (h1.balanceOf(address(huff)) != u1.balanceOf(address(uni))) _fail(string.concat(op, ": token1 balance differs"));
        for (uint256 i; i < 3; i++) {
            if (huff.balanceOf(actors[i]) != uni.balanceOf(actors[i])) _fail(string.concat(op, ": actor LP differs"));
            if (h0.balanceOf(actors[i]) != u0.balanceOf(actors[i])) _fail(string.concat(op, ": actor token0 differs"));
            if (h1.balanceOf(actors[i]) != u1.balanceOf(actors[i])) _fail(string.concat(op, ": actor token1 differs"));
        }
    }

    function _sameOutcome(string memory op, bool okH, bool okU, bytes memory rH, bytes memory rU) internal {
        calls[keccak256(abi.encode(op, okH))]++;
        if (okH != okU) _fail(string.concat(op, okH ? ": only HuffSwap succeeded" : ": only UniswapV2 succeeded"));
        else if (okH && keccak256(rH) != keccak256(rU)) _fail(string.concat(op, ": return values differ"));
    }

    /// sqrt(k1)/t1 >= sqrt(k0)/(t0 + fee): only the protocol fee minted in this action may dilute
    /// LP shares (one unit of slack for the floored sqrt)
    uint256 internal k0;
    uint256 internal t0;
    uint256 internal fee0;

    function _snap() internal {
        (k0, t0) = _shareValue(huff);
        fee0 = huff.balanceOf(FACTORY);
    }

    function _checkShareValue(string memory op) internal {
        (uint256 k1, uint256 t1) = _shareValue(huff);
        uint256 fee = huff.balanceOf(FACTORY) - fee0;
        if (t0 > 0 && t1 > 0 && (k1 + 1) * (t0 + fee) < k0 * t1) _fail(string.concat(op, ": LP share value dropped"));
    }

    // ------------------------------------------------------------ actions

    function addLiquidity(uint256 a0, uint256 a1, uint8 who) external {
        a0 = bound(a0, 1, 1e27);
        a1 = bound(a1, 1, 1e27);
        address to = actors[who % 3];
        _snap();
        _give(h0, address(huff), a0);
        _give(h1, address(huff), a1);
        _give(u0, address(uni), a0);
        _give(u1, address(uni), a1);
        (bool okH, bool okU, bytes memory rH, bytes memory rU) = _both(abi.encodeWithSignature("mint(address)", to));
        _sameOutcome("mint", okH, okU, rH, rU);
        _compare("mint");
        _checkShareValue("mint");
    }

    function removeLiquidity(uint256 pct, uint8 who) external {
        address from = actors[who % 3];
        uint256 amount = huff.balanceOf(from) * bound(pct, 1, 100) / 100;
        _snap();
        vm.startPrank(from);
        huff.transfer(address(huff), amount);
        uni.transfer(address(uni), amount);
        vm.stopPrank();
        (bool okH, bool okU, bytes memory rH, bytes memory rU) = _both(abi.encodeWithSignature("burn(address)", from));
        _sameOutcome("burn", okH, okU, rH, rU);
        _compare("burn");
        _checkShareValue("burn");
    }

    /// swap with the router's amountOut, scaled by 95%..105% so the K check is hit from both sides
    function swap(uint256 amountIn, bool zeroForOne, uint256 scale, uint8 who) external {
        (uint112 r0, uint112 r1,) = huff.getReserves();
        if (r0 == 0 || r1 == 0) return;
        amountIn = bound(amountIn, 1, 1e27);
        (uint256 rIn, uint256 rOut) = zeroForOne ? (uint256(r0), uint256(r1)) : (uint256(r1), uint256(r0));
        uint256 out = amountIn * 997 * rOut / (rIn * 1000 + amountIn * 997);
        out = out * bound(scale, 95, 105) / 100;
        address to = actors[who % 3];
        uint256 kBefore = _k(huff);
        _snap();
        _give(zeroForOne ? h0 : h1, address(huff), amountIn);
        _give(zeroForOne ? u0 : u1, address(uni), amountIn);
        bytes memory data = zeroForOne
            ? abi.encodeWithSignature("swap(uint256,uint256,address,bytes)", 0, out, to, "")
            : abi.encodeWithSignature("swap(uint256,uint256,address,bytes)", out, 0, to, "");
        (bool okH, bool okU, bytes memory rH, bytes memory rU) = _both(data);
        _sameOutcome("swap", okH, okU, rH, rU);
        _compare("swap");
        if (okH && _k(huff) < kBefore) _fail("swap: K dropped");
        _checkShareValue("swap");
    }

    /// flash swap: borrow one token, repay the same token (95%..105% of the minimum) in the callback
    function flashSwap(uint256 out, bool borrow0, uint256 scale) external {
        (uint112 r0, uint112 r1,) = huff.getReserves();
        uint256 r = borrow0 ? r0 : r1;
        if (r < 2) return;
        out = bound(out, 1, r - 1);
        uint256 repay = (out * 1000 / 997 + 1) * bound(scale, 95, 105) / 100;
        uint256 kBefore = _k(huff);
        _snap();
        (bool okH,) = address(huff).call(
            abi.encodeWithSignature(
                "swap(uint256,uint256,address,bytes)",
                borrow0 ? out : 0, borrow0 ? 0 : out, address(borrower), abi.encode(borrow0 ? address(h0) : address(h1), repay)
            )
        );
        (bool okU,) = address(uni).call(
            abi.encodeWithSignature(
                "swap(uint256,uint256,address,bytes)",
                borrow0 ? out : 0, borrow0 ? 0 : out, address(borrower), abi.encode(borrow0 ? address(u0) : address(u1), repay)
            )
        );
        _sameOutcome("flash", okH, okU, "", "");
        _compare("flash");
        if (borrower.reentered()) _fail("flash: re-entered the pair from uniswapV2Call");
        if (okH && _k(huff) < kBefore) _fail("flash: K dropped");
        _checkShareValue("flash");
    }

    function donate(uint256 a0, uint256 a1) external {
        a0 = bound(a0, 0, 1e24);
        a1 = bound(a1, 0, 1e24);
        _give(h0, address(huff), a0);
        _give(h1, address(huff), a1);
        _give(u0, address(uni), a0);
        _give(u1, address(uni), a1);
    }

    /// known difference: HuffSwap's sync reverts when a balance is 0, so that case is skipped
    function sync() external {
        if (h0.balanceOf(address(huff)) == 0 || h1.balanceOf(address(huff)) == 0) return;
        _snap();
        (bool okH, bool okU, bytes memory rH, bytes memory rU) = _both(abi.encodeWithSignature("sync()"));
        _sameOutcome("sync", okH, okU, rH, rU);
        _compare("sync");
        _checkShareValue("sync");
    }

    function skim(uint8 who) external {
        (bool okH, bool okU, bytes memory rH, bytes memory rU) =
            _both(abi.encodeWithSignature("skim(address)", actors[who % 3]));
        _sameOutcome("skim", okH, okU, rH, rU);
        _compare("skim");
    }

    function transferLP(uint8 from, uint8 to, uint256 pct) external {
        address f = actors[from % 3];
        uint256 amount = huff.balanceOf(f) * bound(pct, 0, 100) / 100;
        vm.prank(f);
        (bool okH,) = address(huff).call(abi.encodeWithSignature("transfer(address,uint256)", actors[to % 3], amount));
        vm.prank(f);
        (bool okU,) = address(uni).call(abi.encodeWithSignature("transfer(address,uint256)", actors[to % 3], amount));
        _sameOutcome("transfer", okH, okU, "", "");
        _compare("transfer");
    }

    function warp(uint256 dt) external {
        vm.warp(block.timestamp + bound(dt, 0, 3 days));
    }
}

/// forge test --mc PairDifferentialTest (FOUNDRY_INVARIANT_RUNS / FOUNDRY_INVARIANT_DEPTH to scale)
contract PairDifferentialTest is Test {
    DifferentialHandler h;

    function setUp() public {
        h = new DifferentialHandler();
        targetContract(address(h));
    }

    /// how often each action succeeded on both pairs, to see that the campaign reaches every path
    function afterInvariant() public {
        string[7] memory ops = ["mint", "burn", "swap", "flash", "sync", "skim", "transfer"];
        for (uint256 i; i < ops.length; i++) {
            emit log_named_uint(string.concat(ops[i], " ok"), h.calls(keccak256(abi.encode(ops[i], true))));
            emit log_named_uint(string.concat(ops[i], " reverted"), h.calls(keccak256(abi.encode(ops[i], false))));
        }
    }

    /// HuffSwap and UniswapV2Pair stay identical, K never drops on a swap, an LP share never loses value
    /// forge-config: default.invariant.runs = 32
    /// forge-config: default.invariant.depth = 100
    function invariant_parityAndHistory() public view {
        assertEq(h.failure(), "");
    }

    /// sum of all LP balances == totalSupply (every holder is in this set)
    /// forge-config: default.invariant.runs = 32
    /// forge-config: default.invariant.depth = 100
    function invariant_supplyIsSumOfBalances() public view {
        ILPToken p = h.huff();
        uint256 sum = p.balanceOf(address(0)) + p.balanceOf(address(p)) + p.balanceOf(p.factory());
        for (uint256 i; i < 3; i++) {
            sum += p.balanceOf(h.actors(i));
        }
        assertEq(sum, p.totalSupply());
    }

    /// the pair holds at least its reserves; MINIMUM_LIQUIDITY stays locked once minted
    /// forge-config: default.invariant.runs = 32
    /// forge-config: default.invariant.depth = 100
    function invariant_reservesBackedAndLocked() public view {
        ILPToken p = h.huff();
        (uint112 r0, uint112 r1,) = p.getReserves();
        assertGe(h.h0().balanceOf(address(p)), r0);
        assertGe(h.h1().balanceOf(address(p)), r1);
        if (p.totalSupply() > 0) assertEq(p.balanceOf(address(0)), 1000);
    }
}
