# test/formal/: Formal Mind's Lean theorems, checked on the bytecode

The Lean proofs these tests mirror are no longer in this repository: `formal/` is kept locally and ignored by git.
The last tracked copy is at `5901aca`; the links below point there. Those proofs
were about the model formal-ast generated from solc's AST, not the compiled contracts, and that model stopped tracking
the code after it was generated (Oct 28): it predates open pool creation and the rule that the trusted Router can't be
revoked, among others.

Each test here takes one theorem whose statement is about a single call's outcome, and states the same property on
the real compiled contracts: the call reverts with the named error, returns the given value, or writes only the storage
the theorem names. The tests run against the current code, so they stand on their own: when the code changes on
purpose, update the test to the new behavior and say so here. Otherwise a failing test is a counterexample. Don't
weaken a test to make it pass.

```sh
forge test --match-path 'test/formal/*'   # every test except the findings
FOUNDRY_PROFILE=findings forge test       # only the findings: these fail
```

**Status:** see the [map](#theorem--test-map), generated from a local `formal/Proofs/` and the tests by
`python3 script/formal-index.py` (it needs the local Lean corpus). The functions formal-ast leaves opaque each have a named spec that is checked on the
bytecode (see [Named specs](#named-specs-for-the-opaque-functions)).
- 600 tests in `test/formal/` pass on Forge 1.8.6 (`forge test --match-path 'test/formal/*'`, 90 suites).
- 1 test is a **finding**: it fails on the bytecode by design (see [Findings](#findings)). Its name
  contains `_finding_`, and `foundry.toml` leaves it out of a plain `forge test` (`no_match_test`), so
  CI stays green while it's kept.

## How a theorem becomes a test

- `.error ⟨"E"⟩` means `vm.expectRevert(E.selector)`. The model's `"abi.decode"` error and the
  library errors it writes as `""` are checked against the bytecode's real revert data: empty data,
  `AsyncFiller.NotAuthorizedExecutor()` and `AsyncFiller.OrderNotFound()`.
- `.ok (v, w')` means a return-value check plus the state after the call (getters, `vm.load`).
- `ext.get w' = ext.get w` and `_frame` / `_readOnly` mean that `vm.record()` / `vm.accesses` shows no
  SSTORE to the contract, or only the slots the theorem names. Those slots are also compared with
  `vm.load`.
- `_iff` theorems are tested in both directions with fuzzed inputs. `never_reverts` / `never_ok` are
  tested by fuzzing and asserting success or a revert.
- Theorems over an arbitrary state `w` are fuzzed over the inputs and run on several states: the
  fixture, real order books built through the Router (FIFO and PriorityFee modes, both sides), and
  storage written with `vm.store`.
- Calls to other contracts that the model leaves opaque (`ext.call_*`):
  - When the theorem is conditional on what such a call does, it is tested against the real contract
    where that contract meets the condition.
  - Otherwise the call is mocked with fuzzed results (`vm.mockCall` / `vm.mockCallRevert`), and
    `vm.expectCall` checks the exact calldata that is handed on.
- Transient state:
  - Hook functions that only run inside `PoolManager.unlock` are driven from a real unlock
    ([`HookUnlockBase.sol`](HookUnlockBase.sol)).
  - The pending-match hand-off and the native-deposit ledger come from real `_beforeSwap` / `receive`
    calls in the same transaction.
  - The Router's transient slots are read back through `unlockCallback`
    ([`FormalProbesA.sol`](FormalProbesA.sol)).
  - Reading or writing the hook's transient storage directly swaps in a small `tload`/`tstore` probe
    with `vm.etch` and puts the original code back afterwards ([`FormalSlotsB.sol`](FormalSlotsB.sol)).
  - A test whose steps share transient state carries `oneTx`, which runs its body as one nested call.
    With `isolate` (Foundry's default since 1.8), each top-level call a test makes is its own
    transaction and transient storage is cleared between them; on chain those steps happen inside
    one transaction.

The outer price index now uses a bounded tick bitmap. Representation-specific checks use its
three-word path and updated Book offsets; priority trees remain radix trees. The old outer
cyclic-pointer case is replaced by bounded lookup and missing-child rejection. Fee/sequence fuzzing
still spans uint64, while synthetic outer keys stay in 1..1,774,545. These test ports do not update or
re-prove the historical Lean model. See [the validation report](../../benchmarks/orderbook/README.md).

Shared fixtures:
- [`FormalBase.sol`](FormalBase.sol): `SetupHook` plus two funded makers, `_placeOrder`, and ApoloSwap's
  storage slots.
- [`FormalProbesA.sol`](FormalProbesA.sol): Router mocks and probes for its transient slots.
- [`FormalSlotsB.sol`](FormalSlotsB.sol): order-book slot math, write-set checks and book builders.
- [`HookUnlockBase.sol`](HookUnlockBase.sol): the unlock driver.

- Internal and private functions:
  - **Internal** library functions (`AsyncFiller`, `RadixPriceTree`, OpenZeppelin `Math` / `Address` /
    `SafeERC20`, v4-core `CustomRevert`) are called through a harness contract that runs the real
    library code: `AsyncFillerBookHarness.sol`, `FormalHarnessesA.sol`, `LibHelpersB.sol`,
    `FormalOzE.sol`, `FormalMatchD.sol`.
  - **Private** functions are reached through the entry point that calls them, with inputs chosen
    so their effect shows. For example, `_matchAmounts` and `_matchPair` are checked through one
    `matchBook(key, 1)`, and `_priorityKey` through the stored price key.
  - No test copies a function's source.

## Named specs for the opaque functions

The Lean specs these rows name were retired with the earlier proofs (f243b0b); their links go to them as they were at
e04668e. The tests still check each spec on the bytecode.

formal-ast can't translate some functions (assembly, strings and bytes, hex literals), so the model
leaves them as opaque `ext.fn_*` fields. Each one now has a single named spec, a Lean `structure` whose
fields state its reverts, its result, and what it writes:

| Spec | Module | Functions |
|---|---|---|
| `RemoveSpec`, `AppendSpec`, `BestAtPriceSpec`, `LevelSpec` | `SpecBook.lean` | `AsyncFiller._remove`, `_append`, `bestAtPrice`, `level` |
| `CreateOrderSpec`, `TransferSpec`, `PoolStateSlotSpec` | `SpecCoreApoloSwap.lean`, `SpecCoreRouter.lean` | `_createOrder`, `CurrencyLibrary.transfer`, `StateLibrary._getPoolStateSlot` |
| `CtorSpec`, `ShortStringsSpec`, `Eip712DomainSpec` | `ApoloSwapConstructor.lean`, `RouterConstructor.lean`, `SpecEip712*.lean`, `Assumptions.lean` | both constructors, `ShortStrings.toString` / `toStringWithFallback`, `EIP712.eip712Domain` |
| `ERC1271Spec`, `TypedDataHashSpec`, `HashSetExecutorSpec`, `HashPoolKeySpec` | `SpecSigApoloSwap.lean`, `SpecSigRouter.lean` | `SignatureChecker.isValidERC1271SignatureNow`, `MessageHashUtils.toTypedDataHash`, `OrderSignatures.hashSetExecutor` / `hashPoolKey` |

For each spec:
- **Callers:** every theorem that used to take a one-off hypothesis about the function has a `_of_spec`
  version that takes the spec instead (in `SpecBookCallers.lean` and the `Spec*` modules). The original
  theorems are unchanged.
- **Bytecode:** every field of every spec is checked by a Foundry test. Internal functions run on the
  real library code through a harness, and private ones through the entry point that reaches them. If
  a spec field fails on the bytecode, that's a finding.

<details><summary>Spec field → test</summary>

| Spec | Lean | Test |
|---|---|---|
| RemoveSpec.reverts (field) | SpecBook.lean:344 | SpecBook.t.sol: testFuzz_RemoveSpec_reverts |
| RemoveSpec.progress (field) | SpecBook.lean:350 | SpecBook.t.sol: testFuzz_RemoveSpec_progress |
| RemoveSpec.post (field) | SpecBook.lean:356 | SpecBook.t.sol: testFuzz_RemoveSpec_post |
| AppendSpec.post (field) | SpecBook.lean:417 | SpecBook.t.sol: testFuzz_AppendSpec_post, testFuzz_AppendSpec_post_guards |
| AppendSpec.progress (field) | SpecBook.lean:435 | SpecBook.t.sol: testFuzz_AppendSpec_progress |
| BestAtPriceSpec.fifo (field) | SpecBook.lean:208 | SpecBook.t.sol: testFuzz_BestAtPriceSpec_fifo |
| BestAtPriceSpec.priority (field) | SpecBook.lean:213 | SpecBook.t.sol: testFuzz_BestAtPriceSpec_priority |
| BestAtPriceSpec.badMode (field) | SpecBook.lean:220 | SpecBook.t.sol: testFuzz_BestAtPriceSpec_badMode |
| LevelSpec.fifo (field) | SpecBook.lean:227 | SpecBook.t.sol: testFuzz_LevelSpec_fifo |
| LevelSpec.priority (field) | SpecBook.lean:233 | SpecBook.t.sol: testFuzz_LevelSpec_priority |
| LevelSpec.badMode (field) | SpecBook.lean:238 | SpecBook.t.sol: testFuzz_LevelSpec_badMode |
| CreateOrderSpec.notAuthorised (spec field) | SpecCoreApoloSwap.lean:111 | SpecCore.t.sol: testFuzz_CreateOrderSpec_notAuthorised |
| CreateOrderSpec.zeroAmount (spec field) | SpecCoreApoloSwap.lean:115 | SpecCore.t.sol: testFuzz_CreateOrderSpec_zeroAmount |
| CreateOrderSpec.run (spec field) | SpecCoreApoloSwap.lean:119 | SpecCore.t.sol: testFuzz_CreateOrderSpec_run, testFuzz_CreateOrderSpec_run_repeat, testFuzz_CreateOrderSpec_run_addOrderGuards |
| TransferSpec.native (spec field) | SpecCoreApoloSwap.lean:331 | SpecCore.t.sol: testFuzz_TransferSpec_native, testFuzz_TransferSpec_viaSweep |
| TransferSpec.erc20 (spec field) | SpecCoreApoloSwap.lean:342 | SpecCore.t.sol: testFuzz_TransferSpec_erc20, testFuzz_TransferSpec_erc20_noCode, testFuzz_TransferSpec_viaSweep |
| PoolStateSlotSpec.pure_ok (spec field) | SpecCoreApoloSwap.lean:402 | SpecCore.t.sol: testFuzz_PoolStateSlotSpec_pure_ok |
| PoolStateSlotSpec.value (spec field) | SpecCoreApoloSwap.lean:404 | SpecCore.t.sol: testFuzz_PoolStateSlotSpec_value |
| TransferSpec.native, Router (spec field) | SpecCoreRouter.lean:52 | SpecCore.t.sol: testFuzz_Router_TransferSpec_native |
| TransferSpec.erc20, Router (spec field) | SpecCoreRouter.lean:62 | SpecCore.t.sol: testFuzz_Router_TransferSpec_erc20 |
| CtorSpec (ApoloSwap; all fields) | SpecEip712ApoloSwap.lean:50 | SpecEip712.t.sol: testFuzz_CtorSpec (ApoloSwapCtorSpecFormalTest); guards also ApoloSwapConstructor.t.sol |
| ShortStringsSpec (ApoloSwap; toString_reverts) | SpecEip712ApoloSwap.lean:138 | SpecEip712.t.sol: testFuzz_ShortStringsSpec_toString_reverts |
| ShortStringsSpec (ApoloSwap; toString_ok) | SpecEip712ApoloSwap.lean:138 | SpecEip712.t.sol: testFuzz_ShortStringsSpec_toString_ok |
| ShortStringsSpec (ApoloSwap; withFallback) | SpecEip712ApoloSwap.lean:138 | SpecEip712.t.sol: testFuzz_ShortStringsSpec_withFallback |
| Eip712DomainSpec (ApoloSwap; body) | SpecEip712ApoloSwap.lean:155 | SpecEip712.t.sol: testFuzz_Eip712DomainSpec_body (ApoloSwapSpecEip712FormalTest) |
| CtorSpec (Router; all fields) | RouterConstructor.lean:51 | RouterConstructor.t.sol: testFuzz_CtorSpec |
| ShortStringsSpec (Router; 3 fields) | SpecEip712Router.lean:36 | SpecEip712.t.sol: testFuzz_ShortStringsSpec_toString_reverts / _toString_ok / _withFallback (same library code) |
| Eip712DomainSpec (Router; body) | SpecEip712Router.lean:53 | SpecEip712.t.sol: testFuzz_Eip712DomainSpec_body (RouterSpecEip712FormalTest) |
| `ERC1271Spec.total` (ApoloSwap `_2280`) | SpecSigApoloSwap.lean:101 | SpecSig.t.sol: testFuzz_ERC1271Spec_total, testFuzz_ERC1271Spec_onHook |
| `ERC1271Spec.readOnly` (ApoloSwap) | SpecSigApoloSwap.lean:104 | SpecSig.t.sol: testFuzz_ERC1271Spec_readOnly, testFuzz_ERC1271Spec_onHook |
| `ERC1271Spec.result` (ApoloSwap) | SpecSigApoloSwap.lean:106 | SpecSig.t.sol: testFuzz_ERC1271Spec_result, testFuzz_ERC1271Spec_result_calldata, testFuzz_ERC1271Spec_result_noCode_precompile, testFuzz_ERC1271Spec_onHook |
| `ERC1271Spec.total` / `.readOnly` / `.result` (Router `_1883`) | SpecSigRouter.lean:80 | SpecSig.t.sol: testFuzz_ERC1271Spec_onRouter (plus the library tests above) |
| `TypedDataHashSpec.total` (ApoloSwap `_9732`) | SpecSigApoloSwap.lean:114 | SpecSig.t.sol: testFuzz_TypedDataHashSpec_total |
| `TypedDataHashSpec.readOnly` (ApoloSwap) | SpecSigApoloSwap.lean:116 | SpecSig.t.sol: testFuzz_TypedDataHashSpec_readOnly |
| `TypedDataHashSpec.result` (ApoloSwap) | SpecSigApoloSwap.lean:119 | SpecSig.t.sol: testFuzz_TypedDataHashSpec_result, testFuzz_HashSetExecutorSpec_onHook, testFuzz_hashTypedDataV4_run |
| `TypedDataHashSpec.total` / `.readOnly` / `.result` (Router `_5799`) | SpecSigRouter.lean:93 | SpecSig.t.sol: testFuzz_hashTypedDataV4_run_router (plus the library tests above) |
| `HashSetExecutorSpec.total` / `.readOnly` | SpecSigApoloSwap.lean:125 | SpecSig.t.sol: testFuzz_HashSetExecutorSpec_total_readOnly |
| `HashSetExecutorSpec.result` | SpecSigApoloSwap.lean:129 | SpecSig.t.sol: testFuzz_HashSetExecutorSpec_result, testFuzz_HashSetExecutorSpec_onHook |
| `HashPoolKeySpec.total` / `.readOnly` (ApoloSwap `_9171`, Router `_4949`) | SpecSigApoloSwap.lean:135, SpecSigRouter.lean:104 | SpecSig.t.sol: testFuzz_HashPoolKeySpec_total_readOnly |
| `HashPoolKeySpec.result` (both) | SpecSigApoloSwap.lean:139, SpecSigRouter.lean:108 | SpecSig.t.sol: testFuzz_HashPoolKeySpec_result, testFuzz_HashSetExecutorSpec_onHook (inlined in the hook) |
| The Lean words `POOL_KEY_TYPEHASH`, `SET_EXECUTOR_TYPEHASH`, `ERC1271_SELECTOR`, `ERC1271_MAGIC` | SpecSigApoloSwap.lean:52, SpecSigRouter.lean:39 | SpecSig.t.sol: test_SpecSig_typehash_words |

</details>

## Findings

### `ShortStringSpec.toString` is false

`ApoloSwapEip712Domain.lean` and `RouterEip712Domain.lean` assume `ShortStringSpec`, which says
`ShortStrings.toString` succeeds on every word. OpenZeppelin's `toString` reverts with
`InvalidShortString()` when the length byte is over 31. `test_finding_ShortStringSpec_toString_every_word`
(`SpecEip712.t.sol`) fails on `toString(0x20)`.
- **Contracts:** unaffected, because the deployed names ("ApoloSwap", "1", "ApoloSwap Router") are short.
- **The theorems built on it:** they rest on a hypothesis the real code doesn't satisfy.
- **The fix:** `ShortStringsSpec` (`SpecEip712*.lean`) states the behaviour correctly, and the
  `eip712Domain_*_of_spec` theorems recover the old results from it.

### Resolved: `mulDiv` with a zero denominator

The bytecode disproved 8 theorems, and a ninth was found while fixing them. All followed from one
translation error: formal-ast's prelude modelled OpenZeppelin's `Math.mulDiv` with a `mulDivFloor` that
panicked with `0x12` whenever the denominator was 0.
- **What OpenZeppelin 5.0 actually does:** it only divides when the 512-bit product fits in one word
  (`prod1 == 0`). Otherwise it checks `denominator <= prod1` first and reverts with
  `MathOverflowedMulDiv()`.
- **The counterexample:** for `d = 0` and `x·y ≥ 2^256` (for example x = y = 2^128, d = 0), the model
  predicted `Panic(0x12)` and the bytecode reverted with `MathOverflowedMulDiv()`.
- **Reachability:** none through the contracts. The hook rejects a zero `amountOutMin`, and escrowed
  amounts stay below 2^127.

**Fixed in formal-ast** ([formalmind/formalmind#12](https://github.com/formalmind/formalmind/pull/12),
CLI 0.1.1): `mulDivFloor` now panics `0x12` only when `x·y < 2^256`, and reverts `MathOverflowedMulDiv`
otherwise. For `d > 0` this is the same as before. `formal/Generated` was regenerated with it.
- **Restated to the corrected behaviour:** `floor_run`, `ceil_run`, `crosses_run`,
  `crosses_reverts_div0`, `matchAmounts_reverts_restingBuy` / `restingSell`,
  `matchPair_reverts_restingZero` and `settleMatchedPriorityFee_run`.
- **New:** `mulDiv_eq_mulDivFloor_any` drops the old `d ≠ 0` hypothesis.
- **Tests:** they're back to their normal names, and they now pass on the bytecode.

## Where the model and the bytecode differ

- **Hypotheses no real callee can meet.** These theorems still hold, but nothing on chain satisfies
  their assumptions, so they say nothing about the deployed contract. Each has an `_of_spec`
  replacement that is checked on the bytecode:
  - `beforeSwap_frame` assumes `_createOrder` leaves the hook's storage unchanged, but the real
    function stores the order (`test_note_beforeSwap_frame_hcreate_false`).
  - `orderBookLevel_view` and `orderBookLevel_congr` assume `level` never reverts, but it can: with a
    bad mode byte, or on an unbounded tree walk.

No theorem fails on the bytecode. A few statements are looser than the EVM, though none of these
differences is reachable through a well-formed call:

- **Library errors lose their names.** In the TryFill, MatchNewOrder, RecordPriorityFee,
  FillOrderFromPoolLiquidity and BeforeSwap models, `AsyncFiller.NotAuthorizedExecutor` /
  `OrderNotFound` become `.error ⟨""⟩`. The CancelOrder and ExecuteOrder models do name them, so the
  translation is inconsistent.
  - One consequence: `tryFillOrderFromPoolLiquidity_notFound` holds in the model for any caller. On
    the bytecode, a non-executor gets `NotAuthorizedExecutor` first.
- **`abi.decode` failures** are `.error ⟨"abi.decode"⟩` in the model. On the bytecode they revert
  with empty data.
- **Enums are unbounded `Nat`s.** This also covers `addOrder`: a stored mode byte ≥ 2 panics with
  `0x21` on the bytecode, where the model predicts `PriorityFeeTooLarge`, an overflow, or success
  (`testFuzz_note_addOrder_modeOutOfRange`).
  - For `mode ≥ 2`, `setOrderingMode` reverts during ABI decoding before `onlyOwner` runs, while the
    model predicts `NotOwner` or a write.
  - A stored mode byte ≥ 2 makes `orderingMode()` panic with `0x21`, while the model says it never
    reverts. That state can't be reached.
  - The `testFuzz_note_*` / `test_note_*` tests record both behaviours.
- **Loop bound vs gas.** `bestOrder_loopBound` reverts with `"loop bound"` after 2^64 steps in the
  model. The EVM runs out of gas instead, so the test checks only that the call reverts.
- **Router `unlock` return data.** The Router discards `unlock`'s result, but solc still decodes the
  returned `bytes`. Malformed return data (only possible with a mock) makes `matchBook` /
  `fillFromPoolLiquidity` revert where the model succeeds.
  - The model reads `unlockCallback`'s action as word 0 of `data`. The bytecode reads
    `calldataload(0x44)`. The two agree for the standard encoding the PoolManager uses.
- **Direct library call.** Calling `AsyncMatching.setOrderingMode` directly hits solc's guard against
  direct library calls, so `asyncMatching_setOrderingMode_direct_noPoolChange` holds only because
  every such call reverts. The test checks what can be observed: the hook's storage is unchanged.

## Halmos

`FormalBase` deploys the hook from `type(ApoloSwap).creationCode`, not `vm.getCode`, so Halmos links
the `AsyncMatching` library itself, and the same fixture runs under both Forge and Halmos:

```sh
FOUNDRY_OUT=out-halmos FOUNDRY_CACHE_PATH=cache-halmos \
  halmos --forge-build-out out-halmos --match-contract 'FormalTest$' --function test
```

A partial run with Halmos 0.3.3 (15 of the 50 suites) found no counterexamples. 40 tests passed
symbolically. The other 29 stopped on cheatcodes Halmos doesn't support (`vm.expectRevert(bytes4)`,
`vm.record` / `vm.accesses`).

The `Halmos` column predicts which tests would run as they are:
- **yes (163 theorems):** plain inputs, no setup Halmos can't handle.
- **with edits (85 theorems):** the `vm.record` / `vm.accesses` write-set check needs to become
  before/after `vm.load` comparisons, and `vm.expectRevert` needs to become a low-level call that
  checks the revert data.
- **no:** mocks, signatures, real order books, unlock flows or gas exhaustion.

## Theorem → test map

426 theorems and lemmas in `formal/Proofs/`: 18 have a test here, 33 are left out for the reason given, and 375 aren't tested yet. 571 tests are named after theorems that were retired (listed at the end). Generated by `python3 script/formal-index.py`; run it after the proofs or the tests change.

### `Proofs/Cancellation.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `expired_cancel` | Cancellation.lean:6 | not tested yet |

### `Proofs/ClaimBatch.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `capacity` | ClaimBatch.lean:4 | not tested yet |
| `combined_credit_conserves` | ClaimBatch.lean:9 | not tested yet |
| `self_credit` | ClaimBatch.lean:14 | not tested yet |

### `Proofs/Claims.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `callback_authorized` | Claims.lean:6 | not tested yet |

### `Proofs/Fees.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `route` | Fees.lean:8 | not tested yet |

### `Proofs/FillCap.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `fill_cap` | FillCap.lean:3 | not tested yet |

### `Proofs/Functions/ApoloSwapAddOrder.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `ite_bind'` | ApoloSwapAddOrder.lean:48 | not tested yet |
| `throw_bind'` | ApoloSwapAddOrder.lean:52 | not tested yet |
| `addOrder_split` | ApoloSwapAddOrder.lean:91 | not tested yet |
| `addOrder_fee_error` | ApoloSwapAddOrder.lean:99 | not tested yet |
| `addOrder_key_ok` | ApoloSwapAddOrder.lean:107 | not tested yet |
| `addOrder_key_zero` | ApoloSwapAddOrder.lean:122 | not tested yet |
| `addOrder_key_reverts_iff` | ApoloSwapAddOrder.lean:134 | not tested yet |
| `matching_addOrder_split` | ApoloSwapAddOrder.lean:151 | not tested yet |
| `matching_addOrder_zeroMin_gap` | ApoloSwapAddOrder.lean:162 | not tested yet |
| `matching_addOrder_buy_ok` | ApoloSwapAddOrder.lean:175 | not tested yet |
| `ceil_tail_pos` | ApoloSwapAddOrder.lean:204 | not tested yet |
| `mulDivRnd_ceil_pos` | ApoloSwapAddOrder.lean:221 | not tested yet |
| `rekey_den_ne_zero` | ApoloSwapAddOrder.lean:240 | not tested yet |
| `rekey_priceKey_ok` | ApoloSwapAddOrder.lean:249 | not tested yet |
| `rekey_den_sell` | ApoloSwapAddOrder.lean:260 | not tested yet |

### `Proofs/Functions/ApoloSwapAppend.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `good_addc` | ApoloSwapAppend.lean:37 | not tested yet |
| `good_idx` | ApoloSwapAppend.lean:44 | not tested yet |
| `insert_good` | ApoloSwapAppend.lean:55 | not tested yet |
| `append_good` | ApoloSwapAppend.lean:78 | not tested yet |
| `append_reverts_only` | ApoloSwapAppend.lean:102 | not tested yet |
| `append_frame` | ApoloSwapAppend.lean:131 | not tested yet |

### `Proofs/Functions/ApoloSwapAsyncOrderInfo.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `asyncOrderInfo_storage` | ApoloSwapAsyncOrderInfo.lean:10 | not tested yet |
| `asyncOrderInfo_no_revert` | ApoloSwapAsyncOrderInfo.lean:19 | not tested yet |

### `Proofs/Functions/ApoloSwapBest.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `good_pure` | ApoloSwapBest.lean:40 | not tested yet |
| `good_throw` | ApoloSwapBest.lean:43 | not tested yet |
| `good_bind` | ApoloSwapBest.lean:46 | not tested yet |
| `good_ite` | ApoloSwapBest.lean:56 | not tested yet |
| `good_forIn_list` | ApoloSwapBest.lean:60 | not tested yet |
| `good_forIn_range` | ApoloSwapBest.lean:72 | not tested yet |
| `best_good` | ApoloSwapBest.lean:93 | not tested yet |
| `best_reverts_only_loop_bound` | ApoloSwapBest.lean:106 | not tested yet |
| `best_frame` | ApoloSwapBest.lean:128 | not tested yet |
| `best_setters_irrelevant` | ApoloSwapBest.lean:162 | not tested yet |
| `loop_ok` | ApoloSwapBest.lean:174 | not tested yet |
| `loop_no_err` | ApoloSwapBest.lean:190 | not tested yet |
| `best_empty` | ApoloSwapBest.lean:212 | not tested yet |
| `best_root_ineligible` | ApoloSwapBest.lean:224 | not tested yet |
| `best_result` | ApoloSwapBest.lean:244 | not tested yet |

### `Proofs/Functions/ApoloSwapBookPair.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `bookPair_good` | ApoloSwapBookPair.lean:32 | not tested yet |
| `bookPair_reverts` | ApoloSwapBookPair.lean:47 | not tested yet |
| `bookPair_self_set_irrelevant` | ApoloSwapBookPair.lean:73 | not tested yet |
| `bookPair_no_pair` | ApoloSwapBookPair.lean:86 | not tested yet |
| `bookPair_strict` | ApoloSwapBookPair.lean:103 | not tested yet |
| `bookPair_equal` | ApoloSwapBookPair.lean:128 | not tested yet |
| `bookPair_equal_div_zero` | ApoloSwapBookPair.lean:157 | not tested yet |

### `Proofs/Functions/ApoloSwapCalculatePoolFee.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `calculatePoolFee_success` | ApoloSwapCalculatePoolFee.lean:10 | not tested yet |

### `Proofs/Functions/ApoloSwapCheckMinimum.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `checkMinimum_good` | ApoloSwapCheckMinimum.lean:29 | not tested yet |
| `checkMinimum_reverts` | ApoloSwapCheckMinimum.lean:43 | not tested yet |
| `checkMinimum_setters_irrelevant` | ApoloSwapCheckMinimum.lean:65 | not tested yet |
| `checkMinimum_zero` | ApoloSwapCheckMinimum.lean:80 | not tested yet |
| `checkMinimum_buy` | ApoloSwapCheckMinimum.lean:92 | not tested yet |
| `checkMinimum_sell_below` | ApoloSwapCheckMinimum.lean:105 | not tested yet |
| `checkMinimum_sell_zeroForOne` | ApoloSwapCheckMinimum.lean:118 | not tested yet |
| `checkMinimum_sell_oneForZero` | ApoloSwapCheckMinimum.lean:138 | not tested yet |
| `checkMinimum_sell_oneForZero_price_zero` | ApoloSwapCheckMinimum.lean:159 | not tested yet |

### `Proofs/Functions/ApoloSwapClaimTransfersFlush.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `forIn_flush` | ApoloSwapClaimTransfersFlush.lean:30 | not tested yet |
| `flush_eq` | ApoloSwapClaimTransfersFlush.lean:65 | not tested yet |
| `flush_empty` | ApoloSwapClaimTransfersFlush.lean:87 | not tested yet |

### `Proofs/Functions/ApoloSwapCloseOrder.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `closeOrder_eq` | ApoloSwapCloseOrder.lean:11 | not tested yet |
| `closeOrder_run` | ApoloSwapCloseOrder.lean:37 | not tested yet |

### `Proofs/Functions/ApoloSwapCreditPriorityFee.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `creditPriorityFee_zero` | ApoloSwapCreditPriorityFee.lean:18 | not tested yet |
| `creditPriorityFee_nonzero` | ApoloSwapCreditPriorityFee.lean:26 | not tested yet |
| `creditPriorityFee_run` | ApoloSwapCreditPriorityFee.lean:43 | not tested yet |

### `Proofs/Functions/ApoloSwapEligible.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `eligible_eq` | ApoloSwapEligible.lean:18 | not tested yet |
| `eligible_reverts_iff` | ApoloSwapEligible.lean:25 | not tested yet |
| `eligible_ok` | ApoloSwapEligible.lean:35 | not tested yet |
| `eligible_never_reverts` | ApoloSwapEligible.lean:44 | not tested yet |

### `Proofs/Functions/ApoloSwapExactPrice.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `exactPrice_of_read` | ApoloSwapExactPrice.lean:25 | not tested yet |
| `exactPrice_buy` | ApoloSwapExactPrice.lean:35 | not tested yet |
| `exactPrice_sell` | ApoloSwapExactPrice.lean:43 | not tested yet |
| `exactPrice_error` | ApoloSwapExactPrice.lean:51 | not tested yet |
| `exactPrice_order_set_irrelevant` | ApoloSwapExactPrice.lean:59 | not tested yet |

### `Proofs/Functions/ApoloSwapFloorTick.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `run_bind_ok` | ApoloSwapFloorTick.lean:48 | not tested yet |
| `mulDivFloor_ok` | ApoloSwapFloorTick.lean:52 | not tested yet |
| `prod_lt` | ApoloSwapFloorTick.lean:60 | not tested yet |
| `mulDiv_bounds` | ApoloSwapFloorTick.lean:72 | not tested yet |
| `floorTick_eq` | ApoloSwapFloorTick.lean:81 | not tested yet |
| `floorTick_den_zero` | ApoloSwapFloorTick.lean:95 | not tested yet |
| `floorTick_low` | ApoloSwapFloorTick.lean:103 | not tested yet |
| `floorTick_saturates` | ApoloSwapFloorTick.lean:112 | not tested yet |
| `floorTick_mid` | ApoloSwapFloorTick.lean:120 | not tested yet |
| `floorTick_run` | ApoloSwapFloorTick.lean:129 | not tested yet |
| `tail_no_write` | ApoloSwapFloorTick.lean:147 | not tested yet |
| `floorTick_no_write` | ApoloSwapFloorTick.lean:161 | not tested yet |
| `sqrtPure_sq_le` | ApoloSwapFloorTick.lean:174 | not tested yet |
| `sqrtPure_lt` | ApoloSwapFloorTick.lean:185 | not tested yet |
| `shlw_sqrt_no_wrap` | ApoloSwapFloorTick.lean:195 | not tested yet |
| `floorTick_mid_exact` | ApoloSwapFloorTick.lean:210 | not tested yet |
| `floorTick_low_bound` | ApoloSwapFloorTick.lean:220 | not tested yet |
| `tail_dispatch` | ApoloSwapFloorTick.lean:226 | not tested yet |
| `floorTick_dispatch` | ApoloSwapFloorTick.lean:245 | not tested yet |
| `floorTick_total` | ApoloSwapFloorTick.lean:272 | not tested yet |
| `floorTick_error_iff` | ApoloSwapFloorTick.lean:282 | not tested yet |

### `Proofs/Functions/ApoloSwapGetSqrtPriceAtTick.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `step_fold` | ApoloSwapGetSqrtPriceAtTick.lean:75 | not tested yet |
| `invert_fold` | ApoloSwapGetSqrtPriceAtTick.lean:80 | not tested yet |
| `maxTick_word` | ApoloSwapGetSqrtPriceAtTick.lean:84 | not tested yet |
| `getSqrtPriceAtTick_eq` | ApoloSwapGetSqrtPriceAtTick.lean:90 | not tested yet |
| `getSqrtPriceAtTick_run` | ApoloSwapGetSqrtPriceAtTick.lean:151 | not tested yet |
| `xor_allOnes` | ApoloSwapGetSqrtPriceAtTick.lean:159 | not tested yet |
| `toUnsigned_cast` | ApoloSwapGetSqrtPriceAtTick.lean:165 | not tested yet |
| `sar_low` | ApoloSwapGetSqrtPriceAtTick.lean:170 | not tested yet |
| `sar_high` | ApoloSwapGetSqrtPriceAtTick.lean:179 | not tested yet |
| `tick24_eq` | ApoloSwapGetSqrtPriceAtTick.lean:189 | not tested yet |
| `absTickOf_eq` | ApoloSwapGetSqrtPriceAtTick.lean:201 | not tested yet |
| `getSqrtPriceAtTick_int24` | ApoloSwapGetSqrtPriceAtTick.lean:220 | not tested yet |
| `getSqrtPriceAtTick_reverts_iff` | ApoloSwapGetSqrtPriceAtTick.lean:227 | not tested yet |
| `getSqrtPriceAtTick_zero` | ApoloSwapGetSqrtPriceAtTick.lean:240 | not tested yet |
| `getSqrtPriceAtTick_minTick` | ApoloSwapGetSqrtPriceAtTick.lean:247 | not tested yet |
| `getSqrtPriceAtTick_maxTick` | ApoloSwapGetSqrtPriceAtTick.lean:254 | not tested yet |

### `Proofs/Functions/ApoloSwapGetTickAtSqrtPrice.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `getTickAtSqrtPrice_eq` | ApoloSwapGetTickAtSqrtPrice.lean:77 | not tested yet |
| `getTickAtSqrtPrice_out_of_range` | ApoloSwapGetTickAtSqrtPrice.lean:97 | not tested yet |
| `guard_iff` | ApoloSwapGetTickAtSqrtPrice.lean:104 | not tested yet |
| `priceOf_pos` | ApoloSwapGetTickAtSqrtPrice.lean:111 | not tested yet |
| `tailR_run` | ApoloSwapGetTickAtSqrtPrice.lean:120 | not tested yet |
| `getTickAtSqrtPrice_run` | ApoloSwapGetTickAtSqrtPrice.lean:137 | not tested yet |
| `getTickAtSqrtPrice_result` | ApoloSwapGetTickAtSqrtPrice.lean:152 | not tested yet |
| `getTickAtSqrtPrice_no_write` | ApoloSwapGetTickAtSqrtPrice.lean:180 | not tested yet |

### `Proofs/Functions/ApoloSwapIsExecutor.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `isExecutor_storage` | ApoloSwapIsExecutor.lean:11 | not tested yet |
| `isExecutor_no_revert` | ApoloSwapIsExecutor.lean:19 | not tested yet |

### `Proofs/Functions/ApoloSwapKey.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `floorTick_bounded` | ApoloSwapKey.lean:27 | not tested yet |
| `key_ok` | ApoloSwapKey.lean:56 | not tested yet |
| `key_no_revert` | ApoloSwapKey.lean:75 | not tested yet |
| `key_spec` | ApoloSwapKey.lean:85 | not tested yet |
| `key_reverts_iff` | ApoloSwapKey.lean:101 | not tested yet |

### `Proofs/Functions/ApoloSwapLevel.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `good_pure` | ApoloSwapLevel.lean:38 | not tested yet |
| `good_throw` | ApoloSwapLevel.lean:41 | not tested yet |
| `good_bind` | ApoloSwapLevel.lean:44 | not tested yet |
| `good_ite` | ApoloSwapLevel.lean:54 | not tested yet |
| `good_forIn_list` | ApoloSwapLevel.lean:58 | not tested yet |
| `good_forIn_range` | ApoloSwapLevel.lean:70 | not tested yet |
| `loop_ok` | ApoloSwapLevel.lean:87 | not tested yet |
| `loop_no_err` | ApoloSwapLevel.lean:102 | not tested yet |
| `level_good` | ApoloSwapLevel.lean:124 | not tested yet |
| `level_reverts` | ApoloSwapLevel.lean:134 | not tested yet |
| `level_frame` | ApoloSwapLevel.lean:148 | not tested yet |
| `level_book_set_irrelevant` | ApoloSwapLevel.lean:165 | not tested yet |
| `radix_best_result` | ApoloSwapLevel.lean:175 | not tested yet |
| `level_empty` | ApoloSwapLevel.lean:215 | not tested yet |
| `level_result` | ApoloSwapLevel.lean:229 | not tested yet |

### `Proofs/Functions/ApoloSwapLog2.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `ite_ok_pair` | ApoloSwapLog2.lean:35 | not tested yet |
| `log2_run` | ApoloSwapLog2.lean:41 | not tested yet |
| `log2_shift` | ApoloSwapLog2.lean:48 | not tested yet |
| `spec_G1` | ApoloSwapLog2.lean:74 | not tested yet |
| `spec_stage` | ApoloSwapLog2.lean:81 | not tested yet |
| `spec_G128` | ApoloSwapLog2.lean:110 | not tested yet |
| `log2_eq` | ApoloSwapLog2.lean:116 | not tested yet |

### `Proofs/Functions/ApoloSwapMin.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `min_run` | ApoloSwapMin.lean:18 | not tested yet |
| `min_spec` | ApoloSwapMin.lean:27 | not tested yet |

### `Proofs/Functions/ApoloSwapMinPriorityFee.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `minPriorityFee_eq` | ApoloSwapMinPriorityFee.lean:22 | not tested yet |
| `minPriorityFee_ok` | ApoloSwapMinPriorityFee.lean:39 | not tested yet |
| `minPriorityFee_bounds` | ApoloSwapMinPriorityFee.lean:51 | not tested yet |

### `Proofs/Functions/ApoloSwapMostPermissiveAtPrice.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `mostPermissiveAtPrice_of_read` | ApoloSwapMostPermissiveAtPrice.lean:28 | not tested yet |
| `mostPermissiveAtPrice_error` | ApoloSwapMostPermissiveAtPrice.lean:39 | not tested yet |
| `mostPermissiveAtPrice_no_revert` | ApoloSwapMostPermissiveAtPrice.lean:48 | not tested yet |
| `mostPermissiveAtPrice_book_set_irrelevant` | ApoloSwapMostPermissiveAtPrice.lean:57 | not tested yet |
| `mostPermissiveAtPrice_storage` | ApoloSwapMostPermissiveAtPrice.lean:65 | not tested yet |

### `Proofs/Functions/ApoloSwapMostSignificantBit.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `stage_inv` | ApoloSwapMostSignificantBit.lean:60 | model-only helper (loop invariant of Lean `stage`) |
| `mostSignificantBit_run` | ApoloSwapMostSignificantBit.lean:38 | not tested yet |
| `lut_spec` | ApoloSwapMostSignificantBit.lean:48 | not tested yet |
| `or_eq_add` | ApoloSwapMostSignificantBit.lean:52 | not tested yet |
| `msbPure_spec` | ApoloSwapMostSignificantBit.lean:98 | not tested yet |
| `mostSignificantBit_eq` | ApoloSwapMostSignificantBit.lean:134 | not tested yet |
| `mostSignificantBit_zero` | ApoloSwapMostSignificantBit.lean:148 | not tested yet |

### `Proofs/Functions/ApoloSwapMulDiv.lean`

| Theorem | Lean | Test | Halmos |
|---|---|---|---|
| `mulDiv_ok` | ApoloSwapMulDiv.lean:322 | [`ApoloSwapMulDiv.t.sol`](ApoloSwapMulDiv.t.sol) `testFuzz_mulDiv_ok` | yes |
| `mulDiv_overflow` | ApoloSwapMulDiv.lean:372 | [`ApoloSwapMulDiv.t.sol`](ApoloSwapMulDiv.t.sol) `testFuzz_mulDiv_overflow` | yes |
| `mulDiv_zero` | ApoloSwapMulDiv.lean:388 | [`ApoloSwapMulDiv.t.sol`](ApoloSwapMulDiv.t.sol) `testFuzz_mulDiv_zero` | yes |
| `mulDiv_spec` | ApoloSwapMulDiv.lean:405 | [`ApoloSwapMulDiv.t.sol`](ApoloSwapMulDiv.t.sol) `testFuzz_mulDiv_spec` | yes |
| `mulDiv_eq_mulDivFloor` | ApoloSwapMulDiv.lean:446 | [`ApoloSwapMulDiv.t.sol`](ApoloSwapMulDiv.t.sol) `testFuzz_mulDiv_eq_mulDivFloor` | yes |

Left out:

| Theorem | Lean | Reason |
|---|---|---|
| `W_eq` | ApoloSwapMulDiv.lean:36 | model-only helper (Lean constant `W = 2^256`) |
| `W_pos` | ApoloSwapMulDiv.lean:37 | model-only helper (Lean arithmetic fact) |
| `ite_pos'` | ApoloSwapMulDiv.lean:40 | model-only helper (Lean `ite` lemma) |
| `ite_neg'` | ApoloSwapMulDiv.lean:42 | model-only helper (Lean `ite` lemma) |
| `mulw_eq` | ApoloSwapMulDiv.lean:45 | model-only helper (Lean word op `mulw`) |
| `ysub_le` | ApoloSwapMulDiv.lean:47 | model-only helper (Lean Yul op `ysub`) |
| `ysub_lt` | ApoloSwapMulDiv.lean:52 | model-only helper (Lean Yul op `ysub`) |
| `ylt_eq` | ApoloSwapMulDiv.lean:56 | model-only helper (Lean Yul op `ylt`) |
| `ygt_eq` | ApoloSwapMulDiv.lean:59 | model-only helper (Lean Yul op `ygt`) |
| `ydiv_pos` | ApoloSwapMulDiv.lean:62 | model-only helper (Lean Yul op `ydiv`) |
| `hi_word` | ApoloSwapMulDiv.lean:67 | model-only helper (Nat lemma: mulmod trick gives the high word) |
| `sub_rem` | ApoloSwapMulDiv.lean:105 | model-only helper (512-bit subtraction lemma) |
| `and_double` | ApoloSwapMulDiv.lean:123 | model-only helper (Nat bitwise lemma) |
| `lowbit_odd` | ApoloSwapMulDiv.lean:132 | model-only helper (Nat bitwise lemma) |
| `lowbit` | ApoloSwapMulDiv.lean:150 | model-only helper (`d & -d` lemma) |
| `fold_nstep` | ApoloSwapMulDiv.lean:209 | model-only helper (folds a Lean expression into `nstep`) |
| `nstep_spec` | ApoloSwapMulDiv.lean:213 | model-only helper (Newton step lemma) |
| `init_spec` | ApoloSwapMulDiv.lean:258 | model-only helper (inverse seed lemma) |
| `inv_spec` | ApoloSwapMulDiv.lean:274 | model-only helper (inverse mod 2^256 lemma) |
| `final` | ApoloSwapMulDiv.lean:287 | model-only helper (final-stage arithmetic lemma; its content is tested by mulDiv_ok) |
| `mulDivFloor_run` | ApoloSwapMulDiv.lean:418 | model-only helper (unfolds the prelude `mulDivFloor`); its content is checked by `testFuzz_floor_run` |
| `mulDiv_eq_mulDivFloor_any` | ApoloSwapMulDiv.lean:453 | model-only (relates the generated `Math.mulDiv` to the prelude `mulDivFloor`); both sides are checked on the bytecode by `testFuzz_mulDiv_spec` and `testFuzz_floor_run` |
| `two_pow_odd_aux` | ApoloSwapMulDiv.lean:171 | not tested yet |
| `dvd_modW` | ApoloSwapMulDiv.lean:184 | not tested yet |
| `ring_id` | ApoloSwapMulDiv.lean:196 | not tested yet |
| `addc_W` | ApoloSwapMulDiv.lean:460 | not tested yet |
| `mulDivRound_spec` | ApoloSwapMulDiv.lean:469 | not tested yet |
| `mulDivRound_eq_mulDivRnd` | ApoloSwapMulDiv.lean:489 | not tested yet |
| `mulDivRound_floor` | ApoloSwapMulDiv.lean:504 | not tested yet |
| `mulDivRound_ceil` | ApoloSwapMulDiv.lean:511 | not tested yet |

### `Proofs/Functions/ApoloSwapOrderCreatedSequence.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `orderCreatedSequence_run` | ApoloSwapOrderCreatedSequence.lean:22 | not tested yet |
| `orderCreatedSequence_never_reverts` | ApoloSwapOrderCreatedSequence.lean:27 | not tested yet |
| `orderCreatedSequence_ok` | ApoloSwapOrderCreatedSequence.lean:32 | not tested yet |

### `Proofs/Functions/ApoloSwapOverloads.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `revertWith_int_run` | ApoloSwapOverloads.lean:24 | not tested yet |
| `revertWith_int_never_succeeds` | ApoloSwapOverloads.lean:27 | not tested yet |
| `revertWith_sel_run` | ApoloSwapOverloads.lean:31 | not tested yet |
| `revertWith_sel_never_succeeds` | ApoloSwapOverloads.lean:34 | not tested yet |
| `tryRecoverBytes_eq` | ApoloSwapOverloads.lean:45 | not tested yet |
| `tryRecoverBytes_bad_length` | ApoloSwapOverloads.lean:56 | not tested yet |
| `tryRecoverBytes_noError` | ApoloSwapOverloads.lean:62 | not tested yet |

### `Proofs/Functions/ApoloSwapPayFiller.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `payFiller_setter_irrelevant` | ApoloSwapPayFiller.lean:9 | not tested yet |
| `payFiller_expands` | ApoloSwapPayFiller.lean:17 | not tested yet |

### `Proofs/Functions/ApoloSwapPayouts.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `payouts_run` | ApoloSwapPayouts.lean:29 | not tested yet |
| `payouts_error` | ApoloSwapPayouts.lean:45 | not tested yet |
| `payouts_no_revert` | ApoloSwapPayouts.lean:53 | not tested yet |
| `payouts_self_set_irrelevant` | ApoloSwapPayouts.lean:62 | not tested yet |

### `Proofs/Functions/ApoloSwapPoolBeatsBook.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `poolBeatsBook_def` | ApoloSwapPoolBeatsBook.lean:12 | not tested yet |

### `Proofs/Functions/ApoloSwapPriceKey.lean`

| Theorem | Lean | Test | Halmos |
|---|---|---|---|
| `priceKey_eq` | ApoloSwapPriceKey.lean:22 | [`ApoloSwapHelpers.t.sol`](ApoloSwapHelpers.t.sol) `testFuzz_priceKey_eq` | no |

Left out:

| Theorem | Lean | Reason |
|---|---|---|
| `priceKey_spec` | ApoloSwapPriceKey.lean:28 | not tested yet |
| `priceKey_reverts_iff` | ApoloSwapPriceKey.lean:39 | not tested yet |
| `priceKey_ok_inv` | ApoloSwapPriceKey.lean:46 | not tested yet |

### `Proofs/Functions/ApoloSwapReceive.lean`

| Theorem | Lean | Test | Halmos |
|---|---|---|---|
| `receive_run` | ApoloSwapReceive.lean:15 | [`ApoloSwapReceive.t.sol`](ApoloSwapReceive.t.sol) `testFuzz_receive_run` | no |
| `receive_never_reverts` | ApoloSwapReceive.lean:20 | [`ApoloSwapReceive.t.sol`](ApoloSwapReceive.t.sol) `testFuzz_receive_never_reverts` | no |

Left out:

| Theorem | Lean | Reason |
|---|---|---|
| `receive_pending` | ApoloSwapReceive.lean:25 | not tested yet |
| `receive_other_transient` | ApoloSwapReceive.lean:34 | not tested yet |

### `Proofs/Functions/ApoloSwapRefresh.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `refresh_good` | ApoloSwapRefresh.lean:27 | not tested yet |
| `refresh_reverts_only_loop_bound` | ApoloSwapRefresh.lean:47 | not tested yet |
| `refresh_frame` | ApoloSwapRefresh.lean:73 | not tested yet |
| `refresh_tree_set_irrelevant` | ApoloSwapRefresh.lean:114 | not tested yet |
| `refresh_eq` | ApoloSwapRefresh.lean:125 | not tested yet |

### `Proofs/Functions/ApoloSwapRefreshExactPrice.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `refreshExactPrice_good` | ApoloSwapRefreshExactPrice.lean:38 | not tested yet |
| `refreshExactPrice_reverts_only_loop_bound` | ApoloSwapRefreshExactPrice.lean:56 | not tested yet |
| `refreshExactPrice_frame` | ApoloSwapRefreshExactPrice.lean:82 | not tested yet |
| `refreshExactPrice_self_set_irrelevant` | ApoloSwapRefreshExactPrice.lean:122 | not tested yet |
| `refreshExactPrice_eq` | ApoloSwapRefreshExactPrice.lean:147 | not tested yet |

### `Proofs/Functions/ApoloSwapRemove.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `remove_good` | ApoloSwapRemove.lean:31 | not tested yet |
| `remove_reverts_only` | ApoloSwapRemove.lean:48 | not tested yet |
| `remove_reverts_missing` | ApoloSwapRemove.lean:73 | not tested yet |
| `remove_frame` | ApoloSwapRemove.lean:87 | not tested yet |
| `good_subc` | ApoloSwapRemove.lean:134 | not tested yet |
| `good_ite_app` | ApoloSwapRemove.lean:143 | not tested yet |
| `tree_remove_good` | ApoloSwapRemove.lean:150 | not tested yet |
| `filler_remove_good` | ApoloSwapRemove.lean:164 | not tested yet |
| `filler_remove_reverts_only` | ApoloSwapRemove.lean:186 | not tested yet |
| `filler_remove_frame` | ApoloSwapRemove.lean:210 | not tested yet |
| `filler_remove_self_set_irrelevant` | ApoloSwapRemove.lean:248 | not tested yet |
| `filler_remove_reverts_missing` | ApoloSwapRemove.lean:258 | not tested yet |

### `Proofs/Functions/ApoloSwapRepair.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `good_pure` | ApoloSwapRepair.lean:37 | not tested yet |
| `good_throw` | ApoloSwapRepair.lean:40 | not tested yet |
| `good_bind` | ApoloSwapRepair.lean:43 | not tested yet |
| `good_ite` | ApoloSwapRepair.lean:53 | not tested yet |
| `good_forIn_list` | ApoloSwapRepair.lean:57 | not tested yet |
| `good_forIn_range` | ApoloSwapRepair.lean:69 | not tested yet |
| `repair_good` | ApoloSwapRepair.lean:91 | not tested yet |
| `repair_reverts_only_loop_bound` | ApoloSwapRepair.lean:110 | not tested yet |
| `repair_frame` | ApoloSwapRepair.lean:136 | not tested yet |
| `repair_tree_set_irrelevant` | ApoloSwapRepair.lean:175 | not tested yet |
| `repair_cursor_zero` | ApoloSwapRepair.lean:183 | not tested yet |

### `Proofs/Functions/ApoloSwapRevertWith.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `revertWith_run` | ApoloSwapRevertWith.lean:22 | not tested yet |
| `revertWith_never_succeeds` | ApoloSwapRevertWith.lean:28 | not tested yet |
| `revertWith_uniform` | ApoloSwapRevertWith.lean:34 | not tested yet |

### `Proofs/Functions/ApoloSwapSetDefaultMinOrder.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `setDefaultMinOrder_run` | ApoloSwapSetDefaultMinOrder.lean:20 | not tested yet |
| `setDefaultMinOrder_reverts_of_not_owner` | ApoloSwapSetDefaultMinOrder.lean:29 | not tested yet |
| `setDefaultMinOrder_ok_of_owner` | ApoloSwapSetDefaultMinOrder.lean:35 | not tested yet |
| `setDefaultMinOrder_ok_iff` | ApoloSwapSetDefaultMinOrder.lean:42 | not tested yet |
| `setDefaultMinOrder_frame` | ApoloSwapSetDefaultMinOrder.lean:53 | not tested yet |

### `Proofs/Functions/ApoloSwapSetExecutor.lean`

| Theorem | Lean | Test | Halmos |
|---|---|---|---|
| `setExecutor_run` | ApoloSwapSetExecutor.lean:15 | [`RefinementApoloSwap.t.sol`](RefinementApoloSwap.t.sol) `testFuzz_setExecutor_run` | with edits |
| `setExecutor_frame` | ApoloSwapSetExecutor.lean:33 | [`RefinementApoloSwap.t.sol`](RefinementApoloSwap.t.sol) `testFuzz_setExecutor_frame` | no |

Left out:

| Theorem | Lean | Reason |
|---|---|---|
| `setExecutor_ok_iff` | ApoloSwapSetExecutor.lean:21 | not tested yet |

### `Proofs/Functions/ApoloSwapSetMinOrder.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `filler_setMinOrder_run` | ApoloSwapSetMinOrder.lean:31 | not tested yet |
| `filler_setMinOrder_of_read` | ApoloSwapSetMinOrder.lean:48 | not tested yet |
| `filler_setMinOrder_poolId_irrelevant` | ApoloSwapSetMinOrder.lean:56 | not tested yet |
| `filler_setMinOrder_ok` | ApoloSwapSetMinOrder.lean:63 | not tested yet |
| `matching_setMinOrder_run` | ApoloSwapSetMinOrder.lean:76 | not tested yet |
| `matching_setMinOrder_eq_filler` | ApoloSwapSetMinOrder.lean:92 | not tested yet |
| `matching_setMinOrder_of_read` | ApoloSwapSetMinOrder.lean:100 | not tested yet |
| `matching_setMinOrder_get_error` | ApoloSwapSetMinOrder.lean:108 | not tested yet |
| `matching_setMinOrder_ok` | ApoloSwapSetMinOrder.lean:116 | not tested yet |
| `matching_setMinOrder_poolId_irrelevant` | ApoloSwapSetMinOrder.lean:125 | not tested yet |
| `setMinOrder_run` | ApoloSwapSetMinOrder.lean:144 | not tested yet |
| `setMinOrder_reverts_of_not_owner` | ApoloSwapSetMinOrder.lean:154 | not tested yet |
| `setMinOrder_ok_of_owner` | ApoloSwapSetMinOrder.lean:160 | not tested yet |
| `setMinOrder_ok_iff` | ApoloSwapSetMinOrder.lean:167 | not tested yet |
| `setMinOrder_frame` | ApoloSwapSetMinOrder.lean:178 | not tested yet |

### `Proofs/Functions/ApoloSwapSqrt.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `amgm_aux` | ApoloSwapSqrt.lean:36 | not tested yet |
| `amgm` | ApoloSwapSqrt.lean:40 | not tested yet |
| `sq_succ` | ApoloSwapSqrt.lean:49 | not tested yet |
| `sq_two` | ApoloSwapSqrt.lean:53 | not tested yet |
| `step_eq` | ApoloSwapSqrt.lean:56 | not tested yet |
| `lower` | ApoloSwapSqrt.lean:61 | not tested yet |
| `ne_of_inv` | ApoloSwapSqrt.lean:73 | not tested yet |
| `step_inv` | ApoloSwapSqrt.lean:77 | not tested yet |
| `R0_pos` | ApoloSwapSqrt.lean:102 | not tested yet |
| `shlw_R0` | ApoloSwapSqrt.lean:104 | not tested yet |
| `init_inv` | ApoloSwapSqrt.lean:112 | not tested yet |
| `divc_run` | ApoloSwapSqrt.lean:134 | not tested yet |
| `sqrt_run` | ApoloSwapSqrt.lean:140 | not tested yet |
| `sqrt_le` | ApoloSwapSqrt.lean:174 | not tested yet |

### `Proofs/Functions/ApoloSwapTickBounds.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `wrapI256_id` | ApoloSwapTickBounds.lean:24 | not tested yet |
| `wrapI24_id` | ApoloSwapTickBounds.lean:28 | not tested yet |
| `ts_tu` | ApoloSwapTickBounds.lean:32 | not tested yet |
| `tu_ts` | ApoloSwapTickBounds.lean:39 | not tested yet |
| `rung_x` | ApoloSwapTickBounds.lean:47 | not tested yet |
| `rung_spec` | ApoloSwapTickBounds.lean:71 | not tested yet |
| `inv_step` | ApoloSwapTickBounds.lean:94 | not tested yet |
| `log0_eq` | ApoloSwapTickBounds.lean:119 | not tested yet |
| `logR_bounds` | ApoloSwapTickBounds.lean:128 | not tested yet |
| `ticks_bounds` | ApoloSwapTickBounds.lean:169 | not tested yet |
| `sqrt_min` | ApoloSwapTickBounds.lean:181 | not tested yet |
| `norm_lt` | ApoloSwapTickBounds.lean:185 | not tested yet |
| `logOf_bounds` | ApoloSwapTickBounds.lean:205 | not tested yet |
| `getTickAtSqrtPrice_bounded` | ApoloSwapTickBounds.lean:231 | not tested yet |

### `Proofs/Functions/ApoloSwapTickPrice.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `divc_pure` | ApoloSwapTickPrice.lean:35 | not tested yet |
| `mulDivFloor_ok` | ApoloSwapTickPrice.lean:38 | not tested yet |
| `scaled_bounds` | ApoloSwapTickPrice.lean:47 | not tested yet |
| `mulDivFloor_bind` | ApoloSwapTickPrice.lean:59 | not tested yet |
| `sqrt_bind` | ApoloSwapTickPrice.lean:65 | not tested yet |
| `floorTick_den_zero` | ApoloSwapTickPrice.lean:76 | not tested yet |
| `floorTick_eq_small` | ApoloSwapTickPrice.lean:80 | not tested yet |
| `floorTick_eq_huge` | ApoloSwapTickPrice.lean:90 | not tested yet |
| `floorTick_eq_mid` | ApoloSwapTickPrice.lean:97 | not tested yet |
| `floorTick_run_small` | ApoloSwapTickPrice.lean:109 | not tested yet |
| `floorTick_run_huge` | ApoloSwapTickPrice.lean:119 | not tested yet |
| `floorTick_run_mid` | ApoloSwapTickPrice.lean:132 | not tested yet |
| `clamp_result` | ApoloSwapTickPrice.lean:144 | not tested yet |
| `floorTick_result` | ApoloSwapTickPrice.lean:168 | not tested yet |
| `key_eq_true` | ApoloSwapTickPrice.lean:210 | not tested yet |
| `key_eq_false` | ApoloSwapTickPrice.lean:220 | not tested yet |
| `key_eq` | ApoloSwapTickPrice.lean:231 | not tested yet |
| `toUnsigned24_of` | ApoloSwapTickPrice.lean:240 | not tested yet |
| `fits24` | ApoloSwapTickPrice.lean:244 | not tested yet |
| `bucket_run` | ApoloSwapTickPrice.lean:250 | not tested yet |
| `key_run` | ApoloSwapTickPrice.lean:277 | not tested yet |
| `key_error` | ApoloSwapTickPrice.lean:290 | not tested yet |
| `key_zero_den` | ApoloSwapTickPrice.lean:299 | not tested yet |
| `keyPure_range` | ApoloSwapTickPrice.lean:306 | not tested yet |
| `keyPure_strictMono_buy` | ApoloSwapTickPrice.lean:315 | not tested yet |
| `keyPure_strictAnti_sell` | ApoloSwapTickPrice.lean:325 | not tested yet |

### `Proofs/Functions/ApoloSwapTradeFee.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `tradeFee_eq` | ApoloSwapTradeFee.lean:8 | not tested yet |
| `tradeFee_success` | ApoloSwapTradeFee.lean:15 | not tested yet |
| `tradeFee_footprint` | ApoloSwapTradeFee.lean:21 | not tested yet |

### `Proofs/Functions/ApoloSwapTryRecover.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `tryRecover_eq` | ApoloSwapTryRecover.lean:30 | not tested yet |
| `tryRecover_high_s` | ApoloSwapTryRecover.lean:40 | not tested yet |
| `tryRecover_zero_signer` | ApoloSwapTryRecover.lean:46 | not tested yet |
| `tryRecover_ok` | ApoloSwapTryRecover.lean:52 | not tested yet |
| `tryRecover_noError_signer_ne_zero` | ApoloSwapTryRecover.lean:60 | not tested yet |

### `Proofs/Functions/ApoloSwapUpdatePrice.lean`

| Theorem | Lean | Test | Halmos |
|---|---|---|---|
| `updatePrice_notOwner` | ApoloSwapUpdatePrice.lean:109 | [`ApoloSwapUpdatePrice.t.sol`](ApoloSwapUpdatePrice.t.sol) `testFuzz_updatePrice_notOwner` | yes |
| `updatePrice_zero` | ApoloSwapUpdatePrice.lean:116 | [`ApoloSwapUpdatePrice.t.sol`](ApoloSwapUpdatePrice.t.sol) `testFuzz_updatePrice_zero` | yes |
| `updatePrice_notFound` | ApoloSwapUpdatePrice.lean:123 | [`ApoloSwapUpdatePrice.t.sol`](ApoloSwapUpdatePrice.t.sol) `testFuzz_updatePrice_notFound` | no |
| `updatePrice_ok` | ApoloSwapUpdatePrice.lean:180 | [`ApoloSwapUpdatePrice.t.sol`](ApoloSwapUpdatePrice.t.sol) `testFuzz_updatePrice_ok` | no |

Left out:

| Theorem | Lean | Reason |
|---|---|---|
| `priceKey_ok_iff` | ApoloSwapUpdatePrice.lean:58 | not tested yet |
| `priceKey_error` | ApoloSwapUpdatePrice.lean:75 | not tested yet |
| `tail_fin` | ApoloSwapUpdatePrice.lean:146 | not tested yet |
| `checkMinimum_frame` | ApoloSwapUpdatePrice.lean:255 | not tested yet |
| `updatePrice_ok_frame` | ApoloSwapUpdatePrice.lean:276 | not tested yet |
| `updatePrice_error` | ApoloSwapUpdatePrice.lean:335 | not tested yet |
| `hsg` | ApoloSwapUpdatePrice.lean:426 | not tested yet |
| `hss` | ApoloSwapUpdatePrice.lean:427 | not tested yet |
| `hbg` | ApoloSwapUpdatePrice.lean:428 | not tested yet |
| `hbs` | ApoloSwapUpdatePrice.lean:429 | not tested yet |
| `l1` | ApoloSwapUpdatePrice.lean:434 | not tested yet |
| `l2` | ApoloSwapUpdatePrice.lean:436 | not tested yet |
| `l3` | ApoloSwapUpdatePrice.lean:438 | not tested yet |
| `l4` | ApoloSwapUpdatePrice.lean:440 | not tested yet |
| `updatePrice_eq` | ApoloSwapUpdatePrice.lean:448 | not tested yet |
| `updatePriceWithSig_eq` | ApoloSwapUpdatePrice.lean:461 | not tested yet |
| `entry_notOwner` | ApoloSwapUpdatePrice.lean:485 | not tested yet |
| `entry_zero` | ApoloSwapUpdatePrice.lean:492 | not tested yet |
| `entry_notFound` | ApoloSwapUpdatePrice.lean:499 | not tested yet |
| `entry_error` | ApoloSwapUpdatePrice.lean:512 | not tested yet |
| `entry_ok` | ApoloSwapUpdatePrice.lean:527 | not tested yet |
| `entrySig_error` | ApoloSwapUpdatePrice.lean:550 | not tested yet |
| `entrySig_ok` | ApoloSwapUpdatePrice.lean:575 | not tested yet |

### `Proofs/Functions/ApoloSwapUpdatePriceIte.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `ite_err_ok_eq` | ApoloSwapUpdatePriceIte.lean:12 | not tested yet |
| `ite_err_ok_eq_err` | ApoloSwapUpdatePriceIte.lean:17 | not tested yet |
| `ite_ok_err_eq_err` | ApoloSwapUpdatePriceIte.lean:21 | not tested yet |

### `Proofs/Functions/ApoloSwapUseNonce.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `useNonce_reverts_not_executor` | ApoloSwapUseNonce.lean:15 | not tested yet |
| `useNonce_reverts_used` | ApoloSwapUseNonce.lean:22 | not tested yet |
| `useNonce_success` | ApoloSwapUseNonce.lean:30 | not tested yet |
| `useNonce_ok_iff` | ApoloSwapUseNonce.lean:41 | not tested yet |
| `useNonce_frame` | ApoloSwapUseNonce.lean:60 | not tested yet |

### `Proofs/Functions/ApoloSwapUseNonceInternal.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `_useNonce_reverts_used` | ApoloSwapUseNonceInternal.lean:20 | not tested yet |
| `_useNonce_success` | ApoloSwapUseNonceInternal.lean:25 | not tested yet |
| `_useNonce_ok_iff` | ApoloSwapUseNonceInternal.lean:32 | not tested yet |
| `_useNonce_frame` | ApoloSwapUseNonceInternal.lean:43 | not tested yet |
| `_useNonce_no_replay` | ApoloSwapUseNonceInternal.lean:70 | not tested yet |

### `Proofs/Functions/RouterCancelOrder.lean`

| Theorem | Lean | Test | Halmos |
|---|---|---|---|
| `cancelOrder_run` | RouterCancelOrder.lean:10 | [`ApoloSwapCancelOrder.t.sol`](ApoloSwapCancelOrder.t.sol) `testFuzz_cancelOrder_run` | no |

### `Proofs/Functions/RouterRequireUnchanged.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `requireUnchanged_run` | RouterRequireUnchanged.lean:23 | not tested yet |
| `requireUnchanged_ok_iff` | RouterRequireUnchanged.lean:45 | not tested yet |
| `requireUnchanged_reverts_changed` | RouterRequireUnchanged.lean:67 | not tested yet |
| `requireUnchanged_reverts_view` | RouterRequireUnchanged.lean:77 | not tested yet |
| `requireUnchanged_frame` | RouterRequireUnchanged.lean:84 | not tested yet |

### `Proofs/Functions/RouterTryRecoverBytes.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `tryRecoverBytes_bad_length` | RouterTryRecoverBytes.lean:18 | not tested yet |
| `tryRecoverBytes_len65` | RouterTryRecoverBytes.lean:25 | not tested yet |

### `Proofs/Functions/TokenClaimsNonReentrant.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `nonReentrant_reverts` | TokenClaimsNonReentrant.lean:10 | not tested yet |
| `nonReentrant_run` | TokenClaimsNonReentrant.lean:19 | not tested yet |
| `nonReentrant_ok_iff` | TokenClaimsNonReentrant.lean:33 | not tested yet |

### `Proofs/Functions/TokenClaimsRedeem.lean`

| Theorem | Lean | Test | Halmos |
|---|---|---|---|
| `redeem_reentrant` | TokenClaimsRedeem.lean:9 | [`NativeClaimsRedeem.t.sol`](NativeClaimsRedeem.t.sol) `testFuzz_redeem_reentrant` | yes |
| `redeem_invalid` | TokenClaimsRedeem.lean:15 | [`NativeClaimsRedeem.t.sol`](NativeClaimsRedeem.t.sol) `testFuzz_redeem_invalid` | yes |

Left out:

| Theorem | Lean | Reason |
|---|---|---|
| `redeem_call` | TokenClaimsRedeem.lean:23 | not tested yet |
| `redeem_guard_reverts` | TokenClaimsRedeem.lean:41 | not tested yet |

### `Proofs/Functions/TokenClaimsUnlockCallback.lean`

| Theorem | Lean | Test | Halmos |
|---|---|---|---|
| `unlockCallback_onlyPoolManager` | TokenClaimsUnlockCallback.lean:9 | [`NativeClaimsUnlockCallback.t.sol`](NativeClaimsUnlockCallback.t.sol) `testFuzz_unlockCallback_onlyPoolManager` | yes |

Left out:

| Theorem | Lean | Reason |
|---|---|---|
| `unlockCallback_short` | TokenClaimsUnlockCallback.lean:15 | not tested yet |
| `unlockCallback_badAddress` | TokenClaimsUnlockCallback.lean:32 | not tested yet |
| `unlockCallback_success` | TokenClaimsUnlockCallback.lean:60 | not tested yet |
| `unlockCallback_reverts_iff_guards` | TokenClaimsUnlockCallback.lean:93 | not tested yet |

### `Proofs/InformalSpecs/S03/TickPriceKey.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `S03.TickPrice_key` | TickPriceKey.lean:20 | not tested yet |

### `Proofs/Monad.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `run_bind` | Monad.lean:14 | model-only helper (simp lemma about the Lean monad / ABI encoding) |
| `run_pure` | Monad.lean:20 | model-only helper (simp lemma about the Lean monad / ABI encoding) |
| `run_read` | Monad.lean:23 | model-only helper (simp lemma about the Lean monad / ABI encoding) |
| `run_readThe` | Monad.lean:26 | model-only helper (simp lemma about the Lean monad / ABI encoding) |
| `run_get` | Monad.lean:29 | model-only helper (simp lemma about the Lean monad / ABI encoding) |
| `run_modify` | Monad.lean:32 | model-only helper (simp lemma about the Lean monad / ABI encoding) |
| `run_throw` | Monad.lean:35 | model-only helper (simp lemma about the Lean monad / ABI encoding) |
| `run_ite` | Monad.lean:38 | model-only helper (simp lemma about the Lean monad / ABI encoding) |
| `run_map` | Monad.lean:47 | model-only helper (simp lemma about the Lean monad / ABI encoding) |
| `ite_ok_error_eq_ok` | Monad.lean:58 | model-only helper (simp lemma about the Lean monad / ABI encoding) |

### `Proofs/Repricing.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `hash_run` | Repricing.lean:15 | not tested yet |
| `replacement_message_distinct` | Repricing.lean:26 | not tested yet |

### `Proofs/Settlement.lean`

No test:

| Theorem | Lean | Reason |
|---|---|---|
| `transfer_run` | Settlement.lean:8 | not tested yet |
| `best_exact` | Settlement.lean:18 | not tested yet |

### Tests whose theorem is gone

These tests still check the bytecode and pass, but the theorem each is named after was retired with the earlier proofs
(contracts f243b0b) and isn't in `formal/Proofs/` now. They stay as bytecode checks; map them again as the swarm
re-proves those properties.

| Test file | Tests |
|---|---|
| [`ApoloSwapAcceptOwnership.t.sol`](ApoloSwapAcceptOwnership.t.sol) | 5 |
| [`ApoloSwapAddOrder.t.sol`](ApoloSwapAddOrder.t.sol) | 19 |
| [`ApoloSwapAfterAddLiquidity.t.sol`](ApoloSwapAfterAddLiquidity.t.sol) | 4 |
| [`ApoloSwapAfterDonate.t.sol`](ApoloSwapAfterDonate.t.sol) | 4 |
| [`ApoloSwapAfterInitialize.t.sol`](ApoloSwapAfterInitialize.t.sol) | 4 |
| [`ApoloSwapAfterRemoveLiquidity.t.sol`](ApoloSwapAfterRemoveLiquidity.t.sol) | 4 |
| [`ApoloSwapAfterSwap.t.sol`](ApoloSwapAfterSwap.t.sol) | 4 |
| [`ApoloSwapAsyncOrder.t.sol`](ApoloSwapAsyncOrder.t.sol) | 4 |
| [`ApoloSwapAsyncOrderInfo.t.sol`](ApoloSwapAsyncOrderInfo.t.sol) | 4 |
| [`ApoloSwapAsyncOrderPriorityFee.t.sol`](ApoloSwapAsyncOrderPriorityFee.t.sol) | 5 |
| [`ApoloSwapBeforeAddLiquidity.t.sol`](ApoloSwapBeforeAddLiquidity.t.sol) | 5 |
| [`ApoloSwapBeforeDonate.t.sol`](ApoloSwapBeforeDonate.t.sol) | 4 |
| [`ApoloSwapBeforeInitialize.t.sol`](ApoloSwapBeforeInitialize.t.sol) | 11 |
| [`ApoloSwapBeforeRemoveLiquidity.t.sol`](ApoloSwapBeforeRemoveLiquidity.t.sol) | 4 |
| [`ApoloSwapBeforeSwap.t.sol`](ApoloSwapBeforeSwap.t.sol) | 14 |
| [`ApoloSwapBestOrder.t.sol`](ApoloSwapBestOrder.t.sol) | 6 |
| [`ApoloSwapBitSet.t.sol`](ApoloSwapBitSet.t.sol) | 3 |
| [`ApoloSwapBubbleUpAndRevertWith.t.sol`](ApoloSwapBubbleUpAndRevertWith.t.sol) | 4 |
| [`ApoloSwapCalculateHookFee.t.sol`](ApoloSwapCalculateHookFee.t.sol) | 4 |
| [`ApoloSwapCalculatePoolFee.t.sol`](ApoloSwapCalculatePoolFee.t.sol) | 4 |
| [`ApoloSwapCallOptionalReturn.t.sol`](ApoloSwapCallOptionalReturn.t.sol) | 4 |
| [`ApoloSwapCancelOrder.t.sol`](ApoloSwapCancelOrder.t.sol) | 6 |
| [`ApoloSwapConstructor.t.sol`](ApoloSwapConstructor.t.sol) | 10 |
| [`ApoloSwapCrosses.t.sol`](ApoloSwapCrosses.t.sol) | 6 |
| [`ApoloSwapDOMAIN_SEPARATOR.t.sol`](ApoloSwapDOMAIN_SEPARATOR.t.sol) | 3 |
| [`ApoloSwapExecuteOrder.t.sol`](ApoloSwapExecuteOrder.t.sol) | 12 |
| [`ApoloSwapFillOrderFromPoolLiquidity.t.sol`](ApoloSwapFillOrderFromPoolLiquidity.t.sol) | 7 |
| [`ApoloSwapFreeNode.t.sol`](ApoloSwapFreeNode.t.sol) | 4 |
| [`ApoloSwapFunctionCall.t.sol`](ApoloSwapFunctionCall.t.sol) | 3 |
| [`ApoloSwapFunctionCallWithValue.t.sol`](ApoloSwapFunctionCallWithValue.t.sol) | 3 |
| [`ApoloSwapGetHookPermissions.t.sol`](ApoloSwapGetHookPermissions.t.sol) | 4 |
| [`ApoloSwapHelpers.t.sol`](ApoloSwapHelpers.t.sol) | 25 |
| [`ApoloSwapInsert.t.sol`](ApoloSwapInsert.t.sol) | 7 |
| [`ApoloSwapInvalidateNonce.t.sol`](ApoloSwapInvalidateNonce.t.sol) | 6 |
| [`ApoloSwapLibHelpers.t.sol`](ApoloSwapLibHelpers.t.sol) | 15 |
| [`ApoloSwapMatchAmounts.t.sol`](ApoloSwapMatchAmounts.t.sol) | 11 |
| [`ApoloSwapMatchBook.t.sol`](ApoloSwapMatchBook.t.sol) | 4 |
| [`ApoloSwapMatchNewOrder.t.sol`](ApoloSwapMatchNewOrder.t.sol) | 8 |
| [`ApoloSwapMatchPair.t.sol`](ApoloSwapMatchPair.t.sol) | 7 |
| [`ApoloSwapMostSignificantBit.t.sol`](ApoloSwapMostSignificantBit.t.sol) | 4 |
| [`ApoloSwapNewNode.t.sol`](ApoloSwapNewNode.t.sol) | 4 |
| [`ApoloSwapOnlyOwner.t.sol`](ApoloSwapOnlyOwner.t.sol) | 5 |
| [`ApoloSwapOrderBookLevel.t.sol`](ApoloSwapOrderBookLevel.t.sol) | 3 |
| [`ApoloSwapOrderBookOrder.t.sol`](ApoloSwapOrderBookOrder.t.sol) | 4 |
| [`ApoloSwapPriorityKey.t.sol`](ApoloSwapPriorityKey.t.sol) | 3 |
| [`ApoloSwapReceive.t.sol`](ApoloSwapReceive.t.sol) | 3 |
| [`ApoloSwapReduceAfterMatch.t.sol`](ApoloSwapReduceAfterMatch.t.sol) | 3 |
| [`ApoloSwapReduceMatchedOrders.t.sol`](ApoloSwapReduceMatchedOrders.t.sol) | 3 |
| [`ApoloSwapRemove.t.sol`](ApoloSwapRemove.t.sol) | 5 |
| [`ApoloSwapRevert.t.sol`](ApoloSwapRevert.t.sol) | 4 |
| [`ApoloSwapSafeTransferFrom.t.sol`](ApoloSwapSafeTransferFrom.t.sol) | 2 |
| [`ApoloSwapSetExecutorWithSig.t.sol`](ApoloSwapSetExecutorWithSig.t.sol) | 8 |
| [`ApoloSwapSettleMatchedPriorityFee.t.sol`](ApoloSwapSettleMatchedPriorityFee.t.sol) | 4 |
| [`ApoloSwapSettleOrderPriorityFee.t.sol`](ApoloSwapSettleOrderPriorityFee.t.sol) | 3 |
| [`ApoloSwapSettleTransfers.t.sol`](ApoloSwapSettleTransfers.t.sol) | 4 |
| [`ApoloSwapSwapAgainstPool.t.sol`](ApoloSwapSwapAgainstPool.t.sol) | 5 |
| [`ApoloSwapSweep.t.sol`](ApoloSwapSweep.t.sol) | 6 |
| [`ApoloSwapTransferEscrow.t.sol`](ApoloSwapTransferEscrow.t.sol) | 6 |
| [`ApoloSwapTransferOwnership.t.sol`](ApoloSwapTransferOwnership.t.sol) | 6 |
| [`ApoloSwapTryFillOrderFromPoolLiquidity.t.sol`](ApoloSwapTryFillOrderFromPoolLiquidity.t.sol) | 8 |
| [`ApoloSwapUpdatePrice.t.sol`](ApoloSwapUpdatePrice.t.sol) | 7 |
| [`ApoloSwapUpdatePriceWithSig.t.sol`](ApoloSwapUpdatePriceWithSig.t.sol) | 12 |
| [`ApoloSwapVerifyCallResultFromTarget.t.sol`](ApoloSwapVerifyCallResultFromTarget.t.sol) | 3 |
| [`Eip712ConstantsLog.t.sol`](Eip712ConstantsLog.t.sol) | 1 |
| [`Eip712Domain.t.sol`](Eip712Domain.t.sol) | 7 |
| [`FeeVaultCollect.t.sol`](FeeVaultCollect.t.sol) | 7 |
| [`FeeVaultUnlockCallback.t.sol`](FeeVaultUnlockCallback.t.sol) | 11 |
| [`NativeClaimsRedeem.t.sol`](NativeClaimsRedeem.t.sol) | 5 |
| [`NativeClaimsUnlockCallback.t.sol`](NativeClaimsUnlockCallback.t.sol) | 7 |
| [`RefinementApoloSwap.t.sol`](RefinementApoloSwap.t.sol) | 2 |
| [`RefinementRouter.t.sol`](RefinementRouter.t.sol) | 9 |
| [`RouterCancelWithSig.t.sol`](RouterCancelWithSig.t.sol) | 9 |
| [`RouterConstructor.t.sol`](RouterConstructor.t.sol) | 10 |
| [`RouterDOMAIN_SEPARATOR.t.sol`](RouterDOMAIN_SEPARATOR.t.sol) | 3 |
| [`RouterFillFromPoolLiquidity.t.sol`](RouterFillFromPoolLiquidity.t.sol) | 4 |
| [`RouterHelpers.t.sol`](RouterHelpers.t.sol) | 14 |
| [`RouterLibHelpers.t.sol`](RouterLibHelpers.t.sol) | 14 |
| [`RouterMatchBook.t.sol`](RouterMatchBook.t.sol) | 3 |
| [`RouterSwapWithSig.t.sol`](RouterSwapWithSig.t.sol) | 9 |
| [`RoutingPoolImpact.t.sol`](RoutingPoolImpact.t.sol) | 2 |
| [`SpecBook.t.sol`](SpecBook.t.sol) | 8 |
| [`SpecCore.t.sol`](SpecCore.t.sol) | 23 |
| [`SpecEip712.t.sol`](SpecEip712.t.sol) | 25 |
| [`SpecSig.t.sol`](SpecSig.t.sol) | 22 |
