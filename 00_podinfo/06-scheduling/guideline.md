# 06. 스케줄링: 멀티 노드에서 파드 배치 조절하기 ⭐

> 노드가 3개라서 할 수 있는 실습이다.
> 지금까지는 스케줄러가 알아서 파드를 노드에 배치했다. 이번에는 **"같은 노드에 몰리지 마"**, **"이 노드에만 가"**, **"이 노드는 피해"** 같은 규칙을 직접 걸어보고, 노드를 비우거나(drain) 꺼버렸을 때 무슨 일이 일어나는지 본다.

---

## 0. 개념

### 스케줄러는 어떻게 노드를 고르나
```
새 파드 생성 (nodeName 비어 있음)
      │
      ▼
① 필터링: 못 가는 노드 제외
   - requests를 수용할 여유가 없는 노드 (03에서 본 Insufficient cpu)
   - nodeSelector / nodeAffinity 불일치
   - 견딜 수 없는 taint가 있는 노드
   - podAntiAffinity 위반
      │
      ▼
② 점수 매기기: 남은 노드 중 가장 좋은 곳
   - 자원 여유, 분산 정도, preferred 규칙 ...
      │
      ▼
③ 파드의 nodeName에 노드 이름 기록 → 그 노드의 kubelet이 실행
```

### 오늘 배울 도구들

| 도구 | 한 줄 요약 | 방향 |
|---|---|---|
| `nodeSelector` | "이 라벨이 붙은 노드에만 가" | 파드 → 노드 (끌어당김) |
| `nodeAffinity` | nodeSelector의 고급판 (or 조건, 선호도) | 파드 → 노드 |
| `podAntiAffinity` | "이 파드들과 같은 노드에 있지 마" | 파드 ↔ 파드 |
| `podAffinity` | "이 파드들과 같은 노드에 있어" | 파드 ↔ 파드 |
| `topologySpreadConstraints` | "노드마다 개수 차이를 N개 이하로" | 파드 ↔ 파드 |
| **taint / toleration** | 노드가 "나한테 오지 마"라고 밀어냄. 견딜 수 있는 파드만 옴 | 노드 → 파드 (밀어냄) |

### `required`와 `preferred`
| | `requiredDuringScheduling...` | `preferredDuringScheduling...` |
|---|---|---|
| 의미 | **반드시** 지켜야 함 | **가능하면** 지켜줘 |
| 못 지키면 | 파드가 `Pending` | 그냥 다른 곳에 배치 |

> 💡 이름 끝의 `IgnoredDuringExecution`은 "이미 실행 중인 파드는 규칙이 바뀌어도 옮기지 않는다"는 뜻이다.

---

## Step 1. 준비

### 폴더 구조
```
06-scheduling/
├── guideline.md
├── deployment.yaml     ← 02 복사 후 단계별로 수정
├── service.yaml        ← 02 복사
└── pdb.yaml            ← Step 8
```

### 파일 복사
```powershell
cd C:\Users\hamna\Documents\hello_k8s\00_podinfo
kubectl delete -f 05-service-types\ --ignore-not-found
cd 06-scheduling
Copy-Item ..\02-probes\deployment.yaml .
Copy-Item ..\02-probes\service.yaml .
kubectl apply -f .
kubectl rollout status deploy/podinfo -n lab
```
> ⚠️ 02에서 넣은 `command: ["sh", "-c", ... sleep 30 ...]` 줄이 남아 있다면 지운다.

### 노드별 파드 개수를 세는 명령어
이번 실습 내내 쓴다.
```powershell
kubectl get pods -n lab -l app=podinfo -o custom-columns=NODE:.spec.nodeName --no-headers | Group-Object | Select-Object Name, Count
```
> 💡 자주 쓰니 함수로 만들어 두면 편하다. 이 PowerShell 창에서만 유효하다.
> ```powershell
> function Get-PodSpread { kubectl get pods -n lab -l app=podinfo -o custom-columns=NODE:.spec.nodeName --no-headers | Group-Object | Select-Object Name, Count }
> Get-PodSpread
> ```

