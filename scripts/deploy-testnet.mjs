// Déploiement complet sur un TESTNET : jetons de test (« Test USDT (Zedex) », « Test USDC (Zedex) », 6 décimales,
// robinet public limité) puis ZedexVaultFactory. Écrit deployments/<réseau>.json (adresses, hash des transactions,
// hash du code d'init du coffre). Aucun mainnet : le script refuse tout autre réseau que Nile et Celo Sepolia.
//
//   npm run build
//   DEPLOYER_PRIVATE_KEY=<clé jetable de testnet> node scripts/deploy-testnet.mjs tron-nile              (simulation)
//   DEPLOYER_PRIVATE_KEY=<clé jetable de testnet> node scripts/deploy-testnet.mjs tron-nile --broadcast
//   DEPLOYER_PRIVATE_KEY=<clé jetable de testnet> node scripts/deploy-testnet.mjs celo-sepolia --broadcast
//
// Variables facultatives : TRON_FULL_HOST (défaut https://nile.trongrid.io), TRON_API_KEY, CELO_RPC_URL,
// ONLY_FACTORY=yes (réutilise les jetons déjà inscrits dans deployments/<réseau>.json), TOKEN_FEE_LIMIT_TRX, FACTORY_FEE_LIMIT_TRX.
// La clé du déployeur n'a AUCUN pouvoir sur la fabrique ensuite. La clé n'est jamais affichée.
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { concat, encodeAbiParameters, getAddress, keccak256, parseAbiParameters, createPublicClient, createWalletClient, http } from "viem";
import { privateKeyToAccount, sign } from "viem/accounts";
import { celoSepolia } from "viem/chains";

const net = process.argv[2];
const broadcast = process.argv.includes("--broadcast");
if (!["tron-nile", "celo-sepolia"].includes(net)) {
  console.error("Usage : node scripts/deploy-testnet.mjs tron-nile|celo-sepolia [--broadcast]  (testnets seulement)");
  process.exit(1);
}
const art = (path, name) => JSON.parse(readFileSync(`artifacts/${path}/${name}.json`, "utf8"));
const token = art("src/test-tokens/ZedexTestToken.sol", "ZedexTestToken");
const factory = art("src/vault/ZedexVaultFactory.sol", "ZedexVaultFactory");
const vault = art("src/vault/ZedexVault.sol", "ZedexVault");
const initCodeHash = keccak256(vault.bytecode);

const pk = process.env.DEPLOYER_PRIVATE_KEY ?? "";
if (!/^(0x)?[0-9a-fA-F]{64}$/.test(pk)) throw new Error("DEPLOYER_PRIVATE_KEY (64 hex, clé jetable de testnet) requise");
const privateKey = pk.startsWith("0x") ? pk : `0x${pk}`;
const account = privateKeyToAccount(privateKey);

mkdirSync("deployments", { recursive: true });
const file = `deployments/${net}.json`;
const record = existsSync(file) ? JSON.parse(readFileSync(file, "utf8")) : {};
const save = () => writeFileSync(file, JSON.stringify(record, null, 2) + "\n");
const TOKENS = [
  ["USDT", "Test USDT (Zedex)", "tUSDT"],
  ["USDC", "Test USDC (Zedex)", "tUSDC"],
];

// ───────────────────────── TRON ─────────────────────────
const B58 = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";
const sha256 = (b) => createHash("sha256").update(b).digest();
function toBase58(bytes) {
  let n = BigInt(`0x${Buffer.from(bytes).toString("hex") || "0"}`);
  let out = "";
  while (n > 0n) {
    out = B58[Number(n % 58n)] + out;
    n /= 58n;
  }
  for (const b of bytes) {
    if (b !== 0) break;
    out = `1${out}`;
  }
  return out;
}
const hex21ToTron = (hex) => {
  const p = Buffer.from(hex, "hex");
  return toBase58(Buffer.concat([p, sha256(sha256(p)).subarray(0, 4)]));
};
const tronHexToEvm = (hex21) => getAddress(`0x${hex21.slice(2)}`);

