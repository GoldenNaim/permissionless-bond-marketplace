require("@nomicfoundation/hardhat-toolbox");
require("dotenv").config();

module.exports = {
  solidity: {
    version: "0.8.30",
    settings: {
      optimizer: {
        enabled: true,
        runs: 200,
      },
    },
  },
  networks: {
    hardhat: {
      forking: {
        url: "https://timothy.megaeth.com/mafia/rpc/v1b4n7m0q3w6e9r2t5y8u1i4o7p0a3s6d9f2g5h8" 
      }
    },
    megaeth_testnet: {
      url: "https://timothy.megaeth.com/mafia/rpc/v1b4n7m0q3w6e9r2t5y8u1i4o7p0a3s6d9f2g5h8",
      accounts: [process.env.TESTNET_PRIVATE_KEY]
    }
  }
};