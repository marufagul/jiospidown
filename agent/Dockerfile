FROM node:22-alpine
WORKDIR /app
RUN apk add --no-cache iproute2 iputils iw
COPY router/www /app/router/www
COPY router/geo.bin* /app/router/
COPY agent /app/agent
VOLUME ["/data"]
EXPOSE 9080/tcp 53/udp 53/tcp
ENTRYPOINT ["node", "/app/agent/index.mjs", "--data-dir", "/data"]
