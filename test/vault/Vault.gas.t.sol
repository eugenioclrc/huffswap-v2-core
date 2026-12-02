// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import {Test} from "forge-std/Test.sol";
import {MockERC20} from "forge-std/mocks/MockERC20.sol";
import {deployPair} from "../Deploy.sol";
import {ILPToken} from "src/interfaces/ILPToken.sol";
import {IERC20} from "src/interfaces/IERC20.sol";
import {HuffSwapVault} from "src/vault/HuffSwapVault.sol";
import {IVault} from "./IVault.sol";

/// snapshotState/revertToState (the deprecated snapshot/revertTo warn)
interface VmState {
    function snapshotState() external returns (uint256);
    function revertToState(uint256) external returns (bool);
}

/// Trader contract. Gas is measured inside it so all arms pay the same call overhead.
contract VaultBot {
    HuffSwapVault immutable vault;

    constructor(HuffSwapVault _vault) {
        vault = _vault;
    }

    function approve(address token, address spender) external {
        IERC20(token).approve(spender, type(uint256).max);
    }

    /// V2 baseline: push tokenIn to the first pair, then pair -> pair -> bot.
    function v2Swap(address tokenIn, uint256 amountIn, address[] calldata pairs, uint256[2][] calldata outs)
        external
        returns (uint256 gasUsed)
    {
        uint256 g = gasleft();
        IERC20(tokenIn).transfer(pairs[0], amountIn);
        for (uint256 i; i < pairs.length; ++i) {
            address to = i + 1 < pairs.length ? pairs[i + 1] : address(this);
            ILPToken(pairs[i]).swap(outs[i][0], outs[i][1], to, "");
        }
        gasUsed = g - gasleft();
    }

    function vaultSwapInternal(address[] calldata path, uint256 amountIn)
        external
        returns (uint256 gasUsed, uint256 amountOut)
    {
        uint256 g = gasleft();
        amountOut = vault.swapInternal(path, amountIn, 0, block.timestamp);
        gasUsed = g - gasleft();
    }

    function vaultSwapExactIn(address[] calldata path, uint256 amountIn)
        external
        returns (uint256 gasUsed, uint256 amountOut)
    {
        uint256 g = gasleft();
        amountOut = vault.swapExactIn(path, amountIn, 0, address(this), block.timestamp);
        gasUsed = g - gasleft();
    }

    function vaultSwapToInternal(address[] calldata path, uint256 amountIn)
        external
        returns (uint256 gasUsed, uint256 amountOut)
    {
        uint256 g = gasleft();
        amountOut = vault.swapToInternal(path, amountIn, 0, block.timestamp);
        gasUsed = g - gasleft();
    }

    function vaultSwapFromInternal(address[] calldata path, uint256 amountIn)
        external
        returns (uint256 gasUsed, uint256 amountOut)
    {
        uint256 g = gasleft();
        amountOut = vault.swapFromInternal(path, amountIn, 0, address(this), block.timestamp);
        gasUsed = g - gasleft();
    }

    function addLiquidity(address t0, address t1, uint256 amount, bool fromWallet) external returns (uint256 gasUsed) {
        uint256 g = gasleft();
        if (fromWallet) vault.addLiquidity(t0, t1, amount, amount, 0, 0, block.timestamp);
        else vault.addLiquidityInternal(t0, t1, amount, amount, 0, 0, block.timestamp);
        gasUsed = g - gasleft();
    }

    function removeLiquidity(address t0, address t1, uint256 shares, bool toWallet) external returns (uint256 gasUsed) {
        uint256 g = gasleft();
        if (toWallet) vault.removeLiquidity(t0, t1, shares, 0, 0, block.timestamp);
        else vault.removeLiquidityInternal(t0, t1, shares, 0, 0, block.timestamp);
        gasUsed = g - gasleft();
    }

    function deposit(address token, uint256 amount) external returns (uint256 gasUsed) {
        uint256 g = gasleft();
        vault.deposit(token, amount);
        gasUsed = g - gasleft();
    }

    function withdraw(address token, uint256 amount) external returns (uint256 gasUsed) {
        uint256 g = gasleft();
        vault.withdraw(token, amount);
        gasUsed = g - gasleft();
    }

    /// Gas of one vault call, measured around the CALL alone: both implementations get the same calldata and
    /// pay the same overhead. A revert is bubbled up.
    function exec(bytes calldata data) external returns (uint256 gasUsed) {
        address target = address(vault);
        assembly ("memory-safe") {
            let ptr := mload(0x40)
            calldatacopy(ptr, data.offset, data.length)
            let g := gas()
            let ok := call(gas(), target, 0, ptr, data.length, 0, 0)
            gasUsed := sub(g, gas())
            if iszero(ok) {
                returndatacopy(ptr, 0, returndatasize())
                revert(ptr, returndatasize())
            }
        }
    }
}

