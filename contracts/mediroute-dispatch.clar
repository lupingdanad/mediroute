;; MediRoute - Blockchain Ambulance Dispatch System
;; A decentralized emergency medical services dispatch platform

;; Error codes
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-INVALID-LOCATION (err u101))
(define-constant ERR-INVALID-SEVERITY (err u102))
(define-constant ERR-ALERT-NOT-FOUND (err u103))
(define-constant ERR-AMBULANCE-NOT-FOUND (err u104))
(define-constant ERR-AMBULANCE-UNAVAILABLE (err u105))
(define-constant ERR-ALERT-ALREADY-ASSIGNED (err u106))
(define-constant ERR-INVALID-STATUS (err u107))
(define-constant ERR-INSUFFICIENT-BALANCE (err u108))
(define-constant ERR-ALREADY-REGISTERED (err u109))
(define-constant ERR-DISPATCH-NOT-FOUND (err u110))

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant MAX-SEVERITY u5)
(define-constant MIN-SEVERITY u1)
(define-constant ALERT-DEPOSIT u1000000) ;; 1 STX in microSTX
(define-constant AMBULANCE-BOND u5000000) ;; 5 STX in microSTX

;; Alert status constants
(define-constant STATUS-PENDING u1)
(define-constant STATUS-ASSIGNED u2)
(define-constant STATUS-EN-ROUTE u3)
(define-constant STATUS-ARRIVED u4)
(define-constant STATUS-COMPLETED u5)
(define-constant STATUS-CANCELLED u6)

;; Ambulance availability constants
(define-constant AVAILABLE u1)
(define-constant BUSY u2)
(define-constant OFFLINE u3)

;; Data structures
(define-map emergency-alerts
  { alert-id: uint }
  {
    caller: principal,
    location: { lat: int, lon: int },
    severity: uint,
    description: (string-ascii 500),
    timestamp: uint,
    status: uint,
    assigned-ambulance: (optional (string-ascii 50))
  }
)

(define-map ambulances
  { ambulance-id: (string-ascii 50) }
  {
    operator: principal,
    location: { lat: int, lon: int },
    capacity: uint,
    availability: uint,
    total-dispatches: uint,
    successful-dispatches: uint,
    registration-timestamp: uint,
    bond-amount: uint
  }
)

(define-map dispatch-records
  { dispatch-id: uint }
  {
    alert-id: uint,
    ambulance-id: (string-ascii 50),
    dispatch-timestamp: uint,
    arrival-timestamp: (optional uint),
    completion-timestamp: (optional uint),
    dispatcher: principal,
    distance-estimate: uint,
    response-time: (optional uint)
  }
)

(define-map authorized-dispatchers
  { dispatcher: principal }
  { authorized: bool, authorization-timestamp: uint }
)

(define-map alert-locations
  { location-key: uint }
  { alert-count: uint, last-alert-timestamp: uint }
)

(define-map performance-metrics
  { ambulance-id: (string-ascii 50) }
  {
    avg-response-time: uint,
    total-response-time: uint,
    completed-calls: uint,
    satisfaction-score: uint,
    last-updated: uint
  }
)

;; Data variables
(define-data-var next-alert-id uint u1)
(define-data-var next-dispatch-id uint u1)
(define-data-var total-alerts uint u0)
(define-data-var total-dispatches uint u0)
(define-data-var system-fee uint u100000) ;; 0.1 STX
(define-data-var emergency-fund uint u0)

