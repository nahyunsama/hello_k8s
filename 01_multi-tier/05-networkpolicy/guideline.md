# 05. NetworkPolicy: 파드 간 통신 막기

> 지금은 **아무 파드나 Redis에 접속할 수 있다.** frontend도, 실습용 curl 파드도, 다른 네임스페이스의 파드도.
> 비밀번호가 있긴 하지만, 02에서 봤듯이 로그 하나로 비밀번호가 새어 나갈 수 있다.
> **네트워크 단에서** "Redis는 backend만", "backend는 frontend와 Ingress만" 접근하도록 막아보자.

> ⚠️ 01~04가 떠 있어야 한다. 04에서 `kubectl delete ns shop`으로 정리했다면 아래 **Step 0**부터 한다.

---

## Step 0. 01~04 다시 띄우기 (정리했다면)

이미 떠 있는지 먼저 확인한다.
```bash
kubectl get deploy,svc,ingress -n shop
```
`No resources found` 또는 `namespaces "shop" not found`가 나오면 순서대로 다시 올린다. **순서가 중요하다.** backend는 Redis의 Secret(`redis-auth`)을 참조하고, frontend는 backend를, Ingress는 두 Service를 가리킨다.

```bash
cd ~/program/hello_k8s/01_multi-tier

# 0) 네임스페이스
kubectl apply -f namespace.yaml

# 1) Redis: ConfigMap, Secret, Deployment, Service
kubectl apply -f 01-redis/
kubectl rollout status deploy/redis -n shop

# 2) backend (Redis 캐시 사용)
kubectl apply -f 02-backend/
kubectl rollout status deploy/backend -n shop

# 3) frontend (backend 호출)
kubectl apply -f 03-frontend/
kubectl rollout status deploy/frontend -n shop

# 4) Ingress (ingress 애드온이 켜져 있어야 한다)
minikube addons enable ingress
kubectl get pods -n ingress-nginx          # controller 파드가 Running인지 확인
kubectl apply -f 04-ingress/
```
> 💡 `kubectl apply -f <폴더>/`는 폴더 안의 `.yaml`만 적용한다. `guideline.md`는 무시되니 걱정하지 않아도 된다.

> 💡 실습 중에 `kubectl scale`, `kubectl set env`처럼 명령으로 바꾼 값은 YAML에 없으니 다시 띄우면 YAML 기준(backend 2개, frontend 2개, 디버그 로그 꺼짐)으로 돌아온다.

### 다시 떴는지 확인
```bash
kubectl get pods,svc,ingress -n shop
```
✅ redis 1개, backend 2개, frontend 2개가 모두 `Running`, `READY 1/1`이고 Ingress `shop`에 ADDRESS가 붙어 있으면 된다. (ADDRESS는 30초쯤 걸릴 수 있다.)

```bash
curl -s -H "Host: shop.local" http://$(minikube ip)/ | grep message
curl -s -H "Host: shop.local" http://$(minikube ip)/api/info | grep message
curl -s -X POST -d "hello again" -H "Host: shop.local" http://$(minikube ip)/api/echo
```
✅ frontend, backend 메시지와 echo 응답이 나오면 01~04 상태로 복구된 것이다.

`/etc/hosts`의 `shop.local` 줄도 지웠다면 브라우저용으로 다시 추가한다. (위 `curl -H "Host: ..."`는 이것 없이도 된다.)
```bash
getent hosts shop.local || echo "$(minikube ip) shop.local" | sudo tee -a /etc/hosts
```

---

## 0. 개념

### 기본값: 전부 허용
K8s는 기본으로 **모든 파드끼리 통신이 가능**하다. 00_podinfo에서 배운 것처럼 네임스페이스도 격리가 아니다.

### NetworkPolicy
| 특징 | 설명 |
|---|---|
| 적용 대상 | `podSelector`로 고른 파드 |
| 화이트리스트 방식 | 정책이 **하나라도** 걸린 파드는, 정책에 **허용된 트래픽만** 받는다 |
| 방향 | `Ingress`(들어오는 트래픽), `Egress`(나가는 트래픽) |
| 누가 집행하나 | **CNI**. CNI가 지원하지 않으면 YAML은 만들어지지만 **아무 효과가 없다** |

> 💡 이 클러스터의 CNI인 kindnet은 NetworkPolicy를 지원한다. (예전 kindnet이나 Flannel은 지원하지 않는다.)

