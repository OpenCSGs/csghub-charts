{{- /*
Copyright OpenCSG, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/ -}}

{{/*
Kaniko build arguments for runner.

Usage:
  {{ include "runner.kaniko.args" (dict "ctx" . "service" $servicename) }}

Returns:
  A single-line, comma-separated string of Kaniko build arguments.
*/}}
{{- define "runner.kaniko.args" }}
  {{- $ctx := .ctx }}
  {{- $service := .service }}
  {{- $isBuiltIn := $ctx.Values.global.chartContext.isBuiltIn }}

  {{- $regRegistry := dig "registry" "registry" "" $service }}
  {{- $regRepository := dig "registry" "repository" "" $service }}
  {{- if not $regRegistry }}
    {{- if $isBuiltIn }}
      {{- $regRegistry = (include "common.registry.config" (dict "ctx" $ctx "service" $service) | fromYaml).registry }}
    {{- else }}
      {{- $regRegistry = $service.externalUrl | default "" | trimPrefix "https://" | trimPrefix "http://" }}
    {{- end }}
  {{- end }}
  {{- if not $regRepository }}
    {{- $regRepository = $ctx.Release.Namespace }}
  {{- end }}

  {{- $kanikoCache := printf "--cache-repo=%s/%s" $regRegistry $regRepository }}
  {{- $args := list "--compressed-caching=true" "--single-snapshot" "--log-format=text" }}
  {{- $args = concat $args (list "--cache=true" "--cache-ttl=24h" $kanikoCache) }}

  {{- if $service.space.pipIndexUrl }}
    {{- $args = concat $args (list (printf "--build-arg=PyPI=%s" $service.space.pipIndexUrl)) }}
  {{- end }}

  {{- $csghubEndpoint := $service.externalUrl }}
  {{- if $isBuiltIn }}
    {{- $csghubEndpoint = include "common.endpoint.csghub" $ctx }}
  {{- end }}
  {{- $hfEndpoint := printf "--build-arg=HF_ENDPOINT=%s/hf" $csghubEndpoint }}
  {{- $args = concat $args (list $hfEndpoint) }}

  {{- $insecure := $service.registry.insecure }}
  {{- if $isBuiltIn }}
    {{- $insecure = or $ctx.Values.global.registry.enabled (dig "registry" "external" "insecure" true $ctx.Values.global) }}
  {{- end }}

  {{- if $insecure }}
    {{- $args = concat $args (list
      "--skip-tls-verify"
      "--skip-tls-verify-pull"
      "--insecure"
      "--insecure-pull"
    ) }}
  {{- end }}

  {{- range $service.runner.imageBuilderKanikoArgs }}
    {{- $args = concat $args (list .) }}
  {{- end }}

  {{- join "," $args | nospace -}}
{{- end }}

{{/*
Loki readiness check.

Creates a Kubernetes init container that waits for Loki service to become ready
before proceeding with pod startup.

Usage:
  {{ include "wait-for-loki" . }}
*/}}
{{- define "wait-for-loki" }}
  {{- $service := include "common.service" . | fromYaml }}
  {{- $lokiAddress := $service.logcollector.loki.address }}
  {{- if .Values.global.chartContext.isBuiltIn }}
    {{- $lokiSvc := include "common.service" (dict "ctx" . "service" "loki") | fromYaml }}
    {{- $lokiSvcName := include "common.names.custom" (list . $lokiSvc.name) }}
    {{- $lokiSvcPort := dig "service" "port" 3100 $lokiSvc }}
    {{- $lokiAddress = printf "http://%s:%v" $lokiSvcName $lokiSvcPort }}
  {{- end }}
  - name: wait-for-loki
    image: {{ include "common.image.fixed" (dict "ctx" . "service" "" "image" "busybox:latest") }}
    imagePullPolicy: {{ or .Values.image.pullPolicy .Values.global.image.pullPolicy | quote }}
    command:
      - /bin/sh
      - -c
      - |
        until wget --spider --timeout=5 --tries=1 "{{ printf "%s/ready" (required "Loki address is required" $lokiAddress) }}";
        do
          echo 'Waiting for Loki to be ready...';
          sleep 5;
        done
        echo 'Loki is ready!'
{{- end }}

{{/*
Whether the umbrella turned Agent Substrate on (global.substrate.enabled):
"true" or "".
*/}}
{{- define "runner.substrate.globalEnabled" -}}
{{- if dig "substrate" "enabled" false (.Values.global | default dict) -}}true{{- end -}}
{{- end }}

{{/*
Whether Agent Substrate integration is enabled via substrate.enabled or
global.substrate.enabled: "true" or "".
*/}}
{{- define "runner.substrate.enabled" -}}
{{- if or (dig "enabled" false (.Values.substrate | default dict)) (include "runner.substrate.globalEnabled" .) -}}true{{- end -}}
{{- end }}

{{/*
Port of the Agent Substrate usage receiver: substrate.usageReceiver.port, else
4318 when global.substrate.enabled; "0" when off.
*/}}
{{- define "runner.substrate.usageReceiverPort" -}}
{{- $port := dig "usageReceiver" "port" 0 (.Values.substrate | default dict) | int -}}
{{- if and (eq $port 0) (include "runner.substrate.globalEnabled" .) -}}
{{- $port = 4318 -}}
{{- end -}}
{{- $port -}}
{{- end }}
