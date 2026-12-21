#!/usr/bin/env bash

set -e

# Deploy Kafka Cluster with SASL_PLAINTEXT (SCRAM-SHA-512 over plaintext)
# authentication for the Confluent Schema Registry

helm install --wait --timeout 35m --atomic --namespace kafka --create-namespace \
  strimzi-operator oci://quay.io/strimzi-helm/strimzi-kafka-operator --values - <<EOF
replicas: 3
dashboards:
  enabled: true
EOF

cat << 'EOF' | kubectl apply -f -
kind: ConfigMap
apiVersion: v1
metadata:
  name: kafka-metrics
  namespace: kafka
  labels:
    app: strimzi
data:
  kafka-metrics-config.yml: |
    # See https://github.com/prometheus/jmx_exporter for more info about JMX Prometheus Exporter metrics
    lowercaseOutputName: true
    rules:
    # Special cases and very specific rules
    - pattern: kafka.server<type=(.+), name=(.+), clientId=(.+), topic=(.+), partition=(.*)><>Value
      name: kafka_server_$1_$2
      type: GAUGE
      labels:
        clientId: "$3"
        topic: "$4"
        partition: "$5"
    - pattern: kafka.server<type=(.+), name=(.+), clientId=(.+), brokerHost=(.+), brokerPort=(.+)><>Value
      name: kafka_server_$1_$2
      type: GAUGE
      labels:
        clientId: "$3"
        broker: "$4:$5"
    - pattern: kafka.server<type=(.+), cipher=(.+), protocol=(.+), listener=(.+), networkProcessor=(.+)><>connections
      name: kafka_server_$1_connections_tls_info
      type: GAUGE
      labels:
        cipher: "$2"
        protocol: "$3"
        listener: "$4"
        networkProcessor: "$5"
    - pattern: kafka.server<type=(.+), clientSoftwareName=(.+), clientSoftwareVersion=(.+), listener=(.+), networkProcessor=(.+)><>connections
      name: kafka_server_$1_connections_software
      type: GAUGE
      labels:
        clientSoftwareName: "$2"
        clientSoftwareVersion: "$3"
        listener: "$4"
        networkProcessor: "$5"
    - pattern: "kafka.server<type=(.+), listener=(.+), networkProcessor=(.+)><>(.+-total):"
      name: kafka_server_$1_$4
      type: COUNTER
      labels:
        listener: "$2"
        networkProcessor: "$3"
    - pattern: "kafka.server<type=(.+), listener=(.+), networkProcessor=(.+)><>(.+):"
      name: kafka_server_$1_$4
      type: GAUGE
      labels:
        listener: "$2"
        networkProcessor: "$3"
    - pattern: kafka.server<type=(.+), listener=(.+), networkProcessor=(.+)><>(.+-total)
      name: kafka_server_$1_$4
      type: COUNTER
      labels:
        listener: "$2"
        networkProcessor: "$3"
    - pattern: kafka.server<type=(.+), listener=(.+), networkProcessor=(.+)><>(.+)
      name: kafka_server_$1_$4
      type: GAUGE
      labels:
        listener: "$2"
        networkProcessor: "$3"
    # Some percent metrics use MeanRate attribute
    # Ex) kafka.server<type=(KafkaRequestHandlerPool), name=(RequestHandlerAvgIdlePercent)><>MeanRate
    - pattern: kafka.(\w+)<type=(.+), name=(.+)Percent\w*><>MeanRate
      name: kafka_$1_$2_$3_percent
      type: GAUGE
    # Generic gauges for percents
    - pattern: kafka.(\w+)<type=(.+), name=(.+)Percent\w*><>Value
      name: kafka_$1_$2_$3_percent
      type: GAUGE
    - pattern: kafka.(\w+)<type=(.+), name=(.+)Percent\w*, (.+)=(.+)><>Value
      name: kafka_$1_$2_$3_percent
      type: GAUGE
      labels:
        "$4": "$5"
    # Generic per-second counters with 0-2 key/value pairs
    - pattern: kafka.(\w+)<type=(.+), name=(.+)PerSec\w*, (.+)=(.+), (.+)=(.+)><>Count
      name: kafka_$1_$2_$3_total
      type: COUNTER
      labels:
        "$4": "$5"
        "$6": "$7"
    - pattern: kafka.(\w+)<type=(.+), name=(.+)PerSec\w*, (.+)=(.+)><>Count
      name: kafka_$1_$2_$3_total
      type: COUNTER
      labels:
        "$4": "$5"
    - pattern: kafka.(\w+)<type=(.+), name=(.+)PerSec\w*><>Count
      name: kafka_$1_$2_$3_total
      type: COUNTER
    # Generic gauges with 0-2 key/value pairs
    - pattern: kafka.(\w+)<type=(.+), name=(.+), (.+)=(.+), (.+)=(.+)><>Value
      name: kafka_$1_$2_$3
      type: GAUGE
      labels:
        "$4": "$5"
        "$6": "$7"
    - pattern: kafka.(\w+)<type=(.+), name=(.+), (.+)=(.+)><>Value
      name: kafka_$1_$2_$3
      type: GAUGE
      labels:
        "$4": "$5"
    - pattern: kafka.(\w+)<type=(.+), name=(.+)><>Value
      name: kafka_$1_$2_$3
      type: GAUGE
    # Emulate Prometheus 'Summary' metrics for the exported 'Histogram's.
    # Note that these are missing the '_sum' metric!
    - pattern: kafka.(\w+)<type=(.+), name=(.+), (.+)=(.+), (.+)=(.+)><>Count
      name: kafka_$1_$2_$3_count
      type: COUNTER
      labels:
        "$4": "$5"
        "$6": "$7"
    - pattern: kafka.(\w+)<type=(.+), name=(.+), (.+)=(.*), (.+)=(.+)><>(\d+)thPercentile
      name: kafka_$1_$2_$3
      type: GAUGE
      labels:
        "$4": "$5"
        "$6": "$7"
        quantile: "0.$8"
    - pattern: kafka.(\w+)<type=(.+), name=(.+), (.+)=(.+)><>Count
      name: kafka_$1_$2_$3_count
      type: COUNTER
      labels:
        "$4": "$5"
    - pattern: kafka.(\w+)<type=(.+), name=(.+), (.+)=(.*)><>(\d+)thPercentile
      name: kafka_$1_$2_$3
      type: GAUGE
      labels:
        "$4": "$5"
        quantile: "0.$6"
    - pattern: kafka.(\w+)<type=(.+), name=(.+)><>Count
      name: kafka_$1_$2_$3_count
      type: COUNTER
    - pattern: kafka.(\w+)<type=(.+), name=(.+)><>(\d+)thPercentile
      name: kafka_$1_$2_$3
      type: GAUGE
      labels:
        quantile: "0.$4"
    - pattern: "kafka.server<type=raft-metrics><>(.+-total|.+-max):"
      name: kafka_server_raftmetrics_$1
      type: COUNTER
    - pattern: "kafka.server<type=raft-metrics><>(current-state): (.+)"
      name: kafka_server_raftmetrics_$1
      value: 1
      type: UNTYPED
      labels:
        $1: "$2"
    - pattern: "kafka.server<type=raft-metrics><>(.+):"
      name: kafka_server_raftmetrics_$1
      type: GAUGE
    - pattern: "kafka.server<type=raft-channel-metrics><>(.+-total|.+-max):"
      name: kafka_server_raftchannelmetrics_$1
      type: COUNTER
    - pattern: "kafka.server<type=raft-channel-metrics><>(.+):"
      name: kafka_server_raftchannelmetrics_$1
      type: GAUGE
    - pattern: "kafka.server<type=broker-metadata-metrics><>(.+):"
      name: kafka_server_brokermetadatametrics_$1
      type: GAUGE
