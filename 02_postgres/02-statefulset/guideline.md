# 02. StatefulSet으로 PostgreSQL 배포하기

> Deployment로 DB를 띄우면 안 될까? 파드 이름은 매번 랜덤이고, 파드끼리 구분이 없고, replica를 늘리면 **같은 PVC를 서로 쓰려고** 싸운다.
> DB처럼 **"각자 고유한 이름과 자기 디스크"** 가 필요한 앱을 위한 게 **StatefulSet**이다.

> ⚠️ 01-storage에서 만든 `csi-hostpath-wffc` StorageClass가 필요하다.
> ```powershell
> kubectl get sc csi-hostpath-wffc
> ```

---

## 0. 개념

### Deployment vs StatefulSet

| | Deployment | StatefulSet |
|---|---|---|
| 파드 이름 | `podinfo-7f4c8f6d7f-6v4fd` (랜덤) | `postgres-0`, `postgres-1` (**고정 번호**) |
| 파드를 지우면 | 새 랜덤 이름으로 생성 | **같은 이름**으로 다시 생성 |
| 디스크 | 모든 파드가 같은 PVC를 공유(하거나 없음) | 파드마다 **자기 PVC** (`volumeClaimTemplates`) |
| 생성 순서 | 동시에 | **0 → 1 → 2 순서대로** (앞 번호가 Ready가 돼야 다음) |
| 네트워크 이름 | Service로 묶어서 하나 | 파드마다 **고유 DNS** (`postgres-0.postgres`) |
| 어울리는 앱 | 웹 서버, API (stateless) | DB, 메시지 큐, 분산 저장소 (stateful) |

### Headless Service가 필요한 이유
00_podinfo/05에서 본 Headless Service(`clusterIP: None`)가 StatefulSet과 짝이다. StatefulSet의 `serviceName`에 Headless Service 이름을 적으면, 파드마다 DNS가 생긴다.
```
<파드이름>.<서비스이름>.<네임스페이스>.svc.cluster.local
postgres-0.postgres.db.svc.cluster.local
```

---

## Step 1. 준비

```
02_postgres/
└── 02-statefulset/
    ├── guideline.md
    ├── postgres-secret.yaml
    └── postgres.yaml        ← Headless Service + StatefulSet
```
```powershell
cd C:\Users\hamna\Documents\hello_k8s\02_postgres
kubectl apply -f namespace.yaml
cd 02-statefulset
```

---

## Step 2. Secret

📄 `postgres-secret.yaml`
```yaml
apiVersion: v1
kind: Secret
metadata:
  name: postgres-auth
  namespace: db
type: Opaque
stringData:
  POSTGRES_PASSWORD: "pgpass123"    # postgres 공식 이미지가 읽는 환경 변수 이름
```

---

## Step 3. Headless Service + StatefulSet

📄 `postgres.yaml`
```yaml
apiVersion: v1
kind: Service
metadata:
  name: postgres
  namespace: db
spec:
  clusterIP: None                   # Headless
  selector:
    app: postgres
  ports:
    - name: pg
      port: 5432
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: postgres
  namespace: db
spec:
  serviceName: postgres             # ← 위 Headless Service 이름
  replicas: 1
  selector:
    matchLabels:
      app: postgres
  template:
    metadata:
      labels:
        app: postgres
    spec:
      containers:
        - name: postgres
          image: postgres:17-alpine
          envFrom:
            - secretRef:
                name: postgres-auth
          env:
            - name: PGDATA                          # 데이터 폴더를 마운트 지점의 하위 폴더로
              value: /var/lib/postgresql/data/pgdata
          ports:
            - name: pg
              containerPort: 5432
          readinessProbe:
            exec:                                   # 명령어 실행 결과로 검사 (02-probes에서 소개만 했던 방식)
              command: ["pg_isready", "-U", "postgres"]
            periodSeconds: 5
          resources:
            requests:
              cpu: 100m
              memory: 256Mi
            limits:
              memory: 512Mi
          volumeMounts:
            - name: data
              mountPath: /var/lib/postgresql/data
  volumeClaimTemplates:                             # 파드마다 PVC를 하나씩 찍어낸다
    - metadata:
        name: data
      spec:
        accessModes:
          - ReadWriteOnce
        storageClassName: csi-hostpath-wffc
        resources:
          requests:
            storage: 1Gi
```
> 💡 **왜 `PGDATA`를 하위 폴더로?** 디스크를 마운트하면 그 폴더에 `lost+found` 같은 파일이 들어 있는 경우가 있다. PostgreSQL은 데이터 폴더가 비어 있지 않으면 초기화를 거부한다. 그래서 하위 폴더를 쓰는 게 관례다.

