# 04. Kustomize, Helm, 그리고 App of Apps

> 02~03에서는 일반 YAML 폴더를 배포했다. Argo CD는 **Kustomize와 Helm도 그대로 이해한다.**
> 00_podinfo/08에서 만든 **Kustomize overlay**와 00_podinfo/09에서 쓴 **podinfo Helm 차트**를 Argo CD로 배포해 보고,
> 마지막으로 **Application들까지 Git으로 관리하는 App of Apps** 패턴을 해본다.

> ⚠️ 01-install(Argo CD)이 설치돼 있어야 한다. 03에서 만든 `first-app`은 지워도 된다.

---

## 0. 개념

### Argo CD는 source를 어떻게 해석하나
argocd-repo-server가 `path`의 내용을 보고 **자동으로** 판단한다.
| 폴더에 있는 것 | Argo CD가 하는 일 |
|---|---|
| `kustomization.yaml` | `kustomize build` |
| `Chart.yaml` | `helm template` |
| 그 외 | 일반 YAML로 apply |

Helm 저장소(`helm repo`)의 차트를 직접 지정할 수도 있다(`chart:` 필드).

### ⚠️ Argo CD는 `helm install`을 하지 않는다
Argo CD는 Helm 차트를 **`helm template`으로 YAML로만 만든 뒤** 직접 apply한다. 그래서:
- `helm list`에 **안 나온다.**
- `helm rollback`, `helm upgrade`를 쓰지 않는다. 버전과 설정은 **Application의 `targetRevision`과 values**로 관리한다.

---

## Step 1. 준비

### 폴더 구조
```
04_gitops/
└── 04-kustomize-helm/
    ├── guideline.md
    ├── app-kustomize-dev.yaml      ← Step 2
    ├── app-kustomize-prod.yaml     ← Step 2
    ├── app-helm.yaml               ← Step 3
    └── apps/                       ← Step 4 (App of Apps)
        ├── root.yaml
        └── children/
            ├── kustomize-dev.yaml
            └── helm-podinfo.yaml
```
```powershell
cd C:\Users\hamna\Documents\hello_k8s\04_gitops\04-kustomize-helm
```

### 00_podinfo/08-kustomize가 GitHub에 있는지 확인
Step 2는 00_podinfo/08에서 **직접 만든** `base/`, `overlays/dev`, `overlays/prod`를 그대로 쓴다.
```powershell
Get-ChildItem ..\..\00_podinfo\08-kustomize -Recurse -Filter kustomization.yaml
git -C ..\.. status --short 00_podinfo/08-kustomize        # 커밋 안 된 게 있으면 commit & push
```
> ⚠️ 08을 아직 안 했다면 08부터 하고 오자. 파일이 GitHub에 push돼 있어야 한다.

---

## Step 2. Kustomize overlay를 Argo CD로

📄 `app-kustomize-dev.yaml`
```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: podinfo-dev
  namespace: argocd
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://github.com/nahyunsama/hello_k8s.git
    targetRevision: main
    path: 00_podinfo/08-kustomize/overlays/dev       # kustomization.yaml이 있는 폴더
  destination:
    server: https://kubernetes.default.svc
    namespace: lab-dev
  syncPolicy:
    automated:
      selfHeal: true
      prune: true
    syncOptions:
      - CreateNamespace=true
```
📄 `app-kustomize-prod.yaml`: 위를 복사해서 3군데만 바꾼다.
- `name: podinfo-prod`
- `path: 00_podinfo/08-kustomize/overlays/prod`
- `namespace: lab-prod`

```powershell
kubectl apply -f app-kustomize-dev.yaml -f app-kustomize-prod.yaml
kubectl get application -n argocd -w        # 둘 다 Synced, Healthy가 되면 Ctrl+C
kubectl get deploy -A -l app=podinfo
```
✅ `lab-dev`에 1개, `lab-prod`에 3개(이미지 6.7.0). 08에서 `kubectl apply -k`로 했던 것과 같은 결과를 **Argo CD가** 만들었다.

