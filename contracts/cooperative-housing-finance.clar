;; HomeFund - Cooperative Housing Finance Smart Contract
;; A decentralized system for collective mortgage funding and management

;; ===== CONSTANTS =====
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-OWNER-ONLY (err u100))
(define-constant ERR-NOT-FOUND (err u101))
(define-constant ERR-ALREADY-EXISTS (err u102))
(define-constant ERR-INSUFFICIENT-FUNDS (err u103))
(define-constant ERR-NOT-MEMBER (err u104))
(define-constant ERR-ALREADY-MEMBER (err u105))
(define-constant ERR-INVALID-AMOUNT (err u106))
(define-constant ERR-POOL-FULL (err u107))
(define-constant ERR-UNAUTHORIZED (err u108))
(define-constant ERR-VOTING-CLOSED (err u109))
(define-constant ERR-ALREADY-VOTED (err u110))
(define-constant ERR-INSUFFICIENT-VOTES (err u111))
(define-constant ERR-REQUEST-NOT-APPROVED (err u112))

;; ===== DATA STRUCTURES =====

;; Pool structure to manage collective mortgage funds
(define-map pools 
  { pool-id: uint }
  {
    creator: principal,
    name: (string-ascii 64),
    total-funds: uint,
    max-members: uint,
    member-count: uint,
    min-contribution: uint,
    created-at: uint,
    is-active: bool
  }
)

;; Member information within pools
(define-map pool-members
  { pool-id: uint, member: principal }
  {
    contribution: uint,
    joined-at: uint,
    voting-power: uint,
    is-active: bool,
    total-votes-cast: uint
  }
)

;; Mortgage requests from pool members
(define-map mortgage-requests
  { request-id: uint }
  {
    pool-id: uint,
    requester: principal,
    amount: uint,
    property-info: (string-ascii 256),
    votes-for: uint,
    votes-against: uint,
    total-votes: uint,
    status: (string-ascii 20),
    created-at: uint,
    voting-deadline: uint,
    is-approved: bool
  }
)

;; Track individual votes on mortgage requests
(define-map request-votes
  { request-id: uint, voter: principal }
  {
    vote: bool,
    voted-at: uint,
    voting-power-used: uint
  }
)

;; ===== DATA VARIABLES =====
(define-data-var next-pool-id uint u1)
(define-data-var next-request-id uint u1)
(define-data-var total-pools uint u0)
(define-data-var total-requests uint u0)

;; ===== PRIVATE FUNCTIONS =====

;; Calculate voting power based on contribution and tenure
(define-private (calculate-voting-power (contribution uint) (joined-at uint))
  (let (
    (tenure-bonus (if (> (- stacks-block-height joined-at) u144) u10 u0)) ;; ~1 day bonus
    (contribution-weight (/ contribution u1000000)) ;; 1 STX = 1 vote weight
  )
    (+ contribution-weight tenure-bonus)
  )
)

;; Verify if user is pool member
(define-private (is-pool-member (pool-id uint) (member principal))
  (is-some (map-get? pool-members { pool-id: pool-id, member: member }))
)

;; Get member voting power
(define-private (get-voting-power (pool-id uint) (member principal))
  (match (map-get? pool-members { pool-id: pool-id, member: member })
    member-data (get voting-power member-data)
    u0
  )
)

;; Update member voting power
(define-private (update-member-voting-power (pool-id uint) (member principal))
  (match (map-get? pool-members { pool-id: pool-id, member: member })
    member-data 
    (let (
      (new-power (calculate-voting-power (get contribution member-data) (get joined-at member-data)))
    )
      (map-set pool-members 
        { pool-id: pool-id, member: member }
        (merge member-data { voting-power: new-power })
      )
      (ok new-power)
    )
    (err u0)
  )
)

;; ===== PUBLIC FUNCTIONS =====

;; Create a new mortgage pool
(define-public (create-pool (name (string-ascii 64)) (max-members uint) (min-contribution uint))
  (let (
    (pool-id (var-get next-pool-id))
  )
    (asserts! (> max-members u1) ERR-INVALID-AMOUNT)
    (asserts! (> min-contribution u0) ERR-INVALID-AMOUNT)
    
    (map-set pools
      { pool-id: pool-id }
      {
        creator: tx-sender,
        name: name,
        total-funds: u0,
        max-members: max-members,
        member-count: u0,
        min-contribution: min-contribution,
        created-at: stacks-block-height,
        is-active: true
      }
    )
    
    (var-set next-pool-id (+ pool-id u1))
    (var-set total-pools (+ (var-get total-pools) u1))
    
    (print { event: "pool-created", pool-id: pool-id, creator: tx-sender })
    (ok pool-id)
  )
)

