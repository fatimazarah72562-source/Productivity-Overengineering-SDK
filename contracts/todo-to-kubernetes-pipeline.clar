;; todo-to-kubernetes-pipeline
;; Bootstraps a Helm chart every time you remember milk
;; Because simple tasks deserve complex infrastructure

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-status (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-invalid-priority (err u105))

;; Data Variables
(define-data-var task-counter uint u0)
(define-data-var pipeline-counter uint u0)
(define-data-var deployment-counter uint u0)

;; Data Maps
(define-map tasks
    { task-id: uint }
    {
        description: (string-ascii 256),
        priority: uint,
        creator: principal,
        created-at: uint,
        status: (string-ascii 20),
        pipeline-id: (optional uint)
    }
)

(define-map pipelines
    { pipeline-id: uint }
    {
        task-id: uint,
        helm-chart-name: (string-ascii 64),
        namespace: (string-ascii 64),
        release-name: (string-ascii 64),
        created-at: uint,
        status: (string-ascii 20),
        replicas: uint,
        resource-tier: (string-ascii 20)
    }
)

(define-map deployments
    { deployment-id: uint }
    {
        pipeline-id: uint,
        deployed-at: uint,
        deployment-status: (string-ascii 20),
        pods-running: uint,
        cpu-allocated: uint,
        memory-allocated: uint,
        deployer: principal
    }
)

(define-map helm-charts
    { chart-name: (string-ascii 64) }
    {
        version: (string-ascii 16),
        repository: (string-ascii 128),
        maintainer: principal,
        created-at: uint
    }
)

(define-map task-metadata
    { task-id: uint }
    {
        tags: (list 5 (string-ascii 32)),
        estimated-duration: uint,
        complexity-score: uint,
        dependencies: (list 3 uint)
    }
)

;; Public Functions

;; Register a new task that will trigger pipeline creation
(define-public (register-task (description (string-ascii 256)) (priority uint))
    (let
        (
            (task-id (+ (var-get task-counter) u1))
        )
        (asserts! (<= priority u5) err-invalid-priority)
        (map-set tasks
            { task-id: task-id }
            {
                description: description,
                priority: priority,
                creator: tx-sender,
                created-at: burn-block-height,
                status: "registered",
                pipeline-id: none
            }
        )
        (var-set task-counter task-id)
        (ok task-id)
    )
)

;; Create a Kubernetes pipeline for a task
(define-public (create-pipeline (task-id uint))
    (let
        (
            (task (unwrap! (map-get? tasks { task-id: task-id }) err-not-found))
            (pipeline-id (+ (var-get pipeline-counter) u1))
            (helm-name (generate-helm-name task-id))
            (namespace (generate-namespace task-id))
        )
        (asserts! (is-eq (get creator task) tx-sender) err-unauthorized)
        (asserts! (is-eq (get status task) "registered") err-invalid-status)
        
        (map-set pipelines
            { pipeline-id: pipeline-id }
            {
                task-id: task-id,
                helm-chart-name: helm-name,
                namespace: namespace,
                release-name: (concat-release-name task-id),
                created-at: burn-block-height,
                status: "initializing",
                replicas: (calculate-replicas (get priority task)),
                resource-tier: (determine-resource-tier (get priority task))
            }
        )
        
        (map-set tasks
            { task-id: task-id }
            (merge task { status: "pipeline-created", pipeline-id: (some pipeline-id) })
        )
        
        (var-set pipeline-counter pipeline-id)
        (ok pipeline-id)
    )
)

;; Deploy the pipeline to Kubernetes cluster
(define-public (deploy-pipeline (pipeline-id uint))
    (let
        (
            (pipeline (unwrap! (map-get? pipelines { pipeline-id: pipeline-id }) err-not-found))
            (task (unwrap! (map-get? tasks { task-id: (get task-id pipeline) }) err-not-found))
            (deployment-id (+ (var-get deployment-counter) u1))
        )
        (asserts! (is-eq (get creator task) tx-sender) err-unauthorized)
        (asserts! (is-eq (get status pipeline) "initializing") err-invalid-status)
        
        (map-set deployments
            { deployment-id: deployment-id }
            {
                pipeline-id: pipeline-id,
                deployed-at: burn-block-height,
                deployment-status: "deploying",
                pods-running: u0,
                cpu-allocated: (get-cpu-allocation (get resource-tier pipeline)),
                memory-allocated: (get-memory-allocation (get resource-tier pipeline)),
                deployer: tx-sender
            }
        )
        
        (map-set pipelines
            { pipeline-id: pipeline-id }
            (merge pipeline { status: "deployed" })
        )
        
        (var-set deployment-counter deployment-id)
        (ok deployment-id)
    )
)

