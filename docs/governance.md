# Governance

ApoloSwap has **no governance token** and no on-chain governance. No token has been issued, no governor
contract is deployed, and these docs describe no airdrop, points programme or token sale. Treat any token that
claims to be an ApoloSwap governance token as unofficial.

What can be governed is set by the contracts themselves, and most of it is fixed at deployment.

## What the hook owner can do

The hook has a single owner, with two-step `transferOwnership` / `acceptOwnership`. `FeeVault` has no owner
of its own: it reads the hook's `owner()` (through `IFeeOwner`), so the hook owner is the only account that
can call `FeeVault.collect`. The owner can only:

* **Collect fees.** Trade fees, pool-fill fees, the protocol half of each dynamic fee, settled priority bids and
  the Router's MEV tax accrue to `FeeVault` as PoolManager claims. The owner collects them.
* **Sweep stranded balances.** `sweep` returns tokens sent to the hook by mistake. Order escrow lives in
  PoolManager claims, not in the hook's own balance, so a sweep cannot take makers' escrow.
* **Transfer ownership.**

## What no one can change

* **Pools.** Anyone can open a USDC pool on the hook. The owner cannot open, close or configure pools.
* **Minimums and caps.** The minimum order (`minOrder`), the $0.10 priority-bid cap (`priorityFeeCap`) and the
  0.0001-token asset floor (`assetPrecision` = 4) are immutable.
* **The Router.** The hook trusts one immutable `router`, fixed at deployment.
* **The MEV tax.** `MEV_TAX_GAS` is immutable on the Router.
* **Fees.** The 0.02% trade fee, the 0.02% LP and 0.01% protocol pool-fill fees and the dynamic fee are in the
  code; there is no fee switch.

Changing any of these needs a new deployment. Orders on the old hook stay there until they are filled,
cancelled or claimed.

## Signatures

Makers sign EIP-712 messages for relayed actions (`SetExecutor`, `UpdatePrice`, `CancelOrder` and Permit2
order witnesses). The hook's domain name is `ApoloSwap` and the Router's is `ApoloSwap Router`, both version
`1`: these strings are part of the deployed contracts and must match for signatures to verify.

## Security

Report security issues through the [ApoloSwap GitHub organisation](https://github.com/ApoloswapLabs).