EOF

cat << EOF | kubectl apply -f -
apiVersion: kafka.strimzi.io/v1
kind: KafkaNodePool
metadata:
  name: controller
  namespace: kafka
  labels:
    strimzi.io/cluster: kafka-cluster
spec:
  replicas: 3
  roles:
    - controller
  storage:
    type: jbod
    volumes:
      - id: 0
        type: ephemeral
        kraftMetadata: shared
---
apiVersion: kafka.strimzi.io/v1
kind: KafkaNodePool
metadata:
  name: broker
  namespace: kafka
  labels:
    strimzi.io/cluster: kafka-cluster
spec:
  replicas: 3
  roles:
    - broker
  storage:
    type: jbod
    volumes:
      - id: 0
        type: ephemeral
        kraftMetadata: shared
---
apiVersion: kafka.strimzi.io/v1
kind: Kafka
metadata:
  name: kafka-cluster
  namespace: kafka
  annotations:
    strimzi.io/node-pools: enabled
    strimzi.io/kraft: enabled
spec:
  kafkaExporter: {}
  kafka:
    version: 4.2.0
    listeners:
      - name: saslplain
        port: 9092
        type: internal
        tls: false
        authentication:
          type: scram-sha-512
    authorization:
      type: simple
      # No super users: the Schema Registry authenticates as
      # confluent-schema-registry, so the ACLs on the KafkaUser below are what
      # actually grant it access to the registry-schemas topic and the
      # schema-registry consumer group.
    config:
      offsets.topic.replication.factor: 3
      transaction.state.log.replication.factor: 3
      transaction.state.log.min.isr: 2
      default.replication.factor: 3
      min.insync.replicas: 2
    metricsConfig:
      type: jmxPrometheusExporter
      valueFrom:
        configMapKeyRef:
          name: kafka-metrics
          key: kafka-metrics-config.yml
  entityOperator:
    topicOperator: {}
    userOperator: {}
