// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IEscrowP2P} from "./interfaces/IEscrowP2P.sol";

/// @title EscrowP2P
/// @notice Séquestre Zedex pour les échanges crypto contre argent (type 3,
///         spécification 4.4 et chapitre 10). Le vendeur bloque ses stablecoins
///         pendant que l'acheteur paie hors blockchain.
/// @dev Garanties principales (spec 10.4) :
///      - aucun proxy, aucune fonction de retrait libre : les fonds ne
///        peuvent aller qu'à l'acheteur, au vendeur de l'échange ou, pour la
///        commission, à la trésorerie ;
///      - la clé opérateur (serveur) ne peut que déclarer un paiement,
///        annuler avant paiement ou ouvrir un litige ;
///      - la commission est fixée au blocage et plafonnée par MAX_FEE_BPS ;
///      - les paramètres ne changent qu'après un délai de 48 h (timelock) ;
///      - la pause d'urgence ne touche que les nouveaux blocages.
///
///      Adresse gelée par l'émetteur (liste noire Tether ou Circle) : le
///      transfert du jeton échoue et toute la transaction est annulée. L'état
///      de l'échange reste donc intact (les écritures d'état et le transfert
///      sont dans la même transaction) et l'échange passe en résolution
///      manuelle : voir le README, section "Adresse gelée".
contract EscrowP2P is IEscrowP2P, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /*//////////////////////////////////////////////////////////////
                                CONSTANTES
    //////////////////////////////////////////////////////////////*/

    /// @notice Plafond de la commission, en points de base (100 = 1 %). Spec 4.12 et 10.4.
    uint16 public constant MAX_FEE_BPS = 100;
    /// @notice Dénominateur des points de base.
    uint256 public constant BPS = 10_000;
    /// @notice Délai entre l'annonce et l'application d'un changement de paramètre (spec 10.4).
    uint64 public constant TIMELOCK_DELAY = 48 hours;
    /// @notice Bornes du délai de confirmation avant litige.
    uint32 public constant MIN_CONFIRM_WINDOW = 5 minutes;
    uint32 public constant MAX_CONFIRM_WINDOW = 7 days;

    /*//////////////////////////////////////////////////////////////
                                  TYPES
    //////////////////////////////////////////////////////////////*/

    /// @dev Quatre emplacements de stockage par échange :
    ///      slot 1 : seller (20) + payDeadline (8) + state (1) = 29 octets
    ///      slot 2 : buyer (20) + paidAt (8) + confirmWindow (4) = 32 octets
    ///      slot 3 : token (20)
    ///      slot 4 : amount (16) + fee (16)
    struct Escrow {
        address seller;
        uint64 payDeadline;
        State state;
        address buyer;
        uint64 paidAt;
        uint32 confirmWindow; // copie du paramètre au moment du blocage
        address token;
        uint128 amount;
        uint128 fee; // fixée au blocage, jamais modifiée ensuite
    }

    /// @dev Paramètres modifiables via le timelock.
    enum ParamKind { FeeBps, Treasury, ConfirmWindow, TokenAllowed, Operator }

    /*//////////////////////////////////////////////////////////////
                                 STOCKAGE
    //////////////////////////////////////////////////////////////*/

    /// @notice Arbitre (multisig 2 sur 3). Immuable : jamais remplaçable.
    address public immutable ARBITER;
    /// @notice Administrateur des paramètres (multisig). Ne peut jamais toucher aux fonds.
    address public immutable ADMIN;

    /// @notice Clé du serveur Zedex (markPaid, cancel, openDispute pour l'utilisateur).
    address public operator;
    /// @notice Destinataire des commissions.
    address public treasury;
    /// @notice Commission en points de base appliquée aux NOUVEAUX blocages.
    uint16 public feeBps;
    /// @notice Délai entre "payé" et la possibilité d'ouvrir un litige, pour les NOUVEAUX blocages.
    uint32 public confirmWindow;
    /// @notice Pause d'urgence : bloque seulement `lock`.
    bool public paused;

    /// @notice Jetons autorisés (USDT, USDC).
    mapping(address token => bool) public tokenAllowed;
    /// @notice Échanges par identifiant.
    mapping(bytes32 id => Escrow) internal _escrows;
    /// @notice Changements annoncés : hash du changement => date d'application possible (0 = non annoncé).
    mapping(bytes32 changeHash => uint64) public changeEta;

    /*//////////////////////////////////////////////////////////////
                              ÉVÉNEMENTS (admin)
    //////////////////////////////////////////////////////////////*/

    event ChangeAnnounced(bytes32 indexed changeHash, ParamKind kind, address addr, uint256 value, uint64 eta);
    event ChangeApplied(bytes32 indexed changeHash, ParamKind kind, address addr, uint256 value);
    event ChangeCancelled(bytes32 indexed changeHash);
    event PauseChanged(bool paused);

    /*//////////////////////////////////////////////////////////////
                                  ERREURS
    //////////////////////////////////////////////////////////////*/

    error NotSeller();
    error NotBuyerOrOperator();
    error NotParty();
    error NotArbiter();
    error NotAdmin();
    error WrongState(State current);
    error AlreadyExists();
    error ZeroAddress();
    error ZeroAmount();
    error AmountTooLarge();
    error BuyerIsSeller();
    error TokenNotAllowed();
    error DeadlineInPast();
    error PayDeadlinePassed();
    error DeadlineNotReached();
    error ConfirmWindowNotElapsed();
    error IsPaused();
    error FeeAboveCap();
    error ConfirmWindowOutOfRange();
    error TokenTransferMismatch();
    error AlreadyAnnounced();
    error NotAnnounced();
    error TimelockNotElapsed();
    error InvalidValue();

    /*//////////////////////////////////////////////////////////////
                               CONSTRUCTEUR
    //////////////////////////////////////////////////////////////*/

    /// @param admin_ multisig qui gère les paramètres via timelock.
    /// @param arbiter_ multisig 2 sur 3 qui tranche les litiges (immuable).
    /// @param operator_ clé du serveur Zedex.
    /// @param treasury_ adresse qui reçoit les commissions.
    /// @param feeBps_ commission initiale (au plus MAX_FEE_BPS).
    /// @param confirmWindow_ délai de confirmation initial, en secondes.
    /// @param tokens liste blanche initiale (USDT, USDC, 6 décimales).
    constructor(
        address admin_,
        address arbiter_,
        address operator_,
        address treasury_,
        uint16 feeBps_,
        uint32 confirmWindow_,
        address[] memory tokens
    ) {
        if (admin_ == address(0) || arbiter_ == address(0) || operator_ == address(0) || treasury_ == address(0)) {
            revert ZeroAddress();
        }
        if (feeBps_ > MAX_FEE_BPS) revert FeeAboveCap();
        if (confirmWindow_ < MIN_CONFIRM_WINDOW || confirmWindow_ > MAX_CONFIRM_WINDOW) {
            revert ConfirmWindowOutOfRange();
        }
        ADMIN = admin_;
        ARBITER = arbiter_;
        operator = operator_;
        treasury = treasury_;
        feeBps = feeBps_;
        confirmWindow = confirmWindow_;
        for (uint256 i; i < tokens.length; ++i) {
            if (tokens[i] == address(0)) revert ZeroAddress();
            tokenAllowed[tokens[i]] = true;
        }
    }

    /*//////////////////////////////////////////////////////////////
                              LECTURE
    //////////////////////////////////////////////////////////////*/

    /// @notice Retourne l'échange complet. L'état du séquestre est public (spec 10.6).
    function getEscrow(bytes32 id) external view returns (Escrow memory) {
        return _escrows[id];
    }

    /// @notice Commission qui serait prélevée sur `amount` avec le taux actuel.
    function quoteFee(uint256 amount) public view returns (uint256) {
        return (amount * feeBps) / BPS;
    }

    /*//////////////////////////////////////////////////////////////
                            CYCLE DE VIE
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IEscrowP2P
    /// @dev Appelé par le vendeur (msg.sender) après `approve(amount + fee)`.
    ///      La commission est calculée ici et stockée : un changement de taux
    ///      ultérieur ne la modifie pas (spec 4.12). Bloquée par la pause.
    function lock(bytes32 id, address buyer, address token, uint256 amount, uint64 payDeadline)
        external
        nonReentrant
    {
        if (paused) revert IsPaused();
        if (!tokenAllowed[token]) revert TokenNotAllowed();
        if (buyer == address(0)) revert ZeroAddress();
        if (buyer == msg.sender) revert BuyerIsSeller();
        if (amount == 0) revert ZeroAmount();
        if (amount > type(uint128).max) revert AmountTooLarge();
        if (payDeadline <= block.timestamp) revert DeadlineInPast();

        Escrow storage e = _escrows[id];
        if (e.state != State.None) revert AlreadyExists();

        uint256 fee = (amount * feeBps) / BPS;
        uint256 total = amount + fee;
        if (total > type(uint128).max) revert AmountTooLarge();

        // Effets avant l'interaction avec le jeton.
        e.seller = msg.sender;
        e.payDeadline = payDeadline;
        e.state = State.Locked;
        e.buyer = buyer;
        e.confirmWindow = confirmWindow;
        e.token = token;
        e.amount = uint128(amount);
        e.fee = uint128(fee);

        // Le contrat doit recevoir exactement `total` : on refuse un jeton qui
        // prélève une taxe de transfert, sinon la comptabilité serait fausse.
        uint256 balanceBefore = IERC20(token).balanceOf(address(this));
        IERC20(token).safeTransferFrom(msg.sender, address(this), total);
        if (IERC20(token).balanceOf(address(this)) - balanceBefore != total) revert TokenTransferMismatch();

        emit Locked(id, msg.sender, buyer, amount, fee);
    }

    /// @inheritdoc IEscrowP2P
    /// @dev Acheteur ou opérateur, avant la fin du délai de paiement. Après le
    ///      délai, le vendeur doit pouvoir appeler `refund` sans course.
    function markPaid(bytes32 id) external {
        Escrow storage e = _escrows[id];
        if (e.state != State.Locked) revert WrongState(e.state);
        if (msg.sender != e.buyer && msg.sender != operator) revert NotBuyerOrOperator();
        if (block.timestamp > e.payDeadline) revert PayDeadlinePassed();

        e.state = State.Paid;
        e.paidAt = uint64(block.timestamp);
        emit Paid(id);
    }

    /// @inheritdoc IEscrowP2P
    /// @dev Acheteur ou opérateur, état Locked seulement. Tout revient au vendeur.
    function cancel(bytes32 id) external nonReentrant {
        Escrow storage e = _escrows[id];
        if (e.state != State.Locked) revert WrongState(e.state);
        if (msg.sender != e.buyer && msg.sender != operator) revert NotBuyerOrOperator();

        e.state = State.Refunded;
        IERC20(e.token).safeTransfer(e.seller, uint256(e.amount) + e.fee);
        emit Cancelled(id);
    }

    /// @inheritdoc IEscrowP2P
    /// @dev Vendeur seulement, depuis Locked ou Paid (le vendeur peut aussi
    ///      libérer avant "payé" s'il a vu l'argent arriver). `amount` à l'acheteur, `fee` à la trésorerie.
    function release(bytes32 id) external nonReentrant {
        Escrow storage e = _escrows[id];
        State s = e.state;
        if (s != State.Paid && s != State.Locked) revert WrongState(s);
        if (msg.sender != e.seller) revert NotSeller();

        e.state = State.Released;
        _payToBuyer(e);
        emit Released(id);
    }

    /// @inheritdoc IEscrowP2P
    /// @dev N'importe qui, seulement en Locked et après `payDeadline`.
    function refund(bytes32 id) external nonReentrant {
        Escrow storage e = _escrows[id];
        if (e.state != State.Locked) revert WrongState(e.state);
        if (block.timestamp <= e.payDeadline) revert DeadlineNotReached();

        e.state = State.Refunded;
        IERC20(e.token).safeTransfer(e.seller, uint256(e.amount) + e.fee);
        emit Refunded(id);
    }

    /// @inheritdoc IEscrowP2P
    /// @dev Acheteur, vendeur ou opérateur, seulement en Paid et une fois le
    ///      délai de confirmation écoulé depuis `paidAt`.
    function openDispute(bytes32 id) external {
        Escrow storage e = _escrows[id];
        if (e.state != State.Paid) revert WrongState(e.state);
        if (msg.sender != e.buyer && msg.sender != e.seller && msg.sender != operator) revert NotParty();
        if (block.timestamp < uint256(e.paidAt) + e.confirmWindow) revert ConfirmWindowNotElapsed();

        e.state = State.Disputed;
        emit DisputeOpened(id, msg.sender);
    }

    /// @inheritdoc IEscrowP2P
    /// @dev Arbitre seulement, état Disputed seulement. Destinations fermées :
    ///      acheteur (+ commission à la trésorerie) ou vendeur (tout).
    function resolve(bytes32 id, bool toBuyer) external nonReentrant {
        if (msg.sender != ARBITER) revert NotArbiter();
        Escrow storage e = _escrows[id];
        if (e.state != State.Disputed) revert WrongState(e.state);

        if (toBuyer) {
            e.state = State.Released;
            _payToBuyer(e);
        } else {
            e.state = State.Refunded;
            IERC20(e.token).safeTransfer(e.seller, uint256(e.amount) + e.fee);
        }
        emit Resolved(id, toBuyer);
    }

    /// @dev Versement à l'acheteur et à la trésorerie. La trésorerie est lue au
    ///      moment du paiement : si son adresse était gelée par l'émetteur, un
    ///      changement de trésorerie (timelock) débloque aussi les échanges en cours.
    function _payToBuyer(Escrow storage e) private {
        IERC20 token = IERC20(e.token);
        token.safeTransfer(e.buyer, e.amount);
        if (e.fee != 0) token.safeTransfer(treasury, e.fee);
    }

    /*//////////////////////////////////////////////////////////////
                         PAUSE D'URGENCE (nouveaux blocages)
    //////////////////////////////////////////////////////////////*/

    /// @notice Suspend ou rétablit les nouveaux blocages. Ne touche jamais aux échanges existants.
    function setPaused(bool value) external {
        if (msg.sender != ADMIN) revert NotAdmin();
        paused = value;
        emit PauseChanged(value);
    }

    /*//////////////////////////////////////////////////////////////
                       PARAMÈTRES AVEC TIMELOCK (48 h)
    //////////////////////////////////////////////////////////////*/

    /// @notice Annonce un changement de paramètre, applicable après TIMELOCK_DELAY.
    /// @param kind paramètre visé.
    /// @param addr adresse (Treasury, Operator, TokenAllowed), sinon address(0).
    /// @param value valeur (FeeBps, ConfirmWindow, TokenAllowed : 1 autorise, 0 retire), sinon 0.
    function announceChange(ParamKind kind, address addr, uint256 value) external returns (bytes32 h) {
        if (msg.sender != ADMIN) revert NotAdmin();
        _validate(kind, addr, value);
        h = keccak256(abi.encode(kind, addr, value));
        if (changeEta[h] != 0) revert AlreadyAnnounced();
        uint64 eta = uint64(block.timestamp) + TIMELOCK_DELAY;
        changeEta[h] = eta;
        emit ChangeAnnounced(h, kind, addr, value, eta);
    }

    /// @notice Annule un changement annoncé.
    function cancelChange(ParamKind kind, address addr, uint256 value) external {
        if (msg.sender != ADMIN) revert NotAdmin();
        bytes32 h = keccak256(abi.encode(kind, addr, value));
        if (changeEta[h] == 0) revert NotAnnounced();
        delete changeEta[h];
        emit ChangeCancelled(h);
    }

    /// @notice Applique un changement annoncé depuis au moins TIMELOCK_DELAY.
    ///         Ne vaut que pour les nouveaux échanges (les échanges en cours gardent
    ///         leur commission, leur jeton et leur délai ; voir `_payToBuyer` pour la trésorerie).
    function applyChange(ParamKind kind, address addr, uint256 value) external {
        if (msg.sender != ADMIN) revert NotAdmin();
        bytes32 h = keccak256(abi.encode(kind, addr, value));
        uint64 eta = changeEta[h];
        if (eta == 0) revert NotAnnounced();
        if (block.timestamp < eta) revert TimelockNotElapsed();
        _validate(kind, addr, value);
        delete changeEta[h];

        if (kind == ParamKind.FeeBps) feeBps = uint16(value);
        else if (kind == ParamKind.Treasury) treasury = addr;
        else if (kind == ParamKind.ConfirmWindow) confirmWindow = uint32(value);
        else if (kind == ParamKind.TokenAllowed) tokenAllowed[addr] = value == 1;
        else operator = addr;

        emit ChangeApplied(h, kind, addr, value);
    }

    /// @dev Contrôles communs à l'annonce et à l'application.
    function _validate(ParamKind kind, address addr, uint256 value) private pure {
        if (kind == ParamKind.FeeBps) {
            if (value > MAX_FEE_BPS) revert FeeAboveCap();
        } else if (kind == ParamKind.ConfirmWindow) {
            if (value < MIN_CONFIRM_WINDOW || value > MAX_CONFIRM_WINDOW) revert ConfirmWindowOutOfRange();
        } else if (kind == ParamKind.TokenAllowed) {
            if (addr == address(0)) revert ZeroAddress();
            if (value > 1) revert InvalidValue();
        } else {
            // Treasury et Operator ne peuvent pas être l'adresse zéro.
            if (addr == address(0)) revert ZeroAddress();
        }
    }
}
