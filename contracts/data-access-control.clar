;; Data Access Control Contract
;; Controls which healthcare providers can access specific patient data

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-invalid-role (err u203))
(define-constant err-expired-access (err u204))
(define-constant err-insufficient-permissions (err u205))

;; Data Variables
(define-data-var next-access-id uint u1)
(define-data-var system-maintenance bool false)

;; Role definitions
(define-constant role-doctor "doctor")
(define-constant role-nurse "nurse")
(define-constant role-specialist "specialist")
(define-constant role-admin "admin")
(define-constant role-emergency "emergency")

;; Permission levels
(define-constant permission-read "read")
(define-constant permission-write "write")
(define-constant permission-full "full")

;; Data Maps
(define-map provider-credentials principal {
    license-number: (string-ascii 50),
    role: (string-ascii 20),
    institution: (string-ascii 100),
    verified: bool,
    verification-date: uint,
    expiry-date: uint,
    active: bool
})

(define-map access-sessions uint {
    provider: principal,
    patient: principal,
    data-type: (string-ascii 50),
    permission-level: (string-ascii 20),
    started-at: uint,
    expires-at: uint,
    ip-address: (string-ascii 45),
    active: bool,
    emergency-session: bool
})

(define-map data-classifications (string-ascii 50) {
    sensitivity-level: uint, ;; 1-5, 5 being most sensitive
    required-role: (string-ascii 20),
    minimum-permission: (string-ascii 20),
    audit-required: bool
})

(define-map role-permissions (string-ascii 20) (list 20 (string-ascii 50)))

(define-map provider-sessions principal (list 50 uint))
(define-map patient-access-log principal (list 100 uint))

;; Read-only functions
(define-read-only (get-provider-credentials (provider principal))
    (map-get? provider-credentials provider)
)

(define-read-only (get-access-session (session-id uint))
    (map-get? access-sessions session-id)
)

(define-read-only (get-data-classification (data-type (string-ascii 50)))
    (map-get? data-classifications data-type)
)

(define-read-only (get-role-permissions (role (string-ascii 20)))
    (default-to (list) (map-get? role-permissions role))
)

(define-read-only (get-provider-sessions (provider principal))
    (default-to (list) (map-get? provider-sessions provider))
)

(define-read-only (get-patient-access-log (patient principal))
    (default-to (list) (map-get? patient-access-log patient))
)

(define-read-only (is-provider-verified (provider principal))
    (match (map-get? provider-credentials provider)
        creds (and 
            (get verified creds)
            (get active creds)
            (> (get expiry-date creds) block-height)
        )
        false
    )
)

(define-read-only (can-access-data (provider principal) (data-type (string-ascii 50)) (permission-level (string-ascii 20)))
    (let (
        (provider-creds (map-get? provider-credentials provider))
        (data-class (map-get? data-classifications data-type))
    )
        (match provider-creds
            creds (match data-class
                class (and
                    (is-provider-verified provider)
                    (is-role-authorized (get role creds) data-type)
                    (is-permission-sufficient permission-level (get minimum-permission class))
                )
                false
            )
            false
        )
    )
)

(define-read-only (is-role-authorized (role (string-ascii 20)) (data-type (string-ascii 50)))
    (let (
        (allowed-data-types (get-role-permissions role))
    )
        (is-some (index-of allowed-data-types data-type))
    )
)

(define-read-only (is-permission-sufficient (requested (string-ascii 20)) (required (string-ascii 20)))
    (if (is-eq required permission-read)
        true
        (if (is-eq required permission-write)
            (or (is-eq requested permission-write) (is-eq requested permission-full))
            (is-eq requested permission-full)
        )
    )
)

(define-read-only (get-system-status)
    {
        maintenance-mode: (var-get system-maintenance),
        total-sessions: (var-get next-access-id)
    }
)

;; Public functions
(define-public (register-provider-credentials (provider principal) (license-number (string-ascii 50)) (role (string-ascii 20)) (institution (string-ascii 100)) (expiry-date uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (is-valid-role role) err-invalid-role)
        
        (map-set provider-credentials provider {
            license-number: license-number,
            role: role,
            institution: institution,
            verified: false,
            verification-date: u0,
            expiry-date: expiry-date,
            active: true
        })
        (ok provider)
    )
)

