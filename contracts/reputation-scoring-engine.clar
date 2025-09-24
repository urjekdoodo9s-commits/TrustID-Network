;; title: reputation-scoring-engine
;; version: 1.0.0
;; summary: Decentralized reputation system based on transaction history and community validation
;; description: This contract implements a comprehensive reputation scoring system that tracks user interactions,
;;              transaction history, and community validation to build trust scores for decentralized identity.

;; traits
;;

;; token definitions
;;

;; constants
(define-constant ERR-UNAUTHORIZED (err u200))
(define-constant ERR-ALREADY-EXISTS (err u201))
(define-constant ERR-NOT-FOUND (err u202))
(define-constant ERR-INVALID-INPUT (err u203))
(define-constant ERR-INSUFFICIENT-STAKE (err u204))
(define-constant ERR-COOLDOWN-ACTIVE (err u205))
(define-constant ERR-ALREADY-RATED (err u206))

(define-constant CONTRACT-OWNER tx-sender)
(define-constant MIN-STAKE-AMOUNT u100)
(define-constant MAX-REPUTATION-SCORE u1000)
(define-constant INITIAL-REPUTATION u100)
(define-constant RATING-COOLDOWN-PERIOD u144) ;; ~1 day in blocks
(define-constant MAX-RATING-VALUE u10)
(define-constant MIN-RATING-VALUE u1)

;; data vars
(define-data-var total-users uint u0)
(define-data-var contract-enabled bool true)
(define-data-var global-rating-threshold uint u5)
(define-data-var stake-multiplier uint u10)

;; data maps
;; Store user reputation profiles
(define-map user-reputation
  { user: principal }
  {
    reputation-score: uint,
    transaction-count: uint,
    total-stake: uint,
    positive-ratings: uint,
    negative-ratings: uint,
    last-updated: uint,
    registration-date: uint,
    is-active: bool
  }
)

;; Store individual transactions that affect reputation
(define-map reputation-transactions
  { user: principal, transaction-id: uint }
  {
    transaction-type: (string-ascii 20),
    reputation-impact: int,
    timestamp: uint,
    validator: principal,
    stake-amount: uint
  }
)

;; Store user ratings given to other users
(define-map user-ratings
  { rater: principal, ratee: principal, rating-id: uint }
  {
    rating-value: uint,
    comment-hash: (buff 32),
    timestamp: uint,
    stake-amount: uint
  }
)

;; Store validator stakes
(define-map validator-stakes
  { validator: principal }
  {
    total-staked: uint,
    locked-stake: uint,
    successful-validations: uint,
    failed-validations: uint,
    last-validation: uint
  }
)

;; Track rating cooldowns to prevent spam
(define-map rating-cooldowns
  { rater: principal, ratee: principal }
  {
    last-rating-block: uint
  }
)

;; Store community challenges for disputed ratings
(define-map reputation-challenges
  { challenger: principal, target: principal, challenge-id: uint }
  {
    challenge-type: (string-ascii 20),
    challenge-stake: uint,
    challenge-timestamp: uint,
    votes-for: uint,
    votes-against: uint,
    is-resolved: bool,
    resolution: (optional bool)
  }
)

;; public functions

;; Register a new user in the reputation system
(define-public (register-user)
  (let (
    (user tx-sender)
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (existing-user (map-get? user-reputation { user: user }))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (is-none existing-user) ERR-ALREADY-EXISTS)
    
    (map-set user-reputation
      { user: user }
      {
        reputation-score: INITIAL-REPUTATION,
        transaction-count: u0,
        total-stake: u0,
        positive-ratings: u0,
        negative-ratings: u0,
        last-updated: current-time,
        registration-date: current-time,
        is-active: true
      }
    )
    
    (var-set total-users (+ (var-get total-users) u1))
    (ok true)
  )
)

