import { useMemo, useState } from "react";
import {
  useAccount,
  useChainId,
  useConnect,
  useDisconnect,
  useReadContract,
  useReadContracts,
  useSwitchChain,
  useWaitForTransactionReceipt,
  useWriteContract,
} from "wagmi";
import { formatUnits, parseUnits } from "viem";
import { ADDRESSES, AAVE_POOL_ABI, ERC20_ABI, LIFEGUARD_ABI, SEPOLIA_CHAIN_ID } from "./contracts";
import "./App.css";

const HF_DECIMALS = 18;
const USDC_DECIMALS = 6;

function HfBadge({ hf }: { hf: bigint }) {
  if (hf === (1n << 256n) - 1n) return <span className="hf hf-good">∞</span>;
  const v = Number(formatUnits(hf, HF_DECIMALS));
  const cls = v >= 1.2 ? "hf-good" : v >= 1.05 ? "hf-warn" : "hf-bad";
  return <span className={`hf ${cls}`}>{v.toFixed(3)}</span>;
}

function ConnectBar() {
  const { address, isConnected } = useAccount();
  const { connect, connectors, status, error } = useConnect();
  const { disconnect } = useDisconnect();
  const chainId = useChainId();
  const { switchChain } = useSwitchChain();

  if (!isConnected) {
    return (
      <div className="card">
        <h2>Connect</h2>
        {connectors.map((c) => (
          <button key={c.uid} onClick={() => connect({ connector: c })} disabled={status === "pending"}>
            {c.name} {status === "pending" && "..."}
          </button>
        ))}
        {error && <p className="err">{error.message}</p>}
      </div>
    );
  }

  return (
    <div className="card row">
      <div>
        <code>{address}</code>{" "}
        {chainId !== SEPOLIA_CHAIN_ID ? (
          <button onClick={() => switchChain({ chainId: SEPOLIA_CHAIN_ID })}>Switch to Sepolia</button>
        ) : (
          <span className="ok">Sepolia ✓</span>
        )}
      </div>
      <button onClick={() => disconnect()}>Disconnect</button>
    </div>
  );
}

function PositionPanel() {
  const { address } = useAccount();
  const { data, isLoading, refetch } = useReadContract({
    address: ADDRESSES.AavePool,
    abi: AAVE_POOL_ABI,
    functionName: "getUserAccountData",
    args: address ? [address] : undefined,
    query: { enabled: !!address, refetchInterval: 12_000 },
  });

  if (!address) return null;
  if (isLoading || !data) return <div className="card">Loading Aave position…</div>;

  const [collateral, debt, , liqThr, ltv, hf] = data as readonly [bigint, bigint, bigint, bigint, bigint, bigint];

  return (
    <div className="card">
      <div className="row between">
        <h2>Aave V3 Position</h2>
        <button onClick={() => refetch()}>Refresh</button>
      </div>
      <div className="grid">
        <div><label>Total Collateral</label><div>${formatUnits(collateral, 8)}</div></div>
        <div><label>Total Debt</label><div>${formatUnits(debt, 8)}</div></div>
        <div><label>Liq. Threshold</label><div>{(Number(liqThr) / 100).toFixed(2)}%</div></div>
        <div><label>LTV</label><div>{(Number(ltv) / 100).toFixed(2)}%</div></div>
        <div><label>Health Factor</label><div><HfBadge hf={hf} /></div></div>
      </div>
      {debt === 0n && <p className="dim">No debt — Lifeguard has nothing to rescue. Borrow USDC on Aave Sepolia first.</p>}
    </div>
  );
}

function ConfigPanel() {
  const { address } = useAccount();
  const [trigger, setTrigger] = useState("1.10");
  const [target, setTarget] = useState("1.20");
  const [tipBps, setTipBps] = useState("50");
  const [mode, setMode] = useState<0 | 1>(0);

  const { data: cfg, refetch: refetchCfg } = useReadContract({
    address: ADDRESSES.Lifeguard,
    abi: LIFEGUARD_ABI,
    functionName: "configs",
    args: address ? [address] : undefined,
    query: { enabled: !!address, refetchInterval: 12_000 },
  });

  const { writeContract, data: hash, isPending, error } = useWriteContract();
  const { isLoading: confirming, isSuccess } = useWaitForTransactionReceipt({ hash });

  if (isSuccess) refetchCfg();

  const onArm = () => {
    if (!address) return;
    try {
      const triggerHF = parseUnits(trigger, HF_DECIMALS);
      const targetHF = parseUnits(target, HF_DECIMALS);
      const maxTipBps = BigInt(tipBps);
      writeContract({
        address: ADDRESSES.Lifeguard,
        abi: LIFEGUARD_ABI,
        functionName: "register",
        args: [
          {
            triggerHF,
            targetHF,
            maxTipBps,
            mode,
            collateralAsset: "0x0000000000000000000000000000000000000000",
            active: true,
          },
        ],
      });
    } catch (e) {
      console.error(e);
    }
  };

  const onDisarm = () =>
    writeContract({ address: ADDRESSES.Lifeguard, abi: LIFEGUARD_ABI, functionName: "deactivate" });

  const isArmed = cfg ? (cfg as readonly unknown[])[5] === true : false;

  return (
    <div className="card">
      <h2>Lifeguard Config {isArmed && <span className="ok">ARMED</span>}</h2>
      <div className="grid">
        <label>
          Trigger HF (rescue fires below)
          <input value={trigger} onChange={(e) => setTrigger(e.target.value)} />
        </label>
        <label>
          Target HF (must restore above)
          <input value={target} onChange={(e) => setTarget(e.target.value)} />
        </label>
        <label>
          Max keeper tip (bps, ≤200)
          <input value={tipBps} onChange={(e) => setTipBps(e.target.value)} />
        </label>
        <label>
          Mode
          <select value={mode} onChange={(e) => setMode(Number(e.target.value) as 0 | 1)}>
            <option value={0}>RESERVE_ONLY</option>
            <option value={1}>FLASH_LOAN_FALLBACK</option>
          </select>
        </label>
      </div>
      <div className="row">
        <button onClick={onArm} disabled={isPending || confirming}>
          {isPending || confirming ? "Submitting…" : isArmed ? "Update config" : "Arm"}
        </button>
        {isArmed && (
          <button onClick={onDisarm} disabled={isPending || confirming}>
            Disarm
          </button>
        )}
      </div>
      {error && <p className="err">{error.message}</p>}
    </div>
  );
}

