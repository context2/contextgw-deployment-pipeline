{{- define "control.fullname" -}}
control
{{- end -}}

{{- define "control.labels" -}}
app.kubernetes.io/name: contextgw-cp
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}

{{- define "control.selector" -}}
app.kubernetes.io/name: contextgw-cp
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "control.dbSecret" -}}{{ include "gateway.dbSecret" . }}{{- end -}}
{{- define "control.authSecret" -}}{{ default "control-auth" .Values.controlPlane.auth.existingSecret }}{{- end -}}
{{- define "control.idpSecret" -}}{{ default "control-idp" .Values.controlPlane.idp.existingSecret }}{{- end -}}
