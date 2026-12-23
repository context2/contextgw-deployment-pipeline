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
{{- $_ := set $set "console" (dict "base" .Values.gateway.console.base) -}}
{{- $p := trimSuffix "/" .Values.gateway.console.base -}}
{{- if .Values.gateway.sso.enabled -}}
{{- $sso := dict "issuer" (printf "https://%s" .Values.domains.thunderid) "client_id" "env:SSO_CLIENT_ID" "client_secret" "env:SSO_CLIENT_SECRET" "redirect_uri" (printf "https://%s%s/callback" .Values.domains.console $p) "scopes" (list "openid" "profile" "email" "groups") "access" (dict "mode" "approval") "console_link" true -}}
{{- $_ := set $set "identity" (dict "resource" (printf "https://%s" .Values.domains.console) "sso" $sso) -}}
{{- end -}}
{{- toYaml (mergeOverwrite $set (deepCopy .Values.gateway.config)) -}}
{{- end -}}
