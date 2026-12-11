# 01_multi-tier: 여러 계층 앱 만들기

podinfo 하나를 다뤄봤다면, 이번에는 **앱 여러 개가 서로 통신하는 구조**를 만든다.

## 만들 구조
```
                          ┌──────────────────── namespace: shop ────────────────────┐
브라우저                   │                                                          │
shop.local/      ──────▶ Ingress ──▶ frontend (podinfo) ──/echo──▶ backend (podinfo) ──▶ redis
shop.local/api/* ──────▶   │                                    ▲                      (캐시)
                          │  └─────────────────────────────────┘                      │
                          └──────────────────────────────────────────────────────────┘
```
| 계층 | 앱 | 역할 |
|---|---|---|
| frontend | podinfo | 사용자 요청을 받아 backend로 전달 (`PODINFO_BACKEND_URL`) |
| backend | podinfo | API 제공, Redis에 캐시 저장 (`PODINFO_CACHE_SERVER`) |
| cache | Redis | 키-값 저장소. 비밀번호(Secret)로 보호 |

> 💡 frontend와 backend 모두 podinfo다. podinfo는 "다른 서비스로 요청 전달", "Redis 캐시" 기능을 갖고 있어서 진짜 3계층 앱처럼 쓸 수 있다.

## 실습 목록

| # | 폴더 | 주제 | 상태 |
|---|---|---|---|
| 01 | [01-redis](01-redis/guideline.md) | Redis 배포, Secret으로 비밀번호, ConfigMap으로 설정 파일 | ⬜ |
| 02 | [02-backend](02-backend/guideline.md) | backend가 Service DNS로 Redis에 연결, 캐시 API | ⬜ |
| 03 | [03-frontend](03-frontend/guideline.md) | frontend → backend 호출 체인, 로그로 추적 | ⬜ |
| 04 | [04-ingress](04-ingress/guideline.md) | `/` → frontend, `/api` → backend 경로 라우팅 | ⬜ |
| 05 | [05-networkpolicy](05-networkpolicy/guideline.md) | "redis는 backend만 접근 가능" 네트워크 차단 | ⬜ |

## 00_podinfo와 다른 점 ⚠️

- **실습이 누적된다.** 01에서 만든 Redis를 02의 backend가 쓰고, 03의 frontend가 02의 backend를 부른다. **이전 단계를 지우지 말고** 다음 단계로 넘어간다.
- 네임스페이스는 `shop`을 쓴다. `namespace.yaml`은 이 폴더(`01_multi-tier/`)에 하나만 둔다.

```bash
cd ~/program/hello_k8s/01_multi-tier
kubectl apply -f namespace.yaml           # 처음 한 번만 (01-redis에서 작성)
kubectl apply -f 01-redis/                # 단계별로 쌓아 올린다
kubectl apply -f 02-backend/
...
kubectl delete ns shop                    # 전부 정리
```

## 필요한 것
- `minikube addons enable ingress` (04)
- 호스트에서 `minikube ip`(192.168.49.2)로 Ingress 접속 (04, 터널 불필요)