🔍 UI에서 `podinfo-dev` → **APP DETAILS → MANIFEST** 또는 리소스의 **LIVE MANIFEST**를 보면 ConfigMap 이름에 **해시가 붙어** 있다. Argo CD가 `kustomize build`를 실행했다는 증거다.

### 2-1. 실습: overlay를 바꾸고 push
`00_podinfo/08-kustomize/overlays/dev/kustomization.yaml`의 메시지를 바꾸고 commit → push → REFRESH

✅ dev만 바뀌고 prod는 그대로다. 08에서 본 **configMapGenerator 해시 → 자동 롤링 업데이트**가 GitOps에서도 그대로 동작한다.

---

## Step 3. Helm 차트를 Argo CD로

00_podinfo/09 Part A에서 `helm install`로 설치했던 podinfo 공식 차트를 이번에는 Argo CD로 설치한다.

📄 `app-helm.yaml`
```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: podinfo-helm
  namespace: argocd
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://stefanprodan.github.io/podinfo     # Git이 아니라 Helm 저장소
    chart: podinfo                                      # path 대신 chart
    targetRevision: 6.17.0                              # 차트 버전 (helm search repo --versions)
    helm:
      valuesObject:                                     # values.yaml 대신 여기에
        replicaCount: 2
        ui:
          message: "deployed by Argo CD + Helm"
          color: "#00695c"
  destination:
    server: https://kubernetes.default.svc
    namespace: lab-helm
  syncPolicy:
    automated:
      selfHeal: true
      prune: true
    syncOptions:
      - CreateNamespace=true
```
```powershell
kubectl apply -f app-helm.yaml
kubectl get application podinfo-helm -n argocd -w
kubectl get all -n lab-helm
helm list -n lab-helm
```
✅ 파드 2개가 떴는데 **`helm list`는 비어 있다.** 0의 설명대로 Argo CD는 `helm template`만 쓰기 때문이다.

### 3-1. 실습: 차트 설정 바꾸기
values를 바꾸는 방법은 `app-helm.yaml`을 고쳐서 apply하는 것이다. `replicaCount: 3`으로 바꾸고:
```powershell
kubectl apply -f app-helm.yaml
kubectl get pods -n lab-helm -w
```
❓ 그런데 이러면 `app-helm.yaml`의 변경은 **Git이 아니라 kubectl로** 들어갔다. GitOps답지 않다. Application 자체도 Git으로 관리할 수 없을까? → Step 4

---

## Step 4. App of Apps: Application도 Git으로 ⭐

**Application을 배포하는 Application**을 하나 만든다. 이 "root" Application이 `children/` 폴더를 보고 있다가, 그 안의 Application YAML들을 배포한다.
```
root (Application) ──watches──▶ apps/children/ (Git)
                                  ├── kustomize-dev.yaml  (Application) ──▶ lab-dev
                                  └── helm-podinfo.yaml   (Application) ──▶ lab-helm
```
이렇게 하면 **새 앱을 추가하는 것도 Git에 파일 하나 push**로 끝난다. `kubectl apply`는 root를 만들 때 **딱 한 번**만 한다.

### 4-1. 기존 Application 정리
Step 2, 3에서 만든 걸 지운다(finalizer가 있어서 앱도 같이 지워진다).
```powershell
kubectl delete -f app-kustomize-dev.yaml -f app-kustomize-prod.yaml -f app-helm.yaml
kubectl get application -n argocd
```

### 4-2. children 작성
```powershell
New-Item -ItemType Directory -Force apps\children
Copy-Item app-kustomize-dev.yaml apps\children\kustomize-dev.yaml
Copy-Item app-helm.yaml apps\children\helm-podinfo.yaml
```

