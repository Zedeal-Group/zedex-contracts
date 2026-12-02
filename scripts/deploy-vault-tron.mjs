// Déploiement de ZedexVaultFactory sur TRON (testnet Nile par défaut). AUCUN déploiement n'est fait
// sans --broadcast : par défaut le script ne fait que vérifier les paramètres et afficher ce qu'il ferait.
//
// Usage :
//   npm run build
//   node --env-file=.env.tron scripts/deploy-vault-tron.mjs                 (simulation)
//   node --env-file=.env.tron scripts/deploy-vault-tron.mjs --broadcast     (déploie sur le réseau choisi)
//
// Variables d'environnement (voir tron.env.example) :
//   TRON_FULL_HOST          défaut https://nile.trongrid.io  (mainnet : https://api.trongrid.io, après audit)
//   TRON_API_KEY            facultatif (en-tête TRON-PRO-API-KEY)
//   DEPLOYER_PRIVATE_KEY    clé jetable du déployeur (64 hex). Elle n'a AUCUN pouvoir sur la fabrique ensuite.
//   TOKENS                  adresses base58 des jetons autorisés, séparées par des virgules (USDT, USDC)
//   FEE_LIMIT_SUN           défaut 1500000000 (1500 TRX max)
//
// Sans dépendance TronWeb : appels HTTP à l'API TronGrid + signature secp256k1 avec viem.
// Aucune clé dans le dépôt. Le script refuse un hôte qui ressemble au mainnet sans CONFIRM_MAINNET=yes.
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import {
  concat,
  encodeAbiParameters,
  getAddress,
  hexToBytes,
  bytesToHex,
  keccak256,
  parseAbiParameters,
} from "viem";
import { sign } from "viem/accounts";
import { privateKeyToAccount } from "viem/accounts";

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
function fromBase58(s) {
  let n = 0n;
  for (const c of s) {
    const i = B58.indexOf(c);
    if (i < 0) throw new Error(`Caractère base58 invalide : ${c}`);
    n = n * 58n + BigInt(i);
  }
  let hex = n.toString(16);
  if (hex.length % 2) hex = `0${hex}`;
  const body = Buffer.from(hex, "hex");
  const zeros = [...s].findIndex((c) => c !== "1");
  return Buffer.concat([Buffer.alloc(zeros === -1 ? s.length : zeros), body]);
}
/** base58check TRON -> 21 octets (0x41 + 20 octets), checksum vérifié. */
export function tronToHex21(addr) {
  const raw = fromBase58(addr);
  if (raw.length !== 25 || raw[0] !== 0x41) throw new Error(`Adresse TRON invalide : ${addr}`);
  const payload = raw.subarray(0, 21);
  const checksum = sha256(sha256(payload)).subarray(0, 4);
  if (!checksum.equals(raw.subarray(21))) throw new Error(`Checksum invalide : ${addr}`);
  return payload;
}
export function hex21ToTron(payload) {
  const p = Buffer.from(payload);
  return toBase58(Buffer.concat([p, sha256(sha256(p)).subarray(0, 4)]));
}

const env = (k, d) => process.env[k] ?? d;
const host = env("TRON_FULL_HOST", "https://nile.trongrid.io").replace(/\/$/, "");
const broadcast = process.argv.includes("--broadcast");
const isMainnet = /api\.trongrid\.io/.test(host) && !/nile|shasta/.test(host);
if (isMainnet && env("CONFIRM_MAINNET") !== "yes") {
  console.error("Hôte mainnet détecté : refus. Pas de mainnet avant l'audit (CONFIRM_MAINNET=yes pour passer outre).");
  process.exit(1);
}

const headers = { "content-type": "application/json", ...(process.env.TRON_API_KEY ? { "TRON-PRO-API-KEY": process.env.TRON_API_KEY } : {}) };
async function post(path, body) {
  const r = await fetch(`${host}${path}`, { method: "POST", headers, body: JSON.stringify(body) });
  if (!r.ok) throw new Error(`${path} -> HTTP ${r.status}`);
  return r.json();
}

const tokensB58 = env("TOKENS", "").split(",").map((s) => s.trim()).filter(Boolean);
if (tokensB58.length === 0) throw new Error("TOKENS est requis (adresses base58 de l'USDT / USDC du réseau)");
const tokens20 = tokensB58.map((t) => getAddress(bytesToHex(tronToHex21(t).subarray(1))));
const feeLimit = Number(env("FEE_LIMIT_SUN", "1500000000"));

