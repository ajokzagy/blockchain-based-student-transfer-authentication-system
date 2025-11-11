;; title: record-authentication-contract
;; version: 1.0.0
;; summary: Smart contract to authenticate and migrate student data across universities
;; description: Manages the authentication, verification, and secure transfer of student academic records

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-not-authorized (err u200))
(define-constant err-record-not-found (err u201))
(define-constant err-invalid-hash (err u202))
(define-constant err-record-exists (err u203))
(define-constant err-invalid-institution (err u204))
(define-constant err-transfer-not-authorized (err u205))
(define-constant err-record-locked (err u206))
(define-constant err-invalid-student (err u207))

;; Record status codes
(define-constant record-status-active u1)
(define-constant record-status-in-transfer u2)
(define-constant record-status-transferred u3)
(define-constant record-status-archived u4)

;; Data Variables
(define-data-var record-nonce uint u0)
(define-data-var total-records uint u0)
(define-data-var total-authenticated-transfers uint u0)
(define-data-var total-verifications uint u0)
(define-data-var verification-nonce uint u0)

;; Data Maps
(define-map student-records
  { record-id: uint }
  {
    student-id: (string-ascii 64),
    student-principal: principal,
    institution: principal,
    record-hash: (buff 32),
    record-type: (string-ascii 32),
    creation-time: uint,
    last-updated: uint,
    status: uint,
    is-verified: bool,
    verification-count: uint
  }
)

(define-map record-hash-lookup
  { record-hash: (buff 32) }
  { record-id: uint, institution: principal }
)

(define-map record-access-authorization
  { record-id: uint, institution: principal }
  {
    authorized-by: principal,
    authorization-time: uint,
    access-level: (string-ascii 16),
    is-active: bool,
    expiration-time: (optional uint)
  }
)

(define-map record-transfer-history
  { record-id: uint, transfer-index: uint }
  {
    from-institution: principal,
    to-institution: principal,
    transfer-time: uint,
    authorized-by: principal,
    new-record-hash: (buff 32)
  }
)

(define-map record-transfer-count
  { record-id: uint }
  { count: uint }
)

(define-map verification-log
  { verification-id: uint }
  {
    record-id: uint,
    verified-by: principal,
    verification-time: uint,
    verification-result: bool,
    provided-hash: (buff 32)
  }
)

(define-map student-record-index
  { student-principal: principal, index: uint }
  { record-id: uint }
)

(define-map student-record-count
  { student-principal: principal }
  { count: uint }
)

(define-map institution-record-stats
  { institution: principal }
  {
    total-records: uint,
    active-records: uint,
    transferred-out: uint,
    transferred-in: uint,
    verified-records: uint
  }
)

;; Public Functions
(define-public (register-record
    (student-id (string-ascii 64))
    (student-principal principal)
    (record-hash (buff 32))
    (record-type (string-ascii 32))
  )
  (let
    (
      (record-id (+ (var-get record-nonce) u1))
      (institution tx-sender)
      (student-count-data (default-to { count: u0 } (map-get? student-record-count { student-principal: student-principal })))
    )
    (asserts! (> (len student-id) u0) err-invalid-student)
    (asserts! (is-none (map-get? record-hash-lookup { record-hash: record-hash })) err-record-exists)
    
    (map-set student-records
      { record-id: record-id }
      {
        student-id: student-id,
        student-principal: student-principal,
        institution: institution,
        record-hash: record-hash,
        record-type: record-type,
        creation-time: burn-block-height,
        last-updated: burn-block-height,
        status: record-status-active,
        is-verified: false,
        verification-count: u0
      }
    )
    
    (map-set record-hash-lookup
      { record-hash: record-hash }
      { record-id: record-id, institution: institution }
    )
    
    (map-set student-record-index
      { student-principal: student-principal, index: (get count student-count-data) }
      { record-id: record-id }
    )
    
    (map-set student-record-count
      { student-principal: student-principal }
      { count: (+ (get count student-count-data) u1) }
    )
    
    (map-set record-transfer-count
      { record-id: record-id }
      { count: u0 }
    )
    
    (update-institution-record-stats institution true false false)
    (var-set record-nonce record-id)
    (var-set total-records (+ (var-get total-records) u1))
    (ok record-id)
  )
)

