# Hello k8s

나현의 k8s 공부와 테스트 REPO

> **환경**: minikube 3 nodes (`minikube`, `minikube-m02`, `minikube-m03`, Docker 드라이버, Linux) / Helm 설치 완료
> **목표**: 단일 노드에서는 못 해보는 스케줄링, 장애 대응, 노드 분산까지 단계적으로 실습

---

## 📍 진행 현황

| 단계 | 주제 | 폴더 | 상태 |
|---|---|---|---|
| 0 | 사전 준비 | - | ✅ 완료 |
| 1 | 상태 없는 앱 (podinfo) | [00_podinfo](00_podinfo/README.md) 01~05, 07~09 | ✅ 완료 |
| 2 | 멀티 노드 실습 ⭐ | [00_podinfo/06-scheduling](00_podinfo/06-scheduling/guideline.md) | ✅ 완료 |
| 3 | 여러 계층 앱 + Ingress | [01_multi-tier](01_multi-tier/README.md) | ✅ 완료 |
| 4 | 상태 있는 앱 (PostgreSQL) | [02_postgres](02_postgres/README.md) | 👉 다음 차례 |
| 5 | 운영 도구 (모니터링 + GitOps) | [03_observability](03_observability/README.md), [04_gitops](04_gitops/README.md) | ⬜ 시작 전 |

상태 표시: ⬜ 시작 전 · 👉 다음 차례 · 🟡 진행 중 · ✅ 완료

> 💡 아래 체크리스트의 `- [ ]`를 `- [x]`로 바꾸면 완료 표시가 된다. GitHub나 VS Code 미리보기(`Ctrl+Shift+V`)에서 체크박스로 보인다.

---

## ⚙️ 0단계: 사전 준비

- [x] 노드 상태 확인: `kubectl get nodes -o wide`
- [x] 실습용 네임스페이스 생성: `kubectl apply -f 00_podinfo/namespace.yaml`
- [x] `kubectl diff`용 diff 확인: `which diff` (리눅스는 기본 설치돼 있음)
- [x] metrics-server 활성화 (HPA, `kubectl top`에 필요): `minikube addons enable metrics-server`
- [x] ingress 활성화: `minikube addons enable ingress`
- [x] 멀티 노드용 스토리지 활성화
  - `minikube addons enable volumesnapshots`
  - `minikube addons enable csi-hostpath-driver`

> 💡 기본 storage-provisioner는 멀티 노드를 제대로 지원하지 않으므로 PVC를 쓸 때는 `csi-hostpath-sc` StorageClass를 사용한다.

---

## 1️⃣ 1단계: 상태 없는(Stateless) 앱 — podinfo

**앱 소개**: `stefanprodan/podinfo`는 K8s 실습용으로 만든 작은 Go 웹앱. 헬스체크, 메트릭, 장애 주입 엔드포인트를 제공한다.

**학습 키워드**: Deployment · ReplicaSet · Service · Probe · Rolling Update · HPA

**실습 폴더**: [00_podinfo](00_podinfo/README.md)

### [01-basic-deploy](00_podinfo/01-basic-deploy/guideline.md): 기본 배포
- [x] Helm 없이 YAML로 직접 Deployment와 Service 작성해서 배포
- [x] Service 로드밸런싱 확인 (curl 파드), 브라우저 접속 (port-forward)
- [x] 자가 치유: 파드를 삭제하면 새 파드가 생기는 것 확인
- [x] `replicas` 조정: `kubectl scale` → `apply`하면 파일 값으로 돌아가는 것 확인
- [x] 이미지 버전 변경으로 롤링 업데이트: `kubectl set image ...`
- [x] 롤백: `kubectl rollout undo deploy/podinfo -n lab`
- [x] 일부러 망가뜨리기: `ImagePullBackOff` 원인을 찾고 복구

### [02-probes](00_podinfo/02-probes/guideline.md): 헬스체크
- [x] readiness/liveness probe 설정 후 `/readyz` 실패시켜 보기 → `0/1`, 트래픽 제외, 재시작 없음
- [x] 고장 난 버전(`PODINFO_UNREADY`)에서 롤링 업데이트가 멈추는 것 확인
- [x] liveness 실패(`PODINFO_UNHEALTHY`)로 재시작이 반복되는 것 확인
- [x] 느린 시작 + liveness → 무한 재시작을 startupProbe로 해결

