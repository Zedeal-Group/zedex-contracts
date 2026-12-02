// Migration TronBox : les adresses TRON doivent être converties en hexadécimal
// (tronWeb.address.toHex) si le déploiement échoue sur le format.
// Variables : ADMIN, ARBITER, OPERATOR, TREASURY (adresses base58), USDT_TRON (TR7NHq...).
const EscrowP2P = artifacts.require('EscrowP2P');

module.exports = function (deployer) {
  const hex = (a) => tronWeb.address.toHex(a).replace(/^41/, '0x');
  deployer.deploy(
    EscrowP2P,
    hex(process.env.ADMIN),
    hex(process.env.ARBITER), // permission multisig native 2 sur 3
    hex(process.env.OPERATOR),
    hex(process.env.TREASURY),
    50, // 0,5 %
    1800, // 30 minutes
    [hex(process.env.USDT_TRON)] // USDT natif seulement : pas d'USDC sur TRON (spec 10.1)
  );
};
