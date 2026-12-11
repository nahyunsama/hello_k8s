# 09. Helm: 차트로 배포하기

> 이제 YAML을 직접 써봤고(01~07), 중복을 Kustomize로 정리해 봤다(08).
> 이번에는 **패키지 매니저 Helm**으로 ① 남이 만든 차트를 설치해 보고 ② 01~08에서 쓴 YAML을 **내 차트로 만들어서** 비교한다.

---

## 0. 개념 복습

| 개념 | 설명 | 비유 |
| --- | --- | --- |
| **Chart** | YAML 템플릿 묶음 (패키지) | 설치 프로그램 |
| **Values** | 템플릿에 채워 넣을 설정값 (`values.yaml`) | 설치 옵션 |
| **Release** | 차트를 클러스터에 설치한 실체. 이름을 붙여서 여러 번 설치할 수 있다 | 설치된 프로그램 |
| **Repository** | 차트를 모아둔 저장소 | 앱스토어 |

```
Chart(템플릿) + Values(설정값) ──helm──▶ 최종 YAML ──▶ 클러스터 = Release
```

### Helm 설치 확인

```powershell
helm version
```

> 이 가이드는 **Helm v4** (v4.3.2)로 검증했다. v3에서도 명령어는 같다.
`'helm' 용어가 cmdlet ... 이름으로 인식되지 않습니다` 같은 에러가 나오면 Helm이 없거나 PATH에 없는 것이다. 아래 중 하나로 설치하고 **PowerShell을 새로 연다.**

```powershell
winget install Helm.Helm
# 또는 (chocolatey를 쓴다면)
choco install kubernetes-helm
```

---

## Part A. 남이 만든 차트 써보기

### Step 1. 준비

```powershell
cd C:\Users\hamna\Documents\hello_k8s\00_podinfo
kubectl delete -k 08-kustomize\overlays\dev --ignore-not-found
kubectl delete -k 08-kustomize\overlays\prod --ignore-not-found
kubectl apply -f namespace.yaml
cd 09-helm
```

### Step 2. 저장소 등록 & 차트 살펴보기

```powershell
helm repo add podinfo https://stefanprodan.github.io/podinfo
helm repo update
helm search repo podinfo
helm search repo podinfo --versions | Select-Object -First 5     # 차트 버전 목록
```

| 열 | 의미 |
| --- | --- |
| CHART VERSION | **차트 자체**의 버전 (템플릿이 바뀌면 올라감) |
| APP VERSION | 차트가 설치하는 **앱(podinfo)** 의 버전 |

🔍 차트의 APP VERSION(예: 6.17.x)이 01~08에서 쓴 이미지(6.7.1)보다 최신이다. 차트는 기본으로 자기 APP VERSION의 이미지를 설치한다.

설정 가능한 값 보기:

```powershell
helm show values podinfo/podinfo > podinfo-default-values.yaml
code podinfo-default-values.yaml          # VS Code로 열기 (메모장도 OK)
```

🔍 `replicaCount`, `ui.message`, `ui.color`, `service.type`, `hpa.enabled`, `ingress.enabled`... 01~07에서 직접 써봤던 것들이 **전부 옵션으로** 들어 있다.

### Step 3. 설치하기 전에 미리 보기

```powershell
helm template my-podinfo podinfo/podinfo -n lab | Select-Object -First 80
```

✅ 클러스터에 설치하지 않고 **만들어질 YAML만 출력**한다. 01에서 직접 쓴 Deployment, Service와 구조가 같다.

### Step 4. 설치

```powershell
helm install my-podinfo podinfo/podinfo -n lab `
  --set replicaCount=3 `
  --set ui.message="hello helm!"

helm list -n lab
kubectl get all -n lab
```

✅ Release 이름(`my-podinfo`)이 리소스 이름이 된다.

```powershell
kubectl port-forward svc/my-podinfo 8080:9898 -n lab
```

> 💡 이 차트의 Service 포트는 80이 아니라 **9898**이다(`service.externalPort`). 우리가 만든 Service와 다르다. 차트마다 기본값이 다르니 `kubectl get svc -n lab`으로 꼭 확인하자.

### Step 5. values 파일로 설정 관리

