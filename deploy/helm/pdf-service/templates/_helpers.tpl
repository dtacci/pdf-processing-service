{{- define "pdf-service.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "pdf-service.fullname" -}}
{{- default .Chart.Name .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "pdf-service.labels" -}}
app.kubernetes.io/name: {{ include "pdf-service.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Values.image.tag | default .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
{{- end -}}

{{- define "pdf-service.selectorLabels" -}}
app.kubernetes.io/name: {{ include "pdf-service.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/* Resolve the image reference: digest pin wins over tag. */}}
{{- define "pdf-service.image" -}}
{{- $tag := .Values.image.tag | default .Chart.AppVersion -}}
{{- if .Values.image.digest -}}
{{ .Values.image.repository }}@{{ .Values.image.digest }}
{{- else -}}
{{ .Values.image.repository }}:{{ $tag }}
{{- end -}}
{{- end -}}

{{/*
Shared pod template. Identical for the Deployment and the Argo Rollout, so it
lives here once. Include under a `template:` key with `nindent 4`:
    template:
      {{- include "pdf-service.podTemplate" . | nindent 4 }}
*/}}
{{- define "pdf-service.podTemplate" -}}
metadata:
  labels:
    {{- include "pdf-service.labels" . | nindent 4 }}
spec:
  securityContext:
    {{- toYaml .Values.podSecurityContext | nindent 4 }}
  containers:
    - name: {{ .Chart.Name }}
      image: {{ include "pdf-service.image" . | quote }}
      imagePullPolicy: {{ .Values.image.pullPolicy }}
      securityContext:
        {{- toYaml .Values.containerSecurityContext | nindent 8 }}
      ports:
        - name: http
          containerPort: 8000
      env:
        - name: PORT
          value: "8000"
        - name: APP_VERSION
          value: {{ .Values.appVersion | default (.Values.image.tag | default .Chart.AppVersion) | quote }}
      startupProbe:
        httpGet:
          path: {{ .Values.probes.startup.path }}
          port: http
        failureThreshold: {{ .Values.probes.startup.failureThreshold }}
        periodSeconds: {{ .Values.probes.startup.periodSeconds }}
      livenessProbe:
        httpGet:
          path: {{ .Values.probes.liveness.path }}
          port: http
        initialDelaySeconds: {{ .Values.probes.liveness.initialDelaySeconds }}
        periodSeconds: {{ .Values.probes.liveness.periodSeconds }}
      readinessProbe:
        httpGet:
          path: {{ .Values.probes.readiness.path }}
          port: http
        periodSeconds: {{ .Values.probes.readiness.periodSeconds }}
      resources:
        {{- toYaml .Values.resources | nindent 8 }}
      volumeMounts:
        - name: tmp
          mountPath: /tmp
  volumes:
    # readOnlyRootFilesystem is true, so give the process a writable /tmp.
    - name: tmp
      emptyDir: {}
{{- end -}}
