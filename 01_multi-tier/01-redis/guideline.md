# 01. Redis 배포하기

> 3계층 앱의 맨 아래, **캐시 저장소 Redis**부터 만든다.
> 비밀번호는 **Secret**으로, 설정 파일은 **ConfigMap**으로 넣는다. 00_podinfo/04에서 배운 것을 실제 앱에 적용해 보는 단계다.

---

## 0. 개념

### Redis에 필요한 것
| 필요한 것 | K8s 리소스 | 넣는 방식 |
|---|---|---|
| 비밀번호 | Secret | **환경 변수** → 실행 인자 `--requirepass` |
| 설정 파일 (`redis.conf`) | ConfigMap | **파일 마운트** |
| 다른 앱이 찾아올 주소 | Service | `redis.shop.svc.cluster.local:6379` |

### 환경 변수를 실행 인자에 넣는 법: `$(VAR)`
```yaml
args: ["--requirepass", "$(REDIS_PASSWORD)"]
env:
  - name: REDIS_PASSWORD
    valueFrom: ...
```
K8s는 `command`/`args`에 있는 `$(이름)`을 **같은 컨테이너의 환경 변수 값으로 바꿔준다.** 셸이 하는 게 아니라 K8s가 해준다.

---

## Step 1. 준비

### 폴더 구조
```
01_multi-tier/
├── README.md
├── namespace.yaml          ← Step 1에서 작성
└── 01-redis/
    ├── guideline.md
    ├── redis-secret.yaml   ← Step 2
    ├── redis-config.yaml   ← Step 3
    ├── redis.yaml          ← Step 4 (Deployment + Service)
```

📄 `01_multi-tier/namespace.yaml`
```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: shop
```
```powershell
cd C:\Users\hamna\Documents\hello_k8s\01_multi-tier
kubectl apply -f namespace.yaml
cd 01-redis
```

---

## Step 2. Secret: 비밀번호

📄 `redis-secret.yaml`
```yaml
apiVersion: v1
kind: Secret
metadata:
  name: redis-auth
  namespace: shop
type: Opaque
stringData:
  password: "redispass123"
```
> ⚠️ 비밀번호에 `@`, `:`, `/` 같은 특수 문자는 피하자. 02에서 이 비밀번호를 **URL 안에 넣어서** 쓰는데, URL에서 특별한 의미를 가진 문자라 깨질 수 있다.

---

## Step 3. ConfigMap: redis.conf

📄 `redis-config.yaml`
```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: redis-config
  namespace: shop
data:
  redis.conf: |
    # 최대 메모리
    maxmemory 64mb
    # 꽉 차면 오래 안 쓴 키부터 지우기 (캐시용 설정)
    maxmemory-policy allkeys-lru
    # 디스크에 저장 안 함 (캐시라서)
    appendonly no
```
> ⚠️ redis.conf는 **줄 끝 주석을 지원하지 않는다.** `maxmemory 64mb  # 최대 메모리`처럼 쓰면 Redis가 `# 최대 메모리`까지 값으로 읽어서 시작하지 못한다. 주석은 반드시 **별도 줄**에 쓴다. (YAML의 `|` 블록 안은 YAML이 아니라 그냥 파일 내용이다.)

---

## Step 4. Deployment + Service

📄 `redis.yaml`
```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: redis
  namespace: shop
  labels:
    app: redis
spec:
  replicas: 1
  selector:
    matchLabels:
      app: redis
  template:
    metadata:
      labels:
        app: redis
    spec:
      containers:
        - name: redis
          image: redis:7.4-alpine
          args:
            - /etc/redis/redis.conf              # ConfigMap으로 마운트한 설정 파일
            - --requirepass
            - $(REDIS_PASSWORD)                  # 아래 env 값으로 치환된다
          env:
            - name: REDIS_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: redis-auth
                  key: password
          ports:
            - name: redis
              containerPort: 6379
          resources:
            requests:
              cpu: 50m
              memory: 64Mi
            limits:
              cpu: 200m
              memory: 128Mi              # maxmemory(64mb)보다 넉넉하게
          readinessProbe:
            tcpSocket:                   # HTTP가 아니라 TCP 포트 연결로 검사
              port: redis
            periodSeconds: 5
          volumeMounts:
            - name: config
              mountPath: /etc/redis
      volumes:
        - name: config
          configMap:
            name: redis-config
---
apiVersion: v1
kind: Service
metadata:
  name: redis
  namespace: shop
spec:
  selector:
    app: redis
  ports:
    - name: redis
      port: 6379
      targetPort: redis
```
> 💡 02-probes에서는 `httpGet` probe만 써봤다. Redis는 HTTP 서버가 아니라서 **`tcpSocket`**(포트가 열려 있는지)으로 검사한다.