;; Authorization functions
(define-public (authorize-dispatcher (dispatcher principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (ok (map-set authorized-dispatchers
      { dispatcher: dispatcher }
      { authorized: true, authorization-timestamp: stacks-block-height }
    ))
  )
)

(define-public (revoke-dispatcher (dispatcher principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (ok (map-set authorized-dispatchers
      { dispatcher: dispatcher }
      { authorized: false, authorization-timestamp: stacks-block-height }
    ))
  )
)

(define-read-only (is-authorized-dispatcher (dispatcher principal))
  (match (map-get? authorized-dispatchers { dispatcher: dispatcher })
    entry (get authorized entry)
    false
  )
)

;; Emergency alert functions
(define-public (submit-emergency-alert 
  (location { lat: int, lon: int })
  (severity uint)
  (description (string-ascii 500))
)
  (let
    (
      (alert-id (var-get next-alert-id))
      (current-balance (stx-get-balance tx-sender))
    )
    ;; Validate inputs
    (asserts! (and (>= (get lat location) -90000000) (<= (get lat location) 90000000)) ERR-INVALID-LOCATION)
    (asserts! (and (>= (get lon location) -180000000) (<= (get lon location) 180000000)) ERR-INVALID-LOCATION)
    (asserts! (and (>= severity MIN-SEVERITY) (<= severity MAX-SEVERITY)) ERR-INVALID-SEVERITY)
    (asserts! (>= current-balance ALERT-DEPOSIT) ERR-INSUFFICIENT-BALANCE)
    
    ;; Transfer deposit to contract
    (try! (stx-transfer? ALERT-DEPOSIT tx-sender (as-contract tx-sender)))
    
    ;; Create alert record
    (map-set emergency-alerts
      { alert-id: alert-id }
      {
        caller: tx-sender,
        location: location,
        severity: severity,
        description: description,
        timestamp: stacks-block-height,
        status: STATUS-PENDING,
        assigned-ambulance: none
      }
    )
    
    ;; Update location tracking
    (let ((location-key (get-location-key location)))
      (match (map-get? alert-locations { location-key: location-key })
        entry (map-set alert-locations 
                { location-key: location-key }
                { 
                  alert-count: (+ (get alert-count entry) u1),
                  last-alert-timestamp: stacks-block-height
                })
        (map-set alert-locations 
          { location-key: location-key }
          { alert-count: u1, last-alert-timestamp: stacks-block-height })
      )
    )
    
    ;; Update counters
    (var-set next-alert-id (+ alert-id u1))
    (var-set total-alerts (+ (var-get total-alerts) u1))
    
    (ok alert-id)
  )
)

(define-public (update-alert-status (alert-id uint) (new-status uint))
  (let ((alert-data (unwrap! (map-get? emergency-alerts { alert-id: alert-id }) ERR-ALERT-NOT-FOUND)))
    (asserts! 
      (or 
        (is-eq tx-sender (get caller alert-data))
        (is-authorized-dispatcher tx-sender)
      ) 
      ERR-NOT-AUTHORIZED
    )
    (asserts! (and (>= new-status STATUS-PENDING) (<= new-status STATUS-CANCELLED)) ERR-INVALID-STATUS)
    
    (ok (map-set emergency-alerts
      { alert-id: alert-id }
      (merge alert-data { status: new-status })
    ))
  )
)

;; Ambulance management functions
(define-public (register-ambulance 
  (ambulance-id (string-ascii 50))
  (location { lat: int, lon: int })
  (capacity uint)
)
  (let ((current-balance (stx-get-balance tx-sender)))
    ;; Check if ambulance already exists
    (asserts! (is-none (map-get? ambulances { ambulance-id: ambulance-id })) ERR-ALREADY-REGISTERED)
    (asserts! (and (>= (get lat location) -90000000) (<= (get lat location) 90000000)) ERR-INVALID-LOCATION)
    (asserts! (and (>= (get lon location) -180000000) (<= (get lon location) 180000000)) ERR-INVALID-LOCATION)
    (asserts! (> capacity u0) ERR-INVALID-STATUS)
    (asserts! (>= current-balance AMBULANCE-BOND) ERR-INSUFFICIENT-BALANCE)
    
    ;; Transfer bond to contract
    (try! (stx-transfer? AMBULANCE-BOND tx-sender (as-contract tx-sender)))
    
    ;; Register ambulance
    (map-set ambulances
      { ambulance-id: ambulance-id }
      {
        operator: tx-sender,
        location: location,
        capacity: capacity,
        availability: AVAILABLE,
        total-dispatches: u0,
        successful-dispatches: u0,
        registration-timestamp: stacks-block-height,
        bond-amount: AMBULANCE-BOND
      }
    )
    
    ;; Initialize performance metrics
    (map-set performance-metrics
      { ambulance-id: ambulance-id }
      {
        avg-response-time: u0,
        total-response-time: u0,
        completed-calls: u0,
        satisfaction-score: u0,
        last-updated: stacks-block-height
      }
    )
    
    (ok true)
  )
)

(define-public (update-ambulance-location 
  (ambulance-id (string-ascii 50))
  (new-location { lat: int, lon: int })
)
  (let ((ambulance-data (unwrap! (map-get? ambulances { ambulance-id: ambulance-id }) ERR-AMBULANCE-NOT-FOUND)))
    (asserts! (is-eq tx-sender (get operator ambulance-data)) ERR-NOT-AUTHORIZED)
    (asserts! (and (>= (get lat new-location) -90000000) (<= (get lat new-location) 90000000)) ERR-INVALID-LOCATION)
    (asserts! (and (>= (get lon new-location) -180000000) (<= (get lon new-location) 180000000)) ERR-INVALID-LOCATION)
    
    (ok (map-set ambulances
      { ambulance-id: ambulance-id }
      (merge ambulance-data { location: new-location })
    ))
  )
)

(define-public (set-ambulance-availability 
  (ambulance-id (string-ascii 50))
  (availability uint)
)
  (let ((ambulance-data (unwrap! (map-get? ambulances { ambulance-id: ambulance-id }) ERR-AMBULANCE-NOT-FOUND)))
    (asserts! (is-eq tx-sender (get operator ambulance-data)) ERR-NOT-AUTHORIZED)
    (asserts! (and (>= availability AVAILABLE) (<= availability OFFLINE)) ERR-INVALID-STATUS)
    
    (ok (map-set ambulances
      { ambulance-id: ambulance-id }
      (merge ambulance-data { availability: availability })
    ))
  )
)

;; Dispatch functions
(define-public (dispatch-ambulance (alert-id uint) (ambulance-id (string-ascii 50)))
  (let 
    (
      (alert-data (unwrap! (map-get? emergency-alerts { alert-id: alert-id }) ERR-ALERT-NOT-FOUND))
      (ambulance-data (unwrap! (map-get? ambulances { ambulance-id: ambulance-id }) ERR-AMBULANCE-NOT-FOUND))
      (dispatch-id (var-get next-dispatch-id))
    )
    ;; Verify dispatcher authorization
    (asserts! (is-authorized-dispatcher tx-sender) ERR-NOT-AUTHORIZED)
    
    ;; Verify alert is pending
    (asserts! (is-eq (get status alert-data) STATUS-PENDING) ERR-ALERT-ALREADY-ASSIGNED)
    
    ;; Verify ambulance is available
    (asserts! (is-eq (get availability ambulance-data) AVAILABLE) ERR-AMBULANCE-UNAVAILABLE)
    
    ;; Calculate estimated distance
    (let ((distance (calculate-distance (get location alert-data) (get location ambulance-data))))
      
      ;; Create dispatch record
      (map-set dispatch-records
        { dispatch-id: dispatch-id }
        {
          alert-id: alert-id,
          ambulance-id: ambulance-id,
          dispatch-timestamp: stacks-block-height,
          arrival-timestamp: none,
          completion-timestamp: none,
          dispatcher: tx-sender,
          distance-estimate: distance,
          response-time: none
        }
      )
      
      ;; Update alert status and assigned ambulance
      (map-set emergency-alerts
        { alert-id: alert-id }
        (merge alert-data { 
          status: STATUS-ASSIGNED,
          assigned-ambulance: (some ambulance-id)
        })
      )
      
      ;; Update ambulance status and dispatch count
      (map-set ambulances
        { ambulance-id: ambulance-id }
        (merge ambulance-data { 
          availability: BUSY,
          total-dispatches: (+ (get total-dispatches ambulance-data) u1)
        })
      )
      
      ;; Update counters
      (var-set next-dispatch-id (+ dispatch-id u1))
      (var-set total-dispatches (+ (var-get total-dispatches) u1))
      
      (ok dispatch-id)
    )
  )
)

(define-public (mark-arrival (dispatch-id uint))
  (let 
    (
      (dispatch-data (unwrap! (map-get? dispatch-records { dispatch-id: dispatch-id }) ERR-DISPATCH-NOT-FOUND))
      (alert-id (get alert-id dispatch-data))
      (ambulance-id (get ambulance-id dispatch-data))
      (ambulance-data (unwrap! (map-get? ambulances { ambulance-id: ambulance-id }) ERR-AMBULANCE-NOT-FOUND))
    )
    ;; Verify caller is ambulance operator
    (asserts! (is-eq tx-sender (get operator ambulance-data)) ERR-NOT-AUTHORIZED)
    
    ;; Update dispatch record
    (map-set dispatch-records
      { dispatch-id: dispatch-id }
      (merge dispatch-data { arrival-timestamp: (some stacks-block-height) })
    )
    
    ;; Update alert status
    (let ((alert-data (unwrap! (map-get? emergency-alerts { alert-id: alert-id }) ERR-ALERT-NOT-FOUND)))
      (map-set emergency-alerts
        { alert-id: alert-id }
        (merge alert-data { status: STATUS-ARRIVED })
      )
    )
    
    (ok true)
  )
)

(define-public (complete-dispatch (dispatch-id uint))
  (let 
    (
      (dispatch-data (unwrap! (map-get? dispatch-records { dispatch-id: dispatch-id }) ERR-DISPATCH-NOT-FOUND))
      (alert-id (get alert-id dispatch-data))
      (ambulance-id (get ambulance-id dispatch-data))
      (ambulance-data (unwrap! (map-get? ambulances { ambulance-id: ambulance-id }) ERR-AMBULANCE-NOT-FOUND))
      (dispatch-time (get dispatch-timestamp dispatch-data))
      (completion-time stacks-block-height)
      (response-time (- completion-time dispatch-time))
    )
    ;; Verify caller is ambulance operator
    (asserts! (is-eq tx-sender (get operator ambulance-data)) ERR-NOT-AUTHORIZED)
    
    ;; Update dispatch record
    (map-set dispatch-records
      { dispatch-id: dispatch-id }
      (merge dispatch-data { 
        completion-timestamp: (some completion-time),
        response-time: (some response-time)
      })
    )
    
    ;; Update alert status
    (let ((alert-data (unwrap! (map-get? emergency-alerts { alert-id: alert-id }) ERR-ALERT-NOT-FOUND)))
      (map-set emergency-alerts
        { alert-id: alert-id }
        (merge alert-data { status: STATUS-COMPLETED })
      )
    )
    
    ;; Update ambulance availability and success count
    (map-set ambulances
      { ambulance-id: ambulance-id }
      (merge ambulance-data { 
        availability: AVAILABLE,
        successful-dispatches: (+ (get successful-dispatches ambulance-data) u1)
      })
    )
    
    ;; Update performance metrics
    (update-performance-metrics ambulance-id response-time)
    
    ;; Return deposit to alert caller minus system fee
    (let 
      (
        (alert-data-for-refund (unwrap! (map-get? emergency-alerts { alert-id: alert-id }) ERR-ALERT-NOT-FOUND))
        (refund-amount (- ALERT-DEPOSIT (var-get system-fee)))
        (alert-caller (get caller alert-data-for-refund))
      )
      (try! (as-contract (stx-transfer? refund-amount tx-sender alert-caller)))
      (var-set emergency-fund (+ (var-get emergency-fund) (var-get system-fee)))
    )
    
    (ok response-time)
  )
)

;; Utility functions
(define-private (calculate-distance (loc1 { lat: int, lon: int }) (loc2 { lat: int, lon: int }))
  (let 
    (
      (lat-diff (if (> (get lat loc1) (get lat loc2)) 
                   (- (get lat loc1) (get lat loc2))
                   (- (get lat loc2) (get lat loc1))))
      (lon-diff (if (> (get lon loc1) (get lon loc2))
                   (- (get lon loc1) (get lon loc2))
                   (- (get lon loc2) (get lon loc1))))
    )
    (to-uint (+ lat-diff lon-diff))
  )
)

(define-private (get-location-key (location { lat: int, lon: int }))
  (to-uint (+ (/ (get lat location) 1000) (/ (get lon location) 1000)))
)

(define-private (update-performance-metrics (ambulance-id (string-ascii 50)) (response-time uint))
  (match (map-get? performance-metrics { ambulance-id: ambulance-id })
    metrics
    (let 
      (
        (completed-calls (+ (get completed-calls metrics) u1))
        (total-response-time (+ (get total-response-time metrics) response-time))
        (new-avg (/ total-response-time completed-calls))
      )
      (begin
        (map-set performance-metrics
          { ambulance-id: ambulance-id }
          {
            avg-response-time: new-avg,
            total-response-time: total-response-time,
            completed-calls: completed-calls,
            satisfaction-score: (get satisfaction-score metrics),
            last-updated: stacks-block-height
          }
        )
        true
      )
    )
    false
  )
)

;; Read-only functions
(define-read-only (get-alert (alert-id uint))
  (map-get? emergency-alerts { alert-id: alert-id })
)

(define-read-only (get-ambulance (ambulance-id (string-ascii 50)))
  (map-get? ambulances { ambulance-id: ambulance-id })
)

(define-read-only (get-dispatch (dispatch-id uint))
  (map-get? dispatch-records { dispatch-id: dispatch-id })
)

(define-read-only (get-performance-metrics (ambulance-id (string-ascii 50)))
  (map-get? performance-metrics { ambulance-id: ambulance-id })
)

(define-read-only (get-system-stats)
  {
    total-alerts: (var-get total-alerts),
    total-dispatches: (var-get total-dispatches),
    emergency-fund: (var-get emergency-fund),
    system-fee: (var-get system-fee),
    next-alert-id: (var-get next-alert-id),
    next-dispatch-id: (var-get next-dispatch-id)
  }
)

(define-read-only (get-location-alerts (location-key uint))
  (map-get? alert-locations { location-key: location-key })
)

;; Admin functions
(define-public (set-system-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (ok (var-set system-fee new-fee))
  )
)

(define-public (withdraw-emergency-fund (amount uint) (recipient principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (<= amount (var-get emergency-fund)) ERR-INSUFFICIENT-BALANCE)
    (try! (as-contract (stx-transfer? amount tx-sender recipient)))
    (var-set emergency-fund (- (var-get emergency-fund) amount))
    (ok amount)
  )
)