### 4-3. root 작성
📄 `apps/root.yaml`
```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: root
  namespace: argocd
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://github.com/nahyunsama/hello_k8s.git
    targetRevision: main
    path: 04_gitops/04-kustomize-helm/apps/children    # Application YAML들이 있는 폴더
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd                                   # children은 Application이라 argocd에
  syncPolicy:
    automated:
      selfHeal: true
      prune: true
```

### 4-4. push → root 등록
```powershell
cd C:\Users\hamna\Documents\hello_k8s
git add 04_gitops/04-kustomize-helm
git commit -m "gitops: app of apps"
git push

kubectl apply -f 04_gitops/04-kustomize-helm/apps/root.yaml     # 이게 마지막 kubectl apply
kubectl get application -n argocd -w
```
✅ `root`가 Sync되면서 `podinfo-dev`, `podinfo-helm`이 **자동으로 생기고**, 그 둘이 각각 앱을 배포한다. UI에서 root를 열면 children Application이 트리로 보인다.

### 4-5. 실습: Git으로 앱 추가하기
prod도 추가해 보자.
```powershell
cd C:\Users\hamna\Documents\hello_k8s\04_gitops\04-kustomize-helm
Copy-Item app-kustomize-prod.yaml apps\children\kustomize-prod.yaml
cd C:\Users\hamna\Documents\hello_k8s
git add 04_gitops/04-kustomize-helm/apps
git commit -m "gitops: add prod"
git push
```
REFRESH(root) 후:
```powershell
kubectl get application -n argocd
kubectl get deploy -n lab-prod
```
✅ `kubectl apply` 없이 **push만으로** 새 앱이 생겼다.

### 4-6. 실습: Helm values도 Git으로
`apps/children/helm-podinfo.yaml`에서 `replicaCount: 4`로 바꾸고 push → REFRESH
```powershell
kubectl get pods -n lab-helm
```
✅ 3-1에서 걸렸던 "Application 변경을 kubectl로 했다" 문제가 해결됐다. **이제 클러스터에 대한 모든 변경이 Git 커밋으로 남는다.**

> 💡 Application을 여러 개 **자동 생성**하고 싶다면(예: 폴더마다 하나씩, 클러스터마다 하나씩) **ApplicationSet**을 쓴다. App of Apps의 다음 단계다.

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| Kustomize 앱이 `ComparisonError` | `path`에 kustomization.yaml이 없음, 또는 `../../base` 경로가 Git에 없음(push 안 함) |
| Helm 앱이 `chart not found` | `chart` 이름, `targetRevision` 버전 확인 (`helm search repo podinfo --versions`) |
| root는 Synced인데 children이 안 생김 | `path` 확인, children의 `metadata.namespace: argocd` 확인 |
| children을 Git에서 지웠는데 앱이 남음 | root에 `prune: true`, children에 finalizer가 있는지 확인 |
| `helm list`에 안 나옴 | 정상. Argo CD는 `helm template`만 쓴다 |

---

## 🧹 정리
```powershell
kubectl delete application root -n argocd      # finalizer 덕분에 children과 앱까지 전부 지워진다
kubectl get application -n argocd
kubectl get ns | Select-String lab-
# Argo CD까지 지우려면 01-install의 정리 참고
```

---

## ✅ 체크리스트
- [ ] 08-kustomize overlay(dev, prod)를 Application으로 배포
- [ ] overlay 변경 push → dev만 바뀌는 것 확인
- [ ] Helm 저장소의 차트를 Application으로 배포, `valuesObject`
- [ ] `helm list`에 안 나오는 이유 이해
- [ ] App of Apps: root 하나만 kubectl apply, 나머지는 push로
- [ ] push만으로 새 앱(prod) 추가
- [ ] Helm values 변경도 Git으로

## 🎉 04_gitops 완료!
루트 README의 전체 로드맵을 다 끝냈다면 축하합니다! 🎉
다음 도전 과제로는 Google **Online Boutique**(마이크로서비스 약 10개)를 Argo CD로 배포하고, 03_observability로 모니터링해 보는 것을 추천한다.
