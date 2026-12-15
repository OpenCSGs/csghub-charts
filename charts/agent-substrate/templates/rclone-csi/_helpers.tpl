{{/*
Namespace for the optional rclone CSI driver resources.
*/}}
{{- define "agent-substrate.rcloneCsi.namespace" -}}
{{- default .Release.Namespace .Values.rcloneCsi.namespace -}}
{{- end -}}

{{/*
Resolve an rclone CSI image map (repository, tag, digest).
Usage: {{ include "agent-substrate.rcloneCsi.image" (dict "image" .Values.rcloneCsi.image.rclone) }}
*/}}
{{- define "agent-substrate.rcloneCsi.image" -}}
{{- $image := .image -}}
{{- $ref := required "rcloneCsi image repository is required" $image.repository -}}
{{- if $image.tag -}}
{{- $ref = printf "%s:%s" $ref $image.tag -}}
{{- end -}}
{{- if $image.digest -}}
{{- $ref = printf "%s@%s" $ref $image.digest -}}
{{- end -}}
{{- $ref -}}
{{- end -}}

{{/*
Host path of the CSI node plugin socket.
*/}}
{{- define "agent-substrate.rcloneCsi.nodeSocketPath" -}}
{{- printf "%s/plugins/%s/csi.sock" (trimSuffix "/" .Values.rcloneCsi.node.kubeletDir) .Values.rcloneCsi.node.pluginDirName -}}
{{- end -}}
