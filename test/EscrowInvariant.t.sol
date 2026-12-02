// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {EscrowP2P} from "../src/EscrowP2P.sol";
import {IEscrowP2P} from "../src/interfaces/IEscrowP2P.sol";
import {MockERC20} from "./mocks/Mocks.sol";

/// Gestionnaire qui joue des actions aléatoires (dont des appels interdits) sur le séquestre.
contract EscrowHandler is Test {
    EscrowP2P public immutable escrow;
    MockERC20 public immutable usdt;
    MockERC20 public immutable usdc;
    address public immutable arbiter;
    address public immutable operator;
    address public immutable admin;

    address[] public sellers;
    address[] public buyers;
    bytes32[] public ids;
    mapping(bytes32 => bool) public known;

    uint256 public lockedTotalUsdt; // somme (amount + fee) des échanges ouverts
    uint256 public lockedTotalUsdc;
    uint256 public toBuyerTotal; // pour vérifier que seuls acheteur, vendeur et trésorerie reçoivent
    uint256 public nonce;

    constructor(EscrowP2P e, MockERC20 a, MockERC20 b, address arbiter_, address operator_, address admin_) {
        escrow = e;
        usdt = a;
        usdc = b;
        arbiter = arbiter_;
        operator = operator_;
        admin = admin_;
        for (uint256 i; i < 3; ++i) {
            address s = makeAddr(string.concat("s", vm.toString(i)));
            address by = makeAddr(string.concat("b", vm.toString(i)));
            sellers.push(s);
            buyers.push(by);
            usdt.mint(s, 1e15);
            usdc.mint(s, 1e15);
            vm.startPrank(s);
            usdt.approve(address(e), type(uint256).max);
            usdc.approve(address(e), type(uint256).max);
            vm.stopPrank();
        }
    }

    function idsLength() external view returns (uint256) {
        return ids.length;
    }

    function _pick(uint256 seed) internal view returns (bytes32) {
        return ids[seed % ids.length];
    }

    function _open(IEscrowP2P.State s) internal pure returns (bool) {
        return s == IEscrowP2P.State.Locked || s == IEscrowP2P.State.Paid || s == IEscrowP2P.State.Disputed;
    }

    function _close(bytes32 id) internal {
        EscrowP2P.Escrow memory e = escrow.getEscrow(id);
        uint256 t = uint256(e.amount) + e.fee;
        if (e.token == address(usdt)) lockedTotalUsdt -= t;
        else lockedTotalUsdc -= t;
    }

    function lock(uint256 sellerSeed, uint256 buyerSeed, bool useUsdc, uint256 amount, uint64 delta) external {
        amount = bound(amount, 1, 1e12);
        delta = uint64(bound(delta, 1, 3 days));
        address s = sellers[sellerSeed % 3];
        address by = buyers[buyerSeed % 3];
        bytes32 id = keccak256(abi.encode(++nonce));
        MockERC20 t = useUsdc ? usdc : usdt;
        vm.prank(s);
        escrow.lock(id, by, address(t), amount, uint64(block.timestamp) + delta);
        ids.push(id);
        uint256 total = amount + (amount * escrow.feeBps()) / 10_000;
        if (useUsdc) lockedTotalUsdc += total;
        else lockedTotalUsdt += total;
    }

    function markPaid(uint256 seed, bool byOperator) external {
        if (ids.length == 0) return;
        bytes32 id = _pick(seed);
        EscrowP2P.Escrow memory e = escrow.getEscrow(id);
        vm.prank(byOperator ? operator : e.buyer);
        try escrow.markPaid(id) {} catch {}
    }

    function cancel(uint256 seed, bool byOperator) external {
        if (ids.length == 0) return;
        bytes32 id = _pick(seed);
        EscrowP2P.Escrow memory e = escrow.getEscrow(id);
        bool open = _open(e.state);
        vm.prank(byOperator ? operator : e.buyer);
        try escrow.cancel(id) {
            if (open) _close(id);
        } catch {}
    }

    function release(uint256 seed) external {
        if (ids.length == 0) return;
        bytes32 id = _pick(seed);
        EscrowP2P.Escrow memory e = escrow.getEscrow(id);
        vm.prank(e.seller);
        try escrow.release(id) {
            _close(id);
        } catch {}
    }

    function refund(uint256 seed) external {
        if (ids.length == 0) return;
        bytes32 id = _pick(seed);
        try escrow.refund(id) {
            _close(id);
        } catch {}
    }

    function openDispute(uint256 seed) external {
        if (ids.length == 0) return;
        bytes32 id = _pick(seed);
        EscrowP2P.Escrow memory e = escrow.getEscrow(id);
        vm.prank(e.buyer);
        try escrow.openDispute(id) {} catch {}
    }

    function resolve(uint256 seed, bool toBuyer) external {
        if (ids.length == 0) return;
        bytes32 id = _pick(seed);
        vm.prank(arbiter);
        try escrow.resolve(id, toBuyer) {
            _close(id);
        } catch {}
    }

    /// Un inconnu tente de tout appeler : rien ne doit bouger.
    function attackerCalls(uint256 seed) external {
        if (ids.length == 0) return;
        bytes32 id = _pick(seed);
        address a = address(0xBAD);
        vm.startPrank(a);
        try escrow.release(id) { revert("attacker released"); } catch {}
        try escrow.resolve(id, true) { revert("attacker resolved"); } catch {}
        try escrow.cancel(id) { revert("attacker cancelled"); } catch {}
        try escrow.markPaid(id) { revert("attacker marked"); } catch {}
        vm.stopPrank();
    }

    function warp(uint256 dt) external {
        vm.warp(block.timestamp + bound(dt, 1, 2 days));
    }

    function setFee(uint256 bps) external {
        bps = bound(bps, 0, 100);
        vm.startPrank(admin);
        escrow.announceChange(EscrowP2P.ParamKind.FeeBps, address(0), bps);
        vm.stopPrank();
    }
}

