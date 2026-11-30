# 03. PrometheusRule로 알림 만들기

> 대시보드는 **누군가 보고 있어야** 의미가 있다. 새벽 3시에 장애가 나면?
> **"이 조건이 되면 알려줘"** 라는 규칙(PrometheusRule)을 만들고, 일부러 장애를 일으켜서 알림이 오는 과정을 따라가 본다.

> ⚠️ 01-install, 02-servicemonitor(podinfo + ServiceMonitor)가 있어야 한다.

---

## 0. 개념

### 알림의 흐름
```
PrometheusRule (조건)
     │ Prometheus가 주기적으로 계산
     ▼
 Inactive ──조건 만족──▶ Pending ──for 시간 동안 계속 만족──▶ Firing ──▶ Alertmanager ──▶ 전달
     ▲                    │                                    │
     └────조건 해제────────┴────────────────────────────────────┘ (Resolved)
```
| 상태 | 의미 |
|---|---|
| **Inactive** | 정상 |
| **Pending** | 조건은 만족했지만 `for` 시간을 기다리는 중 (잠깐 튄 건지 확인) |
| **Firing** | `for` 시간 동안 계속 만족 → Alertmanager로 전송 |

> 💡 `for`가 없으면 잠깐 튄 값에도 알림이 와서 **알림 피로(alert fatigue)** 가 생긴다. 반대로 너무 길면 늦게 안다.

### 좋은 알림 규칙
- **사용자가 체감하는 증상**에 건다 (에러율, 응답 시간). "CPU 80%"보다 "에러율 5%"가 더 의미 있다.
- 알림을 받으면 **할 일이 있어야** 한다. 할 일이 없으면 알림이 아니라 대시보드에 둔다.

---

## Step 1. 준비

```
03_observability/
└── 03-alerts/
    ├── guideline.md
    └── podinfo-rules.yaml
```
```powershell
cd C:\Users\hamna\Documents\hello_k8s\03_observability\03-alerts
kubectl get deploy,servicemonitor -n lab       # 02의 podinfo, ServiceMonitor 확인
```
Prometheus가 고르는 규칙 조건부터 확인하자. 02의 함정을 기억한다면:
```powershell
kubectl get prometheus -n monitoring -o jsonpath='{.items[0].spec.ruleSelector}'
```
✅ `{"matchLabels":{"release":"monitoring"}}`. 규칙에도 **같은 라벨**이 필요하다.

---

## Step 2. 규칙 작성

📄 `podinfo-rules.yaml`
```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: podinfo-alerts
  namespace: lab
  labels:
    release: monitoring                # ← 없으면 Prometheus가 무시한다
spec:
  groups:
    - name: podinfo
      rules:
        # 규칙 1: 가용 파드 부족 (kube-state-metrics 메트릭 사용)
        - alert: PodinfoNotEnoughReplicas
          expr: kube_deployment_status_replicas_available{namespace="lab", deployment="podinfo"} < 2
          for: 30s
          labels:
            severity: warning
          annotations:
            summary: "podinfo 가용 파드가 2개 미만"
            description: "{{ $labels.namespace }}/{{ $labels.deployment }} 가용 파드 수: {{ $value }}"

        # 규칙 2: 에러율 (02에서 만든 쿼리)
        - alert: PodinfoHighErrorRate
          expr: |
            sum(rate(http_requests_total{namespace="lab", status=~"5.."}[1m]))
              /
            sum(rate(http_requests_total{namespace="lab"}[1m]))
              > 0.1
          for: 1m
          labels:
            severity: critical
          annotations:
            summary: "podinfo 에러율 10% 초과"
            description: "현재 에러율: {{ $value | humanizePercentage }}"
```
| 필드 | 의미 |
|---|---|
| `expr` | PromQL. **결과가 하나라도 나오면** 조건 만족 |
| `for` | 이 시간 동안 계속 만족해야 Firing |
| `labels.severity` | 알림 등급. Alertmanager에서 등급별로 보낼 곳을 나눌 때 쓴다 |
| `annotations` | 사람이 읽을 설명. `{{ $labels.xxx }}`, `{{ $value }}`로 실제 값을 넣는다 |

