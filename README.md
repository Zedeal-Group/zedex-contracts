# Séquestre P2P Zedex (EscrowP2P)

Contrat Solidity du type d'échange 3 (crypto contre argent). Spécification : `zedex-dev-kit/docs/SPECIFICATIONS.md`, sections 4.4, 4.12 et chapitre 10.

Le vendeur bloque ses USDT ou USDC dans le contrat pendant que l'acheteur paie hors blockchain (mobile money, virement). Zedex ne touche jamais l'argent.

## Ce que le contrat garantit

- **La plateforme ne peut pas prendre les fonds.** Aucune fonction ne déplace des fonds vers une adresse choisie. Les fonds ne vont qu'à l'acheteur, au vendeur de l'échange ou, pour la commission, à la trésorerie.
- **La clé du serveur (opérateur) est limitée** : déclarer un paiement, annuler avant paiement, ouvrir un litige. Elle ne peut ni libérer, ni rembourser à une autre adresse, ni trancher.
- **Pas de proxy.** Le code ne change pas après le déploiement. Une nouvelle version est un nouveau contrat ; les échanges en cours se terminent sur l'ancien.
- **Commission fixée au blocage** (`amount * feeBps / 10 000`), stockée dans l'échange, plafonnée par la constante `MAX_FEE_BPS = 100` (1 %). Un changement de taux ne touche pas les échanges déjà bloqués.
- **Changements de paramètres avec timelock de 48 h** : taux, trésorerie, délai de confirmation, liste blanche de jetons, opérateur. Annonce, attente, application. L'administrateur peut annuler une annonce.
- **Arbitre immuable** (multisig 2 sur 3), fixé au déploiement.
- **Pause d'urgence pour les nouveaux blocages seulement** : `release`, `refund`, `markPaid`, `cancel`, `openDispute` et `resolve` continuent de fonctionner.
- **Liste blanche de jetons** (USDT et USDC, 6 décimales) fixée au déploiement, modifiable via timelock.
- **Jetons non standards** : `SafeERC20` (l'USDT ne renvoie pas de valeur). Le contrat refuse aussi un jeton qui prélève une taxe de transfert (le solde reçu doit être exact).
- **Réentrance** : `ReentrancyGuard` sur toutes les fonctions qui transfèrent, et état mis à jour avant chaque transfert.

## Machine à états

```
None --lock--> Locked --markPaid--> Paid --release--> Released
                 |  \                 |
                 |   \--cancel/refund-+--openDispute--> Disputed --resolve(toBuyer)--> Released
                 v                                          \--resolve(!toBuyer)--> Refunded
              Refunded
```

| Transition | Qui | Condition |
|---|---|---|
| `lock` | vendeur (`msg.sender`) | jeton autorisé, date limite future, id inédit, pas en pause. Tire `amount + fee` |
| `markPaid` | acheteur ou opérateur | état `Locked`, au plus tard à `payDeadline` |
| `cancel` | acheteur ou opérateur | état `Locked`. Tout revient au vendeur (état `Refunded`, événement `Cancelled`) |
| `release` | vendeur | état `Paid` (ou `Locked` si le vendeur a vu l'argent arriver). `amount` à l'acheteur, `fee` à la trésorerie |
| `refund` | n'importe qui | état `Locked` et `now > payDeadline`. Tout revient au vendeur |
| `openDispute` | acheteur, vendeur ou opérateur | état `Paid` et `now >= paidAt + confirmWindow` |
| `resolve(id, toBuyer)` | arbitre | état `Disputed`. `true` : `amount` à l'acheteur et `fee` à la trésorerie. `false` : `amount + fee` au vendeur |

Un échange en fin de vie (`Released`, `Refunded`) ne bouge plus et son `id` ne peut pas être réutilisé.

`markPaid` est refusé après `payDeadline` pour que le vendeur puisse se rembourser sans course. Le `confirmWindow` (30 minutes par défaut, entre 5 minutes et 7 jours) est copié dans l'échange au blocage.

Choix à connaître : la trésorerie est lue **au moment du paiement**, pas au blocage. Si l'émetteur du jeton gèle l'adresse de la trésorerie, tous les `release` échoueraient ; un changement de trésorerie (timelock) débloque alors aussi les échanges en cours. Le montant de la commission, lui, reste figé.

## Rôles

| Rôle | Qui | Pouvoir |
|---|---|---|
| Vendeur | wallet de l'utilisateur | `lock`, `release` |
| Acheteur | adresse de réception donnée à l'appli | n'a rien à signer : l'appli agit pour lui. Peut appeler `markPaid`, `cancel`, `openDispute` |
| Opérateur | clé du serveur Zedex | `markPaid`, `cancel`, `openDispute`. Aucun mouvement de fonds vers une adresse libre |
| Arbitre | multisig 2 sur 3 (permission native sur TRON, Safe sur Celo) | `resolve` seulement, sur un échange en litige |
| Administrateur | multisig distinct | annonce/applique/annule les changements (timelock 48 h), pause des nouveaux blocages. Aucun accès aux fonds |
| Trésorerie | adresse de Zedex | reçoit les commissions |

Utiliser trois entités distinctes pour l'administrateur, l'arbitre et l'opérateur.

## Adresse gelée par l'émetteur (Tether, Circle)

Si un transfert échoue parce qu'une adresse est gelée, toute la transaction est annulée : l'état de l'échange et les fonds restent intacts. Ensuite :

- **Acheteur gelé** : `release` et `resolve(true)` échouent. Ouvrir un litige (`openDispute`) puis `resolve(false)` rend tout au vendeur.
- **Vendeur gelé** : `cancel`, `refund` et `resolve(false)` échouent. Les fonds restent dans le contrat jusqu'au dégel. L'acheteur peut recevoir via `resolve(true)` si le litige est ouvert.
- **Trésorerie gelée** : `release` et `resolve(true)` échouent. Changer la trésorerie via le timelock (48 h) débloque les échanges.

Le backend doit détecter ces échecs (simulation avant envoi, ou erreur de transaction) et les montrer à l'équipe dans la page Crypto escrow de l'admin (7.16).

## Utilisation par le backend Zedex

Le backend écoute les événements sur chaque réseau et met l'appli à jour (spec 10.6). Les événements à indexer :

| Événement | Signification pour l'appli |
|---|---|
| `Locked(id, seller, buyer, amount, fee)` | afficher « bloqué » et l'instruction de paiement à l'acheteur |
| `Paid(id)` | paiement déclaré, notifier le vendeur, démarrer le délai de confirmation |
| `Cancelled(id)` | annulé avant paiement, fonds rendus au vendeur |
| `Released(id)` | terminé, montant à l'acheteur, commission à la trésorerie |
| `Refunded(id)` | délai dépassé, fonds rendus au vendeur |
| `DisputeOpened(id, by)` | litige ouvert, alerter l'équipe |
| `Resolved(id, toBuyer)` | litige tranché par l'arbitre |

Le contrat émet aussi `ChangeAnnounced`, `ChangeApplied`, `ChangeCancelled` et `PauseChanged` : à surveiller pour alerter l'équipe de toute modification de paramètres pendant les 48 h.

Conseils :

- `id` est un `bytes32` choisi par le backend (par exemple le hash de l'identifiant d'échange). Il doit être imprévisible avant le `lock` : un tiers pourrait sinon bloquer un `id` à l'avance et empêcher l'échange. Si cela arrive, générer un nouvel `id`.
- Les minuteurs sont calculés côté serveur. `payDeadline` est passé en secondes Unix (fenêtre de paiement crypto : 30 minutes, configurable, spec 10.6).
- Avant le `lock`, l'appli demande `approve(contrat, amount + fee)` au vendeur. La commission se lit avec `quoteFee(amount)` (valeur actuelle de `feeBps`).
- L'état public d'un échange se lit avec `getEscrow(id)`.
- L'ABI est dans `abi/EscrowP2P.json`.
- Gérer les réorganisations de blocs : attendre la finalité avant de considérer un événement acquis.

## Tests

Outil : Hardhat 3 avec tests Solidity (cheatcodes forge-std, fuzzing et invariants). Foundry n'est pas requis.

```bash
cd contracts/escrow
npm install --ignore-workspace   # ce dossier ne fait pas partie du workspace pnpm
npm run build
npm test                         # 118 tests (76 du séquestre v1 + 42 des coffres v2) : unitaires, fuzz (1000 exécutions), invariants (256 x 100)
npm run coverage                 # rapport de couverture (coverage/html)
npm run abi                      # régénère abi/EscrowP2P.json
```

Couverture : toutes les transitions, tous les contrôles d'accès, délai de paiement et fenêtre de confirmation (bornes exactes), commission figée, plafond, timelock, pause, jeton sans valeur de retour, jeton à liste noire, jeton réentrant, jeton à taxe de transfert, et l'invariant « le solde du contrat est égal à la somme (montant + commission) des échanges ouverts ».

## Déploiement

Aucun déploiement n'est fait depuis ce dépôt. Toujours commencer par le testnet.

### Celo (Safe pour l'arbitre et l'administrateur)

1. Créer les Safe (2 sur 3) pour l'arbitre et l'administrateur, avec des signataires différents.
2. `cp .env.example .env` et renseigner les adresses (`ADMIN`, `ARBITER`, `OPERATOR`, `TREASURY`, `USDT`, `USDC`). Les adresses des jetons viennent des sites de Tether et de Circle, jamais d'un tiers.
3. Testnet : `npm run build`, puis `node --env-file=.env scripts/deploy.mjs celoSepolia` (simulation : contrôle les adresses, les 6 décimales, l'unicité des rôles), puis avec `--broadcast`. Alfajores a été arrêté par Celo : le script accepte `alfajores` mais le testnet actuel est `celoSepolia`. Sur testnet, utiliser des jetons de test à 6 décimales.
4. Vérifier le code sur Celoscan, rejouer le parcours complet (lock, markPaid, release, refund, litige, resolve par le Safe) et le timelock.
5. Mainnet : `node --env-file=.env scripts/deploy.mjs celo --broadcast`, après l'audit. La clé du déployeur est jetable : elle n'a aucun pouvoir après le déploiement.
6. Frais : l'utilisateur paie en USDT ou USDC grâce à `feeCurrency` (spec 10.5). Rien à faire côté contrat.

### TRON (TronBox)

Le même code Solidity est compilé avec TronBox (spec 10.5). Exemples dans `tron/` : `tronbox.example.js` et `2_deploy_escrow.example.js`.

- Compilateur : 0.8.25 avec `evmVersion: paris` (la TVM peut ne pas accepter les opcodes récents). Vérifier que le bytecode se déploie bien sur Nile avant tout.
- `consume_user_resource_percent = 0` (`userFeePercentage: 0`) : la plateforme paie l'énergie des appels au contrat, dans la limite de `origin_energy_limit` (`originEnergyLimit`). L'utilisateur paie la bande passante.
- Énergie : staker du TRX pour l'énergie de la plateforme, ou la louer. Pour l'`approve` sur le contrat USDT, la plateforme peut déléguer de l'énergie au vendeur (delegate resource).
- Arbitre : permission multisig native de TRON (2 sur 3) sur un compte dédié, ou un contrat multisig. Même règle pour l'administrateur.
- Jeton : USDT natif de TRON seulement (pas d'USDC). Adresses en base58 côté TRON, converties en hexadécimal pour le constructeur.
- Tester sur Nile (testnet) : lock, markPaid, release, refund, litige, résolution multisig, consommation d'énergie avec `userFeePercentage: 0`.
- Les événements sont lus via l'API TronGrid.

## Liste de contrôle avant la mainnet

- [ ] Audit externe du contrat (voir les points ci-dessous) et correction des remarques.
- [ ] Tests, fuzzing et invariants verts, couverture revue.
- [ ] Déploiement et parcours complet sur les testnets (Celo Sepolia, TRON Nile), y compris litige et timelock.
- [ ] Arbitre et administrateur : Safe (ou multisig TRON) 2 sur 3, trois clés chez trois personnes, test de signature réalisé.
- [ ] Clé opérateur dans un coffre de secrets, rotation prévue (changement via timelock de 48 h) et alerte sur chaque transaction inattendue.
- [ ] Adresses de jetons vérifiées sur les sites officiels, 6 décimales contrôlées.
- [ ] Code vérifié sur Celoscan et Tronscan, adresse du contrat et ABI consignées dans la configuration.
- [ ] Surveillance des événements du contrat (dont `ChangeAnnounced` et `PauseChanged`) avec alertes.
- [ ] Procédure écrite pour une adresse gelée par l'émetteur.
- [ ] Plafonds d'échange crypto prudents au lancement.
- [ ] Qualification juridique et conformité validées (spec 14).

### Points à soumettre à l'audit

- Opérateur compromis : il peut déclarer « payé » à tort (le vendeur doit alors ouvrir un litige) et annuler des échanges non payés. Il ne peut pas voler. Un remplacement passe par le timelock de 48 h.
- Administrateur compromis : peut annoncer un changement (visible 48 h), jamais toucher aux fonds. La trésorerie s'applique au paiement, y compris pour les échanges en cours (commission plafonnée à 1 %).
- Arbitre : immuable. Si ses clés sont perdues, les litiges ne peuvent plus être tranchés.
- Occupation d'un `id` par un tiers avant le `lock` (déni de service ciblé sur un échange, sans perte de fonds).
- Un échange `Locked` dont le vendeur est gelé reste bloqué jusqu'au dégel.
- Jetons à rebasing, à taxe ou à fonctions de rappel : non supportés, uniquement les jetons de la liste blanche.
- Compatibilité de la TVM de TRON avec le bytecode produit (Paris, solc 0.8.25 à 0.8.28).


---

# Séquestre v2 : coffres par échange (adresse de dépôt)

Cette section décrit les contrats.

Problème résolu : connecter un wallet et signer est trop compliqué. Le vendeur envoie ses jetons depuis n'importe où
(Binance, Trust Wallet, OKX...) à une **adresse unique à l'échange**. Cette adresse est celle d'un petit coffre
(`ZedexVault`) qui n'est déployé qu'au dénouement par la fabrique (`ZedexVaultFactory`, CREATE2) : les fonds peuvent
arriver avant que le coffre existe. Le v1 (`EscrowP2P`) reste intact et indépendant.

## Fichiers

| Fichier | Rôle |
|---|---|
| `src/vault/ZedexVaultFactory.sol` | Calcule l'adresse CREATE2 d'un échange (`predict`), déploie le coffre et appelle ses fonctions. Sans administrateur. |
| `src/vault/ZedexVault.sol` | Coffre d'un échange : un seul jeton, règles gravées. Seule la fabrique peut l'appeler. |
| `test/ZedexVault.t.sol`, `test/mocks/VaultMocks.sol` | 42 tests (unitaires, fuzz, jetons non standards, réentrance, vecteur de recoupement avec l'API). |
| `scripts/deploy-vault-tron.mjs`, `tron.env.example` | Déploiement sur TRON Nile (simulation par défaut, `--broadcast` explicite). |
| `abi/ZedexVaultFactory.json`, `abi/ZedexVault.json` | ABI (`npm run abi`). |

## Interface

```solidity
struct Params {
    bytes32 exchangeId;   // identifiant imprévisible de l'échange
    address token;        // USDT ou USDC (liste blanche fixée au déploiement de la fabrique)
    address buyer;        // seule destination d'un release
    address sellerRefund; // seule destination d'un remboursement, d'un surplus ou d'un mauvais jeton
    address arbiter;      // multisig 2 sur 3
    uint256 amount;       // montant exact convenu (6 décimales)
    uint64  deadline;     // après : n'importe qui peut rembourser le vendeur
}

// ZedexVaultFactory
constructor(bytes1 create2Prefix /* 0xff EVM, 0x41 TRON */, address[] allowedTokens);
function predict(Params) view returns (address);   // adresse de dépôt (20 octets)
function saltOf(Params) pure returns (bytes32);    // keccak256(abi.encode(Params))
function isDeployed(Params) view returns (bool);
function deploy(Params) returns (address);         // n'importe qui, idempotent
function release(Params);                          // arbitre : amount à buyer, surplus à sellerRefund
function refund(Params);                           // arbitre à tout moment ; n'importe qui après deadline (ou si déjà dénoué)
function recoverToken(Params, address otherToken); // n'importe qui : autre jeton vers sellerRefund
// Événements : VaultDeployed(exchangeId, vault, token, buyer, sellerRefund, arbiter, amount, deadline)
//   et, côté coffre : Released(exchangeId, buyer, toBuyer, surplusToSeller), Refunded(exchangeId, sellerRefund, amount, caller),
//   TokenRecovered(exchangeId, token, to, amount)
```

`release`, `refund` et `recoverToken` déploient le coffre s'il n'existe pas puis l'appellent dans la **même transaction** :
un seul tour de signature pour le multisig de l'arbitre. Le coffre ne fait confiance qu'à la fabrique, qui lui transmet
`msg.sender` ; la fabrique est immuable.

## Règles gravées

- Les jetons ne peuvent partir **que** vers `buyer` (release) ou `sellerRefund` (refund, surplus, mauvais jeton). Il n'existe
  aucune fonction qui prenne une destination en argument. Changer un paramètre désigne un autre coffre (vide).
- `release` : arbitre seulement, coffre non dénoué, solde ≥ `amount`. Surplus renvoyé au vendeur dans la même transaction.
- `refund` : arbitre à tout moment ; n'importe qui à partir de `deadline` (borne incluse) ou une fois le coffre dénoué
  (dépôt tardif). Tout le solde va au vendeur.
- Sous-dépôt : `release` refuse (`Underfunded`), le vendeur peut compléter ou être remboursé. Mauvais jeton : ne compte
  jamais comme un dépôt, récupérable par n'importe qui vers `sellerRefund`.
- Jetons non standards : la valeur de retour de `transfer` est **ignorée** (l'USDT TRC-20 ne renvoie parfois rien, certains
  jetons renvoient `false` en ayant réussi) ; seule la **variation du solde du coffre** fait foi et doit valoir exactement le
  montant, sinon la transaction est annulée (jeton menteur, jeton à taxe).
- Réentrance : état (`settled`) mis à jour avant tout transfert, plus un verrou ; un jeton qui rappelle la fabrique pendant
  un transfert échoue.
- Pas de proxy, pas d'administrateur, pas de pause, **pas de commission dans le contrat** : la commission se prélève hors
  contrat. Pas de fonction pour les TRX : le coffre n'accepte pas de TRX.
- Échéance : fixée dans l'adresse. Après `deadline`, l'arbitre peut encore `release` tant que personne n'a remboursé.
  L'API met l'échéance assez loin (96 h par défaut) pour couvrir dépôt, paiement et litige.

## Différences TVM (TRON) à connaître

- **Adresses** : sur TRON, une adresse est l'octet `0x41` suivi des 20 octets habituels, affichée en base58check (commence
  par `T`). Dans le Solidity, `address` reste sur 20 octets ; ajouter `41` pour l'API TronGrid (`visible=false`) ou convertir
  en base58 pour l'affichage. Le constructeur de la fabrique reçoit les adresses des jetons en 20 octets (le script le fait).
- **CREATE2** : la TVM utilise le préfixe `0x41` à la place de `0xff` :
  `adresse = keccak256(0x41 ++ fabrique(20 octets) ++ sel ++ keccak256(code d'init))[12:]`. C'est pourquoi la fabrique
  prend `create2Prefix` en paramètre (seules les valeurs `0xff` et `0x41` sont acceptées) et **vérifie après chaque
  déploiement** que l'adresse obtenue est celle prédite (`PredictionMismatch`). Sur une EVM un coffre prédit avec `0x41`
  ne peut donc pas être déployé (testé) : le script de déploiement TRON passe `0x41`, les tests Hardhat `0xff`.
- **Code d'init constant** : le coffre n'a pas d'argument de constructeur (il lit ses paramètres dans la fabrique), donc
  l'API n'a besoin que de `VAULT_INIT_CODE_HASH`. Les métadonnées CBOR sont désactivées (`hardhat.config.ts`) pour que ce
  hash ne dépende ni des chemins ni des commentaires. Si le contrat change, le hash change : mettre à jour
  `ZEDEX_VAULT_INIT_CODE_HASH` (API) et le vecteur de recoupement (voir plus bas).
- **Compilateur** : solc 0.8.28, `evmVersion: paris` (pas de PUSH0, `transient`, ni `mcopy`). Vérifier le déploiement sur Nile.
- **Énergie et bande passante** : le déploiement d'un coffre (CREATE2) et ses appels consomment de l'**énergie** (à payer en
  TRX brûlé ou à fournir en stakant/louant de l'énergie) ; la transaction occupe aussi de la **bande passante**. Les
  transferts TRC-20 reçus par le vendeur coûtent à *l'envoyeur* (Binance etc.), pas à Zedex. Zedex paie : le `release`
  ou le `refund` (déploiement du coffre + deux transferts au plus). À mesurer sur Nile avec `gettransactioninfobyid`
  (`receipt.energy_usage_total`) avant tout budget ; ordre de grandeur attendu : plusieurs centaines de milliers d'unités
  d'énergie par dénouement (déploiement inclus), soit quelques dizaines de TRX sans énergie stakée. Un coffre déjà
  existant (dépôt tardif, nouvel essai) coûte beaucoup moins. `feeLimit` du script : 1500 TRX max par déploiement.
  `consume_user_resource_percent = 0` : la plateforme paie l'énergie.
- **Première réception** : une adresse TRON qui n'a jamais reçu de fonds doit être « activée » ; recevoir un TRC-20 sur une
  adresse inactive fonctionne (le jeton n'est qu'une écriture dans le contrat du jeton), ce qui permet de déposer avant le
  déploiement du coffre.
- **Événements** : lus via TronGrid (`/v1/accounts/{adresse}/transactions/trc20` pour les dépôts, événements du contrat pour
  `VaultDeployed`, `Released`, `Refunded`, `TokenRecovered`).
- **Confirmations** : ~3 s par bloc ; les blocs sont « solidifiés » après 19 confirmations. L'API attend 19 par défaut.
- **USDC** : pas d'USDC natif de Tether/Circle largement utilisé sur TRON ; la liste blanche de la fabrique accepte USDT et,
  si Circle y publie un jeton officiel, USDC. À décider avant la mainnet.

## Tests du séquestre v2

```bash
cd contracts/escrow
npm install --ignore-workspace
npm run build
npm test            # 118 tests au total : 76 du v1 + 42 des coffres
```

Couverture des coffres : adresse prédite = adresse déployée, dépôt avant déploiement, déploiement idempotent et ouvert à
tous, paramètres immuables, release par l'arbitre seulement (étranger, vendeur, acheteur refusés), refund par n'importe qui
à l'échéance (bornes `deadline - 1` et `deadline`), refund par l'arbitre à tout moment, release après refund et refund
après release, double release, sous-dépôt (refus, complément, remboursement), surdépôt (excédent au vendeur), dépôt tardif
après dénouement, mauvais jeton (récupéré, jamais compté), jeton hors liste blanche, adresses nulles, montant nul, jetons
sans valeur de retour, qui renvoient `false`, menteur, réentrance pendant `release` et pendant `refund`, appel direct du
coffre refusé, destinations impossibles (paramètres falsifiés = autre coffre vide), fuzz « les fonds ne vont qu'à
l'acheteur ou au vendeur ».

**Recoupement avec l'API** : `test_crossCheckVector` fige une adresse (préfixes `0xff` et `0x41`) pour des paramètres
donnés ; `apps/api/test/vault-address.test.ts` recalcule la même adresse hors chaîne (viem) et compare aussi le hash du code
d'init avec le bytecode compilé. Si le contrat change : relancer `npm test`, lire la nouvelle valeur, la reporter dans les
deux tests et dans `ZEDEX_VAULT_INIT_CODE_HASH`.

## Déploiement sur TRON Nile (testnet)

Rien n'est déployé depuis ce dépôt. Étapes, dans l'ordre :

1. `cp tron.env.example .env.tron` puis renseigner `DEPLOYER_PRIVATE_KEY` (clé **jetable**, alimentée en TRX de test via le
   faucet Nile) et `TOKENS` (adresses base58 des jetons de test à 6 décimales de Nile ; les vérifier sur nile.tronscan.org).
2. `npm run build`, puis `node --env-file=.env.tron scripts/deploy-vault-tron.mjs` : **simulation** (affiche le réseau, les
   jetons et le `VAULT_INIT_CODE_HASH`). Aucun envoi.
3. `node --env-file=.env.tron scripts/deploy-vault-tron.mjs --broadcast` : déploie `ZedexVaultFactory` (préfixe `0x41`),
   attend la confirmation et **recontrôle** le hash et le préfixe lus sur la chaîne.
   Le script refuse l'hôte mainnet sans `CONFIRM_MAINNET=yes` (et il n'y en aura pas avant l'audit).
4. Côté API : renseigner dans Admin > Intégrations > Blockchain `tronRpcUrl` (Nile), `tronVaultFactoryAddress`,
   `tronVaultInitCodeHash`, `tronUsdtAddress`, `arbiterAddresses` (première adresse TRON valide) ; garder `crypto.escrowMode = wallet`
   ailleurs qu'en test.
5. Rejouer sur Nile : dépôt exact, sous-dépôt, surdépôt, mauvais jeton, release par la permission multisig de l'arbitre,
   refund à l'échéance par un compte quelconque, et **mesurer l'énergie** de chaque cas.
6. Vérifier que `predict` (appel constant `predict(Params)` sur la fabrique) donne la même adresse que
   `computeVaultAddress` de l'API pour un jeu de paramètres réel ; l'API refuse de dénouer si son adresse stockée ne se
   recalcule pas, mais ce contrôle sur Nile est à faire une fois à la main.
7. Arbitre : permission multisig native de TRON (2 sur 3) sur un compte dédié, qui sera `arbiter` dans les coffres ;
   un signataire externe enregistré côté API envoie `release` / `refund` signés par ce multisig.


## Testnets, jetons de test et licence

- Licence : **MIT** (voir `LICENSE`), identifiant `SPDX-License-Identifier: MIT` dans chaque contrat.
- `src/test-tokens/ZedexTestToken.sol` : « Test USDT (Zedex) » et « Test USDC (Zedex) », 6 décimales, **sans aucune valeur**,
  robinet public `faucet(address)` (1 000 jetons par adresse et par jour, sans CAPTCHA). À ne jamais autoriser dans une fabrique de mainnet.
- `scripts/deploy-testnet.mjs` déploie les jetons de test puis la fabrique sur TRON Nile ou Celo Sepolia (jamais sur mainnet).
  Les adresses, transactions et liens d'explorateur sont dans `DEPLOYMENTS.md` et `deployments/*.json`.
- La fabrique est la même sur TRON et sur les EVM : seul le préfixe CREATE2 change (`0x41` sur TRON, `0xff` ailleurs, fixé au déploiement).
