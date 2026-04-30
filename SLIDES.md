---
marp: true
theme: default
paginate: true
---

# Liquidation Lifeguard

A non-custodial on-chain guardian that monitors DeFi loan health factors and autonomously executes pre-emptive rescues to prevent liquidation losses.

Ethereum Sepolia · Aave V3

---

## The Problem

When a borrower's health factor on Aave V3 drops below `1.0`, liquidators repay a portion of debt in exchange for collateral plus a 5–10% bonus.

That bonus is paid out of the borrower's collateral — a direct, irreversible loss.

Existing mitigations are inadequate:

- Manual monitoring fails during sleep, outages, and price cascades
- Static over-collateralization wastes capital and still fails under volatility
- Off-chain alerts require manual response
- Custodial bots require surrendering private keys

---

## Design Principles

1. **Non-custodial.** User retains the lending position. Lifeguard holds only a withdrawable rescue reserve.
2. **Permissionless keepers.** Anyone can trigger a rescue. No privileged operator.
3. **Atomic execution.** Position is restored above threshold or the transaction reverts.
4. **Hysteresis-protected triggering.** Two-band thresholds plus a cooldown prevent oscillation and grinding.
5. **Capital-efficient fallback.** Optional flash-loan rescue path for users with insufficient reserves.

---

## System Architecture

```
USER WALLET (EOA)
   │ register() / depositReserve()
   ▼
LIFEGUARD VAULT  ──────────► AAVE V3 POOL
   │                          getUserAccountData / repay
   │
   └──► FLASH ROUTER ───────► AAVE V3 (flashLoanSimple)
                              UNISWAP V3 (collateral → USDC)
   ▲
   │ polls registered users
WATCHER (off-chain, optional)
```

The watcher is non-privileged. The contract logic is self-contained — a user could manually trigger their own rescue with the same code path.

---

## Core Contracts

| Contract | Role |
|---|---|
| `Lifeguard.sol` | Per-user config, USDC reserve, public `rescue()` entrypoint |
| `FlashRouter.sol` | Flash-loan path for users with insufficient reserve |
| `LifeguardRegistry.sol` | Event-only directory for keeper discovery |

State per user:

```solidity
struct RescueConfig {
    uint256 triggerHF;       // 1.10e18 — rescue allowed below
    uint256 targetHF;        // 1.20e18 — must restore above
    uint256 maxTipBps;       // 50 — cap on keeper compensation
    RescueMode mode;         // RESERVE_ONLY | FLASH_LOAN_FALLBACK
    address collateralAsset;
    bool active;
}
```

---

## Rescue Logic

```solidity
function rescue(address user) external {
    RescueConfig memory cfg = configs[user];
    require(cfg.active);
    require(block.number >= lastRescue[user] + COOLDOWN_BLOCKS);

    (uint256 collat, uint256 debt, , uint256 liqThr, , uint256 hf)
        = AAVE_POOL.getUserAccountData(user);
    require(hf < cfg.triggerHF);

    uint256 repay = computeRepay(collat, debt, liqThr, cfg.targetHF);
    AAVE_POOL.repay(USDC, repay, 2, user);

    (, , , , , uint256 newHf) = AAVE_POOL.getUserAccountData(user);
    require(newHf >= cfg.targetHF);

    payTip(msg.sender, repay * cfg.maxTipBps / 10_000);
    lastRescue[user] = block.number;
}
```

---

## Closed-Form Repayment

Aave reports collateral and debt in 8-decimal USD base units; `liquidationThreshold` is in basis points; HF is 1e18-scaled.

For target HF `T`:

```
HF = (collateral · liqThreshold · 1e18) / (debt · 10000)

debt_max  = (collateral · liqThreshold · 1e18) / (T · 10000)
deltaBase = totalDebtBase − debt_max
repayUSDC = deltaBase · 1e6 / oracle.getAssetPrice(USDC)
```

The function reverts if the post-repay HF does not strictly exceed `targetHF`. No partial state change.

---

## Hysteresis & Cooldown

A naive `rescue when HF < threshold` design has two failure modes:

- **Oscillation** — a position rescued to HF = 1.20 may drop back below trigger as oracle prices update, causing repeated rescues that bleed the reserve.
- **Keeper grinding** — adversarial keepers fire on every micro-fluctuation to extract tips.

Mitigation:

| Mechanism | Constraint |
|---|---|
| Trigger band | Rescue may fire only below `triggerHF` |
| Target band | Rescue must restore strictly above `targetHF` |
| Cooldown | Minimum `COOLDOWN_BLOCKS = 50` between rescues per user |
| Tip ceiling | `maxTipBps ≤ 200` (2% absolute, 50 bps default) |

---

## Threat Model

