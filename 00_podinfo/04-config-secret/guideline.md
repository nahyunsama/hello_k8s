# 04. ConfigMap과 Secret으로 설정 주입하기

> 지금까지는 `PODINFO_UI_MESSAGE`를 `deployment.yaml`에 직접 적었다.
> 그러면 문구 하나 바꾸려고 해도 Deployment를 고쳐야 하고, 비밀번호 같은 값도 Deployment에 그대로 노출된다.
> **설정은 ConfigMap으로, 비밀 값은 Secret으로** 분리해 보자.

---

## 0. 개념

| | ConfigMap | Secret |
|---|---|---|
| 용도 | 일반 설정 (문구, 색상, 기능 플래그, 설정 파일) | 비밀 값 (비밀번호, API 키, 인증서) |
| 저장 형태 | 평문 | **base64 인코딩** (암호화 아님!) |
| 크기 제한 | 1MiB | 1MiB |

### 파드에 넣는 방법 2가지

| 방식 | 예시 | 값을 바꾸면 |
|---|---|---|
| **환경 변수** (`env`, `envFrom`) | `PODINFO_UI_MESSAGE=hello` | ❌ 파드를 **재시작해야** 반영 |
| **파일 마운트** (`volumes`) | `/podinfo/config/app.yaml` | ✅ 잠시 뒤 파일 내용이 **자동으로 바뀐다** (앱이 다시 읽어야 의미 있음) |

> 💡 환경 변수는 프로세스가 **시작할 때 한 번** 복사되는 값이라서 실행 중에는 바뀌지 않는다.

---

## Step 1. 준비

### 폴더 구조
```
04-config-secret/
├── guideline.md
├── deployment.yaml     ← 02 복사 후 수정
├── service.yaml        ← 02 복사
├── configmap.yaml      ← Step 2
└── secret.yaml         ← Step 3
```

### 파일 복사
03의 deployment에는 `replicas`가 없다(HPA용). 이번 실습은 HPA가 필요 없으니 **02의 파일을 복사**한다.
```powershell
cd C:\Users\hamna\Documents\hello_k8s\00_podinfo
kubectl delete -f 03-resources-hpa\ --ignore-not-found
cd 04-config-secret
Copy-Item ..\02-probes\deployment.yaml .
Copy-Item ..\02-probes\service.yaml .
```
> ⚠️ 02에서 넣은 `command: ["sh", "-c", ... sleep 30 ...]` 줄이 남아 있다면 지운다.

---

## Step 2. ConfigMap 만들기

환경 변수용과 파일용 두 개를 만든다.

📄 `configmap.yaml`
```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: podinfo-env          # 환경 변수로 넣을 값들
  namespace: lab
data:
  PODINFO_UI_MESSAGE: "hello from configmap!"
  PODINFO_UI_COLOR: "#2e7d32"         # podinfo 배경색
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: podinfo-files        # 파일로 마운트할 값들
  namespace: lab
data:
  app.yaml: |                # 키 이름이 파일 이름, 값이 파일 내용
    greeting: hello
    feature:
      darkMode: true
```
> 💡 `---`로 한 파일에 리소스 여러 개를 넣을 수 있다.
> 💡 `|`는 여러 줄 문자열이라는 뜻이다. 아래 줄들이 그대로 파일 내용이 된다.

### deployment.yaml 수정
① 기존 `env:` 블록을 **지우고** `envFrom:`으로 바꾼다.
```yaml
          # env:                           ← 기존 블록 삭제
          #   - name: PODINFO_UI_MESSAGE
          #     value: "hello k8s!"
          envFrom:
            - configMapRef:
                name: podinfo-env          # 이 ConfigMap의 모든 키를 환경 변수로
```

② `containers:` 아래 컨테이너에 `volumeMounts:`를 추가하고, `containers:`와 **같은 들여쓰기**로 `volumes:`를 추가한다.
```yaml
    spec:
      containers:
        - name: podinfo
          # ... (image, ports, envFrom, resources, probes 등 기존 내용)
          volumeMounts:
            - name: config-files
              mountPath: /podinfo/config   # 이 폴더에 파일로 나타난다
              readOnly: true
      volumes:                             # ← containers와 같은 들여쓰기
        - name: config-files
          configMap:
            name: podinfo-files
```

### 적용 & 확인
```powershell
kubectl apply -f .
kubectl rollout status deploy/podinfo -n lab
```
> ⚠️ ConfigMap보다 Deployment가 먼저 만들어지면 파드가 잠깐 `CreateContainerConfigError`가 될 수 있다. ConfigMap이 생기면 저절로 복구된다.