### 노드 정보 확인
```powershell
kubectl get nodes --show-labels
kubectl describe nodes | Select-String -Pattern "^Name:|Taints:"
```
🔍 노드마다 `kubernetes.io/hostname=<노드이름>` 라벨이 자동으로 붙어 있다. 이번 실습의 핵심 라벨이다.
🔍 minikube의 control-plane 노드(`minikube`)에는 taint가 없어서 일반 파드도 올라간다. 실제 운영 클러스터는 보통 `node-role.kubernetes.io/control-plane:NoSchedule` taint로 막아둔다.

---

## Step 2. 기본 동작 관찰

```powershell
kubectl scale deploy podinfo -n lab --replicas=6
Get-PodSpread
kubectl scale deploy podinfo -n lab --replicas=3
```
🔍 아무 규칙이 없어도 스케줄러는 **기본적으로 어느 정도 분산**시킨다. 하지만 보장은 아니다. 노드 자원 상황에 따라 한쪽에 몰릴 수도 있다.

---

## Step 3. podAntiAffinity: "같은 노드에 두 개 이상 있지 마"

`deployment.yaml`의 파드 템플릿 `spec:` 바로 아래(`containers:`와 같은 들여쓰기)에 추가:
```yaml
  template:
    metadata:
      labels:
        app: podinfo
    spec:
      affinity:                                       # ← 추가 시작
        podAntiAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
            - labelSelector:
                matchLabels:
                  app: podinfo                        # 이 라벨을 가진 파드와
              topologyKey: kubernetes.io/hostname     # 같은 hostname(=같은 노드)에 있지 마
                                                      # ← 추가 끝
      containers:
        - name: podinfo
```

```powershell
kubectl apply -f deployment.yaml
kubectl rollout status deploy/podinfo -n lab --timeout=90s
```

### ❓ 롤아웃이 끝나지 않는다면?
아마 이렇게 멈춰 있을 것이다.
```powershell
kubectl get pods -n lab -o wide
```
```
podinfo-<새해시>-xxxxx   0/1   Pending   ...   <none>
podinfo-<옛해시>-aaaaa   1/1   Running   ...   minikube
podinfo-<옛해시>-bbbbb   1/1   Running   ...   minikube-m02
podinfo-<옛해시>-ccccc   1/1   Running   ...   minikube-m03
```
```powershell
kubectl describe pod <Pending파드> -n lab
```
```
0/3 nodes are available: 3 node(s) didn't match pod anti-affinity rules.
```
**왜 이렇게 될까?** 직접 생각해 보자. (힌트: 02에서 배운 롤링 업데이트의 `maxSurge=1`, `maxUnavailable=0`)

<details>
<summary>정답 보기</summary>

- 롤링 업데이트는 새 파드를 **먼저 1개 더** 띄운다(maxSurge=1).
- 그런데 노드 3개에 이미 podinfo가 하나씩 있다. 옛 파드도 `app: podinfo` 라벨을 갖고 있으니, 새 파드가 갈 수 있는 노드가 없다.
- 옛 파드를 먼저 지우면 자리가 나겠지만, `maxUnavailable=0`이라 지울 수 없다.
- **교착 상태(deadlock)** 다.

해결 방법:
1. `preferred`로 바꾸기 (아래 Step 3-2)
2. 롤링 업데이트 전략을 `maxSurge: 0`, `maxUnavailable: 1`로 바꾸기 (먼저 지우고 띄우기)
3. 노드 수보다 replicas를 적게 유지하기

</details>

해결 2를 적용해 보자. `deployment.yaml`의 `spec:`(Deployment spec, `replicas`와 같은 들여쓰기)에 추가:
```yaml
spec:
  replicas: 3
  strategy:                    # ← 추가
    rollingUpdate:
      maxSurge: 0              # 추가로 띄우지 말고
      maxUnavailable: 1        # 하나씩 먼저 지우고 새로 띄워라
  selector:
```
```powershell
kubectl apply -f deployment.yaml
kubectl rollout status deploy/podinfo -n lab
Get-PodSpread
```
✅ 노드마다 정확히 1개씩.

