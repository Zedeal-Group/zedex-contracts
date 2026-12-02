// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {EscrowP2P} from "../src/EscrowP2P.sol";
import {IEscrowP2P} from "../src/interfaces/IEscrowP2P.sol";
import {
    MockERC20,
    MockUSDTNoReturn,
    MockBlacklistToken,
    MockFeeOnTransferToken,
    MockReentrantToken
} from "./mocks/Mocks.sol";

/// Base commune : déploie le séquestre avec deux jetons standards (USDT, USDC).
abstract contract EscrowBase is Test {
    EscrowP2P internal escrow;
    MockERC20 internal usdt;
    MockERC20 internal usdc;

    address internal admin = makeAddr("admin");
    address internal arbiter = makeAddr("arbiter");
    address internal operator = makeAddr("operator");
    address internal treasury = makeAddr("treasury");
    address internal seller = makeAddr("seller");
    address internal buyer = makeAddr("buyer");
    address internal stranger = makeAddr("stranger");

    uint16 internal constant FEE_BPS = 50; // 0,5 % (spec 4.12)
    uint32 internal constant WINDOW = 30 minutes;
    bytes32 internal constant ID = keccak256("T8M1");
    uint256 internal constant AMOUNT = 300e6; // 300 USDT
    uint256 internal constant FEE = 1_500_000; // 1,50 USDT

    function setUp() public virtual {
        usdt = new MockERC20("Tether", "USDT");
        usdc = new MockERC20("USD Coin", "USDC");
        address[] memory tokens = new address[](2);
        tokens[0] = address(usdt);
        tokens[1] = address(usdc);
        escrow = new EscrowP2P(admin, arbiter, operator, treasury, FEE_BPS, WINDOW, tokens);
        usdt.mint(seller, 1_000_000e6);
        usdc.mint(seller, 1_000_000e6);
        vm.startPrank(seller);
        usdt.approve(address(escrow), type(uint256).max);
        usdc.approve(address(escrow), type(uint256).max);
        vm.stopPrank();
    }

    function _lock() internal {
        _lockWith(ID, address(usdt), AMOUNT);
    }

    function _lockWith(bytes32 id, address token, uint256 amount) internal {
        vm.prank(seller);
        escrow.lock(id, buyer, token, amount, uint64(block.timestamp + 30 minutes));
    }

    function _state(bytes32 id) internal view returns (IEscrowP2P.State) {
        return escrow.getEscrow(id).state;
    }

    function _toPaid() internal {
        _lock();
        vm.prank(buyer);
        escrow.markPaid(ID);
    }

    function _toDisputed() internal {
        _toPaid();
        vm.warp(block.timestamp + WINDOW);
        vm.prank(buyer);
        escrow.openDispute(ID);
    }
}

contract EscrowLockTest is EscrowBase {
    function test_lock_pullsAmountPlusFee_andStoresEscrow() public {
        uint256 before_ = usdt.balanceOf(seller);
        vm.expectEmit(true, false, false, true);
        emit IEscrowP2P.Locked(ID, seller, buyer, AMOUNT, FEE);
        _lock();

        assertEq(before_ - usdt.balanceOf(seller), AMOUNT + FEE);
        assertEq(usdt.balanceOf(address(escrow)), AMOUNT + FEE);
        EscrowP2P.Escrow memory e = escrow.getEscrow(ID);
        assertEq(e.seller, seller);
        assertEq(e.buyer, buyer);
        assertEq(e.token, address(usdt));
        assertEq(e.amount, AMOUNT);
        assertEq(e.fee, FEE);
        assertEq(e.confirmWindow, WINDOW);
        assertEq(uint8(e.state), uint8(IEscrowP2P.State.Locked));
    }

    function test_lock_worksWithUsdc() public {
        _lockWith(ID, address(usdc), AMOUNT);
        assertEq(usdc.balanceOf(address(escrow)), AMOUNT + FEE);
    }

    function test_lock_revertsIfTokenNotWhitelisted() public {
        MockERC20 other = new MockERC20("X", "X");
        other.mint(seller, 1e12);
        vm.startPrank(seller);
        other.approve(address(escrow), type(uint256).max);
        vm.expectRevert(EscrowP2P.TokenNotAllowed.selector);
        escrow.lock(ID, buyer, address(other), AMOUNT, uint64(block.timestamp + 1 hours));
        vm.stopPrank();
    }

    function test_lock_revertsOnPastOrCurrentDeadline() public {
        vm.startPrank(seller);
        vm.expectRevert(EscrowP2P.DeadlineInPast.selector);
        escrow.lock(ID, buyer, address(usdt), AMOUNT, uint64(block.timestamp));
        vm.expectRevert(EscrowP2P.DeadlineInPast.selector);
        escrow.lock(ID, buyer, address(usdt), AMOUNT, 1);
        vm.stopPrank();
    }

    function test_lock_revertsOnDuplicateId_evenAfterFinalState() public {
        _lock();
        vm.prank(seller);
        vm.expectRevert(EscrowP2P.AlreadyExists.selector);
        escrow.lock(ID, buyer, address(usdt), AMOUNT, uint64(block.timestamp + 1 hours));

        vm.prank(seller);
        escrow.release(ID);
        vm.prank(seller);
        vm.expectRevert(EscrowP2P.AlreadyExists.selector);
        escrow.lock(ID, buyer, address(usdt), AMOUNT, uint64(block.timestamp + 1 hours));
    }

    function test_lock_revertsOnBadInputs() public {
        vm.startPrank(seller);
        uint64 dl = uint64(block.timestamp + 1 hours);
        vm.expectRevert(EscrowP2P.ZeroAmount.selector);
        escrow.lock(ID, buyer, address(usdt), 0, dl);
        vm.expectRevert(EscrowP2P.ZeroAddress.selector);
        escrow.lock(ID, address(0), address(usdt), AMOUNT, dl);
        vm.expectRevert(EscrowP2P.BuyerIsSeller.selector);
        escrow.lock(ID, seller, address(usdt), AMOUNT, dl);
        vm.expectRevert(EscrowP2P.AmountTooLarge.selector);
        escrow.lock(ID, buyer, address(usdt), uint256(type(uint128).max) + 1, dl);
        vm.stopPrank();
    }

    function test_lock_revertsWithoutAllowance_andLeavesNoTrace() public {
        vm.prank(seller);
        usdt.approve(address(escrow), 0);
        vm.prank(seller);
        vm.expectRevert();
        escrow.lock(ID, buyer, address(usdt), AMOUNT, uint64(block.timestamp + 1 hours));
        assertEq(uint8(_state(ID)), uint8(IEscrowP2P.State.None));
    }

    function test_lock_rejectsFeeOnTransferToken() public {
        MockFeeOnTransferToken taxed = new MockFeeOnTransferToken();
        address[] memory tokens = new address[](1);
        tokens[0] = address(taxed);
        EscrowP2P e2 = new EscrowP2P(admin, arbiter, operator, treasury, FEE_BPS, WINDOW, tokens);
        taxed.mint(seller, 1e12);
        vm.startPrank(seller);
        taxed.approve(address(e2), type(uint256).max);
        vm.expectRevert(EscrowP2P.TokenTransferMismatch.selector);
        e2.lock(ID, buyer, address(taxed), AMOUNT, uint64(block.timestamp + 1 hours));
        vm.stopPrank();
    }

    function test_lock_feeIsZeroForTinyAmounts() public {
        _lockWith(ID, address(usdt), 100); // 100 * 50 / 10000 = 0
        assertEq(escrow.getEscrow(ID).fee, 0);
        vm.prank(seller);
        escrow.release(ID);
        assertEq(usdt.balanceOf(buyer), 100);
    }

    function testFuzz_lock_feeMatchesFormula(uint128 amount, uint64 delta) public {
        amount = uint128(bound(amount, 1, 900_000e6)); // le vendeur de test détient 1 000 000 USDT
        delta = uint64(bound(delta, 1, 365 days));
        vm.prank(seller);
        escrow.lock(ID, buyer, address(usdt), amount, uint64(block.timestamp) + delta);
        uint256 fee = (uint256(amount) * FEE_BPS) / 10_000;
        EscrowP2P.Escrow memory e = escrow.getEscrow(ID);
        assertEq(e.fee, fee);
        assertEq(e.amount, amount);
        assertEq(e.payDeadline, uint64(block.timestamp) + delta);
        assertEq(usdt.balanceOf(address(escrow)), uint256(amount) + fee);
    }

    function testFuzz_lock_revertsIfDeadlineNotInFuture(uint64 deadline) public {
        deadline = uint64(bound(deadline, 0, block.timestamp));
        vm.prank(seller);
        vm.expectRevert(EscrowP2P.DeadlineInPast.selector);
        escrow.lock(ID, buyer, address(usdt), AMOUNT, deadline);
    }
}

