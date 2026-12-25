{{- /*
Copyright OpenCSG, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/ -}}

{{/*
Discover cluster Pod CIDR(s) via Helm lookup for ActorIdentityTrustedPeers.
Order of precedence (returns only one source so CIDRs never overlap):
  1. kube-system/kubeadm-config ConfigMap (ClusterConfiguration.networking.podSubnet)
  2. Calico IPPool objects (only when the ippools.crd.projectcalico.org CRD exists)
  3. Node spec.podCIDRs / spec.podCIDR across cluster nodes
Skips 0.0.0.0/0 and ::/0 (rejected by csghub-server).
Returns a comma-separated list of unique CIDR strings, or empty string when
offline (helm template / unittest) or unavailable.
*/}}
{{- define "csghub.cluster.podCIDRs" -}}
{{- $cidrs := list -}}
{{- /* 1. kubeadm-config ClusterConfiguration.networking.podSubnet */ -}}
{{- $kubeadm := lookup "v1" "ConfigMap" "kube-system" "kubeadm-config" -}}
{{- if and $kubeadm $kubeadm.data (hasKey $kubeadm.data "ClusterConfiguration") -}}
  {{- $cc := fromYaml (index $kubeadm.data "ClusterConfiguration") | default dict -}}
  {{- $podSubnet := dig "networking" "podSubnet" "" $cc | toString -}}
  {{- range (splitList "," $podSubnet) -}}
    {{- $c := trim . -}}
    {{- if and $c (ne $c "0.0.0.0/0") (ne $c "::/0") -}}
      {{- $cidrs = append $cidrs $c -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- /* 2. Calico IPPools (only when the Calico CRD is installed) */ -}}
{{- if eq (len $cidrs) 0 -}}
  {{- $calicoCRD := lookup "apiextensions.k8s.io/v1" "CustomResourceDefinition" "" "ippools.crd.projectcalico.org" -}}
  {{- if $calicoCRD -}}
    {{- $pools := lookup "crd.projectcalico.org/v1" "IPPool" "" "" -}}
    {{- if and $pools $pools.items -}}
      {{- range $pools.items -}}
        {{- $spec := .spec | default dict -}}
        {{- $c := trim (toString (dig "cidr" "" $spec)) -}}
        {{- if and $c (not (dig "disabled" false $spec)) (ne $c "0.0.0.0/0") (ne $c "::/0") -}}
          {{- $cidrs = append $cidrs $c -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- /* 3. Node spec.podCIDRs / spec.podCIDR */ -}}
{{- if eq (len $cidrs) 0 -}}
  {{- $nodes := lookup "v1" "Node" "" "" -}}
  {{- if and $nodes $nodes.items -}}
    {{- range $nodes.items -}}
      {{- $spec := .spec | default dict -}}
      {{- if $spec.podCIDRs -}}
        {{- range $spec.podCIDRs -}}
          {{- $c := trim (toString .) -}}
          {{- if and $c (ne $c "0.0.0.0/0") (ne $c "::/0") -}}
            {{- $cidrs = append $cidrs $c -}}
          {{- end -}}
        {{- end -}}
      {{- else if $spec.podCIDR -}}
        {{- $c := trim (toString $spec.podCIDR) -}}
        {{- if and $c (ne $c "0.0.0.0/0") (ne $c "::/0") -}}
          {{- $cidrs = append $cidrs $c -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- join "," (uniq $cidrs) -}}
{{- end -}}

{{/*
Build the Actor Identity delegation env map for Hub server and AIGateway.
Returns a YAML dict containing STARHUB_SERVER_ACTOR_IDENTITY_TRUSTED_PEERS
and (when applicable) STARHUB_SERVER_SUBSTRATE_ENROLLMENT_SERVICE.
Explicit values in .Values.environments take precedence and are not shadowed.
*/}}
{{- define "csghub.substrate.actorIdentityEnv" -}}
{{- $env := dict -}}
{{- if ne .Values.global.edition "ce" -}}
  {{- $shared := .Values.environments | default dict -}}
  {{- $substrate := dig "substrate" dict (.Values.global | default dict) -}}
  {{- $enrollmentService := trim (toString (dig "enrollmentService" "agentichub-server" $substrate)) -}}
  {{- $trustedCfg := dig "actorIdentityTrustedPeers" dict $substrate -}}
  {{- $explicitPeers := dig "peers" list $trustedCfg -}}
  {{- $autoDetect := true -}}
  {{- if hasKey $trustedCfg "autoDetectPodCIDR" -}}
    {{- $autoDetect = $trustedCfg.autoDetectPodCIDR -}}
  {{- end -}}
  {{- $serverFlag := dig "environments" "STARHUB_SERVER_SUBSTRATE_ENABLED" $shared.STARHUB_SERVER_SUBSTRATE_ENABLED (.Values.server | default dict) -}}
  {{- $substrateEnabled := or (dig "enabled" false $substrate) (eq (lower (toString $serverFlag)) "true") -}}
  {{- $agentichubEnabled := dig "enabled" false (.Values.agentichub | default dict) -}}
  {{- $peers := list -}}
  {{- range $explicitPeers -}}
    {{- $entry := trim (toString .) -}}
    {{- if $entry -}}
      {{- $peers = append $peers $entry -}}
    {{- end -}}
  {{- end -}}
  {{- if and (eq (len $peers) 0) $autoDetect $substrateEnabled $agentichubEnabled $enrollmentService -}}
    {{- $detected := include "csghub.cluster.podCIDRs" . -}}
    {{- if $detected -}}
      {{- range (splitList "," $detected) -}}
        {{- $cidr := trim . -}}
        {{- if $cidr -}}
          {{- $peers = append $peers (printf "%s=%s" $enrollmentService $cidr) -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- $peers = uniq $peers -}}
  {{- if and (gt (len $peers) 0) (not (hasKey $shared "STARHUB_SERVER_ACTOR_IDENTITY_TRUSTED_PEERS")) -}}
    {{- $_ := set $env "STARHUB_SERVER_ACTOR_IDENTITY_TRUSTED_PEERS" (join "," $peers) -}}
  {{- end -}}
  {{- if and $enrollmentService (not (hasKey $shared "STARHUB_SERVER_SUBSTRATE_ENROLLMENT_SERVICE")) (or (hasKey $env "STARHUB_SERVER_ACTOR_IDENTITY_TRUSTED_PEERS") (ne $enrollmentService "agentichub-server")) -}}
    {{- $_ := set $env "STARHUB_SERVER_SUBSTRATE_ENROLLMENT_SERVICE" $enrollmentService -}}
  {{- end -}}
{{- end -}}
{{- toYaml $env -}}
{{- end -}}