### 3-1. 노드보다 많이 띄우면?
```powershell
kubectl scale deploy podinfo -n lab --replicas=4
kubectl get pods -n lab -o wide
```
✅ 4번째 파드는 `Pending`이다. `required`는 **절대 규칙**이다.
```powershell
kubectl scale deploy podinfo -n lab --replicas=3
```

### 3-2. `preferred`로 바꾸기
`affinity` 블록을 이렇게 바꾼다.
```yaml
      affinity:
        podAntiAffinity:
          preferredDuringSchedulingIgnoredDuringExecution:
            - weight: 100                             # 1~100, 선호 강도
              podAffinityTerm:
                labelSelector:
                  matchLabels:
                    app: podinfo
                topologyKey: kubernetes.io/hostname
```
```powershell
kubectl apply -f deployment.yaml
kubectl scale deploy podinfo -n lab --replicas=5
Get-PodSpread
```
✅ 5개 모두 뜬다. 가능한 만큼 흩어지고, 남는 건 어딘가에 겹친다.

### 🔍 실무에서는
- "웹 서버 파드는 노드 하나가 죽어도 다 같이 죽지 않게" → **preferred anti-affinity**가 흔하다.
- "DB replica는 무조건 다른 노드(또는 다른 가용 영역)에" → **required**
- `topologyKey`를 `topology.kubernetes.io/zone`으로 바꾸면 **가용 영역(AZ) 단위**로 분산된다. 클라우드에서 많이 쓴다.

---

## Step 4. topologySpreadConstraints: "골고루 퍼져"

anti-affinity는 "겹치지 마"라서 **개수가 늘어나면 표현력이 부족**하다. 6개를 2/2/2로 나누고 싶다면 topology spread를 쓴다.

`affinity:` 블록을 **지우고** 그 자리에 추가:
```yaml
    spec:
      topologySpreadConstraints:
        - maxSkew: 1                              # 노드 간 개수 차이를 최대 1까지만
          topologyKey: kubernetes.io/hostname     # 노드 단위로
          whenUnsatisfiable: DoNotSchedule        # 못 지키면 배치하지 마 (= required)
          labelSelector:
            matchLabels:
              app: podinfo
      containers:
```
```powershell
kubectl apply -f deployment.yaml
kubectl rollout status deploy/podinfo -n lab

kubectl scale deploy podinfo -n lab --replicas=6
Get-PodSpread          # 2 / 2 / 2

kubectl scale deploy podinfo -n lab --replicas=7
Get-PodSpread          # 3 / 2 / 2

kubectl scale deploy podinfo -n lab --replicas=3
```
🔍 `whenUnsatisfiable: ScheduleAnyway`로 바꾸면 `preferred`처럼 동작한다.

> ⚠️ 이미 배치된 파드는 다시 옮기지 않는다. replicas를 **줄일 때** 어느 파드가 지워지느냐에 따라 분포가 틀어질 수 있다. 다시 맞추려면 `kubectl rollout restart`.

---

## Step 5. nodeSelector: "이 노드에만 가"

### 노드에 라벨 붙이기
```powershell
kubectl label node minikube-m02 tier=backend
kubectl get nodes -L tier                # tier 라벨을 열로 보기
```

`topologySpreadConstraints:` 블록을 **지우고** 그 자리에 추가:
```yaml
    spec:
      nodeSelector:
        tier: backend
      containers:
```
```powershell
kubectl apply -f deployment.yaml
kubectl rollout status deploy/podinfo -n lab
Get-PodSpread
```
✅ 3개 모두 `minikube-m02`에 있다.

### ❓ 라벨을 떼면 실행 중인 파드는 어떻게 될까?
```powershell
kubectl label node minikube-m02 tier-          # 이름 뒤에 - 를 붙이면 삭제
kubectl get pods -n lab -o wide
```
✅ **그대로 살아 있다.** `IgnoredDuringExecution`의 의미다. 하지만 새 파드는 갈 곳이 없다.
```powershell
kubectl delete pod -n lab -l app=podinfo --wait=false
kubectl get pods -n lab -o wide            # 새 파드들이 Pending
```
다시 라벨을 붙이면 Pending이 풀린다.
```powershell
kubectl label node minikube-m02 tier=backend
kubectl get pods -n lab -o wide
```

