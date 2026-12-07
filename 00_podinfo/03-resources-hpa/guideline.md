# 03. 리소스(requests/limits)와 HPA 오토스케일링

> 01부터 `resources:` 블록을 써왔지만 의미는 제대로 실험해 보지 않았다.
> 이번에는 **requests와 limits가 실제로 무슨 일을 하는지** 확인하고, 부하에 따라 파드 수가 자동으로 늘어나는 **HPA**까지 해본다.

---

## 0. 개념

### requests vs limits

| | requests | limits |
|---|---|---|
| 의미 | "최소 이만큼은 보장해 줘" | "이 이상은 못 써" |
| 누가 보나 | **스케줄러**: 이만큼 여유 있는 노드에 배치 | **kubelet과 커널(cgroup)**: 실행 중에 제한 |
| HPA | 사용률(%) 계산의 **기준값** | - |

### CPU와 메모리는 초과했을 때 반응이 다르다 ⭐

| | CPU limit 초과 | 메모리 limit 초과 |
|---|---|---|
| 결과 | **느려진다** (throttling) | **죽는다** (OOMKilled) |
| 이유 | CPU는 나눠 쓸 수 있는 자원이라 시간을 덜 준다 | 메모리는 뺏을 수 없어서 프로세스를 강제 종료한다 |

> 💡 외우는 법: **"CPU는 조이고, 메모리는 죽인다."**

### QoS 클래스
requests/limits 설정 방식에 따라 K8s가 파드에 등급을 매긴다. 노드 메모리가 부족해지면 **낮은 등급부터 쫓겨난다**(eviction).

| QoS | 조건 | 쫓겨나는 순서 |
|---|---|---|
| **Guaranteed** | 모든 컨테이너가 requests = limits (CPU, 메모리 둘 다) | 마지막 |
| **Burstable** | requests는 있는데 limits와 다르거나 일부만 설정 | 중간 |
| **BestEffort** | requests/limits 둘 다 없음 | **제일 먼저** |

### 단위
| 표기 | 의미 |
|---|---|
| `100m` | 0.1 CPU 코어 (m = 1/1000) |
| `1` | 1 CPU 코어 |
| `64Mi` | 64 × 1024² 바이트 (메비바이트) |
| `64M` | 64 × 1000² 바이트 (메가바이트). `Mi`와 다르니 주의 |

---

## Step 1. 준비

### metrics-server 켜기 (HPA와 `kubectl top`에 필요)
```powershell
minikube addons enable metrics-server
kubectl get pods -n kube-system -l k8s-app=metrics-server   # Running 확인
```
켠 직후에는 1~2분 정도 지나야 수치가 나온다.
```powershell
kubectl top nodes
```
✅ 노드 3개의 CPU와 메모리 사용량이 보이면 준비 완료. `error: Metrics API not available`이 나오면 조금 더 기다린다.

### 폴더 구조
```
03-resources-hpa/
├── guideline.md
├── deployment.yaml     ← 02 복사
├── service.yaml        ← 02 복사
├── memory-hog.yaml     ← Step 3
├── cpu-hog.yaml        ← Step 4
└── hpa.yaml            ← Step 6
```

### 02 파일 복사
```powershell
cd C:\Users\hamna\Documents\hello_k8s\00_podinfo
kubectl delete -f 02-probes\ --ignore-not-found
cd 03-resources-hpa
Copy-Item ..\02-probes\deployment.yaml .
Copy-Item ..\02-probes\service.yaml .
```
> ⚠️ 02의 Step 6에서 넣은 `command: ["sh", "-c", ... sleep 30 ...]` 줄이 남아 있다면 지운다. startupProbe는 남겨둬도 된다.

```powershell
kubectl apply -f .
kubectl rollout status deploy/podinfo -n lab
```

---

## Step 2. 현재 상태 관찰

