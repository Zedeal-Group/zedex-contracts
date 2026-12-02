// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// Jeton ERC-20 standard à 6 décimales (comme USDC), pour les tests.
contract MockERC20 {
    string public name;
    string public symbol;
    uint8 public constant decimals = 6;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    constructor(string memory n, string memory s) {
        name = n;
        symbol = s;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
        emit Transfer(address(0), to, amount);
    }

    function approve(address spender, uint256 amount) external virtual returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external virtual returns (bool) {
        _move(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external virtual returns (bool) {
        uint256 a = allowance[from][msg.sender];
        if (a != type(uint256).max) {
            require(a >= amount, "allowance");
            allowance[from][msg.sender] = a - amount;
        }
        _move(from, to, amount);
        return true;
    }

    function _move(address from, address to, uint256 amount) internal virtual {
        require(balanceOf[from] >= amount, "balance");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
    }
}

/// Imite l'USDT : transfer, transferFrom et approve ne renvoient AUCUNE valeur
/// (jeton non standard). SafeERC20 doit quand même fonctionner.
contract MockUSDTNoReturn {
    string public constant name = "Tether (mock)";
    string public constant symbol = "USDT";
    uint8 public constant decimals = 6;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external {
        allowance[msg.sender][spender] = amount;
    }

    function transfer(address to, uint256 amount) external {
        require(balanceOf[msg.sender] >= amount, "balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
    }

    function transferFrom(address from, address to, uint256 amount) external {
        require(allowance[from][msg.sender] >= amount, "allowance");
        require(balanceOf[from] >= amount, "balance");
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
    }
}

/// Jeton avec liste noire de l'émetteur : tout transfert depuis ou vers une adresse gelée échoue.
contract MockBlacklistToken is MockERC20 {
    mapping(address => bool) public blacklisted;

    constructor() MockERC20("Blacklist USD", "BUSD") {}

    function setBlacklisted(address a, bool v) external {
        blacklisted[a] = v;
    }

    function _move(address from, address to, uint256 amount) internal override {
        require(!blacklisted[from] && !blacklisted[to], "blacklisted");
        super._move(from, to, amount);
    }
}

/// Jeton qui prélève une taxe de 1 % sur chaque transfert (non supporté : le contrat doit refuser).
contract MockFeeOnTransferToken is MockERC20 {
    constructor() MockERC20("Taxed USD", "TUSD") {}

    function _move(address from, address to, uint256 amount) internal override {
        require(balanceOf[from] >= amount, "balance");
        uint256 tax = amount / 100;
        balanceOf[from] -= amount;
        balanceOf[to] += amount - tax;
        totalSupply -= tax;
    }
}

/// Jeton malveillant : pendant un transfert sortant du séquestre, il rappelle le
/// séquestre (tentative de réentrance) avec les données préparées par le test.
contract MockReentrantToken is MockERC20 {
    address public target;
    bytes public payload;
    bool public armed;
    bool public reenterSucceeded;
    bool public reenterAttempted;

    constructor() MockERC20("Evil USD", "EVIL") {}

    function arm(address target_, bytes calldata payload_) external {
        target = target_;
        payload = payload_;
        armed = true;
    }

    function _move(address from, address to, uint256 amount) internal override {
        super._move(from, to, amount);
        // On ne rappelle que lors d'un transfert sortant du séquestre.
        if (armed && from == target) {
            armed = false; // une seule tentative
            reenterAttempted = true;
            (bool ok,) = target.call(payload);
            reenterSucceeded = ok;
        }
    }
}
