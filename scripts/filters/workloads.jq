def agents:
  ["embedding", "search_vectors", "retrieve_chunks", "complete_template",
   "reasoning", "file_to_text", "provider_files", "store_text", "chunk_text",
   "store_chunks", "store_vectors"][];

def object($kind; $name):
  {apiVersion: "v1", kind: $kind, metadata: {name: $name, namespace: "ethel"}};
def labels($name; $family):
  {"app.kubernetes.io/name": $name, "app.kubernetes.io/part-of": $family};
def secret($name; $secret; $key):
  {name: $name, valueFrom: {secretKeyRef: {name: $secret, key: $key}}};
def csi($class):
  {name: $class, csi: {driver: "secrets-store.csi.k8s.io", readOnly: true,
    volumeAttributes: {secretProviderClass: $class}}};
def credentials($name; $objects):
  object("SecretProviderClass"; $name) + {apiVersion: "secrets-store.csi.x-k8s.io/v1",
    spec: {provider: "azure",
      parameters: {usePodIdentity: "false", clientID: $runtime_client, keyvaultName: $vault,
        tenantId: $tenant, objects: ("array:\n" + ($objects | to_entries | map(
          "  - |\n    objectName: \(.value)\n    objectAlias: \(.key)\n    objectType: secret\n"
        ) | join("")))},
      secretObjects: [{secretName: $name, type: "Opaque",
        data: ($objects | keys | map(select(. != "database-url") | {objectName: ., key: .}))}]
    }};
def mount($name; $path):
  {name: $name, mountPath: $path, readOnly: true};
def probe($port; $path):
  {httpGet: {port: $port, path: $path}, timeoutSeconds: 5};
def service($name; $family; $port):
  object("Service"; $name) + {spec: {type: "ClusterIP", selector: labels($name; $family),
    ports: [{name: "http", port: $port, targetPort: "http"}]}};

def deployment($name; $family; $container; $volumes):
  labels($name; $family) as $labels |
  object("Deployment"; $name) + {apiVersion: "apps/v1", spec: {
    replicas: 1, strategy: {type: "Recreate"}, progressDeadlineSeconds: 600,
    selector: {matchLabels: $labels}, template: {
      metadata: {labels: ($labels + {"azure.workload.identity/use": "true"})},
      spec: {
        serviceAccountName: "ethel-runtime", automountServiceAccountToken: false,
        nodeSelector: {"azethel.org/workload": "application"},
        tolerations: [{key: "azethel.org/workload", operator: "Equal", value: "application", effect: "NoSchedule"}],
        securityContext: {seccompProfile: {type: "RuntimeDefault"}},
        volumes: $volumes,
        containers: [$container + {name: $name, securityContext: {
          allowPrivilegeEscalation: false, capabilities: {drop: ["ALL"]}
        }}]
      }
    }
  }};

def serving($port):
  {ports: [{name: "http", containerPort: $port}],
   startupProbe: (probe($port; "/healthz") + {periodSeconds: 5, failureThreshold: 24}),
   livenessProbe: probe($port; "/healthz"), readinessProbe: probe($port; "/readyz")};

def flow($name; $python_module; $port; $provider):
  deployment($name; "ethelflow";
    ({image: $flow_image, command: ["python", "-m", $python_module],
      envFrom: [{configMapRef: {name: "ethelflow-runtime"}}],
      env: ([secret("ETHELFLOW_POSTGRES_DSN"; "ethelflow-runtime"; "postgres-dsn")]
        + (if $name == "ethelflow" then [secret("ETHELFLOW_ACCESS_TOKEN_SECRET"; "ethelflow-runtime"; "access-token-secret")] else [] end)
        + (if $provider then [secret("ETHELFLOW_PROVIDER_AZETHEL_API_KEY"; "ethel-ai-provider"; "api-key")] else [] end)),
      volumeMounts: ([mount("flow-config"; "/etc/ethelflow"), mount("ethelflow-runtime"; "/mnt/runtime")]
        + (if $provider then [mount("ethelflow-ai-provider"; "/mnt/provider")] else [] end)),
      resources: {requests: {cpu: "50m", memory: "128Mi"}, limits: {memory: "1Gi"}}
    } + (if $port then serving($port) else {
      readinessProbe: {exec: {command: ["python", "-m", $python_module, "--check-ready"]},
        initialDelaySeconds: 5, periodSeconds: 15, timeoutSeconds: 10}
    } end));
    [{name: "flow-config", projected: {sources: [
      {configMap: {name: "ethelflow-model-catalog"}},
      {configMap: {name: "ethelflow-derivation-registry"}}
    ]}}, csi("ethelflow-runtime")] + (if $provider then [csi("ethelflow-ai-provider")] else [] end)),
  (if $port then service($name; "ethelflow"; $port) else empty end);