`--set`을 계속 쓰면 무엇을 설정했는지 기록이 안 남는다. 파일로 관리하자.

📄 `my-values.yaml`

```yaml
replicaCount: 2
ui:
  message: "hello from values file"
  color: "#6a1b9a"
resources:
  requests:
    cpu: 50m
    memory: 64Mi
```

```powershell
# 바뀔 내용 미리 보기 (helm-diff 플러그인 없이 kubectl diff 활용)
helm template my-podinfo podinfo/podinfo -n lab -f my-values.yaml | kubectl diff -n lab -f -
helm upgrade my-podinfo podinfo/podinfo -n lab -f my-values.yaml
kubectl get pods -n lab -w
```

✅ 보라색 배경, replicas 2개로 바뀐다.

### Step 6. 이력 & 롤백

```powershell
helm history my-podinfo -n lab
```

```
REVISION  STATUS      CHART           APP VERSION  DESCRIPTION
1         superseded  podinfo-6.x.x   6.x.x        Install complete
2         deployed    podinfo-6.x.x   6.x.x        Upgrade complete
```

```powershell
helm rollback my-podinfo 1 -n lab
helm history my-podinfo -n lab        # 롤백도 새 리비전(3)으로 기록된다
helm get values my-podinfo -n lab     # 현재 적용된 설정값
helm get manifest my-podinfo -n lab   # 현재 적용된 최종 YAML
```

🔍 **01의 `kubectl rollout undo`와 비교**

| | `kubectl rollout undo` | `helm rollback` |
| --- | --- | --- |
| 되돌리는 대상 | **Deployment 하나** | 차트에 포함된 **모든 리소스** (Service, ConfigMap, HPA ...) |
| 기록 | ReplicaSet | Helm Release 기록 |

### Step 7. Helm은 기록을 어디에 저장할까?

```powershell
kubectl get secret -n lab -l owner=helm
```

```
NAME                               TYPE                 DATA
sh.helm.release.v1.my-podinfo.v1   helm.sh/release.v1   1
sh.helm.release.v1.my-podinfo.v2   helm.sh/release.v1   1
sh.helm.release.v1.my-podinfo.v3   helm.sh/release.v1   1
```

✅ 리비전마다 Secret이 하나씩 있다. 차트, values, 최종 YAML이 압축돼서 들어 있다. **Helm에는 별도 서버가 없고**, 기록도 클러스터의 Secret에 둔다.

### Step 8. 차트 기능 켜보기 (HPA)

```powershell
helm upgrade my-podinfo podinfo/podinfo -n lab -f my-values.yaml `
  --set hpa.enabled=true --set hpa.maxReplicas=5 --set hpa.cpu=50
kubectl get hpa -n lab
```

🔍 03에서 직접 쓴 HPA YAML이 옵션 하나로 생겼다. 03을 직접 해봤기 때문에 **이 옵션이 무슨 일을 하는지** 안다. 이게 YAML부터 배운 이유다.
> 💡 HPA가 TARGETS `<unknown>`이면 metrics-server가 켜져 있는지 확인한다 (03 참고).

### Step 9. 삭제

```powershell
helm uninstall my-podinfo -n lab
kubectl get all -n lab
kubectl get secret -n lab -l owner=helm     # 기록 Secret도 같이 지워진다
```

---

## Part B. 내 차트 만들기 ⭐

01~02의 YAML을 템플릿으로 바꿔서 **mypodinfo** 차트를 만든다.

### 최종 폴더 구조

```
09-helm/
├── guideline.md
├── my-values.yaml
└── mypodinfo/
    ├── Chart.yaml
    ├── values.yaml
    ├── values-prod.yaml
    └── templates/
        ├── deployment.yaml
        ├── service.yaml
        └── NOTES.txt
