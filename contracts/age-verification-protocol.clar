;; title: age-verification-protocol
;; version: 1.0.0
;; summary: Privacy-preserving age and qualification verification for restricted services
;; description: This contract enables zero-knowledge proof verification of age and qualifications
;;              without revealing actual personal data, ensuring privacy while maintaining compliance.

;; traits
;;

;; token definitions
;;

;; constants
(define-constant ERR-UNAUTHORIZED (err u300))
(define-constant ERR-ALREADY-EXISTS (err u301))
(define-constant ERR-NOT-FOUND (err u302))
(define-constant ERR-INVALID-INPUT (err u303))
(define-constant ERR-VERIFICATION-FAILED (err u304))
(define-constant ERR-INSUFFICIENT-PROOF (err u305))
(define-constant ERR-SERVICE-NOT-AUTHORIZED (err u306))
(define-constant ERR-CREDENTIAL-EXPIRED (err u307))

(define-constant CONTRACT-OWNER tx-sender)
(define-constant MIN-AGE-PROOF-LENGTH u32)
(define-constant MAX-CREDENTIAL-VALIDITY u52560) ;; ~1 year in blocks
(define-constant MIN-VERIFICATION-THRESHOLD u3)
(define-constant PROOF-EXPIRY-BLOCKS u1008) ;; ~1 week in blocks

;; Age verification levels
(define-constant AGE-LEVEL-13 u13)
(define-constant AGE-LEVEL-16 u16)
(define-constant AGE-LEVEL-18 u18)
(define-constant AGE-LEVEL-21 u21)

;; data vars
(define-data-var total-verifications uint u0)
(define-data-var contract-enabled bool true)
(define-data-var global-verification-threshold uint u3)
(define-data-var credential-fee uint u10)

;; data maps
;; Store age verification proofs (cryptographic, not actual age)
(define-map age-verifications
  { user: principal, age-level: uint }
  {
    proof-hash: (buff 64),
    verification-timestamp: uint,
    verifier-count: uint,
    is-verified: bool,
    expiry-block: uint,
    verification-score: uint
  }
)

;; Store qualification credentials
(define-map qualification-credentials
  { user: principal, credential-type: (string-ascii 30) }
  {
    credential-hash: (buff 64),
    issuer: principal,
    issue-date: uint,
    expiry-date: uint,
    verification-level: uint,
    is-active: bool
  }
)

;; Store authorized service providers
(define-map authorized-services
  { service: principal }
  {
    service-name: (string-ascii 50),
    authorized-by: principal,
    authorization-date: uint,
    required-age-level: uint,
    required-credentials: (list 5 (string-ascii 30)),
    is-active: bool
  }
)

;; Store verification requests from services
(define-map verification-requests
  { service: principal, user: principal, request-id: uint }
  {
    requested-age-level: uint,
    requested-credentials: (list 3 (string-ascii 30)),
    request-timestamp: uint,
    verification-result: (optional bool),
    processed-at: (optional uint)
  }
)

;; Store trusted verifiers (KYC providers, government agencies, etc.)
(define-map trusted-verifiers
  { verifier: principal }
  {
    verifier-name: (string-ascii 50),
    authorization-level: uint,
    authorized-by: principal,
    authorization-date: uint,
    successful-verifications: uint,
    total-verifications: uint,
    is-active: bool
  }
)

;; Track verification attempts for audit
(define-map verification-attempts
  { user: principal, verifier: principal, attempt-id: uint }
  {
    verification-type: (string-ascii 20),
    proof-submitted: (buff 64),
    timestamp: uint,
    success: bool,
    confidence-score: uint
  }
)

;; public functions

;; Submit age verification proof
(define-public (submit-age-proof (age-level uint) (proof-hash (buff 64)))
  (let (
    (user tx-sender)
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (existing-proof (map-get? age-verifications { user: user, age-level: age-level }))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (>= (len proof-hash) MIN-AGE-PROOF-LENGTH) ERR-INVALID-INPUT)
    (asserts! (or (is-eq age-level AGE-LEVEL-13) 
                  (is-eq age-level AGE-LEVEL-16)
                  (is-eq age-level AGE-LEVEL-18)
                  (is-eq age-level AGE-LEVEL-21)) ERR-INVALID-INPUT)
    (asserts! (is-none existing-proof) ERR-ALREADY-EXISTS)
    
    (map-set age-verifications
      { user: user, age-level: age-level }
      {
        proof-hash: proof-hash,
        verification-timestamp: current-time,
        verifier-count: u0,
        is-verified: false,
        expiry-block: (+ stacks-block-height PROOF-EXPIRY-BLOCKS),
        verification-score: u0
      }
    )
    
    (var-set total-verifications (+ (var-get total-verifications) u1))
    (ok true)
  )
)