;; Join an existing pool with initial contribution
(define-public (join-pool (pool-id uint) (contribution uint))
  (let (
    (pool-data (unwrap! (map-get? pools { pool-id: pool-id }) ERR-NOT-FOUND))
  )
    (asserts! (get is-active pool-data) ERR-NOT-FOUND)
    (asserts! (not (is-pool-member pool-id tx-sender)) ERR-ALREADY-MEMBER)
    (asserts! (< (get member-count pool-data) (get max-members pool-data)) ERR-POOL-FULL)
    (asserts! (>= contribution (get min-contribution pool-data)) ERR-INSUFFICIENT-FUNDS)
    
    ;; Transfer STX to contract
    (try! (stx-transfer? contribution tx-sender (as-contract tx-sender)))
    
    ;; Add member to pool
    (map-set pool-members
      { pool-id: pool-id, member: tx-sender }
      {
        contribution: contribution,
        joined-at: stacks-block-height,
        voting-power: (calculate-voting-power contribution stacks-block-height),
        is-active: true,
        total-votes-cast: u0
      }
    )
    
    ;; Update pool totals
    (map-set pools
      { pool-id: pool-id }
      (merge pool-data {
        total-funds: (+ (get total-funds pool-data) contribution),
        member-count: (+ (get member-count pool-data) u1)
      })
    )
    
    (print { event: "member-joined", pool-id: pool-id, member: tx-sender, contribution: contribution })
    (ok true)
  )
)

;; Add additional contribution to existing membership
(define-public (contribute-funds (pool-id uint) (amount uint))
  (let (
    (pool-data (unwrap! (map-get? pools { pool-id: pool-id }) ERR-NOT-FOUND))
    (member-data (unwrap! (map-get? pool-members { pool-id: pool-id, member: tx-sender }) ERR-NOT-MEMBER))
  )
    (asserts! (get is-active pool-data) ERR-NOT-FOUND)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (get is-active member-data) ERR-NOT-MEMBER)
    
    ;; Transfer STX to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update member contribution
    (map-set pool-members
      { pool-id: pool-id, member: tx-sender }
      (merge member-data {
        contribution: (+ (get contribution member-data) amount),
        voting-power: (calculate-voting-power (+ (get contribution member-data) amount) (get joined-at member-data))
      })
    )
    
    ;; Update pool total
    (map-set pools
      { pool-id: pool-id }
      (merge pool-data {
        total-funds: (+ (get total-funds pool-data) amount)
      })
    )
    
    (print { event: "funds-contributed", pool-id: pool-id, member: tx-sender, amount: amount })
    (ok true)
  )
)

;; Submit a mortgage request
(define-public (request-mortgage (pool-id uint) (amount uint) (property-info (string-ascii 256)))
  (let (
    (request-id (var-get next-request-id))
    (pool-data (unwrap! (map-get? pools { pool-id: pool-id }) ERR-NOT-FOUND))
    (member-data (unwrap! (map-get? pool-members { pool-id: pool-id, member: tx-sender }) ERR-NOT-MEMBER))
  )
    (asserts! (get is-active pool-data) ERR-NOT-FOUND)
    (asserts! (get is-active member-data) ERR-NOT-MEMBER)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (<= amount (get total-funds pool-data)) ERR-INSUFFICIENT-FUNDS)
    
    (map-set mortgage-requests
      { request-id: request-id }
      {
        pool-id: pool-id,
        requester: tx-sender,
        amount: amount,
        property-info: property-info,
        votes-for: u0,
        votes-against: u0,
        total-votes: u0,
        status: "pending",
        created-at: stacks-block-height,
        voting-deadline: (+ stacks-block-height u1008), ;; ~1 week voting period
        is-approved: false
      }
    )
    
    (var-set next-request-id (+ request-id u1))
    (var-set total-requests (+ (var-get total-requests) u1))
    
    (print { event: "mortgage-requested", request-id: request-id, pool-id: pool-id, requester: tx-sender, amount: amount })
    (ok request-id)
  )
)

