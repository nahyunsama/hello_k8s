# 02. ServiceMonitor로 podinfo 메트릭 수집하기

> 01에서는 클러스터 메트릭이 **알아서** 수집되고 있었다. 내 앱은 어떨까?
> Prometheus에게 "이 Service 뒤의 파드들도 긁어 가"라고 알려주는 리소스가 **ServiceMonitor**다.
> 그리고 **한 군데 함정**이 있다. 직접 겪어보자.

> ⚠️ 01-install(kube-prometheus-stack)이 설치돼 있어야 한다.

---

## 0. 개념

### ServiceMonitor 동작 방식
```
ServiceMonitor ──selector(라벨)──▶ Service(app=podinfo) ──▶ 엔드포인트(파드 IP들)
      │                                                          ▲
      ▼                                                          │
Prometheus Operator가 Prometheus 설정을 자동으로 갱신 → Prometheus가 15초마다 scrape
```
Prometheus 설정 파일을 직접 고치지 않는다. **ServiceMonitor YAML만 만들면** Operator가 알아서 설정에 넣는다.

### podinfo의 메트릭
| 메트릭 | 타입 | 라벨 |
|---|---|---|
| `http_requests_total` | Counter | `status` (200, 500 ...) |
| `http_request_duration_seconds` | Histogram | `method`, `path`, `status` |
| `go_*`, `process_*` | - | Go 런타임, 프로세스 정보 |

podinfo는 일부러 에러와 지연을 만드는 API도 있다.
| API | 동작 |
|---|---|
| `GET /status/500` | 500 에러 응답 |
| `GET /delay/2` | 2초 후 응답 |

---

## Step 1. podinfo 준비

### 폴더 구조
```
03_observability/
└── 02-servicemonitor/
    ├── guideline.md
    ├── deployment.yaml       ← 00_podinfo/02-probes 복사
    ├── service.yaml          ← 00_podinfo/02-probes 복사 후 라벨 추가
    └── servicemonitor.yaml   ← Step 3
```
```powershell
cd C:\Users\hamna\Documents\hello_k8s\03_observability\02-servicemonitor
kubectl apply -f ..\..\00_podinfo\namespace.yaml
Copy-Item ..\..\00_podinfo\02-probes\deployment.yaml .
Copy-Item ..\..\00_podinfo\02-probes\service.yaml .
```
> ⚠️ 00_podinfo/02-probes를 아직 안 했다면 파일이 없다. 그럴 때는 `01-basic-deploy`에서 복사해도 된다(probe만 없다).
> ⚠️ 02-probes에서 넣은 `command: ["sh", "-c", ... sleep 30 ...]` 줄이 남아 있다면 지운다.

### Service에 라벨 추가
ServiceMonitor는 **Service의 라벨**로 대상을 찾는다. 지금 service.yaml에는 라벨이 없다. `metadata`에 추가하자.
```yaml
metadata:
  name: podinfo
  namespace: lab
  labels:                 # ← 추가
    app: podinfo
```
```powershell
kubectl apply -f .
kubectl rollout status deploy/podinfo -n lab
```

### /metrics 직접 보기
```powershell
kubectl exec deploy/podinfo -n lab -- wget -qO- localhost:9898/metrics | Select-String "^http_"
```
✅ `http_requests_total{status="200"} ...` 같은 줄이 보인다. 이게 Prometheus가 긁어 갈 내용이다.

---

## Step 2. 부하 발생기 띄우기

그래프에 뭔가 보이려면 요청이 계속 들어와야 한다. 00_podinfo/03에서 썼던 부하 발생기를 조금 바꿔서 띄운다.
```powershell
kubectl create deployment load -n lab --image=busybox:1.36 -- sh -c "while true; do wget -q -O- http://podinfo > /dev/null; sleep 0.2; done"
```

---

## Step 3. ServiceMonitor 만들기 (함정 포함)