(define-public (verify-provider-credentials (provider principal))
    (let (
        (current-creds (unwrap! (map-get? provider-credentials provider) err-not-found))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set provider-credentials provider (merge current-creds {
            verified: true,
            verification-date: block-height
        }))
        (ok provider)
    )
)

(define-public (create-data-classification (data-type (string-ascii 50)) (sensitivity-level uint) (required-role (string-ascii 20)) (minimum-permission (string-ascii 20)) (audit-required bool))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (and (>= sensitivity-level u1) (<= sensitivity-level u5)) err-invalid-role)
        (asserts! (is-valid-role required-role) err-invalid-role)
        
        (map-set data-classifications data-type {
            sensitivity-level: sensitivity-level,
            required-role: required-role,
            minimum-permission: minimum-permission,
            audit-required: audit-required
        })
        (ok data-type)
    )
)

(define-public (set-role-permissions (role (string-ascii 20)) (data-types (list 20 (string-ascii 50))))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (is-valid-role role) err-invalid-role)
        
        (map-set role-permissions role data-types)
        (ok role)
    )
)

(define-public (request-data-access (patient principal) (data-type (string-ascii 50)) (permission-level (string-ascii 20)) (ip-address (string-ascii 45)))
    (let (
        (provider tx-sender)
        (session-id (var-get next-access-id))
        (current-provider-sessions (get-provider-sessions provider))
        (current-patient-log (get-patient-access-log patient))
        (session-duration u144) ;; 24 hours in blocks
    )
        (asserts! (not (var-get system-maintenance)) err-unauthorized)
        (asserts! (can-access-data provider data-type permission-level) err-insufficient-permissions)
        
        (map-set access-sessions session-id {
            provider: provider,
            patient: patient,
            data-type: data-type,
            permission-level: permission-level,
            started-at: block-height,
            expires-at: (+ block-height session-duration),
            ip-address: ip-address,
            active: true,
            emergency-session: false
        })
        
        (map-set provider-sessions provider (unwrap! (as-max-len? (append current-provider-sessions session-id) u50) err-unauthorized))
        (map-set patient-access-log patient (unwrap! (as-max-len? (append current-patient-log session-id) u100) err-unauthorized))
        
        (var-set next-access-id (+ session-id u1))
        (ok session-id)
    )
)

(define-public (emergency-data-access (patient principal) (data-type (string-ascii 50)) (ip-address (string-ascii 45)) (justification (string-ascii 200)))
    (let (
        (provider tx-sender)
        (session-id (var-get next-access-id))
        (current-provider-sessions (get-provider-sessions provider))
        (current-patient-log (get-patient-access-log patient))
        (emergency-duration u72) ;; 12 hours in blocks
    )
        (asserts! (is-provider-verified provider) err-unauthorized)
        
        (map-set access-sessions session-id {
            provider: provider,
            patient: patient,
            data-type: data-type,
            permission-level: permission-read,
            started-at: block-height,
            expires-at: (+ block-height emergency-duration),
            ip-address: ip-address,
            active: true,
            emergency-session: true
        })
        
        (map-set provider-sessions provider (unwrap! (as-max-len? (append current-provider-sessions session-id) u50) err-unauthorized))
        (map-set patient-access-log patient (unwrap! (as-max-len? (append current-patient-log session-id) u100) err-unauthorized))
        
        (var-set next-access-id (+ session-id u1))
        (ok session-id)
    )
)

(define-public (terminate-session (session-id uint))
    (let (
        (session-data (unwrap! (map-get? access-sessions session-id) err-not-found))
    )
        (asserts! (or (is-eq tx-sender (get provider session-data)) (is-eq tx-sender contract-owner)) err-unauthorized)
        (map-set access-sessions session-id (merge session-data { active: false }))
        (ok session-id)
    )
)

(define-public (revoke-provider-access (provider principal))
    (let (
        (current-creds (unwrap! (map-get? provider-credentials provider) err-not-found))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set provider-credentials provider (merge current-creds { active: false }))
        (ok provider)
    )
)

(define-public (toggle-system-maintenance)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set system-maintenance (not (var-get system-maintenance)))
        (ok (var-get system-maintenance))
    )
)

;; Private functions
(define-private (is-valid-role (role (string-ascii 20)))
    (or 
        (is-eq role role-doctor)
        (is-eq role role-nurse)
        (is-eq role role-specialist)
        (is-eq role role-admin)
        (is-eq role role-emergency)
    )
)


;; title: data-access-control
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

