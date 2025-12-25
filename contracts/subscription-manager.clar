;; subscription-manager.clar
;; Core subscription management contract

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-expired (err u104))
(define-constant err-insufficient-payment (err u105))

;; Data Variables
(define-data-var platform-fee-percentage uint u250) ;; 2.5% = 250 basis points

;; Data Maps
(define-map subscriptions
    { subscriber: principal, plan-id: uint }
    {
        start-block: uint,
        end-block: uint,
        auto-renew: bool,
        status: (string-ascii 20)
    }
)

(define-map user-subscription-count
    principal
    uint
)

;; Public Functions

;; Subscribe to a plan
(define-public (subscribe (plan-id uint) (duration-blocks uint))
    (let (
        (plan-details (unwrap! (contract-call? .plan-registry get-plan plan-id) err-not-found))
        (price-per-block (get price-per-block plan-details))
        (total-cost (* price-per-block duration-blocks))
        (current-block-height block-height)
        (end-block (+ current-block-height duration-blocks))
    )
        ;; Process payment
        (try! (contract-call? .payment-processor process-subscription-payment 
            tx-sender 
            total-cost 
            plan-id))
        
        ;; Create subscription record
        (map-set subscriptions
            { subscriber: tx-sender, plan-id: plan-id }
            {
                start-block: current-block-height,
                end-block: end-block,
                auto-renew: true,
                status: "active"
            }
        )
        
        ;; Update subscription count
        (map-set user-subscription-count
            tx-sender
            (+ (default-to u0 (map-get? user-subscription-count tx-sender)) u1)
        )
        
        ;; Create invoice
        (try! (contract-call? .invoice-storage create-invoice
            tx-sender
            plan-id
            total-cost
            current-block-height
            end-block
        ))
        
        (ok true)
    )
)

;; Renew subscription
(define-public (renew-subscription (plan-id uint) (duration-blocks uint))
    (let (
        (subscription (unwrap! (map-get? subscriptions { subscriber: tx-sender, plan-id: plan-id }) err-not-found))
        (plan-details (unwrap! (contract-call? .plan-registry get-plan plan-id) err-not-found))
        (price-per-block (get price-per-block plan-details))
        (total-cost (* price-per-block duration-blocks))
        (current-end-block (get end-block subscription))
        (new-end-block (+ current-end-block duration-blocks))
    )
        ;; Process payment
        (try! (contract-call? .payment-processor process-subscription-payment 
            tx-sender 
            total-cost 
            plan-id))
        
        ;; Update subscription
        (map-set subscriptions
            { subscriber: tx-sender, plan-id: plan-id }
            (merge subscription { end-block: new-end-block })
        )
        
        ;; Create renewal invoice
        (try! (contract-call? .invoice-storage create-invoice
            tx-sender
            plan-id
            total-cost
            block-height
            new-end-block
        ))
        
        (ok true)
    )
)

;; Cancel subscription
(define-public (cancel-subscription (plan-id uint))
    (let (
        (subscription (unwrap! (map-get? subscriptions { subscriber: tx-sender, plan-id: plan-id }) err-not-found))
    )
        (map-set subscriptions
            { subscriber: tx-sender, plan-id: plan-id }
            (merge subscription { 
                auto-renew: false,
                status: "cancelled"
            })
        )
        (ok true)
    )
)

;; Check if subscription is active
(define-read-only (is-subscription-active (subscriber principal) (plan-id uint))
    (match (map-get? subscriptions { subscriber: subscriber, plan-id: plan-id })
        subscription (and 
            (is-eq (get status subscription) "active")
            (>= (get end-block subscription) block-height)
        )
        false
    )
)

;; Get subscription details
(define-read-only (get-subscription (subscriber principal) (plan-id uint))
    (ok (map-get? subscriptions { subscriber: subscriber, plan-id: plan-id }))
)
