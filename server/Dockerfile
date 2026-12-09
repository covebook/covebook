FROM golang:1.27.3 AS build
WORKDIR /src
COPY go.mod go.sum ./
# 결제 키트는 이 저장소 안의 독립 모듈이다(go.mod의 replace ./iapkit). 내려받기 전에 그 go.mod가 있어야 한다
COPY iapkit/go.mod iapkit/go.sum ./iapkit/
RUN --mount=type=secret,id=proxy_ca \
    if [ -f /run/secrets/proxy_ca ]; then cp /run/secrets/proxy_ca /usr/local/share/ca-certificates/build-proxy.crt && update-ca-certificates; fi && go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -o /out/server ./cmd/server

FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /out/server /server
EXPOSE 8080
ENTRYPOINT ["/server"]
