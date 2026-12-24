# Build stage
FROM node:20-alpine AS build

WORKDIR /app

RUN npm install -g pnpm@10
# Every workspace manifest is needed: without them pnpm skips the packages'
# own dependencies (effect, for @aonsoku/core) and the build cannot find them.
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml ./
COPY packages/audio-contract/package.json packages/audio-contract/
COPY packages/core/package.json packages/core/
COPY packages/core-protocol/package.json packages/core-protocol/
COPY packages/rpc-codegen/package.json packages/rpc-codegen/
COPY capacitor-plugins/capacitor-native/package.json capacitor-plugins/capacitor-native/
COPY coordination-worker/package.json coordination-worker/
RUN pnpm install --frozen-lockfile --ignore-scripts
COPY . .
RUN pnpm run build

# Final stage
FROM nginx:alpine

COPY --chown=nginx:nginx --from=build /app/dist /usr/share/nginx/html
COPY env-config.js.template /usr/share/nginx/html/env-config.js.template
COPY nginx.conf.template /etc/nginx/templates/default.conf.template

COPY set-variables.sh /docker-entrypoint.d/99-set-variables.sh
RUN chmod +x /docker-entrypoint.d/99-set-variables.sh

EXPOSE 8080
CMD ["nginx", "-g", "daemon off;"]