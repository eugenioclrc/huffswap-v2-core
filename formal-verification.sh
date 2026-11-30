#!/usr/bin/env bash
# Symbolic proofs with halmos (test/halmos/). Solver memory is capped at 3 GB per process.
#   check_*  must PASS
#   slow_*   nonlinear (swap K inequality), needs z3, about 4 minutes
#   cex_*    counterexamples found so far, FAIL until fixed. Reproduce with:
#            $HALMOS --contract PairHalmosTest --function '^cex_'
#   PairHalmosOldTest runs the same checks on the pre-review pair (b9c2d9b) to show the harness
#   catches its bugs; it is not part of this script.
set -euo pipefail
cd "$(dirname "$0")"

# halmos needs the AST; --force because a build cached by `forge test` has none
forge build --ast --force

HALMOS="halmos --storage-layout=generic --ffi --solver-max-memory 3000 --solver-threads 2 --solver-timeout-assertion 120s"
$HALMOS --match-contract '^(TokenHalmosTest|PairHalmosTest|FactoryHalmosTest|MathHalmosTest)$' --function '^check_'
$HALMOS --contract PairHalmosTest --function '^slow_' --solver z3
