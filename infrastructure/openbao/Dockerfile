ARG OPENBAO_IMAGE=ghcr.io/openbao/openbao:2.7.3
ARG SPIFFE_PLUGIN_IMAGE=cpar.dev/openbao/distroless-fips/spiffe-plugin:v0.0.3

FROM ${SPIFFE_PLUGIN_IMAGE} AS plugin
FROM ${OPENBAO_IMAGE}

COPY --from=plugin /openbao/plugins/openbao-spiffe-jwt /openbao/plugins/openbao-spiffe-jwt
