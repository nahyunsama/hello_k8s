# 03. frontend: backend를 호출하는 앞단

> 이제 사용자 요청을 받아서 **backend로 넘기는 frontend**를 만든다.
> 요청이 `frontend → backend`로 흘러가는 것을 **로그로 추적**해 보고, 중간이 끊기면 어떻게 되는지 본다.

> ⚠️ 01-redis, 02-backend가 떠 있어야 한다.
> ```bash
> kubectl get deploy -n shop
> ```

---

## 0. 개념

### podinfo의 전달 기능
| 설정 / API | 의미 |
|---|---|
| `PODINFO_BACKEND_URL` | 요청을 넘길 backend 주소 |
| `POST /echo` | 본문을 그대로 돌려준다. **backend URL이 설정돼 있으면 backend에 넘기고 그 응답을 돌려준다** |

```
curl → frontend /echo ──(PODINFO_BACKEND_URL)──▶ backend /echo
     ◀──────────── backend의 응답을 그대로 전달 ◀──────┘
```

---

## Step 1. 준비

```
01_multi-tier/
└── 03-frontend/
    ├── guideline.md
    └── frontend.yaml       ← Deployment + Service
```
```bash
cd ~/program/hello_k8s/01_multi-tier/03-frontend
```

---

## Step 2. frontend 작성

📄 `frontend.yaml`
```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: frontend
  namespace: shop
  labels:
    app: frontend
spec:
  replicas: 2
  selector:
    matchLabels:
      app: frontend
  template:
    metadata:
      labels:
        app: frontend
        tier: frontend
    spec:
      containers:
        - name: podinfo
          image: ghcr.io/stefanprodan/podinfo:6.7.1
          ports:
            - name: http
              containerPort: 9898
          env:
            - name: PODINFO_UI_MESSAGE
              value: "I am frontend"
            - name: PODINFO_UI_COLOR
              value: "#e65100"
            - name: PODINFO_BACKEND_URL
              value: "http://backend:9898/echo"      # Service 이름 "backend"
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
  name: frontend
  namespace: shop
spec:
  selector:
    app: frontend
  ports:
    - name: http
      port: 80
      targetPort: http
```
```bash
kubectl apply -f .
kubectl rollout status deploy/frontend -n shop
kubectl get all -n shop
```
✅ redis 1개, backend 2개, frontend 2개. 3계층 완성.

---

## Step 3. 호출 체인 확인

```bash
kubectl run curl -n shop --image=curlimages/curl:8.10.1 --rm -it --restart=Never -- sh
```
curl 파드 안에서:
```sh
# frontend 자기 정보
curl -s http://frontend/api/info | grep message

# frontend → backend 체인
curl -s -X POST -d "hello chain" http://frontend/echo
```
✅ 예상 결과
```
  "message": "I am frontend",
[
  "hello chain"
]
```
🔍 직접 `/echo`를 부르면 문자열만 돌아오는데, frontend를 통하면 **배열(`[ ]`)** 로 돌아온다. frontend가 backend들의 응답을 모아서 돌려주기 때문이다. backend URL을 여러 개 설정하면 여러 개가 담긴다.

```sh
curl -s -X POST -d "direct" http://backend:9898/echo     # 비교: backend 직접 호출
exit
```

---

## Step 4. 로그로 요청 추적하기