EOF

# Deploy ssr-operator and proper Topic and User

cat << EOF | kubectl apply -f -
apiVersion: kafka.strimzi.io/v1
kind: KafkaTopic
metadata:
  name: registry-schemas
  namespace: kafka
  labels:
    strimzi.io/cluster: kafka-cluster
spec:
  partitions: 1
  replicas: 3
  config:
    # http://kafka.apache.org/documentation/#topicconfigs
    cleanup.policy: compact
    min.insync.replicas: "2"
---
apiVersion: kafka.strimzi.io/v1
kind: KafkaUser
metadata:
  name: confluent-schema-registry
  namespace: kafka
  labels:
    strimzi.io/cluster: kafka-cluster
spec:
  authentication:
    type: scram-sha-512
  authorization:
    # Official docs on authorizations required for the Schema Registry:
    # https://docs.confluent.io/current/schema-registry/security/index.html#authorizing-access-to-the-schemas-topic
    type: simple
    acls:
      # Allow all operations on the registry-schemas topic
      # Read, Write, and DescribeConfigs are known to be required
      - resource:
          type: topic
          name: registry-schemas
          patternType: literal
        operations:
          - All
        type: allow
        host: "*"
      # Allow all operations on the schema-registry* group
      - resource:
          type: group
          name: schema-registry
          patternType: prefix
        operations: 
          - All
        type: allow
        host: "*"
      # Allow Describe on the __consumer_offsets topic
      - resource:
          type: topic
          name: __consumer_offsets
          patternType: literal
        operations: 
          - Describe
        type: allow
        host: "*"
EOF

# Install ssr-operator (chart 0.0.58 / operator 1.26.0). The StrimziSchemaRegistry
# CRD is served only as strimziregistryoperator.randsw.code/v1beta1: operator
# 1.21.0 removed the v1alpha1 version. The spec fields used below are supported
# by the current CRD (securehttp, clientauth, listener, securityprotocol,
# compatibilitylevel, heapopts, tlssecretname, keystoretype, kafkastoretopic*,
# schemaregistrygroupid, mastereligibility, replicas, configuration, service
# and networkpolicy); spec.securehttp and spec.template remain required.
# Operator 1.26.0 also supports cert-manager REST certificates via
# spec.certificate, per-ordinal multi-replica HTTPS and storage KafkaTopic
# validation.
helm upgrade --install --wait --timeout 35m --atomic --namespace kafka --create-namespace \
  --repo https://randsw.github.io/schema-registry-operator-strimzi/ \
  --version 0.0.58 ssr-operator ssr-operator

# Helm installs CRDs from the chart's crds/ directory on `install` but never
# upgrades them on `upgrade`. Apply the pinned CRD explicitly so an existing
# release still serving the v1alpha1 CRD is switched to the v1beta1 schema
# before the CR below is created.
helm show crds ssr-operator --repo https://randsw.github.io/schema-registry-operator-strimzi/ \
  --version 0.0.58 | kubectl apply --server-side --force-conflicts -f -

cat << EOF | kubectl apply -f -
apiVersion: strimziregistryoperator.randsw.code/v1beta1
kind: StrimziSchemaRegistry
metadata:
  name: confluent-schema-registry
  namespace: kafka
  labels:
    strimzi.io/cluster: kafka-cluster
