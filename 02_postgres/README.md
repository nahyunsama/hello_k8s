# 02_postgres: 데이터가 사라지면 안 되는 앱

01_multi-tier의 Redis는 파드를 지우면 데이터가 사라졌다. 캐시니까 괜찮았지만 **DB라면 큰일**이다.
이번에는 **데이터를 파드 밖(볼륨)에 저장**하고, **DB를 여러 대로 복제**해서 장애에 대비하는 방법을 배운다.

## 흐름
```
01-storage        "데이터를 어디에 저장하지?"          PV, PVC, StorageClass
     │
     ▼
02-statefulset    "DB 파드에 고정된 이름과 디스크를"     StatefulSet, Headless Service
     │            → 그런데 replica를 늘려도 복제는 안 된다?!
     ▼
03-cloudnativepg  "복제와 장애 조치는 전문가(Operator)에게"  Operator, CRD
```

## 실습 목록

| # | 폴더 | 주제 | 상태 |
|---|---|---|---|
| 01 | [01-storage](01-storage/guideline.md) | PV/PVC/StorageClass, 볼륨이 **노드에 묶이는** 문제, WaitForFirstConsumer | ⬜ |
| 02 | [02-statefulset](02-statefulset/guideline.md) | PostgreSQL StatefulSet, 고정 이름과 DNS, 데이터 유지, "복제는 안 된다" | ⬜ |
| 03 | [03-cloudnativepg](03-cloudnativepg/guideline.md) | Operator로 Primary 1 + Replica 2 클러스터, 자동 failover | ⬜ |

## 필요한 것
```powershell
minikube addons enable volumesnapshots
minikube addons enable csi-hostpath-driver
kubectl get sc                        # csi-hostpath-sc 확인
helm version                          # 03에서 필요
```

## 공통
- 네임스페이스: `db` (`02_postgres/namespace.yaml`, 01-storage에서 작성)
- 실습끼리는 **독립**이다. 각 실습 끝에 정리하고 넘어간다.
- ⚠️ PVC는 네임스페이스를 지워도 **PV가 남을 수 있다**(reclaimPolicy에 따라). 정리할 때 `kubectl get pv`로 확인한다.
