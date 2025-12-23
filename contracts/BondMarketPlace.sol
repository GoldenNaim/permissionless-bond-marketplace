// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/math/Math.sol";

import "./libs/TickMath.sol";

import "./utils/events.sol";
import "./utils/interfaces.sol";
import "./utils/structures.sol";
import "./utils/errors.sol";
import "./DiscountEngine.sol";

/*                                                                                                             
 _     _            _    _                           
| |__ | | __ _  ___| | _| |__   __ ___   _____ _ __  
| '_ \| |/ _` |/ __| |/ / '_ \ / _` \ \ / / _ \ '_ \ 
| |_) | | (_| | (__|   <| | | | (_| |\ V /  __/ | | |
|_.__/|_|\__,_|\___|_|\_\_| |_|\__,_| \_/ \___|_| |_|
*/

contract BondMarketPlace is ReentrancyGuard {

    using SafeERC20 for IERC20;
    
    IDiscountEngine                 public  discountEngine;
    IUniswapV3Factory               public  blackhavenDex;
    INonfungiblePositionManager     public  positionManager;

    address     public  owner;
    address     public  treasury;
    bool        public  isUpdated;
    
    int24       constant    MIN_TICK    = -887272;
    int24       constant    MAX_TICK    =  887272;

    uint32      public twapPeriod;
    uint256     public bondId;
    uint256     public bondMarketId;
    uint256     public depositFeeBps;
    uint256     public slippageBps;
    
    mapping(uint256 => BondMarketDetails)   public  bondMarket;
    mapping(uint256 => Bond)                public  bond;
    mapping(address => uint256[])           public  marketsByUser;
    mapping(address => uint256[])           public  bondsByUser;
    mapping(address => uint256)             public  feesEarned;

    modifier onlyOwner() {
        require(owner == msg.sender, "You are not allowed.");
        _;
    }

    constructor(address _factory, address _positionManager, uint256 _depositFeeBps, address _treasury) {
        blackhavenDex   =   IUniswapV3Factory(_factory);
        positionManager =   INonfungiblePositionManager(_positionManager);
        discountEngine  =   IDiscountEngine(address(new DiscountEngine()));
        depositFeeBps   =   _depositFeeBps;
        treasury        =   _treasury;
        twapPeriod      =   5 minutes;
        slippageBps     =   200;
        owner           =   msg.sender;
    }

    function updateDex(address _factory, address _positionManager) external onlyOwner {
        blackhavenDex   =   IUniswapV3Factory(_factory);
        positionManager =   INonfungiblePositionManager(_positionManager);
    }

    function updateTreasury(address _treasury) external onlyOwner {
        treasury        =   _treasury;
    }

    function updateDepositFee(uint256 _depositFeeBps) external onlyOwner {
        if(_depositFeeBps > 1000) revert BpsTooHigh();
        depositFeeBps   =   _depositFeeBps;
    }

    function updateDiscountEngine(address _discountEngine) external onlyOwner {
        discountEngine  =   IDiscountEngine(_discountEngine);
    }

    /// @notice Updates the TWAP observation period
    /// @dev When the TWAP period is updated, the observation cardinality of all related V3 pools must
    ///      be updated accordingly to ensure sufficient historical observations are available for TWAP computation
    function updateTwapPeriod(uint32 _period) external onlyOwner {
        twapPeriod      =   _period;
    }

    function updateSlippageBps(uint256 _slippageBps) external onlyOwner {
        if(_slippageBps > 1000) revert BpsTooHigh();
        slippageBps     =   _slippageBps;
    }

    /// @notice Creates a new bond market
    /// @dev Validates pool existence, configuration constraints, and transfers tokens to the contract
    /// @param _token Address of the token being sold through the bond market
    /// @param _amount Amount of tokens deposited at bond market creation
    /// @param _quoteToken Address of the token used to purchase the bond
    /// @param _poolFee Uniswap V3 pool fee tier used to resolve the pricing pool
    /// @param _configuration Bond configuration defining lock durations, discounts, and lifecycle timestamps
    function createBondMarket(address _token, uint256 _amount, address _quoteToken, uint24 _poolFee, BondConfiguration memory _configuration) external nonReentrant {
        if(isUpdated) revert ContractUpdated();
        if(_amount == 0) revert AmountZero();

        address pool    =   blackhavenDex.getPool(_token, _quoteToken, _poolFee);
        uint256 nowTs   =   block.timestamp;

        if(pool == address(0)) revert PoolDoesNotExist();
        if(_configuration.minLock < 1 minutes) revert InvalidMinimumLock();
        if( _configuration.minDiscount < 1 || _configuration.maxDiscount > 10_000 ||  _configuration.minDiscount > _configuration.maxDiscount) revert InvalidDiscountRange();
        if(_configuration.stopAt < nowTs) revert StopTimeInPast();
        if(_configuration.stopAt < nowTs + _configuration.minLock) revert StopTimeTooEarly();
        if(!discountEngine.isModelSupported(_configuration.model)) revert InvalidDiscountModel();

        IERC20(_token).safeTransferFrom(msg.sender, address(this), _amount);

        bondMarket[bondMarketId] = BondMarketDetails({
            owner:              msg.sender,
            pool:               pool,
            token:              _token,
            quoteToken:         _quoteToken,
            amountInitial:      _amount,
            amountAvailable:    _amount,
            configuration:      _configuration,
            createdAt:          nowTs,
            closedAt:           0
        });

        marketsByUser[msg.sender].push(bondMarketId);
        emit NewBondMarket(msg.sender, bondMarketId, _token, _quoteToken);
        bondMarketId++;
    }

    /// @notice Returns the time-weighted average price (TWAP) of one base token  denominated in the other token for a V3 pool
    /// @dev The TWAP is computed over a defined observation window and scaled to 1e18 for fixed-point precision
    /// @param _pool Address of the V3 pool
    /// @param _baseToken Address of the token for which the price is requested (example : 1 baseToken = ? quoteToken)
    /// @return priceX18 Spot price scaled by 1e18
    function _getTwapPrice(address _pool, address _baseToken) internal view returns (uint256) {
        IUniswapV3Pool p            = IUniswapV3Pool(_pool);
        uint32[] memory secondsAgos = new uint32[](2);
        secondsAgos[0]              = twapPeriod;
        secondsAgos[1]              = 0;

        (int56[] memory tickCumulatives, )  =   p.observe(secondsAgos);

        int56 tickCumulativesDelta          =   tickCumulatives[1] - tickCumulatives[0];
        int24 arithmeticMeanTick            =   int24(tickCumulativesDelta / int56(uint56(twapPeriod)));
        uint160 sqrtPriceX96                =   TickMath.getSqrtRatioAtTick(arithmeticMeanTick);
        uint256 priceX192                   =   uint256(sqrtPriceX96) * uint256(sqrtPriceX96);
        
        address token0      =   p.token0();        
        uint8 baseDecimals  =   IERC20Metadata(_baseToken).decimals();
        
        uint8 quoteDecimals;

        if (_baseToken == token0) {
            quoteDecimals = IERC20Metadata(p.token1()).decimals();
            return Math.mulDiv(priceX192, 10 ** baseDecimals * 1e18, (uint256(1) << 192) * (10 ** quoteDecimals));
        } else {
            quoteDecimals = IERC20Metadata(token0).decimals();
            return Math.mulDiv((uint256(1) << 192), 10 ** baseDecimals * 1e18, priceX192 * (10 ** quoteDecimals));
        }
    }

    /// @notice Mints a full-range V3 liquidity position using the provided token amounts.
    ///         Liquidity is added at the current spot price and the position NFT is sent to the treasury.
    /// @param market Bond market configuration containing the V3 pool and token addresses
    /// @param _baseAmount Amount of baseToken to supply as liquidity, in baseToken decimals
    /// @param _quoteAmount Amount of quoteToken to supply as liquidity, in quoteToken decimals
    /// @return tokenId The identifier of the minted V3 position NFT
    function _mintLiquidity(BondMarketDetails memory market, uint256 _baseAmount, uint256 _quoteAmount) internal returns(uint256 tokenId, uint256 baseUsed, uint256 quoteUsed) {
        IUniswapV3Pool pool     = IUniswapV3Pool(market.pool);
        int24 tickSpacing       = pool.tickSpacing();
        int24 tickLower         = (MIN_TICK / tickSpacing) * tickSpacing;
        int24 tickUpper         = (MAX_TICK / tickSpacing) * tickSpacing;

        uint256 amount0;
        uint256 amount1;

        if (market.token == pool.token0()) {
            amount0 = _baseAmount;
            amount1 = _quoteAmount;
        } else {
            amount0 = _quoteAmount;
            amount1 = _baseAmount;
        }
        
        IERC20(market.token).forceApprove(address(positionManager), _baseAmount);
        IERC20(market.quoteToken).forceApprove(address(positionManager), _quoteAmount);

        (tokenId, ,amount0, amount1) = positionManager.mint(INonfungiblePositionManager.MintParams({
            token0:         pool.token0(),
            token1:         pool.token1(),
            fee:            pool.fee(),
            tickLower:      tickLower,
            tickUpper:      tickUpper,
            amount0Desired: amount0,
            amount1Desired: amount1,
            amount0Min:     amount0 * (10_000 - slippageBps) / 10_000,
            amount1Min:     amount1 * (10_000 - slippageBps) / 10_000,
            recipient:      treasury,
            deadline:       block.timestamp
        }));

        if (market.token == pool.token0()) {
            baseUsed = amount0;
            quoteUsed = amount1;
        } else {
            baseUsed = amount1;
            quoteUsed = amount0;
        }
    }

    /// @notice Buy a bond by paying the market quote token and locking it for a given duration.
    ///         The entire paid amount, after fees, is used to provide liquidity at spot price,
    ///         while the bond entitles the user to receive discounted base tokens at maturity.
    /// @param _marketId Identifier of the bond market to buy from
    /// @param _amountIn Amount of quoteToken sent by the user, in quoteToken decimals
    /// @param _lock Lock duration or lock configuration used to compute the bond discount
    /// @param _minAmountOut Minimum amount of baseToken the user is willing to receive from the bond ( and MEV protection )
    function buyBond(uint256 _marketId, uint256 _amountIn, uint256 _lock, uint256 _minAmountOut) external nonReentrant {
        if(isUpdated) revert ContractUpdated();
        if(_amountIn == 0 || _lock == 0) revert AmountZero();
        
        BondMarketDetails storage market    =   bondMarket[_marketId];
        if(market.closedAt > 0 || market.owner == address(0)) revert MarketClosedOrInvalid();
        if(market.configuration.startAt > block.timestamp || market.configuration.stopAt < block.timestamp) revert MarketNotActive();
        if(_minAmountOut >= market.amountAvailable) revert AmountNotAvailable();

        uint256 discountBps     =   discountEngine.getDiscount(_lock, market.configuration);
        uint256 spotPrice       =   _getTwapPrice(market.pool, market.token);
        uint256 discountedPrice =   spotPrice * (10_000 - discountBps) / 10_000;
        // Net amount after applying deposit fees (in basis points)
        uint256 amountIn        =   _amountIn * (10_000 - depositFeeBps) / 10_000;
        // Amount of baseToken owed to the user at maturity, computed using the discounted price
        uint256 amountOut       =   discountEngine.getAmountOut(market.token, market.quoteToken, amountIn, discountedPrice);
        // Amount of baseToken required to provide liquidity at the current spot price
        uint256 LPAmount        =   discountEngine.getAmountOut(market.token, market.quoteToken, amountIn, spotPrice);

        if(_minAmountOut >= amountOut) revert InsufficientAmountOut();
        if(amountOut + LPAmount > market.amountAvailable) revert InsufficientMarketLiquidity();

        // Receive token
        IERC20(market.quoteToken).safeTransferFrom(msg.sender, address(this), _amountIn);
        // Mint LP
        (uint256 LPTokenId, uint256 baseUsed, uint256 quoteUsed)    =   _mintLiquidity(market, LPAmount, amountIn);
        // Return unused (dust) tokens from LP mint back to market availability
        if (baseUsed < LPAmount) {
            market.amountAvailable += LPAmount - baseUsed;
        }
        // Refund unused (dust) quote tokens to the user after LP mint
        // Example: the user sends 100 USDC, but Uniswap uses less ( 99 USDC ) when adding liquidity :
        // the remaining USDC is returned to the market owner
        if (quoteUsed < amountIn) {
            IERC20(market.quoteToken).safeTransfer(market.owner, amountIn - quoteUsed);
        }

        // Create Bond
        bond[bondId]            =   Bond({
            owner:                  msg.sender,
            redeemed:               false,
            amountIn:               amountIn,
            amountOut:              amountOut,
            bondMarketId:           _marketId,
            discountBps:            discountBps,
            LPTokenId:              LPTokenId,
            tokenSpotPrice:         spotPrice,
            tokenDiscountedPrice:   discountedPrice,
            tokenOut:               market.token,
            lock:                   _lock,
            createdAt:              block.timestamp
        });
        // Update available market supply (bond allocation + LP allocation)
        market.amountAvailable          -=  amountOut+LPAmount;
        // Auto-close the market once all available tokens have been allocated
        if(market.amountAvailable == 0) {
            market.closedAt         =   block.timestamp;
        }
        // Update fees earned by token
        feesEarned[market.quoteToken]   +=  _amountIn-amountIn;
        // Send fees to treasury
        IERC20(market.quoteToken).safeTransfer(treasury, _amountIn-amountIn);

        bondsByUser[msg.sender].push(bondId);
        emit NewBond(msg.sender, _marketId, bondId);

        bondId++;
    }

    /// @notice Redeems a matured bond and transfers the owed tokens to the bond owner
    /// @dev This function is permissionless: anyone may call it on behalf of the bond owner
    ///      Funds are always transferred to the bond owner, never to the caller
    /// @param _bondId Identifier of the bond to redeem
    function redeemBond(uint256 _bondId) external nonReentrant {
        Bond storage currentBond    =   bond[_bondId];
        if(currentBond.owner == address(0)) revert BondNotFound();
        if(currentBond.redeemed) revert BondAlreadyRedeemed();
        if(block.timestamp < currentBond.createdAt + currentBond.lock) revert BondNotMatured();

        currentBond.redeemed    = true;
        IERC20(currentBond.tokenOut).safeTransfer(currentBond.owner, currentBond.amountOut);

        emit BondRedeemed(currentBond.owner, _bondId, currentBond.bondMarketId, currentBond.amountOut);
    }

    /// @notice Closes an active bond market and returns any remaining base tokens to the market owner
    /// @dev Once closed, the market can no longer accept new bond purchases
    ///      Any unallocated base tokens are transferred back to the market owner
    /// @param _bondMarketId Identifier of the bond market to close
    function closeMarket(uint256 _bondMarketId) external nonReentrant {
        BondMarketDetails storage market =   bondMarket[_bondMarketId];
        if(market.closedAt > 0 || market.owner == address(0)) revert MarketClosedOrInvalid();
        if(market.owner != msg.sender) revert MarketInvalidOwner();

        uint256 amountAvailable =   market.amountAvailable;
        market.closedAt         =   block.timestamp;
        market.amountAvailable  =   0;

        if(amountAvailable > 0) {
            IERC20(market.token).safeTransfer(market.owner, amountAvailable);
        }
        
        emit MarketClosed(market.owner, _bondMarketId, amountAvailable);
    }

}