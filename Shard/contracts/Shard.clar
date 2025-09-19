;; =========================================================================
;; SHARD - Decentralized Knowledge Validation & Trivia Game Platform
;; =========================================================================
;; 
;; Novel DeFi Use Case: Staking-based Knowledge Validation
;; - Players stake STX tokens on their answers, creating skin-in-the-game
;; - Correct answers earn rewards from incorrect answer stakes
;; - Knowledge curators earn fees for question validation
;; - Dynamic difficulty adjustment based on success rates
;; - Reputation system affects earning potential
;;
;; Architecture: Modular design with separate concerns for game logic,
;; economics, governance, and user management
;; =========================================================================

;; =========================================================================
;; CONSTANTS & ERRORS
;; =========================================================================

;; Contract constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant PLATFORM_FEE u50) ;; 0.5% in basis points
(define-constant MIN_STAKE u1000000) ;; 1 STX minimum stake
(define-constant MAX_STAKE u100000000) ;; 100 STX maximum stake
(define-constant QUESTION_VALIDATION_PERIOD u144) ;; ~24 hours in blocks
(define-constant ANSWER_PERIOD u72) ;; ~12 hours to answer
(define-constant MIN_CURATOR_STAKE u10000000) ;; 10 STX to become curator
(define-constant REPUTATION_DECAY_RATE u95) ;; 5% decay per period

;; Error codes
(define-constant ERR_NOT_AUTHORIZED (err u100))
(define-constant ERR_INSUFFICIENT_FUNDS (err u101))
(define-constant ERR_INVALID_STAKE (err u102))
(define-constant ERR_QUESTION_NOT_FOUND (err u103))
(define-constant ERR_QUESTION_EXPIRED (err u104))
(define-constant ERR_ALREADY_ANSWERED (err u105))
(define-constant ERR_INVALID_ANSWER (err u106))
(define-constant ERR_VALIDATION_PERIOD_ACTIVE (err u107))
(define-constant ERR_NOT_CURATOR (err u108))
(define-constant ERR_INSUFFICIENT_REPUTATION (err u109))
(define-constant ERR_QUESTION_NOT_VALIDATED (err u110))
(define-constant ERR_INVALID_DIFFICULTY (err u111))
(define-constant ERR_REWARD_ALREADY_CLAIMED (err u112))

;; =========================================================================
;; DATA STRUCTURES
;; =========================================================================

;; Question structure with comprehensive metadata
(define-map questions
  { question-id: uint }
  {
    creator: principal,
    content-hash: (buff 32), ;; IPFS hash for question content
    category: (string-ascii 32),
    difficulty: uint, ;; 1-5 scale
    correct-answer-hash: (buff 32), ;; Hashed correct answer
    total-stake-pool: uint,
    correct-stake-pool: uint,
    incorrect-stake-pool: uint,
    creation-block: uint,
    validation-block: uint,
    answer-deadline: uint,
    is-validated: bool,
    validator: (optional principal),
    answer-count: uint,
    correct-answer-count: uint
  }
)

;; User answers with stake information
(define-map user-answers
  { question-id: uint, user: principal }
  {
    answer-hash: (buff 32),
    stake-amount: uint,
    block-height: uint,
    is-correct: (optional bool),
    reward-claimed: bool
  }
)

;; User profiles with reputation and statistics
(define-map user-profiles
  { user: principal }
  {
    reputation-score: uint,
    total-questions-answered: uint,
    correct-answers: uint,
    total-stake-earned: uint,
    total-stake-lost: uint,
    curator-status: bool,
    last-activity-block: uint,
    specialty-categories: (list 5 (string-ascii 32))
  }
)

;; Curator validation records
(define-map curator-validations
  { question-id: uint, curator: principal }
  {
    validation-block: uint,
    stake-amount: uint,
    validation-correct: bool
  }
)

;; Category statistics for dynamic difficulty
(define-map category-stats
  { category: (string-ascii 32) }
  {
    total-questions: uint,
    avg-success-rate: uint,
    total-stake-volume: uint,
    active-curators: uint
  }
)

;; =========================================================================
;; DATA VARIABLES
;; =========================================================================

(define-data-var next-question-id uint u1)
(define-data-var total-platform-revenue uint u0)
(define-data-var total-active-users uint u0)
(define-data-var contract-paused bool false)
(define-data-var min-reputation-threshold uint u100)

;; =========================================================================
;; UTILITY FUNCTIONS
;; =========================================================================

