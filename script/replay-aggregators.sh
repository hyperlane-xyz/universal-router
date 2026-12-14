#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export HYPERSWAP_BASE_ARCHIVE="${HYPERSWAP_BASE_ARCHIVE:-https://mainnet.base.org}"
UTB_UNI=$(cast tx --rpc-url "$HYPERSWAP_BASE_ARCHIVE" --json "${UTB_UNI_HASH:?Supply a Base transaction hash for UTB_UNI}")
export UTB_UNI
UTB_BITGET=$(cast tx --rpc-url "$HYPERSWAP_BASE_ARCHIVE" --json "${UTB_BITGET_HASH:?Supply a Base transaction hash for UTB_BITGET}")
export UTB_BITGET
UTB_ZEROEX_LARGE=$(cast tx --rpc-url "$HYPERSWAP_BASE_ARCHIVE" --json "${UTB_ZEROEX_LARGE_HASH:?Supply a Base transaction hash for UTB_ZEROEX_LARGE}")
export UTB_ZEROEX_LARGE
UTB_ZEROEX=$(cast tx --rpc-url "$HYPERSWAP_BASE_ARCHIVE" --json "${UTB_ZEROEX_HASH:?Supply a Base transaction hash for UTB_ZEROEX}")
export UTB_ZEROEX
forge test --match-contract BaseReplayTest -vv "$@"
