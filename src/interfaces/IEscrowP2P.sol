// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// Séquestre P2P : bloque les stablecoins du vendeur pendant que
/// l'acheteur paie hors blockchain (mobile money, virement).
/// Interface reprise telle quelle de la spécification, chapitre 10.3.
interface IEscrowP2P {
    enum State { None, Locked, Paid, Released, Refunded, Disputed }

    /// Le vendeur bloque `amount` plus la commission pour l'échange `id`.
    /// Il doit d'abord autoriser ce contrat sur le jeton (approve).
    function lock(bytes32 id, address buyer, address token, uint256 amount, uint64 payDeadline) external;

    /// L'acheteur (ou l'appli pour lui) déclare avoir payé.
    /// À partir de là, le vendeur ne peut plus se rembourser seul.
    function markPaid(bytes32 id) external;

    /// Avant paiement : annulation, tout revient au vendeur.
    function cancel(bytes32 id) external;

    /// Le vendeur confirme la réception : `amount` va à l'acheteur,
    /// la commission va à la trésorerie.
    function release(bytes32 id) external;

    /// Délai dépassé sans paiement déclaré : tout revient au vendeur.
    function refund(bytes32 id) external;

    /// Après « payé », si le vendeur ne libère pas à temps.
    function openDispute(bytes32 id) external;

    /// Arbitre multisig uniquement, et seulement pour un échange en litige :
    /// les fonds vont à l'acheteur ou au vendeur, jamais ailleurs.
    function resolve(bytes32 id, bool toBuyer) external;

    event Locked(bytes32 indexed id, address seller, address buyer, uint256 amount, uint256 fee);
    event Paid(bytes32 indexed id);
    event Cancelled(bytes32 indexed id);
    event Released(bytes32 indexed id);
    event Refunded(bytes32 indexed id);
    event DisputeOpened(bytes32 indexed id, address by);
    event Resolved(bytes32 indexed id, bool toBuyer);
}
