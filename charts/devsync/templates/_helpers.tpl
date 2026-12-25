{{- define "devsync.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "devsync.fullname" -}}
{{- printf "%s" (include "devsync.name" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "devsync.labels" -}}
app.kubernetes.io/name: {{ include "devsync.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: devsync
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version | replace "+" "_" }}
{{- end -}}
