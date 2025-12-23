// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

event BondRedeemed(address indexed user, uint256 indexed bondId, uint256 indexed bondMarketId, uint256 amountOut);
event MarketClosed(address indexed user, uint256 indexed bondMarketId, uint256 amountOut);
event NewBondMarket(address indexed user, uint256 indexed bondMarketId, address token, address quoteToken);
event NewBond(address indexed user, uint256 indexed bondMarketId, uint256 indexed bondId);
