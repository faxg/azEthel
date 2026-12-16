def object($kind; $name):
  {apiVersion: "v1", kind: $kind, metadata: {namespace: "ethel", name: $name}};
def csi($class):
  {name: "credentials", csi: {driver: "secrets-store.csi.k8s.io", readOnly: true,
    volumeAttributes: {secretProviderClass: $class}}};
def credentials($name; $objects):
  object("SecretProviderClass"; $name) + {apiVersion: "secrets-store.csi.x-k8s.io/v1",
    spec: {provider: "azure", parameters: {
      usePodIdentity: "false", clientID: $client, tenantId: $tenant, keyvaultName: $vault,
      objects: ("array:\n" + ($objects | to_entries | map(
        "  - |\n    objectName: \(.value)\n    objectAlias: \(.key)\n    objectType: secret\n"
      ) | join("")))
    }}};
def env($name; $value):
  {name: $name, value: $value};
def mount($name; $path; $read_only):
  {name: $name, mountPath: $path, readOnly: $read_only};
def job($name; $image; $command; $env; $volumes; $mounts):
  object("Job"; $name) + {apiVersion: "batch/v1", spec: {
    backoffLimit: 0, activeDeadlineSeconds: 600, template: {
      metadata: {labels: {"azure.workload.identity/use": "true", "app.kubernetes.io/part-of": "azethel-setup"}},
      spec: {
        restartPolicy: "Never", automountServiceAccountToken: false, serviceAccountName: "ethel-bootstrap",
        nodeSelector: {"azethel.org/workload": "application"},
        tolerations: [{key: "azethel.org/workload", operator: "Equal", value: "application", effect: "NoSchedule"}],
        securityContext: {seccompProfile: {type: "RuntimeDefault"}},
        volumes: $volumes,
        containers: [{name: "setup", image: $image, command: $command, env: $env, volumeMounts: $mounts,
          resources: {requests: {cpu: "100m", memory: "128Mi"}, limits: {memory: "1Gi"}},
          securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: ["ALL"]}}
        }]
      }
    }
  }};
def bootstrap($name; $stage):
  job($name; $flow_image; ["python", "/opt/azethel/bootstrap-databases.py", $stage];
    [env("PYTHONPATH"; "/app"), env("KEY_VAULT_NAME"; $vault),
     env("POSTGRES_FQDN"; $postgres), env("BOOTSTRAP_IDENTITY_NAME"; $principal)];
    [{name: "bootstrap", configMap: {name: "azethel-bootstrap"}},
     {name: "scratch", emptyDir: {medium: "Memory", sizeLimit: "1Mi"}}];
    [mount("bootstrap"; "/opt/azethel"; true), mount("scratch"; "/run/azethel"; false)]);
def app_credentials:
  [env("ETHELAPP_DATABASE_URL_FILE"; "/mnt/credentials/database-url")];
def schema_scripts:
  {name: "bootstrap", configMap: {name: "azethel-bootstrap", items: [{key: "verify-schema.py", path: "verify-schema.py"}]}};

{
  support: {apiVersion: "v1", kind: "List", items: [
    (object("ServiceAccount"; "ethel-bootstrap") |
      .metadata.annotations = {"azure.workload.identity/client-id": $client}),
    (object("ConfigMap"; "azethel-bootstrap") + {data: {
      "bootstrap-databases.py": $bootstrap, "smoke-workload.py": $smoke, "verify-schema.py": $verify
    }}),
    credentials("ethelapp-migration"; {"database-url":"ethelapp-migration-dsn"}),
    credentials("ethelflow-migration"; {"database-url":"ethelflow-migration-dsn"}),
    credentials("ethelapp-admin"; {"database-url":"ethelapp-migration-dsn", "admin-password":$admin_secret})
  ]},
  databases: bootstrap("ethel-databases"; "databases"),
  flow_migration: job("ethelflow-migrate"; $flow_image;
    ["sh", "-ec", "ETHELFLOW_POSTGRES_DSN=$(cat /mnt/credentials/database-url); export ETHELFLOW_POSTGRES_DSN; python -m alembic -c /app/alembic.ini upgrade head; exec python /opt/azethel/verify-schema.py /app/alembic.ini"];
    [env("ETHELFLOW_RUNTIME_MODE"; "deployed"), env("ETHELFLOW_MODEL_CATALOG_PATH"; "/etc/ethelflow/catalog.yaml")];
    [csi("ethelflow-migration"), {name: "catalog", configMap: {name: "ethelflow-model-catalog"}}, schema_scripts];
    [mount("credentials"; "/mnt/credentials"; true), mount("catalog"; "/etc/ethelflow"; true),
     mount("bootstrap"; "/opt/azethel"; true)]),
  app_migration: job("ethelapp-migrate"; $app_image;
    ["sh", "-ec", "python -m alembic -c /app/backend/alembic.ini upgrade head; exec python /opt/azethel/verify-schema.py /app/backend/alembic.ini"];
    app_credentials; [csi("ethelapp-migration"), schema_scripts];
    [mount("credentials"; "/mnt/credentials"; true), mount("bootstrap"; "/opt/azethel"; true)]),
  app_client: bootstrap("ethel-app-client"; "app-client"),
  app_admin: job("ethelapp-admin"; $app_image;
    ["python", "/app/scripts/make_ethelapp_admin.py", "--tenant", "ethz"];
    (app_credentials + [env("ETHELAPP_ADMIN_PASSWORD_FILE"; "/mnt/credentials/admin-password")]);
    [csi("ethelapp-admin")]; [mount("credentials"; "/mnt/credentials"; true)]),
  dependencies: (job("ethel-dependency-smoke"; $flow_image;
    ["python", "/opt/azethel/smoke-workload.py"];
    [env("AI_ACCOUNT_ENDPOINT"; $endpoint), env("AI_EMBEDDING_DEPLOYMENT_NAME"; $embedding),
     env("AI_INFERENCE_DEPLOYMENT_NAME"; $inference),
     {name: "ETHELFLOW_PROVIDER_AZETHEL_API_KEY", valueFrom: {secretKeyRef: {name: "ethel-ai-provider", key: "api-key"}}},
     {name: "ETHELFLOW_POSTGRES_DSN", valueFrom: {secretKeyRef: {name: "ethelflow-runtime", key: "postgres-dsn"}}}];
    [{name: "bootstrap", configMap: {name: "azethel-bootstrap"}}, csi("ethelflow-runtime"),
     (csi("ethelflow-ai-provider") | .name = "provider")];
    [mount("bootstrap"; "/opt/azethel"; true), mount("credentials"; "/mnt/runtime"; true),
     mount("provider"; "/mnt/provider"; true)]) |
    .spec.template.spec.serviceAccountName = "ethel-runtime" |
    .spec.template.spec.containers[0].envFrom = [{configMapRef: {name: "ethelflow-runtime"}}])
}
