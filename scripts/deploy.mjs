// Déploiement du séquestre sur Celo (spec 10.1, 10.4, 10.5). Aucun déploiement n'est
// fait par défaut : sans --broadcast, le script ne fait que vérifier les paramètres
// et estimer le gaz.
//
// Usage :
//   node scripts/deploy.mjs celoSepolia            (simulation, testnet)
//   node scripts/deploy.mjs celoSepolia --broadcast
//   node scripts/deploy.mjs celo                   (simulation, mainnet)
//   node scripts/deploy.mjs celo --broadcast
//
// "alfajores" est aussi accepté, mais Celo a arrêté Alfajores : utiliser celoSepolia.
//
// Variables d'environnement (voir .env.example) : DEPLOYER_PRIVATE_KEY, RPC_URL (facultatif),
// ADMIN, ARBITER, OPERATOR, TREASURY, FEE_BPS, CONFIRM_WINDOW, USDT, USDC.
// La clé du déployeur n'a AUCUN pouvoir sur le contrat après le déploiement :
// utiliser une clé jetable, jamais celle de l'admin, de l'arbitre ou de l'opérateur.
import { readFileSync } from "node:fs";
import { createPublicClient, createWalletClient, http, isAddress, getAddress } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { celo, celoAlfajores, celoSepolia } from "viem/chains";

const CHAINS = { celo, alfajores: celoAlfajores, celoSepolia };
const net = process.argv[2];
const broadcast = process.argv.includes("--broadcast");
const chain = CHAINS[net];
if (!chain) {
  console.error("Usage : node scripts/deploy.mjs celoSepolia|alfajores|celo [--broadcast]");
  process.exit(1);
}

const env = (k, d) => process.env[k] ?? d;
const addr = (k, optional = false) => {
  const v = process.env[k];
  if (!v) {
    if (optional) return undefined;
    throw new Error(`Variable manquante : ${k}`);
  }
  if (!isAddress(v)) throw new Error(`${k} n'est pas une adresse valide`);
  return getAddress(v);
};

const admin = addr("ADMIN");
const arbiter = addr("ARBITER");
const operator = addr("OPERATOR");
const treasury = addr("TREASURY");
const feeBps = Number(env("FEE_BPS", "50")); // 0,5 %, plafond 100 dans le contrat
const confirmWindow = Number(env("CONFIRM_WINDOW", "1800")); // 30 minutes
const tokens = [addr("USDT", true), addr("USDC", true)].filter(Boolean);

if (tokens.length === 0) throw new Error("Au moins un jeton (USDT ou USDC) est requis");
if (new Set([admin, arbiter, operator]).size !== 3) throw new Error("ADMIN, ARBITER et OPERATOR doivent être distincts");
if (!Number.isInteger(feeBps) || feeBps < 0 || feeBps > 100) throw new Error("FEE_BPS doit être entre 0 et 100");

const artifact = JSON.parse(readFileSync("artifacts/src/EscrowP2P.sol/EscrowP2P.json", "utf8"));
const args = [admin, arbiter, operator, treasury, feeBps, confirmWindow, tokens];
const transport = http(env("RPC_URL", undefined));
const publicClient = createPublicClient({ chain, transport });

console.log(`Réseau        : ${chain.name} (${chain.id})`);
console.log(`Admin         : ${admin}`);
console.log(`Arbitre       : ${arbiter}`);
console.log(`Opérateur     : ${operator}`);
console.log(`Trésorerie    : ${treasury}`);
console.log(`Commission    : ${feeBps} bps, délai de confirmation ${confirmWindow} s`);
console.log(`Jetons        : ${tokens.join(", ")}`);

// Les adresses des jetons doivent être des contrats à 6 décimales.
for (const t of tokens) {
  const code = await publicClient.getCode({ address: t });
  if (!code || code === "0x") throw new Error(`Aucun contrat à l'adresse ${t} sur ${chain.name}`);
  const decimals = await publicClient.readContract({
    address: t,
    abi: [{ type: "function", name: "decimals", stateMutability: "view", inputs: [], outputs: [{ type: "uint8" }] }],
    functionName: "decimals",
  });
  if (decimals !== 6) throw new Error(`Le jeton ${t} a ${decimals} décimales (6 attendues)`);
}

if (!broadcast) {
  console.log("\nSimulation seulement (pas de --broadcast). Rien n'a été envoyé.");
  process.exit(0);
}

const pk = process.env.DEPLOYER_PRIVATE_KEY;
if (!pk) throw new Error("DEPLOYER_PRIVATE_KEY manquante");
const account = privateKeyToAccount(pk.startsWith("0x") ? pk : `0x${pk}`);
const wallet = createWalletClient({ account, chain, transport });

const hash = await wallet.deployContract({ abi: artifact.abi, bytecode: artifact.bytecode, args });
console.log(`Transaction : ${hash}`);
const receipt = await publicClient.waitForTransactionReceipt({ hash });
console.log(`EscrowP2P déployé à ${receipt.contractAddress} (bloc ${receipt.blockNumber})`);
console.log("Étape suivante : vérifier le code sur Celoscan, puis consigner l'adresse dans la configuration du backend.");
