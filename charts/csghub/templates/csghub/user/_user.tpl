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

{{/*
Name of the user-only Secret holding Ed25519 JWT signing and Service Auth credentials.
Kept separate from the shared csghub-core ConfigMap and csghub-secrets Secret so
non-user services never receive STARHUB_JWT_SIGNING_PRIVATE_KEY.
*/}}
{{- define "csghub.user.authSecretName" -}}
{{- include "common.names.custom" (list . "user-auth") -}}
{{- end }}

{{/*
Whether Service Auth (STARHUB_SERVER_SERVICE_AUTH_SECRETS) is configured on the user service.
Returns "true" or "false".
*/}}
{{- define "csghub.user.serviceAuthEnabled" -}}
{{- $ctx := .ctx -}}
{{- $service := .service -}}
{{- if eq (dig "edition" "ee" ($ctx.Values.global | default dict)) "ce" -}}
false
{{- else -}}
{{- $sa := dig "serviceAuth" dict $service -}}
{{- $existing := dig "existingSecret" "" $sa -}}
{{- $secrets := dig "secrets" dict $sa -}}
{{- if or (ne $existing "") (not (empty $secrets)) -}}
true
{{- else -}}
false
{{- end -}}
{{- end -}}
{{- end }}

{{/*
Whether Ed25519 JWT signing (STARHUB_JWT_SIGNING_PRIVATE_KEY) is enabled on the user service.
Enabled for EE/SaaS when:
- user.jwtSigning.enabled is explicitly true, OR
- user.jwtSigning.existingSecret is set, OR
- user.serviceAuth is configured (Service JWT minting requires the Ed25519 signing key),
unless user.jwtSigning.enabled is explicitly false.
Returns "true" or "false".
*/}}
{{- define "csghub.user.jwtSigningEnabled" -}}
{{- $ctx := .ctx -}}
{{- $service := .service -}}
{{- if eq (dig "edition" "ee" ($ctx.Values.global | default dict)) "ce" -}}
false
{{- else -}}
{{- $jwt := dig "jwtSigning" dict $service -}}
{{- if and (hasKey $jwt "enabled") (not $jwt.enabled) -}}
false
{{- else if or (and (hasKey $jwt "enabled") $jwt.enabled) (ne (dig "existingSecret" "" $jwt) "") (eq (include "csghub.user.serviceAuthEnabled" (dict "ctx" $ctx "service" $service)) "true") -}}
true
{{- else -}}
false
{{- end -}}
{{- end -}}
{{- end }}

{{/*
Render and validate STARHUB_SERVER_SERVICE_AUTH_SECRETS CSV from user.serviceAuth.secrets.
Supports string or list-of-strings values per service for zero-downtime secret rotation.
*/}}
{{- define "csghub.user.serviceAuthSecretsCSV" -}}
{{- $sa := dig "serviceAuth" dict .service -}}
{{- $secrets := dig "secrets" dict $sa -}}
{{- $entries := list -}}
{{- range $name := keys $secrets | sortAlpha -}}
  {{- $val := index $secrets $name -}}
  {{- $list := list -}}
  {{- if kindIs "slice" $val -}}
    {{- $list = $val -}}
  {{- else -}}
    {{- $list = list $val -}}
  {{- end -}}
  {{- if empty $list -}}
    {{- fail (printf "user.serviceAuth.secrets.%s must not be empty" $name) -}}
  {{- end -}}
  {{- range $secret := $list -}}
    {{- $s := toString $secret -}}
    {{- if lt (len $s) 32 -}}
      {{- fail (printf "user.serviceAuth.secrets.%s secret must be at least 32 characters" $name) -}}
    {{- end -}}
    {{- if or (contains "," $s) (contains "=" $s) (contains " " $s) (contains "\n" $s) -}}
      {{- fail (printf "user.serviceAuth.secrets.%s secret must not contain commas, equals, or whitespace" $name) -}}
    {{- end -}}
    {{- $entries = append $entries (printf "%s=%s" $name $s) -}}
  {{- end -}}
{{- end -}}
{{- join "," $entries -}}
{{- end }}
