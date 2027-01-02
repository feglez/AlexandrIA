# Contributing guide

This document defines the engineering workflow used throughout the project: branching strategy, commit conventions, and how work flows from a user story to `main`.

## Branching strategy

The project follows a **trunk-based workflow with short-lived feature branches**.

- `main` is the only long-lived branch and must always be in a working state.
- Direct pushes to `main` are not allowed. All changes reach `main` through a **pull request** that uses the [PR template](.github/PULL_REQUEST_TEMPLATE.md).
- Work happens in short-lived branches created from the latest `main`. They are deleted after merging.

### Branch naming

`<type>/<issue-number>-<short-description>`

| Prefix      | Use                                               | Example                               |
|-------------|---------------------------------------------------|---------------------------------------|
| `feat/`     | New functionality                                 | `feat/4-submission-review`            |
| `fix/`      | Bug fixes                                         | `fix/3-duplicate-hash-check`          |
| `docs/`     | Documentation only                                | `docs/1-architecture-diagram`         |
| `refactor/` | Internal changes without behaviour change         | `refactor/4-nextcloud-client`         |
| `test/`     | Tests only                                        | `test/7-search-integration`           |
| `chore/`    | Maintenance (dependencies, configuration)         | `chore/bump-fastapi`                  |
| `build/`    | Container images, compose, build configuration    | `build/12-local-environment`          |
| `ci/`       | GitHub Actions workflows (CI and CD)              | `ci/13-continuous-integration`        |

### Merge policy

