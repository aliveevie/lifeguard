export const LIFEGUARD_ABI = [
  {
    type: "function",
    name: "rescue",
    stateMutability: "nonpayable",
    inputs: [{ name: "user", type: "address" }],
    outputs: [],
  },
  {
    type: "function",
    name: "configs",
    stateMutability: "view",
    inputs: [{ name: "user", type: "address" }],
    outputs: [
      { name: "triggerHF", type: "uint256" },
      { name: "targetHF", type: "uint256" },
      { name: "maxTipBps", type: "uint256" },
      { name: "mode", type: "uint8" },
      { name: "collateralAsset", type: "address" },
      { name: "active", type: "bool" },
    ],
  },
  {
    type: "function",
    name: "lastRescue",
    stateMutability: "view",
    inputs: [{ name: "user", type: "address" }],
    outputs: [{ type: "uint256" }],
  },
  {
    type: "function",
    name: "previewRepayAmount",
    stateMutability: "view",
    inputs: [{ name: "user", type: "address" }],
    outputs: [{ type: "uint256" }],
  },
  {
    type: "function",
    name: "COOLDOWN_BLOCKS",
    stateMutability: "view",
    inputs: [],
    outputs: [{ type: "uint256" }],
  },
  {
    type: "event",
    name: "Rescued",
    inputs: [
      { name: "user", type: "address", indexed: true },
      { name: "keeper", type: "address", indexed: true },
      { name: "repayAmountUsdc", type: "uint256" },
      { name: "newHealthFactor", type: "uint256" },
      { name: "tip", type: "uint256" },
    ],
  },
] as const;

export const REGISTRY_ABI = [
  {
    type: "event",
    name: "UserRegistered",
    inputs: [{ name: "user", type: "address", indexed: true }],
  },
  {
    type: "event",
    name: "UserDeregistered",
    inputs: [{ name: "user", type: "address", indexed: true }],
  },
] as const;

export const AAVE_POOL_ABI = [
  {
    type: "function",
    name: "getUserAccountData",
    stateMutability: "view",
    inputs: [{ name: "user", type: "address" }],
    outputs: [
      { name: "totalCollateralBase", type: "uint256" },
      { name: "totalDebtBase", type: "uint256" },
      { name: "availableBorrowsBase", type: "uint256" },
      { name: "currentLiquidationThreshold", type: "uint256" },
      { name: "ltv", type: "uint256" },
      { name: "healthFactor", type: "uint256" },
    ],
  },
] as const;
