// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title LifeguardRegistry
/// @notice Lightweight directory of users opted in to Lifeguard. Pure event-log convenience for watchers.
contract LifeguardRegistry {
    address public immutable lifeguard;

    event UserRegistered(address indexed user);
    event UserDeregistered(address indexed user);

    error OnlyLifeguard();

    constructor(address _lifeguard) {
        lifeguard = _lifeguard;
    }

    modifier onlyLifeguard() {
        if (msg.sender != lifeguard) revert OnlyLifeguard();
        _;
    }

    function emitRegistered(address user) external onlyLifeguard {
        emit UserRegistered(user);
    }

    function emitDeregistered(address user) external onlyLifeguard {
        emit UserDeregistered(user);
    }
}