;; Record a reputation-affecting transaction
(define-public (record-transaction (user principal) (transaction-id uint) (transaction-type (string-ascii 20)) (reputation-impact int) (stake-amount uint))
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (user-rep (unwrap! (map-get? user-reputation { user: user }) ERR-NOT-FOUND))
    (validator tx-sender)
    (new-score (if (> reputation-impact 0)
      (if (> (+ (get reputation-score user-rep) (to-uint reputation-impact)) MAX-REPUTATION-SCORE)
        MAX-REPUTATION-SCORE
        (+ (get reputation-score user-rep) (to-uint reputation-impact)))
      (if (>= (get reputation-score user-rep) (to-uint (- 0 reputation-impact)))
        (- (get reputation-score user-rep) (to-uint (- 0 reputation-impact)))
        u0
      )
    ))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (get is-active user-rep) ERR-NOT-FOUND)
    (asserts! (>= stake-amount MIN-STAKE-AMOUNT) ERR-INSUFFICIENT-STAKE)
    
    ;; Record the transaction
    (map-set reputation-transactions
      { user: user, transaction-id: transaction-id }
      {
        transaction-type: transaction-type,
        reputation-impact: reputation-impact,
        timestamp: current-time,
        validator: validator,
        stake-amount: stake-amount
      }
    )
    
    ;; Update user reputation
    (map-set user-reputation
      { user: user }
      (merge user-rep {
        reputation-score: new-score,
        transaction-count: (+ (get transaction-count user-rep) u1),
        total-stake: (+ (get total-stake user-rep) stake-amount),
        last-updated: current-time
      })
    )
    
    ;; Update validator stake record
    (update-validator-stake validator stake-amount)
    
    (ok new-score)
  )
)

;; Rate another user
(define-public (rate-user (ratee principal) (rating-value uint) (comment-hash (buff 32)) (rating-id uint) (stake-amount uint))
  (let (
    (rater tx-sender)
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (ratee-rep (unwrap! (map-get? user-reputation { user: ratee }) ERR-NOT-FOUND))
    (rater-rep (unwrap! (map-get? user-reputation { user: rater }) ERR-NOT-FOUND))
    (last-rating (map-get? rating-cooldowns { rater: rater, ratee: ratee }))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (not (is-eq rater ratee)) ERR-INVALID-INPUT)
    (asserts! (and (>= rating-value MIN-RATING-VALUE) (<= rating-value MAX-RATING-VALUE)) ERR-INVALID-INPUT)
    (asserts! (>= stake-amount MIN-STAKE-AMOUNT) ERR-INSUFFICIENT-STAKE)
    (asserts! (get is-active ratee-rep) ERR-NOT-FOUND)
    (asserts! (get is-active rater-rep) ERR-NOT-FOUND)
    
    ;; Check cooldown period
    (match last-rating
      cooldown-data (asserts! (>= stacks-block-height (+ (get last-rating-block cooldown-data) RATING-COOLDOWN-PERIOD)) ERR-COOLDOWN-ACTIVE)
      true
    )
    
    ;; Check if already rated this user with this rating ID
    (asserts! (is-none (map-get? user-ratings { rater: rater, ratee: ratee, rating-id: rating-id })) ERR-ALREADY-RATED)
    
    ;; Record the rating
    (map-set user-ratings
      { rater: rater, ratee: ratee, rating-id: rating-id }
      {
        rating-value: rating-value,
        comment-hash: comment-hash,
        timestamp: current-time,
        stake-amount: stake-amount
      }
    )
    
    ;; Update cooldown
    (map-set rating-cooldowns
      { rater: rater, ratee: ratee }
      { last-rating-block: stacks-block-height }
    )
    
    ;; Update ratee's reputation based on rating
    (let (
      (reputation-change (if (> rating-value u5) 
                          (* (- rating-value u5) (var-get stake-multiplier))
                          (* (- u5 rating-value) (var-get stake-multiplier))))
      (is-positive (> rating-value u5))
    )
      (map-set user-reputation
        { user: ratee }
        (merge ratee-rep {
          reputation-score: (if is-positive
            (if (> (+ (get reputation-score ratee-rep) reputation-change) MAX-REPUTATION-SCORE)
              MAX-REPUTATION-SCORE
              (+ (get reputation-score ratee-rep) reputation-change))
            (if (>= (get reputation-score ratee-rep) reputation-change)
              (- (get reputation-score ratee-rep) reputation-change)
              u0
            )
          ),
          positive-ratings: (if is-positive (+ (get positive-ratings ratee-rep) u1) (get positive-ratings ratee-rep)),
          negative-ratings: (if (not is-positive) (+ (get negative-ratings ratee-rep) u1) (get negative-ratings ratee-rep)),
          last-updated: current-time
        })
      )
    )
    
    (ok true)
  )
)

