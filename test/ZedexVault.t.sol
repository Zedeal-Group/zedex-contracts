// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ZedexVault} from "../src/vault/ZedexVault.sol";
import {ZedexVaultFactory} from "../src/vault/ZedexVaultFactory.sol";
import {MockERC20, MockUSDTNoReturn} from "./mocks/Mocks.sol";
import {
    MockTronUSDT,
    MockFalseReturnToken,
    MockLyingToken,
    MockReentrantVaultToken
} from "./mocks/VaultMocks.sol";

abstract contract VaultBase is Test {
    ZedexVaultFactory internal factory;
    MockERC20 internal usdt;
    MockERC20 internal usdc;

    address internal arbiter = makeAddr("arbiter");
    address internal seller = makeAddr("sellerRefund");
    address internal buyer = makeAddr("buyerAddress");
    address internal stranger = makeAddr("stranger");
    address internal attacker = makeAddr("attacker");

    uint256 internal constant AMOUNT = 300e6;
    bytes32 internal constant ID = keccak256("exchange-T8M1");

    ZedexVaultFactory.Params internal p;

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
    event Released(bytes32 indexed exchangeId, address indexed buyer, uint256 toBuyer, uint256 surplusToSeller);
    event Refunded(bytes32 indexed exchangeId, address indexed sellerRefund, uint256 amount, address indexed caller);
    event TokenRecovered(bytes32 indexed exchangeId, address indexed token, address indexed to, uint256 amount);

    function setUp() public virtual {
        usdt = new MockERC20("Tether", "USDT");
        usdc = new MockERC20("USD Coin", "USDC");
        factory = _factoryFor(_tokens(address(usdt), address(usdc)));
        p = _params(address(usdt));
    }

    function _tokens(address a, address b) internal pure returns (address[] memory t) {
        t = new address[](2);
        t[0] = a;
        t[1] = b;
    }

    function _factoryFor(address[] memory tokens) internal returns (ZedexVaultFactory) {
        return new ZedexVaultFactory(0xff, tokens);
    }

    function _params(address token) internal view returns (ZedexVaultFactory.Params memory q) {
        q = ZedexVaultFactory.Params({
            exchangeId: ID,
            token: token,
            buyer: buyer,
            sellerRefund: seller,
            arbiter: arbiter,
            amount: AMOUNT,
            deadline: uint64(block.timestamp + 7 days)
        });
    }

    function _deposit(MockERC20 t, uint256 amount) internal returns (address vault) {
        vault = factory.predict(p);
        t.mint(vault, amount);
    }

    function _bal(MockERC20 t, address who) internal view returns (uint256) {
        return t.balanceOf(who);
    }
}

