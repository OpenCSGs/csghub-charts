{{- /*
Copyright OpenCSG, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/ -}}

{{/*
Effective gRPC port for the user CredentialProvider server:
- returns 0 if user.grpc.enabled is explicitly false
- returns user.grpc.port if > 0
- returns 8099 when the chart or the server environment enables Substrate
- otherwise returns 0
Usage:
  {{ include "csghub.user.grpcPort" (dict "ctx" . "service" $service) | int }}
*/}}
{{- define "csghub.user.grpcPort" -}}
{{- $ctx := .ctx -}}
{{- $service := .service -}}
{{- $grpc := dig "grpc" dict $service -}}
{{- if and (hasKey $grpc "enabled") (not $grpc.enabled) -}}
0
{{- else -}}
{{- $port := dig "port" 0 $grpc | int -}}
{{- /* Server pod env takes precedence over the shared ConfigMap. */ -}}
{{- $shared := $ctx.Values.environments | default dict -}}
{{- $serverFlag := dig "environments" "STARHUB_SERVER_SUBSTRATE_ENABLED" $shared.STARHUB_SERVER_SUBSTRATE_ENABLED ($ctx.Values.server | default dict) -}}
{{- if gt $port 0 -}}
{{ $port }}
{{- else if or (dig "substrate" "enabled" false ($ctx.Values.global | default dict)) (eq (lower (toString $serverFlag)) "true") -}}
8099
{{- else -}}
0
{{- end -}}
{{- end -}}
{{- end }}
