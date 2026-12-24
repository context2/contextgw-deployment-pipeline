{{/* Names and labels of the gateway's objects; the names are fixed, so an upgrade keeps them */}}
{{- define "gateway.fullname" -}}
gateway
{{- end -}}

{{- define "gateway.labels" -}}
app.kubernetes.io/name: contextgw
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}

{{- define "gateway.selector" -}}
app.kubernetes.io/name: contextgw
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/* The Secrets the gateway reads its DSN and control secret from */}}
{{- define "gateway.dbSecret" -}}
{{- default ("database") .Values.gateway.database.existingSecret -}}
{{- end -}}

{{- define "gateway.controlSecret" -}}
{{- default ("control-secret") .Values.gateway.control.existingSecret -}}
{{- end -}}

{{/* The gateway's settings as YAML: what the chart sets, then the caller's own */}}
{{- define "gateway.values" -}}
{{- $set := dict -}}
{{- if and .Values.gateway.control.enabled .Values.gateway.control.consoleHost -}}
{{- $_ := set $set "control" (dict "console_host" .Values.gateway.control.consoleHost) -}}
{{- end -}}
{{- $_ := set $set "console" (dict "base" .Values.gateway.console.base) -}}
{{- $p := trimSuffix "/" .Values.gateway.console.base -}}
{{- if .Values.gateway.sso.enabled -}}
{{- $sso := dict "issuer" (printf "https://%s" .Values.domains.thunderid) "client_id" "env:SSO_CLIENT_ID" "client_secret" "env:SSO_CLIENT_SECRET" "redirect_uri" (printf "https://%s%s/callback" .Values.domains.console $p) "scopes" (list "openid" "profile" "email" "groups") "access" (dict "mode" (dig "access" "mode" "auto" .Values.gateway.sso)) "console_link" true -}}
{{- $_ := set $sso "tenants" (dict "enabled" .Values.gateway.tenants.enabled "plan" .Values.gateway.tenants.plan) -}}
{{- $_ := set $set "identity" (dict "resource" (printf "https://%s" .Values.domains.console) "sso" $sso) -}}
{{- end -}}
{{- toYaml (mergeOverwrite $set (deepCopy .Values.gateway.config)) -}}
{{- end -}}

{{/* The gateway's image, repository:tag */}}
{{- define "gateway.image" -}}
{{- printf "%s:%s" .Values.gateway.image.repository (default .Chart.AppVersion .Values.gateway.image.tag) -}}
{{- end -}}
