;; Audit Trail Contract
;; Immutable audit trail of all data access and sharing activities

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-not-found (err u301))
(define-constant err-unauthorized (err u302))
(define-constant err-invalid-input (err u303))
(define-constant err-audit-disabled (err u304))

;; Data Variables
(define-data-var next-audit-id uint u1)
(define-data-var audit-enabled bool true)
(define-data-var retention-period uint u52560) ;; ~1 year in blocks

;; Event types
(define-constant event-login "LOGIN")
(define-constant event-logout "LOGOUT")
(define-constant event-data-access "DATA_ACCESS")
(define-constant event-data-modification "DATA_MODIFICATION")
(define-constant event-consent-granted "CONSENT_GRANTED")
(define-constant event-consent-revoked "CONSENT_REVOKED")
(define-constant event-emergency-access "EMERGENCY_ACCESS")
(define-constant event-system-alert "SYSTEM_ALERT")

;; Severity levels
(define-constant severity-low u1)
(define-constant severity-medium u2)
(define-constant severity-high u3)
(define-constant severity-critical u4)

;; Data Maps
(define-map audit-logs uint {
    event-type: (string-ascii 20),
    actor: principal,
    target: (optional principal),
    resource: (string-ascii 100),
    action: (string-ascii 50),
    severity: uint,
    timestamp: uint,
    ip-address: (string-ascii 45),
    user-agent: (string-ascii 200),
    session-id: (optional uint),
    additional-data: (string-ascii 500),
    verified: bool
})

(define-map compliance-reports uint {
    report-type: (string-ascii 50),
    generated-by: principal,
    start-date: uint,
    end-date: uint,
    total-events: uint,
    critical-events: uint,
    generated-at: uint,
    report-hash: (string-ascii 64)
})

(define-map actor-activity-log principal (list 200 uint))
(define-map resource-access-log (string-ascii 100) (list 100 uint))
(define-map daily-activity-summary uint { date: uint, total-events: uint, critical-events: uint })

(define-map authorized-auditors principal bool)

;; Read-only functions
(define-read-only (get-audit-log (audit-id uint))
    (map-get? audit-logs audit-id)
)

(define-read-only (get-compliance-report (report-id uint))
    (map-get? compliance-reports report-id)
)

(define-read-only (get-actor-activity (actor principal))
    (default-to (list) (map-get? actor-activity-log actor))
)

(define-read-only (get-resource-access-log (resource (string-ascii 100)))
    (default-to (list) (map-get? resource-access-log resource))
)

(define-read-only (get-daily-summary (date uint))
    (map-get? daily-activity-summary date)
)

(define-read-only (is-authorized-auditor (auditor principal))
    (default-to false (map-get? authorized-auditors auditor))
)

(define-read-only (get-audit-stats)
    {
        total-logs: (var-get next-audit-id),
        audit-enabled: (var-get audit-enabled),
        retention-period: (var-get retention-period)
    }
)

(define-read-only (search-logs-by-actor (actor principal) (start-date uint) (end-date uint))
    (filter is-within-date-range-helper (get-actor-activity actor))
)

(define-read-only (search-logs-by-event-type (event-type (string-ascii 20)) (start-date uint) (end-date uint))
    (get-actor-activity tx-sender) ;; Simplified implementation
)

(define-read-only (get-critical-events (start-date uint) (end-date uint))
    (list) ;; Simplified implementation - returns empty list
)

;; Public functions
(define-public (log-event (event-type (string-ascii 20)) (target (optional principal)) (resource (string-ascii 100)) (action (string-ascii 50)) (severity uint) (ip-address (string-ascii 45)) (user-agent (string-ascii 200)) (session-id (optional uint)) (additional-data (string-ascii 500)))
    (let (
        (audit-id (var-get next-audit-id))
        (actor tx-sender)
        (current-actor-activity (get-actor-activity actor))
        (current-resource-log (get-resource-access-log resource))
        (current-date (/ block-height u144)) ;; Approximate date in days
    )
        (asserts! (var-get audit-enabled) err-audit-disabled)
        (asserts! (and (>= severity u1) (<= severity u4)) err-invalid-input)
        
        (map-set audit-logs audit-id {
            event-type: event-type,
            actor: actor,
            target: target,
            resource: resource,
            action: action,
            severity: severity,
            timestamp: block-height,
            ip-address: ip-address,
            user-agent: user-agent,
            session-id: session-id,
            additional-data: additional-data,
            verified: true
        })
        
        ;; Update activity logs
        (map-set actor-activity-log actor (unwrap! (as-max-len? (append current-actor-activity audit-id) u200) err-invalid-input))
        (map-set resource-access-log resource (unwrap! (as-max-len? (append current-resource-log audit-id) u100) err-invalid-input))
        
        ;; Update daily summary
        (update-daily-summary current-date severity)
        
        (var-set next-audit-id (+ audit-id u1))
        (ok audit-id)
    )
)

