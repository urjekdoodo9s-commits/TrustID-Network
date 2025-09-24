;; title: biometric-identity-vault
;; version: 1.0.0
;; summary: Secure storage of biometric hashes for identity verification
;; description: This contract provides secure storage of biometric data as cryptographic hashes,
;;              enabling privacy-preserving identity verification without exposing raw biometric data.

;; traits
;;

;; token definitions
;;

;; constants
(define-constant ERR-UNAUTHORIZED (err u100))
(define-constant ERR-ALREADY-EXISTS (err u101))
(define-constant ERR-NOT-FOUND (err u102))
(define-constant ERR-INVALID-INPUT (err u103))
(define-constant ERR-VERIFICATION-FAILED (err u104))

(define-constant CONTRACT-OWNER tx-sender)
(define-constant MAX-BIOMETRIC-MODALITIES u5)
(define-constant MIN-HASH-LENGTH u32)
(define-constant MAX-HASH-LENGTH u64)

;; data vars
(define-data-var total-identities uint u0)
(define-data-var contract-enabled bool true)
(define-data-var verification-threshold uint u3)

;; data maps
;; Store biometric hashes for each user and modality type
(define-map biometric-hashes
  { user: principal, modality: (string-ascii 20) }
  { 
    hash: (buff 64),
    timestamp: uint,
    verification-count: uint,
    is-active: bool
  }
)

;; Store user identity metadata
(define-map user-identities
  { user: principal }
  {
    registered-at: uint,
    total-modalities: uint,
    verification-score: uint,
    last-updated: uint,
    is-verified: bool
  }
)

;; Store verification attempts
(define-map verification-attempts
  { user: principal, modality: (string-ascii 20), attempt-id: uint }
  {
    timestamp: uint,
    success: bool,
    verifier: principal
  }
)

;; Track authorized verifiers
(define-map authorized-verifiers
  { verifier: principal }
  {
    authorized-by: principal,
    authorized-at: uint,
    is-active: bool
  }
)

;; public functions

;; Register a new biometric hash for a user
(define-public (register-biometric-hash (modality (string-ascii 20)) (hash (buff 64)))
  (let (
    (user tx-sender)
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (existing-hash (map-get? biometric-hashes { user: user, modality: modality }))
    (user-identity (default-to 
      { registered-at: current-time, total-modalities: u0, verification-score: u0, last-updated: current-time, is-verified: false }
      (map-get? user-identities { user: user })
    ))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (>= (len hash) MIN-HASH-LENGTH) ERR-INVALID-INPUT)
    (asserts! (<= (len hash) MAX-HASH-LENGTH) ERR-INVALID-INPUT)
    (asserts! (is-none existing-hash) ERR-ALREADY-EXISTS)
    (asserts! (< (get total-modalities user-identity) MAX-BIOMETRIC-MODALITIES) ERR-INVALID-INPUT)
    
    ;; Store the biometric hash
    (map-set biometric-hashes 
      { user: user, modality: modality }
      {
        hash: hash,
        timestamp: current-time,
        verification-count: u0,
        is-active: true
      }
    )
    
    ;; Update user identity
    (map-set user-identities 
      { user: user }
      (merge user-identity {
        total-modalities: (+ (get total-modalities user-identity) u1),
        last-updated: current-time
      })
    )
    
    ;; Update total identities counter if this is a new user
    (if (is-eq (get total-modalities user-identity) u0)
      (var-set total-identities (+ (var-get total-identities) u1))
      true
    )
    
    (ok true)
  )
)

