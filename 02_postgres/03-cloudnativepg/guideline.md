# 03. CloudNativePG: Operator로 PostgreSQL 클러스터 운영하기

> 02에서 본 문제: StatefulSet은 이름과 디스크는 주지만 **복제도, failover도 안 해준다.**
> 그걸 해주는 게 **Operator**다. "PostgreSQL 운영 전문가의 지식을 코드로 만든 컨트롤러"라고 생각하면 된다.
> 이번에는 **CloudNativePG(CNPG)** 로 Primary 1 + Replica 2 클러스터를 만들고, Primary를 죽여서 자동 failover를 본다.

> ⚠️ `csi-hostpath-wffc` StorageClass(01-storage)와 Helm이 필요하다.

---

## 0. 개념

### Operator = CRD + Controller
| 구성 | 설명 | 예 |
|---|---|---|
| **CRD** (Custom Resource Definition) | K8s에 **새로운 리소스 종류**를 추가한다 | `kind: Cluster` (CNPG의 PostgreSQL 클러스터) |
| **Controller** | 그 리소스를 지켜보면서 **원하는 상태로 맞춘다** | "instances: 3이면 Primary 1 + Replica 2를 만들고 복제 설정" |

**K8s가 Deployment를 다루는 방식과 똑같다.** Deployment도 "replicas: 3"을 선언하면 컨트롤러가 맞춰준다. Operator는 이 방식을 **특정 앱 전용**으로 확장한 것이다.
```
내가 쓰는 것:     kind: Cluster, instances: 3     (선언)
Operator가 하는 것: 파드 3개, PVC 3개, Service 3개, Secret, 복제 설정, 모니터링, failover ...
```

### CNPG가 만들어 주는 Service
| Service | 연결 대상 | 용도 |
|---|---|---|
| `<이름>-rw` | **Primary** | 읽기 + 쓰기 |
| `<이름>-ro` | **Replica들** | 읽기 전용 (부하 분산) |
| `<이름>-r` | 아무 인스턴스 | 읽기 |

앱은 `-rw`로 접속하면 된다. Primary가 바뀌어도 **Service가 새 Primary를 가리키도록** Operator가 바꿔준다.

---

## Step 1. Operator 설치

```powershell
helm repo add cnpg https://cloudnative-pg.github.io/charts
helm repo update
helm search repo cnpg/cloudnative-pg

helm install cnpg cnpg/cloudnative-pg -n cnpg-system --create-namespace --wait
kubectl get pods -n cnpg-system
```
새로 생긴 리소스 종류를 보자.
```powershell
kubectl get crd | Select-String cnpg
kubectl api-resources | Select-String postgresql.cnpg.io
kubectl explain cluster.spec --api-version=postgresql.cnpg.io/v1 | Select-Object -First 40
```
🔍 `clusters`, `backups`, `scheduledbackups`, `poolers`, `databases`... **K8s에 PostgreSQL 전용 리소스가 추가됐다.** `kubectl explain`까지 동작한다.

---

## Step 2. PostgreSQL 클러스터 만들기

### 폴더 구조
```
02_postgres/
└── 03-cloudnativepg/
    ├── guideline.md
    └── cluster.yaml
```
```powershell
cd C:\Users\hamna\Documents\hello_k8s\02_postgres
kubectl apply -f namespace.yaml
cd 03-cloudnativepg
```

📄 `cluster.yaml`
```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster                      # ← CNPG가 추가한 리소스 종류
metadata:
  name: pg
  namespace: db
spec:
  instances: 3                     # Primary 1 + Replica 2
  storage:
    size: 1Gi
    storageClass: csi-hostpath-wffc
  bootstrap:
    initdb:                        # 처음 만들 때
      database: app                # app 데이터베이스를 만들고
      owner: app                   # app 사용자를 소유자로 (비밀번호는 자동 생성)
  resources:
    requests:
      cpu: 100m
      memory: 256Mi
    limits:
      memory: 512Mi
```
**이게 전부다.** 02에서 Service, StatefulSet, Secret을 직접 썼던 것과 비교해 보자.

