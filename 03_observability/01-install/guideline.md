# 01. kube-prometheus-stack 설치하기

> Prometheus, Grafana, Alertmanager, node-exporter, kube-state-metrics를 **Helm 차트 하나로** 설치한다.
> 설치한 뒤에는 각 UI에 들어가서 **이미 수집되고 있는 것들**을 둘러본다. 아무것도 안 했는데 클러스터 전체가 이미 모니터링되고 있다.

---

## 0. 개념

### Pull 방식
Prometheus는 앱이 데이터를 **보내주길 기다리지 않고**, 정해진 주기마다 앱의 `/metrics` 주소를 **직접 긁어 온다(scrape).**
```
GET http://<파드IP>:9898/metrics
# TYPE http_requests_total counter
http_requests_total{status="200"} 1523
http_requests_total{status="500"} 3
```
그래서 앱은 `/metrics` 엔드포인트만 열어두면 된다. podinfo는 원래 갖고 있다.

### 메트릭 타입
| 타입 | 의미 | 예 |
|---|---|---|
| **Counter** | 계속 **증가만** 하는 값 | 총 요청 수, 총 에러 수 |
| **Gauge** | 오르내리는 현재 값 | 메모리 사용량, 파드 개수 |
| **Histogram** | 값의 분포 (구간별 개수) | 응답 시간 분포 |

> 💡 Counter는 그 자체로는 의미가 적다(누적값). 보통 `rate()`로 **초당 증가량**을 계산해서 본다. 02에서 해본다.

---

## Step 1. 설치

```powershell
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
helm search repo prometheus-community/kube-prometheus-stack

helm install monitoring prometheus-community/kube-prometheus-stack `
  -n monitoring --create-namespace --wait --timeout 10m
