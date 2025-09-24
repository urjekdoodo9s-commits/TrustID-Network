;; title: identity-validation-rewards
;; version: 1.0.0
;; summary: Token incentives for identity validators and maintaining accurate personal credentials
;; description: This contract manages a reward system that incentivizes identity validators,
;;              credential maintenance, and quality assurance through economic incentives.

;; traits
;;

;; token definitions
;;

;; constants
(define-constant ERR-UNAUTHORIZED (err u400))
(define-constant ERR-ALREADY-EXISTS (err u401))
(define-constant ERR-NOT-FOUND (err u402))
(define-constant ERR-INVALID-INPUT (err u403))
(define-constant ERR-INSUFFICIENT-BALANCE (err u404))
(define-constant ERR-REWARD-NOT-AVAILABLE (err u405))
(define-constant ERR-CLAIMING-TOO-EARLY (err u406))
(define-constant ERR-INVALID-VALIDATOR (err u407))

(define-constant CONTRACT-OWNER tx-sender)
(define-constant REWARD-TOKEN-SYMBOL "TRUST")
(define-constant REWARD-TOKEN-NAME "TrustID Reward Token")
(define-constant BASE-VALIDATION-REWARD u100)
(define-constant QUALITY-BONUS-MULTIPLIER u2)
(define-constant MIN-STAKE-FOR-VALIDATION u500)
(define-constant REWARD-CLAIMING_COOLDOWN u144) ;; ~1 day in blocks
(define-constant MAX-REWARD-PER_CLAIM u1000)
(define-constant VALIDATOR-TIER-THRESHOLD u1000)

;; data vars
(define-data-var total-supply uint u0)
(define-data-var total-rewards-distributed uint u0)
(define-data-var contract-enabled bool true)
(define-data-var reward-pool-balance uint u0)
(define-data-var base-reward-rate uint BASE-VALIDATION-REWARD)
(define-data-var minimum-validation-stake uint MIN-STAKE-FOR-VALIDATION)

;; data maps
;; Store token balances for users
(define-map token-balances
  { user: principal }
  {
    balance: uint,
    locked-balance: uint,
    last-claim-block: uint,
    total-earned: uint
  }
)

;; Store validator performance and rewards
(define-map validator-profiles
  { validator: principal }
  {
    total-validations: uint,
    successful-validations: uint,
    quality-score: uint,
    staked-amount: uint,
    pending-rewards: uint,
    tier-level: uint,
    registration-block: uint,
    is-active: bool
  }
)

;; Store validation rewards for specific actions
(define-map validation-rewards
  { validator: principal, validation-id: uint }
  {
    validation-type: (string-ascii 20),
    base-reward: uint,
    quality-bonus: uint,
    timestamp: uint,
    user-validated: principal,
    is-claimed: bool
  }
)

;; Store credential maintenance rewards
(define-map credential-rewards
  { user: principal, maintenance-id: uint }
  {
    maintenance-type: (string-ascii 20),
    reward-amount: uint,
    timestamp: uint,
    expiry-block: uint,
    is-claimed: bool
  }
)

;; Store staking records for validators
(define-map validator-stakes
  { validator: principal }
  {
    total-staked: uint,
    stake-timestamp: uint,
    lockup-period: uint,
    auto-compound: bool,
    earned-rewards: uint
  }
)

;; Store reward distribution events
(define-map reward-distributions
  { distribution-id: uint }
  {
    distribution-type: (string-ascii 20),
    total-amount: uint,
    recipients-count: uint,
    timestamp: uint,
    initiator: principal
  }
)

;; Store governance voting power based on token holdings
(define-map governance-power
  { user: principal }
  {
    voting-power: uint,
    delegated-to: (optional principal),
    last-vote-block: uint
  }
)

;; public functions

;; Initialize token balance for a user
(define-public (initialize-user-balance)
  (let (
    (user tx-sender)
    (existing-balance (map-get? token-balances { user: user }))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (is-none existing-balance) ERR-ALREADY-EXISTS)
    
    (map-set token-balances
      { user: user }
      {
        balance: u0,
        locked-balance: u0,
        last-claim-block: u0,
        total-earned: u0
      }
    )
    
    (ok true)
  )
)

