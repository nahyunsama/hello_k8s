# 04. Ingress: 경로별로 frontend와 backend 노출하기

> 00_podinfo/07에서는 **도메인별**로 나눴다(blue.podinfo.local, green.podinfo.local).
> 이번에는 **도메인 하나(shop.local)** 에서 **경로별**로 나눈다. 실제 웹 서비스에서 가장 흔한 구조다.
> ```
> shop.local/        → frontend
> shop.local/api/... → backend
> ```

> ⚠️ 01~03이 떠 있어야 한다. ingress 애드온도 필요하다.
> ```powershell
> kubectl get deploy -n shop
> minikube addons enable ingress
> kubectl get ingressclass
> ```

---

## 0. 개념

### pathType
| pathType | `/api` 규칙에 매칭되는 경로 |
|---|---|
| `Prefix` | `/api`, `/api/`, `/api/info` ✅ / `/apix` ❌ (경로 **단위**로 비교) |
| `Exact` | `/api`만 ✅ |
| `ImplementationSpecific` | 컨트롤러 마음대로 (정규식 등, 07에서 rewrite에 사용) |

### 여러 규칙이 겹치면?
`/`와 `/api`가 둘 다 `/api/info`에 매칭된다. Ingress는 **더 긴(구체적인) 경로가 이긴다.** 그래서 YAML에 쓴 순서와 상관없이 `/api/info`는 backend로 간다.

### 이번에는 rewrite가 필요 없다
00_podinfo/07에서 `/green/...`은 podinfo가 모르는 경로라 rewrite가 필요했다. 그런데 podinfo는 원래 **`/api/info`, `/api/echo` 같은 API 경로를 갖고 있다.** 그래서 `/api/...`를 그대로 backend에 넘기면 된다.

---

## Step 1. 준비

```
01_multi-tier/
└── 04-ingress/
    ├── guideline.md
    └── ingress.yaml
```
```powershell
cd C:\Users\hamna\Documents\hello_k8s\01_multi-tier\04-ingress
```

---

## Step 2. Ingress 작성

📄 `ingress.yaml`
```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: shop
  namespace: shop
spec:
  ingressClassName: nginx
  rules:
    - host: shop.local
      http:
        paths:
          - path: /api
            pathType: Prefix
            backend:
              service:
                name: backend
                port:
                  name: http
          - path: /
            pathType: Prefix
            backend:
              service:
                name: frontend
                port:
                  name: http
```
```powershell
kubectl apply -f .
kubectl get ingress -n shop -w          # ADDRESS가 채워지면 Ctrl+C
kubectl describe ingress shop -n shop
```

---

## Step 3. 접속

### 3-1. 터널 (새 터미널, 켜둔 채로)
```powershell
minikube tunnel
```

### 3-2. curl로 확인
```powershell
curl.exe -s -H "Host: shop.local" http://127.0.0.1/ | Select-String message
curl.exe -s -H "Host: shop.local" http://127.0.0.1/api/info | Select-String message
curl.exe -s -X POST -d "hello from outside" -H "Host: shop.local" http://127.0.0.1/api/echo
```
✅ 예상 결과
```
  "message": "I am frontend",     ← /
  "message": "I am backend",      ← /api/info
```

### 3-3. ❓ 경로 매칭 실험
결과를 예상해 보고 확인하자.
```powershell
curl.exe -s -H "Host: shop.local" http://127.0.0.1/api | Select-String message       # Prefix: /api 자체는?
curl.exe -s -H "Host: shop.local" http://127.0.0.1/apix | Select-String message      # /apix는?
curl.exe -s -H "Host: shop.local" http://127.0.0.1/version
```

### 3-4. 브라우저로 접속
hosts 파일(`C:\Windows\System32\drivers\etc\hosts`, 관리자 권한 메모장)에 추가:
```
127.0.0.1 shop.local
```
http://shop.local 에 접속한다.

❓ **화면에 어떤 메시지가 보일까?** frontend 주황색 화면이 뜰 것 같지만, 화면 속 메시지를 잘 보자.

<details>
<summary>힌트와 해설</summary>

podinfo의 웹 화면(HTML)은 frontend가 주지만, 화면 안의 정보는 브라우저가 **JavaScript로 `api/info`를 다시 요청해서** 채운다. 그 요청은 `/api/...`이므로 Ingress가 **backend로** 보낸다. 그래서 frontend 화면에 backend의 메시지와 색이 섞여 보일 수 있다.

브라우저 개발자 도구(F12) → Network 탭에서 `info` 요청을 찾아보자. 응답의 hostname이 **backend 파드 이름**이다.

이게 경로 기반 라우팅에서 자주 겪는 혼란이다. **frontend가 자기 API 경로를 쓰는데 Ingress가 그걸 가로채면** 예상과 다르게 동작한다. 실무에서는 backend API를 `/api/v1/...`처럼 frontend와 겹치지 않는 경로로 설계하거나, 도메인을 나눈다(`api.shop.com`).

</details>

---

## Step 4. 실습: 트래픽 흐름 전체 그려보기

지금까지 만든 구조를 직접 확인해 보자.
```powershell
kubectl get ingress,svc,endpointslices -n shop
kubectl get pods -n shop -o wide
kubectl get svc -n ingress-nginx
```
아래 그림의 빈칸을 직접 채워보자.
```
브라우저
  │ http://shop.local/api/info
  ▼
127.0.0.1:80 (minikube tunnel)
  │
  ▼
ingress-nginx-controller 파드 (노드: ______)
  │ Host=shop.local, path=/api/info → Service: ______
  ▼
backend 파드 IP: ______ (노드: ______)
  │ (캐시 요청이면) Service: redis
  ▼
redis 파드 IP: ______
```
> 💡 ingress-nginx는 Service의 ClusterIP를 거치지 않고 **엔드포인트(파드 IP)로 바로** 보낸다. 그래서 `kubectl get endpointslices`의 IP가 실제 목적지다.

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| 모든 경로가 frontend로 감 | `/api` 규칙의 Service 이름이나 포트 오타 |
| `/api/info`가 404 | backend Service 포트가 9898인지 확인 (`port: name: http`) |
| 127.0.0.1 접속 안 됨 | `minikube tunnel` 실행 중인지 확인 |
| 브라우저에서 shop.local을 못 찾음 | hosts 파일 확인, 브라우저 캐시 |

---

## 🧹 정리
여기서 정리하지 않고 05로 넘어간다. 실습을 다 끝냈다면:
```powershell
kubectl delete ns shop
```
hosts 파일에 추가한 줄도 지운다.

---

## ✅ 체크리스트
- [ ] `/api` → backend, `/` → frontend Ingress 작성
- [ ] `minikube tunnel` + curl로 경로별 응답 확인
- [ ] `/api`, `/apix` 경로 매칭 결과 예상하고 확인
- [ ] 브라우저 접속, 화면 속 메시지가 backend인 이유 이해 (F12 Network 탭)
- [ ] 트래픽 흐름 그림 빈칸 채우기

## 다음 단계
➡️ [05-networkpolicy](../05-networkpolicy/guideline.md): "redis는 backend만 접근 가능"하게 네트워크 막기
