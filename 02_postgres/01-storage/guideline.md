# 01. 스토리지: PV, PVC, StorageClass

> 컨테이너 안에 쓴 파일은 컨테이너와 함께 사라진다. 데이터를 지키려면 **파드 밖의 저장 공간(볼륨)** 이 필요하다.
> 이번 실습에서는 볼륨을 요청하고, 파드를 지워도 데이터가 남는 것을 확인하고, **멀티 노드에서만 보이는 함정**(볼륨이 노드에 묶임)을 직접 겪어본다.

---

## 0. 개념

### 세 가지 리소스
```
개발자                          클러스터 관리자 / 자동화
  │                                    │
  │ "1Gi짜리 디스크 주세요"             │ "이런 종류의 디스크를 만들 수 있어요"
  ▼                                    ▼
PVC (PersistentVolumeClaim) ──요청──▶ StorageClass ──자동 생성──▶ PV (PersistentVolume)
  ▲                                                               │
  │ 파드가 PVC 이름으로 마운트                                      │ 실제 디스크
파드                                                     (클라우드 디스크, NFS, 노드의 폴더 ...)
```
| 리소스 | 비유 | 범위 |
|---|---|---|
| **PVC** | "디스크 주세요" 신청서 | 네임스페이스 |
| **PV** | 실제로 할당된 디스크 | **클러스터 전체** |
| **StorageClass** | 디스크 종류 메뉴판 (SSD, HDD, ...) | 클러스터 전체 |

StorageClass가 있으면 PVC만 만들어도 PV가 **자동으로** 만들어진다(동적 프로비저닝).

### accessModes
| 모드 | 의미 |
|---|---|
| `ReadWriteOnce` (RWO) | **노드 하나**에서만 읽기/쓰기 마운트 (대부분의 블록 디스크) |
| `ReadOnlyMany` (ROX) | 여러 노드에서 읽기만 |
| `ReadWriteMany` (RWX) | 여러 노드에서 읽기/쓰기 (NFS 같은 공유 파일시스템) |
| `ReadWriteOncePod` | **파드 하나**에서만 |

### reclaimPolicy: PVC를 지우면 PV는?
| 값 | 동작 |
|---|---|
| `Delete` | PV와 실제 디스크도 삭제 (동적 프로비저닝 기본값) |
| `Retain` | PV와 데이터를 남김 (관리자가 직접 정리) |

---

## Step 1. 준비

### 스토리지 애드온 확인
```powershell
minikube addons enable volumesnapshots
minikube addons enable csi-hostpath-driver
kubectl get sc
kubectl get pods -n kube-system -o wide | Select-String csi
```
✅ StorageClass `csi-hostpath-sc`가 보이고, `csi-hostpathplugin` 파드가 **노드마다 하나씩** 떠 있다.

> 💡 `standard (default)`라는 StorageClass도 있다. minikube의 기본 스토리지인데 **멀티 노드를 제대로 지원하지 않는다.** 이번 실습은 `csi-hostpath-sc`를 쓴다.

### 폴더 구조
```
02_postgres/
├── README.md
├── namespace.yaml          ← Step 1
└── 01-storage/
    ├── guideline.md
    ├── pvc.yaml            ← Step 2
    ├── writer.yaml         ← Step 3
    ├── writer-pinned.yaml  ← Step 4
    └── storageclass-wffc.yaml ← Step 5
```

📄 `02_postgres/namespace.yaml`
```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: db
```
```powershell
cd C:\Users\hamna\Documents\hello_k8s\02_postgres
kubectl apply -f namespace.yaml
cd 01-storage
```

---

## Step 2. PVC 만들기

📄 `pvc.yaml`
```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: data
  namespace: db
spec:
  accessModes:
    - ReadWriteOnce
  storageClassName: csi-hostpath-sc
  resources:
    requests:
      storage: 1Gi
```
```powershell
kubectl apply -f pvc.yaml
kubectl get pvc -n db
kubectl get pv
```
✅ PVC가 `Bound`이고, 이름이 `pvc-xxxxxxxx`인 PV가 **자동으로** 생겼다.

🔍 PV에는 NAMESPACE 열이 없다. PV는 클러스터 전체 리소스이고, `CLAIM` 열에 `db/data`처럼 어느 PVC와 묶였는지 나온다.

---

## Step 3. 파드에서 쓰고, 지우고, 다시 읽기

