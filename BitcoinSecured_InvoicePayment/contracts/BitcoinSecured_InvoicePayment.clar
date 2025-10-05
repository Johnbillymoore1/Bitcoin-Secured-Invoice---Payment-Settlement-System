;; Bitcoin-Secured Invoice & Payment Settlement System
;; A decentralized invoice management and payment system

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_INVOICE_NOT_FOUND (err u101))
(define-constant ERR_INVOICE_ALREADY_PAID (err u102))
(define-constant ERR_INVALID_AMOUNT (err u103))
(define-constant ERR_INVOICE_EXPIRED (err u104))
(define-constant ERR_INVALID_STATUS (err u105))
(define-constant ERR_ALREADY_EXISTS (err u106))
(define-constant ERR_DISPUTE_PERIOD_ACTIVE (err u107))
(define-constant ERR_INSUFFICIENT_PAYMENT (err u108))
(define-constant ERR_INVALID_TIMESTAMP (err u109))
(define-constant ERR_INVALID_SEQUENCE (err u110))

;; Invoice Status Codes
(define-constant STATUS_PENDING u0)
(define-constant STATUS_PAID u1)
(define-constant STATUS_CANCELLED u2)
(define-constant STATUS_DISPUTED u3)
(define-constant STATUS_SETTLED u4)

;; Time constants (in blocks, approximate 10 minutes per block)
(define-constant DISPUTE_PERIOD u1008) ;; ~7 days (1008 blocks)
(define-constant DEFAULT_EXPIRY u4320) ;; ~30 days (4320 blocks)

;; Data Variables
(define-data-var invoice-counter uint u0)
(define-data-var platform-fee-percentage uint u250) ;; 2.5% (250 basis points)
(define-data-var global-sequence uint u0) ;; Manual sequence counter for time tracking

;; Data Maps
(define-map invoices
    uint
    {
        issuer: principal,
        payer: principal,
        amount: uint,
        description: (string-ascii 256),
        status: uint,
        created-sequence: uint,
        paid-sequence: uint,
        expires-sequence: uint,
        dispute-reason: (optional (string-ascii 256)),
        metadata: (optional (string-ascii 512))
    }
)

(define-map invoice-payments
    uint
    {
        paid-amount: uint,
        payment-hash: (buff 32),
        settlement-completed: bool
    }
)

(define-map user-stats
    principal
    {
        invoices-issued: uint,
        invoices-paid: uint,
        total-received: uint,
        total-spent: uint,
        reputation-score: uint
    }
)

(define-map escrow-balances
    uint
    uint
)

;; Sequence tracking for time-based operations
(define-map sequence-tracker
    uint
    {
        timestamp: uint,
        creator: principal
    }
)

;; Read-only functions

(define-read-only (get-invoice (invoice-id uint))
    (map-get? invoices invoice-id)
)

(define-read-only (get-invoice-payment (invoice-id uint))
    (map-get? invoice-payments invoice-id)
)

(define-read-only (get-user-stats (user principal))
    (default-to
        {
            invoices-issued: u0,
            invoices-paid: u0,
            total-received: u0,
            total-spent: u0,
            reputation-score: u100
        }
        (map-get? user-stats user)
    )
)

(define-read-only (get-escrow-balance (invoice-id uint))
    (default-to u0 (map-get? escrow-balances invoice-id))
)

(define-read-only (get-platform-fee (amount uint))
    (/ (* amount (var-get platform-fee-percentage)) u10000)
)

(define-read-only (calculate-net-amount (amount uint))
    (let
        (
            (fee (get-platform-fee amount))
        )
        (- amount fee)
    )
)

(define-read-only (get-invoice-counter)
    (var-get invoice-counter)
)

(define-read-only (get-global-sequence)
    (var-get global-sequence)
)

(define-read-only (is-invoice-expired (invoice-id uint) (current-sequence uint))
    (match (map-get? invoices invoice-id)
        invoice-data
            (> current-sequence (get expires-sequence invoice-data))
        false
    )
)

(define-read-only (can-settle (invoice-id uint) (current-sequence uint))
    (match (map-get? invoices invoice-id)
        invoice-data
            (let
                (
                    (paid-seq (get paid-sequence invoice-data))
                    (status (get status invoice-data))
                )
                (and
                    (is-eq status STATUS_PAID)
                    (> current-sequence (+ paid-seq DISPUTE_PERIOD))
                )
            )
        false
    )
)

(define-read-only (get-invoice-details-extended (invoice-id uint) (current-sequence uint))
    (match (map-get? invoices invoice-id)
        invoice-data
            (ok {
                invoice: invoice-data,
                is-expired: (> current-sequence (get expires-sequence invoice-data)),
                can-settle: (and
                    (is-eq (get status invoice-data) STATUS_PAID)
                    (> current-sequence (+ (get paid-sequence invoice-data) DISPUTE_PERIOD))
                ),
                escrow-balance: (get-escrow-balance invoice-id)
            })
        ERR_INVOICE_NOT_FOUND
    )
)

