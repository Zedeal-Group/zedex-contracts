// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

interface IZedexVaultFactory {
    /// Paramètres du coffre en cours de création (lus par le constructeur du coffre).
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
        );
}

/// Coffre à usage unique d'UN échange crypto Zedex (un seul jeton TRC-20/ERC-20 : USDT ou USDC).
///
/// Il est créé par `ZedexVaultFactory` à une adresse déterministe (CREATE2) que le vendeur connaît avant
/// le déploiement : il y envoie ses jetons depuis n'importe où (Binance, Trust Wallet...). Le coffre ne
/// peut être déployé qu'au moment du dénouement.
///
/// Règles gravées dans le code (aucun administrateur, aucun proxy, aucune commission) :
///  - les jetons ne peuvent partir QUE vers `BUYER` (release) ou `SELLER_REFUND` (refund / surplus / récupération) ;
///  - `release` : l'arbitre seulement, et seulement si le solde couvre `AMOUNT` ; l'acheteur reçoit `AMOUNT`,
///    le surplus éventuel retourne au vendeur ;
///  - `refund` : l'arbitre à tout moment, n'importe qui après `DEADLINE` (ou une fois le coffre dénoué) ;
///    tout le solde va au vendeur ;
///  - `recoverToken` : n'importe qui, un AUTRE jeton envoyé par erreur retourne au vendeur.
/// Seule la fabrique (immuable, sans administrateur) peut appeler le coffre ; elle lui transmet l'appelant d'origine.
contract ZedexVault {
    address public immutable FACTORY;
    bytes32 public immutable EXCHANGE_ID;
    address public immutable TOKEN;
    address public immutable BUYER;
    address public immutable SELLER_REFUND;
    address public immutable ARBITER;
    uint256 public immutable AMOUNT;
    uint64 public immutable DEADLINE;

    /// Vrai dès que le coffre a été dénoué (release ou refund). Ensuite, tout solde restant (dépôt tardif)
    /// peut être renvoyé au vendeur par n'importe qui.
    bool public settled;
    bool private _busy;

    event Released(bytes32 indexed exchangeId, address indexed buyer, uint256 toBuyer, uint256 surplusToSeller);
    event Refunded(bytes32 indexed exchangeId, address indexed sellerRefund, uint256 amount, address indexed caller);
    event TokenRecovered(bytes32 indexed exchangeId, address indexed token, address indexed to, uint256 amount);

    error NotFactory();
    error NotArbiter();
    error AlreadySettled();
    error Underfunded(uint256 balance, uint256 required);
    error NothingToSend();
    error NotYetRefundable();
    error SameToken();
    error TransferFailed();
    error Reentrancy();

    constructor() {
        FACTORY = msg.sender;
        (
            bytes32 id,
            address token,
            address buyer,
            address sellerRefund,
            address arbiter,
            uint256 amount,
            uint64 deadline
        ) = IZedexVaultFactory(msg.sender).pending();
        EXCHANGE_ID = id;
        TOKEN = token;
        BUYER = buyer;
        SELLER_REFUND = sellerRefund;
        ARBITER = arbiter;
        AMOUNT = amount;
        DEADLINE = deadline;
    }

    modifier onlyFactory() {
        if (msg.sender != FACTORY) revert NotFactory();
        _;
    }

    modifier nonReentrant() {
        if (_busy) revert Reentrancy();
        _busy = true;
        _;
        _busy = false;
    }

    /// Solde actuel du jeton de l'échange.
    function balance() public view returns (uint256) {
        return _balanceOf(TOKEN);
    }

    /// Libère `AMOUNT` à l'acheteur (surplus au vendeur). `caller` = appelant de la fabrique : l'arbitre.
    function release(address caller) external onlyFactory nonReentrant {
        if (caller != ARBITER) revert NotArbiter();
        if (settled) revert AlreadySettled();
        uint256 bal = _balanceOf(TOKEN);
        if (bal < AMOUNT) revert Underfunded(bal, AMOUNT);
        settled = true; // état mis à jour avant tout transfert
        uint256 surplus = bal - AMOUNT;
        _send(TOKEN, BUYER, AMOUNT);
        _send(TOKEN, SELLER_REFUND, surplus);
        emit Released(EXCHANGE_ID, BUYER, AMOUNT, surplus);
    }

    /// Rend tout le solde au vendeur. Arbitre : à tout moment ; n'importe qui : après `DEADLINE`
    /// ou une fois le coffre dénoué (dépôt tardif).
    function refund(address caller) external onlyFactory nonReentrant {
        if (!(caller == ARBITER || settled || block.timestamp >= DEADLINE)) revert NotYetRefundable();
        uint256 bal = _balanceOf(TOKEN);
        if (bal == 0) revert NothingToSend();
        settled = true;
        _send(TOKEN, SELLER_REFUND, bal);
        emit Refunded(EXCHANGE_ID, SELLER_REFUND, bal, caller);
    }

    /// Un autre jeton envoyé par erreur : tout le solde va à l'adresse de remboursement du vendeur.
    function recoverToken(address other) external onlyFactory nonReentrant {
        if (other == TOKEN) revert SameToken();
        uint256 bal = _balanceOf(other);
        if (bal == 0) revert NothingToSend();
        _send(other, SELLER_REFUND, bal);
        emit TokenRecovered(EXCHANGE_ID, other, SELLER_REFUND, bal);
    }

    function _balanceOf(address token) private view returns (uint256) {
        (bool ok, bytes memory ret) = token.staticcall(abi.encodeWithSelector(0x70a08231, address(this)));
        if (!ok || ret.length < 32) revert TransferFailed();
        return abi.decode(ret, (uint256));
    }

    /// Transfert tolérant aux jetons non standards (l'USDT TRC-20 ne renvoie pas toujours `true`, certains
    /// renvoient `false` en ayant réussi) : la valeur de retour est ignorée, SEULE la variation de solde
    /// du coffre fait foi (elle doit être exactement `value`).
    function _send(address token, address to, uint256 value) private {
        if (value == 0) return;
        uint256 before = _balanceOf(token);
        (bool ok,) = token.call(abi.encodeWithSelector(0xa9059cbb, to, value));
        if (!ok) revert TransferFailed();
        uint256 afterBal = _balanceOf(token);
        if (afterBal > before || before - afterBal != value) revert TransferFailed();
    }
}