📄 `writer.yaml`
```yaml
apiVersion: v1
kind: Pod
metadata:
  name: writer
  namespace: db
spec:
  containers:
    - name: app
      image: busybox:1.36
      # 시작할 때마다 현재 시각과 노드 이름을 파일에 한 줄씩 추가
      command: ["sh", "-c", "echo \"$(date) on $NODE\" >> /data/log.txt; cat /data/log.txt; sleep 3600"]
      env:
        - name: NODE
          valueFrom:
            fieldRef:
              fieldPath: spec.nodeName     # 파드가 뜬 노드 이름을 환경 변수로 (Downward API)
      volumeMounts:
        - name: data
          mountPath: /data
  volumes:
    - name: data
      persistentVolumeClaim:
        claimName: data
```
```powershell
kubectl apply -f writer.yaml
kubectl wait pod/writer -n db --for=condition=Ready --timeout=120s
kubectl logs writer -n db
```
파드를 지우고 다시 만든다.
```powershell
kubectl delete pod writer -n db
kubectl apply -f writer.yaml
kubectl wait pod/writer -n db --for=condition=Ready --timeout=120s
kubectl logs writer -n db
```
✅ 로그가 **두 줄**이다. 첫 번째 파드가 쓴 줄이 남아 있다. **데이터가 파드보다 오래 산다.**

🔍 두 줄 모두 **같은 노드 이름**일 것이다. 우연일까? 다음 Step에서 확인하자.

---

## Step 4. 실습: 볼륨은 노드에 묶여 있다 ⭐

### 4-1. PV가 어느 노드에 있는지 보기
```powershell
$pv = kubectl get pvc data -n db -o jsonpath='{.spec.volumeName}'
kubectl get pv $pv -o jsonpath='{.spec.nodeAffinity}'
```
✅ 예상 결과
```json
{"required":{"nodeSelectorTerms":[{"matchExpressions":[{"key":"topology.hostpath.csi/node","operator":"In","values":["minikube-m03"]}]}]}}
```
🔍 **PV에 nodeAffinity가 붙어 있다.** csi-hostpath는 실제로 **그 노드의 폴더**에 데이터를 저장한다. 그래서 다른 노드에서는 이 데이터에 접근할 수 없고, 이 PV를 쓰는 파드는 **그 노드에만** 뜰 수 있다.

### 4-2. 다른 노드로 강제로 보내보기
PV가 있는 노드가 **아닌** 노드 이름을 골라서:

📄 `writer-pinned.yaml` (`writer.yaml` 복사 후 이름과 nodeSelector 추가)
```yaml
apiVersion: v1
kind: Pod
metadata:
  name: writer-pinned
  namespace: db
spec:
  nodeSelector:
    kubernetes.io/hostname: minikube      # ← PV가 없는 노드 이름으로 바꾼다
  containers:
    - name: app
      image: busybox:1.36
      command: ["sh", "-c", "cat /data/log.txt; sleep 3600"]
      volumeMounts:
        - name: data
          mountPath: /data
  volumes:
    - name: data
      persistentVolumeClaim:
        claimName: data
```
```powershell
kubectl delete pod writer -n db
kubectl apply -f writer-pinned.yaml
kubectl get pod writer-pinned -n db
kubectl describe pod writer-pinned -n db
```
✅ `Pending`이고, Events에:
```
0/3 nodes are available: 1 node(s) didn't match PersistentVolume's node affinity,
2 node(s) didn't match Pod's node affinity/selector.
```
파드는 "minikube 노드에 가야 해"(nodeSelector), 볼륨은 "m03에 있어야 해"(PV nodeAffinity). **둘을 동시에 만족하는 노드가 없다.**

### 🔍 실무에서 이게 왜 중요한가
| 상황 | 결과 |
|---|---|
| 노드 로컬 디스크(hostpath, local PV) | 그 노드가 죽으면 **파드도 데이터도 못 옮긴다** |
| 클라우드 디스크(AWS EBS 등) | 노드가 아니라 **가용 영역(AZ)** 에 묶인다. 다른 AZ의 노드로는 못 옮긴다 |
| 네트워크 스토리지(NFS, Ceph) | 어느 노드에서든 마운트 가능 |

00_podinfo/06에서 drain으로 파드를 옮겨봤다. **볼륨을 쓰는 파드는 그렇게 쉽게 옮겨지지 않는다.** 이게 StatefulSet과 DB 운영이 어려운 이유다.

```powershell
kubectl delete pod writer-pinned -n db
```

---

## Step 5. 실습: Immediate vs WaitForFirstConsumer

### 문제
```powershell
kubectl get sc csi-hostpath-sc
```
`VOLUMEBINDINGMODE`가 **`Immediate`** 다. PVC를 만드는 **즉시** 아무 노드에나 PV를 만든다. 파드가 어디에 뜰지 모르는 상태에서 말이다.