;; Vote on a mortgage request
(define-public (vote-on-request (request-id uint) (vote bool))
  (let (
    (request-data (unwrap! (map-get? mortgage-requests { request-id: request-id }) ERR-NOT-FOUND))
    (pool-id (get pool-id request-data))
    (voting-power (get-voting-power pool-id tx-sender))
  )
    (asserts! (is-pool-member pool-id tx-sender) ERR-NOT-MEMBER)
    (asserts! (< stacks-block-height (get voting-deadline request-data)) ERR-VOTING-CLOSED)
    (asserts! (is-none (map-get? request-votes { request-id: request-id, voter: tx-sender })) ERR-ALREADY-VOTED)
    (asserts! (> voting-power u0) ERR-INSUFFICIENT-VOTES)
    
    ;; Record the vote
    (map-set request-votes
      { request-id: request-id, voter: tx-sender }
      {
        vote: vote,
        voted-at: stacks-block-height,
        voting-power-used: voting-power
      }
    )
    
    ;; Update request vote counts
    (map-set mortgage-requests
      { request-id: request-id }
      (merge request-data {
        votes-for: (if vote (+ (get votes-for request-data) voting-power) (get votes-for request-data)),
        votes-against: (if vote (get votes-against request-data) (+ (get votes-against request-data) voting-power)),
        total-votes: (+ (get total-votes request-data) voting-power)
      })
    )
    
    ;; Update member vote count
    (try! (update-member-voting-power pool-id tx-sender))
    
    (print { event: "vote-cast", request-id: request-id, voter: tx-sender, vote: vote, power: voting-power })
    (ok true)
  )
)

;; Finalize mortgage request (approve/reject based on votes)
(define-public (finalize-request (request-id uint))
  (let (
    (request-data (unwrap! (map-get? mortgage-requests { request-id: request-id }) ERR-NOT-FOUND))
    (pool-data (unwrap! (map-get? pools { pool-id: (get pool-id request-data) }) ERR-NOT-FOUND))
  )
    (asserts! (>= stacks-block-height (get voting-deadline request-data)) ERR-VOTING-CLOSED)
    (asserts! (is-eq (get status request-data) "pending") ERR-ALREADY-EXISTS)
    
    (let (
      (approval-threshold (/ (* (get member-count pool-data) u60) u100)) ;; 60% approval needed
      (is-approved (> (get votes-for request-data) (get votes-against request-data)))
      (has-quorum (>= (get total-votes request-data) approval-threshold))
    )
      (if (and is-approved has-quorum)
        ;; Approved: transfer funds to requester
        (begin
          (try! (as-contract (stx-transfer? (get amount request-data) tx-sender (get requester request-data))))
          
          ;; Update pool funds
          (map-set pools
            { pool-id: (get pool-id request-data) }
            (merge pool-data {
              total-funds: (- (get total-funds pool-data) (get amount request-data))
            })
          )
          
          ;; Mark as approved
          (map-set mortgage-requests
            { request-id: request-id }
            (merge request-data {
              status: "approved",
              is-approved: true
            })
          )
          
          (print { event: "mortgage-approved", request-id: request-id, amount: (get amount request-data) })
          (ok "approved")
        )
        ;; Rejected
        (begin
          (map-set mortgage-requests
            { request-id: request-id }
            (merge request-data { status: "rejected" })
          )
          
          (print { event: "mortgage-rejected", request-id: request-id })
          (ok "rejected")
        )
      )
    )
  )
)

;; ===== READ-ONLY FUNCTIONS =====

;; Get pool information
(define-read-only (get-pool-info (pool-id uint))
  (map-get? pools { pool-id: pool-id })
)

;; Get member information
(define-read-only (get-member-info (pool-id uint) (member principal))
  (map-get? pool-members { pool-id: pool-id, member: member })
)

;; Get mortgage request information
(define-read-only (get-request-info (request-id uint))
  (map-get? mortgage-requests { request-id: request-id })
)

;; Get vote information
(define-read-only (get-vote-info (request-id uint) (voter principal))
  (map-get? request-votes { request-id: request-id, voter: voter })
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-pools: (var-get total-pools),
    total-requests: (var-get total-requests),
    next-pool-id: (var-get next-pool-id),
    next-request-id: (var-get next-request-id)
  }
)

;; Check if user is member of specific pool
(define-read-only (check-membership (pool-id uint) (member principal))
  (is-pool-member pool-id member)
)

;; title: cooperative-housing-finance
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

