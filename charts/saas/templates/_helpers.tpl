{{/* A secret value made once and kept: the one in the cluster if there is one (or in its old-named Secret), else random */}}
{{- define "saas.keep" -}}
{{- $existing := (lookup "v1" "Secret" .ns .secret) -}}
{{- if and (not $existing) .old -}}{{- $existing = (lookup "v1" "Secret" .ns .old) -}}{{- end -}}
{{- if and $existing (hasKey $existing.data .key) -}}
{{- index $existing.data .key | b64dec -}}
{{- else -}}
{{- randAlphaNum 40 -}}
{{- end -}}
{{- end -}}

{{/* The class a claim asks for: the R2 volumes' class in R2 mode, else its own or the chart's */}}
{{- define "saas.storageClass" -}}
{{- if and .root.Values.storage.r2.enabled (or (not .pg) .root.Values.storage.r2.postgres) -}}
{{- .root.Values.storage.r2.className -}}
{{- else -}}
{{- default .root.Values.storage.className .class -}}
{{- end -}}
{{- end -}}
