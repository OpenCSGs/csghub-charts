{{- /*
Copyright OpenCSG, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/ -}}

{{/*
Effective gRPC port for the user CredentialProvider server:
- returns 0 if user.grpc.enabled is explicitly false
- returns user.grpc.port if > 0
- returns 8099 when global.substrate.enabled is true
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
{{- if gt $port 0 -}}
{{ $port }}
{{- else if dig "substrate" "enabled" false ($ctx.Values.global | default dict) -}}
8099
{{- else -}}
0
{{- end -}}
{{- end -}}
{{- end }}