그러면 이런 일이 생긴다.
- 파드에 nodeSelector가 있는데 PV가 엉뚱한 노드에 먼저 만들어짐 → **영원히 Pending** (Step 4와 같은 상황)
- 파드가 갈 수 있는 노드는 자원이 부족한데 PV는 거기에 만들어짐

### 해결: WaitForFirstConsumer
"**파드가 노드에 배치될 때까지 기다렸다가**, 그 노드에 PV를 만들어라."

📄 `storageclass-wffc.yaml`
```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: csi-hostpath-wffc            # StorageClass는 네임스페이스가 없다
provisioner: hostpath.csi.k8s.io     # csi-hostpath-sc와 같은 드라이버
volumeBindingMode: WaitForFirstConsumer
reclaimPolicy: Delete
```
같은 파일에 PVC와 파드도 추가한다(`---`로 구분).
```yaml
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: data-wffc
  namespace: db
spec:
  accessModes:
    - ReadWriteOnce
  storageClassName: csi-hostpath-wffc
  resources:
    requests:
      storage: 1Gi
```
```powershell
kubectl apply -f storageclass-wffc.yaml
kubectl get pvc -n db
```
✅ `data-wffc`는 **`Pending`**. 아직 쓰는 파드가 없으니 PV를 만들지 않고 기다린다.
```powershell
kubectl describe pvc data-wffc -n db       # Events: waiting for first consumer to be created before binding
```
이제 이 PVC를 쓰는 파드를 원하는 노드에 띄운다. `writer-pinned.yaml`에서 `claimName`을 `data-wffc`로 바꾸고 이름도 `writer-wffc`로 바꿔서 apply한다.
```powershell
kubectl apply -f writer-pinned.yaml
kubectl get pod writer-wffc -n db -o wide
kubectl get pvc data-wffc -n db
$pv = kubectl get pvc data-wffc -n db -o jsonpath='{.spec.volumeName}'
kubectl get pv $pv -o jsonpath='{.spec.nodeAffinity}'
```
✅ 파드가 원하는 노드(minikube)에 뜨고, PV도 **같은 노드**에 만들어졌다.

> 💡 클라우드의 기본 StorageClass는 대부분 `WaitForFirstConsumer`다. 멀티 노드, 멀티 AZ에서는 사실상 필수다. **02-statefulset부터는 이 `csi-hostpath-wffc`를 쓴다.** 지우지 말자.

---

## Step 6. 실습: PVC를 지우면?

```powershell
kubectl delete pod writer-wffc -n db
kubectl get pv
kubectl delete pvc data -n db
kubectl get pv
```
✅ `data`에 묶여 있던 PV가 **사라진다.** reclaimPolicy가 `Delete`라서 실제 데이터도 지워졌다.

❓ 운영 DB의 PVC를 실수로 지우면? → 데이터가 그대로 날아간다. 그래서 중요한 데이터는:
- StorageClass나 PV의 reclaimPolicy를 **`Retain`** 으로
- **백업**과 **VolumeSnapshot**(이번에 켠 `volumesnapshots` 애드온)
- 03의 CloudNativePG처럼 백업 기능이 있는 도구 사용

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| PVC가 계속 `Pending` | ① WaitForFirstConsumer라서 파드를 기다리는 중(정상) ② StorageClass 이름 오타 ③ 스토리지 애드온 꺼짐 |
| 파드 `Pending` + `didn't match PersistentVolume's node affinity` | 볼륨이 다른 노드에 있음 |
| 파드 `ContainerCreating`에서 멈춤 + `Multi-Attach error` | RWO 볼륨을 다른 노드의 파드가 쓰는 중 |
| PVC 삭제가 `Terminating`에서 안 끝남 | 아직 그 PVC를 쓰는 파드가 있음(보호 장치). 파드를 먼저 삭제 |

---

## 🧹 정리
```powershell
kubectl delete pod --all -n db
kubectl delete pvc --all -n db
kubectl get pv                             # db 관련 PV가 없는지 확인
```
`csi-hostpath-wffc` StorageClass는 **남겨둔다** (02, 03에서 사용).

---

## ✅ 체크리스트
- [ ] 스토리지 애드온 켜고 `csi-hostpath-sc` 확인
- [ ] PVC를 만들면 PV가 자동으로 생기는 것 확인
- [ ] 파드를 지워도 데이터가 남는 것 확인
- [ ] PV의 nodeAffinity 확인 → 다른 노드로 보낸 파드가 Pending
- [ ] Immediate vs WaitForFirstConsumer 차이 확인
- [ ] PVC 삭제 → PV와 데이터도 삭제되는 것 확인

## 다음 단계
➡️ [02-statefulset](../02-statefulset/guideline.md): PostgreSQL을 StatefulSet으로
