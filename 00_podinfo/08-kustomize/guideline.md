# 08. Kustomize: 중복된 YAML 정리하기

> 01부터 07까지 폴더마다 `deployment.yaml`을 복사해서 조금씩 고쳤다. 지금 `deployment.yaml`이 몇 개인지 세어 보자.
> ```powershell
> Get-ChildItem C:\Users\hamna\Documents\hello_k8s\00_podinfo -Recurse -Filter "deployment*.yaml" | Select-Object FullName
> ```
> 실무에서도 똑같은 문제가 생긴다. **dev, stage, prod 환경**은 replicas, 이미지 태그, 설정값만 다르고 나머지는 같다. 그걸 매번 복사하면 한 곳을 고칠 때 나머지를 빼먹는다.
> Kustomize는 **공통 부분(base)은 한 벌만 두고, 환경별로 다른 부분(overlay)만** 따로 적게 해준다.

---

## 0. 개념

### 구조
```
base/          ← 공통 원본 (평범한 K8s YAML)
  │
  ├── overlays/dev/    ← "base를 가져다가 replicas 1, 메시지 dev로"
  └── overlays/prod/   ← "base를 가져다가 replicas 3, 이미지 6.7.0, 리소스 넉넉히"
```

### 특징
| | 설명 |
|---|---|
| **템플릿이 없다** | base는 `{{ }}` 같은 문법 없이 그대로 apply 가능한 YAML이다. overlay가 **덧씌우기(patch)** 만 한다 |
| **kubectl에 내장** | 따로 설치할 필요 없다. `kubectl apply -k`, `kubectl kustomize` |
| **결과물 = 평범한 YAML** | `kubectl kustomize`로 최종 YAML을 미리 볼 수 있다 |

```powershell
kubectl version --client      # Kustomize Version: v5.x 가 같이 나온다
```

### Helm과 비교 (09에서 자세히)
| | Kustomize | Helm |
|---|---|---|
| 방식 | 원본 YAML + 덧씌우기 | 템플릿 + 변수 |
| 배우기 | 쉽다 | 템플릿 문법을 배워야 한다 |
| 잘 맞는 경우 | **내가 만든 앱**의 환경별 설정 | **남이 만든 앱** 설치, 배포 패키지 공유 |

---

## Step 1. 준비

### 최종 폴더 구조
```
08-kustomize/
├── guideline.md
├── base/
│   ├── kustomization.yaml
│   ├── deployment.yaml        ← 02 복사 후 수정
│   └── service.yaml           ← 02 복사 후 수정
└── overlays/
    ├── dev/
    │   ├── kustomization.yaml
    │   └── namespace.yaml
    └── prod/
        ├── kustomization.yaml
        ├── namespace.yaml
        └── patch-resources.yaml
```

### 폴더 만들고 복사
```powershell
cd C:\Users\hamna\Documents\hello_k8s\00_podinfo
kubectl delete -f 07-ingress\ --ignore-not-found
cd 08-kustomize
New-Item -ItemType Directory -Force base, overlays\dev, overlays\prod
Copy-Item ..\02-probes\deployment.yaml base\
Copy-Item ..\02-probes\service.yaml base\
```
> ⚠️ 02에서 넣은 `command: ["sh", "-c", ... sleep 30 ...]` 줄이 남아 있다면 지운다.

---

## Step 2. base 만들기

### 2-1. base의 YAML 다듬기
base는 **어느 환경에서든 쓸 수 있는 공통 원본**이어야 한다. 환경마다 달라질 값은 빼둔다.

`base/deployment.yaml`과 `base/service.yaml`에서:
- **`namespace: lab` 줄을 지운다.** 네임스페이스는 overlay가 정한다.

`base/deployment.yaml`에서:
- `replicas: 3` → `replicas: 1` (기본값. overlay가 바꾼다)
- `env:` 블록을 **지우고** `envFrom:`으로 바꾼다. 값은 ConfigMap에서 가져온다(04에서 배운 방식).
```yaml
          envFrom:
            - configMapRef:
                name: podinfo-env
```

### 2-2. `base/kustomization.yaml`
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

resources:                     # 이 base에 포함할 YAML들
  - deployment.yaml
  - service.yaml

configMapGenerator:            # ConfigMap을 YAML 없이 만들어 준다
  - name: podinfo-env
    literals:
      - PODINFO_UI_MESSAGE=hello from base
      - PODINFO_UI_COLOR=#34577c