```

```powershell
New-Item -ItemType Directory -Force mypodinfo\templates
```

> 💡 `helm create mypodinfo`를 하면 뼈대를 자동으로 만들어 준다. 하지만 기능이 많아서 처음 보기엔 복잡하다. 이번에는 **필요한 것만 직접** 만들고, 다 만든 뒤에 `helm create`로 만든 것과 비교해 보자.

### Step 10. `mypodinfo/Chart.yaml`

```yaml
apiVersion: v2
name: mypodinfo
description: hello_k8s 실습용 podinfo 차트
type: application
version: 0.1.0           # 차트 버전 (템플릿을 바꾸면 올린다)
appVersion: "6.7.1"      # 앱 버전 (기본 이미지 태그로 쓸 것)
```

### Step 11. `mypodinfo/values.yaml`

**바꾸고 싶은 값만** 여기로 뺀다.

```yaml
replicaCount: 2

image:
  repository: ghcr.io/stefanprodan/podinfo
  tag: ""                # 비워두면 Chart.yaml의 appVersion 사용

ui:
  message: "hello from mypodinfo chart!"
  color: "#34577c"

service:
  type: ClusterIP
  port: 80

resources:
  requests:
    cpu: 50m
    memory: 64Mi
  limits:
    cpu: 200m
    memory: 128Mi

probes:
  enabled: true
```

### Step 12. `mypodinfo/templates/deployment.yaml`

02의 `deployment.yaml`과 나란히 놓고, 바뀌는 부분을 비교하면서 타이핑하자.

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ .Release.Name }}                      # 릴리스 이름을 리소스 이름으로
  labels:
    app: {{ .Release.Name }}
    chart: {{ .Chart.Name }}-{{ .Chart.Version }}
spec:
  replicas: {{ .Values.replicaCount }}
  selector:
    matchLabels:
      app: {{ .Release.Name }}
  template:
    metadata:
      labels:
        app: {{ .Release.Name }}
    spec:
      containers:
        - name: podinfo
          image: "{{ .Values.image.repository }}:{{ .Values.image.tag | default .Chart.AppVersion }}"
          ports:
            - name: http
              containerPort: 9898
          env:
            - name: PODINFO_UI_MESSAGE
              value: {{ .Values.ui.message | quote }}
            - name: PODINFO_UI_COLOR
              value: {{ .Values.ui.color | quote }}
          resources:
            {{- toYaml .Values.resources | nindent 12 }}
          {{- if .Values.probes.enabled }}
          readinessProbe:
            httpGet:
              path: /readyz
              port: http
            periodSeconds: 5
            failureThreshold: 2
          livenessProbe:
            httpGet:
              path: /healthz
              port: http
            periodSeconds: 10
            failureThreshold: 3
          {{- end }}
```

### 템플릿 문법 해설

| 문법 | 의미 |
| --- | --- |
| `{{ .Values.xxx }}` | values.yaml의 값 |
| `{{ .Release.Name }}` | `helm install <이름>`에서 준 릴리스 이름 |
| `{{ .Release.Namespace }}` | `-n`으로 준 네임스페이스 |
| `{{ .Chart.AppVersion }}` | Chart.yaml의 값 |
| `\| default X` | 값이 비어 있으면 X 사용 |
| `\| quote` | 따옴표로 감싸기 (`#34577c`처럼 YAML에서 주석으로 오해할 수 있는 값에 필수) |
| `toYaml ... \| nindent 12` | 객체를 YAML로 바꾸고, 줄을 바꾼 뒤 12칸 들여쓰기 |
| `{{- ... }}` | 왼쪽 공백과 줄바꿈 제거 (빈 줄이 안 생기게) |
| `{{ if }} ... {{ end }}` | 조건부로 블록 넣기 |

> ⚠️ Helm 템플릿의 가장 흔한 에러는 **들여쓰기**다. `nindent` 숫자가 틀리면 YAML이 깨진다.

### Step 13. `mypodinfo/templates/service.yaml`

```yaml
apiVersion: v1
kind: Service
metadata:
  name: {{ .Release.Name }}
  labels:
    app: {{ .Release.Name }}
spec:
  type: {{ .Values.service.type }}
  selector:
    app: {{ .Release.Name }}
  ports:
    - name: http
      port: {{ .Values.service.port }}
      targetPort: http
```

### Step 14. `mypodinfo/templates/NOTES.txt`

설치가 끝나면 화면에 보여줄 안내문이다.

