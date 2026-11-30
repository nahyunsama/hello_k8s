# 03. 자동 Sync, Self-heal, Prune, 그리고 git revert

> 02에서는 SYNC 버튼을 직접 눌렀다. 이번에는 **Git에 push하면 자동으로** 배포되게 하고,
> 누군가 클러스터를 **손으로 바꾸면 Argo CD가 되돌리는** 것(self-heal)까지 해본다.
> 롤백도 `kubectl rollout undo`가 아니라 **`git revert`** 로 한다.

> ⚠️ 02-first-app의 `first-app` Application이 `Synced`, `Healthy` 상태여야 한다.

---

## 0. 개념

| 옵션 | 의미 |
|---|---|
| `automated` | Git이 바뀌면 **자동으로 Sync** |
| `automated.selfHeal` | 클러스터가 **손으로** 바뀌어도(drift) 자동으로 Git 상태로 **되돌린다** |
| `automated.prune` | Git에서 **지운** 리소스를 클러스터에서도 **지운다** |
| `syncOptions: CreateNamespace=true` | 대상 네임스페이스가 없으면 만든다 |

> 💡 `prune`은 기본으로 꺼져 있다. 실수로 Git에서 파일을 지우면 운영 리소스가 날아갈 수 있기 때문이다. 켤 때는 신중하게.

---

## Step 1. 실습 ① drift: 손으로 바꾸면? (자동 Sync 켜기 전)

```powershell
kubectl scale deploy podinfo -n gitops --replicas=5
kubectl get application first-app -n argocd
```
✅ 약간 뒤 `OutOfSync`. UI에서 Deployment의 DIFF를 보면 `replicas: 3`(Git) vs `5`(클러스터).

🔍 Argo CD는 **Git과 클러스터가 달라졌다는 걸 안다.** 이걸 **drift(표류)** 라고 한다. 아직은 알려주기만 한다.

---

## Step 2. 자동 Sync + self-heal + prune 켜기

`application.yaml`은 02-first-app 폴더에 있다. 이번 실습용으로 복사해서 고친다.
```powershell
cd C:\Users\hamna\Documents\hello_k8s\04_gitops\03-auto-sync
Copy-Item ..\02-first-app\application.yaml .
```
📄 `application.yaml`의 `spec:` 맨 아래에 추가:
```yaml
  syncPolicy:
    automated:
      selfHeal: true
      prune: true
    syncOptions:
      - CreateNamespace=true
```
```powershell
kubectl apply -f application.yaml
kubectl get deploy podinfo -n gitops -w
```
✅ 몇 초 안에 replicas가 **5 → 3**으로 돌아간다. Git이 정답이기 때문이다.

> 💡 Application 리소스 자체(`application.yaml`)는 아직 `kubectl apply`로 관리한다. 이것까지 Git으로 관리하는 방법은 04의 **App of Apps**에서 본다.

---

## Step 3. 실습 ② self-heal: 손으로 바꿔도 소용없다

**터미널 A**
```powershell
kubectl get deploy podinfo -n gitops -w
```
**터미널 B**
```powershell
kubectl scale deploy podinfo -n gitops --replicas=5
kubectl set env deploy/podinfo -n gitops PODINFO_UI_MESSAGE="hacked!"
```
✅ 짧게는 몇 초, 길게는 30초 정도 안에 **둘 다 원래대로** 돌아간다. UI의 **HISTORY AND ROLLBACK**이나 Application 이벤트에서 자동 Sync 기록을 볼 수 있다.

🔍 00_podinfo/01에서 `kubectl scale`, `set image`로 바꾼 건 그대로 남았다. GitOps에서는 **클러스터를 바꾸는 유일한 방법이 Git**이 된다. "누가 운영 서버에서 몰래 바꿨다" 같은 일이 생기지 않는다.

❓ 그런데 **진짜 장애 상황**이라 급하게 replicas를 늘려야 한다면? → Git에 커밋하고 push하는 게 정석이다. 정말 급하면 UI에서 잠깐 auto-sync를 끄고 손으로 바꾼 뒤, 나중에 Git에 반영하고 다시 켠다.

---

## Step 4. 실습 ③ push하면 자동 배포

`..\02-first-app\manifests\deployment.yaml`에서:
- 메시지 → `"deployed by Argo CD v3 (auto)"`
- `replicas: 3` → `replicas: 2`

```powershell
cd C:\Users\hamna\Documents\hello_k8s
git add 04_gitops
git commit -m "gitops: v3 auto sync"
git push
```
Argo CD UI에서 REFRESH (또는 최대 3분 대기)

✅ **SYNC 버튼 없이** 자동으로 반영된다. 파드가 2개가 되고 메시지가 v3로 바뀐다.
```powershell
kubectl get pods -n gitops
kubectl port-forward svc/podinfo 8080:80 -n gitops
```

---

## Step 5. 실습 ④ prune: Git에서 지우면?

### 5-1. 리소스 추가
📄 `..\02-first-app\manifests\configmap.yaml`
```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: extra-config
  namespace: gitops
data:
  hello: world
```
commit → push → REFRESH
```powershell
kubectl get cm -n gitops
```
✅ `extra-config`가 생겼다.