```powershell
kubectl apply -f podinfo-rules.yaml
kubectl get prometheusrule -n lab
```
1분 정도 뒤 Prometheus UI(http://localhost:9090) → **Alerts** 메뉴에서 `podinfo` 그룹을 찾는다. 두 규칙 모두 **Inactive**(초록)여야 한다. (막 로드된 직후에는 한 번도 계산 전이라 `Unknown`으로 보일 수 있다.)

---

## Step 3. 실습 ① 파드 부족 알림 (readiness 끄기)

00_podinfo/02-probes에서 배운 `/readyz/disable`로 파드를 "준비 안 됨"으로 만든다.

> ⚠️ podinfo Deployment에 **readinessProbe가 있어야** 이 실습이 된다. 02에서 `01-basic-deploy`를 복사했다면 02-probes 가이드의 readinessProbe 블록을 추가하고 apply하자.

```powershell
kubectl scale deploy podinfo -n lab --replicas=2
kubectl rollout status deploy/podinfo -n lab
kubectl get pods -n lab -l app=podinfo -o wide       # 파드 IP 하나 확인
kubectl run curl -n lab --image=curlimages/curl:8.10.1 --rm -it --restart=Never -- curl -s -X POST http://<파드IP>:9898/readyz/disable
```
Prometheus UI의 **Alerts** 화면을 새로고침하면서 관찰하자.

✅ 관찰 순서
1. 약 10초 뒤 파드가 `0/1` → 가용 파드 1개
2. `PodinfoNotEnoughReplicas`가 **Pending**(노랑)
3. 30초(`for`) 뒤 **Firing**(빨강)
4. Alertmanager UI(http://localhost:9093)에 알림이 도착. `summary`, `description`에 실제 값이 들어가 있다.

### 복구 → Resolved
```powershell
kubectl run curl -n lab --image=curlimages/curl:8.10.1 --rm -it --restart=Never -- curl -s -X POST http://<파드IP>:9898/readyz/enable
```
✅ 잠시 뒤 Prometheus Alerts에서 Inactive로 돌아가고, Alertmanager에서도 사라진다.

---

## Step 4. 실습 ② 에러율 알림

```powershell
kubectl scale deploy podinfo -n lab --replicas=3
# 정상 트래픽
kubectl create deployment load -n lab --image=busybox:1.36 -- sh -c "while true; do wget -q -O- http://podinfo > /dev/null; sleep 0.5; done"
# 에러 트래픽 (정상보다 많이)
kubectl create deployment load-error -n lab --image=busybox:1.36 --replicas=2 -- sh -c "while true; do wget -q -O- http://podinfo/status/500 > /dev/null 2>&1; sleep 0.5; done"
```
Prometheus UI에서 쿼리로 에러율을 먼저 보자.
```promql
sum(rate(http_requests_total{namespace="lab", status=~"5.."}[1m])) / sum(rate(http_requests_total{namespace="lab"}[1m]))
```
✅ 0.1(10%)을 훌쩍 넘는다. 약 1~2분 뒤 `PodinfoHighErrorRate`가 Pending → Firing.

❓ Alertmanager에서 알림의 `description`을 보자. `humanizePercentage`가 어떤 모양으로 바꿔줬나?

### 에러 멈추기
```powershell
kubectl delete deploy load-error -n lab
```
❓ 에러를 멈췄는데 알림이 **바로** 꺼지지 않는다. 약 **1분 반~2분** 뒤에야 Inactive가 된다. 왜일까? (힌트: `rate(...[1m])`)

<details>
<summary>정답</summary>

`rate(...[1m])`은 **최근 1분 동안의** 평균이다. 에러가 멈춰도 1분 안에는 에러 데이터가 남아 있어서 에러율이 서서히 떨어진다. 창(window)을 짧게 하면 빨리 반응하지만 값이 들쭉날쭉해지고, 길게 하면 안정적이지만 느려진다.

</details>

---

## Step 5. Alertmanager: 알림 다루기

### 5-1. Silence (잠깐 조용히)
점검 작업 중에는 알림이 오면 안 된다. Alertmanager UI에서:
1. `PodinfoNotEnoughReplicas` 알림 옆 **Silence** 버튼
2. Duration `30m`, Creator, Comment(예: "점검 중") 입력 → Create
3. Step 3을 다시 해보자. 알림은 Firing인데 Alertmanager가 **전달하지 않는다.**

> 💡 Prometheus의 규칙은 그대로 Firing이다. Silence는 **Alertmanager가 보내는 것만** 막는다.

### 5-2. (참고) 진짜로 알림 받기
지금은 Alertmanager UI에서만 보인다. Slack, 메일, PagerDuty 등으로 보내려면 Alertmanager 설정의 `receivers`를 바꾼다. kube-prometheus-stack에서는 Helm values로 설정한다.
```yaml
# values 예시 (Slack)
alertmanager:
  config:
    route:
      receiver: slack
      routes:
        - matchers: ['severity="critical"']
          receiver: slack
    receivers:
      - name: slack
        slack_configs:
          - api_url: https://hooks.slack.com/services/...   # Slack Incoming Webhook URL
            channel: '#alerts'
```
> ⚠️ Webhook URL은 비밀 값이다. Git에 올리지 말자.

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| Alerts 메뉴에 내 규칙이 없음 | `release: monitoring` 라벨 누락. `kubectl get prometheus ... ruleSelector` 확인 |
| 규칙이 계속 Inactive | Query 화면에서 `expr`을 직접 실행해 보기. 결과가 없으면 조건 불만족 |
| `expr` 문법 에러 | `kubectl describe prometheusrule`, Prometheus 로그. Operator가 잘못된 규칙은 거부한다 |
| Pending에서 안 넘어감 | `for` 시간이 지나기 전에 조건이 풀림 |
| Alertmanager에 안 옴 | Silence에 걸렸는지 확인 |

---

## 🧹 정리
```powershell
kubectl delete deploy load load-error -n lab --ignore-not-found
kubectl delete -f podinfo-rules.yaml
kubectl delete -f ..\02-servicemonitor\
# 모니터링 스택까지 전부 지우려면 01-install의 정리 참고
```

---

## ✅ 체크리스트
- [ ] `ruleSelector` 확인, 규칙에 `release: monitoring` 라벨
- [ ] PrometheusRule 2개 작성 (가용 파드, 에러율)
- [ ] Prometheus Alerts에서 Inactive 확인
- [ ] ① readiness disable → Pending → Firing → Alertmanager 도착 → 복구 후 Resolved
- [ ] ② 에러 트래픽 → 에러율 알림 Firing
- [ ] ② 에러를 멈춰도 바로 안 꺼지는 이유 (`rate` 창)
- [ ] Alertmanager Silence
- [ ] (참고) Slack receiver 설정 구조

## 🎉 03_observability 완료!
➡️ 다음은 [04_gitops](../../04_gitops/README.md): Git에 push하면 클러스터에 자동 반영
