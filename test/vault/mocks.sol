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

/// transferFrom also delivers `extra` freshly minted tokens to the receiver, as a hook-driven third-party
/// transfer into the vault would during the pull.
contract ExtraInflowToken is MockERC20 {
    uint256 public extra;

    function setExtra(uint256 extra_) external {
        extra = extra_;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        super.transferFrom(from, to, amount);
        _balanceOf[to] += extra;
        return true;
    }
}

/// transferFrom succeeds but delivers nothing: a 100% fee.
contract FullFeeToken is MockERC20 {
    function transferFrom(address from, address, uint256 amount) public override returns (bool) {
        _balanceOf[from] -= amount;
        return true;
    }
}

/// Once armed, balanceOf reverts until the next transferFrom: the read before a pull fails and
/// the read after it succeeds. Standalone because MockERC20.balanceOf is not virtual.
contract FlakyBalanceToken {
    mapping(address => uint256) internal _balances;
    bool public armed;

    function arm() external {
        armed = true;
    }

    function mint(address to, uint256 amount) external {
        _balances[to] += amount;
    }

    function balanceOf(address owner) external view returns (uint256) {
        require(!armed, "flaky");
        return _balances[owner];
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        armed = false;
        _balances[from] -= amount;
        _balances[to] += amount;
        return true;
    }
}

/// transfer (the vault's push side) fails while armed: a revert from the token.
contract FailingPushToken is MockERC20 {
    bool public failPush;

    function setFailPush(bool on) external {
        failPush = on;
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        require(!failPush, "push failed");
        return super.transfer(to, amount);
    }
}

/// A token whose reported balance is scripted: balanceOf returns `reported`, and every transferFrom
/// succeeds and sets it to `next`. Lets a test make the vault see a balance that drops during a pull,
/// or one that jumps to 2^256 - 1.
contract ScriptedBalanceToken {
    uint256 public reported;
    uint256 public next;

    function script(uint256 reported_, uint256 next_) external {
        (reported, next) = (reported_, next_);
    }

    function balanceOf(address) external view returns (uint256) {
        return reported;
    }

    function transferFrom(address, address, uint256) external returns (bool) {
        reported = next;
        return true;
    }

    function transfer(address, uint256) external pure returns (bool) {
        return true;
    }
}

/// Calls an arbitrary target inside transfer (the vault's push side) and records the outcome.
contract PushReentrantToken is MockERC20 {
    address public target;
    bytes public data;
    bool public reentered;
    bool public reentrySucceeded;
    bytes public reentryError;

    function arm(address target_, bytes calldata data_) external {
        target = target_;
        data = data_;
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        if (target != address(0) && !reentered) {
            reentered = true;
            (reentrySucceeded, reentryError) = target.call(data);
        }
        return super.transfer(to, amount);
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
