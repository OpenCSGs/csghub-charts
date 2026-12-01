{{- define "llmwiki.bootstrapContainer" -}}
- name: prepare-database
  image: {{ include "llmwiki.image" . | quote }}
  imagePullPolicy: {{ .Values.image.pullPolicy }}
  command: ["python", "-B", "-u", "/opt/llmwiki-bootstrap/prepare.py"]
  env:
    - name: EXPECTED_DATABASE
      value: {{ .Values.database.name | quote }}
    - name: INSTALLATION_SITE
      value: {{ printf "%s/%s/%s" .Release.Namespace .Release.Name (include "llmwiki.namespace" .) | quote }}
    - name: ADMIN_DSN
      valueFrom:
        secretKeyRef:
          name: {{ required "llmwiki.migration.bootstrap.adminSecret is required for database bootstrap" .Values.migration.bootstrap.adminSecret | quote }}
          key: LLM_WIKI_BOOTSTRAP_ADMIN_DSN
    {{- $secrets := dict "SCHEMA_DSN" .Values.migration.existingSecret "API_DSN" .Values.runtimeSecrets.api "PROVISIONER_DSN" .Values.runtimeSecrets.provisioner "WORKER_DSN" .Values.runtimeSecrets.worker "MCP_DSN" .Values.runtimeSecrets.mcp "INDEX_ADMIN_DSN" .Values.runtimeSecrets.indexAdmin }}
    {{- range $name, $secret := $secrets }}
    - name: {{ $name }}
      valueFrom:
        secretKeyRef:
          name: {{ $secret | quote }}
          key: LLM_WIKI_DATABASE_URL
    {{- end }}
  securityContext: {{- include "llmwiki.containerSecurityContext" . | nindent 4 }}
  resources:
    requests: {cpu: 50m, memory: 64Mi}
    limits: {cpu: "1", memory: 256Mi}
  volumeMounts:
    - {name: database-ca, mountPath: /var/run/secrets/llmwiki-db, readOnly: true}
    - {name: bootstrap-script, mountPath: /opt/llmwiki-bootstrap, readOnly: true}
{{- end -}}
