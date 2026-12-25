{{- /*
Copyright OpenCSG, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/ -}}

{{/*
Validate an actor delegation service name matching starhub-server
InstallActorIdentityBoundary (api/middleware/actor_identity_ee.go):
lowercase DNS label (1..63 chars), excluding the reserved "direct" value.
*/}}
{{- define "csghub.substrate.validService" -}}
{{- $s := trim (toString .) -}}
{{- if and (ne $s "direct") (regexMatch "^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$" $s) -}}
true
{{- end -}}
{{- end -}}

{{/*
Parse and strictly validate a canonical masked CIDR (IPv4 or IPv6), matching
starhub-server InstallActorIdentityBoundary:
  - rejects zero-bit prefixes (/0) and malformed strings
  - IPv4: 4 decimal octets 0..255 without leading zeros, prefix 1..32, host bits == 0
  - IPv6: valid hex groups (no IPv4-mapped ::ffff:a.b.c.d), prefix 1..128, host bits == 0
Returns a YAML dict:
  valid: true|false
  family: "v4"|"v6"
  prefix: <int>
  start: <int64> (v4)
  end: <int64>   (v4)
  hex: <32-char lowercase hex> (v6)
*/}}
{{- define "csghub.substrate.parseCIDR" -}}
{{- $raw := trim (toString .) -}}
{{- $res := dict "valid" false -}}
{{- $parts := splitList "/" $raw -}}
{{- if eq (len $parts) 2 -}}
  {{- $addr := index $parts 0 -}}
  {{- $plenStr := index $parts 1 -}}
  {{- if and (not (contains ":" $addr)) (regexMatch "^([1-9]|[12][0-9]|3[0-2])$" $plenStr) -}}
    {{- /* IPv4 */ -}}
    {{- $octs := splitList "." $addr -}}
    {{- if eq (len $octs) 4 -}}
      {{- $ok := true -}}
      {{- $ip := int64 0 -}}
      {{- range $octs -}}
        {{- if not (regexMatch "^(0|[1-9][0-9]{0,2})$" .) -}}
          {{- $ok = false -}}
        {{- else -}}
          {{- $v := int64 (atoi .) -}}
          {{- if gt $v 255 -}}
            {{- $ok = false -}}
          {{- else -}}
            {{- $ip = add (mul $ip 256) $v -}}
          {{- end -}}
        {{- end -}}
      {{- end -}}
      {{- if $ok -}}
        {{- $plen := atoi $plenStr -}}
        {{- $block := int64 1 -}}
        {{- range until (sub 32 $plen | int) -}}
          {{- $block = mul $block 2 -}}
        {{- end -}}
        {{- if eq (mod $ip $block) 0 -}}
          {{- $res = dict "valid" true "family" "v4" "prefix" $plen "start" $ip "end" (sub (add $ip $block) 1) -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- else if and (contains ":" $addr) (not (contains "." $addr)) (regexMatch "^([1-9]|[1-9][0-9]|1[01][0-9]|12[0-8])$" $plenStr) -}}
    {{- /* IPv6 (IPv4-mapped rejected by not contains ".") */ -}}
    {{- $halves := splitList "::" $addr -}}
    {{- $groups := list -}}
    {{- $ok := true -}}
    {{- if eq (len $halves) 1 -}}
      {{- $groups = splitList ":" $addr -}}
      {{- if ne (len $groups) 8 -}}
        {{- $ok = false -}}
      {{- end -}}
    {{- else if eq (len $halves) 2 -}}
      {{- $left := list -}}
      {{- if ne (index $halves 0) "" -}}
        {{- $left = splitList ":" (index $halves 0) -}}
      {{- end -}}
      {{- $right := list -}}
      {{- if ne (index $halves 1) "" -}}
        {{- $right = splitList ":" (index $halves 1) -}}
      {{- end -}}
      {{- $missing := sub 8 (add (len $left) (len $right)) | int -}}
      {{- if lt $missing 1 -}}
        {{- $ok = false -}}
      {{- else -}}
        {{- $groups = $left -}}
        {{- range until $missing -}}
          {{- $groups = append $groups "0" -}}
        {{- end -}}
        {{- range $right -}}
          {{- $groups = append $groups . -}}
        {{- end -}}
      {{- end -}}
    {{- else -}}
      {{- $ok = false -}}
    {{- end -}}
    {{- $hex := "" -}}
    {{- if $ok -}}
      {{- range $groups -}}
        {{- if not (regexMatch "^[0-9a-fA-F]{1,4}$" .) -}}
          {{- $ok = false -}}
        {{- else -}}
          {{- $g := lower . -}}
          {{- $pad := repeat (sub 4 (len $g) | int) "0" -}}
          {{- $hex = printf "%s%s%s" $hex $pad $g -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
    {{- if and $ok (eq (len $hex) 32) -}}
      {{- $plen := atoi $plenStr -}}
      {{- $fullNibbles := div $plen 4 | int -}}
      {{- $remBits := mod $plen 4 | int -}}
      {{- $tailStart := $fullNibbles -}}
      {{- if gt $remBits 0 -}}
        {{- $nib := substr $fullNibbles (add $fullNibbles 1 | int) $hex -}}
        {{- if and (eq $remBits 1) (not (contains $nib "08")) -}}
          {{- $ok = false -}}
        {{- else if and (eq $remBits 2) (not (contains $nib "048c")) -}}
          {{- $ok = false -}}
        {{- else if and (eq $remBits 3) (not (contains $nib "02468ace")) -}}
          {{- $ok = false -}}
        {{- end -}}
        {{- $tailStart = add $fullNibbles 1 | int -}}
      {{- end -}}
      {{- if and $ok (lt $tailStart 32) -}}
        {{- $tail := substr $tailStart 32 $hex -}}
        {{- if ne $tail (repeat (sub 32 $tailStart | int) "0") -}}
          {{- $ok = false -}}
        {{- end -}}
      {{- end -}}
      {{- if $ok -}}
        {{- $res = dict "valid" true "family" "v6" "prefix" $plen "hex" $hex -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- toYaml $res -}}
{{- end -}}

{{/*
Check whether two parsed CIDRs (a and b from csghub.substrate.parseCIDR) overlap.
Returns "true" if they overlap, empty string otherwise.
*/}}
{{- define "csghub.substrate.cidrsOverlap" -}}
{{- $a := .a -}}
{{- $b := .b -}}
{{- if eq $a.family $b.family -}}
  {{- if eq $a.family "v4" -}}
    {{- if and (le (int64 $a.start) (int64 $b.end)) (le (int64 $b.start) (int64 $a.end)) -}}
true
    {{- end -}}
  {{- else if eq $a.family "v6" -}}
    {{- $minP := min (int $a.prefix) (int $b.prefix) | int -}}
    {{- $fullNibbles := div $minP 4 | int -}}
    {{- $remBits := mod $minP 4 | int -}}
    {{- if eq (substr 0 $fullNibbles $a.hex) (substr 0 $fullNibbles $b.hex) -}}
      {{- if eq $remBits 0 -}}
true
      {{- else -}}
        {{- $hexDigits := "0123456789abcdef" -}}
        {{- $na := substr $fullNibbles (add $fullNibbles 1 | int) $a.hex -}}
        {{- $nb := substr $fullNibbles (add $fullNibbles 1 | int) $b.hex -}}
        {{- $va := 0 -}}
        {{- $vb := 0 -}}
        {{- range $i := until 16 -}}
          {{- $ch := substr $i (add $i 1 | int) $hexDigits -}}
          {{- if eq $ch $na }}{{ $va = $i }}{{ end -}}
          {{- if eq $ch $nb }}{{ $vb = $i }}{{ end -}}
        {{- end -}}
        {{- $shift := 1 -}}
        {{- range until (sub 4 $remBits | int) -}}
          {{- $shift = mul $shift 2 | int -}}
        {{- end -}}
        {{- if eq (div $va $shift) (div $vb $shift) -}}
true
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end -}}