(define-public (verify-record (record-id uint) (provided-hash (buff 32)))
  (let
    (
      (record (unwrap! (map-get? student-records { record-id: record-id }) err-record-not-found))
      (verifier tx-sender)
      (verification-id (+ (var-get verification-nonce) u1))
      (is-valid (is-eq (get record-hash record) provided-hash))
    )
    (map-set verification-log
      { verification-id: verification-id }
      {
        record-id: record-id,
        verified-by: verifier,
        verification-time: burn-block-height,
        verification-result: is-valid,
        provided-hash: provided-hash
      }
    )
    
    (var-set verification-nonce verification-id)
    (var-set total-verifications (+ (var-get total-verifications) u1))
    
    (if is-valid
      (begin
        (map-set student-records
          { record-id: record-id }
          (merge record {
            is-verified: true,
            verification-count: (+ (get verification-count record) u1)
          })
        )
        (update-institution-verified (get institution record))
        (ok true)
      )
      (ok false)
    )
  )
)

(define-public (authorize-access
    (record-id uint)
    (institution principal)
    (access-level (string-ascii 16))
    (expiration-blocks (optional uint))
  )
  (let
    (
      (record (unwrap! (map-get? student-records { record-id: record-id }) err-record-not-found))
      (authorizer tx-sender)
      (expiration-time (match expiration-blocks
        blocks (some (+ burn-block-height blocks))
        none
      ))
    )
    (asserts! (is-eq authorizer (get institution record)) err-not-authorized)
    
    (map-set record-access-authorization
      { record-id: record-id, institution: institution }
      {
        authorized-by: authorizer,
        authorization-time: burn-block-height,
        access-level: access-level,
        is-active: true,
        expiration-time: expiration-time
      }
    )
    (ok true)
  )
)

(define-public (authenticate-transfer
    (record-id uint)
    (receiving-institution principal)
    (new-record-hash (buff 32))
  )
  (let
    (
      (record (unwrap! (map-get? student-records { record-id: record-id }) err-record-not-found))
      (sender-institution tx-sender)
      (transfer-count-data (unwrap! (map-get? record-transfer-count { record-id: record-id }) err-record-not-found))
      (transfer-index (get count transfer-count-data))
      (access-auth (map-get? record-access-authorization { record-id: record-id, institution: receiving-institution }))
    )
    (asserts! (is-eq sender-institution (get institution record)) err-not-authorized)
    (asserts! (not (is-eq (get status record) record-status-in-transfer)) err-record-locked)
    (asserts! (is-some access-auth) err-transfer-not-authorized)
    (asserts! (get is-active (unwrap-panic access-auth)) err-transfer-not-authorized)
    
    (map-set student-records
      { record-id: record-id }
      (merge record {
        status: record-status-in-transfer,
        last-updated: burn-block-height
      })
    )
    
    (map-set record-transfer-history
      { record-id: record-id, transfer-index: transfer-index }
      {
        from-institution: sender-institution,
        to-institution: receiving-institution,
        transfer-time: burn-block-height,
        authorized-by: tx-sender,
        new-record-hash: new-record-hash
      }
    )
    
    (map-set record-transfer-count
      { record-id: record-id }
      { count: (+ transfer-index u1) }
    )
    
    (update-institution-record-stats sender-institution false true false)
    (update-institution-record-stats receiving-institution false false true)
    (var-set total-authenticated-transfers (+ (var-get total-authenticated-transfers) u1))
    (ok true)
  )
)

(define-public (complete-record-transfer (record-id uint))
  (let
    (
      (record (unwrap! (map-get? student-records { record-id: record-id }) err-record-not-found))
      (receiver tx-sender)
    )
    (asserts! (is-eq (get status record) record-status-in-transfer) err-invalid-institution)
    (asserts! (is-authorized-for-record record-id receiver) err-transfer-not-authorized)
    
    (map-set student-records
      { record-id: record-id }
      (merge record {
        institution: receiver,
        status: record-status-transferred,
        last-updated: burn-block-height
      })
    )
    
    (map-set record-access-authorization
      { record-id: record-id, institution: receiver }
      (merge (unwrap-panic (map-get? record-access-authorization { record-id: record-id, institution: receiver })) 
        { is-active: false }
      )
    )
    (ok true)
  )
)

