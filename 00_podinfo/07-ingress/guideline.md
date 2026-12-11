# 07. Ingress: 도메인 하나로 여러 서비스 노출하기

> 05에서 LoadBalancer로 외부에 노출해 봤다. 그런데 서비스가 10개라면 **LB도 10개**가 필요하다. 클라우드에서는 LB마다 돈이 든다.
> Ingress는 **입구 하나(L7 HTTP 프록시)** 를 두고, **도메인과 경로를 보고** 알맞은 Service로 나눠 보낸다.

---

## 0. 개념

### 구조
```
                        ┌──────────────── 클러스터 ────────────────┐
브라우저                 │                                           │
blue.podinfo.local  ──▶ │  Ingress Controller ──▶ Service podinfo ──▶ 파드들 (blue)
green.podinfo.local ──▶ │   (nginx 파드)    └──▶ Service podinfo-green ──▶ 파드들 (green)
                        │       ▲                                   │
                        │       │ 규칙을 읽음                         │
                        │   Ingress 리소스 (YAML)                    │
                        └───────────────────────────────────────────┘
```

| 구성 요소 | 정체 |
|---|---|
| **Ingress 리소스** | "이 도메인/경로는 이 Service로" 라는 **규칙 문서**. 이것만으로는 아무 일도 안 일어난다 |
| **Ingress Controller** | 규칙을 읽어서 **실제로 프록시를 하는 프로그램** (nginx, Traefik, HAProxy 등). 그냥 파드다 |
| **IngressClass** | 클러스터에 컨트롤러가 여러 개일 때 "이 Ingress는 어느 컨트롤러 담당인지" 지정 |

### L4 (Service) vs L7 (Ingress)
| | Service (LoadBalancer) | Ingress |
|---|---|---|
| 보는 정보 | IP, 포트 | **HTTP 도메인(Host), 경로(path), 헤더** |
| 할 수 있는 일 | 포트로 나눠 보내기 | 도메인/경로별 라우팅, TLS 종료, 리다이렉트, 카나리 |
| 프로토콜 | TCP/UDP 무엇이든 | HTTP/HTTPS |

### ⚠️ 알아둘 것: Ingress의 현재와 미래
- 가장 많이 쓰이던 컨트롤러 **ingress-nginx는 2026년 3월에 은퇴(유지보수 종료)** 했다고 Kubernetes 커뮤니티가 발표했다.
- 후속 표준은 **Gateway API**(`Gateway`, `HTTPRoute` 리소스)다. Ingress보다 표현력이 좋고 역할 분리가 명확하다.
- 그래도 **Ingress 개념은 Gateway API의 기초**이고 아직 많은 곳에서 쓰이니 먼저 익혀두자. 이 실습은 minikube의 `ingress` 애드온을 쓴다.

---

## Step 1. 준비

### Ingress 애드온 켜기
```bash
minikube addons enable ingress
kubectl get pods -A | grep ingress
kubectl get ingressclass
```
✅ 컨트롤러 파드가 `Running`이고, IngressClass가 하나 보인다.
```
NAME              CONTROLLER             PARAMETERS   AGE
nginx (default)   k8s.io/ingress-nginx   <none>       1m
```
🔍 컨트롤러는 `ingress-nginx` 네임스페이스에 있다. 그 Service 타입도 확인해 보자.
```bash
kubectl get svc -n ingress-nginx
```
minikube 애드온은 컨트롤러를 **NodePort** 타입으로 띄우고, 추가로 control-plane 노드(`minikube`, `192.168.49.2`)의 **80, 443 포트(hostPort)** 에 직접 붙인다. 그래서 리눅스에서는 `http://$(minikube ip)/`로 바로 Ingress에 들어갈 수 있다. 클라우드에서는 보통 LoadBalancer 타입으로 띄우고, 외부 LB → 컨트롤러 → 각 Service 순서로 트래픽이 흐른다.
> ⚠️ minikube 버전에 따라 컨트롤러 종류와 IngressClass 이름이 다를 수 있다. **여기 나온 NAME을 아래 YAML의 `ingressClassName`에 그대로 쓴다.** 이 가이드는 `nginx`를 기준으로 쓴다.

