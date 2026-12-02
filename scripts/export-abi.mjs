// Exporte les ABI vers abi/ (à lancer après `npm run build`) : séquestre v1, fabrique et coffre v2.
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";

mkdirSync("abi", { recursive: true });
for (const [name, path] of [
  ["EscrowP2P", "src/EscrowP2P.sol"],
  ["ZedexVaultFactory", "src/vault/ZedexVaultFactory.sol"],
  ["ZedexVault", "src/vault/ZedexVault.sol"],
  ["ZedexTestToken", "src/test-tokens/ZedexTestToken.sol"],
]) {
  const artifact = JSON.parse(readFileSync(`artifacts/${path}/${name}.json`, "utf8"));
  writeFileSync(`abi/${name}.json`, JSON.stringify(artifact.abi, null, 2) + "\n");
  console.log(`ABI exportée : ${name} (${artifact.abi.length} entrées)`);
}