### [03-resources-hpa](00_podinfo/03-resources-hpa/guideline.md): 리소스 & 오토스케일링
- [x] requests/limits 설정, 메모리 초과(`OOMKilled`, `Exit Code 137`) 확인
- [x] CPU limit 초과 시 죽지 않고 throttling 되는 것 확인, QoS 클래스 확인
- [x] requests가 너무 크면 `Pending`(`Insufficient cpu`) 되는 것 확인
- [x] HPA 설정 후 부하를 줘서 오토스케일링, 약 5분 뒤 축소 확인
- [x] (보너스) `behavior`로 축소 속도 바꾸기

### [04-config-secret](00_podinfo/04-config-secret/guideline.md): 설정 주입
- [x] ConfigMap, Secret으로 설정 주입 (`envFrom`/`secretKeyRef` 환경 변수, 파일 마운트)
- [x] base64는 암호화가 아님을 확인
- [x] ConfigMap 수정 시 환경 변수는 그대로, 파일은 바뀌는 것 확인
- [x] 설정 변경 후 `kubectl rollout restart` (`restartedAt` 어노테이션)

### [05-service-types](00_podinfo/05-service-types/guideline.md): 외부 노출
- [x] Service 타입 비교: ClusterIP, NodePort (`minikube service <name> -n lab`)
- [x] 파드가 없는 노드로도 NodePort 접속되는 것 확인, `KUBE-NODEPORTS` 규칙 보기
- [x] (보너스) `externalTrafficPolicy: Local`과 비교
- [x] LoadBalancer + `minikube tunnel`
- [x] Headless Service DNS 확인

### [06-scheduling](00_podinfo/06-scheduling/guideline.md): 멀티 노드 스케줄링 ⭐
- [x] 2단계 체크리스트 참고

### [07-ingress](00_podinfo/07-ingress/guideline.md): Ingress
- [x] Ingress로 podinfo(blue/green)를 도메인별로 외부 노출, 규칙에 없는 도메인은 404
- [x] 컨트롤러의 nginx.conf에서 내 규칙 찾기
- [x] (보너스) 경로 rewrite, 카나리 20%, TLS + HTTP → HTTPS 리다이렉트

### [08-kustomize](00_podinfo/08-kustomize/guideline.md): Kustomize
- [x] base/overlay로 dev, prod 환경 분리 (namespace, replicas, images, patch)
- [x] configMapGenerator로 설정 변경 시 자동 재배포 (04와 비교)
- [x] (보너스) JSON Patch

### [09-helm](00_podinfo/09-helm/guideline.md): Helm
- [x] 남이 만든 podinfo 차트 설치, upgrade, rollback (Release 기록은 Secret에 저장)
- [x] 내 차트(mypodinfo) 만들어서 YAML, Kustomize 방식과 비교
- [x] values-prod.yaml로 환경별 설정, 같은 차트로 blue/green 두 릴리스 설치
- [x] (보너스) checksum 어노테이션으로 ConfigMap 변경 시 자동 재배포

---

## 2️⃣ 2단계: 멀티 노드 전용 실습 ⭐

**학습 키워드**: Scheduling · Affinity · Taint/Toleration · Drain · PDB

**실습 폴더**: [00_podinfo/06-scheduling](00_podinfo/06-scheduling/guideline.md)

- [x] 파드가 어느 노드에 떴는지 확인: `kubectl get pods -o wide -n lab`
- [x] `podAntiAffinity`로 같은 앱 파드를 서로 다른 노드에 배치
  - required는 롤링 업데이트 교착, replicas 4면 `Pending` → `strategy`, preferred로 해결
- [x] `topologySpreadConstraints`로 노드마다 골고루 분산 (2/2/2, 3/2/2)
- [x] `nodeSelector`, 노드 라벨로 특정 노드에만 배포 (라벨을 떼도 기존 파드는 유지)
  - `kubectl label node minikube-m02 tier=backend`
