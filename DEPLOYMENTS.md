# Déploiements

*English summary: testnet deployments only (TRON Nile and Celo Sepolia), with worthless test tokens. Nothing is deployed
on mainnet and nothing will be before an independent audit.*

Tous les déploiements ci-dessous sont sur des **réseaux de test**. Les jetons « Test USDT (Zedex) » et « Test USDC (Zedex) »
(`src/test-tokens/ZedexTestToken.sol`) n'ont **aucune valeur** : n'importe qui peut en créer 1 000 par adresse et par jour
avec la fonction `faucet(address)`. Aucun déploiement sur mainnet ; il n'y en aura pas avant l'audit indépendant.

Le fichier lisible par machine de chaque réseau est dans `deployments/` (adresses, transactions, hash du code d'init du coffre).

## TRON Nile (testnet)

Déployeur (clé jetable, sans pouvoir sur les contrats ensuite) : `TR5yYVtsx4rj7pbSLi8rTwk6sK9d5VEnRN`
Déployé le 2 décembre 2026. Explorateur : <https://nile.tronscan.org>

| Contrat | Adresse | Transaction |
|---|---|---|
| `ZedexVaultFactory` (préfixe CREATE2 `0x41`) | [`TF9BGabWZ21AdVHNpsK8kPpA5nGcjeNo9U`](https://nile.tronscan.org/#/contract/TF9BGabWZ21AdVHNpsK8kPpA5nGcjeNo9U) | [`c285d4b6…ef64`](https://nile.tronscan.org/#/transaction/c285d4b62353731c16786de63d288f57238894c9bfab63f8e0a2ed312b32ef64) |
| Test USDT (Zedex), 6 décimales | [`TCcqJBW7ewMYmspnjqbMDjxk2Adc7YKRyM`](https://nile.tronscan.org/#/contract/TCcqJBW7ewMYmspnjqbMDjxk2Adc7YKRyM) | [`b0cbb499…a56c`](https://nile.tronscan.org/#/transaction/b0cbb499685e5faeb8d349e169b5001010ec8f4a165b472bfde68729ceaba56c) |
| Test USDC (Zedex), 6 décimales | [`TEfZ6S3jmBDPsFDZ4fMto51iYAPcSTb36J`](https://nile.tronscan.org/#/contract/TEfZ6S3jmBDPsFDZ4fMto51iYAPcSTb36J) | [`4a7da768…79f0`](https://nile.tronscan.org/#/transaction/4a7da768e27dedb1e08e0b862377260e64e1be8a6bd4a47ad4bb3d84792c79f0) |

Hash du code d'init du coffre : `0xcdf027946590a02142bff56ce1f10da21b61b0d3d6ae9bb510ac3b392bed076c`.

Contrôle de bout en bout fait sur Nile le 2 décembre 2026 : robinet (1 000 tUSDT), adresse du coffre calculée hors chaîne par
l'API (`TKxWooNCBttfWa2Zg1xoGKMAVaXhzQCSsy`) **identique** à `predict()` de la fabrique, dépôt de 25 tUSDT à cette adresse
avant tout déploiement du coffre, `release` par l'arbitre : 25 tUSDT arrivés à l'acheteur, coffre à 0.

## Celo Sepolia (testnet, chaîne 11142220)

Déployeur (clé jetable) : `0xe3b2bF5CcE2f3B638dF0e40ff0e727cA2A573482`
Déployé le 2 décembre 2026. Explorateur : <https://celo-sepolia.blockscout.com>. Alfajores n'existe plus.

| Contrat | Adresse | Transaction |
|---|---|---|
| `ZedexVaultFactory` (préfixe CREATE2 `0xff`) | [`0xeb3c0985007d66a5f0edf7c23ad12cb8ed79d1da`](https://celo-sepolia.blockscout.com/address/0xeb3c0985007d66a5f0edf7c23ad12cb8ed79d1da) | [`0x2d6dc19e…25eb`](https://celo-sepolia.blockscout.com/tx/0x2d6dc19e1004e69f7f95c016e905d5d01be5c4669427cfc9e7c650db148725eb) |
| Test USDT (Zedex), 6 décimales | [`0xb590a3480cac3904d85d0b5a9ac16e29e7bf6523`](https://celo-sepolia.blockscout.com/address/0xb590a3480cac3904d85d0b5a9ac16e29e7bf6523) | [`0x2e423528…87ae`](https://celo-sepolia.blockscout.com/tx/0x2e4235285570d6991581af02bd4777ccb56898793a77edab026c75ed830587ae) |
| Test USDC (Zedex), 6 décimales | [`0x4b468cb2a0e776790091f10b1e2be2125d02a2fe`](https://celo-sepolia.blockscout.com/address/0x4b468cb2a0e776790091f10b1e2be2125d02a2fe) | [`0xd0c45480…a6a9`](https://celo-sepolia.blockscout.com/tx/0xd0c45480ccb3ead2e041ec2283e72c25877ba543eb0342331613abd07daa329a) |

Une seconde fabrique identique (`0xdd6f478449eb32709d5da9954b36dedcf94cc037`) a été déployée par erreur lors d'un premier
essai du script ; elle n'est pas utilisée.

## Comment vérifier

1. **Code source** : sur Celo Sepolia, les jetons de test sont vérifiés sur Blockscout (« Contract » > « Code », compilateur
   `v0.8.28+commit.7893614a`, optimiseur 200, EVM `paris`, licence MIT). Sur TRON Nile, le code source n'est pas encore
   vérifié sur Tronscan (non fait à ce jour) : il se contrôle avec l'étape 2 (même source, mêmes réglages que Celo).
2. **Bytecode** : `npm ci && npm run build`, puis comparer `artifacts/src/vault/ZedexVaultFactory.sol/ZedexVaultFactory.json`
   (`deployedBytecode`) au code lu sur la chaîne (`eth_getCode` sur Celo ; `/wallet/getcontract` de TronGrid sur Nile, champ
   `bytecode`). Le hash du code d'init du coffre s'obtient aussi en appelant `VAULT_INIT_CODE_HASH()` sur la fabrique.
3. **Adresse d'un coffre** : appeler `predict(params)` sur la fabrique et comparer à l'adresse calculée hors chaîne
   (`keccak256(0xff|0x41 ++ fabrique ++ sel ++ VAULT_INIT_CODE_HASH)`, voir README).

## Redéployer

```bash
npm ci && npm run build
DEPLOYER_PRIVATE_KEY=<clé jetable de testnet> node scripts/deploy-testnet.mjs tron-nile --broadcast
DEPLOYER_PRIVATE_KEY=<clé jetable de testnet> node scripts/deploy-testnet.mjs celo-sepolia --broadcast
```

Sans `--broadcast` le script ne fait que simuler. Il refuse tout réseau autre que Nile et Celo Sepolia.
