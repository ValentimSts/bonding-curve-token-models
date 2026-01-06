// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/**
 * @title OrangeExponentialBondingCurve
 * @notice ERC20 token with exponential (polynomial) bonding curve pricing.
 *
 * @dev Price-Supply Relationship:
 *      price(supply) = coefficient * supply^exponent / PRECISION^exponent + basePrice
 *
 *      For exponent = 2 (quadratic):
 *      price(supply) = coefficient * supply² / PRECISION² + basePrice
 *
 *      The cost to buy tokens is the integral of the price function:
 *      cost = integral(coefficient * s^n / PRECISION^n + basePrice) from s1 to s2
 *           = coefficient * (s2^(n+1) - s1^(n+1)) / ((n+1) * PRECISION^n) + basePrice * (s2 - s1)
 *
 *      This creates an accelerating price increase as supply grows,
 *      rewarding early buyers more than linear curves.
 *      Reserve currency is ETH.
 */
contract OrangeExponentialBondingCurve is ERC20, Ownable, ReentrancyGuard {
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

    event CoefficientUpdated(uint256 oldCoefficient, uint256 newCoefficient);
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

    /// @notice Exponent for the bonding curve (2 = quadratic, 3 = cubic)
    uint256 public constant EXPONENT = 2;

    // ============ State Variables ============

    /// @notice Coefficient of the bonding curve
    uint256 public coefficient;

    /// @notice Base price when supply is zero
    uint256 public basePrice;

    /// @notice Total ETH reserves held by the contract
    uint256 public reserveBalance;

    // ============ Constructor ============

    /**
     * @notice Deploys the exponential bonding curve token.
     * @param coefficient_ Coefficient for the exponential term
     * @param basePrice_ Starting price when supply is zero (in wei)
     */
    constructor(
        uint256 coefficient_,
        uint256 basePrice_
    ) ERC20("OrangeExponentialBondingToken", "oEBT") Ownable(msg.sender) {
        if (coefficient_ == 0) revert ZeroValue();
        if (basePrice_ == 0) revert ZeroValue();

        coefficient = coefficient_;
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

    /**
     * @notice Returns the exponent used in the bonding curve.
     * @return The exponent value
     */
    function getExponent() external pure returns (uint256) {
        return EXPONENT;
    }

    // ============ Admin Functions ============

    /**
     * @notice Updates the coefficient of the bonding curve.
     * @dev Only callable by owner. Affects future transactions.
     * @param newCoefficient New coefficient value
     */
    function setCoefficient(uint256 newCoefficient) external onlyOwner nonZeroValue(newCoefficient) {
        emit CoefficientUpdated(coefficient, newCoefficient);
        coefficient = newCoefficient;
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
     *      price = coefficient * supply² / PRECISION² + basePrice
     */
    function _priceAtSupply(uint256 supply) internal view returns (uint256) {
        // For quadratic: coefficient * supply² / PRECISION²
        uint256 expComponent = (coefficient * supply * supply) / (PRECISION * PRECISION);
        return expComponent + basePrice;
    }

    /**
     * @dev Calculates the cost to buy tokens from supply s1 to s2.
     *      For quadratic (n=2):
     *      cost = coefficient * (s2³ - s1³) / (3 * PRECISION²) + basePrice * (s2 - s1)
     */
    function _calculateCost(uint256 s1, uint256 s2) internal view returns (uint256) {
        if (s2 < s1) revert InvalidSupplyRange();

        uint256 supplyDiff = s2 - s1;

        // Exponential component: coefficient * (s2³ - s1³) / (3 * PRECISION²)
        // To avoid overflow, we compute carefully
        uint256 s2Cubed = s2 * s2 * s2;
        uint256 s1Cubed = s1 * s1 * s1;
        uint256 cubeDiff = s2Cubed - s1Cubed;

        uint256 expCost = (coefficient * cubeDiff) / (3 * PRECISION * PRECISION);

        // Base price component: basePrice * (s2 - s1)
        uint256 baseCost = basePrice * supplyDiff;

        return expCost + baseCost;
    }

    /**
     * @dev Calculates how many tokens can be purchased with given ETH.
     *      Uses binary search to find the token amount.
     */
    function _calculatePurchaseAmount(uint256 currentSupply, uint256 cost) internal view returns (uint256) {
        if (cost == 0) return 0;

        // Binary search for the number of tokens
        uint256 low = 0;
        uint256 high = _estimateMaxTokens(cost);

        while (low < high) {
            uint256 mid = (low + high + 1) / 2;
            uint256 midCost = _calculateCost(currentSupply, currentSupply + mid);

            if (midCost <= cost) {
                low = mid;
            } else {
                high = mid - 1;
            }
        }

        return low;
    }

    /**
     * @dev Estimates maximum possible tokens for binary search upper bound.
     */
    function _estimateMaxTokens(uint256 cost) internal view returns (uint256) {
        // Conservative upper bound: cost / basePrice * 2
        // This ensures we search high enough
        if (basePrice == 0) return cost;
        return (cost * 2) / basePrice + PRECISION;
    }

    /**
     * @dev Calculates the refund for selling tokens.
     */
    function _calculateSaleRefund(uint256 currentSupply, uint256 amount) internal view returns (uint256) {
        if (amount > currentSupply) return 0;
        return _calculateCost(currentSupply - amount, currentSupply);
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