### 적용 & 확인
```powershell
kubectl apply -f .
kubectl rollout status deploy/redis -n shop
kubectl get all,cm,secret -n shop
```

---

## Step 5. 동작 확인

### 5-1. 설정이 들어갔는지
```powershell
kubectl exec deploy/redis -n shop -- cat /etc/redis/redis.conf
kubectl exec deploy/redis -n shop -- redis-cli --no-auth-warning -a redispass123 CONFIG GET maxmemory-policy
```
✅ `allkeys-lru`가 나온다.

### 5-2. 비밀번호가 걸렸는지
```powershell
kubectl exec deploy/redis -n shop -- redis-cli PING
kubectl exec deploy/redis -n shop -- redis-cli --no-auth-warning -a redispass123 PING
```
✅ 비밀번호 없이는 `NOAUTH Authentication required.`, 있으면 `PONG`.

### 5-3. 다른 파드에서 Service DNS로 접속
```powershell
kubectl run redis-client -n shop --image=redis:7.4-alpine --rm -it --restart=Never -- sh
```
클라이언트 파드 안에서:
```sh
redis-cli -h redis -a redispass123 --no-auth-warning SET hello world
redis-cli -h redis.shop.svc.cluster.local -a redispass123 --no-auth-warning GET hello
exit
```
✅ 짧은 이름 `redis`와 정식 이름 `redis.shop.svc.cluster.local` 모두 동작한다. 02의 backend도 이 주소로 Redis를 찾는다.

---

## Step 6. 실습: Redis 파드를 지우면 데이터는?

```powershell
kubectl exec deploy/redis -n shop -- redis-cli --no-auth-warning -a redispass123 SET mykey "I will survive?"
kubectl delete pod -n shop -l app=redis
kubectl rollout status deploy/redis -n shop
kubectl exec deploy/redis -n shop -- redis-cli --no-auth-warning -a redispass123 GET mykey
```
❓ 결과가 뭘까?

✅ **빈 줄**이 나온다(값 없음. 터미널에서 직접 redis-cli를 쓰면 `(nil)`로 보인다). **데이터가 사라졌다.** 새 파드는 빈 상태로 시작한다. 볼륨이 없으니 데이터는 컨테이너 안에만 있었고, 파드와 함께 사라진 것이다.

🔍 캐시라면 이래도 괜찮다(원본은 다른 곳에 있으니까). 하지만 **DB라면 큰일**이다. 데이터를 지키는 방법(PVC, StatefulSet)은 [02_postgres](../../02_postgres/README.md)에서 배운다.

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| `NOAUTH Authentication required` | 비밀번호 없이 접속. `-a <비밀번호>` |
| `WRONGPASS invalid username-password pair` | 비밀번호 틀림. Secret 값 확인 |
| 파드가 `CrashLoopBackOff` + 로그에 `FATAL CONFIG FILE ERROR` | redis.conf 문법 오류. 줄 끝 주석을 썼는지 확인. `kubectl logs` |
| `--requirepass`가 `$(REDIS_PASSWORD)` 그대로 들어감 | env 이름 오타. `$(...)` 안 이름과 env의 `name`이 같아야 함 |

---

## ✅ 체크리스트
- [ ] `shop` 네임스페이스 생성
- [ ] Secret(비밀번호), ConfigMap(redis.conf) 작성
- [ ] `$(REDIS_PASSWORD)`로 Secret 값을 실행 인자에 넣기
- [ ] tcpSocket readinessProbe
- [ ] 설정 적용, 비밀번호 동작 확인
- [ ] 다른 파드에서 `redis`, `redis.shop.svc.cluster.local`로 접속
- [ ] 파드를 지우면 데이터가 사라지는 것 확인

## 다음 단계
➡️ [02-backend](../02-backend/guideline.md): backend가 Redis를 캐시로 쓰게 만들기 (**Redis는 지우지 말고 그대로 둔다**)