- [x] Taint/Toleration 실습 (toleration은 "허락"이지 "끌어당김"이 아님)
  - `kubectl taint node minikube-m03 dedicated=db:NoSchedule`
  - NoExecute → 즉시 퇴거, DaemonSet은 남음
- [x] 노드 장애 흉내 내기: `kubectl drain minikube-m02 --ignore-daemonsets --delete-emptydir-data`
- [x] 다른 노드로 파드가 재스케줄되는 과정 관찰
- [x] 원복: `kubectl uncordon minikube-m02` (파드가 자동으로 돌아오지 않음)
- [x] PodDisruptionBudget(PDB) 설정 후 drain이 막히는 것 확인
- [x] (보너스) topology spread + drain 함정
- [x] (보너스) 노드 끄기 → NotReady → 약 5분 뒤 재배치 관찰

---

## 3️⃣ 3단계: 여러 계층(Multi-tier) 앱 + Ingress

**구성 예시**: Frontend → Backend API → Redis

**학습 키워드**: Ingress · ConfigMap · Secret · 서비스 디스커버리(DNS) · NetworkPolicy

**실습 폴더**: [01_multi-tier](01_multi-tier/README.md) (네임스페이스 `shop`, 단계가 누적됨)

### [01-redis](01_multi-tier/01-redis/guideline.md)
- [x] Redis 배포: Secret(비밀번호)을 실행 인자로, ConfigMap(redis.conf)을 파일로
- [x] tcpSocket readinessProbe
- [x] Service DNS로 접속 (`redis.shop.svc.cluster.local`)
- [x] 파드를 지우면 데이터가 사라지는 것 확인

### [02-backend](01_multi-tier/02-backend/guideline.md)
- [x] backend(podinfo)가 Redis를 캐시로 사용 (env 안에서 `$(VAR)` 참조, 순서 주의)
- [x] `POST /cache`, `GET /cache`, backend 파드가 2개여도 같은 값이 나오는 이유 이해
- [x] 로그에 비밀번호가 찍히는 보안 문제 확인
- [x] Secret을 바꿔도 다른 앱은 자동 반영 안 되는 것 확인

### [03-frontend](01_multi-tier/03-frontend/guideline.md)
- [x] frontend → backend 호출 체인, debug 로그로 요청 추적 (`--prefix`로 받은 파드 확인)
- [x] backend가 죽어도 frontend는 Ready인 것 확인

### [04-ingress](01_multi-tier/04-ingress/guideline.md)
- [x] Ingress로 경로별 라우팅 (`/` → frontend, `/api` → backend), `/api`와 `/apix` 매칭 차이
- [x] `minikube ip`로 외부 접속, 브라우저 화면에 backend 메시지가 섞이는 이유 이해

### [05-networkpolicy](01_multi-tier/05-networkpolicy/guideline.md)
- [x] Redis는 backend만 접근 가능하게 (라벨만 붙이면 우회됨: NetworkPolicy는 라벨을 믿는다)
- [x] Default Deny 후 필요한 경로만 허용 (probe는 막히지 않음, 정책 `port`는 파드 포트)
- [x] `from` 들여쓰기에 따른 AND/OR 차이
- [x] (참고) Egress + DNS 허용

---

## 4️⃣ 4단계: 상태 있는(Stateful) 앱 — PostgreSQL

**학습 키워드**: StatefulSet · PVC · StorageClass · Headless Service · Operator/CRD

**실습 폴더**: [02_postgres](02_postgres/README.md) (네임스페이스 `db`)

### [01-storage](02_postgres/01-storage/guideline.md)
- [ ] StorageClass 확인: `kubectl get sc` (`csi-hostpath-sc` 사용)
- [ ] PVC → PV 자동 생성, 파드를 지워도 데이터 유지
- [ ] PV가 노드에 묶여서 다른 노드로 못 가는 것 확인
- [ ] WaitForFirstConsumer StorageClass 만들기

