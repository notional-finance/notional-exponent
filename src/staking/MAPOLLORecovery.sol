// SPDX-License-Identifier: BUSL-1.1
pragma solidity >=0.8.29;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { IWithdrawRequestManager } from "../interfaces/IWithdrawRequestManager.sol";

/// @notice One-time, fee-free mAPOLLO claims for the frozen n-st-mAPOLLO positions.
/// @dev Snapshot: Ethereum block 26,235,688. This replaces the strategy permanently.
/// Storage starts above both the old strategy slots (0..11) and proxy slots (2**128).
contract MAPOLLORecovery layout at (2 ** 129) {
    using SafeERC20 for IERC20;

    address private constant VAULT = 0x091356E6793a0d960174eaAb4d470E39A99DD673;
    IERC20 private constant MAPOLLO = IERC20(0x7CF9DEC92ca9FD46f8d86e7798B72624Bc116C05);
    IERC20 private constant USDC = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    IWithdrawRequestManager private constant WITHDRAW_MANAGER =
        IWithdrawRequestManager(0xE4ebB6EA270a70491c3Af06376a5862a0fdA7268);
    address private constant USDC_HOLDER = 0xE710f634A11e5Ab17A193d5d7652c6F7d4b257f6;

    mapping(address holder => bool hasClaimed) public claimed;

    event Claimed(address indexed holder, address indexed token, uint256 amount);

    /// @notice Gross mAPOLLO balance allocated pro rata to non-escrowed collateral.
    /// No accrued fee or virtual-share deduction. Three wei remain as rounding dust.
    function allocation(address holder) public pure returns (IERC20 token, uint256 amount) {
        if (holder == 0x233Dd5F48aBF07390FE66d5a05A4e3A392D36dd6) {
            return (MAPOLLO, 1405.253093910803805366e18);
        } else if (holder == 0x464FDd440AC66fc6865DB792B9b227f876659d97) {
            return (MAPOLLO, 9.197619429416338475e18);
        } else if (holder == 0x7F6f138C955e5B1017A12E4567D90C62abb00074) {
            return (MAPOLLO, 154.897971511431892308e18);
        } else if (holder == 0x9299B176bFd1CaBB967ac2A027814FAad8782BA7) {
            return (MAPOLLO, 19.826986865703788994e18);
        } else if (holder == 0xbF56762Cd00cD68347ddA29f307811fE15Bc9c49) {
            return (MAPOLLO, 34.940674431231131483e18);
        } else if (holder == USDC_HOLDER) {
            // Request #335 is already processed into USDC, outside the mAPOLLO pool.
            return (USDC, 2.959815e6);
        } else {
            return (IERC20(address(0)), 0);
        }
    }

    /// @notice Each holder can pull only their own fixed allocation, once.
    function claim() external {
        require(address(this) == VAULT, "Proxy only");
        (IERC20 token, uint256 amount) = allocation(msg.sender);
        require(amount != 0, "No allocation");
        require(!claimed[msg.sender], "Already claimed");
        claimed[msg.sender] = true;
        if (msg.sender == USDC_HOLDER) {
            uint256 received = WITHDRAW_MANAGER.finalizeAndRedeemWithdrawRequest(
                msg.sender, 2.775960301316856972e18, 2.775979729409896292318201e24
            );
            require(received == amount, "Withdrawal proceeds changed");
        }
        token.safeTransfer(msg.sender, amount);
        emit Claimed(msg.sender, address(token), amount);
    }
}
