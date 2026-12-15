{{- define "llmwiki.namespace" -}}
{{- default .Release.Namespace .Values.targetNamespace -}}
{{- end -}}

{{- define "llmwiki.fullname" -}}
{{- if eq .Release.Name .Chart.Name -}}
{{- .Chart.Name -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name .Chart.Name | trunc 46 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "llmwiki.selectorLabels" -}}
app.kubernetes.io/name: {{ .Chart.Name | quote }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
{{- end -}}

{{- define "llmwiki.labels" -}}
{{ include "llmwiki.selectorLabels" . }}
app.kubernetes.io/managed-by: {{ .Release.Service | quote }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | quote }}
{{- end -}}

{{- define "llmwiki.image" -}}
{{- $global := (default dict .Values.global).image | default dict -}}
{{- $registry := default $global.registry .Values.image.registry -}}
{{- if eq $global.registryPolicy "force" -}}
  {{- $registry = or $global.registry "registry.opencsg.com" -}}
{{- end -}}
{{- $repository := required "llmwiki.image.repository is required" .Values.image.repository -}}
{{- if or (contains "@" $repository) (contains ":" $repository) -}}
  {{- fail "llmwiki.image.repository must be a repository path without a tag or digest" -}}
{{- end -}}
{{- /* Normalize the same way as common.image: an OpenCSG mirror registry gets
       the opencsghq/ prefix when the repository is not already namespaced.
       The registry stays required because the default repository has no host
       prefix for common.image._resolve to parse. */}}
{{- $registry = required "llmwiki.image.registry is required" (trimSuffix "/" $registry) -}}
{{- $resolved := include "common.image._resolve" (dict "registry" $registry "image" $repository) | fromYaml -}}
{{- $repository = $resolved.image -}}
{{- if not (regexMatch "^sha256:[0-9a-f]{64}$" .Values.image.digest) -}}
  {{- fail "llmwiki.image.digest must be a complete sha256 digest" -}}
{{- end -}}
{{- printf "%s/%s@%s" $registry $repository .Values.image.digest -}}
{{- end -}}

{{- define "llmwiki.pullSecret" -}}
{{- $name := .Values.image.pullSecret -}}
{{- if not $name -}}
  {{- $secrets := .Values.image.pullSecrets | default list -}}
  {{- if not $secrets -}}
    {{- $secrets = (default dict (default dict .Values.global).image).pullSecrets | default list -}}
  {{- end -}}
  {{- if gt (len $secrets) 1 -}}
    {{- fail "set llmwiki.image.pullSecret to one registry Secret for the PRD112 provisioner" -}}
  {{- else if $secrets -}}
    {{- $item := first $secrets -}}
    {{- if kindIs "map" $item -}}
      {{- $name = required "global.image.pullSecrets entry needs a name" $item.name -}}
    {{- else -}}
      {{- $name = $item -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- if $name -}}
  {{- if not (regexMatch "^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$" $name) -}}
    {{- fail "LLMWiki registry Secret name must be a DNS label of at most 63 characters" -}}
  {{- end -}}
  {{- $name -}}
{{- end -}}
{{- end -}}

{{- define "llmwiki.sourceClaim" -}}
{{- default (printf "%s-source-objects" (include "llmwiki.fullname" .)) .Values.persistence.sourceObjects.existingClaim -}}
{{- end -}}

{{- define "llmwiki.auditClaim" -}}
{{- default (printf "%s-audit" (include "llmwiki.fullname" .)) .Values.persistence.audit.existingClaim -}}
{{- end -}}

{{- define "llmwiki.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: 10001
runAsGroup: 10001
fsGroup: 10001
seccompProfile:
  type: RuntimeDefault
{{- end -}}

{{- define "llmwiki.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: ["ALL"]
{{- end -}}

{{- define "llmwiki.databaseEnv" -}}
- name: LLM_WIKI_ENVIRONMENT
  value: production
- name: LLM_WIKI_DATABASE_NAME_OVERRIDE
  value: {{ .Values.database.name | quote }}
- name: LLM_WIKI_DATABASE_CA_REFERENCE
  value: /var/run/secrets/llmwiki-db/ca.crt
{{- end -}}