환경 변수 확인 (`exec deploy/...`는 파드 하나를 골라서 실행해 준다):
```powershell
kubectl exec deploy/podinfo -n lab -- env | Select-String PODINFO
```
🔍 내가 넣지 않은 `PODINFO_SERVICE_HOST`, `PODINFO_PORT=tcp://10.x.x.x:80` 같은 값도 보인다. K8s는 **같은 네임스페이스의 Service 정보를 환경 변수로 자동으로 넣어준다.** DNS가 없던 시절의 방식이다. Service 이름이 `podinfo`라서 접두사가 겹쳐 보이는 것이다. 지금은 보통 DNS(`podinfo.lab.svc.cluster.local`)를 쓴다. 파드 spec에 `enableServiceLinks: false`를 주면 끌 수 있다.
파일 확인:
```powershell
kubectl exec deploy/podinfo -n lab -- ls -la /podinfo/config
kubectl exec deploy/podinfo -n lab -- cat /podinfo/config/app.yaml
```
브라우저로 확인:
```powershell
kubectl port-forward svc/podinfo 8080:80 -n lab
```
✅ http://localhost:8080 에서 **초록색 배경**과 "hello from configmap!"이 보인다.

🔍 `ls -la` 결과를 자세히 보면 `app.yaml`이 `..data/app.yaml`을 가리키는 **심볼릭 링크**다. K8s는 값이 바뀌면 새 폴더를 만들고 링크만 한 번에 바꿔치기한다. 그래서 앱이 반쯤 바뀐 파일을 읽을 일이 없다.

---

## Step 3. Secret 만들기

📄 `secret.yaml`
```yaml
apiVersion: v1
kind: Secret
metadata:
  name: podinfo-secret
  namespace: lab
type: Opaque
stringData:                     # 평문으로 쓰면 K8s가 base64로 바꿔서 저장한다
  DB_PASSWORD: "s3cr3t-p@ss"
  api-key.txt: "abcd-1234-efgh"
```
> 💡 `data:`를 쓰면 값을 직접 base64로 인코딩해서 넣어야 한다. 손으로 쓸 때는 `stringData:`가 편하다.

### deployment.yaml 수정
① 환경 변수 하나만 골라서 넣기: `envFrom:` 아래에 `env:` 추가
```yaml
          envFrom:
            - configMapRef:
                name: podinfo-env
          env:
            - name: DB_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: podinfo-secret
                  key: DB_PASSWORD
```
② 파일로 마운트하기: `volumeMounts`와 `volumes`에 하나씩 추가
```yaml
          volumeMounts:
            - name: config-files
              mountPath: /podinfo/config
              readOnly: true
            - name: secret-files                 # ← 추가
              mountPath: /podinfo/secret
              readOnly: true
      volumes:
        - name: config-files
          configMap:
            name: podinfo-files
        - name: secret-files                     # ← 추가
          secret:
            secretName: podinfo-secret
```

### 적용 & 확인
```powershell
kubectl apply -f .
kubectl rollout status deploy/podinfo -n lab
kubectl exec deploy/podinfo -n lab -- env | Select-String DB_PASSWORD
kubectl exec deploy/podinfo -n lab -- ls /podinfo/secret
kubectl exec deploy/podinfo -n lab -- cat /podinfo/secret/api-key.txt
```
✅ 환경 변수와 파일 양쪽에서 평문 값이 보인다. **컨테이너 안에서는 디코딩된 값**으로 들어간다.

### ⚠️ base64는 암호화가 아니다
```powershell
kubectl get secret podinfo-secret -n lab -o yaml
```
`data:` 아래 값이 알아보기 힘든 문자열로 보이지만, 그냥 base64 인코딩이다.
```powershell
$enc = kubectl get secret podinfo-secret -n lab -o jsonpath='{.data.DB_PASSWORD}'
[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($enc))
```
✅ 원래 비밀번호가 그대로 나온다.

### 🔍 그럼 Secret은 뭐가 다른가?
- RBAC으로 **Secret 읽기 권한만 따로** 막을 수 있다. ConfigMap은 보여줘도 Secret은 못 보게 할 수 있다.
- 노드에서 파일로 마운트할 때 **메모리(tmpfs)에만** 올리고 디스크에는 쓰지 않는다.
- etcd 암호화 같은 추가 보호 장치를 걸 수 있다.
- 실무에서는 Secret YAML을 **Git에 평문으로 올리지 않는다.** 대신 Sealed Secrets, SOPS, External Secrets Operator(Vault나 AWS Secrets Manager 연동) 같은 도구를 쓴다.

> 이 실습의 `secret.yaml`은 가짜 값이라 Git에 올려도 괜찮다. 진짜 비밀번호는 절대 커밋하지 말자.

---

## Step 4. 실습: 설정을 바꾸면 어떻게 될까? ⭐

