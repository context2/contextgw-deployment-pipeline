{{- define "contextgw.fullname" -}}
contextgw
{{- end -}}

{{- define "contextgw.labels" -}}
app.kubernetes.io/name: contextgw
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}

{{- define "contextgw.selector" -}}
app.kubernetes.io/name: contextgw
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "contextgw.dbSecret" -}}
{{- default (printf "%s-db" (include "contextgw.fullname" .)) .Values.gateway.database.existingSecret -}}
{{- end -}}

{{- define "contextgw.controlSecret" -}}
{{- default (printf "%s-control" (include "contextgw.fullname" .)) .Values.gateway.control.existingSecret -}}
{{- end -}}

{{/* The gateway's settings as YAML: what the chart sets, then the caller's own */}}
{{- define "contextgw.values" -}}
{{- $set := dict -}}
{{- if and .Values.gateway.control.enabled .Values.gateway.control.consoleHost -}}
{{- $_ := set $set "control" (dict "console_host" .Values.gateway.control.consoleHost) -}}
{{- end -}}
{{- toYaml (mergeOverwrite $set (deepCopy .Values.gateway.config)) -}}
{{- end -}}
