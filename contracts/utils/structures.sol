// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;


struct BondConfiguration {
    uint8       model;
    uint256     minLock;
    uint256     maxLock;
    uint256     minDiscount;
    uint256     maxDiscount;
    uint256     startAt;
    uint256     stopAt;
}

struct BondMarketDetails {
    address             owner;
    address             pool;
    address             quoteToken;
    address             token;
    BondConfiguration   configuration;
    uint256             amountAvailable;
    uint256             amountInitial;
    uint256             closedAt;
    uint256             createdAt;
}

struct Bond {
    address     owner;
    address     tokenOut;
    bool        redeemed;
    uint256     amountIn;
    uint256     amountOut;
    uint256     bondMarketId;
    uint256     createdAt;
    uint256     discountBps;
    uint256     LPTokenId;
    uint256     tokenDiscountedPrice;
    uint256     tokenSpotPrice;
    uint256     lock;
}