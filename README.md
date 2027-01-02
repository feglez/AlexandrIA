# AlexandrIA - a curated private cloud library

[![CI](https://github.com/feglez/AlexandrIA/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/feglez/AlexandrIA/actions/workflows/ci.yml)
[![CD](https://github.com/feglez/AlexandrIA/actions/workflows/cd.yml/badge.svg?branch=main)](https://github.com/feglez/AlexandrIA/actions/workflows/cd.yml)

> Cloud-native business layer on top of a self-hosted **Nextcloud**, running on a **Raspberry Pi 4** as an on-premises private cloud (K3s).
>
> Lab project for *Cloud Computing: Fundamentals and Infrastructures* (2026-27). **Current status: Hito 4 - continuous deployment, drift audit, least privilege and GDPR.** The platform runs on the Raspberry Pi's K3s cluster, provisioned with Terraform (section 10). Each merge to `main` that passes CI is deployed to it after a drift audit (section 12), by an account limited to what a deployment needs (section 13). Section 14 says where the personal data is and what the outside services see.

## Table of contents

1. [Domain description](#1-domain-description)
2. [Cloud justification - NIST SP 800-145](#2-cloud-justification---nist-sp-800-145)
3. [Cloud actors - NIST SP 500-292](#3-cloud-actors---nist-sp-500-292)
4. [Architecture](#4-architecture)
5. [REST API specification](#5-rest-api-specification)
6. [Engineering workflow](#6-engineering-workflow)
7. [Local environment](#7-local-environment)
8. [Container images](#8-container-images)
9. [Continuous integration](#9-continuous-integration)
10. [Infrastructure as code](#10-infrastructure-as-code)
11. [Reconciler pattern: a drift experiment](#11-reconciler-pattern-a-drift-experiment)
12. [Continuous deployment](#12-continuous-deployment)
13. [Security: secrets and least privilege](#13-security-secrets-and-least-privilege)
14. [Data protection (GDPR)](#14-data-protection-gdpr)

---

## 1. Domain description

### 1.1 The problem

A household, or a small team, keeps a steady flow of important documents: invoices, contracts, warranties, appliance manuals, medical reports, school paperwork and tax returns. These documents end up spread across phones, laptops, e-mail attachments and commercial cloud drives, which causes four problems:

1. **Data sovereignty.** Documents full of personal data are stored on third-party infrastructure, under someone else's terms.
2. **Disorganised shared folders.** Shared folders fill up with duplicates, files in the wrong place or format and files nobody needs. Since nobody looks after them, nobody relies on them.
3. **Documents are hard to find.** Searching by file name or keyword does not help when you remember neither, for example when you want to know *"when does the washing machine warranty expire?"*.
4. **No visibility of usage.** One member can fill the shared disk, and there is no way to know who uses what or how to split the running costs.

Self-hosting **Nextcloud** solves the first problem, since it provides storage, sync, sharing, user accounts and clients for every platform. It does not solve the other three. Nextcloud is a file sync-and-share platform with no moderation workflow for a shared collection; its built-in search works on names and keywords (its full-text and AI search options depend on extra back-ends that are too heavy for a Raspberry Pi that already runs everything else); and its quotas limit each user's personal space, but not what each member adds to a space owned by another account.

### 1.2 The solution

**AlexandrIA** adds a business layer on top of a self-hosted Nextcloud to manage a shared family library: new files are checked and reviewed before they are published, the documents can be queried in natural language, and usage is measured per member. Nextcloud remains the storage and identity platform, and three microservices implement the business logic through Nextcloud's APIs:

| Service | Responsibility |
|---|---|
| **watchman** | Curation workflow: every contribution to the shared library goes through automatic checks (size, real file type, blocked types, duplicates, quota) and, when the policy requires it, a curator's approval. |
| **librarian** | RAG (retrieval-augmented generation) service: it indexes the library's documents and answers questions about them in natural language. For each question it retrieves the most relevant passages with an embedding model and passes them to a small language model running on the Pi, which writes the answer and cites the documents it used. Documents and answers never leave the household. It also offers plain semantic search, which returns the passages without generating an answer. |
| **observer** | Usage metering: tracks storage, contributions, submissions, searches and questions per member, enforces contribution quotas and produces a monthly report that splits running costs by actual usage. |

**The shared library.** The `Library` folder is owned by a Nextcloud service account and shared read-only with the members' group, so the only way to add a file to it is through watchman. Personal folders are regular Nextcloud storage and are not moderated.

### 1.3 Roles

These roles are used in the use cases and in the user stories of the backlog. They describe who does what in the domain; section 3 maps them to the NIST cloud actors (members and curators are cloud consumers, and the operator is the cloud provider).

| Role | Description |
|---|---|
| **Member** | Household member with a Nextcloud account. Uses personal storage, reads the library, submits files, searches and asks questions. |
| **Curator** | Member of the `curators` Nextcloud group. Reviews submissions and defines moderation policies and quotas. |
| **Operator** | Owner of the Raspberry Pi. Provisions, deploys and monitors the platform. |
| **Developer** | Builds and maintains AlexandrIA's services and repository. |

### 1.4 Main use cases

| ID | Use case | Actor | Service |
|---|---|---|---|
| UC-01 | Submit a file to the shared library | Member | watchman |
| UC-02 | Review (approve / reject) pending submissions | Curator | watchman |
| UC-03 | Track my submissions and get notified of decisions | Member | watchman |
| UC-04 | Configure moderation policies (limits, blocked types, trusted groups) | Curator | watchman |
| UC-05 | Ask a question about the library and get an answer with its sources | Member | librarian |
| UC-06 | Search the library by meaning (semantic search) | Member | librarian |
| UC-07 | Keep the search index in sync with the library | Automatic (event-driven) | librarian |
| UC-08 | Check my storage usage and remaining quota | Member | observer |
| UC-09 | Set contribution quotas and get the monthly cost-split report | Curator | observer |
| UC-10 | Use Nextcloud as usual (personal files, sync clients, sharing) | Member | Nextcloud |

The initial backlog with the user stories, acceptance criteria and technical tasks is in [`docs/backlog/`](docs/backlog) and is published as GitHub Issues labelled `user-story`.

### 1.5 Submission life cycle

Each submission handled by watchman follows this life cycle:

```mermaid
stateDiagram-v2
    [*] --> checking: member submits file
    checking --> approved: checks pass, auto-approve rule matches
    checking --> pending_review: checks pass, policy requires review
    checking --> rejected: a check fails (size, type, duplicate, quota)
    pending_review --> approved: curator approves
    pending_review --> rejected: curator rejects (reason required)
    pending_review --> withdrawn: member withdraws
    approved --> published: file moved into the library
    approved --> failed: move failed after retries
    failed --> approved: operator retries
    published --> [*]
    rejected --> [*]
    withdrawn --> [*]
```

---

## 2. Cloud justification - NIST SP 800-145

**Service model.** For members, AlexandrIA is **SaaS**: they use file storage, curation, search, questions and usage reports through a browser, the Nextcloud apps or the REST API, without managing anything underneath. Internally, the K3s cluster on the Raspberry Pi works as the **PaaS/IaaS** layer that the operator manages.

**Deployment model.** **Private cloud, on-premises**: the infrastructure is provisioned for the exclusive use of a single organisation (the household) with several consumers (its members), and that organisation owns, manages and operates it.

| Essential characteristic | How AlexandrIA uses it | Limitations |
|---|---|---|
| **On-demand self-service** | Members get storage, submit files, search, ask questions, check their quota and create app passwords for API access without any human interaction with the provider. The operator provisions and updates the whole platform declaratively (Terraform + CI/CD), with no manual steps. The curator's approval is one of the library's business rules and has nothing to do with provisioning resources. | Creating a new member account still needs an administrator. |
| **Broad network access** | Everything is reachable over HTTPS from the Internet, through Tailscale Funnel and without opening ports at home, and from the LAN. Many kinds of clients can use it: web browsers, the Nextcloud desktop and mobile apps, the WebDAV clients built into operating systems and scripts using the REST API. | Throughput is limited by the upload bandwidth of the home connection. Funnel is still in beta and applies bandwidth limits that Tailscale does not publish, which can slow down large syncs. |
| **Resource pooling** | All members share one pool of compute, memory and disk. Nextcloud, the three services, the language model and the databases run on the same node; the K3s scheduler places the pods; a single PostgreSQL instance holds a separate database per service; and members use the shared disk without knowing where their files are physically stored. | There is a single physical node, so resources are not pooled across sites or availability zones. |
| **Rapid elasticity** | The three services are stateless Deployments with a HorizontalPodAutoscaler, so their replicas scale out and back in with the load (for example, when many searches arrive at once, since computing embeddings is CPU-bound). Work that cannot run in parallel on the Pi is queued: new uploads are indexed asynchronously through an event stream, and questions wait in a queue and are answered one at a time, so a burst of requests makes answers take longer but does not overload the node. Storage can grow by expanding volumes or adding disks. | Elasticity is limited by one Raspberry Pi: 4 cores and 8 GB of RAM shared by Nextcloud, the databases, K3s, the services and the language model. Generating an answer uses most of the CPU, so only one question is answered at a time. Scaling beyond the Pi means adding more Pis as K3s agent nodes, which is not instantaneous. |
| **Measured service** | observer records, per member and per month, personal storage, bytes contributed to the library, submissions, searches and questions. It enforces contribution quotas, shows each member their own usage (`GET /usage/me`) and produces a report that splits the running cost of the NAS according to usage (showback). Kubernetes metrics (CPU and RAM per pod) feed the autoscaler. | The cost split is informative (showback); nobody is actually charged. |

---

## 3. Cloud actors - NIST SP 500-292

| Actor | Who in AlexandrIA | Responsibilities |
|---|---|---|
| **Cloud Consumer** | The household members and curators (SaaS consumers). | Use storage, curation, search, questions and usage reports, and accept the household's usage policy (quotas and moderation rules). |
| **Cloud Provider** | Me, the student, as operator and owner of the Raspberry Pi. | I deploy the private cloud, orchestrate it (K3s on the Pi), manage it (provisioning with Terraform, CI/CD, monitoring) and take care of security and privacy (GDPR, least privilege, backups). |
| **Cloud Broker** | The organisation that develops AlexandrIA. It acts as a **service intermediation** broker: it does not provide the storage service itself, which comes from Nextcloud, but builds on it the capabilities Nextcloud lacks (curation, RAG and usage metering) and exposes them through a single API. | Manage how consumers use the underlying storage service and add value to it. |
| **Cloud Auditor** | Covered only in part. The course instructor evaluates each milestone, and the CI/CD pipeline automatically checks every change (linters, tests, image builds) and looks for infrastructure drift (`terraform plan -detailed-exitcode`) before each deployment. | Check that the project meets the course requirements and that the running infrastructure matches its declared state. A formal cloud auditor would also carry out independent security and privacy assessments, verify performance against an SLA and check compliance with standards such as ISO/IEC 27001, which this project does not do. |
| **Cloud Carrier** | My home Internet provider and Tailscale, whose Funnel relays carry the encrypted traffic between the Internet and the Pi; on the client side, the members' home and mobile providers. | Connectivity and transport between consumers and provider. |

In this project I take on several of these roles at the same time: provider and, as the developer of AlexandrIA, broker.

### 3.1 Economic impact

The private cloud replaces a recurring operating expense (a commercial cloud storage subscription) with a small capital expense and very low operating costs.

> Figures are approximate market prices and typical consumption values (October 2026).

| Item | Type | Approx. cost |
|---|---|---|
| Raspberry Pi 4 Model B (8 GB) + power supply + case | CAPEX (already owned) | ≈ €100 |
| 1 TB USB SSD | CAPEX (already owned) | ≈ €70 |
| Electricity: ≈ 5 W average (Pi 4 + SSD, mostly idle) × 8,760 h ≈ 44 kWh/year at ≈ €0.19/kWh (regulated tariff, taxes included) | OPEX | ≈ €8/year |
| Internet connection | OPEX (already paid for other uses, so the marginal cost is €0) | €0 |
| Tailscale, container registry, CI minutes (free plans, public repository) | OPEX | €0 |

With the hardware amortised over 3 years, the platform costs about **€65 a year (about €5.40 a month) for the whole household**. A commercial family plan with around 2 TB of storage typically costs around €100 a year, and more if extra space is needed. The private cloud pays for itself in about two years, and since the hardware is already owned, the extra cost of running it is mostly electricity.

**Impact on each actor:**

- Consumers do not pay per use. observer splits the fixed monthly cost according to the storage each member uses, so members who store more pay a larger share, as they would with the pay-per-use model of a public cloud.
- As the provider, I pay for the hardware up front and take the risk of a failure (replacement cost and possible data loss, so backups are a priority, although none is made yet: 14.5). The time spent running the platform is not included in the figures above, and it is the main cost of self-hosting.
- The broker's services run on the same hardware, so they add no infrastructure cost.
- The carriers cost nothing extra (the home connection is already paid for and Funnel is free), but they offer no SLA: an outage or the limited upload bandwidth directly affects availability and performance.
- Automated auditing uses free CI minutes for public repositories.

Overall, the household gains control over its data and low running costs in exchange for having no SLA: availability depends on the home power supply and Internet connection, and durability depends on keeping backups.

---

## 4. Architecture

### 4.1 Overview

The architecture is shown in two diagrams: the first one shows how requests reach the platform and where each component runs, and the second one shows how the components communicate.

**Deployment and request routing.** Everything inside the outer box runs on the Raspberry Pi, at home in Spain (EU). The inner boxes are the two Kubernetes namespaces: `alexandria` for the applications, with Nextcloud's files, and `alexandria-data` for PostgreSQL and Redis.

```mermaid
%%{init: {"flowchart": {"wrappingWidth": 400}}}%%
flowchart BT
    CL["Clients<br/>web browser · Nextcloud apps · API clients"]
    FUN["Tailscale Funnel relays<br/>Internet edge, cannot decrypt traffic"]

    subgraph pi["Raspberry Pi 4 · K3s"]
        TS["Tailscale ingress proxy<br/>TLS termination · path routing"]

        subgraph apps["alexandria"]
            FS[("Nextcloud files<br/>USB SSD")]
            NC["Nextcloud"]
            WM["watchman"]
            LB["librarian (RAG)"]
            OB["observer"]
            LLM["LLM runtime"]
        end

        subgraph data["alexandria-data"]
            PG[("PostgreSQL + pgvector")]
            RD[("Redis")]
        end
    end

    CL -->|HTTPS| FUN
    FUN -->|"encrypted TLS stream"| TS
    TS -->|"/"| NC
    TS -->|"/api/v1/submissions<br/>/collections, /policies"| WM
    TS -->|"/api/v1/search<br/>/questions, /documents<br/>/reindex"| LB
    TS -->|"/api/v1/usage<br/>/quotas, /reports"| OB
    NC ~~~ PG
    NC ~~~ RD
```

**Communication between components.** Each arrow starts at the component that opens the communication and shows the protocol it uses. Section 4.3 describes each interaction.

```mermaid
flowchart TB
    WM["watchman"]
    NC["Nextcloud"]
    OB["observer"]
    LB["librarian (RAG)"]
    LLM["LLM runtime (Ollama)"]
    RD[("Redis")]
    PG[("PostgreSQL + pgvector")]
    FS[("Nextcloud files · USB SSD")]

    WM -->|"WebDAV, OCS v2"| NC
    NC -.->|webhooks| WM
    WM -->|"REST: quota check"| OB
    LB -->|WebDAV| NC
    OB -->|"OCS v2"| NC
    LB -->|HTTP| LLM
    WM -->|"Streams: publish"| RD
    RD -->|"Streams: consume"| LB
    RD -->|"Streams: consume"| OB
    WM -->|SQL| PG
    LB -->|"SQL, vectors"| PG
    OB -->|SQL| PG
    NC -->|SQL| PG
    NC -->|"cache, locks"| RD
    NC -->|"file I/O"| FS
```

### 4.2 Components

| Component | Technology | Responsibility | State |
|---|---|---|---|
| Nextcloud | Official `nextcloud` image (arm64), version ≥ 30 for the `webhook_listeners` app | File storage, sync, sharing, identity (users, groups, app passwords), notifications, file-event webhooks, web UI | Files on the SSD volume; metadata in PostgreSQL |
| watchman | Python, FastAPI | Submission workflow, automatic checks, moderation policies, curator decisions; single entry point for Nextcloud file-event webhooks, which it republishes as domain events | `watchman` DB (submissions, history, policies) |
| librarian | Python, FastAPI, [fastembed](https://github.com/qdrant/fastembed) (ONNX Runtime) with `paraphrase-multilingual-MiniLM-L12-v2` (384 dimensions, multilingual because household documents are mostly in Spanish) | RAG: text extraction, chunking, embeddings, retrieval, answer generation through the LLM runtime (one question at a time, from a queue), semantic search, index maintenance | `librarian` DB (documents, chunks, vectors via pgvector, questions and answers) |
| LLM runtime | [Ollama](https://ollama.com) (arm64) with a small multilingual instruct model (about 0.5-1.5B parameters, quantised, for example Qwen2.5 1.5B Instruct) | Generates answers from the passages retrieved by librarian; only reachable from librarian | Model files on the SSD volume |
| observer | Python, FastAPI | Usage ledger, quotas, monthly cost-split reports | `observer` DB (usage events, aggregates, quotas, storage snapshots) |
| PostgreSQL + pgvector | `pgvector/pgvector` image (pinned tag, e.g. `pg17`) | Relational persistence and vector similarity search; one database and one role per service | Volume on the SSD |
| Redis | Official image | Nextcloud cache and file locking; event stream between services; short-lived auth cache | In memory (with persistence for the stream) |
| Tailscale operator and ingress proxy | Tailscale Kubernetes operator (replaces the Traefik ingress that K3s installs by default) | Public HTTPS entry point through Funnel, TLS termination inside the cluster and path routing to Nextcloud or to each service; `/internal/*` is never exposed | - |

**Nextcloud accounts used by the services.** Services act on Nextcloud through a dedicated service account that owns the `Library` and quarantine folders. Sending notifications and registering webhooks require Nextcloud admin rights, so this account is an admin and its app password is stored as a Kubernetes Secret. observer only reads other members' storage usage, so it uses a separate account that is a *group sub-admin* of the members' group (least privilege).

**Common service stack:** Python 3.13, FastAPI, Pydantic v2, SQLAlchemy 2 (async) + Alembic, httpx (Nextcloud client), redis-py (Streams), pytest, ruff, uv. All components run on `linux/arm64` (the Raspberry Pi).

### 4.3 Communication

| From → To | Protocol | Style | Purpose |
|---|---|---|---|
| Clients → platform | HTTPS through Tailscale Funnel (TLS is terminated by the ingress proxy inside the cluster; the Funnel relays cannot decrypt the traffic) | Sync | Web UI, Nextcloud clients (WebDAV), REST API |
| watchman → Nextcloud | WebDAV over HTTP | Sync | Upload to quarantine, `MOVE` into the library (no request body, so the file is not uploaded again), `DELETE` |
| services → Nextcloud | OCS API v2 (`/ocs/v2.php/...`, JSON) | Sync | Validate credentials and read groups (`/cloud/user`), send notifications (`/apps/notifications/api/v3/admin_notifications/{user}`), read storage usage (`/cloud/users/{user}`) |
| Nextcloud → watchman | HTTP webhooks (`webhook_listeners` app, shared-secret header) | Async (delivered by Nextcloud background jobs) | Files renamed or deleted directly in Nextcloud (for example, a curator tidying the library from the web UI) |
| watchman → observer | REST/JSON (internal endpoint) | Sync, with timeout and fail-safe | Quota check before accepting a submission |
| librarian → LLM runtime | HTTP/JSON (Ollama API) | Sync, from a single background worker | Generate an answer from the retrieved passages |
| watchman → librarian, observer | Redis Streams (consumer groups, at-least-once) | Async | Domain events: `submission.created`, `submission.decided`, `file.published`, `file.renamed`, `file.removed` |
| librarian → observer | Redis Streams | Async | `search.performed` and `question.answered` usage events |
| services → PostgreSQL | PostgreSQL wire protocol | Sync | Each service owns its database; no service reads another's tables |

Nextcloud delivers webhooks from background jobs (every ~5 minutes with cron, or in near real time with a dedicated background-job worker; compose runs one, 7.2). The main flow does not depend on them: publications are events emitted by watchman itself. Nextcloud does not send a failed call again, so librarian also compares its index with the library now and then (5.3).

**Event envelope** (one stream, `alexandria.events`; each stream entry holds the envelope as JSON in a field named `event`):

```json
{
  "id": "01JB8Z6M3Q7W2V5N9K4T0XR1HC",
  "type": "file.published",
  "occurred_at": "2026-10-19T17:45:02Z",
  "actor": "carol",
  "data": {
    "submission_id": "sub_01JB8Z5Y0F",
    "path": "Library/Manuals/washing-machine-warranty.pdf",
    "collection": "Manuals",
    "file_id": 4182,
    "size_bytes": 482133,
    "mime_type": "application/pdf",
    "sha256": "9f2c1e...",
    "submitted_by": "alice"
  }
}
```

watchman emits `file.published` once the file is in the library, with the curator who approved it as `actor` (`watchman` when the moderation policy approved it automatically). `submission.decided` has the curator as `actor`, and its `data` holds `submission_id`, `decision` (`approved` or `rejected`), `reason`, `filename`, `collection` and `submitted_by`. librarian emits `search.performed` for every search that gets an answer, with the member who searched as `actor`; its `data` holds `k`, `collection` and the number of `results`, but not the query. It emits `question.answered` for every question it answers (also when the answer is that the information was not found), with the member who asked as `actor`, even though the answer comes later; its `data` holds `question_id`, `collection` and the number of `sources`, but not the question. A question that fails emits nothing.

watchman emits `file.renamed` and `file.removed` when Nextcloud's webhooks tell it that a file it published was moved or deleted; a folder counts for every published file inside it, and a file moved out of the collections of the library counts as removed. Their `data` holds `file_id`, `path` (the new one for `file.renamed`, which also has `old_path`), `collection`, `size_bytes`, `submitted_by` and `submission_id`, and their `actor` is the Nextcloud account that made the change. Changes to other files, like watchman's own moves out of the quarantine, emit nothing.

librarian reads the stream in its own consumer group: it indexes the files of `file.published` and follows `file.renamed` and `file.removed` (5.3).

observer reads the stream in its own consumer group and records the usage of each member per month (UTC, from `occurred_at`):

| Event | Member | Counts |
|---|---|---|
| `file.published` | `data.submitted_by` (never the `actor`) | Adds `data.size_bytes` to the member's library contribution |
| `file.removed` | `data.submitted_by` | Takes `data.size_bytes` away from it |
| `submission.created` | `data.submitted_by` | One submission, unless its `status` is `rejected`: a file rejected by the checks never reaches the library |
| `search.performed`, `question.answered` | `actor`, the member who asked | One search or one question |

Delivery is at least once, so observer stores the `id` of every event it counts and counts each one only once. An entry that an observer replica received but did not acknowledge (it stopped, or its database failed) is taken again a minute later by any replica.

### 4.4 Main flow: from submission to answer

```mermaid
sequenceDiagram
    autonumber
    actor M as Member
    participant WM as watchman
    participant NC as Nextcloud
    participant OB as observer
    participant RS as Redis Streams
    participant LB as librarian
    participant LLM as LLM runtime
    actor C as Curator

    M->>WM: POST /api/v1/submissions (multipart file)
    WM->>NC: OCS: validate credentials (cached in Redis)
    WM->>WM: stream to temp file, compute SHA-256, sniff MIME
    WM->>OB: POST /internal/quota-checks
    OB-->>WM: allowed = true
    WM->>NC: WebDAV PUT into quarantine
    WM->>RS: submission.created
    WM-->>M: 202 Accepted (status pending_review)
    C->>WM: POST /api/v1/submissions/{id}/approve
    WM-->>C: 200 OK (status approved)
    WM->>NC: WebDAV MOVE quarantine → Library/collection
    WM->>NC: notification to the member
    WM->>RS: file.published
    RS-->>OB: file.published (update contribution ledger)
    RS-->>LB: file.published
    LB->>NC: WebDAV GET file
    LB->>LB: extract text, chunk, embed, store vectors
    M->>LB: POST /api/v1/questions
    LB-->>M: 202 Accepted (question id)
    LB->>LB: embed question, retrieve the most relevant passages
    LB->>LLM: generate an answer from the passages
    LLM-->>LB: answer
    M->>LB: GET /api/v1/questions/{id}
    LB-->>M: 200 OK (answer and sources)
```

### 4.5 Deployment: a private cloud on a Raspberry Pi

The platform runs on a **Raspberry Pi 4 Model B (8 GB)** with a **USB SSD** for all persistent data, using **K3s** (a lightweight, certified Kubernetes distribution) as the cloud layer. K3s is installed without its default Traefik ingress, because the Tailscale Kubernetes operator provides the ingress; its built-in NetworkPolicy controller and metrics-server are kept.

| Concern | Implementation |
|---|---|
| Network isolation | Two namespaces: `alexandria` (Nextcloud, the services and the LLM runtime) and `alexandria-data` (PostgreSQL, Redis) |
| Traffic rules (least privilege) | NetworkPolicies: default deny, explicit allows (ingress proxy → public routes; services → Nextcloud; Nextcloud → watchman webhooks; services → data tier; only watchman → observer's internal endpoint; only librarian → LLM runtime) |
| Public entry point | Tailscale Ingress exposed with Funnel on port 443 at `https://<name>.<tailnet>.ts.net`: no ports are opened on the home router, and TLS is terminated inside the cluster |
| Compute | Deployments (Nextcloud, watchman, librarian, observer, LLM runtime); the stateless services scale with a HorizontalPodAutoscaler |
| Storage | PersistentVolumeClaims backed by the USB SSD |
| Data residency | All data stays on hardware located in Spain (EU) and controlled by the household |

Section 10 describes the cluster and how Terraform provisions the platform on it.

---

## 5. REST API specification

### 5.1 Conventions

- **Base URL:** `https://<host>/api/v1`, where `<host>` is the Funnel hostname (`<name>.<tailnet>.ts.net`). The ingress routes each resource to its service (and every other path to Nextcloud); `/internal/*` is never exposed publicly.
- **Format:** JSON (`application/json`), except file uploads (`multipart/form-data`). Timestamps in ISO 8601 UTC; sizes in bytes; ids are prefixed ULIDs (`sub_...`, `doc_...`, `q_...`).
- **Authentication:** HTTP Basic with the member's Nextcloud username and an **app password** (members create them in their Nextcloud security settings and can revoke them at any time). Services validate credentials with `GET /ocs/v2.php/cloud/user` (which returns `401` for invalid credentials and includes the user's `groups`) and cache the result in Redis for a few minutes. Members of the `curators` group get curator permissions. Internal endpoints use a per-service token stored in a Kubernetes Secret. Nextcloud's built-in OAuth2 provider was discarded because its tokens have no scopes (full account access).
- **Errors:** [RFC 9457](https://www.rfc-editor.org/rfc/rfc9457) problem details (`application/problem+json`):

  ```json
  { "type": "https://<host>/problems/duplicate-file", "title": "Duplicate file", "status": 422,
    "detail": "An identical file already exists in the library.", "instance": "/api/v1/submissions",
    "submission_id": "sub_01JB8Z5Y0F", "existing_path": "Library/Manuals/washing-machine-warranty.pdf" }
  ```

- **Pagination:** `limit` (default 20, max 100) and `offset`; list responses are `{ "items": [...], "total": n, "limit": l, "offset": o }`.
- **Common status codes:** `401` invalid credentials, `403` insufficient role, `404` not found, `409` invalid state transition (or a report of a month that is not over), `422` validation or failed check.

### 5.2 watchman - curation workflow

| Method | Route | Role | Description |
|---|---|---|---|
| `POST` | `/submissions` | member | Submit a file (`multipart/form-data`: `file`, `collection`, `note`). `202` with the submission; `422` if a check fails |
| `GET` | `/submissions` | member / curator | List submissions. Members see their own; curators see all, or their own with `mine=true`. Filters: `status`, `submitted_by` |
| `GET` | `/submissions/{id}` | owner / curator | Submission detail with check results and status history |
| `DELETE` | `/submissions/{id}` | owner | Withdraw a submission that is still `pending_review` (`204`, or `409` if already decided) |
| `POST` | `/submissions/{id}/approve` | curator | Approve; the file is moved into the library asynchronously |
| `POST` | `/submissions/{id}/reject` | curator | Reject with a mandatory reason; the quarantined file is deleted |
| `GET` | `/collections` | member | Library collections (top-level folders) that accept submissions |
| `GET` | `/policies` | curator | Active moderation policy, with its version and author |
| `PUT` | `/policies` | curator | Replace the policy (validated and versioned; it applies to new submissions only) |
| `POST` | `/internal/webhooks/nextcloud` | Nextcloud (shared secret) | File-event webhook (`NodeRenamedEvent`, `NodeDeletedEvent` in the library), republished as `file.renamed` / `file.removed`. Not exposed through the ingress |

`POST /submissions` → `202 Accepted`

```json
{
  "id": "sub_01JB8Z5Y0F",
  "status": "pending_review",
  "filename": "washing-machine-warranty.pdf",
  "collection": "Manuals",
  "size_bytes": 482133,
  "mime_type": "application/pdf",
  "sha256": "9f2c1e...",
  "submitted_by": "alice",
  "note": "Warranty for the new washing machine",
  "checks": [
    { "name": "size_limit", "result": "pass" },
    { "name": "mime_consistency", "result": "pass" },
    { "name": "blocked_type", "result": "pass" },
    { "name": "duplicate", "result": "pass" },
    { "name": "quota", "result": "pass", "detail": "4.1 GB and 35 submissions left this month." }
  ],
  "created_at": "2026-10-19T17:42:10Z"
}
```

Each check gives `pass` or `fail`. The quota check can also be `unavailable` (observer did not answer in time, so the submission waits for a curator and is never approved automatically) or `skipped` (another check already failed). When a check fails, the submission is stored as `rejected` and the answer is `422` with its `submission_id`, the `checks` and a machine-readable `reason`. If several checks fail, the reason is the first one in this list: `file_too_large`, `blocked_type`, `mime_mismatch` (the content does not match the extension), `duplicate` (with `existing_path`), `quota_exceeded`. A request whose `Content-Length` is far over the size limit gets `413` before its body is read. The file name may take up to 250 bytes in UTF-8 (Nextcloud's limit), so a name with accents can have fewer than 250 characters; a longer name gets `422` with the validation errors.

When every check passes, the submission is `pending_review`, or `approved` straight away if the policy's auto-approve rule matches (see `PUT /policies` below): the answer is still `202`, and watchman publishes the file as if a curator had approved it.

`GET /collections` → `200 OK`: `{ "items": [{ "name": "Manuals", "path": "Library/Manuals" }, ...], "total": 6 }`

`GET /submissions` → `200 OK`: the list format of section 5.1, newest first, each item like the `POST /submissions` answer. The filters can be combined: `?status=pending_review` gives the submissions waiting for a curator, `?submitted_by=alice` the ones of one member and `?mine=true` the caller's own. A member only ever sees their own submissions, whatever the filters.

`GET /submissions/{id}` → `200 OK`: the submission as above, with its `history`, oldest change first:

```json
{
  "id": "sub_01JB8Z5Y0F",
  "status": "published",
  "filename": "washing-machine-warranty.pdf",
  ...
  "history": [
    { "from_status": "checking", "to_status": "pending_review", "actor": "alice", "reason": null, "changed_at": "2026-10-19T17:42:10Z" },
    { "from_status": "pending_review", "to_status": "approved", "actor": "carol", "reason": null, "changed_at": "2026-10-19T18:03:51Z" },
    { "from_status": "approved", "to_status": "published", "actor": "watchman", "reason": null, "changed_at": "2026-10-19T18:03:53Z" }
  ]
}
```

Only the member who submitted it and the curators can see it; anyone else gets `404`, as for an unknown id. The `reason` of a change is the curator's reason for a rejection, the failed check for an automatic rejection (for example `blocked_type`), `auto_approve` for an automatic approval and the last error when the move failed.

`DELETE /submissions/{id}` → `204 No Content`: the member withdraws a submission that is still `pending_review`. The quarantined file is deleted, and the history records `pending_review → withdrawn` with the member as the actor. Any other status gets `409` with the submission's `current_status`, a curator who did not submit it gets `403` and anyone else `404`.

`POST /submissions/{id}/approve` → `200 OK` with the submission, now `approved`. watchman then moves the file in the background with WebDAV `MOVE` into `Library/<collection>/`, never overwriting a file: if the name is taken, it adds ` (2)`, ` (3)`, ... before the extension, shortening the name if the result would be over 250 bytes. It records the file, sets the status to `published` and emits `file.published`. A failed move is retried with growing pauses; after 5 attempts the submission is `failed`, and approving it again starts over.

`POST /submissions/{id}/reject` - request:

```json
{ "reason": "Scanned upside down, please rescan." }
```

→ `200 OK` with the submission, now `rejected`, or `422` without a reason. Both decisions are stored in the status history with the curator and the time. A decision that the life cycle of section 1.5 does not allow (for example, approving a rejected submission) gets `409` with the submission's `current_status`.

**Notifications.** The member gets a Nextcloud notification (the bell in the web interface) with the outcome: when the file is published, with its path in the library and the curator who approved it (or that the policy approved it), and when a curator rejects it, with the reason. An approval is notified when the file reaches the library, so the files that the policy approves are covered too. watchman sends them as the service account with the notifications app's `admin_notifications` endpoint. If Nextcloud does not take a notification, watchman logs it and does not send it again; the decision stays as it is. Automatic rejections and withdrawals send none, because the member gets the answer straight away.

`PUT /policies` - request:

```json
{
  "max_size_bytes": 52428800,
  "allowed_mime_types": ["application/pdf", "text/*", "image/jpeg", "image/png",
                         "application/vnd.openxmlformats-officedocument.wordprocessingml.document"],
  "blocked_extensions": [".exe", ".msi", ".bat", ".sh", ".apk"],
  "auto_approve": { "groups": ["trusted"], "max_size_bytes": 10485760 }
}
```

→ `200 OK` with the new version, in the same format as `GET /policies`:

```json
{ "version": 2, "created_by": "carol", "created_at": "2026-10-20T09:12:44Z", "policy": { "max_size_bytes": 52428800, ... } }
```

Every field of the document is required, and unknown fields are refused. MIME types are `type/subtype` or `type/*` and extensions are a dot and letters or digits, both stored in lowercase; `auto_approve.max_size_bytes` cannot be larger than `max_size_bytes`. An invalid document gets `422` with the list of `errors` (`loc`, `msg`, `type`), and nothing is stored.

Each `PUT` stores a new version with the curator who saved it, and the latest version is the active one. Older versions stay in watchman's database, and each submission records the version it was checked with, so a change only applies to new submissions. The first version, created with the database, is the example above.

**Auto-approve.** A submission is approved without a curator when the submitter is in one of `auto_approve.groups`, the file is not larger than `auto_approve.max_size_bytes` and every check passed. A quota check that is `unavailable` is not a pass, so nothing is approved automatically while observer is down. The status history records the change `checking → approved` with `watchman` as the actor and `auto_approve` as the reason. An empty `groups` list turns the rule off.

### 5.3 librarian - RAG and semantic search

| Method | Route | Role | Description |
|---|---|---|---|
| `POST` | `/questions` | member | Ask a question about the library (`question`, optional `collection`). `202` with the question id; questions are queued and answered one at a time |
| `GET` | `/questions/{id}` | owner | Question status (`queued`, `answering`, `answered`, `failed`) and, once answered, the answer with its sources |
| `GET` | `/search` | member | Semantic search, without generating an answer. Query: `q` (required, 3-500 chars), `k` (1-20, default 5), `collection` |
| `GET` | `/documents` | curator | Documents of the index. Filters: `status` (`indexed`, `pending`, `failed`, `skipped`), `collection` |
| `GET` | `/documents/{id}` | member | Document metadata (path, collection, status, chunks, indexed at) |
| `POST` | `/reindex` | curator | Start a full or per-collection re-index job (`202` with job id) |
| `GET` | `/reindex/{job_id}` | curator | Re-index job progress |

`POST /questions` - request `{ "question": "When does the washing machine warranty expire?", "collection": "Manuals" }` → `202 Accepted`, with the question as `GET /questions/{id}` returns it (`"status": "queued"`, no answer yet) and its address in the `Location` header.

`GET /questions/q_01JB9C4N2M` → `200 OK`

```json
{
  "id": "q_01JB9C4N2M",
  "status": "answered",
  "question": "When does the washing machine warranty expire?",
  "collection": "Manuals",
  "answer": "The warranty lasts three years from the date of purchase (12 March 2026), so it expires on 12 March 2029.",
  "sources": [
    {
      "document_id": "doc_01JB9A0C2D",
      "path": "Library/Manuals/washing-machine-warranty.pdf",
      "snippet": "...the warranty period is three (3) years from the date of purchase...",
      "url": "https://<host>/f/4182"
    },
    {
      "document_id": "doc_01JB9A7Q5R",
      "path": "Library/Invoices/2026-03-12-washing-machine.pdf",
      "snippet": "...Invoice date: 12/03/2026...",
      "url": "https://<host>/f/4190"
    }
  ],
  "model": "qwen2.5:1.5b",
  "error": null,
  "asked_at": "2026-10-19T18:02:11Z",
  "answered_at": "2026-10-19T18:03:05Z"
}
```

`question` must have 3 to 500 characters once the spaces at either end are removed, and `collection` is optional; otherwise the answer is `422` with the validation errors. Only the member who asked can read a question: anyone else, curators included, gets `404`.

**Answers.** Questions wait in librarian's database and are answered one at a time, in the order they were asked, even with several librarian replicas: the replica that writes an answer holds a PostgreSQL advisory lock, and the others wait for it. For each question librarian takes the 5 passages closest to it, as a search does (so only indexed documents, never files in quarantine or rejected ones, and only from `collection` if it is given), and sends them to the language model (Ollama with `OLLAMA_MODEL`, 7.5), numbered and with their path, followed by the question. The prompt tells the model to use only these passages, to answer in the language of the question, and to reply in JSON: whether the passages answer the question, the answer, and the numbers of the passages it comes from. Ollama makes the model follow that JSON schema. Those passages are the `sources` (all of them if the model names none), each with a `snippet` and the `url` of its file. When the passages do not answer the question, librarian writes the answer itself: "The library's documents do not have this information.", with no sources. When there are no passages at all (an empty collection, for example), it gives that answer without asking the model, and `model` is `null`.

The status goes from `queued` to `answering`, and then to `answered`, or to `failed` with the `error` when the model gives no answer: it is not running (without the `llm` profile, 7.5), it takes longer than 5 minutes, or its reply cannot be read. A failed question is not tried again; the member can ask it again. If librarian stops while it writes an answer, the question goes back to the queue, in its place. Every answered question counts as one question of the member (4.3), and a failed one does not. On a recent laptop with `qwen2.5:1.5b`, an answer takes a few seconds once the model is loaded. Ollama writes an answer with one thread per CPU core; librarian's environment variable `OLLAMA_NUM_THREAD` sets another number, which librarian sends with each question (Ollama's `num_thread` option).

`GET /search?q=when does the washing machine warranty expire&k=3` → `200 OK`

```json
{
  "query": "when does the washing machine warranty expire",
  "took_ms": 84,
  "results": [
    {
      "document_id": "doc_01JB9A0C2D",
      "path": "Library/Manuals/washing-machine-warranty.pdf",
      "collection": "Manuals",
      "snippet": "...the warranty period is three (3) years from the date of purchase...",
      "score": 0.82,
      "url": "https://<host>/f/4182"
    }
  ]
}
```

`q` must have 3 to 500 characters once the spaces at either end are removed, and `k` must be between 1 and 20 (5 by default); otherwise the answer is `422` with the validation errors. librarian computes the embedding of `q` with the model it uses for the documents (8.6) and returns the `k` passages closest to it by cosine distance, the closest first. It only searches documents with status `indexed`, and only in `collection` if it is given. Files are only indexed once they are published, so files in quarantine and rejected ones are never found. Several passages of the same document can appear. `score` is 1 minus the cosine distance, so higher is closer, and there is no minimum: the answer has `k` results whenever the searched documents have at least `k` passages. `snippet` is the passage on one line, cut after a word at 300 characters. `url` opens the file in Nextcloud (`<PUBLIC_BASE_URL>/f/<file id>`), and `took_ms` is the time spent computing the embedding and searching. Every search that gets an answer counts as one search of the member (4.3).

**Indexing.** librarian downloads each published file from Nextcloud as the service account, extracts its text, cuts it into passages and embeds them. It reads PDF (with pypdf), DOCX (with python-docx), Markdown and plain-text files, told by their extension; other types are recorded as `skipped`, and so are files larger than 50 MB and files without text (a scanned PDF, for example). A passage has at most 800 characters: whole paragraphs are put together while they fit, a longer paragraph is cut after a word, and each passage starts with about the last 150 characters of the one before when they fit. A file published again with the same SHA-256 is not indexed again. A document that cannot be indexed (a broken file, or Nextcloud not answering) is `failed`, with the `error`, and is tried again 30 seconds later, then after 1, 2 and 4 minutes; after five failed attempts only a re-index tries it again. A document waiting to be indexed again stays searchable, a moved file keeps its passages under its new `path` and `collection`, and a file that is no longer in Nextcloud leaves the index. Each librarian replica indexes one document at a time, and two replicas never take the same one. Embedding takes most of the time, so how long a file takes depends on how much text it holds rather than on its size: on a recent laptop a document with up to about 1 MB of text is searchable within a minute of its approval, and a text-dense file of several megabytes takes a few minutes. The embedding model uses one thread per CPU core for each embedding, in searches too; librarian's environment variable `EMBEDDING_THREADS` sets another number, for a machine shared with other services.

**Reconciliation.** When it starts and then every 15 minutes, librarian lists the library (one WebDAV `PROPFIND` with `Depth: infinity`) and compares it with the index: it indexes the files the index does not know (copied into the library without watchman, for example), removes the documents whose file is gone and updates the path of the files that were moved. This also covers webhook calls that never arrived.

`GET /documents?status=failed` → `200 OK`

```json
{
  "items": [
    {
      "id": "doc_01JB9A7Q5R",
      "path": "Library/Invoices/2026-03-12-washing-machine.pdf",
      "collection": "Invoices",
      "status": "failed",
      "chunks": 0,
      "indexed_at": null,
      "error": "Cannot read the file as pdf: Stream has ended unexpectedly",
      "attempts": 2,
      "next_attempt_at": "2026-10-19T18:05:11Z",
      "url": "https://<host>/f/4190"
    }
  ],
  "total": 1, "limit": 20, "offset": 0
}
```

The list is sorted by path. `chunks` is the number of passages in the index, `error` says why the document failed or was skipped, and `attempts` counts the failed attempts since the last success. `GET /documents/{id}` returns one of these objects to any member, or `404`.

`POST /reindex` - request `{ "collection": "Manuals" }` → `202 Accepted`

```json
{ "job_id": "job_01JB9B7K", "status": "queued", "collection": "Manuals", "requested_by": "carol",
  "created_at": "2026-10-19T18:10:02Z", "started_at": null, "finished_at": null,
  "documents": null, "pending": 0, "error": null }
```

The body is optional: without `collection` the whole library is indexed again. `GET /reindex/{job_id}` returns the same object. When an indexer starts the job (`running`), it first reconciles the index with the library and then queues every document of the collection; `documents` is how many it queued and `pending` how many still wait. The job is `done` once each of them has been tried (some may have `failed`), or `failed`, with the `error`, if the library cannot be listed or there is no such collection.

### 5.4 observer - usage, quotas and reports

| Method | Route | Role | Description |
|---|---|---|---|
| `GET` | `/usage/me` | member | My personal storage, library contributions, submissions, searches and questions this month, remaining quota |
| `GET` | `/usage` | curator | Usage of every member in a month. Query: `period=YYYY-MM` (default: this month), `limit`, `offset` |
| `GET` | `/quotas/{user}` | self / curator | Contribution quota of a member |
| `PUT` | `/quotas/{user}` | curator | Set a member's contribution quota |
| `GET` | `/reports/{period}` | curator | Monthly cost-split report (`period=YYYY-MM`) |
| `POST` | `/internal/quota-checks` | watchman (service token) | Can this member contribute `size_bytes` more? Not exposed through the ingress |

`GET /usage/me` → `200 OK`

```json
{
  "user": "alice",
  "period": "2026-10",
  "personal_storage": { "used_bytes": 8321499136, "quota_bytes": 107374182400 },
  "library_contribution": { "used_bytes": 1288490188, "quota_bytes": 5368709120 },
  "submissions": { "this_period": 14, "limit": 50 },
  "searches": { "this_period": 230 },
  "questions": { "this_period": 12 }
}
```

`period` is the current month (UTC). `personal_storage` comes from Nextcloud (`/cloud/users/{user}`, read with the `observer` account): `quota_bytes` is `null` when the member has no limit in Nextcloud, and `personal_storage` is `null` when Nextcloud does not answer. `library_contribution.used_bytes` is the size of the member's files in the library (published minus removed), and the other figures count the events of this month (4.3); they follow the events within seconds. `library_contribution.quota_bytes` and `submissions.limit` are the member's quota (`GET /quotas/{user}` below).

`GET /usage?period=2026-10` → `200 OK`: the list format of section 5.1 plus the `period`, with one item for each member who has any usage up to that month, ordered by user name. Each item is like the `GET /usage/me` answer without `period` and `personal_storage`, and its `library_contribution.used_bytes` is the contribution at the end of the month.

```json
{
  "period": "2026-10",
  "items": [
    {
      "user": "alice",
      "library_contribution": { "used_bytes": 1288490188, "quota_bytes": 5368709120 },
      "submissions": { "this_period": 14, "limit": 50 },
      "searches": { "this_period": 230 },
      "questions": { "this_period": 12 }
    }
  ],
  "total": 1,
  "limit": 20,
  "offset": 0
}
```

`GET /quotas/alice` → `200 OK`

```json
{ "user": "alice", "max_contribution_bytes": 5368709120, "max_submissions_per_month": 50, "updated_by": null, "updated_at": null }
```

A member without a quota of their own has the default one: 5 GiB of contributions and 50 submissions a month (settings `DEFAULT_MAX_CONTRIBUTION_BYTES` and `DEFAULT_MAX_SUBMISSIONS_PER_MONTH`), and then `updated_by` and `updated_at` are `null`. Members can read their own quota and curators everybody's; anyone else gets `403`.

`PUT /quotas/alice` - request:

```json
{ "max_contribution_bytes": 5368709120, "max_submissions_per_month": 50 }
```

Only curators can set a quota (`403` for members). Both fields are required and must be 0 or more; anything else, an unknown field included, gets `422`. The answer is the stored quota, as in `GET`, with the curator in `updated_by`. It applies from the next submission on.

`POST /internal/quota-checks` - request `{ "user": "alice", "size_bytes": 482133 }` → `200 OK`

```json
{ "allowed": true, "remaining_bytes": 4079736799, "remaining_submissions": 35 }
```

A submission is allowed when the member's contribution (published minus removed, over every month) plus `size_bytes` fits in `max_contribution_bytes`, and their accepted submissions this month plus this one fit in `max_submissions_per_month`. The remaining figures are what the member has left once this submission is accepted or, when it is not allowed, what they have left now, never below 0. With alice's usage above and the default quota: 5368709120 - 1288490188 - 482133 bytes and 50 - 14 - 1 submissions. watchman shows them in the detail of its `quota` check (5.2). The endpoint is only served on observer's internal port (8001), which is not published, and it needs `OBSERVER_INTERNAL_TOKEN` as a bearer token (`401` without it). This example is also in [`contracts/quota-check.json`](contracts/quota-check.json), and the tests of both services check their side against it.

`GET /reports/2026-10` → `200 OK`

```json
{
  "period": "2026-10",
  "monthly_cost_eur": 5.4,
  "split_rule": "proportional_to_storage",
  "members": [
    { "user": "alice", "storage_bytes": 9609989324, "contributed_bytes": 1288490188, "share": 0.46, "amount_eur": 2.48, "submissions": 14, "searches": 230, "questions": 12 },
    { "user": "bob", "storage_bytes": 11281069056, "contributed_bytes": 734003200, "share": 0.54, "amount_eur": 2.92, "submissions": 3, "searches": 41, "questions": 5 }
  ]
}
```

Only months that are over (UTC) have a report: the current month or a later one gets `409`. The report lists, by user name, every member with usage up to the end of the month or with a storage snapshot taken before it. observer takes a snapshot of the personal storage of every member of the `members` group (`/cloud/users/{user}`) when it starts and then once a day. A member's `storage_bytes` is their personal storage in the last snapshot taken before the month ended (0 without one) plus `contributed_bytes`, their contribution to the library at the end of the month. The monthly cost comes from the setting `MONTHLY_COST_EUR` (5.40 by default, as in 3.1). Each member's `share` is their part of the total storage (four decimal places), and `amount_eur` is the cost times that share, rounded to cents; the difference that rounding leaves goes to the member with the largest storage, so the amounts add up to the cost exactly. If nobody stores anything, the cost is split equally. `submissions`, `searches` and `questions` count the events of that month (4.3).

---

## 6. Engineering workflow

- **Branching:** trunk-based with short-lived feature branches (`feat/...`, `fix/...`, `docs/...`, `build/...`, `ci/...`), squash-merged into a protected `main` through pull requests. Details in [CONTRIBUTING.md](CONTRIBUTING.md).
- **Commits:** [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`, `fix:`, `docs:`, `refactor:`, `test:`, `chore:`, `build:` for images and compose, `ci:` for the workflows), with the service or area as scope (`feat(watchman): ...`, `feat(infra): ...` for the Terraform code).
- **Merging:** a pull request can only be merged once the `ci-ok` check of the CI workflow is green (section 9). [PR #24](https://github.com/feglez/AlexandrIA/pull/24) shows it: its lint job failed, the merge button stayed disabled, and it was closed without merging.
- **Infrastructure changes:** the Terraform code of section 10 changes through pull requests too, and CI checks its format and validates it (9.2). Each change is applied first to the `lab` environment from its branch and checked there: `check-paths.sh`, the change's own checks, and `terraform plan -detailed-exitcode`, which exits with 0 when the cluster matches the code. Then the lab is destroyed. `prod` is applied only from `main`, after the merge (10.6). A change made to the cluster by hand shows up in the next `terraform plan`, and `terraform apply` undoes it (section 11).
- **Deployment:** after every merge, CI runs again on `main` and publishes the commit's images (9.3). Once it has passed, a second workflow audits prod (`terraform plan -detailed-exitcode`) and stops if the cluster differs from the code. Otherwise it deploys the new images with a rolling update, with no manual step (section 12). The workflow deploys images and nothing else: a merged change to the Terraform code is applied to prod from the laptop, as above, and the audit holds the deployment back until it is. Section 12.6 links two real runs: a deployment, and one that the audit stopped.
- **User stories:** GitHub Issues created from the [user story template](.github/ISSUE_TEMPLATE/user_story.md), labelled `user-story`, with acceptance criteria and a task checklist, and assigned to a milestone per Hito. The initial backlog is in [`docs/backlog/`](docs/backlog).
- **Pull requests:** [PR template](.github/PULL_REQUEST_TEMPLATE.md) linking the user story it closes.

---

## 7. Local environment

[`compose.yaml`](compose.yaml) runs the whole platform on one machine: Nextcloud, the three services, PostgreSQL with pgvector, Redis and the LLM runtime (Ollama). It is the environment for development and tests; the deployment on the Raspberry Pi is described in section 10. It was tested with Docker Engine 29 and Docker Compose 5 on WSL 2 (amd64, 8 GB of RAM).

### 7.1 Start and stop

```bash
cp .env.example .env
docker compose up -d --wait
docker compose ps
```

`--wait` returns once every container is healthy and the one-shot jobs (`bootstrap` and `ollama-pull`) have finished, and it exits with an error if any of them fails. The first time, compose builds the three service images from `services/`, Nextcloud installs itself and Ollama downloads the model.

| Command | What it does |
|---|---|
| `docker compose down` | Removes the containers and the networks. The data stays in the named volumes |
| `docker compose down -v` | Also deletes the volumes, so the next start installs Nextcloud from scratch |
| `docker compose build` | Rebuilds the service images after a code change (the dependency layer stays cached, see 8.3) |
| `COMPOSE_PROFILES= docker compose up -d --wait` | Starts everything except Ollama (see 7.5) |

The Nextcloud web interface is at <http://localhost:8080>, and the services at `http://localhost:8081` (watchman), `:8082` (librarian) and `:8083` (observer). The services have all the endpoints of section 5, and [`tests/smoke/smoke.sh`](tests/smoke/smoke.sh) tries them against the running stack.

### 7.2 Containers

| Service | Image | Networks | Host port | Role |
|---|---|---|---|---|
| `postgres` | `pgvector/pgvector:0.8.7-pg17-trixie` | backend | none | One database and one role per component, created by [`01-databases.sh`](compose/postgres/initdb/01-databases.sh) on the first start. No role can connect to another component's database, and only `librarian` has the `vector` extension |
| `redis` | `redis:8.8.4-alpine` | backend | none | Password protected, with an append-only file so the event stream survives restarts |
| `nextcloud` | `nextcloud:35.0.3-apache` | frontend, backend | `127.0.0.1:8080` | Installs itself on the first start. Its post-installation hook [`10-alexandria.sh`](compose/nextcloud/hooks/post-installation/10-alexandria.sh) enables the `notifications` and `webhook_listeners` apps, switches background jobs to cron, lets Nextcloud connect to private addresses (`allow_local_remote_servers`, for the webhook calls to watchman) and creates the groups and the accounts (7.5) |
| `nextcloud-cron` | `nextcloud:35.0.3-apache` | backend | none | Runs Nextcloud's background jobs every 5 minutes |
| `nextcloud-webhooks` | `nextcloud:35.0.3-apache` | backend | none | Runs Nextcloud's webhook calls (`occ background-job:worker` for the `WebhookCall` jobs) as soon as they are queued, so a file moved or deleted in Nextcloud reaches watchman within seconds instead of at the next cron run |
| `bootstrap` | watchman image, `python -m watchman.bootstrap` | backend | none | One-shot job: creates `Library` with one folder per collection and `Quarantine`, shares `Library` read-only with the `members` group, makes `observer` a sub-admin of `members` and registers watchman's internal webhook for moved and deleted files, with `WEBHOOK_SECRET`. It checks what already exists, so it runs on every start |
| `ollama` | `ollama/ollama:0.40.16` | backend, egress | none | LLM runtime (profile `llm`): writes the answers to the questions that librarian sends it |
| `ollama-pull` | `ollama/ollama:0.40.16` | backend | none | One-shot job (profile `llm`): downloads `OLLAMA_MODEL` into the `ollama-models` volume if it is not there yet |
| `watchman` | built from `services/watchman` | frontend, backend | `127.0.0.1:8081` | Curation workflow |
| `librarian` | built from `services/librarian` | frontend, backend | `127.0.0.1:8082` | RAG and semantic search |
| `observer` | built from `services/observer` | frontend, backend | `127.0.0.1:8083` | Usage, quotas and reports |

**Start order and health checks.** Every long-running container has a health check: `pg_isready`, `redis-cli ping`, Nextcloud's `status.php` reporting `"installed":true`, the cron daemon, the webhook worker, `ollama list`, and for our services a request to `/healthz` made with Python (the slim images have no curl). `depends_on` with `service_healthy` and `service_completed_successfully` starts PostgreSQL and Redis first, then Nextcloud, and then `bootstrap` and the services, which wait until `bootstrap` has finished; `nextcloud-webhooks` waits for watchman. Each service applies its database migrations when it starts, under a PostgreSQL advisory lock so that several replicas can start at the same time.

**Ports.** Only container port 8000 (public API) of each service is published. watchman and observer also listen on port 8001 for their internal endpoints (`/internal/*`, section 5), which is never published.

### 7.3 Networks

| Network | Containers | Purpose |
|---|---|---|
| `frontend` | nextcloud, watchman, librarian, observer | The only network with published ports, all bound to `127.0.0.1`, so they can only be opened from the host itself |
| `backend` | all | `internal: true`, so it has no Internet access. It also sets `com.docker.network.bridge.inhibit_ipv4`, so the bridge gets no address on the host and the host cannot connect to the containers on it. PostgreSQL and Redis are only on this network and publish no ports |
| `egress` | ollama | Internet access to download the model |

`internal: true` alone was not enough: the host could still connect to PostgreSQL through the container's IP address. With `inhibit_ipv4` that connection fails, and the containers still reach each other by name.

### 7.4 Volumes

| Volume | Used by | Content |
|---|---|---|
| `postgres-data` | postgres | All the databases |
| `redis-data` | redis | Append-only file with the event stream |
| `nextcloud-html` | nextcloud, nextcloud-cron, nextcloud-webhooks | Nextcloud installation and configuration |
| `nextcloud-data` | nextcloud, nextcloud-cron, nextcloud-webhooks | Users' files |
| `ollama-models` | ollama | Downloaded models |

Compose prefixes them with the project name (`alexandria_postgres-data`, ...). They survive `docker compose down` and are only deleted with `docker compose down -v`. The PostgreSQL init script and the Nextcloud hook only run when their volumes are empty, so after changing either of them, run `docker compose down -v` before the next start.

### 7.5 Configuration and profiles

Every setting comes from `.env`, a copy of [`.env.example`](.env.example). It only holds placeholders (`change-me-...`) for local use, and compose stops with an error if a required variable is missing. Passwords may only contain letters, digits, `-` and `_` because some of them go inside URLs, and Nextcloud needs at least 10 characters.

- `COMPOSE_PROFILES=llm` includes Ollama in the default start. To run without the language model, use `COMPOSE_PROFILES= docker compose up -d --wait` or leave the variable empty in `.env`. librarian starts anyway, because its dependency on `ollama-pull` is marked `required: false`, and every question that needs the model then fails (5.3).
- `IMAGE_TAG=dev` makes compose build the service images locally and tag them `ghcr.io/feglez/alexandria-<service>:dev`.
- `OLLAMA_MODEL` (default `qwen2.5:1.5b`): the model that `ollama-pull` downloads and librarian answers questions with. `LIBRARY_COLLECTIONS`: the top-level folders of the library.
- `OBSERVER_INTERNAL_TOKEN`: the token watchman sends with observer's internal quota check (5.4).
- `WEBHOOK_SECRET`: the secret Nextcloud sends with its webhook calls to watchman's internal port (4.3). `bootstrap` gives it to Nextcloud every time it runs.
- `MONTHLY_COST_EUR` (default 5.40): the running cost of the platform each month, which observer's report splits among the members (5.4).

Accounts created on the first start, with the passwords from `.env`:

| Account | Groups | Use |
|---|---|---|
| `admin` (`NEXTCLOUD_ADMIN_USER`) | admin | Nextcloud administrator |
| `alexandria` | admin | Service account: owns `Library` and `Quarantine`, sends notifications and registers the webhooks. librarian reads the library with it |
| `observer` | sub-admin of `members` | Reads the members' storage usage |
| `alice` | members | Demo member |
| `bob` | members, trusted | Demo member whose submissions the default policy can approve automatically (5.2) |
| `carol` | members, curators | Demo curator |

### 7.6 Resources

Measured with `docker stats` and `docker images` on amd64:

- **RAM:** about 1.2 GB for everything except Ollama, half of it in librarian, which keeps the embedding model in memory. Ollama with `qwen2.5:1.5b` uses 0.4 to 0.6 GB when idle and about 2.1 GB while it generates an answer, so the whole stack needs about 3.3 GB. On a machine with less memory, use a smaller model such as `qwen2.5:0.5b`.
- **Disk:** the Ollama image takes 8.5 GB (a 3.4 GB download, it includes GPU libraries) plus about 1 GB for the model, the Nextcloud image 2.1 GB, and our images the sizes in 8.7.

How to run the linters and the tests is described in [CONTRIBUTING.md](CONTRIBUTING.md#local-development).

---

## 8. Container images

Each service has a multi-stage Dockerfile in `services/<service>/Dockerfile`. watchman and observer use the same one (only the command changes), and librarian has an extra stage for the embedding model. [hadolint](https://github.com/hadolint/hadolint) reports no issues in any of them.

### 8.1 Base image

All stages use the official `python:3.13.18-slim-trixie` image, pinned to a patch release:

- It is Debian with glibc. librarian needs onnxruntime (through fastembed), which only publishes `manylinux` wheels for Linux, built for glibc.
- It is multi-arch, so the same Dockerfiles build for the Raspberry Pi (arm64).
- It is small: its layers add up to about 43 MB compressed on amd64 in the registry, against about 414 MB for the full `python:3.13.18-trixie`. The full image adds compilers and development headers that we don't need, since every dependency installs from a prebuilt wheel.

**Alpine** (`python:3.13.18-alpine`, about 17 MB compressed) was rejected. It uses musl, and onnxruntime has no wheels for musl, so librarian would have to build it from source. asyncpg and pydantic-core do publish musl wheels, so watchman and observer could run on Alpine, but using one base image for the three services means a single Python build to pin and update.

**Distroless** (`gcr.io/distroless/python3-debian13`, Debian 13 with Python 3.13, no shell and no package manager, for amd64 and arm64) was tested as the runtime stage:

- Copying the virtualenv built on the slim image does not work: its `python` is a link to the official image's interpreter in `/usr/local/bin`, while distroless ships Debian's interpreter in `/usr/bin`.
- It does work when the build stage is `debian:trixie-slim` with Debian's `python3` package, which is the same interpreter that distroless ships. Built that way, watchman's compiled dependencies (asyncpg, pydantic-core, uvicorn) load with Debian's Python, and the service starts until it tries to connect to its database for the migrations (the test ran without a database). librarian computed embeddings with `--network none`.
- watchman went from 277 MB to 191 MB of disk usage (64.8 MB to 44.4 MB compressed). librarian went from 1.04 GB to 958 MB (358 MB to 337 MB compressed), because the model and onnxruntime take most of its space.

The services stay on slim. With distroless, the Python release would be the one Debian packages (3.13.5 at the time of the test, with Debian's security fixes) and it would change whenever the image is rebuilt upstream, because the distroless tags (`latest`, `nonroot`) have no version: the only way to pin it is by digest. With slim, the build and runtime stages use the same pinned image, so the virtualenv paths always match, and a shell is available to debug the local environment. The saving, about 20 MB per download for watchman and observer, does not make up for that.

### 8.2 Stages

watchman and observer:

1. **`build`:** copies the `uv` binary from `ghcr.io/astral-sh/uv:0.13.9` and installs the dependencies and then the service into the virtualenv `/app/.venv` with `uv sync --locked --no-dev --no-editable`. Bytecode is compiled at build time (`UV_COMPILE_BYTECODE=1`), and uv always uses the image's Python (`UV_PYTHON_DOWNLOADS=0`), so the virtualenv also works in the runtime stage.
2. **`runtime`:** a new slim image that only receives `/app/.venv`. uv, the build cache and the source tree stay behind; the service, including its migrations, is installed into `site-packages` as a regular package.

librarian has four stages: `deps` (virtualenv with the dependencies), `model` (downloads the embedding model, see 8.6), `build` (installs the service) and `runtime` (virtualenv and model).

### 8.3 Dependency layer

```dockerfile
RUN --mount=type=cache,target=/root/.cache/uv \
    --mount=type=bind,source=pyproject.toml,target=pyproject.toml \
    --mount=type=bind,source=uv.lock,target=uv.lock \
    uv sync --locked --no-dev --no-install-project --no-editable
```

This layer only depends on `pyproject.toml` and `uv.lock`, which are mounted for the command instead of copied. A change in `src/` only rebuilds the `COPY src` and the final `uv sync` (checked with a code-only change: the dependency layer stays `CACHED`). The cache mount keeps the downloaded wheels between builds without adding them to the image, and `--locked` stops the build if `uv.lock` does not match `pyproject.toml`.

### 8.4 Non-root user

The runtime stage creates the system user and group `app` with the fixed id 10001 (no home directory, `nologin` shell) and switches to it with a numeric `USER 10001:10001`, so the container runtime can check that the image does not run as root without reading `/etc/passwd`. The virtualenv and librarian's model are owned by root, so the service cannot modify its own code. The containers also run with a read-only root filesystem (`--read-only`); librarian then needs a writable `/tmp`.

```bash
docker image inspect --format '{{.Config.User}}' ghcr.io/feglez/alexandria-watchman:dev   # 10001:10001
```

### 8.5 Ports

| Image | `EXPOSE` | Use |
|---|---|---|
| watchman | 8000, 8001 | Public API; internal API (Nextcloud webhooks) |
| observer | 8000, 8001 | Public API; internal API (quota checks) |
| librarian | 8000 | Public API (it has no internal endpoints) |

Both listeners run in the same process. Compose only publishes port 8000 (7.2).

### 8.6 librarian: embedding model in the image

The `model` stage downloads `sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2` with the locked fastembed version, which resolves it to the quantised ONNX export `Qdrant/paraphrase-multilingual-MiniLM-L12-v2-onnx-Q` (384 dimensions, 241 MB). The runtime stage copies it to `/models` and points `FASTEMBED_CACHE_PATH` there. So the container needs no Internet access, starts without a download, and every image tag carries a fixed model. The stage starts from the dependency layer, so a code change does not download the model again. The image also sets `HF_HUB_OFFLINE=1` and `ORT_DISABLE_TELEMETRY=1`, and computing an embedding works with `--network none`. librarian loads the model once, when it starts, and stops if it does not give 384 dimensions, the size of the vectors in its database.

### 8.7 Sizes

From `docker images` on amd64. "Compressed" is what a pull downloads; Docker 29's "disk usage" counts the unpacked layers plus the compressed download.

| Image | Disk usage | Compressed |
|---|---|---|
| `python:3.13.18-slim-trixie` (base) | 178 MB | 45.3 MB |
| `alexandria-watchman` | 277 MB | 64.8 MB |
| `alexandria-observer` | 277 MB | 64.8 MB |
| `alexandria-librarian` | 1.04 GB | 358 MB |

watchman and observer add about 76 MB of virtualenv to the base image. In librarian, the virtualenv takes 287 MB (onnxruntime and numpy are the largest packages) and the model 241 MB.

---

## 9. Continuous integration

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) is a GitHub Actions workflow that checks every change and publishes the service images to GitHub Container Registry (GHCR). Its runs are listed in the [Actions tab](https://github.com/feglez/AlexandrIA/actions/workflows/ci.yml).

### 9.1 Triggers

| Event | What runs |
|---|---|
| Pull request to `main` | All the checks. The images are built for both architectures but not pushed |
| Push to `main` | All the checks, and then the images are published with the commit tag |
| Push of a tag `v*` | The same, and the images also get the version tags |
| Manual run (`workflow_dispatch`) | The same as a pull request |

A new push to a pull request cancels the run that was in progress for it. Runs on `main` and on tags are never cancelled, so every commit on `main` gets its images. A run for a push to `main` that passes starts the CD workflow, which audits prod for drift and, if prod matches the code, deploys the images that the run published (section 12).

### 9.2 Jobs

| Job | What it does |
|---|---|
| `lint` | `ruff check` and `ruff format --check` on `services/`, hadolint on the three Dockerfiles, `docker compose config` with a copy of `.env.example`, and `terraform fmt -check` and `terraform validate` on `terraform/` (without the state backend, once for each environment of 10.6) and on the two other roots, `terraform/operator` and `terraform/deployer` |
| `test` | One job per service. It installs the locked dependencies with `uv sync --locked` and runs the unit and integration tests with pytest. PostgreSQL with pgvector and Redis run as service containers, from the same images as in `compose.yaml`. Nextcloud and Ollama are mocked. librarian's relevance tests search a small library in Spanish and English with the real embedding model, which is downloaded once and then restored from the Actions cache |
| `build` | One job per service and architecture. It builds the image for `linux/amd64` on an x64 runner and for `linux/arm64` on an Arm runner, with a layer cache per service and architecture. On `main` and on tags it also pushes the image to GHCR by digest, without a tag |
| `smoke` | Starts the local environment of section 7 from a clean checkout: `cp .env.example .env` and `docker compose up -d --build --wait`, without the `llm` profile. It fails if an image does not build, a container does not become healthy or the `bootstrap` job fails. Then it requests Nextcloud's `status.php` and each service's `/healthz` through the published ports, and runs [`tests/smoke/smoke.sh`](tests/smoke/smoke.sh): a curator sets the members' quotas, files are submitted through watchman, a curator approves one (it must appear in the library) and rejects another, the member follows both and gets a Nextcloud notification for each, withdraws a third one, a curator reads the moderation policy and saves it as a new version, a trusted member's file is published without a curator, and while observer is stopped the next one waits for a curator, the member searches the library (the answer's fields, a collection filter and invalid queries), librarian indexes the published file within 60 seconds of the approval and another member finds it by its meaning, the member asks a question about it, which fails because there is no language model in CI, and nobody else can read it, a question about a collection without documents is answered that the information was not found, a file in quarantine is not found, a published PDF that cannot be read is listed as `failed` for the curators, observer adds the published file, the accepted submissions, the searches and the answered questions to the member's usage, only a curator sees everyone's usage, a file over the submitter's quota is rejected, observer's internal port is not published, a curator gets last month's cost-split report, and the published file is moved to another collection in Nextcloud (the index follows it), re-indexed by a curator and deleted in Nextcloud (it leaves the index and the member's contribution). Each result is checked in Nextcloud, PostgreSQL and Redis |
| `publish` | Only on `main` and on tags, once the four jobs above have passed. One job per service: it joins the two images pushed by `build` into one multi-arch image and gives it its tags (9.3) |
| `ci-ok` | Fails unless every other job succeeded (`publish` is skipped on pull requests). It is the only status check that the `main` ruleset requires, so the ruleset does not depend on the names of the matrix jobs |

The jobs run on `ubuntu-26.04` runners, which have the same major versions of Docker Engine and Docker Compose as the machine where the local environment was tested (section 7). The arm64 images are built on `ubuntu-26.04-arm`, a native Arm runner, so the Raspberry Pi's architecture is built without emulation.

The tools have the same pinned versions as in [CONTRIBUTING.md](CONTRIBUTING.md#local-development) (uv 0.13.9, ruff 0.17.6, hadolint 2.15.1, Terraform 1.17.3), and every action is pinned to the commit of a release. The workflow token is read-only, and only `build` and `publish` may write packages.

### 9.3 Published images

| Image | Built from |
|---|---|
| [`ghcr.io/feglez/alexandria-watchman`](https://github.com/users/feglez/packages/container/package/alexandria-watchman) | `services/watchman` |
| [`ghcr.io/feglez/alexandria-librarian`](https://github.com/users/feglez/packages/container/package/alexandria-librarian) | `services/librarian` |
| [`ghcr.io/feglez/alexandria-observer`](https://github.com/users/feglez/packages/container/package/alexandria-observer) | `services/observer` |

| Tag | Set on | Example |
|---|---|---|
| `sha-<first 7 characters of the commit>` | Every commit on `main` and every version tag | `sha-1a2b3c4` |
| `X.Y.Z` and `X.Y` | A tag `vX.Y.Z` | `0.2.0` and `0.2` |

There is no `latest` tag, so whoever runs an image always names the commit or the version. Prod runs the `sha-` tag of the last commit that was deployed (12.5). Each tag is a multi-arch manifest for `linux/amd64` and `linux/arm64`: `docker pull` downloads the right image on a PC and on the Raspberry Pi. The images carry the OCI labels generated by `docker/metadata-action` (source repository, revision and version), which link each package to this repository.

To run the local environment with published images instead of building them, set `IMAGE_TAG` in `.env` to one of these tags and run `docker compose pull` (7.5).

### 9.4 Evidence

- [PR #24](https://github.com/feglez/AlexandrIA/pull/24): a failing check (`lint`, and so `ci-ok`) blocks the merge into `main`.
- [Run 45496534409](https://github.com/feglez/AlexandrIA/actions/runs/45496534409) on `main`: every job green, including the smoke test and the three `publish` jobs. [All the runs on `main`](https://github.com/feglez/AlexandrIA/actions/workflows/ci.yml?query=branch%3Amain).
- The published images: the package pages linked in 9.3.

---

## 10. Infrastructure as code

The platform on the Raspberry Pi is declared with [Terraform](https://developer.hashicorp.com/terraform) in [`terraform/`](terraform). This section describes the cluster it runs on, how the layers of a public cloud map to it, the layout of the code, where Terraform keeps its state, how the secrets are handled, the two environments, the network policies, the workloads and their resources, the ingress, the variables and outputs, how to apply everything from scratch, and the deployment account. The Terraform code declares the namespaces, the data tier (PostgreSQL and Redis), Nextcloud, the three services, the language model, the Tailscale Kubernetes operator, the ingress that serves the platform over the tailnet, and the deployment account with its permissions.

### 10.1 The private cloud

The cloud is **K3s v1.37.3+k3s1** (Kubernetes 1.37.3) on one node: the Raspberry Pi 4 of section 4.5 (arm64, 4 cores, 8 GB of RAM) with Raspberry Pi OS 64-bit (Debian 13). K3s is installed and run from the Pi's own scripts, outside this repository, because installing it needs root on the Pi. Here the cluster is a prerequisite: Terraform only creates objects inside it.

| Setting | Value |
|---|---|
| Ingress | Traefik and ServiceLB are disabled: the platform's ingress is the Tailscale Kubernetes operator (10.10), and nothing takes the node's ports 80 and 443 |
| Pod network | Flannel with the `host-gw` backend (one node, no VXLAN). kube-router's network policy controller enforces the NetworkPolicies |
| Metrics | metrics-server, so `kubectl top` works |
| Storage | `local-path`, the default StorageClass, on the USB SSD. A volume is created when the first pod that uses it starts, and deleted with its claim |
| Gateway API | Not installed, so the platform uses an `Ingress` |
| Capacity | Pods may reserve up to 3 CPUs and about 4.6 GiB of memory, and all of them together live inside a memory limit, so the Pi's own services always keep what they need |
| Access | Over Tailscale, with a kubeconfig context named `alexandria`. The kubeconfig holds the cluster's admin key and is never committed |

### 10.2 From a public cloud to K3s

The layers of a public cloud have an equivalent on a single K3s node:

| Public cloud | On K3s |
|---|---|
| VPC | The environment's namespaces |
| Public and private subnets | `alexandria` (Nextcloud and the services, which the ingress reaches) and `alexandria-data` (PostgreSQL and Redis, which only the applications reach) |
| Route tables and gateway | ClusterIP Services and the ingress paths |
| Security groups, least privilege | NetworkPolicies: everything denied by default, and one policy per workload with exactly the connections it needs (10.7) |
| IAM role of the deployment workflow | Kubernetes RBAC: the ServiceAccount `deployer` with its Roles and its ClusterRole (10.13) |
| Compute (IaaS or PaaS running containers) | Deployments and Jobs |
| Persistence (block storage, database) | `local-path` volumes on the USB SSD, PostgreSQL with pgvector, Redis |

### 10.3 Layout

```
terraform/
├── providers.tf              versions of Terraform and the provider, the state backend, the kubernetes provider
├── main.tf                   the environments, the guard against destroying prod, the Secrets, the modules
├── variables.tf              the root's variables
├── outputs.tf                the root's outputs
├── terraform.tfvars.example  placeholders for terraform.tfvars, which is never committed
├── .terraform.lock.hcl       provider versions and checksums
├── check-paths.sh            checks the network policies from inside the cluster (10.7)
├── rollout-check.sh          counts the requests that fail while a new image rolls out (10.8)
├── drift-experiment.sh       the drift experiment of section 11
├── modules/
│   ├── network/              namespaces, LimitRanges, ResourceQuotas, NetworkPolicies, the ProxyClass and the Ingress
│   ├── persistence/          every volume, and PostgreSQL and Redis with their Secrets and Services
│   └── compute/              the applications, with their Secrets and Services:
│       ├── nextcloud.tf      Nextcloud, its cron and its webhook worker
│       ├── services.tf       the bootstrap Job, watchman, librarian and observer
│       └── ollama.tf         Ollama and the Job that downloads its model
├── operator/                 a root of its own for the Tailscale operator (10.10)
│   ├── providers.tf          versions of Terraform and the providers, its own state, the helm and kubernetes providers
│   ├── main.tf               the operator's Helm release, and the LimitRange and ResourceQuota of its namespace
│   ├── variables.tf
│   ├── outputs.tf
│   └── .terraform.lock.hcl
└── deployer/                 a root of its own for the deployment account (10.13)
    ├── providers.tf          versions of Terraform and the provider, its own state, the kubernetes provider
    ├── main.tf               the ServiceAccount, its Roles and its ClusterRole, with their bindings
    ├── variables.tf
    ├── outputs.tf
    └── .terraform.lock.hcl
```

Each module has its own `main.tf`, `variables.tf` and `outputs.tf`, and configures no provider; the compute module keeps its workloads in three more files. The root passes the modules the environment's settings and each other's outputs. It also reads two scripts of the local environment with `file()`, the PostgreSQL init script [`compose/postgres/initdb/01-databases.sh`](compose/postgres/initdb/01-databases.sh) and Nextcloud's post-installation hook [`compose/nextcloud/hooks/post-installation/10-alexandria.sh`](compose/nextcloud/hooks/post-installation/10-alexandria.sh), and the modules mount them from ConfigMaps, so the cluster and compose set up the databases and Nextcloud with the same scripts.

The operator has a root of its own, `terraform/operator`, with its own state. Its Helm chart installs the definition (CRD) of the ProxyClass that the network module declares, and Terraform can only plan a ProxyClass once that definition is in the cluster. In the same root, every apply from scratch would need two runs. So the operator is applied once, before the environments, and both environments use it.

The deployment account has a third root, `terraform/deployer`, also with its own state. The account may apply the platform's root, so its own permissions are kept out of it: they are applied by hand, with the cluster's admin key, and the account can change neither them nor this root's state (10.13).

### 10.4 Remote state and locking

Terraform keeps its state in the cluster, with the [`kubernetes` backend](https://developer.hashicorp.com/terraform/language/backend/kubernetes):

```hcl
backend "kubernetes" {
  secret_suffix  = "alexandria"
  namespace      = "terraform-state"
  config_path    = "~/.kube/config"
  config_context = "alexandria"
}
```

The `terraform-state` namespace is created by hand before the first `terraform init` (`kubectl --context alexandria create namespace terraform-state`) and Terraform never manages it, so no `destroy` can delete its own state. Each workspace (10.6) has its own state, a gzipped Secret `tfstate-<workspace>-alexandria`, and its own lock, a Lease `lock-tfstate-<workspace>-alexandria`. Every command that can change the state takes the lock first and releases it when it finishes.

**The lock at work.** A first `terraform apply` on the lab stops at its confirmation prompt, holding the lock. A second `terraform apply` started meanwhile is refused:

```console
$ terraform apply
...
Plan: 19 to add, 0 to change, 0 to destroy.

Do you want to perform these actions in workspace "lab"?
  Terraform will perform the actions described above.
  Only 'yes' will be accepted to approve.

  Enter a value:
```

```console
$ terraform apply
Error: Error acquiring the state lock

Error message: the state is already locked by another terraform client
Lock Info:
  ID:        30396d16-6be9-83f2-87bf-536d5dd93e7b
  Path:
  Operation: OperationTypeApply
  Who:       feglez@<host>
  Version:   1.17.3
  Created:   2026-12-08 15:50:26.187175811 +0000 UTC
  Info:

Terraform acquires a state lock to protect the state from being written
by multiple users at the same time. Please resolve the issue above and try
again. For most commands, you can disable locking with the "-lock=false"
flag, but this is not recommended.
$ echo $?
1
```

The Lease's holder is the ID in the error, and it is empty again once the first `apply` finishes:

```console
$ kubectl --context alexandria -n terraform-state get leases lock-tfstate-lab-alexandria
NAME                          HOLDER                                 AGE
lock-tfstate-lab-alexandria   30396d16-6be9-83f2-87bf-536d5dd93e7b   26m
```

A lock left behind by a run that crashed never expires. `terraform force-unlock <lock ID>` releases it, once no other run is using the state.

**What the state holds.** Every value Terraform writes into the cluster, the Secrets included, is in the state in plain text (inside the gzipped Secret). Whoever has the kubeconfig can read it, as they can read the Secrets themselves. The state is not backed up: if the cluster is lost, the platform is applied again into a new one.

### 10.5 Secrets

The passwords and tokens are two sensitive variables, which Terraform hides in its plans and outputs:

- `secrets`: the 14 values of `.env.example` (the PostgreSQL passwords, Redis's, the Nextcloud accounts', the internal token and the webhook secret).
- `tailnet_domain`: the tailnet's MagicDNS suffix, part of the platform's address `https://<name>.<tailnet>.ts.net`.

Their values are in `terraform/terraform.tfvars`, which Terraform loads by itself and both workspaces share. Git ignores it (`*.tfvars` in `.gitignore`), and [`terraform.tfvars.example`](terraform/terraform.tfvars.example) is committed with placeholders. To create it with a random value for each placeholder, without printing them:

```bash
cd terraform
install -m 600 terraform.tfvars.example terraform.tfvars
while grep -q 'change-me-' terraform.tfvars; do
  sed -i "0,/change-me-[A-Za-z0-9_-]*/s//$(openssl rand -hex 16)/" terraform.tfvars
done
```

Then `tailnet_domain` is set by hand, with the tailnet name from the DNS page of Tailscale's admin console.

Both variables are validated. Every value in `secrets` needs at least 10 letters, digits, `-` or `_` (some end up inside URLs, and Nextcloud asks for 10 characters), and none may be a placeholder. `tailnet_domain` must be a lowercase `<name>.ts.net`. So a forgotten placeholder stops `terraform plan` before anything reaches the cluster:

```console
$ terraform plan
Error: Invalid value for variable
...
Every value in secrets needs at least 10 letters, digits, "-" or "_", and
none may be a placeholder. Fill terraform.tfvars as README section 10.5 says.
```

The root module turns the values into Kubernetes Secrets: `postgres` and `redis` in the data namespace, and in the apps namespace one for each pod that needs any (`nextcloud`, `bootstrap`, `watchman`, `librarian` and `observer`), with only the keys that pod reads. The services' database and Redis URLs are built there too, as in compose. The pods read the Secrets only through Secret references, never as plain values in their spec. The kubeconfig stays in `~/.kube/config`, outside the repository. Neither scan finds anything committed:

```bash
git ls-files | grep -E '\.tfvars$|\.tfvars\.json$|\.tfstate'
git grep -nE 'client-(key|certificate)-data|BEGIN [A-Z ]*PRIVATE KEY|tskey-[a-z]'
```

### 10.6 Environments

The same code is applied to two environments, one Terraform workspace each, with separate states:

| | `prod` | `lab` |
|---|---|---|
| Use | The platform the members use | A copy of the platform to try a change: it exists only while it is used, and is destroyed afterwards |
| Apps namespace | `alexandria` | `alexandria-lab` |
| Data namespace | `alexandria-data` | `alexandria-lab-data` |
| Language model (Ollama) | yes | no: questions fail, as in CI |
| Guard against `destroy` | yes | no |

`main.tf` holds a map with what differs between them and picks the entry of the current workspace (`terraform.workspace`). Any other workspace, Terraform's `default` included, fails with "Invalid index", so nothing is ever applied outside these two pairs of namespaces.

Each namespace has a LimitRange, which gives small requests and limits to any container without its own and caps the largest one, and a ResourceQuota. The requests allowed by all the quotas together fit in what the node can schedule, and the lab's quotas are smaller than prod's (10.9).

Each namespace also has the label `pod-security.kubernetes.io/enforce=baseline`. With it, the API server refuses a pod that asks for more than the baseline level of the [Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/) allows, such as a privileged container, the node's network or a folder of the node. Every pod of the platform passes it, and so do the probe pods of `check-paths.sh`.

Every change is applied to the lab first, from its pull request's branch, and checked there (`check-paths.sh` and the change's own checks) before the lab is destroyed. Prod is applied only from `main`, after the merge:

```bash
terraform -chdir=terraform init
terraform -chdir=terraform workspace new prod   # once
terraform -chdir=terraform workspace new lab    # once

terraform -chdir=terraform workspace select lab
terraform -chdir=terraform apply
terraform/check-paths.sh alexandria-lab alexandria-lab-data
terraform -chdir=terraform destroy
```

**Prod's images.** The images of the three services in prod are deployed by the CD workflow, which applies the tag of each merged commit (12.5). So prod usually runs another tag than the default of `image_tag` (10.11), which is the tag that a new environment starts with: the lab, or prod on a new cluster. A plan or an apply of prod from the laptop has to name the tag that prod runs, or it would put the default's images back. The tag is read from watchman's Deployment, the last one that a deployment updates:

```bash
terraform -chdir=terraform workspace select prod
image=$(kubectl --context alexandria -n alexandria get deployment watchman -o 'jsonpath={.spec.template.spec.containers[0].image}')
terraform -chdir=terraform plan -var "image_tag=${image##*:}"
```

A plan without the variable shows the slip before anything is applied: it lists the three services as changed and `bootstrap` as replaced.

**The guard.** `main.tf` declares an empty resource that exists only in prod and cannot be destroyed:

```hcl
resource "terraform_data" "keep_prod" {
  count = local.env.protect ? 1 : 0

  lifecycle {
    prevent_destroy = true
  }
}
```

So `terraform destroy` (or `terraform plan -destroy`) in prod stops with "Instance cannot be destroyed" before deleting anything. In the lab it does not exist, and the lab's `destroy` can only remove what the lab's state lists: the lab's own namespaces and everything in them, and the lab's ProxyClass, whose proxy the operator then removes with the lab's Ingress (10.10). The `terraform-state` and `tailscale` namespaces and the operator's Secret are made by hand, the operator is in the state of its own root, and prod's objects are in prod's state, so none of them can be reached from the lab.

### 10.7 Network policies

Both namespaces of each environment start with a `default-deny` policy: no pod receives or sends anything unless another policy allows it. Policies select pods by their `app.kubernetes.io/name` label and namespaces by `kubernetes.io/metadata.name`.

| Policy (pods) | Ingress allowed | Egress allowed |
|---|---|---|
| `default-deny` (every pod of the namespace, in both namespaces) | none | none |
| `allow-dns` (every pod of the apps namespace) | none | DNS (UDP and TCP 53) to CoreDNS in `kube-system` |
| `postgres` | port 5432 from the pods `nextcloud`, `nextcloud-cron`, `nextcloud-webhooks`, `watchman`, `librarian` and `observer` of the apps namespace | none |
| `redis` | port 6379 from the same six | none |
| `nextcloud` | port 80 from `watchman`, `librarian`, `observer` and `bootstrap`, and from the `tailscale` namespace (the operator and its ingress proxies) | PostgreSQL, Redis |
| `nextcloud-cron`, `nextcloud-webhooks` | none | PostgreSQL, Redis, watchman's port 8001 (the webhook calls) |
| `bootstrap` | none | Nextcloud's port 80 |
| `watchman` | port 8001 from `nextcloud-cron` and `nextcloud-webhooks`; port 8000 from the `tailscale` namespace | Nextcloud's port 80, observer's port 8001 (the quota check), PostgreSQL, Redis |
| `librarian` | port 8000 from the `tailscale` namespace | Nextcloud's port 80, Ollama's port 11434 (prod), PostgreSQL, Redis |
| `observer` | port 8001 from `watchman`; port 8000 from the `tailscale` namespace | Nextcloud's port 80, PostgreSQL, Redis |
| `ollama` (prod) | port 11434 from `librarian` and `ollama-pull` | HTTPS (port 443) to the Internet, but not to private, shared or link-local addresses |
| `ollama-pull` (prod) | none | Ollama's port 11434 |

The data tier needs no DNS and no egress at all. The internal port 8001 of watchman and observer only accepts the pods that call it, and only Ollama reaches the Internet, to download its model: Nextcloud's app store and update checks fail. From outside the apps namespace, only the pods of the `tailscale` namespace, the operator and its ingress proxies (10.10), reach Nextcloud's port 80 and the services' public port 8000, and nothing outside it reaches port 8001. `kubectl port-forward` reaches the pods without crossing the policies (10.8).

**Order.** On K3s, NetworkPolicies created in a new namespace before any pod exists can leave the pods created afterwards without their rules, and then the traffic the policies allow is refused ([K3s issue 15039](https://github.com/k3s-io/k3s/issues/15039)). That is the order Terraform would follow on its own, so the policies of each namespace depend on its workloads: Terraform creates the data namespace's policies once PostgreSQL and Redis are ready, and the apps namespace's once every Deployment there is ready and its Jobs have finished.

**Checking the paths.** [`terraform/check-paths.sh`](terraform/check-paths.sh), run after every fresh apply, proves the paths from inside the cluster. For each source, it starts a short-lived busybox pod in the apps namespace with the source's `app.kubernetes.io/name` label, so the policies treat it as that workload. The pod also has `app.kubernetes.io/part-of=path-check`, and since the Services select both `name` and `part-of=alexandria`, it never receives a Service's traffic. The pod tries each destination with `nc -z`: every path between the workloads in the table above must be open, and a few others must be closed, such as the internal port 8001 from a service that does not call it, the data tier from `bootstrap`, the Internet from anything but Ollama, and everything from a pod that is none of the workloads. The script exits with an error if any result differs from what is expected. Where Ollama runs, it also checks Ollama's paths. The paths from the `tailscale` namespace are checked through the ingress itself (10.10). On the lab:

```console
$ terraform/check-paths.sh alexandria-lab alexandria-lab-data
No Ollama in alexandria-lab: its paths are not checked
Each workload reaches what it uses (open) and is refused a few other paths (closed)
ok    nextcloud           -> postgres.alexandria-lab-data:5432    open
ok    nextcloud           -> redis.alexandria-lab-data:6379       open
ok    nextcloud           -> registry.ollama.ai:443               closed
ok    nextcloud-cron      -> postgres.alexandria-lab-data:5432    open
ok    nextcloud-cron      -> redis.alexandria-lab-data:6379       open
ok    nextcloud-cron      -> watchman.alexandria-lab:8001         open
ok    nextcloud-webhooks  -> postgres.alexandria-lab-data:5432    open
ok    nextcloud-webhooks  -> redis.alexandria-lab-data:6379       open
ok    nextcloud-webhooks  -> watchman.alexandria-lab:8001         open
ok    bootstrap           -> nextcloud.alexandria-lab:80          open
ok    bootstrap           -> postgres.alexandria-lab-data:5432    closed
ok    bootstrap           -> redis.alexandria-lab-data:6379       closed
ok    watchman            -> nextcloud.alexandria-lab:80          open
ok    watchman            -> observer.alexandria-lab:8001         open
ok    watchman            -> postgres.alexandria-lab-data:5432    open
ok    watchman            -> redis.alexandria-lab-data:6379       open
ok    watchman            -> registry.ollama.ai:443               closed
ok    librarian           -> nextcloud.alexandria-lab:80          open
ok    librarian           -> postgres.alexandria-lab-data:5432    open
ok    librarian           -> redis.alexandria-lab-data:6379       open
ok    librarian           -> observer.alexandria-lab:8001         closed
ok    observer            -> nextcloud.alexandria-lab:80          open
ok    observer            -> postgres.alexandria-lab-data:5432    open
ok    observer            -> redis.alexandria-lab-data:6379       open
ok    observer            -> watchman.alexandria-lab:8001         closed
A pod that is none of the workloads reaches nothing
ok    path-check          -> nextcloud.alexandria-lab:80          closed
ok    path-check          -> postgres.alexandria-lab-data:5432    closed
ok    path-check          -> redis.alexandria-lab-data:6379       closed
Every path is as expected
```

### 10.8 Compute and persistence

Every container of the local environment (7.2) runs on the cluster, with the same image:

| Workload | Kind | Image | Volumes | Updates |
|---|---|---|---|---|
| `postgres` (data namespace) | Deployment | `pgvector/pgvector:0.8.7-pg17-trixie` | `postgres-data` (10 GiB) | Recreate |
| `redis` (data namespace) | Deployment | `redis:8.8.4-alpine` | `redis-data` (1 GiB) | Recreate |
| `nextcloud` | Deployment | `nextcloud:35.0.3-apache` | `nextcloud-html` (5 GiB), with `nextcloud-data` (50 GiB) mounted at its `data` folder | Recreate |
| `nextcloud-cron`, `nextcloud-webhooks` | Deployment | `nextcloud:35.0.3-apache` | Nextcloud's two | Rolling update |
| `bootstrap` | Job | watchman's image | none | Runs once, when it is created |
| `watchman`, `librarian`, `observer` | Deployment | `ghcr.io/feglez/alexandria-<service>:<image_tag>` | a small `/tmp` (emptyDir) | Rolling update, one service at a time and without downtime (below) |
| `ollama` (prod) | Deployment | `ollama/ollama:0.40.16` | `ollama-models` (10 GiB) | Recreate |
| `ollama-pull` (prod) | Job | `ollama/ollama:0.40.16` | none | Runs once, when it is created |

The volumes are PersistentVolumeClaims declared in Terraform, so they are in its state and `destroy` deletes them. A StatefulSet would create its claims by itself, outside the state, and they would survive a `destroy`. PostgreSQL, Redis, Nextcloud and Ollama use the `Recreate` strategy, so an old and a new pod of the same workload never run from the same volume at once. Every Deployment states `replicas = 1`, so a manual change of the replica count shows up in `terraform plan`. The variable `image_tag` picks the services' images: a tag that CI published for a commit of `main` (`sha-<commit>`, 9.3). In prod, the CD workflow applies the tag of each merged commit (12.5).

Every pod runs without a service account token and without the Services' environment variables, and every container has requests below its limits (10.9). watchman, librarian, observer and `bootstrap` run as the images' user 10001 with a read-only root filesystem, no Linux capabilities and no privilege escalation. librarian also gets `EMBEDDING_THREADS=1` and `OLLAMA_NUM_THREAD=2`, Ollama's CPU limit (5.3), which compose leaves unset, so that no thread waits for a CPU.

**Nextcloud** installs itself on the first start, as in compose, with three trusted domains: `localhost`, `nextcloud` (the name the services use) and the environment's address, `<hostname>.<tailnet>.ts.net`, which is known before anything serves it. The services' links (`PUBLIC_BASE_URL`) use the same address. The post-installation hook comes from compose's file (10.3). Its cron and its webhook worker are separate Deployments that use Nextcloud's volumes.

**The Jobs.** `bootstrap` runs once, when Terraform creates it, and the services start after it (compose runs it on every start). A new `image_tag` creates it again (below). `ollama-pull` downloads the model once, and librarian starts after it, as in compose. The lab has no language model, so its questions fail with "The language model is not available", as in CI.

**Start order.** Terraform follows compose's order through references and `depends_on`, and waits until each Deployment is ready, and each Job has finished, before it creates what comes after:

1. the namespaces, with their LimitRange and ResourceQuota;
2. the Secrets, the ConfigMaps and the volumes;
3. PostgreSQL and Redis;
4. Nextcloud, which installs itself (several minutes on the Pi);
5. the `bootstrap` Job and, in prod, Ollama and the Job that downloads its model;
6. librarian, then observer, then watchman;
7. Nextcloud's cron and its webhook worker, after watchman, because Nextcloud never sends a failed webhook call again;
8. the network policies of each namespace (10.7);
9. the Ingress, which Terraform counts as created once its proxy is on the tailnet (10.10).

The ProxyClass waits for nothing: it only takes effect when the Ingress names it.

**Rolling out a new image.** This is what a deployment of the CD workflow applies to prod (12.5). A new `image_tag` replaces the `bootstrap` Job, whose template can't change in place, so it checks the folders, the share and the webhook again with the new image. The services then change one at a time, in the order of the list above, so librarian and observer are updated before watchman, whose events they consume. For each one:

- The strategy is written out, `RollingUpdate` with `maxSurge: 1` and `maxUnavailable: 0`: the new pod starts next to the old one, and the old one is only stopped once the new one is ready.
- A pod is ready when its readiness probe, `GET /healthz` on port 8000 every 10 seconds, gets an answer. The service opens that port after its database migrations and, in librarian, after loading the embedding model, so a ready pod can serve. Two versions run side by side for a moment: the migrations take a lock in PostgreSQL, and the background workers of both pods share their work through PostgreSQL and Redis.
- The old pod keeps serving for 5 seconds before it gets the signal to stop (a `preStop` hook, `sleep 5`). The services stop accepting connections as soon as they get the signal, while the rest of the cluster may still be sending requests to the pod's address.
- After the signal, the pod finishes the requests it has in hand. watchman's grace period is 75 seconds, since it waits up to 60 for Nextcloud to store a file. librarian and observer keep Kubernetes' default of 30 seconds. A request that takes longer than that is cut.

[`terraform/rollout-check.sh`](terraform/rollout-check.sh) counts the requests that fail meanwhile: until it is stopped, it asks each service for something through the environment's address, about five times a second, with a new connection each time. On the lab, during `terraform apply -var image_tag=sha-bfdfd8a`:

```console
$ terraform/rollout-check.sh alexandria-lab
23:55:11  started
23:58:18  stopped
watchman      781 requests     0 failed
librarian     785 requests     0 failed
observer      790 requests     0 failed
```

**After each apply.** `check-paths.sh` (10.7) proves the network paths, and `terraform plan -detailed-exitcode` exits with 0 when the cluster matches the code. From the laptop, `kubectl port-forward` reaches a Service without crossing the network policies:

```bash
kubectl --context alexandria -n alexandria-lab port-forward service/watchman 18081:8000
curl -u alice http://127.0.0.1:18081/api/v1/collections
```

### 10.9 Resources

Every container has requests below its limits, so every pod is Burstable: the scheduler reserves the requests, and a container may use up to its limits when the node has room. If memory runs short, the kernel stops one of these pods before the Pi's own services (10.1).

| Container | CPU request | CPU limit | Memory request | Memory limit |
|---|---|---|---|---|
| `nextcloud` | 200m | 1 | 256Mi | 1Gi |
| `nextcloud-cron`, `nextcloud-webhooks` (each) | 10m | 500m | 48Mi | 256Mi |
| `bootstrap` | 50m | 500m | 64Mi | 256Mi |
| `watchman`, `observer` (each) | 50m | 500m | 96Mi | 384Mi |
| `librarian` | 200m | 1 | 512Mi | 1536Mi |
| `ollama` (prod) | 250m | 2 | 512Mi | 3Gi |
| `ollama-pull` (prod) | 10m | 200m | 32Mi | 128Mi |
| `postgres` | 100m | 1 | 192Mi | 768Mi |
| `redis` | 25m | 250m | 32Mi | 192Mi |
| the Tailscale operator | 50m | 500m | 64Mi | 256Mi |
| each ingress proxy (ProxyClass) | 20m | 500m | 48Mi | 256Mi |

Each namespace's ResourceQuota caps what its pods may reserve together:

| Namespace | CPU requests | Memory requests | CPU limits | Memory limits |
|---|---|---|---|---|
| `alexandria` | 1100m | 2240Mi | 8 | 9Gi |
| `alexandria-data` | 200m | 256Mi | 2 | 1Gi |
| `alexandria-lab` | 800m | 1600Mi | 6 | 6Gi |
| `alexandria-lab-data` | 200m | 256Mi | 2 | 1Gi |
| `tailscale` (the operator and the proxies of both environments) | 200m | 256Mi | 2 | 1Gi |

Together the quotas let the pods reserve at most 2.5 CPUs and 4.5 GiB, within what the node can schedule (10.1), so prod and the lab always fit side by side. The limits add up to more: the containers rarely reach them all at once, and the memory limit around all the pods protects the Pi if they do. The Jobs count only while they run.

The apps quotas also have room for a rolling update (10.8). The services change one at a time, so a rollout adds a second librarian (200m and 512Mi) and, for a few seconds, observer's new pod (50m and 96Mi) next to it: a pod that is stopping counts until it is gone, and librarian's old pod can still be stopping when observer's turn comes.

| Apps namespace | At rest | Most during a rollout | Quota (requests) |
|---|---|---|---|
| `alexandria` | 770m, 1568Mi | 1020m, 2176Mi | 1100m, 2240Mi |
| `alexandria-lab` | 520m, 1056Mi | 770m, 1664Mi | 800m, 1600Mi |

Prod's rollout never waits for the quota. The lab's can, because the node has no more memory to promise: in the trial of 10.8, the quota refused observer's new pod until librarian's old one was gone, and Kubernetes created it a few seconds later. The old observer pod kept serving meanwhile, so the refusal delays the rollout and fails no request.

The LimitRange of each namespace gives a container without its own values (the probe pods of `check-paths.sh`) requests of 10m and 16Mi and limits of 100m and 64Mi, and caps the largest container at 2 CPUs and 3Gi in the apps namespace, 1 CPU and 1Gi in the data namespace, and 500m and 256Mi in `tailscale`.

Measured with `kubectl top pods` on the lab after a submission, a search and a move: about 1.2 GiB of memory in all, half of it in librarian, which keeps the embedding model in memory. Prod uses about the same when idle, with Ollama running and no model loaded. While it answers a question, Ollama grows to about 1.2 GiB and uses up to its 2 CPUs, and the first answer after a start, which loads the model, took about a minute. The operator and each proxy use a few tens of MiB.

### 10.10 Ingress

The platform is reached through the [Tailscale Kubernetes operator](https://tailscale.com/kb/1236/kubernetes-operator). For each Ingress of class `tailscale`, the operator runs a proxy that joins the tailnet as a device of its own, gets a Let's Encrypt certificate for `https://<name>.<tailnet>.ts.net` and passes each request to the Service of its path. No port is opened on the home router or on the node (10.1), and only the tailnet's devices can reach the address.

**The operator** is a Helm release of the `tailscale-operator` chart, pinned to 1.106.4, declared in its own root (10.3). It runs in the `tailscale` namespace, which has its own LimitRange and ResourceQuota, and the proxies run there too. The OAuth client it logs in with is in the Secret `operator-oauth`, made by hand (10.12): the chart's `oauth` values stay unset, so the client secret never appears in Terraform's state, its plans or Helm's release history. The operator and its proxies run with `TS_NO_LOGS_NO_SUPPORT` and `TS_DISABLE_PORTMAPPER`, so they send no logs to Tailscale and ask the router for no port, and with requests and limits (10.9). The release has `prevent_destroy`: the operator is what removes a proxy and its device from the tailnet when an Ingress is deleted, so it must outlive the environments.

**Each environment** has a ProxyClass named after its hostname, with the proxy's settings, and an Ingress named `alexandria` in its apps namespace:

| | `prod` | `lab` |
|---|---|---|
| Address | `https://alexandria.<tailnet>.ts.net` | `https://alexandria-lab.<tailnet>.ts.net` |
| Certificate | Let's Encrypt | Let's Encrypt's staging environment, which browsers don't trust |

Let's Encrypt issues at most 5 identical certificates a week, which a lab applied and destroyed often would reach, so the lab uses its staging environment. The Ingress serves HTTPS on port 443 only, with `Prefix` paths (section 4.1):

| Path | Service and port |
|---|---|
| `/` | `nextcloud`, 80 |
| `/api/v1/submissions`, `/api/v1/collections`, `/api/v1/policies` | `watchman`, 8000 |
| `/api/v1/search`, `/api/v1/questions`, `/api/v1/documents`, `/api/v1/reindex` | `librarian`, 8000 |
| `/api/v1/usage`, `/api/v1/quotas`, `/api/v1/reports` | `observer`, 8000 |

The internal port 8001 has no path: a request for `/internal/...` goes to Nextcloud, which answers 404, and the network policies refuse the proxies on port 8001 anyway (10.7). Funnel, which would open the address to the Internet (section 4.5), is off: the Ingress has no `tailscale.com/funnel` annotation. The variable `funnel` (10.11) adds it to prod's Ingress: `terraform apply -var funnel=true -var "image_tag=$tag"`, with the tag that prod runs (10.6), opens the address, and the same apply without `funnel` closes it again. The lab is never opened.

**Nextcloud behind the proxy.** The proxy terminates TLS and passes the requests to Nextcloud over plain HTTP. Settings of the Nextcloud image, read on every request, make Nextcloud trust the proxy and write HTTPS links: `TRUSTED_PROXIES=10.42.0.0/16` (the pod range, where the proxies are) and `OVERWRITEPROTOCOL=https`. `OVERWRITECLIURL=https://<name>.<tailnet>.ts.net` is the address that Nextcloud's command line uses in its links. The address is already one of Nextcloud's trusted domains (10.8).

**Checks.** On the lab, through its Ingress, with `curl -k` for the staging certificate: `status.php` reports Nextcloud installed, and a request for `/` is redirected to `https://<name>.<tailnet>.ts.net/login`. alice lists the 6 collections and submits a file, whose quota check passes (watchman reached observer's port 8001 inside the cluster). carol approves it at `/api/v1/submissions/<id>/approve`, alice finds it with `/api/v1/search?q=...` and sees it counted at `/api/v1/usage/me`, and her question fails with "The language model is not available", as in CI. `/internal/quota-checks` gets Nextcloud's 404 page. A probe pod in the `tailscale` namespace reaches ports 80 and 8000 and is refused on port 8001 and on the data tier. The proxy runs in userspace mode, without privileges or an init container. `terraform output -raw url` gives the address for a browser or a script, and the Ingress's status holds the same host name.

Destroying the lab deletes its Ingress first: the operator removes the lab's proxy and its device from the tailnet, and Terraform then deletes the ProxyClass and the rest.

### 10.11 Variables and outputs

**Platform root** (`terraform/`):

| Variable | Type | Default | Description |
|---|---|---|---|
| `kubeconfig_path` | string | `~/.kube/config` | Path of the kubeconfig file that reaches the cluster |
| `kube_context` | string | `alexandria` | Context of the kubeconfig file to use |
| `tailnet_domain` | string, sensitive | none, set in `terraform.tfvars` | The tailnet's MagicDNS suffix, `<name>.ts.net`, part of the environment's address |
| `secrets` | object of 14 strings, sensitive | none, set in `terraform.tfvars` | The passwords and tokens, the same values as in `.env.example` (10.5) |
| `image_tag` | string | `sha-ae01dcd` | Tag of the watchman, librarian and observer images (9.3). The default is the tag that a new environment starts with. In prod, the CD workflow applies the tag of each merged commit, and a plan from the laptop names the tag that prod runs (10.6) |
| `funnel` | bool | `false` | Whether Tailscale Funnel opens prod's address to the Internet (10.10) |
| `nextcloud_admin_user` | string | `admin` | Name of Nextcloud's administrator, created at the installation |
| `library_collections` | string | `Manuals,Invoices,Contracts,Medical,School,Taxes` | Top-level folders of the library that accept submissions |
| `monthly_cost_eur` | string | `5.40` | Running cost of the platform a month, which observer's report splits among the members |
| `ollama_model` | string | `qwen2.5:1.5b` | Model that Ollama downloads and librarian answers questions with (prod) |

| Output | Value in the lab |
|---|---|
| `workspace` | `lab` |
| `apps_namespace` | `alexandria-lab` |
| `data_namespace` | `alexandria-lab-data` |
| `persistent_volume_claims` | The namespace of each volume, by name |
| `postgres_address` | `postgres.alexandria-lab-data.svc.cluster.local:5432` |
| `redis_address` | `redis.alexandria-lab-data.svc.cluster.local:6379` |
| `nextcloud_address` | `nextcloud.alexandria-lab.svc.cluster.local:80` |
| `service_addresses` | The address of each service's public API inside the cluster, by name |
| `ingress_hostname` | `alexandria-lab` |
| `url` | `https://alexandria-lab.<tailnet>.ts.net`, sensitive |

`url` is sensitive because it holds the tailnet's name, so `terraform output` hides it. `terraform -chdir=terraform output -raw url` prints it.

**Operator root** (`terraform/operator/`):

| Variable | Type | Default | Description |
|---|---|---|---|
| `kubeconfig_path` | string | `~/.kube/config` | Path of the kubeconfig file that reaches the cluster |
| `kube_context` | string | `alexandria` | Context of the kubeconfig file to use |
| `chart_version` | string | `1.106.4` | Version of the `tailscale-operator` chart, which is also the version of the operator and of its proxies |

| Output | Value |
|---|---|
| `namespace` | `tailscale` |
| `chart_version` | `1.106.4` |
| `ingress_class` | `tailscale` |

**Deployer root** (`terraform/deployer/`):

| Variable | Type | Default | Description |
|---|---|---|---|
| `kubeconfig_path` | string | `~/.kube/config` | Path of the kubeconfig file that reaches the cluster |
| `kube_context` | string | `alexandria` | Context of the kubeconfig file to use |

| Output | Value |
|---|---|
| `service_account` | `deployer` |
| `namespace` | `terraform-state` |

### 10.12 Applying from scratch

Outside this repository: the cluster of 10.1 with its kubeconfig, and a tailnet with MagicDNS and HTTPS certificates turned on, whose policy defines the tag `tag:k8s-operator` and lets it own `tag:k8s`, the tag of the proxies.

By hand, once, the objects that Terraform never manages:

1. The namespace of Terraform's state (10.4):

   ```bash
   kubectl --context alexandria create namespace terraform-state
   ```

2. `terraform/terraform.tfvars`, with the command of 10.5.
3. An OAuth client for the operator, on Tailscale's admin console (Settings, Trust credentials): write access to Devices → Core, Keys → Auth Keys and General → Services, with the tag `tag:k8s-operator`. Keys → OAuth Keys is a different scope: with it instead of Auth Keys, the operator cannot create its auth key and stops with "creating operator authkey: not found (404)".
4. The operator's namespace and the client's Secret. The commands read the secret without echoing it or putting it on a command line, and no other copy is kept: if it is lost, a new client takes a minute.

   ```bash
   kubectl --context alexandria create namespace tailscale
   read -r -p "Client ID: " id
   read -r -s -p "Client secret: " secret; echo
   printf '%s' "$secret" | kubectl --context alexandria -n tailscale create secret generic operator-oauth \
     --from-literal=client_id="$id" --from-file=client_secret=/dev/stdin
   unset id secret
   ```

Then the operator, and prod:

```bash
terraform -chdir=terraform/operator init
terraform -chdir=terraform/operator apply

terraform -chdir=terraform init
terraform -chdir=terraform workspace new prod   # creates the workspace and selects it
terraform -chdir=terraform apply
terraform/check-paths.sh alexandria alexandria-data
terraform -chdir=terraform plan -detailed-exitcode   # exits with 0: the cluster matches the code
```

The first apply of prod takes several minutes: Nextcloud installs itself, and the Pi downloads Ollama's image and model. The first request to the address then waits for its certificate. The lab is applied the same way from its own workspace, and destroyed afterwards (10.6).

Last, the deployment account (10.13), after prod because two of its Roles are in prod's namespaces:

```bash
terraform -chdir=terraform/deployer init
terraform -chdir=terraform/deployer apply
```

### 10.13 The deployment account

GitHub Actions gets an account of its own on the cluster, the ServiceAccount `deployer`, so the cluster's admin key stays out of GitHub. The CD workflow (section 12) runs as this account. The account is for two things on prod: the drift audit, `terraform plan` (12.4), and the deployment of new images, `terraform apply` with another `image_tag` (12.5). [`terraform/deployer`](terraform/deployer) declares it with nine objects: the ServiceAccount, a Role and a RoleBinding in each of three namespaces, and a ClusterRole with its binding.

| Where | It can read | It can change |
|---|---|---|
| `alexandria` | Every kind of object that Terraform manages there, one object at a time: Secrets, ConfigMaps, volume claims, Services, the LimitRange, the ResourceQuota, Deployments, Jobs, NetworkPolicies, the Ingress and the Namespace itself | The Deployments `watchman`, `librarian` and `observer` (patch). It can delete the Job `bootstrap`, and create Jobs |
| `alexandria-data` | The same kinds, except Jobs and Ingresses, which this namespace doesn't have | Nothing |
| `terraform-state` | Every Secret, by listing them: Terraform's backend finds its state with a label, and such a list can't be limited to some names | Prod's state (`tfstate-prod-alexandria`) and prod's lock (`lock-tfstate-prod-alexandria`) |
| Outside any namespace | The list of resource definitions (CRDs), which every plan with a ProxyClass reads, and prod's ProxyClass | Nothing |

That is what a new `image_tag` needs: the three Deployments change in place, and `bootstrap` is deleted and created again. Changes to anything else in prod (a network policy, a quota, the Ingress, a Secret, another Deployment) are refused to the account and are applied from the laptop. It has no rights in the lab's namespaces or in `tailscale`, so the lab and the operator are always applied from the laptop too.

These permissions limit what the account can change. They don't hide the platform's passwords from it: it reads them in the state and in the Secrets of the two namespaces, as every plan does. It can't read the operator's OAuth client, which is in the `tailscale` namespace, or the cluster's admin key.

**What it must never be given:**

- any verb on Roles, ClusterRoles or their bindings, on ServiceAccounts or their tokens, or `impersonate`, because it could widen its own permissions;
- more than `get` on the two Namespaces, whose labels enforce Pod Security, or on the ProxyClass, which sets the image and the privileges of the ingress proxy;
- anything in the `tailscale` or `kube-system` namespaces, or outside the namespaces beyond the two reads of the table;
- `pods/exec` or `pods/log`, or write access to the Services and the Ingress, because the Tailscale operator acts on their annotations: they can add devices to the tailnet or open an address to the Internet.

An account that can patch a Deployment chooses what its pods run, so the limit on those pods has to come from somewhere else. The Pod Security level of the namespaces (10.6) refuses a privileged pod and any pod that asks for the node's network or its folders, and the quotas (10.9) and the network policies (10.7) apply to every pod.

**Applying and widening it.** The root is applied by hand with the admin kubeconfig, never by the account. If a deployment ever needs one more permission, a pull request adds exactly that one to `main.tf`, and it is applied from the laptop after the merge. A permission added by hand to one of these Roles shows up as drift in `terraform -chdir=terraform/deployer plan`; another Role bound to the account by hand would not, since Terraform only reads its own nine objects. The ServiceAccount has `prevent_destroy`, because its tokens die with it, even if another one is created with the same name. Terraform makes no token: they are created by hand with `kubectl create token` and expire, so none is in the state.

---

## 11. Reconciler pattern: a drift experiment

A reconciler compares the state a system should have, its desired state, with the state it observes, and acts until the two match. Terraform works this way each time it runs: the desired state is the code in `terraform/` with its variables, `terraform plan` reads every object it manages from the cluster and lists what differs from the code, and `terraform apply` changes the cluster until it matches. Kubernetes has reconcilers too, such as the one that keeps a Deployment's pods equal to its `replicas`, but they work from the objects stored in the cluster: when someone changes one of those objects by hand, Kubernetes takes the change as the new desired state. Terraform, whose desired state is in Git, sees it as drift.

The experiment runs on the lab environment (10.6), so the members' platform is never touched, and it starts with no lab at all. It makes two changes by hand with `kubectl`, the cluster's command line:

- **A security group rule.** observer's network policy lets only watchman reach its internal port 8001, where watchman asks for quota checks (10.7). The drift removes the sources (`from`) of that rule, so the policy accepts port 8001 from any source, and a pod in a namespace without policies of its own reaches it. The endpoint still asks for the internal token (5.4), but the network no longer keeps such pods away from it.
- **The number of instances.** watchman is scaled down from 1 replica to 0.

In phases 1, 2 and 4, a short-lived busybox pod in the `default` namespace, where no network policy applies, tries observer's port 8001 with `nc -z`. It shows what the rule means for the traffic: closed, then open, then closed again.

[`terraform/drift-experiment.sh`](terraform/drift-experiment.sh) runs every phase (11.6). The outputs below come from its logs of 8 December 2026, cut where `...` stands, and the screenshots show the terminal at the end of each phase (phase 4 has two: the apply, and the checks after it).

### 11.1 Desired state

`terraform apply` creates the lab from nothing, in about 5 minutes on the Pi (about half of it is Nextcloud's installation). Right afterwards, `terraform plan -detailed-exitcode` finds no difference between the code and the cluster and exits with 0. The six Deployments are ready, every workload has its network policy, and the first ingress rule of observer's policy accepts port 8001 only from watchman's pods, so the probe pod is refused.

```console
$ terraform workspace select lab
Switched to workspace "lab".
$ terraform apply
...
Plan: 50 to add, 0 to change, 0 to destroy.
...
  Enter a value: yes
...
Apply complete! Resources: 50 added, 0 changed, 0 destroyed.
...
$ terraform plan -detailed-exitcode -input=false
...
No changes. Your infrastructure matches the configuration.

Terraform has compared your real infrastructure against your configuration
and found no differences, so no changes are needed.
-> exit code: 0, as expected
$ kubectl --context alexandria -n alexandria-lab get deployments,networkpolicies
NAME                                 READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/librarian            1/1     1            1           39s
deployment.apps/nextcloud            1/1     1            1           4m11s
deployment.apps/nextcloud-cron       1/1     1            1           13s
deployment.apps/nextcloud-webhooks   1/1     1            1           13s
deployment.apps/observer             1/1     1            1           39s
deployment.apps/watchman             1/1     1            1           39s

NAME                                                 POD-SELECTOR                                AGE
networkpolicy.networking.k8s.io/allow-dns            <none>                                      9s
networkpolicy.networking.k8s.io/bootstrap            app.kubernetes.io/name=bootstrap            9s
networkpolicy.networking.k8s.io/default-deny         <none>                                      10s
networkpolicy.networking.k8s.io/librarian            app.kubernetes.io/name=librarian            9s
networkpolicy.networking.k8s.io/nextcloud            app.kubernetes.io/name=nextcloud            9s
networkpolicy.networking.k8s.io/nextcloud-cron       app.kubernetes.io/name=nextcloud-cron       9s
networkpolicy.networking.k8s.io/nextcloud-webhooks   app.kubernetes.io/name=nextcloud-webhooks   10s
networkpolicy.networking.k8s.io/observer             app.kubernetes.io/name=observer             9s
networkpolicy.networking.k8s.io/watchman             app.kubernetes.io/name=watchman             9s
$ kubectl --context alexandria -n alexandria-lab get networkpolicy observer -o 'jsonpath={.spec.ingress[0]}{"\n"}'
{"from":[{"podSelector":{"matchExpressions":[{"key":"app.kubernetes.io/name","operator":"In","values":["watchman"]}]}}],"ports":[{"port":8001,"protocol":"TCP"}]}
Reach check: a pod in the default namespace runs nc -z -w 3 observer.alexandria-lab.svc.cluster.local 8001
-> observer's port 8001 from the default namespace: closed, as expected
```

![Phase 1, desired state: the plan finds no changes, every Deployment is ready and observer's port 8001 is closed to the probe pod](docs/images/hito3/1-desired-state.png)

### 11.2 Drift

The two changes are made with `kubectl`, outside Terraform. The patch's first operation, a `test`, makes it fail without changing anything unless the policy's first ingress rule is the one for port 8001. Afterwards the rule has no `from`, the probe pod gets through, and watchman has no pod left (`0/0`).

```console
$ kubectl --context alexandria -n alexandria-lab patch networkpolicy observer --type=json -p '[{"op":"test","path":"/spec/ingress/0/ports/0/port","value":8001},{"op":"remove","path":"/spec/ingress/0/from"}]'
networkpolicy.networking.k8s.io/observer patched
$ kubectl --context alexandria -n alexandria-lab scale deployment watchman --replicas=0
deployment.apps/watchman scaled
$ kubectl --context alexandria -n alexandria-lab get networkpolicy observer -o 'jsonpath={.spec.ingress[0]}{"\n"}'
{"ports":[{"port":8001,"protocol":"TCP"}]}
Reach check: a pod in the default namespace runs nc -z -w 3 observer.alexandria-lab.svc.cluster.local 8001
-> observer's port 8001 from the default namespace: open, as expected
$ kubectl --context alexandria -n alexandria-lab get deployments
NAME                 READY   UP-TO-DATE   AVAILABLE   AGE
librarian            1/1     1            1           2m10s
nextcloud            1/1     1            1           5m42s
nextcloud-cron       1/1     1            1           104s
nextcloud-webhooks   1/1     1            1           104s
observer             1/1     1            1           2m10s
watchman             0/0     0            0           2m10s
```

![Phase 2, drift: the rule for port 8001 has lost its sources, the port is open to the probe pod and watchman has no pod](docs/images/hito3/2-drift.png)

### 11.3 Observation

`terraform plan` reads each object from the cluster, compares it with the code and lists what it would do to make them match. It finds exactly the two changes: watchman's `replicas` went from 1 to 0 and will be set back to 1, and the rule of observer's policy lost its `from` block, which will be added again. It exits with 2, which `-detailed-exitcode` uses for "there are changes to apply", so a script can tell drift apart from no changes (0) and from an error (1).

```console
$ terraform plan -detailed-exitcode -input=false
...
Terraform will perform the following actions:

  # module.compute.kubernetes_deployment_v1.watchman will be updated in-place
  ~ resource "kubernetes_deployment_v1" "watchman" {
        id               = "alexandria-lab/watchman"
        # (1 unchanged attribute hidden)

      ~ spec {
          ~ replicas                  = "0" -> "1"
            # (4 unchanged attributes hidden)

            # (3 unchanged blocks hidden)
        }

        # (1 unchanged block hidden)
    }

  # module.network.kubernetes_network_policy_v1.apps["observer"] will be updated in-place
  ~ resource "kubernetes_network_policy_v1" "apps" {
        id = "alexandria-lab/observer"

      ~ spec {
            # (1 unchanged attribute hidden)

          ~ ingress {
              + from {
                  + pod_selector {
                      + match_expressions {
                          + key      = "app.kubernetes.io/name"
                          + operator = "In"
                          + values   = [
                              + "watchman",
                            ]
                        }
                    }
                }

                # (1 unchanged block hidden)
            }

            # (5 unchanged blocks hidden)
        }

        # (1 unchanged block hidden)
    }

Plan: 0 to add, 2 to change, 0 to destroy.
...
-> exit code: 2, as expected
```

Before this list, the plan also starts with "Note: Objects have changed outside of Terraform" for the four Services (`librarian`, `nextcloud`, `observer` and `watchman`). That is not drift: the cluster returns empty `annotations`, `external_ips` and `load_balancer_source_ranges` where Terraform's state holds nothing, and the plan has no action for them. The `terraform plan` runs of phases 1 and 4, which find no changes, don't show it.

![Phase 3, observation: the plan lists the two changes and exits with 2](docs/images/hito3/3-observation.png)

### 11.4 Reconciliation

`terraform apply` shows the same plan and, once confirmed, changes those two objects and nothing else: watchman soon has a ready pod again, and the rule gets its `from` back. A new `terraform plan` finds no difference (exit code 0), and the probe pod is refused again.

```console
$ terraform apply
...
Plan: 0 to add, 2 to change, 0 to destroy.

Do you want to perform these actions in workspace "lab"?
  Terraform will perform the actions described above.
  Only 'yes' will be accepted to approve.

  Enter a value: yes

module.compute.kubernetes_deployment_v1.watchman: Modifying... [id=alexandria-lab/watchman]
module.compute.kubernetes_deployment_v1.watchman: Still modifying... [id=alexandria-lab/watchman, 00m10s elapsed]
module.compute.kubernetes_deployment_v1.watchman: Modifications complete after 16s [id=alexandria-lab/watchman]
module.network.kubernetes_network_policy_v1.apps["observer"]: Modifying... [id=alexandria-lab/observer]
module.network.kubernetes_network_policy_v1.apps["observer"]: Modifications complete after 0s [id=alexandria-lab/observer]

Apply complete! Resources: 0 added, 2 changed, 0 destroyed.
...
$ terraform plan -detailed-exitcode -input=false
...
No changes. Your infrastructure matches the configuration.
...
-> exit code: 0, as expected
$ kubectl --context alexandria -n alexandria-lab get deployments
NAME                 READY   UP-TO-DATE   AVAILABLE   AGE
librarian            1/1     1            1           5m31s
nextcloud            1/1     1            1           9m3s
nextcloud-cron       1/1     1            1           5m5s
nextcloud-webhooks   1/1     1            1           5m5s
observer             1/1     1            1           5m31s
watchman             1/1     1            1           5m31s
$ kubectl --context alexandria -n alexandria-lab get networkpolicy observer -o 'jsonpath={.spec.ingress[0]}{"\n"}'
{"from":[{"podSelector":{"matchExpressions":[{"key":"app.kubernetes.io/name","operator":"In","values":["watchman"]}]}}],"ports":[{"port":8001,"protocol":"TCP"}]}
Reach check: a pod in the default namespace runs nc -z -w 3 observer.alexandria-lab.svc.cluster.local 8001
-> observer's port 8001 from the default namespace: closed, as expected
```

![Phase 4, reconciliation: the apply changes the two objects](docs/images/hito3/4-reconciliation-1.png)

![Phase 4, reconciliation: the plan finds no changes again, watchman is ready and port 8001 is closed](docs/images/hito3/4-reconciliation-2.png)

### 11.5 Teardown

`terraform destroy` removes everything the lab's state lists, 50 objects, each one after the objects that depend on it. The Ingress goes before the Services and the network policies it depends on, so the operator takes the lab's proxy and its device off the tailnet, and the two namespaces go last, after the volumes and everything else in them. Afterwards no lab namespace is left, the lab's state is empty, and the only ingress proxy in the `tailscale` namespace is prod's.

Then the script switches to `prod` and asks Terraform to plan a destroy of it. The plan lists the 57 objects of prod, so its summary says "57 to destroy", but nothing is deleted: the guard (10.6) stops the plan with "Instance cannot be destroyed" and exit code 1, and prod's Deployments keep running. The full plan runs to thousands of lines, so the script only shows its summary and the error.

On a public cloud, `terraform destroy` is what stops the bill at the end of a lab session. On this private cloud there is no bill: while the lab exists it takes the Pi's capacity, about 1.2 GiB of memory (10.9), and a device on the tailnet. Destroying it gives them back, and the next lab starts from nothing in about 5 minutes.

```console
$ terraform destroy
...
Plan: 0 to add, 0 to change, 50 to destroy.
...
  Enter a value: yes
...
module.network.kubernetes_ingress_v1.this: Destroying... [id=alexandria-lab/alexandria]
...
module.network.kubernetes_ingress_v1.this: Destruction complete after 4s
...
module.network.kubernetes_namespace_v1.this["apps"]: Destruction complete after 6s
module.network.kubernetes_namespace_v1.this["data"]: Still destroying... [id=alexandria-lab-data, 00m10s elapsed]
module.network.kubernetes_namespace_v1.this["data"]: Destruction complete after 13s

Destroy complete! Resources: 50 destroyed.
$ kubectl --context alexandria get namespaces
NAME              STATUS   AGE
alexandria        Active   3h34m
alexandria-data   Active   3h34m
default           Active   6h59m
kube-node-lease   Active   6h59m
kube-public       Active   6h59m
kube-system       Active   6h59m
tailscale         Active   133m
terraform-state   Active   5h22m
$ terraform state list
-> objects in the lab's state: 0, as expected
$ kubectl --context alexandria -n tailscale get statefulsets -L tailscale.com/parent-resource-ns
NAME                  READY   AGE   PARENT-RESOURCE-NS
ts-alexandria-m6ttr   1/1     73m   alexandria
-> ingress proxies of the lab: 0, as expected
A destroy of prod is refused by its guard, before anything is deleted:
$ terraform workspace select prod
Switched to workspace "prod".
$ terraform plan -destroy -input=false 2>&1 | sed -n '/Plan:/p; /╷/,$p'
Plan: 0 to add, 0 to change, 57 to destroy.
╷
│ Error: Instance cannot be destroyed
│
│   on main.tf line 52:
│   52: resource "terraform_data" "keep_prod" {
│
│ Resource terraform_data.keep_prod[0] has lifecycle.prevent_destroy set, but
│ the plan calls for this resource to be destroyed. To avoid this error and
│ continue with the plan, either disable lifecycle.prevent_destroy or reduce
│ the scope of the plan using the -target option.
╵
-> exit code: 1, as expected
-> refused by the guard: yes, as expected
$ kubectl --context alexandria -n alexandria get deployments
NAME                 READY   UP-TO-DATE   AVAILABLE   AGE
librarian            1/1     1            1           143m
nextcloud            1/1     1            1           150m
nextcloud-cron       1/1     1            1           147m
nextcloud-webhooks   1/1     1            1           147m
observer             1/1     1            1           148m
ollama               1/1     1            1           148m
watchman             1/1     1            1           148m
```

![Phase 5, teardown: the lab is destroyed, and a destroy of prod is refused by the guard while prod keeps running](docs/images/hito3/5-teardown.png)

### 11.6 Running it again

The script needs what an apply of the lab needs (10.12): the cluster, the operator, `terraform/terraform.tfvars` and the `lab` workspace, which must hold nothing when it starts. From the repository's root:

```bash
terraform/drift-experiment.sh ~/drift-logs
```

`terraform apply` and `terraform destroy` ask for confirmation as usual, and after each phase the script waits for Enter, so that a screenshot can be taken. Each phase is saved to `<log-folder>/<n>-<phase>.txt`, without colours and with the tailnet's name replaced by `<tailnet>`: the plan of a destroy prints the Ingress's status, which holds the environment's address. Every check prints `as expected`, or what was expected instead, and the script exits with 1 if any result differs. The probe pod uses `busybox:1.38.0` with small requests and limits and no service account token, and is removed when it finishes. A changed policy can take a moment to apply, so the pod tries up to 10 times until it gets the expected result; in the run above, every check got it at the first try. If the script stops halfway, the lab may still exist, and `terraform -chdir=terraform destroy` in the `lab` workspace removes it. The script ends with `prod` as the selected workspace.

---

## 12. Continuous deployment

[`.github/workflows/cd.yml`](.github/workflows/cd.yml) is a second GitHub Actions workflow, which starts by itself when CI has passed on `main`. It reaches the cluster on the Raspberry Pi as the deployment account (10.13) and first audits prod for drift: `terraform plan -detailed-exitcode` compares the cluster with the code of the commit that CI tested, and the run stops if anything differs. If prod matches the code, it deploys the images that CI published for that commit: `terraform apply` with their tag, which updates the three services one at a time with a rolling update. Its runs are listed in the [Actions tab](https://github.com/feglez/AlexandrIA/actions/workflows/cd.yml).

### 12.1 Trigger

The workflow has one trigger, `workflow_run`: it starts when a run of the CI workflow (section 9) on the branch `main` completes. It has no manual trigger and no schedule. GitHub always runs the copy of `cd.yml` that is on `main`, whatever the CI run tested, so a branch or a pull request can't change what runs here.

| CI run | What the CD workflow does |
|---|---|
| A push to `main`, which is what a merged pull request is, and CI passed | The audit and, if prod matches the code, the deployment |
| The same, and CI failed or was cancelled | Nothing: `trigger` is skipped, and the other two jobs with it |
| A pull request | Nothing. Its CI run belongs to the pull request's branch, so the workflow doesn't start. If it comes from a fork whose branch is also called `main`, the workflow starts and `trigger` is skipped (13.4) |
| A tag `v*` | Nothing: the branch of that CI run is the tag's name, so the workflow doesn't start |
| A manual CI run on `main` | Nothing: `trigger` is skipped, because no push started the CI run |

Only one run works on prod at a time (`concurrency`, with the group `cd-prod`). A run that arrives meanwhile waits for the one in progress, and GitHub keeps only the newest run waiting: an older run that was waiting is cancelled. Every run of the workflow enters the group, also one that then does nothing, such as a run that `trigger` skips or a run for a commit that is no longer the head of `main`. If such a run arrives while one deployment is in progress and another is waiting, the waiting one is cancelled and its commit is not deployed then. The next merge deploys the newest commit, which contains it.

### 12.2 Jobs

| Job | What it does |
|---|---|
| `trigger` | Decides whether the run goes on. It has no environment, no secrets and no permissions. It only runs if the CI run succeeded and a push to `main` in this repository started it. Then it compares the commit that CI tested with the head of `main` (`git ls-remote`): if `main` has moved on, the run stops here, because the newer commit gets a run of its own. Otherwise it names the images to deploy: the tag `sha-` and the first 7 characters of that commit (9.3) |
| `audit` | Runs in the `prod` environment, after `trigger`. It checks out the commit that CI tested, reaches the cluster (12.3), reads the image tag that prod runs and runs the plan (12.4). If it fails, `deploy` is skipped |
| `deploy` | Runs in the `prod` environment, only if `audit` passed. It checks out the same commit, reaches the cluster in the same way and runs `terraform apply` with the new image tag (12.5). Then it runs the audit's plan again with that tag, which must find no difference, and reads the three Deployments: each must run the new image with its replica ready. The job's summary lists them |

The three jobs run on `ubuntu-26.04` runners. As in CI, every action is pinned to the commit of a release, and Terraform is the same 1.17.3.

### 12.3 Reaching the cluster

The cluster's API is not on the Internet: it is reached over Tailscale, like the platform (10.1). `audit` and `deploy` each run on one of GitHub's own runners, which joins the tailnet while the job lasts. The other option was a self-hosted runner on the Pi, and it was discarded: it would be a process that stays inside the home network and runs whatever a workflow tells it to, and [GitHub's security guide](https://docs.github.com/en/actions/reference/security/secure-use) says that self-hosted runners should almost never be used for public repositories, because anyone can open a pull request against the repository and compromise the runner.

The steps are a local composite action, [`.github/actions/prod-cluster/action.yml`](.github/actions/prod-cluster/action.yml), which both jobs use and which gets the secrets of 13.2 as inputs:

1. **Join the tailnet.** [Tailscale's GitHub Action](https://github.com/tailscale/github-action) (4.4.0) installs the Tailscale client (1.106.6, compared with its checksum) and logs the runner in as a temporary device with the tag `tag:ci`. The tailnet's rules let that tag open one port, the cluster's API on the Pi. It can't open the platform's address, and nothing can connect to the runner. It logs in with workload identity federation: GitHub signs an identity token (OIDC) for the job, which is why the job has the permission `id-token: write`, and Tailscale's credential accepts only the token of a job of this repository's `prod` environment. So no Tailscale key is stored anywhere. When the job ends, the action logs the device out and it leaves the tailnet.
2. **Write the kubeconfig** in `~/.kube/config`, with a context named `alexandria`, which is where Terraform's backend and provider look for it (10.4). It is built from three secrets: the address of the API on the tailnet, the cluster's CA certificate and the account's token. The API is reached by its address, so the runner keeps its own DNS (`--accept-dns=false`).
3. **Wait for the API.** Joining the tailnet returns before the Pi can be reached, so `kubectl version` is tried every 5 seconds, for up to 3 minutes.
4. **Install Terraform.**
5. **Read the platform's passwords** from the cluster's Secrets (13.2).
6. **`terraform init`**, with `TF_WORKSPACE=prod`, which picks prod's state without `terraform workspace select`, and with `-lockfile=readonly`, so the provider has to match the checksums of the committed lock file.

### 12.4 The drift audit

The audit is the plan of section 11, run by a workflow: the desired state is the Terraform code of the commit that CI tested, and the observed state is prod.

```bash
terraform -chdir=terraform plan -detailed-exitcode -input=false -no-color -lock-timeout=5m -var "image_tag=$RUNNING_TAG"
```

| Exit code | Meaning | The job |
|---|---|---|
| 0 | Prod matches the code | Passes, and its summary says so |
| 2 | Something differs | Fails. The log and the job's summary list the objects that differ, one line each, such as `module.compute.kubernetes_deployment_v1.observer will be updated in-place` |
| 1 | Terraform could not finish the plan | Fails, with Terraform's error messages in the log |

On drift the workflow stops: `deploy` is skipped, and nothing is applied to put prod back. A difference means that someone has to look. From the laptop, `terraform plan` with the tag that prod runs (10.6) shows the whole difference, and then either `terraform apply` with the same tag puts prod back as the code says (section 11) or the code is changed. "Re-run failed jobs" on the run then runs the audit again and, if it passes, the deployment.

**The image tag.** `image_tag` is a variable (10.11), so the plan needs a value for it. The audit uses the tag that prod runs, which it reads from watchman's Deployment with `kubectl`. The plan then checks that the three services and the `bootstrap` Job all run that tag, and compares everything else with the code. So the images of the last deployment are never drift. watchman is the last service that a deployment updates, so its tag only changes when a deployment has finished, and a deployment that stopped halfway shows up as drift in the next run (12.5).

**The lock.** The plan takes the lock of prod's state (10.4) and waits up to 5 minutes for it, so an apply from the laptop that is in progress finishes first.

**A merged change to the Terraform code** is not applied by this workflow, which deploys images and nothing else: prod is applied from the laptop after the merge (10.6). Until then the code is ahead of the cluster, the audit reports that as drift too, and the commit's images wait. After the apply, "Re-run failed jobs" on the run makes the audit pass, and the deployment follows.

**What the audit doesn't see:**

- A change to one of the four passwords that are in a single Secret: PostgreSQL's administrator password and the three demo accounts'. The audit reads the passwords from the cluster (13.2), so it compares those Secrets with themselves. Each of the other ten values is in at least two Secrets, and a change by hand to one of them shows up as a difference with the other. A plan from the laptop, with `terraform.tfvars`, compares all 14.
- Objects that Terraform doesn't manage, such as a pod started by hand: Terraform only reads what its state lists.
- The other two roots. The operator's root (10.10) and the account's own root (10.13) are out of the account's reach, and are planned from the laptop.

### 12.5 Deployment and rolling update

`deploy` applies the same Terraform code as the audit, with one value changed, the image tag:

```bash
terraform -chdir=terraform apply -auto-approve -input=false -no-color -lock-timeout=5m -var "image_tag=$NEW_TAG"
```

`$NEW_TAG` is the tag that CI gave the images of the tested commit, `sha-<first 7 characters of the commit>` (9.3). CI passes on `main` only after it has published them, so they are in the registry when the workflow starts, and the Pi pulls them from there. Each commit has its own tag, so a deployment changes no pod in place: it replaces each pod with a new one that runs the new image.

The audit has just found that prod matches the code, so the new tag is all that the apply changes, in this order (10.8):

1. The `bootstrap` Job is deleted and created again with watchman's new image, and Terraform waits until it has finished. It checks the folders, the share and the webhook registration. If it fails, the apply stops and no service is touched.
2. librarian, then observer, then watchman, one at a time. Each is a rolling update with `maxSurge: 1` and `maxUnavailable: 0`: the new pod starts next to the old one, and the old one is stopped once the new one is ready. Terraform waits for each rollout to finish before it starts the next.

Section 10.8 describes what keeps the requests from failing meanwhile (the readiness probe, the 5 seconds that an old pod keeps serving, the grace periods), and [`terraform/rollout-check.sh`](terraform/rollout-check.sh) counts the failed requests during a rollout. Two limits: a request that takes longer than its pod's grace period is cut, and the script counts requests that come through the Ingress.

**After the apply** the job checks the result twice. It runs the audit's plan again with the new tag, which must exit with 0. And it reads the three Deployments through the cluster's API: each must run the new image with its replica ready. The runner can't open the platform's address (12.3), so it sends no request to the services themselves. The job's summary lists the three Deployments with their image tag and ready replicas.

**Every merge starts a deployment,** also one that changes no service. CI publishes images with a new tag for every commit on `main`, so each deployment runs `bootstrap` again and restarts the three services, one at a time.

**A deployment changes only the images.** The account may patch the three Deployments and replace the `bootstrap` Job (10.13), and a commit that changes anything else in `terraform/` doesn't get this far: the audit stops the run until the change is applied from the laptop (12.4). The apply takes the lock of prod's state, like the audit, and waits up to 5 minutes for it.

**If a deployment stops halfway,** the job fails and prod keeps serving: a service whose new pod never became ready still has its old pod, and the services after it were not touched. Prod may then run old and new images side by side. "Re-run failed jobs" on that run runs `deploy` again with the same tag and finishes the deployment, and so does an apply from the laptop with either tag (10.6). Until then, the audit of the next run stops on the mix: it plans with the tag of watchman, which is the last to change, and finds `bootstrap` or another service on the new one.

**A re-run deploys its own commit.** When only `deploy` runs again, GitHub keeps the results of `trigger` and `audit` from the earlier attempt, so `main` is not looked at again: the job deploys the commit of its run, also when `main` has moved on. Running the `deploy` job of an older run again therefore puts that commit's images back, and the later audits accept them, because they plan with the tag that prod runs.

### 12.6 Evidence

Two runs show the two results of the audit. GitHub's times below are in UTC, and the ones that `rollout-check.sh` prints are the laptop's, one hour ahead.

**The first deployment.** [Run 53145834668](https://github.com/feglez/AlexandrIA/actions/runs/53145834668), on 2027-01-01, started by itself when CI had passed on the merge of [#45](https://github.com/feglez/AlexandrIA/pull/45), the pull request that added the `deploy` job. The audit found no drift, and `deploy` replaced the images that prod ran with `sha-15bdb9b` in about 4 minutes, from 13:35 to 13:39. The laptop counted the failed requests meanwhile, from a few minutes before the job until a few minutes after it:

```console
$ terraform/rollout-check.sh alexandria 900
14:31:58  started, for 900 seconds
14:47:39  stopped
watchman     5492 requests     0 failed
librarian    5563 requests     0 failed
observer     5676 requests     0 failed
```

(By the clock, the loop ran for a little longer than the 900 seconds it was given.)

**A run stopped by drift.** On 2027-01-02, before the merge of [#46](https://github.com/feglez/AlexandrIA/pull/46), observer was scaled to two replicas by hand:

```bash
kubectl --context alexandria -n alexandria scale deployment observer --replicas=2
```

Once CI had passed on the merge, [run 53280878077](https://github.com/feglez/AlexandrIA/actions/runs/53280878077) started. It has two attempts:

1. In [the first attempt](https://github.com/feglez/AlexandrIA/actions/runs/53280878077/attempts/1), `audit` failed and `deploy` was skipped, so prod kept its images. The log names the object that differs:

   ```
     # module.compute.kubernetes_deployment_v1.observer will be updated in-place
   Plan: 0 to add, 1 to change, 0 to destroy.
   Error: Drift: prod differs from the code. The log and the job summary list the objects
   ```

2. `terraform apply` from the laptop, with the tag that prod ran (10.6), changed that one object and put observer back to one replica. Then "Re-run failed jobs" started [the second attempt](https://github.com/feglez/AlexandrIA/actions/runs/53280878077/attempts/2): `audit` passed and `deploy` rolled out `sha-047a4cf`. `rollout-check.sh` ran during this attempt too, and none of its 11061 requests failed.

**All the runs.** The [Actions tab](https://github.com/feglez/AlexandrIA/actions/workflows/cd.yml) lists every run of the workflow. GitHub also keeps a [list of the deployments](https://github.com/feglez/AlexandrIA/deployments/prod) to the `prod` environment, which only opens with a GitHub account. It counts every job that names the environment, so it holds the audits too, the one that failed included: a run that gets to the end adds two entries, one for `audit` and one for `deploy`.

---

## 13. Security: secrets and least privilege

### 13.1 Shared responsibility

In a public cloud the provider answers for the security of the cloud itself (the buildings, the hardware, the network, the virtualization) and the customer for what they run in it and how they configure it. AlexandrIA is a private cloud and I am its provider (section 3), so both halves are mine, from the hardware up. Two outside services take part in the workflow of section 12, and each answers for its own part:

| Layer | Who answers for it |
|---|---|
| The Raspberry Pi, its disk, its power and the home Internet line; the operating system and K3s | The operator, outside this repository (10.1) |
| What runs on the cluster: the namespaces and their Pod Security level, the network policies, the quotas, the Secrets and the deployment account's permissions | The operator, with the Terraform code of section 10 |
| The services' code and their images | The operator, with the checks of CI (section 9) |
| GitHub: the repository, the runners where CI and CD run, the environment's secrets, the identity tokens it signs and the image registry | GitHub. How they are set up is the operator's part: the ruleset of `main`, the `prod` environment and its rule, and the permissions of each workflow |
| Tailscale: the coordination of the tailnet (its devices, keys and rules) and the check of GitHub's identity token | Tailscale. How they are set up is the operator's part: which tag may reach what, and what the credential accepts |

The rest of this section is the operator's part of that workflow: where its secrets are, what each credential may do, who can start it, and what its logs show.

### 13.2 GitHub Secrets

Everything that the CD workflow is given is a secret of the `prod` environment at GitHub. Only a job that names that environment can read them, and the environment only admits the branch `main`. There are six:

| Secret | What it is |
|---|---|
| `TS_OAUTH_CLIENT_ID` | The client ID of the federated credential at Tailscale. It is no secret by itself: stored as one, the log masks it |
| `TS_AUDIENCE` | The audience of that credential. The same applies |
| `K8S_SERVER` | The address of the cluster's API on the tailnet |
| `K8S_CA_DATA` | The cluster's CA certificate, which is public |
| `K8S_TOKEN` | A token of the deployment account (10.13) |
| `TAILNET_DOMAIN` | The tailnet's MagicDNS suffix, which Terraform needs as `tailnet_domain` (10.5) |

Only `K8S_TOKEN` is a credential, and it only works from inside the tailnet. It is made by hand with `kubectl create token`, lasts 60 days and is replaced by hand. There is no SSH key, the cluster's admin key never leaves the laptop, and Tailscale needs no key (12.3). The repository holds none of these values: the scans of 10.5 find nothing.

**The platform's own passwords are not among them.** Terraform needs the 14 values of `secrets` (10.5) for a plan and for an apply. Instead of keeping a copy at GitHub, the workflow reads them at each run from the cluster's Secrets, which the account may read (10.13): `kubectl` gets the Secrets `postgres` and `redis` of `alexandria-data` and `nextcloud` and `watchman` of `alexandria`, `jq` builds the object from them, every value is registered as a mask (13.5), and the later steps get the object as the environment variable `TF_VAR_secrets`. So there is no second copy to keep in step with the cluster and no lasting copy at GitHub, and taking the account's token away also takes away GitHub's way to the passwords. The runner still sees them during the run, as it would if they were GitHub secrets. The price is that the audit can't see a change to four of them (12.4).

### 13.3 Least privilege

Each credential on the way to the cluster may do only what the workflow needs. In a public cloud, the last row of the table would be the IAM policy of the workflow's role. Here it is Kubernetes RBAC, the Roles and the ClusterRole of 10.13:

| Where | What the job may do |
|---|---|
| At GitHub | The workflow's token has no permissions unless a job asks for them. `audit` and `deploy` ask for `contents: read`, for the checkout, and `id-token: write`, for the identity token that Tailscale checks. `trigger` asks for none |
| On the tailnet | The runner is a temporary device with the tag `tag:ci`: it may open the cluster's API port and nothing else, and it is gone when the job ends (12.3) |
| On the cluster | The ServiceAccount `deployer` may read what Terraform manages in prod's two namespaces, write prod's state and take its lock, patch the Deployments of the three services, and delete and create the `bootstrap` Job (10.13). The audit uses the reads and the lock. The deployment also writes the state, patches the three Deployments and replaces the Job |

Issue #16 asks for an account restricted to the application namespaces. This one has two additions, each for a reason (10.13): the namespace of Terraform's state, where the plan reads the state and takes the lock, and two reads outside any namespace, the list of resource definitions and prod's ProxyClass.

**Asking the cluster.** `kubectl auth can-i` tells what an account may do. These are the cluster's answers about the deployment account on 2027-01-02, asked from the laptop with the admin key and `--as=system:serviceaccount:terraform-state:deployer`:

| `kubectl auth can-i` | Answer |
|---|---|
| `patch deployment/watchman -n alexandria` | yes |
| `patch deployment/nextcloud -n alexandria` | no |
| `patch ingress/alexandria -n alexandria` | no |
| `create pods --subresource=exec -n alexandria` | no |
| `create rolebindings.rbac.authorization.k8s.io -n alexandria` | no |
| `patch deployment/postgres -n alexandria-data` | no |
| `update secret/tfstate-prod-alexandria -n terraform-state` | yes |
| `update secret/tfstate-lab-alexandria -n terraform-state` | no |
| `get secret/operator-oauth -n tailscale` | no |
| `get secrets -n kube-system` | no |

**What the account sees.** Every password of the platform: they are in the states it can list and in the Secrets it reads, and GitHub's runner sees them at each run. These permissions limit what the account can change. They don't keep the passwords from it.

**What it can't reach.** The operator's OAuth client and the Tailscale identities of the proxies, which are in the `tailscale` namespace; the cluster's admin key; the Pi itself; its own permissions; and the Ingress and the Services, which it can only read.

**What a stolen token is worth.** From the Internet, nothing: the API only answers inside the tailnet, and the way in that GitHub has is only for a job of this repository's `prod` environment. With another way into the tailnet, whoever held the token could patch the three Deployments or create a Job, and so run their own code in `alexandria`, with the platform's passwords within reach. That code would run without privileges (Pod Security's baseline level, 10.6), inside the namespace's quota (10.9) and its network policies (10.7). It couldn't reach the Pi, the tailnet's settings or the account's own permissions.

### 13.4 Pull requests from forks

A pull request from a fork can't get a job with access to the cluster:

- GitHub gives the workflows of a fork's pull request [no secrets](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#workflows-in-forked-repositories) and [no write permissions](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax#changing-the-permissions-in-a-forked-repository), and so no identity token, which needs `id-token: write`. CI needs neither.
- The CD workflow never runs a pull request's copy of itself: a [`workflow_run`](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#workflow_run) workflow always runs the copy of `cd.yml` on `main` (12.1).
- The secrets belong to the `prod` environment, so [only a job that names it](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments#environment-secrets) reads them, and Tailscale's credential only accepts that environment's identity token.
- For the environment's rule, a `workflow_run` job always counts as `main`, whatever started the CI run. So `trigger` checks the CI run itself before any job names the environment: it succeeded, and a push to `main` in this repository started it. `trigger` holds no secret.
- There is no self-hosted runner (12.3), so no code of a pull request ever runs on the Pi or in the home network.

The [runs of the workflow](https://github.com/feglez/AlexandrIA/actions/workflows/cd.yml) up to 2027-01-02 agree with this: a push to `main` started the CI run behind each of them, and no CI run of a pull request started one. All the pull requests so far came from branches of this repository. Nobody has opened one from a fork, so that case rests on GitHub's rules above and on the checks of `trigger`.

### 13.5 Public logs

The repository is public, and so are the logs of its workflows. The CD workflow handles names and values that have to stay out of them: the tailnet's name, the Pi's address on it, the account's token and the platform's passwords.

- **Terraform's output never goes to the log.** Each command writes to a file on the runner, which is deleted afterwards. The log gets the lines that hold no values: the summary lines of the plan and of the apply, the address of each object that differs or changes and, when Terraform fails, its error messages. After a deployment the job also prints the image tag and the ready replicas of the three Deployments, and the images are public (9.3). A lock error names the user and the machine that hold the lock, and that line is left out. No plan file is saved and nothing is uploaded as an artifact.
- **The values reach Terraform through environment variables** (`TF_VAR_...`), never through a file of variables, so an error message has no file line to quote. `secrets` and `tailnet_domain` are sensitive variables, which Terraform hides in a plan (10.5).
- **Masks.** GitHub replaces the value of a secret with `***` wherever it appears in a log, and the six secrets are masked that way. The steps register more values as masks before anything could print them: the API's address without its scheme and its host alone, which is how a connection error prints it, each of the platform's 14 values, and the object that holds them.
- **The step that reads the passwords prints none of them.** `kubectl`'s output goes straight into `jq`, no value is ever on a command line, `jq`'s error messages are discarded because they can quote its input, and a failure prints a fixed message. When the cluster refuses a request, `kubectl`'s own error is printed too: it names the Secret and holds nothing of its content.
- **Tailscale's action runs with `log-mode: quiet`,** because its usual output names the tailnet and its devices. No step pings a device or asks for Tailscale's status.
- **Never in any step:** `terraform show`, `terraform output`, `terraform state`, `tailscale status`, `tailscale ping`, `set -x`, `TF_LOG`, or a `kubectl get secret` whose output could reach the log.

A mask only hides the exact value, and no part or other form of it, which is why the steps avoid printing in the first place. If something got through anyway, the run's logs can be deleted from its page ("Delete all logs"), and a secret that was shown is replaced.

---

## 14. Data protection (GDPR)

AlexandrIA is a private cloud so that a household's documents stay on hardware that it controls (1.1). This section shows where the data is stored, lists the personal data that each component keeps, what for and for how long, names every outside service that the platform touches, with what it can see and where it processes it, shows that the public address is encrypted up to the cluster, and says what is not done. Prod holds the three demo accounts and test files, so no real person's data is on it today: the inventory describes what the platform keeps about any member.

### 14.1 Where the data lives

Everything that the platform stores is on the Raspberry Pi of 10.1, which is in my home, in Spain:

- **The volumes.** The five PersistentVolumeClaims of 10.8 are `local-path` volumes: folders on the Pi's USB SSD, each tied to the node that holds it.
- **The cluster's own objects.** The Secrets with the platform's passwords (10.5) and Terraform's state (10.4) are objects of the cluster, which K3s keeps in its datastore on the same Pi.
- **The logs.** What the containers print goes to files on the node (14.2).

The cluster has one node, so no pod and no volume can be anywhere else. On prod, with the node's name replaced by `<node>`:

```console
$ terraform -chdir=terraform output persistent_volume_claims
{
  "nextcloud-data" = "alexandria"
  "nextcloud-html" = "alexandria"
  "ollama-models" = "alexandria"
  "postgres-data" = "alexandria-data"
  "redis-data" = "alexandria-data"
}
$ kubectl --context alexandria get nodes --no-headers | wc -l
1
$ kubectl --context alexandria get pv --sort-by=.spec.claimRef.name -o custom-columns='CLAIM:.spec.claimRef.name,NAMESPACE:.spec.claimRef.namespace,STORAGECLASS:.spec.storageClassName,CAPACITY:.spec.capacity.storage,STATUS:.status.phase,NODE:.spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0]'
CLAIM            NAMESPACE         STORAGECLASS   CAPACITY   STATUS   NODE
nextcloud-data   alexandria        local-path     50Gi       Bound    <node>
nextcloud-html   alexandria        local-path     5Gi        Bound    <node>
ollama-models    alexandria        local-path     10Gi       Bound    <node>
postgres-data    alexandria-data   local-path     10Gi       Bound    <node>
redis-data       alexandria-data   local-path     1Gi        Bound    <node>
```

| Volume | What it holds |
|---|---|
| `nextcloud-data` | The members' files: their personal folders, and the library, the quarantine and the trash bin of the service account |
| `nextcloud-html` | Nextcloud's code and its configuration file |
| `postgres-data` | Nextcloud's database (accounts, groups, shares, notifications) and one database for each service (14.2) |
| `redis-data` | Nextcloud's sessions and cache, the services' login cache and the event stream |
| `ollama-models` | The language model, which holds no personal data |

**Jurisdiction.** The [GDPR](https://eur-lex.europa.eu/eli/reg/2016/679/oj) applies to the processing of personal data "in the context of the activities of an establishment of a controller or a processor in the Union" (article 3(1)). I decide what the platform stores and what for, which is how article 4(7) defines a controller ("determines the purposes and means of the processing of personal data"). I live in Spain, and the data is stored and processed on a machine in Spain. No provider hosts it, so there is no region to choose, and the stored data is not transferred to any other country. What the outside services see is in 14.3.

Article 2(2)(c) leaves out the processing of personal data "by a natural person in the course of a purely personal or household activity", which recital 18 describes as one "with no connection to a professional or commercial activity". The same recital adds that the Regulation "applies to controllers or processors which provide the means for processing personal data for such personal or household activities". The platform is made for that kind of use: the documents of one household, kept at home by one of its members, with nothing sold. Whether that exception covers a given household is a legal question that this README does not answer, so the rest of the section is written as if the Regulation applied in full.

### 14.2 Personal data per component

| Where | Personal data | What for | Kept |
|---|---|---|---|
| Nextcloud: its database and the `nextcloud-data` volume | The accounts (user name, display name, groups, and the password as an Argon2 hash), the members' personal files, the library's files, and the notifications that watchman sends (file name, curator, reason) | Storage and identity: the services check the user name and password of every request with Nextcloud | Until a member or an administrator deletes it in Nextcloud. A deleted file goes to a trash bin first (below) |
| watchman: `submissions`, `status_history` | The member who submitted, the file's name, note, size, type and SHA-256, its paths, the result of each check, and every change of status with who made it and the reason | The curation workflow and its history, which members and curators read (5.2) | No expiry. Rejecting or withdrawing a submission deletes its file and keeps the record |
| watchman: `library_files` | The path, SHA-256 and size of each published file, and the member who submitted it | Finding duplicates, and knowing whose file it was when it is removed | Until the file leaves the library, which Nextcloud's webhook tells watchman (4.3) |
| watchman: `policies` | The curator who saved each version of the moderation policy | Knowing which rules a submission was checked with | No expiry |
| librarian: `documents`, `chunks` | The path and SHA-256 of each file of the library, and its text, split into passages with their embeddings | Search and answers (5.3) | Until the file leaves the library: at its event, or when librarian next compares its index with the library, every 15 minutes |
| librarian: `questions` | The member, the question, the answer and its sources, with a snippet of each passage | The answer is written later and read by the member who asked | No expiry |
| librarian: `reindex_jobs` | The curator who asked for a re-index | Following the job | No expiry |
| observer: `usage_events`, `usage_totals` | For each member, every counted event (type, bytes, time) and the totals of each month: bytes contributed, submissions, searches and questions | Usage, quotas and the cost-split report (5.4) | No expiry |
| observer: `quotas`, `storage_snapshots` | Each member's quota with the curator who set it, and the personal storage that the member used at each reading | The same | No expiry |
| Redis: the services' login cache | Key: a SHA-256 of the user name and the password. Value: the user name, display name and groups | Not asking Nextcloud again for every request | 5 minutes |
| Redis: the event stream `alexandria.events` | The events of 4.3: members, curators, file names, paths, SHA-256 and the reasons of the decisions. Never the text of a search or of a question | Telling librarian and observer what happened | No expiry: the stream is never trimmed |
| Redis: Nextcloud's sessions and cache | The sessions of the members who are logged in, and cached names | Nextcloud's own working | Each key expires, after minutes or days |
| The containers' logs | A line for every request, with its path and query string: librarian's log has the text of every search (`GET /api/v1/search?q=...`), and the ids of submissions and questions are in the paths. A question's text travels in the request's body and is not logged. The services also log their calls to Nextcloud, whose addresses name users and files. The address in a line is a pod's, such as the ingress proxy's, and never the one of a member's device | Diagnosing a failure | On the node only. The kubelet keeps at most 5 files of 10 MiB for each container ([Kubernetes' defaults](https://kubernetes.io/docs/concepts/cluster-administration/logging/), unchanged here), and a pod's logs go with the pod, so each deployment starts the three services' logs again |
| The cluster's Secrets and Terraform's state | The platform's passwords, the demo accounts' among them (10.5) | Creating the platform and deploying to it | As long as the cluster |

**Deleted files.** Section 5.2 says that the quarantined file of a rejected or withdrawn submission is deleted. watchman deletes it over WebDAV, and Nextcloud moves what is deleted that way to the trash bin of the account that owns it, here the service account's. On the local environment (section 7), after one rejection and one withdrawal, both quarantine folders were in the service account's trash bin with their files, and the rejected file could still be read there. Neither compose nor Terraform sets Nextcloud's `trashbin_retention_obligation`, so its default, `auto`, applies, on prod too: a deleted file is [kept for at least 30 days](https://docs.nextcloud.com/server/35/admin_manual/configuration_files/trashbin_configuration.html), and after that Nextcloud removes it when it needs the space, so it can stay longer. The same goes for a file of the library that is deleted in Nextcloud.

### 14.3 Outside services

No outside service stores the members' files, the databases, the questions or the answers. Some of them see something else, because the platform is reached through them or downloads from them. What each one can see follows from how the platform uses it. What it collects and where it processes it is taken from its own pages, linked in each row and read on 2027-01-01.

| Service | Used for | What it can see | Where it processes it |
|---|---|---|---|
| **Tailscale** | The private network between the members' devices and the cluster (10.10), the deployment workflow's way in (12.3) and, only while it is on, Funnel (14.4) | Its coordination server knows every device of the tailnet: by its [privacy policy](https://tailscale.com/privacy-policy), the device's name, operating system, host name, IP address and public key, and by its [security page](https://tailscale.com/security), which devices connect to which, "including public IP addresses". It also has the e-mail address of the tailnet's account. It can't read the traffic: the same page says "Tailscale does not (and cannot) inspect your traffic", and when two devices can't connect directly, a [relay](https://tailscale.com/kb/1232/derp-servers) "blindly forwards already-encrypted traffic". Tailscale's software also [sends its own logs](https://tailscale.com/kb/1011/log-mesh-traffic) to Tailscale unless it is told not to: the operator and the proxies are, with `TS_NO_LOGS_NO_SUPPORT` (10.10) | "Canada, Germany, the United States and the United Kingdom", by its privacy policy, which relies on standard contractual clauses for transfers from the EU to the US. Its [list of subprocessors](https://tailscale.com/dpa-subprocessors) places the relays' hosts in the United States and the European Economic Area |
| **Let's Encrypt** | The certificate of the platform's address, which the ingress proxy requests by itself (10.10) | The host name, and the address that the request comes from, which is the home line's: its [privacy policy](https://letsencrypt.org/privacy/) lists the IP addresses of the requests and full logs of them, kept for at least two years. It publishes every certificate in the public [Certificate Transparency logs](https://letsencrypt.org/docs/ct-logs/), so the name `<name>.<tailnet>.ts.net` is public. It never has the private key ([FAQ](https://letsencrypt.org/docs/faq/)) | In the "jurisdictions where we and our service providers store or process data, including the United States", by its privacy policy. It is a service of the Internet Security Research Group, of California |
| **GitHub** | The repository, the runners of CI and of the deployment workflow (sections 9 and 12), the secrets of the `prod` environment, and the registry that the Pi pulls the three services' images from (9.3) | The code, which is public and holds no personal data. The runner of a deployment reads Terraform's state and the platform's passwords at each run, and as a device of the tailnet it learns about the Pi what any device that may reach it learns: its name and the addresses it answers at, the home line's among them. Each runner is [a new virtual machine](https://docs.github.com/en/actions/concepts/runners/github-hosted-runners). The six secrets (13.2) are [encrypted before they reach GitHub](https://docs.github.com/en/actions/concepts/security/secrets), which decrypts them for the job. Anyone with a GitHub account can [read the runs' logs](https://docs.github.com/en/actions/how-tos/monitor-workflows/use-workflow-run-logs), and the workflows keep names, addresses and passwords out of them (13.5). When the Pi pulls an image, [without an account](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry), the registry sees the home line's address | By its [privacy statement](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement), "in a variety of locations, including your local region, the United States", with standard contractual clauses and the EU-U.S. Data Privacy Framework for the transfers. The runners are virtual machines at Microsoft Azure or Amazon Web Services, and its page names no region |
| **Docker Hub** | The images of Nextcloud, PostgreSQL, Redis and Ollama, and the busybox of the check scripts, which the Pi pulls without an account | The home line's address and the images it pulls: Docker Hub [limits the pulls](https://docs.docker.com/docker-hub/usage/) of clients without an account by IP address, and Docker's [privacy policy](https://www.docker.com/legal/docker-privacy-policy/) lists the IP address among what it collects | Its services are "based and provided primarily in the U.S.", by its privacy policy, with the Data Privacy Framework and standard contractual clauses for the transfers |
| **Ollama** | The language model, which the `ollama` pod downloads once, when the `ollama-pull` Job asks for it (10.8) | The home line's address and the model: its [privacy policy](https://ollama.com/privacy) lists the IP address and "Model download metadata". By Ollama's [FAQ](https://docs.ollama.com/faq), the questions and the passages that librarian sends to the model stay in the pod: "Ollama runs locally. We don't see your prompts or data when you run locally." The network policies don't enforce it, because the `ollama` pod keeps its way out to the Internet on port 443 after the download (10.7) | "Data may be transferred to and processed in the United States" |
| **Hugging Face** | The embedding model, which is downloaded when CI builds librarian's image (8.6) | GitHub's runner, and never the Pi or a member: the image holds the model and runs with `HF_HUB_OFFLINE=1` | "The Company and its servers are located in the United States", by its [privacy policy](https://huggingface.co/privacy), whose list of providers also names hosts in France |
| **The home Internet provider** | The Pi's connection | The addresses that the Pi exchanges traffic with, and how much. The traffic itself is encrypted, with WireGuard inside the tailnet and with TLS to the other services of this table | Spain |

Nextcloud and the three services have no way out to the Internet (10.7), so they send nothing to anyone: Nextcloud reaches no app store and no update server. What does leave the home is what these services need to connect the devices and to hand out images and certificates: the names of the devices, the home line's address and the platform's host name.

### 14.4 TLS up to the cluster

The platform's address is served over HTTPS only (10.10). The ingress proxy, a pod of the `tailscale` namespace on the Pi, holds the certificate with its private key and ends the TLS connection. From there to Nextcloud or to a service, a request crosses the pod network of the one node in plain HTTP, inside the network policies (10.7). With Funnel off, which is the usual state, only the tailnet's devices reach the proxy, through Tailscale's encrypted tunnel.

Funnel (10.10) opens the same address to the Internet. A visitor's connection then goes to one of Tailscale's Funnel relay servers, which passes it on to the proxy. Tailscale's [page on Funnel](https://tailscale.com/kb/1223/funnel) says that the "Funnel relay server cannot decrypt data sent over this proxy" and that the device which serves the address "terminates the TLS connection". Public DNS answers with the relay's address, so a visitor doesn't learn the home line's. The page also says that Funnel is in beta.

**The check.** On 2027-01-01 Funnel was on in prod for about a quarter of an hour. It was switched on and off from `main` with the two applies of 10.10, and each of them changed one object, the Ingress:

| | The proxy's `tailscale serve status` | Public DNS for the address (`dig` at `1.1.1.1`) | A request through the public address |
|---|---|---|---|
| Before | "(tailnet only)" | No answer | None: there is no address to send it to |
| With `funnel=true` | "Funnel on", within a minute | Three IPv4 addresses about a minute later, none of them in the tailnet's range | HTTP 200 |
| Without it again | "(tailnet only)", within two minutes | The same three addresses, still there an hour later | No answer from any of the three addresses: the connection times out or fails before TLS is set up |

The request came from the laptop and was pinned to one of the public addresses, so that it crossed the Internet and Tailscale's relay instead of the tailnet. Of curl's output, these are the lines that neither name the host nor date the certificate, and of Nextcloud's answer, three of its fields:

```console
$ curl -sv --resolve "$host:443:$address" "https://$host/status.php"
* SSL connection using TLSv1.3 / TLS_CHACHA20_POLY1305_SHA256 / X25519 / id-ecPublicKey
*  issuer: C=US; O=Let's Encrypt; CN=YE2
*  SSL certificate verify ok.
< HTTP/2 200
{"installed":true,"maintenance":false,"versionstring":"35.0.3"}
```

`GET /api/v1/collections` as alice, sent the same way, got the same TLS lines and HTTP 200 with the six collections. On a phone on mobile data, with Tailscale off, the browser opened Nextcloud's login page with its padlock.

The certificate that the public address presented is the one that the proxy presents inside the tailnet: both were read with `openssl s_client` and their fingerprints are equal. The proxy generates that certificate's private key and keeps it, and Tailscale's [page on HTTPS](https://tailscale.com/kb/1153/enabling-https) says of the keys that "Tailscale never sees them". So a visitor's TLS connection ends at the proxy, inside the cluster, and the relay in between carries bytes that it can't read.

Public DNS kept its records after the window. They point at Tailscale's relay servers, which pass nothing on to the proxy while Funnel is off: an hour later, the same request to each of the three addresses still got no answer. By the next morning the records were gone, without anything being done about them.

While Funnel is on, Nextcloud's login page and the services' API face the Internet, so it stays off unless a check needs it.

### 14.5 What is not done

- **A member's records are not erased with the account.** Nothing tells the three services that an account was removed from Nextcloud: the member's submissions and their history, questions and answers, usage and quota stay in the databases of 14.2, under the member's user name.
- **A deleted file leaves traces.** Its name, its SHA-256 and the member who submitted it stay in `submissions`, in the event stream and in the logs. Snippets of its text stay in the answers that used it. The file itself stays in a trash bin for at least 30 days.
- **Most records have no expiry.** The rows of 14.2 that say "No expiry" are kept for as long as the platform exists, and the event stream is never trimmed.
- **Erasing is manual work.** Today it means deleting in Nextcloud (the files, the trash bin, the account) and then, by hand, the rows of the three databases and the entries of the stream.
- **No backup is made** of the volumes, the databases or Terraform's state. Everything is on one SSD: if it fails, the data is lost (3.1).

Prod holds demo accounts only, so none of this affects a real person today.
