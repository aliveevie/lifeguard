import "dotenv/config";
import {
  createPublicClient,
  createWalletClient,
  http,
  parseAbiItem,
  type Address,
  type Hex,
  formatUnits,
} from "viem";
import { sepolia } from "viem/chains";
import { privateKeyToAccount } from "viem/accounts";
import deployments from "../../deployments/sepolia.json" with { type: "json" };
import { LIFEGUARD_ABI, REGISTRY_ABI, AAVE_POOL_ABI } from "./abi.js";

const RPC = process.env.SEPOLIA_RPC_URL ?? "https://ethereum-sepolia-rpc.publicnode.com";
const POLL_INTERVAL_MS = Number(process.env.POLL_INTERVAL_MS ?? 12_000);

const LIFEGUARD = deployments.contracts.Lifeguard as Address;
const REGISTRY = deployments.contracts.LifeguardRegistry as Address;
const AAVE_POOL = deployments.external.AavePool as Address;

const pkRaw = process.env.PRIVATE_KEY;
if (!pkRaw) {
  console.error("PRIVATE_KEY missing in env");
  process.exit(1);
}
const pk = (pkRaw.startsWith("0x") ? pkRaw : `0x${pkRaw}`) as Hex;
const account = privateKeyToAccount(pk);

const publicClient = createPublicClient({ chain: sepolia, transport: http(RPC) });
const walletClient = createWalletClient({ account, chain: sepolia, transport: http(RPC) });

const watched = new Set<Address>();

async function bootstrapRegistry() {
  console.log(`[watcher] keeper=${account.address}`);
  console.log(`[watcher] lifeguard=${LIFEGUARD} registry=${REGISTRY}`);

  const fromBlock = BigInt((deployments as any).deployBlock ?? 0);
  const registered = await publicClient.getLogs({
    address: REGISTRY,
    event: parseAbiItem("event UserRegistered(address indexed user)"),
    fromBlock,
    toBlock: "latest",
  });
  const deregistered = await publicClient.getLogs({
    address: REGISTRY,
    event: parseAbiItem("event UserDeregistered(address indexed user)"),
    fromBlock,
    toBlock: "latest",
  });
  for (const ev of registered) if (ev.args.user) watched.add(ev.args.user as Address);
  for (const ev of deregistered) if (ev.args.user) watched.delete(ev.args.user as Address);
  console.log(`[watcher] tracking ${watched.size} user(s)`);
}

publicClient.watchContractEvent({
  address: REGISTRY,
  abi: REGISTRY_ABI,
  eventName: "UserRegistered",
  onLogs: (logs) => {
    for (const l of logs) {
      const u = l.args.user as Address;
      watched.add(u);
      console.log(`[watcher] +register ${u}`);
    }
  },
});

publicClient.watchContractEvent({
  address: REGISTRY,
  abi: REGISTRY_ABI,
  eventName: "UserDeregistered",
  onLogs: (logs) => {
    for (const l of logs) {
      const u = l.args.user as Address;
      watched.delete(u);
      console.log(`[watcher] -deregister ${u}`);
    }
  },
});

async function evaluateUser(user: Address) {
  const [cfg, last, accountData, currentBlock] = await Promise.all([
    publicClient.readContract({ address: LIFEGUARD, abi: LIFEGUARD_ABI, functionName: "configs", args: [user] }),
    publicClient.readContract({ address: LIFEGUARD, abi: LIFEGUARD_ABI, functionName: "lastRescue", args: [user] }),
    publicClient.readContract({ address: AAVE_POOL, abi: AAVE_POOL_ABI, functionName: "getUserAccountData", args: [user] }),
    publicClient.getBlockNumber(),
  ]);

  const [triggerHF, targetHF, , , , active] = cfg as readonly [bigint, bigint, bigint, number, Address, boolean];
  if (!active) return;

  const [, , , , , hf] = accountData as readonly [bigint, bigint, bigint, bigint, bigint, bigint];
  const cooldown = 50n;
  const inCooldown = (last as bigint) !== 0n && currentBlock < (last as bigint) + cooldown;

  const hfFmt = hf === (1n << 256n) - 1n ? "∞" : formatUnits(hf, 18);
  console.log(`[eval] ${user} HF=${hfFmt} trig=${formatUnits(triggerHF, 18)} target=${formatUnits(targetHF, 18)} cooldown=${inCooldown}`);

  if (inCooldown) return;
  if (hf >= triggerHF) return;

  // Simulate first
  try {
    await publicClient.simulateContract({
      address: LIFEGUARD,
      abi: LIFEGUARD_ABI,
      functionName: "rescue",
      args: [user],
      account: account.address,
    });
  } catch (e: any) {
    console.log(`[eval] sim revert for ${user}: ${e?.shortMessage ?? e?.message ?? e}`);
    return;
  }

  console.log(`[rescue] firing for ${user}`);
  const hash = await walletClient.writeContract({
    address: LIFEGUARD,
    abi: LIFEGUARD_ABI,
    functionName: "rescue",
    args: [user],
  });
  console.log(`[rescue] tx=${hash}`);
  const rcpt = await publicClient.waitForTransactionReceipt({ hash });
  console.log(`[rescue] ${rcpt.status} block=${rcpt.blockNumber}`);
}

async function tick() {
  for (const u of watched) {
    try {
      await evaluateUser(u);
    } catch (e: any) {
      console.error(`[eval] error for ${u}:`, e?.shortMessage ?? e?.message ?? e);
    }
  }
}

await bootstrapRegistry();
console.log(`[watcher] poll every ${POLL_INTERVAL_MS}ms`);
setInterval(tick, POLL_INTERVAL_MS);
await tick();
