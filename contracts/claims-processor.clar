;; Claims Processor Contract
;; Automated insurance claim processing with IoT integration and instant payouts

;; Constants
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_CLAIM_NOT_FOUND (err u101))
(define-constant ERR_CLAIM_ALREADY_PROCESSED (err u102))
(define-constant ERR_INSUFFICIENT_BALANCE (err u103))
(define-constant ERR_INVALID_AMOUNT (err u104))
(define-constant ERR_INVALID_STATUS (err u105))
(define-constant ERR_CLAIM_EXPIRED (err u106))
(define-constant ERR_POLICY_NOT_ACTIVE (err u107))
(define-constant ERR_INVALID_IOT_DATA (err u108))
(define-constant ERR_FRAUD_DETECTED (err u109))

(define-constant CONTRACT_OWNER tx-sender)
(define-constant MAX_CLAIM_AMOUNT u1000000) ;; 1M STX max claim
(define-constant MIN_CLAIM_AMOUNT u100) ;; 100 STX min claim
(define-constant CLAIM_EXPIRY_BLOCKS u144) ;; ~24 hours in blocks
(define-constant AUTO_APPROVE_THRESHOLD u10000) ;; Auto-approve claims under 10K STX

;; Data structures
(define-map policies 
    principal
    {
        premium-paid: uint,
        coverage-amount: uint,
        policy-type: (string-ascii 50),
        start-block: uint,
        end-block: uint,
        is-active: bool,
        claims-count: uint,
        risk-score: uint
    }
)

(define-map claims
    uint
    {
        claimant: principal,
        amount: uint,
        policy-type: (string-ascii 50),
        incident-data: (string-ascii 500),
        iot-data-hash: (string-utf8 64),
        submission-block: uint,
        status: (string-ascii 20),
        approval-block: (optional uint),
        payout-block: (optional uint),
        evidence-score: uint,
        risk-assessment: uint,
        auto-approved: bool
    }
)

(define-map claim-evidence
    uint
    {
        weather-data: (optional (string-ascii 200)),
        sensor-readings: (optional (string-ascii 300)),
        satellite-imagery: (optional (string-ascii 100)),
        third-party-verification: (optional (string-ascii 200)),
        timestamp: uint,
        reliability-score: uint
    }
)

(define-map authorized-oracles principal bool)
(define-map fraud-indicators
    principal
    {
        suspicious-claims: uint,
        last-fraud-check: uint,
        risk-level: uint,
        blacklisted: bool
    }
)

;; Data variables
(define-data-var next-claim-id uint u1)
(define-data-var total-claims-processed uint u0)
(define-data-var total-payouts uint u0)
(define-data-var contract-balance uint u0)
(define-data-var processing-fee uint u50) ;; STX fee for processing
(define-data-var fraud-detection-enabled bool true)

;; Private functions
(define-private (is-contract-owner)
    (is-eq tx-sender CONTRACT_OWNER)
)

(define-private (is-authorized-oracle (oracle principal))
    (default-to false (map-get? authorized-oracles oracle))
)

(define-private (calculate-risk-score (claimant principal) (amount uint) (policy-type (string-ascii 50)))
    (let (
        (policy (unwrap! (map-get? policies claimant) u100))
        (fraud-data (default-to {suspicious-claims: u0, last-fraud-check: u0, risk-level: u0, blacklisted: false} 
                              (map-get? fraud-indicators claimant)))
        (base-risk (if (> amount u50000) u30 u10))
        (frequency-risk (* (get claims-count policy) u5))
        (fraud-risk (if (get blacklisted fraud-data) u100 (* (get suspicious-claims fraud-data) u10)))
    )
        (+ base-risk frequency-risk fraud-risk)
    )
)

(define-private (validate-iot-data (iot-hash (string-utf8 64)) (claim-amount uint))
    (let (
        (hash-length (len iot-hash))
    )
        (and (> hash-length u0) (< hash-length u65))
    )
)

(define-private (should-auto-approve (amount uint) (risk-score uint) (evidence-score uint))
    (and 
        (<= amount AUTO_APPROVE_THRESHOLD)
        (< risk-score u20)
        (> evidence-score u75)
    )
)

(define-private (process-payout (claim-id uint) (amount uint) (recipient principal))
    (let (
        (current-balance (var-get contract-balance))
    )
        (if (>= current-balance amount)
            (begin
                (try! (stx-transfer? amount (as-contract tx-sender) recipient))
                (var-set contract-balance (- current-balance amount))
                (var-set total-payouts (+ (var-get total-payouts) amount))
                (ok true)
            )
            ERR_INSUFFICIENT_BALANCE
        )
    )
)