```

### 2-3. 결과 미리 보기
```powershell
kubectl kustomize base
```
✅ Deployment, Service, ConfigMap이 합쳐진 YAML이 출력된다. **실제로 apply하지는 않는다.**

🔍 출력을 자세히 보자.
- ConfigMap 이름이 `podinfo-env`가 아니라 **`podinfo-env-<해시>`** 다.
- Deployment의 `configMapRef.name`도 **같은 해시 이름으로 자동으로 바뀌어** 있다.

이게 왜 중요한지는 Step 5에서 본다.

---

## Step 3. dev overlay

### `overlays/dev/namespace.yaml`
```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: lab-dev
```

### `overlays/dev/kustomization.yaml`
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

namespace: lab-dev             # 모든 리소스의 네임스페이스를 lab-dev로

resources:
  - ../../base                 # base를 통째로 가져온다
  - namespace.yaml

labels:                        # 모든 리소스에 라벨 추가
  - pairs:
      env: dev

configMapGenerator:
  - name: podinfo-env
    behavior: merge            # base의 ConfigMap에 덮어쓰기 (없는 키는 base 값 유지)
    literals:
      - PODINFO_UI_MESSAGE=hello from DEV
      - PODINFO_UI_COLOR=#2e7d32
```

### 미리 보기 → 비교 → 적용
```powershell
kubectl kustomize overlays/dev
kubectl diff -k overlays/dev
kubectl apply -k overlays/dev
kubectl get all,cm -n lab-dev --show-labels
```
✅ `lab-dev` 네임스페이스에 replicas 1개, `env=dev` 라벨, 메시지 "hello from DEV"인 podinfo가 뜬다.
```powershell
kubectl port-forward svc/podinfo 8080:80 -n lab-dev
```
http://localhost:8080 → 초록 배경, "hello from DEV"

> 💡 `-f`(파일)와 `-k`(kustomization 폴더)를 헷갈리지 말자. `kubectl apply -f overlays/dev`는 동작하지 않는다.

---

## Step 4. prod overlay

### `overlays/prod/namespace.yaml`
```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: lab-prod
```

### `overlays/prod/patch-resources.yaml`
리소스를 넉넉하게 바꾸는 **패치**다. 바꿀 부분만 적고, 어느 리소스인지 찾을 수 있게 `kind`와 `name`을 적는다.
```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: podinfo
spec:
  template:
    spec:
      containers:
        - name: podinfo          # 컨테이너 이름으로 찾아서 합친다
          resources:
            requests:
              cpu: 100m
              memory: 128Mi
            limits:
              cpu: 500m
              memory: 256Mi
```

### `overlays/prod/kustomization.yaml`
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

namespace: lab-prod

resources:
  - ../../base
  - namespace.yaml

labels:
  - pairs:
      env: prod

replicas:                      # replicas만 바꾸는 간단한 방법
  - name: podinfo
    count: 3

images:                        # 이미지 태그만 바꾸는 간단한 방법
  - name: ghcr.io/stefanprodan/podinfo
    newTag: 6.7.0

configMapGenerator:
  - name: podinfo-env
    behavior: merge
    literals:
      - PODINFO_UI_MESSAGE=hello from PROD

patches:                       # 복잡한 변경은 패치 파일로
  - path: patch-resources.yaml
```

```powershell
kubectl kustomize overlays/prod
kubectl apply -k overlays/prod
kubectl get deploy,pods -n lab-prod -o wide
```

### dev와 prod 비교
```powershell
kubectl kustomize overlays/dev  > $env:TEMP\dev.yaml
kubectl kustomize overlays/prod > $env:TEMP\prod.yaml
git diff --no-index $env:TEMP\dev.yaml $env:TEMP\prod.yaml
```
✅ namespace, replicas, image, 메시지, 리소스, 라벨만 다르다. **나머지는 전부 base 한 벌에서 나왔다.**

🔍 **같은 이름(`podinfo`)의 Deployment가 두 개** 떠 있다. 네임스페이스가 다르기 때문이다. 처음에 배운 "이름은 네임스페이스 안에서만 유일하면 된다"를 확인할 수 있다.
```powershell
kubectl get deploy -A -l app=podinfo
```

---

## Step 5. 실습: configMapGenerator의 해시 ⭐

04에서 **ConfigMap을 바꿔도 환경 변수는 안 바뀌어서 `rollout restart`를 해야** 했다. Kustomize에서는 어떨까?

`overlays/dev/kustomization.yaml`의 메시지를 바꾼다.
```yaml
      - PODINFO_UI_MESSAGE=dev changed!
