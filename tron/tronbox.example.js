// Exemple de configuration TronBox pour le séquestre Zedex (spec 10.5).
// Copier dans un projet TronBox, y placer src/EscrowP2P.sol, interfaces/ et la
// dépendance OpenZeppelin 5.x, puis renseigner les variables d'environnement.
// Aucune clé privée dans le dépôt : PRIVATE_KEY_NILE / PRIVATE_KEY_MAINNET viennent de l'environnement du déployeur.
module.exports = {
  networks: {
    nile: {
      // Testnet Nile : à utiliser avant toute production.
      privateKey: process.env.PRIVATE_KEY_NILE,
      userFeePercentage: 0, // consume_user_resource_percent = 0 : la plateforme paie l'énergie
      feeLimit: 1_500_000_000, // 1500 TRX max par déploiement
      originEnergyLimit: 10_000_000, // énergie max prise en charge par la plateforme par appel
      fullHost: 'https://nile.trongrid.io',
      network_id: '3'
    },
    mainnet: {
      privateKey: process.env.PRIVATE_KEY_MAINNET,
      userFeePercentage: 0,
      feeLimit: 1_500_000_000,
      originEnergyLimit: 10_000_000,
      fullHost: 'https://api.trongrid.io',
      network_id: '1'
    }
  },
  compilers: {
    solc: {
      // Paris (sans PUSH0) pour rester compatible avec la TVM.
      version: '0.8.25',
      settings: { optimizer: { enabled: true, runs: 200 }, evmVersion: 'paris' }
    }
  }
};