### 폴더 구조
```
07-ingress/
├── guideline.md
├── deployment.yaml          ← 02 복사 (blue)
├── service.yaml             ← 02 복사
├── deployment-green.yaml    ← Step 2
├── service-green.yaml       ← Step 2
├── ingress.yaml             ← Step 3
├── ingress-path.yaml        ← Step 5 (보너스)
├── service-canary.yaml      ← Step 6 (보너스)
└── ingress-canary.yaml      ← Step 6 (보너스)
```

### 파일 복사
```bash
cd ~/program/hello_k8s/00_podinfo
kubectl delete -f 06-scheduling/ --ignore-not-found
cd 07-ingress
cp ../02-probes/deployment.yaml .
cp ../02-probes/service.yaml .
cp deployment.yaml deployment-green.yaml
cp service.yaml service-green.yaml
```
> ⚠️ 02에서 넣은 `command: ["sh", "-c", ... sleep 30 ...]` 줄이 남아 있다면 지운다.

---

## Step 2. 앱 두 개 준비 (blue, green)

### `deployment.yaml` (blue): env만 수정
```yaml
          env:
            - name: PODINFO_UI_MESSAGE
              value: "I am BLUE"
            - name: PODINFO_UI_COLOR
              value: "#1565c0"
```

### `deployment-green.yaml`: 이름, 라벨, env 수정
`podinfo` → `podinfo-green`으로 바꿔야 할 곳이 **4군데**다. 하나라도 빠지면 blue와 섞인다.
```yaml
metadata:
  name: podinfo-green              # ① Deployment 이름
  namespace: lab
  labels:
    app: podinfo-green             # ② 
spec:
  replicas: 2
  selector:
    matchLabels:
      app: podinfo-green           # ③ selector
  template:
    metadata:
      labels:
        app: podinfo-green         # ④ 파드 라벨
    spec:
      containers:
        - name: podinfo
          # ...
          env:
            - name: PODINFO_UI_MESSAGE
              value: "I am GREEN"
            - name: PODINFO_UI_COLOR
              value: "#2e7d32"
```

### `service-green.yaml`: 이름과 selector 수정
```yaml
metadata:
  name: podinfo-green
  namespace: lab
spec:
  type: ClusterIP
  selector:
    app: podinfo-green
```

```bash
kubectl apply -f .
kubectl get deploy,svc -n lab
kubectl get endpointslices -n lab        # podinfo와 podinfo-green의 파드 IP가 서로 달라야 한다
```
❓ 만약 `service-green.yaml`의 selector를 `app: podinfo`로 둔 채로 apply했다면 어떤 일이 생길까?

---

## Step 3. Ingress 만들기: 도메인(Host)별 라우팅

📄 `ingress.yaml`
```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: podinfo
  namespace: lab
spec:
  ingressClassName: nginx                # Step 1에서 확인한 이름
  rules:
    - host: blue.podinfo.local           # 이 도메인으로 오면
      http:
        paths:
          - path: /
            pathType: Prefix             # / 로 시작하는 모든 경로
            backend:
              service:
                name: podinfo            # 이 Service로
                port:
                  name: http
    - host: green.podinfo.local
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: podinfo-green
                port:
                  name: http
```

```bash
kubectl apply -f ingress.yaml
kubectl get ingress -n lab -w
```
✅ 30초~1분 정도 지나면 ADDRESS에 노드 IP(`192.168.49.2`)가 채워진다. 컨트롤러가 규칙을 처리했다는 뜻이다. `Ctrl+C`로 빠져나온다.
```bash
kubectl describe ingress podinfo -n lab
```
✅ `describe`의 Rules에 Host, Path, Backend(파드 IP들)가 보인다.

---

## Step 4. 접속하기

