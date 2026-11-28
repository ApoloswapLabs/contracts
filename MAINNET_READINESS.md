# Mainnet readiness

**Blocked: waiting for audit.** Scope: [`audit/AUDIT_SCOPE_11_05_26.md`](audit/AUDIT_SCOPE_11_05_26.md), frozen at
`c9372ff9577ba3950fa321090a7bfb559fc964a4`. If `src/` or `script/` changes before the audit starts, re-freeze in a new dated scope.

## Confirm before broadcast

Fixed at deployment, with no setter:

- **Minimum order:** `DEPLOY_MIN_ORDER_USD`, default 0

| | Unichain (130) | Base (8453) |
|---|---|---|
| Owner | `0xb1F0982E02f9F71E60512fd47471d76610CcB556` | `0x33ce69DA05c3ad30A3b525625F950fAda8673205` |
| USDC | `0x078D782b760474a361dDA0AF3839290b0EF57AD6` | `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913` |
| PoolManager | `0x1F98400000000000000000000000000000000004` | `0x498581fF718922c3f8e6A244956aF099B2652b2b` |
| MEV tax gas | 20,000,000 | 20,000,000 |
| Script | `script/deploy-unichain.sh` | `script/deploy-base.sh` |

MEV tax gas is set per chain in `script/config/chains.json`.

## After the audit

- [ ] Fix or acknowledge every finding, with a regression test for each fix.
- [ ] Recheck contract sizes; AsyncMatching has 351 bytes and ApoloSwap has 417 bytes left under the 24,576-byte limit.
- [ ] Stress test at 100 transactions per block.
  Local one-sided block packing passed in interface PR #175. Additional
  [matching, liquidity, withdrawals and sustained-read tests](benchmarks/stress/README.md)
  pass locally; these stateful tests do not close the broader block-packing gate.
  The [bounded public-testnet ingestion/read soak](benchmarks/soak/README.md)
  passed: 98 transactions, 96 reconciled lifecycle events and 10,016 successful
  reads over 10 minutes 26 seconds. This does not establish multi-hour resilience
  or crossing-heavy block capacity. The [crossing-capacity matrix](benchmarks/crossing/README.md)
  is now measured: all 1,000 transactions and 5,200 pairs settled correctly,
  but no workload fit 100 crossing transactions into a 30-million-gas block.
  The observed first blocks held 44–51 single-fill transactions or 10–12
  eight-fill transactions. This capacity target remains unmet at that budget.
- [ ] Rehearse the deployment on a Unichain and a Base fork, then pin and verify the bytecode.
- [ ] Deploy `TokenClaims` and `NativeClaims` with the core contracts.
- [ ] Ship claim redemption in the indexer and frontend.

`script/check-mainnet-readiness.sh` exits non-zero until all of this is done.

The outer tick bitmap changes the order-book storage layout. Deploy a new hook with linked
`TickBitmap` and `EligiblePrice` libraries; do not reinterpret an existing radix book as bitmap state.
See [optimization validation](benchmarks/orderbook/README.md) for measurements and compiler settings.

Fee top-ups add the linked `PriorityFeeUpdates` library and a maker-authorized Router endpoint.
Both are included in the refreshed scope. Deploy a new hook and Router after audit clearance. See [fee top-ups](docs/priority-fee-top-ups.md).