### 허용 대상 고르기 (`from`)
| 방식 | 의미 |
|---|---|
| `podSelector` | **같은 네임스페이스**의 이 라벨 파드 |
| `namespaceSelector` | 이 라벨이 붙은 **네임스페이스의 모든 파드** |
| `podSelector` + `namespaceSelector` (같은 항목) | 그 네임스페이스의 그 라벨 파드 (AND) |
| `ipBlock` | IP 대역 |

> 💡 모든 네임스페이스에는 `kubernetes.io/metadata.name: <이름>` 라벨이 자동으로 붙는다. `namespaceSelector`에서 이걸 쓴다.
> ```bash
> kubectl get ns --show-labels
> ```

---

## Step 1. 준비

```
01_multi-tier/
└── 05-networkpolicy/
    ├── guideline.md
    ├── 00-default-deny.yaml
    ├── 01-allow-redis.yaml
    ├── 02-allow-backend.yaml
    ├── 03-allow-frontend.yaml
    └── 04-egress-frontend.yaml   # Step 4 (참고)
```
```bash
cd ~/program/hello_k8s/01_multi-tier/05-networkpolicy
```

### 접속 테스트용 함수
**어디서 → 어디로** 접속되는지 자주 확인한다. 함수로 만들어 두자.
```bash
testconn() {   # 사용법: testconn <출발 Deployment> "<목적지> <포트>"
  local r
  r=$(kubectl exec deploy/$1 -n shop -- sh -c "nc -z -w 3 $2 && echo OPEN || echo BLOCKED" 2>/dev/null | tail -1)
  printf "%-10s → %-18s : %s\n" "$1" "$2" "$r"
}
testall() {
  testconn frontend "redis 6379"
  testconn frontend "backend 9898"
  testconn backend  "redis 6379"
  testconn backend  "frontend 80"
}
testall
```
✅ 지금은 전부 `OPEN`이다.
> 💡 podinfo와 redis 이미지는 alpine 기반이라 `nc`(netcat)가 들어 있다. `nc -z`는 데이터를 보내지 않고 **포트가 열려 있는지만** 확인한다.

---

## Step 2. 실습 ① 먼저 Redis 하나만 지키기

📄 `01-allow-redis.yaml`
```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: redis-allow-backend
  namespace: shop
spec:
  podSelector:                  # 이 정책이 지키는 파드
    matchLabels:
      app: redis
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector:          # 허용: backend 파드만
            matchLabels:
              app: backend
      ports:
        - port: 6379
```
```bash
kubectl apply -f 01-allow-redis.yaml
testall
```
✅ 예상 결과
```
frontend   → redis 6379         : BLOCKED    ← 막힘!
frontend   → backend 9898       : OPEN
backend    → redis 6379         : OPEN       ← backend만 허용
backend    → frontend 80        : OPEN
```
backend를 거치는 캐시 기능은 여전히 동작하는지 확인하자. (앞 실습에서 Redis를 재시작했다면 예전 값은 없으니 새로 저장하고 읽는다.)
```bash
kubectl exec deploy/frontend -n shop -- wget -qO- --post-data="policy test" http://backend:9898/cache/np
kubectl exec deploy/frontend -n shop -- wget -qO- http://backend:9898/cache/np
```
✅ `policy test`가 나온다. frontend는 Redis에 **직접은** 못 가지만, backend를 **거쳐서는** 쓸 수 있다.

### ❓ 생각해보기: 01-redis에서 쓴 `redis-client` 파드로 접속하면?
```bash
kubectl run redis-client -n shop --image=redis:7.4-alpine --rm -it --restart=Never -- redis-cli -h redis -a redispass123 --no-auth-warning PING
```
비밀번호를 알아도 접속할 수 없다. `redis-client` 파드에는 `app: backend` 라벨이 없기 때문이다. 그럼 `--labels app=backend`를 붙여서 만들면?
```bash
kubectl run redis-client -n shop --labels app=backend --image=redis:7.4-alpine --rm -it --restart=Never -- redis-cli -h redis -a redispass123 --no-auth-warning PING
```
🔍 **통과된다.** NetworkPolicy는 **라벨을 믿는다.** 파드를 만들 권한이 있는 사람은 라벨을 마음대로 붙일 수 있다. 그래서 실무에서는 RBAC으로 "누가 이 네임스페이스에 파드를 만들 수 있는지"도 함께 제한한다.

---

## Step 3. 실습 ② 전부 막고 필요한 것만 열기 (Default Deny) ⭐

