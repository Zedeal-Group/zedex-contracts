# Vérifier les contrats Zedex

*English summary: these are the open-source escrow contracts used by the Zedex app. Anyone can rebuild them, run the
tests and compare the compiled bytecode with what is deployed on-chain. Nothing is deployed on mainnet yet; an
independent audit is required first and will be published here.*

## Ce que contient ce dépôt

| Contrat | Rôle | État |
|---|---|---|
| `src/vault/ZedexVaultFactory.sol` + `src/vault/ZedexVault.sol` | Séquestre v2 : une adresse de dépôt par échange (CREATE2). Les fonds ne peuvent aller qu'à l'acheteur ou à l'adresse de remboursement du vendeur, fixées à la création ; remboursement possible par n'importe qui après l'échéance. | Testnet à venir, audit avant mainnet |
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

| Réseau | Contrat | Adresse | Transaction | Commit |
|---|---|---|---|---|
| — | — | Aucun déploiement pour l'instant | — | — |

## Audit

Un audit indépendant est exigé avant tout déploiement sur un réseau principal (mainnet). Le rapport complet sera
publié dans ce dépôt, avec les corrections apportées.

## Signaler une faille

Merci de ne pas ouvrir de ticket public : utilisez le signalement privé de GitHub (onglet *Security* →
*Report a vulnerability*).
