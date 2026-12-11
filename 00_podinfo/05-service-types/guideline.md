# 05. Service 타입 비교: 클러스터 밖에서 접속하기

> 지금까지는 `ClusterIP`(클러스터 내부 전용)와 `port-forward`(디버깅용 임시 터널)만 써왔다.
> 이번에는 **실제로 서비스를 밖으로 여는 방법**인 NodePort와 LoadBalancer를 써보고, StatefulSet에서 쓰게 될 Headless Service까지 살펴본다.

---

## 0. 개념

### Service 타입 4가지 (+ Headless)

| 타입 | 접근 범위 | 주소 | 주 용도 |
|---|---|---|---|
| **ClusterIP** (기본) | 클러스터 내부만 | 가상 IP (`10.x.x.x`) | 서비스끼리 내부 통신 |
| **NodePort** | 노드 IP로 외부에서 | `<노드IP>:30000~32767` | 간단한 외부 노출, 테스트 |
| **LoadBalancer** | 외부 로드밸런서로 | 외부 IP | 클라우드에서 실제 서비스 노출 |
| **ExternalName** | - | DNS 별칭 (CNAME) | 외부 서비스를 내부 이름으로 부르기 |
| **Headless** (`clusterIP: None`) | 클러스터 내부 | IP 없음 → DNS가 **파드 IP들**을 직접 반환 | StatefulSet, 파드를 하나씩 직접 찾아야 할 때 |

### 타입들은 서로 포함 관계다 ⭐
```
LoadBalancer  =  외부 LB  +  NodePort  +  ClusterIP
NodePort      =              NodePort  +  ClusterIP
ClusterIP     =                           ClusterIP
```
LoadBalancer를 만들면 NodePort와 ClusterIP도 자동으로 생긴다. 외부 LB가 노드들의 NodePort로 트래픽을 보내는 구조다.

### ⚠️ 이 환경(Linux + Docker 드라이버)의 특징
minikube 노드들은 Docker 브리지 네트워크(`minikube`, `192.168.49.x`)에 컨테이너로 떠 있다. 리눅스에서는 이 브리지가 **호스트에 바로 붙어 있어서** 노드 IP로 바로 접속된다. 그래서:
- NodePort: 호스트에서 `curl http://192.168.49.x:30080`으로 바로 접속된다. (Windows/macOS의 Docker 드라이버는 이게 안 돼서 `minikube service` 터널이 필요하다.)
- LoadBalancer: 외부 LB를 만들어 줄 주체가 없으니 `minikube tunnel`이 LB 흉내를 내준다.

```bash
minikube ip                      # control-plane 노드 IP (192.168.49.2)
kubectl get nodes -o wide        # INTERNAL-IP 열에서 노드 3개의 IP 확인
```

---

## Step 1. 준비

### 폴더 구조
```
05-service-types/
├── guideline.md
├── deployment.yaml          ← 02 복사
├── service.yaml             ← 02 복사 (ClusterIP)
├── service-nodeport.yaml    ← Step 2
├── service-lb.yaml          ← Step 3
└── service-headless.yaml    ← Step 4
```

### 파일 복사
```bash
cd ~/program/hello_k8s/00_podinfo
kubectl delete -f 04-config-secret/ --ignore-not-found
cd 05-service-types
cp ../02-probes/deployment.yaml .
cp ../02-probes/service.yaml .
kubectl apply -f .
kubectl rollout status deploy/podinfo -n lab
```
> ⚠️ 02에서 넣은 `command: ["sh", "-c", ... sleep 30 ...]` 줄이 남아 있다면 지운다.

> 💡 같은 파드들(`app: podinfo`) 앞에 **Service를 여러 개** 붙일 것이다. Service는 라벨로 파드를 고르기만 하니까 몇 개든 붙일 수 있다.

---

## Step 2. NodePort

📄 `service-nodeport.yaml`
```yaml
apiVersion: v1
kind: Service
metadata:
  name: podinfo-nodeport
  namespace: lab
spec:
  type: NodePort
  selector:
    app: podinfo
  ports:
    - name: http
      port: 80               # ClusterIP로 들어올 때 포트
      targetPort: http       # 파드 포트 (9898)
      nodePort: 30080        # 노드에서 열릴 포트 (생략하면 30000~32767 중 자동 배정)
```

