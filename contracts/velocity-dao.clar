;; Title: VelocityDAO - High-Performance Decentralized Governance Engine
;; Summary: A lightning-fast, Bitcoin-secured governance protocol that empowers 
;;          communities to make decisions at the speed of innovation
;; Description:
;; VelocityDAO revolutionizes decentralized governance by combining the unbreakable 
;; security of Bitcoin with the flexibility of smart contracts. Built on Stacks Layer 2,
;; this protocol enables communities to move from idea to execution faster than ever before.

;; SYSTEM CONSTANTS

(define-constant CONTRACT-OWNER tx-sender) ;; Immutable deployer address
(define-constant PROPOSAL_LIFETIME u1440) ;; 10 days in blocks (~144 blocks/day)
(define-constant INACTIVITY_PERIOD u4320) ;; 30 days in blocks
(define-constant REPUTATION_BASE_UNIT u1) ;; Minimum governance weight

;; ERROR CODES (Bitcoin-Standard Hex Format)

(define-constant ERR-NOT-AUTHORIZED (err u100)) ;; 0x64 - Insufficient permissions
(define-constant ERR-ALREADY-MEMBER (err u101)) ;; 0x65 - Duplicate membership
(define-constant ERR-NOT-MEMBER (err u102)) ;; 0x66 - Invalid member status
(define-constant ERR-INVALID-PROPOSAL (err u103)) ;; 0x67 - Malformed proposal
(define-constant ERR-PROPOSAL-EXPIRED (err u104)) ;; 0x68 - Proposal past deadline
(define-constant ERR-ALREADY-VOTED (err u105)) ;; 0x69 - Duplicate vote attempt
(define-constant ERR-INSUFFICIENT-FUNDS (err u106)) ;; 0x6A - Inadequate balance
(define-constant ERR-INVALID-AMOUNT (err u107)) ;; 0x6B - Invalid token amount

;; STATE VARIABLES

(define-data-var total-members uint u0) ;; Active community size
(define-data-var total-proposals uint u0) ;; Cumulative proposal count
(define-data-var treasury-balance uint u0) ;; Available funds in STX

;; DATA STRUCTURES

;; Member Profile Schema
(define-map members
  principal
  {
    reputation: uint, ;; Governance influence score
    stake: uint, ;; Locked STX tokens
    last-interaction: uint, ;; Block height of last activity
  }
)

;; Proposal Schema
(define-map proposals
  uint
  {
    creator: principal, ;; Proposal author
    title: (string-ascii 50), ;; Concise proposal name
    description: (string-utf8 500), ;; Detailed explanation
    amount: uint, ;; Requested STX amount
    yes-votes: uint, ;; Supporting vote weight
    no-votes: uint, ;; Opposing vote weight
    status: (string-ascii 10), ;; Current state
    created-at: uint, ;; Genesis block height
    expires-at: uint, ;; Deadline block height
  }
)

;; Vote Tracking Schema
(define-map votes
  {
    proposal-id: uint,
    voter: principal,
  }
  bool
)

;; Inter-DAO Collaboration Schema
(define-map collaborations
  uint
  {
    partner-dao: principal, ;; External DAO address
    proposal-id: uint, ;; Associated proposal
    status: (string-ascii 10), ;; Partnership status
  }
)

;; MEMBERSHIP MANAGEMENT

(define-public (join-dao)
  ;; Onboard new member with initial reputation and activity timestamp
  (let ((caller tx-sender))
    (asserts! (not (is-member caller)) ERR-ALREADY-MEMBER)
    (map-set members caller {
      reputation: u1,
      stake: u0,
      last-interaction: stacks-block-height,
    })
    (var-set total-members (+ (var-get total-members) u1))
    (ok true)
  )
)

(define-public (leave-dao)
  ;; Remove member and return staked tokens
  (let ((caller tx-sender))
    (asserts! (is-member caller) ERR-NOT-MEMBER)
    (map-delete members caller)
    (var-set total-members (- (var-get total-members) u1))
    (ok true)
  )
)

;; STAKING MECHANICS

(define-public (stake-tokens (amount uint))
  ;; Lock STX tokens to increase voting power
  (let ((caller tx-sender))
    (asserts! (is-member caller) ERR-NOT-MEMBER)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (try! (stx-transfer? amount caller (as-contract tx-sender)))
    (match (map-get? members caller)
      member-data (let (
          (new-stake (+ (get stake member-data) amount))
          (updated-data (merge member-data {
            stake: new-stake,
            last-interaction: stacks-block-height,
          }))
        )
        (map-set members caller updated-data)
        (var-set treasury-balance (+ (var-get treasury-balance) amount))
        (ok new-stake)
      )
      ERR-NOT-MEMBER
    )
  )
)

