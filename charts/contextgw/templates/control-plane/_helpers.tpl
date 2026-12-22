{{- define "cp.fullname" -}}
contextgw-cp
{{- end -}}

{{- define "cp.labels" -}}
app.kubernetes.io/name: contextgw-cp
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}

{{- define "cp.selector" -}}
app.kubernetes.io/name: contextgw-cp
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "cp.dbSecret" -}}{{ default (printf "%s-db" (include "cp.fullname" .)) .Values.controlPlane.database.existingSecret }}{{- end -}}
{{- define "cp.authSecret" -}}{{ default (printf "%s-auth" (include "cp.fullname" .)) .Values.controlPlane.auth.existingSecret }}{{- end -}}
{{- define "cp.idpSecret" -}}{{ default (printf "%s-idp" (include "cp.fullname" .)) .Values.controlPlane.idp.existingSecret }}{{- end -}}