;; Verify age proof by trusted verifier
(define-public (verify-age-proof (user principal) (age-level uint) (provided-proof (buff 64)) (confidence-score uint) (attempt-id uint))
  (let (
    (verifier tx-sender)
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (age-data (unwrap! (map-get? age-verifications { user: user, age-level: age-level }) ERR-NOT-FOUND))
    (verifier-data (unwrap! (map-get? trusted-verifiers { verifier: verifier }) ERR-UNAUTHORIZED))
    (proof-matches (is-eq (get proof-hash age-data) provided-proof))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (get is-active verifier-data) ERR-UNAUTHORIZED)
    (asserts! (< stacks-block-height (get expiry-block age-data)) ERR-CREDENTIAL-EXPIRED)
    (asserts! (>= confidence-score u1) ERR-INVALID-INPUT)
    (asserts! (<= confidence-score u100) ERR-INVALID-INPUT)
    
    ;; Record verification attempt
    (map-set verification-attempts
      { user: user, verifier: verifier, attempt-id: attempt-id }
      {
        verification-type: "AGE_VERIFICATION",
        proof-submitted: provided-proof,
        timestamp: current-time,
        success: proof-matches,
        confidence-score: confidence-score
      }
    )
    
    (if proof-matches
      (begin
        ;; Update age verification data
        (map-set age-verifications
          { user: user, age-level: age-level }
          (merge age-data {
            verifier-count: (+ (get verifier-count age-data) u1),
            is-verified: (>= (+ (get verifier-count age-data) u1) (var-get global-verification-threshold)),
            verification-score: (+ (get verification-score age-data) confidence-score)
          })
        )
        
        ;; Update verifier statistics
        (map-set trusted-verifiers
          { verifier: verifier }
          (merge verifier-data {
            successful-verifications: (+ (get successful-verifications verifier-data) u1),
            total-verifications: (+ (get total-verifications verifier-data) u1)
          })
        )
        
        (ok true)
      )
      (begin
        ;; Update failed verification count
        (map-set trusted-verifiers
          { verifier: verifier }
          (merge verifier-data {
            total-verifications: (+ (get total-verifications verifier-data) u1)
          })
        )
        
        ERR-VERIFICATION-FAILED
      )
    )
  )
)

;; Register a qualification credential
(define-public (register-credential (credential-type (string-ascii 30)) (credential-hash (buff 64)) (expiry-date uint))
  (let (
    (user tx-sender)
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (existing-cred (map-get? qualification-credentials { user: user, credential-type: credential-type }))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (>= (len credential-hash) MIN-AGE-PROOF-LENGTH) ERR-INVALID-INPUT)
    (asserts! (> expiry-date current-time) ERR-INVALID-INPUT)
    (asserts! (is-none existing-cred) ERR-ALREADY-EXISTS)
    
    (map-set qualification-credentials
      { user: user, credential-type: credential-type }
      {
        credential-hash: credential-hash,
        issuer: tx-sender,
        issue-date: current-time,
        expiry-date: expiry-date,
        verification-level: u1,
        is-active: true
      }
    )
    
    (ok true)
  )
)

;; Authorize a service provider
(define-public (authorize-service (service principal) (service-name (string-ascii 50)) (required-age-level uint) (required-credentials (list 5 (string-ascii 30))))
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (is-none (map-get? authorized-services { service: service })) ERR-ALREADY-EXISTS)
    (asserts! (or (is-eq required-age-level AGE-LEVEL-13)
                  (is-eq required-age-level AGE-LEVEL-16)
                  (is-eq required-age-level AGE-LEVEL-18)
                  (is-eq required-age-level AGE-LEVEL-21)) ERR-INVALID-INPUT)
    
    (map-set authorized-services
      { service: service }
      {
        service-name: service-name,
        authorized-by: tx-sender,
        authorization-date: current-time,
        required-age-level: required-age-level,
        required-credentials: required-credentials,
        is-active: true
      }
    )
    
    (ok true)
  )
)

;; Register a trusted verifier
(define-public (register-trusted-verifier (verifier principal) (verifier-name (string-ascii 50)) (authorization-level uint))
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (is-none (map-get? trusted-verifiers { verifier: verifier })) ERR-ALREADY-EXISTS)
    (asserts! (and (>= authorization-level u1) (<= authorization-level u5)) ERR-INVALID-INPUT)
    
    (map-set trusted-verifiers
      { verifier: verifier }
      {
        verifier-name: verifier-name,
        authorization-level: authorization-level,
        authorized-by: tx-sender,
        authorization-date: current-time,
        successful-verifications: u0,
        total-verifications: u0,
        is-active: true
      }
    )
    
    (ok true)
  )
)

