;; payment-processor.clar
;; Handles all payment processing and STX transfers

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u200))
(define-constant err-transfer-failed (err u201))
(define-constant err-insufficient-balance (err u202))

;; Data Variables
(define-data-var treasury-address principal contract-owner)
(define-data-var platform-fee-bps uint u250) ;; 2.5%

;; Process subscription payment
(define-public (process-subscription-payment (payer principal) (amount uint) (plan-id uint))
    (let (
        (fee-amount (/ (* amount (var-get platform-fee-bps)) u10000))
        (merchant-amount (- amount fee-amount))
    )
        ;; Transfer platform fee to treasury
        (try! (stx-transfer? fee-amount payer (var-get treasury-address)))
        
        ;; Transfer remaining to merchant (contract itself acts as escrow)
        (try! (stx-transfer? merchant-amount payer (as-contract tx-sender)))
        
        (ok { total: amount, fee: fee-amount, merchant: merchant-amount })
    )
)

;; Process usage-based payment
(define-public (process-usage-payment (payer principal) (amount uint) (usage-units uint))
    (let (
        (fee-amount (/ (* amount (var-get platform-fee-bps)) u10000))
        (merchant-amount (- amount fee-amount))
    )
        (try! (stx-transfer? fee-amount payer (var-get treasury-address)))
        (try! (stx-transfer? merchant-amount payer (as-contract tx-sender)))
        
        (ok { total: amount, fee: fee-amount, merchant: merchant-amount, units: usage-units })
    )
)

;; Withdraw funds (merchant)
(define-public (withdraw-funds (amount uint) (recipient principal))
    (begin
        ;; Only contract owner can withdraw
        (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
        
        ;; Transfer from contract to recipient
        (try! (as-contract (stx-transfer? amount tx-sender recipient)))
        
        (ok amount)
    )
)

;; Admin functions
(define-public (set-treasury-address (new-address principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
        (var-set treasury-address new-address)
        (ok true)
    )
)

(define-public (set-platform-fee (new-fee-bps uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
        (asserts! (<= new-fee-bps u1000) err-unauthorized) ;; Max 10%
        (var-set platform-fee-bps new-fee-bps)
        (ok true)
    )
)

;; Read-only functions
(define-read-only (get-treasury-address)
    (ok (var-get treasury-address))
)

(define-read-only (get-platform-fee)
    (ok (var-get platform-fee-bps))
)