;; Public functions

;; Initialize or update a policy
(define-public (create-policy (coverage-amount uint) (policy-type (string-ascii 50)) (duration-blocks uint))
    (let (
        (premium (/ coverage-amount u100)) ;; 1% of coverage as premium
        (end-block (+ block-height duration-blocks))
    )
        (asserts! (> coverage-amount u0) ERR_INVALID_AMOUNT)
        (asserts! (<= coverage-amount MAX_CLAIM_AMOUNT) ERR_INVALID_AMOUNT)
        
        (try! (stx-transfer? premium tx-sender (as-contract tx-sender)))
        
        (map-set policies tx-sender {
            premium-paid: premium,
            coverage-amount: coverage-amount,
            policy-type: policy-type,
            start-block: block-height,
            end-block: end-block,
            is-active: true,
            claims-count: u0,
            risk-score: u0
        })
        
        (var-set contract-balance (+ (var-get contract-balance) premium))
        (ok true)
    )
)

;; Submit a new insurance claim
(define-public (submit-claim 
    (amount uint) 
    (incident-data (string-ascii 500)) 
    (iot-data-hash (string-utf8 64))
)
    (let (
        (claim-id (var-get next-claim-id))
        (policy (unwrap! (map-get? policies tx-sender) ERR_POLICY_NOT_ACTIVE))
        (risk-score (calculate-risk-score tx-sender amount (get policy-type policy)))
    )
        ;; Validate claim parameters
        (asserts! (get is-active policy) ERR_POLICY_NOT_ACTIVE)
        (asserts! (>= amount MIN_CLAIM_AMOUNT) ERR_INVALID_AMOUNT)
        (asserts! (<= amount (get coverage-amount policy)) ERR_INVALID_AMOUNT)
        (asserts! (< block-height (get end-block policy)) ERR_CLAIM_EXPIRED)
        (asserts! (validate-iot-data iot-data-hash amount) ERR_INVALID_IOT_DATA)
        
        ;; Check for fraud indicators
        (if (var-get fraud-detection-enabled)
            (let (
                (fraud-data (default-to {suspicious-claims: u0, last-fraud-check: u0, risk-level: u0, blacklisted: false} 
                                      (map-get? fraud-indicators tx-sender)))
            )
                (asserts! (not (get blacklisted fraud-data)) ERR_FRAUD_DETECTED)
            )
            true
        )
        
        ;; Create the claim
        (map-set claims claim-id {
            claimant: tx-sender,
            amount: amount,
            policy-type: (get policy-type policy),
            incident-data: incident-data,
            iot-data-hash: iot-data-hash,
            submission-block: block-height,
            status: "submitted",
            approval-block: none,
            payout-block: none,
            evidence-score: u0,
            risk-assessment: risk-score,
            auto-approved: false
        })
        
        ;; Update policy claims count
        (map-set policies tx-sender (merge policy {claims-count: (+ (get claims-count policy) u1)}))
        
        (var-set next-claim-id (+ claim-id u1))
        (var-set total-claims-processed (+ (var-get total-claims-processed) u1))
        
        (ok claim-id)
    )
)

;; Add evidence to support a claim (for oracles)
(define-public (add-claim-evidence
    (claim-id uint)
    (weather-data (optional (string-ascii 200)))
    (sensor-readings (optional (string-ascii 300)))
    (satellite-imagery (optional (string-ascii 100)))
    (third-party-verification (optional (string-ascii 200)))
    (reliability-score uint)
)
    (let (
        (claim (unwrap! (map-get? claims claim-id) ERR_CLAIM_NOT_FOUND))
    )
        (asserts! (is-authorized-oracle tx-sender) ERR_UNAUTHORIZED)
        (asserts! (is-eq (get status claim) "submitted") ERR_CLAIM_ALREADY_PROCESSED)
        (asserts! (<= reliability-score u100) ERR_INVALID_AMOUNT)
        
        (map-set claim-evidence claim-id {
            weather-data: weather-data,
            sensor-readings: sensor-readings,
            satellite-imagery: satellite-imagery,
            third-party-verification: third-party-verification,
            timestamp: block-height,
            reliability-score: reliability-score
        })
        
        ;; Update claim with evidence score
        (map-set claims claim-id (merge claim {evidence-score: reliability-score}))
        
        (ok true)
    )
)

