# Bonding Curve Token Models

ERC20 tokens with automated market maker pricing via bonding curves. Token price is mathematically determined by supply—early buyers pay less, later buyers pay more.

## Contracts

### OrangeLinearBondingCurve
- **Price Formula:** `price = slope × supply + basePrice`
- **Cost Integral:** `slope × (s₂² - s₁²) / 2 + basePrice × (s₂ - s₁)`
- Predictable, steady price growth

### OrangeExponentialBondingCurve
- **Price Formula:** `price = coefficient × supply² + basePrice`
- **Cost Integral:** `coefficient × (s₂³ - s₁³) / 3 + basePrice × (s₂ - s₁)`
- Accelerating price growth, rewards early adopters more

## Features

- Buy/sell tokens against ETH reserves
- Slippage protection on all trades
- Admin controls for curve parameters
- ReentrancyGuard protection
- Gas-optimized with custom errors

## Implementations

| Language | Path | Tests |
|----------|------|-------|
| Solidity | `solidity/` | 75 passing |
| Vyper | `vyper/` | 75 passing |

## Usage

```solidity
// Buy tokens (minTokens = slippage protection)
curve.buy{value: 1 ether}(minTokens);

// Sell tokens (minRefund = slippage protection)
curve.sell(amount, minRefund);

// Price queries
curve.currentPrice();
curve.estimateBuy(ethAmount);
curve.estimateSell(tokenAmount);
```

## License

MIT