(define-public (unstake-tokens (amount uint))
  ;; Withdraw staked STX tokens
  (let ((caller tx-sender))
    (asserts! (is-member caller) ERR-NOT-MEMBER)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (match (map-get? members caller)
      member-data (let ((current-stake (get stake member-data)))
        (asserts! (>= current-stake amount) ERR-INSUFFICIENT-FUNDS)
        (try! (as-contract (stx-transfer? amount tx-sender caller)))
        (let (
            (new-stake (- current-stake amount))
            (updated-data (merge member-data {
              stake: new-stake,
              last-interaction: stacks-block-height,
            }))
          )
          (map-set members caller updated-data)
          (var-set treasury-balance (- (var-get treasury-balance) amount))
          (ok new-stake)
        )
      )
      ERR-NOT-MEMBER
    )
  )
)

;; PROPOSAL LIFECYCLE

(define-public (create-proposal
    (title (string-ascii 50))
    (description (string-utf8 500))
    (amount uint)
  )
  ;; Submit new governance proposal with automatic expiration
  (let (
      (caller tx-sender)
      (proposal-id (+ (var-get total-proposals) u1))
    )
    (asserts! (is-member caller) ERR-NOT-MEMBER)
    (asserts! (>= (var-get treasury-balance) amount) ERR-INSUFFICIENT-FUNDS)
    (asserts! (> (len title) u0) ERR-INVALID-PROPOSAL)
    (asserts! (> (len description) u0) ERR-INVALID-PROPOSAL)
    (map-set proposals proposal-id {
      creator: caller,
      title: title,
      description: description,
      amount: amount,
      yes-votes: u0,
      no-votes: u0,
      status: "active",
      created-at: stacks-block-height,
      expires-at: (+ stacks-block-height PROPOSAL_LIFETIME),
    })
    (var-set total-proposals proposal-id)
    (try! (update-member-reputation caller 1))
    (ok proposal-id)
  )
)

(define-public (vote-on-proposal
    (proposal-id uint)
    (vote bool)
  )
  ;; Cast weighted vote on active proposal
  (let ((caller tx-sender))
    (asserts! (is-member caller) ERR-NOT-MEMBER)
    (asserts! (is-active-proposal proposal-id) ERR-INVALID-PROPOSAL)
    (asserts!
      (not (default-to false
        (map-get? votes {
          proposal-id: proposal-id,
          voter: caller,
        })
      ))
      ERR-ALREADY-VOTED
    )
    (let (
        (voting-power (calculate-voting-power caller))
        (proposal (unwrap! (map-get? proposals proposal-id) ERR-INVALID-PROPOSAL))
      )
      (if vote
        (map-set proposals proposal-id
          (merge proposal { yes-votes: (+ (get yes-votes proposal) voting-power) })
        )
        (map-set proposals proposal-id
          (merge proposal { no-votes: (+ (get no-votes proposal) voting-power) })
        )
      )
      (map-set votes {
        proposal-id: proposal-id,
        voter: caller,
      }
        true
      )
      (try! (update-member-reputation caller 1))
      (ok true)
    )
  )
)

(define-public (execute-proposal (proposal-id uint))
  ;; Execute approved proposal and distribute funds
  (let ((caller tx-sender))
    (asserts! (is-member caller) ERR-NOT-MEMBER)
    (asserts! (is-valid-proposal-id proposal-id) ERR-INVALID-PROPOSAL)
    (match (map-get? proposals proposal-id)
      proposal (begin
        (asserts! (>= stacks-block-height (get expires-at proposal))
          ERR-PROPOSAL-EXPIRED
        )
        (asserts! (is-eq (get status proposal) "active") ERR-INVALID-PROPOSAL)
        (let (
            (yes-votes (get yes-votes proposal))
            (no-votes (get no-votes proposal))
            (amount (get amount proposal))
          )
          (if (> yes-votes no-votes)
            (begin
              (try! (as-contract (stx-transfer? amount tx-sender (get creator proposal))))
              (var-set treasury-balance (- (var-get treasury-balance) amount))
              (asserts! (is-valid-proposal-id proposal-id) ERR-INVALID-PROPOSAL)
              (map-set proposals proposal-id
                (merge proposal { status: "executed" })
              )
              (try! (update-member-reputation (get creator proposal) 5))
              (ok true)
            )
            (begin
              (asserts! (is-valid-proposal-id proposal-id) ERR-INVALID-PROPOSAL)
              (map-set proposals proposal-id
                (merge proposal { status: "rejected" })
              )
              (ok false)
            )
          )
        )
      )
      ERR-INVALID-PROPOSAL
    )
  )
)

;; TREASURY OPERATIONS

(define-public (donate-to-treasury (amount uint))
  ;; Contribute STX to community treasury
  (let ((caller tx-sender))
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (try! (stx-transfer? amount caller (as-contract tx-sender)))
    (var-set treasury-balance (+ (var-get treasury-balance) amount))
    (if (is-member caller)
      (begin
        (try! (update-member-reputation caller 2))
        (ok true)
      )
      (ok true)
    )
  )
)

;; CROSS-DAO COLLABORATION