(define-public (update-record-hash (record-id uint) (new-hash (buff 32)))
  (let
    (
      (record (unwrap! (map-get? student-records { record-id: record-id }) err-record-not-found))
      (updater tx-sender)
    )
    (asserts! (is-eq updater (get institution record)) err-not-authorized)
    (asserts! (not (is-eq (get status record) record-status-in-transfer)) err-record-locked)
    
    (map-delete record-hash-lookup { record-hash: (get record-hash record) })
    
    (map-set student-records
      { record-id: record-id }
      (merge record {
        record-hash: new-hash,
        last-updated: burn-block-height,
        is-verified: false
      })
    )
    
    (map-set record-hash-lookup
      { record-hash: new-hash }
      { record-id: record-id, institution: updater }
    )
    (ok true)
  )
)

(define-public (archive-record (record-id uint))
  (let
    (
      (record (unwrap! (map-get? student-records { record-id: record-id }) err-record-not-found))
      (archiver tx-sender)
    )
    (asserts! (is-eq archiver (get institution record)) err-not-authorized)
    
    (map-set student-records
      { record-id: record-id }
      (merge record {
        status: record-status-archived,
        last-updated: burn-block-height
      })
    )
    (ok true)
  )
)

;; Read-Only Functions
(define-read-only (get-record (record-id uint))
  (map-get? student-records { record-id: record-id })
)

(define-read-only (get-record-by-hash (record-hash (buff 32)))
  (map-get? record-hash-lookup { record-hash: record-hash })
)

(define-read-only (get-access-authorization (record-id uint) (institution principal))
  (map-get? record-access-authorization { record-id: record-id, institution: institution })
)

(define-read-only (get-transfer-history (record-id uint) (transfer-index uint))
  (map-get? record-transfer-history { record-id: record-id, transfer-index: transfer-index })
)

(define-read-only (get-transfer-count (record-id uint))
  (map-get? record-transfer-count { record-id: record-id })
)

(define-read-only (get-verification (verification-id uint))
  (map-get? verification-log { verification-id: verification-id })
)

(define-read-only (get-student-record-by-index (student principal) (index uint))
  (map-get? student-record-index { student-principal: student, index: index })
)

(define-read-only (get-student-record-count (student principal))
  (map-get? student-record-count { student-principal: student })
)

(define-read-only (get-institution-stats (institution principal))
  (map-get? institution-record-stats { institution: institution })
)

(define-read-only (get-total-records)
  (ok (var-get total-records))
)

(define-read-only (get-total-authenticated-transfers)
  (ok (var-get total-authenticated-transfers))
)

(define-read-only (get-total-verifications)
  (ok (var-get total-verifications))
)

(define-read-only (is-authorized-for-record (record-id uint) (institution principal))
  (match (map-get? record-access-authorization { record-id: record-id, institution: institution })
    auth-data (and 
      (get is-active auth-data)
      (match (get expiration-time auth-data)
        exp-time (<= burn-block-height exp-time)
        true
      )
    )
    false
  )
)

;; Private Functions
(define-private (update-institution-record-stats 
    (institution principal) 
    (new-record bool) 
    (transferred-out bool)
    (transferred-in bool)
  )
  (let
    (
      (current-stats (default-to 
        { total-records: u0, active-records: u0, transferred-out: u0, transferred-in: u0, verified-records: u0 }
        (map-get? institution-record-stats { institution: institution })
      ))
    )
    (map-set institution-record-stats
      { institution: institution }
      {
        total-records: (if new-record (+ (get total-records current-stats) u1) (get total-records current-stats)),
        active-records: (if new-record (+ (get active-records current-stats) u1) (get active-records current-stats)),
        transferred-out: (if transferred-out (+ (get transferred-out current-stats) u1) (get transferred-out current-stats)),
        transferred-in: (if transferred-in (+ (get transferred-in current-stats) u1) (get transferred-in current-stats)),
        verified-records: (get verified-records current-stats)
      }
    )
  )
)

(define-private (update-institution-verified (institution principal))
  (let
    (
      (current-stats (default-to 
        { total-records: u0, active-records: u0, transferred-out: u0, transferred-in: u0, verified-records: u0 }
        (map-get? institution-record-stats { institution: institution })
      ))
    )
    (map-set institution-record-stats
      { institution: institution }
      (merge current-stats { verified-records: (+ (get verified-records current-stats) u1) })
    )
  )
)
