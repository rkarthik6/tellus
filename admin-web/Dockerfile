# pitchGo Admin Web: static build served by Nginx.
# Build:  docker build -t pitchgo-admin-web --build-arg VITE_API_BASE_URL=https://api.example.in .
# Run:    docker run --rm -p 127.0.0.1:8080:8080 -e API_ORIGIN=https://api.example.in pitchgo-admin-web
#
# VITE_API_MODE defaults to "live". Pass --build-arg VITE_API_MODE=mock only for a
# local demo image; never ship a mock image to a shared environment.

FROM node:22-alpine AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --no-fund --no-audit
COPY . .
ARG VITE_API_MODE=live
ARG VITE_API_BASE_URL=http://localhost:8000
ARG VITE_IDLE_TIMEOUT_MINUTES=15
ENV VITE_API_MODE=$VITE_API_MODE \
    VITE_API_BASE_URL=$VITE_API_BASE_URL \
    VITE_IDLE_TIMEOUT_MINUTES=$VITE_IDLE_TIMEOUT_MINUTES
RUN npm run build

FROM nginxinc/nginx-unprivileged:1.27-alpine
# The official image renders /etc/nginx/templates/*.template with envsubst at start-up.
COPY nginx.conf /etc/nginx/templates/default.conf.template
COPY --from=build /app/dist /usr/share/nginx/html
ENV API_ORIGIN=http://localhost:8000
# The base image already runs as the unprivileged nginx user (uid 101); stated explicitly for scanners (CR-031).
USER 101
EXPOSE 8080