{{/*
Discover cluster Pod CIDR(s) via Helm lookup for ActorIdentityTrustedPeers.
Order of precedence (returns only one source so CIDRs never overlap):
  1. kube-system/kubeadm-config ConfigMap (ClusterConfiguration.networking.podSubnet)
  2. Calico IPPool objects with Workload usage (only when ippools.crd.projectcalico.org CRD exists)
  3. Node spec.podCIDRs / spec.podCIDR across cluster nodes
Skips invalid, zero-bit (/0), non-canonical, and overlapping prefixes.
Returns a comma-separated list of unique CIDR strings, or empty string when
offline (helm template / GitOps / unittest) or unavailable.
*/}}
{{- define "csghub.cluster.podCIDRs" -}}
{{- $candidates := list -}}
{{- /* 1. kubeadm-config ClusterConfiguration.networking.podSubnet */ -}}
{{- $kubeadm := lookup "v1" "ConfigMap" "kube-system" "kubeadm-config" -}}
{{- if and $kubeadm $kubeadm.data (hasKey $kubeadm.data "ClusterConfiguration") -}}
  {{- $cc := fromYaml (index $kubeadm.data "ClusterConfiguration") | default dict -}}
  {{- $podSubnet := dig "networking" "podSubnet" "" $cc | toString -}}
  {{- range (splitList "," $podSubnet) -}}
    {{- $c := trim . -}}
    {{- if $c -}}
      {{- $candidates = append $candidates $c -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- /* 2. Calico IPPools allowing Workload traffic (only when the Calico CRD is installed) */ -}}
{{- if eq (len $candidates) 0 -}}
  {{- $calicoCRD := lookup "apiextensions.k8s.io/v1" "CustomResourceDefinition" "" "ippools.crd.projectcalico.org" -}}
  {{- if $calicoCRD -}}
    {{- $pools := lookup "crd.projectcalico.org/v1" "IPPool" "" "" -}}
    {{- if and $pools $pools.items -}}
      {{- range $pools.items -}}
        {{- $spec := .spec | default dict -}}
        {{- $c := trim (toString (dig "cidr" "" $spec)) -}}
        {{- $allowedUses := dig "allowedUses" list $spec -}}
        {{- $allowsWorkload := or (eq (len $allowedUses) 0) (has "Workload" $allowedUses) -}}
        {{- if and $allowsWorkload (not (dig "disabled" false $spec)) $c -}}
          {{- $candidates = append $candidates $c -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- /* 3. Node spec.podCIDRs / spec.podCIDR */ -}}
{{- if eq (len $candidates) 0 -}}
  {{- $nodes := lookup "v1" "Node" "" "" -}}
  {{- if and $nodes $nodes.items -}}
    {{- range $nodes.items -}}
      {{- $spec := .spec | default dict -}}
      {{- if $spec.podCIDRs -}}
        {{- range $spec.podCIDRs -}}
          {{- $c := trim (toString .) -}}
          {{- if $c -}}
            {{- $candidates = append $candidates $c -}}
          {{- end -}}
        {{- end -}}
      {{- else if $spec.podCIDR -}}
        {{- $c := trim (toString $spec.podCIDR) -}}
        {{- if $c -}}
          {{- $candidates = append $candidates $c -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- $cidrs := list -}}
{{- $parsedList := list -}}
{{- range (uniq $candidates) -}}
  {{- $c := . -}}
  {{- $parsed := include "csghub.substrate.parseCIDR" $c | fromYaml | default dict -}}
  {{- if $parsed.valid -}}
    {{- $overlaps := false -}}
    {{- range $existing := $parsedList -}}
      {{- if eq (include "csghub.substrate.cidrsOverlap" (dict "a" $parsed "b" $existing)) "true" -}}
        {{- $overlaps = true -}}
      {{- end -}}
    {{- end -}}
    {{- if not $overlaps -}}
      {{- $cidrs = append $cidrs $c -}}
      {{- $parsedList = append $parsedList $parsed -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- join "," $cidrs -}}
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
  {{- $autoDetect := dig "autoDetectPodCIDR" false $trustedCfg -}}
  {{- $serverFlag := dig "environments" "STARHUB_SERVER_SUBSTRATE_ENABLED" $shared.STARHUB_SERVER_SUBSTRATE_ENABLED (.Values.server | default dict) -}}
  {{- $substrateEnabled := or (dig "enabled" false $substrate) (eq (lower (toString $serverFlag)) "true") -}}
  {{- $peers := list -}}
  {{- $parsedPeers := list -}}
  {{- range $explicitPeers -}}
    {{- $entry := trim (toString .) -}}
    {{- if $entry -}}
      {{- $parts := splitList "=" $entry -}}
      {{- if ne (len $parts) 2 -}}
        {{- fail (printf "global.substrate.actorIdentityTrustedPeers.peers entry %q must use service=CIDR format" $entry) -}}
      {{- end -}}
      {{- $svc := trim (index $parts 0) -}}
      {{- $cidr := trim (index $parts 1) -}}
      {{- if ne (include "csghub.substrate.validService" $svc) "true" -}}
        {{- fail (printf "global.substrate.actorIdentityTrustedPeers.peers entry %q has an invalid service name (must match ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ and not be \"direct\")" $entry) -}}
      {{- end -}}
      {{- $parsed := include "csghub.substrate.parseCIDR" $cidr | fromYaml | default dict -}}
      {{- if not $parsed.valid -}}
        {{- fail (printf "global.substrate.actorIdentityTrustedPeers.peers entry %q has an invalid or non-canonical CIDR" $entry) -}}
      {{- end -}}
      {{- range $existing := $parsedPeers -}}
        {{- if eq (include "csghub.substrate.cidrsOverlap" (dict "a" $parsed "b" $existing.parsed)) "true" -}}
          {{- fail (printf "global.substrate.actorIdentityTrustedPeers.peers entries %q and %q have overlapping CIDRs" $existing.entry $entry) -}}
        {{- end -}}
      {{- end -}}
      {{- $peers = append $peers (printf "%s=%s" $svc $cidr) -}}
      {{- $parsedPeers = append $parsedPeers (dict "entry" $entry "parsed" $parsed) -}}
    {{- end -}}
  {{- end -}}
  {{- if and (eq (len $peers) 0) $autoDetect $substrateEnabled $enrollmentService -}}
    {{- if ne (include "csghub.substrate.validService" $enrollmentService) "true" -}}
      {{- fail (printf "global.substrate.enrollmentService %q is invalid (must match ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ and not be \"direct\")" $enrollmentService) -}}
    {{- end -}}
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
  {{- if and (gt (len $peers) 0) (not (hasKey $shared "STARHUB_SERVER_ACTOR_IDENTITY_TRUSTED_PEERS")) -}}
    {{- $_ := set $env "STARHUB_SERVER_ACTOR_IDENTITY_TRUSTED_PEERS" (join "," $peers) -}}
  {{- end -}}
  {{- if and $enrollmentService (not (hasKey $shared "STARHUB_SERVER_SUBSTRATE_ENROLLMENT_SERVICE")) (or (hasKey $env "STARHUB_SERVER_ACTOR_IDENTITY_TRUSTED_PEERS") (ne $enrollmentService "agentichub-server")) -}}
    {{- $_ := set $env "STARHUB_SERVER_SUBSTRATE_ENROLLMENT_SERVICE" $enrollmentService -}}
  {{- end -}}
{{- end -}}
{{- toYaml $env -}}
{{- end -}}