### 5-1. (참고) nodeAffinity
nodeSelector로는 "A **또는** B", "이 라벨이 **없는** 노드" 같은 조건을 못 쓴다. 그럴 때 nodeAffinity를 쓴다.
```yaml
      affinity:
        nodeAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
            nodeSelectorTerms:
              - matchExpressions:
                  - key: tier
                    operator: In             # In, NotIn, Exists, DoesNotExist, Gt, Lt
                    values: ["backend", "frontend"]
```

### 원복
`nodeSelector` 블록을 지우고:
```powershell
kubectl apply -f deployment.yaml
kubectl label node minikube-m02 tier-
```

---

## Step 6. Taint & Toleration: "이 노드는 오지 마"

nodeSelector는 **파드가 노드를 고르는 것**이고, taint는 **노드가 파드를 밀어내는 것**이다.

### 6-1. NoSchedule taint
```powershell
kubectl taint node minikube-m03 dedicated=db:NoSchedule
kubectl describe node minikube-m03 | Select-String Taints
kubectl get pods -n lab -o wide
```
❓ m03에 이미 떠 있던 podinfo 파드는 어떻게 됐을까?

✅ **그대로 있다.** `NoSchedule`은 "**새로** 오지 마"일 뿐이다.

```powershell
kubectl rollout restart deploy/podinfo -n lab
kubectl rollout status deploy/podinfo -n lab
Get-PodSpread
```
✅ 새 파드들은 m03을 피한다.

### 6-2. Toleration 추가: "나는 그 taint 견딜 수 있어"
```yaml
    spec:
      tolerations:
        - key: dedicated
          operator: Equal
          value: db
          effect: NoSchedule
      containers:
```
```powershell
kubectl apply -f deployment.yaml
kubectl rollout status deploy/podinfo -n lab
Get-PodSpread
```
❓ toleration을 넣었으니 이제 파드가 **m03으로 몰려갈까?**

✅ 아니다. m03에 **갈 수도 있게** 됐을 뿐이다. toleration은 "허락"이지 "끌어당김"이 아니다.

> 💡 **전용 노드 만들기 공식**: "DB 파드만 m03에, 그리고 m03에는 DB 파드만"
> = m03에 **taint**(다른 파드 차단) + DB 파드에 **toleration**(차단 통과) + **nodeSelector**(m03으로 끌어당김)

### 6-3. NoExecute taint: "지금 있는 파드도 나가"
```powershell
# 터미널 A
kubectl get pods -n lab -o wide -w

# 터미널 B
kubectl taint node minikube-m02 maintenance=true:NoExecute
```
✅ m02에 있던 podinfo 파드가 **즉시 쫓겨나고** 다른 노드에 새로 뜬다.

🔍 그런데 kube-system의 `kindnet`, `kube-proxy` 파드는 m02에 그대로 있다.
```powershell
kubectl get pods -n kube-system -o wide | Select-String m02
kubectl get ds kube-proxy -n kube-system -o jsonpath='{.spec.template.spec.tolerations}'
```
DaemonSet 파드들은 **모든 taint를 견디도록**(`operator: Exists`) 설정돼 있다. 노드 네트워크를 담당하니 쫓겨나면 안 되기 때문이다.

### 원복
```powershell
kubectl taint node minikube-m02 maintenance=true:NoExecute-
kubectl taint node minikube-m03 dedicated=db:NoSchedule-
kubectl describe nodes | Select-String -Pattern "^Name:|Taints:"     # 전부 <none>
```
`deployment.yaml`에서 `tolerations` 블록도 지우고 apply한다.

---

## Step 7. Drain: 노드 점검하기 ⭐

노드의 OS를 업데이트하거나 재부팅해야 할 때, 그 노드의 파드를 **안전하게 다른 노드로 옮기는** 작업이다.

