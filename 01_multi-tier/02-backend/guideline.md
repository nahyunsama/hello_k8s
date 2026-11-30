# 02. backend: Redis를 캐시로 쓰는 API 서버

> 01에서 만든 Redis에 **backend(podinfo)** 를 연결한다.
> 핵심은 backend가 Redis를 **IP가 아니라 Service 이름(DNS)으로** 찾는다는 것, 그리고 같은 Secret을 **두 앱이 공유**한다는 것이다.

> ⚠️ 01-redis가 떠 있어야 한다.
> ```powershell
> kubectl get deploy redis -n shop
> ```

---

## 0. 개념

### podinfo의 캐시 기능
| 설정 | 의미 |
|---|---|
| `PODINFO_CACHE_SERVER` | Redis 주소. 형식: `redis://:<비밀번호>@<호스트>:<포트>` |
| `POST /cache/{key}` | 요청 본문을 Redis에 저장 |
| `GET /cache/{key}` | Redis에서 읽기 |
| `DELETE /cache/{key}` | 삭제 |

### 환경 변수 안에서 다른 환경 변수 쓰기
```yaml
env:
  - name: REDIS_PASSWORD          # ① 먼저 정의
    valueFrom:
      secretKeyRef: ...
  - name: PODINFO_CACHE_SERVER    # ② ①을 $(이름)으로 참조
    value: "redis://:$(REDIS_PASSWORD)@redis:6379"
```
> ⚠️ **순서가 중요하다.** 참조하는 변수가 **위에** 정의돼 있어야 치환된다. 아래에 있으면 `$(REDIS_PASSWORD)`가 글자 그대로 들어간다.

---

## Step 1. 준비

```
01_multi-tier/
└── 02-backend/
    ├── guideline.md
    └── backend.yaml        ← Deployment + Service
```
```powershell
cd C:\Users\hamna\Documents\hello_k8s\01_multi-tier\02-backend
```

---

## Step 2. backend 작성

📄 `backend.yaml`
```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: backend
  namespace: shop
  labels:
    app: backend
spec:
  replicas: 2
  selector:
    matchLabels:
      app: backend
  template:
    metadata:
      labels:
        app: backend
        tier: backend
    spec:
      containers:
        - name: podinfo
          image: ghcr.io/stefanprodan/podinfo:6.7.1
          ports:
            - name: http
              containerPort: 9898
          env:
            - name: PODINFO_UI_MESSAGE
              value: "I am backend"
            - name: REDIS_PASSWORD                    # 01의 Secret을 같이 쓴다
              valueFrom:
                secretKeyRef:
                  name: redis-auth
                  key: password
            - name: PODINFO_CACHE_SERVER
              value: "redis://:$(REDIS_PASSWORD)@redis:6379"   # Service 이름 "redis"
          resources:
            requests:
              cpu: 50m
              memory: 64Mi
            limits:
              cpu: 200m
              memory: 128Mi
          readinessProbe:
            httpGet:
              path: /readyz
              port: http
            periodSeconds: 5
          livenessProbe:
            httpGet:
              path: /healthz
              port: http
            periodSeconds: 10
---
apiVersion: v1
kind: Service
metadata:
  name: backend
  namespace: shop
spec:
  selector:
    app: backend
  ports:
    - name: http
      port: 9898
      targetPort: http
```

```powershell
kubectl apply -f .
kubectl rollout status deploy/backend -n shop
kubectl get pods -n shop -o wide
```

---

## Step 3. 캐시 API 써보기

```powershell
kubectl run curl -n shop --image=curlimages/curl:8.10.1 --rm -it --restart=Never -- sh
```
curl 파드 안에서:
```sh
# 저장 (202 Accepted)
curl -s -X POST -d "hello from cache" -w " [%{http_code}]\n" http://backend:9898/cache/greeting

# 읽기
curl -s http://backend:9898/cache/greeting; echo

# 여러 번 읽어보기: backend 파드가 2개인데 어느 파드가 받든 같은 값
for i in 1 2 3 4; do curl -s http://backend:9898/cache/greeting; echo; done
exit
```
✅ backend 파드가 2개여도 **같은 값**이 나온다. 값이 backend 파드 안이 아니라 **공유 저장소(Redis)** 에 있기 때문이다.

### Redis에 실제로 들어갔는지 확인
```powershell
kubectl exec deploy/redis -n shop -- redis-cli --no-auth-warning -a redispass123 KEYS '*'
kubectl exec deploy/redis -n shop -- redis-cli --no-auth-warning -a redispass123 GET greeting
```
✅ `greeting` 키가 보인다.

### 🔍 정리: 상태(state)를 밖으로 빼기
| | 값을 파드 메모리에 저장 | 값을 Redis에 저장 |
|---|---|---|
| backend 파드 2개 | 파드마다 값이 다름 | 모두 같은 값 |
| backend 파드 재시작 | 값 사라짐 | 유지 |
| 스케일링 | 문제 생김 | 자유롭게 가능 |

