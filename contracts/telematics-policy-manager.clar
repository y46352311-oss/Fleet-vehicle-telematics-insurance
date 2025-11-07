;; title: telematics-policy-manager
;; version: 1.0.0
;; summary: Usage-based insurance from verified telematics data
;; description: Records vehicle telematics data, calculates dynamic premiums,
;;              automates claims processing, and manages fleet-wide analytics

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-params (err u103))
(define-constant err-policy-inactive (err u104))
(define-constant err-insufficient-funds (err u105))
(define-constant err-claim-already-processed (err u106))

;; Safety score thresholds
(define-constant safety-score-excellent u90)
(define-constant safety-score-good u75)
(define-constant safety-score-fair u60)

;; data vars
(define-data-var vehicle-id-nonce uint u0)
(define-data-var telematics-record-nonce uint u0)
(define-data-var claim-id-nonce uint u0)
(define-data-var base-premium-rate uint u1000000) ;; 1 STX in micro-STX

;; data maps
(define-map vehicles
  uint
  {
    vin: (string-ascii 64),
    device-id: (string-ascii 64),
    fleet-operator: principal,
    registration-block: uint,
    policy-active: bool,
    current-premium: uint,
    safety-score: uint,
    total-miles: uint,
    total-claims: uint
  }
)

(define-map telematics-records
  uint
  {
    vehicle-id: uint,
    record-block: uint,
    average-speed: uint,
    harsh-braking-events: uint,
    harsh-acceleration-events: uint,
    miles-driven: uint,
    minutes-driven: uint,
    data-provider: principal
  }
)

(define-map claims
  uint
  {
    vehicle-id: uint,
    claim-amount: uint,
    claim-block: uint,
    description: (string-ascii 512),
    telematics-hash: (string-ascii 64),
    claimant: principal,
    processed: bool,
    approved: bool,
    payout-amount: uint
  }
)

(define-map vehicle-telematics-ids
  uint
  (list 500 uint)
)

(define-map vehicle-claim-ids
  uint
  (list 50 uint)
)

(define-map fleet-vehicles
  principal
  (list 1000 uint)
)

(define-map authorized-data-providers principal bool)
(define-map authorized-adjusters principal bool)

;; Authorization functions
(define-public (add-authorized-provider (provider principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-data-providers provider true))
  )
)

(define-public (add-authorized-adjuster (adjuster principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-adjusters adjuster true))
  )
)

;; Vehicle registration
(define-public (register-vehicle
  (vin (string-ascii 64))
  (device-id (string-ascii 64))
  (initial-premium uint)
  )
  (let
    (
      (new-id (+ (var-get vehicle-id-nonce) u1))
      (fleet-vehicles-list (default-to (list) (map-get? fleet-vehicles tx-sender)))
    )
    (asserts! (> (len vin) u0) err-invalid-params)
    (asserts! (> (len device-id) u0) err-invalid-params)
    (asserts! (> initial-premium u0) err-invalid-params)
    
    (map-set vehicles new-id {
      vin: vin,
      device-id: device-id,
      fleet-operator: tx-sender,
      registration-block: stacks-block-height,
      policy-active: true,
      current-premium: initial-premium,
      safety-score: u100,
      total-miles: u0,
      total-claims: u0
    })
    
    (map-set vehicle-telematics-ids new-id (list))
    (map-set vehicle-claim-ids new-id (list))
    (map-set fleet-vehicles tx-sender
      (unwrap! (as-max-len? (append fleet-vehicles-list new-id) u1000) err-invalid-params)
    )
    
    (var-set vehicle-id-nonce new-id)
    (ok new-id)
  )
)

