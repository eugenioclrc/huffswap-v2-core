// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

/// The vault ABI, for abi.encodeCall in tests (public getters and inherited functions are not reachable
/// through the contract type).
interface IVault {
    function MINIMUM_LIQUIDITY() external view returns (uint256);
    function addLiquidity(address, address, uint256, uint256, uint256, uint256, uint256) external returns (uint256, uint256, uint256);
    function addLiquidityInternal(address, address, uint256, uint256, uint256, uint256, uint256) external returns (uint256, uint256, uint256);
    function allowance(address, address, uint256) external view returns (uint256);
    function approve(address, uint256, uint256) external returns (bool);
    function balanceOf(address, uint256) external view returns (uint256);
    function deposit(address, uint256) external returns (uint256);
    function isOperator(address, address) external view returns (bool);
    function oracles(bytes32) external view returns (uint256, uint256);
    function poolId(address, address) external pure returns (bytes32);
    function pools(bytes32) external view returns (uint112, uint112, uint32);
    function removeLiquidity(address, address, uint256, uint256, uint256, uint256) external returns (uint256, uint256);
    function removeLiquidityInternal(address, address, uint256, uint256, uint256, uint256) external returns (uint256, uint256);
    function setOperator(address, bool) external returns (bool);
    function supportsInterface(bytes4) external pure returns (bool);
    function swapExactIn(address[] calldata, uint256, uint256, address, uint256) external returns (uint256);
    function swapFromInternal(address[] calldata, uint256, uint256, address, uint256) external returns (uint256);
    function swapInternal(address[] calldata, uint256, uint256, uint256) external returns (uint256);
    function swapToInternal(address[] calldata, uint256, uint256, uint256) external returns (uint256);
    function totalSupply(uint256) external view returns (uint256);
    function transfer(address, uint256, uint256) external returns (bool);
    function transferFrom(address, address, uint256, uint256) external returns (bool);
    function withdraw(address, uint256) external;
}
