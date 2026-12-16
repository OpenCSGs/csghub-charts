{{- /*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/ -}}

{{/*
Generate Gateway API Configuration with proper merging logic

Usage:
{{ include "common.gateway.config" (dict "ctx" . "service" .Values.webapp) }}

Parameters:
- service: Service-specific gateway configuration (from .Values.<service>)
- ctx: Global helm context (the root context)

Returns: YAML configuration with merged gateway settings
*/}}
{{- define "common.gateway.config" }}
  {{- $ctx := .ctx }}
  {{- $service := .service }}

  {{- /* Configuration priority: service-level gateway > global gateway */}}

  {{- /* Default configuration from global gateway */}}
  {{- $globalGateway := $ctx.Values.global.gateway }}
  {{- $gatewayConfig := dict
    "enabled" (dig "enabled" false $globalGateway)
    "controllerName" (dig "controllerName" "nginx" $globalGateway)
    "tls" (dict
      "enabled" (dig "tls" "enabled" false $globalGateway)
      "secretName" (dig "tls" "secretName" "" $globalGateway)
    )
    "service" (dict
      "type" (dig "service" "type" "LoadBalancer" $globalGateway)
      "nodePorts" (dict
        "http" (dig "service" "nodePorts" "http" "30080" $globalGateway)
        "https" (dig "service" "nodePorts" "https" "30443" $globalGateway)
        "gitssh" (dig "service" "nodePorts" "gitssh" "30022" $globalGateway)
      )
    )
    "basicAuth" (dict
      "username" (dig "basicAuth" "username" "" $globalGateway)
      "password" (dig "basicAuth" "password" "" $globalGateway)
    )
  }}

  {{- /* Service-level gateway configuration (higher priority) */}}
  {{- with $service.gateway }}
    {{- $gatewayConfig = merge (dict
      "controllerName" (.controllerName | default $gatewayConfig.controllerName)
      "service" (dict
        "type" (dig "service" "type" $gatewayConfig.service.type .)
        "nodePorts" (dict
          "http" (dig "service" "nodePorts" "http" $gatewayConfig.service.nodePorts.http .)
          "https" (dig "service" "nodePorts" "https" $gatewayConfig.service.nodePorts.https .)
          "gitssh" (dig "service" "nodePorts" "gitssh" $gatewayConfig.service.nodePorts.gitssh .)
        )
      )
      "basicAuth" (dict
        "username" (dig "basicAuth" "username" $gatewayConfig.basicAuth.username .)
        "password" (dig "basicAuth" "password" $gatewayConfig.basicAuth.password .)
      )
    ) $gatewayConfig }}
    {{- /* bool fields: merge/mergo drops explicit false, so use set+hasKey. */}}
    {{- if hasKey . "enabled" }}
      {{- $gatewayConfig = set $gatewayConfig "enabled" .enabled }}
    {{- end }}
    {{- /* tls sub-dict: rebuild rather than merge so bool fields preserve explicit false. */}}
    {{- with dig "tls" dict . }}
      {{- $gatewayConfig = set $gatewayConfig "tls" (dict
        "enabled" (dig "enabled" $gatewayConfig.tls.enabled .)
        "secretName" (dig "secretName" $gatewayConfig.tls.secretName .)
      ) }}
    {{- end }}
  {{- end }}

  {{- if and $gatewayConfig.tls.enabled (not $gatewayConfig.tls.secretName) }}
    {{ fail "TLS secretName must be set when TLS is enabled" }}
  {{- end }}

  {{- $gatewayConfig | toYaml -}}
{{- end -}}

{{/*
Select the TCPRoute apiVersion for the target cluster.

TCPRoute is served as gateway.networking.k8s.io/v1 by newer Gateway API
bundles; older bundles only serve v1alpha2. Prefer the version the CRD
actually serves, fall back to discovery for render-only pipelines, and let
operators override it with global.gateway.tcpRouteAPIVersion when neither is
reliable.

Note: CRDs installed by the same release are not visible to lookup or
Capabilities while Helm renders, so a fresh chart-managed install falls back
to v1alpha2. The bundled Gateway API bundle (v1.6.1) still serves it.

Usage:
{{ include "common.gateway.tcpRouteAPIVersion" . }}

Returns: gateway.networking.k8s.io/v1 or gateway.networking.k8s.io/v1alpha2
*/}}
{{- define "common.gateway.tcpRouteAPIVersion" -}}
{{- $version := dig "gateway" "tcpRouteAPIVersion" "" (.Values.global | default dict) -}}
{{- if not $version -}}
{{- $crd := lookup "apiextensions.k8s.io/v1" "CustomResourceDefinition" "" "tcproutes.gateway.networking.k8s.io" -}}
{{- if $crd -}}
{{- range $crd.spec.versions -}}
{{- if and (eq .name "v1") .served -}}
{{- $version = "gateway.networking.k8s.io/v1" -}}
{{- end -}}
{{- end -}}
{{- if not $version -}}
{{- $version = "gateway.networking.k8s.io/v1alpha2" -}}
{{- end -}}
{{- else -}}
{{- $hasTCPRouteV1 := .Capabilities.APIVersions.Has "gateway.networking.k8s.io/v1/TCPRoute" -}}
{{- $version = ternary "gateway.networking.k8s.io/v1" "gateway.networking.k8s.io/v1alpha2" $hasTCPRouteV1 -}}
{{- end -}}
{{- end -}}
{{- $version -}}
{{- end -}}