| Threat | Mitigation |
|---|---|
| Oracle manipulation | Aave's own oracle is the source of truth; Lifeguard adds no new oracle surface |
| Keeper griefing | Cooldown + bps tip ceiling cap per-window extraction |
| Flash-loan reentrancy | `executeOperation` verifies `msg.sender == AAVE_POOL` and `initiator == self` |
| Reserve front-running | Withdrawal permitted at any time by design; empty reserve causes harmless revert |
| Swap slippage | Uniswap V3 `amountOutMinimum` enforced at 1% default |
| Unrecoverable position | Atomic revert if post-rescue HF < target — user is no worse off |
| Stale config | `register` is idempotent; `MIN_TRIGGER_HF` floor prevents unsafe thresholds |

---

## Test Coverage

16 Foundry tests, all passing.

```
test_register_setsConfig                          PASS
test_register_revertsBelowMinTrigger              PASS
test_register_revertsTargetNotAboveTrigger        PASS
test_register_revertsTargetAboveMax               PASS
test_register_revertsTipTooHigh                   PASS
test_depositAndWithdrawReserve                    PASS
test_withdraw_revertsOnInsufficient               PASS
test_rescue_restoresHealth                        PASS
test_rescue_revertsWhenHealthy                    PASS
test_rescue_revertsInCooldown                     PASS
test_rescue_revertsInsufficientReserve            PASS
test_rescue_revertsNotActive                      PASS
test_rescue_tipCappedByBps                        PASS
test_hysteresis_secondRescueAfterCooldown         PASS
test_deactivate_blocksRescue                      PASS
test_reserveMonotonicityAfterRescue               PASS
```

---

## Sepolia Deployment

| Contract | Address |
|---|---|
| Lifeguard | `0xE0d4d35ac781113D798dC88B342E9Dc2579cFFd6` |
| LifeguardRegistry | `0xf5B91EA6E00717eb3f152bd8A794CB91F1549Cd4` |
| FlashRouter | `0x577fFaD41583d1a1fc9790C1e33bc02109b536b4` |

External integrations (resolved from Aave `PoolAddressesProvider`):

- Aave V3 Pool — `0x6Ae43d3271ff6888e7Fc43Fd7321a503ff738951`
- Aave Oracle — `0x2da88497588bf89281816106C7259e31AF45a663`
- USDC — `0x94a9D9AC8a22534E3FaCa9F4e7F2E2cf85d5E4C8`
- Uniswap V3 SwapRouter02 — `0x3bFA4769FB09eefC5a80d6E87c3B9C650f7Ae48E`

---

## Off-Chain Watcher

TypeScript service using `viem`. Stateless beyond an in-memory user set.

1. Indexes `UserRegistered` / `UserDeregistered` events from the registry
2. Polls `getUserAccountData` for each tracked user every block window
3. For any user with `HF < triggerHF` and cooldown elapsed, simulates `rescue` via `eth_call`
4. Submits the transaction if simulation succeeds and tip exceeds gas

Multiple watchers can run in parallel. The first to land a successful `rescue` wins the tip; the rest revert harmlessly on the cooldown check.

---

## Frontend

Single-page application (Vite, React, wagmi, viem).

- Connect wallet, switch to Sepolia
- Read live Aave V3 position: collateral, debt, liquidation threshold, HF
- Configure trigger / target / tip / mode
- Approve USDC, deposit and withdraw the rescue reserve
- Arm and disarm Lifeguard
- Status panel: last rescue block, cooldown, repay-amount preview

All state-changing actions are explicit user-signed transactions. No server-side state.

---

## End-to-End Flow

1. User opens the dApp, connects an EOA, sees their Aave position
2. User approves USDC, deposits a reserve, arms a config
3. Watcher detects HF drop below `triggerHF`, simulates `rescue(user)`, submits transaction
4. `Lifeguard` repays USDC debt via `IPool.repay`, re-reads HF, validates ≥ `targetHF`
5. Keeper receives capped tip; `lastRescue[user]` is stamped
6. Further rescues blocked for `COOLDOWN_BLOCKS = 50`

Verified on Sepolia: `register` → `previewRepayAmount` → `rescue` (reverts `PositionHealthy()` as expected for a zero-debt account) → `deactivate`.

---

## Roadmap

- Multi-protocol support: Compound V3, Morpho Blue, Spark, Radiant
- Cross-collateral reserves with on-the-fly swaps inside the rescue path
- Communal insurance pool funded by a fee on each rescue
- MEV-protected submission via Flashbots Protect or MEV-Share
- EIP-7702 single-transaction onboarding (register, approve, deposit)

---

## Glossary

- **Health Factor** — `(collateral × liquidationThreshold) / debt`. `HF < 1.0` is liquidatable.
- **Liquidation Threshold** — per-asset Aave parameter; the LTV at which a position becomes liquidatable.
- **Reserve** — user-deposited USDC held by Lifeguard, used to repay debt during a rescue.
- **Rescue** — atomic on-chain transaction that brings HF from below `triggerHF` to above `targetHF`.
- **Hysteresis** — separation between trigger and target thresholds, preventing oscillation.
- **Cooldown** — minimum block spacing between consecutive rescues per user.
- **Keeper** — any address that calls `rescue(user)` and earns the tip.
