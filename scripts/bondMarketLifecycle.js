const { ethers } = require("hardhat");


async function getSqrtPriceX96(price, decimals0, decimals1) {
    const ratio = (10 ** decimals1) / (10 ** decimals0) * price;
    const sqrtPrice = Math.sqrt(ratio);
    const q96 = 2n ** 96n;
    return BigInt(Math.floor(sqrtPrice * Number(q96)));
}

async function main() {
    const [deployer, user, treasury] = await ethers.getSigners();

    // V3 deployed on testnet / fork
    const FACTORY           =   "0x33334B7FE0f5c6e651dD19BD99E266Ff69a63959";
    const POSITION_MANAGER  =   "0xe8FC6aFbCc99EFE1BE933C24D4FF1ba0d6eECe2E";
    const POOL_FEE          =   100;

    // Deploy BondMarketPlace with fee fixed at 1% 
    const BondMarketPlace   =   await ethers.getContractFactory("BondMarketPlace");
    const bond              =   await BondMarketPlace.deploy(FACTORY, POSITION_MANAGER, POOL_FEE,treasury.address);

    await bond.waitForDeployment();

    console.log("✔ BondMarketPlace deployed at:", bond.target);

    const discountEngineAddress = await bond.discountEngine();
    console.log("✔ DiscountEngine deployed at:", discountEngineAddress);

     // ========= DEPLOY ERC20 =========
    const USDC_DECIMALS     =   6n;
    const BLACK_DECIMALS    =   18n;
    const ERC20Mock         =   await ethers.getContractFactory("ERC20Mock");
    const BLACK             =   await ERC20Mock.deploy("BLACK", "BLACK", BLACK_DECIMALS);
    const USDC              =   await ERC20Mock.deploy("USDC", "USDC", USDC_DECIMALS);

    await BLACK.waitForDeployment();
    await USDC.waitForDeployment();

    console.log("✔ USDC deployed at:", USDC.target);
    console.log("✔ BLACK deployed at:", BLACK.target);

    await BLACK.mint(user.address, 100_000_000n * 10n ** BLACK_DECIMALS);
    await USDC.mint(user.address, 100_000_000n * 10n ** USDC_DECIMALS);

    await BLACK.mint(deployer.address, 100_000_000n * 10n ** BLACK_DECIMALS);
    await USDC.mint(deployer.address, 100_000_000n * 10n ** USDC_DECIMALS);

    console.log("✔ User BLACK balance : ",Number(await BLACK.balanceOf(user)) / 10**Number(BLACK_DECIMALS));

    // ========= CREATE V3 POOL =========
    // Expected: The V3 pool should contain 1,000 BLACK and 1,000 USDC
    const positionManager   = await ethers.getContractAt("INonfungiblePositionManager",POSITION_MANAGER);
    const factory           = await ethers.getContractAt("IUniswapV3Factory",FACTORY);
    const [token0, token1]  =    BLACK.target.toLowerCase() < USDC.target.toLowerCase()
                                ? [BLACK.target, USDC.target]
                                : [USDC.target, BLACK.target];


    const d0            =   Number(await (await ethers.getContractAt("ERC20Mock", token0)).decimals());
    const d1            =   Number(await (await ethers.getContractAt("ERC20Mock", token1)).decimals());

    const price         =   1; 
    const sqrtPriceX96  =   await getSqrtPriceX96(price, d0, d1);


    await positionManager.createAndInitializePoolIfNecessary(token0, token1, POOL_FEE, sqrtPriceX96);

    const pool = await factory.getPool(BLACK.target, USDC.target, POOL_FEE );
        
    console.log("✔ V3 Pool deployed at :", pool);

    const LPOOL = await ethers.getContractAt("IUniswapV3Pool", pool);

    const amountBLACK = 1000n * 10n ** BLACK_DECIMALS;         
    const amountUSDC  = 1000n * 10n ** USDC_DECIMALS;            

    await BLACK.approve(POSITION_MANAGER, amountBLACK);
    await USDC.approve(POSITION_MANAGER, amountUSDC);

    const tickSpacing   = BigInt(await LPOOL.tickSpacing());
    const MIN_TICK      = -887272n;
    const MAX_TICK      =  887272n;
    const tickLower     = (MIN_TICK / tickSpacing) * tickSpacing;
    const tickUpper     = (MAX_TICK / tickSpacing) * tickSpacing;

    const amount0       = token0 === BLACK.target ? amountBLACK : amountUSDC;
    const amount1       = token0 === BLACK.target ? amountUSDC  : amountBLACK;

    await positionManager.mint({
        token0,
        token1,
        fee: POOL_FEE,
        tickLower,
        tickUpper,
        amount0Desired: amount0,
        amount1Desired: amount1,
        amount0Min: 0,
        amount1Min: 0,
        recipient: deployer.address,
        deadline: Math.floor(Date.now() / 1000) + 3600
    });

    console.log("✔ Pool bootstrap LP added ");
    console.log("✔ UNISWAP V3 - BLACK Balance :", Number( await BLACK.balanceOf(pool)) / 10**Number(BLACK_DECIMALS));
    console.log("✔ UNISWAP V3 - USDC Balance :", Number( await USDC.balanceOf(pool)) / 10**Number(USDC_DECIMALS));
    
    console.log("\n\n")

    // ========= CREATE BOND MARKET =========
    // Expected: the bond pool should contain 15,000 BLACK
    await BLACK.connect(user).approve(bond.target, 15_000n * 10n ** BLACK_DECIMALS);

    const now           = Math.floor(Date.now() / 1000);
    const bondConfig    = {
        model:          0,                      // Linear
        minLock:        7 * 24 * 3600,          // 7 days
        maxLock:        30 * 24 * 3600,         // 30 days
        minDiscount:    500,                    // 5% (bps)
        maxDiscount:    2000,                   // 20% (bps)
        startAt:        now,                    // now
        stopAt:         now + 365 * 24 * 3600   // +1 year
    };

    const marketId      =   await bond.bondMarketId()

    await bond.connect(user).createBondMarket(  BLACK.target,                 // _token
                                                15_000n * 10n ** BLACK_DECIMALS,   // _amount
                                                USDC.target,                  // _quoteToken
                                                POOL_FEE,                      
                                                bondConfig);

    
    console.log("✔ Bond market created:", marketId);
    console.log("✔ Bond pool BLACK balance : ", Number(await BLACK.balanceOf(bond.target)) / 10**Number(BLACK_DECIMALS));
    console.log("✔ User BLACK balance : ", Number(await BLACK.balanceOf(user)) / 10**Number(BLACK_DECIMALS));
    
    let bondMarket      =   await bond.bondMarket(marketId);
    console.log("✔ Bond market data:");
    console.log({
        owner: bondMarket.owner,
        token: bondMarket.token,
        quoteToken: bondMarket.quoteToken,
        pool: bondMarket.pool,
        configuration: {
            model: bondMarket.configuration.model.toString(),
            minLock: bondMarket.configuration.minLock.toString(),
            maxLock: bondMarket.configuration.maxLock.toString(),
            minDiscount: bondMarket.configuration.minDiscount.toString(),
            maxDiscount: bondMarket.configuration.maxDiscount.toString(),
            startAt: bondMarket.configuration.startAt.toString(),
            stopAt: bondMarket.configuration.stopAt.toString(),
        },
        amountInitial: bondMarket.amountInitial.toString(),
        amountAvailable: bondMarket.amountAvailable.toString(),
        closedAt: bondMarket.closedAt.toString(),
        createdAt: bondMarket.createdAt.toString(),
    });

    
    // ========= BUY BOND =========
    /*
    Scenario:
        - User sends 5,000 USDC
        - Minimum lock discount: 5%
        - Protocol fee: 1% = 50 USDC
        - Net amount added to the Uniswap V3 pool: 4,950 USDC
        - 4,950 BLACK are paired with USDC in the V3 pool and deducted from market.amountAvailable
        - Discounted price = 0.95
        - BLACK required at discounted price: 4,950 / 0.95 = 5,210.52631579
        - Final market.amountAvailable:
            15,000 − (4,950 + 5,210.52631579)
    */

    await network.provider.send("evm_increaseTime", [1800]); // 1800 secondes = 30 min ( for the TWAP )
    await network.provider.send("evm_mine");
    
    console.log("✔ User USDC balance : ",Number(await USDC.balanceOf(user)) / 10 ** Number(USDC_DECIMALS));
    
    await USDC.connect(user).approve(bond.target, 5000n * 10n ** USDC_DECIMALS);
    let bondId  =   await bond.bondId();
    await bond.connect(user).buyBond(marketId, 5000n * 10n ** USDC_DECIMALS, 7 * 24 * 3600,0);

    console.log("✔ Market BLACK - amountAvailable :", Number(bondMarket.amountAvailable) / 10**Number(BLACK_DECIMALS));
    console.log("✔ Bond ID bought:", bondId);

    let bondBought  =   await bond.bond(bondId);
    console.log("✔ Bond data :",{
        owner: bondBought.owner,
        tokenOut: bondBought.tokenOut,
        redeemed: bondBought.redeemed,
        amountIn: ethers.formatUnits(bondBought.amountIn, USDC_DECIMALS), 
        amountOut: ethers.formatUnits(bondBought.amountOut, BLACK_DECIMALS), 
        bondMarketId: bondBought.bondMarketId.toString(),
        createdAt: new Date(Number(bondBought.createdAt) * 1000).toISOString(),
        discountBps: bondBought.discountBps.toString(),
        LPTokenId: bondBought.LPTokenId.toString(),
        tokenDiscountedPrice: bondBought.tokenDiscountedPrice.toString(),
        tokenSpotPrice: bondBought.tokenSpotPrice.toString(),
        lock: bondBought.lock.toString(),
    });

    console.log("✔ User USDC balance : ", Number(await USDC.balanceOf(user)) / 10**Number(USDC_DECIMALS));

    bondMarket    =   await bond.bondMarket(marketId);
    console.log("✔ Bond Market BLACK - amountAvailable :", Number(bondMarket.amountAvailable) / 10**Number(BLACK_DECIMALS));
    console.log("✔ Factory - BLACK Balance :", Number(await BLACK.balanceOf(bond.target)) / 10**Number(BLACK_DECIMALS));
    console.log("✔ UNISWAP V3 - BLACK Balance :", Number(await BLACK.balanceOf(pool)) / 10**Number(BLACK_DECIMALS));
    console.log("✔ UNISWAP V3 - USDC Balance :", Number(await USDC.balanceOf(pool)) / 10**Number(USDC_DECIMALS));
    
    // ========= REDEEM BOND =========
    await ethers.provider.send("evm_increaseTime", [7 * 24 * 3600]);
    await ethers.provider.send("evm_mine");

    console.log('✔ User BLACK Balance before redeem :',Number(await BLACK.balanceOf(user)) / 10**Number(BLACK_DECIMALS));
    await bond.connect(user).redeemBond(bondId);
    console.log("✔ Bond redeemed");
    console.log('✔ User BLACK Balance after redeem  :',Number(await BLACK.balanceOf(user)) / 10**Number(BLACK_DECIMALS));

    
    // ========= CLOSE MARKET =========
    await bond.connect(user).closeMarket(marketId);
    console.log("✔ Market closed");

    console.log("Bond market lifecycle completed successfully");
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