```
✅ 2분 안팎 걸린다.
```powershell
kubectl get pods -n monitoring
```
```
alertmanager-monitoring-kube-prometheus-alertmanager-0   2/2   Running
monitoring-grafana-xxxxx                                 3/3   Running
monitoring-kube-prometheus-operator-xxxxx                1/1   Running
monitoring-kube-state-metrics-xxxxx                      1/1   Running
monitoring-prometheus-node-exporter-xxxxx                1/1   Running   ← 노드마다 1개 (DaemonSet)
monitoring-prometheus-node-exporter-yyyyy                1/1   Running
monitoring-prometheus-node-exporter-zzzzz                1/1   Running
prometheus-monitoring-kube-prometheus-prometheus-0       2/2   Running
```

> ⚠️ **릴리스 이름 `monitoring`을 기억하자.** 02와 03에서 이 이름이 라벨로 필요하다.

### 무엇이 설치됐나
```powershell
kubectl get deploy,sts,ds -n monitoring
kubectl get crd | Select-String monitoring.coreos.com
kubectl top nodes
```
🔍 관찰 포인트
- **node-exporter**는 DaemonSet이다. 노드마다 하나씩 떠서 그 노드의 CPU, 메모리, 디스크를 잰다.
- Prometheus와 Alertmanager는 **StatefulSet**이다. 02_postgres에서 배운 것처럼 데이터를 저장하는 앱이기 때문이다.
- `servicemonitors`, `prometheusrules` 같은 **CRD**가 생겼다. 02_postgres/03의 CNPG처럼 이것도 Operator 방식이다.

---

## Step 2. Prometheus UI

```powershell
kubectl port-forward svc/monitoring-kube-prometheus-prometheus 9090:9090 -n monitoring
```
http://localhost:9090

### 2-1. Status → Targets (또는 Target health)
✅ 수집 대상 목록이 보인다. `node-exporter`, `kube-state-metrics`, `kubelet`, `apiserver`, `coredns`... 전부 `UP`이어야 한다.

> 💡 타깃 30개 정도 중 **3개(`kube-controller-manager`, `kube-scheduler`, `kube-etcd`)는 `DOWN`** 이다. minikube에서는 이 컴포넌트들이 `127.0.0.1`에서만 메트릭을 열어두기 때문에 Prometheus가 긁어 갈 수 없다. 실습에는 문제없다.

### 2-2. 첫 쿼리 (Query 화면)
아래를 하나씩 입력하고 **Execute**, 그리고 **Graph** 탭도 눌러보자.
```promql
up
```
→ 수집 대상마다 1(살아 있음) 또는 0(죽음)

```promql
kube_pod_info{namespace="kube-system"}
```
→ kube-system의 파드 목록 (kube-state-metrics가 K8s 상태를 메트릭으로 바꾼 것)

```promql
sum by (instance) (rate(node_cpu_seconds_total{mode!="idle"}[1m]))
```
→ 노드별 CPU 사용량(코어 수). `instance`가 `192.168.49.2:9100`처럼 **노드 IP:node-exporter 포트**로 나온다. `kubectl top nodes`와 비교해 보자.

> 💡 `sum by (node)`로 쓰면 결과가 **한 줄로 합쳐진다.** node-exporter 메트릭에는 `node`라는 라벨이 없어서, 없는 라벨로 묶으면 전부 같은 그룹이 되기 때문이다. 어떤 라벨이 있는지는 `node_cpu_seconds_total`만 먼저 실행해서 확인하는 습관을 들이자.

```promql
count by (namespace) (kube_pod_info)
```
→ 네임스페이스별 파드 개수

---

## Step 3. Grafana

```powershell
# 새 터미널
kubectl port-forward svc/monitoring-grafana 3000:80 -n monitoring
```
로그인 정보는 Secret에 있다.
```powershell
$pw = kubectl get secret monitoring-grafana -n monitoring -o jsonpath='{.data.admin-password}'
[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($pw))
```
http://localhost:3000 → 사용자 `admin`, 위에서 나온 비밀번호

### 3-1. 기본 대시보드 둘러보기
왼쪽 메뉴 **Dashboards**에 20개 넘는 대시보드가 이미 들어 있다. 추천:
| 대시보드 | 볼 것 |
|---|---|
| **Kubernetes / Compute Resources / Cluster** | 클러스터 전체 CPU/메모리, 네임스페이스별 사용량 |
| **Kubernetes / Compute Resources / Namespace (Pods)** | namespace를 `monitoring`으로 → 파드별 사용량 |
| **Node Exporter / Nodes** | 노드 하나의 CPU, 메모리, 디스크, 네트워크 |
| **Kubernetes / Compute Resources / Pod** | 파드 하나의 상세. **requests/limits 선**도 같이 그려진다 |

🔍 **Compute Resources / Pod** 대시보드에서 CPU 그래프를 보면 **requests와 limits가 선으로** 표시된다. 00_podinfo/03에서 배운 개념이 그래프로 보인다.

### 3-2. 이 대시보드들은 어디서 왔을까?
```powershell
kubectl get cm -n monitoring -l grafana_dashboard=1
```
🔍 대시보드가 **ConfigMap**으로 들어 있다. Grafana 파드 안의 sidecar 컨테이너가 `grafana_dashboard=1` 라벨이 붙은 ConfigMap을 찾아서 자동으로 불러온다. 내 대시보드도 이렇게 코드(YAML)로 관리할 수 있다.

---

## Step 4. Alertmanager UI

```powershell
# 새 터미널
kubectl port-forward svc/monitoring-kube-prometheus-alertmanager 9093:9093 -n monitoring
```
http://localhost:9093

✅ **이미 알림이 몇 개 떠 있을 것이다.** 대표적으로:
| 알림 | 의미 |
|---|---|
| `Watchdog` | **항상 울리는 알림.** 알림 시스템 자체가 살아 있다는 신호 (이게 안 오면 모니터링이 죽은 것) |
| `TargetDown` (3개) | 2-1에서 본 minikube의 DOWN 타깃 때문 |
| `etcdInsufficientMembers` | etcd 메트릭을 못 긁어서 "etcd 멤버가 부족하다"고 판단. 실제 etcd는 정상 |

🔍 마지막 알림처럼 **모니터링이 못 보는 것을 장애로 오해하는** 경우가 있다. 알림이 오면 "진짜 장애인가, 모니터링의 문제인가"부터 확인하는 게 운영의 기본이다.

🔍 Prometheus UI의 **Alerts** 메뉴에서는 차트가 기본으로 넣어둔 **알림 규칙 수백 개**를 볼 수 있다. 03에서 내 규칙을 직접 추가한다.

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| `helm install`이 timeout | 이미지 다운로드가 느림. `kubectl get pods -n monitoring`으로 진행 상황 확인 후 기다리기 |
| 파드 `Pending` | 노드 메모리 부족. 다른 실습 정리 |
| Grafana 로그인 실패 | Secret의 `admin-password` 다시 확인 |
| 대시보드가 `No data` | 시간 범위(오른쪽 위)를 Last 15 minutes로. 막 설치했으면 몇 분 대기 |
| port-forward가 끊김 | 파드 재시작 시 끊긴다. 다시 실행 |

---

## 🧹 정리
02, 03에서 계속 쓰니 **지우지 않는다.** 전부 끝난 뒤:
```powershell
helm uninstall monitoring -n monitoring
kubectl delete ns monitoring
# CRD는 Helm이 지우지 않는다 (02_postgres/03 참고)
kubectl get crd -o name | Select-String monitoring.coreos.com | ForEach-Object { kubectl delete $_ }
```

---

## ✅ 체크리스트
- [ ] kube-prometheus-stack 설치, 구성 요소별 역할 이해
- [ ] node-exporter=DaemonSet, Prometheus=StatefulSet인 이유 이해
- [ ] Prometheus Targets에서 수집 대상 확인
- [ ] PromQL 4개 실행 (`up`, `kube_pod_info`, 노드 CPU, 네임스페이스별 파드 수)
- [ ] Grafana 로그인, 기본 대시보드 4개 둘러보기
- [ ] 대시보드가 ConfigMap으로 관리되는 것 확인
- [ ] Alertmanager에서 `Watchdog` 알림 확인

## 다음 단계
➡️ [02-servicemonitor](../02-servicemonitor/guideline.md): 내 앱(podinfo)의 메트릭 수집하기