;; Update deployment status and pod count
(define-public (update-deployment-status (deployment-id uint) (new-status (string-ascii 20)) (pods uint))
    (let
        (
            (deployment (unwrap! (map-get? deployments { deployment-id: deployment-id }) err-not-found))
        )
        (asserts! (is-eq (get deployer deployment) tx-sender) err-unauthorized)
        
        (map-set deployments
            { deployment-id: deployment-id }
            (merge deployment { deployment-status: new-status, pods-running: pods })
        )
        (ok true)
    )
)

;; Register a Helm chart
(define-public (register-helm-chart (chart-name (string-ascii 64)) (version (string-ascii 16)) (repository (string-ascii 128)))
    (begin
        (asserts! (is-none (map-get? helm-charts { chart-name: chart-name })) err-already-exists)
        
        (map-set helm-charts
            { chart-name: chart-name }
            {
                version: version,
                repository: repository,
                maintainer: tx-sender,
                created-at: burn-block-height
            }
        )
        (ok true)
    )
)

;; Add metadata to a task
(define-public (add-task-metadata 
    (task-id uint) 
    (tags (list 5 (string-ascii 32)))
    (duration uint)
    (complexity uint)
    (deps (list 3 uint))
)
    (let
        (
            (task (unwrap! (map-get? tasks { task-id: task-id }) err-not-found))
        )
        (asserts! (is-eq (get creator task) tx-sender) err-unauthorized)
        
        (map-set task-metadata
            { task-id: task-id }
            {
                tags: tags,
                estimated-duration: duration,
                complexity-score: complexity,
                dependencies: deps
            }
        )
        (ok true)
    )
)

;; Scale pipeline replicas
(define-public (scale-pipeline (pipeline-id uint) (new-replicas uint))
    (let
        (
            (pipeline (unwrap! (map-get? pipelines { pipeline-id: pipeline-id }) err-not-found))
            (task (unwrap! (map-get? tasks { task-id: (get task-id pipeline) }) err-not-found))
        )
        (asserts! (is-eq (get creator task) tx-sender) err-unauthorized)
        (asserts! (<= new-replicas u10) err-invalid-priority)
        
        (map-set pipelines
            { pipeline-id: pipeline-id }
            (merge pipeline { replicas: new-replicas })
        )
        (ok true)
    )
)

;; Read-only functions

(define-read-only (get-task (task-id uint))
    (map-get? tasks { task-id: task-id })
)

(define-read-only (get-pipeline (pipeline-id uint))
    (map-get? pipelines { pipeline-id: pipeline-id })
)

(define-read-only (get-deployment (deployment-id uint))
    (map-get? deployments { deployment-id: deployment-id })
)

(define-read-only (get-helm-chart (chart-name (string-ascii 64)))
    (map-get? helm-charts { chart-name: chart-name })
)

(define-read-only (get-task-metadata (task-id uint))
    (map-get? task-metadata { task-id: task-id })
)

(define-read-only (get-task-counter)
    (ok (var-get task-counter))
)

(define-read-only (get-pipeline-counter)
    (ok (var-get pipeline-counter))
)

(define-read-only (get-deployment-counter)
    (ok (var-get deployment-counter))
)

;; Private helper functions

(define-private (generate-helm-name (task-id uint))
    "task-helm-chart"
)

(define-private (generate-namespace (task-id uint))
    "productivity-ns"
)

(define-private (concat-release-name (task-id uint))
    "task-release"
)

(define-private (calculate-replicas (priority uint))
    (if (<= priority u2)
        u5
        (if (<= priority u4)
            u3
            u1
        )
    )
)

(define-private (determine-resource-tier (priority uint))
    (if (<= priority u2)
        "high"
        (if (<= priority u4)
            "medium"
            "low"
        )
    )
)

(define-private (get-cpu-allocation (tier (string-ascii 20)))
    (if (is-eq tier "high")
        u4000
        (if (is-eq tier "medium")
            u2000
            u1000
        )
    )
)

(define-private (get-memory-allocation (tier (string-ascii 20)))
    (if (is-eq tier "high")
        u8192
        (if (is-eq tier "medium")
            u4096
            u2048
        )
    )
)