;; Process a claim (automated or manual approval)
(define-public (process-claim (claim-id uint))
    (let (
        (claim (unwrap! (map-get? claims claim-id) ERR_CLAIM_NOT_FOUND))
        (evidence (map-get? claim-evidence claim-id))
        (evidence-score (get evidence-score claim))
        (risk-score (get risk-assessment claim))
        (auto-approve-eligible (should-auto-approve (get amount claim) risk-score evidence-score))
    )
        (asserts! (or (is-contract-owner) (is-authorized-oracle tx-sender)) ERR_UNAUTHORIZED)
        (asserts! (is-eq (get status claim) "submitted") ERR_CLAIM_ALREADY_PROCESSED)
        (asserts! (< (- block-height (get submission-block claim)) CLAIM_EXPIRY_BLOCKS) ERR_CLAIM_EXPIRED)
        
        (if auto-approve-eligible
            (begin
                ;; Auto-approve and process payout
                (map-set claims claim-id (merge claim {
                    status: "approved",
                    approval-block: (some block-height),
                    payout-block: (some block-height),
                    auto-approved: true
                }))
                (try! (process-payout claim-id (get amount claim) (get claimant claim)))
                (ok "auto-approved")
            )
            (begin
                ;; Mark for manual review
                (map-set claims claim-id (merge claim {
                    status: "under-review",
                    approval-block: none,
                    auto-approved: false
                }))
                (ok "under-review")
            )
        )
    )
)

;; Manual claim approval (for high-value or high-risk claims)
(define-public (approve-claim (claim-id uint))
    (let (
        (claim (unwrap! (map-get? claims claim-id) ERR_CLAIM_NOT_FOUND))
    )
        (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
        (asserts! (is-eq (get status claim) "under-review") ERR_INVALID_STATUS)
        
        (map-set claims claim-id (merge claim {
            status: "approved",
            approval-block: (some block-height),
            payout-block: (some block-height)
        }))
        
        (try! (process-payout claim-id (get amount claim) (get claimant claim)))
        (ok true)
    )
)

;; Deny a claim
(define-public (deny-claim (claim-id uint) (reason (string-ascii 200)))
    (let (
        (claim (unwrap! (map-get? claims claim-id) ERR_CLAIM_NOT_FOUND))
    )
        (asserts! (or (is-contract-owner) (is-authorized-oracle tx-sender)) ERR_UNAUTHORIZED)
        (asserts! (or (is-eq (get status claim) "submitted") (is-eq (get status claim) "under-review")) ERR_INVALID_STATUS)
        
        (map-set claims claim-id (merge claim {
            status: "denied",
            approval-block: (some block-height)
        }))
        
        ;; Update fraud indicators if denial is due to fraud
        (if (is-eq reason "fraud")
            (let (
                (fraud-data (default-to {suspicious-claims: u0, last-fraud-check: u0, risk-level: u0, blacklisted: false} 
                                      (map-get? fraud-indicators (get claimant claim))))
            )
                (map-set fraud-indicators (get claimant claim) 
                    (merge fraud-data {suspicious-claims: (+ (get suspicious-claims fraud-data) u1)}))
            )
            true
        )
        
        (ok true)
    )
)

;; Add funds to contract for payouts
(define-public (fund-contract (amount uint))
    (begin
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        (var-set contract-balance (+ (var-get contract-balance) amount))
        (ok true)
    )
)

;; Oracle management
(define-public (add-authorized-oracle (oracle principal))
    (begin
        (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
        (map-set authorized-oracles oracle true)
        (ok true)
    )
)

(define-public (remove-authorized-oracle (oracle principal))
    (begin
        (asserts! (is-contract-owner) ERR_UNAUTHORIZED)
        (map-delete authorized-oracles oracle)
        (ok true)
    )
)

;; Read-only functions

(define-read-only (get-claim (claim-id uint))
    (map-get? claims claim-id)
)

(define-read-only (get-policy (user principal))
    (map-get? policies user)
)

(define-read-only (get-claim-evidence (claim-id uint))
    (map-get? claim-evidence claim-id)
)

(define-read-only (get-contract-stats)
    {
        total-claims: (var-get total-claims-processed),
        total-payouts: (var-get total-payouts),
        contract-balance: (var-get contract-balance),
        next-claim-id: (var-get next-claim-id)
    }
)

(define-read-only (get-fraud-indicators (user principal))
    (map-get? fraud-indicators user)
)

(define-read-only (is-oracle-authorized (oracle principal))
    (is-authorized-oracle oracle)
)


;; title: claims-processor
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

