// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/**
 * @title OrangeLinearBondingCurve
 * @notice ERC20 token with linear bonding curve pricing.
 *
 * @dev Price-Supply Relationship:
 *      price(supply) = slope * supply + basePrice
 *
 *      The cost to buy tokens is the integral of the price function:
 *      cost = integral(slope * s + basePrice) from s1 to s2
 *           = slope * (s2² - s1²) / 2 + basePrice * (s2 - s1)
 *
 *      This creates a predictable, linear price increase as supply grows.
 *      Reserve currency is ETH.
 */
contract OrangeLinearBondingCurve is ERC20, Ownable, ReentrancyGuard {
    // ============ Custom Errors ============

    /// @notice Thrown when a value that must be positive is zero
    error ZeroValue();

    /// @notice Thrown when buy() is called without sending ETH
    error MustSendETH();

    /// @notice Thrown when calculated token amount is zero
    error AmountTooSmall();

    /// @notice Thrown when slippage protection is triggered
    error SlippageExceeded();

    /// @notice Thrown when seller has insufficient token balance
    error InsufficientBalance();

    /// @notice Thrown when reserve balance is insufficient
    error InsufficientReserves();

    /// @notice Thrown when address is zero
    error InvalidAddress();

    /// @notice Thrown when ETH transfer fails
    error ETHTransferFailed();

    /// @notice Thrown when supply range is invalid (s2 < s1)
    error InvalidSupplyRange();
    // ============ Events ============

    event TokensPurchased(
        address indexed buyer,
        uint256 amount,
        uint256 cost,
        uint256 newSupply
    );

    event TokensSold(
        address indexed seller,
        uint256 amount,
        uint256 refund,
        uint256 newSupply
    );

    event SlopeUpdated(uint256 oldSlope, uint256 newSlope);
    event BasePriceUpdated(uint256 oldPrice, uint256 newPrice);
    event ReserveWithdrawn(address indexed to, uint256 amount);

    // ============ Modifiers ============

    /// @dev Ensures the provided value is greater than zero
    modifier nonZeroValue(uint256 value) {
        if (value == 0) revert ZeroValue();
        _;
    }

    // ============ Constants ============

    /// @notice Precision for calculations (18 decimals)
    uint256 public constant PRECISION = 1e18;

    // ============ State Variables ============

    /// @notice Slope of the bonding curve (price increase per token)
    uint256 public slope;

    /// @notice Base price when supply is zero
    uint256 public basePrice;

    /// @notice Total ETH reserves held by the contract
    uint256 public reserveBalance;

    // ============ Constructor ============

    /**
     * @notice Deploys the linear bonding curve token.
     * @param slope_ Price increase per token (in wei per token)
     * @param basePrice_ Starting price when supply is zero (in wei)
     */
    constructor(
        uint256 slope_,
        uint256 basePrice_
    ) ERC20("OrangeLinearBondingToken", "oLBT") Ownable(msg.sender) {
        if (slope_ == 0) revert ZeroValue();
        if (basePrice_ == 0) revert ZeroValue();

        slope = slope_;
        basePrice = basePrice_;
    }

    // ============ External Functions ============

    /**
     * @notice Buys tokens by sending ETH.
     * @param minTokens Minimum tokens to receive (slippage protection)
     * @return amount Number of tokens purchased
     */
    function buy(uint256 minTokens) external payable nonReentrant returns (uint256 amount) {
        if (msg.value == 0) revert MustSendETH();

        uint256 currentSupply = totalSupply();
        amount = _calculatePurchaseAmount(currentSupply, msg.value);

        if (amount == 0) revert AmountTooSmall();
        if (amount < minTokens) revert SlippageExceeded();

        reserveBalance += msg.value;
        _mint(msg.sender, amount);

        emit TokensPurchased(msg.sender, amount, msg.value, totalSupply());
    }

    /**
     * @notice Sells tokens for ETH.
     * @param amount Number of tokens to sell
     * @param minRefund Minimum ETH to receive (slippage protection)
     * @return refund Amount of ETH returned
     */
    function sell(uint256 amount, uint256 minRefund) external nonReentrant returns (uint256 refund) {
        if (amount == 0) revert ZeroValue();
        if (balanceOf(msg.sender) < amount) revert InsufficientBalance();

        uint256 currentSupply = totalSupply();
        refund = _calculateSaleRefund(currentSupply, amount);

        if (refund == 0) revert AmountTooSmall();
        if (refund < minRefund) revert SlippageExceeded();
        if (refund > reserveBalance) revert InsufficientReserves();

        _burn(msg.sender, amount);
        reserveBalance -= refund;

        (bool success, ) = payable(msg.sender).call{value: refund}("");
        if (!success) revert ETHTransferFailed();

        emit TokensSold(msg.sender, amount, refund, totalSupply());
    }

    // ============ View Functions ============

    /**
     * @notice Returns the current token price.
     * @return Current price in wei
     */
    function currentPrice() external view returns (uint256) {
        return _priceAtSupply(totalSupply());
    }

    /**
     * @notice Calculates the price at a given supply level.
     * @param supply The supply level to query
     * @return Price in wei at the given supply
     */
    function priceAtSupply(uint256 supply) external view returns (uint256) {
        return _priceAtSupply(supply);
    }

    /**
     * @notice Estimates tokens received for a given ETH amount.
     * @param ethAmount Amount of ETH to spend
     * @return Estimated tokens to receive
     */
    function estimateBuy(uint256 ethAmount) external view returns (uint256) {
        return _calculatePurchaseAmount(totalSupply(), ethAmount);
    }

    /**
     * @notice Estimates ETH received for selling tokens.
     * @param tokenAmount Amount of tokens to sell
     * @return Estimated ETH to receive
     */
    function estimateSell(uint256 tokenAmount) external view returns (uint256) {
        uint256 supply = totalSupply();
        if (tokenAmount > supply) return 0;
        return _calculateSaleRefund(supply, tokenAmount);
    }

    /**
     * @notice Calculates the cost to buy a specific number of tokens.
     * @param tokenAmount Number of tokens to buy
     * @return Cost in wei
     */
    function calculateBuyCost(uint256 tokenAmount) external view returns (uint256) {
        return _calculateCost(totalSupply(), totalSupply() + tokenAmount);
    }

    // ============ Admin Functions ============

    /**
     * @notice Updates the slope of the bonding curve.
     * @dev Only callable by owner. Affects future transactions.
     * @param newSlope New slope value
     */
    function setSlope(uint256 newSlope) external onlyOwner nonZeroValue(newSlope) {
        emit SlopeUpdated(slope, newSlope);
        slope = newSlope;
    }

    /**
     * @notice Updates the base price of the bonding curve.
     * @dev Only callable by owner. Affects future transactions.
     * @param newBasePrice New base price value
     */
    function setBasePrice(uint256 newBasePrice) external onlyOwner nonZeroValue(newBasePrice) {
        emit BasePriceUpdated(basePrice, newBasePrice);
        basePrice = newBasePrice;
    }

    /**
     * @notice Withdraws excess reserves (above bonding curve requirements).
     * @dev Only callable by owner. Use with caution.
     * @param to Address to receive funds
     * @param amount Amount to withdraw
     */
    function withdrawReserve(address to, uint256 amount) external onlyOwner {
        if (to == address(0)) revert InvalidAddress();
        if (amount > reserveBalance) revert InsufficientReserves();

        reserveBalance -= amount;

        (bool success, ) = payable(to).call{value: amount}("");
        if (!success) revert ETHTransferFailed();

        emit ReserveWithdrawn(to, amount);
    }

    // ============ Internal Functions ============

    /**
     * @dev Calculates price at a given supply level.
     *      price = slope * supply / PRECISION + basePrice
     */
    function _priceAtSupply(uint256 supply) internal view returns (uint256) {
        return (slope * supply) / PRECISION + basePrice;
    }

    /**
     * @dev Calculates the cost to buy tokens from supply s1 to s2.
     *      cost = slope * (s2² - s1²) / (2 * PRECISION) + basePrice * (s2 - s1)
     */
    function _calculateCost(uint256 s1, uint256 s2) internal view returns (uint256) {
        if (s2 < s1) revert InvalidSupplyRange();

        uint256 supplyDiff = s2 - s1;
        uint256 sumSquares = (s2 * s2 - s1 * s1);

        // Slope component: slope * (s2² - s1²) / (2 * PRECISION)
        uint256 slopeCost = (slope * sumSquares) / (2 * PRECISION);

        // Base price component: basePrice * (s2 - s1)
        uint256 baseCost = basePrice * supplyDiff;

        return slopeCost + baseCost;
    }

    /**
     * @dev Calculates how many tokens can be purchased with given ETH.
     *      Solves: cost = slope * (s2² - s1²) / (2 * PRECISION) + basePrice * (s2 - s1)
     *      for s2 given cost and s1.
     *
     *      Let d = s2 - s1 (tokens to buy)
     *      cost = slope * d * (2*s1 + d) / (2 * PRECISION) + basePrice * d
     *
     *      This is a quadratic in d:
     *      slope * d² / (2 * PRECISION) + d * (slope * s1 / PRECISION + basePrice) - cost = 0
     *
     *      Using quadratic formula: d = (-b + sqrt(b² + 4ac)) / (2a)
     *      where a = slope / (2 * PRECISION)
     *            b = slope * s1 / PRECISION + basePrice
     *            c = cost
     */
    function _calculatePurchaseAmount(uint256 currentSupply, uint256 cost) internal view returns (uint256) {
        // a = slope / (2 * PRECISION), but we'll work in scaled form
        // b = slope * currentSupply / PRECISION + basePrice
        uint256 b = (slope * currentSupply) / PRECISION + basePrice;

        // Discriminant = b² + 4 * a * c = b² + 2 * slope * cost / PRECISION
        uint256 discriminant = b * b + (2 * slope * cost) / PRECISION;

        // d = (-b + sqrt(discriminant)) / (2a) = (-b + sqrt(discriminant)) * PRECISION / slope
        uint256 sqrtDisc = _sqrt(discriminant);

        if (sqrtDisc <= b) return 0;

        return ((sqrtDisc - b) * PRECISION) / slope;
    }

    /**
     * @dev Calculates the refund for selling tokens.
     */
    function _calculateSaleRefund(uint256 currentSupply, uint256 amount) internal view returns (uint256) {
        if (amount > currentSupply) return 0;
        return _calculateCost(currentSupply - amount, currentSupply);
    }

    /**
     * @dev Babylonian square root algorithm.
     */
    function _sqrt(uint256 x) internal pure returns (uint256) {
        if (x == 0) return 0;

        uint256 z = (x + 1) / 2;
        uint256 y = x;

        while (z < y) {
            y = z;
            z = (x / z + z) / 2;
        }

        return y;
    }

    // ============ Receive Function ============

    /**
     * @dev Allows contract to receive ETH directly (treated as buy with 0 min).
     */
    receive() external payable {
        if (msg.value > 0) {
            uint256 amount = _calculatePurchaseAmount(totalSupply(), msg.value);
            if (amount == 0) revert AmountTooSmall();

            reserveBalance += msg.value;
            _mint(msg.sender, amount);

            emit TokensPurchased(msg.sender, amount, msg.value, totalSupply());
        }
    }
}
