# 03_observability: 클러스터와 앱 모니터링

지금까지는 `kubectl get`, `kubectl top`, `kubectl logs`로 **그때그때 직접** 상태를 봤다.
운영에서는 **계속 기록하고, 그래프로 보고, 이상하면 알림을 받아야** 한다. 이걸 해주는 표준 조합이 **Prometheus + Grafana + Alertmanager**다.

## 구조
```
                 ┌───────────── namespace: monitoring ─────────────┐
                 │                                                  │
 podinfo /metrics ◀──수집(scrape)── Prometheus ──알림──▶ Alertmanager ──▶ (Slack, 메일 ...)
 node-exporter   ◀──────────────┘      │
 kube-state-metrics ◀───────────┘      │ 조회(PromQL)
                 │                      ▼
                 │                   Grafana (대시보드)
                 └──────────────────────────────────────────────────┘
```
| 구성 요소 | 역할 |
|---|---|
| **Prometheus** | 메트릭을 주기적으로 **긁어 와서(pull)** 저장하는 시계열 DB |
| **Grafana** | 메트릭을 그래프와 대시보드로 보여줌 |
| **Alertmanager** | Prometheus가 보낸 알림을 묶고, 정리해서 전달 |
| **node-exporter** | 노드(CPU, 메모리, 디스크) 메트릭 |
| **kube-state-metrics** | K8s 리소스 상태 메트릭 (Deployment replicas, 파드 상태 ...) |
| **Prometheus Operator** | `ServiceMonitor`, `PrometheusRule` 같은 CRD로 설정을 관리 |

**kube-prometheus-stack** Helm 차트가 이걸 한 번에 설치해 준다.

## 실습 목록

| # | 폴더 | 주제 | 상태 |
|---|---|---|---|
| 01 | [01-install](01-install/guideline.md) | kube-prometheus-stack 설치, Prometheus/Grafana/Alertmanager UI, 기본 대시보드 | ⬜ |
| 02 | [02-servicemonitor](02-servicemonitor/guideline.md) | podinfo 메트릭 수집(ServiceMonitor), PromQL, 내 대시보드 | ⬜ |
| 03 | [03-alerts](03-alerts/guideline.md) | PrometheusRule로 알림 만들기, 장애를 일으켜서 알림 받기 | ⬜ |

## 필요한 것
- Helm
- 노드 메모리 여유. 설치하면 **노드 전체에서 약 1.5~2Gi**를 더 쓴다. 다른 실습(특히 02_postgres의 CNPG)은 정리하고 시작하자.
  ```powershell
  kubectl top nodes
  ```
- 실습 앱: 00_podinfo/02-probes의 podinfo를 `lab` 네임스페이스에 띄워서 쓴다 (02에서 안내).
