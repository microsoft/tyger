FROM --platform=$BUILDPLATFORM mcr.microsoft.com/azurelinux/base/core:3.0 AS go-build
ARG TARGETARCH BUILDOS BUILDARCH

RUN tdnf install -y wget tar ca-certificates
RUN wget -O - https://go.dev/dl/go1.26.12.${BUILDOS}-${BUILDARCH}.tar.gz | tar -C /usr/local -xzf -
ENV PATH=${PATH}:/usr/local/go/bin

WORKDIR /go/src/app

COPY ./go.mod ./go.sum ./

# An optional Go module proxy comes from the BuildKit secret "goproxy", so its
# URL (which may carry credentials) isn't recorded in the image.
RUN --mount=type=cache,target=/root/.cache/go-build --mount=type=secret,id=goproxy \
    if [ -s /run/secrets/goproxy ]; then \
        GOPROXY="$(cat /run/secrets/goproxy)" || exit 1; \
        export GOPROXY; \
        go mod download >/dev/null 2>&1 || { echo 'Go module download failed with the configured proxy.' >&2; exit 1; }; \
    else \
        go mod download; \
    fi

COPY . .

RUN --mount=type=cache,target=/root/.cache/go-build \
    CGO_ENABLED=0 GOOS=${BUILDOS} GOARCH=${TARGETARCH} go build -tags integrationtest -ldflags="-s -w" -o /go/bin/testconnectivity ./integrationtest/testconnectivity/

FROM mcr.microsoft.com/azurelinux/distroless/minimal:3.0 as testconnectivity
COPY --from=go-build /go/bin/testconnectivity /
ENTRYPOINT ["/testconnectivity"]