;; Register as a validator
(define-public (register-validator (initial-stake uint))
  (let (
    (validator tx-sender)
    (existing-validator (map-get? validator-profiles { validator: validator }))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (>= initial-stake (var-get minimum-validation-stake)) ERR-INSUFFICIENT-BALANCE)
    (asserts! (is-none existing-validator) ERR-ALREADY-EXISTS)
    
    ;; Initialize user balance if needed
    (match (map-get? token-balances { user: validator })
      existing-balance true
      (try! (initialize-user-balance))
    )
    
    ;; Register validator profile
    (map-set validator-profiles
      { validator: validator }
      {
        total-validations: u0,
        successful-validations: u0,
        quality-score: u100, ;; Starting score
        staked-amount: initial-stake,
        pending-rewards: u0,
        tier-level: u1,
        registration-block: stacks-block-height,
        is-active: true
      }
    )
    
    ;; Record stake
    (map-set validator-stakes
      { validator: validator }
      {
        total-staked: initial-stake,
        stake-timestamp: (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))),
        lockup-period: u1008, ;; ~1 week default
        auto-compound: false,
        earned-rewards: u0
      }
    )
    
    ;; Lock staked tokens
    (let (
      (user-balance (unwrap-panic (map-get? token-balances { user: validator })))
    )
      (map-set token-balances
        { user: validator }
        (merge user-balance {
          locked-balance: (+ (get locked-balance user-balance) initial-stake)
        })
      )
    )
    
    (ok true)
  )
)

;; Record a validation and calculate rewards
(define-public (record-validation (user-validated principal) (validation-id uint) (validation-type (string-ascii 20)) (quality-score uint))
  (let (
    (validator tx-sender)
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (validator-profile (unwrap! (map-get? validator-profiles { validator: validator }) ERR-INVALID-VALIDATOR))
    (base-reward (var-get base-reward-rate))
    (quality-bonus (if (> quality-score u80) 
                    (* base-reward QUALITY-BONUS-MULTIPLIER) 
                    u0))
    (total-reward (+ base-reward quality-bonus))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (get is-active validator-profile) ERR-INVALID-VALIDATOR)
    (asserts! (and (>= quality-score u1) (<= quality-score u100)) ERR-INVALID-INPUT)
    (asserts! (is-none (map-get? validation-rewards { validator: validator, validation-id: validation-id })) ERR-ALREADY-EXISTS)
    
    ;; Record the validation reward
    (map-set validation-rewards
      { validator: validator, validation-id: validation-id }
      {
        validation-type: validation-type,
        base-reward: base-reward,
        quality-bonus: quality-bonus,
        timestamp: current-time,
        user-validated: user-validated,
        is-claimed: false
      }
    )
    
    ;; Update validator profile
    (let (
      (new-total-validations (+ (get total-validations validator-profile) u1))
      (new-successful-validations (+ (get successful-validations validator-profile) u1))
      (new-quality-score (/ (+ (* (get quality-score validator-profile) (get total-validations validator-profile)) quality-score) new-total-validations))
      (new-tier-level (if (>= new-successful-validations VALIDATOR-TIER-THRESHOLD) u3
                      (if (>= new-successful-validations (/ VALIDATOR-TIER-THRESHOLD u2)) u2 u1)))
    )
      (map-set validator-profiles
        { validator: validator }
        (merge validator-profile {
          total-validations: new-total-validations,
          successful-validations: new-successful-validations,
          quality-score: new-quality-score,
          pending-rewards: (+ (get pending-rewards validator-profile) total-reward),
          tier-level: new-tier-level
        })
      )
    )
    
    ;; Update reward pool
    (var-set reward-pool-balance (+ (var-get reward-pool-balance) total-reward))
    
    (ok total-reward)
  )
)