```powershell
kubectl top pods -n lab
kubectl describe node minikube-m02
```
`describe node` 출력의 아래쪽에서 이 부분을 찾아보자.
```
Allocated resources:
  Resource           Requests     Limits
  --------           --------     ------
  cpu                ...m (..%)   ...m (..%)
  memory             ...Mi (..%)  ...Mi (..%)
```
🔍 관찰 포인트
- `top`은 **실제 사용량**이다. podinfo는 가벼워서 CPU 몇 m, 메모리 십몇 Mi 정도일 것이다.
- `describe node`의 Requests는 **예약량의 합계**다. 스케줄러는 실제 사용량이 아니라 이 값을 보고 배치한다.

QoS 클래스도 확인해 보자.
```powershell
kubectl get pods -n lab -o custom-columns=NAME:.metadata.name,QOS:.status.qosClass
```
❓ podinfo는 `requests ≠ limits`이니 어떤 클래스일까? 예상해 보고 확인하자.

- Bustable Class, 'kubectl get pods -n lab -o custom-columes=NAME:.metadata.name, QOS:.status.qosClass' 에 나온다.

---

## Step 3. 실습 ① 메모리 limit 초과 → OOMKilled

podinfo는 메모리를 많이 쓰지 않으니, 메모리를 일부러 먹는 테스트 파드를 따로 띄운다. (K8s 공식 문서의 예제와 같은 방식)

📄 `memory-hog.yaml`
```yaml
apiVersion: v1
kind: Pod
metadata:
  name: memory-hog
  namespace: lab
spec:
  containers:
    - name: stress
      image: polinux/stress
      resources:
        requests:
          memory: 50Mi
        limits:
          memory: 100Mi          # 최대 100Mi까지만 허용
      command: ["stress"]
      args: ["--vm", "1", "--vm-bytes", "250M", "--vm-hang", "1"]   # 250M을 쓰려고 시도
```

```powershell
kubectl apply -f memory-hog.yaml
kubectl get pod memory-hog -n lab -w
```
✅ 예상 결과
```
memory-hog   0/1   ContainerCreating   0
memory-hog   0/1   OOMKilled           0
memory-hog   0/1   OOMKilled           1
memory-hog   0/1   CrashLoopBackOff    1
```
원인 확인:
```powershell
kubectl describe pod memory-hog -n lab
```
`Last State` 부분:
```
Last State:     Terminated
  Reason:       OOMKilled
  Exit Code:    137          ← 128 + 9(SIGKILL), 강제 종료됐다는 뜻
```

### 🔍 정리
- 메모리 limit을 넘으면 **커널이 바로 프로세스를 죽인다.** 경고도 유예도 없다.
- 실무에서 `Exit Code: 137`이나 `OOMKilled`가 보이면 → 메모리 limit이 너무 작거나 메모리 누수다.
- Java처럼 힙 크기를 따로 설정하는 앱은 **힙 설정 < 컨테이너 메모리 limit**이 되도록 맞춰야 한다.

```powershell
kubectl delete -f memory-hog.yaml
```

---

## Step 4. 실습 ② CPU limit 초과 → 죽지 않고 느려진다

📄 `cpu-hog.yaml`
```yaml
apiVersion: v1
kind: Pod
metadata:
  name: cpu-hog
  namespace: lab
spec:
  containers:
    - name: stress
      image: polinux/stress
      resources:
        requests:
          cpu: 100m
        limits:
          cpu: 200m              # 최대 0.2코어
      command: ["stress"]
      args: ["--cpu", "2"]       # 2코어를 꽉 채우려고 시도
```

```powershell
kubectl apply -f cpu-hog.yaml
kubectl get pod cpu-hog -n lab          # Running, RESTARTS 0
```
1분 정도 기다린 뒤:
```powershell
kubectl top pod cpu-hog -n lab
```
✅ 2코어(2000m)를 쓰려고 해도 **약 200m 근처에서 멈춘다.** 파드는 죽지 않는다.

### 🔍 정리
- CPU limit은 **천장**이다. 넘으면 커널이 CPU 시간을 덜 준다(throttling).
- 그래서 CPU limit을 너무 낮게 잡으면 앱이 **죽지는 않는데 이유 없이 느려진다.** 원인 찾기가 더 어렵다.
- 그래서 실무에서는 "CPU는 requests만 걸고 limit은 안 건다"는 운영 방식도 많이 쓴다. 정답은 없고, 팀 정책에 따라 다르다.

