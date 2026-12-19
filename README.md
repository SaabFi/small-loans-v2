# SaabFi Small Loans V2

SaabFi Small Loans V2 (BTC4Stable V2) is a Solidity lending protocol deployed on Base. A borrower locks cbBTC to borrow 1 to 1,000 USDC for 60 days. The initial collateral ratio defaults to 125%. The borrower prepays a non-refundable commitment fee to the Treasury Safe, defaulting to 2% of principal and configurable between 2% and 4% for new loans.

At origination, each loan locks a separate simple-interest rate averaged over the interval between pool utilization before and after borrowing. Interest accrues on outstanding principal, and borrowers can repay early in part or in full. Price movements do not trigger liquidation. After a missed payment reaches its default deadline, the default keeper can process the loan and transfer its recorded collateral to Treasury. An overdue loan continues accruing interest until full repayment or default processing.

This repository mirrors the verified onchain Solidity smart contracts. For deployed Base mainnet contract addresses, verified Basescan links, and protocol documentation, see the [SaabFi smart contract docs](https://docs.saabfi.com/smart-contracts) and [Small Loans documentation](https://docs.saabfi.com/btc4stable-small).

## Contract architecture

- **Borrowing and pricing:** `Btc4Stable` is the user and admin facade for opening loans, making payments, and claiming collateral. `LoanManager` and `Microloans` track loan state. `OriginationPolicy` configures commitment fee and collateral terms, `LendingPool` manages USDC liquidity and quotes interest, and `PriceOracle` and `TwapOracle` provide spot and time-weighted pricing.
- **Custody and fee routing:** Permit2 routes the commitment fee to the Treasury Safe and cbBTC to `CollateralVault`. Repaid principal returns to `LendingPool` and repaid interest routes to `TokenJar`. Its replaceable `Releaser` policy splits collected USDC between the Treasury Safe and Uniswap V4 buybacks through the Universal Router.
- **Authority:** `ProtocolAccessManager` separates operational keeper roles from delayed Safe governance roles, with guardian cancel and emergency pause controls.

### Repository layout

```text
contracts/
├── external/chainlink/  Vendored Chainlink AggregatorV3Interface
├── interfaces/          Public protocol interfaces
├── libraries/           Constants, math, interest, and TWAP libraries
└── src/                 Deployed protocol contracts and access manager
```

## Build and inspect from source

Install Git, [Bun](https://bun.sh/) `1.3.14`, and [Foundry](https://book.getfoundry.sh/) `1.7.1`. On the first build, Forge downloads Solidity `0.8.35` if it is not installed locally. `@openzeppelin/contracts` is pinned to `5.4.0` to match the verified Base mainnet executable runtime bytecode. The appended CBOR metadata hash differs from the deployment transaction because this repository omits unused deployment remappings.

```bash
git clone https://github.com/SaabFi/small-loans-v2.git
cd small-loans-v2
git submodule update --init
bun install --frozen-lockfile --ignore-scripts

# Compile contracts and print bytecode sizes
forge build --sizes

# Check Solidity formatting
forge fmt --check contracts/
```

Inspect ABI, storage layout, or NatSpec output for any contract:

```bash
forge inspect contracts/src/Btc4Stable.sol:Btc4Stable abi
forge inspect contracts/src/Btc4Stable.sol:Btc4Stable storageLayout
```

## Security and reporting

To report a suspected vulnerability privately, follow [SECURITY.md](SECURITY.md) or review the [bug bounty policy](https://docs.saabfi.com/bounty).

The deployed contracts are immutable onchain, so this repository does not accept feature pull requests. For non-security bugs in contracts or documentation, open a GitHub issue. Participation follows the [Code of Conduct](CODE_OF_CONDUCT.md).

## License

SaabFi Small Loans V2 is licensed under [GPL-3.0-only](LICENSE). `contracts/libraries/TickMath.sol` retains its `GPL-2.0-or-later` header, `contracts/external/chainlink/AggregatorV3Interface.sol` retains its `MIT` header, and third-party dependencies retain their own licenses.