```bash
kubectl apply -f service-nodeport.yaml
kubectl get svc -n lab
```
✅ 예상 결과
```
NAME               TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)
podinfo            ClusterIP   10.x.x.x        <none>        80/TCP
podinfo-nodeport   NodePort    10.y.y.y        <none>        80:30080/TCP
```
🔍 NodePort인데도 **CLUSTER-IP가 있다.** 포함 관계 그대로다.

### 2-1. "클러스터 밖" 클라이언트 준비
리눅스 호스트(내 PC)는 K8s 노드도 파드도 아니면서 노드 IP(`192.168.49.x`)로 바로 접속할 수 있다. 즉 **호스트의 터미널이 그대로 "클러스터 밖" 클라이언트**다.
```bash
docker network ls | grep minikube                 # minikube 브리지 네트워크 확인
ip route | grep 192.168.49                        # 호스트에서 이 대역으로 가는 경로가 있다
```
> 💡 요청이 응답 없이 멈출 때를 대비해 `curl`에는 항상 `-m 3`(3초 타임아웃)을 붙이자.

### 2-2. 노드 3개로 접속해 보기
```bash
curl -s -m 3 http://192.168.49.2:30080 | grep hostname
curl -s -m 3 http://192.168.49.3:30080 | grep hostname
curl -s -m 3 http://192.168.49.4:30080 | grep hostname
```
✅ **노드 3개 모두** 30080 포트로 응답한다.
> 💡 Service를 만든 **직후 몇 초 동안**은 일부 노드가 응답하지 않을 수 있다. 노드마다 kube-proxy가 iptables 규칙을 쓰는 데 시간이 조금 걸린다.

### 2-3. 파드가 없는 노드로 접속하면? ⭐
```bash
kubectl scale deploy podinfo -n lab --replicas=1
kubectl get pods -n lab -o wide          # 파드가 어느 노드에 있는지 확인
```
파드가 **없는** 노드의 IP로 접속해 보자.
```bash
curl -s -m 3 http://<파드가없는노드IP>:30080 | grep hostname
```
❓ 응답이 올까?

✅ 온다. NodePort는 **모든 노드**에 열리고, 파드가 없는 노드는 iptables 규칙으로 **파드가 있는 노드로 다시 전달**한다. 01에서 본 Service iptables 규칙에 NodePort 규칙이 하나 더 붙는 것이다.
```bash
minikube ssh -n minikube-m02 -- "sudo iptables -t nat -S KUBE-NODEPORTS"
```

### 2-4. (보너스) `externalTrafficPolicy: Local`
`service-nodeport.yaml`의 `spec:` 아래에 추가:
```yaml
  externalTrafficPolicy: Local
```
```bash
kubectl apply -f service-nodeport.yaml
curl -s -m 3 http://192.168.49.2:30080 | grep hostname
curl -s -m 3 http://192.168.49.3:30080 | grep hostname
curl -s -m 3 http://192.168.49.4:30080 | grep hostname
```
✅ 이제 **파드가 있는 노드만** 응답하고, 없는 노드는 아무 응답이 없다(타임아웃).

> ⚠️ **왜 호스트(클러스터 밖)에서 테스트할까?** `minikube ssh`로 노드 안에서 curl하거나 파드 안에서 curl하면, 그 요청은 "클러스터 내부에서 온 트래픽"으로 취급된다. 그러면 `Local`이어도 kube-proxy가 다른 노드의 파드로 보내줘서 차이가 안 보인다. `Local`은 **진짜 외부에서 들어온 트래픽**에만 적용된다.

| | `Cluster` (기본) | `Local` |
|---|---|---|
| 파드 없는 노드로 들어오면 | 다른 노드로 전달 | 버림 |
| 클라이언트 IP | 노드 IP로 바뀜 (SNAT) | **원래 클라이언트 IP 유지** |
| 노드 간 추가 이동(hop) | 있을 수 있음 | 없음 |

실무에서 "앱 로그에 진짜 클라이언트 IP가 찍혀야 한다"면 `Local`을 쓴다. 대신 LB가 파드 있는 노드로만 보내도록 헬스체크가 필요하다.