### 5-2. Git에서 삭제
```powershell
cd C:\Users\hamna\Documents\hello_k8s
git rm 04_gitops/02-first-app/manifests/configmap.yaml
git commit -m "gitops: remove extra config"
git push
```
REFRESH 후:
```powershell
kubectl get cm -n gitops
```
✅ `extra-config`가 **클러스터에서도 사라졌다.** `prune: true` 덕분이다.

### 5-3. ❓ Git에 없는 걸 클러스터에 직접 만들면?
```powershell
kubectl create configmap manual-config -n gitops --from-literal=a=b
```
30초쯤 기다린 뒤:
```powershell
kubectl get cm -n gitops
```
✅ **그대로 남아 있다.** prune은 **Argo CD가 관리하던(Git에 있었던)** 리소스만 지운다. Argo CD가 모르는 리소스는 건드리지 않는다. UI에서 Application 화면에도 안 보인다.
```powershell
kubectl delete cm manual-config -n gitops
```

---

## Step 6. 실습 ⑤ git revert로 롤백 ⭐

v3에서 문제가 생겼다고 하자. **v2로 되돌리기**:
```powershell
cd C:\Users\hamna\Documents\hello_k8s
git log --oneline -5
```
`gitops: v3 auto sync` 커밋의 해시를 찾아서:
```powershell
git revert <v3 커밋 해시>
git push
```
REFRESH 후:
```powershell
kubectl get pods -n gitops
kubectl get deploy podinfo -n gitops -o jsonpath='{.spec.template.spec.containers[0].env}'
```
✅ replicas 3, 메시지 v2로 돌아온다.

### 🔍 롤백 방식 비교
| | `kubectl rollout undo` (00_podinfo/01) | `helm rollback` (00_podinfo/09) | `git revert` (GitOps) |
|---|---|---|---|
| 기록 | ReplicaSet | Helm Release Secret | **Git 커밋** (누가, 언제, 왜) |
| 범위 | Deployment 하나 | 차트 전체 | 커밋에 포함된 모든 파일 |
| 파일과 클러스터 일치 | ❌ 어긋남 (경고 메시지) | 차트 기준 | ✅ 항상 일치 |
| 리뷰 | 불가 | 불가 | **Pull Request로 리뷰 가능** |

> 💡 Argo CD UI에도 **HISTORY AND ROLLBACK** 버튼이 있다. 하지만 auto-sync가 켜져 있으면 막혀 있다. 롤백해도 Git이 그대로면 다시 Git 상태로 돌아가기 때문이다. **GitOps에서 롤백은 Git에서** 한다.

---

## Step 7. Application을 지우면 앱은? (finalizer)

```powershell
kubectl delete application first-app -n argocd
kubectl get all -n gitops
```
❓ 결과는?

✅ **앱은 그대로 남아 있다.** Application만 지워지고, Argo CD가 만든 리소스는 "주인 없는" 상태로 남는다.

함께 지우고 싶다면 Application에 **finalizer**를 단다.
```yaml
metadata:
  name: first-app
  namespace: argocd
  finalizers:
    - resources-finalizer.argocd.argoproj.io    # Application을 지울 때 리소스도 같이 지운다
```
```powershell
kubectl apply -f application.yaml               # finalizer 추가해서 다시 등록 (기존 리소스를 다시 관리하게 된다)
kubectl get application first-app -n argocd -w  # Synced, Healthy 확인 후 Ctrl+C
kubectl delete application first-app -n argocd
kubectl get all -n gitops                       # 이번에는 지워진다
kubectl get ns gitops                           # 네임스페이스도 Git에 있었으므로 같이 지워진다
```
> 💡 apply할 때 `metadata.finalizers: ... prefer a domain-qualified finalizer name` 경고가 나올 수 있다. Argo CD 공식 문서에 나오는 이름 그대로라 무시해도 된다.

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| push했는데 자동 반영이 늦음 | 기본 확인 주기가 약 3분. REFRESH 버튼 |
| self-heal이 안 됨 | `selfHeal: true` 확인. Application을 다시 apply했는지 |
| Git에서 지웠는데 클러스터에 남음 | `prune: true`가 아님 |
| UI ROLLBACK 버튼이 비활성 | auto-sync 켜짐. `git revert`로 롤백 |
| Application을 지웠는데 앱이 남음 | finalizer 없음 (Step 7) |
| `git revert`에서 충돌 | 같은 줄을 나중 커밋이 또 바꿨음. 충돌을 해결하고 커밋 |

---

## ✅ 체크리스트
- [ ] 수동 모드에서 `kubectl scale` → OutOfSync(drift) 확인
- [ ] automated + selfHeal + prune 켜기 → 즉시 Git 상태로 복원
- [ ] 손으로 scale, set env → 자동으로 되돌아오는 것 확인
- [ ] push만으로 자동 배포
- [ ] Git에 추가 → 생성, Git에서 삭제 → prune으로 삭제
- [ ] Git에 없던 리소스는 prune이 안 건드리는 것 확인
- [ ] `git revert`로 롤백, 세 가지 롤백 방식 비교
- [ ] finalizer 유무에 따른 Application 삭제 동작 차이

## 다음 단계
➡️ [04-kustomize-helm](../04-kustomize-helm/guideline.md): Kustomize overlay와 Helm 차트도 Argo CD로
