;; Consent Management Contract
;; Manages patient consent for data sharing across healthcare providers

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-invalid-input (err u104))

;; Data Variables
(define-data-var next-consent-id uint u1)
(define-data-var emergency-access-enabled bool false)

;; Data Maps
(define-map patients principal {
    name: (string-ascii 100),
    date-of-birth: uint,
    phone: (string-ascii 20),
    emergency-contact: principal,
    created-at: uint
})

(define-map providers principal {
    name: (string-ascii 100),
    license-number: (string-ascii 50),
    specialty: (string-ascii 100),
    verified: bool,
    created-at: uint
})

(define-map consents uint {
    patient: principal,
    provider: principal,
    data-types: (list 10 (string-ascii 50)),
    permissions: (string-ascii 20), ;; "read", "write", "full"
    granted-at: uint,
    expires-at: (optional uint),
    active: bool,
    emergency-override: bool
})

(define-map patient-consents principal (list 100 uint))
(define-map provider-consents principal (list 100 uint))

;; Read-only functions
(define-read-only (get-patient (patient principal))
    (map-get? patients patient)
)

(define-read-only (get-provider (provider principal))
    (map-get? providers provider)
)

(define-read-only (get-consent (consent-id uint))
    (map-get? consents consent-id)
)

(define-read-only (get-patient-consents (patient principal))
    (default-to (list) (map-get? patient-consents patient))
)

(define-read-only (get-provider-consents (provider principal))
    (default-to (list) (map-get? provider-consents provider))
)

(define-read-only (has-valid-consent (patient principal) (provider principal) (data-type (string-ascii 50)))
    (let (
        (patient-consent-list (get-patient-consents patient))
        (valid-consents (filter check-consent-validity patient-consent-list))
    )
        (> (len valid-consents) u0)
    )
)

(define-read-only (check-consent-validity (consent-id uint))
    (let (
        (consent-data (map-get? consents consent-id))
    )
        (match consent-data
            consent (and 
                (get active consent)
                (match (get expires-at consent)
                    expiry (> expiry block-height)
                    true
                )
            )
            false
        )
    )
)

(define-read-only (get-emergency-access-status)
    (var-get emergency-access-enabled)
)

;; Public functions
(define-public (register-patient (name (string-ascii 100)) (date-of-birth uint) (phone (string-ascii 20)) (emergency-contact principal))
    (let (
        (patient tx-sender)
    )
        (asserts! (is-none (map-get? patients patient)) err-already-exists)
        (map-set patients patient {
            name: name,
            date-of-birth: date-of-birth,
            phone: phone,
            emergency-contact: emergency-contact,
            created-at: block-height
        })
        (ok patient)
    )
)

(define-public (register-provider (name (string-ascii 100)) (license-number (string-ascii 50)) (specialty (string-ascii 100)))
    (let (
        (provider tx-sender)
    )
        (asserts! (is-none (map-get? providers provider)) err-already-exists)
        (map-set providers provider {
            name: name,
            license-number: license-number,
            specialty: specialty,
            verified: false,
            created-at: block-height
        })
        (ok provider)
    )
)

(define-public (verify-provider (provider principal))
    (let (
        (provider-data (unwrap! (map-get? providers provider) err-not-found))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set providers provider (merge provider-data { verified: true }))
        (ok provider)
    )
)

(define-public (grant-consent (provider principal) (data-types (list 10 (string-ascii 50))) (permissions (string-ascii 20)) (expires-at (optional uint)))
    (let (
        (patient tx-sender)
        (consent-id (var-get next-consent-id))
        (current-patient-consents (get-patient-consents patient))
        (current-provider-consents (get-provider-consents provider))
    )
        (asserts! (is-some (map-get? patients patient)) err-not-found)
        (asserts! (is-some (map-get? providers provider)) err-not-found)
        
        (map-set consents consent-id {
            patient: patient,
            provider: provider,
            data-types: data-types,
            permissions: permissions,
            granted-at: block-height,
            expires-at: expires-at,
            active: true,
            emergency-override: false
        })
        
        (map-set patient-consents patient (unwrap! (as-max-len? (append current-patient-consents consent-id) u100) err-invalid-input))
        (map-set provider-consents provider (unwrap! (as-max-len? (append current-provider-consents consent-id) u100) err-invalid-input))
        
        (var-set next-consent-id (+ consent-id u1))
        (ok consent-id)
    )
)

(define-public (revoke-consent (consent-id uint))
    (let (
        (consent-data (unwrap! (map-get? consents consent-id) err-not-found))
    )
        (asserts! (is-eq tx-sender (get patient consent-data)) err-unauthorized)
        (map-set consents consent-id (merge consent-data { active: false }))
        (ok consent-id)
    )
)

(define-public (emergency-access-consent (patient principal) (provider principal) (data-types (list 10 (string-ascii 50))))
    (let (
        (consent-id (var-get next-consent-id))
        (current-patient-consents (get-patient-consents patient))
        (current-provider-consents (get-provider-consents provider))
        (patient-data (unwrap! (map-get? patients patient) err-not-found))
    )
        (asserts! (var-get emergency-access-enabled) err-unauthorized)
        (asserts! (is-some (map-get? providers provider)) err-not-found)
        
        (map-set consents consent-id {
            patient: patient,
            provider: provider,
            data-types: data-types,
            permissions: "read",
            granted-at: block-height,
            expires-at: (some (+ block-height u144)), ;; 24 hours
            active: true,
            emergency-override: true
        })
        
        (map-set patient-consents patient (unwrap! (as-max-len? (append current-patient-consents consent-id) u100) err-invalid-input))
        (map-set provider-consents provider (unwrap! (as-max-len? (append current-provider-consents consent-id) u100) err-invalid-input))
        
        (var-set next-consent-id (+ consent-id u1))
        (ok consent-id)
    )
)

(define-public (toggle-emergency-access)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set emergency-access-enabled (not (var-get emergency-access-enabled)))
        (ok (var-get emergency-access-enabled))
    )
)

(define-public (update-patient-info (name (string-ascii 100)) (phone (string-ascii 20)) (emergency-contact principal))
    (let (
        (patient tx-sender)
        (current-data (unwrap! (map-get? patients patient) err-not-found))
    )
        (map-set patients patient (merge current-data {
            name: name,
            phone: phone,
            emergency-contact: emergency-contact
        }))
        (ok patient)
    )
)


;; title: consent-management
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