;; Record telematics data
(define-public (record-telematics
  (vehicle-id uint)
  (average-speed uint)
  (harsh-braking-events uint)
  (harsh-acceleration-events uint)
  (miles-driven uint)
  (minutes-driven uint)
  )
  (let
    (
      (vehicle (unwrap! (map-get? vehicles vehicle-id) err-not-found))
      (is-authorized (default-to false (map-get? authorized-data-providers tx-sender)))
      (new-record-id (+ (var-get telematics-record-nonce) u1))
      (current-telematics-ids (default-to (list) (map-get? vehicle-telematics-ids vehicle-id)))
      (new-total-miles (+ (get total-miles vehicle) miles-driven))
      (new-safety-score (calculate-safety-score average-speed harsh-braking-events harsh-acceleration-events))
    )
    (asserts! (or is-authorized (is-eq tx-sender (get fleet-operator vehicle))) err-unauthorized)
    (asserts! (get policy-active vehicle) err-policy-inactive)
    (asserts! (< average-speed u200) err-invalid-params)
    (asserts! (> minutes-driven u0) err-invalid-params)
    
    (map-set telematics-records new-record-id {
      vehicle-id: vehicle-id,
      record-block: stacks-block-height,
      average-speed: average-speed,
      harsh-braking-events: harsh-braking-events,
      harsh-acceleration-events: harsh-acceleration-events,
      miles-driven: miles-driven,
      minutes-driven: minutes-driven,
      data-provider: tx-sender
    })
    
    (map-set vehicles vehicle-id
      (merge vehicle {
        total-miles: new-total-miles,
        safety-score: new-safety-score
      })
    )
    
    (map-set vehicle-telematics-ids vehicle-id
      (unwrap! (as-max-len? (append current-telematics-ids new-record-id) u500) err-invalid-params)
    )
    
    (var-set telematics-record-nonce new-record-id)
    (ok new-record-id)
  )
)

;; File insurance claim
(define-public (file-claim
  (vehicle-id uint)
  (claim-amount uint)
  (description (string-ascii 512))
  (telematics-hash (string-ascii 64))
  )
  (let
    (
      (vehicle (unwrap! (map-get? vehicles vehicle-id) err-not-found))
      (new-claim-id (+ (var-get claim-id-nonce) u1))
      (current-claim-ids (default-to (list) (map-get? vehicle-claim-ids vehicle-id)))
    )
    (asserts! (is-eq tx-sender (get fleet-operator vehicle)) err-unauthorized)
    (asserts! (get policy-active vehicle) err-policy-inactive)
    (asserts! (> claim-amount u0) err-invalid-params)
    (asserts! (> (len description) u0) err-invalid-params)
    
    (map-set claims new-claim-id {
      vehicle-id: vehicle-id,
      claim-amount: claim-amount,
      claim-block: stacks-block-height,
      description: description,
      telematics-hash: telematics-hash,
      claimant: tx-sender,
      processed: false,
      approved: false,
      payout-amount: u0
    })
    
    (map-set vehicle-claim-ids vehicle-id
      (unwrap! (as-max-len? (append current-claim-ids new-claim-id) u50) err-invalid-params)
    )
    
    (var-set claim-id-nonce new-claim-id)
    (ok new-claim-id)
  )
)

;; Process claim
(define-public (process-claim
  (claim-id uint)
  (approved bool)
  (payout-amount uint)
  )
  (let
    (
      (claim (unwrap! (map-get? claims claim-id) err-not-found))
      (vehicle (unwrap! (map-get? vehicles (get vehicle-id claim)) err-not-found))
      (is-authorized (default-to false (map-get? authorized-adjusters tx-sender)))
    )
    (asserts! (or is-authorized (is-eq tx-sender contract-owner)) err-unauthorized)
    (asserts! (not (get processed claim)) err-claim-already-processed)
    (asserts! (<= payout-amount (get claim-amount claim)) err-invalid-params)
    
    (map-set claims claim-id
      (merge claim {
        processed: true,
        approved: approved,
        payout-amount: payout-amount
      })
    )
    
    (map-set vehicles (get vehicle-id claim)
      (merge vehicle {
        total-claims: (+ (get total-claims vehicle) u1)
      })
    )
    
    (ok true)
  )
)

