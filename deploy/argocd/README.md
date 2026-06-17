# GitOps deploy (Argo CD + Argo Rollouts)

This replaces the Harness CI/CD pipeline with a pull-based GitOps flow. Nothing
pushes to the cluster; the cluster reconciles itself toward git.

## The flow

```
edit app/  →  push main  →  GitHub Actions (.github/workflows/ci.yaml)
                              ├─ make verify  (ruff + mypy + pytest+cov)
                              ├─ build + push ghcr.io/dtacci/pdf-service:<sha>
                              └─ write <sha> into deploy/argocd/values.yaml, commit, push
                                           │
                                           ▼
        Argo CD (watches this repo)  →  syncs the Helm chart
                                           │
                                           ▼
        Argo Rollouts  →  canary (1/2 pods → pause 30s → promote)
```

- **Source of truth for what's deployed:** `deploy/argocd/values.yaml` (`image.tag`).
- **Roll back:** `git revert` the `deploy:` commit. Argo reconciles to the old tag.
- **Manual `kubectl` drift self-heals:** `syncPolicy.selfHeal: true` reverts it.

## One-time bootstrap

```bash
# 1. Argo CD
kubectl create namespace argocd
kubectl apply -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml

# 2. Argo Rollouts controller (required because rollout.enabled=true)
kubectl create namespace argo-rollouts
kubectl apply -n argo-rollouts -f https://github.com/argoproj/argo-rollouts/releases/latest/download/install.yaml

# 3. Register the app
kubectl apply -f deploy/argocd/application.yaml

# 4. (optional) Rollouts kubectl plugin, to watch/promote canaries
#    kubectl argo rollouts get rollout pdf-service -n pdf-pro-k8s --watch
```

## Notes / knobs

- **Registry:** GHCR. Make the package public (or add an imagePullSecret) so the
  cluster can pull. The first GHCR image lands on the next CI run on `main`.
- **No Rollouts controller?** Set `rollout.enabled=false` in the chart values to
  fall back to a plain `Deployment` (no canary).
- **Metric-gated canary:** set `rollout.analysis.enabled=true` and
  `serviceMonitor.enabled=true` (needs Prometheus Operator), then add an
  `- analysis:` step in `rollout.canary.steps`. See `templates/analysistemplate.yaml`.
- **GITHUB_TOKEN** is auto-provided to Actions — no Docker Hub PAT to rotate.
