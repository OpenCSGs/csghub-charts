{{/*
Common labels for chart resources.
*/}}
{{- define "rclone-csi.labels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
{{- end }}

{{/*
Resolve an image map (repository, tag, digest) to an image reference.
Usage: {{ include "rclone-csi.image" (dict "image" .Values.image.rclone) }}
*/}}
{{- define "rclone-csi.image" -}}
{{- $image := .image -}}
{{- $ref := required "image repository is required" $image.repository -}}
{{- if $image.tag -}}
{{- $ref = printf "%s:%s" $ref $image.tag -}}
{{- end -}}
{{- if $image.digest -}}
{{- $ref = printf "%s@%s" $ref $image.digest -}}
{{- end -}}
{{- $ref -}}
{{- end }}

{{/*
Host path of the CSI node plugin socket.
*/}}
{{- define "rclone-csi.nodeSocketPath" -}}
{{- printf "%s/plugins/%s/csi.sock" (trimSuffix "/" .Values.node.kubeletDir) .Values.node.pluginDirName -}}
{{- end }}
