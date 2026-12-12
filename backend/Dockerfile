# ============================================================================
# Anvatrix AI CRM backend — production image (Day 70 go-live).
# Build context = backend/ (see render.yaml: dockerContext: ./backend).
#
# Pinned to node:20-alpine — matches package.json engines ("node": ">=20.6")
# and the server.js keep-alive / sweeper assumptions. Alpine keeps the image
# small; the app has no native build deps that need glibc.
# ============================================================================
FROM node:20-alpine

# Run as the unprivileged 'node' user that the base image already provides
# (never as root in production).
ENV NODE_ENV=production
WORKDIR /app

# 1) Install ONLY production deps first, from the lockfile, so this layer is
#    cached and re-used whenever source changes but dependencies don't.
#    `npm ci` requires package-lock.json to be present in the build context.
COPY package.json package-lock.json ./
RUN npm ci --omit=dev && npm cache clean --force

# 2) Copy the application source. Only what the server needs at runtime:
#    src/ (the app) + db/ (so migrate/seed CLIs can be run from a Render Shell
#    on this same image). .dockerignore strips node_modules / tests / .env / .git.
COPY src ./src
COPY db ./db

# The HTTP listener binds config.port (PORT env, default 3000). Render maps the
# public 443 → this container port; keep it in sync with render.yaml PORT.
EXPOSE 3000

# Drop to the non-root user for the running process.
USER node

# Start the server directly (same as `npm start`). start() inside src/server.js
# boots the listener + all in-process sweepers + graceful SIGTERM shutdown.
CMD ["node", "src/server.js"]
