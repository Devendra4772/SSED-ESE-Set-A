# Backend: Node.js / Express API
# Small Alpine base, production dependencies only, non-root user.
FROM node:20-alpine

ENV NODE_ENV=production \
    PORT=3000
WORKDIR /app

# Install dependencies first so this layer is cached when only the source changes
COPY package*.json ./
RUN npm install --omit=dev --no-audit --no-fund && npm cache clean --force

COPY src ./src

# The official node image ships an unprivileged "node" user
USER node
EXPOSE 3000

HEALTHCHECK --interval=15s --timeout=3s --start-period=10s --retries=3 \
  CMD wget -qO- http://127.0.0.1:3000/health || exit 1

# DATABASE_URL is supplied at runtime through an environment variable
CMD ["node", "src/server.js"]
