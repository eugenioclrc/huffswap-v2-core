// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {VaultLedger} from "./VaultLedger.sol";

/// @title HuffSwapVault
/// @notice Singleton: ERC-6909 internal balances (VaultLedger) plus Uniswap V2 pools as internal records.
///         LP shares are ERC-6909 tokens with `id = uint256(poolId)`.
contract HuffSwapVault is VaultLedger {
    error Expired();
    error UnsortedTokens();
    error InsufficientLiquidityMinted();
    error InsufficientLiquidityBurned();
    error InsufficientAmount0();
    error InsufficientAmount1();
    error Overflow();
    error PoolIdCollision();
    error InvalidPath();
    error InsufficientLiquidity();
    error InsufficientOutputAmount();

    event Mint(bytes32 indexed poolId, address indexed sender, uint256 amount0, uint256 amount1, uint256 shares);
    event Burn(bytes32 indexed poolId, address indexed sender, uint256 amount0, uint256 amount1, uint256 shares);
    event Sync(bytes32 indexed poolId, uint112 reserve0, uint112 reserve1);
    event Swap(
        bytes32 indexed poolId,
        address indexed sender,
        uint256 amount0In,
        uint256 amount1In,
        uint256 amount0Out,
        uint256 amount1Out
    );

    struct Pool {
        uint112 reserve0;
        uint112 reserve1;
        uint32 blockTimestampLast;
    }

    struct Oracle {
        uint256 price0CumulativeLast;
        uint256 price1CumulativeLast;
    }

    uint256 public constant MINIMUM_LIQUIDITY = 1000;

    mapping(bytes32 poolId => Pool) public pools;
    mapping(bytes32 poolId => Oracle) public oracles;

    /// @notice Pool key for a token pair. Tokens must be sorted (token0 < token1), otherwise the id matches no pool.
    function poolId(address token0, address token1) public pure returns (bytes32 id) {
        assembly ("memory-safe") {
            mstore(0x00, token0)
            mstore(0x20, token1)
            id := keccak256(0x00, 0x40)
        }
    }

    /// @notice Adds liquidity paid from the caller's wallet (needs token approvals). Shares go to the caller's ledger.
    function addLiquidity(
        address token0,
        address token1,
        uint256 amount0Desired,
        uint256 amount1Desired,
        uint256 amount0Min,
        uint256 amount1Min,
        uint256 deadline
    ) external nonReentrant returns (uint256, uint256, uint256) {
        if (block.timestamp > deadline) revert Expired();
        return _add(token0, token1, amount0Desired, amount1Desired, amount0Min, amount1Min, true);
    }

    /// @notice Adds liquidity paid from the caller's internal balances.
    function addLiquidityInternal(
        address token0,
        address token1,
        uint256 amount0Desired,
        uint256 amount1Desired,
        uint256 amount0Min,
        uint256 amount1Min,
        uint256 deadline
    ) external nonReentrant returns (uint256, uint256, uint256) {
        if (block.timestamp > deadline) revert Expired();
        return _add(token0, token1, amount0Desired, amount1Desired, amount0Min, amount1Min, false);
    }

    /// @dev The mins apply to the optimal amounts. From the wallet, they apply again to what was actually paired
    ///      after the pull (see _pullPaired), so a fee-on-transfer token gives fewer shares, the pool never owes
    ///      more than it holds and no one donates the unpaired side.
    function _add(
        address token0,
        address token1,
        uint256 desired0,
        uint256 desired1,
        uint256 min0,
        uint256 min1,
        bool fromWallet
    ) private returns (uint256 amount0, uint256 amount1, uint256 shares) {
        if (desired0 > type(uint112).max || desired1 > type(uint112).max) revert Overflow();
        bytes32 id = _sortedPoolId(token0, token1);
        Pool memory p = pools[id];
        (amount0, amount1) = _optimalAmounts(id, p, desired0, desired1);
        if (amount0 < min0) revert InsufficientAmount0();
        if (amount1 < min1) revert InsufficientAmount1();
        if (fromWallet) {
            (amount0, amount1) = _pullPaired(id, p, token0, token1, amount0, amount1, min0, min1);
        } else {
            _debit(msg.sender, _tokenId(token0), amount0);
            _debit(msg.sender, _tokenId(token1), amount1);
        }
        shares = _mintShares(id, p, amount0, amount1);
        _update(id, p, uint256(p.reserve0) + amount0, uint256(p.reserve1) + amount1);
        emit Mint(id, msg.sender, amount0, amount1, shares);
    }

    /// @dev Pulls both tokens, then pairs what was received (a fee-on-transfer side shrinks) and credits the
    ///      unpaired rest of the other side to the caller's internal balance. The mins apply to the paired amounts.
    function _pullPaired(
        bytes32 id,
        Pool memory p,
        address token0,
        address token1,
        uint256 amount0,
        uint256 amount1,
        uint256 min0,
        uint256 min1
    ) private returns (uint256 paired0, uint256 paired1) {
        uint256 received0 = _pull(token0, amount0);
        uint256 received1 = _pull(token1, amount1);
        // nothing lost to a fee (the amounts are already paired), or a first mint: nothing to re-pair
        if ((received0 == amount0 && received1 == amount1) || totalSupply[uint256(id)] == 0) {
            return (received0, received1);
        }
        (paired0, paired1) = _optimalAmounts(id, p, received0, received1);
        if (paired0 < min0) revert InsufficientAmount0();
        if (paired1 < min1) revert InsufficientAmount1();
        _creditExcess(token0, received0 - paired0);
        _creditExcess(token1, received1 - paired1);
    }

    function _creditExcess(address token, uint256 excess) private {
        if (excess == 0) return;
        uint256 tokenId = _tokenId(token);
        _credit(msg.sender, tokenId, excess);
        emit Transfer(msg.sender, address(0), msg.sender, tokenId, excess);
    }

    /// @dev Router V2 `_addLiquidity`: optimal amounts, rounded down.
    function _optimalAmounts(bytes32 id, Pool memory p, uint256 desired0, uint256 desired1)
        private
        view
        returns (uint256 amount0, uint256 amount1)
    {
        if (totalSupply[uint256(id)] == 0) return (desired0, desired1);
        uint256 amount1Optimal = desired0 * p.reserve1 / p.reserve0;
        if (amount1Optimal <= desired1) return (desired0, amount1Optimal);
        return (desired1 * p.reserve0 / p.reserve1, desired1);
    }

    /// @dev V2 share formula for the amounts the pool is about to hold. The first mint also locks
    ///      MINIMUM_LIQUIDITY on address(0). Credits the shares to msg.sender.
    function _mintShares(bytes32 id, Pool memory p, uint256 amount0, uint256 amount1) private returns (uint256 shares) {
        uint256 supply = totalSupply[uint256(id)];
        if (supply == 0) {
            if (uint256(id) <= type(uint160).max) revert PoolIdCollision();
            shares = FixedPointMathLib.sqrt(amount0 * amount1);
            if (shares <= MINIMUM_LIQUIDITY) revert InsufficientLiquidityMinted();
            shares -= MINIMUM_LIQUIDITY;
            totalSupply[uint256(id)] = MINIMUM_LIQUIDITY;
            _credit(address(0), uint256(id), MINIMUM_LIQUIDITY);
            emit Transfer(msg.sender, address(0), address(0), uint256(id), MINIMUM_LIQUIDITY);
        } else {
            shares = FixedPointMathLib.min(amount0 * supply / p.reserve0, amount1 * supply / p.reserve1);
            if (shares == 0) revert InsufficientLiquidityMinted();
        }
        totalSupply[uint256(id)] += shares;
        _credit(msg.sender, uint256(id), shares);
        emit Transfer(msg.sender, address(0), msg.sender, uint256(id), shares);
    }

    /// @notice Burns shares and sends both tokens to the caller's wallet.
    function removeLiquidity(
        address token0,
        address token1,
        uint256 shares,
        uint256 amount0Min,
        uint256 amount1Min,
        uint256 deadline
    ) external nonReentrant returns (uint256 amount0, uint256 amount1) {
        if (block.timestamp > deadline) revert Expired();
        (amount0, amount1) = _remove(token0, token1, shares, amount0Min, amount1Min);
        SafeTransferLib.safeTransfer(token0, msg.sender, amount0);
        SafeTransferLib.safeTransfer(token1, msg.sender, amount1);
    }

    /// @notice Burns shares and credits both tokens to the caller's internal balances.
    function removeLiquidityInternal(
        address token0,
        address token1,
        uint256 shares,
        uint256 amount0Min,
        uint256 amount1Min,
        uint256 deadline
    ) external nonReentrant returns (uint256 amount0, uint256 amount1) {
        if (block.timestamp > deadline) revert Expired();
        (amount0, amount1) = _remove(token0, token1, shares, amount0Min, amount1Min);
        _credit(msg.sender, _tokenId(token0), amount0);
        _credit(msg.sender, _tokenId(token1), amount1);
    }

    /// @dev All state is final when this returns; the caller only delivers the tokens (CEI).
    function _remove(address token0, address token1, uint256 shares, uint256 min0, uint256 min1)
        private
        returns (uint256 amount0, uint256 amount1)
    {
        bytes32 id = _sortedPoolId(token0, token1);
        Pool memory p = pools[id];
        uint256 supply = totalSupply[uint256(id)];
        if (supply == 0) revert InsufficientLiquidityBurned();

        amount0 = shares * p.reserve0 / supply;
        amount1 = shares * p.reserve1 / supply;
        if (amount0 == 0 || amount1 == 0) revert InsufficientLiquidityBurned();
        if (amount0 < min0) revert InsufficientAmount0();
        if (amount1 < min1) revert InsufficientAmount1();

        _debit(msg.sender, uint256(id), shares);
        totalSupply[uint256(id)] = supply - shares;
        emit Transfer(msg.sender, msg.sender, address(0), uint256(id), shares);
        _update(id, p, p.reserve0 - amount0, p.reserve1 - amount1);
        emit Burn(id, msg.sender, amount0, amount1, shares);
    }

    /// @notice Multi-hop exact-in swap paid from and credited to the caller's internal balances.
    function swapInternal(address[] calldata path, uint256 amountIn, uint256 amountOutMin, uint256 deadline)
        external
        nonReentrant
        returns (uint256 amountOut)
    {
        if (block.timestamp > deadline) revert Expired();
        if (path.length < 2) revert InvalidPath();
        _debit(msg.sender, _tokenId(path[0]), amountIn);
        amountOut = _route(path, amountIn, amountOutMin);
        _credit(msg.sender, _tokenId(path[path.length - 1]), amountOut);
    }

    /// @notice Multi-hop exact-in swap: pulls path[0] (the received amount is what is swapped), pushes the output to `to`.
    function swapExactIn(address[] calldata path, uint256 amountIn, uint256 amountOutMin, address to, uint256 deadline)
        external
        nonReentrant
        returns (uint256 amountOut)
    {
        if (block.timestamp > deadline) revert Expired();
        if (path.length < 2) revert InvalidPath();
        if (to == address(this)) revert InvalidReceiver();
        amountOut = _route(path, _pull(path[0], amountIn), amountOutMin);
        SafeTransferLib.safeTransfer(path[path.length - 1], to, amountOut);
    }

    /// @notice Multi-hop exact-in swap: pulls path[0] from the wallet, credits the output to the caller's internal balance.
    function swapToInternal(address[] calldata path, uint256 amountIn, uint256 amountOutMin, uint256 deadline)
        external
        nonReentrant
        returns (uint256 amountOut)
    {
        if (block.timestamp > deadline) revert Expired();
        if (path.length < 2) revert InvalidPath();
        amountOut = _route(path, _pull(path[0], amountIn), amountOutMin);
        _credit(msg.sender, _tokenId(path[path.length - 1]), amountOut);
    }

    /// @notice Multi-hop exact-in swap: debits path[0] from the caller's internal balance, pushes the output to `to`.
    function swapFromInternal(
        address[] calldata path,
        uint256 amountIn,
        uint256 amountOutMin,
        address to,
        uint256 deadline
    ) external nonReentrant returns (uint256 amountOut) {
        if (block.timestamp > deadline) revert Expired();
        if (path.length < 2) revert InvalidPath();
        if (to == address(this)) revert InvalidReceiver();
        _debit(msg.sender, _tokenId(path[0]), amountIn);
        amountOut = _route(path, amountIn, amountOutMin);
        SafeTransferLib.safeTransfer(path[path.length - 1], to, amountOut);
    }

    function _route(address[] calldata path, uint256 amountIn, uint256 amountOutMin)
        private
        returns (uint256 amountOut)
    {
        amountOut = amountIn;
        for (uint256 i; i + 1 < path.length; ++i) {
            amountOut = _swap(path[i], path[i + 1], amountOut);
        }
        if (amountOut < amountOutMin) revert InsufficientOutputAmount();
    }

    /// @dev V2 formula (0.3% fee). The K check is implied: amountOut is computed here, not chosen by the caller.
    function _swap(address tokenIn, address tokenOut, uint256 amountIn) private returns (uint256 amountOut) {
        if (amountIn == 0) revert InsufficientInputAmount();
        if (amountIn > type(uint112).max) revert Overflow();
        bool zeroForOne = tokenIn < tokenOut;
        bytes32 id = zeroForOne ? poolId(tokenIn, tokenOut) : poolId(tokenOut, tokenIn);
        Pool memory p = pools[id];
        (uint256 reserveIn, uint256 reserveOut) =
            zeroForOne ? (uint256(p.reserve0), uint256(p.reserve1)) : (uint256(p.reserve1), uint256(p.reserve0));
        if (reserveIn == 0 || reserveOut == 0) revert InsufficientLiquidity();

        uint256 amountInWithFee = amountIn * 997;
        amountOut = amountInWithFee * reserveOut / (reserveIn * 1000 + amountInWithFee);
        if (amountOut == 0) revert InsufficientOutputAmount();

        if (zeroForOne) {
            _update(id, p, reserveIn + amountIn, reserveOut - amountOut);
            emit Swap(id, msg.sender, amountIn, 0, 0, amountOut);
        } else {
            _update(id, p, reserveOut - amountOut, reserveIn + amountIn);
            emit Swap(id, msg.sender, 0, amountIn, amountOut, 0);
        }
    }

    function _sortedPoolId(address token0, address token1) private pure returns (bytes32) {
        if (token0 >= token1 || token0 == address(0)) revert UnsortedTokens();
        return poolId(token0, token1);
    }

    /// @dev Same as UniswapV2Pair._update: uint112 bounds, TWAP accumulators, packed reserves, Sync.
    ///      `p` is the pool as it was before this operation.
    function _update(bytes32 id, Pool memory p, uint256 balance0, uint256 balance1) internal {
        if (balance0 > type(uint112).max || balance1 > type(uint112).max) revert Overflow();
        uint32 blockTimestamp = uint32(block.timestamp);
        unchecked {
            uint32 timeElapsed = blockTimestamp - p.blockTimestampLast; // overflow is desired
            if (timeElapsed > 0 && p.reserve0 != 0 && p.reserve1 != 0) {
                Oracle storage o = oracles[id];
                o.price0CumulativeLast += (uint256(p.reserve1) << 112) / p.reserve0 * timeElapsed;
                o.price1CumulativeLast += (uint256(p.reserve0) << 112) / p.reserve1 * timeElapsed;
            }
        }
        pools[id] = Pool(uint112(balance0), uint112(balance1), blockTimestamp);
        emit Sync(id, uint112(balance0), uint112(balance1));
    }
}
