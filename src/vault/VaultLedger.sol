// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

/// @title VaultLedger
/// @notice ERC-6909 ledger of internal balances. `id = uint256(uint160(token))` for tokens.
///         Deposits credit what the vault actually received, so fee-on-transfer tokens work.
abstract contract VaultLedger {
    error InsufficientBalance();
    error InsufficientPermission();
    error InsufficientInputAmount();
    error Reentrancy();
    error BalanceReadFailed();
    error InvalidReceiver();

    event Transfer(
        address caller, address indexed sender, address indexed receiver, uint256 indexed id, uint256 amount
    );
    event OperatorSet(address indexed owner, address indexed spender, bool approved);
    event Approval(address indexed owner, address indexed spender, uint256 indexed id, uint256 amount);

    /// keccak256("huffswap.vault.lock") - 1
    uint256 private constant LOCK_SLOT = uint256(keccak256("huffswap.vault.lock")) - 1;

    mapping(address owner => mapping(uint256 id => uint256)) public balanceOf;
    mapping(address owner => mapping(address spender => mapping(uint256 id => uint256))) public allowance;
    mapping(address owner => mapping(address spender => bool)) public isOperator;
    /// @notice Tracked only for LP-share ids; token ids are not counted.
    mapping(uint256 id => uint256) public totalSupply;

    modifier nonReentrant() {
        uint256 slot = LOCK_SLOT;
        uint256 locked;
        assembly ("memory-safe") {
            locked := tload(slot)
        }
        if (locked != 0) revert Reentrancy();
        assembly ("memory-safe") {
            tstore(slot, 1)
        }
        _;
        assembly ("memory-safe") {
            tstore(slot, 0)
        }
    }

    function transfer(address receiver, uint256 id, uint256 amount) external nonReentrant returns (bool) {
        _checkReceiver(receiver);
        _debit(msg.sender, id, amount);
        _credit(receiver, id, amount);
        emit Transfer(msg.sender, msg.sender, receiver, id, amount);
        return true;
    }

    function transferFrom(address sender, address receiver, uint256 id, uint256 amount)
        external
        nonReentrant
        returns (bool)
    {
        _checkReceiver(receiver);
        if (msg.sender != sender && !isOperator[sender][msg.sender]) {
            uint256 allowed = allowance[sender][msg.sender][id];
            if (allowed != type(uint256).max) {
                if (allowed < amount) revert InsufficientPermission();
                allowance[sender][msg.sender][id] = allowed - amount;
            }
        }
        _debit(sender, id, amount);
        _credit(receiver, id, amount);
        emit Transfer(msg.sender, sender, receiver, id, amount);
        return true;
    }

    function approve(address spender, uint256 id, uint256 amount) external nonReentrant returns (bool) {
        allowance[msg.sender][spender][id] = amount;
        emit Approval(msg.sender, spender, id, amount);
        return true;
    }

    function setOperator(address spender, bool approved) external nonReentrant returns (bool) {
        isOperator[msg.sender][spender] = approved;
        emit OperatorSet(msg.sender, spender, approved);
        return true;
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == 0x0f632fb3 || interfaceId == 0x01ffc9a7;
    }

    function deposit(address token, uint256 amount) external nonReentrant returns (uint256 received) {
        received = _pull(token, amount);
        uint256 id = _tokenId(token);
        _credit(msg.sender, id, received);
        emit Transfer(msg.sender, address(0), msg.sender, id, received);
    }

    function withdraw(address token, uint256 amount) external nonReentrant {
        uint256 id = _tokenId(token);
        _debit(msg.sender, id, amount);
        emit Transfer(msg.sender, msg.sender, address(0), id, amount);
        SafeTransferLib.safeTransfer(token, msg.sender, amount);
    }

    /// @dev Balances sent to address(0) or to the vault itself could never be recovered.
    function _checkReceiver(address receiver) internal view {
        if (receiver == address(0) || receiver == address(this)) revert InvalidReceiver();
    }

    /// @dev Emits nothing: callers decide which EIP-6909 Transfer (if any) to emit.
    function _credit(address owner, uint256 id, uint256 amount) internal {
        balanceOf[owner][id] += amount;
    }

    /// @dev Emits nothing, see _credit.
    function _debit(address owner, uint256 id, uint256 amount) internal {
        uint256 balance = balanceOf[owner][id];
        if (balance < amount) revert InsufficientBalance();
        unchecked {
            balanceOf[owner][id] = balance - amount;
        }
    }

    /// @dev Pulls `amount` from msg.sender and returns what the vault actually received, capped at `amount`.
    function _pull(address token, uint256 amount) internal returns (uint256 received) {
        uint256 before = _selfBalance(token);
        SafeTransferLib.safeTransferFrom(token, msg.sender, address(this), amount);
        received = _selfBalance(token) - before;
        if (received == 0) revert InsufficientInputAmount();
        if (received > amount) received = amount; // the rest came from a third party and belongs to nobody
    }

    /// @dev Strict balanceOf(this): a failed call or short returndata reverts instead of reading as 0
    ///      (solady's balanceOf returns 0), else a failed first read in _pull credits the whole vault
    ///      balance. A token with no code still reverts here, so it never reaches the ledger.
    function _selfBalance(address token) private view returns (uint256 amount) {
        assembly ("memory-safe") {
            mstore(0x14, address()) // Store the `account` argument.
            mstore(0x00, 0x70a08231000000000000000000000000) // `balanceOf(address)`.
            if iszero(and(gt(returndatasize(), 0x1f), staticcall(gas(), token, 0x10, 0x24, 0x20, 0x20))) {
                mstore(0x00, 0x90156b69) // `BalanceReadFailed()`.
                revert(0x1c, 0x04)
            }
            amount := mload(0x20)
        }
    }

    function _tokenId(address token) internal pure returns (uint256) {
        return uint256(uint160(token));
    }
}