📄 `servicemonitor.yaml`
```yaml
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: podinfo
  namespace: lab
spec:
  selector:
    matchLabels:
      app: podinfo          # 이 라벨이 붙은 Service를 찾아서
  endpoints:
    - port: http            # Service의 포트 "이름"
      path: /metrics
      interval: 15s         # 15초마다 수집
```
```powershell
kubectl apply -f servicemonitor.yaml
kubectl get servicemonitor -n lab
```
1~2분 기다린 뒤 Prometheus UI(http://localhost:9090, 01의 port-forward)에서 **Status → Targets**를 보자. 검색창에 `podinfo`

❓ podinfo가 보이는가?

✅ **안 보인다.** 😱 만들었는데 무시당했다.

### 왜? Prometheus가 고르는 ServiceMonitor 조건 확인
```powershell
kubectl get prometheus -n monitoring -o jsonpath='{.items[0].spec.serviceMonitorSelector}'
```
```json
{"matchLabels":{"release":"monitoring"}}
```
🔍 이 Prometheus는 **`release: monitoring` 라벨이 붙은 ServiceMonitor만** 읽는다. kube-prometheus-stack 차트의 기본 설정이다(`monitoring`은 01에서 정한 릴리스 이름). 클러스터에 Prometheus가 여러 개 있을 때 서로의 ServiceMonitor를 가져가지 않게 하려는 장치다.

### 해결
`servicemonitor.yaml`의 `metadata`에 라벨 추가:
```yaml
metadata:
  name: podinfo
  namespace: lab
  labels:
    release: monitoring     # ← 추가
```
```powershell
kubectl apply -f servicemonitor.yaml
```
✅ 약 1분 뒤 Targets에 **`serviceMonitor/lab/podinfo/0`** 이 나타나고, 파드 수만큼 `UP` 상태의 엔드포인트가 보인다.

> 💡 이 함정은 실무에서 정말 자주 겪는다. "ServiceMonitor 만들었는데 수집이 안 돼요"의 1순위 원인이다.

---

## Step 4. PromQL로 podinfo 보기

Prometheus UI의 Query 화면(또는 Grafana의 **Explore** 메뉴)에서 하나씩 실행해 보자.

### 4-1. 살아 있나
```promql
up{namespace="lab", job="podinfo"}
```

### 4-2. Counter를 그대로 보면?
```promql
http_requests_total{namespace="lab"}
```
→ **Graph** 탭: 계속 올라가기만 하는 선. 누적값이라 "지금 얼마나 바쁜지"는 알기 어렵다.

### 4-3. rate(): 초당 요청 수
```promql
rate(http_requests_total{namespace="lab"}[1m])
```
→ 최근 1분 동안 **초당 몇 개씩 늘었나**. 파드별, status별로 선이 나뉜다.

### 4-4. sum by: 묶어서 보기
```promql
sum by (status) (rate(http_requests_total{namespace="lab"}[1m]))
```
→ 파드 구분 없이 status별 합계.

### 4-5. 에러 만들기 → 에러율
**새 터미널**에서 500 에러를 만드는 부하를 추가한다.
```powershell
kubectl create deployment load-error -n lab --image=busybox:1.36 -- sh -c "while true; do wget -q -O- http://podinfo/status/500 > /dev/null 2>&1; sleep 1; done"
```
```promql
sum(rate(http_requests_total{namespace="lab", status=~"5.."}[1m]))
  /
sum(rate(http_requests_total{namespace="lab"}[1m]))
```
→ 전체 요청 중 5xx 비율(0~1). 03에서 이걸로 알림을 만든다.

### 4-6. 응답 시간 (Histogram)
**새 터미널**에서 느린 요청을 추가한다.
```powershell
kubectl create deployment load-slow -n lab --image=busybox:1.36 -- sh -c "while true; do wget -q -O- http://podinfo/delay/1 > /dev/null; done"
```
```promql
histogram_quantile(0.95, sum by (le, path) (rate(http_request_duration_seconds_bucket{namespace="lab"}[1m])))
```
→ path별 **95퍼센타일 응답 시간**. "요청 100개 중 95개는 이 시간 안에 끝났다." `root`는 거의 0초(약 0.005).

❓ `delay`는 1초짜리 요청인데 **약 2.4초**로 나온다. 왜일까?

<details>
<summary>정답</summary>

히스토그램은 응답 시간을 **구간(bucket)별 개수**로만 저장한다. 어떤 구간이 있는지 보자.
```promql
count by (le) (http_request_duration_seconds_bucket{namespace="lab", path="delay"})
```
`le`(less or equal)가 `…, 0.5, 1, 2.5, 5, 10, +Inf`다. 1.0001초짜리 요청은 **"1초 초과 2.5초 이하"** 구간에 들어간다. `histogram_quantile`은 그 구간 안에서 값이 고르게 퍼져 있다고 가정하고 보간하니 약 2.4초가 나온다.

실제 평균은 `_sum / _count`로 계산할 수 있다.
```promql
sum(rate(http_request_duration_seconds_sum{namespace="lab", path="delay"}[1m]))
  / sum(rate(http_request_duration_seconds_count{namespace="lab", path="delay"}[1m]))
```
→ 약 1.0초

**히스토그램의 퍼센타일은 추정값이고, 정확도는 구간을 어떻게 나눴느냐에 달려 있다.** 중요한 응답 시간(예: SLO 기준 300ms) 근처에는 구간을 촘촘히 두도록 앱의 메트릭을 설계한다.

</details>

> 💡 **왜 평균이 아니라 퍼센타일?** 요청 99개가 0.01초이고 1개가 10초면 평균은 0.1초라서 괜찮아 보인다. 하지만 그 1명의 사용자는 10초를 기다렸다. 퍼센타일(p95, p99)은 이런 **느린 꼬리**를 보여준다.

---

## Step 5. Grafana에 내 대시보드 만들기

Grafana(http://localhost:3000) → **Dashboards → New → New dashboard → Add visualization** → 데이터 소스 **Prometheus**

패널 3개를 만들어 보자. 쿼리 입력칸에서 **Code** 모드로 바꾸고 붙여 넣는다.

| 패널 제목 | 쿼리 | 시각화 |
|---|---|---|
| 초당 요청 수 | `sum by (status) (rate(http_requests_total{namespace="lab"}[1m]))` | Time series |
| 에러율 | (4-5의 쿼리) | Stat 또는 Gauge, 단위 Percent (0.0-1.0) |
| p95 응답 시간 | (4-6의 쿼리) | Time series, 단위 seconds |

저장(오른쪽 위 💾) 이름: `podinfo`

### 5-1. (보너스) 대시보드를 코드로 저장하기
대시보드 설정 → **JSON Model**을 복사해서 ConfigMap으로 만들면, 01 Step 3-2에서 본 것처럼 Grafana가 자동으로 불러온다.
```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: podinfo-dashboard
  namespace: monitoring
  labels:
    grafana_dashboard: "1"       # sidecar가 이 라벨을 찾는다
data:
  podinfo.json: |
    { ...복사한 JSON... }
```
이러면 Grafana를 다시 설치해도 대시보드가 사라지지 않는다. 05단계의 GitOps와 합치면 대시보드도 Git으로 관리할 수 있다.

---

## Step 6. 실습: 파드를 늘리면 메트릭은?

```powershell
kubectl scale deploy podinfo -n lab --replicas=5
```
1분 뒤:
```promql
count(up{namespace="lab", job="podinfo"})
sum by (pod) (rate(http_requests_total{namespace="lab"}[1m]))
```
✅ 수집 대상이 **자동으로 5개**가 된다. ServiceMonitor는 Service의 엔드포인트를 따라가기 때문에 파드가 늘거나 줄면 자동으로 반영된다. HPA로 파드가 바뀌어도 설정을 고칠 필요가 없다.
```powershell
kubectl scale deploy podinfo -n lab --replicas=3
```

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| Targets에 안 나타남 | ① ServiceMonitor에 `release: monitoring` 라벨 없음 ② Service에 `app: podinfo` 라벨 없음 ③ 1~2분 대기 |
| Targets에 있는데 `DOWN` | `port` 이름이 Service의 포트 이름과 다름, `/metrics` 경로 오류 |
| 쿼리 결과 없음 | `namespace` 라벨 오타, 시간 범위 확인 |
| 라벨을 떼도 한동안 메트릭이 보임 | 정상. 이미 수집된 시계열은 몇 분 뒤 사라진다(staleness). Targets로 확인 |

---

## 🧹 정리
```powershell
kubectl delete deploy load load-error load-slow -n lab --ignore-not-found
```
podinfo와 ServiceMonitor는 **03에서 계속 쓴다.**

---

## ✅ 체크리스트
- [ ] podinfo 배포, Service에 라벨 추가, `/metrics` 직접 보기
- [ ] ServiceMonitor 작성 → Targets에 안 나타나는 것 확인
- [ ] `serviceMonitorSelector` 확인 → `release: monitoring` 라벨로 해결
- [ ] PromQL: `up`, Counter 그대로, `rate()`, `sum by`
- [ ] 에러율, p95 응답 시간 쿼리
- [ ] Grafana에 podinfo 대시보드(패널 3개) 만들기
- [ ] 파드를 늘리면 수집 대상도 자동으로 늘어나는 것 확인

## 다음 단계
➡️ [03-alerts](../03-alerts/guideline.md): 에러율이 높아지면 알림 받기
