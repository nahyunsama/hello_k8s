# 04. Ingress: 경로별로 frontend와 backend 노출하기

> 00_podinfo/07에서는 **도메인별**로 나눴다(blue.podinfo.local, green.podinfo.local).
> 이번에는 **도메인 하나(shop.local)** 에서 **경로별**로 나눈다. 실제 웹 서비스에서 가장 흔한 구조다.
> ```
> shop.local/        → frontend
> shop.local/api/... → backend
> ```

> ⚠️ 01~03이 떠 있어야 한다. ingress 애드온도 필요하다.
> ```bash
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
```bash
cd ~/program/hello_k8s/01_multi-tier/04-ingress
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
```bash
kubectl apply -f .
kubectl get ingress -n shop -w          # ADDRESS가 채워지면 Ctrl+C
kubectl describe ingress shop -n shop
```

---

## Step 3. 접속

### 3-1. 접속 주소 확인
리눅스 + Docker 드라이버에서는 호스트에서 minikube 노드 IP로 바로 접속된다. Ingress 컨트롤러는 control-plane 노드의 80/443 포트에 붙어 있으니 **`minikube tunnel` 없이** `minikube ip`로 요청하면 된다.
```bash
minikube ip                       # 192.168.49.2
IP=$(minikube ip)                 # 이 터미널에서 계속 쓸 변수
```

### 3-2. curl로 확인
```bash
curl -s -H "Host: shop.local" http://$IP/ | grep message
curl -s -H "Host: shop.local" http://$IP/api/info | grep message
curl -s -X POST -d "hello from outside" -H "Host: shop.local" http://$IP/api/echo
```
✅ 예상 결과
```
  "message": "I am frontend",     ← /
  "message": "I am backend",      ← /api/info
```

### 3-3. ❓ 경로 매칭 실험
결과를 예상해 보고 확인하자.
```bash
curl -s -H "Host: shop.local" http://$IP/api | grep message       # Prefix: /api 자체는?
curl -s -H "Host: shop.local" http://$IP/apix | grep message      # /apix는?
curl -s -H "Host: shop.local" http://$IP/version
```

### 3-4. 브라우저로 접속
`/etc/hosts`에 추가 (root 권한 필요):
```bash
echo "$(minikube ip) shop.local" | sudo tee -a /etc/hosts
getent hosts shop.local            # 192.168.49.2 shop.local 이 나오면 OK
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
```bash
kubectl get ingress,svc,endpointslices -n shop
kubectl get pods -n shop -o wide
kubectl get svc -n ingress-nginx
```
아래 그림의 빈칸을 직접 채워보자.
```
브라우저
  │ http://shop.local/api/info
  ▼
192.168.49.2:80 (minikube 노드의 hostPort, `minikube ip`)
  │
  ▼
ingress-nginx-controller 파드 (노드: minikube, kubectl get pods -n ingress-nginx -o wide)
  │ Host=shop.local, path=/api/info → Service: backend
  ▼
backend 파드 IP: 10.244.1.3, 10.244.2.3 (노드: minikube-m02, minikube-m03)
  │ (캐시 요청이면) Service: redis
  ▼
redis 파드 IP: 10.244.1.4
```
> 💡 ingress-nginx는 Service의 ClusterIP를 거치지 않고 **엔드포인트(파드 IP)로 바로** 보낸다. 그래서 `kubectl get endpointslices`의 IP가 실제 목적지다.

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| 모든 경로가 frontend로 감 | `/api` 규칙의 Service 이름이나 포트 오타 |
| `/api/info`가 404 | backend Service 포트가 9898인지 확인 (`port: name: http`) |
| `$(minikube ip)` 접속 안 됨 | ingress 애드온이 켜져 있고 컨트롤러 파드가 Running인지 확인 (`kubectl get pods -n ingress-nginx`) |
| 브라우저에서 shop.local을 못 찾음 | `/etc/hosts` 확인 (`getent hosts shop.local`), 브라우저 캐시, 브라우저의 보안 DNS(DoH) 설정 |

---

## 🧹 정리

> ⚠️ **05로 넘어갈 거라면 아래 명령은 실행하지 않는다!**
> 05(NetworkPolicy)는 01~04가 떠 있는 상태에서 진행한다. 지금은 그대로 두고 바로 [05-networkpolicy](../05-networkpolicy/guideline.md)로 넘어가자.
> (이미 지웠다면 05의 **Step 0**에서 순서대로 다시 띄울 수 있다.)

여기서 실습을 그만할 때만 정리한다:
```bash
kubectl delete ns shop
```
`/etc/hosts`에 추가한 줄도 지운다: `sudo sed -i '/shop\.local/d' /etc/hosts`

---

## ✅ 체크리스트
- [x] `/api` → backend, `/` → frontend Ingress 작성
- [x] `curl -H "Host: shop.local" http://$(minikube ip)/...`로 경로별 응답 확인
- [x] `/api`, `/apix` 경로 매칭 결과 예상하고 확인
- [x] 브라우저 접속, 화면 속 메시지가 backend인 이유 이해 (F12 Network 탭)
- [x] 트래픽 흐름 그림 빈칸 채우기

## 다음 단계
➡️ [05-networkpolicy](../05-networkpolicy/guideline.md): "redis는 backend만 접근 가능"하게 네트워크 막기
