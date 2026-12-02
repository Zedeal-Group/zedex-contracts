// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ZedexVault} from "./ZedexVault.sol";

/// Fabrique de coffres Zedex : calcule l'adresse déterministe (CREATE2) du coffre d'un échange et le
/// déploie au moment du dénouement. Sans administrateur, sans proxy, sans commission, sans possibilité
/// de modifier quoi que ce soit après le déploiement.
///
/// Adresse du coffre = derniers 20 octets de keccak256(P ++ fabrique ++ sel ++ keccak256(code d'init du coffre))
/// avec P = 0xff sur les EVM et P = 0x41 sur TRON (voir README, section TVM). Le sel est
/// keccak256(abi.encode(Params)) : l'adresse engage donc l'identifiant d'échange, le jeton, l'acheteur,
/// l'adresse de remboursement du vendeur, l'arbitre, le montant et l'échéance.
/// Le code d'init du coffre est constant (pas d'argument de constructeur) : le calcul hors chaîne n'a
/// besoin que de `VAULT_INIT_CODE_HASH`.
contract ZedexVaultFactory {
    struct Params {
        bytes32 exchangeId; // identifiant imprévisible de l'échange (hash côté serveur)
        address token; // USDT ou USDC (liste blanche fixée au déploiement)
        address buyer; // seule destination d'un release
        address sellerRefund; // seule destination d'un remboursement
        address arbiter; // multisig 2 sur 3 : release, refund à tout moment
        uint256 amount; // montant exact convenu (unités du jeton, 6 décimales)
        uint64 deadline; // après cette date, n'importe qui peut rembourser le vendeur
    }

    /// 0xff (EVM) ou 0x41 (TRON), fixé au déploiement.
    bytes1 public immutable CREATE2_PREFIX;
    bytes32 public immutable VAULT_INIT_CODE_HASH;
    mapping(address => bool) public isAllowedToken;

    // Paramètres en cours de création, lus par le constructeur du coffre (puis effacés).
    Params private _pending;

    event VaultDeployed(
        bytes32 indexed exchangeId,
        address indexed vault,
        address token,
        address buyer,
        address sellerRefund,
        address arbiter,
        uint256 amount,
        uint64 deadline
    );

    error BadPrefix();
    error NoTokens();
    error TokenNotAllowed();
    error ZeroAddress();
    error ZeroAmount();
    error PredictionMismatch();

    constructor(bytes1 create2Prefix, address[] memory allowedTokens) {
        if (create2Prefix != 0xff && create2Prefix != 0x41) revert BadPrefix();
        if (allowedTokens.length == 0 || allowedTokens.length > 8) revert NoTokens();
        CREATE2_PREFIX = create2Prefix;
        VAULT_INIT_CODE_HASH = keccak256(type(ZedexVault).creationCode);
        for (uint256 i = 0; i < allowedTokens.length; i++) {
            if (allowedTokens[i] == address(0)) revert ZeroAddress();
            isAllowedToken[allowedTokens[i]] = true;
        }
    }

    // ── Adresse déterministe ───────────────────────────────────────────

    function saltOf(Params memory p) public pure returns (bytes32) {
        return keccak256(abi.encode(p));
    }

    /// Adresse (20 octets ; sur TRON, ajouter le préfixe 0x41 pour la forme base58) du coffre de l'échange.
    function predict(Params memory p) public view returns (address) {
        return address(
            uint160(uint256(keccak256(abi.encodePacked(CREATE2_PREFIX, address(this), saltOf(p), VAULT_INIT_CODE_HASH))))
        );
    }

    function isDeployed(Params memory p) public view returns (bool) {
        return predict(p).code.length > 0;
    }

    /// Lu par le constructeur du coffre.
    function pending()
        external
        view
        returns (
            bytes32 exchangeId,
            address token,
            address buyer,
            address sellerRefund,
            address arbiter,
            uint256 amount,
            uint64 deadline
        )
    {
        Params storage p = _pending;
        return (p.exchangeId, p.token, p.buyer, p.sellerRefund, p.arbiter, p.amount, p.deadline);
    }

    // ── Déploiement et dénouement ──────────────────────────────────────

    /// Déploie le coffre (n'importe qui peut le faire ; sans effet s'il existe déjà).
    function deploy(Params calldata p) external returns (address) {
        return _ensure(p);
    }

    /// Arbitre : l'acheteur reçoit `amount`, le surplus éventuel retourne au vendeur.
    function release(Params calldata p) external {
        ZedexVault(_ensure(p)).release(msg.sender);
    }

    /// Tout le solde au vendeur. Arbitre à tout moment ; n'importe qui après l'échéance.
    function refund(Params calldata p) external {
        ZedexVault(_ensure(p)).refund(msg.sender);
    }

    /// N'importe qui : un autre jeton envoyé par erreur retourne à l'adresse de remboursement du vendeur.
    function recoverToken(Params calldata p, address otherToken) external {
        ZedexVault(_ensure(p)).recoverToken(otherToken);
    }

    function _ensure(Params calldata p) private returns (address vault) {
        if (!isAllowedToken[p.token]) revert TokenNotAllowed();
        if (p.buyer == address(0) || p.sellerRefund == address(0) || p.arbiter == address(0)) revert ZeroAddress();
        if (p.amount == 0) revert ZeroAmount();
        address predicted = predict(p);
        if (predicted.code.length > 0) return predicted;
        _pending = p;
        vault = address(new ZedexVault{salt: saltOf(p)}());
        delete _pending;
        if (vault != predicted) revert PredictionMismatch();
        emit VaultDeployed(p.exchangeId, vault, p.token, p.buyer, p.sellerRefund, p.arbiter, p.amount, p.deadline);
    }
}