;; Private functions

(define-private (increment-counter)
    (let
        (
            (current (var-get invoice-counter))
            (next (+ current u1))
        )
        (var-set invoice-counter next)
        next
    )
)

(define-private (increment-sequence)
    (let
        (
            (current (var-get global-sequence))
            (next (+ current u1))
        )
        (var-set global-sequence next)
        next
    )
)

(define-private (update-user-stats-issue (issuer principal) (amount uint))
    (let
        (
            (current-stats (get-user-stats issuer))
        )
        (map-set user-stats issuer
            (merge current-stats
                {
                    invoices-issued: (+ (get invoices-issued current-stats) u1),
                    reputation-score: (+ (get reputation-score current-stats) u1)
                }
            )
        )
    )
)

(define-private (update-user-stats-payment (payer principal) (amount uint))
    (let
        (
            (current-stats (get-user-stats payer))
        )
        (map-set user-stats payer
            (merge current-stats
                {
                    invoices-paid: (+ (get invoices-paid current-stats) u1),
                    total-spent: (+ (get total-spent current-stats) amount),
                    reputation-score: (+ (get reputation-score current-stats) u2)
                }
            )
        )
    )
)

(define-private (update-issuer-stats-received (issuer principal) (amount uint))
    (let
        (
            (current-stats (get-user-stats issuer))
        )
        (map-set user-stats issuer
            (merge current-stats
                {
                    total-received: (+ (get total-received current-stats) amount)
                }
            )
        )
    )
)

;; Public functions

(define-public (advance-sequence (timestamp uint))
    ;; Anyone can advance the sequence to mark time progression
    ;; Timestamp is informational only for off-chain tracking
    (let
        (
            (new-seq (increment-sequence))
        )
        (map-set sequence-tracker new-seq
            {
                timestamp: timestamp,
                creator: tx-sender
            }
        )
        (ok new-seq)
    )
)

(define-public (create-invoice
    (payer principal)
    (amount uint)
    (description (string-ascii 256))
    (expiry-duration uint)
    (metadata (optional (string-ascii 512)))
)
    (let
        (
            (invoice-id (increment-counter))
            (current-seq (var-get global-sequence))
            (expires-seq (+ current-seq (if (> expiry-duration u0) expiry-duration DEFAULT_EXPIRY)))
        )
        (asserts! (> amount u0) ERR_INVALID_AMOUNT)
        (asserts! (> expires-seq current-seq) ERR_INVALID_SEQUENCE)
        
        (map-set invoices invoice-id
            {
                issuer: tx-sender,
                payer: payer,
                amount: amount,
                description: description,
                status: STATUS_PENDING,
                created-sequence: current-seq,
                paid-sequence: u0,
                expires-sequence: expires-seq,
                dispute-reason: none,
                metadata: metadata
            }
        )
        
        (update-user-stats-issue tx-sender amount)
        (ok invoice-id)
    )
)

(define-public (pay-invoice (invoice-id uint) (payment-hash (buff 32)))
    (let
        (
            (invoice (unwrap! (map-get? invoices invoice-id) ERR_INVOICE_NOT_FOUND))
            (amount (get amount invoice))
            (current-seq (var-get global-sequence))
        )
        (asserts! (is-eq (get payer invoice) tx-sender) ERR_UNAUTHORIZED)
        (asserts! (is-eq (get status invoice) STATUS_PENDING) ERR_INVALID_STATUS)
        (asserts! (<= current-seq (get expires-sequence invoice)) ERR_INVOICE_EXPIRED)
        
        ;; Transfer funds to escrow
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        
        ;; Update invoice status
        (map-set invoices invoice-id
            (merge invoice
                {
                    status: STATUS_PAID,
                    paid-sequence: current-seq
                }
            )
        )
        
        ;; Record payment details
        (map-set invoice-payments invoice-id
            {
                paid-amount: amount,
                payment-hash: payment-hash,
                settlement-completed: false
            }
        )
        
        ;; Update escrow balance
        (map-set escrow-balances invoice-id amount)
        
        ;; Update user statistics
        (update-user-stats-payment tx-sender amount)
        
        (ok true)
    )
)

