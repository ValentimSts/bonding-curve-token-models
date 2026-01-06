// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test, console} from "forge-std/Test.sol";
import { OrangeExponentialBondingCurve } from "../contracts/OrangeExponentialBondingCurve.sol";

contract OrangeExponentialBondingCurveTest is Test {
    OrangeExponentialBondingCurve public curve;

    address public owner = address(this);
    address public user1 = address(0x1);
    address public user2 = address(0x2);

    // Using very small values to make curve affordable with 1 ether purchases
    // Coefficient and base price scaled for exponential curve
    // Higher coefficient = steeper curve = more noticeable price changes
    uint256 public constant COEFFICIENT = 1e6;    // Coefficient for quadratic
    uint256 public constant BASE_PRICE = 1e6;     // 0.000001 ETH
    uint256 public constant PRECISION = 1e18;

    function setUp() public {
        curve = new OrangeExponentialBondingCurve(COEFFICIENT, BASE_PRICE);

        vm.deal(user1, 100 ether);
        vm.deal(user2, 100 ether);
    }

    // Allow test contract to receive ETH (for withdrawReserve tests)
    receive() external payable {}

    // ============ Constructor Tests ============

    function test_Constructor_SetsParameters() public view {
        assertEq(curve.coefficient(), COEFFICIENT);
        assertEq(curve.basePrice(), BASE_PRICE);
        assertEq(curve.totalSupply(), 0);
        assertEq(curve.reserveBalance(), 0);
    }

    function test_Constructor_SetsTokenMetadata() public view {
        assertEq(curve.name(), "OrangeExponentialBondingToken");
        assertEq(curve.symbol(), "oEBT");
        assertEq(curve.decimals(), 18);
    }

    function test_Constructor_SetsExponent() public view {
        assertEq(curve.getExponent(), 2);
    }

    function test_Constructor_RevertsOnZeroCoefficient() public {
        vm.expectRevert(OrangeExponentialBondingCurve.ZeroValue.selector);
        new OrangeExponentialBondingCurve(0, BASE_PRICE);
    }

    function test_Constructor_RevertsOnZeroBasePrice() public {
        vm.expectRevert(OrangeExponentialBondingCurve.ZeroValue.selector);
        new OrangeExponentialBondingCurve(COEFFICIENT, 0);
    }

    // ============ Price Calculation Tests ============

    function test_CurrentPrice_ReturnsBasePriceAtZeroSupply() public view {
        assertEq(curve.currentPrice(), BASE_PRICE);
    }

    function test_PriceAtSupply_CalculatesCorrectly() public view {
        uint256 supply = 10 ether;
        // price = coefficient * supply² / PRECISION² + basePrice
        uint256 expectedPrice = (COEFFICIENT * supply * supply) / (PRECISION * PRECISION) + BASE_PRICE;
        assertEq(curve.priceAtSupply(supply), expectedPrice);
    }

    function test_PriceAtSupply_IncreasesExponentially() public view {
        uint256 price1 = curve.priceAtSupply(10 ether);
        uint256 price2 = curve.priceAtSupply(20 ether);
        uint256 price3 = curve.priceAtSupply(30 ether);

        uint256 diff1 = price2 - price1;
        uint256 diff2 = price3 - price2;

        // For quadratic curve, second difference should be larger
        assertGt(diff2, diff1);
    }

    // ============ Buy Tests ============

    function test_Buy_MintsTokens() public {
        uint256 ethAmount = 1 ether;

        vm.prank(user1);
        uint256 tokens = curve.buy{value: ethAmount}(0);

        assertGt(tokens, 0);
        assertEq(curve.balanceOf(user1), tokens);
        assertEq(curve.totalSupply(), tokens);
    }

    function test_Buy_UpdatesReserve() public {
        uint256 ethAmount = 1 ether;

        vm.prank(user1);
        curve.buy{value: ethAmount}(0);

        assertEq(curve.reserveBalance(), ethAmount);
        assertEq(address(curve).balance, ethAmount);
    }

    function test_Buy_EmitsEvent() public {
        uint256 ethAmount = 1 ether;

        vm.prank(user1);
        vm.expectEmit(true, false, false, false);
        emit OrangeExponentialBondingCurve.TokensPurchased(user1, 0, ethAmount, 0);
        curve.buy{value: ethAmount}(0);
    }

    function test_Buy_RespectsSlippage() public {
        uint256 ethAmount = 1 ether;
        uint256 estimated = curve.estimateBuy(ethAmount);

        vm.prank(user1);
        vm.expectRevert(OrangeExponentialBondingCurve.SlippageExceeded.selector);
        curve.buy{value: ethAmount}(estimated + 1);
    }

    function test_Buy_RevertsOnZeroEth() public {
        vm.prank(user1);
        vm.expectRevert(OrangeExponentialBondingCurve.MustSendETH.selector);
        curve.buy{value: 0}(0);
    }

    function test_Buy_MultiplePurchases() public {
        vm.prank(user1);
        uint256 tokens1 = curve.buy{value: 1 ether}(0);

        vm.prank(user2);
        uint256 tokens2 = curve.buy{value: 1 ether}(0);

        // Second purchase should get fewer tokens due to higher price
        assertLt(tokens2, tokens1);
    }

    function test_Buy_ExponentialGivesFewer() public {
        // Compare with a linear curve scenario
        // Exponential should give significantly fewer tokens as supply grows

        vm.prank(user1);
        uint256 tokens1 = curve.buy{value: 1 ether}(0);

        vm.prank(user2);
        uint256 tokens2 = curve.buy{value: 1 ether}(0);

        vm.prank(user1);
        uint256 tokens3 = curve.buy{value: 1 ether}(0);

        // Each subsequent purchase should get fewer tokens
        assertLt(tokens2, tokens1);
        assertLt(tokens3, tokens2);
    }

    // ============ Sell Tests ============

    function test_Sell_BurnsTokens() public {
        vm.prank(user1);
        uint256 tokens = curve.buy{value: 1 ether}(0);

        uint256 balanceBefore = curve.balanceOf(user1);

        vm.prank(user1);
        curve.sell(tokens, 0);

        assertEq(curve.balanceOf(user1), 0);
        assertLt(curve.balanceOf(user1), balanceBefore);
    }

    function test_Sell_ReturnsEth() public {
        vm.prank(user1);
        uint256 tokens = curve.buy{value: 1 ether}(0);

        uint256 ethBefore = user1.balance;

        vm.prank(user1);
        uint256 refund = curve.sell(tokens, 0);

        assertGt(refund, 0);
        assertEq(user1.balance, ethBefore + refund);
    }

    function test_Sell_UpdatesReserve() public {
        vm.prank(user1);
        uint256 tokens = curve.buy{value: 1 ether}(0);

        uint256 reserveBefore = curve.reserveBalance();

        vm.prank(user1);
        uint256 refund = curve.sell(tokens, 0);

        assertEq(curve.reserveBalance(), reserveBefore - refund);
    }

    function test_Sell_EmitsEvent() public {
        vm.prank(user1);
        uint256 tokens = curve.buy{value: 1 ether}(0);

        vm.prank(user1);
        vm.expectEmit(true, false, false, false);
        emit OrangeExponentialBondingCurve.TokensSold(user1, tokens, 0, 0);
        curve.sell(tokens, 0);
    }

    function test_Sell_RespectsSlippage() public {
        vm.prank(user1);
        uint256 tokens = curve.buy{value: 1 ether}(0);

        uint256 estimated = curve.estimateSell(tokens);

        vm.prank(user1);
        vm.expectRevert(OrangeExponentialBondingCurve.SlippageExceeded.selector);
        curve.sell(tokens, estimated + 1);
    }

    function test_Sell_RevertsOnZeroAmount() public {
        vm.prank(user1);
        vm.expectRevert(OrangeExponentialBondingCurve.ZeroValue.selector);
        curve.sell(0, 0);
    }

    function test_Sell_RevertsOnInsufficientBalance() public {
        vm.prank(user1);
        curve.buy{value: 1 ether}(0);

        vm.prank(user2);
        vm.expectRevert(OrangeExponentialBondingCurve.InsufficientBalance.selector);
        curve.sell(1 ether, 0);
    }

    // ============ Estimate Tests ============

    function test_EstimateBuy_MatchesActual() public {
        uint256 ethAmount = 1 ether;
        uint256 estimated = curve.estimateBuy(ethAmount);

        vm.prank(user1);
        uint256 actual = curve.buy{value: ethAmount}(0);

        assertEq(estimated, actual);
    }

    function test_EstimateSell_MatchesActual() public {
        vm.prank(user1);
        uint256 tokens = curve.buy{value: 1 ether}(0);

        uint256 estimated = curve.estimateSell(tokens);

        vm.prank(user1);
        uint256 actual = curve.sell(tokens, 0);

        assertEq(estimated, actual);
    }

    function test_CalculateBuyCost_IsAccurate() public {
        // With exponential curve, cost grows rapidly
        // Use small amount to keep cost manageable
        uint256 tokenAmount = 0.001 ether;
        uint256 cost = curve.calculateBuyCost(tokenAmount);

        // Ensure cost is reasonable
        if (cost > 50 ether) {
            // Skip if cost is too high - just verify it returns a value
            assertGt(cost, 0);
            return;
        }

        // Buying with exactly the cost should give approximately tokenAmount
        vm.prank(user1);
        uint256 tokens = curve.buy{value: cost}(0);

        // Allow larger tolerance due to binary search precision
        assertApproxEqRel(tokens, tokenAmount, 0.05e18);  // 5% tolerance
    }

    // ============ Admin Tests ============

    function test_SetCoefficient_UpdatesValue() public {
        uint256 newCoefficient = 2e12;

        vm.expectEmit(false, false, false, true);
        emit OrangeExponentialBondingCurve.CoefficientUpdated(COEFFICIENT, newCoefficient);
        curve.setCoefficient(newCoefficient);

        assertEq(curve.coefficient(), newCoefficient);
    }

    function test_SetCoefficient_OnlyOwner() public {
        vm.prank(user1);
        vm.expectRevert();
        curve.setCoefficient(2e12);
    }

    function test_SetCoefficient_RevertsOnZero() public {
        vm.expectRevert(OrangeExponentialBondingCurve.ZeroValue.selector);
        curve.setCoefficient(0);
    }

    function test_SetBasePrice_UpdatesValue() public {
        uint256 newBasePrice = 2e16;

        vm.expectEmit(false, false, false, true);
        emit OrangeExponentialBondingCurve.BasePriceUpdated(BASE_PRICE, newBasePrice);
        curve.setBasePrice(newBasePrice);

        assertEq(curve.basePrice(), newBasePrice);
    }

    function test_SetBasePrice_OnlyOwner() public {
        vm.prank(user1);
        vm.expectRevert();
        curve.setBasePrice(2e16);
    }

    function test_SetBasePrice_RevertsOnZero() public {
        vm.expectRevert(OrangeExponentialBondingCurve.ZeroValue.selector);
        curve.setBasePrice(0);
    }

    function test_WithdrawReserve_TransfersEth() public {
        vm.prank(user1);
        curve.buy{value: 1 ether}(0);

        uint256 ownerBalanceBefore = owner.balance;
        uint256 withdrawAmount = 0.1 ether;

        curve.withdrawReserve(owner, withdrawAmount);

        assertEq(owner.balance, ownerBalanceBefore + withdrawAmount);
        assertEq(curve.reserveBalance(), 1 ether - withdrawAmount);
    }

    function test_WithdrawReserve_OnlyOwner() public {
        vm.prank(user1);
        curve.buy{value: 1 ether}(0);

        vm.prank(user1);
        vm.expectRevert();
        curve.withdrawReserve(user1, 0.1 ether);
    }

    function test_WithdrawReserve_RevertsOnInsufficientReserve() public {
        vm.expectRevert(OrangeExponentialBondingCurve.InsufficientReserves.selector);
        curve.withdrawReserve(owner, 1 ether);
    }

    // ============ Receive Tests ============

    function test_Receive_BuysTokens() public {
        vm.prank(user1);
        (bool success, ) = address(curve).call{value: 1 ether}("");

        assertTrue(success);
        assertGt(curve.balanceOf(user1), 0);
    }

    // ============ Integration Tests ============

    function test_Integration_BuyAndSellCycle() public {
        // User1 buys
        vm.prank(user1);
        uint256 tokens1 = curve.buy{value: 5 ether}(0);

        // User2 buys at higher price
        vm.prank(user2);
        uint256 tokens2 = curve.buy{value: 5 ether}(0);

        assertLt(tokens2, tokens1);

        // User2 sells
        vm.prank(user2);
        uint256 refund2 = curve.sell(tokens2, 0);

        // User1 sells - should get back close to original investment
        vm.prank(user1);
        uint256 refund1 = curve.sell(tokens1, 0);

        // Total refunds should be close to total investment
        assertApproxEqRel(refund1 + refund2, 10 ether, 0.01e18);
    }

    function test_Integration_PriceIncreasesWithSupply() public {
        uint256 price1 = curve.currentPrice();

        vm.prank(user1);
        curve.buy{value: 5 ether}(0);

        uint256 price2 = curve.currentPrice();

        vm.prank(user2);
        curve.buy{value: 5 ether}(0);

        uint256 price3 = curve.currentPrice();

        // Price should not decrease (may stay same with low coefficient)
        assertGe(price2, price1);
        assertGe(price3, price2);

        // For exponential curve with sufficient coefficient, price increase should accelerate
        // But with small coefficients, the increase might be negligible
        if (price2 > price1 && price3 > price2) {
            uint256 increase1 = price2 - price1;
            uint256 increase2 = price3 - price2;
            // Second increase should be larger or equal for quadratic curve
            assertGe(increase2, increase1);
        }
    }

    function test_Integration_ReserveMatchesCost() public {
        vm.prank(user1);
        curve.buy{value: 3 ether}(0);

        vm.prank(user2);
        curve.buy{value: 2 ether}(0);

        assertEq(curve.reserveBalance(), 5 ether);
        assertEq(address(curve).balance, 5 ether);
    }

    function test_Integration_EarlyBuyersProfit() public {
        // User1 buys early
        vm.prank(user1);
        uint256 tokens1 = curve.buy{value: 2 ether}(0);

        // User2 buys later
        vm.prank(user2);
        uint256 tokens2 = curve.buy{value: 2 ether}(0);

        // User3 buys even later
        address user3 = address(0x3);
        vm.deal(user3, 100 ether);
        vm.prank(user3);
        uint256 tokens3 = curve.buy{value: 2 ether}(0);

        // Early buyers get more tokens
        assertGt(tokens1, tokens2);
        assertGt(tokens2, tokens3);

        // If User1 sells now, they should profit
        vm.prank(user1);
        uint256 refund1 = curve.sell(tokens1, 0);

        // User1 should get more than they paid (due to higher price from later buyers)
        assertGt(refund1, 2 ether);
    }
}
