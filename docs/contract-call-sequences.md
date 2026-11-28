# Contract call sequences

The [protocol overview](protocol.md#3-placing-an-order) has the short order sequence; this page has the detailed ones. See [order lifecycle and priority bids](order-lifecycle.md) for the flowcharts, [flash fills](flash-fills.md#flow) for the flash-fill sequence and [Dutch auctions](dutch-auction.md#fills) for auction fills.

Solid arrows are calls or actions; dashed arrows are returns or delivered results. Each sequence groups related transactions; it is not one transaction from top to bottom. The app and wallet represent the user interface, not trusted settlement components. An indexer may observe emitted events for discovery, but neither an API nor an indexer is required by the contracts.

`IncomingMatching`, `AsyncMatching`, `MultiAsset` and `DutchAuction` are linked libraries called by DELEGATECALL in the hook's context, and `AsyncFiller` is internal to them, so arrows from them to PoolManager execute as the hook. ERC-6909 claims and LP fee accounting live inside PoolManager. Every Router action is one `PoolManager.unlock` (v4 flash accounting): it can only finish once every delta is zero.

### User order, book matching, and LP fallback

```mermaid
sequenceDiagram
    autonumber
    actor User as Maker
    participant App as App
    participant Wallet as Maker wallet
    actor Relayer
    participant Router
    participant Hook as ApoloSwap hook
    participant Match as IncomingMatching / AsyncMatching / AsyncFiller
    participant Fee as DynamicFeeOrdering
    participant Permit as Permit2
    participant Token as ERC-20 / USDC
    participant PM as PoolManager
    actor Counterparty as Resting maker
    participant Vault as FeeVault

    User->>App: Choose asset, input amount, minimum output, and bid
    App->>Wallet: Request approval, authorization, and order confirmation
    opt Router not yet authorized for this maker and pool
        Wallet->>Hook: setExecutor(poolId, Router, true)
        Hook-->>Wallet: Authorization recorded
    end
    Note over Wallet,Token: Direct ERC-20 input needs Router approval, signed input needs Permit2 approval.<br/>A nonzero USDC bid separately needs Router approval.
    alt Direct order, including native ETH input
        Wallet->>Router: swap(order, userData), msg.value = native input + MEV tax
    else Signed ERC-20 order
        Wallet-->>Relayer: Permit2 order-witness signature and optional executor grant
        Relayer->>Router: swapWithSig(order, permit, grant)
        opt Signed executor grant needed
            Router->>Hook: setExecutorWithSig(...)
            Hook-->>Router: Grant validated and recorded
        end
    end
    Router->>PM: unlock(create action)
    PM->>Router: unlockCallback(data)
    opt Nonzero MEV tax
        Router->>PM: settle the tax in ETH, mint it to FeeVault as native claims
    end
    Router->>PM: swap(exact input, hook data)
    PM->>Hook: beforeSwap(...)
    Hook->>PM: mint input escrow claims to hook
    Hook->>Match: Check minimums and stage crossing arrival, or add to price book
    Match->>PM: mint bid escrow claims to hook, hook owes bid
    Match-->>Hook: Order staged or indexed
    Note over Hook,Match: Without active LPs, potentially crossing arrivals use transient storage during funding.<br/>AsyncOrderCreated is emitted, and matching waits until input and bid funding finish.
    Hook-->>PM: BeforeSwapDelta takes the whole input (custom accounting)
    PM-->>Router: Swap delta
    alt Direct input funding
        Router->>PM: Settle input using ERC-20 transfer or forwarded ETH
    else Permit2 input funding
        Router->>PM: sync(input token)
        Router->>Permit: permitWitnessTransferFrom(order witness)
        Permit->>Token: transferFrom(maker, PoolManager, input)
        Token-->>Permit: Transfer succeeds
        Permit-->>Router: Signature and transfer accepted
        Router->>PM: settle()
    end
    opt Nonzero priority bid
        Router->>PM: sync(USDC)
        Router->>Token: transferFrom(maker, PoolManager, bid)
        Token-->>Router: Transfer succeeds
        Router->>PM: settleFor(hook)
    end
    Router->>Hook: matchNewOrder(order)
    Note over Hook,PM: If the pool has active liquidity and its spot tick beats the best opposing level,<br/>the pool fill below runs first, limited at that level, and the book takes what it leaves.<br/>A remainder below the pool minimum that the book leaves is then refunded as claims.
    Hook->>Match: matchNewOrder(...), recheck liquidity and load candidate
    loop Up to 8 executable crossing pairs
        Match->>Match: Best bid and ask across candidate plus stored book (price, then bid, then time)
        Match->>Match: Reduce both orders before any payout
        Match->>PM: Settle filled bid shares to FeeVault
        Match->>PM: Burn input claims and credit both order legs as claims
        PM-->>Wallet: Proceeds as claims (any currency)
        PM-->>Counterparty: Proceeds as claims (any currency)
        Note over Match,Vault: Re-rank remainders. A remainder below the pool minimum is returned as claims<br/>and its residual bid goes to FeeVault.
    end
    Match->>Match: Persist only the memory candidate's remainder
    Match-->>Hook: Matched pair count
    opt Stored route: incoming order still has a remainder
        Hook->>Hook: External self-call fillOrderFromPoolLiquidity(order, id)
        Hook->>Match: fillFromPoolLiquidity(...)
        Match->>PM: Burn the input claims less 0.01%, temporarily set 0.02% LP fee
        Match->>PM: swap(remaining exact input)
        Note over Hook,PM: Hook-originated swap skips this hook's callbacks, it does not create another order.
        PM-->>Match: Actual input and output deltas
        Match->>PM: Restore previous LP fee
        Match->>PM: Mint back any input the swap left unused (only a swap limited at the book level stops short)
        Match->>PM: transfer 0.01% of the input swapped to FeeVault (protocol fee)
        Match->>Fee: charge(state, key, output, tickBefore, amountOut)
        Note over Fee,PM: First pool fill in a 2-block window: record the tick before it as the reference, no fee.<br/>Later fill in the window that moves the price back toward it: half the price gap it closes.
        opt Dynamic fee is due
            Fee->>PM: donate half of the fee to in-range LPs
            Fee->>PM: mint the rest to FeeVault as claims
        end
        Fee-->>Match: Dynamic fee, taken from the output
        alt Full remaining input consumed and minimum output met after the dynamic fee
            Match->>PM: Pay output less the dynamic fee, settle remaining bid to FeeVault
            PM-->>Wallet: ERC-20 proceeds or native claims
            Match-->>Hook: Order removed, liquidity fill event
        else Pool first, stopped at the book level, pro-rata minimum met
            Match->>Match: Reduce the order, keeping the maker's limit, and settle the filled bid share
            Match->>PM: Credit output less the dynamic fee as claims
            Match-->>Hook: Order stays open for the book, liquidity fill event
        else Insufficient liquidity, partial execution without a limit, or limit not met
            Match-->>Hook: Self-call reverts, caught by matchNewOrder
            Note over Hook,PM: Only LP attempt rolls back, prior book fills and open remainder survive.
        end
    end
    Hook-->>Router: Matched pair count
    Router-->>PM: Callback complete
    PM-->>Router: Unlock completes if all currency deltas are settled
    Router-->>Wallet: Direct transaction succeeds
    Note over Wallet,Relayer: For signed submission, the transaction result returns to the submitter instead.
```

The LP fee and the LPs' half of the dynamic fee accrue through PoolManager's position accounting (the dynamic fee by `donate`); see [`dynamic-fee-ordering.md`](dynamic-fee-ordering.md). Priority bids are not paid to LPs: every settled bid goes to the FeeVault. LPs do not receive an external callback on every fill.

### Private fillers, continuation, repricing, and cancellation

These are alternative actions on open orders. Private fills and LP retries require the Router to remain authorized by the maker. Book continuation is permissionless and processes at most eight pairs per call.

```mermaid
sequenceDiagram
    autonumber
    actor Maker as Maker / wallet
    actor Caller as Filler or public caller
    participant Router
    participant Hook as ApoloSwap hook
    participant Match as AsyncMatching / AsyncFiller
    participant Token as Output ERC-20
    participant PM as PoolManager
    participant Vault as FeeVault

    alt Private filler settles a specific order
        Caller->>Hook: asyncOrderInfo(poolId, orderId)
        Hook-->>Caller: Live remaining input and minimum output
        Note over Caller,Hook: A Dutch auction order refuses plain fills (AuctionRunning) until its auction ends.
        Caller->>Router: fillOrder(order, maxPrice, data), msg.value = native output + MEV tax
        Note over Caller,Hook: Native output requires exact gross ETH, forwarded by Router to hook before unlock.<br/>ERC-20 output requires filler approval to Router.
        Router->>PM: unlock(fill action)
        PM->>Router: unlockCallback(data)
        Router->>PM: settle the MEV tax, mint it to FeeVault
        Router->>Hook: Read live input, minimum and surcharge (calculatePoolFee, zero)
        Hook-->>Router: Live input and minimum
        Router->>Router: Require live input at least order.amountIn and the minimum no greater than maxPrice
        opt ERC-20 output
            Router->>PM: sync(output token)
            Router->>Token: transferFrom(filler, PoolManager, gross output)
            Token-->>Router: Transfer succeeds
            Router->>PM: settleFor(hook)
            Router->>Hook: Re-read the order, revert if it changed during the transfer
        end
        Router->>Hook: executeOrder(order, filler)
        Hook->>Match: fill(...), validate executor and open order
        Match->>PM: Settle output, pay maker its minimum less 0.02%
        PM-->>Maker: ERC-20 output or native claims
        Match->>PM: mint the maker's 0.02% as FeeVault claims
        Note over PM,Vault: Claims are credited inside PoolManager, FeeVault is not called during a fill.
        Match->>PM: Burn input escrow, pay filler the input less 0.02%, mint that 0.02% to FeeVault
        PM-->>Caller: ERC-20 input or native claims
        Match->>PM: Settle remaining bid to FeeVault
        Match-->>Hook: Order closed, AsyncOrderFilled event
        Hook-->>Router: Fill complete
        Router-->>PM: Callback complete
        PM-->>Router: Unlock complete
        Router-->>Caller: Transaction succeeds
    else Continue a crossed book
        Caller->>Router: matchBook(key, maxMatches from 1 to 8)
        Router->>PM: unlock(match action)
        PM->>Router: unlockCallback(data)
        Router->>Hook: matchBook(key, maxMatches)
        Hook->>Match: Match best bid and ask, settle pairs and bids
        Match->>PM: Burn claims, pay counterparties less 0.02% each (to FeeVault), settle bid shares
        Match-->>Hook: Matched pair count
        Hook-->>Router: Matched pair count
        Router-->>PM: Callback complete
        PM-->>Router: Unlock complete
        Router-->>Caller: Transaction succeeds
    else Retry a specific order against LP liquidity
        Caller->>Router: fillFromPoolLiquidity(order), msg.value = MEV tax
        Router->>PM: unlock(pool fill action)
        PM->>Router: unlockCallback(data)
        Router->>PM: settle the MEV tax, mint it to FeeVault
        Router->>Hook: tryFillOrderFromPoolLiquidity(order)
        Note over Hook,PM: Same guarded LP self-call as above, including the dynamic fee, no book-priority check.
        Hook-->>Router: true if filled, false if LP attempt rolled back
        Router-->>PM: Callback complete
        PM-->>Router: Unlock complete
        Router-->>Caller: Transaction succeeds, inspect events for actual fill
    else Maker reprices
        Maker->>Hook: updatePrice(order, newAmountOutMin)
        Hook->>Match: Update minimum, re-enter with fresh sequence
        Match-->>Hook: New price and rank
        Hook-->>Maker: AsyncOrderPriceUpdated event
        Note over Maker,PM: No Router or PoolManager unlock, this does not trigger matching by itself.
    else Maker cancels
        Maker->>Router: cancelOrder(order)
        Router->>PM: unlock(cancel action)
        PM->>Router: unlockCallback(data)
        Router->>Hook: cancelOrder(order)
        Hook->>Match: Validate owner or executor, remove open order
        Match->>PM: Burn input claims and return remaining input
        PM-->>Maker: ERC-20 refund or native claims
        Match->>PM: Settle non-refundable remaining bid to FeeVault
        Match-->>Hook: AsyncOrderCancelled event
        Hook-->>Router: Cancellation complete
        Router-->>PM: Callback complete
        PM-->>Router: Unlock complete
        Router-->>Maker: Transaction succeeds
    else Maker batches cancels and a withdrawal
        Maker->>Router: multicall([cancelOrder(a), cancelOrder(b), withdrawClaims(currencies, amounts)])
        loop Each call, run by the Router as the maker
            Router->>PM: unlock(that call's action)
            PM->>Router: unlockCallback(data)
            Router->>Hook: cancelOrder(order), as in the cancel above
            Router->>PM: or burn(maker, claim ID, amount) and take(currency, maker, amount)
            Router-->>PM: Callback complete
        end
        PM-->>Maker: Refunds and withdrawn claims
        Router-->>Maker: Transaction succeeds, or every call reverts together
    end
```

To cancel several orders at once, the maker sends `Router.multicall([cancelOrder(a), cancelOrder(b), ...])`: each call above runs in turn as the maker, with its own unlock, and one failure reverts them all. A `withdrawClaims` call can follow in the same batch. Signed alternatives are `Hook.updatePriceWithSig` and `Router.cancelWithSig`; a relayer can submit the maker's signature. Signature checks precede the corresponding state change or cancellation unlock. Any uncaught revert rolls back the whole transaction, including transfers and bid settlements.

### Pool setup, liquidity providers, and withdrawals

The liquidity manager below is a compatible Uniswap v4 periphery contract, not ApoloSwap's order Router. Its precise user-facing methods depend on the chosen periphery; the PoolManager calls shown are the common execution path. Setup and withdrawals are separate transactions from order execution.

```mermaid
sequenceDiagram
    autonumber
    actor Operator as Pool initializer
    actor Admin as Protocol owner
    actor LP as Liquidity provider
    actor Holder as Claim holder
    participant LM as v4 liquidity manager
    participant Router
    participant Hook as ApoloSwap hook
    participant PM as PoolManager
    participant Native as NativeClaims
    participant Tokens as TokenClaims
    participant Vault as FeeVault
    actor Recipient

    Operator->>PM: initialize(key, sqrtPriceX96)
    PM->>Hook: beforeInitialize(...)
    Hook->>Hook: MultiAsset.initialize: require the dynamic-fee flag
    alt Pool holds the numeraire
        Hook->>Hook: Copy the deployment minimum order and bid cap to the pool
    else Pool without the numeraire
        Hook->>Hook: Require numeraire pools for both tokens, same tick spacing
        Hook->>Hook: Quote-side floor from currency1 decimals, no priority bids
    end
    Hook->>Hook: Reject an asset with no code, read its decimals and store its 0.0001-token floor
    Hook-->>PM: beforeInitialize selector
    PM-->>Operator: Initialized tick, Initialize event
    LP->>LM: Add funded liquidity in a chosen tick range
    LM->>PM: unlock(liquidity operation)
    PM->>LM: unlockCallback(data)
    LM->>PM: modifyLiquidity(key, params, hookData)
    PM->>Hook: beforeAddLiquidity(...)
    Hook-->>PM: beforeAddLiquidity selector
    PM-->>LM: Liquidity and fee deltas
    LM->>PM: Settle required token amounts
    LM-->>PM: Callback complete
    PM-->>LM: Unlock complete
    LM-->>LP: Position updated
    Note over LP,PM: Eligible positions accrue swap fees in PoolManager accounting.<br/>LPs collect through their chosen liquidity manager, no per-fill LP callback.

    Holder->>PM: approve(NativeClaims, claim ID 0, amount)
    PM-->>Holder: Claim allowance recorded
    Holder->>Native: redeem(recipient, amount)
    Native->>PM: unlock(redemption)
    PM->>Native: unlockCallback(data)
    Native->>PM: burn(holder, native claim ID 0, amount)
    Native->>PM: take(native ETH, recipient, amount)
    PM-->>Recipient: ETH payment
    Native-->>PM: Callback complete, NativeRedeemed event
    PM-->>Native: Unlock complete
    Native-->>Holder: Redemption complete

    Holder->>PM: approve(TokenClaims, currency claim ID, amount)
    PM-->>Holder: Claim allowance recorded
    Holder->>Tokens: redeem(currency, recipient, amount)
    Tokens->>PM: unlock(redemption)
    PM->>Tokens: unlockCallback(data)
    Tokens->>PM: burn(holder, currency claim ID, amount)
    Tokens->>PM: take(currency, recipient, amount)
    PM-->>Recipient: ERC-20 payment
    Tokens-->>PM: Callback complete, ClaimsRedeemed event
    PM-->>Tokens: Unlock complete
    Tokens-->>Holder: Redemption complete

    Holder->>PM: approve(Router, each claim ID, exact amount)
    PM-->>Holder: Claim allowances recorded
    Holder->>Router: withdrawClaims(currencies, amounts), up to 16 distinct currencies
    Router->>PM: unlock(withdrawal)
    PM->>Router: unlockCallback(data)
    Router->>PM: burn(holder, claim ID, amount) and take(currency, holder, amount), per currency
    PM-->>Holder: ERC-20 and ETH payments to the holder's own wallet
    Router-->>PM: Callback complete, ClaimWithdrawn events
    PM-->>Router: Unlock complete
    Router-->>Holder: Withdrawal complete

    Admin->>Vault: collect(currency, recipient)
    Vault->>Hook: owner()
    Hook-->>Vault: Current protocol owner
    Vault->>PM: unlock(fee collection)
    PM->>Vault: unlockCallback(data)
    Vault->>PM: Read and burn FeeVault's currency claims
    Vault->>PM: take(currency, recipient, amount)
    PM-->>Recipient: Collected fees
    Vault-->>PM: Callback complete, FeesCollected event
    PM-->>Vault: Unlock complete
    Vault-->>Admin: Collection complete
```

Native and ERC-20 redemption require a positive amount, a nonzero recipient and a claim allowance; a failed delivery (ETH rejected, or a token refusing the recipient) reverts the redemption and restores the claims and allowance, and the holder can redeem to another recipient. Fee collection only redeems FeeVault's balances and is restricted to the current hook owner. It cannot redeem maker escrow.

Sources: [Router](../src/Router.sol), [ApoloSwap](../src/ApoloSwap.sol), [AsyncMatching](../src/libraries/AsyncMatching.sol), [AsyncFiller](../src/libraries/AsyncFiller.sol), [NativeClaims](../src/NativeClaims.sol), [TokenClaims](../src/TokenClaims.sol), and [FeeVault](../src/FeeVault.sol).