```powershell
kubectl apply -f .
kubectl get pods,pvc -n db -w        # postgres-0 Running, data-postgres-0 Bound가 되면 Ctrl+C
```
🔍 관찰 포인트
- 파드 이름이 **`postgres-0`** 이다. 해시가 없다.
- PVC 이름이 **`data-postgres-0`** = `<volumeClaimTemplates 이름>-<파드 이름>`

---

## Step 4. 데이터 넣고, 파드 지우고, 확인

```powershell
kubectl exec -it postgres-0 -n db -- psql -U postgres
```
psql 안에서:
```sql
CREATE TABLE memo (id serial PRIMARY KEY, body text, created_at timestamptz DEFAULT now());
INSERT INTO memo (body) VALUES ('hello k8s'), ('StatefulSet keeps data');
SELECT * FROM memo;
\q
```
파드를 지운다.
```powershell
kubectl delete pod postgres-0 -n db
kubectl get pods -n db -w            # 같은 이름 postgres-0으로 다시 뜬다
```
```powershell
kubectl exec postgres-0 -n db -- psql -U postgres -c "SELECT * FROM memo;"
```
✅ 데이터가 그대로 있다. 새 `postgres-0`이 **같은 PVC(`data-postgres-0`)** 를 다시 붙였기 때문이다.

---

## Step 5. 파드별 DNS로 접속하기

다른 파드에서 접속해 보자.
```powershell
kubectl run psql-client -n db --image=postgres:17-alpine --rm -it --restart=Never --env=PGPASSWORD=pgpass123 -- sh
```
클라이언트 안에서:
```sh
psql -h postgres-0.postgres -U postgres -c "SELECT inet_server_addr(), count(*) FROM memo;"
psql -h postgres -U postgres -c "SELECT 1;"        # Headless Service 이름으로도 접속 가능
exit
```
✅ `postgres-0.postgres`로 **그 파드를 정확히 찍어서** 접속할 수 있다.

> ⚠️ busybox의 `nslookup postgres-0.postgres`는 `NXDOMAIN`(못 찾음)이 나올 수 있다. busybox nslookup이 점(.)이 들어간 짧은 이름에 검색 도메인을 붙이지 않기 때문이다. 이름 자체는 정상이다. `nslookup postgres-0.postgres.db.svc.cluster.local`처럼 전체 이름을 쓰거나 psql로 확인하자.

---

## Step 6. 실습: replica를 2로 늘리면? ⭐

```powershell
kubectl scale sts postgres -n db --replicas=2
kubectl get pods,pvc -n db -w
```
🔍 관찰 포인트
- `postgres-1`은 `postgres-0`이 Ready인 상태에서 **그다음에** 만들어진다 (순서 보장).
- `data-postgres-1`이라는 **새 PVC**가 생긴다.

```powershell
kubectl get pods -n db -o wide
kubectl exec postgres-1 -n db -- psql -U postgres -c "SELECT * FROM memo;"
```
❓ 결과는?

✅ **`ERROR: relation "memo" does not exist`**

😱 `postgres-1`은 `postgres-0`의 복제본이 아니다. **빈 디스크로 시작한 완전히 별개의 DB**다.