;; Claim validation rewards
(define-public (claim-validation-rewards (validation-ids (list 10 uint)))
  (let (
    (validator tx-sender)
    (user-balance (unwrap! (map-get? token-balances { user: validator }) ERR-NOT-FOUND))
    (validator-profile (unwrap! (map-get? validator-profiles { validator: validator }) ERR-INVALID-VALIDATOR))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (get is-active validator-profile) ERR-INVALID-VALIDATOR)
    (asserts! (>= stacks-block-height (+ (get last-claim-block user-balance) REWARD-CLAIMING_COOLDOWN)) ERR-CLAIMING-TOO-EARLY)
    
    (let (
      (total-claimable (fold claim-single-reward validation-ids u0))
    )
      (asserts! (> total-claimable u0) ERR-REWARD-NOT-AVAILABLE)
      (asserts! (<= total-claimable MAX-REWARD-PER_CLAIM) ERR-INVALID-INPUT)
      
      ;; Update user balance
      (map-set token-balances
        { user: validator }
        (merge user-balance {
          balance: (+ (get balance user-balance) total-claimable),
          last-claim-block: stacks-block-height,
          total-earned: (+ (get total-earned user-balance) total-claimable)
        })
      )
      
      ;; Update validator profile
      (map-set validator-profiles
        { validator: validator }
        (merge validator-profile {
          pending-rewards: (- (get pending-rewards validator-profile) total-claimable)
        })
      )
      
      ;; Update total supply and rewards distributed
      (var-set total-supply (+ (var-get total-supply) total-claimable))
      (var-set total-rewards-distributed (+ (var-get total-rewards-distributed) total-claimable))
      (var-set reward-pool-balance (- (var-get reward-pool-balance) total-claimable))
      
      (ok total-claimable)
    )
  )
)

;; Record credential maintenance reward
(define-public (record-credential-maintenance (maintenance-id uint) (maintenance-type (string-ascii 20)) (reward-amount uint))
  (let (
    (user tx-sender)
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (> reward-amount u0) ERR-INVALID-INPUT)
    (asserts! (<= reward-amount u200) ERR-INVALID-INPUT) ;; Max maintenance reward
    (asserts! (is-none (map-get? credential-rewards { user: user, maintenance-id: maintenance-id })) ERR-ALREADY-EXISTS)
    
    (map-set credential-rewards
      { user: user, maintenance-id: maintenance-id }
      {
        maintenance-type: maintenance-type,
        reward-amount: reward-amount,
        timestamp: current-time,
        expiry-block: (+ stacks-block-height u1008), ;; 1 week to claim
        is-claimed: false
      }
    )
    
    (ok true)
  )
)