;; Verify a biometric hash
(define-public (verify-biometric (user principal) (modality (string-ascii 20)) (provided-hash (buff 64)) (attempt-id uint))
  (let (
    (stored-data (unwrap! (map-get? biometric-hashes { user: user, modality: modality }) ERR-NOT-FOUND))
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (is-match (is-eq (get hash stored-data) provided-hash))
    (user-identity (unwrap! (map-get? user-identities { user: user }) ERR-NOT-FOUND))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (get is-active stored-data) ERR-NOT-FOUND)
    (asserts! (>= (len provided-hash) MIN-HASH-LENGTH) ERR-INVALID-INPUT)
    
    ;; Record verification attempt
    (map-set verification-attempts
      { user: user, modality: modality, attempt-id: attempt-id }
      {
        timestamp: current-time,
        success: is-match,
        verifier: tx-sender
      }
    )
    
    (if is-match
      (begin
        ;; Update successful verification count
        (map-set biometric-hashes
          { user: user, modality: modality }
          (merge stored-data {
            verification-count: (+ (get verification-count stored-data) u1)
          })
        )
        
        ;; Update user verification score
        (map-set user-identities
          { user: user }
          (merge user-identity {
            verification-score: (+ (get verification-score user-identity) u10),
            last-updated: current-time,
            is-verified: (>= (+ (get verification-score user-identity) u10) (var-get verification-threshold))
          })
        )
        
        (ok true)
      )
      ERR-VERIFICATION-FAILED
    )
  )
)

;; Authorize a new verifier (only contract owner)
(define-public (authorize-verifier (verifier principal))
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (is-none (map-get? authorized-verifiers { verifier: verifier })) ERR-ALREADY-EXISTS)
    
    (map-set authorized-verifiers
      { verifier: verifier }
      {
        authorized-by: tx-sender,
        authorized-at: current-time,
        is-active: true
      }
    )
    
    (ok true)
  )
)

;; Deactivate a biometric hash
(define-public (deactivate-biometric (modality (string-ascii 20)))
  (let (
    (user tx-sender)
    (existing-hash (unwrap! (map-get? biometric-hashes { user: user, modality: modality }) ERR-NOT-FOUND))
  )
    (asserts! (var-get contract-enabled) ERR-UNAUTHORIZED)
    (asserts! (get is-active existing-hash) ERR-NOT-FOUND)
    
    (map-set biometric-hashes
      { user: user, modality: modality }
      (merge existing-hash { is-active: false })
    )
    
    (ok true)
  )
)

;; Update verification threshold (only contract owner)
(define-public (update-verification-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (> new-threshold u0) ERR-INVALID-INPUT)
    (asserts! (< new-threshold u1000) ERR-INVALID-INPUT)
    
    (var-set verification-threshold new-threshold)
    (ok true)
  )
)

;; Toggle contract enabled state (only contract owner)
(define-public (toggle-contract-state)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (var-set contract-enabled (not (var-get contract-enabled)))
    (ok (var-get contract-enabled))
  )
)

;; read only functions

;; Get user identity information
(define-read-only (get-user-identity (user principal))
  (map-get? user-identities { user: user })
)

;; Get biometric hash metadata (not the actual hash)
(define-read-only (get-biometric-metadata (user principal) (modality (string-ascii 20)))
  (match (map-get? biometric-hashes { user: user, modality: modality })
    hash-data (some {
      timestamp: (get timestamp hash-data),
      verification-count: (get verification-count hash-data),
      is-active: (get is-active hash-data)
    })
    none
  )
)

;; Get verification attempt details
(define-read-only (get-verification-attempt (user principal) (modality (string-ascii 20)) (attempt-id uint))
  (map-get? verification-attempts { user: user, modality: modality, attempt-id: attempt-id })
)

;; Check if verifier is authorized
(define-read-only (is-authorized-verifier (verifier principal))
  (match (map-get? authorized-verifiers { verifier: verifier })
    verifier-data (get is-active verifier-data)
    false
  )
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-identities: (var-get total-identities),
    contract-enabled: (var-get contract-enabled),
    verification-threshold: (var-get verification-threshold),
    contract-owner: CONTRACT-OWNER
  }
)

;; Check if user meets verification threshold
(define-read-only (is-user-verified (user principal))
  (match (map-get? user-identities { user: user })
    identity-data (get is-verified identity-data)
    false
  )
)

;; private functions
;;