;; Request verification from a service
(define-public (request-verification (user principal) (request-id uint) (requested-age-level uint) (requested-credentials (list 3 (string-ascii 30))))
  (let (
    (service tx-sender)
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (service-data (unwrap! (map-get? authorized-services { service: service }) ERR-SERVICE-NOT-AUTHORIZED))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (get is-active service-data) ERR-SERVICE-NOT-AUTHORIZED)
    (asserts! (is-none (map-get? verification-requests { service: service, user: user, request-id: request-id })) ERR-ALREADY-EXISTS)
    
    (map-set verification-requests
      { service: service, user: user, request-id: request-id }
      {
        requested-age-level: requested-age-level,
        requested-credentials: requested-credentials,
        request-timestamp: current-time,
        verification-result: none,
        processed-at: none
      }
    )
    
    (ok true)
  )
)

;; Process verification request
(define-public (process-verification-request (service principal) (user principal) (request-id uint))
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (request-data (unwrap! (map-get? verification-requests { service: service, user: user, request-id: request-id }) ERR-NOT-FOUND))
    (age-verified (is-age-verified user (get requested-age-level request-data)))
    (credentials-verified (are-credentials-verified user (get requested-credentials request-data)))
    (verification-result (and age-verified credentials-verified))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (is-none (get verification-result request-data)) ERR-ALREADY-EXISTS)
    
    (map-set verification-requests
      { service: service, user: user, request-id: request-id }
      (merge request-data {
        verification-result: (some verification-result),
        processed-at: (some current-time)
      })
    )
    
    (ok verification-result)
  )
)

;; Update contract settings (owner only)
(define-public (update-contract-settings (new-threshold uint) (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (>= new-threshold MIN-VERIFICATION-THRESHOLD) ERR-INVALID-INPUT)
    (asserts! (>= new-fee u1) ERR-INVALID-INPUT)
    
    (var-set global-verification-threshold new-threshold)
    (var-set credential-fee new-fee)
    (ok true)
  )
)

;; read only functions

;; Get age verification status
(define-read-only (get-age-verification (user principal) (age-level uint))
  (map-get? age-verifications { user: user, age-level: age-level })
)

;; Get qualification credential
(define-read-only (get-qualification-credential (user principal) (credential-type (string-ascii 30)))
  (map-get? qualification-credentials { user: user, credential-type: credential-type })
)

;; Get authorized service details
(define-read-only (get-authorized-service (service principal))
  (map-get? authorized-services { service: service })
)

;; Get verification request details
(define-read-only (get-verification-request (service principal) (user principal) (request-id uint))
  (map-get? verification-requests { service: service, user: user, request-id: request-id })
)

;; Get trusted verifier details
(define-read-only (get-trusted-verifier (verifier principal))
  (map-get? trusted-verifiers { verifier: verifier })
)

;; Get verification attempt details
(define-read-only (get-verification-attempt (user principal) (verifier principal) (attempt-id uint))
  (map-get? verification-attempts { user: user, verifier: verifier, attempt-id: attempt-id })
)

;; Check if user meets age requirement
(define-read-only (is-age-verified (user principal) (required-age-level uint))
  (match (map-get? age-verifications { user: user, age-level: required-age-level })
    age-data (and (get is-verified age-data) (< stacks-block-height (get expiry-block age-data)))
    false
  )
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-verifications: (var-get total-verifications),
    contract-enabled: (var-get contract-enabled),
    global-verification-threshold: (var-get global-verification-threshold),
    credential-fee: (var-get credential-fee)
  }
)

;; private functions

;; Check if user has required credentials
(define-private (are-credentials-verified (user principal) (required-credentials (list 3 (string-ascii 30))))
  (let (
    (cred1 (element-at required-credentials u0))
    (cred2 (element-at required-credentials u1))
    (cred3 (element-at required-credentials u2))
  )
    (and 
      (match cred1
        credential (is-credential-valid user credential)
        true
      )
      (match cred2
        credential (is-credential-valid user credential)
        true
      )
      (match cred3
        credential (is-credential-valid user credential)
        true
      )
    )
  )
)

;; Check if specific credential is valid
(define-private (is-credential-valid (user principal) (credential-type (string-ascii 30)))
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (match (map-get? qualification-credentials { user: user, credential-type: credential-type })
      cred-data (and (get is-active cred-data) (> (get expiry-date cred-data) current-time))
      false
    )
  )
)