### 4-1. 접속 주소 확인
05에서 본 것처럼 리눅스 + Docker 드라이버에서는 호스트에서 노드 IP로 바로 접속된다. **`minikube tunnel`은 필요 없다.** Ingress 컨트롤러가 떠 있는 control-plane 노드의 IP를 확인한다.
```bash
minikube ip                       # 192.168.49.2
IP=$(minikube ip)                 # 이 터미널에서 계속 쓸 변수
```
> 💡 컨트롤러는 control-plane 노드(`minikube`)의 80/443에만 붙어 있다. `192.168.49.3`(m02)으로 요청하면 응답이 없다. NodePort(`kubectl get svc -n ingress-nginx`의 `80:3xxxx`)로는 모든 노드에서 들어갈 수 있다.

### 4-2. curl로 Host 헤더를 바꿔서 요청
```bash
curl -s -H "Host: blue.podinfo.local" http://$IP/
curl -s -H "Host: green.podinfo.local" http://$IP/
curl -s -H "Host: unknown.local" http://$IP/
```
✅ 결과
- blue → `"message": "I am BLUE"`
- green → `"message": "I am GREEN"`
- unknown → **404 Not Found** (nginx 기본 응답. 규칙에 없는 도메인)

🔍 **같은 IP, 같은 포트(192.168.49.2:80)인데** 응답이 다르다. Ingress는 HTTP 요청의 `Host` 헤더를 보고 나눈다. 이게 L7이다.

### 4-3. 브라우저로 접속 (hosts 파일)
브라우저는 Host 헤더를 직접 못 바꾸니, 도메인이 minikube IP를 가리키도록 `/etc/hosts` 파일에 등록한다. (root 권한 필요)
```bash
echo "$(minikube ip) blue.podinfo.local green.podinfo.local podinfo.local" | sudo tee -a /etc/hosts
cat /etc/hosts                     # 맨 아래에 한 줄 추가된 것 확인
getent hosts blue.podinfo.local    # 192.168.49.2가 나오면 OK
```
`sudo vi /etc/hosts`(또는 `sudo nano /etc/hosts`)로 직접 열어서 아래 줄을 추가해도 된다.
```
192.168.49.2 blue.podinfo.local green.podinfo.local podinfo.local
```

http://blue.podinfo.local 과 http://green.podinfo.local 에 접속하면 파란 화면과 초록 화면이 각각 보인다.

> ⚠️ 실습이 끝나면 `/etc/hosts`에서 이 줄을 지우자: `sudo sed -i '/podinfo\.local/d' /etc/hosts`

### 4-4. 컨트롤러 내부 들여다보기
Ingress Controller는 결국 nginx다. Ingress 리소스를 읽어서 **nginx 설정 파일을 자동으로 만든다.**
```bash
kubectl get deploy -A | grep ingress          # 컨트롤러 Deployment 이름과 네임스페이스 확인
kubectl exec -n ingress-nginx deploy/ingress-nginx-controller -- cat /etc/nginx/nginx.conf | grep "server_name"
```
✅ `server_name blue.podinfo.local`, `server_name green.podinfo.local` 같은 줄이 보인다. 내가 쓴 YAML이 nginx 설정이 된 것이다.

로그도 보자. 요청할 때마다 한 줄씩 찍힌다.
```bash
kubectl logs -n ingress-nginx deploy/ingress-nginx-controller -f
```

---

## Step 5. (보너스) 경로(Path)별 라우팅 + rewrite

`podinfo.local/blue` → blue, `podinfo.local/green` → green으로 보내고 싶다.

그런데 그냥 보내면 podinfo는 `/blue`라는 경로를 모르니 **404**를 낸다. 그래서 앞부분을 떼고 보내는 **rewrite**가 필요하다.
```
요청:    podinfo.local/green/version
              ↓ rewrite (/green 떼기)
podinfo:  /version
```

📄 `ingress-path.yaml`
```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: podinfo-path
  namespace: lab
  annotations:
    nginx.ingress.kubernetes.io/rewrite-target: /$2      # 정규식 두 번째 그룹만 남기기
spec:
  ingressClassName: nginx
  rules:
    - host: podinfo.local
      http:
        paths:
          - path: /blue(/|$)(.*)
            pathType: ImplementationSpecific             # 정규식을 쓰려면 이 타입
            backend:
              service:
                name: podinfo
                port:
                  name: http
          - path: /green(/|$)(.*)
            pathType: ImplementationSpecific
            backend:
              service:
                name: podinfo-green
                port:
                  name: http
```
```bash
kubectl apply -f ingress-path.yaml
curl -s -H "Host: podinfo.local" http://$(minikube ip)/blue/
curl -s -H "Host: podinfo.local" http://$(minikube ip)/green/version
```
🔍 `annotations`의 `nginx.ingress.kubernetes.io/...`는 **nginx 컨트롤러 전용 기능**이다. 다른 컨트롤러로 바꾸면 동작하지 않는다. Ingress 표준이 부족해서 컨트롤러마다 어노테이션으로 기능을 확장했고, 이게 Gateway API가 나온 이유 중 하나다.