원복:
```bash
# service-nodeport.yaml에서 externalTrafficPolicy 줄 삭제
kubectl apply -f service-nodeport.yaml
kubectl scale deploy podinfo -n lab --replicas=3
```

### 2-5. 브라우저로 접속
```bash
minikube service podinfo-nodeport -n lab --url
```
✅ 리눅스 + Docker 드라이버에서는 터널 없이 `http://192.168.49.2:30080` 같은 **노드 IP 주소가 바로** 출력된다. 브라우저에서 http://192.168.49.2:30080 으로 접속하면 된다. (`minikube service podinfo-nodeport -n lab`처럼 `--url` 없이 실행하면 브라우저를 열어준다.)

🔍 port-forward와 다른 점: port-forward는 파드 하나에 붙지만, 이 주소는 **NodePort로 들어가서 Service 로드밸런싱을 탄다.** 터미널에서 여러 번 요청해 보면 hostname이 바뀐다.
```bash
for i in $(seq 1 6); do curl -s -m 3 http://192.168.49.2:30080/ | jq -r .hostname; done
```
> 💡 `jq`가 없다면 `sudo dnf install jq`(Fedora) / `sudo apt install jq`(Ubuntu)로 설치하거나, `| grep hostname`으로 대신한다.

---

## Step 3. LoadBalancer

📄 `service-lb.yaml`
```yaml
apiVersion: v1
kind: Service
metadata:
  name: podinfo-lb
  namespace: lab
spec:
  type: LoadBalancer
  selector:
    app: podinfo
  ports:
    - name: http
      port: 8080             # 외부 LB가 받는 포트
      targetPort: http
```

```bash
kubectl apply -f service-lb.yaml
kubectl get svc podinfo-lb -n lab
```
✅ 예상 결과
```
NAME         TYPE           CLUSTER-IP   EXTERNAL-IP   PORT(S)
podinfo-lb   LoadBalancer   10.z.z.z     <pending>     8080:3xxxx/TCP
```
🔍 관찰 포인트
- `EXTERNAL-IP`가 `<pending>`이다. **외부 LB를 만들어 줄 주체가 없기 때문**이다. AWS, GCP 같은 클라우드에서는 클라우드 컨트롤러가 진짜 LB를 만들고 IP를 채워 넣는다.
- PORT에 `8080:3xxxx`가 있다. **NodePort가 자동으로 생겼다.**

### 3-1. `minikube tunnel`로 LB 흉내 내기
**새 터미널**을 열고 실행한 뒤 켜둔다. 호스트에 라우팅 규칙을 추가해야 해서 **sudo 비밀번호**를 물어볼 수 있다.
```bash
minikube tunnel
```
원래 터미널에서:
```bash
kubectl get svc podinfo-lb -n lab -w
```
✅ `EXTERNAL-IP`가 채워진다. 리눅스에서는 보통 **Service의 CLUSTER-IP와 같은 `10.x.x.x` 주소**가 들어간다. `minikube tunnel`이 호스트에 "Service 대역(`10.96.0.0/12`)은 minikube 노드(`192.168.49.2`)로 보내라"는 경로를 추가해 주기 때문이다. (Windows/macOS에서는 `127.0.0.1`로 채워진다.)
```bash
ip route | grep 10.96                        # 터널이 추가한 경로 확인
LB_IP=$(kubectl get svc podinfo-lb -n lab -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
echo $LB_IP
curl -s -m 3 http://$LB_IP:8080/
```
브라우저에서 `http://<EXTERNAL-IP>:8080` 으로도 접속해 보자.

터널 터미널에서 `Ctrl+C`로 끄면 다시 `<pending>`으로 돌아간다.

> 💡 온프레미스나 베어메탈 클러스터에서는 **MetalLB** 같은 도구가 이 역할을 한다. minikube에도 `metallb` 애드온이 있다.

---

## Step 4. Headless Service

📄 `service-headless.yaml`
```yaml
apiVersion: v1
kind: Service
metadata:
  name: podinfo-headless
  namespace: lab
spec:
  clusterIP: None            # ← 이게 Headless의 전부
  selector:
    app: podinfo
  ports:
    - name: http
      port: 9898
      targetPort: http
```

