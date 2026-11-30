<p align="center">
  <img src="logo.png" width="250px" alt="HuffSwap Logo" />
</p>

<h1 align="center">HuffSwap V2 Core</h1>

<p align="center">A UniswapV2-compatible AMM pair written in Huff, with a Solidity factory.</p>

<p align="center">
  <a href="https://github.com/eugenioclrc/huffswap-v2-core/actions/workflows/test.yml"><img src="https://github.com/eugenioclrc/huffswap-v2-core/actions/workflows/test.yml/badge.svg" alt="Tests" /></a>
  <img src="https://img.shields.io/badge/Huff-huff--neo-6b4fbb" alt="Huff Neo" />
  <img src="https://img.shields.io/badge/Solidity-0.8.25-363636?logo=solidity" alt="Solidity 0.8.25" />
  <img src="https://img.shields.io/badge/EVM-cancun-3c3c3d?logo=ethereum" alt="EVM cancun" />
  <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT license" />
</p>

<p align="center">
  <a href="#benchmarks">Benchmarks</a> ·
  <a href="#optimizations">Optimizations</a> ·
  <a href="#getting-started">Getting started</a> ·
  <a href="#using-it-with-uniswapv2-periphery">Periphery</a> ·
  <a href="#differences-from-uniswapv2">Differences</a>
</p>

## Overview