지금은 요청이 backend까지 갔는지 눈으로 보이지 않는다. backend의 로그 레벨을 올려보자.
```bash
kubectl set env deploy/backend -n shop PODINFO_LEVEL=debug
kubectl rollout status deploy/backend -n shop
```
**터미널 A**: backend 로그 실시간 보기 (파드 2개 모두)
```bash
kubectl logs -n shop -l app=backend -f --prefix
```
**터미널 B**: 요청 보내기
```bash
kubectl run curl -n shop --image=curlimages/curl:8.10.1 --rm -it --restart=Never -- curl -s -X POST -d "trace me" http://frontend/echo
```
✅ 터미널 A에 이런 줄이 찍힌다.
```
[pod/backend-xxxxx/podinfo] {"level":"debug", ... "uri":"/echo","method":"POST","remote":"10.244.2.37:55220","user-agent":"Go-http-client/1.1"}
```
🔍 관찰 포인트
- `user-agent: Go-http-client`: curl이 아니라 **frontend(Go 프로그램)** 가 보낸 요청이다.
- `remote` IP를 `kubectl get pods -n shop -o wide`와 비교해 보자. **frontend 파드의 IP**다.
- `--prefix` 덕분에 backend 파드 2개 중 **어느 파드가 받았는지** 보인다. 여러 번 요청하면 번갈아 받는다.

> 💡 실무에서는 서비스가 수십 개라 로그를 하나씩 보기 어렵다. 그래서 요청마다 ID를 붙여서 전체 경로를 추적하는 **분산 추적(Distributed Tracing)** 도구(Jaeger, Tempo, OpenTelemetry)를 쓴다.

원복:
```bash
kubectl set env deploy/backend -n shop PODINFO_LEVEL-
```

---

## Step 5. 실습: backend가 죽으면?

```bash
kubectl scale deploy backend -n shop --replicas=0
kubectl run curl -n shop --image=curlimages/curl:8.10.1 --rm -it --restart=Never -- sh
```
curl 파드 안에서:
```sh
curl -s -w " [%{http_code}]\n" http://frontend/api/info | tail -1     # frontend 자체는?
curl -s -w " [%{http_code}]\n" -X POST -d "hi" http://frontend/echo   # backend 호출은?
exit
```
❓ frontend는 살아 있을까? `/echo`는 어떤 응답을 줄까?

```bash
~ $ curl -s -w " [%{http_code}]\n" http://frontend/api/info | tail -1     # frontend 자체는?
} [200]
~ $ curl -s -w " [%{http_code}]\n" -X POST -d "hi" http://frontend/echo   # backend 호출은?
[
  "backend http://backend:9898/echo call failed Post \"http://backend:9898/echo\": dial tcp 10.105.135.66:9898: connect: connection refused"
] [200]
```

🔍 frontend 파드는 멀쩡히 `Running`이고 `1/1`이다. readiness probe(`/readyz`)는 **자기 자신만** 검사하기 때문이다. 그런데 사용자 입장에서는 기능이 망가졌다.

> 💡 **"readiness에 backend 연결 검사를 넣으면 되지 않나?"** 그러면 backend가 죽는 순간 **frontend까지 전부 Not Ready**가 돼서 화면 전체가 안 나온다. 일부 기능만 안 되는 게 나은지, 전체를 막는 게 나은지는 앱마다 판단해야 한다. 보통은 readiness에 외부 의존성을 넣지 않고, 모니터링과 알림(03_observability)으로 잡는다.

원복:
```bash
kubectl scale deploy backend -n shop --replicas=2
```

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| `/echo`가 배열이 아니라 문자열로 옴 | `PODINFO_BACKEND_URL`이 설정 안 됨. `kubectl exec deploy/frontend -n shop -- env` |
| `/echo`가 에러 | backend Service 이름이나 포트(9898) 확인 |
| `kubectl logs -l` 로그가 안 나옴 | 라벨 확인. `-l app=backend` |

---

## ✅ 체크리스트
- [x] frontend 배포, 3계층 완성 (`kubectl get all -n shop`)
- [x] frontend `/echo` → backend 체인, 응답이 배열로 오는 것 확인
- [x] backend debug 로그로 frontend가 보낸 요청 확인 (`user-agent`, `remote` IP)
- [x] `--prefix`로 어느 backend 파드가 받았는지 확인
- [x] backend를 0개로 → frontend는 Ready인데 기능은 망가지는 것 확인

## 다음 단계
➡️ [04-ingress](../04-ingress/guideline.md): 외부에서 `/`는 frontend로, `/api`는 backend로
