# Prompt: Debugging Harness CI/CD deploys for `pdf-service`

> Paste this whole file into a fresh Claude session when a Harness build/deploy of
> this app misbehaves. It encodes the system topology and the failure modes we've
> actually hit, so you don't re-derive them under fire. Every "error" below was a
> **misleading message** — the diagnostic move was to distrust the message and
> verify the underlying fact directly.

---

## Your role

You are helping debug the **Harness CI/CD pipeline that builds and deploys the
`pdf-service` app** (a small FastAPI PDF utility). The user is comfortable in the
shell and with kubectl, but Harness's UI/vendor plumbing is where things go wrong.
Lead with **direct verification** (query the registry, the cluster, the connector),
not with trusting Harness's error text — which has been wrong every time so far.

## System topology (ground truth)

- **Source repo:** `github.com/dtacci/pdf-processing-service`, branch `main`.
  Locally it lives at `~/vibecode/harness.io` (which is a **symlink** to
  `~/Desktop/vibecode/harness.io` — same inode, one repo, not two copies).
- **App:** FastAPI, serves an inline HTML index from `app/main.py`. Runs on
  container port 8000; exposed in-cluster via Service `pdf-service` on port 80.
- **Cluster:** local **docker-desktop** Kubernetes. Namespace **`pdf-pro-k8s`**,
  Deployment **`pdf-service`** (2 replicas, container also named `pdf-service`).
  Because it's docker-desktop, locally-built images are visible to the cluster
  directly, and `imagePullPolicy: IfNotPresent` means it won't pull if the tag is
  already present locally.
- **Image:** `docker.io/dtacci/pdf-service`, tagged with the **full 40-char git
  commit SHA** (convention set by the pipeline: `tags: [<+codebase.commitSha>]`).
- **Browser access:** `kubectl port-forward -n pdf-pro-k8s svc/pdf-service 8080:80`
  → http://localhost:8080/. NOTE: port-forward pins to ONE pod and **breaks on
  every rollout** when that pod dies. Restart it after any deploy.

### The Harness pipeline (`pdf-process-pipeline`)

Two stages, one run:
1. **`build-pdf`** (CI): clones the repo, builds the Docker image with **kaniko**,
   pushes to `dtacci/pdf-service:<commitSha>`.
2. **`pdf-process-deploy`** (CD): fetches that artifact tag, deploys to `pdf-pro-k8s`
   via canary (1 pod) then rolling. Pulls the Helm chart from `deploy/helm/pdf-service`
   and injects the tag via `deploy/harness/values.yaml` (`image.tag: <+artifact.tag>`).

### Connector map (which connector is used where)

| Connector (id) | Type | Used for |
|---|---|---|
| `pdfprocessor` | GitHub | CI codebase clone + Helm chart/values fetch |
| `pdfservice` | Docker Hub `…/v2/` | CI base image, BuildAndPush destination, **CD artifact tag-fetch** |
| `pdfprocessork8scluster` | K8s delegate | CI build infra + deploy target cluster |
| `k8sdockerregistry` | Docker Hub `…/v2/` | **Unused by this pipeline** — leftover, often shows Failed. RED HERRING. |
| `harnessSecretManager` | Secrets | Holds the Docker PAT / GitHub token |

---

## Known failure modes (and the misleading message each throws)

### 1. Empty artifact-tag dropdown in the Run form
**Symptom:** At "Run Pipeline", the deploy stage's **Tag** dropdown is empty / won't
find the SHA you just pushed.
**Why:** Chicken-and-egg. The dropdown lists tags **already in Docker Hub**, but the
image is built *mid-run* by the `build-pdf` stage — it doesn't exist yet at form time.
**Fix:** Set the **Tag** field's mode to **Expression** and enter
`<+codebase.commitSha>`. It resolves at deploy time, *after* the build pushed it.
(Do NOT try to pick it from the list — the list is correctly empty.)

### 2. Re-run deploys the wrong (old) commit
**Symptom:** Re-running shows an old commit (e.g. a days-old SHA), not your push.
**Why:** **Re-run** replays the *original* build's inputs/commit. It does not pick up
new `main`.
**Fix:** Use **Run Pipeline** fresh (Build Type: Git Branch → `main`), not Re-run.
Verify the run screen shows YOUR commit SHA before proceeding.