HuffSwap V2 Core is a permissionless constant-product AMM for ERC20 tokens. It is based on Uniswap V2 and is meant to be compatible with it: events, return values, reserves, TWAP accumulators and fee math match `UniswapV2Pair` (see [Differences from UniswapV2](#differences-from-uniswapv2) for the exceptions).

Most of the pair and its LP token are written in [BALLS](https://github.com/eugenioclrc/balls) (`.balls` files), which generates the Huff (`.huff`) sources; the dispatcher (`src/LPToken.huff`) and a few macros are hand-written Huff. The pair is compiled with [Huff Neo](https://github.com/cakevm/huff-neo) and deployed by a Solidity factory, `src/Factory.sol`.

## Highlights

Measured against `UniswapV2Pair` from the same state (details in [Benchmarks](#benchmarks)):

- `swap` is 15.4% to 18.2% cheaper, depending on whether it is the first swap in the block.
- `mint` is 23.7% cheaper and `burn` is 21.6% cheaper.
- Deploying a pair costs 1,612,899 gas instead of 2,657,678 (create + initialize), which is 39.3% less.
- Runtime bytecode is 7,243 bytes instead of 11,293 (35.9% smaller).
- Pair addresses follow `UniswapV2Library.pairFor`, so the UniswapV2 periphery works with a new `INIT_CODE_HASH` (except the `permit` functions).
- The LP token also implements ERC1363 and ERC165.

## Table of contents

- [Benchmarks](#benchmarks)
  - [vs UniswapV2](#vs-uniswapv2)
  - [vs the previous version](#vs-the-previous-version)
  - [Factory, dispatcher and build](#factory-dispatcher-and-build)
- [Optimizations](#optimizations)
- [Getting started](#getting-started)
- [Using it with UniswapV2 periphery](#using-it-with-uniswapv2-periphery)
- [Differences from UniswapV2](#differences-from-uniswapv2)
- [Project layout](#project-layout)
- [Contributing](#contributing)

## Benchmarks

All figures are gas per call from `test/Comparison.gas.t.sol`:

```bash
forge test --mc ComparisonGasTest -vvvv   # prints uni:<op> and huff:<op>
```

Both pairs start from the same state (same reserves, history and protocol fee on). Each measurement runs in its own test so storage starts cold, and the router flow is reproduced: tokens are transferred to the pair in the same transaction before `swap`/`mint`/`burn`. Figures include the cold `CALL` into the pair but not the 21,000 base cost or calldata.

### vs UniswapV2

The reference is `test/UniswapV2Pair.json` (solc 0.5.16, optimizer 999,999 runs), with a factory stub that serves `feeTo()` from storage.

| Function | UniswapV2 | HuffSwap | Saved | % |
|---|---:|---:|---:|---:|
| `swap` (first in the block) | 83,678 | 70,831 | 12,847 | 15.4% |
| `swap` (later in the same block) | 68,753 | 56,254 | 12,499 | 18.2% |
| `swap` with callback (flash swap) | 88,890 | 75,719 | 13,171 | 14.8% |
| `mint` (add liquidity) | 152,030 | 115,958 | 36,072 | 23.7% |
| `burn` (remove liquidity) | 178,089 | 139,710 | 38,379 | 21.6% |
| `sync` | 62,440 | 52,063 | 10,377 | 16.6% |
| `skim` | 87,201 | 75,790 | 11,411 | 13.1% |
| `transfer` | 57,095 | 56,340 | 755 | 1.3% |
| `transferFrom` | 60,857 | 59,661 | 1,196 | 2.0% |
| `approve` | 51,697 | 51,349 | 348 | 0.7% |
| Deploy a pair (create + initialize) | 2,657,678 | 1,612,899 | 1,044,779 | 39.3% |
| Runtime bytecode (bytes) | 11,293 | 7,243 | 4,050 | 35.9% |

<details>
<summary>View functions</summary>

| Function | UniswapV2 | HuffSwap | Saved | % |
|---|---:|---:|---:|---:|
| `getReserves` | 5,933 | 5,731 | 202 | 3.4% |
| `balanceOf` | 7,879 | 7,644 | 235 | 3.0% |
| `allowance` | 10,274 | 9,993 | 281 | 2.7% |
| `totalSupply` | 5,455 | 5,309 | 146 | 2.7% |
| `kLast` | 5,455 | 5,309 | 146 | 2.7% |
| `price0CumulativeLast` | 5,454 | 5,309 | 145 | 2.7% |
| `token0` / `token1` | 5,496 | 3,278 | 2,218 | 40.4% |
| `factory` | 5,517 | 3,278 | 2,239 | 40.6% |
| `name` / `symbol` | 4,281 | 3,774 | 507 | 11.8% |
| `decimals` | 3,370 | 3,215 | 155 | 4.6% |
| `MINIMUM_LIQUIDITY` | 3,310 | 3,209 | 101 | 3.1% |

</details>

### vs the previous version

The same test run against the pair at commit `b9c2d9b` (before the [optimizations](#optimizations) below). That version deployed with constructor arguments, so its deploy row is a plain `CREATE` with the arguments appended.

| Function | b9c2d9b | Now | Change | % |
|---|---:|---:|---:|---:|
| `swap` (first in the block) | 70,968 | 70,831 | −137 | −0.2% |
| `swap` (later in the same block) | 60,859 | 56,254 | −4,605 | −7.6% |
| `swap` with callback | 75,856 | 75,719 | −137 | −0.2% |
| `mint` | 116,063 | 115,958 | −105 | −0.1% |
| `burn` | 139,969 | 139,710 | −259 | −0.2% |
| `sync` | 52,159 | 52,063 | −96 | −0.2% |
| `skim` | 75,784 | 75,790 | +6 | +0.0% |
| `transfer` | 56,397 | 56,340 | −57 | −0.1% |
| `getReserves` | 5,805 | 5,731 | −74 | −1.3% |
| `token0` / `token1` | 3,353 | 3,278 | −75 | −2.2% |
| `factory` | 3,376 | 3,278 | −98 | −2.9% |
| Deploy a pair | 1,855,063 | 1,612,899 | −242,164 | −13.1% |
| Runtime bytecode (bytes) | 8,247 | 7,243 | −1,004 | −12.2% |

The same changes fixed several correctness issues (unmasked `to` addresses, tokens that return `false`, wrong `Swap` and `Burn` event data, event order in `mint`), and those checks cost a few gas each. That's why most rows move by less than 300 gas and `skim` is 6 gas more expensive.

### Factory, dispatcher and build

| What | Before | Now |
|---|---:|---:|
| `factory.createPair` (same pair code, CREATE3 → CREATE2 + `parameters()`) | 1,621,953 gas | 1,585,547 gas |
| Dispatcher, average over the 29 selectors (`test/Dispatch.gas.t.sol`) | binary search | ~40 gas less, +44 bytes |
| `./build.sh` with no source changes | ~21 s (everything recompiled) | 0.8 s |

## Optimizations

**Execution**

- **Jumptable dispatcher.** `swap` is checked first; every other selector goes through a 64-entry packed jumptable indexed by a perfect hash, `((sig * 215) >> 17) & 63`, and the target re-checks the full selector. `build.sh` fails if a new function collides or has no entry.
- **TWAP update skipped within a block.** The price accumulators are only updated when `timeElapsed != 0`. Before, every swap after the first one in a block still paid 2 cold `SLOAD`s and 2 no-op `SSTORE`s (−4,605 gas on those swaps).
- **Immutables in the code.** `factory`, `token0` and `token1` are appended to the runtime by the constructor and read with `CODECOPY` instead of `SLOAD`. `swap` reads `token0` and `token1` once and passes them along.
- **Transient reentrancy lock** at transient slot `0` (`PUSH0` instead of a `PUSH21`).
- **Cheaper UQ112x112 math.** `shl(112, r)` instead of `mul` plus masks (reserves are already below 2^112), and one overflow check on `or(balance0, balance1)` instead of two.
- **Branchless `amountIn`**: `mul(gt(balance, x), sub(balance, x))`.
- **`burn` reuses values on the stack**: it zeroes the pair's own LP balance and updates `totalSupply` without reading them again, and `kLast` is computed without `SafeMul` because both balances were already checked to fit in `uint112`.
- **No protocol-fee mint when the fee rounds to 0** (no `Transfer` event, no `SSTORE`s), as in UniswapV2.

**Deployment**

- **CREATE2 with a constant initcode.** The pair constructor takes no arguments: it reads `token0`/`token1` from `factory.parameters()`, which the factory keeps in transient storage during `createPair`. This is cheaper than CREATE3 and makes pair addresses compatible with `UniswapV2Library.pairFor`.
- **1,004 fewer runtime bytes** than the previous version. At 200 gas per deployed byte, that is most of the deploy saving.

**Tooling**

- `build.sh` replaces six scripts. It only re-runs BALLS for sources whose content, flags or BALLS version changed (stamps in `.build-cache/`), and keeps `pair.bytecode` and `src/Factory.sol` in sync.
- The CI workflow installs Huff Neo and runs the tests on push and pull request.

## Getting started

### Prerequisites

You need [Foundry](https://book.getfoundry.sh/getting-started/installation) to build and test.

[BALLS](https://github.com/eugenioclrc/balls) and Huff Neo are only needed if you want to modify the pair code and recompile it. Huff Neo (`hnc`) is also used by the tests through `ffi`.

1. Install BALLS (maintained fork, v0.0.2+):
   ```bash
   cargo install --locked --git https://github.com/eugenioclrc/balls
   ```
2. Install [Huff Neo](https://github.com/cakevm/huff-neo). The contracts target the `cancun` EVM (PUSH0 is used for zero values):
   ```bash
   curl -L https://raw.githubusercontent.com/cakevm/huff-neo/main/hnc-up/install | bash
   hnc-up
   ```

### Clone and build

```bash
git clone --recursive https://github.com/eugenioclrc/huffswap-v2-core.git
cd huffswap-v2-core
forge build
```

### Test

```bash
forge test
```

### Recompile the Huff sources

```bash
./build.sh          # only re-runs BALLS for sources that changed
FORCE=1 ./build.sh  # rebuild everything
```

This regenerates the Huff files from the `.balls` sources, writes `pair.bytecode` and updates the pair bytecode embedded in `src/Factory.sol`. The test `test_factoryPairMatchesHuffSource` fails if they drift.

BALLS can use about 3 GB of RAM on `src/SWAP/Mint.balls`. On Linux you can cap it with:

```bash
systemd-run --scope -p MemoryLimit=14000M ./build.sh
```

### Formal verification

Symbolic tests live in `test/halmos/` and run with [Halmos](https://github.com/a16z/halmos):

```bash
sh formal-verification.sh
```

## Using it with UniswapV2 periphery

Pairs are created like in UniswapV2: `CREATE2` with salt `keccak256(abi.encodePacked(token0, token1))` and the same creation code for every pair. The pair constructor takes no arguments: it reads `token0` and `token1` from `factory.parameters()` (transient storage, only set during `createPair`) and uses the caller as its factory. So `UniswapV2Library.pairFor` works unchanged once `INIT_CODE_HASH` is set to `factory.pairCodeHash()`, and `test/Factory.t.sol` checks that formula.

The factory exposes `getPair` (any token order), `allPairs`, `allPairsLength` and `createPair` like `UniswapV2Factory`. It has no `feeTo`/`feeToSetter`: the protocol fee is always minted to the factory, and its owner can `withdraw` it.

## Differences from UniswapV2

Events, return values, reserves, TWAP accumulators and fee math match UniswapV2Pair (checked by `test/LP.parity.t.sol`). Known differences:

- The protocol fee is always on and minted to the factory (no `feeTo()` lookup).
- `sync()` reverts with `InsufficientLiquidity()` if either balance is 0.
- Errors are custom errors instead of revert strings.
- The LP token also implements ERC1363 (`transferAndCall`, `transferFromAndCall`, `approveAndCall`) and ERC165.
- No EIP-2612 `permit` (nor `nonces` / `DOMAIN_SEPARATOR`): ERC1363 covers the one-transaction flows instead (`transferAndCall` / `approveAndCall` to a contract implementing `onTransferReceived` / `onApprovalReceived`). `UniswapV2Router02.removeLiquidityWithPermit` and `removeLiquidityETHWithPermit` therefore revert; `removeLiquidity` after an `approve` works.

## Project layout

```
src/
  Factory.sol      Solidity factory that deploys pairs
  LPToken.huff     Pair contract entrypoint
  Storage.huff     Storage layout
  SWAP/            Pair logic: mint, burn, swap, skim, sync, reserves update
  ERC20/           LP token ERC20 implementation
  ERC1363/         transferAndCall, transferFromAndCall, approveAndCall
  ERC165/          Interface detection
  libraries/       SafeERC20, SafeMath, reentrancy guard, errors, hashing
  interfaces/      Solidity interfaces
  mocks/           Huff mocks used by tests
test/
  LP.*.t.sol       Pair unit tests (mint, burn, swap, update, flash loans)
  LP.parity.t.sol  Behavior parity with UniswapV2Pair
  *.gas.t.sol      Gas measurements, including Comparison.gas.t.sol
  halmos/          Symbolic tests for formal verification
  UniswapV2Pair.json  Reference UniswapV2Pair artifact
pair.bytecode      Compiled pair bytecode embedded in the factory
build.sh           Regenerates Huff from BALLS and rebuilds the bytecode
```

## Previous work

This project builds upon the [UniswapV2-core](https://github.com/Uniswap/v2-core/) contracts and aims for compatibility with them. It also draws inspiration from earlier efforts to rebuild the pair contract in Huff, such as [UniswapV2-Huff](https://github.com/AmadiMichael/UniswapV2-Huff/).

## Contributing

Contributions are welcome:

1. Fork the repository.
2. Create a branch for your feature or bugfix.
3. Make your changes in the `.balls` sources or in the hand-written Huff (`src/LPToken.huff`, and the macros outside the `// balls-insert-start` / `// balls-insert-end` markers). Don't edit generated code (the `main.huff` files and anything between the markers). Then run `./build.sh`.
4. Run `forge test`.
5. Open a pull request with a detailed description of your changes.

## License

HuffSwap V2 Core is released under the MIT License.

## Contact

For questions or support, please open an issue in this repository or [reach out on Twitter](https://twitter.com/eugenioclrc).