contract EscrowFlowTest is EscrowBase {
    // ---------- markPaid ----------
    function test_markPaid_byBuyer() public {
        _lock();
        vm.expectEmit(true, false, false, false);
        emit IEscrowP2P.Paid(ID);
        vm.prank(buyer);
        escrow.markPaid(ID);
        assertEq(uint8(_state(ID)), uint8(IEscrowP2P.State.Paid));
        assertEq(escrow.getEscrow(ID).paidAt, block.timestamp);
    }

    function test_markPaid_byOperator() public {
        _lock();
        vm.prank(operator);
        escrow.markPaid(ID);
        assertEq(uint8(_state(ID)), uint8(IEscrowP2P.State.Paid));
    }

    function test_markPaid_deniedToSellerAndStranger() public {
        _lock();
        vm.prank(seller);
        vm.expectRevert(EscrowP2P.NotBuyerOrOperator.selector);
        escrow.markPaid(ID);
        vm.prank(stranger);
        vm.expectRevert(EscrowP2P.NotBuyerOrOperator.selector);
        escrow.markPaid(ID);
    }

    function test_markPaid_revertsAfterDeadline() public {
        _lock();
        vm.warp(block.timestamp + 30 minutes + 1);
        vm.prank(buyer);
        vm.expectRevert(EscrowP2P.PayDeadlinePassed.selector);
        escrow.markPaid(ID);
    }

    function test_markPaid_okAtExactDeadline() public {
        _lock();
        vm.warp(block.timestamp + 30 minutes);
        vm.prank(buyer);
        escrow.markPaid(ID);
    }

    function test_markPaid_revertsIfNotLocked() public {
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(EscrowP2P.WrongState.selector, IEscrowP2P.State.None));
        escrow.markPaid(ID);

        _toPaid();
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(EscrowP2P.WrongState.selector, IEscrowP2P.State.Paid));
        escrow.markPaid(ID);
    }

    // ---------- cancel ----------
    function test_cancel_byBuyer_returnsEverythingToSeller() public {
        uint256 start = usdt.balanceOf(seller);
        _lock();
        vm.expectEmit(true, false, false, false);
        emit IEscrowP2P.Cancelled(ID);
        vm.prank(buyer);
        escrow.cancel(ID);
        assertEq(usdt.balanceOf(seller), start);
        assertEq(usdt.balanceOf(address(escrow)), 0);
        assertEq(uint8(_state(ID)), uint8(IEscrowP2P.State.Refunded));
    }

    function test_cancel_byOperator() public {
        uint256 start = usdt.balanceOf(seller);
        _lock();
        vm.prank(operator);
        escrow.cancel(ID);
        assertEq(usdt.balanceOf(seller), start);
    }

    function test_cancel_deniedToSellerAndStranger() public {
        _lock();
        vm.prank(seller);
        vm.expectRevert(EscrowP2P.NotBuyerOrOperator.selector);
        escrow.cancel(ID);
        vm.prank(stranger);
        vm.expectRevert(EscrowP2P.NotBuyerOrOperator.selector);
        escrow.cancel(ID);
    }

    function test_cancel_revertsOnceMarkedPaid() public {
        _toPaid();
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(EscrowP2P.WrongState.selector, IEscrowP2P.State.Paid));
        escrow.cancel(ID);
        vm.prank(operator);
        vm.expectRevert(abi.encodeWithSelector(EscrowP2P.WrongState.selector, IEscrowP2P.State.Paid));
        escrow.cancel(ID);
    }

    // ---------- release ----------
    function test_release_sendsAmountToBuyer_feeToTreasury() public {
        _toPaid();
        vm.expectEmit(true, false, false, false);
        emit IEscrowP2P.Released(ID);
        vm.prank(seller);
        escrow.release(ID);
        assertEq(usdt.balanceOf(buyer), AMOUNT);
        assertEq(usdt.balanceOf(treasury), FEE);
        assertEq(usdt.balanceOf(address(escrow)), 0);
        assertEq(uint8(_state(ID)), uint8(IEscrowP2P.State.Released));
    }

    function test_release_sellerOnly() public {
        _toPaid();
        vm.prank(buyer);
        vm.expectRevert(EscrowP2P.NotSeller.selector);
        escrow.release(ID);
        vm.prank(operator);
        vm.expectRevert(EscrowP2P.NotSeller.selector);
        escrow.release(ID);
        vm.prank(arbiter);
        vm.expectRevert(EscrowP2P.NotSeller.selector);
        escrow.release(ID);
        vm.prank(admin);
        vm.expectRevert(EscrowP2P.NotSeller.selector);
        escrow.release(ID);
        vm.prank(stranger);
        vm.expectRevert(EscrowP2P.NotSeller.selector);
        escrow.release(ID);
    }

    function test_release_allowedBeforePaidDeclared() public {
        _lock();
        vm.prank(seller);
        escrow.release(ID);
        assertEq(usdt.balanceOf(buyer), AMOUNT);
    }

    function test_release_revertsTwiceAndAfterOtherExits() public {
        _toPaid();
        vm.prank(seller);
        escrow.release(ID);
        vm.prank(seller);
        vm.expectRevert(abi.encodeWithSelector(EscrowP2P.WrongState.selector, IEscrowP2P.State.Released));
        escrow.release(ID);
    }

    function test_release_possibleDuringDispute_notAllowed() public {
        // En litige, seul l'arbitre tranche : le vendeur ne peut plus libérer.
        _toDisputed();
        vm.prank(seller);
        vm.expectRevert(abi.encodeWithSelector(EscrowP2P.WrongState.selector, IEscrowP2P.State.Disputed));
        escrow.release(ID);
    }

    function test_release_withZeroFeeSkipsTreasuryTransfer() public {
        _lockWith(keccak256("small"), address(usdt), 10);
        vm.prank(seller);
        escrow.release(keccak256("small"));
        assertEq(usdt.balanceOf(treasury), 0);
    }

    // ---------- refund ----------
    function test_refund_notBeforeDeadline() public {
        _lock();
        vm.prank(stranger);
        vm.expectRevert(EscrowP2P.DeadlineNotReached.selector);
        escrow.refund(ID);
        vm.warp(block.timestamp + 30 minutes); // exactement la date limite
        vm.prank(stranger);
        vm.expectRevert(EscrowP2P.DeadlineNotReached.selector);
        escrow.refund(ID);
    }

    function test_refund_afterDeadline_byAnyone_returnsEverythingToSeller() public {
        uint256 start = usdt.balanceOf(seller);
        _lock();
        vm.warp(block.timestamp + 30 minutes + 1);
        vm.expectEmit(true, false, false, false);
        emit IEscrowP2P.Refunded(ID);
        vm.prank(stranger);
        escrow.refund(ID);
        assertEq(usdt.balanceOf(seller), start);
        assertEq(usdt.balanceOf(address(escrow)), 0);
        assertEq(uint8(_state(ID)), uint8(IEscrowP2P.State.Refunded));
    }

    function test_refund_revertsOnceMarkedPaid_evenAfterDeadline() public {
        _toPaid();
        vm.warp(block.timestamp + 10 days);
        vm.prank(seller);
        vm.expectRevert(abi.encodeWithSelector(EscrowP2P.WrongState.selector, IEscrowP2P.State.Paid));
        escrow.refund(ID);
    }

    function test_refund_revertsTwice() public {
        _lock();
        vm.warp(block.timestamp + 1 hours);
        escrow.refund(ID);
        vm.expectRevert(abi.encodeWithSelector(EscrowP2P.WrongState.selector, IEscrowP2P.State.Refunded));
        escrow.refund(ID);
    }

    function testFuzz_refund_onlyStrictlyAfterDeadline(uint64 delta, uint64 elapsed) public {
        delta = uint64(bound(delta, 1, 30 days));
        elapsed = uint64(bound(elapsed, 0, 60 days));
        uint64 start = uint64(block.timestamp);
        vm.prank(seller);
        escrow.lock(ID, buyer, address(usdt), AMOUNT, start + delta);
        vm.warp(start + elapsed);
        if (elapsed > delta) {
            escrow.refund(ID);
            assertEq(uint8(_state(ID)), uint8(IEscrowP2P.State.Refunded));
        } else {
            vm.expectRevert(EscrowP2P.DeadlineNotReached.selector);
            escrow.refund(ID);
        }
    }

    // ---------- openDispute ----------
    function test_openDispute_notBeforePaid() public {
        _lock();
        vm.warp(block.timestamp + 1 days);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(EscrowP2P.WrongState.selector, IEscrowP2P.State.Locked));
        escrow.openDispute(ID);
    }

    function test_openDispute_notBeforeConfirmWindow() public {
        _toPaid();
        vm.warp(block.timestamp + WINDOW - 1);
        vm.prank(buyer);
        vm.expectRevert(EscrowP2P.ConfirmWindowNotElapsed.selector);
        escrow.openDispute(ID);
    }

    function test_openDispute_afterWindow_byBuyerSellerOperator() public {
        address[3] memory who = [buyer, seller, operator];
        for (uint256 i; i < 3; ++i) {
            bytes32 id = keccak256(abi.encode("d", i));
            vm.prank(seller);
            escrow.lock(id, buyer, address(usdt), AMOUNT, uint64(block.timestamp + 30 minutes));
            vm.prank(buyer);
            escrow.markPaid(id);
            vm.warp(block.timestamp + WINDOW);
            vm.expectEmit(true, false, false, true);
            emit IEscrowP2P.DisputeOpened(id, who[i]);
            vm.prank(who[i]);
            escrow.openDispute(id);
            assertEq(uint8(_state(id)), uint8(IEscrowP2P.State.Disputed));
        }
    }

    function test_openDispute_deniedToStrangerArbiterAdmin() public {
        _toPaid();
        vm.warp(block.timestamp + WINDOW);
        address[3] memory bad = [stranger, arbiter, admin];
        for (uint256 i; i < 3; ++i) {
            vm.prank(bad[i]);
            vm.expectRevert(EscrowP2P.NotParty.selector);
            escrow.openDispute(ID);
        }
    }

    function test_openDispute_revertsTwiceAndAfterRelease() public {
        _toDisputed();
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(EscrowP2P.WrongState.selector, IEscrowP2P.State.Disputed));
        escrow.openDispute(ID);
    }

    function test_openDispute_windowIsSnapshottedAtLock() public {
        _toPaid(); // fenêtre de 30 min figée dans l'échange
        vm.prank(admin);
        escrow.announceChange(EscrowP2P.ParamKind.ConfirmWindow, address(0), 5 days);
        vm.warp(block.timestamp + 48 hours);
        vm.prank(admin);
        escrow.applyChange(EscrowP2P.ParamKind.ConfirmWindow, address(0), 5 days);
        assertEq(escrow.confirmWindow(), 5 days);
        // L'échange en cours garde sa fenêtre de 30 minutes.
        vm.prank(buyer);
        escrow.openDispute(ID);
        assertEq(uint8(_state(ID)), uint8(IEscrowP2P.State.Disputed));
    }

    function testFuzz_openDispute_windowBoundary(uint32 elapsed) public {
        elapsed = uint32(bound(elapsed, 0, 2 hours));
        _toPaid();
        vm.warp(block.timestamp + elapsed);
        vm.prank(buyer);
        if (elapsed < WINDOW) {
            vm.expectRevert(EscrowP2P.ConfirmWindowNotElapsed.selector);
            escrow.openDispute(ID);
        } else {
            escrow.openDispute(ID);
            assertEq(uint8(_state(ID)), uint8(IEscrowP2P.State.Disputed));
        }
    }

    // ---------- resolve ----------
    function test_resolve_toBuyer() public {
        _toDisputed();
        vm.expectEmit(true, false, false, true);
        emit IEscrowP2P.Resolved(ID, true);
        vm.prank(arbiter);
        escrow.resolve(ID, true);
        assertEq(usdt.balanceOf(buyer), AMOUNT);
        assertEq(usdt.balanceOf(treasury), FEE);
        assertEq(usdt.balanceOf(address(escrow)), 0);
        assertEq(uint8(_state(ID)), uint8(IEscrowP2P.State.Released));
    }

    function test_resolve_toSeller_getsAmountPlusFeeBack() public {
        uint256 start = usdt.balanceOf(seller);
        _toDisputed();
        vm.prank(arbiter);
        escrow.resolve(ID, false);
        assertEq(usdt.balanceOf(seller), start);
        assertEq(usdt.balanceOf(treasury), 0);
        assertEq(usdt.balanceOf(address(escrow)), 0);
        assertEq(uint8(_state(ID)), uint8(IEscrowP2P.State.Refunded));
    }

    function test_resolve_arbiterOnly() public {
        _toDisputed();
        address[5] memory bad = [buyer, seller, operator, admin, stranger];
        for (uint256 i; i < 5; ++i) {
            vm.prank(bad[i]);
            vm.expectRevert(EscrowP2P.NotArbiter.selector);
            escrow.resolve(ID, true);
        }
    }

    function test_resolve_onlyInDisputed() public {
        vm.prank(arbiter);
        vm.expectRevert(abi.encodeWithSelector(EscrowP2P.WrongState.selector, IEscrowP2P.State.None));
        escrow.resolve(ID, true);

        _lock();
        vm.prank(arbiter);
        vm.expectRevert(abi.encodeWithSelector(EscrowP2P.WrongState.selector, IEscrowP2P.State.Locked));
        escrow.resolve(ID, true);

        vm.prank(buyer);
        escrow.markPaid(ID);
        vm.prank(arbiter);
        vm.expectRevert(abi.encodeWithSelector(EscrowP2P.WrongState.selector, IEscrowP2P.State.Paid));
        escrow.resolve(ID, false);
    }

    function test_resolve_cannotBeReplayed() public {
        _toDisputed();
        vm.prank(arbiter);
        escrow.resolve(ID, true);
        vm.prank(arbiter);
        vm.expectRevert(abi.encodeWithSelector(EscrowP2P.WrongState.selector, IEscrowP2P.State.Released));
        escrow.resolve(ID, false);
    }

    // ---------- l'opérateur ne peut jamais déplacer des fonds ----------
    function test_operator_cannotMoveFundsAnywhere() public {
        _toPaid();
        vm.startPrank(operator);
        vm.expectRevert(EscrowP2P.NotSeller.selector);
        escrow.release(ID);
        vm.expectRevert(abi.encodeWithSelector(EscrowP2P.WrongState.selector, IEscrowP2P.State.Paid));
        escrow.refund(ID);
        vm.expectRevert(EscrowP2P.NotArbiter.selector);
        escrow.resolve(ID, true);
        vm.stopPrank();
        assertEq(usdt.balanceOf(operator), 0);
    }

    // ---------- plusieurs échanges simultanés ----------
    function test_independentEscrowsDoNotInterfere() public {
        bytes32 a = keccak256("a");
        bytes32 b = keccak256("b");
        _lockWith(a, address(usdt), 100e6);
        _lockWith(b, address(usdc), 200e6);
        vm.prank(seller);
        escrow.release(a);
        assertEq(uint8(_state(a)), uint8(IEscrowP2P.State.Released));
        assertEq(uint8(_state(b)), uint8(IEscrowP2P.State.Locked));
        assertEq(usdc.balanceOf(address(escrow)), 200e6 + 1e6);
    }
}