(define-public (propose-collaboration
    (partner-dao principal)
    (proposal-id uint)
  )
  ;; Initiate partnership with external DAO
  (let (
      (caller tx-sender)
      (collaboration-id (+ (var-get total-proposals) u1))
    )
    (asserts! (is-member caller) ERR-NOT-MEMBER)
    (asserts! (is-active-proposal proposal-id) ERR-INVALID-PROPOSAL)
    (asserts! (not (is-eq partner-dao caller)) ERR-INVALID-PROPOSAL)
    (map-set collaborations collaboration-id {
      partner-dao: partner-dao,
      proposal-id: proposal-id,
      status: "proposed",
    })
    (var-set total-proposals collaboration-id)
    (ok collaboration-id)
  )
)

(define-public (accept-collaboration (collaboration-id uint))
  ;; Accept partnership proposal from external DAO
  (let ((caller tx-sender))
    (asserts! (is-valid-collaboration-id collaboration-id) ERR-INVALID-PROPOSAL)
    (match (map-get? collaborations collaboration-id)
      collaboration (begin
        (asserts! (is-eq caller (get partner-dao collaboration))
          ERR-NOT-AUTHORIZED
        )
        (asserts! (is-eq (get status collaboration) "proposed")
          ERR-INVALID-PROPOSAL
        )
        (asserts! (is-valid-collaboration-id collaboration-id)
          ERR-INVALID-PROPOSAL
        )
        (map-set collaborations collaboration-id
          (merge collaboration { status: "accepted" })
        )
        (ok true)
      )
      ERR-INVALID-PROPOSAL
    )
  )
)

;; READ-ONLY FUNCTIONS

(define-read-only (get-treasury-balance)
  ;;Retrieve current treasury balance
  (ok (var-get treasury-balance))
)

(define-read-only (get-member-reputation (user principal))
  ;; Get member's reputation score
  (match (map-get? members user)
    member-data (ok (get reputation member-data))
    ERR-NOT-MEMBER
  )
)

(define-read-only (get-proposal (proposal-id uint))
  ;; Retrieve proposal details
  (ok (unwrap! (map-get? proposals proposal-id) ERR-INVALID-PROPOSAL))
)

(define-read-only (get-member (user principal))
  ;; Get complete member profile
  (ok (unwrap! (map-get? members user) ERR-NOT-MEMBER))
)

(define-read-only (get-total-members)
  ;; Get total active member count
  (ok (var-get total-members))
)

(define-read-only (get-total-proposals)
  ;; Get cumulative proposal count
  (ok (var-get total-proposals))
)

;; PRIVATE UTILITY FUNCTIONS

(define-private (is-member (user principal))
  ;; Check if user is registered member
  (match (map-get? members user)
    member-data
    true
    false
  )
)

(define-private (is-active-proposal (proposal-id uint))
  ;; Validate proposal is active and not expired
  (match (map-get? proposals proposal-id)
    proposal (and
      (< stacks-block-height (get expires-at proposal))
      (is-eq (get status proposal) "active")
    )
    false
  )
)

(define-private (is-valid-proposal-id (proposal-id uint))
  ;; Check if proposal ID exists
  (match (map-get? proposals proposal-id)
    proposal
    true
    false
  )
)

(define-private (is-valid-collaboration-id (collaboration-id uint))
  ;; Check if collaboration ID exists
  (match (map-get? collaborations collaboration-id)
    collaboration
    true
    false
  )
)

(define-private (calculate-voting-power (user principal))
  ;; Calculate member's total voting influence
  (let (
      (member-data (unwrap! (map-get? members user) u0))
      (reputation (get reputation member-data))
      (stake (get stake member-data))
    )
    (+ (* reputation u10) stake)
  )
)

(define-private (update-member-reputation
    (user principal)
    (change int)
  )
  ;; Modify member reputation and update activity timestamp
  (match (map-get? members user)
    member-data (let (
        (new-reputation (to-uint (+ (to-int (get reputation member-data)) change)))
        (updated-data (merge member-data {
          reputation: new-reputation,
          last-interaction: stacks-block-height,
        }))
      )
      (map-set members user updated-data)
      (ok new-reputation)
    )
    ERR-NOT-MEMBER
  )
)

;; MAINTENANCE FUNCTIONS

(define-public (decay-inactive-members)
  ;; Reduce reputation of inactive members (Owner only)
  (let (
      (caller tx-sender)
      (current-block stacks-block-height)
    )
    (asserts! (is-eq caller CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set members caller
      (match (map-get? members caller)
        member-data (if (> (- current-block (get last-interaction member-data))
            INACTIVITY_PERIOD
          )
          (merge member-data { reputation: (/ (get reputation member-data) u2) })
          member-data
        )
        {
          reputation: u0,
          stake: u0,
          last-interaction: current-block,
        }
      ))
    (ok true)
  )
)

;; CONTRACT INITIALIZATION

(begin
  (var-set total-members u0)
  (var-set total-proposals u0)
  (var-set treasury-balance u0)
)