```
🎉 {{ .Release.Name }} 설치 완료!

브라우저로 접속하려면:
  kubectl port-forward svc/{{ .Release.Name }} 8080:{{ .Values.service.port }} -n {{ .Release.Namespace }}
  → http://localhost:8080

메시지: {{ .Values.ui.message }}
```

### Step 15. 검사 → 렌더링 → 설치

```powershell
helm lint mypodinfo                                # 문법 검사
helm template blue mypodinfo -n lab                # 최종 YAML 확인
helm install blue mypodinfo -n lab --set ui.message="I am BLUE" --set ui.color="#1565c0"
```

✅ NOTES.txt 내용이 출력된다.

### Step 16. 같은 차트로 릴리스 두 개 ⭐

```powershell
helm install green mypodinfo -n lab --set ui.message="I am GREEN" --set ui.color="#2e7d32"
helm list -n lab
kubectl get deploy,svc -n lab
```

✅ `blue`, `green` 두 벌이 충돌 없이 떠 있다. **리소스 이름과 라벨을 `.Release.Name`으로 만들었기 때문**이다.

🔍 07에서 green을 만들 때 **이름과 라벨을 4군데 직접 고쳤던 것**과 비교해 보자. 차트로 만들면 이 실수를 할 수가 없다.

### Step 17. 환경별 values 파일

📄 `mypodinfo/values-prod.yaml`

```yaml
replicaCount: 3
image:
  tag: "6.7.0"
ui:
  message: "hello from PROD"
resources:
  requests:
    cpu: 100m
    memory: 128Mi
  limits:
    cpu: 500m
    memory: 256Mi
```

```powershell
helm template blue mypodinfo -f mypodinfo/values-prod.yaml | Select-String -Pattern "replicas|image:|cpu"
helm upgrade blue mypodinfo -n lab -f mypodinfo/values-prod.yaml
helm history blue -n lab
```

🔍 values 파일은 **values.yaml 위에 덮어쓰기**된다. values-prod.yaml에 없는 키(`ui.color` 등)는 values.yaml 값을 그대로 쓴다. 우선순위: `values.yaml` < `-f 파일` < `--set`

❓ blue의 배경색을 확인해 보자.

```powershell
kubectl get deploy blue -n lab -o jsonpath='{.spec.template.spec.containers[0].env}'
```

Step 15에서 `--set ui.color="#1565c0"`(파란색)으로 설치했는데, 지금은 `#34577c`(values.yaml 기본값)로 돌아가 있다. **upgrade는 이전 `--set` 값을 기억하지 않고** 이번에 준 값으로만 새로 계산하기 때문이다. 이전 값을 유지하려면 `--reuse-values`를 쓰거나, 처음부터 모든 설정을 values 파일로 관리한다. 실무에서 "업그레이드했더니 설정이 날아갔다"의 흔한 원인이다.

### Step 18. (보너스) ConfigMap이 바뀌면 자동 재배포 (checksum 트릭)

04에서 "ConfigMap을 바꿔도 파드가 재시작되지 않는다", 08에서 "Kustomize는 해시로 해결한다"를 봤다. Helm에서는 이렇게 해결한다.

`templates/configmap.yaml` 추가:

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ .Release.Name }}-env
data:
  PODINFO_UI_MESSAGE: {{ .Values.ui.message | quote }}
  PODINFO_UI_COLOR: {{ .Values.ui.color | quote }}
```

`templates/deployment.yaml`에서:

```yaml
  template:
    metadata:
      labels:
        app: {{ .Release.Name }}
      annotations:
        checksum/config: {{ include (print $.Template.BasePath "/configmap.yaml") . | sha256sum }}
    spec:
      containers:
        - name: podinfo
          # ...
          envFrom:                                  # env 블록 대신
            - configMapRef:
                name: {{ .Release.Name }}-env