contract ZedexVaultTest is VaultBase {
    // ── Adresse déterministe et déploiement ───────────────────────────

    function test_predictedAddressMatchesDeployedVault() public {
        address predicted = factory.predict(p);
        assertEq(predicted.code.length, 0, "pas encore deploye");
        assertFalse(factory.isDeployed(p));
        address vault = factory.deploy(p);
        assertEq(vault, predicted);
        assertTrue(factory.isDeployed(p));
        assertGt(vault.code.length, 0);
    }

    function test_deployIsPermissionlessAndIdempotent() public {
        vm.prank(stranger);
        address a = factory.deploy(p);
        vm.prank(attacker);
        address b = factory.deploy(p);
        assertEq(a, b);
    }

    function test_deployEmitsEvent() public {
        address predicted = factory.predict(p);
        vm.expectEmit(true, true, false, true);
        emit VaultDeployed(ID, predicted, address(usdt), buyer, seller, arbiter, AMOUNT, p.deadline);
        factory.deploy(p);
    }

    function test_vaultStoresImmutableRules() public {
        ZedexVault v = ZedexVault(factory.deploy(p));
        assertEq(v.FACTORY(), address(factory));
        assertEq(v.EXCHANGE_ID(), ID);
        assertEq(v.TOKEN(), address(usdt));
        assertEq(v.BUYER(), buyer);
        assertEq(v.SELLER_REFUND(), seller);
        assertEq(v.ARBITER(), arbiter);
        assertEq(v.AMOUNT(), AMOUNT);
        assertEq(v.DEADLINE(), p.deadline);
        assertFalse(v.settled());
    }

    function test_fundsCanArriveBeforeDeployment() public {
        address vault = _deposit(usdt, AMOUNT);
        assertEq(vault.code.length, 0);
        assertEq(_bal(usdt, vault), AMOUNT);
        vm.prank(arbiter);
        factory.release(p); // déploie puis libère dans la même transaction
        assertEq(_bal(usdt, buyer), AMOUNT);
        assertEq(_bal(usdt, vault), 0);
    }

    function test_addressDependsOnEveryParameter() public view {
        address base = factory.predict(p);
        ZedexVaultFactory.Params memory q = p;
        q.exchangeId = keccak256("other");
        assertTrue(factory.predict(q) != base, "id");
        q = p;
        q.buyer = attacker;
        assertTrue(factory.predict(q) != base, "buyer");
        q = p;
        q.sellerRefund = attacker;
        assertTrue(factory.predict(q) != base, "seller");
        q = p;
        q.arbiter = attacker;
        assertTrue(factory.predict(q) != base, "arbiter");
        q = p;
        q.amount = AMOUNT + 1;
        assertTrue(factory.predict(q) != base, "amount");
        q = p;
        q.deadline = p.deadline + 1;
        assertTrue(factory.predict(q) != base, "deadline");
        q = p;
        q.token = address(usdc);
        assertTrue(factory.predict(q) != base, "token");
    }

    // Vecteur figé : le test de l'API (apps/api/test/vault-address.test.ts) calcule la même adresse hors chaîne.
    function test_crossCheckVector() public {
        address F = 0x00000000000000000000000000000000000f4c70;
        address[] memory tokens = new address[](1);
        tokens[0] = 0x0000000000000000000000000000000000000a11;
        vm.etch(F, address(new ZedexVaultFactory(0xff, tokens)).code);
        ZedexVaultFactory.Params memory v = ZedexVaultFactory.Params({
            exchangeId: 0x00000000000000000000000000000000000000000000000000000000000000e1,
            token: 0x0000000000000000000000000000000000000a11,
            buyer: 0x0000000000000000000000000000000000000B01,
            sellerRefund: 0x0000000000000000000000000000000000000c02,
            arbiter: 0x0000000000000000000000000000000000000D03,
            amount: 300e6,
            deadline: 1893456000
        });
        assertEq(ZedexVaultFactory(F).predict(v), VECTOR_EVM_ADDRESS);
        vm.etch(F, address(new ZedexVaultFactory(0x41, tokens)).code);
        assertEq(ZedexVaultFactory(F).predict(v), VECTOR_TRON_ADDRESS);
    }

    address internal constant VECTOR_EVM_ADDRESS = 0x17B1c4a50B4B4144F9089126c70742E65BC9Cf39;
    address internal constant VECTOR_TRON_ADDRESS = 0xbECB56a2960331219f77C2d5e31E5391b08D7a4b;

    // ── Parcours nominal ─────────────────────────────────────────────

    function test_releaseSendsAmountToBuyerOnly() public {
        address vault = _deposit(usdt, AMOUNT);
        vm.expectEmit(true, true, false, true);
        emit Released(ID, buyer, AMOUNT, 0);
        vm.prank(arbiter);
        factory.release(p);
        assertEq(_bal(usdt, buyer), AMOUNT);
        assertEq(_bal(usdt, seller), 0);
        assertEq(_bal(usdt, vault), 0);
        assertTrue(ZedexVault(vault).settled());
    }

    function test_refundByArbiterAnyTime() public {
        address vault = _deposit(usdt, AMOUNT);
        vm.expectEmit(true, true, true, true);
        emit Refunded(ID, seller, AMOUNT, arbiter);
        vm.prank(arbiter);
        factory.refund(p);
        assertEq(_bal(usdt, seller), AMOUNT);
        assertEq(_bal(usdt, buyer), 0);
        assertEq(_bal(usdt, vault), 0);
    }

    function test_refundAfterTimeoutByAnyone() public {
        _deposit(usdt, AMOUNT);
        vm.warp(p.deadline);
        vm.prank(stranger);
        factory.refund(p);
        assertEq(_bal(usdt, seller), AMOUNT);
        assertEq(_bal(usdt, stranger), 0);
    }

    function test_refundBeforeTimeoutByAnyoneReverts() public {
        _deposit(usdt, AMOUNT);
        vm.warp(p.deadline - 1);
        vm.prank(stranger);
        vm.expectRevert(ZedexVault.NotYetRefundable.selector);
        factory.refund(p);
        vm.prank(seller);
        vm.expectRevert(ZedexVault.NotYetRefundable.selector);
        factory.refund(p); // le vendeur lui-meme ne peut pas non plus avant l'echeance
    }

    function test_refundExactlyAtDeadlineBoundary() public {
        _deposit(usdt, AMOUNT);
        vm.warp(p.deadline - 1);
        vm.expectRevert(ZedexVault.NotYetRefundable.selector);
        factory.refund(p);
        vm.warp(p.deadline);
        factory.refund(p);
        assertEq(_bal(usdt, seller), AMOUNT);
    }

    function test_arbiterCanStillReleaseAfterDeadlineUntilRefunded() public {
        _deposit(usdt, AMOUNT);
        vm.warp(p.deadline + 1 days);
        vm.prank(arbiter);
        factory.release(p);
        assertEq(_bal(usdt, buyer), AMOUNT);
    }

    function test_releaseAfterRefundReverts() public {
        _deposit(usdt, AMOUNT);
        vm.warp(p.deadline);
        factory.refund(p);
        vm.prank(arbiter);
        vm.expectRevert(ZedexVault.AlreadySettled.selector);
        factory.release(p);
    }

    function test_refundAfterReleaseReverts() public {
        _deposit(usdt, AMOUNT);
        vm.prank(arbiter);
        factory.release(p);
        vm.prank(arbiter);
        vm.expectRevert(ZedexVault.NothingToSend.selector);
        factory.refund(p);
    }

    function test_cannotReleaseTwice() public {
        _deposit(usdt, 2 * AMOUNT);
        vm.startPrank(arbiter);
        factory.release(p);
        vm.expectRevert(ZedexVault.AlreadySettled.selector);
        factory.release(p);
        vm.stopPrank();
    }

    // ── Rôles ────────────────────────────────────────────────────────

    function test_releaseOnlyArbiter() public {
        _deposit(usdt, AMOUNT);
        address[4] memory who = [stranger, seller, buyer, attacker];
        for (uint256 i = 0; i < who.length; i++) {
            vm.prank(who[i]);
            vm.expectRevert(ZedexVault.NotArbiter.selector);
            factory.release(p);
        }
        assertEq(_bal(usdt, buyer), 0);
    }

    function test_vaultCannotBeCalledDirectly() public {
        address vault = factory.deploy(p);
        _deposit(usdt, AMOUNT);
        vm.startPrank(arbiter);
        vm.expectRevert(ZedexVault.NotFactory.selector);
        ZedexVault(vault).release(arbiter);
        vm.expectRevert(ZedexVault.NotFactory.selector);
        ZedexVault(vault).refund(arbiter);
        vm.expectRevert(ZedexVault.NotFactory.selector);
        ZedexVault(vault).recoverToken(address(usdc));
        vm.stopPrank();
    }

    function test_factoryCannotBeSpoofedWithAnotherFactoryCaller() public {
        // Un faux « arbitre » ne peut pas faire passer son adresse : l'appelant transmis est msg.sender de la fabrique.
        _deposit(usdt, AMOUNT);
        ZedexVaultFactory.Params memory forged = p;
        forged.arbiter = attacker; // autre coffre, vide
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(ZedexVault.Underfunded.selector, 0, AMOUNT));
        factory.release(forged);
        assertEq(_bal(usdt, attacker), 0);
    }

    function test_wrongDestinationsAreImpossible() public {
        // Les fonds sont à l'adresse engagée par (acheteur, vendeur, ...). Changer l'acheteur dans les paramètres
        // désigne un AUTRE coffre (vide) : les fonds ne bougent pas.
        address vault = _deposit(usdt, AMOUNT);
        ZedexVaultFactory.Params memory forged = p;
        forged.buyer = attacker;
        vm.prank(arbiter);
        vm.expectRevert(abi.encodeWithSelector(ZedexVault.Underfunded.selector, 0, AMOUNT));
        factory.release(forged);
        forged = p;
        forged.sellerRefund = attacker;
        vm.prank(arbiter);
        vm.expectRevert(ZedexVault.NothingToSend.selector);
        factory.refund(forged);
        assertEq(_bal(usdt, vault), AMOUNT);
        assertEq(_bal(usdt, attacker), 0);
    }

    function testFuzz_outcomesOnlyBuyerOrSeller(uint96 deposit, bool doRelease, address caller) public {
        deposit = uint96(bound(deposit, AMOUNT, 1e15));
        vm.assume(caller != address(0));
        address vault = _deposit(usdt, deposit);
        vm.warp(p.deadline); // refund possible pour tous
        vm.prank(doRelease ? arbiter : caller);
        if (doRelease) factory.release(p);
        else factory.refund(p);
        assertEq(_bal(usdt, vault), 0);
        if (doRelease) {
            assertEq(_bal(usdt, buyer), AMOUNT);
            assertEq(_bal(usdt, seller), deposit - AMOUNT);
        } else {
            assertEq(_bal(usdt, seller), deposit);
            assertEq(_bal(usdt, buyer), 0);
        }
        if (caller != buyer && caller != seller) assertEq(_bal(usdt, caller), 0);
    }

    // ── Sur et sous-dépôt, dépôt tardif ──────────────────────────────

    function test_underDepositCannotBeReleased() public {
        _deposit(usdt, AMOUNT - 1);
        vm.prank(arbiter);
        vm.expectRevert(abi.encodeWithSelector(ZedexVault.Underfunded.selector, AMOUNT - 1, AMOUNT));
        factory.release(p);
    }

    function test_underDepositRefundedInFull() public {
        _deposit(usdt, 100e6);
        vm.prank(arbiter);
        factory.refund(p);
        assertEq(_bal(usdt, seller), 100e6);
    }

    function test_underDepositThenTopUpThenRelease() public {
        address vault = _deposit(usdt, 100e6);
        usdt.mint(vault, 200e6);
        vm.prank(arbiter);
        factory.release(p);
        assertEq(_bal(usdt, buyer), AMOUNT);
        assertEq(_bal(usdt, seller), 0);
    }

    function test_overDepositSurplusGoesToSeller() public {
        _deposit(usdt, AMOUNT + 25e6);
        vm.expectEmit(true, true, false, true);
        emit Released(ID, buyer, AMOUNT, 25e6);
        vm.prank(arbiter);
        factory.release(p);
        assertEq(_bal(usdt, buyer), AMOUNT);
        assertEq(_bal(usdt, seller), 25e6);
    }

    function test_overDepositRefundReturnsEverything() public {
        _deposit(usdt, AMOUNT + 25e6);
        vm.prank(arbiter);
        factory.refund(p);
        assertEq(_bal(usdt, seller), AMOUNT + 25e6);
    }

    function test_lateDepositAfterReleaseCanBeSweptByAnyone() public {
        address vault = _deposit(usdt, AMOUNT);
        vm.prank(arbiter);
        factory.release(p);
        usdt.mint(vault, 40e6); // dépôt tardif
        vm.prank(stranger);
        factory.refund(p);
        assertEq(_bal(usdt, seller), 40e6);
        assertEq(_bal(usdt, buyer), AMOUNT);
    }

    function test_refundWithNothingReverts() public {
        vm.prank(arbiter);
        vm.expectRevert(ZedexVault.NothingToSend.selector);
        factory.refund(p);
    }

    // ── Mauvais jeton ────────────────────────────────────────────────

    function test_wrongTokenRecoveredToSeller() public {
        address vault = factory.predict(p);
        usdc.mint(vault, 77e6); // l'échange est en USDT : le vendeur a envoyé de l'USDC par erreur
        vm.expectEmit(true, true, true, true);
        emit TokenRecovered(ID, address(usdc), seller, 77e6);
        vm.prank(stranger);
        factory.recoverToken(p, address(usdc));
        assertEq(_bal(usdc, seller), 77e6);
        assertEq(_bal(usdc, stranger), 0);
        assertEq(_bal(usdc, buyer), 0);
    }

    function test_recoverMainTokenReverts() public {
        _deposit(usdt, AMOUNT);
        vm.expectRevert(ZedexVault.SameToken.selector);
        factory.recoverToken(p, address(usdt));
    }

    function test_recoverWithZeroBalanceReverts() public {
        vm.expectRevert(ZedexVault.NothingToSend.selector);
        factory.recoverToken(p, address(usdc));
    }

    function test_wrongTokenDoesNotCountAsDeposit() public {
        address vault = factory.predict(p);
        usdc.mint(vault, AMOUNT);
        vm.prank(arbiter);
        vm.expectRevert(abi.encodeWithSelector(ZedexVault.Underfunded.selector, 0, AMOUNT));
        factory.release(p);
    }

    // ── Paramètres invalides ─────────────────────────────────────────

    function test_tokenNotAllowedReverts() public {
        ZedexVaultFactory.Params memory q = p;
        q.token = address(new MockERC20("Evil", "EVIL"));
        vm.expectRevert(ZedexVaultFactory.TokenNotAllowed.selector);
        factory.deploy(q);
    }

    function test_zeroAddressesAndAmountRevert() public {
        ZedexVaultFactory.Params memory q = p;
        q.buyer = address(0);
        vm.expectRevert(ZedexVaultFactory.ZeroAddress.selector);
        factory.deploy(q);
        q = p;
        q.sellerRefund = address(0);
        vm.expectRevert(ZedexVaultFactory.ZeroAddress.selector);
        factory.deploy(q);
        q = p;
        q.arbiter = address(0);
        vm.expectRevert(ZedexVaultFactory.ZeroAddress.selector);
        factory.deploy(q);
        q = p;
        q.amount = 0;
        vm.expectRevert(ZedexVaultFactory.ZeroAmount.selector);
        factory.deploy(q);
    }

    function test_constructorRejectsBadPrefixAndTokens() public {
        address[] memory ok = _tokens(address(usdt), address(usdc));
        vm.expectRevert(ZedexVaultFactory.BadPrefix.selector);
        new ZedexVaultFactory(0x42, ok);
        vm.expectRevert(ZedexVaultFactory.NoTokens.selector);
        new ZedexVaultFactory(0xff, new address[](0));
        address[] memory zero = new address[](1);
        vm.expectRevert(ZedexVaultFactory.ZeroAddress.selector);
        new ZedexVaultFactory(0xff, zero);
    }

    function test_tronPrefixPredictsDifferentAddressAndEvmRefusesToDeployIt() public {
        ZedexVaultFactory tron = new ZedexVaultFactory(0x41, _tokens(address(usdt), address(usdc)));
        // Sur une EVM (préfixe 0xff), un coffre prédit avec 0x41 ne peut pas être déployé : le contrôle
        // intégré refuse plutôt que de laisser les fonds à une adresse sans coffre.
        vm.expectRevert(ZedexVaultFactory.PredictionMismatch.selector);
        tron.deploy(p);
    }

    // ── Jetons non standards (TRON) ──────────────────────────────────

    function test_usdtWithoutReturnValue() public {
        MockTronUSDT t = new MockTronUSDT();
        ZedexVaultFactory f = _factoryFor(_tokens(address(t), address(usdc)));
        ZedexVaultFactory.Params memory q = _params(address(t));
        address vault = f.predict(q);
        t.mint(vault, AMOUNT + 5e6);
        vm.prank(arbiter);
        f.release(q);
        assertEq(t.balanceOf(buyer), AMOUNT);
        assertEq(t.balanceOf(seller), 5e6);
        assertEq(t.balanceOf(vault), 0);
    }

    function test_usdtWithoutReturnValueRefund() public {
        MockUSDTNoReturn t = new MockUSDTNoReturn();
        ZedexVaultFactory f = _factoryFor(_tokens(address(t), address(usdc)));
        ZedexVaultFactory.Params memory q = _params(address(t));
        t.mint(f.predict(q), 10e6);
        vm.prank(arbiter);
        f.refund(q);
        assertEq(t.balanceOf(seller), 10e6);
    }

    function test_tokenReturningFalseButMovingFunds() public {
        MockFalseReturnToken t = new MockFalseReturnToken();
        ZedexVaultFactory f = _factoryFor(_tokens(address(t), address(usdc)));
        ZedexVaultFactory.Params memory q = _params(address(t));
        t.mint(f.predict(q), AMOUNT);
        vm.prank(arbiter);
        f.release(q); // la variation de solde fait foi
        assertEq(t.balanceOf(buyer), AMOUNT);
    }

    function test_lyingTokenRevertsAndNothingIsMarkedSettled() public {
        MockLyingToken t = new MockLyingToken();
        ZedexVaultFactory f = _factoryFor(_tokens(address(t), address(usdc)));
        ZedexVaultFactory.Params memory q = _params(address(t));
        address vault = f.predict(q);
        t.mint(vault, AMOUNT);
        vm.prank(arbiter);
        vm.expectRevert(ZedexVault.TransferFailed.selector);
        f.release(q);
        assertFalse(f.isDeployed(q) && ZedexVault(vault).settled(), "etat annule avec la transaction");
        assertEq(t.balanceOf(vault), AMOUNT);
    }

    // ── Réentrance ───────────────────────────────────────────────────

    function test_reentrancyFromTokenCannotMoveFundsElsewhere() public {
        MockReentrantVaultToken t = new MockReentrantVaultToken();
        ZedexVaultFactory f = _factoryFor(_tokens(address(t), address(usdc)));
        ZedexVaultFactory.Params memory q = _params(address(t));
        address vault = f.predict(q);
        t.mint(vault, AMOUNT + 10e6);
        // Pendant le transfert sortant, le jeton tente un refund() complet via la fabrique.
        t.arm(vault, address(f), abi.encodeCall(f.refund, (q)));
        vm.prank(arbiter);
        f.release(q);
        assertTrue(t.attempted());
        assertFalse(t.reenterSucceeded(), "la reentrance doit echouer");
        assertEq(t.balanceOf(buyer), AMOUNT);
        assertEq(t.balanceOf(seller), 10e6);
        assertEq(t.balanceOf(vault), 0);
    }

    function test_reentrancyDuringRefundCannotRelease() public {
        MockReentrantVaultToken t = new MockReentrantVaultToken();
        ZedexVaultFactory f = _factoryFor(_tokens(address(t), address(usdc)));
        ZedexVaultFactory.Params memory q = _params(address(t));
        address vault = f.predict(q);
        t.mint(vault, AMOUNT);
        t.arm(vault, address(f), abi.encodeCall(f.release, (q)));
        vm.prank(arbiter);
        f.refund(q);
        assertFalse(t.reenterSucceeded());
        assertEq(t.balanceOf(seller), AMOUNT);
        assertEq(t.balanceOf(buyer), 0);
    }
}