> ⚠️ 시작 전에 `deployment.yaml`에 Step 3~6의 블록(`affinity`, `topologySpreadConstraints`, `nodeSelector`, `tolerations`)이 **모두 지워진 상태**인지 확인한다. `strategy` 블록은 남겨둬도 된다.
> ```powershell
> kubectl apply -f deployment.yaml
> kubectl rollout restart deploy/podinfo -n lab
> kubectl rollout status deploy/podinfo -n lab
> Get-PodSpread                            # 노드마다 1개씩 있는지 확인
> ```

### 7-1. cordon: "새 파드 받지 마"
```powershell
kubectl cordon minikube-m02
kubectl get nodes
```
✅ m02의 STATUS가 `Ready,SchedulingDisabled`. 기존 파드는 그대로 있다.

### 7-2. drain: "새 파드 받지 말고, 있는 파드도 내보내"
```powershell
# 터미널 A
kubectl get pods -n lab -o wide -w

# 터미널 B
kubectl drain minikube-m02 --ignore-daemonsets --delete-emptydir-data
```
| 옵션 | 이유 |
|---|---|
| `--ignore-daemonsets` | DaemonSet 파드(kindnet, kube-proxy)는 어차피 그 노드 전용이라 옮길 수 없다. 무시하고 진행 |
| `--delete-emptydir-data` | `emptyDir` 볼륨을 쓰는 파드가 있으면 그 데이터는 사라진다. 그래도 진행 |

✅ 예상 출력
```
node/minikube-m02 already cordoned
Warning: ignoring DaemonSet-managed Pods: kube-system/kindnet-xxxxx, kube-system/kube-proxy-xxxxx
evicting pod lab/podinfo-xxxxx-yyyyy
evicting pod kube-system/metrics-server-xxxxx     ← m02에 있었다면
pod/podinfo-xxxxx-yyyyy evicted
pod/metrics-server-xxxxx evicted
node/minikube-m02 drained
```
🔍 drain은 **네임스페이스와 상관없이 그 노드의 파드를 전부** 내보낸다. metrics-server, ingress 컨트롤러처럼 다른 사람(다른 팀)의 파드도 포함된다. 그래서 실무에서는 모든 팀이 PDB를 잘 설정해 두는 게 중요하다(Step 8).
```powershell
Get-PodSpread          # m02에는 0개
```

### 7-3. uncordon: 점검 끝, 다시 받아줘
```powershell
kubectl uncordon minikube-m02
kubectl get nodes
Get-PodSpread
```
❓ 파드들이 m02로 **다시 돌아왔을까?**

✅ **안 돌아온다.** 스케줄러는 **새 파드를 배치할 때만** 동작한다. 이미 실행 중인 파드를 다시 분배하지는 않는다.
```powershell
kubectl rollout restart deploy/podinfo -n lab   # 새로 배치시켜 분산
kubectl rollout status deploy/podinfo -n lab
Get-PodSpread
```
> 💡 이걸 자동으로 해주는 도구로 **Descheduler**가 있다.

### 7-4. (보너스) topology spread와 drain의 함정
Step 4의 `topologySpreadConstraints`(`DoNotSchedule`)를 다시 넣고 apply한 뒤, 노드마다 1개씩인지 확인하고 m02를 drain해 보자.
```powershell
kubectl drain minikube-m02 --ignore-daemonsets --delete-emptydir-data
kubectl get pods -n lab -o wide
kubectl describe pod <Pending파드> -n lab
```
✅ 쫓겨난 파드가 **`Pending`** 이 된다.
```
0/3 nodes are available: 1 node(s) were unschedulable, 2 node(s) didn't match pod topology spread constraints.
```
🔍 **왜?** cordon된 m02도 분산 계산에는 **"파드 0개인 노드"로 포함**된다. 남은 두 노드 중 어디에 넣어도 `2 / 1 / 0`이 되어 차이(skew)가 2가 된다. `maxSkew: 1` 위반이다.

drain 때문에 **서비스 용량이 줄어든 채로** 점검이 끝날 때까지 기다리게 되는 셈이다. uncordon하면 Pending이 풀린다.