def app:
  deployment("ethelapp"; "ethelapp";
    ({image: $app_image, env: [
      {name: "ETHELAPP_DEPLOYMENT_MODE", value: "deployed"},
      {name: "ETHELAPP_AUTH_MODE", value: "internal"},
      {name: "ETHELAPP_DEFAULT_TENANT", value: "ethz"},
      {name: "ETHELAPP_COOKIE_SECURE", value: "true"},
      {name: "ETHELAPP_DATABASE_URL_FILE", value: "/mnt/runtime/database-url"},
      {name: "CHATAPI_BASE_URL", value: "http://ethelflow:8080"},
      secret("ETHELAPP_SESSION_SECRET"; "ethelapp-runtime"; "session-secret"),
      secret("CHATAPI_API_KEY"; "ethelapp-runtime"; "chatapi-api-key")
    ], resources: {requests: {cpu: "100m", memory: "256Mi"}, limits: {memory: "1Gi"}},
       volumeMounts: [mount("ethelapp-runtime"; "/mnt/runtime")]} + serving(8000));
    [csi("ethelapp-runtime")]),
  service("ethelapp"; "ethelapp"; 8000);

def policy($name; $selector; $rules):
  object("NetworkPolicy"; $name) + {apiVersion: "networking.k8s.io/v1",
    spec: {podSelector: $selector, policyTypes: ["Ingress"], ingress: $rules}};
def peer($selector; $port):
  {from: [{podSelector: {matchLabels: $selector}}], ports: [{port: $port, protocol: "TCP"}]};

{apiVersion: "v1", kind: "List", items: [
  credentials("ethelapp-runtime"; {
    "database-url": "ethelapp-database-url",
    "session-secret": "ethelapp-session-secret",
    "chatapi-api-key": "ethelapp-chatapi-api-key"
  }),
  credentials("ethelflow-runtime"; {
    "postgres-dsn": "ethelflow-postgres-dsn",
    "access-token-secret": "ethelflow-access-token-secret"
  }),
  (object("ConfigMap"; "ethelflow-runtime") + {data: {
    ETHELFLOW_RUNTIME_MODE: "deployed",
    ETHELFLOW_STORAGE_BACKEND: "azure_blob",
    ETHELFLOW_BLOB_ACCOUNT_URL: $blob_endpoint,
    ETHELFLOW_BLOB_CONTAINER_NAME: $document_container,
    ETHELFLOW_BLOB_API_VERSION: "2025-11-05",
    ETHELFLOW_MODEL_CATALOG_PATH: "/etc/ethelflow/catalog.yaml",
    ETHELFLOW_DERIVATION_REGISTRY_PATH: "/etc/ethelflow/derivation_registry.yaml"
  }}),
  flow("ethelflow"; "ethelflow"; 8080; true),
  (agents as $agent | flow(($agent | gsub("_"; "-")); ("ethelflow.agents." + $agent); 8000;
    (["embedding", "reasoning", "provider_files"] | index($agent) != null))),
  flow("derivation-worker"; "ethelflow.derivation_worker"; null; false),
  app,
  policy("default-deny-ingress"; {}; []),
  policy("flow-agents"; {matchLabels: {"app.kubernetes.io/part-of": "ethelflow"},
    matchExpressions: [{key: "app.kubernetes.io/name", operator: "NotIn", values: ["ethelflow", "derivation-worker"]}]};
    [peer({"app.kubernetes.io/part-of": "ethelflow"}; 8000)]),
  policy("flow-main"; {matchLabels: labels("ethelflow"; "ethelflow")};
    [peer(labels("ethelapp"; "ethelapp"); 8080)])
]}