```powershell
kubectl apply -f cluster.yaml
kubectl get cluster -n db -w
```
✅ 2~3분 정도 걸린다. 인스턴스가 **하나씩 순서대로** 준비된다.
```
NAME   AGE   INSTANCES   READY   STATUS                     PRIMARY
pg     10s   3                   Setting up primary
pg     50s   3           1       Waiting for the instances to become active   pg-1
pg     2m    3           2       ...
pg     2m30s 3           3       Cluster in healthy state   pg-1
```

---

## Step 3. Operator가 만든 것들 둘러보기

```powershell
kubectl get pods -n db -o wide -L cnpg.io/instanceRole
kubectl get pvc,svc,secret -n db
```
✅ 예상 결과
```
NAME   READY   STATUS    NODE           INSTANCEROLE
pg-1   1/1     Running   minikube-m03   primary
pg-2   1/1     Running   minikube-m02   replica
pg-3   1/1     Running   minikube       replica
```
🔍 관찰 포인트
- **노드 3개에 하나씩** 퍼져 있다. CNPG가 기본으로 pod anti-affinity를 걸어준다(00_podinfo/06에서 직접 했던 것).
- 파드를 만든 게 **StatefulSet이 아니다.** CNPG는 파드와 PVC를 직접 관리한다. `kubectl get sts -n db`를 해보자.
- Service 3개(`pg-rw`, `pg-ro`, `pg-r`)와 Secret(`pg-app` 등)이 생겼다.

### 접속 정보 꺼내기
```powershell
kubectl get secret pg-app -n db -o jsonpath='{.data}' | ConvertFrom-Json | Get-Member -MemberType NoteProperty | Select-Object Name
$pw = kubectl get secret pg-app -n db -o jsonpath='{.data.password}'
$pw = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($pw))
$pw
```
🔍 `pg-app` Secret에 `username`, `password`, `host`, `uri`, `jdbc-uri`까지 들어 있다. **앱이 이 Secret만 마운트하면** 바로 DB에 붙을 수 있다.

---

## Step 4. 복제 확인: Primary에 쓰고 Replica에서 읽기

```powershell
kubectl run psql -n db --image=postgres:17-alpine --rm -it --restart=Never --env="PGPASSWORD=$pw" -- sh
```
클라이언트 안에서:
```sh
# Primary(-rw)에 쓰기
psql -h pg-rw -U app -d app -c "CREATE TABLE memo (id serial PRIMARY KEY, body text);"
psql -h pg-rw -U app -d app -c "INSERT INTO memo (body) VALUES ('written to primary');"

# Replica(-ro)에서 읽기
psql -h pg-ro -U app -d app -c "SELECT body, pg_is_in_recovery() AS i_am_replica FROM memo;"

# Replica에 쓰기 시도
psql -h pg-ro -U app -d app -c "INSERT INTO memo (body) VALUES ('can I?');"
exit
```
✅ 예상 결과
```
        body         | i_am_replica
---------------------+--------------
 written to primary  | t                 ← Replica에 복제돼 있다!

ERROR:  cannot execute INSERT in a read-only transaction    ← Replica는 읽기 전용
```
🔍 02에서 `postgres-1`은 빈 DB였다. 이번에는 Primary에 쓴 데이터가 **Replica에 자동으로 복제**됐다.

---

## Step 5. 실습: Primary 죽이기 → 자동 failover ⭐

**터미널 A**: 클러스터 상태 관찰
```powershell
kubectl get cluster pg -n db -w
```
**터미널 B**: 파드 역할 관찰
```powershell
kubectl get pods -n db -L cnpg.io/instanceRole -w
```
**터미널 C**: 현재 Primary 삭제
```powershell
$primary = kubectl get cluster pg -n db -o jsonpath='{.status.currentPrimary}'
"현재 Primary: $primary"
kubectl delete pod $primary -n db
```
✅ 관찰 결과
1. **몇 초 안에** Replica 하나가 새 Primary로 승격된다. (예: `pg-1` → `pg-2`)
2. 지운 파드(`pg-1`)는 다시 떠서 **Replica로** 합류한다.
3. 상태가 다시 `Cluster in healthy state`가 된다.

