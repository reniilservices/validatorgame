// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title Validator Tycoon — Season Prize Pool / player rewards pool (GPLS)
/// @notice Holds the prize money for ranked seasons, in GPLS. The game itself is free; ranked seasons are optional.
///         Money in: ranked entry fees (`enter`, by league; 100% stays here as that league's prize for that season), a share of every GPLS purchase
///         (sent here by GplsGame), and anyone's `fund` or plain transfer.
///         Money out: once a week the game server's publisher key posts a Merkle root of (season, wallet, amount) that
///         combines ranked prizes, free weekly prizes, achievements and real-validator rewards. Claims open after a veto
///         window, during which the owner can cancel a wrong result. The publisher can't publish more than that season's
///         entry fees plus `publisherCap`, so a leaked server key can't drain the pool.
///         Nobody can take money out except winners through `claim`. Unclaimed rewards return to the pool after the claim
///         window (anyone can call `sweep`) and roll into later weeks.
contract SeasonPrizePool is Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    IERC20 public immutable token;

    struct Season {
        bytes32 root;
        uint64 claimFrom;        // claims open here (after the veto window)
        uint64 claimDeadline;
        uint256 total;     // total allocated in the Merkle tree
        uint256 claimed;
    }

    mapping(uint256 => Season) public seasons;
    mapping(uint256 => mapping(address => bool)) public hasClaimed;
    uint256 public committed; // allocated but not yet claimed or swept
    mapping(uint256 => uint256) public entries; // entry fees paid into each season (all leagues)
    mapping(uint256 => mapping(uint8 => uint256)) public leagueEntries; // per league: 0 Bronze, 1 Silver, 2 Gold
    uint8 public constant LEAGUES = 3;
    address public publisher;                   // game server key: may publish weekly results, nothing else
    uint256 public publisherCap;                // most the publisher may pay out per season on top of its entry fees
    uint64 public vetoDelay = 1 days;           // owner's window to cancel a published result before claims open
    uint64 public constant MAX_VETO_DELAY = 7 days;

    event Funded(address indexed from, uint256 amount);
    event Entered(uint256 indexed season, address indexed player, uint256 amount, uint8 league);
    event SeasonPublished(uint256 indexed season, bytes32 root, uint256 total, uint64 deadline);
    event PrizeClaimed(uint256 indexed season, address indexed player, uint256 amount);
    event Swept(uint256 indexed season, uint256 amount);
    event SeasonCancelled(uint256 indexed season);
    event PublisherChanged(address publisher, uint256 cap, uint64 vetoDelay);

    error SeasonExists();
    error InsufficientFunds();
    error NotPublished();
    error ClaimClosed();
    error ClaimStillOpen();
    error AlreadyClaimed();
    error InvalidProof();
    error NotAllowed();
    error OverCap();
    error NotOpenYet();

    constructor(IERC20 token_) Ownable(msg.sender) {
        token = token_;
    }

    function fund(uint256 amount) external {
        token.safeTransferFrom(msg.sender, address(this), amount);
        emit Funded(msg.sender, amount);
    }

    /// @notice Pay a ranked season's entry fee for one league. The game server checks the season, league and amount.
    function enter(uint256 season, uint8 league, uint256 amount) external nonReentrant {
        require(amount > 0, "zero");
        require(league < LEAGUES, "league");
        token.safeTransferFrom(msg.sender, address(this), amount);
        entries[season] += amount;
        leagueEntries[season][league] += amount;
        emit Entered(season, msg.sender, amount, league);
    }

    function available() public view returns (uint256) {
        return token.balanceOf(address(this)) - committed;
    }

    function setPublisher(address p, uint256 cap, uint64 delay) external onlyOwner {
        require(delay <= MAX_VETO_DELAY, "delay");
        publisher = p; publisherCap = cap; vetoDelay = delay;
        emit PublisherChanged(p, cap, delay);
    }

    /// @notice Post a week's results. The owner's results open for claims at once; the publisher's after `vetoDelay`.
    function publishSeason(uint256 season, bytes32 root, uint256 total, uint64 claimDeadline) external {
        bool isOwner = msg.sender == owner();
        if (!isOwner && msg.sender != publisher) revert NotAllowed();
        if (seasons[season].root != bytes32(0)) revert SeasonExists();
        if (total > available()) revert InsufficientFunds();
        if (!isOwner && total > entries[season] + publisherCap) revert OverCap();
        uint64 from = uint64(block.timestamp) + (isOwner ? 0 : vetoDelay);
        require(claimDeadline > from, "deadline");
        seasons[season] = Season(root, from, claimDeadline, total, 0);
        committed += total;
        emit SeasonPublished(season, root, total, claimDeadline);
    }

    function claim(uint256 season, uint256 amount, bytes32[] calldata proof) external nonReentrant {
        Season storage s = seasons[season];
        if (s.root == bytes32(0)) revert NotPublished();
        if (block.timestamp < s.claimFrom) revert NotOpenYet();
        if (block.timestamp > s.claimDeadline) revert ClaimClosed();
        if (hasClaimed[season][msg.sender]) revert AlreadyClaimed();
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(season, msg.sender, amount))));
        if (!MerkleProof.verify(proof, s.root, leaf)) revert InvalidProof();
        hasClaimed[season][msg.sender] = true;
        s.claimed += amount;
        committed -= amount;
        token.safeTransfer(msg.sender, amount);
        emit PrizeClaimed(season, msg.sender, amount);
    }

    /// @notice Owner veto: cancel a published result before its claims open (it can then be published again).
    function cancelSeason(uint256 season) external onlyOwner {
        Season storage s = seasons[season];
        if (s.root == bytes32(0)) revert NotPublished();
        if (block.timestamp >= s.claimFrom || s.claimed > 0) revert ClaimStillOpen();
        committed -= s.total;
        delete seasons[season];
        emit SeasonCancelled(season);
    }

    /// @notice Return a season's unclaimed prizes to the pool after its deadline. Anyone can call it.
    function sweep(uint256 season) external {
        Season storage s = seasons[season];
        if (s.root == bytes32(0)) revert NotPublished();
        if (block.timestamp <= s.claimDeadline) revert ClaimStillOpen();
        uint256 left = s.total - s.claimed;
        s.claimed = s.total;
        committed -= left;
        emit Swept(season, left);
    }
}
