{{- define "llmwiki.dbJobName" -}}
{{- printf "%s-db-%d" (include "llmwiki.fullname" .) .Release.Revision -}}
{{- end -}}

{{- define "llmwiki.dbWaitContainer" -}}
- name: wait-for-migration
  image: {{ include "llmwiki.image" . | quote }}
  imagePullPolicy: {{ .Values.image.pullPolicy }}
  command: ["python", "-B", "-u", "-c"]
  args:
    - |
      {{- .Files.Get "files/db/wait.py" | nindent 6 }}
  env:
    - name: POD_NAMESPACE
      valueFrom:
        fieldRef: {fieldPath: metadata.namespace}
    - name: MIGRATION_JOB
      value: {{ include "llmwiki.dbJobName" . | quote }}
    - name: MIGRATION_WAIT_TIMEOUT_SECONDS
      value: {{ .Values.migration.activeDeadlineSeconds | default 900 | int64 | quote }}
  securityContext:
    {{- include "llmwiki.containerSecurityContext" . | nindent 4 }}
  resources:
    requests: {cpu: 5m, memory: 32Mi}
    limits: {cpu: 100m, memory: 64Mi}
  volumeMounts:
    - name: migration-api-access
      mountPath: /var/run/llmwiki-migration
      readOnly: true
{{- end -}}

{{- define "llmwiki.dbWaitVolume" -}}
- name: migration-api-access
  projected:
    sources:
      - serviceAccountToken:
          path: token
          expirationSeconds: 600
      - configMap:
          name: kube-root-ca.crt
          items:
            - {key: ca.crt, path: ca.crt}
{{- end -}}