> ⚠️ 브라우저로 `/blue`에 접속하면 화면이 깨질 수 있다. podinfo UI가 CSS, JS 파일을 `/` 기준 경로로 요청하기 때문이다. 경로 기반 라우팅의 흔한 함정이다.

---

## Step 6. (보너스) 카나리 배포: 트래픽 일부만 새 버전으로

"blue.podinfo.local로 오는 요청의 **20%만** green으로 보내기"

### ⚠️ 함정: 카나리 전용 Service가 필요하다
`podinfo-green` Service는 이미 `ingress.yaml`에서 green.podinfo.local의 **메인 백엔드**로 쓰이고 있다. ingress-nginx는 다른 Ingress의 메인 백엔드로 쓰이는 Service를 카나리 백엔드로 지정하면 **카나리 설정을 무시한다.** 에러도 나지 않고 100% blue로만 간다. (실제로 해보면 40번 중 40번 BLUE가 나온다.)

그래서 같은 green 파드를 가리키는 **카나리 전용 Service**를 하나 더 만든다.

📄 `service-canary.yaml`
```yaml
apiVersion: v1
kind: Service
metadata:
  name: podinfo-canary
  namespace: lab
spec:
  type: ClusterIP
  selector:
    app: podinfo-green          # green 파드를 그대로 가리킨다
  ports:
    - name: http
      port: 80
      targetPort: http
```

📄 `ingress-canary.yaml`
```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: podinfo-canary
  namespace: lab
  annotations:
    nginx.ingress.kubernetes.io/canary: "true"
    nginx.ingress.kubernetes.io/canary-weight: "20"       # 20%
spec:
  ingressClassName: nginx
  rules:
    - host: blue.podinfo.local                            # 기존 Ingress와 같은 host
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: podinfo-canary          # 카나리 전용 Service
                port:
                  name: http
```
```bash
kubectl apply -f service-canary.yaml -f ingress-canary.yaml
for i in $(seq 1 100); do curl -s -H "Host: blue.podinfo.local" http://$(minikube ip)/ | jq -r .message; done | sort | uniq -c
```
✅ 대략 BLUE 80개, GREEN 20개 정도. 무작위라서 조금씩 다르다. `canary-weight`를 50, 100으로 바꿔서 비교해 보자.

❓ 해볼 만한 실험: `ingress-canary.yaml`의 backend를 `podinfo-green`으로 바꿔서 apply하고 다시 100번 요청해 보자. 위 함정을 직접 확인할 수 있다.

podinfo-green은 이미 main backend로 쓰고 있기 때문에 설정이 무시 당해서 blue 트래픽을 전부 blue로 보냄 (문제에 제시된 함정)

```bash
kubectl delete -f ingress-canary.yaml -f service-canary.yaml
```

---

## Step 7. (보너스) HTTPS (TLS)

### 자체 서명 인증서 만들기
리눅스에 기본으로 들어 있는 openssl을 쓴다. (`which openssl`로 확인. 없으면 `sudo dnf install openssl` / `sudo apt install openssl`)
```bash
openssl req -x509 -nodes -days 30 -newkey rsa:2048 \
  -keyout tls.key -out tls.crt -subj "/CN=blue.podinfo.local" \
  -addext "subjectAltName=DNS:blue.podinfo.local"

kubectl create secret tls podinfo-tls --cert=tls.crt --key=tls.key -n lab
```
> ⚠️ `tls.key`는 개인 키다. 실습용이라도 **Git에 커밋하지 말자.** 확인 후 바로 지우는 걸 추천한다.