### [02-statefulset](02_postgres/02-statefulset/guideline.md)
- [ ] StatefulSet으로 PostgreSQL 직접 배포 (volumeClaimTemplates)
- [ ] 파드를 삭제해도 데이터가 남는지 확인
- [ ] Headless Service로 파드별 고정 DNS 확인 (`postgres-0.postgres`)
- [ ] replica를 늘려도 복제는 안 되는 것 확인

### [03-cloudnativepg](02_postgres/03-cloudnativepg/guideline.md)
- [ ] **CloudNativePG** 오퍼레이터로 PostgreSQL 클러스터(Primary 1, Replica 2) 구성
- [ ] Primary에 쓰고 Replica에서 읽기
- [ ] Primary 파드 삭제 후 자동 failover 관찰

> ⚠️ Bitnami 차트는 2025년부터 무료 이미지 정책이 바뀌었다. 학습용으로는 CloudNativePG를 추천.

---

## 5️⃣ 5단계: 운영 도구 (Observability + GitOps)

### 📊 모니터링: kube-prometheus-stack
**실습 폴더**: [03_observability](03_observability/README.md)

- [ ] [01-install](03_observability/01-install/guideline.md): Helm으로 Prometheus, Grafana, Alertmanager 설치
- [ ] [01-install](03_observability/01-install/guideline.md): Grafana 대시보드에서 노드와 파드 리소스 확인
- [ ] [02-servicemonitor](03_observability/02-servicemonitor/guideline.md): podinfo 메트릭을 ServiceMonitor로 수집 (`release` 라벨 함정)
- [ ] [02-servicemonitor](03_observability/02-servicemonitor/guideline.md): PromQL(rate, 에러율, p95), 내 대시보드
- [ ] [03-alerts](03_observability/03-alerts/guideline.md): 알림 규칙(PrometheusRule) 작성, 장애를 일으켜서 알림 받기

> ⚠️ 리소스를 많이 쓰므로 다른 실습 앱을 정리한 뒤에 설치하는 것을 권장.

### 🔄 GitOps: Argo CD
**실습 폴더**: [04_gitops](04_gitops/README.md)

- [ ] [01-install](04_gitops/01-install/guideline.md): Argo CD 설치 및 UI 접속
- [ ] [02-first-app](04_gitops/02-first-app/guideline.md): 이 실습 Git 저장소(`hello_k8s`)를 Application으로 등록
- [ ] [03-auto-sync](04_gitops/03-auto-sync/guideline.md): Git에 push하면 클러스터에 자동 반영되는지 확인
- [ ] [03-auto-sync](04_gitops/03-auto-sync/guideline.md): 수동 변경(drift) 감지와 self-heal, prune, `git revert` 롤백
- [ ] [04-kustomize-helm](04_gitops/04-kustomize-helm/guideline.md): Kustomize overlay, Helm 차트, App of Apps
- [ ] [05-sealed-secrets](04_gitops/05-sealed-secrets/guideline.md): Sealed Secrets로 Secret을 암호화해서 Git에 올리기, 개인키 백업
- [ ] [05-sealed-secrets](04_gitops/05-sealed-secrets/guideline.md#-참고-secret을-관리하는-다른-방법들): 다른 방법 비교 (SOPS, External Secrets + Vault, etcd 암호화, 베어메탈 선택 기준)

---

## 📌 참고 사항

| 항목 | 권장 |
|---|---|
| 노드당 리소스 (1~4단계) | 2 CPU / 2~4GB RAM |
| 노드당 리소스 (5단계) | 4GB 이상 권장 |
| 나중에 도전해볼 데모 | Google Online Boutique (마이크로서비스 약 10개, 무거움) |

### 자주 쓰는 명령어
- `kubectl get all -n lab`: 리소스 전체 보기
- `kubectl describe pod <name> -n lab`: 이벤트, 에러 확인
- `kubectl logs -f <pod> -n lab`: 로그 보기 (`--previous`는 재시작 전 로그)
- `kubectl diff -f <파일>`: apply 전에 바뀔 내용 미리 보기
- `kubectl top nodes` / `kubectl top pods -n lab`: 리소스 사용량 보기
- `helm list -A`: Helm 릴리스 목록 보기
- `minikube dashboard`: 웹 대시보드 열기