async function runTron() {
  const host = (process.env.TRON_FULL_HOST ?? "https://nile.trongrid.io").replace(/\/$/, "");
  if (!/nile/.test(host)) throw new Error("Seul Nile est accepté par ce script");
  const headers = { "content-type": "application/json", ...(process.env.TRON_API_KEY ? { "TRON-PRO-API-KEY": process.env.TRON_API_KEY } : {}) };
  const post = async (path, body) => {
    const r = await fetch(`${host}${path}`, { method: "POST", headers, body: JSON.stringify(body) });
    if (!r.ok) throw new Error(`${path} -> HTTP ${r.status}`);
    return r.json();
  };
  const ownerHex = `41${account.address.slice(2).toLowerCase()}`;
  console.log(`Réseau   : TRON Nile (${host})\nDéployeur: ${hex21ToTron(ownerHex)}`);
  const acc = await post("/wallet/getaccount", { address: ownerHex, visible: false });
  console.log(`Solde    : ${(acc.balance ?? 0) / 1e6} TRX`);
  record.network = "TRON Nile";
  record.deployer = hex21ToTron(ownerHex);
  record.explorer = "https://nile.tronscan.org";

  async function deploy(name, artifact, parameter, feeLimitTrx) {
    const tx = await post("/wallet/deploycontract", {
      owner_address: ownerHex,
      abi: JSON.stringify(artifact.abi),
      bytecode: artifact.bytecode.replace(/^0x/, ""),
      parameter,
      name,
      fee_limit: Math.round(feeLimitTrx * 1e6),
      call_value: 0,
      consume_user_resource_percent: 0,
      origin_energy_limit: 10_000_000,
      visible: false,
    });
    if (!tx.txID) throw new Error(`${name} : transaction refusée ${JSON.stringify(tx)}`);
    const sig = await sign({ hash: `0x${tx.txID}`, privateKey, to: "object" });
    const signature = concat([sig.r, sig.s, sig.yParity === 0 ? "0x00" : "0x01"]).slice(2);
    const res = await post("/wallet/broadcasttransaction", { ...tx, signature: [signature] });
    if (!res.result) throw new Error(`${name} : diffusion refusée ${JSON.stringify(res)}`);
    let info = {};
    for (let i = 0; i < 60; i++) {
      await new Promise((r) => setTimeout(r, 3000));
      info = await post("/wallet/gettransactioninfobyid", { value: tx.txID });
      if (info.id) break;
    }
    if (info.receipt?.result !== "SUCCESS") throw new Error(`${name} : non confirmé ${JSON.stringify(info.receipt ?? info)}`);
    const address = hex21ToTron(info.contract_address);
    console.log(`${name.padEnd(18)} ${address}  tx ${tx.txID}  (${(info.fee ?? 0) / 1e6} TRX)`);
    return { address, hex: info.contract_address, txHash: tx.txID, feeTrx: (info.fee ?? 0) / 1e6 };
  }

  record.tokens ??= {};
  if (process.env.ONLY_FACTORY !== "yes") {
    for (const [sym, name, symbol] of TOKENS) {
      if (record.tokens[sym]) continue;
      const param = encodeAbiParameters(parseAbiParameters("string, string"), [name, symbol]).slice(2);
      record.tokens[sym] = { name, symbol, decimals: 6, ...(await deploy(`Test${sym}`, token, param, Number(process.env.TOKEN_FEE_LIMIT_TRX ?? 400))) };
      save();
    }
  }
  const tokens20 = Object.values(record.tokens).map((t) => tronHexToEvm(t.hex));
  const param = encodeAbiParameters(parseAbiParameters("bytes1, address[]"), ["0x41", tokens20]).slice(2);
  record.factory = { ...(await deploy("ZedexVaultFactory", factory, param, Number(process.env.FACTORY_FEE_LIMIT_TRX ?? 900))), create2Prefix: "0x41", initCodeHash };
  save();
  const call = (sel) => post("/wallet/triggerconstantcontract", { owner_address: ownerHex, contract_address: record.factory.hex, function_selector: sel, parameter: "", visible: false });
  const h = `0x${(await call("VAULT_INIT_CODE_HASH()")).constant_result?.[0]}`;
  console.log(`VAULT_INIT_CODE_HASH on-chain ${h === initCodeHash ? "identique" : "DIFFERENT"} : ${h}`);
  if (h !== initCodeHash) throw new Error("Hash du code d'init différent : ne pas utiliser cette fabrique");
}