function ReservePanel() {
  const { address } = useAccount();
  const [amount, setAmount] = useState("100");

  const { data, refetch } = useReadContracts({
    contracts: address
      ? [
          { address: ADDRESSES.Lifeguard, abi: LIFEGUARD_ABI, functionName: "reserves", args: [address] },
          { address: ADDRESSES.USDC, abi: ERC20_ABI, functionName: "balanceOf", args: [address] },
          { address: ADDRESSES.USDC, abi: ERC20_ABI, functionName: "allowance", args: [address, ADDRESSES.Lifeguard] },
          { address: ADDRESSES.Lifeguard, abi: LIFEGUARD_ABI, functionName: "previewRepayAmount", args: [address] },
        ]
      : [],
    query: { enabled: !!address, refetchInterval: 12_000 },
  });

  const reserve = (data?.[0]?.result as bigint) ?? 0n;
  const usdcBal = (data?.[1]?.result as bigint) ?? 0n;
  const allowance = (data?.[2]?.result as bigint) ?? 0n;
  const preview = (data?.[3]?.result as bigint) ?? 0n;

  const { writeContract, data: hash, isPending, error } = useWriteContract();
  const { isLoading: confirming, isSuccess } = useWaitForTransactionReceipt({ hash });
  if (isSuccess) refetch();

  const amountWei = useMemo(() => {
    try {
      return parseUnits(amount || "0", USDC_DECIMALS);
    } catch {
      return 0n;
    }
  }, [amount]);

  const needsApprove = amountWei > allowance;

  const onApprove = () =>
    writeContract({
      address: ADDRESSES.USDC,
      abi: ERC20_ABI,
      functionName: "approve",
      args: [ADDRESSES.Lifeguard, amountWei],
    });

  const onDeposit = () =>
    writeContract({
      address: ADDRESSES.Lifeguard,
      abi: LIFEGUARD_ABI,
      functionName: "depositReserve",
      args: [amountWei],
    });

  const onWithdraw = () =>
    writeContract({
      address: ADDRESSES.Lifeguard,
      abi: LIFEGUARD_ABI,
      functionName: "withdrawReserve",
      args: [amountWei],
    });

  return (
    <div className="card">
      <h2>USDC Reserve</h2>
      <div className="grid">
        <div><label>Wallet USDC</label><div>{formatUnits(usdcBal, USDC_DECIMALS)}</div></div>
        <div><label>Reserve in Lifeguard</label><div>{formatUnits(reserve, USDC_DECIMALS)}</div></div>
        <div>
          <label>Repay needed now (preview)</label>
          <div>{preview === 0n ? "—" : `${formatUnits(preview, USDC_DECIMALS)} USDC`}</div>
        </div>
      </div>
      <label>
        Amount (USDC)
        <input value={amount} onChange={(e) => setAmount(e.target.value)} />
      </label>
      <div className="row">
        {needsApprove ? (
          <button onClick={onApprove} disabled={isPending || confirming}>
            {isPending || confirming ? "Submitting…" : "Approve USDC"}
          </button>
        ) : (
          <button onClick={onDeposit} disabled={isPending || confirming}>
            Deposit
          </button>
        )}
        <button onClick={onWithdraw} disabled={isPending || confirming}>
          Withdraw
        </button>
      </div>
      {error && <p className="err">{error.message}</p>}
    </div>
  );
}

function StatusPanel() {
  const { address } = useAccount();
  const { data: lastRescue } = useReadContract({
    address: ADDRESSES.Lifeguard,
    abi: LIFEGUARD_ABI,
    functionName: "lastRescue",
    args: address ? [address] : undefined,
    query: { enabled: !!address, refetchInterval: 12_000 },
  });
  const { data: cooldown } = useReadContract({
    address: ADDRESSES.Lifeguard,
    abi: LIFEGUARD_ABI,
    functionName: "COOLDOWN_BLOCKS",
  });

  return (
    <div className="card">
      <h2>Status</h2>
      <div className="grid">
        <div><label>Last rescue (block)</label><div>{lastRescue ? (lastRescue as bigint).toString() : "—"}</div></div>
        <div><label>Cooldown (blocks)</label><div>{cooldown ? (cooldown as bigint).toString() : "—"}</div></div>
      </div>
    </div>
  );
}

export default function App() {
  return (
    <div className="container">
      <header>
        <h1>🌊 Liquidation Lifeguard</h1>
        <p className="dim">
          Non-custodial Aave V3 rescue · Sepolia ·{" "}
          <code>{ADDRESSES.Lifeguard.slice(0, 8)}…{ADDRESSES.Lifeguard.slice(-6)}</code>
        </p>
      </header>
      <ConnectBar />
      <PositionPanel />
      <ConfigPanel />
      <ReservePanel />
      <StatusPanel />
    </div>
  );
}
