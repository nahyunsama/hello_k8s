# 01. Argo CD 설치하기

> Argo CD를 Helm으로 설치하고 웹 UI에 들어가 본다.

---

## 0. 개념

### Argo CD 구성 요소
| 구성 요소 | 역할 |
|---|---|
| **argocd-server** | 웹 UI와 API |
| **argocd-repo-server** | Git 저장소를 가져와서 **최종 YAML을 만든다** (일반 YAML, Kustomize, Helm 모두) |
| **argocd-application-controller** | Git(원하는 상태)과 클러스터(실제 상태)를 **계속 비교하고 맞춘다** |
| argocd-redis | 캐시 |
| argocd-applicationset-controller | Application을 템플릿으로 여러 개 찍어낸다 (고급) |
| argocd-dex-server | GitHub, Google 로그인 같은 SSO (이번에는 끈다) |

🔍 **application-controller**가 하는 일은 K8s의 Deployment 컨트롤러와 같은 원리다. "원하는 상태 ↔ 실제 상태"를 비교해서 맞춘다. 원하는 상태가 **Git에 있다**는 점만 다르다.

### 새로 생기는 리소스 종류 (CRD)
| CRD | 의미 |
|---|---|
| **Application** | "이 Git 저장소의 이 경로를 → 이 클러스터의 이 네임스페이스에 배포해" |
| AppProject | Application들을 묶고 권한을 제한하는 단위 (기본: `default`) |
| ApplicationSet | Application을 여러 개 자동 생성 |

---

## Step 1. 설치

```powershell
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update
helm search repo argo/argo-cd

helm install argocd argo/argo-cd -n argocd --create-namespace `
  --set dex.enabled=false `
  --wait --timeout 15m
```
| 옵션 | 이유 |
|---|---|
| `--set dex.enabled=false` | SSO를 안 쓰니 끈다. 켜두면 설치 초반에 `server.secretkey is missing`으로 몇 번 재시작한다(곧 복구되긴 한다) |
| `--timeout 15m` | 처음 설치할 때 이미지(`quay.io/argoproj/argocd`)를 받는 데 **10분 가까이** 걸릴 수 있다 |

```powershell
kubectl get pods -n argocd
```
✅ 예상 결과
```
argocd-application-controller-0                    1/1   Running
argocd-applicationset-controller-xxxxx             1/1   Running
argocd-notifications-controller-xxxxx              1/1   Running
argocd-redis-xxxxx                                 1/1   Running
argocd-redis-secret-init-xxxxx                     0/1   Completed   ← 초기화용 Job, 정상
argocd-repo-server-xxxxx                           1/1   Running
argocd-server-xxxxx                                1/1   Running
```
> 💡 설치가 오래 걸리면 다른 터미널에서 `kubectl get pods -n argocd -w`로 진행 상황을 보자. `ImagePullBackOff`가 잠깐 보여도 계속 재시도하다가 받아진다.

```powershell
kubectl get crd | Select-String argoproj
```

---

## Step 2. UI 접속

### 2-1. 초기 비밀번호
```powershell
$pw = kubectl get secret argocd-initial-admin-secret -n argocd -o jsonpath='{.data.password}'
[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($pw))
```

### 2-2. port-forward (새 터미널, 켜둔 채로)
```powershell
kubectl port-forward svc/argocd-server 8443:443 -n argocd
```
https://localhost:8443 접속
- 인증서 경고가 나온다(자체 서명 인증서). **고급 → 계속 진행**
- 사용자 `admin`, 비밀번호는 2-1에서 확인한 값

> 💡 8080 대신 8443을 쓰는 이유: 00_podinfo 실습에서 8080을 port-forward에 많이 썼다. 겹치지 않게 다른 포트를 쓰자.

### 2-3. 비밀번호 바꾸기 (선택)
UI 왼쪽 메뉴 **User Info → Update Password**. 바꾼 뒤에는 초기 비밀번호 Secret을 지워도 된다.
```powershell
kubectl delete secret argocd-initial-admin-secret -n argocd
```

---

## Step 3. UI 둘러보기

| 메뉴 | 볼 것 |
|---|---|
| **Applications** | 아직 비어 있다. 02에서 첫 Application을 만든다 |
| **Settings → Repositories** | 연결된 Git 저장소 (비어 있음) |
| **Settings → Clusters** | `in-cluster` (https://kubernetes.default.svc) = Argo CD가 설치된 이 클러스터 |
| **Settings → Projects** | `default` 프로젝트 |

🔍 **Settings → Clusters**에 클러스터가 하나 있다. Argo CD는 **다른 클러스터에도** 배포할 수 있다. 실무에서는 Argo CD 하나로 dev, stage, prod 클러스터를 모두 관리하기도 한다.

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| `helm install`이 timeout | 이미지 다운로드가 느림. `kubectl get pods -n argocd -w`로 확인하고 기다린 뒤 `helm status argocd -n argocd` |
| `argocd-dex-server` CrashLoopBackOff | dex를 켜고 설치함. 잠시 뒤 복구되거나 `--set dex.enabled=false`로 upgrade |
| 로그인 실패 | 비밀번호 앞뒤 공백 확인. Secret을 이미 지웠다면 Helm으로 재설치하거나 `argocd-secret` 초기화 필요 |
| port-forward가 `address already in use` | 그 포트를 다른 프로세스가 사용 중. 다른 포트를 쓰거나 00_podinfo/05의 트러블슈팅 참고 |

---

## 🧹 정리
02~04에서 계속 쓴다. 전부 끝난 뒤:
```powershell
helm uninstall argocd -n argocd
kubectl delete ns argocd
kubectl get crd -o name | Select-String argoproj.io | ForEach-Object { kubectl delete $_ }
```

---

## ✅ 체크리스트
- [ ] Helm으로 Argo CD 설치 (`dex.enabled=false`)
- [ ] 구성 요소별 역할 이해 (repo-server, application-controller)
- [ ] 초기 비밀번호로 UI 로그인
- [ ] Settings에서 Repositories, Clusters, Projects 둘러보기

## 다음 단계
➡️ [02-first-app](../02-first-app/guideline.md): 이 저장소를 Argo CD에 연결하기