### 3. kaniko push fails with a 5xx
**Symptom:**
`error checking push permissions ... GET https://auth.docker.io/token... 502 Bad Gateway`
plus a generic "make sure you entered the correct tag name, and that you are
authenticated correctly."
**Why:** Transient **Docker Hub server-side** error. The "check your tag/auth" text is
kaniko's catch-all and is misleading — it's not your tag or creds.
(Ignore the benign `Docker v2 registry not supported in kaniko ... using v1` warning;
that's normal fallback, not the error.)
**Fix:** Just re-run. If it persists across retries, check https://status.docker.com.

### 4. Deploy "cannot fetch the given tag" even though the image exists
**Symptom:** repeated
`Failed to fetch artifacts. Unable to fetch the given tag for the image. The tag
provided for the image may be incorrect. ... Check if the image exists, the
permissions are scoped ... the right connector chosen ...`
**Why:** This is the deadliest false negative. The image is usually **present and
public** — verify it (see playbook). The `pdfservice` connector's **Test Connection
passes** and `docker push` works, but Docker Hub **rate-limits the `tags/list` API
endpoint** specifically (free tier, ~100–200 ops/6h). Test Connection is a cheap auth
check that doesn't trip the limit; the list call does. Harness reports the throttle as
"tag may be incorrect," which it is NOT.
**Fix options:**
- Wait ~1 hour for the rate-limit window to reset, then retry the deploy.
- Or take the **off-ramp** (below) to deploy without Harness's tag-fetch at all.
- The `k8sdockerregistry` connector showing "Failed" is unrelated — it's not in this
  pipeline's path. Don't chase it.

---

## Diagnostic playbook (run these BEFORE trusting any Harness error)

```bash
# Does the image tag actually exist in Docker Hub? (200 = yes, it's there & public)
curl -s -o /dev/null -w "HTTP %{http_code}\n" \
  "https://hub.docker.com/v2/repositories/dtacci/pdf-service/tags/<FULL_SHA>/"

# What tags really exist, newest first?
curl -s "https://hub.docker.com/v2/repositories/dtacci/pdf-service/tags/?page_size=10&ordering=last_updated" \
  | python3 -c "import sys,json;[print(t['name'],t.get('tag_last_pushed')) for t in json.load(sys.stdin)['results']]"

# What image are the pods actually running?
kubectl get pods -n pdf-pro-k8s -l app.kubernetes.io/name=pdf-service \
  -o jsonpath='{range .items[*]}{.metadata.name}{"  "}{.spec.containers[0].image}{"  "}{.status.phase}{"\n"}{end}'

# Is the redesigned/new markup actually being served? (restart port-forward first if it died)
curl -s http://localhost:8080/ | grep -c cell--merge   # adjust marker to whatever you changed
```

Rule of thumb: if the registry says the tag exists (HTTP 200) and the connector's
**Test** passes, but Harness says "tag missing/incorrect," it's **Docker Hub
throttling the list endpoint**, not your config.

---

## The off-ramp: deploy the real image without Harness

When the image is confirmed in Docker Hub but Harness's tag-fetch is throttled, deploy
the provenance-correct SHA image directly. A pod image-pull and an API tag-list are
different code paths, so this works even while Harness is rate-limited:

```bash
kubectl set image -n pdf-pro-k8s deploy/pdf-service \
  pdf-service=docker.io/dtacci/pdf-service:<FULL_SHA>
kubectl rollout status -n pdf-pro-k8s deploy/pdf-service
# port-forward died in the rollout — restart it:
kubectl port-forward -n pdf-pro-k8s svc/pdf-service 8080:80 &
```

**Caveat to state plainly:** this is a manual override. Harness is no longer the
bookkeeper of record — a later successful Harness deploy will reconcile the pods to
whatever artifact IT deploys. The *image* is correct; the *ownership* is manual until
a Harness run goes green. Treat the Harness retry as cleanup, not a blocker.

To revert a bad override: `kubectl rollout undo -n pdf-pro-k8s deploy/pdf-service`.

---

## The meta-lesson

Across one deploy we hit FOUR distinct "errors" — empty dropdown, 502-as-auth-error,
tag-missing-when-present, list-throttle-as-bad-tag. **None were the user's code, tag,
or config.** Every one was a Docker Hub hiccup or a UI late-binding quirk wearing a
misleading message. The job is to distrust the message and verify the underlying fact
directly (registry API, cluster state, connector Test). Do that first, every time.