contract EscrowInvariantTest is Test {
    EscrowP2P internal escrow;
    MockERC20 internal usdt;
    MockERC20 internal usdc;
    EscrowHandler internal handler;
    address internal treasury = makeAddr("treasury");

    function setUp() public {
        usdt = new MockERC20("Tether", "USDT");
        usdc = new MockERC20("USD Coin", "USDC");
        address[] memory tokens = new address[](2);
        tokens[0] = address(usdt);
        tokens[1] = address(usdc);
        address admin = makeAddr("admin");
        address arbiter = makeAddr("arbiter");
        address operator = makeAddr("operator");
        escrow = new EscrowP2P(admin, arbiter, operator, treasury, 50, 30 minutes, tokens);
        handler = new EscrowHandler(escrow, usdt, usdc, arbiter, operator, admin);
        targetContract(address(handler));
    }

    /// Le solde du contrat est toujours égal à la somme (amount + fee) des échanges ouverts.
    function invariant_balanceEqualsSumOfOpenEscrows() public view {
        uint256 sumUsdt;
        uint256 sumUsdc;
        uint256 n = handler.idsLength();
        for (uint256 i; i < n; ++i) {
            EscrowP2P.Escrow memory e = escrow.getEscrow(handler.ids(i));
            if (
                e.state == IEscrowP2P.State.Locked || e.state == IEscrowP2P.State.Paid
                    || e.state == IEscrowP2P.State.Disputed
            ) {
                uint256 t = uint256(e.amount) + e.fee;
                if (e.token == address(usdt)) sumUsdt += t;
                else sumUsdc += t;
            }
        }
        assertEq(usdt.balanceOf(address(escrow)), sumUsdt);
        assertEq(usdc.balanceOf(address(escrow)), sumUsdc);
        assertEq(usdt.balanceOf(address(escrow)), handler.lockedTotalUsdt());
        assertEq(usdc.balanceOf(address(escrow)), handler.lockedTotalUsdc());
    }

    /// Les fonds sortis ne vont qu'aux vendeurs, acheteurs et à la trésorerie : le total est conservé.
    function invariant_supplyConservedAmongKnownParties() public view {
        uint256 total = usdt.balanceOf(address(escrow)) + usdt.balanceOf(treasury);
        for (uint256 i; i < 3; ++i) {
            total += usdt.balanceOf(handler.sellers(i)) + usdt.balanceOf(handler.buyers(i));
        }
        assertEq(total, usdt.totalSupply());
    }

    /// La commission stockée ne dépasse jamais le plafond de 1 %.
    function invariant_feeNeverAboveCap() public view {
        uint256 n = handler.idsLength();
        for (uint256 i; i < n; ++i) {
            EscrowP2P.Escrow memory e = escrow.getEscrow(handler.ids(i));
            assertLe(uint256(e.fee) * 10_000, uint256(e.amount) * escrow.MAX_FEE_BPS());
        }
    }
}