### ingress.yaml에 TLS 추가
`spec:` 아래, `rules:`와 같은 들여쓰기로 추가:
```yaml
spec:
  ingressClassName: nginx
  tls:
    - hosts:
        - blue.podinfo.local
      secretName: podinfo-tls
  rules:
```
```bash
kubectl apply -f ingress.yaml
curl -sk https://blue.podinfo.local/      # -k: 자체 서명 인증서라 검증 생략
curl -s -o /dev/null -w "%{http_code} -> %{redirect_url}\n" http://blue.podinfo.local/
```
> 💡 `/etc/hosts`를 수정하지 않았다면 `--resolve`로 도메인을 minikube IP에 연결해서 요청할 수 있다.
> ```bash
> curl -sk --resolve blue.podinfo.local:443:$(minikube ip) https://blue.podinfo.local/
> curl -s -o /dev/null -w "%{http_code} -> %{redirect_url}\n" --resolve blue.podinfo.local:80:$(minikube ip) http://blue.podinfo.local/
> ```
✅ HTTPS로 응답한다. HTTP로 요청하면 **308 리다이렉트**로 HTTPS로 보낸다. (nginx 컨트롤러는 TLS가 설정되면 기본으로 리다이렉트한다.)

🔍 **TLS 종료(termination)**: 암호화는 Ingress Controller에서 풀리고, 컨트롤러에서 파드까지는 평문 HTTP다. 그래서 앱은 인증서를 신경 쓸 필요가 없다.

정리:
```bash
rm tls.key tls.crt
kubectl delete secret podinfo-tls -n lab
```

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| `kubectl get ingress`의 ADDRESS가 비어 있음 | 컨트롤러가 아직 처리 전이거나, `ingressClassName`이 틀림 |
| 404 Not Found (nginx 화면) | Host나 path가 규칙과 안 맞음. `curl -H "Host: ..."` 확인 |
| 503 Service Temporarily Unavailable | Service에 Ready인 파드가 없음. `kubectl get endpointslices` |
| 502 Bad Gateway | Service의 `targetPort`가 틀렸거나 앱이 응답 못 함 |
| `$(minikube ip)` 접속 자체가 안 됨 | 컨트롤러 파드가 Running인지 확인 (`kubectl get pods -n ingress-nginx`). control-plane IP(`192.168.49.2`)로 요청했는지 확인 |
| 브라우저에서 도메인을 못 찾음 | `/etc/hosts` 확인 (`getent hosts blue.podinfo.local`). 브라우저의 보안 DNS(DoH)가 켜져 있으면 `/etc/hosts`를 무시할 수 있다 |
| blue와 green이 섞여서 나옴 | green의 Deployment/Service 라벨과 selector 확인 |
| 카나리 비율이 0%로 동작 | 카나리 백엔드 Service가 다른 Ingress의 메인 백엔드로도 쓰이고 있음 → 전용 Service 사용 |

---

## 🧹 정리
```bash
kubectl delete -f . --ignore-not-found
```
- `/etc/hosts`에 추가한 줄 삭제: `sudo sed -i '/podinfo\.local/d' /etc/hosts`

---

## ✅ 체크리스트
- [x] ingress 애드온 켜고 컨트롤러 파드와 IngressClass 확인
- [x] blue, green 앱 두 개 배포 (라벨 4군데 주의)
- [x] 도메인별 Ingress 작성, `describe ingress` 확인
- [x] `curl -H "Host: ..." http://$(minikube ip)/`로 도메인별 응답 확인
- [x] 규칙에 없는 도메인은 404인 것 확인
- [x] `/etc/hosts` 등록 후 브라우저로 접속
- [x] 컨트롤러의 nginx.conf에서 내 규칙 찾기
- [x] (보너스) 경로별 라우팅 + rewrite
- [x] (보너스) 카나리 20% 배포
- [x] (보너스) TLS 적용, HTTP → HTTPS 리다이렉트 확인

## 다음 단계
➡️ [08-kustomize](../08-kustomize/guideline.md): 폴더마다 복사한 중복 YAML을 base/overlay로 정리하기