;; Claim credential maintenance rewards
(define-public (claim-credential-rewards (maintenance-ids (list 5 uint)))
  (let (
    (user tx-sender)
    (user-balance (unwrap! (map-get? token-balances { user: user }) ERR-NOT-FOUND))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    
    (let (
      (total-claimable (fold claim-single-maintenance-reward maintenance-ids u0))
    )
      (asserts! (> total-claimable u0) ERR-REWARD-NOT-AVAILABLE)
      
      ;; Update user balance
      (map-set token-balances
        { user: user }
        (merge user-balance {
          balance: (+ (get balance user-balance) total-claimable),
          total-earned: (+ (get total-earned user-balance) total-claimable)
        })
      )
      
      ;; Update totals
      (var-set total-supply (+ (var-get total-supply) total-claimable))
      (var-set total-rewards-distributed (+ (var-get total-rewards-distributed) total-claimable))
      
      (ok total-claimable)
    )
  )
)

;; Stake additional tokens to increase validation power
(define-public (stake-tokens (stake-amount uint))
  (let (
    (validator tx-sender)
    (user-balance (unwrap! (map-get? token-balances { user: validator }) ERR-NOT-FOUND))
    (validator-profile (unwrap! (map-get? validator-profiles { validator: validator }) ERR-INVALID-VALIDATOR))
    (existing-stake (unwrap! (map-get? validator-stakes { validator: validator }) ERR-NOT-FOUND))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (> stake-amount u0) ERR-INVALID-INPUT)
    (asserts! (>= (get balance user-balance) stake-amount) ERR-INSUFFICIENT-BALANCE)
    (asserts! (get is-active validator-profile) ERR-INVALID-VALIDATOR)
    
    ;; Update balances
    (map-set token-balances
      { user: validator }
      (merge user-balance {
        balance: (- (get balance user-balance) stake-amount),
        locked-balance: (+ (get locked-balance user-balance) stake-amount)
      })
    )
    
    ;; Update validator profile
    (map-set validator-profiles
      { validator: validator }
      (merge validator-profile {
        staked-amount: (+ (get staked-amount validator-profile) stake-amount)
      })
    )
    
    ;; Update stake record
    (map-set validator-stakes
      { validator: validator }
      (merge existing-stake {
        total-staked: (+ (get total-staked existing-stake) stake-amount)
      })
    )
    
    (ok true)
  )
)

;; Update reward settings (owner only)
(define-public (update-reward-settings (new-base-rate uint) (new-min-stake uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (> new-base-rate u0) ERR-INVALID-INPUT)
    (asserts! (> new-min-stake u0) ERR-INVALID-INPUT)
    
    (var-set base-reward-rate new-base-rate)
    (var-set minimum-validation-stake new-min-stake)
    (ok true)
  )
)

;; read only functions

;; Get token balance
(define-read-only (get-balance (user principal))
  (map-get? token-balances { user: user })
)

;; Get validator profile
(define-read-only (get-validator-profile (validator principal))
  (map-get? validator-profiles { validator: validator })
)

;; Get validation reward details
(define-read-only (get-validation-reward (validator principal) (validation-id uint))
  (map-get? validation-rewards { validator: validator, validation-id: validation-id })
)

;; Get credential maintenance reward
(define-read-only (get-credential-reward (user principal) (maintenance-id uint))
  (map-get? credential-rewards { user: user, maintenance-id: maintenance-id })
)

;; Get validator stake information
(define-read-only (get-validator-stake (validator principal))
  (map-get? validator-stakes { validator: validator })
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-supply: (var-get total-supply),
    total-rewards-distributed: (var-get total-rewards-distributed),
    reward-pool-balance: (var-get reward-pool-balance),
    base-reward-rate: (var-get base-reward-rate),
    minimum-validation-stake: (var-get minimum-validation-stake),
    contract-enabled: (var-get contract-enabled)
  }
)

;; Calculate pending rewards for validator
(define-read-only (get-pending-rewards (validator principal))
  (match (map-get? validator-profiles { validator: validator })
    profile (get pending-rewards profile)
    u0
  )
)

;; Get governance voting power
(define-read-only (get-voting-power (user principal))
  (let (
    (balance-data (unwrap! (map-get? token-balances { user: user }) (err u0)))
    (total-balance (+ (get balance balance-data) (get locked-balance balance-data)))
  )
    (ok total-balance)
  )
)

;; private functions

;; Helper function to claim a single validation reward
(define-private (claim-single-reward (validation-id uint) (accumulated-reward uint))
  (let (
    (validator tx-sender)
    (reward-data (map-get? validation-rewards { validator: validator, validation-id: validation-id }))
  )
    (match reward-data
      reward-info
        (if (get is-claimed reward-info)
          accumulated-reward
          (begin
            ;; Mark as claimed
            (map-set validation-rewards
              { validator: validator, validation-id: validation-id }
              (merge reward-info { is-claimed: true })
            )
            ;; Add to accumulated reward
            (+ accumulated-reward (+ (get base-reward reward-info) (get quality-bonus reward-info)))
          )
        )
      accumulated-reward
    )
  )
)

;; Helper function to claim a single maintenance reward
(define-private (claim-single-maintenance-reward (maintenance-id uint) (accumulated-reward uint))
  (let (
    (user tx-sender)
    (reward-data (map-get? credential-rewards { user: user, maintenance-id: maintenance-id }))
  )
    (match reward-data
      reward-info
        (if (or (get is-claimed reward-info) (>= stacks-block-height (get expiry-block reward-info)))
          accumulated-reward
          (begin
            ;; Mark as claimed
            (map-set credential-rewards
              { user: user, maintenance-id: maintenance-id }
              (merge reward-info { is-claimed: true })
            )
            ;; Add to accumulated reward
            (+ accumulated-reward (get reward-amount reward-info))
          )
        )
      accumulated-reward
    )
  )
)