;; Calculate reputation-based multiplier (1.0 to 2.0x)
(define-read-only (calculate-reputation-multiplier (reputation uint))
  (let ((base-multiplier u100))
    (+ base-multiplier (/ reputation u10))
  )
)

;; Decay user reputation over time
(define-read-only (apply-reputation-decay (current-reputation uint) (blocks-since-activity uint))
  (if (> blocks-since-activity u1000) ;; ~1 week
    (/ (* current-reputation REPUTATION_DECAY_RATE) u100)
    current-reputation
  )
)

;; Validate stake amount
(define-read-only (is-valid-stake (amount uint))
  (and (>= amount MIN_STAKE) (<= amount MAX_STAKE))
)

;; Check if user is authorized curator
(define-read-only (is-authorized-curator (user principal))
  (match (map-get? user-profiles { user: user })
    profile (get curator-status profile)
    false
  )
)

;; Calculate platform fee
(define-read-only (calculate-platform-fee (amount uint))
  (/ (* amount PLATFORM_FEE) u10000)
)

;; Create default user profile
(define-read-only (create-default-profile)
  {
    reputation-score: u100,
    total-questions-answered: u0,
    correct-answers: u0,
    total-stake-earned: u0,
    total-stake-lost: u0,
    curator-status: false,
    last-activity-block: stacks-block-height,
    specialty-categories: (list "general" "science" "history" "sports" "technology")
  }
)

;; =========================================================================
;; QUESTION MANAGEMENT
;; =========================================================================

;; Submit a new trivia question (requires curator status)
(define-public (submit-question 
  (content-hash (buff 32))
  (category (string-ascii 32))
  (difficulty uint)
  (correct-answer-hash (buff 32))
)
  (let (
    (question-id (var-get next-question-id))
    (caller tx-sender)
    (current-block stacks-block-height)
  )
    ;; Validate inputs
    (asserts! (not (var-get contract-paused)) ERR_NOT_AUTHORIZED)
    (asserts! (is-authorized-curator caller) ERR_NOT_CURATOR)
    (asserts! (and (>= difficulty u1) (<= difficulty u5)) ERR_INVALID_DIFFICULTY)
    
    ;; Create question
    (map-set questions
      { question-id: question-id }
      {
        creator: caller,
        content-hash: content-hash,
        category: category,
        difficulty: difficulty,
        correct-answer-hash: correct-answer-hash,
        total-stake-pool: u0,
        correct-stake-pool: u0,
        incorrect-stake-pool: u0,
        creation-block: current-block,
        validation-block: u0,
        answer-deadline: (+ current-block ANSWER_PERIOD),
        is-validated: false,
        validator: none,
        answer-count: u0,
        correct-answer-count: u0
      }
    )
    
    ;; Update counters and return
    (var-set next-question-id (+ question-id u1))
    (ok question-id)
  )
)

;; Validate a question (community consensus mechanism)
(define-public (validate-question (question-id uint) (validation-stake uint))
  (let (
    (question (unwrap! (map-get? questions { question-id: question-id }) ERR_QUESTION_NOT_FOUND))
    (caller tx-sender)
    (current-block stacks-block-height)
  )
    ;; Validate conditions
    (asserts! (not (var-get contract-paused)) ERR_NOT_AUTHORIZED)
    (asserts! (is-authorized-curator caller) ERR_NOT_CURATOR)
    (asserts! (>= validation-stake MIN_CURATOR_STAKE) ERR_INSUFFICIENT_FUNDS)
    (asserts! (< current-block (+ (get creation-block question) QUESTION_VALIDATION_PERIOD)) ERR_QUESTION_EXPIRED)
    (asserts! (not (get is-validated question)) ERR_VALIDATION_PERIOD_ACTIVE)
    
    ;; Transfer validation stake
    (try! (stx-transfer? validation-stake caller (as-contract tx-sender)))
    
    ;; Record validation
    (map-set curator-validations
      { question-id: question-id, curator: caller }
      {
        validation-block: current-block,
        stake-amount: validation-stake,
        validation-correct: true
      }
    )
    
    ;; Update question status
    (map-set questions
      { question-id: question-id }
      (merge question {
        is-validated: true,
        validator: (some caller),
        validation-block: current-block
      })
    )
    
    (ok true)
  )
)

;; =========================================================================
;; GAME MECHANICS
;; =========================================================================

