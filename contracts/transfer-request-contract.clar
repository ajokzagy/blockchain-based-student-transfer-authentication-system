;; title: transfer-request-contract
;; version: 1.0.0
;; summary: Smart contract to initiate and record verified transfer requests
;; description: Manages the complete lifecycle of student transfer requests between institutions

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-not-authorized (err u100))
(define-constant err-invalid-request (err u101))
(define-constant err-request-not-found (err u102))
(define-constant err-invalid-status (err u103))
(define-constant err-already-processed (err u104))
(define-constant err-invalid-institution (err u105))
(define-constant err-invalid-student (err u106))

;; Status codes
(define-constant status-pending u1)
(define-constant status-approved u2)
(define-constant status-rejected u3)
(define-constant status-completed u4)
(define-constant status-cancelled u5)

;; Data Variables
(define-data-var request-nonce uint u0)
(define-data-var total-transfers uint u0)
(define-data-var total-institutions uint u0)

;; Data Maps
(define-map transfer-requests
  { request-id: uint }
  {
    student-id: (string-ascii 64),
    student-principal: principal,
    from-institution: principal,
    to-institution: principal,
    record-hash: (buff 32),
    status: uint,
    submission-time: uint,
    approval-time: (optional uint),
    completion-time: (optional uint),
    approved-by: (optional principal),
    rejection-reason: (optional (string-utf8 256))
  }
)

(define-map authorized-institutions
  { institution: principal }
  {
    name: (string-utf8 128),
    registration-time: uint,
    is-active: bool,
    total-requests: uint
  }
)

(define-map student-requests
  { student-principal: principal, request-index: uint }
  { request-id: uint }
)

(define-map student-request-count
  { student-principal: principal }
  { count: uint }
)

(define-map institution-stats
  { institution: principal }
  {
    outgoing-transfers: uint,
    incoming-transfers: uint,
    approved-transfers: uint,
    rejected-transfers: uint
  }
)

;; Public Functions
(define-public (register-institution (institution-name (string-utf8 128)))
  (begin
    (asserts! (is-none (map-get? authorized-institutions { institution: tx-sender })) err-not-authorized)
    (map-set authorized-institutions
      { institution: tx-sender }
      {
        name: institution-name,
        registration-time: burn-block-height,
        is-active: true,
        total-requests: u0
      }
    )
    (var-set total-institutions (+ (var-get total-institutions) u1))
    (ok true)
  )
)

(define-public (submit-transfer-request
    (student-id (string-ascii 64))
    (from-institution principal)
    (to-institution principal)
    (record-hash (buff 32))
  )
  (let
    (
      (request-id (+ (var-get request-nonce) u1))
      (student tx-sender)
      (student-count-data (default-to { count: u0 } (map-get? student-request-count { student-principal: student })))
    )
    (asserts! (is-institution-active from-institution) err-invalid-institution)
    (asserts! (is-institution-active to-institution) err-invalid-institution)
    (asserts! (not (is-eq from-institution to-institution)) err-invalid-request)
    (asserts! (> (len student-id) u0) err-invalid-student)
    
    (map-set transfer-requests
      { request-id: request-id }
      {
        student-id: student-id,
        student-principal: student,
        from-institution: from-institution,
        to-institution: to-institution,
        record-hash: record-hash,
        status: status-pending,
        submission-time: burn-block-height,
        approval-time: none,
        completion-time: none,
        approved-by: none,
        rejection-reason: none
      }
    )
    
    (map-set student-requests
      { student-principal: student, request-index: (get count student-count-data) }
      { request-id: request-id }
    )
    
    (map-set student-request-count
      { student-principal: student }
      { count: (+ (get count student-count-data) u1) }
    )
    
    (update-institution-outgoing from-institution)
    (update-institution-incoming to-institution)
    (var-set request-nonce request-id)
    (ok request-id)
  )
)

(define-public (approve-transfer (request-id uint))
  (let
    (
      (request (unwrap! (map-get? transfer-requests { request-id: request-id }) err-request-not-found))
      (approver tx-sender)
    )
    (asserts! (is-eq approver (get to-institution request)) err-not-authorized)
    (asserts! (is-eq (get status request) status-pending) err-already-processed)
    (asserts! (is-institution-active approver) err-invalid-institution)
    
    (map-set transfer-requests
      { request-id: request-id }
      (merge request {
        status: status-approved,
        approval-time: (some burn-block-height),
        approved-by: (some approver)
      })
    )
    
    (update-institution-approved (get from-institution request))
    (update-institution-approved (get to-institution request))
    (ok true)
  )
)