contract VaultGasTest is Test {
    uint256 constant LIQ = 1000 ether;
    uint256 constant AMOUNT_IN = 1 ether;
    uint256 constant BOT_FUNDS = 100 ether;
    address constant HUFF_FACTORY = 0xc00FFEC00ffEc00FfEC00fFeC00fFEc00ffeC00f;

    HuffSwapVault vault;
    VaultBot bot;
    address A;
    address B;
    address C; // A < B < C
    address[] huffPairs; // A/B, B/C
    address[] uniPairs; // A/B, B/C (Solidity UniswapV2Pair, control for the language difference)
    // test_gasEveryFunction inputs, read in setUp: reading them in the test would warm the pools and pairs
    uint256 quarterShares; // a quarter of the bot's A/B shares
    uint256[2][] outsHuff1;
    uint256[2][] outsUni1;
    uint256[2][] outsHuff2;
    uint256[2][] outsUni2;

    /// The implementation under test: the Solidity reference here, the Huff port in the *Huff subclass.
    function _deployVault() internal virtual returns (HuffSwapVault) {
        return new HuffSwapVault();
    }

    function setUp() public {
        address[3] memory t = [address(new MockERC20()), address(new MockERC20()), address(new MockERC20())];
        _sort(t);
        (A, B, C) = (t[0], t[1], t[2]);
        for (uint256 i; i < 3; ++i) {
            MockERC20(t[i]).initialize("T", "T", 18);
        }

        vault = _deployVault();
        bot = new VaultBot(vault);

        huffPairs.push(_huffPair(A, B));
        huffPairs.push(_huffPair(B, C));
        address factoryUni = makeAddr("FACTORY_UNI");
        vm.mockCall(factoryUni, abi.encodeWithSignature("feeTo()"), abi.encode(address(0)));
        uniPairs.push(_uniPair(factoryUni, A, B));
        uniPairs.push(_uniPair(factoryUni, B, C));

        // Steady state: the bot holds every token, outside and inside the vault.
        for (uint256 i; i < 3; ++i) {
            deal(t[i], address(this), 10 * LIQ);
            IERC20(t[i]).approve(address(vault), type(uint256).max);
            deal(t[i], address(bot), BOT_FUNDS);
            bot.approve(t[i], address(vault));
        }
        vault.deposit(A, LIQ);
        vault.deposit(B, 2 * LIQ);
        vault.deposit(C, LIQ);
        vault.addLiquidityInternal(A, B, LIQ, LIQ, 0, 0, block.timestamp);
        vault.addLiquidityInternal(B, C, LIQ, LIQ, 0, 0, block.timestamp);
        bot.deposit(A, BOT_FUNDS / 2);
        bot.deposit(B, BOT_FUNDS / 2);
        bot.deposit(C, BOT_FUNDS / 2);

        // Warm-up swap on every arm so reserves, TWAP slots and balances are all non-zero.
        vm.warp(block.timestamp + 12);
        address[] memory path = _path(A, B, C);
        bot.v2Swap(A, 0.1 ether, huffPairs, _v2Outs(path, huffPairs, 0.1 ether));
        bot.v2Swap(A, 0.1 ether, uniPairs, _v2Outs(path, uniPairs, 0.1 ether));
        bot.vaultSwapInternal(path, 0.1 ether);
        bot.vaultSwapExactIn(path, 0.1 ether);
        bot.vaultSwapToInternal(path, 0.1 ether);
        bot.vaultSwapFromInternal(path, 0.1 ether);
        // warm the bot's share slot and both liquidity paths on A/B
        bot.addLiquidity(A, B, 1 ether, true);
        bot.addLiquidity(A, B, 1 ether, false);

        // test_gasEveryFunction: this contract holds an internal A balance and lets the bot spend part of it
        vault.deposit(A, 10 ether);
        vault.approve(address(bot), uint256(uint160(A)), 10 ether);
        quarterShares = vault.balanceOf(address(bot), uint256(_poolId(A, B))) / 4;
        address[] memory oneHop = _path(A, B);
        outsHuff1 = _v2Outs(oneHop, _slice(huffPairs, 1), AMOUNT_IN);
        outsUni1 = _v2Outs(oneHop, _slice(uniPairs, 1), AMOUNT_IN);
        outsHuff2 = _v2Outs(path, huffPairs, AMOUNT_IN);
        outsUni2 = _v2Outs(path, uniPairs, AMOUNT_IN);
    }

    /// One row per external function of the implementation under test (forge test --mt test_gasEveryFunction
    /// -vv; the same rows on VaultGasTest and VaultGasTestHuff). Plain rows measure the CALL into the vault
    /// alone; "bot:" rows go through the bot's Solidity helpers like the Huff pair and UniswapV2 rows, so only
    /// those compare with the pairs. Every row replays the post-setUp state from a snapshot and starts cold:
    /// first access to the vault, the tokens, the pairs and every slot in the transaction. Swaps and liquidity
    /// run 12 s after the last update (they pay the TWAP write) unless the row says "same block". Same caller
    /// (the bot) for every row.
    function test_gasEveryFunction() public {
        uint256 idA = uint256(uint160(A));
        bytes32 idAB = _poolId(A, B);
        address[] memory oneHop = _path(A, B);
        address[] memory twoHops = _path(A, B, C);
        address me = address(this);
        address b = address(bot);

        // setUp's last swaps ran in this block: no TWAP write
        uint256 t = block.timestamp;
        _row("swapInternal 1 hop, same block", abi.encodeCall(IVault.swapInternal, (oneHop, AMOUNT_IN, 0, t)));
        _row("swapInternal 2 hops, same block", abi.encodeCall(IVault.swapInternal, (twoHops, AMOUNT_IN, 0, t)));

        vm.warp(block.timestamp + 12);
        t = block.timestamp;
        _row("swapInternal 1 hop", abi.encodeCall(IVault.swapInternal, (oneHop, AMOUNT_IN, 0, t)));
        _row("swapInternal 2 hops", abi.encodeCall(IVault.swapInternal, (twoHops, AMOUNT_IN, 0, t)));
        _row("swapInternal 1 hop, B to A", abi.encodeCall(IVault.swapInternal, (_path(B, A), AMOUNT_IN, 0, t)));
        _row("swapInternal 2 hops, C to A", abi.encodeCall(IVault.swapInternal, (_path(C, B, A), AMOUNT_IN, 0, t)));
        _row("swapExactIn 1 hop", abi.encodeCall(IVault.swapExactIn, (oneHop, AMOUNT_IN, 0, b, t)));
        _row("swapExactIn 2 hops", abi.encodeCall(IVault.swapExactIn, (twoHops, AMOUNT_IN, 0, b, t)));
        _row("swapToInternal 1 hop", abi.encodeCall(IVault.swapToInternal, (oneHop, AMOUNT_IN, 0, t)));
        _row("swapToInternal 2 hops", abi.encodeCall(IVault.swapToInternal, (twoHops, AMOUNT_IN, 0, t)));
        _row("swapFromInternal 1 hop", abi.encodeCall(IVault.swapFromInternal, (oneHop, AMOUNT_IN, 0, b, t)));
        _row("swapFromInternal 2 hops", abi.encodeCall(IVault.swapFromInternal, (twoHops, AMOUNT_IN, 0, b, t)));
        // through the bot's Solidity helpers, like the pair rows: these two columns compare with each other
        _botRow("bot: swapInternal 1 hop", oneHop, false);
        _botRow("bot: swapInternal 2 hops", twoHops, false);
        _botRow("bot: swapExactIn 1 hop", oneHop, true);
        _botRow("bot: swapExactIn 2 hops", twoHops, true);
        _pairRow("bot: pair Huff 1 hop", _slice(huffPairs, 1), outsHuff1);
        _pairRow("bot: pair UniV2 1 hop", _slice(uniPairs, 1), outsUni1);
        _pairRow("bot: pair Huff 2 hops", huffPairs, outsHuff2);
        _pairRow("bot: pair UniV2 2 hops", uniPairs, outsUni2);

        _row("addLiquidity", abi.encodeCall(IVault.addLiquidity, (A, B, AMOUNT_IN, AMOUNT_IN, 0, 0, t)));
        _row("addLiquidityInternal", abi.encodeCall(IVault.addLiquidityInternal, (A, B, AMOUNT_IN, AMOUNT_IN, 0, 0, t)));
        _row("removeLiquidity", abi.encodeCall(IVault.removeLiquidity, (A, B, quarterShares, 0, 0, t)));
        _row("removeLiquidityInternal", abi.encodeCall(IVault.removeLiquidityInternal, (A, B, quarterShares, 0, 0, t)));

        _row("deposit", abi.encodeCall(IVault.deposit, (A, AMOUNT_IN)));
        _row("withdraw", abi.encodeCall(IVault.withdraw, (C, AMOUNT_IN)));
        _row("transfer", abi.encodeCall(IVault.transfer, (me, idA, AMOUNT_IN))); // both balances non-zero
        _row("transferFrom", abi.encodeCall(IVault.transferFrom, (me, b, idA, AMOUNT_IN))); // spends an allowance
        _row("approve", abi.encodeCall(IVault.approve, (me, idA, AMOUNT_IN))); // zero to non-zero
        _row("setOperator", abi.encodeCall(IVault.setOperator, (me, true))); // zero to non-zero

        _row("balanceOf", abi.encodeCall(IVault.balanceOf, (b, idA)));
        _row("allowance", abi.encodeCall(IVault.allowance, (me, b, idA)));
        _row("isOperator", abi.encodeCall(IVault.isOperator, (b, me)));
        _row("totalSupply", abi.encodeCall(IVault.totalSupply, (uint256(idAB))));
        _row("pools", abi.encodeCall(IVault.pools, (idAB)));
        _row("oracles", abi.encodeCall(IVault.oracles, (idAB)));
        _row("poolId", abi.encodeCall(IVault.poolId, (A, B)));
        _row("supportsInterface", abi.encodeCall(IVault.supportsInterface, (bytes4(0x0f632fb3))));
        _row("MINIMUM_LIQUIDITY", abi.encodeCall(IVault.MINIMUM_LIQUIDITY, ()));

        emit log_named_uint("runtime size (bytes)", address(vault).code.length);
    }

    function test_gasComparison() public {
        address[] memory oneHop = _path(A, B);
        address[] memory twoHops = _path(A, B, C);
        address[] memory huffAB = _slice(huffPairs, 1);
        address[] memory uniAB = _slice(uniPairs, 1);

        uint256 huff1 = _v2(oneHop, huffAB);
        uint256 uni1 = _v2(oneHop, uniAB);
        uint256 internal1 = _vaultInternal(oneHop);
        uint256 exactIn1 = _vaultExactIn(oneHop);
        uint256 huff2 = _v2(twoHops, huffPairs);
        uint256 uni2 = _v2(twoHops, uniPairs);
        uint256 internal2 = _vaultInternal(twoHops);
        uint256 exactIn2 = _vaultExactIn(twoHops);
        uint256 depositGas = bot.deposit(A, AMOUNT_IN);
        uint256 withdrawGas = bot.withdraw(C, AMOUNT_IN);

        emit log_named_uint("1 hop  | par Huff", huff1);
        emit log_named_uint("1 hop  | par UniV2 Solidity", uni1);
        emit log_named_uint("1 hop  | vault swapInternal", internal1);
        emit log_named_uint("1 hop  | vault swapExactIn (pull+push)", exactIn1);
        emit log_named_uint("2 hops | par Huff", huff2);
        emit log_named_uint("2 hops | par UniV2 Solidity", uni2);
        emit log_named_uint("2 hops | vault swapInternal", internal2);
        emit log_named_uint("2 hops | vault swapExactIn (pull+push)", exactIn2);
        emit log_named_uint("deposit", depositGas);
        emit log_named_uint("withdraw", withdrawGas);

        _assertSolvent();
    }

    function test_gasMixedSwaps() public {
        address[] memory oneHop = _path(A, B);
        address[] memory twoHops = _path(A, B, C);
        emit log_named_uint("1 hop  | vault swapToInternal (pull)", _vaultMixed(oneHop, true));
        emit log_named_uint("1 hop  | vault swapFromInternal (push)", _vaultMixed(oneHop, false));
        emit log_named_uint("2 hops | vault swapToInternal (pull)", _vaultMixed(twoHops, true));
        emit log_named_uint("2 hops | vault swapFromInternal (push)", _vaultMixed(twoHops, false));
        _assertSolvent();
    }

    function test_gasLiquidity() public {
        emit log_named_uint("addLiquidity (wallet)", bot.addLiquidity(A, B, AMOUNT_IN, true));
        emit log_named_uint("addLiquidityInternal", bot.addLiquidity(A, B, AMOUNT_IN, false));
        uint256 shares = vault.balanceOf(address(bot), uint256(vault.poolId(A, B))) / 4;
        emit log_named_uint("removeLiquidity (wallet)", bot.removeLiquidity(A, B, shares, true));
        emit log_named_uint("removeLiquidityInternal", bot.removeLiquidity(A, B, shares, false));
        _assertSolvent();
    }

    // ---- helpers ----

    function _row(string memory name, bytes memory data) internal {
        uint256 snap = VmState(address(vm)).snapshotState();
        uint256 gasUsed = bot.exec(data);
        VmState(address(vm)).revertToState(snap);
        emit log_named_uint(name, gasUsed);
    }

    function _botRow(string memory name, address[] memory path, bool exactIn) internal {
        uint256 snap = VmState(address(vm)).snapshotState();
        (uint256 gasUsed,) = exactIn ? bot.vaultSwapExactIn(path, AMOUNT_IN) : bot.vaultSwapInternal(path, AMOUNT_IN);
        VmState(address(vm)).revertToState(snap);
        emit log_named_uint(name, gasUsed);
    }

    function _pairRow(string memory name, address[] memory pairs, uint256[2][] memory outs) internal {
        uint256 snap = VmState(address(vm)).snapshotState();
        uint256 gasUsed = bot.v2Swap(A, AMOUNT_IN, pairs, outs);
        VmState(address(vm)).revertToState(snap);
        emit log_named_uint(name, gasUsed);
    }

    function _poolId(address token0, address token1) internal pure returns (bytes32) {
        return keccak256(abi.encode(token0, token1));
    }

    function _v2(address[] memory path, address[] memory pairs) internal returns (uint256) {
        vm.warp(block.timestamp + 12); // every arm pays the TWAP write
        return bot.v2Swap(path[0], AMOUNT_IN, pairs, _v2Outs(path, pairs, AMOUNT_IN));
    }

    function _vaultInternal(address[] memory path) internal returns (uint256 gasUsed) {
        vm.warp(block.timestamp + 12);
        uint256 expected = _vaultExpectedOut(path);
        uint256 amountOut;
        (gasUsed, amountOut) = bot.vaultSwapInternal(path, AMOUNT_IN);
        assertEq(amountOut, expected, "vault must price like UniswapV2");
    }

    function _vaultExactIn(address[] memory path) internal returns (uint256 gasUsed) {
        vm.warp(block.timestamp + 12);
        uint256 expected = _vaultExpectedOut(path);
        uint256 amountOut;
        (gasUsed, amountOut) = bot.vaultSwapExactIn(path, AMOUNT_IN);
        assertEq(amountOut, expected, "vault must price like UniswapV2");
    }

    function _vaultMixed(address[] memory path, bool toInternal) internal returns (uint256 gasUsed) {
        vm.warp(block.timestamp + 12);
        uint256 expected = _vaultExpectedOut(path);
        uint256 amountOut;
        (gasUsed, amountOut) =
            toInternal ? bot.vaultSwapToInternal(path, AMOUNT_IN) : bot.vaultSwapFromInternal(path, AMOUNT_IN);
        assertEq(amountOut, expected, "vault must price like UniswapV2");
    }

    function _amountOut(uint256 amountIn, uint256 reserveIn, uint256 reserveOut) internal pure returns (uint256) {
        uint256 withFee = amountIn * 997;
        return withFee * reserveOut / (reserveIn * 1000 + withFee);
    }

    function _v2Outs(address[] memory path, address[] memory pairs, uint256 amountIn)
        internal
        view
        returns (uint256[2][] memory outs)
    {
        outs = new uint256[2][](pairs.length);
        uint256 amount = amountIn;
        for (uint256 i; i < pairs.length; ++i) {
            (uint112 r0, uint112 r1,) = ILPToken(pairs[i]).getReserves();
            bool zeroForOne = path[i] < path[i + 1];
            amount = zeroForOne ? _amountOut(amount, r0, r1) : _amountOut(amount, r1, r0);
            outs[i] = zeroForOne ? [uint256(0), amount] : [amount, uint256(0)];
        }
    }

    function _vaultExpectedOut(address[] memory path) internal view returns (uint256 amount) {
        amount = AMOUNT_IN;
        for (uint256 i; i + 1 < path.length; ++i) {
            bool zeroForOne = path[i] < path[i + 1];
            (address t0, address t1) = zeroForOne ? (path[i], path[i + 1]) : (path[i + 1], path[i]);
            (uint112 r0, uint112 r1,) = vault.pools(vault.poolId(t0, t1));
            amount = zeroForOne ? _amountOut(amount, r0, r1) : _amountOut(amount, r1, r0);
        }
    }

    /// The vault must hold exactly reserves + internal balances of every token.
    function _assertSolvent() internal view {
        (uint112 ab0, uint112 ab1,) = vault.pools(vault.poolId(A, B));
        (uint112 bc0, uint112 bc1,) = vault.pools(vault.poolId(B, C));
        uint256[3] memory reserves = [uint256(ab0), uint256(ab1) + bc0, uint256(bc1)];
        address[3] memory t = [A, B, C];
        for (uint256 i; i < 3; ++i) {
            uint256 owed = reserves[i] + vault.balanceOf(address(bot), uint256(uint160(t[i])))
                + vault.balanceOf(address(this), uint256(uint160(t[i])));
            assertEq(IERC20(t[i]).balanceOf(address(vault)), owed, "vault insolvent");
        }
    }

    function _huffPair(address token0, address token1) internal returns (address pair) {
        pair = deployPair(vm, "src/LPToken.huff", HUFF_FACTORY, token0, token1);
        _seed(pair, token0, token1);
    }

    function _uniPair(address factory, address token0, address token1) internal returns (address pair) {
        vm.startPrank(factory);
        pair = deployCode("test/UniswapV2Pair.json");
        (bool ok,) = pair.call(abi.encodeWithSignature("initialize(address,address)", token0, token1));
        require(ok, "init");
        vm.stopPrank();
        _seed(pair, token0, token1);
    }

    function _seed(address pair, address token0, address token1) internal {
        deal(token0, pair, LIQ);
        deal(token1, pair, LIQ);
        ILPToken(pair).mint(makeAddr("LP"));
    }

    function _path(address a) internal pure returns (address[] memory p) {
        p = new address[](1);
        p[0] = a;
    }

    function _path(address a, address b) internal pure returns (address[] memory p) {
        p = new address[](2);
        (p[0], p[1]) = (a, b);
    }

    function _path(address a, address b, address c) internal pure returns (address[] memory p) {
        p = new address[](3);
        (p[0], p[1], p[2]) = (a, b, c);
    }

    function _slice(address[] storage arr, uint256 n) internal view returns (address[] memory out) {
        out = new address[](n);
        for (uint256 i; i < n; ++i) {
            out[i] = arr[i];
        }
    }

    function _sort(address[3] memory t) internal pure {
        for (uint256 i; i < 3; ++i) {
            for (uint256 j = i + 1; j < 3; ++j) {
                if (t[j] < t[i]) (t[i], t[j]) = (t[j], t[i]);
            }
        }
    }
}
