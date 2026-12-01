// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import {MockERC20} from "forge-std/mocks/MockERC20.sol";

/// 1% of every transferFrom stays burned, so the receiver gets 99%.
contract FeeOnTransferToken is MockERC20 {
    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        uint256 fee = amount / 100;
        super.transferFrom(from, to, amount);
        _balanceOf[to] -= fee;
        return true;
    }
}

/// Calls an arbitrary target inside transferFrom and records the outcome of that call.
contract ReentrantToken is MockERC20 {
    address public target;
    bytes public data;
    bool public reentered;
    bool public reentrySucceeded;
    bytes public reentryError;

    function arm(address target_, bytes calldata data_) external {
        target = target_;
        data = data_;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (target != address(0) && !reentered) {
            reentered = true;
            (reentrySucceeded, reentryError) = target.call(data);
        }
        return super.transferFrom(from, to, amount);
    }
}
