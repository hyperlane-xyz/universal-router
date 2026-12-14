# HyperSwap destination command

**Draft for architectural review. Unaudited.** This is the existing UniversalRouter extended from V8 at 03744c8. The fork tests use the same router artifact on Ethereum and Base. The last constructor parameter is zero on Ethereum and the address of a read-only policy on Base. There is no new staging subclass, proxy upgrade or production address allocation. The default CreateX script on this branch uses a test entropy value and disables the new command. On a fork, deploy the policy with the predicted destination router address before deploying that router.

## What the application commits

1. The Ethereum router processes bridge command 0x12, ICA command 0x13 and the existing CCR dust sweep 0x04. The bridge and ICA use the same derived destination account. The chain-specific CCR target is the tenth bridge word. A positive eleventh word pins the expected principal for equal-decimal, one-to-one transfers. A higher or lower computed principal reverts at source. Existing nine-word and ten-word callers retain their encodings.
2. The ordinary ICA commitment covers two calls in order. The ICA approves precisely the credit to the **Base router**, then calls its two-argument execute with one command byte 0x14 and one input. The router accepts no ETH or command flags here. Using a separate deadline on destination execute could strand an expired order before its refund path.
3. The command input is the canonical ABI encoding of the following tuple and bytes. The bytes include the provider selector and signature. The profile hash commits to chain, policy, validator, target, selector, token pair, route and gas budget. No caller supplies a separate payer, spender, arbitrary target or fallback recipient.

~~~solidity
abi.encode(
    ExactInputOrder(profile, amount, minimum, recipient, deadline),
    providerCalldata
)
~~~

[Dispatcher](contracts/base/Dispatcher.sol) uses the locker's address for funding. [BridgeRouter](contracts/modules/bridge/BridgeRouter.sol) enforces the source principal. [The interfaces](contracts/interfaces/IAggregatorPolicy.sol) define the exact tuple order and widths.

## Who enforces what

| Component | Responsibility |
| --- | --- |
| [AggregatorPolicy](contracts/aggregators/AggregatorPolicy.sol) | Constructor-only profiles. The configured router alone can resolve funding terms. Public preview performs a read-only validator call and returns the higher of provider and user floors. |
| [SwapsXyzValidator](contracts/aggregators/SwapsXyzValidator.sol) | Checks the live UTB, fee manager, executor, registered swapper, amount, chain, expiry, zero fees, output-token transfer and refund fields. Both refunds and provider payout must name the router. Checks the UniSwapper V3 path or a registered AnySwapper entry point. |
| [AggregatorSwap](contracts/aggregators/AggregatorSwap.sol) | Pulls the input from the caller, measures its balance delta, grants one exact allowance, invokes the venue, clears approval, verifies the spend and transfers all new output. Checks the recipient delta and both final router balances. |
| UTB and downstream venue | UTB authenticates the provider signature during execution. The engine separately checks it before issuing a quote. Provider internals and liquidity decisions remain external dependencies. |

The 0x validator checks the AllowanceHolder operator and target, the active or previous registered Settler, method, receiver and output floor. The Bitget validator checks the profiled target and method plus the swap header. Nested provider instructions and individual pools remain opaque. A compatible-looking target alone has no profile. An extra test venue with a different ABI demonstrates a second validator without a new command.

The router runs the swap inside a bounded, self-only call while the normal router lock is held. A failed preview, expiry, downstream revert, exhausted attempt budget, partial spend, insufficient output or failed output transfer rolls back that call and the allowance. The outer call returns the whole input to the committed recipient. Missing funds, insufficient outer gas, an invalid envelope, an unknown profile or a failed refund revert the reveal. A relayer can retry a transient failure. An invalid committed order may require intervention. Events identify the profile, payer, recipient, input and final fill or refund.

## Boundaries to review

- Only standard ERC-20 pairs with known transfer semantics are in scope. No native payout, arbitrary post-swap calls, external approval target, asynchronous payout or independent escrow.
- The contract can measure a balance delta. It cannot prove which bridge message originally funded a shared ICA. Dedicated wallets and the engine's single-operator journal are operational controls.
- The policy has no owner, scheduler or mutation method. A new profile needs a replacement policy and a router pointing at it. A different provider ABI also needs validator logic. A mutable registry would change the trust model for outstanding orders.
- This branch uses Solidity 0.8.29, via IR, Cancun and 200 optimizer runs. The router runtime is 24,390 bytes with 186 bytes left. At 4,000 runs it is 28,005 bytes and cannot be deployed under EIP-170. Review the optimizer change across the existing commands and obtain an audit before production.

## Verification

Build with the normal repo dependencies and recursive submodules. For the optional archive replay, supply Base UTB transaction hashes as environment variables. The four fixtures must be direct, signed USDT to USDC swaps for the indicated venues, with the signer as the payout address.

~~~sh
forge build contracts/UniversalRouter.sol contracts/aggregators/*.sol --sizes
forge test --match-contract 'AggregatorSwapTest|CrossCollateralTest'
# Optional. Set UTB_UNI_HASH, UTB_BITGET_HASH, UTB_ZEROEX_HASH and UTB_ZEROEX_LARGE_HASH.
bash script/replay-aggregators.sh
~~~

The last command queries public Base transaction data and runs fork tests. Those historical stablecoin actions pay their original signer. The test installs router runtime at that address on the fork and uses an isolated OwnableMulticall. The paired WETH test deploys the router at its real predicted address and uses an actual ICA. See [unit tests](test/aggregators/AggregatorSwap.t.sol), [CCR tests](test/foundry-tests/bridge/CrossCollateral.t.sol) and [historical tests](test/aggregators/BaseReplay.t.sol).
