# 02. 첫 Application: Git에 있는 YAML을 클러스터로

> 이 저장소(`hello_k8s`)의 폴더 하나를 Argo CD에 연결한다.
> 이번 실습부터 **`kubectl apply`는 Application을 만들 때 한 번만** 한다. 앱 YAML은 **git push로** 배포한다.

> ⚠️ 01-install(Argo CD)이 설치돼 있고, port-forward(https://localhost:8443)가 켜져 있어야 한다.

---

## 0. 개념

### Application 리소스
```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
spec:
  source:          # 어디서 가져올까 (Git 저장소, 브랜치, 경로)
  destination:     # 어디에 배포할까 (클러스터, 네임스페이스)
  syncPolicy:      # 언제 맞출까 (수동 / 자동)
```

### Argo CD의 두 가지 상태
| 상태 | 값 | 의미 |
|---|---|---|
| **Sync** | `Synced` / `OutOfSync` | Git과 클러스터가 **같은가** |
| **Health** | `Healthy` / `Progressing` / `Degraded` / `Missing` | 리소스가 **잘 돌아가는가** (Deployment가 Ready인지 등) |

둘은 별개다. "Git과 똑같이 배포됐지만(Synced) 파드가 계속 죽는다(Degraded)"도 가능하다.

---

## Step 1. 배포할 앱 YAML을 Git에 올리기

### 폴더 구조
```
04_gitops/
└── 02-first-app/
    ├── guideline.md
    ├── application.yaml        ← Step 3 (Argo CD에 등록할 것, kubectl로 apply)
    └── manifests/              ← Argo CD가 읽을 폴더 (git push로 배포)
        ├── namespace.yaml
        ├── deployment.yaml
        └── service.yaml
```
```powershell
cd C:\Users\hamna\Documents\hello_k8s\04_gitops\02-first-app
New-Item -ItemType Directory -Force manifests
Copy-Item ..\..\00_podinfo\01-basic-deploy\deployment.yaml manifests\
Copy-Item ..\..\00_podinfo\01-basic-deploy\service.yaml manifests\
```

### 네임스페이스와 메시지 바꾸기
다른 실습과 섞이지 않게 네임스페이스를 `gitops`로 바꾼다.

📄 `manifests/namespace.yaml`
```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: gitops
```
`manifests/deployment.yaml`과 `manifests/service.yaml`에서:
- `namespace: lab` → **`namespace: gitops`**

`manifests/deployment.yaml`에서:
- `PODINFO_UI_MESSAGE` 값 → **`"deployed by Argo CD v1"`**

### 커밋 & 푸시
```powershell
cd C:\Users\hamna\Documents\hello_k8s
git add 04_gitops/02-first-app/manifests
git commit -m "gitops: first app manifests"
git push
```
> 💡 GitHub 웹에서 `04_gitops/02-first-app/manifests` 폴더가 보이는지 확인하자. **Argo CD는 GitHub에 있는 것만 볼 수 있다.** 내 PC에만 있는 파일은 모른다.

---

## Step 2. (private 저장소라면) 접근 권한 주기

저장소가 **public**이면 이 Step은 건너뛴다. GitHub 저장소 페이지에 `Private` 표시가 있으면:

1. GitHub → Settings → Developer settings → **Personal access tokens → Fine-grained tokens** → Generate new token
   - Repository access: **Only select repositories** → `hello_k8s`
   - Permissions → Repository permissions → **Contents: Read-only**
2. Argo CD UI → **Settings → Repositories → + Connect Repo**
   - Connection method: **HTTPS**
   - Repository URL: `https://github.com/nahyunsama/hello_k8s.git`
   - Username: GitHub 사용자 이름, Password: 방금 만든 토큰
   - **Connect** → `Successful`

> ⚠️ 토큰은 비밀번호와 같다. 파일로 저장하거나 Git에 올리지 말자. **읽기 전용**, **이 저장소만** 권한을 주는 것도 중요하다.

---

## Step 3. Application 만들기

📄 `application.yaml`
```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: first-app
  namespace: argocd                  # Application은 argocd 네임스페이스에 만든다
spec:
  project: default
  source:
    repoURL: https://github.com/nahyunsama/hello_k8s.git
    targetRevision: main             # 브랜치 (또는 태그, 커밋 해시)
    path: 04_gitops/02-first-app/manifests
  destination:
    server: https://kubernetes.default.svc     # 이 클러스터
    namespace: gitops
```
> 💡 `syncPolicy`가 없다 = **수동 Sync**. 03에서 자동으로 바꾼다.

```powershell
cd C:\Users\hamna\Documents\hello_k8s\04_gitops\02-first-app
kubectl apply -f application.yaml
kubectl get application -n argocd
```
✅ 예상 결과
```
NAME        SYNC STATUS   HEALTH STATUS
first-app   OutOfSync     Missing
```
🔍 **OutOfSync + Missing**: Git에는 있는데 클러스터에는 아직 없다. Argo CD는 차이를 **알기만** 하고 아직 아무것도 하지 않았다.
```powershell
kubectl get ns gitops            # 아직 없다
```

---

## Step 4. UI에서 보고 Sync하기

https://localhost:8443 → **first-app** 클릭

### 4-1. 리소스 트리
Namespace, Deployment, Service가 **노란색(OutOfSync)** 으로 보인다. 각 리소스를 클릭하면 **DIFF** 탭에서 Git과 클러스터의 차이를 볼 수 있다.

### 4-2. Sync
위쪽 **SYNC** 버튼 → 옵션 확인 → **SYNCHRONIZE**

✅ 리소스 트리가 자라난다.
```
Application
 ├─ Namespace gitops
 ├─ Service podinfo
 │    └─ EndpointSlice
 └─ Deployment podinfo
      └─ ReplicaSet podinfo-xxxxx
           ├─ Pod ...
           ├─ Pod ...
           └─ Pod ...
```
🔍 내가 Git에 올린 건 3개(Namespace, Deployment, Service)인데, 트리에는 ReplicaSet, Pod, EndpointSlice까지 보인다. 01에서 배운 **"Deployment → ReplicaSet → Pod"** 관계가 그림으로 나온다.

```powershell
kubectl get application first-app -n argocd
kubectl get all -n gitops
```
✅ `Synced`, `Healthy`

### 4-3. 앱 접속
```powershell
kubectl port-forward svc/podinfo 8080:80 -n gitops
```
http://localhost:8080 → "deployed by Argo CD v1"

---

## Step 5. Git을 바꾸면?

`manifests/deployment.yaml`의 메시지를 `"deployed by Argo CD v2"`로 바꾸고:
```powershell
cd C:\Users\hamna\Documents\hello_k8s
git add 04_gitops/02-first-app/manifests
git commit -m "gitops: v2 message"
git push
```
Argo CD UI에서 **REFRESH** 버튼을 누르자.

✅ `OutOfSync`로 바뀐다. Deployment를 클릭해서 **DIFF** 탭을 보면 메시지가 바뀐 부분이 보인다.

🔍 수동 Sync 모드라서 **알기만 하고 배포는 안 한다.** SYNC 버튼을 눌러야 반영된다. 눌러서 브라우저로 v2를 확인하자.

> 💡 REFRESH를 안 눌러도 Argo CD는 **약 3분마다** Git을 확인한다. 바로 보고 싶을 때 누른다.

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| `repository not found` / `authentication required` | private 저장소 → Step 2. 또는 URL 오타 |
| `app path does not exist` | `path` 오타, 또는 **아직 push 안 함** (GitHub 웹에서 확인) |
| Sync 실패: `namespaces "gitops" not found` | `manifests/namespace.yaml`이 없음. 또는 UI SYNC 대화상자에서 **AUTO-CREATE NAMESPACE** 체크 |
| push했는데 OutOfSync가 안 됨 | REFRESH 클릭. `targetRevision` 브랜치 이름 확인 (`main`인지) |
| Synced인데 Degraded | 배포는 됐지만 파드가 안 뜸. 리소스 트리에서 Pod 클릭 → Events, Logs |

---

## ✅ 체크리스트
- [ ] manifests 작성(namespace: gitops) → commit → push → GitHub에서 확인
- [ ] (private이면) 읽기 전용 토큰으로 저장소 연결
- [ ] Application 작성 → `OutOfSync` + `Missing` 확인
- [ ] UI에서 DIFF 보기 → SYNC → `Synced` + `Healthy`
- [ ] 리소스 트리에서 Deployment → ReplicaSet → Pod 관계 확인
- [ ] Git 변경 → REFRESH → OutOfSync → SYNC → 반영

## 다음 단계
➡️ [03-auto-sync](../03-auto-sync/guideline.md): SYNC 버튼 없이 자동으로, 그리고 손으로 바꾼 것 되돌리기
