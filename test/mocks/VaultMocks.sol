// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// Imite l'USDT de TRON : `transfer` ne renvoie rien (jeton non standard).
contract MockTronUSDT {
    string public constant name = "Tether (mock TRON)";
    uint8 public constant decimals = 6;
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external {
        require(balanceOf[msg.sender] >= amount, "balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
    }
}

/// Renvoie `false` alors que le transfert a bien eu lieu (comportement vu sur certains jetons TRON).
contract MockFalseReturnToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return false;
    }
}

/// Menteur : renvoie `true` sans rien déplacer. Le coffre doit refuser (variation de solde nulle).
contract MockLyingToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address, uint256) external pure returns (bool) {
        return true;
    }
}

/// Jeton qui rappelle une cible pendant un transfert sortant du coffre (tentative de réentrance).
contract MockReentrantVaultToken {
    mapping(address => uint256) public balanceOf;
    address public vault;
    address public target;
    bytes public payload;
    bool public attempted;
    bool public reenterSucceeded;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function arm(address vault_, address target_, bytes calldata payload_) external {
        vault = vault_;
        target = target_;
        payload = payload_;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        if (msg.sender == vault && !attempted) {
            attempted = true;
            (bool ok,) = target.call(payload);
            reenterSucceeded = ok;
        }
        return true;
    }
}