(define-public (reject-transfer (request-id uint) (reason (string-utf8 256)))
  (let
    (
      (request (unwrap! (map-get? transfer-requests { request-id: request-id }) err-request-not-found))
      (rejector tx-sender)
    )
    (asserts! (is-eq rejector (get to-institution request)) err-not-authorized)
    (asserts! (is-eq (get status request) status-pending) err-already-processed)
    
    (map-set transfer-requests
      { request-id: request-id }
      (merge request {
        status: status-rejected,
        rejection-reason: (some reason),
        approval-time: (some burn-block-height)
      })
    )
    
    (update-institution-rejected (get to-institution request))
    (ok true)
  )
)

(define-public (complete-transfer (request-id uint))
  (let
    (
      (request (unwrap! (map-get? transfer-requests { request-id: request-id }) err-request-not-found))
      (completer tx-sender)
    )
    (asserts! (or (is-eq completer (get from-institution request)) 
                  (is-eq completer (get to-institution request))) 
              err-not-authorized)
    (asserts! (is-eq (get status request) status-approved) err-invalid-status)
    
    (map-set transfer-requests
      { request-id: request-id }
      (merge request {
        status: status-completed,
        completion-time: (some burn-block-height)
      })
    )
    
    (var-set total-transfers (+ (var-get total-transfers) u1))
    (ok true)
  )
)

(define-public (cancel-transfer (request-id uint))
  (let
    (
      (request (unwrap! (map-get? transfer-requests { request-id: request-id }) err-request-not-found))
      (requester tx-sender)
    )
    (asserts! (is-eq requester (get student-principal request)) err-not-authorized)
    (asserts! (is-eq (get status request) status-pending) err-already-processed)
    
    (map-set transfer-requests
      { request-id: request-id }
      (merge request { status: status-cancelled })
    )
    (ok true)
  )
)

;; Read-Only Functions
(define-read-only (get-transfer-request (request-id uint))
  (map-get? transfer-requests { request-id: request-id })
)

(define-read-only (get-institution (institution principal))
  (map-get? authorized-institutions { institution: institution })
)

(define-read-only (get-institution-stats (institution principal))
  (map-get? institution-stats { institution: institution })
)

(define-read-only (get-student-request (student principal) (index uint))
  (map-get? student-requests { student-principal: student, request-index: index })
)

(define-read-only (get-student-request-count (student principal))
  (default-to { count: u0 } (map-get? student-request-count { student-principal: student }))
)

(define-read-only (get-total-requests)
  (ok (var-get request-nonce))
)

(define-read-only (get-total-transfers)
  (ok (var-get total-transfers))
)

(define-read-only (get-total-institutions)
  (ok (var-get total-institutions))
)

(define-read-only (is-institution-active (institution principal))
  (match (map-get? authorized-institutions { institution: institution })
    inst-data (get is-active inst-data)
    false
  )
)

;; Private Functions
(define-private (update-institution-outgoing (institution principal))
  (let
    (
      (current-stats (default-to 
        { outgoing-transfers: u0, incoming-transfers: u0, approved-transfers: u0, rejected-transfers: u0 }
        (map-get? institution-stats { institution: institution })
      ))
    )
    (map-set institution-stats
      { institution: institution }
      (merge current-stats { outgoing-transfers: (+ (get outgoing-transfers current-stats) u1) })
    )
  )
)

(define-private (update-institution-incoming (institution principal))
  (let
    (
      (current-stats (default-to 
        { outgoing-transfers: u0, incoming-transfers: u0, approved-transfers: u0, rejected-transfers: u0 }
        (map-get? institution-stats { institution: institution })
      ))
    )
    (map-set institution-stats
      { institution: institution }
      (merge current-stats { incoming-transfers: (+ (get incoming-transfers current-stats) u1) })
    )
  )
)

(define-private (update-institution-approved (institution principal))
  (let
    (
      (current-stats (default-to 
        { outgoing-transfers: u0, incoming-transfers: u0, approved-transfers: u0, rejected-transfers: u0 }
        (map-get? institution-stats { institution: institution })
      ))
    )
    (map-set institution-stats
      { institution: institution }
      (merge current-stats { approved-transfers: (+ (get approved-transfers current-stats) u1) })
    )
  )
)

(define-private (update-institution-rejected (institution principal))
  (let
    (
      (current-stats (default-to 
        { outgoing-transfers: u0, incoming-transfers: u0, approved-transfers: u0, rejected-transfers: u0 }
        (map-get? institution-stats { institution: institution })
      ))
    )
    (map-set institution-stats
      { institution: institution }
      (merge current-stats { rejected-transfers: (+ (get rejected-transfers current-stats) u1) })
    )
  )
)