// ───────────────────────── Celo Sepolia ─────────────────────────
async function runCelo() {
  const transport = http(process.env.CELO_RPC_URL ?? "https://forno.celo-sepolia.celo-testnet.org");
  const pub = createPublicClient({ chain: celoSepolia, transport });
  const wallet = createWalletClient({ account, chain: celoSepolia, transport });
  console.log(`Réseau   : Celo Sepolia (chainId ${celoSepolia.id})\nDéployeur: ${account.address}`);
  console.log(`Solde    : ${Number(await pub.getBalance({ address: account.address })) / 1e18} CELO`);
  record.network = "Celo Sepolia";
  record.chainId = celoSepolia.id;
  record.deployer = account.address;
  record.explorer = "https://celo-sepolia.blockscout.com";

  async function deploy(name, artifact, args) {
    const hash = await wallet.deployContract({ abi: artifact.abi, bytecode: artifact.bytecode, args });
    const rc = await pub.waitForTransactionReceipt({ hash });
    if (rc.status !== "success") throw new Error(`${name} : échec ${hash}`);
    console.log(`${name.padEnd(18)} ${rc.contractAddress}  tx ${hash}  (gaz ${rc.gasUsed})`);
    return { address: rc.contractAddress, txHash: hash, block: Number(rc.blockNumber) };
  }
  record.tokens ??= {};
  if (process.env.ONLY_FACTORY !== "yes") {
    for (const [sym, name, symbol] of TOKENS) {
      if (record.tokens[sym]) continue;
      record.tokens[sym] = { name, symbol, decimals: 6, ...(await deploy(`Test${sym}`, token, [name, symbol])) };
      save();
    }
  }
  const tokens = Object.values(record.tokens).map((t) => t.address);
  record.factory = { ...(await deploy("ZedexVaultFactory", factory, ["0xff", tokens])), create2Prefix: "0xff", initCodeHash };
  let onchain;
  for (let i = 0; i < 20 && !onchain; i++) {
    // Le nœud qui répond à la lecture peut avoir quelques secondes de retard sur celui qui a confirmé le déploiement.
    onchain = await pub.readContract({ address: record.factory.address, abi: factory.abi, functionName: "VAULT_INIT_CODE_HASH" }).catch(() => undefined);
    if (!onchain) await new Promise((r) => setTimeout(r, 3000));
  }
  console.log(`VAULT_INIT_CODE_HASH on-chain ${onchain === initCodeHash ? "identique" : "DIFFERENT"} : ${onchain}`);
  if (onchain !== initCodeHash) throw new Error("Hash du code d'init différent");
  save();
}

if (!broadcast) {
  console.log(`Simulation (${net}) : jetons ${TOKENS.map((t) => t[2]).join(", ")} puis ZedexVaultFactory ; hash du code d'init du coffre ${initCodeHash}. Ajouter --broadcast pour déployer.`);
  process.exit(0);
}
record.deployedAt = new Date().toISOString();
await (net === "tron-nile" ? runTron() : runCelo());
record.deployedAt = new Date().toISOString();
save();
console.log(`\nEnregistré dans ${file}`);
