# 04_gitops: Git이 곧 클러스터의 상태

지금까지는 YAML을 고치고 **내가 직접** `kubectl apply`를 했다. 그러면:
- 누가 언제 무엇을 바꿨는지 기록이 안 남는다.
- 누군가 `kubectl scale`이나 `kubectl edit`로 손으로 바꾸면 파일과 클러스터가 어긋난다(00_podinfo/01의 `last-applied-configuration` 경고를 기억하자).
- 클러스터가 날아가면 무엇이 떠 있었는지 다시 맞추기 어렵다.

**GitOps**는 "**Git 저장소에 있는 YAML이 정답이고, 클러스터는 자동으로 그걸 따라간다**"는 운영 방식이다. 이걸 해주는 대표 도구가 **Argo CD**다.

## 구조
```
나 ──git push──▶ GitHub (nahyunsama/hello_k8s)
                      ▲
                      │ 주기적으로 확인 (pull)
                      │
                 Argo CD (클러스터 안) ──"Git과 다르면 맞춘다"──▶ 클러스터
```
| 기존 방식 | GitOps |
|---|---|
| 내가 `kubectl apply` | Argo CD가 apply |
| 기록: 내 터미널 기록 | 기록: **Git 커밋 이력** |
| 롤백: `rollout undo` | 롤백: **`git revert`** |
| 손으로 바꾼 것: 그대로 남음 | 손으로 바꾼 것: **자동으로 되돌림** (self-heal) |

## 실습 목록

| # | 폴더 | 주제 | 상태 |
|---|---|---|---|
| 01 | [01-install](01-install/guideline.md) | Argo CD 설치, UI 접속 | ⬜ |
| 02 | [02-first-app](02-first-app/guideline.md) | 이 저장소를 Application으로 등록, 수동 Sync | ⬜ |
| 03 | [03-auto-sync](03-auto-sync/guideline.md) | git push → 자동 반영, drift 감지, self-heal, prune, git revert 롤백 | ⬜ |
| 04 | [04-kustomize-helm](04-kustomize-helm/guideline.md) | 08-kustomize overlay, Helm 차트를 Argo CD로 배포, App of Apps | ⬜ |
| 05 | [05-sealed-secrets](05-sealed-secrets/guideline.md) | Secret을 암호화해서 Git에 올리기 (Sealed Secrets), 다른 Secret 관리 방법 비교 | ⬜ |

## 필요한 것
- Helm
- 이 저장소가 **GitHub에 push되어 있어야** 한다. Argo CD는 내 PC가 아니라 **GitHub에서** 파일을 읽는다.
  ```bash
  git remote -v                 # https://github.com/nahyunsama/hello_k8s
  ```
- 저장소가 **private**이면 Argo CD에 접근 권한(Personal Access Token)을 줘야 한다. 02에서 안내한다.

## ⚠️ 이번 실습의 작업 흐름
이번에는 YAML을 쓰고 **`kubectl apply` 대신 `git commit` + `git push`** 를 한다. 커밋할 파일이 많아지니, 실습용 파일은 각 폴더의 `manifests/` 안에만 두자.
