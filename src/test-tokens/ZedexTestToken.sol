// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// JETON DE TEST, SANS AUCUNE VALEUR. Uniquement pour les testnets (TRON Nile, Celo Sepolia) : permet de
/// tester le séquestre Zedex sans faucet à CAPTCHA. 6 décimales, comme l'USDT et l'USDC réels.
/// N'importe qui peut obtenir `FAUCET_AMOUNT` jetons pour une adresse, une fois par `FAUCET_INTERVAL`.
/// Ne jamais autoriser ce contrat dans une fabrique de mainnet.
contract ZedexTestToken is ERC20 {
    uint256 public constant FAUCET_AMOUNT = 1_000 * 1e6;
    uint256 public constant FAUCET_INTERVAL = 1 days;

    /// Dernier appel du robinet pour chaque adresse (0 = jamais).
    mapping(address => uint256) public lastFaucet;

    error FaucetTooSoon(uint256 availableAt);

    constructor(string memory name_, string memory symbol_) ERC20(name_, symbol_) {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    /// Crée `FAUCET_AMOUNT` jetons de test pour `to` (au plus une fois par jour et par adresse).
    function faucet(address to) external {
        uint256 last = lastFaucet[to];
        if (last != 0 && block.timestamp < last + FAUCET_INTERVAL) revert FaucetTooSoon(last + FAUCET_INTERVAL);
        lastFaucet[to] = block.timestamp;
        _mint(to, FAUCET_AMOUNT);
    }
}