(define-public (settle-invoice (invoice-id uint))
    (let
        (
            (invoice (unwrap! (map-get? invoices invoice-id) ERR_INVOICE_NOT_FOUND))
            (payment-info (unwrap! (map-get? invoice-payments invoice-id) ERR_INVOICE_NOT_FOUND))
            (escrow-amount (unwrap! (map-get? escrow-balances invoice-id) ERR_INVOICE_NOT_FOUND))
            (issuer (get issuer invoice))
            (current-seq (var-get global-sequence))
        )
        (asserts! (is-eq (get status invoice) STATUS_PAID) ERR_INVALID_STATUS)
        (asserts! (> current-seq (+ (get paid-sequence invoice) DISPUTE_PERIOD)) ERR_DISPUTE_PERIOD_ACTIVE)
        (asserts! (is-eq (get settlement-completed payment-info) false) ERR_INVOICE_ALREADY_PAID)
        
        (let
            (
                (platform-fee (get-platform-fee escrow-amount))
                (net-amount (- escrow-amount platform-fee))
            )
            ;; Transfer net amount to issuer
            (try! (as-contract (stx-transfer? net-amount tx-sender issuer)))
            
            ;; Transfer platform fee to contract owner
            (try! (as-contract (stx-transfer? platform-fee tx-sender CONTRACT_OWNER)))
            
            ;; Update invoice status
            (map-set invoices invoice-id
                (merge invoice { status: STATUS_SETTLED })
            )
            
            ;; Mark settlement as completed
            (map-set invoice-payments invoice-id
                (merge payment-info { settlement-completed: true })
            )
            
            ;; Clear escrow balance
            (map-delete escrow-balances invoice-id)
            
            ;; Update issuer stats
            (update-issuer-stats-received issuer net-amount)
            
            (ok net-amount)
        )
    )
)

(define-public (raise-dispute (invoice-id uint) (reason (string-ascii 256)))
    (let
        (
            (invoice (unwrap! (map-get? invoices invoice-id) ERR_INVOICE_NOT_FOUND))
            (issuer (get issuer invoice))
            (payer (get payer invoice))
            (current-seq (var-get global-sequence))
        )
        (asserts! 
            (or (is-eq tx-sender issuer) (is-eq tx-sender payer))
            ERR_UNAUTHORIZED
        )
        (asserts! (is-eq (get status invoice) STATUS_PAID) ERR_INVALID_STATUS)
        (asserts! 
            (<= current-seq (+ (get paid-sequence invoice) DISPUTE_PERIOD))
            ERR_DISPUTE_PERIOD_ACTIVE
        )
        
        (map-set invoices invoice-id
            (merge invoice
                {
                    status: STATUS_DISPUTED,
                    dispute-reason: (some reason)
                }
            )
        )
        
        (ok true)
    )
)

(define-public (resolve-dispute (invoice-id uint) (refund bool))
    (let
        (
            (invoice (unwrap! (map-get? invoices invoice-id) ERR_INVOICE_NOT_FOUND))
            (payment-info (unwrap! (map-get? invoice-payments invoice-id) ERR_INVOICE_NOT_FOUND))
            (escrow-amount (unwrap! (map-get? escrow-balances invoice-id) ERR_INVOICE_NOT_FOUND))
            (issuer (get issuer invoice))
            (payer (get payer invoice))
        )
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
        (asserts! (is-eq (get status invoice) STATUS_DISPUTED) ERR_INVALID_STATUS)
        
        (if refund
            ;; Refund to payer
            (begin
                (try! (as-contract (stx-transfer? escrow-amount tx-sender payer)))
                (map-set invoices invoice-id
                    (merge invoice { status: STATUS_CANCELLED })
                )
            )
            ;; Release to issuer
            (begin
                (let
                    (
                        (platform-fee (get-platform-fee escrow-amount))
                        (net-amount (- escrow-amount platform-fee))
                    )
                    (try! (as-contract (stx-transfer? net-amount tx-sender issuer)))
                    (try! (as-contract (stx-transfer? platform-fee tx-sender CONTRACT_OWNER)))
                    (map-set invoices invoice-id
                        (merge invoice { status: STATUS_SETTLED })
                    )
                    (update-issuer-stats-received issuer net-amount)
                )
            )
        )
        
        (map-set invoice-payments invoice-id
            (merge payment-info { settlement-completed: true })
        )
        
        (map-delete escrow-balances invoice-id)
        (ok true)
    )
)

(define-public (cancel-invoice (invoice-id uint))
    (let
        (
            (invoice (unwrap! (map-get? invoices invoice-id) ERR_INVOICE_NOT_FOUND))
        )
        (asserts! (is-eq tx-sender (get issuer invoice)) ERR_UNAUTHORIZED)
        (asserts! (is-eq (get status invoice) STATUS_PENDING) ERR_INVALID_STATUS)
        
        (map-set invoices invoice-id
            (merge invoice { status: STATUS_CANCELLED })
        )
        
        (ok true)
    )
)

(define-public (update-platform-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
        (asserts! (<= new-fee u1000) ERR_INVALID_AMOUNT) ;; Max 10%
        (var-set platform-fee-percentage new-fee)
        (ok true)
    )
)