보안의 기본 원칙은 **"기본은 전부 차단, 필요한 것만 허용"** 이다.

### 3-1. 전부 차단
📄 `00-default-deny.yaml`
```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
  namespace: shop
spec:
  podSelector: {}               # 빈 셀렉터 = 네임스페이스의 모든 파드
  policyTypes:
    - Ingress                   # ingress 규칙이 하나도 없음 = 들어오는 것 전부 차단
```
```bash
kubectl apply -f 00-default-deny.yaml
testall
curl -s -m 5 -H "Host: shop.local" http://$(minikube ip)/ ; echo "exit: $?"     # 28이면 타임아웃(막힘)
```
✅ backend → redis(01에서 허용한 것)만 OPEN이고 나머지는 BLOCKED. **외부(Ingress)에서도 접속이 안 된다.** ingress-nginx 컨트롤러도 다른 네임스페이스의 파드일 뿐이라서 막힌 것이다.

```bash
kubectl get pods -n shop      # 파드들은 Running, Ready 그대로
```
🔍 probe는 **kubelet(노드)** 이 보내는 요청이라 NetworkPolicy에 막히지 않는다. 그래서 파드는 Ready인데 서비스는 안 되는 상황이 된다.

### 3-2. backend: frontend와 Ingress에서만
📄 `02-allow-backend.yaml`
```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: backend-allow
  namespace: shop
spec:
  podSelector:
    matchLabels:
      app: backend
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector:
            matchLabels:
              app: frontend
        - namespaceSelector:                              # 리스트의 별도 항목 = OR
            matchLabels:
              kubernetes.io/metadata.name: ingress-nginx
      ports:
        - port: 9898
```

### 3-3. frontend: Ingress에서만
📄 `03-allow-frontend.yaml`
```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: frontend-allow
  namespace: shop
spec:
  podSelector:
    matchLabels:
      app: frontend
  policyTypes:
    - Ingress
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: ingress-nginx
      ports:
        - port: 9898              # ⚠️ Service 포트(80)가 아니라 파드 포트
```
> ⚠️ NetworkPolicy의 `port`는 **파드가 실제로 받는 포트**(containerPort)다. Service 포트(80)를 쓰면 막힌다. Service가 80 → 9898로 바꾼 뒤에 정책이 검사되기 때문이다.

```bash
kubectl apply -f .
kubectl get networkpolicy -n shop
testall
```
✅ 예상 결과
```
frontend   → redis 6379         : BLOCKED
frontend   → backend 9898       : OPEN       ← 허용
backend    → redis 6379         : OPEN       ← 허용
backend    → frontend 80        : BLOCKED    ← backend는 frontend를 부를 일이 없다
```
외부 접속도 다시 확인하자.
```bash
curl -s -H "Host: shop.local" http://$(minikube ip)/ | grep message
curl -s -H "Host: shop.local" http://$(minikube ip)/api/info | grep message
curl -s -X POST -d "hi" -H "Host: shop.local" http://$(minikube ip)/echo
```
✅ 전부 동작한다. **필요한 길만 열렸다.**

### 3-4. ❓ 함정 찾기: `from` 리스트의 들여쓰기
아래 두 YAML은 `-` 하나 차이다. 의미가 어떻게 다를까?
```yaml
# A
      - from:
          - podSelector: {matchLabels: {app: frontend}}
          - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: ingress-nginx}}
# B
      - from:
          - podSelector: {matchLabels: {app: frontend}}
            namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: ingress-nginx}}
```
<details>
<summary>정답</summary>

- **A**: 리스트 항목이 2개 → **OR**. "shop의 frontend 파드" **또는** "ingress-nginx 네임스페이스의 모든 파드"
- **B**: 한 항목에 두 조건 → **AND**. "ingress-nginx 네임스페이스에 있으면서 `app: frontend` 라벨인 파드" → 그런 파드는 없으니 **아무도 허용 안 됨**

NetworkPolicy에서 가장 흔한 실수다. 들여쓰기 하나로 정책이 완전히 달라진다.

</details>

---

## Step 4. (참고) Egress 정책

지금까지는 **들어오는** 트래픽만 막았다. **나가는** 트래픽(Egress)도 막을 수 있다. 예: "frontend는 backend 말고는 아무 데도 못 나감"

⚠️ Egress를 막으면 **DNS(kube-system의 CoreDNS, 53번 포트)** 도 막힌다. 그러면 `backend`라는 이름조차 찾을 수 없다. 그래서 Egress 정책에는 항상 DNS 허용을 같이 넣는다.

