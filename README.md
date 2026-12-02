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

- `swap` is 15.8% to 18.8% cheaper, depending on whether it is the first swap in the block.
- `mint` is 23.8% cheaper and `burn` is 21.9% cheaper.
- Deploying a pair costs 1,651,225 gas instead of 2,656,658 (create + initialize), which is 37.8% less.
- Runtime bytecode is 7,428 bytes instead of 11,293 (34.2% smaller).
- Pair addresses follow `UniswapV2Library.pairFor`, so the UniswapV2 periphery works with a new `INIT_CODE_HASH` (except the `permit` functions).
- The LP token also implements ERC1363 and ERC165.

## Table of contents

- [Benchmarks](#benchmarks)
  - [vs UniswapV2](#vs-uniswapv2)
  - [Factory and build](#factory-and-build)
- [Optimizations](#optimizations)
- [Getting started](#getting-started)
- [Using it with UniswapV2 periphery](#using-it-with-uniswapv2-periphery)
- [Differences from UniswapV2](#differences-from-uniswapv2)
- [Vault (experimental)](#vault-experimental)
- [Project layout](#project-layout)
- [Contributing](#contributing)

## Benchmarks

All figures are gas per call from `test/Comparison.gas.t.sol`:

```bash
forge test --mc ComparisonGasTest -vvvv   # prints uni:<op> and huff:<op>
```

Both pairs start from the same state (same reserves, history and protocol fee on). Each measurement runs in its own test so storage starts cold, and the router flow is reproduced: tokens are transferred to the pair in the same transaction before `swap`/`mint`/`burn`. Figures include the cold `CALL` into the pair but not the 21,000 base cost or calldata.

Compiler settings: every Solidity contract in these measurements (`src/Factory.sol`, the mock ERC20 tokens, the test contracts and the factory stand-ins) is built with solc 0.8.25, the optimizer on and 1,000,000 runs (`foundry.toml`). The pairs themselves don't depend on that (one is Huff, the other a prebuilt artifact), but each figure includes the token calls and the test contract's call overhead, which do.

### vs UniswapV2

The reference is `test/UniswapV2Pair.json` (solc 0.5.16, optimizer 999,999 runs), with a factory stub that serves `feeTo()` from storage.

| Function | UniswapV2 | HuffSwap | Saved | % |
|---|---:|---:|---:|---:|
| `swap` (first in the block) | 81,405 | 68,580 | 12,825 | 15.8% |
| `swap` (later in the same block) | 66,480 | 54,003 | 12,477 | 18.8% |
| `swap` with callback (flash swap) | 84,499 | 71,350 | 13,149 | 15.6% |
| `mint` (add liquidity) | 150,816 | 114,972 | 35,844 | 23.8% |
| `burn` (remove liquidity) | 174,371 | 136,242 | 38,129 | 21.9% |
| `sync` | 61,802 | 51,447 | 10,355 | 16.8% |
| `skim` | 84,626 | 73,237 | 11,389 | 13.5% |
| `transfer` | 56,543 | 55,788 | 755 | 1.3% |
| `transferFrom` | 60,147 | 58,951 | 1,196 | 2.0% |
| `approve` | 51,145 | 50,803 | 342 | 0.7% |
| Deploy a pair (create + initialize) | 2,656,658 | 1,651,225 | 1,005,433 | 37.8% |
| Runtime bytecode (bytes) | 11,293 | 7,428 | 3,865 | 34.2% |

<details>
<summary>View functions</summary>

| Function | UniswapV2 | HuffSwap | Saved | % |
|---|---:|---:|---:|---:|
| `getReserves` | 5,634 | 5,432 | 202 | 3.6% |
| `balanceOf` | 7,509 | 7,280 | 229 | 3.0% |
| `allowance` | 9,746 | 9,477 | 269 | 2.8% |
| `totalSupply` | 5,296 | 5,150 | 146 | 2.8% |
| `kLast` | 5,296 | 5,150 | 146 | 2.8% |
| `price0CumulativeLast` | 5,295 | 5,150 | 145 | 2.7% |
| `token0` / `token1` | 5,352 | 3,134 | 2,218 | 41.4% |
| `factory` | 5,373 | 3,134 | 2,239 | 41.7% |
| `name` / `symbol` | 3,962 | 3,455 | 507 | 12.8% |
| `decimals` | 3,239 | 3,084 | 155 | 4.8% |
| `MINIMUM_LIQUIDITY` | 3,151 | 3,050 | 101 | 3.2% |

</details>

### Factory and build

| What | Cost |
|---|---:|
| `factory.createPair` (`test/Factory.gas.t.sol`) | 1,620,238 gas |
| `./build.sh` with no source changes | 0.8 s |
| `FORCE=1 ./build.sh` (full rebuild) | ~7 s |

## Optimizations

**Execution**

- **Jumptable dispatcher.** `swap` is checked first; every other selector goes through a 64-entry packed jumptable indexed by a perfect hash, `((sig * 215) >> 17) & 63`, and the target re-checks the full selector. `build.sh` fails if a new function collides or has no entry.
- **TWAP update skipped within a block.** The price accumulators are only updated when `timeElapsed != 0`, so swaps after the first one in a block skip 2 cold `SLOAD`s and 2 `SSTORE`s that would not change anything.
- **Immutables in the code.** `factory`, `token0` and `token1` are appended to the runtime by the constructor and read with `CODECOPY` instead of `SLOAD`. `swap` reads `token0` and `token1` once and passes them along.
- **Transient reentrancy lock** at transient slot `0`, which compiles to `PUSH0`.
- **Cheaper UQ112x112 math.** `shl(112, r)` with no masks (reserves are already below 2^112), and a single overflow check on `or(balance0, balance1)`.
- **Branchless `amountIn`**: `mul(gt(balance, x), sub(balance, x))`.
- **`burn` reuses values on the stack**: it zeroes the pair's own LP balance and updates `totalSupply` without reading them again, and `kLast` is computed without `SafeMul` because both balances were already checked to fit in `uint112`.
- **No protocol-fee mint when the fee rounds to 0** (no `Transfer` event, no `SSTORE`s), as in UniswapV2.

**Deployment**

- **CREATE2 with a constant initcode.** The pair constructor takes no arguments: it reads `token0`/`token1` from `factory.parameters()`, which the factory keeps in transient storage during `createPair`. Pair addresses are therefore compatible with `UniswapV2Library.pairFor`.
- **Small runtime** (7,428 bytes). Deployed code costs 200 gas per byte, which is most of what `createPair` pays.

**Tooling**

- `build.sh` only re-runs BALLS for sources whose content, flags or BALLS version changed (stamps in `.build-cache/`), and keeps `pair.bytecode` and `src/Factory.sol` in sync.
- The CI workflow installs Huff Neo and runs the tests on push and pull request.

## Getting started

### Prerequisites

You need [Foundry](https://book.getfoundry.sh/getting-started/installation) to build and test.

[BALLS](https://github.com/eugenioclrc/balls) and Huff Neo are only needed if you want to modify the pair code and recompile it. Huff Neo (`hnc`) is also used by the tests through `ffi`.

1. Install BALLS (maintained fork, v0.0.3+):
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

Symbolic tests live in `test/halmos/` and run with [Halmos](https://github.com/a16z/halmos) (about 5 minutes, solver memory capped at 3 GB):

```bash
bash formal-verification.sh
```

Each check starts from any symbolic state that satisfies the pair's invariants and runs one call: token accounting and storage frame for every entry point, reserves and TWAP after `sync`/`mint`/`burn`/`swap`, reentrancy, ERC1363 hooks, the factory and SafeMath. The fee-adjusted K inequality of `swap` is nonlinear: halmos proves it only for balances below 2^48 wei; for real amounts it rests on the contract computing the same expression as UniswapV2 (no overflow below 2^112) and on the differential fuzzing below, with amounts up to 10^27.

`forge test` also runs two kinds of property tests:

- `test/invariant/`: random sequences of mint, burn, swap, flash swap, sync, skim and transfers on HuffSwap and `UniswapV2Pair` side by side, comparing the full state after every step.
- `test/Regressions.t.sol`: one fuzz property per bug ever fixed in the pair. `REGRESSION_REV=<commit>` runs them against an older pair.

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

## Vault (experimental)

`src/vault/` is a different design, written in Solidity as a reference before any Huff port. It is one singleton contract that holds every token, with the pools inside it and an internal balance ledger for users:

- **Ledger:** ERC-6909 (`balanceOf(owner, id)`, `transfer`, `transferFrom`, `approve`, `setOperator`). Token ids are `uint256(uint160(token))`. LP shares live in the same ledger with `id = uint256(poolId)`.
- **Pools:** V2 math (0.3% fee, `MINIMUM_LIQUIDITY`, uint112 reserves, TWAP accumulators), stored as one packed slot per pool. There is no `skim`/`sync`: tokens sent straight to the vault belong to nobody.
- **Entry points:** `deposit`/`withdraw` are optional: every action has a wallet and an internal variant, and LP shares always live in the ledger.
  - Liquidity (router-style optimal amounts, mins and deadline): `addLiquidity` / `removeLiquidity` use the caller's wallet (tokens pulled and sent). With a fee-on-transfer token, `addLiquidity` pairs on the received amounts, mints shares on them, and credits the unpaired rest of the other token to the caller's internal balance; the mins apply to the paired amounts. Pulls credit at most the requested amount: tokens a third party delivers during `transferFrom` belong to nobody; `addLiquidityInternal` / `removeLiquidityInternal` use the internal balance.
  - Swaps: `swapExactIn` (wallet to wallet), `swapInternal` (internal to internal), `swapToInternal` (pulls the input, credits the output to the internal balance) and `swapFromInternal` (debits the internal balance, pushes the output to `to`).
- **Events:** `Transfer` (ERC-6909) only for `deposit`, `withdraw`, `transfer`, `transferFrom` and LP share mint/burn. Balance moves between a user and a pool (add, remove, swap) are carried by `Mint`, `Burn` and `Swap` instead, which saves two logs per swap. An indexer must read those too.

Gas, measured in `test/vault/Vault.gas.t.sol` (same bot, same pools). The vault, the bot and the mock tokens are built with solc 0.8.25, the optimizer on and 1,000,000 runs:

| Scenario | Huff pair | UniswapV2 | Vault |
| --- | --- | --- | --- |
| 1 hop, internal balances (`swapInternal`) | 56,491 | 69,316 | **38,027** |
| 2 hops, internal balances | 97,182 | 122,832 | **60,297** |
| 1 hop, pull and push (`swapExactIn`) | 56,491 | 69,316 | 62,768 |
| 2 hops, pull and push | 97,182 | 122,832 | 85,038 |
| 1 hop, wallet in, internal out (`swapToInternal`) | | | 52,287 |
| 1 hop, internal in, wallet out (`swapFromInternal`) | | | 48,419 |
| 2 hops, `swapToInternal` / `swapFromInternal` | | | 74,557 / 70,689 |
| `addLiquidity` (wallet) / `addLiquidityInternal` | | | 68,343 / 39,496 |
| `removeLiquidity` (wallet) / `removeLiquidityInternal` | | | 59,147 / 38,511 |
| `deposit` / `withdraw` | | | 31,197 / 27,123 |

The same test built with via-IR (`FOUNDRY_PROFILE=ir forge test --mp test/vault/Vault.gas.t.sol -vv`, same runs). That build compiles the bot and the mock tokens with via-IR too, so the pair figures change as well; compare within this table, not across the two:

| Scenario | Huff pair | UniswapV2 | Vault |
| --- | --- | --- | --- |
| 1 hop, internal balances (`swapInternal`) | 55,948 | 68,773 | **36,819** |
| 2 hops, internal balances | 96,199 | 121,849 | **58,445** |
| 1 hop, pull and push (`swapExactIn`) | 55,948 | 68,773 | 61,091 |
| 2 hops, pull and push | 96,199 | 121,849 | 82,717 |

The vault pays off for traders who keep a balance in it (arbitrage bots: break-even after about 4 one-hop or 2 two-hop swaps) and for multi-hop routes. A single one-hop swap without a deposit costs more than the Huff pair.

Token support:

- **Fee-on-transfer, input side:** supported. `deposit`, `addLiquidity`, `swapExactIn` and `swapToInternal` credit what the vault actually received.
- **Fee-on-transfer, output side:** `amountOutMin` in `swapExactIn`, `swapFromInternal` and wallet `removeLiquidity` (every function that pushes tokens) bounds what the vault sends, not what the receiver gets (same as UniswapV2's plain router functions). Include the output token's fee in the minimum.
- **Not supported:** rebasing and reflection tokens, and tokens that charge the sender on top of the amount. The ledger never syncs with the real balance, so these break the solvency rule `balanceOf(vault) >= Σ balances + Σ reserves`.
- **balanceOf must succeed:** a failed or short `balanceOf` reverts the pull instead of reading as zero.
- **Dust input:** a wallet `addLiquidity` with zero or dust input reverts `InsufficientInputAmount` (nothing was received), while `addLiquidityInternal` reverts `InsufficientLiquidityMinted`.
- **Receivers:** `transfer`/`transferFrom` to `address(0)` or the vault revert, and so does `swapExactIn` / `swapFromInternal` with `to` set to the vault.

Tests: `test/vault/` (unit), `test/invariant/VaultDifferential.t.sol` (vault pool vs UniswapV2Pair on every action, plus solvency and share-supply invariants).

### Huff port

The vault is also ported to Huff, as an experiment: the Solidity vault stays the main product. `src/Vault.huff` is the entry point (the dispatcher) and `src/vault/huff/` holds the rest: the logic is written in BALLS (`*.balls`), and `./build.sh` compiles each source to the `.huff` next to it and assembles them, with the hand-written macros of `template.huff` (branches, checks, the hop loop), into `main.huff`. Don't edit the generated files.

`src/vault/*.sol` stays the reference. The port has the same ABI, events (topics and data), errors, return data and revert data, and the tests hold it to that:

- Every vault suite (ledger, liquidity, swaps, the differential against `UniswapV2Pair`, the gas test) runs on both implementations through a `_deployVault()` seam; its `*Huff` subclass deploys `src/Vault.huff`.
- `test/vault/Huff*.t.sol` sends the same call to both vaults and compares success, return or revert data and the vault's logs, including malformed calldata, dirty addresses, panics and reentrancy.
- `test/invariant/VaultEquivalence.t.sol` applies the same random actions to both and compares results, logs and every view after each step: 32 runs of 100 calls per invariant in `forge test`, and a longer campaign of 400k calls (2,000 runs of 200) has also passed.
- A halmos proof of the equivalence is prepared (`test/halmos/equiv` on branch `feat/vault-huff-fv`) but has not been run on the final bytecode yet.

**Storage layout.** A pool lives at slot `poolId`, its price accumulators at `poolId + 1` and `poolId + 2`, and its LP supply at `poolId + 3`. Balances, allowances and operators are keccak slots with a tag in the first word (see the header of `template.huff`). Using `poolId` as the slot saves a keccak per hop, but `pools`, `oracles` and `totalSupply` read those raw slots: for an id that is not a pool they can return a word of another kind (someone's balance, for example) where the Solidity vault returns 0. For any real token pair, created or not, `pools(poolId(a, b))`, `oracles(poolId(a, b))` and `totalSupply(poolId(a, b))` are exact, so `totalSupply(poolId(token0, token1)) == 0` is a valid "no pool yet" test; don't pass ids from anywhere else. No function that writes takes a raw id.

**Build.** `./build.sh` regenerates the vault along with the pair. With BALLS 0.0.4 it also rewrites `pair.bytecode`, `src/ERC1363/ApproveAndCall.huff`, `src/ERC1363/main.huff` and `src/Factory.sol` (last generated with 0.0.3). Don't commit those four:

```bash
git checkout -- pair.bytecode src/ERC1363/ApproveAndCall.huff src/ERC1363/main.huff src/Factory.sol
```

**Gas.** `forge test --mt test_gasEveryFunction -vv` prints one row per function for each implementation (`VaultGasTest` is the Solidity vault, `VaultGasTestHuff` the Huff one). The same bot makes every call on the same pools, and each row replays the same state from a snapshot, so every row starts cold: the vault, the tokens and every slot are touched for the first time in the transaction. Swaps and liquidity changes run 12 seconds after the pool's last update, so they pay the TWAP write, unless the row says "same block". Figures are the `CALL` into the vault, without the 21,000 base cost or calldata. Swaps go from token A to token B (`zeroForOne`) unless the row says otherwise; the other direction costs 10 gas more per hop in the Huff vault (one jump).

The Solidity vault is measured in two builds, both solc 0.8.25 with the optimizer at 1,000,000 runs: the default one and via-IR. Δ is taken against via-IR, the cheaper Solidity build on every function that writes except `withdraw`. The via-IR, Huff and Δ columns come from one run, `FOUNDRY_PROFILE=ir forge test --mp 'test/vault/{Vault.gas,HuffSwap}.t.sol' --mt test_gasEveryFunction -vv` (`--mp` keeps the via-IR compile to the gas tests), and the first column from the default run. Each run also compiles the bot and the mock tokens with its own settings, which moves both vaults' figures by the same amount: a Δ taken within one run doesn't depend on it, but figures from different runs don't compare (in the default run the Huff vault measures 5 gas less on the rows that don't call a token, and 195 to 819 gas more on those that do).

In short:

- **Most of the saving comes from the vault design.** Through the bot (last table), a one-hop internal swap costs 55,948 gas on the Huff pair and 68,773 on UniswapV2. The Solidity vault already saves 19,129 of that against the Huff pair (34.2%) and 31,954 against UniswapV2 (46.5%); the Huff port saves 2,968 more.
- **On top of that, the Huff port saves about 8% on `swapInternal`** against the via-IR build (10.5% to 11.3% when the pool was already updated in the same block), 1.5% to 6.8% on the other functions that write, and 1.8% to 12.5% on the views. On `withdraw` and five views (`isOperator`, `totalSupply`, `pools`, `oracles`, `MINIMUM_LIQUIDITY`) the default build is the cheaper Solidity one; against it (Δ from the default run) the port saves 659 gas (2.5%) on `withdraw` and 97 to 417 gas (3.3% to 7.7%) on those views.
- **The Huff runtime is larger** than both optimized Solidity builds: 12,872 bytes, against 11,741 (default) and 9,867 (via-IR).

| Function | Solidity (optimizer 1M) | Solidity (via-IR + 1M) | Huff | Δ vs via-IR | % |
|---|---:|---:|---:|---:|---:|
| `swapInternal`, 1 hop | 37,225 | 36,126 | 33,158 | 2,968 | 8.2% |
| `swapInternal`, 2 hops | 59,343 | 57,623 | 52,918 | 4,705 | 8.2% |
| `swapInternal`, 1 hop, B to A | 37,235 | 36,164 | 33,168 | 2,996 | 8.3% |
| `swapInternal`, 2 hops, C to A | 59,363 | 57,699 | 52,938 | 4,761 | 8.3% |
| `swapInternal`, 1 hop, same block (no TWAP write) | 26,872 | 25,746 | 23,050 | 2,696 | 10.5% |
| `swapInternal`, 2 hops, same block | 38,637 | 36,863 | 32,702 | 4,161 | 11.3% |
| `swapExactIn`, 1 hop | 61,936 | 60,342 | 57,561 | 2,781 | 4.6% |
| `swapExactIn`, 2 hops | 84,054 | 81,839 | 77,321 | 4,518 | 5.5% |
| `swapToInternal`, 1 hop | 51,485 | 49,816 | 47,284 | 2,532 | 5.1% |
| `swapToInternal`, 2 hops | 73,603 | 71,313 | 67,044 | 4,269 | 6.0% |
| `swapFromInternal`, 1 hop | 47,587 | 46,492 | 43,616 | 2,876 | 6.2% |
| `swapFromInternal`, 2 hops | 69,705 | 67,989 | 63,376 | 4,613 | 6.8% |
| `addLiquidity` | 78,244 | 76,581 | 73,894 | 2,687 | 3.5% |
| `addLiquidityInternal` | 49,407 | 48,699 | 45,828 | 2,871 | 5.9% |
| `removeLiquidity` | 69,092 | 68,135 | 66,170 | 1,965 | 2.9% |
| `removeLiquidityInternal` | 48,467 | 47,722 | 45,599 | 2,123 | 4.4% |
| `deposit` | 30,921 | 30,228 | 29,728 | 500 | 1.7% |
| `withdraw` | 26,851 | 26,774 | 25,997 | 777 | 2.9% |
| `transfer` | 16,740 | 16,390 | 15,711 | 679 | 4.1% |
| `transferFrom` (spends an allowance) | 24,719 | 24,713 | 23,102 | 1,611 | 6.5% |
| `approve` (new allowance) | 28,039 | 27,792 | 27,373 | 419 | 1.5% |
| `setOperator` (new operator) | 27,636 | 27,454 | 26,986 | 468 | 1.7% |
| Runtime bytecode (bytes) | 11,741 | 9,867 | 12,872 | -3,005 | -30.5% |

<details>
<summary>View functions</summary>

| Function | Solidity (optimizer 1M) | Solidity (via-IR + 1M) | Huff | Δ vs via-IR | % |
|---|---:|---:|---:|---:|---:|
| `balanceOf` | 5,247 | 5,059 | 4,969 | 90 | 1.8% |
| `allowance` | 5,440 | 5,422 | 4,996 | 426 | 7.9% |
| `isOperator` | 5,387 | 5,502 | 4,975 | 527 | 9.6% |
| `totalSupply` | 5,111 | 5,339 | 4,890 | 449 | 8.4% |
| `pools` | 5,237 | 5,336 | 4,932 | 404 | 7.6% |
| `oracles` | 7,239 | 7,378 | 7,008 | 370 | 5.0% |
| `poolId` | 3,190 | 3,047 | 2,869 | 178 | 5.8% |
| `supportsInterface` | 3,049 | 2,878 | 2,817 | 61 | 2.1% |
| `MINIMUM_LIQUIDITY` | 2,848 | 3,149 | 2,756 | 393 | 12.5% |

</details>

Against the pairs, through the bot's Solidity helpers (the `bot:` rows of the via-IR run, the same figures as the via-IR table of the vault section, so these include the bot's call overhead):

| Scenario | Huff pair | UniswapV2 | Vault (Solidity, via-IR) | Vault (Huff) | Huff vault vs Huff pair | Huff vault vs UniswapV2 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 hop, internal balances (`swapInternal`) | 55,948 | 68,773 | 36,819 | **33,851** | 22,097 (39.5%) | 34,922 (50.8%) |
| 2 hops, internal balances | 96,199 | 121,849 | 58,445 | **53,740** | 42,459 (44.1%) | 68,109 (55.9%) |
| 1 hop, pull and push (`swapExactIn`) | 55,948 | 68,773 | 61,091 | **58,310** | -2,362 (-4.2%) | 10,463 (15.2%) |
| 2 hops, pull and push | 96,199 | 121,849 | 82,717 | **78,199** | 18,000 (18.7%) | 43,650 (35.8%) |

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
  vault/           Experimental singleton vault: the Solidity reference and its Huff port
                   (vault/huff/), see "Vault (experimental)"
  Vault.huff       Huff vault entrypoint and dispatcher
test/
  LP.*.t.sol       Pair unit tests (mint, burn, swap, update, flash loans)
  LP.parity.t.sol  Behavior parity with UniswapV2Pair
  *.gas.t.sol      Gas measurements, including Comparison.gas.t.sol
  halmos/          Symbolic tests for formal verification
  invariant/       Stateful differential fuzzing against UniswapV2Pair
  Regressions.t.sol  One property test per fixed bug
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
