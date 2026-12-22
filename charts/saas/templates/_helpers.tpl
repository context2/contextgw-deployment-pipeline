{{/* A secret value made once and kept: the one in the cluster if there is one, else random */}}
{{- define "saas.keep" -}}
{{- $existing := (lookup "v1" "Secret" .ns .secret) -}}
{{- if and $existing (hasKey $existing.data .key) -}}
{{- index $existing.data .key | b64dec -}}
{{- else -}}
{{- randAlphaNum 40 -}}
{{- end -}}
{{- end -}}
