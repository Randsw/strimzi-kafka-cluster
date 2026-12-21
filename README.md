# Use Strimzi to setup Kafka cluster with Schema Registry in Kubernetes

Producer, Consumer and Schema Registry use mTLS to authentificate and authorize in Kafka Cluser.

Alternative authentication methods are also supported: SASL_SSL (SCRAM-SHA-512 over TLS), SASL_PLAINTEXT (SCRAM-SHA-512 over plaintext) and PLAINTEXT (no authentication).

## Requirements

- docker
- kubectl
- kind cli
- helm
- curl and jq (only for `./schema-install.sh`)

## Setup kubernetes cluster

Run `./cluster-setup.sh` and you got 1 control-plane nodes and 3 worker nodes kubernetes cluster with installed ingress-nginx, metallb and 4 proxy image repository in docker containers in one network

## Deploy Kafka and Schema Registry

Run `./kafka-cluster.sh` to deploy 3 Kafka brocker and 3 Kafka KRaft control node and Schema Registry. Schema-registry required special user and topic to storage his data in Kafka so we deploy them too.

Schema-Registry deployed using [ssr-operator.](https://github.com/Randsw/schema-registry-operator-strimzi)

The ssr-operator Helm chart is pinned to `0.0.58` (operator `1.26.0`), which ships the current `StrimziSchemaRegistry` CRD. Operator `1.21.0` promoted the CRD to `strimziregistryoperator.randsw.code/v1beta1` and **stopped serving `v1alpha1`**, so every `StrimziSchemaRegistry` resource must use:

```yaml
apiVersion: strimziregistryoperator.randsw.code/v1beta1
kind: StrimziSchemaRegistry
```

The scripts in this repository already use `v1beta1`. The current `spec` includes `securehttp`, `clientauth`, `listener`, `securityprotocol`, `compatibilitylevel`, `heapopts`, `tlssecretname`, `certificate`, `keystoretype`, `kafkastoretopic`, `kafkastoretopicreplicationfactor`, `schemaregistrygroupid`, `mastereligibility`, `replicas`, `configuration`, `service` (with `type`, `port`, `nodeport`, `annotations` and `labels`), `networkpolicy` (with `enabled` and `allowcrossnamespaceingress`) and `template`. `securehttp` and `template` are required. Make sure you install chart `0.0.58` or newer before you apply a CR that uses these fields.

Helm never upgrades CRDs shipped in a chart's `crds/` directory on `helm upgrade`, so the scripts re-apply the CRD from the pinned chart (`helm show crds ssr-operator --repo https://randsw.github.io/schema-registry-operator-strimzi/ --version 0.0.58 | kubectl apply --server-side --force-conflicts -f -`) before creating the `StrimziSchemaRegistry` resource.

When upgrading an **existing** cluster that still runs chart `0.0.42` (operator `1.21.0`) or older:

- If the stored CRs are `v1alpha1` (chart `0.0.38` or older), recreate them as `v1beta1`:
  1. Back them up while `v1alpha1` is still served: `kubectl get strimzischemaregistries -A -o yaml > cr-backup.yaml`.
  2. Delete them (`kubectl delete strimzischemaregistries --all -A`); the operator has no finalizer and does not block deletion. Kubernetes garbage-collects the owned Deployment, Service and secrets.
  3. Run the deployment script. It applies the `v1beta1` CRD and creates the `v1beta1` CR again; the operator recreates the owned Deployment, Service and secrets. If you customised the CR spec, rewrite the backup's `apiVersion` to `strimziregistryoperator.randsw.code/v1beta1` and re-apply it instead of relying on the script's default CR.
- Chart releases `0.0.30` and older shipped the CRD under `templates/`, so `helm uninstall` deleted the CRD and all CRs; follow the [chart README](https://github.com/Randsw/schema-registry-operator-strimzi/tree/main/helm-chart/ssr-operator#crd-lifecycle) migration steps instead of a plain uninstall.
- The current chart renames its namespaced resources from the release `fullname` and qualifies cluster-scoped RBAC names with the release namespace. Upgrading an existing release creates the renamed resources and orphans the old `strimzi-schema-registry-operator-*` objects; delete them manually after the upgrade (see the [chart README](https://github.com/Randsw/schema-registry-operator-strimzi/tree/main/helm-chart/ssr-operator#resource-naming)).
- Upgrading the operator may trigger a one-time rollout of existing Schema Registry deployments even when the CR spec is unchanged: the `specHash` annotation was upgraded from a 32-bit to a 64-bit FNV digest.
- `spec.replicas` no longer defaults to `1` in the CRD. CRs that explicitly set `replicas: 1` remain pinned; remove the field if manual scaling/HPA should be preserved. The scripts in this repository explicitly pin `replicas: 1`.
- If you upgrade an existing release to chart `0.0.58`, the REST checks (`restChecks.enabled=true`, the chart default) add the `Serving` condition and make `Ready` require a successful `/mode` check. See [REST checks and status](#rest-checks-and-status).

User deployed usind `KafkaUser` CR and named `confluent-schema-registry`. The name **must match the `StrimziSchemaRegistry` CR name**, because the operator looks up the KafkaUser secret by the CR name. Strimzi `1.4.0` deprecates the legacy PKCS12 keys (`user.p12`, `user.password`) in favour of PEM keys (`ca.crt`, `user.crt`, `user.key`); the operator prefers the PEM keys and supports PEM-only secrets while still accepting legacy PKCS12 secrets that carry `user.password`.

Topic deployed usind `KafkaTopic` CR and named `registry-schemas`. This is also the default value of `spec.kafkastoretopic`.

The `registry-schemas` topic is created with one partition, `cleanup.policy: compact` and `min.insync.replicas: "2"`. When the storage topic is managed by a `KafkaTopic` CR with the same name, the operator validates `partitions: 1`, `cleanup.policy: compact`, that the topic has at least `spec.kafkastoretopicreplicationfactor` replicas, and that `min.insync.replicas` (when set) is valid and no larger than the replica count. A wrong topic configuration sets the CR to `Ready=False` with reason `InvalidStorageTopic` (`status.status: InvalidStorageTopic`) and no Deployment is created; repairing the `KafkaTopic` re-triggers reconciliation via the operator's `KafkaTopic` watch. Deleting the `StrimziSchemaRegistry` never deletes the storage topic or the schemas stored in it — the operator never creates or deletes the topic, and recreating the CR with the same `kafkastoretopic` resurrects the retained schemas. To wipe registry state deliberately, delete the CR and then delete or reconfigure the topic (for example via its `KafkaTopic` CR).

### Authentication methods

By default `./kafka-cluster.sh` deploys the cluster with TLS (mTLS client certificate) authentication. Three alternative deployment scripts are available:

| Script | Kafka listener | `securityprotocol` | `KafkaUser` authentication | Description |
| --- | --- | --- | --- | --- |
| `./kafka-cluster.sh` | `tls` (port 9093, TLS) | `SSL` | `tls` | mTLS client certificate authentication. The operator builds a keystore and truststore from the KafkaUser secret (PEM keys preferred; legacy PKCS12 supported). |
| `./kafka-cluster-sasl-ssl.sh` | `saslssl` (port 9093, TLS) | `SASL_SSL` | `scram-sha-512` | SCRAM-SHA-512 authentication over TLS. The operator builds only a truststore and reads the SCRAM credentials directly from the KafkaUser secret. |
| `./kafka-cluster-sasl-plain.sh` | `saslplain` (port 9092, plaintext) | `SASL_PLAINTEXT` | `scram-sha-512` | SCRAM-SHA-512 authentication over plaintext transport. No certificates or keystore are required. |
| `./kafka-cluster-plain.sh` | `plain` (port 9092, plaintext) | `PLAINTEXT` | none | No authentication and no TLS. No `KafkaUser` is deployed; unauthenticated clients are mapped to the `ANONYMOUS` principal. |

Run the script for the authentication method you need, e.g. `./kafka-cluster-sasl-ssl.sh` for SASL_SSL or `./kafka-cluster-plain.sh` for PLAINTEXT. Each script deploys the full stack: Strimzi operator, Kafka cluster with the corresponding listener, `registry-schemas` topic, `confluent-schema-registry` KafkaUser (except for PLAINTEXT), ssr-operator chart `0.0.58` (operator `1.26.0`, with the pinned CRD re-applied) and the Schema Registry with an ingress.

The `KafkaUser` name is intentionally **not** listed in `authorization.superUsers` for the SASL scenarios, so the ACLs defined on the `KafkaUser` are what actually grant the Schema Registry access to the `registry-schemas` topic and the `schema-registry` consumer group. For PLAINTEXT, `ANONYMOUS` must be a super user since the listener cannot identify the client.

:warning: Only one of these scripts should be run against the same cluster, since they deploy resources with identical names.

### StrimziSchemaRegistry configuration

The Schema Registry is deployed with a `StrimziSchemaRegistry` CR using `apiVersion: strimziregistryoperator.randsw.code/v1beta1` (the only version served since operator `1.21.0`). Its `spec` supports the following fields:

| Field | Description | Default |
| --- | --- | --- |
| `securehttp` | Enable TLS on the Schema Registry REST API endpoint (required). When `true` the managed Service exposes port `443` to container port `8085` and the API is served over HTTPS; when `false` it exposes port `80` to `8081` over HTTP. | — |
| `clientauth` | Enable mutual TLS on the REST API: clients must present a certificate signed by the Kafka cluster CA. Only valid together with `securehttp: true`; the CRD rejects `clientauth` without `securehttp` at admission, and the controller re-checks it as defense-in-depth. | `false` |
| `listener` | Name of the Kafka listener the Schema Registry connects to. | `tls` |
| `securityprotocol` | Kafka security protocol: `SSL`, `SASL_SSL`, `PLAINTEXT`, `SASL_PLAINTEXT`. Except for `PLAINTEXT`, the operator resolves the `KafkaUser` by name (it must match the CR name in the same namespace) and auto-detects the authentication method from `spec.authentication.type`. | `SSL` |
| `compatibilitylevel` | Default schema compatibility level: `none`, `backward`, `backward_transitive`, `forward`, `forward_transitive`, `full`, `full_transitive`. | `forward` |
| `heapopts` | JVM heap options for the Schema Registry. Accepted forms: `-Xms<size>`, `-Xmx<size>` or `-Xms<size> -Xmx<size>`, where `<size>` is digits plus a `k/K`, `m/M` or `g/G` unit (for example `-Xms512M -Xmx512M` or `-Xmx2g`); unit-less sizes and the reversed `-Xmx ... -Xms ...` order are rejected by CRD validation. | `-Xms512M -Xmx512M` |
| `tlssecretname` | Name of the secret with TLS material for the REST API. Leave empty to let the operator generate and auto-renew `<name>-tls` (valid one year, renewed when fewer than 30 days remain, signed by the Kafka cluster CA). When set, it must be a DNS label in the CR's namespace and must hold a JKS keystore (`tls-keystore.jks`, `keystore_password`, `key_password`), a PKCS12 keystore (`tls-keystore.p12`, `keystore_password`, `key_password`) or a standard `kubernetes.io/tls` PEM pair (`tls.crt`, `tls.key`, optional `ca.crt`); PEM secrets are converted into the operator-managed derived secret `<name>-<tlssecretname>-jks`. Invalid/missing secrets set `Ready=False/InvalidTLSSecret` and no Deployment is created; rotating the secret rolls the pods. Mutually exclusive with `certificate`. | `""` |
| `certificate` | Ask the operator to manage a cert-manager `Certificate` for the REST API. Requires `securehttp: true` and cert-manager (not installed by these scripts); mutually exclusive with `tlssecretname`. Fields: `issuerRef.name`, `issuerRef.kind` (`Issuer` or `ClusterIssuer`), optional `duration`, `renewBefore` and extra `dnsNames`. The `Certificate` is named after the CR, its secret is `<name>-cm-tls`, and the standard PEM-to-JKS pipeline rolls the pods on renewal. | unset |
| `keystoretype` | Format of a user-provided `tlssecretname`: `JKS` or `PKCS12`. Has no effect for PEM secrets (always converted to JKS) or when `tlssecretname` is empty (the generated secret is JKS). | `JKS` |
| `kafkastoretopic` | Kafka topic used to store schemas. The managed `KafkaTopic` must have one partition, `cleanup.policy: compact` and (when `kafkastoretopicreplicationfactor` is set) at least that many replicas; deleting the CR never deletes the topic or its schemas. | `registry-schemas` |
| `kafkastoretopicreplicationfactor` | Replication factor for the auto-created storage topic and minimum replica count validated on a managed `KafkaTopic`. Must be `>= 1` and must not exceed the number of Kafka brokers. Leave unset to default to the broker count on one- and two-broker clusters and otherwise preserve Confluent's built-in default (`3`). | unset |
| `schemaregistrygroupid` | Kafka consumer group id used by the Schema Registry. CRs sharing the default topic and group id form one logical Schema Registry cluster; set distinct values per CR for isolated registries. | `schema-registry` |
| `mastereligibility` | Whether the replicas of this CR may be elected master (rendered as `SCHEMA_REGISTRY_LEADER_ELIGIBILITY`). Applies to every replica of the CR. | `true` |
| `replicas` | Number of Schema Registry replicas. Omitting it starts one replica **without pinning the count** (manual `kubectl scale`/HPA is preserved); setting it makes the CR the source of truth. With `securehttp: true` and `replicas > 1` the operator renders the per-ordinal HTTPS topology (one single-replica Deployment `<name>-<i>`, headless Service and per-ordinal TLS secret per ordinal, max `16`); combining `replicas > 1`, `securehttp: true` and a shared `tlssecretname` is rejected (`ReplicasRequirePerReplicaTLS`, `status.status: InvalidSpec`), and counts above `16` report `ReplicasLimitExceeded`. | unset (starts `1`) |
| `configuration` | Arbitrary Confluent Schema Registry properties (dotted keys) rendered as `SCHEMA_REGISTRY_*` environment variables. Operator-managed keys (e.g. `kafkastore.bootstrap.servers`, `kafkastore.security.protocol`, `kafkastore.topic`, `kafkastore.ssl.*`, `kafkastore.sasl.*`, `listeners`, `host.name`, `ssl.keystore.*`, `ssl.truststore.*`, `ssl.key.password`, `leader.eligibility`, `schema.compatibility.level`, `heap.opts`, `inter.instance.protocol`) are ignored and emit a `ConfigKeyOverridden` warning event when the Deployment spec changes. | unset |
| `service.type` | Kubernetes Service type: `ClusterIP`, `NodePort` or `LoadBalancer`. | `ClusterIP` |
| `service.port` | Overrides the Service port. Defaults to `80` for plain HTTP and `443` for TLS REST endpoints. | unset |
| `service.nodeport` | Pins the node port when `service.type` is `NodePort` or `LoadBalancer`; invalid with `ClusterIP` (rejected at admission: `spec.service.nodeport requires spec.service.type to be NodePort or LoadBalancer`). When unset, Kubernetes allocates one automatically. | unset |
| `service.annotations` / `service.labels` | Passed through to the managed Service, e.g. Prometheus scrape annotations. | unset |
| `networkpolicy.enabled` | Create a NetworkPolicy allowing ingress on the REST API port from the CR's namespace (or all namespaces when `allowcrossnamespaceingress` is `true`) and egress to the Kafka bootstrap service plus DNS (port 53). Supported with **internal** Kafka listeners only; enabling it with an external listener is rejected. | `false` |
| `networkpolicy.allowcrossnamespaceingress` | When `true` (and `networkpolicy.enabled` is `true`), allows ingress to the Schema Registry from all namespaces instead of only the namespace of the `StrimziSchemaRegistry` resource, so the registry stays reachable through an ingress controller running in a different namespace. | `false` |
| `template` | Kubernetes pod template for the Schema Registry pod (required). The operator merges its managed values into your template (custom `env`, `volumes`, `volumeMounts`, pod labels and annotations are preserved; operator-managed identity conflicts win). Admission rejects a template without containers, an empty first-container image, privileged containers/init containers, `hostNetwork: true` and `hostPath` volumes. | — |

:information_source: The CRD enforces cross-field invariants at admission time: `clientauth` requires `securehttp`; `replicas` must be at most `16` when `securehttp` is `true`; `replicas > 1` with `securehttp` and a shared `tlssecretname` is rejected; `certificate` and `tlssecretname` are mutually exclusive and `certificate` requires `securehttp`; `service.nodeport` requires `NodePort`/`LoadBalancer`; and `template` must pass the container/security checks above. The controller re-checks the same invariants as defense-in-depth (for example on CRDs installed without these rules).

The scripts in this repository set `replicas: 1`, pinning a single replica; remove the field if you want manual scaling to be preserved. Multi-replica plain HTTP uses a single Deployment. Multi-replica HTTPS (`securehttp: true` with `replicas > 1`) uses the per-ordinal topology: one single-replica Deployment `<name>-<i>` with its own immutable selector and `strimziregistryoperator.randsw.code/replica-index` label, one headless Service `<name>-<i>`, and one REST API TLS Secret per ordinal, all covered by the existing `<name>` client Service, PodDisruptionBudget and NetworkPolicy; scaling operations and per-ordinal readiness are reported in `status.ordinalReplicas`. A single shared `tlssecretname` cannot provide distinct key pairs per replica, so it is rejected in that mode; use operator-managed per-ordinal certificates or `spec.certificate`.

`certificate` requires cert-manager and an `Issuer`/`ClusterIssuer`; these scripts do not install cert-manager. The chart's manager role includes the `cert-manager.io/certificates` permissions needed for this mode (remove that rule if your platform forbids it). While the `Certificate` is not ready, the CR reports `Ready=False` with reason `CertificateNotReady` (or `CertManagerUnavailable` if the cert-manager CRD is absent). REST mTLS (`clientauth`) clients are still verified against the Strimzi cluster CA, so cert-manager separates the serving CA but does not isolate REST client authentication from the Kafka trust domain.

:warning: `spec.template` is a full `PodTemplateSpec`: anyone allowed to edit `StrimziSchemaRegistry` resources can choose arbitrary images, sidecars, service accounts, Secret volumes and security contexts, which the operator creates with its own privileges. Do not grant `strimzischemaregistry-editor-role` (or equivalent CR write access) to tenants that are not allowed to create workloads in that namespace; use a separate namespace per tenant and restrict who may edit the CR.

Default values (`kafkastoretopic: registry-schemas` and `schemaregistrygroupid: schema-registry`) make otherwise default CRs on the same Kafka cluster part of **one logical Schema Registry cluster**; set distinct values per CR for isolated registries.

### REST checks and status

The operator reports `Ready=True` (`status.status: "Ok"`) only once the Schema Registry Deployment(s) have converged on the desired replica count and the pods are ready. With `securehttp: true` the kubelet probes use a TCP socket check on the REST port; with plain HTTP they use an HTTP `GET /`.

By default (`restChecks.enabled=true` in chart `0.0.58`), the operator also queries the REST API from its pod after the Deployment is ready: `GET /mode` drives a `Serving` condition (`Serving=True` means the JVM answered `READWRITE`) and `Ready` is also set to `False/ServingNotReady` while the check fails; `GET /config` + `PUT /config` converge the live compatibility level when `spec.compatibilitylevel` changes. The check is skipped when `clientauth: true` (the operator does not hold a client certificate) or when the serving certificate cannot be verified against the cluster CA, so in those cases readiness remains Deployment-driven. Set `restChecks.enabled=false` in the chart values to disable REST checks.

`status.status` is one of:

| Value | Meaning |
| --- | --- |
| `Ok` | The Deployment(s) are ready and, when REST checks are enabled, the registry is serving. |
| `NotReady` | The Deployment is starting, unavailable or not converged. |
| `InvalidSpec` | The spec combination is invalid (for example `clientauth` without `securehttp`, `replicas > 16` with HTTPS, or `replicas > 1` with HTTPS and a shared `tlssecretname`). |
| `InvalidTLSSecret` | The user-provided TLS secret is missing or does not match the accepted shapes; no Deployment is created until it is fixed. |
| `InvalidStorageTopic` | The managed storage `KafkaTopic` has an unsupported configuration (partitions, cleanup policy, replication factor or `min.insync.replicas`); repair the topic. |
| `ReconcileError` | The last reconciliation failed (for example a missing `KafkaUser`, listener or cluster CA secret); the `Ready` condition message has the cause. |

The managed Deployment also gets a `PodDisruptionBudget` (`<name>-pdb`, `maxUnavailable: 1`) and a default `preStop` hook (`sleep 5`) on the Schema Registry container. Managed pods receive secure defaults when the template leaves them unset: `runAsNonRoot: true`, `RuntimeDefault` seccomp, no privilege escalation, all Linux capabilities dropped, `fsGroup: 1000`, `automountServiceAccountToken: false` and Secret volumes with mode `0440`. User-provided security settings win, but images requiring a different UID/GID must set the pod security context explicitly.

The scripts use `confluentinc/cp-schema-registry:8.4.1` (the current recommended line). The 7.6.x line is still supported as a legacy option; Schema Registry 8.x requires a Kafka 3.x+ broker, which the Strimzi `4.2.0` cluster in these scripts satisfies.

See the [operator documentation](https://github.com/Randsw/schema-registry-operator-strimzi) for the full reference.

Now we have running Kafka Cluser with Schema Registry inside our `kafka` namespace.

You can access Schema registry at `https://schema.kind.cluster` :warning: The Schema Registry is served over HTTPS (HTTP/2 is used by the REST API).

The certificate on that endpoint is generated by ssr-operator and signed by the Kafka cluster CA. Its SANs cover the in-cluster service names (`confluent-schema-registry`, `confluent-schema-registry.kafka`, `confluent-schema-registry.kafka.svc`, `confluent-schema-registry.kafka.svc.cluster.local`) only, so hostname verification fails for `schema.kind.cluster`. Use the cluster CA and the service name when talking to the registry from a client, or `curl --insecure` from your workstation. The ingress uses TLS passthrough (`nginx.ingress.kubernetes.io/ssl-passthrough: "true"`), so the ingress controller does not re-terminate or replace the certificate. If you need a verifiable endpoint certificate, install cert-manager and use `spec.certificate` with an issuer and SANs covering `schema.kind.cluster`.

To load schema in schema registry see example in `schema-install.sh`. The script extracts the cluster CA certificate, port-forwards the service and registers the schema over HTTPS with proper hostname verification.

## Deploy example producer

First we must create example topic and user for connection to Kafka

Run `kubectl apply -f ./producer/manifests/kafka-user.yaml` to create user named `producer-user`

Run `kubectl apply -f ./producer/manifests/kafka-topic.yaml` to create topic named `example-topic` with 3 partition

Now we ready to deploy our producer:

Run `kubectl apply -f ./producer/manifests/deployment.yaml` to create producer.

Producer code can be find in `./producer` folder

It generates message with 1 second delay and random key from a list `Key-1, Key-2, Key-3`.

As a value we use struct which is filled also randomly:

```go

type message struct {
    User  string `json:"user"`
    Car   string `json:"car"`
    Color string `json:"color"`
}

```

Balance algoritm is `Hash` so message with equal key go to same partition.

## Deploy statistic server

Run `kubectl apply -f ./http_server/manifests/deployment.yaml` to deploy topic statistic server

Run `kubectl apply -f ./http_server/manifests/service.yaml` to deploy service

Run `kubectl apply -f ./http_server/manifests/ingress.yaml` to deploy ingress

Now statistic server opens at `server.kind.cluster`

## Deploy consumer

In this example we create 3 consumer in one consumer group named `example-group`

So each consumer will be consume one patrition.

Each consumer send information at statistic server so we can see how many message we receive total and by patrition.

Also we can see last message.

To deploy consumer group:

Run `kubectl apply -f ./consumer/manifests/kafka-user.yaml` to deploy consumer user named `consumer-user`.

Run `kubectl apply -f ./consumer/manifests/deployment.yaml` to deploy consumer group with 3 instances.

## Result

Example view of statistic server:

![statistic server](image/server.png)

Kubernetes pod:

![kubernetes pods](image/kubernetes.png)