```bash
kubectl apply -f service-headless.yaml
kubectl get svc -n lab
```
✅ `podinfo-headless`의 CLUSTER-IP가 `None`이다.

### DNS 비교
```bash
kubectl run dns -n lab --image=busybox:1.36 --rm -it --restart=Never -- sh
```
busybox 안에서:
```sh
nslookup podinfo              # 일반 ClusterIP Service
nslookup podinfo-headless     # Headless Service
exit
```
✅ 예상 결과
```
Name:   podinfo.lab.svc.cluster.local
Address: 10.x.x.x              ← 가상 IP 하나

Name:   podinfo-headless.lab.svc.cluster.local
Address: 10.244.0.5            ← 파드 IP가 여러 개 그대로
Address: 10.244.1.6
Address: 10.244.2.7
```

### 🔍 언제 쓰나?
- **로드밸런싱 없이** 클라이언트가 파드 목록을 직접 받아서 고르고 싶을 때 (gRPC 클라이언트 측 로드밸런싱 등)
- **StatefulSet**과 함께 써서 `postgres-0.postgres`처럼 **파드마다 고정 DNS 이름**을 줄 때 → 4단계(PostgreSQL)에서 직접 쓴다.

---

## Step 5. 전체 비교

```bash
kubectl get svc -n lab -o wide
kubectl get endpointslices -n lab
```
Service가 4개인데 **엔드포인트(파드 IP)는 전부 같다.** Service는 "같은 파드들을 어떤 방식으로 노출할지"만 정하는 것이다.

| 내가 원하는 것 | 선택 |
|---|---|
| 클러스터 안에서 다른 앱이 부르게 | ClusterIP |
| 잠깐 내 PC에서 확인 | `kubectl port-forward` |
| 간단히 외부 공개 (테스트, 사내망) | NodePort |
| 클라우드에서 정식 외부 공개 (L4) | LoadBalancer |
| 도메인과 경로로 여러 서비스 공개 (L7) | **Ingress** → 07에서 |
| 파드 하나하나를 이름으로 찾기 | Headless |

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| `provided port is already allocated` | 다른 Service가 같은 `nodePort`를 사용 중 |
| `nodePort: Invalid value` | 30000~32767 범위를 벗어남 |
| `EXTERNAL-IP`가 계속 `<pending>` | `minikube tunnel` 실행 중인지 확인 |
| `192.168.49.x:30080` 접속이 멈춤(타임아웃) | `externalTrafficPolicy: Local`이고 그 노드에 파드가 없음. 또는 Service를 막 만들어서 iptables 규칙이 아직 안 써짐 |
| `minikube tunnel`이 `sudo` 비밀번호를 물어봄 | 호스트 라우팅 테이블을 바꾸느라 필요하다. 비밀번호를 입력하고 터미널을 켜둔다 |
| `port-forward`가 `address already in use`로 실패 | 이전 port-forward나 터널이 포트를 잡고 있다. `ss -ltnp \| grep ':8080 '`로 PID를 찾아 `kill <PID>`. 터널과 port-forward는 항상 `Ctrl+C`로 끄자 |

---

## 🧹 정리
```bash
kubectl delete -f .
```
`minikube tunnel` 터미널도 `Ctrl+C`로 종료한다.

---

## ✅ 체크리스트
- [x] NodePort 만들고 CLUSTER-IP도 함께 생긴 것 확인
- [x] 노드 3개 모두 30080으로 응답하는 것 확인
- [x] 파드가 없는 노드로도 접속되는 것 확인, `KUBE-NODEPORTS` 규칙 보기
- [x] (보너스) `externalTrafficPolicy: Local`과 비교
- [x] 노드 IP(`minikube service --url`)로 브라우저 접속, hostname이 바뀌는 것 확인
- [x] LoadBalancer `<pending>` 확인 → `minikube tunnel`로 EXTERNAL-IP 받기
- [x] Headless Service로 nslookup 결과 비교

## 다음 단계
➡️ [06-scheduling](../06-scheduling/guideline.md): 멀티 노드에서 파드 배치를 내 마음대로 조절하기 ⭐