```powershell
kubectl delete -f cpu-hog.yaml
```

---

## Step 5. 실습 ③ requests가 너무 크면 → Pending

requests는 **스케줄링 기준**이라고 했다. 노드에 없는 만큼을 요구하면 어떻게 될까?

```powershell
kubectl get nodes -o custom-columns=NAME:.metadata.name,CPU:.status.allocatable.cpu,MEM:.status.allocatable.memory
```
노드의 할당 가능한 CPU 수를 확인한 다음, `deployment.yaml`의 CPU requests를 **노드 CPU보다 크게** 바꿔본다.

> 💡 이 환경(WSL2 + Docker)에서는 노드마다 **PC의 CPU 전체(예: 22코어)** 가 보인다. minikube 노드가 PC 자원을 나눠 쓰는 구조라서 그렇다. 그래서 넉넉하게 100코어를 요구해 보자.

```yaml
            requests:
              cpu: "100"      # ← 50m에서 100코어로 변경
              memory: 64Mi
            limits:
              cpu: "100"      # ← limits도 requests 이상이어야 한다
              memory: 128Mi
```
```powershell
kubectl apply -f deployment.yaml
kubectl get pods -n lab
kubectl describe pod <Pending인파드> -n lab
```
✅ 새 파드가 `Pending`에 머물고, Events에 이런 메시지가 보인다.
```
0/3 nodes are available: 3 Insufficient cpu.
```
🔍 실제 CPU 사용량은 거의 0인데도, **요구량**이 노드 용량을 넘으면 아무 데도 배치되지 않는다. 롤링 업데이트도 멈추고 옛 파드 3개는 계속 서비스한다. 02에서 배운 것과 같은 원리다.

원복:
```powershell
# deployment.yaml을 다시 cpu: 50m / 200m으로 되돌린 뒤
kubectl apply -f deployment.yaml
kubectl rollout status deploy/podinfo -n lab
```

---

## Step 6. 실습 ④ HPA: 부하에 따라 파드 수 자동 조절 ⭐

### HPA 동작 원리
```
metrics-server ──(15초마다 파드 CPU 사용량)──▶ HPA 컨트롤러
                                               │
           원하는 파드 수 = 현재 파드 수 × (현재 사용률 / 목표 사용률)
                                               │
                                               ▼
                                  Deployment의 replicas 변경
```
**사용률(%) = 실제 CPU 사용량 / requests.** 그래서 requests가 없으면 HPA가 동작하지 않는다.

예: requests `50m`, 목표 `50%`라면 → 파드당 평균 25m을 넘으면 늘리고, 밑돌면 줄인다.

### 6-1. deployment.yaml에서 `replicas` 지우기
01에서 배운 것: `apply`하면 파일의 `replicas` 값으로 되돌아간다. HPA가 늘려놓은 파드 수를 **apply할 때마다 3으로 되돌려버리는** 충돌이 생긴다.

```yaml
spec:
  replicas: 3        # ← 이 줄 삭제
  selector:
```
> 💡 이미 떠 있는 Deployment는 지금 replicas 3을 유지한다. 이후로는 HPA가 이 값을 관리한다.

### 6-2. HPA 작성

📄 `hpa.yaml`
```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: podinfo
  namespace: lab
spec:
  scaleTargetRef:              # 누구의 replicas를 조절할지
    apiVersion: apps/v1
    kind: Deployment
    name: podinfo
  minReplicas: 2
  maxReplicas: 8
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 50   # 파드 평균 CPU 사용률 50% 유지가 목표
```

```powershell
kubectl apply -f deployment.yaml -f hpa.yaml   # 폴더 전체(-f .)를 쓰면 memory-hog, cpu-hog도 다시 뜬다
kubectl get hpa -n lab
```
✅ 예상 결과 (처음 **1~2분 정도는 `<unknown>`** 이다. metrics-server가 새 파드의 수치를 모으는 시간이다)
```
NAME      REFERENCE            TARGETS       MINPODS   MAXPODS   REPLICAS
podinfo   Deployment/podinfo   cpu: 4%/50%   2         8         3
```
❓ 사용률이 낮으니 잠시 뒤 replicas가 어떻게 될까? 바로 줄지 않는다면 왜일까? (힌트: 6-4)