### 4-1. ConfigMap 값 바꾸기
`configmap.yaml`에서 두 군데를 바꾼다.
```yaml
  PODINFO_UI_MESSAGE: "changed!"        # ← 환경 변수용
  ...
  app.yaml: |
    greeting: bonjour                   # ← 파일용
```
```powershell
kubectl apply -f configmap.yaml
kubectl get pods -n lab                  # 파드는 재시작되지 않는다
```

### 4-2. 환경 변수 확인
```powershell
kubectl exec deploy/podinfo -n lab -- env | Select-String PODINFO_UI_MESSAGE
```
❓ 결과가 바뀌었을까?

### 4-3. 파일 확인 (1분 정도 기다렸다가)
```powershell
kubectl exec deploy/podinfo -n lab -- cat /podinfo/config/app.yaml
```
❓ 이건 바뀌었을까? 바로 안 바뀌면 30초~1분 뒤에 다시 해보자.

✅ 결과
- 환경 변수: **그대로** "hello from configmap!"
- 파일: 잠시 뒤 **bonjour로 바뀐다** (kubelet이 주기적으로 동기화한다)

> ⚠️ `subPath`로 파일 하나만 마운트한 경우에는 파일도 자동으로 바뀌지 않는다.

### 4-4. 환경 변수까지 반영하기: `rollout restart`
```powershell
kubectl rollout restart deploy/podinfo -n lab
kubectl rollout status deploy/podinfo -n lab
kubectl exec deploy/podinfo -n lab -- env | Select-String PODINFO_UI_MESSAGE
```
✅ 이제 "changed!"가 나온다. 브라우저에서도 확인해 보자. port-forward는 다시 실행해야 한다.

🔍 **restart는 어떻게 동작할까?**
```powershell
kubectl get deploy podinfo -n lab -o jsonpath='{.spec.template.metadata.annotations}'
kubectl rollout history deploy/podinfo -n lab
```
파드 템플릿에 `kubectl.kubernetes.io/restartedAt` 어노테이션이 붙어 있다. **템플릿이 바뀌었으니 새 ReplicaSet이 생기고 롤링 업데이트가 일어난다.** 01에서 배운 것과 같은 원리다.

### ❓ 생각해보기
ConfigMap을 바꿀 때마다 `rollout restart`를 잊지 않고 해야 한다면 불편하다. 자동으로 할 방법은 없을까?
→ 08(Kustomize)의 `configMapGenerator`와 09(Helm)의 checksum 어노테이션이 이 문제를 해결한다. 그때 다시 보자.

---

## Step 5. (보너스) YAML 직접 안 쓰고 만들기
```powershell
kubectl create configmap demo --from-literal=KEY1=value1 --from-file=..\namespace.yaml -n lab --dry-run=client -o yaml
kubectl create secret generic demo-secret --from-literal=password=1234 -n lab --dry-run=client -o yaml
```
`--dry-run=client -o yaml`은 **실제로 만들지 않고 YAML만 출력**한다. 뼈대를 만들 때 유용하다. 파일로 저장하려면 뒤에 `> 파일이름.yaml`을 붙인다.

---

## 🧯 자주 만나는 상황

| 증상 | 원인 / 해결 |
|---|---|
| `CreateContainerConfigError` | 참조한 ConfigMap이나 Secret, 또는 그 안의 키가 없음. `describe pod` → Events |
| 파드가 `ContainerCreating`에서 멈춤 | 볼륨으로 마운트할 ConfigMap이나 Secret이 없음 |
| ConfigMap을 바꿨는데 앱에 반영 안 됨 | 환경 변수 방식이면 `rollout restart` 필요 |
| 파일은 바뀌었는데 앱 동작은 그대로 | 앱이 파일을 시작할 때만 읽음. 앱이 파일 변경을 감지하는 기능을 지원해야 함 |
| Secret 값이 이상하게 들어감 | `data:`에 base64 안 한 평문을 넣음 → `stringData:` 사용 |

---

## 🧹 정리
```powershell
kubectl delete -f .
```

---

## ✅ 체크리스트
- [ ] ConfigMap 2개(환경 변수용, 파일용) 작성
- [ ] `envFrom`으로 환경 변수 주입, 브라우저에서 초록 배경 확인
- [ ] 볼륨으로 파일 마운트, `cat`으로 확인
- [ ] Secret을 `env`(secretKeyRef)와 볼륨 두 방식으로 주입
- [ ] base64를 직접 디코딩해서 암호화가 아님을 확인
- [ ] ConfigMap 수정 → 환경 변수는 그대로, 파일은 바뀌는 것 확인
- [ ] `rollout restart`로 반영하고 `restartedAt` 어노테이션 확인
- [ ] (보너스) `--dry-run=client -o yaml`로 YAML 생성

## 다음 단계
➡️ [05-service-types](../05-service-types/guideline.md): ClusterIP, NodePort, LoadBalancer, Headless로 서비스 노출 방식 비교
