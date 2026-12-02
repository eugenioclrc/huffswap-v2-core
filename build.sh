#!/usr/bin/env bash
# Regenerates every Huff file from its BALLS source, the pair bytecode (pair.bytecode)
# and the hex pasted in src/Factory.sol.
# BALLS only reruns for a .balls whose content, flags or BALLS version changed, or whose
# output was edited since the last run (stamps live in .build-cache/). FORCE=1 rebuilds all.
set -euo pipefail
cd "$(dirname "$0")"

BALLS_FLAGS="-d"
HNC="hnc -e cancun"
CACHE=.build-cache
BALLS_VERSION=$(balls --version)

sha() { shasum -a 256 | cut -d' ' -f1; }

# balls_cached <dir> <name>: <dir>/<name>.balls -> <dir>/<name>.huff
balls_cached() {
  local src="$1/$2.balls" out="$1/$2.huff" stamp key
  stamp="$CACHE/$src.sha256"
  key=$( { printf '%s\n%s\n' "$BALLS_VERSION" "$BALLS_FLAGS"; cat "$src"; } | sha)
  if [[ -z "${FORCE:-}" && -f "$out" && -f "$stamp" && "$(<"$stamp")" == "$key $(sha <"$out")" ]]; then
    return
  fi
  balls "$src" $BALLS_FLAGS --output-path "$out"
  mkdir -p "$(dirname "$stamp")"
  echo "$key $(sha <"$out")" >"$stamp"
}

# assemble <dir> <parts...>: <dir>/main.huff = template + parts, blank line between each
assemble() {
  local dir=$1 out="$1/main.huff"; shift
  cat "$dir/template.huff" >"$out"
  for part in "$@"; do printf '\n\n' >>"$out"; cat "$dir/$part.huff" >>"$out"; done
}

# subst <file> <NAME=replacement>...: BALLS placeholders [NAME] -> Huff builtins
subst() {
  local file=$1; shift
  for pair in "$@"; do
    NAME="${pair%%=*}" VALUE="${pair#*=}" perl -pi -e 's/\[\Q$ENV{NAME}\E\]/$ENV{VALUE}/g' "$file"
  done
}

TOKEN_EVENTS=(
  "_APPROVAL_EVENT_SIGNATURE=__EVENT_HASH(Approval)"
  "_TRANSFER_EVENT_SIGNATURE=__EVENT_HASH(Transfer)"
)
RECEIVER_HOOKS=(
  'SIG_onTransferReceived=__FUNC_SIG("onTransferReceived(address,address,uint256,bytes)")'
  'SIG_onApprovalReceived=__FUNC_SIG("onApprovalReceived(address,uint256,bytes)")'
)
PAIR_EVENTS=(
  "_SYNC_EVENT_SIGNATURE=__EVENT_HASH(Sync)"
  "_MINT_EVENT_SIGNATURE=__EVENT_HASH(Mint)"
  "_SWAP_EVENT_SIGNATURE=__EVENT_HASH(Swap)"
  "_BURN_EVENT_SIGNATURE=__EVENT_HASH(Burn)"
  'SIG_uniswapV2Call=__FUNC_SIG("uniswapV2Call(address,uint256,uint256,bytes)")'
)

# libraries + ERC165
for f in Hash SafeERC20 SafeMath; do balls_cached src/libraries "$f"; done
balls_cached src/ERC165 main

# ERC20
ERC20=(Metadata Approve-Allowance Transfers Mint-Burn)
for f in "${ERC20[@]}"; do balls_cached src/ERC20 "$f"; done
assemble src/ERC20 "${ERC20[@]}"
subst src/ERC20/main.huff "${TOKEN_EVENTS[@]}"
perl -pi -e 's/\/\/ balls-insert-(start|end)/ /g' src/ERC20/main.huff

# ERC1363
ERC1363=(TransferAndCall TransferFromAndCall TransferFromAndCallHook ApproveAndCall)
for f in "${ERC1363[@]}"; do balls_cached src/ERC1363 "$f"; done
assemble src/ERC1363 "${ERC1363[@]}"
subst src/ERC1363/main.huff "${TOKEN_EVENTS[@]}" "${RECEIVER_HOOKS[@]}"

# pair
SWAP=(GetReserves Update Mint Burn Skim Sync Swap Utils)
for f in "${SWAP[@]}"; do balls_cached src/SWAP "$f"; done
assemble src/SWAP "${SWAP[@]}"
subst src/SWAP/main.huff "${TOKEN_EVENTS[@]}" "${PAIR_EVENTS[@]}" "${RECEIVER_HOOKS[@]}"

# sanity: the mocks must still compile
for m in TokenMock PayableToken LPTokenMint LPTokenUpdate; do $HNC -b "src/mocks/$m.huff" >/dev/null; done

# the pair dispatcher is a jumptable over a perfect hash of the selectors (see src/LPToken.huff):
# fail if a function collides or has no entry, instead of leaving it unreachable
seen=" "
while read -r sig; do
  [[ $sig == swap\(* || $sig == parameters\(* ]] && continue # swap is checked before the table; parameters is the factory's
  sel=$(cast sig "$sig")
  bucket=$(( ((sel * 215) >> 17) & 63 ))
  if [[ $seen == *" $bucket "* ]]; then echo "dispatcher: $sig collides in bucket $bucket, pick a new hash in src/LPToken.huff" >&2; exit 1; fi
  if ! grep -q "$sel sub not_found jumpi" src/LPToken.huff; then echo "dispatcher: $sig ($sel) has no jumptable entry in src/LPToken.huff" >&2; exit 1; fi
  seen+="$bucket "
done < <(sed -n 's/^#define function \([^ ]*\) .*/\1/p' src/LPToken.huff)

# vault: Huff port of src/vault/*.sol (the reference)
VAULT=(Slots Ledger Liquidity Swap Views)
for f in "${VAULT[@]}"; do balls_cached src/vault/huff "$f"; done
assemble src/vault/huff "${VAULT[@]}"
$HNC -b src/Vault.huff >/dev/null

# the vault dispatcher: swapInternal is checked before the table, the rest hash to ((sig * 3571) >> 29) & 31
seen=" "
while read -r sig; do
  [[ $sig == swapInternal\(* ]] && continue
  sel=$(cast sig "$sig")
  bucket=$(( ((sel * 3571) >> 29) & 31 ))
  if [[ $seen == *" $bucket "* ]]; then echo "vault dispatcher: $sig collides in bucket $bucket, pick a new hash in src/Vault.huff" >&2; exit 1; fi
  if ! grep -q "$sel sub callvalue or not_found jumpi" src/Vault.huff; then echo "vault dispatcher: $sig ($sel) has no jumptable entry in src/Vault.huff" >&2; exit 1; fi
  seen+="$bucket "
done < <(sed -n 's/^#define function \([^ ]*\) .*/\1/p' src/Vault.huff)

# pair bytecode -> pair.bytecode and Factory.sol
PAIR=$($HNC -b src/LPToken.huff)
printf 'hex"\n%s"\n' "$PAIR" >pair.bytecode
PAIR="$PAIR" perl -0pi -e 's/hex"[0-9a-f]{200,}"/hex"$ENV{PAIR}"/' src/Factory.sol
echo "pair: $(( ${#PAIR} / 2 )) bytes"