### 6-3. 부하 주기

**터미널 A**: HPA 관찰
```powershell
kubectl get hpa -n lab -w
```
**터미널 B**: 파드 관찰
```powershell
kubectl get pods -n lab -w
```
**터미널 C**: 부하 발생기 띄우기 (podinfo에 쉬지 않고 요청을 보내는 파드)
```powershell
kubectl create deployment load -n lab --image=busybox:1.36 --replicas=2 -- sh -c "while true; do wget -q -O- http://podinfo > /dev/null; done"
```

✅ 1~2분 안에 터미널 A의 TARGETS가 50%를 넘고, REPLICAS가 단계적으로 늘어난다.
```
podinfo   Deployment/podinfo   cpu: 255%/50%   2   8   3
podinfo   Deployment/podinfo   cpu: 255%/50%   2   8   6
podinfo   Deployment/podinfo   cpu: 255%/50%   2   8   8
```
안 늘어나면 부하를 더 준다.
```powershell
kubectl scale deploy load -n lab --replicas=5
```

어떤 노드에 퍼졌는지도 보자.
```powershell
kubectl get pods -n lab -l app=podinfo -o wide
kubectl top pods -n lab
```

### 6-4. 부하 멈추기 → 축소
```powershell
kubectl delete deploy load -n lab
```
✅ 사용률은 바로 떨어지지만 **파드 수는 약 5분 동안 그대로**다. 그 뒤에 `minReplicas`(2)까지 줄어든다.

🔍 **왜 바로 안 줄어들까?** 부하가 잠깐 끊겼다가 다시 오는 상황(flapping)에 대비해서, 줄이는 쪽은 기본으로 **5분 동안 지켜본 뒤** 결정한다(scale-down stabilization window). 늘리는 쪽은 바로 반응한다.

```powershell
kubectl describe hpa podinfo -n lab   # Events에서 확장/축소 기록 확인
```

### 6-5. (보너스) 축소 속도 바꾸기
`hpa.yaml`의 `spec` 아래에 추가:
```yaml
  behavior:
    scaleDown:
      stabilizationWindowSeconds: 30   # 5분 → 30초
```
다시 부하를 줬다가 멈추고 차이를 비교해 보자.

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| `kubectl top`: `Metrics API not available` | metrics-server가 아직 안 떴거나 막 켜짐. 1~2분 대기 |
| HPA TARGETS가 계속 `<unknown>` | ① metrics-server 문제 ② **Deployment에 CPU requests가 없음** |
| HPA가 늘린 파드가 apply 후 3개로 돌아감 | `deployment.yaml`에 `replicas`가 남아 있음 |
| `OOMKilled`, `Exit Code: 137` | 메모리 limit 초과 |
| `Pending` + `Insufficient cpu/memory` | requests를 수용할 노드가 없음 |
| 앱이 이유 없이 느림 | CPU limit throttling 의심. `kubectl top`으로 limit 근처인지 확인 |

---

## 🧹 정리
```powershell
kubectl delete deploy load -n lab --ignore-not-found
kubectl delete -f . --ignore-not-found
```

---

## ✅ 체크리스트
- [x] metrics-server 켜고 `kubectl top nodes` 확인
- [x] `describe node`에서 Requests 합계와 `top`의 실제 사용량 비교
- [x] QoS 클래스 예상하고 확인
- [x] ① memory-hog → `OOMKilled`, `Exit Code 137` 확인
- [x] ② cpu-hog → 죽지 않고 200m 근처에서 멈추는 것 확인
- [x] ③ requests를 노드보다 크게 → `Pending`, `Insufficient cpu` 확인
- [x] ④ `replicas` 지우고 HPA 적용
- [x] ④ 부하를 줘서 파드가 늘어나는 것 확인
- [x] ④ 부하를 멈추고 약 5분 뒤 줄어드는 것 확인
- [x] (보너스) `behavior`로 축소 속도 바꾸기

## 다음 단계
➡️ [04-config-secret](../04-config-secret/guideline.md): ConfigMap과 Secret으로 설정 주입하기