;; Adjust premium
(define-public (adjust-premium
  (vehicle-id uint)
  (new-premium uint)
  )
  (let
    (
      (vehicle (unwrap! (map-get? vehicles vehicle-id) err-not-found))
    )
    (asserts! (or (is-eq tx-sender contract-owner) (is-eq tx-sender (get fleet-operator vehicle))) err-unauthorized)
    (asserts! (> new-premium u0) err-invalid-params)
    
    (map-set vehicles vehicle-id
      (merge vehicle { current-premium: new-premium })
    )
    (ok true)
  )
)

;; Deactivate policy
(define-public (deactivate-policy (vehicle-id uint))
  (let
    (
      (vehicle (unwrap! (map-get? vehicles vehicle-id) err-not-found))
    )
    (asserts! (or (is-eq tx-sender contract-owner) (is-eq tx-sender (get fleet-operator vehicle))) err-unauthorized)
    (map-set vehicles vehicle-id (merge vehicle { policy-active: false }))
    (ok true)
  )
)

;; Reactivate policy
(define-public (reactivate-policy (vehicle-id uint))
  (let
    (
      (vehicle (unwrap! (map-get? vehicles vehicle-id) err-not-found))
    )
    (asserts! (or (is-eq tx-sender contract-owner) (is-eq tx-sender (get fleet-operator vehicle))) err-unauthorized)
    (map-set vehicles vehicle-id (merge vehicle { policy-active: true }))
    (ok true)
  )
)

;; Update base premium rate
(define-public (update-base-premium-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> new-rate u0) err-invalid-params)
    (var-set base-premium-rate new-rate)
    (ok true)
  )
)

;; read only functions
(define-read-only (get-vehicle (vehicle-id uint))
  (ok (map-get? vehicles vehicle-id))
)

(define-read-only (get-telematics-record (record-id uint))
  (ok (map-get? telematics-records record-id))
)

(define-read-only (get-claim (claim-id uint))
  (ok (map-get? claims claim-id))
)

(define-read-only (get-vehicle-telematics-ids (vehicle-id uint))
  (ok (map-get? vehicle-telematics-ids vehicle-id))
)

(define-read-only (get-vehicle-claim-ids (vehicle-id uint))
  (ok (map-get? vehicle-claim-ids vehicle-id))
)

(define-read-only (get-fleet-vehicles (operator principal))
  (ok (map-get? fleet-vehicles operator))
)

(define-read-only (get-total-vehicles)
  (ok (var-get vehicle-id-nonce))
)

(define-read-only (get-base-premium-rate)
  (ok (var-get base-premium-rate))
)

(define-read-only (is-authorized-provider (address principal))
  (ok (default-to false (map-get? authorized-data-providers address)))
)

(define-read-only (is-authorized-adjuster (address principal))
  (ok (default-to false (map-get? authorized-adjusters address)))
)

(define-read-only (calculate-recommended-premium (vehicle-id uint))
  (let
    (
      (vehicle (unwrap! (map-get? vehicles vehicle-id) err-not-found))
      (safety-score (get safety-score vehicle))
      (base-rate (var-get base-premium-rate))
      (multiplier (if (>= safety-score safety-score-excellent)
                     u75  ;; 25% discount
                     (if (>= safety-score safety-score-good)
                        u85  ;; 15% discount
                        (if (>= safety-score safety-score-fair)
                           u95  ;; 5% discount
                           u110)))) ;; 10% increase
    )
    (ok (/ (* base-rate multiplier) u100))
  )
)

;; private functions
(define-private (calculate-safety-score
  (avg-speed uint)
  (harsh-braking uint)
  (harsh-acceleration uint)
  )
  (let
    (
      (speed-penalty (if (> avg-speed u80) u10 (if (> avg-speed u70) u5 u0)))
      (braking-penalty (* harsh-braking u3))
      (acceleration-penalty (* harsh-acceleration u2))
      (total-penalty (+ speed-penalty (+ braking-penalty acceleration-penalty)))
      (score (if (> total-penalty u100) u0 (- u100 total-penalty)))
    )
    (if (> score u100) u100 score)
  )
)

