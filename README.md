# Liquidation Lifeguard

Non-custodial Aave V3 rescue protocol on Ethereum Sepolia.

## Layout

- `src/` — Solidity contracts (`Lifeguard.sol`, `FlashRouter.sol`, `LifeguardRegistry.sol`)
- `test/` — Foundry test suite (16 tests, all green) with mock Aave pool/oracle
- `script/Deploy.s.sol` — Sepolia deployment using Aave's `PoolAddressesProvider`
- `deployments/sepolia.json` — live contract addresses
- `frontend/` — Vite + React + wagmi/viem dApp
- `watcher/` — TypeScript keeper that polls registered users and fires `rescue()`

## Live Sepolia deployment

| Contract | Address |
|---|---|
| Lifeguard | `0xE0d4d35ac781113D798dC88B342E9Dc2579cFFd6` |
| LifeguardRegistry | `0xf5B91EA6E00717eb3f152bd8A794CB91F1549Cd4` |
| FlashRouter | `0x577fFaD41583d1a1fc9790C1e33bc02109b536b4` |

Aave V3 Sepolia pool: `0x6Ae43d3271ff6888e7Fc43Fd7321a503ff738951`
USDC (Aave faucet): `0x94a9D9AC8a22534E3FaCa9F4e7F2E2cf85d5E4C8`

## Quick start

```bash
# contracts
forge test                                     # 16 tests
source .env && PRIVATE_KEY=0x$PRIVATE_KEY \
  forge script script/Deploy.s.sol:Deploy --rpc-url $SEPOLIA_RPC_URL --broadcast

# frontend
cd frontend && npm install && npm run dev      # http://localhost:5173

# watcher
cd watcher && npm install && npm start
```

## End-to-end flow

1. User opens the frontend, connects an EOA on Sepolia, sees their Aave position.
2. User approves USDC, deposits a reserve into Lifeguard, arms a config (e.g. trigger 1.10, target 1.20, tip 50 bps).
3. The watcher (or any keeper) polls `getUserAccountData`. When HF dips below `triggerHF` and cooldown has elapsed, it simulates `rescue(user)` and sends the tx.
4. `rescue()` repays USDC debt from the user's reserve via `IPool.repay`, re-checks HF passes `targetHF` (or reverts atomically), pays the keeper a capped tip, stamps `lastRescue[user]`.
5. Subsequent rescues for the same user are blocked for `COOLDOWN_BLOCKS` (50).

## Notes

- `via_ir = true` in `foundry.toml` due to FlashRouter's stack depth.
- The watcher only depends on registry events for discovery; the rescue logic itself does not require a privileged keeper.
- `FlashRouter._aTokenOf` is a stub for the Sepolia demo. Production wires it through `IPool.getReserveData(asset).aTokenAddress`.
