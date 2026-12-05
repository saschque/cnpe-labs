# Domain 3 – Platform APIs and Self-Service Capabilities (25 %)

Competencies from the curriculum:
- Designing and creating Custom Resource Definitions (CRDs) for platform services
- Implementing workflows for self-service provisioning using platform APIs
- Using Kubernetes operators for platform automation and integration
- Using automation frameworks for self-service provisioning

Tools needed: `./setup/install.sh crossplane kyverno argo_workflows`

> **Crossplane mental model:** XRD = schema (the API) · XR = instance (the request) ·
> Composition = recipe (what gets built from it) · Function = logic inside the recipe.
> The solutions use **Crossplane v2** (namespaced XRs, no claims). For v1, see the notes in the
> solutions – in the exam, check with `kubectl get crd | grep crossplane` and `helm list -A`
> which version is running.

---

## Task 3.1 – Design a CRD ⏱ 10 min

📖 Docs: [CustomResourceDefinitions](https://kubernetes.io/docs/tasks/extend-kubernetes/custom-resources/custom-resource-definitions/)

Create a CRD for the platform API `databases.platform.example.org`:
- Kind `Database`, plural `databases`, short name `db`, category `platform`, **namespaced**
- Version `v1alpha1` (served, storage)
- `spec`:
  - `engine` – required, enum `postgres` | `mysql`
  - `version` – string, required
  - `storageGB` – integer, 1–100, default 10
  - `highAvailability` – boolean, default `false`
- `status` subresource with the field `phase` (string)
- Additional columns in `kubectl get db`: `ENGINE`, `VERSION`, `PHASE`, `AGE`

Test: An object with `engine: oracle` or `storageGB: 500` must be rejected.

---

## Task 3.2 – CEL validation & versioning ⏱ 7 min

📖 Docs: [CRD validation rules](https://kubernetes.io/docs/tasks/extend-kubernetes/custom-resources/custom-resource-definitions/) · [CRD versioning](https://kubernetes.io/docs/tasks/extend-kubernetes/custom-resources/custom-resource-definition-versioning/) · [CEL](https://kubernetes.io/docs/reference/using-api/cel/)

Extend the CRD from 3.1:
1. Rule via `x-kubernetes-validations`: if `highAvailability: true`, then `storageGB >= 20` is
   required. Error message: "HA requires at least 20 GB".
2. `engine` must **not be changed** after creation (immutability rule with `oldSelf`).
3. Add a version `v1beta1` (served, **not** storage). Mark `v1alpha1` as `deprecated` with a warning.

---

## Task 3.3 – Crossplane: a Composition for the platform API ⏱ 10 min

📖 Docs: [XRDs](https://docs.crossplane.io/latest/composition/composite-resource-definitions/) · [Compositions](https://docs.crossplane.io/latest/composition/compositions/) · [Patch & transform](https://docs.crossplane.io/latest/guides/function-patch-and-transform/)

The platform team has already installed the function, the RBAC and the **XRD** (the `WebApp` API):
```bash
kubectl apply -f 03-platform-apis/solutions/3.3-setup.yaml
kubectl get xrd ; kubectl explain webapp.spec       # fields: image, replicas (default 1), port (default 80)
```
Developers should be able to order a web app with a single object:

```yaml
apiVersion: platform.example.org/v1alpha1
kind: WebApp
metadata:
  name: shop
  namespace: team-a
spec:
  image: nginx:1.27
  replicas: 2
  port: 80
```

1. Create a Composition `webapp-basic` (pipeline mode, function `function-patch-and-transform`) for
   `WebApp` that creates a **Deployment** and a **Service**, both named like the WebApp (e.g. `shop`).
   `image`, `replicas` and `port` are patched from the WebApp.
2. Write the internal URL `http://<name>.<namespace>.svc` to the WebApp's `status.url`.
3. Create the WebApp `shop` above and check with `crossplane beta trace webapp shop -n team-a`.

> 💡 Build it in small steps: first only the Deployment with the `image` patch, create `shop`, check
> with `trace` – then add the other patches, the Service and the URL.

---

## Task 3.4 – Crossplane troubleshooting ⏱ 7 min

📖 Docs: [Troubleshooting](https://docs.crossplane.io/latest/guides/troubleshoot-crossplane/) · [Crossplane CLI](https://docs.crossplane.io/cli/latest/command-reference/)

```bash
kubectl apply -f 03-platform-apis/solutions/3.4-broken-webapp.yaml
```
Requires 3.3. The WebApp `broken` does not become `Ready`. Find the cause(s). Useful commands:
`kubectl describe webapp`, `crossplane beta trace`, `kubectl get composition`,
`kubectl -n crossplane-system logs deploy/crossplane`, `kubectl get functions`.

---

## Task 3.5 – Working with operators ⏱ 6 min

📖 Docs: [Operator pattern](https://kubernetes.io/docs/concepts/extend-kubernetes/operator/) · [kubectl explain](https://kubernetes.io/docs/reference/kubectl/generated/kubectl_explain/) · [argocd-cmd-params-cm](https://argo-cd.readthedocs.io/en/stable/operator-manual/argocd-cmd-params-cm-yaml/)

Crossplane, Argo CD, Flux, Kyverno … are all operators. Needs Argo CD (`./setup/install.sh argocd`)
and, for the `webapp` part, 3.3. Answer using `kubectl`:
1. Which CRDs does Argo CD ship? (`kubectl api-resources --api-group=argoproj.io`)
2. Which controller reconciles `Application` objects, and which ServiceAccount does it run as?
3. Which cluster-wide permissions does this ServiceAccount have? (`kubectl auth can-i --list --as=...`)
4. Use `kubectl explain application.spec.syncPolicy --recursive` and
   `kubectl explain webapp.spec` to find a CRD's fields without docs.
5. Set the Argo CD application controller to log level `debug` without using Helm
   (tip: ConfigMap `argocd-cmd-params-cm`).

---

## Task 3.6 – Self-service namespaces with Kyverno `generate` ⏱ 8 min

📖 Docs: [Kyverno generate](https://kyverno.io/docs/policy-types/cluster-policy/generate/)

When a developer creates a namespace with the labels `platform.example.org/tenant=true` and
`team=<name>`, the platform should **automatically** create:
- a `ResourceQuota` `tenant-quota` (requests.cpu 2, requests.memory 4Gi)
- a `NetworkPolicy` `default-deny` (ingress)
- a `RoleBinding` `team-edit` that gives the group `<team>-devs` the ClusterRole `edit`
- a `LimitRange` `tenant-defaults` with container default requests `100m` CPU / `128Mi` memory
  (because of the quota, every pod must specify requests – the defaults fill them in)

The generated resources should be kept in sync (`synchronize: true`). The name of the ClusterPolicy
is up to you.

> 💡 Kyverno may only generate resource kinds it has RBAC for. Give its background (and admission)
> controller the rights via a ClusterRole with the labels
> `rbac.kyverno.io/aggregate-to-background-controller: "true"` and
> `rbac.kyverno.io/aggregate-to-admission-controller: "true"`.

---

## Task 3.7 – Self-service workflow with Argo Workflows ⏱ 10 min

📖 Docs: [Kubernetes resources](https://argo-workflows.readthedocs.io/en/latest/walk-through/kubernetes-resources/) · [Service accounts](https://argo-workflows.readthedocs.io/en/latest/service-accounts/) · [Workflow RBAC](https://argo-workflows.readthedocs.io/en/latest/workflow-rbac/)

Create a `WorkflowTemplate` `provision-tenant` in namespace `argo` with the parameters `team` and
`cpu`. The workflow should:
1. Create the namespace `tenant-<team>` with the labels from 3.6 plus the label
   `requested-cpu: <cpu>` (resource template, `action: create`)
2. Wait until the ResourceQuota `tenant-quota` exists (Kyverno generated it) – e.g. a resource
   template with `action: get` plus a `retryStrategy`
3. Create the WebApp `welcome` (from 3.3, image `nginx:1.27`) in the new namespace – it must become
   `Ready` (if its pods are rejected by the quota, check the LimitRange from 3.6)

The workflow's ServiceAccount needs the right permissions for this – create a ServiceAccount
(name up to you) in `argo` with a ClusterRole/ClusterRoleBinding and use it in the template.

> 💡 Besides namespaces, resourcequotas and webapps, the ServiceAccount also needs `create`/`patch`
> on `workflowtaskresults` (API group `argoproj.io`) – the Argo executor writes step results with it.
> Without it every step fails with "forbidden" (you saw that error in 2.8 with the `default` SA).
Requires 3.3 and 3.6 (Crossplane, Kyverno and Argo Workflows at the same time – heavy on 8 GB).

---

## Task 3.8 – RBAC for the platform API ⏱ 5 min

📖 Docs: [RBAC](https://kubernetes.io/docs/reference/access-authn-authz/rbac/)

Developers in the group `team-a-devs` should, in namespace `team-a`,
- be allowed to **create, update, delete and read** `webapps` (API group `platform.example.org`,
  the platform API from 3.3),
- only be allowed to **read** `deployments` and `services`.

Create the `Role` `webapp-author` and a `RoleBinding`, and check both cases with `kubectl auth can-i`.

> 💡 Without Crossplane, the `WebApp` CRD does not exist yet and `kubectl auth can-i … webapps` always
> answers `no`. The Role still works – test it after 3.3, or check it with a `SubjectAccessReview`
> (`kubectl create -f sar.yaml -o jsonpath='{.status.allowed}'`).

---

# More exercises

## Task 3.9 – Size profiles via map transform & composition selector ⏱ 12 min

📖 Docs: [Patch & transform](https://docs.crossplane.io/latest/guides/function-patch-and-transform/) · [Composite resources](https://docs.crossplane.io/latest/composition/composite-resources/) · [XRDs](https://docs.crossplane.io/latest/composition/composite-resource-definitions/)

Instead of replicas, developers should only specify a **size**.
1. Extend the XRD `webapps.platform.example.org` with the optional field `spec.size`
   (enum `small` | `medium` | `large`, default `small`) and the status field
   `status.availableReplicas` (integer).
2. Create a second Composition `webapp-sized` with the label `profile: sized` that
   - translates `size` into replicas via a **map transform**: small→1, medium→2, large→4,
   - also translates `size` into a memory request: small→`128Mi`, medium→`256Mi`, large→`512Mi`,
   - otherwise creates a Deployment and a Service like `webapp-basic`.
3. Create the WebApp `catalog` (namespace `team-a`, image `nginx:1.27`, `size: medium`) that
   selects the Composition **via the label selector** (not by name) –
   in Crossplane v2: `spec.crossplane.compositionSelector`.

---

## Task 3.10 – Reporting status back ⏱ 5 min

📖 Docs: [Patch & transform](https://docs.crossplane.io/latest/guides/function-patch-and-transform/) · [XRDs](https://docs.crossplane.io/latest/composition/composite-resource-definitions/)

Extend `webapp-sized` so that the Deployment's `status.availableReplicas` ends up in the WebApp's
`status.availableReplicas` (`ToCompositeFieldPath`). Add a printer column `AVAILABLE` for it to the
XRD (not `READY` – Crossplane already shows its own `READY` column for the Ready condition). Check with `kubectl -n team-a get webapp catalog`.

---

## Task 3.11 – Guardrails for the platform API ⏱ 7 min

📖 Docs: [Kyverno validate](https://kyverno.io/docs/policy-types/cluster-policy/validate/)

Create a Kyverno `ClusterPolicy` `webapp-guardrails` (Enforce) for `WebApp` objects:
1. In namespaces with the label `env=dev`, at most `replicas: 2` and only `size: small` or
   `medium` are allowed.
2. Everywhere: `spec.image` must not end with `:latest`.

Test with `kubectl apply --dry-run=server`.

---

## Task 3.12 – Package lifecycle of an operator ⏱ 8 min

📖 Docs: [Functions](https://docs.crossplane.io/latest/packages/functions/) · [Providers (revisions)](https://docs.crossplane.io/latest/packages/providers/)

Crossplane packages (providers, functions, configurations) are rolled out through revisions.
1. List the `FunctionRevision`s of `function-patch-and-transform` (`kubectl get functionrevisions`).
   Which one is active (column `STATE`)?
2. Set `revisionActivationPolicy: Manual` on the function.
3. Change the package version to a **different** available version (e.g. `v0.11.3`, see the
   GitHub releases of `crossplane-contrib/function-patch-and-transform`). Watch the revisions:
   a new one appears, but Crossplane does **not** activate it.
4. Activate the new revision manually (`spec.desiredState: Active` on the `FunctionRevision`)
   until the function is `HEALTHY` again. How would you roll back?

> ⚠️ Do 3.12 **last** in this domain. With Crossplane 2.x, after switching to `Manual` and
> changing the version, **no** revision is active until you activate one – every Composition that
> uses the function (3.3, 3.9) stops working in the meantime. That's exactly the risk of manual
> activation in production.

---

✅ Check: `./03-platform-apis/verify.sh`
📖 Solutions: [`solutions/`](solutions/)
