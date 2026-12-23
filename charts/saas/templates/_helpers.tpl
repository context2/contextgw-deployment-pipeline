{{/* A secret value made once and kept: the one in the cluster if there is one, else random */}}
{{- define "saas.keep" -}}
{{- $existing := (lookup "v1" "Secret" .ns .secret) -}}
{{- if and $existing (hasKey $existing.data .key) -}}
{{- index $existing.data .key | b64dec -}}
{{- else -}}
{{- randAlphaNum 40 -}}
{{- end -}}
{{- end -}}

{{/* "true" when the volumes are R2 prefixes mounted live */}}
{{- define "saas.r2mount" -}}
{{- $r := .Values.storage.r2 -}}
{{- if and $r.enabled (not (has $r.mode (list "sync" "mount"))) -}}
{{- fail "storage.r2.mode is sync or mount" -}}
{{- end -}}
{{- if and $r.enabled (eq $r.mode "mount") -}}true{{- end -}}
{{- end -}}

{{/* "true" when the data is on the node's disk and copied to R2 on a schedule */}}
{{- define "saas.r2sync" -}}
{{- if and .Values.storage.r2.enabled (eq .Values.storage.r2.mode "sync") -}}true{{- end -}}
{{- end -}}

{{/* The class a claim asks for: the R2 volumes' class in R2 mount mode, else its own or the chart's */}}
{{- define "saas.storageClass" -}}
{{- if include "saas.r2mount" .root -}}
{{- .root.Values.storage.r2.className -}}
{{- else -}}
{{- default .root.Values.storage.className .class -}}
{{- end -}}
{{- end -}}

{{/* rclone's remote "r2" and the bucket, from the values and the Secret with the keys */}}
{{- define "saas.r2env" -}}
{{- $r := .Values.storage.r2 -}}
- {name: RCLONE_CONFIG_R2_TYPE, value: s3}
- {name: RCLONE_CONFIG_R2_PROVIDER, value: Cloudflare}
- {name: RCLONE_CONFIG_R2_ENDPOINT, value: {{ default (printf "https://%s.r2.cloudflarestorage.com" (required "storage.r2.accountId (or storage.r2.endpoint) is needed in sync mode" $r.accountId)) $r.endpoint | quote }}}
- {name: RCLONE_CONFIG_R2_REGION, value: {{ $r.region | quote }}}
- {name: RCLONE_CONFIG_R2_NO_CHECK_BUCKET, value: "true"}
- name: RCLONE_CONFIG_R2_ACCESS_KEY_ID
  valueFrom: {secretKeyRef: {name: {{ $r.credentials }}, key: R2_ACCESS_KEY_ID}}
- name: RCLONE_CONFIG_R2_SECRET_ACCESS_KEY
  valueFrom: {secretKeyRef: {name: {{ $r.credentials }}, key: R2_SECRET_ACCESS_KEY}}
- {name: BUCKET, value: {{ required "storage.r2.bucket is the bucket" $r.bucket | quote }}}
- {name: HOME, value: /tmp}
{{- end -}}

{{/* The rclone container image */}}
{{- define "saas.rcloneImage" -}}
image: "{{ .Values.storage.r2.image.repository }}:{{ .Values.storage.r2.image.tag }}"
imagePullPolicy: {{ .Values.storage.r2.image.pullPolicy }}
{{- end -}}
