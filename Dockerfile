# syntax=docker/dockerfile:1

ARG NODE_IMAGE=node:22-alpine
ARG NGINX_IMAGE=nginx:stable-alpine

FROM ${NODE_IMAGE} AS build

WORKDIR /app

# These optional downloads are not needed to build the static web app and some
# of them (Electron, CUDA binaries) are large or unavailable on Alpine.
ENV ELECTRON_SKIP_BINARY_DOWNLOAD=1 \
    PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 \
    ONNXRUNTIME_NODE_INSTALL=skip

# Serve the SPA from the site root inside the container, so a fallback route
# such as /diagram/123 can still load /assets/*.
ENV ARCHYNE_BASE=/

# Install dependencies from the lockfile first so Docker can cache this layer.
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund

COPY . .

# Runs the project's official production build (typecheck + web + host + mcp).
# Only dist/ is copied into the runtime image below.
RUN npm run build

FROM ${NGINX_IMAGE} AS runtime

COPY nginx.conf /etc/nginx/conf.d/default.conf

RUN rm -rf /usr/share/nginx/html
COPY --from=build /app/dist /usr/share/nginx/html

EXPOSE 80

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD wget -q -O /dev/null http://127.0.0.1/ || exit 1
