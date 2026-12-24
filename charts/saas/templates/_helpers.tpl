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

{{/* The class a claim asks for: the R2 class in R2 mode (not for PostgreSQL, which stays on the local disk), else its own or the chart's */}}
{{- define "saas.storageClass" -}}
{{- if and .root.Values.storage.r2.enabled (not .pg) -}}
{{- .root.Values.storage.r2.className -}}
{{- else -}}
{{- default .root.Values.storage.className .class -}}
{{- end -}}
{{- end -}}

{{/* Refuse identity.customGate when ThunderID's gate_client does not point at the console host, and the reverse */}}
{{- define "saas.checkGate" -}}
{{- $host := dig "configuration" "gateClient" "hostname" "" .Values.thunderid -}}
{{- $custom := .Values.identity.customGate -}}
{{- if and $custom (ne $host .Values.domains.console) -}}
{{- fail (printf "identity.customGate is true: set thunderid.configuration.gateClient.hostname to %s (and scheme https, port 443, path /gate)" .Values.domains.console) -}}
{{- end -}}
{{- if and (not $custom) $host (eq $host .Values.domains.console) -}}
{{- fail "thunderid.configuration.gateClient.hostname points at the console: set identity.customGate to true as well, or remove the hostname" -}}
{{- end -}}
{{- end -}}