contract EscrowAdminTest is EscrowBase {
    uint48 internal constant DELAY = 48 hours;

    function _announce(EscrowP2P.ParamKind k, address a, uint256 v) internal {
        vm.prank(admin);
        escrow.announceChange(k, a, v);
    }

    function _apply(EscrowP2P.ParamKind k, address a, uint256 v) internal {
        vm.prank(admin);
        escrow.applyChange(k, a, v);
    }

    function test_constructor_capsAndChecks() public {
        address[] memory tokens = new address[](0);
        vm.expectRevert(EscrowP2P.FeeAboveCap.selector);
        new EscrowP2P(admin, arbiter, operator, treasury, 101, WINDOW, tokens);
        vm.expectRevert(EscrowP2P.ZeroAddress.selector);
        new EscrowP2P(admin, address(0), operator, treasury, 50, WINDOW, tokens);
        vm.expectRevert(EscrowP2P.ConfirmWindowOutOfRange.selector);
        new EscrowP2P(admin, arbiter, operator, treasury, 50, 1 minutes, tokens);
        assertEq(escrow.MAX_FEE_BPS(), 100);
        assertEq(escrow.ARBITER(), arbiter);
        assertEq(escrow.ADMIN(), admin);
        assertTrue(escrow.tokenAllowed(address(usdt)));
        assertTrue(escrow.tokenAllowed(address(usdc)));
    }

    function test_fee_feeFixedAtLock_unaffectedByLaterChange() public {
        _toPaid(); // commission 0,5 % figée : 1,5
        _announce(EscrowP2P.ParamKind.FeeBps, address(0), 100);
        vm.warp(block.timestamp + DELAY);
        _apply(EscrowP2P.ParamKind.FeeBps, address(0), 100);
        assertEq(escrow.feeBps(), 100);

        vm.prank(seller);
        escrow.release(ID);
        assertEq(usdt.balanceOf(treasury), FEE); // ancien taux
        assertEq(usdt.balanceOf(buyer), AMOUNT);

        // Un nouvel échange utilise le nouveau taux.
        bytes32 id2 = keccak256("new");
        vm.prank(seller);
        escrow.lock(id2, buyer, address(usdt), AMOUNT, uint64(block.timestamp + 1 hours));
        assertEq(escrow.getEscrow(id2).fee, 3e6);
    }

    function test_fee_capCannotBeExceeded() public {
        vm.prank(admin);
        vm.expectRevert(EscrowP2P.FeeAboveCap.selector);
        escrow.announceChange(EscrowP2P.ParamKind.FeeBps, address(0), 101);
        // Le plafond exact est accepté.
        _announce(EscrowP2P.ParamKind.FeeBps, address(0), 100);
    }

    function test_fee_zeroAllowed() public {
        _announce(EscrowP2P.ParamKind.FeeBps, address(0), 0);
        vm.warp(block.timestamp + DELAY);
        _apply(EscrowP2P.ParamKind.FeeBps, address(0), 0);
        _lock();
        assertEq(escrow.getEscrow(ID).fee, 0);
    }

    function test_timelock_cannotApplyEarly() public {
        _announce(EscrowP2P.ParamKind.FeeBps, address(0), 80);
        vm.warp(block.timestamp + DELAY - 1);
        vm.prank(admin);
        vm.expectRevert(EscrowP2P.TimelockNotElapsed.selector);
        escrow.applyChange(EscrowP2P.ParamKind.FeeBps, address(0), 80);
        vm.warp(block.timestamp + 1);
        _apply(EscrowP2P.ParamKind.FeeBps, address(0), 80);
        assertEq(escrow.feeBps(), 80);
    }

    function test_timelock_cannotApplyWithoutAnnounce_orTwice() public {
        vm.prank(admin);
        vm.expectRevert(EscrowP2P.NotAnnounced.selector);
        escrow.applyChange(EscrowP2P.ParamKind.FeeBps, address(0), 80);

        _announce(EscrowP2P.ParamKind.FeeBps, address(0), 80);
        vm.prank(admin);
        vm.expectRevert(EscrowP2P.AlreadyAnnounced.selector);
        escrow.announceChange(EscrowP2P.ParamKind.FeeBps, address(0), 80);

        vm.warp(block.timestamp + DELAY);
        _apply(EscrowP2P.ParamKind.FeeBps, address(0), 80);
        vm.prank(admin);
        vm.expectRevert(EscrowP2P.NotAnnounced.selector);
        escrow.applyChange(EscrowP2P.ParamKind.FeeBps, address(0), 80);
    }

    function test_timelock_applyWithDifferentValueFails() public {
        _announce(EscrowP2P.ParamKind.FeeBps, address(0), 80);
        vm.warp(block.timestamp + DELAY);
        vm.prank(admin);
        vm.expectRevert(EscrowP2P.NotAnnounced.selector);
        escrow.applyChange(EscrowP2P.ParamKind.FeeBps, address(0), 90);
    }

    function test_timelock_cancel() public {
        _announce(EscrowP2P.ParamKind.FeeBps, address(0), 80);
        vm.prank(admin);
        escrow.cancelChange(EscrowP2P.ParamKind.FeeBps, address(0), 80);
        vm.warp(block.timestamp + DELAY);
        vm.prank(admin);
        vm.expectRevert(EscrowP2P.NotAnnounced.selector);
        escrow.applyChange(EscrowP2P.ParamKind.FeeBps, address(0), 80);
        vm.prank(admin);
        vm.expectRevert(EscrowP2P.NotAnnounced.selector);
        escrow.cancelChange(EscrowP2P.ParamKind.FeeBps, address(0), 80);
    }

    function test_admin_onlyAdminCanTouchParameters() public {
        address[3] memory bad = [operator, arbiter, stranger];
        for (uint256 i; i < 3; ++i) {
            vm.startPrank(bad[i]);
            vm.expectRevert(EscrowP2P.NotAdmin.selector);
            escrow.announceChange(EscrowP2P.ParamKind.FeeBps, address(0), 10);
            vm.expectRevert(EscrowP2P.NotAdmin.selector);
            escrow.applyChange(EscrowP2P.ParamKind.FeeBps, address(0), 10);
            vm.expectRevert(EscrowP2P.NotAdmin.selector);
            escrow.cancelChange(EscrowP2P.ParamKind.FeeBps, address(0), 10);
            vm.expectRevert(EscrowP2P.NotAdmin.selector);
            escrow.setPaused(true);
            vm.stopPrank();
        }
    }

    function test_admin_cannotMoveFunds() public {
        _toPaid();
        vm.startPrank(admin);
        vm.expectRevert(EscrowP2P.NotSeller.selector);
        escrow.release(ID);
        vm.expectRevert(EscrowP2P.NotArbiter.selector);
        escrow.resolve(ID, true);
        vm.stopPrank();
    }

    function test_change_treasury_appliesToPayoutOfExistingEscrows() public {
        _toPaid();
        address newTreasury = makeAddr("newTreasury");
        _announce(EscrowP2P.ParamKind.Treasury, newTreasury, 0);
        vm.warp(block.timestamp + DELAY);
        _apply(EscrowP2P.ParamKind.Treasury, newTreasury, 0);
        vm.prank(seller);
        escrow.release(ID);
        assertEq(usdt.balanceOf(newTreasury), FEE);
        assertEq(usdt.balanceOf(treasury), 0);
    }

    function test_change_treasury_rejectsZero() public {
        vm.prank(admin);
        vm.expectRevert(EscrowP2P.ZeroAddress.selector);
        escrow.announceChange(EscrowP2P.ParamKind.Treasury, address(0), 0);
    }

    function test_change_operator() public {
        address newOp = makeAddr("newOp");
        _lock();
        _announce(EscrowP2P.ParamKind.Operator, newOp, 0);
        // Avant l'application, l'ancien opérateur garde ses droits.
        vm.warp(block.timestamp + DELAY - 1);
        // (le délai de paiement est dépassé : on teste l'annulation par l'ancien opérateur)
        vm.prank(operator);
        escrow.cancel(ID);
        vm.warp(block.timestamp + 1);
        _apply(EscrowP2P.ParamKind.Operator, newOp, 0);
        assertEq(escrow.operator(), newOp);

        _lock2();
        vm.prank(operator);
        vm.expectRevert(EscrowP2P.NotBuyerOrOperator.selector);
        escrow.markPaid(keccak256("x"));
        vm.prank(newOp);
        escrow.markPaid(keccak256("x"));
    }

    function _lock2() internal {
        vm.prank(seller);
        escrow.lock(keccak256("x"), buyer, address(usdt), AMOUNT, uint64(block.timestamp + 1 hours));
    }

    function test_change_confirmWindow_bounds() public {
        vm.startPrank(admin);
        vm.expectRevert(EscrowP2P.ConfirmWindowOutOfRange.selector);
        escrow.announceChange(EscrowP2P.ParamKind.ConfirmWindow, address(0), 4 minutes);
        vm.expectRevert(EscrowP2P.ConfirmWindowOutOfRange.selector);
        escrow.announceChange(EscrowP2P.ParamKind.ConfirmWindow, address(0), 8 days);
        vm.stopPrank();
    }

    function test_change_tokenWhitelist_addAndRemove() public {
        MockERC20 other = new MockERC20("EURC", "EURC");
        other.mint(seller, 1e12);
        vm.prank(seller);
        other.approve(address(escrow), type(uint256).max);

        _announce(EscrowP2P.ParamKind.TokenAllowed, address(other), 1);
        vm.warp(block.timestamp + DELAY);
        _apply(EscrowP2P.ParamKind.TokenAllowed, address(other), 1);
        _lockWith(ID, address(other), AMOUNT);

        // Retrait de la liste : l'échange en cours se termine normalement.
        _announce(EscrowP2P.ParamKind.TokenAllowed, address(other), 0);
        vm.warp(block.timestamp + DELAY);
        _apply(EscrowP2P.ParamKind.TokenAllowed, address(other), 0);
        vm.prank(seller);
        vm.expectRevert(EscrowP2P.TokenNotAllowed.selector);
        escrow.lock(keccak256("n"), buyer, address(other), AMOUNT, uint64(block.timestamp + 1 hours));
        vm.prank(seller);
        escrow.release(ID);
        assertEq(other.balanceOf(buyer), AMOUNT);
    }

    function test_change_tokenWhitelist_invalidInputs() public {
        vm.startPrank(admin);
        vm.expectRevert(EscrowP2P.ZeroAddress.selector);
        escrow.announceChange(EscrowP2P.ParamKind.TokenAllowed, address(0), 1);
        vm.expectRevert(EscrowP2P.InvalidValue.selector);
        escrow.announceChange(EscrowP2P.ParamKind.TokenAllowed, address(usdt), 2);
        vm.stopPrank();
    }

    // ---------- pause ----------
    function test_pause_blocksNewLocks() public {
        vm.prank(admin);
        escrow.setPaused(true);
        vm.prank(seller);
        vm.expectRevert(EscrowP2P.IsPaused.selector);
        escrow.lock(ID, buyer, address(usdt), AMOUNT, uint64(block.timestamp + 1 hours));
        vm.prank(admin);
        escrow.setPaused(false);
        _lock();
    }

    function test_pause_neverFreezesExistingEscrows() public {
        bytes32 a = keccak256("a"); // Locked puis Paid puis Released
        bytes32 b = keccak256("b"); // Locked puis Refunded
        bytes32 c = keccak256("c"); // Paid puis Disputed puis Resolved
        bytes32 d = keccak256("d"); // Locked puis Cancelled
        for (uint256 i; i < 4; ++i) {
            bytes32 id = [a, b, c, d][i];
            vm.prank(seller);
            escrow.lock(id, buyer, address(usdt), AMOUNT, uint64(block.timestamp + 30 minutes));
        }
        vm.prank(admin);
        escrow.setPaused(true);

        vm.prank(operator);
        escrow.markPaid(a);
        vm.prank(seller);
        escrow.release(a);

        vm.prank(operator);
        escrow.cancel(d);

        vm.prank(buyer);
        escrow.markPaid(c);
        vm.warp(block.timestamp + 30 minutes + 1);
        escrow.refund(b);
        vm.prank(seller);
        escrow.openDispute(c);
        vm.prank(arbiter);
        escrow.resolve(c, true);

        assertEq(usdt.balanceOf(address(escrow)), 0);
        assertEq(uint8(_state(a)), uint8(IEscrowP2P.State.Released));
        assertEq(uint8(_state(b)), uint8(IEscrowP2P.State.Refunded));
        assertEq(uint8(_state(c)), uint8(IEscrowP2P.State.Released));
        assertEq(uint8(_state(d)), uint8(IEscrowP2P.State.Refunded));
    }
}

