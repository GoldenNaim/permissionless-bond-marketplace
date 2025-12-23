// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "./structures.sol";

interface IUniswapV3Factory {
    function getPool(address tokenA, address tokenB, uint24 fee) external view returns (address pool);
}

interface IDiscountEngine {
    function isModelSupported(uint8 model) external view returns (bool);
    function getDiscount(uint256 lock, BondConfiguration calldata conf) external view returns (uint256);
    function getAmountOut(address baseToken, address quoteToken, uint256 quoteAmountIn, uint256 price18) external view returns (uint256);
}


interface IUniswapV3Pool {
    function fee() external view returns (uint24);
    function slot0() external view returns (uint160 sqrtPriceX96, int24, uint16, uint16, uint16, uint8, bool);
    function tickSpacing() external view returns (int24);
    function token0() external view returns (address);
    function token1() external view returns (address);
    function increaseObservationCardinalityNext(uint16 observationCardinalityNext) external;
    function observe(uint32[] calldata secondsAgos) external view returns (int56[] memory tickCumulatives, uint160[] memory secondsPerLiquidityCumulativeX128s);
}

interface INonfungiblePositionManager {
    struct MintParams {
        address     token0;
        address     token1;
        uint24      fee;
        int24       tickLower;
        int24       tickUpper;
        uint256     amount0Desired;
        uint256     amount1Desired;
        uint256     amount0Min;
        uint256     amount1Min;
        address     recipient;
        uint256     deadline;
    }

    function factory() external view returns (address);

    function createAndInitializePoolIfNecessary(
        address token0,
        address token1,
        uint24 fee,
        uint160 sqrtPriceX96
    ) external returns (address pool);
    
    function mint(MintParams calldata params) external payable returns (uint256 tokenId, uint128 liquidity, uint256 amount0, uint256 amount1);
}