spec:
  # TLS on the Schema Registry REST API. The managed Service exposes
  # port 443 -> container port 8085 and the API is served over HTTPS.
  securehttp:         true
  # Mutual TLS on the REST API: clients must present a certificate signed
  # by the Kafka cluster CA. Only valid together with securehttp: true; the
  # CRD rejects the combination at admission. For SASL_PLAINTEXT the operator
  # builds a truststore-only secret from the Kafka cluster CA when enabled.
  clientauth:         false
  # Name of the listener in the Kafka CR above.
  listener:           "saslplain"
  securityprotocol:   "SASL_PLAINTEXT"
  compatibilitylevel: "forward"
  heapopts:           "-Xms512M -Xmx512M"
  # Leave empty to let the operator generate and auto-renew the REST API
  # certificate (<name>-tls), signed by the Kafka cluster CA. When set, it
  # must be a DNS label in this namespace and hold a JKS/PKCS12 keystore or a
  # standard kubernetes.io/tls (PEM) pair; PEM secrets are converted to an
  # operator-managed derived JKS secret. Mutually exclusive with certificate.
  tlssecretname:      ""
  # Keystore format of a user-provided tlssecretname: JKS (default) or PKCS12.
  # No effect while tlssecretname is empty (the generated keystore is JKS).
  keystoretype:       "JKS"
  # Storage topic and consumer group used by the Schema Registry. The
  # KafkaTopic above must keep one partition, cleanup.policy=compact and at
  # least kafkastoretopicreplicationfactor replicas; the operator validates it
  # before rendering the Deployment. Deleting the CR never deletes the topic.
  # The replication factor must not exceed the number of Kafka brokers.
  kafkastoretopic:                   "registry-schemas"
  kafkastoretopicreplicationfactor:  3
  schemaregistrygroupid:             "schema-registry"
  mastereligibility:  true
  # Number of Schema Registry replicas. Omitting it starts one replica without
  # pinning the count (manual scaling/HPA is preserved); setting it makes the
  # CR the source of truth. With securehttp: true and replicas > 1 the operator
  # uses the per-ordinal HTTPS topology (up to 16 replicas); a shared
  # tlssecretname is rejected in that mode. This example pins one replica.
  replicas:           1
  # Arbitrary Confluent Schema Registry properties are rendered as
  # SCHEMA_REGISTRY_* environment variables. Operator-managed keys (for
  # example kafkastore.bootstrap.servers, kafkastore.ssl.*, ssl.keystore.*,
  # ssl.truststore.*, listeners and host.name) are ignored; each ignored key
  # emits a ConfigKeyOverridden warning event when the Deployment spec changes.
  configuration:
    access.control.allow.origin: "*"
  # Passed through to the managed Service, e.g. for Prometheus scraping.
  # type supports ClusterIP (default), NodePort and LoadBalancer; nodeport is
  # only valid with NodePort/LoadBalancer. port defaults to 443 for HTTPS and
  # 80 for plain HTTP REST endpoints.
  service:
    type: ClusterIP
    port: 443
    annotations:
      prometheus.io/scrape: "true"
      prometheus.io/port: "8085"
    labels:
      app.kubernetes.io/part-of: kafka-cluster
  # Creates a NetworkPolicy allowing ingress on the REST API port from this
  # namespace (or all namespaces with allowcrossnamespaceingress) and egress
  # to the Kafka bootstrap service plus DNS (port 53). Supported with internal
  # Kafka listeners only; external listeners are rejected when enabled.
  networkpolicy:
    enabled: true
    allowcrossnamespaceingress: true
  # Pod template merged with operator-managed settings. The operator adds a
  # PodDisruptionBudget (<name>-pdb), a preStop hook and secure pod defaults
  # (non-root, RuntimeDefault seccomp, dropped capabilities); CRD admission
  # rejects privileged containers, hostNetwork and hostPath volumes.
  template:
    spec:
      containers:
        - name: confluent-sr
          image: confluentinc/cp-schema-registry:8.4.1
          imagePullPolicy: IfNotPresent
          resources:
            requests:
              cpu: 250m
              memory: 512Mi
            limits:
              cpu: 1000m
              memory: 1Gi
      restartPolicy: Always
EOF

# Wait for the operator to report the Schema Registry as ready
kubectl wait strimzischemaregistry/confluent-schema-registry --namespace kafka \
  --for=condition=Ready --timeout=10m

cat << EOF | kubectl apply -f -
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: schema-ingress
  namespace: kafka
  annotations:
    nginx.ingress.kubernetes.io/ssl-passthrough: "true"
    nginx.ingress.kubernetes.io/backend-protocol: "HTTPS"
spec:
  ingressClassName: nginx
  rules:
  - host: "schema.kind.cluster"
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service:
            name: confluent-schema-registry
            port:
              number: 443
EOF