const artifact = JSON.parse(readFileSync("artifacts/src/vault/ZedexVaultFactory.sol/ZedexVaultFactory.json", "utf8"));
const vaultArtifact = JSON.parse(readFileSync("artifacts/src/vault/ZedexVault.sol/ZedexVault.json", "utf8"));
const initCodeHash = keccak256(vaultArtifact.bytecode);
// Constructeur : (bytes1 create2Prefix = 0x41 sur TRON, address[] allowedTokens)
const ctorArgs = encodeAbiParameters(parseAbiParameters("bytes1, address[]"), ["0x41", tokens20]).slice(2);

console.log(`Réseau TRON        : ${host}${isMainnet ? " (MAINNET)" : ""}`);
console.log(`Jetons autorisés   : ${tokensB58.join(", ")}`);
console.log(`Préfixe CREATE2    : 0x41`);
console.log(`Hash du code d'init du coffre (à copier dans la config API crypto.vaultInitCodeHash) : ${initCodeHash}`);

if (!broadcast) {
  console.log("\nSimulation uniquement (aucune transaction). Relancer avec --broadcast pour déployer.");
  process.exit(0);
}

const pk = env("DEPLOYER_PRIVATE_KEY", "");
if (!/^(0x)?[0-9a-fA-F]{64}$/.test(pk)) throw new Error("DEPLOYER_PRIVATE_KEY (64 hex) requise pour --broadcast");
const privateKey = pk.startsWith("0x") ? pk : `0x${pk}`;
const account = privateKeyToAccount(privateKey);
const ownerHex = `41${account.address.slice(2).toLowerCase()}`;
console.log(`Déployeur          : ${hex21ToTron(Buffer.from(ownerHex, "hex"))}`);

const tx = await post("/wallet/deploycontract", {
  owner_address: ownerHex,
  abi: JSON.stringify(artifact.abi),
  bytecode: artifact.bytecode.replace(/^0x/, ""),
  parameter: ctorArgs,
  name: "ZedexVaultFactory",
  fee_limit: feeLimit,
  call_value: 0,
  consume_user_resource_percent: 0, // la plateforme paie l'énergie des appels (voir README)
  origin_energy_limit: 10_000_000,
  visible: false,
});
if (!tx.txID) throw new Error(`Création de la transaction refusée : ${JSON.stringify(tx)}`);

const sig = await sign({ hash: `0x${tx.txID}`, privateKey, to: "object" });
const signature = concat([sig.r, sig.s, sig.yParity === 0 ? "0x00" : "0x01"]).slice(2);
const res = await post("/wallet/broadcasttransaction", { ...tx, signature: [signature] });
if (!res.result) throw new Error(`Diffusion refusée : ${JSON.stringify(res)}`);
console.log(`Transaction diffusée : ${tx.txID}`);

let info = {};
for (let i = 0; i < 40; i++) {
  await new Promise((r) => setTimeout(r, 3000));
  info = await post("/wallet/gettransactioninfobyid", { value: tx.txID });
  if (info.id) break;
}
if (!info.id || info.receipt?.result !== "SUCCESS") throw new Error(`Déploiement non confirmé : ${JSON.stringify(info.receipt ?? info)}`);
const factoryHex = info.contract_address;
console.log(`ZedexVaultFactory    : ${hex21ToTron(Buffer.from(factoryHex, "hex"))}  (hex ${factoryHex})`);

// Contrôle croisé : la fabrique doit annoncer le même hash de code d'init et le préfixe 0x41.
const call = async (selector) =>
  post("/wallet/triggerconstantcontract", { owner_address: ownerHex, contract_address: factoryHex, function_selector: selector, parameter: "", visible: false });
const h = await call("VAULT_INIT_CODE_HASH()");
const p = await call("CREATE2_PREFIX()");
const onchainHash = `0x${h.constant_result?.[0]}`;
console.log(`VAULT_INIT_CODE_HASH on-chain : ${onchainHash} ${onchainHash === initCodeHash ? "(identique)" : "(DIFFERENT : ne pas utiliser cette fabrique)"}`);
console.log(`CREATE2_PREFIX on-chain       : 0x${p.constant_result?.[0]?.slice(0, 2)}`);
console.log("\nÉtape suivante : renseigner l'adresse de la fabrique et le hash dans la configuration API (README, section TRON Nile).");
void hexToBytes;
