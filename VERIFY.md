# Vérifier les contrats Zedex

*English summary: these are the open-source escrow contracts used by the Zedex app. Anyone can rebuild them, run the
tests and compare the compiled bytecode with what is deployed on-chain. Nothing is deployed on mainnet yet (testnets only, with worthless test tokens); an
independent audit is required first and will be published here.*

Licence : MIT (fichier `LICENSE`).

## Ce que contient ce dépôt

| Contrat | Rôle | État |
|---|---|---|
| `src/vault/ZedexVaultFactory.sol` + `src/vault/ZedexVault.sol` | Séquestre v2 : une adresse de dépôt par échange (CREATE2). Les fonds ne peuvent aller qu'à l'acheteur ou à l'adresse de remboursement du vendeur, fixées à la création ; remboursement possible par n'importe qui après l'échéance. | Déployé sur TRON Nile et Celo Sepolia (test), audit avant mainnet |
| `src/test-tokens/ZedexTestToken.sol` | Jeton de test sans valeur (robinet public), testnets uniquement. | Testnet seulement |
| `src/EscrowP2P.sol` | Séquestre v1 (wallet connecté). | Non déployé en production |

Zedex ne peut ni changer ces règles ni envoyer les fonds ailleurs : pas de fonction d'administration, pas de mise à
jour du code, pas de commission prélevée par le contrat.

## Le vérifier vous-même

```bash
npm ci
npm test          # tests Solidity : cas nominaux, fuzz, invariants, jetons non standards, réentrance
npm run build     # compile avec les réglages ci-dessous
```

Réglages de compilation (dans `hardhat.config.ts`) : Solidity `0.8.28`, optimiseur activé (`200` passages),
`evmVersion: paris` (compatible TRON), métadonnées retirées du bytecode (`bytecodeHash: none`, sans CBOR). Avec ces
réglages, le bytecode compilé est identique d'une machine à l'autre : on peut le comparer octet par octet au code
publié sur l'explorateur (TronScan pour TRON, Celoscan / Sourcify pour Celo), où le code source sera aussi vérifié.

Les tests tournent automatiquement sur chaque modification (onglet *Actions* de ce dépôt).

## Registre des déploiements

Chaque déploiement sera inscrit ici avec son réseau, son adresse, la transaction, le bloc et le commit compilé.

| Réseau | Contrat | Adresse | Transaction |
|---|---|---|---|
| TRON Nile (test) | `ZedexVaultFactory` | `TF9BGabWZ21AdVHNpsK8kPpA5nGcjeNo9U` | `c285d4b62353731c16786de63d288f57238894c9bfab63f8e0a2ed312b32ef64` |
| TRON Nile (test) | Test USDT (Zedex) | `TCcqJBW7ewMYmspnjqbMDjxk2Adc7YKRyM` | `b0cbb499685e5faeb8d349e169b5001010ec8f4a165b472bfde68729ceaba56c` |
| TRON Nile (test) | Test USDC (Zedex) | `TEfZ6S3jmBDPsFDZ4fMto51iYAPcSTb36J` | `4a7da768e27dedb1e08e0b862377260e64e1be8a6bd4a47ad4bb3d84792c79f0` |
| Celo Sepolia (test) | `ZedexVaultFactory` | `0xeb3c0985007d66a5f0edf7c23ad12cb8ed79d1da` | `0x2d6dc19e1004e69f7f95c016e905d5d01be5c4669427cfc9e7c650db148725eb` |
| Celo Sepolia (test) | Test USDT (Zedex) | `0xb590a3480cac3904d85d0b5a9ac16e29e7bf6523` | `0x2e4235285570d6991581af02bd4777ccb56898793a77edab026c75ed830587ae` |
| Celo Sepolia (test) | Test USDC (Zedex) | `0x4b468cb2a0e776790091f10b1e2be2125d02a2fe` | `0xd0c45480ccb3ead2e041ec2283e72c25877ba543eb0342331613abd07daa329a` |

Détail, liens d'explorateur et méthode de contrôle : [`DEPLOYMENTS.md`](DEPLOYMENTS.md). Aucun déploiement sur mainnet.

## Audit

Un audit indépendant est exigé avant tout déploiement sur un réseau principal (mainnet). Le rapport complet sera
publié dans ce dépôt, avec les corrections apportées.

## Signaler une faille

Merci de ne pas ouvrir de ticket public : utilisez le signalement privé de GitHub (onglet *Security* →
*Report a vulnerability*).
