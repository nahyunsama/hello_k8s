# 05. Sealed Secrets: Secret도 Git으로

> 01~04에서 "**Git에 있는 YAML이 정답**"이라는 GitOps를 해봤다. 그런데 **Secret**은 어떻게 할까?
> 00_podinfo/04에서 확인했듯이 Secret은 base64일 뿐이라 **Git에 올리면 비밀번호를 공개하는 것**과 같다.
> 그렇다고 Secret만 `kubectl create secret`으로 손으로 만들면 "클러스터의 모든 상태가 Git에 있다"는 GitOps의 장점이 깨진다.
>
> 이번에는 **Secret을 암호화해서 Git에 올리고, 클러스터 안에서만 풀리게** 하는 **Sealed Secrets**를 써본다.
> 마지막의 [📚 참고: Secret을 관리하는 다른 방법들](#-참고-secret을-관리하는-다른-방법들)에서 SOPS, External Secrets + Vault, etcd 암호화 같은 다른 방법과 **베어메탈 환경에서 무엇을 고르는지**도 정리했다.

> ⚠️ 01-install(Argo CD)이 설치돼 있어야 한다.

---

## 0. 개념

### 문제: Secret을 Git에 어떻게 넣지?
| 방법 | 문제 |
|---|---|
| Secret YAML을 그대로 커밋 | base64라서 누구나 디코딩할 수 있다 ❌ |
| Secret YAML을 `.gitignore`에 넣기 | Git에 없으니 Argo CD가 배포할 수 없다. 클러스터를 다시 만들면 손으로 다시 넣어야 한다 |
| `kubectl create secret`으로 손으로 넣기 | 위와 같다. 기록이 안 남는다 |
| **암호화해서 커밋** | ✅ 이번 실습 |

### Sealed Secrets 동작 방식
```
[내 PC]                                        [클러스터]
Secret(평문) ──kubeseal + 공개키──▶ SealedSecret ──git push──▶ Argo CD가 apply
                                    (암호문)                        │
                                                                    ▼
                                              sealed-secrets-controller (개인키 보유)
                                                                    │ 복호화
                                                                    ▼
                                                          Secret (일반 k8s Secret)
                                                                    │
                                                                    ▼
                                                           파드가 평소처럼 사용
```
| 구성 요소 | 역할 |
|---|---|
| **sealed-secrets-controller** | 클러스터 안에서 동작. **개인키**를 가지고 SealedSecret을 풀어 Secret을 만든다 |
| **kubeseal** (CLI) | 내 PC에서 **공개키**로 Secret을 암호화해 SealedSecret으로 만든다 |
| **SealedSecret** (CRD) | 암호화된 Secret. **Git에 올려도 안전하다** |

🔍 **공개키 암호화**라서 공개키를 가진 사람은 누구나 **암호화(봉인)** 할 수 있지만, **복호화**는 개인키를 가진 컨트롤러만 할 수 있다. 우체통과 같다. 누구나 편지를 넣을 수 있지만 열쇠는 집배원만 가지고 있다.

### ⚠️ 이게 지켜주는 것과 못 지켜주는 것
| 지켜준다 ✅ | 못 지켜준다 ❌ |
|---|---|
| Git 저장소(GitHub)에서 비밀번호가 보이는 것 | 클러스터 안에서 `kubectl get secret`할 수 있는 사람 |
| | etcd에 저장된 Secret (여전히 base64) → [참고 6](#6-etcd-저장-시-암호화-encryption-at-rest) |

즉 Sealed Secrets는 **"Git에 넣는 문제"** 만 해결한다. 클러스터 안의 보안은 RBAC과 etcd 암호화의 몫이다.

---

## Step 1. 준비

### 폴더 구조
```
04_gitops/
└── 05-sealed-secrets/
    ├── guideline.md
    ├── .gitignore                  ← Step 1 (평문 파일, 키 백업이 커밋되지 않게)
    ├── pub-cert.pem                ← Step 3 (공개키, 커밋해도 된다)
    ├── app.yaml                    ← Step 5 (Argo CD Application)
    └── manifests/                  ← Argo CD가 보는 폴더
        ├── db-sealedsecret.yaml    ← Step 4
        └── secret-reader.yaml      ← Step 5
```
```bash
cd ~/program/hello_k8s/04_gitops/05-sealed-secrets
mkdir -p manifests
```

### 안전장치: `.gitignore` 먼저
실습 중에 평문 Secret 파일이나 개인키 백업을 실수로 커밋하지 않도록 **먼저** 막아둔다.

📄 `.gitignore`
```gitignore
# 평문 Secret (암호화 전)
*.plain.yaml
# 컨트롤러 개인키 백업 (Step 7) - 절대 Git에 올리면 안 된다
*key-backup*.yaml
```
> 💡 이번 실습에서는 평문을 파일로 만들지 않고 **파이프로 바로** kubeseal에 넘긴다. `.gitignore`는 혹시 모를 실수를 막는 보험이다.

---

## Step 2. 컨트롤러 설치

```bash
helm repo add sealed-secrets https://bitnami-labs.github.io/sealed-secrets
helm repo update

helm install sealed-secrets sealed-secrets/sealed-secrets -n kube-system \
  --set-string fullnameOverride=sealed-secrets-controller \
  --wait
```
| 옵션 | 이유 |
|---|---|
| `-n kube-system` | kubeseal CLI가 **기본으로 찾는** 네임스페이스 |
| `fullnameOverride=sealed-secrets-controller` | kubeseal CLI가 **기본으로 찾는** 이름. 이렇게 하면 kubeseal에 `--controller-name`, `--controller-namespace`를 매번 안 붙여도 된다 |

```bash
kubectl get pods -n kube-system -l app.kubernetes.io/name=sealed-secrets
kubectl get crd | grep sealedsecrets
```
✅ 컨트롤러 파드 `1/1 Running`, CRD `sealedsecrets.bitnami.com`이 보인다.

🔍 컨트롤러가 처음 뜨면서 **키 쌍을 만들어** Secret으로 저장해 둔다.
```bash
kubectl get secret -n kube-system -l sealedsecrets.bitnami.com/sealed-secrets-key
```
✅ `sealed-secrets-keyxxxxx` 같은 이름의 `kubernetes.io/tls` Secret이 하나 있다. **이게 개인키다.** 이게 사라지면 Git에 있는 SealedSecret을 아무도 풀 수 없다. (→ Step 7)

> 💡 컨트롤러도 Argo CD로 설치할 수 있다. 04의 App of Apps `children/`에 Helm Application으로 넣으면 된다. 이번에는 흐름에 집중하기 위해 Helm으로 직접 설치한다.

---

## Step 3. kubeseal CLI 설치, 공개키 받기

### 3-1. kubeseal 설치
```bash
KUBESEAL_VERSION=$(curl -s https://api.github.com/repos/bitnami-labs/sealed-secrets/tags | jq -r '.[0].name' | cut -c 2-)
echo $KUBESEAL_VERSION
curl -OL "https://github.com/bitnami-labs/sealed-secrets/releases/download/v${KUBESEAL_VERSION}/kubeseal-${KUBESEAL_VERSION}-linux-amd64.tar.gz"
tar -xvzf kubeseal-${KUBESEAL_VERSION}-linux-amd64.tar.gz kubeseal
sudo install -m 755 kubeseal /usr/local/bin/kubeseal
rm kubeseal kubeseal-${KUBESEAL_VERSION}-linux-amd64.tar.gz

kubeseal --version
```
> 💡 `jq`가 없으면 https://github.com/bitnami-labs/sealed-secrets/releases 에서 최신 버전 숫자를 보고 `KUBESEAL_VERSION=0.xx.x`처럼 직접 넣는다. 컨트롤러 버전과 크게 차이 나지 않게 맞추자.

### 3-2. 공개키(인증서) 받기
```bash
kubeseal --fetch-cert > pub-cert.pem
head -3 pub-cert.pem
```
✅ `-----BEGIN CERTIFICATE-----`로 시작한다.

🔍 이 파일은 **공개키**라서 커밋해도 된다. 이 파일이 있으면 **클러스터에 접속하지 않고도** 암호화할 수 있다. 실무에서는 개발자에게 클러스터 권한 없이 이 파일만 주고 "SealedSecret을 만들어서 PR 올려라"고 한다.

---

## Step 4. Secret을 봉인(seal)하기 ⭐

### 4-1. 평문 Secret → SealedSecret
00_podinfo/04에서 배운 `--dry-run=client -o yaml`로 Secret YAML을 **만들기만** 하고, 그걸 파일로 저장하지 않고 **바로 kubeseal에 넘긴다.**
```bash
kubectl create secret generic db-secret -n lab-sealed \
  --from-literal=password='p@ssw0rd-v1' \
  --dry-run=client -o yaml \
| kubeseal --cert pub-cert.pem --format yaml > manifests/db-sealedsecret.yaml

cat manifests/db-sealedsecret.yaml
```
✅ 예상 결과
```yaml
apiVersion: bitnami.com/v1alpha1
kind: SealedSecret
metadata:
  name: db-secret
  namespace: lab-sealed
spec:
  encryptedData:
    password: AgBy3i4OJSWK+PiTySYZZA1rO43cGDEq... (아주 긴 문자열)
  template:
    metadata:
      name: db-secret
      namespace: lab-sealed
```
| 필드 | 의미 |
|---|---|
| `encryptedData` | **암호화된** 값. base64처럼 보이지만 디코딩해도 의미 없는 바이트만 나온다 |
| `template` | 컨트롤러가 풀어서 만들 **Secret의 모양** (이름, 네임스페이스, 라벨, type 등) |

### 4-2. 실습: 정말 못 푸는지 확인
```bash
grep 'password:' manifests/db-sealedsecret.yaml | awk '{print $2}' | base64 -d 2>/dev/null | head -c 100; echo
```
✅ 알아볼 수 없는 바이트만 나온다. 00_podinfo/04에서 `base64 -d` 한 번으로 비밀번호가 나왔던 것과 비교해 보자.

### 4-3. 같은 값을 다시 봉인하면?
```bash
kubectl create secret generic db-secret -n lab-sealed --from-literal=password='p@ssw0rd-v1' --dry-run=client -o yaml \
| kubeseal --cert pub-cert.pem --format yaml | grep 'password:'
grep 'password:' manifests/db-sealedsecret.yaml
```
✅ **같은 비밀번호인데 암호문이 매번 다르다.** 암호화할 때마다 무작위 값(세션 키)을 쓰기 때문이다. 그래서 암호문을 비교해서 "이 두 비밀번호가 같다"는 것도 알아낼 수 없다.

> ⚠️ 이 실습은 가짜 비밀번호라 상관없지만, 실무에서는 `--from-literal`로 치면 **셸 히스토리(`~/.bash_history`)에 평문이 남는다.** `--from-file`이나 `read -s`로 변수에 받아 쓰는 습관을 들이자.
> ```bash
> read -s -p "password: " PW; echo
> kubectl create secret generic db-secret -n lab-sealed --from-literal=password="$PW" --dry-run=client -o yaml | kubeseal ...
> unset PW
> ```

---

## Step 5. Argo CD로 배포

### 5-1. Secret을 쓰는 앱
비밀번호를 환경 변수로 받아서 30초마다 출력하는 간단한 파드다. (확인용이라 일부러 로그에 비밀번호를 찍는다. 실제 앱에서는 절대 하면 안 된다.)

📄 `manifests/secret-reader.yaml`
```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: secret-reader
  namespace: lab-sealed
spec:
  replicas: 1
  selector:
    matchLabels:
      app: secret-reader
  template:
    metadata:
      labels:
        app: secret-reader
    spec:
      containers:
        - name: reader
          image: busybox:1.36
          command: ["sh", "-c", "while true; do echo \"DB_PASSWORD=$DB_PASSWORD\"; sleep 30; done"]
          env:
            - name: DB_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: db-secret          # SealedSecret이 만들어 줄 Secret 이름
                  key: password
```

### 5-2. Application
📄 `app.yaml`
```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: sealed-demo
  namespace: argocd
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: https://github.com/nahyunsama/hello_k8s.git
    targetRevision: main
    path: 04_gitops/05-sealed-secrets/manifests
  destination:
    server: https://kubernetes.default.svc
    namespace: lab-sealed
  syncPolicy:
    automated:
      selfHeal: true
      prune: true
    syncOptions:
      - CreateNamespace=true
```

### 5-3. 커밋 전에 한 번 더 확인
```bash
cd ~/program/hello_k8s
git status --short 04_gitops/05-sealed-secrets
grep -rn "p@ssw0rd" 04_gitops/05-sealed-secrets/manifests && echo "⚠️ 평문이 있다!" || echo "✅ 평문 없음"
```
> ⚠️ `guideline.md`에는 실습용 비밀번호가 적혀 있으니 `manifests/`만 검사한다.

### 5-4. push → 등록
```bash
git add 04_gitops/05-sealed-secrets
git commit -m "gitops: sealed secrets"
git push

kubectl apply -f 04_gitops/05-sealed-secrets/app.yaml
kubectl get application sealed-demo -n argocd -w        # Synced, Healthy가 되면 Ctrl+C
```

### 5-5. 확인
```bash
kubectl get sealedsecret,secret -n lab-sealed
kubectl get secret db-secret -n lab-sealed -o jsonpath='{.data.password}' | base64 -d; echo
kubectl logs deploy/secret-reader -n lab-sealed
```
✅ `db-secret` Secret이 **자동으로 생겼고**, 파드 로그에 `DB_PASSWORD=p@ssw0rd-v1`이 나온다.

🔍 Git에는 **암호문만** 있는데 클러스터에는 **평문 Secret**이 생겼다. 컨트롤러가 개인키로 풀어서 만든 것이다. Argo CD UI에서 `sealed-demo`를 열면 **SealedSecret 아래에 Secret이 자식으로** 붙어 있다. Secret의 `ownerReferences`가 SealedSecret을 가리키기 때문이다.
```bash
kubectl get secret db-secret -n lab-sealed -o jsonpath='{.metadata.ownerReferences[0].kind}'; echo
```

---

## Step 6. 실습: 이것저것 해보기 ⭐

### 6-1. 다른 이름, 다른 네임스페이스로 쓸 수 있을까?
누군가 Git에서 SealedSecret을 복사해서 **자기 네임스페이스에** 넣으면 비밀번호를 빼낼 수 있을까?
```bash
cd ~/program/hello_k8s/04_gitops/05-sealed-secrets
kubectl create ns lab-thief
sed 's/namespace: lab-sealed/namespace: lab-thief/' manifests/db-sealedsecret.yaml | kubectl apply -f -
kubectl get secret -n lab-thief
kubectl describe sealedsecret db-secret -n lab-thief | tail -5
```
✅ Secret이 **안 생긴다.** 이벤트에 `no key could decrypt secret` 같은 에러가 보인다.

🔍 기본 모드(**strict**)에서는 **이름 + 네임스페이스**가 암호화에 함께 묶인다. 그래서 다른 곳으로 옮기면 풀리지 않는다.
| scope (`kubeseal --scope`) | 풀리는 조건 |
|---|---|
| `strict` (기본) | 이름과 네임스페이스가 **둘 다** 같아야 한다 |
| `namespace-wide` | 같은 네임스페이스면 이름은 바꿔도 된다 |
| `cluster-wide` | 어디서든 풀린다 (편하지만 위험) |

```bash
kubectl delete ns lab-thief
```

### 6-2. 비밀번호 바꾸기 (rotation)
```bash
kubectl create secret generic db-secret -n lab-sealed \
  --from-literal=password='p@ssw0rd-v2' \
  --dry-run=client -o yaml \
| kubeseal --cert pub-cert.pem --format yaml > manifests/db-sealedsecret.yaml

cd ~/program/hello_k8s
git add 04_gitops/05-sealed-secrets/manifests
git commit -m "gitops: rotate db password"
git push
```
Argo CD에서 REFRESH 후:
```bash
kubectl get secret db-secret -n lab-sealed -o jsonpath='{.data.password}' | base64 -d; echo
kubectl logs deploy/secret-reader -n lab-sealed --tail=2
```
❓ Secret은 `p@ssw0rd-v2`로 바뀌었는데 파드 로그는 **여전히 v1**이다. 왜일까?

🔍 01_multi-tier/02-backend에서 본 것과 같다. **환경 변수는 파드가 시작될 때 한 번만** 읽는다. Secret이 바뀌어도 이미 떠 있는 파드는 모른다.
```bash
kubectl rollout restart deploy/secret-reader -n lab-sealed
kubectl logs deploy/secret-reader -n lab-sealed --tail=1
```
✅ 재시작하면 v2가 나온다.

> 💡 그런데 `rollout restart`는 kubectl로 한 **수동 작업**이다. GitOps답게 하려면:
> - **Reloader**(stakater/Reloader) 같은 도구로 "Secret이 바뀌면 이 Deployment를 자동 재시작"하게 하거나
> - Kustomize의 `secretGenerator`처럼 **이름에 해시를 붙여서** 바뀔 때마다 Deployment가 새로 롤아웃되게 한다 (04의 configMapGenerator와 같은 원리).

> 💡 키가 여러 개인 Secret에서 **하나만** 바꾸려면 `kubeseal --merge-into manifests/db-sealedsecret.yaml`을 쓴다. 전체를 다시 만들 필요가 없다.

### 6-3. 만들어진 Secret을 손으로 고치면?
```bash
kubectl patch secret db-secret -n lab-sealed -p '{"stringData":{"password":"hacked"}}'
kubectl get secret db-secret -n lab-sealed -o jsonpath='{.data.password}' | base64 -d; echo
```
🔍 결과를 보자. Argo CD는 **SealedSecret**만 관리하고, Secret은 컨트롤러가 만든 자식이라 Argo CD가 직접 되돌리지 않는다. 컨트롤러가 다시 맞추는 시점은 버전과 설정에 따라 다르다. 확실하게 되돌리려면 SealedSecret을 다시 적용시키면 된다.
```bash
kubectl delete secret db-secret -n lab-sealed
kubectl get secret db-secret -n lab-sealed -w        # 컨트롤러가 다시 만드는지 관찰. 안 생기면 Ctrl+C 후 아래
kubectl annotate sealedsecret db-secret -n lab-sealed reseal="$(date +%s)" --overwrite
```
✅ 정답은 항상 **Git에 있는 SealedSecret**이다. 클러스터의 Secret은 거기서 만들어지는 결과물일 뿐이다.

---

## Step 7. ⚠️ 개인키 백업 (가장 중요)

Sealed Secrets의 **가장 큰 함정**은 이거다.

> 클러스터를 지우고 새로 만들면 → 컨트롤러가 **새 키**를 만든다 → Git에 있는 SealedSecret은 **옛날 공개키**로 암호화돼 있다 → **아무것도 풀 수 없다.**

minikube로 실습하다 보면 `minikube delete`를 자주 하니 꼭 기억하자.

### 7-1. 백업
```bash
cd ~/program/hello_k8s/04_gitops/05-sealed-secrets
kubectl get secret -n kube-system -l sealedsecrets.bitnami.com/sealed-secrets-key -o yaml > sealed-secrets-key-backup.yaml
git status --short .
```
✅ `sealed-secrets-key-backup.yaml`이 `git status`에 **안 나온다.** Step 1의 `.gitignore`가 막아줬다.

> ⚠️ 이 파일은 **모든 SealedSecret을 풀 수 있는 마스터 키**다. Git, 슬랙, 메일에 절대 올리지 말고 비밀번호 관리자나 오프라인 저장소에 따로 보관한다. 실습이 끝나면 지워도 된다.

### 7-2. 복원 방법 (새 클러스터에서)
```bash
kubectl apply -f sealed-secrets-key-backup.yaml                       # 컨트롤러 설치 전이나 후에
kubectl delete pod -n kube-system -l app.kubernetes.io/name=sealed-secrets   # 컨트롤러가 키를 다시 읽도록
```
이러면 새 클러스터에서도 Git의 SealedSecret이 그대로 풀린다.

### 7-3. 키 갱신 (key renewal)
- 컨트롤러는 기본적으로 **30일마다 새 키를 추가**한다. **옛 키는 지우지 않는다.** 그래서 예전에 봉인한 SealedSecret도 계속 풀린다.
- 새로 봉인할 때는 최신 키가 쓰인다. 그래서 `pub-cert.pem`을 가끔 다시 받아야 하고, **키 백업도 주기적으로** 해야 한다.
- 키 갱신은 **비밀번호 교체가 아니다.** 비밀번호가 유출됐다면 키가 아니라 **비밀번호 자체를** 바꾸고 다시 봉인해야 한다.

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| `kubeseal: cannot fetch certificate` | 컨트롤러 이름이나 네임스페이스가 기본값과 다름 → `--controller-name`, `--controller-namespace`를 지정하거나 `--cert pub-cert.pem` 사용 |
| SealedSecret은 있는데 Secret이 안 생김 | `kubectl describe sealedsecret`의 이벤트 확인. `no key could decrypt` → 이름이나 네임스페이스가 봉인할 때와 다름(6-1), 또는 클러스터를 새로 만들어 키가 바뀜(Step 7) |
| `minikube delete` 후 아무것도 안 풀림 | 키가 새로 만들어졌다. 백업 키를 복원하거나 모든 Secret을 다시 봉인 |
| 같은 이름의 Secret이 이미 있어서 실패 | 손으로 만든 Secret이 있으면 컨트롤러가 덮어쓰지 않는다. 기존 Secret을 지운다 |
| Secret이 바뀌었는데 앱은 옛날 값 | 정상. 파드 재시작 필요(6-2) |
| 컨트롤러 파드가 `ImagePullBackOff` | `kubectl describe pod`로 이미지 주소 확인. 프로젝트 README의 최신 설치 방법과 차트 버전 확인 |
| 파드가 `CreateContainerConfigError` | Secret이 아직 안 생겼거나 이름, key가 다르다. `secretKeyRef`의 `name`, `key` 확인 |

---

## 🧹 정리
```bash
kubectl delete application sealed-demo -n argocd     # finalizer 덕분에 lab-sealed의 리소스도 지워진다
kubectl delete ns lab-sealed --ignore-not-found
rm -f ~/program/hello_k8s/04_gitops/05-sealed-secrets/sealed-secrets-key-backup.yaml

# 컨트롤러까지 지우려면 (⚠️ 키도 같이 사라질 수 있다. 다시 쓸 거면 Step 7 백업 먼저)
helm uninstall sealed-secrets -n kube-system
```

---

## ✅ 체크리스트
- [ ] Sealed Secrets가 지켜주는 것(Git)과 못 지켜주는 것(클러스터 안, etcd) 구분
- [ ] 컨트롤러 설치, 개인키 Secret 확인
- [ ] kubeseal 설치, 공개키(`pub-cert.pem`) 받기
- [ ] 평문 파일 없이 파이프로 SealedSecret 만들기, `base64 -d`로 못 푸는 것 확인
- [ ] Argo CD로 배포 → Secret이 자동 생성되는 것 확인
- [ ] 다른 네임스페이스로 복사하면 안 풀리는 것 확인 (strict scope)
- [ ] 비밀번호 교체 → push → 파드 재시작
- [ ] 개인키 백업, `.gitignore`로 커밋 막기

---

## 📚 참고: Secret을 관리하는 다른 방법들

Sealed Secrets는 여러 방법 중 하나다. 상황에 따라 아래 방법들도 많이 쓴다.

### 한눈에 비교
| # | 방법 | 비밀 값이 있는 곳 | Git에 올라가는 것 | 추가로 운영할 것 | 어울리는 상황 |
|---|---|---|---|---|---|
| 1 | `kubectl create secret` | 내 머리, 내 PC | 없음 | 없음 | 혼자 하는 학습, 임시 |
| 2 | Kustomize `secretGenerator` + `.gitignore` | 내 PC의 파일 | 생성 규칙만 | 없음 | 혼자 하는 학습, 로컬 개발 |
| 3 | **Sealed Secrets** (이번 실습) | Git (암호문) | 암호문 | 컨트롤러 + **개인키 백업** | 소규모, 홈랩, Argo CD |
| 4 | **SOPS** + age/GPG/KMS | Git (암호문) | 암호문 | 복호화 키 배포 | 소규모, Flux, 여러 클러스터 |
| 5 | **External Secrets Operator** + 외부 저장소 | Vault, 클라우드 Secret Manager | "어디서 가져올지"만 | 외부 저장소 | 팀, 회사, 실무 표준 |
| 6 | Vault Agent / Secrets Store CSI | Vault 등 외부 저장소 | 어노테이션, 설정만 | 외부 저장소 | k8s Secret조차 안 남기고 싶을 때 |
| + | **etcd 저장 시 암호화** | - | - | apiserver 설정 | **어떤 방법을 쓰든 함께** |

### 1. `kubectl create secret`
00_podinfo/04, 01_multi-tier/02에서 써본 방법이다. 파일이 안 생겨서 실수로 커밋할 일은 없지만, 기록이 안 남고 클러스터를 다시 만들면 다시 해야 한다.
```bash
kubectl create secret generic db-secret -n lab --from-env-file=.env     # .env는 .gitignore에
```

### 2. Kustomize `secretGenerator`
00_podinfo/08의 `configMapGenerator`와 같은 방식이다. 값이 든 파일은 `.gitignore`에 넣고 **생성 규칙만** 커밋한다. 이름에 해시가 붙어서 **값이 바뀌면 Deployment가 자동으로 롤아웃**되는 장점이 있다(6-2의 문제 해결). 하지만 Argo CD는 Git에 없는 파일을 읽을 수 없어서 GitOps에는 맞지 않는다.
```yaml
# kustomization.yaml
secretGenerator:
  - name: db-secret
    envs:
      - db.env          # .gitignore에 넣는다
```

### 3. Sealed Secrets
이번 실습. **장점**: 설치가 간단하고 Argo CD와 잘 맞는다. **단점**: 클러스터마다 키가 달라서 클러스터가 여러 개면 각각 봉인해야 한다. 개인키 백업을 직접 챙겨야 한다.

### 4. SOPS (+ age)
YAML 파일 안의 **값만** 암호화해서 커밋한다. 키 이름은 평문으로 남아서 `git diff`로 "어떤 키가 바뀌었는지"는 보인다.
```bash
age-keygen -o age.key                     # 개인키 (.gitignore에!)
sops --encrypt --age <age 공개키> --encrypted-regex '^(data|stringData)$' \
  secret.plain.yaml > secret.enc.yaml     # secret.enc.yaml을 커밋
sops --decrypt secret.enc.yaml | kubectl apply -f -
```
- **Flux**는 SOPS를 기본으로 지원한다(클러스터에 age 키만 넣어주면 된다).
- **Argo CD**는 기본 지원이 없어서 KSOPS나 helm-secrets 같은 플러그인을 붙인다.
- 클러스터에 묶이지 않아서 **여러 클러스터에 같은 파일**을 쓸 수 있다. 클라우드에서는 age 대신 AWS KMS, GCP KMS를 키로 쓸 수 있다.

### 5. External Secrets Operator (ESO) + 외부 저장소
진짜 값은 **외부 비밀 저장소**에 두고, Git에는 "어디서 가져와서 어떤 Secret으로 만들지"만 적는다. ESO가 주기적으로 가져와서 k8s Secret을 만들고 **동기화**한다.
```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: db-secret
  namespace: lab
spec:
  refreshInterval: 1h                   # 외부 저장소에서 값이 바뀌면 1시간 안에 반영
  secretStoreRef:
    name: vault-backend                 # 어떤 저장소에서 (SecretStore/ClusterSecretStore)
    kind: ClusterSecretStore
  target:
    name: db-secret                     # 만들어질 k8s Secret 이름
  data:
    - secretKey: password
      remoteRef:
        key: secret/data/shop/db        # 저장소 안의 경로
        property: password
```
- 지원하는 저장소: AWS Secrets Manager, GCP Secret Manager, Azure Key Vault, **HashiCorp Vault**, **OpenBao**, Infisical, Bitwarden, 1Password 등
- **비밀번호 교체**가 쉽다. 저장소에서만 바꾸면 된다. Git 커밋이 필요 없다.
- 접근 권한과 감사 로그를 저장소에서 관리한다.

### 6. Vault Agent Injector / Secrets Store CSI Driver
k8s Secret을 **아예 만들지 않고**, 파드가 뜰 때 외부 저장소에서 값을 받아 **파일로 바로** 넣어준다. etcd에 비밀 값이 남지 않는다. Vault의 **동적 시크릿**(DB 계정을 요청할 때마다 새로 발급하고 일정 시간 후 자동 삭제)도 이 방식과 잘 맞는다. 대신 앱이 환경 변수가 아니라 **파일에서 읽어야** 하는 경우가 많다.

### 6+. etcd 저장 시 암호화 (encryption at rest)
위 방법들은 대부분 결국 **k8s Secret을 만든다**(6번 제외). 그리고 k8s Secret은 기본적으로 **etcd에 base64 그대로** 저장된다. etcd 백업 파일이나 디스크가 유출되면 비밀번호가 다 보인다.

🔍 minikube에서 직접 확인해 볼 수 있다(선택).
```bash
kubectl create secret generic etcd-test -n default --from-literal=password=plain-in-etcd
kubectl -n kube-system exec etcd-minikube -- etcdctl \
  --cacert /var/lib/minikube/certs/etcd/ca.crt \
  --cert /var/lib/minikube/certs/etcd/server.crt \
  --key /var/lib/minikube/certs/etcd/server.key \
  get /registry/secrets/default/etcd-test | strings | grep plain
kubectl delete secret etcd-test -n default
```
✅ `plain-in-etcd`가 그대로 보인다. (인증서 경로가 다르면 `kubectl -n kube-system get pod etcd-minikube -o yaml | grep -- '--.*file'`로 확인)

해결책은 kube-apiserver에 암호화 설정을 주는 것이다.
```yaml
# /etc/kubernetes/enc/encryption-config.yaml (컨트롤 플레인 노드)
apiVersion: apiserver.config.k8s.io/v1
kind: EncryptionConfiguration
resources:
  - resources: ["secrets"]
    providers:
      - secretbox:                       # 또는 aescbc, aesgcm, kms(v2)
          keys:
            - name: key1
              secret: <32바이트 랜덤 값을 base64로>   # head -c 32 /dev/urandom | base64
      - identity: {}                     # 암호화 전에 저장된 옛 데이터도 읽을 수 있게
```
kube-apiserver에 `--encryption-provider-config=/etc/kubernetes/enc/encryption-config.yaml`을 추가하고, 기존 Secret을 다시 쓰면(`kubectl get secrets -A -o json | kubectl replace -f -`) 암호화돼서 저장된다.
- **관리형 클라우드(EKS, GKE, AKS)** 는 이걸 클릭 한 번이나 기본값으로 해준다.
- **베어메탈(kubeadm 등)** 은 컨트롤 플레인을 직접 관리하니 **직접 켜야 한다.** 키 파일을 노드 디스크에 두는 게 찜찜하면 `kms` provider로 Vault 같은 외부 KMS에 키를 맡긴다.
- minikube에서 해보려면 `minikube ssh`로 들어가 `/etc/kubernetes/manifests/kube-apiserver.yaml`(static pod)을 고쳐야 한다. 실습 클러스터가 망가질 수 있으니 하려면 **별도 클러스터**(`minikube start -p enc-test`)에서 해보자.

### 🏢 베어메탈 K8s라면 보통 이렇게 고른다
클라우드 Secret Manager가 없으니 **"비밀 값을 어디에 둘지"를 직접 정해야** 한다.

| 규모 | 흔한 선택 |
|---|---|
| 개인, 홈랩, 소규모 팀 | **Sealed Secrets**(Argo CD) 또는 **SOPS + age**(Flux). 별도 서버 없이 Git만으로 끝난다 |
| 팀, 회사, 보안 감사 요구 | **Vault 또는 OpenBao를 HA로 운영 + External Secrets Operator.** 필요하면 Vault Agent, CSI, 동적 시크릿 |
| 공통 (방법과 상관없이) | **etcd 저장 시 암호화** + **RBAC으로 `get/list secrets` 최소화** + **etcd 백업 파일 보호** |

> 💡 OpenBao는 HashiCorp가 Vault의 라이선스를 바꾼 뒤(2023) 리눅스 재단에서 만든 오픈소스 포크다. 사용법은 Vault와 거의 같다.

> 💡 학습 순서로는 **Sealed Secrets(이번 실습) → SOPS → Vault(dev 모드) + ESO**를 추천한다. Vault는 `helm install vault hashicorp/vault --set server.dev.enabled=true`로 dev 모드를 띄우면 minikube에서도 가볍게 연습할 수 있다.

---

## 🎉 04_gitops 완료!
루트 README의 전체 로드맵을 다 끝냈다면 축하합니다! 🎉
다음 도전 과제로는 Google **Online Boutique**(마이크로서비스 약 10개)를 Argo CD로 배포하고, 03_observability로 모니터링해 보는 것을 추천한다. Secret은 이번에 배운 Sealed Secrets로 관리해 보자.