📄 `04-egress-frontend.yaml`
```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: frontend-egress
  namespace: shop
spec:
  podSelector:                  # 이 정책이 적용되는 파드: frontend
    matchLabels:
      app: frontend
  policyTypes:
    - Egress                    # 나가는 트래픽만 제한 (들어오는 건 03-allow-frontend가 담당)
  egress:
    - to:                       # ① DNS: kube-system의 CoreDNS
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
      ports:
        - port: 53
          protocol: UDP
        - port: 53
          protocol: TCP
    - to:                       # ② backend 파드 (같은 네임스페이스)
        - podSelector:
            matchLabels:
              app: backend
      ports:
        - port: 9898            # ⚠️ 여기도 Service 포트(80)가 아니라 파드 포트
```
> 💡 `egress` 리스트의 두 항목(`- to:`)은 **OR**다. "DNS로 가는 것" **또는** "backend 9898로 가는 것"만 허용되고 나머지는 전부 차단된다.

```bash
kubectl apply -f 04-egress-frontend.yaml
kubectl get networkpolicy -n shop
testall
```
✅ 예상 결과 (Step 3와 같다)
```
frontend   → redis 6379         : BLOCKED    ← 이제 Ingress(redis 쪽)와 Egress(frontend 쪽) 양쪽에서 막힘
frontend   → backend 9898       : OPEN       ← Egress에서 허용한 길
backend    → redis 6379         : OPEN
backend    → frontend 80        : BLOCKED
```

frontend에서 인터넷으로 나가 보자.
```bash
kubectl exec deploy/frontend -n shop -- wget -qO- -T 3 https://example.com ; echo "exit: $?"
```
✅ 타임아웃으로 실패한다(exit 0이 아님). DNS 조회는 되지만 example.com으로 나가는 길이 없다.

외부 접속과 frontend → backend 호출은 그대로 되는지 확인한다.
```bash
curl -s -H "Host: shop.local" http://$(minikube ip)/ | grep message
curl -s -H "Host: shop.local" http://$(minikube ip)/api/info | grep message
kubectl exec deploy/frontend -n shop -- wget -qO- -T 3 http://backend:9898/version
```
✅ 전부 동작한다.

### ❓ 생각해보기: DNS 허용(①)을 빼면?
②만 남기고 적용해 보면 `wget http://backend:9898`이 `bad address 'backend'`로 실패한다. 이름을 IP로 바꾸는 DNS 질의 자체가 막혔기 때문이다. 정책을 원래대로 되돌린다.
```bash
kubectl apply -f 04-egress-frontend.yaml
```

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| 정책을 만들었는데 아무것도 안 막힘 | CNI가 NetworkPolicy를 지원하지 않음 |
| 외부(Ingress)에서 접속 안 됨 | ingress-nginx 네임스페이스 허용 누락 |
| 허용했는데 막힘 | `port`를 Service 포트로 씀 → 파드 포트로 |
| 모두 막힘 | `from` 들여쓰기로 AND가 됨 |
| Egress 걸었더니 이름으로 접속 안 됨 | DNS(53) 허용 누락 |
| 파드는 Ready인데 서비스 안 됨 | probe는 NetworkPolicy를 안 거침. 정책 확인 |

---

## 🧹 정리
```bash
kubectl delete -f .              # 정책만 삭제 → 다시 전부 허용
# 01_multi-tier 전체 정리
kubectl delete ns shop
```
`/etc/hosts`의 `shop.local` 줄 삭제: `sudo sed -i '/shop\.local/d' /etc/hosts`

---

## ✅ 체크리스트
- [x] `testall` 함수로 현재 상태(전부 OPEN) 확인
- [x] ① Redis를 backend만 접근 가능하게
- [x] ① 라벨만 붙이면 우회되는 것 확인 (NetworkPolicy는 라벨을 믿는다)
- [x] ② Default Deny → 외부 접속까지 막히는 것 확인
- [x] ② probe는 막히지 않아서 Ready인 것 확인
- [x] ② backend, frontend 허용 정책으로 필요한 길만 열기
- [x] ② 정책 `port`는 파드 포트라는 것 이해
- [x] ❓ `from` 들여쓰기 AND/OR 차이
- [x] (참고) Egress + DNS 허용

## 🎉 01_multi-tier 완료!
➡️ 다음은 [02_postgres](../../02_postgres/README.md): 데이터가 사라지면 안 되는 앱 (StatefulSet, PVC)
