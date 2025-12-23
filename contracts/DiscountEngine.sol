// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import "./utils/structures.sol";
import "./utils/errors.sol";

/*                                                                                                             
 _     _            _    _                           
| |__ | | __ _  ___| | _| |__   __ ___   _____ _ __  
| '_ \| |/ _` |/ __| |/ / '_ \ / _` \ \ / / _ \ '_ \ 
| |_) | | (_| | (__|   <| | | | (_| |\ V /  __/ | | |
|_.__/|_|\__,_|\___|_|\_\_| |_|\__,_| \_/ \___|_| |_|
*/

contract DiscountEngine {

    mapping(uint8 => bool) public isModelSupported;

    /// @notice Initializes supported pricing models.
    /// @dev The ordering of model identifiers is part of the contract’s public invariant
    ///      Any future contract update or upgrade MUST preserve the same model indexing
    ///      to ensure backward compatibility with existing markets and stored configurations
    constructor() {
        isModelSupported[0] = true; // Linear
    }
    
    /// @notice Get the discount based on the selected discount model and lock duration
    /// @dev Discounts are expressed in basis points (bps), where 1 = 0.01% and 10_000 = 100%
    /// @param _lock Lock duration expressed in seconds
    /// @param _conf Bond configuration containing lock bounds and discount bounds
    /// @return discount Discount value expressed in basis points (bps)
    function getDiscount(uint256 _lock, BondConfiguration calldata _conf) external pure returns (uint256) {
        if(_lock < _conf.minLock || _lock > _conf.maxLock) revert InvalidLock();
        if(_conf.model == 0) {
            return _conf.minDiscount + (_lock - _conf.minLock) * (_conf.maxDiscount - _conf.minDiscount) / (_conf.maxLock - _conf.minLock);
        }
        revert InvalidDiscountModel();
    }

    /// @notice Get the amount of baseToken received for a given amount of quoteToken, using a price expressed in 1e18
    /// @param _baseToken Token received (output token)
    /// @param _quoteToken Token paid by the user (input token)
    /// @param _quoteAmountIn Amount of quoteToken sent, in quoteToken decimals
    /// @param _price18 Price of 1 baseToken expressed in quoteToken units, scaled to 1e18
    /// @return Amount of baseToken received, in baseToken decimals
    function getAmountOut(address _baseToken, address _quoteToken, uint256 _quoteAmountIn, uint256 _price18) external view returns (uint256) {
        uint8 baseDecimals  = IERC20Metadata(_baseToken).decimals();
        uint8 quoteDecimals = IERC20Metadata(_quoteToken).decimals();
        return _quoteAmountIn * (10 ** baseDecimals) * 1e18 / (_price18 * (10 ** quoteDecimals));
    }

}