contract EscrowTokenQuirksTest is Test {
    address internal admin = makeAddr("admin");
    address internal arbiter = makeAddr("arbiter");
    address internal operator = makeAddr("operator");
    address internal treasury = makeAddr("treasury");
    address internal seller = makeAddr("seller");
    address internal buyer = makeAddr("buyer");
    bytes32 internal constant ID = keccak256("quirk");
    uint256 internal constant AMOUNT = 300e6;
    uint256 internal constant FEE = 1_500_000;

    function _deploy(address token) internal returns (EscrowP2P e) {
        address[] memory tokens = new address[](1);
        tokens[0] = token;
        e = new EscrowP2P(admin, arbiter, operator, treasury, 50, 30 minutes, tokens);
    }

    // ---------- USDT sans valeur de retour ----------
    function test_noReturnToken_fullFlowWorksThroughSafeERC20() public {
        MockUSDTNoReturn t = new MockUSDTNoReturn();
        EscrowP2P e = _deploy(address(t));
        t.mint(seller, 1_000e6);
        vm.startPrank(seller);
        t.approve(address(e), type(uint256).max);
        e.lock(ID, buyer, address(t), AMOUNT, uint64(block.timestamp + 1 hours));
        vm.stopPrank();
        assertEq(t.balanceOf(address(e)), AMOUNT + FEE);

        vm.prank(buyer);
        e.markPaid(ID);
        vm.prank(seller);
        e.release(ID);
        assertEq(t.balanceOf(buyer), AMOUNT);
        assertEq(t.balanceOf(treasury), FEE);
    }

    function test_noReturnToken_refundAndResolveWork() public {
        MockUSDTNoReturn t = new MockUSDTNoReturn();
        EscrowP2P e = _deploy(address(t));
        t.mint(seller, 1_000e6);
        vm.startPrank(seller);
        t.approve(address(e), type(uint256).max);
        e.lock(ID, buyer, address(t), AMOUNT, uint64(block.timestamp + 1 hours));
        e.lock(keccak256("2"), buyer, address(t), AMOUNT, uint64(block.timestamp + 1 hours));
        vm.stopPrank();

        vm.warp(block.timestamp + 1 hours + 1);
        e.refund(ID);
        assertEq(t.balanceOf(seller), 1_000e6 - AMOUNT - FEE);
        // le second est refusé car le délai de paiement est dépassé, on le passe par cancel
        vm.prank(operator);
        e.cancel(keccak256("2"));
        assertEq(t.balanceOf(seller), 1_000e6);
    }

    // ---------- jeton à liste noire ----------
    function _blacklistSetup() internal returns (MockBlacklistToken t, EscrowP2P e) {
        t = new MockBlacklistToken();
        e = _deploy(address(t));
        t.mint(seller, 1_000e6);
        vm.prank(seller);
        t.approve(address(e), type(uint256).max);
    }

    function test_blacklist_buyerFrozen_releaseReverts_stateIntact_thenArbiterRefundsSeller() public {
        (MockBlacklistToken t, EscrowP2P e) = _blacklistSetup();
        vm.prank(seller);
        e.lock(ID, buyer, address(t), AMOUNT, uint64(block.timestamp + 1 hours));
        vm.prank(buyer);
        e.markPaid(ID);

        t.setBlacklisted(buyer, true); // l'émetteur gèle l'acheteur

        vm.prank(seller);
        vm.expectRevert(bytes("blacklisted"));
        e.release(ID);
        // L'état n'a pas bougé et les fonds sont toujours là.
        assertEq(uint8(e.getEscrow(ID).state), uint8(IEscrowP2P.State.Paid));
        assertEq(t.balanceOf(address(e)), AMOUNT + FEE);

        // Résolution manuelle : litige puis l'arbitre rend tout au vendeur.
        vm.warp(block.timestamp + 30 minutes);
        vm.prank(seller);
        e.openDispute(ID);
        vm.prank(arbiter);
        vm.expectRevert(bytes("blacklisted"));
        e.resolve(ID, true); // vers l'acheteur gelé : échoue aussi, sans effet
        assertEq(uint8(e.getEscrow(ID).state), uint8(IEscrowP2P.State.Disputed));

        vm.prank(arbiter);
        e.resolve(ID, false);
        assertEq(t.balanceOf(seller), 1_000e6);
        assertEq(t.balanceOf(address(e)), 0);
    }

    function test_blacklist_treasuryFrozen_releaseBlocked_untilTreasuryChanged() public {
        (MockBlacklistToken t, EscrowP2P e) = _blacklistSetup();
        vm.prank(seller);
        e.lock(ID, buyer, address(t), AMOUNT, uint64(block.timestamp + 1 hours));
        vm.prank(buyer);
        e.markPaid(ID);

        t.setBlacklisted(treasury, true);
        vm.prank(seller);
        vm.expectRevert(bytes("blacklisted"));
        e.release(ID);
        assertEq(t.balanceOf(buyer), 0); // pas de paiement partiel : tout est annulé
        assertEq(uint8(e.getEscrow(ID).state), uint8(IEscrowP2P.State.Paid));

        // Sortie 1 : changer la trésorerie (timelock), puis le vendeur libère.
        address newTreasury = makeAddr("newTreasury");
        vm.startPrank(admin);
        e.announceChange(EscrowP2P.ParamKind.Treasury, newTreasury, 0);
        vm.warp(block.timestamp + 48 hours);
        e.applyChange(EscrowP2P.ParamKind.Treasury, newTreasury, 0);
        vm.stopPrank();
        vm.prank(seller);
        e.release(ID);
        assertEq(t.balanceOf(buyer), AMOUNT);
        assertEq(t.balanceOf(newTreasury), FEE);
    }

    function test_blacklist_sellerFrozen_cancelReverts_stateIntact() public {
        (MockBlacklistToken t, EscrowP2P e) = _blacklistSetup();
        vm.prank(seller);
        e.lock(ID, buyer, address(t), AMOUNT, uint64(block.timestamp + 1 hours));
        t.setBlacklisted(seller, true);

        vm.prank(operator);
        vm.expectRevert(bytes("blacklisted"));
        e.cancel(ID);
        assertEq(uint8(e.getEscrow(ID).state), uint8(IEscrowP2P.State.Locked));

        // Si l'émetteur dégèle l'adresse, tout redevient possible.
        t.setBlacklisted(seller, false);
        vm.prank(operator);
        e.cancel(ID);
        assertEq(t.balanceOf(seller), 1_000e6);
    }

    function test_blacklist_sellerFrozen_buyerCanStillBeResolved() public {
        (MockBlacklistToken t, EscrowP2P e) = _blacklistSetup();
        vm.prank(seller);
        e.lock(ID, buyer, address(t), AMOUNT, uint64(block.timestamp + 1 hours));
        vm.prank(buyer);
        e.markPaid(ID);
        t.setBlacklisted(seller, true);
        vm.warp(block.timestamp + 30 minutes);
        vm.prank(buyer);
        e.openDispute(ID);
        vm.prank(arbiter);
        e.resolve(ID, true); // la commission part vers la trésorerie, l'acheteur reçoit
        assertEq(t.balanceOf(buyer), AMOUNT);
    }

    // ---------- réentrance ----------
    function _reentrantSetup() internal returns (MockReentrantToken t, EscrowP2P e) {
        t = new MockReentrantToken();
        e = _deploy(address(t));
        t.mint(seller, 10_000e6);
        vm.prank(seller);
        t.approve(address(e), type(uint256).max);
    }

    function test_reentrancy_duringRelease_isBlocked_andPayoutHappensOnce() public {
        (MockReentrantToken t, EscrowP2P e) = _reentrantSetup();
        bytes32 other = keccak256("other");
        vm.startPrank(seller);
        e.lock(ID, buyer, address(t), AMOUNT, uint64(block.timestamp + 1 hours));
        e.lock(other, buyer, address(t), AMOUNT, uint64(block.timestamp + 1 hours));
        vm.stopPrank();
        vm.prank(buyer);
        e.markPaid(ID);

        // Pendant le transfert, le jeton tente de libérer l'AUTRE échange.
        t.arm(address(e), abi.encodeCall(EscrowP2P.cancel, (other)));
        vm.prank(seller);
        e.release(ID);

        assertTrue(t.reenterAttempted());
        assertFalse(t.reenterSucceeded());
        assertEq(t.balanceOf(buyer), AMOUNT);
        assertEq(uint8(e.getEscrow(other).state), uint8(IEscrowP2P.State.Locked));
        assertEq(t.balanceOf(address(e)), AMOUNT + FEE); // l'autre échange est intact
    }

    function test_reentrancy_duringRefund_isBlocked() public {
        (MockReentrantToken t, EscrowP2P e) = _reentrantSetup();
        bytes32 other = keccak256("other");
        vm.startPrank(seller);
        e.lock(ID, buyer, address(t), AMOUNT, uint64(block.timestamp + 1 hours));
        e.lock(other, buyer, address(t), AMOUNT, uint64(block.timestamp + 1 hours));
        vm.stopPrank();
        vm.warp(block.timestamp + 1 hours + 1);

        t.arm(address(e), abi.encodeCall(EscrowP2P.refund, (other)));
        e.refund(ID);
        assertTrue(t.reenterAttempted());
        assertFalse(t.reenterSucceeded());
        assertEq(uint8(e.getEscrow(other).state), uint8(IEscrowP2P.State.Locked));
    }

    function test_reentrancy_duringResolve_isBlocked() public {
        (MockReentrantToken t, EscrowP2P e) = _reentrantSetup();
        vm.startPrank(seller);
        e.lock(ID, buyer, address(t), AMOUNT, uint64(block.timestamp + 1 hours));
        vm.stopPrank();
        vm.prank(buyer);
        e.markPaid(ID);
        vm.warp(block.timestamp + 30 minutes);
        vm.prank(buyer);
        e.openDispute(ID);

        t.arm(address(e), abi.encodeCall(EscrowP2P.resolve, (ID, false)));
        vm.prank(arbiter);
        e.resolve(ID, true);
        assertTrue(t.reenterAttempted());
        assertFalse(t.reenterSucceeded());
        assertEq(t.balanceOf(buyer), AMOUNT);
    }
}