```
```powershell
kubectl diff -k overlays/dev
```
🔍 diff를 보면:
- **새 ConfigMap**(`podinfo-env-<새해시>`)이 추가된다.
- Deployment의 `configMapRef.name`이 새 해시로 바뀐다 → **파드 템플릿이 바뀐다.**

```powershell
kubectl apply -k overlays/dev
kubectl get pods -n lab-dev -w
```
✅ `rollout restart` 없이 **자동으로 롤링 업데이트**가 일어난다.

| | 04 (일반 ConfigMap) | 08 (configMapGenerator) |
|---|---|---|
| ConfigMap 이름 | 고정 | 내용이 바뀌면 이름(해시)도 바뀜 |
| 값 변경 시 | `rollout restart` 직접 실행 | 자동 롤링 업데이트 |
| 롤백 | ConfigMap도 따로 되돌려야 함 | 옛 ConfigMap이 남아 있어서 `rollout undo`로 설정까지 같이 롤백 |

```powershell
kubectl get cm -n lab-dev          # 옛 해시의 ConfigMap도 남아 있다
```
> 💡 옛 ConfigMap이 계속 쌓이는 건 단점이다. 주기적으로 정리하거나, 05단계의 Argo CD처럼 prune 기능이 있는 도구를 쓴다.

---

## Step 6. (보너스) 다른 패치 방식: JSON Patch
"리스트의 0번째 컨테이너의 env에 하나 추가"처럼 **정확한 위치를 지정**하고 싶을 때 쓴다.

`overlays/dev/kustomization.yaml`에 추가:
```yaml
patches:
  - target:
      kind: Deployment
      name: podinfo
    patch: |-
      - op: add
        path: /spec/template/spec/containers/0/env
        value:
          - name: PODINFO_LEVEL
            value: debug
```
```powershell
kubectl kustomize overlays/dev | Select-String -Context 0,3 "PODINFO_LEVEL"
```
| 방식 | 장점 | 단점 |
|---|---|---|
| Strategic Merge Patch (Step 4) | 원본 YAML처럼 써서 읽기 쉽다 | 리스트 처리 규칙을 알아야 한다 |
| JSON Patch (Step 6) | 위치를 정확히 지정 | 경로와 인덱스가 깨지기 쉽다 |

---

## Step 7. (생각해보기) 01~07을 Kustomize로 정리한다면?
```
00_podinfo/
├── base/                    ← 01의 deployment + service
└── overlays/
    ├── 02-probes/           ← probe 패치
    ├── 03-resources-hpa/    ← hpa.yaml 추가, replicas 제거 패치
    ├── 04-config-secret/    ← configMapGenerator, secretGenerator
    └── ...
```
지금 폴더를 실제로 바꿀 필요는 없다. "이렇게 하면 각 실습에서 **무엇이 달라졌는지만** 남겠구나"를 느껴보면 충분하다.

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| `error: unable to find one of 'kustomization.yaml'...` | `-k`에 준 폴더에 kustomization.yaml이 없음. 파일 이름 오타 |
| `accumulating resources: ... must be a directory` | `resources:`의 상대 경로 오류. `../../base` 확인 |
| `apply -f overlays/dev` 에러 | `-k`를 써야 한다 |
| patch가 적용 안 됨 | 패치의 `kind`, `metadata.name`, 컨테이너 `name`이 base와 정확히 같은지 확인 |
| `behavior: merge`에서 에러 | base에 같은 이름의 generator가 있어야 merge 가능 |
| ConfigMap이 계속 쌓임 | 해시 방식의 특성. 정리 필요 |

---

## 🧹 정리
```powershell
kubectl delete -k overlays/dev
kubectl delete -k overlays/prod
```
> 💡 overlay에 `namespace.yaml`이 포함돼 있어서, `delete -k`하면 `lab-dev`, `lab-prod` 네임스페이스까지 지워진다.

---

## ✅ 체크리스트
- [x] 지금까지 만든 deployment.yaml 개수 세어 보기
- [x] base 작성 (namespace 제거, envFrom, configMapGenerator)
- [x] `kubectl kustomize base`로 해시 붙은 ConfigMap 이름 확인
- [x] dev overlay: namespace, labels, configMap merge
- [x] prod overlay: replicas, images, patch
- [x] dev와 prod의 최종 YAML diff 비교
- [x] 같은 이름의 Deployment가 두 네임스페이스에 있는 것 확인
- [x] ConfigMap 값 변경 → 자동 롤링 업데이트 확인 (04와 비교)
- [x] (보너스) JSON Patch

## 다음 단계
➡️ [09-helm](../09-helm/guideline.md): 같은 앱을 Helm 차트로 배포하고 Kustomize와 비교하기