;; Submit an answer with stake
(define-public (submit-answer 
  (question-id uint)
  (answer-hash (buff 32))
  (stake-amount uint)
)
  (let (
    (question (unwrap! (map-get? questions { question-id: question-id }) ERR_QUESTION_NOT_FOUND))
    (caller tx-sender)
    (current-block stacks-block-height)
    (existing-answer (map-get? user-answers { question-id: question-id, user: caller }))
  )
    ;; Validate conditions
    (asserts! (not (var-get contract-paused)) ERR_NOT_AUTHORIZED)
    (asserts! (get is-validated question) ERR_QUESTION_NOT_VALIDATED)
    (asserts! (< current-block (get answer-deadline question)) ERR_QUESTION_EXPIRED)
    (asserts! (is-none existing-answer) ERR_ALREADY_ANSWERED)
    (asserts! (is-valid-stake stake-amount) ERR_INVALID_STAKE)
    
    ;; Transfer stake to contract
    (try! (stx-transfer? stake-amount caller (as-contract tx-sender)))
    
    ;; Record answer
    (map-set user-answers
      { question-id: question-id, user: caller }
      {
        answer-hash: answer-hash,
        stake-amount: stake-amount,
        block-height: current-block,
        is-correct: none,
        reward-claimed: false
      }
    )
    
    ;; Update question pools
    (map-set questions
      { question-id: question-id }
      (merge question {
        total-stake-pool: (+ (get total-stake-pool question) stake-amount),
        answer-count: (+ (get answer-count question) u1)
      })
    )
    
    (ok true)
  )
)

;; Reveal answers and process results
(define-public (reveal-answer 
  (question-id uint) 
  (user principal)
  (is-answer-correct bool)
)
  (let (
    (question (unwrap! (map-get? questions { question-id: question-id }) ERR_QUESTION_NOT_FOUND))
    (user-answer (unwrap! (map-get? user-answers { question-id: question-id, user: user }) ERR_INVALID_ANSWER))
    (current-block stacks-block-height)
  )
    ;; Validate conditions
    (asserts! (not (var-get contract-paused)) ERR_NOT_AUTHORIZED)
    (asserts! (>= current-block (get answer-deadline question)) ERR_VALIDATION_PERIOD_ACTIVE)
    (asserts! (is-eq tx-sender (get creator question)) ERR_NOT_AUTHORIZED)
    (asserts! (is-none (get is-correct user-answer)) ERR_ALREADY_ANSWERED)
    
    ;; Update answer correctness
    (map-set user-answers
      { question-id: question-id, user: user }
      (merge user-answer { is-correct: (some is-answer-correct) })
    )
    
    ;; Update question pools based on correctness
    (if is-answer-correct
      (map-set questions
        { question-id: question-id }
        (merge question {
          correct-stake-pool: (+ (get correct-stake-pool question) (get stake-amount user-answer)),
          correct-answer-count: (+ (get correct-answer-count question) u1)
        })
      )
      (map-set questions
        { question-id: question-id }
        (merge question {
          incorrect-stake-pool: (+ (get incorrect-stake-pool question) (get stake-amount user-answer))
        })
      )
    )
    
    (ok true)
  )
)

;; =========================================================================
;; REWARD DISTRIBUTION
;; =========================================================================

;; Claim rewards for correct answers
(define-public (claim-reward (question-id uint))
  (let (
    (question (unwrap! (map-get? questions { question-id: question-id }) ERR_QUESTION_NOT_FOUND))
    (user-answer (unwrap! (map-get? user-answers { question-id: question-id, user: tx-sender }) ERR_INVALID_ANSWER))
    (caller tx-sender)
  )
    ;; Validate conditions
    (asserts! (not (var-get contract-paused)) ERR_NOT_AUTHORIZED)
    (asserts! (is-some (get is-correct user-answer)) ERR_VALIDATION_PERIOD_ACTIVE)
    (asserts! (default-to false (get is-correct user-answer)) ERR_INVALID_ANSWER)
    (asserts! (not (get reward-claimed user-answer)) ERR_REWARD_ALREADY_CLAIMED)
    
    ;; Calculate reward
    (let (
      (user-stake (get stake-amount user-answer))
      (total-incorrect-stake (get incorrect-stake-pool question))
      (total-correct-stake (get correct-stake-pool question))
      (user-profile (default-to (create-default-profile) (map-get? user-profiles { user: caller })))
      (reputation-multiplier (calculate-reputation-multiplier (get reputation-score user-profile)))
      (base-reward (if (> total-correct-stake u0)
                     (/ (* total-incorrect-stake user-stake) total-correct-stake)
                     u0))
      (final-reward (/ (* base-reward reputation-multiplier) u100))
      (platform-fee (calculate-platform-fee final-reward))
      (net-reward (- (+ user-stake final-reward) platform-fee))
    )
      ;; Transfer reward
      (try! (as-contract (stx-transfer? net-reward tx-sender caller)))
      
      ;; Update platform revenue
      (var-set total-platform-revenue (+ (var-get total-platform-revenue) platform-fee))
      
      ;; Mark reward as claimed
      (map-set user-answers
        { question-id: question-id, user: caller }
        (merge user-answer { reward-claimed: true })
      )
      
      (ok net-reward)
    )
  )
)