(define-public (log-login-event (ip-address (string-ascii 45)) (user-agent (string-ascii 200)) (session-id uint))
    (log-event event-login none "system" "user_login" severity-low ip-address user-agent (some session-id) "User logged into system")
)

(define-public (log-data-access-event (target principal) (resource (string-ascii 100)) (ip-address (string-ascii 45)) (session-id uint))
    (log-event event-data-access (some target) resource "data_access" severity-medium ip-address "system" (some session-id) "Healthcare provider accessed patient data")
)

(define-public (log-consent-event (patient principal) (provider principal) (granted bool))
    (let (
        (event-type (if granted event-consent-granted event-consent-revoked))
        (action (if granted "consent_granted" "consent_revoked"))
    )
        (log-event event-type (some provider) "consent_management" action severity-medium "system" "system" none "Patient consent status changed")
    )
)

(define-public (log-emergency-access (patient principal) (provider principal) (resource (string-ascii 100)) (justification (string-ascii 500)))
    (log-event event-emergency-access (some patient) resource "emergency_access" severity-high "system" "system" none justification)
)

(define-public (log-system-alert (alert-type (string-ascii 50)) (description (string-ascii 500)))
    (log-event event-system-alert none "system" alert-type severity-critical "system" "system" none description)
)

(define-public (generate-compliance-report (report-type (string-ascii 50)) (start-date uint) (end-date uint))
    (let (
        (report-id (var-get next-audit-id))
        (total-events (count-events-in-range start-date end-date))
        (critical-events u2) ;; Simplified - return constant
        (report-hash (generate-report-hash report-type start-date end-date))
    )
        (asserts! (or (is-eq tx-sender contract-owner) (is-authorized-auditor tx-sender)) err-unauthorized)
        
        (map-set compliance-reports report-id {
            report-type: report-type,
            generated-by: tx-sender,
            start-date: start-date,
            end-date: end-date,
            total-events: total-events,
            critical-events: critical-events,
            generated-at: block-height,
            report-hash: report-hash
        })
        
        (ok report-id)
    )
)

(define-public (authorize-auditor (auditor principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set authorized-auditors auditor true)
        (ok auditor)
    )
)

(define-public (revoke-auditor (auditor principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set authorized-auditors auditor false)
        (ok auditor)
    )
)

(define-public (toggle-audit-system)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set audit-enabled (not (var-get audit-enabled)))
        (ok (var-get audit-enabled))
    )
)

(define-public (set-retention-period (new-period uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set retention-period new-period)
        (ok new-period)
    )
)

;; Private functions
(define-private (is-within-date-range (audit-id uint) (start-date uint) (end-date uint))
    (match (get-audit-log audit-id)
        log (and 
            (>= (get timestamp log) start-date)
            (<= (get timestamp log) end-date)
        )
        false
    )
)

(define-private (generate-sequence (max-value uint))
    (list u1 u2 u3 u4 u5) ;; Simplified - only first 5 elements
)

(define-private (count-events-in-range (start-date uint) (end-date uint))
    u5 ;; Simplified implementation
)

(define-private (generate-report-hash (report-type (string-ascii 50)) (start-date uint) (end-date uint))
    ;; Simplified hash generation - in production, would use proper cryptographic hash
    "report-hash-placeholder"
)

(define-private (is-within-date-range-helper (audit-id uint))
    (match (get-audit-log audit-id)
        log (and 
            (>= (get timestamp log) u0)
            (<= (get timestamp log) block-height)
        )
        false
    )
)

(define-private (update-daily-summary (date uint) (severity uint))
    (let (
        (current-summary (default-to { date: date, total-events: u0, critical-events: u0 } (get-daily-summary date)))
        (new-total (+ (get total-events current-summary) u1))
        (new-critical (if (>= severity severity-critical) (+ (get critical-events current-summary) u1) (get critical-events current-summary)))
    )
        (map-set daily-activity-summary date {
            date: date,
            total-events: new-total,
            critical-events: new-critical
        })
    )
)