**해결**: taint가 있는 노드(cordon도 내부적으로 taint를 건다)를 분산 계산에서 빼도록 설정한다.
```yaml
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: DoNotSchedule
          nodeTaintsPolicy: Honor          # ← 추가
          labelSelector:
            matchLabels:
              app: podinfo
```
uncordon → apply → 다시 drain해 보면, 이번에는 쫓겨난 파드가 다른 노드로 정상 배치된다.

실험이 끝나면 uncordon하고 `topologySpreadConstraints` 블록을 다시 지운다.

---

## Step 8. PodDisruptionBudget(PDB): "한 번에 너무 많이 죽이지 마"

drain은 파드를 **eviction(퇴거)** 방식으로 내보낸다. PDB는 이 퇴거에 **"최소 N개는 살아 있어야 해"** 라는 제한을 건다.

📄 `pdb.yaml`
```yaml
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: podinfo
  namespace: lab
spec:
  minAvailable: 2            # 최소 2개는 항상 Ready 상태로 유지
  selector:
    matchLabels:
      app: podinfo
```
```powershell
kubectl apply -f pdb.yaml
kubectl get pdb -n lab
```
✅ 예상 결과
```
NAME      MIN AVAILABLE   MAX UNAVAILABLE   ALLOWED DISRUPTIONS
podinfo   2               N/A               1
```
🔍 `ALLOWED DISRUPTIONS: 1` = 3개 중 2개는 지켜야 하니 **지금 1개까지만** 퇴거할 수 있다.

### 8-1. PDB가 drain을 막는 것 보기
`minAvailable`을 `3`으로 바꿔서 하나도 못 빼게 만든다.
```yaml
  minAvailable: 3
```
```powershell
kubectl apply -f pdb.yaml
kubectl get pdb -n lab                 # ALLOWED DISRUPTIONS: 0

kubectl drain minikube-m02 --ignore-daemonsets --delete-emptydir-data
```
✅ drain이 끝나지 않고 계속 재시도한다.
```
evicting pod lab/podinfo-xxxxx-yyyyy
error when evicting pods/"podinfo-xxxxx-yyyyy" -n "lab" (will retry after 5s): Cannot evict pod as it would violate the pod's disruption budget.
```
`Ctrl+C`로 중단하고:
```powershell
kubectl uncordon minikube-m02
```

### 🔍 PDB가 막는 것과 못 막는 것
| 막는다 (자발적 중단) | 못 막는다 (비자발적 중단) |
|---|---|
| `kubectl drain` | 노드 장애, 전원 꺼짐 |
| 클러스터 오토스케일러의 노드 축소 | OOMKilled |
| Eviction API를 쓰는 도구들 | `kubectl delete pod` (Eviction이 아니라 직접 삭제) |

> 💡 실무에서 `minAvailable`을 replicas와 같게 두면 **노드 점검이 영원히 막힌다.** 클러스터 업그레이드가 멈추는 흔한 원인이다. 보통 `maxUnavailable: 1` 정도로 둔다.

`pdb.yaml`을 `minAvailable: 2`로 되돌려 둔다.

---

## Step 9. (보너스) 진짜 노드 장애: 노드 끄기

drain은 **예고된** 중단이다. 노드가 **갑자기** 죽으면 어떻게 될까?

> ⚠️ minikube 노드를 껐다 켜는 실습이다. 드물게 노드가 제대로 안 돌아올 수 있으니, 다른 실습을 다 끝낸 뒤 해보자. 문제가 생기면 `minikube start`로 복구한다.

```powershell
minikube node list                        # 노드 목록 확인
Get-PodSpread                             # m02에 파드가 있는지 확인

# 터미널 A
kubectl get nodes -w

# 터미널 B
kubectl get pods -n lab -o wide -w

# 터미널 C: m02 노드 끄기
minikube node stop m02
```
> 💡 `minikube node` 명령에는 K8s 노드 이름(`minikube-m02`)이 아니라 **짧은 이름(`m02`)** 을 쓴다.
✅ 관찰 순서
1. **약 40초 뒤** 노드 m02가 `NotReady`가 된다. (kubelet의 신호가 끊김)
2. m02의 파드는 한동안 **그대로 `Running`으로 보인다.** API 서버는 노드와 연락이 끊겼을 뿐, 파드가 죽었는지 모르기 때문이다.
3. **약 5분 뒤** 파드가 `Terminating`이 되고, 다른 노드에 새 파드가 뜬다.