**backend를 stateless로 만들고 상태는 Redis(나 DB)에 맡기는 것**이 K8s에서 앱을 설계하는 기본 원칙이다. 그래야 03에서 배운 HPA로 자유롭게 늘리고 줄일 수 있다.

---

## Step 4. ⚠️ 로그에 비밀번호가 찍힌다

backend 로그를 보자.
```powershell
kubectl logs deploy/backend -n shop | Select-String cache
```
backend가 Redis보다 먼저 시작했거나 연결이 잠깐 끊긴 적이 있다면 이런 줄이 보인다.
```
"msg":"cache server is offline", ... "server":"redis://:redispass123@redis:6379"
```
😱 **비밀번호가 로그에 평문으로** 찍혀 있다. Secret으로 잘 숨겨놨는데 앱이 로그에 써버렸다.

🔍 실무에서 자주 생기는 보안 사고다.
- 로그는 보통 **Secret보다 훨씬 많은 사람이** 볼 수 있다 (로그 수집 시스템, 대시보드).
- 그래서 비밀번호를 URL에 섞어 넣는 방식은 피하고, 앱이 비밀번호를 **별도 설정**으로 받도록 만드는 게 좋다.
- 로그에서 비밀 값을 가리는(masking) 기능을 쓰기도 한다.

로그에 안 보인다면 Redis를 잠깐 꺼서 재현해 볼 수 있다.
```powershell
kubectl scale deploy redis -n shop --replicas=0
Start-Sleep 5                                      # Redis 파드가 완전히 종료될 때까지 잠깐 대기
kubectl rollout restart deploy/backend -n shop
kubectl rollout status deploy/backend -n shop
kubectl logs deploy/backend -n shop | Select-String cache
kubectl scale deploy redis -n shop --replicas=1
```

---

## Step 5. 실습: 틀린 비밀번호를 쓰면?

Secret의 비밀번호를 바꿔보자.
```powershell
kubectl create secret generic redis-auth -n shop --from-literal=password=wrongpass --dry-run=client -o yaml | kubectl apply -f -
kubectl rollout restart deploy/backend -n shop
kubectl rollout status deploy/backend -n shop
```
❓ backend는 새 비밀번호(`wrongpass`)로 재시작했고, Redis는 아직 옛 비밀번호(`redispass123`)로 떠 있다. 캐시 API는 어떻게 될까?
```powershell
kubectl run curl -n shop --image=curlimages/curl:8.10.1 --rm -it --restart=Never -- curl -s -w " [%{http_code}]" http://backend:9898/cache/greeting
kubectl logs deploy/backend -n shop --tail=5
```
✅ 결과
- 캐시 읽기는 **404**: 값이 있는데도 못 읽는다.
- 로그에 `"cache server is offline","error":"WRONGPASS invalid username-password pair or user is disabled."`

🔍 backend 파드 자체는 `Running`, `1/1`이다. 캐시만 조용히 망가졌다. 로그를 보지 않으면 모르고 지나간다.

🔍 **Secret을 바꿔도 Redis는 자동으로 바뀌지 않는다.** Redis도 재시작해야 새 비밀번호를 쓴다. 이렇게 **Secret 하나를 여러 앱이 공유하면**, 바꿀 때 관련된 앱을 전부 재시작해야 한다. 비밀번호 교체(rotation)가 어려운 이유다.

### 원복
```powershell
kubectl apply -f ..\01-redis\redis-secret.yaml
kubectl rollout restart deploy/backend -n shop
kubectl rollout status deploy/backend -n shop
```

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| 로그에 `cache server is offline` + `connection refused` | Redis가 아직 안 떴거나 Service 이름이 틀림 |
| 로그에 `$(REDIS_PASSWORD)`가 글자 그대로 보임 | env 순서 문제. `REDIS_PASSWORD`를 위로 |
| `/cache/...`가 에러 | 비밀번호 불일치. Secret과 Redis 재시작 여부 확인 |
| `CreateContainerConfigError` | `redis-auth` Secret이 없음. 01을 먼저 apply |

---

## ✅ 체크리스트
- [ ] env 안에서 `$(REDIS_PASSWORD)` 참조 (순서 주의)
- [ ] `POST /cache`로 저장, `GET /cache`로 읽기
- [ ] backend 파드가 2개여도 같은 값이 나오는 이유 이해
- [ ] `redis-cli`로 Redis에 저장된 키 확인
- [ ] 로그에 비밀번호가 찍히는 것 확인
- [ ] Secret을 바꿔도 다른 앱은 자동 반영 안 되는 것 확인

## 다음 단계
➡️ [03-frontend](../03-frontend/guideline.md): frontend가 backend를 부르도록 연결하기
