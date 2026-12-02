import { defineConfig } from "hardhat/config";

// Hardhat 3 : compilation et tests Solidity (cheatcodes forge-std, fuzz, invariants).
export default defineConfig({
  solidity: {
    profiles: {
      default: {
        version: "0.8.28",
        settings: {
          // Paris : pas de PUSH0 ni d'opcodes récents, pour rester compatible avec la TVM de TRON.
          evmVersion: "paris",
          optimizer: { enabled: true, runs: 200 },
          // Pas de métadonnées dans le bytecode : le code d'init du coffre (donc son hash CREATE2)
          // ne dépend ni du chemin ni des commentaires, et peut être figé côté API.
          metadata: { bytecodeHash: "none", appendCBOR: false },
        },
      },
    },
  },
  paths: {
    sources: "./src",
    tests: { solidity: "./test" },
  },
  test: {
    solidity: {
      fuzz: { runs: 1000 },
      invariant: { runs: 256, depth: 100, failOnRevert: false },
    },
  },
});