```

🔍 ConfigMap 내용의 해시를 파드 템플릿 어노테이션에 넣는다. 값이 바뀌면 해시가 바뀌고 → 템플릿이 바뀌고 → 롤링 업데이트가 일어난다.

```powershell
helm upgrade blue mypodinfo -n lab --reuse-values --set ui.message="checksum works!"
kubectl get pods -n lab -w
```

### Step 19. `helm create`와 비교

```powershell
helm create compare-chart
Get-ChildItem compare-chart -Recurse | Select-Object FullName
```

🔍 `_helpers.tpl`(이름 생성 함수), `serviceaccount.yaml`, `hpa.yaml`, `ingress.yaml`, `tests/`... 실무 차트에 필요한 것들이 들어 있다. 하나씩 열어보면 내가 만든 차트보다 무엇이 더 있는지 보인다.

🔍 Helm 4의 뼈대에는 **`httproute.yaml`** 도 있다. 07에서 소개한 Ingress의 후속 표준 **Gateway API**의 리소스다. Helm 기본 뼈대에까지 들어갈 정도로 Gateway API가 표준이 되어 가고 있다.

```powershell
Remove-Item -Recurse compare-chart        # 다 봤으면 삭제
```

---

## Step 20. Kustomize vs Helm 정리

| | Kustomize (08) | Helm (09) |
| --- | --- | --- |
| 원본 | 그대로 apply 가능한 YAML | `{{ }}` 템플릿 (그대로는 apply 불가) |
| 환경별 차이 | overlay + patch | values 파일 |
| 설치 단위 | 리소스 묶음 | **Release** (이름, 리비전, 롤백) |
| 롤백 | Git으로 되돌리기 | `helm rollback` |
| 배포 공유 | Git 저장소 | **차트 저장소** (`helm repo`, OCI 레지스트리) |
| 같은 앱 여러 벌 | overlay를 여러 개 | `helm install` 이름만 바꿔서 |
| 학습 곡선 | 낮음 | 템플릿 문법, 들여쓰기 |
| 많이 쓰는 곳 | 내가 만든 앱의 환경별 배포 | 남이 만든 앱 설치 (Prometheus, Argo CD, DB 등) |

> 💡 둘은 경쟁 관계라기보다 **같이 쓰는 경우가 많다.** 남이 만든 앱은 Helm으로, 내 앱은 Kustomize로. Argo CD(5단계)는 둘 다 지원한다.

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
| --- | --- |
| `cannot re-use a name that is still in use` | 같은 이름의 Release가 이미 있음. `helm list -A` |
| `rendered manifests contain a resource that already exists` | Helm이 관리하지 않는 같은 이름의 리소스가 있음 (예: 01에서 만든 `podinfo`). 이전 실습을 지우고 설치 |
| `YAML parse error` / `error converting YAML to JSON` | 템플릿 들여쓰기 오류. `helm template`으로 출력 확인 |
| `nil pointer evaluating interface {}.xxx` | values.yaml에 없는 키를 참조함. 오타 확인 |
| 색상 값이 사라짐 | `#`이 YAML 주석으로 해석됨. `\| quote` 사용 |
| `--set`으로 준 값이 다음 upgrade에서 사라짐 | upgrade는 기본으로 values를 새로 계산한다. `--reuse-values`나 values 파일 사용 |

---

## 🧹 정리

```powershell
helm uninstall blue green -n lab
helm list -A
```

---

## ✅ 체크리스트

### Part A. 남의 차트

- [x] `helm repo add`, `search`, `show values`로 차트 살펴보기
- [x] `helm template`으로 설치 전 YAML 확인
- [x] `--set`으로 설치, values 파일로 upgrade
- [x] `history`, `rollback`, `get values`, `get manifest`
- [x] Release 기록이 Secret에 있는 것 확인
- [x] 옵션 하나로 HPA 켜보기 (03과 비교)
- [x] `helm uninstall`

### Part B. 내 차트

- [ x] Chart.yaml, values.yaml, templates 작성
- [x] `helm lint`, `helm template`으로 검사
- [x] 같은 차트로 blue, green 두 릴리스 설치 (07과 비교)
- [x] values-prod.yaml로 환경별 설정, 우선순위 확인
- [x] (보너스) checksum 어노테이션으로 ConfigMap 변경 시 자동 재배포
- [x] `helm create`로 만든 차트와 비교
- [x] Kustomize vs Helm 정리표 읽고 내 생각 정리

## 🎉 00_podinfo 완료

여기까지 했다면 Stateless 앱 배포의 핵심은 다 해본 것이다.
➡️ 다음은 루트 README의 **3단계: 여러 계층 앱** (`01_multi-tier`)