### 🔍 StatefulSet이 해주는 것과 안 해주는 것
| StatefulSet이 해준다 | StatefulSet이 **안** 해준다 |
|---|---|
| 고정된 파드 이름 | 데이터 복제(replication) |
| 파드마다 자기 PVC | 누가 Primary이고 누가 Replica인지 |
| 순서대로 생성, 삭제 | Primary가 죽었을 때 Replica 승격(failover) |
| 파드별 DNS | 백업, 복구 |

복제는 **앱(PostgreSQL)이 직접** 설정해야 한다. Primary를 정하고, Replica가 Primary에 붙어서 WAL(변경 로그)을 받아 오게 하는 설정이 필요하다. 손으로 하면 꽤 복잡하다.

→ 그래서 **Operator**가 필요하다. [03-cloudnativepg](../03-cloudnativepg/guideline.md)에서 해결한다.

### 축소하면 PVC는?
```powershell
kubectl scale sts postgres -n db --replicas=1
kubectl get pods,pvc -n db
```
✅ `postgres-1` 파드는 사라졌는데 **`data-postgres-1` PVC는 남아 있다.** StatefulSet은 데이터를 지키려고 PVC를 자동으로 지우지 않는다. 다시 2로 늘리면 그 PVC를 다시 붙인다.

---

## Step 7. (보너스) 노드 점검(drain)과 StatefulSet

`postgres-0`이 떠 있는 노드를 drain하면 어떻게 될까?
```powershell
kubectl get pod postgres-0 -n db -o wide         # 노드 확인
kubectl drain <그노드> --ignore-daemonsets --delete-emptydir-data
kubectl get pods -n db -o wide
kubectl describe pod postgres-0 -n db
```
❓ 01-storage에서 배운 것(PV가 노드에 묶임)을 생각하면 결과를 예상할 수 있다.

✅ `postgres-0`은 쫓겨났지만 **다른 노드에 뜰 수 없어서 `Pending`** 이다. PV가 그 노드에만 있기 때문이다. **점검이 끝날 때까지 DB가 멈춘다.**
```powershell
kubectl uncordon <그노드>
kubectl get pods -n db -w                        # 다시 Running
```
🔍 실제 운영에서는 노드 로컬 디스크 대신 네트워크 스토리지를 쓰거나, **복제본을 다른 노드에 두고 failover**하는 방식으로 이 문제를 해결한다. 이것도 03에서 본다.

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| `postgres-0` CrashLoopBackOff + `directory exists but is not empty` | `PGDATA`를 하위 폴더로 지정 |
| `password authentication failed` | 비밀번호 오타. **이미 초기화된 DB는 Secret을 바꿔도 비밀번호가 안 바뀐다** (최초 초기화 때만 적용) |
| PVC `Pending` | StorageClass 이름 확인. WFFC면 파드가 스케줄될 때까지 대기 |
| `postgres-1`이 안 생김 | `postgres-0`이 Ready가 아님. 순서 보장 때문에 대기 중 |

---

## 🧹 정리
```powershell
kubectl delete -f .
kubectl get pvc -n db                 # StatefulSet을 지워도 PVC는 남는다!
kubectl delete pvc --all -n db
kubectl get pv
```

---

## ✅ 체크리스트
- [ ] Headless Service + StatefulSet + volumeClaimTemplates
- [ ] 파드 이름 `postgres-0`, PVC 이름 `data-postgres-0` 규칙 확인
- [ ] exec probe(`pg_isready`)
- [ ] 데이터 넣고 파드 삭제 → 같은 이름, 같은 PVC로 데이터 유지
- [ ] `postgres-0.postgres`로 특정 파드 접속
- [ ] replica 2 → `postgres-1`은 빈 DB (복제 안 됨!)
- [ ] 축소해도 PVC는 남는 것 확인
- [ ] (보너스) drain하면 DB가 Pending으로 멈추는 것 확인
- [ ] 정리: StatefulSet을 지워도 PVC가 남는 것 확인

## 다음 단계
➡️ [03-cloudnativepg](../03-cloudnativepg/guideline.md): Operator로 복제와 자동 failover