;; =========================================================================
;; USER PROFILE MANAGEMENT
;; =========================================================================

;; Update user profile after game activity
(define-public (update-user-profile (user principal) (questions-answered uint) (correct-answers uint))
  (let (
    (current-profile (default-to (create-default-profile) (map-get? user-profiles { user: user })))
    (new-reputation (+ (get reputation-score current-profile) (* correct-answers u10)))
  )
    (map-set user-profiles
      { user: user }
      (merge current-profile {
        total-questions-answered: (+ (get total-questions-answered current-profile) questions-answered),
        correct-answers: (+ (get correct-answers current-profile) correct-answers),
        reputation-score: new-reputation,
        last-activity-block: stacks-block-height
      })
    )
    (ok true)
  )
)

;; Apply to become a curator
(define-public (apply-for-curator-status)
  (let (
    (caller tx-sender)
    (current-profile (default-to (create-default-profile) (map-get? user-profiles { user: caller })))
  )
    ;; Check reputation threshold
    (asserts! (>= (get reputation-score current-profile) (var-get min-reputation-threshold)) ERR_INSUFFICIENT_REPUTATION)
    (asserts! (>= (get correct-answers current-profile) u10) ERR_INSUFFICIENT_REPUTATION)
    
    ;; Transfer curator stake
    (try! (stx-transfer? MIN_CURATOR_STAKE caller (as-contract tx-sender)))
    
    ;; Update curator status
    (map-set user-profiles
      { user: caller }
      (merge current-profile { curator-status: true })
    )
    
    (ok true)
  )
)

;; =========================================================================
;; GOVERNANCE & ADMIN FUNCTIONS
;; =========================================================================

;; Emergency pause mechanism
(define-public (toggle-contract-pause)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (var-set contract-paused (not (var-get contract-paused)))
    (ok (var-get contract-paused))
  )
)

;; Update minimum reputation threshold
(define-public (update-min-reputation (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (var-set min-reputation-threshold new-threshold)
    (ok true)
  )
)

;; Withdraw platform fees (owner only)
(define-public (withdraw-platform-fees (amount uint))
  (let (
    (current-revenue (var-get total-platform-revenue))
  )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (asserts! (<= amount current-revenue) ERR_INSUFFICIENT_FUNDS)
    
    (try! (as-contract (stx-transfer? amount tx-sender CONTRACT_OWNER)))
    (var-set total-platform-revenue (- current-revenue amount))
    
    (ok amount)
  )
)

;; =========================================================================
;; READ-ONLY FUNCTIONS
;; =========================================================================

;; Get question details
(define-read-only (get-question-details (question-id uint))
  (map-get? questions { question-id: question-id })
)

;; Get user answer
(define-read-only (get-user-answer (question-id uint) (user principal))
  (map-get? user-answers { question-id: question-id, user: user })
)

;; Get user profile
(define-read-only (get-user-profile (user principal))
  (map-get? user-profiles { user: user })
)

;; Get category statistics
(define-read-only (get-category-stats (category (string-ascii 32)))
  (map-get? category-stats { category: category })
)

;; Calculate potential reward for a stake
(define-read-only (calculate-potential-reward (question-id uint) (stake-amount uint))
  (let (
    (question (unwrap! (map-get? questions { question-id: question-id }) (err u0)))
    (total-pool (get total-stake-pool question))
  )
    (if (> total-pool u0)
      (ok (/ (* stake-amount total-pool) (+ total-pool stake-amount)))
      (ok u0)
    )
  )
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-questions: (- (var-get next-question-id) u1),
    total-platform-revenue: (var-get total-platform-revenue),
    total-active-users: (var-get total-active-users),
    contract-paused: (var-get contract-paused),
    min-reputation-threshold: (var-get min-reputation-threshold)
  }
)

;; Check if user can become curator
(define-read-only (can-become-curator (user principal))
  (let (
    (profile (map-get? user-profiles { user: user }))
  )
    (match profile
      user-profile (and 
        (>= (get reputation-score user-profile) (var-get min-reputation-threshold))
        (>= (get correct-answers user-profile) u10)
        (not (get curator-status user-profile))
      )
      false
    )
  )
)