- PRs are merged with **squash merge**, so each PR becomes one Conventional Commit on `main`.
- A PR must reference the user story it implements: `Closes #<n>`, or `Refs #<n>` if more PRs of the same story follow.
- The CI workflow must be green before merging. Its `ci-ok` job fails unless every other job passed (see [README section 9](README.md#9-continuous-integration)).
- A merge to `main` is deployed. CI runs again on `main` and publishes the commit's images. When it passes, the CD workflow audits prod (`terraform plan -detailed-exitcode`, which stops the run if the cluster differs from the code of the merged commit) and then deploys those images with a rolling update (see [README section 12](README.md#12-continuous-deployment)). It deploys images only, so a change to the Terraform code is applied to prod from the laptop right after its merge: the audit stops the deployment until then.

Repository settings (*Settings → Rules → Rulesets* for `main`): require a pull request before merging, require the `ci-ok` status check to pass, block force pushes, and allow only squash merges.

## Commit convention

Commits follow [Conventional Commits 1.0.0](https://www.conventionalcommits.org/en/v1.0.0/):

```
<type>(<optional scope>): <short imperative summary>

[optional body: what and why, not how]

[optional footer: Closes #12, BREAKING CHANGE: ...]
```

**Types:** `feat`, `fix`, `docs`, `refactor`, `test`, `chore`, `build` (Dockerfiles, `compose.yaml` and build configuration), `ci` (GitHub Actions workflows).

**Scopes:** `watchman`, `librarian`, `observer`, `nextcloud`, `infra` (the Terraform code in `terraform/`), `docs`, `ci`.

Examples:

```
feat(watchman): add SHA-256 duplicate detection to submission checks
fix(librarian): skip empty chunks when indexing scanned PDFs
docs: add NIST SP 500-292 actor mapping
chore: add pull request template
build(librarian): bake the embedding model into the image
feat(infra): run PostgreSQL and Redis on the cluster
ci: build the arm64 images on a native runner
```

## From user story to `main`

1. Pick (or create) a GitHub Issue using the **User story** template. It must have the `user-story` label, acceptance criteria, a checklist of technical tasks, and a milestone (Hito 1-5).
2. Create a branch following the naming convention above.
3. Commit using Conventional Commits; tick the issue checklist as tasks are completed.
4. Open a pull request with the PR template and `Closes #<n>` (or `Refs #<n>`, as the merge policy says).
5. Once the checklist is complete and CI is green, squash-merge and delete the branch.

## Local development

**Tools:** Docker with Docker Compose, and [uv](https://docs.astral.sh/uv/) for the Python projects. The lock files were made with uv 0.13.9, the version used to build the images; after adding or updating a dependency, relock with that version so that `uv sync --locked` keeps working in the Dockerfiles. For the infrastructure in `terraform/`: Terraform 1.17.3 and kubectl.

**Layout:** each service under `services/` is an independent uv project with its own `pyproject.toml`, `uv.lock`, Dockerfile and tests. Some modules are copies in the three services (`config.py`, `problems.py`, `auth.py`, `resources.py`, `db/` and the tests' `conftest.py`), so a fix in one of them must be applied to the three. A service may add its own settings and clients to them (watchman has the WebDAV, quota and event clients); only the shared part is the same everywhere.

**Whole platform:** `cp .env.example .env && docker compose up -d --wait`. See [README section 7](README.md#7-local-environment).

**Linters**, from the repository root:

```bash
uvx ruff@0.17.6 check services
uvx ruff@0.17.6 format --check services
for svc in watchman librarian observer; do
  docker run --rm -i hadolint/hadolint:v2.15.1 < services/$svc/Dockerfile
done
terraform fmt -check -recursive terraform
terraform -chdir=terraform init -backend=false
TF_WORKSPACE=prod terraform -chdir=terraform validate
TF_WORKSPACE=lab terraform -chdir=terraform validate
terraform -chdir=terraform/operator init -backend=false
terraform -chdir=terraform/operator validate
terraform -chdir=terraform/deployer init -backend=false
terraform -chdir=terraform/deployer validate
```

`init -backend=false` and `validate` need no access to the cluster. Each environment is validated on its own because the code refuses Terraform's `default` workspace. The Tailscale operator and the deployer's account have their own roots, `terraform/operator` and `terraform/deployer`, without workspaces.

**Infrastructure.** `plan` and `apply` need the cluster: the kubeconfig and `terraform/terraform.tfvars`, which are never committed. [README section 10](README.md#10-infrastructure-as-code) describes the cluster, the environments and how a change is tried on the `lab` environment before `prod`. The CD workflow sets the images that prod runs, so a plan or an apply of prod names that tag:

```bash
image=$(kubectl --context alexandria -n alexandria get deployment watchman -o 'jsonpath={.spec.template.spec.containers[0].image}')
terraform -chdir=terraform plan -var "image_tag=${image##*:}"
```

**Tests.** Unit tests need nothing else. Integration tests need PostgreSQL with pgvector and Redis, and the ones in the compose stack are not reachable from the host, so start two throwaway containers on other ports (PostgreSQL needs a few seconds before it accepts connections):

```bash
docker run -d --rm --name test-pg -p 127.0.0.1:55432:5432 -e POSTGRES_PASSWORD=test pgvector/pgvector:0.8.7-pg17-trixie
docker run -d --rm --name test-redis -p 127.0.0.1:56379:6379 redis:8.8.4-alpine

cd services/watchman   # or librarian, observer
TEST_DATABASE_URL=postgresql+asyncpg://postgres:test@127.0.0.1:55432/postgres \
TEST_REDIS_URL=redis://127.0.0.1:56379/0 uv run pytest

docker stop test-pg test-redis
```

Without `TEST_DATABASE_URL` and `TEST_REDIS_URL` the integration tests are skipped (they fail instead when the `CI` variable is set). Each run recreates the database `test_<service>`. Nextcloud and Ollama are never called for real in these tests: their answers are mocked with respx. librarian's relevance tests use the real embedding model: the first time, fastembed downloads it (about 240 MB) to `FASTEMBED_CACHE_PATH`, or to `fastembed_cache` in the system's temporary directory. If it cannot be downloaded, they are skipped, except in CI.

**Smoke test.** With the stack running (`docker compose up -d --wait`), `tests/smoke/smoke.sh` tries the main flow through the published ports, with the real Nextcloud. It reads the passwords from `.env` and needs curl and jq. It submits new content on every run, so it can run again on the same volumes. With the `llm` profile it checks that a question is answered from the member's file; without it (as in CI), that the question fails because the language model is not available.

**Large files.** `tests/smoke/large-files.sh`, with the stack running, times the indexing of large files from their approval: a Markdown file with about 1 MB of text and a 5 MB PDF made mostly of images must be searchable within 60 seconds, and a 5 MB Markdown file that is all text shows how long the slowest case takes. It also shows librarian's memory. It needs python3 as well, takes a few minutes and deletes its files at the end. CI does not run it.

**Contracts.** [`contracts/`](contracts) holds the example requests and answers of the internal calls between services. Both sides test against the same file.

**CI** runs the same linters and tests, with the same tool versions, on every pull request. It also builds the images for amd64 and arm64, starts the compose stack and runs the smoke test (see [README section 9](README.md#9-continuous-integration)).