;; Stake tokens as a validator
(define-public (stake-as-validator (stake-amount uint))
  (let (
    (validator tx-sender)
    (existing-stake (default-to
      { total-staked: u0, locked-stake: u0, successful-validations: u0, failed-validations: u0, last-validation: u0 }
      (map-get? validator-stakes { validator: validator })
    ))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (>= stake-amount MIN-STAKE-AMOUNT) ERR-INSUFFICIENT-STAKE)
    
    (map-set validator-stakes
      { validator: validator }
      (merge existing-stake {
        total-staked: (+ (get total-staked existing-stake) stake-amount)
      })
    )
    
    (ok true)
  )
)

;; Challenge a reputation score
(define-public (challenge-reputation (target principal) (challenge-id uint) (challenge-type (string-ascii 20)) (challenge-stake uint))
  (let (
    (challenger tx-sender)
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (target-rep (unwrap! (map-get? user-reputation { user: target }) ERR-NOT-FOUND))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (not (is-eq challenger target)) ERR-INVALID-INPUT)
    (asserts! (>= challenge-stake (* MIN-STAKE-AMOUNT u10)) ERR-INSUFFICIENT-STAKE)
    (asserts! (is-none (map-get? reputation-challenges { challenger: challenger, target: target, challenge-id: challenge-id })) ERR-ALREADY-EXISTS)
    
    (map-set reputation-challenges
      { challenger: challenger, target: target, challenge-id: challenge-id }
      {
        challenge-type: challenge-type,
        challenge-stake: challenge-stake,
        challenge-timestamp: current-time,
        votes-for: u0,
        votes-against: u0,
        is-resolved: false,
        resolution: none
      }
    )
    
    (ok true)
  )
)

;; Update global settings (owner only)
(define-public (update-global-settings (new-threshold uint) (new-multiplier uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (> new-threshold u0) ERR-INVALID-INPUT)
    (asserts! (> new-multiplier u0) ERR-INVALID-INPUT)
    
    (var-set global-rating-threshold new-threshold)
    (var-set stake-multiplier new-multiplier)
    (ok true)
  )
)

;; read only functions

;; Get user reputation details
(define-read-only (get-user-reputation (user principal))
  (map-get? user-reputation { user: user })
)

;; Get transaction details
(define-read-only (get-transaction-details (user principal) (transaction-id uint))
  (map-get? reputation-transactions { user: user, transaction-id: transaction-id })
)

;; Get rating details
(define-read-only (get-rating (rater principal) (ratee principal) (rating-id uint))
  (map-get? user-ratings { rater: rater, ratee: ratee, rating-id: rating-id })
)

;; Get validator stake information
(define-read-only (get-validator-stake (validator principal))
  (map-get? validator-stakes { validator: validator })
)

;; Get challenge details
(define-read-only (get-challenge (challenger principal) (target principal) (challenge-id uint))
  (map-get? reputation-challenges { challenger: challenger, target: target, challenge-id: challenge-id })
)

;; Check if user can rate another user (cooldown check)
(define-read-only (can-rate-user (rater principal) (ratee principal))
  (match (map-get? rating-cooldowns { rater: rater, ratee: ratee })
    cooldown-data (>= stacks-block-height (+ (get last-rating-block cooldown-data) RATING-COOLDOWN-PERIOD))
    true
  )
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-users: (var-get total-users),
    contract-enabled: (var-get contract-enabled),
    global-rating-threshold: (var-get global-rating-threshold),
    stake-multiplier: (var-get stake-multiplier)
  }
)

;; Calculate reputation tier based on score
(define-read-only (get-reputation-tier (user principal))
  (match (map-get? user-reputation { user: user })
    user-data 
      (let ((score (get reputation-score user-data)))
        (if (>= score u800) "PLATINUM"
        (if (>= score u600) "GOLD"
        (if (>= score u400) "SILVER"
        (if (>= score u200) "BRONZE"
        "NOVICE")))))
    "NOT_FOUND"
  )
)

;; private functions

;; Update validator stake record
(define-private (update-validator-stake (validator principal) (stake-amount uint))
  (let (
    (existing-stake (default-to
      { total-staked: u0, locked-stake: u0, successful-validations: u0, failed-validations: u0, last-validation: u0 }
      (map-get? validator-stakes { validator: validator })
    ))
  )
    (map-set validator-stakes
      { validator: validator }
      (merge existing-stake {
        locked-stake: (+ (get locked-stake existing-stake) stake-amount),
        successful-validations: (+ (get successful-validations existing-stake) u1),
        last-validation: (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1)))
      })
    )
    true
  )
)