```powershell
kubectl get cluster pg -n db
kubectl get pods -n db -L cnpg.io/instanceRole
kubectl get endpointslices -n db -l kubernetes.io/service-name=pg-rw
```
🔍 `pg-rw` Service의 엔드포인트가 **새 Primary의 IP**로 바뀌어 있다. 앱은 접속 주소(`pg-rw`)를 바꿀 필요가 없다.

데이터도 확인하자.
```powershell
kubectl run psql -n db --image=postgres:17-alpine --rm -it --restart=Never --env="PGPASSWORD=$pw" -- psql -h pg-rw -U app -d app -c "SELECT * FROM memo;"
```
✅ 데이터 그대로. 새 Primary에 쓰기도 된다.

### 🔍 02의 StatefulSet과 비교
| 상황 | 02 (StatefulSet 직접) | 03 (CNPG Operator) |
|---|---|---|
| replica 늘리기 | 빈 DB가 하나 더 생김 | 자동 복제 |
| Primary 파드 죽음 | 같은 파드가 다시 뜰 때까지 **DB 중단** | **몇 초 만에** Replica 승격 |
| 노드 drain | 그 노드가 돌아올 때까지 Pending | 다른 노드의 Replica로 switchover |
| 접속 주소 | 파드 DNS를 직접 관리 | `-rw`/`-ro` Service 자동 관리 |

---

## Step 6. (보너스) 인스턴스 수 바꾸기
```powershell
kubectl patch cluster pg -n db --type=merge -p '{"spec":{"instances":2}}'
kubectl get pods,pvc -n db -L cnpg.io/instanceRole -w
```
`cluster.yaml`에서 `instances`를 바꾸고 apply해도 된다. Replica가 하나 줄고 **PVC도 같이 정리된다.** StatefulSet과 다른 점이다. 다시 3으로 늘려보자.

## Step 7. (보너스) kubectl cnpg 플러그인
CNPG는 전용 kubectl 플러그인을 제공한다. `kubectl cnpg status pg -n db`로 복제 지연(lag), WAL 상태 같은 DB 전문 정보를 볼 수 있다. 설치 방법은 CloudNativePG 공식 문서의 "kubectl plugin" 항목을 참고하자.

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| `no matches for kind "Cluster"` | Operator(CRD)가 설치 안 됨. Step 1 |
| 클러스터가 `Setting up primary`에서 멈춤 | PVC Pending 확인. StorageClass 이름 |
| 인스턴스 2개만 Ready | 노드 자원 부족. `kubectl describe pod` |
| `password authentication failed` | `pg-app` Secret의 비밀번호 사용 (직접 정하지 않았다) |
| Replica에 쓰기 에러 | 정상. `-rw` Service 사용 |

---

## 🧹 정리
```powershell
kubectl delete -f cluster.yaml          # Operator가 파드, PVC, Service, Secret을 같이 정리한다
kubectl get pvc -n db
kubectl get pv

helm uninstall cnpg -n cnpg-system
kubectl delete ns cnpg-system
kubectl get crd | Select-String cnpg    # ⚠️ CRD는 남는다
```
> 💡 Helm은 기본으로 **CRD를 지우지 않는다.** CRD를 지우면 그 종류의 리소스가 클러스터 전체에서 전부 지워지기 때문에 안전을 위한 동작이다. 완전히 지우려면:
> ```powershell
> kubectl get crd -o name | Select-String cnpg.io | ForEach-Object { kubectl delete $_ }
> ```

---

## ✅ 체크리스트
- [ ] Helm으로 CNPG Operator 설치, 새 CRD 확인 (`kubectl explain`)
- [ ] `kind: Cluster` 하나로 3인스턴스 PostgreSQL 생성
- [ ] Operator가 만든 파드, PVC, Service(`-rw`/`-ro`/`-r`), Secret 확인
- [ ] 노드 3개에 자동으로 분산된 것 확인
- [ ] Primary에 쓰고 Replica에서 읽기, Replica 쓰기는 거부되는 것 확인
- [ ] Primary 삭제 → 몇 초 안에 failover, `pg-rw` 엔드포인트 변경 확인
- [ ] 02 StatefulSet 방식과 비교표 정리

## 🎉 02_postgres 완료!
➡️ 다음은 [03_observability](../../03_observability/README.md): 클러스터와 앱을 모니터링하기