🔍 **왜 5분이나 걸릴까?** 노드가 NotReady가 되면 `node.kubernetes.io/unreachable` taint(NoExecute)가 붙는다. 그리고 모든 파드에는 이 taint를 **300초 동안 견디는** toleration이 기본으로 들어 있다.
```powershell
kubectl get pod <아무파드> -n lab -o jsonpath='{.spec.tolerations}'
```
```json
[{"effect":"NoExecute","key":"node.kubernetes.io/not-ready","operator":"Exists","tolerationSeconds":300},
 {"effect":"NoExecute","key":"node.kubernetes.io/unreachable","operator":"Exists","tolerationSeconds":300}]
```
잠깐 네트워크가 끊긴 것일 수도 있으니 5분은 기다려 주는 것이다. 빨리 옮기고 싶은 앱이라면 `tolerationSeconds`를 직접 줄여서 설정할 수 있다.

> 💡 replicas가 3이고 Service가 있으니, 이 5분 동안에도 **readiness 덕분에 트래픽은 살아 있는 파드로만** 간다. 노드가 NotReady가 되면 그 노드의 파드도 엔드포인트에서 빠지기 때문이다.

복구:
```powershell
minikube node start m02
kubectl get nodes                          # 3개 모두 Ready 확인
```

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| `didn't match pod anti-affinity rules` | required anti-affinity를 만족하는 노드 없음. 노드 수와 replicas 확인 |
| `didn't match Pod's node affinity/selector` | 라벨이 붙은 노드가 없음. `kubectl get nodes -L <키>` |
| `had untolerated taint` | 노드 taint를 견딜 toleration이 없음 |
| `doesn't satisfy spread constraint` | topology spread 위반 |
| 롤링 업데이트가 Pending에서 멈춤 | required anti-affinity + maxSurge 교착. `strategy` 조정 |
| drain이 끝나지 않음 | PDB의 ALLOWED DISRUPTIONS가 0 |
| uncordon했는데 파드가 안 돌아옴 | 정상. `rollout restart`로 재배치 |

---

## 🧹 정리
```powershell
kubectl delete -f .
kubectl uncordon minikube-m02
kubectl label node minikube-m02 tier-
kubectl describe nodes | Select-String -Pattern "^Name:|Taints:"     # 전부 <none>인지 확인
kubectl get nodes -L tier                                            # tier 라벨 없는지 확인
```
> ⚠️ 노드 라벨과 taint는 **네임스페이스를 지워도 남는다.** 노드는 클러스터 전체 리소스이기 때문이다. 꼭 직접 지우자.

---

## ✅ 체크리스트
- [ ] 노드별 파드 개수 세는 명령어(`Get-PodSpread`) 준비
- [ ] ① required anti-affinity → 롤링 업데이트 교착 → `strategy`로 해결
- [ ] ① replicas 4 → `Pending` 확인 → preferred로 바꿔서 비교
- [ ] ② topologySpreadConstraints로 2/2/2, 3/2/2 분산
- [ ] ③ nodeSelector로 m02에만 배치, 라벨을 떼도 기존 파드는 유지되는 것 확인
- [ ] ④ NoSchedule taint → 기존 파드 유지, 새 파드는 피함
- [ ] ④ toleration은 "허락"이지 "끌어당김"이 아님을 확인
- [ ] ④ NoExecute taint → 즉시 퇴거, DaemonSet은 남는 것 확인
- [ ] ⑤ cordon → drain → uncordon, 파드가 자동으로 돌아오지 않는 것 확인
- [ ] ⑥ PDB로 drain이 막히는 것 확인
- [ ] (보너스) topology spread + drain 함정
- [ ] (보너스) 노드 끄기 → NotReady → 5분 뒤 재배치
- [ ] 정리: 노드 라벨, taint, cordon 원복

## 다음 단계
➡️ [07-ingress](../07-ingress/guideline.md): 도메인으로 여러 서비스를 외부에 노출하기
